"""Scene-cut study (branch scene-cut-study): how round 4's cut test (motion.MotionDeblock) handles cuts, cross-fades,
fades through black, flashes, lightning, a subtitle and brightness changes, what its misses and false restarts cost
in banding and flicker, and alternatives: an affine (gain and offset) compensated cell test, a histogram distance,
and a confirmation that undoes a cut when one of the next frames matches the picture from before it.

Run: python3 -I tools/deblock-reference/scene_cut_study.py [--part detect|warmup|all] [--jobs 4]
     [--scene NAME] [--out scene_cut_results.json]

Scenes come from scene_events.make_event: 32 frames of the round 4 sky (1280x720, grain std 0.2 unless 'clean'),
the event from frame 12, coded intra (still) or inter (3 px/frame pan). An oracle is told where restarting is right
(the event's 'cuts': the cut frames, and for a fade through black onto another picture the first frame of the new
picture) and never tests anything.

Measured in the sky (outside detail, subtitle box and a 33-px margin), from frame 8:
- found / false / missed: the cut test's restarts against the event's cuts;
- flicker: mean |y(t) - y(t-1)| relative to the source's (motion_study's measure; the limit is +5%), over the run
  and over the event window (the event's frames and the 8 after it), without the pair across a true cut;
- residual flicker: the same for the error against the truth, mean |e(t) - e(t-1)| with e = y - truth, relative to
  the source's. A fade or a pan moves the picture itself; this counts only what moves in the error;
- banding: mean |9x9 box of output - 9x9 box of truth| over the event window, and its excess over the oracle;
- after-cut flicker: the 7 pairs after each true cut (where the correction fades in).
"""
import argparse
import json
import os
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics  # noqa: E402
import motion  # noqa: E402
import scene_events  # noqa: E402

SKIP = 8
G = 0.2

# name -> (event, make_event options)
SCENES = {name: (name, {}) for name in scene_events.events() if name != 'none'}
SCENES.update({
    'cut, clean': ('cut', {'grain_std': 0.0}),
    'flash, clean': ('camera flash (1 frame)', {'grain_std': 0.0}),
    'pan: cut': ('cut', {'pan': 3, 'codec': 'inter'}),
    'pan: camera flash': ('camera flash (1 frame)', {'pan': 3, 'codec': 'inter'}),
    'pan: fade to black and back': ('fade to black and back', {'pan': 3, 'codec': 'inter'}),
    'pan: exposure ramp': ('exposure ramp 3 codes/frame', {'pan': 3, 'codec': 'inter'}),
    'pan: subtitle': ('subtitle on and off', {'pan': 3, 'codec': 'inter'}),
})
DETECT_SCENES = list(SCENES)
SCENES.update({
    'none': ('none', {}),
    'pan: none': ('none', {'pan': 3, 'codec': 'inter'}),
})
WARM_SCENES = ['cut', 'pan: cut', 'cut, clean', 'fade to black, cut, fade in', 'camera flash (1 frame)',
               'lightning (3 frames)', 'fade to black and back', 'exposure ramp 3 codes/frame', 'none', 'pan: none']

WARM_CONFIGS = [
    {'label': 'off'},
    {'label': 'oracle', 'oracle': True},
    {'label': 'R4 fade 8 (current)', 'ramp_only': True},
    {'label': 'fade 4', 'kw': {'fade_frames': 4}},
    {'label': 'fade 16', 'kw': {'fade_frames': 16}},
    {'label': 'no fade', 'kw': {'fade_in': False}},
    {'label': 'base fade', 'kw': {'fade_in': 'base'}},
    {'label': 'average', 'kw': {'warm_correction': 'average'}},
    {'label': 'average 16', 'kw': {'warm_correction': 'average', 'fade_frames': 16}},
    {'label': 'spatial seed', 'kw': {'warm_correction': 'spatial'}},
    {'label': 'spatial seed, fade 16', 'kw': {'warm_correction': 'spatial', 'fade_frames': 16}},
    {'label': 'spatial + affine + confirm 3',
     'kw': {'warm_correction': 'spatial', 'cut_test': 'affine', 'cut_confirm': 3}},
]

