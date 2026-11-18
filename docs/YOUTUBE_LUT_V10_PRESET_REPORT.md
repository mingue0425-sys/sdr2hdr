# calibrated-v10-youtube: a cleaner, wider-colour 17³ table (Test result, 2026-11-18)

## Result

Both frozen candidates passed the one-shot Test. Each is v6's tone curve with the YouTube decode trim read from a new
static 17³ table, youtube-hlg-lut-v2, at tone 1 and output level 6.933975:
- **candidate (iii)** `lut-v2-offsets_t100_l1150`: the new luminance table, plus two ICtCp colour offsets per knot
  applied after the tone curve, limited to Display P3. This row won the Validation selection.
- **rival (i)** `lut-v2-709_t100_l1150`: the same luminance table with v9's kind of colour, a log2 chroma scale capped
  inside BT.709. The owner decided it is scored on Test in any case.

| One-shot Test, 50 windows of 17 uploads | on screen (absolute) | shape only | colour ΔE ITP (reported, not gated) |
|---|---:|---:|---:|
| `calibrated-v6-youtube` (anchor) | 0.0950 | 0.0971 | 11.94 |
| `calibrated-v9-youtube` (to beat) | 0.0694 | 0.0697 | 10.38 |
| **candidate (iii)** `lut-v2-offsets_t100_l1150` | **0.0669** | **0.0669** | **8.16** |
| rival (i) `lut-v2-709_t100_l1150` | 0.0687 | 0.0688 | 10.29 |

| change | candidate absolute | candidate shape | candidate colour | rival absolute | rival shape | rival colour |
|---|---:|---:|---:|---:|---:|---:|
| against v6 | −29.6% | −31.1% | −31.7% | −27.6% | −29.2% | −13.8% |
| against v9 | −3.6% | −4.0% | −21.4% | −0.9% | −1.3% | −0.9% |

- **Verdicts** (`results/youtube-lut-v2/test.json`, `candidates[]`): candidate `CANDIDATE_BEATS_V9`, rival
  `CANDIDATE_BEATS_V9`.
  - The criterion was fixed before the Test was read: below v6 and below v9 on both yardsticks, pooled over all Test
    windows (203.3-nit white; preset settings, with skin protection and area-aware highlights off; decode
    `youtube-hlg-v2`). Each candidate is judged on its own.
  - Recomputing the pooled objectives as the mean of the per-window objectives reproduces the record, and both verdicts
    follow from them.
- **Margins over v9 are small.**
  - Candidate: 0.0025 absolute and 0.0028 shape.
  - Rival: 0.0006 absolute and 0.0009 shape, under 1% on the absolute yardstick.
  - The gain shrank from Validation to Test, as it did before:
    - candidate: −7.5% → −3.6% (absolute);
    - rival: −4.7% → −0.9%.
- The candidate beats the rival by 2.7% on both yardsticks and by 20.7% on colour. It is better in 46 of 50 windows; the
  worst window is `RIDOa6abW0c` w70 at 1.013.
- **Outcome rule (owner).** Both candidates passed, so the owner chose between them by eye (see "Judged by eye" in
  the design), and the chosen one is registered as `calibrated-v10-youtube`.
  - **The owner chose candidate (iii)** `lut-v2-offsets_t100_l1150` (gate (d), 2026-11-18). It is registered, opt-in,
    as `calibrated-v10-youtube` (`HDRConfiguration.calibratedV10YouTube`). See "Owner's choice".
  - Between the Test and the choice, both were registered as opt-in presets for the sheets and the blind A/B. Those two
    names were removed when v10 was registered.
  - The player default stays `calibrated-v6-youtube`.
  - The eye could choose only between these two, because both passed. No other row of the search can be promoted.

Per window, absolute yardstick:

| | windows | candidate: improves on v9 | median ratio to v9 | rival: improves on v9 | median ratio to v9 |
|---|---:|---:|---:|---:|---:|
| K-Choreo (3 uploads) | 9 | 6 | 0.973 | 6 | 0.963 |
| fancams (14 uploads) | 41 | 35 | 0.932 | 31 | 0.971 |
| all | 50 | 41 (82%) | 0.936 | 37 (74%) | 0.966 |

- Against v6, 48 of 50 windows improve for both candidates. The median ratios are 0.620 for the candidate and 0.662 for
  the rival.
- On shape, 47 of 50 windows improve against v6 for both candidates, with medians 0.601 and 0.634.
- Against v9 on shape, 41 windows improve for the candidate (median 0.936) and 38 for the rival (median 0.963).
- The worst window against v9 is `TOgyt-t6opM` w40, at 1.097 for the candidate and 1.117 for the rival.
  - Candidate: 9 windows are worse than v9 and none by more than 10%.
  - Rival: 13 windows are worse and 2 by more than 10%.

### Per upload

Each upload's windows are averaged, as the record's `uploadRatios` does. The table's ratios reproduce that field.
- "dark bias" is the pair-quality statistic in 8-bit levels (`dataset/analysis/v10-pair-quality-v1.json`,
  `splits.test`). Every Test upload used `darkBias`, and none is unchecked.
- "group" marks correlated uploads, as listed under "Risks" in the design:
  - **A**: Mintt in Kuala Lumpur: the three BABYMONSTER solos from one concert (2026-11-14) and IVE (2026-04-04);
  - **B**: kimbilly, two uploads from one festival day;
  - **C**: Blackpink in the front row, two uploads from one JENNIE show.
- "family" is the manifest's `contentFamily`.

