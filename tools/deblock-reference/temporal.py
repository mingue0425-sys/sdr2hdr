"""Temporal deblock (round 3): find the staircase on a running average of the frames, correct each frame with it,
and keep each frame's own grain.

The round 2 filter works on one frame. Grain new every frame makes 8x8 cells span two codes, so the min/max gate
rejects them (std >= 0.2 code: nothing is deblocked), and the grain guard, which adds back one-code dots, flickers
because the dots move every frame. Averaging over frames separates the two: the staircase of a DC-coded block stays
put from frame to frame, film grain does not.

Per frame t, with source y_t in codes:
1. Running average A (per pixel). With d = y_t - A, per aligned 8x8 cell: the pattern inside the cell (d minus
   its cell mean) is averaged with weight alpha; the cell's mean change is averaged too while it is within a small
   dead band (grain's own cell mean, slow drift) and followed at once beyond it (a fade, a DC level flipping). A
   cell whose inside pattern has changed (mean |d - cell mean| > reset_detail: moving detail, a cut) is reset to
   y_t. Each cell also tracks the frame's noise (std of d inside the cell, corrected for the noise left in A, and
   averaged over frames) and the share of that noise left in A (1 after a reset, falling to alpha / (2 - alpha)).
2. The filter runs on A with the 'cells' gate: a cell may span range + allowance codes, the allowance being
   allowance_k x the noise left in A, and the mean tests are widened by the noise left in the cell means plus the
   dead band. Pixel min/max over a 128-px group would add up the noise left in A; cell means do not.
3. The correction moves y_t by W x (smooth value - plane of A's cell) instead of W x (smooth value - pixel): the
   plane (a least-squares a + bx u + by v per cell) is the DC level of a DC-coded cell and the gradient of a
   per-pixel-coded one, so the correction carries the staircase only, never a pixel pattern of earlier frames.
   out_t = y_t + clamp(correction): the grain and dither of frame t stay as decoded.
4. Pictures without grain (median cell noise < grain_on) take the round 2 single-frame filter on y_t, exactly as at
   196796a: there the average adds nothing, and its plane base keeps per-pixel rounding contours.

GPU cost: see RESULTS.md, round 3.
"""
import numpy as np

import deblock_reference as ref

CELL = 8


