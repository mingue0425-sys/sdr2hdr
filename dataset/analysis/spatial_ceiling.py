"""Spatial ceiling (v10 research, Tune only, cached frames only; nothing is decoded).

Question: of the luminance error calibrated-v9-youtube's static LUT leaves against the HDR master, how much could any
per-pixel mapping remove, and how much needs spatial context (what a U-Net / HDRNet-style model would add)?

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 per Tune upload of youtube-4k-v3, 256x144 R'G'B'
16-bit (area-downscaled from 4K: one pixel is 15x15 at 4K, so detail finer than that is not seen here). A pair whose
luma planes correlate below 0.9 is dropped, as in the fits.

Units (the LUT fit's): t = log2(master luminance / youtube-hlg-v2 decoded luminance) per pixel, code luma > 0.03 and
master above 0.5 nits. Error = mean |residual|, per upload (frames pooled), then mean over uploads.

Rows, each a residual:
- decode: t, pooled median level removed.
- v9: t - 0.95 x youtube-hlg-lut-v1 luminance (in-sample: the table was fitted on these uploads), pooled level removed.
- per-upload / per-frame level: only a constant brightness offset per upload (held out, even/odd frames) or per
  frame (in-sample): how much of the rest is just how bright each master is graded.
- per-upload pointwise (held-out): a 9^3 LUT on SDR R'G'B' fitted to v9's residual on the upload's even frames, scored
  on its odd frames and vice versa. What a mapping adapted to each video could reach.
- per-frame pointwise (in-sample): the same LUT fitted on each frame itself. A bound for any scene-adaptive pointwise
  mapping; what is left is spatial (or noise).
- local oracle sigma s: the per-frame residual minus its masked Gaussian blur (s pixels here, 15s at 4K). A perfect
  smooth local correction at that scale removes the blurred part; the rest is finer structure plus encoding noise and
  misregistration between the two renditions, which no model can predict, so it is an upper bound for a CNN.
- context model (held-out, leave one upload out): ridge regression of v9's residual on features of the SDR
  neighbourhood (own code luma basis x [1, blurred luma differences at 3 scales, local clipped share]). A small,
  honest stand-in for a learned local model.

Clipped highlights: pixels whose largest SDR channel is >= 0.98. Their share of pixels, their share of v9's error,
and the within-frame spread of t inside them (all of them share one SDR code region, so a pointwise map cannot
separate them; that spread is what a CNN would have to fill in).

Usage: python3 -I spatial_ceiling.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402

TONE = 0.95
OWN_KNOTS = 9
SIGMAS = (1, 2, 4, 8)
CONTEXT_SIGMAS = (1, 3, 8)
CLIPPED = 0.98
LUMA_BASIS = 6
CONTEXT_RIDGE = 10.0


def blur(values, mask, sigma):
    """Masked, normalised separable Gaussian blur of a 2-D map."""
    radius = int(3 * sigma)
    k = np.exp(-0.5 * (np.arange(-radius, radius + 1) / sigma) ** 2)
    k /= k.sum()

    def separable(a):
        a = np.apply_along_axis(lambda row: np.convolve(row, k, mode='same'), 1, a)
        return np.apply_along_axis(lambda col: np.convolve(col, k, mode='same'), 0, a)
    weight = separable(mask.astype(float))
    return separable(np.where(mask, values, 0.0)) / np.maximum(weight, 1e-9)


def frame_maps(sdr, hdr, record):
    """Per-pixel maps of one frame pair: t, v9's correction, mask, code luma, clipped."""
    predicted = trim.decode_v2(sdr) @ trim.M709_2020.T
    reference = trim.master(hdr)
    yp, ym = predicted @ trim.L2020, reference @ trim.L2020
    x = trim.code_luma(sdr)
    mask = (ym > 0.5 / 1000) & (yp > 0) & (x > fc.CODE_LUMA_FLOOR)
    t = np.where(mask, np.log2(np.maximum(ym, 1e-12) / np.maximum(yp, 1e-12)), 0.0)
    index, w = fc._corners(sdr.reshape(-1, 3), record['knots'])
    lut = np.einsum('pk,pk->p', w, np.asarray(record['luminance'], float)[index]).reshape(x.shape)
    return {'t': t, 'v9': t - TONE * lut, 'mask': mask, 'x': x, 'rgb': sdr, 'clipped': sdr.max(-1) >= CLIPPED}


