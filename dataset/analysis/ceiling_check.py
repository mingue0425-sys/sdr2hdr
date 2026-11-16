"""Ceiling check for calibrated-v8-youtube (docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).

How much of the error left by the youtube-hlg-v2 decode and trim v1 could any static operator of the trim's form
remove, and how much a per-upload level could. Tune only, in the trim fit's own units: the frames that
fit_youtube_trim.py cached (.build/tmp/youtube-trim-fit/; nothing new is decoded), mean |log2| luminance and chroma
error against the HDR rendition, code luma > 0.03, every upload weighted equally. Each row removes one pooled level
(the median residual), as a preset's output level would, except the per-upload rows, which remove one per upload.

Rows:
- decode;
- decode+trim-v1 (dataset/analysis/youtube-hlg-trim-v1.json at full strength);
- grid33x9-pooled-in-sample: a 33 x 9 grid fitted on all of Tune and scored on it (an upper bound for this form);
- grid33x9-per-upload: the same grid fitted and scored per upload;
- trim-v1+per-upload-gain: trim v1 plus one level per upload (the room an adaptive level could take).

adaptiveLevelIsLead: the per-upload gain row removes more than a quarter of decode+trim-v1's luminance error.

Usage: python3 -I ceiling_check.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as fit  # noqa: E402

NX, NS = 33, 9
RIDGE, SMOOTH = 1.0, 10.0
CODE_LUMA_FLOOR = 0.03
LEAD_SHARE = 0.25


def _grid(rows, column, ok_only):
    x, s, target, ok = rows[:, 0], rows[:, 1], rows[:, column], rows[:, 3] > 0.5
    keep = ok if ok_only else np.ones(x.size, bool)
    ata, atb = fit._normal_equations(x[keep], s[keep], np.clip(target[keep], -1.5, 1.5),
                                     np.full(keep.sum(), fit.UPLOAD_WEIGHT / max(keep.sum(), 1)), nx=NX, ns=NS)
    return ata, atb


def _solve(equations):
    ata = sum(e[0] for e in equations)
    atb = sum(e[1] for e in equations)
    return fit._solve(ata, atb, RIDGE, SMOOTH, nx=NX, ns=NS)


def _score(data, luminance_of, chroma_of, per_upload_level):
    """Mean over uploads of each upload's mean |error|. `luminance_of(video, rows)` returns the luminance residual
    after the operator; a pooled (or per-upload) median level is removed from it."""
    residual = {v: luminance_of(v, rows) for v, rows in data.items()}
    pooled = np.median(np.concatenate(list(residual.values())))
    lum, chroma = [], []
    for video, rows in data.items():
        use = rows[:, 0] > CODE_LUMA_FLOOR
        r = residual[video]
        level = np.median(r) if per_upload_level else pooled
        lum.append(float(np.mean(np.abs(r[use] - level))))
        ok = use & (rows[:, 3] > 0.5)
        chroma.append(float(np.mean(np.abs(chroma_of(video, rows)[ok]))) if ok.any() else 0.0)
    return {'luminance': float(np.mean(lum)), 'chroma': float(np.mean(chroma))}


def ceiling(data, trim_luminance, trim_chroma):
    """`data`: upload -> fit rows [code luma, saturation, log2 lum residual, chroma ok, log2 chroma residual]."""
    raw_lum = lambda v, rows: rows[:, 2]
    raw_chroma = lambda v, rows: rows[:, 4]
    trim_lum = lambda v, rows: rows[:, 2] - fit.apply_grid(trim_luminance, rows[:, 0], rows[:, 1])
    trim_chr = lambda v, rows: rows[:, 4] - fit.apply_grid(trim_chroma, rows[:, 0], rows[:, 1])

    lum_eq = {v: _grid(rows, 2, False) for v, rows in data.items()}
    chr_eq = {v: _grid(rows, 4, True) for v, rows in data.items()}
    pooled_lum, pooled_chr = _solve(lum_eq.values()), _solve(chr_eq.values())
    own_lum = {v: _solve([lum_eq[v]]) for v in data}
    own_chr = {v: _solve([chr_eq[v]]) for v in data}

    rows = [
        dict(name='decode', **_score(data, raw_lum, raw_chroma, False)),
        dict(name='decode+trim-v1', **_score(data, trim_lum, trim_chr, False)),
        dict(name='grid33x9-pooled-in-sample', **_score(
            data, lambda v, r: r[:, 2] - fit.apply_grid(pooled_lum, r[:, 0], r[:, 1]),
            lambda v, r: r[:, 4] - fit.apply_grid(pooled_chr, r[:, 0], r[:, 1]), False)),
        dict(name='grid33x9-per-upload', **_score(
            data, lambda v, r: r[:, 2] - fit.apply_grid(own_lum[v], r[:, 0], r[:, 1]),
            lambda v, r: r[:, 4] - fit.apply_grid(own_chr[v], r[:, 0], r[:, 1]), True)),
        dict(name='trim-v1+per-upload-gain', **_score(data, trim_lum, trim_chr, True)),
    ]
    trim, gain = rows[1]['luminance'], rows[4]['luminance']
    return {'rows': rows, 'adaptiveLevelIsLead': bool(trim - gain > LEAD_SHARE * trim)}


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/ceiling-check-v1.json'
    sys.path.insert(0, f'{root}/dataset/acquisition/youtube-4k-v2')
    import cut_windows
    table = cut_windows.split_table()
    uploads = sorted(video for video, split in table.items() if split == 'tune')
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    missing = [v for v in uploads if not os.path.exists(f'{cache}/{v}_hdr_0.npy')]
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not re-decoding without asking')
    data = {}
    for video in uploads:
        rows, _ = fit._samples(root, cut_windows, video)
        if len(rows):
            data[video] = rows
    trim = json.load(open(f'{root}/dataset/analysis/youtube-hlg-trim-v1.json'))
    result = ceiling(data, np.array(trim['luminanceGrid']), np.array(trim['chromaGrid']))
    result.update({'version': 'ceiling-check-v1', 'split': 'tune', 'uploads': sorted(data),
                   'grid': f'{NX}x{NS}', 'ridge': RIDGE, 'smooth': SMOOTH,
                   'note': 'mean |log2| error vs the HDR rendition, code luma > 0.03, equal weight per upload; '
                           'one pooled median level removed per row, one per upload in the per-upload rows'})
    json.dump(result, open(output, 'w'), indent=2)
    for row in result['rows']:
        print(f"{row['name']:28s} luminance {row['luminance']:.4f}  chroma {row['chroma']:.4f}")
    print('adaptive level is a lead:', result['adaptiveLevelIsLead'])


if __name__ == '__main__':
    main()
