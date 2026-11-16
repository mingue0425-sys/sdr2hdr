#!/bin/bash
# calibrated-v7-youtube preset study on data_video/youtube-4k-v2: search and check, Tune/Validation only
# (Test is not read). Nine values (the seven of the first study plus tone trim and chroma trim), anchored on
# calibrated-v6-youtube. Design: docs/superpowers/specs/2026-11-13-calibrated-v7-youtube-design.md
#
# Usage: scripts/youtube-4k-v2-search.sh            search, then check the selected candidate
#        scripts/youtube-4k-v2-search.sh check FILE  check a candidate file only
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-4k-v2
mkdir -p "$out"
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
study=(.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v2/manifest.json
       --output-dir "$out" --anchor calibrated-v6-youtube)
if [ "${1:-}" = check ]; then
  "${study[@]}" --phase check --candidate "$2" 2>&1 | tee "$out/check.log"
  exit
fi
/usr/bin/time -l "${study[@]}" --phase search --trim --global 256 --local 96 --local-rounds 2 2>&1 | tee "$out/search.log"
"${study[@]}" --phase check --candidate "$out/selected.json" 2>&1 | tee "$out/check.log"
