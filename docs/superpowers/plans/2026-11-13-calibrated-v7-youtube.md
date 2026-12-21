# calibrated-v7-youtube Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A YouTube-decode preset that beats `calibrated-v6-youtube` on uploads no calibration has seen, by correcting the decode's luminance and chroma as a function of code luma and saturation.

**Architecture:** Two 13×3 grids (log2 luminance correction, log2 chroma scale) are fitted on Tune uploads by a Python script and fixed in code. The engine applies them right after the `youtube-hlg-v2` decode, scaled by two new `HDRConfiguration` strengths that default to 0. `HDRCalibrate preset-study` then searches nine values against v6 on a new, larger manifest and reads a sealed Test split once.

**Tech Stack:** Swift 6 / SwiftPM, Metal compute kernels, XCTest; Python 3 with numpy (already on this Mac) and ffmpeg/ffprobe for data scripts.

**Spec:** `docs/superpowers/specs/2026-11-13-calibrated-v7-youtube-design.md`

## Global Constraints

- Work only inside `/Volumes/game/sdr2hdr`. Temporary files go under `.build/tmp/`. Nothing is installed.
- Every `swift` command carries `--cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`, with `TMPDIR=$PWD/.build/tmp/` and `CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache` (absolute paths). Below, `$SWIFTFLAGS` stands for those three flags.
- With both trim strengths at 0, output is bit-identical to today on every kernel. No existing preset changes.
- Test media of the new manifest are never decoded before Task 6 Step 5. Cutting windows (stream copy) and `ffprobe` are allowed. The grid fit reads Tune only. Sheets use Validation only.
- `rTyxh15BCsw` and `LdlEgjn61AE` are never opened in any way.
- No commits unless the user asks: the working tree already holds uncommitted v6 work. Each task ends with its tests green.
- Python scripts run as `python3 -I`.
- The player default stays `calibrated-v6-youtube`.

## Review Focus

1. **Dark, noisy pixels.** Neighbouring 8-bit codes below code 0.10 must not get visibly different corrections: a one-code change in one channel moves the luminance correction by less than 0.10 log2 (without the saturation floor it reaches 0.3). (Task 3)
2. **Out-of-range signal.** YCbCr→RGB gives channels below 0 and above 1. The trim treats them as clamped, returns finite, non-negative RGB. (Task 3)
3. **No active EDR.** The safe SDR fallback must show the plain decode: it drops both trims along with the level. (Task 3)
4. **Gain guidance on.** With `--gain-guidance` and the trim on, a flat field gives the same pixels as the unguided kernel. (Task 4)
5. **Y during playback with v7 selected.** A decode switch rebuilds the configuration: v7 under `youtube-hlg-v2`, v6 under `youtube-hlg`, v5 otherwise. (Task 7)

---

### Task 1: Windows and manifest

**Files:**
- Create: `dataset/acquisition/youtube-4k-v2/cut_windows.py`
- Create: `dataset/acquisition/youtube-4k-v2/test_cut_windows.py`
- Output (not committed): `data_video/youtube-4k-v2/manifest.json`, `data_video/youtube-4k-v2/<video>/…_10s.mp4`

**Interfaces:**
- Produces: `data_video/youtube-4k-v2/manifest.json` in `PresetStudyManifest` form (`version`, `pairs[]` with `id`, `video`, `split` ∈ tune/validation/test, `contentFamily`, `sdr`, `hdr`, plus `uploader`, start times and title as in `dataset/acquisition/kchoreo-4k/cut_windows.py`).
- Produces for Task 2: `split_table() -> dict[str, str]` and `source(root, video, role) -> str` (an ffmpeg input, `concat:` for split parts), importable from `cut_windows.py`.

Model the script on `dataset/acquisition/kchoreo-4k/cut_windows.py` (same cut: 20%, 40%, 70%, 10 s, stream copy, keyframe choice, `setts`). Differences:

- Folders searched, later ones first: `data_video/4K`, `HDR_SDR_pairs_4K_2` … `_7`. A copy counts only if its SDR and HDR byte totals are each at least 90% of the largest copy of that upload (this rejects the partial copies of `HWOzx_hIGZs`, `NmIj632F9V0`, `1XBSMop4F4E` and `jIv-ebTYGrU`).
- Windows of the first study are not re-cut: their pairs keep the ID `k4k_<video>_<tag>` and point at `../kchoreo-4k/<video>/<file>`. New windows get `y4k_<video>_<tag>` under `data_video/youtube-4k-v2/<video>/`.
- `contentFamily` is `K-Choreo` for KBS Kpop uploads and `YouTube HLG fancam` for the others.
- `--check` prints the split table and exits without touching any media file.

Split constants (spec, "Data and splits"):

