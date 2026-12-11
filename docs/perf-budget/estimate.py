#!/usr/bin/env python3
"""Paper estimate for docs/PERF_BUDGET.md. Not a measurement.

Counts bytes each pass reads and writes in DRAM at 4K, assuming each texture
is fetched once per pass (neighbour reads hit the cache) unless a pass gives a
low..high range. Formats and pass lists are read from the branches named in
the doc (deblock-temporal-metal d671413, highlight-recovery-metal aa4a996,
merge-plan 81ab2a0). Change W/H or the formats below and run again.

    python3 -I docs/perf-budget/estimate.py [--width 3840 --height 2160 --fps 60]
"""
import argparse
import math

p = argparse.ArgumentParser()
p.add_argument("--width", type=int, default=3840)
p.add_argument("--height", type=int, default=2160)
p.add_argument("--fps", type=float, default=60.0)
p.add_argument("--drawable", default="2560x1664", help="presentation target, e.g. 2560x1664 (M2 MacBook Air) or 3840x2160")
p.add_argument("--gbps", type=float, default=65.0, help="assumed sustained GPU DRAM rate for time estimates")
a = p.parse_args()

W, H = a.width, a.height
N = W * H
MB = 1e6
dw, dh = (int(v) for v in a.drawable.split("x"))
D = dw * dh


def groups(n, k):
    return (n + k - 1) // k


cellsX, cellsY = groups(W, 8), groups(H, 8)
cells = cellsX * cellsY
atlas_rows = sum(groups(H, l) for l in (8, 16, 32, 64, 128))
corner_rows = sum(groups(H, l) + 2 for l in (8, 16, 32, 64, 128))
atlas_bytes = cellsX * atlas_rows * 16
corner_bytes = (cellsX + 2) * corner_rows * 4

