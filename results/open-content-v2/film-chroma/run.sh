#!/bin/bash
# Film chroma expansion on Tune/Validation: declared YouTube-HLG decode for the
# stage families, bt709-toe for the rest, chroma=1.25 and chroma=1.5. The
# chroma=1 baseline is results/open-content-v2/shadow-toe/v4-shape-toe-ythlg2.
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
  --variant shape-toe-ythlg2-chroma125,bt709-toe,family-midtone-gain,declared=youtube-hlg-v2,chroma=1.25
  --variant shape-toe-ythlg2-chroma150,bt709-toe,family-midtone-gain,declared=youtube-hlg-v2,chroma=1.5
  --output results/open-content-v2/film-chroma/batch.json
)
.build/release/HDRCalibrate "${args[@]}"
