"""Colour spike (v10 research, Tune only, cached frames only; nothing is decoded).

Does a table with a third output (hue, or a full three-output colour table in a perceptual space) remove enough of
calibrated-v9-youtube's colour error to be worth building?

Frames: the trim fit's cache (.build/tmp/youtube-trim-fit/), 9 per Tune upload of youtube-4k-v3
(data_video/youtube-4k-v3/manifest.json, split 'tune', 32 uploads), 256x144 R'G'B' 16-bit, area-downscaled from 4K.
A frame pair whose luma planes correlate below 0.9 is dropped, as in the fits. Rows are the fits' (master above 0.5
nits, decode > 0, code luma > 0.02); every score uses code luma > 0.03. Every upload has the same weight (per-upload
mean, then mean over uploads; pooled breakdowns weight each pixel 1 / its upload's pixel count). The script stops if
the cache is missing for an upload; it never decodes.

Colour space and units: master = fit_youtube_trim.master (HLG display light, 1000-nit peak) x 1000 nits, linear
BT.2020. ICtCp per BT.2100 (PQ), dE ITP per BT.2124: 720 * sqrt(dI^2 + dT^2 + dP^2), T = Ct / 2. Parts:
- luminance part 720 |dI|; colour part 720 sqrt(dT^2 + dP^2) on the outputs as produced (the kill-line metric; a
  luminance error leaks into it because Ct/Cp scale with intensity);
- cross-check: colour part with the output rescaled to the master's luminance (chromaticity kept);
- the colour part split exactly in the (T, P) plane: chroma C = |(T, P)|, hue h = atan2(P, T);
  dC = C_out - C_master, dH = 2 sqrt(C_out C_master) sin(dh / 2), dT^2 + dP^2 = dC^2 + dH^2. Hue in degrees is
  weighted by the master's chroma and counted only where the master's 1 - min/Y >= 0.1.
- the project's chroma unit: mean |log2 (1 - min/Y of output) / (1 - min/Y of master)|, linear BT.2020, on pixels
  where both decode and master exceed 0.02 (fit_youtube_trim); the luminance unit: mean |log2 Y_out / Y_master|.
Hue sectors: nearest of the ICtCp hues of the BT.709 primaries and secondaries (at 50 nits): reds/skin, yellows,
greens, cyans, blues, magentas (skin tones, sRGB (0.45..1, 0.3..0.85, 0.25..0.75), sit at 104-124 deg, inside the red
sector, whose boundary with yellow is at 132 deg); 'neutral' = master 1 - min/Y < 0.1 (Q1: by the master's hue; Q3: by the decode's).

v9's colour, ported (SDRToHDR.metal youtubeTrim / linearizeSignal / transformSignalRGB): youtube-hlg-v2 decode in
linear BT.709; x exp2(0.95 L); colour moved from neutral at constant BT.709 luminance by exp2(1.0 C), capped at
Y / (Y - min) so no BT.709 channel goes below 0, then max(., 0); the tone curve (sceneRelativeV4, v6's values) and the
output level are one scalar gain per pixel (steady state of each frame, v10_onscreen.proxy_state); then BT.709 ->
BT.2020. Left out: the saturationCompensation mix toward luminance above curve output 1 (its largest value is
recorded as 'saturationCompensationMax': 0 on these frames, since v9's curve output stays below 1 here; at most
about 3e-4 of the way to neutral at the curve's maximum 1.178), gamut compression and the output clamp
(never active: the real peak 5.73x is below the 8.03x ceiling), chroma expansion (1 for v9), skin and area
protection (off in preset settings). The curve keeps 1 - min/Y; it changes Ct/Cp only through intensity.

Questions and rows:
Q1 v9's colour error (in-sample: the table was fitted on these uploads) and the held-out two-output table (a) below,
   broken down by master saturation band, master hue sector, master brightness band.
Q2 master pixels outside BT.709 (min of linear BT.709 / Y < -0.01, -0.05, -0.1), by sector and brightness; their
   excursion (dE ITP colour part between the master and the master moved toward neutral at constant luminance until
   it fits BT.709; not a strict lower bound, since the nearest BT.709 colour can differ in hue); v9's error there.
Q3 per upload and decoded-hue sector: chroma-weighted (C_master * C_decode) circular mean of the signed hue error of
   the decode (at the master's luminance; v9 does not rotate hue); mean, SD and sign agreement across uploads, against
   the frame-noise SD from even/odd frame halves.
Q4 held out, leave one upload out (fitted on 31 Tune uploads, scored on the 32nd; nothing of the held-out upload is
   used except the scalar level0 below), one recipe for all rows: 17^3 trilinear tables over SDR R'G'B', 64^3 cell
   aggregation, ridge 1, second-difference smoothing 10, each upload total weight 1e5 (fit_youtube_lut's v1 recipe):
   (a) two outputs [log2 luminance, log2 chroma], clipped [-1, 0.5] with v1's low-corner rule, applied like v9 at
       tone 1, chroma 1 (no tone curve: it changes no chromaticity);
   (b) (a) plus a hue rotation of (T, P) at constant I, target master hue - decode hue (at the master's luminance),
       weighted by C_master * C_decode, clipped to +-0.5 rad;
   (c) three outputs: master ICtCp - ICtCp of the decode at a pooled level0 (median log2 luminance residual of all 32
       uploads, the one in-sample scalar);
   (c2) three outputs: log2 of master / decode per linear BT.2020 channel (channels floored at 0.01 Y), clipped +-1.5.
   (b), (c), (c2) may leave BT.709 (the share is recorded); a negative BT.2020 channel is moved to neutral at constant
   luminance. Attribution rows, not part of the kill line: (b709), (c709) = (b), (c) moved toward neutral at constant
   luminance until they fit BT.709, to separate what hue/chroma correction gains inside BT.709 from leaving it. Every row then gets one output level: the median log2 luminance residual of the 31 training uploads
   (every 17th row). The same rows at 9^3, trained with and without the outlier, are robustness checks.
   Kill line (declared before running): the idea fails unless (b), (c) or (c2) at 17^3 lowers the held-out colour part
   of dE ITP (mean over all 32 uploads) by at least 3% against (a) while its luminance error rises by at most 1%.
Visibility: per-pixel dE ITP and hue angle between (a)'s output and each candidate's, by master hue sector.
Outlier: Qqzzn4q-MXg; every headline is given with and without it (removed from scoring; at 9^3 also from training).
Sanity: ICtCp at 203-nit white (Ct = Cp = 0, PQ(203) ~ 0.58); the known chroma numbers on the 26 youtube-4k-v2 Tune
uploads of forward-check-v1.json (decode 0.2756, trim v1 0.1730, 17^3 LOUO 0.1615, 9^3 own even/odd 0.1483); the
v9 port's chroma ratio against residual - table where the cap does not bind.

Limits: 256x144 frames (one pixel = 15x15 at 4K; small saturated LEDs are averaged toward neutral in the signal
domain, so out-of-709 shares are a lower bound); nine frames per upload; both renditions 4:2:0 and lossy; v9's table
was fitted on these uploads, so v9 rows are in-sample and only LOUO rows are honest.

Usage: python3 -I v10_colour.py REPO_ROOT [OUTPUT_JSON]
"""
import json
import os
import resource
import sys
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import forward_check as fc  # noqa: E402
import v10_onscreen as vo  # noqa: E402  (tone_expand, proxy_state, WHITE)

