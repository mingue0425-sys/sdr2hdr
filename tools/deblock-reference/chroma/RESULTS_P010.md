# Chroma deblock on 10-bit input, and luma + chroma together

Branch `deblock-chroma-p010`, from `deblock-chroma` 6f6d9df. `../p010.py` and `../test_p010.py` are copied unchanged
from `deblock-p010` 1af6bd1 (round 5, 10-bit luma). Python only: no Metal or Swift file is changed.

**Answer.**

- **10-bit chroma**: the chroma deblock carries over to P010 the way round 5 carried luma: every staircase threshold
  x 4 (one 8-bit code = 4 10-bit codes), luma guard 6 codes, blended plane for the temporal correction. An exact
  8-bit picture in 10 bits gives exactly 4 x the 8-bit output. STEP 2 does almost nothing, as for luma.
- **Together they add up.** Luma deblock takes out the luma staircase (bright skies, glow), chroma deblock the colour
  staircase (dark and saturated skies, dusk), and with both on each scene gets the better of the two plus a little.
  Synthetic coder, glow: err95 2.53 -> 1.25 (luma) / 2.46 (chroma) / **0.75 (both)**, visible steps 266k -> 0.1k
  per Mpx. On real 10-bit decodes (x265 Main10, SVT-AV1 10-bit, a re-encode): glow 1.42-2.44 -> 1.05-1.65, dusk
  2.46-3.75 -> 1.89-3.36, bluesky down 0.03-0.08, sunset unchanged (steep gradient, as before).
- **Kept**: tint patch (within 0.03 of off everywhere), colour at edges (±0.04 ΔE ITP), grain (10-bit). **Lost**:
  most of the faint luma texture the codec left (it had already removed 80-96% of it), and with chroma STEP 4 part of
  the faint chroma texture after AV1 (keeps 15-93%). **Flicker**: up by at most 0.03 mean ΔE ITP per frame (truth 0,
  off 0.01-0.34), far below 1 JND; the large percentages come from a near-zero base.
- **Cost at 4K** (paper estimate, PERF_BUDGET.md method): chroma adds about 0.4 x the luma deblock's traffic.
  As coded today's way: luma + chroma 1.10-1.18 GB per frame (66-71 GB/s at 60 fps), 31 dispatches, +479 MB.
  With PERF_BUDGET's proposals: 0.37-0.43 GB (22-26 GB/s), 26 dispatches, +168 MB. With highlight recovery and the
  existing path, all proposals: NV12 38-43 GB/s, P010 40-46 GB/s, right at the doc's 40 GB/s budget.

## 1. The 10-bit chroma filter (`chroma_p010.py`)

| Setting | 8-bit (`chroma_deblock.py`) | 10-bit (`chroma_p010.py`) |
| --- | --- | --- |
| Gate range, clamp | 1 code | 4 codes (STEP) |
| Round 4 staircase thresholds (dead band, grain switch, resets, hold band, tie offset, cut level) | 8-bit defaults | x 4 (`p010.thresholds`) |
| Luma guard (plane deviation of the 16x16 luma block) | 1.5 codes | 6 codes, on 10-bit decoded luma |
| Temporal correction against | rounded running average (round 4 base) | blended plane of the average (round 5) |
| Joint Cb/Cr weight, guard ramp, cells of 8x8 chroma px | | unchanged |

Tests (`test_chroma_p010.py`, 5, ~3 s): STEP 1 + round 4 base = the 8-bit filter exactly (spatial and temporal,
with grain); an 8-bit picture x 4 gives 4 x the 8-bit output (lattice found as 4); threshold values; changes stay
inside the 4-code clamp and only where the joint weight is on; no change in a chroma cell over the building's edge.

## 2. Luma and chroma together (`joint_study.py`)