| upload | channel | family | windows | dark bias | v6 abs | v9 abs | cand abs | rival abs | v6 shape | v9 shape | cand shape | rival shape | cand/v9 | > 1.25 | rival/v9 | > 1.25 | v9 colour | cand colour | rival colour | group |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `2bBCbhwxUVU` | KBS Kpop | K-Choreo | 3 | +0.28 | 0.1314 | 0.1021 | 0.1081 | 0.1093 | 0.1256 | 0.1023 | 0.1081 | 0.1092 | 1.059 | no | 1.070 | no | 12.48 | 11.64 | 12.45 | — |
| `RIDOa6abW0c` | KBS Kpop | K-Choreo | 3 | −0.36 | 0.1137 | 0.0669 | 0.0650 | 0.0644 | 0.1201 | 0.0662 | 0.0649 | 0.0643 | 0.971 | no | 0.963 | no | 5.86 | 5.39 | 5.86 | — |
| `_VIBw_kdAls` | KBS Kpop | K-Choreo | 3 | +0.97 | 0.0892 | 0.0362 | 0.0332 | 0.0345 | 0.0951 | 0.0344 | 0.0324 | 0.0337 | 0.918 | no | 0.954 | no | 4.10 | 3.11 | 4.11 | — |
| `FtB55uqyfw0` | Mintt | fancam | 3 | −3.61 | 0.1027 | 0.0699 | 0.0675 | 0.0697 | 0.0993 | 0.0718 | 0.0683 | 0.0704 | 0.966 | no | 0.997 | no | 9.25 | 8.55 | 9.23 | A |
| `TOgyt-t6opM` | Mintt | fancam | 3 | −0.91 | 0.1367 | 0.1569 | 0.1664 | 0.1685 | 0.1277 | 0.1553 | 0.1658 | 0.1679 | 1.060 | no | 1.074 | no | 26.68 | 18.75 | 26.15 | A |
| `V41Oi1MXQQ0` | Mintt | fancam | 3 | +0.21 | 0.0931 | 0.0771 | 0.0798 | 0.0823 | 0.0950 | 0.0794 | 0.0812 | 0.0837 | 1.035 | no | 1.067 | no | 22.34 | 15.85 | 22.06 | A |
| `jpBDnGDWkOM` | Mintt | fancam | 3 | +0.23 | 0.0971 | 0.0873 | 0.0891 | 0.0900 | 0.0967 | 0.0857 | 0.0886 | 0.0895 | 1.020 | no | 1.030 | no | 13.17 | 10.67 | 13.00 | A |
| `bdJbJBopu_U` | kimbilly | fancam | 3 | −0.89 | 0.0680 | 0.0515 | 0.0478 | 0.0504 | 0.0730 | 0.0552 | 0.0494 | 0.0520 | 0.927 | no | 0.979 | no | 17.32 | 13.98 | 17.31 | B |
| `stq9Rnfrdag` | kimbilly | fancam | 3 | −0.98 | 0.0749 | 0.0456 | 0.0415 | 0.0432 | 0.0743 | 0.0469 | 0.0415 | 0.0432 | 0.909 | no | 0.946 | no | 8.56 | 7.80 | 8.56 | B |
| `QlwjuQ41qVQ` | Blackpink in the front row | fancam | 3 | +0.33 | 0.0968 | 0.0747 | 0.0672 | 0.0705 | 0.0987 | 0.0732 | 0.0667 | 0.0700 | 0.900 | no | 0.944 | no | 13.21 | 7.75 | 12.94 | C |
| `pw-4je6tgDc` | Blackpink in the front row | fancam | 2 | +0.19 | 0.1043 | 0.0794 | 0.0767 | 0.0773 | 0.1065 | 0.0797 | 0.0768 | 0.0775 | 0.966 | no | 0.974 | no | 8.61 | 7.01 | 8.47 | C |
| `GBnqGgoVysI` | MoneyAnd | fancam | 3 | +0.12 | 0.0783 | 0.0557 | 0.0499 | 0.0503 | 0.0854 | 0.0562 | 0.0504 | 0.0508 | 0.896 | no | 0.902 | no | 6.22 | 5.04 | 6.17 | — |
| `klrqOlvJMJ8` | N R | fancam | 3 | −0.19 | 0.0853 | 0.0466 | 0.0447 | 0.0467 | 0.0879 | 0.0470 | 0.0436 | 0.0456 | 0.958 | no | 1.002 | no | 5.56 | 4.98 | 5.56 | — |
| `MJK3HlVkmU8` | RedPenTA | fancam | 3 | +0.64 | 0.1027 | 0.0832 | 0.0763 | 0.0768 | 0.1112 | 0.0782 | 0.0745 | 0.0749 | 0.918 | no | 0.923 | no | 3.31 | 3.21 | 3.32 | — |
| `wbR3EJcd6jA` | SF_Soap | fancam | 3 | +0.61 | 0.0758 | 0.0541 | 0.0401 | 0.0476 | 0.0850 | 0.0577 | 0.0416 | 0.0489 | 0.742 | no | 0.880 | no | 8.03 | 5.43 | 8.02 | — |
| `-HvzaCiclZs` | Woodpecker | fancam | 3 | −0.33 | 0.0896 | 0.0458 | 0.0420 | 0.0435 | 0.0887 | 0.0475 | 0.0420 | 0.0435 | 0.917 | no | 0.950 | no | 5.08 | 4.08 | 5.07 | — |
| `T2cImhUqke0` | midzy2126 | fancam | 3 | +0.51 | 0.0782 | 0.0498 | 0.0448 | 0.0467 | 0.0838 | 0.0515 | 0.0451 | 0.0470 | 0.899 | no | 0.937 | no | 6.11 | 5.10 | 6.07 | — |

- **`DXBdraW0IT4` (KBS Kpop) is not in the Test.** The pair-quality rule removed it before the search, with a dark bias
  of −11.06 over 9 of 9 frames.
