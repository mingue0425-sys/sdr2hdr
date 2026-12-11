"""CPU reference of the SDR luma deblock (docs/superpowers/specs/2026-12-12-sdr-luma-deblocking-design.md).

Everything is in 8-bit luma code units: the input is the stored Y plane as integer codes (0...255, any range),
the output is the deblocked stored luma in the same units, before yOffset/yScale.

Steps, as in the design (approach A):
1. 8x8 cell statistics (mean, min, max, pixel count), real pixels only.
2. Aligned groups at 16/32/64/128 px: count-weighted mean, min of mins, max of maxes.
3. Per pixel and level L, the four groups whose centres surround the pixel. The level is usable there when the union
   of their ranges is <= range_codes (T_range). The value is the bilinear interpolation of the four group means.
4. Clamp to centre +- clamp_codes, then mix(centre, value, strength).

Seams (left to the builder by the design). Choosing "the largest usable level" per pixel jumps where the choice
changes. This reference blends instead, so the output is continuous:
- A quad is the cell between four group centres at a level; it is usable when its four groups pass the range test.
- A lattice corner (a group corner) weighs 1 when every quad touching it is usable, else 0.
- Inside a quad, the level's weight w_L is the bilinear interpolation of its four corners, so it falls to 0 across
  one quad towards an unusable quad and is exactly 0 inside one.
- Border quads (outside the outermost group centres) are usable only at level 8, because a larger group's mean
  held flat to the frame edge can sit half a code away from the edge pixels.
- result = centre; for L = 8, 16, ... up to the cap: result = mix(result, value_L, w_L).
  Equivalently top-down with early exit: a pixel whose top level has w = 1 needs no other level (flat sky interior).

Variants: 'block' caps L at the own cell's block estimate (largest of 8/16/32 whose group is constant),
'64' and '128' cap at those levels. The 'block' cap is a per-pixel switch, so that variant can still step where the
estimate changes; the other two are continuous.
"""
import numpy as np

LEVELS = (8, 16, 32, 64, 128)
GATES = ('union', 'gradient', 'robust', 'cells')
# 'robust' gate: largest standard deviation of a flat group, in codes. A half/half one-code step is 0.5, faint
# grain 0.1...0.4, a 2-code edge splitting a group 30/70 is 0.92, the +-2-code texture about 1.2.
ROBUST_STD = 0.5
VARIANTS = ('block', '64', '128')


