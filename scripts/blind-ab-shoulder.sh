#!/bin/bash
# Blind A/B of the presentation shoulder in HDRPlayer: the standard
# (rational/log) shoulder against the BT.2390 EETF (--shoulder bt2390). Preset,
# HDR impact and decode stay fixed for the session; only the curve above SDR
# white changes. Keys, logs and the sealed assignment are as in
# scripts/blind-ab.sh (X switch, 1 A better, 2 B better, 0 same, Command-Q
# reveals). Verdicts are refused while EDR is off.
#
# Usage: scripts/blind-ab-shoulder.sh VIDEO [extra HDRPlayer options]
#   e.g. scripts/blind-ab-shoulder.sh clip.mp4 --hdr-impact standard
set -euo pipefail
if [ "$#" -lt 1 ]; then
  echo "usage: $0 VIDEO [extra HDRPlayer options]" >&2
  exit 2
fi
VIDEO=$1
shift 1
VIDEO=$(cd "$(dirname "$VIDEO")" && pwd)/$(basename "$VIDEO")
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
mkdir -p "$TMPDIR"
swift build -c release --product HDRPlayer \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
exec "$ROOT/.build/release/HDRPlayer" "$VIDEO" \
  --sdr-transfer youtube-hlg-v2 \
  --blind-ab-shoulder standard,bt2390 \
  --blind-ab-log "$ROOT/.build/blind-ab" \
  "$@"
