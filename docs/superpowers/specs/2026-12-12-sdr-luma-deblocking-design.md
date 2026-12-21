# SDR luma deblocking for VP9 plateaus (design, 2026-12-12)

Status: approved by the owner 2026-12-12, with the answers to the builder check folded in. Decisions the owner has made are marked **(owner)**. Everything else is a
proposal by the coordinator, marked **(proposed)**, and the owner can change it before the plan is written. Where
this document leaves a detail open, it says "left to the builder".

## Why

YouTube's SDR renditions are 8-bit VP9. In wide, smooth areas (sky, haze, stage backdrops) the expansion to HDR
makes the stored steps visible as bands. The existing `sdrDequantizeStrength` (a range-gated 5×5 luma mean in
`nv12LumaSignal`, `SDRToHDR.metal`) does not remove them. The 2026-12-11 sky check (`BN5dc3FbY3U`, 10:00
sunset, 40× local-contrast sheets in `.build/tmp/quality/`) showed that the bands are staircases that follow
the codec's block grid. Dequantize 1 only softens the stair edges: flat-area micro-contrast falls 7% on the sunset
and 35% on the darker skyline, and the block staircase stays.

Measured on the source frame (`.build/tmp/quality/plateau_probe.py`, 960×540 sunset crop at 4K):

- Luma steps sit on the 32-pixel grid. A non-zero horizontal step occurs in 5.5% of the rows at x ≡ 0 (mod 32),
  against about 0.7% at other columns. x ≡ 16 is next (1.8%). The 8-pixel positions do not stand out.
- About 96% of the non-zero steps are one 8-bit code (24,018 of about 24,900).
- Flat runs along a row are wide: median 75 px, p90 248 px.
- Chroma also steps on its grid, but its flat runs have a median of 2–3 px. That looks like noise more than
  plateaus.

## Goals

1. Turn block-staircase plateaus in flat SDR luma into smooth gradients before the inverse tone curve. The target
   is interpolation between plateau values, not softer edges **(owner)**.
2. Leave texture, real edges and fine detail alone (see anti-goals).
3. Off by default: a new `HDRConfiguration.sdrDeblockStrength` with default 0. At 0, every output value is
   bit-identical to today, on full and sparse (sampled) render **(owner)**.
4. An HDRCore path fast enough for the player (realtime 4K60). Turning it on in HDRPlayer (option, saved setting,
   UI) is not part of this work; it comes with adoption into a preset **(owner)**. The calibration evaluator can
   run it too, including `SDR2HDR_SPARSE_RENDER=1`, but only for the auxiliary check in metric 5.
5. The filter runs on the decoded frame at its own resolution, before any scaling. The VP9 block grid belongs to
   that resolution (a 1440p VP9 stream has its grid at 1440p), so the statistics are only right there **(owner)**.

## Non-goals

- Chroma. Luma first; chroma is decided after the luma results **(owner)**.
- P010 and BGRA inputs. NV12 only, like dequantize **(proposed)**. The YouTube path decodes to NV12.
- Changing any preset. This work delivers the knob and the evidence. Adopting it into a preset (v10 or later) is a
  separate decision after the owner's playback review **(proposed)**.
- Temporal filtering of the picture itself.

## Anti-goals (a failure even if the numbers improve)

- Smearing texture: faces, crowd, stage surfaces, LED walls.
- A sky that crawls or shimmers in playback because the plateau estimate changes from frame to frame **(owner)**.
- New seams where the filter switches on or off, or switches level.
- A worse Tune score beyond noise. Tune is a safety check only: the 576-point score barely sees banding **(owner)**.

## Constraints

- 8 GB Mac. Extra textures must be small: the cell grid is 1/64 of the frame, and the pyramid is smaller still.
- The sampled kernels (`sdr*ToHDRSampled`) must give the same value as the full kernel at every sample point. So
  the statistics pass always runs over the full frame first.
- The VP9 block grid starts at the frame's top-left. Statistics are computed in source luma coordinates, before
  any scaling or cropping.
- Build, test and temp-file rules follow the project's working constraints (`.build/tmp`, swift flags, no media
  enumeration).

## Approaches

- **A. Block statistics first, then interpolate between flat block centres. Chosen (owner).** A small pass
  computes per-8×8-cell statistics. A pyramid groups them into aligned 16…128-pixel groups. The main kernel
  replaces a flat pixel with a bilinear interpolation of group means. It is cheap (one small pass, a few reads per
  pixel), uses the codec grid, and works with the sampled kernels.
