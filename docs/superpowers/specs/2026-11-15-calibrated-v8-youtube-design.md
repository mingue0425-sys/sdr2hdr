# calibrated-v8-youtube: the tone trim through a master-referenced dark gate (design, 2026-11-15)

## Goal

A preset for SDR that YouTube derived from an HLG upload, played with the
`youtube-hlg-v2` decode, that beats both `calibrated-v6-youtube` and
`calibrated-v7-youtube` on a new one-shot Test set, on both yardsticks.

## Why this is expected to work (Tune/Validation evidence only)

- v7 beats v6 by about 5% on Test, almost all from the chroma trim; its tone
  trim is 0.044 (`docs/YOUTUBE_4K_V7_PRESET_REPORT.md`).
- `seed_21` (v6's seven curve values, tone trim 0.75, chroma trim 1, level
  ×1.1; registered as `experimental-youtube-tone-trim`) scores −16% absolute and
  −19% shape against v6 on Validation (v7: about −8%). Against the master it is
  better in every luminance band (Tune p0–p1 0.086 → 0.059, p1–p10 0.132 →
  0.083, p10–p50 0.124 → 0.104, p50–p90 0.090 → 0.082).
- It was rejected by one Tune gate, black crush: 0.0234% (v6) → 0.0309%, with a
  tolerance of 0.0001 percentage points.
- The user compared it with v6 on their display (2026-11-15) and finds it looks
  better.

## Why the dark gate changes

None of the three stored dark numbers measures dark detail against the master
(`Sources/HDRCalibration/V2Metrics.swift`):

| metric | what it counts | why it cannot gate the tone trim |
|---|---|---|
| `blackCrushRatio` | among samples at or below the master's p10, those with master > 1 nit and ours < min(0.5, 0.25 × master) | the master is 0.70–0.92 log2 darker than the decode for code luma 0.005–0.083, so any move towards it raises the count; zero tolerance against v6 rejects the correction itself |
| `structureError` | 1 − correlation(SDR source luma, our output) | never reads the master; any tone change raises it |
| `nearBlackContrastLoss` | 1 − (our p10 − p1) / max(master p10 − p1, 1 nit), in linear nits | rewards brightness: at fixed tone trim it falls as the level rises while the p0–p1 and p1–p10 errors against the master rise (seed table, `results/youtube-4k-v2/search.json`) |

This change is made after seeing `seed_21`'s numbers. The new gate is defined
and validated on v6, the plain decode and synthetic degradations, before any
candidate is scored on it; the Test set checks the score, and safety
additionally rests on sheets and the user's eyes.

## The new dark gate

1. **Dark tone slope loss** (new metric, `darkSlopeLoss`, per scene):
   - samples: paired samples whose master luminance lies between the scene's
     master p1 and p10 (the scene percentiles the metric code already computes);
   - split them at the master's median within that band into a lower and an
     upper half;
   - slope = (median log2 ours, upper − median log2 ours, lower) /
     (median log2 master, upper − median log2 master, lower), with nits floored
     at 0.01;
   - loss = |1 − slope|, two-sided: a flattened or crushed dark end (slope
     below 1) and an over-darkened, stretched one (slope above 1) both count.
     The scene is skipped (no value) when it has fewer
     than 64 band samples or the master's denominator is below 0.25 log2 (no
     measurable dark detail).
   - Why medians of halves and not a spread: samples are chosen by a narrow
     master band, so pairing scatter (0.16 rms) inflates our spread but not the
     master's, and a spread ratio would sit at the clamp. A global gain leaves the
     slope unchanged; darkening the bottom more than the top raises it; crushing
     or flattening the dark end lowers it. The tone trim's risk is
     over-darkening, so the loss must be two-sided: with a one-sided loss no grid
     candidate could ever fail it.
   - Per-window values are kept in `PresetStudy.Row` (`pairDarkMetrics`: dark
     slope loss and black crush per window), for the backstop and the
     validation below.
2. **The metric is validated before it is used, on no candidate.** On Tune, for
   v6 and the plain decode at reference white, with the signed slope stored
   beside the loss:
   - the metric has a value (the scene is not skipped) in at least 70% of Tune
     windows;
   - clipping v6's output from below at its own band median (applied to the
     band samples) lowers v6's pooled signed slope by at least a quarter.
   Flattening and stretching scale the slope by exactly 0.5 and 2, so they are
   checked in unit tests, not on data: with a two-sided loss, their effect on
   the loss depends on which side of 1 v6's slope lies.
   If either check fails, the study stops and reports; the metric is not tuned
   and retried on candidates. v6's pooled signed slope is reported before the
   search: at or above 1, the tone trim (which steepens the dark end) could
   only fail the gate, and the user is told so before the search runs.
