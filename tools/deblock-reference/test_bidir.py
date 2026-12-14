"""Checks for bidir.py: the past-only mode is round 4 exactly, the mixed state, the dequantizers' clamp."""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bidir  # noqa: E402
import motion  # noqa: E402
import synthetic  # noqa: E402


class BidirTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.src, cls.truth, cls.sky, cls.cuts, _ = synthetic.make_sequence(
            height=192, width=320, frames=14, grain_std=0.2, pan=3, codec='inter', cut_at=8)

    def test_past_mode_is_round_4(self):
        ref = motion.MotionDeblock(variant='128')
        expected = [ref(s) for s in self.src]
        got = bidir.BidirectionalDeblock('past').run(self.src)
        for a, b in zip(expected, got):
            np.testing.assert_array_equal(a, b)

    def test_mixed_state(self):
        b = bidir.BidirectionalDeblock('both')
        b.run(self.src)
        f = b.forward
        self.assertIn(8, f.cuts)
        # Right after the cut the forward side has restarted and the backward side carries the frame.
        st = b.states[8]
        self.assertLess(float(np.median(st['weight_forward'])), 0.5)
        self.assertGreater(float(np.median(st['count'])), 2)
        # The frame before the cut leans on the forward side.
        self.assertGreater(float(np.median(b.states[7]['weight_forward'])), 0.5)
        # Mixed noise share never above either side's.
        for s in b.states:
            self.assertTrue(np.all(s['variance'] <= 1.0 + 1e-12))

    def test_combine_steady_state(self):
        a = 0.125
        v = a / (2 - a)
        cell = np.ones((2, 2))
        s = {'average': np.zeros((16, 16)), 'variance': cell * v, 'noise': cell, 'noise_count': cell,
             'count': cell * 50, 'restarted': False}
        m = bidir.combine(s, dict(s), a)
        expected = a * a + 0.5 * (v - a * a)
        np.testing.assert_allclose(m['variance'], expected)
        self.assertLess(float(m['variance'][0, 0]), v)

    def test_dequantize_clamp(self):
        y = np.round(self.src[3])
        for d in (bidir.dequantize_spatial(y),):
            self.assertLessEqual(float(np.abs(d - y).max()), 0.5 + 1e-12)
        st = {'average': y + 3.0, 'variance': np.zeros((-(-y.shape[0] // 8), -(-y.shape[1] // 8)))}
        d = bidir.dequantize_temporal(y, st)
        np.testing.assert_allclose(d, y + 0.5)

    def test_spatial_ramp(self):
        # A staircase of a 0.1 code/px ramp: the spatial dequantizer moves it toward the ramp.
        x = np.arange(200, dtype=np.float64) * 0.1
        t = np.broadcast_to(x, (40, 200)).copy()
        y = np.round(t)
        d = bidir.dequantize_spatial(y)
        inner = (slice(5, -5), slice(5, -5))
        self.assertLess(np.abs(d - t)[inner].mean(), 0.8 * np.abs(y - t)[inner].mean())


if __name__ == '__main__':
    unittest.main()
