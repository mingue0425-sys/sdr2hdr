# A preset beyond calibrated-v8-youtube: a static 17³ LUT trim (2026-11-16)

## Result

`calibrated-v9-youtube` is v6's tone curve with the YouTube decode trim read from a static 17³ table over the SDR
R'G'B' codes (youtube-hlg-lut-v1) instead of v8's 13×3 grid. It beat v6 and v8 on a one-shot Test of 18 new uploads.

| One-shot Test, 54 windows of 18 new uploads | on screen (absolute) | shape only |
|---|---:|---:|
| `calibrated-v6-youtube` (anchor) | 0.1059 | 0.1103 |
| `calibrated-v8-youtube` (to beat) | 0.0847 | 0.0853 |
| **`calibrated-v9-youtube`** | **0.0794** | **0.0789** |

- Verdict `CANDIDATE_BEATS_V8` (`results/youtube-lut-v1/test.json`). The criterion was fixed before Test was read: below v6 and below v8 on both yardsticks, pooled over all Test windows.
- Against v8 the gain is 6% (absolute) and 7.5% (shape). Against v6 it is 25% and 28%.
- On Validation (32 windows of youtube-4k-v3, the set v8 was selected on) the gain over v8 was larger: 0.0727 against 0.0826, and 0.0735 against 0.0838 on shape.

Per window, against v8 (absolute):

| | windows | improve on v8 | median ratio |
|---|---:|---:|---:|
| K-Choreo (2 uploads) | 6 | 6 | 0.835 |
| fancams (16 uploads) | 48 | 36 | 0.881 |
| all | 54 | 42 (78%) | 0.869 |

Against v6, 94% of windows improve on the absolute yardstick and 96% on shape (median ratios 0.654 and 0.613).

### Where it is worse than v8

12 windows from 5 uploads:
- **One fancam, `SESxme6qeyg`: 1.67–1.90× v8's loss in all three windows.** v8 scores unusually well there (0.043–0.046, about half its pooled loss), and v9 is still far better than v6 (0.075–0.081 against 0.123–0.127). Its dark slope loss is mixed: worse in one window, about equal in one, better in one. From the scores alone, this looks like an upload the grid happens to fit unusually well rather than a failure of the table; it was not inspected by eye.
- `6omfHd9-m2g`: +5% to +9% (3 windows).
- `GsLKpx2bIXk`, `w6608aDQlnE`, `9jWQrAZI-qE`: +0.2% to +2.5% (6 windows).

### Metrics, Test (preset settings, pooled)

| | v6 | v8 | v9 |
|---|---:|---:|---:|
| luminance error | 0.133 | 0.106 | **0.095** |
| midtone error | 0.134 | 0.106 | **0.095** |
| shadow error | 0.163 | 0.121 | **0.112** |
| diffuse-white error | 0.092 | 0.078 | **0.073** |
| highlight error | 0.094 | 0.084 | **0.081** |
| specular overshoot | 0.036 | 0.102 | 0.069 |
| over-saturated share | 0.097 | **0.049** | 0.052 |
| under-saturated share | 0.083 | **0.048** | 0.059 |
| highlight under-reach share | 0.039 | **0.029** | 0.041 |
| shadow lift share | 0.094 | **0.078** | 0.087 |
| near-black contrast loss | **0.300** | 0.328 | 0.332 |
| structure error | **0.039** | 0.047 | 0.043 |
| temporal flicker | 0.020 | 0.021 | **0.019** |
| dark slope loss (44 scored windows, mean) | 0.196 | 0.181 | **0.165** |
| black crush (max over windows) | 0 | 0 | 0 |

- Most of the gain is tone again: luminance, midtones, shadows and diffuse white move closer to the master.
- Colour is about where v8 put it. It is slightly worse on both saturation shares but better on hue.
- Near-black contrast loss is the one dark number that did not improve. It is 1% above v8 and 11% above v6, as on Validation for v8.

### Player settings

The study also scores the player's defaults (its `-player` rows). Under them v9 scores 0.1136 on Test against v6's 0.1397. The study has no v8 row under player settings.

## What the preset is

`HDRConfiguration.calibratedV9YouTube`, `lut_t095_l1150` of the search (`results/youtube-lut-v1/selected.json`):
- v6's seven curve values unchanged;
- decode trim from youtube-hlg-lut-v1 (`youtubeTrimTable = .lut`), tone 0.95, chroma 1;
- output level 6.8148537. This is v6's level × 1.15 × exp2(0.5 × 0.95). The table was shifted by −0.5 log2 so it never brightens, and the exp2 factor restores the fitted level.
- `youtubePeakScale` 0.715: see "Peak and the player" below.

