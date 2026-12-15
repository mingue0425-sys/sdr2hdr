#!/bin/bash
# sdr2hdr: the Mac-side checks of the bidirectional (past + future frames) temporal deblock in Metal.
#
# Steps (default all): check setup build test parity metrics flicker
#   build    HDRSample (release) from branch bidir-deblock-metal, in a new worktree
#   test     Swift tests (SDRTemporalBidirectionalTests and everything else) and the Python reference tests
#   parity   Metal against the Python reference (tools/deblock-reference/bidir.py), past only and both ways, on the
#            synthetic scenes (and the sunset sky clip if it is there): scripts/deblock_temporal_compare.py
#   metrics  per sky clip, two off | on clips with v10: on = 64t (past only, today's temporal deblock) and on = 64b
#            (past + future, offline only), then full-resolution banding / blockiness / flicker for each
#   flicker  motion-compensated flicker (flicker_mc) of the same clips
#
# Safety: works in a NEW git worktree on a NEW local branch (mac-run/bidir-<time>); main, integration and your
# current checkout are left as they are, nothing is pushed. It only fetches bidir-deblock-metal (that updates
# origin/bidir-deblock-metal, nothing else). No sudo, no installs: if a tool is missing it says what to install and
# stops. It deletes nothing. Everything it writes is under OUT (default .build/mac-run/<time>/ in your checkout).
#
# Run from your sdr2hdr checkout:
#   bash run-mac.sh                     everything (1 to 3 hours, most of it rendering the sky clips)
#   QUICK=1 bash run-mac.sh             short version (5 s clips, 300 frames measured)
#   STEPS="check setup build test parity" bash run-mac.sh     only build, tests and the parity check (about 15 min)
#   OUT=.build/mac-run/<time> STEPS="metrics flicker" bash run-mac.sh   finish an earlier run: clips and measures
#                                       already done are kept, only the missing ones are made
set -euo pipefail

# ---- settings (set them in front of the command, e.g. QUICK=1 bash run-mac.sh) ------------------------------------
REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}   # your sdr2hdr checkout
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$REPO/.build/mac-run/$STAMP}
STEPS=${STEPS:-"check setup build test parity metrics flicker"}
QUICK=${QUICK:-0}
REMOTE=${REMOTE:-origin}
BRANCH=${BRANCH:-bidir-deblock-metal}
LEVEL=${LEVEL:-64}                          # cap of the compared panels: 64 (64t / 64b) or 128 (128t / 128b)
CHUNK=${CHUNK:-16}                          # frames converted per backward pass (HDRSample --future-chunk)
LOOKAHEAD=${LOOKAHEAD:-16}                  # frames after each chunk the backward pass also reads (--future-lookahead)
TEST_FILTER=${TEST_FILTER:-}                # empty = all Swift tests; e.g. SDRTemporalBidirectionalTests
SKY_DIR=${SKY_DIR:-$REPO/data_video/sky-check/BN5dc3FbY3U}
PRESET=${PRESET:-calibrated-v10-youtube}
if [ "$QUICK" = 1 ]; then d_clip=5; d_frames=300; else d_clip=20; d_frames=1200; fi
CLIP_SECONDS=${CLIP_SECONDS:-$d_clip}
METRIC_FRAMES=${METRIC_FRAMES:-$d_frames}

