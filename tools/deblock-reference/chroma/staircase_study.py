"""Stage 1: how big is the chroma staircase after HDR expansion, next to the luma staircase the luma deblock fixes.

For each scene and preset (luma stored exactly, so only chroma is quantised, unless noted):
- 'chroma float'      : chroma at 4:2:0 but not quantised (upsampling alone);
- 'chroma pixel'      : 8-bit per-pixel rounding, no DC-only blocks (the best 8-bit can do without dither);
- 'chroma dc0.8/2.0'  : VP9-like DC-only chroma blocks (0.8: as the luma study; 2.0: harsher chroma quantiser);
- 'luma dc0.8'        : the luma staircase alone (chroma float), the problem the luma deblock was built for;
- 'luma+chroma dc0.8/2.0': both coded; 'luma deblocked + chroma dc0.8/2.0': what is left after the luma deblock
  (V-128 gradient gate, the round 2 pick).
Reference: truth Y'CbCr at every luma pixel through the same model. Writes staircase_results.json.
"""
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import numpy as np
import chroma_synthetic as cs
import measure as ms
from deblock_reference import deblock  # noqa: E402


def luma_deblock(y):
    return deblock(y, variant='128', range_codes=1.0, clamp_codes=1.0, strength=1.0, gate='gradient')


def run(height=720, width=1280, presets=('v5', 'v5-film', 'v5-impact'), scenes=tuple(cs.SCENES)):
    rows = []
    for scene in scenes:
        ty, tcb, tcr = cs.make_frame(scene, height, width, chroma_dc=None, luma='exact')['truth']
        mask = np.ones((height, width), bool)
        mask[:4] = mask[-4:] = False
        mask[:, :4] = mask[:, -4:] = False
        cases = {}
        f = cs.make_frame(scene, height, width, chroma_dc=None, luma='exact')
        cases['chroma float'] = (f['y'], f['cb'], f['cr'])
        f = cs.make_frame(scene, height, width, chroma_dc=0.0, luma='exact')
        cases['chroma pixel'] = (f['y'], f['cb'], f['cr'])
        for dc in (0.8, 2.0):
            f = cs.make_frame(scene, height, width, chroma_dc=dc, luma='exact')
            cases[f'chroma dc{dc}'] = (f['y'], f['cb'], f['cr'])
        f = cs.make_frame(scene, height, width, luma_dc=0.8, chroma_dc=None, luma='coded')
        cases['luma dc0.8'] = (f['y'], f['cb'], f['cr'])
        for dc in (0.8, 2.0):
            f = cs.make_frame(scene, height, width, luma_dc=0.8, chroma_dc=dc, luma='coded')
            cases[f'luma+chroma dc{dc}'] = (f['y'], f['cb'], f['cr'])
            cases[f'luma deblocked + chroma dc{dc}'] = (luma_deblock(f['y']), f['cb'], f['cr'])
        for preset in presets:
            ref = ms.output(ty, tcb, tcr, preset)
            for name, (y, cb, cr) in cases.items():
                for up in ('nearest', 'bilinear'):
                    if name.startswith('luma dc') and up == 'bilinear':
                        continue
                    out = ms.output(y, cs.upsample(cb, height, width, up), cs.upsample(cr, height, width, up), preset)
                    r = ms.report(out, ref, mask)
                    r.update(scene=scene, preset=preset, case=name, upsample=up)
                    rows.append(r)
                    print(f"{scene:8s} {preset:9s} {name:30s} {up:8s} err95 {r['err_p95']:5.2f} "
                          f"stepmax {r['step_max']:5.2f} >1/Mpx {r['steps_over_1_per_mpx']:8.0f} "
                          f">2/Mpx {r['steps_over_2_per_mpx']:7.0f} grid {r['on_grid_share_of_big']:.2f}", flush=True)
    return rows


if __name__ == '__main__':
    t0 = time.time()
    quick = '--quick' in sys.argv
    rows = run(360, 640, presets=('v5',)) if quick else run()
    if not quick:
        with open(os.path.join(HERE, 'staircase_results.json'), 'w') as fh:
            json.dump(rows, fh, indent=1)
    print(f'{time.time() - t0:.0f} s')
