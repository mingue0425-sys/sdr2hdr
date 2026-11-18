#!/bin/bash
# BASE | COMPARE | darker share | HDR master sheets for Validation windows of the YouTube 4K preset study
# ($MANIFEST, default data_video/youtube-4k-v2/manifest.json; a window that is not Validation is refused, so Test is
# never read).
# Both presets as HDRPlayer renders them with player defaults (YouTube decode, skin protection off, area-aware
# highlights on), mapped for a 2.0x EDR display, half scale (SDR white = 50%). The master is the HLG rendition
# at a 1000-nit display, HLG reference white (203 nits) at SDR white.
#
# SHEET_COLOUR=p3 writes 16-bit Display P3 sheets (HDRSample --sheet-colour p3, append_master_panel.py --p3), so
# colour beyond BT.709 stays visible; the default srgb writes 8-bit sRGB sheets as before. WINDOWS_FILE replaces the
# fixed window list with the first word of every non-comment line of that file (scripts/pick_v10_sheet_windows.py
# writes .build/tmp/v10-sheet-windows.txt).
#
# Usage: scripts/render-youtube-preset-sheets.sh
#        BASE=calibrated-v5 COMPARE=calibrated-v6-youtube OUT=.build/tmp/youtube-preset-sheets scripts/render-youtube-preset-sheets.sh
#        BASE=calibrated-v9-youtube COMPARE=experimental-youtube-v10-selected SHEET_COLOUR=p3 \
#          WINDOWS_FILE=.build/tmp/v10-sheet-windows.txt MANIFEST=data_video/youtube-4k-v10/manifest.json \
#          OUT=.build/tmp/youtube-v10-sheets scripts/render-youtube-preset-sheets.sh
# Output: $OUT/<pair id>_t<seconds>_<BASE>_vs_<COMPARE>.png (not committed); an existing one is skipped (resume).
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
base=${BASE:-calibrated-v6-youtube}
compare=${COMPARE:-calibrated-v7-youtube}
out=${OUT:-$ROOT/.build/tmp/youtube-preset-sheets-v7}
manifest=${MANIFEST:-$ROOT/data_video/youtube-4k-v2/manifest.json}
colour=${SHEET_COLOUR:-srgb}
case "$colour" in
  srgb) panel_flags=() ;;
  p3) panel_flags=(--p3) ;;
  *) echo "SHEET_COLOUR must be srgb or p3, not $colour" >&2; exit 2 ;;
esac
mkdir -p "$out"
swift build -c release --product HDRSample \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
if [[ -n "${WINDOWS_FILE:-}" ]]; then
  windows=()
  while read -r w _; do
    [[ -z "$w" || "$w" == \#* ]] && continue
    [[ " ${windows[*]-} " == *" $w "* ]] || windows+=("$w")
  done <"$WINDOWS_FILE"
  (( ${#windows[@]} > 0 )) || { echo "no windows in $WINDOWS_FILE" >&2; exit 2; }
else
  # Validation windows whose two renditions start at the same frame (sdrMinusHDRStartSeconds = 0):
  # four K-Choreo uploads (two of the first study, two new) and two fancams.
  windows=(k4k_0FCM13lr2xU_w40 k4k_yFTAYXDTjqI_w40 y4k_49MmLMbHMLc_w40 y4k_HWOzx_hIGZs_w20
           y4k_h4ItEqfGPzY_w40 y4k_pizkYMJhaWA_w20)
fi
for w in "${windows[@]}"; do
  # sdr path, hdr path and the HDR frame rate; fails unless the window is Validation and frame-aligned.
  IFS=$'\t' read -r sdr hdr <<<"$(python3 -I - "$manifest" "$w" <<'EOF'
import json, os, sys
manifest, wanted = sys.argv[1], sys.argv[2]
pair = next(p for p in json.load(open(manifest))['pairs'] if p['id'] == wanted)
assert pair['split'] == 'validation', f"{wanted} is {pair['split']}, not Validation"
assert pair['sdrMinusHDRStartSeconds'] == 0, f'{wanted}: renditions start at different frames'
base = os.path.dirname(manifest)
print(os.path.normpath(os.path.join(base, pair['sdr'])), os.path.normpath(os.path.join(base, pair['hdr'])), sep='\t')
EOF
)"
  rate=$(ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate -of default=nw=1:nk=1 "$hdr" | head -n 1)
  for t in 2 7; do
    final="$out/${w}_t${t}_${base}_vs_${compare}.png"
    if [[ -e "$final" ]]; then echo "$w t$t: $final exists, skipped"; continue; fi
    sheet="$out/${w}_t${t}_${base}_vs_${compare}_3panel.png"
    .build/release/HDRSample --input "$sdr" --area-sheet "$sheet" --at "$t" \
      --preset "$base" --compare-preset "$compare" --sheet-colour "$colour" | sed "s|^area sheet|$w:|"
    index=$(python3 -I -c "import math, sys; n, d = sys.argv[1].split('/'); print(math.ceil((float(sys.argv[2]) - 0.001) * float(n) / float(d)))" "$rate" "$t")
    python3 -I scripts/append_master_panel.py "$sheet" "$hdr" "$index" 1000 "$final.part.png" --hlg ${panel_flags[@]+"${panel_flags[@]}"}
    mv "$final.part.png" "$final"
    rm -f "$sheet"
  done
done
