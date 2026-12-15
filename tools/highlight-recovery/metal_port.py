"""CPU port of the highlight-recovery Metal draft (float32, numpy).

The Metal code (Sources/HDRCore/Shaders/SDRToHDR.metal: highlightRecovery*
kernels and highlightRecoveryApply) and the Swift encoder
(Sources/HDRCore/HighlightRecoveryEncoder.swift) have not been compiled or run
on a GPU. This file follows them line by line, one function per kernel and the
dispatch order of the encoder, in float32 like the GPU, so that the draft can
be checked against the float64 Python reference (hr_core.recover) without a
Mac. See test_metal_port.py.

What it does not model: linearizeSignal (gamma 2.4 here, as the reference),
the engine's full toneExpand (the reference twin, hr_core.Engine.tone_expand,
is used for `toneExpand`), and everything in transformSignalRGB that the
reference leaves out (area awareness, skin, saturation compensation, gamut
step). Those run unchanged around the new step in the engine.
"""
import numpy as np

F = np.float32
LUMA = np.array([0.2126, 0.7152, 0.0722], dtype=F)

# Twins of the Metal constants (and of hr_core.DEFAULTS).
CLIP_LO, CLIP_HI = F(0.93), F(0.985)
CORE_CHROMA = F(0.35)
MAX_LIFT = F(1.0)
COLOUR_LO, COLOUR_HI, COLOUR_CONF = F(0.15), F(0.50), F(0.05)
RING_PX, GLOW_IN, GLOW_OUT = F(3.0), F(1.5), F(4.5)
SLOPE_CAP = F(0.6)
SIZE_LO, SIZE_HI = F(0.03), F(0.12)
HARD_LO, HARD_HI = F(0.10), F(0.30)
DOME_GAIN = F(1.0)
PULL_SATURATE = F(0.5)
MAX_LEVELS = 13
INT_MAX = np.iinfo(np.int32).max


def smooth_step_safe(e0, e1, v):
    den = np.maximum(F(e1) - F(e0), F(1e-6))
    t = np.clip((v - F(e0)) / den, F(0), F(1)).astype(F)
    return (t * t * (F(3) - F(2) * t)).astype(F)


def dot_luma(rgb):
    return (rgb[..., 0] * LUMA[0] + rgb[..., 1] * LUMA[1] + rgb[..., 2] * LUMA[2]).astype(F)


def linearize(signal):
    """Stand-in for linearizeSignal: gamma 2.4 as the reference."""
    return (np.clip(signal, 0, 1).astype(F) ** F(2.4)).astype(F)


def clip_weights(clamped_signal):
    return smooth_step_safe(CLIP_LO, CLIP_HI, clamped_signal)


def bilinear(source, source_size, target_size):
    """highlightRecoveryBilinear for every texel of a target grid."""
    sh, sw = source_size
    th, tw = target_size
    src = source[:sh, :sw]
    ys = np.clip((np.arange(th, dtype=F) + F(0.5)) * F(sh) / F(th) - F(0.5), F(0), F(sh - 1)).astype(F)
    xs = np.clip((np.arange(tw, dtype=F) + F(0.5)) * F(sw) / F(tw) - F(0.5), F(0), F(sw - 1)).astype(F)
    y0 = np.floor(ys).astype(int); x0 = np.floor(xs).astype(int)
    y1 = np.minimum(y0 + 1, sh - 1); x1 = np.minimum(x0 + 1, sw - 1)
    fy = (ys - y0).astype(F)[:, None, None]; fx = (xs - x0).astype(F)[None, :, None]
    top = src[y0][:, x0] * (F(1) - fx) + src[y0][:, x1] * fx
    bot = src[y1][:, x0] * (F(1) - fx) + src[y1][:, x1] * fx
    return (top * (F(1) - fy) + bot * fy).astype(F)


# --------------------------------------------------------------------------
# Kernels (one function per Metal kernel)
# --------------------------------------------------------------------------