PEAK_NITS = 1000.0
WHITE = vo.WHITE
TONE, LEVEL = 0.95, 6.8148537
OUTLIER = 'Qqzzn4q-MXg'
SCORE_FLOOR = 0.03
LIMITS = (-1.0, 0.5)
HUE_LIMIT = 0.5
TOTAL_WEIGHT = 100_000.0
CELLS = 64
SUBSAMPLE = 17
CHANNEL_FLOOR = 0.01
HUE_CHROMA_MIN = 0.1
M2020_709 = np.linalg.inv(trim.M709_2020)

# --- ICtCp ------------------------------------------------------------------------------------------------------------
M1, M2, C1, C2, C3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
RGB_LMS = np.array([[1688, 2146, 262], [683, 2951, 462], [99, 309, 3688]], float) / 4096
LMS_ICTCP = np.array([[2048, 2048, 0], [6610, -13613, 7003], [17933, -17390, -543]], float) / 4096
LMS_RGB, ICTCP_LMS = np.linalg.inv(RGB_LMS), np.linalg.inv(LMS_ICTCP)


def pq(nits):
    y = np.clip(np.asarray(nits, float) / 10000, 0, 1) ** M1
    return ((C1 + C2 * y) / (1 + C3 * y)) ** M2


def pq_inverse(e):
    p = np.clip(e, 0, 1) ** (1 / M2)
    return 10000 * (np.maximum(p - C1, 0) / (C2 - C3 * p)) ** (1 / M1)


def ictcp(rgb):
    """Linear BT.2020 nits (..., 3) -> I, Ct, Cp."""
    return pq(np.maximum(rgb, 0) @ RGB_LMS.T) @ LMS_ICTCP.T


def ictcp_inverse(itp):
    return pq_inverse(itp @ ICTCP_LMS.T) @ LMS_RGB.T


def compress(rgb, weights):
    """Move toward neutral at constant luminance until no channel is negative."""
    y = rgb @ weights
    low = rgb.min(-1)
    s = np.where((low < 0) & (y > 0), y / np.maximum(y - low, 1e-12), 1.0)
    return np.maximum(y[:, None] + (rgb - y[:, None]) * np.clip(s, 0, 1)[:, None], 0)


def tp(itp):
    t, p = 0.5 * itp[:, 1], itp[:, 2]
    return t, p, np.hypot(t, p), np.arctan2(p, t)


def wrap(a):
    return (a + np.pi) % (2 * np.pi) - np.pi


# --- hue sectors -------------------------------------------------------------------------------------------------------
SECTOR_NAMES = ('reds/skin', 'yellows', 'greens', 'cyans', 'blues', 'magentas', 'neutral')
_PRIMARIES = np.array([[1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 1, 1], [0, 0, 1], [1, 0, 1]], float) @ trim.M709_2020.T
_PRIMARIES = _PRIMARIES * (50.0 / (_PRIMARIES @ trim.L2020))[:, None]
SECTOR_CENTERS = tp(ictcp(_PRIMARIES))[3]


def sector(h, chroma_ok):
    d = np.abs(wrap(h[:, None] - SECTOR_CENTERS[None, :]))
    return np.where(chroma_ok, d.argmin(1), 6)


SAT_EDGES, SAT_NAMES = (0.1, 0.3, 0.6), ('<0.1', '0.1-0.3', '0.3-0.6', '>=0.6')
BRIGHT_EDGES, BRIGHT_NAMES = (10, 50, WHITE, 600), ('<10 nits', '10-50', '50-203', '203-600', '>=600')
OOG_EDGES, OOG_NAMES = (-0.1, -0.05, -0.01), ('<-0.1', '-0.1..-0.05', '-0.05..-0.01', 'inside (>= -0.01)')
METRICS = ('total', 'colour', 'lumPart', 'colourMatched', 'absDC', 'dC', 'dH', 'lum', 'chromaUnit', 'ok', 'cw',
           'cwHue', 'cwHueSigned', 'excursion709', 'excess709', 'outOf709')
MI = {m: i for i, m in enumerate(METRICS)}


# --- data --------------------------------------------------------------------------------------------------------------

def lut_values(record_values, rgb, n):
    index, w = fc._corners(rgb, n)
    return np.einsum('pk,pk->p', w, record_values[index])


def load(root, videos, record):
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    lut_l = np.asarray(record['luminance'], float)
    data, missing = {}, []
    for video in videos:
        cols = {k: [] for k in ('rgb', 'm', 'd709', 'gain', 'frame')}
        for index in range(len(trim.FRACTIONS)):
            paths = [f'{cache}/{video}_{role}_{index}.npy' for role in ('sdr', 'hdr')]
            if not all(os.path.exists(p) for p in paths):
                continue
            sdr, hdr = (np.load(p).astype(np.float64) / 65535 for p in paths)
            if np.corrcoef((sdr @ trim.L709).ravel(), (hdr @ trim.L2020).ravel())[0, 1] < 0.9:
                continue
            d709 = trim.decode_v2(sdr)
            m = trim.master(hdr)
            yp, ym = (d709 @ trim.M709_2020.T) @ trim.L2020, m @ trim.L2020
            x = trim.code_luma(sdr)
            keep = (ym > 0.5 / 1000) & (yp > 0) & (x > 0.02)
            lin = (d709 @ trim.L709) * 2.0 ** (TONE * lut_values(lut_l, sdr.reshape(-1, 3), 17).reshape(x.shape))
            state = vo.proxy_state(lin)
            gain = vo.tone_expand(lin, *state) / np.maximum(lin, 1e-12)
            cols['rgb'].append(np.round(sdr[keep] * 65535).astype(np.uint16))
            cols['m'].append((m[keep] * PEAK_NITS).astype(np.float32))
            cols['d709'].append((d709[keep] * PEAK_NITS).astype(np.float32))
            cols['gain'].append(gain[keep].astype(np.float32))
            cols['frame'].append(np.full(keep.sum(), index, np.int8))
        if cols['rgb']:
            data[video] = {k: np.concatenate(v) for k, v in cols.items()}
        else:
            missing.append(video)
    if missing:
        raise SystemExit(f'trim-fit frame cache missing for {missing}; not decoding without asking')
    return data