The four chroma-study skies with their details (red disc, cyan line, dark building, 2-code tint patch, luma ±2 /
chroma ±0.6 code texture), 24 frames of 1280x720 panning 1 px/frame, frames 8-23. Sources: `s8` the chroma study's
own 8-bit coder (luma DC 0.8, chroma DC 2.0); `c8` x265 8-bit (today's NV12 case); `m8-*` an 8-bit master in 10
bits through x265 Main10 / SVT-AV1 10-bit; `m10-*` a 10-bit master through the same; `re-av1` an AV1 8-bit decode
re-encoded with x265 Main10 crf 18. Qualities are round 5's streaming settings, which on these clean skies are very
low rates (5-18 kB for 24 frames). Filters: L = luma R4 (8-bit round 4 / 10-bit round 5 STEP 4), C = chroma R4c
(8-bit / 10-bit above), LC = both. Each reads only the decoded picture, so LC = L's luma with C's chroma.
Calibrated V5 HDR model, nearest chroma upsampling. Numbers in `joint_results.json`.

### Sky staircase: err95 ΔE ITP, off / L / C / LC (1 ≈ just noticeable)

| Source | bits | bluesky | glow | dusk |
| --- | --- | --- | --- | --- |
| s8 | 8 | 1.14 / 1.05 / 1.11 / 1.03 | 2.53 / 1.25 / 2.46 / **0.75** | 4.13 / 3.95 / 2.61 / **2.30** |
| c8 | 8 | 1.54 / 1.51 / 1.48 / 1.45 | 3.24 / 2.16 / 3.21 / 2.09 | 5.10 / 5.00 / 4.10 / 3.99 |
| m8-hevc10 | 10 | 1.03 / 1.02 / 1.01 / 1.00 | 1.82 / 1.51 / 1.82 / 1.49 | 3.66 / 3.59 / 3.39 / 3.32 |
| m8-av1 | 10 | 0.81 / 0.78 / 0.76 / 0.73 | 2.16 / 1.66 / 2.15 / 1.65 | 3.44 / 3.38 / 3.14 / 3.06 |
| m10-hevc10 | 10 | 0.95 / 0.95 / 0.92 / 0.91 | 1.81 / 1.49 / 1.80 / 1.48 | 3.54 / 3.48 / 3.18 / 3.12 |
| m10-av1 | 10 | 0.57 / 0.55 / 0.52 / 0.49 | 1.42 / 1.09 / 1.39 / 1.05 | 2.46 / 2.43 / 1.93 / 1.89 |
| re-av1 | 10 | 0.98 / 0.96 / 0.94 / 0.92 | 2.44 / 1.67 / 2.42 / 1.63 | 3.75 / 3.68 / 3.43 / 3.36 |

Sunset: no method moves err95 by more than 0.003 on any source (the colour gradient is steeper than the gate).

### Visible steps (> 1 ΔE ITP above the truth's own, per Mpx of sky), off / L / C / LC

| Source | bluesky | glow | dusk |
| --- | --- | --- | --- |
| s8 | 114k / 69k / 46k / 32k | 266k / 69k / 205k / **0.1k** | 180k / 157k / 96k / **13k** |
| c8 | 144k / 101k / 90k / 62k | 266k / 140k / 222k / 74k | 220k / 161k / 139k / 53k |
| m8-hevc10 | 27k / 26k / 26k / 25k | 129k / 35k / 125k / 32k | 301k / 281k / 165k / 137k |
| m8-av1 | 7k / 6k / 6k / 6k | 196k / 46k / 193k / 45k | 230k / 200k / 149k / 119k |
| m10-hevc10 | 19k / 18k / 17k / 16k | 119k / 29k / 111k / 24k | 349k / 325k / 185k / 149k |
| m10-av1 | 1.0k / 1.0k / 1.0k / 1.0k | 77k / 8k / 75k / 7k | 195k / 178k / 20k / 16k |
| re-av1 | 55k / 46k / 41k / 34k | 270k / 121k / 254k / 100k | 328k / 281k / 243k / 187k |

- The two filters work on different scenes and their gains add: glow is luma-limited, dusk chroma-limited, and LC is
  at or below the better single filter on every scene and source.
- 10-bit decodes start lower than 8-bit (c8) and end lower. The codec's own 10-bit staircase is mostly luma in glow
  (L takes 55-90% of the steps) and chroma in dusk (C takes up to 90% on m10-av1).

### Detail and seams (bluesky, glow, dusk; ranges over scenes)

| Source | luma texture kept, L (off / truth) | chroma texture kept, C (off / truth) | tint kept off -> LC | edge chroma p95, LC - off | added step luma / chroma, LC (8-bit codes) |
| --- | --- | --- | --- | --- | --- |
| s8 | 1.00 (1.03) | 1.00 (0.45-0.79) | 0.95-1.02 -> 0.94-1.02 | ±0.00 | 0.22 / 0.28 |
| c8 | 0.03-0.93 (0.11-0.21) | 0.51-0.89 (0.45-0.51) | 0.58-0.75 -> 0.57-0.75 | -0.02-0.00 | 0.30 / 0.28 |
| m8-hevc10 | 0.06-0.77 (0.05-0.08) | 0.85-0.91 (0.24-0.27) | 0.67-0.85 -> 0.66-0.83 | 0.00-0.01 | 0.24 / 0.15 |
| m8-av1 | 0.02-0.52 (0.04-0.07) | 0.35-0.93 (0.19-0.21) | 0.55-0.82 -> 0.52-0.83 | 0.00-0.02 | 0.19 / 0.23 |
| m10-hevc10 | 0.07-0.69 (0.05-0.08) | 0.85-0.94 (0.24-0.25) | 0.60-0.74 -> 0.60-0.73 | -0.02-0.00 | 0.23 / 0.15 |
| m10-av1 | 0.02-0.30 (0.04-0.07) | 0.15-0.83 (0.16-0.24) | 0.56-0.67 -> 0.56-0.66 | -0.01-0.04 | 0.20 / 0.14 |
| re-av1 | 0.52-0.95 (0.07-0.16) | 0.80-0.95 (0.33-0.43) | 0.66-0.74 -> 0.66-0.73 | 0.00-0.03 | 0.18 / 0.18 |
| c8 + grain (glow) | 0.86 (0.20) | 0.96 (1.24) | 0.73 -> 0.70 | 0.00 | **1.09 / 1.41** |
| m8-hevc10 + grain (glow) | 1.00 (0.20) | 1.00 (1.07) | 0.85 -> 0.81 | 0.00 | 0.26 / 0.22 |

Texture kept: fine detail energy after / off; in brackets off / truth, i.e. what the codec had already left.
Tint kept: the patch's offset after / truth. Added step: the seam rule (largest output step between neighbours with
equal source codes), in 8-bit codes; luma limit 0.25, which round 5 states as 1 10-bit code.

