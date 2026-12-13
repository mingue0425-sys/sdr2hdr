"""Highlight recovery: Python reference prototype (numpy only).

What it models
--------------
The engine maps every SDR pixel on its own (`transformSignalRGB` in
Sources/HDRCore/Shaders/SDRToHDR.metal). A clipped pixel (code 1.0 in every
channel) always lands on the same output value, `toneExpand(1)`, so a clipped
lamp, a sun disc or a specular comes out as a flat plateau, and a pixel with
only some channels clipped keeps the clipped hue (an orange lamp turns yellow
or white, a sky next to the sun turns cyan or white).

This prototype adds two steps on top of a twin of the engine's default tone
curve (`HDRReference.toneExpand`, final branch, `hdr` preset):

1. Channel reconstruction. Per-channel clip weights; the colour (channel
   ratios to luma) of nearby unclipped pixels is spread into clipped areas by
   a push-pull pyramid (normalised convolution). A pixel with some channels
   unclipped gets its luminance from the unclipped channels (least squares)
   and the clipped channels are raised to match the colour; a fully clipped
   pixel takes the lower bound that its colour implies (every true channel is
   at least the clip level), with the colour pulled part of the way to
   neutral and the lift capped.
2. Peak shaping inside fully clipped blobs. Depth d (distance to the blob rim,
   jump flooding, as a GPU would do it), blob radius rc (local maximum of d
   from a max pyramid), and the log-luminance slope k just outside the rim
   (spread inward by the same push-pull). For a Gaussian light clipped at
   radius rc the hidden excess is exactly log2 I(d) = k d (1 - d / (2 rc));
   that profile is used, scaled down for broad blobs (sky, walls) and for
   hard-edged blobs (graphics), and capped.

The recovered excess (stops above the clip) is added on top of the engine's
own output for the clipped pixel and soft-capped into the remaining headroom
below the output peak, so unclipped pixels are untouched and the rim of every
blob is continuous.

Everything here is a reference for measuring the idea on synthetic frames. It
is not wired into the engine and nothing here was run on a GPU.
"""
import numpy as np

BT709_LUMA = np.array([0.2126, 0.7152, 0.0722])


# --------------------------------------------------------------------------
# Small image helpers (each one is a cheap GPU pass)
# --------------------------------------------------------------------------

def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / max(e1 - e0, 1e-12), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def luma(rgb):
    return rgb @ BT709_LUMA


def blur3(a):
    """[1 2 1]/4 separable blur, edge-replicated (2D or HxWxC)."""
    p = np.pad(a, ((1, 1), (1, 1)) + ((0, 0),) * (a.ndim - 2), mode='edge')
    h = (p[:, :-2] + 2 * p[:, 1:-1] + p[:, 2:]) / 4
    return (h[:-2] + 2 * h[1:-1] + h[2:]) / 4


def gaussian_blur(a, sigma):
    """Separable Gaussian, edge-replicated (2D or HxWxC). Used for synthesis
    and for the 'naive dome' baseline."""
    if sigma <= 0:
        return a.copy()
    r = max(1, int(np.ceil(3 * sigma)))
    x = np.arange(-r, r + 1)
    k = np.exp(-x * x / (2 * sigma * sigma))
    k /= k.sum()
    pad = ((r, r), (r, r)) + ((0, 0),) * (a.ndim - 2)
    p = np.pad(a, pad, mode='edge')
    h = sum(k[i] * p[:, i:i + a.shape[1]] for i in range(2 * r + 1))
    return sum(k[i] * h[i:i + a.shape[0]] for i in range(2 * r + 1))


def down2_sum(a):
    """2x2 sum; odd sizes padded by edge replication of weight 0 (zeros)."""
    h, w = a.shape[:2]
    ph, pw = h % 2, w % 2
    if ph or pw:
        a = np.pad(a, ((0, ph), (0, pw)) + ((0, 0),) * (a.ndim - 2))
    return a[0::2, 0::2] + a[1::2, 0::2] + a[0::2, 1::2] + a[1::2, 1::2]


def down2_max(a):
    h, w = a.shape[:2]
    ph, pw = h % 2, w % 2
    if ph or pw:
        a = np.pad(a, ((0, ph), (0, pw)) + ((0, 0),) * (a.ndim - 2))
    return np.maximum(np.maximum(a[0::2, 0::2], a[1::2, 0::2]), np.maximum(a[0::2, 1::2], a[1::2, 1::2]))