def unpack(u):
    """float64 working arrays of one upload."""
    rgb = u['rgb'].astype(np.float64) / 65535
    m, d709 = u['m'].astype(np.float64), u['d709'].astype(np.float64)
    d = d709 @ trim.M709_2020.T
    return rgb, m, d709, d


def master_info(m, d, rgb):
    """Per-pixel facts of the master (and decode) used for scoring and labels."""
    ym, yd = m @ trim.L2020, d @ trim.L2020
    itp = ictcp(m)
    t, p, c, h = tp(itp)
    cm = 1 - m.min(1) / np.maximum(ym, 1e-12)
    cd = 1 - d.min(1) / np.maximum(yd, 1e-12)
    m709 = m @ M2020_709.T
    r709 = m709.min(1) / np.maximum(ym, 1e-12)
    floor_rgb = compress(m709, trim.L709) @ trim.M709_2020.T
    ft, fp = tp(ictcp(floor_rgb))[:2]
    dm = d * (ym / np.maximum(yd, 1e-12))[:, None]
    td, pd, cdec, hd = tp(ictcp(dm))
    x = trim.code_luma(rgb)
    return {'itp': itp, 't': t, 'p': p, 'c': c, 'h': h, 'ym': ym, 'yd': yd, 'cm': cm, 'cd': cd,
            'ok': (cd > 0.02) & (cm > 0.02), 'r709': r709, 'excursion709': 720 * np.hypot(ft - t, fp - p),
            'cdec': cdec, 'hd': hd, 'score': x > SCORE_FLOOR,
            'labels': {'all': np.zeros(len(m), int),
                       'saturation': np.digitize(cm, SAT_EDGES),
                       'sector': sector(h, cm >= HUE_CHROMA_MIN),
                       'brightness': np.digitize(ym, BRIGHT_EDGES),
                       'oog': np.digitize(r709, OOG_EDGES)}}


def measure(out, info):
    """Per-pixel metric matrix (pixels, len(METRICS)) of an output (linear BT.2020 nits)."""
    itp = ictcp(out)
    t, p, c, h = tp(itp)
    dt, dp, di = t - info['t'], p - info['p'], itp[:, 0] - info['itp'][:, 0]
    yo = out @ trim.L2020
    matched = out * (info['ym'] / np.maximum(yo, 1e-12))[:, None]
    mt, mp = tp(ictcp(matched))[:2]
    dh = wrap(h - info['h'])
    co = 1 - out.min(1) / np.maximum(yo, 1e-12)
    cw = np.where(info['cm'] >= HUE_CHROMA_MIN, 720 * info['c'], 0.0)
    ok = info['ok']
    r = np.empty((len(out), len(METRICS)))
    r[:, MI['total']] = 720 * np.sqrt(di ** 2 + dt ** 2 + dp ** 2)
    r[:, MI['colour']] = 720 * np.hypot(dt, dp)
    r[:, MI['lumPart']] = 720 * np.abs(di)
    r[:, MI['colourMatched']] = 720 * np.hypot(mt - info['t'], mp - info['p'])
    r[:, MI['dC']] = 720 * (c - info['c'])
    r[:, MI['absDC']] = np.abs(r[:, MI['dC']])
    r[:, MI['dH']] = 720 * 2 * np.sqrt(c * info['c']) * np.abs(np.sin(dh / 2))
    r[:, MI['lum']] = np.abs(np.log2(np.maximum(yo, 1e-9) / info['ym']))
    r[:, MI['chromaUnit']] = np.where(ok, np.abs(np.log2(np.maximum(co, 1e-6) / np.maximum(info['cm'], 1e-6))), 0)
    r[:, MI['ok']] = ok
    r[:, MI['cw']] = cw
    r[:, MI['cwHue']] = cw * np.degrees(np.abs(dh))
    r[:, MI['cwHueSigned']] = cw * np.degrees(dh)
    r[:, MI['excursion709']] = info['excursion709']
    r[:, MI['excess709']] = np.maximum(-info['r709'], 0)
    r[:, MI['outOf709']] = ((out @ M2020_709.T).min(1) / np.maximum(yo, 1e-12)) < -0.01
    return r