```python
TUNE_FIRST = ['9AUdaAiXoXA', 'fPWoqFuf6OI', 'OeDWcncRfwc', 'jIv-ebTYGrU', 'rjQX-XKilF8', 'xWyeg5qYL2I', 'pxMhfO-0VXk']
VALIDATION_FIRST = ['0FCM13lr2xU', '72EnmzVeOOw', 'BXa_OjjJIDY', 'Yy5W59zJn_A', 'ptNuFAIfykE', 'sQcbGTVzzVQ',
                    'yFTAYXDTjqI', 'BQPWd1npLic', 'fKBftf9P-7U']
SPENT_TEST_TO_TUNE = ['a2RiqFAohlo']
SPENT_TEST_TO_VALIDATION = ['1ids5z_DRPo', 'EEUR2TRM9XQ', 'ShWikZ_Kbnk', 'uTsDU-BrS0U', 'Zsm9Sf4D9LY', 'nI6Zp5P13Ow']
INHERITED_TUNE = ['4I4X0VjUeOw', 'WSMX4_qI_Hg', 'uNMiKwHot0I', 'aAmajD-DzTY', 'FSNu3wW0vsk']
INHERITED_VALIDATION = ['HWOzx_hIGZs', 'ivDC7Kh8l4g', 'BVf-pipXhN8', 'iSEvfuJO0hQ']
NEW_KCHOREO = ['0CERqxxRtfk', '1XKFyoQHFbw', 'Qqzzn4q-MXg', 'aRhvMfO5EGI', 'bQ3IxbavILA', 'gwQ_nVqzedA', 'sTuJTpPBCYU',
               '8szlB4fjWBc', 'CxBgUV71B0Q', 'nU9CtFcDDQ4', 'UiM-7hda8pE', 'c2S1Oe7e3bg', 'cGSGHtdG09A', 'ny5foKuN0c0',
               'pDFJNlFqwDQ', 'v3dMW3QIXdo', '5KtYS8b5AAU', '9rmtaiUXvUU', 'JOiFVbOzC_k', 'NmIj632F9V0', 'oKLGob5kZDY',
               '49MmLMbHMLc', '6eUozk4LH0U', 'S05vF2gMZaQ', '_ctSy8xDjmI', 'eV2PSUE-UPY']
SAME_PERFORMANCE = {'nU9CtFcDDQ4': 'CxBgUV71B0Q'}          # member -> group key (smallest ID)
FANCAM = {'tune': ['NGexPyAJgMA', '1XBSMop4F4E', '2yChdcmnMjI'],          # Zoe Getaway
          'validation': ['h4ItEqfGPzY', 'pizkYMJhaWA', 'On3ZB7DhJrA'],   # Blackpink in the front row
          'test': ['VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']}         # GREATDESTINATION, Jumeng
SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}
LEFT_OUT = {'tHd-f13W7v8', 'd5ulLm1dv-Q'}
```

New K-Choreo rule: groups sorted by key with `sorted()`, index mod 5: 0, 1 → tune; 2 → validation; 3, 4 → test.

- [ ] **Step 1: Write the failing test** (`test_cut_windows.py`, `unittest`, imports `cut_windows`)

```python
def test_split_sizes(self):
    table = cut_windows.split_table()
    count = lambda s: sum(1 for v in table.values() if v == s)
    self.assertEqual((count('tune'), count('validation'), count('test')), (26, 28, 13))

def test_new_kchoreo_follow_the_rule(self):
    table = cut_windows.split_table()
    test = sorted(v for v, s in table.items() if s == 'test')
    self.assertEqual(test, sorted(['5KtYS8b5AAU', '6eUozk4LH0U', 'JOiFVbOzC_k', 'NmIj632F9V0', '_ctSy8xDjmI',
                                   'aRhvMfO5EGI', 'eV2PSUE-UPY', 'gwQ_nVqzedA', 'sTuJTpPBCYU', 'v3dMW3QIXdo',
                                   'VZqfV5rxAeo', 'VugwJA010VQ', 'lvwkky0EfQU']))
    for v in ['49MmLMbHMLc', 'CxBgUV71B0Q', 'nU9CtFcDDQ4', 'UiM-7hda8pE', 'cGSGHtdG09A', 'pDFJNlFqwDQ']:
        self.assertEqual(table[v], 'validation')

def test_sealed_and_left_out_are_absent(self):
    table = cut_windows.split_table()
    for v in ['rTyxh15BCsw', 'LdlEgjn61AE', 'tHd-f13W7v8', 'd5ulLm1dv-Q']:
        self.assertNotIn(v, table)
    with self.assertRaises(SystemExit):
        cut_windows.source('/nonexistent', 'rTyxh15BCsw', 'hdr')

def test_complete_copy_wins(self):          # needs the media folders; skip if data_video is absent
    root = cut_windows.repo_root()
    self.assertIn('HDR_SDR_pairs_4K_5/HWOzx_hIGZs', cut_windows.source(root, 'HWOzx_hIGZs', 'sdr'))
    self.assertIn('HDR_SDR_pairs_4K_6/NmIj632F9V0', cut_windows.source(root, 'NmIj632F9V0', 'sdr'))
    self.assertIn('HDR_SDR_pairs_4K_7/1XBSMop4F4E', cut_windows.source(root, '1XBSMop4F4E', 'sdr'))
```

