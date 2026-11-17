# calibrated-v10-youtube Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Apply a fixed pair-quality rule to every split, fit youtube-hlg-lut-v2 (new luminance plus three colour forms), run it in the shader and the CPU twin, search tone × level on a filtered Tune/Validation, freeze one or two candidates, score them once on the 18-upload v10 Test, and register the passing one as `calibrated-v10-youtube` (opt-in).

**Architecture:** Data hygiene comes first: a Python dark-bias check (`v10_pair_quality.py`) runs on window frames, using aligner offsets that a new `preset-study --phase window-offsets` records because nothing stores them today, and its result filters the manifests. The table is fitted in Python (`fit_youtube_lut_v2.py`) and emitted into Swift and Metal. Function constant 1 becomes a `uint` selector, so v1 and the three v2 forms share one binary, and forms (ii)/(iii) run a colour step after `kBT709ToBT2020 * expanded` on GPU and CPU. The shader and the cost check come before any search, because the study scores through the GPU. `PresetStudy` then gains:
- per-table restoring factors;
- a reported colour yardstick;
- a search across forms with the fixed selection rule and two frozen shapes;
- a single two-candidate Test;
- JSON-Lines progress files, so every long phase resumes instead of restarting.

The eye-stage tools (Display P3 sheets, a blind A/B in HDRPlayer) come after the Test.

**Tech Stack:** Swift 6 / XCTest / Metal (HDRCore, HDRCalibration, HDRPlayerKit, HDRSample, HDRBenchmark), Python 3 + numpy (unittest), ffmpeg/ffprobe.

**Spec:** `docs/superpowers/specs/2026-11-16-calibrated-v10-youtube-design.md`. Read it before any task; where this plan and the spec disagree, the section "Deviations from the spec" at the end says why.

## Global Constraints

**Commands**
- Every Swift build or test:
  `CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache swift <build|test> --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`,
  after `export TMPDIR=$PWD/.build/tmp/`. Below, `<flags>` means those three `--…-path` options. Write them out in full: zsh does not word-split a variable.
- Run scripts set `HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache`.
- Python is run as `python3 -I`. Use only what is installed (numpy; scipy only if `python3 -I -c "import scipy"` succeeds, and no task needs it).
- Python tests are unittest files run as `python3 -I path/test_x.py`. They load sibling modules with `sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))`, as `test_fit_youtube_lut.py` does.
- Search with `rg`, never `grep`. zsh does not word-split variables, so multi-argument ffmpeg calls go in a bash script with arrays or in a Python argument list.

**Where files go**
- Nothing is installed, downloaded or written outside the repository. Temporary files go under `.build/tmp/`.
- Never open, decode, hash or play sealed or holdout media.
- Never list `data_video/` recursively. Never look into `data_video/4K` or `data_video/HDR_SDR_pairs_4K_*`.

**The v10 Test media** (`data_video/youtube-v10-sections/`)
- Before Task 19, the only code that may decode anything there is the pair-quality check exactly as Task 5 runs it: 3 frames per window, numbers only, no picture written, no preset output, no score.
- Before Task 19, no task may list, probe or score anything there.
- One exception, listed under Deviations: the Test manifest builder (`dataset/acquisition/youtube-v10/build_manifest.py`) may read `manifest.json` and glob the `*/record.json` metadata files, as it does today. It opens no media.
- The one-shot Test runs exactly once, in Task 19, after gate (c).

**Code rules**
- If a task edits `FrameIO.swift`, `ProxyTemporalProvenance.swift`, `MetadataProbe.swift`, `V4DatasetAudit.swift` or `ProxyFrameCache.swift`, update the pin `ProxyFrameCache.decoderSourceDigest`; a test prints the new value. No task here plans to edit them.
- At most 16,384 IOSurface-backed pixel buffers per process. Never hold two passes of prepared pairs at once: one split at a time, released before the next.
- The player default (`PlayerOptions.defaultPreset = "calibrated-v6-youtube"`) and `HDRPresetResolver.productionDefault` (`"calibrated-v5"`) do not change in this plan. v10 is registered as opt-in until the owner decides.

**Fixed numbers, verbatim from the spec**
- Pair quality:
  - dark bias = mean (pred − actual) × 255 over 3 channels, on pixels with HLG code luma (BT.2020) < 0.15, excluding pixels black in both renditions;
  - fail if |dark bias| > 4.5;
  - fallback: share8 > 0.54 when there are < 500 dark pixels;
  - "unchecked" if < 3 frame pairs survive correlation ≥ 0.9;
  - frames at 2.25 / 5.25 / 8.25 s of HLG content time, 256×144 area downscale, limited → full range (bt709 matrix for SDR, bt2020 for HLG);
  - conversion: three 17³ HLG→SDR tables, 64³ cells, upload weight 1e5, ridge 1, smooth 10. Tune uses louoSound; Validation and Test use the version frozen from the 31 sound Tune uploads;
  - the Test needs at least 15 uploads.
- Table:
  - layout: index (r·17+g)·17+b, knot k at k/16;
  - luminance = row 7 (L1 IRLS 6 steps, weights 1/max(|r|, 0.01), ridge 1, smooth 10, near-white constraint, clip [−1, 0.5], shift so the max is 0);
  - form (iii) = (dT, dP), T = Ct/2: L1 IRLS 6 steps, weights 1/max(|r|, 1/720), ridge 1, smooth 10, knots with every index ≤ 1 carry no colour, Display P3 limit at the output;
  - rival (ii) = log2 scale of (Ct, Cp), clip [−1, 0.5];
  - rival (i) = the candidate file's `chroma`.
- Constraints:
  1. Tetrahedral colour blend with diagonal knots 0: held-out colour of the uncapped fit (`tetra`) rises by at most 0.06 over the measured unconstrained fit (recorded 5.376), and the 1024-step grey ramp < 0.01 ΔE ITP. Fallback: smoothstep saturation ramp 0 → 0.05 (`ramp`), same acceptance. If both miss, drop (iii).
  2. Cap 720·|(dT, dP)| ≤ 30 per knot, costing ≤ 1% against the uncapped fit of the same blend: (`tetra_cap30` − `tetra`) / `tetra` (or the `ramp` pair). Otherwise 40, kept and reported.
  3. Near-white and rays-from-black checks, at tones 0.95 and 1 and at the frozen tone.
  4. Through the curve at tone 0.95 and level 6.8148537: (iii) gains ≥ 12.8% over (i), (ii) gains ≥ 7.6%.
- Colour step:
  - nits at SDR white 203.30556;
  - ICtCp; add (2·dT, dP) or scale;
  - back, then rescale to the luminance before the step;
  - Display P3 limit toward neutral at constant luminance;
  - on only when the trim is effective.
- Search:
  - grid: tone 0.25…1 step 0.05 × level v6 × 1.000…1.300 step 0.025 (208), with rival (i);
  - shortlist: best two per tone (at most 32), evaluated under each carried form on Tune and Validation;
  - gates: v9's, anchored on v6, with the re-derived dark gate (candidate ≤ v6 × 1.05 + 0.005); `--beat calibrated-v9-youtube`.
- Selection:
  - per form, the qualifying row with the lowest Validation absolute objective;
  - start from rival (i);
  - (iii) replaces it if its Validation colour is ≥ 8% lower and its absolute objective ≤ +0.0015; otherwise apply the same test to (ii);
  - if no (i) row qualifies, the lowest objective among the other forms wins;
  - if no row of any form qualifies, the study stops.
- Test criterion: per candidate, pooled over all Test windows, below v6 and below v9 on absolute and on shape. Uploads above 1.25 × v9 are reported, not gated.
- Cost: HDRBenchmark 3840×2160, 120 frames, median of two runs. Target +1.0 ms over v9 (4.48 ms); +1.5 ms (4.98 ms) accepted.

**Heavy runs**
- One heavy process at a time (8 GB Mac): one `preset-study`, or one `swift test`/`swift build`, or one Python fit, or one ffmpeg batch. Never two.
- Before every long run:
  1. `sysctl vm.swapusage`: if `used` is above 1024M, do not start; report the number and STOP for the owner. A swapped run was 12× slower.
  2. `df -h .`: if less than 3 GB is free, do not start; STOP.
  3. Nothing else may run beside it.
- Every long run tees its log into its results folder.

**Resumability**
- Every long run writes its outputs incrementally:
  - Swift phases: a JSON-Lines `*.progress.jsonl` (Task 3);
  - Python runs: one small JSON per finished unit under `.build/tmp/`.
- A restarted agent re-runs the same command (with `--resume` for Swift phases; the scripts add it). Finished rows, windows or folds are skipped.
- A progress file whose header does not match (manifest hash, options, table hash) is refused. The agent then STOPs rather than deleting it.

