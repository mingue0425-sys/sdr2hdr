"""How bright burned-in captions and logos get under calibrated-v10, relative to the picture around them.

For a set of caption colours (R'G'B' codes) and a few scene "anchor" colours (skin, mid grey, a lit wall), print
the on-screen luminance (EDR units, 1 = SDR white) after the engine (v10_model.engine) and the presentation step
(v10_model.present) at several display headrooms, and the caption-to-anchor ratio compared with plain SDR.
A ratio above the SDR one means the caption stands out more than it did in the SDR picture.

Run: python3 -I tools/improve-candidates/caption_levels.py  (writes caption_levels.json next to this file)
"""
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import v10_model as m  # noqa: E402

CAPTIONS = {
    'white 235': (1.0, 1.0, 1.0),
    'white 225 (soft)': (0.957, 0.957, 0.957),
    'yellow': (1.0, 0.92, 0.0),
    'pale cyan': (0.55, 0.95, 1.0),
    'pink': (1.0, 0.55, 0.75),
}
ANCHORS = {
    'skin': (0.80, 0.62, 0.52),
    'mid grey 0.45': (0.45, 0.45, 0.45),
    'lit wall 0.75': (0.75, 0.73, 0.70),
}
HEADROOMS = [1.6, 2.0, 3.0, 5.0]
# Neutral steady state (as v10_model uses for colour sweeps): a typical studio frame.
STATE = (1.0, 0.01, 0.1125)


def lum(rgb2020):
    return float(np.asarray(rgb2020) @ m.L2020)


def main():
    names = list(CAPTIONS) + list(ANCHORS)
    codes = np.array([CAPTIONS.get(n, ANCHORS.get(n)) for n in names], float)
    out = m.engine(codes, state=STATE)
    sdr = m.sdr_reference(codes)
    peak = m.presentation_peak()
    rows = {'presentation_peak': peak, 'headrooms': HEADROOMS, 'colours': {}}
    for i, n in enumerate(names):
        r = {'sdr': lum(sdr[i]), 'engine': lum(out[i])}
        for h in HEADROOMS:
            r[f'screen_H{h}'] = lum(m.present(out[i:i + 1], peak, h)[0])
        rows['colours'][n] = r
    ratios = {}
    for c in CAPTIONS:
        for a in ANCHORS:
            k = f'{c} / {a}'
            cr, ar = rows['colours'][c], rows['colours'][a]
            ratios[k] = {'sdr': cr['sdr'] / ar['sdr']}
            for h in HEADROOMS:
                ratios[k][f'H{h}'] = cr[f'screen_H{h}'] / ar[f'screen_H{h}']
    rows['caption_to_anchor'] = ratios
    json.dump(rows, open(os.path.join(HERE, 'caption_levels.json'), 'w'), indent=1)
    print(f'presentation peak {peak:.3f}')
    print(f"{'colour':18s} {'SDR':>6s} {'engine':>7s} " + ' '.join(f'H={h:<4}' for h in HEADROOMS))
    for n in names:
        r = rows['colours'][n]
        print(f"{n:18s} {r['sdr']:6.3f} {r['engine']:7.3f} " + ' '.join(f"{r[f'screen_H{h}']:6.3f}" for h in HEADROOMS))
    print('\ncaption / skin ratio (SDR vs on screen)')
    for c in CAPTIONS:
        k = f'{c} / skin'
        print(f"{c:18s} SDR {ratios[k]['sdr']:5.2f}  " + ' '.join(f"H={h}: {ratios[k][f'H{h}']:5.2f}" for h in HEADROOMS))


if __name__ == '__main__':
    main()
