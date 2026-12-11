#!/bin/bash
# merge-step-check: one regression check per merge step of docs/MERGE_PLAN.md, on the Mac.
# It builds release, renders fixed inputs and hashes the output, runs one Tune (preset-study) command and
# compares its scores bit for bit, checks that the switches of merged features still default to off, and
# prints one summary line. "record" takes the baseline; "compare" checks a later step against it. A compare
# output directory is itself a baseline, so each step can be compared with the step before.
#
# Usage:
#   merge-step-check.sh record  --out DIR [--repo DIR] [--step LABEL] --input VIDEO [--input VIDEO]...
#                               [--at SECONDS]... [--preset NAME]... [--sheet-colour p3|srgb]
#                               [--study-crop x,y,w,h] [--study-seconds N] [--study-frames N] [--no-study]
#                               [--skip-build] [--bin DIR] [--swift-test] [--no-parallel-check]
#                               [-- PRESET_STUDY_ARGS...]   (Tune: --manifest M --phase P [--anchor ...])
#   merge-step-check.sh compare --baseline DIR --out DIR [--repo DIR] [--step LABEL]
#                               [--skip-build] [--bin DIR] [--swift-test] [--no-parallel-check]
#   (compare reuses the inputs, times, presets, crop and Tune arguments saved in the baseline)
#
# Run it from a separate worktree of the regression-harness branch, so the same script checks every step:
#   git worktree add ../sdr2hdr-harness origin/regression-harness
#   ../sdr2hdr-harness/scripts/merge-step-check.sh record --out ../checks/step0 --input ~/clips/a.mp4 \
#     --at 2 -- --manifest data_video/youtube-4k-v10/manifest.json --phase dark-gate --anchor calibrated-v6-youtube
# Exit 0 PASS, 1 FAIL, 2 refused or bad arguments. Never with --phase test: Test is read once.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd)
helper=$script_dir/merge_step_check.py

usage() { sed -n 2,23p "$0" >&2; exit 2; }
die() { echo "merge-step-check: $*" >&2; exit 2; }
note() { echo "[merge-step-check] $*" >&2; }

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }
abs_path() {
  case $1 in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$PWD/$1" ;;
  esac
}
sha256_of() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'
  else sha256sum "$1" | awk '{print $1}'; fi
}
# Protected media (Frozen, Virgin, sealed holdout) is never opened by this script.
refuse_protected() {
  local what=$1 value=$2
  case $(lower "$value") in
    *frozen*|*virgin*|*holdout*|*sealed*|*test-opened*)
      die "refused: $what '$value' looks like protected (frozen/virgin/holdout/sealed) data" ;;
  esac
}

[ $# -ge 1 ] || usage
mode=$1; shift
case $mode in
  record|compare) ;;
  -h|--help) usage ;;
  *) die "first argument must be record or compare" ;;
esac

out="" baseline="" repo="" step="" bin="" sheet_colour=p3
study_crop=0,0,256,256 study_seconds=1 study_frames=8 study=1
skip_build=0 swift_test=0 parallel_check=1 record_only_given=0
inputs=() ats=() presets=() tune_args=()

while [ $# -gt 0 ]; do
  case $1 in
    --out) out=${2:?--out needs a value}; shift 2 ;;
    --baseline) baseline=${2:?--baseline needs a value}; shift 2 ;;
    --repo) repo=${2:?--repo needs a value}; shift 2 ;;
    --step) step=${2:?--step needs a value}; shift 2 ;;
    --bin) bin=${2:?--bin needs a value}; shift 2 ;;
    --skip-build) skip_build=1; shift ;;
    --swift-test) swift_test=1; shift ;;
    --no-parallel-check) parallel_check=0; shift ;;
    --input) inputs+=("$(abs_path "${2:?--input needs a value}")"); record_only_given=1; shift 2 ;;
    --at) ats+=("${2:?--at needs a value}"); record_only_given=1; shift 2 ;;
    --preset) presets+=("${2:?--preset needs a value}"); record_only_given=1; shift 2 ;;
    --sheet-colour) sheet_colour=${2:?--sheet-colour needs a value}; record_only_given=1; shift 2 ;;
    --study-crop) study_crop=${2:?--study-crop needs a value}; record_only_given=1; shift 2 ;;
    --study-seconds) study_seconds=${2:?--study-seconds needs a value}; record_only_given=1; shift 2 ;;
    --study-frames) study_frames=${2:?--study-frames needs a value}; record_only_given=1; shift 2 ;;
    --no-study) study=0; record_only_given=1; shift ;;
    --) shift; tune_args=("$@"); [ $# -eq 0 ] || record_only_given=1; break ;;
    -h|--help) usage ;;
    *) die "unknown argument: $1" ;;
  esac
