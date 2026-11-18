"""pick_v10_sheet_windows.py: the v10 sheet-window rule (synthetic manifests and frames only; no media is decoded).

Run: python3 -I scripts/test_pick_v10_sheet_windows.py
"""
import os
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import pick_v10_sheet_windows as pick  # noqa: E402


def pair(pid, split='validation', offset=0.0):
    return {'id': pid, 'split': split, 'sdrMinusHDRStartSeconds': offset,
            'sdr': f'../youtube-4k-v2/x/{pid}_sdr.mp4', 'hdr': f'../youtube-4k-v2/x/{pid}_hdr.mp4'}


def window(pid, accepted=True, split='validation'):
    return {'pairID': pid, 'accepted': accepted, 'split': split}


class RuleTests(unittest.TestCase):
    def test_rule_picks_top_three_by_each_share(self):
        shares = {  # id: (skin share, outside-BT.709 share)
            'a': (0.30, 0.00), 'b': (0.50, 0.40), 'c': (0.30, 0.01), 'd': (0.30, 0.02),
            'e': (0.10, 0.40), 'f': (0.00, 0.30), 'g': (0.00, 0.30), 'h': (0.00, 0.00)}
        skin, outside = pick.choose(shares)
        # b first; a, c and d tie at 0.30 and are taken by pair ID (a, c).
        self.assertEqual(skin, ['b', 'a', 'c'])
        # b (0.40) is already shown for skin; e (0.40), then f and g tie at 0.30 -> f, g.
        self.assertEqual(outside, ['e', 'f', 'g'])
        self.assertEqual(len(set(skin) | set(outside)), 6)

    def test_refuses_non_validation(self):
        calls = []

        def frame(path, seconds):
            calls.append(path)
            return np.zeros((2, 2, 3))
        for split in ('tune', 'test', None):
            p = pair('y4k_x_w20', split=split)
            with self.assertRaises(SystemExit):
                pick.master_path('/repo/data_video/youtube-4k-v10/manifest.json', p)
            with self.assertRaises(SystemExit):
                pick.window_shares('/repo/data_video/youtube-4k-v10/manifest.json', p, frame)
        self.assertEqual(calls, [])
        # Validation media resolving into the sealed Test folder or the private folders is refused too.
        for hdr in ('../youtube-v10-sections/a/b.mp4', '../4K/b.mp4', '../HDR_SDR_pairs_4K_3/b.mp4'):
            p = dict(pair('y4k_x_w20'), hdr=hdr)
            with self.assertRaises(SystemExit):
                pick.master_path('/repo/data_video/youtube-4k-v10/manifest.json', p)
        self.assertEqual(pick.master_path('/repo/data_video/youtube-4k-v10/manifest.json', pair('v')),
                         '/repo/data_video/youtube-4k-v2/x/v_hdr.mp4')

    def test_skips_unaligned_or_offset_windows(self):
        manifest = {'pairs': [pair('ok1'), pair('offset', offset=0.033), pair('negative', offset=-0.534),
                              pair('rejected'), pair('missing'), pair('tune', split='tune'), pair('ok2')]}
        offsets = {'windows': [window('ok1'), window('offset'), window('negative'), window('rejected', accepted=False),
                               window('tune', split='tune'), window('ok2')]}
        self.assertEqual([p['id'] for p in pick.eligible(manifest, offsets)], ['ok1', 'ok2'])

    def test_shares_on_synthetic_master(self):
        # HLG signal of: a skin tone, the BT.2020 green primary, grey, black (below the 0.5-nit floor).
        skin = self.hlg_signal(np.array([0.30, 0.17, 0.11]))   # linear BT.2020 display light, relative to 1000 nits
        green = self.hlg_signal(np.array([0.0, 0.2, 0.0]))
        grey = self.hlg_signal(np.array([0.1, 0.1, 0.1]))
        frame = np.array([[skin, green], [grey, np.zeros(3)]])
        skin_share, outside_share, counted = pick.frame_counts(frame)
        self.assertEqual((skin_share, outside_share, counted), (1, 1, 3))

    @staticmethod
    def hlg_signal(display):
        """Inverse of fit_youtube_trim.master for one colour (relative display light at a 1000-nit peak)."""
        # display = scene * Ys^0.2 with Ys = y^(1/1.2), so scene = display / y^(0.2/1.2)
        y = display @ np.array([0.2627, 0.6780, 0.0593])
        scene = display / y ** (0.2 / 1.2)
        a, b, c = 0.17883277, 0.28466892, 0.55991073
        return np.where(scene <= 1 / 12, np.sqrt(3 * scene), a * np.log(np.maximum(12 * scene - b, 1e-12)) + c)


class FileTests(unittest.TestCase):
    def test_output_lists_both_rules(self):
        with tempfile.TemporaryDirectory() as directory:
            path = os.path.join(directory, 'w.txt')
            pick.write(path, ['b', 'a', 'c'], ['e', 'f', 'g'],
                       {k: (0.5, 0.25) for k in 'abcefg'})
            with open(path) as f:
                rows = [line.split() for line in f if not line.startswith('#')]
            self.assertEqual([r[0] for r in rows], ['b', 'a', 'c', 'e', 'f', 'g'])
            self.assertEqual([r[1] for r in rows], ['skin'] * 3 + ['outside709'] * 3)


if __name__ == '__main__':
    unittest.main()
