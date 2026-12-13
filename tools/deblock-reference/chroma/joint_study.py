"""Luma and chroma deblock together, 8-bit and 10-bit (branch deblock-chroma-p010). Writes joint_results.json.

The four chroma_synthetic skies (sunset, bluesky, glow, dusk) with their details (red disc, 2-px cyan line, dark
building, 2-code tint patch, luma +-2 / chroma +-0.6 code texture), 24 frames of 1280x720 panning 1 px/frame, as a
float master (truth). Sources:
- 's8': the chroma study's own coder (luma DC 0.8 code, chroma DC 2.0 code on 32/16-px blocks), 8 bits.
- 'c8': the 8-bit master (rint) encoded with x265 8-bit (crf 32), decoded: today's NV12 case.
- 'm8-hevc10', 'm8-av1': the 8-bit master written into 10 bits (x 4) and encoded with x265 Main10 (crf 32) or
  SVT-AV1 10-bit (crf 50): 8-bit-origin content in a 10-bit file.
- 'm10-hevc10', 'm10-av1': a 10-bit master (rint(4 truth)) through the same encoders: native 10-bit.
- 're-av1': an SVT-AV1 8-bit (crf 50) decode x 4 re-encoded with x265 Main10 at crf 18 (round 5's re-encode).
- '+grain' (glow only): grain added to the decode every frame: c8 luma std 0.2 / chroma 0.35 code; m8-hevc10
  luma 0.8 / chroma 1.4 10-bit codes (round 5's luma grain, the chroma study's 0.35 x 4).
Qualities are round 5's 'stream' settings (p010_encoder_study.QUALITY).

Methods: 'off'; 'L' luma R4 (8-bit motion.MotionDeblock, 10-bit p010.MotionDeblockP010, STEP 4, blended plane);
'C' chroma R4c (8-bit chroma_deblock.ChromaDeblock(temporal), 10-bit chroma_p010.ChromaDeblockP010); 'LC' both;
on m8-hevc10 and m10-av1 also 'C2'/'LC2' (chroma STEP 2). Luma and chroma filters read the decoded picture only
(the chroma guard reads decoded luma), so 'LC' combines the 'L' luma with the 'C' chroma.

Measured on frames 8...23 against the truth's HDR output (calibratedV5 model, nearest chroma upsampling), Delta E ITP:
- sky: luma px at least 24 px from every detail and 12 px from the frame edge; err95 = 95th percentile of the error,
  err95c the same on the chroma terms only; steps = neighbour steps (4 px apart) larger than the truth's by > 1 per
  Mpx of sky.
- flicker: mean Delta E between consecutive outputs after undoing the pan, over the sky (as chroma_study part C).
- texture kept: fine detail energy (std minus 5x5 mean) inside the texture patch, luma and chroma, after / off.
- tint kept: the tint patch's Cb and Cr offset against a ring around it, after / truth.
- edge: 95th percentile of chroma Delta E within 6 px of the details, after minus off.
- added step: the seam rule per plane (largest output step between neighbours with equal source codes), in 8-bit
  codes (10-bit / 4); luma limit 0.25.

Run: python3 -I tools/deblock-reference/chroma/joint_study.py [--quick] [--jobs 4]   (~25 min with 4 jobs)
Needs ffmpeg with libx265 (8/10-bit) and libsvtav1.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile
import time
from multiprocessing import Pool

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.path.insert(0, os.path.dirname(HERE))

import numpy as np  # noqa: E402
import chroma_deblock as cd  # noqa: E402
import chroma_p010 as cp  # noqa: E402
import chroma_synthetic as cs  # noqa: E402
import hdr_model as hm  # noqa: E402
import measure as ms  # noqa: E402
import motion  # noqa: E402
import p010  # noqa: E402

H, W, FRAMES, SKIP, FPS = 720, 1280, 24, 8, 24
SOURCES = ['s8', 'c8', 'm8-hevc10', 'm8-av1', 'm10-hevc10', 'm10-av1', 're-av1']
GRAIN = {'c8+grain': ('c8', 0.2, 0.35), 'm8-hevc10+grain': ('m8-hevc10', 0.8, 1.4)}
STEP2 = ('m8-hevc10', 'm10-av1')


def master(scene):
    """Float truth per frame (luma res), float stored Y (luma res) and Cb/Cr (chroma res), detail masks."""
    out = []
    for t in range(FRAMES):
        out.append(cs.make_frame(scene, H, W, chroma_dc=None, luma='exact', detail=True, shift=float(t)))
    return out


def _raw(planes, ten):
    buf = bytearray()
    for y, cb, cr in planes:
        for p in (y, cb, cr):
            if ten:
                buf += np.clip(np.rint(p), 0, 1023).astype('<u2').tobytes()
            else:
                buf += np.clip(np.rint(p), 0, 255).astype(np.uint8).tobytes()
    return bytes(buf)


def codec_args(codec, ten):
    if codec == 'hevc':
        return ['-c:v', 'libx265', '-preset', 'medium', '-crf', '32', '-x265-params', 'log-level=error:keyint=240']
    if codec == 'hevc-high':
        return ['-c:v', 'libx265', '-preset', 'medium', '-crf', '18', '-x265-params', 'log-level=error:keyint=240']
    return ['-c:v', 'libsvtav1', '-preset', '8', '-crf', '50', '-g', '240', '-svtav1-params', 'film-grain=0']


def encode_decode(planes, codec, ten, work):
    """planes: [(y, cb, cr)] at the encode depth. Returns decoded [(y, cb, cr)] in 10-bit codes (8-bit decodes x 4,
    ffmpeg's limited-range yuv420p -> yuv420p10le is an exact shift)."""
    pix = 'yuv420p10le' if ten else 'yuv420p'
    path = os.path.join(work, f'{codec}-{int(ten)}-{os.getpid()}-{time.time_ns()}.mkv')
    cmd = (['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', pix, '-s', f'{W}x{H}', '-r', str(FPS),
            '-color_range', 'tv', '-i', '-', '-pix_fmt', pix] + codec_args(codec, ten) + [path])
    enc = subprocess.run(cmd, input=_raw(planes, ten), capture_output=True)
    if enc.returncode:
        sys.stderr.write(enc.stderr.decode(errors='replace'))
        raise SystemExit(f'encode failed: {codec}')
    raw = subprocess.run(['ffmpeg', '-v', 'error', '-i', path, '-f', 'rawvideo', '-pix_fmt', 'yuv420p10le', '-'],
                         check=True, capture_output=True).stdout
    size = os.path.getsize(path)
    os.remove(path)
    data = np.frombuffer(raw, dtype='<u2').astype(np.float64)
    hc, wc = H // 2, W // 2
    per = H * W + 2 * hc * wc
    dec = []
    for i in range(data.size // per):
        f = data[i * per:(i + 1) * per]
        dec.append((f[:H * W].reshape(H, W), f[H * W:H * W + hc * wc].reshape(hc, wc),
                    f[H * W + hc * wc:].reshape(hc, wc)))
    return dec, size


def make_source(scene, source, frames, work):
    """Decoded frames [(y, cb, cr)] and the bit depth the filters see (8 or 10)."""
    m8 = [(np.rint(f['y']), np.rint(f['cb']), np.rint(f['cr'])) for f in frames]
    m10 = [(np.rint(4 * f['y']), np.rint(4 * f['cb']), np.rint(4 * f['cr'])) for f in frames]
    if source == 's8':
        out = []
        for t in range(FRAMES):
            g = cs.make_frame(scene, H, W, chroma_dc=2.0, luma='coded', detail=True, shift=float(t))
            out.append((g['y'], g['cb'], g['cr']))
        return out, 8, 0
    if source == 'c8':
        dec, size = encode_decode(m8, 'hevc', False, work)
        return [tuple(p / 4 for p in d) for d in dec], 8, size
    if source == 're-av1':
        first, _ = encode_decode(m8, 'av1', False, work)
        dec, size = encode_decode(first, 'hevc-high', True, work)
        return dec, 10, size
    src = m8 if source.startswith('m8') else m10
    if source.startswith('m8'):
        src = [tuple(4 * p for p in s) for s in m8]
    codec = 'hevc' if source.endswith('hevc10') else 'av1'
    dec, size = encode_decode(src, codec, True, work)
    return dec, 10, size


def add_grain(dec, depth, luma_std, chroma_std, seed=11):
    rng = np.random.default_rng(seed)
    top = 255 if depth == 8 else 1023
    return [tuple(np.clip(np.rint(p + rng.normal(0, s, p.shape)), 0, top)
                  for p, s in zip(d, (luma_std, chroma_std, chroma_std))) for d in dec]


def border(m):
    out = np.ones((H, W), bool)
    out[:m] = out[-m:] = False
    out[:, :m] = out[:, -m:] = False
    return out


def dilate(m, r):
    out = m.copy()
    for dy in range(-r, r + 1):
        out |= np.roll(m, dy, 0)
    acc = out.copy()
    for dx in range(-r, r + 1):
        acc |= np.roll(out, dx, 1)
    return acc


def filters(depth, chroma_step=None):
    if depth == 8:
        return motion.MotionDeblock(variant='128'), cd.ChromaDeblock(temporal=True)
    step = p010.STEP if chroma_step is None else chroma_step
    return p010.MotionDeblockP010(), cp.ChromaDeblockP010(step=step)


def run(job):
    scene, source, work = job
    t0 = time.time()
    frames = master(scene)
    base = GRAIN[source][0] if source in GRAIN else source
    dec, depth, size = make_source(scene, base, frames, work)
    if source in GRAIN:
        dec = add_grain(dec, depth, GRAIN[source][1], GRAIN[source][2])
    unit = 1.0 if depth == 8 else 4.0
    luma_f, chroma_f = filters(depth)
    chroma2 = filters(depth, 2.0)[1] if source in STEP2 else None
    ly, cc, cc2 = [], [], []
    for y, cb, cr in dec:
        ly.append(luma_f(y))
        cc.append(chroma_f(cb, cr, y))
        if chroma2 is not None:
            cc2.append(chroma2(cb, cr, y))
    methods = {'off': lambda t: (dec[t][0], dec[t][1], dec[t][2]),
               'L': lambda t: (ly[t], dec[t][1], dec[t][2]),
               'C': lambda t: (dec[t][0],) + tuple(cc[t]),
               'LC': lambda t: (ly[t],) + tuple(cc[t])}
    if cc2:
        methods['C2'] = lambda t: (dec[t][0],) + tuple(cc2[t])
        methods['LC2'] = lambda t: (ly[t],) + tuple(cc2[t])

    stats = {m: dict(err95=[], err95c=[], steps=[], flick=[], lum_tex=[], chr_tex=[], tint_cb=[], tint_cr=[],
                     edge95=[], added_y=0.0, added_c=0.0) for m in methods}
    prev = {m: None for m in methods}
    truth_flick = []
    truth_tex = dict(l=[], c=[])
    prev_ref = None
    for t in range(FRAMES):
        f = frames[t]
        ty, tcb, tcr = f['truth']
        ref = ms.output(ty, tcb, tcr, 'v5')
        details = f['disc'] | f['line'] | f['building'] | f['tint'] | f['texture']
        sky = ~dilate(details, 24) & border(12)
        edge = (details ^ np.roll(details, 1, 0)) | (details ^ np.roll(details, 1, 1))
        band = dilate(edge, 6) & border(12)
        tex = f['texture'] & ~dilate(~f['texture'], 8)
        ctex = tex[1::2, ::2]
        tint = f['tint'] & ~dilate(~f['tint'], 4)
        ring = dilate(f['tint'], 12) & ~dilate(f['tint'], 4)
        t_cb = tcb[tint].mean() - tcb[ring].mean()
        t_cr = tcr[tint].mean() - tcr[ring].mean()
        if t >= SKIP:
            truth_tex['l'].append(ms.detail_energy(ty, tex))
            truth_tex['c'].append(ms.detail_energy(f['cb'], ctex) + ms.detail_energy(f['cr'], ctex))
        if prev_ref is not None and t >= SKIP:
            truth_flick.append(float(hm.delta_itp(ref[:, 1:], prev_ref[:, :-1])[sky[:, 1:]].mean()))
        prev_ref = ref
        outs = {}
        for m, get in methods.items():
            y, cb, cr = (np.asarray(p, dtype=np.float64) / unit for p in get(t))
            ucb, ucr = cs.upsample(cb, H, W, 'nearest'), cs.upsample(cr, H, W, 'nearest')
            out = ms.output(y, ucb, ucr, 'v5')
            outs[m] = (y, cb, cr, out)
            s = stats[m]
            if prev[m] is not None and t >= SKIP:
                s['flick'].append(float(hm.delta_itp(out[:, 1:], prev[m][:, :-1])[sky[:, 1:]].mean()))
            prev[m] = out
            if t < SKIP:
                continue
            r = ms.report(out, ref, sky)
            s['err95'].append(r['err_p95'])
            s['err95c'].append(r['err_chroma_p95'])
            s['steps'].append(r['steps_over_1_per_mpx'])
            s['lum_tex'].append(ms.detail_energy(y, tex))
            s['chr_tex'].append(ms.detail_energy(cb, ctex) + ms.detail_energy(cr, ctex))
            s['tint_cb'].append((ucb[tint].mean() - ucb[ring].mean()) / t_cb)
            s['tint_cr'].append((ucr[tint].mean() - ucr[ring].mean()) / t_cr)
            dch = hm.delta_itp(out, ref, chroma_only=True)
            s['edge95'].append(float(np.percentile(dch[band], 95)))
        if t >= SKIP:
            y0, cb0, cr0, _ = outs['off']
            cmask = border(12)[1::2, ::2]
            for m in methods:
                y1, cb1, cr1, _ = outs[m]
                s = stats[m]
                s['added_y'] = max(s['added_y'], ms.added_step(y0, y1, border(12)))
                s['added_c'] = max(s['added_c'], ms.added_step(cb0, cb1, cmask), ms.added_step(cr0, cr1, cmask))
    rows = []
    off = stats['off']
    for m, s in stats.items():
        rows.append(dict(scene=scene, source=source, depth=depth, method=m, bytes=size,
                         err95=float(np.mean(s['err95'])), err95c=float(np.mean(s['err95c'])),
                         steps_per_mpx=float(np.mean(s['steps'])), flicker=float(np.mean(s['flick'])),
                         flicker_vs_off=float(np.mean(s['flick']) / np.mean(off['flick']) - 1),
                         flicker_truth=float(np.mean(truth_flick)),
                         luma_texture_kept=float(np.mean(s['lum_tex']) / np.mean(off['lum_tex'])),
                         chroma_texture_kept=float(np.mean(s['chr_tex']) / np.mean(off['chr_tex'])),
                         luma_texture_vs_truth=float(np.mean(s['lum_tex']) / np.mean(truth_tex['l'])),
                         chroma_texture_vs_truth=float(np.mean(s['chr_tex']) / np.mean(truth_tex['c'])),
                         tint_kept=float((np.mean(s['tint_cb']) + np.mean(s['tint_cr'])) / 2),
                         edge95=float(np.mean(s['edge95'])),
                         edge95_vs_off=float(np.mean(s['edge95']) - np.mean(off['edge95'])),
                         added_luma=float(s['added_y']), added_chroma=float(s['added_c'])))
    print(f'{scene} {source} done in {time.time() - t0:.0f} s', flush=True)
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--quick', action='store_true')
    ap.add_argument('--jobs', type=int, default=4)
    ap.add_argument('--out', default=os.path.join(HERE, 'joint_results.json'))
    a = ap.parse_args()
    global FRAMES, SKIP
    work = tempfile.mkdtemp(prefix='joint-')
    jobs = [(s, src, work) for s in cs.SCENES for src in SOURCES] + [('glow', g, work) for g in GRAIN]
    if a.quick:
        FRAMES, SKIP = 10, 4
        jobs = [('glow', 'm8-hevc10', work)]
    t0 = time.time()
    with Pool(a.jobs) as pool:
        rows = [r for rs in pool.map(run, jobs, chunksize=1) for r in rs]
    for r in rows:
        print(f"{r['scene']:8s} {r['source']:16s} {r['method']:4s} err95 {r['err95']:5.2f} c {r['err95c']:5.2f} "
              f"steps {r['steps_per_mpx']:7.0f} flick {100 * r['flicker_vs_off']:+6.1f}% "
              f"tex L {r['luma_texture_kept']:4.2f} ({r['luma_texture_vs_truth']:4.2f}) "
              f"C {r['chroma_texture_kept']:4.2f} ({r['chroma_texture_vs_truth']:4.2f}) tint {r['tint_kept']:4.2f} "
              f"edge {r['edge95_vs_off']:+5.2f} added y {r['added_luma']:.2f} c {r['added_chroma']:.2f}")
    if not a.quick:
        with open(a.out, 'w') as fh:
            json.dump(rows, fh, indent=1)
    print(f'{time.time() - t0:.0f} s')


if __name__ == '__main__':
    main()
