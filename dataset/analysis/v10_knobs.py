"""v10 spike 1: how many knobs is the per-video correction? (Tune only, cached frames only; nothing is decoded.)

spatial_ceiling.py / scene_adaptive_ceiling.py found that a correction fitted to each upload itself removes ~20% of
what calibrated-v9-youtube leaves (held out), and that SDR picture statistics cannot predict it. Question here: is that
per-upload correction low-dimensional, so a person could supply it (a slider, or 2-4 sub-presets picked by eye)?

Frames, units, masks: as spatial_ceiling.py (trim-fit cache, 9 frames per Tune upload of youtube-4k-v3 at 10%...90% of
the full upload's duration, 256x144; target = v9's log2 luminance residual with v9's pooled median level removed;
error = mean |residual| per upload, frames pooled, then mean over the 32 uploads).

Correction forms (on top of v9):
- 12-coefficient curve of scene_adaptive_ceiling.py (6 code-luma hats, and the same hats x saturation).
- 9^3 LUT over SDR R'G'B' of spatial_ceiling.py (729 values, least squares with forward_check's penalty).

Held out, everywhere: directions / clusters are learned on the other 31 uploads only (leave one upload out, LOUO); the
held-out upload's knob values (or its choice of sub-preset) are fitted on its even frames and scored on its odd frames,
then swapped. Knob values are least-absolute-error fits (IRLS) for the curve form, least squares for the LUT form.

Rows:
- anchors (reproduce earlier records): v9; per-upload level (median of the other half); per-upload 12-coefficient (the
  scene_adaptive oracle: per-frame IRLS normal equations summed); per-upload 9^3 LUT (spatial_ceiling pointwise).
- PCA k = 1..4: PCA about zero (knob 0 = v9, no free static shift) of the other uploads' full-upload corrections, in
  the metric of the basis' Gram matrix over pixels (so a direction's size is its RMS log2 effect on typical pixels).
  The held-out upload sets k knob values along the first k directions.
- static mean + PCA k = 1..3: the other uploads' mean correction (a static refit, = sub-presets K = 1) plus k knobs
  along the principal directions of their spread about that mean: separates the knobs from a static refit.
- static mean + level (1 knob): that refit plus a constant offset fitted on the even frames (the fair comparator for
  knobs once the static refit is granted; the stricter kill line below is 3 points beyond it).
- sub-presets K = 1..4: k-means (whitened metric space, k-means++ init, fixed seed, 20 restarts) of the other uploads'
  corrections; the held-out upload picks the center with the lowest error on its even frames. K = 1 is a static refit.
- channel preset (LOUO): mean correction of the other uploads of the same channel (manifest 'uploader').
Stability (descriptive, PCA on all 32): the 9 frames split into time thirds (frames 0-2, 3-5, 6-8 = 10-30%, 40-60%,
70-90% of the duration; these are NOT the manifest's w20/w40/w70 10-s windows). Level and the first two knob values
fitted per third; within-upload spread across thirds against the between-upload spread.
Knob 1 vs what a player knows: channel means of knob 1, and correlation of knob 1 with the 15 SDR statistics of
scene_adaptive_ceiling.py (per-upload means).

Outliers: everything above is also run on the uploads left after removing those whose v9 error exceeds 3x the median
v9 error (a rule on v9's own error, not on any knob result); they are removed from training and scoring alike (v9's
pooled level is not recomputed). In Tune this removes one upload whose v9 error is ~5x the others' and which would
otherwise dominate both the means and the PCA.

Kill line: no option with <= 2 knobs or <= 3 sub-presets reaches a held-out gain over v9 at least 3 points (of v9's
error) beyond level-only's gain.

Usage: python3 -I v10_knobs.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import scene_adaptive_ceiling as sac  # noqa: E402
import spatial_ceiling as sc  # noqa: E402

LUT_KNOTS = 9
MAX_K = 4
PRESETS = (1, 2, 3, 4)
SEED, RESTARTS, KMEANS_STEPS = 0, 20, 100
IRLS_STEPS, IRLS_FLOOR, KNOB_RIDGE = 8, 0.01, 1e-3
THIRDS = ((0, 1, 2), (3, 4, 5), (6, 7, 8))
KILL_MARGIN = 0.03
OUTLIER = 3.0            # an upload whose v9 error exceeds this x the median is also analysed without
ANCHORS = {'v9': 0.0891, 'level': 0.0845, 'lut': 0.0711, 'curve': 0.0700}


# ---------------------------------------------------------------- data

def tune_uploads(root):
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    pairs = [p for p in manifest['pairs'] if p['split'] == 'tune']
    info = {}
    for p in pairs:
        info.setdefault(p['video'], {'channel': p.get('uploader', '?'), 'duration': p.get('sourceDurationSeconds'),
                                     'windows': []})['windows'].append(p.get('hdrStartSeconds'))
    return info


def frame_seconds(duration):
    """Cache frame times, as fit_youtube_trim._samples picks them (duration from the manifest, not probed)."""
    return [min(round(duration * f / 5) * 5 + 0.25, duration - 1) for f in trim.FRACTIONS]


def load_compact(root, record, keep_maps=False):
    """Per upload, per kept frame: masked SDR R'G'B', raw v9 residual (level not yet removed), SDR statistics.
    Same frames, masks and correlation filter as spatial_ceiling.load; full maps kept only if asked."""
    uploads = sorted(tune_uploads(root))
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data, missing = {}, []
    for video in uploads:
        frames = []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] < 0.9:
                continue
            maps = sc.frame_maps(sdr, hdr, record)
            m = maps['mask']
            item = {'index': index, 'rgb': maps['rgb'][m], 'v9raw': maps['v9'][m], 'stats': sac.statistics(maps)}
            if keep_maps:
                item['maps'] = maps
            frames.append(item)
        if frames:
            data[video] = frames
        else:
            missing.append(video)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    level = float(np.median(np.concatenate([f['v9raw'] for fr in data.values() for f in fr])))
    for frames in data.values():
        for f in frames:
            f['y'] = f.pop('v9raw') - level
    return data, level


def designs(frames):
    """Curve designs of an upload's frames (built when needed: all 288 at once would take ~0.8 GB)."""
    return [curve_design(trim.code_luma(f['rgb']), trim.saturation(f['rgb'])) for f in frames]


