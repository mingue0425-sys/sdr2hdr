"""Unit tests for artifact_metrics.py and eye.py. Run: python3 -I tools/artifact-metrics/test_artifact_metrics.py"""
import json
import os
import sys
import tempfile
import time
import unittest

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import artifact_metrics as am  # noqa: E402
import eye  # noqa: E402


def ramp(w=512, h=288, plateau=64, step=1, base=500):
    x = np.arange(w)[None, :].repeat(h, 0)
    return base + step * (x // plateau)


class Banding(unittest.TestCase):
    def test_flat_is_zero(self):
        self.assertEqual(am.banding_score(np.full((288, 512), 600))[0], 0.0)

    def test_wide_plateaus_band(self):
        self.assertGreater(am.banding_score(ramp())[0], 0.01)

    def test_grain_removes_banding(self):
        # Grain of 0.5 code on the same slow ramp breaks the plateaus up. (A sparse binary dither, floor(x + U),
        # still scores about 70% of the clean bands: its near-flat zones pass the mask. See README.)
        rng = np.random.default_rng(1)
        x = np.arange(512)[None, :].repeat(288, 0)
        grainy = np.rint(500 + x / 64 + rng.normal(0, 0.5, x.shape))
        self.assertLess(am.banding_score(grainy)[0], 0.1 * am.banding_score(ramp())[0])

    def test_one_code_per_pixel_ramp_is_not_banding(self):
        x = np.arange(512)[None, :].repeat(288, 0)
        self.assertLess(am.banding_score(500 + x)[0], 1e-3)

    def test_taller_steps_score_higher(self):
        self.assertGreater(am.banding_score(ramp(step=4))[0], am.banding_score(ramp(step=1))[0])

    def test_wider_plateaus_score_higher_at_coarse_scales(self):
        # Same code range, plateaus 16 px against 64 px wide.
        narrow = 500 + (np.arange(512)[None, :].repeat(288, 0) // 16) // 4 * 1
        self.assertGreaterEqual(am.banding_score(ramp(plateau=64))[0], am.banding_score(narrow)[0] * 0.99)

    def test_smoothed_staircase_scores_lower(self):
        # A deblocked staircase: the 4-code steps become a 1-code-per-16-px ramp.
        stair = ramp(step=4, plateau=64)
        smooth = np.floor(500 + np.arange(512)[None, :].repeat(288, 0) / 16)
        self.assertLess(am.banding_score(smooth)[0], am.banding_score(stair)[0])


class Blockiness(unittest.TestCase):
    def test_block_grid_detected(self):
        rng = np.random.default_rng(2)
        cells = rng.integers(0, 2, (36, 64)).astype(float)
        blocky = 500 + np.repeat(np.repeat(cells, 8, 0), 8, 1)
        mask = np.ones(blocky.shape, bool)
        self.assertGreater(am.grid_ratio(blocky, mask, 8)[0], 5)

    def test_noise_has_no_grid(self):
        rng = np.random.default_rng(3)
        y = 500 + rng.normal(0, 1, (288, 512))
        r = am.grid_ratio(y, np.ones(y.shape, bool), 8)[0]
        self.assertAlmostEqual(r, 1.0, delta=0.05)


class Meter(unittest.TestCase):
    def test_meter_runs_and_proxy_hides_block_difference(self):
        rng = np.random.default_rng(4)
        h, w = 192, 384
        frames = []
        for t in range(4):
            cells = rng.integers(0, 2, (h // 8, w // 8)).astype(float)
            src = 100 + np.repeat(np.repeat(cells, 8, 0), 8, 1) * 0  # flat source: all in the flat mask
            off = 500 + 3 * np.repeat(np.repeat(cells, 8, 0), 8, 1) + rng.normal(0, 0.2, (h, w))
            on = np.full((h, w), off.mean())
            frames.append((src, off, on))
        m = am.ArtifactMeter(['off', 'on'], proxy=12, banding_every=1)
        for src, off, on in frames:
            m.add(src, {'off': off, 'on': on})
        s = m.summary()
        on, off = s['per_name']['on'], s['per_name']['off']
        self.assertGreater(off['grid8'], 3)
        self.assertGreater(on['diff_full'], 1.5 * on['diff_proxy'])
        self.assertIn('mc_lf', off['flicker'])


class Eye(unittest.TestCase):
    def test_splitmix_top_bit(self):
        # SplitMix64 first output for seed 0 is 0xE220A8397B1DCDAF (top bit 1): A = second.
        self.assertEqual(eye.splitmix64(0), 0xE220A8397B1DCDAF)
        self.assertTrue(eye.swaps(0))

    def test_unseal_matches_swift_rule(self):
        import base64
        for seed in (0, 1, 2, 3, 12345):
            text = base64.b64encode(json.dumps({'first': 'x', 'second': 'y', 'seed': seed}).encode()).decode()
            a = eye.unseal(text)
            self.assertEqual(a['A'], 'y' if eye.swaps(seed) else 'x')
            self.assertEqual({a['A'], a['B']}, {'x', 'y'})

    def test_collect_and_tally(self):
        with tempfile.TemporaryDirectory() as d:
            stem = os.path.join(d, 'blind-ab-20261214-010203-abcd1234')
            lines = [
                {'time': '2026-12-14T01:02:10Z', 'showing': 'A', 'verdict': 'A', 'video': 'v1.mp4', 'seconds': 3.0,
                 'edrHeadroom': 4.0},
                {'time': '2026-12-14T01:02:20Z', 'showing': 'B', 'verdict': 'A', 'video': 'v1.mp4', 'seconds': 9.0,
                 'edrHeadroom': 4.0},
                {'time': '2026-12-14T01:02:30Z', 'showing': 'B', 'verdict': 'same', 'video': 'v2.mp4', 'seconds': 1.0,
                 'edrHeadroom': 4.0},
                {'time': '2026-12-14T01:02:40Z', 'showing': 'A', 'verdict': 'B', 'video': 'v2.mp4', 'seconds': 5.0,
                 'edrHeadroom': 4.0},
            ]
            with open(stem + '.jsonl', 'w') as f:
                for line in lines:
                    f.write(json.dumps(line) + '\n')
            with open(stem + '-assignment.json', 'w') as f:
                json.dump({'assignment': {'A': 'calibrated-v10-youtube', 'B': 'calibrated-v6-youtube'}}, f)
            sessions = eye.load_sessions(d)
            self.assertEqual(len(sessions), 1)
            recs = sessions[0]['records']
            self.assertEqual([r['preferred'] for r in recs],
                             ['calibrated-v10-youtube', 'calibrated-v10-youtube', None, 'calibrated-v6-youtube'])
            tally = eye.tally(recs)
            key = eye.pair_key('calibrated-v10-youtube', 'calibrated-v6-youtube')
            self.assertEqual(tally[key]['wins'], {'calibrated-v10-youtube': 2, 'calibrated-v6-youtube': 1})
            self.assertEqual(tally[key]['same'], 1)
            self.assertAlmostEqual(tally[key]['sign_test_p'], 1.0)


if __name__ == '__main__':
    t0 = time.time()
    unittest.main(verbosity=1, exit=False)
    img = np.rint(500 + np.cumsum(np.ones((576, 1024)), 1) / 40)
    t1 = time.time()
    am.banding_score(img)
    print(f'banding_score on 1024x576: {time.time() - t1:.2f} s', file=sys.stderr)
