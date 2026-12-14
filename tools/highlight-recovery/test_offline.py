"""Tests for the offline recovery (hr_offline). Run from this folder:
python3 -I test_offline.py"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import hr_core as hr  # noqa: E402
import hr_offline as ho  # noqa: E402
from test_temporal import lamp, sdr  # noqa: E402

H, W = 96, 128


def moving(n, speed=1.0, noise=0.6, x0=30.0):
    return [sdr(lamp(x0 + speed * t, peak=6.0, sigma=8.0), noise=noise, seed=t) for t in range(n)]


class Offline(unittest.TestCase):
    def test_off_equals_per_frame(self):
        eng = hr.Engine(edr=False)
        frames = moving(5)
        for f in (1, 4):
            out = ho.OfflineRecovery(eng, window=0, dome_window=0, smooth_maps=False, map_scale=f,
                                     inside_pool='mean').run(frames)
            for s, a in zip(frames, out):
                self.assertLess(np.abs(a - hr.recover(s, eng, map_scale=f)[0]).max(), 1e-12)

    def test_parts_and_finish_equal_apply(self):
        import hr_temporal as ht
        eng = hr.Engine(edr=True)
        s = moving(1)[0]
        st = ht.frame_stats(s)
        p = ho.recovered_parts(s, eng, st)
        b = ho.finish(eng, p['y_scene'], p['q_out'], p['base_lum'])
        self.assertLess(np.abs(b - ht.apply_stats(s, eng, st)).max(), 1e-12)

    def test_label_and_track(self):
        m = np.zeros((20, 30), bool)
        m[2:5, 2:6] = True
        m[10:15, 20:28] = True
        m[10, 10] = True
        lab = ho.label(m)
        self.assertEqual(lab.max(), 3)
        self.assertEqual(len(np.unique(lab[2:5, 2:6])), 1)
        cen_a = np.array([[10.0, 10.0], [50.0, 50.0]])
        cen_b = np.array([[51.0, 52.0], [11.0, 10.5]])
        area = np.array([100.0, 100.0])
        self.assertEqual(list(ho.match(cen_a, area, cen_b, area, 5.0, 2.0)), [1, 0])
        self.assertEqual(list(ho.match(cen_a, area, cen_b, area * 3, 5.0, 2.0)), [-1, -1])

    def test_cut_splits_shots(self):
        eng = hr.Engine(edr=False)
        frames = moving(4) + [sdr(lamp(90.0, peak=0.5, bg=0.6), seed=9 + t) for t in range(3)]
        r = ho.OfflineRecovery(eng)
        out = r.run(frames)
        self.assertEqual(r.cuts, [4])
        # the first frame after the cut sees nothing from before it
        alone = ho.OfflineRecovery(eng).run(frames[4:])
        self.assertLess(np.abs(out[4] - alone[0]).max(), 1e-12)

    def test_still_lamp_steadier(self):
        # a still lamp with noise: the recovered highlight varies less from
        # frame to frame offline than frame by frame (per-pixel spread over
        # time of the output in stops, over the pixels with any clipping)
        eng = hr.Engine(edr=False)
        frames = moving(9, speed=0.0, noise=1.5)
        near = np.stack([s.max(axis=2) >= 0.97 for s in frames]).any(axis=0)
        per = np.log2(np.stack([hr.luma(hr.recover(s, eng)[0]) for s in frames]))
        off = np.log2(np.stack([hr.luma(o) for o in ho.OfflineRecovery(eng).run(frames)]))
        self.assertLess(off.std(axis=0)[near].mean(), 0.8 * per.std(axis=0)[near].mean())

if __name__ == '__main__':
    unittest.main()
