"""Tests for the CPU port of the Metal draft. Run: python3 -I test_metal_port.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402
import metal_port as mp  # noqa: E402
from test_hr import gauss_scene, sdr  # noqa: E402

H, W = 96, 128


class PortMatchesReference(unittest.TestCase):
    def setUp(self):
        self.eng = hr.Engine()

    def check(self, signal, scale):
        # hr_core is the mean inside test; the max pool is checked below against hr_temporal
        ref, dg = hr.recover(signal, self.eng, map_scale=scale)
        port, m = mp.recover(signal, self.eng, scale=scale, max_pool=False)
        lum = np.abs(np.log2(np.maximum(hr.luma(port.astype(float)), 1e-6) / np.maximum(hr.luma(ref), 1e-6)))
        self.assertLess(lum.max(), 1e-4)
        self.assertLess(hr.delta_e_itp(port.astype(float), ref, 203).max(), 0.05)
        dome = mp.bilinear(m, m.shape[:2], signal.shape[:2])[..., 3]
        self.assertLess(np.abs(dome - dg['dome']).max(), 1e-4)

    def test_coloured_light(self):
        for scale in (1, 2, 4):
            self.check(sdr(gauss_scene(3.0, 14, (1.0, 0.45, 0.20))), scale)

    def test_white_light_on_black(self):
        for scale in (1, 2):
            self.check(sdr(gauss_scene(4.0, 12, bg=0.0)), scale)

    def test_odd_sizes(self):
        truth = gauss_scene(3.0, 10, (0.6, 0.8, 1.0))[:93, :121]
        for scale in (1, 2, 3):
            self.check(sdr(truth), scale)

    def test_frame_all_clipped(self):
        self.check(np.ones((40, 56, 3)), 1)

    def test_max_pool_matches_temporal_reference(self):
        import compare_metal_port as cmp
        for scale in (2, 4):
            s = sdr(gauss_scene(3.0, 6, (1.0, 0.7, 0.5)))
            ref = cmp.reference(s, self.eng, scale, True)[0]
            port, _ = mp.recover(s, self.eng, scale=scale, max_pool=True)
            lum = np.abs(np.log2(np.maximum(hr.luma(port.astype(float)), 1e-6) / np.maximum(hr.luma(ref), 1e-6)))
            self.assertLess(lum.max(), 1e-4)

    def test_max_pool_changes_nothing_at_full_size(self):
        s = sdr(gauss_scene(3.0, 14, (1.0, 0.45, 0.20)))
        a, _ = mp.recover(s, self.eng, scale=1, max_pool=True)
        b, _ = mp.recover(s, self.eng, scale=1, max_pool=False)
        self.assertTrue(np.array_equal(a, b))


class PortBehaviour(unittest.TestCase):
    def setUp(self):
        self.eng = hr.Engine()

    def plain(self, signal):
        out = mp.apply(signal.astype(np.float32), np.zeros(signal.shape[:2] + (4,), np.float32), self.eng, strength=0.0)
        return np.minimum(out, np.float32(self.eng.out_peak * 4))

    def test_unclipped_pixels_bit_identical(self):
        s = sdr(gauss_scene(3.0, 14, (1.0, 0.45, 0.20)))
        port, _ = mp.recover(s, self.eng)
        base = self.plain(s)
        untouched = hr.smoothstep(0.93, 0.985, s).max(axis=2) == 0
        self.assertTrue(untouched.sum() > 1000)
        self.assertTrue(np.array_equal(port[untouched], base[untouched]))

    def test_never_darker(self):
        s = sdr(gauss_scene(6.0, 10, (1, 0.6, 0.3)))
        port, _ = mp.recover(s, self.eng)
        self.assertTrue((hr.luma(port) >= hr.luma(self.plain(s)) * (1 - 1e-6)).all())

    def test_half_strength_between(self):
        s = sdr(gauss_scene(6.0, 10, (1, 0.6, 0.3)))
        full, _ = mp.recover(s, self.eng)
        half, _ = mp.recover(s, self.eng, strength=0.5)
        base = self.plain(s)
        lf, lh, lb = hr.luma(full), hr.luma(half), hr.luma(base)
        self.assertTrue((lh <= lf + 1e-5).all() and (lh >= lb - 1e-5).all())
        self.assertGreater(lh.max(), lb.max())


if __name__ == '__main__':
    unittest.main()
