#!/bin/bash
# calibrated-v8-youtube preset study on data_video/youtube-4k-v3, Tune/Validation only (Test is not read).
# Design: docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md
#
# Usage: scripts/youtube-4k-v3-search.sh dark-gate     validate the dark metric on v6, freeze dark-gate.json
#        scripts/youtube-4k-v3-search.sh search        tone x level grid under the frozen gate, then check
#        scripts/youtube-4k-v3-search.sh check FILE    check a candidate file only
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
out=results/youtube-4k-v3
mkdir -p "$out"
swift build -c release --product HDRCalibrate \
  --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security >/dev/null
study=(.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v3/manifest.json
       --output-dir "$out" --anchor calibrated-v6-youtube)
case "${1:-}" in
  dark-gate)
    "${study[@]}" --phase dark-gate 2>&1 | tee "$out/dark-gate.log" ;;
  search)
    /usr/bin/time -l "${study[@]}" --phase search --grid tone-level --dark-gate "$out/dark-gate.json" \
      --beat calibrated-v7-youtube 2>&1 | tee "$out/search.log"
    "${study[@]}" --phase check --candidate "$out/selected.json" 2>&1 | tee "$out/check.log" ;;
  check)
    "${study[@]}" --phase check --candidate "$2" 2>&1 | tee "$out/check.log" ;;
  *)
    echo "usage: $0 dark-gate|search|check FILE" >&2; exit 2 ;;
esac
