"""v10 spike 2: peeking at the HDR rendition (Tune only, cached frames only; nothing is decoded).

Idea (approved by the owner): for a YouTube upload that has an HDR rendition, the player downloads a little of that
rendition and uses it to correct calibrated-v9-youtube's SDR conversion of that one video. How much does it buy?

Frames, units, masks: as spatial_ceiling.py (trim-fit cache, 9 frames per Tune upload of youtube-4k-v3 at 10%...90% of
the full upload's duration, 256x144 R'G'B', area-downscaled from the 4K renditions; target = v9's log2 luminance
residual, v9's pooled median level removed; error = mean |residual| per upload, pixels pooled, then mean over the 32).

Anchors (reproduced first): v9 0.0891; per-upload level 0.0845, 12-coefficient curve 0.0700, 9^3 LUT 0.0711 (even/odd
frames, held out).

Variant A, a few peeked frames (held out in time). The 9 frames form three time thirds (frames 0-2, 3-5, 6-8; ~18 s
apart in a 3-min upload). Each third in turn is scored; the peek frames are drawn from the other six, every subset of
size n = 1, 2, 3, 6 (6, 15, 20, 1 subsets), so every n is scored on exactly the same frames. Per upload: mean over
(scored third, subset) of the pooled error on the scored third. The matched v9 row uses the same aggregation.
Forms, each shrunk towards v9 (no correction):
- level: median of the peek pixels x n / (n + lambda);
- 12-coefficient curve (scene_adaptive_ceiling.py): per-frame IRLS normal equations summed over the peek frames,
  solved with ridge (OWN_RIDGE + lambda) towards 0;
- 9^3 LUT: pooled-pixel normal equations at a total weight of n x forward_check.TOTAL_WEIGHT (so evidence grows with n)
  plus lambda x forward_check's penalty (ridge + second differences).
lambda is chosen per held-out upload as the grid value with the lowest mean error over the OTHER 31 uploads under the
same protocol (exact leave-one-upload-out; the scored frames of the held-out upload are never looked at).
Breakdown at the chosen lambda: n = 2 inside one third vs across thirds; n = 3 one whole third vs spread.

Variant B, the whole video at low resolution as a per-frame guide (in-sample by construction: at playback the guide
of that same frame is available). Both cached renditions are area-averaged in R'G'B' code values by factors 1, 2, 4,
8, 16 (256x144 -> 128x72 ... 16x9) and to a single pixel. Two low-res targets:
- naive: v9's residual computed from the two averaged renditions (each averaged in its own code domain, so the
  ratio is biased wherever a cell has contrast);
- matched: log2 of the guide's luminance over that of v9's full-res prediction re-encoded to HLG and area-averaged the
  same way (a player has the full-res SDR, so it can do this; the averaging bias largely cancels).
From each target a correction is derived and scored at 256x144:
- level: the frame's low-res median residual; curve: the 12-coefficient IRLS fit on the low-res pixels; LUT: the 9^3
  LUT fitted on the low-res pixels (standard penalty); map: the low-res residual as a gain map, upsampled bilinearly
  (pixel centres aligned; masked/normalised, so invalid low-res cells do not leak; no valid neighbour -> frame level);
  curve+map and LUT+map: the pointwise fit at full resolution plus the map of what it leaves at low resolution.
Factor 1 reproduces the in-sample per-frame rows (level 0.0818, curve 0.0662, LUT 0.0595); the map is trivially 0.

Outliers: rows are reported over all 32 uploads and without the uploads whose v9 error exceeds 3x the median
(v10_knobs.py's rule; one upload in Tune); without them, lambda is re-chosen among the remaining uploads only.

Caveats (B): the cache is area-downscaled from the 4K renditions, so it is cleaner than a real 144p stream (far more
compressed, its own scaler and chroma subsampling); 256x144 already IS 144p, so coarser factors show sensitivity to
guide coarseness rather than literally simulating 144p against 4K; detail finer than ~15 px at 4K is not seen.

Usage: python3 -I v10_hdr_peek.py REPO_ROOT [OUTPUT_JSON]
"""
import itertools
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import scene_adaptive_ceiling as sac  # noqa: E402
import spatial_ceiling as sc  # noqa: E402
import v10_knobs as kn  # noqa: E402

