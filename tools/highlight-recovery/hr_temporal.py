"""Highlight recovery across frames: the per-frame recovery of `hr_core`
split into its map statistics and the full-resolution step, plus a state
that carries the noisy statistics from frame to frame.

`frame_stats(signal)` builds every map-resolution quantity `hr_core.recover`
uses, `apply_stats(signal, engine, stats)` finishes the frame from them, and
`apply_stats(s, e, frame_stats(s))` equals `hr_core.recover(s, e)` exactly
(tested). `TemporalRecovery` sits between the two.

What the state carries (all at map resolution, the same maps the GPU plan
builds; see TEMPORAL_RESULTS.md for why these):

  k      rim log-luminance slope, filled inward (stops per map pixel)
  glow   largest channel 1.5-4.5 map px outside the rim (the hard-edge guard)
  q      the light's colour, filled into clipped areas (3 channels)
  dome   the peak (stops) of the previous frame, used only for its own
         carry-over below

Each one is a running average with weight `alpha` for the new frame, and a
per-cell dead band: when the new value moves further from the average than
the band, the average follows to the edge of the band at once (a light
switching on or a blob arriving is not smoothed away; only small, noisy
moves are). The band is relative for k and glow and absolute for q.

Geometry (inside mask, depth d, radius rc, size guard) is never carried: it
comes from the current frame, so a moving or growing blob has no lag in its
shape. The dome is rebuilt each frame from the carried k and the current
geometry, then pulled towards the previous frame's dome where the blob has
not moved (both inside, change below the dome band).

Inside test at 1/4 maps (`inside_pool`): `hr_core` calls a map cell inside
when the mean of its fully-clipped weights is above 0.5, so a specular
smaller than a cell drops in and out of the map as it crosses the cell grid
(its peak flickers by about 0.03 stops). With `inside_pool='max'` a cell is
also inside when any of its pixels is fully clipped. 'auto' (the default)
uses max at map_scale > 1 and mean at full resolution, where both are the
same. On still frames this only changes speculars (closer to the truth);
lights, sun, broad areas and graphics are unchanged.

Sub-pixel depth (`subpixel_depth`, off by default): measures the depth to
where the soft clip coverage crosses 0.5 instead of to the nearest outside
map pixel, so it moves continuously with the light. It was measured and gave
no gain on lights and more flicker on speculars, so it stays off; the code
is kept for the record.

Scene cuts reset the state: the mean of the frame's 16x9 luma grid in log2
moves by more than `cut_stops` on average, or the clipped share of the frame
changes by more than `cut_clip_share` (absolute). The first frame of a shot
is the per-frame result exactly.
"""
import numpy as np

import hr_core as hr
from hr_core import (DEFAULTS, box_down, gradient_log2, jump_flood_distance, local_max_radius,
                     luma, max_within, push_pull, smoothstep, up_bilinear, eotf)


# --------------------------------------------------------------------------
# Per-frame recovery split in two
# --------------------------------------------------------------------------

def subpixel_jump_flood(inside, soft, level=0.5):
    """Depth to the soft contour `soft == level` instead of to the nearest
    outside pixel centre. Same jump flood, then per inside pixel one bilinear
    tap of `soft` one pixel inward from the nearest outside pixel along the
    line to it; the contour is placed by linear interpolation between the
    two. Returns d (0 outside)."""
    h, w = inside.shape
    big = 1 << 20
    sy = np.where(~inside, np.arange(h)[:, None], big).astype(np.int64)
    sx = np.where(~inside, np.arange(w)[None, :], big).astype(np.int64)
    yy, xx = np.mgrid[0:h, 0:w]
    step = 1 << int(np.ceil(np.log2(max(h, w))))
    while step >= 1:
        best_d = (sy - yy) ** 2 + (sx - xx) ** 2
        best_y, best_x = sy.copy(), sx.copy()
        for dy in (-step, 0, step):
            for dx in (-step, 0, step):
                if dy == 0 and dx == 0:
                    continue
                ny = np.clip(yy + dy, 0, h - 1); nx = np.clip(xx + dx, 0, w - 1)
                cy, cx = sy[ny, nx], sx[ny, nx]
                d = (cy - yy) ** 2 + (cx - xx) ** 2
                better = d < best_d
                best_d = np.where(better, d, best_d)
                best_y = np.where(better, cy, best_y)
                best_x = np.where(better, cx, best_x)
        sy, sx = best_y, best_x
        step //= 2
    vy, vx = (yy - sy).astype(float), (xx - sx).astype(float)
    dist = np.sqrt(vy * vy + vx * vx)
    valid = inside & (sy < big) & (dist > 0)
    dsafe = np.maximum(dist, 1e-9)
    # value at the outside pixel and one pixel inward along the line
    oy, ox = np.clip(sy, 0, h - 1), np.clip(sx, 0, w - 1)
    v0 = soft[oy, ox]
    ty, tx = oy + vy / dsafe, ox + vx / dsafe
    v1 = bilinear_at(soft, ty, tx)
    t = np.clip((level - v0) / np.maximum(v1 - v0, 1e-6), 0.0, 1.0)
    t = np.where(v1 > v0 + 1e-6, t, 0.5)
    d = np.where(valid, np.minimum(np.maximum(dist - t, 0.0), max(h, w)), 0.0)
    return d


