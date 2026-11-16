"""v9 research, experiments 1 and 2 (Tune only, cached frames only; nothing is decoded).

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/, 9 frames per Tune upload, 256x144 R'G'B' 16-bit, both
renditions); a frame pair whose luma planes correlate below 0.9 is dropped, as in fit_youtube_trim.py. Frames with an
even index form half A, odd ones half B.

Experiment 1, forward: is YouTube's HLG->SDR conversion one static function?
- A trilinear 3D LUT from HLG R'G'B' to SDR R'G'B' (form-free up to its knot spacing).
- Per upload, on its B frames, where its A frames cover the HLG cube: RMS error in 8-bit SDR levels of
  (own) a LUT fitted on the upload's own A frames, (louo) a LUT fitted on every other upload, and (channel) a LUT
  fitted on the other uploads of its channel when the channel has at least 3.
- gap = louo / own - 1: near 0 when the conversion is static, large when this upload's conversion differs.

Static inverse ceiling (advisor row): a 3D LUT from SDR R'G'B' to the trim fit's luminance and chroma residuals,
fitted leave-one-upload-out, scored in the ceiling check's units (mean |log2|, code luma > 0.03, pooled median level
removed) against trim v1 on the same pixels. trim v1 was fitted on Tune, so it is in-sample here; the LUT is not.

Experiment 2, honest per-upload ceiling: per upload, fit on A, score on B (level from A):
- grid33x9 (the ceiling check's per-upload form), grid5x2 (a low-order curve), and trim v1 for reference
  (pooled level and per-upload level).

Usage: python3 -I forward_check.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as fit  # noqa: E402

AGGREGATE_BINS = 64
COVERAGE_BINS, COVERAGE_MIN = 8, 5
FORWARD_KNOTS, INVERSE_KNOTS, OWN_INVERSE_KNOTS = 17, 17, 9
RIDGE, SMOOTH = 1.0, 10.0
TOTAL_WEIGHT = 100_000.0
CODE_LUMA_FLOOR = 0.03
_penalties = {}


def aggregate(x, y, bins=AGGREGATE_BINS):
    """Pixels -> (centroid inputs, mean targets, counts) per occupied cell of a bins^3 grid over the input cube."""
    x, y = np.asarray(x, float), np.asarray(y, float).reshape(len(x), -1)
    q = np.minimum((np.clip(x, 0, 1) * bins).astype(int), bins - 1)
    key = (q[:, 0] * bins + q[:, 1]) * bins + q[:, 2]
    _, inverse, counts = np.unique(key, return_inverse=True, return_counts=True)
    mean = lambda column: np.bincount(inverse, weights=column) / counts
    return (np.column_stack([mean(x[:, c]) for c in range(3)]),
            np.column_stack([mean(y[:, c]) for c in range(y.shape[1])]), counts)


def _corners(x, n):
    p = np.clip(x, 0, 1) * (n - 1)
    i = np.minimum(p.astype(int), n - 2)
    t = p - i
    index, weight = [], []
    for dx in (0, 1):
        for dy in (0, 1):
            for dz in (0, 1):
                index.append(((i[:, 0] + dx) * n + i[:, 1] + dy) * n + i[:, 2] + dz)
                weight.append((t[:, 0] if dx else 1 - t[:, 0]) * (t[:, 1] if dy else 1 - t[:, 1]) *
                              (t[:, 2] if dz else 1 - t[:, 2]))
    return np.stack(index, 1), np.stack(weight, 1)


def equations(x, y, n):
    """Normal equations of one group of pixels, its total weight normalised to TOTAL_WEIGHT."""
    centers, targets, counts = aggregate(x, y)
    weight = counts * (TOTAL_WEIGHT / counts.sum())
    index, w = _corners(centers, n)
    k = n ** 3
    ata = np.bincount((index[:, :, None] * k + index[:, None, :]).ravel(),
                      weights=(w[:, :, None] * w[:, None, :] * weight[:, None, None]).ravel(),
                      minlength=k * k).reshape(k, k)
    atb = np.column_stack([np.bincount(index.ravel(), weights=(w * (weight * targets[:, c])[:, None]).ravel(),
                                       minlength=k) for c in range(targets.shape[1])])
    return ata, atb


def _penalty(n):
    """Ridge plus squared second differences along each axis of the n^3 grid."""
    if n not in _penalties:
        k = n ** 3
        p = RIDGE * np.eye(k)
        g = np.arange(k).reshape(n, n, n)
        for axis in range(3):
            a, b, c = (np.take(g, range(s, n - 2 + s), axis=axis).ravel() for s in range(3))
            for i1, c1 in ((a, 1), (b, -2), (c, 1)):
                for i2, c2 in ((a, 1), (b, -2), (c, 1)):
                    np.add.at(p, (i1, i2), SMOOTH * c1 * c2)
        _penalties[n] = p
    return _penalties[n]


def solve(ata, atb, n):
    return (n, np.linalg.solve(ata + _penalty(n), atb))


def fit_lut(x, y, weight_unused, n):
    return solve(*equations(x, y, n), n)


def apply_lut(lut, x):
    n, values = lut
    index, w = _corners(np.asarray(x, float), n)
    return np.einsum('pk,pkc->pc', w, values[index])


def _flat(frames, parity=None):
    chosen = [f for f in frames if parity is None or f[0] % 2 == parity]
    if not chosen:
        return np.zeros((0, 3)), np.zeros((0, 3))
    return (np.vstack([f[1].reshape(-1, 3) for f in chosen]), np.vstack([f[2].reshape(-1, 3) for f in chosen]))


def _coverage(hlg_a, hlg_b):
    q = lambda v: np.minimum((np.clip(v, 0, 1) * COVERAGE_BINS).astype(int), COVERAGE_BINS - 1)
    key = lambda v: (q(v)[:, 0] * COVERAGE_BINS + q(v)[:, 1]) * COVERAGE_BINS + q(v)[:, 2]
    counts = np.bincount(key(hlg_a), minlength=COVERAGE_BINS ** 3)
    return counts[key(hlg_b)] >= COVERAGE_MIN


def forward_rows(data, channels, n=FORWARD_KNOTS):
    """data: upload -> [(frame index, SDR R'G'B' (..., 3), HLG R'G'B' (..., 3))]."""
    eq = {}
    for video, frames in data.items():
        sdr, hlg = _flat(frames)
        eq[video] = equations(hlg, sdr, n)
    total = (sum(e[0] for e in eq.values()), sum(e[1] for e in eq.values()))
    rows = []
    for video, frames in data.items():
        sdr_a, hlg_a = _flat(frames, 0)
        sdr_b, hlg_b = _flat(frames, 1)
        if not len(hlg_a) or not len(hlg_b):
            continue
        covered = _coverage(hlg_a, hlg_b)
        sdr_b, hlg_b = sdr_b[covered], hlg_b[covered]
        rms = lambda lut: float(np.sqrt(np.mean((apply_lut(lut, hlg_b) - sdr_b) ** 2)) * 255)
        louo = solve(total[0] - eq[video][0], total[1] - eq[video][1], n)
        own = fit_lut(hlg_a, sdr_a, None, n)
        row = {'video': video, 'channel': channels[video], 'coveredShare': float(covered.mean()),
               'own': rms(own), 'louo': rms(louo),
               'louoBias': [float(b) for b in (apply_lut(louo, hlg_b) - sdr_b).mean(0) * 255]}
        row['gap'] = row['louo'] / row['own'] - 1
        mates = [v for v in data if v != video and channels[v] == channels[video]]
        if len(mates) >= 2:
            row['channel_louo'] = rms(solve(sum(eq[v][0] for v in mates), sum(eq[v][1] for v in mates), n))
        rows.append(row)
    return rows


# --- ceiling units -------------------------------------------------------------------------------------------------

def frame_rows(sdr_signal, hdr_signal):
    """fit_youtube_trim._samples for one frame pair, plus the SDR R'G'B': columns [code luma, saturation, log2 luminance
    residual, chroma ok, log2 chroma residual, R', G', B']."""
    predicted = fit.decode_v2(sdr_signal) @ fit.M709_2020.T
    reference = fit.master(hdr_signal)
    yp, ym = predicted @ fit.L2020, reference @ fit.L2020
    x, s = fit.code_luma(sdr_signal), fit.saturation(sdr_signal)
    keep = (ym > 0.5 / 1000) & (yp > 0) & (x > 0.02)
    cp = 1 - predicted.min(-1) / np.maximum(yp, 1e-12)
    cm = 1 - reference.min(-1) / np.maximum(ym, 1e-12)
    ok = keep & (cp > 0.02) & (cm > 0.02)
    return np.column_stack([x[keep], s[keep], np.log2(ym[keep] / yp[keep]), ok[keep],
                            np.log2(np.maximum(cm[keep], 1e-6) / np.maximum(cp[keep], 1e-6)), sdr_signal[keep]])