def curve_design(x, s):
    """(pixels, 12): code-luma hats, and hats x saturation (scene_adaptive_ceiling.basis on masked pixels)."""
    position = np.clip(x, 0, 1) * (sac.KNOTS - 1)
    index = np.minimum(position.astype(int), sac.KNOTS - 2)
    t = position - index
    hats = np.zeros((x.size, sac.KNOTS))
    hats[np.arange(x.size), index] = 1 - t
    hats[np.arange(x.size), index + 1] = t
    return np.hstack([hats, hats * s[:, None]])


# ---------------------------------------------------------------- fitting helpers

def score(frames, corrections):
    """Mean |residual| of an upload's frames (pixels pooled); corrections: one array per frame."""
    return float(np.mean(np.concatenate([np.abs(f['y'] - c) for f, c in zip(frames, corrections)])))


def irls(design, target, ridge=KNOB_RIDGE):
    weight = np.ones_like(target)
    for _ in range(IRLS_STEPS):
        ata = (design * weight[:, None]).T @ design / weight.sum()
        atb = (design * weight[:, None]).T @ target / weight.sum()
        c = np.linalg.solve(ata + ridge * np.eye(ata.shape[0]), atb)
        weight = 1 / np.maximum(np.abs(target - design @ c), IRLS_FLOOR)
    return c


def halves(frames):
    h = [[i for i, f in enumerate(frames) if f['index'] % 2 == p] for p in (0, 1)]
    assert all(h), 'an upload lacks even or odd frames'
    return ((h[0], h[1]), (h[1], h[0]))


def held_out(frames, fit, apply):
    """fit(list of frame indices) -> model; apply(model, frame index) -> correction; even/odd swap."""
    out = [None] * len(frames)
    for fit_half, score_half in halves(frames):
        model = fit(fit_half)
        for i in score_half:
            out[i] = apply(model, i)
    return score(frames, out)


class LutFrames:
    """Corner indices/weights of an upload's frames on the 9^3 grid (built per fold, then dropped)."""
    def __init__(self, frames):
        self.corners = [fc._corners(f['rgb'], LUT_KNOTS) for f in frames]

    def apply(self, values, i):
        index, w = self.corners[i]
        return np.einsum('pk,pk->p', w, values[index])


def lut_equations(frames, ids):
    rgb = np.concatenate([frames[i]['rgb'] for i in ids])
    y = np.concatenate([frames[i]['y'] for i in ids])
    ata, atb = fc.equations(rgb, y[:, None], LUT_KNOTS)
    return ata, atb[:, 0]


