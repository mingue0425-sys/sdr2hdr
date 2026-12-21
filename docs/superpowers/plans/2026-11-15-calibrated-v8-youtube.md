# calibrated-v8-youtube Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Search v6 + decode trim (tone × level) under a new master-referenced dark gate, freeze one candidate on Tune/Validation, score it once on a new 18-upload Test, and register `calibrated-v8-youtube` if it beats v6 and v7.

**Architecture:** A new per-scene metric (`DarkSlope`) is stored in the existing region-diagnostics dictionary, so no metric struct or JSON schema changes. `PresetStudy` gains a `dark-gate` phase (validates the metric on v6 and synthetic degradations, then writes v6's per-split limits), a fixed tone × level grid search gated by that file, and a second "beat" preset for objectives and the Test verdict. Data is a v3 manifest cut by a copy of the v2 window cutter.

**Tech Stack:** Swift 6 / XCTest / Metal (HDRCalibration, HDRCore), Python 3 + numpy (dataset scripts), ffmpeg/ffprobe.

**Spec:** `docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md`

## Global Constraints

- Every swift build/test: `export TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache` and `--cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`.
- Long runs set `HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache`.
- Search with `rg`, never `grep`. Multi-argument ffmpeg calls live in bash scripts with arrays (zsh does not word-split).
- Never open, decode or hash open-content Frozen media; `SEALED = {'rTyxh15BCsw', 'LdlEgjn61AE'}` stays.
- Test uploads: only ffprobe and stream copy until Task 8's `--phase test`. Never enumerate `data_video` broadly.
- No `git commit` unless the user asks (the v6/v7 work this builds on is itself uncommitted). Each task ends with a test checkpoint instead.
- Dark gate values, verbatim: band = master p1…p10 per scene; nits floor 0.01; ≥ 64 band samples; master denominator ≥ 0.25 log2; loss = |1 − slope|; gate = candidate ≤ v6 × 1.05 + 0.005 per split; crush backstop = no window with `blackCrushRatio` > 0.05; validation = value in ≥ 70% of Tune windows, and clipping at our band median lowers v6's pooled signed slope to ≤ 0.75 × v6's.
- Grid, verbatim: tone trim 0.25…1 step 0.05 (16) × level v6 × 1.000…1.300 step 0.025 (13) = 208; chroma trim 1; v6's seven curve values and mastering headroom.
- The gate is not revised again in this study, whatever it rejects.

## Review Focus

1. A scene whose master dark band is nearly flat (denominator < 0.25 log2) or tiny (< 64 samples) must be skipped, not scored as 0 or as ∞ → Task 1 test `testSkipsFlatOrSparseBand`.
2. A candidate whose pooled dark loss has no value (every window skipped) while v6 has one must be rejected, not passed → Task 3 test `testUnmeasurableDarkLossIsRejected`.
3. `dark-gate.json` written for a different manifest (hash mismatch) must make `search` refuse → Task 2 test `testDarkGateRefusesOtherManifest`.
4. Old result JSONs (`results/youtube-4k-v2/*.json`, rows without `pairDarkMetrics`) must still decode → Task 2 test `testRowWithoutPairDarkMetricsDecodes`.
5. `pEFzfapXrsY` with a PQ transfer must stay out of Test, and folder 8's incomplete `xQqRuXfHSi4` must never be chosen over folder 9's → Task 5 tests.

---

### Task 1: Dark slope metric

**Files:**
- Create: `Sources/HDRCalibration/DarkSlope.swift`
- Modify: `Sources/HDRCalibration/V2Metrics.swift` (in `evaluateScene`, next to `nearBlackContrastLoss`, ~line 107; add keys to `regionErrors`)
- Test: `Tests/HDRCalibrationTests/DarkSlopeTests.swift`

**Interfaces:**
- Produces:
  - `public enum DarkBandDegradation: String, Codable, CaseIterable, Sendable { case none, flatten, clip, stretch }`
  - `public enum DarkSlope { static func loss(reference: [Double], generated: [Double], p1: Double, p10: Double, degradation: DarkBandDegradation = .none) -> Double? }`
  - `DarkSlope.slope(reference:generated:p1:p10:degradation:) -> Double?` (signed). `loss` = |1 − slope|.
  - region keys: `"dark_slope_scored"` (1 or 0 per scene), and `"dark_slope_loss"`, `"dark_slope"` (signed), `"dark_slope_clip"` (signed, under `.clip`), each stored as value × scored (0 when skipped), so the existing averaging in `aggregate` stays correct. Flatten and stretch are exercised only in unit tests.
  - `extension V2MetricBreakdown { var darkSlopeLoss: Double?; func darkSlope(_ d: DarkBandDegradation = .none) -> Double?  /* key / scored, nil when scored == 0; only .none and .clip are stored */; var darkSlopeScoredShare: Double }`

Algorithm (fixes the choices the tests don't):
- Band = indices with p1 ≤ reference ≤ p10. Return nil if count < 64.
- r = log2(max(ref, 0.01)), g = log2(max(gen, 0.01)). Split the band at median(r): lower = r < median, upper = r ≥ median.
- denominator = median(r[upper]) − median(r[lower]); return nil if < 0.25.
- Degradation applies to g within the band, with c = median(g in band): flatten g' = c + (g − c)/2; clip g' = max(g, c); stretch g' = c + 2(g − c).
- slope = (median(g'[upper]) − median(g'[lower])) / denominator; return |1 − slope|.

- [ ] **Step 1: Write the failing tests** in `DarkSlopeTests.swift`:
  - `testGlobalGainIsZero`: ref = 200 values log-spaced from 0.1 to 5 nits, gen = ref × 3.7. Assert `loss(...)!` < 1e-9.
  - `testDegradationsAreDetected`: same ref, gen = ref, p1/p10 = min/max of ref. Assert flatten ≈ 0.5, clip > 0.3, stretch ≈ 1.0 (accuracy 0.05), none ≈ 0.
  - `testOverDarkenedIsTwoSided`: gen = ref^1.5 (in nits), so the slope is 1.5. Assert loss ≈ 0.5.
  - `testSkipsFlatOrSparseBand`: 63 samples gives nil; 200 samples all at 0.3 nits gives nil.
  - `testSceneStoresScoredAndLoss`: build a `V2MetricBreakdown` through `V2MetricsEvaluator.aggregate` of two breakdowns, one with keys scored 1, loss 0.2 and slope 0.8, one with scored 0 and zeros. Assert `darkSlopeLoss` == 0.2, `darkSlope()` == 0.8 and `darkSlopeScoredShare` == 0.5. Build the breakdowns with the existing test helper, or with `zeroMetric` plus edited `luminanceRegionErrors`.
- [ ] **Step 2: Run** `swift test <flags> --filter DarkSlopeTests`. Expected: FAIL, `DarkSlope` not defined.
- [ ] **Step 3: Implement** `DarkSlope.slope`/`loss` and the extension in `DarkSlope.swift`. In `evaluateScene`, compute the slope (`.none` and `.clip`) with `refPercentiles.p1` and `p10` on `pairedReference` and `pairedGenerated`, and add the four keys to `regionErrors`.
- [ ] **Step 4: Run** the whole calibration suite, `swift test <flags> --filter HDRCalibrationTests`. Expected: all PASS; the objective is unchanged because region keys are not weighted.

### Task 2: Per-window dark metrics and the `dark-gate` phase

**Files:**
- Modify: `Sources/HDRCalibration/PresetStudy.swift` (`Row` ~line 190, `evaluate` ~line 420, `runCLI` switch, usage string)
- Create: `Sources/HDRCalibration/PresetStudyDarkGate.swift`
- Test: `Tests/HDRCalibrationTests/PresetStudyDarkGateTests.swift`

**Interfaces:**
- Consumes: Task 1's `DarkBandDegradation`, `V2MetricBreakdown.darkSlopeLoss(_:)`, `darkSlopeScoredShare`.
- Produces:
  - `public struct PairDarkMetrics: Codable, Sendable { var darkSlopeLoss: Double?; var darkSlopeScoredShare: Double; var blackCrushRatio: Double }`
  - `Row.pairDarkMetrics: [String: PairDarkMetrics]?`, optional so old JSON decodes; filled in `evaluate` from `absolute.videos`.
  - `public struct DarkGate: Codable, Sendable { var manifestSHA256: String; var anchor: String; var tuneLoss: Double; var validationLoss: Double; var multiplier = 1.05; var offset = 0.005; var crushBackstop = 0.05; func limit(split: String) -> Double }`
  - `public struct DarkMetricValidation: Codable, Sendable { var tuneCoverage: Double; var anchorLoss: Double; var anchorSlope: Double; var anchorClipSlope: Double; var plainDecodeLoss: Double?; var plainDecodeSlope: Double?; var anchorSlopeAtLeastOne: Bool; var passed: Bool; var reasons: [String] }`
  - `static func validateDarkMetric(anchorTune: Row, plainTune: Row) -> DarkMetricValidation`. Coverage = share of `anchorTune.pairDarkMetrics` with `darkSlopeScoredShare > 0`. It passes when coverage ≥ 0.70 and `anchorClipSlope ≤ 0.75 × anchorSlope`. `anchorSlopeAtLeastOne` is reported, not gated, and the phase logs it prominently.
  - `static func loadDarkGate(_ url: URL, manifestURL: URL) throws -> DarkGate`. Throws `CalibrationError.invalidManifest` on a hash mismatch, using `DatasetV2.sha256(url:)`.
  - Phase `dark-gate`: prepare Tune and Validation; evaluate the anchor and `decode-at-reference-white` on both. Write `dark-metric-validation.json` always, and `dark-gate.json` only when the validation passes; otherwise log "dark metric failed validation: …" and exit non-zero.

- [ ] **Step 1: Failing tests:**
  - `testRowWithoutPairDarkMetricsDecodes`: encode a `Row`, delete the `pairDarkMetrics` key from the JSON object, and decode it again. Assert `pairDarkMetrics == nil`.
  - `testValidationPassesAndFails`: synthetic rows whose metrics carry the region keys and `pairDarkMetrics`. With 8 of 10 windows scored, slope 0.6 and clip slope 0.4, it passes, with `anchorSlopeAtLeastOne == false`. With 6 of 10 it fails, and `reasons` contains "coverage". With clip slope 0.5 (> 0.45) it fails, and `reasons` contains "clip". Slope 1.1 sets `anchorSlopeAtLeastOne`.
  - `testDarkGateLimit`: tune 0.20 gives limit 0.215.
  - `testDarkGateRefusesOtherManifest`: write a gate with hash "00"; `loadDarkGate` throws.
  - `testOptionsParseDarkGatePhase`: `parse(["--output-dir","o","--phase","dark-gate"])` succeeds.
- [ ] **Step 2: Run** `swift test <flags> --filter PresetStudyDarkGateTests`. Expected: FAIL.
- [ ] **Step 3: Implement** the types, `pairDarkMetrics` in `evaluate`, the phase, and the usage string.
- [ ] **Step 4: Run** `swift test <flags> --filter "PresetStudy"`. Expected: all PASS.

### Task 3: Grid search under the dark gate, with a beat anchor

**Files:**
- Modify: `Sources/HDRCalibration/PresetStudy.swift` (`Options`, `parse`, `search`, `tuneRejections`, `validationRejections`)
- Test: `Tests/HDRCalibrationTests/PresetStudyTests.swift`

**Interfaces:**
- Consumes: Task 2's `DarkGate`, `loadDarkGate`, `Row.pairDarkMetrics`.
- Produces:
  - Options: `searchGrid: Bool` (`--grid tone-level`; any other value throws), `darkGatePath: String?` (`--dark-gate FILE`), `beat: String?` (`--beat PRESET`, resolved via `anchorRow`).
  - `static func toneLevelGrid(anchor: PresetStudyShape) -> [PresetStudyShape]`: 208 shapes, IDs `grid_t{tone×100}_l{level×1000}` (e.g. `grid_t075_l1100`).
  - `tuneRejections(_:baseline:liftBaseline:label:darkGate:beat:)` and `validationRejections(...)` with `darkGate: DarkGate? = nil, beat: Row? = nil`; existing call sites behave exactly as before when both are nil.
  - `static func validationShortlist(_ passing: [Row]) -> [Row]`: the best two by Tune absolute for each distinct `shape.toneTrim`.

Rules (verbatim from the spec):
- With `darkGate`, the black-crush-vs-anchor clause is replaced by two checks:
  - "dark slope": the row's `darkSlopeLoss()` is nil, or exceeds `darkGate.limit(split:)`;
  - "black crush backstop": any `pairDarkMetrics` value has `blackCrushRatio` > `crushBackstop`.
  - Validation's "hard safety gate" keeps clipping and invalid samples, and swaps crush for the same two checks.
- With `beat`, using the existing `objectiveReason`/`shapeReason` with the beat's `anchorLabel` (for example "v7"):
  - Tune also needs shape < the beat row's shape;
  - Validation also needs both objectives < the beat row's.
- With `searchGrid`: run the 208 grid shapes only (no seeds, global or local). The Validation set is `validationShortlist`, not the top 8. The selection reason names the shortlist.
- `search` with `--beat` evaluates the beat preset as a baseline row `<label>-youtube` (built by `anchorRow`) on both splits. It refuses `--grid` without `--dark-gate`.

- [ ] **Step 1: Failing tests:**
  - `testToneLevelGrid`: 208 shapes; all `chromaTrim == 1`; the curve values and `masteringHeadroom` equal v6's; the tone set is {0.25, 0.30, …, 1.00}; level ratios run 1.000…1.300 in steps of 0.025; one shape equals `seed_21` within 1e-5 (tone 0.75, level v6 × 1.1).
  - `testDarkGateReplacesCrushClause`: a row with crush above the anchor's but dark loss ≤ limit and every window ≤ 0.05 has no "black crush" reason. The same row with one window at 0.06 gets "black crush backstop". With dark loss 0.3 against limit 0.215 it gets "dark slope".
  - `testUnmeasurableDarkLossIsRejected`: dark loss nil gives "dark slope".
  - `testBeatAddsObjectiveReasons`: on Validation, a row better than v6 but worse than v7 gets "Validation objective is not better than v7".
  - `testValidationShortlistTwoPerTone`: 3 tones × 4 rows gives 6 rows, the two lowest Tune absolute for each tone.
  - `testBeatRowIsReallyV7`: `anchorRow("calibrated-v7-youtube").shape` has `toneTrim` 0.043879293 and `chromaTrim` 0.9281699, and its `outputLevel` is 4.3437433 (accuracy 1e-6).
  - `testOptionsParse` extended: `--grid tone-level --dark-gate g.json --beat calibrated-v7-youtube`; `--grid foo` throws.
- [ ] **Step 2: Run** `swift test <flags> --filter PresetStudyTests`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test <flags> --filter PresetStudy`. Expected: all PASS, and the existing v7 tests are unchanged.

### Task 4: Test phase against two presets

**Files:**
- Modify: `Sources/HDRCalibration/PresetStudy.swift` (`test`, `successCriterion`, `verdict`)
- Test: `Tests/HDRCalibrationTests/PresetStudyTests.swift`

**Interfaces:**
- Consumes: Task 3's `Options.beat`.
- Produces:
  - `successCriterion(anchor:beat:)`: with a beat, the text says "below calibrated-v6-youtube's and below calibrated-v7-youtube's on both yardsticks … pooled over all Test windows".
  - The verdict uses the beat's label (`CANDIDATE_BEATS_V7` / `CANDIDATE_DOES_NOT_BEAT_V7`) and needs both rows beaten on both yardsticks.
  - `test` adds the row `v7-youtube` and the reported row `candidate-youtube-area`, with area-aware highlights on and skin off (the player's defaults), plus `v7-youtube-area`.
  - `TestReport` gains `candidateOverBeatByPair: [String: Double]?`.

- [ ] **Step 1: Failing tests:**
  - `testBeatCriterionAndVerdict`: the criterion text contains both preset names. `verdict(anchor:"calibrated-v6-youtube", beat:"calibrated-v7-youtube", wins:true)` == "CANDIDATE_BEATS_V7".
  - `testVerdictNeedsBothRows`: a pure helper `static func beatsAll(_ c: Row, _ rows: [Row]) -> Bool`, tested with a candidate that beats v6 on both yardsticks but loses to v7 on shape. Assert false.
- [ ] **Step 2: Run** the filter. Expected: FAIL.
- [ ] **Step 3: Implement.** Without `--beat`, the behaviour is byte-for-byte the old one.
- [ ] **Step 4: Run** `swift test <flags> --filter PresetStudy`. Expected: PASS.

### Task 5: v3 manifest (windows and splits)

**Files:**
- Create: `dataset/acquisition/youtube-4k-v3/cut_windows.py` (a copy of v2's, changed as below), `dataset/acquisition/youtube-4k-v3/test_cut_windows.py`
- Output: `data_video/youtube-4k-v3/manifest.json` and windows

**Interfaces:**
- Produces a manifest in the v2 format (`version: 3`). Tune and Validation reuse v2's window files by relative path (`../youtube-4k-v2/...`), the way v2 reused `../kchoreo-4k/`. Only new uploads are cut.

Changes from v2's `cut_windows.py`:
- `FOLDERS` = `data_video/4K` + `_2` … `_9`.
- `V2_MANIFEST = 'data_video/youtube-4k-v2/manifest.json'`. Every upload in it keeps its split, except v2 Test uploads, which go to `SPENT` and are excluded entirely.
- `NEW_TUNE = ['zWpnFNYlggE', 'Ozi4u1URmYY', '7QXvVPpMtAU', 'QIVkHVAEoXA', 'j99uPnmEtXo', '5nlao6CYwNg']`, `NEW_VALIDATION = ['d7s-2eLvT8Q']`.
- `TEST = [the 18 IDs from the spec, pEFzfapXrsY included]`. The transfer probe was run on 2026-11-15 (all 25 new uploads `arib-std-b67`) and is recorded as a comment. The cutter does not probe, so `--check` opens no media.
- `LEFT_OUT = {'tHd-f13W7v8', 'OU56KwZcua4'}`.
- `contentFamily`: `'K-Choreo'` if the uploader is `KBS Kpop` or `KBS WORLD TV`, else `'YouTube HLG fancam'`. `source()` already picks the latest complete copy, so folder 9's `xQqRuXfHSi4` wins over folder 8's partial one.
- `SEALED` is unchanged.

- [ ] **Step 1: Failing tests** (`python3 -I -m pytest dataset/acquisition/youtube-4k-v3/test_cut_windows.py`):
  - `test_split_table`: Test has 18 IDs; Tune includes the 6 new ones; Validation includes `d7s-2eLvT8Q`; no v2 Test ID is in any split; `SEALED` and `LEFT_OUT` are disjoint from the table.
  - `test_content_family`: `KBS WORLD TV` gives K-Choreo; `ITZYMIDZY` gives YouTube HLG fancam.
  - `test_latest_complete_copy` (temp dirs): folder 8 has a 10-byte HDR part and folder 9 a 100-byte one, so `source()` returns folder 9.
  - `test_check_opens_no_media`: `--check` runs with ffprobe/ffmpeg patched to raise.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement** the changes.
- [ ] **Step 4: Run** the tests (PASS), then `python3 -I dataset/acquisition/youtube-4k-v3/cut_windows.py "$PWD" --check`, then the real cut. Expected: the split counts printed and "N pairs"; Test windows are only stream-copied.

### Task 6: Ceiling check

**Files:**
- Create: `dataset/analysis/ceiling_check.py`, `dataset/analysis/test_ceiling_check.py`
- Output: `dataset/analysis/ceiling-check-v1.json`

**Interfaces:**
- Consumes the cached Tune frames `.build/tmp/youtube-trim-fit/<id>_{hdr,sdr}_<k>.npy` and imports `decode_v2`, `inv_oetf`, `code_luma`, `saturation` and the grid evaluation from `fit_youtube_trim.py` (import by path with `importlib`, `-I` safe).
- Produces JSON rows `{name, luminance, chroma}` for: `decode`, `decode+trim-v1`, `grid33x9-pooled-in-sample`, `grid33x9-per-upload`, and `trim-v1+per-upload-gain`; and `adaptiveLevelIsLead: bool`, true if the per-upload gain row removes more than 25% of the `decode+trim-v1` luminance error.
- The error measure is the same as the fit's: mean |log2| luminance and chroma, code luma > 0.03, equal weight per upload.

- [ ] **Step 1: Failing test**: on synthetic arrays where the HDR equals decode × 2^0.3 per upload, the per-upload gain row is about 0 and `adaptiveLevelIsLead` is true.
- [ ] **Step 2: Run** `python3 -I -m pytest dataset/analysis/test_ceiling_check.py`. Expected: FAIL.
- [ ] **Step 3: Implement**, reusing the fit script's solver with 33 × 9 knots.
- [ ] **Step 4: Run** the test (PASS), then `python3 -I dataset/analysis/ceiling_check.py "$PWD"`. Expected: the JSON is written and the five rows print. If the cache is missing, stop and report; do not re-decode without asking.

### Task 7: Dark gate, search and check on Tune/Validation

**Files:**
- Create: `scripts/youtube-4k-v3-search.sh` (modelled on `scripts/youtube-4k-v2-search.sh`)
- Output: `results/youtube-4k-v3/{dark-metric-validation,dark-gate,search,check}.json`, `selected.json`, logs

- [ ] **Step 1:** Every call takes `--manifest data_video/youtube-4k-v3/manifest.json --output-dir results/youtube-4k-v3`. The script runs `--phase dark-gate --anchor calibrated-v6-youtube` and stops if the exit code is non-zero.
  - Then it runs `--phase search --grid tone-level --dark-gate $out/dark-gate.json --anchor calibrated-v6-youtube --beat calibrated-v7-youtube`.
  - Then it runs `--phase check --candidate $out/selected.json --anchor calibrated-v6-youtube`.
- [ ] **Step 2:** Run the `dark-gate` phase alone first (in the background). **If it failed: stop.** Report the validation JSON to the user; the metric is not tuned and retried (spec, "No second revision"). If `anchorSlopeAtLeastOne` is true, tell the user before the search, because the tone trim could then only fail the gate.
- [ ] **Step 3:** Run search and check in the background (about 1–2 h; Tune and Validation are now 21 windows larger, so watch for IOSurface error -6662, and if it appears, stop and report). Before reading any selection, compare per-window absolute objectives on windows shared with v2 against `results/youtube-4k-v2/search.json`:
  - `v6-youtube` against v2's anchor rows;
  - `v7-youtube` against v2's `local_025`;
  - `grid_t075_l1100` against v2's `seed_21`.
  
  They must agree to within 1e-6 relative. A mismatch means stop and report.
- [ ] **Step 4:** Summarise the following for the user:
  - the dark validation;
  - how many grid points pass;
  - where `grid_t075_l1100` (`seed_21`) lands;
  - the selected point;
  - Validation absolute and shape against v6 and v7;
  - per-window ratios.
  
  **Checkpoint: the user confirms before Test is read.**

### Task 8: Test (one shot), sheets, report

**Files:**
- Create: `scripts/youtube-4k-v3-test.sh` (modelled on `scripts/youtube-4k-v2-test.sh`), `docs/YOUTUBE_4K_V8_PRESET_REPORT.md`
- Output: `results/youtube-4k-v3/test.json`, `data_video/youtube-4k-v3/test-opened.json`

- [ ] **Step 1:** Run `--phase test --candidate results/youtube-4k-v3/selected.json --anchor calibrated-v6-youtube --beat calibrated-v7-youtube` once. Expected: a verdict line, and the seal file exists. A second run must refuse.
- [ ] **Step 2:** If the verdict is `CANDIDATE_BEATS_V7`, do Task 9 now, since the sheets need a named preset. Then run `COMPARE=calibrated-v8-youtube OUT=.build/tmp/youtube-preset-sheets-v8 scripts/render-youtube-preset-sheets.sh` and inspect two sheets at full size for banding, dark noise and skin hue. If the verdict is `CANDIDATE_DOES_NOT_BEAT_V7`, skip sheets and Task 9.
- [ ] **Step 3:** Write the report in the v7 report's structure:
  - Result table;
  - what the preset is;
  - the dark gate and its validation;
  - the ceiling check;
  - data;
  - the decision trail;
  - cost (same kernel as v7);
  - limits;
  - reproduce.
  
  Also state the post-hoc nature of the gate change and that all 18 Test uploads are spent.

### Task 9: Register `calibrated-v8-youtube`

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (after `calibratedV7YouTube`), `Sources/HDRCore/HDRPresetResolver.swift` (lines 10, 30–35, 41, 46), `Sources/HDRPlayer/PlayerOptions.swift` (doc comment ~line 85)
- Test: `Tests/HDRPlayerTests/YouTubePresetTests.swift`, `Tests/HDRCoreTests/YouTubeTrimTests.swift:42`

**Interfaces:**
- Consumes `results/youtube-4k-v3/selected.json` (its values go in verbatim, the way `calibratedV7YouTube` holds `local_025`'s).
- Produces `HDRConfiguration.calibratedV8YouTube` and the preset name `calibrated-v8-youtube`. It is in `youtubeTrimPresets`, so under `youtube-hlg-v2` it is itself, under `youtube-hlg` it is v6, and under any other decode it is v5, the same as v7.

- [ ] **Step 1: Failing tests**, mirroring the `experimental-youtube-tone-trim` tests at `YouTubePresetTests.swift:124-170`:
  - resolution under each decode;
  - the SDR fallback drops level and trim;
  - add the name to the trimmed list in `YouTubeTrimTests`.
- [ ] **Step 2: Run** `swift test <flags> --filter "YouTubePresetTests|YouTubeTrimTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** The player default stays `calibrated-v6-youtube`; changing it is the user's call after the report.
- [ ] **Step 4: Run** the full suites: `swift test <flags>` (core, player, calibration). Expected: all PASS. Then rebuild the app with `scripts/make-hdrplayer-app.sh`.
- Runs only when Task 8's verdict is `CANDIDATE_BEATS_V7` (called from Task 8 Step 2).
