"""Forward check (v9 research, experiments 1 and 2).

Run: python3 -I dataset/analysis/test_forward_check.py
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import forward_check as fc  # noqa: E402


def frames(mapping, seed, count=4, pixels=3000, noise=0.002):
    """[(index, sdr, hlg)]: HLG R'G'B' uniform in the cube, SDR = mapping(HLG) + noise."""
    rng = np.random.default_rng(seed)
    out = []
    for index in range(count):
        hlg = rng.uniform(0, 1, (pixels, 3))
        out.append((index, np.clip(mapping(hlg) + rng.normal(0, noise, hlg.shape), 0, 1), hlg))
    return out


STATIC = lambda v: v ** 0.8
OTHER = lambda v: np.clip(v * 1.15, 0, 1) ** 0.6


class LutTests(unittest.TestCase):
    def test_lut_recovers_a_smooth_map(self):
        rng = np.random.default_rng(1)
        x = rng.uniform(0, 1, (20000, 3))
        lut = fc.fit_lut(x, STATIC(x), np.ones(len(x)), n=9)
        probe = rng.uniform(0.05, 0.95, (2000, 3))
        self.assertLess(np.abs(fc.apply_lut(lut, probe) - STATIC(probe)).max(), 0.02)

    def test_aggregation_keeps_counts(self):
        x = np.array([[0.1, 0.1, 0.1], [0.1, 0.1, 0.1], [0.9, 0.9, 0.9]])
        centers, targets, counts = fc.aggregate(x, x[:, :1], bins=8)
        self.assertEqual(sorted(counts.tolist()), [1, 2])
        self.assertEqual(len(centers), 2)


class ForwardTests(unittest.TestCase):
    def test_static_map_has_no_gap(self):
        data = {f'u{i}': frames(STATIC, i) for i in range(5)}
        rows = fc.forward_rows(data, {v: 'one' for v in data}, n=9)
        for row in rows:
            self.assertLess(row['gap'], 0.25, row)

    def test_odd_upload_shows_a_gap(self):
        data = {f'u{i}': frames(STATIC, i) for i in range(5)}
        data['odd'] = frames(OTHER, 99)
        rows = {r['video']: r for r in fc.forward_rows(data, {v: 'one' for v in data}, n=9)}
        # The odd upload also leaks into the others' pooled fits, so it must stand out, not be alone in moving.
        self.assertGreater(rows['odd']['gap'], 1.0)
        self.assertGreater(rows['odd']['gap'], 2 * max(r['gap'] for v, r in rows.items() if v != 'odd'))


if __name__ == '__main__':
    unittest.main()
