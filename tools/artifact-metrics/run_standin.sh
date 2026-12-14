#!/bin/bash
# Stand-in run of the full-resolution measures without the Mac: Caminandes (DVB live-linear test stream, 8-bit HEVC
# UHD SDR at 1.6 Mb/s, in this repository) sky crops, off against V-64 through standin_clip.py's model.
# Usage: tools/artifact-metrics/run_standin.sh [OUT_DIR]   (default results/artifact-metrics/standin)
set -euo pipefail
cd "$(dirname "$0")/../.."
out=${1:-results/artifact-metrics/standin}
work=${TMPDIR:-/tmp}/artifact-standin
mkdir -p "$out" "$work"
src=data_video/virgin_candidates/dvb_live_linear_caminandes_hevc_uhd_sdr_hlg/DVB_LiveLinear_03_HEVC_UHD_SDR.mp4
# name | crop | from | frames   (role of the Mac clip it stands in for)
runs=(
  "cam-bluesky|64,192,1024,576|24.5|150"     # sunset: deep smooth gradient, fade-in and tilt
  "cam-clouds|2752,192,1024,576|24.5|150"    # clouds: gradient with soft clouds
  "cam-palesky|64,192,1024,576|9.0|120"      # skyline: pale sky, camera move
)
for run in "${runs[@]}"; do
  IFS='|' read -r name crop from frames <<< "$run"
  (
    python3 -I tools/artifact-metrics/standin_clip.py "$src" "$crop" "$work/$name.mkv" --from "$from" --frames "$frames"
    python3 -I tools/artifact-metrics/artifact_metrics.py "$work/$name.mkv" "$src" "$crop" --from "$from" \
      --frames "$frames" --banding-every 2 --json "$out/$name.json"
  ) > "$work/$name.log" 2>&1 &
done
wait
for run in "${runs[@]}"; do IFS='|' read -r name _ <<< "$run"; echo "== $name"; grep -v ' frames$' "$work/$name.log"; done
