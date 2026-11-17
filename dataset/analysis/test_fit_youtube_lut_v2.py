"""youtube-hlg-lut-v2 fit: tetrahedral offsets, grey and cap constraints, colour step, record (synthetic data only).

Run: python3 -I dataset/analysis/test_fit_youtube_lut_v2.py
"""
import os
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import fit_youtube_lut_v2 as v2  # noqa: E402
import fit_youtube_trim as trim  # noqa: E402
import v10_joint_table as vj  # noqa: E402
import v10_table_refit as tr  # noqa: E402


def upload(rgb, tp, means=None):
    """A v10_joint_table.Upload with only what the fits read (pixels, 64^3 cells, (T, P) targets)."""
    u = object.__new__(vj.Upload)
    u.rgb = np.asarray(rgb, np.float32)
    u.t = np.zeros(len(u.rgb), np.float32)
    u.tp = np.asarray(tp, np.float32)
    q = np.minimum((np.clip(u.rgb, 0, 1) * 64).astype(int), 63)
    key = (q[:, 0] * 64 + q[:, 1]) * 64 + q[:, 2]
    _, inverse, counts = np.unique(key, return_inverse=True, return_counts=True)
    u.inverse, u.counts, u.nbins = inverse.astype(np.int32), counts, len(counts)
    rgb64 = u.rgb.astype(float)
    u.centers = np.column_stack([np.bincount(u.inverse, weights=rgb64[:, c]) / counts for c in range(3)])
    if means is not None:
        u.means = means(u.centers)
    return u


def offsets(rgb):
    """Known smooth (dT, dP), zero on R' = G' = B'."""
    r, g, b = rgb[:, 0], rgb[:, 1], rgb[:, 2]
    return 0.006 * (r - g) + 0.004 * (b - g), 0.005 * (g - b) - 0.003 * (r - b)


def uploads(target, count=4, n=20000, low=0.15, seed=0):
    rng = np.random.default_rng(seed)
    data = {}
    for i in range(count):
        rgb = rng.uniform(low, 1, (n, 3))
        data[f'u{i}'] = upload(rgb, np.column_stack(target(rgb)))
    return data


def error_de(dt, dp, want):
    return float((720 * np.hypot(dt - want[0], dp - want[1])).max())


class TetraTests(unittest.TestCase):
    def test_tetra_partition_of_unity_and_knots(self):
        rng = np.random.default_rng(1)
        idx, w = v2.tetra_weights(rng.uniform(0, 1, (5000, 3)))
        self.assertEqual(idx.shape, (5000, 4))
        self.assertLess(np.abs(w.sum(1) - 1).max(), 1e-12)
        self.assertGreaterEqual(w.min(), 0.0)
        n = 17
        table = rng.normal(size=n ** 3)
        knots = np.stack(np.meshgrid(*[np.arange(n) / (n - 1)] * 3, indexing='ij'), -1).reshape(-1, 3)
        idx, w = v2.tetra_weights(knots, n)
        np.testing.assert_array_equal((w * table[idx]).sum(1), table)

    def test_tetra_on_diagonal_uses_only_diagonal_knots(self):
        grey = np.linspace(0, 1, 1024)[:, None].repeat(3, 1)
        idx, w = v2.tetra_weights(grey, 17)
        diagonal = v2.diagonal_knots(17)
        self.assertEqual(int(diagonal.sum()), 17)
        self.assertTrue(np.all(diagonal[idx[w > 0]]))

    def test_tetra_stencil_matches_dense_normal_equations(self):
        n = 4
        rng = np.random.default_rng(2)
        centers, weight = rng.uniform(0, 1, (300, 3)), rng.uniform(0.5, 2, 300)
        grid = v2.TetraGrid(n)
        stencil, rhs = grid.equations(centers, rng.normal(size=300), weight)
        idx, w = v2.tetra_weights(centers, n)
        a = np.zeros((300, n ** 3))
        np.add.at(a, (np.arange(300)[:, None], idx), w)
        x = rng.normal(size=n ** 3)
        np.testing.assert_allclose(grid.data_mv(stencil, x), a.T @ (weight * (a @ x)), rtol=1e-10, atol=1e-10)

    def test_grey_ramp_is_zero_with_zero_diagonal(self):
        n = 17
        rng = np.random.default_rng(3)
        dt, dp = rng.normal(0, 0.02, n ** 3), rng.normal(0, 0.02, n ** 3)
        dt[v2.diagonal_knots(n)] = 0.0
        dp[v2.diagonal_knots(n)] = 0.0
        grey = np.linspace(0, 1, 1024)[:, None].repeat(3, 1)
        for blend in ('tetra', 'ramp'):
            a, b = v2.offsets_at(dt, dp, grey, blend)
            self.assertLess(max(np.abs(a).max(), np.abs(b).max()), 1e-12, blend)
        # The trilinear blend is what the constraint replaces: it tints the same grey.
        a, b = v2.offsets_at(dt, dp, grey, 'trilinear')
        self.assertGreater(np.abs(a).max(), 1e-3)

    def test_saturation_ramp(self):
        rgb = np.array([[0.5, 0.5, 0.5], [0.5, 0.5, 0.475], [0.5, 0.5, 0.4875], [0.5, 0.5, 0.2]])
        np.testing.assert_allclose(v2.saturation_ramp(rgb), [0.0, 1.0, 0.5, 1.0], atol=1e-12)


