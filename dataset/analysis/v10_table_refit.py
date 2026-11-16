"""v10 spike: is youtube-hlg-lut-v1 pulled by one upload, and does any refit recipe beat it held out?
(Tune only, cached frames only; nothing is decoded.)

Questions
- Part 1: is the Tune pair Qqzzn4q-MXg (v9 error 0.45, ~5x the others) a data fault (should never have been fitted) or a
  legitimately different video (must stay; the answer is robustness)? Evidence: manifest entries, ffprobe stream headers
  of every Tune upload's w20 window (stream and container headers only: -show_streams/-show_format, no -show_frames,
  so no frame is decoded), the cached frames (per-frame luma correlation, code histograms, clipping pile-ups at both
  ends, letterbox rows, the SDR->HDR code relation against the other uploads), whether YouTube's HLG->SDR conversion
  fitted on the other 31 uploads explains this pair (forward 17^3 LUT, LOUO), whether one simple code transform brings
  it in line, and where it sits in the existing result records (per-window objectives of Tune, Validation and the
  spent Tests, read from results/; no Validation or Test media are touched).
- Part 2: refit study. Every recipe is refitted 32 times, each time without the scored upload (leave one upload out,
  LOUO); the baseline row is the v1 recipe itself under LOUO. v9's table was fitted on these same uploads, so its
  number is in-sample and is shown only beside the table, never compared with the held-out rows.

What is held out, exactly
- The scored upload's frames are never in its fold's fit: not in the normal equations, not in the IRLS weights, not
  in the influence caps, not in the bootstrap, not in the inner loop that picks ridge/smoothing (row 5), and not in the
  output level. The level of a fold is the pooled median of the residual over the fold's training uploads (every 4th
  masked pixel, exact trilinear), as a preset's output level would be set from training data.
- "without Qqzzn4q-MXg" rows drop it from training; their scores are given over the other 31 uploads and, separately,
  with the outlier among the scored uploads (always labelled).

Rows (all on SDR R'G'B', two log2 tables, luminance and chroma, trilinear; finish as fit_youtube_lut.fit: dark corner
takes the (1,1,1) knot, clip to [-1, 0.5], luminance shifted so its max is 0):
1. v1 recipe: ridge 1, smoothing 10, squared loss, equal weight per upload (fc.equations' 64^3-bin aggregation).
2. v1 recipe without Qqzzn4q-MXg in training.
3a. least absolute error (IRLS, luminance; weights 1/max(|r|, 0.01), one global normalisation per iteration so an
    upload's total weight follows the L1 loss, i.e. an upload with large residuals loses weight). Chroma: v1 recipe.
3b. Huber (delta 0.15 log2, IRLS, luminance only). Chroma: v1 recipe.
3c. per-upload influence cap: an upload's weight is min(1, 2 x median upload error / its error), 4 iterations, applied
    to both tables.
4. bagging: 25 bootstrap resamples of the training uploads, tables averaged (seed fixed per fold).
5. ridge and smoothing chosen per fold by an inner LOUO over the fold's 31 (or 30) training uploads, grid below.
6. near-white constraint: corrected luminance (decode luminance x 2^L, tone 1, which implies it at tone 0.95) must not
   fall as any one of R', G', B' rises with the other two held, for the moving channel in the top quarter (0.75...1)
   and the other two anywhere: linear inequalities between neighbouring knots, enforced by an active-set exterior
   penalty, checked afterwards by a dense sweep.
7. combination, picked by a fixed rule: the best of rows 3a-5 on the 31-scored held-out luminance, plus outlier
   exclusion and the near-white constraint. The pick saw every upload's held-out score (a small selection bias).
The near-white sweep in near_white() holds the other two channels on the 17 knot values; an off-knot check (49-point
and mid-cell grids, run separately for the v1-run report) found no fall for the constrained candidate either.
IRLS residuals for the weights are read at the 64^3 bin centroid (an approximation used only for weights); every
score is exact per pixel.

Units: forward_check / spatial_ceiling units. Luminance: mean |t - tone x L(SDR R'G'B') - level| over pixels with code
luma > 0.03 (and master > 0.5 nit), per upload, then mean over uploads; tone = 0.95 (calibrated-v9-youtube's toneTrim);
tone 1 is also recorded. Chroma: mean |chroma residual - C(SDR R'G'B')| over the chroma-ok pixels, per upload, then
mean over uploads (chroma trim 1, as v9).

Solver: the 17^3 normal equations are kept in 27-point stencil form (only neighbouring knots couple) and solved by
Jacobi-preconditioned conjugate gradients (no scipy here); the all-upload v1 fit reproduces youtube-hlg-lut-v1.json.

Kill line: no recipe beats row 1 by 3% held out (with the outlier handled as Part 1 concludes) -> a new table is not
worth a new preset on its score alone. The near-white constraint is judged separately on its cost.

Usage: python3 -I v10_table_refit.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import subprocess
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_lut as lutfit  # noqa: E402
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402

OUTLIER = 'Qqzzn4q-MXg'
ORDINARY = ('0CERqxxRtfk', '1XKFyoQHFbw', 'OeDWcncRfwc')
KNOTS = 17
RIDGE, SMOOTH = 1.0, 10.0
LIMITS = lutfit.LIMITS
TONE = 0.95
FLOOR = fc.CODE_LUMA_FLOOR
BINS = fc.AGGREGATE_BINS
TOTAL = fc.TOTAL_WEIGHT
LEVEL_STRIDE = 4
IRLS_STEPS, IRLS_FLOOR, HUBER_DELTA = 6, 0.01, 0.15
CAP, CAP_STEPS = 2.0, 4
BAGS, SEED = 25, 20261116
INNER_GRID = [(r, s) for r in (0.1, 1.0, 10.0) for s in (3.0, 10.0, 30.0)]
TOP = 0.75
MU, MARGIN = 1e7, 0.002
KILL = 0.03
ANCHORS = {'v9 in-sample, 32 uploads': 0.0891, 'v9 in-sample, 31 uploads (outlier not scored)': 0.0774}


# ---------------------------------------------------------------- stencil normal equations and CG

class Grid:
    """n^3 trilinear grid; normal equations as 27-point stencils (row i couples with i + offset)."""

    def __init__(self, n):
        self.n, self.k = n, n ** 3
        bits = [(dx, dy, dz) for dx in (0, 1) for dy in (0, 1) for dz in (0, 1)]
        self.pair = np.array([[(b[0] - a[0] + 1) * 9 + (b[1] - a[1] + 1) * 3 + (b[2] - a[2] + 1) for b in bits]
                              for a in bits])
        self.offsets = [(ox, oy, oz) for ox in (-1, 0, 1) for oy in (-1, 0, 1) for oz in (-1, 0, 1)]
        d = np.zeros(n)
        for i in range(n - 2):
            d[i] += 1
            d[i + 1] += 4
            d[i + 2] += 1
        self.smooth_diag = (d[:, None, None] + d[None, :, None] + d[None, None, :]).ravel()

    def equations(self, centers, targets, weight):
        """Stencil (27, k) and right-hand sides (k, c) of sum weight * (phi . v - target)^2."""
        idx, w = fc._corners(np.asarray(centers, float), self.n)
        stencil = np.zeros((27, self.k))
        for a in range(8):
            wa = w[:, a] * weight
            for b in range(8):
                stencil[self.pair[a, b]] += np.bincount(idx[:, a], weights=wa * w[:, b], minlength=self.k)
        targets = np.asarray(targets, float).reshape(len(w), -1)
        rhs = np.column_stack([np.bincount(idx.ravel(), weights=(w * (weight * targets[:, c])[:, None]).ravel(),
                                           minlength=self.k) for c in range(targets.shape[1])])
        return stencil, rhs

    def data_mv(self, stencil, x):
        n = self.n
        padded = np.zeros((n + 2,) * 3)
        padded[1:-1, 1:-1, 1:-1] = x.reshape(n, n, n)
        y = np.zeros((n, n, n))
        for o, (ox, oy, oz) in enumerate(self.offsets):
            y += stencil[o].reshape(n, n, n) * padded[1 + ox:1 + ox + n, 1 + oy:1 + oy + n, 1 + oz:1 + oz + n]
        return y.ravel()

    def smooth_mv(self, x):
        """sum over axes of D^T D x, D = second differences over consecutive knot triples (fc._penalty's)."""
        n = self.n
        x3 = x.reshape(n, n, n)
        out = np.zeros_like(x3)
        for axis in range(3):
            xa, oa = np.moveaxis(x3, axis, 0), np.moveaxis(out, axis, 0)
            d = xa[:-2] - 2 * xa[1:-1] + xa[2:]
            oa[:-2] += d
            oa[1:-1] -= 2 * d
            oa[2:] += d
        return out.ravel()


class Constraint:
    """Near-white monotonicity: for each axis, knot pairs (k, k+1) with k / (n-1) >= TOP, other two channels at every
    knot: L[k+1] - L[k] >= -G, G = (knot spacing) x (smallest slope of log2 decode luminance inside the segment) -
    MARGIN."""

    def __init__(self, grid):
        n = grid.n
        self.n = n
        self.k0 = int(np.ceil(TOP * (n - 1)))
        codes = np.linspace(0, 1, n)
        self.g = []
        sub = 16
        for axis in range(3):
            shape = [n, n, n]
            shape[axis] = n - 1 - self.k0
            g = np.zeros(shape)
            grid_idx = np.indices(shape)
            for flat in range(g.size):
                pos = np.unravel_index(flat, shape)
                rgb0 = [codes[pos[c]] for c in range(3)]
                kk = pos[axis] + self.k0
                t = np.linspace(codes[kk], codes[kk + 1], sub + 1)
                rgb = np.tile(rgb0, (sub + 1, 1))
                rgb[:, axis] = t
                y = (trim.decode_v2(rgb) @ trim.M709_2020.T) @ trim.L2020
                ly = np.log2(np.maximum(y, 1e-12))
                g[pos] = np.min(np.diff(ly)) * sub - MARGIN
            del grid_idx
            self.g.append(g)
        self.active = [np.zeros(g.shape, bool) for g in self.g]

    def diffs(self, x):
        x3 = x.reshape(self.n, self.n, self.n)
        out = []
        for axis in range(3):
            xa = np.moveaxis(x3, axis, 0)
            out.append(np.moveaxis(xa[self.k0 + 1:] - xa[self.k0:-1], 0, axis))
        return out

    def update(self, x, tol=1e-7):
        """Active set = constraints currently violated. Returns the number that changed."""
        changed = 0
        for axis, d in enumerate(self.diffs(x)):
            new = (d + self.g[axis]) < -tol
            new |= self.active[axis] & ((d + self.g[axis]) < tol)       # keep binding ones
            changed += int((new != self.active[axis]).sum())
            self.active[axis] = new
        return changed

    def worst(self, x):
        return float(min(np.min(d + g) for d, g in zip(self.diffs(x), self.g)))

    def mv(self, x):
        n = self.n
        x3 = x.reshape(n, n, n)
        out = np.zeros_like(x3)
        for axis in range(3):
            xa, oa = np.moveaxis(x3, axis, 0), np.moveaxis(out, axis, 0)
            m = np.moveaxis(self.active[axis], axis, 0)
            d = (xa[self.k0 + 1:] - xa[self.k0:-1]) * m
            oa[self.k0 + 1:] += d
            oa[self.k0:-1] -= d
        return MU * out.ravel()

    def rhs(self):
        n = self.n
        out = np.zeros((n, n, n))
        for axis in range(3):
            oa = np.moveaxis(out, axis, 0)
            mg = np.moveaxis(self.active[axis] * self.g[axis], axis, 0)
            oa[self.k0 + 1:] -= mg
            oa[self.k0:-1] += mg
        return MU * out.ravel()

    def diag(self):
        n = self.n
        out = np.zeros((n, n, n))
        for axis in range(3):
            oa = np.moveaxis(out, axis, 0)
            m = np.moveaxis(self.active[axis], axis, 0).astype(float)
            oa[self.k0 + 1:] += m
            oa[self.k0:-1] += m
        return MU * out.ravel()


def cg(apply, b, diag, x0=None, tol=1e-10, maxit=20000):
    x = np.zeros_like(b) if x0 is None else x0.copy()
    r = b - apply(x)
    z = r / diag
    p = z.copy()
    rz = r @ z
    bn = np.linalg.norm(b) or 1.0
    for it in range(maxit):
        if np.linalg.norm(r) <= tol * bn:
            return x, it
        ap = apply(p)
        alpha = rz / (p @ ap)
        x += alpha * p
        r -= alpha * ap
        z = r / diag
        rz_new = r @ z
        p = z + (rz_new / rz) * p
        rz = rz_new
    raise RuntimeError(f'CG did not converge ({np.linalg.norm(r) / bn:.2e})')


def solve(grid, stencil, rhs, ridge=RIDGE, smooth=SMOOTH, x0=None, constraint=None):
    """(stencil + ridge I + smooth D^T D [+ constraint penalty]) x = rhs, one column."""
    diag = stencil[13] + ridge + smooth * grid.smooth_diag
    b = rhs.copy()
    if constraint is not None:
        diag = diag + constraint.diag()
        b = b + constraint.rhs()

        def apply(x):
            return grid.data_mv(stencil, x) + ridge * x + smooth * grid.smooth_mv(x) + constraint.mv(x)
    else:
        def apply(x):
            return grid.data_mv(stencil, x) + ridge * x + smooth * grid.smooth_mv(x)
    return cg(apply, b, diag, x0)[0]


def finish(lum, chroma, n):
    """fit_youtube_lut.fit's post-processing; returns (luminance, chroma, shift)."""
    values = np.stack([lum, chroma], -1).reshape(n, n, n, 2).copy()
    values[:2, :2, :2, 0] = values[1, 1, 1, 0]
    values[:2, :2, :2, 1] = 0.0
    values[..., 0] = np.clip(values[..., 0], *LIMITS['luminance'])
    values[..., 1] = np.clip(values[..., 1], *LIMITS['chroma'])
    shift = float(values[..., 0].max())
    values[..., 0] -= shift
    return values[..., 0].ravel(), values[..., 1].ravel(), shift


# ---------------------------------------------------------------- data

def tune_videos(root):
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    pairs = [p for p in manifest['pairs'] if p['split'] == 'tune']
    return sorted({p['video'] for p in pairs}), pairs


class Upload:
    """Compact per-upload data: frame_rows pixels (code luma > 0.02), 64^3 bin aggregation, Part 1 statistics."""

    def __init__(self, video, frames, grid):
        rows = np.vstack([fc.frame_rows(s, h) for _, s, h in frames])
        self.video = video
        self.rgb = rows[:, 5:8].astype(np.float32)
        self.t = rows[:, 2].astype(np.float32)
        self.c = rows[:, 4].astype(np.float32)
        self.ok = rows[:, 3] > 0.5
        self.use = rows[:, 0] > FLOOR
        del rows
        q = np.minimum((np.clip(self.rgb, 0, 1) * BINS).astype(int), BINS - 1)
        key = (q[:, 0] * BINS + q[:, 1]) * BINS + q[:, 2]
        _, self.inverse, self.counts = np.unique(key, return_inverse=True, return_counts=True)
        self.inverse = self.inverse.astype(np.int32)
        self.nbins = len(self.counts)
        rgb64 = self.rgb.astype(float)
        self.centers = np.column_stack([np.bincount(self.inverse, weights=rgb64[:, c]) / self.counts
                                        for c in range(3)])
        self.lum_target = np.clip(self.t.astype(float), -1.5, 1.5)
        chroma_target = np.where(self.ok, np.clip(self.c.astype(float), -1.5, 1.5), 0.0)
        mean_lum = np.bincount(self.inverse, weights=self.lum_target) / self.counts
        mean_chroma = np.bincount(self.inverse, weights=chroma_target) / self.counts
        weight = self.counts * (TOTAL / self.counts.sum())
        self.stencil, self.rhs = grid.equations(self.centers, np.column_stack([mean_lum, mean_chroma]), weight)
        sub = np.flatnonzero(self.use)[::LEVEL_STRIDE]
        self.level_idx = sub
        self.frames = len(frames)

    def apply(self, table, which, idx=None):
        rgb = self.rgb if idx is None else self.rgb[idx]
        index, w = fc._corners(rgb.astype(float), round(len(table) ** (1 / 3)))
        return np.einsum('pk,pk->p', w, table[index])

    def irls_equations(self, grid, pixel_weight):
        """Luminance stencil/rhs with per-pixel weights (weights are absolute: no per-upload renormalisation)."""
        wsum = np.bincount(self.inverse, weights=pixel_weight, minlength=self.nbins)
        good = wsum > 0
        rgb64 = self.rgb.astype(float)
        centers = np.column_stack([np.bincount(self.inverse, weights=pixel_weight * rgb64[:, c],
                                               minlength=self.nbins) for c in range(3)])[good] / wsum[good, None]
        target = (np.bincount(self.inverse, weights=pixel_weight * self.lum_target, minlength=self.nbins)[good]
                  / wsum[good])
        stencil, rhs = grid.equations(centers, target, wsum[good] * (TOTAL / len(self.t)))
        return stencil, rhs[:, 0]


def load(root, grid):
    videos, pairs = tune_videos(root)
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data, part1, missing = {}, {}, []
    forward = {}
    for video in videos:
        frames, correlations = [], []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                correlations.append(None)
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            r = float(np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1])
            correlations.append(round(r, 4))
            if r >= 0.9:
                frames.append((index, sdr, hdr))
        if not frames:
            missing.append(video)
            continue
        part1[video] = frame_statistics(frames, correlations)
        forward[video] = forward_bins(frames, grid)
        if video == OUTLIER:
            part1['_outlierFrames'] = [(i, s.copy(), h.copy()) for i, s, h in frames]
        data[video] = Upload(video, frames, grid)
        del frames
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data, part1, forward, pairs


