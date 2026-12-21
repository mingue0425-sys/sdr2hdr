"""Fits youtube-hlg-lut-v1: a 17^3 trilinear table over SDR R'G'B' codes that corrects the youtube-hlg-v2 decode toward
the HDR rendition, in the decode trim's slot (HDRColorMath.youtubeTrim): two values per knot,
- luminance: log2 of (master luminance / decoded luminance);
- chroma: log2 of (master chroma / decoded chroma), chroma = 1 - min/Y in linear BT.2020.
Both tables are clipped to LIMITS after the fit, then the luminance table is shifted so its largest value is 0: like
trim v1's, it never brightens, so no output ceiling moves, and the output level absorbs the constant (trim v1's chroma limits; chroma gain at most 2^0.5, so a near-white
pixel's faint tint cannot be amplified more than the trim allows). Attenuating chroma near neutral was tried and cost
more than trim v1's whole chroma gain (v9 notes), so there is none.
Knot index = (r * 17 + g) * 17 + b, knot k at code k / 16. Knots whose every channel index is at most 1 (codes below
1/16, where the rows stop) take the neutral knot (1, 1, 1)'s luminance and no chroma change.

Data: the trim fit's cached frames (fit_youtube_trim.py: 9 per upload, 256x144, a pair whose luma planes correlate
below 0.9 is dropped) of every Tune upload of youtube-4k-v3 (data_video/youtube-4k-v3/manifest.json). Every upload has
the same total weight. Validation and Test are never read.

Evidence behind the form (v9 research notes; ceiling units, mean |log2|, code luma > 0.03, pooled level removed):
leave-one-artist-out on the 26 v2 Tune uploads, luminance 0.1174 -> 0.1022 against trim v1; on v3's six new Tune
uploads, seen by neither, 0.1257 -> 0.0978.

The fit fails unless luminance never falls along rays from black (neutral, six hues at saturation 0.5 and 1).

Usage: python3 -I fit_youtube_lut.py REPO_ROOT OUTPUT_JSON
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402

KNOTS, RIDGE, SMOOTH = 17, 1.0, 10.0
LIMITS = {'luminance': (-1.0, 0.5), 'chroma': (-1.0, 0.5)}


def _equations(r, n):
    """Normal equations of one upload (targets [luminance, chroma]), its weight normalised as in forward_check."""
    return fc.equations(r[:, 5:8], fc._targets(r), n)


def _penalty(n):
    saved = fc.RIDGE, fc.SMOOTH
    fc.RIDGE, fc.SMOOTH = RIDGE, SMOOTH
    fc._penalties.pop(n, None)
    try:
        return fc._penalty(n).copy()
    finally:
        fc._penalties.pop(n, None)
        fc.RIDGE, fc.SMOOTH = saved


def fit(rows_by_upload, n=KNOTS, limits=None):
    """rows_by_upload: upload -> forward_check.frame_rows rows. Returns the record (lists)."""
    equations = [_equations(r, n) for r in rows_by_upload.values()]
    values = np.linalg.solve(sum(e[0] for e in equations) + _penalty(n),
                             sum(e[1] for e in equations)).reshape(n, n, n, 2)
    values[:2, :2, :2, 0] = values[1, 1, 1, 0]
    values[:2, :2, :2, 1] = 0.0
    limits = LIMITS if limits is None else limits
    values[..., 0] = np.clip(values[..., 0], *limits['luminance'])
    values[..., 1] = np.clip(values[..., 1], *limits['chroma'])
    shift = float(values[..., 0].max())
    values[..., 0] -= shift
    return {'knots': n, 'limits': {k: list(v) for k, v in limits.items()}, 'luminanceShift': shift,
            'luminance': values[..., 0].ravel().tolist(), 'chroma': values[..., 1].ravel().tolist()}


def correction(record, signal):
    """(luminance, chroma) log2 corrections at R'G'B' signals (..., 3): trilinear over the tables."""
    n = record['knots']
    signal = np.clip(np.asarray(signal, float).reshape(-1, 3), 0, 1)
    index, w = fc._corners(signal, n)
    lum = np.einsum('pk,pk->p', w, np.asarray(record['luminance'], float)[index])
    chroma = np.einsum('pk,pk->p', w, np.asarray(record['chroma'], float)[index])
    return lum, chroma


def worst_ramp_drop(record):
    """Largest relative fall of corrected luminance along rays from black."""
    v = np.linspace(0, 1, 1024)[:, None]
    worst = 0.0
    for d in [(1, 1, 1), (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0), (0, 1, 1), (1, 0, 1)]:
        for sat in ((0.0,) if d == (1, 1, 1) else (0.5, 1.0)):
            signal = v * (1 - sat * (1 - np.array(d, float)))
            y = (trim.decode_v2(signal) @ trim.M709_2020.T) @ trim.L2020 * 2.0 ** correction(record, signal)[0]
            peak = np.maximum.accumulate(y)
            worst = max(worst, float(((peak - y) / np.maximum(peak, 1e-12)).max()))
    return worst


def tune_rows(root):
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
                frames.append(fc.frame_rows(sdr, hdr))
        if frames:
            data[video] = np.vstack(frames)
        else:
            missing.append(video)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data


def main():
    root, output = sys.argv[1], sys.argv[2]
    data = tune_rows(root)
    record = fit(data)
    drop = worst_ramp_drop(record)
    if drop > 1e-6:
        raise SystemExit(f'corrected luminance falls along a ramp by {drop:.4f}')
    record.update({'version': 'youtube-hlg-lut-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
                   'uploads': sorted(data), 'ridge': RIDGE, 'smooth': SMOOTH,
                   'layout': 'index = (r * knots + g) * knots + b; knot k at code k / (knots - 1)',
                   'note': 'log2 corrections of the youtube-hlg-v2 decode, applied like youtube-hlg-trim-v1 '
                           '(HDRColorMath.youtubeTrim), trilinear over the two tables'})
    json.dump(record, open(output, 'w'))
    lum, chroma = np.array(record['luminance']), np.array(record['chroma'])
    print(f'{len(data)} uploads; luminance [{lum.min():+.3f}, {lum.max():+.3f}], chroma [{chroma.min():+.3f}, '
          f'{chroma.max():+.3f}]; worst ramp drop {drop:.2e}')


if __name__ == '__main__':
    main()