class Accumulator:
    """Per row, per upload, per label category: sums of each metric and pixel counts (scored pixels only)."""

    def __init__(self, videos):
        self.videos = list(videos)
        self.sums, self.counts, self.n = {}, {}, {}

    def add(self, row, video, info, metrics):
        s = info['score']
        mat = metrics[s]
        self.n[video] = int(s.sum())
        for cat, lab in info['labels'].items():
            lab = lab[s]
            size = {'all': 1, 'saturation': 4, 'sector': 7, 'brightness': 5, 'oog': 4}[cat]
            combos = {cat: (lab, size)}
            if cat == 'oog':
                combos['oog x sector'] = (info['labels']['sector'][s] * 4 + lab, 28)
                combos['oog x brightness'] = (info['labels']['brightness'][s] * 4 + lab, 20)
            for name, (l, k) in combos.items():
                key = (row, name)
                if key not in self.sums:
                    self.sums[key] = np.zeros((len(self.videos), k, len(METRICS)))
                    self.counts[key] = np.zeros((len(self.videos), k))
                vi = self.videos.index(video)
                for j in range(len(METRICS)):
                    self.sums[key][vi, :, j] = np.bincount(l, weights=mat[:, j], minlength=k)
                self.counts[key][vi] = np.bincount(l, minlength=k)

    def per_upload(self, row, metric):
        """Per-upload mean of a metric over scored pixels (chromaUnit over ok pixels, hue over cw)."""
        s, c = self.sums[(row, 'all')][:, 0], self.counts[(row, 'all')][:, 0]
        if metric == 'chromaUnit':
            return s[:, MI['chromaUnit']] / np.maximum(s[:, MI['ok']], 1)
        if metric in ('cwHue', 'cwHueSigned'):
            return s[:, MI[metric]] / np.maximum(s[:, MI['cw']], 1e-12)
        return s[:, MI[metric]] / np.maximum(c, 1)

    def pooled(self, row, cat, include):
        """Upload-equal pooled table per label: pixel share, mean of each metric, share of colour error."""
        s, c = self.sums[(row, cat)], self.counts[(row, cat)]
        n = np.array([self.n[v] for v in self.videos], float)
        w = include / n
        ws = np.einsum('u,ulm->lm', w, s)
        wc = np.einsum('u,ul->l', w, c)
        out = []
        for li in range(s.shape[1]):
            entry = {'pixelShare': float(wc[li] / include.sum())}
            if wc[li] > 0:
                for m in ('total', 'colour', 'lumPart', 'colourMatched', 'absDC', 'dC', 'dH', 'lum', 'excursion709',
                          'excess709', 'outOf709'):
                    entry[m] = float(ws[li, MI[m]] / wc[li])
                entry['chromaUnit'] = float(ws[li, MI['chromaUnit']] / max(ws[li, MI['ok']], 1e-12))
                if ws[li, MI['cw']] > 0:
                    entry['hueDeg'] = float(ws[li, MI['cwHue']] / ws[li, MI['cw']])
                    entry['hueDegSigned'] = float(ws[li, MI['cwHueSigned']] / ws[li, MI['cw']])
                entry['colourErrorShare'] = float(ws[li, MI['colour']] / max(ws[:, MI['colour']].sum(), 1e-12))
            out.append(entry)
        return out


def headline(acc, row, include):
    out = {}
    for m in ('total', 'colour', 'lumPart', 'colourMatched', 'absDC', 'dC', 'dH', 'lum', 'chromaUnit', 'cwHue',
              'outOf709'):
        v = acc.per_upload(row, m)
        out['hueDeg' if m == 'cwHue' else m] = float(v[include > 0].mean())
    return out


# --- v9 port -----------------------------------------------------------------------------------------------------------

def v9_trim(d709, lum, chroma, tone=1.0, chroma_strength=1.0):
    """HDRColorMath.youtubeTrim on decoded linear BT.709."""
    toned = d709 * (2.0 ** (tone * lum))[:, None]
    y = toned @ trim.L709
    reach = y - toned.min(1)
    scale = np.minimum(2.0 ** (chroma_strength * chroma), y / np.maximum(reach, y * 1e-6))
    out = np.maximum(y[:, None] + (toned - y[:, None]) * scale[:, None], 0)
    return np.where((y > 0)[:, None], out, toned)


def rotate(out, theta):
    itp = ictcp(out)
    t, p = 0.5 * itp[:, 1], itp[:, 2]
    c, s = np.cos(theta), np.sin(theta)
    itp[:, 1], itp[:, 2] = 2 * (t * c - p * s), t * s + p * c
    return compress(ictcp_inverse(itp), trim.L2020)


# --- tables ------------------------------------------------------------------------------------------------------------

def cells(rgb, targets, weight):
    """Weighted 64^3 aggregation (weight 1 reproduces forward_check.aggregate); total weight TOTAL_WEIGHT."""
    q = np.minimum((np.clip(rgb, 0, 1) * CELLS).astype(int), CELLS - 1)
    key = (q[:, 0] * CELLS + q[:, 1]) * CELLS + q[:, 2]
    _, inverse = np.unique(key, return_inverse=True)
    wsum = np.bincount(inverse, weights=weight)
    good = wsum > 0
    safe = np.maximum(wsum, 1e-300)
    centers = np.column_stack([np.bincount(inverse, weights=weight * rgb[:, c]) / safe for c in range(3)])[good]
    values = np.column_stack([np.bincount(inverse, weights=weight * targets[:, c]) / safe
                              for c in range(targets.shape[1])])[good]
    w = wsum[good]
    return centers, values, w * (TOTAL_WEIGHT / w.sum())


def normal(cell, n):
    centers, targets, weight = cell
    index, w = fc._corners(centers, n)
    k = n ** 3
    ata = np.bincount((index[:, :, None] * k + index[:, None, :]).ravel(),
                      weights=(w[:, :, None] * w[:, None, :] * weight[:, None, None]).ravel(),
                      minlength=k * k).reshape(k, k)
    atb = np.column_stack([np.bincount(index.ravel(), weights=(w * (weight * targets[:, c])[:, None]).ravel(),
                                       minlength=k) for c in range(targets.shape[1])])
    return ata, atb


def louo(cell_by_upload, n, exclude=()):
    """Leave-one-upload-out solutions {video: (k, columns)}; uploads in `exclude` never train."""
    videos = list(cell_by_upload)
    total = fc._penalty(n).copy()
    fc._penalties.clear()
    rhs = {}
    for v in videos:
        a, rhs[v] = normal(cell_by_upload[v], n)
        if v not in exclude:
            total += a
        del a
    b_total = sum(rhs[v] for v in videos if v not in exclude)
    out = {}
    for v in videos:
        if v in exclude:
            out[v] = np.linalg.solve(total, b_total)
            continue
        a, _ = normal(cell_by_upload[v], n)
        np.subtract(total, a, out=a)
        out[v] = np.linalg.solve(a, b_total - rhs[v])
        del a
    del total
    return out


def finish_two(values, n):
    """fit_youtube_lut.fit's post-processing (clip, low corner) without the shift (a level is fitted anyway)."""
    v = values.reshape(n, n, n, 2).copy()
    v[:2, :2, :2, 0] = v[1, 1, 1, 0]
    v[:2, :2, :2, 1] = 0.0
    return np.clip(v, *LIMITS).reshape(-1, 2)


# --- rows ----------------------------------------------------------------------------------------------------------------

