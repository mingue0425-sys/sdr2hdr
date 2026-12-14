"""Pass 1: decode a clip once and keep the small per-frame statistics that the
two-pass study (and later a real pass 1) needs.

Per frame it stores, from the Y' plane as decoded (8-bit codes, no range change):
- ``points``: the 144 samples the production estimator reads (16x9 point
  samples at ((g*W + W/2)/16, (g*H + H/2)/9), HDRConfiguration
  ``productionSamplePositions``),
- ``cells``: block means on a 16x16-pixel grid (240x135 at 3840x2160), used for
  the dense statistics and for the affine cut test,
- ``hist``: a 256-bin histogram of the whole Y' plane.

Usage: python3 -I pass1_dump.py CLIP OUT.npz [--frames N]
Needs ffmpeg on PATH. Memory: one frame at a time.
"""
import argparse
import json
import subprocess
import sys

import numpy as np


def probe(path):
    out = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height,r_frame_rate,nb_frames,color_range,color_transfer",
         "-of", "json", path],
        check=True, capture_output=True, text=True).stdout
    s = json.loads(out)["streams"][0]
    num, den = s["r_frame_rate"].split("/")
    return int(s["width"]), int(s["height"]), float(num) / float(den), s


def production_positions(width, height):
    xs = [min((g * width + width // 2) // 16, width - 1) for g in range(16)]
    ys = [min((g * height + height // 2) // 9, height - 1) for g in range(9)]
    return np.array(xs), np.array(ys)


def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("clip")
    ap.add_argument("out")
    ap.add_argument("--frames", type=int, default=0)
    ap.add_argument("--cell", type=int, default=16)
    a = ap.parse_args(argv)
    w, h, fps, info = probe(a.clip)
    xs, ys = production_positions(w, h)
    cell = a.cell
    cw, ch = w // cell, h // cell
    cmd = ["ffmpeg", "-v", "error", "-i", a.clip, "-vf", "extractplanes=y",
           "-f", "rawvideo", "-pix_fmt", "gray", "-"]
    if a.frames:
        cmd[4:4] = ["-frames:v", str(a.frames)]
    proc = subprocess.Popen(cmd, stdout=subprocess.PIPE)
    size = w * h
    points, cells, hists = [], [], []
    while True:
        buf = proc.stdout.read(size)
        if len(buf) < size:
            break
        y = np.frombuffer(buf, np.uint8).reshape(h, w)
        points.append(y[np.ix_(ys, xs)].copy())
        c = y[: ch * cell, : cw * cell].reshape(ch, cell, cw, cell).astype(np.float32).mean(axis=(1, 3))
        cells.append(c.astype(np.float16))
        hists.append(np.bincount(y.ravel(), minlength=256).astype(np.uint32))
        if len(points) % 500 == 0:
            print(f"{len(points)} frames", file=sys.stderr)
    proc.wait()
    np.savez_compressed(
        a.out, points=np.array(points), cells=np.array(cells), hist=np.array(hists),
        fps=fps, width=w, height=h, cell=cell,
        color_range=str(info.get("color_range")), color_transfer=str(info.get("color_transfer")))
    print(f"wrote {a.out}: {len(points)} frames at {fps:g} fps, {w}x{h}")


if __name__ == "__main__":
    main()
