#!/usr/bin/env python3
"""Paper estimate: GPU cost at 4K of the luma and chroma deblock together, NV12 and P010. Not a measurement.

Same model as docs/PERF_BUDGET.md on branch perf-budget (dffafc8, docs/perf-budget/estimate.py): bytes each pass
reads and writes in DRAM, each texture fetched once per pass (neighbour reads hit the cache), a low..high range only
where caching is uncertain; time = bytes / an assumed sustained rate (65 GB/s on an M2).

Luma rows are estimate.py's 'temporal' (as coded on deblock-temporal-metal d671413: state r32Float, S/W rg32Float,
output r32Float) and 'temporal_slim' (the doc's proposal: r16 state, fused passes, output inside the main kernel),
with the source read widened from 1 B (NV12 luma) to 2 B (P010 luma) where a pass reads y.

Chroma rows are new: the same round 4 passes on Cb and Cr at quarter resolution each (Nc = N/4 samples per plane),
minus the motion search (CB1 profiles, CB2 candidates), which reuses the luma vectors halved, plus
- the luma guard: one plane-fit deviation per 16x16 luma block. Fused: written by the luma A-update pass, which reads
  y already (0 B); separate: one more read of y.
- the joint weight min(W_cb, W_cr) and the clamp in one output pass that handles both planes.
- the main kernel reading the corrected Cb/Cr in place of the UV texture.
- P010 only: the blended plane (round 5) for luma and chroma: three more sums per cell in the cell pass (tiny) and
  12 neighbour reads in the output (cache).
Both planes go through each pass in one dispatch (rg textures, or two textures bound together); 'per plane' doubles
the chroma dispatch count with the same bytes.

    python3 -I tools/deblock-reference/chroma/perf_joint.py [--width 3840 --height 2160 --fps 60 --gbps 65]
"""
import argparse

p = argparse.ArgumentParser()
p.add_argument("--width", type=int, default=3840)
p.add_argument("--height", type=int, default=2160)
p.add_argument("--fps", type=float, default=60.0)
p.add_argument("--gbps", type=float, default=65.0)
a = p.parse_args()

