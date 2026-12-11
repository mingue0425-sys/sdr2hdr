# Deblock reference: synthetic results and pick

**Pick: V-128, range 1 code, clamp 1 code, strength 1** (`sdrDeblockMaxLevel` 128, the design defaults).
V-64 is a near tie: the same flat residual to within 0.001 code and less added flicker on the shallow sky
(+0.65% against +1.46%). The real sky clips (plan Task 6) should decide between the two; the draft does both.

Source: `python3 -I tools/deblock-reference/compare.py`, 12 frames of 1280x720 per scene, drift 0.03 code/frame.
Metrics are on stored luma in 8-bit codes (the Mac's `scripts/deblock_metrics.py` measures the same in PQ).
"sunset" has one code per 75 px (the median plateau on the sunset sheet), "shallow" one code per 220 px.

| Setting (range 1) | Scene | Flat residual | Grid steps (on-grid share) | Texture | Temporal | Max added step | Error vs truth | 2-code edge kept |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| off | sunset | 0.2786 | 15.4% | 0 | 0 | 0 | 0.265 | 1.00 |
| V-block s1 c1 | sunset | 0.1667 | 0.08% | -0.17% | +3.8% | **0.379** | 0.161 | 1.00 |
| V-64 s1 c1 | sunset | 0.1535 | 0.08% | -0.17% | +2.4% | 0.125 | 0.147 | 1.00 |
| V-128 s1 c1 | sunset | 0.1535 | 0.08% | -0.17% | +2.4% | 0.125 | 0.147 | 1.00 |
| off | shallow | 0.1761 | 5.2% | 0 | 0 | 0 | 0.250 | 1.00 |
| V-block s1 c1 | shallow | 0.1192 | 0.03% | -0.06% | +2.6% | **0.438** | 0.211 | 1.00 |
| V-64 s1 c1 | shallow | 0.1066 | 0.03% | -0.06% | +0.65% | 0.125 | 0.178 | 1.00 |
| V-128 s1 c1 | shallow | 0.1066 | 0.03% | -0.06% | +1.46% | 0.125 | 0.178 | 1.00 |

Limits from the design: texture within 1% of off, temporal at most +5%, no added step above 0.25 code. The full
table, with strength 0.5, clamp 0.5 and range 2, is in `results.json`.

## What the numbers say

- **Flat residual falls 45% (sunset) and 39% (shallow)** with V-64/V-128 at strength 1; one-code steps on the grid
  go from 15% of grid-line pairs to 0.08%. The error against the true gradient falls 45% and 29%.
- **V-block fails the seam rule** (0.38 and 0.44 code): its cap switches per pixel where the block estimate changes.
- **V-64 and V-128 come out the same here** because, with range 1, a 128-px quad spans 256 px and holds more than
  one code of slope on these skies, so level 128 is rarely usable; it acts only on the shallow sky, and there it adds
  flicker (+1.46%) without lowering the residual. Real skies flatter than one code per 220 px would favour V-128.
- **Range 2 fails**: it softens real 2-code edges (kept 0.21...0.88 of their height) and is not needed for the gain.
- **Strength 0.5** halves the gain and leaves one-code steps above the half-code grid threshold, so it is no
  intermediate setting worth keeping. Clamp 0.5 against 1 changes the residual by < 0.002 code.
- **Strength 0 is bit-identical** (tested).

## For the Mac build (things the reference found)

1. **Plan Task 3 staircase test.** With range 1 the 4-codes-over-256-rows fixture reaches 0.59x the input error, not
   the plan's < 0.5x: steps 64 px apart make every quad above level 32 span two codes. Max step 0.125, monotonic,
   as the plan wants. And "level 0 error > level 128 error" does not hold on that fixture (both use level 32).
   Either relax those two asserts or use a shallower fixture (one code per 128 px or more).
2. **Grain.** A +-0.5-code dither (0/1 codes inside flat cells) is smoothed: its local residual falls from 0.40 to
   0.16 (sunset) and from 0.42 to 0.04 (shallow). The design's texture metric does not see this, because such areas
   are inside the flat mask. Worth a look on grainy film content in Task 6.
3. **Grid-step ratio** is undefined on clean synthetic frames (no off-grid steps: x/0). The on-grid share is used
   above; real frames have off-grid noise, so the ratio works there.
4. **Seams and borders** (see README): continuous blending passes the 0.25-code rule everywhere tested; the frame
   border quads above level 8 are left out.
5. **Cost.** In a flat sky interior the top-down loop stops at the first level (8 atlas/corner reads). Worst case,
   at the edges of flat areas with V-128: 5 levels x 8 reads. The corner pass is on a grid 1/64 of the frame or less.

## Checks run here (Linux, no Mac toolchain)

- `test_deblock_reference.py`: 12 tests pass (pyramid stats, partial cells, strength 0 identical, staircase,
  real edges untouched, texture untouched, odd size 202x138, seam rule on the synthetic sky, metrics).
- `draft/cpu-check/check_draft.py`: the Metal draft, run on the CPU through a C++ stand-in with bounds checks on every
  texture access, matches the reference within 2e-5 code for all three variants on the staircase, an odd 202x138
  frame and both 1280x720 scenes.
- The Swift draft's whole declarations pass a tree-sitter Swift syntax check. Neither draft has been compiled.
