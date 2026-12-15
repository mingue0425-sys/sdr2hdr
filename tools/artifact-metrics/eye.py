"""Blind A/B verdicts as data (upgrade item 1, M2).

HDRPlayer --blind-ab (scripts/blind-ab.sh) writes, per session, in .build/blind-ab/:
  blind-ab-<time>-<tag>.jsonl             one line per verdict: time, showing (A|B), verdict (A|B|same), video,
                                          seconds, edrHeadroom. No preset names.
  blind-ab-<time>-<tag>-assignment.json   written on quit: {"assignment": {"A": preset, "B": preset}, ...}
  blind-ab-<time>-<tag>.seal              base64 of {"first","second","seed"} (for a crash before quit)

This script de-blinds each finished session and keeps it in the repository:

    python3 -I tools/artifact-metrics/eye.py collect .build/blind-ab [--out results/eye] [--clips results/eye/clips.json]
    python3 -I tools/artifact-metrics/eye.py tally [results/eye]

collect writes results/eye/sessions/<stem>.json (one per session: the pair, where the assignment came from, every
verdict with the preferred preset spelled out) and results/eye/summary.json + summary.md (tally per preset pair:
wins, same, a two-sided sign test on the non-same verdicts, and per video). A session is collected only once it
has an assignment file, or, with --use-seal, from its seal (after a crash). Sessions already in results/eye are
skipped, so collect can be run after every session. Video names are kept as the player shows them (the file
name), never a full path.
"""
import argparse
import base64
import glob
import json
import math
import os
import sys

MASK64 = (1 << 64) - 1


def splitmix64(seed):
    """First SplitMix64 output for the seed (BlindABSession.swaps)."""
    z = (seed + 0x9E3779B97F4A7C15) & MASK64
    z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & MASK64
    z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & MASK64
    return z ^ (z >> 31)


def swaps(seed):
    """True when "A" is the second preset of the command line."""
    return splitmix64(seed) >> 63 == 1


def unseal(text):
    """{"A": preset, "B": preset} from a .seal file's text (BlindABSession.unseal)."""
    data = json.loads(base64.b64decode(text.strip()))
    if 'seed' in data:
        s = swaps(int(data['seed']))
        return {'A': data['second'] if s else data['first'], 'B': data['first'] if s else data['second']}
    return {'A': data['A'], 'B': data['B']}


def pair_key(a, b):
    return ' vs '.join(sorted([a, b]))


def load_sessions(log_dir, use_seal=False):
    sessions = []
    for log in sorted(glob.glob(os.path.join(log_dir, 'blind-ab-*.jsonl'))):
        stem = log[:-len('.jsonl')]
        name = os.path.basename(stem)
        source, assignment, extra = None, None, {}
        if os.path.exists(stem + '-assignment.json'):
            with open(stem + '-assignment.json') as f:
                doc = json.load(f)
            assignment = doc['assignment']
            source = 'assignment'
            extra = {k: doc[k] for k in ('started', 'finished') if k in doc}
        elif use_seal and os.path.exists(stem + '.seal'):
            with open(stem + '.seal') as f:
                assignment = unseal(f.read())
            source = 'seal'
        if assignment is None:
            print(f'skip {name}: no assignment yet (quit the player, or --use-seal after a crash)', file=sys.stderr)
            continue
        records = []
        with open(log) as f:
            for line in f:
                if not line.strip():
                    continue
                v = json.loads(line)
                verdict = v['verdict']
                preferred = assignment[verdict] if verdict in ('A', 'B') else None
                records.append({
                    'time': v.get('time'), 'video': os.path.basename(str(v.get('video', ''))),
                    'seconds': v.get('seconds'), 'showing': v.get('showing'),
                    'showing_preset': assignment.get(v.get('showing')), 'verdict': verdict,
                    'preferred': preferred,
                    'pair': pair_key(assignment['A'], assignment['B']),
                    'edr_headroom': v.get('edrHeadroom'), 'session': name,
                })
        sessions.append({'session': name, 'assignment': assignment, 'assignment_from': source,
                         'pair': pair_key(assignment['A'], assignment['B']), 'verdicts': len(records),
                         'records': records, **extra})
    return sessions


def sign_test(k, n):
    """Two-sided exact binomial test of k successes in n at p = 0.5."""
    if n == 0:
        return 1.0
    lo = min(k, n - k)
    p = sum(math.comb(n, i) for i in range(0, lo + 1)) / 2 ** n
    return min(1.0, 2 * p)


