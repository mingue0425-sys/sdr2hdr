# Shadow toe for graded SDR (`bt709-toe`): report (2026-11-11)

No Frozen/Virgin media was opened. No preset or player default was changed:
`bt709-toe` is opt-in (`--sdr-transfer bt709-toe`, player settings
"영화·드라마 SDR (어두운 부분 깊게)").

## Why

After the declared YouTube-HLG decode, the largest remaining error is on film
masters, and the largest component there is shadows
(`IMPROVEMENT_RESEARCH_2026-11-07.md` §1, §5). Film SDR is graded on a BT.1886
display, but it is decoded with the inverse BT.709 OETF, so shadows come out
lifted (Sparks: every shadow sample brighter than the master). A full BT.1886
decode fails the black-crush gate, because near black it falls far below the
master.

## Measurement (Tune only)

`dataset/analysis/measure_cinema_toe.py` reads the Tune film pairs (Sol Levante
×4, StEM3 ×2; 10 frames each at 192×108). It divides the master's luminance by
the inverse OETF of the SDR code, after matching levels at SDR codes 0.35–0.65.

| SDR code | Sol Levante t030 / t090 / t150 | StEM3 t079 / t158 | BT.1886 |
|---|---|---|---:|
| 0.01–0.02 | 0.66 / 0.92 / 0.81 | 0.66 / 0.68 | 0.02 |
| 0.04–0.05 | 0.41 / 0.59 / 0.45 | 0.44 / 0.45 | 0.08 |
| 0.08–0.10 | 0.43 / 0.57 / 0.43 | 0.48 / 0.48 | 0.21 |
| 0.15–0.20 | 0.51 / 0.61 / 0.50 | 0.58 / 0.59 | 0.46 |
| 0.25–0.30 | 0.55 / 0.70 / 0.61 | 0.68 / 0.68 | 0.68 |
| 0.35–0.45 | 0.76 / 0.84 / 0.82 | 0.84 / 0.82 | 0.88 |

(t175 has almost no pixels below code 0.2.)

What the table shows:

- **Both families, animation and live action, agree.** The master sits at
  about half the inverse OETF over codes 0.03–0.15 and reaches it by about
  code 0.5.
- **The bottom does not follow BT.1886.** Below code 0.02 the master rises
  back toward the inverse OETF, while BT.1886 goes to 0.

## The decode

`L = OETF⁻¹(s) × T(s)`, where `T = 0.5` below code 0.10 and `T` smoothsteps to 1
at 0.55. Above 0.55 the decode is exactly the historical one.

- **One constant, from Tune.** The depth 0.5 is the Tune median (0.47) rounded
  toward the current decode. Nothing was tuned on Validation.
- **Monotone, and never below half the inverse OETF.** So there is no BT.1886-style
  crush at black.
- **It also darkens the lower midtones,** not just the shadows: code 0.30 by
  27% and mid grey (code 0.41) by 11%. From code 0.55 up, nothing changes.
- **Per channel on CPU and GPU** (Metal case 8). GPU/CPU parity is tested.

## Tune/Validation evaluation

**How to read the numbers:**
- **Scoring is level-matched per family** (`family-midtone-gain`), as in
  rounds 2–7.
- **The toe barely moves those family gains:** StEM3 0.504 → 0.507, StEM2
  0.399 → 0.402, Sol Levante 0.964 → 0.990, Sparks 0.976 → 0.981. So the
  improvements are not a change in overall brightness.
- **Black crush and shadow lift are scored on the absolute output**
  (`V2LevelNormalization.merge`).
- **The highlight improvements come from that level match.** Highlight error
  falls although the toe leaves codes above 0.55 unchanged.
- **The scene statistics in the batch and in the player see the same decode.**
  Both come from the GPU estimator, which linearises with the configured
  decode.

Run: `results/open-content-v2/shadow-toe/run.sh` (round-7 setup, seed
20260824, 47 pairs, `--stop-before-frozen`). Four variants: plain decode and
declared YouTube-HLG decode for the stage families, each with `bt709-oetf` and
`bt709-toe`. The V2 baseline is identical across variants (Tune 0.2983,
Validation 0.3586). Every variant passed every pre-Frozen gate; the verdict is
`INCOMPLETE_EVALUATION` because Frozen stays sealed.

### Same parameters, toe ÷ no toe (`compare.py`, identical global candidates)

Declared YouTube-HLG decode (`comparison-ythlg2.txt`). The stage families do
not use this decode, so they are exactly 1.000.

| family | split | toe ÷ no toe |
|---|---|---:|
| ASC StEM3 | Tune | 0.462 |
| Netflix Sol Levante | Tune | 0.798 |
| **ASC StEM2** | **Validation** | **0.546** |
| **Netflix Sparks** | **Validation** | **0.712** |
| family-balanced | Tune / Validation | 0.768 / 0.773 |