3. **Gate** (Tune and Validation, each split against v6 on that split, the
   form the Validation regressions already use in `V4SafetyThresholds`):
   candidate ≤ v6 × 1.05 + 0.005. v6's per-split values are written to
   `results/youtube-4k-v3/dark-gate.json` with the manifest hash before
   `search` runs; `search` refuses without it.
4. **Black crush.** The table above shows it is biased against the correction,
   and a tolerance does not remove a bias. It is reported, not gated against
   v6. A candidate-independent backstop stays: no scored window may raise the
   existing absolute flag (`BLACK_CRUSH`, crush ratio above 5%).
5. Every other v7 gate is kept unchanged: clipping, shadow error (already
   measured against the master), shadow lift, flicker, catastrophic per-window
   regression, the Validation highlight/midtone/hue regressions.
6. Reported, not gated: `blackCrushRatio`, `nearBlackContrastLoss`,
   `structureError`, and the preregistered `seed_21` row under the new gate.
7. **No second revision.** Whatever this gate rejects, it is not changed again
   in this study.

## Ceiling check (before the search; reported, does not change v8's scope)

Python, Tune only, the frames already cached by the trim fit
(`.build/tmp/youtube-trim-fit/`, 26 uploads × 9 frames; no new decode). Mean
|log2| luminance and chroma error against the HDR rendition, code luma > 0.03:

