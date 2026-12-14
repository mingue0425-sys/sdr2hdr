"""Tables for OFFLINE_RESULTS.md from offline_results.json.
Usage: python3 -I offline_report.py [offline_results.json]  (prints Markdown)"""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from temporal_report import SEQ_LABEL, verdict

HERE = os.path.dirname(os.path.abspath(__file__))
METHODS = ['off', 'per-frame', 'temporal', 'offline maps only', 'offline',
           'per-frame 1/4', 'temporal 1/4', 'offline 1/4']


def pct(a, b):
    return f'{(a / b - 1) * 100:+.0f}%'


def tables(d, methods=METHODS):
    res = d['results']
    rel, floor = d['rel_limit'], d['abs_floor']
    out = []
    for eng in dict.fromkeys(r['engine'] for r in res):
        out.append(f'### {eng}\n')
        out.append('| sequence | method | accuracy | flicker vs off | core | object | peak | edge band flicker | edge band accuracy | verdict |')
        out.append('|---|---|---:|---:|---:|---:|---:|---:|---:|---|')
        for seq in dict.fromkeys(r['sequence'] for r in res):
            rows = {r['method']: r for r in res if r['engine'] == eng and r['sequence'] == seq}
            off = rows.get('off')
            for m in methods:
                if m not in rows:
                    continue
                r = rows[m]
                vs = f"{off['flicker']:.4f}" if m == 'off' else pct(r['flicker'], off['flicker'])
                v = '' if m == 'off' else verdict(r, off, rel, floor)
                out.append(f"| {SEQ_LABEL.get(seq, seq)} | {m} | {r['accuracy']:.3f} | {vs} | "
                           f"{r.get('core_flicker', 0):.4f} | {r['object_flicker']:.4f} | {r['peak_flicker']:.4f} | "
                           f"{r['band_flicker']:.4f} | {r['band_accuracy']:.3f} | {v} |")
        out.append('')
    return '\n'.join(out)


def summary(d, methods=('per-frame', 'temporal', 'offline maps only', 'offline', 'offline 1/4')):
    """Sequences passing per method and engine, and the worst flicker vs off."""
    res = d['results']
    rel, floor = d['rel_limit'], d['abs_floor']
    out = ['| engine | method | sequences passing | worst flicker vs off | worst sequence |', '|---|---|---:|---:|---|']
    for eng in dict.fromkeys(r['engine'] for r in res):
        seqs = list(dict.fromkeys(r['sequence'] for r in res if r['engine'] == eng))
        for m in methods:
            ok, n, worst = 0, 0, (-1e9, '')
            for seq in seqs:
                rows = {r['method']: r for r in res if r['engine'] == eng and r['sequence'] == seq}
                if m not in rows or 'off' not in rows:
                    continue
                r, off = rows[m], rows['off']
                n += 1
                ok += verdict(r, off, rel, floor) == 'pass'
                x = r['flicker'] / off['flicker'] - 1
                if x > worst[0]:
                    worst = (x, SEQ_LABEL.get(seq, seq))
            if n:
                out.append(f'| {eng} | {m} | {ok} / {n} | {worst[0] * 100:+.0f}% | {worst[1]} |')
    return '\n'.join(out)


if __name__ == '__main__':
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'offline_results.json')
    d = json.load(open(path))
    print(summary(d))
    print()
    print(tables(d))
