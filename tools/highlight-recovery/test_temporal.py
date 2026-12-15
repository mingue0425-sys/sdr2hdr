"""Tests for the frame-to-frame recovery (hr_temporal). Run from this folder:
python3 -I test_temporal.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402
import hr_temporal as ht  # noqa: E402
import synth  # noqa: E402

H, W = 96, 128


def lamp(cx, peak=5.0, sigma=8.0, colour=(1, 0.6, 0.3), bg=0.05, h=H, w=W, cy=None):
    yy, xx = np.mgrid[0:h, 0:w].astype(float)
    cy = h / 2 if cy is None else cy
    g = np.exp(-((yy - cy) ** 2 + (xx - cx) ** 2) / (2 * sigma ** 2))
    c = np.asarray(colour, float)
    c = c / (c @ hr.BT709_LUMA)
    return bg + peak * g[..., None] * c


def sdr(truth, noise=0.0, seed=0):
    rng = np.random.default_rng(seed)
    codes = np.round(np.clip(hr.oetf(truth) * 255 + rng.normal(0, noise, truth.shape), 0, 255))
    return codes / 255.0


class Split(unittest.TestCase):
    def test_split_equals_recover(self):
        eng = hr.Engine(edr=False)
        for mk in (synth.lamps, synth.specular, synth.graphics):
            truth, _, _ = mk().build()
            s = synth.to_sdr(truth)
            for f in (1, 4):
                a = hr.recover(s, eng, map_scale=f)[0]
                b = ht.apply_stats(s, eng, ht.frame_stats(s, map_scale=f))
                self.assertEqual(np.abs(a - b).max(), 0.0)

    def test_subpixel_depth_close_to_jump_flood(self):
        s = sdr(lamp(64.3))
        a = ht.frame_stats(s)['d']
        b = ht.frame_stats(s, subpixel_depth=True)['d']
        inside = a > 0
        self.assertTrue((np.abs(a - b)[inside] <= 1.0 + 1e-9).all())


class Temporal(unittest.TestCase):
    def setUp(self):
        self.eng = hr.Engine(edr=False)

    def test_first_frame_is_per_frame(self):
        s = sdr(lamp(60))
        tr = ht.TemporalRecovery(self.eng)
        self.assertEqual(np.abs(tr.step(s) - hr.recover(s, self.eng)[0]).max(), 0.0)

    def test_cut_resets_to_per_frame(self):
        tr = ht.TemporalRecovery(self.eng)
        for t in range(4):
            tr.step(sdr(lamp(40 + t), noise=0.6, seed=t))
        other = sdr(lamp(90, peak=3.0, colour=(0.3, 0.5, 1.0), bg=0.4), noise=0.6, seed=9)
        out = tr.step(other)
        self.assertEqual(tr.cuts, [4])
        self.assertEqual(np.abs(out - hr.recover(other, self.eng)[0]).max(), 0.0)

    def test_still_frame_converges_to_per_frame(self):
        s = sdr(lamp(64))
        tr = ht.TemporalRecovery(self.eng)
        for _ in range(6):
            out = tr.step(s)
        self.assertLess(np.abs(np.log2(hr.luma(out) / hr.luma(hr.recover(s, self.eng)[0]))).max(), 1e-6)

    def test_noise_on_peak_is_reduced(self):
        truth = lamp(64)
        per, tmp = [], []
        tr = ht.TemporalRecovery(self.eng)
        for t in range(12):
            s = sdr(truth, noise=2.0, seed=t)
            per.append(hr.luma(hr.recover(s, self.eng)[0]).max())
            tmp.append(hr.luma(tr.step(s)).max())
        self.assertLess(np.std(np.log2(tmp[4:])), np.std(np.log2(per[4:])))

    def test_light_switching_on_is_followed_at_once(self):
        tr = ht.TemporalRecovery(self.eng, cut_stops=1e9, cut_clip_share=1e9)
        for t in range(4):
            tr.step(sdr(lamp(64, peak=1.1)))
        s = sdr(lamp(64, peak=8.0))
        out = tr.step(s)
        ref = hr.recover(s, self.eng)[0]
        peak_err = abs(np.log2(hr.luma(out).max() / hr.luma(ref).max()))
        self.assertLess(peak_err, 0.05)

    def test_max_pool_keeps_small_highlight_on_any_grid_phase(self):
        # a glossy highlight about one map cell wide moving diagonally: with
        # mean pooling it drops out of the map at some grid phases (checked:
        # 3 of 8 phases), with max pooling it never does
        peaks = {'mean': [], 'max': []}
        for x in np.arange(60.0, 64.0, 0.5):
            cy = 48 + x - 60
            s = sdr(lamp(x, peak=6.0, sigma=0.8, colour=(1, 1, 1), bg=0.3, cy=cy)
                    + 0.1 * lamp(x, peak=6.0, sigma=3.2, colour=(1, 1, 1), bg=0.0, cy=cy))
            for pool in peaks:
                peaks[pool].append(ht.dome_from(ht.frame_stats(s, map_scale=4, inside_pool=pool)).max())
        self.assertEqual(min(peaks['mean']), 0.0)
        self.assertGreater(min(peaks['max']), 0.2)


if __name__ == '__main__':
    unittest.main()
