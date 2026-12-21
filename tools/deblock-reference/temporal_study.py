"""Round 3: the temporal deblock (temporal.py) against the round 2 single-frame settings at 196796a, on frames with
film grain new every frame, and on a panning scene.

Run: python3 -I tools/deblock-reference/temporal_study.py [--quick] [--out temporal_results.json]

Every setting is V-64/V-128 at strength 1, range 1, clamp 1. Frames 0-3 are the temporal filter's warm-up (frame 0
is the single-frame result); the table measures frames 4 onwards, and `warmup` in the JSON gives the banding of
each frame. Measures as in grain_study.py (sky outside the detail regions with a 33-px margin; on the panning scene
the regions move with the picture), plus:
- detail change: mean |output - source| over the texture and edge regions (a ghost of moving detail shows here);
- error: mean |9x9 box of output - 9x9 box of truth| over the whole frame, detail included.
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
import temporal  # noqa: E402
from grain_study import grid_share, high_pass_std  # noqa: E402

SCENES = {
    'sunset': {'plateau': 75.0, 'grain_std': 0.0},
    'shallow': {'plateau': 220.0, 'grain_std': 0.0},
    'sunset+faint grain': {'plateau': 75.0, 'grain_std': 0.2},
    'sunset+grain': {'plateau': 75.0, 'grain_std': 0.35},
    'sunset+heavy grain': {'plateau': 75.0, 'grain_std': 0.5},
    'shallow+faint grain': {'plateau': 220.0, 'grain_std': 0.2},
    'sunset+faint grain, pan 3 px': {'plateau': 75.0, 'grain_std': 0.2, 'pan': 3},
}
CONFIGS = [
    {'label': 'off'},
    {'label': 'R2 V-128 gradient', 'variant': '128', 'gate': 'gradient', 'keep_grain': False},
    {'label': 'R2 V-128 gradient +guard', 'variant': '128', 'gate': 'gradient', 'keep_grain': True},
    {'label': 'R2 V-128 union +guard', 'variant': '128', 'gate': 'union', 'keep_grain': True},
    {'label': 'R3 temporal V-128', 'variant': '128', 'temporal': True, 'keep_grain': False},
    {'label': 'R3 temporal V-64', 'variant': '64', 'temporal': True, 'keep_grain': False},
]
SKIP = 4


def run(c, sources):
    if c['label'] == 'off':
        return [s.astype(np.float64) for s in sources], None
    if c.get('temporal'):
        t = temporal.TemporalDeblock(variant=c['variant'], keep_grain=c['keep_grain'])
        return [t(s) for s in sources], t
    return [ref.deblock(s, c['variant'], 1.0, 1.0, 1.0, keep_grain=c['keep_grain'], gate=c['gate'])
            for s in sources], None


def grain_correlation(y, src, clean, mask):
    """Share of the decoded grain pattern (grainy source - the same frame decoded without grain) that is still in the
    output, after a 9x9 high-pass: regression of the output's high-pass on the grain's. Removing the staircase does
    not lower it (unlike the high-pass std ratio, which counts block steps as grain)."""
    g = src - clean
    hg = (g - metrics.box_mean(g, 9))[mask]
    hy = (y - metrics.box_mean(y, 9))[mask]
    hc = (clean - metrics.box_mean(clean, 9))[mask]
    return float(np.dot(hy - hc, hg) / np.dot(hg, hg))


def step_share(y, src, mask):
    """Share of adjacent pairs with equal source codes in the mask whose output differs by more than 0.25 code."""
    over, total = 0, 0
    for axis in (0, 1):
        d = np.abs(np.diff(y, axis=axis))
        s = np.diff(src, axis=axis) == 0
        m = (mask[1:, :] & mask[:-1, :]) if axis == 0 else (mask[:, 1:] & mask[:, :-1])
        sel = m & s
        over += int((d[sel] > 0.25).sum())
        total += int(sel.sum())
    return over / total if total else 0.0


def evaluate(outputs, sources, truths, grainy, pan, first, cleans=None):
    shape = sources[0].shape
    banding, grid, kept, steps, detail_change, error, skies, ratios = [], [], [], [], [], [], [], []
    shares, corr = [], []
    rows, cols = synthetic.REGIONS['edge2']
    for i, (y, src, t) in enumerate(zip(outputs, sources, truths)):
        f = first + i
        detail = synthetic.region_at(shape, ['texture', 'edge3', 'edge2'], f, pan)
        patch = synthetic.region_at(shape, ['grain'], f, pan)
        sky = ~(detail | patch)
        sky &= metrics.box_mean((~sky).astype(np.float64), 33) == 0
        skies.append(sky)
        smooth_t = metrics.box_mean(t, 9)
        smooth_y = metrics.box_mean(y, 9)
        banding.append(float(np.abs(smooth_y - smooth_t)[sky].mean()))
        error.append(float(np.abs(smooth_y - smooth_t).mean()))
        grid.append(grid_share(y, sky))
        region = sky if grainy else patch
        kept.append(high_pass_std(y, region) / high_pass_std(src, region))
        steps.append(metrics.max_added_step(y, src, sky))
        shares.append(step_share(y, src, sky))
        if cleans is not None:
            corr.append(grain_correlation(y, src, cleans[i], sky))
        detail_change.append(float(np.abs(y - src)[detail].mean()))
        x = (cols.start + pan * f) % shape[1]
        a = y[rows.start + 8:rows.stop - 8]
        b = src[rows.start + 8:rows.stop - 8]
        ratios.append((a[:, x + 2] - a[:, x - 3]).mean() / (b[:, x + 2] - b[:, x - 3]).mean())
    return {
        'banding': float(np.mean(banding)), 'grid': float(np.mean(grid)), 'grain_kept': float(np.mean(kept)),
        'max_added_step': float(np.max(steps)), 'detail_change': float(np.mean(detail_change)),
        'error': float(np.mean(error)), 'temporal': float(metrics.temporal(outputs, skies)),
        'edge2_kept': float(np.mean(ratios)), 'step_share': float(np.mean(shares)),
        'grain_correlation': float(np.mean(corr)) if corr else None,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                      'temporal_results.json'))
    parser.add_argument('--quick', action='store_true', help='8 frames instead of 12')
    parser.add_argument('--scene', help='run one scene only')
    args = parser.parse_args()
    frames = 8 if args.quick else 12
    start = time.time()
    results = {}
    for name, scene in SCENES.items():
        if args.scene and name != args.scene:
            continue
        sources, truths = synthetic.make_frames(frames=frames, **scene)
        cleans = None
        if scene['grain_std'] > 0:
            cleans, _ = synthetic.make_frames(frames=frames, **dict(scene, grain_std=0.0))
            cleans = cleans[SKIP:]
        pan = scene.get('pan', 0)
        rows = []
        for c in CONFIGS:
            outputs, t = run(c, sources)
            row = {**c, **evaluate(outputs[SKIP:], sources[SKIP:], truths[SKIP:], scene['grain_std'] > 0,
                                   pan, SKIP, cleans)}
            row['warmup'] = [float(np.abs(metrics.box_mean(y, 9) - metrics.box_mean(tr, 9)).mean())
                             for y, tr in zip(outputs, truths)]
            if t is not None:
                row['reset_share'] = float(np.mean(t.reset_share[1:]))
                row['single_frame_share'] = t.single_frames / len(sources)
            rows.append(row)
        off = rows[0]
        for r in rows:
            r['temporal_change'] = r['temporal'] / off['temporal'] - 1
        results[name] = rows
        print(f'## {name} ({frames} frames, measured from frame {SKIP})')
        print(f"{'setting':<26}{'banding':>9}{'grid':>8}{'grain':>8}{'g-corr':>8}{'temporal':>10}{'step':>7}"
              f"{'>0.25':>8}{'detail':>8}{'error':>8}{'edge2':>7}{'reset':>7}")
        for r in rows:
            gc = r['grain_correlation']
            print(f"{r['label']:<26}{r['banding']:9.4f}{r['grid']:8.2%}{r['grain_kept']:8.3f}"
                  f"{(f'{gc:8.3f}' if gc is not None else '       -')}"
                  f"{r['temporal_change']:+10.2%}{r['max_added_step']:7.3f}{r['step_share']:8.3%}"
                  f"{r['detail_change']:8.3f}{r['error']:8.4f}{r['edge2_kept']:7.2f}{r.get('reset_share', 0):7.1%}")
    print(f'{time.time() - start:.1f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': frames, 'measured_from': SKIP, 'scenes': results}, f, indent=1)


if __name__ == '__main__':
    main()
