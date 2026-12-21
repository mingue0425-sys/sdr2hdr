# A preset beyond calibrated-v6-youtube (4K K-Choreo and fancams, 2026-11-14)

## Result

`calibrated-v7-youtube` is a new, opt-in preset for SDR that YouTube derived
from an HLG upload, played with the player's default YouTube decode
(`youtube-hlg-v2`). It is `calibrated-v6-youtube` plus a correction of the
decode itself (a "trim"), with all nine values searched together. On a
one-shot Test set of 13 uploads that no calibration and no fit had seen, it
beats v6 on both yardsticks, by about 5%.

| Test: 13 uploads, 38 windows | on screen (absolute) | shape only |
|---|---:|---:|
| v5, YouTube decode | 0.685 | 0.183 |
| v5, plain decode | 0.250 | 0.271 |
| V2, plain decode | 0.296 | 0.306 |
| YouTube decode, no expansion, reference white at SDR white | 0.148 | 0.122 |
| `calibrated-v6-youtube` | 0.1178 | 0.1221 |
| **`calibrated-v7-youtube`** | **0.1122** | **0.1162** |
| v6, skin protection on and area-aware highlights on | 0.1383 | 0.1399 |
| v7, skin protection on and area-aware highlights on | 0.1324 | 0.1343 |

The preregistered criterion was below v6 on both yardsticks, pooled over all
Test windows (`PresetStudy.successCriterion(anchor:)`). Verdict:
`CANDIDATE_BEATS_V6`. Artifacts: `results/youtube-4k-v2/test.json`.

The last two rows are not the player's defaults. They were until 2026-11-11; since then skin protection is off by default and only area-aware highlights are on. No Test row measures either preset at today's defaults. On Tune/Validation the candidate with area-aware highlights alone scores 0.0891 / 0.0935, against 0.0889 / 0.0934 without them (`check.json`), so the first two rows are close to what the player shows.

Reported, not gated:

| Test windows | windows | absolute: improved, median v7 / v6 | shape: improved, median v7 / v6 |
|---|---:|---:|---:|
| K-Choreo (10 uploads) | 29 | 83%, 0.991 | 93%, 0.985 |
| Fancams (3 uploads) | 9 | 100%, 0.923 | 100%, 0.931 |
| All | 38 | 87%, 0.949 | 95%, 0.957 |

- Per window, v7 / v6 absolute runs from 0.78 to 1.02. The five windows that get worse are K-Choreo and worsen by at most 2%.
- Mean per-window objective: K-Choreo 0.1335 → 0.1282 (−3.9%), fancams 0.0675 → 0.0605 (−10.4%).
- One Test window (`y4k__ctSy8xDjmI_w40`) was excluded by the alignment policy before scoring, for both presets.

**How large this is.** The gain is small. For the typical K-Choreo window it
is about 1%. Nearly all of it is colour: saturation error falls from 0.082 to
0.069 and the share of over-saturated samples from 8.1% to 3.6%. Luminance,
midtone and shadow errors do not move (0.160 → 0.160, 0.163 → 0.163,
0.188 → 0.189). Two numbers get slightly worse: skin-hue error 0.030 → 0.033
and highlight overshoot 1.6% → 2.1%.

The player's default stays `calibrated-v6-youtube`. v7 is selected with
`--preset calibrated-v7-youtube` or in the settings window.

## What the preset is

| | v6-youtube | v7-youtube |
|---|---:|---:|
| output level | 4.264 | 4.344 |
| peak / paper white | 5.52 | 2.36 |
| highlight strength | 0.034 | 0.108 |
| contrast | 0.29 | 0.71 |
| saturation compensation | 0.17 | 0.73 |
| shadow protection | 0.51 | 0.84 |
| temporal stability | 0.81 | 0.66 |
| tone trim | 0 | 0.044 |
| chroma trim | 0 | 0.928 |
| mastering headroom | 1.178 | 1.167 |

