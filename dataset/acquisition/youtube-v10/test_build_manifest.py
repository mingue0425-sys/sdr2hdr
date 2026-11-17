"""v10 Test manifest (v9's tests, carried over, plus v10's). Run:
python3 -I -B dataset/acquisition/youtube-v10/test_build_manifest.py"""
import hashlib
import importlib.util
import json
import os
import sys
import tempfile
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


def _write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        json.dump(data, f)


class PairQualityTests(unittest.TestCase):
    """build() on a scratch repository root: uploads abc and xyz, each with two cut windows."""

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = self._tmp.name
        _write(os.path.join(self.root, bm.CANDIDATES),
               {'candidates': [{'id': 'abc', 'role': 'recommended'}, {'id': 'xyz', 'role': 'recommended'}]})
        _write(os.path.join(self.root, bm.RECORD),
               {'uploads': {v: {'windows': [{'tag': 'w20', 'passed': True}, {'tag': 'w40', 'skipped': 'x'},
                                            {'tag': 'w70', 'passed': True}]} for v in ('abc', 'xyz')}})
        for video in ('abc', 'xyz'):
            record = json.loads(json.dumps(RECORD).replace('abc', video))
            _write(os.path.join(self.root, bm.OUTPUT, video, 'record.json'), record)
        self.quality = os.path.join(self.root, 'pair-quality.json')
        _write(self.quality, {'splits': {'test': {
            'uploads': {'abc': {'value': 0.4, 'verdict': 'pass'}, 'xyz': {'value': -11.0, 'verdict': 'fail'}},
            'failed': ['xyz'], 'unchecked': []}}})
        self.manifest = os.path.join(self.root, bm.OUTPUT, 'manifest.json')

    def tearDown(self):
        self._tmp.cleanup()

    def test_without_pair_quality_every_upload_is_kept(self):
        bm.build(self.root)
        with open(self.manifest) as f:
            written = json.load(f)
        self.assertEqual(sorted(written), ['note', 'pairs', 'version'])
        self.assertEqual(len(written['pairs']), 4)

    def test_pair_quality_failures_are_left_out_and_listed(self):
        bm.build(self.root, self.quality)
        with open(self.manifest) as f:
            written = json.load(f)
        self.assertEqual([p['id'] for p in written['pairs']], ['v10_abc_w20', 'v10_abc_w70'])
        self.assertEqual(written['excludedByPairQuality'], {'xyz': -11.0})
        with open(self.quality, 'rb') as f:
            self.assertEqual(written['pairQualitySHA256'], hashlib.sha256(f.read()).hexdigest())
        self.assertEqual(written['version'], 10)

    def test_refuses_after_the_test_was_opened(self):
        _write(os.path.join(self.root, bm.OUTPUT, 'test-opened.json'), {})
        for quality in (None, self.quality):
            with self.assertRaises(SystemExit):
                bm.build(self.root, quality)
            self.assertFalse(os.path.exists(self.manifest))

    def test_refuses_a_record_of_other_uploads(self):
        _write(self.quality, {'splits': {'test': {
            'uploads': {'abc': {'value': 0.4, 'verdict': 'pass'}, 'other': {'value': -11.0, 'verdict': 'fail'}},
            'failed': ['other'], 'unchecked': []}}})
        with self.assertRaises(SystemExit) as raised:
            bm.build(self.root, self.quality)
        self.assertIn('other', str(raised.exception.code))
        self.assertFalse(os.path.exists(self.manifest))


if __name__ == '__main__':
    unittest.main()
