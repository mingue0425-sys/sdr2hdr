#!/bin/bash
# sdr2hdr: Mac checks for merge step 16 (highlight recovery in Metal), branch highlight-recovery-merge.
#
# Steps (default: all, in this order):
#   check     tools are there (nothing is installed), and enough free space (MIN_FREE_GB, default 10)
#   setup     fetch the branches; worktree of the branch on a NEW local branch and a detached one of integration.
#             On an earlier OUT it reuses the worktrees that are still there (fast-forward, builds kept) and makes
#             again any that were deleted ("update" is another name for this step)
#   build     HDRSample, HDRBenchmark and HDRPlayer (release) on the new branch; HDRSample on integration
#   test      the step-16 Swift tests, then all Swift tests; the Python port and flicker-tool tests; port check
#   default   v10 (calibrated-v10-youtube) with recovery off: frames byte-identical to integration
#   bench     HDRBenchmark at 3840x2160: recovery 0, recovery 1, recovery 1 with the max pool off
#   flicker   real video: crops picked where highlights clip and move, recovery off | on, measured following the
#             picture's motion; once with the max-pool inside test (default) and once without (SDR2HDR_HR_MAXPOOL=0)
#   clip      one off | on clip (left | right) of the best crop, to look at in QuickTime
#
# Safety: works in NEW git worktrees under OUT, on a NEW local branch (mac-run/hr16-<time>) and a detached
# integration checkout; main, integration and your current checkout are left as they are, nothing is pushed.
# Fetching only updates origin/* references. No sudo, no installs: if a tool is missing it says what to install
# and stops. Nothing outside OUT is written. The flicker step deletes the frame dumps it made itself once they
# are measured (about 0.3 GB per crop and run), unless KEEP_DUMPS=1.
#
# Run from your sdr2hdr checkout (/Volumes/game/sdr2hdr):
#   git fetch origin highlight-recovery-merge
#   bash <(git show origin/highlight-recovery-merge:tools/highlight-recovery/mac/run-mac.sh)
# Again on an earlier run's folder (reuses what is left of it, so less space and time):
#   OUT=.build/mac-run/<that run> bash <(git show origin/highlight-recovery-merge:tools/highlight-recovery/mac/run-mac.sh)
# Your own video with moving reflections (sunlit water, chrome, car paint, night lights) is the best test:
#   FLICKER_VIDEOS="/path/a.mp4 /path/b.mkv" bash <(...)
set -euo pipefail

# ---- settings (set them in front of the command) -------------------------------------------------------------------
REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$REPO/.build/mac-run/hr16-$STAMP}
STEPS=${STEPS:-"check setup build test default bench flicker clip"}
REMOTE=${REMOTE:-origin}
HR_BRANCH=${HR_BRANCH:-highlight-recovery-merge}
INT_BRANCH=${INT_BRANCH:-integration}
METRICS_BRANCH=${METRICS_BRANCH:-upgrade-metrics}      # flicker_mc.py (motion estimate) comes from here
PRESET=${PRESET:-calibrated-v10-youtube}                # the app's "표준"
RECOVERY=${RECOVERY:-1}                                 # highlightRecovery of the on panel (0...1)
FLICKER_VIDEOS=${FLICKER_VIDEOS:-}                      # empty = Caminandes from the repository
CROPS_PER_VIDEO=${CROPS_PER_VIDEO:-2}
FLICKER_SECONDS=${FLICKER_SECONDS:-2}                   # measured seconds per crop
CROP_SIZE=${CROP_SIZE:-1024x576}
CLIP_SECONDS=${CLIP_SECONDS:-3}
FLICKER_FRAMES=${FLICKER_FRAMES:-100}                   # at most this many frames per crop (each is about 5 MB of dumps)
KEEP_DUMPS=${KEEP_DUMPS:-0}
MIN_FREE_GB=${MIN_FREE_GB:-10}                          # stop before starting when the volume has less free space

