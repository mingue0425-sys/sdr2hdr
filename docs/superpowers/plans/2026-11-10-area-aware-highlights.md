# Area-Aware Highlights Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Expand small bright lights fully while holding broad bright surfaces near SDR white, so converted video reads as HDR on a 2.0× EDR display.

**Architecture:** `HDRProcessor` builds a small "bright-area mask" texture from each input frame (four tiny compute passes) and the nine conversion kernels scale the tone curve's added expansion by it. One new setting, `HDRConfiguration.highlightAreaAwareness` (0 = today's output). `HDRReference` carries a CPU mirror used by the tests. HDRPlayer turns it on by default and gains an SDR-original key.

**Tech Stack:** Swift 5 / SwiftPM, Metal compute shaders, XCTest, AppKit.

**Spec:** `docs/superpowers/specs/2026-11-10-area-aware-highlights-design.md`

## Global Constraints

- Install and download nothing outside `/Volumes/game/sdr2hdr`. No download is needed for this plan.
- Before any build or test: `export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache`.
- Every `swift build|test|run` takes `--cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`. Below, `$SWIFTFLAGS` stands for those three flags.
- Search with `rg`, never `grep`.
- Never open, decode or hash Frozen/Virgin holdout media. Never enumerate `data_video` broadly. Tune/Validation only.
- Never commit a result file over 100 MB uncompressed (store as `.json.xz`).
- `highlightAreaAwareness == 0` must leave every kernel's output unchanged; every preset in `HDRPresetResolver.supportedPresetNames` keeps 0.
- Skin highlight protection and its ceilings (0.9 / 0.65) are not changed.
- Player UI strings are Korean. Code comments and docs are English.
- Commit messages end with `Co-Authored-By: Claude <noreply@anthropic.com>`.
- Screenshots: render offscreen or capture only the player window, never the full screen.

## Review Focus

1. **Frames smaller than the mask (height < 68 or width < 16, e.g. the 320×180 calibration proxy or a 16×16 test buffer).** Expected: no crash, mask clamps to the frame size. Test in Task 2.
2. **Several frames in flight at once (multi-flight, B/6/7 controlled comparison with two processors).** Expected: each frame uses its own mask; no cross-frame bleed. Test in Task 2.
3. **Resolution change mid-stream (new video, still image after video).** Expected: mask textures are reallocated with the output slot. Test in Task 2.
4. **Pressing Y, B, 6, 7 or changing a setting while the SDR original is shown.** Expected: the original view ends and the change applies to the converted picture; nothing is lost. Test in Task 4.
5. **Letterboxed or subtitled video (a broad bright caption box, black bars).** Expected: bars stay black, captions are treated as a broad surface only when large; no rim at the picture/bar border. Test in Task 1 (bars) and checked on the Task 6 sheets.

---

## Mask definition (shared by Tasks 1 and 2)

For a frame `W × H`, `a = highlightAreaAwareness`, `s = 0.68 − 0.20 × contrastStrength`:

- `maskH = min(68, H)`; `maskW = min(max(Int((Float(maskH) * Float(W) / Float(H)).rounded()), min(16, W)), 256)`.
- Brightness weight `b(y) = smoothstep(s + 0.25(1 − s), s + 0.60(1 − s), y)`, `y` = linear BT.709 luminance after the same decode the conversion uses.
- **Coverage** cell `(i, j)`: mean of `b` at the 16 pixels `x = min(Int((Float(i) + (Float(p) + 0.5) / 4) * Float(W) / Float(maskW)), W − 1)`, `p = 0…3`, and likewise `y` with `q`, `H`, `maskH`.
- **Mean**: 5×5 box mean, coordinates clamped to the mask edge.
- **Max**: 7×7 maximum, edge-clamped.
- **Tent**: 3×3 with weights `(1 2 1) ⊗ (1 2 1) / 16`, edge-clamped. This is the mask.
- Pixel `(x, y)` samples the mask bilinearly at `uv = ((x + 0.5) / W, (y + 0.5) / H)`, clamp to edge → `m`.
- `w = smoothstep(0.30, 0.70, m)`; `knee = s + 0.25(1 − s)`; `K = toneExpand(knee)`.
- If `yc > knee` (`yc` = the luminance the curve was evaluated at; the guided luminance on guided kernels): `reduced = K + (E − K) × (1 − a × 0.75 × w)`, `E = min(E, max(reduced, yc))`. Applied after the tone curve and gain guidance, before skin protection. (Revised in Task 1; see the spec. Wherever a later task says `1 + (off − 1) × 0.25` or `y + (expanded − y) × 0.25`, read `K + (off − K) × 0.25`. Reference helpers: `HDRReference.highlightAreaKnee(configuration:)`, `highlightAreaReduction(mask:configuration:)`.)

