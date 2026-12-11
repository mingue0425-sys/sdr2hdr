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
VARIANTS = ('block', '64', '128')


def cell_stats(y):
    """Level-8 statistics: dict of mean, min, max, count arrays of shape (ceil(H/8), ceil(W/8))."""
    y = np.asarray(y, dtype=np.float64)
    h, w = y.shape
    hc, wc = -(-h // 8), -(-w // 8)
    pad = np.full((hc * 8, wc * 8), np.nan)
    pad[:h, :w] = y
    blocks = pad.reshape(hc, 8, wc, 8)
    real = ~np.isnan(blocks)
    count = real.sum(axis=(1, 3)).astype(np.float64)
    total = np.where(real, blocks, 0.0).sum(axis=(1, 3))
    return {
        'mean': total / count,
        'min': np.where(real, blocks, np.inf).min(axis=(1, 3)),
        'max': np.where(real, blocks, -np.inf).max(axis=(1, 3)),
        'count': count,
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
    return {
        'mean': weighted.sum(axis=(1, 3)) / total,
        'min': padded(stats['min'], np.inf).min(axis=(1, 3)),
        'max': padded(stats['max'], -np.inf).max(axis=(1, 3)),
        'count': total,
    }


def pyramid(y):
    """{level: stats} for levels 8...128, as the GPU atlas holds them."""
    levels = {8: cell_stats(y)}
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


def level_value_and_weight(stats, shape, level, range_codes):
    """value_L and w_L for every pixel at one level."""
    h, w = shape
    ny, nx = stats['mean'].shape
    gy0, gy1, fy, qy = _axis(h, level, ny)
    gx0, gx1, fx, qx = _axis(w, level, nx)

    # Quad usability on the (ny+1) x (nx+1) quad lattice.
    jy, jx = np.arange(ny + 1), np.arange(nx + 1)
    ay0, ay1 = np.clip(jy - 1, 0, ny - 1), np.clip(jy, 0, ny - 1)
    ax0, ax1 = np.clip(jx - 1, 0, nx - 1), np.clip(jx, 0, nx - 1)
    mn, mx = stats['min'], stats['max']
    qmin = np.minimum.reduce([mn[ay0][:, ax0], mn[ay0][:, ax1], mn[ay1][:, ax0], mn[ay1][:, ax1]])
    qmax = np.maximum.reduce([mx[ay0][:, ax0], mx[ay0][:, ax1], mx[ay1][:, ax0], mx[ay1][:, ax1]])
    quad = (qmax - qmin <= range_codes).astype(np.float64)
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


def deblock(y, variant='128', strength=1.0, range_codes=1.0, clamp_codes=1.0, return_weight=False):
    """Deblocked stored luma in code units. strength 0 returns the input unchanged (as float64)."""
    centre = np.asarray(y, dtype=np.float64)
    if strength <= 0:
        return (centre.copy(), np.zeros_like(centre)) if return_weight else centre.copy()
    if variant not in VARIANTS:
        raise ValueError(f'variant must be one of {VARIANTS}')
    levels = pyramid(centre)
    cap = {'block': 32, '64': 64, '128': 128}[variant]
    per_pixel_cap = block_estimate(levels, centre.shape) if variant == 'block' else None
    result = centre.copy()
    acted = np.zeros_like(centre)
    for level in LEVELS:
        if level > cap:
            break
        value, weight = level_value_and_weight(levels[level], centre.shape, level, range_codes)
        if per_pixel_cap is not None:
            weight = np.where(level <= per_pixel_cap, weight, 0.0)
        result = result + weight * (value - result)
        acted = np.maximum(acted, weight)
    clamped = np.clip(result, centre - clamp_codes, centre + clamp_codes)
    out = centre + min(strength, 1.0) * (clamped - centre)
    return (out, acted) if return_weight else out