def up_bilinear(a, shape):
    """Bilinear upsample (pixel centres aligned), like a GPU linear sampler."""
    h, w = a.shape[:2]
    H, W = shape
    ys = np.clip((np.arange(H) + 0.5) * h / H - 0.5, 0, h - 1)
    xs = np.clip((np.arange(W) + 0.5) * w / W - 0.5, 0, w - 1)
    y0 = np.floor(ys).astype(int); x0 = np.floor(xs).astype(int)
    y1 = np.minimum(y0 + 1, h - 1); x1 = np.minimum(x0 + 1, w - 1)
    fy = (ys - y0)[:, None]; fx = (xs - x0)[None, :]
    if a.ndim == 3:
        fy = fy[..., None]; fx = fx[..., None]
    top = a[y0][:, x0] * (1 - fx) + a[y0][:, x1] * fx
    bot = a[y1][:, x0] * (1 - fx) + a[y1][:, x1] * fx
    return top * (1 - fy) + bot * fy


def box_down(a, f):
    """Average over f x f cells (the map resolution of the GPU plan)."""
    if f == 1:
        return a
    h, w = a.shape[:2]
    H, W = h // f, w // f
    a = a[:H * f, :W * f]
    return a.reshape(H, f, W, f, *a.shape[2:]).mean(axis=(1, 3))


def push_pull(values, weights, saturate=0.5):
    """Normalised convolution by a 2x2 pyramid (push: weighted sums down;
    pull: fill where the level's own weight is low). `values` is HxW or HxWxC,
    `weights` HxW. Returns the filled values and the filled weight.
    One down pass and one up pass per level on a GPU."""
    vw = values * (weights[..., None] if values.ndim == 3 else weights)
    levels = [(vw, weights)]
    while max(levels[-1][1].shape) > 1:
        a, w = levels[-1]
        levels.append((down2_sum(a) / 4, down2_sum(w) / 4))
    a, w = levels[-1]
    for la, lw in reversed(levels[:-1]):
        ua = up_bilinear(a, lw.shape)
        uw = up_bilinear(w, lw.shape)
        keep = np.clip(lw / saturate, 0, 1)
        kk = keep[..., None] if la.ndim == 3 else keep
        a = la + (1 - kk) * ua
        w = lw + (1 - keep) * uw
    out = a / np.maximum(w, 1e-9)[..., None] if a.ndim == 3 else a / np.maximum(w, 1e-9)
    return out, w


def jump_flood_distance(inside, max_steps=None):
    """Euclidean distance (pixels) from each inside pixel to the nearest
    outside pixel, by jump flooding (log2 passes of 9 taps). Outside -> 0.
    The frame border is not a rim (blobs cut by the border keep their depth)."""
    h, w = inside.shape
    big = 1 << 20
    sy = np.where(~inside, np.arange(h)[:, None], big).astype(np.int64)
    sx = np.where(~inside, np.arange(w)[None, :], big).astype(np.int64)
    yy, xx = np.mgrid[0:h, 0:w]
    step = 1 << int(np.ceil(np.log2(max(h, w))))
    if max_steps is not None:
        step = min(step, 1 << max_steps)
    while step >= 1:
        best_d = (sy - yy) ** 2 + (sx - xx) ** 2
        best_y, best_x = sy.copy(), sx.copy()
        for dy in (-step, 0, step):
            for dx in (-step, 0, step):
                if dy == 0 and dx == 0:
                    continue
                ny = np.clip(yy + dy, 0, h - 1); nx = np.clip(xx + dx, 0, w - 1)
                cy, cx = sy[ny, nx], sx[ny, nx]
                d = (cy - yy) ** 2 + (cx - xx) ** 2
                better = d < best_d
                best_d = np.where(better, d, best_d)
                best_y = np.where(better, cy, best_y)
                best_x = np.where(better, cx, best_x)
        sy, sx = best_y, best_x
        step //= 2
    d = np.sqrt(((sy - yy) ** 2 + (sx - xx) ** 2).astype(np.float64))
    d = np.where(inside, np.minimum(d, max(h, w)), 0.0)
    return d


def max_within(d, radius):
    """Max of d within about `radius` px: one level of a 2x2 max pyramid,
    3x3 taps (the level where a cell is at least radius / 2 wide)."""
    L = max(0, int(np.ceil(np.log2(max(radius / 2, 1)))))
    P = d
    for _ in range(L):
        P = down2_max(P)
    m = P.copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            m = np.maximum(m, np.roll(np.roll(np.pad(P, 1, mode='edge'), dy, 0), dx, 1)[1:-1, 1:-1])
    h, w = d.shape
    yy, xx = np.mgrid[0:h, 0:w]
    return np.maximum(d, m[np.minimum(yy >> L, m.shape[0] - 1), np.minimum(xx >> L, m.shape[1] - 1)])