DETECT_CONFIGS = [
    {'label': 'off'},
    {'label': 'oracle', 'oracle': True},
    {'label': 'R4 cells (current)'},
    {'label': 'cells + confirm 3', 'kw': {'cut_confirm': 3}},
    {'label': 'affine', 'kw': {'cut_test': 'affine'}},
    {'label': 'affine + confirm 3', 'kw': {'cut_test': 'affine', 'cut_confirm': 3}},
    {'label': 'hist 0.06', 'kw': {'cut_test': 'hist'}},
    {'label': 'cells + hist 0.06', 'kw': {'cut_test': 'cells+hist'}},
]


class OracleDeblock(motion.MotionDeblock):
    """Restarts (keeping the grain estimate, like the cut test) exactly on the given frames and nowhere else."""

    def __init__(self, cuts, **kw):
        super().__init__(cut_share=None, **kw)
        self.true_cuts = set(cuts)
        self.frame = -1

    def __call__(self, y, cut=False):
        self.frame += 1
        return super().__call__(y, cut)

    def _update(self, y):
        if self.frame in self.true_cuts:
            self.cuts.append(self.frame)
            self.reset_share.append(1.0)
            self.vectors.append((0, 0))
            self.moved_share.append(0.0)
            self._restart(y, keep_noise=True)
            return None
        return super()._update(y)


def make(c, cuts):
    kw = dict({'variant': '128'}, **c.get('kw', {}))
    if c.get('oracle'):
        return OracleDeblock(cuts, **kw)
    return motion.MotionDeblock(**kw)


def ratio(outputs, sources, skies, pairs, truths=None):
    """sum |change of output| / sum |change of source| - 1 in the sky over the pairs (t-1, t); with truths, the
    change of the error against the truth."""
    num = den = 0.0
    for t in pairs:
        m = skies[t] & skies[t - 1]
        if truths is None:
            num += np.abs(outputs[t] - outputs[t - 1])[m].sum()
            den += np.abs(sources[t] - sources[t - 1])[m].sum()
        else:
            num += np.abs((outputs[t] - truths[t]) - (outputs[t - 1] - truths[t - 1]))[m].sum()
            den += np.abs((sources[t] - truths[t]) - (sources[t - 1] - truths[t - 1]))[m].sum()
    return float(num / den - 1.0) if den > 0 else float('nan')


def banding(y, truth, sky):
    return float(np.abs(metrics.box_mean(y, 9) - metrics.box_mean(truth, 9))[sky].mean())


def evaluate(outputs, sources, truths, skies, cuts, span):
    n = len(sources)
    pairs = [t for t in range(SKIP + 1, n) if t not in cuts]
    window = range(span[0], min(span[1] + 9, n))
    wpairs = [t for t in window if t > SKIP and t not in cuts]
    after = [t for c in cuts for t in range(c + 1, min(c + 8, n))]
    row = {
        'flicker': ratio(outputs, sources, skies, pairs),
        'residual_flicker': ratio(outputs, sources, skies, pairs, truths),
        'window_flicker': ratio(outputs, sources, skies, wpairs),
        'window_residual_flicker': ratio(outputs, sources, skies, wpairs, truths),
        'banding_frames': [banding(outputs[t], truths[t], skies[t]) for t in range(n)],
        'peak_pair': float(max(ratio(outputs, sources, skies, [t], truths) for t in wpairs)),
    }
    row['banding'] = float(np.mean(row['banding_frames'][SKIP:]))
    row['window_banding'] = float(np.mean([row['banding_frames'][t] for t in window]))
    if after:
        row['after_cut_flicker'] = ratio(outputs, sources, skies, after)
        row['after_cut_residual_flicker'] = ratio(outputs, sources, skies, after, truths)
        settled = [t for t in pairs if t not in after]
        row['settled_flicker'] = ratio(outputs, sources, skies, settled)
    return row