PEEKS = (1, 2, 3, 6)
LAMBDAS = {'level': (0.0, 0.25, 0.5, 1.0, 2.0, 4.0, np.inf),
           'curve': (0.0, 1e-3, 3e-3, 1e-2, 3e-2, 0.1, 0.3, 1.0, np.inf),
           'lut': (1.0, 3.0, 10.0, 30.0, 100.0, 300.0, 1e3, 1e4, np.inf)}
FACTORS = (1, 2, 4, 8, 16, 'frame')


# ---------------------------------------------------------------- variant A

def third_of(index):
    return index // 3


def peek_table(frames):
    """err[form][n][lambda index] -> list of (subset tag, pooled error on the scored third); plus matched v9."""
    D = kn.designs(frames)
    lf = kn.LutFrames(frames)
    normals = kn.curve_normals(frames)
    by_third = [[i for i, f in enumerate(frames) if third_of(f['index']) == t] for t in range(3)]
    table = {form: {n: [[] for _ in LAMBDAS[form]] for n in PEEKS} for form in LAMBDAS}
    tags = {n: [] for n in PEEKS}
    v9 = []
    eye = np.eye(2 * sac.KNOTS)
    for t, scored in enumerate(by_third):
        if not scored:
            continue
        pool = [i for i in range(len(frames)) if i not in scored]
        ys = np.concatenate([frames[i]['y'] for i in scored])
        v9.append(float(np.mean(np.abs(ys))))

        def err(corrections):
            return float(np.mean(np.abs(ys - np.concatenate(corrections))))
        for n in PEEKS:
            for subset in itertools.combinations(pool, n):
                thirds = {third_of(frames[i]['index']) for i in subset}
                tags[n].append('one third' if len(thirds) == 1 else 'spread')
                med = float(np.median(np.concatenate([frames[i]['y'] for i in subset])))
                for j, lam in enumerate(LAMBDAS['level']):
                    c = 0.0 if np.isinf(lam) else med * n / (n + lam)
                    table['level'][n][j].append(err([np.full(len(frames[i]['y']), c) for i in scored]))
                ata = sum(normals[i][0] for i in subset)
                atb = sum(normals[i][1] for i in subset)
                for j, lam in enumerate(LAMBDAS['curve']):
                    c = np.zeros(len(atb)) if np.isinf(lam) else np.linalg.solve(ata + (sac.OWN_RIDGE + lam) * eye, atb)
                    table['curve'][n][j].append(err([D[i] @ c for i in scored]))
                a, b = kn.lut_equations(frames, subset)
                a, b = a * n, b * n
                for j, lam in enumerate(LAMBDAS['lut']):
                    values = np.zeros(len(b)) if np.isinf(lam) else np.linalg.solve(a + lam * fc._penalty(kn.LUT_KNOTS), b)
                    table['lut'][n][j].append(err([lf.apply(values, i) for i in scored]))
    return table, tags, float(np.mean(v9))


