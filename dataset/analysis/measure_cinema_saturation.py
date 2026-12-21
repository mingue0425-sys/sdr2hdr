"""Measures how much more colourful the HDR master is than the decoded SDR, on graded cinema content.

Only Tune pairs of the cinema families are read, so Validation stays out of the measurement. Frozen pairs are never read.

- Ten frames per pair (every 12th) are area-downscaled to 192x108 (same sampling as measure_cinema_toe.py).
- SDR: BT.709 narrow-range Y'CbCr -> R'G'B' -> bt709-toe decode (`HDRColorMath.inverseBT709ShadowToe`, per channel) -> BT.2020 linear.
- HDR: BT.2020 PQ -> linear nits.
- Colourfulness of a pixel: |RGB - Y| / Y in linear BT.2020 (Euclidean distance from the neutral axis at the same
  luminance, relative to luminance). It does not depend on the absolute level, so no level matching is needed.
- Reported per SDR luminance bin and per SDR colourfulness bin: the median of master / SDR colourfulness, over pixels
  whose SDR colourfulness is at least 0.03 (near-neutral pixels make the ratio meaningless) and whose master luminance
  is at least 0.5 nit (noise).

Usage: python3 -I measure_cinema_saturation.py REPO_ROOT OUTPUT_JSON
"""
import json
import subprocess
import sys

import numpy as np

FAMILIES = {'Netflix Sol Levante', 'ASC StEM3 Warped Cybercity'}
W, H, FRAMES = 192, 108, 10
LUMA_EDGES = [0, 0.02, 0.05, 0.1, 0.2, 0.35, 0.5, 0.7, 0.9, 1.01]
SAT_EDGES = [0.03, 0.08, 0.15, 0.25, 0.4, 0.6, 1.0, 10]
BT709_TO_BT2020 = np.array([[0.6274, 0.3293, 0.0433], [0.0691, 0.9195, 0.0114], [0.0164, 0.0880, 0.8956]])
Y2020 = np.array([0.2627, 0.6780, 0.0593])


def frames(path, matrix):
    vf = (f"select='not(mod(n\\,12))',scale={W}:{H}:flags=area:in_color_matrix={matrix}:in_range=tv:out_range=pc,"
          "format=rgb48le")
    raw = subprocess.check_output([
        'ffmpeg', '-hide_banner', '-nostdin', '-loglevel', 'error', '-i', path, '-vf', vf,
        '-fps_mode', 'passthrough', '-frames:v', str(FRAMES), '-f', 'rawvideo', 'pipe:1'])
    return np.frombuffer(raw, dtype='<u2').astype(np.float64).reshape(-1, 3) / 65535


def inverse_oetf(s):
    s = np.clip(s, 0, None)
    return np.where(s < 0.081, s / 4.5, ((s + 0.099) / 1.099) ** (1 / 0.45))


def toe_decode(s):
    t = np.clip((s - 0.10) / 0.45, 0, 1)
    return inverse_oetf(s) * (0.5 + 0.5 * t * t * (3 - 2 * t))


def pq_eotf(e):
    m1, m2, c1, c2, c3 = 0.1593017578125, 78.84375, 0.8359375, 18.8515625, 18.6875
    p = np.clip(e, 0, 1) ** (1 / m2)
    return 10000 * (np.maximum(p - c1, 0) / (c2 - c3 * p)) ** (1 / m1)


def colourfulness(rgb):
    y = rgb @ Y2020
    return y, np.linalg.norm(rgb - y[:, None], axis=1) / np.maximum(y, 1e-9)


def resolve(root, manifest, ref):
    scheme, rest = ref.split(':', 1)
    return f"{root}/data_video/open-content-v2/{manifest['roots'][scheme]}/{rest}"


def table(sdr_y, sdr_c, ratio, edges, key):
    rows = []
    for lo, hi in zip(edges[:-1], edges[1:]):
        m = (key >= lo) & (key < hi)
        rows.append(None if m.sum() < 30 else {
            'lo': lo, 'hi': hi, 'count': int(m.sum()),
            'ratio_p25': float(np.percentile(ratio[m], 25)), 'ratio_p50': float(np.median(ratio[m])),
            'ratio_p75': float(np.percentile(ratio[m], 75))})
    return rows


def main():
    root, output = sys.argv[1], sys.argv[2]
    manifest = json.load(open(f'{root}/data_video/open-content-v2/manifest.json'))
    pairs = [p for p in manifest['pairs'] if p['split'] == 'tune' and p['contentFamily'] in FAMILIES]
    result = {'luma_edges': LUMA_EDGES, 'sat_edges': SAT_EDGES, 'pairs': {}}
    for pair in pairs:
        sdr = toe_decode(frames(resolve(root, manifest, pair['sdr']), 'bt709')) @ BT709_TO_BT2020.T
        ref = pq_eotf(frames(resolve(root, manifest, pair['hdr']), 'bt2020')) @ np.eye(3)
        assert sdr.shape == ref.shape, (pair['id'], sdr.shape, ref.shape)
        sdr_y, sdr_c = colourfulness(sdr)
        ref_y, ref_c = colourfulness(ref)
        keep = (sdr_c >= 0.03) & (ref_y >= 0.5) & (sdr_y > 1e-4)
        ratio = ref_c[keep] / sdr_c[keep]
        # SDR luminance relative to SDR white (decoded white = 1).
        result['pairs'][pair['id']] = {
            'family': pair['contentFamily'],
            'kept_share': float(keep.mean()),
            'ratio_p50_all': float(np.median(ratio)),
            'by_sdr_luminance': table(sdr_y[keep], sdr_c[keep], ratio, LUMA_EDGES, sdr_y[keep]),
            'by_sdr_colourfulness': table(sdr_y[keep], sdr_c[keep], ratio, SAT_EDGES, sdr_c[keep]),
        }
        print(pair['id'], f"median master/SDR colourfulness {np.median(ratio):.3f}", file=sys.stderr)
    json.dump(result, open(output, 'w'), indent=1)


if __name__ == '__main__':
    main()
