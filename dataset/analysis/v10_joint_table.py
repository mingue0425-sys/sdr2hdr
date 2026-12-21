"""v10 follow-up: the refit spike's luminance recipes and the colour spike's colour recipes in one table, held out
(Tune only, cached frames only; nothing is decoded, no video file is opened or probed).

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 per Tune upload of youtube-4k-v3
(data_video/youtube-4k-v3/manifest.json, split 'tune', 32 uploads), 256x144 R'G'B' 16-bit. A frame pair whose luma
planes correlate below 0.9 is dropped. Rows are the fits' (master above 0.5 nits, decode > 0, code luma > 0.02); every
score uses code luma > 0.03. Every upload has the same weight (per-upload mean, then mean over uploads). The script stops
if the cache is missing for an upload.

Questions
Q1 Joint candidates: luminance recipe x colour recipe in one table, leave one upload out (LOUO), scored on the luminance
   unit (v10_table_refit's), the colour part of dE ITP, total dE ITP and the chroma unit (v10_colour's). Do the two sides
   interact? Does the near-white constraint hold for the whole three-output table? Does absolute error help colour?
Q2 Of the colour gain from leaving BT.709, how much survives a Display P3 limit? Master pixel shares outside both.
Q3 Safety: per-pixel dE ITP between each candidate's output and today's (v1 recipe x (a)), both held out, by hue sector,
   skin and neutrals; sectors or uploads where a candidate's held-out colour error is clearly worse than today's.
Q4 (report): recommendation.

What is held out, exactly
- Every row is refitted 32 times (fold = one Tune upload left out) plus once on all its training uploads (the all-data
  table, used only for the near-white / grey / ray checks, never scored). The held-out upload is in no part of its fold's
  fit: not in the normal equations, not in the IRLS weights or their normalisation, not in the output level.
- One table has one training set. 'all32' rows train on the 31 other uploads; 'excl' rows never train on the faulty pair
  Qqzzn4q-MXg (its own fold, and the all-data table, train on the other 31). The colour outputs of a row are trained on
  the same set as its luminance output.
- Scores are given with the faulty pair not scored (31) and scored (32); both always labelled.
- In-sample scalars: none in the joint rows. The colour spike's reproduction rows keep its in-sample level0 (labelled).

Luminance recipes (v10_table_refit's code: stencil normal equations, CG, finish = low corner takes the (1,1,1) knot,
clip [-1, 0.5], shift so the max is 0; level = pooled median of t - 0.95 L over the fold's training uploads, every 4th
scored pixel):
  v1     ridge 1, smoothing 10, squared loss, all32 (refit row 1);
  row7   absolute error (IRLS, 6 steps, weights 1/max(|r|, 0.01), one global normalisation per step) + near-white
         constraint (active-set penalty, fresh active set each IRLS step as in the refit), excl (refit row 7);
  l1nw32 the same as row7 trained on all32 (not run by the refit spike).

Colour recipes (trained on the luminance recipe's set; ridge 1, smoothing 10, 64^3 cell aggregation, every upload total
weight 1e5; colour tables get the low-corner rule: knots with every index <= 1 carry no colour change):
  a 709cap    today's: log2 chroma table (squared), applied like v9 (chroma moved at constant BT.709 luminance, capped
              so no BT.709 channel goes below 0), clip [-1, 0.5];
  a nocap     the same table, cap removed, then limited to BT.2020 (the 'limit' below);
  a nocap P3  the same, limited to Display P3;
  a ICtCp     two outputs, chroma fitted in ICtCp: log2 |(T, P)| of master / of decode at the master's luminance
              (chroma-ok pixels, else 0), applied as a scale of (Ct, Cp) at constant I, clip [-1, 0.5], limit BT.2020;
  c ...       three outputs [L, dT, dP] ("pinned"): L is the luminance recipe's table; dT, dP are fitted to
              T, P of the master - T, P of the decode rescaled to the master's luminance (T = Ct / 2, BT.2124's).
              Applied: output after L and level -> ICtCp -> (T, P) += (dT, dP) -> back -> rescaled to the luminance it
              had before the shift -> limit. Variants:
                c 2020          squared fit, limited to BT.2020 (unrestricted: only negative BT.2020 light removed);
                c P3 clip       squared fit, limited to P3 afterwards;
                c P3 fit        fitted to the master limited to P3 (target-side limit: the master moved toward neutral at
                                constant luminance until it fits P3), then limited to P3. This is the cheap form of
                                "limit in the loss": the table aims at reachable colours; it is not a nonlinear fit
                                through the clip;
                c 709 clip / c 709 fit   the same with BT.709;
                c L1 2020, c L1 P3 clip, c L1 P3 fit   absolute-error fit of the (dT, dP) vector (IRLS, 6 steps,
                                weights 1 / max(|r|, 1/720) i.e. 1 dE ITP, one global normalisation per step); run
                                on the 'excl' set only (row7 rows), to keep the study near 40 minutes.
  Limit to a gamut G: move toward neutral at constant luminance until no linear channel of G is negative
  (v10_colour.compress). P3 = Display P3 (D65); its matrices are derived from the primaries by a function that reproduces
  fit_youtube_trim.M709_2020 (checked). Colour moves in every recipe keep luminance, so the colour part cannot change the
  luminance error (checked per pixel: 'lumOut' vs 'luminance').

Scoring (joint rows): tone 0.95 (calibrated-v9-youtube's toneTrim), no tone curve (it changes no chromaticity),
output = decode x 2^(0.95 L + level), in nits like the master (HLG at 1000 nits). luminance = mean |t - 0.95 L - level|
(v10_table_refit's unit); colour = 720 |(dT, dP)|, total = dE ITP, chromaUnit = mean |log2 (1 - min/Y) out / master|
(v10_colour.measure). Hue sectors as v10_colour (by the master's hue); skin = master ICtCp hue 104..124 deg (the colour
spike's skin range) and master 1 - min/Y (linear BT.2020) 0.1..0.8 (the saturation range of the colour spike's skin box
sRGB (0.45..1, 0.3..0.85, 0.25..0.75) at those hues: 0.07..0.80, floored at the spike's 0.1 hue threshold); grey input =
SDR code saturation (max - min) / max(max, 0.1) < 0.05.

Sanity rows (each spike's own conventions, 17^3):
  refit row 1 / row 7 (tone 0.95, refit level, 31 scored): expected 0.0849 / 0.0748;
  colour spike (a) / (c) (tone 1, level = median log2 master / output luminance over every 17th row of the 31 training
  uploads, all 32 trained and scored; (c) = [dI, dCt, dCp] on the decode at the in-sample pooled level0, unclipped,
  output limited to BT.2020): expected 7.23 / 5.46. Its (c) also gives the "native" three-output form, whose luminance
  comes from dI (squared loss, no constraint), for the interaction and near-white questions.

Checks on the all-data tables: refit near_white (other two channels on the 17 knots) and an off-knot sweep (moving
channel 0.75..1 at 129 points, the other two on 49 points plus the 16 mid-cells), on the full output luminance (after
the colour shift and the gamut limit); rays from black (fit_youtube_lut.worst_ramp_drop on the luminance table and the
same rays through the full pipeline); grey ramp R' = G' = B' through every colour table (output chroma, dE ITP units).

Usage: python3 -I v10_joint_table.py REPO_ROOT [OUTPUT_JSON]
"""
import sys

