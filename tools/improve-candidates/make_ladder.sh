#!/usr/bin/env bash
# Make the same clip at several bitrates, for judging features against compression level.
#
#   tools/improve-candidates/make_ladder.sh INPUT START_SECONDS DURATION_SECONDS OUT_DIR [bpp ...]
#
# Encodes an 8-bit 4:2:0 BT.709 VP9 (YouTube's SDR codec) copy of INPUT[START, START+DURATION] at each bits-per-pixel
# level (bpp = bitrate / (width x height x fps); default 0.004 0.01 0.025 0.06), two-pass, plus a near-lossless
# reference (CRF 4). Width, height and frame rate are the input's. File names carry the bpp and the real bitrate.
# 0.004 is the Caminandes test clip (1.6 Mbps at 3840x2160x50); YouTube 4K VP9 is roughly 0.02-0.04.
#
# Use a Tune-split, high-quality SDR master as INPUT (for example the ProRes SDR window of a Tune pair in
# data_video/open-content-v2/manifest.json, such as aswf_stem3_warped_t079 or a netflix_sollevante Tune window),
# never a Validation/Test or virgin/frozen file.
set -euo pipefail
[ $# -ge 4 ] || { sed -n 2,14p "$0"; exit 2; }
IN=$1; START=$2; DUR=$3; OUT=$4; shift 4
LEVELS=("$@"); [ ${#LEVELS[@]} -gt 0 ] || LEVELS=(0.004 0.01 0.025 0.06)
command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null || { echo "needs ffmpeg and ffprobe" >&2; exit 1; }
ENC=$(ffmpeg -hide_banner -encoders 2>/dev/null); [[ $ENC == *libvpx-vp9* ]] || { echo "ffmpeg has no libvpx-vp9" >&2; exit 1; }
mkdir -p "$OUT"
IFS=, read -r W H RATE < <(ffprobe -v error -select_streams v:0 -show_entries stream=width,height,avg_frame_rate \
  -of csv=p=0 "$IN")
FPS=$(python3 -c "n,d='$RATE'.split('/'); print(float(n)/float(d or 1))")
echo "input ${W}x${H} @ ${FPS} fps, window ${START}s + ${DUR}s"
COMMON=(-ss "$START" -t "$DUR" -i "$IN" -an -vf "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p"
  -c:v libvpx-vp9 -row-mt 1 -tile-columns 2 -g 240 -colorspace bt709 -color_primaries bt709 -color_trc bt709
  -color_range tv)
REF="$OUT/ref_crf4.webm"
ffmpeg -v error -y "${COMMON[@]}" -crf 4 -b:v 0 -deadline good -cpu-used 2 "$REF"
for BPP in "${LEVELS[@]}"; do
  KBPS=$(python3 -c "print(max(50, round($BPP * $W * $H * $FPS / 1000)))")
  F="$OUT/bpp${BPP}_${KBPS}k.webm"
  LOG="$OUT/.pass_${BPP}"
  ffmpeg -v error -y "${COMMON[@]}" -b:v "${KBPS}k" -deadline good -cpu-used 4 -pass 1 -passlogfile "$LOG" -f null -
  ffmpeg -v error -y "${COMMON[@]}" -b:v "${KBPS}k" -deadline good -cpu-used 2 -pass 2 -passlogfile "$LOG" "$F"
  rm -f "$LOG"*
  REAL=$(ffprobe -v error -show_entries format=bit_rate -of csv=p=0 "$F")
  echo "bpp $BPP: target ${KBPS} kbps, real $((REAL / 1000)) kbps -> $F"
done
echo "done: $OUT (open each in HDRPlayer, or run artifact-metrics / flicker_mc on HDRSample clips of them)"