def curve_normals(frames):
    """Per frame: IRLS normal equations of its own fit (scene_adaptive_ceiling.own_coefficients)."""
    return [sac.own_coefficients(d, f['y'])[1] for d, f in zip(designs(frames), frames)]


def lut_fit(frames, ids):
    """spatial_ceiling.pointwise_fit: 9^3 LUT on the pooled pixels of the given frames."""
    ata, atb = lut_equations(frames, ids)
    return np.linalg.solve(ata + fc._penalty(LUT_KNOTS), atb)


def curve_from_normals(normals, ids):
    ata = sum(normals[i][0] for i in ids)
    atb = sum(normals[i][1] for i in ids)
    return np.linalg.solve(ata + sac.OWN_RIDGE * np.eye(ata.shape[0]), atb)


def sqrt_metric(g):
    w, u = np.linalg.eigh((g + g.T) / 2)
    w = np.maximum(w, 1e-12 * w.max())
    return (u * np.sqrt(w)) @ u.T, (u / np.sqrt(w)) @ u.T


def pca_about_zero(coefficients, metric, constant):
    """Directions (columns, coefficient space, unit metric norm) and shares of mean-square explained."""
    half, inv_half = sqrt_metric(metric)
    g = coefficients @ half                          # whitened (metric is symmetric)
    w, e = np.linalg.eigh(g.T @ g / len(g))
    order = np.argsort(w)[::-1]
    w, e = w[order], e[:, order]
    directions = inv_half @ e
    # sign: a positive knob brightens on average (constant: the coefficients of a constant offset, so
    # constant @ metric @ d is the direction's mean effect over pixels)
    for j in range(directions.shape[1]):
        if constant @ metric @ directions[:, j] < 0:
            directions[:, j] *= -1
    return directions, w / w.sum(), half


def kmeans(points, k, seed=SEED):
    rng = np.random.default_rng(seed)
    best, best_inertia = None, np.inf
    for _ in range(RESTARTS):
        centers = [points[rng.integers(len(points))]]
        for _ in range(1, k):
            d = np.min([np.sum((points - c) ** 2, 1) for c in centers], 0)
            centers.append(points[rng.choice(len(points), p=d / d.sum())] if d.sum() > 0 else points[rng.integers(len(points))])
        centers = np.array(centers)
        for _ in range(KMEANS_STEPS):
            label = np.argmin(((points[:, None] - centers[None]) ** 2).sum(-1), 1)
            new = np.array([points[label == j].mean(0) if np.any(label == j) else centers[j] for j in range(k)])
            if np.allclose(new, centers):
                break
            centers = new
        inertia = float(((points - centers[label]) ** 2).sum())
        if inertia < best_inertia:
            best, best_inertia = centers, inertia
    return best


# ---------------------------------------------------------------- analysis

