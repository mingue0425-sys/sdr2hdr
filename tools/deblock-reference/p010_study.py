"""Round 5 (branch deblock-p010), part 2: the 10-bit deblock (p010.py) on real 10-bit decodes.

Inputs are the decodes p010_encoder_study.py saved (--work): the round 4 sky (sunset 'sky75' and shallow 'sky220'),
1 px/frame pan, 24 frames of 1280x720, from an 8-bit master ('m8') or a 10-bit master ('m10') through libvpx-vp9
profile 2, libsvtav1 and libx265 at 10 bits ('stream' and 'high' quality), and the Main10 re-encodes of 8-bit
streams ('re'). Three of them also run with faint grain added after decoding (std 0.8 code, a 10-bit 0.2 code of
8 bits, new every frame, rounded to whole codes), as synthetic.make_sequence does.

Settings: off; R2 (single-frame filter, p010.deblock_frame) at STEP 2 and 4; R4 (p010.MotionDeblockP010) at STEP 2,
4 and 6, and at STEP 4 with round 4's base (rounded average over cell planes). Measured on frames 8-23 in the sky (as in the encoder study), in 10-bit codes:
- banding: mean |9x9 box of output - 9x9 box of truth| (motion_study.banding);
- mc flicker: mean |y(t) - y(t-1) moved by the pan| relative to the source's; limit +5% (main flicker measure);
- flicker: the same without the move (motion_study.flicker_pairs), as earlier rounds report it;
- detail: mean |output - source| over the texture and edge regions;
- seam (step>1): share of adjacent sky pairs with equal codes whose output differs by more than 1 code (a quarter
  of an 8-bit code, the design's seam rule) and the largest such difference; on grain scenes measured on the
  decode without grain plus the frame's correction;
- grain corr. (grain scenes): share of the added grain still in the output (temporal_study.grain_correlation).

A separate texture test runs the settings on the 10-bit master (no codec) with faint static detail patches
(uniform +-A codes, A = 1, 2, 3, 4, 6) on the sky: 'kept' is the regression of the output's 9x9 high-pass on the
detail's, inside each patch (1: untouched, 0: wiped). Real 10-bit masters can hold detail finer than one 8-bit
code; this is what STEP costs there.

Run: python3 -I tools/deblock-reference/p010_study.py [--work DIR] [--jobs 4] [--quick] [--out p010_results.json]
"""
import argparse
import json
import os
import sys
import tempfile
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics  # noqa: E402
import p010  # noqa: E402
import p010_encoder_study as enc  # noqa: E402
from motion_study import banding, flicker_pairs  # noqa: E402
from temporal_study import grain_correlation  # noqa: E402

SKIP = enc.SKIP
GRAIN = 0.8
GRAIN_CASES = ('m8>hevc10 stream', 'm10>av110 stream', 're vp98>hevc10')
CONFIGS = [('off', None), ('R2 step 2', 2.0), ('R2 step 4', 4.0), ('R4 step 2', 2.0), ('R4 step 4', 4.0),
           ('R4 step 6', 6.0), ('R4 step 4, round-4 base', 4.0)]
PATCHES = {1: (60, 180, 100, 260), 2: (60, 180, 420, 580), 3: (300, 420, 100, 260), 4: (300, 420, 420, 580),
           6: (540, 660, 100, 260)}


def run(label, step, sources):
    if step is None:
        return [s.copy() for s in sources], None
    if label.startswith('R2'):
        return [p010.deblock_frame(s, step) for s in sources], None
    f = (p010.MotionDeblockP010(step=step, plane='cell', base='round') if 'round-4' in label
         else p010.MotionDeblockP010(step=step))
    return [f(s) for s in sources], f


def step_over(y, src, mask, limit=1.0):
    over = total = 0
    big = 0.0
    for axis in (0, 1):
        d = np.abs(np.diff(y, axis=axis))
        s = np.diff(src, axis=axis) == 0
        m = (mask[1:, :] & mask[:-1, :]) if axis == 0 else (mask[:, 1:] & mask[:, :-1])
        sel = m & s
        over += int((d[sel] > limit).sum())
        total += int(sel.sum())
        if sel.any():
            big = max(big, float(d[sel].max()))
    return (over / total if total else 0.0), big


def mc_flicker(outputs, sources, skies, pairs, pan=1):
    """flicker_pairs after moving the previous frame by the scene's pan (1 px right per frame): what changes beyond
    the motion. The codec keeps the staircase of skipped blocks moving with the picture, so the source changes
    little in place, while a deblocked gradient follows the pan and changes every pixel a little; the plain measure
    counts that as flicker (the truth itself measures +180...+230% on the sunset decodes)."""
    num = den = 0.0
    for t in pairs:
        m = (skies[t] & skies[t - 1])[:, pan:]
        num += np.abs(outputs[t][:, pan:] - outputs[t - 1][:, :-pan])[m].sum()
        den += np.abs(sources[t][:, pan:] - sources[t - 1][:, :-pan])[m].sum()
    return num / den - 1.0


def evaluate(outputs, sources, truths, skies, details, cleans):
    frames = range(SKIP, len(sources))
    pairs = list(range(SKIP + 1, len(sources)))
    # Seams: on the picture without grain plus this frame's correction, so pairs with equal codes are real plateau
    # neighbours (with grain, equal codes are a coincidence and the correction rightly differs across them).
    base = cleans if cleans is not None else sources
    over = [step_over(base[t] + outputs[t] - sources[t], base[t], skies[t]) for t in frames]
    return {
        'banding': float(np.mean([banding(outputs[t], truths[t], skies[t]) for t in frames])),
        'mc_flicker': float(mc_flicker(outputs, sources, skies, pairs)),
        'flicker': float(flicker_pairs(outputs, sources, skies, pairs)),
        'detail': float(np.mean([np.abs(outputs[t] - sources[t])[details[t]].mean() for t in frames])),
        'step_over_1': float(np.mean([o[0] for o in over])),
        'max_step': float(max(o[1] for o in over)),
        'grain_corr': (float(np.mean([grain_correlation(outputs[t], sources[t], cleans[t], skies[t])
                                      for t in frames])) if cleans is not None else None),
    }