def targets_of(rgb, m, d709, d, level0):
    """Unweighted targets [lum, chroma, dI, dCt, dCp, 3 x log2 channel] and the hue target and weight."""
    ym, yd = m @ trim.L2020, d @ trim.L2020
    cm = 1 - m.min(1) / np.maximum(ym, 1e-12)
    cd = 1 - d.min(1) / np.maximum(yd, 1e-12)
    ok = (cd > 0.02) & (cm > 0.02)
    lum = np.clip(np.log2(ym / yd), -1.5, 1.5)
    chroma = np.where(ok, np.clip(np.log2(np.maximum(cm, 1e-6) / np.maximum(cd, 1e-6)), -1.5, 1.5), 0)
    base = ictcp(d * 2.0 ** level0)
    dictcp = ictcp(m) - base
    ratio = np.clip(np.log2(np.maximum(m, CHANNEL_FLOOR * ym[:, None]) / np.maximum(d, CHANNEL_FLOOR * yd[:, None])),
                    -1.5, 1.5)
    tm, pm, c_m, hm = tp(ictcp(m))
    td, pdd, c_d, hd = tp(ictcp(d * (ym / yd)[:, None]))
    hue = np.clip(wrap(hm - hd), -HUE_LIMIT, HUE_LIMIT)
    return np.column_stack([lum, chroma, dictcp, ratio]), hue[:, None], c_m * c_d


def outputs(tables, rgb, d709, d, level0, n):
    """Outputs before the level for each method, linear BT.2020 nits."""
    index, w = fc._corners(rgb, n)
    a = np.einsum('pk,pkc->pc', w, tables['two'][index])
    out_a = v9_trim(d709, a[:, 0], a[:, 1]) @ trim.M709_2020.T
    res = {'a': out_a}
    if 'hue' in tables:
        theta = np.einsum('pk,pk->p', w, tables['hue'][index])
        res['b'] = rotate(out_a, theta)
        res['b709'] = compress(res['b'] @ M2020_709.T, trim.L709) @ trim.M709_2020.T
    if 'ictcp' in tables:
        delta = np.einsum('pk,pkc->pc', w, tables['ictcp'][index])
        res['c'] = compress(ictcp_inverse(ictcp(d * 2.0 ** level0) + delta), trim.L2020)
        res['c709'] = compress(res['c'] @ M2020_709.T, trim.L709) @ trim.M709_2020.T
    if 'ratio' in tables:
        r = np.einsum('pk,pkc->pc', w, tables['ratio'][index])
        res['c2'] = compress(d * 2.0 ** r, trim.L2020)
    return res


def histogram_add(hist, key, values, sectors, weight, edges):
    h = hist.setdefault(key, np.zeros((7, len(edges) - 1)))
    for s in range(7):
        sel = sectors == s
        if sel.any():
            h[s] += np.histogram(np.clip(values[sel], edges[0], edges[-1] - 1e-9), edges)[0] * weight


def quantiles(hist_row, edges, qs=(0.5, 0.95)):
    total = hist_row.sum()
    if total <= 0:
        return [None for _ in qs]
    cum = np.cumsum(hist_row) / total
    return [float(edges[1:][np.searchsorted(cum, q)]) for q in qs]


DE_EDGES = np.linspace(0, 40, 801)
HUE_EDGES = np.linspace(0, 90, 901)


def score_louo(data, videos, solutions, hue_solutions, n, level0, acc, prefix, include_tables, hist=None):
    """Score every held-out upload with its fold's tables; levels from the training uploads' subsample."""
    subs = {}
    for v in videos:
        rgb, m, d709, d = unpack(data[v])
        sel = slice(None, None, SUBSAMPLE)
        subs[v] = (rgb[sel].copy(), m[sel].copy(), d709[sel].copy(), d[sel].copy())
        del rgb, m, d709, d
    for v in videos:
        sol = solutions[v]
        tables = {'two': finish_two(sol[:, :2], n)}
        if 'b' in include_tables:
            tables['hue'] = np.clip(hue_solutions[v][:, 0], -HUE_LIMIT, HUE_LIMIT)
        if 'c' in include_tables:
            tables['ictcp'] = sol[:, 2:5]
        if 'c2' in include_tables:
            tables['ratio'] = np.clip(sol[:, 5:8], -1.5, 1.5)
        train = [u for u in videos if u != v]
        tr = [np.concatenate([subs[u][i] for u in train]) for i in range(4)]
        tr_out = outputs(tables, tr[0], tr[2], tr[3], level0, n)
        ym_tr = tr[1] @ trim.L2020
        levels = {k: float(np.median(np.log2(ym_tr / np.maximum(o @ trim.L2020, 1e-12)))) for k, o in tr_out.items()}
        del tr, tr_out
        rgb, m, d709, d = unpack(data[v])
        info = master_info(m, d, rgb)
        outs = outputs(tables, rgb, d709, d, level0, n)
        for k, o in outs.items():
            outs[k] = o * 2.0 ** levels[k]
            acc.add(f'{prefix}{k}', v, info, measure(outs[k], info))
        if hist is not None:
            s = info['score']
            sec = info['labels']['sector'][s]
            weight = 1.0 / s.sum()
            for k in outs:
                if k == 'a':
                    continue
                ia, ik = ictcp(outs['a'][s]), ictcp(outs[k][s])
                ta, pa, ca, ha = tp(ia)
                tk, pk, ck, hk = tp(ik)
                de = 720 * np.sqrt((ia[:, 0] - ik[:, 0]) ** 2 + (ta - tk) ** 2 + (pa - pk) ** 2)
                histogram_add(hist, (k, 'dE'), de, sec, weight, DE_EDGES)
                histogram_add(hist, (k, 'dEcolour'), 720 * np.hypot(ta - tk, pa - pk), sec, weight, DE_EDGES)
                histogram_add(hist, (k, 'hueDeg'), np.degrees(np.abs(wrap(hk - ha))), sec, weight, HUE_EDGES)
        print(f'    {prefix} {v} levels ' + ' '.join(f'{k} {l:+.3f}' for k, l in levels.items()), flush=True)


