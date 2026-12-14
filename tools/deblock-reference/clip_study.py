"""O2 on real video: past-only vs past + future temporal deblock, and bit-depth expansion, at source resolution on
crops of an 8-bit clip, with an approximate high-precision reference from the same programme's 10-bit rendition.

Run: python3 -I tools/deblock-reference/clip_study.py SDR.mp4 [--hdr HLG.mp4] [--jobs 4] [--frames 100]
         [--out clip_results.json]

The clip used here (stand-in: the deblock-eval sky clips live only on the Mac) is the DVB Live Linear Caminandes
pair in data_video/virgin_candidates: the same programme as 8-bit HEVC SDR (BT.709) and 10-bit HEVC HLG, both
3840x2160, 50 fps, 1.6 Mb/s, frame for frame aligned. 1.6 Mb/s at 4K leaves large DC-coded blocks and
one-code bands in skies, which is what an HDR stretch magnifies.

Reference ('truth', approximate). Per window, a 1-D map from the HLG rendition's 10-bit luma code to the SDR luma
code, fitted on every pixel of the window (mean SDR code per HLG code, made monotonic, interpolated), applied to
the HLG luma: an estimate of the SDR picture with 4x finer steps. It is only as good as (a) a luma-only map between
two gradings (the real conversion also depends on colour) and (b) the HLG encode, which has blocks of its own at
the same bitrate. The fit's residual is reported; read it as a yardstick, not as ground truth.

Measures (all on luma, in 8-bit source codes, before any HDR curve; the stretch multiplies every variant's steps
alike, so the ranking holds; the names below are this study's own, not CAMBI):
- band_ref: mean |9x9 box of output - 9x9 box of the reference| in the smooth mask: banding and block levels that
  do not belong to the picture (motion_study's 'banding', with the reference in place of the synthetic truth).
- flat_residual: std of (output - 49x49 box mean) in the flat mask (metrics.flat_residual: banding at the plateau
  scale, needs no reference).
- contour: share of adjacent pairs in the smooth mask that differ by 0.5 code or more (a smooth ramp of under 0.5
  code per pixel has none once dequantized; an 8-bit staircase has one per band edge).
- grid8: share of steps > 0.5 code on 8-px block lines over the share off them (metrics.grid_step_ratio, period 8).
- mc_lf, legacy: flicker_mc.FlickerMeter on the window (outputs scaled x4 to the 10-bit code scale it expects);
  mc_lf is the one to read as visible flicker.
- detail: mean |output - source| outside the smooth mask (texture and edges must not move).
Masks: flat = aligned 32x32 source block spans <= 1 code; smooth = spans <= 3 codes (skies with a gradient).
"""
import argparse
import json
import os
import subprocess
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import bidir  # noqa: E402
import bidir_study  # noqa: E402
import flicker_mc as fm  # noqa: E402
import metrics  # noqa: E402

# (name, first frame, crop x, y, w, h): x, y multiples of 32 (the codec's blocks), away from the burnt-in caption.
WINDOWS = [
    ('dark-sky (shot start)', 1153, 0, 256, 1024, 576),
    ('penguin sky', 420, 0, 256, 1024, 576),
    ('ice and snow', 1950, 2816, 1536, 1024, 576),
    ('across a cut', 2180, 1536, 256, 1024, 576),
]


def read_luma(path, first, frames, x, y, w, h, ten_bit=False):
    """Luma of frames first..first+frames-1, cropped, as float codes: the Y plane exactly as stored (decoded by
    ffmpeg as planar 4:2:0, no scaling; ffmpeg's 'gray' conversion would stretch limited range to full range)."""
    fmt = 'yuv420p10le' if ten_bit else 'yuv420p'
    cmd = ['ffmpeg', '-v', 'error', '-threads', '2', '-i', path, '-vf',
           f"select='between(n\\,{first}\\,{first + frames - 1})',crop={w}:{h}:{x}:{y}",
           '-vsync', '0', '-f', 'rawvideo', '-pix_fmt', fmt, '-']
    raw = subprocess.run(cmd, check=True, capture_output=True).stdout
    return y_planes(raw, frames, w, h, ten_bit)


