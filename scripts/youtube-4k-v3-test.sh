#!/bin/bash
# One-time Test evaluation of the frozen calibrated-v8-youtube candidate (results/youtube-4k-v3/selected.json)
# against calibrated-v6-youtube and calibrated-v7-youtube. The phase refuses a second run: Test is read once.
# Design: docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-4k-v3
# Refuse here too, before tee replaces the log of the one run.
for spent in "$out/test.json" data_video/youtube-4k-v3/test-opened.json; do
  [ ! -e "$spent" ] || { echo "Test was already evaluated: $spent" >&2; exit 1; }
done
[ -e "$out/selected.json" ] || { echo "no frozen candidate: $out/selected.json" >&2; exit 1; }
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v3/manifest.json \
  --output-dir "$out" --anchor calibrated-v6-youtube --beat calibrated-v7-youtube \
  --phase test --candidate "$out/selected.json" 2>&1 | tee "$out/test.log"
