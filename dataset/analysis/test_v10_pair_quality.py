"""v10 pair-quality rule and the frozen Tune HLG->SDR conversion.

Run: python3 -I dataset/analysis/test_v10_pair_quality.py
Synthetic data and patched subprocess calls only; nothing is decoded. The last test reads the trim fit's cached Tune
frames (.build/tmp/youtube-trim-fit/) when they exist.
"""
import contextlib
import hashlib
import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_trim as trim  # noqa: E402
import v10_pair_qa as qa  # noqa: E402
import v10_pair_quality as pq  # noqa: E402
import v10_table_refit as tr  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
TMP = os.path.join(REPO, '.build', 'tmp')
H, W = pq.SIZE[1], pq.SIZE[0]


def gradient(seed=0):
    """A 144x256 HLG R'G'B' frame in 0.02...0.98 whose code luma spans dark to bright."""
    rng = np.random.default_rng(seed)
    y, x = np.mgrid[0:H, 0:W]
    base = (x / (W - 1)) * 0.7 + (y / (H - 1)) * 0.3
    rgb = np.stack([base, base ** 1.1, base ** 0.9], -1) + rng.uniform(-0.01, 0.01, (H, W, 3))
    return np.clip(0.02 + 0.96 * rgb, 0.02, 0.98)


def dark_frame(delta, seed=0):
    """(prediction, actual SDR, HLG): actual SDR 0 where HLG code luma < 0.15, the prediction delta/255 above."""
    hlg = gradient(seed)
    dark = hlg @ trim.L2020 < pq.DARK
    sdr = hlg.copy()
    sdr[dark] = 0.0
    pred = sdr.copy()
    pred[dark] += delta / 255
    return pred, sdr, hlg


def parts(dark_count, dark_sum, over, count, correlation=0.95):
    return {'darkSum': dark_sum, 'darkCount': dark_count, 'share8Over': over, 'share8Count': count,
            'correlation': correlation}


def identity_tables(n=17):
    k = np.arange(n) / (n - 1)
    r, g, b = np.meshgrid(k, k, k, indexing='ij')
    return [r.ravel(), g.ravel(), b.ravel()]


def quiet():
    return contextlib.redirect_stdout(io.StringIO())


def write_json(path, value):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w') as f:
        json.dump(value, f)


def sha256(path):
    with open(path, 'rb') as f:
        return hashlib.sha256(f.read()).hexdigest()