def _score(rows, lum_residual, chroma_residual, level):
    """Mean over uploads of mean |luminance residual - level| (code luma > floor) and mean |chroma residual| (ok)."""
    lum, chroma = [], []
    for video, r in rows.items():
        use = r[:, 0] > CODE_LUMA_FLOOR
        lum.append(float(np.mean(np.abs(lum_residual[video][use] - level[video]))))
        ok = use & (r[:, 3] > 0.5)
        chroma.append(float(np.mean(np.abs(chroma_residual[video][ok]))) if ok.any() else 0.0)
    return {'luminance': float(np.mean(lum)), 'chroma': float(np.mean(chroma))}


def _targets(r):
    return np.column_stack([np.clip(r[:, 2], -1.5, 1.5), np.where(r[:, 3] > 0.5, np.clip(r[:, 4], -1.5, 1.5), 0)])


def _pooled_level(residual):
    level = float(np.median(np.concatenate(list(residual.values()))))
    return {v: level for v in residual}


def inverse_ceiling(rows, trim_luminance, trim_chroma, n=INVERSE_KNOTS):
    """Static pointwise ceiling (LOUO 3D LUT on SDR R'G'B') against trim v1, same pixels, pooled level."""
    eq = {v: equations(r[:, 5:8], _targets(r), n) for v, r in rows.items()}
    total = (sum(e[0] for e in eq.values()), sum(e[1] for e in eq.values()))
    lut_lum, lut_chr, trim_lum, trim_chr = {}, {}, {}, {}
    for v, r in rows.items():
        p = apply_lut(solve(total[0] - eq[v][0], total[1] - eq[v][1], n), r[:, 5:8])
        lut_lum[v], lut_chr[v] = r[:, 2] - p[:, 0], r[:, 4] - p[:, 1]
        trim_lum[v] = r[:, 2] - fit.apply_grid(trim_luminance, r[:, 0], r[:, 1])
        trim_chr[v] = r[:, 4] - fit.apply_grid(trim_chroma, r[:, 0], r[:, 1])
    return {'trim-v1 (in-sample)': _score(rows, trim_lum, trim_chr, _pooled_level(trim_lum)),
            f'lut{n}-louo': _score(rows, lut_lum, lut_chr, _pooled_level(lut_lum))}


