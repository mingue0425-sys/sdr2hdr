"""On the Mac: read the real engine's output (an HDRSample --source-study --clip, off | 16 px | on, 10-bit PQ BT.2020)
and (1) check how closely the Python port v10_model.py matches it, (2) show that output under the headroom-fit
strengths at a given display headroom H, as SDR-viewable previews and numbers.

Usage:
  python3 -I tools/hdr-look/mac_compare.py CLIP SOURCE x,y,w,h --from S --headroom 2.0 --out DIR [--frames 240]
         [--samples 4] [--strengths 0,0.5,0.75] [--name NAME]

CLIP's first frame is SOURCE at time S (as HDRSample --from). Needs numpy, Pillow and ffmpeg on PATH.
"""
import argparse
import json
import os
import subprocess
import sys

import numpy as np
from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import looks as L  # noqa: E402
import study as S  # noqa: E402
import v10_model as m  # noqa: E402

GAP = 16


def probe_fps(path):
    out = subprocess.run(['ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries', 'stream=r_frame_rate',
                          '-of', 'csv=p=0', path], check=True, capture_output=True, text=True).stdout.strip()
    num, den = out.split('/')
    return float(num) / float(den)


def clip_frames(clip, w, h, picks):
    """Off panel of the chosen frames as relative linear BT.2020 (1 = SDR white = v10 paper white)."""
    width = 2 * w + GAP
    sel = '+'.join(f'eq(n\\,{i})' for i in picks)
    vf = (f"select='{sel}',scale=in_color_matrix=bt2020:in_range=tv:out_range=pc:flags=accurate_rnd+full_chroma_int,"
          'format=rgb48le')
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', clip, '-vf', vf, '-fps_mode', 'passthrough', '-f', 'rawvideo', '-'],
                         check=True, capture_output=True).stdout
    a = np.frombuffer(raw, '<u2').reshape(-1, h, width, 3)[:, :, :w].astype(np.float64) / 65535.0
    return m.pq_decode(a) * 10000.0 / m.WHITE


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('clip')
    ap.add_argument('source')
    ap.add_argument('crop')
    ap.add_argument('--from', dest='start', type=float, default=0.0)
    ap.add_argument('--headroom', type=float, default=2.0)
    ap.add_argument('--frames', type=int, default=240, help='frames in the clip to spread the samples over')
    ap.add_argument('--samples', type=int, default=4)
    ap.add_argument('--strengths', default='0,0.5,0.75')
    ap.add_argument('--name', default=None)
    ap.add_argument('--out', required=True)
    a = ap.parse_args(argv)
    x, y, w, h = [int(v) for v in a.crop.split(',')]
    name = a.name or os.path.splitext(os.path.basename(a.clip))[0]
    os.makedirs(a.out, exist_ok=True)
    fps = probe_fps(a.source)
    picks = [int(round(v)) for v in np.linspace(a.frames * 0.15, a.frames * 0.85, a.samples)]
    swift = clip_frames(a.clip, w, h, picks)
    strengths = [float(v) for v in a.strengths.split(',')]
    peak = m.presentation_peak()
    H = a.headroom
    rows, tiles, agree = [], [], []
    for n, (i, out) in enumerate(zip(picks, swift)):
        t = a.start + i / fps
        codes = L.decode(a.source, L.scale_filter(w, h, (x, y, w, h)), 1, w, h, start=t)[0].astype(np.float64)
        whole = L.decode(a.source, L.scale_filter(960, 540), 1, 960, 540, start=t)[0].astype(np.float64)
        state = m.proxy_state(whole @ m.L709)
        py = m.engine(codes, state=state)
        ys, yp = out @ m.L2020, py @ m.L2020
        ok = (ys > 0.01) & (yp > 0.01)
        d = np.abs(np.log2(ys[ok] / yp[ok]))
        agree.append(dict(frame=i, median_abs_stops=float(np.median(d)), p95_abs_stops=float(np.percentile(d, 95)),
                          mean_ratio=float(ys[ok].mean() / yp[ok].mean())))
        sdr = m.sdr_reference(codes)
        row_tiles = [S.label(Image.fromarray(S.to_srgb8(sdr, H)).resize((480, 270), Image.LANCZOS), 'SDR player')]
        for s in strengths:
            k = L.fit_scale(H, peak, s) if s > 0 else 1.0
            scr = m.present(out * k, peak * k, H)
            st = S.frame_stats(scr, sdr, codes, H, out)
            st.update(frame=i, strength=s, gain=k)
            rows.append(st)
            row_tiles.append(S.label(Image.fromarray(S.to_srgb8(scr, H)).resize((480, 270), Image.LANCZOS),
                                     f'fit {s:g}' if s > 0 else 'today (fit 0)'))
        tiles += row_tiles
    S.sheet(tiles, 1 + len(strengths), os.path.join(a.out, f'{name}_preview_H{H:g}.png'))
    by = {}
    for s in strengths:
        sel = [r for r in rows if r['strength'] == s]
        by[f'{s:g}'] = {k: (float(np.mean([r[k] for r in sel if r[k] is not None]))
                           if any(r[k] is not None for r in sel) else None)
                        for k in ('mid_vs_sdr_stops', 'pop_stops', 'sdr_pop_stops', 'above_white',
                                  'bright_texture_vs_sdr', 'gain')}
    res = dict(clip=os.path.basename(a.clip), crop=[x, y, w, h], start=a.start, headroom=H,
               python_vs_swift=agree, by_strength=by, frames=rows)
    with open(os.path.join(a.out, f'{name}_H{H:g}.json'), 'w') as fh:
        json.dump(res, fh, indent=1)
    med = np.median([g['median_abs_stops'] for g in agree])
    print(f'{name}: python port vs Swift engine, median |difference| {med:.3f} stops '
          f'(p95 {np.median([g["p95_abs_stops"] for g in agree]):.3f})')
    for s, v in by.items():
        print(f'  fit {s}: gain {v["gain"]:.3f}, midtones vs SDR {v["mid_vs_sdr_stops"]:+.2f} stops, '
              f'highlight spread {v["pop_stops"]:.2f} stops (SDR {v["sdr_pop_stops"]:.2f})')


if __name__ == '__main__':
    main(sys.argv[1:])