def k_coverage(signal, scale, map_size, max_pool=True):
    """highlightRecoveryCoverageBGRA: mean linear RGB, c_any, c_all per cell; with insideMaxPool also the max
    c_all of the cell (cellsB.y), else 0 there."""
    mh, mw = map_size
    s = signal[:mh * scale, :mw * scale].astype(F)
    lin = linearize(s)
    c = clip_weights(np.clip(s, 0, 1))
    c_any = c.max(axis=2); c_all = c.min(axis=2)
    n = F(scale * scale)

    def cell_sum(a):
        # Loop order of the kernel: rows j, then columns i.
        out = np.zeros((mh, mw) + a.shape[2:], F)
        for j in range(scale):
            for i in range(scale):
                out = (out + a[j::scale, i::scale]).astype(F)
        return out
    cells_a = np.concatenate([cell_sum(lin) / n, (cell_sum(c_any) / n)[..., None]], axis=2).astype(F)
    cells_b = np.zeros((mh, mw, 4), F); cells_b[..., 0] = cell_sum(c_all) / n
    if max_pool:
        cells_b[..., 1] = c_all.reshape(mh, scale, mw, scale).max(axis=(1, 3))
    return cells_a, cells_b


def inside_of(cells_b):
    """highlightRecoveryInside: mean c_all > 0.5, or max c_all > 0.99 (0 there when the max pool is off)."""
    return (cells_b[..., 0] > F(0.5)) | (cells_b[..., 1] > F(0.99))


def k_prepare(cells_a, cells_b):
    lin = cells_a[..., :3]
    y = dot_luma(lin)
    q = (lin / np.maximum(y, F(1e-6))[..., None]).astype(F)
    max_c = lin.max(axis=2)
    w = ((F(1) - cells_a[..., 3]) * (F(1) - cells_a[..., 3]) * smooth_step_safe(COLOUR_LO, COLOUR_HI, max_c)).astype(F)
    colour0 = np.concatenate([q * w[..., None], w[..., None]], axis=2).astype(F)
    h, w_ = y.shape
    yy, xx = np.mgrid[0:h, 0:w_]
    inside = inside_of(cells_b)
    seeds = np.empty((h, w_, 4), np.int32)
    seeds[..., 0] = np.where(inside, -1, xx); seeds[..., 1] = np.where(inside, -1, yy)
    seeds[..., 2] = np.where(inside, xx, -1); seeds[..., 3] = np.where(inside, yy, -1)
    return colour0, seeds


def _sq(sx, sy, xx, yy):
    dx = sx.astype(np.int64) - xx; dy = sy.astype(np.int64) - yy
    return dx * dx + dy * dy


def k_jump_flood(src, step):
    """highlightRecoveryJumpFlood. Seeds are stored (x, y) as in the kernel."""
    h, w = src.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    best = src.copy()
    b_in = np.where(best[..., 0] >= 0, _sq(best[..., 0], best[..., 1], xx, yy), INT_MAX)
    b_out = np.where(best[..., 2] >= 0, _sq(best[..., 2], best[..., 3], xx, yy), INT_MAX)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            if dx == 0 and dy == 0:
                continue
            ny = np.clip(yy + dy * step, 0, h - 1); nx = np.clip(xx + dx * step, 0, w - 1)
            cand = src[ny, nx]
            d = np.where(cand[..., 0] >= 0, _sq(cand[..., 0], cand[..., 1], xx, yy), INT_MAX)
            take = (cand[..., 0] >= 0) & (d < b_in)
            b_in = np.where(take, d, b_in); best[..., 0:2] = np.where(take[..., None], cand[..., 0:2], best[..., 0:2])
            d = np.where(cand[..., 2] >= 0, _sq(cand[..., 2], cand[..., 3], xx, yy), INT_MAX)
            take = (cand[..., 2] >= 0) & (d < b_out)
            b_out = np.where(take, d, b_out); best[..., 2:4] = np.where(take[..., None], cand[..., 2:4], best[..., 2:4])
    return best