- [ ] **Step 2: Run it; expect failure** — `python3 -I -m unittest dataset/acquisition/youtube-4k-v2/test_cut_windows.py` → `ModuleNotFoundError: cut_windows`.
- [ ] **Step 3: Write `cut_windows.py`** with `repo_root()`, `split_table()`, `source(root, video, role)`, `main()`. `split_table()` asserts no upload and no performance group sits in two splits and that `SEALED`/`LEFT_OUT` are disjoint from it.
- [ ] **Step 4: Run the tests; expect 4 passing.**
- [ ] **Step 5: Cut** — `python3 -I dataset/acquisition/youtube-4k-v2/cut_windows.py "$PWD"`. Expected last line: `201 pairs` (67 uploads × 3). Then `du -sh data_video/youtube-4k-v2` (about 9 GB).

---

### Task 2: Fit the trim grids

**Files:**
- Create: `dataset/analysis/fit_youtube_trim.py`
- Create: `dataset/analysis/test_fit_youtube_trim.py`
- Create (committed record): `dataset/analysis/youtube-hlg-trim-v1.json`

**Interfaces:**
- Consumes: `cut_windows.split_table()`, `cut_windows.source()` (Task 1).
- Produces: `youtube-hlg-trim-v1.json` with `version: "youtube-hlg-trim-v1"`, `lumaKnots: 13`, `saturationKnots: 3`, `saturationFloor: 0.10`, `luminanceGrid` and `chromaGrid` (each 13 rows × 3 values, float rounded to 4 decimals), `fitUploads`, `droppedFrames`, `ridge`, `smooth`, `heldOut` (table below). Task 3 copies the two grids.

Functions (numpy):

```python
def saturation(signal):            # (..., 3) R'G'B' in 0..1 -> (hi - lo) / max(hi, 0.10)
def decode_v2(signal):             # youtube-hlg-v2 decode, BT.709 linear relative to the HLG peak
                                   # (17 knots of dataset/analysis/youtube-hlg-curve-v1.json, E^1.2 per channel,
                                   #  then luminance set to Y(E)^1.2: HDRColorMath.youtubeHLGLuminanceGain)
def master(hlg_signal):            # HLG display light at a 1000-nit peak, relative to the peak, BT.2020:
                                   # E = invOETF(E'), Ys = BT.2020 luma of E, E * Ys^0.2
def fit_grid(x, s, target, weight, ridge=50.0, smooth=200.0):   # -> (13, 3) bilinear least squares
def apply_grid(grid, x, s):
def monotonic(luminance_grid):     # True when decoded-and-trimmed luminance rises along a ramp at s = 0, 0.5, 1
```

Decisions the spec leaves to this task:
- Frames: 9 per Tune upload at fractions 0.1…0.9, time `round(duration·f / 5)·5 + 0.25` s, same `-ss` for both renditions, `scale=256:144:flags=area:in_range=tv:out_range=pc:in_color_matrix=bt709|bt2020,format=rgb48le`. Portrait uploads use `144:256`. Cache frames as `.npy` under `.build/tmp/youtube-trim-fit/`.
- A frame pair is dropped when the correlation of its two luma planes is below 0.9.
- Weights: every upload's kept pixels sum to 100 000.
- `fit_grid`: ridge adds `ridge` to the diagonal; `smooth` weights the squared second difference along x in each saturation column.
- After the solve: `L = clip(L, -0.75, 0)`, `C = clip(C, -1, 0.5)`, row 0 := row 1.
- If `monotonic` fails, double `smooth` and refit, at most 5 times; else exit non-zero.
- `heldOut`: leave-one-upload-out mean |log2| luminance error and chroma-ratio error, uncorrected and corrected, on pixels with code luma > 0.03. The script exits non-zero unless corrected luminance error ≤ 0.90 × uncorrected (the diagnosis measured 0.75).

- [ ] **Step 1: Write the failing test** (`test_fit_youtube_trim.py`)

