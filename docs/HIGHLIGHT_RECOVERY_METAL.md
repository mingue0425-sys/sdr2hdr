# Highlight recovery: Metal draft (2026-12-11)

Status: **DRAFT, NOT COMPILED.** No Swift or Metal compiler was available
when this was written. The Metal kernels were checked only through a CPU
port (`tools/highlight-recovery/metal_port.py`) that mirrors them line by
line. Nothing has run on a GPU or on real video yet.

Design and reference: `docs/HIGHLIGHT_RECOVERY_DESIGN.md`,
`tools/highlight-recovery/hr_core.py`.

## What is in the branch

- `Sources/HDRCore/Shaders/SDRToHDR.metal`
  - New field `highlightRecovery` in `SDRToHDRParameters`, just before
    `sdrDequantizeStrength` (which stays last).
  - Map passes at the end of the file: `highlightRecoveryCoverage{NV12,P010,BGRA}`,
    `highlightRecoveryPrepare`, `highlightRecoveryJumpFlood`,
    `highlightRecoveryDistance`, `highlightRecoveryMaxDown`,
    `highlightRecoveryRingGlow`, `highlightRecoveryPushDown`,
    `highlightRecoveryPullUp`, `highlightRecoveryFinalMap`.
  - Per-pixel step `highlightRecoveryApply`, called from `transformSignalRGB`
    after the curve and before area awareness, only when
    `p.highlightRecovery > 0`.
  - Every main kernel (realtime, Guided, Debug, Sampled, GuidedSampled) reads
    the map from texture 5 (YUV) or 4 (BGRA).
- `Sources/HDRCore/HighlightRecoveryEncoder.swift`: geometry, textures,
  pipelines and the pass order.
- `HDRConfiguration.highlightRecovery` (0...1, default 0), `MetalContext`,
  `HDRProcessor` wiring, `HDRBenchmark --highlight-recovery 0...1`.
- `Tests/HDRCoreTests/HighlightRecoveryTests.swift`.
- `tools/highlight-recovery/metal_port.py`, `test_metal_port.py`,
  `compare_metal_port.py`, `PORT_MATCH.md`.

Deblocking and dequantize code (`nv12LumaSignal` and friends) is untouched.

## Off means off

With `highlightRecovery == 0` (the default, every preset) no recovery pass is
encoded, the main kernels get `areaPlaceholderTexture` at the map slot, and
`transformSignalRGB` skips the step on a uniform branch. The only change in
the off path is one extra float in the parameter struct and one extra bound
texture. Bit-identity against `highlight-recovery` must be confirmed on the
Mac (step 2 below); fast math is not expected to change it, but it is not
proven.

If any recovery pipeline fails to build, or textures can't be allocated, the
processor sets `highlightRecovery = 0` for that frame and the output is the
plain output.

## Placement

Map resolution: scale = max(1, width / 960), so the map is 1/4 at 4K, 1/2 at
1080p and full size at 960 wide or less. Passes before the main kernel, in
order: coverage, prepare, jump flood (log2 steps), distance, max pyramid,
ring/glow, colour push-pull, slope push-pull, final map. The main kernel
applies the result as a gain factor (recovered / unguided curve), so guided
kernels keep their own curve and get the same relative lift. Strength below 1
scales the lift in log2 and blends the colour.

## CPU port match

`python3 -I tools/highlight-recovery/compare_metal_port.py`, both engines
(edr-4x, pq-1000), four scenes, maps at 1, 1/2 and 1/4 scale:

| | worst |
|---|---|
| luminance difference vs reference | 3.6e-06 stops |
| ΔE ITP vs reference | 1.9e-04 |
| peak map difference | 4.9e-07 stops |

Study numbers from the port equal the reference: light 0.1109, specular
0.0561, sun 0.0878, graphic 0.0534 stops at full-scale maps. At 1/4 maps
(4K) specular is 0.112 and light 0.127, so small speculars lose some of the
gain at 4K.

`test_metal_port.py` (7 tests) and the existing `test_hr.py` (8 tests) pass.

## Where the draft differs from the Python reference

- The engine linearises with `linearizeSignal`; the reference uses gamma 2.4.
- NV12 coverage reads raw luma, without the dequantize step.
- The never-darker floor uses the unclamped curve luminance.
- Perceptual-impact driver handling, the guided-kernel gain factor and the
  strength scaling are new; the reference has none of them.
- The step also runs in the Debug and Sampled kernels.
- `HDRReference` (CPU twin) does not mirror the step.
- No skip when a frame has no clipped pixels, and no temporal filtering of the
  map (flicker risk on real video).
- About 66 dispatches per frame at 4K (the design note guessed 25 to 35) and
  about 90 MB of Float32 textures per pool lease at 4K.
- Scratch textures are reused across passes and rely on Metal's hazard
  tracking.

## Mac checklist

1. **Build.** `swift build -c release`. The shader compiles at load through
   `HDRMetalLibraryLoader`; check that no stale `default.metallib` or named
   metallib hides the new kernels (if one does, the recovery pipelines come
   back nil and the feature silently stays off). Then `./RUN_MACOS_VERIFY.sh fast`.
2. **Tests.** `swift test --filter HighlightRecoveryTests`, then the full
   suite. Compare off-path output against the `highlight-recovery` branch
   for bit-identity on the existing fixtures.
3. **Cost.** `HDRBenchmark --width 3840 --height 2160 --highlight-recovery 1`
   and the same at 0, then 1920x1080. Record ms per frame and memory. If 4K
   is too slow, first options: skip frames with no clipped cells, half-float
   textures, fewer pull levels.