sys.dont_write_bytecode = True

import copy  # noqa: E402
import json  # noqa: E402
import os  # noqa: E402
import resource  # noqa: E402
import time  # noqa: E402

import numpy as np  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_lut as lutfit  # noqa: E402
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import v10_colour as vc  # noqa: E402
import v10_table_refit as tr  # noqa: E402

OUTLIER = tr.OUTLIER
TONE = 0.95
FLOOR = fc.CODE_LUMA_FLOOR
BINS = fc.AGGREGATE_BINS
TOTAL = fc.TOTAL_WEIGHT
PEAK = 1000.0
KNOTS = 17
IRLS_STEPS, LUM_FLOOR, COLOUR_FLOOR = 6, 0.01, 1 / 720
SPIKE_SUB = 17
SKIN_HUE, SKIN_SAT = (104.0, 124.0), (0.1, 0.8)
GREY_SAT = 0.05
OOG = (-0.01, -0.05, -0.1)
EXPECT = {'refit row 1 (31 scored)': 0.0849, 'refit row 7 (31 scored)': 0.0748,
          'colour spike (a), colour, 32': 7.2286, 'colour spike (c), colour, 32': 5.4549}
M2020_709 = vc.M2020_709

# columns of the cell-mean targets
COL = {'lum': 0, 'chroma': 1, 'chromaICtCp': 2, 'T': 3, 'P': 4, 'T_P3': 5, 'P_P3': 6, 'T_709': 7, 'P_709': 8,
       'sI': 9, 'sCt': 10, 'sCp': 11}


# --------------------------------------------------------------------------------------------------- gamuts

def rgb_to_xyz(primaries, white=(0.3127, 0.3290)):
    xyz = lambda x, y: np.array([x / y, 1.0, (1 - x - y) / y])  # noqa: E731
    p = np.column_stack([xyz(*c) for c in primaries])
    return p * np.linalg.solve(p, xyz(*white))


PRIMARIES = {'709': ((0.64, 0.33), (0.30, 0.60), (0.15, 0.06)),
             '2020': ((0.708, 0.292), (0.170, 0.797), (0.131, 0.046)),
             'P3': ((0.680, 0.320), (0.265, 0.690), (0.150, 0.060))}
XYZ = {k: rgb_to_xyz(v) for k, v in PRIMARIES.items()}
DERIVED_709_2020 = np.linalg.inv(XYZ['2020']) @ XYZ['709']
M2020_P3 = np.linalg.inv(XYZ['P3']) @ XYZ['2020']
MP3_2020 = np.linalg.inv(M2020_P3)
LP3 = trim.L2020 @ MP3_2020          # P3 luminance weights consistent with the project's BT.2020 ones


def limit(out, gamut):
    """Linear BT.2020 -> moved toward neutral at constant luminance until it fits `gamut` -> linear BT.2020."""
    if gamut == '2020':
        return vc.compress(out, trim.L2020)
    if gamut == 'P3':
        return vc.compress(out @ M2020_P3.T, LP3) @ MP3_2020.T
    return vc.compress(out @ M2020_709.T, trim.L709) @ trim.M709_2020.T


def outside(m, ym):
    """min linear channel / Y of the master in BT.709 and P3."""
    return {'709': (m @ M2020_709.T).min(1) / np.maximum(ym, 1e-12),
            'P3': (m @ M2020_P3.T).min(1) / np.maximum(ym, 1e-12)}


# --------------------------------------------------------------------------------------------------- data

def frame_data(sdr, hdr):
    """forward_check.frame_rows, plus the decode and master (linear BT.2020, relative to the HLG peak) on its rows."""
    predicted = trim.decode_v2(sdr) @ trim.M709_2020.T
    reference = trim.master(hdr)
    yp, ym = predicted @ trim.L2020, reference @ trim.L2020
    x, s = trim.code_luma(sdr), trim.saturation(sdr)
    keep = (ym > 0.5 / 1000) & (yp > 0) & (x > 0.02)
    cp = 1 - predicted.min(-1) / np.maximum(yp, 1e-12)
    cm = 1 - reference.min(-1) / np.maximum(ym, 1e-12)
    ok = keep & (cp > 0.02) & (cm > 0.02)
    rows = np.column_stack([x[keep], s[keep], np.log2(ym[keep] / yp[keep]), ok[keep],
                            np.log2(np.maximum(cm[keep], 1e-6) / np.maximum(cp[keep], 1e-6)), sdr[keep]])
    return rows, predicted[keep], reference[keep]


def tp_of(rgb2020):
    itp = vc.ictcp(rgb2020)
    return 0.5 * itp[:, 1], itp[:, 2]


def decode2020(rgb):
    return (trim.decode_v2(rgb) * PEAK) @ trim.M709_2020.T


