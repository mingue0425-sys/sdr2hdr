#!/bin/bash
# Before/after sheets for the film decode (shadow toe, chroma expansion) on the open-content-v2 film
# pairs (Tune and Validation; never Frozen). Each sheet is the frame as
# HDRPlayer renders it with player defaults:
#   bt709-oetf | bt709-toe | how much darker | HDR master
# mapped for a 2.0x EDR display, shown at half scale (SDR white = 50%).
# Output: .build/tmp/toe-sheets/<pair>_t<seconds>.png (third-party frames, not committed).
#
# --chroma [K]: compare bt709-toe without chroma expansion against bt709-toe
# with K (default: the player's film value) instead; output goes to
# .build/tmp/chroma-sheets/.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
export TMPDIR="$ROOT/.build/tmp/" CLANG_MODULE_CACHE_PATH="$ROOT/.build/clang-module-cache"
compare=(--sdr-transfer bt709-oetf --compare-sdr-transfer bt709-toe --off-chroma 1 --on-chroma 1)
out="$ROOT/.build/tmp/toe-sheets"
if [ "${1:-}" = "--chroma" ]; then
  compare=(--sdr-transfer bt709-toe --compare-sdr-transfer bt709-toe --off-chroma 1)
  [ -n "${2:-}" ] && compare+=(--on-chroma "$2")
  out="$ROOT/.build/tmp/chroma-sheets"
fi
mkdir -p "$out"
swift build -c release --product HDRSample \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
media="$ROOT/sdr2hdr-real-media"
# id | SDR | HDR master | master peak nits | fps | seconds...
pairs=(
  "netflix_sollevante_t030|netflix-opencontent/sollevante/sollevante_sdr_t030_240f.mov|netflix-opencontent/sollevante/sollevante_hdr10_t030_240f.mov|1000|24|2 7"
  "netflix_sollevante_t090|netflix-opencontent/sollevante/sollevante_sdr_t090_240f.mov|netflix-opencontent/sollevante/sollevante_hdr10_t090_240f.mov|1000|24|2 7"
  "netflix_sollevante_t150|netflix-opencontent/sollevante/sollevante_sdr_t150_240f.mov|netflix-opencontent/sollevante/sollevante_hdr10_t150_240f.mov|1000|24|2 7"
  "aswf_stem3_warped_t079|aswf-dpel/stem3-warped/warped_sdr_t79_120f.mov|aswf-dpel/stem3-warped/warped_hdr_t79_120f.mov|500|24|1.5 3.5"
  "aswf_stem3_warped_t158|aswf-dpel/stem3-warped/warped_sdr_t158_120f.mov|aswf-dpel/stem3-warped/warped_hdr_t158_120f.mov|500|24|1.5 3.5"
  "aswf_stem2_t300|aswf-dpel/stem2/stem2_sdr_t300_120f.mov|aswf-dpel/stem2/stem2_hdr_t300_120f.mov|1000|24|1.5 3.5"
  "aswf_stem2_t450|aswf-dpel/stem2/stem2_sdr_t450_120f.mov|aswf-dpel/stem2/stem2_hdr_t450_120f.mov|1000|24|1.5 3.5"
  "netflix_sparks_f02067|netflix-opencontent/sparks/sparks_sdr_f02067_96f.mov|netflix-opencontent/sparks/sparks_hdr10_f02067_96f.mov|1000|59.94|0.5 1"
  "netflix_sparks_f06200|netflix-opencontent/sparks/sparks_sdr_f06200_96f.mov|netflix-opencontent/sparks/sparks_hdr10_f06200_96f.mov|1000|59.94|0.5 1"
)
for entry in "${pairs[@]}"; do
  IFS='|' read -r id sdr hdr peak fps times <<<"$entry"
  for t in $times; do
    sheet="$out/${id}_t${t}_3panel.png"
    .build/release/HDRSample --input "$media/$sdr" --area-sheet "$sheet" --at "$t" "${compare[@]}" \
      | sed "s|^area sheet|$id:|"
    # The sheet shows the first frame at or after t seconds.
    index=$(python3 -c "import math; print(math.ceil(($t - 0.001) * $fps))")
    python3 -I scripts/append_master_panel.py "$sheet" "$media/$hdr" "$index" "$peak" "$out/${id}_t${t}.png"
    rm -f "$sheet"
  done
done
