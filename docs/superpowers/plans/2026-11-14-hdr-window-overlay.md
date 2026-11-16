# HDRWindow Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A menu bar app, `HDRWindow.app`, that shows one other app's window HDR-expanded through the engine, in a click-through overlay, with broad white surfaces kept at SDR and settings shared with HDRPlayer.

**Architecture:** Two measurement gates come first (a CPU table of where the engine brightens surfaces beyond SDR, and a throwaway screen-capture probe). Then the engine gains `HDRConfiguration.sdrMidtoneAnchor` (a per-frame output scale that puts mid grey at SDR, folded into the existing output level) and `HDRConfiguration.broadSurfaceSDR` (a second, display-referred mask and a per-pixel hold to SDR luminance), both off in every preset. Testable overlay logic goes into `HDRPlayerKit` (`Sources/HDRPlayer/WindowOverlay/`). A new executable target `HDRWindow` wires ScreenCaptureKit, the engine and an EDR overlay window. HDRPlayer only gains an observer on its four shared keys.

**Tech Stack:** Swift 6 tools / SwiftPM, Metal compute and render, ScreenCaptureKit (macOS 15+ for `captureDynamicRange`), AppKit, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-14-hdr-window-overlay-design.md`

## Global Constraints

- Work only inside `/Volumes/game/sdr2hdr`; temporary and probe files under `.build/tmp/`. Install and download nothing.
- The only writes outside the folder are the ones the design requires: HDRWindow and HDRPlayer reading and writing the `local.sdr2hdr.HDRPlayer` defaults domain, HDRWindow its own domain (`local.sdr2hdr.HDRWindow`), and `lsregister` for the built apps. Tests never write to real defaults (they use an in-memory store).
- Before any build or test: `export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache`. Every `swift build|test|run` takes `--cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`; below `$SWIFTFLAGS` stands for those three flags.
- Search with `rg`, never `grep`.
- **No commits.** The user commits only on request; each task ends with a test checkpoint instead of a commit.
- Never open, decode or hash Frozen/Virgin holdout media; never enumerate `data_video` broadly.
- `broadSurfaceSDR == 0` and `sdrMidtoneAnchor == false` leave every kernel's output bit-identical; every preset in `HDRPresetResolver.supportedPresetNames` keeps both off; the player never sets them.
- Existing suites keep passing: HDRCoreTests 195, HDRPlayerTests 151, HDRCalibrationTests 238 (plus the tests this plan adds).
- Shared keys (domain `local.sdr2hdr.HDRPlayer`): `HDRPlayerPreset`, `HDRPlayerSDRTransfer`, `HDRPlayerSkinProtection`, `HDRPlayerAreaHighlights`. HDRWindow's own key: `HDRWindowBroadSurfaceSDR`.
- Browser bundle IDs: `com.apple.Safari`, `com.apple.SafariTechnologyPreview`, `com.google.Chrome`, `company.thebrowser.Browser`, `org.mozilla.firefox`, `com.microsoft.edgemac`, `com.brave.Browser`, `com.naver.Whale`. Outside them the decode is `bt709InverseOETFSceneLinear`, never written back.
- UI strings are Korean (menu items as in the spec); code comments and docs are English.
- After changing player code, rebuild `HDRPlayer.app` with `scripts/make-hdrplayer-app.sh`.
- Screen captures: only the target or test window region, never the whole screen saved to disk.

## Review Focus

1. **A window resized or moved while frames are in flight.** Expected: the overlay never shows a frame whose size differs from the settled rectangle (no stretched or offset picture). Test `testFrameOfOtherSizeIsRejected` in Task 6.
2. **A window partly off the display (dragged past an edge) or straddling two displays.** Expected: the capture and overlay cover only the visible part on the display holding most of the window, with no crash on an empty intersection. Tests in Task 6.
3. **Unknown or stale shared values** (a preset name an older or newer HDRPlayer wrote, garbage strings, keys missing). Expected: HDRWindow falls back to the player's defaults per key and never writes the fallback back. Test `testUnknownStoredValuesFallBackWithoutWriting` in Task 8.
4. **Switching the target between a browser and another app while the shared preset is a YouTube one (v6/v7).** Expected: outside browsers the configuration resolves to v5 with the plain decode, back in a browser to v7 with the YouTube decode, and the shared keys are never touched. Test `testDecodeFollowsTargetWithoutWriting` in Task 8.
5. **HDRPlayer and HDRWindow changing settings at the same time (echo loops).** Expected: a change applied from outside is not written back and does not trigger another change; equal values are a no-op. Test `testOutsideChangeAppliesOnceWithoutWriteBack` in Task 10.

---

## Definitions shared by Tasks 1, 3 and 4

- `S(signal)`: SDR luminance on this Mac, `dot(HDRColorMath.inverseTransfer(signal_c, function: .sRGB) for c in RGB, bt709Luminance)`, signal clamped to 0…1, SDR white = 1.0.
- Midtone scale `g` (when `sdrMidtoneAnchor`): `g = min(S(128/255) / E₁₂₈, 1)`, `E₁₂₈` = BT.2020 luminance of `HDRReference.process` on neutral code 128 with the configuration with both new settings off and the frame's transfer function, temporal adaptation and scene statistics (`nil` when not valid). It multiplies the output level: `outputLevel = effectiveOutputLevel(for: decode) × g`, everywhere the level is used (gain, `expandedLuminance`, the saturation compensation's division, the output ceiling).
- `E`: the engine's luminance after output level (including `g`) and skin protection (the value `expandedLuminance` holds at that point in `HDRReference.process` / `transformSignalRGB`), in EDR units.
- Hold: `w = broadSurfaceSDR × smoothstep(0.30, 0.70, broadMask)`; `E' = E − w × max(E − S, 0)`; `gain *= E' / E` (skip when `E == 0`).
- Broad mask: the area-aware mask's size and chain (68 rows; 4×4 points per cell; 5×5 mean; 7×7 max; 3×3 tent) with per-point brightness `smoothstep(broadSurfaceBrightLow, broadSurfaceBrightHigh, S)`. Constants `HDRConfiguration.broadSurfaceBrightLow = 0.15` and `broadSurfaceBrightHigh = 0.60` (set by Task 1, table v2).
- Criterion-4 window layout, for a `W × H` window (`u = H / 1664`), codes are neutral:
  - background code 30;
  - white page: `x < W/2`, all rows, code 255; inside it a dark text block `x ∈ [600u, 610u)`, `y ∈ [800u, 810u)`, code 30;
  - grey panel: `x ≥ W/2`, `y < 700u`, code 242;
  - spot: `x ∈ [2000u, 2040u)`, `y ∈ [1300u, 1340u)`, code 255;
  - thin bar: `x ≥ W/2`, `y ∈ [1000u, 1033u)`, code 255 (2% of the height; expected to expand).
  Implemented once as `func criterion4Code(x: Int, y: Int, width: Int, height: Int) -> UInt8`, duplicated in the two test targets that need it (HDRCoreTests, and the HDRWindow self-test in Task 12) with a comment naming the other copy.

---

### Task 1: Hold table (spec step 0.4) — gate

**Files:**
- Modify: `Sources/HDRSample/main.swift` (new `--hold-table <out.json>` mode)
- Create: `Sources/HDRSample/HoldScenes.swift`
- Create: `dataset/analysis/broad-surface-hold-table-v1.json` (output)

**Interfaces:**
- Produces: the table file, and the value of `broadSurfaceBrightLow` used from Task 3 on.

- [ ] **Step 1: Add `--hold-table <path>` to HDRSample**

For each case (`calibrated-v5`, `bt709InverseOETFSceneLinear`), (`calibrated-v6-youtube`, `youtubeHLGDerivedInverseLuminanceGain`), (`calibrated-v7-youtube`, `youtubeHLGDerivedInverseLuminanceGain`): build the configuration with `PlayerOptions` (`preset`, `sdrTransferInterpretation`, other fields default) → `baseConfiguration()`.

All three presets use `toneCurveRevision = .sceneRelativeV4`, so `E` depends on the scene statistics the processor estimates. Tabulate each case under three scenes, each given as `HDRSceneStatistics(samples:)` of the scene's decoded linear luminance (decode the scene's codes with the case's decode, as `HDRReference.process` does) and `temporalAdaptation: 1` (steady state):
- `whitePage`: a uniform code-255 frame;
- `criterion4`: the criterion-4 layout at 2560×1664 (sample every 16th pixel in both directions);
- `darkVideo`: code 30 everywhere with the 40×40 spot (a dark scene with one highlight).

Helper `func holdSceneStatistics(_ scene: HoldScene, configuration: HDRConfiguration) -> HDRSceneStatistics` lives in `Sources/HDRSample/HoldScenes.swift` with `enum HoldScene: String, CaseIterable { case whitePage, criterion4, darkVideo }` and the criterion-4 code function; Task 3's tests repeat the same three scenes (copy, with a comment naming this file).

For codes 0…255: `E` = BT.2020 luminance of `HDRReference.process(signalRGB: SIMD3(repeating: code/255), configuration:, transferFunction: .bt709, temporalAdaptation: 1, sceneStatistics:)` (rgb only, EDR mode), `S` as defined above. Write JSON:

```json
{"version": 1, "generatedBy": "HDRSample --hold-table",
 "cases": [{"preset": "...", "decode": "<cliName>", "scene": "whitePage",
            "rows": [{"code": 0, "E": 0.0, "S": 0.0}],
            "c0": 0, "codesAboveSDRBelowC0": []}]}
