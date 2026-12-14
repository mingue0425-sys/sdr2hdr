"""Motion-compensated flicker: frame-to-frame change measured after the picture's own motion is taken out.

Why. `scripts/deblock_clip_flicker.py` (branch deblock-integrate) counts, inside the source flat mask, the pixels
whose 10-bit code changed since the previous frame. That count is also driven by anything that moves or drifts:
a smooth ramp shifted by a fraction of a code flips a band of pixels everywhere, while a staircase shifted by the
same amount flips only the pixels next to its steps. So when the deblock turns a staircase into a ramp, the old
count rises on a pan, a zoom or a slow fade even if nothing flickers. This module measures the same frames three
ways, side by side:

- legacy:  |Y(t) - Y(t-1)| in place, inside flat(t) & flat(t-1): the share that changed (> 0) and the mean. Same
           formulas as deblock_clip_flicker.py.
- mc:      the same two numbers on d = Y(t) - W(t), where W(t) is Y(t-1) moved by the motion field estimated on
           the SOURCE (bilinear): the share with |d| > 0.5 code and the mean |d|. Only the motion is taken out, so
           legacy / mc is how much of the old number was the picture moving.
- mc_lf:   the mean of |low-pass of (d - o)| (a 16-px box mean taken twice, about 31 px wide), o = mean of d over the valid area (a global fade or exposure
           change, reported as `fade`): the low-frequency part of the compensated change, i.e. patches that
           brighten or darken against the moving picture. Grain, dither and the rounding pattern of a moving or
           drifting ramp average out of it (on 10-bit codes a sub-code drift changes most pixels by 0 and a few by
           1, which the pixel measures count and the box mean does not); a cell switching the filter on and off
           does not average out. This is the measure to read as visible flicker.

The motion field comes from the source (one field per frame pair, used for every half), so off and on are
compensated identically. Estimation (numpy only): a global shift by phase correlation, then per 64-px tile the
best of a +-search block match around the global shift and around zero (at half resolution), refined at full
resolution and to a sub-pixel offset by a parabola on the SSD; tile vectors are interpolated bilinearly to every
pixel. A tile is left out (`unreliable`) where even the compensated source still differs by more than
max(1 code, 4 x the median tile); a pair is a scene cut, and left out of mc/mc_lf, when over half the tiles are
unreliable or the compensated source differs by more than 2 codes on average (legacy still counts it, like the
old script).

Command line (a clip from HDRSample --clip, as deblock_clip_flicker.py; see FLICKER_MC.md):
    python3 -I tools/deblock-reference/flicker_mc.py CLIP.mov SOURCE x,y,w,h [--from 1] [--frames 1200]
        [--json out.json] [--tile 64] [--search 8]
"""
import argparse
import json
import subprocess
import sys

import numpy as np

LF_BOX = 16
CHANGE_THRESHOLD = 0.5


# --- flat mask (the old script's: aligned 32-px source blocks spanning at most 1 code) ------------------------------

def flat_mask(src, group=32, range_codes=1.0):
    """True where the pixel's aligned group x group source block has max - min <= range_codes. Partial blocks at
    the right and bottom edges are judged on the pixels they hold (deblock_clip_flicker.py needs w, h divisible
    by 32 and gives the same mask then)."""
    src = np.asarray(src, dtype=np.float64)
    h, w = src.shape
    rows = np.arange(0, h, group)
    cols = np.arange(0, w, group)
    mx = np.maximum.reduceat(np.maximum.reduceat(src, rows, axis=0), cols, axis=1)
    mn = np.minimum.reduceat(np.minimum.reduceat(src, rows, axis=0), cols, axis=1)
    flat = (mx - mn) <= range_codes
    return np.repeat(np.repeat(flat, group, axis=0), group, axis=1)[:h, :w]


def box_mean(y, size):
    """size x size box mean with the window cut at the frame edges (mean of the real pixels it covers)."""
    y = np.asarray(y, dtype=np.float64)
    r = size // 2
    h, w = y.shape
    integral = np.zeros((h + 1, w + 1))
    integral[1:, 1:] = y.cumsum(0).cumsum(1)
    y0 = np.clip(np.arange(h) - r, 0, h)[:, None]
    y1 = np.clip(np.arange(h) + r + 1, 0, h)[:, None]
    x0 = np.clip(np.arange(w) - r, 0, w)[None, :]
    x1 = np.clip(np.arange(w) + r + 1, 0, w)[None, :]
    total = integral[y1, x1] - integral[y0, x1] - integral[y1, x0] + integral[y0, x0]
    return total / ((y1 - y0) * (x1 - x0))


