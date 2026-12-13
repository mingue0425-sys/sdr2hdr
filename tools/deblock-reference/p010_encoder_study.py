"""Round 5 (branch deblock-p010), part 1: what the staircase looks like in 10-bit decodes (P010 input).

The 8-bit study modelled the codec (synthetic.encode: DC-only blocks rounded to whole codes). For 10 bits the size
of a step is no longer "one code" by construction, so this script asks real encoders: it renders the round 4 sky
(synthetic._scene_truth: sunset slope, texture, 2/3-code edges, a dither patch; 1 px/frame pan, 24 frames of
1280x720) in 10-bit code units (8-bit code v = 10-bit code 4v, limited range), encodes it with libvpx-vp9
(profile 2), libsvtav1 and libx265 at 10 bits through ffmpeg, decodes to yuv420p10le and measures the luma.

Sources (what was fed to the encoder):
- 'm8': an 8-bit master, rint(truth8) x 4. Most 10-bit SDR files are made from 8-bit masters (anime and other
  x265 10-bit releases, Main10 re-encodes); the master's own one-code contours are 4-code steps here.
- 'm10': a 10-bit master, rint(4 truth8): the steps can only come from the codec.
- 'c8': the 8-bit baseline, the 8-bit master encoded at 8 bits (today's NV12 case), decoded and x 4.
- 're': a c8 decode (VP9 or AV1 at streaming quality) x 4 re-encoded with x265 Main10 at high quality: the
  player's re-encode path with Main10 (docs/AV1_MAIN10_REENCODE_NOTES.md option 1). VideoToolbox is not
  available here; x265 at crf 18 stands in for hevc_videotoolbox -q:v 75.

Measured on frames 8-23 in the sky (outside the detail regions, 33-px margin), all in 10-bit codes:
- steps: histogram of |adjacent difference| for differences >= 1 (1, 2, 3, 4, 5-7, >= 8) and the share that are
  multiples of 4;
- grid: for periods 4...64, the share of steps (|d| >= 1) that sit on a grid line times the period (1: no
  alignment, p: every step on the grid);
- cells: 8x8 cells inside the sky by max - min (0, 1, 2, 3, 4, >= 5);
- banding: mean |9x9 box of output - 9x9 box of truth|, as in motion_study;
- residue: share of sky pixels whose code mod 4 is the most common residue (1.0: exact 8-bit plateaus x 4);
- flicker: mean |y(t) - y(t-1)| in the sky.

Run: python3 -I tools/deblock-reference/p010_encoder_study.py [--quick] [--work DIR] [--out p010_encoder_results.json]
Needs ffmpeg with libvpx-vp9, libsvtav1 and libx265 built with 10-bit support. Decodes are kept in --work as .npy
for p010_study.py.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import metrics  # noqa: E402
import synthetic  # noqa: E402

H, W, FRAMES, SKIP, FPS = 720, 1280, 24, 8, 24

SCENES = {'sky75': 75.0, 'sky220': 220.0}

# (name, ffmpeg codec args) for 10-bit and 8-bit encodes at two qualities: 'stream' (a YouTube-like rate on a
# 720p sky) and 'high'.
CODECS = {
    'vp9': lambda q, ten: ['-c:v', 'libvpx-vp9', '-profile:v', '2' if ten else '0', '-crf', str(q), '-b:v', '0',
                           '-deadline', 'good', '-cpu-used', '4', '-row-mt', '1', '-g', '240'],
    'av1': lambda q, ten: ['-c:v', 'libsvtav1', '-preset', '8', '-crf', str(q), '-g', '240',
                           '-svtav1-params', 'film-grain=0'],
    'hevc': lambda q, ten: ['-c:v', 'libx265', '-preset', 'medium', '-crf', str(q),
                            '-x265-params', 'log-level=error:keyint=240'],
}
QUALITY = {'vp9': {'stream': 45, 'high': 30}, 'av1': {'stream': 50, 'high': 30},
           'hevc': {'stream': 32, 'high': 20}}
REENCODE_CRF = 18


def truth_frames(plateau, frames=FRAMES):
    """Truth in 8-bit code units per frame and the sky masks (as in synthetic.make_sequence, pan 1, no grain)."""
    rng = np.random.default_rng(7)
    fields = (rng.uniform(-2, 2, size=(H, W)), rng.uniform(-0.5, 0.5, size=(H, W)))
    truths, skies, details = [], [], []
    for f in range(frames):
        yc, xc = synthetic._content(H, W, f, pan=1.0)
        t, masks = synthetic._scene_truth(yc, xc, f, fields, plateau=plateau)
        detail = masks['texture'] | masks['edge3'] | masks['edge2'] | masks['grain']
        sky = ~detail & (metrics.box_mean(detail.astype(np.float64), 33) == 0)
        truths.append(t)
        skies.append(sky)
        details.append(masks['texture'] | masks['edge3'] | masks['edge2'])
    return truths, skies, details


def _raw(frames, ten):
    """yuv420p10le (or yuv420p) bytes with neutral chroma."""
    out = bytearray()
    for y in frames:
        if ten:
            out += np.clip(y, 0, 1023).astype('<u2').tobytes()
            out += np.full((H // 2) * (W // 2) * 2, 512, dtype='<u2').tobytes()
        else:
            out += np.clip(y, 0, 255).astype(np.uint8).tobytes()
            out += np.full((H // 2) * (W // 2) * 2, 128, dtype=np.uint8).tobytes()
    return bytes(out)


def encode_decode(frames, codec, q, ten, path):
    """Encode frames (luma code arrays at the encode depth) and return the decoded luma in 10-bit codes
    (an 8-bit decode is multiplied by 4)."""
    pix = 'yuv420p10le' if ten else 'yuv420p'
    cmd = (['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', pix, '-s', f'{W}x{H}', '-r', str(FPS),
            '-color_range', 'tv', '-i', '-', '-pix_fmt', pix] + CODECS[codec](q, ten) + [path])
    enc = subprocess.run(cmd, input=_raw(frames, ten), capture_output=True)
    if enc.returncode:
        sys.stderr.write(enc.stderr.decode(errors='replace'))
        raise SystemExit(f'encode failed: {codec} q {q}')
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', 'yuv420p10le', '-'],
                         check=True, capture_output=True).stdout
    size = os.path.getsize(path)
    per = H * W * 3 // 2
    data = np.frombuffer(raw, dtype='<u2')
    n = data.size // per
    luma = [data[i * per:i * per + H * W].reshape(H, W).astype(np.float64) for i in range(n)]
    if not ten:
        # ffmpeg's yuv420p -> yuv420p10le conversion for limited range is an exact left shift by 2.
        assert all((y % 4 == 0).all() for y in luma)
    return luma, size


def analyse(decoded, truth10, skies):
    steps = np.zeros(6)
    mult4 = total = 0
    grid = {p: [0, 0] for p in (4, 8, 16, 32, 64)}
    cells = np.zeros(6)
    band, flick, resid = [], [], []
    jumps, bounds, err = [], [], []
    for t in range(SKIP, len(decoded)):
        y, sky = decoded[t], skies[t]
        for axis in (0, 1):
            d = np.abs(np.diff(y, axis=axis))
            m = (sky[1:, :] & sky[:-1, :]) if axis == 0 else (sky[:, 1:] & sky[:, :-1])
            coord = (np.arange(1, y.shape[axis])[:, None] if axis == 0 else np.arange(1, y.shape[1])[None, :])
            coord = np.broadcast_to(coord, d.shape)
            sel = m & (d >= 1)
            v = d[sel]
            total += v.size
            mult4 += int((v % 4 == 0).sum())
            steps += [np.sum(v == 1), np.sum(v == 2), np.sum(v == 3), np.sum(v == 4),
                      np.sum((v >= 5) & (v < 8)), np.sum(v >= 8)]
            c = coord[sel]
            for p in grid:
                grid[p][0] += int((c % p == 0).sum())
                grid[p][1] += c.size
        hc, wc = H // 8, W // 8
        blocks = y[:hc * 8, :wc * 8].reshape(hc, 8, wc, 8)
        inside = sky[:hc * 8, :wc * 8].reshape(hc, 8, wc, 8).all(axis=(1, 3))
        r = (blocks.max(axis=(1, 3)) - blocks.min(axis=(1, 3)))[inside]
        cells += [np.sum(r == 0), np.sum(r == 1), np.sum(r == 2), np.sum(r == 3), np.sum(r == 4), np.sum(r >= 5)]
        band.append(float(np.abs(metrics.box_mean(y, 9) - metrics.box_mean(truth10[t], 9))[sky].mean()))
        # Level jumps: the cell-mean error (decode - truth) differenced between neighbouring cells, so the truth's
        # own slope drops out and what is left is the step the codec put between two cells. Each jump is filed by
        # the largest power of two (8...64) that divides its boundary's coordinate.
        ce = (blocks.mean(axis=(1, 3)) - truth10[t][:hc * 8, :wc * 8].reshape(hc, 8, wc, 8).mean(axis=(1, 3)))
        for axis in (0, 1):
            dj = np.abs(np.diff(ce, axis=axis))
            ok = (inside[1:, :] & inside[:-1, :]) if axis == 0 else (inside[:, 1:] & inside[:, :-1])
            b = (np.arange(1, ce.shape[axis]) * 8)
            b = np.broadcast_to(b[:, None] if axis == 0 else b[None, :], dj.shape)
            jumps.append(dj[ok])
            bounds.append(b[ok])
        e = (y - truth10[t])[sky]
        err.append(float(np.std(e)))
        res = (y[sky] % 4).astype(np.int64)
        resid.append(np.bincount(res, minlength=4).max() / res.size)
        if t > SKIP:
            m = sky & skies[t - 1]
            flick.append(float(np.abs(y - decoded[t - 1])[m].mean()))
    j = np.concatenate(jumps)
    b = np.concatenate(bounds)
    big = j > 1.0
    on = {str(p): round(float((b[big] % p == 0).mean() * p / 8), 3) if big.any() else None for p in (16, 32, 64)}
    return {
        'jump_p50_p90_p99': [round(float(np.percentile(j, q)), 3) for q in (50, 90, 99)],
        'jump_share_gt': {str(k): round(float((j > k).mean()), 4) for k in (1, 2, 3, 4, 6)},
        'jump_grid': on,
        'err_std': round(float(np.mean(err)), 4),
        'steps': (steps / max(total, 1)).round(4).tolist(),
        'steps_mult4': round(mult4 / max(total, 1), 4),
        'step_density': round(total / sum(int(s.sum()) * 2 for s in skies[SKIP:]), 5),
        'grid': {str(p): round(a / max(b, 1) * p, 3) for p, (a, b) in grid.items()},
        'cells': (cells / max(cells.sum(), 1)).round(4).tolist(),
        'banding': round(float(np.mean(band)), 4),
        'residue_top': round(float(np.mean(resid)), 4),
        'flicker': round(float(np.mean(flick)), 4),
    }


def reanalyse(args):
    """Measure every decode saved by an earlier run (no encoding), keeping its size from the old results file."""
    old = {}
    if os.path.exists(args.out):
        with open(args.out) as f:
            old = json.load(f)['results']
    results = {}
    for scene, plateau in SCENES.items():
        tpath = os.path.join(args.work, f'{scene}-truth10.npy')
        if not os.path.exists(tpath):
            continue
        truths, skies, _ = truth_frames(plateau)
        truth10 = [4.0 * t for t in truths]
        for name in sorted(os.listdir(args.work)):
            if not (name.startswith(scene + '-') and name.endswith('.npy')) or name[len(scene) + 1:-4] in (
                    'truth10', 'sky', 'detail'):
                continue
            label = name[len(scene) + 1:-4].replace('-', '>').replace('_', ' ')
            dec = [d.astype(np.float64) for d in np.load(os.path.join(args.work, name))]
            row = analyse(dec, truth10, skies)
            prev = old.get(f'{scene} | {label}', {})
            if 'kbit_per_frame' in prev:
                row['kbit_per_frame'] = prev['kbit_per_frame']
            results[f'{scene} | {label}'] = row
            print(f'{scene} | {label:22s} {row}', flush=True)
        for mname, m in (('m8', [4.0 * np.rint(t) for t in truths]), ('m10', [np.rint(4.0 * t) for t in truths])):
            row = analyse(m, truth10, skies)
            results[f'{scene} | master {mname}'] = row
    with open(args.out, 'w') as f:
        json.dump({'frames': FRAMES, 'skip': SKIP, 'size': [W, H], 'quality': QUALITY,
                   'reencode_crf': REENCODE_CRF, 'results': results}, f, indent=1)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--quick', action='store_true', help='sky75 only, stream quality only')
    ap.add_argument('--work', default=os.path.join(tempfile.gettempdir(), 'p010-study'))
    ap.add_argument('--reanalyse', action='store_true', help='measure the decodes already saved in --work')
    ap.add_argument('--out', default=os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                                  'p010_encoder_results.json'))
    args = ap.parse_args()
    os.makedirs(args.work, exist_ok=True)
    results = {}
    if args.reanalyse:
        reanalyse(args)
        return
    scenes = {'sky75': 75.0} if args.quick else SCENES
    qualities = ('stream',) if args.quick else ('stream', 'high')
    for scene, plateau in scenes.items():
        truths, skies, details = truth_frames(plateau)
        truth10 = [4.0 * t for t in truths]
        np.save(os.path.join(args.work, f'{scene}-truth10.npy'), np.stack(truth10).astype(np.float32))
        np.save(os.path.join(args.work, f'{scene}-sky.npy'), np.stack(skies))
        np.save(os.path.join(args.work, f'{scene}-detail.npy'), np.stack(details))
        masters = {'m8': [4.0 * np.rint(t) for t in truths], 'm10': [np.rint(4.0 * t) for t in truths]}
        runs = []
        for codec in CODECS:
            for quality in qualities:
                q = QUALITY[codec][quality]
                runs.append((f'm8>{codec}10 {quality}', masters['m8'], codec, q, True))
                runs.append((f'm10>{codec}10 {quality}', masters['m10'], codec, q, True))
                runs.append((f'c8 {codec}8 {quality}', [m / 4.0 for m in masters['m8']], codec, q, False))
        for label, frames, codec, q, ten in runs:
            t0 = time.time()
            path = os.path.join(args.work, f"{scene}-{label.replace(' ', '_').replace('>', '-')}.mkv")
            dec, size = encode_decode(frames, codec, q, ten, path)
            np.save(path[:-4] + '.npy', np.stack(dec).astype(np.uint16))
            row = analyse(dec, truth10, skies)
            row['kbit_per_frame'] = round(size * 8 / 1000 / len(dec), 1)
            results[f'{scene} | {label}'] = row
            print(f'{scene} | {label:22s} {time.time() - t0:5.1f}s {row}', flush=True)
            if label.startswith('c8') and label.endswith('stream') and codec in ('vp9', 'av1'):
                rl = f're {codec}8>hevc10'
                rpath = os.path.join(args.work, f'{scene}-{rl.replace(" ", "_").replace(">", "-")}.mkv')
                rdec, rsize = encode_decode(dec, 'hevc', REENCODE_CRF, True, rpath)
                np.save(rpath[:-4] + '.npy', np.stack(rdec).astype(np.uint16))
                row = analyse(rdec, truth10, skies)
                row['kbit_per_frame'] = round(rsize * 8 / 1000 / len(rdec), 1)
                results[f'{scene} | {rl}'] = row
                print(f'{scene} | {rl:22s} {row}', flush=True)
        for name, m in masters.items():
            row = analyse(m, truth10, skies)
            results[f'{scene} | master {name}'] = row
            print(f'{scene} | master {name:15s} {row}', flush=True)
    with open(args.out, 'w') as f:
        json.dump({'frames': FRAMES, 'skip': SKIP, 'size': [W, H], 'quality': QUALITY,
                   'reencode_crf': REENCODE_CRF, 'results': results}, f, indent=1)


if __name__ == '__main__':
    main()