class RuleTests(unittest.TestCase):
    def test_dark_bias_units(self):
        # The brief's "+5 -> 'pass'" contradicts its own rule (fail if |dark bias| > 4.5, as +4.6 fails); the
        # spec's rule is kept: +5 fails. Exactly 4.5 passes (strict >); the frames make that value exact.
        for delta, want in ((5.0, 'fail'), (-5.0, 'fail'), (4.6, 'fail'), (4.5, 'pass'), (-4.5, 'pass'),
                            (1.0, 'pass')):
            result = pq.verdict([pq.frame_parts(*dark_frame(delta, seed)) for seed in range(3)])
            self.assertEqual(result['statistic'], 'darkBias')
            self.assertAlmostEqual(result['value'], delta, delta=1e-9)
            self.assertEqual(result['framesKept'], 3)
            self.assertGreaterEqual(result['darkPixels'], pq.FALLBACK_PIXELS)
            self.assertEqual(result['verdict'], want, delta)
        self.assertEqual(pq.verdict([pq.frame_parts(*dark_frame(4.5, s)) for s in range(3)])['value'], 4.5)

    def test_black_in_both_is_excluded(self):
        pred, sdr, hlg = dark_frame(5.0)
        before = pq.frame_parts(pred, sdr, hlg)
        bright = np.flatnonzero((hlg @ trim.L2020 >= pq.DARK).ravel())[:1000]
        for a in (pred, sdr, hlg):
            a.reshape(-1, 3)[bright] = 0.0
        after = pq.frame_parts(pred, sdr, hlg)
        self.assertGreaterEqual(after['correlation'], pq.CORRELATION)
        self.assertEqual(after['darkCount'], before['darkCount'])
        self.assertEqual(after['darkSum'], before['darkSum'])

    def test_dark_parts_match_the_spike(self):
        """The window rule's dark sums equal v10_pair_qa.frame_parts' on the same frame and tables."""
        hlg = gradient(3)
        sdr = np.clip(hlg ** 1.3 - 0.01, 0, 1)
        sdr.reshape(-1, 3)[:500] = 0.0
        hlg.reshape(-1, 3)[:300] = 0.0
        tables = [t ** 1.25 for t in identity_tables()]
        pred = tr.forward_apply(tables, hlg.reshape(-1, 3))
        mine = pq.frame_parts(pred, sdr, hlg)
        spike = qa.frame_parts(sdr, hlg, tables, 1)
        self.assertEqual(mine['darkCount'], spike['darkN'])
        self.assertAlmostEqual(mine['darkSum'], spike['darkSum'], delta=1e-9 * max(1, abs(spike['darkSum'])))

    def test_share8_parts_match_the_spike(self):
        """The window rule's share8 counts equal v10_pair_qa.frame_parts' over the full standard sample (no
        stride): same sample mask (0.02...0.99 in both renditions) and the same 8-level test."""
        rng = np.random.default_rng(5)
        hlg = np.clip(gradient(4) + rng.uniform(-0.05, 0.05, (H, W, 3)), 0, 1)
        sdr = np.clip(hlg ** 1.3 + rng.normal(0, 0.03, (H, W, 3)), 0, 1)
        sdr.reshape(-1, 3)[:700] = 0.995            # clipped in SDR only: outside the sample
        hlg.reshape(-1, 3)[700:1400] = 0.01         # crushed in HLG only: outside the sample
        tables = [t ** 1.25 for t in identity_tables()]
        pred = tr.forward_apply(tables, hlg.reshape(-1, 3))
        mine = pq.frame_parts(pred, sdr, hlg)
        spike = qa.frame_parts(sdr, hlg, tables, 1)
        self.assertEqual(mine['share8Count'], spike['n'])
        self.assertEqual(mine['share8Over'], spike['over'])
        self.assertLess(mine['share8Count'], H * W - 1400)
        self.assertGreater(mine['share8Over'], 0)
        self.assertLess(mine['share8Over'], mine['share8Count'])

    def test_fallback_below_500_dark_pixels(self):
        for over, want in ((55, 'fail'), (54, 'pass')):
            result = pq.verdict([parts(166, 166 * 3 * 20.0, over, 40), parts(166, 0.0, 0, 30),
                                 parts(167, 0.0, 0, 30)])
            self.assertEqual(result['darkPixels'], 499)
            self.assertEqual(result['samplePixels'], 100)
            self.assertEqual(result['statistic'], 'share8')
            self.assertEqual(result['value'], over / 100)
            self.assertEqual(result['verdict'], want)
        self.assertEqual(pq.verdict([parts(167, 0.0, 0, 30)] * 3)['statistic'], 'darkBias')

    def test_unchecked_below_three_frames(self):
        result = pq.verdict([parts(1000, 3000 * 20.0, 0, 100), parts(1000, 0.0, 0, 100, 0.85),
                             parts(1000, 0.0, 0, 100), parts(1000, 0.0, 0, 100, 0.85)])
        self.assertEqual(result['verdict'], 'unchecked')
        self.assertIsNone(result['statistic'])
        self.assertEqual(result['framesKept'], 2)
        self.assertEqual(result['framesTotal'], 4)
        self.assertEqual(pq.verdict([parts(1000, 0.0, 0, 100, None)] * 3)['verdict'], 'unchecked')
        self.assertEqual(pq.verdict([])['verdict'], 'unchecked')


