# Film chroma expansion: report (2026-11-11)

No Frozen/Virgin media was opened, and no preset changed: every preset keeps
`chromaExpansion = 1`. The player's film decode ("영화·드라마 SDR (어두운 부분
깊게)", `bt709-toe`) now carries `chromaExpansion = 1.25`.

The setting takes effect only when that film decode is the one actually in
use (`HDRConfiguration.effectiveChromaExpansion(for:)`). So these keep colour
unchanged even with the film decode selected:
- sRGB, gamma and linear inputs, still images among them;
- every other decode;
- the SDR original.

## Why

The shadow-toe sheets (`SHADOW_TOE_REPORT.md`) showed masters far more
colourful than any converted frame. The round's own metrics agree: with the
toe selected (`local_026`), the share of pixels at least 25% less saturated
than the master is high on every film family.

| family | split | under-saturated share |
|---|---|---:|
| StEM3 | Tune | 0.47 |
| Sol Levante | Tune | 0.63 |
| StEM2 | Validation | 0.43 |
| Sparks | Validation | 0.85 |

The stage families under the YouTube-HLG decode are slightly over-saturated
instead (0.11–0.15). The pipeline never adds colour: `saturationCompensation`
only desaturates highlights.

## Measurement (Tune only)

`dataset/analysis/measure_cinema_saturation.py` uses the Tune film pairs (10
frames each at 192×108). Colourfulness is |RGB − Y| / Y in linear BT.2020, so
it does not depend on level.

The master is more colourful than the `bt709-toe`-decoded SDR, by a median of:

| pair | master ÷ SDR colourfulness |
|---|---:|
| StEM3 (live action) | 1.45–1.53× |
| Sol Levante (animation) | 1.70–1.95× |

- **The gap is fairly flat across brightness.**
- **It is a little smaller for colours that are already strong:** 1.14–1.68× in
  the most colourful bins.
- **Part of it is display-referred grading.** BT.1886's 2.4 exponent is
  steeper than the inverse OETF's, which by itself raises linear
  colourfulness. The rest is the wider-gamut HDR grade.

## The operation

In linear BT.2020, at constant luminance Y:

1. Take c, the share of the way from neutral to the gamut edge (the point
   where the lowest channel reaches 0).
2. Replace it with `k·c / (1 + (k−1)·c)`.

Properties:
- **Weak colour** is scaled by k.
- **Colour on the edge** stays where it is.
- **Order is kept**, and nothing leaves BT.2020.
- **Skin-like signals are held back** (`skinHighlightWeight`, the existing skin
  detector): the effective k is `1 + (k−1)·(1 − w)`. That also holds back warm
  earth tones.

It runs after the existing highlight desaturation and before
`gamutCompress`, on CPU (`HDRReference.expandChroma`) and on GPU (identical,
parity-tested). Calibration applies it only to searched candidates on
non-declared pairs (variant `chroma=`); declared YouTube-HLG pairs never get it.

## Tune/Validation evaluation

Run: `results/open-content-v2/film-chroma/run.sh` (round-7 setup, seed
20260824, declared YouTube-HLG decode for the stage families, `bt709-toe` for
the rest).

- **Strengths:** k = 1.25 and 1.5.
- **Baseline (k = 1):** `results/open-content-v2/shadow-toe/v4-shape-toe-ythlg2`.
- **Pairing:** all 128 global candidates have identical parameters across the
  three runs.
- **Gates:** every run passed every pre-Frozen gate, and every run selects
  `local_026`.

Ratios are k ÷ baseline on identical candidates (`compare.py`).

| | k = 1.25 | k = 1.5 |
|---|---:|---:|
| objective, family-balanced, Tune | 0.998 | 0.996 |
| objective, family-balanced, Validation | 1.000 | 1.003 |
| objective, StEM2 (Validation) | 1.004 | **1.029** (t450 1.056) |
| objective, Sparks (Validation) | 1.000 | 1.000 |
| LOFO mean / worst (baseline +49.8% / +24.2%) | +49.9% / +24.6% | +49.7% / +24.8% |

