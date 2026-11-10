# Area-aware highlights: report (2026-11-10)

Spec: `docs/superpowers/specs/2026-11-10-area-aware-highlights-design.md`.
No Frozen/Virgin media was opened. No calibration preset was changed or promoted;
every preset keeps `highlightAreaAwareness = 0`.

## What it does

Small bright lights keep the full highlight expansion. Broad bright surfaces
(walls, sky, white clothing, backdrops) keep only part of it, so on a 2.0× EDR
display the lights stand out from the surfaces around them.

- A small mask (68 rows) is built per frame: share of bright points per cell →
  5×5 mean → 7×7 maximum → 3×3 tent.
- `w = smoothstep(0.30, 0.70, mask)`; above the knee `s + 0.25(1 − s)` the
  expansion over the knee value is multiplied by `1 − awareness × 0.75 × w`,
  never below the unexpanded luminance.
- Setting: `HDRConfiguration.highlightAreaAwareness` (0…1, default 0).
  Player: `--area-highlights off|weak|on` (0 / 0.5 / 1), settings row
  "넓은 밝은 면 억제". `O` shows the SDR original.

Constants were left at their initial values (0.25/0.60 brightness,
0.30/0.70 breadth, 0.75 maximum reduction).

## Cost (M2, NV12, `calibrated-v5`, `HDRBenchmark`)

| size | off p50 | on p50 | added |
|---|---:|---:|---:|
| 3840×2160 | 2.36 ms | 2.54 ms | +0.18 ms |
| 1920×1080 | 0.63 ms | 0.70 ms | +0.07 ms |

Budget was 0.5 ms at 4K.

## Fidelity to the HDR masters (Tune/Validation only)

Run: `results/open-content-v2/area-highlights/run.sh` (round-7 setup, seed
20260824, four variants: plain SDR decode and declared YouTube-HLG decode, each
with awareness 0 and 1). Comparison: `compare.py` in the same folder, which
pairs the 128 global search candidates (identical parameters in both runs) and
reports objective on ÷ off (below 1 = closer to the master).

Plain SDR decode (`shape-oetf`), 16 best candidates, Tune:

| family | on ÷ off |
|---|---:|
| KBS Music Bank One-take | 0.738 |
| K-Choreo | 0.915 |
| ASC StEM3 | 1.000 |
| YouTube HLG fancam (declared decode, not affected) | 1.000 |
| Netflix Sol Levante | **1.166** |
| family-balanced | 0.982 |

Validation (7 candidates common to both runs): ASC StEM2 **1.180**,
K-Choreo 0.942, KBS One-take 0.984, fancam 0.987, Sparks 1.000,
family-balanced 1.007.

Declared YouTube-HLG decode (`shape-oetf-ythlg2`, the player's default path
for these uploads): stage families are exactly 1.000 (that decode uses no
curve expansion, so the feature has nothing to reduce). Sol Levante **1.187**
(Tune), StEM2 **1.176** (Validation). Family-balanced 1.071 (Tune),
1.025 (Validation).

Families more than 2% worse: **Netflix Sol Levante (+17…19%)** and
**ASC StEM2 (+18%)**. Their masters keep broad bright areas bright; the
feature holds them down. Under-reach of highlights roughly doubles
(0.18 → 0.41 median over all candidates) while overshoot falls
(0.22 → 0.03).

Pairs, plain SDR decode, Tune: worst `netflix_sollevante_t090` 1.209,
`t150` 1.205, `t175` 1.126, `t030` 1.112; best
`video3_newjeans_how_sweet` 0.493, `kbs_zWpnFNYlggE` 0.738,
`kbs_fPWoqFuf6OI` 0.863.

Temporal metrics did not get worse on identical candidates (flicker
0.96–1.02×, highlight pumping 0.90–0.99×).

Search verdicts: with awareness 1 both runs end `VALIDATION_FAIL` — every
validation candidate fails the "highlight regression" gate against V2 (and
most also the flicker gate, which most awareness-0 candidates fail too). The
awareness-0 runs select a candidate as in round 7 and stop at
`INCOMPLETE_EVALUATION` because the working tree was dirty and Frozen stayed
sealed.

## Visual sheets (off | on | reduction)

Regenerate: `scripts/render-area-highlight-sheets.sh <video> <seconds>… [-- --sdr-transfer bt709-oetf]`
→ `.build/tmp/area-sheets/`. Sheets are not committed (third-party frames).

| clip | decode | pixels changed | share above 1.5× white, off → on |
|---|---|---:|---:|
| K-Choreo, KBS One-take (4 frames) | plain SDR | 11–33% | 26.8→10.7%, 14.9→8.8%, 10.2→5.1%, 17.4→5.6% |
| same frames | YouTube-HLG (player default) | 0–8% | unchanged |
| Sol Levante t8 | — | 21.7% | — |
| StEM3 t79 | — | 0% | — |

On the inspected sheets there is no rim at the edge of broad surfaces, small
lights are untouched, and white clothing and backdrops are held down.

## Limits

- A specular inside or within about 6% of frame height of a broad bright
  surface is reduced with it.
- No temporal filter on the mask. The metrics show no added flicker, but this
  was not watched in motion.
- With the YouTube-HLG decode the feature changes little on stage clips.
- On film content it moves the picture away from the master (above).
- The look on the real 2.0× display has not been judged by eye yet.
