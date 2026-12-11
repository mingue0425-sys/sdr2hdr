# SDR luma deblocking Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An off-by-default NV12 luma deblock (`sdrDeblockStrength`) that turns VP9 block-staircase plateaus into smooth gradients before expansion, with the tools to judge it on the sky clips.

**Architecture:** A cell-statistics pass (8×8 mean/min/max) and four reduce passes build a small pyramid atlas (levels 8…128) in the frame's compute encoder. `nv12LumaSignal` chooses the largest flat level around the pixel and interpolates group means bilinearly. HDRSample renders off|on crops plus source luma for a Python metrics script and a 20 s HDR10 clip.

**Tech Stack:** Swift 6 package, Metal compute (`Sources/HDRCore/Shaders/SDRToHDR.metal`), XCTest, Python 3 + numpy, ffmpeg (libx265).

**Spec:** `docs/superpowers/specs/2026-12-12-sdr-luma-deblocking-design.md`

## Global Constraints

- `sdrDeblockStrength` 0…1, default 0. At 0, every output value is bit-identical to today on full and sampled kernels.
- NV12 only, luma only. P010 and BGRA are untouched. No player controls (HDRPlayer, PlayerOptions, settings) change.
- The filter runs on the decoded frame at its own resolution, before any scaling. The grid origin is the frame's top-left.
- Every `swift build`/`swift test` uses `--cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`, with `CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache TMPDIR=$PWD/.build/tmp/`.
- Search with `rg` only. Temp output goes under `.build/tmp`. Never enumerate `data_video`. Only the named media files are read.
- Run one long job at a time (calibration, `swift test`, clip render). Record `sysctl vm.swapusage` before each long run, and stop if swap grows by more than 200 MB.
- Code units: "code" means one 8-bit luma code (1/255 of the stored Y value).

## Review Focus

1. **Frame sizes not divisible by 8/128** (2160 rows; odd crops): partial cells and groups must use only real pixels, and border pixels must not read outside the atlas. Pinned by Task 3, `testDeblockOddSizeStaysInBoundsAndMatchesSampled`.
2. **Full-range NV12** (`420YpCbCr8BiPlanarFullRange`): code units are the same, so it must behave like video range. Pinned by Task 3, `testDeblockFullRangeMatchesVideoRangeCodes`.
3. **Dequantize and deblock both on:** a deblocked pixel skips dequantize, and an unusable pixel gets dequantize as today. Pinned by Task 3, `testDequantizeStillAppliesWhereDeblockDoesNotAct`.
4. **Pool reuse at a new size** (the player switches 1440p → 2160p): the atlas must be re-made when the size changes, never read stale. Pinned by Task 2, `testDeblockAtlasFollowsFrameSizeChange`.
5. **Level switch seams** inside a flat area: no added step larger than 0.25 code. Pinned by Task 3, `testDeblockStaircaseBecomesSmoothRamp` (max adjacent step), on the real sky frames in Task 6.

---

### Task 1: Configuration knobs and plumbing

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (stored properties near `sdrDequantizeStrength` ~l.843, init ~l.1050/1090, description list ~l.1405, validation ~l.1465)
- Modify: `Sources/HDRCore/MetalContext.swift:79-82` (`HDRShaderParameters`), `Sources/HDRCore/Shaders/SDRToHDR.metal:89-92` (`SDRToHDRParameters`), `Sources/HDRCore/HDRProcessor.swift:~1760` (parameter fill)
- Modify: `Sources/HDRCalibration/Models.swift:663-788`, `Sources/HDRCalibration/PresetStudy.swift:108-183`
- Modify: `Sources/HDRSample/main.swift:254-300`, `Sources/HDRSample/AreaSheet.swift:76-85`
- Test: `Tests/HDRCoreTests/DeblockTests.swift` (new), `Tests/HDRCalibrationTests/CalibrationTests.swift`

**Interfaces:**
- Produces: `HDRConfiguration.sdrDeblockStrength: Float` (0…1, default 0); `sdrDeblockMaxLevel: Int` (one of 0, 64, 128; default 128; 0 = block estimate); `sdrDeblockRangeCodes: Float` (0.5…2, default 1); `sdrDeblockClampCodes: Float` (0.25…2, default 1). Shader fields with the same names (`int sdrDeblockMaxLevel`), appended after `sdrDequantizeStrength`; the "must stay last" comments move to the new last field. `CalibrationParameters`/`PresetStudyShape` get optional `sdrDeblockStrength: Float?`, `sdrDeblockMaxLevel: Int?` (set only when non-default, like `sdrDequantizeStrength`). HDRSample: `--off-deblock K --on-deblock K --deblock-level N --deblock-range R --deblock-clamp C` (level/range/clamp apply to the "on" panel).