# ---------------------------------------------------------------- Part 1 helpers

def frame_statistics(frames, correlations):
    sdr = np.concatenate([s.reshape(-1, 3) for _, s, _ in frames])
    hdr = np.concatenate([h.reshape(-1, 3) for _, _, h in frames])
    inner_s = np.concatenate([s[6:-6].reshape(-1, 3) for _, s, _ in frames])
    inner_h = np.concatenate([h[6:-6].reshape(-1, 3) for _, _, h in frames])
    sl, hl = sdr @ trim.L709, hdr @ trim.L2020
    black_rows = [int(((s.max(-1) == 0).mean(1) > 0.99).sum()) for _, s, _ in frames]
    black_rows_h = [int(((h.max(-1) == 0).mean(1) > 0.99).sum()) for _, _, h in frames]
    edges = np.linspace(0, 1, 21)
    which = np.clip(np.digitize(sl, edges) - 1, 0, 19)
    relation = [float(np.median(hl[which == b])) if (which == b).sum() > 50 else None for b in range(20)]
    hz = inner_h.max(-1) == 0
    return {
        'framePairCorrelation': correlations,
        'hdrLumaPercentiles1_50_99_max': np.percentile(hl, [1, 50, 99, 100]).round(4).tolist(),
        'sdrLumaPercentiles1_50_99_max': np.percentile(sl, [1, 50, 99, 100]).round(4).tolist(),
        'blackRowsPerFrame': {'sdr': black_rows, 'hdr': black_rows_h},
        'innerChannelAtZero': {'hdr': float((inner_h == 0).mean()), 'sdr': float((inner_s == 0).mean())},
        'innerChannelAtOne': {'hdr': float((inner_h >= 1).mean()), 'sdr': float((inner_s >= 1).mean())},
        'sdrMaxChannelWhereHdrBlack_p50_p95': (np.percentile(inner_s[hz].max(-1), [50, 95]).round(4).tolist()
                                               if hz.sum() > 20 else None),
        'hdrLumaBySdrLumaBin': relation,
    }


