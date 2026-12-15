"""A stand-in for `HDRSample --clip` off | on clips, made without the engine (Linux, no Metal).

Where the real clips exist (on the Mac: .build/tmp/deblock-eval/clips/*-off-vs-v64.mov), measure those instead.
This script exists so artifact_metrics.py can be run and checked away from the Mac. What it models:

- off: the stored 8-bit Y'CbCr of the crop (BT.709 limited range, chroma repeated to luma size) through
  tools/deblock-reference/chroma/hdr_model.py (the repository's numpy model of the per-pixel SDR -> HDR path,
  preset 'v5'), BT.2020 luminance, PQ, 10-bit code (0...1023), rounded. calibrated-v10-youtube is NOT modelled:
  its YouTube decode, v6 curve, 17^3 table and ICtCp offsets are not in Python. Both halves go through the same
  model, so off against on compares the deblock, not the preset.
- on: the same with the stored luma first deblocked by tools/deblock-reference/deblock_reference.py at the V-64
  setting the merge used (variant '64', strength 1, range 1 code, clamp 1 code, gradient gate, no grain guard).

The clip is off | 16 px gap (code 0) | on, 10-bit gray, lossless FFV1 in Matroska, read by artifact_metrics.py and
flicker_mc.py exactly like the ProRes clips from HDRSample (both decode to gray10le).

    python3 -I tools/artifact-metrics/standin_clip.py SOURCE x,y,w,h --from S --frames N OUT.mkv
"""
import argparse
import os
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
REF = os.path.join(HERE, '..', 'deblock-reference')
sys.path.insert(0, REF)
sys.path.insert(0, os.path.join(REF, 'chroma'))
import deblock_reference as dr  # noqa: E402
import hdr_model  # noqa: E402

GAP = 16
V64 = dict(variant='64', strength=1.0, range_codes=1.0, clamp_codes=1.0, gate='gradient')


def output_codes(y, cb, cr, preset='v5'):
    nits = hdr_model.to_bt2020_nits(y, cb, cr, preset)
    lum = np.maximum(nits @ hdr_model.BT2020_LUMA, 0.0)
    return np.rint(hdr_model.pq_encode(lum) * 1023.0)


def frames_yuv(source, x, y, w, h, start, n):
    cmd = ['ffmpeg', '-v', 'error', '-ss', str(start), '-i', source, '-frames:v', str(n),
           '-vf', f'crop={w}:{h}:{x}:{y}', '-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-']
    size = w * h * 3 // 2
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    try:
        while True:
            b = p.stdout.read(size)
            if len(b) < size:
                return
            a = np.frombuffer(b, np.uint8)
            Y = a[:w * h].reshape(h, w).astype(np.float64)
            U = a[w * h:w * h + w * h // 4].reshape(h // 2, w // 2).astype(np.float64)
            V = a[w * h + w * h // 4:].reshape(h // 2, w // 2).astype(np.float64)
            yield Y, np.repeat(np.repeat(U, 2, 0), 2, 1), np.repeat(np.repeat(V, 2, 0), 2, 1)
    finally:
        if p.poll() is None:
            p.kill()
        p.stdout.close()
        p.wait()


def main(argv=None):
    ap = argparse.ArgumentParser(description='Stand-in off | V-64 clip from an SDR source (no engine).')
    ap.add_argument('source')
    ap.add_argument('crop', help='x,y,w,h (x, y multiples of 32, as HDRSample --crop)')
    ap.add_argument('out', help='OUT.mkv (FFV1, gray10le, off | 16 px | on)')
    ap.add_argument('--from', dest='start', type=float, default=1.0)
    ap.add_argument('--frames', type=int, default=300)
    ap.add_argument('--fps', type=float, default=50.0)
    args = ap.parse_args(argv)
    x, y, w, h = [int(v) for v in args.crop.split(',')]
    width = 2 * w + GAP
    enc = subprocess.Popen(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'gray10le',
                            '-s', f'{width}x{h}', '-r', str(args.fps), '-i', '-', '-c:v', 'ffv1', '-level', '3',
                            '-pix_fmt', 'gray10le', args.out], stdin=subprocess.PIPE)
    stored_diff, n = [], 0
    for Y, U, V in frames_yuv(args.source, x, y, w, h, args.start, args.frames):
        Yon = dr.deblock(Y, **V64)
        off = output_codes(Y, U, V)
        on = output_codes(Yon, U, V)
        frame = np.zeros((h, width), dtype='<u2')
        frame[:, :w] = off
        frame[:, w + GAP:] = on
        enc.stdin.write(frame.tobytes())
        stored_diff.append(float(np.abs(Yon - Y).mean()))
        n += 1
        if n % 50 == 0:
            print(f'{n} frames', file=sys.stderr)
    enc.stdin.close()
    enc.wait()
    print(f'frames {n}, mean |deblocked - stored| luma {np.mean(stored_diff):.4f} code')


if __name__ == '__main__':
    main()
