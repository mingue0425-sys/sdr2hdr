"""Grain guard and gate study: V-64 and V-128 with and without the grain guard, with the design's union gate and the
gradient gate, on the two clean skies and on grainy skies (film grain new every frame, after the codec).

Run: python3 -I tools/deblock-reference/grain_study.py [--quick] [--out grain_results.json]

Measures (sky = everything outside the texture, edge and grain-patch regions):
- banding: mean |9x9 box of output - 9x9 box of the grain-free truth| over the sky; the staircase that is left.
- grid: share of grid-line pairs (x or y = 0 mod 16) in the sky that step by more than half a code after a 1x17
  mean along the grid line (a block step survives it, grain dots do not).
- grain kept: std of (output - its 9x9 box) over the sky, divided by the same for the source; 1 = grain as decoded.
  On the clean skies it is the grain patch's own ratio.
- texture, temporal, max added step, 2-code edge kept: as in compare.py.
"""
import argparse
import json
import os
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import deblock_reference as ref  # noqa: E402
import metrics  # noqa: E402
import synthetic  # noqa: E402
from compare import edge_kept, region_mask  # noqa: E402

SCENES = {
    'sunset': {'plateau': 75.0, 'grain_std': 0.0},
    'shallow': {'plateau': 220.0, 'grain_std': 0.0},
    'sunset+faint grain': {'plateau': 75.0, 'grain_std': 0.2},
    'sunset+grain': {'plateau': 75.0, 'grain_std': 0.35},
    'shallow+faint grain': {'plateau': 220.0, 'grain_std': 0.2},
}
CONFIGS = [{'variant': 'off'}] + [
    {'variant': v, 'keep_grain': kg, 'gate': gate}
    for gate in ('union', 'gradient', 'robust') for v in ('64', '128') for kg in (False, True)
]


def high_pass_std(y, mask):
    return float(np.std((y - metrics.box_mean(y, 9))[mask]))


def line_mean(y, axis, size=17):
    """Mean over size pixels along one axis (edges cut), so a step across the other axis is kept."""
    c = np.cumsum(np.pad(y, [(1, 0), (0, 0)] if axis == 0 else [(0, 0), (1, 0)]), axis=axis)
    n = y.shape[axis]
    r = size // 2
    lo = np.clip(np.arange(n) - r, 0, n)
    hi = np.clip(np.arange(n) + r + 1, 0, n)
    if axis == 0:
        return (c[hi, :] - c[lo, :]) / (hi - lo)[:, None]
    return (c[:, hi] - c[:, lo]) / (hi - lo)[None, :]


def grid_share(y, mask, period=16):
    """Share of grid-line pairs with a step > 0.5 code, after averaging along the line."""
    dx = np.abs(np.diff(line_mean(y, 0), axis=1))[:, period - 1::period]
    dy = np.abs(np.diff(line_mean(y, 1), axis=0))[period - 1::period, :]
    mx = (mask[:, 1:] & mask[:, :-1])[:, period - 1::period]
    my = (mask[1:, :] & mask[:-1, :])[period - 1::period, :]
    steps = np.concatenate([dx[mx], dy[my]]) > 0.5
    return float(steps.mean()) if steps.size else 0.0


def evaluate(outputs, sources, truths, grainy):
    shape = sources[0].shape
    detail = region_mask(shape, ['texture', 'edge3', 'edge2'])
    patch = region_mask(shape, ['grain'])
    sky = ~(detail | region_mask(shape, ['grain']))
    # Keep a margin away from the detail regions so their edges do not count as sky.
    sky &= metrics.box_mean((~sky).astype(np.float64), 33) == 0
    banding, grid, kept, texture, steps = [], [], [], [], []
    for y, src, t in zip(outputs, sources, truths):
        smooth_out = metrics.box_mean(y, 9)
        banding.append(float(np.abs(smooth_out - metrics.box_mean(t, 9))[sky].mean()))
        grid.append(grid_share(y, sky))
        region = sky if grainy else patch
        kept.append(high_pass_std(y, region) / high_pass_std(src, region))
        texture.append(metrics.flat_residual(y, detail & ~metrics.flat_mask(src)))
        steps.append(metrics.max_added_step(y, src, sky))
    return {
        'banding': float(np.mean(banding)), 'grid': float(np.mean(grid)), 'grain_kept': float(np.mean(kept)),
        'texture_residual': float(np.mean(texture)), 'max_added_step': float(np.max(steps)),
        'temporal': float(metrics.temporal(outputs, [sky] * len(outputs))),
        'edge2_kept': edge_kept(outputs, sources, 'edge2'), 'edge3_kept': edge_kept(outputs, sources, 'edge3'),
    }


def label(c):
    if c['variant'] == 'off':
        return 'off'
    return f"V-{c['variant']} {c['gate']}{' +guard' if c['keep_grain'] else ''}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'grain_results.json'))
    parser.add_argument('--quick', action='store_true', help='3 frames instead of 8')
    args = parser.parse_args()
    frames = 3 if args.quick else 8
    start = time.time()
    results = {}
    for name, scene in SCENES.items():
        sources, truths = synthetic.make_frames(frames=frames, **scene)
        rows = []
        for c in CONFIGS:
            if c['variant'] == 'off':
                outputs = [s.astype(np.float64) for s in sources]
            else:
                outputs = [ref.deblock(s, c['variant'], 1.0, 1.0, 1.0, keep_grain=c['keep_grain'], gate=c['gate'])
                           for s in sources]
            rows.append({**c, 'label': label(c), **evaluate(outputs, sources, truths, scene['grain_std'] > 0)})
        off = rows[0]
        for r in rows:
            r['texture_change'] = r['texture_residual'] / off['texture_residual'] - 1
            r['temporal_change'] = r['temporal'] / off['temporal'] - 1
        results[name] = rows
        print(f'## {name} ({frames} frames)')
        print(f"{'setting':<26}{'banding':>9}{'grid':>8}{'grain':>8}{'texture':>9}{'temporal':>10}{'step':>7}{'edge2':>7}")
        for r in rows:
            print(f"{r['label']:<26}{r['banding']:9.4f}{r['grid']:8.2%}{r['grain_kept']:8.3f}"
                  f"{r['texture_change']:+9.2%}{r['temporal_change']:+10.2%}{r['max_added_step']:7.3f}"
                  f"{r['edge2_kept']:7.2f}")
    print(f'{time.time() - start:.1f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': frames, 'scenes': results}, f, indent=1)


if __name__ == '__main__':
    main()
