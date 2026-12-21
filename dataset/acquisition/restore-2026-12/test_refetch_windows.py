"""Restore fetcher: pure logic. Run: python3 -I -B dataset/acquisition/restore-2026-12/test_refetch_windows.py"""
import os
import sys
import unittest

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import refetch_windows as rw  # noqa: E402

MANIFEST = {'pairs': [
    {'id': 'y4k_aaa_w20', 'video': 'aaa', 'split': 'tune', 'sdr': '../youtube-4k-v2/aaa/aaa_sdr_w20_10s.mp4',
     'hdr': '../youtube-4k-v2/aaa/aaa_hdr_w20_10s.mp4', 'hdrStartSeconds': 35.269, 'sdrStartSeconds': 35.2},
    {'id': 'k4k_bbb_w70', 'video': 'bbb', 'split': 'validation', 'sdr': '../kchoreo-4k/bbb/bbb_sdr_w70_10s.mp4',
     'hdr': '../kchoreo-4k/bbb/bbb_hdr_w70_10s.mp4', 'hdrStartSeconds': 100.0, 'sdrStartSeconds': 100.0},
    {'id': 'y4k_ccc_w40', 'video': 'ccc', 'split': 'test', 'sdr': 'x', 'hdr': 'y', 'hdrStartSeconds': 1,
     'sdrStartSeconds': 1}]}


class PlanTests(unittest.TestCase):
    def test_paths_resolve_like_the_manifest_and_test_is_left_out(self):
        plan = rw.window_plan(MANIFEST, 'data_video/youtube-4k-v10', {'tune', 'validation'})
        self.assertEqual(sorted(plan), ['aaa', 'bbb'])
        self.assertEqual(plan['aaa'][0]['files']['hdr'], 'data_video/youtube-4k-v2/aaa/aaa_hdr_w20_10s.mp4')
        self.assertEqual(plan['bbb'][0]['files']['sdr'], 'data_video/kchoreo-4k/bbb/bbb_sdr_w70_10s.mp4')
        self.assertEqual(plan['aaa'][0]['starts'], {'hdr': 35.269, 'sdr': 35.2})
        self.assertEqual(plan['bbb'][0]['tag'], 'w70')

    def test_sealed_upload_is_refused(self):
        sealed = {'pairs': [dict(MANIFEST['pairs'][0], video='rTyxh15BCsw')]}
        with self.assertRaises(SystemExit):
            rw.window_plan(sealed, 'data_video/youtube-4k-v10', {'tune'})


class CheckTests(unittest.TestCase):
    def test_recorded_start_must_be_a_keyframe(self):
        self.assertTrue(rw.keyframe_at([30.0, 35.269, 40.27], 35.269))
        self.assertTrue(rw.keyframe_at([35.2705], 35.269))
        self.assertFalse(rw.keyframe_at([30.0, 35.3, 40.27], 35.269))
        self.assertFalse(rw.keyframe_at([], 35.269))

    def test_size_difference(self):
        self.assertAlmostEqual(rw.size_difference(102, 100), 0.02)
        self.assertIsNone(rw.size_difference(5, None))

    def test_preroll_candidates_latest_first_within_lookback(self):
        keys = [2.0, 6.5, 12.412, 13.43, 14.998, 16.666, 20.0]
        self.assertEqual(rw.preroll_candidates(keys, 16.666), [16.666, 14.998, 13.43, 12.412])
        self.assertEqual(rw.preroll_candidates(keys, 16.0), [14.998, 13.43, 12.412, 6.5])
        self.assertEqual(rw.preroll_candidates(keys, 16.665)[0], 16.666)      # within the 2 ms tolerance
        self.assertNotIn(2.0, rw.preroll_candidates(keys, 16.666))           # beyond the 10 s lookback

    def test_repair_targets_are_mismatched_files_and_reencoded_uploads(self):
        plan = rw.window_plan(MANIFEST, 'data_video/youtube-4k-v10', {'tune', 'validation'})
        record = {'files': [
            {'path': 'data_video/youtube-4k-v2/aaa/aaa_hdr_w20_10s.mp4', 'bytes': 10, 'deletedBytes': 12},
            {'path': 'data_video/youtube-4k-v2/aaa/aaa_sdr_w20_10s.mp4', 'bytes': 12, 'deletedBytes': 12}],
            'reencoded': {'bbb': {}}}
        targets = [(v, w['id'], r) for v, w, r in rw.repair_targets(record, plan)]
        self.assertEqual(targets, [('aaa', 'y4k_aaa_w20', 'hdr'), ('bbb', 'k4k_bbb_w70', 'hdr'),
                                   ('bbb', 'k4k_bbb_w70', 'sdr')])

    def test_deleted_sizes(self):
        self.assertEqual(rw.deleted_sizes([{'path': 'a', 'size_bytes': '12'}]), {'a': 12})


if __name__ == '__main__':
    unittest.main()