class Upload:
    """Per-upload pixels (frame_rows' rows), 64^3 cells, cell means of every target column."""

    def __init__(self, video, frames):
        parts = [frame_data(s, h) for _, s, h in frames]
        rows = np.vstack([p[0] for p in parts])
        d = np.vstack([p[1] for p in parts]) * PEAK
        m = np.vstack([p[2] for p in parts]) * PEAK
        del parts
        self.video = video
        self.frames = len(frames)
        self.rgb = rows[:, 5:8].astype(np.float32)
        self.t = rows[:, 2].astype(np.float32)
        self.c = rows[:, 4].astype(np.float32)
        self.ok = rows[:, 3] > 0.5
        self.use = rows[:, 0] > FLOOR
        self.grey = rows[:, 1] < GREY_SAT
        del rows
        self.m = m.astype(np.float32)
        q = np.minimum((np.clip(self.rgb, 0, 1) * BINS).astype(int), BINS - 1)
        key = (q[:, 0] * BINS + q[:, 1]) * BINS + q[:, 2]
        _, self.inverse, self.counts = np.unique(key, return_inverse=True, return_counts=True)
        self.inverse = self.inverse.astype(np.int32)
        self.nbins = len(self.counts)
        rgb64 = self.rgb.astype(float)
        self.centers = np.column_stack([np.bincount(self.inverse, weights=rgb64[:, c]) / self.counts for c in range(3)])
        self.level_idx = np.flatnonzero(self.use)[::tr.LEVEL_STRIDE]
        # colour targets (float64 from the original frames)
        ym, yd = m @ trim.L2020, d @ trim.L2020
        dm = d * (ym / yd)[:, None]
        tm, pm = tp_of(m)
        td, pd = tp_of(dm)
        cols = np.zeros((len(m), 9))
        cols[:, 0] = np.clip(self.t.astype(float), -1.5, 1.5)
        cols[:, 1] = np.where(self.ok, np.clip(self.c.astype(float), -1.5, 1.5), 0.0)
        cols[:, 2] = np.where(self.ok, np.clip(np.log2(np.maximum(np.hypot(tm, pm), 1e-9) /
                                                       np.maximum(np.hypot(td, pd), 1e-9)), -1.5, 1.5), 0.0)
        cols[:, 3], cols[:, 4] = tm - td, pm - pd
        for k, g in ((5, 'P3'), (7, '709')):
            tg, pg = tp_of(limit(m, g))
            cols[:, k], cols[:, k + 1] = tg - td, pg - pd
        self.tp = cols[:, 3:5].astype(np.float32)          # per-pixel targets for the colour IRLS
        self.tp3 = cols[:, 5:7].astype(np.float32)
        self.means = np.column_stack([np.bincount(self.inverse, weights=cols[:, k]) / self.counts for k in range(9)])
        # Q2 shares on scored pixels
        o = outside(m[self.use], ym[self.use])
        self.oog = {g: [float((o[g] < th).mean()) for th in OOG] for g in o}
        # master labels for scoring
        _, _, cmag, h = vc.tp(vc.ictcp(m))
        sat = 1 - m.min(1) / np.maximum(ym, 1e-12)
        hue = np.degrees(h)
        sector = vc.sector(h, sat >= vc.HUE_CHROMA_MIN)
        self.cat = sector.astype(np.int8)                   # 0..5 hue sectors, 6 neutral
        self.skin = (hue >= SKIN_HUE[0]) & (hue <= SKIN_HUE[1]) & (sat >= SKIN_SAT[0]) & (sat <= SKIN_SAT[1])
        self.sub = np.arange(0, len(m), SPIKE_SUB)

    def add_spike_columns(self, level0):
        d = decode2020(self.rgb.astype(float))
        delta = vc.ictcp(self.m.astype(float)) - vc.ictcp(d * 2.0 ** level0)
        extra = np.column_stack([np.bincount(self.inverse, weights=delta[:, k]) / self.counts for k in range(3)])
        self.means = np.column_stack([self.means, extra])

    def build(self, grid):
        weight = self.counts * (TOTAL / self.counts.sum())
        self.stencil, self.rhs = grid.equations(self.centers, self.means, weight)
        del self.means

    def weighted_equations(self, grid, pixel_weight, targets):
        """Stencil/rhs with per-pixel weights (tr.Upload.irls_equations generalised to several target columns)."""
        wsum = np.bincount(self.inverse, weights=pixel_weight, minlength=self.nbins)
        good = wsum > 0
        rgb64 = self.rgb.astype(float)
        centers = np.column_stack([np.bincount(self.inverse, weights=pixel_weight * rgb64[:, c], minlength=self.nbins)
                                   for c in range(3)])[good] / wsum[good, None]
        means = np.column_stack([np.bincount(self.inverse, weights=pixel_weight * targets[:, k], minlength=self.nbins)
                                 for k in range(targets.shape[1])])[good] / wsum[good, None]
        return grid.equations(centers, means, wsum[good] * (TOTAL / len(self.t)))


def load(root, videos):
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    data, missing = {}, []
    for video in videos:
        frames = []
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] >= 0.9:
                frames.append((index, sdr, hdr))
        if not frames:
            missing.append(video)
            continue
        if not data:      # the row builder equals forward_check.frame_rows
            a = np.vstack([fc.frame_rows(s, h) for _, s, h in frames[:1]])
            b = frame_data(frames[0][1], frames[0][2])[0]
            assert a.shape == b.shape and np.array_equal(a, b)
        data[video] = Upload(video, frames)
        del frames
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data


# --------------------------------------------------------------------------------------------------- fitting

_CONSTRAINTS = {}


def fresh_constraint(grid):
    if grid.n not in _CONSTRAINTS:
        _CONSTRAINTS[grid.n] = tr.Constraint(grid)
    con = copy.copy(_CONSTRAINTS[grid.n])
    con.active = [np.zeros(g.shape, bool) for g in con.g]
    return con


def irls(grid, data, train, xs, target, floor, constrained):
    """Absolute-error IRLS over the (vector) residual; xs: raw solutions per column (warm start)."""
    xs = [x.copy() for x in xs]
    for _ in range(IRLS_STEPS):
        weights = {}
        for v in train:
            u = data[v]
            pred = np.column_stack([tr.table_at(x, u.centers) for x in xs])[u.inverse]
            r = np.sqrt(((target(u) - pred) ** 2).sum(1))
            weights[v] = 1 / np.maximum(r, floor)
        scale = np.mean(np.concatenate(list(weights.values())))
        stencil, rhs = None, None
        for v in train:
            s, r = data[v].weighted_equations(grid, weights[v] / scale, target(data[v]))
            stencil = s if stencil is None else stencil + s
            rhs = r if rhs is None else rhs + r
        del weights
        for k in range(len(xs)):
            if constrained:
                xs[k] = tr.solve_lum(grid, stencil, rhs[:, k], tr.RIDGE, tr.SMOOTH, xs[k], fresh_constraint(grid))
            else:
                xs[k] = tr.solve(grid, stencil, rhs[:, k], x0=xs[k])
    return xs


