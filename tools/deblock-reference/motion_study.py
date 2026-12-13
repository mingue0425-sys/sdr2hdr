"""Round 4: the motion-aware temporal deblock (motion.py) against round 3 (temporal.py, 96c83e4) and the round 2
single-frame filter, on moving sequences.

Run: python3 -I tools/deblock-reference/motion_study.py [--quick] [--jobs 4] [--out motion_results.json]

Scenes come from synthetic.make_sequence: the sunset sky (one code per 75 px) with texture and 2/3-code edges,
24 frames of 1280x720. 'intra' codes every frame afresh (the staircase stays on the block grid); 'inter' keeps
blocks predicted from the previous picture where they are close enough (the staircase moves with the picture
and is refreshed block by block). Pans move the picture px per frame to the right, the zoom scales it 1% per frame
about the centre, the cut switches to another sky at frame 12. Grain std 0.2 code (faint, the case round 3 was
built for) or none.

Measured on frames 8-23 (the cut scenes: frames 8-23 without the pair across the cut), in the sky (outside the
detail regions, 33-px margin):
- flicker: mean |y(t) - y(t-1)| relative to the source's (metrics.temporal); the limit is +5%. On the cut scenes
  'settled' leaves out the 7 pairs after the cut, where the correction is fading in;
- banding: mean |9x9 box of output - 9x9 box of truth|;
- grain corr.: share of the decoded grain pattern still in the output (temporal_study.grain_correlation);
- >0.25: share of sky pairs with equal source codes that differ by more than 0.25 code in the output, and the
  largest such difference (max step);
- detail: mean |output - source| over texture and edges.
Cut scenes also give the banding of each of the 8 frames from the cut and the largest single-pair flicker in them
(a switch from one path to the other shows here), and the same for the first 8 frames of every scene.
The old protocol (temporal_study's 'sunset+faint grain, pan 3 px': 12 frames, wrapping pan, frames 4-11) is run for
round 3 and round 4 as a 'legacy' entry, and the same scene again with 24 frames measured from frame 8 (round 4
fades in over 8 frames, so frames 4-8 of the old protocol are its warm-up).
"""
import argparse
import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import deblock_reference as ref  # noqa: E402
import metrics  # noqa: E402
import motion  # noqa: E402
import synthetic  # noqa: E402
import temporal  # noqa: E402
from grain_study import grid_share  # noqa: E402
from temporal_study import grain_correlation, step_share  # noqa: E402

FRAMES = 24
SKIP = 8
CUT = 12
G = 0.2
SCENES = {
    'still, clean': dict(),
    'still, grain': dict(grain_std=G),
    'still, grain 0.35': dict(grain_std=0.35),
    'intra pan 1, grain': dict(pan=1, grain_std=G),
    'intra pan 3, grain': dict(pan=3, grain_std=G),
    'intra pan 8, grain': dict(pan=8, grain_std=G),
    'intra pan 16, grain': dict(pan=16, grain_std=G),
    'intra pan 3, clean': dict(pan=3),
    'inter pan 1, grain': dict(pan=1, grain_std=G, codec='inter'),
    'inter pan 3, grain': dict(pan=3, grain_std=G, codec='inter'),
    'inter pan 8, grain': dict(pan=8, grain_std=G, codec='inter'),
    'inter pan 16, grain': dict(pan=16, grain_std=G, codec='inter'),
    'inter pan 3, clean': dict(pan=3, codec='inter'),
    'zoom 1%, grain': dict(zoom=1.01, grain_std=G, codec='inter'),
    'zoom 1%, clean': dict(zoom=1.01, codec='inter'),
    'zoom 1% intra, grain': dict(zoom=1.01, grain_std=G),
    'cut, still, grain': dict(grain_std=G, cut_at=CUT),
    'cut, inter pan 3, grain': dict(pan=3, grain_std=G, codec='inter', cut_at=CUT),
    'cut, inter pan 3, clean': dict(pan=3, codec='inter', cut_at=CUT),
}
CONFIGS = [
    {'label': 'off'},
    {'label': 'R2 V-128 gradient'},
    {'label': 'R3 temporal V-128'},
    {'label': 'R4 motion V-128'},
    {'label': 'R4 without motion search', 'kw': {'motion': False}},
]


