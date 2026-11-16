"""Unit tests of the trim-grid fit (no media). Run: python3 -I dataset/analysis/test_fit_youtube_trim.py"""
import math
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as fit  # noqa: E402


class TrimFit(unittest.TestCase):
    def test_saturation_floor(self):
        self.assertAlmostEqual(float(fit.saturation(np.array([0.05, 0.03, 0.03]))), 0.2)      # 0.02 / 0.10
        self.assertAlmostEqual(float(fit.saturation(np.array([0.8, 0.4, 0.4]))), 0.5)

    def test_decode_matches_the_engine(self):          # values of HDRColorMath.inverseYouTubeHLGDerived
        self.assertAlmostEqual(float(fit.decode_v2(np.array([1.0, 1.0, 1.0]))[0]), 1.0, places=5)
        e = (math.exp((0.61006 - 0.55991073) / 0.17883277) + 0.28466892) / 12      # knot 8 is SDR code 0.5
        self.assertAlmostEqual(float(fit.decode_v2(np.array([0.5, 0.5, 0.5]))[0]), e ** 1.2, places=6)

    def test_fit_recovers_a_known_grid(self):
        rng = np.random.default_rng(1)
        x, s = rng.random(200_000), rng.random(200_000)
        truth = -0.5 * np.outer(np.linspace(1, 0, 13), [1.0, 0.5, 0.0])
        target = fit.apply_grid(truth, x, s) + rng.normal(0, 0.05, x.size)
        got = fit.fit_grid(x, s, target, np.ones(x.size), ridge=1.0, smooth=1.0)
        self.assertLess(np.abs(got - truth).max(), 0.02)

    def test_sparse_cells_shrink_to_zero(self):
        x = np.full(1000, 0.5)
        s = np.zeros(1000)
        got = fit.fit_grid(x, s, np.full(1000, -0.4), np.ones(1000))
        self.assertLess(abs(got[0, 2]), 1e-6)            # no data near (x=0, s=1)

    def test_monotonic_rejects_a_reversal(self):
        grid = np.zeros((13, 3))
        self.assertTrue(fit.monotonic(grid))
        grid[6, 0] = -2.0            # deeper than the decode rises between knots 5 and 6 (0.84 log2)
        self.assertFalse(fit.monotonic(grid))


if __name__ == '__main__':
    unittest.main()