WT=$OUT/worktree
WT_INT=$OUT/worktree-integration
TOOLS=$OUT/tools
LOGS=$OUT/logs
SUMMARY=$OUT/SUMMARY.md
LOCAL_BRANCH=mac-run/hr16-$STAMP

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
note() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
want() { case " $STEPS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
fail_step() { note "- $1: FAILED (see $2)"; }

mkdir -p "$OUT/logs" "$OUT/tools"
OUT=$(cd "$OUT" && pwd)   # absolute, so a relative OUT=... still works inside the worktrees
WT=$OUT/worktree; WT_INT=$OUT/worktree-integration; TOOLS=$OUT/tools; LOGS=$OUT/logs; SUMMARY=$OUT/SUMMARY.md
cd "$REPO"
# Builds, tests and frame dumps need room; a full volume makes them fail half way with confusing errors.
free_gb() { df -k "$OUT" | awk 'NR == 2 {print int($4 / 1048576)}'; }
if [ "$(free_gb)" -lt "$MIN_FREE_GB" ]; then
  echo "Only $(free_gb) GB free on the volume holding $OUT; need about $MIN_FREE_GB GB (builds, tests and frame dumps)." >&2
  echo "Free some space, or set MIN_FREE_GB lower to try anyway. Nothing was run." >&2
  exit 1
fi
tail_log() { tail -n "${2:-6}" "$1" 2>/dev/null | sed 's/^/    /' | tee -a "$SUMMARY"; }
# Nothing here reads the keyboard: every step reads /dev/null, so ffmpeg can never switch the terminal to raw
# mode or eat typed keys. fd 3 keeps the terminal; stty sane puts it back if an earlier tool left it raw.
exec 3<&0 < /dev/null
stty sane <&3 2>/dev/null || true
[ -f "$SUMMARY" ] && echo >> "$SUMMARY"
{
  echo "# sdr2hdr step 16 (highlight recovery) Mac run $STAMP"
  echo
  echo "- checkout: $REPO (current branch $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown), left as is)"
  echo "- worktree: $WT ($REMOTE/$HR_BRANCH); integration: $WT_INT"
  echo "- steps: $STEPS; preset $PRESET; recovery $RECOVERY; free space at start: $(free_gb) GB"
  echo
} >> "$SUMMARY"

# ---- check ---------------------------------------------------------------------------------------------------------
if want check; then
  say "check: tools"
  missing=""
  [ "$(uname -s)" = Darwin ] || missing="$missing\n  - this is not macOS (uname: $(uname -s))"
  command -v git >/dev/null || missing="$missing\n  - git: install Xcode Command Line Tools (xcode-select --install)"
  command -v swift >/dev/null || missing="$missing\n  - swift: install Xcode or the Command Line Tools"
  command -v python3 >/dev/null || missing="$missing\n  - python3: install Xcode Command Line Tools"
  command -v ffmpeg >/dev/null || missing="$missing\n  - ffmpeg and ffprobe: for example  brew install ffmpeg"
  command -v ffprobe >/dev/null || missing="$missing\n  - ffprobe (comes with ffmpeg)"
  if command -v python3 >/dev/null && ! python3 -I -c 'import numpy' 2>/dev/null; then
    missing="$missing\n  - numpy for python3:  python3 -m pip install --user numpy"
  fi
  if ! git rev-parse --git-dir >/dev/null 2>&1 || [ ! -f "$REPO/Package.swift" ]; then
    missing="$missing\n  - REPO=$REPO is not the sdr2hdr checkout (run from it, or set REPO=/path/to/sdr2hdr)"
  fi
  if [ -n "$missing" ]; then
    printf 'Missing, so nothing was run:%b\n' "$missing" | tee -a "$SUMMARY"
    exit 1
  fi
  note "- tools: ok (swift $(swift --version 2>/dev/null | head -1 | sed 's/.*version \([0-9.]*\).*/\1/'), $(python3 --version), $(ffmpeg -version | head -1 | cut -d' ' -f1-3))"
fi

# ---- setup: make the worktrees, or bring an earlier run's worktrees up to date ----------------------------------
# Safe to run on an earlier OUT: a worktree that is still there is fast-forwarded (its builds are reused); one that
# was deleted is made again. "update" is the same step.
if want setup || want update; then
  say "setup: fetch $HR_BRANCH, $INT_BRANCH and $METRICS_BRANCH; make or refresh the worktrees"
  git fetch "$REMOTE" "+refs/heads/$HR_BRANCH:refs/remotes/$REMOTE/$HR_BRANCH" \
    "+refs/heads/$INT_BRANCH:refs/remotes/$REMOTE/$INT_BRANCH" \
    "+refs/heads/$METRICS_BRANCH:refs/remotes/$REMOTE/$METRICS_BRANCH"
  git worktree prune   # forget worktrees whose folders were deleted by hand
  is_wt() { [ -d "$1" ] && [ "$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" = "$(cd "$1" && pwd -P)" ]; }
  usable() { # a folder that is neither a worktree nor empty is left alone
    if [ -e "$1" ] && ! is_wt "$1" && [ -n "$(ls -A "$1" 2>/dev/null)" ]; then
      echo "$1 exists but is not a git worktree; move it away or set OUT to a new folder" >&2; exit 1
    fi
  }
  usable "$WT"; usable "$WT_INT"
  if is_wt "$WT"; then
    if git -C "$WT" merge -q --ff-only "$REMOTE/$HR_BRANCH"; then wt_how="kept, fast-forwarded"
    else wt_how="kept, has its own changes, left as is"; fi
  else
    rmdir "$WT" 2>/dev/null || true
    git worktree add -q -B "$LOCAL_BRANCH" "$WT" "$REMOTE/$HR_BRANCH"; wt_how="new, local branch $LOCAL_BRANCH"
  fi
  if is_wt "$WT_INT"; then
    git -C "$WT_INT" checkout -q --detach "$REMOTE/$INT_BRANCH"; int_how="kept"
  else
    rmdir "$WT_INT" 2>/dev/null || true
    git worktree add -q --detach "$WT_INT" "$REMOTE/$INT_BRANCH"; int_how="new"
  fi
  git show "$REMOTE/$METRICS_BRANCH:tools/deblock-reference/flicker_mc.py" > "$TOOLS/flicker_mc.py"
  note "- worktrees: $(git -C "$WT" rev-parse --short HEAD) ($HR_BRANCH, $wt_how), $(git -C "$WT_INT" rev-parse --short HEAD) ($INT_BRANCH, detached, $int_how)"
fi
[ -d "$WT" ] || { echo "no worktree at $WT (run the setup step)" >&2; exit 1; }
CAMINANDES=$WT/data_video/virgin_candidates/dvb_live_linear_caminandes_hevc_uhd_sdr_hlg/DVB_LiveLinear_03_HEVC_UHD_SDR.mp4
FLICKER_VIDEOS=${FLICKER_VIDEOS:-$CAMINANDES}
SAMPLE=$WT/.build/release/HDRSample
BENCH=$WT/.build/release/HDRBenchmark
SAMPLE_INT=$WT_INT/.build/release/HDRSample
HR=$WT/tools/highlight-recovery
export FLICKER_MC=$TOOLS/flicker_mc.py
swiftpm() { local dir=$1; shift; (cd "$dir" && TMPDIR="$dir/.build/tmp/" CLANG_MODULE_CACHE_PATH="$dir/.build/clang-module-cache" \
  swift "$@" --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security); }
mkdir -p "$WT/.build/tmp"
[ -d "$WT_INT" ] && mkdir -p "$WT_INT/.build/tmp"

# ---- build ---------------------------------------------------------------------------------------------------------
if want build; then
  say "build: HDRSample, HDRBenchmark, HDRPlayer (release) and integration's HDRSample (5-15 min)"
  ok=1
  for product in HDRSample HDRBenchmark HDRPlayer; do
    swiftpm "$WT" build -c release --product "$product" > "$LOGS/build-$product.log" 2>&1 || { ok=0; fail_step "build $product" "$LOGS/build-$product.log"; }
  done
  if [ $ok = 1 ]; then note "- build ($HR_BRANCH): ok"; else
    { grep -E "error:" "$LOGS"/build-*.log || true; } | head -10 | sed 's/^/    /' | tee -a "$SUMMARY"
    echo "The build failed; the rest needs it. Send me the first error lines above." >&2
    exit 1
  fi
  if [ -d "$WT_INT" ]; then
    if swiftpm "$WT_INT" build -c release --product HDRSample > "$LOGS/build-integration.log" 2>&1; then
      note "- build ($INT_BRANCH HDRSample): ok"
    else fail_step "build integration" "$LOGS/build-integration.log"; fi
  fi
fi

# ---- test ----------------------------------------------------------------------------------------------------------
if want test; then
  say "test: step-16 Swift tests, all Swift tests, Python tests, port check"
  # Count the test cases themselves: with a build that makes one .xctest bundle per test target, the last
  # "Executed N tests" line is only the last bundle's (0 for a bundle the filter does not touch).
  ran() { grep -cE "^Test Case '.*' passed" "$1" || true; }
  filter='HighlightRecoveryTests|SDRDeblockTests|MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests'
  if swiftpm "$WT" test --filter "$filter" > "$LOGS/swift-test-step16.log" 2>&1; then
    n=$(ran "$LOGS/swift-test-step16.log")
    if [ "$n" -gt 0 ]; then
      per=$(for c in ${filter//|/ }; do printf '%s %s, ' "$c" "$(grep -cE "^Test Case '(.*[^A-Za-z])?$c[ ./].*' passed" "$LOGS/swift-test-step16.log" || true)"; done)
      note "- swift test (step 16): passed, $n tests (${per%, })"
    else note "- swift test (step 16): no test ran (see $LOGS/swift-test-step16.log); the run of all tests below covers them"; fi
  else
    fail_step "swift test (step 16)" "$LOGS/swift-test-step16.log"
    { grep -E "error:|failed" "$LOGS/swift-test-step16.log" || true; } | head -15 | sed 's/^/    /' | tee -a "$SUMMARY"
  fi
  # testHoldOffMatchesPreChangeGolden reads golden files that only exist under .build/tmp of a checkout that
  # recorded them; copy yours into the worktree, or skip that one test when there are none.
  skip=""
  if [ -d "$REPO/.build/tmp/broad-surface-golden" ]; then
    cp -R "$REPO/.build/tmp/broad-surface-golden" "$WT/.build/tmp/"
  else skip="testHoldOffMatchesPreChangeGolden"; note "- swift test: skipping $skip (no golden files in $REPO/.build/tmp)"; fi
  if swiftpm "$WT" test ${skip:+--skip "$skip"} > "$LOGS/swift-test.log" 2>&1; then
    note "- swift test (all): passed, $(ran "$LOGS/swift-test.log") tests"
  else
    fail_step "swift test (all)" "$LOGS/swift-test.log"
    { grep -E "error:|failed" "$LOGS/swift-test.log" || true; } | head -15 | sed 's/^/    /' | tee -a "$SUMMARY"
  fi
  note "- free space after the Swift tests: $(free_gb) GB"
  for t in test_metal_port.py test_hr.py test_temporal.py test_clip_flicker.py; do
    if (cd "$HR" && python3 -I "$t") > "$LOGS/python-$t.log" 2>&1; then note "- python $t: passed"
    else fail_step "python $t" "$LOGS/python-$t.log"; fi
  done
  if (cd "$WT" && python3 -I dataset/analysis/emit_youtube_lut.py --check .) > "$LOGS/shader-check.log" 2>&1; then
    note "- shader check: $(tail -1 "$LOGS/shader-check.log")"
  else fail_step "shader check" "$LOGS/shader-check.log"; fi
fi

# ---- default: v10 with recovery off is unchanged ------------------------------------------------------------------
if want default; then
  say "default: $PRESET with recovery off, frames against $INT_BRANCH"
  if [ ! -x "$SAMPLE_INT" ]; then note "- default: skipped (no integration HDRSample; run the build step)"; else
    mkdir -p "$OUT/default"
    for spec in "832,928,1024,576 11" "2816,32,1024,576 29"; do
      set -- $spec; crop=$1; from=$2; name=${crop//,/-}
      for side in new int; do
        bin=$SAMPLE; dir=$WT; [ $side = int ] && { bin=$SAMPLE_INT; dir=$WT_INT; }
        rm -rf "$OUT/default/$name-$side"   # only this script's own folder
        (cd "$dir" && "$bin" --source-study "$OUT/default/$name-$side.json" --input "$CAMINANDES" --crop "$crop" \
           --from "$from" --seconds 1 --preset "$PRESET" --dump-dir "$OUT/default/$name-$side" --dump-frames 25) \
           > "$LOGS/default-$name-$side.log" 2>&1 || true
      done
      n=$( (find "$OUT/default/$name-new" -name 'off-*.f32' 2>/dev/null || true) | wc -l | tr -d ' ')
      if [ "$n" -gt 0 ] && diff -rq "$OUT/default/$name-new" "$OUT/default/$name-int" > "$LOGS/default-$name-diff.log" 2>&1; then
        note "- default $crop: $n frames byte-identical to $INT_BRANCH (recovery off changes nothing)"
        [ "$KEEP_DUMPS" = 1 ] || rm -rf "$OUT/default/$name-new" "$OUT/default/$name-int"
      else
        fail_step "default $crop ($n frames; differences or a failed run)" "$LOGS/default-$name-*.log"
        for side in new int; do tail_log "$LOGS/default-$name-$side.log" 3; done
        head -3 "$LOGS/default-$name-diff.log" 2>/dev/null | sed 's/^/    /' | tee -a "$SUMMARY" || true
      fi
    done
  fi
fi

# ---- bench ---------------------------------------------------------------------------------------------------------
if want bench; then
  say "bench: HDRBenchmark 3840x2160, recovery 0 / 1 / 1 without max pool"
  # cells = map width (960 = 1/4 maps at 4K, the default; 480 = 1/8, for the cost only)
  for spec in "0 1 960" "1 1 960" "1 0 960" "1 1 480"; do
    set -- $spec; r=$1; pool=$2; cells=$3
    log=$LOGS/bench-$r-$pool-$cells.log
    if env SDR2HDR_HR_MAXPOOL=$pool SDR2HDR_HR_MAP_CELLS=$cells "$BENCH" --width 3840 --height 2160 --preset "$PRESET" \
         --highlight-recovery "$r" > "$log" 2>&1; then
      note "- bench recovery $r (max pool $pool, map $cells wide): $(grep -E 'GPU p50' "$log" | head -1), $(grep -E 'GPU p95' "$log" | head -1)"
    else fail_step "bench recovery $r (max pool $pool, map $cells wide)" "$log"; tail_log "$log" 3; fi
  done
fi

# ---- flicker -------------------------------------------------------------------------------------------------------
CROPS_FILE=$OUT/flicker/crops.txt
if want flicker; then
  say "flicker: recovery off | on on real video, max pool on and off"
  mkdir -p "$OUT/flicker"
  : > "$CROPS_FILE"
  w=${CROP_SIZE%x*}; h=${CROP_SIZE#*x}
  for video in $FLICKER_VIDEOS; do
    [ -f "$video" ] || { note "- flicker: $video not found, skipped"; continue; }
    vname=$(basename "${video%.*}")
    echo "  $vname: picking crops (reads the whole video at quarter size)"
    if ! python3 -I "$HR/find_crops.py" "$video" --size "$CROP_SIZE" --seconds "$FLICKER_SECONDS" \
         --count "$CROPS_PER_VIDEO" > "$OUT/flicker/$vname-crops.txt" 2> "$LOGS/flicker-$vname-crops.log"; then
      fail_step "flicker crops $vname" "$LOGS/flicker-$vname-crops.log"; continue; fi
    [ -s "$OUT/flicker/$vname-crops.txt" ] || { note "- flicker $vname: no clipped highlights found, skipped"; continue; }
    # the crop list is read on fd 4, so nothing inside the loop can swallow its lines
    while read -r crop from <&4; do
      echo "$video $crop $from" >> "$CROPS_FILE"
      name=$vname-${crop//,/-}-$from
      fps=$(ffprobe -v error -select_streams v:0 -show_entries stream=r_frame_rate -of csv=p=0 "$video" | head -1)
      # frames and seconds: FLICKER_SECONDS, but at most FLICKER_FRAMES frames (high frame rates fill the disk)
      read -r frames seconds < <(python3 -c "import sys; n, d = (sys.argv[1] + '/1').split('/')[:2]; r = float(n) / float(d); f = min(int(round(r * float(sys.argv[2]))), int(sys.argv[3])); print(f, round(f / r, 3))" "$fps" "$FLICKER_SECONDS" "$FLICKER_FRAMES")
      dirs=""
      for pool in 1 0; do
        d=$OUT/flicker/$name-maxpool$pool
        rm -rf "$d"   # only this script's own folder
        echo "  $name: rendering $FLICKER_SECONDS s, max pool $pool"
        if (cd "$WT" && SDR2HDR_HR_MAXPOOL=$pool "$SAMPLE" --source-study "$d.json" --input "$video" --crop "$crop" \
              --from "$from" --seconds "$seconds" --preset "$PRESET" --on-recovery "$RECOVERY" \
              --dump-dir "$d" --dump-frames "$frames") > "$LOGS/flicker-$name-$pool.log" 2>&1; then dirs="$dirs $d"
        else
          fail_step "flicker render $name max pool $pool" "$LOGS/flicker-$name-$pool.log"; tail_log "$LOGS/flicker-$name-$pool.log" 4
          [ "$KEEP_DUMPS" = 1 ] || rm -rf "$d"
        fi
      done
      [ -n "$dirs" ] || continue
      if python3 -I "$HR/clip_flicker.py" --size "$CROP_SIZE" --mc "$FLICKER_MC" --json "$OUT/flicker/$name.json" $dirs \
           > "$LOGS/flicker-$name-measure.log" 2>&1; then
        note "- flicker $vname crop $crop from $from s:"
        sed 's/^/    /' "$LOGS/flicker-$name-measure.log" | tee -a "$SUMMARY"
        if [ "$KEEP_DUMPS" != 1 ]; then for d in $dirs; do rm -f "$d"/src-*.u8 "$d"/off-*.f32 "$d"/on-*.f32; rmdir "$d" 2>/dev/null || true; done; fi
      else fail_step "flicker measure $name" "$LOGS/flicker-$name-measure.log"; tail_log "$LOGS/flicker-$name-measure.log" 4; fi
    done 4< "$OUT/flicker/$vname-crops.txt"
  done
fi

# ---- clip: off | on of the best crop -------------------------------------------------------------------------------
if want clip; then
  say "clip: off | on ($CLIP_SECONDS s) of the best crop, max pool on"
  first=""
  [ -s "$CROPS_FILE" ] && first=$(head -1 "$CROPS_FILE")
  if [ -z "$first" ]; then
    first="$CAMINANDES 832,928,1024,576 11.5"
  fi
  set -- $first; video=$1; crop=$2; from=$3
  mkdir -p "$OUT/clips"
  c=$OUT/clips/$(basename "${video%.*}")-${crop//,/-}-recovery-off-vs-on.mov
  if (cd "$WT" && "$SAMPLE" --source-study "${c%.mov}.json" --input "$video" --crop "$crop" --from "$from" \
        --seconds "$CLIP_SECONDS" --preset "$PRESET" --on-recovery "$RECOVERY" --clip "$c") > "$LOGS/clip.log" 2>&1; then
    note "- clip (left off, right recovery $RECOVERY): $c"
  else fail_step clip "$LOGS/clip.log"; tail_log "$LOGS/clip.log" 4; fi
fi

{
  echo
  echo "How to read the flicker lines: on/off is the motion-followed frame-to-frame roughness of the highlight"
  echo "region with recovery on over off (1.00 = adds none). 'recovery gain rough' is the same on the brightness"
  echo "recovery adds, in 10-bit PQ codes (about 1% luminance per code near 1000 nits); '>2 codes' is the share of"
  echo "highlight pixels whose added brightness jumps by more than 2 codes from frame to frame. maxpool1 is this"
  echo "branch (default), maxpool0 the step-16 test before it."
  echo
  echo "To remove the worktrees later: git worktree remove $WT && git worktree remove $WT_INT && git branch -D $(git -C "$WT" rev-parse --abbrev-ref HEAD)"
} >> "$SUMMARY"
say "done: $SUMMARY"
cat "$SUMMARY"