def make(c):
    label = c['label']
    if label.startswith('R3'):
        return temporal.TemporalDeblock(variant='128')
    if label.startswith('R4'):
        kw = dict({'variant': '128'}, **c.get('kw', {}))
        return motion.MotionDeblock(**kw)
    return None


def run(c, sources):
    if c['label'] == 'off':
        return [s.astype(np.float64) for s in sources], None
    if c['label'].startswith('R2'):
        return [ref.deblock(s, '128', 1.0, 1.0, 1.0, gate='gradient') for s in sources], None
    t = make(c)
    return [t(s) for s in sources], t


def flicker_pairs(outputs, sources, skies, pairs):
    num = den = 0.0
    for t in pairs:
        m = skies[t] & skies[t - 1]
        num += np.abs(np.asarray(outputs[t], dtype=np.float64) - outputs[t - 1])[m].sum()
        den += np.abs(np.asarray(sources[t], dtype=np.float64) - sources[t - 1])[m].sum()
    return num / den - 1.0


def banding(y, t, sky):
    return float(np.abs(metrics.box_mean(y, 9) - metrics.box_mean(t, 9))[sky].mean())


def evaluate(outputs, sources, truths, skies, details, cleans, cut):
    frames = range(SKIP, len(sources))
    pairs = [t for t in range(SKIP + 1, len(sources)) if t != cut]
    settled = [t for t in pairs if cut is None or not cut < t < cut + 8]
    row = {
        'flicker': float(flicker_pairs(outputs, sources, skies, pairs)),
        'flicker_settled': float(flicker_pairs(outputs, sources, skies, settled)),
        'banding': float(np.mean([banding(outputs[t], truths[t], skies[t]) for t in frames])),
        'grid': float(np.mean([grid_share(outputs[t], skies[t]) for t in frames])),
        'max_added_step': float(max(metrics.max_added_step(outputs[t], sources[t], skies[t]) for t in frames)),
        'step_share': float(np.mean([step_share(outputs[t], sources[t], skies[t]) for t in frames])),
        'detail_change': float(np.mean([np.abs(outputs[t] - sources[t])[details[t]].mean() for t in frames])),
        'grain_correlation': (float(np.mean([grain_correlation(outputs[t], sources[t], cleans[t], skies[t])
                                             for t in frames])) if cleans is not None else None),
    }
    starts = [0] + ([cut] if cut is not None else [])
    for name, s in zip(('start', 'after_cut'), starts):
        row[name + '_banding'] = [banding(outputs[t], truths[t], skies[t]) for t in range(s, s + 8)]
        row[name + '_peak_pair'] = float(max(flicker_pairs(outputs, sources, skies, [t])
                                             for t in range(s + 1, s + 8)))
    return row


def scene_job(args):
    name, scene = args
    sources, truths, skies, cuts, details = synthetic.make_sequence(frames=FRAMES, **scene)
    cleans = None
    if scene.get('grain_std', 0) > 0:
        cleans = synthetic.make_sequence(frames=FRAMES, **dict(scene, grain_std=0.0))[0]
    cut = cuts[0] if cuts else None
    rows = []
    for c in CONFIGS:
        start = time.time()
        outputs, t = run(c, sources)
        row = {'label': c['label'], **evaluate(outputs, sources, truths, skies, details, cleans, cut)}
        row['seconds'] = time.time() - start
        if t is not None:
            row['reset_share'] = float(np.mean(t.reset_share[1:]))
            row['single_frame_share'] = t.single_frames / len(sources)
        if isinstance(t, motion.MotionDeblock):
            row['cuts_found'] = t.cuts
            row['moved_share'] = float(np.mean(t.moved_share[1:]))
            row['vectors'] = [list(map(int, v)) for v in t.vectors[1:4]]
        rows.append(row)
    return name, rows