- **Tint and edges hold**: the 2-code tint patch moves by at most 0.03 of its strength, chroma error near the disc,
  line and building by at most 0.04 ΔE ITP. The codec is what weakens the tint (0.55-0.85 in off).
- **Faint luma texture**: these low-rate encodes keep only 4-21% of the ±2-code luma texture, as sub-code residue the
  luma gate takes for staircase; L removes most of that residue. Without a codec (s8) L keeps it all. The faint
  texture test of round 5 (no codec) kept 99.5-100%. Real clips at real rates decide whether this matters.
- **Faint chroma texture**: C at STEP 4 keeps 85-95% after x265 but 15-93% after AV1, whose decodes have little
  chroma texture left and little luma texture to trigger the guard. STEP 2 (below) keeps it.
- **Seams**: every clean case stays at 0.31 8-bit codes or less (luma 0.28-0.30 on c8, chroma 0.28-0.31 on s8 and
  c8, sunset included, are a little over the 0.25 rule, all 8-bit; every 10-bit case is under it). With grain, the 8-bit filters (rounded base) reach 1.09 / 1.41
  codes; the 10-bit filters (blended plane) stay at 0.26 / 0.22. That is round 5's finding for luma, now for chroma.
  The blended plane was not tried on 8-bit input; it is the obvious next test.

### Flicker: mean motion-compensated frame-to-frame ΔE ITP over the sky, off / L / C / LC

The truth is an exact 1-px pan, so its flicker is 0 and everything here is codec or filter noise.