def forward_bins(frames, grid):
    """HLG R'G'B' -> SDR R'G'B' stencil equations (17^3, fc.equations' aggregation) and an unclipped pixel sample."""
    sdr = np.concatenate([s.reshape(-1, 3) for _, s, _ in frames])
    hdr = np.concatenate([h.reshape(-1, 3) for _, _, h in frames])
    centers, targets, counts = fc.aggregate(hdr, sdr)
    stencil, rhs = grid.equations(centers, targets, counts * (TOTAL / counts.sum()))
    keep = (sdr.max(-1) > 0.02) & (hdr.max(-1) > 0.02) & (sdr.max(-1) < 0.99) & (hdr.max(-1) < 0.99)
    idx = np.flatnonzero(keep)[::2]
    return {'stencil': stencil, 'rhs': rhs, 'hdr': hdr[idx].astype(np.float32), 'sdr': sdr[idx].astype(np.float32)}


def forward_apply(tables, hdr, n=KNOTS):
    index, w = fc._corners(np.clip(np.asarray(hdr, float), 0, 1), n)
    return np.column_stack([np.einsum('pk,pk->p', w, t[index]) for t in tables])


def ffprobe_table(root, pairs, videos):
    base = f'{root}/data_video/youtube-4k-v3'
    out = {}
    for video in videos:
        entry = next(p for p in pairs if p['video'] == video and p['id'].endswith('w20'))
        out[video] = {}
        for role in ('hdr', 'sdr'):
            path = os.path.normpath(f'{base}/{entry[role]}')
            probe = json.loads(subprocess.check_output(
                ['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_streams', '-show_format', '-of', 'json',
                 path]))
            s, f = probe['streams'][0], probe['format']
            side = s.get('side_data_list') or []
            md = next((x for x in side if 'Mastering' in x.get('side_data_type', '')), None)
            cll = next((x for x in side if 'light level' in x.get('side_data_type', '').lower()), None)
            out[video][role] = {
                'file': os.path.relpath(path, root), 'codec': s.get('codec_name'), 'profile': s.get('profile'),
                'pixFmt': s.get('pix_fmt'), 'size': f"{s.get('width')}x{s.get('height')}",
                'range': s.get('color_range'), 'matrix': s.get('color_space'), 'transfer': s.get('color_transfer'),
                'primaries': s.get('color_primaries'), 'frameRate': s.get('r_frame_rate'),
                'duration': f.get('duration'), 'container': f.get('format_name'),
                'masteringDisplay': ({k: md[k] for k in md if k != 'side_data_type'} if md else None),
                'contentLightLevel': ({k: cll[k] for k in cll if k != 'side_data_type'} if cll else None)}
    return out