def tally(records):
    out = {}
    for r in records:
        t = out.setdefault(r['pair'], {'wins': {}, 'same': 0, 'verdicts': 0, 'videos': {}, 'sessions': set()})
        names = r['pair'].split(' vs ')
        for nm in names:
            t['wins'].setdefault(nm, 0)
        t['verdicts'] += 1
        t['sessions'].add(r['session'])
        v = t['videos'].setdefault(r['video'], {nm: 0 for nm in names} | {'same': 0})
        if r['preferred'] is None:
            t['same'] += 1
            v['same'] += 1
        else:
            t['wins'][r['preferred']] += 1
            v[r['preferred']] += 1
    for key, t in out.items():
        a, b = key.split(' vs ')
        n = t['wins'][a] + t['wins'][b]
        t['sign_test_p'] = sign_test(t['wins'][a], n)
        t['sessions'] = sorted(t['sessions'])
        t['leader'] = a if t['wins'][a] > t['wins'][b] else b if t['wins'][b] > t['wins'][a] else None
    return out


def summary_md(tallies, clips=None):
    lines = ['# Blind A/B tallies', '',
             'Made by `tools/artifact-metrics/eye.py`. One viewer (the owner); p is a two-sided sign test on the',
             'non-"same" verdicts, so read p < 0.05 as "not chance" for this viewer only.', '',
             '| Pair | Verdicts | Wins | Same | p | Sessions |', '| --- | ---: | --- | ---: | ---: | ---: |']
    for key, t in sorted(tallies.items()):
        wins = ', '.join(f'{k} {v}' for k, v in t['wins'].items())
        lines.append(f"| {key} | {t['verdicts']} | {wins} | {t['same']} | {t['sign_test_p']:.3f} | {len(t['sessions'])} |")
    lines += ['', '## Per video', '']
    for key, t in sorted(tallies.items()):
        lines.append(f'### {key}')
        lines.append('')
        names = key.split(' vs ')
        lines.append(f'| Video | {names[0]} | {names[1]} | same |')
        lines.append('| --- | ---: | ---: | ---: |')
        for video, v in sorted(t['videos'].items()):
            flag = '' if not clips or video in clips else ' (not in clips.json)'
            lines.append(f"| {video}{flag} | {v[names[0]]} | {v[names[1]]} | {v['same']} |")
        lines.append('')
    return '\n'.join(lines) + '\n'


def write_tally(out_dir, clips_path=None):
    records = []
    for p in sorted(glob.glob(os.path.join(out_dir, 'sessions', '*.json'))):
        with open(p) as f:
            records += json.load(f)['records']
    clips = None
    if clips_path and os.path.exists(clips_path):
        with open(clips_path) as f:
            clips = {c['video'] for c in json.load(f)['clips']}
    t = tally(records)
    with open(os.path.join(out_dir, 'summary.json'), 'w') as f:
        json.dump(t, f, indent=1, sort_keys=True)
    with open(os.path.join(out_dir, 'summary.md'), 'w') as f:
        f.write(summary_md(t, clips))
    return t


def main(argv=None):
    ap = argparse.ArgumentParser(description='Keep blind A/B verdicts as data.')
    sub = ap.add_subparsers(dest='cmd', required=True)
    c = sub.add_parser('collect')
    c.add_argument('log_dir', help='the --blind-ab-log directory (default of the player: .build/blind-ab)')
    c.add_argument('--out', default='results/eye')
    c.add_argument('--clips', default=None, help='clip list to flag verdicts on other videos')
    c.add_argument('--use-seal', action='store_true', help='de-blind sessions without an assignment from the seal')
    t = sub.add_parser('tally')
    t.add_argument('out', nargs='?', default='results/eye')
    t.add_argument('--clips', default=None)
    args = ap.parse_args(argv)
    if args.cmd == 'collect':
        os.makedirs(os.path.join(args.out, 'sessions'), exist_ok=True)
        added = 0
        for s in load_sessions(args.log_dir, args.use_seal):
            path = os.path.join(args.out, 'sessions', s['session'] + '.json')
            if os.path.exists(path):
                continue
            with open(path, 'w') as f:
                json.dump(s, f, indent=1)
            added += 1
        print(f'added {added} session(s)')
        clips = args.clips or os.path.join(args.out, 'clips.json')
        tallies = write_tally(args.out, clips)
    else:
        tallies = write_tally(args.out, args.clips or os.path.join(args.out, 'clips.json'))
    for key, tl in sorted(tallies.items()):
        wins = ', '.join(f'{k} {v}' for k, v in tl['wins'].items())
        print(f"{key}: {tl['verdicts']} verdicts; {wins}; same {tl['same']}; p {tl['sign_test_p']:.3f}")


if __name__ == '__main__':
    main()