| Source | bluesky | glow | dusk |
| --- | --- | --- | --- |
| s8 | 0.012 / 0.014 / 0.016 / 0.016 | 0.013 / 0.015 / 0.015 / 0.015 | 0.059 / 0.058 / 0.061 / 0.055 |
| c8 | 0.015 / 0.018 / 0.019 / 0.021 | 0.023 / 0.026 / 0.032 / 0.032 | 0.063 / 0.068 / 0.076 / 0.075 |
| m8-hevc10 | 0.015 / 0.016 / 0.016 / 0.017 | 0.028 / 0.028 / 0.029 / 0.029 | 0.081 / 0.083 / 0.084 / 0.081 |
| m8-av1 | 0.034 / 0.034 / 0.035 / 0.035 | 0.080 / 0.066 / 0.081 / 0.064 | 0.343 / 0.342 / 0.374 / 0.356 |
| m10-hevc10 | 0.015 / 0.016 / 0.017 / 0.018 | 0.028 / 0.029 / 0.030 / 0.030 | 0.131 / 0.128 / 0.122 / 0.113 |
| m10-av1 | 0.016 / 0.016 / 0.019 / 0.018 | 0.042 / 0.045 / 0.046 / 0.046 | 0.110 / 0.113 / 0.121 / 0.116 |
| re-av1 | 0.022 / 0.024 / 0.025 / 0.027 | 0.051 / 0.052 / 0.056 / 0.055 | 0.115 / 0.117 / 0.137 / 0.136 |

Glow with grain: c8 0.780 / 0.842 / 0.825 / 0.878 (+0.10 with both), m8-hevc10 1.355 for all four.

- The largest increase anywhere without grain is 0.030 (dusk m8-av1, C alone; LC +0.013), against 1 for a just
  noticeable change. As a ratio against off this reads up to +38% on clean bluesky and glow because off is close to 0; the luma
  study's clips and round 5 saw the same effect against frozen skies.
- Together is at most 0.002 above the worse of the two alone (bluesky c8, re-av1, m8/m10-hevc10), except 8-bit
  grain (+0.035 over L).
- With grain the 10-bit filters change nothing in flicker; the 8-bit ones add 0.05-0.10.

### Chroma STEP 2 against STEP 4 (10-bit), chroma-only err95 and chroma texture kept

| Source, scene | off | C (STEP 4) | C2 (STEP 2) |
| --- | --- | --- | --- |
| m8-hevc10 bluesky / glow / dusk | 0.95 / 1.00 / 3.53 | 0.93 / 0.93 / 3.25, texture 0.85-0.91 | 0.95 / 1.00 / 3.52, texture 1.00 |
| m10-av1 bluesky / glow / dusk | 0.48 / 0.67 / 2.38 | 0.38 / 0.55 / 1.83, texture 0.15-0.83 | 0.48 / 0.67 / 2.34, texture 0.95-1.00 |

STEP 2 leaves the staircase where it was, on 8-bit-origin and on native 10-bit decodes alike, so STEP 4 stays.
The texture cost of STEP 4 after AV1 is the thing to watch on real clips; a tighter luma guard there is the first
thing to try.

## 3. GPU cost at 4K with both on (`perf_joint.py`)

A paper estimate in the model of `docs/PERF_BUDGET.md` (branch perf-budget dffafc8): bytes per pass in DRAM, each
texture read once per pass, ranges where caching is uncertain, time = bytes / 65 GB/s. Nothing was measured. Luma
rows are that doc's numbers (as coded on deblock-temporal-metal: r32Float state; and its proposals: r16 state, fused
passes, output inside the main kernel), with y read at 2 B for P010.

What chroma adds to the luma passes, per frame: the same round 4 passes on Cb and Cr at quarter resolution (two
planes = half the luma samples), both planes in one dispatch per pass; no motion search (the luma vectors, halved);
the joint min, guard and clamp in the chroma output pass; the luma guard either written by the luma A-update pass,
which reads y already, or as one more pass over y; the main kernel reads the corrected Cb/Cr instead of UV. P010 also
needs the blended plane's three extra sums per cell (4.7 MB of coefficients for luma and chroma together).

