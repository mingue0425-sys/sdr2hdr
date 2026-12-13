"""Round 5 (branch deblock-p010): the deblock on 10-bit luma (P010 input), in 10-bit code units.

The filters in deblock_reference.py, temporal.py and motion.py work on stored luma in code units, and nothing in
them is tied to 8 bits except their thresholds. This module runs them on 10-bit stored luma (0...1023, limited range
64...940) with every threshold restated in 10-bit codes. Two kinds of threshold behave differently:

- Staircase thresholds are about how tall a step the filter removes and how far it may move a pixel: range
  (T_range), clamp, the dead band, the hold band, the predictor tie offset, the reset and cut tests, the grain
  switch. In 8 bits each is a multiple of the one-code step. p010_encoder_study.py measures what 10-bit decodes do:
  the codecs put level jumps of up to 3-4 codes (10-bit) between neighbouring blocks, spread over a few pixels by
  their in-loop filters, so the step the filter has to take out is about one 8-bit code, 4 codes. STEP (4.0) is
  that height, and each staircase threshold is its 8-bit value times STEP / 1 code. Smaller steps (2) leave the
  codec's jumps in; see RESULTS.md, round 5.
- Lattice thresholds are about which values a decoded picture can take. motion.py measures its correction from the
  running average rounded to whole codes (base 'round'): a decode without grain sits on whole codes. A 10-bit
  decode sits on whole 10-bit codes, so the lattice is 1 code, not STEP. Only an exact 8-bit picture written into
  10 bits (every code a multiple of 4 plus one offset, as ffmpeg's limited-range conversion writes it) has a
  4-code lattice; lattice 'auto' finds that from the share of pixels on one residue mod 4.

Noise-derived quantities (the allowance, the slack, the dead band's noise part) come from measured noise in codes
and need no change. Relative settings (alpha, hold_k, hold_soft, choice_margin, cut_share, the motion search's
min_gain, fade_frames) are unitless.

STEP = 1 / LATTICE = 1 on 8-bit input gives the 8-bit filters exactly (test_p010.py checks it).
"""
import numpy as np

import deblock_reference as ref
from motion import MotionDeblock, smooth_parts

STEP = 4.0          # staircase height in 10-bit codes (one 8-bit code)
LUMA_RANGE = (64, 940)   # limited-range 10-bit luma (8-bit 16...235 x 4)

# 8-bit values of the staircase thresholds (deblock_reference / temporal / motion defaults), in 8-bit codes.
STAIRCASE_8BIT = {
    'range_codes': 1.0, 'clamp_codes': 1.0, 'deadband': 0.05, 'grain_on': 0.05, 'reset_detail': 0.75,
    'reset_mean': 0.4, 'reset_abs': 0.9, 'hold_band': 0.6, 'choice_offset': 0.02, 'cut_level': 2.0,
}
# Lattice thresholds, in lattice steps.
LATTICE_8BIT = {'round_sure': 0.2, 'round_unsure': 0.35}


def thresholds(step=STEP, lattice=1.0):
    """MotionDeblock keyword arguments for luma whose staircase is `step` codes tall and whose decoded values sit on
    a `lattice`-code grid."""
    kw = {k: v * step for k, v in STAIRCASE_8BIT.items()}
    kw.update({k: v * lattice for k, v in LATTICE_8BIT.items()})
    return kw


def lattice_of(y, share=0.99):
    """(lattice, offset) of a decoded picture: (4, r) when at least `share` of the pixels have code mod 4 == r (an
    8-bit picture written into 10 bits), else (1, 0). GPU: a 4-bin histogram of code & 3, one atomic per pixel or
    per threadgroup."""
    codes = np.rint(np.asarray(y)).astype(np.int64)
    counts = np.bincount((codes & 3).ravel(), minlength=4)
    r = int(np.argmax(counts))
    return (4.0, float(r)) if counts[r] >= share * codes.size else (1.0, 0.0)


def deblock_frame(y, step=STEP, variant='128', strength=1.0, return_weight=False):
    """The single-frame filter (round 2 pick: V-128, gradient gate, range 1, clamp 1, strength 1) on 10-bit luma."""
    return ref.deblock(np.asarray(y, dtype=np.float64), variant, strength, range_codes=step, clamp_codes=step,
                       gate='gradient', return_weight=return_weight)


