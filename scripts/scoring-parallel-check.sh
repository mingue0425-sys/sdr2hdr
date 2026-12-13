#!/bin/bash
# scoring-parallel check: runs one Tune/Validation preset-study command twice, scoring parallelism off then on,
# and reports wall time, peak memory and swap growth for each run, then checks that every JSON/JSONL output is
# identical (bit-identical scores). See docs/SCORING_PARALLEL_CHECKLIST.md.
#
# Usage: scripts/scoring-parallel-check.sh OUT_ROOT -- PRESET_STUDY_ARGS...   (no --output-dir; it is set here)
#   e.g. scripts/scoring-parallel-check.sh .build/scoring-check -- \
#          --manifest data_video/youtube-4k-v10/manifest.json --phase dark-gate --anchor calibrated-v6-youtube
# THREADS=N sets the worker cap of the "on" run (default 4). Run nothing else heavy beside it on an 8 GB machine.
# Never use it with --phase test: Test is read once.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=${HDR_PROXY_CACHE_DIR:-$PWD/.build/proxy-cache}
mkdir -p "$TMPDIR"

[ $# -ge 2 ] || { sed -n 2,11p "$0" >&2; exit 2; }
root=$1; shift
[ "${1:-}" = "--" ] && shift
for arg in "$@"; do
  case $arg in
    test|--resume-sealed) echo "refused: Test is read once; use a Tune/Validation phase" >&2; exit 2 ;;
    --output-dir) echo "refused: --output-dir is set by this script" >&2; exit 2 ;;
  esac
done
[ -x .build/release/HDRCalibrate ] || { echo "build first: swift build -c release" >&2; exit 1; }
[ ! -e "$root" ] || { echo "refused: $root exists; pick a new OUT_ROOT" >&2; exit 1; }
case $root in /*) ;; *) root=$PWD/$root ;; esac

swap_used() {
  local swap
  swap=$(sysctl -n vm.swapusage)
  [[ $swap =~ used\ =\ ([0-9.]+)M ]] && echo "${BASH_REMATCH[1]}" || echo 0
}

for mode in off on; do
  out=$root/$mode
  mkdir -p "$out"
  if [ "$mode" = off ]; then env_args=(SDR2HDR_SCORING_PARALLEL=0); else env_args=(SDR2HDR_SCORING_THREADS="${THREADS:-4}"); fi
  before=$(swap_used)
  echo "== $mode (${env_args[*]}), swap used before: ${before}M"
  status=0
  env "${env_args[@]}" /usr/bin/time -l .build/release/HDRCalibrate preset-study "$@" --output-dir "$out" \
    2> "$out/run.log" || status=$?
  after=$(swap_used)
  grep -m1 "scoring threads" "$out/run.log" || true
  grep -E "real|maximum resident set size|peak memory footprint" "$out/run.log" | tail -3
  echo "swap used after: ${after}M (grew $(echo "$after - $before" | bc)M; stop if it grows by more than 200 MB)"
  [ "$status" -eq 0 ] || { echo "run $mode exited $status; see $out/run.log" >&2; exit "$status"; }
done

echo "== outputs (the two output directory paths normalised)"
python3 - "$root" <<'PY'
import os, sys
root = sys.argv[1]
def normalised(mode, rel):
    text = open(os.path.join(root, mode, rel), encoding="utf-8").read()
    path = os.path.join(root, mode)
    return text.replace(path, "OUT").replace(path.replace("/", "\\/"), "OUT")
files = sorted(
    os.path.relpath(os.path.join(d, f), os.path.join(root, "off"))
    for d, _, names in os.walk(os.path.join(root, "off")) for f in names if f.endswith((".json", ".jsonl"))
)
if not files:
    sys.exit("no JSON outputs to compare")
different = [f for f in files if not os.path.exists(os.path.join(root, "on", f)) or normalised("off", f) != normalised("on", f)]
for f in different:
    print("DIFFERENT:", f)
if different:
    sys.exit(1)
print(f"IDENTICAL: all {len(files)} JSON/JSONL outputs match")
PY
