"""Flicker that highlight recovery adds on real video, from HDRSample --source-study dumps.

HDRSample --source-study ... --on-recovery 1 --dump-dir DIR --dump-frames N writes, per frame of the crop,
src-NNNN.u8 (stored 8-bit luma codes), off-NNNN.f32 and on-NNNN.f32 (BT.2020 luminance in 10-bit PQ codes).
This tool follows the picture's own motion, estimated on the source with flicker_mc.MotionField (branch
upgrade-metrics, tools/deblock-reference/flicker_mc.py), and measures, over the highlight region only:

  rough(P)   mean over pixels of |P_t - (P'_{t-1} + P'_{t+1}) / 2|, P' being the neighbouring frame read at the
             point the motion takes this pixel to (bilinear). A highlight that moves smoothly or brightens
             steadily scores 0; one that jumps up and down from frame to frame scores its size. Per panel (off,
             on), in PQ codes, and on / off.
  gain rough the same on g = on - off, the brightness recovery adds: the part of the on panel's roughness that
             recovery itself brings (the off panel's own noise cancels). p99 as well, and the share of pixels
             above 2 codes (about 2% luminance near 1000 nits; visible as a shimmer on a steady highlight).

Highlight region of frame t: pixels whose source luma is at least --near (default 222, where the recovery
weights start for limited-range video) or where on and off differ by more than 0.5 code, grown by 2 px. Pixels
the motion cannot follow (outside the frame, unreliable tiles) and frame triples across a scene cut are left out.

Several dump directories can be compared (for example the max-pool inside test on and off, from two runs with
SDR2HDR_HR_MAXPOOL unset and =0): each gets its own line.

    python3 -I clip_flicker.py --size 1024x576 [--mc PATH/flicker_mc.py] [--json out.json] DIR [DIR ...]
"""
import argparse
import glob
import importlib.util
import json
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_MC = os.path.join(HERE, '..', 'deblock-reference', 'flicker_mc.py')
NEAR_CODE = 222
GAIN_CODE = 0.5
VISIBLE_CODES = 2.0


