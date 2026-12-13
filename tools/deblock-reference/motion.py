"""Round 4: the temporal deblock (temporal.py) with motion handling, a scene-cut reset and a gradual warm-up.

Round 3 left two weak points: on a 3 px/frame pan flicker measured +5.9% (over the 5% limit), and after a cut or a
seek it needs about 4 frames and then switches from the single-frame path to the temporal one in one frame, which
shows as one flicker spike the size of the whole correction. On moving pictures that a real encoder codes with
skipped inter blocks, whose staircase moves with the picture instead of sitting on the block grid, round 3 also
measures +16% to +20% (synthetic.make_sequence, codec 'inter'). Per frame this file adds:

1. Motion candidates. A global integer translation from the running average A (where the previous pictures were)
   to the frame, from row and column profiles (their gradients, so a fade or drift does not move the match;
   shifts up to max_shift px), and one translation per 64x64 tile the same way within +-tile_reach px (a zoom or
   a local move). Each is kept only when it matches clearly better than no motion; flat tiles give none.
2. Per-cell predictor choice. Each 8x8 cell compares the frame with A in place (intra-coded blocks: the staircase
   stays on the block grid) and with A moved by each candidate (skipped inter blocks), and takes the one with the
   smallest mean |difference| (pattern and level), A in place unless another is clearly better. The cell's state
   (noise estimate, noise left in A, frames since reset) comes from the same place. A cell whose pattern none of
   them explains (mean |pattern change| above reset_detail) is reset, as in round 3; so is one moved in from
   outside the frame.
3. Correction measured from the rounded average. Round 3 moves each pixel by W x (smooth - the cell's plane). A
   staircase step inside a cell (any skipped inter block in a pan) is not in the plane, so a +-0.5-code saw stays
   and moves with the picture. A decoded picture without grain is whole codes, so where A has settled within
   round_sure of a whole code the correction is measured from round(A) (fading to the plane at round_unsure):
   the staircase comes out wherever its steps are, and the frame's own grain stays.
4. Smooth value held over time. The filter's smooth value S is mixed with last frame's at that pixel:
   S~ = S + w hold_k (S~prev - S - mean), mean being the frame-wide mean of that difference (fades and drift pass
   at once); w is last frame's filter weight there times a ramp from 1 to 0 as |difference| goes from
   (1 - hold_soft) hold_band to hold_band, so near a moving edge or something new S is taken as it is, and the
   hold never switches hard (a hard switch put 0.31-code steps into clean skies). Group means
   jitter by a few hundredths of a code as the staircase changes under motion; this holds them. Clean pictures
   (the round 2 path) get it too.
5. Scene cut. When more than cut_share of the cells reset or change level by more than cut_level codes in one
   frame, A, the hold and every cell restart from the frame; the frame-wide grain estimate carries over. At a
   seek (or the first frame) the first frame-to-frame noise sample replaces the estimate instead of being averaged
   with 0 (round 3's 1/8 weight kept the first three frames of a grainy shot on the single-frame path).
6. Warm-up. A cell averages with weight max(alpha, 1 / frames since its reset), so the noise left in A falls as
   1/n (0.5, 0.33, 0.25 after 2-4 frames; the plain running average: 0.78, 0.61, 0.49), and the temporal
   correction fades in linearly over fade_frames frames after the cell's reset (interpolated between cell
   centres), so a new shot or a reset cell reaches the full correction without a one-frame switch.

Pictures without grain still take the round 2 filter (gradient gate on the frame), with step 4.

GPU cost: see RESULTS.md, round 4.
"""
import numpy as np

import deblock_reference as ref
from metrics import box_mean as metrics_box
from temporal import CELL, TemporalDeblock, cell_grid, cell_means, expand