- `pw-4je6tgDc` is scored on 2 windows. Its w40 window was excluded before the seal because its frame read failed
  (see "The Test run").
- The manifest labels all three KBS Kpop uploads `K-Choreo`. By their titles, `RIDOa6abW0c` and `_VIBw_kdAls` are
  Music Bank one-takes (뮤뱅 원테이크), and only `2bBCbhwxUVU` is a K-Choreo cut.

### Uploads above 1.25 × v9

**None, for either candidate** (`uploadsAboveBeat` is empty for both). This list is reported only; it does not gate the
verdict.

Uploads worse than v9 at all (absolute, windows averaged):

| | candidate | rival |
|---|---|---|
| `TOgyt-t6opM` (A) | 1.060 | 1.074 |
| `2bBCbhwxUVU` | 1.059 | 1.070 |
| `V41Oi1MXQQ0` (A) | 1.035 | 1.067 |
| `jpBDnGDWkOM` (A) | 1.020 | 1.030 |
| `klrqOlvJMJ8` | 0.958 | 1.002 |

- Three of the four uploads where the candidate is worse than v9 are group A's BABYMONSTER solos, which come from one
  concert (2026-11-14). Pooled, group A (12 windows, with IVE's `FtB55uqyfw0`) is at 1.030 for the candidate and 1.049
  for the rival.
- `TOgyt-t6opM` is the one upload where v9 itself is worse than v6 (0.1569 against 0.1367).
- The best upload is `wbR3EJcd6jA`: 0.742 for the candidate and 0.880 for the rival.

Colour (ΔE ITP, colour part) per upload:
- **Candidate:** lower than v9 on every upload. The ratios run from 0.587 (`QlwjuQ41qVQ`) to 0.969.
- **Rival:** close to v9's colour: −0.9% pooled, and per upload 0.979–1.002 × v9 (above v9 on 5 uploads, by at most
  0.2%).

### Correlated uploads

Counting each correlated group as one unit, the 17 uploads make 12 units. Group A spans two Kuala Lumpur concerts but is
counted once, as the design groups it.
- Weighting each unit equally changes little:
  - candidate/v9 is 0.944 absolute and 0.939 shape;
  - rival/v9 is 0.973 absolute and 0.968 shape.
- Leaving out any one upload and pooling the rest changes neither verdict.
  - The closest case is the rival without `wbR3EJcd6jA`, at 0.996 × v9 (absolute).
  - Without that upload the candidate is at 0.975.
- By group (absolute, pooled, against v9):
  - A: candidate 1.030, rival 1.049;
  - B: candidate 0.919, rival 0.963;
  - C: candidate 0.927, rival 0.957.

### Pooled rows (Test, preset settings)

| | v6 | v9 | candidate | rival |
|---|---:|---:|---:|---:|
| luminance error | 0.107 | 0.068 | 0.066 | 0.066 |
| midtone error | 0.110 | 0.067 | 0.065 | 0.065 |
| shadow error | 0.089 | 0.037 | 0.037 | 0.037 |
| diffuse-white error | 0.100 | 0.088 | 0.085 | 0.085 |
| highlight error | 0.105 | 0.103 | 0.103 | 0.103 |
| specular overshoot | 0.012 | 0.041 | 0.040 | 0.040 |
| over-saturated share | 0.104 | 0.050 | **0.040** | 0.049 |
| under-saturated share | 0.080 | 0.068 | **0.042** | 0.070 |
| highlight under-reach share | 0.094 | 0.089 | 0.096 | 0.096 |
| shadow lift share | 0.001 | 0.001 | 0.001 | 0.001 |
| near-black contrast loss | **0.318** | 0.368 | 0.362 | 0.362 |
| hue p95 error | 0.082 | 0.083 | **0.077** | 0.083 |
| skin-like hue error | 0.030 | 0.032 | **0.028** | 0.032 |
| structure error | **0.038** | 0.040 | 0.041 | 0.041 |
| temporal flicker | 0.041 | 0.040 | 0.040 | 0.040 |
| dark slope loss (49 scored windows, mean) | 0.142 | 0.132 | 0.121 | 0.121 |
| black crush (max over windows) | 0 | 0 | 0 | 0 |
| colour ΔE ITP (colour part) | 11.94 | 10.38 | **8.16** | 10.29 |

- The two candidates share the luminance table, the tone and the level, so their tone numbers are equal.
  - Against v9 they are slightly better on luminance, midtones, diffuse white and dark slope.
  - They are slightly worse on shadows (+2.0%: 0.03729 against 0.03658), structure (+1.9%) and temporal flicker
    (+2.3%), and within 0.3% of v9 on highlights.
  - They are worse on highlight under-reach (0.096 against 0.089, +8%).
  - Shadow lift share is up 16% (0.00125 against 0.00108); in absolute terms it stays tiny.
- The candidate's colour step is what separates the two. Against v9:
  - over-saturated share −20%, under-saturated share −39%;
  - hue p95 −6.5%, skin-like hue −13%;
  - the colour part of ΔE ITP falls by 21%.
- Near-black contrast loss stays above v6's (0.362 against 0.318), as it did for v8 and v9.
- One window has no dark-slope score in any row, so the dark-slope mean is over 49 windows.

### Player settings

Which rows are the player's defaults (`PresetStudyTestReport.swift`, the plan comments;
`Sources/HDRPlayer/PlayerOptions.swift`, `skinProtection = .off`, `areaHighlights = .on`):
- **`-area` rows: today's defaults** (since 2026-11-11), with area-aware highlights on and skin protection off.
- **`-player` rows: the defaults until 2026-11-11**, with area-aware highlights and skin protection both on.

**Under today's defaults both candidates beat v9 and v6** (`-area` rows):