Like v7 and v8 it belongs to the `youtube-hlg-v2` decode. Under `youtube-hlg` it resolves to v6, and under any other decode to v5. Without active EDR it falls back like v6, with no level and no trim. The player default stays v6.

### The table

`dataset/analysis/fit_youtube_lut.py` → `dataset/analysis/youtube-hlg-lut-v1.json` → `Sources/HDRCore/YouTubeTrimLUT.swift` and the shader twin (`emit_youtube_lut.py`).
- 17 knots per channel. Each knot holds two log2 corrections (luminance, chroma), read trilinearly.
- It was fitted by ridge regression with smoothing (ridge 1, smooth 10) on the trim fit's cached frames of the 32 Tune uploads of youtube-4k-v3. Every upload has the same weight. Validation and Test were never read.
- The fit was checked so that luminance never falls along rays from black.
- The corrections are clipped to [−1, 0.5], and luminance is then shifted so its maximum is 0.
- Evidence before the search (v9 notes, mean |log2| luminance at code luma > 0.03):
  - leave-one-artist-out on the 26 v2 Tune uploads: 0.1174 → 0.1022 against the 13×3 grid;
  - on v3's six new Tune uploads: 0.1257 → 0.0978.

## Search (Tune/Validation, v8's protocol)

- The same 208-point tone × level grid as v8, the same gates (catastrophic, shadow, shadow lift, v8's frozen master-referenced dark gate, per-window regression) and the same yardsticks. Like v8's search, it had to beat v7. The data was youtube-4k-v3 Tune/Validation; its Test was spent by v8 and not read.
- The recorded run used a work copy's binary of the same code, since ported to the main tree. Re-run with the main tree's build, the Validation check reproduces every row exactly (13 rows, `.build/tmp/v9-port-check/check.log`). The Test ran on the main tree's build.
- 112 of 208 points passed Tune (v8's search: 88). The rejections were catastrophic 96, shadow 32 and shadow lift 2. As in v8, the dark gate rejected nothing (Tune dark slope loss 0.087–0.104).
- All 32 Validation finalists passed. The best was `lut_t095_l1150`.

| Validation | v8 | v9 |
|---|---:|---:|
| absolute | 0.0826 | **0.0727** |
| shape | 0.0838 | **0.0735** |
| luminance | 0.0976 | **0.0837** |
| shadow | 0.1086 | **0.0871** |
| over-saturated share | 0.0487 | **0.0337** |
| near-black contrast loss | 0.1358 | **0.1230** |
| structure | 0.0505 | **0.0489** |
| dark slope loss | 0.1093 | **0.1008** |

Check rows on Validation:
- tone only (chroma 0): 0.0813;
- with the raised level but no trim: 0.315; chroma only: 0.308. The level and the table only work together.

## Test data (v9)

- 18 4K uploads (list A: 2 K-Choreo, 16 fancams) that no earlier study, fit or search had read. 3 windows each, at 20/40/70% of the duration, 54 windows in all.
- Section downloads only (`dataset/acquisition/youtube-v9/fetch_sections.py`):
  - 18 s stream-copied sections of the VP9.2 HLG rendition and of YouTube's own SDR rendition;
  - each cut at the same keyframe with timestamps kept, rebased to 10 s;
  - no window was skipped, and every SDR rendition started on the HDR's frame (one at −1 ms).
- Re-fetched windows of the 7 uploads cut before the fetcher fix were byte-identical to the first cut (42 files).
- `dataset/acquisition/youtube-v9/build_manifest.py` writes `data_video/youtube-v9-sections/manifest.json`. It refuses sealed uploads and any upload in the v2, v3 or kchoreo manifests.
- Before the one-shot run, the media were read only through ffprobe packet headers and stream copy. The run (`scripts/youtube-v9-lut-test.sh`) left `data_video/youtube-v9-sections/test-opened.json` and refuses a second run.

## Peak and the player

The core's output ceiling is level × mastering headroom, 6.81 × 1.178 = 8.03× SDR white. The player maps that ceiling onto the display. The LUT darkens bright colours by different amounts, so v9 never comes near it:
- white comes out at 4.88×;
- the brightest output is a slightly yellow white, code (1, 1, 0.875), at 5.73× (a 128-step sweep finds the same knot).
- The white knot's correction is −0.535 log2 against −0.315 at (1, 1, 0.875). The trim acts before the tone curve, whose shoulder is not linear, so white loses more than the table value alone suggests.

Mapped from 8.03×, highlights would have been compressed for headroom that is never used.

`HDRConfiguration.youtubePeakScale` (0 < s ≤ 1) carries the real peak over the ceiling, rounded up. The presentation reads it through `effectivePresentationPeak(for:)`:
- the player's mastering headroom (`PlaybackController.presentationMasteringHeadroom`);
- HDRWindow's overlay;
- HDRSample's area sheets.

The scale applies only while the tone trim is in effect. Other decodes and the SDR fallback get 1, and so does any player run with `--peak` or `--paper-white`: those change the curve, so the measured peak no longer holds.

| preset | ceiling | real peak | scale |
|---|---:|---:|---:|
| `calibrated-v9-youtube` | 8.03 | 5.73 | 0.715 → 5.74 |
| `experimental-youtube-lut` (tone 1 at v6's level) | 5.02 | 3.52 | 0.703 |
| v6, v7, v8, experimental tone trim | — | within 2% of the ceiling | 1 |

The core's own ceiling (its clamp and gamut compression) is unchanged, so the output Test scored is unchanged.

`YouTubeV9PresetTests`:
- sweeps the codes (65³) at temporal adaptation 1 and checks that each LUT preset's peak bounds its output within 1%, and that the grid presets keep their ceiling;
- checks the GPU path at the brightest codes.

Adaptation 1 is the strongest the player reaches: scene averages are clamped at 0.001, which adapts to just below 1. Scene statistics move only the shadow band, and the area and skin reductions only lower the output.

## Cost

GPU time per frame at 3840 × 2160 on an M2 (`HDRBenchmark`, 120 frames, median of two runs):

| | p50 | p95 |
|---|---:|---:|
| v6 | 2.72 ms | 3.32 ms |
| v8 (grid trim) | 3.29 ms | 4.09 ms |
| v9 (LUT trim) | 3.48 ms | 4.51 ms |

Presets without the trim are unaffected.

## Sheets

`BASE=calibrated-v8-youtube COMPARE=calibrated-v9-youtube OUT=.build/tmp/youtube-preset-sheets-v9 scripts/render-youtube-preset-sheets.sh` writes v8 | v9 | changed share | HDR master for the six Validation windows at two times, for a 2.0× display (not committed). Each panel is mapped from its own real peak.
- Display means move by under 0.02 (the largest change is on a K-Choreo window: 0.302 → 0.320).
- The share above 1.5× white is within 0.5 points of v8's.
- In the two sheets inspected (one K-Choreo, one fancam), there is no banding in light beams at full resolution and no visible hue shift on skin.

## Limits

- The gain over v8 is smaller on Test (6%) than on Validation (12%). One in five windows is worse than v8, and one upload by up to 1.9×.
- The table is fitted to YouTube's own SDR rendition of HLG uploads. It corrects that pipeline, not SDR in general, and resolves away under other decodes.
- Near-black contrast loss stays above v6's (0.332 against 0.300), as with v8.
- v9 was not scored on Test against v8 under player settings: the study's player rows compare against v6 only.
- **Pure white is darker than the near-white just below it in blue.** White comes out at 4.88× SDR white, (1, 1, 0.94) at 5.18× and (1, 1, 0.875) at 5.63× (v8: 5.73×, 5.56×, 5.46×).
  - A warm light clipped to pure white with a slightly yellow rim can show a core up to about 13% dimmer than its rim.
  - Other near-white tints (bluish, pink, deeper orange) stay below white, as under v8.
  - The sheets show no such ring at their scale. The fit's monotonicity check covers rays from black, not this direction.
  - A refit could constrain it; that would be a new preset and need a new Test.

## Reproduce

```bash
python3 -I dataset/analysis/fit_youtube_lut.py "$PWD" dataset/analysis/youtube-hlg-lut-v1.json
python3 -I dataset/analysis/emit_youtube_lut.py dataset/analysis/youtube-hlg-lut-v1.json "$PWD"
scripts/youtube-lut-v1-search.sh             # the search (Tune/Validation), results/youtube-lut-v1/
python3 -I dataset/acquisition/youtube-v9/build_manifest.py "$PWD"
scripts/youtube-v9-lut-test.sh                # one-shot; refuses a second run
```
