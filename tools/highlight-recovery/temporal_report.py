"""Tables for TEMPORAL_RESULTS.md from temporal_results.json.
Usage: python3 -I temporal_report.py [temporal_results.json]  (prints Markdown)"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SEQ_LABEL = {
    'moving_lights': 'moving lights', 'moving_specular': 'moving reflections', 'fade_up': 'slow brightening',
    'static': 'still, noise 0.6', 'static_heavy': 'still, noise 2.0', 'moving_lights_heavy': 'moving lights, noise 2.0',
    'cuts': 'two cuts', 'moving_lights_clean': 'moving lights, no noise', 'moving_specular_clean': 'moving reflections, no noise',
}


def verdict(r, off, rel, floor):
    bad = []
    if r['flicker'] > rel * off['flicker']:
        bad.append('px')
    for k in ('object_flicker', 'peak_flicker'):
        if r[k] > rel * off[k] and r[k] >= floor:
            bad.append({'object_flicker': 'obj', 'peak_flicker': 'peak'}[k])
    return 'pass' if not bad else 'over (' + ', '.join(bad) + ')'


def tables(d, methods=None):
    res = d['results']
    rel, floor = d['rel_limit'], d['abs_floor']
    out = []
    for eng in dict.fromkeys(r['engine'] for r in res):
        out.append(f'### {eng}\n')
        out.append('| sequence | method | accuracy (stops) | flicker | vs off | core flicker | object | peak | verdict |')
        out.append('|---|---|---:|---:|---:|---:|---:|---:|---|')
        for seq in dict.fromkeys(r['sequence'] for r in res):
            rows = {r['method']: r for r in res if r['engine'] == eng and r['sequence'] == seq}
            off = rows.get('off')
            for m in (methods or rows):
                if m not in rows:
                    continue
                r = rows[m]
                vs = f"{(r['flicker'] / off['flicker'] - 1) * 100:+.0f}%" if off and m != 'off' else ''
                v = verdict(r, off, rel, floor) if off and m != 'off' else ''
                out.append(f"| {SEQ_LABEL.get(seq, seq)} | {m} | {r['accuracy']:.3f} | {r['flicker']:.4f} | {vs} | "
                           f"{r.get('core_flicker', 0):.4f} | {r['object_flicker']:.4f} | {r['peak_flicker']:.4f} | {v} |")
        out.append('')
    return '\n'.join(out)


if __name__ == '__main__':
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, 'temporal_results.json')
    print(tables(json.load(open(path))))