| row | absolute | shape | colour |
|---|---:|---:|---:|
| `v6-youtube-area` | 0.0958 | 0.0972 | 11.94 |
| `v9-youtube-area` | 0.0694 | 0.0697 | 10.38 |
| `candidate-youtube-area` | 0.0669 | 0.0669 | 8.16 |
| `rival709-youtube-area` | 0.0687 | 0.0688 | 10.29 |

- Candidate: −3.6% absolute and −4.0% shape against v9; −30.2% and −31.1% against v6.
- Rival: −0.9% and −1.3% against v9; −28.2% and −29.2% against v6.
- Area-aware highlights change neither the candidates nor v9: each `-area` row equals its preset row, so these
  margins are the preset margins. For v6 they change the result slightly (0.0958 against 0.0950).
- Per window against `v9-youtube-area`, 41 of 50 windows improve for the candidate and 37 for the rival.

**With skin protection on** (the defaults until 2026-11-11):

| row | absolute | shape | colour |
|---|---:|---:|---:|
| `v6-youtube-player` | 0.1354 | 0.1335 | 11.90 |
| `candidate-youtube-player` | 0.1068 | 0.1061 | 8.16 |
| `rival709-youtube-player` | 0.1090 | 0.1082 | 10.28 |
| `candidate-youtube-player-skin-weak` (skin protection 0.5) | 0.0801 | 0.0795 | 8.16 |
| `rival709-youtube-player-skin-weak` | 0.0821 | 0.0814 | 10.29 |
| `candidate-youtube-skin-only` (skin on, area off) | 0.1068 | 0.1061 | 8.16 |
| `v6-youtube-skin-only` | 0.1346 | 0.1335 | 11.90 |

- **With skin protection on, both candidates are much worse than under preset settings.**
  - Candidate: 1.60 × its preset row. Rival: 1.59 ×.
  - At the weak setting (skin protection 0.5, area on) the factor is about 1.20 (0.0801 and 0.0821).
  - The whole drop comes from skin protection:
    - each candidate's `-skin-only` row equals its `-player` row (to 1e-9);
    - its `-area` row equals its preset row.
  - v6 shows the same pattern: `-skin-only` 0.1346 against `-player` 0.1354.
- With skin protection on, both still beat v6 with skin protection on (`v6-youtube-player`) in 48 of 50 windows. The
  median ratio is 0.753 for the candidate and 0.764 for the rival.
- The study has no v9 row with skin protection on. So the candidates are not compared with v9 under that setting.

### K-Choreo and fancam subsets (pooled, windows averaged)

| | windows | v6 abs | v9 abs | cand abs | rival abs | v6 shape | v9 shape | cand shape | rival shape | v9 colour | cand colour | rival colour |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| K-Choreo (3 uploads) | 9 | 0.1114 | 0.0684 | 0.0688 | 0.0694 | 0.1136 | 0.0676 | 0.0684 | 0.0690 | 7.48 | 6.71 | 7.47 |
| fancams (14 uploads) | 41 | 0.0914 | 0.0696 | 0.0664 | 0.0686 | 0.0935 | 0.0702 | 0.0666 | 0.0687 | 11.02 | 8.48 | 10.91 |

- **On the K-Choreo subset, pooled, neither candidate beats v9.**
  - Candidate: +0.6% absolute, +1.2% shape.
  - Rival: +1.5% and +2.1%.
  - `2bBCbhwxUVU` drives this (1.059 / 1.070). In the other two KBS uploads both candidates beat v9.
  - The subset is three uploads and is reported, not gated.
- On fancams the candidate gains 4.5% absolute (5.1% shape) over v9 and the rival 1.4% (2.1%).
- Against v6, every K-Choreo window improves for both candidates (median ratio 0.563 for the candidate and 0.560 for the
  rival).

## What the candidates are

The frozen shapes are `results/youtube-lut-v2/selected.json` and `rival-709.json`. Their SHA-256 values are in
`frozen.json` and in the seal, and the seal names both.
- v6's seven curve values, unchanged.
- Decode trim from youtube-hlg-lut-v2 at tone 1 and chroma 1:
  - candidate: `trimTable` `lut-v2-offsets`;
  - rival: `lut-v2-709`.
- Output level 6.933975, which is v6's level 4.263531 × 1.15 × exp2(0.5 × 1). The table's own luminance shift is 0.5.
- Peak scale 0.659 (candidate) and 0.643 (rival), from each preset's measured peak (see "Peak").

Like v9, both belong to the `youtube-hlg-v2` decode. The colour step runs only when the trim is in effect.

## Data hygiene

**The pair-quality rule** is in `dataset/analysis/v10-pair-quality-v1.json`, under `rule`. It works per upload:
- dark bias over HLG code luma < 0.15, with a threshold of |bias| > 4.5 levels;
- a share8 fallback at 0.54 below 500 dark pixels;
- "unchecked" below 3 frames;
- correlation ≥ 0.9;
- frames at 2.25, 5.25 and 8.25 s of each window, at 256 × 144.

| split | windows checked | uploads | failed (dark bias) | unchecked | pass range | frame pairing |
|---|---:|---:|---|---|---|---|
| Tune (youtube-4k-v3) | 92 | 32 | `Qqzzn4q-MXg` (−14.41) | none | −2.01 … +1.63 | aligner offset, best SDR frame within ±2 (owner amendment) |
| Validation (youtube-4k-v3) | 82 | 29 | `HWOzx_hIGZs` (−11.71), `ivDC7Kh8l4g` (−11.81) | none | −1.28 … +1.32 | same |
| Test (youtube-v10-sections) | 54 | 18 | `DXBdraW0IT4` (−11.06) | none | −3.61 … +0.97 | manifest offset, no search |