def k_distance(seeds, cells_b):
    h, w = seeds.shape[:2]
    yy, xx = np.mgrid[0:h, 0:w]
    far = F(max(h, w))
    inside = inside_of(cells_b)
    din = np.minimum(np.sqrt(_sq(seeds[..., 0], seeds[..., 1], xx, yy).astype(F)), far)
    dout = np.minimum(np.sqrt(_sq(seeds[..., 2], seeds[..., 3], xx, yy).astype(F)), far)
    d = np.where(inside, np.where(seeds[..., 0] >= 0, din, far), F(0)).astype(F)
    od = np.where(~inside, np.where(seeds[..., 2] >= 0, dout, far), F(0)).astype(F)
    return np.stack([d, od], axis=2), d.copy()


def _pad_even(a):
    h, w = a.shape[:2]
    return np.pad(a, ((0, h % 2), (0, w % 2)) + ((0, 0),) * (a.ndim - 2))


def k_max_down(src):
    a = _pad_even(src)
    return np.maximum(np.maximum(a[0::2, 0::2], a[1::2, 0::2]), np.maximum(a[0::2, 1::2], a[1::2, 1::2])).astype(F)


def k_push_down(src):
    a = _pad_even(src)
    return (((a[0::2, 0::2] + a[0::2, 1::2]) + a[1::2, 0::2] + a[1::2, 1::2]) / F(4)).astype(F)


def k_ring_glow(cells_a, cells_b, distances):
    lin = cells_a[..., :3]
    L = np.log2(np.maximum(dot_luma(lin), F(1e-4))).astype(F)
    p = np.pad(L, 1, mode='edge')
    gx = ((p[1:-1, 2:] - p[1:-1, :-2]) / F(2)).astype(F)
    gy = ((p[2:, 1:-1] - p[:-2, 1:-1]) / F(2)).astype(F)
    k = np.sqrt(gx * gx + gy * gy).astype(F)
    max_c = lin.max(axis=2)
    inside = inside_of(cells_b)
    od = distances[..., 1]
    ring = ((~inside) & (od > 0) & (od <= RING_PX) & (cells_a[..., 3] < F(0.5))).astype(F)
    glow = ((~inside) & (od > GLOW_IN) & (od <= GLOW_OUT)).astype(F)
    return np.stack([k * ring, ring, max_c * glow, glow], axis=2).astype(F)


def k_pull_up(own, coarse, coarse_size, mode):
    th, tw = own.shape[:2]
    up = bilinear(coarse, coarse_size, (th, tw))
    if mode == 0:
        keep = np.clip(own[..., 3] / PULL_SATURATE, 0, 1).astype(F)[..., None]
        return (own + (F(1) - keep) * up).astype(F)
    ka = np.clip(own[..., 1] / PULL_SATURATE, 0, 1).astype(F)[..., None]
    kb = np.clip(own[..., 3] / PULL_SATURATE, 0, 1).astype(F)[..., None]
    return np.concatenate([own[..., :2] + (F(1) - ka) * up[..., :2], own[..., 2:] + (F(1) - kb) * up[..., 2:]], axis=2).astype(F)


def _level_max3x3(level, cy, cx):
    h, w = level.shape
    cy = np.minimum(cy, h - 1); cx = np.minimum(cx, w - 1)
    v = np.zeros(cy.shape, F)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            v = np.maximum(v, level[np.clip(cy + dy, 0, h - 1), np.clip(cx + dx, 0, w - 1)])
    return v


def k_final_map(colour, slope, distances, max_levels, radius_levels, max_within_level):
    h, w = distances.shape[:2]
    q = (colour[..., :3] / np.maximum(colour[..., 3], F(1e-9))[..., None]).astype(F)
    conf = np.clip(colour[..., 3] / COLOUR_CONF, 0, 1).astype(F)[..., None]
    q = (F(1) + conf * (q - F(1))).astype(F)
    q = (q / np.maximum(dot_luma(q), F(1e-6))[..., None]).astype(F)
    k = slope[..., 0] / np.maximum(slope[..., 1], F(1e-9))
    sw = slope[..., 1]
    glow = slope[..., 2] / np.maximum(slope[..., 3], F(1e-9))
    d = distances[..., 0]
    yy, xx = np.mgrid[0:h, 0:w]
    level = np.clip(np.ceil(np.log2(np.maximum(F(2) * d, F(1)))), 0, radius_levels - 1).astype(int)
    rc = d.copy()
    for L in range(1, radius_levels):
        sel = level == L
        if sel.any():
            rc[sel] = np.maximum(rc[sel], _level_max3x3(max_levels[L], yy[sel] >> L, xx[sel] >> L))
    size_level = min(max_within_level, len(max_levels) - 1)
    rc_size = np.maximum(d, _level_max3x3(max_levels[size_level], yy >> max_within_level, xx >> max_within_level))
    size_w = F(1) - smooth_step_safe(SIZE_LO, SIZE_HI, (rc_size / F(h)).astype(F))
    hard_w = smooth_step_safe(HARD_LO, HARD_HI, glow)
    k_eff = np.minimum(k, SLOPE_CAP)
    dome = (k_eff * d * (F(1) - d / (F(2) * np.maximum(rc, F(1e-6)))) * size_w * hard_w * DOME_GAIN).astype(F)
    dome = np.where((d > 0) & (sw > F(1e-6)), dome, F(0)).astype(F)
    return np.concatenate([q, dome[..., None]], axis=2).astype(F)