def smooth_parts(y, variant='128', gate='gradient', allowance=None, mean_slack=None, range_codes=1.0):
    """The filter's smooth value S and weight W (= 1 - prod(1 - w_L)), so deblock(y) = y + W (S - y) before the
    clamp. S is y where W = 0."""
    c = np.asarray(y, dtype=np.float64)
    levels = ref.pyramid(c, allowance, mean_slack)
    cap = {'64': 64, '128': 128}[variant]
    result = c.copy()
    remaining = np.ones_like(c)
    for level in ref.LEVELS:
        if level > cap:
            break
        value, weight = ref.level_value_and_weight(levels[level], c.shape, level, range_codes, gate)
        result = result + weight * (value - result)
        remaining = remaining * (1.0 - weight)
    w = 1.0 - remaining
    s = np.where(w > 0, (result - remaining * c) / np.maximum(w, 1e-12), c)
    return s, w


def fetch(a, vy, vx):
    """a moved by a per-pixel integer displacement field: out[p] = a[p - v(p)], NaN where p - v(p) is outside."""
    h, w = a.shape
    yy = np.arange(h)[:, None] - vy
    xx = np.arange(w)[None, :] - vx
    inside = (yy >= 0) & (yy < h) & (xx >= 0) & (xx < w)
    return np.where(inside, a[np.clip(yy, 0, h - 1), np.clip(xx, 0, w - 1)], np.nan)


def _match(p, q_ext, reach, min_gain):
    """Shift s in [-reach, reach] minimising mean |p'[i] - q'[i - s]|, where q_ext holds q from reach before p's
    first position to reach after its last (positions outside the frame are NaN). 0 unless clearly better."""
    dp = np.diff(p)
    dq = np.diff(q_ext)
    n = dp.size
    costs = {}
    for s in range(-reach, reach + 1):
        b = dq[reach - s:reach - s + n]
        ok = ~np.isnan(b)
        if ok.sum() < n * 3 // 4:
            continue
        costs[s] = float(np.abs(dp[ok] - b[ok]).mean())
    if 0 not in costs:
        return 0
    best = min(costs, key=costs.get)
    return best if costs[best] < (1.0 - min_gain) * costs[0] else 0   # a tie (flat tile) is no motion


def tile_motion(frame, average, tile=64, reach=8, min_gain=0.2):
    """Per tile x tile block: integer (dy, dx) from the average to the frame, from the tile's row and column
    profiles matched against the average's over the tile widened by reach (a zoom or a local move, where one
    translation for the frame does not fit). Flat tiles give (0, 0). Returns per-pixel fields (vy, vx)."""
    h, w = frame.shape
    vy = np.zeros((h, w), dtype=np.int64)
    vx = np.zeros((h, w), dtype=np.int64)
    pad = np.full((h + 2 * reach, w + 2 * reach), np.nan)
    pad[reach:reach + h, reach:reach + w] = average
    for y0 in range(0, h, tile):
        for x0 in range(0, w, tile):
            y1, x1 = min(y0 + tile, h), min(x0 + tile, w)
            f = frame[y0:y1, x0:x1]
            cols = _match(f.mean(axis=0), pad[reach + y0:reach + y1, x0:x1 + 2 * reach].mean(axis=0), reach,
                          min_gain)
            rows = _match(f.mean(axis=1), pad[y0:y1 + 2 * reach, reach + x0:reach + x1].mean(axis=1), reach,
                          min_gain)
            vy[y0:y1, x0:x1] = rows
            vx[y0:y1, x0:x1] = cols
    return vy, vx


def _profile_shift(p, q, max_shift, min_gain):
    """Integer s minimising mean |p'[i] - q'[i - s]| over the overlap (p' the gradient of p), or 0 when no shift
    beats s = 0 by min_gain (relative)."""
    dp, dq = np.diff(p), np.diff(q)
    n = dp.size
    best, best_cost, zero_cost = 0, np.inf, None
    for s in range(-max_shift, max_shift + 1):
        if n - abs(s) < n // 2:
            continue
        a = dp[max(s, 0):n + min(s, 0)]
        b = dq[max(-s, 0):n - max(s, 0)]
        cost = float(np.abs(a - b).mean())
        if s == 0:
            zero_cost = cost
        if cost < best_cost:
            best, best_cost = s, cost
    if zero_cost is None or best_cost >= (1.0 - min_gain) * zero_cost:   # '>=': a tie (flat profile) is no motion
        return 0
    return best


