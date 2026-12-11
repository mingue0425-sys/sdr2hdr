"""Tests for the highlight recovery prototype. Run: python3 -I -m unittest test_hr (from this folder)
or python3 -I test_hr.py."""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402

H, W = 96, 128


def gauss_scene(peak, sigma, colour=(1, 1, 1), bg=0.05):
    yy, xx = np.mgrid[0:H, 0:W].astype(float)
    g = np.exp(-((yy - H / 2) ** 2 + (xx - W / 2) ** 2) / (2 * sigma ** 2))
    c = np.asarray(colour, float)
    c = c / (c @ hr.BT709_LUMA)
    return bg + peak * g[..., None] * c


def sdr(truth):
    return np.round(hr.oetf(truth) * 255) / 255


class Helpers(unittest.TestCase):
    def test_jump_flood_matches_brute_force(self):
        rng = np.random.default_rng(3)
        m = hr.gaussian_blur(rng.random((40, 50)), 3) > 0.52
        d = hr.jump_flood_distance(m)
        oy, ox = np.nonzero(~m)
        for y, x in zip(*np.nonzero(m)):
            ref = np.sqrt(((oy - y) ** 2 + (ox - x) ** 2).min())
            self.assertAlmostEqual(d[y, x], ref, delta=1.01)   # JFA is approximate by at most ~1 px

    def test_push_pull_fills_constant(self):
        v = np.full((33, 47, 3), 0.25)
        w = np.zeros((33, 47)); w[5, 7] = 1; w[30, 40] = 1
        out, _ = hr.push_pull(v, w)
        self.assertTrue(np.allclose(out, 0.25, atol=1e-9))


class Recovery(unittest.TestCase):
    def setUp(self):
        self.eng = hr.Engine()

    def test_unclipped_frame_is_unchanged(self):
        truth = gauss_scene(0.8, 12)
        s = sdr(truth)
        out, _ = hr.recover(s, self.eng)
        self.assertTrue(np.allclose(out, self.eng.base(s), atol=1e-6))

    def test_never_darker_than_current(self):
        for peak, colour in ((6, (1, 0.6, 0.3)), (3, (1, 1, 1)), (2.5, (1, 0.2, 0.1))):
            s = sdr(gauss_scene(peak, 10, colour))
            out, _ = hr.recover(s, self.eng)
            self.assertTrue((hr.luma(out) >= hr.luma(self.eng.base(s)) - 1e-6).all())

    def test_dome_matches_gaussian_profile(self):
        # Gaussian clipped at radius rc: hidden excess at the centre is k rc / 2
        peak, sigma = 4.0, 12.0
        s = sdr(gauss_scene(peak, sigma, bg=0.0))
        _, dg = hr.recover(s, self.eng, slope_cap=10, size_lo=0.5, size_hi=0.9, hard_lo=0, hard_hi=1e-6)
        centre = dg['dome'][H // 2, W // 2]
        truth_excess = np.log2(peak)
        self.assertLess(abs(centre - truth_excess) / truth_excess, 0.25)

    def test_partial_clip_hue(self):
        colour = (1.0, 0.45, 0.20)
        truth = gauss_scene(3.0, 14, colour)
        s = sdr(truth)
        out, dg = hr.recover(s, self.eng)
        base = self.eng.base(s)
        c = hr.smoothstep(0.93, 0.985, s)
        # pixels with red well over the clip and green/blue unclipped
        sel = (c[..., 0] > 0.99) & (c[..., 1] < 0.01) & (truth[..., 0] > 1.5)
        self.assertGreater(sel.sum(), 20)
        true_rg = truth[sel, 0] / truth[sel, 1]
        err_out = np.median(np.abs(out[sel, 0] / out[sel, 1] - true_rg) / true_rg)
        err_base = np.median(np.abs(base[sel, 0] / base[sel, 1] - true_rg) / true_rg)
        self.assertLess(err_out, 0.10)
        self.assertGreater(err_base, 0.25)

    def test_broad_flat_region_gets_no_dome(self):
        truth = np.full((H, W, 3), 0.05)
        truth[10:86, 10:118] = 1.4
        s = sdr(hr.gaussian_blur(truth, 0.8))
        _, dg = hr.recover(s, self.eng)
        self.assertLess(dg['dome'].max(), 1e-3)

    def test_no_bright_colour_means_neutral(self):
        # a clipped white blob on a saturated dark background must stay white
        truth = np.zeros((H, W, 3)); truth[..., 2] = 0.08
        truth[30:66, 50:78] = 1.3
        s = sdr(hr.gaussian_blur(truth, 0.8))
        out, _ = hr.recover(s, self.eng)
        c = out[H // 2, W // 2]
        # edge pixels mix the blob with the blue surround; their tint is kept at 35%
        self.assertLess(np.ptp(c / c.mean()), 0.10)


if __name__ == '__main__':
    unittest.main()
