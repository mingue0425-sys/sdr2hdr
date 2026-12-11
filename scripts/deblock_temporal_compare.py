"""Compares HDRSample --temporal-probe with scripts/deblock_temporal_parity.py, frame by frame.
Usage: python3 -I scripts/deblock_temporal_compare.py PARITY_DIR [SCENE ...]"""
import json, os, sys
import numpy as np
root = sys.argv[1]
scenes = sys.argv[2:] or sorted(d for d in os.listdir(root) if os.path.isfile(os.path.join(root, d, 'ref.json')))
worst = 0.0; mismatches = 0
for s in scenes:
    d = os.path.join(root, s)
    ref = json.load(open(os.path.join(d, 'ref.json'))); met = json.load(open(os.path.join(d, 'metal', 'metal.json')))
    w, h = ref['width'], ref['height']
    rows = []
    for i, (r, m) in enumerate(zip(ref['decisions'], met['decisions'])):
        o = np.fromfile(os.path.join(d, f'ref-{i:03d}.f32'), np.float32).astype(np.float64)
        mo = np.fromfile(os.path.join(d, 'metal', f'out-{i:03d}.f32'), np.float32).astype(np.float64)
        a = np.fromfile(os.path.join(d, f'refavg-{i:03d}.f32'), np.float32).astype(np.float64)
        ma = np.fromfile(os.path.join(d, 'metal', f'avg-{i:03d}.f32'), np.float32).astype(np.float64)
        e = np.abs(o - mo); ea = np.abs(a - ma)
        worst = max(worst, e.max())
        flags = []
        if r['path'] != m['path']: flags.append(f"path {r['path']}/{m['path']}")
        if r['cut'] != m['cut']: flags.append(f"cut {r['cut']}/{m['cut']}")
        if r['globalShift'] is not None and r['globalShift'] != m.get('globalShift'): flags.append(f"global {r['globalShift']}/{m.get('globalShift')}")
        if r['tiles'] is not None and r['tiles'] != m.get('tiles'):
            diff = sum(1 for x, y in zip(r['tiles'], m.get('tiles') or []) if x != y); flags.append(f'tiles {diff} differ')
        if abs(r['movedShare'] - m['movedShare']) > 1e-9: flags.append(f"moved {r['movedShare']:.4f}/{m['movedShare']:.4f}")
        if abs(r['resetShare'] - m['resetShare']) > 1e-9: flags.append(f"reset {r['resetShare']:.5f}/{m['resetShare']:.5f}")
        mismatches += bool(flags)
        rows.append(f"  {i:2d} {r['path'][0]}{'C' if r['cut'] else ' '} out max {e.max():.2e} p99.9 {np.percentile(e, 99.9):.2e} n>1e-3 {int((e > 1e-3).sum()):6d}  avg max {ea.max():.2e}  noise {r['noiseMedian']:.4f}/{m['noiseMedian']:.4f}  gpu {m['gpuMilliseconds']:.1f} ms {'  '.join(flags)}")
    print(s); print('\n'.join(rows))
print(f'worst output difference {worst:.3e} codes, frames with a differing decision: {mismatches}')
