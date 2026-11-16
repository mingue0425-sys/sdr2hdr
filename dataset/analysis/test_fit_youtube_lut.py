"""youtube-hlg-lut-v1 fit.

Run: python3 -I dataset/analysis/test_fit_youtube_lut.py
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_lut as lut  # noqa: E402


def rows(correction, n=6000, seed=0):
    """Fit rows [code luma, saturation, log2 luminance residual, chroma ok, log2 chroma residual, R', G', B']."""
    rng = np.random.default_rng(seed)
    rgb = rng.uniform(0.08, 1, (n, 3))
    lum, chroma = correction(rgb)
    x = rgb @ np.array([0.2126, 0.7152, 0.0722])
    s = (rgb.max(1) - rgb.min(1)) / np.maximum(rgb.max(1), 0.10)
    return np.column_stack([x, s, lum, np.ones(n), chroma, rgb])


SMOOTH_CORRECTION = lambda rgb: (-0.3 + 0.2 * rgb[:, 0] - 0.1 * rgb[:, 2], 0.2 * rgb[:, 1] - 0.1)


class FitTests(unittest.TestCase):
    def setUp(self):
        self.data = {f'u{i}': rows(SMOOTH_CORRECTION, seed=i) for i in range(4)}
        self.fitted = lut.fit(self.data, n=5)

    def test_recovers_a_smooth_correction(self):
        # n=5 puts knot 1 at code 0.25, so the flattened black corner reaches every cell below 0.5.
        probe = np.random.default_rng(9).uniform(0.5, 0.95, (500, 3))
        lum, chroma = lut.correction(self.fitted, probe)
        want_lum, want_chroma = SMOOTH_CORRECTION(probe)
        # The luminance table is shifted to never brighten; the shift is the output level's to absorb.
        self.assertLess(np.abs(lum + self.fitted['luminanceShift'] - want_lum).max(), 0.03)
        self.assertLess(np.abs(chroma - want_chroma).max(), 0.03)

    def test_layout_is_red_major(self):
        n = self.fitted['knots']
        lum = np.zeros(n ** 3)
        lum[((n - 1) * n + 0) * n + 0] = 1.0     # knot (r=1, g=0, b=0)
        record = dict(self.fitted, luminance=lum, chroma=np.zeros(n ** 3))
        self.assertAlmostEqual(float(lut.correction(record, np.array([[1.0, 0.0, 0.0]]))[0][0]), 1.0)
        self.assertAlmostEqual(float(lut.correction(record, np.array([[0.0, 0.0, 1.0]]))[0][0]), 0.0)

    def test_black_corner_is_the_neutral_knot_without_chroma(self):
        n = self.fitted['knots']
        lum = np.asarray(self.fitted['luminance']).reshape(n, n, n)
        chroma = np.asarray(self.fitted['chroma']).reshape(n, n, n)
        self.assertTrue(np.all(lum[:2, :2, :2] == lum[1, 1, 1]))
        self.assertTrue(np.all(chroma[:2, :2, :2] == 0))

    def test_tables_are_clipped_to_their_limits(self):
        strong = {f'u{i}': rows(lambda rgb: (2.0 * rgb[:, 0] - 1.5, 3.0 * rgb[:, 1] - 1.5), seed=i) for i in range(4)}
        record = lut.fit(strong, n=5)
        low, high = lut.LIMITS['chroma']
        chroma = np.asarray(record['chroma'])
        self.assertGreaterEqual(chroma.min(), low)
        self.assertEqual(chroma.max(), high, 'the strong chroma correction reaches the limit')
        # Luminance: clipped to its limits, then shifted so it never brightens (the output level absorbs the shift).
        low, high = lut.LIMITS['luminance']
        luminance = np.asarray(record['luminance'])
        self.assertEqual(luminance.max(), 0.0)
        self.assertGreaterEqual(luminance.min(), low - high)
        self.assertAlmostEqual(record['luminanceShift'], high)

    def test_ramp_check_finds_a_planted_dip(self):
        self.assertEqual(lut.worst_ramp_drop(self.fitted), 0.0)
        n = self.fitted['knots']
        dipped = np.array(self.fitted['luminance'], float)
        dipped[((n // 2) * n + n // 2) * n + n // 2] -= 2.0
        self.assertGreater(lut.worst_ramp_drop(dict(self.fitted, luminance=dipped)), 0.1)


if __name__ == '__main__':
    unittest.main()
