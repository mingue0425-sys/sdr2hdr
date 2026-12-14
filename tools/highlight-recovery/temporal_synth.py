"""Synthetic sequences for the frame-to-frame (flicker) study.

Each sequence is a function `make(t)` -> (truth, ids, objects) for frame t,
with a frame count and a noise level. The SDR frame gets new noise every
frame (seed = sequence seed + t), like a camera. Scenes reuse the builders
in synth.py (same size, blur, colours), with things moving or brightening:

  moving_lights     warm lamp 1.5 px/frame, small bright bulb (0.5, 0.7)
                    px/frame, blue LED 0.25 px/frame (slow, sub-pixel),
                    neon tube 0.3 px/frame down, big warm globe still
  moving_specular   glossy reflections gliding over a textured surface
                    (1.0-2.5 px/frame on curved paths), a chrome streak
                    sliding 1.2 px/frame, one specular without a lobe
  fade_up           the lamps scene with exposure rising 1.75 stops over the
                    sequence: lights cross the clip one by one and grow
  static            lamps and speculars, nothing moves: only noise changes
  *_heavy           the same with 2.0-code noise instead of 0.6
  cuts              16 frames moving_lights, 16 frames of a sunset with the
                    sun drifting 0.3 px/frame, 16 frames moving_specular
"""
import numpy as np

from synth import H, W, Scene, _colour, _gauss, _grid, smooth_land
import synth


def lights_centres(t, speed=1.0):
    return {
        'warm lamp': (90, 60 + 1.5 * speed * t),
        'neutral lamp': (100, 300),
        'blue LED': (110, 470 + 0.25 * speed * t),
        'red neon': (250, 120),
        'big warm globe': (260, 400),
        'small bright bulb': (220 + 0.5 * speed * t, 560 + 0.7 * speed * t),
        'neon tube': (310 + 0.3 * speed * t, 320),
    }


def _lights_scene(t, speed=1.0, gain=1.0):
    yy, xx = _grid()
    bg = (0.02 + 0.10 * (xx / W))[..., None] * _colour([0.8, 0.9, 1.1])
    s = Scene('lights', bg * gain)
    c = lights_centres(t, speed)
    spec = [
        ('warm lamp', 14, 6.0, [1.0, 0.62, 0.30]),
        ('neutral lamp', 22, 3.0, [1.0, 1.0, 1.0]),
        ('blue LED', 5, 4.0, [0.25, 0.45, 1.0]),
        ('red neon', 6, 2.5, [1.0, 0.18, 0.12]),
        ('big warm globe', 38, 2.2, [1.0, 0.75, 0.45]),
        ('small bright bulb', 3, 12.0, [1.0, 0.85, 0.65]),
    ]
    for name, sig, peak, col in spec:
        s.add(name, 'light', (gain * peak * _gauss(*c[name], sig))[..., None] * _colour(col))
    s.add('neon tube', 'light',
          (gain * 2.0 * _gauss(*c['neon tube'], 3, 60, 0.0))[..., None] * _colour([1.0, 0.3, 0.8]))
    return s


def moving_lights(t):
    return _lights_scene(t).build()


def static_lights(t):
    return _lights_scene(0, speed=0.0).build()


def fade_up(t, frames=48):
    # exposure from -1.0 to +0.75 stops around the lamps scene
    stops = -1.0 + 1.75 * t / (frames - 1)
    return _lights_scene(0, speed=0.0, gain=2.0 ** stops).build()


_TEX = None


def _texture():
    global _TEX
    if _TEX is None:
        rng = np.random.default_rng(7)
        _TEX = synth.gaussian_blur(rng.normal(0, 1, (H, W)), 3) * 0.04
    return _TEX


def specular_centres(t, speed=1.0):
    tt = speed * t
    # glossy reflections glide along curved paths
    return {
        'spec 0': (80 + 10 * np.sin(tt / 9), 100 + 2.5 * tt),
        'spec 1': (200 + 1.0 * tt, 180 + 12 * np.sin(tt / 7)),
        'spec 2': (220 - 0.6 * tt, 420 + 1.4 * tt),
        'spec 3': (300, 520 - 1.8 * tt),
        'bare spec': (120, 400 + 0.8 * tt),
        'chrome streak': (280, 200 + 1.2 * tt),
    }