def load(root, record):
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    uploads = sorted({p['video'] for p in manifest['pairs'] if p['split'] == 'tune'})
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data, missing = {}, []
    for video in uploads:
        frames = []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] >= 0.9:
                frames.append(dict(frame_maps(sdr, hdr, record), index=index))
        if frames:
            data[video] = frames
        else:
            missing.append(video)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data


def pooled_level(data, key):
    return float(np.median(np.concatenate([f[key][f['mask']] for frames in data.values() for f in frames])))


def mean_abs(frames, residuals):
    """Mean |residual| over an upload's masked pixels (frames pooled)."""
    return float(np.mean(np.concatenate([np.abs(r[f['mask']]) for f, r in zip(frames, residuals)])))


def pointwise_fit(frames, residuals):
    rgb = np.concatenate([f['rgb'][f['mask']] for f in frames])
    y = np.concatenate([r[f['mask']] for f, r in zip(frames, residuals)])
    return fc.fit_lut(rgb, y[:, None], None, OWN_KNOTS)


def pointwise_apply(lut, frame):
    return fc.apply_lut(lut, frame['rgb'].reshape(-1, 3))[:, 0].reshape(frame['x'].shape)


def luma_basis(x):
    """Hat functions over code luma (LUMA_BASIS knots)."""
    position = np.clip(x, 0, 1) * (LUMA_BASIS - 1)
    index = np.minimum(position.astype(int), LUMA_BASIS - 2)
    t = position - index
    basis = np.zeros(x.shape + (LUMA_BASIS,))
    np.put_along_axis(basis, index[..., None], (1 - t)[..., None], -1)
    np.put_along_axis(basis, (index + 1)[..., None], t[..., None], -1)
    return basis