# --------------------------------------------------------------------------
# Encoder (HighlightRecoveryEncoder.swift): sizes, levels and dispatch order
# --------------------------------------------------------------------------

def map_scale_for(width):
    """HighlightRecoveryEncoder.mapScale: about 960 cells across."""
    return max(1, width // 960)


def level_sizes(map_size):
    sizes = [map_size]
    while max(sizes[-1]) > 1:
        h, w = sizes[-1]
        sizes.append(((h + 1) // 2, (w + 1) // 2))
    return sizes


def radius_levels(map_size):
    n = 1
    h, w = map_size
    while min(h, w) > 1:
        h, w = (h + 1) // 2, (w + 1) // 2
        n += 1
    return n


def max_within_level(map_height):
    radius = SIZE_HI * F(map_height)
    return max(0, int(np.ceil(np.log2(max(float(radius) / 2, 1.0)))))


def jump_steps(map_size):
    step = 1 << int(np.ceil(np.log2(max(map_size))))
    steps = []
    while step >= 1:
        steps.append(step)
        step //= 2
    return steps


def push_pull(level0, mode):
    pyramid = [level0]
    while max(pyramid[-1].shape[:2]) > 1:
        pyramid.append(k_push_down(pyramid[-1]))
    pulled = pyramid[-1]
    for own in reversed(pyramid[:-1]):
        pulled = k_pull_up(own, pulled, pulled.shape[:2], mode)
    return pulled


def build_map(signal, scale, max_pool=True):
    H, W = signal.shape[:2]
    map_size = (H // scale, W // scale)
    cells_a, cells_b = k_coverage(signal, scale, map_size, max_pool)
    colour0, seeds = k_prepare(cells_a, cells_b)
    for step in jump_steps(map_size):
        seeds = k_jump_flood(seeds, step)
    distances, max0 = k_distance(seeds, cells_b)
    sizes = level_sizes(map_size)
    assert len(sizes) <= MAX_LEVELS
    maxp = [max0]
    for _ in sizes[1:]:
        maxp.append(k_max_down(maxp[-1]))
    slope0 = k_ring_glow(cells_a, cells_b, distances)
    colour = push_pull(colour0, 0)
    slope = push_pull(slope0, 1)
    return k_final_map(colour, slope, distances, maxp, radius_levels(map_size), max_within_level(map_size[0]))


# --------------------------------------------------------------------------
# Main kernel: highlightRecoveryApply inside transformSignalRGB
# --------------------------------------------------------------------------

def tone_expand(y, engine):
    """Stand-in for the engine's toneExpand: the reference twin, in float32."""
    y = np.clip(y, 0, 1).astype(F)
    s0 = F(0.68) - F(0.20) * F(engine.contrast)
    t = smooth_step_safe(s0, F(1), y)
    shoulder = (t * t * (F(3) - F(2) * t)).astype(F)
    return np.minimum(y + F(engine.peak_ratio - 1) * F(engine.strength) * shoulder * y, F(engine.peak_ratio)).astype(F)


def soft_excess(base, stops, peak):
    h = np.log2(np.maximum(F(peak) / np.maximum(base, F(1e-9)), F(1) + F(1e-6))).astype(F)
    return (base * np.exp2(h * (F(1) - np.exp(-np.maximum(stops, F(0)) / h)))).astype(F)


def apply(signal, recovery, engine, strength=1.0):
    """transformSignalRGB up to `expanded = linear * gain`, impact 0, unguided,
    with highlightRecoveryApply; returns the expanded linear BT.709 colour
    (what the reference returns before its 4x-peak clamp)."""
    clamped = np.clip(signal, 0, 1).astype(F)
    linear = linearize(signal)
    luminance = np.maximum(dot_luma(linear), F(0))
    driver_expanded = tone_expand(luminance, engine)
    gain = np.where(luminance > 0, driver_expanded / np.maximum(luminance, F(1e-30)), F(0)).astype(F)
    expanded_lum = driver_expanded.copy()

    c = clip_weights(clamped)
    c_any = c.max(axis=2); c_all = c.min(axis=2)
    active = (c_any > 0) & (luminance > 0)
    q_hat = (recovery[..., :3] / np.maximum(dot_luma(recovery[..., :3]), F(1e-6))[..., None]).astype(F)
    q_core = (F(1) + CORE_CHROMA * (q_hat - F(1))).astype(F)
    q_core = (q_core / np.maximum(dot_luma(q_core), F(1e-6))[..., None]).astype(F)
    q_use = (q_hat + c_all[..., None] * (q_core - q_hat)).astype(F)
    u = F(1) - c
    num = ((u * linear) * q_use).sum(axis=2, dtype=F)
    den = ((u * q_use) * q_use).sum(axis=2, dtype=F)
    y_ls = np.where(den > F(1e-6), num / np.maximum(den, F(1e-9)), F(0)).astype(F)
    y_lb = (c * linear / np.maximum(q_use, F(1e-3))).max(axis=2).astype(F)
    y_rec = np.maximum(np.maximum(y_ls, y_lb), luminance)
    y_rec = np.minimum(y_rec, luminance * np.exp2(MAX_LIFT)).astype(F)
    lift = (np.log2(np.maximum(y_rec, F(1e-9)) / np.maximum(luminance, F(1e-9))) * c_any).astype(F)
    raised = np.maximum(linear, y_rec[..., None] * q_use)
    raised = (linear + c * (raised - linear)).astype(F)
    q_out = (raised / np.maximum(dot_luma(raised), F(1e-9))[..., None]).astype(F)
    y_scene = (luminance * np.exp2(lift + recovery[..., 3] * c_all)).astype(F)
    stops = np.log2(np.maximum(y_scene, F(1))).astype(F)
    y_curve = np.minimum(y_scene, F(1))
    base = tone_expand(luminance, engine)
    rec = np.maximum(tone_expand(y_curve, engine), base)
    out_peak = min(engine.peak_ratio, engine.out_peak)
    result = np.where(stops > 0, soft_excess(rec, stops, out_peak), rec).astype(F)
    factor = (result / np.maximum(base, F(1e-30))).astype(F)
    new_linear = (q_out * luminance[..., None]).astype(F)
    if strength < 1:
        factor = np.exp2(F(strength) * np.log2(np.maximum(factor, F(1e-9)))).astype(F)
        new_linear = (linear + F(strength) * (new_linear - linear)).astype(F)
    active &= base > 0
    gain = np.where(active, gain * factor, gain).astype(F)
    linear = np.where(active[..., None], new_linear, linear).astype(F)
    return (linear * gain[..., None]).astype(F)


def recover(signal, engine, scale=1, strength=1.0, max_pool=True):
    """Map passes, then the main kernel; output clamped like hr_core.recover. max_pool mirrors
    HighlightRecoveryDispatchParameters.insideMaxPool (on unless SDR2HDR_HR_MAXPOOL=0); off is hr_core's mean test,
    on is hr_temporal's inside_pool='max'."""
    H, W = signal.shape[:2]
    m = build_map(signal.astype(F), scale, max_pool)
    recovery = bilinear(m, m.shape[:2], (H, W))
    out = apply(signal.astype(F), recovery, engine, strength)
    return np.minimum(out, F(engine.out_peak * 4)), m