```

`c0` = the smallest code `c` such that `E(k) > S(k)` for every `k ≥ c` (256 if none). `codesAboveSDRBelowC0` lists codes `< c0` with `E > S`.

- [ ] **Step 2: Run it**

Run: `swift run $SWIFTFLAGS HDRSample --hold-table dataset/analysis/broad-surface-hold-table-v1.json`
Expected: the file exists with nine entries (three presets × three scenes) and 256 rows each.

- [ ] **Step 3: Decide (gate)**

- If `c0 ≥ 190` in all nine entries: set `broadSurfaceBrightLow = floor(100 × min over cases of S(c0)) / 100` if that is below 0.55, else keep 0.55. Set `broadSurfaceBrightHigh = max(0.75, broadSurfaceBrightLow + 0.20)`. Record both in the plan's Task 3 Step 3 before starting it.
- Otherwise: **stop**, and report the nine `c0` values and the E/S rows from 150 to 255 to the user. The user decides before Task 2.

**Outcome (2026-11-14):** stopped (`c0` = 1 for v5, 12 for v6/v7). The user chose the midtone scale ("1 ㄱㄱ"). Spec updated (engine section item 0, step 0.4 result).

- [x] **Step 4: Anchored table (second pass).** `HDRSample --hold-table-anchored <out.json> [--bright-low L] [--bright-high H]`: per case and scene, `g` from that scene's statistics, `gE`, and the held luminance of a fully covered uniform surface with the composed weight `smoothstep(0.30, 0.70, smoothstep(L, H, S))`; reports codes where it decreases and the smallest step where the hold acts. Swept L in {0.10 ... 0.30}, H in {0.50 ... 0.75}: order kept for 0.15/0.60 in all nine entries (smallest step 0.0027 at code 168, v5 criterion4); 0.25/0.75 and every L = 0.30 break it for v5. Written to `dataset/analysis/broad-surface-hold-table-v2.json` with 0.15/0.60.

---

### Task 2: Screen-capture probe (spec steps 0.1–0.3, window-read cost, settings KVO) — gate, throwaway

**Files (all throwaway, not in the package):**
- Create: `.build/tmp/hdrwindow-probe/Package.swift`, `.build/tmp/hdrwindow-probe/Sources/Probe/main.swift`, `.build/tmp/hdrwindow-probe/make-app.sh` (assembles and ad hoc signs `HDRWindowProbe.app` in the same folder, bundle ID `local.sdr2hdr.HDRWindowProbe`, `LSUIElement`)
- Output: `.build/tmp/hdrwindow-probe/results.json`; if 0.3 yields a curve, `dataset/analysis/hdrwindow-capture-inverse-v1.json`

**Interfaces:**
- Produces: four decisions used by Tasks 9 and 11: exclusion method (`filter`, `sharingType`, or both), capture pixel format and whether values are linear or encoded, the code relationship (`equal`, `table`, or `inconsistent`), and whether cross-process KVO works.

- [ ] **Step 1: Write the probe** with these subcommands, each appending a section to `results.json`:
  - `exclusion`: opens a 200×200 pure red borderless window; captures its display region twice through `SCStream` (`SCContentFilter(display:excludingWindows: [thatSCWindow])`, then with `NSWindow.sharingType = .none` and no exclusion). Records `redVisible` for each.
  - `format`: shows a 300×300 `CAMetalLayer` patch at EDR value 2.0 (`wantsExtendedDynamicRangeContent`, `rgba16Float`, extended linear sRGB colour space) and captures with `captureDynamicRange = .hdrLocalDisplay`. Records `CVPixelBufferGetPixelFormatType`, colour attachments, and the max channel value in the patch.
  - `ramp`: writes `ramp.mp4` (1280×720, H.264, BT.709 primaries/transfer/matrix tags, video range, 256 vertical bars 5 px wide, bar `i` at luma code `16 + round(i × 219 / 255)`, neutral chroma, 2 s). Then, with the window ID of a window the user names (QuickTime or Safari showing the paused ramp), captures it **in the same configuration `RegionCapture` will use** (`captureDynamicRange = .hdrLocalDisplay` and the pixel format `format` found), converts each bar-centre value to an 8-bit code the way the conversion kernel will (sRGB OETF if the values are linear), and records it against the expected full-range code `round((Y − 16) × 255 / 219)`. It also records the raw captured value of bar 255 (SDR white) and bar 128 (mid grey). If white does not read 1.0 within 1% in linear terms, the conversion needs a white scale and the presence threshold 1.02 is relative to it: record `whiteLevel`.
  - `windowcost`: 1,000 calls of `CGWindowListCreateDescriptionFromArray` for one window ID; records median and p99 in ms.
  - `kvo`: observes `HDRPlayerPreset` on `UserDefaults(suiteName: "local.sdr2hdr.HDRPlayer")`; reads the current value, waits for the user to run `defaults write local.sdr2hdr.HDRPlayer HDRPlayerPreset calibrated-v5` (or another valid name), records whether the observer fired within 2 s, then writes the original value back (or removes the key if it was absent).

- [ ] **Step 2: Build and ask the user for the screen steps**

Run: `bash .build/tmp/hdrwindow-probe/make-app.sh`. Then ask the user, in Korean, to: grant Screen Recording to `HDRWindowProbe.app` (System Settings → 개인정보 보호 및 보안 → 화면 기록); open `ramp.mp4` in QuickTime and in Safari (`file://` URL), pause each; run the `kvo` step's `defaults write` when prompted. Run each subcommand with `open .build/tmp/hdrwindow-probe/HDRWindowProbe.app --args <subcommand> [windowID]`.

