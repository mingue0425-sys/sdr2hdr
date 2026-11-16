"""Fits the YouTube decode trim (youtube-hlg-trim-v1): two 13x3 grids over SDR code luma and saturation that correct
the youtube-hlg-v2 decode toward the HDR rendition of the same upload.

- luminanceGrid: log2 of (master luminance / decoded luminance), clamped to -0.75...0;
- chromaGrid: log2 of (master chroma / decoded chroma), chroma = 1 - min/Y in linear BT.2020, clamped to -1...0.5.

Only Tune uploads of the youtube-4k-v2 split table are read (dataset/acquisition/youtube-4k-v2/cut_windows.py).
Validation and Test are never opened here; sealed IDs are never opened anywhere.

- Frames: 9 per upload at 10%...90% of the duration, each moved to 0.25 s after a multiple of 5 s, the same timestamp
  in both renditions; area-downscaled to 256x144 (144x256 for portrait) R'G'B', 16-bit. Cached under
  .build/tmp/youtube-trim-fit/.
- A frame pair whose two luma planes correlate below 0.9 is dropped.
- Reference: HLG display light at a 1000-nit peak, relative to the peak (compare_youtube_hlg_ootf.py convention).
- Every upload has the same total weight.
- Solve: ridge-regularized bilinear least squares with second-difference smoothing along code luma; cells without
  data shrink to 0 (no correction).
- The fit fails unless trimmed luminance stays monotonic along a ramp at each saturation column and the
  leave-one-upload-out luminance error falls to at most 90% of the uncorrected one.

Design: docs/superpowers/specs/2026-11-13-calibrated-v7-youtube-design.md
Usage: python3 -I fit_youtube_trim.py REPO_ROOT OUTPUT_JSON
"""
import json
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

import numpy as np

KNOTS = np.array([0.00000, 0.12609, 0.20355, 0.28179, 0.35523, 0.42496, 0.49100, 0.55358, 0.61006, 0.66057,
                  0.70648, 0.74818, 0.78920, 0.83003, 0.87738, 0.93165, 1.00000])   # youtube-hlg-curve-v1.json
M709_2020 = np.array([[0.6274040, 0.3292820, 0.0433136], [0.0690970, 0.9195400, 0.0113623],
                      [0.0163916, 0.0880132, 0.8955950]])
L709 = np.array([0.2126, 0.7152, 0.0722])
L2020 = np.array([0.2627, 0.6780, 0.0593])
LUMA_KNOTS, SATURATION_KNOTS, SATURATION_FLOOR = 13, 3, 0.10
LUMINANCE_LIMITS, CHROMA_LIMITS = (-0.75, 0.0), (-1.0, 0.5)
FRACTIONS = (0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9)
UPLOAD_WEIGHT = 100_000.0


def inv_oetf(v):
    v = np.clip(v, 0, 1)
    return np.where(v <= 0.5, v * v / 3, (np.exp((v - 0.55991073) / 0.17883277) + 0.28466892) / 12)


def saturation(signal):
    """(hi - lo) / max(hi, floor) of R'G'B' in 0...1: dark noise reads as near neutral."""
    signal = np.clip(signal, 0, 1)
    hi, lo = signal.max(-1), signal.min(-1)
    return (hi - lo) / np.maximum(hi, SATURATION_FLOOR)


def code_luma(signal):
    return np.clip(np.clip(signal, 0, 1) @ L709, 0, 1)


def decode_v2(signal):
    """The youtube-hlg-v2 decode: BT.709 linear light relative to the HLG peak (HDRColorMath, decode case 7)."""
    e = inv_oetf(np.interp(np.clip(signal, 0, 1), np.linspace(0, 1, KNOTS.size), KNOTS))
    per_channel = e ** 1.2
    current = per_channel @ L709
    target = (e @ L709) ** 1.2
    gain = np.where(current > 0, target / np.maximum(current, 1e-30), 1.0)
    return per_channel * np.asarray(gain)[..., None]


def master(hlg_signal):
    """HLG display light at a 1000-nit peak, relative to the peak, linear BT.2020."""
    e = inv_oetf(hlg_signal)
    return e * (np.maximum(e @ L2020, 0) ** 0.2)[..., None]


def _hat(value, count):
    position = np.clip(value, 0, 1) * (count - 1)
    index = np.minimum(position.astype(int), count - 2)
    t = position - index
    return index, 1 - t, t


def _normal_equations(x, s, target, weight, nx=LUMA_KNOTS, ns=SATURATION_KNOTS):
    ix, a0, a1 = _hat(x, nx)
    js, b0, b1 = _hat(s, ns)
    columns = [ix * ns + js, ix * ns + js + 1, (ix + 1) * ns + js, (ix + 1) * ns + js + 1]
    weights = [a0 * b0, a0 * b1, a1 * b0, a1 * b1]
    n = nx * ns
    ata, atb = np.zeros((n, n)), np.zeros(n)
    for c1, w1 in zip(columns, weights):
        atb += np.bincount(c1, weights=w1 * target * weight, minlength=n)
        for c2, w2 in zip(columns, weights):
            ata += np.bincount(c1 * n + c2, weights=w1 * w2 * weight, minlength=n * n).reshape(n, n)
    return ata, atb