Colour metrics (median over candidates, baseline → k = 1.25 → k = 1.5):

| family | under-saturated share | saturation error | chroma error | over-saturated share |
|---|---|---|---|---|
| Sol Levante (Tune) | 0.62 → 0.42 → 0.30 | 0.136 → 0.115 → 0.100 | 0.052 → 0.044 → 0.038 | 0.005 → 0.005 → 0.007 |
| StEM3 (Tune) | 0.47 → 0.40 → 0.35 | 0.101 → 0.088 → 0.079 | 0.0092 → 0.0074 → 0.0070 | 0.017 → 0.020 → 0.024 |
| StEM2 (Validation) | 0.43 → 0.39 → 0.36 | 0.212 → 0.202 → 0.196 | 0.0144 → 0.0133 → 0.0129 | 0.026 → 0.034 → **0.061** |
| Sparks (Validation) | 0.85 → 0.77 → 0.72 | 0.069 → 0.067 → 0.064 | 0.0126 → 0.0119 → 0.0114 | 0.0005 → 0.002 → 0.004 |

Hue errors move by a few percent either way, and skin-like hue error rises by
1–7%. Luminance and highlight errors are unchanged (the operation keeps
luminance).

## Choice: k = 1.25

- **Tune prefers 1.5,** marginally on the objective and clearly on colour.
- **On Validation, 1.5 over-saturates StEM2** (desert, earthy tones): the
  over-saturated share more than doubles, and the objective worsens by 2.9%
  (5.6% on t450).
- **1.25 keeps the objective flat:** Validation family-balanced 1.000, StEM2
  +0.4%. It still lowers the under-saturated share, saturation error and
  chroma error on all four families. The over-saturated share rises on all
  four families, though by less than at 1.5. The gain is in the colour
  metrics only, not in the objective.
- **The player ships 1.25.** Validation decided between 1.25 and 1.5, so StEM2
  and Sparks are no longer independent evidence for this k. A Frozen film
  holdout would be needed for that. 1.5 is reported as the stronger option,
  not shipped.

## Cost (M2, NV12, `calibrated-v5`, `HDRBenchmark --sdr-transfer bt709-toe`)

| size | k = 1 p50 | k = 1.25 p50 | added |
|---|---:|---:|---:|
| 3840×2160 | 2.23 ms | 2.49 ms | +0.26 ms |

Two repeats agreed within 0.01 ms. The earlier features' budget was 0.5 ms
at 4K. The cost is the per-pixel skin weight and the expansion.

## Visual sheets

`scripts/render-toe-sheets.sh --chroma K` writes
`bt709-toe | bt709-toe + chroma K | (empty: luminance unchanged) | HDR master`
to `.build/tmp/chroma-sheets/` (not committed).

- **Sol Levante:** magenta and blue move toward the master. The master's lava
  red is stronger still.
- **StEM3:** the neon is richer.
- **StEM2's desert** barely changes, because of the skin guard. In that frame
  the master is no more colourful than ours.

## Also fixed

The player's settings popup used to toggle between YouTube and plain decoding
whatever was chosen, so "영화·드라마 SDR" could not actually be selected there.
It now selects the chosen decode. Y switches between the YouTube decode and
the last other decode chosen.

## Limits

- **Not Frozen-tested.**
- **The objective weights colour little.** Colour metrics are the evidence
  here, and they are ICtCp-based averages, not a viewing test.
- **Not judged by eye on the 2.0× display.** The presentation desaturates
  above 1.0× white, which hides part of the effect in highlights.
- **Masters' highlight colour is still stronger** than this step gives, for
  example Sol Levante's lava.
- **The skin guard is a hue/saturation gate on the SDR signal.** It also holds
  back warm earth tones (wood, sand). Strongly saturated skin (HSV saturation
  above about 0.55) is not held back.
- **Not watched in motion.** The per-pixel skin gate could make colour vary
  at the gate's edges on moving content.