def summarise_a(videos, tables, tags, matched):
    """Variant A rows over the given uploads; lambda picked per upload on the others of the same set."""
    per_upload = {form: {n: np.array([[np.mean(tables[v][form][n][j]) for j in range(len(LAMBDAS[form]))]
                                      for v in videos]) for n in PEEKS} for form in LAMBDAS}
    v9_matched = float(np.mean([matched[v] for v in videos]))
    rows_a, chosen, breakdown, upload_rows = {'v9 (same scored frames)': v9_matched}, {}, {}, {}
    for form in LAMBDAS:
        for n in PEEKS:
            table = per_upload[form][n]                        # uploads x lambdas
            picks, values, by_tag = [], [], {'one third': [], 'spread': []}
            for u in range(len(videos)):
                others = np.delete(table, u, 0).mean(0)
                j = int(np.argmin(others))
                picks.append(LAMBDAS[form][j])
                values.append(table[u, j])
                errors = tables[videos[u]][form][n][j]
                for tag in by_tag:
                    sel = [e for e, t in zip(errors, tags[n]) if t == tag]
                    if sel:
                        by_tag[tag].append(np.mean(sel))
            name = f'{form} n={n}'
            rows_a[name] = float(np.mean(values))
            upload_rows[name] = dict(zip(videos, map(float, values)))
            chosen[name] = {str(lam): picks.count(lam) for lam in LAMBDAS[form] if picks.count(lam)}
            breakdown[name] = {tag: float(np.mean(x)) for tag, x in by_tag.items() if len(x) == len(videos)}
    print(f'variant A over {len(videos)} uploads (held out in time): mean |log2 luminance|; gain vs matched v9; '
          'lambda chosen (LOUO); breakdown:')
    for name, value in rows_a.items():
        extra = '' if name not in chosen else f'  {chosen[name]}  {breakdown[name]}'
        print(f'  {name:26s} {value:.4f}  {1 - value / v9_matched:+.1%}{extra}', flush=True)
    better = {name: int(sum(upload_rows[name][v] < matched[v] for v in videos)) for name in upload_rows}
    return {'rows': rows_a, 'gainVsMatchedV9': {k: 1 - x / v9_matched for k, x in rows_a.items()},
            'lambdaChosen': chosen, 'breakdownAtChosenLambda': breakdown, 'uploadsBetterThanV9': better,
            'perUpload': upload_rows}


# ---------------------------------------------------------------- variant B

