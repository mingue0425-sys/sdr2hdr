"""Chroma deblock prototype: the luma deblock (round 2 spatial filter, round 4 temporal/motion filter) run on the
4:2:0 Cb and Cr planes at chroma resolution, with two guards of its own.

Per frame, for each of Cb and Cr at chroma resolution (an 8x8 chroma cell is 16x16 luma px, levels 8...128 chroma px
are 16...256 luma px, so a 16-chroma-px transform block, 32 luma px, is two cells):
1. The plane's smooth value S and weight W exactly as the luma filter computes them (motion.smooth_parts, gradient
   gate, range 1 code), or, with temporal=True, from the plane's own MotionDeblock state (running average, noise
   allowance, motion candidates, cut reset, fade-in, held smooth value).
2. Joint gate: both planes use W = min(W_Cb, W_Cr) (and the temporal fade of the less settled plane). Smoothing one
   plane where the other is held changes hue along a contour; with one weight both move together or not at all.
3. Luma guard (luma_guard codes, None to switch it off): a chroma cell whose co-sited 16x16 luma block departs from
   its own least-squares plane by more than luma_guard codes holds a real luma edge or texture. Chroma there belongs
   to an object, not to a sky, so the weight is 0 in that cell, rising to the filter's own weight across one cell
   (bilinear between corners, as the level weights do), so the guard adds no step of its own.
4. Output = C + clamp(W (S - C), +-clamp_codes), per plane, in chroma code units, before upsampling.

The engine upsamples after this (nearest or siting-aware bilinear), so nothing here depends on siting.
"""
import os
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import deblock_reference as ref  # noqa: E402
from motion import MotionDeblock, smooth_parts  # noqa: E402
from temporal import CELL  # noqa: E402


