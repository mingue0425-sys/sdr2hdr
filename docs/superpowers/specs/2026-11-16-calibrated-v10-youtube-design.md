# calibrated-v10-youtube: a cleaner, wider-colour 17³ table (design, 2026-11-16)

Status: proposal for the owner's approval, revised 2026-11-16 with the owner's answers to the reviewer's questions.
Decisions the owner has made are marked **(owner)**; those of 2026-11-16 are listed in "Decided by the owner". Calls
the study's designer made on the reviewer's other questions are marked **(designer)**; they are not the owner's. The
rest are proposals by the study's coordinator, marked **(proposed)**; the owner can change any of them before the plan
is written. A few proposals were added while writing this design, from what the code and records show: the colour
step's place after the tone curve, the 4-corner (tetrahedral) blend for colour, one tone × level search plus a per-form
shortlist, the 8% selection margin, the pair-quality fallbacks (500 dark pixels, share8 at 0.54, at least 3 frames)
and the 15-upload floor for Test. Where this document leaves a detail open, it says "left to the builder".

## Goal

A preset for YouTube K-pop stage videos, played from YouTube's SDR rendition of an HLG upload with the player's
YouTube decode (`youtube-hlg-v2`) **(owner)**. It must:

1. beat `calibrated-v9-youtube` on a new one-shot Test set, on the study's two existing yardsticks, pooled over all
   Test windows **(owner)**;
2. look better than v9 on the owner's MacBook Air (a Display P3 panel that shows at most 2.0× SDR white)
   **(owner)**, judged by the owner's eye in HDRPlayer (see "Judged by eye").

The one-shot Test scores two frozen candidates, each judged on its own: the form that wins the Validation selection and
rival (i), the new luminance table with v9's two-output colour (only one, if rival (i) wins the selection) **(owner)**.
The eye can choose only among candidates that passed the Test (see "Test protocol and criterion").

Peeking at the HDR rendition of a video is allowed in principle **(owner)**, but this design leaves it out of v10
(see "Not in v10").

## Words used in this document

- **Master**: YouTube's HLG (HDR) rendition of the same upload. It is what every preset is scored against.
- **Table**: a 17 × 17 × 17 grid of correction values over the SDR picture's R'G'B' codes (the values a video file
  stores, 0…1). A pixel's correction is blended from the 8 grid points ("knots") around its code. v9 has one.
- **Tune / Validation / Test**: the three groups of uploads. Tune is used to fit and tune, Validation to choose
  between candidates, Test once at the end. "Held out" means the number was measured on uploads the fit never saw;
  "in-sample" means it was measured on the uploads the fit was made from (and is optimistic).
- **Leave-one-upload-out (LOUO)**: a fit is repeated once per Tune upload, each time without that upload, and scored on
  the upload it left out. It gives held-out numbers from Tune alone.
- **Absolute and shape yardsticks**: the study's two scores (`PresetStudy`). Absolute compares our output with the
  master at the level the player shows (SDR white = 203.3 nits); shape first removes one brightness gain per content
  family. Lower is better.
- **ICtCp and ΔE ITP**: a colour space built for HDR (BT.2100) and its colour-difference measure (BT.2124). ΔE ITP of
  1 is about the smallest visible difference. I is brightness; Ct and Cp are the two colour directions. "Colour part"
  means the ΔE ITP computed from the two colour directions only.
- **BT.709, Display P3, BT.2020**: three colour ranges ("gamuts"), from narrowest to widest. SDR video is BT.709. The
  owner's panel shows Display P3. The master is coded in BT.2020.
- **Faulty pair**: an upload whose SDR and HLG renditions do not relate the way YouTube's conversion normally relates
  them (see "Data hygiene").

## Why this is expected to work

All evidence is from Tune only, from the trim fit's cached frames (`.build/tmp/youtube-trim-fit/`: 9 frames per
upload at 10%…90% of the duration, 256 × 144 pixels). No Validation or Test picture was read.