def low_corner(x, n):
    v = x.reshape(n, n, n).copy()
    v[:2, :2, :2] = 0.0
    return v.ravel()


def finish_lum(x, n):
    return tr.finish(x, np.zeros_like(x), n)[0]


def finish_chroma(x, n):
    return tr.finish(np.zeros_like(x), x, n)[1]


def train_of(videos, held, which):
    return [v for v in videos if v != held and not (which == 'excl' and v == OUTLIER)]


def fit_all(grid, data, videos, l1_colour_sets, log):
    """Per training set, per fold (held-out upload, or None for all data): finished tables."""
    n = grid.n
    tables = {'all32': {}, 'excl': {}}
    timing = {}
    for which in ('all32', 'excl'):
        base = [v for v in videos if not (which == 'excl' and v == OUTLIER)]
        s_all = sum(data[v].stencil for v in base)
        r_all = sum(data[v].rhs for v in base)
        prev = {}
        t0 = time.time()
        clock = {'squared': 0.0, 'lumIRLS': 0.0, 'colourIRLS': 0.0}
        for held in videos + [None]:
            train = train_of(videos, held, which)
            if held is None and which == 'excl' and OUTLIER in tables[which]:
                tables[which][None] = tables[which][OUTLIER]      # same training uploads: same fit
                continue
            if held is None or held not in base:
                s, r = s_all, r_all
            else:
                s, r = s_all - data[held].stencil, r_all - data[held].rhs
            assert held not in train
            t1 = time.time()
            cols = [COL[k] for k in ('lum', 'chroma', 'chromaICtCp', 'T', 'P', 'T_P3', 'P_P3', 'T_709', 'P_709')]
            if which == 'all32':
                cols += [COL['sI'], COL['sCt'], COL['sCp']]
            raw = {}
            for c in cols:
                raw[c] = tr.solve(grid, s, r[:, c], x0=prev.get(c))
                prev[c] = raw[c]
            clock['squared'] += time.time() - t1
            entry = {'chroma': finish_chroma(raw[1], n), 'chromaICtCp': finish_chroma(raw[2], n),
                     'TP': (low_corner(raw[3], n), low_corner(raw[4], n)),
                     'TP_P3': (low_corner(raw[5], n), low_corner(raw[6], n)),
                     'TP_709': (low_corner(raw[7], n), low_corner(raw[8], n))}
            t1 = time.time()
            lum_target = lambda u: np.clip(u.t.astype(float), -1.5, 1.5)[:, None]  # noqa: E731
            l1 = irls(grid, data, train, [raw[0]], lum_target, LUM_FLOOR, True)[0]
            clock['lumIRLS'] += time.time() - t1
            if which == 'all32':
                entry['lum'] = {'v1': finish_lum(raw[0], n), 'l1nw32': finish_lum(l1, n)}
                entry['spikeTwo'] = (finish_lum(raw[0], n), finish_chroma(raw[1], n))
                entry['spikeC'] = np.column_stack([raw[9], raw[10], raw[11]])
            else:
                entry['lum'] = {'row7': finish_lum(l1, n)}
            if which in l1_colour_sets:
                t1 = time.time()
                xs = irls(grid, data, train, [raw[3], raw[4]], lambda u: u.tp.astype(float), COLOUR_FLOOR, False)
                entry['TP_L1'] = (low_corner(xs[0], n), low_corner(xs[1], n))
                xs = irls(grid, data, train, [raw[5], raw[6]], lambda u: u.tp3.astype(float), COLOUR_FLOOR, False)
                entry['TP_P3_L1'] = (low_corner(xs[0], n), low_corner(xs[1], n))
                clock['colourIRLS'] += time.time() - t1
            entry['train'] = train
            tables[which][held] = entry
            log(f'  fit {which} fold {held}: {time.time() - t0:.0f} s')
        timing[which] = {k: round(v, 1) for k, v in clock.items()}
    return tables, timing


# --------------------------------------------------------------------------------------------------- applying

class Lookup:
    """Trilinear lookups at fixed pixels."""

    def __init__(self, rgb, n):
        self.index, self.w = fc._corners(np.asarray(rgb, float), n)

    def __call__(self, table):
        return np.einsum('pk,pk->p', self.w, table[self.index])


def lum_level(data, train, lum):
    res = []
    n = round(len(lum) ** (1 / 3))
    for v in train:
        u = data[v]
        idx = u.level_idx
        res.append(u.t[idx] - TONE * Lookup(u.rgb[idx], n)(lum))
    return float(np.median(np.concatenate(res)))


def shift_tp(out, dt, dp, scale=None):
    """(T, P) += (dt, dp) (or *= scale) in ICtCp, then back to the luminance it had."""
    y = out @ trim.L2020
    itp = vc.ictcp(out)
    if scale is None:
        itp[:, 1] += 2 * dt
        itp[:, 2] += dp
    else:
        itp[:, 1:] *= scale[:, None]
    new = vc.ictcp_inverse(itp)
    yn = new @ trim.L2020
    good = (yn > 1e-9) & (y > 0)
    return np.where(good[:, None], new * (y / np.where(good, yn, 1.0))[:, None], out)