| 4K, per frame | Traffic | at 60 fps | Dispatches | Time at 65 GB/s | Memory |
| --- | --- | --- | --- | --- | --- |
| NV12 luma, as coded | 779-854 MB | 47-51 GB/s | 17 (+3 CPU waits) | 12.0-13.1 ms | 320 MB |
| NV12 chroma, as-coded formats | +323-327 MB | +19-20 GB/s | +14 | +5.0 ms | +159 MB |
| NV12 chroma, guard as its own pass | +332-336 MB | +20 GB/s | +15 | +5.1-5.2 ms | +159 MB |
| **NV12 luma + chroma, as coded** | **1.10-1.18 GB** | **66-71 GB/s** | **31** | **17.0-18.2 ms** | **+479 MB** |
| NV12 luma, proposals | 257-315 MB | 15-19 GB/s | 14 | 4.0-4.8 ms | 113 MB |
| NV12 chroma, proposals | +108-112 MB | +6.5-6.7 GB/s | +12 | +1.7 ms | +55 MB |
| **NV12 luma + chroma, proposals** | **365-426 MB** | **22-26 GB/s** | **26** | **5.6-6.6 ms** | **+168 MB** |
| P010 luma + chroma, as coded | 1.15-1.23 GB | 69-74 GB/s | 31 | 17.7-18.9 ms | +484 MB |
| **P010 luma + chroma, proposals** | **390-451 MB** | **23-27 GB/s** | **26** | **6.0-6.9 ms** | **+173 MB** |

Chroma is about 0.4 x the luma deblock in traffic and 0.5 x in memory, because its planes are half the samples and
it needs no motion search.

Against PERF_BUDGET's totals (existing path, presentation and highlight recovery included):

| Everything on, 4K 60 fps | Per frame | Bandwidth | Time at 65 GB/s | Added memory |
| --- | --- | --- | --- | --- |
| NV12, as coded (doc 1.3-2.2 GB) + chroma | 1.6-2.5 GB | 98-149 GB/s | 25-38 ms | about 770 MB |
| NV12, proposals (doc 0.52-0.61 GB) + chroma | 0.63-0.72 GB | 38-43 GB/s | 9.7-11.1 ms | about 215 MB |
| P010, proposals: recovery (doc 0.27-0.31 GB) + round 5 luma + chroma | 0.66-0.76 GB | 40-46 GB/s | 10.2-11.7 ms | about 220 MB |

- As coded, chroma makes an already-over-budget path worse; it does not change what has to happen first (PERF_BUDGET
  section 4: r16 state, no CPU waits, fused passes, half-float recovery).
- With those proposals, luma + chroma deblock alone fits easily (22-27 GB/s, about 6-7 ms), but everything on sits
  at the doc's suggested limits (40 GB/s, p95 10 ms of GPU) and P010 passes them slightly. Two cheap savings for
  chroma if needed: skip it when the luma path reports a clean, still frame (as PERF_BUDGET 4.1.4 does for luma),
  and run it only when the joint weight was non-zero anywhere in the last frame (one atomic counter).
- P010 has no deblock in Metal today (`default: deblock = nil`); these P010 rows are for the day round 5 and this
  branch are ported.

## Limits

- Synthetic skies, one pan speed, ffmpeg encoders at very low rates; VideoToolbox HEVC and hardware AV1 were not
  available. The texture losses are the most rate-dependent result here.
- The HDR model leaves out parts of the impact path; ΔE ITP over-weights very dark regions (dusk).
- The 8-bit filters keep round 4's rounded base; with grain they break the seam rule here (1.09 / 1.41 codes).
- The cost table is a paper model like PERF_BUDGET's; texture compression, the SLC and ALU time are not in it.

Run: `python3 -I tools/deblock-reference/chroma/test_chroma_p010.py` (~3 s),
`joint_study.py` (~13 min with 4 jobs; needs ffmpeg with libx265 and libsvtav1; `--quick` one job),
`perf_joint.py` (instant; `--width/--height/--fps/--gbps`).