WT=$OUT/worktree
LOGS=$OUT/logs
SUMMARY=$OUT/SUMMARY.md
LOCAL_BRANCH=mac-run/bidir-$STAMP

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
note() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
want() { case " $STEPS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
fail_step() { note "- $1: FAILED (see $2)"; }

mkdir -p "$OUT" "$LOGS"
cd "$REPO"
# Every step reads /dev/null, so ffmpeg (inside the Python tools) can never switch the terminal to raw mode.
exec < /dev/null
[ -f "$SUMMARY" ] && echo >> "$SUMMARY"
{
  echo "# sdr2hdr bidirectional deblock Mac run $STAMP"
  echo
  echo "- checkout: $REPO (current branch $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown), left as is)"
  echo "- worktree: $WT"
  echo "- steps: $STEPS, quick: $QUICK, level: $LEVEL, chunk $CHUNK + look-ahead $LOOKAHEAD"
  echo
} >> "$SUMMARY"

# ---- check ----------------------------------------------------------------------------------------------------------
if want check; then
  say "check: tools"
  missing=""
  [ "$(uname -s)" = Darwin ] || missing="$missing\n  - this is not macOS (uname: $(uname -s))"
  command -v git >/dev/null || missing="$missing\n  - git: install Xcode Command Line Tools (xcode-select --install)"
  command -v swift >/dev/null || missing="$missing\n  - swift: install Xcode or the Command Line Tools"
  command -v python3 >/dev/null || missing="$missing\n  - python3: install Xcode Command Line Tools"
  command -v ffmpeg >/dev/null || missing="$missing\n  - ffmpeg and ffprobe: for example  brew install ffmpeg"
  command -v ffprobe >/dev/null || missing="$missing\n  - ffprobe (comes with ffmpeg)"
  if command -v python3 >/dev/null && ! python3 -c 'import numpy' 2>/dev/null; then
    missing="$missing\n  - numpy for python3:  python3 -m pip install --user numpy"
  fi
  if ! git rev-parse --git-dir >/dev/null 2>&1 || [ ! -f "$REPO/Package.swift" ]; then
    missing="$missing\n  - REPO=$REPO is not the sdr2hdr checkout (run from it, or set REPO=/path/to/sdr2hdr)"
  fi
  if [ -n "$missing" ]; then printf 'Missing, so nothing was run:%b\n' "$missing" | tee -a "$SUMMARY"; exit 1; fi
  note "- tools: ok (swift $(swift --version 2>/dev/null | head -1 | sed 's/.*version \([0-9.]*\).*/\1/'), $(python3 --version), $(ffmpeg -version | head -1 | cut -d' ' -f1-3))"
fi

# ---- setup ----------------------------------------------------------------------------------------------------------
if want setup; then
  say "setup: fetch $BRANCH, new worktree"
  git fetch "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH"
  if [ -e "$WT" ]; then echo "$WT already exists; set OUT to a new folder" >&2; exit 1; fi
  git worktree add -q -b "$LOCAL_BRANCH" "$WT" "$REMOTE/$BRANCH"
  note "- worktree: $WT on local branch $LOCAL_BRANCH ($(git -C "$WT" rev-parse --short HEAD))"
fi
[ -d "$WT" ] || { echo "no worktree at $WT (run the setup step, or set OUT to an earlier run)" >&2; exit 1; }
SAMPLE=$WT/.build/release/HDRSample
swiftpm() { (cd "$WT" && TMPDIR="$WT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$WT/.build/clang-module-cache" \
  swift "$@" --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security); }
mkdir -p "$WT/.build/tmp"

# ---- build ----------------------------------------------------------------------------------------------------------
if want build; then
  say "build: HDRSample (release)"
  if swiftpm build -c release --product HDRSample > "$LOGS/build.log" 2>&1; then note "- build: ok"; else
    fail_step build "$LOGS/build.log"
    { grep -E "error:" "$LOGS/build.log" || true; } | head -10 | sed 's/^/    /' | tee -a "$SUMMARY"
    echo "The build failed and the rest needs it. Send me the first error lines of $LOGS/build.log." >&2
    exit 1
  fi
fi

# ---- test -----------------------------------------------------------------------------------------------------------
if want test; then
  say "test: Swift tests${TEST_FILTER:+ ($TEST_FILTER)} and the Python reference tests"
  skip=""
  if [ -d "$REPO/.build/tmp/broad-surface-golden" ]; then
    cp -R "$REPO/.build/tmp/broad-surface-golden" "$WT/.build/tmp/"
  else skip="testHoldOffMatchesPreChangeGolden"; note "- swift test: skipping $skip (no golden files in $REPO/.build/tmp)"; fi
  if swiftpm test ${TEST_FILTER:+--filter "$TEST_FILTER"} ${skip:+--skip "$skip"} > "$LOGS/swift-test.log" 2>&1; then
    note "- swift test: passed ($(grep -Eo 'Executed [0-9]+ tests?' "$LOGS/swift-test.log" | tail -1))"
  else
    fail_step "swift test" "$LOGS/swift-test.log"
    { grep -E "error:|failed" "$LOGS/swift-test.log" || true; } | head -15 | sed 's/^/    /' | tee -a "$SUMMARY"
  fi
  for t in test_bidir.py test_motion.py; do
    if (cd "$WT/tools/deblock-reference" && python3 -I "$t") > "$LOGS/python-$t.log" 2>&1; then note "- python $t: passed"
    else fail_step "python $t" "$LOGS/python-$t.log"; fi
  done
fi

# ---- parity: Metal against bidir.py / motion.py --------------------------------------------------------------------
if want parity; then
  sunset=""; [ -f "$SKY_DIR/sdr_t600.mkv" ] && sunset=$SKY_DIR/sdr_t600.mkv
  for mode in past both; do
    say "parity ($mode): Python reference, then HDRSample --temporal-probe${sunset:+ (with the sunset clip)}"
    dir=$OUT/parity-$mode
    mkdir -p "$dir"
    if ! (cd "$WT" && MODE=$mode python3 -I scripts/deblock_temporal_parity.py tools/deblock-reference "$dir" $sunset) \
         > "$LOGS/parity-$mode-reference.log" 2>&1; then
      fail_step "parity $mode (Python reference)" "$LOGS/parity-$mode-reference.log"; continue
    fi
    future=""; [ "$mode" = both ] && future=--future
    ok=1
    for scene in "$dir"/*/; do
      scene=${scene%/}
      [ -f "$scene/ref.json" ] || continue
      if ! (cd "$WT" && "$SAMPLE" --temporal-probe "$scene" --out "$scene/metal" $future) >> "$LOGS/parity-$mode-metal.log" 2>&1; then
        ok=0; fail_step "parity $mode (Metal, ${scene##*/})" "$LOGS/parity-$mode-metal.log"
      fi
    done
    [ $ok = 1 ] || continue
    if (cd "$WT" && python3 -I scripts/deblock_temporal_compare.py "$dir") > "$LOGS/parity-$mode-compare.log" 2>&1; then :; fi
    note "- parity $mode: $(tail -1 "$LOGS/parity-$mode-compare.log")"
    { grep -E "tolerance (pass|FAIL)" "$LOGS/parity-$mode-compare.log" || true; } | sed 's/^/    /' | tee -a "$SUMMARY"
  done