- Every upload was decided by dark bias. No share8 fallback was used, and every upload kept all of its frames.
- Every failure is far from the threshold (−11 to −14). The worst Test pass is `FtB55uqyfw0` at −3.61.
- On the trim fit's cached frames the rule flags only `Qqzzn4q-MXg` (`tuneCached`), which is acceptance part 1. The
  window frames flag the same upload and no other Tune upload (part 2).
- **Filtered sets.**
  - youtube-4k-v10 Tune: 93 windows of 31 uploads.
  - youtube-4k-v10 Validation: 81 windows of 27 uploads.
  - The aligner then rejects 4 Tune and 5 Validation windows, so the search scored 89 Tune and 76 Validation windows.
    All 9 rejections are `alignmentFailed`.
  - The Test manifest has 51 windows of 17 uploads, and 50 were scored (see "The Test run").
  - 17 ≥ 15, so no spares were fetched.
- The table fit, the table record and the Test manifest carry the pair-quality record's SHA-256 (`52caae0c…`), and it
  matches the committed record.

**Window offsets** (`results/youtube-lut-v2/window-offsets.json`). The aligner's coarse offset was recorded for each
youtube-4k-v3 Tune and Validation window:
- Tune: 92 of 96 windows accepted. Validation: 82 of 87.
- Of the 174 accepted windows, 158 have the manifest's offset to the millisecond. Four more differ by 0.3–0.7 ms.
- 9 differ by about −1/30 s (two frames at 59.94 fps): `a2RiqFAohlo` w20/w70, `jIv-ebTYGrU` w20/w40, `BVf-pipXhN8`
  w40/w70, `On3ZB7DhJrA` w70 and `nI6Zp5P13Ow` w40/w70. These are the five uploads named under "Limits".
- `oKLGob5kZDY` w20 differs by +0.167 s.
- Two windows differ by 1 ms (`a2RiqFAohlo` w40, `oKLGob5kZDY` w70).

## The table (youtube-hlg-lut-v2)

The table is fitted by `dataset/analysis/fit_youtube_lut_v2.py`, from the trim fit's cached Tune frames of the 31
uploads that passed. `Qqzzn4q-MXg` was excluded, and Validation and Test were never read. The result is
`dataset/analysis/youtube-hlg-lut-v2.json`: 17 knots, luminance shift 0.5.
- **Luminance:** row 7 of the refit (absolute error, near-white constraint). Held-out luminance error (leave one upload
  out): 0.0748.
- **Rival (i):** `chroma709`, v9's kind of colour.
- **Form (ii):** `chromaScaleICtCp`.
- **Form (iii):** `dT`, `dP`, read with a tetrahedral blend, with each knot capped at 30 ΔE ITP. 100 knots sit at the
  cap.

Constraints and acceptance (`youtube-hlg-lut-v2-fit.json`, `-checks.json`; colour part, held out):

| | value | acceptance | passed |
|---|---:|---:|---|
| unconstrained fit reproduces the spike's 5.376 | 5.3759 | ±0.005 | yes |
| 1. grey stays grey (tetrahedral), rise over unconstrained | −0.0123 (5.3636) | ≤ +0.06 | yes |
| 1. 1024-step grey ramp, max colour (tone 1, any form) | 3.6e-5 ΔE ITP | < 0.01 | yes |
| 2. cap 30, cost against tetrahedral | 0.10% | ≤ 1% | yes |
| 3. near-white knot fall / off-knot fall / rays from black (tone 0.95 and 1.0, all forms) | 0 / 0 / 0 | ≤ 1e-6 | yes |
| 4. (iii) gain over (i) through the curve | 25.8% (5.368 vs 7.239) | ≥ 12.8% | yes |
| 4. (ii) gain over (i) through the curve | 13.7% (6.245 vs 7.239) | ≥ 7.6% | yes |

- All three forms were carried into the search.
- Constraint 3 was checked at the frozen tone 1.0 and at 0.95, at level 6.8148537. That level is the constraint-4
  level, not the frozen 6.933975.
- On the GPU the grey-ramp test asserts that grey output stays within one RGBA16Float step of the CPU reference, whose
  ramp is under 0.01 ΔE ITP. The GPU's small raw grey colour is output rounding, not colour the step adds.

## Search and selection (Tune/Validation)

**Dark gate**, derived again on the filtered manifest (`dark-gate.json`; candidate ≤ v6 × 1.05 + 0.005):
- Tune: v6 loss 0.1247, limit 0.1360.
- Validation: v6 loss 0.1160, limit 0.1268.
- The metric validation passed (`dark-metric-validation.json`, Tune coverage 0.989).
- The gate rejected no row.

**Grid:** 208 tone × level points with rival (i), on 89 Tune windows.
- 52 passed. The rejections were:
  - shape not better than v9: 117 (every row at tone ≤ 0.65);
  - catastrophic per-window regression: 100;
  - shadow safety: 37;
  - shadow lift: 3.
- Only tones 0.70–1.00 passed, so the shortlist (the best two per tone) has 14 points, not 32.
- Each was evaluated under all three forms:
  - Tune: 14 of 14 passed for (ii) and (iii).
  - Validation: 13 of 14 for (i) (`t070_l1125` is not better than v9), 14 of 14 for (ii) and (iii).

| | Tune abs | Tune shape | Tune colour | Validation abs | Validation shape | Validation colour |
|---|---:|---:|---:|---:|---:|---:|
| v6 | 0.0916 | 0.0990 | 10.74 | 0.0933 | 0.0979 | 12.88 |
| v9 | 0.0610 | 0.0623 | 8.24 | 0.0641 | 0.0649 | 10.72 |
| (iii) `lut-v2-offsets_t100_l1150` | **0.0535** | **0.0535** | **6.56** | **0.0593** | **0.0594** | **8.68** |
| (ii) `lut-v2-scale_t100_l1150` | 0.0548 | 0.0548 | 7.42 | 0.0598 | 0.0598 | 9.37 |
| (i) `lut-v2-709_t100_l1150` | 0.0573 | 0.0573 | 8.22 | 0.0611 | 0.0611 | 10.66 |

