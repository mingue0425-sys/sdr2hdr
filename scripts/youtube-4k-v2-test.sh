#!/bin/bash
# One-time Test evaluation of the frozen calibrated-v7-youtube candidate (results/youtube-4k-v2/candidate.json)
# against calibrated-v6-youtube. The phase refuses a second run: Test is read once.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-4k-v2
# Refuse here too, before tee replaces the log of the one run.
for spent in "$out/test.json" data_video/youtube-4k-v2/test-opened.json; do
  [ ! -e "$spent" ] || { echo "Test was already evaluated: $spent" >&2; exit 1; }
done
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v2/manifest.json \
  --output-dir "$out" --anchor calibrated-v6-youtube --phase test --candidate "$out/candidate.json" 2>&1 | tee "$out/test.log"