| Finding | Number | Held out? | Record |
|---|---|---|---|
| Tune upload `Qqzzn4q-MXg` does not follow YouTube's conversion. Predicting its SDR from its HLG with a conversion fitted on the other 31 uploads leaves an RMS error of 11.27 eight-bit levels, against 4.33 (median) and 8.62 (worst) for the others. | 11.27 / 4.33 / 8.62 | held out (LOUO) | `dataset/analysis/v10-table-refit-v1.json` (`part1.forwardLOUO`, `forwardLOUOOthers`) |
| Refitting v9's luminance table without that upload, with an absolute-error fit and a near-white constraint ("row 7"), lowers the luminance error from 0.0849 to 0.0748, or 11.9%, against the v1 recipe with the faulty pair still in training (31 uploads scored). | 0.0849 → 0.0748 (−11.9%) | held out (LOUO) | `v10-table-refit-v1.json` (`rows`) |
| The same recipe against the v1 recipe *without* the faulty pair in training (that is, the part due to the new fit alone): 0.0789 → 0.0748. | −5.2% | held out (LOUO) | `v10-table-refit-v1.json` (`killLine.changeVsRow2OutlierNotScored`) |
| The near-white constraint on its own costs nothing measurable (−0.02% against the same recipe without it). | −0.0002 | held out | `v10-table-refit-v1.json` (`nearWhiteConstraintCost`, "6b vs 2") |
| 11.1% of master pixels lie outside BT.709 (the BT.709 channel minimum below −1% of luminance). v9 cannot produce them. They carry 28.5% of v9's colour error (v9 as shipped). | 11.1%; 28.5% | share: a property of the masters; error share: in-sample (v9's table was fitted on these uploads) | `dataset/analysis/v10-colour-v1.json` (`q2.all32.byExcursion`; shares 0.0695 + 0.0229 + 0.0185, error shares 0.2189 + 0.0434 + 0.0223) |
| A three-output table (luminance and two ICtCp colour offsets) cuts the colour part of ΔE ITP from 7.23 to 5.45, 24.5%, against the two-output table. Kept inside BT.709 it gains only 10.7%. | −24.5%; −10.7% | held out (LOUO, 32 scored) | `v10-colour-v1.json` (`q4."17^3 LOUO".c`, `c709`) |
| The full proposal: row-7 luminance, colour offsets fitted by absolute error, output limited to Display P3 ("row7 \| c L1 P3 clip"). Colour part 7.24 → 5.38 (−25.7%, this document's ratio of the two recorded values) against row-7 luminance with v9's kind of colour ("row7 \| a 709cap"). | 7.240 → 5.376 | held out (LOUO, 31 scored) | `dataset/analysis/v10-joint-table-v1.json` (`rows`) |
| Of the colour gain from leaving BT.709, a Display P3 limit keeps 93.8% for that absolute-error fit (82.3% for the squared-error fit). | 93.8% (82.3%) | held out | `v10-joint-table-v1.json` (`p3Survival."row7 \| c L1"`, `"row7 \| c"`) |
| Only 5.4% of master pixels lie outside Display P3, against 11.1% outside BT.709. | 5.37% | — | `v10-joint-table-v1.json` (`outsideGamut.P3`, 32) |
| Colour moves in every recipe leave luminance alone (largest per-pixel difference 6.7e-7). | — | — | `v10-joint-table-v1.json` (`sanity`) |

What the score does not see well: the absolute yardstick weighs colour, but mostly saturation. On Validation, v9
without its chroma correction scores 0.0813 against 0.0727 with it (`docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`, "Check
rows"), so saturation moves the score by about 12%. Hue and colours beyond BT.709 are not weighed directly. That is
why this design adds a colour yardstick (reported) and an eye test.

## What v10 is

v10 is v9 with a new table, **youtube-hlg-lut-v2** **(proposed)**:

- **v6's seven curve values stay**, as in v8 and v9.
- **Luminance**: the table in `dataset/analysis/youtube-hlg-lut-v2-candidate.json` (row 7 of the refit: no faulty
  pair, absolute-error fit, near-white constraint; fitted on 31 Tune uploads, never saw Validation). If the
  pair-quality rule below removes any other Tune upload, this table is refitted with the same recipe without it.
- **Colour**: two ICtCp offsets per knot, fitted by absolute error, with two added safety constraints (grey stays grey;
  a cap on each knot's offset). The output is limited to Display P3.
- **Tone strength and output level**: searched again on Tune/Validation with v9's 208-point grid and gates.

Two simpler forms of the same table are carried into the search as rivals, so the full colour form has to earn its
place (see "Search and selection"). If a rival wins the selection, that rival is the selected candidate. Rival (i) is
scored on Test beside the selected candidate in any case **(owner)**, and what is registered as `calibrated-v10-youtube`
follows from the Test outcome (see "Test protocol and criterion").

### What must be re-derived, not copied from v9

- **The level-restoring factor.** v9's table was shifted down by 0.5 log2 so it never brightens. Its output level is
  v6's level × the grid's level ratio × exp2(0.5 × tone). The candidate table also carries `luminanceShift` 0.5
  (`youtube-hlg-lut-v2-candidate.json`), but the factor must be read from the final table's own shift, not assumed.
  Today `PresetStudy` reads the shift from the single constant `HDRColorMath.youtubeTrimLUTLuminanceShift`
  (`Sources/HDRCalibration/PresetStudy.swift`, around line 1252); each table needs its own.
- **`youtubePeakScale`.** v9's 0.715 came from v9's table. The new table changes near-white: white is now the brightest
  near-white code ((1, 1, 0.94) and (1, 1, 0.875) sit at 0.9932 and 0.9892 of white, against 1.05 and 1.1077 for v9;
  `v10-table-refit-v1.json`, `nearWhite`). The real peak must be measured again with the 65³ code sweep at temporal
  adaptation 1, as `YouTubeV9PresetTests` does, through the whole v10 pipeline (colour step and P3 limit included).
- **The real peak itself**, for the report and for the presentation (`effectivePresentationPeak(for:)`).

## Data hygiene (first, before anything is scored)

### The pair-quality rule (fixed here)

`dataset/analysis/v10_pair_qa.py` turned the accidental finding about `Qqzzn4q-MXg` into a rule. It is fixed here,
before it is applied to any Validation or Test picture.

- **Unit**: the upload. A manifest lists windows; the rule pools all frames of an upload and keeps or removes all of
  its windows together.
- **Frames** **(proposed)**: three frames from each window used for the upload, at 2.25 s, 5.25 s and 8.25 s of
  content time in the HLG window file, and at the same content time in the SDR file. Which windows, and how the SDR
  time is found, depends on whether the study's aligner has already run on the split **(designer)**:
  - *Tune and Validation* (the aligner ran in the v9 study): only the windows the aligner accepted, that is the 92
    Tune and 82 Validation windows the study scored (`tunePairs`, `validationPairs`). Windows it rejected give no
    frames; `results/youtube-lut-v1/search.json` lists them in `excludedPairs` (9 windows, all `alignmentFailed`,
    none of them among the scored ones). The SDR time is the HLG time corrected by the aligner's measured offset for
    that window, not the manifest's (youtube-4k-v3 windows start up to 0.83 s apart). Note: that record holds only
    the rejections. The aligner's measured offsets
    (`coarseOffsetSeconds` in the prepared evaluation plan, `PreparedEvaluationPlan.swift`) are computed in memory
    during preparation and are not written to `search.json`, `check.json` or `test.json`; how the check obtains them
    is left to the builder.
    - **Owner amendment (2026-11-17, gate (b))**: the aligner's offset is refined per frame. Among the SDR frames
      within ±2 frame periods of the aligner's frame, the one whose luma plane correlates best with the HLG frame's
      is used (ties: smallest shift, then the earlier frame); the 0.9 filter applies to that frame. Why: the windows
      are 59.94 fps but the aligner moves in 1/30 s steps (2 frames), and the window-frame acceptance flagged sound
      `jIv-ebTYGrU` from frames 2 periods off. With the best frame only `Qqzzn4q-MXg` fails (−14.414; `jIv-ebTYGrU`
      −0.533, `a2RiqFAohlo` −0.445; `.superpowers/sdd/2026-11-16-calibrated-v10-youtube/gate-b-diagnostic.md`).
      Risk accepted: choosing the frame by correlation selects on the data; a global brightness or colour fault does
      not lower luma correlation, so the choice cannot hide it (`Qqzzn4q-MXg` peaks at the aligner's frame on all 9).
  - *The new Test* (no aligner record exists before the one-shot run): every window the manifest lists, with the
    manifest's offset, i.e. the SDR time is the HLG time minus the window's `sdrMinusHDRStartSeconds`. The fetch record
    shows every pair starting within 2 ms (`fetch-record.json`, below).

  That is 9 frames for an upload with three usable windows. Each frame is area-downscaled to 256 × 144 R'G'B'
  (limited to full range, BT.709 matrix for SDR, BT.2020 for HLG), exactly as `fit_youtube_trim._frame` does. A frame
  pair whose two luma planes correlate below 0.9 is dropped, as in the fits. Frames come from the windows because the
  new Test has only the windows (18 s sections cut to 10 s); Tune and Validation use their windows too, so one
  definition serves every split. No split has window frames cached: the trim fit's cache holds frames from the
  full-length Tune sources, not from the windows, so the check needs a new decode on Tune as well as on Validation
  and Test **(designer)**.
- **The conversion it compares against**: YouTube's HLG→SDR conversion as three 17³ tables, fitted as in
  `v10_pair_qa.py` (64³ cell aggregation, each upload weight 1e5, ridge 1, smoothing 10), fitted on the cached Tune
  frames (10–90% of each upload), not on window frames. For Validation and Test it is frozen once from the 31 sound
  Tune uploads and stored as a file. For each Tune upload it is fitted without that upload (the record's `louoSound`
  form).
- **Statistic: dark bias.** Over pixels whose HLG code luma (BT.2020 weights) is below 0.15, excluding pixels black
  in both renditions (letterbox): the mean of (predicted SDR − actual SDR) × 255 over the three channels, in 8-bit
  levels, pooled over the upload's kept frames.
- **Threshold**: an upload fails if |dark bias| > 4.5 levels.
- **Fallback**: if the upload has fewer than 500 dark pixels in its kept frames, the rule uses `share8` instead (share
  of standard-sample pixels whose largest channel error exceeds 8 levels) with a threshold of 0.54.
- **Unchecked uploads** **(designer)**: if fewer than 3 frame pairs survive the correlation check, the upload cannot
  be checked. That is not a rejection: the upload is marked "unchecked", kept in its split, and listed in the
  pair-quality record and the report. An unchecked Tune upload does not stop the Tune acceptance step. Three frames
  are enough by the record: dark bias separates the faulty pair from every sound upload even from a single frame
  (`fewerFrames`, below).
- **Output**: one number per upload (the statistic used, or "unchecked"), plus the frame and pixel counts needed to
  apply the rule. No picture is written to disk.

Why these values (`dataset/analysis/v10-pair-qa-v1.json`, Tune, held out):

| | faulty pair | worst sound upload | threshold | record field |
|---|---:|---:|---:|---|
| dark bias, per upload | −11.52 | 1.74 (`1XBSMop4F4E`) | 4.5 | `proposal`, `transforms.louoAll."256x144".perUpload` |
| dark bias, per frame | weakest frame 8.99 | strongest of 264 sound frames 3.28 | 4.5 | `proposal.perFrame` |
| dark bias, any 1, 2 or 3 frames pooled | weakest subset 8.99 / 8.99 / 9.11 | strongest 3.28 / 2.18 / 2.10 | 4.5 | `fewerFrames` |
| share8, per upload (fallback) | 0.775 | 0.371 (`oKLGob5kZDY`) | 0.54 | `transforms.louoAll."256x144".separation.share8` |
| share8, per frame | weakest 0.610 | strongest 0.499 | 0.54 | same |

- 4.5 is the record's own threshold (the geometric midpoint, rounded). The margins are 2.59× over the worst sound
  upload and 2.56× under the faulty pair (`proposal`).
- The 0.54 fallback is this document's own arithmetic, by the record's rule (geometric midpoint of 0.775 and 0.371 is
  0.536, rounded). It lies between the per-frame values too.
- 500 dark pixels is below the smallest sound Tune upload (870, `zWpnFNYlggE`); 15 Tune frames have no dark pixels at
  all (`v10_pair_qa.py` docstring).
- The threshold was set on frames spread over 10–90% of each upload; here it is applied to frames inside the windows.
  The Tune acceptance check below tests exactly that change.
- The rule held at 128 × 72 and 64 × 36 (faulty 11.51 / 11.49 against sound worst 1.79 / 1.76; `proposal.lowerResolution`).

**Acceptance before use (on Tune; designer)**. Two parts, both required:

1. *The rule as recorded*: on the trim fit's cached frames, `dataset/analysis/v10-pair-qa-v1.json` flags only
   `Qqzzn4q-MXg`. This is already shown by the record; the new implementation reproduces it (see "Tests").
2. *The window-frame implementation*, the one Validation and Test go through: on Tune's own window frames (new decode,
   aligner-accepted windows, aligner offsets; above), it must flag `Qqzzn4q-MXg` and no other Tune upload.

If part 2 flags another upload, or does not flag the faulty pair, the work stops and the owner is told. The rule is
not tuned and retried. An "unchecked" Tune upload is listed, not counted as flagged.

### Where it is applied, in this order

1. **Tune** (32 uploads, 92 scored windows; `v10-pair-qa-v1.json`, `records.rows`). Expected to remove
   `Qqzzn4q-MXg`. This needs a new decode of 3 frames per accepted window (the cache holds no window frames).
2. **Validation** (29 uploads, 82 scored windows; same record). Validation has no frame cache either, so this also
   needs a new decode of 3 frames per accepted window. The plan budgets both decodes **(designer)**. The record lists
   Validation uploads that are far from the median *by score* (`records.flagged`): `On3ZB7DhJrA`, `HWOzx_hIGZs`,
   `ivDC7Kh8l4g`, `nI6Zp5P13Ow`. They are candidates by score only, not diagnosed. The rule decides, not the score:
   a high score is not a reason to remove an upload.
3. **The new Test**, before the search starts and before any candidate exists, so the Test count is fixed first (see
   "Test protocol"). Every listed window, manifest offsets.

The filtered Tune and Validation go into a new manifest that refers to the youtube-4k-v3 window files by relative
path, as v3 did for v2 (proposed path: `data_video/youtube-4k-v10/manifest.json`, with no Test entries). Every preset
in the comparison (v6, v9, the candidates) is scored on that same filtered set, so the comparison is like for like.
v9's published Validation numbers (0.0727 absolute; `results/youtube-lut-v1/check.json`, 82 windows) are therefore
not the numbers v10 is compared with; v9 is re-scored.

The spent Tests (youtube-4k-v2, youtube-4k-v3, youtube-v9-sections) are in no split. Their far-out uploads (by score:
`4_pO7cFrjIU`, `_ctSy8xDjmI`, `GsLKpx2bIXk`, `w6608aDQlnE`, `aRhvMfO5EGI`, `dVqB_yifeBg`, `VxcR-tQeMYE`, `6omfHd9-m2g`;
`records.flagged`) are not checked, because no v10 number is computed on them.

## The table

### Fit

All fits use the trim fit's cached Tune frames, every upload weighted equally, the uploads that passed the rule, and
the knot layout of v9 (index = (r × 17 + g) × 17 + b, knot k at code k/16).

- **Luminance**: row 7 of `v10_table_refit.py` (absolute error by IRLS, 6 steps, weights 1/max(|r|, 0.01); ridge 1,
  smoothing 10; near-white constraint; clip to [−1, 0.5], dark corner takes the (1, 1, 1) knot, shift so the maximum
  is 0).
- **Colour, full form (iii)**: the two offsets (dT, dP), where T = Ct/2 and P = Cp. The targets are T and P of the
  master minus T and P of the decode rescaled to the master's luminance. Fitted by absolute error of the (dT, dP)
  vector (IRLS, 6 steps, weights 1/max(|r|, 1/720), i.e. 1 ΔE ITP), ridge 1, smoothing 10, trained on the same
  uploads as the luminance. Knots whose every index is at most 1 carry no colour change. This is "c L1 P3 clip" of
  `v10_joint_table.py`: fitted to the unrestricted master and limited to P3 at the output, which scored better than
  fitting to a P3-limited master (5.376 against 5.414; `v10-joint-table-v1.json`, `rows`, 31 scored).
- **Colour, rival (i)**: v9's kind of colour, a log2 chroma scale moved at constant BT.709 luminance and capped inside
  BT.709. Its table is the `chroma` column of the candidate file (v1 recipe, without the faulty pair).
- **Colour, rival (ii)**: one log2 scale of (Ct, Cp) at constant I ("a ICtCp" of the joint study), clipped to
  [−1, 0.5]. A scale cannot add colour to a grey pixel, so it never leaves the grey axis.

### Constraints added before any search (proposed)

Each is fitted and checked on Tune (LOUO, 31 scored) before Validation is read. A fallback that also fails is
reported to the owner, not tuned further; what then happens to the form is stated under each constraint.

**1. Grey stays grey (form iii).** The record shows the unconstrained offsets tint a pure grey ramp R' = G' = B' by up
to 2.08 ΔE ITP (at code 0.094; median along the ramp 0.50), where v9's colour adds about 3e-5
(`v10-joint-table-v1.json`, `checks.row7.colour."c L1 P3 clip"` and `"a 709cap"`, `greyRampChromaMax` and
`greyRampChromaMedian`).

- *Requirement*: the offsets evaluated anywhere on R' = G' = B' are zero.
- *How*: setting the 17 diagonal knots to zero is not enough, because the usual 8-corner (trilinear) blend uses
  off-diagonal knots between grid points. The colour outputs are therefore read with a 4-corner (tetrahedral) blend,
  which on the diagonal uses only the two diagonal knots, and fitted with the same blend, with the diagonal knots held
  at zero. The luminance output keeps v9's trilinear blend.
- *Acceptance*: the held-out colour part rises by at most 0.06 ΔE ITP over the unconstrained fit (5.376). This is
  derived from the record: grey-input pixels (SDR code saturation below 0.05) are 7.21% of pixels, and the
  unconstrained offsets lowered their colour error from 1.33 to 0.51 (`sectors."row7 | a 709cap"` and
  `"row7 | c L1 P3 clip"`, `grey input`). Giving all of that back costs about 0.0721 × 0.82 = 0.059. The constraint
  knowingly gives up that gain on grey-ish pixels in exchange for never tinting a grey.
- *Verification*: a 1024-step grey ramp through the whole pipeline adds less than 0.01 ΔE ITP of colour anywhere.
- *Fallback*: keep trilinear and multiply the offsets by a ramp in SDR code saturation, 0 at saturation 0 rising to 1
  at 0.05 (smoothstep), fitted through the same ramp. Same acceptance.
- *If the fallback also misses* **(designer)**: form (iii) is dropped from the search; forms (i) and (ii) continue.
  The result is reported to the owner and the study does not pause for it. Form (ii) is not affected: a scale of
  (Ct, Cp) cannot add colour to a grey pixel, so it never leaves the grey axis and needs no such constraint.

**2. A cap on each knot's offset (form iii).** Unclipped, the largest knot offset is 48.9 ΔE ITP
(`checks.row7.colour."c L1 P3 clip".tableMaxShiftDE`).

- *Cap*: 720 × |(dT, dP)| ≤ 30 ΔE ITP per knot. 30 covers the mean distance of the most out-of-BT.709 master pixels from
  BT.709 (27.1 ΔE ITP for the band below −0.1; `v10-colour-v1.json`, `q2.all32.byExcursion."<-0.1".excursion709`),
  so the cap removes the tail, not the typical correction.
- *Acceptance*: the held-out colour part rises by at most 1% against the uncapped fit.
- *Fallback*: a cap of 40; if that also costs more than 1%, keep 40 and report the cost. No record has measured a cap
  yet (open point).

**3. Near-white luminance (all forms).** The row-7 table has no near-white fall at tone 0.95 or 1 on the knot sweep, and
none on the off-knot sweep of the full output luminance after the colour step and the P3 limit, and luminance never
falls along rays from black (`v10-joint-table-v1.json`, `checks.row7`, `refitNearWhite`, `nearWhiteOffKnot`,
`raysFromBlack`; all 0.0). The final emitted table (after constraints 1 and 2) must pass the same three checks,
including through the tone curve at the frozen tone strength.

**4. Colour through the tone curve (forms ii and iii).** The spikes fitted and scored the colour offsets before the
tone curve (`v10_joint_table.py`: "no tone curve (it changes no chromaticity)"). ICtCp is not scale-free: the same
offset moves colour by different amounts at different brightness. v10 applies the offsets after the curve (see "The
order at run time"), at the output's brightness.

- *Check*: on Tune, LOUO, score the colour part of the complete played output (decode, table, v6's curve, output level;
  preset settings, as `v10_colour.py` ports v9) for (i), (ii) and (iii), at v9's tone 0.95 and level 6.8148537.
- *Acceptance*: form (iii)'s gain over (i) through the curve is at least half its gain before the curve, that is at
  least 12.8% (half of 25.7%). For form (ii), at least 7.6% (half of its 15.2%: "row7 | a ICtCp" 6.139 against 7.240,
  31 scored).
- *Fallback*: a form that fails is not carried into the search. If both fail, only rival (i) goes into the search,
  and it is the only candidate scored on Test.
- Form (ii) under a Display P3 limit was not measured (the record's row is limited to BT.2020); this check measures it.

### Format

- One record, `dataset/analysis/youtube-hlg-lut-v2.json` (proposed name), holding per knot: `luminance`, `chroma709`
  (rival i), `chromaScaleICtCp` (rival ii), `dT` and `dP` (form iii); plus the luminance shift, the knot count, the
  constraints applied, the ICtCp brightness convention (below), the uploads trained on, and a hash of the pair-quality
  record. Version string `youtube-hlg-lut-v2`.
- Emitted, as v9's table is, into Swift (`Sources/HDRCore/YouTubeTrimLUT.swift` or a sibling file) and into
  `SDRToHDR.metal` between its own BEGIN/END markers. `emit_youtube_lut.py` today hard-codes the v1 markers and two
  values per knot; it needs a v2 mode.
- In the shader: the luminance and the two-value colour of each form as `float2` arrays like v9's
  (4,913 entries each), and (dT, dP) as a separate `float2` array. v9's table stays: v9 must keep playing exactly as it
  does.
- `HDRYouTubeTrimTable` gains cases for the three forms. The shader's table switch is a single bool function constant
  today (`kYouTubeTrimLUTConstant`); it needs to select among v1 and the three v2 forms, so all of them can live in one
  binary (the study evaluates them side by side). `PresetStudy`'s `--trim-table` accepts the new names, and the frozen
  shape's `trimTable` field (`PresetStudyShape`, today "lut" or nil) names the form, so the two Test candidates, which
  may be of different forms, are each fully described by their own shape.

### The order at run time

Today the decode trim runs inside `linearizeSignal` (`SDRToHDR.metal`, `youtubeTrim`), in linear BT.709, before the
tone curve. Its input is the decoded light of codes clamped to 0…1, so every BT.709 channel starts at 0 or above. Its
chroma step scales colour away from neutral at constant luminance by exp2(chroma × C), but caps that scale at
luminance / (luminance − smallest channel), the largest scale at which no channel goes below 0; the function then ends
with `max(…, 0)`, which on this path is the only clamp after the trim. (The later `max(…, 0)` in `linearizeSignal`
applies only when `inputPrimaries` is 1 or 2, SMPTE-C or EBU 3213 input; YouTube's SDR is BT.709, `inputPrimaries` 0,
so it does not apply here.) The chroma cap is why v9 cannot leave BT.709. The proposed order:

1. Decode (`youtube-hlg-v2`), linear BT.709, as today.
2. **Luminance correction**, in the trim's slot, as today: × exp2(tone × L). This stays in `linearizeSignal`, which the
   analysis kernels (scene statistics, area masks) also call, so they keep seeing the corrected brightness.
3. Rival (i) only: v9's chroma step, in the trim's slot, as today.
4. Tone curve, area reduction, output level, skin protection, saturation compensation: unchanged
   (`transformSignalRGB`).
5. BT.709 → BT.2020 (`kBT709ToBT2020 * expanded`), as today.
6. **Colour step (forms ii and iii)**, new, here:
   - convert the BT.2020 output to absolute nits with SDR white = 203.30556 nits (the study's convention,
     `PresetStudy.scoringPaperWhiteNits`), a fixed constant, independent of the player's paper-white setting;
   - convert to ICtCp, add (2·dT, dP) to (Ct, Cp) or scale them (form ii), convert back;
   - rescale so luminance equals what it was before the step;
   - **limit to Display P3**: move toward neutral at constant luminance until no Display P3 channel is negative
     (the `limit(…, 'P3')` of `v10_joint_table.py`), then back to BT.2020.
   The table values (dT, dP) are looked up from the SDR code, which `transformSignalRGB` has as `signal`.
7. `gamutCompress` (peak and negative BT.2020 channels) and the output clamp, as today. No Display P3 limit exists in
   the code today; `gamutCompress` handles only negative BT.2020 channels and the peak.

Why the colour step goes after the curve: its targets are the master's colour at the master's brightness, and after
the curve and level our brightness is closest to the master's (that is what the luminance side is tuned for). This
placement differs from the spikes, which is why constraint 4 checks it.

The colour step is on exactly when the trim is on: under any other decode and in the SDR fallback (no active EDR) it is
off, as the trim is today (`effectiveYouTubeTrim(for:)`).

The CPU twin (`HDRReference.process`, `HDRColorMath.youtubeTrim` in `ColorManagement.swift`) gets the same steps in the
same places, and the existing GPU/CPU parity tests cover the new forms.

**On the way to the screen.** The player's EDR layer is `extendedLinearITUR_2020` (`DisplayCapabilities.colorSpace`,
`HDRMetalView.swift`), and the presentation maps luminance and keeps BT.2020 colour (`mapDirectEDR`,
`Presentation.metal`); only the SDR fallback converts to BT.709. So colours inside Display P3 reach the owner's
panel. How macOS shows BT.2020 colours outside the panel's range was not confirmed in this repository (open point);
the P3 limit makes it matter little.

## Search and selection (Tune/Validation)

### Before the search (Tune only; no Validation picture)

1. The pair-quality rule on Tune (with its acceptance step), Validation and Test (above), and the filtered manifest;
   spares for Test if fewer than 15 uploads remain (see "Test data").
2. Fit the final table (constraints 1–4), emit it, build, unit tests (see "Tests").
3. Cost check (see "Cost"). A fallback chosen here, or a form dropped here, is chosen before Validation is read.
4. **The dark gate is derived again.** v8's frozen gate file (`results/youtube-4k-v3/dark-gate.json`) is tied to the
   v3 manifest's hash, and `PresetStudy.loadDarkGate` refuses any other manifest. The `dark-gate` phase is run on the
   filtered manifest with the same rule (candidate ≤ v6 × 1.05 + 0.005 per split; validation of the metric on v6 and
   the plain decode). This re-derives v6's limits on the filtered set; it does not change the rule.

### The grid

- v9's grid **(proposed, as in v9)**: tone strength 0.25 to 1 in steps of 0.05 (16 values) × output level v6 × 1.000 to
  × 1.300 in steps of 0.025 (13 values) = 208 points, each level multiplied by the new table's own restoring factor.
  v6's seven curve values and mastering headroom. Colour strength fixed at 1 (as v8 and v9).
- The 208 points are searched once, with rival (i). This is a cost trade-off: colour moves keep luminance, but the
  objective also weighs saturation (v9's chroma correction alone moved it by about 12% on Validation), so the best
  tone × level point for form (ii) or (iii) may differ slightly from rival (i)'s. The shortlist of two points per tone
  value gives each form a choice of 32 points, which limits that risk.
- The best two points per tone value by Tune absolute (at most 32, `validationShortlist`, as v8 and v9) are then
  evaluated under each colour form that passed constraint 4: on Tune (for the Tune gates) and on Validation.
  That is at most 208 + 64 Tune evaluations and 96 Validation evaluations. (Three full 208-point searches would cost
  about three times v8's 1 h 50 min.)

### Gates

v9's gates, unchanged, anchored on `calibrated-v6-youtube` on the filtered set: catastrophic per-window regression,
shadow error, shadow lift, the re-derived dark gate and its black-crush backstop, clipping and flicker; on Validation
also the highlight, midtone and hue-p95 regressions. The "must beat" preset is now `calibrated-v9-youtube`
(`--beat calibrated-v9-youtube`): shape below v9 on Tune, both yardsticks below v9 on Validation.

### A colour yardstick (reported, not gated)

`PresetStudy` gains a reported number per row and per window: the mean colour part of ΔE ITP against the master
(BT.2124, T = Ct/2, nits at SDR white = 203.30556), on the same samples and masks as the absolute yardstick. It is
reported for every row, v6 and v9 included.

### Selection rule on Validation (fixed now)

1. Among all (grid point, colour form) rows that pass every gate on Tune and Validation and beat v9 on both
   yardsticks on Validation, take for each colour form the row with the lowest Validation absolute objective.
2. Start from the best row of rival (i).
3. The best row of form (iii) replaces it only if its Validation colour error is at least **8%** lower than that row's
   *and* its Validation absolute objective is at most **0.0015** higher. If (iii) does not qualify, apply the same test
   to form (ii).
4. If no rival (i) row qualifies in step 1, the qualifying row with the lowest Validation absolute objective among the
   other forms is selected. If no row of any form qualifies, the study stops: there is no v10 candidate, the Test is
   not read, and the owner is told.
5. The Test candidates are frozen in the selection record before the Test is read **(owner)**: the selected row,
   and rival (i) at its own best row (its row from step 1) if the selected row is not rival (i)'s. If rival (i) wins
   the selection, only it is frozen and scored. Today `search` writes the single winner to `selected.json`; it must
   also write rival (i)'s best row as a second frozen shape (file names left to the builder), and `search.json`'s
   selection reason names both.
   One case the owner's decision does not name: no rival (i) row qualifies in step 1 while a row of another form
   does. Then rival (i) has no best row, and only the selected row is frozen and scored **(designer)**: a row that
   failed the gates is not eligible for registration, so scoring it on Test could not change the outcome.

Why these margins:
- *8% colour* **(proposed)**: on Tune, held out, (iii) gains 25.7% and (ii) 15.2% over (i)
  (`v10-joint-table-v1.json`, `rows`, 31 scored). Gains have shrunk by about half from selection to Test before (v9:
  12% on Validation, 6% on Test; v7: 7.8% to 4.8%; v8 and v9 reports). Half of (ii)'s 15.2% is 7.6%, so 8% asks for a
  gain that should survive to Test.
- *0.0015 objective* **(designer)**: a judgement, not a measured noise level. For scale: on Validation, the owner's
  experimental preset, a grid point that passed every gate, "scores 0.0014 above the selected one"
  (`docs/YOUTUBE_4K_V8_PRESET_REPORT.md`, "Decision trail"); the report does not call that difference a tie or test
  its significance. 0.0015 is about 2% of v9's Validation 0.0727, and under a fifth of what v9's chroma correction
  moved the score (0.0813 → 0.0727).

## Test protocol and criterion

### Test data

- Candidates and selection: `dataset/acquisition/youtube-v10/candidates.json`, `selection.json`. The owner approved
  the 18 recommended uploads **(owner)**: 4 broadcaster uploads (KBS Kpop: 2 K-Choreo, 2 Music Bank one-takes) and 14
  fancams.
- Fetch: `dataset/acquisition/youtube-v10/fetch_sections.py`, v9's method unchanged (three windows per upload at
  20/40/70% of the duration, 18 s stream-copied sections of the VP9.2 HLG rendition, format 337, and of YouTube's SDR,
  315 or 313, cut at the same keyframe and rebased to 10 s). Record: `dataset/acquisition/youtube-v10/fetch-record.json`.
- The record shows all 18 approved uploads fetched, 3 windows each (54 pairs), every header check passed, 3.41 GB
  kept (3,414,459,262 bytes, the sum of `bytesKept`). Every HLG window is VP9 profile 2, 10-bit, `arib-std-b67`,
  BT.2020, 3840 × 2160, format 337; every SDR window is VP9 8-bit BT.709 at 3840 × 2160, format 315 for 15 uploads and
  313 for 3 (`_VIBw_kdAls`, `RIDOa6abW0c`, `MJK3HlVkmU8`). Every pair passed "same source start (|sdr − hdr| ≤ 0.002
  s)": 50 windows start at the same time and four at ±1 ms (`stq9Rnfrdag` w20 +1 ms, `bdJbJBopu_U` w40 +1 ms,
  `klrqOlvJMJ8` w20 +1 ms, `FtB55uqyfw0` w40 −1 ms; `sdrMinusHDRStartSeconds`).
- `_VIBw_kdAls`: the record's `events` list its first attempt as failed (yt-dlp exit status 1) and the single retry as
  successful with the same formats (hdr 337, sdr 313), 3 windows, all header checks passed, no other format or upload
  substituted; its entry under `uploads` is fetched and passing. The record is consistent.
- **The Test set is the 18 approved uploads, minus any the pair-quality rule removes, plus any spares fetched under
  the rule below.** The count is written into the report when known.
- Manifest: `dataset/acquisition/youtube-v10/build_manifest.py` wrote `data_video/youtube-v10-sections/manifest.json`
  (54 pairs; it opens no media and refuses uploads of earlier manifests). There is no `test-opened.json` beside it:
  the Test has not been read. (This design takes the manifest's pair count and the absence of the seal from the
  designer; the folder itself was not opened while writing it.)
- **Spares** **(owner)**: if the pair-quality rule leaves fewer than 15 Test uploads, spares are fetched from
  `dataset/acquisition/youtube-v10/selection.json` (`spares`, 12 listed) in the listed order, only after a fresh
  approval from the owner for that download. They are fetched by the same method, pass the same pair-quality rule,
  and are added to the Test manifest, all before the search starts. How many are requested at once is left to the
  builder.

### What may touch Test pictures before the one-shot run

Only two things:
1. ffprobe headers and stream copy (the fetch, already done);
2. **the pair-quality check**, which decodes 3 frames per listed window at 256 × 144 (both renditions, manifest
   offsets), computes one number per upload (dark bias, share8 under the fallback, or "unchecked") with the frozen
   Tune conversion, and writes that number and
   the frame/pixel counts to a record. It writes no picture, computes no preset output and no score, and runs before
   the search, so the Test count is fixed before any candidate exists.

If the rule removes Test uploads and fewer than 15 remain, spares are fetched as stated under "Test data", after the
owner's fresh approval for that download; the same two things are all that touch the spares' pictures.

### Candidates scored (owner)

The one-shot Test scores two frozen candidates: the row that wins the Validation selection, and rival (i) at its own
best row. If rival (i) itself wins the selection, only it is scored. Both are frozen in the selection record before
the Test is read (see "Selection rule on Validation").

### Criterion (fixed before Test is read)

> On Test, pooled over all Test windows, the candidate's objective is below `calibrated-v6-youtube`'s and below
> `calibrated-v9-youtube`'s on both yardsticks (absolute and shape, 203.3-nit white, preset settings: skin protection
> and area-aware highlights off, decode `youtube-hlg-v2`). Each scored candidate is judged by this criterion on its
> own. The colour part of ΔE ITP is reported for every row and upload and does not gate, because the earlier presets
> were never selected on it.

- **Pooled only (owner).** The verdict rests on the pooled yardsticks alone. There is no per-upload pass condition:
  per-video grading differences make one or two outliers a property of this data, and under a clause such as "no
  upload worse than 1.25 × v9", v9 itself would have failed against v8 (on v9's Test, `SESxme6qeyg` scored 1.67–1.90
  times v8's loss in all three windows; `docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`). `PresetStudy`'s pooled check
  (`beatsAll`) is therefore the verdict as it is.
- **Reported, not gated (owner):** for each scored candidate, every Test upload whose absolute objective (its scored
  windows pooled) is above 1.25 times v9's on that upload, so the owner can look at those by eye.
- Verdict per candidate: `CANDIDATE_BEATS_V9` or `CANDIDATE_DOES_NOT_BEAT_V9`.
- **Outcome (owner):**
  - only one candidate passes: it is registered as `calibrated-v10-youtube`;
  - both pass: the owner chooses between them by eye (see "Judged by eye"), and the chosen one is registered;
  - neither passes: the verdict is a fail (below).
- **The eye's reach (owner).** The owner's eye can choose only among candidates that passed the Test; it cannot
  promote one that failed or one that lost the Validation selection. Rival (i), scored on Test by the owner's decision
  even when it did not win the selection, is one of the candidates the eye may choose if it passes; "lost the
  selection" here means every row and form that was not frozen as a Test candidate.
- **On a fail**: no retuning on Test. The Test is spent (`test-opened.json` beside its manifest; `test` refuses a second
  run), v10 is not registered, and the report says why. A next attempt needs new uploads.

### What changes in `PresetStudy`'s `test` phase

Today (`Sources/HDRCalibration/PresetStudy.swift`, `test`) the phase takes one `--candidate` file (in v9's study,
`selected.json`), prepares the Test pairs once, writes the seal `test-opened.json` (`sealTest`: one `candidateFile`),
scores fixed rows named `candidate-youtube`, `candidate-youtube-player`, `candidate-youtube-skin-only`,
`candidate-youtube-player-skin-weak`, `candidate-youtube-area`, and writes one `TestReport` with one `candidateFile`,
one `candidate`, one `verdict` and per-window ratios for that candidate (`candidateOverV5ByPair`,
`candidateOverBeatByPair`, …). `requireUnopenedTest` and `sealTest` refuse a second run on the same manifest. So:

- `test` takes one or two frozen candidate files, and scores both in the same single run: Test is prepared once, sealed
  once (the seal names every candidate file) and then every candidate's rows are scored. A second run for the second
  candidate is not possible and must not be needed.
- Each candidate gets its own row IDs (the `candidate-youtube*` set, once per candidate; naming left to the builder),
  its own per-window ratios against v6 and v9, its own family summary and its own verdict.
- `TestReport` holds, per candidate: file, shape, verdict, ratios, and the list of uploads above 1.25 × v9 (absolute,
  windows pooled). The single-candidate fields are replaced or kept for older reports; left to the builder.
- The per-upload list is computed from the per-window objectives (`pairObjectives`) grouped by upload; how an
  upload's windows are pooled (for example their mean) is left to the builder.

### The report's per-upload table

One row per Test upload: upload ID, channel, content family, windows scored, the pair-quality statistic (or
"unchecked"), absolute and shape for v6, v9 and each scored candidate, each candidate's absolute over v9 (and whether it
is above 1.25, reported only), colour ΔE ITP for v9 and each candidate, and the correlated group it belongs to (see
"Risks"). Below it: the list of uploads above 1.25 × v9 per candidate, the pooled rows, the player-settings rows
(`-player`, area-aware highlights on), and the K-Choreo / fancam subsets, as in v9's report.

### Amendment (owner, 2026-11-18): Test windows whose frame read fails

In the Test phase only, a window whose frame read still fails after the retries for a transient reason is excluded
rather than fatal: an offline pixel buffer that could not be allocated or locked, or the raw frame stream ending
mid-frame or its pipe read failing (`CalibrationError.frameReadFailed`, controller ruling of the same day). This is
decided before the seal and any score, and the window is listed with its reason in `test.json`
(`frameReadExcludedPairs`) and in the progress header, so a `--resume-sealed` run with another exclusion set is refused.
Aligner rejections stay excluded as before; every other failure, including all input and validation decode failures
(colour metadata, missing track, ffprobe packet table, PTS provenance, proxy cache), still stops the phase, and the
phase stops before the seal if fewer than 15 Test uploads keep at least one scored window. The search, check and
dark-gate phases are unchanged.

## Judged by eye

The score weighs saturation but not hue or colour beyond BT.709 directly, so the owner's eye is part of the decision.

**Where and when (owner).** The eye judgement is done in HDRPlayer, with a blind A/B switch built there and Display P3
comparison sheets. HDRWindow gets the new preset only through the shared resolver (`HDRPresetResolver`) and its preset
menu (`MenuBarController`, which lists `HDRPresetResolver.supportedPresetNames`); no A/B work is done in HDRWindow.
Because both candidates are scored on Test, the A/B switch and the sheets are not on the critical path before the
Test: they are needed before the owner chooses between two passing candidates, and before v10 can become the player's
default. The eye can choose only among candidates that passed the Test. How the two frozen candidates are made
playable in HDRPlayer and renderable on the sheets before one of them is registered is left to the builder.

**Sheets (Validation only).** `scripts/render-youtube-preset-sheets.sh` already writes BASE | COMPARE | changed share
| master for Validation windows (`BASE=calibrated-v9-youtube COMPARE=calibrated-v10-youtube`). Two things must change:

- the sheet image is converted to BT.709 and written as an sRGB PNG (`Sources/HDRSample/AreaSheet.swift`, around
  lines 140 and 194), so today's sheets cannot show v10's colour gain. They must be written in Display P3 (16-bit PNG
  tagged Display P3) for this comparison. The master panel is added by `scripts/append_master_panel.py`, which must be
  checked and changed the same way;
- the window list is fixed in the script (six v2 Validation windows). For v10, pick Validation windows of the filtered
  set by a rule fixed now: the three with the largest share of skin pixels and the three with the largest share of
  master pixels outside BT.709 (both measured on the master only), at two times each.

**Blind A/B in the player.** What exists: the B, 6 and 7 keys switch between hard-wired development presets (V2/V4,
V4/V6 candidates, V4/V6.2) and print the preset name (`PlaybackController.toggleABPreset`, `toggleV6Preset`,
`toggleV62Preset`; keys in `HDRMetalView.keyDown`); the settings window's preset menu shows names. No blind comparison
of two chosen presets exists. To add:

- an option naming two presets (v9 and a Test candidate, or the two passing candidates), randomly assigned to "A" and
  "B" once per session;
- one key that switches between A and B on the same processor without printing or showing which is which;
- a key to record "A is better / B is better / same" with the timestamp and video, to a local file under `.build/`,
  revealing the assignment only when the session ends.

The owner watches Validation windows and their own YouTube links on the MacBook Air. If both candidates pass the Test,
**the owner chooses between them by eye** **(owner)**. **The owner decides whether v10 becomes the player's default**
**(owner)**; until then the default stays `calibrated-v6-youtube`.

**Eye-stage follow-up (not part of v10's score):** try a BT.2390 shoulder in the player's presentation. The player's
1–2× shoulder is harsher than BT.2390 under one assumption about how the master would be shown: if the master is shown
through BT.2390 at 2.0×, v9 through BT.2390 scores 0.0875 against 0.1000 through today's shoulder (12.5%); if the master
is shown through the player's own shoulder, there is nothing to gain (`dataset/analysis/v10-onscreen-v1.json`,
`diagnosticBT2390BothSides."H2/b"`, `q2."H2/a"`; Tune, v9 in-sample).

## Cost

GPU time per frame at 3840 × 2160 on the M2 (`HDRBenchmark`, 120 frames, median of two runs;
`docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`): v6 2.72 ms, v8 3.29 ms, v9 3.48 ms (p50).

- **Target and limit (owner)**: the target is at most +1.0 ms p50 over v9, that is 4.48 ms; up to +1.5 ms (4.98 ms)
  is accepted. Measured the same way (`HDRBenchmark --preset calibrated-v10-youtube --sdr-transfer youtube-hlg-v2`),
  with nothing else running, before Validation is read. How the forms are run under the benchmark before one is
  registered is left to the builder.
- The added work is one more table read (four knots with the tetrahedral blend), two colour-space conversions with
  three PQ encodes and three decodes, and the P3 limit.
- **Fallback (owner)** if the colour step costs more than +1.5 ms: do it in a cheaper opponent space (for example,
  linear BT.2020 luminance and two opponent differences at constant luminance, or ICtCp with a cheaper PQ
  approximation), fitted and checked the same way (constraints 1–4 on Tune) before Validation is read. No record
  measures such a space (open point). If the fallback also costs more than +1.5 ms, rival (i), which costs what v9
  costs, is what ships (if it passes the Test): the colour step is not carried into the search, and rival (i) is the
  only Test candidate.
- Presets without the new table are unaffected (function constants).

## Approaches considered

| Option | Chosen? | Why |
|---|---|---|
| Keep v9's table, only re-search tone and level | No | v9's table was fitted with the faulty pair; the refit gains 11.9% held out on Tune (`v10-table-refit-v1.json`). |
| Rival (i): new luminance, v9's kind of colour | Carried into the search; scored on Test in any case (owner) | No new colour risk. Its colour error is close to v9's (7.240 against 7.285 for the v1 recipe; `v10-joint-table-v1.json`, 31 scored). |
| Rival (ii): new luminance, one ICtCp colour scale | Carried | Cannot tint grey; −15.2% colour on Tune. But 5 uploads have a sector more than 10% worse, and it was never measured with a P3 limit. |
| Form (iii): new luminance, two ICtCp offsets, P3 | Proposed v10, if it wins the selection and passes the Test | −25.7% colour on Tune held out; but tints grey (fixed by constraint 1; dropped from the search if constraint 1 and its fallback both miss) and has 6 uploads with a category more than 10% worse (see "Risks"). |
| Offsets kept inside BT.709 | No | Gains 11.0–11.4% over rival (i) instead of 25.7% ("row7 \| c 709 clip/fit" against "row7 \| a 709cap", `v10-joint-table-v1.json`, 31 scored; this document's ratios of the recorded values). |
| Offsets limited to BT.2020 only | No | The owner's panel is P3; the extra gain beyond P3 cannot be seen there, and P3 keeps 93.8% of it. |
| Squared-error colour fit | No | Absolute error is better (5.612 → 5.376 with the P3 clip, 31 scored). |
| Huber, per-upload cap, inner ridge choice for luminance | No | Absolute error was the best of these held out (−11.4% against −8.6%, −5.4%, −0.4%; `v10-table-refit-v1.json`). |

## Not in v10

| Idea | Evidence | Decision |
|---|---|---|
| **HDR peek** (download a little of the HDR rendition and correct each video) | On top of the new table, the 12-value curve from 3 peeked moments gains 6.9% (31 sound Tune uploads, held out in time); 12 of 31 uploads gain over 5%, 7 lose; the median upload gains 4.1% (`v10-peek-on-v2-v1.json`, `luminance`, "curve n=3"). Without `Ozi4u1URmYY` the gain is 4.4% (this document's arithmetic from the record's per-upload values). On v9's table it was 9.8% (`peekOnV9Sound31`), part of which was the old table's error. | Later, as a player feature (it needs downloads at play time), decided again once v10 exists. |
| **A user slider / sub-presets** | No option with at most 2 knots or 3 sub-presets beats the static refit plus one level knob by the kill margin (`v10-knobs-v1.json`, `withoutOutliers.killLine.stricterBeyondStaticRefitPlusLevel.passing` is empty). | Not built. |
| **A preset per display headroom** | At 2.0× with the master shown through the player's own shoulder, the held-out gain is 0 (`v10-onscreen-v1.json`, `q2."H2/a"`). With the master shown through BT.2390 a lower peak scale gains 11.8% held out (`q2."H2/b"`), but that is the shoulder's difference, which the BT.2390 follow-up addresses directly. | Not built. |
| **Clipped-light reconstruction** | Best held-out model 0.08797 against v9's 0.08908, −1.25%, short of the 3% line (`v10-clipped-lights-v1.json`, `kill`). | Not built. |
| **Bagging the table** | +1.0% (worse) held out (`v10-table-refit-v1.json`, row 4). | Not built. |
| **A learned model (for example a U-Net)** | Earlier Tune spikes found the remaining error is mostly per-video grading rather than spatial, and not predictable from the SDR picture (`dataset/analysis/spatial-ceiling-v1.json`, `dataset/analysis/scene-adaptive-ceiling-v1.json`). | Not built. |

## Risks and limits

- **Coarse evidence.** Every v10 spike used 256 × 144 frames (one pixel covers 15 × 15 at 4K) and 9 frames per upload.
  Small saturated LEDs are averaged toward neutral, so out-of-gamut shares are a lower bound (`v10_colour.py`
  docstring). The search, Validation and Test do not use the full-resolution windows either: `PresetStudy` prepares
  pairs through `V2PreparedRepository`, which builds a `V6PreparationConfiguration` without setting `proxyWidth`, so
  the default of 320 applies (`Sources/HDRCalibration/PreparedEvaluationPlan.swift`, line 39; `V2Runner.swift`;
  `FrameReader.read(…, proxyWidth:)` in `Evaluation.swift`). Every window is scored on proxies about 320 px wide,
  close to the spikes' 256 × 144. Small saturated lights are therefore averaged toward neutral in the yardsticks as
  well, including the new colour yardstick and the 8% colour margin of the selection. Changing the proxy width is not
  part of v10.
- **Selection bias in the spikes.** Row 7 was picked as the best of five recipes after seeing every upload's held-out
  score (`v10_table_refit.py` docstring), and form (iii) is the best Display-P3-limited row of the joint study's 30
  (the BT.2020-limited "row7 \| c L1 2020" scores lower, 5.305, but cannot be shown on the owner's panel). The
  Validation search and the Test exist to correct this.
- **One faulty example.** The pair-quality rule was built from a single faulty pair; its statistics were not blind to
  it (`v10_pair_qa.py` docstring). Nothing can be said about how often it misses a faulty pair or rejects a sound one.
  The threshold was set on frames spread over 10–90% of each upload, and is applied here to frames inside the
  windows. An upload with too few usable frames is kept as "unchecked", so a faulty pair among them would not be
  removed.
- **In-sample v9 numbers.** v9's Tune numbers (0.0891, or 0.0774 without the faulty pair; `inSampleV9`) are in-sample
  and are never compared with held-out rows.
- **Colour safety on Tune** (held out, form iii, "row7 \| c L1 P3 clip", `v10-joint-table-v1.json`, `sectors`,
  31 scored). Six uploads have a category whose colour error is more than 10% worse than today's table:
  `1XBSMop4F4E` (greens ×1.131), `pxMhfO-0VXk` (cyans ×1.331), `Ozi4u1URmYY` (blues ×1.242, neutral ×1.143),
  `fPWoqFuf6OI` (neutral ×1.195), `5nlao6CYwNg` (skin ×1.304), `9AUdaAiXoXA` (grey input ×1.666). Over the six hue
  sectors plus neutral alone it is four uploads. Per pixel against today's table, skin pixels move by 3.25 ΔE ITP of
  colour at the median and 18.25 at the 95th percentile (`changeVsBaseline`). Skin and these sectors are what the eye
  test and the sheets must look at.
- **Hue gate.** The Validation hue-p95 regression gate (anchored on v6) could reject colour forms for moving hue toward
  the master; if it does, the report says so. The gate is not changed.
- **Correlated Test uploads** (`selection.json`, `fetch-record.json`): channel Mintt has 4 uploads, three of them
  BABYMONSTER solos from one Kuala Lumpur concert (`jpBDnGDWkOM`, `V41Oi1MXQQ0`, `TOgyt-t6opM`) plus IVE in Kuala
  Lumpur (`FtB55uqyfw0`); kimbilly has 2 from one festival day (`stq9Rnfrdag`, `bdJbJBopu_U`); "Blackpink in the front
  row" has 2 from one JENNIE show (`QlwjuQ41qVQ`, `pw-4je6tgDc`). IVE appears 3 times. The effective number of
  independent stages is smaller than the upload count; the report groups them.
- **Shared songs and channel.** Several Test songs also appear in Tune/Validation as different performances, and KBS
  Kpop is a Tune channel (`selection.json`, `unsure`).
- **Borderline content.** `-HvzaCiclZs` is a rehearsal and `MJK3HlVkmU8` a fansign in a small hall (`selection.json`).
- **Two v9 report figures disagree with the records.** The v9 report and the preset's doc comment say Validation had
  "32 windows"; `results/youtube-lut-v1/check.json` and `v10-pair-qa-v1.json` show 82 windows of 29 uploads. This
  design uses 82.
- **Display assumption.** "On screen" in the yardsticks still assumes HLG reference white at SDR white.

## Decided by the owner (2026-11-16)

The owner's answers to the questions this design had left open. They are applied throughout the document.

1. **No per-upload pass condition on Test.** The clause "no upload worse than 1.25 × v9" is reported only. The Test
   verdict rests on the pooled yardsticks alone. Reason: per-video grading differences make one or two outliers a
   property of this data; under such a clause v9 itself would have failed against v8 (`SESxme6qeyg` at 1.67–1.90×).
   The report still lists, for each scored candidate, every upload (its windows pooled) above 1.25 × v9, so the owner
   can look at those by eye.
2. **Two candidates on Test.** The one-shot Test scores the form that wins the Validation selection and rival (i) at
   its own best row; if rival (i) wins the selection, only it is scored. Both are frozen in the selection record
   before the Test is read, and each is judged separately by the same criterion (below v9 and below v6 on both
   yardsticks, pooled over all Test windows). If only one passes, it is registered as `calibrated-v10-youtube`; if
   both pass, the owner chooses between them by eye; if neither passes, the verdict is a fail, nothing is retuned and
   the Test set is spent. The owner's eye can choose only among candidates that passed the Test; it cannot promote one
   that failed or that lost the Validation selection (rival (i), being a Test candidate, may be chosen if it passes).
   (Not named by this decision: the case where no rival (i) row
   qualifies in step 1 of the selection rule while another form's row does. The designer settled it: only the
   selected row is scored; see "Selection rule on Validation".)
3. **Eye judgement in HDRPlayer.** A blind A/B switch is built in HDRPlayer, and Display P3 comparison sheets are
   built. HDRWindow gets the new preset through the shared resolver and its preset menu, with no A/B work there. The
   A/B switch and the sheets are not on the critical path before the Test; they are needed before the owner chooses
   and before v10 can become the player default.
4. **Cost and spares.** The target is at most +1.0 ms over v9 at 3840 × 2160 on the M2; up to +1.5 ms is accepted;
   beyond that the cheaper fallback is tried, and if that also exceeds +1.5 ms, rival (i) is what ships. If the
   pair-quality rule leaves fewer than 15 Test uploads, spares from `dataset/acquisition/youtube-v10/selection.json`
   are fetched in the listed order, after a fresh approval from the owner for that download.

## Designer's calls (2026-11-16)

Calls on the reviewer's questions that were not the owner's. They are marked **(designer)** where they apply.

1. **Grey stays grey misses.** If constraint 1 and its fallback both miss their acceptance number, form (iii) is
   dropped from the search; forms (i) and (ii) continue; the result is reported to the owner; the study does not
   pause. Form (ii) does not leave the grey axis by construction.
2. **Unchecked uploads and window choice in the pair-quality rule.** An upload with too few usable frames is marked
   "unchecked", kept and listed; it does not stop the Tune acceptance step. On Tune and Validation the check skips
   windows the aligner rejected and uses the aligner's measured offsets; on the new Test it uses the manifest offsets.
3. **Tune acceptance on window frames.** The check needs a new decode on Tune as well as on Validation. Acceptance is
   twofold: the recorded rule flags only `Qqzzn4q-MXg` on the cached frames, and the window-frame implementation must
   flag that upload and no other on Tune; if it flags another, the work stops and is reported.
4. **The 0.0015 objective margin** of the selection rule (see "Why these margins").
5. **No eligible rival (i) row.** If no rival (i) row passes the gates while another form's row does, only the
   selected row is frozen and scored on Test (see "Selection rule on Validation", step 5).

## Working constraints (from the owner)

- 8 GB machine: one heavy process at a time (one `preset-study`, or one `swift test`, or one Python fit; never two).
- Every swift build or test:
  `CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache swift <build|test> --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`,
  with `TMPDIR=$PWD/.build/tmp/`.
- Run scripts set `HDR_PROXY_CACHE_DIR=$PWD/.build/proxy-cache`.
- Nothing written or installed outside the repository.
- Search with `rg`, never `grep`.
- **About 4.5 GB of free disk** (as stated when 17 Test uploads were fetched; not re-measured for this
  revision). The Test sections already take 3.41 GB (18 uploads, `fetch-record.json`); spares, if
  fetched, add to that. Check `df` before every long run; the proxy cache and result JSON grow during the search.
- Result JSON over 5 MB is not committed uncompressed (`.json.xz`).
- No commits unless the owner asks.
- **Checkpoint with the owner before the Test is read**, with: the pair-quality results for every split (including
  any "unchecked" uploads), the constraint checks, the cost, the search summary, and the frozen Test candidates (the
  selected row and, if different, rival (i)'s best row) with their Validation numbers against v6 and v9. The sheets
  are not needed at this checkpoint (owner).

## Tests (written first)

- The pair-quality statistic reproduces `v10-pair-qa-v1.json` on the cached Tune frames (faulty −11.52, sound worst
  1.74), applies the 500-pixel fallback, and marks an upload with fewer than 3 usable frame pairs "unchecked" (kept,
  not rejected). Window frames skip aligner-rejected windows and use the aligner's offsets on Tune and Validation, and
  use every listed window with the manifest offsets on Test.
- The grey ramp through the full pipeline adds under 0.01 ΔE ITP for every v2 form; v9's output is bit-for-bit
  unchanged.
- The P3 limit leaves in-P3 colours unchanged, removes negative P3 channels at constant luminance, and matches
  `v10_joint_table.limit` to 1e-5.
- GPU and CPU agree for each v2 form at the knots, mid-cells and the brightest codes.
- Near-white and rays-from-black checks on the emitted table.
- `PresetStudy`: the new `--trim-table` names; the per-table restoring factor; the colour yardstick on a synthetic
  pair; a candidate that beats v9 and v6 pooled but has one upload at 1.3× v9 passes, and that upload is listed in the
  report; `search` freezes rival (i)'s best row beside the selected row, and only one shape when rival (i) wins;
  `test` scores two candidates in one run, seals once (naming both files), gives each its own rows and verdict, and
  refuses a second run; the dark gate refuses a manifest hash mismatch, as today.
- Preset resolution of `calibrated-v10-youtube` under each decode (itself under `youtube-hlg-v2`, v6 under
  `youtube-hlg`, v5 otherwise) and the SDR fallback dropping level and trim, as for v9.

## What is left to the builder

- The exact Swift and Metal names, the enum cases, the function-constant layout, and whether the colour table is read
  once or twice per pixel.
- Where the colour yardstick lives in `V2Metrics` and how it is stored per window.
- The scripts (`scripts/youtube-lut-v2-search.sh`, `scripts/youtube-v10-test.sh`, a pair-quality script under
  `dataset/acquisition/` or `dataset/analysis/`), modelled on v9's.
- Confirming in a unit test that the shader's decoded light for `youtube-hlg-v2` uses the same units as
  `fit_youtube_trim.decode_v2` (relative to the HLG peak), which the luminance table assumes.
- Every consumer of `linearizeSignal` (scene statistics, area masks, diagnostics): confirm none is affected by moving
  the colour step after the curve.
- **Disk**: measure the temporary caches under `.build/tmp/` left by today's spikes (for example
  `.build/tmp/v10-peek-qa/`) and ask the owner before deleting anything. `.build/tmp/youtube-trim-fit/` is needed by
  the fits and must stay.
- How the pair-quality check obtains the aligner's measured offsets for Tune and Validation windows (they are not in
  `results/youtube-lut-v1/search.json`, which records only `excludedPairs`).
- The file name of rival (i)'s frozen shape beside `selected.json`, the layout of the two-candidate `TestReport`, and
  the per-candidate row IDs.
- How an upload's windows are pooled for the 1.25 × v9 list.
- Whether the `check` phase (fixed rows on Tune/Validation, one `--candidate` today) is run once per frozen candidate.
- How the frozen candidates are run under `HDRBenchmark`, played in HDRPlayer's A/B switch and rendered on the sheets
  before one of them is registered.
- How many spares are requested at once, if spares are needed; the Test manifest is then rebuilt with
  `build_manifest.py` before the search.

## Outputs

`dataset/analysis/youtube-hlg-lut-v2.json` and its fit and check records; the pair-quality record for all splits
(with "unchecked" uploads listed); `data_video/youtube-4k-v10/manifest.json`; `results/youtube-lut-v2/`
(`dark-metric-validation.json`, `dark-gate.json`, `search.json`, `check.json`, `selected.json` and rival (i)'s frozen
shape when it is a second candidate, `test.json` with a verdict per candidate); `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`.

