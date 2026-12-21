#!/bin/bash
# Area-aware highlights on Tune/Validation: round-7 variants with and without
# --highlight-area-awareness 1. Stops before Frozen (batch always does).
set -euo pipefail
cd "$(dirname "$0")/../../.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
args=(
  v4-run-batch
  --manifest data_video/open-content-v2/manifest.json
  --prepared-plan results/open-content-v2/v6-prepared-evaluation-plan.json
  --seed 20260824
  --declared-source-families "K-Choreo;KBS Music Bank One-take;YouTube HLG fancam"
  --variant shape-oetf,bt709-oetf,family-midtone-gain
  --variant shape-oetf-area,bt709-oetf,family-midtone-gain,area=1
  --variant shape-oetf-ythlg2,bt709-oetf,family-midtone-gain,declared=youtube-hlg-v2
  --variant shape-oetf-ythlg2-area,bt709-oetf,family-midtone-gain,declared=youtube-hlg-v2,area=1
  --output results/open-content-v2/area-highlights/batch.json
)
.build/release/HDRCalibrate "${args[@]}"