def _grid_fit(r, nx, ns):
    weight = np.full(len(r), fit.UPLOAD_WEIGHT / max(len(r), 1))
    lum = fit._solve(*fit._normal_equations(r[:, 0], r[:, 1], np.clip(r[:, 2], -1.5, 1.5), weight, nx=nx, ns=ns),
                     RIDGE, SMOOTH, nx=nx, ns=ns)
    ok = r[:, 3] > 0.5
    chroma = fit._solve(*fit._normal_equations(r[ok, 0], r[ok, 1], np.clip(r[ok, 4], -1.5, 1.5),
                                               np.full(ok.sum(), fit.UPLOAD_WEIGHT / max(ok.sum(), 1)), nx=nx, ns=ns),
                        RIDGE, SMOOTH, nx=nx, ns=ns)
    return lum, chroma


def honest_per_upload(rows_a, rows_b, trim_luminance, trim_chroma):
    """Fit on A, score on B; levels from A."""
    videos = [v for v in rows_b if v in rows_a and len(rows_a[v]) and len(rows_b[v])]
    a, b = {v: rows_a[v] for v in videos}, {v: rows_b[v] for v in videos}
    out = {}
    trim = lambda r, g: r[:, 2] - fit.apply_grid(trim_luminance, r[:, 0], r[:, 1])
    trim_b = {v: trim(b[v], None) for v in videos}
    trim_chr_b = {v: b[v][:, 4] - fit.apply_grid(trim_chroma, b[v][:, 0], b[v][:, 1]) for v in videos}
    pooled_a = float(np.median(np.concatenate([trim(a[v], None) for v in videos])))
    out['trim-v1, pooled level'] = _score(b, trim_b, trim_chr_b, {v: pooled_a for v in videos})
    out['trim-v1, per-upload level'] = _score(b, trim_b, trim_chr_b,
                                              {v: float(np.median(trim(a[v], None))) for v in videos})
    for name, nx, ns in (('grid33x9 own', 33, 9), ('grid5x2 own', 5, 2)):
        lum_b, chr_b, level = {}, {}, {}
        for v in videos:
            gl, gc = _grid_fit(a[v], nx, ns)
            level[v] = float(np.median(a[v][:, 2] - fit.apply_grid(gl, a[v][:, 0], a[v][:, 1])))
            lum_b[v] = b[v][:, 2] - fit.apply_grid(gl, b[v][:, 0], b[v][:, 1])
            chr_b[v] = b[v][:, 4] - fit.apply_grid(gc, b[v][:, 0], b[v][:, 1])
        out[name] = _score(b, lum_b, chr_b, level)
    lum_b, chr_b, level = {}, {}, {}
    for v in videos:
        lut = fit_lut(a[v][:, 5:8], _targets(a[v]), None, OWN_INVERSE_KNOTS)
        pa, pb = apply_lut(lut, a[v][:, 5:8]), apply_lut(lut, b[v][:, 5:8])
        level[v] = float(np.median(a[v][:, 2] - pa[:, 0]))
        lum_b[v], chr_b[v] = b[v][:, 2] - pb[:, 0], b[v][:, 4] - pb[:, 1]
    out[f'lut{OWN_INVERSE_KNOTS} own'] = _score(b, lum_b, chr_b, level)
    return out


