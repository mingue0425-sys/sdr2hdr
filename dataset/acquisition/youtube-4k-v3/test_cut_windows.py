"""Split table of the youtube-4k-v3 manifest (docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md).

Run: python3 -I dataset/acquisition/youtube-4k-v3/test_cut_windows.py
"""
import os
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import cut_windows  # noqa: E402

TEST_18 = ['bMVOt5m4o8Y', 'fZlFWII-JIg', 'uK_UAHweMKM', 'wcPo6Soc_CU', 'xQqRuXfHSi4', '4Oxzk7ZGIgg', '4_pO7cFrjIU',
           'JGWnkgYp6i8', 'MyFPgkab6f4', 'RG1TR2GGNhw', 'VxcR-tQeMYE', '71gQnCBeHmo', 'J-5ql1VkYz4', 'd5ulLm1dv-Q',
           'DWXnLOQXnwo', 'qCT6jd4VOrc', '8PPWgz6NE2A', 'pEFzfapXrsY']
V2_TEST = ['5KtYS8b5AAU', '6eUozk4LH0U', 'JOiFVbOzC_k', 'NmIj632F9V0', '_ctSy8xDjmI', 'aRhvMfO5EGI', 'eV2PSUE-UPY',
           'gwQ_nVqzedA', 'sTuJTpPBCYU', 'v3dMW3QIXdo', 'VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']


class SplitTable(unittest.TestCase):
    def setUp(self):
        self.v2 = {'9AUdaAiXoXA': 'tune', 'NGexPyAJgMA': 'tune', '0FCM13lr2xU': 'validation', '5KtYS8b5AAU': 'test'}

    def test_split_table(self):
        table = cut_windows.split_table(self.v2)
        test = sorted(v for v, s in table.items() if s == 'test')
        self.assertEqual(test, sorted(TEST_18))
        for v in ['zWpnFNYlggE', 'Ozi4u1URmYY', '7QXvVPpMtAU', 'QIVkHVAEoXA', 'j99uPnmEtXo', '5nlao6CYwNg',
                  '9AUdaAiXoXA', 'NGexPyAJgMA']:
            self.assertEqual(table[v], 'tune')
        self.assertEqual(table['d7s-2eLvT8Q'], 'validation')
        self.assertEqual(table['0FCM13lr2xU'], 'validation')
        for v in V2_TEST + sorted(cut_windows.SEALED | cut_windows.LEFT_OUT):
            self.assertNotIn(v, table)

    def test_spent_v2_test_is_complete(self):
        self.assertEqual(sorted(cut_windows.V2_SPENT_TEST), sorted(V2_TEST))

    def test_content_family(self):
        self.assertEqual(cut_windows.content_family('KBS Kpop'), 'K-Choreo')
        self.assertEqual(cut_windows.content_family('KBS WORLD TV'), 'K-Choreo')
        self.assertEqual(cut_windows.content_family('ITZYMIDZY'), 'YouTube HLG fancam')
        self.assertEqual(cut_windows.content_family('GREATDESTINATION'), 'YouTube HLG fancam')

    def test_latest_complete_copy(self):
        with tempfile.TemporaryDirectory() as root:
            for folder, size in (('HDR_SDR_pairs_4K_8', 10), ('HDR_SDR_pairs_4K_9', 100)):
                directory = f'{root}/data_video/{folder}/vid'
                os.makedirs(directory)
                for role in ('hdr', 'sdr'):
                    with open(f'{directory}/{role}.webm.part000', 'wb') as f:
                        f.write(b'x' * size)
            self.assertIn('HDR_SDR_pairs_4K_9/vid', cut_windows.source(root, 'vid', 'hdr'))

    def test_v2_paths_are_rebased(self):
        pair = {'sdr': 'abc/abc_sdr_w20_10s.mp4', 'hdr': '../kchoreo-4k/x/x_hdr.mp4'}
        rebased = cut_windows.rebase(pair)
        self.assertEqual(rebased['sdr'], '../youtube-4k-v2/abc/abc_sdr_w20_10s.mp4')
        self.assertEqual(rebased['hdr'], '../kchoreo-4k/x/x_hdr.mp4')

    def test_check_opens_no_media(self):
        def refuse(*args, **kwargs):
            raise AssertionError('media opened')
        with mock.patch('subprocess.check_output', refuse), mock.patch('subprocess.check_call', refuse), \
                mock.patch.object(sys, 'argv', ['cut_windows.py', cut_windows.repo_root(), '--check']):
            cut_windows.main()


if __name__ == '__main__':
    unittest.main()
