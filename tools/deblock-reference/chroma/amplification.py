"""How much the HDR expansion enlarges a one-code chroma step, against the same step on an SDR display (BT.1886 at
the preset's paper white, BT.2020 container). For every 8th pixel of each scene's truth: Delta E ITP of Cb + 1 and
of Cr + 1 (and of Y + 1, for comparison), SDR and each preset. Prints medians; writes amplification_results.json."""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import numpy as np  # noqa: E402
import chroma_synthetic as cs  # noqa: E402
import hdr_model as hm  # noqa: E402


def step_sizes(y, cb, cr, preset, expand):
    base = hm.ictcp(hm.to_bt2020_nits(y, cb, cr, preset, expand))
    out = {}
    for name, (dy, dcb, dcr) in {'Y': (1, 0, 0), 'Cb': (0, 1, 0), 'Cr': (0, 0, 1)}.items():
        moved = hm.ictcp(hm.to_bt2020_nits(y + dy, cb + dcb, cr + dcr, preset, expand))
        out[name] = hm.delta_itp(base, moved)
    return out


def main():
    rows = []
    for scene in cs.SCENES:
        ty, tcb, tcr = cs.make_frame(scene, chroma_dc=None, luma='exact')['truth']
        y, cb, cr = ty[::8, ::8].ravel(), tcb[::8, ::8].ravel(), tcr[::8, ::8].ravel()
        sdr = step_sizes(y, cb, cr, 'v5', False)
        for preset in hm.PRESETS:
            hdr = step_sizes(y, cb, cr, preset, True)
            row = dict(scene=scene, preset=preset)
            for k in ('Y', 'Cb', 'Cr'):
                row[f'sdr_{k}'] = float(np.median(sdr[k]))
                row[f'hdr_{k}'] = float(np.median(hdr[k]))
                row[f'ratio_{k}'] = float(np.median(hdr[k] / np.maximum(sdr[k], 1e-9)))
            rows.append(row)
            print(f"{scene:8s} {preset:9s} " + '  '.join(
                f"{k}: SDR {row[f'sdr_{k}']:.2f} HDR {row[f'hdr_{k}']:.2f} x{row[f'ratio_{k}']:.2f}"
                for k in ('Y', 'Cb', 'Cr')))
    with open(os.path.join(HERE, 'amplification_results.json'), 'w') as fh:
        json.dump(rows, fh, indent=1)


if __name__ == '__main__':
    main()
