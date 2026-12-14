"""Offline highlight recovery: the whole clip is known before any frame is
written, so the recovery can look at frames on both sides of the current one
and never across a scene cut.

Three passes over a shot list:

1. Statistics. `hr_temporal.frame_stats` for every frame, and the same scene
   cut test as `TemporalRecovery` (16x9 log-luma grid, clipped share). Cuts
   split the clip into shots; nothing below crosses a shot boundary.
2. Map statistics, both directions. k, glow and q are run through the same
   running average with a dead band as `TemporalRecovery`, once forwards and
   once backwards inside the shot, and the two runs are averaged (a
   zero-phase version of the realtime filter: no lag, and the first frames of
   a shot are smoothed by the frames after them). The dome is rebuilt from the
   smoothed k and glow with each frame's own geometry, then averaged with its
   neighbours' domes over +-`dome_window` frames where the blob is inside in
   every frame and the dome moved less than `dome_band`.
3. Per-pixel gain, motion-compensated. The realtime study found most of the
   remaining flicker in the partly clipped band at the rim of each highlight,
   where the clipped channels are rebuilt pixel by pixel (`hr_core`'s least
   squares and lower bound). Map statistics cannot reach it. Here each
   frame's recovered gain in stops, G = log2(recovered scene luminance / SDR
   luminance), is averaged with the gains of the frames within
   +-`window` along each highlight's own motion. The motion comes from the
   frames themselves: highlights are labelled (connected areas of any-channel
   clipping), tracked by their coverage-weighted centre to the nearest blob
   of similar size in the neighbour frame, and the neighbour's gain is read
   at the shifted position (bilinear). A neighbour sample is only used where
   it is within `gain_band` stops of the current gain (so a light switching
   on, two lights crossing, or a wrong match is not smeared).

Colour (the recovered chromaticity) is taken from each frame as it is; only
the luminance gain is filtered. Frame order matters only inside a shot.

`OfflineRecovery(engine, **kw).run(signals)` returns the outputs for the
list of frames. With window=0, dome_window=0 and the map averaging off it
equals per-frame `hr_core.recover` exactly (tested).
"""
import numpy as np

import hr_temporal as ht
from hr_core import eotf, luma, smoothstep, up_bilinear

OFFLINE_DEFAULTS = dict(
    alpha=0.25, k_band=0.15, glow_band=0.15, q_band=0.06,   # map averaging, as TemporalRecovery
    smooth_maps=True,
    dome_window=2, dome_band=0.04,
    window=2,               # per-pixel gain: frames on each side
    sigma=1.5,              # Gaussian weight over frame distance
    gain_band=0.25,         # stops: neighbour gain further than this from the current is not used
    blob_threshold=0.05,    # any-channel clip weight that makes a pixel part of a highlight
    blob_grow=3,            # px the blob area is grown by for the motion field
    match_radius=12.0,      # px per frame of distance for a blob match
    match_area=2.0,         # area ratio allowed for a match
    cut_stops=0.5, cut_clip_share=0.02,
    inside_pool='auto',
)


# --------------------------------------------------------------------------
# Full-resolution step split once more: gain, then the engine curve
# --------------------------------------------------------------------------

def recovered_parts(signal, engine, stats, q=None, dome_m=None):
    """`hr_temporal.apply_stats` up to the recovered scene luminance.
    Returns Y (SDR luminance), y_scene, q_out (output chromaticity) and the
    current engine's luminance (the floor)."""
    o = stats['o']
    H, W = signal.shape[:2]
    lin = eotf(signal)
    Y = luma(lin)
    c = smoothstep(o['clip_lo'], o['clip_hi'], signal)
    c_any = c.max(axis=2)
    c_all = c.min(axis=2)
    q_hat_m = stats['q'] if q is None else q
    if dome_m is None:
        dome_m = ht.dome_from(stats)
    f = o['map_scale']
    q_hat = up_bilinear(q_hat_m, (H, W)) if f > 1 else q_hat_m
    q_hat = q_hat / np.maximum(luma(q_hat), 1e-6)[..., None]
    dome = up_bilinear(dome_m, (H, W)) if f > 1 else dome_m
    base_lum = luma(engine.base(signal))
    lift = np.zeros_like(Y)
    q_out = lin / np.maximum(Y, 1e-9)[..., None]
    if o['use_hue']:
        q_core = 1 + o['core_chroma'] * (q_hat - 1)
        q_core = q_core / np.maximum(luma(q_core), 1e-6)[..., None]
        q_use = q_hat + c_all[..., None] * (q_core - q_hat)
        u = 1 - c
        num = (u * lin * q_use).sum(axis=2)
        den = (u * q_use * q_use).sum(axis=2)
        y_ls = np.where(den > 1e-6, num / np.maximum(den, 1e-9), 0.0)
        y_lb = (c * lin / np.maximum(q_use, 1e-3)).max(axis=2)
        y_rec = np.maximum.reduce([y_ls, y_lb, Y])
        y_rec = np.minimum(y_rec, Y * 2 ** o['max_lift_stops'])
        lift = np.log2(np.maximum(y_rec, 1e-9) / np.maximum(Y, 1e-9)) * c_any
        rec = np.maximum(lin, y_rec[..., None] * q_use)
        rec = lin + c * (rec - lin)
        q_out = rec / np.maximum(luma(rec), 1e-9)[..., None]
    y_scene = Y * np.exp2(lift + (dome * c_all if o['use_dome'] else 0.0))
    return dict(Y=Y, y_scene=y_scene, q_out=q_out, base_lum=base_lum, c_any=c_any)