def area(signal, factor):
    if factor == 'frame':
        return signal.reshape(-1, 3).mean(0)[None, None, :]
    h, w = signal.shape[:2]
    return signal.reshape(h // factor, factor, w // factor, factor, 3).mean((1, 3))


def interpolation(full, low):
    """(full, low) bilinear interpolation matrix, pixel centres aligned, clamped at the edges."""
    position = np.clip((np.arange(full) + 0.5) * low / full - 0.5, 0, low - 1)
    i = np.minimum(position.astype(int), max(low - 2, 0))
    t = position - i
    m = np.zeros((full, low))
    m[np.arange(full), i] += 1 - t
    if low > 1:
        m[np.arange(full), i + 1] += t
    return m


def upsample_masked(values, mask, shape, fallback):
    wy, wx = interpolation(shape[0], values.shape[0]), interpolation(shape[1], values.shape[1])
    num = wy @ np.where(mask, values, 0.0) @ wx.T
    den = wy @ mask.astype(float) @ wx.T
    return np.where(den > 1e-6, num / np.maximum(den, 1e-6), fallback)


def hlg_oetf(e):
    e = np.clip(e, 0, 1)
    return np.where(e <= 1 / 12, np.sqrt(3 * e), 0.17883277 * np.log(np.maximum(12 * e - 0.28466892, 1e-12)) + 0.55991073)


def v9_prediction_code(full, level):
    """v9's prediction re-encoded as an HLG signal (inverse of fit_youtube_trim.master), so the player can area-average
    it exactly as the low-res guide is averaged. Luminance only, as scored: decode x 2^(0.95 LUT + pooled level)."""
    predicted = trim.decode_v2(full['rgb']) @ trim.M709_2020.T
    display = predicted * np.exp2(full['t'] - full['v9'] + level)[..., None]       # t - v9 = 0.95 x LUT
    y_scene = np.maximum(display @ trim.L2020, 1e-12) ** (1 / 1.2)
    return hlg_oetf(display / (y_scene ** 0.2)[..., None])


def luminance(hlg_signal):
    return trim.master(hlg_signal) @ trim.L2020


def corrections(target, mask, s_lr, low, full, design_full, shape):
    """Full-res corrections derived from one low-res target map (masked pixels of the full frame)."""
    m_full = full['mask']
    names = ('level', 'curve', 'LUT', 'map', 'curve+map', 'LUT+map')
    if not mask.any():
        return {name: np.zeros(m_full.sum()) for name in names}
    rows = {}
    med = float(np.median(target[mask]))
    rows['level'] = np.full(m_full.sum(), med)
    design_lr = sac.basis(dict(low, mask=mask))
    c, _ = sac.own_coefficients(design_lr, target[mask])
    rows['curve'] = design_full @ c
    lut = fc.fit_lut(s_lr[mask], target[mask][:, None], None, kn.LUT_KNOTS)
    rows['LUT'] = fc.apply_lut(lut, full['rgb'][m_full])[:, 0]
    rows['map'] = upsample_masked(target, mask, shape, med)[m_full]
    rest = np.zeros_like(target)
    rest[mask] = target[mask] - design_lr @ c
    rows['curve+map'] = rows['curve'] + upsample_masked(rest, mask, shape, 0.0)[m_full]
    rest = np.zeros_like(target)
    rest[mask] = target[mask] - fc.apply_lut(lut, s_lr[mask])[:, 0]
    rows['LUT+map'] = rows['LUT'] + upsample_masked(rest, mask, shape, 0.0)[m_full]
    return rows


def guide_rows(sdr, hdr, record, level, full):
    """Per factor: {'matched ' / 'naive ' + correction name: full-res correction on the masked pixels}.
    naive: v9's residual computed from the two area-averaged renditions (both averaged in their own code domains).
    matched: log2 of the guide's luminance over that of v9's full-res prediction, re-encoded to HLG and area-averaged
    the same way (what a player holding the full-res SDR can compute; the averaging bias largely cancels)."""
    design_full = sac.basis(full)
    shape = full['mask'].shape
    prediction = v9_prediction_code(full, level)
    out = {}
    for factor in FACTORS:
        s_lr, h_lr, p_lr = (sdr, hdr, prediction) if factor == 1 else (area(sdr, factor), area(hdr, factor),
                                                                     area(prediction, factor))
        low = sc.frame_maps(s_lr, h_lr, record)
        naive = low['v9'] - level
        y_guide, y_pred = luminance(h_lr), luminance(p_lr)
        matched_mask = low['mask'] & (y_pred > 0)
        matched = np.where(matched_mask, np.log2(np.maximum(y_guide, 1e-12) / np.maximum(y_pred, 1e-12)), 0.0)
        rows = {}
        for kind, target, mask in (('matched', matched, matched_mask), ('naive', naive, low['mask'])):
            for name, c in corrections(target, mask, s_lr, low, full, design_full, shape).items():
                rows[f'{kind} {name}'] = c
        out[factor] = rows
    return out


def label(factor, shape):
    if factor == 'frame':
        return '1x1 (frame mean)'
    return f'{shape[1] // factor}x{shape[0] // factor}'


# ---------------------------------------------------------------- main

def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-hdr-peek-v1.json'
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    data, level = kn.load_compact(root, record)
    videos = sorted(data)
    print(f'{len(videos)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)

    # ---- anchors
    anchors = {'v9': [], 'level': [], 'curve': [], 'lut': []}
    for v in videos:
        frames = data[v]
        D, lf, normals = kn.designs(frames), kn.LutFrames(frames), kn.curve_normals(frames)
        anchors['v9'].append(kn.score(frames, [np.zeros_like(f['y']) for f in frames]))
        anchors['level'].append(kn.held_out(frames, lambda ids: float(np.median(np.concatenate([frames[i]['y'] for i in ids]))),
                                            lambda m, i: np.full_like(frames[i]['y'], m)))
        anchors['curve'].append(kn.held_out(frames, lambda ids: kn.curve_from_normals(normals, ids), lambda c, i: D[i] @ c))
        anchors['lut'].append(kn.held_out(frames, lambda ids: kn.lut_fit(frames, ids), lambda x, i: lf.apply(x, i)))
    anchor_rows = {k: float(np.mean(v)) for k, v in anchors.items()}
    for k, got in anchor_rows.items():
        print(f'anchor {k}: {got:.4f} (expected {kn.ANCHORS[k]:.4f})', flush=True)
        assert abs(got - kn.ANCHORS[k]) < 0.0006, f'anchor {k} not reproduced'

    # ---- variant A
    tables, tags, matched = {}, None, {}
    for v in videos:
        tables[v], tags_v, matched[v] = peek_table(data[v])
        tags = tags or tags_v
        assert tags == tags_v, 'all uploads have 9 frames, so subsets line up'
        print(f'  A {v}: v9 {matched[v]:.4f}  n=1 curve(l=1e-2) '
              f'{np.mean(tables[v]["curve"][1][3]):.4f}  n=6 curve {np.mean(tables[v]["curve"][6][3]):.4f}', flush=True)
    v9_all = {v: anchors['v9'][i] for i, v in enumerate(videos)}
    cut = kn.OUTLIER * float(np.median(list(v9_all.values())))
    outliers = [v for v in videos if v9_all[v] > cut]
    print(f'outlier rule: v9 error > {kn.OUTLIER} x median = {cut:.4f}: {outliers}', flush=True)
    sets = {'all': videos, 'withoutOutliers': [v for v in videos if v not in outliers]}
    variant_a = {}
    for set_name, subset in sets.items():
        variant_a[set_name] = summarise_a(subset, tables, tags, matched)
    del tables

    # ---- variant B: reload each upload's frames (full maps and the HDR frame are needed), one upload at a time
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    names = [f'{kind} {name}' for kind in ('matched', 'naive')
             for name in ('level', 'curve', 'LUT', 'map', 'curve+map', 'LUT+map')]
    results = {}
    labels = {}
    for v in videos:
        kept = {f['index'] for f in data[v]}
        sums = {}
        for index in sorted(kept):
            sdr, hdr = (np.load(f'{cache}/{v}_{role}_{index}.npy').astype(np.float64) / 65535 for role in ('sdr', 'hdr'))
            full = sc.frame_maps(sdr, hdr, record)
            y = full['v9'][full['mask']] - level
            for factor, corrections in guide_rows(sdr, hdr, record, level, full).items():
                labels[factor] = label(factor, sdr.shape)
                for name, c in corrections.items():
                    s = sums.setdefault((factor, name), [0.0, 0])
                    s[0] += float(np.abs(y - c).sum())
                    s[1] += y.size
        for key, (total, count) in sums.items():
            results.setdefault(key, []).append(total / count)
        print(f'  B {v}: matched map 16x9 {results[(16, "matched map")][-1]:.4f}  naive map 16x9 '
              f'{results[(16, "naive map")][-1]:.4f}', flush=True)
    variant_b = {}
    for set_name, subset in sets.items():
        idx = [videos.index(v) for v in subset]
        rows_b = {f'{labels[f]} {n}': float(np.mean(np.array(results[(f, n)])[idx])) for f in FACTORS for n in names}
        base = float(np.mean(np.array(anchors['v9'])[idx]))
        rows_b = {'v9': base, **rows_b}
        print(f'variant B over {len(subset)} uploads (in-sample per frame): mean |log2 luminance|; gain vs v9:')
        for name, value in rows_b.items():
            print(f'  {name:28s} {value:.4f}  {1 - value / base:+.1%}')
        variant_b[set_name] = {'rows': rows_b, 'gainVsV9': {k: 1 - x / base for k, x in rows_b.items()}}

    json.dump({
        'version': 'v10-hdr-peek-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'uploads': len(videos), 'units': 'mean |log2 luminance|', 'anchors': anchor_rows,
        'outlierRule': f'v9 per-upload error > {kn.OUTLIER} x median ({cut:.4f}); removed from lambda choice and means',
        'outliers': outliers,
        'variantA': {'heldOut': 'scored on one time third; peek frames from the other two thirds; lambda chosen on the '
                                'other uploads of the same set (LOUO)',
                     'lambdaGrid': {k: [str(x) for x in g] for k, g in LAMBDAS.items()}, **variant_a},
        'variantB': {'inSample': True, **variant_b,
                     'perUpload': {f'{labels[f]} {n}': dict(zip(videos, results[(f, n)])) for f in FACTORS for n in names}},
        'videos': videos}, open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
