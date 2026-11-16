# A preset beyond calibrated-v7-youtube: the tone trim through a dark gate (2026-11-16)

## Result

`calibrated-v8-youtube` is a new, opt-in preset for SDR that YouTube derived
from an HLG upload, played with the player's default YouTube decode
(`youtube-hlg-v2`). It is `calibrated-v6-youtube` with the decode trim at tone
0.9 and chroma 1 and the output level raised by 15%. On a one-shot Test set of
18 uploads that no calibration, fit or search had read, it beats v6 by about
21% and v7 by about 15% on the absolute yardstick, and by 24% and 19% on
shape.

| Test: 18 uploads, 52 windows | on screen (absolute) | shape only |
|---|---:|---:|
| v5, YouTube decode | 0.652 | 0.163 |
| v5, plain decode | 0.244 | 0.264 |
| V2, plain decode | 0.308 | 0.287 |
| YouTube decode, no expansion, reference white at SDR white | 0.138 | 0.112 |
| `calibrated-v6-youtube` | 0.1036 | 0.1110 |
| `calibrated-v7-youtube` | 0.0965 | 0.1035 |
| **`calibrated-v8-youtube`** | **0.0817** | **0.0840** |
| v6, area-aware highlights on (the player's defaults) | 0.1048 | 0.1112 |
| v7, area-aware highlights on (the player's defaults) | 0.0977 | 0.1037 |
| v8, area-aware highlights on (the player's defaults) | 0.0802 | 0.0824 |
| v6, skin protection and area-aware highlights on | 0.1668 | 0.1677 |
| v8, skin protection and area-aware highlights on | 0.1426 | 0.1421 |

The preregistered criterion was below both v6 and v7 on both yardsticks,
pooled over all Test windows (`PresetStudy.successCriterion(anchor:beat:)`).
Verdict: `CANDIDATE_BEATS_V7`. Artifacts: `results/youtube-4k-v3/test.json`,
`test.log`.

Reported, not gated:

| Test windows | windows | absolute: improved, median v8 / v6 | shape: improved, median v8 / v6 |
|---|---:|---:|---:|
| K-Choreo (12 uploads) | 34 | 91%, 0.779 | 91%, 0.738 |
| Fancams (6 uploads) | 18 | 100%, 0.629 | 100%, 0.630 |
| All | 52 | 94%, 0.749 | 94%, 0.686 |

- Per window, v8 / v6 absolute runs from 0.54 to 1.11. The three windows that get worse are all of one K-Choreo upload (`4_pO7cFrjIU`: +1%, +2%, +11%).
- Against v7, 92% of the windows improve (median v8 / v7 0.788, range 0.61–1.10).
- Two Test windows (`y4k_wcPo6Soc_CU_w20`, `_w40`) were excluded by the alignment policy before scoring, for every preset.

**Where the gain comes from (Test, v6 → v7 → v8).** Unlike v7, most of it is
tone:

| | v6 | v7 | v8 |
|---|---:|---:|---:|
| luminance error | 0.129 | 0.128 | 0.103 |
| midtone error | 0.133 | 0.132 | 0.108 |
| shadow error | 0.131 | 0.132 | 0.074 |
| dark slope loss (window mean) | 0.250 | 0.249 | 0.214 |
| saturation error | 0.082 | 0.071 | 0.069 |
| over-saturated share | 10.8% | 5.0% | 5.1% |
| near-black contrast loss | 0.277 | 0.276 | 0.306 |
| structure error | 0.039 | 0.040 | 0.049 |
| skin-hue error | 0.030 | 0.033 | 0.033 |
| highlight overshoot | 2.2% | 2.5% | 1.9% |

The dark end moves towards the master: shadow error falls by 43% and the dark
slope loss by 14%. As predicted in the design, two numbers that do not read
the master rise: near-black contrast loss (it rewards brightness) and
structure error (it compares with the SDR source). Skin-hue error is v7's.

The player's default stays `calibrated-v6-youtube`. v8 is selected with
`--preset calibrated-v8-youtube` or in the settings window.

## What the preset is

| | v6-youtube | v7-youtube | v8-youtube |
|---|---:|---:|---:|
| output level | 4.264 | 4.344 | 4.903 |
| tone trim | 0 | 0.044 | 0.9 |
| chroma trim | 0 | 0.928 | 1 |
| the seven curve values, mastering headroom | v6's | searched | v6's |
| on-screen peak (× SDR white) | 5.02 | 5.07 | 5.77 |

- **The trim** is v7's: two 13 × 3 grids over SDR code luma and saturation, fitted on v2's Tune (`dataset/analysis/youtube-hlg-trim-v1.json`), each scaled by a strength from 0 to 1, before the output level. Nothing was refitted.
- **Tone 0.9** applies 90% of the luminance grid, which darkens the dark end by up to about 0.68 log2 towards the master. v7's search could not reach it because the old black-crush gate rejected every strong tone trim (see "Why the gate changed").
- **Level ×1.15** (4.264 → 4.903) restores the brightness the tone trim takes from the midtones; the search chose it jointly with the tone trim.
- **Everything else is v6.** The search moved only tone and level; chroma was fixed at 1 because v7's search had already found it nearly full.

## Why the gate changed

This is a gate change made after seeing data, and the report says so.
`seed_21` of v7's search (tone 0.75, chroma 1, level ×1.1; registered on
2026-11-14 as `experimental-youtube-tone-trim`) was better than v7 on Tune
and Validation and was rejected by one gate, black crush (Tune 0.0234% →
0.0309%, tolerance 0.0001 percentage points). The user compared it with v6 on
their display and found it better. The design
(`docs/superpowers/specs/2026-11-15-calibrated-v8-youtube-design.md`) showed
that none of the three stored dark metrics reads dark detail against the
master: black crush counts samples darker than a fraction of a master that is
itself 0.70–0.92 log2 darker than the decode, so every move towards the master
raises it.

To keep the change honest:

- The new metric was defined and validated on v6 and the plain decode before any candidate was scored on it, and was not to be tuned after.
- Test was new uploads (`HDR_SDR_pairs_4K_8`, `_9`) that no step had read; it was read once.
- Black crush stays as an absolute backstop: no window above 5%.

## The dark gate and its validation

**Dark slope loss** (`DarkSlope`, `V2MetricBreakdown.darkSlopeLoss`). It is computed per scene on the paired samples whose master luminance lies between the scene's master p1 and p10:

- The samples are split at the master's median into a lower and an upper half.
- slope = (our upper median − our lower median) / (the master's upper median − the master's lower median), in log2 nits.
- loss = |1 − slope|.

A global gain leaves it unchanged. Crushing or flattening the dark end lowers the slope, and over-darkening its bottom raises it. Both count.

Validation on Tune (no candidate):

- **Coverage.** The metric has a value in 95.7% of Tune windows (required: 70%).
- **Response to crushing.** v6's pooled signed slope is 0.923. Clipping v6's output from below at its own band median drops it to 0.375, a fall of 59% (required: 25%).
- **v6's own loss.** It is 0.1247 on Tune and 0.1271 on Validation.
- **Gate.** A candidate must stay at or below v6 × 1.05 + 0.005 on each split: 0.13598 on Tune and 0.13846 on Validation (`results/youtube-4k-v3/dark-gate.json`, written with the manifest hash before the search).
- **Other gates.** Every other v7 gate was kept unchanged: clipping, shadow error, shadow lift, flicker, catastrophic per-window regression, and the Validation highlight, midtone and hue regressions.
- **Black-crush backstop.** It is checked on each window's mean crush ratio (above 5% rejects). The largest window value was 0.43% in the search and 0.07% on Test. Black crush itself is reported: on Test it is 0.0014% for v8 against 0 for v6.

**What the new gate did in this search: it rejected nothing.**

- **No rejections.** 0 of the 208 Tune points and 0 of the 32 Validation points failed it. Every grid point's Tune loss (0.088–0.113) is below v6's own (0.125), and the selected point scores 0.109 on Validation.
- **Why.** v6's dark slope is 0.923, slightly below 1. A tone trim steepens the dark end, which moves the slope towards 1 and lowers the loss.
- **When it would bite.** The limit (0.136) is reached only past a slope of about 1.14, a much stronger darkening than any grid point.
- **What did the filtering.** Gates that were already there: shadow safety against the master (43 points) and catastrophic per-window regression (120 points).
- **What this means.**
  - The new gate removed the old black-crush gate's bias against moving towards the master, and it would catch flattening or a much stronger darkening.
  - It did not bound this search's darkening. The shadow and per-window gates did that, together with the sheets.

## Ceiling check (before the search)

Tune only, the frames cached by the v7 trim fit (26 uploads × 9 frames), mean
|log2| error against the HDR rendition, code luma above 0.03
(`dataset/analysis/ceiling-check-v1.json`):

| | luminance | chroma |
|---|---:|---:|
| decode only | 0.166 | 0.276 |
| decode + full trim (v1 grids) | 0.117 | 0.173 |
| finer static grids, 33 × 9, pooled | 0.115 | 0.162 |
| 33 × 9 refitted per upload (oracle) | 0.080 | 0.141 |
| full trim + a per-upload level (oracle) | 0.111 | — |

- Finer static grids gain little, and a per-upload level gains 6%.
- The remaining room is the per-upload shape of the correction (−32%), which no static preset can reach.
- This did not change v8's scope. It is why the next step, a static 17³ LUT (`experimental-youtube-lut`), is studied separately on new data.

## Data

`data_video/youtube-4k-v3/manifest.json` has 237 ten-second windows, three per upload. Each window pairs YouTube's HLG rendition (VP9.2) with YouTube's own SDR rendition of the same upload, at 3840 × 2160. Splits are by upload.

| | Tune | Validation | Test |
|---|---:|---:|---:|
| K-Choreo uploads / windows | 24 / 72 | 26 / 78 | 12 / 36 |
| Fancam uploads / windows | 8 / 24 | 3 / 9 | 6 / 18 |

- Tune and Validation are v2's two splits plus 7 new uploads. v2's Test (read once, for v7) is in no split.
- **Test.** 18 new uploads from `HDR_SDR_pairs_4K_8` and `_9`:
  - KBS Kpop 11 and KBS WORLD TV 1;
  - GREATDESTINATION 5 and ITZYMIDZY 1.
  - Until the one-shot Test, only ffprobe and stream copy touched them.
- **Exclusions.** The alignment policy excluded 9 Tune/Validation windows (v2's) and 2 Test windows.
- The Frozen holdouts of the open-content sets were not opened.

## Method

- **Yardsticks and anchor.** Both are v7's. The anchor is `calibrated-v6-youtube` under `youtube-hlg-v2`.
- **Search.** A tone × level grid on v6's curve with chroma trim 1:
  - tone trim from 0.25 to 1 in steps of 0.05 (16 values);
  - level ×1.000 to ×1.300 in steps of 0.025 (13 values);
  - 208 points in all, IDs `grid_tXXX_lYYYY`.
- **Gates on Tune.** Every gate above, plus a lower shape objective than both v6 and v7.
- **Shortlist.** The best two points per tone value by Tune absolute, 32 in all, were scored on Validation. There a candidate had to beat both v6 and v7 on both objectives and hold the regression gates.
- **Selection.** The lowest Validation absolute objective was frozen (`results/youtube-4k-v3/selected.json`).
- **Splits in memory.** One split is held in memory at a time (`PresetStudy.eachSplit`). Tune and Validation together exceed the process limit of 16,384 IOSurface-backed buffers.

### Decision trail (all on Tune/Validation; Test sealed throughout)

| | Tune abs | Tune shape | Validation abs | Validation shape |
|---|---:|---:|---:|---:|
| v6 | 0.0937 | 0.1007 | 0.1008 | 0.1050 |
| v7 | 0.0850 | 0.0921 | 0.0931 | 0.0976 |
| **candidate (`grid_t090_l1150`)** | **0.0729** | **0.0751** | **0.0826** | **0.0838** |
| `grid_t075_l1100` (= `experimental-youtube-tone-trim`) | 0.0737 | — | 0.0840 | 0.0850 |
| candidate without trim | 0.1304 | 0.1007 | 0.1326 | 0.1049 |
| candidate, tone trim only | 0.0807 | 0.0829 | 0.0894 | 0.0905 |
| candidate, chroma trim only | 0.1227 | 0.0928 | 0.1260 | 0.0981 |
| candidate, area-aware highlights on (the player's defaults) | 0.0727 | 0.0749 | 0.0824 | 0.0836 |
| v6, skin protection and area-aware highlights on | 0.1386 | 0.1393 | 0.1380 | 0.1370 |
| candidate, skin protection and area-aware highlights on | 0.1176 | 0.1172 | 0.1191 | 0.1179 |

- **Tune gates.** 88 of the 208 points passed every gate. Rejections: catastrophic per-window regression 120, shadow safety 43, shadow lift 2. All 32 shortlisted points passed Validation.
- **Tone and level go together.** "Without trim" keeps the raised level, which is why its absolute score is worse than v6's.
- **The experimental preset.** The user's experimental preset is a grid point. It passed every gate, and it scores 0.0014 above the selected one on Validation.
- **Consistency.** Where v2's and v3's search rows share windows, they agree to 4e-16 (`scripts/youtube-4k-v3-consistency.py`).

## Cost

v8 runs the same kernel as v7: the trim is a Metal function constant, and its strength does not change the work. v7's measurement holds (M2, release, `HDRBenchmark --sdr-transfer youtube-hlg-v2`):

- **3840 × 2160.** +0.59 ms per frame over v6. This exceeds the design's +0.3 ms limit.
- **2560 × 1440.** +0.25 ms per frame over v6.

No new benchmark was run.

## Sheets

`COMPARE=calibrated-v8-youtube OUT=.build/tmp/youtube-preset-sheets-v8 scripts/render-youtube-preset-sheets.sh` writes v6 | v8 | darker share | HDR master. It covers six Validation windows at two times each, for a 2.0× display (not committed).

- **Display mean.** It changes by −3% to +3.5%: K-Choreo `0FCM13lr2xU` 0.311 → 0.302, the others up 1–3%. The share above 1.5× white is unchanged within 0.3 points.
- **Two sheets inspected at full resolution** (`y4k_h4ItEqfGPzY_w40` t=7, `k4k_0FCM13lr2xU_w40` t=2):
  - v8 has slightly darker backgrounds and slightly less saturated stage lime, closer to the master;
  - neither shows banding, dark noise in the audience silhouettes, or a shift in skin hue.

## Limits

- **Stage content only.** K-Choreo studio stages and concert fancams. Other content is untested.
- **HLG uploads only.** SDR derived from a PQ upload is untested.
- **Post-hoc gate.** The dark gate replaced a gate that had rejected a candidate the user liked. It was validated before use, and Test was new. Still, it is one study's evidence, and the gate was chosen after seeing that candidate.
- **Darker dark end.** Near-black contrast loss and structure error rise. Neither reads the master, but the darker shadows are the change to judge by eye. One Test upload, a dim K-Choreo stage, gets worse by up to 11%.
- **Test is spent.** The record `data_video/youtube-4k-v3/test-opened.json` makes `preset-study` refuse to read it again. The next candidate needs new uploads; v9 Test windows are being cut into `data_video/youtube-v9-sections/` for that.
- **Cost at 4K** exceeds the design's limit, as for v7.
- **Display convention.** As before, "on screen" assumes HLG reference white at SDR white.

## Player behaviour

- **By decode** (`HDRPresetResolver.configuration(for:decode:)`):
  - under `youtube-hlg-v2`, `calibrated-v8-youtube` is itself;
  - under `youtube-hlg`, it resolves to `calibrated-v6-youtube`;
  - under any non-YouTube decode, it resolves to `calibrated-v5`.
- **Rebuilds.** Y and the settings window rebuild the configuration (`decodeSwitchChangesPreset`).
- **Without active EDR**, the safe SDR fallback drops the level and the trim.
- **Tests.**
  - `YouTubePresetTests`: `testV8IsGridT090L1150OnV6`, `testV8FollowsTheDecode`, `testV8SafeSDRFallbackDropsLevelAndTrim`;
  - `YouTubeTrimTests`: the list of trimmed presets.
  - Full suites pass: player 235 (14 skipped), core 213, calibration 258 (5 skipped).

## Reproduce

```bash
python3 -I dataset/acquisition/youtube-4k-v3/cut_windows.py "$PWD"   # 237 windows
python3 -I dataset/analysis/ceiling_check.py "$PWD"                   # ceiling check, Tune only
scripts/youtube-4k-v3-search.sh dark-gate                            # validates the metric on v6, freezes the gate
scripts/youtube-4k-v3-search.sh search                               # 208-point grid, then check; about 1 h 50 min
python3 -I scripts/youtube-4k-v3-consistency.py results/youtube-4k-v2/search.json results/youtube-4k-v3/search.json
scripts/youtube-4k-v3-test.sh                                        # Test refuses a second run
COMPARE=calibrated-v8-youtube scripts/render-youtube-preset-sheets.sh
```
