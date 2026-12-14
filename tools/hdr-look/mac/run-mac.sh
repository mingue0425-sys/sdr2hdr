#!/bin/bash
# sdr2hdr: the Mac-side steps of the recent cloud studies, in one run.
#
# ROUND picks the experiment (default highlights):
#   highlights   v10's midtones stay exactly as they are; only highlights get more room on this screen. Builds with
#                tools/hdr-look/highlights.patch (SDR2HDR_HIGHLIGHTS=off|pop|detail|pop+detail|shoulder3, default
#                off), then a blind viewing of today's v10 against the new looks. Default steps:
#                check setup build test headroom view
#   fit          the earlier round: headroom-fit patch, fit strengths 0 / 0.5 / 0.75 (all steps below)
#
#   hdr-look (this branch)   build with the headroom-fit patch, measure this screen's EDR headroom, render v10 with
#                            the real engine and compare it with the Python port, previews at fit 0 / 0.5 / 0.75,
#                            then an optional blind viewing of the three strengths in HDRPlayer
#   upgrade-metrics          full-resolution banding / blockiness / flicker of off | V-64 sky clips made with v10
#                            (and of the older v6 clips, if they are still in .build/tmp/deblock-eval/clips)
#   upgrade-bidir-deblock    motion-compensated flicker (flicker_mc) of the same clips
#   upgrade-two-pass, upgrade-highlight-offline: their Mac parts are Swift development (sidecar, export path,
#                            recovery maps), not runs, so they are only listed in the summary.
#
# Safety: works in a NEW git worktree on a NEW local branch (mac-run/hdr-look-<time>); main, integration and your
# current checkout are left as they are, nothing is pushed. It only fetches the study branches (that updates
# origin/* references, nothing else). No sudo, no installs: if a tool is missing it says what to install and stops.
# It deletes nothing. Everything it writes is under OUT (default .build/mac-run/<time>/ in your checkout).
#
# Run from your sdr2hdr checkout:
#   bash run-mac.sh                    highlights round: build, tests, then the blind viewing (about 30-60 min)
#   ROUND=fit bash run-mac.sh          the earlier fit round, full (several hours, most of it the sky-clip measures)
#   ROUND=fit QUICK=1 bash run-mac.sh  short version of the fit round
#   OUT=.build/mac-run/<time> STEPS="look view" bash run-mac.sh       redo some steps of an earlier run (same worktree)
set -euo pipefail

# ---- settings (change by setting them in front of the command, e.g. QUICK=1 bash run-mac.sh) -------------------
REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}   # your sdr2hdr checkout
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$REPO/.build/mac-run/$STAMP}                              # all results go here
ROUND=${ROUND:-highlights}                                           # highlights or fit (see the top)
case "$ROUND" in
  highlights) d_steps="check setup build test headroom view"; PATCH_NAME=highlights ;;
  fit) d_steps="check setup build test headroom look metrics flicker view"; PATCH_NAME=headroom-fit ;;
  *) echo "ROUND must be highlights or fit (got $ROUND)" >&2; exit 1 ;;
esac
STEPS=${STEPS:-$d_steps}
QUICK=${QUICK:-0}                                                    # 1 = short clips and fewer frames
REMOTE=${REMOTE:-origin}
LOOK_BRANCH=${LOOK_BRANCH:-upgrade-hdr-look}
METRICS_BRANCH=${METRICS_BRANCH:-upgrade-metrics}
FIT_STRENGTHS=${FIT_STRENGTHS:-"0 0.5 0.75"}                         # fit round; 0 = today's look
VIEW_LOOKS=${VIEW_LOOKS:-"off pop detail pop+detail shoulder3"}      # highlights round; off = today's v10
HEADROOM=${HEADROOM:-}                                               # empty = measure it (step headroom), else e.g. 2.0
DEBLOCK=${DEBLOCK:-64}                                               # compared panel of the sky clips: 64, 128, 64t or 128t (t = temporal)
TEST_FILTER=${TEST_FILTER:-}                                         # empty = all Swift tests; e.g. HeadroomFitTests
# Sky clips for the metrics steps (only on your Mac, not in git). Missing files are skipped, not an error.
SKY_DIR=${SKY_DIR:-$REPO/data_video/sky-check/BN5dc3FbY3U}
OLD_CLIPS=${OLD_CLIPS:-$REPO/.build/tmp/deblock-eval/clips}          # existing v6 off | V-64 clips, if any
# Video for the headroom measurement and the blind viewing; default is the Caminandes short in the repository.
VIEW_VIDEO=${VIEW_VIDEO:-}
VIEW_SECONDS=${VIEW_SECONDS:-40}                                     # how long each version plays
PRESET=${PRESET:-calibrated-v10-youtube}