def global_motion_px(frame, average, max_shift=64, min_gain=0.2):
    """Global translation (dy, dx) in px from the previous picture (as it sits in the average) to the frame, from
    the row and column profiles (1-px steps); (0, 0) unless a shift matches clearly better than none. Profiles are
    two reductions of the frame (GPU: one pass writing H + W sums), the search is (2 max_shift + 1) x (H + W)
    absolute differences."""
    rows = _profile_shift(frame.mean(axis=1), average.mean(axis=1), max_shift, min_gain)
    cols = _profile_shift(frame.mean(axis=0), average.mean(axis=0), max_shift, min_gain)
    return rows, cols


class MotionDeblock(TemporalDeblock):
    """TemporalDeblock with the round 4 additions (module docstring). Defaults are the round 4 pick. Options kept
    for the study: motion (False: A in place only), tile (0: no tile candidates), base ('plane': round 3's),
    hold_k (0: no hold), hold_follows (take S~prev from the chosen predictor's place), fade_in (False: no fade;
    'base': no fade, the base moves from the plane to round(A) as the cell settles), fade_frames (0: fade by the
    noise left in A instead of linearly), cut_share (None: no cut test), cut_mode ('follow': at a cut only the hold
    restarts), cut_keeps_noise, start_noise ('spread': first-frame noise from the frame's cell spread)."""

    def __init__(self, motion=True, max_shift=64, cut_share=0.5, cumulative=True, fade_in=True, hold_k=0.875,
                 hold_band=0.6, hold_soft=0.75, choice_margin=0.9, choice_offset=0.02, base='round', round_sure=0.2,
                 round_unsure=0.35, tile=64, tile_reach=8, hold_follows=False, cut_level=2.0, cut_mode='restart',
                 cut_keeps_noise=True, fade_frames=8, start_noise='zero', cut_test='cells', gain_range=(0.0, 4.0),
                 hist_threshold=0.06, cut_confirm=0, warm_correction=None, **kw):
        self.start_noise = start_noise
        super().__init__(**kw)
        # Scene-cut study options (scene_cut_study.py); the defaults keep round 4 exactly.
        self.cut_test = cut_test              # 'cells' | 'affine' | 'hist' | 'cells+hist' | 'affine+hist'
        self.gain_range = gain_range          # 'affine': allowed frame-wide gain from the average to the frame
        self.hist_threshold = hist_threshold  # 'hist': distance between normalised luma distributions that counts as a cut
        self.cut_confirm = cut_confirm        # > 0: a cut is undone when one of the next n frames matches the
        self._pending = None                  #     picture from before it again (a flash, lightning)
        self._prev_hist = None
        self.cut_stats = []                   # per frame: (changed share, histogram distance) as tested
        self.warm_correction = warm_correction  # 'average' (_warm) or 'spatial' (_spatial_seed); None: fade from 0
        self._prev_correction = None
        self.cancelled = []                   # cuts undone by cut_confirm
        self.cut_level = cut_level
        self.cut_mode = cut_mode
        self.cut_keeps_noise = cut_keeps_noise
        self.fade_frames = fade_frames
        self.tile = tile
        self.tile_reach = tile_reach
        self.hold_follows = hold_follows
        self.base_mode = base
        self.round_sure = round_sure
        self.round_unsure = round_unsure
        self.choice_margin = choice_margin
        self.choice_offset = choice_offset
        self.motion = motion
        self.max_shift = max_shift
        self.cut_share = cut_share
        self.cumulative = cumulative
        self.fade_in = fade_in
        self.hold_k = hold_k
        self.hold_band = hold_band
        self.hold_soft = hold_soft
        self.count = None
        self.held = None          # S~ of the last frame (NaN where it had no weight)
        self.held_w = None
        self.vectors = []
        self.cuts = []
        self.moved_share = []

    # -- state ----------------------------------------------------------------------------------------------------
    def _restart(self, y, keep_noise=False):
        self.average = y.copy()
        grid = cell_grid(y).shape
        self.variance = np.ones(grid)
        self.count = np.ones(grid)
        self.held = None
        if keep_noise and self.noise is not None and self.noise.shape == grid:
            # A cut within a film: the grain is the same, so the frame-wide estimate carries over.
            self.noise = np.full(grid, float(np.median(self.noise)))
            self.noise_count = np.ones(grid)
            return
        self.noise_count = np.zeros(grid)
        if self.start_noise == 'spread':
            # No frame-to-frame sample yet: the median cell's spread in the frame itself (grain inside DC-coded
            # cells; 0 on clean pictures, where most flat cells hold one code). The next frame's sample replaces it.
            spread = np.sqrt(np.maximum(cell_grid(y * y) - cell_grid(y) ** 2, 0.0))
            self.noise = np.full(grid, float(np.median(spread)))
            self.noise_count = np.where(self.noise > 0, 0.5, 0.0)
            return
        # No frame-to-frame sample yet: the frame takes the round 2 path, and the next frame's sample replaces 0.
        self.noise = np.zeros(grid)

    def _update(self, y):
        """Round 3's update with the predictor chosen per cell. Returns the per-pixel predictor index (0: in place,
        1: moved by v) or None after a restart."""
        a = self.average
        grid = self.variance.shape
        h, w = y.shape
        zero = np.zeros((h, w), dtype=np.int64)
        candidates = [(zero, zero)]
        if self.motion:
            v = global_motion_px(y, a, self.max_shift)
            self.vectors.append(v)
            if v != (0, 0):
                candidates.append((zero + v[0], zero + v[1]))
            if self.tile:
                ty, tx = tile_motion(y, a, self.tile, self.tile_reach)
                if (ty != 0).any() or (tx != 0).any():
                    candidates.append((ty, tx))
        else:
            self.vectors.append((0, 0))
        best = None
        for i, v in enumerate(candidates):
            av = fetch(a, *v) if i else a
            outside = np.isnan(av)
            av = np.where(outside, y, av)
            d = y - av
            mean_d = cell_means(d)
            change = cell_means(np.abs(d - mean_d))
            change = np.where(cell_means(outside.astype(np.float64)) > 0, np.inf, change)
            # The choice weighs the whole difference (pattern and level): on flat cells both predictors explain the
            # pattern, and choosing by the pattern alone picked one at random, so neighbouring cells could carry the
            # staircase from two places. Ties go to the predictor in place.
            score = cell_means(np.abs(d))
            score = np.where(np.isinf(change), np.inf, score)
            if best is None:
                best = dict(i=np.zeros(y.shape, dtype=np.int8), av=av, d=d, mean_d=mean_d, change=change,
                            score=score)
            else:
                take = score < self.choice_margin * best['score'] - self.choice_offset
                best['i'] = np.where(take, i, best['i']).astype(np.int8)
                for key, val in (('av', av), ('d', d), ('mean_d', mean_d), ('change', change), ('score', score)):
                    best[key] = np.where(take, val, best[key])
        pick = cell_grid(best['i'].astype(np.float64)).round().astype(np.int64)
        self.moved_share.append(float((pick > 0).mean()))
        reset = best['change'] > self.reset_detail
        reset_cells = cell_grid(reset.astype(np.float64)) > 0
        if self.cut_share is not None and self._is_cut(y, best, reset_cells):
            self.cuts.append(len(self.reset_share))
            self.reset_share.append(1.0)
            if self.cut_mode == 'restart':
                self._restart(y, keep_noise=self.cut_keeps_noise)
                return None
            self.held = None

        # Cell state from where the chosen predictor took the cell (its vector rounded to whole cells).
        cy, cx = np.mgrid[0:grid[0], 0:grid[1]]
        sy, sx = cy.copy(), cx.copy()
        for i, (vy, vx) in enumerate(candidates[1:], start=1):
            sel = pick == i
            vyc = np.rint(vy[::CELL, ::CELL][:grid[0], :grid[1]] / CELL).astype(np.int64)
            vxc = np.rint(vx[::CELL, ::CELL][:grid[0], :grid[1]] / CELL).astype(np.int64)
            sy = np.where(sel, cy - vyc, sy)
            sx = np.where(sel, cx - vxc, sx)
        outside_cells = (sy < 0) | (sy >= grid[0]) | (sx < 0) | (sx >= grid[1])
        sy, sx = np.clip(sy, 0, grid[0] - 1), np.clip(sx, 0, grid[1] - 1)

        def state(arr, fill):
            return np.where(outside_cells, fill, arr[sy, sx])

        variance = state(self.variance, 1.0)
        noise = state(self.noise, np.nan)
        noise = np.where(np.isnan(noise), np.nanmedian(self.noise), noise)
        count = state(self.count, 0.0)
        noise_count = state(self.noise_count, 0.0)
        alpha_c = np.maximum(self.alpha, 1.0 / (count + 1.0)) if self.cumulative else np.full(grid, self.alpha)
        alpha_p = expand(alpha_c, y.shape)
        av, d, mean_d = best['av'], best['d'], best['mean_d']
        detail = d - mean_d
        band = expand(self.deadband + 3.0 * noise / CELL, y.shape)
        inside = np.clip(mean_d, -band, band)
        self.average = np.where(reset, y, av + (mean_d - inside) + alpha_p * (inside + detail))
        sd = np.sqrt(np.maximum(cell_grid(d * d) - cell_grid(mean_d) ** 2, 0.0))
        frame_noise = sd / np.sqrt(1.0 + variance)
        self.variance = np.where(reset_cells, 1.0, (1 - alpha_c) ** 2 * variance + alpha_c ** 2)
        # Noise: averaged like the picture; its first frame-to-frame sample replaces the spread estimate.
        w_noise = (np.maximum(self.alpha, 1.0 / (np.floor(noise_count) + 1.0)) if self.cumulative
                   else np.full(grid, self.alpha))
        self.noise = np.sqrt(np.where(reset_cells, noise ** 2, (1 - w_noise) * noise ** 2 + w_noise * frame_noise ** 2))
        self.noise_count = np.where(reset_cells, noise_count, np.floor(noise_count) + 1)
        self.count = np.where(reset_cells, 1.0, count + 1.0)
        self.reset_share.append(float(reset.mean()))
        self._candidates = candidates
        return best['i']

    # -- scene-cut test -------------------------------------------------------------------------------------------
    def _changed_share(self, y, best, reset_cells):
        """Share of cells whose pattern reset or whose level moved by more than cut_level codes. 'affine' first
        explains the frame by a frame-wide gain and offset of the chosen prediction (a fade, a flash, an exposure
        change), fitted on the cell means with the worst fifth of the cells left out, and tests what is left."""
        if not self.cut_test.startswith('affine'):
            return float((reset_cells | (np.abs(cell_grid(best['mean_d'])) > self.cut_level)).mean())
        av = best['av']
        my, ma = cell_grid(y).ravel(), cell_grid(av).ravel()
        use = (my > 1) & (my < 254)                 # leave clipped cells out of the fit
        if use.sum() < 16:
            use = np.ones_like(use)
        g, o = 1.0, 0.0
        for _ in range(2):
            x, z = ma[use], my[use]
            vx = x.var()
            g = float(np.clip(((x - x.mean()) * (z - z.mean())).mean() / vx, *self.gain_range)) if vx > 1e-9 else 1.0
            o = float((z - g * x).mean())
            r = np.abs(my - (g * ma + o))
            use = use & (r <= np.quantile(r[use], 0.8))
        d = y - (g * av + o)
        mean_d = cell_means(d)
        change = cell_grid(np.abs(d - mean_d))
        changed = (change > self.reset_detail) | (np.abs(cell_grid(mean_d)) > self.cut_level)
        self._gain = (g, o)
        return float(changed.mean())

    @staticmethod
    def _histogram(y):
        """The frame's luma distribution after removing its mean and std (a fade or an exposure change moves the
        mean and scales the spread, a cut changes the shape), as its 1st...99th percentiles. The distance between
        two frames is the mean |difference| of these (the earth mover's distance in std units); binned histograms
        of whole codes jump between bins when the picture brightens by a fraction of a code."""
        z = (y - y.mean()) / max(float(y.std()), 0.5)
        return np.quantile(z, np.linspace(0.01, 0.99, 99))

    def _is_cut(self, y, best, reset_cells):
        share = self._changed_share(y, best, reset_cells) if self.cut_test != 'hist' else None
        dist = None
        if 'hist' in self.cut_test:
            h = self._histogram(y)
            dist = float(np.abs(h - self._prev_hist).mean()) if self._prev_hist is not None else 1.0
        self.cut_stats.append((share, dist))
        if self.cut_test == 'hist':
            return dist > self.hist_threshold
        if dist is not None:
            return share > self.cut_share and dist > self.hist_threshold
        return share > self.cut_share

    # -- two-frame confirmation -------------------------------------------------------------------------------------
    _STATE = ('average', 'variance', 'noise', 'noise_count', 'count', 'held', 'held_w', '_prev_correction')
    _LOGS = ('vectors', 'moved_share', 'reset_share', 'cuts', 'cut_stats')

    def _snapshot(self):
        return {k: (None if getattr(self, k) is None else np.copy(getattr(self, k))) for k in self._STATE}

    def _confirm(self, y):
        """cut_confirm: while a recent cut is unconfirmed, test the frame against the state from before it. When the
        frame matches that picture again (no cut against it), the cut was a flash: go back to that state and update
        it with this frame. Returns the per-pixel pick when it did so, else None. Costs one more state copy (the
        average, the cell state and the hold) and one more cut test per frame while a cut is pending."""
        snapshot, first_cut, left = self._pending
        current = self._snapshot()
        logs = {k: len(getattr(self, k)) for k in self._LOGS}
        for k, v in snapshot.items():
            setattr(self, k, None if v is None else np.copy(v))
        pick = self._update(y)
        if pick is not None and len(self.cuts) == logs['cuts']:
            # The frame continues the picture from before the cut: undo the cuts since then (logs keep this frame).
            undone = [c for c in self.cuts if c >= first_cut]
            self.cancelled.extend(undone)
            self.cuts = [c for c in self.cuts if c < first_cut]
            self._pending = None
            return pick
        for k in self._LOGS:
            del getattr(self, k)[logs[k]:]
        for k, v in current.items():
            setattr(self, k, v)
        self._pending = (snapshot, first_cut, left - 1) if left > 1 else None
        return None

    # -- output ---------------------------------------------------------------------------------------------------
    def _hold(self, s, w, pick):
        """Step 4: mix S with last frame's held value S~prev at the same pixel (or, with hold_follows, where the
        cell's chosen predictor took it from); returns S~. The mix weight is hold_k, scaled down to 0 as
        |S~prev - S - mean| goes from (1 - hold_soft) * hold_band to hold_band and by last frame's weight W there, so it is
        continuous and adds no step of its own (a hard on/off at hold_band put 0.31-code steps into clean skies)."""
        if self.hold_k <= 0:
            return s
        held = s
        if self.held is not None and pick is not None:
            prev, prev_w = self.held, self.held_w
            for i, v in enumerate(self._candidates[1:], start=1):
                if self.hold_follows:
                    prev = np.where(pick == i, fetch(self.held, *v), prev)
                    prev_w = np.where(pick == i, fetch(self.held_w, *v), prev_w)
            ok = (w > 0) & ~np.isnan(prev) & (prev_w > 0)
            if ok.any():
                diff = np.where(ok, prev - s, 0.0)
                diff = diff - diff[ok].mean()
                lo = (1.0 - self.hold_soft) * self.hold_band
                weight = np.clip((self.hold_band - np.abs(diff)) / (self.hold_band - lo), 0.0, 1.0)
                weight = self.hold_k * weight * np.where(ok, prev_w, 0.0)
                held = s + weight * diff
        self.held = np.where(w > 0, held, np.nan)
        self.held_w = w
        return held

    def base(self, a, settled=1.0):
        """What the correction is measured from (round 3: the cell's plane). 'round': the average rounded to whole
        codes where it sits clearly on one (within round_sure of it, fading to the plane at round_unsure). A decoded
        picture without grain is whole codes, so where the average has settled this is that picture, staircase
        steps inside a cell included (a skipped inter block carries its steps off the block grid, where a plane
        through the cell leaves a +-0.5-code saw that moves with the picture)."""
        plane = ref.cell_plane(a)
        if self.base_mode == 'plane':
            return plane
        r = np.rint(a)
        e = np.abs(a - r)
        q = np.clip((self.round_unsure - e) / (self.round_unsure - self.round_sure), 0.0, 1.0)
        return plane + settled * q * (r - plane)

    def confidence(self, shape):
        """Per-pixel fade-in of the temporal correction (step 4), bilinear between cell centres."""
        if self.fade_frames:
            c = np.clip((self.count - 1.0) / self.fade_frames, 0.0, 1.0)
        else:
            steady = self.alpha / (2.0 - self.alpha)
            c = np.clip((1.0 - self.variance) / (1.0 - steady), 0.0, 1.0)
        return self._bilinear(c, shape)

    def _bilinear(self, c, shape):
        """Cell-grid values to pixels, bilinear between cell centres."""
        h, w = shape
        ny, nx = c.shape
        ty = np.clip((np.arange(h) + 0.5) / CELL - 0.5, 0, ny - 1)
        tx = np.clip((np.arange(w) + 0.5) / CELL - 0.5, 0, nx - 1)
        y0, x0 = np.floor(ty).astype(int), np.floor(tx).astype(int)
        y1, x1 = np.minimum(y0 + 1, ny - 1), np.minimum(x0 + 1, nx - 1)
        fy, fx = (ty - y0)[:, None], (tx - x0)[None, :]
        return ((c[y0][:, x0] * (1 - fx) + c[y0][:, x1] * fx) * (1 - fy)
                + (c[y1][:, x0] * (1 - fx) + c[y1][:, x1] * fx) * fy)

    def __call__(self, y, cut=False):
        y = np.asarray(y, dtype=np.float64)
        pick = None
        if self.average is None or cut or self.average.shape != y.shape:
            if self.average is not None:
                self.cuts.append(len(self.reset_share))
            self.reset_share.append(1.0)
            self.vectors.append((0, 0))
            self.moved_share.append(0.0)
            self._restart(y)
        else:
            pick = None
            if self.cut_confirm and self._pending is not None:
                pick = self._confirm(y)
            if pick is None:
                before = (self._snapshot(), len(self.cuts)) if self.cut_confirm else None
                pick = self._update(y)
                if before is not None and len(self.cuts) > before[1] and self._pending is None:
                    self._pending = (before[0], self.cuts[-1], self.cut_confirm)
        if self.cut_test != 'cells':
            self._prev_hist = self._histogram(y)
        clamp = self.kw['clamp_codes']
        if float(np.median(self.noise)) < self.grain_on or self.noise_count.max() == 0:
            # No grain (or no frame-to-frame estimate yet): the round 2 filter on the frame, with S held.
            self.single_frames += 1
            s, w = smooth_parts(y, self.kw['variant'], 'gradient', range_codes=self.kw['range_codes'])
            s = self._hold(s, w, pick)
            self._prev_correction = None
            return np.clip(y + w * (s - y), y - clamp, y + clamp)
        allowance = self.allowance_k * self.noise * np.sqrt(self.variance)
        mean_noise = self.noise / CELL * np.sqrt(self.variance)
        slack = self.slack_k * mean_noise + self.deadband + 3.0 * self.noise / CELL
        s, w = smooth_parts(self.average, self.kw['variant'], 'cells', allowance, slack, self.kw['range_codes'])
        s = self._hold(s, w, pick)
        if self.fade_in == 'base':
            # No fade: the correction is whole from the first frame; what it is measured from moves from the
            # cell's plane (round 3, keeps the frame's grain while the average is still noisy) to the rounded
            # average as the cell settles.
            correction = w * (s - self.base(self.average, self.confidence(y.shape)))
        elif self.warm_correction == 'average':
            correction = self._warm(w * (s - self.base(self.average)), pick)
        elif self.warm_correction == 'spatial':
            r = self.confidence(y.shape)
            correction = w * (s - self.base(self.average))
            if (r < 1).any():
                correction = r * correction + (1.0 - r) * self._spatial_seed()
        else:
            correction = w * (s - self.base(self.average))
            if self.fade_in:
                correction = correction * self.confidence(y.shape)
        return y + np.clip(correction, -clamp, clamp)

    def _spatial_seed(self, box=5):
        """warm_correction 'spatial' (study option, in place of fading in from 0): while a cell warms up, the
        correction it fades from is measured on the average box-filtered box x box (one frame right after a cut;
        the box takes the grain std down by ~box, so the cells gate with the allowance and the mean slack divided by
        box finds the staircase on that one frame), against the filtered cell's plane. The temporal correction
        then takes over linearly over fade_frames as before. So the correction is mostly there on the cut frame,
        where the picture changes anyway, and the frames after it only move from this estimate to the averaged
        one. GPU: one box filter and one more pyramid pass while any cell is warming up (after a cut, a seek or
        a cell reset), on the frame or only on the warming tiles."""
        a = metrics_box(self.average, box)
        allowance = self.allowance_k * self.noise * np.sqrt(self.variance) / box
        slack = self.slack_k * self.noise / CELL * np.sqrt(self.variance) / box + self.deadband
        s2, w2 = smooth_parts(a, self.kw['variant'], 'cells', allowance, slack, self.kw['range_codes'])
        return w2 * (s2 - ref.cell_plane(a))

    def _warm(self, new, pick):
        """warm_correction 'average' (study option, in place of the fade): after a cell's reset its correction is
        whole from the first frame, measured on that frame alone (the cell gate with the carried-over grain
        estimate), and the correction itself is averaged over the frames since the reset, weight
        max(1 / n, (n - 1) / fade_frames) for the n-th frame, so it settles towards the averaged picture's
        correction without first growing from 0; from n = fade_frames + 1 on it is the plain correction (round 4
        settled). A fade has to add the whole correction over the 8 frames after a cut, where the source changes
        little (grain only); this puts most of it on the cut frame, which changes anyway. Last frame's correction
        comes from where the cell's chosen predictor took the cell (like the hold with hold_follows)."""
        n = self.count
        k = self._bilinear(np.maximum(1.0 / n, np.clip((n - 1.0) / self.fade_frames, 0.0, 1.0)), new.shape)
        prev = self._prev_correction
        if prev is not None and pick is not None and prev.shape == new.shape:
            for i, v in enumerate(self._candidates[1:], start=1):
                prev = np.where(pick == i, fetch(self._prev_correction, *v), prev)
            prev = np.where(np.isnan(prev), new, prev)
            out = prev + k * (new - prev)
        else:
            out = new
        self._prev_correction = out
        return out
