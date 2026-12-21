"""Split table of the youtube-4k-v2 manifest (docs/superpowers/specs/2026-11-13-calibrated-v7-youtube-design.md).

Run: python3 -I -m unittest dataset/acquisition/youtube-4k-v2/test_cut_windows.py
"""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cut_windows  # noqa: E402


class SplitTable(unittest.TestCase):
    def test_split_sizes(self):
        table = cut_windows.split_table()
        count = lambda s: sum(1 for v in table.values() if v == s)
        self.assertEqual((count('tune'), count('validation'), count('test')), (26, 28, 13))

    def test_new_kchoreo_follow_the_rule(self):
        table = cut_windows.split_table()
        test = sorted(v for v, s in table.items() if s == 'test')
        self.assertEqual(test, sorted(['5KtYS8b5AAU', '6eUozk4LH0U', 'JOiFVbOzC_k', 'NmIj632F9V0', '_ctSy8xDjmI',
                                       'aRhvMfO5EGI', 'eV2PSUE-UPY', 'gwQ_nVqzedA', 'sTuJTpPBCYU', 'v3dMW3QIXdo',
                                       'VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']))
        for v in ['49MmLMbHMLc', 'CxBgUV71B0Q', 'nU9CtFcDDQ4', 'UiM-7hda8pE', 'cGSGHtdG09A', 'pDFJNlFqwDQ']:
            self.assertEqual(table[v], 'validation')

    def test_sealed_and_left_out_are_absent(self):
        table = cut_windows.split_table()
        for v in ['rTyxh15BCsw', 'LdlEgjn61AE', 'tHd-f13W7v8', 'd5ulLm1dv-Q']:
            self.assertNotIn(v, table)
        with self.assertRaises(SystemExit):
            cut_windows.source('/nonexistent', 'rTyxh15BCsw', 'hdr')

    def test_complete_copy_wins(self):
        root = cut_windows.repo_root()
        if not os.path.isdir(f'{root}/data_video/HDR_SDR_pairs_4K_7'):
            self.skipTest('media folders are not here')
        self.assertIn('HDR_SDR_pairs_4K_5/HWOzx_hIGZs', cut_windows.source(root, 'HWOzx_hIGZs', 'sdr'))
        self.assertIn('HDR_SDR_pairs_4K_6/NmIj632F9V0', cut_windows.source(root, 'NmIj632F9V0', 'sdr'))
        self.assertIn('HDR_SDR_pairs_4K_7/1XBSMop4F4E', cut_windows.source(root, '1XBSMop4F4E', 'sdr'))


if __name__ == '__main__':
    unittest.main()