def record_outlyingness(root):
    """Per-upload mean of per-window objectives in the existing result records, as a multiple of that split's median
    upload. Only results/ JSON is read."""
    out = {}

    def rank(objs):
        by = {}
        for key, value in objs.items():
            by.setdefault(key.split('_', 1)[1].rsplit('_', 1)[0], []).append(value)
        means = {u: float(np.mean(v)) for u, v in by.items()}
        med = float(np.median(list(means.values())))
        windows = np.array(list(objs.values()))
        top = sorted(means.items(), key=lambda kv: -kv[1])[:4]
        return {'uploads': len(means), 'windows': len(objs), 'medianUpload': med,
                'maxWindowOverMedianWindow': float(windows.max() / np.median(windows)),
                'top': [[u, round(v, 4), round(v / med, 2)] for u, v in top],
                'outlierRatio': (round(means[OUTLIER] / med, 2) if OUTLIER in means else None)}

    for study in ('youtube-lut-v1', 'youtube-4k-v3'):
        search = json.load(open(f'{root}/results/{study}/search.json'))
        selected = search['selectedID']
        for c in search['candidates']:
            if c['id'] == selected:
                out[f'{study} {selected} {c["split"]}'] = rank(c['pairObjectives'])
        for c in search['validated']:
            if c['id'] == selected:
                out[f'{study} {selected} {c["split"]}'] = rank(c['pairObjectives'])
        test = json.load(open(f'{root}/results/{study}/test.json'))
        for row in test['rows']:
            if row['id'] in ('candidate-youtube', 'v8-youtube', 'v7-youtube', 'v6-youtube'):
                out[f'{study} test {row["id"]}'] = rank(row['pairObjectives'])
    return out


# ---------------------------------------------------------------- tables: apply, score, defect

CORNERS = {'white (1, 1, 1)': (1.0, 1.0, 1.0), '(1, 1, 0.94)': (1.0, 1.0, 0.9375), '(1, 1, 0.875)': (1.0, 1.0, 0.875)}


def table_at(table, rgb):
    n = round(len(table) ** (1 / 3))
    index, w = fc._corners(np.atleast_2d(np.asarray(rgb, float)), n)
    return np.einsum('pk,pk->p', w, table[index])


def decode_luminance(rgb):
    return (trim.decode_v2(np.atleast_2d(rgb)) @ trim.M709_2020.T) @ trim.L2020


def near_white(lum):
    """Correction values at the three codes; corrected luminance (decode x 2^(0.95 L), before the tone curve)
    relative to white; worst relative fall along single-channel moves in the top quarter (dense sweep)."""
    codes = np.array(list(CORNERS.values()))
    values = table_at(lum, codes)
    y = decode_luminance(codes) * 2.0 ** (TONE * values)
    v = np.linspace(TOP, 1, 129)
    others = np.linspace(0, 1, 17)
    worst = {}
    for tone in (TONE, 1.0):
        drop = 0.0
        for axis in range(3):
            for a in others:
                for b in others:
                    rgb = np.empty((v.size, 3))
                    rgb[:, axis] = v
                    rgb[:, [c for c in range(3) if c != axis]] = (a, b)
                    yy = decode_luminance(rgb) * 2.0 ** (tone * table_at(lum, rgb))
                    peak = np.maximum.accumulate(yy)
                    drop = max(drop, float(((peak - yy) / np.maximum(peak, 1e-12)).max()))
        worst[f'tone {tone}'] = drop
    record = {'knots': round(len(lum) ** (1 / 3)), 'luminance': lum, 'chroma': np.zeros_like(lum)}
    return {'correction': dict(zip(CORNERS, np.round(values, 4).tolist())),
            'correctedLuminanceOverWhite': dict(zip(CORNERS, np.round(y / y[0], 4).tolist())),
            'worstNearWhiteFall': worst, 'worstRampFallFromBlack': lutfit.worst_ramp_drop(record)}