def plane_coefficients(y):
    """Per aligned 8x8 cell: (a, bx, by) of the least-squares plane a + bx (x - cx) + by (y - cy) about the cell's
    pixel centroid (cx, cy), as ref.cell_plane fits it, plus the centroids. Partial cells use their real pixels."""
    y = np.asarray(y, dtype=np.float64)
    h, w = y.shape
    hc, wc = -(-h // 8), -(-w // 8)
    real = np.zeros((hc * 8, wc * 8))
    real[:h, :w] = 1.0
    pad = np.zeros((hc * 8, wc * 8))
    pad[:h, :w] = y
    vv, uu = np.mgrid[0:hc * 8, 0:wc * 8].astype(np.float64)

    def cells(a):
        return a.reshape(hc, 8, wc, 8)

    r = cells(real)
    n = r.sum(axis=(1, 3))
    cx = (cells(uu) * r).sum(axis=(1, 3)) / n
    cy = (cells(vv) * r).sum(axis=(1, 3)) / n
    uc = cells(uu) - cx[:, None, :, None]
    vc = cells(vv) - cy[:, None, :, None]
    yc = cells(pad)
    a = (yc * r).sum(axis=(1, 3)) / n
    suu = (uc * uc * r).sum(axis=(1, 3))
    svv = (vc * vc * r).sum(axis=(1, 3))
    suv = (uc * vc * r).sum(axis=(1, 3))
    suy = (uc * (yc - a[:, None, :, None]) * r).sum(axis=(1, 3))
    svy = (vc * (yc - a[:, None, :, None]) * r).sum(axis=(1, 3))
    det = suu * svv - suv * suv
    ok = det > 1e-9
    bx = np.where(ok, (svv * suy - suv * svy) / np.where(ok, det, 1.0), 0.0)
    by = np.where(ok, (suu * svy - suv * suy) / np.where(ok, det, 1.0), 0.0)
    return a, bx, by, cx, cy


def blended_plane(y):
    """The cell planes of ref.cell_plane made continuous: at each pixel, the planes of the four cells whose centres
    surround it, each evaluated at the pixel, mixed bilinearly by the distance to those centres (border pixels use
    the nearest cells). Inside a DC-coded run of cells it is the same flat level; across a cell boundary it has no
    step. ref.cell_plane jumps at every boundary where neighbouring planes disagree, which on 10-bit decodes (cells
    straddling the codec's ramps) is up to several codes: 95% of the seams measured on grainy decodes sat there."""
    a, bx, by, cx, cy = plane_coefficients(y)
    h, w = np.asarray(y).shape
    ny, nx = a.shape
    ty = np.clip((np.arange(h) + 0.5) / 8 - 0.5, 0, ny - 1)
    tx = np.clip((np.arange(w) + 0.5) / 8 - 0.5, 0, nx - 1)
    y0, x0 = np.floor(ty).astype(int), np.floor(tx).astype(int)
    y1, x1 = np.minimum(y0 + 1, ny - 1), np.minimum(x0 + 1, nx - 1)
    fy, fx = (ty - y0)[:, None], (tx - x0)[None, :]
    py = np.arange(h, dtype=np.float64)[:, None]
    px = np.arange(w, dtype=np.float64)[None, :]

    def ev(iy, ix):
        return (a[iy][:, ix] + bx[iy][:, ix] * (px - cx[iy][:, ix]) + by[iy][:, ix] * (py - cy[iy][:, ix]))

    return ((ev(y0, x0) * (1 - fx) + ev(y0, x1) * fx) * (1 - fy)
            + (ev(y1, x0) * (1 - fx) + ev(y1, x1) * fx) * fy)


class MotionDeblockP010(MotionDeblock):
    """motion.MotionDeblock (round 4) on 10-bit luma. step: staircase height (codes); lattice: 'auto' (per frame,
    lattice_of), or a number (1 for 10-bit decodes). Keyword arguments override single thresholds.

    Round 5 default: the correction is measured from the blended plane of the running average (plane 'blend',
    base 'plane'), not from round 4's rounded average over cell planes (plane 'cell', base 'round', which give
    round 4 exactly). On grainy 10-bit decodes the noise left in the average (about 0.2 code at grain 0.8) is as
    large as the rounding window (0.2...0.35 code), so the choice between round(A) and the plane flips pixel by
    pixel, and cell planes jump at cell boundaries; together they put steps of up to 5 codes between neighbours
    with equal codes (0.5-1.1% of pairs). The blended plane takes both out (largest 0.93 code) at the same banding
    (RESULTS.md, round 5)."""

    def __init__(self, step=STEP, lattice='auto', variant='128', plane='blend', base='plane', **kw):
        self.step = step
        self.plane_mode = plane
        self.lattice_mode = lattice
        self.lattice = (1.0, 0.0) if lattice == 'auto' else (float(lattice), 0.0)
        settings = thresholds(step, 1.0)
        settings.update(kw)
        super().__init__(variant=variant, base=base, **settings)
        self._sure, self._unsure = self.round_sure, self.round_unsure
        self.lattices = []

    def base(self, a, settled=1.0):
        """motion.MotionDeblock.base with the rounding on the picture's lattice: offset + q round((a - offset) / q),
        and round_sure / round_unsure in lattice steps."""
        plane = blended_plane(a) if self.plane_mode == 'blend' else ref.cell_plane(a)
        if self.base_mode == 'plane':
            return plane
        q, off = self.lattice
        r = off + q * np.rint((a - off) / q)
        e = np.abs(a - r)
        sure, unsure = self._sure * q, self._unsure * q
        w = np.clip((unsure - e) / (unsure - sure), 0.0, 1.0)
        return plane + settled * w * (r - plane)

    def __call__(self, y, cut=False):
        y = np.asarray(y, dtype=np.float64)
        if self.lattice_mode == 'auto':
            self.lattice = lattice_of(y)
        self.lattices.append(self.lattice[0])
        return super().__call__(y, cut)


def smooth_parts_p010(y, step=STEP, variant='128'):
    """motion.smooth_parts (S and W of the single-frame filter) on 10-bit luma."""
    return smooth_parts(y, variant, 'gradient', range_codes=step)