def luma_guard_weight(y, chroma_shape, limit):
    """Per chroma pixel weight 0...1 from the luma under it: 0 in a chroma cell whose 16x16 luma block departs from
    its plane by more than limit codes, 1 where no such cell touches, bilinear between cell corners."""
    hc, wc = chroma_shape
    # Luma at chroma resolution, kept at 2x2 detail: the plane fit runs on 16x16 luma blocks (2 x 8-px cells).
    y = np.asarray(y, dtype=np.float64)[:2 * hc, :2 * wc]
    big = 2 * CELL
    ny, nx = -(-hc // CELL), -(-wc // CELL)
    pad = np.full((ny * big, nx * big), np.nan)
    pad[:y.shape[0], :y.shape[1]] = y
    blocks = pad.reshape(ny, big, nx, big)
    v, u = np.mgrid[0:big, 0:big].astype(np.float64)
    u, v = u - u.mean(), v - v.mean()
    real = ~np.isnan(blocks)
    b = np.where(real, blocks, 0.0)
    n = real.sum(axis=(1, 3))
    mean = b.sum(axis=(1, 3)) / np.maximum(n, 1)
    su = (b * u[None, :, None, :]).sum(axis=(1, 3)) / (u * u).sum()
    sv = (b * v[None, :, None, :]).sum(axis=(1, 3)) / (v * v).sum()
    plane = mean[:, None, :, None] + su[:, None, :, None] * u[None, :, None, :] + sv[:, None, :, None] * v[None, :, None, :]
    dev = np.where(real, np.abs(blocks - plane), 0.0).max(axis=(1, 3))
    ok = (dev <= limit).astype(np.float64)
    # Corner lattice: a corner is 1 when every cell touching it is ok; bilinear between corners (cell-edge aligned).
    padded = np.pad(ok, 1, mode='edge')
    corner = np.minimum.reduce([padded[:-1, :-1], padded[:-1, 1:], padded[1:, :-1], padded[1:, 1:]])
    ty = (np.arange(hc) + 0.5) / CELL
    tx = (np.arange(wc) + 0.5) / CELL
    y0, x0 = np.floor(ty).astype(int), np.floor(tx).astype(int)
    fy, fx = (ty - y0)[:, None], (tx - x0)[None, :]
    y1, x1 = np.minimum(y0 + 1, ny), np.minimum(x0 + 1, nx)
    w = ((corner[y0][:, x0] * (1 - fx) + corner[y0][:, x1] * fx) * (1 - fy)
         + (corner[y1][:, x0] * (1 - fx) + corner[y1][:, x1] * fx) * fy)
    cell = ok[np.minimum(np.arange(hc) // CELL, ny - 1)][:, np.minimum(np.arange(wc) // CELL, nx - 1)]
    return np.where(cell > 0, w, 0.0)


class PlaneDeblock(MotionDeblock):
    """MotionDeblock that hands back its correction and weight instead of the clamped output, so the two chroma
    planes can share one weight. Same state and decisions as MotionDeblock.__call__ (round 4 pick)."""

    def parts(self, c, cut=False):
        c = np.asarray(c, dtype=np.float64)
        pick = None
        if self.average is None or cut or self.average.shape != c.shape:
            if self.average is not None:
                self.cuts.append(len(self.reset_share))
            self.reset_share.append(1.0)
            self.vectors.append((0, 0))
            self.moved_share.append(0.0)
            self._restart(c)
        else:
            pick = self._update(c)
        if float(np.median(self.noise)) < self.grain_on or self.noise_count.max() == 0:
            self.single_frames += 1
            s, w = smooth_parts(c, self.kw['variant'], 'gradient', range_codes=self.kw['range_codes'])
            s = self._hold(s, w, pick)
            return s - c, w, np.ones_like(c)
        allowance = self.allowance_k * self.noise * np.sqrt(self.variance)
        mean_noise = self.noise / CELL * np.sqrt(self.variance)
        slack = self.slack_k * mean_noise + self.deadband + 3.0 * self.noise / CELL
        s, w = smooth_parts(self.average, self.kw['variant'], 'cells', allowance, slack, self.kw['range_codes'])
        s = self._hold(s, w, pick)
        fade = self.confidence(c.shape) if self.fade_in else np.ones_like(c)
        return s - self.base(self.average), w, fade


class ChromaDeblock:
    """Per-stream chroma deblock. Call with (cb, cr, y) per frame (chroma planes at chroma resolution, stored luma at
    luma resolution, all in 8-bit code units); returns (cb, cr) deblocked. temporal=False is the round 2 single-frame
    filter per plane; temporal=True the round 4 filter per plane. joint and luma_guard as in the module docstring."""

    def __init__(self, temporal=True, joint=True, luma_guard=1.5, clamp_codes=1.0, range_codes=1.0, variant='128',
                 strength=1.0):
        self.temporal = temporal
        self.joint = joint
        self.luma_guard = luma_guard
        self.clamp = clamp_codes
        self.range = range_codes
        self.variant = variant
        self.strength = strength
        self.planes = [PlaneDeblock(variant=variant, range_codes=range_codes, clamp_codes=clamp_codes)
                       for _ in range(2)] if temporal else None
        self.last_weight = None

    def _parts(self, i, c, cut):
        if self.temporal:
            return self.planes[i].parts(c, cut)
        s, w = smooth_parts(c, self.variant, 'gradient', range_codes=self.range)
        return s - c, w, np.ones_like(c)

    def __call__(self, cb, cr, y=None, cut=False):
        if self.strength <= 0:
            return np.asarray(cb, float).copy(), np.asarray(cr, float).copy()
        planes = [np.asarray(cb, dtype=np.float64), np.asarray(cr, dtype=np.float64)]
        parts = [self._parts(i, c, cut) for i, c in enumerate(planes)]
        weights = [p[1] * p[2] for p in parts]
        if self.joint:
            shared = np.minimum(weights[0], weights[1])
            weights = [shared, shared]
        if self.luma_guard is not None and y is not None:
            g = luma_guard_weight(y, planes[0].shape, self.luma_guard)
            weights = [w * g for w in weights]
        self.last_weight = weights[0]
        out = []
        for c, (corr, _, _), w in zip(planes, parts, weights):
            out.append(c + min(self.strength, 1.0) * np.clip(w * corr, -self.clamp, self.clamp))
        return out[0], out[1]
