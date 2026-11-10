#!/bin/bash
# Side-by-side sheets for area-aware highlights: each frame as HDRPlayer
# renders it with the feature off | on | how much it removed, mapped for a
# 2.0x EDR display and shown at half scale in an SDR PNG (SDR white = 50%
# linear). Everything stays inside this folder.
#
# Usage: scripts/render-area-highlight-sheets.sh <video> <seconds>... [-- extra HDRSample options]
#   e.g. scripts/render-area-highlight-sheets.sh clip.mp4 2 6 -- --sdr-transfer bt709-oetf
# Output: .build/tmp/area-sheets/<name>_t<seconds>[_<extra options>]_sdrhalf.png
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
[ $# -ge 2 ] || { sed -n '2,10p' "$0"; exit 2; }
video=$1; shift
times=(); extra=()
while [ $# -gt 0 ]; do
  if [ "$1" = "--" ]; then shift; extra=("$@"); break; fi
  times+=("$1"); shift
done
out="$ROOT/.build/tmp/area-sheets"
mkdir -p "$out"
swift build -c release --product HDRSample \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
name=$(basename "$video"); name=${name%.*}
name=$(printf '%s' "$name" | tr -c 'A-Za-z0-9_.-' '_' | cut -c1-60)
# Extra options (e.g. another decode) go into the file name so runs do not overwrite each other.
tag=""
if [ ${#extra[@]} -gt 0 ]; then tag="_$(printf '%s' "${extra[*]}" | tr -c 'A-Za-z0-9.' '_' | sed 's/^_*//; s/__*/_/g')"; fi
for t in "${times[@]}"; do
  .build/release/HDRSample --input "$video" --area-sheet "$out/${name}_t${t}${tag}_sdrhalf.png" --at "$t" ${extra[@]+"${extra[@]}"} \
    | grep -v '^decode precision' || true
done