```python
def test_saturation_floor(self):
    self.assertAlmostEqual(float(fit.saturation(np.array([0.05, 0.03, 0.03]))), 0.2)      # (0.02) / 0.10
    self.assertAlmostEqual(float(fit.saturation(np.array([0.8, 0.4, 0.4]))), 0.5)

def test_decode_matches_the_engine(self):          # values of HDRColorMath.inverseYouTubeHLGDerived
    self.assertAlmostEqual(float(fit.decode_v2(np.array([1.0, 1.0, 1.0]))[0]), 1.0, places=5)
    e = (math.exp((0.61006 - 0.55991073) / 0.17883277) + 0.28466892) / 12      # knot 8 is SDR code 0.5
    self.assertAlmostEqual(float(fit.decode_v2(np.array([0.5, 0.5, 0.5]))[0]), e ** 1.2, places=6)

def test_fit_recovers_a_known_grid(self):
    rng = np.random.default_rng(1)
    x, s = rng.random(200_000), rng.random(200_000)
    truth = -0.5 * np.outer(np.linspace(1, 0, 13), [1.0, 0.5, 0.0])
    target = fit.apply_grid(truth, x, s) + rng.normal(0, 0.05, x.size)
    got = fit.fit_grid(x, s, target, np.ones(x.size), ridge=1.0, smooth=1.0)
    self.assertLess(np.abs(got - truth).max(), 0.02)

def test_sparse_cells_shrink_to_zero(self):
    x = np.full(1000, 0.5); s = np.zeros(1000)
    got = fit.fit_grid(x, s, np.full(1000, -0.4), np.ones(1000))
    self.assertLess(abs(got[0, 2]), 1e-6)            # no data near (x=0, s=1)

def test_monotonic_rejects_a_reversal(self):
    grid = np.zeros((13, 3)); self.assertTrue(fit.monotonic(grid))
    grid[6, 0] = -2.0            # deeper than the decode rises between knots 5 and 6 (0.84 log2)
    self.assertFalse(fit.monotonic(grid))
```

- [ ] **Step 2: Run; expect** `ModuleNotFoundError: fit_youtube_trim`.
- [ ] **Step 3: Write the script.** Usage: `python3 -I dataset/analysis/fit_youtube_trim.py REPO_ROOT OUTPUT_JSON`. It imports `cut_windows` by path, reads only uploads whose split is `tune`, and asserts that before opening any media.
- [ ] **Step 4: Run the unit tests; expect 5 passing.**
- [ ] **Step 5: Fit** — `python3 -I dataset/analysis/fit_youtube_trim.py "$PWD" dataset/analysis/youtube-hlg-trim-v1.json`. Expected: 26 uploads, the held-out table, `monotonic: true`, exit 0. If it exits non-zero, stop and report the table to the user.

---

### Task 3: Trim on the CPU and in the configuration

**Files:**
- Modify: `Sources/HDRCore/ColorManagement.swift` (after `youtubeHLGLuminanceGain`)
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (fields after `youtubeOutputLevel`, `init`, `validated()`)
- Modify: `Sources/HDRCore/HDRReference.swift:87-89`
- Modify: `Sources/HDRPlayer/DisplayCapabilities.swift:79-86`
- Create: `Tests/HDRCoreTests/YouTubeTrimTests.swift`
- Modify: `Tests/HDRPlayerTests/YouTubePresetTests.swift`

**Interfaces:**
- Consumes: the two grids of `dataset/analysis/youtube-hlg-trim-v1.json` (Task 2).
- Produces:

```swift
// HDRColorMath
public static let youtubeTrimLumaKnots = 13
public static let youtubeTrimSaturationKnots = 3
public static let youtubeTrimSaturationFloor: Float = 0.10
public static let youtubeTrimLuminanceGrid: [Float]      // 39 values, index = lumaKnot * 3 + saturationKnot, log2, <= 0
public static let youtubeTrimChromaGrid: [Float]         // 39 values, log2
/// (code luma x, saturation s), both 0...1, of a clamped R'G'B' signal.
public static func youtubeTrimCoordinates(_ signal: SIMD3<Float>) -> SIMD2<Float>
/// (L, C) in log2 at the signal: bilinear over the grids.
public static func youtubeTrimCorrection(_ signal: SIMD3<Float>) -> SIMD2<Float>
/// The spec's trim: luminance times exp2(tone*L), then chroma times min(exp2(chroma*C), Y/(Y - min)).
public static func youtubeTrim(_ linear: SIMD3<Float>, signal: SIMD3<Float>, tone: Float, chroma: Float) -> SIMD3<Float>

// HDRConfiguration
public var youtubeToneTrim: Float        // 0...1, default 0
public var youtubeChromaTrim: Float      // 0...1, default 0
public func effectiveYouTubeTrim(for decode: HDRTransferFunction) -> (tone: Float, chroma: Float)
```

`init` gains `youtubeToneTrim: Float = 0, youtubeChromaTrim: Float = 0` right after `youtubeOutputLevel`. `effectiveYouTubeTrim` returns the two values for `.youtubeHLGInverseLuminanceGain` and `(0, 0)` otherwise. `HDRReference.process` applies `youtubeTrim` right after `youtubeHLGLuminanceGain` when either effective value is above 0. `DisplayCapabilities.configuration(for:)` sets both to 0 in the SDR fallback.

- [ ] **Step 1: Write the failing tests** (`YouTubeTrimTests.swift`; `youtube` = `.youtubeHLGDerivedInverseLuminanceGain`, `base` = `calibratedV6YouTube` with that decode)

