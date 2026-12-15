"""Synthetic SDR test scenes with bright saturated content (the repository's only real clip, Caminandes, is snow and
grey sky, and it is a frozen candidate, so nothing here is tuned on it).

Each scene is a scene-linear BT.709 picture (relative, 1 = what the camera exposes to SDR white), rendered to SDR
codes the way a camera / grade would: clip each channel at 1, BT.1886 inverse (code = linear^(1/2.4)), 8-bit.
Bright saturated light (sun, flames, neon, sunlit petals) therefore reaches codes near 1 in one or two channels,
which is where SDR-to-HDR conversion decides what happens to colour at the top.

scene(name, t) for t in seconds (small motion and flicker of glints/flames, for the temporal measure).
Optionally the 8-bit sequence is passed through libx264 at a low bitrate (compressed()) to see whether a candidate
makes codec artefacts more visible.
"""
import os
import subprocess
import tempfile

import numpy as np

W, H = 960, 540
NAMES = ('sunset', 'neon', 'fire', 'flowers', 'night-street')


def _noise(h, w, scale, seed, octaves=4):
    """Smooth value noise in about -1...1 (sum of bilinearly upsampled random grids)."""
    rng = np.random.default_rng(seed)
    out = np.zeros((h, w))
    amp = 1.0
    total = 0.0
    for o in range(octaves):
        gh, gw = max(2, int(h / scale * 2 ** o)), max(2, int(w / scale * 2 ** o))
        g = rng.standard_normal((gh + 1, gw + 1))
        fy = np.linspace(0, gh - 1e-6, h)
        fx = np.linspace(0, gw - 1e-6, w)
        y0, x0 = fy.astype(int), fx.astype(int)
        ty, tx = (fy - y0)[:, None], (fx - x0)[None, :]
        a = g[np.ix_(y0, x0)] * (1 - tx) + g[np.ix_(y0, x0 + 1)] * tx
        b = g[np.ix_(y0 + 1, x0)] * (1 - tx) + g[np.ix_(y0 + 1, x0 + 1)] * tx
        out += amp * (a * (1 - ty) + b * ty)
        total += amp
        amp *= 0.5
    return out / total


def _grid():
    yy, xx = np.mgrid[0:H, 0:W]
    return yy / H, xx / W


def _sunset(t):
    y, x = _grid()
    horizon = 0.62
    # sky: deep orange at the horizon to dusky blue at the top, brighter around the sun
    v = np.clip((horizon - y) / horizon, 0, 1)
    low = np.array([2.2, 0.95, 0.25])
    high = np.array([0.10, 0.16, 0.38])
    sky = low * (1 - v[..., None]) ** 1.6 + high * v[..., None] ** 0.8
    sx, sy = 0.58 + 0.002 * t, 0.50
    d = np.hypot((x - sx) * W / H, y - sy)
    sky += np.array([3.0, 1.6, 0.6]) * np.exp(-d / 0.07)[..., None]
    sky += np.array([40.0, 30.0, 18.0]) * (d < 0.035)[..., None]            # the sun disk (clips to white-ish)
    clouds = np.clip(_noise(H, W, 140, 1) * 1.6 - 0.2, 0, 1) * (y < 0.48) * (y > 0.12)
    rim = np.exp(-d / 0.25)
    sky = sky * (1 - 0.5 * clouds[..., None]) + clouds[..., None] * np.array([2.6, 1.1, 0.45]) * (0.4 + rim)[..., None]
    # water below the horizon: reflection of the sky with moving glints
    wave = _noise(H, W, 30, 2 + int(t * 25) % 7, octaves=3)
    refl = sky[np.clip((2 * horizon - y) * H, 0, H - 1).astype(int), np.arange(W)[None, :].repeat(H, 0)] * 0.45
    glint = ((wave > 0.55) * np.exp(-np.abs(x - sx) / 0.06) * (y > horizon))[..., None] * np.array([6.0, 4.0, 2.0])
    water = refl * (1 + 0.15 * wave[..., None]) + glint
    img = np.where((y > horizon)[..., None], water, sky)
    # dark headland silhouette on the left
    ridge = horizon - 0.08 * np.clip(1 - x / 0.35, 0, 1) - 0.02 * _noise(1, W, 40, 3)[0][None, :]
    img = np.where(((y > ridge) & (x < 0.40) & (y < horizon + 0.05))[..., None], np.array([0.012, 0.010, 0.012]), img)
    return img


def _neon(t):
    y, x = _grid()
    brick = 0.025 + 0.012 * _noise(H, W, 12, 4, octaves=2)
    mortar = ((np.mod(y * 36, 1) < 0.08) | (np.mod(x * 24 + 0.5 * (np.floor(y * 36) % 2), 1) < 0.04))
    img = np.repeat((brick * np.where(mortar, 0.6, 1.0))[..., None], 3, -1) * np.array([1.1, 0.8, 0.7])
    tubes = [((0.12, 0.25), (0.45, 0.25), (6.0, 0.25, 0.30)),    # red
             ((0.55, 0.20), (0.88, 0.32), (4.0, 0.25, 5.0)),     # magenta
             ((0.15, 0.55), (0.40, 0.75), (0.25, 0.9, 6.0)),     # blue
             ((0.55, 0.60), (0.90, 0.60), (0.40, 5.0, 0.6)),     # green
             ((0.30, 0.88), (0.75, 0.88), (6.0, 4.5, 0.3))]      # yellow
    for (x0, y0), (x1, y1), col in tubes:
        px, py = (x - x0) * W / H, y - y0
        dx, dy = (x1 - x0) * W / H, y1 - y0
        u = np.clip((px * dx + py * dy) / (dx * dx + dy * dy), 0, 1)
        d = np.hypot(px - u * dx, py - u * dy)
        flick = 1.0 + 0.03 * np.sin(2 * np.pi * (2.3 * t + x0 * 7))
        core = (d < 0.008) * flick
        glow = np.exp(-d / 0.03) * 0.35 + np.exp(-d / 0.10) * 0.06
        img = img + np.array(col) * (core + glow)[..., None]
    return img