COLOUR_ROWS = [  # name, (table, how, gamut)
    ('a 709cap', ('chroma', 'v9', '709')),
    ('a nocap', ('chroma', 'nocap', '2020')),
    ('a nocap P3', ('chroma', 'nocap', 'P3')),
    ('a ICtCp', ('chromaICtCp', 'scale', '2020')),
    ('c 2020', ('TP', 'shift', '2020')),
    ('c P3 clip', ('TP', 'shift', 'P3')),
    ('c P3 fit', ('TP_P3', 'shift', 'P3')),
    ('c 709 clip', ('TP', 'shift', '709')),
    ('c 709 fit', ('TP_709', 'shift', '709')),
    ('c L1 2020', ('TP_L1', 'shift', '2020')),
    ('c L1 P3 clip', ('TP_L1', 'shift', 'P3')),
    ('c L1 P3 fit', ('TP_P3_L1', 'shift', 'P3')),
]
LUM_ROWS = [('v1', 'all32'), ('row7', 'excl'), ('l1nw32', 'all32')]
BASELINE = 'v1 | a 709cap'


def apply_colour(spec, entry, look, d709, L, level):
    """Output (linear BT.2020 nits) of one colour recipe after luminance table L (values at the pixels) and level."""
    table, how, gamut = spec
    gain = 2.0 ** (TONE * L + level)
    if how == 'v9':
        return (vc.v9_trim(d709, L, look(entry[table]), tone=TONE) * 2.0 ** level) @ trim.M709_2020.T
    if how == 'nocap':
        toned = d709 * gain[:, None]
        y = toned @ trim.L709
        out709 = y[:, None] + (toned - y[:, None]) * (2.0 ** look(entry[table]))[:, None]
        return limit(out709 @ trim.M709_2020.T, gamut)
    out = (d709 @ trim.M709_2020.T) * gain[:, None]
    if how == 'scale':
        return limit(shift_tp(out, None, None, 2.0 ** look(entry[table])), gamut)
    dt, dp = entry[table]
    return limit(shift_tp(out, look(dt), look(dp)), gamut)


# --------------------------------------------------------------------------------------------------- scoring

CATS = ('reds/skin', 'yellows', 'greens', 'cyans', 'blues', 'magentas', 'neutral', 'skin', 'grey input')
HEAD = ('luminance', 'colour', 'total', 'lumOut', 'chromaUnitSum', 'okCount', 'count')
DE_EDGES = np.linspace(0, 200, 4001)
ADD_EDGES = np.linspace(-40, 60, 2001)


def cat_index(u, s):
    cats = [u.cat[s] == k for k in range(7)] + [u.skin[s], u.grey[s]]
    return cats


def score(data, videos, tables, levels, log):
    rows = [f'{lr} | {cr}' for lr, which in LUM_ROWS for cr, spec in COLOUR_ROWS if spec[0] in tables[which][videos[0]]]
    head = {r: np.zeros((len(videos), len(HEAD))) for r in rows}
    cat = {r: np.zeros((len(videos), len(CATS), 3)) for r in rows}           # colour sum, total sum, count
    hist = {r: {k: np.zeros((2, len(CATS), len(DE_EDGES) - 1)) for k in ('dE', 'dEcolour')} for r in rows}
    added = {r: np.zeros((2, len(ADD_EDGES) - 1)) for r in rows}
    spike = {k: np.zeros((len(videos), len(HEAD))) for k in ('colour spike (a)', 'colour spike (c)')}
    for vi, v in enumerate(videos):
        t0 = time.time()
        u = data[v]
        rgb = u.rgb.astype(float)
        d709 = trim.decode_v2(rgb) * PEAK
        d = d709 @ trim.M709_2020.T
        m = u.m.astype(float)
        info = vc.master_info(m, d, rgb)
        s = info['score']
        assert np.array_equal(s, u.use)
        cats = cat_index(u, s)
        look = Lookup(rgb, KNOTS)
        base_itp = None
        include = (v != OUTLIER)
        weight = 1.0 / s.sum()
        for lr, which in LUM_ROWS:
            entry = tables[which][v]
            L = look(entry['lum'][lr])
            level = levels[which][v][lr]
            lum_unit = float(np.mean(np.abs(u.t[s] - TONE * L[s] - level)))
            for cr, spec in COLOUR_ROWS:
                row = f'{lr} | {cr}'
                if row not in head:
                    continue
                out = apply_colour(spec, entry, look, d709, L, level)
                mm = vc.measure(out, info)[s]
                head[row][vi] = [lum_unit, mm[:, vc.MI['colour']].mean(), mm[:, vc.MI['total']].mean(),
                                 mm[:, vc.MI['lum']].mean(), mm[:, vc.MI['chromaUnit']].sum(),
                                 mm[:, vc.MI['ok']].sum(), len(mm)]
                for k, sel in enumerate(cats):
                    cat[row][vi, k] = [mm[sel, vc.MI['colour']].sum(), mm[sel, vc.MI['total']].sum(), sel.sum()]
                itp = vc.ictcp(out[s])
                if row == BASELINE:
                    base_itp = itp
                    continue
                assert base_itp is not None
                dI = itp[:, 0] - base_itp[:, 0]
                dT = 0.5 * (itp[:, 1] - base_itp[:, 1])
                dP = itp[:, 2] - base_itp[:, 2]
                de, dec = 720 * np.sqrt(dI ** 2 + dT ** 2 + dP ** 2), 720 * np.hypot(dT, dP)
                for k, sel in enumerate(cats):
                    for key, val in (('dE', de), ('dEcolour', dec)):
                        h = np.histogram(np.clip(val[sel], 0, DE_EDGES[-1] - 1e-9), DE_EDGES)[0] * weight
                        hist[row][key][0, k] += h
                        if include:
                            hist[row][key][1, k] += h
                g = cats[-1]
                ca = 720 * np.hypot(0.5 * itp[g, 1], itp[g, 2])
                cb = 720 * np.hypot(0.5 * base_itp[g, 1], base_itp[g, 2])
                h = np.histogram(np.clip(ca - cb, ADD_EDGES[0], ADD_EDGES[-1] - 1e-9), ADD_EDGES)[0] * weight
                added[row][0] += h
                if include:
                    added[row][1] += h
        # colour spike reproduction rows (tone 1, its levels, all32)
        entry = tables['all32'][v]
        lum, chroma = entry['spikeTwo']
        out = vc.v9_trim(d709, look(lum), look(chroma)) * 2.0 ** levels['all32'][v]['spike a']
        mm = vc.measure(out @ trim.M709_2020.T, info)[s]
        spike['colour spike (a)'][vi] = [mm[:, vc.MI['lum']].mean(), mm[:, vc.MI['colour']].mean(),
                                         mm[:, vc.MI['total']].mean(), mm[:, vc.MI['lum']].mean(),
                                         mm[:, vc.MI['chromaUnit']].sum(), mm[:, vc.MI['ok']].sum(), len(mm)]
        delta = np.column_stack([look(entry['spikeC'][:, k]) for k in range(3)])
        out = vc.compress(vc.ictcp_inverse(vc.ictcp(d * 2.0 ** levels['level0']) + delta), trim.L2020)
        mm = vc.measure(out * 2.0 ** levels['all32'][v]['spike c'], info)[s]
        spike['colour spike (c)'][vi] = [mm[:, vc.MI['lum']].mean(), mm[:, vc.MI['colour']].mean(),
                                         mm[:, vc.MI['total']].mean(), mm[:, vc.MI['lum']].mean(),
                                         mm[:, vc.MI['chromaUnit']].sum(), mm[:, vc.MI['ok']].sum(), len(mm)]
        del info, look, d709, d, m, rgb
        log(f'  scored {v} ({vi + 1}/{len(videos)}) {time.time() - t0:.1f} s, {rss()} GB')
    return rows, head, cat, hist, added, spike