Constants live once in Swift as `HDRConfiguration.highlightArea…` statics and once in the shader as `kHighlightArea…` constants, with a comment on each naming its twin.

---

### Task 1: Setting and CPU reference

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (next to `skinHighlightProtection`: property, init parameter, `validated()` finite list and 0…1 range check)
- Modify: `Sources/HDRCore/HDRReference.swift`
- Test: `Tests/HDRCoreTests/AreaAwareHighlightTests.swift` (create)

**Interfaces:**
- Produces:
  - `HDRConfiguration.highlightAreaAwareness: Float` (default 0), init label `highlightAreaAwareness:` placed after `skinHighlightProtection:`.
  - Statics on `HDRConfiguration`: `highlightAreaMaskRows = 68`, `highlightAreaBrightLow: Float = 0.25`, `highlightAreaBrightHigh: Float = 0.60`, `highlightAreaBroadLow: Float = 0.30`, `highlightAreaBroadHigh: Float = 0.70`, `highlightAreaMaximumReduction: Float = 0.75`.
  - `HDRReference.highlightAreaMaskSize(width: Int, height: Int) -> (width: Int, height: Int)`
  - `HDRReference.highlightAreaBrightness(_ luminance: Float, configuration: HDRConfiguration) -> Float`
  - `HDRReference.highlightAreaMask(luminance: [Float], width: Int, height: Int, configuration: HDRConfiguration) -> [Float]` (row-major, `maskW × maskH`)
  - `HDRReference.sampleHighlightAreaMask(_ mask: [Float], maskWidth: Int, maskHeight: Int, x: Int, y: Int, width: Int, height: Int) -> Float`
  - `HDRReference.process(…, skinRegion: SIMD2<Float>? = nil, highlightArea: Float = 0)`: `highlightArea` is the sampled mask value `m`.

- [ ] **Step 1: Write the failing tests** in `AreaAwareHighlightTests.swift`. Helper `config(_ awareness: Float)` = `HDRConfiguration.calibratedV5` with `highlightAreaAwareness` set; helper `luminance(_:)` as in `SkinHighlightProtectionTests`.

