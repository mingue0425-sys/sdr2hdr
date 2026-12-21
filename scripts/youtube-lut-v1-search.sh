#!/bin/bash
# calibrated-v9-youtube search: v8's tone x level grid with the static 17^3 LUT trim (youtube-hlg-lut-v1,
# --trim-table lut) on data_video/youtube-4k-v3, Tune/Validation only (its Test was spent by v8 and is not read).
# v8's frozen dark gate (results/youtube-4k-v3/dark-gate.json) and gates; must beat calibrated-v7-youtube, as v8's
# search did. Report: docs/YOUTUBE_LUT_V9_PRESET_REPORT.md. Run one preset-study at a time on an 8 GB machine.
# (The recorded run used a work copy's binary of the same code: .build/v9-lut, since ported.)
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-lut-v1
mkdir -p "$out"
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
study=(.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v3/manifest.json --output-dir "$out"
       --anchor calibrated-v6-youtube)
"${study[@]}" --phase search --grid tone-level --trim-table lut \
  --dark-gate results/youtube-4k-v3/dark-gate.json --beat calibrated-v7-youtube 2>&1 | tee "$out/search.log"
"${study[@]}" --phase check --candidate "$out/selected.json" 2>&1 | tee "$out/check.log"
