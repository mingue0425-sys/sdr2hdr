# Highlight recovery over time: flicker study

Branch `highlight-temporal`, from `highlight-recovery` (498fddd). Python only;
the Metal draft is not changed. Kernel changes are listed at the end.

Files:

- `temporal_synth.py`: synthetic sequences with known object motion
- `hr_temporal.py`: `hr_core.recover` split into map statistics and the
  full-resolution step, plus `TemporalRecovery` (statistics carried between
  frames, reset on scene cuts) and the max-pool inside test for 1/4 maps
- `temporal_study.py`: runs every sequence × engine × method, writes JSON
- `temporal_report.py`: prints the tables below from the JSON
- `temporal_results.json`: the run these tables come from
- `test_temporal.py`: 8 tests (run as `python3 -I test_temporal.py`)

Reproduce: `python3 -I temporal_study.py OUT --jobs 8` then
`python3 -I temporal_report.py OUT/temporal_results.json`.

## Sequences

All at 320×180. Noise is SDR code-value noise in 8-bit steps.

| name | frames | what moves |
|---|---:|---|
| moving lights | 48 | street lights and a lamp drifting across, noise 0.6 |
| moving reflections | 48 | small speculars on a moving object, noise 0.6 |
| slow brightening | 48 | sunset scene, exposure −1.0 → +0.75 stops |
| still, noise 0.6 / 2.0 | 32 | lamps, specular, sun; only noise changes |
| moving lights, noise 2.0 | 48 | as above, heavy noise |
| two cuts | 48 | lights → sunset → reflections, cuts at 16 and 32 |
| moving lights / reflections, no noise | 48 | as above with no noise |

## Metric

- **accuracy**: mean |log2 recovered − log2 truth| over pixels whose SDR max
  channel is ≥ 0.97, in stops. Lower is better.