- v9 was re-scored on the filtered set. Its Validation 0.0641 is not comparable with the 0.0727 in v9's report, which
  was measured on the unfiltered 82 windows.
- **Selection** (`search.json`, `selection.reason`): (iii) replaces (i), with colour −18.6% (needs ≤ −8%) and
  objective −0.00176 (needs ≤ +0.0015).
  - Rival (i)'s best row was frozen beside it.
  - Every form's best row is at tone 1.00, level × 1.150.
- Against v9 on Validation:
  - candidate: absolute −7.5%, shape −8.6%, colour −19.0%;
  - rival: −4.7%, −5.9% and −0.6%.
- Check rows (`check.json`, Validation, absolute):
  - candidate tone only (chroma 0): 0.0693;
  - no trim: 0.3197;
  - chroma only: 0.3120 for the candidate and 0.3132 for the rival.
  - As for v9, the level and the table only work together.

## The Test run

The Test data is 18 uploads approved by the owner (4 KBS Kpop, 14 fancams), 3 windows each at 20/40/70% of the duration.
- They are cut as 18 s stream-copied sections of the VP9.2 HLG rendition and of YouTube's SDR rendition, by v9's method
  (`dataset/acquisition/youtube-v10/`).
- Before the one-shot run, only the fetch and the pair-quality check touched the pictures.

The Test needed three preparations:
1. **Attempt 1** (`test-attempt1.log`) stopped during preparation.
   - Frame reads of `pw-4je6tgDc` failed with `could not allocate offline pixel buffer`. The w20 SDR read recovered on
     retry; the w40 HDR read failed again.
   - Then the rule of the time stopped the phase, because it allowed only alignment exclusions.
   - No seal was written and nothing was scored.
2. **Attempt 2** (`test-attempt2.log`) was a fresh run the owner approved. The same window failed the same way, with
   swap flat. Again there was no seal and no score.
3. **Rule change (owner, 2026-11-18; commits 6f34aed, 4dd109f).**
   - In the Test phase only, a window whose frame read still fails after retries for a transient reason is excluded,
     not fatal. Transient reasons are an offline pixel buffer that cannot be allocated or locked, or the raw frame
     stream ending mid-frame or its pipe read failing.
   - The exclusion is decided before the seal and any score, and listed in `test.json` (`frameReadExcludedPairs`).
   - Every input or validation failure still stops the phase, and so do fewer than 15 usable uploads.
4. **Attempt 3** (`test.log`) succeeded.
   - `pw-4je6tgDc` w20 recovered on retry, and `v10_pw-4je6tgDc_w40` failed again and was excluded.
   - Log: "Test admitted: 50 windows of 17 uploads; 1 excluded (1 frame read, 0 alignment)".
   - It was sealed at 2026-11-18T05:34:25Z (`data_video/youtube-v10-sections/test-opened.json`), naming both
     candidates with their SHA-256 values. Then it was scored.
   - The same window failed in all three attempts. The cause is IOSurface pixel-buffer allocation in the
     one-time preparation of all windows, and it is unresolved.

## Deviations from the design and plan

- **Frame pick for pair quality (owner amendment, 2026-11-17, Task 5a).**
  - The window-frame acceptance on Tune flagged the sound upload `jIv-ebTYGrU` from frames two periods off: the
    aligner moves in 1/30 s steps and the windows are 59.94 fps.
  - The owner chose to pick, for each HLG frame on Tune and Validation, the SDR frame with the best luma correlation
    within ±2 frames of the aligner's frame (best-k ±2).
  - The Test stayed on manifest offsets, with no search.
  - The rule and the threshold were not changed. With the amendment only `Qqzzn4q-MXg` fails on Tune.
- **A cheaper colour step (Task 12a).**
  - As first built, the colour step cost +1.66 ms (ii) and +1.82 ms (iii) over v9, above the +1.5 ms limit.
  - Before the design's fallback to a cheaper colour space, the same ICtCp step was rewritten without changing its
    maths: a plain round trip that keeps neutral exactly neutral, with `powr`.
  - Re-measured, the costs are −0.01 ms (i, at target), +1.11 ms (ii, accepted) and +1.42 ms (iii, accepted). No refit
    was needed.
- **Swap rules.**
  - The plan's "do not start a long run with swap used above 1024 MB" was replaced by the owner on 2026-11-17: stop if
    swap grows by more than 200 MB during a run, or if a run takes more than 3× its estimate.
  - During the search run (dark gate, search and check) swap grew by about +1.5 GB over its start.
    - The monitoring agent had hit its rate limit, so the rule was breached unmonitored.
    - The results were kept, because the computation is deterministic and every phase finished under its estimate.
  - For the Test run the owner set a time-only rule.
- **The Test needed three preparations**, and its exclusion rule changed between attempts 2 and 3 (above).
- **Shortlist of 14, not 32**, because only tones ≥ 0.70 passed Tune.

## Peak

Both presets have the same core ceiling, level × mastering headroom: 6.933975 × 1.177778 = 8.17× SDR white. The table
darkens bright colours, so neither comes near it.

Each preset's real peak was measured (`TrimTestSupport.observedPeak`, 2026-11-18):
- a 65³ sweep over SDR codes at temporal adaptation 1, through the whole CPU reference, colour step and P3 limit included;
- printed first, then pinned.