if [ "$QUICK" = 1 ]; then d_clip=5; d_frames=300; d_look=2; else d_clip=20; d_frames=1200; d_look=4; fi
CLIP_SECONDS=${CLIP_SECONDS:-$d_clip}      # length of each rendered sky clip
METRIC_FRAMES=${METRIC_FRAMES:-$d_frames}  # frames measured per sky clip
LOOK_SECONDS=${LOOK_SECONDS:-$d_look}      # length of each Caminandes crop clip

WT=$OUT/worktree
TOOLS=$OUT/tools
LOGS=$OUT/logs
SUMMARY=$OUT/SUMMARY.md
LOCAL_BRANCH=mac-run/$ROUND-$STAMP

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
note() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
want() { case " $STEPS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
fail_step() { note "- $1: FAILED (see $2)"; }

mkdir -p "$OUT" "$LOGS"
cd "$REPO"
# Keep the terminal for the view step only (fd 3). Every other step reads /dev/null, so ffmpeg (run inside the
# Python tools) can never switch the terminal to raw mode or eat typed keys; that left Enter doing nothing before.
exec 3<&0 < /dev/null
[ -f "$SUMMARY" ] && echo >> "$SUMMARY"   # a rerun with the same OUT adds to the summary
{
  echo "# sdr2hdr Mac run $STAMP"
  echo
  echo "- checkout: $REPO (current branch $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown), left as is)"
  echo "- worktree: $WT"
  echo "- round: $ROUND, quick: $QUICK, steps: $STEPS"
  echo
} >> "$SUMMARY"

# ---- check: tools, without installing anything --------------------------------------------------------------------
if want check; then
  say "check: tools"
  missing=""
  [ "$(uname -s)" = Darwin ] || missing="$missing\n  - this is not macOS (uname: $(uname -s))"
  command -v git >/dev/null || missing="$missing\n  - git: install Xcode Command Line Tools (xcode-select --install)"
  command -v swift >/dev/null || missing="$missing\n  - swift: install Xcode or the Command Line Tools"
  command -v python3 >/dev/null || missing="$missing\n  - python3: install Xcode Command Line Tools"
  command -v ffmpeg >/dev/null || missing="$missing\n  - ffmpeg and ffprobe: for example  brew install ffmpeg"
  command -v ffprobe >/dev/null || missing="$missing\n  - ffprobe (comes with ffmpeg)"
  if command -v python3 >/dev/null && ! python3 -c 'import numpy, PIL' 2>/dev/null; then
    missing="$missing\n  - numpy and Pillow for python3:  python3 -m pip install --user numpy pillow"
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

# ---- setup: fetch, new worktree on a new local branch, patch, study tools ------------------------------------------
if want setup; then
  say "setup: fetch $LOOK_BRANCH and $METRICS_BRANCH, new worktree"
  # explicit refspecs, so this also works in a single-branch clone; only $REMOTE/* references change
  git fetch "$REMOTE" "+refs/heads/$LOOK_BRANCH:refs/remotes/$REMOTE/$LOOK_BRANCH" \
    "+refs/heads/$METRICS_BRANCH:refs/remotes/$REMOTE/$METRICS_BRANCH"
  if [ -e "$WT" ]; then echo "$WT already exists; set OUT to a new folder" >&2; exit 1; fi
  git worktree add -b "$LOCAL_BRANCH" "$WT" "$REMOTE/$LOOK_BRANCH"
  (cd "$WT" && git apply --check "tools/hdr-look/$PATCH_NAME.patch") ||
    { echo "the $PATCH_NAME patch does not apply to $REMOTE/$LOOK_BRANCH; nothing else was changed" >&2; exit 1; }
  (cd "$WT" && git apply "tools/hdr-look/$PATCH_NAME.patch" &&
     git add -A Sources Tests &&
     git -c user.name="sdr2hdr mac-run" -c user.email="mac-run@localhost" commit -q --no-verify \
       -m "experiment: $PATCH_NAME patch in the presentation pass (off unless its environment variable is set)")
  note "- $PATCH_NAME patch: applied and committed on $LOCAL_BRANCH (local only)"
  mkdir -p "$TOOLS/artifact-metrics" "$TOOLS/deblock-reference"
  git show "$REMOTE/$METRICS_BRANCH:tools/artifact-metrics/artifact_metrics.py" > "$TOOLS/artifact-metrics/artifact_metrics.py"
  git show "$REMOTE/$METRICS_BRANCH:tools/deblock-reference/flicker_mc.py" > "$TOOLS/deblock-reference/flicker_mc.py"
  note "- study tools copied from $METRICS_BRANCH into $TOOLS"
fi
[ -d "$WT" ] || { echo "no worktree at $WT (run the setup step, or set OUT to an earlier run)" >&2; exit 1; }
CAMINANDES=$WT/data_video/virgin_candidates/dvb_live_linear_caminandes_hevc_uhd_sdr_hlg/DVB_LiveLinear_03_HEVC_UHD_SDR.mp4
VIEW_VIDEO=${VIEW_VIDEO:-$CAMINANDES}
SAMPLE=$WT/.build/release/HDRSample
PLAYER=$WT/.build/release/HDRPlayer
swiftpm() { (cd "$WT" && TMPDIR="$WT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$WT/.build/clang-module-cache" \
  swift "$@" --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security); }
mkdir -p "$WT/.build/tmp"

# ---- build ----------------------------------------------------------------------------------------------------------
if want build; then
  say "build: HDRSample and HDRPlayer (release, with the $PATCH_NAME patch)"
  ok=1
  for product in HDRSample HDRPlayer; do
    if ! swiftpm build -c release --product "$product" > "$LOGS/build-$product.log" 2>&1; then ok=0; fi
  done
  if [ $ok = 1 ]; then note "- build: ok"; else
    fail_step build "$LOGS/build-*.log"
    echo "The build failed; the rest needs it. If the error is in HDRPresentationRenderer.swift or Presentation.metal," >&2
    echo "the patch is the cause: send me the first error lines of $LOGS/build-*.log." >&2
    exit 1
  fi
fi

# ---- test -----------------------------------------------------------------------------------------------------------
if want test; then
  say "test: Swift tests${TEST_FILTER:+ ($TEST_FILTER)} and the Python hdr-look tests"
  # testHoldOffMatchesPreChangeGolden reads golden files that only exist under .build/tmp of a checkout that
  # recorded them; copy yours into the worktree, or skip that one test when there are none.
  skip=""
  if [ -d "$REPO/.build/tmp/broad-surface-golden" ]; then
    mkdir -p "$WT/.build/tmp" && cp -R "$REPO/.build/tmp/broad-surface-golden" "$WT/.build/tmp/"
  else skip="testHoldOffMatchesPreChangeGolden"; note "- swift test: skipping $skip (no golden files in $REPO/.build/tmp)"; fi
  if swiftpm test ${TEST_FILTER:+--filter "$TEST_FILTER"} ${skip:+--skip "$skip"} > "$LOGS/swift-test.log" 2>&1; then
    note "- swift test: passed ($(grep -Eo 'Executed [0-9]+ tests?' "$LOGS/swift-test.log" | tail -1))"
  else
    fail_step "swift test" "$LOGS/swift-test.log"
    { grep -E "error:|failed" "$LOGS/swift-test.log" || true; } | head -15 | sed 's/^/    /' | tee -a "$SUMMARY"
  fi
  if (cd "$WT" && python3 -I tools/hdr-look/test_hdr_look.py) > "$LOGS/python-test.log" 2>&1; then
    note "- python hdr-look tests: passed"
  else fail_step "python hdr-look tests" "$LOGS/python-test.log"; fi
fi

# ---- headroom: what this screen gives now -------------------------------------------------------------------------
if want headroom && [ -z "$HEADROOM" ]; then
  say "headroom: HDRPlayer plays ${VIEW_VIDEO##*/} for 15 s to read this screen's EDR headroom"
  echo "A player window opens and closes by itself. Keep the brightness where you normally watch."
  # both patches log display=<headroom> while their variable is set (off / 0 changes nothing on screen)
  if [ "$ROUND" = highlights ]; then lookvar=SDR2HDR_HIGHLIGHTS; lookval=off; else lookvar=SDR2HDR_HEADROOM_FIT; lookval=0.75; fi
  env "$lookvar=$lookval" "$PLAYER" "$VIEW_VIDEO" --preset "$PRESET" --play-for 15 < /dev/null > "$LOGS/headroom.log" 2>&1 || true
  HEADROOM=$(grep -Eo 'display=[0-9.]+' "$LOGS/headroom.log" | cut -d= -f2 | sort -n |
             awk '{a[NR]=$1} END {if (NR) print a[int((NR+1)/2)]}' || true)
  if [ -n "$HEADROOM" ]; then note "- measured EDR headroom (median over the playback): $HEADROOM"
  else note "- headroom: not read (no display= lines in $LOGS/headroom.log; EDR may be off). Using 2.0"; fi
fi
# a rerun with the same OUT and without the headroom step reuses the earlier measurement
if [ -z "$HEADROOM" ] && [ -s "$OUT/headroom.txt" ]; then HEADROOM=$(cat "$OUT/headroom.txt"); fi
HEADROOM=${HEADROOM:-2.0}
echo "$HEADROOM" > "$OUT/headroom.txt"

# ---- look: real engine output vs the Python port, previews per strength --------------------------------------------
if want look && [ "$ROUND" = highlights ]; then
  note "- look: the fit previews belong to ROUND=fit; the highlight looks were measured in the cloud (tools/hdr-look/highlights.py)"
elif want look; then
  say "look: v10 clips of three Caminandes crops, then previews at fit $FIT_STRENGTHS, headroom $HEADROOM"
  mkdir -p "$OUT/hdr-look/clips"
  strengths=$(echo "$FIT_STRENGTHS" | tr ' ' ',')
  frames=$(awk -v s="$LOOK_SECONDS" 'BEGIN {print int(s * 50)}')
  # crops start on the 32-pixel grid (HDRSample requires it)
  for spec in "snow 1408,800,1024,576 30" "title-sky 2592,1440,1024,576 26" "dark-sky 1408,416,1024,576 24"; do
    set -- $spec
    name=$1; crop=$2; from=$3
    clip=$OUT/hdr-look/clips/$name-v10.mov
    echo "  $name: rendering $LOOK_SECONDS s with the engine"
    # mac_compare.py lives in this script's branch: take the newest one, so a rerun on an older worktree gets fixes
    git show "$REMOTE/$LOOK_BRANCH:tools/hdr-look/mac_compare.py" > "$WT/tools/hdr-look/mac_compare.py" 2>/dev/null || true
    if ! (cd "$WT" && "$SAMPLE" --source-study "$OUT/hdr-look/clips/$name-study.json" --input "$CAMINANDES" \
          --crop "$crop" --from "$from" --seconds "$LOOK_SECONDS" --preset "$PRESET" --on-deblock 0 --clip "$clip") \
          > "$LOGS/look-$name.log" 2>&1; then
      fail_step "look $name (engine render)" "$LOGS/look-$name.log"
      tail -5 "$LOGS/look-$name.log" | sed 's/^/    /' | tee -a "$SUMMARY"
    elif ! (cd "$WT" && python3 -I tools/hdr-look/mac_compare.py "$clip" "$CAMINANDES" "$crop" --from "$from" \
          --frames "$frames" --headroom "$HEADROOM" --strengths "$strengths" --name "$name" --out "$OUT/hdr-look") \
          >> "$LOGS/look-$name.log" 2>&1; then
      fail_step "look $name (comparison, after a good render)" "$LOGS/look-$name.log"
      tail -5 "$LOGS/look-$name.log" | sed 's/^/    /' | tee -a "$SUMMARY"
    else
      tail -4 "$LOGS/look-$name.log" | sed 's/^/    /' | tee -a "$SUMMARY"
    fi
  done
  note "- previews: $OUT/hdr-look/*_preview_H$HEADROOM.png (left to right: SDR, then each strength)"
fi

# ---- metrics and flicker: off | V-64 sky clips with v10 (and old v6 clips) -----------------------------------------
# name, source file in SKY_DIR, crop (same crops as the earlier deblock-eval clips)
SKY_SPECS=("sunset sdr_t600.mkv 1408,288,1024,576" "clouds sdr_t600.mkv 2688,224,1024,576" "skyline sdr_t60.mkv 2368,32,1024,576")
if want metrics || want flicker; then
  mkdir -p "$OUT/metrics/clips"
  if [ ! -d "$SKY_DIR" ]; then note "- metrics/flicker: skipped, no sky clips at $SKY_DIR (set SKY_DIR)"; fi
fi
if want metrics && [ -d "$SKY_DIR" ]; then
  say "metrics: v10 off | deblock-$DEBLOCK clips ($CLIP_SECONDS s each) and full-resolution artifact metrics"
  for spec in "${SKY_SPECS[@]}"; do
    set -- $spec; name=$1; src=$2; crop=$3
    [ -f "$SKY_DIR/$src" ] || { note "- metrics $name: skipped, $SKY_DIR/$src missing"; continue; }
    clip=$OUT/metrics/clips/$name-off-vs-$DEBLOCK-v10.mov
    echo "  $name: rendering (10-30 min for 20 s)"
    if (cd "$WT" && "$SAMPLE" --source-study "$OUT/metrics/$name-v10-study.json" --input "$SKY_DIR/$src" \
          --crop "$crop" --from 1 --seconds "$CLIP_SECONDS" --on-deblock "$DEBLOCK" --deblock-gate gradient \
          --preset "$PRESET" --clip "$clip") > "$LOGS/metrics-$name-render.log" 2>&1; then :; else
      fail_step "render $name" "$LOGS/metrics-$name-render.log"; continue; fi
    for kind in v10 v6; do
      c=$clip; [ $kind = v6 ] && { [ "$DEBLOCK" = 64 ] || continue; c=$OLD_CLIPS/$name-off-vs-v64.mov; }
      [ -f "$c" ] || continue
      if python3 -I "$TOOLS/artifact-metrics/artifact_metrics.py" "$c" "$SKY_DIR/$src" "$crop" --from 1 \
           --frames "$METRIC_FRAMES" --json "$OUT/metrics/$name-$kind-metrics.json" > "$LOGS/metrics-$name-$kind.log" 2>&1; then
        note "- metrics $name ($kind): $(grep '^on/off' "$LOGS/metrics-$name-$kind.log" | head -1)"
      else fail_step "metrics $name $kind" "$LOGS/metrics-$name-$kind.log"; fi
    done
  done
fi
if want flicker && [ -d "$SKY_DIR" ]; then
  say "flicker: motion-compensated flicker (flicker_mc) of the same clips"
  for spec in "${SKY_SPECS[@]}"; do
    set -- $spec; name=$1; src=$2; crop=$3
    [ -f "$SKY_DIR/$src" ] || continue
    for kind in v10 v6; do
      c=$OUT/metrics/clips/$name-off-vs-$DEBLOCK-v10.mov; [ $kind = v6 ] && { [ "$DEBLOCK" = 64 ] || continue; c=$OLD_CLIPS/$name-off-vs-v64.mov; }
      [ -f "$c" ] || continue
      if python3 -I "$TOOLS/deblock-reference/flicker_mc.py" "$c" "$SKY_DIR/$src" "$crop" --from 1 \
           --frames "$METRIC_FRAMES" --json "$OUT/metrics/$name-$kind-flicker.json" > "$LOGS/flicker-$name-$kind.log" 2>&1; then
        note "- flicker $name ($kind): $(grep '^on/off' "$LOGS/flicker-$name-$kind.log" | head -1)"
      else fail_step "flicker $name $kind" "$LOGS/flicker-$name-$kind.log"; fi
    done
  done
fi

# ---- view: blind viewing of the fit strengths -------------------------------------------------------------------
if want view; then
  if [ ! -t 3 ]; then note "- view: skipped (needs a terminal to type scores)"; else
    stty sane <&3 2>/dev/null || true   # undo any raw mode an earlier tool left behind
    if [ "$ROUND" = highlights ]; then versions=$VIEW_LOOKS; viewvar=SDR2HDR_HIGHLIGHTS; else versions=$FIT_STRENGTHS; viewvar=SDR2HDR_HEADROOM_FIT; fi
    say "view: blind viewing of $versions in HDRPlayer"
    echo "Each version plays ${VIEW_SECONDS} s, shown only by number. After each one, type a score 1-5"
    echo "(5 = looks most like HDR and still natural). Press Enter to start, or type s and Enter to skip."
    go=""; read -r go <&3 || go=s
    case "$go" in s|S|ㄴ) go=s ;; esac   # ㄴ = the s key with the Korean input source
    if [ "$go" = s ]; then note "- view: skipped"; else
      mkdir -p "$OUT/view"
      scores=$OUT/view/scores-$STAMP.txt   # one file per viewing, so a rerun never mixes with an earlier one
      order=$(python3 -c 'import random,sys; a=sys.argv[1:]; random.shuffle(a); print(" ".join(a))' $versions)
      echo "$order" > "$OUT/view/order-$STAMP-do-not-open-until-done.txt"
      i=0
      for s in $order; do
        i=$((i + 1))
        echo "  version $i playing (keys typed now are ignored; the score prompt comes after the window closes)..."
        stty -echo <&3 2>/dev/null || true
        t0=$(date +%s)
        env "$viewvar=$s" "$PLAYER" "$VIEW_VIDEO" --preset "$PRESET" --play-for "$VIEW_SECONDS" \
          < /dev/null > "$LOGS/view-$STAMP-$i.log" 2>&1 || true
        echo "seconds=$(( $(date +%s) - t0 ))" >> "$LOGS/view-$STAMP-$i.log"
        # drop anything typed while it played, so it can never become this version's score
        python3 -c 'import termios; termios.tcflush(3, termios.TCIFLUSH)' 2>/dev/null || true
        stty echo <&3 2>/dev/null || true
        score=""
        while ! echo "$score" | grep -Eq '^[1-5]$'; do
          printf '  score for version %s (1-5): ' "$i"; read -r score <&3 || { echo; echo "no input; stopping" >&2; exit 1; }
        done
        echo "$i $s $score" >> "$scores"
      done
      note "- view $STAMP (number, version, score; off / 0 = today's v10):"
      sed 's/^/    /' "$scores" | tee -a "$SUMMARY"
      if [ "$ROUND" = highlights ]; then
        # What the player actually showed, over the whole playback. Its first line comes from the first frame,
        # before the video and EDR are ready (display=1, look off), so it says nothing about the look.
        i=0
        for s in $order; do
          i=$((i + 1)); f=$LOGS/view-$STAMP-$i.log
          tally=$(grep '^highlights mode=' "$f" | sed 1d | awk '{print $2, $NF}' | sort | uniq -c |
                  awk '{printf "%s%s %s x%s", (NR > 1 ? ", " : ""), $2, $3, $1}')
          disp=$(grep -Eo 'display=[0-9.]+' "$f" | sed 1d | cut -d= -f2 | sort -n |
                 awk '{a[NR]=$1} END {if (NR) print a[int((NR+1)/2)]}')
          note "    version $i ($s): played $(grep -Eo 'seconds=[0-9]+' "$f" | cut -d= -f2) s, display ${disp:-?}, ${tally:-no highlights lines}"
        done
      fi
    fi
  fi
fi

{
  echo
  echo "## Not run here (Swift work, not a run)"
  echo "- upgrade-two-pass: scene sidecar and two-pass HDR export (docs/HDR_EXPORT_TWO_PASS_DESIGN.md)"
  echo "- upgrade-highlight-offline: full-resolution recovery maps and gain filter in an export path"
  echo "- upgrade-bidir-deblock: Metal backward pass in the offline converter"
  echo
  echo "To remove the worktree later: git worktree remove $WT && git branch -D $(git -C "$WT" rev-parse --abbrev-ref HEAD)"
} >> "$SUMMARY"
say "done: $SUMMARY"
cat "$SUMMARY"