class WindowTests(unittest.TestCase):
    def test_sdr_seconds_tune_uses_the_aligner_offset(self):
        entry = {'accepted': True, 'coarseOffsetSeconds': 0.4, 'hdrFirstSeconds': 0.033, 'sdrFirstSeconds': 0.0}
        for split in ('tune', 'validation'):
            self.assertAlmostEqual(pq.sdr_seconds(2.25, split, entry, {'sdrMinusHDRStartSeconds': 9.0}), 1.883,
                                   delta=1e-12)
        self.assertIsNone(pq.sdr_seconds(2.25, 'tune', dict(entry, accepted=False)))
        self.assertIsNone(pq.sdr_seconds(2.25, 'validation', None))

    def test_sdr_seconds_test_uses_the_manifest_offset(self):
        self.assertAlmostEqual(pq.sdr_seconds(5.25, 'test', None, {'sdrMinusHDRStartSeconds': 0.001}), 5.249,
                               delta=1e-12)

    def test_rejected_windows_give_no_frames(self):
        pairs = [{'id': f'p{i}', 'video': f'v{i}', 'split': split} for i, split in
                 enumerate(('tune', 'tune', 'tune', 'validation', 'test', 'test'))]
        offsets = {'p0': {'accepted': True}, 'p1': {'accepted': False}, 'p3': {'accepted': True}}
        self.assertEqual([p['id'] for p in pq.windows_for('tune', pairs, offsets)], ['p0'])
        self.assertEqual([p['id'] for p in pq.windows_for('validation', pairs, offsets)], ['p3'])
        self.assertEqual([p['id'] for p in pq.windows_for('test', pairs)], ['p4', 'p5'])

    def test_frame_command_matches_the_trim_fit(self):
        class Cut:
            @staticmethod
            def source(root, video, role):
                return f'/sources/{video}_{role}.mp4'

        with tempfile.TemporaryDirectory(dir=TMP) as root:
            os.makedirs(f'{root}/.build/tmp/youtube-trim-fit')
            for role, matrix in (('sdr', 'bt709'), ('hdr', 'bt2020')):
                captured = []

                def fake(argv, *args, **kwargs):
                    captured.append(list(argv))
                    return bytes(H * W * 3 * 2)

                with mock.patch.object(trim.subprocess, 'check_output', fake):
                    trim._frame(root, Cut, 'vid', role, 0, 12.25, False)
                self.assertEqual(len(captured), 1)
                fit_argv = captured[0]
                command = pq.frame_command('/windows/w20.mp4', 5.25, matrix)
                self.assertEqual(command[command.index('-i') + 1], '/windows/w20.mp4')
                self.assertEqual(command[command.index('-ss') + 1], '5.250')
                expected = list(fit_argv)
                expected[expected.index('-i') + 1] = '/windows/w20.mp4'
                expected[expected.index('-ss') + 1] = '5.250'
                self.assertEqual(command, expected)
                self.assertIn(f'in_color_matrix={matrix}', command[command.index('-vf') + 1])
                self.assertEqual(command.count('-i'), 1)
                self.assertEqual(command[-1], 'pipe:1')     # raw frame to a pipe, never to a file
                self.assertNotIn('-y', command)


def synthetic_root(root, videos, frames=9, seed=0):
    """A v3 manifest with these Tune uploads and their trim-fit cache frames (uint16, 144x256)."""
    write_json(f'{root}/data_video/youtube-4k-v3/manifest.json',
               {'pairs': [{'id': f'y4k_{v}_w20', 'video': v, 'split': 'tune'} for v in videos]})
    cache = f'{root}/.build/tmp/youtube-trim-fit'
    os.makedirs(cache, exist_ok=True)
    rng = np.random.default_rng(seed)
    for u, v in enumerate(videos):
        for index in range(frames):
            hlg = np.clip(gradient(index + 10 * u) + rng.uniform(-0.2, 0.2, (H, W, 3)), 0, 1)
            sdr = np.clip(hlg ** (1.15 + 0.05 * u) + rng.normal(0, 0.005, (H, W, 3)), 0, 1)
            np.save(f'{cache}/{v}_hdr_{index}.npy', np.round(hlg * 65535).astype('<u2'))
            np.save(f'{cache}/{v}_sdr_{index}.npy', np.round(sdr * 65535).astype('<u2'))
    write_json(f'{root}/{qa_record()}', {'version': 'stub'})


def qa_record():
    return 'dataset/analysis/v10-pair-qa-v1.json'


class FrozenTests(unittest.TestCase):
    def test_frozen_conversion_round_trip(self):
        videos = ['aaaaaaaaaaa', 'bbbbbbbbbbb', pq.OUTLIER]
        sound = ['aaaaaaaaaaa', 'bbbbbbbbbbb']
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            synthetic_root(root, videos)
            document = pq.freeze(root)
            on_disk = pq.read_json(f'{root}/{pq.FROZEN}')
            self.assertEqual(on_disk['uploads'], sound)
            self.assertEqual(on_disk['excluded'], [pq.OUTLIER])
            self.assertEqual(on_disk['sourceRecordSHA256'], sha256(f'{root}/{qa_record()}'))
            self.assertEqual([len(t) for t in on_disk['tables']], [4913] * 3)
            self.assertEqual(document['uploads'], sound)
            loaded = pq.load_frozen(root)

            grid = tr.Grid(tr.KNOTS)
            _, forward, _ = qa.load(root, videos, grid)
            stencil = sum(forward[v]['stencil'] for v in sound)
            rhs = sum(forward[v]['rhs'] for v in sound)
            fitted = [tr.solve(grid, stencil, rhs[:, c]) for c in range(3)]
            for a, b in zip(loaded, fitted):
                self.assertLessEqual(float(np.abs(a - b).max()), 1e-12)
            # The frozen conversion is the louoSound fit of the faulty pair itself (all sound uploads).
            louo = qa.transforms(grid, forward, videos, pq.OUTLIER)[pq.OUTLIER]
            for a, b in zip(loaded, louo):
                self.assertLessEqual(float(np.abs(a - b).max()), 1e-6)