def load_mc(path):
    spec = importlib.util.spec_from_file_location('flicker_mc', path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def dilate(mask, r):
    m = mask.copy()
    for _ in range(r):
        p = np.pad(m, 1)
        m = p[1:-1, 1:-1] | p[:-2, 1:-1] | p[2:, 1:-1] | p[1:-1, :-2] | p[1:-1, 2:]
    return m


def read_dumps(directory, w, h, panels=('off', 'on')):
    """[(src, {panel: frame})] in frame order, as float64."""
    frames = []
    for path in sorted(glob.glob(os.path.join(directory, 'src-*.u8'))):
        n = os.path.basename(path)[len('src-'):-len('.u8')]
        src = np.fromfile(path, np.uint8).astype(np.float64)
        if src.size != w * h:
            raise SystemExit(f'{path}: {src.size} bytes, expected {w}x{h}')
        out = {}
        for p in panels:
            f = os.path.join(directory, f'{p}-{n}.f32')
            if not os.path.exists(f):
                raise SystemExit(f'{f} missing (run HDRSample with --on-recovery and --dump-dir)')
            out[p] = np.fromfile(f, '<f4').astype(np.float64).reshape(h, w)
        frames.append((src.reshape(h, w), out))
    return frames


def measure(sources, panels, mc, motion=None, near=NEAR_CODE):
    """sources: list of 2-D source luma (8-bit codes). panels: {'off': [...], 'on': [...]} same length.
    motion: optional callable (prev, cur) -> field with vy, vx, cut, pixel_reliable() (default MotionField).
    Returns a summary dict."""
    n = len(sources)
    if motion is None:
        motion = lambda a, b: mc.MotionField(a, b)
    fields = [None] + [motion(sources[t - 1], sources[t]) for t in range(1, n)]
    rough = {k: [] for k in panels}
    gain = []
    g = [panels['on'][i] - panels['off'][i] for i in range(n)]
    triples = cuts = 0
    for t in range(1, n - 1):
        back, fwd = fields[t], fields[t + 1]
        if back.cut or fwd.cut:
            cuts += 1
            continue
        off, on = panels['off'], panels['on']
        region = (sources[t] >= near) | (np.abs(on[t] - off[t]) > GAIN_CODE)
        region = dilate(region, 2)
        # previous frame at p - v(t-1 -> t); next frame at p + v(t -> t+1)
        _, inside_b = mc.warp(sources[t - 1], back.vy, back.vx)
        _, inside_f = mc.warp(sources[t + 1], -fwd.vy, -fwd.vx)
        ok = region & back.pixel_reliable() & inside_b & inside_f
        rel_f = fwd.pixel_reliable()
        ok &= mc.warp(rel_f.astype(float), -fwd.vy, -fwd.vx)[0] > 0.99
        if not ok.any():
            continue
        triples += 1

        def r(seq):
            p = mc.warp(seq[t - 1], back.vy, back.vx)[0]
            q = mc.warp(seq[t + 1], -fwd.vy, -fwd.vx)[0]
            return np.abs(seq[t] - 0.5 * (p + q))[ok]

        for k in panels:
            rough[k].append(r(panels[k]))
        gain.append(r(g))
    out = dict(frames=n, triples=triples, cuts=cuts)
    if not triples:
        out['note'] = 'no highlight pixels the motion could follow'
        return out
    for k in panels:
        a = np.concatenate(rough[k])
        out[f'{k}_rough'] = float(a.mean())
        out[f'{k}_rough_p99'] = float(np.percentile(a, 99))
    out['on_over_off'] = out['on_rough'] / max(out['off_rough'], 1e-9)
    g_all = np.concatenate(gain)
    out.update(gain_rough=float(g_all.mean()), gain_rough_p99=float(np.percentile(g_all, 99)),
               gain_share_over_2=float((g_all > VISIBLE_CODES).mean()), pixels=int(g_all.size))
    return out


def line(name, s):
    if 'note' in s:
        return f'{name}: {s["note"]} ({s["frames"]} frames)'
    return (f'{name}: on/off {s["on_over_off"]:.3f}  (off {s["off_rough"]:.3f}, on {s["on_rough"]:.3f} PQ codes)  '
            f'recovery gain rough {s["gain_rough"]:.3f}, p99 {s["gain_rough_p99"]:.2f}, '
            f'>2 codes {100 * s["gain_share_over_2"]:.2f}%  [{s["triples"]} triples, {s["cuts"]} cut]')


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('dirs', nargs='+', help='HDRSample --dump-dir folders (off and on panels)')
    ap.add_argument('--size', required=True, help='crop WxH, e.g. 1024x576')
    ap.add_argument('--mc', default=DEFAULT_MC, help='path to flicker_mc.py (branch upgrade-metrics)')
    ap.add_argument('--near', type=float, default=NEAR_CODE, help='source luma code where the region starts')
    ap.add_argument('--json', help='write the summaries here')
    a = ap.parse_args(argv)
    if not os.path.exists(a.mc):
        raise SystemExit(f'flicker_mc.py not found at {a.mc} (git show origin/upgrade-metrics:tools/deblock-reference/flicker_mc.py)')
    mc = load_mc(a.mc)
    w, h = (int(v) for v in a.size.lower().split('x'))
    results = {}
    for d in a.dirs:
        frames = read_dumps(d, w, h)
        if len(frames) < 3:
            raise SystemExit(f'{d}: {len(frames)} frames dumped, need at least 3')
        src = [f[0] for f in frames]
        panels = {k: [f[1][k] for f in frames] for k in ('off', 'on')}
        results[d] = measure(src, panels, mc, near=a.near)
        print(line(os.path.basename(os.path.normpath(d)), results[d]), flush=True)
    if a.json:
        with open(a.json, 'w') as fh:
            json.dump(results, fh, indent=1)


if __name__ == '__main__':
    sys.exit(main())