def spike_levels(data, train, lum, chroma, spike_c, level0):
    """The colour spike's levels: median log2 master / output luminance over every 17th row of the training uploads."""
    ya, yc, ym = [], [], []
    for v in train:
        u = data[v]
        rgb = u.rgb[u.sub].astype(float)
        d709 = trim.decode_v2(rgb) * PEAK
        d = d709 @ trim.M709_2020.T
        look = Lookup(rgb, KNOTS)
        ya.append(vc.v9_trim(d709, look(lum), look(chroma)) @ trim.L709)
        delta = np.column_stack([look(spike_c[:, k]) for k in range(3)])
        yc.append(vc.compress(vc.ictcp_inverse(vc.ictcp(d * 2.0 ** level0) + delta), trim.L2020) @ trim.L2020)
        ym.append(u.m[u.sub].astype(float) @ trim.L2020)
    ya, yc, ym = (np.concatenate(x) for x in (ya, yc, ym))
    return (float(np.median(np.log2(ym / np.maximum(ya, 1e-12)))),
            float(np.median(np.log2(ym / np.maximum(yc, 1e-12)))))


# --------------------------------------------------------------------------------------------------- checks

def others_grid():
    return np.unique(np.concatenate([np.linspace(0, 1, 49), (np.arange(16) + 0.5) / 16]))


def near_white_full(y_of):
    """Worst relative fall of output luminance as one channel rises 0.75 -> 1 (129 points), the other two on the
    off-knot grid. y_of(rgb) -> luminance."""
    v = np.linspace(tr.TOP, 1, 129)
    others = others_grid()
    a, b = np.meshgrid(others, others, indexing='ij')
    a, b = a.ravel(), b.ravel()
    worst, where = 0.0, None
    for axis in range(3):
        rest = [c for c in range(3) if c != axis]
        for chunk in np.array_split(np.arange(len(a)), 8):
            rgb = np.empty((len(chunk), v.size, 3))
            rgb[:, :, axis] = v[None, :]
            rgb[:, :, rest[0]] = a[chunk, None]
            rgb[:, :, rest[1]] = b[chunk, None]
            y = y_of(rgb.reshape(-1, 3)).reshape(len(chunk), v.size)
            peak = np.maximum.accumulate(y, axis=1)
            fall = (peak - y) / np.maximum(peak, 1e-12)
            k = np.unravel_index(np.argmax(fall), fall.shape)
            if fall[k] > worst:
                worst = float(fall[k])
                where = rgb[k[0], k[1]].round(4).tolist()
    return {'worstFall': worst, 'at': where}


def rays_full(y_of):
    """fit_youtube_lut.worst_ramp_drop's rays from black, through y_of."""
    v = np.linspace(0, 1, 1024)[:, None]
    worst = 0.0
    for dvec in [(1, 1, 1), (1, 0, 0), (0, 1, 0), (0, 0, 1), (1, 1, 0), (0, 1, 1), (1, 0, 1)]:
        for sat in ((0.0,) if dvec == (1, 1, 1) else (0.5, 1.0)):
            y = y_of(v * (1 - sat * (1 - np.array(dvec, float))))
            peak = np.maximum.accumulate(y)
            worst = max(worst, float(((peak - y) / np.maximum(peak, 1e-12)).max()))
    return worst


def pipeline(entry, lum, spec, level):
    def out_of(rgb):
        rgb = np.clip(np.asarray(rgb, float).reshape(-1, 3), 0, 1)
        d709 = trim.decode_v2(rgb) * PEAK
        look = Lookup(rgb, KNOTS)
        return apply_colour(spec, entry, look, d709, look(lum), level)
    return out_of


def checks(tables, levels, level0):
    out = {}
    for lr, which in LUM_ROWS:
        entry = tables[which][None]
        lum = entry['lum'][lr]
        out[lr] = {'refitNearWhite': tr.near_white(lum), 'raysFromBlackTable': lutfit.worst_ramp_drop(
            {'knots': KNOTS, 'luminance': lum, 'chroma': np.zeros_like(lum)})}
        out[lr]['colour'] = {}
        for cr, spec in COLOUR_ROWS:
            if spec[0] not in entry:
                continue
            f = pipeline(entry, lum, spec, levels[which][None][lr])
            y_of = lambda rgb, f=f: f(rgb) @ trim.L2020  # noqa: E731
            grey = np.linspace(0, 1, 257)[:, None].repeat(3, 1)
            g = f(grey)
            gt, gp = tp_of(g)
            gc = 720 * np.hypot(gt, gp)
            res = {'nearWhiteOffKnot': near_white_full(y_of), 'raysFromBlack': rays_full(y_of),
                   'greyRampChromaMax': float(gc.max()), 'greyRampChromaAtCode': float(grey[np.argmax(gc), 0]),
                   'greyRampChromaMedian': float(np.median(gc))}
            if spec[0].startswith('TP'):
                dt, dp = entry[spec[0]]
                res['tableMaxShiftDE'] = float(720 * np.hypot(dt, dp).max())
            out[lr]['colour'][cr] = res
    # native three-output form: the colour spike's (c), luminance from dI
    entry = tables['all32'][None]
    sc = entry['spikeC']

    def native(rgb):
        rgb = np.clip(np.asarray(rgb, float).reshape(-1, 3), 0, 1)
        d = decode2020(rgb)
        look = Lookup(rgb, KNOTS)
        delta = np.column_stack([look(sc[:, k]) for k in range(3)])
        return vc.compress(vc.ictcp_inverse(vc.ictcp(d * 2.0 ** level0) + delta), trim.L2020) @ trim.L2020
    out['native (c), colour spike form'] = {'nearWhiteOffKnot': near_white_full(native), 'raysFromBlack': rays_full(native)}
    return out