class CapTests(unittest.TestCase):
    def test_cap_projection(self):
        dt = np.array([48.9 * 0.6, 10 * 0.8, 0.0, -29.0]) / 720
        dp = np.array([48.9 * 0.8, -10 * 0.6, 0.0, 0.0]) / 720
        ct, cp = v2.cap_offsets(dt, dp, 30.0)
        self.assertAlmostEqual(float(720 * np.hypot(ct[0], cp[0])), 30.0, places=10)
        self.assertAlmostEqual(float(ct[0] / cp[0]), 0.75, places=12)
        np.testing.assert_array_equal(ct[1:], dt[1:])
        np.testing.assert_array_equal(cp[1:], dp[1:])


class FitTests(unittest.TestCase):
    n = 9

    def test_fit_recovers_smooth_offsets(self):
        grid = tr.Grid(self.n)
        probe = np.random.default_rng(9).uniform(0.3, 0.95, (2000, 3))
        data = uploads(offsets)
        dt, dp = v2.fit_offsets(grid, data, sorted(data), 'tetra')
        self.assertLess(error_de(*v2.offsets_at(dt, dp, probe, 'tetra'), offsets(probe)), 0.5)
        ramped = uploads(lambda rgb: [o * v2.saturation_ramp(rgb) for o in offsets(rgb)], seed=4)
        dt, dp = v2.fit_offsets(grid, ramped, sorted(ramped), 'ramp')
        want = [o * v2.saturation_ramp(probe) for o in offsets(probe)]
        self.assertLess(error_de(*v2.offsets_at(dt, dp, probe, 'ramp'), want), 0.5)

    def test_l1_ignores_ten_percent_outliers(self):
        grid = tr.Grid(self.n)
        rng = np.random.default_rng(5)
        data = uploads(offsets, seed=6)
        for u in data.values():
            bad = rng.random(len(u.tp)) < 0.10
            u.tp[bad] += np.array([0.05, -0.04], np.float32)
        probe = np.random.default_rng(9).uniform(0.3, 0.95, (2000, 3))
        dt, dp = v2.fit_offsets(grid, data, sorted(data), 'tetra')
        self.assertLess(error_de(*v2.offsets_at(dt, dp, probe, 'tetra'), offsets(probe)), 0.5)
        saved = v2.IRLS_STEPS
        try:
            v2.IRLS_STEPS = 0          # the squared start alone is pulled by the outliers
            dt, dp = v2.fit_offsets(grid, data, sorted(data), 'tetra')
        finally:
            v2.IRLS_STEPS = saved
        self.assertGreater(error_de(*v2.offsets_at(dt, dp, probe, 'tetra'), offsets(probe)), 2.0)

    def test_low_corner_carries_no_colour(self):
        n = self.n
        grid = tr.Grid(n)
        data = uploads(lambda rgb: (np.full(len(rgb), 0.01), np.full(len(rgb), -0.008)), low=0.0, n=8000)
        low, diagonal = v2.low_corner_knots(n), v2.diagonal_knots(n)
        self.assertEqual(int(low.sum()), 8)
        for blend, cap in (('tetra', None), ('tetra', 30.0), ('ramp', None), ('ramp', 30.0)):
            dt, dp = v2.fit_offsets(grid, data, sorted(data), blend, cap)
            np.testing.assert_array_equal(dt[low], 0.0)
            np.testing.assert_array_equal(dp[low], 0.0)
            self.assertGreater(np.abs(dt[~(low | diagonal)]).max(), 1e-3, (blend, cap))
            if blend == 'tetra':
                np.testing.assert_array_equal(dt[diagonal], 0.0)
                np.testing.assert_array_equal(dp[diagonal], 0.0)
            if cap:
                self.assertLessEqual(float((720 * np.hypot(dt, dp)).max()), cap + 1e-9)