def case_job(spec):
    work, scene, case, grain = spec
    truth10 = [t.astype(np.float64) for t in np.load(os.path.join(work, f'{scene}-truth10.npy'))]
    skies = list(np.load(os.path.join(work, f'{scene}-sky.npy')))
    details = list(np.load(os.path.join(work, f'{scene}-detail.npy')))
    name = case.replace('>', '-').replace(' ', '_')
    sources = [d.astype(np.float64) for d in np.load(os.path.join(work, f'{scene}-{name}.npy'))]
    cleans = None
    if grain:
        rng = np.random.default_rng(2026)
        cleans = sources
        sources = [np.clip(np.rint(s + rng.normal(0.0, GRAIN, s.shape)), 0, 1023) for s in sources]
    rows = []
    for label, step in CONFIGS:
        t0 = time.time()
        outputs, f = run(label, step, sources)
        row = {'label': label, **evaluate(outputs, sources, truth10, skies, details, cleans)}
        row['seconds'] = round(time.time() - t0, 1)
        if f is not None:
            row['single_frame_share'] = f.single_frames / len(sources)
            row['lattice_4_share'] = float(np.mean([q == 4.0 for q in f.lattices]))
        rows.append(row)
    off = rows[0]
    for r in rows:
        r['banding_change'] = r['banding'] / off['banding'] - 1.0
    return f"{scene} | {case}{' + grain 0.8' if grain else ''}", rows


def texture_job(_):
    """Faint static detail on the 10-bit master (no codec), 1 px/frame pan."""
    truths, skies, _ = enc.truth_frames(75.0)
    rng = np.random.default_rng(5)
    detail = np.zeros((enc.H, enc.W))
    masks = {}
    for a, (y0, y1, x0, x1) in PATCHES.items():
        detail[y0:y1, x0:x1] = rng.uniform(-a, a, size=(y1 - y0, x1 - x0))
        m = np.zeros((enc.H, enc.W), dtype=bool)
        m[y0 + 8:y1 - 8, x0 + 8:x1 - 8] = True
        masks[a] = m
    # The detail is static on screen (a texture moving with the pan would need its own warp; static keeps the
    # regression exact), on the moving sky.
    sources = [np.rint(4.0 * t + detail) for t in truths]
    smooth = [np.rint(4.0 * t) for t in truths]
    rows = []
    for label, step in CONFIGS:
        outputs, _ = run(label, step, sources)
        kept = {}
        for a, m in masks.items():
            vals = []
            for t in range(SKIP, len(sources)):
                hd = (sources[t] - smooth[t]) - metrics.box_mean(sources[t] - smooth[t], 9)
                ho = (outputs[t] - smooth[t]) - metrics.box_mean(outputs[t] - smooth[t], 9)
                vals.append(float(np.dot(ho[m], hd[m]) / np.dot(hd[m], hd[m])))
            kept[str(a)] = round(float(np.mean(vals)), 3)
        rows.append({'label': label, 'kept': kept})
    return 'texture: faint static detail on the 10-bit master', rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--work', default=os.path.join(tempfile.gettempdir(), 'p010-study'))
    ap.add_argument('--jobs', type=int, default=4)
    ap.add_argument('--quick', action='store_true', help='sky75 stream cases only')
    ap.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'p010_results.json'))
    args = ap.parse_args()
    t0 = time.time()
    specs = []
    for scene in enc.SCENES:
        for q in (('stream',) if args.quick else ('stream', 'high')):
            for m in ('m8', 'm10'):
                for codec in enc.CODECS:
                    specs.append((args.work, scene, f'{m}>{codec}10 {q}', False))
        for codec in ('vp9', 'av1'):
            specs.append((args.work, scene, f're {codec}8>hevc10', False))
        specs.append((args.work, scene, 'c8 hevc8 stream', False))
        if args.quick:
            break
    for case in GRAIN_CASES:
        specs.append((args.work, 'sky75', case, True))
    results = {}
    with ProcessPoolExecutor(args.jobs) as pool:
        futures = [pool.submit(case_job, s) for s in specs] + [pool.submit(texture_job, None)]
        for fut in futures:
            name, rows = fut.result()
            results[name] = rows
            print(f'## {name}', flush=True)
            for r in rows:
                if 'kept' in r:
                    print(f"{r['label']:<12} kept {r['kept']}")
                    continue
                gc = r['grain_corr']
                print(f"{r['label']:<12}band {r['banding']:6.3f} ({r['banding_change']:+6.1%})  mc "
                      f"{r['mc_flicker']:+7.2%}  raw {r['flicker']:+7.2%}  detail {r['detail']:.3f}  step>1 {r['step_over_1']:.4%} max "
                      f"{r['max_step']:.2f}" + (f"  g-corr {gc:.3f}" if gc is not None else '')
                      + (f"  single {r['single_frame_share']:.2f} lat4 {r['lattice_4_share']:.2f}"
                         if 'single_frame_share' in r else ''), flush=True)
    print(f'{time.time() - t0:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': enc.FRAMES, 'measured_from': SKIP, 'grain_std': GRAIN, 'configs': [c[0] for c in CONFIGS],
                   'results': results}, f, indent=1)


if __name__ == '__main__':
    main()