# --- motion -------------------------------------------------------------------------------------------------------

def _half(a):
    h, w = a.shape
    a = a[:h // 2 * 2, :w // 2 * 2]
    return 0.25 * (a[0::2, 0::2] + a[1::2, 0::2] + a[0::2, 1::2] + a[1::2, 1::2])


def phase_shift(prev, cur, max_shift=None):
    """Integer (dy, dx) with cur(p) ~ prev(p - d), by phase correlation with a Hann window."""
    h, w = cur.shape
    win = np.outer(np.hanning(h), np.hanning(w))
    a = np.fft.rfft2((prev - prev.mean()) * win)
    b = np.fft.rfft2((cur - cur.mean()) * win)
    cross = b * np.conj(a)
    cross /= np.abs(cross) + 1e-9
    corr = np.fft.irfft2(cross, s=(h, w))
    if max_shift is not None:
        yy = np.minimum(np.arange(h), h - np.arange(h))[:, None]
        xx = np.minimum(np.arange(w), w - np.arange(w))[None, :]
        corr = np.where((yy <= max_shift) & (xx <= max_shift), corr, -np.inf)
    dy, dx = np.unravel_index(np.argmax(corr), corr.shape)
    return int(dy - h if dy > h // 2 else dy), int(dx - w if dx > w // 2 else dx)


def warp(img, vy, vx):
    """Bilinear sample of img at (y - vy, x - vx) for every pixel; returns (values, inside). vy, vx: scalars or
    per-pixel arrays. Points outside the frame are clamped to the edge and flagged False."""
    img = np.asarray(img, dtype=np.float64)
    h, w = img.shape
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    sy = yy - vy
    sx = xx - vx
    inside = (sy >= 0) & (sy <= h - 1) & (sx >= 0) & (sx <= w - 1)
    sy = np.clip(sy, 0, h - 1)
    sx = np.clip(sx, 0, w - 1)
    y0 = np.minimum(np.floor(sy).astype(np.int64), h - 2 if h > 1 else 0)
    x0 = np.minimum(np.floor(sx).astype(np.int64), w - 2 if w > 1 else 0)
    fy = sy - y0
    fx = sx - x0
    y1 = np.minimum(y0 + 1, h - 1)
    x1 = np.minimum(x0 + 1, w - 1)
    top = img[y0, x0] * (1 - fx) + img[y0, x1] * fx
    bot = img[y1, x0] * (1 - fx) + img[y1, x1] * fx
    return top * (1 - fy) + bot * fy, inside


def _tile_layout(h, w, tile):
    rows = list(range(0, h, tile))
    cols = list(range(0, w, tile))
    cy = np.array([top + min(tile, h - top) / 2.0 - 0.5 for top in rows])
    cx = np.array([left + min(tile, w - left) / 2.0 - 0.5 for left in cols])
    return rows, cols, cy, cx


def _cost_grids(cur, prev, tile, centres, r, power):
    """Per tile, mean |cur - prev(p - v)|**power for v = centre + d, d in [-r, r]^2 (integer). centres: (rows,
    cols, 2) integer vectors. Returns (rows, cols, 2r+1, 2r+1); index (r + dy, r + dx)."""
    h, w = cur.shape
    rows, cols, _, _ = _tile_layout(h, w, tile)
    reach = int(np.abs(centres).max()) + r + 2
    pp = np.pad(prev, reach, mode='edge')
    out = np.empty((len(rows), len(cols), 2 * r + 1, 2 * r + 1))
    for i, top in enumerate(rows):
        for j, left in enumerate(cols):
            ty, tx = min(tile, h - top), min(tile, w - left)
            vy, vx = int(centres[i, j, 0]), int(centres[i, j, 1])
            # prev(p - v) for v = (vy + d): window start = p - vy - d; d = +r at the low end of the window.
            y0, x0 = reach + top - vy - r, reach + left - vx - r
            win = pp[y0:y0 + ty + 2 * r, x0:x0 + tx + 2 * r]
            views = np.lib.stride_tricks.sliding_window_view(win, (ty, tx))
            diff = np.abs(views - cur[top:top + ty, left:left + tx][None, None])
            cost = (diff ** power).mean(axis=(2, 3)) if power != 1 else diff.mean(axis=(2, 3))
            out[i, j] = cost[::-1, ::-1]  # window offset k <-> d = r - k
    return out


def _sample_grid(grids, d, big):
    """Bilinear sample of each tile's grid at fractional offsets d (rows, cols, 2) (in grid units from the centre);
    outside the grid the edge value plus `big` per unit of overshoot."""
    r = (grids.shape[-1] - 1) // 2
    y = d[..., 0] + r
    x = d[..., 1] + r
    over = np.maximum(np.abs(np.clip(y, 0, 2 * r) - y), 0) + np.maximum(np.abs(np.clip(x, 0, 2 * r) - x), 0)
    y = np.clip(y, 0, 2 * r)
    x = np.clip(x, 0, 2 * r)
    y0 = np.minimum(np.floor(y).astype(int), 2 * r - 1)
    x0 = np.minimum(np.floor(x).astype(int), 2 * r - 1)
    fy, fx = y - y0, x - x0
    ii, jj = np.indices(y.shape)
    g = grids
    v = (g[ii, jj, y0, x0] * (1 - fy) * (1 - fx) + g[ii, jj, y0 + 1, x0] * fy * (1 - fx)
         + g[ii, jj, y0, x0 + 1] * (1 - fy) * fx + g[ii, jj, y0 + 1, x0 + 1] * fy * fx)
    return v + big * over


def _parabola(a, b, c):
    den = a - 2 * b + c
    return 0.0 if den <= 1e-12 else float(np.clip(0.5 * (a - c) / den, -0.5, 0.5))


class MotionField:
    """Motion between two source frames: a camera model (translation + zoom about the frame centre) fitted to all
    tiles at once, with per-tile exceptions where a tile clearly moves on its own.

    A single flat-sky tile cannot tell its motion (a vertical staircase step fixes x but not y, a plateau fixes
    nothing), so tiles are not matched one by one. Each 64-px tile gives a cost grid (mean |difference| at half
    resolution, +-(search/2 + 2) around the phase-correlation shift); the model minimises the sum of all grids, so
    tiles with structure in x, tiles with structure in y and textured tiles constrain it together. The translation
    is then refined at full resolution to a sub-pixel value with a parabola on the summed SSD of every tile. A tile
    keeps its own vector only where its own best match costs under 0.7x the model's and the minimum is distinct
    in both directions (local motion: a car, a waving tree).

    Attributes: vy, vx (dense, px; cur(p) ~ prev(p - v)); translation (dy, dx); zoom (scale - 1 per frame);
    tile_v; local (tiles with their own vector); reliable; mad; offset; cut; inside."""

    def __init__(self, prev, cur, tile=64, search=8, max_shift=None, zoom_range=0.03, local_gain=0.7, snap=0.1,
                 abs_floor=1.0, rel=4.0, cut_share=0.5, cut_mad=2.0):
        prev = np.asarray(prev, dtype=np.float64)
        cur = np.asarray(cur, dtype=np.float64)
        h, w = cur.shape
        self.shape, self.tile = (h, w), tile
        if max_shift is None:
            max_shift = min(h, w) // 4
        ph, ch = _half(prev), _half(cur)
        hh, hw = ch.shape
        gy, gx = phase_shift(ph, ch, max_shift // 2)
        if not np.abs(ch - warp(ph, gy, gx)[0]).mean() < 0.95 * np.abs(ch - ph).mean():
            gy, gx = 0, 0
        self.global_v = (2 * gy, 2 * gx)
        # Coarse: half resolution, half-size tiles, one grid per tile around the global shift.
        ht = tile // 2
        R = search // 2 + 2
        rows, cols, cy, cx = _tile_layout(hh, hw, ht)
        centre = np.zeros((len(rows), len(cols), 2), dtype=int)
        centre[..., 0], centre[..., 1] = gy, gx
        grids = _cost_grids(ch, ph, ht, centre, R, 1)
        # Weight: tiles whose best match is distinct in both directions (texture, corners) count fully; tiles with
        # structure in one direction only (a staircase step, an edge) or none count a fifth, so a static staircase
        # in intra-coded sky does not outvote moving detail.
        contrast = np.median(grids, axis=(2, 3)) - grids.min(axis=(2, 3))
        weight = np.where(self._distinct(grids) & (contrast > 0.3), 1.0, 0.2)
        grids = grids * weight[..., None, None]
        big = float(np.median(grids)) + 1.0
        ry = (cy - (hh - 1) / 2.0)[:, None] * np.ones((1, len(cols)))
        rx = (cx - (hw - 1) / 2.0)[None, :] * np.ones((len(rows), 1))

        def total(ty, tx, s):
            d = np.stack([ty + s * ry, tx + s * rx], axis=-1)
            return float(_sample_grid(grids, d, big).sum())

        summed = grids.sum(axis=(0, 1))
        k = np.unravel_index(np.argmin(summed), summed.shape)
        t0 = (k[0] - R, k[1] - R)
        best = (total(t0[0], t0[1], 0.0), float(t0[0]), float(t0[1]), 0.0)
        zero_zoom = best[0]
        for s in np.linspace(-zoom_range, zoom_range, 25):
            for dy in np.arange(-1.5, 1.51, 0.5):
                for dx in np.arange(-1.5, 1.51, 0.5):
                    c = total(t0[0] + dy, t0[1] + dx, s)
                    if c < best[0]:
                        best = (c, t0[0] + dy, t0[1] + dx, s)
        if best[3] != 0.0:
            # Refine the zoom around its best step.
            step = 2 * zoom_range / 24
            for s in np.linspace(best[3] - step, best[3] + step, 9):
                for dy in np.arange(-0.5, 0.51, 0.25):
                    for dx in np.arange(-0.5, 0.51, 0.25):
                        c = total(best[1] + dy, best[2] + dx, s)
                        if c < best[0]:
                            best = (c, best[1] + dy, best[2] + dx, s)
            if best[0] > 0.98 * zero_zoom:
                best = (zero_zoom, float(t0[0]), float(t0[1]), 0.0)
        zoom = best[3]
        # Model in full-resolution px.
        ty_full, tx_full = 2 * (gy + best[1]), 2 * (gx + best[2])
        frows, fcols, fcy, fcx = _tile_layout(h, w, tile)
        fry = (fcy - (h - 1) / 2.0)[:, None] * np.ones((1, len(fcols)))
        frx = (fcx - (w - 1) / 2.0)[None, :] * np.ones((len(frows), 1))
        model = np.stack([ty_full + zoom * fry, tx_full + zoom * frx], axis=-1)
        # Full resolution: SSD grids +-2 around each tile's rounded model vector, summed for a sub-pixel translation.
        # +-4 px: half resolution cannot represent an odd shift, and fine detail (pixel-level texture) only matches
        # at full resolution, so the integer translation is settled here, with the same tile weights.
        base = np.rint(model).astype(int)
        F = 4
        fine = _cost_grids(cur, prev, tile, base, F, 2)
        sad = np.sqrt(fine)
        fcon = np.median(sad, axis=(2, 3)) - sad.min(axis=(2, 3))
        fw = np.where(self._distinct(sad) & (fcon > 0.3), 1.0, 0.2)
        frac = model - base
        S = (fine * fw[..., None, None]).sum(axis=(0, 1))
        k = np.unravel_index(np.argmin(S[1:-1, 1:-1]), (2 * F - 1, 2 * F - 1))
        ky, kx = k[0] + 1, k[1] + 1
        dy = ky - F + _parabola(S[ky - 1, kx], S[ky, kx], S[ky + 1, kx])
        dx = kx - F + _parabola(S[ky, kx - 1], S[ky, kx], S[ky, kx + 1])
        shift = np.array([dy - frac[..., 0].mean(), dx - frac[..., 1].mean()])
        # Snap a translation within `snap` px of a whole pixel to it: the parabola on a grid dominated by contours in
        # one direction is a few hundredths of a pixel off in the other, and a bilinear warp of a 10-bit ramp turns
        # that into a residual along every rounding contour.
        for c, t_full in enumerate((ty_full, tx_full)):
            total_t = t_full + shift[c]
            if abs(total_t - round(total_t)) < snap:
                shift[c] = round(total_t) - t_full
        model = model + shift
        self.translation = (float(ty_full + shift[0]), float(tx_full + shift[1]))
        self.zoom = float(zoom)
        # Local exceptions: a tile whose own best clearly beats the model and is distinct in both directions.
        tile_v = model.copy()
        local = np.zeros(model.shape[:2], dtype=bool)
        mdl_half = np.stack([best[1] + zoom * ry, best[2] + zoom * rx], axis=-1)
        at_model = _sample_grid(grids, mdl_half, big)
        for i in range(len(rows)):
            for j in range(len(cols)):
                if i >= len(frows) or j >= len(fcols):
                    continue
                g = grids[i, j]
                kk = np.unravel_index(np.argmin(g), g.shape)
                b = g[kk]
                if not b < local_gain * at_model[i, j] - 0.01:
                    continue
                yy, xx = np.indices(g.shape)
                ring = (np.abs(yy - kk[0]) >= 2) | (np.abs(xx - kk[1]) >= 2)
                along_y = g[(np.abs(yy - kk[0]) >= 2) & (xx == kk[1])]
                along_x = g[(yy == kk[0]) & (np.abs(xx - kk[1]) >= 2)]
                if along_y.size == 0 or along_x.size == 0 or not ring.any():
                    continue
                if along_y.min() > 1.5 * b + 0.02 and along_x.min() > 1.5 * b + 0.02:
                    lv = np.array([2 * (gy + kk[0] - R), 2 * (gx + kk[1] - R)], dtype=int)
                    lg = _cost_grids(cur, prev, tile, np.broadcast_to(lv, model.shape).copy(), 2, 2)[i, j]
                    k2 = np.unravel_index(np.argmin(lg[1:-1, 1:-1]), (3, 3))
                    y2, x2 = k2[0] + 1, k2[1] + 1
                    tile_v[i, j] = (lv[0] + y2 - 2 + _parabola(lg[y2 - 1, x2], lg[y2, x2], lg[y2 + 1, x2]),
                                    lv[1] + x2 - 2 + _parabola(lg[y2, x2 - 1], lg[y2, x2], lg[y2, x2 + 1]))
                    local[i, j] = True
        self.tile_v, self.local = tile_v, local
        yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
        self.vy = self.translation[0] + zoom * (yy - (h - 1) / 2.0)
        self.vx = self.translation[1] + zoom * (xx - (w - 1) / 2.0)
        if local.any():
            lm = np.repeat(np.repeat(local, tile, axis=0), tile, axis=1)[:h, :w]
            ly = np.repeat(np.repeat(tile_v[..., 0], tile, axis=0), tile, axis=1)[:h, :w]
            lx = np.repeat(np.repeat(tile_v[..., 1], tile, axis=0), tile, axis=1)[:h, :w]
            self.vy = np.where(lm, ly, self.vy)
            self.vx = np.where(lm, lx, self.vx)
        comp, inside = warp(prev, self.vy, self.vx)
        d = cur - comp
        self.offset = float(np.median(d[inside])) if inside.any() else 0.0
        a = np.where(inside, np.abs(d - self.offset), np.nan)
        mad = np.full((len(frows), len(fcols)), np.nan)
        for i, top in enumerate(frows):
            for j, left in enumerate(fcols):
                block = a[top:top + tile, left:left + tile]
                if np.isfinite(block).any():
                    mad[i, j] = np.nanmean(block)
        self.mad = mad
        med = float(np.nanmedian(mad)) if np.isfinite(mad).any() else 0.0
        self.reliable = np.isfinite(mad) & (mad <= max(abs_floor, rel * med))
        self.cut = bool((~self.reliable).mean() > cut_share or med > cut_mad)
        self.inside = inside

    @staticmethod
    def _distinct(grids, margin=1.5, floor=0.02):
        """Per tile: the grid's minimum rises by margin x + floor at 2 steps along both axes."""
        rows, cols, n, _ = grids.shape
        out = np.zeros((rows, cols), dtype=bool)
        yy, xx = np.indices((n, n))
        for i in range(rows):
            for j in range(cols):
                g = grids[i, j]
                k = np.unravel_index(np.argmin(g), g.shape)
                ay = g[(np.abs(yy - k[0]) >= 2) & (xx == k[1])]
                ax = g[(yy == k[0]) & (np.abs(xx - k[1]) >= 2)]
                b = g[k]
                out[i, j] = ay.size > 0 and ax.size > 0 and ay.min() > margin * b + floor and ax.min() > margin * b + floor
        return out

    def pixel_reliable(self):
        """Per-pixel: inside the frame after the shift and in a reliable tile."""
        h, w = self.shape
        rel = np.repeat(np.repeat(self.reliable, self.tile, axis=0), self.tile, axis=1)[:h, :w]
        return rel & self.inside


class TrueMotion:
    """Stand-in for MotionField with a known field (synthetic study, oracle check)."""

    def __init__(self, vy, vx, shape):
        h, w = shape
        self.vy = np.broadcast_to(np.asarray(vy, dtype=np.float64), shape).copy()
        self.vx = np.broadcast_to(np.asarray(vx, dtype=np.float64), shape).copy()
        yy, xx = np.mgrid[0:h, 0:w]
        sy, sx = yy - self.vy, xx - self.vx
        self.inside = (sy >= 0) & (sy <= h - 1) & (sx >= 0) & (sx <= w - 1)
        self.cut = False
        self.offset = 0.0
        self.global_v = (0, 0)

    def pixel_reliable(self):
        return self.inside


# --- accumulation -------------------------------------------------------------------------------------------------

class FlickerMeter:
    """Feed frames one by one: add(source, {'off': Y, 'on': Y, ...}). Y in output codes (10-bit for the clips);
    source in 8-bit codes. summary() gives legacy, mc and mc_lf per name and the on/off ratios."""

    def __init__(self, names, tile=64, search=8, lf_box=LF_BOX, threshold=CHANGE_THRESHOLD, motion=None,
                 group=32):
        self.names = list(names)
        self.tile, self.search, self.lf_box, self.threshold, self.group = tile, search, lf_box, threshold, group
        self.motion = motion  # optional callable (t, prev_src, cur_src) -> field, for the oracle
        self.prev = None
        self.t = 0
        z = lambda: {'changed': 0.0, 'abs': 0.0, 'n': 0.0}
        self.legacy = {k: z() for k in self.names}
        self.mc = {k: {'changed': 0.0, 'abs': 0.0, 'lf': 0.0, 'n': 0.0, 'fade': 0.0} for k in self.names}
        self.pairs = 0
        self.cuts = []
        self.unreliable = []
        self.motion_px = []
        self.per_pair = []

    def add(self, source, frames):
        source = np.asarray(source, dtype=np.float64)
        flat = flat_mask(source, self.group)
        frames = {k: np.asarray(frames[k], dtype=np.float64) for k in self.names}
        if self.prev is not None:
            psrc, pflat, pframes = self.prev
            self._pair(psrc, source, pflat, flat, pframes, frames)
        self.prev = (source, flat, frames)
        self.t += 1

    def _pair(self, psrc, src, pflat, flat, pframes, frames):
        self.pairs += 1
        m_legacy = flat & pflat
        row = {'t': self.t}
        for k in self.names:
            d = np.abs(frames[k] - pframes[k])[m_legacy]
            acc = self.legacy[k]
            acc['changed'] += float((d > 0).sum())
            acc['abs'] += float(d.sum())
            acc['n'] += float(d.size)
            row[f'{k}_legacy_mean'] = float(d.mean()) if d.size else float('nan')
        field = (self.motion(self.t, psrc, src) if self.motion is not None
                 else MotionField(psrc, src, tile=self.tile, search=self.search))
        row['cut'] = bool(field.cut)
        row['motion'] = [float(np.median(field.vy)), float(np.median(field.vx))]
        self.motion_px.append(float(np.median(np.hypot(field.vy, field.vx))))
        if field.cut:
            self.cuts.append(self.t)
            self.per_pair.append(row)
            return
        prel = field.pixel_reliable()
        if hasattr(field, 'reliable'):
            self.unreliable.append(float((~field.reliable).mean()))
        # Previous flat mask carried along the motion (nearest).
        h, w = src.shape
        yy, xx = np.mgrid[0:h, 0:w]
        sy = np.clip(np.rint(yy - field.vy).astype(np.int64), 0, h - 1)
        sx = np.clip(np.rint(xx - field.vx).astype(np.int64), 0, w - 1)
        valid = flat & pflat[sy, sx] & prel
        if not valid.any():
            self.per_pair.append(row)
            return
        vf = valid.astype(np.float64)
        cover = box_mean(vf, self.lf_box)
        lf_ok = valid & (cover >= 0.5)
        cover2 = box_mean(np.where(lf_ok, 1.0, 0.0), self.lf_box)
        for k in self.names:
            comp, _ = warp(pframes[k], field.vy, field.vx)
            d = frames[k] - comp
            # The mean, not the median: on 10-bit codes a sub-code fade changes most pixels by 0 and a few by 1,
            # so the median is 0 while the mean is the fade.
            off = float(d[valid].mean())
            r = d - off
            a = np.abs(d[valid])
            lf = self._lowpass(r, valid, cover, lf_ok, cover2)
            acc = self.mc[k]
            acc['changed'] += float((a > self.threshold).sum())
            acc['abs'] += float(a.sum())
            acc['n'] += float(a.size)
            acc['lf'] += float(lf.sum()) * (a.size / max(lf.size, 1))
            acc['fade'] += abs(off) * a.size
            row[f'{k}_mc_mean'] = float(a.mean())
            row[f'{k}_mc_lf'] = float(lf.mean()) if lf.size else float('nan')
            row[f'{k}_fade'] = off
        self.per_pair.append(row)

    def _lowpass(self, r, valid, cover, lf_ok, cover2):
        """|tent mean of r| on lf_ok: a lf_box box mean taken twice (a triangle about 2 x lf_box wide), each pass
        over valid pixels only. One box pass leaves a rounding pattern of about 0.03 code from a 10-bit ramp of
        0.1 code/px (its period does not fit the box); the second pass takes it under 0.01."""
        m1 = box_mean(np.where(valid, r, 0.0), self.lf_box) / np.maximum(cover, 1e-9)
        m2 = box_mean(np.where(lf_ok, m1, 0.0), self.lf_box) / np.maximum(cover2, 1e-9)
        return np.abs(m2[lf_ok])

    def summary(self):
        out = {'pairs': self.pairs, 'cuts': self.cuts,
               'unreliable_tiles': float(np.mean(self.unreliable)) if self.unreliable else 0.0,
               'median_motion_px': float(np.median(self.motion_px)) if self.motion_px else 0.0,
               'per_name': {}}
        for k in self.names:
            lg, mc = self.legacy[k], self.mc[k]
            out['per_name'][k] = {
                'legacy_changed': lg['changed'] / lg['n'] if lg['n'] else float('nan'),
                'legacy_mean': lg['abs'] / lg['n'] if lg['n'] else float('nan'),
                'mc_changed': mc['changed'] / mc['n'] if mc['n'] else float('nan'),
                'mc_mean': mc['abs'] / mc['n'] if mc['n'] else float('nan'),
                'mc_lf': mc['lf'] / mc['n'] if mc['n'] else float('nan'),
                'fade': mc['fade'] / mc['n'] if mc['n'] else float('nan'),
                'legacy_pixels': lg['n'], 'mc_pixels': mc['n'],
            }
        return out


def ratios(summary, on='on', off='off'):
    """on/off for each measure, and the inflation of the old measure: legacy ratio / mc ratio."""
    a, b = summary['per_name'][on], summary['per_name'][off]
    q = lambda k: a[k] / b[k] if b[k] else float('inf')
    r = {k: q(k) for k in ('legacy_changed', 'legacy_mean', 'mc_changed', 'mc_mean', 'mc_lf')}
    r['inflation_changed'] = r['legacy_changed'] / r['mc_changed'] if r['mc_changed'] else float('inf')
    r['inflation_mean'] = r['legacy_mean'] / r['mc_mean'] if r['mc_mean'] else float('inf')
    return r


def format_summary(summary, names, unit='10-bit codes'):
    lines = [f"pairs {summary['pairs']}, scene cuts left out of mc {summary['cuts']}, "
             f"unreliable tiles {summary['unreliable_tiles']:.1%}, median motion {summary['median_motion_px']:.2f} px/frame"]
    lines.append(f"{'':<6}{'legacy changed':>15}{'legacy mean':>13}{'mc changed':>12}{'mc mean':>10}{'mc_lf':>9}{'fade':>8}"
                 f"   ({unit})")
    for k in names:
        p = summary['per_name'][k]
        lines.append(f"{k:<6}{p['legacy_changed']:15.4f}{p['legacy_mean']:13.4f}{p['mc_changed']:12.4f}"
                     f"{p['mc_mean']:10.4f}{p['mc_lf']:9.4f}{p['fade']:8.4f}")
    if 'on' in names and 'off' in names:
        r = ratios(summary)
        lines.append(f"{'on/off':<6}{r['legacy_changed']:15.3f}{r['legacy_mean']:13.3f}{r['mc_changed']:12.3f}"
                     f"{r['mc_mean']:10.3f}{r['mc_lf']:9.3f}")
        lines.append(f"inflation of the old measure (legacy ratio / mc ratio): changed x{r['inflation_changed']:.2f}, "
                     f"mean x{r['inflation_mean']:.2f}")
    return '\n'.join(lines)


# --- command line: an off | on clip from HDRSample --clip ----------------------------------------------------------

GAP = 16


def _reader(cmd, nbytes):
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    try:
        while True:
            b = p.stdout.read(nbytes)
            if len(b) < nbytes:
                return
            yield b
    finally:
        if p.poll() is None:
            p.kill()
        p.stdout.close()
        p.wait()


def main(argv=None):
    ap = argparse.ArgumentParser(description='Old and motion-compensated flicker of an off | on HDRSample clip.')
    ap.add_argument('clip', help='OUT.mov from HDRSample --source-study ... --clip (off | 16-px gap | on)')
    ap.add_argument('source', help='the SDR source video the clip was made from')
    ap.add_argument('crop', help='x,y,w,h as given to HDRSample --crop')
    ap.add_argument('--from', dest='start', type=float, default=1.0, help="the clip's --from in seconds (default 1)")
    ap.add_argument('--frames', type=int, default=1200, help='at most this many frames (default 1200)')
    ap.add_argument('--tile', type=int, default=64)
    ap.add_argument('--search', type=int, default=8, help='local search reach in px around the global shift')
    ap.add_argument('--json', help='write the summary and the per-pair numbers here')
    args = ap.parse_args(argv)
    x, y, w, h = [int(v) for v in args.crop.split(',')]
    width = 2 * w + GAP
    clip = _reader(['ffmpeg', '-v', 'error', '-i', args.clip, '-frames:v', str(args.frames),
                    '-f', 'rawvideo', '-pix_fmt', 'gray10le', '-'], width * h * 2)
    src = _reader(['ffmpeg', '-v', 'error', '-ss', str(args.start), '-i', args.source, '-frames:v', str(args.frames),
                   '-vf', f'crop={w}:{h}:{x}:{y}', '-f', 'rawvideo', '-pix_fmt', 'gray', '-'], w * h)
    meter = FlickerMeter(['off', 'on'], tile=args.tile, search=args.search)
    n = 0
    try:
        for a, b in zip(clip, src):
            Y = np.frombuffer(a, '<u2').reshape(h, width).astype(np.float64)
            s = np.frombuffer(b, np.uint8).reshape(h, w)
            meter.add(s, {'off': Y[:, :w], 'on': Y[:, w + GAP:]})
            n += 1
            if n % 100 == 0:
                print(f'{n} frames', file=sys.stderr)
    finally:
        clip.close()
        src.close()
    s = meter.summary()
    print(f'frames {n}')
    print(format_summary(s, ['off', 'on']))
    if args.json:
        with open(args.json, 'w') as f:
            json.dump({'clip': args.clip, 'crop': [x, y, w, h], 'frames': n, 'summary': s,
                       'ratios': ratios(s) if n > 1 else None, 'per_pair': meter.per_pair}, f, indent=1)


if __name__ == '__main__':
    main()
