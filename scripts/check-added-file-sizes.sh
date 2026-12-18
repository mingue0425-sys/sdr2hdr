#!/usr/bin/env bash
# Fails when a commit range adds or modifies a file larger than the limit.
# Files already in history are not judged; only what BASE..HEAD adds or grows.
#
#   scripts/check-added-file-sizes.sh [BASE] [HEAD]   (default HEAD^1 HEAD)
#   MAX_FILE_BYTES=10485760 (10 MiB) by default.
#
# Large research outputs belong outside git (or compressed as .xz under the limit).
set -euo pipefail

base="${1:-HEAD^1}"
head="${2:-HEAD}"
limit="${MAX_FILE_BYTES:-10485760}"

failures=0
while IFS= read -r -d '' path; do
    size=$(git cat-file -s "$head:$path")
    if (( size > limit )); then
        printf 'too large: %s (%d bytes > %d)\n' "$path" "$size" "$limit" >&2
        failures=$((failures + 1))
    fi
done < <(git diff --no-renames --diff-filter=AM --name-only -z "$base" "$head")

if (( failures > 0 )); then
    printf '%d file(s) over %d bytes in %s..%s. Compress them (.xz) below the limit or keep them out of git.\n' \
        "$failures" "$limit" "$base" "$head" >&2
    exit 1
fi
echo "file sizes ok ($base..$head, limit $limit bytes)"