**Commits**
- Commits: one local commit per task by explicit path (never `git add -A`); never push; every message ends with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Each task ends with a local commit of its own files, by explicit path. Never `git add -A` or `git add .`. Never push.
- Subject style as in `git log`: `feat(core): …`, `feat(calibration): …`, `feat(player): …`, `eval: …`, `tools: …`, `docs: …`.
- Every message ends with the line `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. Use this form:
  ```
  git add <path> <path> …
  git commit -m "$(cat <<'EOF'
  <subject>

  <one-paragraph body>

  Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>
  EOF
  )"
  ```
- Result JSON over 5 MB is never committed uncompressed. Commit `X.json.xz` made with `python3 -I -c "import lzma,shutil,sys; shutil.copyfileobj(open(sys.argv[1],'rb'), lzma.open(sys.argv[1]+'.xz','wb',preset=9))" X.json`.
- `*.progress.jsonl` files are not committed.

**Writing**
- Final written conclusions for the owner are in plain Korean. Code, commit messages and repository documents are in English.

## Review Focus

1. **The Test is read once.** A second `--phase test` is refused whenever `test-opened.json` exists, even with new candidate files. `--resume-sealed` only completes missing rows of the same sealed run, with candidate SHA-256s checked against the seal. → Task 15: `testSecondRunIsRefusedEvenWithOtherCandidates`, `testResumeSealedRefusesAChangedCandidateFile`, `testResumeSealedRefusesWhenTheReportExists`.
2. **Offsets have the right sign.** Tune and Validation windows use t_sdr = t_hlg + hdrFirst − coarseOffset − sdrFirst. Test windows use t_sdr = t_hlg − sdrMinusHDRStartSeconds. Aligner-rejected windows give no frames. → Task 2: `test_sdr_seconds_tune_uses_the_aligner_offset`, `test_sdr_seconds_test_uses_the_manifest_offset`, `test_rejected_windows_give_no_frames`; Task 3: `testSDRContentSecondsUsesTheAlignerOffset`.
3. **Grey stays grey, and v9 is unchanged.**
   - Every v2 form adds < 0.01 ΔE ITP of colour along the 1024-step grey ramp, on CPU and GPU. → Task 10 `testGreyRampAddsNoColour`, Task 11 `testGPUGreyRampAddsNoColour`.
   - v9's CPU and GPU outputs are bit-for-bit what they were before this plan, from goldens captured before any edit. → Task 10 `testV9IsBitForBitUnchanged`, `testV9GPUIsBitForBitUnchanged`.
4. **Selection rule.** The margins are 8% colour and +0.0015 objective. (iii) is tested before (ii). `rival-709.json` is written only when the selected row is not rival (i). With no (i) row qualifying, only one shape is frozen; with no row at all, nothing is frozen. → Task 14 `SelectionTests`.
5. **Resume is safe.** A header mismatch refuses; a truncated last line is ignored; done rows are skipped. → Task 3 `PresetStudyProgressTests`, Task 14 `PresetStudyResumeTests`.

## Execution notes

- **Fresh agent per task.** Each task lists everything it consumes. Each leaves the tree building with its tests green, and is reviewed before the next starts.
- **Order.** Tasks run in number order.
- **Parallel.** None.
  - The only candidate shape (a pure Python fit beside a Swift task that is not building) does not occur here. The one long Python fit, Task 9, needs Task 8 before it, and Task 10 must build right after it.
  - All tasks run sequentially.
- **Owner gates.** Tasks 1 (a), 6 (b, conditional), 18 (c) and 25 (d). Each ends with "STOP: wait for the owner". Their summary is the agent's final message, in plain Korean. A gate writes no file unless its task says so.
- **Swift test command**, used throughout:
  `TMPDIR=$PWD/.build/tmp/ CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache swift test <flags> --filter <Name>`.
  A full `swift test <flags>` run takes about 10–15 min (the 65³ peak sweeps). It is a heavy process.

## File map

| Path | Task | Role |
|---|---|---|
| `dataset/analysis/v10_pair_quality.py`, `test_v10_pair_quality.py` | 2 | rule, frozen conversion, window frames, resume cache |
| `dataset/analysis/youtube-hlg-to-sdr-v1.json` | 2 | frozen Tune HLG→SDR conversion (31 sound uploads) |
| `Sources/HDRCalibration/PresetStudyProgress.swift` | 3 | JSON-Lines progress (all long phases) |
| `Sources/HDRCalibration/PresetStudyWindowOffsets.swift` | 3 | `--phase window-offsets` |
| `results/youtube-lut-v2/window-offsets.json` | 4 | aligner offsets, youtube-4k-v3 Tune/Validation |
| `dataset/analysis/v10-pair-quality-v1.json` | 2, 5 | pair-quality record for every split |
| `dataset/acquisition/youtube-4k-v10/build_manifest.py` (+ test) | 7 | filtered Tune/Validation manifest |
| `data_video/youtube-4k-v10/manifest.json` | 7 | filtered manifest (no Test) |
| `dataset/acquisition/youtube-v10/build_manifest.py` (+ test) | 7 | `--pair-quality`, `--spares` |
| `dataset/analysis/fit_youtube_lut_v2.py`, `test_fit_youtube_lut_v2.py` | 8 | fit, constraints, checks, Swift fixtures |
| `dataset/analysis/youtube-hlg-lut-v2.json`, `youtube-hlg-lut-v2-fit.json` | 9 | table record; LOUO constraint record |
| `dataset/analysis/emit_youtube_lut.py`, `test_emit_youtube_lut.py` | 10 | v2 mode |
| `Sources/HDRCore/YouTubeTrimLUTV2.swift` | 10 | generated tables |
| `Sources/HDRCore/HDRConfiguration.swift`, `ColorManagement.swift`, `HDRReference.swift` | 10, 21, 26 | enum cases, CPU twin, presets |
| `Sources/HDRCore/Shaders/SDRToHDR.metal`, `MetalContext.swift`, `HDRProcessor.swift` | 11 | GPU |
| `Tests/HDRCoreTests/YouTubeTrimLUTV2Tests.swift`, `YouTubeTrimLUTV2GPUTests.swift` | 10, 11 | |
| `Sources/HDRBenchmark/main.swift`; `results/youtube-lut-v2/cost.json` | 12 | `--youtube-trim-table`; cost |
| `Sources/HDRCalibration/PresetStudy.swift`, `Models.swift`, `V2Metrics.swift`, `ColourYardstick.swift` | 13–15 | study |
| `Sources/HDRCalibration/PresetStudySelection.swift`, `PresetStudyTestReport.swift` | 14, 15 | selection rule; two-candidate Test |
| `Tests/HDRCalibrationTests/…` (named per task) | 3, 13–15 | |
| `scripts/youtube-lut-v2-search.sh`, `scripts/youtube-v10-lut-test.sh` | 16 | runs |
| `results/youtube-lut-v2/` (`dark-gate*.json`, `search.json.xz`, `check.json`, `selected.json`, `rival-709.json`, `frozen.json`, `test.json`, logs) | 17–19 | records |
| `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md` | 20, 26 | report |
| `Sources/HDRCore/HDRPresetResolver.swift`, `Tests/HDRCoreTests/YouTubeV10PresetTests.swift`, `Tests/HDRPlayerTests/YouTubePresetTests.swift` | 21, 26 | registration |
| `Tests/HDRCoreTests/TrimTestSupport.swift`, `Tests/HDRCoreTests/YouTubeV9PresetTests.swift` | 21 | shared `observedPeak` (moved, not copied) |
| `Sources/HDRSample/AreaSheet.swift`, `main.swift`; `scripts/append_master_panel.py` (+ test); `scripts/pick_v10_sheet_windows.py` (+ test); `scripts/render-youtube-preset-sheets.sh` | 22 | P3 sheets |
| `Sources/HDRPlayer/BlindABSession.swift`, `PlayerOptions.swift`, `HDRMetalView.swift`, `PlaybackController.swift`, `HDRPlayerApp.swift`; `Tests/HDRPlayerTests/BlindABSessionTests.swift`, `PlayerLogicTests.swift`; `scripts/blind-ab.sh` | 23 | blind A/B |
| `README.md` | 26 | v10 section |

---

### Task 1: Gate (a), disk

Done 2026-11-17: 12 GiB free, nothing deleted (controller ruling, ledger).

**Files:** none written. **Long run:** none. **Gate:** (a).

- [ ] **Step 1:** Run `df -h .` and `du -sh .build/tmp/*/ .build/proxy-cache results 2>/dev/null | sort -h`. Do not list anything under `data_video/`.
- [ ] **Step 2:** Estimate what v10 adds:
  - proxy cache: the filtered manifest reuses the v3 window files; budget 1 GB;
  - results JSON: about 30 MB;
  - Test proxies: about 0.5 GB;
  - spares, if any: about 190 MB per upload (`fetch-record.json`, 3.41 GB / 18).
- [ ] **Step 3:** Write the owner a summary in plain Korean:
  - free space;
  - each `.build/tmp/` subfolder with its size;
  - a proposed deletion list. Spike caches such as `.build/tmp/v10-peek-qa/` are candidates. `.build/tmp/youtube-trim-fit/` is never on it: the fits need it.
  Delete nothing.
- [ ] **Step 4: STOP: wait for the owner.** Delete exactly what the owner approves (`rm -rf <approved path>`), then run `df -h .` again and report the result. No commit.

### Task 2: Pair-quality rule and the frozen Tune conversion (Python)

**Files:**
- Create: `dataset/analysis/v10_pair_quality.py`, `dataset/analysis/test_v10_pair_quality.py`
- Output: `dataset/analysis/youtube-hlg-to-sdr-v1.json`, `dataset/analysis/v10-pair-quality-v1.json` (section `tuneCached`)

**Long run:** none; `freeze` and `tune-cached` take about 1 min each, read only the trim-fit cache, and nothing else may run beside them.

**Interfaces:**
- Consumes:
  - `v10_pair_qa.load(root, videos, grid)`, `transforms(grid, forward, videos, exclude)`, `frame_parts`, `combine`;
  - `v10_table_refit.Grid`, `forward_bins`, `forward_apply`, `tune_videos`, `OUTLIER`;
  - `fit_youtube_trim._frame` (its ffmpeg argument list, captured in the test), `trim.L2020`;
  - the record `dataset/analysis/v10-pair-qa-v1.json`.
- Produces (module `v10_pair_quality`):
  - Constants: `DARK = 0.15`, `THRESHOLD = 4.5`, `FALLBACK_PIXELS = 500`, `SHARE8_THRESHOLD = 0.54`, `MIN_FRAMES = 3`, `CORRELATION = 0.9`, `TIMES = (2.25, 5.25, 8.25)`, `SIZE = (256, 144)`, `CACHE = '.build/tmp/v10-pair-quality'`, `RECORD = 'dataset/analysis/v10-pair-quality-v1.json'`, `FROZEN = 'dataset/analysis/youtube-hlg-to-sdr-v1.json'`.
  - `frame_parts(pred_sdr, sdr, hlg) -> dict` (one frame; sums, not means): `darkSum`, `darkCount`, `share8Over`, `share8Count`, `correlation`.
  - `verdict(parts: list[dict]) -> dict` with keys:
    - `statistic` (`'darkBias'`, `'share8'` or `None`);
    - `value`;
    - `verdict` (`'pass'`, `'fail'` or `'unchecked'`);
    - `framesKept`, `framesTotal`, `darkPixels`, `samplePixels`.
    Frames with correlation < 0.9 are dropped first.
  - `sdr_seconds(hlg_seconds, split, offset_entry=None, pair=None) -> float | None`:
    - Tune and Validation: `hlg + e['hdrFirstSeconds'] - e['coarseOffsetSeconds'] - e['sdrFirstSeconds']`, or `None` when `e['accepted']` is false;
    - Test: `hlg - pair['sdrMinusHDRStartSeconds']`.
  - `windows_for(split, manifest_pairs, offsets=None) -> list[pair]`:
    - Tune and Validation: only the pairs whose offset entry has `accepted: true`;
    - Test: every listed pair.
  - `frame_command(path, seconds, matrix) -> list[str]`: the ffmpeg argument list. It is identical to `fit_youtube_trim._frame`'s except for the input and `-ss`, and writes `rgb48le` to a pipe, never to a file.
  - `freeze(root) -> dict`: writes `FROZEN` with keys `tables` (3 × 4913 floats), `uploads` (the 31 sound), `excluded` (`[OUTLIER]`), `settings`, `sourceRecordSHA256`.
  - `load_frozen(root) -> forward tables`.
  - `tune_cached(root) -> dict`: louoAll and louoSound per-upload dark bias on the cached frames. It is written to `RECORD['tuneCached']` with keys:
    - `louoAll` and `louoSound` (`{video: {darkBias, darkPixels, share8}}`);
    - `flagged`: the sorted uploads failing the rule under louoSound, the form Tune uses.
  - `run_windows(root, split, offsets_path=None)`:
    - computes the per-window `frame_parts` and caches them as JSON numbers at `CACHE/<split>/<pairID>.json`, keyed by `conversionSHA256`;
    - pools them per upload into `RECORD['splits'][split]`, which holds `uploads` (`{video: verdict dict}`), `failed`, `unchecked`, `windows` and `conversion`;
    - writes a split only when all its windows are done.
  - CLI:
    ```
    python3 -I dataset/analysis/v10_pair_quality.py freeze ROOT
    python3 -I dataset/analysis/v10_pair_quality.py tune-cached ROOT
    python3 -I dataset/analysis/v10_pair_quality.py windows ROOT --split tune|validation|test [--offsets results/youtube-lut-v2/window-offsets.json] [--uploads ID,…]
    ```
    `--uploads` limits a run to those uploads and merges them into the split's section (used for spares).
  - `windows` takes no manifest option; it reads the manifest by split, under ROOT: `data_video/youtube-4k-v3/manifest.json` for `tune` and `validation`, `data_video/youtube-v10-sections/manifest.json` for `test`.
  - Tune windows use the louoSound conversion per upload: fitted on the cached frames without that upload and without `OUTLIER`; for `OUTLIER` itself, all 31 sound uploads. Validation and Test use `FROZEN`.
  - `windows --split test` refuses unless the manifest it reads is `data_video/youtube-v10-sections/manifest.json` and no `test-opened.json` is beside it. It computes no preset output.

- [ ] **Step 1: Write the failing tests** in `test_v10_pair_quality.py`:
  - `test_dark_bias_units`: synthetic 256×144 frame; prediction = actual + 5/255 on pixels with HLG code luma < 0.15. Assert `verdict([...3 frames])['value'] == 5.0` (1e-9) and `'pass'`. At +4.6/255, assert `'fail'`. At exactly 4.5, assert `'pass'` (strict >).
  - `test_black_in_both_is_excluded`: add 1000 pixels at 0 in both renditions. Assert `darkPixels` is unchanged.
  - `test_fallback_below_500_dark_pixels`: 499 dark pixels in total. Assert `statistic == 'share8'`; share8 = 0.55 → `'fail'`, 0.54 → `'pass'`.
  - `test_unchecked_below_three_frames`: 4 frames, 2 with correlation 0.85. Assert `'unchecked'` and `framesKept == 2`.
  - `test_sdr_seconds_tune_uses_the_aligner_offset`: entry `{accepted: true, coarseOffsetSeconds: 0.4, hdrFirstSeconds: 0.033, sdrFirstSeconds: 0.0}`, hlg 2.25 → 1.883.
  - `test_sdr_seconds_test_uses_the_manifest_offset`: pair `sdrMinusHDRStartSeconds: 0.001`, hlg 5.25 → 5.249.
  - `test_rejected_windows_give_no_frames`: `windows_for('tune', …)` drops pairs with `accepted: false` and pairs missing from the offsets; `windows_for('test', …)` keeps all.
  - `test_frame_command_matches_the_trim_fit`: patch `subprocess.check_output` to record its argv, call `fit_youtube_trim._frame` with root in a temporary folder, for bt709 and bt2020. `frame_command`'s list equals the captured argv except the input path and the `-ss` value (no retyped literal), and no output path is a file.
  - `test_uploads_option_limits_and_merges`: a run with `--uploads B` on a split section that already holds A keeps A and adds B only.
  - `test_frozen_conversion_round_trip`: `freeze` on a synthetic 3-upload data set, then `load_frozen`, gives tables equal to the in-memory fit (1e-12).
  - `test_reproduces_the_record_on_cached_tune_frames`: `@unittest.skipUnless(os.path.isdir('.build/tmp/youtube-trim-fit'))`. For every upload, `tune_cached` darkBias equals `transforms.louoAll."256x144".perUpload[v].darkBias` and `louoSound…` to 1e-3, and `darkPixels` exactly. Faulty louoAll −11.52 (0.01); sound worst 1.7405 (`1XBSMop4F4E`); louoSound sound worst 1.689 (`oKLGob5kZDY`).
- [ ] **Step 2: Run** `python3 -I dataset/analysis/test_v10_pair_quality.py`. Expected: FAIL (module missing).
- [ ] **Step 3: Implement.** Reuse `v10_pair_qa` and `v10_table_refit` functions; do not copy the fit. Decode frames through `subprocess.run(frame_command(...), capture_output=True)` into numpy in memory. Write cache files with `os.replace` from a `.partial`.
- [ ] **Step 4: Run** the tests. Expected: PASS (the cached-frame test runs; the cache exists).
- [ ] **Step 5: Run** `freeze` and then `tune-cached` from the repository root.
  - Expected: `tuneCached.flagged == ['Qqzzn4q-MXg']`. This is acceptance part 1.
  - If it differs: STOP and report.
- [ ] **Step 6: Commit** `dataset/analysis/v10_pair_quality.py`, `test_v10_pair_quality.py`, `youtube-hlg-to-sdr-v1.json`, `v10-pair-quality-v1.json` with `eval: v10 pair-quality rule and the frozen Tune HLG-to-SDR conversion`.

### Task 3: Resumable study progress and `--phase window-offsets` (Swift)

**Files:**
- Create: `Sources/HDRCalibration/PresetStudyProgress.swift`, `Sources/HDRCalibration/PresetStudyWindowOffsets.swift`
- Modify: `Sources/HDRCalibration/PresetStudy.swift`:
  - `phases` (line ~258) gains `"window-offsets"`;
  - `Options` gains `resume`;
  - `parse`;
  - `runCLI` switch and usage string;
  - `PresetStudyManifest.Pair` (line ~51) gains `sdrMinusHDRStartSeconds: Double?`.
- Test: `Tests/HDRCalibrationTests/PresetStudyProgressTests.swift`, `Tests/HDRCalibrationTests/PresetStudyWindowOffsetsTests.swift`

**Long run:** none (unit tests only).

**Interfaces:**
- Consumes:
  - `PresetStudy.prepareInGroups(_:excluded:prepare:releaseCache:)`, `records(_:split:manifestURL:)`, `preparationConfiguration()`, `write(_:to:)`;
  - `V2PreparedRepository.prepare(records:)`;
  - `PreparedPair.alignment.coarseOffsetSeconds`, `PreparedPair.sdrSequence.samples.first?.timestamp` (`CMTime`), `hdrSequence`;
  - `ReproducibilityV2.sha256`.
- Produces:
  ```swift
  public struct PresetStudyProgress {
      public struct Header: Codable, Equatable, Sendable {
          public var phase: String; public var manifestSHA256: String; public var fingerprint: [String: String]
      }
      /// New file: writes the header line. Existing file: throws unless `resume`; with `resume`, throws when the
      /// header differs (naming the differing keys). A last line that does not decode is dropped.
      public init(url: URL, header: Header, resume: Bool) throws
      public func value<T: Decodable>(_ type: T.Type, key: String) -> T?
      public func contains(_ key: String) -> Bool
      /// One line `{"key": …, "value": …}`, then `FileHandle.synchronize()`.
      public mutating func append<T: Encodable>(key: String, _ value: T) throws
      public static func rowKey(split: String, id: String) -> String   // "row/<split>/<id>"
  }
  public struct WindowOffset: Codable, Equatable, Sendable {
      public var pairID: String, video: String, split: String
      public var accepted: Bool; public var reason: String?
      public var coarseOffsetSeconds: Double?, hdrFirstSeconds: Double?, sdrFirstSeconds: Double?
      public var manifestSDRMinusHDRStartSeconds: Double?
      public func sdrContentSeconds(hlg: Double) -> Double?   // hlg + hdrFirst − coarseOffset − sdrFirst
  }
  public struct WindowOffsetsReport: Codable, Sendable {
      public var generatedAt: String, manifest: String, manifestSHA256: String; public var windows: [WindowOffset]
  }
  extension PresetStudy {
      static func windowOffsets(manifestURL: URL, output: URL, device: MTLDevice, resume: Bool) async throws
  }
  ```
- The phase prepares Tune, then Validation (never Test), one split at a time.
  - The `prepare` closure maps each `PreparedPair` to a `WindowOffset` before releasing it, so no prepared pair outlives its group. Read the timestamps inside this phase's own `prepare` closure, not through `prepareTolerant`, which strips the samples.
  - Excluded windows get `accepted: false` and the reason from `excluded`.
  - After each split it appends key `split/<name>` (`[WindowOffset]`, plus the excluded reasons) to `output/window-offsets.progress.jsonl`. With `--resume` a split already present is skipped without preparing it.
  - It writes `output/window-offsets.json`.

- [ ] **Step 1: Write the failing tests:**
  - Progress tests:
    - `testNewProgressWritesTheHeader`;
    - `testExistingProgressNeedsResume`: throws, and the message contains `--resume`;
    - `testHeaderMismatchRefuses`: a different `manifestSHA256` throws;
    - `testTruncatedLastLineIsIgnored`: append two rows, cut the file mid-line, reopen with resume; one entry remains and appending works;
    - `testRowRoundTrips`: a `PresetStudy.Row` built with `PresetStudyDarkGateTests.row(…)`.
  - Window-offsets tests:
    - `testSDRContentSecondsUsesTheAlignerOffset`: (0.4, 0.033, 0.0) at 2.25 → 1.883, accuracy 1e-12;
    - `testNotAcceptedHasNoSDRTime`;
    - `testPhaseParses`: `["--phase","window-offsets","--resume", …]` gives `options.resume == true`;
    - `testManifestPairDecodesTheStartOffset`, on a two-pair JSON literal.
- [ ] **Step 2: Run** `swift test <flags> --filter "PresetStudyProgressTests|PresetStudyWindowOffsetsTests"`. Expected: FAIL (types missing).
- [ ] **Step 3: Implement.** Keep `runCLI`'s `--manifest`/`--output-dir` checks.
- [ ] **Step 4: Run** `swift test <flags> --filter HDRCalibrationTests`. Expected: all PASS.
- [ ] **Step 5: Commit** the two new sources, the two tests and `PresetStudy.swift` with `feat(calibration): resumable study progress and the window-offsets phase`.

### Task 4: Run window offsets on youtube-4k-v3 Tune/Validation

**Files:** Output: `results/youtube-lut-v2/window-offsets.json`, `window-offsets.log`.

**Long run:** about 20–40 min, peak about 3.5 GB. Run the swap and disk checks first; nothing else may run beside it.

**Interfaces:** Consumes Task 3's phase. Produces `window-offsets.json`, which Task 5 reads.

- [ ] **Step 1:** `swift build -c release <flags> --product HDRCalibrate` (with TMPDIR and CLANG set).
- [ ] **Step 2: Run:**
  `mkdir -p results/youtube-lut-v2 && HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache .build/release/HDRCalibrate preset-study --manifest data_video/youtube-4k-v3/manifest.json --output-dir results/youtube-lut-v2 --phase window-offsets $( [ -f results/youtube-lut-v2/window-offsets.progress.jsonl ] && echo --resume ) 2>&1 | tee -a results/youtube-lut-v2/window-offsets.log`.
  - Restarted agent: if `window-offsets.json` exists the run is done.
  - Otherwise run the same line again; `--resume` is added and finished splits are skipped.
- [ ] **Step 3: Acceptance.** With a `python3 -I` one-liner, compare against `results/youtube-lut-v1/search.json`:
  - accepted Tune IDs == `tunePairs`, accepted Validation IDs == `validationPairs`;
  - not-accepted IDs == the 9 keys of `excludedPairs`, all `alignmentFailed`;
  - print the distribution of `coarseOffsetSeconds − manifestSDRMinusHDRStartSeconds`.
  On any set mismatch: STOP and report.
- [ ] **Step 4: Commit** `results/youtube-lut-v2/window-offsets.json` and `window-offsets.log` with `eval: aligner offsets of youtube-4k-v3 Tune and Validation windows`.

### Task 5: Pair quality on window frames, Tune acceptance, Validation, Test

**Files:**
- Output: `dataset/analysis/v10-pair-quality-v1.json` (sections `splits.tune`, `splits.validation`, `splits.test`); logs `.build/tmp/v10-pair-quality/*.log`.

**Long runs:** three, one after another, each preceded by the swap and disk checks, with nothing else beside them:
- Tune: about 15–25 min (92 windows × 6 decodes);
- Validation: about 15–20 min;
- Test: about 10–15 min.
Each is resumable: re-run the same command and windows with a cache file are skipped.

**Interfaces:** Consumes Task 2's CLI, Task 4's offsets and `data_video/youtube-v10-sections/manifest.json`. Produces the record sections that Tasks 6, 7, 9 and 20 read.

**Amended 2026-11-17 (gate (b)):** Tune and Validation pick the best-correlated SDR frame within ±2 frames (spec "Data hygiene" → "Frames", owner amendment; Task 5a); Task 5 re-runs Tune from Step 1 after Task 5a, and that run replaces the earlier `splits.tune`.

- [ ] **Step 1:** Run `mkdir -p .build/tmp/v10-pair-quality && python3 -I dataset/analysis/v10_pair_quality.py windows . --split tune --offsets results/youtube-lut-v2/window-offsets.json 2>&1 | tee -a .build/tmp/v10-pair-quality/tune.log`.
- [ ] **Step 2: Acceptance part 2.**
  - `splits.tune.failed == ['Qqzzn4q-MXg']`. Unchecked uploads are listed, not counted.
  - If another upload is flagged, or `Qqzzn4q-MXg` is not: STOP (gate (b), Task 6). Do not tune the rule and do not retry.
- [ ] **Step 3:** Run the same command, `mkdir -p` included, with `--split validation` and log `validation.log`. Whatever the rule flags is removed; a high score is not a reason.
- [ ] **Step 4:** Run the same command, `mkdir -p` included, with `--split test` (no `--offsets`) and log `test.log`. This is the only decode of Test pictures before Task 19.
  - Print only: the count of uploads kept, the failed and unchecked IDs, and per-upload statistic values.
- [ ] **Step 5: Commit** `dataset/analysis/v10-pair-quality-v1.json` with `eval: v10 pair-quality on Tune, Validation and Test windows`.

### Task 6: Gate (b), pair-quality results (conditional) and spares

**Files:** Modify only if spares are fetched:
- `dataset/acquisition/youtube-v10/fetch_sections.py` (`--spares`) and its test, `fetch-record.json`;
- `dataset/acquisition/youtube-v10/build_manifest.py` (`--spares ID,…`: admits the approved spares beside the 18 recommended) and its test;
- `data_video/youtube-v10-sections/manifest.json`.

**Long run:** spare fetch and check only after approval. **Gate:** (b) when triggered.

- [ ] **Step 1:** Summarise from the record:
  - per split: uploads, windows, failed, unchecked;
  - Test uploads kept.
- [ ] **Step 2: Decide.**
  - Neither trigger holds (Tune flagged exactly `Qqzzn4q-MXg`, and Test keeps ≥ 15 uploads): include the summary in the final message and go on to Task 7. Do not stop.
  - Tune acceptance failed: **STOP: wait for the owner.**
  - Fewer than 15 Test uploads: ask the owner in Korean to approve fetching k = (15 − kept) + 1 spares, in `selection.json` `spares` order. **STOP: wait for the owner.**
- [ ] **Step 3 (only after approval):**
  1. Add `--spares ID,…` to `fetch_sections.py`: it admits the named spares, in order, with v9's method. Test it (`test_spares_are_admitted_in_listed_order_only`).
  2. Add `--spares ID,…` to the Test `build_manifest.py`. Test it (`test_spares_join_only_when_named`, `test_unapproved_upload_still_refused`).
  3. Fetch the spares.
  4. Rebuild the Test manifest: `python3 -I -B dataset/acquisition/youtube-v10/build_manifest.py . --spares ID,…`. The spares' windows are now listed.
  5. Run Task 5 Step 4 for the new uploads only: `windows . --split test --uploads ID,…`.
  6. Repeat once more if the count is still short. If the spares run out: STOP.
  Task 7 then leaves out every failed upload, spares included.
- [ ] **Step 4: Commit** whatever changed, by path, with `tools: v10 Test spares (owner-approved)`.

### Task 7: Filtered manifests

**Files:**
- Create: `dataset/acquisition/youtube-4k-v10/build_manifest.py`, `test_build_manifest.py`; output `data_video/youtube-4k-v10/manifest.json`
- Modify: `dataset/acquisition/youtube-v10/build_manifest.py` (`--pair-quality RECORD`; it keeps Task 6's `--spares` if present), `dataset/acquisition/youtube-v10/test_build_manifest.py`

**Long run:** none.

**Interfaces:**
- Consumes `data_video/youtube-4k-v3/manifest.json` and the pair-quality record.
- Produces:
  - **v10 Tune/Validation manifest:**
    - version 10;
    - every v3 Tune/Validation pair whose upload did not fail;
    - unchecked uploads are kept;
    - aligner-rejected windows are kept (the study rejects them again);
    - no Test pairs;
    - media paths rebased so `normpath(join(v10dir, path)) == normpath(join(v3dir, v3path))`;
    - `excludedByPairQuality: {video: value}` and `pairQualitySHA256`.
  - **Test builder** (`--pair-quality`):
    - excludes uploads whose `splits.test.uploads[v].verdict == 'fail'`, recording them in `excludedByPairQuality`;
    - refuses when `test-opened.json` exists beside the manifest.

- [ ] **Step 1: Write the failing tests:**
  - `test_failed_upload_loses_every_window`;
  - `test_unchecked_upload_is_kept`;
  - `test_no_test_pairs`;
  - `test_paths_resolve_to_the_v3_files`;
  - `test_refuses_a_record_without_tune_and_validation`;
  - in the v10 Test builder test: `test_pair_quality_failures_are_left_out_and_listed`, `test_refuses_after_the_test_was_opened`.
- [ ] **Step 2: Run** both test files. Expected: FAIL.
- [ ] **Step 3: Implement.** Load v3 pairs from JSON only; open no media.
- [ ] **Step 4: Run** the tests (PASS), then build the manifests:
  - `python3 -I -B dataset/acquisition/youtube-4k-v10/build_manifest.py .`
  - Only if a Test upload failed: `python3 -I -B dataset/acquisition/youtube-v10/build_manifest.py . --pair-quality dataset/analysis/v10-pair-quality-v1.json [--spares <Task 6's IDs>]`
  Print the counts per split.
- [ ] **Step 5: Commit** the builder, its test, `data_video/youtube-4k-v10/manifest.json`, and the Test builder, its test and manifest if changed, with `tools: youtube-4k-v10 filtered manifest and pair-quality exclusions for the v10 Test`.

### Task 8: youtube-hlg-lut-v2 fit code (Python)

**Files:** Create `dataset/analysis/fit_youtube_lut_v2.py`, `dataset/analysis/test_fit_youtube_lut_v2.py`.

**Long run:** none (synthetic unit tests).

**Interfaces:**
- Consumes:
  - `v10_table_refit` (`fit`, the row-7 recipe, `near_white`, `Grid` with `Grid.data_mv`/`smooth_mv` and the 27-point stencil, `solve`, `Constraint`, `finish`);
  - `v10_joint_table` (`load`, `irls`, `low_corner`, `fit_all`, `shift_tp`, `limit`, `near_white_full`, `rays_full`, `pipeline`, `checks`);
  - `v10_colour` (`ictcp`, `ictcp_inverse`, `pq`, `measure`, `master_info`, `TONE`, `LEVEL`, `WHITE`);
  - `v10_onscreen` (`tone_expand`, `proxy_state`);
  - `fit_youtube_lut` (`LIMITS`, `correction`);
  - the pair-quality record `splits.tune.failed`.
- Produces:
  - `tetra_weights(rgb, n=17) -> (idx (N,4) int, w (N,4))`: Freudenthal split by sorted fractional parts. On R' = G' = B' only diagonal knots get weight.
  - `diagonal_knots(n) -> bool (n³,)`; `low_corner_knots(n) -> bool (n³,)` (every index ≤ 1).
  - `saturation_ramp(rgb) -> (N,)`: smoothstep 0 → 1 over SDR code saturation 0…0.05.
  - `fit_offsets(grid, data, train, blend='tetra'|'ramp', cap=None|30.0|40.0) -> (dT, dP)`:
    - L1 IRLS, 6 steps, weights 1/max(|r|, 1/720), ridge 1, smooth 10;
    - targets: T, P of the master minus those of the decode rescaled to the master's luminance;
    - diagonal knots held at 0 under `tetra`, low-corner knots at 0;
    - the cap is projected onto every knot after each IRLS solve.
  - `cap_offsets(dT, dP, cap_de) -> (dT, dP)`.
  - `colour_step(out2020_nits, dT, dP, form) -> out2020_nits`: `shift_tp` (offsets) or exp2(scale) (form ii), then `limit(…, 'P3')`.
  - `louo(root, out_dir) -> None`: one JSON per held-out Tune upload at `out_dir/fold_<video>.json`, skipped when present. Each fold holds the held-out colour part and luminance for:
    - `unconstrained` (reproduces "row7 | c L1 P3 clip");
    - `tetra`, `tetra_cap30`, and, only if needed, `ramp`, `ramp_cap30`, and `tetra_cap40` or `ramp_cap40` (named after the blend that constraint 1 chose);
    - `scale`;
    - `chroma709`;
    - and the colour part through the curve (tone 0.95, level 6.8148537) for (i), (ii) and every (iii) variant it computes (`summarise` reports the chosen one; the final (iii) is not known during `louo`).
  - `summarise(root, out_dir) -> dict`: writes `dataset/analysis/youtube-hlg-lut-v2-fit.json` with:
    - `unconstrained` (mean held-out colour, measured; must reproduce 5.376 ± 0.005);
    - `constraint1: {variant, colour, rise, accepted}`: `variant` is the uncapped blend, `tetra` (or `ramp`); `rise` = its held-out colour − the measured `unconstrained`; accepted when ≤ 0.06;
    - `constraint2: {cap, costPercent, accepted}`: `costPercent` = 100 × (`tetra_cap30` − `tetra`) / `tetra` (or the `ramp` pair); accepted when ≤ 1;
    - `constraint4: {chroma709, scaleICtCp, offsets: colour through the curve of the chosen (iii) variant, gainOverChroma709, accepted}`;
    - `forms: {lut-v2-709|lut-v2-scale|lut-v2-offsets: {carried: bool, reason}}`, keyed by study name (`lut-v2-709` is always carried);
    - `offsetBlend` and `cap` for `final`.
    If a fallback variant (`ramp`, `ramp_cap30`, `tetra_cap40` or `ramp_cap40`) is needed and its folds are missing, `louo` computes them on its next run; `summarise` says so and exits 4.
  - `final(root) -> record`:
    - fits on all sound Tune uploads;
    - takes `luminance` and `chroma709` from `youtube-hlg-lut-v2-candidate.json` when the Tune failures are exactly `['Qqzzn4q-MXg']`; otherwise refits them with the row-7 and v1 recipes;
    - record keys: `version: 'youtube-hlg-lut-v2'`, `knots: 17`, `layout`, `luminanceShift`, `luminance`, `chroma709`, `chromaScaleICtCp`, `dT`, `dP`, `offsetBlend` (`'tetrahedral'` or `'trilinear-saturation-ramp'`), `cap`, `constraints`, `ictcp: {sdrWhiteNits: 203.30556, T: 'Ct/2'}`, `uploads`, `excluded`, `pairQualitySHA256`, `forms` (keyed by study name, as in `summarise`).
  - `check(record, tone) -> dict`, at any tone: `nearWhiteKnot`, `nearWhiteOffKnot`, `raysFromBlack`, `greyRampColourMax` (1024 steps, full Python pipeline, ΔE ITP colour part), `tableMaxShiftDE`.
  - `swift_fixture(record) -> str`: Swift array literals of 16 (input BT.2020 nits, signal, expected output) triples per form, for the colour step and the P3 limit.
  - CLI:
    ```
    python3 -I dataset/analysis/fit_youtube_lut_v2.py louo ROOT [--variants fallback]
    python3 -I dataset/analysis/fit_youtube_lut_v2.py summarise ROOT
    python3 -I dataset/analysis/fit_youtube_lut_v2.py final ROOT   # reads offsetBlend/cap from the -fit.json
    python3 -I dataset/analysis/fit_youtube_lut_v2.py check ROOT RECORD --tone T [--out FILE]
    python3 -I dataset/analysis/fit_youtube_lut_v2.py fixture ROOT RECORD
    ```
    `check --out FILE` merges into FILE keyed by tone: entries for other tones are kept, and the entry for the tone just run is replaced. Several runs (Task 9 at 0.95 and 1.0, Task 18 at the frozen tone(s)) write one file.

- [ ] **Step 1: Write the failing tests:**
  - `test_tetra_partition_of_unity_and_knots` (weights sum to 1; exact at knots);
  - `test_tetra_on_diagonal_uses_only_diagonal_knots`;
  - `test_grey_ramp_is_zero_with_zero_diagonal`: random table with a zero diagonal; 1024-step ramp; max |offset| < 1e-12;
  - `test_cap_projection` (a knot at 48.9 → exactly 30; knots under the cap unchanged);
  - `test_fit_recovers_smooth_offsets` (synthetic rows with known off-diagonal offsets; error < 0.5 ΔE ITP);
  - `test_l1_ignores_ten_percent_outliers`;
  - `test_colour_step_keeps_luminance` (BT.2020 Y within 1e-6 relative);
  - `test_p3_limit_leaves_inside_colours_and_removes_negatives`;
  - `test_low_corner_carries_no_colour`;
  - `test_record_keys` on a synthetic `final`.
- [ ] **Step 2: Run** `python3 -I dataset/analysis/test_fit_youtube_lut_v2.py`. Expected: FAIL.
- [ ] **Step 3: Implement**, reusing the spike modules' functions. The spike `v10_joint_table.irls` is trilinear-only and has no hook for held knots or the per-step cap projection, so a new IRLS loop in `fit_youtube_lut_v2.py` is allowed; it reuses `v10_table_refit.solve`, `Grid.data_mv`/`smooth_mv` and the 27-point stencil with tetrahedral weights. Copy nothing else.
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** both files with `eval: youtube-hlg-lut-v2 fit code (three forms, grey and cap constraints)`.

### Task 9: Fit run, constraint checks and the final table

**Files:** Output: `dataset/analysis/youtube-hlg-lut-v2-fit.json`, `dataset/analysis/youtube-hlg-lut-v2.json`, `dataset/analysis/youtube-hlg-lut-v2-checks.json`; folds under `.build/tmp/youtube-lut-v2-fit/`.

**Long run:** `louo` takes about 60–100 min (the joint study took 36 min for fewer variants), peak about 1 GB, with nothing else beside it. Resumable: re-run the same command and finished folds are skipped. `final` and `check` take about 5 min each.

**Interfaces:** Consumes Task 8's CLI and Task 5's Tune failures. Produces the record that Task 10 emits, and `forms.<studyName>.carried` (keys `lut-v2-709`, `lut-v2-scale`, `lut-v2-offsets`), which Task 16's script reads.

- [ ] **Step 1:** Run the swap and disk checks, then `mkdir -p .build/tmp/youtube-lut-v2-fit && python3 -I dataset/analysis/fit_youtube_lut_v2.py louo . 2>&1 | tee -a .build/tmp/youtube-lut-v2-fit/louo.log`.
- [ ] **Step 2: Run** `python3 -I dataset/analysis/fit_youtube_lut_v2.py summarise .`.
  - If it exits 4, run `louo . --variants fallback`, then `summarise .` again. The extra time is about 30 min.
  - The record must show:
  - `unconstrained` reproduces 5.376 (±0.005). Otherwise STOP and report.
  - Constraint 1: `tetra` (or the ramp fallback `ramp`), uncapped, minus the measured unconstrained ≤ 0.06. The cap is not charged here.
  - Constraint 2: (`tetra_cap30` − `tetra`) / `tetra` ≤ 1% (the `ramp` pair under the fallback); otherwise use 40 (`tetra_cap40` or `ramp_cap40`) and record its cost.
  - Constraint 4: (iii) ≥ 12.8% and (ii) ≥ 7.6% over (i) through the curve.
  - A form that fails is `carried: false`, with the reason. This is reported in the task's final message; the study does not pause.
- [ ] **Step 3:** Run `python3 -I dataset/analysis/fit_youtube_lut_v2.py final .`.
- [ ] **Step 4:** Run `python3 -I dataset/analysis/fit_youtube_lut_v2.py check . dataset/analysis/youtube-hlg-lut-v2.json --tone 0.95 --out dataset/analysis/youtube-hlg-lut-v2-checks.json`, then the same with `--tone 1.0`; `--out` merges by tone, so the file holds both. Every near-white and ray value must be 0.0 and every grey-ramp maximum < 0.01, for each carried form. A miss: STOP and report.
- [ ] **Step 5: Commit** the three JSON records with `eval: youtube-hlg-lut-v2 table and its LOUO constraint checks`.

### Task 10: v2 emitter, Swift tables, enum cases and the CPU colour step

**Files:**
- Modify: `dataset/analysis/emit_youtube_lut.py` (v2 mode); create `dataset/analysis/test_emit_youtube_lut.py`
- Create (generated): `Sources/HDRCore/YouTubeTrimLUTV2.swift`
- Modify:
  - `Sources/HDRCore/Shaders/SDRToHDR.metal`: only the generated block, inserted after `// END youtube-hlg-lut-v1`;
  - `Sources/HDRCore/HDRConfiguration.swift` (enum at lines 36–42);
  - `Sources/HDRCore/ColorManagement.swift` (next to `youtubeTrimCorrection`, ~line 368);
  - `Sources/HDRCore/HDRReference.swift` (after `bt709ToBT2020 * expanded`, ~line 164);
  - `Sources/HDRCore/MetalContext.swift` (`makeKernels`, ~219: the temporary refusal of v2 tables).
- Test: `Tests/HDRCoreTests/YouTubeTrimLUTV2Tests.swift`

**Long run:** none; a filtered `swift test` takes a few minutes.

**Interfaces:**
- Consumes the record keys from Task 9, `swift_fixture` output, and `fit_youtube_trim.decode_v2`.
- Produces:
  ```swift
  public enum HDRYouTubeTrimTable: UInt32, CaseIterable, Sendable {
      case grid = 0, lut = 1, lutV2Chroma709 = 2, lutV2ScaleICtCp = 3, lutV2Offsets = 4
      public init?(studyName: String)   // "grid", "lut", "lut-v2-709", "lut-v2-scale", "lut-v2-offsets"
      public var studyName: String
      public var hasColourStep: Bool    // .lutV2ScaleICtCp, .lutV2Offsets
  }
  extension HDRColorMath {
      public static let youtubeTrimLUTV2Knots: Int                 // 17
      public static let youtubeTrimLUTV2LuminanceShift: Float      // from the record
      public static let youtubeTrimLUTV2RecordSHA256: String
      public static let youtubeTrimLUTV2OffsetsTetrahedral: Bool   // record offsetBlend
      public static let youtubeTrimLUTV2Chroma709: [SIMD2<Float>]  // (L, chroma709)
      public static let youtubeTrimLUTV2Scale: [SIMD2<Float>]      // (L, log2 scale)
      public static let youtubeTrimLUTV2Offsets: [SIMD2<Float>]    // (dT, dP)
      public static let youtubeColourStepWhiteNits: Float = 203.30556
      public static func youtubeTrimLuminanceShift(for table: HDRYouTubeTrimTable) -> Float  // grid 0, lut 0.5, v2 record
      public static func youtubeTrimLUTV2Offset(_ signal: SIMD3<Float>) -> SIMD2<Float>      // tetrahedral, or trilinear × ramp
      public static func limitToDisplayP3(_ bt2020: SIMD3<Float>) -> SIMD3<Float>
      public static func youtubeColourStep(_ bt2020: SIMD3<Float>, signal: SIMD3<Float>,
                                           table: HDRYouTubeTrimTable, strength: Float) -> SIMD3<Float>
  }
  ```
  - `youtubeTrimCorrection(_:table:)` returns (L, chroma709) for `.lutV2Chroma709` and (L, 0) for the colour-step forms, all trilinear.
    - L is read from `youtubeTrimLUTV2Chroma709[i].x` for `.lutV2Chroma709` and `.lutV2Offsets`, and from `youtubeTrimLUTV2Scale[i].x` for `.lutV2ScaleICtCp`. The emitter writes the same luminance into both arrays, and a test checks it.
    - The Offsets array holds only (dT, dP).
  - The colour step:
    1. multiplies (dT, dP) or the scale's log2 by `strength = youtubeChromaTrim`;
    2. works in nits = bt2020 × 203.30556;
    3. ICtCp; adds (2·dT, dP), or multiplies (Ct, Cp) by exp2(s);
    4. converts back and rescales to the BT.2020 luminance before the step;
    5. applies the P3 limit; returns relative BT.2020.
  - `HDRReference.process` calls it when the trim is effective and `table.hasColourStep`. The trim is effective under the youtube-hlg-v2 decode when tone > 0 or chroma > 0 (`effectiveYouTubeTrim(for:)`); so the step is off only when both strengths are 0 or under another decode. At chroma strength 0 the step adds no offset or scale.
  - Until Task 11, the GPU refuses v2 tables. `MetalContext.makeKernels` throws `HDRProcessorError.pipelineCreationFailed("youtube-hlg-lut-v2 is not in the shader yet")` for cases 2–4, so the GPU never runs the old grid while the CPU runs v2. Task 11 removes this.
- Emitter:
  - `python3 -I dataset/analysis/emit_youtube_lut.py --v2 RECORD PACKAGE_ROOT` writes `YouTubeTrimLUTV2.swift` (base64 Float32, as v1).
  - It also writes a Metal block between `// BEGIN youtube-hlg-lut-v2 (generated by dataset/analysis/emit_youtube_lut.py)` and `// END youtube-hlg-lut-v2`, holding `constant int kYouTubeTrimLUTV2Knots = 17;` and three `constant float2 kYouTubeTrimLUTV2{Chroma709,Scale,Offsets}[4913]`.
  - v1 mode is unchanged.

- [ ] **Step 1: Capture v9's golden values before any edit.**
  1. Create two tests with empty expected arrays:
     - `testV9IsBitForBitUnchanged` prints `HDRReference.process` for `.calibratedV9YouTube` under `youtube-hlg-v2` over the 9³ grid of codes k/8, at adaptation 1, plus 16 off-grid codes;
     - `testV9GPUIsBitForBitUnchanged` prints the GPU output (BGRA path, `TrimTestSupport.makeBGRA`/`firstPixel`) for 64 of those codes.
  2. Run both on the unchanged tree.
  3. Paste the printed literals, as `UInt32` bit patterns per channel, and compare bit patterns with `==`.
- [ ] **Step 1b: Fixture literals.** After Task 9's record exists, run `python3 -I dataset/analysis/fit_youtube_lut_v2.py fixture . dataset/analysis/youtube-hlg-lut-v2.json`. Paste its output into `YouTubeTrimLUTV2Tests.swift` as the expected values for `testColourStepMatchesPython` and `testP3LimitMatchesPython`.
- [ ] **Step 2: Write the failing tests:**
  - in `test_emit_youtube_lut.py`: `test_v2_block_replaces_only_its_markers`, `test_v1_output_is_unchanged`;
  - in Swift:
    - `testStudyNamesRoundTrip`;
    - `testV2TablesMatchTheRecord` (spot knots 0, 2456, 4912 against the record, by a `python3 -I` one-liner pasted as literals; and `youtubeTrimLUTV2Chroma709[i].x == youtubeTrimLUTV2Scale[i].x` for every i);
    - `testV2TablesAreRefusedOnTheGPUForNow` (`MetalContext.kernels(youtubeTrim: true, table: .lutV2Offsets)` throws; Task 11 replaces this test);
    - `testLuminanceShiftPerTable`;
    - `testOffsetsBlendIsTetrahedralOnTheDiagonal`;
    - `testColourStepKeepsLuminance`;
    - `testColourStepMatchesPython` and `testP3LimitMatchesPython` (the `fixture` literals, 1e-5);
    - `testP3LimitLeavesInsideColoursAndRemovesNegatives`;
    - `testGreyRampAddsNoColour`: for each v2 form, 1024 grey codes through `HDRReference.process`; 720·hypot(Ct/2, Cp) of each output, at 203.30556-nit white, < 0.01;
    - `testColourStepIsOffWithoutTheTrim`: under decode `.youtubeHLGDerivedInverse`, and with `youtubeToneTrim = 0` and `youtubeChromaTrim = 0`, the output equals the step-less output;
    - `testColourStepAtChromaZeroAddsNothing`: `youtubeChromaTrim = 0` with `youtubeToneTrim = 0.95`; the step adds no offset or scale (outputs inside Display P3 equal the step-less output);
    - `testColourStepIsOnWithChromaTrimAlone`: `youtubeToneTrim = 0` with `youtubeChromaTrim = 1` under youtube-hlg-v2; the step is applied (for `.lutV2Offsets`, a coloured code's output differs from the step-less output);
    - `testNearWhiteAndRaysOnTheEmittedTable`: tones 0.95 and 1; output BT.2020 luminance never decreases along 64-step rays from black to each knot code with max channel 1, nor along the near-white knot paths (each channel 0.75 → 1);
    - `testDecodeUnitsMatchFitYouTubeTrim`: the CPU youtube-hlg-v2 decode of 8 codes equals `fit_youtube_trim.decode_v2` values printed by a `python3 -I` one-liner, to 1e-5 (relative to the HLG peak).
- [ ] **Step 3: Run** `swift test <flags> --filter YouTubeTrimLUTV2Tests` and the Python test. Expected: FAIL.
- [ ] **Step 4: Implement**, then emit: `python3 -I dataset/analysis/emit_youtube_lut.py --v2 dataset/analysis/youtube-hlg-lut-v2.json .`.
- [ ] **Step 5: Run** `swift test <flags> --filter "YouTubeTrimLUTV2Tests|YouTubeTrimLUTTests|YouTubeV9PresetTests|YouTubeTrimTests"`. Expected: PASS.
  - The existing GPU tests compile the shader with the new arrays. If Metal rejects the program-scope constant size: STOP and report; do not change the layout on your own. The arrays are not read yet and may be stripped, so Task 11 checks again; a fallback (table in a buffer or 3D texture) is the controller's ruling, not the owner's.
- [ ] **Step 6: Commit** the emitter, its test, `YouTubeTrimLUTV2.swift`, `SDRToHDR.metal`, `HDRConfiguration.swift`, `ColorManagement.swift`, `HDRReference.swift`, `MetalContext.swift` and `YouTubeTrimLUTV2Tests.swift` with `feat(core): youtube-hlg-lut-v2 tables and the colour step (CPU)`.

### Task 11: v2 tables and the colour step in the shader

**Files:**
- Modify: `Sources/HDRCore/Shaders/SDRToHDR.metal` (function constants ~604–609; `youtubeTrim` ~1873; `transformSignalRGB` ~2463–2469), `Sources/HDRCore/MetalContext.swift` (124–127, 197–258), `Sources/HDRCore/HDRProcessor.swift` (854–863, 1214–1217)
- Modify test: `Tests/HDRCoreTests/YouTubeTrimLUTTests.swift` (`testEachTableBuildsOnlyItsOwnKernels`), `Tests/HDRCoreTests/YouTubeTrimLUTV2Tests.swift` (delete Task 10's `testV2TablesAreRefusedOnTheGPUForNow`)
- Create: `Tests/HDRCoreTests/YouTubeTrimLUTV2GPUTests.swift`

**Long run:** none.

**Interfaces:**
- Consumes Task 10's arrays, `HDRYouTubeTrimTable` and the CPU twin.
- Produces:
  - `constant uint kYouTubeTrimTableConstant [[function_constant(1)]]`, replacing the bool at index 1.
  - `kYouTubeTrimTable = is_function_constant_defined(…) ? … : 0u`, and `kYouTubeTrimLUTCompiled = kYouTubeTrimTable == 1u`, so v1 code paths are unchanged.
  - `youtubeTrimLUTV2Sample(s)`: trilinear (L, c), from `kYouTubeTrimLUTV2Chroma709` for tables 2 and 4 (c is ignored for 4) and from `kYouTubeTrimLUTV2Scale` for table 3, mirroring the CPU twin.
  - Task 10's GPU refusal of tables 2–4 in `makeKernels` is removed.
  - `youtubeTrimLUTV2Offset(s)`: tetrahedral, or trilinear × ramp, as the record says.
  - `youtubeColourStep(bt2020, signal, p)`: placed directly after `kBT709ToBT2020 * expanded` and before `chromaExpansion`/`gamutCompress`; compiled only when `kYouTubeTrimCompiled && kYouTubeTrimTable >= 3u`.
  - `limitToDisplayP3`.
  - `MetalContext` sets index 1 with `.uint` = `table.rawValue` (0 when the trim is off).
  - `trimKernels` keeps one kernel set per table.
- Add a comment above the colour step listing every `linearizeSignal` caller (`rg -n "linearizeSignal\(" Sources/HDRCore/Shaders`). None of them is affected, because the step sits in `transformSignalRGB` only.

- [ ] **Step 1: Write the failing tests:**
  - `testGPUMatchesTheCPUReferenceForEachV2Form`: knots, mid-cells and the brightest code, BGRA path, at the nearest 8-bit codes to k/16 and (k+0.5)/16 (`TrimTestSupport.makeBGRA`), with the CPU fed the same quantized signal (code/255). Use the tolerance of the existing `testGPUMatchesTheCPUReference`.
  - `testNV12AndP010MatchTheCPUReferenceForOffsets`; 1 − 1/1024 in every channel goes through the P010 path here.
  - `testGPUGreyRampAddsNoColour` (< 0.01).
  - `testEachTableBuildsOnlyItsOwnKernels` covers all five cases; delete `testV2TablesAreRefusedOnTheGPUForNow`.
  - Task 10's `testV9GPUIsBitForBitUnchanged` must still pass, bit for bit, after the function-constant change.
- [ ] **Step 2: Run** `swift test <flags> --filter "YouTubeTrimLUTV2GPUTests|YouTubeTrimLUTTests"`. Expected: FAIL.
  - This task is where the shader first reads Task 10's three `constant float2 kYouTubeTrimLUTV2…[4913]` arrays. If Metal rejects the program-scope constant size: STOP and report; do not change the layout on your own. A fallback (table in a buffer or 3D texture) is the controller's ruling, not the owner's.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test <flags> --filter HDRCoreTests`, about 10 min, as a heavy process. Expected: all PASS.
  - The same STOP rule applies if Metal rejects the constant size here.
- [ ] **Step 5: Commit** the three sources (`SDRToHDR.metal`, `MetalContext.swift`, `HDRProcessor.swift`) and three tests (`YouTubeTrimLUTTests.swift`, `YouTubeTrimLUTV2Tests.swift`, `YouTubeTrimLUTV2GPUTests.swift`) with `feat(core): youtube-hlg-lut-v2 forms and the colour step in the shader`.

### Task 12: Cost

**Files:** Modify `Sources/HDRBenchmark/main.swift` (BenchmarkOptions: `--youtube-trim-table NAME`, applied after the preset at ~line 444). Output: `results/youtube-lut-v2/cost.json`, `cost.log`.

**Long run:** about 10 min. Run the swap check first; nothing else may run, not even a build.

**Interfaces:** Consumes `HDRYouTubeTrimTable(studyName:)`. Produces `cost.json`: `{runs: {name: [p50, p50]}, median: {…}, deltaOverV9: {…}, verdict: {form: "target"|"accepted"|"over"}, carried: {lut-v2-709|lut-v2-scale|lut-v2-offsets: bool}}`; `carried` is keyed by study name.

- [ ] **Step 1: Implement the flag.** An unknown name prints an error and exits 2, like `--youtube-trim`. Build: `swift build -c release <flags> --product HDRBenchmark`.
- [ ] **Step 2: Run**, alternating v9 and the three forms, twice each:
  `.build/release/HDRBenchmark --preset calibrated-v9-youtube --sdr-transfer youtube-hlg-v2 --width 3840 --height 2160 --frames 120 [--youtube-trim-table lut-v2-709|lut-v2-scale|lut-v2-offsets]`.
  Tee the output to `cost.log`.
- [ ] **Step 3: Write `cost.json`.** Form verdicts:
  - Δ ≤ 1.0 ms over v9 (same session): `target`;
  - Δ ≤ 1.5 ms: `accepted`;
  - otherwise: `over`.
  Also report the absolute p50 against 4.48 and 4.98 ms, and v9's p50 against its recorded 3.48 ms.
- [ ] **Step 4:** If a carried colour form is `over`: **STOP and report.** The cheaper-space fallback is planned as an addendum (see Deviations), before any search.
- [ ] **Step 5: Commit** `Sources/HDRBenchmark/main.swift`, `cost.json` and `cost.log` with `eval: v10 colour-step cost (HDRBenchmark --youtube-trim-table)`.

### Task 13: Study: v2 table names, per-table restoring factor, colour yardstick

**Files:**
- Modify:
  - `Sources/HDRCalibration/PresetStudy.swift` (`parse` `--trim-table` ~378; `toneLevelGrid` 1243–1259; `Row` 195–213; `evaluate` 474–501);
  - `Sources/HDRCalibration/Models.swift` (`configuration()` 770–775);
  - `Sources/HDRCalibration/V2Metrics.swift` (`colorMetrics` 300–340; region keys at 172).
- Create: `Sources/HDRCalibration/ColourYardstick.swift`, `Tests/HDRCalibrationTests/ColourYardstickTests.swift`
- Modify test: `Tests/HDRCalibrationTests/PresetStudyGridTests.swift`

**Long run:** none.

**Interfaces:**
- Consumes `HDRYouTubeTrimTable(studyName:)`, `.studyName`, `HDRColorMath.youtubeTrimLuminanceShift(for:)` and `PerceptualColorV2.ictcp(rgbNits:)`.
- Produces:
  ```swift
  public enum ColourYardstick {
      /// 720 · hypot(ΔCt/2, ΔCp) between two BT.2020 nit triples (BT.2124 colour part).
      public static func deltaEITPColour(reference: SIMD3<Float>, generated: SIMD3<Float>) -> Double
  }
  public extension V2MetricBreakdown { var colourDeltaEITP: Double? }   // region key "colour_de_itp"; nil when absent
  // PresetStudy.Row gains: public var pairColourDeltaEITP: [String: Double]?   (optional; from absolute.videos)
  ```
  - `colorMetrics` averages `deltaEITPColour` over the same samples it already loops over. The mean goes into `luminanceRegionErrors["colour_de_itp"]`; region keys are not weighted, so the objective does not change.
  - `toneLevelGrid(anchor:table:)`:
    - id prefix = `table.studyName`, e.g. `lut-v2-709_t095_l1150`, keeping `grid_` and `lut_` for the old tables;
    - `trimTable = table.studyName`, nil for grid;
    - level × exp2(`youtubeTrimLuminanceShift(for: table)` × tone).
  - `CalibrationParameters.configuration()` maps every study name through `HDRYouTubeTrimTable(studyName:)`.
  - `PresetStudyShape.init(preset:)` (line ~141) sets `trimTable = configuration.youtubeTrimTable == .grid ? nil : configuration.youtubeTrimTable.studyName`. Today it knows only "lut", so a registered v2 preset used as anchor or beat would lose its table.

- [ ] **Step 1: Write the failing tests:**
  - `testV2TrimTableNamesParse` (each name; `"lut-v3"` throws);
  - `testV2ToneLevelGridUsesItsOwnShift`: point `lut-v2-709_t095_l1150` has level = v6 × 1.15 × exp2(shift_v2 × 0.95) to 1e-6, and `trimTable == "lut-v2-709"`. `testLUTToneLevelGrid` (v1) still passes unchanged.
  - `testTrimTableNamesReachTheConfiguration`, for all five.
  - `testShapeFromPresetKeepsEveryTable`: for each case, `PresetStudyShape(preset:)` then `parameters(…).configuration()` returns the same table; v9 still gives `"lut"`.
  - `testColourYardstickOnASyntheticPair`: the reference is a 100-nit grey; the generated colour is built by moving (Ct, Cp) by (0.004, −0.002) in ICtCp and converting back. Expect 720·hypot(0.002, 0.002) to 1e-6.
  - `testColourYardstickLeavesTheObjectivePinned`: `evaluateScene` on a fixed fixture gives exactly the objective pinned before the edit, and its `weightedContributions` has no `colour_de_itp` key. Capture first: write the test with an empty expected value, run it on the unchanged tree, and paste the printed objective as the literal.
  - `testOldRowsDecode`: decode `results/youtube-lut-v1/check.json` as `[PresetStudy.Row]`; `pairColourDeltaEITP` is nil.
- [ ] **Step 2: Run** `swift test <flags> --filter "PresetStudyGridTests|ColourYardstickTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test <flags> --filter HDRCalibrationTests`. Expected: PASS.
- [ ] **Step 5: Commit** the sources and tests with `feat(calibration): v2 trim tables, per-table restoring factor and the colour yardstick`.

### Task 14: Study: search across forms, selection rule, two frozen shapes, resumable search, check and dark gate

**Files:**
- Create: `Sources/HDRCalibration/PresetStudySelection.swift`, `Tests/HDRCalibrationTests/SelectionTests.swift`, `Tests/HDRCalibrationTests/PresetStudyResumeTests.swift`
- Modify:
  - `Sources/HDRCalibration/PresetStudy.swift` (`Options`, `parse`, `search` 505–690, `check` 693–747, `SearchReport` ~215);
  - `Sources/HDRCalibration/PresetStudyDarkGate.swift` (progress per split).

**Long run:** none.

**Interfaces:**
- Consumes Task 3's `PresetStudyProgress`, Task 13's names and yardstick, and the existing `validationShortlist`, `tuneRejections`, `validationRejections`, `loadDarkGate`.
- Produces:
  ```swift
  // Options: var colourForms: [HDRYouTubeTrimTable] = []   (--colour-forms lut-v2-scale,lut-v2-offsets; may be empty)
  //          var candidatePaths: [String] = []              (--candidate repeatable, at most 2; candidatePath == first)
  public struct FormSelection: Codable, Equatable, Sendable {
      public var bestByForm: [String: String]   // studyName -> row ID (qualifying rows only)
      public var selectedID: String?; public var selectedForm: String?
      public var rival709ID: String?            // set only when selected is not rival (i)
      public var reason: String
  }
  extension PresetStudy {
      static let colourMargin = 0.08, objectiveMargin = 0.0015
      /// Rows qualify when their Tune twin (same ID) and the Validation row both pass every gate.
      static func selectAcrossForms(tune: [Row], validation: [Row], rival: HDRYouTubeTrimTable,
                                    challengers: [HDRYouTubeTrimTable] /* [.lutV2Offsets, .lutV2ScaleICtCp] order */) -> FormSelection
      static func frozenShapes(_ selection: FormSelection, validation: [Row]) -> [(file: String, shape: PresetStudyShape)]
          // ["selected.json"] or ["selected.json", "rival-709.json"]; [] when nothing qualifies
      static func formShortlist(_ shortlist: [Row], form: HDRYouTubeTrimTable) -> [(id: String, shape: PresetStudyShape)]
          // same tone and level, trimTable = form.studyName, ID prefix replaced by form.studyName
      static func checkPlan(candidates: [(label: String, shape: PresetStudyShape)], anchorID: String,
                            anchor: PresetStudyShape) -> [(String, CalibrationParameters, PresetStudyShape?)]
          // labels "candidate" and "rival709": rows "<label>", "<label>-player", "<label>-skin-only", … once per candidate
  }
  // SearchReport gains: public var selection: FormSelection?   (optional, so old JSON decodes)
  ```
- Search flow:
  1. The Tune grid (208) with `options.trimTable` (`lut-v2-709`).
  2. `validationShortlist` of passing rival (i) rows.
  3. For each form in `colourForms`, `formShortlist` rows on Tune, with the Tune gates.
  4. Validation: baselines, then the rival shortlist and every form shortlist, with the Validation gates.
  5. `selectAcrossForms`.
  6. Write `selected.json`, plus `rival-709.json` when `rival709ID` is set, and `search.json` with `selection`; the reason names both rows.
  7. With no qualifying row, write `search.json` with `selection` (`selectedID`, `selectedForm` and `rival709ID` nil, and the `reason`), write no shape, log "no v10 candidate", and exit 3. `search.json` is written before the exit, so the owner can be told why.
- Progress (`search.progress.jsonl`):
  - header fingerprint = manifest SHA-256, dark-gate file SHA-256, `trimTable`, `colourForms`, anchor, beat, `youtubeTrimLUTV2RecordSHA256`;
  - every row is appended as `row/<split>/<id>`, plus `excluded/<split>`;
  - a split whose planned rows are all present is not prepared on resume.
  - Same scheme for `check.progress.jsonl` (rows) and `dark-gate.progress.jsonl` (per split).
- Check: `--candidate` given twice scores both in one run (`checkPlan`) and writes `check.json`.

- [ ] **Step 1: Write the failing tests:**
  - `SelectionTests`, with rows from `PresetStudyDarkGateTests.row(…)` plus a `colour` field set through `luminanceRegionErrors["colour_de_itp"]`:
    - `testOffsetsReplaceRivalWithEightPercentAndSmallObjectiveCost` ((iii) colour −9%, objective +0.0010 → selected (iii); `rival709ID` = (i)'s row);
    - `testOffsetsNeedEightPercent` ((iii) −7% → falls to (ii), which is −9%/+0.001 → (ii));
    - `testObjectiveMarginIsBinding` ((iii) −20%, +0.0016 → not (iii));
    - `testRivalWinsFreezesOneShape`;
    - `testNoRivalRowSelectsLowestObjectiveOfOthers` (one frozen);
    - `testNothingQualifiesFreezesNothing`;
    - `testTuneTwinMustPass` (Validation passes but Tune twin rejected → not qualifying).
  - `testFormShortlistKeepsToneAndLevel`.
  - `testCheckPlanForTwoCandidates` (IDs unique; both label sets; anchor rows once).
  - `testOptionsParseRepeatedCandidateAndForms` (three `--candidate` throws).
  - `PresetStudyResumeTests`:
    - `testPendingRowsSkipDone` (a pure helper `pending(plan, progress, split)`);
    - `testSplitWithAllRowsDoneIsNotPrepared` (helper returns false);
    - `testFingerprintIncludesTheTableHash`.
  - `testSearchReportWithoutSelectionDecodes`: decode the uncompressed `results/youtube-lut-v1/search.json` as `SearchReport`; `selection` is nil. Skip when the file is absent.
- [ ] **Step 2: Run** `swift test <flags> --filter "SelectionTests|PresetStudyResumeTests|PresetStudyGridTests|PresetStudyTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `swift test <flags> --filter HDRCalibrationTests`. Expected: PASS.
- [ ] **Step 5: Commit** with `feat(calibration): search across colour forms, selection rule and two frozen shapes (resumable)`.