- decode only; decode + trim v1 at full strength (the fit's own numbers);
- in-sample 33 × 9 grid fitted on all of Tune (an upper bound for any static
  operator of this form);
- the same grid fitted per upload;
- trim v1 plus one gain per upload (the room an adaptive level could take).

If the per-upload gain row removes more than a quarter of the remaining error,
an adaptive level is recorded as the next lead. It is not part of v8.

## Data (`data_video/youtube-4k-v3/manifest.json`)

- **Tune:** the youtube-4k-v2 Tune, plus `zWpnFNYlggE` (an open-content-v2 Tune
  ID; v7's rule put such IDs in Tune) and Zoe Getaway's 5 (`Ozi4u1URmYY`,
  `7QXvVPpMtAU`, `QIVkHVAEoXA`, `j99uPnmEtXo`, `5nlao6CYwNg`). Zoe Getaway is a
  Tune uploader, and three of these are the xikers TRICKY HOUSE PARIS 240210
  event and one the iKON PARIS 230701 event, both already in Tune; in
  Validation they would make the split that picks the tone strength partly
  in-sample. The trim grids stay as fitted.
- **Validation:** the youtube-4k-v2 Validation plus `d7s-2eLvT8Q` (an
  open-content-v2 Validation ID).
- **v7's spent Test (13 uploads)** stays out of every split, so its uploaders
  (GREATDESTINATION, Jumeng) remain unseen in Tune and Validation.
- **Test: 18 uploads** from `HDR_SDR_pairs_4K_8` and `_9`:
  - KBS 11: `bMVOt5m4o8Y`, `fZlFWII-JIg`, `uK_UAHweMKM`, `wcPo6Soc_CU`,
    `xQqRuXfHSi4` (folder 9 copy), `4Oxzk7ZGIgg`, `4_pO7cFrjIU`, `JGWnkgYp6i8`,
    `MyFPgkab6f4`, `RG1TR2GGNhw`, `VxcR-tQeMYE`;
  - GREATDESTINATION 5: `71gQnCBeHmo`, `J-5ql1VkYz4`, `d5ulLm1dv-Q`,
    `DWXnLOQXnwo`, `qCT6jd4VOrc`;
  - ITZYMIDZY 1: `8PPWgz6NE2A`;
  - KBS WORLD TV 1: `pEFzfapXrsY` (titled "Dolby Vision"; its VP9 rendition is
    HLG).
- **Transfer.** yt-dlp labels every upload "HDR10", so a header-only ffprobe of
  the HDR rendition of all 25 new uploads was run (2026-11-15): every one is
  `arib-std-b67` (HLG), BT.2020. The result is hardcoded in the cutter.
- **Content family** follows v2: uploads by `KBS Kpop` or `KBS WORLD TV` are
  K-Choreo (KBS broadcast stages), the rest "YouTube HLG fancam".
- **Checked from metadata only (2026-11-15):**
  - every part set above sums to the info JSON's format size;
  - `OU56KwZcua4` and folder 8's `xQqRuXfHSi4` have no info JSON and are left
    out;
  - titles of the Test uploads were matched against both 4K manifests and
    open-content v2 by song and by event: no match with Tune or Validation.
    Two GREATDESTINATION uploads share an event (New York 2025-07-27) with v7's
    spent Test, which is in no split.
- **No halves.** All of Test is read once. The expected Test margin over v7 is
  about half the Validation margin (v7 shrank from −7.8% on Validation to
  −4.8% on Test; `seed_21` is −9.3% against v7 on Validation), and half of 18
  uploads cannot confirm a margin of about 4–5%.
- Windows: `cut_windows.py` for v3 (three 10 s windows per upload, the same
  alignment policy). Only ffprobe and stream copy touch Test uploads before the
  candidate is frozen.

## Search (Tune/Validation)

- Fixed: v6's seven curve values, chroma trim 1 (it lowers the absolute
  objective by about 0.003 at every tone and level and leaves the dark numbers
  unchanged).
- Grid: tone trim 0.25 to 1 in steps of 0.05 (16) × output level v6 × 1.000 to
  × 1.300 in steps of 0.025 (13) = 208 candidates. Mastering headroom follows
  the curve maximum, as in v6 and v7.
- Preregistered extra rows: `seed_21`, v7.
- Tune: gates above (safety anchored on v6), shape below v7.
- Validation: the best two Tune-passing candidates per tone value (at most 32).
  Not the overall top 8: Tune is in-sample for the grids and that optimism grows
  with tone strength (`seed_21`: −21% on Tune, −16% on Validation), so a
  Tune top 8 would be eight neighbours at high tone. Both objectives below v7's
  and all Validation gates; the lowest Validation absolute is frozen.

## Test (one shot)

- Criterion (`PresetStudy.successCriterion`): pooled over all Test windows,
  below v6 and below v7 on both yardsticks. Verdict `CANDIDATE_BEATS_V7` or
  `CANDIDATE_DOES_NOT_BEAT_V7`.
- Reported: K-Choreo / fancam subsets, per-window ratios, the player's defaults
  (area-aware highlights on, skin protection off), the dark numbers.
- `test` refuses a second run (`test-opened.json` beside the manifest).

## Product

- If the verdict is `CANDIDATE_BEATS_V7`, register `calibrated-v8-youtube`
  (same decode rules as v7: itself under `youtube-hlg-v2`, v6 under
  `youtube-hlg`, v5 under any other decode). Whether it becomes the player's
  default is the user's decision after the result and the sheets.
- Cost: the same kernel as v7 (+0.59 ms at 3840 × 2160, +0.25 ms at 2560 ×
  1440). The user accepted the 4K overrun (2026-11-15).
- Sheets: `scripts/render-youtube-preset-sheets.sh` with v7 | v8 | master.

## Out of scope

Refitting the trim grids, a hue axis, per-scene or adaptive level, local
operators, a display-referred metric for the 2.0× squeeze (sheets and the
user's eye cover it), speeding up the trim kernel.

## Tests (written first)

- `darkSlopeLoss`: zero for a global gain; positive (two-sided) when the dark
  band is flattened, clipped or over-darkened (log range halved, clamped,
  doubled); no value below 64 samples or a master denominator below 0.25 log2.
- `pairDarkMetrics` holds one dark slope loss and one black crush per window.
- The `BLACK_CRUSH` backstop rejects a candidate with one window above 5%.
- `search` refuses without `dark-gate.json` or with a different manifest hash.
- The grid has 208 shapes with chroma trim 1 and v6's curve values.
- Preset resolution for `calibrated-v8-youtube` under each decode.

## Outputs

`results/youtube-4k-v3/` (`dark-metric-validation.json`, `dark-gate.json`, `search.json`, `check.json`,
`test.json`), `docs/YOUTUBE_4K_V8_PRESET_REPORT.md`,
`dataset/analysis/ceiling_check.py` and its output.