def analyse(videos, data, info, fits, check_anchors):
    """All rows and descriptive checks over the given uploads (LOUO within them)."""
    normals, curve_full, curve_gram, lut_full, lut_gram = (fits[k] for k in ('normals', 'curve_full', 'curve_gram',
                                                                             'lut_full', 'lut_gram'))
    penalty = fc._penalty(LUT_KNOTS) / fc.TOTAL_WEIGHT
    level_direction = np.r_[np.ones(sac.KNOTS), np.zeros(sac.KNOTS)]   # luma hats sum to 1: a constant offset
    lut_constant = np.ones(LUT_KNOTS ** 3)                              # trilinear weights sum to 1

    rows = {}

    def put(name, video, value):
        rows.setdefault(name, {})[video] = value

    variance = {'curve': [], 'lut': []}
    pc1_level_cosine, centred_cosine = [], []
    for video in videos:
        frames = data[video]
        D = designs(frames)
        others = [v for v in videos if v != video]
        zero = [np.zeros_like(f['y']) for f in frames]
        put('v9', video, score(frames, zero))
        put('level-only (1 knob)', video, held_out(
            frames, lambda ids: float(np.median(np.concatenate([frames[i]['y'] for i in ids]))),
            lambda m, i: np.full_like(frames[i]['y'], m)))
        put('full 12-coefficient (12 knobs)', video, held_out(
            frames, lambda ids: curve_from_normals(normals[video], ids), lambda c, i: D[i] @ c))
        lf = LutFrames(frames)
        put('full 9^3 LUT (729 knobs)', video, held_out(
            frames, lambda ids: lut_fit(frames, ids), lambda values, i: lf.apply(values, i)))

        # ---- curve form: PCA about zero in the Gram metric of the other uploads
        metric = sum(curve_gram[v] for v in others) / len(others)
        coefficients = np.array([curve_full[v] for v in others])
        directions, share, _ = pca_about_zero(coefficients, metric, level_direction)
        variance['curve'].append(share[:MAX_K].tolist())
        u = directions[:, 0]
        pc1_level_cosine.append(float(abs(u @ metric @ level_direction) /
                                      np.sqrt(u @ metric @ u * (level_direction @ metric @ level_direction))))
        for k in range(1, MAX_K + 1):
            v_k = directions[:, :k]
            put(f'curve PCA k={k}', video, held_out(
                frames, lambda ids: v_k @ irls(np.concatenate([D[i] for i in ids]) @ v_k,
                                               np.concatenate([frames[i]['y'] for i in ids])),
                lambda c, i: D[i] @ c))
        mean = coefficients.mean(0)
        centred, _, _ = pca_about_zero(coefficients - mean, metric, level_direction)
        u = centred[:, 0]
        centred_cosine.append(float(abs(u @ metric @ level_direction) /
                                    np.sqrt(u @ metric @ u * (level_direction @ metric @ level_direction))))
        put('curve static mean + level (1 knob)', video, held_out(
            frames, lambda ids: float(np.median(np.concatenate([frames[i]['y'] - D[i] @ mean for i in ids]))),
            lambda m, i: D[i] @ mean + m))
        for k in range(1, MAX_K):
            v_k = centred[:, :k]
            put(f'curve static mean + PCA k={k}', video, held_out(
                frames, lambda ids: mean + v_k @ irls(np.concatenate([D[i] for i in ids]) @ v_k,
                                                      np.concatenate([frames[i]['y'] - D[i] @ mean for i in ids])),
                lambda c, i: D[i] @ c))
        half, inv_half = sqrt_metric(metric)
        for K in PRESETS:
            centers = kmeans(coefficients @ half, K) @ inv_half

            def pick(ids, centers=centers):
                errors = [score([frames[i] for i in ids], [D[i] @ c for i in ids]) for c in centers]
                return centers[int(np.argmin(errors))]
            put(f'curve sub-presets K={K}', video, held_out(frames, pick, lambda c, i: D[i] @ c))
        mates = [v for v in others if info[v]['channel'] == info[video]['channel']]
        channel_mean = np.mean([curve_full[v] for v in mates], 0)
        put('curve channel preset (LOUO)', video, score(frames, [d @ channel_mean for d in D]))

        # ---- LUT form
        metric = sum(lut_gram[v] for v in others) / len(others) + penalty
        coefficients = np.array([lut_full[v] for v in others])
        directions, share, _ = pca_about_zero(coefficients, metric, lut_constant)
        variance['lut'].append(share[:MAX_K].tolist())
        eq = {}
        for fit_half, _ in halves(frames):
            eq[tuple(fit_half)] = lut_equations(frames, fit_half)
        for k in range(1, MAX_K + 1):
            v_k = directions[:, :k]

            def fit_k(ids, v_k=v_k):
                ata, atb = eq[tuple(ids)]
                a = v_k.T @ ata @ v_k
                return v_k @ np.linalg.solve(a + KNOB_RIDGE * np.trace(a) / k * np.eye(k), v_k.T @ atb)
            put(f'LUT PCA k={k}', video, held_out(frames, fit_k, lambda values, i: lf.apply(values, i)))
        half, inv_half = sqrt_metric(metric)
        for K in PRESETS:
            centers = kmeans(coefficients @ half, K) @ inv_half

            def pick(ids, centers=centers):
                errors = [score([frames[i] for i in ids], [lf.apply(c, i) for i in ids]) for c in centers]
                return centers[int(np.argmin(errors))]
            put(f'LUT sub-presets K={K}', video, held_out(frames, pick, lambda values, i: lf.apply(values, i)))
        del lf, eq, D
        print(f'  {video}: v9 {rows["v9"][video]:.4f}  level {rows["level-only (1 knob)"][video]:.4f}'
              f'  curve k=1 {rows["curve PCA k=1"][video]:.4f} k=2 {rows["curve PCA k=2"][video]:.4f}'
              f'  presets K=3 {rows["curve sub-presets K=3"][video]:.4f}  full {rows["full 12-coefficient (12 knobs)"][video]:.4f}',
              flush=True)

    summary = {name: float(np.mean([r[v] for v in videos])) for name, r in rows.items()}
    base, lvl = summary['v9'], summary['level-only (1 knob)']
    checks = {'v9': (base, ANCHORS['v9']), 'level': (lvl, ANCHORS['level']),
              'curve': (summary['full 12-coefficient (12 knobs)'], ANCHORS['curve']),
              'lut': (summary['full 9^3 LUT (729 knobs)'], ANCHORS['lut'])}
    for name, (got, want) in checks.items():
        if check_anchors:
            print(f'anchor {name}: {got:.4f} (expected {want:.4f})')
            assert abs(got - want) < 0.0006, f'anchor {name} not reproduced'
    better_than_level = {name: int(sum(r[v] < rows['level-only (1 knob)'][v] for v in videos)) for name, r in rows.items()}
    print(f'held-out mean |log2 luminance|; gain vs v9; uploads better than level-only (of {len(videos)}):')
    for name, value in summary.items():
        print(f'  {name:34s} {value:.4f}  {1 - value / base:+.1%}  {better_than_level[name]:2d}')

    # ---- kill line
    threshold = base * (1 - (1 - lvl / base) - KILL_MARGIN)
    eligible = [n for n in summary if any(n.endswith(s) for s in ('k=1', 'k=2', 'K=1', 'K=2', 'K=3', '(1 knob)'))
                or n == 'curve channel preset (LOUO)']
    passing = [n for n in eligible if summary[n] <= threshold and n != 'level-only (1 knob)']
    print(f'kill line: <= 2 knobs / <= 3 presets must reach {threshold:.4f}; passing: {passing or "none"}')
    refit_level = summary['curve static mean + level (1 knob)']
    refit_threshold = base * (refit_level / base - KILL_MARGIN)
    passing_refit = [n for n in eligible if summary[n] <= refit_threshold and 'static mean + level' not in n]
    print(f'stricter: 3 points beyond static refit + level ({refit_level:.4f}) = {refit_threshold:.4f}; '
          f'passing: {passing_refit or "none"}')

    # ---- descriptive PCA on all 32 (curve form): shapes, stability, channel, SDR statistics
    metric = sum(curve_gram.values()) / len(videos)
    coefficients = np.array([curve_full[v] for v in videos])
    directions, share, _ = pca_about_zero(coefficients, metric, level_direction)
    scores_all = coefficients @ metric @ directions[:, :2]           # metric projection (directions orthonormal)
    sd = scores_all.std(0)
    shapes = {}
    for j in range(2):
        d = directions[:, j] * sd[j]                                 # one between-upload SD along component j
        shapes[f'PC{j + 1}'] = {'knotsCodeLuma': np.linspace(0, 1, sac.KNOTS).round(2).tolist(),
                                'log2AtSaturation0': d[:sac.KNOTS].round(4).tolist(),
                                'log2AtSaturation0.6': (d[:sac.KNOTS] + 0.6 * d[sac.KNOTS:]).round(4).tolist()}
        print(f'  PC{j + 1} (1 SD): sat 0 {np.round(d[:sac.KNOTS], 3)}  sat 0.6 {np.round(d[:sac.KNOTS] + 0.6 * d[sac.KNOTS:], 3)}')
    mean = coefficients.mean(0)
    centred, _, _ = pca_about_zero(coefficients - mean, metric, level_direction)
    centred_sd = ((coefficients - mean) @ metric @ centred[:, :2]).std(0)
    centred_shapes = {'staticMean': {'log2AtSaturation0': mean[:sac.KNOTS].round(4).tolist(),
                                     'log2AtSaturation0.6': (mean[:sac.KNOTS] + 0.6 * mean[sac.KNOTS:]).round(4).tolist()}}
    for j in range(2):
        d = centred[:, j] * centred_sd[j]
        centred_shapes[f'PC{j + 1}'] = {'log2AtSaturation0': d[:sac.KNOTS].round(4).tolist(),
                                        'log2AtSaturation0.6': (d[:sac.KNOTS] + 0.6 * d[sac.KNOTS:]).round(4).tolist()}
    for name, shape in centred_shapes.items():
        print(f'  centred {name}: sat 0 {shape["log2AtSaturation0"]}  sat 0.6 {shape["log2AtSaturation0.6"]}')
    lut_metric = sum(lut_gram.values()) / len(videos) + penalty
    lut_dirs, lut_share, _ = pca_about_zero(np.array([lut_full[v] for v in videos]), lut_metric, lut_constant)
    lut_scores = np.array([lut_full[v] for v in videos]) @ lut_metric @ lut_dirs[:, :2]
    ramp = np.linspace(0.05, 1, 6)
    lut_shapes = {}
    for j in range(2):
        d = lut_dirs[:, j] * lut_scores[:, j].std()
        gray = fc.apply_lut((LUT_KNOTS, d[:, None]), np.repeat(ramp[:, None], 3, 1))[:, 0]
        red = fc.apply_lut((LUT_KNOTS, d[:, None]), np.column_stack([ramp, 0.4 * ramp, 0.4 * ramp]))[:, 0]
        blue = fc.apply_lut((LUT_KNOTS, d[:, None]), np.column_stack([0.4 * ramp, 0.4 * ramp, ramp]))[:, 0]
        lut_shapes[f'PC{j + 1}'] = {'ramp': ramp.round(2).tolist(), 'gray': gray.round(4).tolist(),
                                    'reddish': red.round(4).tolist(), 'bluish': blue.round(4).tolist()}
        print(f'  LUT PC{j + 1} (1 SD): gray {np.round(gray, 3)} red {np.round(red, 3)} blue {np.round(blue, 3)}')

    # stability across time thirds
    v2 = directions[:, :2]
    per_third = {'level': [], 'knob1': [], 'knob2': []}
    times = {}
    for v in videos:
        frames = data[v]
        D = designs(frames)
        by_index = {f['index']: i for i, f in enumerate(frames)}
        lv, k1, k2 = [], [], []
        for third in THIRDS:
            ids = [by_index[j] for j in third if j in by_index]
            y = np.concatenate([frames[i]['y'] for i in ids])
            lv.append(float(np.median(y)))
            z = irls(np.concatenate([D[i] for i in ids]) @ v2, y)
            k1.append(float(z[0]))
            k2.append(float(z[1]))
        per_third['level'].append(lv)
        per_third['knob1'].append(k1)
        per_third['knob2'].append(k2)
        if info[v]['duration']:
            s = frame_seconds(info[v]['duration'])
            times[v] = {'durationSeconds': info[v]['duration'], 'frameSeconds': s,
                        'framesInsideManifestWindows': [j for j, t in enumerate(s)
                                                        if any(w is not None and w <= t < w + 10 for w in info[v]['windows'])]}
    stability = {}
    for name, values in per_third.items():
        a = np.array(values)
        within = float(np.sqrt(np.mean(a.var(1, ddof=1))))
        between = float(a.mean(1).std(ddof=1))
        rest = np.array([[np.mean(np.delete(row, j)) for j in range(3)] for row in a]).ravel()
        stability[name] = {'withinUploadSD': within, 'betweenUploadSD': between,
                           'shareBetween': float(max(between ** 2 - within ** 2 / 3, 0) /
                                                 (max(between ** 2 - within ** 2 / 3, 0) + within ** 2)),
                           'corrThirdVsOtherTwo': float(np.corrcoef(a.ravel(), rest)[0, 1])}
        print(f'  stability {name}: within SD {within:.4f}  between SD {between:.4f}  '
              f'between share {stability[name]["shareBetween"]:.2f}  corr(third, other two) {stability[name]["corrThirdVsOtherTwo"]:.2f}')
    spacing = [np.diff(t['frameSeconds']).mean() for t in times.values()]

    # knob 1 vs channel and SDR statistics
    knob1 = scores_all[:, 0]
    levels = np.array([float(np.median(np.concatenate([f['y'] for f in data[v]]))) for v in videos])
    channel = {}
    for ch in sorted({info[v]['channel'] for v in videos}):
        idx = [i for i, v in enumerate(videos) if info[v]['channel'] == ch]
        channel[ch] = {'uploads': len(idx), 'knob1Mean': float(knob1[idx].mean()), 'knob1SD': float(knob1[idx].std(ddof=1)),
                       'levelMean': float(levels[idx].mean()), 'levelSD': float(levels[idx].std(ddof=1))}
        print(f'  channel {ch}: {channel[ch]}')
    stats = np.array([np.mean([f['stats'] for f in data[v]], 0) for v in videos])
    names = [f'lumaBin{i}' for i in range(8)] + ['lumaMean', 'p10', 'p50', 'p90', 'p99', 'clippedShare',
                                                  'saturationMean', 'saturation>0.5', 'meanLog2Luma']
    corr = {n: float(np.corrcoef(stats[:, i], knob1)[0, 1]) for i, n in enumerate(names) if stats[:, i].std() > 0}
    strongest = max(corr, key=lambda n: abs(corr[n]))
    print(f'  knob 1 vs SDR statistics: strongest |r| {strongest} {corr[strongest]:+.2f} (15 tries, {len(videos)} uploads)')

    return {
        'uploads': len(videos), 'framePairs': sum(len(data[v]) for v in videos),
        'rows': summary, 'gainVsV9': {n: 1 - s / base for n, s in summary.items()},
        'uploadsBetterThanLevelOnly': better_than_level,
        'killLine': {'rule': 'option with <=2 knobs or <=3 sub-presets must gain >= 3 points of v9 error beyond level-only',
                     'threshold': threshold, 'passing': passing,
                     'stricterBeyondStaticRefitPlusLevel': {'threshold': refit_threshold, 'passing': passing_refit}},
        'varianceExplainedLOUO': {form: np.mean(v, 0).tolist() for form, v in variance.items()},
        'varianceExplainedAllUploads': {'curve': share[:MAX_K].tolist(), 'lut': lut_share[:MAX_K].tolist()},
        'pc1LevelCosineCurve': {'mean': float(np.mean(pc1_level_cosine)), 'min': float(np.min(pc1_level_cosine))},
        'centredPc1LevelCosineCurve': {'mean': float(np.mean(centred_cosine)), 'min': float(np.min(centred_cosine))},
        'centredShapesCurve': centred_shapes,
        'componentShapesCurve': shapes, 'componentShapesLUT': lut_shapes,
        'stabilityThirds': stability, 'perThird': dict(zip(videos, zip(*per_third.values()))),
        'meanFrameSpacingSeconds': float(np.mean(spacing)), 'frameTimes': times, 'channel': channel,
        'knob1VsSdrStatistics': corr, 'knob1PerUpload': dict(zip(videos, knob1.tolist())),
        'levelPerUpload': dict(zip(videos, levels.tolist())), 'perUpload': rows, 'videos': videos}