# --------------------------------------------------------------------------------------------------- summary

def rss():
    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2 ** 30, 2)


def quant(h, edges, qs=(0.5, 0.95, 0.99)):
    total = h.sum()
    if total <= 0:
        return None
    cum = np.cumsum(h) / total
    return [round(float(edges[1:][min(np.searchsorted(cum, q), len(h) - 1)]), 3) for q in qs]


def summarise(videos, rows, head, cat, hist, added, spike):
    inc = {'31 (pair not scored)': np.array([v != OUTLIER for v in videos]), '32 (all scored)': np.ones(len(videos), bool)}
    table = {}
    for r in list(rows) + list(spike):
        hd = head[r] if r in head else spike[r]
        e = {}
        for key, sel in inc.items():
            h = hd[sel]
            e[key] = {'luminance': float(h[:, 0].mean()), 'colour': float(h[:, 1].mean()),
                      'total': float(h[:, 2].mean()), 'lumOut': float(h[:, 3].mean()),
                      'chromaUnit': float(np.mean(h[:, 4] / np.maximum(h[:, 5], 1)))}
        table[r] = e
    base = table[BASELINE]
    for r in table:
        for key, sel in inc.items():
            e = table[r][key]
            for m in ('luminance', 'colour', 'total', 'chromaUnit'):
                e[f'{m}VsBaseline'] = e[m] / base[key][m] - 1
            if r in head:
                e['uploadsColourWorse5pct'] = [v for v, s_, a, b in zip(videos, sel, head[r][:, 1], head[BASELINE][:, 1])
                                               if s_ and a > 1.05 * b]
                e['uploadsTotalWorse5pct'] = [v for v, s_, a, b in zip(videos, sel, head[r][:, 2], head[BASELINE][:, 2])
                                              if s_ and a > 1.05 * b]
                e['uploadsLuminanceWorse5pct'] = [v for v, s_, a, b in zip(videos, sel, head[r][:, 0],
                                                                         head[BASELINE][:, 0]) if s_ and a > 1.05 * b]
    sectors = {}
    for r in rows:
        sectors[r] = {}
        for key, sel in inc.items():
            c = cat[r][sel]
            w = 1.0 / head[r][sel][:, 6]
            wc = np.einsum('u,uk->k', w, c[:, :, 2])
            col = np.einsum('u,uk->k', w, c[:, :, 0]) / np.maximum(wc, 1e-12)
            tot = np.einsum('u,uk->k', w, c[:, :, 1]) / np.maximum(wc, 1e-12)
            sectors[r][key] = {name: {'pixelShare': float(wc[k] / sel.sum()), 'colour': float(col[k]),
                                      'total': float(tot[k])} for k, name in enumerate(CATS)}
            # per upload, per category: uploads where this row's colour error is > 1.10 x baseline's (>= 200 pixels)
            b = cat[BASELINE][sel]
            worse = {}
            for k, name in enumerate(CATS):
                enough = (c[:, k, 2] >= 200)
                ratio = np.where(enough, (c[:, k, 0] / np.maximum(c[:, k, 2], 1)) /
                                 np.maximum(b[:, k, 0] / np.maximum(b[:, k, 2], 1), 1e-12), np.nan)
                vs = np.array(videos)[sel]
                worse[name] = {str(vs[i]): round(float(ratio[i]), 3) for i in np.flatnonzero(ratio > 1.10)}
            sectors[r][key]['uploadsColourWorse10pctBySector'] = worse
    change = {}
    for r in hist:
        change[r] = {}
        for j, key in enumerate(('32 (all scored)', '31 (pair not scored)')):
            change[r][key] = {m: {name: quant(hist[r][m][j, k], DE_EDGES) for k, name in enumerate(CATS)}
                              for m in hist[r]}
            change[r][key]['dE']['all'] = quant(hist[r]['dE'][j, :7].sum(0), DE_EDGES)
            change[r][key]['dEcolour']['all'] = quant(hist[r]['dEcolour'][j, :7].sum(0), DE_EDGES)
            change[r][key]['greyInputChromaAdded'] = quant(added[r][j], ADD_EDGES)
    return table, sectors, change


# --------------------------------------------------------------------------------------------------- main

