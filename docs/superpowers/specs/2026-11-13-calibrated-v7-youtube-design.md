# calibrated-v7-youtube: design (2026-11-13)

## Goal

A preset that beats `calibrated-v6-youtube` on SDR that YouTube derived from an
HLG upload, measured against the HDR rendition of the same upload, on uploads
no calibration has seen.

**What the user asked for:** a preset clearly better than v6-youtube, the best
preset today; work only inside this folder.
**Chosen approach (user, 2026-11-13):** saturation-aware tone trim, over a 3D
LUT and over re-searching the existing seven values.
**Assumption:** "better" is the project's yardstick (`HDRCalibrate
preset-study`, absolute and shape objectives against the HDR rendition), then
the user's eye on side-by-side sheets.

## Why the existing seven values cannot do it

Read-only diagnosis on the 7 Tune uploads of the 4K K-Choreo study (63 frame
pairs, 256×144, `.build/tmp/v7-diag/`, not committed):

- v6 is close to the best the seven values allow. The top 12 passing candidates
  of its search lie within 0.113–0.118 on Tune, and its overall level matches
  the masters (median log2 luminance error 0.000).
- What remains is systematic and the seven values cannot reach it. v6 is in
  effect "YouTube decode × level 4.26", and that decode uses one curve for
  neutral and coloured pixels:
  - neutral shadows come out 1.2–1.7× brighter than the master, midtones about
    10% darker, the top highlights about 10% short;
  - weak colour (skin) is about 20% more colourful than the master;
  - strongly saturated stage light has the opposite luminance error to neutral.
- A correction indexed by code luma and saturation removes much of it on
  uploads it was not fitted on (leave-one-upload-out, mean |log2| error):

| model | luminance | neutral | chroma ratio |
|---|---:|---:|---:|
| v6 | 0.145 | 0.101 | 0.265 |
| 13×3 bilinear grid (luma × saturation) | 0.109 | 0.064 | 0.165 |
| luma × saturation × hue bins (3D-LUT class) | 0.106 | 0.068 | 0.167 |

These are per-pixel errors. The project objective is not per-pixel, so its gain
is unknown until the search runs.

## Success criteria

1. With both trim strengths at 0, output is bit-identical to today on every
   kernel. v5, v6 and every other preset are unchanged.
2. **Preregistered, one-shot.** On the new Test split, `calibrated-v7-youtube`
   scores below `calibrated-v6-youtube` on both yardsticks (absolute and shape,
   203.3-nit white, preset settings, decode `youtube-hlg-v2`), pooled over all
   Test windows. Verdict `CANDIDATE_BEATS_V6` or `CANDIDATE_DOES_NOT_BEAT_V6`.
   Reported, not gated: the K-Choreo and fancam subsets, per-window ratios, the
   share of windows that improve, v5, the no-expansion decode, player-default
   rows.
3. GPU output matches the CPU reference with the trim on (NV12, P010, BGRA).
4. A neutral ramp and a ramp at each saturation column stay monotonic in
   luminance through the trim.
5. Added cost at 3840×2160 is at most 0.3 ms per frame (`HDRBenchmark`).
6. The user sees `v6 | v7 | HDR master` sheets from Validation windows.

If criterion 2 fails, the preset is reported as a failed candidate and is not
presented as better than v6.

## Mechanism: YouTube decode trim

A correction applied right after the `youtube-hlg-v2` decode, inside
`linearizeSignal` (Metal) and `HDRReference.process` (CPU). Every kernel that
linearizes (main, debug, temporal estimate, bright-area mask) sees the same
light.

```
x  = clamp(dot(signal, (0.2126, 0.7152, 0.0722)), 0, 1)   // code luma of R'G'B'
hi = max(signal.rgb);  lo = min(signal.rgb)
s  = (hi − lo) / max(hi, 0.10)                             // saturation, 0…1
L  = bilinear(luminanceGrid, x × 12, s × 2)                // log2, ≤ 0
C  = bilinear(chromaGrid,    x × 12, s × 2)                // log2
linear *= exp2(toneTrim × L)
Y   = dot(linear, kBT709Y)
k   = exp2(chromaTrim × C)
k   = min(k, Y / max(Y − min(linear.rgb), 1e-6))           // no channel below 0
linear = Y + (linear − Y) × k
```

- **Grids.** Two 13×3 tables: 13 knots over code luma (k/12), 3 over
  saturation (0, 0.5, 1). Fitted from data, fixed in code like the decode's 17
  knots, versioned `youtube-hlg-trim-v1`.
- **`L ≤ 0`.** The fit clamps the luminance grid at 0. Trimmed luminance never
  exceeds the decoded one, so `toneExpand`'s input stays in 0…1 and no output
  ceiling changes. The level absorbs any constant. The fit targets the master
  relative to its 1000-nit peak, where SDR white lands near the HLG peak, so
  the clamp removes little.
- **Saturation floor 0.10.** Below code 0.10 the denominator is fixed, so
  noise in dark pixels reads as near neutral rather than as strong colour.
- **Chroma scale** moves colour toward or away from neutral at constant
  luminance. The cap keeps every channel non-negative, so luminance is exact.
- **Scope.** Effective only for `youtubeHLGInverseLuminanceGain`
  (`youtube-hlg-v2`), the decode the grids are fitted against. Under every
  other decode both strengths act as 0.

## Fitting the grids

`dataset/analysis/fit_youtube_trim.py` → `dataset/analysis/youtube-hlg-trim-v1.json`.
Tune uploads only.

- **Frames.** 9 per upload at 10%…90% of the duration, each moved to 0.25 s
  after a multiple of 5 s, the same timestamp in both renditions; area-downscaled
  to 256×144 R'G'B' 16-bit. Parts are read through ffmpeg's concat protocol.
- **Alignment check.** A frame pair whose luma correlation is below 0.9 is
  dropped and counted.
- **Reference.** HLG display light at a 1000-nit peak, relative to that peak
  (`compare_youtube_hlg_ootf.py` convention).
- **Prediction.** The `youtube-hlg-v2` decode, converted to BT.2020.
- **Targets.** `L* = log2(Yref / Ypred)`; `C* = log2(chroma_ref / chroma_pred)`
  with chroma = 1 − min/Y in linear BT.2020, on pixels where both exceed 0.02.
  Both clipped to ±1.5. Pixels with reference below 0.5 nit or code luma below
  0.02 are left out.
- **Weights.** Every upload has the same total weight.
- **Solve.** Ridge-regularized bilinear least squares with second-difference
  smoothing along code luma. Sparse cells shrink to 0 (no correction).
- **Limits.** `L` to −0.75…0, `C` to −1…0.5. The x = 0 row copies the x = 1/12
  row.
- **Checks written to the JSON.** Leave-one-upload-out error table; monotonic
  luminance on a ramp per saturation column (the fit fails if violated).

## Configuration

- `HDRConfiguration.youtubeToneTrim: Float`, 0…1, default 0.
- `HDRConfiguration.youtubeChromaTrim: Float`, 0…1, default 0.
- `effectiveYouTubeTrim(for decode:)` returns both, 0 unless the decode is
  `youtubeHLGInverseLuminanceGain`.
- `SDRToHDRParameters` gains `youtubeToneTrim`, `youtubeChromaTrim` at the end
  of the struct (Swift mirror in the same order). At 0 the kernels skip the
  trim.
- `HDRColorMath.youtubeTrimLuminanceGrid`, `youtubeTrimChromaGrid` and
  `youtubeTrim(linear:signal:tone:chroma:)`; Metal twins.
- `CalibrationParameters` gains optional `youtubeToneTrim`, `youtubeChromaTrim`,
  omitted from the encoding when nil, so existing artifacts are unchanged.
- `HDRConfiguration.calibratedV7YouTube`, `calibrated-v7-youtube` in
  `HDRPresetResolver`. It joins `youtubeDecodePresets`: under `youtube-hlg`
  (v1) it resolves to `calibratedV6YouTube`, under any non-YouTube decode to
  `calibratedV5`.
- Mastering headroom is the curve's largest value, as in v6.

## Data and splits

New manifest `data_video/youtube-4k-v2/manifest.json`, written by
`dataset/acquisition/youtube-4k-v2/cut_windows.py`. Same cut as the first
study: three 10 s windows per upload at 20%, 40%, 70%, stream copy. The 69
windows already cut are referenced in place, not copied. About 44 uploads are
new, roughly 9 GB of windows (46 GB free).

All renditions are 3840-wide VP9.2 HLG with YouTube's automatic BT.709 SDR
(metadata probed with ffprobe; no frame decoded).

| split | uploads | from |
|---|---:|---|
| Tune | 26 | first study's Tune (7); `a2RiqFAohlo` from its spent Test (same song as Tune's `rjQX-XKilF8`); open-content-v2 Tune IDs in the new batches (4); `FSNu3wW0vsk` (same song as Tune's `4I4X0VjUeOw`); 10 new K-Choreo; fancam uploader Zoe Getaway (3) |
| Validation | 28 | first study's Validation (9); the other 6 uploads of its spent Test; open-content-v2 Validation IDs in the new batches (4); 6 new K-Choreo (5 groups); fancam uploader Blackpink in the front row (3) |
| Test (sealed) | 13 | 10 new K-Choreo; fancam uploaders GREATDESTINATION (2) and Jumeng (1), neither seen in Tune or Validation |

- **New K-Choreo, in no manifest: 26 uploads.** `CxBgUV71B0Q` and
  `nU9CtFcDDQ4` are the same performance uploaded twice and form one group, so
  25 groups. Sorted by ID bytewise, index mod 5: 0, 1 → Tune; 2 → Validation;
  3, 4 → Test. A group sorts by its smallest ID. That gives Tune 10 uploads,
  Validation 6 (the two-upload group lands there), Test 10. The rule is fixed
  here, before any of them is decoded.
- **First study's Test** was read once, for v6. It is spent as a holdout and
  joins Tune/Validation.
- **Never read:** `rTyxh15BCsw` and `LdlEgjn61AE` (sealed Frozen IDs of
  open-content v2).
- **Left out:** `tHd-f13W7v8` (PQ rendition, not HLG); `d5ulLm1dv-Q`
  (incomplete SDR, no info JSON); the incomplete copies
  `HDR_SDR_pairs_4K_4/HWOzx_hIGZs`, `_5/NmIj632F9V0`, `_6/1XBSMop4F4E` (the
  complete copies in `_5`, `_6`, `_7` are used).
- `iSEvfuJO0hQ` is Validation in open-content v2 and is used as Validation.
  An older manifest lists it as a consumed holdout.
- The script asserts every rule above and that no upload or performance group
  sits in two splits.

## Search and selection

`HDRCalibrate preset-study`, extended; default behaviour and the first study's
artifacts unchanged.

- `--anchor calibrated-v6-youtube` (default `calibrated-v5`): the row the
  objective and the one-sided gates compare against, under the YouTube decode.
- `--trim`: adds tone trim and chroma trim (0…1 each) to the searched values,
  nine in all.
- `--local-rounds 2`: a second local round at half the radius around the best
  passing candidate.
- 256 global + 96 + 96 local candidates on Tune; the Tune top 8 go to
  Validation; the lowest Validation absolute objective that passes every gate
  wins.
- **Gates**, as in the first study with v6 as the anchor: black crush, shadow
  error, flicker, clipping, per-pair catastrophic regression, and on Validation
  highlight / midtone / hue regression, all against v6; shadow lift against the
  no-expansion decode at reference white + 0.005; objective below v6 on both
  yardsticks.
- **Order.** Fit grids on Tune → unit tests and parity → search → `check` on
  Tune/Validation (trim on/off, each trim alone, player defaults) → freeze the
  candidate and this criterion → Test once → sheets.
- Output: `results/youtube-4k-v2/`. `test` refuses a second run there.

## Player

- `calibrated-v7-youtube` appears in `--preset` and the settings popup.
- `PlayerOptions.defaultPreset` stays `calibrated-v6-youtube`. Changing the
  default is the user's decision after the Test result and the sheets.
- `scripts/render-youtube-preset-sheets.sh` takes the two presets to compare;
  default becomes `v6 | v7 | darker share | HDR master`.

## Components

| unit | change |
|---|---|
| `dataset/acquisition/youtube-4k-v2/cut_windows.py` | new: windows and manifest |
| `dataset/analysis/fit_youtube_trim.py`, `youtube-hlg-trim-v1.json` | new: grid fit and its record |
| `Sources/HDRCore/ColorManagement.swift` | grids, `youtubeTrim` |
| `Sources/HDRCore/HDRConfiguration.swift` | two settings, validation, `effectiveYouTubeTrim`, `calibratedV7YouTube` |
| `Sources/HDRCore/HDRReference.swift` | trim after the decode |
| `Sources/HDRCore/Shaders/SDRToHDR.metal`, `MetalContext.swift`, `HDRProcessor.swift` | grids, trim in `linearizeSignal`, two parameters |
| `Sources/HDRCore/HDRPresetResolver.swift` | name, decode fallback |
| `Sources/HDRCalibration/Models.swift`, `PresetStudy.swift`, `Sources/HDRCalibrate/main.swift` | parameters, anchor, trim dimensions, local rounds, verdict |
| `Sources/HDRPlayer/PlayerOptions.swift` | usage text only |
| `Tests/HDRCoreTests/YouTubeTrimTests.swift` | new |
| `Tests/HDRCalibrationTests`, `Tests/HDRPlayerTests/YouTubePresetTests.swift` | study options, preset resolution |
| `scripts/render-youtube-preset-sheets.sh` | preset arguments |
| `docs/YOUTUBE_4K_V7_PRESET_REPORT.md`, `README.md` | result |

## Tests (written first)

1. Strengths 0: every kernel family equals today's output bit for bit; every
   existing preset has both at 0; validation rejects values outside 0…1 and NaN.
2. `youtubeTrim` at a grid knot returns the knot's correction; between knots it
   is bilinear; `L ≤ 0` everywhere on the grid.
3. Luminance after the chroma step equals luminance before it; no channel is
   negative, also at the gamut edge with `C > 0`.
4. Neutral ramp and a ramp at saturation 0.5 and 1: trimmed luminance is
   monotonic.
5. Trim applies under `youtube-hlg-v2` only; under `youtube-hlg`, `bt709-oetf`,
   `bt709-toe` and sRGB the output equals strengths 0.
6. GPU equals the CPU reference with both strengths at 1 (NV12, P010, BGRA).
7. `calibrated-v7-youtube` resolves to itself under `youtube-hlg-v2`, to v6
   under `youtube-hlg`, to v5 otherwise.
8. Preset study: default anchor and searched values reproduce the first study's
   candidate list; `--anchor`, `--trim`, `--local-rounds` parse; shapes without
   trim encode as before.
9. The window script's split table matches this document and rejects a sealed
   ID.

## Out of scope

- A 3D LUT, or a hue axis in the grids.
- Refitting the 17-knot curve itself, or a new decode identifier.
- PQ-derived YouTube SDR.
- Skin protection and its ceilings.
- The presentation curve for the 2.0× display.
- Changing the player default.