```swift
func testPresetsLeaveItOff() {
    for name in HDRPresetResolver.supportedPresetNames {
        XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.highlightAreaAwareness, 0, name)
    }
    XCTAssertThrowsError(try config(1.5).validated())
}

func testMaskSizeClampsToSmallFrames() {
    XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 1920, height: 1080) == (121, 68))
    XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 320, height: 180) == (121, 68))
    XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 16, height: 16) == (16, 16))
    XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 8, height: 4) == (8, 4))
    XCTAssertTrue(HDRReference.highlightAreaMaskSize(width: 7680, height: 1080).width == 256)
}

func testZeroAwarenessOrZeroMaskChangesNothing() {
    for v: Float in [0.1, 0.5, 0.8, 1.0] {
        let s = SIMD3<Float>(repeating: v)
        let base = HDRReference.process(signalRGB: s, configuration: config(0))
        XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(0), highlightArea: 1), base)
        XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(1), highlightArea: 0), base)
    }
}

func testBroadWhiteKeepsAQuarterOfItsExpansion() {
    let white = SIMD3<Float>(repeating: 1)
    let off = luminance(HDRReference.process(signalRGB: white, configuration: config(0)))
    let on = luminance(HDRReference.process(signalRGB: white, configuration: config(1), highlightArea: 1))
    XCTAssertGreaterThan(off, 2, "the fixture must exercise expansion")
    XCTAssertEqual(on, 1 + (off - 1) * 0.25, accuracy: 0.02)   // chroma step is a no-op on neutral
    let half = luminance(HDRReference.process(signalRGB: white, configuration: config(0.5), highlightArea: 1))
    XCTAssertEqual(half, 1 + (off - 1) * 0.625, accuracy: 0.02)
}

func testMidtonesAndShadowsInsideABroadAreaAreUntouched() {
    for v: Float in [0.02, 0.2, 0.5] {
        let s = SIMD3<Float>(repeating: v)
        XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: config(1), highlightArea: 1),
                       HDRReference.process(signalRGB: s, configuration: config(0)))
    }
}

/// 480x270 linear-luminance plane, mid grey 0.18 with a white square of `side` pixels.
func testMaskSeparatesSpotsFromSurfacesWithoutARim() {
    func mask(side: Int) -> (values: [Float], centre: Float, edge: Float, far: Float) { /* build plane, call
        highlightAreaMask, sample at the square centre, at the pixel just inside its left border (same row),
        and at the frame corner */ }
    XCTAssertLessThan(mask(side: 3).centre, 0.05)            // ~1% of height: a specular
    let broad = mask(side: 135)                              // half the height
    XCTAssertGreaterThan(broad.centre, 0.95)
    XCTAssertEqual(broad.edge, broad.centre, accuracy: 0.02) // no rim
    XCTAssertLessThan(broad.far, 0.01)
    var previous: Float = 0                                   // monotonic in size
    for side in [3, 6, 12, 24, 48, 96, 135] {
        let m = mask(side: side).centre
        XCTAssertGreaterThanOrEqual(m, previous - 1e-6); previous = m
    }
}

/// Letterbox: white picture between black bars keeps the bars at exactly zero output.
func testBlackBarsNextToABroadWhiteAreaStayBlack() {
    XCTAssertEqual(HDRReference.process(signalRGB: .zero, configuration: config(1), highlightArea: 1),
                   HDRReference.process(signalRGB: .zero, configuration: config(0)))
}
```

If `calibratedV5` clamps white at its output headroom (so `off` is the clamp, not the curve value), raise `masteringHeadroom` in the helper until `HDRReference.toneExpand(1, …)` equals `off`; the 0.25 assertion is about the curve's expansion.

- [ ] **Step 2: Run and see them fail**

Run: `swift test $SWIFTFLAGS --filter AreaAwareHighlightTests`
Expected: compile errors for the missing members.