W, H = a.width, a.height
N = W * H
Nc = (W // 2) * (H // 2)
MB = 1e6


def groups(n, k):
    return (n + k - 1) // k


def atlas(w, h):
    cx = groups(w, 8)
    rows = sum(groups(h, l) for l in (8, 16, 32, 64, 128))
    crow = sum(groups(h, l) + 2 for l in (8, 16, 32, 64, 128))
    return cx * rows * 16, (cx + 2) * crow * 4, cx * groups(h, 8)


atl, cor, cells = atlas(W, H)
atl_c, cor_c, cells_c = atlas(W // 2, H // 2)


def luma_as_coded(yb):
    """estimate.py temporal_t with y read at yb bytes."""
    return [("CB1 column+row sums (y, A r32F, twice)", (2 * yb + 8) * N, (2 * yb + 8) * N, 2),
            ("CB2 candidates (y once, A x1..x3)", (yb + 4) * N, (yb + 12) * N, 1),
            ("CB3 update A (read y, A; write A)", (yb + 8) * N, (yb + 8) * N, 1),
            ("cells gate on A + pyramid + corners", 4 * N + 2 * atl, 4 * N + 4 * atl, 9),
            ("smooth (read A, write rg32F S,W)", 12 * N, 12 * N, 1),
            ("hold partial (read S,W, held, held W)", 16 * N, 16 * N, 2),
            ("output (read y,S,W,held,A; write held,W,out)", (32 + yb) * N, (32 + yb) * N, 1),
            ("main kernel reads deblocked luma r32F", 4 * N, 4 * N, 0)]


def luma_slim(yb):
    """estimate.py temporal_slim_t with y read at yb bytes."""
    return [("y profiles fused, A profiles from last update", yb * N, (yb + 2) * N, 1),
            ("candidates on GPU, A r16 x1..x3", (yb + 2) * N, (yb + 6) * N, 1),
            ("update A r16 + cells gate stats (+ guard)", (yb + 4) * N, (yb + 4) * N, 1),
            ("pyramid + corners", 2 * atl, 4 * atl, 9),
            ("smooth + hold partial in one pass", 9 * N, 9 * N, 2),
            ("output fused into main kernel", 12 * N, 12 * N, 0)]


def chroma_as_coded(cb, guard_fused):
    """Two planes of Nc samples, state as the luma Metal port (r32F), no motion search. cb: bytes per stored chroma
    sample (1 NV12, 2 P010)."""
    rows = [("A update Cb,Cr (read c, A; write A)", 2 * (cb + 8) * Nc, 2 * (cb + 8) * Nc, 1),
            ("cells gate + pyramid + corners, both", 2 * (4 * Nc + 2 * atl_c), 2 * (4 * Nc + 4 * atl_c), 9),
            ("smooth both (read A, write rg32F S,W)", 2 * 12 * Nc, 2 * 12 * Nc, 1),
            ("hold partial both", 2 * 16 * Nc, 2 * 16 * Nc, 2),
            ("output: joint min, guard, clamp (both)", 2 * (32 + cb) * Nc + cells_c, 2 * (32 + cb) * Nc + cells_c, 1),
            ("main kernel reads corrected Cb,Cr r32F (not UV)", 2 * 4 * Nc - 2 * cb * Nc, 2 * 4 * Nc - 2 * cb * Nc, 0)]
    if not guard_fused:
        rows.append(("luma guard: 16x16 plane deviation (read y)", N * cb + cells_c, N * cb + cells_c, 1))  # luma bytes = chroma bytes (NV12 1, P010 2)
    return rows


def chroma_slim(cb):
    """Two planes, the PERF_BUDGET proposals (A r16Unorm, S/W rg16F, held r16F, held W r8, output in the main kernel),
    guard fused into the luma A update."""
    return [("A update r16 + cells stats, both", 2 * (cb + 4) * Nc, 2 * (cb + 4) * Nc, 1),
            ("pyramid + corners, both", 2 * 2 * atl_c, 2 * 4 * atl_c, 9),
            ("smooth + hold partial, both", 2 * 9 * Nc, 2 * 9 * Nc, 2),
            ("output in main kernel: joint min, guard, clamp", 2 * 12 * Nc + cells_c - 2 * cb * Nc,
             2 * 12 * Nc + cells_c - 2 * cb * Nc, 0)]


def memory():
    """Allocated bytes. Luma as estimate.py (textures + atlases + buffers); chroma: per-sample textures and
    atlases for two quarter planes, no motion buffers, guard r8 per chroma cell."""
    temporal_buf = (groups(H, 64) * W * 8 + groups(W, 64) * H * 8 + groups(W, 64) * groups(H, 64) * 8
                    + cells * (16 * 3 + 8 + 4) + groups(W, 16) * groups(H, 16) * 8)
    luma = (2 * 4 + 4 + 4 + 8 + 3 * 4) * N + 2 * atl + cor + cells * 16 + temporal_buf
    luma_slim_b = (2 * 2 + 2 + 1 + 4) * N + 2 * atl + cor + cells * 16 + temporal_buf
    chroma = 2 * ((2 * 4 + 4 + 4 + 8 + 3 * 4) * Nc + 2 * atl_c + cor_c + cells_c * (16 + 16 * 3 + 8 + 4)) + cells_c
    chroma_slim_b = 2 * ((2 * 2 + 2 + 1 + 4) * Nc + 2 * atl_c + cor_c + cells_c * (16 + 16 * 3 + 8 + 4)) + cells_c
    blend = 2 * cells * 12 + 2 * 2 * cells_c * 12   # plane coefficients a, bx, by (r32F x3) per cell, P010 only
    return luma, luma_slim_b, chroma, chroma_slim_b, blend


def total(items):
    return sum(i[1] for i in items), sum(i[2] for i in items), sum(i[3] for i in items)


def show(title, items):
    lo, hi, d = total(items)
    print(f"\n## {title}")
    for name, l, h, n in items:
        span = f"{l / MB:7.1f}" if l == h else f"{l / MB:7.1f}-{h / MB:.1f}"
        print(f"  {name:<52} {span:>14} MB  x{n}")
    print(f"  {'total per frame':<52} {lo / MB:7.1f}-{hi / MB:.1f} MB, {d} dispatches; "
          f"{lo * a.fps / 1e9:.1f}-{hi * a.fps / 1e9:.1f} GB/s at {a.fps:g} fps; "
          f"{lo / (a.gbps * 1e9) * 1e3:.2f}-{hi / (a.gbps * 1e9) * 1e3:.2f} ms at {a.gbps:g} GB/s")
    return lo, hi, d


print(f"frame {W}x{H}: luma {N / 1e6:.2f} Mpx, chroma 2 x {Nc / 1e6:.2f} Msamples")
r = {}
for fmt, yb, cb in (("NV12", 1, 1), ("P010", 2, 2)):
    r[fmt, 'L'] = show(f"{fmt} luma, as coded", luma_as_coded(yb))
    r[fmt, 'C'] = show(f"{fmt} chroma, as-coded formats, guard fused", chroma_as_coded(cb, True))
    r[fmt, 'Cg'] = show(f"{fmt} chroma, as-coded formats, guard separate", chroma_as_coded(cb, False))
    r[fmt, 'Ls'] = show(f"{fmt} luma, proposals", luma_slim(yb))
    r[fmt, 'Cs'] = show(f"{fmt} chroma, proposals", chroma_slim(cb))

lm, lms, cm, cms, bl = memory()
print("\n# Memory")
print(f"  luma as coded {lm / MB:.0f} MB, proposals {lms / MB:.0f} MB")
print(f"  chroma as-coded formats {cm / MB:.0f} MB, proposals {cms / MB:.0f} MB")
print(f"  blended-plane coefficients (P010, luma + chroma) {bl / MB:.1f} MB")

print("\n# Deblock only, luma + chroma (main kernel, presentation and recovery not included)")
for fmt in ("NV12", "P010"):
    for label, keys in (("as coded", ('L', 'C')), ("as coded, guard separate", ('L', 'Cg')),
                        ("proposals", ('Ls', 'Cs'))):
        lo = sum(r[fmt, k][0] for k in keys)
        hi = sum(r[fmt, k][1] for k in keys)
        d = sum(r[fmt, k][2] for k in keys)
        print(f"  {fmt} {label:<26} {lo / MB:6.0f}-{hi / MB:.0f} MB/frame, {lo * a.fps / 1e9:5.1f}-"
              f"{hi * a.fps / 1e9:.1f} GB/s, {d} dispatches, {lo / (a.gbps * 1e9) * 1e3:.1f}-"
              f"{hi / (a.gbps * 1e9) * 1e3:.1f} ms")
    lo_c, hi_c = r[fmt, 'C'][0], r[fmt, 'C'][1]
    lo_l, hi_l = r[fmt, 'L'][0], r[fmt, 'L'][1]
    print(f"  {fmt} chroma / luma (as coded): {lo_c / lo_l:.2f}-{hi_c / hi_l:.2f}")
