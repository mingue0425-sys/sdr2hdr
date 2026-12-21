#!/bin/bash
# One-time v10 Test (Task 19) of the frozen calibrated-v10-youtube candidates (results/youtube-lut-v2/selected.json
# and, when the search wrote it, rival-709.json; searched on youtube-4k-v10 Tune/Validation) against
# calibrated-v6-youtube and calibrated-v9-youtube, on data_video/youtube-v10-sections/manifest.json. The candidates
# are exactly the keys of results/youtube-lut-v2/frozen.json (Task 18), in order, each checked against its SHA-256.
# Test is read once: refused when test-opened.json or test.json exists. RESUME_SEALED=1 passes --resume-sealed to
# continue a sealed run once; use it only with the owner's explicit approval. DRY_RUN=1 prints the commands only.
set -euo pipefail
cd "$(dirname "$0")/.."
export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache
export HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache
dry_run=${DRY_RUN:-0}
resume_sealed=${RESUME_SEALED:-0}
out=results/youtube-lut-v2
manifest=data_video/youtube-v10-sections/manifest.json
frozen=$out/frozen.json

# Resources: print swap used and free disk; refuse only below 3 GB free disk.
swap=$(sysctl -n vm.swapusage)
swap_used=unknown
if [[ $swap =~ used\ =\ ([0-9.]+[MG]) ]]; then swap_used=${BASH_REMATCH[1]}; fi
avail_kb=$(df -Pk . | { read -r _; read -r _ _ _ avail _; echo "$avail"; })
echo "swap used: $swap_used ($swap)"
echo "free disk: $((avail_kb / 1024))M"
echo "swap rule: stop if swap grows by more than 200 MB during the run"
if [ "$avail_kb" -lt $((3 * 1024 * 1024)) ]; then
  echo "refused: free disk $((avail_kb / 1024))M is below 3 GB" >&2
  exit 1
fi

# Test is read once.
sealed=()
if [ "$resume_sealed" = 1 ]; then
  echo "RESUME_SEALED=1: continuing a sealed Test with --resume-sealed (owner's explicit approval required)"
  sealed=(--resume-sealed)
else
  for spent in data_video/youtube-v10-sections/test-opened.json "$out/test.json"; do
    [ ! -e "$spent" ] || { echo "Test was already opened: $spent (RESUME_SEALED=1 only with the owner's approval)" >&2; exit 1; }
  done
fi

# The frozen candidates: exactly frozen.json's keys, in order, each matching its SHA-256.
[ -e "$frozen" ] || { echo "no $frozen: run Task 18 first" >&2; exit 1; }
candidate_list=$(python3 -I - "$frozen" "$out/selected.json" "$out/rival-709.json" <<'PY'
import hashlib, json, os, re, sys
frozen_path, selected, rival = sys.argv[1:4]
frozen = json.load(open(frozen_path))
if not isinstance(frozen, dict):
    sys.exit(f"refused: {frozen_path} is not an object of path -> sha256")
keys = list(frozen)
expected = [selected, rival] if os.path.exists(rival) else [selected]
if keys != expected:
    sys.exit(f"refused: {frozen_path} names {keys}, expected exactly {expected} in that order")
for path in keys:
    want = frozen[path]
    if not isinstance(want, str) or not re.fullmatch(r"[0-9a-f]{64}", want):
        sys.exit(f"refused: {frozen_path}: {path} has no sha256 hex")
    if not os.path.isfile(path):
        sys.exit(f"refused: frozen candidate missing: {path}")
    got = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if got != want:
        sys.exit(f"refused: {path} sha256 {got} does not match frozen {want}")
    print(f"frozen ok: {path} {got}", file=sys.stderr)
print("\n".join(keys))
PY
)
candidates=()
while IFS= read -r path; do
  [ -z "$path" ] || candidates+=(--candidate "$path")
done <<< "$candidate_list"
[ "${#candidates[@]}" -gt 0 ] || { echo "refused: no frozen candidate" >&2; exit 1; }

[ -e "$manifest" ] || { echo "no v10 Test manifest: $manifest" >&2; exit 1; }

build=(swift build -c release --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security
       --product HDRCalibrate)
test_run=(.build/release/HDRCalibrate preset-study --phase test --manifest "$manifest" --output-dir "$out"
          --anchor calibrated-v6-youtube --beat calibrated-v9-youtube "${candidates[@]}" ${sealed[@]+"${sealed[@]}"})
printf '+'; printf ' %q' "${build[@]}"; printf '\n'
tee_text=tee
if [ "$resume_sealed" = 1 ]; then tee_text="tee -a"; fi
printf '+'; printf ' %q' "${test_run[@]}"; printf ' 2>&1 | %s %q\n' "$tee_text" "$out/test.log"
[ "$dry_run" != 1 ] || exit 0

mkdir -p "$TMPDIR"
"${build[@]}" >/dev/null
tee_flags=()
if [ "$resume_sealed" = 1 ]; then tee_flags=(-a); fi
set +e
"${test_run[@]}" 2>&1 | tee ${tee_flags[@]+"${tee_flags[@]}"} "$out/test.log"
statuses=("${PIPESTATUS[@]}")
set -e
status=${statuses[0]}
if [ "$status" -eq 0 ] && [ "${statuses[1]}" -ne 0 ]; then status=${statuses[1]}; fi
exit "$status"
