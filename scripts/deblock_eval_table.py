"""Prints a markdown table of HDRSample --source-study summaries and writes summary-only copies.

Usage: python3 -I scripts/deblock_eval_table.py OUT_DIR REPORT.json [REPORT.json ...]
"""
import json, os, sys

out_dir, reports = sys.argv[1], sys.argv[2:]
os.makedirs(out_dir, exist_ok=True)
def f(v, n=4):
    return '-' if v is None else (f'{v:.{n}f}' if isinstance(v, (int, float)) else str(v))
rows = []
for path in reports:
    r = json.load(open(path))
    name = os.path.splitext(os.path.basename(path))[0]
    slim = {k: v for k, v in r.items() if k != 'perFrame'}
    json.dump(slim, open(os.path.join(out_dir, name + '.summary.json'), 'w'), indent=1, sort_keys=True)
    for panel in ('source', 'off', 'on'):
        s = r['summary'].get(panel)
        if not s: continue
        g32, g16 = s['grid']['32'], s['grid']['16']
        rows.append(f"| {name} | {panel} | {s['frames']} | {f(s.get('flatShare'),3)} | {f(s.get('flatResidual'))} | {f(s.get('flatGrain'))} | "
                    f"{f(g32.get('onShare'))} | {f(g32.get('offShare'))} | {f(g32.get('ratio'),2)} | {f(g16.get('ratio'),2)} | {f(s.get('temporal'))} | "
                    f"{f(s.get('textureResidual'),3)} | {f(s.get('textureGrain'))} | {f(s.get('textureLaplacian'))} | {f(s.get('maxAddedStep'),3)} |")
print('| Clip | Panel | Frames | Flat share | Flat residual | Flat grain | Grid32 on | Grid32 off | Ratio32 | Ratio16 | Temporal | Texture residual | Texture grain | Laplacian | Max added step |')
print('| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |')
print('\n'.join(rows))