- [ ] **Step 1: Write failing tests** in `DeblockTests`: `testDeblockDefaultsAreOff` (every built-in preset has strength 0, level 128, range 1, clamp 1); `testDeblockValidationRejectsOutOfRange` (strength −0.1 and 1.1, level 32, range 0.4, clamp 3 each throw `HDRConfigurationError.valueOutOfRange`). In `CalibrationTests`: `testPresetStudyShapeRoundTripsDeblock` (a configuration with strength 0.5 and level 64 survives `PresetStudyShape(preset:)` → `parameters(...)` → `configuration()`; a default configuration produces nil fields).
- [ ] **Step 2: Run** `swift test --filter 'DeblockTests|PresetStudyShape'`. Expected: build failure on the missing members.
- [ ] **Step 3: Add the properties, validation, shader parameter fields, parameter fill, calibration plumbing and HDRSample flags.** The Swift and Metal struct layouts must match field for field. Nothing reads the new fields yet.
- [ ] **Step 4: Run** the Step 2 filter plus `ChromaReconstructionTests|P010Tests|PerceptualImpactTests|YouTubeV10PresetTests`. Expected: all pass (layout change is bit-neutral).
- [ ] **Step 5: Commit** `feat(core): sdrDeblock configuration knobs (no effect yet)`.

### Task 2: Cell statistics and pyramid atlas

**Files:**
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal` (new kernels after `nv12LumaSignal`), `Sources/HDRCore/MetalContext.swift` (pipelines), `Sources/HDRCore/HDRProcessor.swift` (output pool ~l.175-205; encoder ~l.1393-1440)
- Create: `Sources/HDRCore/DeblockProbe.swift` (internal, test support)
- Test: `Tests/HDRCoreTests/DeblockTests.swift`

**Interfaces:**
- Produces, in Metal:
  - `inline uint deblockLevelRow(uint level, uint cellRows)`: atlas row origin of level 8/16/32/64/128. Levels are stacked vertically: level 8 at row 0, each next level below the previous one's ceil(rows/2^k).
  - `kernel void sdrDeblockCellStats(texture2d<float, access::read> yTexture [[texture(0)]], texture2d<float, access::write> atlas [[texture(1)]], uint2 cell [[thread_position_in_grid]])`: writes float4(mean, min, max, pixelCount) in code units for the 8×8 cell, counting only pixels inside the frame.
  - `kernel void sdrDeblockReduce(texture2d<float, access::read_write> atlas [[texture(0)]], constant uint2& levels [[buffer(0)]], uint2 group [[thread_position_in_grid]])` with `levels = (fromLevel, cellRows)`: mean weighted by pixelCount, min of mins, max of maxes, summed counts. Run for 8→16, 16→32, 32→64, 64→128.
- Produces, in Swift: atlas texture `.rgba32Float`, `.private`, width ceil(W/8), height = sum of the five level heights. It is cached per lease and per (W, H) in the output pool beside `areaMaskTextures`, and re-made when the size changes. Pipelines `deblockCellStatsPipeline`, `deblockReducePipeline` are loaded with `try?` like the sampled pipelines; if they are missing, a strength above 0 throws a new `HDRProcessorError.deblockUnavailable`. The passes are encoded only when strength > 0, NV12 input, and before the main kernel (same encoder).
- Produces: `internal enum DeblockProbe { static func atlas(device: MTLDevice, pixelBuffer: CVPixelBuffer) throws -> [[SIMD4<Float>]] }`. It returns the five levels read back (shared copy), so tests can check statistics without the full pipeline.

- [ ] **Step 1: Write failing tests**:
  - `testDeblockCellStatsOnKnownPattern`: 64×32 NV12, Y = 100 in x<32 and 101 in x≥32. Level 8: cell (0,0) is (100, 100, 100, 64); cell (4,0) is (101, 101, 101, 64). Level 32, group (0,0) is mean 100; group (1,0) is 101. Level 64, group (0,0) is mean 100.5, min 100, max 101.
  - `testDeblockCellStatsCountsPartialCells`: 18×10 frame. The last column of cells has count 2×8, and the bottom-right cell has 2×2.
  - `testDeblockAtlasFollowsFrameSizeChange`: one `HDRProcessor` with strength 1 processes 64×32, then 128×64 (Y = 100 / 120). The second frame's level-8 means are all 120 and the atlas width is 16.
- [ ] **Step 2: Run** `swift test --filter DeblockTests`. Expected: failure (missing `DeblockProbe`).
- [ ] **Step 3: Implement** the kernels, pipelines, pool slot, encoding and `DeblockProbe`.
- [ ] **Step 4: Run** `swift test --filter DeblockTests`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(core): deblock cell statistics and pyramid atlas`.