- **flicker**: frame-to-frame roughness of that error,
  |e(t) − (e(t−1) + e(t+1))/2|, averaged over the same pixels. e at t−1 and
  t+1 is read where the object was (the synth knows each object's centre), so
  an object's shape error moving across pixels is not counted as flicker. A
  fixed-pixel version is also in the JSON (`fixed_pixel_flicker`); it
  counted that shape error and overstated flicker on moving reflections.
- **core flicker**: the same over pixels clipped in every channel.
- **object / peak**: roughness of each object's mean error and of its
  brightest recovered value.

Criterion, fixed before measuring: flicker ≤ 1.05 × off, and object and peak
flicker ≤ 1.05 × off or below 0.003 stops. "over (px, obj, peak)" in the
tables names which part fails.

## Methods

- **off**: SDR expanded with no recovery.
- **per-frame**: `hr_core.recover` on every frame alone (full-resolution maps).
- **temporal**: the same with `TemporalRecovery` defaults: EMA weight 0.25
  for the new frame with a per-cell dead band (k and glow 15% relative, colour
  0.06 absolute), the dome pulled 0.35 towards the last frame's where the
  blob has not moved, geometry never carried, reset on a cut.
- **1/4**: maps at a quarter of the frame in each direction, as the Metal
  draft builds them (960×540 at 4K). **max pool**: a 1/4 cell is inside if
  any of its pixels is fully clipped.

## Results

Two engines: `edr-4x` (1000 nits, EDR, 4× headroom) and `pq-1000`.

### What the extra flicker is

- With no noise the extra flicker is almost the same (pq moving lights:
  +68% clean, +30% with noise against a noisier off). Most of it comes from
  motion and sampling, not noise. Stats taken from a noise-free copy of each
  frame only help still scenes.
- Most of it sits in the partly clipped band at the rim of each highlight,
  where `hr_core` rebuilds the clipped channels pixel by pixel. "hue only"
  (that step alone, no dome) is already +15% (pq moving lights) and +32%
  (moving lights, no noise) over off. Map-level carry-over cannot touch it.
- The rest is the dome in fully clipped cores (core and peak flicker).
- At 1/4 maps, speculars smaller than a map cell drop in and out of the map
  as they cross the cell grid: peak flicker 0.027 stops on pq moving
  reflections.

### Key numbers (pq-1000)

| sequence | method | accuracy | flicker vs off | core | peak |
|---|---|---:|---:|---:|---:|
| moving lights | off | 0.371 | 0.0154 | 0.0040 | 0.0003 |
| | per-frame | 0.168 | +30% | 0.0085 | 0.0070 |
| | temporal | 0.168 | +19% | 0.0044 | 0.0043 |
| | temporal 1/4 | 0.193 | +36% | 0.0045 | 0.0025 |
| moving reflections | off | 0.357 | 0.0141 | 0.0057 | 0.0020 |
| | per-frame | 0.110 | +38% | 0.0090 | 0.0097 |
| | temporal | 0.110 | +35% | 0.0087 | 0.0075 |
| | per-frame 1/4 | 0.202 | +65% | 0.0216 | 0.0270 |
| | per-frame 1/4, max pool | 0.175 | +39% | 0.0130 | 0.0055 |
| | temporal 1/4 | 0.174 | +37% | 0.0122 | 0.0041 |
| slow brightening | off | 0.360 | 0.0109 | 0.0040 | 0.0016 |
| | per-frame | 0.184 | +36% | 0.0050 | 0.0038 |
| | temporal | 0.177 | +29% | 0.0048 | 0.0037 |
| still, noise 0.6 | per-frame | 0.168 | +23% | 0.0072 | 0.0030 |
| | temporal | 0.168 | +13% | 0.0056 | 0.0025 |
| | temporal 1/4 | 0.211 | +4% (pass) | 0.0035 | 0.0010 |
| moving lights, noise 2.0 | per-frame | 0.165 | +12% | 0.0131 | 0.0079 |
| | temporal | 0.165 | +7% | 0.0095 | 0.0045 |

edr-4x shows the same pattern at about half the size: moving lights +16% →
+10%, moving reflections +22% → +20%, and still noise 0.6 passes with
temporal (−0%). Full tables for both engines and all 8 methods are in the
JSON; `temporal_report.py` prints them.

### Findings

1. **Per-frame recovery fails the criterion** on every moving and
   brightening sequence, on both engines and both map sizes. Still scenes
   with light noise are near the line.
2. **Carry-over costs no accuracy.** Accuracy with `temporal` is the same as
   per-frame to the third decimal everywhere, and a little better on slow
   brightening (pq 0.184 → 0.177).
3. **Carry-over roughly halves core and peak flicker** on moving lights
   (pq core 0.0085 → 0.0044, peak 0.0070 → 0.0043) and brings still noisy
   scenes to a pass at 1/4. Total flicker drops by a third to a half of the
   excess over off.
4. **Max pool fixes the 1/4 reflections.** Peak flicker 0.027 → 0.0055
   (0.0041 with carry-over), and accuracy improves (0.202 → 0.175). On still
   frames it only changes speculars (edr 0.112 → 0.091, pq 0.211 → 0.180);
   lights, sun, broad areas and graphics are unchanged, with no false boost
   on graphics.
5. **Scene cuts work.** Both cuts are found at exactly frames 16 and 32,
   with no false cuts on any other sequence. After a cut the result equals
   the per-frame result (pq accuracy after cut 0.0974 vs 0.0973, flicker
   after cut identical).
6. **What still fails** is mostly the per-pixel partly clipped band (finding
   above). Moving sequences stay over +5% even with carry-over, and the
   clean sequences show it most (pq moving lights, no noise: +45%).
   Fixing it needs a change to the per-pixel step itself (for example
   reconstructing from carried map colour instead of per-pixel least
   squares in the band), not more carry-over.
7. **Tried and dropped**: a slower average (alpha 0.125) helps slow
   brightening a little (pq +27%) but is worse on moving reflections
   (pq +36%, peak 0.0080 against 0.0075); sub-pixel depth gave no gain on lights and more
   flicker on speculars (kept, off by default); smooth max/min in the lift
   and a Gaussian colour fill instead of push-pull did not help.

## Kernel changes this implies (not made)

Facts from the draft on `highlight-recovery-metal` (aa4a996), read only:
the main kernel reads the recovery map at texture 5 (NV12/P010) or 4
(BGRA); the map is 960×540 at 4K; all recovery textures live in
`HighlightRecoveryResources` per output lease (3 rotating leases); no
recovery history is kept; the existing temporal state is CPU-side and
learns of a cut one frame late.

1. **Max pool**: Coverage also writes the max of c_all per cell (cellsB
   becomes RG32F), and `highlightRecoveryInside` uses
   `mean > 0.5 || max > 0.99` when the map is smaller than the frame.
2. **History textures** outside the rotating leases, ping-pong, one pair per
   map size: RGBA16F (q.rgb, k) and RGBA16F (glow, dome, inside, unused).
   About 17 MB at 960×540.
3. **FinalMap** reads history and applies the EMA with dead band to k, glow
   and q (renormalising q), builds the dome from the carried k and glow with
   the current geometry, pulls the dome towards history where inside in both
   frames, then writes the map and the new history.
4. **historyValid** in the dispatch parameters: 0 on the first frame, a
   size or configuration change, seek or flush (`clearTemporalHistory`,
   `outputSequenceWasFlushed`), a temporal generation change, and a scene
   cut.
5. **Cut test on the GPU**: a small pass that reduces cellsA to a 16×9
   log-luma grid plus clipped share and compares with the stored previous
   values before FinalMap, because `HDRTemporalControlState.isSceneCut` is
   a frame late for this.
6. Frames must go through in display order; history should be off in
   offline and calibration evaluation.
7. No sub-pixel depth.
8. The CPU twin (HDRReference) needs the same state to stay comparable.
