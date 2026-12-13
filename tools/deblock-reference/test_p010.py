"""Round 5 unit tests: the 10-bit deblock (p010.py). Run: python3 -I tools/deblock-reference/test_p010.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import deblock_reference as ref  # noqa: E402
import motion  # noqa: E402
import p010  # noqa: E402
import synthetic  # noqa: E402


def _sequence(**kw):
    src, truth, sky, cuts, details = synthetic.make_sequence(height=192, width=320, frames=10, **kw)
    return src


class TestP010(unittest.TestCase):
    def test_step_one_is_the_8bit_filter(self):
        """STEP 1 and lattice 1 on 8-bit input give round 4 exactly."""
        src = _sequence(pan=2, grain_std=0.2, codec='inter')
        a = motion.MotionDeblock(variant='128')
        b = p010.MotionDeblockP010(step=1.0, lattice=1.0, plane='cell', base='round')
        for s in src:
            np.testing.assert_array_equal(a(s), b(s))

    def test_8bit_picture_times_four(self):
        """An exact 8-bit picture written into 10 bits (x 4) gives 4 x the 8-bit output, single frame and temporal,
        with and without grain (lattice 'auto' finds the 4-code lattice)."""
        for kw in (dict(pan=2, codec='inter'), dict(pan=2, grain_std=0.2, codec='inter'), dict(grain_std=0.35)):
            src = _sequence(**kw)
            a, b = motion.MotionDeblock(variant='128'), p010.MotionDeblockP010(plane='cell', base='round')
            for s in src:
                np.testing.assert_allclose(b(4.0 * s), 4.0 * a(s), atol=1e-9)
            self.assertTrue(all(q == 4.0 for q in b.lattices))
            one = ref.deblock(src[-1], '128', 1.0, 1.0, 1.0, gate='gradient')
            np.testing.assert_allclose(p010.deblock_frame(4.0 * src[-1]), 4.0 * one, atol=1e-9)

    def test_lattice(self):
        rng = np.random.default_rng(3)
        y8 = rng.integers(16, 236, size=(64, 64)).astype(np.float64)
        self.assertEqual(p010.lattice_of(4 * y8), (4.0, 0.0))
        self.assertEqual(p010.lattice_of(4 * y8 + 3), (4.0, 3.0))
        y10 = 4 * y8 + (rng.random((64, 64)) < 0.05)       # a re-encode: 5% of pixels off the 8-bit lattice
        self.assertEqual(p010.lattice_of(y10), (1.0, 0.0))

    def test_thresholds(self):
        kw = p010.thresholds()
        self.assertEqual(kw['range_codes'], 4.0)
        self.assertEqual(kw['clamp_codes'], 4.0)
        self.assertAlmostEqual(kw['deadband'], 0.2)
        self.assertEqual(kw['cut_level'], 8.0)
        self.assertEqual(kw['round_sure'], 0.2)    # lattice threshold: 10-bit decodes sit on whole codes

    def test_staircase_with_codec_ramps(self):
        """A 10-bit staircase of one 8-bit code whose block edges are ramped over 4 px (what an in-loop deblock does)
        is flattened; cells straddling a ramp still pass the gate at STEP 4, not at STEP 1."""
        y8, g = synthetic.staircase(256, 256, codes_over_height=4.0, block=32)
        y = 4.0 * y8
        kernel = np.array([1, 2, 2, 2, 1], dtype=np.float64) / 8.0
        ramped = np.rint(np.apply_along_axis(lambda c: np.convolve(np.pad(c, 2, mode='edge'), kernel, 'valid'),
                                             0, y))
        truth = 4.0 * g
        rows = slice(32, 224)
        before = np.abs(ramped - truth)[rows].mean()
        after = np.abs(p010.deblock_frame(ramped) - truth)[rows].mean()
        too_small = np.abs(p010.deblock_frame(ramped, step=1.0) - truth)[rows].mean()
        self.assertLess(after, 0.6 * before)
        self.assertGreater(too_small, 0.9 * before)

    def test_blended_plane_is_continuous(self):
        """The blended plane reproduces a global plane exactly and has no step at cell boundaries where the cell
        planes jump (a 4-code ramp crossing a cell boundary)."""
        yy, xx = np.mgrid[0:61, 0:83].astype(np.float64)
        g = 300 + 0.2 * xx - 0.1 * yy
        np.testing.assert_allclose(p010.blended_plane(g), g, atol=1e-9)
        ramp = 400.0 + 4.0 * np.clip((xx - 30) / 4.0, 0, 1)        # crosses the boundary at x = 32
        cell = ref.cell_plane(ramp)
        blend = p010.blended_plane(ramp)
        self.assertGreater(np.abs(np.diff(cell, axis=1)).max(), 1.5)
        self.assertLess(np.abs(np.diff(blend, axis=1)).max(), 1.0)

    def test_clamp(self):
        src = _sequence(pan=1, grain_std=0.2, codec='inter')
        f = p010.MotionDeblockP010()
        for s in src:
            y = 4.0 * s + np.random.default_rng(1).integers(0, 2, s.shape)   # off the lattice: lattice 1
            out = f(y)
            self.assertLessEqual(float(np.abs(out - y).max()), p010.STEP + 1e-9)
        self.assertTrue(all(q == 1.0 for q in f.lattices))


if __name__ == '__main__':
    unittest.main(verbosity=2)