def run(root, output, subset=None):
    began = time.time()
    log = lambda msg: print(f'[{time.time() - began:6.0f} s] {msg}', flush=True)  # noqa: E731
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    videos = sorted({p['video'] for p in manifest['pairs'] if p['split'] == 'tune'})
    assert len(videos) == 32 and OUTLIER in videos
    if subset:
        videos = videos[:subset]
    gamut_check = float(np.abs(DERIVED_709_2020 - trim.M709_2020).max())
    log(f'derived 709->2020 vs fit_youtube_trim.M709_2020: max abs {gamut_check:.2e}')
    assert gamut_check < 2e-4
    data = load(root, videos)
    log(f'{len(data)} uploads, {sum(len(u.t) for u in data.values())} rows, {rss()} GB')
    level0 = float(np.median(np.concatenate([u.t.astype(float) for u in data.values()])))
    grid = tr.Grid(KNOTS)
    for u in data.values():
        u.add_spike_columns(level0)
        u.build(grid)
    log(f'equations built, level0 {level0:.4f}, {rss()} GB')
    tables, fit_timing = fit_all(grid, data, videos, ('excl',), log)
    log(f'fits done {fit_timing}, {rss()} GB')
    levels = {'level0': level0, 'all32': {}, 'excl': {}}
    for which in ('all32', 'excl'):
        for held, entry in tables[which].items():
            levels[which][held] = {lr: lum_level(data, entry['train'], entry['lum'][lr]) for lr in entry['lum']}
            if which == 'all32':
                a, c = spike_levels(data, entry['train'], *entry['spikeTwo'], entry['spikeC'], level0)
                levels[which][held].update({'spike a': a, 'spike c': c})
    log(f'levels done, {rss()} GB')
    rows, head, cat, hist, added, spike = score(data, videos, tables, levels, log)
    table, sectors, change = summarise(videos, rows, head, cat, hist, added, spike)
    log('scored; checks on the all-data tables')
    with np.errstate(invalid='ignore', divide='ignore'):
        chk = checks(tables, levels, level0)
    inc31 = np.array([v != OUTLIER for v in videos])
    oog = {g: {f'min/Y < {th}': {'31': float(np.mean([data[v].oog[g][i] for v in videos if v != OUTLIER])),
                                 '32': float(np.mean([data[v].oog[g][i] for v in videos]))}
               for i, th in enumerate(OOG)} for g in ('709', 'P3')}
    key = '31 (pair not scored)'
    p3 = {}
    for lr, _ in LUM_ROWS:
        c709 = table[f'{lr} | c 709 clip'][key]['colour']
        for pre in ('c ', 'c L1 '):
            names = [f'{lr} | {pre}{k}' for k in ('2020', 'P3 clip', 'P3 fit')]
            if not all(n in table for n in names):
                continue
            free, cp3c, cp3f = (table[n][key]['colour'] for n in names)
            p3[f'{lr} | {pre.strip()}'] = {
                'gainLeaving709': c709 - free,
                'survivesP3clip': (c709 - cp3c) / (c709 - free), 'survivesP3fit': (c709 - cp3f) / (c709 - free),
                'note': '(colour of c 709 clip - colour of P3 row) / (c 709 clip - c 2020), 31 scored'}
    sanity = {
        'derived709to2020MaxAbs': gamut_check,
        'refit row 1 (31 scored)': table['v1 | a 709cap'][key]['luminance'],
        'refit row 7 (31 scored)': table['row7 | a 709cap'][key]['luminance'],
        'refit row 1 (32 scored)': table['v1 | a 709cap']['32 (all scored)']['luminance'],
        'refit row 7 (32 scored)': table['row7 | a 709cap']['32 (all scored)']['luminance'],
        'colour spike (a), colour, 32': table['colour spike (a)']['32 (all scored)']['colour'],
        'colour spike (c), colour, 32': table['colour spike (c)']['32 (all scored)']['colour'],
        'colour spike (a), total / lum / chromaUnit, 32': [table['colour spike (a)']['32 (all scored)'][m]
                                                          for m in ('total', 'lumOut', 'chromaUnit')],
        'colour spike (c), total / lum / chromaUnit, 32': [table['colour spike (c)']['32 (all scored)'][m]
                                                          for m in ('total', 'lumOut', 'chromaUnit')],
        'expected': EXPECT,
        'colourLeavesLuminanceAlone_maxAbs(lumOut - luminance) over rows, 32': max(
            abs(table[r]['32 (all scored)']['lumOut'] - table[r]['32 (all scored)']['luminance']) for r in rows)}
    document = {
        'version': 'v10-joint-table-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
        'uploads': videos, 'faultyPair': OUTLIER, 'knots': KNOTS,
        'heldOut': 'leave one upload out for every row; the held-out upload is in no part of its fold\'s fit or level. '
                   'Rows named row7 (and their colour tables) never train on the faulty pair; v1 and l1nw32 rows train '
                   'on it. Scores given with it not scored (31) and scored (32).',
        'units': {'luminance': 'mean |t - 0.95 L - level| (v10_table_refit), code luma > 0.03, per upload then mean',
                  'colour': '720 |(dT, dP)| (dE ITP colour part), per upload then mean',
                  'total': 'dE ITP', 'chromaUnit': 'mean |log2 (1 - min/Y) out / master| over chroma-ok pixels',
                  'lumOut': 'mean |log2 Y out / Y master| of the final output (equals luminance when colour keeps Y)'},
        'skin': {'hueDeg': SKIN_HUE, 'saturation(1-min/Y, BT.2020, master)': SKIN_SAT, 'classifiedBy': 'master'},
        'greyInput': f'SDR code saturation < {GREY_SAT}', 'sanity': sanity, 'rows': table,
        'sectors': sectors, 'changeVsBaseline': {'baseline': BASELINE, 'note': 'per-pixel difference between the row\'s '
                                                 'held-out output and the baseline\'s held-out output, upload-equal; '
                                                 '[p50, p95, p99]; greyInputChromaAdded = 720 (C_row - C_baseline) on '
                                                 'grey-input pixels', **change},
        'outsideGamut': oog, 'p3Survival': p3, 'checks': chk,
        'perUpload': {r: {m: [round(float(x), 5) for x in head[r][:, i]] for i, m in enumerate(HEAD[:4])} for r in rows},
        'levels': {w: {str(h): l for h, l in levels[w].items()} for w in ('all32', 'excl')}, 'level0': level0,
        'settings': {'irlsSteps': IRLS_STEPS, 'lumFloor': LUM_FLOOR, 'colourFloor': COLOUR_FLOOR, 'ridge': tr.RIDGE,
                     'smooth': tr.SMOOTH, 'top': tr.TOP, 'mu': tr.MU, 'margin': tr.MARGIN},
        'fitTiming': fit_timing, 'peakRSSGB': rss(), 'seconds': round(time.time() - began)}
    json.dump(document, open(output, 'w'), indent=1, default=float)
    log(f'written {output}, peak RSS {rss()} GB')
    print(json.dumps(sanity, indent=1, default=float))
    print(f'{"row":28s} lum31  col31  tot31  chr31 | lum32  col32')
    for r, e in table.items():
        a, b = e['31 (pair not scored)'], e['32 (all scored)']
        print(f'{r:28s} {a["luminance"]:.4f} {a["colour"]:.3f} {a["total"]:.3f} {a["chromaUnit"]:.4f} | '
              f'{b["luminance"]:.4f} {b["colour"]:.3f}')
    return document


def main():
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-joint-table-v1.json'
    run(root, output)


if __name__ == '__main__':
    main()
