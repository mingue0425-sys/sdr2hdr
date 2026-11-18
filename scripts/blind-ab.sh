#!/bin/bash
# Blind A/B of two presets in HDRPlayer. The presets are shown only as "A"
# and "B" (which is which is drawn at random); the window title, the console
# and the settings panel never name them.
#
#   X  switch A/B      1  A better      2  B better      0  same  (numpad too)
#   B, 6, 7 (named quick toggles) and Y (decode) are off; 1/2/0 beep while
#   the SDR original (O) is shown. Command-Q (or closing the window, or
#   Ctrl-C) quits and writes the assignment and a summary.
#   Avoid D / --debug during a session (their numbers differ between A and B).
#
# Verdicts go to .build/blind-ab/blind-ab-<time>-<tag>.jsonl (no preset
# names); the assignment to .build/blind-ab/blind-ab-<time>-<tag>-assignment.json.
# After a crash or force quit, recover it from the seal written at start:
#   base64 -D -i .build/blind-ab/blind-ab-<time>-<tag>.seal
#
# Usage: scripts/blind-ab.sh VIDEO PRESET_A PRESET_B [extra HDRPlayer options]
#   e.g. scripts/blind-ab.sh clip.mp4 experimental-youtube-v10-selected calibrated-v9-youtube
set -euo pipefail
if [ "$#" -lt 3 ]; then
  echo "usage: $0 VIDEO PRESET_A PRESET_B [extra HDRPlayer options]" >&2
  exit 2
fi
VIDEO=$1
FIRST=$2
SECOND=$3
shift 3
# The video path is taken from the caller's directory; everything else from the repository.
VIDEO=$(cd "$(dirname "$VIDEO")" && pwd)/$(basename "$VIDEO")
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
mkdir -p "$TMPDIR"
swift build -c release --product HDRPlayer \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
exec "$ROOT/.build/release/HDRPlayer" "$VIDEO" \
  --sdr-transfer youtube-hlg-v2 \
  --blind-ab "$FIRST,$SECOND" \
  --blind-ab-log "$ROOT/.build/blind-ab" \
  "$@"