done

[ -n "$out" ] || die "--out DIR is required"
out=$(abs_path "$out")
[ ! -e "$out" ] || die "refused: $out exists; pick a new --out"

if [ "$mode" = compare ]; then
  [ -n "$baseline" ] || die "compare needs --baseline DIR"
  baseline=$(abs_path "$baseline")
  [ -f "$baseline/config.sh" ] || die "$baseline is not a merge-step-check output (no config.sh)"
  [ "$record_only_given" -eq 0 ] || die "compare takes inputs, times, presets and Tune arguments from the baseline"
  # The baseline's own saved settings (written by this script with declare -p).
  # shellcheck source=/dev/null
  . "$baseline/config.sh"
else
  [ -z "$baseline" ] || die "--baseline is for compare"
  [ ${#inputs[@]} -gt 0 ] || die "record needs at least one --input VIDEO"
  [ ${#ats[@]} -gt 0 ] || ats=(1)
  [ ${#presets[@]} -gt 0 ] || presets=(default)
fi

case $sheet_colour in p3|srgb) ;; *) die "--sheet-colour is p3 or srgb" ;; esac
[[ $study_crop =~ ^[0-9]+,[0-9]+,[0-9]+,[0-9]+$ ]] || die "--study-crop is x,y,w,h"
study_x=${study_crop%%,*}; rest=${study_crop#*,}; study_y=${rest%%,*}
[ $((study_x % 32)) -eq 0 ] && [ $((study_y % 32)) -eq 0 ] || die "--study-crop x and y must be multiples of 32"

for path in ${inputs[@]+"${inputs[@]}"}; do
  refuse_protected input "$path"
  [ -f "$path" ] || die "input not found: $path"
done

# Tune arguments: the same refusals as scripts/scoring-parallel-check.sh, and only phases that do not read Test.
tune_phase=""
if [ ${#tune_args[@]} -gt 0 ]; then
  previous=""
  for arg in "${tune_args[@]}"; do
    case $arg in
      test|--resume-sealed) die "refused: Test is read once; use a Tune/Validation phase" ;;
      --output-dir) die "refused: --output-dir is set by this script" ;;
      --resume) die "refused: --resume would reuse progress; every run here starts clean" ;;
    esac
    case $previous in
      --phase) tune_phase=$arg ;;
      --manifest|--v4-manifest|--candidate) refuse_protected "$previous" "$arg" ;;
    esac
    previous=$arg
  done
  case $tune_phase in
    search|check|dark-gate|window-offsets) ;;
    "") die "Tune arguments need --phase (search, check, dark-gate or window-offsets)" ;;
    *) die "refused: --phase $tune_phase (allowed: search, check, dark-gate, window-offsets)" ;;
  esac
fi

if [ -z "$repo" ]; then repo=$(git rev-parse --show-toplevel 2>/dev/null) || die "not in a git checkout; give --repo DIR"; fi
repo=$(cd "$repo" && pwd)
[ -f "$repo/Package.swift" ] || die "$repo has no Package.swift"
[ -f "$helper" ] || die "missing $helper (keep the script and its helper together)"

export TMPDIR=$repo/.build/tmp/ CLANG_MODULE_CACHE_PATH=$repo/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=${HDR_PROXY_CACHE_DIR:-$repo/.build/proxy-cache}
mkdir -p "$TMPDIR" "$out"

