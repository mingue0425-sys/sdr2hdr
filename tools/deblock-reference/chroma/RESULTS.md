# Chroma (Cb/Cr) staircase and a chroma deblock prototype

Branch `deblock-chroma`, from `deblock-motion` 5adfa05. Python only: no Metal or Swift file is changed.

**Answer.** After HDR expansion the 8-bit 4:2:0 chroma staircase on slow colour gradients is about as visible as the
luma staircase (95th percentile 0.7-3.1 ΔE ITP, 1 ≈ just noticeable), and once luma is deblocked it is the larger
part of what is left in a sky. Porting the luma method to the chroma planes (round 2 gate, joint Cb/Cr weight, a
luma guard) halves it on gentle skies, keeps colour detail, tints and edges, and lowers flicker on clean pans. It
does nothing on steep colour gradients (the sunset scene) or on harsh 2-code DC steps, the same limits as luma.
Pick: **R4c** (temporal) where the luma deblock runs R4, else **R2c**; range 1, clamp 1, V-128, joint, guard 1.5.

## How it was measured

- `hdr_model.py`: numpy copy of `transformSignalRGB` in `SDRToHDR.metal` for the `calibratedV5` preset: BT.709
  limited Y'CbCr to R'G'B', linearise, V4 tone expansion on BT.709 luminance, gain on linear RGB, highlight
  desaturation, BT.709 to BT.2020, chroma expansion, `limitToDisplayP3`, gamut compress, PQ at paper white.
  `v5-film` uses the film decode's chroma expansion 1.25; `v5-impact` sets `perceptualImpact` 1 (every preset on
  this branch has 0, so impact is a what-if). Left out: the impact core boost and toe, area awareness, skin
  weight, YouTube decodes, scene statistics.
- `chroma_synthetic.py`: four 1280x720 skies (sunset, bluesky, glow, dusk) as R'G'B' gradients with a slight tilt,
  coded like the luma study: DC-only blocks where the true span is below `dc` code (0.8 normal, 2.0 harsh), per-pixel
  rounding elsewhere; 32-px luma / 16-px chroma blocks in the lower third. Chroma samples are left sited.
  Details for part B: a red disc, a 2-px cyan line, a dark building (luma -70), a pure tint patch (Cb +2, Cr -2,
  no luma change) and fine chroma texture (±0.6 code) on luma texture (±2 code).
- Error: ΔE ITP (BT.2124) of the BT.2020 PQ output against the same frame with float chroma and exact luma,
  `err95` = 95th percentile. Steps: ΔE ITP between pixels 4 apart, counted per Mpx. Added step: the luma seam
  rule (largest new step between equal source codes), limit 0.25 code.

## Stage 1: how big is the chroma staircase (v5, nearest chroma, err95)

| Case | sunset | bluesky | glow | dusk |
| --- | --- | --- | --- | --- |
| Luma staircase only (chroma float) | 1.10 | 0.64 | 2.40 | 1.97 |
| Chroma dc 0.8 only (luma exact) | 1.25 | 0.72 | 0.84 | 3.09 |
| Chroma dc 2.0 only | 1.81 | 1.05 | 1.25 | 3.91 |
| Luma deblocked + chroma dc 0.8 | 1.50 | 0.72 | 0.86 | 3.15 |

Per-pixel chroma rounding alone is almost as large as dc 0.8, so most of the
staircase is 8-bit chroma itself, made worse by DC-only blocks. In glow, luma deblock takes err95 from 2.47 to
0.86 and what is left is chroma.

Amplification (`amplification.py`, median ΔE ITP of a +1 code step, preset / SDR at paper white): v5 keeps chroma
steps at 1.00-1.06x of SDR, where they are already 0.9-4.7 ΔE ITP; film 1.07-1.18x; impact 1.06-1.31x, except
bluesky Cb 5.96x (the emissive driver turns a blue change into a luminance gain). Luma steps in the glow highlight
grow 3.9x on the shoulder. So with v5 the chroma staircase is not made by the HDR path; it was already at about
1 JND in SDR and HDR keeps it, while the luma deblock removes the bigger neighbour that hid it.

## Stage 2: the prototype (`chroma_deblock.py`)

`PlaneDeblock` runs the round 4 `MotionDeblock` on one chroma plane at chroma resolution (8x8 chroma cells =
16x16 luma, pyramid to 128). `ChromaDeblock` adds:

- **Joint weight**: Cb and Cr use `min(W_cb, W_cr)`, so a hue never moves in one plane only.
- **Luma guard**: a chroma cell gets weight 0 where its 16x16 luma block deviates from a plane fit by more than 1.5
  code (an edge or texture in luma), ramped bilinearly between cell corners. Reads the decoded luma, not the
  deblocked one.
- Clamp 1 code, gate range 1 code, V-128, strength 1, as for luma.

Methods: `R2c` (spatial), `R4c` (temporal), `R2c-plain` (no joint weight, no guard), `R2c-range2` (gate 2 code).

### A. Staircase (v5, err95 off -> R2c, nearest; luma exact / luma deblocked)