def fake_run(calls):
    frame = np.round(gradient(7) * 65535).astype('<u2').tobytes()

    def run(argv, *args, **kwargs):
        calls.append(list(argv))
        return subprocess.CompletedProcess(argv, 0, stdout=frame, stderr=b'')
    return run


def validation_root(root, coarse=0.1, with_manifest_sha=True):
    """Validation windows of uploads A, B, C (v3 manifest), aligner offsets, an identity frozen conversion."""
    manifest = f'{root}/data_video/youtube-4k-v3/manifest.json'
    pairs = [{'id': f'y4k_{v}_w20', 'video': v, 'split': 'validation',
              'hdr': f'../youtube-4k-v2/{v}/{v}_hdr_w20_10s.mp4',
              'sdr': f'../youtube-4k-v2/{v}/{v}_sdr_w20_10s.mp4', 'sdrMinusHDRStartSeconds': 0.0}
             for v in ('A', 'B', 'C')]
    write_json(manifest, {'pairs': pairs})
    offsets = f'{root}/results/youtube-lut-v2/window-offsets.json'
    report = {'windows': [{'pairID': p['id'], 'video': p['video'], 'split': 'validation', 'accepted': True,
                           'coarseOffsetSeconds': coarse, 'hdrFirstSeconds': 0.0, 'sdrFirstSeconds': 0.0}
                          for p in pairs]}
    if with_manifest_sha:
        report['manifestSHA256'] = sha256(manifest)
    write_json(offsets, report)
    write_json(f'{root}/{pq.FROZEN}', {'tables': [t.tolist() for t in identity_tables()]})
    return offsets


def run_b(root, offsets, calls):
    with mock.patch.object(pq.subprocess, 'run', fake_run(calls)), quiet():
        pq.main(['windows', root, '--split', 'validation', '--offsets', offsets, '--uploads', 'B'])