4. **GPU vs port.** Dump one frame's map and output from the GPU and compare
   with `metal_port.recover` on the same input; expect differences near the
   port's float32 noise, not structural ones.
5. **Real-pair highlight metric.** Run the design note's metric on the Tune
   pairs: colour error in clipped regions first, then the stop error, then
   the kill lines (no false brightening of subtitles or graphics, no darker
   pixels, no halos).
6. **Watch real clips** with lamps, sun and speculars, including motion, to
   judge flicker before any preset turns it on.

## Merge step 16 and the max-pool inside test (2026-12-15)

Branch `highlight-recovery-merge`, from `integration` (f6fd751, steps 1 to 15):

- `highlight-recovery-metal` merged with the step-16 resolution of
  `docs/merge-plan/step16-highlight-recovery-metal.patch` (the three
  resolved files hash as in the plan table); `highlight-temporal` merged on
  top (Python only: `hr_temporal.py`, `temporal_study.py`,
  `TEMPORAL_RESULTS.md`).
- **Max-pool inside test.** At 1/2 and 1/4 maps a specular smaller than a
  cell drops in and out of the map as it crosses the cell grid, the main
  cause of the moving-specular flicker in `TEMPORAL_RESULTS.md` (finding 4).
  The coverage pass now also keeps each cell's max c_all (`cellsB` is
  RG32Float), and a cell is inside when its mean c_all is above 0.5 **or**
  any of its pixels is fully clipped. At map scale 1 nothing changes. It is
  stateless and only runs when `highlightRecovery > 0`, so the off path and
  every preset (v10 included) are untouched. `SDR2HDR_HR_MAXPOOL=0` turns
  it off for A/B runs. `HighlightRecoveryDispatchParameters` gains
  `insideMaxPool` at offset 152 (stride 160). The expanded shader is now
  1,280,254 bytes, sha256 6277b967... (the plan's step-16 hash was taken
  before this change).
- The port mirrors it (`metal_port.recover(..., max_pool=True)`) and matches
  `hr_temporal.frame_stats(inside_pool='max')` to 3.6e-06 stops
  (`PORT_MATCH.md`).

Flicker of the port at 1/4 maps, motion-followed roughness of the error
(`temporal_study.py`, results in `port_flicker_results.json`):

| sequence | engine | off | mean test | max pool | peak flicker mean → max |
|---|---|---|---|---|---|
| moving speculars | pq-1000 | 0.0141 | 0.0232 (+65%) | 0.0196 (+39%) | 0.0270 → 0.0055 |
| moving speculars | edr-4x | 0.0135 | 0.0199 (+47%) | 0.0166 (+23%) | 0.0194 → 0.0033 |
| moving lights | pq-1000 | 0.0154 | 0.0210 (+36%) | 0.0209 (+36%) | 0.0042 → 0.0033 |
| static | pq-1000 | 0.0104 | 0.0108 | 0.0110 | 0.0010 → 0.0017 |

Accuracy on moving speculars also improves (0.202 → 0.175 stops, pq-1000).
What is left on moving speculars and lights is the per-pixel band of partly
clipped pixels changing from frame to frame; carrying the map statistics
across frames halves it in `TEMPORAL_RESULTS.md` but needs history textures
and a GPU scene-cut test, so it is not in this branch.

Real video: `HDRSample --source-study ... --on-recovery K` adds a recovery
panel; `tools/highlight-recovery/find_crops.py` picks crops where highlights
clip and move; `clip_flicker.py` measures the on/off roughness of the
highlight region following the picture's motion (`flicker_mc.MotionField`).
All of it runs from `tools/highlight-recovery/mac/run-mac.sh`: build, the
step-16 and full Swift tests, Python tests, v10 frames byte-identical to
integration with recovery off, the 4K benchmark at 0 / 1 / 1 without max
pool, real-video flicker with and without the max pool, and one off | on clip.

Cloud check on real frames (the port on 2048x1152 regions of the Caminandes
SDR clip with 1/4 maps, as at 4K; 30 to 40 frames each): snow at 11 s, on/off
roughness 1.018 with either inside test; sky at 35 s and the region at 46 s,
1.000 (recovery hardly acts there). Caminandes has no moving speculars, so it
cannot show the max pool's effect; a clip with sunlit water, chrome or night
lights (`FLICKER_VIDEOS=...`) is the real test.

### Mac run 2026-12-16 (413be26, Apple GPU, swift 6.4.4)

- Build ok; all Swift tests (349 counted) and the Python tests pass; shader check matches.
- `calibrated-v10-youtube` with recovery off: 25 frames byte-identical to integration on both crops.
- HDRBenchmark 3840x2160 GPU p50 (p95): recovery 0 3.36 ms (4.53); recovery 1 10.53 ms (11.92); max pool off
  10.54 ms (11.96); recovery 1 with a 480-wide map (`SDR2HDR_HR_MAP_CELLS=480`) 6.74 ms (8.04).
- Real video (Bosphorus709, two 1024x576 crops, 2 s, motion followed): on/off roughness 1.57 and 1.67 with the
  max pool, 1.56 and 1.66 without. The max pool's synthetic gain does not show on this video; recovery adds
  about 3.4-4.0 PQ codes of frame-to-frame roughness, and 41-48% of highlight pixels jump by more than 2 codes.
- Decision (2026-12-16, after watching the off | on clip, where on showed white patches on waves): recovery stays off in every preset and the branch is not merged into integration.