- [ ] **Step 3: Decide (gate)**
  - Exclusion: use `filter` if it keeps red out; else `sharingType`; if neither, stop and report.
  - Format: record the pixel format and whether the values are linear (patch ≈ 2.0) or encoded; Task 9's kernel takes `sourceIsLinear` and `whiteLevel` (1.0 unless the ramp's white read otherwise) from this.
  - Codes, per app: max |captured − expected| ≤ 2 for all bars → `equal`. Otherwise if QuickTime and Safari differ by ≤ 2 at every bar → `table`: write `dataset/analysis/hdrwindow-capture-inverse-v1.json` (`{"version":1,"captureToFile":[256 ints]}`, monotonic, from linear interpolation of the bar means). Otherwise → **stop**, report to the user (spec: the YouTube decode would be off in browsers).
  - Window cost: if median > 2 ms, report to the user before continuing.
  - KVO: if it did not fire, Task 8's real store polls the four keys once per second instead (`UserDefaults` read on a timer); record which.
  - Report all five outcomes to the user in Korean before Task 3.

**Outcome (2026-11-14):** exclusion → `sharingType` (both work). Format → `RGhA` + `extendedLinearSRGB`, `sourceIsLinear = true`; captured values are EDR values with SDR white = 1.0 (corrected after the first self-test run; an earlier reading took SDR white to be 1/H), so the conversion takes `whiteScale` = 1. Codes → inconsistent (Safari vs QuickTime 6.5 codes); the user chose no table ("1"): BT.709 tag, codes as captured. Window cost median 0.097 ms. KVO works across processes. Spec step 0.3 result records all of it.

---

### Task 3: Engine hold, CPU reference

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (field near `highlightAreaAwareness` ~line 773; init parameter ~911; `validated()` ~1182 and the range check ~1233; static constants near `highlightAreaMaskRows` ~859)
- Modify: `Sources/HDRCore/HDRReference.swift` (`process` ~66; mask helpers ~173–270)
- Create: `Tests/HDRCoreTests/BroadSurfaceHoldTests.swift`

**Interfaces:**
- Produces:
  - `HDRConfiguration.broadSurfaceSDR: Float` (0…1, default 0; init parameter `broadSurfaceSDR: Float = 0`)
  - `HDRConfiguration.sdrMidtoneAnchor: Bool` (default false; init parameter `sdrMidtoneAnchor: Bool = false`)
  - `HDRReference.sdrMidtoneScale(configuration: HDRConfiguration, transferFunction: HDRTransferFunction, inputPrimaries: HDRInputPrimaries = .bt709, temporalAdaptation: Float, sceneStatistics: HDRSceneStatistics?) -> Float` (1 when the anchor is off; otherwise `g` as defined above)
  - `static let HDRConfiguration.broadSurfaceBrightLow: Float`, `broadSurfaceBrightHigh: Float`
  - `HDRReference.sdrDisplayLuminance(_ signal: SIMD3<Float>) -> Float`
  - `HDRReference.broadSurfaceBrightness(_ displayLuminance: Float) -> Float`
  - `HDRReference.broadSurfaceMask(displayLuminance: [Float], width: Int, height: Int) -> [Float]` (same size as `highlightAreaMaskSize`; sample with `sampleHighlightAreaMask`)
  - `HDRReference.process(…, highlightArea: Float = 0, broadSurface: Float = 0)` (new trailing parameter: the sampled broad-mask value)

- [ ] **Step 1: Record the pre-change GPU golden** (before touching any engine file)

Add to `BroadSurfaceHoldTests.swift` a test `testHoldOffMatchesPreChangeGolden` that renders three fixed inputs through `HDRProcessor` with `HDRConfiguration.calibratedV5` (EDR): the BGRA 480×270 frame from `AreaAwareHighlightTests.frameCode` (copy the function), a 64×64 NV12 white frame and a 64×64 P010 grey frame (copy `makeUniformYUV`), and also a v7 + YouTube-decode BGRA render of the same 480×270 frame. When the environment variable `HDR_BROAD_GOLDEN_WRITE=1` is set it writes each output's raw `Float16` bytes to `.build/tmp/broad-surface-golden/<name>.bin`; otherwise it reads them and asserts byte equality, and fails (not skips) if a file is missing.

Run: `HDR_BROAD_GOLDEN_WRITE=1 swift test $SWIFTFLAGS --filter HDRCoreTests.BroadSurfaceHoldTests/testHoldOffMatchesPreChangeGolden`, then the same command without the variable.
Expected: PASS both times and four files in `.build/tmp/broad-surface-golden/` (the second run proves the output is deterministic before any change; if it fails, stop and report). The test is removed in Task 13, since it depends on files under `.build/tmp`.

- [ ] **Step 2: Write the failing CPU tests**

Helper: `func resolved(_ preset: String, _ decode: HDRSDRTransferInterpretation, hold: Float) -> HDRConfiguration` = `HDRPresetResolver.configuration(for:decode:)` with `outputMode = .edr`, `sdrTransferInterpretation = decode`, `broadSurfaceSDR = hold`. Cases: (`calibrated-v5`, `.bt709InverseOETFSceneLinear`), (`calibrated-v6-youtube`, `.youtubeHLGDerivedInverseLuminanceGain`), (`calibrated-v7-youtube`, same). `lum(code, config, mask, scene)` = BT.2020 luminance of `process(signalRGB: code/255 neutral, configuration:, transferFunction: .bt709, temporalAdaptation: 1, sceneStatistics: holdSceneStatistics(scene, configuration:), broadSurface: mask)`, with the three scenes copied from Task 1's `HoldScenes.swift`. Every test below runs for every case × scene unless it names one; `testCriterion4Frame` uses the `criterion4` scene.

```swift
func testPresetsLeaveItOffAndRangeIsChecked() {
    for name in HDRPresetResolver.supportedPresetNames {
        XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.broadSurfaceSDR, 0, name)
    }
    var c = HDRConfiguration.calibratedV5
    c.broadSurfaceSDR = 1.01; XCTAssertThrowsError(try c.validated())
    c.broadSurfaceSDR = -0.01; XCTAssertThrowsError(try c.validated())
    c.broadSurfaceSDR = 1; XCTAssertNoThrow(try c.validated())
}
func testZeroHoldOrZeroMaskChangesNothing()      // every case, codes 0...255 step 5: hold 0 & mask 1, and hold 1 & mask 0, equal to the call without broadSurface
func testBroadWhiteAndGreyComeOutAtSDR()         // hold 1, mask 1: lum(255) within 2% of 1.0; lum(242) within 2% of S(242); lum(242) < lum(255)
func testDarkPixelsInsideASurfaceAreUntouched()  // hold 1, mask 1: codes 0, 20, 30 equal to mask 0
func testNeverBelowSDRAndMonotonicForFixedMask() // masks 0.3, 0.5, 1: over codes 0...255, lum non-decreasing; lum >= min(E, S) - 1e-5
func testUniformSurfacesKeepOrder()              // codes 0...255 step 5, uniform 64x64 frame, mask from broadSurfaceMask: lum non-decreasing in code, every case
func testCriterion4Frame()                       // 2560x1664 criterion4Code frame, anchor on, hold 1, every case (below)
func testAnchorOffChangesNothing()               // anchor false: sdrMidtoneScale == 1 and process output equal to before for codes 0...255 step 5, every case
func testAnchorPutsMidGreyAtSDR()                // anchor on, hold 0, mask 0: lum(128) within 2% of S(128), every case x scene; g <= 1
func testAnchorKeepsSkinCeilingOnScreen()        // anchor on: a skin-tone highlight's luminance with skinHighlightProtection 1 stays <= skinHighlightCeiling(for: decode) + 1e-4, v5 and v7
```

