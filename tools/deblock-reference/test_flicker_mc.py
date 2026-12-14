"""Tests for flicker_mc.py. Run: python3 -I tools/deblock-reference/test_flicker_mc.py   (~30 s; the last test needs
ffmpeg and is skipped without it)."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import flicker_mc as fm  # noqa: E402
import synthetic  # noqa: E402


def old_script_pair(cur, prev, src_cur, src_prev):
    """The inner loop of scripts/deblock_clip_flicker.py (branch deblock-integrate) for one half."""
    def flat(s):
        h, w = s.shape
        blk = s.reshape(h // 32, 32, w // 32, 32)
        return np.repeat(np.repeat((blk.max((1, 3)).astype(int) - blk.min((1, 3))) <= 1, 32, 0), 32, 1)
    m = flat(src_cur) & flat(src_prev)
    d = np.abs(cur.astype(np.int32) - prev.astype(np.int32))[m]
    return int((d > 0).sum()), float(d.sum()), int(m.sum())


def ramp(h, w, shift=0.0, slope=1 / 40.0):
    xx = np.arange(w, dtype=np.float64)[None, :] - shift
    yy = np.arange(h, dtype=np.float64)[:, None]
    return 100 + slope * xx + yy / 300.0 + 0 * yy


def texture(h, w, dy=0.0, dx=0.0):
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float64)
    yy, xx = yy - dy, xx - dx
    return (120 + 6 * np.sin(xx / 7.0) * np.cos(yy / 9.0) + 4 * np.sin((xx + 2 * yy) / 13.0)
            + 3 * np.cos((xx - yy) / 5.0))


class FlatMask(unittest.TestCase):
    def test_equals_old_script(self):
        rng = np.random.default_rng(1)
        s = np.rint(100 + rng.uniform(0, 1.6, size=(128, 192)).cumsum(1) / 40).astype(np.uint8)
        h, w = s.shape
        blk = s.reshape(h // 32, 32, w // 32, 32)
        old = np.repeat(np.repeat((blk.max((1, 3)).astype(int) - blk.min((1, 3))) <= 1, 32, 0), 32, 1)
        self.assertTrue(np.array_equal(fm.flat_mask(s), old))

    def test_partial_blocks(self):
        s = np.full((70, 100), 50.0)
        s[66, 98] = 53
        m = fm.flat_mask(s)
        self.assertEqual(m.shape, s.shape)
        self.assertFalse(m[69, 99])
        self.assertTrue(m[0, 0])


class Legacy(unittest.TestCase):
    def test_equals_old_script(self):
        rng = np.random.default_rng(2)
        srcs = [np.rint(100 + ramp(64, 128, 2 * t) * 0 + rng.integers(0, 2, size=(64, 128))) for t in range(4)]
        ys = [np.rint(4 * s + rng.integers(0, 3, size=s.shape)) for s in srcs]
        meter = fm.FlickerMeter(['on'])
        for s, y in zip(srcs, ys):
            meter.add(s, {'on': y})
        c = a = n = 0
        for t in range(1, 4):
            c1, a1, n1 = old_script_pair(ys[t], ys[t - 1], srcs[t].astype(np.uint8), srcs[t - 1].astype(np.uint8))
            c, a, n = c + c1, a + a1, n + n1
        p = meter.summary()['per_name']['on']
        self.assertAlmostEqual(p['legacy_changed'], c / n, places=12)
        self.assertAlmostEqual(p['legacy_mean'], a / n, places=12)


class Motion(unittest.TestCase):
    def test_inter_pan_and_cut(self):
        src = synthetic.make_sequence(frames=6, pan=3, grain_std=0.2, codec='inter', cut_at=5)[0]
        f = fm.MotionField(src[3], src[4])
        self.assertAlmostEqual(f.translation[1], 3.0, delta=0.1)
        self.assertAlmostEqual(f.translation[0], 0.0, delta=0.1)
        self.assertFalse(f.cut)
        self.assertTrue(fm.MotionField(src[4], src[5]).cut)

    def test_intra_pan_follows_detail_not_the_static_staircase(self):
        src = synthetic.make_sequence(frames=5, pan=3, grain_std=0.2)[0]
        f = fm.MotionField(src[3], src[4])
        self.assertAlmostEqual(f.translation[1], 3.0, delta=0.1)

    def test_zoom(self):
        for codec in ('inter', 'intra'):
            src = synthetic.make_sequence(frames=5, zoom=1.01, grain_std=0.2, codec=codec)[0]
            f = fm.MotionField(src[3], src[4])
            self.assertAlmostEqual(f.zoom, 0.01, delta=0.002, msg=codec)

    def test_still_flat_sky_gives_no_motion(self):
        src = synthetic.make_sequence(frames=5)[0]
        f = fm.MotionField(src[3], src[4])
        self.assertLess(np.abs(f.vy).max() + np.abs(f.vx).max(), 0.05)

    def test_subpixel(self):
        for d in (0.4, -0.3, 2.6):
            f = fm.MotionField(texture(256, 384), texture(256, 384, dy=0.25, dx=d))
            self.assertAlmostEqual(f.translation[1], d, delta=0.1, msg=str(d))
            self.assertAlmostEqual(f.translation[0], 0.25, delta=0.1)


class Measures(unittest.TestCase):
    def run_meter(self, frames_src, frames_y):
        meter = fm.FlickerMeter(['on'])
        for s, y in zip(frames_src, frames_y):
            meter.add(s, {'on': y})
        return meter.summary()['per_name']['on']

    def test_panning_ramp_counts_in_legacy_not_in_mc(self):
        # A textured picture with a flat smooth band, panning 3 px per frame; output = 4 x the smooth picture,
        # rounded (a deblocked ramp in 10-bit). Nothing flickers.
        h, w = 192, 384
        srcs, ys = [], []
        for t in range(6):
            base = ramp(h, w, 3 * t)
            tex = texture(h, w, 0, 3 * t)
            pic = base.copy()
            pic[:64] = tex[:64]
            srcs.append(np.rint(pic))
            ys.append(np.rint(4 * pic))
        p = self.run_meter(srcs, ys)
        self.assertGreater(p['legacy_changed'], 0.05)
        self.assertLess(p['mc_changed'], 0.01)
        self.assertLess(p['mc_lf'], 0.012)

    def test_fade_is_not_flicker(self):
        h, w = 128, 256
        srcs = [np.rint(ramp(h, w)) for _ in range(5)]
        ys = [np.rint(4 * ramp(h, w) + 0.15 * t) for t in range(5)]
        p = self.run_meter(srcs, ys)
        self.assertGreater(p['legacy_changed'], 0.05)
        self.assertLess(p['mc_lf'], 0.012)
        self.assertGreater(p['fade'], 0.1)

    def test_patch_flicker_found_on_a_pan(self):
        # A 32x32 patch that goes up and down by 1 code every frame, riding on a panning textured picture.
        h, w = 192, 384
        out = {}
        for pan in (0, 3):
            srcs, ys = [], []
            for t in range(6):
                pic = ramp(h, w, pan * t)
                pic[:64] = texture(h, w, 0, pan * t)[:64]
                y = 4 * pic
                y[96:128, 160:192] += 4.0 * (t % 2)
                srcs.append(np.rint(pic))
                ys.append(np.rint(y))
            out[pan] = self.run_meter(srcs, ys)['mc_lf']
        self.assertGreater(out[3], 0.05)
        self.assertAlmostEqual(out[3], out[0], delta=0.35 * out[0])


@unittest.skipUnless(shutil.which('ffmpeg'), 'needs ffmpeg')
class CommandLine(unittest.TestCase):
    def test_clip(self):
        h, w, n, fps = 128, 256, 30, 10
        tmp = tempfile.mkdtemp()
        try:
            src_path = os.path.join(tmp, 'src.mkv')
            clip_path = os.path.join(tmp, 'clip.mov')
            src_frames, clip_frames = [], []
            for t in range(n):
                k = max(t - fps, 0)  # the clip starts at 1 s of the source
                pic = ramp(h, w, 2 * k)
                pic[:64] = texture(h, w, 0, 2 * k)[:64]
                src_frames.append(np.clip(np.rint(pic), 0, 255).astype(np.uint8))
                if t >= fps:
                    stair = np.rint(pic)
                    row = np.full((h, 2 * w + fm.GAP), 64, dtype=np.uint16)
                    row[:, :w] = np.rint(4 * stair)
                    row[:, w + fm.GAP:] = np.rint(4 * pic)
                    clip_frames.append(row)
            subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'gray', '-s', f'{w}x{h}',
                            '-r', str(fps), '-i', '-', '-c:v', 'ffv1', src_path],
                           input=b''.join(f.tobytes() for f in src_frames), check=True)
            planes = b''.join(f.astype('<u2').tobytes() + np.full_like(f, 512).astype('<u2').tobytes() * 2
                              for f in clip_frames)
            subprocess.run(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'yuv444p10le',
                            '-s', f'{2 * w + fm.GAP}x{h}', '-r', str(fps), '-i', '-',
                            '-c:v', 'prores_ks', '-profile:v', '4', clip_path], input=planes, check=True)
            out = os.path.join(tmp, 'out.json')
            fm.main([clip_path, src_path, f'0,0,{w},{h}', '--json', out])
            import json
            with open(out) as f:
                res = json.load(f)
            self.assertEqual(res['frames'], n - fps)
            self.assertAlmostEqual(res['summary']['median_motion_px'], 2.0, delta=0.1)
            r = res['ratios']
            self.assertGreater(r['legacy_changed'], r['mc_changed'])
        finally:
            shutil.rmtree(tmp)


if __name__ == '__main__':
    unittest.main(verbosity=2)