class Scorer:
    def __init__(self, data):
        self.data = data

    def level(self, lum, videos, tone, stride=1):
        res = []
        for v in videos:
            u = self.data[v]
            idx = u.level_idx[::stride]
            res.append(u.t[idx] - tone * u.apply(lum, 'l', idx))
        return float(np.median(np.concatenate(res)))

    def upload(self, lum, chroma, video, levels):
        u = self.data[video]
        pl = u.apply(lum, 'l')
        out = {}
        for tone, level in levels.items():
            out[f'lum{tone}'] = float(np.mean(np.abs(u.t[u.use] - tone * pl[u.use] - level)))
        ok = u.use & u.ok
        out['chroma'] = float(np.mean(np.abs(u.c[ok] - u.apply(chroma, 'c', np.flatnonzero(ok)))))
        return out

    def held_out(self, lum, chroma, train, video):
        levels = {tone: self.level(lum, train, tone) for tone in (TONE, 1.0)}
        return self.upload(lum, chroma, video, levels)


# ---------------------------------------------------------------- recipes

def solve_lum(grid, stencil, rhs, ridge, smooth, x0, constrained):
    if not constrained:
        return solve(grid, stencil, rhs, ridge, smooth, x0)
    con = Constraint(grid) if not isinstance(constrained, Constraint) else constrained
    x = solve(grid, stencil, rhs, ridge, smooth, x0)
    for _ in range(30):
        if con.update(x) == 0:
            break
        x = solve(grid, stencil, rhs, ridge, smooth, x, con)
    return x


def irls_lum(grid, data, train, ridge, smooth, x0, kind, constrained):
    x = x0
    for _ in range(IRLS_STEPS):
        weights = {}
        for v in train:
            u = data[v]
            r = u.lum_target - table_at(x, u.centers)[u.inverse]
            weights[v] = (1 / np.maximum(np.abs(r), IRLS_FLOOR) if kind == 'l1'
                          else np.minimum(1.0, HUBER_DELTA / np.maximum(np.abs(r), 1e-12)))
        if kind == 'l1':
            scale = np.mean(np.concatenate(list(weights.values())))
            weights = {v: w / scale for v, w in weights.items()}
        stencil, rhs = None, None
        for v in train:
            s, r = data[v].irls_equations(grid, weights[v])
            stencil = s if stencil is None else stencil + s
            rhs = r if rhs is None else rhs + r
        x = solve_lum(grid, stencil, rhs, ridge, smooth, x, constrained)
    return x


def upload_weights_capped(grid, data, train, ridge, smooth):
    m = {v: 1.0 for v in train}
    lum = None
    for _ in range(CAP_STEPS):
        stencil = sum(m[v] * data[v].stencil for v in train)
        rhs = sum(m[v] * data[v].rhs for v in train)
        lum = solve(grid, stencil, rhs[:, 0], ridge, smooth, lum)
        res = {v: data[v].lum_target - table_at(lum, data[v].centers)[data[v].inverse] for v in train}
        level = float(np.median(np.concatenate([res[v][data[v].level_idx] for v in train])))
        err = {v: float(np.mean(np.abs(res[v][data[v].use] - level))) for v in train}
        med = float(np.median(list(err.values())))
        m = {v: min(1.0, CAP * med / err[v]) for v in train}
    return m


def inner_select(grid, data, train, scorer):
    """(ridge, smooth) with the lowest inner-LOUO luminance error over `train` (tone 0.95, inner level from the inner
    training uploads, every 16th masked pixel)."""
    best, best_err, table = None, np.inf, {}
    total_s = sum(data[v].stencil for v in train)
    total_r = sum(data[v].rhs for v in train)
    for ridge, smooth in INNER_GRID:
        errors, x = [], None
        for v in train:
            rest = [w for w in train if w != v]
            x = solve(grid, total_s - data[v].stencil, total_r[:, 0] - data[v].rhs[:, 0], ridge, smooth, x)
            lum = finish(x, np.zeros_like(x), grid.n)[0]
            level = scorer.level(lum, rest, TONE, stride=4)
            u = data[v]
            errors.append(float(np.mean(np.abs(u.t[u.use] - TONE * u.apply(lum, 'l')[u.use] - level))))
        table[f'ridge {ridge}, smooth {smooth}'] = float(np.mean(errors))
        if table[f'ridge {ridge}, smooth {smooth}'] < best_err:
            best, best_err = (ridge, smooth), table[f'ridge {ridge}, smooth {smooth}']
    return best, table


def fit(grid, data, train, recipe, seed, scorer=None, x0=None):
    """Raw (luminance, chroma) solutions of one recipe on the given training uploads, plus notes."""
    ridge, smooth, notes = RIDGE, SMOOTH, {}
    if recipe.get('inner'):
        (ridge, smooth), notes['innerGrid'] = inner_select(grid, data, train, scorer)
        notes['chosen'] = [ridge, smooth]
    weights = {v: 1.0 for v in train}
    if recipe.get('cap'):
        weights = upload_weights_capped(grid, data, train, ridge, smooth)
        notes['capWeights'] = {v: round(w, 3) for v, w in weights.items() if w < 1}
    constrained = recipe.get('constraint', False)
    if recipe.get('bags'):
        rng = np.random.default_rng(seed)
        lums, chromas, xl, xc = [], [], None, None
        for _ in range(recipe['bags']):
            counts = rng.multinomial(len(train), np.full(len(train), 1 / len(train)))
            stencil = sum(c * weights[v] * data[v].stencil for c, v in zip(counts, train) if c)
            rhs = sum(c * weights[v] * data[v].rhs for c, v in zip(counts, train) if c)
            xl = solve_lum(grid, stencil, rhs[:, 0], ridge, smooth, xl, constrained)
            xc = solve(grid, stencil, rhs[:, 1], ridge, smooth, xc)
            lums.append(xl)
            chromas.append(xc)
        return np.mean(lums, 0), np.mean(chromas, 0), notes
    stencil = sum(weights[v] * data[v].stencil for v in train)
    rhs = sum(weights[v] * data[v].rhs for v in train)
    chroma = solve(grid, stencil, rhs[:, 1], ridge, smooth)
    lum = solve(grid, stencil, rhs[:, 0], ridge, smooth, x0)
    if recipe.get('loss') in ('l1', 'huber'):
        lum = irls_lum(grid, data, train, ridge, smooth, lum, recipe['loss'], constrained)
    elif constrained:
        lum = solve_lum(grid, stencil, rhs[:, 0], ridge, smooth, lum, constrained)
    return lum, chroma, notes