def _specular_scene(t, speed=1.0):
    yy, xx = _grid()
    base = (0.25 + 0.10 * np.sin(xx / 37) + _texture())[..., None] * _colour([0.7, 0.55, 0.45])
    s = Scene('specular', np.clip(base, 0.01, None))
    c = specular_centres(t, speed)
    for i, (sig, pk) in enumerate([(1.0, 6.0), (2.2, 8.0), (1.2, 3.0), (2.8, 5.0)]):
        cy, cx = c[f'spec {i}']
        lobe = pk * (_gauss(cy, cx, sig) + 0.12 * _gauss(cy, cx, 4 * sig))
        s.add(f'spec {i}', 'specular', lobe[..., None] * _colour([1, 1, 1]))
    s.add('bare spec', 'specular', (6.0 * _gauss(*c['bare spec'], 1.2))[..., None] * _colour([1, 1, 1]))
    s.add('chrome streak', 'specular',
          (3.5 * _gauss(*c['chrome streak'], 1.5, 40, 0.3))[..., None] * _colour([1, 0.97, 0.92]))
    return s


def moving_specular(t):
    return _specular_scene(t).build()


def static_mixed(t):
    """Lamps and speculars in one still frame (left half lamps, right half
    speculars would need a new layout; two scenes summed is simpler and keeps
    every object)."""
    a = _lights_scene(0, speed=0.0)
    b = _specular_scene(0, speed=0.0)
    s = Scene('static', a.layers[0][2] * 0.5 + b.layers[0][2] * 0.5)
    for n, c, L in a.layers[1:] + b.layers[1:]:
        s.add(n, c, L)
    return s.build()


def sunset_centres(t):
    c = (130 + 0.3 * t, 380 - 0.2 * t)
    return {'sun glow': c, 'sun disc': c}


def _sunset(t):
    yy, xx = _grid()
    tt = yy / H
    sky = (0.35 + 0.45 * (1 - tt))[..., None] * _colour([1.0, 0.70, 0.45])
    sky = sky * (1 - smooth_land(yy))[..., None] + (0.03 * smooth_land(yy))[..., None] * _colour([0.6, 0.7, 0.5])
    s = Scene('sunset', sky)
    cy, cx = sunset_centres(t)['sun disc']
    s.add('sun glow', 'sun', (1.4 * _gauss(cy, cx, 70))[..., None] * _colour([1.0, 0.62, 0.32]))
    s.add('sun disc', 'sun', (40.0 * _gauss(cy, cx, 9))[..., None] * _colour([1.0, 0.85, 0.65]))
    return s.build()


def cuts(t):
    if t < 16:
        return moving_lights(t)
    if t < 32:
        return _sunset(t - 16)
    return moving_specular(t - 32)


# name: (make, frames, noise codes, seed, cut frames)
SEQUENCES = {
    'moving_lights': (moving_lights, 48, 0.6, 1000, []),
    'moving_specular': (moving_specular, 48, 0.6, 2000, []),
    'fade_up': (fade_up, 48, 0.6, 3000, []),
    'static': (static_mixed, 32, 0.6, 4000, []),
    'static_heavy': (static_mixed, 32, 2.0, 5000, []),
    'moving_lights_heavy': (moving_lights, 48, 2.0, 6000, []),
    'cuts': (cuts, 48, 0.6, 7000, [16, 32]),
    # no noise at all: whatever flickers here comes from motion and the map grid
    'moving_lights_clean': (moving_lights, 48, 0.0, 1000, []),
    'moving_specular_clean': (moving_specular, 48, 0.0, 2000, []),
}


def centres(name, t):
    """Object centres in frame t (name -> (y, x)); objects not listed and the
    background do not move. Used to follow each object when measuring flicker."""
    if name.startswith('moving_lights'):
        return lights_centres(t)
    if name.startswith('moving_specular'):
        return specular_centres(t)
    if name == 'cuts':
        if t < 16:
            return lights_centres(t)
        if t < 32:
            return sunset_centres(t - 16)
        return specular_centres(t - 32)
    return {}


def frames(name):
    make, n, noise, seed, cut = SEQUENCES[name]
    for t in range(n):
        truth, ids, objects = make(t)
        yield truth, ids, objects, synth.to_sdr(truth, noise_codes=noise, seed=seed + t)