- **B. Grid-blind large-radius range-gated blur (e.g. 33 taps, separable).** Simple, but it costs two full-resolution
  passes, flattens fine texture that happens to be flat, and ignores the grid. Rejected.
- **C. 10-bit reconstruction from distances between step contours.** The best gradients in theory, but it needs
  several distance-transform passes, which is heavy and complex for realtime 4K. Rejected for now.

## Design

### 1. Cell statistics pass (proposed)

One thread per 8×8 luma cell, aligned to the frame origin. The pass writes a small float texture of size
ceil(W/8) × ceil(H/8). Each cell stores mean (in 8-bit code units, Float), min and max. Partial cells at the
right and bottom edges use the pixels they have. This pass runs only when `sdrDeblockStrength > 0`, before the
main kernel, in the same compute encoder as the area-mask passes (`HDRProcessor`).

### 2. Pyramid (proposed)

From the cell texture, build aligned groups at 16, 32, 64 and 128 px. Each group keeps mean, min and max, where
min and max are the min and max over its member cells. A group is **flat** when max − min ≤ `T_range`
(proposed 1 code). A flat group therefore holds at most one quantisation step, and its mean is a sub-code estimate
of the true level. Level 8 is the cell texture itself. The pyramid can be one atlas texture or five; left to the
builder.

**Block-size estimate (owner).** VP9 uses 16- and 32-pixel transforms in flat areas, so the 8-pixel grid alone
misses most boundaries. For each cell, the estimated block size is the largest aligned level in {8, 16, 32} whose
group is constant (max − min = 0). That is one coded block, or more than one with the same value.

### 3. Interpolation in the main kernel (proposed)

`nv12LumaSignal` gains the deblock step, applied to the stored code before `yOffset`/`yScale`. For a pixel:

1. Choose a level ℓ. At level ℓ, take the four groups whose centres surround the pixel. If the union of their
   ranges is ≤ `T_range` and the pixel's own cell is flat, level ℓ is usable. ℓ is the largest usable level, up
   to `maxLevel`. If no level is usable, the pixel is unchanged.
2. Bilinearly interpolate the four group means at the pixel's position between the group centres.
3. Clamp to centre ± `clampCodes` (proposed: compare 0.5 and 1).
4. Output: `mix(centre, value, strength)`.

**Variants to compare (owner).** Plateaus are wider than one block (median run 75 px), so neighbouring 32-pixel
blocks often share a mean. Interpolating only between neighbours of the block's own size would then leave the
plateau flat and turn each step into a 32-pixel ramp. So the study compares:

- **V-block:** `maxLevel` = the cell's estimated block size (8/16/32).
- **V-64:** `maxLevel` = 64.
- **V-128:** `maxLevel` = 128. This is the multi-level form: it climbs while the neighbours' means are equal and
  the groups stay flat.

Switching level between neighbouring pixels must not create a new step. The requirement: no added step larger
than 0.25 code anywhere in a flat area, measured on the synthetic tests and the sky frames. How to get there (for
example a smooth blend between the results at ℓ and ℓ−1 near a level change) is left to the builder.

**With dequantize.** Where the deblock step changed a pixel (usable level found), its value is used and
dequantize is skipped for that pixel. Elsewhere dequantize runs as today **(proposed)**.

### 4. Configuration and plumbing (proposed)

- `HDRConfiguration.sdrDeblockStrength: Float`, 0…1, default 0, validated like `sdrDequantizeStrength`.
- `HDRConfiguration.sdrDeblockMaxLevel: Int`, one of {0 = block estimate, 64, 128}, default 128. Shader
  constants `T_range` and `clampCodes` start as parameters so the study can sweep them, then become constants.
- Passed through `SDRToHDRParameters` (Swift `MetalContext` and Metal struct), `CalibrationParameters`,
  `PresetStudyShape` (only when non-default), and `HDRSample`: `--off-deblock K --on-deblock K` and
  `--deblock-level N`, which work with `--crop`.
- Temporal state: none. Statistics are recomputed per frame **(proposed)**. If playback shows crawling, temporal
  smoothing of the pyramid means (reset at scene cuts) is a follow-up, not part of this work.

### 5. Performance (proposed)

Added GPU time per 4K NV12 frame ≤ 1.0 ms (statistics + pyramid + extra reads), measured with the existing
HDRSample timing path on an idle machine. Peak memory is unchanged within noise. Calibration scoring time with
deblock off is unchanged.