def bilinear_at(a, y, x):
    h, w = a.shape
    y = np.clip(y, 0, h - 1); x = np.clip(x, 0, w - 1)
    y0 = np.floor(y).astype(int); x0 = np.floor(x).astype(int)
    y1 = np.minimum(y0 + 1, h - 1); x1 = np.minimum(x0 + 1, w - 1)
    fy, fx = y - y0, x - x0
    return (a[y0, x0] * (1 - fx) + a[y0, x1] * fx) * (1 - fy) + (a[y1, x0] * (1 - fx) + a[y1, x1] * fx) * fy


def frame_stats(signal, subpixel_depth=False, inside_pool='mean', **kw):
    """Everything `hr_core.recover` computes at map resolution."""
    o = dict(DEFAULTS, **kw)
    lin = eotf(signal)
    c = smoothstep(o['clip_lo'], o['clip_hi'], signal)
    c_any = c.max(axis=2)
    c_all = c.min(axis=2)
    f = o['map_scale']
    lin_m = box_down(lin, f)
    Y_m = luma(lin_m)
    any_m = box_down(c_any, f)
    all_m = box_down(c_all, f)
    h, w = Y_m.shape

    q_m = lin_m / np.maximum(Y_m, 1e-6)[..., None]
    max_m = lin_m.max(axis=2)
    wq = (1 - any_m) ** 2 * smoothstep(o['colour_lo'], o['colour_hi'], max_m)
    q_hat_m, wq_fill = push_pull(q_m, wq)
    conf = np.clip(wq_fill / o['colour_conf'], 0, 1)[..., None]
    q_hat_m = 1 + conf * (q_hat_m - 1)
    q_hat_m = q_hat_m / np.maximum(luma(q_hat_m), 1e-6)[..., None]

    if inside_pool == 'max' and f > 1:
        # a map cell counts as inside when any of its pixels is fully clipped:
        # a highlight smaller than a cell then stays in the map whatever its
        # position against the grid, instead of appearing and vanishing
        h0, w0 = (signal.shape[0] // f) * f, (signal.shape[1] // f) * f
        cmax = c_all[:h0, :w0].reshape(h0 // f, f, w0 // f, f).max(axis=(1, 3))
        inside = (all_m > 0.5) | (cmax > 0.99)
    else:
        inside = all_m > 0.5
    d = subpixel_jump_flood(inside, all_m) if subpixel_depth else jump_flood_distance(inside)
    rc = local_max_radius(d)
    outside_dist = jump_flood_distance(~inside)
    ring = (~inside) & (outside_dist > 0) & (outside_dist <= o['ring_px']) & (any_m < 0.5)
    k_ring = gradient_log2(Y_m)
    k_hat, kw_ = push_pull(k_ring, ring.astype(float))
    glow = (~inside) & (outside_dist > o['glow_in']) & (outside_dist <= o['glow_out'])
    glow_hat, _ = push_pull(max_m, glow.astype(float))
    rc_size = max_within(d, o['size_hi'] * h)
    size_w = 1 - smoothstep(o['size_lo'], o['size_hi'], rc_size / h)
    return dict(o=o, q=q_hat_m, k=k_hat, k_weight=kw_, glow=glow_hat, inside=inside, d=d, rc=rc,
                size_w=size_w, Y_m=Y_m, clip_share=float(c_all.mean()))


def dome_from(stats, k=None, glow=None):
    o = stats['o']
    k = stats['k'] if k is None else k
    glow = stats['glow'] if glow is None else glow
    k_eff = np.minimum(k, o['slope_cap'])
    hard_w = smoothstep(o['hard_lo'], o['hard_hi'], glow)
    d, rc, inside = stats['d'], stats['rc'], stats['inside']
    rcs = np.maximum(rc, 1e-6)
    dome = np.where(inside, k_eff * d * (1 - d / (2 * rcs)), 0.0) * stats['size_w'] * hard_w * o['dome_gain']
    return np.where(stats['k_weight'] > 1e-6, dome, 0.0)


def smooth_max(a, b, eps):
    """max(a, b) with the corner rounded over `eps` (same units)."""
    return 0.5 * (a + b + np.sqrt((a - b) ** 2 + eps * eps)) - 0.5 * eps


def apply_stats(signal, engine, stats, q=None, dome_m=None, smooth=0.0):
    """The full-resolution part of `hr_core.recover`, from map statistics."""
    o = stats['o']
    H, W = signal.shape[:2]
    lin = eotf(signal)
    Y = luma(lin)
    c = smoothstep(o['clip_lo'], o['clip_hi'], signal)
    c_any = c.max(axis=2)
    c_all = c.min(axis=2)
    q_hat_m = stats['q'] if q is None else q
    if dome_m is None:
        dome_m = dome_from(stats)
    f = o['map_scale']
    q_hat = up_bilinear(q_hat_m, (H, W)) if f > 1 else q_hat_m
    q_hat = q_hat / np.maximum(luma(q_hat), 1e-6)[..., None]
    dome = up_bilinear(dome_m, (H, W)) if f > 1 else dome_m

    base = engine.base(signal)
    base_lum = luma(base)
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
        if smooth > 0:
            # same choice in log2 with the corners rounded over `smooth` stops:
            # the hard max/min switches branch from one frame to the next as a
            # light moves or noise moves a channel, which shows as a kink
            ly = np.log2(np.maximum(Y, 1e-9))
            l_ls = np.log2(np.maximum(y_ls, 1e-9)) - ly
            l_lb = np.log2(np.maximum(y_lb, 1e-9)) - ly
            l = smooth_max(smooth_max(l_ls, l_lb, smooth), 0.0, smooth)
            cap = o['max_lift_stops']
            l = -smooth_max(-l, -cap, smooth)
            lift = np.maximum(l, 0.0) * c_any
            y_rec = Y * np.exp2(np.maximum(l, 0.0))
        else:
            y_rec = np.maximum.reduce([y_ls, y_lb, Y])
            y_rec = np.minimum(y_rec, Y * 2 ** o['max_lift_stops'])
            lift = np.log2(np.maximum(y_rec, 1e-9) / np.maximum(Y, 1e-9)) * c_any
        rec = np.maximum(lin, y_rec[..., None] * q_use)
        rec = lin + c * (rec - lin)
        q_out = rec / np.maximum(luma(rec), 1e-9)[..., None]
    y_scene = Y * np.exp2(lift + (dome * c_all if o['use_dome'] else 0.0))
    stops = np.log2(np.maximum(y_scene, 1.0))
    curve_lum = engine.tone_expand(np.minimum(y_scene, 1.0))
    curve_lum = np.maximum(curve_lum, base_lum)
    out_lum = np.where(stops > 0, engine.soft_excess(curve_lum, stops), curve_lum)
    return np.minimum(q_out * out_lum[..., None], engine.out_peak * 4)


# --------------------------------------------------------------------------
# Carry-over between frames
# --------------------------------------------------------------------------

TEMPORAL_DEFAULTS = dict(
    alpha=0.25,            # weight of the new frame in each running average
    k_band=0.15,           # dead band for the rim slope, relative (15%)
    glow_band=0.15,        # dead band for the glow, relative
    q_band=0.06,           # dead band for the colour ratios, absolute
    dome_band=0.04,        # dome carry-over: change (stops) below which the old dome is blended in
    dome_alpha=0.35,       # weight of the new dome where the old one is blended in
    cut_stops=0.5,         # scene cut: mean |change| of log2 luma on a 16x9 grid
    cut_clip_share=0.02,   # scene cut: change of the fully clipped share of the frame
    carry_k=True, carry_glow=True, carry_q=True, carry_dome=True,
    subpixel_depth=False,  # measured: no gain on lights, worse on speculars (TEMPORAL_RESULTS.md)
    inside_pool='auto',    # 'max' when the maps are smaller than the frame, else 'mean'
)


def _follow(avg, new, alpha, band, relative):
    """Running average with a dead band: inside the band, blend; outside,
    move to the edge of the band at once."""
    blended = avg + alpha * (new - avg)
    b = band * np.maximum(np.abs(new), np.abs(avg)) if relative else band
    if np.ndim(b) == 0 and new.ndim == 3:
        b = np.full(new.shape, b)
    lo, hi = new - b, new + b
    return np.clip(blended, lo, hi)


class TemporalRecovery:
    """Frame-by-frame recovery with statistics carried across frames.
    Call `step(signal)` once per frame in display order; returns the output
    linear RGB. `reset()` forgets the state (the engine would do this on a
    seek)."""

    def __init__(self, engine, **kw):
        self.engine = engine
        t = dict(TEMPORAL_DEFAULTS)
        rec_kw = {}
        for key, val in kw.items():
            if key in t:
                t[key] = val
            else:
                rec_kw[key] = val
        self.t = t
        self.rec_kw = rec_kw
        self.reset()

    def reset(self):
        self.state = None
        self.cuts = []
        self.frame = 0

    def _grid(self, Y_m):
        h, w = Y_m.shape
        gy, gx = 9, 16
        ys = (np.arange(gy + 1) * h) // gy
        xs = (np.arange(gx + 1) * w) // gx
        g = np.array([[Y_m[ys[i]:ys[i + 1], xs[j]:xs[j + 1]].mean() for j in range(gx)] for i in range(gy)])
        return np.log2(np.maximum(g, 1e-4))

    def is_cut(self, st):
        if self.state is None:
            return True
        g = self._grid(st['Y_m'])
        if np.abs(g - self.state['grid']).mean() > self.t['cut_stops']:
            return True
        if abs(st['clip_share'] - self.state['clip_share']) > self.t['cut_clip_share']:
            return True
        return False

    def step(self, signal):
        t = self.t
        pool = t['inside_pool']
        if pool == 'auto':
            pool = 'max' if self.rec_kw.get('map_scale', 1) > 1 else 'mean'
        st = frame_stats(signal, subpixel_depth=t['subpixel_depth'], inside_pool=pool, **self.rec_kw)
        cut = self.is_cut(st)
        if cut:
            if self.state is not None:
                self.cuts.append(self.frame)
            k, glow, q = st['k'], st['glow'], st['q']
            dome = dome_from(st)
        else:
            s = self.state
            k = _follow(s['k'], st['k'], t['alpha'], t['k_band'], True) if t['carry_k'] else st['k']
            glow = _follow(s['glow'], st['glow'], t['alpha'], t['glow_band'], True) if t['carry_glow'] else st['glow']
            if t['carry_q']:
                q = _follow(s['q'], st['q'], t['alpha'], t['q_band'], False)
                q = q / np.maximum(luma(q), 1e-6)[..., None]
            else:
                q = st['q']
            dome = dome_from(st, k=k, glow=glow)
            if t['carry_dome']:
                both = st['inside'] & s['inside']
                close = both & (np.abs(dome - s['dome']) < t['dome_band'])
                dome = np.where(close, s['dome'] + t['dome_alpha'] * (dome - s['dome']), dome)
        self.state = dict(k=k, glow=glow, q=q, dome=dome, inside=st['inside'],
                          grid=self._grid(st['Y_m']), clip_share=st['clip_share'])
        self.frame += 1
        return apply_stats(signal, self.engine, st, q=q, dome_m=dome)