commit=$(git -C "$repo" rev-parse --short HEAD)
dirty=$(git -C "$repo" status --porcelain --untracked-files=no | wc -l | tr -d ' ')
[ -n "$step" ] || step=$commit
{
  echo "step=$step"
  echo "commit=$(git -C "$repo" rev-parse HEAD)"
  echo "tracked_changes=$dirty"
  echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "mode=$mode"
  [ -z "$baseline" ] || echo "baseline=$baseline"
} > "$out/meta.txt"
# Saved so a compare (and the next step's compare against this output) renders exactly the same things.
declare -p inputs ats presets tune_args sheet_colour study_crop study_seconds study_frames study > "$out/config.sh"

fails=() parts=()
fail() { fails+=("$1"); note "FAIL: $1"; }
cd "$repo"

# 1. Build ----------------------------------------------------------------------------------------------------
warnings=""
if [ "$skip_build" -eq 0 ]; then
  note "swift build -c release (log: $out/build.log)"
  status=0
  swift build -c release > "$out/build.log" 2>&1 || status=$?
  if [ "$status" -ne 0 ]; then
    fail "build exited $status"
    echo "[merge-step-check] step=$step commit=$commit FAIL | build failed, see $out/build.log" | tee "$out/summary.txt"
    exit 1
  fi
  warnings=$(grep -E ': warning: ' "$out/build.log" | sort -u | wc -l | tr -d ' ')
  echo "$warnings" > "$out/warnings.txt"
  [ -n "$bin" ] || bin=$(swift build -c release --show-bin-path)
  part="build ok, warnings $warnings"
  if [ "$mode" = compare ] && [ -f "$baseline/warnings.txt" ]; then
    base_warnings=$(cat "$baseline/warnings.txt")
    delta=$((warnings - base_warnings))
    if [ "$delta" -gt 0 ]; then part="$part (+$delta, check build.log)"; else part="$part ($delta)"; fi
  fi
  parts+=("$part")
else
  [ -n "$bin" ] || bin=$repo/.build/release
  parts+=("build skipped")
fi
bin=$(abs_path "$bin")
[ -x "$bin/HDRSample" ] || die "no $bin/HDRSample; build first or give --bin"

if [ "$swift_test" -eq 1 ]; then
  note "swift test (log: $out/test.log)"
  status=0
  swift test > "$out/test.log" 2>&1 || status=$?
  if [ "$status" -eq 0 ]; then parts+=("swift test ok"); else fail "swift test exited $status"; parts+=("swift test FAIL"); fi
fi

# 2. Static guards: the frozen-access guard (as in the plan) and feature switches still off by default ----------
status=0
{
  python3 Tests/verify_no_frozen_access.py --scope config/pre-frozen-seal-scope.json
  python3 Tests/verify_no_frozen_access_test.py
} > "$out/guard.log" 2>&1 || status=$?
if [ "$status" -eq 0 ]; then parts+=("guard ok"); else fail "frozen-access guard (see guard.log)"; parts+=("guard FAIL"); fi

status=0
python3 -I "$helper" defaults "$repo" > "$out/defaults.txt" 2>&1 || status=$?
defaults_line=$(tail -1 "$out/defaults.txt")
if [ "$status" -eq 0 ]; then
  parts+=("flags off: ${defaults_line#defaults }")
else
  fail "$defaults_line"
  parts+=("flags off FAIL")
fi

