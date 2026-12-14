"""O2 study: the round 4 temporal deblock with future frames (bidir.py) against past only, and bit-depth expansion,
on round 4's synthetic scenes (motion_study.SCENES: sunset sky, faint grain, pans, zoom, cuts; 24 frames 1280x720)
with the same measures (motion_study.evaluate), so the numbers line up with motion_results.json.

Run: python3 -I tools/deblock-reference/bidir_study.py [--jobs 4] [--quick] [--out bidir_results.json]

Extra columns: 'start' and 'cut' are the mean banding of the 8 frames from the start and from the cut, where past
only has its shortest history; 'trend' rows read the same as motion_study's.
"""
import argparse
import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bidir  # noqa: E402
import deblock_reference as ref  # noqa: E402
import motion_study as ms  # noqa: E402
import synthetic  # noqa: E402

CONFIGS = [
    'off',
    'R2 V-128 (one frame)',
    'R4 past only',
    'R4 past only, alpha 1/16',
    'O2 past + future',
    'BD spatial (patch 05)',
    'BD temporal, past only',
    'BD temporal, past + future',
    'BD temporal + spatial, past + future',
    'O2 past + future, then BD spatial',
]


def run(label, sources, cuts):
    s64 = [np.asarray(s, dtype=np.float64) for s in sources]
    if label == 'off':
        return s64
    if label.startswith('R2'):
        return [ref.deblock(s, '128', 1.0, 1.0, 1.0, gate='gradient') for s in s64]
    if label == 'R4 past only':
        return bidir.BidirectionalDeblock('past').run(s64)
    if label == 'R4 past only, alpha 1/16':
        return bidir.BidirectionalDeblock('past', alpha=1 / 16).run(s64)
    if label == 'O2 past + future':
        return bidir.BidirectionalDeblock('both').run(s64)
    if label == 'O2 past + future, then BD spatial':
        out = bidir.BidirectionalDeblock('both').run(s64)
        return [np.clip(bidir.dequantize_spatial(o), s - 0.5, s + 0.5) for o, s in zip(out, s64)]
    if label == 'BD spatial (patch 05)':
        return [bidir.dequantize_spatial(s) for s in s64]
    mode = 'past' if 'past only' in label else 'both'
    b = bidir.BidirectionalDeblock(mode)
    states = b.states_for(s64)
    if 'spatial' in label:
        return [bidir.dequantize_combined(s, st) for s, st in zip(s64, states)]
    return [bidir.dequantize_temporal(s, st) for s, st in zip(s64, states)]


def scene_job(args):
    name, scene, labels = args
    sources, truths, skies, cuts, details = synthetic.make_sequence(frames=ms.FRAMES, **scene)
    cleans = None
    if scene.get('grain_std', 0) > 0:
        cleans = synthetic.make_sequence(frames=ms.FRAMES, **dict(scene, grain_std=0.0))[0]
    cut = cuts[0] if cuts else None
    rows = []
    for label in labels:
        start = time.time()
        outputs = run(label, sources, cuts)
        row = {'label': label, **ms.evaluate(outputs, sources, truths, skies, details, cleans, cut)}
        row['start_mean_banding'] = float(np.mean(row['start_banding']))
        if cut is not None:
            row['cut_mean_banding'] = float(np.mean(row['after_cut_banding']))
        row['seconds'] = time.time() - start
        rows.append(row)
    return name, rows


def print_scene(name, rows):
    print(f'## {name}')
    print(f"{'setting':<38}{'flicker':>9}{'banding':>9}{'start':>8}{'cut':>8}{'grid':>8}{'g-corr':>8}{'>0.25':>8}"
          f"{'step':>7}{'detail':>8}{'peak@cut':>9}{'s':>6}")
    for r in rows:
        gc = r.get('grain_correlation')
        pc = r.get('after_cut_peak_pair')
        cb = r.get('cut_mean_banding')
        print(f"{r['label']:<38}{r['flicker']:+9.2%}{r['banding']:9.4f}{r['start_mean_banding']:8.4f}"
              f"{(f'{cb:8.4f}' if cb is not None else '       -')}{r['grid']:8.2%}"
              f"{(f'{gc:8.3f}' if gc is not None else '       -')}{r['step_share']:8.3%}{r['max_added_step']:7.3f}"
              f"{r['detail_change']:8.3f}{(f'{pc:+9.1%}' if pc is not None else '        -')}{r['seconds']:6.0f}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                      'bidir_results.json'))
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--quick', action='store_true')
    parser.add_argument('--scene')
    args = parser.parse_args()
    start = time.time()
    names = [n for n in ms.SCENES if (not args.scene or n == args.scene)
             and (not args.quick or n in ('still, grain', 'inter pan 3, grain', 'cut, inter pan 3, grain'))]
    results = {}
    with ProcessPoolExecutor(args.jobs) as pool:
        futures = {n: pool.submit(scene_job, (n, ms.SCENES[n], CONFIGS)) for n in names}
        for n in names:
            name, rows = futures[n].result()
            results[name] = rows
            print_scene(name, rows)
            sys.stdout.flush()
    print(f'{time.time() - start:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': ms.FRAMES, 'measured_from': ms.SKIP, 'cut_at': ms.CUT, 'configs': CONFIGS,
                   'scenes': results}, f, indent=1)


if __name__ == '__main__':
    main()