def local_max_radius(d):
    """Blob radius estimate at each pixel: max of d over a window of radius
    about 2d, read from a 2x2 max pyramid (3x3 taps at the chosen level)."""
    pyr = [d]
    while min(pyr[-1].shape) > 1:
        pyr.append(down2_max(pyr[-1]))
    h, w = d.shape
    out = d.copy()
    yy, xx = np.mgrid[0:h, 0:w]
    level = np.clip(np.ceil(np.log2(np.maximum(2 * d, 1))), 0, len(pyr) - 1).astype(int)
    for L in range(1, len(pyr)):
        sel = level == L
        if not sel.any():
            continue
        P = pyr[L]
        py, px = yy[sel] >> L, xx[sel] >> L
        m = np.zeros(py.shape)
        for dy in (-1, 0, 1):
            for dx in (-1, 0, 1):
                m = np.maximum(m, P[np.clip(py + dy, 0, P.shape[0] - 1), np.clip(px + dx, 0, P.shape[1] - 1)])
        out[sel] = np.maximum(out[sel], m)
    return out


def gradient_log2(Y):
    """|grad log2 Y| (stops per pixel), central differences."""
    L = np.log2(np.maximum(Y, 1e-4))
    p = np.pad(L, 1, mode='edge')
    gx = (p[1:-1, 2:] - p[1:-1, :-2]) / 2
    gy = (p[2:, 1:-1] - p[:-2, 1:-1]) / 2
    return np.hypot(gx, gy)


# --------------------------------------------------------------------------
# Transfer, engine twin, output cap
# --------------------------------------------------------------------------

GAMMA = 2.4


def eotf(signal):
    return np.clip(signal, 0, 1) ** GAMMA


def oetf(linear):
    return np.clip(linear, 0, 1) ** (1 / GAMMA)


class Engine:
    """Twin of HDRReference.toneExpand's final branch (shadow attenuation
    left out: it does not touch highlights) plus the output cap."""

    def __init__(self, peak_nits=1000.0, paper_white=203.0, strength=0.55, contrast=0.50, headroom=4.0, edr=True):
        self.peak_ratio = peak_nits / paper_white
        self.out_peak = min(self.peak_ratio, headroom) if edr else self.peak_ratio
        self.strength = strength
        self.contrast = contrast
        self.paper_white = paper_white

    def tone_expand(self, y):
        y = np.clip(y, 0, 1)
        s0 = 0.68 - 0.20 * self.contrast
        t = smoothstep(s0, 1.0, y)
        shoulder = t * t * (3 - 2 * t)
        return np.minimum(y + (self.peak_ratio - 1) * self.strength * shoulder * y, self.peak_ratio)

    def base(self, signal):
        """Current behaviour: pointwise expansion of luma, colour kept."""
        lin = eotf(signal)
        Y = luma(lin)
        gain = np.where(Y > 0, self.tone_expand(Y) / np.maximum(Y, 1e-9), 0.0)
        return np.minimum(lin * gain[..., None], self.out_peak)

    def soft_excess(self, base_lum, stops):
        """Add `stops` above base_lum, saturating smoothly at the output peak:
        out = base * 2^(h (1 - exp(-stops / h))), h = log2(peak / base)."""
        h = np.log2(np.maximum(self.out_peak / np.maximum(base_lum, 1e-9), 1.0 + 1e-6))
        s = np.maximum(stops, 0.0)
        return base_lum * np.exp2(h * (1 - np.exp(-s / h)))

    def target(self, true_linear):
        """What a perfect recovery would show: the engine's own curve up to
        the clip, then one scene stop = one output stop, soft-capped."""
        Y = luma(true_linear)
        Yc = np.minimum(Y, 1.0)
        base_lum = self.tone_expand(Yc)
        over = np.log2(np.maximum(Y, 1.0))
        out_lum = np.where(Y > 1, self.soft_excess(base_lum, over), base_lum)
        q = true_linear / np.maximum(Y, 1e-9)[..., None]
        return np.minimum(q * out_lum[..., None], self.out_peak * 4)


# --------------------------------------------------------------------------
# Recovery
# --------------------------------------------------------------------------