### Task 15: Study: two-candidate one-shot Test

**Files:**
- Create: `Sources/HDRCalibration/PresetStudyTestReport.swift`, `Tests/HDRCalibrationTests/PresetStudyTwoCandidateTests.swift`
- Modify: `Sources/HDRCalibration/PresetStudy.swift` (`TestReport` 234–255, `test` 749–870, `sealTest` 889–901, `parse` for `--resume-sealed`)

**Long run:** none.

**Interfaces:**
- Consumes Task 14's `candidatePaths`, Task 3's progress, `beatsAll`, `familySummary`, `requireOnlyAlignmentExclusions`.
- Produces:
  ```swift
  public struct UploadRatio: Codable, Equatable, Sendable {
      public var upload: String; public var windows: Int; public var candidate: Double; public var beat: Double; public var ratio: Double
  }
  public struct TestCandidateResult: Codable, Equatable, Sendable {
      public var label: String              // "candidate" | "rival709"
      public var file: String; public var sha256: String; public var shape: PresetStudyShape
      public var verdict: String            // CANDIDATE_BEATS_V9 | CANDIDATE_DOES_NOT_BEAT_V9
      public var overAnchorByPair: [String: Double]; public var shapeOverAnchorByPair: [String: Double]
      public var overBeatByPair: [String: Double]; public var shapeOverBeatByPair: [String: Double]
      public var playerDefaultsOverAnchorByPair: [String: Double]
      public var overAnchorByFamily: [String: [String: Double]]
      public var uploadRatios: [UploadRatio]           // every upload, absolute, mean of its windows' objectives
      public var uploadsAboveBeat: [UploadRatio]       // ratio > 1.25; reported, not gated
  }
  // TestReport gains: public var candidates: [TestCandidateResult]?   (old single-candidate fields kept, filled from the first)
  extension PresetStudy {
      static let uploadReportRatio = 1.25
      static func testPlan(candidates: [(label: String, shape: PresetStudyShape)], anchorID: String, anchor: PresetStudyShape,
                           beatID: String, beat: PresetStudyShape) -> [(String, CalibrationParameters, PresetStudyShape?)]
          // baselines once; per candidate "<label>-youtube", "-youtube-player", "-youtube-skin-only",
          // "-youtube-player-skin-weak", "-youtube-area"
      static func uploadRatios(candidate: Row, beat: Row, videoByPairID: [String: String]) -> [UploadRatio]
      static func candidateResult(label: String, file: URL, sha256: String, shape: PresetStudyShape, rows: [Row],
                                  anchorID: String, beatID: String, anchorName: String, beatName: String,
                                  familyByPairID: [String: String], videoByPairID: [String: String]) -> TestCandidateResult
      static func sealTest(manifestURL: URL, output: URL, candidates: [URL]) throws   // names every file and its SHA-256
      static func sealTest(manifestURL: URL, output: URL, candidateURL: URL) throws   // kept: seals without a hash, so the
          // existing `PresetStudyTests` test (a candidate file that does not exist) stays unchanged
      static func requireResumableSeal(manifestURL: URL, output: URL, candidates: [URL]) throws
  }
  ```
