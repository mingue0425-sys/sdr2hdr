# O2: temporal deblock with future frames, and bit-depth expansion (offline mode)

Branch `upgrade-bidir-deblock`, off `integration` f6fd751. Python only (Linux, no Mac): nothing here changes HDRCore,
its shaders or the player. Item 3 of `UPGRADE_OPTIONS.md` (O2), first step: a future-frame option for the temporal
deblock reference, compared with past only, then bit-depth expansion of 8-bit sources before the HDR stretch.

## What was added

- `bidir.py`: `BidirectionalDeblock(mode='both' | 'past' | 'future')`. Round 4 (`motion.py`, the motion-aware
  temporal deblock) runs forward and, a second time, backward over the clip; per 8x8 cell the two running averages
  are mixed by the noise each still carries (formula in the module docstring), and round 4's own output step runs
  on the mixed state. `mode='past'` is round 4 bit for bit (`test_bidir.py`).
  Also three dequantizers for bit-depth expansion, all clamped to the source code +-0.5: spatial (patch 05's 5x5
  range-gated mean), temporal (the motion-compensated average itself), and both.
- `motion.py`: `__call__` split into the update and `_output(y, pick)`, so the output can run on a mixed state.
  No change in behaviour (`test_motion.py` passes unchanged).
- `bidir_study.py`: round 4's synthetic scenes (`motion_study.SCENES`, 24 frames 1280x720, sunset sky, faint grain,
  pans, zoom, cuts) with round 4's measures. Results: `bidir_results.json`.
- `clip_study.py`: the same settings on real video at source resolution, with full-resolution measures of this study's
  own (named in the docstring: `band_ref`, `flat_residual`, `contour`, `grid8`, flicker by `flicker_mc.mc_lf`).
  `--regrain STD --crf N` makes a grainy stand-in with an exact truth. Results: `clip_results.json` (as decoded),
  `clip_regrain_results.json` (grainy stand-in).
- `flicker_mc.py` (+ test, `FLICKER_MC.md`) taken unchanged from branch `flicker-mc` (9377285).

The full-resolution banding metric of branch `upgrade-metrics` (M1) was not pushed when this ran (checked
2026-12-14), so the clip measures are this study's own simple ones, not CAMBI.

## Clips

