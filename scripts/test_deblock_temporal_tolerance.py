"""deblock_temporal_compare.py: the 16-bit tolerance checker (docs/deblock-eval/TEMPORAL_METAL.md, "Tolerance").
Synthetic arrays only. Run: python3 -I scripts/test_deblock_temporal_tolerance.py
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import deblock_temporal_compare as c  # noqa: E402

H, W = 80, 80  # 1% is exactly 64 pixels


def frame(e):
    """Reference zeros, Metal = e: returns frame_stats for that difference."""
    return c.frame_stats(np.zeros((H, W)), e)


class ToleranceTests(unittest.TestCase):
    def test_constants_are_the_agreed_ones(self):
        self.assertEqual((c.PIXEL_MAX, c.CELL_MEAN, c.OFF, c.OFF_SHARE, c.OFF_FRAMES), (1.5, 0.01, 0.1, 0.01, 16))

    def test_partial_cells_divide_by_their_own_pixels(self):
        e = np.zeros((10, 10)); e[8:, 8:] = 0.5
        m = c.cell_means(e)
        self.assertEqual(m.shape, (2, 2))
        self.assertAlmostEqual(m[1, 1], 0.5)
        self.assertEqual(m[0, 0], 0.0)

    def test_identical_output_passes(self):
        failures, _ = c.check([frame(np.zeros((H, W)))] * 20)
        self.assertEqual(failures, [])

    def test_pixel_limit_is_one_and_a_half_codes(self):
        e = np.zeros((H, W)); e[5, 7] = 1.5
        self.assertNotIn('pixel', ' '.join(c.check([frame(e)])[0]))
        e[5, 7] = 1.51
        self.assertIn('pixel max over 1.5 at frames [0]', c.check([frame(e)])[0])

    def test_cell_mean_limit_is_a_hundredth_of_a_code(self):
        e = np.zeros((H, W)); e[8:16, 16:24] = 0.0099
        self.assertEqual(c.check([frame(e)])[0], [])
        e[8:16, 16:24] = -0.0101
        self.assertEqual(c.check([frame(e)])[0], ['8x8 cell mean over 0.01 at frames [0]'])

    def test_one_pixel_flip_breaks_its_cell(self):
        # a 1-code flip on one pixel: 1/64 = 0.016 in its cell's mean
        e = np.zeros((H, W)); e[3, 3] = 1.0
        s = frame(e)
        self.assertEqual(s['cells_over'], 1)
        self.assertEqual(len(c.check([s])[0]), 1)

    def test_opposite_signs_in_a_cell_cancel(self):
        e = np.zeros((H, W)); e[0, 0] = 1.0; e[0, 1] = -1.0
        self.assertEqual(c.check([frame(e)])[0], [])

    def off_frame(self, share):
        """A frame with the given share of pixels off by 0.2 code, spread so no 8x8 cell mean exceeds 0.01."""
        e = np.zeros((H, W)); n = int(round(share * H * W))
        flat = e.reshape(-1); flat[np.linspace(0, H * W - 1, n).astype(int)] = 0.2 * np.where(np.arange(n) % 2, 1, -1)
        return frame(e)

    def test_off_means_more_than_a_tenth_of_a_code(self):
        e = np.zeros((H, W)); e[0, :] = 0.1
        self.assertEqual(frame(e)['off_share'], 0.0)
        e[0, :] = 0.1001
        self.assertGreater(frame(e)['off_share'], 0.0)

    def test_a_run_of_sixteen_frames_at_one_percent_passes(self):
        stats = [self.off_frame(0.0)] + [self.off_frame(0.02)] * 16 + [self.off_frame(0.005)] * 3
        self.assertEqual([f for f in c.check(stats)[0] if 'off' in f], [])

    def test_the_seventeenth_frame_at_one_percent_fails(self):
        stats = [self.off_frame(0.0)] + [self.off_frame(0.02)] * 17
        self.assertEqual([f for f in c.check(stats)[0] if 'off' in f],
                         ['1% or more pixels off by > 0.1 from frame 1 to 17'])

    def test_exactly_one_percent_counts_as_off(self):
        self.assertGreaterEqual(self.off_frame(0.01)['off_share'], c.OFF_SHARE)
        stats = [self.off_frame(0.01)] * 17
        self.assertEqual(len([f for f in c.check(stats)[0] if 'off' in f]), 1)

    def test_a_dip_below_one_percent_restarts_the_run(self):
        stats = [self.off_frame(0.02)] * 10 + [self.off_frame(0.005)] + [self.off_frame(0.02)] * 10
        self.assertEqual([f for f in c.check(stats)[0] if 'off' in f], [])


if __name__ == '__main__':
    unittest.main()