```swift
func testPresetsLeaveItOffAndValidationBoundsIt()   // all presets incl. calibratedV6YouTube: both 0;
                                                    // -0.1, 1.1, .nan on either field -> validated() throws
func testGridsMatchTheFitRecord()                   // decode dataset/analysis/youtube-hlg-trim-v1.json via #filePath;
                                                    // both grids equal the constants (accuracy 5e-5); max(luminanceGrid) <= 0
func testCorrectionIsBilinearAtAndBetweenKnots()    // signal (6/12, 6/12, 6/12) -> grid[6*3+0];
                                                    // grey 6.5/12 -> mean of knots 6 and 7 (accuracy 1e-5);
                                                    // (1, 0.5, 0.5): x = 0.6063, s = 0.5 -> bilinear of the four neighbours
func testChromaStepKeepsLuminanceAndStaysInGamut()  // for signals (0.9,0.2,0.2), (0.2,0.9,0.3), (0.1,0.1,0.95), (0.6,0.5,0.4)
                                                    // and tone in {0,1}, chroma in {0,1}: BT.709 luminance of the result ==
                                                    // luminance after the tone step alone (rel 1e-5); min channel >= 0
func testRampsStayMonotonic()                       // 256 codes; neutral, (v, v/2, v/2), (v, 0, 0): luminance of
                                                    // HDRReference.process(base with both trims 1) never decreases
func testOnlyTheV2DecodeIsTrimmed()                 // trims 1 vs 0: identical output for decodes youtube-hlg (v1),
                                                    // default, bt709-toe, and for transferFunction .sRGB under youtube;
                                                    // different output under youtube-hlg-v2 for (0.3, 0.3, 0.3)
func testDarkNoiseDoesNotFlipTheCorrection()        // Review Focus 1: for every 8-bit grey g in 1...25 and each channel,
                                                    // |L(g,g,g) - L(g+1 in one channel)| < 0.10
func testOutOfRangeSignalIsClamped()                // Review Focus 2: signal (1.2, -0.1, 0.5) gives the same result as
                                                    // (1, 0, 0.5); result finite and >= 0
```

In `YouTubePresetTests.swift`:

```swift
func testSDRFallbackDropsTheTrim()                  // Review Focus 3: a capabilities value without active EDR, base with
                                                    // both trims 1 -> configuration(for:) has both 0 and level 1
```

- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter "YouTubeTrimTests|YouTubePresetTests"`; expect compile errors for the missing members.
- [ ] **Step 3: Implement** the interface above. Copy the grids from the JSON, 13 rows of 3, one row per line.
- [ ] **Step 4: Run the same filter; expect all passing.** Then `swift test $SWIFTFLAGS --filter HDRCoreTests`; expect 182 + 8 tests, 0 failures.

---

### Task 4: Trim on the GPU

**Files:**
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal` (`SDRToHDRParameters` end; constants beside `kYouTubeHLGKnots`; `linearizeSignal`)
- Modify: `Sources/HDRCore/MetalContext.swift` (Swift mirror, same order)
- Modify: `Sources/HDRCore/HDRProcessor.swift:1591` (fill both from `effectiveYouTubeTrim(for:)`)
- Modify: `Sources/HDRBenchmark/main.swift` (`--youtube-trim <0…1>` sets both strengths)
- Modify: `Tests/HDRCoreTests/YouTubeTrimTests.swift`

**Interfaces:**
- Consumes: Task 3's grids and `effectiveYouTubeTrim(for:)`.
- Produces: `SDRToHDRParameters.youtubeToneTrim`, `.youtubeChromaTrim` (floats, appended after `outputLevel`); Metal `kYouTubeTrimLuminance[39]`, `kYouTubeTrimChroma[39]`, `inline float3 youtubeTrim(float3 linear, float3 signal, constant SDRToHDRParameters& p)`.

`linearizeSignal` calls `youtubeTrim` inside the existing `p.transferFunction == 7` block, after the luminance gain, only when `p.youtubeToneTrim > 0.0f || p.youtubeChromaTrim > 0.0f`. The main, debug, temporal-estimate and bright-area-mask kernels all go through `linearizeSignal`, so they need no other change.

- [ ] **Step 1: Write the failing tests** (append to `YouTubeTrimTests.swift`; pixel-buffer helpers as in `OutputLevelTests.swift` and `MetalTestSupport.swift`)

```swift
func testGPUMatchesTheCPUReference()        // BGRA; base with both trims 1; bgr (40,90,210), (180,120,60), (128,160,217),
                                            // (250,250,250), (20,22,25), (200,30,30); per channel accuracy max(|cpu|*0.01, 2e-3)
func testNV12AndP010MatchTheCPUReference()  // flat frames, 3 colours each, same tolerance
func testGPUWithZeroStrengthEqualsV6()      // base (trims 0) GPU output == GPU output of calibratedV6YouTube, exactly
func testGuidedKernelMatchesUnguidedOnAFlatField()   // Review Focus 4: gainGuidance on, trims 1, flat BGRA frame:
                                                     // equal to the unguided output within 1e-3
```

- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter YouTubeTrimTests`; expect the three trim-on tests to fail (GPU ignores the trim).
- [ ] **Step 3: Implement.** Grid constants are the same 39 values as Task 3, in the same order.
- [ ] **Step 4: Run** `swift test $SWIFTFLAGS`; expect every bundle green (core 194, player 145, calibration 227 with the usual skips).
- [ ] **Step 5: Cost** — `swift build -c release --product HDRBenchmark $SWIFTFLAGS`, then run at 3840×2160 with `--preset calibrated-v6-youtube --sdr-transfer youtube-hlg-v2`, once plain and once with `--youtube-trim 1`. Expected: the trim adds at most 0.3 ms to the p50 GPU time. Above that, stop and report both numbers.

---

### Task 5: Preset study with an anchor and the trim

**Files:**
- Modify: `Sources/HDRCalibration/Models.swift` (`CalibrationParameters`)
- Modify: `Sources/HDRCalibration/PresetStudy.swift`
- Modify: `Sources/HDRCalibrate/main.swift:237` (usage line)
- Create: `Tests/HDRCalibrationTests/PresetStudyTests.swift`

**Interfaces:**
- Consumes: `HDRConfiguration.youtubeToneTrim`, `.youtubeChromaTrim` (Task 3).
- Produces:

```swift
// CalibrationParameters: optional, nil = 0, omitted from the encoding; init gains both after youtubeOutputLevel
public var youtubeToneTrim: Float?
public var youtubeChromaTrim: Float?

// PresetStudyShape: optional, omitted from the encoding when nil
public var toneTrim: Float?
public var chromaTrim: Float?

// PresetStudy
public struct Options: Equatable, Sendable {
    public var manifestPath: String?, outputDirectory: String?, phase: String?, candidatePath: String?
    public var globalCount = 128, localCount = 64, localRounds = 1
    public var anchor = "calibrated-v5"        // a HDRPresetResolver name
    public var searchTrim = false
    public var v4ManifestPath: String?, excludedFamilies: [String] = []
}
public static func parse(arguments: [String]) throws -> Options      // --anchor, --trim, --local-rounds added
static func anchorLabel(_ anchor: String) -> String                  // "calibrated-v5" -> "v5", "calibrated-v6-youtube" -> "v6"
static func globalShape(index: Int, trim: Bool = false) -> PresetStudyShape
static func localShape(center: PresetStudyShape, index: Int, radius: Float = 0.10, trim: Bool = false) -> PresetStudyShape
```

Behaviour:
- The anchor row is `PresetStudyShape(preset:)` of the anchor preset under the YouTube decode, ID `"<label>-youtube"`. Every place that compared against `v5-youtube` compares against it. With the default anchor every ID, gate and verdict string is as today.
- With a non-default anchor, `v5-youtube` stays in the baseline and Test rows as a reported row.
- Trim dimensions: range 0…1 each; Halton bases 19, 23 (global) and 47, 53 (local).
- `--local-rounds 2`: after the first local round, a second of `localCount` candidates around the best passing candidate with radius 0.05, IDs `local2_000`….
- `PresetStudyShape.parameters(...)` passes a trim only when it is above 0. `CalibrationParameters.configuration(declaredSource: true)` clears both.
- Verdict: `CANDIDATE_BEATS_<LABEL>` / `CANDIDATE_DOES_NOT_BEAT_<LABEL>`, label upper-cased. Criterion with a non-default anchor: the candidate is below the anchor on both yardsticks (the plain-decoded v5 row is reported, not gated). `successCriterion` becomes `successCriterion(anchor:)`; its text for v6 is the spec's criterion 2.
- `check` with a candidate adds rows `candidate-no-trim`, `candidate-tone-only`, `candidate-chroma-only` when the candidate has a trim.

- [ ] **Step 1: Write the failing tests** (`PresetStudyTests.swift`)

```swift
func testDefaultSearchIsTheFirstStudys() {
    let s = PresetStudy.globalShape(index: 0)
    XCTAssertEqual(s.peakRatio, 5.625, accuracy: 1e-5)            // 1.25 + 8.75/2
    XCTAssertEqual(s.highlightStrength, 1.0 / 3, accuracy: 1e-6)
    XCTAssertEqual(s.outputLevel, 1 + 7.0 / 17, accuracy: 1e-5)
    XCTAssertNil(s.toneTrim); XCTAssertNil(s.chromaTrim)
    XCTAssertEqual(try PresetStudy.parse(arguments: ["--output-dir", "o", "--phase", "search"]).anchor, "calibrated-v5")
}
func testTrimAddsTwoDimensions() {
    let s = PresetStudy.globalShape(index: 0, trim: true)
    XCTAssertEqual(s.peakRatio, 5.625, accuracy: 1e-5)            // the first seven are unchanged
    XCTAssertEqual(s.toneTrim ?? -1, 1.0 / 19, accuracy: 1e-6)
    XCTAssertEqual(s.chromaTrim ?? -1, 1.0 / 23, accuracy: 1e-6)
    let near = PresetStudy.localShape(center: s, index: 3, radius: 0.05, trim: true)
    XCTAssertLessThanOrEqual(abs((near.toneTrim ?? 9) - 1.0 / 19), 0.05 + 1e-6)
    XCTAssertGreaterThanOrEqual(near.toneTrim ?? -1, 0)
}
func testShapeWithoutTrimEncodesAsBefore()      // encode PresetStudyShape(preset: .calibratedV6YouTube) with sortedKeys:
                                                // no "toneTrim"/"chromaTrim" key; decoding results/kchoreo-4k/candidate.json's
                                                // text (pasted as a literal) gives toneTrim == nil