def legacy_job(spec):
    """temporal_study's panning scene, round 3 against round 4, with that study's measures: its own 12 frames
    measured from frame 4 (spec (12, 4), the protocol behind round 3's +5.9 %), and 24 frames from frame 8."""
    import temporal_study as ts
    frames, skip = spec
    scene = ts.SCENES['sunset+faint grain, pan 3 px']
    sources, truths = synthetic.make_frames(frames=frames, **scene)
    cleans, _ = synthetic.make_frames(frames=frames, **dict(scene, grain_std=0.0))
    rows = []
    for label, t in (('off', None), ('R3 temporal V-128', temporal.TemporalDeblock(variant='128')),
                     ('R4 motion V-128', motion.MotionDeblock(variant='128'))):
        outputs = [s.astype(np.float64) for s in sources] if t is None else [t(s) for s in sources]
        r = ts.evaluate(outputs[skip:], sources[skip:], truths[skip:], True, scene['pan'], skip, cleans[skip:])
        rows.append({'label': label, **r})
    for r in rows:
        r['temporal_change'] = r['temporal'] / rows[0]['temporal'] - 1
    return f'legacy: sunset+faint grain, pan 3 px ({frames} frames, wrap, from frame {skip})', rows


def print_scene(name, rows):
    print(f'## {name}')
    print(f"{'setting':<27}{'flicker':>9}{'settled':>9}{'banding':>9}{'grid':>8}{'g-corr':>8}{'>0.25':>8}{'step':>7}"
          f"{'detail':>8}{'peak@start':>11}{'peak@cut':>9}{'reset':>7}")
    for r in rows:
        gc = r.get('grain_correlation')
        pc = r.get('after_cut_peak_pair')
        print(f"{r['label']:<27}{r['flicker']:+9.2%}{r['flicker_settled']:+9.2%}{r['banding']:9.4f}{r['grid']:8.2%}"
              f"{(f'{gc:8.3f}' if gc is not None else '       -')}{r['step_share']:8.3%}{r['max_added_step']:7.3f}"
              f"{r['detail_change']:8.3f}{r['start_peak_pair']:+11.1%}"
              f"{(f'{pc:+9.1%}' if pc is not None else '        -')}{r.get('reset_share', 0):7.1%}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                      'motion_results.json'))
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--scene', help='run one scene only')
    parser.add_argument('--quick', action='store_true', help='still, pan 3 and the cut only')
    args = parser.parse_args()
    start = time.time()
    names = [n for n in SCENES if (not args.scene or n == args.scene)
             and (not args.quick or n in ('still, grain', 'inter pan 3, grain', 'cut, inter pan 3, grain'))]
    results = {}
    with ProcessPoolExecutor(args.jobs) as pool:
        futures = [pool.submit(scene_job, (n, SCENES[n])) for n in names]
        legacy = ([pool.submit(legacy_job, spec) for spec in ((12, 4), (24, 8))]
                  if not args.scene and not args.quick else [])
        for f in futures:
            name, rows = f.result()
            results[name] = rows
            print_scene(name, rows)
        for f in legacy:
            name, rows = f.result()
            results[name] = rows
            print(f'## {name}')
            for r in rows:
                print(f"{r['label']:<27}flicker {r['temporal_change']:+.2%}  banding {r['banding']:.4f}  "
                      f"g-corr {r['grain_correlation']:.3f}  >0.25 {r['step_share']:.3%}  edge2 {r['edge2_kept']:.2f}")
    print(f'{time.time() - start:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': FRAMES, 'measured_from': SKIP, 'cut_at': CUT, 'scenes': results}, f, indent=1)


if __name__ == '__main__':
    main()