Unless a test says otherwise, the hold tests above run with the anchor on (HDRWindow's configuration); `testZeroHoldOrZeroMaskChangesNothing` runs with it both off and on.

`testCriterion4Frame` builds the display-luminance plane, the mask, and checks at pixel centres: white page `(640, 400)` within 2% of 1.0; grey panel `(1920, 350)` within 2% of `S(242)`; spot `(2020, 1320)` ≥ 1.5; dark block `(605, 805)` equal to hold 0; thin bar `(1920, 1016)` > 1.2 (documents the size floor). Only those pixels and the mask are evaluated, not the whole frame.

Run: `swift test $SWIFTFLAGS --filter HDRCoreTests.BroadSurfaceHoldTests`
Expected: compile failure (`broadSurfaceSDR` not defined).

- [ ] **Step 3: Implement** the fields (`sdrMidtoneAnchor` is a Bool, no range check), `sdrMidtoneScale`, `g` folded into `outputLevel` in `process` (computed from its own `temporalAdaptation` and `sceneStatistics`), the `broadSurfaceSDR` validation (`"broadSurfaceSDR"` in the finite list, range check `(0...1)` with `HDRConfigurationError.valueOutOfRange("broadSurfaceSDR (0...1)")`), the constants (0.15 / 0.60), and the four `HDRReference` functions. In `process`, apply the hold right after the skin-protection block and before `var expanded = linear * gain`, with `S = sdrDisplayLuminance(signal)` (the clamped signal). `broadSurfaceMask` shares the coverage/mean/max/tent chain with `highlightAreaMask` through a private helper that takes the per-point brightness; `highlightAreaMask`'s output must not change.

- [ ] **Step 4: Run tests**

Run: `swift test $SWIFTFLAGS --filter HDRCoreTests.BroadSurfaceHoldTests` then `swift test $SWIFTFLAGS --filter HDRCoreTests`
Expected: all pass (the golden test still passes: the GPU is unchanged so far). If `testUniformSurfacesKeepOrder` fails for any case, stop and report the failing codes to the user; the brightness window must move, which is a spec decision.

---

### Task 4: Engine hold, GPU

**Files:**
- Modify: `Sources/HDRCore/MetalContext.swift` (`HDRShaderParameters` append `broadSurfaceSDR: Float` after `youtubeChromaTrim`; `requiredFunctions`; kernel pipelines next to `nv12AreaCoveragePipeline` ~112/232)
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal` (struct twin field at the end; constants `kBroadSurfaceBrightLow/High` mirroring Swift; `broadSurfaceAt`; hold in `transformSignalRGB` after skin protection; `broadMask` texture on all nine conversion kernels — YUV at `texture(4)`, BGRA at `texture(3)`; kernels `broadSurfaceCoverageNV12`, `broadSurfaceCoverageP010`, `broadSurfaceCoverageBGRA` next to `highlightAreaCoverage*` ~1521)
- Modify: `Sources/HDRCore/HDRProcessor.swift` (pool: `broadMaskTextures(for:width:height:)` beside `areaMaskTextures` ~173; encoding ~1307–1360; parameters ~1610: `outputLevel` × `HDRReference.sdrMidtoneScale(…)` from the same `temporalSnapshot.adaptation` and `shadowCoordinates` (statistics, or `nil` when not valid) the frame encodes; `public var lastSDRMidtoneScale: Float` under the existing lock, 1 when off)
- Modify: `Tests/HDRCoreTests/BroadSurfaceHoldTests.swift`

**Interfaces:**
- Consumes: Task 3's field, constants and CPU reference.
- Produces: `HDRProcessor` output with the hold for NV12, P010 and BGRA input.

- [ ] **Step 1: Write the failing GPU tests**

Render helpers as in `AreaAwareHighlightTests` (`makePixelBuffer`, `makeGreyBGRA`, `render`). The processor estimates scene statistics from earlier frames, so GPU-against-CPU parity uses **static-curve copies** of each case: the case's configuration with `toneCurveRevision = .shadowProtectedV3` (decode, output level, skin and area settings kept), compared with `HDRReference.process` without statistics. The hold's correctness on the real presets is covered by Task 3 (CPU) and Task 12 (on screen).

```swift
func testGPUHoldMatchesCPUOnCriterion4Frame()   // 1280x832 criterion4Code frame, BGRA tagged BT.709, static-curve copy of every case, hold 1 and 0.5:
                                                 // all pixels with code 255/242 plus every 97th pixel within max(3% , 4e-3) of the CPU reference
                                                 // sampled with sampleHighlightAreaMask on broadSurfaceMask
func testGPUBothMasksTogether()                  // v5 plain, highlightAreaAwareness 1 + hold 1: same comparison
func testNV12AndP010WhiteAreHeld()               // 64x64 video-range white (Y 235): luminance within 2% of 1.0, v5 plain (real preset: a held surface is at S whatever the curve), hold 1
func testResolutionChangeReallocatesBroadMask()  // same processor: 64x64 then 128x96 then 64x64, hold 1, white held each time
func testGPUAnchorMatchesCPU()                   // static-curve copy of every case, anchor on, hold 0: 64x64 BGRA grey codes 64/128/200/255 within max(3%, 4e-3) of the CPU reference; lastSDRMidtoneScale within 1e-4 of sdrMidtoneScale(…, sceneStatistics: nil)
func testGPUMidGreyAtSDROnRealPresets()          // real presets, anchor on: 30 frames of a uniform code-128 BGRA frame, last frame's luminance within 2% of S(128)
```

Run: `swift test $SWIFTFLAGS --filter HDRCoreTests.BroadSurfaceHoldTests`
Expected: the new tests fail (no hold on the GPU).

- [ ] **Step 2: Implement** the twins, constants, kernels, pool textures and encoding. Build the broad mask only when `configuration.broadSurfaceSDR > 0` (coverage kernel → reuse `areaMeanPipeline`, `areaMaxPipeline`, `areaTentPipeline` on the broad pair); otherwise bind `context.areaPlaceholderTexture`. In the shader, guard the sample and the hold with `if (p.broadSurfaceSDR > 0.0f)` so the off path's arithmetic is unchanged. `S` on the GPU uses the same sRGB EOTF of the clamped signal RGB the kernel already has.

- [ ] **Step 3: Run tests**

Run: `swift test $SWIFTFLAGS --filter HDRCoreTests` then `swift test $SWIFTFLAGS --filter HDRPlayerTests` then `swift test $SWIFTFLAGS --filter HDRCalibrationTests`
Expected: all pass, including `testHoldOffMatchesPreChangeGolden` (bit-identical with the setting off) and the existing area-aware parity tests. Report counts (195 + new, 151, 238).

---

### Task 5: Cost and temporal measurement

**Files:**
- Modify: `Sources/HDRBenchmark/main.swift` (option `--broad-surface-sdr <0…1>` beside `--area-highlights`; include it in the printed summary line)
- Modify: `Sources/HDRSample/main.swift` (mode `--hold-temporal <out.json> [--frames N]`)
- Create: `results/hdr-window/hold-cost.txt`, `results/hdr-window/hold-temporal.json`

**Interfaces:**
- Consumes: Task 4's engine.

- [ ] **Step 1: Add the benchmark option and measure**

Run (release):
`swift run -c release $SWIFTFLAGS HDRBenchmark --width 3840 --height 2160 --broad-surface-sdr 0` and `… 1`; then `--width 2560 --height 1664 --preset calibrated-v7-youtube --sdr-transfer youtube-hlg-v2 --area-highlights 1 --broad-surface-sdr 1`.
Expected: 4K added p50 ≤ 0.5 ms; the 2560×1664 line's p50 recorded (the overlay's full cost is measured in Task 12). Save the three output lines to `results/hdr-window/hold-cost.txt`. If 4K exceeds 0.5 ms, report before continuing.

- [ ] **Step 2: Add `--hold-temporal` to HDRSample and run it**

For the input video (decoded as the player does), process N frames (default 300) twice, "off" (anchor off, hold 0) and "on" (anchor on, hold 1, as HDRWindow runs), configuration from `PlayerOptions` with the YouTube decode and `calibrated-v7-youtube`. Per frame record mean and 95th-percentile output luminance, and for "on" `lastSDRMidtoneScale` (its range goes in the report). Metrics, per run: `flicker` = mean |Δ² ln(mean)| over consecutive frames; `pumping` = mean |Δ ln(p95)|. Output `{"input":…, "off":{…}, "on":{…}, "ratio":{"flicker":on/off, "pumping":on/off}}`. These are the reference-free forms of the calibration metrics (`V2Metrics.temporalMetrics`), since the cached clips have no HDR master.

Run on three cached clips: `.build/youtube/-o6iP4b9BkA.mp4`, `.build/youtube/6bEmouG4gus.mp4`, `.build/youtube/6rCfzAajpAI.mp4`, appending to `results/hdr-window/hold-temporal.json`.
Expected: the file holds three entries. Measured, not gated; ratios go into the report (Task 13).

---

### Task 6: OverlayGeometry

**Files:**
- Create: `Sources/HDRPlayer/WindowOverlay/OverlayGeometry.swift`
- Create: `Tests/HDRPlayerTests/OverlayGeometryTests.swift`

**Interfaces:**
- Produces:
  - `public struct OverlayDisplay: Equatable, Sendable { public let id: CGDirectDisplayID; public let frame: CGRect /* global CG, top-left origin, points */; public let scale: CGFloat }`
  - `public enum OverlayGeometry`:
    - `static func appKitRect(fromGlobal rect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect`
    - `static func display(for window: CGRect, among displays: [OverlayDisplay]) -> OverlayDisplay?` (largest intersection; nil if none)
    - `static func captureRegion(window: CGRect, display: OverlayDisplay) -> (sourceRect: CGRect, pixelSize: CGSize)?` (window ∩ display, in display-local points; pixel size = points × scale, rounded; nil if empty)
    - `static func frameMatches(pixelSize: CGSize, expected: CGSize) -> Bool` (each side within 1 pixel)

- [ ] **Step 1: Write the failing tests**

```swift
func testGlobalToAppKitOnPrimary()        // primary 1440x900: (100, 50, 300, 200) -> (100, 650, 300, 200)
func testGlobalToAppKitOnSecondDisplayAbove() // second display at global (0, -1080, 1920, 1080): window (10, -1000, 100, 100) -> AppKit y = 900 + 1000 - 100 = 1800
func testCaptureRegionOnRetina()          // display (0,0,1280,832) scale 2, window (100,100,640,400) -> source (100,100,640,400), pixels 1280x800
func testCaptureRegionOnOneXDisplay()     // scale 1, same window -> pixels 640x400
func testWindowPartlyOffDisplayIsClipped()// window (1000, 700, 600, 400) on 1280x832 -> source (1000,700,280,132)
func testWindowOffAllDisplaysGivesNil()   // display(for:) nil; captureRegion nil
func testStraddlingWindowPicksLargerShare() // displays side by side 1280 wide each; window x 1100..1700 -> second display
func testFrameOfOtherSizeIsRejected()     // frameMatches(1280x800 vs 1281x800) true; (1278x800 vs 1280x800) false
```

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests.OverlayGeometryTests` — Expected: compile failure.

- [ ] **Step 2: Implement.** `primaryDisplayHeight` is the height of the display at global origin (AppKit's flip axis).

- [ ] **Step 3: Run tests** — same filter; Expected: PASS.

---

### Task 7: WindowTracker, HDRPresence, OverlayMetrics, OverlayStateDecider

**Files:**
- Create: `Sources/HDRPlayer/WindowOverlay/WindowTracker.swift`, `Sources/HDRPlayer/WindowOverlay/HDRPresence.swift`, `Sources/HDRPlayer/WindowOverlay/OverlayMetrics.swift`, `Sources/HDRPlayer/WindowOverlay/OverlayState.swift`
- Create: `Tests/HDRPlayerTests/WindowOverlayStateTests.swift`

**Interfaces:**
- Produces:
  - `public struct WindowSample: Equatable, Sendable { public var frame: CGRect?; public var isOnScreen: Bool }` (`frame == nil` = closed)
  - `public enum WindowTrackerState: Equatable, Sendable { case tracking(CGRect), moving, hidden, closed }`
  - `public struct WindowTracker { public init(settleInterval: TimeInterval = 0.150); public mutating func update(_ sample: WindowSample, at time: TimeInterval) -> WindowTrackerState; public private(set) var settledFrame: CGRect? }`
  - `public struct HDRPresence { public init(onFrames: Int = 3, minimumShare: Double = 0.001, offDelay: TimeInterval = 1.0); public mutating func update(brightShare: Double, at time: TimeInterval) -> Bool; public private(set) var isPresent: Bool }` (share = pixels with a channel above 1.02 ÷ pixels)
  - `public struct OverlayMetrics { public init(capacity: Int = 120); public mutating func record(latency: TimeInterval, gpuTime: TimeInterval); public var medianLatency: TimeInterval?; public var medianGPUTime: TimeInterval? }`
  - `public enum OverlayOffReason: Equatable, Sendable { case disabled, noPermission, error(String), closed, hidden, moving, hdrOnScreen, noHeadroom }`, `public enum OverlayState: Equatable, Sendable { case showing, off(OverlayOffReason) }`
  - `public enum OverlayStateDecider { public static func decide(enabled: Bool, hasPermission: Bool, error: String?, tracker: WindowTrackerState, hdrPresent: Bool, displayHeadroom: Float) -> OverlayState }` — first match wins in the order of `OverlayOffReason`'s cases; `noHeadroom` when `displayHeadroom < 1.01`; `.tracking` with none of the others → `.showing`.

- [ ] **Step 1: Write the failing tests**

```swift
func testStillWindowTracks()                 // same frame at t=0, 0.016 -> .tracking(frame) both
func testMoveHidesUntilSettled()             // frame A at 0; B at 0.1 -> .moving; B at 0.2 -> .moving; B at 0.251 -> .tracking(B); settledFrame == B
func testContinuousMotionStaysMoving()       // a new frame every 16 ms for 1 s -> .moving throughout
func testMinimisedOrOtherSpaceIsHidden()     // isOnScreen false -> .hidden; back on screen with the same frame -> .tracking at once
func testClosedWindow()                      // frame nil -> .closed
func testPresenceNeedsThreeFrames()          // shares 0.002, 0.002 -> false; third -> true
func testPresenceIgnoresTinyShares()         // 0.0009 for 10 frames -> false
func testPresenceTurnsOffAfterOneSecond()    // on; then 0 at t+0.5 -> true; at t+1.01 -> false
func testPresenceDoesNotFlapOnAlternatingFrames() // 0.002, 0, 0.002, 0 … for 2 s at 60 Hz -> never true
func testMetricsMedian()                     // latencies 10,20,30 ms -> 20 ms; empty -> nil; capacity drops oldest
func testDeciderShowsOnlyWhenEverythingAllows() // enabled, permission, no error, .tracking, no HDR, headroom 2 -> .showing
func testDeciderReasonPriority()             // each reason alone gives that reason; disabled + hdrPresent -> .disabled; moving + hdrPresent -> .moving;
                                             // closed + noPermission -> .noPermission; headroom 1.0 -> .noHeadroom; headroom 1.01 -> .showing
```

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests.WindowOverlayStateTests` — Expected: compile failure.

- [ ] **Step 2: Implement** (`HDRPresence`: count consecutive frames above `minimumShare`; on after `onFrames`; while on, remember the last frame above and turn off when `time − last > offDelay`).

- [ ] **Step 3: Run tests** — same filter; Expected: PASS.

---

### Task 8: SharedPlayerSettings and overlay configuration

**Files:**
- Create: `Sources/HDRPlayer/WindowOverlay/SharedPlayerSettings.swift`
- Create: `Tests/HDRPlayerTests/SharedPlayerSettingsTests.swift`
- Create: `Tests/HDRPlayerTests/InMemorySettingsStore.swift` (test double: dictionary, `setCount`, `fireObservers()`; reused by Task 10)

**Interfaces:**
- Consumes: `PlayerOptions`, `HDRSkinProtection`, `HDRAreaHighlights`, `HDRPlayerApplication.presetDefaultsKey` / `sdrTransferDefaultsKey` / `skinDefaultsKey` / `areaDefaultsKey` (internal statics, same module).
- Produces:
  - `public protocol SharedSettingsStore: AnyObject { func string(forKey key: String) -> String?; func set(_ value: String, forKey key: String); func observe(keys: [String], onChange: @escaping @MainActor () -> Void) -> AnyObject }`
  - `public final class UserDefaultsSettingsStore: SharedSettingsStore { public init(suiteName: String) }` (KVO or 1 s polling, per Task 2's KVO outcome). When `suiteName == Bundle.main.bundleIdentifier` (inside `HDRPlayer.app`) it uses `UserDefaults.standard`, because `UserDefaults(suiteName:)` does not accept the app's own bundle ID; the choice is a `static func defaults(forSuite suiteName: String, mainBundleID: String?) -> UserDefaults` covered by `testOwnBundleIDUsesStandardDefaults` (passes the same ID and checks the result `=== UserDefaults.standard`; reads only).
  - `public struct SharedPlayerSettingsValues: Equatable, Sendable { public var preset: String; public var sdrTransfer: HDRSDRTransferInterpretation; public var skinProtection: HDRSkinProtection; public var areaHighlights: HDRAreaHighlights }`
  - `@MainActor public final class SharedPlayerSettings { public static let suiteName = "local.sdr2hdr.HDRPlayer"; public init(store: SharedSettingsStore); public var values: SharedPlayerSettingsValues { get }; public func write(_ values: SharedPlayerSettingsValues); public var onOutsideChange: ((SharedPlayerSettingsValues) -> Void)? }` (reads each key with the player's parsing; unknown or missing → `PlayerOptions()` default for that key; `write` sets only keys whose value changed; `onOutsideChange` fires only when the read values differ from the last known ones)
  - `public enum OverlaySettingsResolver { public static let browserBundleIDs: Set<String>; public static func effectiveDecode(_ shared: HDRSDRTransferInterpretation, bundleID: String?) -> HDRSDRTransferInterpretation; public static func configuration(_ values: SharedPlayerSettingsValues, bundleID: String?, broadSurfaceSDR: Float) throws -> HDRConfiguration }` (builds `PlayerOptions` with the four values and the effective decode → `baseConfiguration()` → sets `sdrMidtoneAnchor = true` and `broadSurfaceSDR` → `validated()`)

- [ ] **Step 1: Write the failing tests** (with `InMemorySettingsStore`)

```swift
func testReadsThePlayersValues()                     // store has "calibrated-v7-youtube", "youtube-hlg-v2", skin/area raw values -> values equal
func testMissingKeysUsePlayerDefaults()              // empty store -> PlayerOptions() preset, decode, skin, area
func testUnknownStoredValuesFallBackWithoutWriting() // "calibrated-v99", "nope", "x", "y" -> defaults; store.setCount == 0
func testWriteSetsOnlyChangedKeys()                  // change skin only -> one set call with HDRPlayerSkinProtection
func testOutsideChangeNotifiesOnceWithNewValues()    // store changes preset, fires observer -> onOutsideChange once with new preset; firing again unchanged -> no call
func testDecodeFollowsTargetWithoutWriting()         // shared v7 + youtube-hlg-v2: bundle "com.apple.Safari" -> config sdrTransferInterpretation .youtubeHLGDerivedInverseLuminanceGain, youtubeOutputLevel == calibratedV7YouTube's;
                                                     // bundle "com.apple.Photos" -> .bt709InverseOETFSceneLinear and the configuration equals HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: .bt709InverseOETFSceneLinear) resolution (v5 values);
                                                     // nil bundle -> plain; store.setCount == 0
func testBrowserListIsExact()                        // set equals the eight IDs in Global Constraints
func testBroadSurfaceReachesConfiguration()          // broadSurfaceSDR 1 -> configuration.broadSurfaceSDR == 1; sdrMidtoneAnchor == true for every bundle ID; skin/area strengths match PlayerOptions' mapping
```

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests.SharedPlayerSettingsTests` — Expected: compile failure.

- [ ] **Step 2: Implement.**

- [ ] **Step 3: Run tests** — same filter; Expected: PASS.

---

### Task 9: CaptureConversion

**Files:**
- Create: `Sources/HDRPlayer/WindowOverlay/CaptureConversion.swift`
- Create: `Sources/HDRPlayer/Shaders/CaptureConversion.metal`
- Create: `Tests/HDRPlayerTests/CaptureConversionTests.swift`

**Interfaces:**
- Consumes: Task 2's outcome: linear half-float source, no table, per-frame headroom.
- Produces:
  - `public final class CaptureConversion { public init(device: MTLDevice) throws; public func makeOutputBuffer(width: Int, height: Int) throws -> CVPixelBuffer; public func encode(source: MTLTexture, whiteScale: Float, output: CVPixelBuffer, commandBuffer: MTLCommandBuffer) throws -> CaptureCount; public static let brightThreshold: Float = 1.02 }` (linear captured values are multiplied by `whiteScale` before encoding and the bright count; HDRWindow passes 1)
  - `public final class CaptureCount { public var brightPixels: Int { get } /* valid after completion */; public let totalPixels: Int; public var brightShare: Double { get } }`
  - Output: 32BGRA, IOSurface-backed, Metal-compatible, tagged BT.709 primaries/transfer/matrix (the engine applies the SDR decode choice only to BT.709-tagged input, `ColorManagement.swift:44–52`).
  - Kernel `captureToSDRCodes`: reads `texture2d<float>` (linear, from the `RGhA` capture), multiplies by `headroom`, counts pixels whose max channel is above `brightThreshold` with an atomic counter, encodes each channel with the sRGB OETF (clamped 0…1), writes BGRA. No table (Task 2 outcome).

- [ ] **Step 1: Write the failing tests** (CPU reference computed in the test)

```swift
func testLinearSourceIsEncodedAndCounted()   // headroom 1, rgba16Float source with linear 0, 0.0031308, 0.214, 1.0, 1.5, 2.0 -> sRGB codes 0, 10, 128, 255, 255, 255; brightPixels 2
func testHeadroomScalesLinearSource()        // headroom 2: captured 0.5 -> code 255, 0.6 -> counted bright, 0.505 -> not counted; headroom 1: 1.0 -> 255
func testOutputIsTaggedBT709()               // attachments of makeOutputBuffer equal ITU_R_709_2 for primaries, transfer and matrix
```

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests.CaptureConversionTests` — Expected: compile failure.

- [ ] **Step 2: Implement** (library loaded with `HDRMetalLibraryLoader.load(device:bundle: Bundle.module, name: "CaptureConversion", requiredFunctions: ["captureToSDRCodes"])`, as `HDRPresentationRenderer` does).

- [ ] **Step 3: Run tests** — same filter; Expected: PASS.

---

### Task 10: HDRPlayer follows outside changes

**Files:**
- Modify: `Sources/HDRPlayer/HDRPlayerApp.swift` (new `applySharedSettings(_:)`; observer set up in `applicationDidFinishLaunching` when `documentMode`)
- Modify: `Tests/HDRPlayerTests/PlayerLogicTests.swift`

**Interfaces:**
- Consumes: Task 8's `SharedPlayerSettings`, `UserDefaultsSettingsStore`.
- Produces:
  - `HDRPlayerApplication.init(options: PlayerOptions, documentMode: Bool = false, settingsStore: SharedSettingsStore? = nil)`: in document mode every read and write of the five player keys (the four shared ones and `HDRPlayerUpscale`) goes through `settingsStore`, defaulting to `UserDefaultsSettingsStore(suiteName: SharedPlayerSettings.suiteName)`; the app bundle's standard domain is that same domain, so behaviour is unchanged.
  - `@MainActor func applySharedSettings(_ values: SharedPlayerSettingsValues)` (internal): applies only differing values through the existing paths (`applyPreset`, `applySDRTransfer`, `applySkinProtection`, `applyAreaHighlights`), each given a `persist: Bool = true` parameter; this call passes `false`.

- [ ] **Step 1: Write the failing test** (in-memory store from Task 8's tests, moved to a shared test helper file `Tests/HDRPlayerTests/InMemorySettingsStore.swift`)

```swift
@MainActor
func testOutsideChangeAppliesOnceWithoutWriteBack() {
    let store = InMemorySettingsStore()
    let app = HDRPlayerApplication(options: PlayerOptions(), documentMode: true, settingsStore: store)
    var values = SharedPlayerSettingsValues(preset: "calibrated-v5", sdrTransfer: .bt709InverseOETFSceneLinear,
                                            skinProtection: app.options.skinProtection, areaHighlights: app.options.areaHighlights)
    app.applySharedSettings(values)
    XCTAssertEqual(app.options.preset, "calibrated-v5")
    XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    XCTAssertEqual(store.setCount, 0, "an outside change is not written back")
    let before = app.options
    app.applySharedSettings(values)                            // equal values: no-op
    XCTAssertEqual(app.options, before)
    values.areaHighlights = .off
    app.applySharedSettings(values)
    XCTAssertEqual(app.options.areaHighlights, .off)
    XCTAssertEqual(store.setCount, 0)
    app.applyAreaHighlights(.on)                                // the player's own change is still saved
    XCTAssertEqual(store.setCount, 1)
}
```

(`applyAreaHighlights` becomes internal for the test.)

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests.PlayerLogicTests/testOutsideChangeAppliesOnceWithoutWriteBack` — Expected: compile failure.

- [ ] **Step 2: Implement**; in `documentMode` create `SharedPlayerSettings(store: UserDefaultsSettingsStore(suiteName: SharedPlayerSettings.suiteName))` and route `onOutsideChange` to `applySharedSettings`.

- [ ] **Step 3: Run tests and rebuild the app**

Run: `swift test $SWIFTFLAGS --filter HDRPlayerTests` then `scripts/make-hdrplayer-app.sh`
Expected: PASS; `built …/HDRPlayer.app`.

- [ ] **Step 4: Check by hand that HDRPlayer still saves and now follows** (the probe only tested the other direction). Read the current value with `defaults read local.sdr2hdr.HDRPlayer HDRPlayerAreaHighlights`. Open `HDRPlayer.app` with any video, change 넓은 밝은 면 억제 in its settings, and check that `defaults read` shows the new value. Then, with the settings panel open, run `defaults write local.sdr2hdr.HDRPlayer HDRPlayerAreaHighlights off` and check that the panel and picture change within 2 s. Restore the original value with `defaults write` (or `defaults delete … HDRPlayerAreaHighlights` if it was absent). Ask the user before doing this, since it touches their real setting for a moment.

---

### Task 11: The HDRWindow app

**Files:**
- Modify: `Package.swift` (product `.executable(name: "HDRWindow", targets: ["HDRWindow"])`; target `.executableTarget(name: "HDRWindow", dependencies: ["HDRCore", "HDRPlayerKit"], path: "Sources/HDRWindow")`)
- Create: `Sources/HDRWindow/main.swift` (NSApplication with `.accessory` policy), `HDRWindowApp.swift` (delegate, owns the pieces), `MenuBarController.swift`, `WindowListSource.swift` (`SCShareableContent` list; per-frame `CGWindowListCreateDescriptionFromArray` read → `WindowSample`; bundle ID from `SCWindow.owningApplication`), `RegionCapture.swift`, `OverlayWindow.swift`, `OverlayRenderer.swift`
- Create: `scripts/make-hdrwindow-app.sh` (copy of `make-hdrplayer-app.sh`'s build/stage/sign/lsregister steps for product `HDRWindow`; Info.plist: `CFBundleIdentifier` `local.sdr2hdr.HDRWindow`, `CFBundleName` `HDRWindow`, `LSUIElement` true, `LSMinimumSystemVersion` 15.0, `NSHighResolutionCapable`; no document or URL types)

**Interfaces:**
- Consumes: Tasks 6–9 (`OverlayGeometry`, `WindowTracker`, `HDRPresence`, `OverlayMetrics`, `SharedPlayerSettings`, `OverlaySettingsResolver`, `CaptureConversion`), `HDRProcessor`, `HDRPresentationRenderer.encode(texture:drawable:commandBuffer:sourceSize:drawableSize:orientation:fallbackToSDR:testPattern:masteringHeadroom:displayHeadroom:)`, `EDRHeadroomSmoother`, `DisplayCapabilities.read(from:)`, `EDRHeadroomSafety`.
- Produces (used by Task 12's self-test):
  - `final class RegionCapture { init(display: OverlayDisplay, sourceRect: CGRect, pixelSize: CGSize, excluding: [SCWindow]); func start() async throws; func update(sourceRect: CGRect, pixelSize: CGSize) async throws; func stop() async; var onFrame: ((IOSurface-backed CVPixelBuffer, displayTime: UInt64) -> Void)? }` — `SCStreamConfiguration`: `sourceRect`, `width/height` = pixel size, `showsCursor = false`, `captureDynamicRange = .hdrLocalDisplay`, pixel format from Task 2, `minimumFrameInterval` = 1/60 s, queue depth 3; on system stop restart once, then report the error.
  - `final class OverlayRenderer { init(device: MTLDevice, window: OverlayWindow) throws; func setConfiguration(_ c: HDRConfiguration) throws; func submit(_ captured: CVPixelBuffer, displayTime: UInt64); var state: OverlayState { get }; var metrics: OverlayMetrics { get }; var log: ((String) -> Void)? }` (`OverlayState` from Task 7). Its `CAMetalDisplayLink` callback does, in order: tracker update → `OverlayStateDecider.decide` → frames whose size fails `OverlayGeometry.frameMatches` are dropped → if showing, the newest converted input through `HDRProcessor` and the presentation shader in one command buffer (as the player does), latency = presentation time − capture display time, GPU time from the command buffer. The presentation's `masteringHeadroom` is `configuration.effectiveOutputCeiling(for: resolved decode) × processor.lastSDRMidtoneScale` (spec engine section, item 0).
  - `OverlayWindow`: borderless `NSWindow`, transparent, `ignoresMouseEvents = true`, level `.floating` above the target, `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]`, exclusion per Task 2 (`sharingType = .none` and/or listed in the filter), a layer-backed view with the player's EDR `CAMetalLayer` setup (`rgba16Float`, `wantsExtendedDynamicRangeContent`, `DisplayCapabilities.colorSpace(forEDR: true)`).
  - Menu (Korean, as in the spec): 창 선택 ▸ (on-screen windows except this app's, "앱 — 제목", current checked) · 효과 켜기/끄기 · 프리셋 ▸ · SDR 디코드 ▸ (shows the effective decode; outside browsers the plain decode is checked and the YouTube item disabled) · 피부 보호 ▸ · 넓은 밝은 영역 억제 ▸ · 넓은 흰 면 SDR 유지 (own key `HDRWindowBroadSurfaceSDR`, default on) · status line (state and reason, median latency ms, median GPU ms) · 화면 기록 권한 열기… (when `CGPreflightScreenCaptureAccess()` is false; calls `CGRequestScreenCaptureAccess()`) · 종료. Changing a shared item calls `SharedPlayerSettings.write`; an outside change rebuilds the configuration.
  - Error table behaviours from the spec map to `OverlayOffReason` as named above; minimised or other Space also pauses the capture (`stop()`), restarted on return.

- [ ] **Step 1: Add the target and an empty app; build**

Run: `swift build $SWIFTFLAGS --product HDRWindow` — Expected: success.

- [ ] **Step 2: Implement the files above.**

- [ ] **Step 3: Build the app**

Run: `swift build $SWIFTFLAGS` then `bash scripts/make-hdrwindow-app.sh`
Expected: `built …/HDRWindow.app`; `codesign --verify --deep HDRWindow.app` passes; all three test suites still pass (`swift test $SWIFTFLAGS`).

---

### Task 12: Self-test and on-screen measurement (criteria 1–5)

**Files:**
- Create: `Sources/HDRWindow/SelfTest.swift` (run with `HDRWindow --self-test <out.json>`)
- Output: `results/hdr-window/self-test.json`

**Interfaces:**
- Consumes: Task 11's `RegionCapture`, `OverlayRenderer`, `OverlayWindow`.

- [ ] **Step 1: Implement the self-test.** It opens its own pattern window (1280×832 points on the built-in display) drawing `criterion4Code` (copy from `BroadSurfaceHoldTests`, with a comment naming it), white-on-dark text (`HDRWindow 자가 시험`, 14 pt) in the background area, 1-pixel black alignment markers at the four corners of the white page, a 1-pixel line that moves one pixel per frame (forces new frames), and an EDR patch (100×100 px at value 2.0) it can show on demand. It targets that window and records:
  1. **Alignment:** marker edge positions in a capture of the region with the overlay on screen (overlay not excluded for this capture) against a capture of the window alone (`SCContentFilter(desktopIndependentWindow:)`): max offset in pixels. Pass ≤ 1.
  2. **Own capture:** the overlay's stream frames contain no overlay output (with the hold off and a red tint pass enabled for this check only, no red in the stream). Pass: no red.
  3. **Latency and GPU:** medians over 300 presented frames from `OverlayMetrics`. Pass: latency ≤ 33 ms; GPU ≤ 3 ms (release build).
  4. **White page on screen:** in an HDR capture of the region with the overlay, with the shared settings currently stored and the hold on: white page ≤ 1.02, grey panel within 2% of `S(242)`, spot ≥ 1.5 when the display's current headroom ≥ 1.5 (else recorded as skipped with the headroom), thin bar and text values recorded.
  5. **HDR on screen:** shows the EDR patch and counts display-link frames until the overlay state is `off(.hdrOnScreen)`. Pass ≤ 3.
  The JSON holds each value, its pass/fail, the display headroom, the preset and decode in effect, and the macOS version.

  The app also takes `--log <path>`: every state change is appended with the display-link frame index, and for each captured frame the bright share. Used in Step 3.

- [ ] **Step 2: Ask the user to grant Screen Recording to `HDRWindow.app`** (after this build; ad hoc signing means each rebuild needs it again), then run:

`HDRWindow.app/Contents/MacOS/HDRWindow --self-test results/hdr-window/self-test.json`
Expected: five criteria recorded; failures are reported, not hidden. A failure of 1–5 means fixing the cause and re-running before Task 13.

- [ ] **Step 3: Criterion 5 with a real HDR video in Safari.** Start `HDRWindow.app/Contents/MacOS/HDRWindow --log .build/tmp/hdrwindow-log.txt`, target a Safari window, and ask the user to play an HDR video of their choice there (for example any YouTube video marked HDR). From the log: frames between the first captured frame whose bright share exceeds 0.1% and the `off(hdrOnScreen)` change. Pass ≤ 3 (counting from the HDR picture's first captured frame). Then the user pauses on an SDR video; the overlay returns within about 1 s. Record both in `results/hdr-window/self-test.json` under `safariHDR`.

---

### Task 13: Report and handover

**Files:**
- Create: `docs/HDR_WINDOW_REPORT.md`
- Modify: `README.md` (a short HDRWindow section: what it does, how to build it, permission, the shared settings, the hold and its limits)

- [ ] **Step 1: Write the report** from `dataset/analysis/broad-surface-hold-table-v1.json` and `-v2.json` (why the midtone scale, and the window 0.15/0.60), Task 2's `results.json` decisions, `results/hdr-window/hold-cost.txt`, `hold-temporal.json` and `self-test.json`: each criterion with its measured value and pass/fail; the hold's constants and why; the midtone scale's measured range; that the overlay's midtones are darker than the player's by design; the temporal ratios; the known limits from the spec (size floor 2.2% / 5.1%, reach about 6%, temporal sensitivity) with the measured thin-bar and text values; what was not checked.

- [ ] **Step 2: Remove `testHoldOffMatchesPreChangeGolden`** from `BroadSurfaceHoldTests.swift` (its job ended with Task 4) and record in the report that it passed after Task 4.

- [ ] **Step 3: Final verification**

Run: `swift test $SWIFTFLAGS` and `scripts/make-hdrplayer-app.sh` and `bash scripts/make-hdrwindow-app.sh`
Expected: all suites pass with counts reported (195 + new, 151 + new, 238); both apps built.

- [ ] **Step 4: Hand over for criterion 6.** Ask the user, in Korean, to try Safari YouTube, a video app and Photos by eye, and to say whether to commit (nothing is committed without their word).
