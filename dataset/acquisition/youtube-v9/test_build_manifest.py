"""v9 Test manifest. Run: python3 -I dataset/acquisition/youtube-v9/test_build_manifest.py"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_manifest as bm  # noqa: E402

RECORD = {
    'video': 'abc', 'channel': 'KBS Kpop', 'title': 't', 'durationSeconds': 200.0,
    'sourceURL': 'https://www.youtube.com/watch?v=abc',
    'windows': [
        {'tag': 'w20', 'hdrStartSeconds': 38.8, 'sdrStartSeconds': 38.9, 'sdrMinusHDRStartSeconds': 0.1,
         'files': {'hdr': 'abc_hdr_w20_10s.mp4', 'sdr': 'abc_sdr_w20_10s.mp4'}},
        {'tag': 'w40', 'skipped': 'no keyframe'},
    ],
}


class ManifestTests(unittest.TestCase):
    def test_every_cut_window_is_a_test_pair(self):
        pairs = bm.pairs([RECORD])
        self.assertEqual(len(pairs), 1, 'skipped windows are left out')
        p = pairs[0]
        self.assertEqual(p['id'], 'v9_abc_w20')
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


if __name__ == '__main__':
    unittest.main()