The deblock-eval sky clips (sky-sunset, sky-clouds, sky-skyline) are on the Mac only. The stand-in is the one real
8-bit clip in the repository: `data_video/virgin_candidates/dvb_live_linear_caminandes_hevc_uhd_sdr_hlg`, the
Caminandes short as 8-bit HEVC SDR and 10-bit HEVC HLG, 3840x2160, 50 fps, 1.6 Mb/s each, frame-aligned.
Four 1024x576 crops (x, y multiples of 32), 60 frames each: a dark blue sky at a shot start, the penguin shot's soft
sky, ice and snow, and a window across a cut. It is computer animation: there is no frame-to-frame grain in the skies
(median cell noise 0.000), so the temporal path never runs there. For the grainy case a second run takes the same
crops' picture (from the 10-bit rendition, mapped to SDR codes), adds Gaussian grain (std 0.35 code, new every frame),
rounds to 8 bits and codes it with x265 (CRF 30, about 130 kb/s for the crop, close to the clip's own 1.6 Mb/s at 4K):
real picture content and a real encoder, synthetic grain, and an exact truth (the picture before grain and coding).

## Results

### Future frames (synthetic, round 4's measures; banding = mean |9x9 box of output - 9x9 box of truth| in the sky)

| Scene | Flicker, past / both | Banding, past / both | First 8 frames, past / both | 8 frames after the cut, past / both |
|---|---:|---:|---:|---:|
| still, grain | -0.2% / -2.1% | 0.0914 / 0.0899 | 0.1725 / 0.0953 | - |
| intra pan 3, grain | +1.2% / -0.2% | 0.0957 / 0.0922 | 0.1757 / 0.1008 | - |
| intra pan 16, grain | +0.2% / -1.9% | 0.1039 / 0.0881 | 0.1527 / 0.0906 | - |
| inter pan 3, grain | -29.8% / -36.0% | 0.1375 / 0.1269 | 0.2143 / 0.1444 | - |
| zoom 1%, grain | -3.8% / -9.0% | 0.1559 / 0.1470 | 0.1871 / 0.1102 | - |
| cut, still, grain | +8.4% / -3.8% | 0.1398 / 0.1011 | 0.1725 / 0.0980 | 0.1793 / 0.1067 |
| cut, inter pan 3, grain | -0.1% / -3.7% | 0.1624 / 0.1210 | 0.2143 / 0.1421 | 0.1938 / 0.1228 |
| still / pan / cut, clean | same | same | same | same |

(Flicker is relative to the source, limit +5%; off has banding about 0.23 on all of them.)

- The gain is where past only has a short history: the first 8 frames of a shot lose 33-45% of their banding, the 8
  frames after a cut 37-41%. Once settled the gain is small: 2-8% on still scenes, pans and the zoom, 15% on the
  16 px/frame pan.
- `cut, still, grain` goes from +8.4% flicker (over the 5% limit) to -3.8%, and its largest single-pair flicker
  after the cut from +22.7% to +6.8%. On `cut, inter pan 3, grain` the largest single pair rises (+15.8% to +22.7%)
  while the mean falls; that one pair is the frame where the forward side has just restarted and the backward side
  carries the cell (see open points).
- Largest added step falls on pans (intra pan 3: 1.87 to 1.01 code).
- Doubling past frames instead (alpha 1/16, past only) does not do this: start banding is unchanged and settled banding
  is no better. The gain comes from having frames on both sides of a shot start or cut, not from more frames.
- Grain is kept as in round 4 (grain correlation 0.99-1.0). Clean pictures take the single-frame path either way, so
  both modes are identical there.

### Bit-depth expansion (same scenes)

| Scene | off | BD spatial (patch 05) | BD temporal, both | BD temporal + spatial | O2 both | O2 both + BD spatial |
|---|---:|---:|---:|---:|---:|---:|
| still, clean: banding | 0.2260 | 0.2219 | 0.2192 | 0.2152 | 0.0992 | 0.0982 |
| still, grain: banding | 0.2262 | 0.2223 | 0.2147 | 0.2111 | 0.0899 | 0.0899 |
| still, grain: grain kept | 1.00 | 0.49 | 0.50 | 0.49 | 1.00 | 0.59 |
| intra pan 3, grain: flicker | 0 | +14.8% | -36.7% | -13.9% | -0.2% | +9.3% |

- On its own, de-quantizing (any of the three) barely moves banding against the truth (-2 to -5%): the bands here are
  DC-coded blocks and 75-px plateaus, which a +-0.5-code clamp in a 5x5 window or a time average cannot turn into a
  ramp. The deblock's 128-px pyramid can (-55 to -60%).
- The temporal dequantizer is a denoiser: it removes half the grain (and its flicker with it). The deblock is built to
  keep grain, so this is not the expansion to want on grainy sources.
- Patch 05 on top of the deblock adds nothing to banding on grainy scenes, removes 40% of the grain and adds flicker on
  pans (+9.3%). It does help clean pictures with fine one-code contours (next section).

### Real clip, as decoded (Caminandes, 60 frames per crop)

| Crop | Setting | flat_residual | contour (steps >= 0.5 code) | mc_lf vs off |
|---|---|---:|---:|---:|
| dark sky (clean, past = both) | off | 0.305 | 1.52% | 0 |
| | round 4 (past or both) | 0.183 | 0.27% | -12.5% |
| | BD spatial alone | 0.274 | 0.01% | -0.3% |
| | both + BD spatial | 0.180 | 0.01% | -11.7% |
| penguin sky (clean, past = both) | off | 0.311 | 1.41% | 0 |
| | round 4 (past or both) | 0.195 | 0.29% | -11.9% |
| | BD spatial alone | 0.280 | 0.01% | -0.2% |
| | both + BD spatial | 0.191 | 0.02% | -11.4% |
| ice and snow (temporal path 70%) | off | 0.929 | 4.77% | 0 |
| | round 4 past | 0.905 | 4.00% | -9.5% |
| | O2 both | 0.906 | 4.03% | -11.3% |
| | both + BD spatial | 0.890 | 0.33% | -11.1% |
| across a cut (temporal path 53%) | off | 0.492 | 4.61% | 0 |
| | round 4 past | 0.438 | 3.23% | +12.6% |
| | O2 both | 0.433 | 3.03% | +2.7% |
| | both + BD spatial | 0.422 | 0.13% | +0.7% |

- The CG skies carry no frame-to-frame grain (median cell noise 0.000), so the single-frame path runs on every frame
  and past only equals both ways there. The deblock takes out about 80% of the one-code contours and 40% of the
  plateau-scale residual; the 5x5 dequantizer after it removes nearly all of the rest of the contours (0.27% to 0.01%)
  without adding flicker. That is the case for bit-depth expansion: clean sources (animation, graphics, clean
  digital), after the deblock.
- Where the temporal path runs, both ways is steadier than past only: across the cut, motion-compensated flicker
  +12.6% with past only, +2.7% with both; in ice and snow -9.5% and -11.3%. Banding-type measures move by 1-6% between
  the two.
- The approximate reference from the 10-bit rendition is too coarse to rank these (fit residual 0.41-1.8 codes;
  band_ref moves by under 0.015 code), so it is in the JSON but not used for conclusions.

### Real picture with grain (x265 stand-in)

Same four crops, 60 frames each, grain std 0.35 code then x265 CRF 30. Banding (`band_ref`) here is against the exact
truth (the picture before grain and coding). x265 at this rate removes most of the added grain in the flat areas, so
the temporal path ran on 87% of the penguin-sky frames and 82% of ice and snow, but only 8% of the dark sky and none of
the cut window.

| Crop (temporal path) | Setting | band_ref vs truth | flat_residual | contour | mc_lf vs off |
|---|---|---:|---:|---:|---:|
| dark sky (8%) | off | 0.347 | 0.305 | 2.53% | 0 |
| | round 4 past | 0.344 | 0.183 | 1.18% | -16.1% |
| | O2 both | 0.344 | 0.181 | 1.32% | -17.4% |
| | both + BD spatial | 0.343 | 0.178 | 0.20% | -16.6% |
| penguin sky (87%) | off | 0.379 | 0.383 | 5.96% | 0 |
| | round 4 past | 0.363 | 0.280 | 5.29% | -13.7% |
| | O2 both | 0.360 | 0.264 | 5.28% | -15.8% |
| | both + BD spatial | 0.361 | 0.234 | 0.64% | -15.0% |
| ice and snow (82%) | off | 0.502 | 0.704 | 8.80% | (0.006) |
| | round 4 past | 0.497 | 0.670 | 7.52% | (0.015) |
| | O2 both | 0.497 | 0.675 | 7.58% | (0.018) |
| | both + BD spatial | 0.491 | 0.664 | 0.79% | (0.017) |
| across a cut (0%) | off | 0.401 | 0.630 | 5.57% | (0.000) |
| | round 4 past = both | 0.392 | 0.596 | 4.22% | (0.000) |
| | both + BD spatial | 0.387 | 0.583 | 0.32% | (0.000) |

- Where the temporal path runs (penguin sky), both ways beats past only by a little: flat residual -5.5%, banding
  against truth -0.9%, flicker -15.8% against -13.7%. The large start-of-shot gain of the synthetic scenes (33-45%)
  does not show here: after x265 there is little grain left for the past-only average to wait out.
- Against the exact truth the deblock moves plateau-scale banding by only 1-5%: most of the error is the encoder's
  own (smoothing and blocks at CRF 30), larger than the deblock's one-code clamp. The 5x5 dequantizer after the
  deblock again removes 85-95% of the one-code contours.
- In ice and snow and the cut window the coded picture hardly changes from frame to frame (motion-compensated
  flicker 0.006 and 0.000 on the 10-bit scale), so percentages there are meaningless; absolute values are given in
  brackets. The deblock raises it in ice and snow to 0.015-0.018, still under 0.005 of an 8-bit code.

## Cost

- Python reference on 1024x576 crops (4 cores shared with other runs): past only 0.31-0.38 s/frame, both ways
  0.48-0.54 s/frame (1.4-1.6x): two update passes (motion search, cell statistics) and one output pass.
- Memory: the backward states of a chunk must be kept until the output pass. Per 4K frame: the average (8.3 M px,
  16.6 MB as half floats) plus five per-cell arrays (130 k cells, about 2.6 MB as floats): about 19 MB, so a 48-frame
  chunk holds about 0.9 GB. On the M2 8 GB, chunks of 32-48 frames with an overlap of 8 (the backward history the
  last frames of a chunk need) keep this under 1 GB; a chunk boundary only shortens the last frames' future history.
- GPU work per frame (estimate, not measured): about 1.6x round 4's temporal path, which PERF_BUDGET put over the 4K60
  budget for real time; offline this only sets the conversion speed.

## Open points (need the Mac or a follow-up)

1. Run `clip_study.py` (or HDRSample with a port) on the real sky-check clips, which have real grain; the synthetic
   grain stand-in and the clean CG clip bracket them but are not them.
2. Score the output after the real v10 curve, in PQ, with the M1 metric (CAMBI) once `upgrade-metrics` lands; the
   measures here are on stored luma in source codes.
3. The single-pair flicker peak right after a cut in `cut, inter pan 3, grain` (+22.7%): try fading the backward
   side's weight in over the first frames after a forward restart instead of switching by noise share alone.
4. Gate patch 05 by the deblock's own grain test (median cell noise < grain_on): on for clean pictures, off for grainy
   ones, where it removes grain and adds flicker.
5. The Metal port: a second (backward) pass over a decoded chunk and the mixed state, in the offline converter (O0).