- Flow:
  1. `requireUnopenedTest` (unchanged): refuses if the seal or `test.json` exists.
  2. Load every candidate.
  3. Prepare Test once; `requireOnlyAlignmentExclusions`.
  4. `sealTest` with every candidate.
  5. Open `test.progress.jsonl`. Its header fingerprint holds the candidate SHA-256s and the sorted test pair IDs.
  6. Evaluate `testPlan`, appending each row.
  7. Build the per-candidate results and write `test.json`.
- With `--resume-sealed`, built here as opt-in code: it is used only with the owner's explicit approval at run time (Task 19). The spec forbids preparing the Test twice; the owner was told before this task and may veto the flag, in which case it is not built here (nor in Tasks 16 and 19).
  - `requireResumableSeal` instead of `requireUnopenedTest`. It needs: the seal exists and names exactly these files with these SHA-256s; `test.json` is absent; the progress header matches.
  - Prepare Test, and check the prepared IDs against the header.
  - Score only rows missing from the progress file.
  - Write `test-resumed.json` beside the seal (`{resumedAt, rowsAlreadyScored}`) with `.withoutOverwriting`. A second resume is refused.

- [ ] **Step 1: Write the failing tests:**
  - `testTestPlanScoresBothCandidatesOnce` (anchor and beat rows once; ten candidate rows; IDs unique);
  - `testSealNamesEveryCandidateWithItsHash`;
  - `testSecondRunIsRefusedEvenWithOtherCandidates`;
  - `testResumeSealedRefusesAChangedCandidateFile` (one byte changed);
  - `testResumeSealedRefusesWhenTheReportExists`;
  - `testResumeSealedRefusesASecondResume`;
  - `testVerdictPerCandidate`: candidate below v6 and v9 on both yardsticks → BEATS; rival below v6 but not v9 on shape → DOES_NOT_BEAT;
  - `testUploadAtOnePointThreeIsListedNotGated`: a pooled pass with one upload at 1.3 × v9 → verdict BEATS, and the upload is in `uploadsAboveBeat`;
  - `testUploadPoolingIsMeanOfWindows` (windows 0.10/0.20 vs 0.10/0.10 → ratio 1.5);
  - `testOldTestReportDecodes` (`results/youtube-lut-v1/test.json`; `candidates` is nil).
