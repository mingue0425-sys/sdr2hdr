"""v10 Tune/Validation manifest (youtube-4k-v3's Tune and Validation less the uploads that failed pair quality). Run:
python3 -I -B dataset/acquisition/youtube-4k-v10/test_build_manifest.py"""
import hashlib
import importlib.util
import json
import os
import posixpath
import sys
import tempfile
import unittest

sys.dont_write_bytecode = True


def _load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


bm = _load(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'build_manifest.py'), 'build_manifest_4k_v10')


def pair(video, tag, split, sdr=None, hdr=None):
    return {'id': f'y4k_{video}_{tag}', 'video': video, 'split': split, 'contentFamily': 'K-Choreo',
            'sdr': sdr or f'{video}/{video}_sdr_{tag}_10s.mp4', 'hdr': hdr or f'{video}/{video}_hdr_{tag}_10s.mp4',
            'uploader': 'KBS Kpop', 'hdrStartSeconds': 1.0, 'sdrStartSeconds': 1.0, 'sdrMinusHDRStartSeconds': 0.0,
            'durationSeconds': 10, 'sourceDurationSeconds': 200.0, 'title': 't',
            'sourceURL': f'https://www.youtube.com/watch?v={video}'}


V3 = {'version': 3, 'note': 'v3', 'pairs': [
    pair('aaa', 'w20', 'tune', sdr='../youtube-4k-v2/aaa/aaa_sdr_w20_10s.mp4',
         hdr='../youtube-4k-v2/aaa/aaa_hdr_w20_10s.mp4'),
    pair('aaa', 'w40', 'tune', sdr='../kchoreo-4k/aaa/aaa_sdr.mp4', hdr='../kchoreo-4k/aaa/aaa_hdr.mp4'),
    pair('bad', 'w20', 'tune'), pair('bad', 'w40', 'tune'), pair('bad', 'w70', 'tune'),
    pair('ccc', 'w20', 'validation'), pair('ccc', 'w70', 'validation'),
    pair('unk', 'w20', 'validation'),
    pair('tst', 'w20', 'test'), pair('tst', 'w40', 'test'),
]}


def upload(verdict, value):
    return {'statistic': 'darkBias', 'value': value, 'verdict': verdict}


RECORD = {'version': 'v10-pair-quality-v1', 'splits': {
    'tune': {'uploads': {'aaa': upload('pass', 0.3), 'bad': upload('fail', -14.4)}, 'failed': ['bad'], 'unchecked': []},
    'validation': {'uploads': {'ccc': upload('pass', -0.2), 'unk': upload('unchecked', None)}, 'failed': [],
                   'unchecked': ['unk']},
    'test': {'uploads': {'tst': upload('fail', -11.0)}, 'failed': ['tst'], 'unchecked': []},
}}


class ManifestTests(unittest.TestCase):
    def build(self):
        return bm.filtered(V3, RECORD)

    def test_failed_upload_loses_every_window(self):
        manifest = self.build()
        self.assertNotIn('bad', {p['video'] for p in manifest['pairs']})
        self.assertEqual(manifest['excludedByPairQuality'], {'bad': -14.4})
        self.assertEqual([p['id'] for p in manifest['pairs'] if p['video'] == 'aaa'], ['y4k_aaa_w20', 'y4k_aaa_w40'])
        self.assertEqual(manifest['version'], 10)

    def test_unchecked_upload_is_kept(self):
        manifest = self.build()
        self.assertEqual([p['id'] for p in manifest['pairs'] if p['video'] == 'unk'], ['y4k_unk_w20'])
        self.assertNotIn('unk', manifest['excludedByPairQuality'])

    def test_no_test_pairs(self):
        manifest = self.build()
        self.assertEqual({p['split'] for p in manifest['pairs']}, {'tune', 'validation'})
        self.assertNotIn('tst', {p['video'] for p in manifest['pairs']})
        self.assertNotIn('tst', manifest['excludedByPairQuality'], 'Test verdicts belong to the Test builder')

    def test_paths_resolve_to_the_v3_files(self):
        manifest = self.build()
        before = {p['id']: p for p in V3['pairs']}
        self.assertEqual(len(manifest['pairs']), 5)
        for p in manifest['pairs']:
            old = before[p['id']]
            for role in ('sdr', 'hdr'):
                self.assertEqual(posixpath.normpath(posixpath.join(bm.OUTPUT, p[role])),
                                 posixpath.normpath(posixpath.join(bm.V3_DIR, old[role])))
            self.assertEqual({k: v for k, v in p.items() if k not in ('sdr', 'hdr')},
                             {k: v for k, v in old.items() if k not in ('sdr', 'hdr')}, 'other fields unchanged')
        self.assertEqual(before['y4k_ccc_w20']['sdr'], 'ccc/ccc_sdr_w20_10s.mp4')
        self.assertEqual(next(p for p in manifest['pairs'] if p['id'] == 'y4k_ccc_w20')['sdr'],
                         '../youtube-4k-v3/ccc/ccc_sdr_w20_10s.mp4')
        self.assertEqual(next(p for p in manifest['pairs'] if p['id'] == 'y4k_aaa_w40')['hdr'],
                         '../kchoreo-4k/aaa/aaa_hdr.mp4')

    def test_refuses_a_record_without_tune_and_validation(self):
        for split in ('tune', 'validation'):
            record = {'splits': {k: v for k, v in RECORD['splits'].items() if k != split}}
            with self.assertRaises(SystemExit):
                bm.filtered(V3, record)

    def test_refuses_a_record_of_other_uploads(self):
        record = json.loads(json.dumps(RECORD))
        del record['splits']['validation']['uploads']['unk']
        with self.assertRaises(SystemExit):
            bm.filtered(V3, record)

    def test_build_writes_the_record_hash(self):
        with tempfile.TemporaryDirectory() as root:
            os.makedirs(os.path.join(root, bm.V3_DIR))
            with open(os.path.join(root, bm.V3_DIR, 'manifest.json'), 'w') as f:
                json.dump(V3, f)
            record_path = os.path.join(root, 'record.json')
            with open(record_path, 'w') as f:
                json.dump(RECORD, f)
            bm.build(root, record_path)
            with open(os.path.join(root, bm.OUTPUT, 'manifest.json')) as f:
                written = json.load(f)
            with open(record_path, 'rb') as f:
                digest = hashlib.sha256(f.read()).hexdigest()
            self.assertEqual(written['pairQualitySHA256'], digest)
            self.assertEqual(written['excludedByPairQuality'], {'bad': -14.4})
            self.assertEqual(len(written['pairs']), 5)


if __name__ == '__main__':
    unittest.main()
