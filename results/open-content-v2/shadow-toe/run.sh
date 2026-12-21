#!/bin/bash
# Shadow toe (bt709-toe) on Tune/Validation: round-7 variants with the plain
# inverse OETF and with the toe, each without and with the declared YouTube-HLG
# decode for the stage families. Stops before Frozen (batch always does).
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
  --variant shape-toe,bt709-toe,family-midtone-gain
  --variant shape-oetf-ythlg2,bt709-oetf,family-midtone-gain,declared=youtube-hlg-v2
  --variant shape-toe-ythlg2,bt709-toe,family-midtone-gain,declared=youtube-hlg-v2
  --output results/open-content-v2/shadow-toe/batch.json
)
.build/release/HDRCalibrate "${args[@]}"
