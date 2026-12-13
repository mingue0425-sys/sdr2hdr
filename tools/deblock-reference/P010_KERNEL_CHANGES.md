# P010 deblock: what the Metal/Swift port needs to change

Round 5 (branch deblock-p010) extends the reference to 10-bit luma (`p010.py`). Nothing on this branch touches
`SDRToHDR.metal`, the Swift sources or `draft/`; this list is for whoever ports the kernels (the 8-bit port is in
progress on deblock-temporal-metal). Numbers and reasons are in RESULTS.md, round 5. Each item names the reference
function that defines the behaviour.

## 1. Code units

- **Read codes, not 8-bit codes.** Every place the draft writes `rint(yTexture.read(...).r * 255.0f)` (cell stats,
  grain-dot offset, centre code; `draft/SDRDeblock.metal.draft` lines ~81, 222, 253, 277) reads the 10-bit code
  instead: `p010CodeFromUnorm(stored)` (`SDRToHDR.metal`, `round(stored * 65535 / 64)`, clamped to 0...1023). P010
  stores the code in the top 10 bits of a 16-bit word, so `stored * 1023` is wrong by up to 0.5 code.
- **Write back the same way.** The draft returns `codes / 255.0f` as a stored value; for P010 return
  `codes / 1023.0f` and feed it to the code->signal step of `p010LumaSignal` (`(code - yOffset) * yScale`), not to
  `p010CodeFromUnorm` again, so the sub-code result is not rounded away. Simplest: a `p010LumaSignal` variant that
  takes the deblocked code as a float, parallel to the `nv12LumaSignal` change in the draft.
- **Atlas and state textures keep their formats.** Cell means, mins and maxes are already float (rgba32Float
  atlas). The round 3/4 state (running average, held smooth value) in r16Unorm stored as `code / 1023` has a
  resolution of 0.016 10-bit code, the same absolute precision as `code / 255` has in 8 bits. Nothing to widen.
- **Limited range** is 64...940 (8-bit 16...235 x 4). The filter never needs it except where the 8-bit draft
  clamps to 16...235 (it does not today); full-range P010 needs no special case.

## 2. Thresholds (`p010.thresholds`, STEP = 4)

Staircase thresholds are the 8-bit value times 4. Everything else is unchanged.

| Parameter (draft / reference name) | 8-bit | P010 |
| --- | --- | --- |
| `sdrDeblockRangeCodes` / `range_codes` (gate range, T_range) | 1 | **4** |
| `sdrDeblockClampCodes` / `clamp_codes` | 1 | **4** |
| dead band (`deadband`) | 0.05 | 0.2 |
| grain switch (`grain_on`) | 0.05 | 0.2 |
| reset on detail (`reset_detail`) | 0.75 | 3 |
| reset on mean change (`reset_mean`, `reset_abs`) | 0.4, 0.9 | 1.6, 3.6 |
| hold band (`hold_band`) | 0.6 | 2.4 |
| predictor tie offset (`choice_offset`) | 0.02 | 0.08 |
| scene-cut level change (`cut_level`) | 2 | 8 |
| rounding window (`round_sure`, `round_unsure`) | 0.2, 0.35 | unused by default (section 3); 0.2, 0.35 x lattice |
| noise allowance / slack (`allowance_k`, `slack_k`), alpha, hold_k, hold_soft, choice_margin, cut_share, fade | measured or unitless | unchanged |

- The grain guard's dot offset (`deblockDotOffset`, -1/0/+1 code) is an 8-bit-shaped test: a grain dot one 8-bit
  code off its surroundings is 4 10-bit codes off, and 10-bit grain is not quantised to whole steps. Round 2 left
  the guard off by default and round 3/4 replaced it; keep it off for P010 (`sdrDeblockGrainGuard = false`) rather
  than port it.
- Don't expose STEP 2 or 6 as presets: 2 leaves the codecs' jumps in on 8-bit-origin content, 6 erases faint
  detail (RESULTS.md, round 5). One parameter scaling all of the above, defaulting to 4, is enough for tuning on
  real clips.

## 3. The correction base (round 4 change, P010 only so far)