# 3. Rendered frames: the player's area sheet (off | on | reduction) of each input, time and preset -------------
render_sheet() {  # input at preset output_png
  local args=(--input "$1" --area-sheet "$4" --at "$2" --sheet-colour "$sheet_colour")
  [ "$3" = default ] || args+=(--preset "$3")
  "$bin/HDRSample" "${args[@]}" > "$4.log" 2>&1
}
mkdir -p "$out/frames"
: > "$out/frames.sha256"
unstable=()
index=0
for input in "${inputs[@]}"; do
  base_name=$(basename "$input"); base_name=${base_name%.*}
  for at in "${ats[@]}"; do
    for preset in "${presets[@]}"; do
      name="i${index}-${base_name}-at${at}-${preset}.png"
      png=$out/frames/$name
      if ! render_sheet "$input" "$at" "$preset" "$png"; then
        fail "HDRSample failed on $name (see frames/$name.log)"
        continue
      fi
      digest=$(sha256_of "$png")
      printf '%s  %s\n' "$digest" "$name" >> "$out/frames.sha256"
      # Record renders twice: an input whose output is not repeatable cannot be compared by hash.
      # Compare renders again only when the hash moved, to tell a change from an unstable render.
      again=0
      if [ "$mode" = record ]; then again=1
      elif ! grep -qxF "$digest  $name" "$baseline/frames.sha256" 2>/dev/null; then again=1; fi
      if [ "$again" -eq 1 ]; then
        mkdir -p "$out/frames-repeat"
        if render_sheet "$input" "$at" "$preset" "$out/frames-repeat/$name" \
           && [ "$(sha256_of "$out/frames-repeat/$name")" != "$digest" ]; then
          unstable+=("$name")
        fi
      fi
    done
  done
  index=$((index + 1))