def run_row(grid, data, scorer, recipe, videos):
    """LOUO over all uploads (the outlier's own fold trains on the other 31 whatever the recipe says)."""
    t0 = time.time()
    per, notes = {}, {}
    for i, held in enumerate(videos):
        train = [v for v in videos if v != held and not (recipe.get('exclude') and v == OUTLIER)]
        lum, chroma, note = fit(grid, data, train, recipe, SEED + i, scorer)
        lum, chroma, _ = finish(lum, chroma, grid.n)
        per[held] = scorer.held_out(lum, chroma, train, held)
        if note:
            notes[held] = note
    train_all = [v for v in videos if not (recipe.get('exclude') and v == OUTLIER)]
    lum, chroma, note = fit(grid, data, train_all, recipe, SEED + 999, scorer)
    lum, chroma, shift = finish(lum, chroma, grid.n)
    return {'perUpload': per, 'foldNotes': notes, 'allDataNotes': note, 'seconds': round(time.time() - t0, 1),
            'table': {'luminance': lum, 'chroma': chroma, 'shift': shift, 'trainedOn': train_all}}


# ---------------------------------------------------------------- Part 1

PART1_VERDICT = 'data fault'   # set from the evidence this script records (see the report); drives the kill line


def v9_rows(sdr, hdr, lum):
    r = fc.frame_rows(np.clip(sdr, 0, 1), np.clip(hdr, 0, 1))
    use = r[:, 0] > FLOOR
    return r[use, 2] - TONE * table_at(lum, r[use, 5:8]), r[use, 0]


def part1(root, grid, data, stats, forward, pairs, v1_lum):
    videos = sorted(data)
    out = {'manifestEntries': {v: [p for p in pairs if p['video'] == v] for v in (OUTLIER,) + ORDINARY}}
    print('ffprobe stream headers (Tune w20 windows only)...', flush=True)
    out['ffprobe'] = ffprobe_table(root, pairs, videos)
    keys = ('codec', 'profile', 'pixFmt', 'range', 'matrix', 'transfer', 'primaries', 'frameRate')
    common = {role: {k: sorted({str(out['ffprobe'][v][role][k]) for v in videos}) for k in keys}
              for role in ('hdr', 'sdr')}
    out['ffprobeDistinctValues'] = common
    out['ffprobeSizes'] = {v: out['ffprobe'][v]['hdr']['size'] for v in videos}
    out['ffprobeMasteringDisplay'] = {v: bool(out['ffprobe'][v]['hdr']['masteringDisplay']) for v in videos}
    out['frames'] = {v: stats[v] for v in videos}
    others = [v for v in videos if v != OUTLIER]
    relation = np.array([[np.nan if x is None else x for x in stats[v]['hdrLumaBySdrLumaBin']] for v in others])
    out['codeRelation'] = {'sdrLumaBinCentres': (np.linspace(0, 1, 21)[:-1] + 0.025).round(3).tolist(),
                           'outlierHdrLuma': stats[OUTLIER]['hdrLumaBySdrLumaBin'],
                           'othersMedian': np.nanmedian(relation, 0).round(4).tolist(),
                           'othersMin': np.nanmin(relation, 0).round(4).tolist(),
                           'othersMax': np.nanmax(relation, 0).round(4).tolist()}

    # YouTube's HLG->SDR conversion, fitted on the other uploads (17^3, LOUO): does it explain each pair?
    total_s = sum(f['stencil'] for f in forward.values())
    total_r = sum(f['rhs'] for f in forward.values())
    fwd = {}
    models = {}
    for v in videos:
        tables = [solve(grid, total_s - forward[v]['stencil'], total_r[:, c] - forward[v]['rhs'][:, c])
                  for c in range(3)]
        models[v] = tables
        p = forward_apply(tables, forward[v]['hdr'])
        d = p - forward[v]['sdr']
        fwd[v] = {'rms8bit': float(np.sqrt(np.mean(d ** 2)) * 255), 'bias8bit': (d.mean(0) * 255).round(2).tolist()}
    out['forwardLOUO'] = fwd
    rms = np.array([fwd[v]['rms8bit'] for v in others])
    out['forwardLOUOOthers'] = {'median': float(np.median(rms)), 'max': float(rms.max())}
    fc_record = json.load(open(f'{root}/dataset/analysis/forward-check-v1.json'))
    out['forwardCheckV1Gap'] = {r['video']: round(r['gap'], 3) for r in fc_record['forward']}

    # v9 per upload with its own level (in-sample) and by SDR code luma band
    frames = stats['_outlierFrames']
    sdr = np.concatenate([s.reshape(-1, 3) for _, s, _ in frames])
    hdr = np.concatenate([h.reshape(-1, 3) for _, _, h in frames])
    own = {}
    for v in videos:
        u = data[v]
        r = u.t[u.use] - TONE * u.apply(v1_lum, 'l')[u.use]
        own[v] = float(np.mean(np.abs(r - np.median(r))))
    out['v9OwnLevelPerUpload'] = own
    pooled = float(np.median(np.concatenate([data[v].t[data[v].use] - TONE * data[v].apply(v1_lum, 'l')[data[v].use]
                                             for v in videos])))
    bands = [0.03, 0.1, 0.2, 0.4, 0.6, 0.8, 1.01]
    band = {}
    for v in videos:
        u = data[v]
        r = u.t[u.use] - TONE * u.apply(v1_lum, 'l')[u.use] - pooled
        x = u.rgb[u.use].astype(float) @ trim.L709
        band[v] = [[float(np.mean(np.abs(r[(x >= a) & (x < b)]))) if ((x >= a) & (x < b)).any() else None,
                    float(np.mean(r[(x >= a) & (x < b)])) if ((x >= a) & (x < b)).any() else None,
                    float(((x >= a) & (x < b)).mean())] for a, b in zip(bands[:-1], bands[1:])]
    out['v9ByCodeLumaBand'] = {
        'bands': [[a, b] for a, b in zip(bands[:-1], bands[1:])],
        'outlier[meanAbs, meanSigned, pixelShare]': band[OUTLIER],
        'othersMedianMeanAbs': [float(np.median([band[v][i][0] for v in others if band[v][i][0] is not None]))
                                for i in range(len(bands) - 1)],
        'othersMedianMeanSigned': [float(np.median([band[v][i][1] for v in others if band[v][i][1] is not None]))
                                   for i in range(len(bands) - 1)]}

    # One simple transform?
    model = models[OUTLIER]
    keep = (sdr.max(-1) > 0.02) & (hdr.max(-1) > 0.02) & (sdr.max(-1) < 0.99) & (hdr.max(-1) < 0.99)
    sample = np.flatnonzero(keep)[::8]

    def evaluate(h, s):
        p = forward_apply(model, np.clip(h[sample], 0, 1))
        d = p - s[sample]
        res, _ = v9_rows(s, h, v1_lum)
        return {'forwardRms8bit': float(np.sqrt(np.mean(d ** 2)) * 255), 'forwardBias8bit': (d.mean(0) * 255).round(2).tolist(),
                'v9OwnLevel': float(np.mean(np.abs(res - np.median(res)))),
                'v9PooledLevel': float(np.mean(np.abs(res - pooled))), 'ownLevel': float(np.median(res))}

    def best_affine(on_hdr):
        best = None
        for a in np.arange(0.80, 1.2001, 0.01):
            for b in np.arange(-0.10, 0.1001, 0.005):
                h = a * hdr[sample] + b if on_hdr else hdr[sample]
                s = sdr[sample] if on_hdr else a * sdr[sample] + b
                d = forward_apply(model, np.clip(h, 0, 1)) - s
                e = float(np.sqrt(np.mean(d ** 2)))
                if best is None or e < best[0]:
                    best = (e, round(float(a), 3), round(float(b), 3))
        return best[1], best[2]
    a_h, b_h = best_affine(True)
    a_s, b_s = best_affine(False)
    out['transforms'] = {
        'as is': evaluate(hdr, sdr),
        'HDR full-range coded, flagged limited: h * 876/1023 + 64/1023': evaluate(hdr * 876 / 1023 + 64 / 1023, sdr),
        'HDR limited coded, read as full: (h * 1023 - 64) / 876': evaluate((hdr * 1023 - 64) / 876, sdr),
        'SDR full-range coded, flagged limited: s * 219/255 + 16/255': evaluate(hdr, sdr * 219 / 255 + 16 / 255),
        'SDR limited coded, read as full: (s * 255 - 16) / 219': evaluate(hdr, (sdr * 255 - 16) / 219),
        f'best affine on HDR codes: {a_h} h + {b_h}': evaluate(a_h * hdr + b_h, sdr),
        f'best affine on SDR codes: {a_s} s + {b_s}': evaluate(hdr, a_s * sdr + b_s)}
    out['bestAffine'] = {'hdr': [a_h, b_h], 'sdr': [a_s, b_s], 'rangeConstants': [876 / 1023, 64 / 1023]}
    out['recordOutlyingness'] = record_outlyingness(root)
    out['verdict'] = PART1_VERDICT
    return out


