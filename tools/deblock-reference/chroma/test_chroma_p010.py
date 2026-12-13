"""Tests for chroma_p010.py. Run: python3 -I tools/deblock-reference/chroma/test_chroma_p010.py"""
import os
import sys
import unittest

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))
import chroma_deblock as cd  # noqa: E402
import chroma_p010 as cp  # noqa: E402
import chroma_synthetic as cs  # noqa: E402

H, W = 192, 320


def frames(n=8, grain=0.0, pan=1.0, scene='glow'):
    rng = np.random.default_rng(4)
    return [cs.make_frame(scene, H, W, chroma_dc=2.0, detail=True, shift=pan * t, chroma_grain=grain, rng=rng)
            for t in range(n)]


class TestChromaP010(unittest.TestCase):
    def test_step_one_is_the_8bit_filter(self):
        """STEP 1, lattice 1, round 4 base, guard in 8-bit luma codes: chroma_deblock.ChromaDeblock exactly."""
        for temporal in (False, True):
            a = cd.ChromaDeblock(temporal=temporal)
            b = cp.ChromaDeblockP010(temporal=temporal, step=1.0, luma_step=1.0, plane='cell', base='round',
                                     lattice=1.0)
            for f in frames(grain=0.35):
                for x, y in zip(a(f['cb'], f['cr'], f['y']), b(f['cb'], f['cr'], f['y'])):
                    np.testing.assert_array_equal(x, y)

    def test_8bit_picture_times_four(self):
        """An exact 8-bit picture written into 10 bits gives 4 x the 8-bit output (lattice found as 4)."""
        for grain in (0.0, 0.35):
            for temporal in (False, True):
                a = cd.ChromaDeblock(temporal=temporal)
                b = cp.ChromaDeblockP010(temporal=temporal, plane='cell', base='round')
                for f in frames(grain=grain):
                    ra = a(f['cb'], f['cr'], f['y'])
                    rb = b(4 * f['cb'], 4 * f['cr'], 4 * f['y'])
                    for x, y in zip(ra, rb):
                        np.testing.assert_allclose(y, 4 * x, atol=1e-9)
                if temporal:
                    self.assertTrue(all(q == 4.0 for p in b.planes for q in p.lattices))

    def test_thresholds(self):
        d = cp.ChromaDeblockP010()
        self.assertEqual(d.range, 4.0)
        self.assertEqual(d.clamp, 4.0)
        self.assertEqual(d.guard, 6.0)
        p = d.planes[0]
        self.assertEqual(p.kw['range_codes'], 4.0)
        self.assertAlmostEqual(p.deadband, 0.2)
        self.assertEqual(p.plane_mode, 'blend')

    def test_blended_default_clamped_and_moves_together(self):
        """Default (blended plane): every change within the 4-code clamp, and Cb and Cr change at the same samples
        (joint weight)."""
        d = cp.ChromaDeblockP010()
        rng = np.random.default_rng(1)
        for f in frames():
            cb, cr = 4 * f['cb'] + rng.integers(0, 2, f['cb'].shape), 4 * f['cr']
            ocb, ocr = d(cb, cr, 4 * f['y'])
            self.assertLessEqual(np.abs(ocb - cb).max(), 4.0 + 1e-9)
            self.assertLessEqual(np.abs(ocr - cr).max(), 4.0 + 1e-9)
            on = d.last_weight > 0
            self.assertFalse(((ocb != cb) & ~on).any())
            self.assertFalse(((ocr != cr) & ~on).any())

    def test_guard_holds_luma_edges(self):
        """No chroma change inside a 16x16 block that holds the dark building's luma edge (guard 6 codes)."""
        d = cp.ChromaDeblockP010(temporal=False)
        f = frames(n=1, pan=0)[0]
        d(4 * f['cb'], 4 * f['cr'], 4 * f['y'])
        blocks = (4 * f['y']).reshape(H // 16, 16, W // 16, 16)
        cells = (blocks.max(axis=(1, 3)) - blocks.min(axis=(1, 3))) > 200   # the building's 280-code edge
        w = d.last_weight.reshape(H // 16, 8, W // 16, 8).max(axis=(1, 3))
        self.assertEqual(float(w[cells].max()), 0.0)


if __name__ == '__main__':
    unittest.main()