def _solve(ata, atb, ridge, smooth, nx=LUMA_KNOTS, ns=SATURATION_KNOTS):
    n = nx * ns
    penalty = ridge * np.eye(n)
    for j in range(ns):                       # squared second difference along code luma, per saturation column
        for i in range(1, nx - 1):
            row = np.zeros(n)
            row[(i - 1) * ns + j], row[i * ns + j], row[(i + 1) * ns + j] = 1, -2, 1
            penalty += smooth * np.outer(row, row)
    return np.linalg.solve(ata + penalty, atb).reshape(nx, ns)


def fit_grid(x, s, target, weight, ridge=50.0, smooth=200.0):
    """Bilinear (13, 3) grid minimizing the weighted squared error to `target`, shrunk to 0 where data is sparse."""
    ata, atb = _normal_equations(np.asarray(x, float), np.asarray(s, float), np.asarray(target, float),
                                 np.asarray(weight, float))
    return _solve(ata, atb, ridge, smooth)


def apply_grid(grid, x, s):
    nx, ns = grid.shape
    ix, a0, a1 = _hat(np.asarray(x, float), nx)
    js, b0, b1 = _hat(np.asarray(s, float), ns)
    return (grid[ix, js] * a0 * b0 + grid[ix, js + 1] * a0 * b1 +
            grid[ix + 1, js] * a1 * b0 + grid[ix + 1, js + 1] * a1 * b1)


def monotonic(luminance_grid):
    """True when decoded-and-trimmed luminance never falls along a ramp at saturation 0, 0.5 and 1."""
    v = np.linspace(0, 1, 1024)
    for sat in (0.0, 0.5, 1.0):
        signal = np.stack([v, v * (1 - sat), v * (1 - sat)], axis=-1)
        luminance = (decode_v2(signal) @ L709) * 2.0 ** apply_grid(luminance_grid, code_luma(signal), saturation(signal))
        if np.any(np.diff(luminance) < -1e-9):
            return False
    return True


def _finish(luminance, chroma):
    luminance = np.clip(luminance, *LUMINANCE_LIMITS)
    chroma = np.clip(chroma, *CHROMA_LIMITS)
    luminance[0], chroma[0] = luminance[1], chroma[1]
    return luminance, chroma


def _frame(root, cut_windows, video, role, index, seconds, portrait):
    cache = f'{root}/.build/tmp/youtube-trim-fit/{video}_{role}_{index}.npy'
    if os.path.exists(cache):
        return np.load(cache)
    size = '144:256' if portrait else '256:144'
    matrix = 'bt2020' if role == 'hdr' else 'bt709'
    raw = subprocess.check_output([
        'ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-ss', f'{seconds:.3f}',
        '-i', cut_windows.source(root, video, role), '-frames:v', '1', '-vf',
        f'scale={size}:flags=area:in_range=tv:out_range=pc:in_color_matrix={matrix},format=rgb48le',
        '-f', 'rawvideo', 'pipe:1'])
    frame = np.frombuffer(raw, dtype='<u2').reshape(256 if portrait else 144, 144 if portrait else 256, 3)
    np.save(cache, frame)
    return frame


def _samples(root, cut_windows, video):
    """Per-pixel fit rows of one upload and the number of frame pairs dropped."""
    hdr = cut_windows.source(root, video, 'hdr')
    probe = subprocess.check_output(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                     'stream=width,height:format=duration', '-of', 'csv=p=0', hdr]).decode().split()
    width, height = (int(v) for v in probe[0].strip(',').split(',')[:2])
    duration = float(probe[-1])
    rows, dropped = [], 0
    for index, fraction in enumerate(FRACTIONS):
        seconds = min(round(duration * fraction / 5) * 5 + 0.25, duration - 1)
        sdr_signal = _frame(root, cut_windows, video, 'sdr', index, seconds, height > width).astype(np.float64) / 65535
        hdr_signal = _frame(root, cut_windows, video, 'hdr', index, seconds, height > width).astype(np.float64) / 65535
        if np.corrcoef((sdr_signal @ L709).ravel(), (hdr_signal @ L2020).ravel())[0, 1] < 0.9:
            dropped += 1
            continue
        predicted = decode_v2(sdr_signal) @ M709_2020.T
        reference = master(hdr_signal)
        yp, ym = predicted @ L2020, reference @ L2020
        x, s = code_luma(sdr_signal), saturation(sdr_signal)
        keep = (ym > 0.5 / 1000) & (yp > 0) & (x > 0.02)
        cp = 1 - predicted.min(-1) / np.maximum(yp, 1e-12)
        cm = 1 - reference.min(-1) / np.maximum(ym, 1e-12)
        chroma_ok = keep & (cp > 0.02) & (cm > 0.02)
        rows.append(np.column_stack([
            x[keep], s[keep], np.log2(ym[keep] / yp[keep]), chroma_ok[keep],
            np.log2(np.maximum(cm[keep], 1e-6) / np.maximum(cp[keep], 1e-6))]))
    return (np.vstack(rows) if rows else np.zeros((0, 5))), dropped