def cell_stats(y, allowance=None, mean_slack=None):
    """Level-8 statistics: dict of mean, min, max, count arrays of shape (ceil(H/8), ceil(W/8)).

    For the 'cells' gate (round 3) also: cmin/cmax, the range of cell means in the group (here the cell's own mean),
    and excess, the largest cell range in the group minus that cell's noise allowance in codes (allowance: an array
    of the cell grid's shape, or None for 0). The temporal filter sets the allowance from the noise left in its
    running average; a single frame has none. mean_slack (same shape, or None for 0) is how far the cell's mean may
    sit off because of noise; the 'cells' gate widens its mean tests by the largest slack in the quad."""
    y = np.asarray(y, dtype=np.float64)
    h, w = y.shape
    hc, wc = -(-h // 8), -(-w // 8)
    pad = np.full((hc * 8, wc * 8), np.nan)
    pad[:h, :w] = y
    blocks = pad.reshape(hc, 8, wc, 8)
    real = ~np.isnan(blocks)
    count = real.sum(axis=(1, 3)).astype(np.float64)
    total = np.where(real, blocks, 0.0).sum(axis=(1, 3))
    squares = np.where(real, blocks * blocks, 0.0).sum(axis=(1, 3))
    mean = total / count
    mn = np.where(real, blocks, np.inf).min(axis=(1, 3))
    mx = np.where(real, blocks, -np.inf).max(axis=(1, 3))
    return {
        'mean': mean,
        'square': squares / count,
        'min': mn,
        'max': mx,
        'count': count,
        'cmin': mean.copy(),
        'cmax': mean.copy(),
        'excess': (mx - mn) - (0.0 if allowance is None else allowance),
        'slack': np.zeros_like(mean) if mean_slack is None else np.asarray(mean_slack, dtype=np.float64),
    }


def reduce_level(stats):
    """One reduce pass (L -> 2L): count-weighted mean, min of mins, max of maxes, summed counts."""
    h, w = stats['mean'].shape
    h2, w2 = -(-h // 2), -(-w // 2)

    def padded(a, fill):
        out = np.full((h2 * 2, w2 * 2), fill)
        out[:h, :w] = a
        return out.reshape(h2, 2, w2, 2)

    count = padded(stats['count'], 0.0)
    weighted = padded(stats['mean'] * stats['count'], 0.0)
    total = count.sum(axis=(1, 3))
    squares = padded(stats['square'] * stats['count'], 0.0)
    return {
        'mean': weighted.sum(axis=(1, 3)) / total,
        'square': squares.sum(axis=(1, 3)) / total,
        'min': padded(stats['min'], np.inf).min(axis=(1, 3)),
        'max': padded(stats['max'], -np.inf).max(axis=(1, 3)),
        'count': total,
        'cmin': padded(stats['cmin'], np.inf).min(axis=(1, 3)),
        'cmax': padded(stats['cmax'], -np.inf).max(axis=(1, 3)),
        'excess': padded(stats['excess'], -np.inf).max(axis=(1, 3)),
        'slack': padded(stats['slack'], 0.0).max(axis=(1, 3)),
    }


def pyramid(y, allowance=None, mean_slack=None):
    """{level: stats} for levels 8...128, as the GPU atlas holds them."""
    levels = {8: cell_stats(y, allowance, mean_slack)}
    for level in LEVELS[1:]:
        levels[level] = reduce_level(levels[level // 2])
    return levels


def block_estimate(levels, shape):
    """Per-pixel block-size estimate: the largest of 8/16/32 whose aligned group is constant (max - min == 0)."""
    h, w = shape
    yy, xx = np.arange(h)[:, None], np.arange(w)[None, :]
    estimate = np.full(shape, 8, dtype=np.int32)
    for level in (16, 32):
        s = levels[level]
        constant = (s['max'] - s['min'])[yy // level, xx // level] == 0
        estimate = np.where(constant, level, estimate)
    return estimate


def _axis(n_pixels, level, n_groups):
    """Per-axis lookup: lower/upper group index, fraction, and quad index (0...n_groups)."""
    t = (np.arange(n_pixels) + 0.5) / level - 0.5
    i0 = np.floor(t).astype(np.int64)
    frac = t - i0
    return np.clip(i0, 0, n_groups - 1), np.clip(i0 + 1, 0, n_groups - 1), frac, i0 + 1


def level_value_and_weight(stats, shape, level, range_codes, gate='union'):
    """value_L and w_L for every pixel at one level. gate 'union' is the design's test (the four groups' union range
    <= range_codes); 'gradient' accepts a quad whose groups are each flat and whose neighbouring means differ by at
    most range_codes, so a steady slope of several codes still counts (see RESULTS.md, step test)."""
    h, w = shape
    ny, nx = stats['mean'].shape
    gy0, gy1, fy, qy = _axis(h, level, ny)
    gx0, gx1, fx, qx = _axis(w, level, nx)

    # Quad usability on the (ny+1) x (nx+1) quad lattice.
    jy, jx = np.arange(ny + 1), np.arange(nx + 1)
    ay0, ay1 = np.clip(jy - 1, 0, ny - 1), np.clip(jy, 0, ny - 1)
    ax0, ax1 = np.clip(jx - 1, 0, nx - 1), np.clip(jx, 0, nx - 1)
    mn, mx = stats['min'], stats['max']
    if gate == 'union':
        qmin = np.minimum.reduce([mn[ay0][:, ax0], mn[ay0][:, ax1], mn[ay1][:, ax0], mn[ay1][:, ax1]])
        qmax = np.maximum.reduce([mx[ay0][:, ax0], mx[ay0][:, ax1], mx[ay1][:, ax0], mx[ay1][:, ax1]])
        quad = (qmax - qmin <= range_codes).astype(np.float64)
    elif gate == 'gradient':
        span = mx - mn
        me = stats['mean']
        flat = np.maximum.reduce([span[ay0][:, ax0], span[ay0][:, ax1], span[ay1][:, ax0], span[ay1][:, ax1]])
        step = np.maximum.reduce([
            np.abs(me[ay0][:, ax0] - me[ay0][:, ax1]), np.abs(me[ay1][:, ax0] - me[ay1][:, ax1]),
            np.abs(me[ay0][:, ax0] - me[ay1][:, ax0]), np.abs(me[ay0][:, ax1] - me[ay1][:, ax1])])
        quad = ((flat <= range_codes) & (step <= range_codes)).astype(np.float64)
    elif gate == 'robust':
        # Like 'gradient', but a group counts as flat by its standard deviation (<= ROBUST_STD codes) instead of
        # max - min, so a few grain dots do not switch the filter off.
        me = stats['mean']
        sd = np.sqrt(np.maximum(stats['square'] - me * me, 0.0))
        flat = np.maximum.reduce([sd[ay0][:, ax0], sd[ay0][:, ax1], sd[ay1][:, ax0], sd[ay1][:, ax1]])
        step = np.maximum.reduce([
            np.abs(me[ay0][:, ax0] - me[ay0][:, ax1]), np.abs(me[ay1][:, ax0] - me[ay1][:, ax1]),
            np.abs(me[ay0][:, ax0] - me[ay1][:, ax0]), np.abs(me[ay0][:, ax1] - me[ay1][:, ax1])])
        quad = ((flat <= ROBUST_STD) & (step <= range_codes)).astype(np.float64)
    elif gate == 'cells':
        # Round 3, for the temporal filter's running average: a group is flat when every 8x8 cell in it spans at
        # most range_codes beyond its noise allowance and its cell means span at most range_codes. Cell means carry
        # 1/8 of the pixel noise, so the noise left in the average no longer adds up over a 128-px group the way
        # pixel min/max does. Neighbouring means as in 'gradient'. With no allowance it equals 'gradient' at level 8.
        # A DC step of exactly one code sits on the threshold, so noise in the cell means (grain the average
        # follows) widens the mean tests by the quad's largest slack; the pixel test (excess) is not widened.
        me = stats['mean']
        q = lambda a: [a[ay0][:, ax0], a[ay0][:, ax1], a[ay1][:, ax0], a[ay1][:, ax1]]
        excess = np.maximum.reduce(q(stats['excess']))
        crange = np.maximum.reduce(q(stats['cmax'] - stats['cmin']))
        slack = np.maximum.reduce(q(stats['slack']))
        step = np.maximum.reduce([
            np.abs(me[ay0][:, ax0] - me[ay0][:, ax1]), np.abs(me[ay1][:, ax0] - me[ay1][:, ax1]),
            np.abs(me[ay0][:, ax0] - me[ay1][:, ax0]), np.abs(me[ay0][:, ax1] - me[ay1][:, ax1])])
        quad = ((excess <= range_codes) & (crange <= range_codes + slack)
                & (step <= range_codes + slack)).astype(np.float64)
    else:
        raise ValueError("gate must be 'union', 'gradient', 'robust' or 'cells'")
    if level > 8:
        # Border quads lie outside the outermost centres, where the value would be one group's flat mean held to
        # the edge. Above level 8 that mean can be half a code off the edge pixels, so those quads hand over to
        # the lower levels instead (the fade then runs across the next quad inwards).
        quad[0, :] = quad[-1, :] = 0.0
        quad[:, 0] = quad[:, -1] = 0.0

    # Corner weights on the (ny+2) x (nx+2) corner lattice: 1 when every quad touching the corner is usable.
    ky, kx = np.arange(ny + 2), np.arange(nx + 2)
    by0, by1 = np.clip(ky - 1, 0, ny), np.clip(ky, 0, ny)
    bx0, bx1 = np.clip(kx - 1, 0, nx), np.clip(kx, 0, nx)
    corner = np.minimum.reduce([quad[by0][:, bx0], quad[by0][:, bx1], quad[by1][:, bx0], quad[by1][:, bx1]])

    fy2, fx2 = fy[:, None], fx[None, :]
    mean = stats['mean']
    value = ((mean[gy0][:, gx0] * (1 - fx2) + mean[gy0][:, gx1] * fx2) * (1 - fy2)
             + (mean[gy1][:, gx0] * (1 - fx2) + mean[gy1][:, gx1] * fx2) * fy2)
    cy, cx = qy[:, None], qx[None, :]
    weight = ((corner[cy, cx] * (1 - fx2) + corner[cy, cx + 1] * fx2) * (1 - fy2)
              + (corner[cy + 1, cx] * (1 - fx2) + corner[cy + 1, cx + 1] * fx2) * fy2)
    # Exactly 0 inside an unusable quad (its four corners are 0 already; this guards rounding).
    weight = np.where(quad[cy, cx] > 0, weight, 0.0)
    return value, weight


def speckle_offset(y, min_neighbours=5, max_same=1):
    """centre - b for grain dots, else 0. A dot pixel has at most max_same 8-neighbours with its own code (a dot of
    one or two pixels) and at least min_neighbours sharing one code b = centre -+ 1. Both pixels of a two-pixel dot
    see each other, so they usually get the same offset. Frame edges replicate the border pixels."""
    pad = np.pad(y, 1, mode='edge')
    h, w = y.shape
    neighbours = [pad[1 + dy:1 + dy + h, 1 + dx:1 + dx + w]
                  for dy in (-1, 0, 1) for dx in (-1, 0, 1) if (dy, dx) != (0, 0)]
    same = sum((n == y).astype(np.int32) for n in neighbours)
    offset = np.zeros_like(y)
    for delta in (1.0, -1.0):
        count = sum((n == y + delta).astype(np.int32) for n in neighbours)
        offset = np.where((offset == 0) & (same <= max_same) & (count >= min_neighbours), -delta, offset)
    return offset


def cell_plane(y):
    """Least-squares plane a + bx u + by v fitted to each aligned 8x8 cell (u, v centred in the cell; partial cells
    use their real pixels), evaluated per pixel. A DC-coded cell is its flat level; a per-pixel-coded gradient is the
    gradient without its rounding pattern or grain."""
    y = np.asarray(y, dtype=np.float64)
    h, w = y.shape
    hc, wc = -(-h // 8), -(-w // 8)
    real = np.zeros((hc * 8, wc * 8), dtype=bool)
    real[:h, :w] = True
    pad = np.zeros((hc * 8, wc * 8))
    pad[:h, :w] = y
    v, u = np.mgrid[0:hc * 8, 0:wc * 8]
    u, v = (u % 8).astype(np.float64), (v % 8).astype(np.float64)

    def cells(a):
        return a.reshape(hc, 8, wc, 8)

    r = cells(real.astype(np.float64))
    n = r.sum(axis=(1, 3), keepdims=True)
    uc = cells(u) - (cells(u) * r).sum(axis=(1, 3), keepdims=True) / n
    vc = cells(v) - (cells(v) * r).sum(axis=(1, 3), keepdims=True) / n
    yc = cells(pad)
    mean = (yc * r).sum(axis=(1, 3), keepdims=True) / n
    suu = (uc * uc * r).sum(axis=(1, 3), keepdims=True)
    svv = (vc * vc * r).sum(axis=(1, 3), keepdims=True)
    suv = (uc * vc * r).sum(axis=(1, 3), keepdims=True)
    suy = (uc * (yc - mean) * r).sum(axis=(1, 3), keepdims=True)
    svy = (vc * (yc - mean) * r).sum(axis=(1, 3), keepdims=True)
    det = suu * svv - suv * suv
    ok = det > 1e-9
    bx = np.where(ok, (svv * suy - suv * svy) / np.where(ok, det, 1.0), 0.0)
    by = np.where(ok, (suu * svy - suv * suy) / np.where(ok, det, 1.0), 0.0)
    plane = mean + bx * uc + by * vc
    return plane.reshape(hc * 8, wc * 8)[:h, :w]


def deblock(y, variant='128', strength=1.0, range_codes=1.0, clamp_codes=1.0, return_weight=False,
            keep_grain=False, gate='union', allowance=None, mean_slack=None, base=None):
    """Deblocked stored luma in code units. strength 0 returns the input unchanged (as float64).

    keep_grain: the grain guard. The filter replaces a pixel by a smooth value built from cell means, which also
    wipes film grain and dither inside flat cells. With the guard, a speckle keeps its offset from its surroundings:
    a pixel whose code differs from at least 6 of its 8 neighbours, which all share one other code b, gets
    smooth + (centre - b). That is the grain's own +-1-code dot on top of the deblocked gradient. Everything else
    (DC-only plateaus, block steps, contour lines, which are connected) is deblocked as before. Two adjacent pixels
    with the same code are either both speckles of one dot (same offset) or both not, so the guard adds no step.
    A first try re-added each pixel's offset from its 8x8 cell mean; that put cell-sized steps (up to 0.93 code)
    into per-pixel-coded gradients, where adjacent cells have different means, so it was dropped.
    """
    centre = np.asarray(y, dtype=np.float64)
    if strength <= 0:
        return (centre.copy(), np.zeros_like(centre)) if return_weight else centre.copy()
    if variant not in VARIANTS:
        raise ValueError(f'variant must be one of {VARIANTS}')
    levels = pyramid(centre, allowance, mean_slack)
    cap = {'block': 32, '64': 64, '128': 128}[variant]
    per_pixel_cap = block_estimate(levels, centre.shape) if variant == 'block' else None
    result = centre.copy()
    acted = np.zeros_like(centre)
    remaining = np.ones_like(centre)
    for level in LEVELS:
        if level > cap:
            break
        value, weight = level_value_and_weight(levels[level], centre.shape, level, range_codes, gate)
        if per_pixel_cap is not None:
            weight = np.where(level <= per_pixel_cap, weight, 0.0)
        result = result + weight * (value - result)
        acted = np.maximum(acted, weight)
        remaining = remaining * (1.0 - weight)
    if base is not None:
        # Round 3: move the pixel by the smooth value minus `base` (the cell's plane) instead of minus the pixel
        # itself, so everything finer than the plane (grain, dither, rounding pattern) stays as it was.
        result = result + (1.0 - remaining) * (centre - np.asarray(base, dtype=np.float64))
    if keep_grain:
        # result = (1 - W) centre + W smooth with W = 1 - remaining; the guard makes it
        # (1 - W) centre + W (smooth + offset), which fades out with W like the filter itself.
        result = result + (1.0 - remaining) * speckle_offset(centre)
    clamped = np.clip(result, centre - clamp_codes, centre + clamp_codes)
    out = centre + min(strength, 1.0) * (clamped - centre)
    return (out, acted) if return_weight else out