# ---------------------------------------------------------------- main

def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-knobs-v1.json'
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    info = tune_uploads(root)
    data, level = load_compact(root, record)
    videos = sorted(data)
    print(f'{len(videos)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)

    # Per upload, full-upload corrections (training material for the other folds).
    normals = {v: curve_normals(data[v]) for v in videos}
    curve_full = {v: curve_from_normals(normals[v], range(len(data[v]))) for v in videos}
    curve_gram = {v: sum(n[0] for n in normals[v]) / len(normals[v]) for v in videos}
    lut_full, lut_gram = {}, {}
    for v in videos:
        ata, atb = lut_equations(data[v], range(len(data[v])))
        lut_full[v] = np.linalg.solve(ata + fc._penalty(LUT_KNOTS), atb)
        lut_gram[v] = ata / fc.TOTAL_WEIGHT
        del ata
    print('full-upload corrections fitted', flush=True)

    fits = {'normals': normals, 'curve_full': curve_full, 'curve_gram': curve_gram, 'lut_full': lut_full,
            'lut_gram': lut_gram}
    v9 = {v: score(data[v], [np.zeros_like(f['y']) for f in data[v]]) for v in videos}
    cut = OUTLIER * float(np.median(list(v9.values())))
    outliers = [v for v in videos if v9[v] > cut]
    print(f'outlier rule: v9 error > {OUTLIER} x median = {cut:.4f}: {outliers}', flush=True)
    print('==== all uploads', flush=True)
    everything = analyse(videos, data, info, fits, True)
    print('==== without outliers (excluded from training and scoring)', flush=True)
    kept = analyse([v for v in videos if v not in outliers], data, info, fits, False)
    json.dump({
        'version': 'v10-knobs-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'units': 'mean |log2 luminance|',
        'heldOut': 'LOUO for directions/clusters/channel means; knob values or preset choice fitted on even frames, '
                   'scored on odd frames, and swapped',
        'outlierRule': f'v9 per-upload error > {OUTLIER} x median ({cut:.4f})', 'outliers': outliers,
        'v9PerUpload': v9, 'all': everything, 'withoutOutliers': kept}, open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