# Highlight recovery map geometry (HighlightRecoveryGeometry).
scale = max(1, W // 960)
mw, mh = W // scale, H // scale
M = mw * mh
levels = [(mw, mh)]
while max(levels[-1]) > 1:
    lw, lh = levels[-1]
    levels.append(((lw + 1) // 2, (lh + 1) // 2))
pyr = sum(x * y for x, y in levels)  # all levels incl. 0
jf_steps = int(math.log2(1 << math.ceil(math.log2(max(mw, mh))))) + 1


def rows(title, items):
    """items: (name, low_bytes, high_bytes, dispatches)"""
    lo = sum(i[1] for i in items)
    hi = sum(i[2] for i in items)
    d = sum(i[3] for i in items)
    print(f"\n## {title}")
    for name, l, h, n in items:
        span = f"{l / MB:7.1f}" if l == h else f"{l / MB:7.1f}-{h / MB:.1f}"
        print(f"  {name:<44} {span:>16} MB  x{n}")
    print(f"  {'total per frame':<44} {lo / MB:7.1f}-{hi / MB:.1f} MB, {d} dispatches")
    print(f"  at {a.fps:g} fps: {lo * a.fps / 1e9:.1f}-{hi * a.fps / 1e9:.1f} GB/s; "
          f"time at {a.gbps:g} GB/s: {lo / (a.gbps * 1e9) * 1e3:.2f}-{hi / (a.gbps * 1e9) * 1e3:.2f} ms")
    return lo, hi, d


print(f"frame {W}x{H} ({N / 1e6:.2f} Mpx), recovery map {mw}x{mh} (1/{scale}), {len(levels)} levels, "
      f"{jf_steps} jump-flood steps, drawable {dw}x{dh}")

# ---- memory -------------------------------------------------------------
print("\n# Memory (allocated, 4 B = r32Float etc.)")
pool = 3 * N * 8
print(f"  output pool (3 x rgba16Float, existing)        {pool / MB:7.1f} MB")
spatial = 3 * (atlas_bytes + corner_bytes)
print(f"  spatial deblock atlas+corners (3 leases)      {spatial / MB:7.1f} MB")
temporal_tex = (2 * 4 + 4 + 4 + 8 + 3 * 4) * N + 2 * atlas_bytes + corner_bytes + cells * 16
temporal_buf = (groups(H, 64) * W * 8 + groups(W, 64) * H * 8 + groups(W, 64) * groups(H, 64) * 8
                + cells * (16 * 3 + 8 + 4) + groups(W, 16) * groups(H, 16) * 8)
print(f"  temporal deblock engine (as coded, r32Float)  {(temporal_tex + temporal_buf) / MB:7.1f} MB "
      f"(textures {temporal_tex / MB:.1f}, buffers {temporal_buf / MB:.1f})")
temporal_slim = (2 * 2 + 2 + 1 + 4 + 0) * N + 2 * atlas_bytes + corner_bytes + cells * 16 + temporal_buf
print(f"  temporal deblock, r16 state, no output tex     {temporal_slim / MB:7.1f} MB (A r16Unorm x2, held r16F, "
      f"held W r8, S/W rg16F)")
# cellsA rgba32F, cellsB r32F, seeds 2 x rgba32Sint, distances rg32F, colour/slope pull pairs 2 x 2 x rgba32F,
# map rgba32F; pyramids (max r32F, colour and slope rgba32F) over every level including level 0.
rec_lease = (16 + 4 + 32 + 8 + 32 + 32 + 16) * M + (4 + 16 + 16) * pyr
print(f"  highlight recovery per lease (as coded)       {rec_lease / MB:7.1f} MB, x3 leases = {3 * rec_lease / MB:.1f} MB")
rec_half = (8 + 2 + 8 + 4 + 16 + 16 + 8) * M + (2 + 8 + 8) * pyr
print(f"  highlight recovery, half floats, one set      {rec_half / MB:7.1f} MB")

# ---- traffic ------------------------------------------------------------
base_nv12 = [("main kernel NV12 (Y+UV in, rgba16F out)", 1.5 * N + 8 * N, 1.5 * N + 8 * N, 1),
             ("temporal estimator 16x9", 0, 0, 1)]
base_p010 = [("main kernel P010 (Y+UV in, rgba16F out)", 3 * N + 8 * N, 3 * N + 8 * N, 1),
             ("temporal estimator 16x9", 0, 0, 1)]
present = [("presentation draw (read rgba16F, write drawable)", min(8 * D, 8 * N) + 8 * D, 8 * N + 8 * D, 1)]
spatial_t = [("cell stats (read Y)", N + cellsX * cellsY * 16, N + cellsX * cellsY * 16, 1),
             ("reduce 8->128", atlas_bytes, 2 * atlas_bytes, 4),
             ("corners up to 64", corner_bytes, 2 * corner_bytes, 4),
             ("main kernel reads atlas/corners", atlas_bytes, 4 * atlas_bytes, 0)]
temporal_t = [("CB1 column+row sums (y 1B, A 4B, twice)", 10 * N, 10 * N, 2),
              ("CB2 candidates (y once, A x1..x3)", 5 * N, 13 * N, 1),
              ("CB3 update A (read y, A; write A)", 9 * N, 9 * N, 1),
              ("cells gate on A + pyramid + corners", 4 * N + 2 * atlas_bytes, 4 * N + 4 * atlas_bytes, 9),
              ("smooth (read A, write rg32F S,W)", 12 * N, 12 * N, 1),
              ("hold partial (read S,W, held, held W)", 16 * N, 16 * N, 2),
              ("output (read y,S,W,held,A; write held,W,out)", 33 * N, 33 * N, 1),
              ("main kernel reads deblocked luma r32F", 4 * N, 4 * N, 0)]
temporal_slim_t = [("y profiles fused, A profiles from last update", 1 * N, 3 * N, 1),
                   ("candidates on GPU, A r16 x1..x3", 3 * N, 7 * N, 1),
                   ("update A r16 + cells gate stats in same pass", 5 * N, 5 * N, 1),
                   ("pyramid + corners", 2 * atlas_bytes, 4 * atlas_bytes, 9),
                   ("smooth + hold partial in one pass (S,W rg16F)", 2 * N + 4 * N + 3 * N, 2 * N + 4 * N + 3 * N, 2),
                   ("output fused into main kernel (A,S,W,held)", 2 * N + 4 * N + 3 * N + 3 * N, 2 * N + 4 * N + 3 * N + 3 * N, 0)]
jf_lo, jf_hi = 2 * 16 * M, 10 * 16 * M
recovery_t = [("coverage (full-res source in)", 1.5 * N + 20 * M, 1.5 * N + 20 * M, 1),
              ("prepare", 52 * M, 52 * M, 1),
              (f"jump flood rgba32Sint x{jf_steps}", jf_steps * jf_lo, jf_steps * jf_hi, jf_steps),
              ("distance", 32 * M, 32 * M, 1),
              ("max pyramid", 4 * pyr, 8 * pyr, len(levels) - 1),
              ("ring/glow", 44 * M, 44 * M, 1),
              ("push down x2 pyramids (rgba32F)", 2 * 16 * (pyr + (pyr - M)), 2 * 16 * (pyr + (pyr - M)), 2 * (len(levels) - 1)),
              ("pull up x2 pyramids (rgba32F)", 2 * 16 * 2 * pyr, 2 * 16 * 2 * pyr, 2 * (len(levels) - 1)),
              ("final map", 61 * M, 61 * M, 1),
              ("main kernel samples map", 16 * M, 16 * M, 0)]
recovery_half_t = [("coverage (full-res source in)", 1.5 * N + 10 * M, 1.5 * N + 10 * M, 1),
                   ("prepare", 26 * M, 26 * M, 1),
                   (f"distance by 2 separable passes, rg16 seeds", 4 * 8 * M, 4 * 8 * M, 2),
                   ("max pyramid r16F", 2 * pyr, 4 * pyr, len(levels) - 1),
                   ("ring/glow", 22 * M, 22 * M, 1),
                   ("push/pull x2 (rgba16F)", 2 * 8 * (3 * pyr), 2 * 8 * (3 * pyr), 4 * (len(levels) - 1)),
                   ("final map rgba16F", 30 * M, 30 * M, 1),
                   ("main kernel samples map", 8 * M, 8 * M, 0)]

r = {}
r["base_nv12"] = rows("Baseline NV12 (processing only; measured 1.66 ms p50 on M2)", base_nv12)
r["base_p010"] = rows("Baseline P010 (processing only; measured 1.94 ms p50 on M2)", base_p010)
r["present"] = rows("Presentation pass (every display callback)", present)
r["spatial"] = rows("Spatial deblock V-64 (deblock-integrate)", spatial_t)
r["temporal"] = rows("Temporal + motion deblock as coded (deblock-temporal-metal)", temporal_t)
r["temporal_slim"] = rows("Temporal + motion deblock, r16 state and fused passes (proposal)", temporal_slim_t)
r["recovery"] = rows("Highlight recovery as coded (highlight-recovery-metal, 1/4 map)", recovery_t)
r["recovery_half"] = rows("Highlight recovery, half floats, no jump flood (proposal)", recovery_half_t)

print("\n# All on, NV12, per video frame (presentation once)")
for label, keys in [("as coded", ["base_nv12", "present", "temporal", "recovery"]),
                    ("proposals", ["base_nv12", "present", "temporal_slim", "recovery_half"])]:
    lo = sum(r[k][0] for k in keys)
    hi = sum(r[k][1] for k in keys)
    d = sum(r[k][2] for k in keys)
    print(f"  {label:<10} {lo / MB:7.0f}-{hi / MB:.0f} MB/frame, {lo * a.fps / 1e9:.0f}-{hi * a.fps / 1e9:.0f} GB/s, "
          f"{d} dispatches, {lo / (a.gbps * 1e9) * 1e3:.1f}-{hi / (a.gbps * 1e9) * 1e3:.1f} ms at {a.gbps:g} GB/s")
print("\n# All on, P010 (temporal deblock is NV12 only)")
for label, keys in [("as coded", ["base_p010", "present", "recovery"]),
                    ("proposals", ["base_p010", "present", "recovery_half"])]:
    lo = sum(r[k][0] for k in keys)
    hi = sum(r[k][1] for k in keys)
    d = sum(r[k][2] for k in keys)
    print(f"  {label:<10} {lo / MB:7.0f}-{hi / MB:.0f} MB/frame, {lo * a.fps / 1e9:.0f}-{hi * a.fps / 1e9:.0f} GB/s, "
          f"{d} dispatches, {lo / (a.gbps * 1e9) * 1e3:.1f}-{hi / (a.gbps * 1e9) * 1e3:.1f} ms at {a.gbps:g} GB/s")