func testTrimReachesTheConfiguration()          // shape with toneTrim 0.7, chromaTrim 0.4 -> parameters(decode: PresetStudy.decode)
                                                // .configuration() has 0.7 / 0.4; with toneTrim 0 the parameter is nil;
                                                // configuration(declaredSource: true) with a declared policy has both 0
func testOptionsParse()                         // --anchor calibrated-v6-youtube --trim --local-rounds 2 --global 256 --local 96;
                                                // unknown anchor name throws; --local-rounds 0 throws
func testAnchorLabelsAndVerdictNames()          // "v5", "v6"; successCriterion(anchor: "calibrated-v6-youtube") contains
                                                // "calibrated-v6-youtube" and "both yardsticks"
```

- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter PresetStudyTests`; expect compile errors.
- [ ] **Step 3: Implement.** `runCLI` becomes `parse` plus the dispatch; the phases take `Options`.
- [ ] **Step 4: Run** `swift test $SWIFTFLAGS --filter HDRCalibrationTests`; expect 227 + 6 tests, 0 failures.
- [ ] **Step 5: Regression against the first study** — `swift build -c release --product HDRCalibrate $SWIFTFLAGS`, then with `HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache`:

```bash
.build/release/HDRCalibrate preset-study --manifest data_video/kchoreo-4k/manifest.json \
  --output-dir .build/tmp/preset-study-regression --phase check --candidate results/kchoreo-4k/candidate.json
```

Expected: the `candidate`, `v5-youtube` and `decode-at-reference-white` objectives equal those in `results/kchoreo-4k/check.json` to 5 decimals.

---

### Task 6: Search, freeze, Test

**Files:**
- Create: `scripts/youtube-4k-v2-search.sh`, `scripts/youtube-4k-v2-test.sh` (modelled on `results/kchoreo-4k/run-search.sh` and `run-test-and-crosscheck.sh`, without the crosscheck)
- Output (not committed): `results/youtube-4k-v2/{search.json,search.log,selected.json,check.json,candidate.json,test.json}`

**Interfaces:**
- Consumes: the manifest (Task 1), the engine with the trim (Tasks 3–4), the study options (Task 5).
- Produces: `results/youtube-4k-v2/candidate.json` (a `PresetStudyShape` with `masteringHeadroom` set to its `curveMaximum`) and `test.json` with the verdict.

- [ ] **Step 1: Search** — `scripts/youtube-4k-v2-search.sh` runs

```bash
.build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v2/manifest.json \
  --output-dir results/youtube-4k-v2 --phase search --anchor calibrated-v6-youtube --trim \
  --global 256 --local 96 --local-rounds 2 2>&1 | tee results/youtube-4k-v2/search.log
```

Expected: `selected: <id>` with Validation absolute and shape objectives both below the `v6-youtube` row. If the log says no candidate passed, stop: report the rejection reasons of the Tune top 8 to the user. Do not touch the gates and do not run Test.
- [ ] **Step 2: Check** — `--phase check --anchor calibrated-v6-youtube --candidate results/youtube-4k-v2/selected.json`. Record in notes for the report: candidate vs `v6-youtube` on Tune and Validation, the three trim-ablation rows, the player rows.
- [ ] **Step 3: Freeze** — write `candidate.json` = `selected.json` plus `masteringHeadroom` = the value `candidate-headroom-at-curve-maximum` used; confirm in `check.json` that this row scores the same as `candidate` to 4 decimals (if not, keep `masteringHeadroom` unset and say so in the report).
- [ ] **Step 4: Confirm the seal** — `rg -n "y4k_.*(5KtYS8b5AAU|6eUozk4LH0U|JOiFVbOzC_k|NmIj632F9V0|_ctSy8xDjmI|aRhvMfO5EGI|eV2PSUE-UPY|gwQ_nVqzedA|sTuJTpPBCYU|v3dMW3QIXdo|VZqfV5rxAeo|VugwJA010VQ|lvwkky0EfQU)" results/youtube-4k-v2/search.log` prints nothing.
- [ ] **Step 5: Test, once** — `scripts/youtube-4k-v2-test.sh` runs `--phase test --anchor calibrated-v6-youtube --candidate results/youtube-4k-v2/candidate.json`. Expected last log line: `verdict CANDIDATE_BEATS_V6: …` or `CANDIDATE_DOES_NOT_BEAT_V6`. Either way the result stands; the phase refuses a second run.
- [ ] **Step 6: Branch on the verdict.** `CANDIDATE_BEATS_V6` → Task 7. Otherwise skip Task 7 Steps 1–5, write the report (Task 7 Step 6) as a failed candidate, and tell the user.