# --- data ----------------------------------------------------------------------------------------------------------

def load(root):
    sys.path.insert(0, f'{root}/dataset/acquisition/youtube-4k-v2')
    import cut_windows
    table = cut_windows.split_table()
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v2/manifest.json'))
    channels = {p['video']: p.get('uploader', '?') for p in manifest['pairs']}
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data = {}
    for video in sorted(v for v, split in table.items() if split == 'tune'):
        frames = []
        for index in range(len(fit.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ fit.L709).ravel(), (hdr @ fit.L2020).ravel())[0, 1] < 0.9:
                continue
            frames.append((index, sdr, hdr))
        if frames:
            data[video] = frames
    return data, channels


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/forward-check-v1.json'
    data, channels = load(root)
    trim = json.load(open(f'{root}/dataset/analysis/youtube-hlg-trim-v1.json'))
    trim_lum, trim_chr = np.array(trim['luminanceGrid']), np.array(trim['chromaGrid'])
    print(f'{len(data)} Tune uploads, {sum(len(f) for f in data.values())} frame pairs', flush=True)

    forward = forward_rows(data, channels)
    gaps = np.array([r['gap'] for r in forward])
    print('experiment 1 (forward, 8-bit SDR levels on held-out frames):')
    for r in forward:
        extra = f"  channel {r['channel_louo']:.2f}" if 'channel_louo' in r else ''
        print(f"  {r['video']} {r['channel'][:14]:14s} own {r['own']:.2f}  louo {r['louo']:.2f}  gap {r['gap']:+.2f}"
              f"  covered {r['coveredShare']:.2f}{extra}")
    print(f'  median gap {np.median(gaps):+.3f}, max {gaps.max():+.3f}', flush=True)

    rows = {v: [(i, frame_rows(s, h)) for i, s, h in f] for v, f in data.items()}
    all_rows = {v: np.vstack([r for _, r in f]) for v, f in rows.items()}
    half = lambda p: {v: np.vstack([r for i, r in f if i % 2 == p] or [np.zeros((0, 8))]) for v, f in rows.items()}
    inverse = inverse_ceiling(all_rows, trim_lum, trim_chr)
    print('static inverse ceiling (ceiling units, pooled level):')
    for name, s in inverse.items():
        print(f"  {name:28s} luminance {s['luminance']:.4f}  chroma {s['chroma']:.4f}")
    honest = honest_per_upload(half(0), half(1), trim_lum, trim_chr)
    print('experiment 2 (fit on even frames, score on odd frames):')
    for name, s in honest.items():
        print(f"  {name:28s} luminance {s['luminance']:.4f}  chroma {s['chroma']:.4f}")
    json.dump({'version': 'forward-check-v1', 'split': 'tune', 'uploads': sorted(data), 'forward': forward,
               'forwardMedianGap': float(np.median(gaps)), 'inverseCeiling': inverse, 'honestPerUpload': honest,
               'knots': {'forward': FORWARD_KNOTS, 'inverse': INVERSE_KNOTS, 'ownInverse': OWN_INVERSE_KNOTS},
               'ridge': RIDGE, 'smooth': SMOOTH}, open(output, 'w'), indent=2)


if __name__ == '__main__':
    main()
