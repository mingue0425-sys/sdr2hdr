"""Checks for the v10 numpy port and the look candidates. Run: python3 -I tools/hdr-look/test_hdr_look.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import looks as L  # noqa: E402
import v10_model as m  # noqa: E402


class V10Port(unittest.TestCase):
    def test_white_matches_preset_report(self):
        # docs/YOUTUBE_LUT_V10_PRESET_REPORT.md: SDR white lands at about 5.17x SDR white luminance
        y = float(m.engine(np.ones(3)) @ m.L2020)
        self.assertAlmostEqual(y, 5.17, delta=0.01)

    def test_max_channel_matches_swift_test(self):
        # Tests YouTubeV10PresetTests: observed peak 5.3774714 (max channel, warm white)
        self.assertAlmostEqual(float(m.engine(np.array([1.0, 1.0, 0.75])).max()), 5.3774714, delta=2e-3)

    def test_grey_ramp_monotonic_and_neutral(self):
        codes = np.linspace(0, 1, 256)
        out = m.engine(np.stack([codes] * 3, -1))
        y = out @ m.L2020
        self.assertTrue(np.all(np.diff(y) >= -1e-6))
        self.assertLess(float(np.abs(out - y[:, None]).max()), 1e-3)


class Looks(unittest.TestCase):
    def setUp(self):
        rng = np.random.default_rng(1)
        self.sig = rng.uniform(0, 1, (32, 48, 3)).astype(np.float64)
        self.out = m.engine(self.sig)

    def test_presentations_equal_v10_with_enough_headroom(self):
        peak = m.presentation_peak()
        ref = L.present(self.out, 'as-is', peak + 0.1)
        for kind in ('fit', 'fit-full', 'fit-detail'):
            np.testing.assert_allclose(L.present(self.out, kind, peak + 0.1), ref, atol=1e-6)

    def test_fit_stays_within_display(self):
        for h in (1.5, 2.0, 3.0):
            for kind in L.PRESENTATIONS:
                self.assertLessEqual(float(L.present(self.out, kind, h).max()), h + 1e-6)

    def test_fit_keeps_more_highlight_range_than_today(self):
        codes = np.array([0.5, 0.95])
        out = m.engine(np.stack([codes] * 3, -1))
        for h in (1.5, 2.0):
            today = L.present(out, 'as-is', h) @ m.L2020
            fit = L.present(out, 'fit', h) @ m.L2020
            self.assertGreater(fit[1] / fit[0], today[1] / today[0])

    def test_fit_ramp_monotonic(self):
        codes = np.tile(np.linspace(0, 1, 256), (8, 1))      # a smooth horizontal ramp image
        out = m.engine(np.stack([codes] * 3, -1))
        for kind in L.PRESENTATIONS:
            y = (L.present(out, kind, 2.0) @ m.L2020)[4]
            self.assertTrue(np.all(np.diff(y) >= -1e-6), kind)

    def test_highlights_keep_midtones(self):
        import highlights as HL
        rgb = np.full((144, 256, 3), 0.3)
        rgb[72:74, 128:130] = 0.9                               # a small bright spot, as in HighlightLookTests.swift
        off = HL.present(rgb, 'v10') @ m.L2020
        for kind in HL.CANDIDATES:
            y = HL.present(rgb, kind) @ m.L2020
            self.assertAlmostEqual(float(y[20, 20]), float(off[20, 20]), places=6, msg=kind)
            self.assertLessEqual(float(y.max()), HL.H + 1e-6, kind)
        for kind in ('pop', 'pop+detail'):
            self.assertGreater(float((HL.present(rgb, kind) @ m.L2020)[72, 128]), 1.3, kind)


if __name__ == '__main__':
    unittest.main()