class ColourStepTests(unittest.TestCase):
    def colours(self, count=4000, seed=7):
        rng = np.random.default_rng(seed)
        return (rng.uniform(0.05, 1, (count, 3)) @ trim.M709_2020.T) * rng.uniform(1, 600, count)[:, None]

    def test_colour_step_keeps_luminance(self):
        out = self.colours()
        rng = np.random.default_rng(8)
        y = out @ trim.L2020
        for form, a, b in (('offsets', rng.normal(0, 0.01, len(out)), rng.normal(0, 0.01, len(out))),
                           ('scale', rng.uniform(-1, 0.5, len(out)), None)):
            new = v2.colour_step(out, a, b, form)
            self.assertLess(np.abs(new @ trim.L2020 / y - 1).max(), 1e-6, form)

    def test_p3_limit_leaves_inside_colours_and_removes_negatives(self):
        rng = np.random.default_rng(10)
        inside = (rng.uniform(0.02, 1, (2000, 3)) @ vj.MP3_2020.T) * 300
        np.testing.assert_allclose(vj.limit(inside, 'P3'), inside, rtol=1e-12, atol=1e-9)
        zero = np.zeros(len(inside))
        np.testing.assert_allclose(v2.colour_step(inside, zero, zero, 'offsets'), inside, rtol=1e-8, atol=1e-8)
        outside = np.vstack([np.eye(3) * 100, self.colours(500)])
        big = np.full(len(outside), 0.04)
        for form, a, b in (('offsets', big, -big), ('scale', np.full(len(outside), 0.5), None)):
            new = v2.colour_step(outside, a, b, form)
            p3 = new @ vj.M2020_P3.T
            self.assertGreaterEqual(float((p3.min(1) / (new @ trim.L2020)).min()), -1e-9, form)
        # the BT.2020 primaries start outside P3
        self.assertLess(float((np.eye(3) @ vj.M2020_P3.T).min()), -0.01)


def fit_summary(blend='tetrahedral', cap=30.0):
    return {'unconstrained': 5.376,
            'constraint1': {'variant': 'tetra', 'colour': 5.41, 'rise': 0.034, 'accepted': True},
            'constraint2': {'cap': cap, 'costPercent': 0.4, 'accepted': True},
            'constraint4': {'chroma709': 7.0, 'scaleICtCp': 6.2, 'offsets': 5.9,
                            'gainOverChroma709': {'scale': 0.114, 'offsets': 0.157},
                            'accepted': {'scale': True, 'offsets': True}},
            'forms': {'lut-v2-709': {'carried': True, 'reason': 'rival (i)'},
                      'lut-v2-scale': {'carried': True, 'reason': 'ok'},
                      'lut-v2-offsets': {'carried': True, 'reason': 'ok'}},
            'offsetBlend': blend, 'cap': cap}


