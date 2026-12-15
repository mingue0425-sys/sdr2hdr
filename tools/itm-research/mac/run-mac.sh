#!/bin/bash
# sdr2hdr: Mac side of the SDR->HDR research round (branch research-itm, docs/ITM_RESEARCH.md).
#
# What it does: builds HDRPlayer with tools/itm-research/topcolour.patch ("colour-preserving top": where the
# brightest channel of a highlight would pass this screen's ceiling, the whole pixel is scaled down a little instead
# of being pulled toward white; v10's midtones are untouched), then a blind viewing of today's v10 (off) against
# strengths 0.5 and 1 on a test clip with bright saturated light (sunset, neon, fire, flowers, night street).
# SDR2HDR_TOPCOLOUR=off|0.5|1 picks the look; unset = today's presentation, byte for byte.
#
# Steps (STEPS, default all): check space screen setup build test clip headroom view
#   space     free space on this drive and the size of earlier runs; stops when there is too little
#   screen    this screen's EDR headroom now / at most / reference, and the Mac model (tells whether 2.0 is a cap)
#   setup     reuses the newest earlier run's worktree and its .build folder (an incremental build, small), or
#             makes a new, sparse worktree without results/ (a full build) when there is none
#   build     HDRPlayer, release
#   test      TopColourLookTests (Swift) and the Python tests of tools/itm-research
#   clip      makes the 40 s test clip with tools/itm-research/make_clip.py (about 10 MB; skipped when VIEW_VIDEO is set)
#   headroom  plays the clip 15 s to read the headroom the player really gets
#   view      blind viewing: each version 40 s, shown only by number, score 1-5
#
# Disk: reusing an earlier build needs roughly 0.3-1 GB more (the changed modules are rebuilt); a fresh worktree
# and build need roughly 2-4 GB (estimate: Swift and Metal cannot be built in the cloud, so it was not measured).
# The space step prints the real numbers before and after.
#
# Safety: new LOCAL branch only (mac-run/itm-<time>); main, integration and your current checkout stay as they are,
# nothing is pushed, nothing is installed, nothing is deleted. Reusing an earlier worktree switches that worktree to
# the new branch; its old branch stays, and the summary prints the command to switch it back.
#
# Run from your sdr2hdr checkout:
#   git fetch origin research-itm && git show origin/research-itm:tools/itm-research/mac/run-mac.sh > /tmp/run-itm.sh
#   bash /tmp/run-itm.sh
#   VIEW_VIDEO=~/Movies/my-sunset.mp4 bash /tmp/run-itm.sh     your own clip with sunsets, neon or fire
#   OUT=.build/mac-run/itm-<time> STEPS="view" bash /tmp/run-itm.sh   view again with the same build
set -euo pipefail