def finish(engine, y_scene, q_out, base_lum):
    """The engine curve part of `apply_stats`."""
    stops = np.log2(np.maximum(y_scene, 1.0))
    curve_lum = engine.tone_expand(np.minimum(y_scene, 1.0))
    curve_lum = np.maximum(curve_lum, base_lum)
    out_lum = np.where(stops > 0, engine.soft_excess(curve_lum, stops), curve_lum)
    return np.minimum(q_out * out_lum[..., None], engine.out_peak * 4)


# --------------------------------------------------------------------------
# Highlight tracking
# --------------------------------------------------------------------------

def label(mask):
    """4-connected components; 0 is background, labels 1..n."""
    h, w = mask.shape
    big = h * w + 1
    lab = np.where(mask, np.arange(1, h * w + 1).reshape(h, w), big)
    while True:
        p = np.pad(lab, 1, constant_values=big)
        m = np.minimum.reduce([lab, p[:-2, 1:-1], p[2:, 1:-1], p[1:-1, :-2], p[1:-1, 2:]])
        m = np.where(mask, m, big)
        # pointer jumping: follow each label to the label of the pixel it names
        flat = m.ravel()
        idx = np.where(flat < big, flat - 1, 0)
        m2 = np.where(flat < big, np.minimum(flat, flat[idx]), big).reshape(h, w)
        if np.array_equal(m2, lab):
            break
        lab = m2
    lab = np.where(mask, lab, 0)
    _, inv = np.unique(lab, return_inverse=True)
    return inv.reshape(h, w)


def blobs(c_any, threshold):
    lab = label(c_any > threshold)
    n = lab.max()
    if n == 0:
        return lab, np.zeros((0, 2)), np.zeros(0)
    yy, xx = np.mgrid[0:lab.shape[0], 0:lab.shape[1]]
    wgt = c_any.ravel()
    l = lab.ravel()
    area = np.bincount(l, minlength=n + 1)[1:].astype(float)
    sw = np.bincount(l, weights=wgt, minlength=n + 1)[1:]
    cy = np.bincount(l, weights=wgt * yy.ravel(), minlength=n + 1)[1:] / np.maximum(sw, 1e-9)
    cx = np.bincount(l, weights=wgt * xx.ravel(), minlength=n + 1)[1:] / np.maximum(sw, 1e-9)
    return lab, np.stack([cy, cx], axis=1), area


def grow_labels(lab, r):
    """Grow each label by r px into the background (first come wins)."""
    out = lab.copy()
    for _ in range(r):
        p = np.pad(out, 1)
        nb = np.maximum.reduce([p[:-2, 1:-1], p[2:, 1:-1], p[1:-1, :-2], p[1:-1, 2:]])
        out = np.where(out == 0, nb, out)
    return out


def match(cen_a, area_a, cen_b, area_b, radius, area_ratio):
    """For each blob of a, the index of its blob in b, or -1."""
    res = -np.ones(len(cen_a), dtype=int)
    if len(cen_a) == 0 or len(cen_b) == 0:
        return res
    d = np.sqrt(((cen_a[:, None, :] - cen_b[None, :, :]) ** 2).sum(axis=2))
    ratio = np.maximum(area_a[:, None], area_b[None, :]) / np.maximum(np.minimum(area_a[:, None], area_b[None, :]), 1)
    d = np.where((d <= radius) & (ratio <= area_ratio), d, np.inf)
    # greedy, closest pairs first, one to one
    order = np.dstack(np.unravel_index(np.argsort(d, axis=None), d.shape))[0]
    used_b = set()
    for i, j in order:
        if not np.isfinite(d[i, j]):
            break
        if res[i] < 0 and j not in used_b:
            res[i] = j
            used_b.add(j)
    return res


# --------------------------------------------------------------------------
# The offline recovery
# --------------------------------------------------------------------------

def _grid(Y_m):
    h, w = Y_m.shape
    ys = (np.arange(10) * h) // 9
    xs = (np.arange(17) * w) // 16
    g = np.array([[Y_m[ys[i]:ys[i + 1], xs[j]:xs[j + 1]].mean() for j in range(16)] for i in range(9)])
    return np.log2(np.maximum(g, 1e-4))