class RecordTests(unittest.TestCase):
    def test_record_keys(self):
        n = 5
        grid = tr.Grid(n)

        def means(centers):
            m = np.zeros((len(centers), 9))
            m[:, vj.COL['chromaICtCp']] = 0.2 * centers[:, 0] - 0.1
            return m
        rng = np.random.default_rng(11)
        data = {}
        for i in range(3):
            rgb = rng.uniform(0.1, 1, (6000, 3))
            data[f'u{i}'] = upload(rgb, np.column_stack(offsets(rgb)), means)
            data[f'u{i}'].build(grid)
        candidate = {'luminance': list(np.linspace(-0.5, 0, n ** 3)), 'chroma': [0.1] * n ** 3,
                     'luminanceShift': 0.5, 'uploads': sorted(data)}
        record = v2.make_record(grid, data, sorted(data), ['Qqzzn4q-MXg'], fit_summary(), candidate, 'ab' * 32)
        self.assertEqual(set(record), {
            'version', 'knots', 'layout', 'luminanceShift', 'luminance', 'chroma709', 'chromaScaleICtCp', 'dT', 'dP',
            'offsetBlend', 'cap', 'constraints', 'ictcp', 'uploads', 'excluded', 'pairQualitySHA256', 'forms'})
        self.assertEqual(record['version'], 'youtube-hlg-lut-v2')
        self.assertEqual(record['knots'], n)
        self.assertEqual(record['offsetBlend'], 'tetrahedral')
        self.assertEqual(record['cap'], 30.0)
        self.assertEqual(record['ictcp'], {'sdrWhiteNits': 203.30556, 'T': 'Ct/2'})
        self.assertEqual(record['luminance'], candidate['luminance'])
        self.assertEqual(record['chroma709'], candidate['chroma'])
        self.assertEqual(record['uploads'], sorted(data))
        self.assertEqual(record['excluded'], ['Qqzzn4q-MXg'])
        self.assertEqual(set(record['forms']), {'lut-v2-709', 'lut-v2-scale', 'lut-v2-offsets'})
        for key in ('luminance', 'chroma709', 'chromaScaleICtCp', 'dT', 'dP'):
            self.assertEqual(len(record[key]), n ** 3, key)
        dt, dp = np.array(record['dT']), np.array(record['dP'])
        np.testing.assert_array_equal(dt[v2.diagonal_knots(n)], 0.0)
        self.assertLessEqual(float((720 * np.hypot(dt, dp)).max()), 30.0 + 1e-9)
        scale = np.array(record['chromaScaleICtCp'])
        self.assertTrue(np.all(scale.reshape(n, n, n)[:2, :2, :2] == 0))
        self.assertGreater(np.abs(scale).max(), 0.01)


class CheckFileTests(unittest.TestCase):
    def test_check_out_merges_by_tone(self):
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, 'check.json')
            v2.merge_check(path, {'tone': 0.95, 'passed': True})
            v2.merge_check(path, {'tone': 1.0, 'passed': True})
            merged = v2.merge_check(path, {'tone': 0.95, 'passed': False})
            self.assertEqual(merged, {'0.95': {'tone': 0.95, 'passed': False}, '1.0': {'tone': 1.0, 'passed': True}})


class DecisionTests(unittest.TestCase):
    def test_decide_follows_the_constraint_chain(self):
        curve = {'chroma709': 7.0, 'scale': 6.3, 'tetra_cap30': 6.0, 'tetra_cap40': 6.0, 'ramp_cap30': 6.1}
        means = {'unconstrained': 5.376, 'tetra': 5.40, 'tetra_cap30': 5.42, 'scale': 6.2, 'chroma709': 7.2}
        d, need = v2.decide(means, curve)
        self.assertEqual(need, [])
        self.assertEqual((d['offsetBlend'], d['cap']), ('tetrahedral', 30.0))
        self.assertTrue(d['constraint1']['accepted'])
        self.assertAlmostEqual(d['constraint1']['rise'], 0.024)
        self.assertEqual(d['forms']['lut-v2-offsets']['carried'], True)
        self.assertEqual(d['forms']['lut-v2-scale']['carried'], True)    # gain 0.1 >= 0.076
        # constraint 2 misses at 30: the cap-40 variant of the same blend is needed
        d, need = v2.decide(dict(means, tetra_cap30=5.50), curve)
        self.assertEqual(need, ['tetra_cap40'])
        d, need = v2.decide(dict(means, tetra_cap30=5.50, tetra_cap40=5.47), curve)
        self.assertEqual((need, d['cap'], d['constraint2']['accepted']), ([], 40.0, False))
        # constraint 1 misses with tetra: the ramp pair is needed; then the ramp is chosen
        d, need = v2.decide(dict(means, tetra=5.50), curve)
        self.assertEqual(need, ['ramp', 'ramp_cap30'])
        d, need = v2.decide(dict(means, tetra=5.50, ramp=5.42, ramp_cap30=5.43), curve)
        self.assertEqual((need, d['offsetBlend'], d['cap']), ([], 'trilinear-saturation-ramp', 30.0))
        # both blends miss: form (iii) is dropped, (i) always carried, (ii) by its own gain
        d, need = v2.decide(dict(means, tetra=5.50, ramp=5.45, ramp_cap30=5.46), dict(curve, scale=6.8))
        self.assertEqual((need, d['offsetBlend'], d['cap']), ([], None, None))
        self.assertEqual(d['forms']['lut-v2-offsets']['carried'], False)
        self.assertEqual(d['forms']['lut-v2-scale']['carried'], False)    # gain 0.029 < 0.076
        self.assertEqual(d['forms']['lut-v2-709']['carried'], True)


if __name__ == '__main__':
    unittest.main()