## Evaluation

### Fixtures (proposed)

- Sky clips outside all splits: `data_video/sky-check/BN5dc3FbY3U/`. Use frames at 2, 10 and 18 s of each clip
  and the crops from the 2026-12-11 sheets (sunset 1400,300; clouds 2700,250; skyline 2360,40; all 960×540).
- Gradient stand-ins in Tune: `y4k_5nlao6CYwNg_w20` t=7, `y4k_Ozi4u1URmYY_w20` t=7, `y4k_NGexPyAJgMA_w40` t=2.
- Texture fixtures: two Tune windows with faces and crowd, chosen by the builder from Tune only.

### Metrics (owner: flat-area measures, Tune as safety only)

All are computed on output luma in PQ code space, with off (strength 0) and each variant at strengths 0.5 and 1:

1. **Flat residual:** std of (output − 49×49 box mean) inside the flat mask (source 32-level groups flat). This is
   the `enhance.py` measure. Lower is better.
2. **Grid steps:** share of adjacent-pixel output differences larger than half an 8-bit code (converted to PQ),
   on grid lines (x or y ≡ 0 mod 16) against off-grid. Today the ratio is about 8 on the sunset. Target: close to
   1, with the absolute count down.
3. **Texture preservation:** the same residual inside the non-flat mask. It must stay within 1% of off.
4. **Temporal (owner):** over each 20 s clip, inside the flat mask, mean |out(t) − out(t−1)| for each variant minus
   the same for off. Both see the same camera motion, so a rise means the filter adds flicker. Proposed limit: no
   more than 5% above off.
5. **Safety (owner):** the calibration evaluator scores 320-px proxies (`PreparedEvaluationPlan.proxyWidth`), where
   the 32-px grid is about 2.7 px and blurred, so a Tune score cannot judge this filter. The main safety check is
   texture at source resolution: metric 3 on two Tune face and crowd windows, plus their area sheets.
   **Auxiliary (owner):** also run `HDRCalibrate preset-study --phase check` on Tune with the v10 candidate plus
   deblock (sparse render). Deblocking should barely move block means, so an unchanged Tune score (within 1e-4 of
   0.05314, per-window better/worse counts reported) confirms that no brightness leaks.

### Looking (owner)

- Sheets: the existing area sheet with `--crop` and the 40× enhancement, off against each variant.
- **Playback:** a 20 s side-by-side clip (off | on) of the sunset and skyline crops, as a PQ 10-bit file the owner
  can play on the MacBook Air (QuickTime or HDRPlayer). The sheets cannot show crawling; this can. How
  `HDRSample` writes the clip (AVAssetWriter HEVC Main10, ProRes, or 16-bit frames encoded by ffmpeg) is left
  to the builder. Output goes under `.build/tmp`.

### Decision (proposed)

The variant with the lowest flat residual and grid-step ratio that passes texture preservation, the temporal
limit and the Tune safety check goes to the owner's playback review. Adoption into a preset is a separate decision.

## Tests (proposed)

- Strength 0: bit-identical output against the current kernels, full and sampled, NV12 video and full range.
- Synthetic staircase: plateaus aligned to the 32 grid, one-code steps, a slow vertical gradient. On, the output is
  monotonic, with no step above 0.25 code. V-128 has a lower residual than V-block on 75-px-wide plateaus.
- A real edge (3-code step) and ±2-code noise texture: unchanged, or within 0.1 code.
- Sampled kernel equals full kernel at sample points with deblock on.
- Frame sizes that are not multiples of 8, 32 or 128, such as 2160 rows.
- Configuration validation and `PresetStudyShape` round trip.

## Decided by the owner (2026-12-12)

- Approach A. Luma only first. Default 0.
- Estimate the real block size from flatness on the 8 grid, not 8-pixel boundaries only.
- Interpolate between flat block values (centres), not edge smoothing. Compare the multi-level form (64/128).
- Evaluate with flat-area measures. Tune is a safety check only.
- Check temporal stability by playing 20 s clips, not only by sheets.
- Builder check answers: safety by source-resolution texture checks on Tune face/crowd windows, with the proxy Tune
  score as an auxiliary no-brightness-leak check; HDRCore path only, no player controls yet; the filter runs at
  the decoded resolution before scaling.

## Left to the builder

Texture formats and atlas layout, threadgroup sizes, the seam-blending method, the clip encoding route, and the
choice of the two texture fixtures (Tune only).