REPO=${REPO:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
STAMP=$(date +%Y%m%d-%H%M%S)
OUT=${OUT:-$REPO/.build/mac-run/itm-$STAMP}
STEPS=${STEPS:-"check space screen setup build test clip headroom view"}
REMOTE=${REMOTE:-origin}
BRANCH=${BRANCH:-research-itm}
REUSE=${REUSE:-auto}                     # auto = reuse the newest earlier run's worktree; 0 = always a new one
MIN_FREE_GB=${MIN_FREE_GB:-}             # empty = 2 when reusing, 5 for a new worktree
VIEW_LOOKS=${VIEW_LOOKS:-"off 0.5 1"}    # off = today's v10
VIEW_VIDEO=${VIEW_VIDEO:-}
VIEW_SECONDS=${VIEW_SECONDS:-40}
CLIP_SECONDS=${CLIP_SECONDS:-8}          # per scene, 5 scenes
HEADROOM=${HEADROOM:-}
PRESET=${PRESET:-calibrated-v10-youtube}
TEST_FILTER=${TEST_FILTER:-TopColourLookTests}

LOGS=$OUT/logs
SUMMARY=$OUT/SUMMARY.md
LOCAL_BRANCH=mac-run/itm-$STAMP
say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
note() { printf '%s\n' "$*" | tee -a "$SUMMARY"; }
want() { case " $STEPS " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }
fail_step() { note "- $1: FAILED (see $2)"; }
free_gb() { df -Pk "$1" | awk 'NR==2 {printf "%.1f", $4 / 1048576}'; }

mkdir -p "$OUT" "$LOGS"
cd "$REPO"
exec 3<&0 < /dev/null    # the terminal is only for the view step (fd 3)
[ -f "$SUMMARY" ] && echo >> "$SUMMARY"
{
  echo "# sdr2hdr research-itm Mac run $STAMP"
  echo
  echo "- checkout: $REPO (current branch $(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo unknown), left as is)"
  echo "- steps: $STEPS"
  echo
} >> "$SUMMARY"

# The worktree this run uses is remembered in OUT, so a rerun with the same OUT finds it.
WT=""
[ -s "$OUT/worktree.txt" ] && WT=$(cat "$OUT/worktree.txt")

# Newest earlier worktree under .build/mac-run that has a release build and no uncommitted changes.
find_reusable() {
  local best="" best_t=0 path t
  while IFS= read -r path; do
    case "$path" in "$REPO"/.build/mac-run/*/worktree) ;; *) continue ;; esac
    [ -x "$path/.build/release/HDRPlayer" ] || continue
    [ -z "$(git -C "$path" status --porcelain --untracked-files=no 2>/dev/null)" ] || continue
    t=$(stat -f %m "$path/.build/release/HDRPlayer" 2>/dev/null || echo 0)
    if [ "$t" -gt "$best_t" ]; then best=$path; best_t=$t; fi
  done < <(git worktree list --porcelain | sed -n 's/^worktree //p')
  echo "$best"
}

# ---- check --------------------------------------------------------------------------------------------------------
if want check; then
  say "check: tools"
  missing=""
  [ "$(uname -s)" = Darwin ] || missing="$missing\n  - this is not macOS"
  command -v swift >/dev/null || missing="$missing\n  - swift: install Xcode or the Command Line Tools"
  command -v python3 >/dev/null || missing="$missing\n  - python3: install the Command Line Tools"
  command -v ffmpeg >/dev/null || missing="$missing\n  - ffmpeg: for example  brew install ffmpeg"
  if command -v python3 >/dev/null && ! python3 -c 'import numpy' 2>/dev/null; then
    missing="$missing\n  - numpy for python3:  python3 -m pip install --user numpy"
  fi
  [ -f "$REPO/Package.swift" ] || missing="$missing\n  - REPO=$REPO is not the sdr2hdr checkout"
  if [ -n "$missing" ]; then printf 'Missing, so nothing was run:%b\n' "$missing" | tee -a "$SUMMARY"; exit 1; fi
  note "- tools: ok ($(swift --version 2>/dev/null | head -1 | sed 's/.*version \([0-9.]*\).*/swift \1/'), $(python3 --version), $(ffmpeg -version | head -1 | cut -d' ' -f1-3))"
fi

# ---- space --------------------------------------------------------------------------------------------------------
REUSED=""
if [ -z "$WT" ] && [ "$REUSE" != 0 ]; then REUSED=$(find_reusable); fi
if want space; then
  say "space: free space and earlier runs"
  free=$(free_gb "$REPO")
  runs=$(du -sh "$REPO/.build/mac-run" 2>/dev/null | cut -f1 || echo 0)
  need=${MIN_FREE_GB:-$([ -n "$WT$REUSED" ] && echo 2 || echo 5)}
  note "- free on this drive: $free GB; earlier runs in .build/mac-run: ${runs:-none}"
  if [ -n "$WT" ]; then note "- worktree from this OUT: $WT"
  elif [ -n "$REUSED" ]; then note "- will reuse $REUSED and its build folder ($(du -sh "$REUSED/.build" | cut -f1))"
  else note "- no earlier build to reuse: a new sparse worktree and a full build"; fi
  if awk -v f="$free" -v n="$need" 'BEGIN {exit !(f < n)}'; then
    note "- stopped: less than $need GB free. Nothing was changed. Free some space, or set MIN_FREE_GB lower at your own risk."
    exit 1
  fi
fi

# ---- screen: what this screen can give -------------------------------------------------------------------------
if want screen; then
  say "screen: EDR headroom of each screen"
  cat > "$OUT/screen.swift" <<'SWIFT'
import AppKit
for (i, s) in NSScreen.screens.enumerated() {
    let now = s.maximumExtendedDynamicRangeColorComponentValue
    let potential = s.maximumPotentialExtendedDynamicRangeColorComponentValue
    let reference = s.maximumReferenceExtendedDynamicRangeColorComponentValue
    print("screen \(i) \(s.localizedName): now=\(String(format: "%.3f", now)) potential=\(String(format: "%.3f", potential)) reference=\(String(format: "%.3f", reference))")
}
SWIFT
  cache=${WT:-$REUSED}
  cache=${cache:+$cache/.build/clang-module-cache}
  if (CLANG_MODULE_CACHE_PATH=${cache:-$OUT/module-cache} swift "$OUT/screen.swift") > "$LOGS/screen.log" 2>&1; then
    sed 's/^/    /' "$LOGS/screen.log" | tee -a "$SUMMARY"
    note "    model: $(sysctl -n hw.model 2>/dev/null || echo unknown)"
    potential=$(grep -Eo 'potential=[0-9.]+' "$LOGS/screen.log" | head -1 | cut -d= -f2)
    if [ -n "$potential" ] && awk -v p="$potential" 'BEGIN {exit !(p <= 2.05)}'; then
      note "    -> at most 2x: this screen's headroom is capped at 2.0 (not an XDR panel); brightness cannot open more."
    elif [ -n "$potential" ]; then
      note "    -> up to ${potential}x: lowering the screen brightness gives more headroom; try the view step at a lower brightness too."
    fi
  else fail_step screen "$LOGS/screen.log"; fi
  if [ -d "$OUT/module-cache" ]; then note "    (module cache for this step: $OUT/module-cache, $(du -sh "$OUT/module-cache" | cut -f1); safe to delete)"; fi
fi

# ---- setup --------------------------------------------------------------------------------------------------------
if want setup && [ -z "$WT" ]; then
  say "setup: fetch $BRANCH, worktree on a new local branch, patch"
  git fetch "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH"
  if [ -n "$REUSED" ]; then
    WT=$REUSED
    old=$(git -C "$WT" rev-parse --abbrev-ref HEAD)
    git -C "$WT" checkout -q -b "$LOCAL_BRANCH" "$REMOTE/$BRANCH"
    note "- reused worktree $WT (its .build stays; it was on $old, which is kept)"
    echo "git -C $WT checkout $old" > "$OUT/switch-back.txt"
  else
    WT=$OUT/worktree
    git worktree add --no-checkout -b "$LOCAL_BRANCH" "$WT" "$REMOTE/$BRANCH"
    # results/ (about 1 GB of study files) is not needed to build or for these tests
    git -C "$WT" sparse-checkout set --no-cone '/*' '!/results/'
    git -C "$WT" checkout -q
    note "- new sparse worktree $WT (without results/)"
  fi
  (cd "$WT" && git apply --check tools/itm-research/topcolour.patch) ||
    { echo "the patch does not apply to $REMOTE/$BRANCH" >&2; exit 1; }
  (cd "$WT" && git apply tools/itm-research/topcolour.patch && git add -A Sources Tests &&
     git -c user.name="sdr2hdr mac-run" -c user.email="mac-run@localhost" commit -q --no-verify \
       -m "experiment: colour-preserving top in the presentation pass (off unless SDR2HDR_TOPCOLOUR is set)")
  note "- topcolour patch applied and committed on $LOCAL_BRANCH (local only)"
  echo "$WT" > "$OUT/worktree.txt"
fi
[ -n "$WT" ] && [ -d "$WT" ] || { echo "no worktree (run the setup step, or set OUT to an earlier itm run)" >&2; exit 1; }
PLAYER=$WT/.build/release/HDRPlayer
swiftpm() { (cd "$WT" && TMPDIR="$WT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$WT/.build/clang-module-cache" \
  swift "$@" --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security); }
mkdir -p "$WT/.build/tmp"

# ---- build --------------------------------------------------------------------------------------------------------
if want build; then
  say "build: HDRPlayer (release, with the topcolour patch)"
  before=$(du -sk "$WT/.build" 2>/dev/null | cut -f1 || echo 0)
  if swiftpm build -c release --product HDRPlayer > "$LOGS/build.log" 2>&1; then
    after=$(du -sk "$WT/.build" | cut -f1)
    note "- build: ok (.build grew by $(( (after - before) / 1024 )) MB; free now $(free_gb "$REPO") GB)"
  else
    fail_step build "$LOGS/build.log"
    { grep -E "error:" "$LOGS/build.log" || true; } | head -8 | sed 's/^/    /' | tee -a "$SUMMARY"
    echo "If the error is in HDRPresentationRenderer.swift or Presentation.metal, the patch is the cause:" >&2
    echo "send me the first error lines of $LOGS/build.log." >&2
    exit 1
  fi
fi

# ---- test ---------------------------------------------------------------------------------------------------------
if want test; then
  say "test: $TEST_FILTER and the Python research tests"
  if swiftpm test --filter "$TEST_FILTER" > "$LOGS/swift-test.log" 2>&1; then
    note "- swift test $TEST_FILTER: passed; $(grep -E '^topcolour orange' "$LOGS/swift-test.log" | head -1)"
  else
    fail_step "swift test" "$LOGS/swift-test.log"
    { grep -E "error:|failed" "$LOGS/swift-test.log" || true; } | head -10 | sed 's/^/    /' | tee -a "$SUMMARY"
  fi
  if (cd "$WT" && python3 -I tools/itm-research/test_itm.py) > "$LOGS/python-test.log" 2>&1; then
    note "- python research tests: passed"
  else fail_step "python research tests" "$LOGS/python-test.log"; fi
fi

# ---- clip ---------------------------------------------------------------------------------------------------------
CLIP=$OUT/itm-test-clip.mp4
if [ -z "$VIEW_VIDEO" ]; then
  if want clip && [ ! -s "$CLIP" ]; then
    say "clip: making the test clip (5 scenes x $CLIP_SECONDS s; a few minutes)"
    if (cd "$WT" && python3 -I tools/itm-research/make_clip.py "$CLIP" --seconds "$CLIP_SECONDS") > "$LOGS/clip.log" 2>&1; then
      note "- clip: $(tail -1 "$LOGS/clip.log")"
    else fail_step clip "$LOGS/clip.log"; exit 1; fi
  fi
  VIEW_VIDEO=$CLIP
fi

# ---- headroom -----------------------------------------------------------------------------------------------------
if want headroom && [ -z "$HEADROOM" ] && [ -s "$VIEW_VIDEO" ]; then
  say "headroom: HDRPlayer plays ${VIEW_VIDEO##*/} for 15 s"
  echo "A player window opens and closes by itself. Keep the brightness where you normally watch."
  SDR2HDR_TOPCOLOUR=off "$PLAYER" "$VIEW_VIDEO" --preset "$PRESET" --play-for 15 < /dev/null > "$LOGS/headroom.log" 2>&1 || true
  HEADROOM=$(grep -Eo 'display=[0-9.]+' "$LOGS/headroom.log" | sed 1d | cut -d= -f2 | sort -n |
             awk '{a[NR]=$1} END {if (NR) print a[int((NR+1)/2)]}' || true)
  if [ -n "$HEADROOM" ]; then note "- headroom while playing (median): $HEADROOM"
  else note "- headroom: not read (no display= lines in $LOGS/headroom.log)"; fi
fi

# ---- view ---------------------------------------------------------------------------------------------------------
if want view; then
  if [ ! -t 3 ]; then note "- view: skipped (needs a terminal to type scores)"
  elif [ ! -s "$VIEW_VIDEO" ]; then note "- view: skipped (no video at $VIEW_VIDEO)"
  else
    stty sane <&3 2>/dev/null || true
    say "view: blind viewing of $VIEW_LOOKS on ${VIEW_VIDEO##*/}"
    echo "Each version plays ${VIEW_SECONDS} s, shown only by number. After each one, type a score 1-5"
    echo "(5 = bright colours look most natural and vivid, no white or flat patches)."
    echo "Press Enter to start, or type s and Enter to skip."
    go=""; read -r go <&3 || go=s
    case "$go" in s|S|ㄴ) go=s ;; esac
    if [ "$go" = s ]; then note "- view: skipped"; else
      mkdir -p "$OUT/view"
      scores=$OUT/view/scores-$STAMP.txt
      order=$(python3 -c 'import random,sys; a=sys.argv[1:]; random.shuffle(a); print(" ".join(a))' $VIEW_LOOKS)
      echo "$order" > "$OUT/view/order-$STAMP-do-not-open-until-done.txt"
      i=0
      for s in $order; do
        i=$((i + 1))
        echo "  version $i playing (keys typed now are ignored)..."
        stty -echo <&3 2>/dev/null || true
        t0=$(date +%s)
        SDR2HDR_TOPCOLOUR=$s "$PLAYER" "$VIEW_VIDEO" --preset "$PRESET" --play-for "$VIEW_SECONDS" \
          < /dev/null > "$LOGS/view-$STAMP-$i.log" 2>&1 || true
        echo "seconds=$(( $(date +%s) - t0 ))" >> "$LOGS/view-$STAMP-$i.log"
        python3 -c 'import termios; termios.tcflush(3, termios.TCIFLUSH)' 2>/dev/null || true
        stty echo <&3 2>/dev/null || true
        score=""
        while ! echo "$score" | grep -Eq '^[1-5]$'; do
          printf '  score for version %s (1-5): ' "$i"; read -r score <&3 || { echo; echo "no input; stopping" >&2; exit 1; }
        done
        echo "$i $s $score" >> "$scores"
      done
      note "- view $STAMP (number, version, score; off = today's v10):"
      sed 's/^/    /' "$scores" | tee -a "$SUMMARY"
      i=0
      for s in $order; do
        i=$((i + 1)); f=$LOGS/view-$STAMP-$i.log
        # the first log line is the first frame, before EDR is ready, so it is left out
        tally=$(grep '^topcolour alpha=' "$f" | sed 1d | awk '{print $2}' | sort | uniq -c | awk '{printf "%s%s x%s", (NR > 1 ? ", " : ""), $2, $1}')
        disp=$(grep -Eo 'display=[0-9.]+' "$f" | sed 1d | cut -d= -f2 | sort -n | awk '{a[NR]=$1} END {if (NR) print a[int((NR+1)/2)]}')
        note "    version $i ($s): played $(grep -Eo 'seconds=[0-9]+' "$f" | cut -d= -f2) s, display ${disp:-?}, ${tally:-no topcolour lines}"
      done
    fi
  fi
fi

{
  echo
  echo "- free on this drive at the end: $(free_gb "$REPO") GB"
  if [ -s "$OUT/switch-back.txt" ]; then echo "- to switch the reused worktree back: $(cat "$OUT/switch-back.txt")"; fi
  if [ "$WT" = "$OUT/worktree" ]; then
    echo "- to remove this run's worktree later: git worktree remove $WT && git branch -D $(git -C "$WT" rev-parse --abbrev-ref HEAD)"
  fi
} >> "$SUMMARY"
say "done: $SUMMARY"
cat "$SUMMARY"
