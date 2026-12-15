"""Checks of the research candidates (no media needed):  python3 -I tools/itm-research/test_itm.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import candidates as c  # noqa: E402
import scenes  # noqa: E402


class CandidateTests(unittest.TestCase):
    def setUp(self):
        rng = np.random.default_rng(3)
        self.rgb = rng.uniform(0, 6, (4000, 3)) * rng.uniform(0, 1, (4000, 1))

    def test_topcolour_changes_only_overflow(self):
        for display in (1.6, 2.0, 3.0):
            v10 = c.present(self.rgb, 'v10', display)
            over = c.overflow_mask(self.rgb, display)
            for kind in ('huesafe', 'huesafe1'):
                out = c.present(self.rgb, kind, display)
                np.testing.assert_allclose(out[~over], v10[~over], atol=1e-12)
                self.assertTrue(np.all(out <= max(display, 1) + 1e-9))

    def test_alpha_one_keeps_channel_ratios(self):
        orange = np.array([[5.0, 2.0, 0.3]])
        out = c.present(orange, 'huesafe1', 2.0)[0]
        np.testing.assert_allclose(out / out[0], orange[0] / orange[0, 0], atol=1e-9)
        # the numbers TopColourLookTests checks on the Mac
        np.testing.assert_allclose(c.present(orange, 'v10', 2.0)[0], [2.0, 1.654, 1.457], atol=2e-3)
        np.testing.assert_allclose(c.present(orange, 'huesafe', 2.0)[0], [2.0, 1.176, 0.709], atol=2e-3)

    def test_deep_is_identity_above_anchor(self):
        lum = np.array([c.DEEP_ANCHOR, 1.0, 3.0])
        np.testing.assert_allclose(c.deep_gain(lum), 1.0)
        self.assertTrue(np.all(c.deep_gain(np.array([0.01, 0.1])) < 1.0))

    def test_scene_codes(self):
        for name in scenes.NAMES:
            codes = scenes.scene(name, 0.0)
            self.assertEqual(codes.shape, (scenes.H, scenes.W, 3))
            self.assertTrue(0 <= codes.min() and codes.max() <= 1)


if __name__ == '__main__':
    unittest.main()