def reproduce(data, v2_videos, cells_unweighted):
    """Known chroma (and luminance) numbers in forward_check's units on the 26 v2 Tune uploads."""
    trim_rec = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'youtube-hlg-trim-v1.json')))
    g_l, g_c = np.array(trim_rec['luminanceGrid']), np.array(trim_rec['chromaGrid'])
    rows = {}
    for v in v2_videos:
        rgb, m, d709, d = unpack(data[v])
        ym, yd = m @ trim.L2020, d @ trim.L2020
        cm, cd = 1 - m.min(1) / np.maximum(ym, 1e-12), 1 - d.min(1) / np.maximum(yd, 1e-12)
        x, s = trim.code_luma(rgb), trim.saturation(rgb)
        rows[v] = np.column_stack([x, s, np.log2(ym / yd), (cd > 0.02) & (cm > 0.02),
                                   np.log2(np.maximum(cm, 1e-6) / np.maximum(cd, 1e-6)), rgb, data[v]['frame']])
    res = {}
    lum_res = {v: r[:, 2] for v, r in rows.items()}
    res['decode'] = fc._score(rows, lum_res, {v: r[:, 4] for v, r in rows.items()}, fc._pooled_level(lum_res))
    lum_res = {v: r[:, 2] - trim.apply_grid(g_l, r[:, 0], r[:, 1]) for v, r in rows.items()}
    res['trim-v1 (in-sample)'] = fc._score(rows, lum_res, {v: r[:, 4] - trim.apply_grid(g_c, r[:, 0], r[:, 1])
                                                         for v, r in rows.items()}, fc._pooled_level(lum_res))
    # 9^3 own, even frames -> odd frames (forward_check.honest_per_upload's 'lut9 own').
    lum_b, chr_b, level, b = {}, {}, {}, {}
    for v, r in rows.items():
        ra, rb = r[r[:, 8] % 2 == 0, :8], r[r[:, 8] % 2 == 1, :8]
        if not len(ra) or not len(rb):
            continue
        lut = fc.fit_lut(ra[:, 5:8], fc._targets(ra), None, 9)
        pa, pb = fc.apply_lut(lut, ra[:, 5:8]), fc.apply_lut(lut, rb[:, 5:8])
        level[v] = float(np.median(ra[:, 2] - pa[:, 0]))
        lum_b[v], chr_b[v], b[v] = rb[:, 2] - pb[:, 0], rb[:, 4] - pb[:, 1], rb
    fc._penalties.clear()
    res['lut9 own (even -> odd)'] = fc._score(b, lum_b, chr_b, level)
    # 17^3 LOUO over the 26 (inverse_ceiling's 'lut17-louo'), unclipped, pooled level.
    two = {v: (c[0], c[1][:, :2], c[2]) for v, c in cells_unweighted.items() if v in rows}
    sol = louo(two, 17)
    lum_res, chr_res = {}, {}
    for v, r in rows.items():
        p = fc.apply_lut((17, sol[v]), r[:, 5:8])
        lum_res[v], chr_res[v] = r[:, 2] - p[:, 0], r[:, 4] - p[:, 1]
    res['lut17-louo'] = fc._score({v: r[:, :8] for v, r in rows.items()}, lum_res, chr_res, fc._pooled_level(lum_res))
    res['known'] = {'decode': [0.16558, 0.27559], 'trim-v1 (in-sample)': [0.11737, 0.17302],
                    'lut9 own (even -> odd)': [0.08216, 0.14826], 'lut17-louo': [0.10335, 0.16154],
                    'order': '[luminance, chroma]'}
    return res


def sanity_ictcp():
    white = ictcp(np.array([[WHITE, WHITE, WHITE]]))[0]
    red = np.array([[1.0, 0, 0]]) @ trim.M709_2020.T * 100
    back = ictcp_inverse(ictcp(red))
    return {'pq203': float(pq(203.0)), 'white203': [float(v) for v in white],
            'roundTripMaxError': float(np.abs(back - red).max()),
            'sectorCentersDeg': dict(zip(SECTOR_NAMES[:6], [round(float(np.degrees(h)), 2) for h in SECTOR_CENTERS])),
            'skinExample': (lambda s: {'srgb': [0.85, 0.65, 0.55], 'hueDeg': round(float(np.degrees(s[3][0])), 2),
                                       'sector': SECTOR_NAMES[int(sector(s[3], np.array([True]))[0])]})(
                tp(ictcp((np.array([[0.85, 0.65, 0.55]]) ** 2.4) @ trim.M709_2020.T * 100)))}