| Scene | dc 0.8 | dc 2.0 | steps > 1 ΔE per Mpx, dc 0.8 | added step |
| --- | --- | --- | --- | --- |
| sunset | 1.25 -> 1.25 / 1.50 -> 1.50 | 1.81 -> 1.81 | 144k -> 144k | 0.094 |
| bluesky | 0.72 -> 0.36 / 0.72 -> 0.37 | 1.05 -> 1.03 | 32k -> 0 | 0.125 |
| glow | 0.84 -> 0.32 / 0.86 -> 0.36 | 1.25 -> 0.74 | 74k -> 0 | 0.128 |
| dusk | 3.09 -> 1.36 / 3.15 -> 1.62 | 3.91 -> 2.05 | 192k -> 0.4k | 0.126 |

Bilinear chroma upsampling lowers off a little (sunset 1.25 -> 0.97) but changes nothing about the deblock's gain.
Impact what-if, luma deblocked, dc 0.8: bluesky 5.84 -> 1.98, glow 1.08 -> 0.41, dusk 3.45 -> 1.70; dc 2.0 bluesky
9.42 -> 8.95.

- **Sunset**: the chroma gradient is ~1.8 code per 8-px chroma cell, so cells fail the range-1 gate. Same as luma
  on steep gradients.
- **dc 2.0**: 2-code DC steps exceed range 1 (bluesky barely moves). `R2c-range2` fixes bluesky (1.05 -> 0.44) but
  softens the 2-code tint patch (kept 0.72-0.93 of its strength) and reaches the 0.25 added-step limit.
- A gate of 1.5 code (tried after the main run, luma deblocked): err95 bluesky 0.37 -> 0.27, glow 0.36 -> 0.30,
  dusk 1.62 -> 1.50 at dc 0.8, tint unchanged, added step 0.17; no help at dc 2.0. Worth trying on real clips.

### B. Details (dc 2.0, luma coded and deblocked, nearest)

| Scene | flat err95 off -> R2c | texture kept R2c / plain | tint kept off / R2c / range2 | disc, line, band err |
| --- | --- | --- | --- | --- |
| sunset | 1.89 -> 1.89 | 1.00 / 1.00 | 1.01 / 1.01 / 0.93 | unchanged |
| bluesky | 1.05 -> 1.03 | 1.00 / 0.80 | 0.97 / 0.97 / 0.83 | unchanged |
| glow | 1.26 -> 0.78 | 1.00 / 0.83 | 0.97 / 0.97 / 0.83 | unchanged |
| dusk | 3.94 -> 2.35 | 1.00 / 0.05 | 0.99 / 0.99 / 0.72 | unchanged |

Texture kept: chroma detail energy relative to off. Tint kept: Cb (Cr similar) step relative to truth. Disc and
line chroma error and the 95th percentile within 6 px of every detail edge are the same as off (building band
error falls by at most 0.02). Without the guard and joint weight (`plain`) the building edge is a little better
(bluesky 1.37 -> 0.90) but chroma texture is wiped out (dusk keeps 5%), so the guard stays.

### C. Moving frames (24 frames, flicker = motion-compensated frame-to-frame ΔE ITP, frames 8-23, vs off)

| glow | pan 0 | pan 1 | pan 3 | pan 8 |
| --- | --- | --- | --- | --- |
| R2c clean | +0.2% | -3.8% | -7.7% | -9.3% |
| R4c clean | -0.2% | -6.0% | -12.6% | -12.6% |
| R2c grain 0.35 | 0.0% | 0.0% | 0.0% | 0.0% |
| R4c grain 0.35 | +0.1% | -0.6% | -1.9% | -3.3% |

err95 on clean glow 1.25 -> 0.72 (R2c and R4c alike); with chroma grain 0.35 the spatial gate fails everywhere, so
R2c does nothing, while R4c's running average still lowers err95 from 1.95 to 1.70-1.77. The largest flicker in the
first 8 frames is at most +0.013 above off (glow, grain, still). Sunset: no change anywhere (steep gradient).

## Limits

- Synthetic frames only; real encoders code chroma with other block sizes and deblocking. The Mac's clips decide.
- The model leaves out parts of the impact path; impact numbers are a what-if. ΔE ITP over-weights very dark
  regions, so dusk numbers are large in SDR too.
- Steep colour gradients and 2-code DC steps are not helped (gate range); grain stops the spatial version.

## GPU change (text only, for the Mac)

- Two more planes through the round 4 passes at quarter resolution: cell statistics, pyramid levels, running
  average and hold for Cb and Cr. Each chroma plane is a quarter of the luma plane, so together they add about
  half of round 4's luma traffic and state (an estimate from plane sizes, not measured).
- The cell pass takes `min` of the two planes' weights and the luma guard: one plane-fit deviation per 16x16 luma
  block, which round 3's luma cell pass can write as one extra r8 value per chroma cell.
- The motion candidates are reused from luma, halved; no new search.
- The kernels read the corrected Cb/Cr texture in place of `uvTexture` before `reconstructedChroma`, so chroma
  siting and the nearest/bilinear choice stay as they are.

Run: `python3 -I tools/deblock-reference/chroma/test_chroma.py` (11 tests, ~1 s),
`staircase_study.py` (~2 min; `--quick`), `amplification.py` (~10 s), `chroma_study.py` (~4 min, 4 jobs).

10-bit input, luma and chroma together, and the 4K cost of both: `RESULTS_P010.md` (branch deblock-chroma-p010).