- **The trim** corrects what the `youtube-hlg-v2` decode leaves over. It is two 13 × 3 grids over SDR code luma and saturation, fitted on Tune only (`dataset/analysis/youtube-hlg-trim-v1.json`, `dataset/analysis/fit_youtube_trim.py`): a luminance gain and a chroma gain, each scaled by a strength from 0 to 1. It runs before the output level, in `HDRColorMath.youtubeTrim` and in the shader.
- **The chroma trim is nearly full (0.93)** and carries the result. The chroma grid lowers chroma in bright near-neutral colours (by up to 1 log2 above code luma 0.8) and in mid-saturation midtones (0.1–0.3 log2). It raises chroma in dark near-neutral colours (up to +0.5 log2 below code luma 0.1) and slightly in fully saturated ones. On Test the over-saturated share falls from 8.1% to 3.6%.
- **The tone trim is nearly off (0.04), and the search's path decided that, not a limit of the trim.** The luminance grid darkens the dark end by up to 0.75 log2, which the data supports (see "Decision trail"). Of the 32 seeds (tone trim 0.25–1), 22 failed the black-crush gate, which allows no increase over v6, and one passed every Tune gate: `seed_05`, tone trim 0.25, chroma trim 1, level ×1.1 (absolute 0.0918, shape 0.0900). One of the 256 global samples also passed: `global_227`, tone trim 0.033 (absolute 0.0895, shape 0.0967). The local rounds centre on the best absolute score, so both ran around `global_227` with radii 0.10 and 0.05 and could not reach a tone trim of 0.25. See "A stronger candidate the gate rejected".
- **The other seven values** moved a long way from v6 (peak ratio, contrast, saturation compensation) because the local rounds started from that one global sample, not from v6. Without its trim the candidate scores like v6 (see "Decision trail"), so these values are not individually meaningful.
- **Mastering headroom** is the curve's largest value, 1.167. The on-screen peak is 1.167 × 4.344 = 5.07× SDR white (v6: 5.02×).

Held-out check of the grids alone (leave one upload out, Tune, code luma above 0.03, mean |log2| error against the HDR rendition):

| | decode only | decode + full trim |
|---|---:|---:|
| luminance | 0.163 | 0.117 |
| chroma | 0.275 | 0.174 |

## Data

`data_video/youtube-4k-v2/manifest.json`: 201 ten-second windows (three per upload) of 67 uploads, each with YouTube's HLG rendition and YouTube's own SDR rendition of the same upload, 3840 × 2160. Splits are by upload.

| | Tune | Validation | Test |
|---|---:|---:|---:|
| K-Choreo uploads / windows | 23 / 69 | 25 / 75 | 10 / 30 |
| Fancam uploads / windows | 3 / 9 | 3 / 9 | 3 / 9 |

- The 23 uploads of the first study (`docs/KCHOREO_4K_PRESET_REPORT.md`) are all in Tune or Validation: v6 was fitted on them, so none can serve as Test here.
- The trim grids were fitted on Tune. The search read Tune and Validation. Test was read once, after the candidate was frozen.
- The alignment policy excluded 9 Tune/Validation windows and 1 Test window whose two renditions do not line up.
- The Frozen holdouts of the open-content sets were not opened.

## Method

