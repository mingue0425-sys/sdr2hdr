"""CAMBI-style banding score, copied unchanged from tools/artifact-metrics/artifact_metrics.py on branch
upgrade-metrics (30d5421) so this folder runs on integration without that branch. See that file for the method."""
import numpy as np

BAND_WINDOW = 65
BAND_SCALES = 5
BAND_MAX_CONTRAST = 4
BAND_TOPK = 0.2
MASK_SIZE = 7
MASK_SHARE = 0.5


# --- helpers -------------------------------------------------------------------------------------------------------

def box_sum(a, size):
    """size x size box sum with the window cut at the edges (integral image)."""
    a = np.asarray(a, dtype=np.float64)
    r = size // 2
    h, w = a.shape
    integral = np.zeros((h + 1, w + 1))
    integral[1:, 1:] = a.cumsum(0).cumsum(1)
    y0 = np.clip(np.arange(h) - r, 0, h)[:, None]
    y1 = np.clip(np.arange(h) + r + 1, 0, h)[:, None]
    x0 = np.clip(np.arange(w) - r, 0, w)[None, :]
    x1 = np.clip(np.arange(w) + r + 1, 0, w)[None, :]
    return integral[y1, x1] - integral[y0, x1] - integral[y1, x0] + integral[y0, x0]


def area_down(a, factor):
    """Mean of factor x factor blocks (edges cropped to a whole number of blocks)."""
    a = np.asarray(a, dtype=np.float64)
    h, w = (a.shape[0] // factor) * factor, (a.shape[1] // factor) * factor
    return a[:h, :w].reshape(h // factor, factor, w // factor, factor).mean(axis=(1, 3))


# --- banding (CAMBI-style) -----------------------------------------------------------------------------------------

def zero_derivative_mask(img, size=MASK_SIZE, share=MASK_SHARE):
    """True where at least `share` of the size x size neighbourhood has a zero right and down derivative."""
    img = np.asarray(img)
    zd = np.zeros(img.shape, dtype=bool)
    zd[:-1, :-1] = (img[:-1, :-1] == img[:-1, 1:]) & (img[:-1, :-1] == img[1:, :-1])
    count = box_sum(zd, size)
    area = box_sum(np.ones(img.shape), size)
    return count >= share * area


def c_values(img, mask, window=BAND_WINDOW, max_contrast=BAND_MAX_CONTRAST):
    """Per-pixel c-value of an integer code image (0 outside the mask)."""
    img = np.asarray(img, dtype=np.int64)
    levels = np.unique(img[mask])
    c = np.zeros(img.shape)
    if levels.size < 2:
        return c
    total = box_sum(mask, window)
    total = np.maximum(total, 1.0)
    share = {}
    lo, hi = int(levels.min()), int(levels.max())
    # Shares of every code from lo - max_contrast to hi + max_contrast (absent codes are 0).
    for v in range(lo, hi + 1):
        ind = mask & (img == v)
        if ind.any():
            share[v] = box_sum(ind, window) / total
    zero = np.zeros(img.shape)
    get = lambda v: share.get(v, zero)
    for v in levels:
        v = int(v)
        here = mask & (img == v)
        if not here.any():
            continue
        p0 = get(v)[here]
        best = np.zeros(p0.shape)
        for sign in (1, -1):
            between_empty = np.ones(p0.shape, dtype=bool)
            for d in range(1, max_contrast + 1):
                pd = get(v + sign * d)[here]
                val = d * p0 * pd / np.maximum(p0 + pd, 1e-12)
                best = np.where(between_empty & (pd > 0), np.maximum(best, val), best)
                between_empty &= pd <= 0
        c[here] = best
    return c


def banding_score(img, scales=BAND_SCALES, window=BAND_WINDOW, topk=BAND_TOPK, mask_size=MASK_SIZE):
    """CAMBI-style frame score of an integer code image, and the per-scale pooled values. As in CAMBI, the coarser
    scales are plain 2x decimations (every other pixel) of the image and of the full-resolution mask, so dither and
    grain stay unflat at every scale instead of averaging into new plateaus."""
    img = np.rint(np.asarray(img, dtype=np.float64))
    if min(img.shape) < mask_size + 1:
        return 0.0, []
    mask0 = zero_derivative_mask(img, mask_size)
    per_scale = []
    for s in range(scales):
        step = 2 ** s
        cur, mask = img[::step, ::step], mask0[::step, ::step]
        if min(cur.shape) < mask_size + 1:
            break
        c = c_values(cur, mask, window)
        flat = np.sort(c.ravel())
        k = max(1, int(round(topk * flat.size)))
        per_scale.append(float(flat[-k:].mean()))
    return (float(np.mean(per_scale)) if per_scale else 0.0), per_scale