### Task 3: Interpolation in nv12LumaSignal

**Files:**
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal` (`nv12LumaSignal` ~l.6576, the five NV12 kernels `sdrNV12ToHDR`, `…Guided`, `…Debug`, `…Sampled`, `…GuidedSampled`; new `kernel void sdrDeblockLumaProbe`), `Sources/HDRCore/HDRProcessor.swift` (bind the atlas, or `context.areaPlaceholderTexture`, at `texture(5)` for NV12), `Sources/HDRCore/DeblockProbe.swift`
- Modify: `HDRConfiguration.swift` doc comment of `sdrDeblockStrength` (GPU only; `HDRReference` does not mirror it; parity holds only at 0)
- Test: `Tests/HDRCoreTests/DeblockTests.swift`

**Interfaces:**
- Consumes: the Task 2 atlas and `deblockLevelRow`; the Task 1 parameters.
- Produces: `nv12LumaSignal(YTexture yTexture, texture2d<float, access::read> deblock, uint2 gid, constant SDRToHDRParameters& p)`. With strength 0 it runs the exact current code path (the first branch returns before touching `deblock`).
- Produces: `DeblockProbe.luma(device:pixelBuffer:configuration:) throws -> [Float]`: the stored luma in code units after deblock/dequantize, before `yOffset`/`yScale`, one value per pixel. It uses the probe kernel, which calls the same `nv12LumaSignal` body and returns `(stored)*255`.

Algorithm (all in code units; `R` = range, `C` = clamp):
```
own = level-8 cell of gid;  if own.max - own.min > R: not usable
top = maxLevel == 0 ? blockEstimate(gid) : maxLevel    // blockEstimate: 32 if level-32 group range == 0, else 16 if level-16 range == 0, else 8
for L in top, top/2, ..., 8:
    i0 = floor((gid + 0.5) / L - 0.5)   // the four surrounding groups i0, i0+1 (clamped to the level's grid)
    if max(max of 4) - min(min of 4) <= R: value = bilinear(means of 4, fractional position); usable; break
