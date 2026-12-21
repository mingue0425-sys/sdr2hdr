"""Scene-adaptive ceiling (v10 research, Tune only, cached frames only; nothing is decoded).

spatial_ceiling.py found that most of what calibrated-v9-youtube's static LUT leaves is per-video (a pointwise map fitted
to each upload removes 20% of it, held out), not spatial. Question here: can that per-video correction be predicted from
the SDR picture alone, as a player would have to?

Correction form (on top of v9, in the LUT fit's units, log2 luminance): a curve over SDR code luma, 6 hat knots, plus
the same curve times saturation: 12 coefficients per frame. v9's pooled level is removed first, so the curve also
carries any brightness offset.

Rows (mean |residual| per upload, then mean over uploads, as in spatial_ceiling.py):
- v9: nothing added.
- oracle per frame (in-sample): each frame's own coefficients. The bound for this form.
- oracle per upload (held-out): coefficients fitted on the upload's even frames, scored on its odd frames, and back.
- predicted per frame / per upload (held-out, leave one upload out): ridge regression from SDR statistics to the
  coefficients, trained on the other 31 uploads; the ridge strength is chosen by an inner leave-one-upload-out loop on
  those 31 only. "per upload" averages the statistics and the coefficients over the upload's frames (what a player
  could do by accumulating statistics over time).
- shrunk mean (held-out): the other uploads' mean coefficients, i.e. a refit of the static correction (no features):
  separates "the features help" from "the static map could still move".
Coefficients are least-absolute-error fits (IRLS), the score's own loss. The ridge penalises the intercept too, so its
strongest setting is v9 itself: a predictor can only move away from v9 where the inner loop finds that it helps.

SDR statistics per frame: share of pixels in 8 code-luma bins, code-luma mean and 10/50/90/99th percentiles, clipped
share (largest channel >= 0.98), mean saturation and share above 0.5, mean of log2 code luma. Standardised on the
training uploads.

Usage: python3 -I scene_adaptive_ceiling.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import spatial_ceiling as sc  # noqa: E402

KNOTS = 6
OWN_RIDGE = 1e-3
RIDGES = (1.0, 10.0, 100.0, 1000.0, 1e4, 1e5, 1e7)
IRLS_STEPS, IRLS_FLOOR = 8, 0.01


def basis(frame):
    """(pixels, 12) design of the masked pixels: luma hats, and luma hats x saturation."""
    m = frame['mask']
    x = frame['x'][m]
    s = trim.saturation(frame['rgb'])[m]
    position = np.clip(x, 0, 1) * (KNOTS - 1)
    index = np.minimum(position.astype(int), KNOTS - 2)
    t = position - index
    hats = np.zeros((x.size, KNOTS))
    hats[np.arange(x.size), index] = 1 - t
    hats[np.arange(x.size), index + 1] = t
    return np.hstack([hats, hats * s[:, None]])


def statistics(frame):
    x, rgb = frame['x'].ravel(), frame['rgb'].reshape(-1, 3)
    s = trim.saturation(rgb)
    histogram = np.histogram(x, bins=8, range=(0, 1))[0] / x.size
    return np.concatenate([histogram, [x.mean(), *np.percentile(x, [10, 50, 90, 99]),
                                       float((rgb.max(-1) >= sc.CLIPPED).mean()), s.mean(), float((s > 0.5).mean()),
                                       float(np.mean(np.log2(np.maximum(x, 1 / 255))))]])


def own_coefficients(design, target):
    """Least-absolute-error coefficients (IRLS, small ridge), the score's own loss, plus the IRLS normal equations."""
    weight = np.ones_like(target)
    for _ in range(IRLS_STEPS):
        ata = (design * weight[:, None]).T @ design / weight.sum()
        atb = (design * weight[:, None]).T @ target / weight.sum()
        coefficients = np.linalg.solve(ata + OWN_RIDGE * np.eye(ata.shape[0]), atb)
        weight = 1 / np.maximum(np.abs(target - design @ coefficients), IRLS_FLOOR)
    return coefficients, (ata, atb)


def ridge_fit(features, targets, strength):
    """Ridge with the intercept penalised too: strong ridge shrinks to no correction (v9), not to a mean."""
    mean, scale = features.mean(0), features.std(0) + 1e-9
    z = (features - mean) / scale
    z1 = np.hstack([np.ones((len(z), 1)), z])
    penalty = strength * np.eye(z1.shape[1])
    beta = np.linalg.solve(z1.T @ z1 + penalty, z1.T @ targets)
    return lambda f: np.hstack([np.ones((len(f), 1)), (f - mean) / scale]) @ beta