- [ ] **Step 2: Run** `swift test <flags> --filter "PresetStudyTwoCandidateTests|PresetStudyTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Keep `testTestSealIsBesideTheManifestAndRefusesASecondOpening` passing.
- [ ] **Step 4: Run** `swift test <flags> --filter HDRCalibrationTests`. Expected: PASS.
- [ ] **Step 5: Commit** with `feat(calibration): two-candidate one-shot Test with a resumable sealed run`.

### Task 16: Run scripts

**Files:** Create `scripts/youtube-lut-v2-search.sh`, `scripts/youtube-v10-lut-test.sh` (bash, `set -euo pipefail`, arrays; modelled on `youtube-lut-v1-search.sh` and `youtube-v9-lut-test.sh`).

**Long run:** none.

**Interfaces:**
- **Search script.** Both scripts first refuse to start if swap used > 1024M or free disk < 3 GB, printing both numbers. Then:
  1. Build HDRCalibrate (release).
  2. Read the carried forms from `dataset/analysis/youtube-hlg-lut-v2.json` (`forms.<studyName>.carried`) and `results/youtube-lut-v2/cost.json` (`carried.<studyName>`) into `--colour-forms`. Both are keyed by study name (`lut-v2-709`, `lut-v2-scale`, `lut-v2-offsets`). Only `lut-v2-scale` and `lut-v2-offsets` can go into `--colour-forms`, by their keys; `lut-v2-709` is the rival (`--trim-table`) and is never listed.
  3. **dark-gate** on `data_video/youtube-4k-v10/manifest.json`. Skipped if `dark-gate.json` exists; `--resume` if its progress file exists.
  4. **search**: `--grid tone-level --trim-table lut-v2-709 --colour-forms … --dark-gate results/youtube-lut-v2/dark-gate.json --anchor calibrated-v6-youtube --beat calibrated-v9-youtube`. Skipped if `search.json` exists; `--resume` as above.
  5. **check** with `--candidate selected.json` (and `--candidate rival-709.json` if present). Skipped if `check.json` exists; `--resume` if `check.progress.jsonl` exists.
  Each step tees to `<phase>.log`. `DRY_RUN=1` prints the commands only.
- **Test script:**
  - Refuses if `data_video/youtube-v10-sections/test-opened.json` or `results/youtube-lut-v2/test.json` exists, unless `RESUME_SEALED=1`, which passes `--resume-sealed` and is used only after the owner's explicit approval.
  - Checks the frozen files against `results/youtube-lut-v2/frozen.json`, which Task 18 writes as `{"results/youtube-lut-v2/selected.json": "<sha256 hex>", "results/youtube-lut-v2/rival-709.json": "<sha256 hex>"}` (the second key only when that file exists).
    - The candidates are exactly the keys, in that order.
    - Any missing file or hash mismatch refuses with a message.
    - A missing `frozen.json` refuses: "run Task 18 first".
  - Runs `--phase test --manifest data_video/youtube-v10-sections/manifest.json --anchor calibrated-v6-youtube --beat calibrated-v9-youtube --candidate selected.json [--candidate rival-709.json]`, tee `test.log`.
  - `DRY_RUN=1` prints only.

- [ ] **Step 1:** Write both scripts and run `bash -n` on each.
  - Run `DRY_RUN=1 scripts/youtube-lut-v2-search.sh` and check the printed command lines: forms, gate path, resume flags.
  - Run `DRY_RUN=1 scripts/youtube-v10-lut-test.sh`. `frozen.json` does not exist yet, so the expected result is the refusal "run Task 18 first", with exit status ≠ 0 and no `HDRCalibrate` started.
- [ ] **Step 2: Commit** both scripts with `tools: v10 search and Test scripts`.

### Task 17: Dark gate, search and check (long run)

**Files:** Output under `results/youtube-lut-v2/`: `dark-metric-validation.json`, `dark-gate.json`, `dark-gate-rows.json`, `search.json` (commit as `.json.xz` if > 5 MB), `selected.json`, `rival-709.json` (if any), `check.json`, logs.

**Long run:** about 3–4 h in total, peak about 3.8 GB:
- dark gate: 20–40 min;
- search: 2–2.5 h (208 + up to 64 Tune and up to 96 Validation evaluations; v9 took 75 min for 208 + 32);
- check: 15–25 min.
Run the swap and disk checks first; nothing else may run.

**Resume:** if the process stops, run `scripts/youtube-lut-v2-search.sh` again. Finished phases are skipped and the current one resumes from its progress file. A refused progress header means a changed input: STOP and report; do not delete the file.

- [ ] **Step 1:** Run `scripts/youtube-lut-v2-search.sh`.
- [ ] **Step 2:** If the search exits 3 (no qualifying row), go to Task 18 and report that the study stops. The Test is not read. `search.json` (with `selection.reason`) is still written, and is committed in Step 4.
- [ ] **Step 3:** Compress `search.json` if it is over 5 MB.
- [ ] **Step 4: Commit** the records and logs (not `*.progress.jsonl`, not uncompressed JSON over 5 MB) with `eval: youtube-lut-v2 dark gate, search and check`.

### Task 18: Gate (c), checkpoint before the Test

**Files:** Output: `results/youtube-lut-v2/frozen.json` (`{file: sha256}` for each frozen shape), and `dataset/analysis/youtube-hlg-lut-v2-checks.json` updated with the frozen tone(s).

**Long run:** none (each `check` takes about 5 min). **Gate:** (c).

- [ ] **Step 1:** For each frozen shape, run `python3 -I dataset/analysis/fit_youtube_lut_v2.py check . dataset/analysis/youtube-hlg-lut-v2.json --tone <its toneTrim> --out dataset/analysis/youtube-hlg-lut-v2-checks.json`.
  - `--out` merges by tone: Task 9's 0.95 and 1.0 entries stay, and each frozen tone is added.
  - Every value must be 0.0, and every grey-ramp maximum < 0.01.
  - On a miss, write no `frozen.json`; put the miss at the top of Step 4's summary as a reason not to read the Test. The owner decides.
- [ ] **Step 2:** Write `frozen.json` in the format given in Task 16: path → SHA-256 hex, `selected.json` first.
- [ ] **Step 3:** Commit `frozen.json` and the checks with `eval: v10 frozen candidates and their table checks`.
- [ ] **Step 4:** Write the owner a summary in plain Korean, with exactly these contents:
  - pair-quality results for every split, with unchecked uploads listed;
  - the constraint checks (1–4, near-white at the frozen tone);
  - the cost;
  - the search summary (grid, shortlist, rows passing per form, rejection reasons, `selection.reason`);
  - the frozen candidates with their Validation absolute, shape and colour ΔE ITP against v6 and v9 (from `search.json`), and their SHA-256s.
  If nothing qualified, say the study stops here.
- [ ] **Step 5: STOP: wait for the owner.**

### Task 19: The one-shot Test

**Files:** Output: `results/youtube-lut-v2/test.json`, `test.log`, and the seal `data_video/youtube-v10-sections/test-opened.json`, written by the phase.

**Long run:** about 40–60 min (Test prepared once; 2 candidates × 5 rows plus 10 baseline rows). Run the swap and disk checks first; nothing else may run.

This task does nothing else: no edits, no other runs.

- [ ] **Step 1:** Confirm the owner's go-ahead from gate (c) is in the conversation. Without it: STOP.
- [ ] **Step 2:** If `data_video/youtube-v10-sections/test-opened.json` exists, run nothing:
  - `results/youtube-lut-v2/test.json` exists → the Test is complete; go to Task 20.
  - Otherwise → report the seal's contents and the number of lines in `results/youtube-lut-v2/test.progress.jsonl` (no scores), and **STOP: wait for the owner**. Only an explicit owner approval allows `RESUME_SEALED=1 scripts/youtube-v10-lut-test.sh`, which completes the missing rows of the same sealed run.
- [ ] **Step 3:** Run `scripts/youtube-v10-lut-test.sh`. If it stops after the seal, do not re-run it; go back to Step 2.
- [ ] **Step 4: Commit** `test.json` (or `.xz` if > 5 MB), `test.log` and `data_video/youtube-v10-sections/test-opened.json` with `eval: v10 one-shot Test (two candidates)`.

### Task 20: Report

**Files:** Create `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`, in the shape of `docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`.

**Long run:** none.

- [ ] **Step 1:** Write the report, drawing numbers from the records only:
  - **Result:** per-candidate verdict, the pooled table and the outcome rule.
  - **Per-upload table**, one row per Test upload, with these columns:
    - ID, channel, family, windows scored;
    - pair-quality value (or "unchecked");
    - absolute and shape for v6, v9 and each candidate;
    - candidate/v9 and whether it is > 1.25;
    - colour ΔE ITP for v9 and each candidate;
    - correlated group: Mintt `jpBDnGDWkOM`/`V41Oi1MXQQ0`/`TOgyt-t6opM` + `FtB55uqyfw0`, kimbilly `stq9Rnfrdag`/`bdJbJBopu_U`, `QlwjuQ41qVQ`/`pw-4je6tgDc`.
  - Below that table:
    - the uploads above 1.25 × v9 per candidate;
    - the pooled rows;
    - the `-player` rows;
    - the K-Choreo and fancam subsets.
  - Then:
    - data hygiene: every split, unchecked uploads, the window offsets;
    - the table: constraints and acceptance numbers;
    - search and selection;
    - peak: a placeholder until Task 21;
    - cost;
    - limits (spec "Risks");
    - reproduce.
- [ ] **Step 2: Commit** with `docs: calibrated-v10-youtube report (Test result)`.
- [ ] **Step 3:** If neither candidate passed: give the owner the plain-Korean fail summary and **STOP**. Tasks 21–26 are not run.

### Task 21: Register the passing candidate(s), opt-in

**Files:**
- Modify: `Sources/HDRCore/HDRConfiguration.swift` (after `calibratedV9YouTube`, ~1300), `Sources/HDRCore/HDRPresetResolver.swift` (`supportedPresetNames`, `configuration(for:)`, `youtubeDecodePresets`, `youtubeTrimPresets`)
- Create: `Tests/HDRCoreTests/YouTubeV10PresetTests.swift`
- Modify: `Tests/HDRPlayerTests/YouTubePresetTests.swift`, `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md` (peak)
- Modify: `Tests/HDRCoreTests/TrimTestSupport.swift` (receives `observedPeak`), `Tests/HDRCoreTests/YouTubeV9PresetTests.swift` (its private `observedPeak`, ~line 18, is moved out and the shared one used)

**Long run:** none (the 65³ sweep tests take a few minutes each).

**Interfaces:**
- Consumes `test.json` (passing labels) and the frozen shapes.
- Produces:
  - **One candidate passed:** `HDRConfiguration.calibratedV10YouTube`, registered as `"calibrated-v10-youtube"`.
  - **Two passed:** `HDRConfiguration.experimentalYouTubeV10Selected` (`"experimental-youtube-v10-selected"`) and `.experimentalYouTubeV10Rival709` (`"experimental-youtube-v10-rival709"`).
  - Each preset is v6's seven curve values plus its frozen `outputLevel`, `toneTrim`, `chromaTrim` 1, `youtubeTrimTable` and `youtubePeakScale`.
  - The peak scale is set to the smallest value with three decimals whose presentation peak is ≥ the observed 65³ peak at adaptation 1, measured with `observedPeak`, moved from `YouTubeV9PresetTests.swift` (where it is `private`) into `TrimTestSupport.swift` and shared, not copied. Print it first, then pin it.
  - HDRWindow and the player popup list them through `supportedPresetNames`, with no other change.

- [ ] **Step 1: Write the failing tests:**
  - `testV10IsItsFrozenShapeOnV6` (`rest == .calibratedV6YouTube`, as v9's test);
  - `testV10FollowsTheDecode` (itself under `youtube-hlg-v2`; `.calibratedV6YouTube` under `.youtubeHLGDerivedInverse`; `.calibratedV5` otherwise);
  - `testV10PresentationPeakIsItsRealPeak`;
  - `testV10GPUPeakStaysUnderThePresentationPeak`;
  - in `YouTubePresetTests`: `testV10IsSelectable`, `testV10SafeSDRFallbackDropsLevelAndTrim`; `testPlayerDefaultIsStillV6` unchanged;
  - `testProductionDefaultIsStillV5` (`HDRPresetResolver.productionDefault == "calibrated-v5"`).
  For two candidates, the same per experimental name.
- [ ] **Step 2: Run** `swift test <flags> --filter "YouTubeV10PresetTests|YouTubePresetTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** Move `observedPeak` into `TrimTestSupport.swift` first; `YouTubeV9PresetTests` must still pass unchanged. Run once with a print to get the observed peak, then pin it.
- [ ] **Step 4: Run** the full suite, `swift test <flags>` (about 15 min, heavy). Expected: PASS.
- [ ] **Step 5: Commit** the files listed above, `TrimTestSupport.swift` and `YouTubeV9PresetTests.swift` included, with `feat(core): register the v10 Test winner(s) as opt-in presets`.

