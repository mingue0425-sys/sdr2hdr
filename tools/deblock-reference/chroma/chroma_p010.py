"""The chroma deblock (chroma_deblock.py) on 10-bit 4:2:0 input (P010), in 10-bit code units.

Branch deblock-chroma-p010. Follows round 5 (../p010.py, branch deblock-p010 1af6bd1) for luma:

- Staircase thresholds are restated in 10-bit codes as their 8-bit value x STEP, STEP = 4 (one 8-bit code): the
  gate range, the clamp, and every staircase threshold of the round 4 state (dead band, grain switch, resets, hold
  band, tie offset, cut level), through p010.thresholds. 10-bit chroma codes are 4 x 8-bit codes (neutral 512,
  limited range 64...960), so an 8-bit picture written into 10 bits gives exactly 4 x the 8-bit output (tests).
- The luma guard compares the co-sited luma block with its plane in luma codes: 1.5 8-bit codes = 6 10-bit codes.
  It reads the decoded luma (10-bit), never the deblocked luma.
- The temporal correction is measured from the blended plane of the running average (p010.blended_plane: the four
  surrounding cells' planes mixed bilinearly, no rounding), as round 5's MotionDeblockP010 does for luma. The 8-bit
  chroma filter keeps round 4's rounded base. Chroma cells are 8x8 chroma px (16x16 luma), as in chroma_deblock.py.
- Joint Cb/Cr weight min(W_cb, W_cr), the guard ramp, clamp then add: unchanged.

STEP 1, lattice 1 and the round 4 base give chroma_deblock.ChromaDeblock exactly (test_chroma_p010.py).
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)
import p010  # noqa: E402
from chroma_deblock import PlaneDeblock, luma_guard_weight  # noqa: E402
from motion import smooth_parts  # noqa: E402

STEP = p010.STEP            # 4 10-bit codes
GUARD_8BIT = 1.5            # luma guard in 8-bit codes
CHROMA_RANGE = (64, 960)    # limited-range 10-bit chroma (8-bit 16...240 x 4)


class PlaneDeblockP010(p010.MotionDeblockP010):
    """One chroma plane, round 4 state with round 5's 10-bit thresholds and blended plane; hands back
    (correction, weight, fade) like chroma_deblock.PlaneDeblock so the two planes can share a weight."""

    def parts(self, c, cut=False):
        c = np.asarray(c, dtype=np.float64)
        if self.lattice_mode == 'auto':
            self.lattice = p010.lattice_of(c)
        self.lattices.append(self.lattice[0])
        return PlaneDeblock.parts(self, c, cut)


class ChromaDeblockP010:
    """Per-stream chroma deblock for 10-bit input. Call with (cb, cr, y) per frame: chroma at chroma resolution and
    decoded luma at luma resolution, all in 10-bit codes; returns (cb, cr). step: staircase height in codes (4);
    luma_guard in 8-bit codes (scaled by luma_step, 4 for 10-bit luma); plane / base / lattice as p010."""

    def __init__(self, temporal=True, joint=True, luma_guard=GUARD_8BIT, step=STEP, luma_step=4.0, strength=1.0,
                 variant='128', plane='blend', base='plane', lattice='auto', **kw):
        self.temporal = temporal
        self.joint = joint
        self.guard = None if luma_guard is None else luma_guard * luma_step
        self.step = step
        self.clamp = kw.get('clamp_codes', step)
        self.range = kw.get('range_codes', step)
        self.variant = variant
        self.strength = strength
        self.planes = [PlaneDeblockP010(step=step, lattice=lattice, variant=variant, plane=plane, base=base, **kw)
                       for _ in range(2)] if temporal else None
        self.last_weight = None

    def _parts(self, i, c, cut):
        if self.temporal:
            return self.planes[i].parts(c, cut)
        s, w = smooth_parts(c, self.variant, 'gradient', range_codes=self.range)
        return s - c, w, np.ones_like(c)

    def __call__(self, cb, cr, y=None, cut=False):
        planes = [np.asarray(cb, dtype=np.float64), np.asarray(cr, dtype=np.float64)]
        if self.strength <= 0:
            return planes[0].copy(), planes[1].copy()
        parts = [self._parts(i, c, cut) for i, c in enumerate(planes)]
        weights = [p[1] * p[2] for p in parts]
        if self.joint:
            shared = np.minimum(weights[0], weights[1])
            weights = [shared, shared]
        if self.guard is not None and y is not None:
            g = luma_guard_weight(y, planes[0].shape, self.guard)
            weights = [w * g for w in weights]
        self.last_weight = weights[0]
        return tuple(c + min(self.strength, 1.0) * np.clip(w * corr, -self.clamp, self.clamp)
                     for c, (corr, _, _), w in zip(planes, parts, weights))
