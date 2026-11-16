# A preset beyond calibrated-v5 for YouTube HDR renditions (4K K-Choreo, 2026-11-11)

## Result

`calibrated-v6-youtube` is a new, opt-in preset for SDR that YouTube derived
from an HLG upload, played with the player's default YouTube decode
(`youtube-hlg-v2`). On a one-shot Test set of 7 uploads that no calibration had
seen, it beats `calibrated-v5` on both yardsticks, under the YouTube decode
and under the plain decode. Every Test window improves.

| Test: 7 uploads, 21 windows | on screen (absolute) | shape only |
|---|---:|---:|
| v5, YouTube decode (the player's default today) | 0.751 | 0.169 |
| v5, plain decode (Y) | 0.228 | 0.238 |
| V2, plain decode | 0.311 | 0.273 |
| YouTube decode, no expansion, reference white at SDR white | 0.138 | 0.108 |
| **`calibrated-v6-youtube`** | **0.106** | **0.108** |
| v5, YouTube decode, player defaults (skin protection, area highlights) | 0.752 | 0.166 |
| `calibrated-v6-youtube`, player defaults | 0.124 | 0.124 |
| `calibrated-v6-youtube`, player defaults with skin "약하게" | 0.112 | 0.112 |

Per window, new / v5 under the YouTube decode: absolute 0.085–0.285, shape
0.33–0.94, player defaults 0.085–0.288. New / no-expansion decode, absolute:
0.60–0.88. Artifacts: `results/kchoreo-4k/test.json`.

The preregistered criterion was below v5 under the YouTube decode and below
v5 under the plain decode, on both yardsticks
(`PresetStudy.successCriterion`). Verdict: `CANDIDATE_BEATS_V5`.

At the user's request (same day) it is now the player's default preset, and
skin protection is off by default (`PlayerOptions.defaultPreset`,
`PlayerOptions.skinProtection`). Under non-YouTube decodes the player still
uses `calibrated-v5`. `HDRPresetResolver.productionDefault`, used by
HDRSample, HDRBenchmark and the calibration tools, stays `calibrated-v5`.

## What the preset is

| | v5 | v6-youtube |
|---|---:|---:|
| output level (YouTube decodes only) | 1 | 4.264 |
| peak / paper white | 6.93 | 5.52 |
| highlight strength | 0.86 | 0.034 |
| contrast | 0.80 | 0.29 |
| saturation compensation | 0.42 | 0.17 |
| shadow protection | 0.74 | 0.51 |
| temporal stability | 0.48 | 0.81 |
| mastering headroom | 6.93 | 1.178 |

- **Why the level.** The YouTube decode returns light relative to the HLG peak: SDR white is the 1000-nit peak and HLG reference white (203 nits) lands at 0.2. In EDR, 1.0 is SDR white, so under v5 the whole picture sits about 5x below the HDR rendition, and only v5's highlight expansion rises above SDR white. Level 4.26 puts reference white at 0.87× SDR white; 1000/203 = 4.93 would put it exactly at SDR white.
- **Why almost no expansion.** The decoded HLG shape already holds the master's highlight-to-midtone range. v5's expansion on top of it overshoots specular peaks about 2.3x.
- **Mastering headroom** is the curve's largest value, luminance 1 at the temporal factor's upper bound 1.06: 1.178. The presentation therefore maps the real on-screen peak (5.02× SDR white) onto the display, not v5's 6.93 × level.
  - Test scored the candidate at 1.168, the value at factor 1 (`results/kchoreo-4k/candidate.json`).
  - Scores were identical at 1.168 and at headroom = peak ratio 5.52 (`check.json`), so 1.178, which lies between, scores the same.
- **Paper white** is v5's. In EDR playback it acts only through peak / paper white.

## Data

- `data_video/4K` (= `HDR_SDR_pairs_4K_1`), `HDR_SDR_pairs_4K_2`, `HDR_SDR_pairs_4K_3`: 23 complete KBS K-Choreo uploads. YouTube VP9.2 HLG (format 337) and YouTube's automatic SDR (format 315) of the same upload, 3840×2160, 60 fps. There is no `HDR_SDR_pairs_4K_4` folder.
- Left out: `rTyxh15BCsw` is a sealed Frozen ID of open-content v2 (only its info JSON is here; never read). `4K/jIv-ebTYGrU` is an incomplete copy; the complete one in `_2` is used.
- Windows (`dataset/acquisition/kchoreo-4k/cut_windows.py`, `data_video/kchoreo-4k/manifest.json`):
  - three 10 s windows per upload, at 20%, 40% and 70% of the duration, stream-copied and rebased to 0;
  - the parts are read through ffmpeg's concat protocol, so no joined copy is written;
  - HDR keys every 5 s and SDR every 5.033 s, so the renditions share almost no keyframe. Each starts at its own keyframe (HDR keyframe within 30 s before the target with the nearest SDR keyframe), at most 0.83 s apart. The alignment matcher (±2 s) recovers the offset.
- Splits by upload, inherited from open-content v2:
  - Tune: 7 uploads already in its Tune;
  - Validation: 9 uploads already in its Validation;
  - Test: the 7 uploads in no manifest (`1ids5z_DRPo`, `EEUR2TRM9XQ`, `ShWikZ_Kbnk`, `uTsDU-BrS0U`, `Zsm9Sf4D9LY`, `a2RiqFAohlo`, `nI6Zp5P13Ow`). `a2RiqFAohlo` is the same song as Tune's `rjQX-XKilF8`, a week later.
- The alignment policy rejected 5 windows before any scoring: `jIv-ebTYGrU` w70, `rjQX-XKilF8` w40/w70, `BQPWd1npLic` w20/w70. Tune 19 and Validation 25 windows remain. All 21 Test windows passed.

## Method

`HDRCalibrate preset-study` (`Sources/HDRCalibration/PresetStudy.swift`):
- **Same engine as the V4 runner.** Same preparation (V2 repository, V6 matcher), GPU evaluator, metrics and V4 weights.
- **Why the V4 runner cannot do this.** Its declared-source path replaces the preset on these pairs with a fixed reconstruction (no expansion), so every candidate scores the same there. That is why rounds 4–7 could not move the choice for broadcast pairs.
- **The comparison.** Here the decode is held fixed at `youtube-hlg-v2` and only the preset changes, as in the player.
- **Two yardsticks, both at EDR 1.0 = 203.3 nits** (v5's paper white, the convention of `scripts/append_master_panel.py`):
  - *absolute*: no level normalization, the level the player shows. This is the search objective.
  - *shape*: one gain per family (`family-midtone-gain`), the objective v5 was selected with. The candidate must beat v5 on it too.
- **Search.** 7 values (peak ratio, strength, contrast, saturation compensation, shadow protection, temporal stability, output level 1–8): 128 Halton global and 64 local candidates on Tune. The top 8 go to Validation; the lowest Validation absolute objective that passes every gate wins.

### Decision trail (all on Tune/Validation; Test sealed throughout)

1. **Shape only, six values, no level** (`results/kchoreo-4k/shape-only-6d/`). The winner is the decode with no expansion (peak ratio 1.38, strength 0.35): Validation 0.0926, equal to that decode's 0.0926. Under absolute scoring at 203 nits it is worse than v5 (0.898 vs 0.768). The shape yardstick fits away exactly the error that matters here, the level. Not shipped.
2. **Output level added** (`HDRConfiguration.youtubeOutputLevel`, default 1, so every existing preset is unchanged).
   - With gates anchored on v5 (`results/kchoreo-4k/level-gated-on-v5/`), the shadow-lift gate measured against a picture 5x too dark capped the level at 2.6: Validation 0.253.
   - Of the 69 candidates better on Tune, 68 were rejected by that gate alone.
3. **Gates re-anchored once**, then frozen (type comment of `PresetStudy`). Each one-sided gate is anchored on the row that is conservative on its side:
   - crush, shadow error, flicker, clipping, per-pair catastrophic, and the Validation highlight/midtone/hue regressions: against v5;
   - shadow lift: against the no-expansion decode at reference white + 0.005;
   - objective: below v5 on both yardsticks.
   - Selected `local_027`: Validation absolute 0.0869 (v5 0.768, plain v5 0.203, no-expansion decode 0.120), shape 0.0927 (v5 0.159).
4. **Before Test.**
   - The success criterion was extended to the plain-decoded v5.
   - The player-default handling was frozen; see below.
   - Test was then read once.

## Skin protection at the new level

Skin protection's YouTube ceiling (0.65× SDR white) is applied after the
level, in on-screen units, so it keeps meaning what the user asked for twice
(stronger protection under the YouTube decode). At level 4.26 ordinary faces
(about 0.87× SDR white in the masters) are above that ceiling and are held
near 0.7. That is the whole cost of the player defaults; area-aware
highlights cost nothing (Tune/Validation `check.json`):

| Test | absolute | shape |
|---|---:|---:|
| preset settings | 0.106 | 0.108 |
| skin protection on (player default) | 0.124 | 0.124 |
| skin protection "약하게" | 0.112 | 0.112 |

The player keeps the user's setting. "약하게" or "끔" is closer to the HDR
rendition.

**Visible artifact with skin protection on.**
- What is affected: cream and pale fabric also passes the skin colour test. On a sheet (`Yy5W59zJn_A` w20, 7 s) a cream fur stole sits far above the ceiling, where the roll-off slope is 0.02.
- What it does: the stole becomes a flat grey-beige patch, and faces turn greyish. The master shows both bright and textured.
- Why v5 avoided it: under v5's YouTube mode such surfaces rarely rose that high.
- Recommendation: with this preset, start with skin protection "끔".
- Possible fix, not made here because it changes what the user asked skin protection to do: let skin protection act only on what the curve adds, never below the level-scaled source. With this preset's almost flat curve it would then do almost nothing.

## Outside YouTube renditions

The output level applies only to the YouTube decodes. Under any other decode
this preset's curve is nearly flat, so the player resolves it to
`calibrated-v5` there (`HDRPresetResolver.configuration(for:decode:)`).

Film cross-check (`results/kchoreo-4k/crosscheck.json`):
- Scope: the open-content v2 film pairs, Tune and Validation only, 10 windows. Frozen pairs are dropped before any path is resolved.
- Setup: both presets at v5's paper white.
- Values are candidate / v5 by family, each cell shape | absolute:

| decode | Sol Levante (T) | StEM3 (T) | StEM2 (V) | Sparks (V) |
|---|---:|---:|---:|---:|
| plain | 1.49 \| 1.64 | 1.22 \| 0.86 | 1.52 \| 0.72 | 1.09 \| 0.94 |
| film (toe) | 1.58 \| 1.86 | 1.54 \| 0.83 | 1.40 \| 0.67 | 1.16 \| 0.97 |

- On shape the candidate's curve loses to v5 on every film family.
- So it is a YouTube-decode preset only, and the fallback to v5 is required.

## Sheets

`scripts/render-youtube-preset-sheets.sh` renders 10 frames from 5 Validation
windows as `v5 | v6-youtube | darker share | HDR master`, with player
defaults, mapped for a 2.0× EDR display (`.build/tmp/youtube-preset-sheets/`,
third-party frames, not committed). The master panel is the HLG rendition at
a 1000-nit display with reference white at SDR white
(`append_master_panel.py --hlg`).

Mean display level (1.0 = SDR white), measured from the sheets:

| window | v5 | v6-youtube | master |
|---|---:|---:|---:|
| 0FCM13lr2xU w40, 2 s | 0.110 | 0.296 | 0.311 |
| 72EnmzVeOOw w40, 2 s | 0.174 | 0.416 | 0.449 |
| Yy5W59zJn_A w20, 7 s | 0.276 | 0.696 | 0.703 |
| sQcbGTVzzVQ w70, 2 s | 0.096 | 0.258 | 0.256 |
| yFTAYXDTjqI w40, 2 s | 0.209 | 0.571 | 0.544 |

Medians agree as closely. v5's YouTube mode is 2.5–3× darker than the master
on these frames.

## Limits

- **One content family.** All pairs are KBS K-Choreo stage uploads. Round 7 showed the YouTube decode holds for other uploaders' HLG renditions; this preset's level has not been tested on them.
- **Single-use Test, 7 uploads.** Test is now spent for this candidate.
- **Display convention.** "On screen" assumes the HDR rendition is shown with HLG reference white (203 nits) at SDR white, as in BT.2408 and the project's sheets. The user's MacBook Air (2.0× headroom) compresses everything above 1.0. That is a presentation step neither yardstick includes.
- **Not yet judged by eye** on the user's display.
- **Still images** use the YouTube decode setting but are sRGB, so the level does not apply. With this preset selected, stills get its nearly flat curve; v5 is the better choice for stills.

## Player behaviour

- `PlayerOptions.baseConfiguration()` resolves `calibrated-v6-youtube` to `calibrated-v5` under any non-YouTube decode.
- Y and the settings window rebuild the whole configuration for this preset (`decodeSwitchChangesPreset`). For other presets they still switch only the decode.
- The presentation maps from `masteringHeadroom × level` (`PlaybackController.presentationMasteringHeadroom`), 5.02 here.
- Without active EDR, the safe SDR fallback drops the level along with the curve.
- Tests: `OutputLevelTests` (core, including GPU/CPU parity at level 4.9) and `YouTubePresetTests` (player).
- Test runs: core 182 and player 137 pass; calibration 227 pass, 5 skipped as before.

## Reproduce

```bash
python3 -I dataset/acquisition/kchoreo-4k/cut_windows.py "$PWD"   # 69 windows, 4.5 GB
results/kchoreo-4k/run-search.sh                                  # Tune/Validation only
.build/release/HDRCalibrate preset-study --manifest data_video/kchoreo-4k/manifest.json \
  --output-dir results/kchoreo-4k --phase check --candidate results/kchoreo-4k/candidate.json
results/kchoreo-4k/run-test-and-crosscheck.sh                     # Test refuses a second run
```
