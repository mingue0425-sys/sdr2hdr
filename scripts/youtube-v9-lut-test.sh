#!/bin/bash
# One-time v9 Test of the frozen static-LUT candidate (results/youtube-lut-v1/selected.json, lut_t095_l1150, searched on
# youtube-4k-v3 Tune/Validation) against calibrated-v6-youtube and calibrated-v8-youtube, on uploads no earlier study
# read (data_video/youtube-v9-sections/manifest.json, dataset/acquisition/youtube-v9/). Test is read once: the phase
# refuses a second run.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-lut-v1
manifest=data_video/youtube-v9-sections/manifest.json
for spent in "$out/test.json" data_video/youtube-v9-sections/test-opened.json; do
  [ ! -e "$spent" ] || { echo "Test was already evaluated: $spent" >&2; exit 1; }
done
[ -e "$out/selected.json" ] || { echo "no frozen candidate: $out/selected.json" >&2; exit 1; }
[ -e "$manifest" ] || { echo "no v9 manifest: python3 -I dataset/acquisition/youtube-v9/build_manifest.py \"\$PWD\"" >&2; exit 1; }
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
.build/release/HDRCalibrate preset-study --manifest "$manifest" \
  --output-dir "$out" --anchor calibrated-v6-youtube --beat calibrated-v8-youtube \
  --phase test --candidate "$out/selected.json" 2>&1 | tee "$out/test.log"