fi

# ---- metrics and flicker: off | 64t and off | 64b sky clips with v10 ------------------------------------------------
SKY_SPECS=("sunset sdr_t600.mkv 1408,288,1024,576" "clouds sdr_t600.mkv 2688,224,1024,576" "skyline sdr_t60.mkv 2368,32,1024,576")
VARIANTS="${LEVEL}t ${LEVEL}b"
if want metrics || want flicker; then
  mkdir -p "$OUT/metrics/clips"
  [ -d "$SKY_DIR" ] || note "- metrics/flicker: skipped, no sky clips at $SKY_DIR (set SKY_DIR)"
fi
if want metrics && [ -d "$SKY_DIR" ]; then
  say "metrics: v10 off | $VARIANTS clips ($CLIP_SECONDS s each) and full-resolution artifact metrics"
  for spec in "${SKY_SPECS[@]}"; do
    set -- $spec; name=$1; src=$2; crop=$3
    [ -f "$SKY_DIR/$src" ] || { note "- metrics $name: skipped, $SKY_DIR/$src missing"; continue; }
    for variant in $VARIANTS; do
      clip=$OUT/metrics/clips/$name-off-vs-$variant-v10.mov
      # A rerun with the same OUT keeps what is done: the study report is written only after a whole clip.
      if [ -f "$OUT/metrics/$name-$variant-metrics.json" ]; then
        note "- metrics $name ($variant): already done, kept"; continue
      fi
      if [ -s "$clip" ] && [ -f "$OUT/metrics/$name-$variant-study.json" ]; then
        echo "  $name $variant: clip already rendered, measuring only"
      else
      echo "  $name $variant: rendering"
      if ! (cd "$WT" && "$SAMPLE" --source-study "$OUT/metrics/$name-$variant-study.json" --input "$SKY_DIR/$src" \
            --crop "$crop" --from 1 --seconds "$CLIP_SECONDS" --on-deblock "$variant" --deblock-gate gradient \
            --future-chunk "$CHUNK" --future-lookahead "$LOOKAHEAD" --preset "$PRESET" --clip "$clip") \
            > "$LOGS/metrics-$name-$variant-render.log" 2>&1; then
        fail_step "render $name $variant" "$LOGS/metrics-$name-$variant-render.log"
        tail -3 "$LOGS/metrics-$name-$variant-render.log" | sed 's/^/    /' | tee -a "$SUMMARY"; continue
      fi
      fi
      if python3 -I "$WT/tools/artifact-metrics/artifact_metrics.py" "$clip" "$SKY_DIR/$src" "$crop" --from 1 \
           --frames "$METRIC_FRAMES" --json "$OUT/metrics/$name-$variant-metrics.json" > "$LOGS/metrics-$name-$variant.log" 2>&1; then
        note "- metrics $name ($variant): $(grep '^on/off' "$LOGS/metrics-$name-$variant.log" | head -1)"
      else fail_step "metrics $name $variant" "$LOGS/metrics-$name-$variant.log"; fi
    done
  done
fi
if want flicker && [ -d "$SKY_DIR" ]; then
  say "flicker: motion-compensated flicker (flicker_mc) of the same clips"
  for spec in "${SKY_SPECS[@]}"; do
    set -- $spec; name=$1; src=$2; crop=$3
    for variant in $VARIANTS; do
      clip=$OUT/metrics/clips/$name-off-vs-$variant-v10.mov
      [ -f "$clip" ] || continue
      [ -f "$OUT/metrics/$name-$variant-flicker.json" ] && { note "- flicker $name ($variant): already done, kept"; continue; }
      if python3 -I "$WT/tools/deblock-reference/flicker_mc.py" "$clip" "$SKY_DIR/$src" "$crop" --from 1 \
           --frames "$METRIC_FRAMES" --json "$OUT/metrics/$name-$variant-flicker.json" > "$LOGS/flicker-$name-$variant.log" 2>&1; then
        note "- flicker $name ($variant): $(grep '^on/off' "$LOGS/flicker-$name-$variant.log" | head -1)"
      else fail_step "flicker $name $variant" "$LOGS/flicker-$name-$variant.log"; fi
    done
  done
fi

say "done"
note ""
note "Summary: $SUMMARY"
note "Send me that file (or paste it). The worktree and local branch $LOCAL_BRANCH can be removed later with"
note "  git worktree remove $WT && git branch -D $LOCAL_BRANCH"
