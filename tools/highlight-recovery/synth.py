"""Synthetic test scenes with known scene light above the SDR clip.

Each scene returns (truth linear BT.709 HxWx3, object id map HxW, object
table). Light values are scene-relative: 1.0 is the SDR clip. The camera's
small optical blur is part of the truth; the SDR frame is the truth clipped,
gamma-encoded, given a little noise and quantised to 8 bits.

Objects carry a class used for reporting:
  light     soft-edged lights (lamps, LEDs, neon) - recovery should help
  sun       a sun disc in a sky gradient, partly clipped per channel
  specular  small sharp reflections
  broad     a broad over-exposed surface (true value flat, above the clip)
  graphic   white graphics / subtitles / a logo at exactly the clip (true 1.0)
"""
import numpy as np

from hr_core import gaussian_blur, oetf

W, H = 640, 360


def _grid():
    yy, xx = np.mgrid[0:H, 0:W].astype(float)
    return yy, xx


def _gauss(cy, cx, sy, sx=None, angle=0.0):
    yy, xx = _grid()
    sx = sy if sx is None else sx
    dy, dx = yy - cy, xx - cx
    ca, sa = np.cos(angle), np.sin(angle)
    u = ca * dx + sa * dy
    v = -sa * dx + ca * dy
    return np.exp(-(u * u) / (2 * sx * sx) - (v * v) / (2 * sy * sy))


def _colour(rgb):
    c = np.asarray(rgb, float)
    return c / (c @ np.array([0.2126, 0.7152, 0.0722]))


class Scene:
    def __init__(self, name, background):
        self.name = name
        self.layers = [('background', 'background', background)]

    def add(self, name, cls, layer):
        self.layers.append((name, cls, layer))

    def build(self, blur_sigma=0.8):
        stack = np.stack([gaussian_blur(L, blur_sigma) for _, _, L in self.layers])
        truth = stack.sum(axis=0)
        contrib = stack.mean(axis=3)
        ids = contrib.argmax(axis=0)
        objects = [(n, c) for n, c, _ in self.layers]
        return truth, ids, objects


def lamps(shift=0.0):
    yy, xx = _grid()
    bg = (0.02 + 0.10 * (xx / W)) [..., None] * _colour([0.8, 0.9, 1.1])
    s = Scene('lamps', bg)
    spec = [
        ('warm lamp', (90, 90 + shift), 14, 6.0, [1.0, 0.62, 0.30]),
        ('neutral lamp', (100, 300), 22, 3.0, [1.0, 1.0, 1.0]),
        ('blue LED', (110, 470), 5, 4.0, [0.25, 0.45, 1.0]),
        ('red neon', (250, 120), 6, 2.5, [1.0, 0.18, 0.12]),
        ('big warm globe', (260, 400), 38, 2.2, [1.0, 0.75, 0.45]),
        ('small bright bulb', (240, 590), 3, 12.0, [1.0, 0.85, 0.65]),
    ]
    for name, (cy, cx), sig, peak, col in spec:
        s.add(name, 'light', (peak * _gauss(cy, cx, sig))[..., None] * _colour(col))
    # neon tube: elongated
    s.add('neon tube', 'light', (2.0 * _gauss(320, 320, 3, 60, 0.0))[..., None] * _colour([1.0, 0.3, 0.8]))
    return s


def sunset():
    yy, xx = _grid()
    t = yy / H
    sky = (0.35 + 0.45 * (1 - t))[..., None] * _colour([1.0, 0.70, 0.45])
    sky = sky * (1 - smooth_land(yy))[..., None] + (0.03 * smooth_land(yy))[..., None] * _colour([0.6, 0.7, 0.5])
    s = Scene('sunset', sky)
    glow = 1.4 * _gauss(130, 380, 70)
    s.add('sun glow', 'sun', glow[..., None] * _colour([1.0, 0.62, 0.32]))
    s.add('sun disc', 'sun', (40.0 * _gauss(130, 380, 9))[..., None] * _colour([1.0, 0.85, 0.65]))
    # a sky patch brighter than the clip but flat (over-exposed haze)
    return s


def smooth_land(yy):
    return np.clip((yy - 270) / 6, 0, 1)


def specular():
    yy, xx = _grid()
    rng = np.random.default_rng(7)
    tex = gaussian_blur(rng.normal(0, 1, (H, W)), 3) * 0.04
    base = (0.25 + 0.10 * np.sin(xx / 37) + tex)[..., None] * _colour([0.7, 0.55, 0.45])
    s = Scene('specular', np.clip(base, 0.01, None))
    pts = [(80, 100, 1.0, 6.0), (90, 260, 1.6, 4.0), (200, 180, 2.2, 8.0), (220, 420, 1.2, 3.0),
           (300, 520, 2.8, 5.0), (150, 560, 0.9, 10.0)]
    # a glossy highlight: a sharp core on a lobe four times wider
    for i, (cy, cx, sig, pk) in enumerate(pts):
        lobe = pk * (_gauss(cy, cx, sig) + 0.12 * _gauss(cy, cx, 4 * sig))
        s.add(f'spec {i}', 'specular', lobe[..., None] * _colour([1, 1, 1]))
    # a specular with no lobe: indistinguishable from a white dot of graphics
    s.add('bare spec', 'specular', (6.0 * _gauss(120, 400, 1.2))[..., None] * _colour([1, 1, 1]))
    s.add('chrome streak', 'specular', (3.5 * _gauss(280, 200, 1.5, 40, 0.3))[..., None] * _colour([1, 0.97, 0.92]))
    return s


def graphics():
    yy, xx = _grid()
    bg = (0.06 + 0.04 * np.cos(xx / 50))[..., None] * _colour([0.9, 1.0, 1.1])
    s = Scene('graphics', bg)
    box = ((yy > 40) & (yy < 140) & (xx > 40) & (xx < 260)).astype(float)
    s.add('white box', 'graphic', box[..., None] * _colour([1, 1, 1]) * 1.0)
    # subtitle strokes: 2-3 px lines
    sub = np.zeros((H, W))
    for k in range(8):
        x0 = 200 + 30 * k
        sub[300:322, x0:x0 + 3] = 1
        sub[300:303, x0:x0 + 18] = 1
        sub[319:322, x0:x0 + 18] = 1
    s.add('subtitles', 'graphic', sub[..., None] * _colour([1, 1, 1]))
    logo = ((yy - 90) ** 2 + (xx - 520) ** 2 < 14 ** 2).astype(float)
    s.add('logo', 'graphic', logo[..., None] * _colour([1, 1, 1]))
    wall = ((yy > 170) & (yy < 280) & (xx > 330) & (xx < 630)).astype(float)
    s.add('over-exposed wall', 'broad', wall[..., None] * _colour([1.0, 0.97, 0.92]) * 1.35)
    return s


SCENES = {'lamps': lamps, 'sunset': sunset, 'specular': specular, 'graphics': graphics}


def to_sdr(truth, noise_codes=0.6, seed=0):
    rng = np.random.default_rng(seed)
    sig = oetf(truth)
    codes = np.round(np.clip(sig * 255 + rng.normal(0, noise_codes, sig.shape), 0, 255))
    return codes / 255.0