- Same yardsticks as the first study: error against the HDR rendition shown with HLG reference white (203 nits) at SDR white ("absolute"), and the same after removing one global level per row ("shape").
- Anchor: `calibrated-v6-youtube` under `youtube-hlg-v2`. On Tune a candidate must pass the first study's safety gates measured against the anchor (clipping and black crush not above the anchor's, shadow error, shadow lift and flicker within tolerance, no catastrophic per-window regression) and have a lower shape objective; passing candidates are ranked by the absolute objective.
- Search: 480 candidates. 32 seeds (v6's values with tone trim 0.25/0.5/0.75/1, chroma trim 0.5/1 and level ×1/1.1/1.2/1.3), 256 global Halton samples over nine dimensions, then two local rounds of 96 around the best passing candidate (radius 10%, then 5%).
- Selection: the Tune top 8 are scored on Validation, where both objectives must be below the anchor's and the regression gates must hold; the lowest Validation absolute objective is frozen.

### Decision trail (all on Tune/Validation; Test sealed throughout)

| | Tune abs | Tune shape | Validation abs | Validation shape |
|---|---:|---:|---:|---:|
| v6 | 0.0970 | 0.1042 | 0.1013 | 0.1051 |
| candidate (`local_025`) | 0.0889 | 0.0960 | 0.0934 | 0.0977 |
| candidate without trim | 0.0975 | 0.1043 | 0.1011 | 0.1052 |
| candidate, tone trim only | 0.0961 | 0.1031 | 0.1001 | 0.1043 |
| candidate, chroma trim only | 0.0903 | 0.0972 | 0.0944 | 0.0986 |
| candidate, area-aware highlights on (the player's defaults) | 0.0891 | 0.0959 | 0.0935 | 0.0976 |
| v6, skin protection and area-aware highlights on | 0.1425 | 0.1431 | 0.1370 | 0.1360 |
| candidate, skin protection and area-aware highlights on | 0.1341 | 0.1358 | 0.1290 | 0.1292 |

- 68 of 480 candidates passed the Tune gates; all of the Tune top 8 passed Validation.
- Without its trim the candidate is no better than v6: the seven curve values alone add nothing.
- Dark end: on near-neutral Tune pixels the HDR rendition is 0.70–0.92 log2 darker than the decode for code luma 0.005–0.083, so the grid's dark end follows the data. The black-crush gate counts paired samples, and the samples it counts are pairing outliers rather than crushed picture; the gate was left as preregistered.
- What is left after the trim (Tune): per hue sector the luminance residual median is +0.02 to +0.07 log2 and the hue differs by at most 1.7°; per upload the mean residual is within ±0.09 log2 except one upload (−0.37). The remaining error is fine-grained scatter inside a frame (0.16 rms) with no sign of local tone mapping. No hue term, per-scene level or local operator is indicated by this data.

## A stronger candidate the gate rejected

The search's best-scoring candidates were not eligible. `seed_21` is v6's seven values with tone trim 0.75, chroma trim 1 and the level raised by 10% (4.690). It failed one Tune gate, black crush, and nothing else:

| Tune / Validation only (Test not read) | Tune abs | Tune shape | Validation abs | Validation shape |
|---|---:|---:|---:|---:|
| v6 | 0.0970 | 0.1042 | 0.1013 | 0.1051 |
| v7 (selected, `local_025`) | 0.0889 | 0.0960 | 0.0934 | 0.0977 |
| `seed_21` | 0.0768 | 0.0794 | 0.0847 | 0.0854 |
| `seed_21` against v6 | −21% | −24% | −16% | −19% |
| `seed_21`, area-aware highlights on (the player's defaults) | 0.0767 | 0.0792 | 0.0846 | 0.0852 |
| v6, skin protection and area-aware highlights on | 0.1425 | 0.1431 | 0.1370 | 0.1360 |
| `seed_21`, skin protection and area-aware highlights on | 0.1229 | 0.1200 | 0.1206 | 0.1167 |

- **The gate.** Black crush is the share of paired samples the gate counts as crushed. On Tune it is 0.0234% for v6 and 0.0309% for `seed_21`; the tolerance is 0.0001 percentage points, so it failed. On Validation the two are equal (0.0165%) and `seed_21` would have passed every Validation gate. 50 of the 480 candidates failed on black crush alone.
- **Per window against v6**, absolute: Tune 74 of 74 improve (median ratio 0.77); Validation 95% improve (median 0.81, range 0.60–1.07).
- **What improves:** shadow error (Validation 0.150 → 0.112), luminance (0.115 → 0.102), midtones (0.113 → 0.103), over-saturated share (11.1% → 4.8%).
- **What gets worse:** near-black contrast loss (0.121 → 0.145), structure error (0.041 → 0.048), skin-hue error (0.036 → 0.038). These fit a darker dark end and are the reason to look at it before using it.
- **Status.** This is Tune/Validation evidence for a candidate the preregistered rule did not select. It was not scored on Test, and Test has been read once for v7, so a clean confirmation needs uploads that no step here has read. Check run: `.build/tmp/v7-tone-check/` (`check.json`; not committed).
- **Selectable for viewing.** At the user's request (2026-11-14) it is registered as `experimental-youtube-tone-trim` (`HDRConfiguration.experimentalYouTubeToneTrim`): opt-in, not a calibrated preset, same decode rules as v7. On-screen peak 5.52× SDR white. Sheets against v6: `COMPARE=experimental-youtube-tone-trim OUT=.build/tmp/youtube-preset-sheets-exp scripts/render-youtube-preset-sheets.sh`; two inspected (`k4k_0FCM13lr2xU_w40` t=2, `y4k_h4ItEqfGPzY_w40` t=7): darker shadows and backgrounds, closer to the master, no banding and no skin hue shift.

## Cost

GPU time per frame, median, M2, release build (`HDRBenchmark --sdr-transfer youtube-hlg-v2`; without that option the benchmark's decode is the preset's own and the trim does not run):

| | v6 | v7 | difference |
|---|---:|---:|---:|
| 3840 × 2160 | 2.57–2.59 ms | 3.17 ms | +0.59 ms |
| 2560 × 1440 (the player's YouTube download size) | 1.17 ms | 1.43 ms | +0.25 ms |

- The design's limit was +0.3 ms at 3840 × 2160. **v7 does not meet it at 4K**; it does at 1440p.
- Presets without a trim pay nothing: the trim is a Metal function constant, and the kernels with it are built only when a configuration has a trim under `youtube-hlg-v2` (`MetalContext.kernels(youtubeTrim:)`). v6's 2.57 ms equals the time before the trim existed (2.565 ms).
- Tried and not kept: `noinline` (slower), a branch-free variant without the clamps (−0.02 ms).

## Sheets

`scripts/render-youtube-preset-sheets.sh` writes v6 | v7 | darker share | HDR master for six Validation windows (four K-Choreo, two fancams) at two times each, as the player renders them with its defaults for a 2.0× display. Output: `.build/tmp/youtube-preset-sheets-v7/` (not committed).

- The display mean rises by about 1% in every sheet (0.311 → 0.314, 0.584 → 0.590, 0.176 → 0.178, …).
- Two sheets were inspected at full resolution (`k4k_yFTAYXDTjqI_w40` t=2, `y4k_h4ItEqfGPzY_w40` t=2): no banding and no hue shift on skin in either preset. v7 is slightly less saturated than v6, towards the master.

## Limits

- **Stage content only.** K-Choreo studio stages and three concert fancam uploaders. Other content (daylight, film, animation) is untested.
- **HLG uploads only.** The decode and the trim model YouTube's SDR derived from HLG. SDR derived from a PQ upload is untested.
- **Small gain.** About 5% pooled, about 1% for the median K-Choreo window, almost all of it from the chroma trim. Skin-hue error is 0.003 higher than v6's.
- **Test is spent.** A record beside the manifest (`data_video/youtube-4k-v2/test-opened.json`) makes `preset-study` refuse to read it again from any output directory. A new candidate needs uploads that no step here has read.
- **Cost at 4K** exceeds the design's limit (above).
- **Dark, noisy footage.** Below code luma 0.1 the chroma trim raises near-neutral chroma by up to 1.38×. The gates passed and two sheets were checked for banding and skin hue, but nothing here checks chroma noise in dark, noisy footage.
- **Not yet judged by eye** on the user's display. The difference from v6 is slightly lower saturation in strong colours; it may not be visible in ordinary viewing.
- **Display convention.** As in the first study, "on screen" assumes HLG reference white at SDR white; a 2.0× display compresses everything above 1.0, which neither yardstick includes.

## Player behaviour

- `calibrated-v7-youtube` under `youtube-hlg-v2` is itself; under `youtube-hlg` (the first decode, which the grids were not fitted for) it resolves to `calibrated-v6-youtube`; under any non-YouTube decode to `calibrated-v5` (`HDRPresetResolver.configuration(for:decode:)`).
- Y and the settings window rebuild the configuration for both YouTube presets (`decodeSwitchChangesPreset`).
- Without active EDR, the safe SDR fallback drops the level and the trim.
- Sources with a declared transfer (not the YouTube decode) never get the trim (`HDRConfiguration.effectiveYouTubeTrim(for:)`).
- Tests: `YouTubeTrimTests` (core, including GPU/CPU parity and the kernel split), `YouTubePresetTests` (player), `PresetStudyTests` (calibration).

## Reproduce

```bash
python3 -I dataset/acquisition/youtube-4k-v2/cut_windows.py "$PWD"   # 201 windows
python3 -I dataset/analysis/fit_youtube_trim.py "$PWD" dataset/analysis/youtube-hlg-trim-v1.json   # grids, Tune only
scripts/youtube-4k-v2-search.sh                                       # Tune/Validation only, about 2 h
scripts/youtube-4k-v2-test.sh                                         # Test refuses a second run
scripts/render-youtube-preset-sheets.sh
.build/release/HDRBenchmark --preset calibrated-v7-youtube --sdr-transfer youtube-hlg-v2 --width 3840 --height 2160
```
