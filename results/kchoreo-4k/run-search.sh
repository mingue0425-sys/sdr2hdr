#!/bin/bash
# Preset study on the 4K K-Choreo pairs, Tune/Validation only (Test is not read).
set -euo pipefail
cd "$(dirname "$0")/../.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
/usr/bin/time -l .build/release/HDRCalibrate preset-study \
  --manifest data_video/kchoreo-4k/manifest.json --output-dir results/kchoreo-4k --phase search "$@"