done
frame_count=$(wc -l < "$out/frames.sha256" | tr -d ' ')
[ ${#unstable[@]} -eq 0 ] || { printf '%s\n' "${unstable[@]}" > "$out/frames-unstable.txt"; fail "unstable render: ${unstable[*]}"; }
if [ "$mode" = compare ]; then
  status=0
  python3 -I "$helper" compare-lists "$baseline/frames.sha256" "$out/frames.sha256" > "$out/frames-compare.txt" || status=$?
  same=$(tail -1 "$out/frames-compare.txt")
  parts+=("frames ${same#same }")
  [ "$status" -eq 0 ] || fail "frames: $(grep -vc '^same' "$out/frames-compare.txt") differ from the baseline (frames-compare.txt)"
else
  parts+=("frames $frame_count recorded")
fi

# 4. Multi-frame output: --source-study dumps (full-precision PQ luma per frame), where HDRSample has it -------
has_study=0
grep -q '"--source-study"' Sources/HDRSample/main.swift 2>/dev/null && has_study=1
if [ "$study" -eq 1 ] && [ "$has_study" -eq 1 ] && command -v ffmpeg >/dev/null 2>&1; then
  mkdir -p "$out/study"
  : > "$out/study.sha256"
  index=0
  for input in "${inputs[@]}"; do
    dump=$out/study/i$index
    args=(--input "$input" --source-study "$dump.json" --crop "$study_crop" --from "${ats[0]}"
          --seconds "$study_seconds" --dump-dir "$dump" --dump-frames "$study_frames")
    [ "${presets[0]}" = default ] || args+=(--preset "${presets[0]}")
    if "$bin/HDRSample" "${args[@]}" > "$dump.log" 2>&1; then
      for file in "$dump"/*; do
        printf '%s  %s\n' "$(sha256_of "$file")" "i$index/$(basename "$file")" >> "$out/study.sha256"
      done
    else
      fail "source study failed on input $index (see study/i$index.log)"
    fi
    index=$((index + 1))
  done
  if [ "$mode" = compare ] && [ -f "$baseline/study.sha256" ]; then
    status=0
    python3 -I "$helper" compare-lists "$baseline/study.sha256" "$out/study.sha256" > "$out/study-compare.txt" || status=$?
    same=$(tail -1 "$out/study-compare.txt")
    parts+=("study frames ${same#same }")
    [ "$status" -eq 0 ] || fail "study: $(grep -vc '^same' "$out/study-compare.txt") files differ from the baseline (study-compare.txt)"
  else
    new_note=""
    [ "$mode" = record ] || new_note=", new: the baseline has none"
    parts+=("study $(wc -l < "$out/study.sha256" | tr -d ' ') files recorded$new_note")
  fi
elif [ "$mode" = compare ] && [ -f "$baseline/study.sha256" ] && [ "$study" -eq 1 ]; then
  fail "baseline has source-study output but this step cannot make it (no --source-study or no ffmpeg)"
fi

# 5. Tune score: one preset-study run, every JSON/JSONL output compared bit for bit after normalising ----------
run_tune() {  # label env_assignment...
  local label=$1; shift
  local dir=$out/$label
  mkdir -p "$dir/raw"
  local started status=0
  started=$(date +%s)
  env "$@" "$bin/HDRCalibrate" preset-study "${tune_args[@]}" --output-dir "$dir/raw" > "$dir/run.log" 2>&1 || status=$?
  echo "$(( $(date +%s) - started ))" > "$dir/seconds.txt"
  if [ "$status" -ne 0 ]; then
    fail "preset-study ($label) exited $status (see $label/run.log)"
    return 1
  fi
  python3 -I "$helper" normalize "$dir/raw" "$dir/norm" --strip "$dir/raw" --strip "$repo" > "$out/$label.sha256"
  [ -s "$out/$label.sha256" ] || { fail "preset-study ($label) wrote no JSON"; return 1; }
}
if [ ${#tune_args[@]} -gt 0 ]; then
  [ -x "$bin/HDRCalibrate" ] || die "no $bin/HDRCalibrate; build first or give --bin"
  note "Tune: HDRCalibrate preset-study --phase $tune_phase (log: $out/tune/run.log)"
  if run_tune tune; then
    tune_seconds=$(cat "$out/tune/seconds.txt")
    if [ "$mode" = compare ] && [ -f "$baseline/tune.sha256" ]; then
      status=0
      python3 -I "$helper" compare-lists "$baseline/tune.sha256" "$out/tune.sha256" > "$out/tune-compare.txt" || status=$?
      same=$(tail -1 "$out/tune-compare.txt")
      parts+=("tune ${same#same } same (${tune_seconds}s)")
      if [ "$status" -ne 0 ]; then
        fail "tune scores differ (first differences in tune-diff.txt)"
        grep '^CHANGED' "$out/tune-compare.txt" | while read -r _ file; do
          echo "== $file" >> "$out/tune-diff.txt"
          python3 -I "$helper" json-diff "$baseline/tune/norm/$file" "$out/tune/norm/$file" >> "$out/tune-diff.txt" || true
        done
      fi
    else
      parts+=("tune $(wc -l < "$out/tune.sha256" | tr -d ' ') files recorded (${tune_seconds}s)")
    fi
    # Scoring parallelism (scoring-parallel): off and the default must give the same bits.
    if [ "$parallel_check" -eq 1 ] && [ -f Sources/HDRCalibration/ScoringParallelism.swift ]; then
      note "Tune again with SDR2HDR_SCORING_PARALLEL=0"
      if run_tune tune-serial SDR2HDR_SCORING_PARALLEL=0; then
        status=0
        python3 -I "$helper" compare-lists "$out/tune.sha256" "$out/tune-serial.sha256" > "$out/parallel-compare.txt" || status=$?
        if [ "$status" -eq 0 ]; then
          parts+=("parallel = serial ($(cat "$out/tune-serial/seconds.txt")s serial)")
        else
          fail "scoring parallel and serial differ (see parallel-compare.txt)"
          parts+=("parallel != serial")
        fi
      fi
    fi
  fi
fi

# 6. Summary ---------------------------------------------------------------------------------------------------
verdict=PASS
[ ${#fails[@]} -eq 0 ] || verdict=FAIL
[ "$dirty" -eq 0 ] || parts+=("$dirty tracked files modified")
summary="[merge-step-check] step=$step commit=$commit $verdict"
for part in "${parts[@]}"; do summary="$summary | $part"; done
{
  echo "$summary"
  for item in ${fails[@]+"${fails[@]}"}; do echo "  - $item"; done
} | tee "$out/summary.txt"
[ "$verdict" = PASS ]