def y_planes(raw, frames, w, h, ten_bit=False):
    """The Y planes of raw planar 4:2:0 frames, as float codes."""
    dtype = np.uint16 if ten_bit else np.uint8
    a = np.frombuffer(raw, dtype=dtype)
    per = w * h + 2 * (w // 2) * (h // 2)
    assert a.size == frames * per, (a.size, frames, per)
    a = a.reshape(frames, per)[:, :w * h].reshape(frames, h, w).astype(np.float64)
    return list(a)


def fit_reference(sdr, hdr):
    """Monotonic map HLG code -> mean SDR code over the window; returns (reference frames, rms residual)."""
    s = np.concatenate([f.ravel() for f in sdr])
    hc = np.concatenate([f.ravel() for f in hdr]).astype(np.int64)
    total = np.bincount(hc, weights=s, minlength=1024)
    count = np.bincount(hc, minlength=1024)
    used = count > 20
    codes = np.nonzero(used)[0]
    means = total[used] / count[used]
    means = np.maximum.accumulate(means)    # monotonic
    table = np.interp(np.arange(1024), codes, means)
    # Interpolate between whole HLG codes is not needed: HLG luma is whole 10-bit codes.
    refs = [table[f.astype(np.int64)] for f in hdr]
    resid = float(np.sqrt(np.mean((np.concatenate([r.ravel() for r in refs]) - s) ** 2)))
    return refs, resid


def regrain(reference, grain_std, crf, seed=11):
    """A grainy 8-bit source with a known truth: reference + Gaussian grain (std grain_std codes, new every frame),
    rounded to 8 bits and coded with x265 (8-bit 4:2:0, flat chroma, CRF crf, preset medium), decoded back. The
    truth is the grain-free reference. Stand-in for a grainy sky clip: real picture content and a real encoder's
    blocks, synthetic grain."""
    rng = np.random.default_rng(seed)
    h, w = reference[0].shape
    frames = [np.clip(np.rint(r + rng.normal(0.0, grain_std, r.shape)), 0, 255).astype(np.uint8) for r in reference]
    planes = []
    for f in frames:
        planes.append(f.tobytes())
        planes.append(np.full((h // 2, w // 2), 128, np.uint8).tobytes() * 2)
    enc = ['ffmpeg', '-v', 'error', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', f'{w}x{h}', '-r', '50', '-i', '-',
           '-c:v', 'libx265', '-preset', 'medium', '-crf', str(crf), '-x265-params', 'log-level=error',
           '-pix_fmt', 'yuv420p', '-f', 'hevc', '-']
    bitstream = subprocess.run(enc, input=b''.join(planes), check=True, capture_output=True).stdout
    dec = ['ffmpeg', '-v', 'error', '-f', 'hevc', '-i', '-', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-']
    raw = subprocess.run(dec, input=bitstream, check=True, capture_output=True).stdout
    out = y_planes(raw, len(reference), w, h)
    kbps = len(bitstream) * 8 / (len(reference) / 50.0) / 1000.0
    return out, kbps


def smooth_mask(src, range_codes):
    return metrics.flat_mask(src, 32, range_codes)


def contour_share(y, mask):
    over = total = 0
    for axis in (0, 1):
        d = np.abs(np.diff(y, axis=axis))
        m = (mask[1:, :] & mask[:-1, :]) if axis == 0 else (mask[:, 1:] & mask[:, :-1])
        over += int((d[m] >= 0.5).sum())
        total += int(m.sum())
    return over / total if total else float('nan')


def window_job(args):
    (name, first, x, y, w, h), sdr_path, hdr_path, frames, labels, grain = args
    src = read_luma(sdr_path, first, frames, x, y, w, h)
    ref = None
    resid = None
    kbps = None
    if hdr_path:
        hdr = read_luma(hdr_path, first, frames, x, y, w, h, ten_bit=True)
        ref, resid = fit_reference(src, hdr)
    if grain:
        # The grainy stand-in: source = x265(reference + grain), truth = the reference itself (exact here).
        src, kbps = regrain(ref, grain[0], grain[1])
        resid = 0.0
    # Scene cuts inside the window: the forward pass finds them itself; recorded for the report.
    outputs, seconds, notes = {}, {}, {}
    for label in labels:
        t0 = time.time()
        outputs[label] = bidir_study.run(label, src, [])
        seconds[label] = (time.time() - t0) / frames
    # Whether the temporal path ran (grain found) at all on this window.
    probe = bidir.BidirectionalDeblock('past')
    probe.run(src)
    notes['single_frame_share'] = probe.output_filter.single_frames / frames
    notes['cuts_found'] = probe.forward.cuts
    notes['median_cell_noise'] = float(np.median([np.median(s['noise']) for s in probe.states]))
    meter = fm.FlickerMeter(labels)
    for t in range(frames):
        meter.add(src[t], {k: 4.0 * outputs[k][t] for k in labels})
    flick = meter.summary()
    rows = []
    for label in labels:
        out = outputs[label]
        r = {'label': label, 'seconds_per_frame': seconds[label]}
        band, flat_res, cont, grid, detail = [], [], [], [], []
        for t in range(frames):
            s = src[t]
            sm = smooth_mask(s, 3.0)
            fl = smooth_mask(s, 1.0)
            if ref is not None and sm.any():
                band.append(float(np.abs(metrics.box_mean(out[t], 9) - metrics.box_mean(ref[t], 9))[sm].mean()))
            flat_res.append(metrics.flat_residual(out[t], fl))
            cont.append(contour_share(out[t], sm))
            grid.append(metrics.grid_step_ratio(out[t], sm, 0.5, 8)[0])
            nd = ~sm
            detail.append(float(np.abs(out[t] - s)[nd].mean()) if nd.any() else float('nan'))
        r['band_ref'] = float(np.mean(band)) if band else None
        r['band_ref_first8'] = float(np.mean(band[:8])) if band else None
        r['flat_residual'] = float(np.nanmean(flat_res))
        r['contour'] = float(np.nanmean(cont))
        r['grid8'] = float(np.nanmean([g for g in grid if np.isfinite(g)])) if any(np.isfinite(grid)) else None
        r['detail'] = float(np.nanmean(detail))
        pn = flick['per_name'][label]
        r['mc_lf'] = pn['mc_lf']
        r['legacy_mean'] = pn['legacy_mean']
        rows.append(r)
    base = rows[0]
    for r in rows:
        r['mc_lf_vs_off'] = r['mc_lf'] / base['mc_lf'] - 1 if base['mc_lf'] else None
    info = {'first': first, 'frames': frames, 'crop': [x, y, w, h], 'reference_rms_residual': resid,
            'regrain': list(grain) if grain else None, 'kbps': kbps,
            'source_flat_grain': float(np.mean([np.std((s - metrics.box_mean(s, 3))[smooth_mask(s, 1.0)])
                                                for s in src if smooth_mask(s, 1.0).any()])),
            'smooth_share': float(np.mean([smooth_mask(s, 3.0).mean() for s in src])),
            'flat_share': float(np.mean([smooth_mask(s, 1.0).mean() for s in src])),
            'flicker_cuts': flick['cuts'], 'median_motion_px': flick['median_motion_px'], **notes}
    return name, info, rows


def print_window(name, info, rows):
    print(f"## {name}: frames {info['first']}-{info['first'] + info['frames'] - 1}, crop {info['crop']}, "
          f"smooth {info['smooth_share']:.0%}, flat {info['flat_share']:.0%}, ref resid "
          f"{info['reference_rms_residual'] if info['reference_rms_residual'] is None else round(info['reference_rms_residual'], 3)}, "
          f"single-frame path {info['single_frame_share']:.0%}, cell noise {info['median_cell_noise']:.3f}, "
          f"cuts {info['cuts_found']}, motion {info['median_motion_px']:.1f} px, source flat grain "
          f"{info['source_flat_grain']:.3f}" + (f", x265 {info['kbps']:.0f} kb/s" if info['kbps'] else ''))
    print(f"{'setting':<38}{'band_ref':>9}{'first8':>8}{'flatres':>8}{'contour':>9}{'grid8':>7}{'mc_lf':>8}"
          f"{'vs off':>8}{'detail':>8}{'s/frame':>8}")
    for r in rows:
        br = r['band_ref']
        f8 = r['band_ref_first8']
        print(f"{r['label']:<38}{(f'{br:9.4f}' if br is not None else '        -')}"
              f"{(f'{f8:8.4f}' if f8 is not None else '       -')}{r['flat_residual']:8.4f}{r['contour']:9.3%}"
              f"{(r['grid8'] or float('nan')):7.2f}{r['mc_lf']:8.4f}{r['mc_lf_vs_off']:+8.1%}{r['detail']:8.4f}"
              f"{r['seconds_per_frame']:8.2f}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('sdr')
    parser.add_argument('--hdr')
    parser.add_argument('--frames', type=int, default=100)
    parser.add_argument('--jobs', type=int, default=4)
    parser.add_argument('--window', help='run one window only (its name)')
    parser.add_argument('--regrain', type=float, help='grain std (codes): the grainy stand-in (needs --hdr)')
    parser.add_argument('--crf', type=int, default=30, help='x265 CRF for --regrain')
    parser.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                      'clip_results.json'))
    args = parser.parse_args()
    start = time.time()
    wins = [wd for wd in WINDOWS if not args.window or wd[0] == args.window]
    results = {}
    with ProcessPoolExecutor(args.jobs) as pool:
        futures = [pool.submit(window_job, (wd, args.sdr, args.hdr, args.frames, bidir_study.CONFIGS,
                                           (args.regrain, args.crf) if args.regrain else None))
                   for wd in wins]
        for f in futures:
            name, info, rows = f.result()
            results[name] = {'info': info, 'rows': rows}
            print_window(name, info, rows)
            sys.stdout.flush()
    print(f'{time.time() - start:.0f} s')
    with open(args.out, 'w') as f:
        json.dump({'sdr': os.path.basename(args.sdr), 'hdr': args.hdr and os.path.basename(args.hdr),
                   'regrain': args.regrain, 'crf': args.crf if args.regrain else None,
                   'configs': bidir_study.CONFIGS, 'windows': results}, f, indent=1)


if __name__ == '__main__':
    main()
