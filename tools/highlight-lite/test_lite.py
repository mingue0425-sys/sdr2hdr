"""Tests for the lite plans. Run: python3 -I test_lite.py (from this folder)."""
import os
import subprocess
import sys
import unittest

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, '..', 'highlight-recovery'))
sys.path.insert(0, HERE)
import cost  # noqa: E402
import hr_core as hr  # noqa: E402
import lite  # noqa: E402
import metal_port_ref as mp  # noqa: E402

H, W = 96, 160


def scene(seed=0):
    yy, xx = np.mgrid[0:H, 0:W].astype(float)
    truth = 0.05 + 0.03 * (xx / W)[..., None]
    for cy, cx, sig, peak, col in ((30, 40, 6, 6.0, (1, .6, .3)), (60, 110, 10, 3.0, (1, 1, 1)), (20, 130, 2, 8.0, (.3, .5, 1))):
        g = np.exp(-((yy - cy) ** 2 + (xx - cx) ** 2) / (2 * sig ** 2))
        c = np.asarray(col, float); c = c / (c @ hr.BT709_LUMA)
        truth = truth + peak * g[..., None] * c
    truth = hr.gaussian_blur(truth, 0.8)
    rng = np.random.default_rng(seed)
    return np.round(np.clip(hr.oetf(truth) * 255 + rng.normal(0, 0.6, truth.shape), 0, 255)) / 255


class Lite(unittest.TestCase):
    def setUp(self):
        self.eng = hr.Engine()

    def test_draft_options_equal_metal_port(self):
        s = scene()
        for scale in (1, 2):
            a, ma = mp.recover(s, self.eng, scale=scale)
            b, mb = lite.recover(s, self.eng, lite.LiteOptions(map_scale=scale))
            self.assertTrue(np.array_equal(a, b))
            self.assertTrue(np.array_equal(ma, mb))

    def test_separable_distance_is_exact_inside_window(self):
        rng = np.random.default_rng(3)
        m = hr.gaussian_blur(rng.random((50, 70)), 3) > 0.52
        dd = lite.distances_sep(m, 9)
        oy, ox = np.nonzero(~m)
        iy, ix = np.nonzero(m)
        for y, x in zip(iy, ix):
            ref = np.sqrt(((oy - y) ** 2 + (ox - x) ** 2).min())
            if ref <= 9:
                self.assertAlmostEqual(float(dd[y, x, 0]), ref, places=4)
            else:
                self.assertGreater(float(dd[y, x, 0]), 9)
        for y, x in zip(oy, ox):
            ref = np.sqrt(((iy - y) ** 2 + (ix - x) ** 2).min())
            if ref <= lite.OUT_WINDOW:
                self.assertAlmostEqual(float(dd[y, x, 1]), ref, places=4)

    def test_recommended_plan_close_to_draft(self):
        s = scene()
        for scale in (1, 2):
            a, _ = lite.recover(s, self.eng, lite.LiteOptions(map_scale=scale))
            b, _ = lite.recover(s, self.eng, lite.LiteOptions(map_scale=scale, dist='sep', f16=True))
            clip = hr.smoothstep(0.93, 0.985, s).max(axis=2) > 0
            d = np.abs(np.log2(np.maximum(hr.luma(b[clip]), 1e-6) / np.maximum(hr.luma(a[clip]), 1e-6)))
            self.assertLess(d.max(), 0.03)
            self.assertLess(d.mean(), 0.002)

    def test_frame_with_nothing_clipped_is_skipped_and_unchanged(self):
        s = np.clip(scene() * 0.8, 0, 0.9)
        info = {}
        b, m = lite.recover(s, self.eng, lite.LiteOptions(dist='sep', f16=True), info=info)
        a, _ = lite.recover(s, self.eng, lite.LiteOptions())
        self.assertTrue(info.get('skipped'))
        self.assertFalse(m.any())
        self.assertTrue(np.array_equal(a, b))
        self.assertTrue(np.allclose(a, self.eng.base(s), rtol=1e-5, atol=1e-6))

    def test_region_skip_with_full_reach_matches(self):
        s = scene()
        a, _ = lite.recover(s, self.eng, lite.LiteOptions(dist='sep', map_scale=2))
        b, _ = lite.recover(s, self.eng, lite.LiteOptions(dist='sep', map_scale=2, region=(4, 3.0)))
        self.assertTrue(np.array_equal(a, b))

    def test_cost_draft_matches_perf_budget_estimate(self):
        g = cost.geometry(3840, 2160)
        r = cost.summary('draft', *cost.draft(g))
        self.assertEqual(r['dispatches'], 66)
        self.assertAlmostEqual(r['mbLow'], 386.2, delta=0.1)
        self.assertAlmostEqual(r['mbHigh'], 1118.9, delta=0.1)
        self.assertAlmostEqual(r['memoryMB'], 292.4, delta=0.1)

    def test_cost_script_runs(self):
        out = subprocess.run([sys.executable, '-I', os.path.join(HERE, 'cost.py')], capture_output=True, text=True)
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertIn('E: D + fused passes', out.stdout)


if __name__ == '__main__':
    unittest.main()