### Task 22: Display P3 sheets

**Files:**
- Modify: `Sources/HDRSample/AreaSheet.swift` (~139, ~194–203), `Sources/HDRSample/main.swift` (flags ~254–290; `--sheet-colour srgb|p3`, default srgb), `scripts/append_master_panel.py` (`--p3`), `scripts/render-youtube-preset-sheets.sh` (`WINDOWS_FILE=`, `SHEET_COLOUR=p3`, `MANIFEST=`)
- Create: `scripts/test_append_master_panel.py`, `scripts/pick_v10_sheet_windows.py`, `scripts/test_pick_v10_sheet_windows.py`

**Long run:** none in this task.

**Interfaces:**
- **AreaSheet `p3`:**
  - converts the panels BT.2020 → Display P3 (no BT.709 clip);
  - encodes with the sRGB transfer;
  - writes a 16-bit RGB PNG through ImageIO with `CGColorSpace(name: CGColorSpace.displayP3)`.
- **`append_master_panel.py --p3`:**
  - reads the sheet as `rgb48le` and converts the master to Display P3 the same way;
  - writes a 16-bit PNG with a stdlib writer (zlib + struct), copying the sheet's `iCCP` chunk;
  - without `--p3`, behaviour is unchanged.
- **`pick_v10_sheet_windows.py ROOT`:**
  - uses Validation windows of `data_video/youtube-4k-v10/manifest.json` that are aligner-accepted (`window-offsets.json`) and have `sdrMinusHDRStartSeconds == 0`;
  - decodes the master only, at 2 s and 7 s, 256×144;
  - skin share = master ICtCp hue 104…124° and 1 − min/Y 0.1…0.8 (`v10_joint_table`'s skin);
  - outside-709 share = BT.709 channel min < −1% of Y;
  - prints the top 3 by each share (distinct windows, ties by pair ID) to `.build/tmp/v10-sheet-windows.txt`;
  - refuses any non-Validation pair.

- [ ] **Step 1: Write the failing tests:**
  - `test_p3_conversion_of_bt2020_primaries` (P3 red stays in range; BT.2020 green clips to the P3 gamut edge, not to BT.709);
  - `test_png_round_trip_keeps_iccp_and_16_bits`;
  - `test_srgb_mode_is_unchanged`;
  - `test_rule_picks_top_three_by_each_share` (synthetic shares);
  - `test_refuses_non_validation`;
  - `test_skips_unaligned_or_offset_windows`.
- [ ] **Step 2: Run** both Python tests. Expected: FAIL.
- [ ] **Step 3: Implement.** Build HDRSample (`swift build -c release <flags> --product HDRSample`). Render one Validation sheet in p3 into `.build/tmp/` and confirm with `sips -g space -g bitsPerSample` that it is Display P3 and 16-bit.
- [ ] **Step 4: Run** the tests. Expected: PASS.
- [ ] **Step 5: Commit** with `feat(sample): Display P3 comparison sheets and the v10 sheet-window rule`.

### Task 23: Blind A/B in HDRPlayer

**Files:**
- Create: `Sources/HDRPlayer/BlindABSession.swift`, `Tests/HDRPlayerTests/BlindABSessionTests.swift`, `scripts/blind-ab.sh`
- Modify: `Sources/HDRPlayer/PlayerOptions.swift` (`parse` ~210), `Sources/HDRPlayer/HDRMetalView.swift` (`keyDown` 193–235), `Sources/HDRPlayer/PlaybackController.swift` (near `toggleABPreset` 742; `activePresetName` 133; `setBaseConfiguration` ~671), `Sources/HDRPlayer/HDRPlayerApp.swift` (option wiring, window title, the private `applyPreset` ~507)
- Modify test: `Tests/HDRPlayerTests/PlayerLogicTests.swift` (`testBlindABDisablesNamedToggles`)

**Long run:** none.

**Interfaces:**
- Produces:
  ```swift
  public struct BlindABPair: Equatable, Sendable {
      public var first: String; public var second: String
  }
  public struct BlindABSession: Sendable {
      public enum Verdict: String, Codable, Sendable { case aBetter = "A", bBetter = "B", same }
      public init(presets: BlindABPair, seed: UInt64, logDirectory: URL, now: @escaping @Sendable () -> Date)
      public var visibleLabel: String { get }          // "A" or "B" only
      public var activePreset: String { get }          // internal; never printed
      public mutating func toggle()
      public mutating func record(_ verdict: Verdict, video: String, seconds: Double) throws  // appends JSONL without names
      public func finish() throws -> URL               // writes the assignment and a summary; returns the file
  }
  // PlayerOptions: blindAB: BlindABPair?  (--blind-ab A,B, both resolvable presets), blindABLog: String (default .build/blind-ab)
  ```
  `PlayerOptions` is `Equatable, Sendable`, so the pair is a struct, not a tuple; HDRPlayerKit builds in Swift 6 mode, so the stored `now` closure is `@Sendable`.
- Keys while a session is active:
  - X (keyCode 7): switch;
  - 1 (18): A better; 2 (19): B better; 0 (29): same.
  - B, 6 and 7 are disabled.
- The window title, diagnostics and console show only "A"/"B". The assignment is written on quit.
- Seed: `SystemRandomNumberGenerator` unless `--blind-ab-seed` is given (for tests).
- `scripts/blind-ab.sh VIDEO A B`: builds HDRPlayer, then runs it with `--sdr-transfer youtube-hlg-v2 --blind-ab A,B`.

- [ ] **Step 1: Write the failing tests:**
  - `testAssignmentIsRandomPerSeedAndStable`;
  - `testToggleSwitchesThePreset`;
  - `testRecordWritesNoPresetName` (the log lines contain neither name);
  - `testFinishRevealsTheAssignment`;
  - `testOptionsParseBlindAB` (an unknown preset throws);
  - `testBlindABDisablesNamedToggles` (in `PlayerLogicTests.swift`).
- [ ] **Step 2: Run** `swift test <flags> --filter "BlindABSessionTests|PlayerLogicTests"`. Expected: FAIL.
- [ ] **Step 3: Implement.** `PlaybackController` applies the session's preset through the same path as `applyPreset` (private, in `HDRPlayerApp.swift`) / `setBaseConfiguration` (`PlaybackController.swift`).
- [ ] **Step 4: Run** `swift test <flags> --filter HDRPlayerTests`. Expected: PASS.
- [ ] **Step 5: Commit** with `feat(player): blind A/B between two presets`.

### Task 24: Render the v10 sheets

**Files:** Output: `.build/tmp/youtube-v10-sheets/*.png` (not committed) and `.build/tmp/v10-sheet-windows.txt`.

**Long run:** about 20–40 min. Run the swap check first; nothing else may run.

**Resume:** the script skips a PNG that already exists.

- [ ] **Step 1:** Run `python3 -I scripts/pick_v10_sheet_windows.py .`.
- [ ] **Step 2:** Render with `BASE=calibrated-v9-youtube`.
  - `COMPARE` is each registered v10 preset in turn: `calibrated-v10-youtube`, or both experimental names.
  - Settings: `SHEET_COLOUR=p3 WINDOWS_FILE=.build/tmp/v10-sheet-windows.txt MANIFEST=data_video/youtube-4k-v10/manifest.json OUT=.build/tmp/youtube-v10-sheets`.
- [ ] **Step 3:** If both candidates passed, also render selected against rival709. No commit.

### Task 25: Gate (d), after the Test

**Files:** none. **Gate:** (d).

- [ ] **Step 1:** Write the owner a summary in plain Korean:
  - the Test verdicts and pooled numbers;
  - the uploads above 1.25 × v9;
  - where the sheets are;
  - how to run `scripts/blind-ab.sh` on Validation windows and on their own YouTube links;
  - the sheet-window rule's deviation from the spec (Deviation 6): windows must be aligner-accepted with `sdrMinusHDRStartSeconds == 0`, and the shares are measured at 2 s and 7 s only.
  Ask the two owner questions:
  - if both candidates passed, which one becomes `calibrated-v10-youtube`;
  - whether v10 becomes the player default. This plan does not make that change; a "yes" becomes a follow-up.
- [ ] **Step 2: STOP: wait for the owner.**

### Task 26: Final registration, README and report

**Files:** Modify `Sources/HDRCore/HDRConfiguration.swift`, `HDRPresetResolver.swift`, `Tests/HDRCoreTests/YouTubeV10PresetTests.swift`, `Tests/HDRPlayerTests/YouTubePresetTests.swift`, `README.md` (after the v9 section, ~line 204), `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`.

**Long run:** a full `swift test` run (about 15 min, heavy).

- [ ] **Step 1:** If two candidates passed:
  - register the owner's choice as `calibrated-v10-youtube` (`HDRConfiguration.calibratedV10YouTube`);
  - remove both experimental names from the resolver and tests;
  - update the tests first (the renamed test fails), then the code.
- [ ] **Step 2:** In the README, add a section "Preset `calibrated-v10-youtube` (opt-in …; the default stays v6)" with the pooled Test table and how to select it. In the report, add the owner's choice, the blind A/B tallies if the owner shares them, and the peak.
- [ ] **Step 3: Run** `swift test <flags>`. Expected: all PASS, and `testPlayerDefaultIsStillV6` and `testProductionDefaultIsStillV5` unchanged.
- [ ] **Step 4: Commit** with `feat(core): calibrated-v10-youtube (opt-in); docs: README and report`.
- [ ] **Step 5:** Final plain-Korean summary to the owner.

---

## Deviations from the spec

1. **Commits.** The spec's working constraints say "No commits unless the owner asks". The owner's standing instruction (2026-11-16) asks for them, so the spec's condition is met: every task makes a local commit of its own files, by path, ending with the `Co-Authored-By` line. Nothing is pushed.
2. **A resumable sealed Test (`--resume-sealed`). This is the one path that decodes Test pictures a second time.**
   - The spec says `test` refuses a second run, and it still does: a new run is refused whenever the seal exists.
   - The addition covers a run that dies after sealing. With the owner's explicit approval, it may prepare the Test again and complete the missing rows of the same run:
     - the candidate files' SHA-256s must match the seal, and the prepared Test IDs the progress header;
     - `test-resumed.json` is written beside the seal;
     - a second resume is refused.
   - Without this, a crash after the seal would spend the Test with no verdict.
   - No candidate can change between the two parts, but the Test pictures are read twice. The owner may refuse this and accept the spent Test instead.
   - It is built in Task 15 as opt-in code and used only with the owner's explicit approval at run time. The owner was told before Task 15 and may veto it, in which case it is removed from Tasks 15, 16 and 19.
3. **The Test manifest builder reads inside `data_video/youtube-v10-sections/`.** The coordinator's rule forbids listing anything there before the Test. `dataset/acquisition/youtube-v10/build_manifest.py` already globs `*/record.json` (metadata written by the fetch, no media), and Tasks 6–7 run it again to add spares or drop failed uploads. This is kept as a named exception; no other task lists that folder.
4. **The cost fallback is not planned task by task.** If a carried colour form costs more than +1.5 ms, Task 12 stops, and a short addendum plans the cheaper space before any search. The spec names only examples (an opponent space, a cheaper PQ), and no record measures one. The spec's rule still holds: if the fallback is also over, rival (i) alone goes on.
5. **The cost gate is measured against v9 in the same session.** The verdict uses Δ ≤ +1.0 / +1.5 ms over v9 measured beside the forms. The absolute p50 against 4.48 / 4.98 ms (from v9's recorded 3.48 ms) is reported next to it. The two agree when v9 measures 3.48 ms; the delta is used because the machine state varies.
6. **The sheet-window rule adds two filters.** Windows must be aligner-accepted and have `sdrMinusHDRStartSeconds == 0`, because the sheet renderer does not offset the master. The shares are measured at the two sheet times (2 s and 7 s), not over the whole window. Ruled acceptable; it is named to the owner at gate (d) (Task 25).
7. **The Test script name** is `scripts/youtube-v10-lut-test.sh` (coordinator), not the spec's suggested `scripts/youtube-v10-test.sh`.

## Choices on points the spec leaves open or leaves ambiguous

- **Aligner offsets for the pair-quality check:**
  - a new `preset-study --phase window-offsets` prepares the youtube-4k-v3 Tune and Validation with the study's own aligner and records, per window: acceptance, `coarseOffsetSeconds` and the first decoded SDR/HDR timestamps;
  - SDR time = HLG time + hdrFirst − offset − sdrFirst;
  - it is accepted only if its accepted and excluded sets equal v9's `search.json`.
- **"No picture is written to disk" (pair quality).** Frames are decoded through a pipe into memory. The resume cache holds per-window sums only.
- **Names:**
  - `HDRYouTubeTrimTable` cases `.lutV2Chroma709 = 2`, `.lutV2ScaleICtCp = 3`, `.lutV2Offsets = 4`;
  - study names `lut-v2-709`, `lut-v2-scale`, `lut-v2-offsets`;
  - function constant 1 becomes a `uint` selector.
  - frozen files `selected.json` and `rival-709.json`;
  - Test rows `candidate-youtube*` and `rival709-youtube*`;
  - `TestReport.candidates`; the old fields are kept and filled from the first candidate.
- **Colour yardstick storage:** region key `colour_de_itp` (unweighted), plus `Row.pairColourDeltaEITP`.
- **Colour-step strength:**
  - the offsets and scale are multiplied by `youtubeChromaTrim`, which is 1 in every v10 shape;
  - at chroma strength 0 the step adds no offset or scale, so the check's "tone-only" rows carry no colour correction, as for v9. The step itself is off only when both strengths are 0 or under another decode (spec: on exactly when the trim is on).
- **Knot cap:** enforced by projection after each IRLS solve, so the emitted table meets it exactly.
- **Pooling an upload for the 1.25 × v9 list:** the mean of its windows' absolute objectives, as a ratio of means.
- **`check`:** run once with both frozen candidates.
- **Spares:** shortfall + 1 per request, in the listed order.
- **Frozen candidates before registration:**
  - if both pass, they are registered as `experimental-youtube-v10-selected` and `experimental-youtube-v10-rival709` for the sheets and the A/B, and renamed after the owner's choice;
  - if one passes, it is registered directly as `calibrated-v10-youtube`;
  - the benchmark runs the forms by overriding v9's table (`--youtube-trim-table`), since cost does not depend on tone or level.
- **Disk:** the spec says about 4.5 GB is free; `df` showed about 12 GiB on 2026-11-17. Gate (a) measures it again.

## Self-review

1. **Spec coverage:**
   - pair-quality rule, both acceptance parts, order of application, unchecked uploads, spares: Tasks 2, 4–7;
   - table forms and constraints 1–4: Tasks 8–9, 18;
   - format and emitter: Task 10;
   - run-time order: Tasks 10–11;
   - restoring factor and peak: Tasks 13, 21;
   - dark gate re-derived on the filtered manifest: Task 17;
   - grid, shortlist per form, gates, colour yardstick, selection, two frozen shapes: Tasks 13–14;
   - two-candidate Test, per-candidate verdict, the 1.25 list: Task 15;
   - checkpoint contents: Task 18;
   - one-shot Test: Task 19;
   - report: Task 20;
   - registration, resolver, player and HDRWindow menus: Tasks 21, 26;
   - P3 sheets and blind A/B: Tasks 22–24;
   - cost: Task 12;
   - every bullet of the spec's "Tests" list maps to a named test above;
   - the decode-units confirmation and the `linearizeSignal` consumer audit: Tasks 10 and 11.
2. **Placeholder scan:** no "TBD". Values printed by a run and then pinned (v9 golden outputs, the Task 13 objective, the peak scale, Python fixture literals) each have the exact command that produces them.
3. **Type consistency:**
   - `HDRYouTubeTrimTable.studyName` and `init(studyName:)` are used by Tasks 12–14;
   - `PresetStudyProgress` (Task 3) is used by Tasks 14–15;
   - `FormSelection` and `frozenShapes` (Task 14) feed Task 16's file names;
   - `TestCandidateResult.label` values match `checkPlan`/`testPlan` labels;
   - `fit_youtube_lut_v2` CLI names match Tasks 9 and 18.
4. **Gates and Test isolation:**
   - gates (a), (b), (c) and (d) are separate tasks that end in STOP, (b) only when triggered;
   - Test media is touched only in Tasks 5 and 6 (pair quality, spares included) and 19;
   - Task 19 states what happens when the seal exists.
5. **Proportion:** the plan is about 1.6× the spec's length. Tasks carry signatures, test names and assertions; there are no function bodies.
6. **Fixes applied during review:**
   - added `summarise` to the fit CLI and Task 9;
   - defined `tuneCached.flagged`;
   - restated the `frozen.json` format in Task 16;
   - spares now enter the Test manifest before their pair-quality check;
   - added a GPU golden for v9, captured before any edit;
   - the GPU refuses v2 tables until the shader has them;
   - named the luminance array for each form;
   - `PresetStudyShape.init(preset:)` keeps v2 table names;
   - removed the one parallel pair;
   - Review Focus cut to five lines;
   - moved the cost check before the study changes, so a form dropped for cost never enters the search;
   - made `rival-709.json` conditional on the selected row not being rival (i);
   - added the Tune-twin condition to qualification;
   - added `--uploads` for spares-only pair-quality runs;
   - made the Test script verify `frozen.json` hashes;
   - wrote out `<flags>` rather than using a shell variable (zsh).