---

### Task 7: The preset, the player, sheets, report

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (`calibratedV7YouTube` after `calibratedV6YouTube`)
- Modify: `Sources/HDRCore/HDRPresetResolver.swift`
- Modify: `Sources/HDRPlayer/PlayerOptions.swift` (doc comments naming v6 as the only YouTube preset)
- Modify: `Tests/HDRPlayerTests/YouTubePresetTests.swift`, `Tests/HDRCoreTests/YouTubeTrimTests.swift`
- Modify: `scripts/render-youtube-preset-sheets.sh`
- Create: `docs/YOUTUBE_4K_V7_PRESET_REPORT.md`; Modify: `README.md` (preset section)

**Interfaces:**
- Consumes: `results/youtube-4k-v2/candidate.json`, `test.json`, `check.json`.
- Produces: `HDRConfiguration.calibratedV7YouTube`; preset name `calibrated-v7-youtube`.

- [ ] **Step 1: Write the failing tests**

```swift
// YouTubePresetTests
func testV7IsListedAndCarriesTheCandidate()   // supportedPresetNames contains "calibrated-v7-youtube"; the preset validates;
                                              // its nine values equal results' candidate.json (pasted as literals);
                                              // masteringHeadroom == PresetStudyShape(preset:).curveMaximum (accuracy 1e-4)
func testV7FollowsTheDecode()                 // Review Focus 5: configuration(for: "calibrated-v7-youtube", decode:)
                                              // youtube-hlg-v2 -> .calibratedV7YouTube; youtube-hlg -> .calibratedV6YouTube;
                                              // default and bt709-toe -> .calibratedV5.
                                              // PlayerOptions with --preset calibrated-v7-youtube: decodeSwitchChangesPreset;
                                              // changing sdrTransferInterpretation and calling baseConfiguration() gives
                                              // those three configurations in turn
func testPlayerDefaultIsStillV6()             // PlayerOptions.defaultPreset == "calibrated-v6-youtube"
// YouTubeTrimTests.testPresetsLeaveItOffAndValidationBoundsIt: calibratedV7YouTube is the one preset with a trim above 0
```

- [ ] **Step 2: Run** `swift test $SWIFTFLAGS --filter "YouTubePresetTests|YouTubeTrimTests"`; expect compile errors.
- [ ] **Step 3: Implement.** `HDRPresetResolver.configuration(for:decode:)`: a name in `youtubeDecodePresets` resolves to itself under its own decodes; `calibrated-v7-youtube` under `.youtubeHLGDerivedInverse` resolves to `.calibratedV6YouTube`; under any non-YouTube decode both resolve to `.calibratedV5`. The preset's doc comment states the Test result and points at the report.
- [ ] **Step 4: Run** `swift test $SWIFTFLAGS`; expect every bundle green.
- [ ] **Step 5: Sheets** — `scripts/render-youtube-preset-sheets.sh` takes `BASE` and `COMPARE` (defaults `calibrated-v6-youtube`, `calibrated-v7-youtube`) and five Validation windows whose two renditions start at the same frame, at least one of them a fancam (`h4ItEqfGPzY`, `pizkYMJhaWA` or `On3ZB7DhJrA`); output `.build/tmp/youtube-preset-sheets-v7/`. Run it; open two sheets and check that neither panel shows banding or a hue shift on skin. Then `scripts/make-hdrplayer-app.sh`.
- [ ] **Step 6: Report** — `docs/YOUTUBE_4K_V7_PRESET_REPORT.md`, structured like `docs/KCHOREO_4K_PRESET_REPORT.md`: result table (Test, both yardsticks: v6, v7, v5, no-expansion decode, player rows), K-Choreo and fancam subsets from `test.json`'s per-pair objectives, share of Test windows that improve, the nine values against v6, the grids' held-out table, trim ablations, cost, limits (stage content only; PQ-derived SDR untested; Test now spent), reproduce commands. Update the README preset section with the result and how to select the preset (`--preset calibrated-v7-youtube` or the settings popup).
