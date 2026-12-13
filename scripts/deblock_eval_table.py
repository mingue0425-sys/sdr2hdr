"""Prints a markdown table of HDRSample --source-study summaries and writes summary-only copies.

Usage: python3 -I scripts/deblock_eval_table.py OUT_DIR REPORT.json [REPORT.json ...]
"""
import json, os, sys

out_dir, reports = sys.argv[1], sys.argv[2:]
os.makedirs(out_dir, exist_ok=True)
def f(v, n=4):
    return '-' if v is None else (f'{v:.{n}f}' if isinstance(v, (int, float)) else str(v))
def order(name):
    base = ('source', 'off', 'on')
    return (base.index(name), name) if name in base else (3 + name.endswith('.stored'), name)
def pct(a, b):
    return '-' if a is None or not b else f'{(a / b - 1) * 100:+.1f}%'
rows, versus = [], []
for path in reports:
    r = json.load(open(path))
    name = os.path.splitext(os.path.basename(path))[0]
    slim = {k: v for k, v in r.items() if k != 'perFrame'}
    json.dump(slim, open(os.path.join(out_dir, name + '.summary.json'), 'w'), indent=1, sort_keys=True)
    summary = r['summary']
    for panel in sorted(summary, key=order):
        s = summary[panel]
        g32, g16 = s['grid']['32'], s['grid']['16']
        rows.append(f"| {name} | {panel} | {s['frames']} | {f(s.get('flatShare'),3)} | {f(s.get('flatResidual'))} | {f(s.get('flatGrain'))} | "
                    f"{f(g32.get('onShare'))} | {f(g32.get('offShare'))} | {f(g32.get('ratio'),2)} | {f(g16.get('ratio'),2)} | {f(s.get('temporal'))} | "
                    f"{f(s.get('textureResidual'),3)} | {f(s.get('textureGrain'))} | {f(s.get('textureLaplacian'))} | {f(s.get('maxAddedStep'),3)} |")
    # Deblock variants: output panels against off, stored panels (source codes) against source.
    off, src = summary.get('off'), summary.get('source')
    for panel in sorted(p for p in summary if p.startswith('deblock-') and not p.endswith('.stored')):
        o, st = summary[panel], summary.get(panel + '.stored')
        if not (off and src and st): continue
        versus.append(f"| {name} | {panel} | {pct(o.get('flatResidual'), off.get('flatResidual'))} | {pct(o.get('temporal'), off.get('temporal'))} | "
                      f"{pct(o.get('textureResidual'), off.get('textureResidual'))} | {pct(o.get('textureLaplacian'), off.get('textureLaplacian'))} | "
                      f"{f(src.get('flatResidual'))} → {f(st.get('flatResidual'))} | {f(src.get('flatGrain'))} → {f(st.get('flatGrain'))} | "
                      f"{f(src['grid']['32'].get('ratio'),2)} → {f(st['grid']['32'].get('ratio'),2)} | "
                      f"{f(src['grid']['32'].get('onShare'))} → {f(st['grid']['32'].get('onShare'))} | {f(st.get('maxAddedStep'),3)} |")
print('| Clip | Panel | Frames | Flat share | Flat residual | Flat grain | Grid32 on | Grid32 off | Ratio32 | Ratio16 | Temporal | Texture residual | Texture grain | Laplacian | Max added step |')
print('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
print('\n'.join(rows))
if versus:
    print()
    print('| Clip | Variant | Flat residual vs off | Temporal vs off | Texture residual vs off | Laplacian vs off | '
          'Stored flat residual (source → on) | Stored flat grain | Stored ratio32 | Stored grid32 on | Stored max added step |')
    print('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
    print('\n'.join(versus))