class RunTests(unittest.TestCase):
    def test_uploads_option_limits_and_merges(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            offsets = validation_root(root)
            frozen_sha = sha256(f'{root}/{pq.FROZEN}')
            a_verdict = {'statistic': 'darkBias', 'value': 1.0, 'verdict': 'pass', 'framesKept': 3,
                         'framesTotal': 3, 'darkPixels': 900, 'samplePixels': 9000}
            write_json(f'{root}/{pq.RECORD}', {'tuneCached': {'flagged': ['x']}, 'splits': {'validation': {
                'offsetsSHA256': sha256(offsets),
                'uploads': {'A': a_verdict}, 'failed': [], 'unchecked': [], 'windows': ['y4k_A_w20'],
                'conversion': {'kind': 'frozen', 'file': pq.FROZEN, 'sha256': frozen_sha}}}})
            calls = []
            run_b(root, offsets, calls)
            self.assertEqual(len(calls), 2 * len(pq.TIMES))
            self.assertTrue(all('/B/' in c[c.index('-i') + 1] for c in calls))
            sdr_calls = [c for c in calls if '_sdr_' in os.path.basename(c[c.index('-i') + 1])]
            self.assertEqual(sorted(c[c.index('-ss') + 1] for c in sdr_calls), ['2.150', '5.150', '8.150'])
            self.assertTrue(all('in_color_matrix=bt709' in c[c.index('-vf') + 1] for c in sdr_calls))
            record = pq.read_json(f'{root}/{pq.RECORD}')
            section = record['splits']['validation']
            self.assertEqual(record['tuneCached'], {'flagged': ['x']})
            self.assertEqual(sorted(section['uploads']), ['A', 'B'])
            self.assertEqual(section['uploads']['A'], a_verdict)
            self.assertEqual(section['uploads']['B']['framesKept'], 3)
            self.assertEqual(section['windows'], ['y4k_A_w20', 'y4k_B_w20'])
            self.assertEqual(section['conversion']['sha256'], frozen_sha)
            self.assertEqual(section['offsetsSHA256'], sha256(offsets))
            self.assertEqual(sorted(os.listdir(f'{root}/{pq.CACHE}/validation')), ['y4k_B_w20.json'])
            cached = pq.read_json(f'{root}/{pq.CACHE}/validation/y4k_B_w20.json')
            self.assertEqual(cached['conversionSHA256'], frozen_sha)
            self.assertEqual(len(cached['frames']), 3)

            # A second run reuses the cached window and decodes nothing.
            calls.clear()
            run_b(root, offsets, calls)
            self.assertEqual(calls, [])

    def test_cache_taken_at_other_sdr_times_is_refused(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            offsets = validation_root(root)
            run_b(root, offsets, [])
            os.remove(f'{root}/{pq.RECORD}')          # only the window cache stands in the way
            validation_root(root, coarse=0.2)          # offsets regenerated: SDR times move by 0.1 s
            calls = []
            with self.assertRaises(SystemExit) as stop:
                run_b(root, offsets, calls)
            self.assertIn('SDR', str(stop.exception))
            self.assertEqual(calls, [])

    def test_cache_with_wrong_frame_count_is_refused(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            offsets = validation_root(root)
            run_b(root, offsets, [])
            path = f'{root}/{pq.CACHE}/validation/y4k_B_w20.json'
            cached = pq.read_json(path)
            cached['frames'] = cached['frames'][:2]
            write_json(path, cached)
            calls = []
            with self.assertRaises(SystemExit) as stop:
                run_b(root, offsets, calls)
            self.assertIn('frames', str(stop.exception))
            self.assertEqual(calls, [])

    def test_offsets_without_manifest_hash_are_refused(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            offsets = validation_root(root, with_manifest_sha=False)
            calls = []
            with self.assertRaises(SystemExit) as stop:
                run_b(root, offsets, calls)
            self.assertIn('manifestSHA256', str(stop.exception))
            self.assertEqual(calls, [])

    def test_section_with_other_offsets_is_not_merged(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            offsets = validation_root(root)
            run_b(root, offsets, [])
            validation_root(root, coarse=0.2)
            calls = []
            with self.assertRaises(SystemExit) as stop:
                with mock.patch.object(pq.subprocess, 'run', fake_run(calls)), quiet():
                    pq.main(['windows', root, '--split', 'validation', '--offsets', offsets, '--uploads', 'C'])
            self.assertIn('other offsets', str(stop.exception))
            self.assertEqual(calls, [])

    def test_test_split_refuses_an_opened_test(self):
        with tempfile.TemporaryDirectory(dir=TMP) as root:
            manifest = f'{root}/{pq.MANIFESTS["test"]}'
            write_json(manifest, {'pairs': [{'id': 'v10_x_w1', 'video': 'x', 'split': 'test', 'hdr': 'x/h.webm',
                                             'sdr': 'x/s.mp4', 'sdrMinusHDRStartSeconds': 0.0}]})
            write_json(f'{root}/{pq.FROZEN}', {'tables': [t.tolist() for t in identity_tables()]})
            write_json(os.path.join(os.path.dirname(manifest), 'test-opened.json'), {})
            calls = []
            with mock.patch.object(pq.subprocess, 'run', fake_run(calls)):
                with self.assertRaises(SystemExit):
                    pq.run_windows(root, 'test')
                os.remove(os.path.join(os.path.dirname(manifest), 'test-opened.json'))
                with self.assertRaises(SystemExit):
                    pq.run_windows(root, 'test', offsets_path=f'{root}/offsets.json')
            self.assertEqual(calls, [])


CACHE_DIR = os.path.join(REPO, '.build', 'tmp', 'youtube-trim-fit')


@unittest.skipUnless(os.path.isdir(CACHE_DIR), 'trim-fit frame cache absent')
class CachedTuneTests(unittest.TestCase):
    def test_reproduces_the_record_on_cached_tune_frames(self):
        record = pq.read_json(f'{REPO}/{qa_record()}')['transforms']
        got = pq.tune_cached(REPO)
        for name in ('louoAll', 'louoSound'):
            want = record[name]['256x144']['perUpload']
            self.assertEqual(sorted(got[name]), sorted(want))
            for v in want:
                self.assertAlmostEqual(got[name][v]['darkBias'], want[v]['darkBias'], delta=1e-3, msg=(name, v))
                self.assertEqual(got[name][v]['darkPixels'], want[v]['darkPixels'], (name, v))
        self.assertAlmostEqual(got['louoAll'][pq.OUTLIER]['darkBias'], -11.52, delta=0.01)
        for name, upload, value in (('louoAll', '1XBSMop4F4E', 1.7405), ('louoSound', 'oKLGob5kZDY', 1.689)):
            sound = {v: abs(x['darkBias']) for v, x in got[name].items() if v != pq.OUTLIER}
            worst = max(sound, key=sound.get)
            self.assertEqual(worst, upload, name)
            self.assertAlmostEqual(sound[worst], value, delta=1e-3)
        self.assertEqual(got['flagged'], [pq.OUTLIER])


if __name__ == '__main__':
    unittest.main()
