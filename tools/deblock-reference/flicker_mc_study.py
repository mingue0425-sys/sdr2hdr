"""How much the old flicker count inflates on moving scenes: off against deblock on, measured the old way and with
motion compensation (flicker_mc.py), on synthetic sequences.

Run: python3 -I tools/deblock-reference/flicker_mc_study.py [--quick] [--jobs 4] [--out flicker_mc_results.json]

Scenes come from synthetic.make_sequence (24 frames of 1280x720 sunset sky with texture and 2/3-code edges, a drift
of 0.03 code per frame): still, pans of 1.5, 3 and 16 px per frame (intra or inter coded), a 1%/frame zoom, and a
sky-to-sky cut at frame 12, with grain std 0.2 code or none. Settings:
- off: the decoded source;
- R2 V-64 gradient: the single-frame deblock the Mac's off | on clips used (`--on-deblock 64`, gradient gate);
- R4 motion V-128: the round 4 temporal deblock (motion.py).
Each output is turned into a 10-bit-like code by round(4 x stored code), so a smooth ramp sits between codes as it
does in the Mac's 10-bit PQ clip (the PQ curve itself is left out; it is monotonic and smooth over a sky).

Frames 8-23 are measured (R4's warm-up is over by then): 15 pairs, the pair across the cut included for the old
measure as the old script would, and left out of mc by the cut test. For every scene and setting the study reports
the old measures (changed share, mean |dY|), the motion-compensated ones (mc changed, mc mean, mc_lf), each as
setting/off, and the inflation: old ratio / mc ratio. mc is computed twice, with the estimated motion (what the Mac
run gets) and with the true motion of the synthetic picture ('oracle'), to show what the estimator costs.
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
import flicker_mc as fm  # noqa: E402
import motion  # noqa: E402
import synthetic  # noqa: E402

FRAMES = 24
SKIP = 8
CUT = 12
G = 0.2
SCALE = 4.0
SCENES = {
    'still, clean': dict(),
    'still, grain': dict(grain_std=G),
    'intra pan 3, grain': dict(pan=3, grain_std=G),
    'intra pan 1.5, grain': dict(pan=1.5, grain_std=G),
    'inter pan 3, grain': dict(pan=3, grain_std=G, codec='inter'),
    'inter pan 3, clean': dict(pan=3, codec='inter'),
    'inter pan 16, grain': dict(pan=16, grain_std=G, codec='inter'),
    'zoom 1% inter, grain': dict(zoom=1.01, grain_std=G, codec='inter'),
    'zoom 1% intra, grain': dict(zoom=1.01, grain_std=G),
    'cut, still, grain': dict(grain_std=G, cut_at=CUT),
    'cut, inter pan 3, grain': dict(pan=3, grain_std=G, codec='inter', cut_at=CUT),
}
SETTINGS = ['off', 'R2 V-64 gradient', 'R4 motion V-128']
KEYS = {'off': 'off', 'R2 V-64 gradient': 'r2', 'R4 motion V-128': 'r4'}


def outputs(setting, sources):
    if setting == 'off':
        return [s.astype(np.float64) for s in sources]
    if setting.startswith('R2'):
        return [ref.deblock(s, '64', 1.0, 1.0, 1.0, gate='gradient') for s in sources]
    t = motion.MotionDeblock(variant='128')
    return [t(s) for s in sources]


def to10(y):
    return np.clip(np.rint(SCALE * np.asarray(y, dtype=np.float64)), 0, 1023)


def true_motion(scene, shape):
    """Per-pixel displacement of the content since the previous frame (cur(p) = prev(p - v)), from
    synthetic._content: xc(f, x) = cx + (x - pan f - cx) / s**f."""
    h, w = shape
    pan, s = float(scene.get('pan', 0.0)), float(scene.get('zoom', 1.0))
    cy, cx = (h - 1) / 2.0, (w - 1) / 2.0
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)

    def field(t, _prev, _cur):
        # Position x' in frame t-1 of the content at x in frame t: x' = pan (t-1) + cx + (x - pan t - cx) / s.
        xp = pan * (t - 1) + cx + (xx - pan * t - cx) / s
        yp = cy + (yy - cy) / s
        return fm.TrueMotion(yy - yp, xx - xp, shape)
    return field


def scene_job(args):
    name, scene = args
    start = time.time()
    sources, _, _, _, _ = synthetic.make_sequence(frames=FRAMES, **scene)
    outs = {KEYS[s]: outputs(s, sources) for s in SETTINGS}
    names = list(outs)
    est = fm.FlickerMeter(names)
    oracle = fm.FlickerMeter(names, motion=true_motion(scene, sources[0].shape))
    # make the oracle's frame counter match the sequence: FlickerMeter counts from 0 at the first frame fed.
    oracle.t = SKIP
    est.t = SKIP
    for t in range(SKIP, FRAMES):
        frames = {k: to10(outs[k][t]) for k in names}
        est.add(sources[t], frames)
        oracle.add(sources[t], frames)
    res = {'estimated': est.summary(), 'oracle': oracle.summary(), 'seconds': time.time() - start}
    res['ratios'] = {}
    for which in ('estimated', 'oracle'):
        res['ratios'][which] = {k: fm.ratios(res[which], on=k, off='off') for k in names if k != 'off'}
    return name, res


def print_scene(name, res):
    e, o = res['estimated'], res['oracle']
    print(f"## {name}  (cuts found {e['cuts']}, median motion {e['median_motion_px']:.2f} px, "
          f"oracle {o['median_motion_px']:.2f} px, {res['seconds']:.0f} s)")
    print(f"{'':<5}{'old chg':>9}{'old mean':>10}{'mc chg':>9}{'mc mean':>9}{'mc_lf':>8}{'lf orc':>8}"
          f"   ratio to off: {'old chg':>8}{'old mean':>9}{'mc mean':>8}{'mc_lf':>7}{'lf orc':>7}{'infl':>6}")
    for k in ('off', 'r2', 'r4'):
        p, q = e['per_name'][k], o['per_name'][k]
        line = (f"{k:<5}{p['legacy_changed']:9.4f}{p['legacy_mean']:10.4f}{p['mc_changed']:9.4f}{p['mc_mean']:9.4f}"
                f"{p['mc_lf']:8.4f}{q['mc_lf']:8.4f}")
        if k != 'off':
            r, ro = res['ratios']['estimated'][k], res['ratios']['oracle'][k]
            line += (f"   {'':>14}{r['legacy_changed']:8.2f}{r['legacy_mean']:9.2f}{r['mc_mean']:8.2f}"
                     f"{r['mc_lf']:7.2f}{ro['mc_lf']:7.2f}{r['inflation_mean']:6.2f}")
        print(line)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                  'flicker_mc_results.json'))
    ap.add_argument('--jobs', type=int, default=4)
    ap.add_argument('--scene')
    ap.add_argument('--quick', action='store_true', help='still, inter pan 3 and the cut only')
    args = ap.parse_args()
    start = time.time()
    names = [n for n in SCENES if (not args.scene or n == args.scene)
             and (not args.quick or n in ('still, grain', 'inter pan 3, grain', 'cut, inter pan 3, grain'))]
    results = {}
    with ProcessPoolExecutor(args.jobs) as pool:
        for name, res in pool.map(scene_job, [(n, SCENES[n]) for n in names]):
            results[name] = res
            print_scene(name, res)
    print(f'{time.time() - start:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': FRAMES, 'measured_from': SKIP, 'cut_at': CUT, 'scale_to_10bit': SCALE,
                   'scenes': results}, f, indent=1)


if __name__ == '__main__':
    main()