def context_features(frame):
    """Per masked pixel: luma basis x [1, blurred-luma differences, local clipped share]."""
    x, ones = frame['x'], np.ones_like(frame['x'], bool)
    columns = [np.ones_like(x)] + [blur(x, ones, s) - x for s in CONTEXT_SIGMAS]
    columns.append(blur(frame['clipped'].astype(float), ones, 3))
    context = np.stack(columns, -1)
    features = (luma_basis(x)[..., :, None] * context[..., None, :]).reshape(x.shape + (-1,))
    return features[frame['mask']]


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/spatial-ceiling-v1.json'
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    data = load(root, record)
    print(f'{len(data)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)
    level_t, level_v9 = pooled_level(data, 't'), pooled_level(data, 'v9')

    rows = {name: [] for name in ['decode', 'v9', 'per-upload level (held-out)', 'per-upload pointwise (held-out)',
                                  'per-frame level (in-sample)', 'per-frame pointwise (in-sample)']
            + [f'local oracle sigma {s} ({15 * s}px at 4K)' for s in SIGMAS] + ['context model (held-out, LOUO)']}
    clipped_share, clipped_error_share, clipped_spread, clipped_v9 = [], [], [], []
    per_frame_residuals = {}
    for video, frames in data.items():
        rows['decode'].append(mean_abs(frames, [f['t'] - level_t for f in frames]))
        v9 = [f['v9'] - level_v9 for f in frames]
        rows['v9'].append(mean_abs(frames, v9))
        halves = [[i for i, f in enumerate(frames) if f['index'] % 2 == parity] for parity in (0, 1)]
        held = [None] * len(frames)
        if all(halves):
            for fit_half, score_half in ((halves[0], halves[1]), (halves[1], halves[0])):
                lut = pointwise_fit([frames[i] for i in fit_half], [v9[i] for i in fit_half])
                for i in score_half:
                    held[i] = v9[i] - pointwise_apply(lut, frames[i])
            rows['per-upload pointwise (held-out)'].append(mean_abs(frames, held))
            shifted = [None] * len(frames)
            for fit_half, score_half in ((halves[0], halves[1]), (halves[1], halves[0])):
                level = float(np.median(np.concatenate([v9[i][frames[i]['mask']] for i in fit_half])))
                for i in score_half:
                    shifted[i] = v9[i] - level
            rows['per-upload level (held-out)'].append(mean_abs(frames, shifted))
        rows['per-frame level (in-sample)'].append(
            mean_abs(frames, [r - np.median(r[f['mask']]) for f, r in zip(frames, v9)]))
        own = [v9[i] - pointwise_apply(pointwise_fit([f], [v9[i]]), f) for i, f in enumerate(frames)]
        per_frame_residuals[video] = own
        rows['per-frame pointwise (in-sample)'].append(mean_abs(frames, own))
        for s in SIGMAS:
            rows[f'local oracle sigma {s} ({15 * s}px at 4K)'].append(
                mean_abs(frames, [r - blur(r, f['mask'], s) for f, r in zip(frames, own)]))
        m = np.concatenate([f['mask'].ravel() for f in frames])
        c = np.concatenate([f['clipped'].ravel() for f in frames])[m]
        e = np.concatenate([np.abs(r).ravel() for r in v9])[m]
        clipped_share.append(float(c.mean()))
        clipped_error_share.append(float(e[c].sum() / e.sum()) if c.any() else 0.0)
        if c.any():
            clipped_v9.append(float(e[c].mean()))
            spreads = [float(np.std(f['t'][f['mask'] & f['clipped']])) for f in frames if (f['mask'] & f['clipped']).sum() > 20]
            if spreads:
                clipped_spread.append(float(np.mean(spreads)))

    # Context model, leave one upload out (normal equations per upload).
    eq = {}
    for video, frames in data.items():
        a = np.concatenate([context_features(f) for f in frames])
        y = np.concatenate([(f['v9'] - level_v9)[f['mask']] for f in frames])
        w = 1.0 / len(y)                                      # every upload the same total weight
        eq[video] = (w * a.T @ a, w * a.T @ y)
    total = (sum(e[0] for e in eq.values()), sum(e[1] for e in eq.values()))
    for video, frames in data.items():
        k = total[0].shape[0]
        beta = np.linalg.solve(total[0] - eq[video][0] + CONTEXT_RIDGE * 1e-4 * np.eye(k), total[1] - eq[video][1])
        residuals = []
        for f in frames:
            r = np.zeros_like(f['x'])
            r[f['mask']] = (f['v9'] - level_v9)[f['mask']] - context_features(f) @ beta
            residuals.append(r)
        rows['context model (held-out, LOUO)'].append(mean_abs(frames, residuals))

    summary = {name: float(np.mean(v)) for name, v in rows.items() if v}
    base = summary['v9']
    print('mean |log2 luminance| (per upload, then mean over uploads); share of v9 error removed:')
    for name, value in summary.items():
        print(f'  {name:42s} {value:.4f}  {1 - value / base:+.1%}')
    clipped = {'pixelShare': float(np.mean(clipped_share)), 'v9ErrorShare': float(np.mean(clipped_error_share)),
               'v9ErrorInClipped': float(np.mean(clipped_v9)) if clipped_v9 else None,
               'withinFrameSpreadOfTarget': float(np.mean(clipped_spread)) if clipped_spread else None}
    print('clipped highlights (largest SDR channel >= 0.98):', json.dumps({k: round(v, 4) for k, v in clipped.items() if v is not None}))
    json.dump({'version': 'spatial-ceiling-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
               'uploads': len(data), 'framePairs': sum(len(f) for f in data.values()), 'units': 'mean |log2 luminance|',
               'rows': summary, 'perUpload': {k: v for k, v in rows.items()}, 'clipped': clipped},
              open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