def main():
    root, output = sys.argv[1], sys.argv[2]
    sys.path.insert(0, f'{root}/dataset/acquisition/youtube-4k-v2')
    import cut_windows
    table = cut_windows.split_table()
    uploads = sorted(video for video, split in table.items() if split == 'tune')
    assert uploads and all(table[video] == 'tune' for video in uploads)
    os.makedirs(f'{root}/.build/tmp/youtube-trim-fit', exist_ok=True)
    with ThreadPoolExecutor(3) as pool:
        results = list(pool.map(lambda video: _samples(root, cut_windows, video), uploads))
    dropped = {video: count for video, (_, count) in zip(uploads, results) if count}
    data = {video: rows for video, (rows, _) in zip(uploads, results) if len(rows)}
    uploads = sorted(data)

    def equations(rows):
        x, s, lum, ok, chroma = rows.T
        ok = ok > 0.5
        lum_eq = _normal_equations(x, s, np.clip(lum, -1.5, 1.5), np.full(x.size, UPLOAD_WEIGHT / x.size))
        chroma_eq = _normal_equations(x[ok], s[ok], np.clip(chroma[ok], -1.5, 1.5),
                                      np.full(ok.sum(), UPLOAD_WEIGHT / max(ok.sum(), 1)))
        return lum_eq, chroma_eq

    per_upload = {video: equations(data[video]) for video in uploads}

    def solve(videos, ridge, smooth):
        sums = [sum(per_upload[v][k][m] for v in videos) for k in (0, 1) for m in (0, 1)]
        return _finish(_solve(sums[0], sums[1], ridge, smooth), _solve(sums[2], sums[3], ridge, smooth))

    ridge, smooth = 50.0, 200.0
    luminance, chroma = solve(uploads, ridge, smooth)
    attempts = 0
    while not monotonic(luminance):
        attempts += 1
        if attempts > 5:
            raise SystemExit('trimmed luminance is not monotonic after 5 smoothing doublings')
        smooth *= 2
        luminance, chroma = solve(uploads, ridge, smooth)

    # Leave one upload out. Both rows get the level a preset's output level would give them: the median of the
    # training uploads' residual.
    errors = {key: [] for key in ('lum0', 'lum1', 'chroma0', 'chroma1')}
    for held in uploads:
        others = [v for v in uploads if v != held]
        lum_grid, chroma_grid = solve(others, ridge, smooth)
        train = np.vstack([data[v][::17] for v in others])
        level0 = np.median(train[:, 2])
        level1 = np.median(train[:, 2] - apply_grid(lum_grid, train[:, 0], train[:, 1]))
        x, s, lum, ok, chr_ = data[held].T
        use = x > 0.03
        errors['lum0'].append(np.abs(lum[use] - level0))
        errors['lum1'].append(np.abs(lum[use] - apply_grid(lum_grid, x[use], s[use]) - level1))
        use = use & (ok > 0.5)
        errors['chroma0'].append(np.abs(chr_[use]))
        errors['chroma1'].append(np.abs(chr_[use] - apply_grid(chroma_grid, x[use], s[use])))
    held_out = {key: float(np.mean(np.concatenate(values))) for key, values in errors.items()}
    document = {
        'version': 'youtube-hlg-trim-v1',
        'domain': 'rows: SDR code luma k/12 (BT.709 luma of R\'G\'B\'); columns: saturation 0, 0.5, 1 '
                  '((max - min) / max(max, 0.10) of R\'G\'B\'); values: log2',
        'lumaKnots': LUMA_KNOTS, 'saturationKnots': SATURATION_KNOTS, 'saturationFloor': SATURATION_FLOOR,
        'luminanceGrid': [[round(float(v), 4) for v in row] for row in luminance],
        'chromaGrid': [[round(float(v), 4) for v in row] for row in chroma],
        'fitSplit': 'tune', 'fitUploads': uploads, 'droppedFrames': dropped,
        'ridge': ridge, 'smooth': smooth, 'monotonic': True,
        'heldOut': {'note': 'leave-one-upload-out mean |log2| error, code luma > 0.03',
                    'luminanceUncorrected': round(held_out['lum0'], 4), 'luminanceCorrected': round(held_out['lum1'], 4),
                    'chromaUncorrected': round(held_out['chroma0'], 4), 'chromaCorrected': round(held_out['chroma1'], 4)},
    }
    json.dump(document, open(output, 'w'), indent=2)
    print(len(uploads), 'Tune uploads; dropped frames:', dropped or 'none', '; smooth', smooth)
    print('held out:', document['heldOut'])
    np.set_printoptions(precision=3, suppress=True, linewidth=160)
    print('luminance grid (rows = saturation 0, 0.5, 1):\n', luminance.T)
    print('chroma grid:\n', chroma.T)
    if held_out['lum1'] > 0.90 * held_out['lum0']:
        raise SystemExit('held-out luminance error did not fall to 90% of the uncorrected one')


if __name__ == '__main__':
    main()