- Round 4 measures the correction from the running average rounded to whole codes where it has settled, and from
  each 8x8 cell's own plane elsewhere (`motion.MotionDeblock.base`, base 'round', `ref.cell_plane`). On 10-bit
  input use the **blended plane** instead (`p010.blended_plane`, base 'plane'): per pixel, the planes of the four
  cells whose centres surround it, each evaluated at the pixel and mixed bilinearly. No rounding.
- GPU: the cell pass already sums the average per cell; add sum(x y), sum(x A), sum(y A) (the x and y sums and the
  centroid are fixed for whole cells; partial border cells use their real pixels) and store a, bx, by per cell
  (one rgba16Float or rgba32Float texture on the cell grid, 0.5 MB at 4K). The main kernel reads 4 cells, 12
  values, a bilinear mix: the same pattern as the level corners.
- Why: on grainy 10-bit decodes the noise left in the average is as large as the rounding window, so round-or-plane
  flips per pixel, and cell planes jump at cell edges; together they left steps up to 5 codes between neighbours
  with equal codes. The blended plane keeps every such step under 1 code at the same banding.
- 8-bit content keeps round 4's base for now (test_p010.py checks that STEP 1 with plane 'cell', base 'round' is
  round 4 exactly). Whether the blended plane helps 8-bit too was not measured.

## 4. Lattice detection (optional)

- Only needed if the rounded base (section 3) is kept. A 4-bin histogram of `code & 3` per frame
  (`p010.lattice_of`): if at least 99% of luma pixels share one residue, the picture is an exact 8-bit picture
  written into 10 bits and rounds on that 4-code lattice, otherwise on 1 code. One atomic add per threadgroup in
  the cell pass, read back on the next frame. Real 10-bit decodes and 8-bit->10-bit re-encodes are never exact x4
  (re-encodes measured 0.90-0.97 on one residue), so with the blended plane this can be skipped.

## 5. Gating and configuration (Swift)

- The draft gates on `isNV12` (`DeblockGlue.swift.draft` ~line 164) and the doc comment says "NV12 only". P010
  input (`InputPixelFormat.isP010`: 420YpCbCr10BiPlanar video and full range) needs the same passes with the P010
  read, and the five P010 conversion kernels (`sdrP010ToHDR`, `...Guided`, `...Debug`, `...Sampled`,
  `...GuidedSampled`, which call `p010LumaSignal(yTexture.read(gid).r, p)`) get the deblock textures bound as the
  NV12 kernels do. The P010 statistics kernels (temporal luminance, area coverage) read raw luma; leave them, as
  the 8-bit draft leaves the NV12 ones.
- Pick thresholds per input: the parameter struct gets the scaled values from Swift (8-bit: x1, P010: x4) so the
  kernels stay unit-agnostic; or add one `sdrDeblockCodeScale` (255 or 1023 for the read, plus the threshold scale).
  The first keeps the shader simpler.
- `HDRReference` (CPU) does not run the deblock for NV12 either; no change.
- The existing 8-bit dequantize (`sdrDequantizeStrength`, `nv12LumaSignal`) has no P010 counterpart and doesn't
  need one: where the deblock acts it replaces dequantize, and native 10-bit has no 8-bit staircase to dequantize.

## 6. Things to check on the Mac with real clips

- **Flicker measurement.** Measure flicker after moving the previous frame by the pan (motion-compensated). The
  codecs keep a staircase still in skipped blocks while the picture pans, so an unmoved frame difference of the
  source is small, and a deblocked gradient that follows the pan reads as +70...+90% "flicker" on clean synthetic
  pans even where the truth itself reads +180...+230%. A 1.5-2x clip flicker ratio on panning content may be this
  and not a defect; the same holds for 8-bit.
- Which encoders the clips came from: the synthetic study used libvpx-vp9, SVT-AV1 and x265 as stand-ins
  (VideoToolbox HEVC and libaom AV1 were not available). Grid alignment differs (VP9 none, HEVC weak, AV1 strong at
  64), which the pyramid handles, but jump heights per encoder are worth one check.
- HEVC Main10 at low bitrate showed a level bias (decode about 1 code below the master over the sky) that no
  deblock removes; it is not banding.
