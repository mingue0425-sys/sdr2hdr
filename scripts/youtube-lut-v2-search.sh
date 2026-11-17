#!/bin/bash
# calibrated-v10-youtube search (Task 17): the tone x level grid with the v2 static 17^3 LUT trim
# (--trim-table lut-v2-709, the rival) and the carried colour-step forms (--colour-forms, from
# dataset/analysis/youtube-hlg-lut-v2.json forms.<name>.carried and results/youtube-lut-v2/cost.json carried.<name>)
# on data_video/youtube-4k-v10, Tune/Validation only. Phases: dark-gate (re-derived on v10), search (gated on
# calibrated-v6-youtube, must beat calibrated-v9-youtube), check (selected.json, and rival-709.json if written).
# A phase whose output JSON exists is skipped; one whose *.progress.jsonl exists is continued with --resume.
# Exit 3: no v10 candidate (check is not run). DRY_RUN=1 prints the commands only.
# Run one preset-study at a time on an 8 GB machine; nothing else beside it.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
dry_run=${DRY_RUN:-0}
out=results/youtube-lut-v2
manifest=data_video/youtube-4k-v10/manifest.json
analysis=dataset/analysis/youtube-hlg-lut-v2.json
cost=$out/cost.json

# Resources: print swap used and free disk; refuse only below 3 GB free disk.
swap=$(sysctl -n vm.swapusage)
swap_used=unknown
if [[ $swap =~ used\ =\ ([0-9.]+[MG]) ]]; then swap_used=${BASH_REMATCH[1]}; fi
avail_kb=$(df -Pk . | { read -r _; read -r _ _ _ avail _; echo "$avail"; })
echo "swap used: $swap_used ($swap)"
echo "free disk: $((avail_kb / 1024))M"
echo "swap rule: stop if swap grows by more than 200 MB during the run"
if [ "$avail_kb" -lt $((3 * 1024 * 1024)) ]; then
  echo "refused: free disk $((avail_kb / 1024))M is below 3 GB" >&2
  exit 1
fi

[ -e "$manifest" ] || { echo "no v10 manifest: $manifest" >&2; exit 1; }

# run_phase NAME APPEND COMMAND...: print the command; unless DRY_RUN=1, run it teed to $out/NAME.log (appended
# when APPEND=1, i.e. on --resume) and leave the command's own exit status in phase_status.
phase_status=0
run_phase() {
  local name=$1 append=$2 tee_flags=()
  shift 2
  if [ "$append" = 1 ]; then tee_flags=(-a); fi
  local tee_text=tee
  if [ "$append" = 1 ]; then tee_text="tee -a"; fi
  printf '+'; printf ' %q' "$@"; printf ' 2>&1 | %s %q\n' "$tee_text" "$out/$name.log"
  phase_status=0
  [ "$dry_run" = 1 ] && return 0
  set +e
  "$@" 2>&1 | tee ${tee_flags[@]+"${tee_flags[@]}"} "$out/$name.log"
  local statuses=("${PIPESTATUS[@]}")
  set -e
  phase_status=${statuses[0]}
  if [ "$phase_status" -eq 0 ] && [ "${statuses[1]}" -ne 0 ]; then phase_status=${statuses[1]}; fi
}

no_candidate() {
  echo "no v10 candidate"
  exit 3
}

# 1. Build.
build=(swift build -c release --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security
       --product HDRCalibrate)
printf '+'; printf ' %q' "${build[@]}"; printf '\n'
if [ "$dry_run" != 1 ]; then
  mkdir -p "$out" "$TMPDIR"
  "${build[@]}" >/dev/null
fi

# 2. Carried colour forms: a form is listed only when both files carry it. lut-v2-709 is the rival
# (--trim-table) and is never listed.
forms=$(python3 -I - "$analysis" "$cost" <<'PY'
import json, sys
analysis = json.load(open(sys.argv[1]))
cost = json.load(open(sys.argv[2]))
forms = []
for name in ("lut-v2-709", "lut-v2-scale", "lut-v2-offsets"):
    in_analysis = analysis["forms"].get(name, {}).get("carried")
    in_cost = cost["carried"].get(name)
    print(f"{name}: analysis carried={in_analysis}, cost carried={in_cost}", file=sys.stderr)
    if name != "lut-v2-709" and in_analysis is True and in_cost is True:
        forms.append(name)
print(",".join(forms))
PY
)
echo "colour forms: ${forms:-(none; --colour-forms omitted)}"
colour_forms=()
[ -z "$forms" ] || colour_forms=(--colour-forms "$forms")

study=(.build/release/HDRCalibrate preset-study --manifest "$manifest" --output-dir "$out" --anchor calibrated-v6-youtube)

# 3. Dark gate.
if [ -e "$out/dark-gate.json" ]; then
  echo "dark-gate: $out/dark-gate.json exists, skipped"
else
  resume=()
  if [ -e "$out/dark-gate.progress.jsonl" ]; then resume=(--resume); fi
  run_phase dark-gate "${#resume[@]}" "${study[@]}" --phase dark-gate ${resume[@]+"${resume[@]}"}
  [ "$phase_status" -eq 0 ] || exit "$phase_status"
  if [ "$dry_run" != 1 ] && [ ! -e "$out/dark-gate.json" ]; then
    echo "dark-gate finished without $out/dark-gate.json" >&2
    exit 1
  fi
fi

# 4. Search.
if [ -e "$out/search.json" ]; then
  echo "search: $out/search.json exists, skipped"
else
  resume=()
  if [ -e "$out/search.progress.jsonl" ]; then resume=(--resume); fi
  run_phase search "${#resume[@]}" "${study[@]}" --phase search --grid tone-level --trim-table lut-v2-709 \
    ${colour_forms[@]+"${colour_forms[@]}"} --dark-gate "$out/dark-gate.json" --beat calibrated-v9-youtube \
    ${resume[@]+"${resume[@]}"}
  [ "$phase_status" -ne 3 ] || no_candidate
  [ "$phase_status" -eq 0 ] || exit "$phase_status"
fi
if [ "$dry_run" != 1 ] && [ ! -e "$out/selected.json" ]; then
  [ ! -e "$out/search.json" ] || no_candidate
  echo "search finished without $out/selected.json or $out/search.json" >&2
  exit 1
fi

# 5. Check: selected.json, then rival-709.json when the search wrote it.
if [ -e "$out/check.json" ]; then
  echo "check: $out/check.json exists, skipped"
else
  candidates=(--candidate "$out/selected.json")
  if [ -e "$out/rival-709.json" ]; then candidates+=(--candidate "$out/rival-709.json"); fi
  [ "$dry_run" != 1 ] || [ -e "$out/rival-709.json" ] ||
    echo "(dry run: --candidate $out/rival-709.json is added if the search writes it)"
  resume=()
  if [ -e "$out/check.progress.jsonl" ]; then resume=(--resume); fi
  run_phase check "${#resume[@]}" "${study[@]}" --phase check "${candidates[@]}" ${resume[@]+"${resume[@]}"}
  [ "$phase_status" -eq 0 ] || exit "$phase_status"
fi