def cell_means(d):
    """Mean of d over aligned 8x8 cells (partial cells at the edge use their real pixels), expanded back to pixels."""
    h, w = d.shape
    hp, wp = -(-h // CELL) * CELL, -(-w // CELL) * CELL
    pad = np.zeros((hp, wp))
    cnt = np.zeros((hp, wp))
    pad[:h, :w] = d
    cnt[:h, :w] = 1
    s = pad.reshape(hp // CELL, CELL, wp // CELL, CELL).sum(axis=(1, 3))
    n = cnt.reshape(hp // CELL, CELL, wp // CELL, CELL).sum(axis=(1, 3))
    m = s / n
    return np.repeat(np.repeat(m, CELL, axis=0), CELL, axis=1)[:h, :w]


def expand(c, shape):
    """Cell-grid array back to pixels."""
    return np.repeat(np.repeat(c, CELL, axis=0), CELL, axis=1)[:shape[0], :shape[1]]


def cell_grid(a):
    """Per-cell mean of a pixel array, on the cell grid (ceil(H/8), ceil(W/8))."""
    h, w = a.shape
    return cell_means(a)[::CELL, ::CELL][:-(-h // CELL), :-(-w // CELL)]


class TemporalDeblock:
    """gate 'cells' with the noise allowance is the round 3 design; 'gradient' runs the round 2 gate on the average.
    allowance_k: a cell's allowance is k x the noise std left in the average (from the cell's own frame-to-frame
    differences and the number of frames averaged since its last reset)."""

    def __init__(self, variant='128', gate='cells', keep_grain=False, alpha=0.125, follow_dc=True, reset_mean=0.4,
                 reset_abs=0.9, reset_detail=0.75, deadband=0.05, grain_on=0.05, allowance_k=8.0, slack_k=6.0, plane_base=True, strength=1.0, range_codes=1.0,
                 clamp_codes=1.0):
        self.kw = dict(variant=variant, strength=strength, range_codes=range_codes, clamp_codes=clamp_codes,
                       keep_grain=keep_grain, gate=gate)
        self.alpha = alpha
        self.follow_dc = follow_dc
        self.reset_detail = reset_detail
        self.deadband = deadband
        self.grain_on = grain_on
        self.single_frames = 0
        self.reset_mean = reset_mean
        self.reset_abs = reset_abs
        self.allowance_k = allowance_k
        self.slack_k = slack_k
        self.plane_base = plane_base
        self.average = None
        self.variance = None  # per cell: noise variance left in the average, as a share of the frame's
        self.noise = None     # per cell: frame-to-frame noise std estimate, codes
        self.reset_share = []

    def _deadband(self):
        """Per cell: mean changes up to this many codes are averaged, larger ones followed (follow_dc)."""
        return self.deadband + 3.0 * self.noise / CELL

    def __call__(self, y, cut=False):
        y = np.asarray(y, dtype=np.float64)
        a = self.alpha
        if self.average is None or cut or self.average.shape != y.shape:
            self.average = y.copy()
            self.variance = np.ones(cell_grid(y).shape)
            self.noise = np.zeros_like(self.variance)
            self.reset_share.append(1.0)
        else:
            d = y - self.average
            mean_d = cell_means(d)
            if self.follow_dc:
                # The cell's mean follows the frame at once (drift, fades, a DC level flipping: no lag); only the
                # pattern inside the cell is averaged. Reset when that pattern has changed (moving detail).
                # Changes of the mean within a dead band (grain's own cell mean, slow drift) are averaged like the
                # detail; the part beyond it is followed at once. Following grain's mean too would spread every
                # one-code grain flip over its cell (64 small changes for one), which the flicker metric counts.
                detail = d - mean_d
                band = expand(self._deadband(), y.shape)
                inside = np.clip(mean_d, -band, band)
                reset = cell_means(np.abs(detail)) > self.reset_detail
                self.average = np.where(reset, y, self.average + (mean_d - inside) + a * (inside + detail))
            else:
                reset = (np.abs(mean_d) > self.reset_mean) | (cell_means(np.abs(d)) > self.reset_abs)
                self.average = np.where(reset, y, self.average + a * d)
            # Noise: the std of y - A inside the cell is grain (frame) plus what is left in A; A's share is
            # `variance`, so the frame's own grain std is sd / sqrt(1 + variance).
            sd = np.sqrt(np.maximum(cell_grid(d * d) - cell_grid(mean_d) ** 2, 0.0))
            frame_noise = sd / np.sqrt(1.0 + self.variance)
            reset_cells = cell_grid(reset.astype(np.float64)) > 0
            self.variance = np.where(reset_cells, 1.0, (1 - a) ** 2 * self.variance + a * a)
            # The noise estimate from 64 pixels is itself noisy; average its square over frames like the picture.
            # A reset cell keeps its estimate: its d holds the moved detail, not grain.
            self.noise = np.sqrt(np.where(reset_cells, self.noise ** 2,
                                          (1 - a) * self.noise ** 2 + a * frame_noise ** 2))
            self.reset_share.append(float(reset.mean()))
        if float(np.median(self.noise)) < self.grain_on:
            # No grain in this picture (the median cell's frame-to-frame noise is below grain_on): the round 2
            # single-frame filter on the frame itself, exactly as at 196796a. The average keeps running, so a
            # grainy shot that follows has it ready.
            self.single_frames += 1
            kw = dict(self.kw, gate='gradient')
            return ref.deblock(y, **kw)
        allowance = self.allowance_k * self.noise * np.sqrt(self.variance)
        # Cell means carry the share of the frame's grain mean (std noise / 8) left in the average, and with
        # follow_dc they may lag the frame by up to the dead band.
        mean_noise = self.noise / CELL * np.sqrt(self.variance)
        slack = self.slack_k * mean_noise + (self._deadband() if self.follow_dc else 0.0)
        if self.kw['gate'] != 'cells':
            allowance = slack = None
        base = ref.cell_plane(self.average) if self.plane_base else None
        correction = ref.deblock(self.average, allowance=allowance, mean_slack=slack, base=base,
                                 **self.kw) - self.average
        return y + correction