def weighted_error(normal, coefficients, target_sq_mean):
    """Mean squared residual of a frame from its normal equations (used only to rank ridge strengths)."""
    ata, atb = normal
    return float(target_sq_mean - 2 * coefficients @ atb + coefficients @ ata @ coefficients)


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/scene-adaptive-ceiling-v1.json'
    record = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    data = sc.load(root, record)
    level = sc.pooled_level(data, 'v9')
    print(f'{len(data)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)

    frames = {}       # video -> list of (design, target, own coefficients, normal, mean target^2, statistics)
    for video, items in data.items():
        frames[video] = []
        for f in items:
            design, target = basis(f), (f['v9'] - level)[f['mask']]
            coefficients, normal = own_coefficients(design, target)
            frames[video].append({'design': design, 'target': target, 'own': coefficients, 'normal': normal,
                                  'sq': float(np.mean(target ** 2)), 'stats': statistics(f), 'index': f['index']})
    videos = sorted(frames)

    def score(video, coefficient_of):
        items = frames[video]
        return float(np.mean(np.concatenate([np.abs(it['target'] - it['design'] @ coefficient_of(it)) for it in items])))

    def train(train_videos, per_upload, strength):
        if per_upload:
            f = np.array([np.mean([it['stats'] for it in frames[v]], 0) for v in train_videos])
            y = np.array([np.mean([it['own'] for it in frames[v]], 0) for v in train_videos])
        else:
            f = np.array([it['stats'] for v in train_videos for it in frames[v]])
            y = np.array([it['own'] for v in train_videos for it in frames[v]])
        return ridge_fit(f, y, strength)

    def predict(model, video, per_upload):
        if per_upload:
            c = model(np.mean([it['stats'] for it in frames[video]], 0)[None])[0]
            return lambda it: c
        return lambda it: model(it['stats'][None])[0]

    def inner_strength(train_videos, per_upload):
        """Ridge strength by leave-one-upload-out over the training uploads only, on the score itself."""
        best, best_error = None, np.inf
        for strength in RIDGES:
            errors = []
            for v in train_videos:
                model = train([u for u in train_videos if u != v], per_upload, strength)
                errors.append(score(v, predict(model, v, per_upload)))
            if np.mean(errors) < best_error:
                best, best_error = strength, float(np.mean(errors))
        return best

    rows = {name: [] for name in ['v9', 'oracle per frame (in-sample)', 'oracle per upload (held-out)',
                                  'shrunk mean (held-out)', 'predicted per frame (held-out)',
                                  'predicted per upload (held-out)']}
    chosen = {'per frame': [], 'per upload': []}
    for video in videos:
        items = frames[video]
        others = [v for v in videos if v != video]
        rows['v9'].append(score(video, lambda it: np.zeros(2 * KNOTS)))
        rows['oracle per frame (in-sample)'].append(score(video, lambda it: it['own']))
        halves = [[it for it in items if it['index'] % 2 == p] for p in (0, 1)]
        if all(halves):
            pooled = {}
            for fit_half, score_half in ((halves[0], halves[1]), (halves[1], halves[0])):
                ata = sum(it['normal'][0] for it in fit_half)
                atb = sum(it['normal'][1] for it in fit_half)
                c = np.linalg.solve(ata + OWN_RIDGE * np.eye(ata.shape[0]), atb)
                for it in score_half:
                    pooled[id(it)] = c
            rows['oracle per upload (held-out)'].append(score(video, lambda it: pooled[id(it)]))
        mean_coefficients = np.mean([it['own'] for v in others for it in frames[v]], 0)
        rows['shrunk mean (held-out)'].append(score(video, lambda it: mean_coefficients))
        for per_upload, name, key in ((False, 'predicted per frame (held-out)', 'per frame'),
                                      (True, 'predicted per upload (held-out)', 'per upload')):
            strength = inner_strength(others, per_upload)
            chosen[key].append(strength)
            rows[name].append(score(video, predict(train(others, per_upload, strength), video, per_upload)))
        print(f'  {video}: v9 {rows["v9"][-1]:.4f}  predicted/frame {rows["predicted per frame (held-out)"][-1]:.4f}'
              f'  predicted/upload {rows["predicted per upload (held-out)"][-1]:.4f}', flush=True)

    summary = {name: float(np.mean(v)) for name, v in rows.items() if v}
    base = summary['v9']
    print('mean |log2 luminance| (per upload, then mean over uploads); share of v9 error removed:')
    for name, value in summary.items():
        print(f'  {name:36s} {value:.4f}  {1 - value / base:+.1%}')
    for key in chosen:
        print(f'  ridge chosen ({key}):', {s: chosen[key].count(s) for s in RIDGES if chosen[key].count(s)})
    better = {name: int(sum(a < b for a, b in zip(rows[name], rows['v9'])))
              for name in ('predicted per frame (held-out)', 'predicted per upload (held-out)')}
    print('  uploads improved on v9:', better, f'of {len(videos)}')
    json.dump({'version': 'scene-adaptive-ceiling-v1', 'split': 'tune',
               'manifest': 'data_video/youtube-4k-v3/manifest.json', 'uploads': len(videos),
               'units': 'mean |log2 luminance|', 'rows': summary, 'perUpload': rows, 'uploadsImproved': better,
               'ridgeChosen': chosen, 'videos': videos}, open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
