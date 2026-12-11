#!/bin/bash
# Baseline (no deblock) flat-area and texture yardsticks of the deblocking design, at source resolution.
# Usage: scripts/deblock-eval-baseline.sh [OUT_DIR]   (default results/deblock-eval/baseline)
# Sky: BN5dc3FbY3U, outside every split (data_video/sky-check). Texture: two Tune windows (faces, crowd).
# Stops if swap grows by more than 200 MB during the run.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
out=${1:-results/deblock-eval/baseline}
mkdir -p "$out"
swift build -c release --product HDRSample \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
swap_mb() { sysctl -n vm.swapusage | sed -E 's/.*used = ([0-9.]+)M.*/\1/'; }
swap0=$(swap_mb)
sky=data_video/sky-check/BN5dc3FbY3U
tune=data_video/youtube-4k-v2
# name | input | crop x,y,w,h | from | seconds
runs=(
  "sky-skyline|$sky/sdr_t60.mkv|2368,32,1024,576|1|20"
  "sky-sunset|$sky/sdr_t600.mkv|1408,288,1024,576|1|20"
  "sky-clouds|$sky/sdr_t600.mkv|2688,224,1024,576|1|20"
  "tune-faces|data_video/kchoreo-4k/OeDWcncRfwc/OeDWcncRfwc_sdr_w40_10s.mp4|1056,352,1024,576|0.5|9"
  "tune-crowd|$tune/NGexPyAJgMA/NGexPyAJgMA_sdr_w40_10s.mp4|288,1568,1024,576|0.5|9"
)
for run in "${runs[@]}"; do
  IFS='|' read -r name input crop from seconds <<< "$run"
  echo "== $name ($input, crop $crop, from $from s, $seconds s)"
  .build/release/HDRSample --input "$input" --source-study "$out/$name.json" --crop "$crop" \
    --from "$from" --seconds "$seconds" "${@:2}"
  grow=$(echo "$(swap_mb) - $swap0" | bc)
  echo "   swap growth ${grow} MB"
  if (( $(echo "$grow > 200" | bc) )); then echo "swap grew by more than 200 MB; stopping" >&2; exit 3; fi
done
