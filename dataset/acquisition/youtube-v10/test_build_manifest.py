"""v10 Test manifest (v9's tests, carried over, plus v10's). Run:
python3 -I -B dataset/acquisition/youtube-v10/test_build_manifest.py"""
import importlib.util
import os
import sys
import unittest

sys.dont_write_bytecode = True


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bm = _load(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'build_manifest.py'), 'build_manifest_v10')

RECORD = {
    'video': 'abc', 'channel': 'KBS Kpop', 'title': 't', 'durationSeconds': 200.0,
    'sourceURL': 'https://www.youtube.com/watch?v=abc',
    'windows': [
        {'tag': 'w20', 'hdrStartSeconds': 38.8, 'sdrStartSeconds': 38.9, 'sdrMinusHDRStartSeconds': 0.1,
         'files': {'hdr': 'abc_hdr_w20_10s.mp4', 'sdr': 'abc_sdr_w20_10s.mp4'}},
        {'tag': 'w40', 'skipped': 'no keyframe'},
        {'tag': 'w70', 'hdrStartSeconds': 140.0, 'sdrStartSeconds': 140.0, 'sdrMinusHDRStartSeconds': 0.0,
         'files': {'hdr': 'abc_hdr_w70_10s.mp4', 'sdr': 'abc_sdr_w70_10s.mp4'}},
    ],
}


class ManifestTests(unittest.TestCase):
    def test_every_cut_window_is_a_test_pair(self):
        pairs = bm.pairs([RECORD])
        self.assertEqual(len(pairs), 2, 'skipped windows are left out')
        p = pairs[0]
        self.assertEqual(p['id'], 'v10_abc_w20')
        self.assertEqual(p['split'], 'test')
        self.assertEqual(p['hdr'], 'abc/abc_hdr_w20_10s.mp4')
        self.assertEqual(p['sdr'], 'abc/abc_sdr_w20_10s.mp4')
        self.assertEqual(p['sdrMinusHDRStartSeconds'], 0.1)

    def test_family_follows_v3(self):
        self.assertEqual(bm.pairs([RECORD])[0]['contentFamily'], 'K-Choreo')
        other = dict(RECORD, channel='MoneyAnd')
        self.assertEqual(bm.pairs([other])[0]['contentFamily'], 'YouTube HLG fancam')

    def test_spent_or_sealed_uploads_are_refused(self):
        for video in ('rTyxh15BCsw', '0CERqxxRtfk'):
            with self.assertRaises(SystemExit):
                bm.pairs([dict(RECORD, video=video)], spent={'0CERqxxRtfk'})

    def test_v9_test_manifest_counts_as_earlier(self):
        self.assertIn('data_video/youtube-v9-sections/manifest.json', bm.v9.EARLIER)
        self.assertEqual(bm.v9.OUTPUT, 'data_video/youtube-v10-sections')

    def test_unapproved_upload_is_refused(self):
        with self.assertRaises(SystemExit):
            bm.pairs([RECORD], approved={'xyz'})
        self.assertEqual(len(bm.pairs([RECORD], approved={'abc'})), 2)

    def test_windows_failing_header_checks_are_left_out(self):
        state = {'uploads': {'abc': {'windows': [{'tag': 'w20', 'passed': False}, {'tag': 'w40', 'skipped': 'x'},
                                                 {'tag': 'w70', 'passed': True}]}}}
        failed = bm.failed_windows(state)
        self.assertEqual(failed, {('abc', 'w20')})
        self.assertEqual([p['id'] for p in bm.pairs([RECORD], failed=failed)], ['v10_abc_w70'])


if __name__ == '__main__':
    unittest.main()