DEFAULTS = dict(
    clip_lo=0.93, clip_hi=0.985,      # per-channel clip weight, signal domain
    core_chroma=0.35,                 # share of the rim colour kept in fully clipped cores
    max_lift_stops=1.0,               # cap on the colour-implied lift
    ring_px=3.0,                      # ring outside a blob where the rim slope is read (map px)
    glow_in=1.5, glow_out=4.5,        # ring (map px) where the glow around a blob is read
    slope_cap=0.6,                    # stops per map pixel
    size_lo=0.03, size_hi=0.12,       # blob radius / frame height: full dome below lo, none above hi
    hard_lo=0.10, hard_hi=0.30,       # glow (largest channel, linear) 1.5-4.5 px outside: hard edges get no dome
    colour_lo=0.15, colour_hi=0.50,   # largest channel (linear) from which a pixel's colour is trusted
    colour_conf=0.05,                 # filled colour weight at which the rim colour is fully trusted
    dome_gain=1.0,
    map_scale=1,                      # maps at 1/map_scale resolution, sampled bilinearly
    use_hue=True, use_dome=True,
)


def recover(signal, engine, **kw):
    """Return (output linear RGB, diagnostics) for one SDR frame."""
    o = dict(DEFAULTS, **kw)
    H, W = signal.shape[:2]
    lin = eotf(signal)
    Y = luma(lin)
    c = smoothstep(o['clip_lo'], o['clip_hi'], signal)          # per channel
    c_any = c.max(axis=2)
    c_all = c.min(axis=2)

    # ---- maps (at 1/map_scale) ------------------------------------------
    f = o['map_scale']
    lin_m = box_down(lin, f)
    Y_m = luma(lin_m)
    any_m = box_down(c_any, f)
    all_m = box_down(c_all, f)
    h, w = Y_m.shape

    # colour of unclipped neighbours (brightness-weighted: the rim's colour
    # is the light's colour, dark surroundings say little)
    q_m = lin_m / np.maximum(Y_m, 1e-6)[..., None]
    max_m = lin_m.max(axis=2)
    wq = (1 - any_m) ** 2 * smoothstep(o['colour_lo'], o['colour_hi'], max_m)
    q_hat_m, wq_fill = push_pull(q_m, wq)
    conf = np.clip(wq_fill / o['colour_conf'], 0, 1)[..., None]
    q_hat_m = 1 + conf * (q_hat_m - 1)                            # no bright colour nearby: neutral
    q_hat_m = q_hat_m / np.maximum(luma(q_hat_m), 1e-6)[..., None]

    # blob geometry for the dome
    inside = all_m > 0.5
    d = jump_flood_distance(inside)
    rc = local_max_radius(d)
    outside_dist = jump_flood_distance(~inside)                  # distance to nearest blob, outside
    ring = (~inside) & (outside_dist > 0) & (outside_dist <= o['ring_px']) & (any_m < 0.5)
    k_ring = gradient_log2(Y_m)
    wr = ring.astype(float)
    k_hat, kw_ = push_pull(k_ring, wr)
    glow = (~inside) & (outside_dist > o['glow_in']) & (outside_dist <= o['glow_out'])
    glow_hat, _ = push_pull(max_m, glow.astype(float))
    k_eff = np.minimum(k_hat, o['slope_cap'])
    # size: is there deep interior within reach? (rc alone is small at the
    # rim of a broad blob, which would let its rim band take a dome)
    rc_size = max_within(d, o['size_hi'] * h)
    size_w = 1 - smoothstep(o['size_lo'], o['size_hi'], rc_size / h)
    hard_w = smoothstep(o['hard_lo'], o['hard_hi'], glow_hat)
    rcs = np.maximum(rc, 1e-6)
    dome_m = np.where(inside, k_eff * d * (1 - d / (2 * rcs)), 0.0) * size_w * hard_w * o['dome_gain']
    dome_m = np.where(kw_ > 1e-6, dome_m, 0.0)

    # ---- full-resolution combination (the main kernel's extra work) ------
    q_hat = up_bilinear(q_hat_m, (H, W)) if f > 1 else q_hat_m
    q_hat = q_hat / np.maximum(luma(q_hat), 1e-6)[..., None]
    dome = up_bilinear(dome_m, (H, W)) if f > 1 else dome_m

    base = engine.base(signal)
    base_lum = luma(base)

    lift = np.zeros_like(Y)
    q_out = lin / np.maximum(Y, 1e-9)[..., None]
    if o['use_hue']:
        # fully clipped cores: rim colour, pulled towards neutral
        q_core = 1 + o['core_chroma'] * (q_hat - 1)
        q_core = q_core / np.maximum(luma(q_core), 1e-6)[..., None]
        q_use = q_hat + c_all[..., None] * (q_core - q_hat)
        u = 1 - c                                                    # unclipped weight per channel
        num = (u * lin * q_use).sum(axis=2)
        den = (u * q_use * q_use).sum(axis=2)
        y_ls = np.where(den > 1e-6, num / np.maximum(den, 1e-9), 0.0)
        y_lb = (c * lin / np.maximum(q_use, 1e-3)).max(axis=2)        # clipped channels are at least lin
        y_rec = np.maximum.reduce([y_ls, y_lb, Y])
        y_rec = np.minimum(y_rec, Y * 2 ** o['max_lift_stops'])
        lift = np.log2(np.maximum(y_rec, 1e-9) / np.maximum(Y, 1e-9)) * c_any
        # colour: keep unclipped channels, raise clipped ones to the colour
        rec = np.maximum(lin, y_rec[..., None] * q_use)
        rec = lin + c * (rec - lin)
        q_out = rec / np.maximum(luma(rec), 1e-9)[..., None]
    # The recovered scene luminance goes through the engine's own curve up to
    # the clip (the curve is steep there, so a pixel with a clipped channel
    # must be evaluated at its recovered luminance, not its clipped one), and
    # everything above the clip is added as stops into the headroom.
    y_scene = Y * np.exp2(lift + (dome * c_all if o['use_dome'] else 0.0))
    stops = np.log2(np.maximum(y_scene, 1.0))
    curve_lum = engine.tone_expand(np.minimum(y_scene, 1.0))
    curve_lum = np.maximum(curve_lum, base_lum)                   # never darker than today
    out_lum = np.where(stops > 0, engine.soft_excess(curve_lum, stops), curve_lum)
    out = np.minimum(q_out * out_lum[..., None], engine.out_peak * 4)
    diag = dict(c_any=c_any, c_all=c_all, dome=dome, lift=lift, stops=stops, d=d, rc=rc,
                k=k_hat, size_w=size_w, hard_w=hard_w, q_hat=q_hat)
    return out, diag


