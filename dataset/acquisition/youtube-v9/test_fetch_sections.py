"""v9 section fetcher: window choice. Run: python3 -I dataset/acquisition/youtube-v9/test_fetch_sections.py"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fetch_sections as fs  # noqa: E402


class ChooseTests(unittest.TestCase):
    def test_smallest_gap_wins_then_the_latest(self):
        self.assertEqual(fs.choose([30.0, 32.0, 34.0, 36.5], [30.0, 32.1, 34.9], target=35.0), (30.0, 30.0))
        self.assertEqual(fs.choose([30.0, 32.0], [30.1, 32.1], target=35.0), (32.0, 32.1))

    def test_lookback_is_six_seconds(self):
        self.assertIsNone(fs.choose([28.0, 40.0], [28.0, 40.0], target=35.0))
        self.assertEqual(fs.choose([29.0, 40.0], [29.0, 40.0], target=35.0), (29.0, 29.0))

    def test_gap_above_limit_skips(self):
        self.assertIsNone(fs.choose([33.0], [30.0, 35.0], target=35.0))

    def test_no_sdr_keyframes_skips(self):
        self.assertIsNone(fs.choose([33.0], [], target=35.0))


class CheckTests(unittest.TestCase):
    def test_section_must_cover_the_whole_window(self):
        self.assertTrue(fs.covers(last_pts=45.98, start=36.0))
        self.assertFalse(fs.covers(last_pts=44.0, start=36.0))   # cut short by a dropped connection

    def test_window_must_start_on_the_chosen_keyframe(self):
        self.assertTrue(fs.starts_on(first_pts=36.0004, start=36.0))
        self.assertFalse(fs.starts_on(first_pts=34.0, start=36.0))   # the seek fell back one GOP


if __name__ == '__main__':
    unittest.main()