def scene_job(args):
    name, configs = args
    event, opts = SCENES[name]
    opts = dict({'grain_std': G}, **opts)
    sources, truths, skies, cuts, span = scene_events.make_event(event, **opts)
    rows = []
    for c in configs:
        start = time.time()
        if c['label'] == 'off':
            outputs, t = [s.astype(np.float64) for s in sources], None
        else:
            t = make(c, cuts)
            outputs = [t(s) for s in sources]
        row = {'label': c['label'], **evaluate(outputs, sources, truths, skies, cuts, span)}
        if c.get('ramp_only') and cuts and cuts[0] + 10 < len(sources):
            # The fade alone: the settled correction (frame cut + 10) faded in linearly over 8 frames from the cut,
            # as if the averaged picture were exact from the first frame.
            k = cuts[0]
            settled = outputs[k + 10] - sources[k + 10]
            ramp = [s + min(max((t - k) / 8.0, 0.0), 1.0) * settled if t >= k else o
                    for t, (s, o) in enumerate(zip(sources, outputs))]
            r = evaluate(ramp, sources, truths, skies, cuts, span)
            row['ramp_only_after_cut_flicker'] = r.get('after_cut_flicker')
            row['ramp_only_after_cut_residual_flicker'] = r.get('after_cut_residual_flicker')
            row['correction_size_settled'] = float(np.abs(settled)[skies[k + 10]].mean())
        row['seconds'] = time.time() - start
        if t is not None:
            row['cuts_found'] = list(t.cuts)
            row['cancelled'] = list(t.cancelled)
            row['false'] = sorted(set(t.cuts) - set(cuts))
            row['missed'] = sorted(set(cuts) - set(t.cuts))
            row['cut_stats'] = [[None if v is None else round(float(v), 4) for v in s] for s in t.cut_stats]
            if hasattr(t, '_gain'):
                row['last_gain'] = [round(v, 4) for v in t._gain]
        rows.append(row)
    oracle = next((r for r in rows if r['label'] == 'oracle'), None)
    for r in rows:
        if oracle is not None:
            r['window_banding_excess'] = r['window_banding'] - oracle['window_banding']
    return name, cuts, span, rows


def print_scene(name, cuts, span, rows):
    print(f'## {name}   (true cuts {cuts}, event frames {span[0]}-{span[1]})')
    print(f"{'setting':<26}{'cuts':>14}{'flicker':>9}{'resid':>8}{'win fl':>8}{'win res':>8}{'win band':>9}"
          f"{'excess':>8}{'peak':>7}{'after-cut':>10}")
    for r in rows:
        found = ','.join(map(str, r.get('cuts_found', []))) or '-'
        if r.get('cancelled'):
            found += ' x' + ','.join(map(str, r['cancelled']))
        ac = r.get('after_cut_flicker')
        print(f"{r['label']:<26}{found:>14}{r['flicker']:+9.2%}{r['residual_flicker']:+8.1%}{r['window_flicker']:+8.1%}"
              f"{r['window_residual_flicker']:+8.1%}{r['window_banding']:9.4f}{r.get('window_banding_excess', 0):+8.4f}"
              f"{r['peak_pair']:+7.0%}{(f'{ac:+10.1%}' if ac is not None else '         -')}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                      'scene_cut_results.json'))
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--scene', action='append', help='run these scenes only')
    parser.add_argument('--part', choices=('detect', 'warmup', 'all'), default='all')
    args = parser.parse_args()
    start = time.time()
    jobs = []
    if args.part in ('detect', 'all'):
        jobs += [('detect', n, DETECT_CONFIGS) for n in DETECT_SCENES if not args.scene or n in args.scene]
    if args.part in ('warmup', 'all'):
        jobs += [('warmup', n, WARM_CONFIGS) for n in WARM_SCENES if not args.scene or n in args.scene]
    results = {'detect': {}, 'warmup': {}}
    with ProcessPoolExecutor(args.jobs) as pool:
        futures = [(part, pool.submit(scene_job, (n, configs))) for part, n, configs in jobs]
        for part, f in futures:
            name, cuts, span, rows = f.result()
            results[part][name] = {'cuts': cuts, 'span': span, 'rows': rows}
            print(f'[{part}]', end=' ')
            print_scene(name, cuts, span, rows)
            sys.stdout.flush()
    print(f'{time.time() - start:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': scene_events.FRAMES, 'event_at': scene_events.AT, 'measured_from': SKIP,
                   **results}, f, indent=1)


if __name__ == '__main__':
    main()
