"""Checks of the reference model: python3 -I test_twopass.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import twopass as tp  # noqa: E402


class Model(unittest.TestCase):
    def test_v6_curve_peak_matches_swift_doc(self):
        # HDRConfiguration.calibratedV6YouTube: "its largest value before the
        # level is 1.178 (luminance 1 at the temporal factor's 1.06 bound)".
        tr = tp.Track(np.array([1.06]), np.array([0.05]), np.array([0.2]), np.array([True]))
        v = tp.tone_expand_v4(np.array([1.0]), tp.V10, tr.adapt, tr.floor, tr.top, tr.valid)
        self.assertAlmostEqual(float(v[0, 0]), 1.178, places=3)

    def test_tau_and_alpha_mirror_swift(self):
        # HDRTemporalControlState.timeConstantSeconds uses -log(1 - stability),
        # so one 60 Hz frame moves the state by alpha = stability (not
        # 1 - stability, the frame-count fallback in causalBlend). Mirrored
        # as the code is; see RESULTS.md.
        tau = tp.tau_of(tp.V10.stability)
        self.assertAlmostEqual(1 - np.exp(-(1 / 60) / tau), tp.V10.stability, places=6)
        tau_doc = tp.tau_of(tp.V10.stability, documented=True)
        self.assertAlmostEqual(1 - np.exp(-(1 / 60) / tau_doc), 1 - tp.V10.stability, places=6)

    def test_causal_snaps_on_big_jump_and_waits_one_frame(self):
        mean = np.array([0.5] * 5 + [0.05] * 5)
        t = tp.Targets(mean, np.full(10, 0.02), np.full(10, 0.1))
        tr = tp.causal_track(t, 0.81, 50, delay=1)
        self.assertFalse(tr.valid[0])
        self.assertAlmostEqual(tr.adapt[5], float(tp.adaptation_of(np.array(0.5))))  # old shot on the cut frame
        self.assertAlmostEqual(tr.adapt[6], float(tp.adaptation_of(np.array(0.05))))  # snapped next frame

    def test_histogram_stats_match_sample_stats(self):
        rng = np.random.default_rng(1)
        codes = rng.integers(16, 236, size=(3, 5000))
        hist = np.stack([np.bincount(c, minlength=256) for c in codes])
        q1, m1 = tp.stats_linear64(tp.luma_code_to_linear(codes))
        q2, m2 = tp.stats_from_histogram(hist)
        np.testing.assert_allclose(q1, q2)
        np.testing.assert_allclose(m1, m2, atol=2e-5)

    def test_two_pass_never_crosses_a_cut(self):
        mean = np.array([0.2] * 20 + [0.8] * 20)
        t = tp.Targets(mean, np.where(mean < 0.5, 0.01, 0.1), np.where(mean < 0.5, 0.05, 0.3))
        shots = tp.shots_from_cuts(40, [20])
        tr = tp.two_pass_track(t, shots, 50, 0.5)
        np.testing.assert_allclose(tr.floor[:20], 0.01)
        np.testing.assert_allclose(tr.floor[20:], 0.1)

    def test_bilateral_keeps_a_flash_to_itself(self):
        mean = np.full(41, 0.3)
        mean[20] = 0.9
        t = tp.Targets(mean, np.full(41, 0.02), np.full(41, 0.1))
        tr = tp.two_pass_track(t, [(0, 41)], 50, 0.25, bilateral_stops=0.25)
        self.assertLess(abs(tr.adapt[19] - tp.adaptation_of(np.array(0.3))), 1e-4)

    def test_cut_detector_ignores_fade_finds_new_picture(self):
        rng = np.random.default_rng(2)
        a = rng.uniform(30, 200, size=(135, 240)).astype(np.float32)
        b = rng.uniform(30, 200, size=(135, 240)).astype(np.float32)
        frames = [a, a * 0.8 + 5, a * 0.6 + 10, b, b]
        cells = np.stack(frames)
        means = tp.luma_code_to_linear(cells.reshape(5, -1)).mean(1)
        cuts, _, _ = tp.detect_cuts(cells, means)
        self.assertEqual(cuts.tolist(), [3])


if __name__ == "__main__":
    unittest.main()
