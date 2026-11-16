"""Ceiling check for calibrated-v8-youtube (docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).

Run: python3 -I dataset/analysis/test_ceiling_check.py
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ceiling_check  # noqa: E402


def upload(offset, n=4000, seed=0):
    """Fit rows [code luma, saturation, log2 luminance residual, chroma ok, log2 chroma residual]."""
    rng = np.random.default_rng(seed)
    x, s = rng.uniform(0.05, 1, n), rng.uniform(0, 1, n)
    return np.column_stack([x, s, np.full(n, offset), np.ones(n), np.zeros(n)])


class Ceiling(unittest.TestCase):
    def test_per_upload_level_removes_a_per_upload_offset(self):
        data = {'a': upload(0.3, seed=1), 'b': upload(-0.2, seed=2), 'c': upload(0.0, seed=3)}
        zero = np.zeros((13, 3))
        result = ceiling_check.ceiling(data, zero, zero)
        rows = {row['name']: row for row in result['rows']}
        self.assertEqual(list(rows), ['decode', 'decode+trim-v1', 'grid33x9-pooled-in-sample', 'grid33x9-per-upload',
                                      'trim-v1+per-upload-gain'])
        self.assertAlmostEqual(rows['decode']['luminance'], (0.3 + 0.2 + 0.0) / 3, places=6)
        self.assertLess(rows['trim-v1+per-upload-gain']['luminance'], 1e-9)
        self.assertLess(rows['grid33x9-per-upload']['luminance'], 0.02)
        self.assertTrue(result['adaptiveLevelIsLead'])

    def test_no_lead_when_uploads_agree(self):
        data = {'a': upload(0.3, seed=1), 'b': upload(0.3, seed=2)}
        zero = np.zeros((13, 3))
        result = ceiling_check.ceiling(data, zero, zero)
        self.assertFalse(result['adaptiveLevelIsLead'])


if __name__ == '__main__':
    unittest.main()