if usable: stored = mix(centre, clamp(value, centre - C, centre + C), strength)   // dequantize skipped
else: current dequantize path
```
Seams: when the chosen level differs from the one a neighbouring pixel would choose, the result may jump. The tests below cap any added step at 0.25 code. Blend the level-L result with the level-L/2 result near the edge of L's usable region if needed (left to the builder).

- [ ] **Step 1: Write failing tests** (all on `DeblockProbe.luma` unless stated):
  - `testDeblockStrengthZeroIsBitIdentical`: the staircase fixture below, processed through `HDRProcessor.process` with strength 0 and level/range/clamp set to 64/2/0.25, against all-default knobs. RGBA16F outputs are byte-equal, both full and with `sampledOutput` set. Today's values are pinned by the existing exact-reference tests (`ChromaReconstructionTests` scalar references, `P010Tests`), which must pass unchanged.
  - `testDeblockStaircaseBecomesSmoothRamp`: 512×256, true level g(y) = 100 + 4·y/256. Y in each aligned 32×32 block = round(mean of g over the block). With strength 1 at level 128: every column is non-decreasing (tolerance 1e-4); the largest |adjacent difference| in x or y is ≤ 0.25; the mean |out − g| is < 0.5 × that of the input. With level 0 (block estimate), the mean |out − g| is greater than with level 128.
  - `testDeblockLeavesRealEdgesAlone`: 64×64, Y = 100 for x<32, 103 for x≥32. The output equals the input exactly.
  - `testDeblockLeavesTextureAlone`: 64×64, Y = 100 + seeded uniform integer noise in [−2, 2]. Every |out − in| ≤ 0.1.
  - `testDeblockOddSizeStaysInBoundsAndMatchesSampled`: 202×138 staircase. It completes without a GPU error; at a 16×9 sampled grid, the sampled RGBA equals the full output at `sampledSourcePosition` (min(cell·size/grid, size−1)), bit-exact.
  - `testDeblockFullRangeMatchesVideoRangeCodes`: the same Y codes in video-range and full-range NV12 give equal probe values.
  - `testDequantizeStillAppliesWhereDeblockDoesNotAct`: the texture fixture with dequantize 1 and deblock 1 gives the same probe as dequantize 1 alone. The staircase fixture with both gives the same as deblock alone.
- [ ] **Step 2: Run** `swift test --filter DeblockTests`. Expected: the new tests fail.
- [ ] **Step 3: Implement** the algorithm, bindings and probe kernel.
- [ ] **Step 4: Run** `swift test --filter 'DeblockTests|ChromaReconstructionTests|P010Tests|PerceptualImpactTests|YouTubeV10PresetTests|AreaAware'` and the calibration filter `'V2|Metric|PresetStudy|Offline|Sparse|Evaluat'`. Expected: all pass. The known `BroadSurfaceHoldTests.testHoldOffMatchesPreChangeGolden` golden-file failure is out of scope.
- [ ] **Step 5: Commit** `feat(core): deblock interpolation between flat block means`.

### Task 4: HDRSample deblock study output and clip script

**Files:**
- Create: `Sources/HDRSample/DeblockStudy.swift`, `scripts/deblock-clip.sh`
- Modify: `Sources/HDRSample/main.swift` (dispatch and usage text)

**Interfaces:**
- Consumes: the Task 1 flags and the AVAssetReader frame loop pattern of `AreaSheet.swift:107-130`.
- Produces: `HDRSample --input V --deblock-study DIR --crop x,y,w,h [--from S] [--seconds N] [--preset NAME] [--off-deblock K] [--on-deblock K] [--deblock-level N] [--deblock-range R] [--deblock-clamp C]`. For each frame in [S, S+N) it processes the full decoded frame (no scaling) with the off and on configurations and writes:
  - `DIR/off.pq16` and `DIR/on.pq16`: the crop as raw little-endian UInt16 PQ codes (BT.2020 RGB, 0…65535), w×h×3 per frame, frames appended. PQ uses `HDRColorMath.pqEncode` on output nits (output × the configuration's reference white nits, as AreaSheet does).
  - `DIR/src.y8`: the crop's source Y codes, w×h bytes per frame.
  - `DIR/meta.json`: `{width, height, frames, fps, from, off: {...knobs}, on: {...knobs}, input}`.
- Produces: `scripts/deblock-clip.sh DIR OUT.mp4` puts off|on side by side (a 8-px black gap) and encodes with ffmpeg `-c:v libx265 -pix_fmt yuv420p10le -x265-params hdr10=1:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc -crf 12` at the meta fps, using bash arrays (zsh does not word-split).

- [ ] **Step 1: Implement** `DeblockStudy.swift` and the dispatch. The executable target has no unit tests, so Step 2 is the check.
- [ ] **Step 2: Verify** with `.build/release/HDRSample --input .build/tmp/quality/sky_sdr_t600.mp4 --deblock-study .build/tmp/deblock/smoke --crop 1400,300,960,540 --from 10 --seconds 1 --preset calibrated-v10-youtube --on-deblock 1`. Expected: off.pq16 and on.pq16 of 960·540·3·2·frames bytes, src.y8 of 960·540·frames bytes, meta.json frames == round(fps). Then `scripts/deblock-clip.sh .build/tmp/deblock/smoke .build/tmp/deblock/smoke.mp4`; `ffprobe` shows hevc, yuv420p10le, smpte2084, bt2020, width 1928.
- [ ] **Step 3: Commit** `feat(sample): deblock study output and HDR10 side-by-side clip`.

### Task 5: Metrics script

**Files:**
- Create: `scripts/deblock_metrics.py`, `scripts/test_deblock_metrics.py` (same style as `scripts/test_append_master_panel.py`)

**Interfaces:**
- Consumes: the Task 4 study directory.
- Produces: `python3 -I scripts/deblock_metrics.py DIR` prints and writes `DIR/metrics.json` with, for off and on:
  - `flat_residual`: std of (Y_pq − 49×49 box mean) inside the flat mask, where Y_pq is the BT.2020 luminance of the PQ-decoded output re-encoded to PQ. The flat mask comes from src.y8: pixels whose aligned 32×32 source group has max − min ≤ 1.
  - `grid_step_ratio` and `grid_steps`: the share of adjacent differences in Y_pq above a threshold, on lines x or y ≡ 0 (mod 16), divided by the same share off those lines, inside the flat mask. The threshold is 0.5 × the median of the non-zero |adjacent differences| of the **off** output inside the flat mask (off steps are one source code), and the same threshold is used for on.
  - `texture_residual`: flat_residual's measure inside the non-flat mask.
  - `temporal`: mean |Y_pq(t) − Y_pq(t−1)| inside the flat mask over all frames.
  - Summary: `texture_change` = on/off − 1, and `temporal_change` = on/off − 1.
- Functions: `flat_mask(src: np.ndarray) -> np.ndarray`, `flat_residual(y, mask) -> float`, `grid_step_ratio(y, mask, threshold, period=16) -> tuple[float, int]`, `temporal(frames, mask) -> float`.

- [ ] **Step 1: Write failing tests**:
  - `test_flat_mask_marks_constant_groups`: 64×64 src with one 32-group at range 3 → that group is False, the others True.
  - `test_grid_step_ratio_detects_block_staircase`: steps only at x ≡ 0 (mod 16) → ratio > 5. A smooth ramp → ratio ≈ 1 (0.5…2) and steps 0.
  - `test_temporal_zero_for_static`: identical frames → 0.0.
  - `test_flat_residual_lower_for_ramp_than_staircase`.
- [ ] **Step 2: Run** `python3 -I -m pytest scripts/test_deblock_metrics.py -q` (or `python3 -I scripts/test_deblock_metrics.py` if pytest is absent). Expected: fail.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** the tests (pass), then `python3 -I scripts/deblock_metrics.py .build/tmp/deblock/smoke`. Expected: a metrics.json with all fields. On the sunset crop, off grid_step_ratio > 3.
- [ ] **Step 5: Commit** `feat(scripts): deblock flat-area, grid-step, texture and temporal metrics`.

### Task 6: Evaluation run and report

**Files:**
- Modify: `Sources/HDRBenchmark/main.swift`: add `--deblock K` and `--deblock-level N` to the NV12 processing benchmark so `measuredGPUMilliseconds` reports the cost.
- Create: `docs/SDR_DEBLOCK_REPORT.md`

- [ ] **Step 1: Performance.** On a quiet machine (no ktran-lab OCR running; check `ps -Ao pcpu,comm -r | head`), run HDRBenchmark at 3840×2160 NV12, v10 preset, deblock 0 and 1 (levels 0, 64, 128). Expected: the added GPU p50 is ≤ 1.0 ms. If not, report it and stop before Step 3.
- [ ] **Step 2: Studies.** For each variant (level 0, 64, 128) × strength (0.5, 1) × clamp (0.5, 1), run `--deblock-study` with `--seconds 3` at 2, 10 and 18 s of `sky_sdr_t600.mp4` (sunset 1400,300,960,540; clouds 2700,250,960,540) and `sky_sdr_t60.mp4` (skyline 2360,40,960,540). Also run the three Tune stand-ins from the spec at their listed times and crops (5nlao6CYwNg 2400,100; Ozi4u1URmYY 1200,60; NGexPyAJgMA 300,150), and two Tune face/crowd windows the builder picks from the Tune manifest. Then `deblock_metrics.py` on each. Expected: a table of flat_residual, grid_step_ratio, texture_change and temporal_change per variant.
- [ ] **Step 3: Pick a variant** by the spec's rule: the lowest flat residual and grid-step ratio among those with texture_change ≤ 1% (face/crowd windows) and temporal_change ≤ 5%.
- [ ] **Step 4: Clips.** For the chosen variant and level 0 for comparison, run `--seconds 20` from 0 on the sunset and skyline crops, then `scripts/deblock-clip.sh`. The outputs go to `.build/tmp/deblock/clips/` for the owner's playback.
- [ ] **Step 5: Auxiliary Tune check (proxy, no-brightness-leak).** Write `.build/tmp/quality/deblock.json` (selected.json plus the chosen deblock knobs), then run `CANDS=... .build/tmp/run-tune.sh` with sparse render. Expected: Tune mean within 1e-4 of 0.05314, with per-window better/worse counts. Also record the peak memory footprint (the run log's `peak memory footprint`) against the 2.13 GB of the last sparse run.
- [ ] **Step 6: Report** in `docs/SDR_DEBLOCK_REPORT.md`: the table, the chosen variant, timings, the Tune check, the clip paths, and the 40× sheets (area sheet `--off-deblock 0 --on-deblock K` plus `enhance.py`). Commit `docs: SDR deblock evaluation report`.