def _fire(t):
    y, x = _grid()
    n = _noise(H, W, 50, 5 + int(t * 12) % 9, octaves=4)
    shape = np.clip(1 - np.abs(x - 0.5) / (0.28 * (1.1 - y) + 1e-3), 0, 1) * np.clip((y - 0.15) / 0.7, 0, 1)
    heat = np.clip(shape * (1.0 + 0.6 * n) * 1.4 - 0.2, 0, None)
    img = np.stack([4.0 * heat, 1.6 * heat ** 1.5, 0.25 * heat ** 3.0], -1)
    img += np.array([0.020, 0.012, 0.008])                                # dim room
    logs = (y > 0.86) & (np.abs(x - 0.5) < 0.25)
    img = np.where(logs[..., None], np.array([0.05, 0.03, 0.02]) + img * 0.2, img)
    return img


def _flowers(t):
    y, x = _grid()
    leaves = 0.10 + 0.08 * _noise(H, W, 25, 6)
    img = np.stack([0.35 * leaves, 0.9 * leaves, 0.25 * leaves], -1)
    rng = np.random.default_rng(7)
    for i in range(26):
        cx, cy, r = rng.uniform(0.05, 0.95), rng.uniform(0.08, 0.92), rng.uniform(0.03, 0.07)
        col = [np.array([1.6, 1.25, 0.06]), np.array([1.5, 0.12, 0.10]), np.array([1.4, 0.45, 0.05]),
               np.array([1.2, 0.2, 0.9])][i % 4]
        sway = 0.004 * np.sin(t * 1.3 + i)
        d = np.hypot((x - cx - sway) * W / H, y - cy)
        ang = np.arctan2(y - cy, (x - cx - sway) * W / H)
        petal = d < r * (0.75 + 0.25 * np.cos(5 * ang))
        light = 0.75 + 0.45 * np.clip(1 - d / r, 0, 1)
        img = np.where(petal[..., None], col * light[..., None], img)
        img = np.where((d < r * 0.22)[..., None], np.array([0.35, 0.20, 0.04]), img)
    return img


def _night_street(t):
    y, x = _grid()
    road = 0.010 + 0.006 * _noise(H, W, 20, 8, octaves=3)
    img = np.repeat(road[..., None], 3, -1) * np.array([0.9, 0.95, 1.1])
    for i, cx in enumerate((0.15, 0.38, 0.62, 0.85)):
        d = np.hypot((x - cx) * W / H, y - 0.22)
        img += np.array([30.0, 18.0, 6.0]) * (d < 0.012)[..., None]                 # sodium lamp heads
        img += np.array([0.9, 0.55, 0.20]) * np.exp(-d / 0.05)[..., None] * 0.5
        pool = np.exp(-(((x - cx) * W / H) ** 2 / 0.02 + (y - 0.85) ** 2 / 0.01))
        img += np.array([0.35, 0.22, 0.09]) * pool[..., None]
    sign = (np.abs(x - 0.5) < 0.12) & (np.abs(y - 0.45) < 0.04)
    img = np.where(sign[..., None], np.array([0.3, 2.5, 3.5]) * (1 + 0.02 * np.sin(t * 9)), img)
    cars = np.hypot((x - 0.3 - 0.03 * t) * W / H, (y - 0.7) * 3) < 0.02
    img = np.where(cars[..., None], np.array([5.0, 0.4, 0.3]), img)                  # tail light
    return img


SCENES = {'sunset': _sunset, 'neon': _neon, 'fire': _fire, 'flowers': _flowers, 'night-street': _night_street}


def linear(name, t=0.0):
    return np.maximum(SCENES[name](t), 0)


def to_codes(lin):
    """Camera/grade to SDR codes: per-channel clip, BT.1886 inverse, 8 bit, as floats 0...1."""
    c = np.clip(lin, 0, 1) ** (1 / 2.4)
    return np.round(c * 255) / 255


def scene(name, t=0.0):
    return to_codes(linear(name, t))


def sequence(name, frames=25, fps=25.0):
    return [scene(name, i / fps) for i in range(frames)]


def compressed(frames, crf=34, preset='medium'):
    """The 8-bit frames through libx264 (4:2:0, BT.709 limited range) and back, as codes 0...1."""
    h, w = frames[0].shape[:2]
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, 'clip.mp4')
        raw = b''.join(np.round(np.clip(f, 0, 1) * 255).astype(np.uint8).tobytes() for f in frames)
        enc = ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{w}x{h}', '-r', '25',
               '-i', '-', '-vf', 'scale=out_color_matrix=bt709:out_range=tv,format=yuv420p', '-c:v', 'libx264',
               '-preset', preset, '-crf', str(crf), '-color_primaries', 'bt709', '-color_trc', 'bt709',
               '-colorspace', 'bt709', path]
        subprocess.run(enc, input=raw, check=True)
        dec = ['ffmpeg', '-v', 'error', '-i', path, '-vf',
               'scale=in_range=tv:out_range=pc:in_color_matrix=bt709:out_color_matrix=bt709,format=rgb48le',
               '-f', 'rawvideo', '-']
        out = subprocess.run(dec, check=True, capture_output=True).stdout
    a = np.frombuffer(out, '<u2').reshape(-1, h, w, 3).astype(np.float64) / 65535.0
    return list(a)