def naive_dome(signal, engine, sigma_frac=0.02, amount=0.6):
    """Simple baseline: blur the fully-clipped mask and add that many stops
    (times `amount` of the headroom) inside it. No colour, no shape model."""
    H = signal.shape[0]
    c_all = smoothstep(DEFAULTS['clip_lo'], DEFAULTS['clip_hi'], signal).min(axis=2)
    m = gaussian_blur(c_all, sigma_frac * H)
    base = engine.base(signal)
    bl = luma(base)
    h = np.log2(np.maximum(engine.out_peak / np.maximum(bl, 1e-9), 1 + 1e-6))
    stops = amount * h * np.clip((m - 0.5) * 2, 0, 1) * c_all
    out_lum = np.where(stops > 0, engine.soft_excess(bl, stops), bl)
    q = base / np.maximum(bl, 1e-9)[..., None]
    return q * out_lum[..., None]


# --------------------------------------------------------------------------
# Colour difference (Delta E ITP, BT.2124) on output linear BT.709 relative
# to paper white
# --------------------------------------------------------------------------

M709_2020 = np.array([[0.6274, 0.3293, 0.0433], [0.0691, 0.9195, 0.0114], [0.0164, 0.0880, 0.8956]])
LMS = np.array([[1688, 2146, 262], [683, 2951, 462], [99, 309, 3688]]) / 4096
ICTCP = np.array([[2048, 2048, 0], [6610, -13613, 7003], [17933, -17390, -543]]) / 4096


def pq(x):
    m1, m2, c1, c2, c3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
    xp = np.clip(x, 0, 1) ** m1
    return ((c1 + c2 * xp) / (1 + c3 * xp)) ** m2


def ictcp(rgb709_rel, paper_white):
    nits = (rgb709_rel @ M709_2020.T) * paper_white / 10000
    lms = pq(np.maximum(nits @ LMS.T, 0))
    return lms @ ICTCP.T


def delta_e_itp(a, b, paper_white):
    ia, ib = ictcp(a, paper_white), ictcp(b, paper_white)
    d = ia - ib
    return 720 * np.sqrt(d[..., 0] ** 2 + (0.5 * d[..., 1]) ** 2 + d[..., 2] ** 2)