# ---------------------------------------------------------------- main

ROWS = [
    ('1 v1 recipe (ridge 1, smooth 10, squared)', {}),
    ('2 v1 recipe, outlier not in training', {'exclude': True}),
    ('3a least absolute error (IRLS)', {'loss': 'l1'}),
    ('3b Huber 0.15 (IRLS)', {'loss': 'huber'}),
    ('3c per-upload influence cap (2x median)', {'cap': True}),
    ('4 bagging over uploads (25)', {'bags': BAGS}),
    ('5 ridge/smooth by inner LOUO', {'inner': True}),
    ('6a near-white constraint on row 1', {'constraint': True}),
    ('6b near-white constraint on row 2', {'exclude': True, 'constraint': True}),
]
COMBINE_FROM = ('3a', '3b', '3c', '4', '5')


def summarise(rows, videos):
    base = rows[ROWS[0][0]]['perUpload']
    out = {}
    for name, row in rows.items():
        per = row['perUpload']
        s = {}
        for label, vs in (('outlier not scored (31)', [v for v in videos if v != OUTLIER]), ('all scored (32)', videos)):
            lum = float(np.mean([per[v][f'lum{TONE}'] for v in vs]))
            b = float(np.mean([base[v][f'lum{TONE}'] for v in vs]))
            s[label] = {'luminance': lum, 'luminanceTone1': float(np.mean([per[v]['lum1.0'] for v in vs])),
                        'chroma': float(np.mean([per[v]['chroma'] for v in vs])),
                        'changeVsRow1': lum / b - 1,
                        'uploadsImprovedVsRow1': int(sum(per[v][f'lum{TONE}'] < base[v][f'lum{TONE}'] - 1e-9 for v in vs)),
                        'outlierScore': per[OUTLIER][f'lum{TONE}'] if OUTLIER in vs else None}
        out[name] = s
    return out


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-table-refit-v1.json'
    started = time.time()
    grid = Grid(KNOTS)
    data, stats, forward, pairs = load(root, grid)
    videos = sorted(data)
    print(f'{len(videos)} Tune uploads, {sum(u.frames for u in data.values())} frame pairs', flush=True)
    v1 = json.load(open(f'{root}/dataset/analysis/youtube-hlg-lut-v1.json'))
    v1_lum, v1_chroma = np.array(v1['luminance']), np.array(v1['chroma'])

    # sanity: the solver reproduces v1, and v9's in-sample numbers
    S = sum(u.stencil for u in data.values())
    R = sum(u.rhs for u in data.values())
    lum, chroma, _ = finish(solve(grid, S, R[:, 0]), solve(grid, S, R[:, 1]), KNOTS)
    reproduce = {'maxAbsLuminance': float(np.abs(lum - v1_lum).max()), 'maxAbsChroma': float(np.abs(chroma - v1_chroma).max())}
    assert max(reproduce.values()) < 1e-4, reproduce
    scorer = Scorer(data)
    res ={v: data[v].t[data[v].use] - TONE * data[v].apply(v1_lum, 'l')[data[v].use] for v in videos}
    level = float(np.median(np.concatenate(list(res.values()))))
    v9 = {v: float(np.mean(np.abs(r - level))) for v, r in res.items()}
    ok = {v: data[v].use & data[v].ok for v in videos}
    v9_chroma = {v: float(np.mean(np.abs(data[v].c[ok[v]] - data[v].apply(v1_chroma, 'c', np.flatnonzero(ok[v])))))
                 for v in videos}
    sanity = {'v9 in-sample, 32 uploads': float(np.mean(list(v9.values()))),
              'v9 in-sample, 31 uploads (outlier not scored)': float(np.mean([e for v, e in v9.items() if v != OUTLIER])),
              'v9 chroma in-sample, 32': float(np.mean(list(v9_chroma.values()))),
              'v9 chroma in-sample, 31': float(np.mean([e for v, e in v9_chroma.items() if v != OUTLIER]))}
    for name, want in ANCHORS.items():
        print(f'anchor {name}: {sanity[name]:.4f} (expected {want:.4f})', flush=True)
        assert abs(sanity[name] - want) < 0.0006, name
    del res

    evidence = part1(root, grid, data, stats, forward, pairs, v1_lum)
    del forward, stats
    print('Part 1 transforms:', json.dumps(evidence['transforms'], indent=1), flush=True)

    rows, defects = {}, {'v9 (youtube-hlg-lut-v1, in-sample)': near_white(v1_lum)}
    for name, recipe in ROWS:
        rows[name] = run_row(grid, data, scorer, recipe, videos)
        defects[name] = near_white(rows[name]['table']['luminance'])
        s = summarise({ROWS[0][0]: rows[ROWS[0][0]], name: rows[name]}, videos)[name]
        print(f"{name}: {s['outlier not scored (31)']['luminance']:.4f} (31) {s['all scored (32)']['luminance']:.4f} (32)"
              f"  chroma {s['outlier not scored (31)']['chroma']:.4f}  {rows[name]['seconds']} s", flush=True)
    summary = summarise(rows, videos)
    key31 = 'outlier not scored (31)'
    pick = min((n for n in summary if n.split()[0] in COMBINE_FROM), key=lambda n: summary[n][key31]['luminance'])
    combo = dict(next(r for n, r in ROWS if n == pick))
    combo.update({'exclude': True, 'constraint': True})
    name7 = f'7 combination: outlier not in training + [{pick}] + near-white constraint'
    rows[name7] = run_row(grid, data, scorer, combo, videos)
    defects[name7] = near_white(rows[name7]['table']['luminance'])
    summary = summarise(rows, videos)
    print(f"{name7}: {summary[name7][key31]['luminance']:.4f} (31)", flush=True)

    base31 = summary[ROWS[0][0]][key31]['luminance']
    scored = key31 if PART1_VERDICT == 'data fault' else 'all scored (32)'
    passing = [n for n in summary if n != ROWS[0][0] and summary[n][scored]['changeVsRow1'] <= -KILL]
    vs_row2 = {n: summary[n][key31]['luminance'] / summary[ROWS[1][0]][key31]['luminance'] - 1 for n in summary}
    cost = {'6a vs 1': summary[ROWS[7][0]][key31]['luminance'] / base31 - 1,
            '6b vs 2': summary[ROWS[8][0]][key31]['luminance'] / summary[ROWS[1][0]][key31]['luminance'] - 1,
            '6a vs 1 (32 scored)': summary[ROWS[7][0]]['all scored (32)']['changeVsRow1'],
            '6b vs 2 (32 scored)': (summary[ROWS[8][0]]['all scored (32)']['luminance'] /
                                    summary[ROWS[1][0]]['all scored (32)']['luminance'] - 1)}
    candidate = None
    if passing:
        constrained = [n for n in passing if n.startswith(('6', '7'))]
        chosen = min(constrained or passing, key=lambda n: summary[n][scored]['luminance'])
        t = rows[chosen]['table']
        recipe = dict(next((r for n, r in ROWS if n == chosen), combo))
        record = {'knots': KNOTS, 'limits': {k: list(v) for k, v in LIMITS.items()}, 'luminanceShift': t['shift'],
                  'luminance': t['luminance'].tolist(), 'chroma': t['chroma'].tolist(),
                  'version': 'youtube-hlg-lut-v2-candidate', 'split': 'tune',
                  'manifest': 'data_video/youtube-4k-v3/manifest.json', 'uploads': sorted(t['trainedOn']),
                  'ridge': RIDGE, 'smooth': SMOOTH,
                  'layout': 'index = (r * knots + g) * knots + b; knot k at code k / (knots - 1)',
                  'note': f'CANDIDATE from v10_table_refit.py, recipe "{chosen}" {json.dumps(recipe)}; has seen no '
                          'Validation data; log2 corrections of the youtube-hlg-v2 decode, applied like '
                          'youtube-hlg-trim-v1 (HDRColorMath.youtubeTrim), trilinear over the two tables'}
        drop = lutfit.worst_ramp_drop(record)
        if drop <= 1e-6:
            path = f'{root}/dataset/analysis/youtube-hlg-lut-v2-candidate.json'
            json.dump(record, open(path, 'w'))
            candidate = {'row': chosen, 'path': os.path.relpath(path, root), 'worstRampFallFromBlack': drop}
        else:
            candidate = {'row': chosen, 'notWritten': f'luminance falls along a ray from black by {drop:.4f}'}
    for row in rows.values():
        row['table'] = {'trainedOn': row['table']['trainedOn'], 'shift': row['table']['shift']}
    document = {
        'version': 'v10-table-refit-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'units': {'luminance': f'mean |log2 luminance residual| (code luma > {FLOOR}), tone {TONE}, per upload then '
                               'mean over uploads; level = pooled median over the fold\'s training uploads',
                  'chroma': 'mean |log2 chroma residual| over chroma-ok pixels, per upload then mean over uploads'},
        'heldOut': 'leave one upload out for every row; the held-out upload is in no part of its fold\'s fit or level',
        'knots': KNOTS, 'solverReproducesV1': reproduce,
        'inSampleV9': sanity, 'inSampleV9PerUpload': v9, 'part1': evidence,
        'rows': summary, 'perUpload': {n: r['perUpload'] for n, r in rows.items()},
        'notes': {n: {'all': r['allDataNotes'], 'folds': r['foldNotes'], 'seconds': r['seconds']} for n, r in rows.items()},
        'nearWhite': defects, 'combinationPickedFrom': pick,
        'killLine': {'rule': f'a recipe must beat row 1 by {KILL:.0%} held out, scored {scored}',
                     'row1': summary[ROWS[0][0]][scored]['luminance'], 'passing': passing,
                     'changeVsRow2OutlierNotScored': vs_row2},
        'nearWhiteConstraintCost': cost, 'candidate': candidate,
        'settings': {'irls': [IRLS_STEPS, IRLS_FLOOR, HUBER_DELTA], 'cap': [CAP, CAP_STEPS], 'bags': BAGS,
                     'seed': SEED, 'innerGrid': INNER_GRID, 'top': TOP, 'mu': MU, 'margin': MARGIN,
                     'levelStride': LEVEL_STRIDE},
        'seconds': round(time.time() - started)}
    json.dump(document, open(output, 'w'), indent=1, default=float)
    print(json.dumps({'rows': {n: {k: round(v['luminance'], 4) for k, v in s.items()} for n, s in summary.items()},
                      'passing': passing, 'constraintCost': cost, 'candidate': candidate}, indent=1))


if __name__ == '__main__':
    main()
