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
