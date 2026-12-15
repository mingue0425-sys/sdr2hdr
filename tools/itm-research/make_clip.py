"""Writes the synthetic test clip for the Mac blind viewing: the five scenes of scenes.py (sunset, neon, fire,
flowers, night street), SECONDS each, one after another, SDR BT.709, H.264 at high quality so that codec noise
does not decide the comparison. Rendered at 960x540 and scaled to 1920x1080 by ffmpeg.

    python3 -I tools/itm-research/make_clip.py OUT.mp4 [--seconds 8] [--crf 16]

About 20-40 MB for 40 s; it takes a few minutes (numpy draws every frame).
"""
import argparse
import os
import subprocess
import sys

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import scenes  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--seconds', type=float, default=8.0)
    ap.add_argument('--crf', type=int, default=16)
    ap.add_argument('--fps', type=float, default=25.0)
    ap.add_argument('--scenes', default=','.join(scenes.NAMES))
    a = ap.parse_args()
    names = [n for n in a.scenes.split(',') if n]
    frames = int(round(a.seconds * a.fps))
    enc = ['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{scenes.W}x{scenes.H}',
           '-r', str(a.fps), '-i', '-',
           '-vf', 'scale=1920:1080:flags=lanczos:out_color_matrix=bt709:out_range=tv,format=yuv420p',
           '-c:v', 'libx264', '-preset', 'slow', '-crf', str(a.crf), '-color_primaries', 'bt709',
           '-color_trc', 'bt709', '-colorspace', 'bt709', '-color_range', 'tv', '-movflags', '+faststart', a.out]
    proc = subprocess.Popen(enc, stdin=subprocess.PIPE)
    try:
        for name in names:
            print(f'  {name}: {frames} frames', flush=True)
            for i in range(frames):
                codes = scenes.scene(name, i / a.fps)
                proc.stdin.write(np.round(codes * 255).astype(np.uint8).tobytes())
    finally:
        proc.stdin.close()
    if proc.wait() != 0:
        sys.exit('ffmpeg failed')
    print(f'wrote {a.out} ({os.path.getsize(a.out) / 1e6:.1f} MB, {len(names)} scenes x {a.seconds:g} s)')


if __name__ == '__main__':
    main()
