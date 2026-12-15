"""Tests for clip_flicker.py on synthetic dumps. Run: python3 -I test_clip_flicker.py [path/to/flicker_mc.py]
flicker_mc.py comes from branch upgrade-metrics (tools/deblock-reference/flicker_mc.py); the tests are skipped
when it is not found."""
import os
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import clip_flicker as cf  # noqa: E402

MC_PATH = os.environ.get('FLICKER_MC', cf.DEFAULT_MC)
H, W, N = 96, 160, 8


def scene(t, flicker, step=2.0):
    """Source codes, off and on PQ codes: a bright disc moving right by `step` px per frame over a ramp."""
    yy, xx = np.mgrid[0:H, 0:W].astype(float)
    cx = 40 + step * t
    d = np.hypot(yy - 48, xx - cx)
    disc = np.clip(1.5 - d / 6.0, 0, 1)
    src = np.clip(60 + 0.5 * xx + 190 * disc, 0, 235)
    off = 300 + 1.2 * src
    gain = 40 * np.clip(1.0 - d / 10.0, 0, 1)
    if flicker:
        gain = gain * (1.0 + (0.15 if t % 2 else -0.15))
    return src, off, off + gain


@unittest.skipUnless(os.path.exists(MC_PATH), 'flicker_mc.py not found (set FLICKER_MC)')
class ClipFlicker(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mc = cf.load_mc(MC_PATH)

    def run_case(self, flicker, true_motion=True):
        frames = [scene(t, flicker) for t in range(N)]
        motion = (lambda a, b: self.mc.TrueMotion(0.0, 2.0, (H, W))) if true_motion else None
        return cf.measure([f[0] for f in frames], {'off': [f[1] for f in frames], 'on': [f[2] for f in frames]},
                          self.mc, motion=motion)

    def test_steady_gain_scores_near_zero(self):
        s = self.run_case(False)
        self.assertEqual(s['triples'], N - 2)
        self.assertLess(s['gain_rough'], 0.3)
        self.assertLess(s['on_over_off'], 1.5)

    def test_flickering_gain_is_seen(self):
        s, f = self.run_case(False), self.run_case(True)
        self.assertGreater(f['gain_rough'], 5 * s['gain_rough'] + 0.5)
        self.assertGreater(f['on_over_off'], s['on_over_off'])

    def test_estimated_motion_matches_true_motion(self):
        a, b = self.run_case(True), self.run_case(True, true_motion=False)
        self.assertGreater(b['triples'], 0)
        self.assertAlmostEqual(a['gain_rough'], b['gain_rough'], delta=0.25 * a['gain_rough'])

    def test_reads_dumps(self):
        with tempfile.TemporaryDirectory() as d:
            for t in range(4):
                src, off, on = scene(t, True)
                src.astype(np.uint8).tofile(os.path.join(d, f'src-{t:04d}.u8'))
                off.astype('<f4').tofile(os.path.join(d, f'off-{t:04d}.f32'))
                on.astype('<f4').tofile(os.path.join(d, f'on-{t:04d}.f32'))
            frames = cf.read_dumps(d, W, H)
            self.assertEqual(len(frames), 4)
            self.assertEqual(frames[0][1]['on'].shape, (H, W))
            out = os.path.join(d, 'r.json')
            cf.main(['--size', f'{W}x{H}', '--mc', MC_PATH, '--json', out, d])
            self.assertTrue(os.path.exists(out))


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1].endswith('.py'):
        MC_PATH = sys.argv.pop(1)
    unittest.main()