Film metrics on Validation (median over 105 candidates, no toe → toe):

| metric | StEM2 | Sparks |
|---|---|---|
| shadow error | 0.181 → 0.064 | 1.672 → 1.116 |
| midtone error | 0.269 → 0.116 | 1.204 → 0.827 |
| highlight error | 0.211 → 0.155 | 0.513 → 0.430 |
| black crush | 0 → 0 | 0 → 0 |
| near-black contrast loss | 0.43 → 0.53 | 0 → 0 |

Chroma error and flicker also fell slightly.

Plain decode for every family (`comparison-oetf.txt`):
- **The toe also helps plain-decoded YouTube stage SDR.** K-Choreo 0.72, KBS
  0.80 and fancam 0.70 on Tune; 0.60–0.64 on Validation.
- **The declared decode is still the better choice for those uploads.** The
  toe only narrows the gap.

### Selected candidates

| run | selected | Validation objective | LOFO mean / worst |
|---|---|---:|---:|
| plain, no toe | `local_049` | – | +11.6% / +5.4% |
| plain, toe | `global_047` | – | +41.1% / +23.1% |
| declared, no toe (= round 7) | `local_020` (calibrated-v5) | 0.2481 | +32.4% / +5.9% |
| **declared, toe** | `local_026` | **0.1946** | **+49.8% / +24.2%** |

**What the player gets has not been scored directly.** The player runs
`calibrated-v5` (= `local_020`) plus the toe. `local_026` is a re-selection
under the toe, not that preset. The paired table above is the evidence for the
player combination: under the declared decode every one of the 128 global
candidates improves on every film family (Tune maximum 0.818×; Validation
105 candidates, maximum 0.726× on Sparks and 0.647× on StEM2).

LOFO folds for the film families, declared decode (improvement over V2, no toe
→ toe):

| family | improvement over V2 |
|---|---|
| StEM2 | +16% → +49% |
| StEM3 | +19% → +61% |
| Sol Levante | +6% → +24% |
| Sparks | +7% → +35% |

StEM2 and Sparks were never seen by the toe fit. The Sol Levante and StEM3
folds are held out for the parameter search only, not for the toe constant.

Worst pairs, declared decode with toe: `netflix_sollevante_t090` 0.83× V2,
`aswf_stem2_t450` 0.76× (was 1.044×, the worst pair since round 3).

## Visual sheets

`scripts/render-toe-sheets.sh` writes 18 frames from 9 film clips to
`.build/tmp/toe-sheets/` (third-party frames, not committed). Each sheet shows
`bt709-oetf | bt709-toe | how much darker | HDR master`, all mapped for a 2.0×
EDR display and shown at half scale.

Master peaks are those of the deliverables: Sol Levante, StEM2 and Sparks
1000 nits (Sparks: `provenance-netflix-sparks-validation.json`), StEM3 500 nits.

On inspected frames (Sparks f06200, StEM3 t079, Sol Levante t090/t150):
- The toe's shadows are visibly closer to the master. The Sparks floor and the
  StEM3 night street are deeper, with detail kept.
- Highlights are unchanged.
- Sol Levante t150 has the brightest master (midtones about 436 nits). There the
  toe is still not darker than the master: the master is brighter and more
  saturated in midtones and highlights, and the toe's black background matches it.
- Mean display level falls 2–30% on dark scenes.

## Limits and next steps

- **Not tested on Frozen.** Promoting a preset with `bt709-toe` (for example
  `local_026`) needs a Frozen evaluation, which needs the user's approval. The
  sealed holdout is YouTube HLG landscape ×4 and K-Choreo ×3. That holdout
  would not exercise the toe under the declared decode, so a film holdout is
  needed to test it.
- **The player default is unchanged.** The default is the YouTube-HLG decode,
  which does not use the toe. Select "영화·드라마 SDR" in settings.
- **Correction (later the same day):** in builds up to `cb424ae` the settings
  popup toggled YouTube/plain whatever was chosen, so this decode could not be
  selected there. That is fixed in `b2ebe0d`. Y now returns to the last
  non-YouTube decode, which can be the film decode.
- **Near-black contrast loss rises** on StEM2 (0.43 → 0.53) and Sol Levante
  (0.29 → 0.32). The deepest shadow range is slightly compressed.
- **Sparks stays lifted.** Its shadow-lift ratio only falls from 1.00 to
  0.92–0.94. Deepening the toe for it would mean fitting on Validation, so it
  was not done.
- **Not yet judged by eye on the 2.0× display.**
- **Seen in the sheets, not addressed:** the masters' highlights are much more
  saturated (sparks, lava) than any converted frame.
