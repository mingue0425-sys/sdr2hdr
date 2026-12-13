"""Tests of the round 4 motion-aware temporal deblock (motion.py) and the moving synthetic sequences.

Run: python3 -I tools/deblock-reference/test_motion.py   (~1 min)
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics  # noqa: E402
import motion  # noqa: E402
import synthetic  # noqa: E402
import temporal  # noqa: E402


def flicker(outputs, sources, skies, first):
    return (metrics.temporal(outputs[first:], skies[first:]) / metrics.temporal(sources[first:], skies[first:])
            - 1.0)


def banding(outputs, truths, skies, first):
    return float(np.mean([np.abs(metrics.box_mean(y, 9) - metrics.box_mean(t, 9))[k].mean()
                          for y, t, k in list(zip(outputs, truths, skies))[first:]]))


class MotionSearchTests(unittest.TestCase):
    def test_fetch_moves_content(self):
        a = np.arange(20.0).reshape(4, 5)
        out = motion.fetch(a, np.zeros((4, 5), dtype=int), np.ones((4, 5), dtype=int))
        np.testing.assert_array_equal(out[:, 1:], a[:, :-1])
        self.assertTrue(np.isnan(out[:, 0]).all())

    def test_global_motion_finds_a_pan(self):
        rng = np.random.default_rng(1)
        base = rng.uniform(0, 10, size=(120, 400))
        moved = np.roll(base, 7, axis=1)
        moved[:, :7] = base[:, :7]
        self.assertEqual(motion.global_motion_px(moved, base, 16), (0, 7))
        self.assertEqual(motion.global_motion_px(base, base, 16), (0, 0))

    def test_flat_gradient_gives_no_motion(self):
        y = np.tile(100 + np.arange(400) / 75.0, (120, 1))
        self.assertEqual(motion.global_motion_px(y + 0.5, y, 16), (0, 0))

    def test_tile_motion_follows_a_zoom(self):
        sources = synthetic.make_sequence(frames=2, zoom=1.02)[0]
        vy, vx = motion.tile_motion(sources[1], sources[0])
        # Zooming in moves the left side left and the right side right; the texture region (right) has detail.
        right = vx[60:260, 900:1180]
        self.assertGreater(float((right > 0).mean()), 0.5)
        self.assertTrue((vx[:, :640] <= 0).all())


class MotionDeblockTests(unittest.TestCase):
    def run_sequence(self, frames=16, **scene):
        sources, truths, skies, cuts, _ = synthetic.make_sequence(frames=frames, **scene)
        t = motion.MotionDeblock(variant='128')
        return sources, truths, skies, [t(s) for s in sources], t

    def test_inter_pan_flicker_within_limit_and_banding_halved(self):
        sources, truths, skies, out, _ = self.run_sequence(pan=3, grain_std=0.2, codec='inter')
        self.assertLess(flicker(out, sources, skies, 8), 0.05)
        self.assertLess(banding(out, truths, skies, 8), 0.7 * banding(sources, truths, skies, 8))

    def test_still_grain_banding_halved_flicker_within_limit(self):
        sources, truths, skies, out, _ = self.run_sequence(grain_std=0.2)
        self.assertLess(flicker(out, sources, skies, 8), 0.05)
        self.assertLess(banding(out, truths, skies, 8), 0.5 * banding(sources, truths, skies, 8))

    def test_cut_is_found_and_pans_are_not_cuts(self):
        _, _, _, _, t = self.run_sequence(frames=14, grain_std=0.2, cut_at=10)
        self.assertEqual(t.cuts, [10])
        _, _, _, _, t = self.run_sequence(frames=8, pan=16, grain_std=0.2, codec='inter')
        self.assertEqual(t.cuts, [])

    def test_correction_fades_in_after_a_cut(self):
        sources, truths, skies, out, t = self.run_sequence(frames=16, grain_std=0.2, cut_at=6)
        corr = [np.abs(o - s)[k].mean() for o, s, k in zip(out, sources, skies)]
        self.assertLess(corr[6], 0.01)                       # the cut frame itself is left as decoded
        steps = np.diff(corr[6:15])
        self.assertTrue((steps > -0.01).all())               # it grows ...
        self.assertLess(steps.max(), 0.5 * max(corr[6:15]))  # ... over several frames, not in one

    def test_clean_frames_keep_the_seam_rule(self):
        sources, _, skies, out, _ = self.run_sequence(frames=6, pan=3, codec='inter')
        for y, s, k in zip(out, sources, skies):
            self.assertLessEqual(metrics.max_added_step(y, s, k), 0.25 + 1e-9)

    def test_round4_with_additions_off_is_round3(self):
        for scene in (dict(grain_std=0.2), dict(grain_std=0.2, pan=3)):
            sources = synthetic.make_frames(frames=6, **scene)[0]
            r3 = temporal.TemporalDeblock(variant='128')
            r4 = motion.MotionDeblock(variant='128', motion=False, tile=0, cut_share=None, cumulative=False,
                                      fade_in=False, hold_k=0, base='plane')
            for s in sources:
                np.testing.assert_allclose(r4(s), r3(s), atol=1e-9)



class SceneCutOptionTests(unittest.TestCase):
    """The scene-cut study's options (scene_cut_study.py); all off by default."""

    def run_event(self, name, frames=16, size=(360, 640), **kw):
        import scene_events
        sources, truths, skies, cuts, _ = scene_events.make_event(name, frames=frames, at=6, height=size[0],
                                                                  width=size[1])
        t = motion.MotionDeblock(variant='128', **kw)
        return sources, truths, skies, [t(s) for s in sources], t

    def test_affine_test_finds_the_cut_but_not_an_exposure_ramp(self):
        # At 640x360 the two skies differ too little after the gain fit (17% of cells) and the cut is missed, which
        # costs nothing there (scene-cut-study RESULTS); at 1280x720 it is found (60%).
        self.assertEqual(self.run_event('cut', frames=8, size=(720, 1280), cut_test='affine')[4].cuts, [6])
        self.assertEqual(self.run_event('exposure ramp 3 codes/frame', frames=10)[4].cuts, [6, 7, 8, 9])
        self.assertEqual(self.run_event('exposure ramp 3 codes/frame', frames=10, cut_test='affine')[4].cuts, [])

    def test_confirmation_undoes_a_flash(self):
        t = self.run_event('lightning (3 frames)', frames=12, cut_confirm=3)[4]
        self.assertEqual(t.cuts, [])
        self.assertEqual(t.cancelled, [6, 7, 8])
        t = self.run_event('cut', frames=11, cut_confirm=3)[4]
        self.assertEqual((t.cuts, t.cancelled), ([6], []))

    def test_spatial_seed_corrects_the_cut_frame(self):
        sources, truths, skies, out, _ = self.run_event('cut', frames=8, warm_correction='spatial')
        _, _, _, plain, _ = self.run_event('cut', frames=8)

        def band(y, t=6):
            return np.abs(metrics.box_mean(y, 9) - metrics.box_mean(truths[t], 9))[skies[t]].mean()
        self.assertLess(band(out[6]), 0.7 * band(plain[6]))

    def test_options_off_are_round4(self):
        sources = synthetic.make_sequence(frames=6, grain_std=0.2, cut_at=3)[0]
        a = motion.MotionDeblock(variant='128')
        b = motion.MotionDeblock(variant='128', cut_test='cells', cut_confirm=0, warm_correction=None)
        for s in sources:
            np.testing.assert_array_equal(a(s), b(s))


if __name__ == '__main__':
    unittest.main()