| preset | ceiling | white (1, 1, 1) | real peak | at code | peak / ceiling | scale → presentation peak |
|---|---:|---:|---:|---|---:|---:|
| `calibrated-v10-youtube`, candidate (iii) (`lut-v2-offsets`) | 8.17 | 5.170 | 5.3775 | (1, 1, 0.75) | 0.65846 | 0.659 → 5.382 |
| rival (i) (`lut-v2-709`), not registered | 8.17 | 5.170 | 5.2469 | (1, 1, 0.75) | 0.64248 | 0.643 → 5.251 |
| `calibrated-v9-youtube`, for reference | 8.03 | 4.88 | 5.73 | (1, 1, 0.875) | — | 0.715 → 5.74 |

- **The placeholder's expectation did not hold.** White is not the brightest code.
  - In both presets the brightest output is a yellow-white, code (1, 1, 0.75): blue 48/64, the table's knot 12.
  - Its neighbours on the blue axis, 44/64 to 49/64 (0.69 to 0.77), sit within 0.03 of it in both.
  - White itself reaches 5.17×, brighter than v9's white (4.88×), but 3.9% below the candidate's peak and 1.5% below
    the rival's.
- The candidate's peak is 0.13 above the rival's at the same code. The two share the luminance table and differ only in
  the colour part.
- Each scale is the smallest three-decimal value whose presentation peak is at or above the observed peak: 0.658 and 0.642
  would fall below it.

The scale applies as for v9:
- only while the tone trim is in effect;
- other decodes, the SDR fallback and any player run with `--peak` or `--paper-white` get 1.

The core's own ceiling is unchanged, so the output Test scored is unchanged.

`YouTubeV10PresetTests` checks, for `calibrated-v10-youtube` (the rival's checks went with its preset name; its values
above are recorded here only):
- the 65³ bound and that the scale is the smallest such value;
- the GPU path at the peak code (8-bit blue 191) and its knot neighbours, and at white: at or under the presentation
  peak, with the peak code within 1% of it.

## Owner's choice

**At gate (d) (2026-11-18) the owner chose candidate (iii), `lut-v2-offsets_t100_l1150`.** It is registered as
`calibrated-v10-youtube`.
- **What it is.** It is `results/youtube-lut-v2/selected.json`: v6's seven curve values, youtube-hlg-lut-v2 with the
  ICtCp colour offsets (`.lutV2Offsets`) at tone 1 and chroma 1, level 6.933975, peak scale 0.659.
- **How to use it.** It is opt-in:
  - `HDRPlayer --preset calibrated-v10-youtube`;
  - the settings window's preset popup (재생 설정), or HDRWindow's 프리셋 menu;
  - `HDRSample` and `HDRBenchmark` take the same `--preset`, but they decode with the historical inverse OETF unless
    given `--sdr-transfer youtube-hlg-v2` (as the benchmark command under "Reproduce" does). Without it the output
    level, the table trim and the colour step do not apply, which leaves v6's curve on the plain decode.
- **It belongs to `youtube-hlg-v2`, like v9.** Under `youtube-hlg` it resolves to v6, under any other decode to v5. The
  safe SDR fallback drops the level and the trim, and the colour step with it.
- **The rival is not registered.** Rival (i) `lut-v2-709_t100_l1150` (`rival-709.json`) also beat v9. Its Test rows,
  peak (5.2469, scale 0.643) and cost (−0.01 ms over v9) are recorded in this report only.
- **The interim names are gone.** The two interim opt-in names (see the plan) were removed from the resolver, the
  configuration and the tests. `scripts/blind-ab.sh` and
  `scripts/render-youtube-preset-sheets.sh` now name `calibrated-v10-youtube` in their examples.
- **The defaults are unchanged.** The player keeps `calibrated-v6-youtube` (`testPlayerDefaultIsStillV6`). The tools
  keep `calibrated-v5` (`productionDefault`, `testProductionDefaultIsStillV5`).

**Display P3 sheets** (`scripts/render-youtube-preset-sheets.sh`, `SHEET_COLOUR=p3`; not committed). They are in
`.build/tmp/youtube-v10-sheets/`: 36 sheets, 16-bit.
- Six Validation windows, each at 2 s and 7 s (`scripts/pick_v10_sheet_windows.py`). Three windows have the largest
  skin share and three the largest share outside BT.709.
- Three comparisons: v9 against each candidate, and rival against candidate.
- The sheets were made under the old opt-in names.

**Blind A/B tallies: not shared yet.** The owner has not shared any `scripts/blind-ab.sh` summaries. The choice above
was made at gate (d) without them.

## Next steps

- **Make v10 the player's default (owner: yes, as a follow-up).** This plan does not change it. The follow-up changes
  `PlayerOptions.defaultPreset` and the tests that pin v6 (`testPlayerDefaultIsStillV6` and the default checks in
  `YouTubePresetTests`). The tools' default stays `calibrated-v5`.
- Add the blind A/B tallies to this report if the owner shares them.

## Cost

GPU time per frame at 3840 × 2160 on the M2 (`results/youtube-lut-v2/cost.json`; `HDRBenchmark`, 120 frames, p50,
median of two runs):

| | p50 | over v9 | verdict |
|---|---:|---:|---|
| v9 | 3.4840 ms | — | — |
| (i) rival `lut-v2-709` | 3.4695 ms | −0.0145 ms | target (≤ +1.0) |
| (ii) `lut-v2-scale` | 4.5975 ms | +1.1135 ms | accepted (≤ +1.5) |
| (iii) candidate `lut-v2-offsets` | 4.9015 ms | +1.4175 ms | accepted (≤ +1.5) |

