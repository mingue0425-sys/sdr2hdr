"""Measures how dark the HDR master is in the shadows of graded cinema SDR, relative to the inverse BT.709 OETF.

Only Tune pairs of the cinema families are read, so Validation stays out of the measurement. Frozen pairs are never read.

- Ten frames per pair (every 12th) are area-downscaled to 192x108.
- SDR: BT.709 narrow-range luma code, normalised to [0, 1].
- HDR: BT.2020 PQ RGB -> linear nits per channel -> BT.2020 luminance.
- Per pair, the reference's level is normalised at the midtones: the median of reference / inverse-OETF over SDR codes
  0.35-0.65 is set to 1. What remains, per SDR code bin, is the shape ratio T(code) the decode would need to reproduce
  the master's shadows (T = 1 means the inverse OETF is already right; BT.1886 predicts code^2.4 / OETF^-1(code),
  normalised the same way).

Usage: python3 -I measure_cinema_toe.py REPO_ROOT OUTPUT_JSON
"""
import json
import subprocess
import sys

import numpy as np

FAMILIES = {'Netflix Sol Levante', 'ASC StEM3 Warped Cybercity'}
W, H, FRAMES = 192, 108, 10
EDGES = np.array([0, .01, .02, .03, .04, .05, .06, .08, .10, .12, .15, .20, .25, .30, .35, .45, .55, .65, .80, 1.01])


def frames(path, fmt, extra=''):
    vf = f"select='not(mod(n\\,12))',scale={W}:{H}:flags=area{extra},format={fmt}"
    raw = subprocess.check_output([
        'ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-i', path, '-vf', vf,
        '-fps_mode', 'passthrough', '-frames:v', str(FRAMES), '-f', 'rawvideo', 'pipe:1'])
    return np.frombuffer(raw, dtype='<u2').astype(np.float64)


def inverse_oetf(s):
    s = np.clip(s, 0, None)
    return np.where(s < 0.081, s / 4.5, ((s + 0.099) / 1.099) ** (1 / 0.45))


def pq_eotf(e):
    m1, m2, c1, c2, c3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
    p = np.clip(e, 0, 1) ** (1 / m2)
    return 10000 * (np.maximum(p - c1, 0) / (c2 - c3 * p)) ** (1 / m1)


def resolve(root, manifest, ref):
    scheme, rest = ref.split(':', 1)
    return f"{root}/data_video/open-content-v2/{manifest['roots'][scheme]}/{rest}"


def main():
    root, output = sys.argv[1], sys.argv[2]
    manifest = json.load(open(f'{root}/data_video/open-content-v2/manifest.json'))
    pairs = [p for p in manifest['pairs'] if p['split'] == 'tune' and p['contentFamily'] in FAMILIES]
    result = {'edges': EDGES.tolist(), 'pairs': {}}
    for pair in pairs:
        sdr = frames(resolve(root, manifest, pair['sdr']), 'gray16le')
        sdr = ((sdr / 65535 * 1023) - 64) / 876
        rgb = frames(resolve(root, manifest, pair['hdr']), 'rgb48le', ':in_color_matrix=bt2020:in_range=tv:out_range=pc')
        rgb = pq_eotf(rgb.reshape(-1, 3) / 65535)
        ref = rgb @ np.array([0.2627, 0.6780, 0.0593])
        assert ref.shape == sdr.shape, (pair['id'], ref.shape, sdr.shape)
        base = inverse_oetf(sdr)
        mid = (sdr > 0.35) & (sdr < 0.65)
        gain = float(np.median(ref[mid] / base[mid])) if mid.sum() > 50 else float('nan')
        bins = []
        for lo, hi in zip(EDGES[:-1], EDGES[1:]):
            m = (sdr >= lo) & (sdr < hi)
            if m.sum() < 30:
                bins.append(None)
                continue
            ratio = ref[m] / np.maximum(base[m] * gain, 1e-9)
            bins.append({
                'count': int(m.sum()),
                'share': float(m.mean()),
                'ref_nits_p10': float(np.percentile(ref[m], 10)),
                'ref_nits_p50': float(np.median(ref[m])),
                'oetf_nits_p50': float(np.median(base[m] * gain)),
                'shape_p25': float(np.percentile(ratio, 25)),
                'shape_p50': float(np.median(ratio)),
                'shape_p75': float(np.percentile(ratio, 75)),
            })
        result['pairs'][pair['id']] = {'family': pair['contentFamily'], 'midtone_gain_nits': gain,
                                       'share_below_0.10': float((sdr < 0.10).mean()), 'bins': bins}
        print(pair['id'], f'gain={gain:.1f}', file=sys.stderr)
    s = (EDGES[:-1] + EDGES[1:]) / 2
    bt1886 = np.clip(s, 1e-6, None) ** 2.4 / inverse_oetf(np.clip(s, 1e-6, None))
    bt1886_mid = np.median(np.linspace(0.35, 0.65, 31) ** 2.4 / inverse_oetf(np.linspace(0.35, 0.65, 31)))
    result['bt1886_shape'] = (bt1886 / bt1886_mid).tolist()
    json.dump(result, open(output, 'w'), indent=1)


if __name__ == '__main__':
    main()