class OfflineRecovery:
    def __init__(self, engine, **kw):
        self.engine = engine
        t = dict(OFFLINE_DEFAULTS)
        rec_kw = {}
        for key, val in kw.items():
            if key in t:
                t[key] = val
            else:
                rec_kw[key] = val
        self.t, self.rec_kw = t, rec_kw
        self.cuts = []

    def shots(self, stats):
        t = self.t
        bounds, prev = [0], None
        for i, st in enumerate(stats):
            g = _grid(st['Y_m'])
            if prev is not None:
                if (np.abs(g - prev[0]).mean() > t['cut_stops']
                        or abs(st['clip_share'] - prev[1]) > t['cut_clip_share']):
                    bounds.append(i)
            prev = (g, st['clip_share'])
        self.cuts = bounds[1:]
        bounds.append(len(stats))
        return [(bounds[i], bounds[i + 1]) for i in range(len(bounds) - 1)]

    def _bidir(self, seq, band, relative):
        a = self.t['alpha']
        fwd, bwd = [seq[0]], [seq[-1]]
        for v in seq[1:]:
            fwd.append(ht._follow(fwd[-1], v, a, band, relative))
        for v in seq[-2::-1]:
            bwd.append(ht._follow(bwd[-1], v, a, band, relative))
        bwd = bwd[::-1]
        return [0.5 * (f + b) for f, b in zip(fwd, bwd)]

    def run(self, signals):
        t = self.t
        pool = t['inside_pool']
        if pool == 'auto':
            pool = 'max' if self.rec_kw.get('map_scale', 1) > 1 else 'mean'
        stats = [ht.frame_stats(s, inside_pool=pool, **self.rec_kw) for s in signals]
        n = len(signals)
        ks, glows, qs = [s['k'] for s in stats], [s['glow'] for s in stats], [s['q'] for s in stats]
        domes = [None] * n
        shots = self.shots(stats)
        for a, b in shots:
            if t['smooth_maps'] and b - a > 1:
                ks[a:b] = self._bidir(ks[a:b], t['k_band'], True)
                glows[a:b] = self._bidir(glows[a:b], t['glow_band'], True)
                qq = self._bidir(qs[a:b], t['q_band'], False)
                qs[a:b] = [q / np.maximum(luma(q), 1e-6)[..., None] for q in qq]
            for i in range(a, b):
                domes[i] = ht.dome_from(stats[i], k=ks[i], glow=glows[i])
            if t['dome_window'] > 0:
                raw = domes[a:b]
                for i in range(a, b):
                    acc = raw[i - a].copy()
                    cnt = np.ones_like(acc)
                    for j in range(max(a, i - t['dome_window']), min(b, i + t['dome_window'] + 1)):
                        if j == i:
                            continue
                        ok = stats[i]['inside'] & stats[j]['inside'] & (np.abs(raw[j - a] - raw[i - a]) < t['dome_band'])
                        acc += np.where(ok, raw[j - a], 0.0)
                        cnt += ok
                    domes[i] = acc / cnt
        parts = [recovered_parts(signals[i], self.engine, stats[i], q=qs[i], dome_m=domes[i]) for i in range(n)]
        gains = [np.log2(np.maximum(p['y_scene'], 1e-9) / np.maximum(p['Y'], 1e-9)) for p in parts]
        if t['window'] > 0:
            gains = self._filter_gains(parts, gains, shots)
        return [finish(self.engine, parts[i]['Y'] * np.exp2(gains[i]), parts[i]['q_out'], parts[i]['base_lum'])
                for i in range(n)]

    def _filter_gains(self, parts, gains, shots):
        t = self.t
        n = len(parts)
        H, W = gains[0].shape
        yy, xx = np.mgrid[0:H, 0:W].astype(float)
        tracked = [blobs(p['c_any'], t['blob_threshold']) for p in parts]
        grown = [grow_labels(lab, t['blob_grow']) for lab, _, _ in tracked]
        out = []
        for a, b in shots:
            for i in range(a, b):
                lab_i, cen_i, area_i = tracked[i]
                acc = gains[i].copy()
                wsum = np.ones_like(acc)
                for j in range(max(a, i - t['window']), min(b, i + t['window'] + 1)):
                    if j == i:
                        continue
                    lab_j, cen_j, area_j = tracked[j]
                    m = match(cen_i, area_i, cen_j, area_j, t['match_radius'] * abs(j - i), t['match_area'])
                    dy, dx = np.zeros((H, W)), np.zeros((H, W))
                    have = np.zeros((H, W), bool)
                    for bi, bj in enumerate(m):
                        if bj < 0:
                            continue
                        sel = grown[i] == bi + 1
                        dy[sel] = cen_j[bj, 0] - cen_i[bi, 0]
                        dx[sel] = cen_j[bj, 1] - cen_i[bi, 1]
                        have |= sel
                    # pixels with no highlight here or no matched blob: same position
                    gj = ht.bilinear_at(gains[j], yy + dy, xx + dx)
                    ok = np.abs(gj - gains[i]) < t['gain_band']
                    # a highlight pixel whose blob found no partner is not averaged
                    ok &= have | (parts[i]['c_any'] <= 0)
                    w = np.exp(-0.5 * ((j - i) / t['sigma']) ** 2) * ok
                    acc += w * gj
                    wsum += w
                out.append(acc / wsum)
        return out
