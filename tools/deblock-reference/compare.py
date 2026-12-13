"""Synthetic comparison of the three deblock variants with the design doc's metrics.

Run: python3 -I tools/deblock-reference/compare.py [--out results.json] [--quick]
Prints a table and writes results.json beside this file (or --out).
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

TEXTURE_LIMIT = 0.01   # metric 3: within 1% of off
TEMPORAL_LIMIT = 0.05  # metric 4: at most 5% above off
STEP_LIMIT = 0.25      # the design's seam requirement, in codes


def region_mask(shape, names):
    m = np.zeros(shape, dtype=bool)
    for name in names:
        m[synthetic.REGIONS[name]] = True
    return m


def edge_kept(outputs, sources, name):
    """Step height across the region's left edge in the output, over the same in the source (1 = kept)."""
    rows, cols = synthetic.REGIONS[name]
    x = cols.start
    ratios = []
    for y, s in zip(outputs, sources):
        a = np.asarray(y)[rows.start + 8:rows.stop - 8]
        b = np.asarray(s)[rows.start + 8:rows.stop - 8]
        ratios.append((a[:, x + 2] - a[:, x - 3]).mean() / (b[:, x + 2] - b[:, x - 3]).mean())
    return float(np.mean(ratios))


def evaluate(outputs, sources, truths):
    shape = sources[0].shape
    grain = synthetic.REGIONS['grain']
    grain_mask = region_mask(shape, ['grain'])
    detail = region_mask(shape, ['texture', 'edge3', 'edge2'])
    # Sky metrics use the design's flat mask without the grain patch, which is reported on its own.
    masks = [metrics.flat_mask(s) & ~grain_mask for s in sources]
    rows = {
        'flat_residual': [], 'grid_step_ratio': [], 'grid_steps': [], 'on_grid_share': [], 'off_grid_share': [],
        'texture_residual': [], 'max_added_step': [], 'truth_error': [], 'grain_residual': [],
    }
    for y, src, t, mask in zip(outputs, sources, truths, masks):
        ratio, count, on_share, off_share = metrics.grid_step_ratio(y, mask)
        rows['flat_residual'].append(metrics.flat_residual(y, mask))
        rows['grid_step_ratio'].append(ratio)
        rows['grid_steps'].append(count)
        rows['on_grid_share'].append(on_share)
        rows['off_grid_share'].append(off_share)
        rows['texture_residual'].append(metrics.flat_residual(y, detail & ~metrics.flat_mask(src)))
        rows['max_added_step'].append(metrics.max_added_step(y, src, mask))
        clean = mask.copy()
        clean[grain] = False
        rows['truth_error'].append(float(np.abs(y - t)[clean].mean()))
        g = np.asarray(y)[grain]
        rows['grain_residual'].append(float(np.std(g - metrics.box_mean(g, 9))))
    out = {k: float(np.mean(v)) for k, v in rows.items()}
    out['max_added_step'] = float(np.max(rows['max_added_step']))
    out['grid_steps'] = int(np.sum(rows['grid_steps']))
    # Clean synthetic sky has no off-grid steps, so the ratio is 0/0 or x/0; the on-grid share carries the result.
    out['temporal'] = float(metrics.temporal(outputs, masks))
    out['edge3_kept'] = edge_kept(outputs, sources, 'edge3')
    out['edge2_kept'] = edge_kept(outputs, sources, 'edge2')
    return out


SCENES = {'sunset': 75.0, 'shallow': 220.0}
KEYS = ('flat_residual', 'on_grid_share', 'texture_change', 'temporal_change', 'max_added_step', 'truth_error',
        'edge2_kept', 'grain_residual')


def configurations():
    configs = [{'variant': 'off', 'strength': 0.0, 'range': 1.0, 'clamp': 1.0}]
    for variant in ref.VARIANTS:
        for range_codes in (1.0, 2.0):
            for strength in (0.5, 1.0):
                for clamp in (0.5, 1.0):
                    configs.append({'variant': variant, 'strength': strength, 'range': range_codes, 'clamp': clamp})
    return configs


def run_scene(sources, truths):
    results = []
    for c in configurations():
        if c['variant'] == 'off':
            outputs = [s.astype(np.float64) for s in sources]
        else:
            outputs = [ref.deblock(s, c['variant'], c['strength'], c['range'], c['clamp']) for s in sources]
        results.append({**c, **evaluate(outputs, sources, truths)})
    off = results[0]
    for r in results:
        r['texture_change'] = r['texture_residual'] / off['texture_residual'] - 1
        r['temporal_change'] = r['temporal'] / off['temporal'] - 1
        r['passes'] = bool(r['variant'] == 'off' or (
            abs(r['texture_change']) <= TEXTURE_LIMIT and r['temporal_change'] <= TEMPORAL_LIMIT
            and r['max_added_step'] <= STEP_LIMIT and r['edge2_kept'] >= 0.95 and r['edge3_kept'] >= 0.95))
    return results


def label(r):
    return f"{r['variant']} r{r['range']:g} s{r['strength']:g} c{r['clamp']:g}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)), 'results.json'))
    parser.add_argument('--quick', action='store_true', help='4 frames instead of 12 (smoke run)')
    args = parser.parse_args()
    frames = 4 if args.quick else 12
    start = time.time()
    scenes = {}
    for name, plateau in SCENES.items():
        sources, truths = synthetic.make_frames(frames=frames, plateau=plateau)
        scenes[name] = run_scene(sources, truths)
        print(f'## {name} (plateau {plateau:g} px, {frames} frames, {sources[0].shape[1]}x{sources[0].shape[0]})')
        print(f"{'config':<18}" + ''.join(f'{k[:12]:>13}' for k in KEYS) + '   pass')
        for r in scenes[name]:
            cells = []
            for k in KEYS:
                v = r[k]
                cells.append(f'{v:+13.2%}' if k.endswith('change') else f'{v:13.4f}')
            print(f'{label(r):<18}' + ''.join(cells) + ('   yes' if r['passes'] else '   no'))
    # The spec's rule: the lowest flat residual and grid steps among the settings that pass every check, here in
    # both scenes (summed flat residual, then summed on-grid step share).
    names = list(SCENES)
    combined = []
    for i, r in enumerate(scenes[names[0]]):
        if r['variant'] == 'off' or not all(scenes[n][i]['passes'] for n in names):
            continue
        combined.append((sum(scenes[n][i]['flat_residual'] for n in names),
                         sum(scenes[n][i]['on_grid_share'] for n in names), i))
    combined.sort()
    pick = None
    if combined:
        i = combined[0][2]
        pick = {k: scenes[names[0]][i][k] for k in ('variant', 'range', 'strength', 'clamp')}
        print('pick:', label(scenes[names[0]][i]))
    print(f'{time.time() - start:.1f} s')
    with open(args.out, 'w') as f:
        json.dump({'frames': frames, 'scenes': scenes, 'pick': pick}, f, indent=1)


if __name__ == '__main__':
    main()
