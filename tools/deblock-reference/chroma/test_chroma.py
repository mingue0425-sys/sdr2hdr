"""Unit tests for the chroma deblock prototype and the HDR model (python3 -I test_chroma.py, ~30 s)."""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import numpy as np  # noqa: E402
import chroma_deblock as cd  # noqa: E402
import chroma_synthetic as cs  # noqa: E402
import hdr_model as hm  # noqa: E402
import measure as ms  # noqa: E402
from synthetic import staircase  # noqa: E402


class HDRModel(unittest.TestCase):
    def test_round_trip_ycbcr(self):
        rgb = np.random.default_rng(1).uniform(0.05, 0.95, (50, 3))
        y, cb, cr = hm.rgb_to_ycbcr(rgb)
        # The engine's G coefficients are rounded to 6 places, so the round trip is exact to about 1e-7.
        self.assertLess(np.abs(hm.ycbcr_to_rgb(y, cb, cr) - rgb).max(), 1e-6)

    def test_grey_stays_grey_and_monotonic(self):
        y = np.linspace(20, 235, 50)
        nits = hm.to_bt2020_nits(y, np.full(50, 128.0), np.full(50, 128.0))
        self.assertLess(np.abs(nits[:, 0] - nits[:, 2]).max(), 1e-6 * nits.max())
        self.assertTrue(np.all(np.diff(nits[:, 1]) > 0))

    def test_white_reaches_peak(self):
        nits = hm.to_bt2020_nits(np.array([235.0]), np.array([128.0]), np.array([128.0]))
        self.assertGreater(nits[0, 1], 1000.0)

    def test_delta_itp_zero_and_symmetric(self):
        a = hm.ictcp(hm.to_bt2020_nits(np.array([150.0]), np.array([120.0]), np.array([140.0])))
        b = hm.ictcp(hm.to_bt2020_nits(np.array([150.0]), np.array([120.0]), np.array([141.0])))
        self.assertEqual(float(hm.delta_itp(a, a)[0]), 0.0)
        self.assertAlmostEqual(float(hm.delta_itp(a, b)[0]), float(hm.delta_itp(b, a)[0]))


class ChromaDeblockTests(unittest.TestCase):
    def setUp(self):
        self.cb, truth = staircase(128, 256, codes_over_height=4.0, block=16)
        self.cr = 255.0 - self.cb
        self.truth = truth
        self.y = np.full((256, 512), 150.0)

    def test_strength_zero_identical(self):
        cb, cr = cd.ChromaDeblock(temporal=False, strength=0)(self.cb, self.cr, self.y)
        self.assertTrue(np.array_equal(cb, self.cb) and np.array_equal(cr, self.cr))

    def test_staircase_reduced(self):
        cb, cr = cd.ChromaDeblock(temporal=False)(self.cb, self.cr, self.y)
        before = np.abs(self.cb - self.truth)[16:-16].mean()
        after = np.abs(cb - self.truth)[16:-16].mean()
        self.assertLess(after, 0.5 * before)
        self.assertLessEqual(ms.added_step(self.cb, cb), 0.25)

    def test_joint_weight_moves_planes_together(self):
        d = cd.ChromaDeblock(temporal=False)
        cb, cr = d(self.cb, self.cr, self.y)
        # cr = 255 - cb, so a shared weight moves them by equal and opposite amounts.
        self.assertLess(np.abs((cb - self.cb) + (cr - self.cr)).max(), 1e-9)

    def test_two_code_chroma_edge_kept(self):
        for x in (29, 30, 32):
            c = np.full((64, 128), 120.0)
            c[:, x:] += 2.0
            cb, cr = cd.ChromaDeblock(temporal=False)(c, c.copy(), np.full((128, 256), 150.0))
            self.assertTrue(np.array_equal(cb, c), f'edge at {x}')

    def test_luma_guard_blocks_textured_luma(self):
        rng = np.random.default_rng(3)
        y = np.full((256, 512), 150.0) + np.rint(rng.uniform(-2, 2, (256, 512)))
        w = cd.luma_guard_weight(y, (128, 256), 1.5)
        self.assertEqual(float(w.max()), 0.0)
        cb, cr = cd.ChromaDeblock(temporal=False)(self.cb, self.cr, y)
        self.assertTrue(np.array_equal(cb, self.cb))

    def test_luma_guard_passes_gradient(self):
        y = 100 + np.arange(512)[None, :] * 0.25 + np.zeros((256, 1))
        w = cd.luma_guard_weight(np.rint(y), (128, 256), 1.5)
        self.assertEqual(float(w.min()), 1.0)

    def test_temporal_still_sequence(self):
        f = cs.make_frame('glow', 360, 640, chroma_dc=2.0, luma='exact')
        d = cd.ChromaDeblock(temporal=True)
        for _ in range(4):
            cb, cr = d(f['cb'], f['cr'], f['y'])
        self.assertTrue(np.isfinite(cb).all() and np.isfinite(cr).all())
        self.assertLessEqual(np.abs(cb - f['cb']).max(), 1.0 + 1e-9)
        h, w = f['y'].shape
        tcb = cs.upsample(cs.make_frame('glow', 360, 640, chroma_dc=None, luma='exact')['cb'], h, w)
        before = np.abs(cs.upsample(f['cb'], h, w) - tcb).mean()
        after = np.abs(cs.upsample(cb, h, w) - tcb).mean()
        self.assertLess(after, before)


if __name__ == '__main__':
    unittest.main()