- The candidate is in the accepted band, not the target. Its margin to the +1.5 ms limit is 0.08 ms, whether measured
  against the 4.98 ms limit or against the measured v9.
- The rival costs what v9 costs.
- Before Task 12a, (iii) cost +1.823 ms and (ii) +1.6555 ms (`cost.json`, `beforeTask12a`).

## Limits

- **Small margins.**
  - The candidate beats v9 by 3.6% absolute and the rival by 0.9%.
  - Both gains are about half or less of their Validation gains, and the rival's is within what a few uploads can
    move.
  - Neither verdict depends on a single upload: leaving any one out keeps both.
- **Frame pairing.**
  - The study pairs SDR and HDR frames by the aligner's coarse offset (on a 1/30 s grid) and then by the nearest
    timestamp within 18.3 ms. There is no per-frame refinement.
  - In five uploads the pair-quality frame search found the best-matching SDR frame two frames from the aligner's frame,
    at the edge of its ±2 search, so the true error may be larger:
    - Tune: `a2RiqFAohlo`, `jIv-ebTYGrU`;
    - Validation: `BVf-pipXhN8`, `On3ZB7DhJrA`, `nI6Zp5P13Ow`.
  - This adds the same motion error to every preset compared on those windows, so the comparison stays like for like.
    It does inflate absolute numbers and adds noise.
  - The Test is paired the same way. No per-frame refinement was applied there either.
- **Winner at the grid's edge.** Every form's best row is at tone 1.00, the top of the tone grid.
  - On Validation the best shape objective falls with tone and flattens toward the top. For (iii) it is 0.06296 at
    0.70, 0.05939 at 0.95 and 0.05935 at 1.00.
  - An optimum above 1 is possible but would be small. The grid was not widened after the fact.
- **Cost.** The candidate's colour step is in the accepted band (+1.42 ms), 0.08 ms under the limit.
- **Player settings.**
  - Under today's player defaults (area-aware highlights on, skin protection off) both candidates beat v9 and v6 by
    their preset margins.
  - With skin protection on (the defaults until 2026-11-11), both score about 1.6 × their preset rows, and about 1.20 ×
    at the weak setting.
  - They still beat v6 with skin protection on, but the study has no v9 row with skin protection on.
- **Coarse evidence.** Every window is scored on proxies about 320 px wide, so small saturated lights are averaged
  toward neutral. This holds for the colour yardstick and for the selection's 8% colour margin too.
- **Correlated uploads.** The 17 Test uploads make 12 units when each correlated group counts once. On group A (Mintt
  in Kuala Lumpur: three BABYMONSTER solos from 2026-11-14 and IVE from 2026-04-04, four uploads) both candidates are
  worse than v9: 1.030 and 1.049.
- **K-Choreo subset.** On 3 uploads (9 windows) neither candidate beats v9 pooled, driven by `2bBCbhwxUVU`.
- **Shared songs and channel.** Several Test songs appear in Tune/Validation as other performances, and KBS Kpop is a
  Tune channel.
- **Borderline content.** `-HvzaCiclZs` is a rehearsal, and `MJK3HlVkmU8` a fansign in a small hall.
- **One faulty example.** The pair-quality rule was built from one faulty pair. How often it misses one, or rejects a
  sound one, is unknown.
- **One Test window lost to a resource limit.** `pw-4je6tgDc` w40 could not be read in any attempt. The cause (IOSurface
  pixel-buffer allocation during the one-time preparation) is unresolved and may recur on larger manifests.
- **Colour safety on Tune** (design, "Risks"). Before the curve, six Tune uploads had a colour category more than 10%
  worse under form (iii). Skin and those hue sectors are what the eye test and the Display P3 sheets must look at.
- **Display assumption.** "On screen" in the yardsticks still assumes HLG reference white at SDR white.

## Reproduce

```bash
python3 -I dataset/analysis/v10_pair_quality.py freeze .
python3 -I dataset/analysis/v10_pair_quality.py tune-cached .
HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache .build/release/HDRCalibrate preset-study \
  --manifest data_video/youtube-4k-v3/manifest.json --output-dir results/youtube-lut-v2 --phase window-offsets
python3 -I dataset/analysis/v10_pair_quality.py windows . --split tune --offsets results/youtube-lut-v2/window-offsets.json
python3 -I dataset/analysis/v10_pair_quality.py windows . --split validation --offsets results/youtube-lut-v2/window-offsets.json
# --split test was run once before the search; never run it again (it would decode Test again)
python3 -I -B dataset/acquisition/youtube-4k-v10/build_manifest.py .
python3 -I -B dataset/acquisition/youtube-v10/build_manifest.py . --pair-quality dataset/analysis/v10-pair-quality-v1.json
python3 -I dataset/analysis/fit_youtube_lut_v2.py louo .
python3 -I dataset/analysis/fit_youtube_lut_v2.py summarise .
python3 -I dataset/analysis/fit_youtube_lut_v2.py final .
python3 -I dataset/analysis/fit_youtube_lut_v2.py check . dataset/analysis/youtube-hlg-lut-v2.json --tone 1.0 --out dataset/analysis/youtube-hlg-lut-v2-checks.json
python3 -I dataset/analysis/emit_youtube_lut.py --v2 dataset/analysis/youtube-hlg-lut-v2.json .
.build/release/HDRBenchmark --preset calibrated-v9-youtube --sdr-transfer youtube-hlg-v2 --width 3840 --height 2160 \
  --frames 120 --youtube-trim-table lut-v2-offsets        # also lut-v2-709, lut-v2-scale, and none
scripts/youtube-lut-v2-search.sh      # dark gate, search, check (Tune/Validation), results/youtube-lut-v2/
scripts/youtube-v10-lut-test.sh       # one-shot; refuses a second run (test-opened.json)
```