- [ ] **Step 3: Add the setting** to `HDRConfiguration` (property with a doc comment summarizing the spec's Mechanism section, init parameter, `validated()` entries mirroring `skinHighlightProtection`, the six statics).

- [ ] **Step 4: Implement the reference functions** in `HDRReference` exactly per "Mask definition". In `process`, insert the scale step between the `gain` computation and the skin block; skip it entirely when `highlightAreaAwareness == 0 || highlightArea == 0`.

- [ ] **Step 5: Run the new tests and the whole HDRCore suite**

Run: `swift test $SWIFTFLAGS --filter HDRCoreTests`
Expected: PASS, including every pre-existing test.

- [ ] **Step 6: Commit** — `feat(core): highlightAreaAwareness setting and its CPU reference`

---

### Task 2: GPU mask passes and kernel step

**Files:**
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal`
- Modify: `Sources/HDRCore/MetalContext.swift` (shader-parameter mirror struct near line 64; pipelines near lines 82–169)
- Modify: `Sources/HDRCore/HDRProcessor.swift` (output pool `Entry`, `makeShaderParameters` near line 1516, encoding near line 1262)
- Test: `Tests/HDRCoreTests/AreaAwareHighlightTests.swift`

**Interfaces:**
- Consumes: everything Task 1 produces.
- Produces (internal):
  - `SDRToHDRParameters.highlightAreaAwareness` (float, last field) and the same field last in the Swift mirror.
  - Kernels `highlightAreaCoverageNV12`, `highlightAreaCoverageP010`, `highlightAreaCoverageBGRA` (inputs at the same texture indices as the matching `estimate…TemporalLuminance` kernel, mask output at the next index, parameters at buffer 0), and `highlightAreaMean`, `highlightAreaMax`, `highlightAreaTent` (texture 0 in, texture 1 out).
  - Context pipelines `nv12AreaCoveragePipeline`, `p010AreaCoveragePipeline`, `bgraAreaCoveragePipeline`, `areaMeanPipeline`, `areaMaxPipeline`, `areaTentPipeline`, and `areaPlaceholderTexture` (1×1 `.r16Float`, value 0).
  - Mask texture argument on all nine conversion kernels: `texture2d<float, access::sample> areaMask` at `[[texture(3)]]` (NV12/P010) and `[[texture(2)]]` (BGRA).
  - `transformSignalRGB(signal, p, guidanceRatio, region, float area = 0.0f)`.
  - Output pool: `func areaMaskTextures(for leaseID: Int, width: Int, height: Int) throws -> (a: MTLTexture, b: MTLTexture)`; two `.r16Float` textures of the mask size, usage read+write, private storage, created lazily and stored on the pool `Entry` so they share the output slot's lifetime (same pattern as `temporalBuffer(for:)`).

- [ ] **Step 1: Write the failing GPU tests.** Add a helper that builds a BGRA `CVPixelBuffer` of a given size from a closure `(x, y) -> (b, g, r)`, runs one frame through a new `HDRProcessor`, and returns the output as `[SIMD4<Float>]` (reuse `readRGBA16FloatPixels`). Use `HDRConfiguration.natural` with `highlightStrength = 1`, `peakNits = 1_400`, `masteringHeadroom = 6.9`, `shadowProtection = 0` (the GPU fixture of `SkinHighlightProtectionTests`).

```swift
/// Grey 480x270 frame, one 135-px white square and one 3-px white dot far from it.
func testGPUHoldsBroadSurfaceAndKeepsSmallSpot() throws {
    // off = awareness 0, on = awareness 1
    // dot centre:      on == off within 1%
    // square centre:   on ≈ 1 + (off − 1) × 0.25 within 2%
    // square, pixel just inside the left border: equals square centre within 2%  (no rim)
    // grey pixel beside the square: on == off exactly
}

func testGPUMatchesCPUReferenceAcrossTheFrame() throws {
    // Same frame. Build the linear-luminance plane with HDRColorMath.inverseTransfer, compute the reference
    // mask, and for 200 pixels on a fixed stride compare GPU output to
    // HDRReference.process(signalRGB:, configuration:, highlightArea: sampled m),
    // accuracy max(|cpu| × 0.02, 4e-3) per channel.
}

func testGPUZeroAwarenessMatchesReferenceWithoutMask() throws {
    // awareness 0 on the same frame equals HDRReference.process(…, highlightArea: 0) within the existing
    // parity tolerance (1%, 2e-3), i.e. the pre-feature behaviour.
}

func testNV12AndP010UseTheSameMask() throws {
    // Uniform-white and uniform-grey 64x64 NV12 and P010 buffers (helpers exist in P010Tests /
    // ChromaReconstructionTests): white frame at awareness 1 → 1 + (off − 1) × 0.25 within 2%; grey unchanged.
}

func testTinyFramesAndResolutionChanges() throws {
    // One processor, awareness 1: process 8x4, then 16x16, then 480x270, then 16x16 again.
    // Every command buffer completes with status .completed and uniform-white frames give the 0.25 result.
}

func testFramesInFlightKeepTheirOwnMasks() throws {
    // One processor, awareness 1. Encode an all-white 480x270 frame and an all-grey-with-3px-dot frame on two
    // command buffers, commit both, then wait. The dot keeps full expansion; the white frame gets 0.25.
}
```

- [ ] **Step 2: Run and see them fail**

Run: `swift test $SWIFTFLAGS --filter AreaAwareHighlightTests`
Expected: FAIL (broad surface not attenuated).

- [ ] **Step 3: Shader.** Add the constants, `highlightAreaBrightness(float y, p)`, the six kernels per "Mask definition", and a `constexpr sampler` (linear, clamp_to_edge, normalized coordinates). Coverage kernels decode each point the way the matching `estimate…TemporalLuminance` kernel does (range, chroma, matrix, `linearizeSignal`). In `transformSignalRGB`, add the scale step after the guidance block and before the skin block, guarded by `p.highlightAreaAwareness > 0.0f && area > 0.0f`. In each of the nine kernels, sample the mask only inside `if (p.highlightAreaAwareness > 0.0f)` and pass it as `area`.

- [ ] **Step 4: Context and processor.** Create the pipelines and the placeholder. In `process`, when `configuration.highlightAreaAwareness > 0`: fetch the lease's mask textures (before the encoder is created, with the other fallible allocations), then on the shared encoder dispatch coverage → A, mean A → B, max B → A, tent A → B **before** the conversion dispatch, and bind B as the mask. Otherwise bind `areaPlaceholderTexture` and encode no mask pass. Set the new parameter in `makeShaderParameters`.

- [ ] **Step 5: Run the new tests, then the whole package**

Run: `swift test $SWIFTFLAGS --filter AreaAwareHighlightTests` then `swift test $SWIFTFLAGS`
Expected: PASS. Any pre-existing test that fails means the off path changed: fix that, do not relax the test.

- [ ] **Step 6: Benchmark flag.** In `Sources/HDRBenchmark/main.swift` add `--area-highlights <0…1>` next to `--gain-guidance`, set on the configuration, and print it in the summary line.

- [ ] **Step 7: Measure.**

Run, for `0` and `1`: `swift run -c release $SWIFTFLAGS HDRBenchmark --width 3840 --height 2160 --preset calibrated-v5 --area-highlights <v>` and the same at 1920×1080.
Expected: the per-frame GPU time with `1` is at most 0.5 ms above `0` at 4K. Record the four numbers for Task 6. If it is over, reduce cost in the mask passes (not by weakening the tests) and re-measure.

- [ ] **Step 8: Commit** — `feat(core): bright-area mask on the GPU; broad highlights expand less`

---

### Task 3: Calibration switch

**Files:**
- Modify: `Sources/HDRCalibration/V4Calibration.swift` (configuration struct near line 425; run metadata near line 1920)
- Modify: `Sources/HDRCalibration/V2Runner.swift` (engine, next to `configureDeclaredSource`)
- Modify: `Sources/HDRCalibrate/main.swift` (flag parsing near line 101, usage text near line 215)
- Test: `Tests/HDRCalibrationTests/CalibrationTests.swift`

**Interfaces:**
- Consumes: `HDRConfiguration.highlightAreaAwareness`.
- Produces:
  - `highlightAreaAwareness: Float?` on the V4 calibration configuration, documented like `levelNormalization`: `nil` is omitted from the encoding so historical objective hashes are unchanged.
  - Engine method `configureHighlightAreaAwareness(_ value: Float?)`; when set, every searched candidate's `HDRConfiguration` gets the value. Baselines (V2, shipping default) keep 0.
  - CLI: `HDRCalibrate v4-run … --highlight-area-awareness <0…1>`; values outside 0…1 are a usage error. The value is written to the run metadata beside `declaredSourceSDRTransferInterpretation`.

- [ ] **Step 1: Write failing tests**: (a) encoding the configuration with `highlightAreaAwareness == nil` yields the same objective hash as before (compare with a configuration that never set it); with `0.5` the hash differs; (b) CLI parsing accepts `0.5`, rejects `2` and a missing value.
- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter CalibrationTests` — expected FAIL (missing member).
- [ ] **Step 3: Implement** following the `levelNormalization` / `configureDeclaredSource` plumbing end to end.
- [ ] **Step 4: Run** `swift test $SWIFTFLAGS --filter HDRCalibrationTests` — expected PASS.
- [ ] **Step 5: Commit** — `feat(calibration): --highlight-area-awareness for policy comparison`

---

### Task 4: Player option, settings row, SDR-original key

**Files:**
- Modify: `Sources/HDRPlayer/PlayerOptions.swift` (enum beside `HDRSkinProtection`, option near line 92, usage near lines 146/156, parsing near line 255, `baseConfiguration()` near line 324)
- Modify: `Sources/HDRPlayer/PlayerControls.swift` (`PlayerSettingsPanel`: popup, callback, `show(…)`)
- Modify: `Sources/HDRPlayer/HDRPlayerApp.swift` (defaults key, apply function, menu item, `toggleSDROriginal`)
- Modify: `Sources/HDRPlayer/HDRMetalView.swift` (`keyDown`, key code 31 = O)
- Test: `Tests/HDRPlayerTests/PlayableInputConverterTests.swift`, `Tests/HDRPlayerTests/PlayerLogicTests.swift`

**Interfaces:**
- Consumes: `HDRConfiguration.highlightAreaAwareness`.
- Produces:
  - `public enum HDRAreaHighlights: String, CaseIterable, Sendable { case off, weak, on }` with `strength` 0 / 0.5 / 1 and `displayName` "끔" / "약하게" / "켬 (기본)".
  - `PlayerOptions.areaHighlights: HDRAreaHighlights = .on`; CLI `--area-highlights off|weak|on`.
  - `PlayerOptions.showsSDROriginal: Bool = false` (never persisted, no CLI flag).
  - `PlayerOptions.baseConfiguration()`: sets `highlightAreaAwareness = areaHighlights.strength`; when `showsSDROriginal` it instead returns the preset with `highlightStrength = 0`, `shadowProtection = 0`, `skinHighlightProtection = 0`, `highlightAreaAwareness = 0`, `gainGuidance = .off`, `sdrTransferInterpretation = .bt709InverseOETFSceneLinear`.
  - `HDRPlayerApplication.toggleSDROriginal(_:)` (`@objc`), `applyAreaHighlights(_:)`, defaults key `"HDRPlayerAreaHighlights"`.
  - Settings row label "넓은 밝은 면 억제"; menu item "SDR 원본 보기" with key equivalent `o`.

- [ ] **Step 1: Write failing tests.**

```swift
func testAreaHighlightsOption() throws {
    let d = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
    XCTAssertEqual(d.areaHighlights, .on)
    XCTAssertEqual(try d.baseConfiguration().highlightAreaAwareness, 1)
    XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "weak"])
        .baseConfiguration().highlightAreaAwareness, 0.5)
    XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "off"])
        .baseConfiguration().highlightAreaAwareness, 0)
    XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "max"]))
}

func testSDROriginalIsThePlainDecodedPicture() throws {
    var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
    let converted = try options.baseConfiguration()
    options.showsSDROriginal = true
    let original = try options.baseConfiguration()
    for v: Float in [0.0, 0.03, 0.2, 0.5, 0.9, 1.0] {
        let out = HDRReference.process(signalRGB: SIMD3(repeating: v), configuration: original)
        let linear = HDRColorMath.inverseTransfer(v, function: .bt709)
        XCTAssertEqual(out.y, linear, accuracy: 1e-4)        // neutral: BT.2020 == BT.709
        XCTAssertLessThanOrEqual(out.y, 1.0001)
    }
    options.showsSDROriginal = false
    XCTAssertEqual(try options.baseConfiguration(), converted) // restored exactly
}
```

- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter HDRPlayerTests` — expected FAIL (missing members).
- [ ] **Step 3: Implement the option, enum, parsing, usage text and `baseConfiguration()`.**
- [ ] **Step 4: Implement the settings row and `applyAreaHighlights`** mirroring `applySkinProtection` (persist under the new defaults key in document mode; read it at launch where `skinDefaultsKey` is read).
- [ ] **Step 5: Implement `toggleSDROriginal`.** It flips `options.showsSDROriginal`, calls `controller?.setBaseConfiguration(try options.baseConfiguration())`, and updates the window title with a "SDR 원본" marker while on. Read `PlaybackController.setBaseConfiguration` and `setSDRTransferInterpretation` first: if the controller re-applies its own stored transfer interpretation over the base configuration, also call `setSDRTransferInterpretation` (plain BT.709 when turning on, `options.sdrTransferInterpretation` when turning off). `toggleYouTubeDecode`, `applyPreset`, `applySkinProtection`, `applyAreaHighlights` and the B/6/7 key paths first set `showsSDROriginal = false` (and clear the title marker) before doing their work. Beep and do nothing while a controlled comparison is active, as `toggleABPreset` does.
- [ ] **Step 6: Add a test** for Review Focus 4 at the options level: starting with `showsSDROriginal = true`, applying each of the four setting changes through the same helper the app uses yields a configuration with `highlightStrength > 0` and the newly chosen value. If the app logic is not reachable from tests, extract the "leave original, then change" step into a small `PlayerOptions` mutating method and test that.
- [ ] **Step 7: Run** `swift test $SWIFTFLAGS --filter HDRPlayerTests` — expected PASS.
- [ ] **Step 8: Rebuild the app and check by hand.** `scripts/make-hdrplayer-app.sh`, open a Tune clip, press O twice, change the settings row. Capture only the player window if a screenshot is needed.
- [ ] **Step 9: Commit** — `feat(player): area-aware highlights on by default, O shows the SDR original`

---

### Task 5: Comparison sheets

**Files:**
- Create: `scripts/render-area-highlight-sheets.sh`
- Modify: `Sources/HDRSample/main.swift` only if it cannot already render one frame of a file with a given configuration to an image; check first with `rg -n "arguments|--" Sources/HDRSample/main.swift`.

**Interfaces:**
- Produces: `scripts/render-area-highlight-sheets.sh <video> <seconds>…` writing `.build/tmp/area-sheets/<name>_t<sec>.png`: left half awareness 0, right half awareness 1, both tone-mapped for a 2.0× display the way `Presentation.metal`'s `mapDirectEDR` does and encoded as an HDR-capable PNG or, failing that, as SDR with everything above 1.0 scaled by 0.5 (state which in the file name).

- [ ] **Step 1:** Write the script (bash, arrays for ffmpeg arguments; all temp files under `.build/tmp`).
- [ ] **Step 2:** Run it on three Tune clips chosen from `data_video/open-content-v2/manifest.json` by reading only that manifest: one K-Choreo or KBS stage clip (lights against a bright stage), one YouTube HLG landscape Tune clip (sky), one cinema clip (StEM3 Tune). Two timestamps each. Skip any entry whose split is not Tune.
- [ ] **Step 3:** Open the six sheets with the Read tool and check: lights and glints unchanged, broad sky/stage floor/white clothing lower, no rim at their borders, nothing darker than the SDR source.
- [ ] **Step 4:** If a sheet shows a defect, tune only the six constants (Swift statics and shader twins together), re-run Task 1–2 tests, and re-render. Record what changed and why.
- [ ] **Step 5: Commit** — `tools: side-by-side sheets for area-aware highlights`

---

### Task 6: Tune/Validation comparison and report

**Files:**
- Create: `docs/AREA_AWARE_HIGHLIGHTS_REPORT.md`
- Create: `results/open-content-v2/area-highlights/` (run outputs; any JSON over 100 MB stored as `.json.xz`)

- [ ] **Step 1:** Find the most recent round script under `scripts/` or `results/open-content-v2/round7/` and copy its `v4-run --stop-before-frozen` invocation (round 7, declared youtube-hlg-v2, shape-oetf). Run it twice into the new results directory: once unchanged, once with `--highlight-area-awareness 1`. Set `HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache`. Copy `dataset-v4-final.json` into each output directory first. Run in the background; expect roughly 12–30 minutes each. Do not hold both runs in one process.
- [ ] **Step 2:** From the two final reports extract, for the selected candidate of each run: family-balanced objective, per-family ratio to V2, and the pair guardrail top five.
- [ ] **Step 3:** Write the report: mechanism in five lines, constants as shipped, the benchmark numbers from Task 2, the comparison table, the six sheets (paths), which families moved by more than 2% and in which direction, known limits (spec's accepted side effect, no temporal filter). State plainly that no Frozen media was opened and that no preset was promoted.
- [ ] **Step 4:** Run the full suite once more: `swift test $SWIFTFLAGS`. Expected: PASS.
- [ ] **Step 5: Commit** — `results+docs: area-aware highlights on Tune/Validation`
- [ ] **Step 6:** Show the user the sheets and the table, in Korean, and ask whether the default stays on.
