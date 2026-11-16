"""Before any v3 selection is read: the v3 study must reproduce v2's per-window absolute objectives on the windows the
two manifests share (docs/superpowers/plans/2026-11-15-calibrated-v8-youtube.md, Task 7).

- v6-youtube (v3 baseline) against v2's v6-youtube baseline, Tune and Validation;
- v7-youtube (v3 baseline) against v2's local_025 (Tune candidate, Validation validated row);
- grid_t075_l1100 (v3 Tune candidate) against v2's seed_21 (Tune).

Absolute only: the shape yardstick fits one gain per family over all its windows, so it moves when windows are added.
Exit 1 on any relative difference above 1e-6 or when a comparison has no shared window.

Usage: python3 -I scripts/youtube-4k-v3-consistency.py results/youtube-4k-v2/search.json results/youtube-4k-v3/search.json
"""
import json
import sys

TOLERANCE = 1e-6


def rows(report):
    found = {}
    for key in ('baselines', 'candidates', 'validated'):
        for row in report.get(key, []):
            found.setdefault((row['id'], row['split']), row)
    return found


def compare(old, new):
    """[(label, shared windows, worst relative difference)]."""
    a, b = rows(old), rows(new)
    plan = [('v6 Tune', ('v6-youtube', 'tune'), ('v6-youtube', 'tune')),
            ('v6 Validation', ('v6-youtube', 'validation'), ('v6-youtube', 'validation')),
            ('v7 Tune', ('local_025', 'tune'), ('v7-youtube', 'tune')),
            ('v7 Validation', ('local_025', 'validation'), ('v7-youtube', 'validation')),
            ('seed_21 Tune', ('seed_21', 'tune'), ('grid_t075_l1100', 'tune'))]
    results = []
    for label, old_key, new_key in plan:
        x, y = a.get(old_key), b.get(new_key)
        if x is None or y is None:
            results.append((label, 0, float('inf')))
            continue
        shared = sorted(set(x['pairObjectives']) & set(y['pairObjectives']))
        worst = max((abs(y['pairObjectives'][k] - x['pairObjectives'][k]) / max(abs(x['pairObjectives'][k]), 1e-12)
                     for k in shared), default=float('inf'))
        results.append((label, len(shared), worst))
    return results


def main():
    old, new = (json.load(open(path)) for path in sys.argv[1:3])
    failed = False
    for label, count, worst in compare(old, new):
        ok = count > 0 and worst <= TOLERANCE
        failed |= not ok
        print(f'{label:14s} {count:3d} shared windows, worst relative difference {worst:.2e}  {"OK" if ok else "MISMATCH"}')
    sys.exit(1 if failed else 0)


if __name__ == '__main__':
    main()
