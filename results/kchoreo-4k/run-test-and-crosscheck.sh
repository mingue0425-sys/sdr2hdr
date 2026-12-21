#!/bin/bash
# One-time Test evaluation of the frozen candidate, then the film cross-check
# (open-content-v2 Tune/Validation film pairs; Frozen pairs dropped before any path is resolved).
set -euo pipefail
cd "$(dirname "$0")/../.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
.build/release/HDRCalibrate preset-study --manifest data_video/kchoreo-4k/manifest.json \
  --output-dir results/kchoreo-4k --phase test --candidate results/kchoreo-4k/candidate.json
.build/release/HDRCalibrate preset-study --output-dir results/kchoreo-4k --phase crosscheck \
  --candidate results/kchoreo-4k/candidate.json --v4-manifest data_video/open-content-v2/manifest.json \
  --exclude-families "K-Choreo;KBS Music Bank One-take;YouTube HLG fancam"