def main():
    began = time.time()
    root = sys.argv[1]
    output = sys.argv[2] if len(sys.argv) > 2 else f'{root}/dataset/analysis/v10-colour-v1.json'
    here = os.path.dirname(os.path.abspath(__file__))
    record = json.load(open(f'{here}/youtube-hlg-lut-v1.json'))
    manifest = json.load(open(f'{root}/data_video/youtube-4k-v3/manifest.json'))
    videos = sorted({p['video'] for p in manifest['pairs'] if p['split'] == 'tune'})
    v2_videos = json.load(open(f'{here}/forward-check-v1.json'))['uploads']
    assert set(v2_videos) <= set(videos) and OUTLIER in videos
    result = {'version': 'v10-colour-v1', 'split': 'tune', 'manifest': 'data_video/youtube-4k-v3/manifest.json',
              'uploads': videos, 'outlier': OUTLIER, 'sanity': {'ictcp': sanity_ictcp()}}
    print('ICtCp sanity:', json.dumps(result['sanity']['ictcp']), flush=True)

    data = load(root, videos, record)
    rss = lambda: round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 2 ** 30, 2)
    print(f'{len(data)} uploads, {sum(len(u["m"]) for u in data.values())} rows, {rss()} GB, '
          f'{time.time() - began:.0f} s', flush=True)
    include_all = np.ones(len(videos))
    include_wo = np.array([v != OUTLIER for v in videos], float)

    # level0: pooled median log2 luminance residual of the decode (all 32; one in-sample scalar).
    # level_v9: the same for v9's trimmed decode without the curve (in-sample scalar).
    lut_l, lut_c = np.asarray(record['luminance'], float), np.asarray(record['chroma'], float)
    r0, r9 = [], []
    for u in data.values():
        rgb, m, d709, d = unpack(u)
        ym = m @ trim.L2020
        r0.append(np.log2(ym / (d @ trim.L2020)))
        t9 = v9_trim(d709, lut_values(lut_l, rgb, 17), lut_values(lut_c, rgb, 17), tone=TONE)
        r9.append(np.log2(ym / np.maximum(t9 @ trim.L709, 1e-12)))
    level0, level_v9 = float(np.median(np.concatenate(r0))), float(np.median(np.concatenate(r9)))
    del r0, r9
    result['level0'], result['levelV9TableNoCurve'] = level0, level_v9

    # Cells for the fits, and in-sample rows.
    acc = Accumulator(videos)
    cells_u, cells_h = {}, {}
    q3 = {v: np.zeros((3, 7, 3)) for v in videos}           # [all, even, odd] x sector x [w sin, w cos, w]
    sat_comp = 0.0
    port_check = []
    for v in videos:
        rgb, m, d709, d = unpack(data[v])
        targets, hue, hue_w = targets_of(rgb, m, d709, d, level0)
        cells_u[v] = cells(rgb, targets, np.ones(len(rgb)))
        cells_h[v] = cells(rgb, hue, hue_w)
        info = master_info(m, d, rgb)
        decode_level = 2.0 ** level0
        acc.add('decode', v, info, measure(d * decode_level, info))
        L, C = lut_values(lut_l, rgb, 17), lut_values(lut_c, rgb, 17)
        trimmed = v9_trim(d709, L, C, tone=TONE)
        gain = data[v]['gain'].astype(np.float64)
        shipped709 = trimmed * (gain * LEVEL * WHITE / PEAK_NITS)[:, None]
        curve_out = (trimmed @ trim.L709) * gain / PEAK_NITS
        sat_comp = max(sat_comp, float((0.16810873 * vo.smoothstep(1.0, vo.PEAK_RATIO, curve_out) * 0.35).max()))
        assert ((trimmed.min(1) >= 0)).all()
        shipped = shipped709 @ trim.M709_2020.T
        acc.add('v9 shipped (in-sample, curve + level 6.81)', v, info, measure(shipped, info))
        acc.add('v9 table, no curve, pooled level (in-sample)', v, info, measure((trimmed @ trim.M709_2020.T) * 2.0 ** level_v9, info))
        # port check: |log2 chroma ratio| = |residual - table| where the cap does not bind
        y = (d709 * (2.0 ** (TONE * L))[:, None]) @ trim.L709
        reach = y - (d709 * (2.0 ** (TONE * L))[:, None]).min(1)
        free = (2.0 ** C < y / np.maximum(reach, y * 1e-6)) & info['ok']
        out2020 = trimmed @ trim.M709_2020.T
        co = 1 - out2020.min(1) / np.maximum(out2020 @ trim.L2020, 1e-12)
        lhs = np.log2(np.maximum(co, 1e-6) / np.maximum(info['cm'], 1e-6))
        rhs = C - np.log2(np.maximum(info['cm'], 1e-6) / np.maximum(info['cd'], 1e-6))
        port_check.append((float(np.abs(lhs - rhs)[free].max()) if free.any() else 0.0, float(1 - free.sum() / max(info['ok'].sum(), 1))))
        # Q3: signed hue error of the decode (at the master's luminance) by decoded-hue sector
        sec_d = sector(info['hd'], info['cd'] >= HUE_CHROMA_MIN)
        dh = wrap(info['h'] - info['hd'])
        w = np.where(info['score'], info['c'] * info['cdec'], 0)
        for half, sel in enumerate((np.ones(len(w), bool), data[v]['frame'] % 2 == 0, data[v]['frame'] % 2 == 1)):
            q3[v][half, :, 0] = np.bincount(sec_d[sel], weights=(w * np.sin(dh))[sel], minlength=7)
            q3[v][half, :, 1] = np.bincount(sec_d[sel], weights=(w * np.cos(dh))[sel], minlength=7)
            q3[v][half, :, 2] = np.bincount(sec_d[sel], weights=w[sel], minlength=7)
    result['sanity']['saturationCompensationMax'] = sat_comp
    result['sanity']['v9PortChromaCheck'] = {'maxAbsDiffWhereCapFree': max(p[0] for p in port_check),
                                             'capBindingShareOfOkPixels': float(np.mean([p[1] for p in port_check]))}
    print('in-sample rows done', rss(), 'GB', f'{time.time() - began:.0f} s', json.dumps(result['sanity']), flush=True)

    # Q4: LOUO solutions.
    timings = {}
    t0 = time.time()
    sol17 = louo(cells_u, 17)
    timings['17 unweighted'] = time.time() - t0
    print(f'  17^3 unweighted LOUO {timings["17 unweighted"]:.0f} s, {rss()} GB', flush=True)
    t0 = time.time()
    hue17 = louo(cells_h, 17)
    timings['17 hue'] = time.time() - t0
    print(f'  17^3 hue LOUO {timings["17 hue"]:.0f} s, {rss()} GB', flush=True)
    sol9, hue9 = louo(cells_u, 9), louo(cells_h, 9)
    sol9x, hue9x = louo(cells_u, 9, exclude=(OUTLIER,)), louo(cells_h, 9, exclude=(OUTLIER,))
    fc._penalties.clear()
    hist = {}
    every = ('b', 'c', 'c2')
    score_louo(data, videos, sol17, hue17, 17, level0, acc, '17^3 LOUO ', every, hist)
    score_louo(data, videos, sol9, hue9, 9, level0, acc, '9^3 LOUO ', every)
    score_louo(data, videos, sol9x, hue9x, 9, level0, acc, '9^3 LOUO, outlier not trained ', every)
    del sol17, hue17, sol9, hue9, sol9x, hue9x
    print('LOUO scored', rss(), 'GB', f'{time.time() - began:.0f} s', flush=True)

    # Reproduction on the 26 v2 Tune uploads.
    t0 = time.time()
    result['sanity']['knownChroma'] = reproduce(data, v2_videos, cells_u)
    timings['reproduce'] = time.time() - t0
    print('reproduction:', json.dumps(result['sanity']['knownChroma']), flush=True)

    # --- assemble ---------------------------------------------------------------------------------------------------
    rows = sorted({r for r, _ in acc.sums})
    result['rows'] = {}
    for r in rows:
        result['rows'][r] = {'all32': headline(acc, r, include_all), 'withoutOutlier': headline(acc, r, include_wo),
                             'perUpload': {m: [round(float(x), 5) for x in acc.per_upload(r, m)]
                                           for m in ('colour', 'total', 'lum', 'chromaUnit', 'dH', 'absDC')}}
    # Q4 summary and kill line
    q4 = {}
    for prefix in ('17^3 LOUO ', '9^3 LOUO ', '9^3 LOUO, outlier not trained '):
        base = {key: result['rows'][prefix + 'a'][key] for key in ('all32', 'withoutOutlier')}
        block = {}
        for k in ('a', 'b', 'c', 'c2', 'b709', 'c709'):
            row = result['rows'][prefix + k]
            entry = {}
            for key, inc in (('all32', include_all), ('withoutOutlier', include_wo)):
                e = dict(row[key])
                e['colourGainVsA'] = 1 - e['colour'] / base[key]['colour']
                e['totalGainVsA'] = 1 - e['total'] / base[key]['total']
                e['lumChangeVsA'] = e['lum'] / base[key]['lum'] - 1
                pa, pk = acc.per_upload(prefix + 'a', 'colour'), acc.per_upload(prefix + k, 'colour')
                e['uploadsImprovedColour'] = int(((pk < pa - 1e-12) & (inc > 0)).sum())
                pa, pk = acc.per_upload(prefix + 'a', 'lum'), acc.per_upload(prefix + k, 'lum')
                e['uploadsWorseLum1pct'] = int(((pk > 1.01 * pa) & (inc > 0)).sum())
                entry[key] = e
            block[k] = entry
        q4[prefix.strip()] = block
    main_block = q4['17^3 LOUO']
    passes = {k: bool(main_block[k]['all32']['colourGainVsA'] >= 0.03 and main_block[k]['all32']['lumChangeVsA'] <= 0.01)
              for k in ('b', 'c', 'c2')}
    q4['killLine'] = {'rule': '17^3, all 32 uploads: colour part of dE ITP down >= 3% vs (a), luminance error up <= 1%',
                      'passes': passes, 'verdict': 'PASS' if any(passes.values()) else 'FAIL'}
    result['q4'] = q4
    # Visibility
    vis = {}
    for (k, what), h in hist.items():
        edges = HUE_EDGES if what == 'hueDeg' else DE_EDGES
        vis.setdefault(k, {})[what] = {SECTOR_NAMES[s]: dict(zip(('p50', 'p95'), quantiles(h[s], edges)))
                                       for s in range(7)}
        vis[k][what]['all'] = dict(zip(('p50', 'p95'), quantiles(h.sum(0), edges)))
    result['visibility'] = {'note': 'per-pixel difference between the (a) output and the candidate output, 17^3 LOUO, '
                                    'upload-equal weights; hue only where master 1 - min/Y >= 0.1; bins 0.05 dE / 0.1 deg',
                            **vis}
    # Q1 breakdowns
    q1 = {}
    for r in ('v9 shipped (in-sample, curve + level 6.81)', '17^3 LOUO a', '17^3 LOUO b', '17^3 LOUO c',
              '17^3 LOUO b709', '17^3 LOUO c709', 'decode'):
        q1[r] = {}
        for cat, names in (('saturation', SAT_NAMES), ('sector', SECTOR_NAMES), ('brightness', BRIGHT_NAMES)):
            q1[r][cat] = {key: dict(zip(names, acc.pooled(r, cat, inc)))
                          for key, inc in (('all32', include_all), ('withoutOutlier', include_wo))}
    result['q1'] = q1
    # Q2
    q2 = {}
    v9row = 'v9 shipped (in-sample, curve + level 6.81)'
    for key, inc in (('all32', include_all), ('withoutOutlier', include_wo)):
        q2[key] = {'byExcursion': dict(zip(OOG_NAMES, acc.pooled(v9row, 'oog', inc))),
                   'bySector': {SECTOR_NAMES[s]: dict(zip(OOG_NAMES, acc.pooled(v9row, 'oog x sector', inc)[4 * s:4 * s + 4]))
                                for s in range(7)},
                   'byBrightness': {BRIGHT_NAMES[b]: dict(zip(OOG_NAMES, acc.pooled(v9row, 'oog x brightness', inc)[4 * b:4 * b + 4]))
                                    for b in range(5)},
                   'louoA': dict(zip(OOG_NAMES, acc.pooled('17^3 LOUO a', 'oog', inc))),
                   'louoC': dict(zip(OOG_NAMES, acc.pooled('17^3 LOUO c', 'oog', inc)))}
    result['q2'] = q2
    # Q3
    q3_out = {}
    for s in range(6):
        per = []
        noise = []
        for v in videos:
            sn, cs, w = q3[v][0, s]
            if w <= 0:
                per.append(np.nan)
                noise.append(np.nan)
                continue
            per.append(np.degrees(np.arctan2(sn, cs)))
            e, o = q3[v][1, s], q3[v][2, s]
            if e[2] > 0 and o[2] > 0:
                noise.append(np.degrees(wrap(np.arctan2(e[0], e[1]) - np.arctan2(o[0], o[1]))))
            else:
                noise.append(np.nan)
        per, noise = np.array(per), np.array(noise)
        entry = {}
        for key, inc in (('all32', include_all), ('withoutOutlier', include_wo)):
            sel = (inc > 0) & np.isfinite(per)
            vals = per[sel]
            mean = float(vals.mean())
            sd = float(vals.std(ddof=1))
            nz = noise[(inc > 0) & np.isfinite(noise)]
            frame_sd = float(np.sqrt(np.mean(nz ** 2)) / 2) if len(nz) else None
            entry[key] = {'uploads': int(sel.sum()), 'meanDeg': mean, 'medianDeg': float(np.median(vals)),
                          'betweenUploadSDDeg': sd, 'frameNoiseSDDeg': frame_sd,
                          'sameSignAsMean': int((np.sign(vals) == np.sign(mean)).sum()),
                          'staticShare': float(mean ** 2 / (mean ** 2 + sd ** 2))}
        entry['perUploadDeg'] = {v: (None if not np.isfinite(x) else round(float(x), 2)) for v, x in zip(videos, per)}
        q3_out[SECTOR_NAMES[s]] = entry
    result['q3'] = {'note': 'decode hue error (master - decode at master luminance), chroma-weighted circular mean per '
                            'upload by decoded-hue sector; frameNoiseSD = RMS(even - odd) / 2', **q3_out}
    result['timings'] = timings
    result['peakRSSGB'] = rss()
    json.dump(result, open(output, 'w'), indent=1, default=float)

    # --- print ------------------------------------------------------------------------------------------------------
    print('\nheadline (all 32 | without outlier): colour total lumPart dH absDC lum chromaUnit hueDeg')
    for r in rows:
        a, b = result['rows'][r]['all32'], result['rows'][r]['withoutOutlier']
        print(f'  {r:50s} ' + ' '.join(f'{a[m]:.3f}' for m in ('colour', 'total', 'lumPart', 'dH', 'absDC', 'lum',
                                                               'chromaUnit', 'hueDeg'))
              + ' | ' + ' '.join(f'{b[m]:.3f}' for m in ('colour', 'total', 'lum', 'chromaUnit')))
    print('kill line:', json.dumps(q4['killLine']))
    print('timings', {k: round(v) for k, v in timings.items()}, 'peak RSS', rss(), 'GB', f'{time.time() - began:.0f} s')


if __name__ == '__main__':
    main()
