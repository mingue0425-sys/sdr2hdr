# Deblock reference: synthetic results and pick

**Pick (round 2): V-128, gradient gate, range 1 code, clamp 1 code, strength 1, grain guard off.** The gradient gate
is the one change that brings the plan's staircase test under 0.5x (0.41x; the design's gate stops at 0.59x). The
grain guard is in the reference and the draft as a switch; it is off by default because it adds flicker on grainy
frames (see "Round 2" below). V-64 stays a near tie. Real clips (plan Task 6) should confirm both choices.

Round 1 pick, kept for the record: V-128 with the design's union gate. The table below is round 1.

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

1. **Plan Task 3 staircase test.** With the design's union gate and range 1, the 4-codes-over-256-rows fixture
   reaches 0.59x the input error, not the plan's < 0.5x: steps 64 px apart make every quad above level 32 span two
   codes. The gradient gate (round 2) reaches 0.41x with the same max step (0.125) and stays monotonic, so with it
   the plan's assert holds as written. "Level 0 error > level 128 error" still does not hold on that fixture.
2. **Grain.** See round 2: the guard and what it costs.
3. **Grid-step ratio** is undefined on clean synthetic frames (no off-grid steps: x/0). The on-grid share is used
   above; real frames have off-grid noise, so the ratio works there.
4. **Seams and borders** (see README): continuous blending passes the 0.25-code rule everywhere tested; the frame
   border quads above level 8 are left out.
5. **Cost.** In a flat sky interior the top-down loop stops at the first level (8 atlas/corner reads). Worst case,
   at the edges of flat areas with V-128: 5 levels x 8 reads. The corner pass is on a grid 1/64 of the frame or less.

## Checks run here (Linux, no Mac toolchain)

- `test_deblock_reference.py`: 17 tests pass (pyramid stats, partial cells, strength 0 identical, staircase,
  real edges untouched, texture untouched, odd size 202x138, seam rule on the synthetic sky, metrics; round 2 adds
  gradient gate < 0.5x on the staircase, 2-code edges at x = 29/30/32 untouched by every gate, guard leaves the
  staircase result unchanged, guard keeps isolated dots, guard adds no step on the clean sky).
- `draft/cpu-check/check_draft.py`: the Metal draft, run on the CPU through a C++ stand-in with bounds checks on every
  texture access, matches the reference within 2e-5 code for all three variants x union/gradient gate x guard on/off
  on the staircase, an odd 202x138 frame, both 1280x720 scenes and a faint-grain 1280x720 frame.
- The Swift draft's whole declarations pass a tree-sitter Swift syntax check. Neither draft has been compiled.

## Round 2: grain guard and the 0.5x staircase

Source: `python3 -I tools/deblock-reference/grain_study.py`, 8 frames of 1280x720 per scene, all at strength 1,
range 1, clamp 1; numbers in `grain_results.json`. Grain is Gaussian noise added before rounding, new every frame,
std 0.2 code ("faint") or 0.35. Sky = outside the texture, edge and grain-patch regions, with a 33-px margin.
Banding = mean |9x9 box of output - 9x9 box of the grain-free truth|; grid = share of grid-line pairs that step by
more than half a code after a 17-px mean along the line; grain kept = high-pass std of output / source (over the sky
for grainy scenes, over the grain patch for clean ones). V-64 and V-128 differ only on the shallow scenes.

| Scene | Setting (V-128) | Banding | Grid | Grain kept | Temporal | Max added step |
| --- | --- | --- | --- | --- | --- | --- |
| sunset | off | 0.2265 | 15.2% | 1.000 | 0 | 0 |
| sunset | union | 0.1400 | 0.00% | 0.400 | +2.85% | 0.125 |
| sunset | union + guard | 0.1400 | 0.00% | 0.644 | +2.85% | 0.125 |
| sunset | gradient | **0.1124** | 0.00% | 0.304 | +3.95% | 0.125 |
| sunset | gradient + guard | 0.1124 | 0.00% | 0.633 | +3.95% | 0.125 |
| shallow | off | 0.2343 | 5.07% | 1.000 | 0 | 0 |
| shallow | union | 0.1749 | 0.00% | 0.099 | +1.68% | 0.125 |
| shallow | gradient | **0.1700** | 0.00% | 0.040 | +2.02% | 0.125 |
| shallow | gradient + guard | 0.1700 | 0.00% | 0.592 | +2.02% | 0.125 |
| sunset + faint grain | off | 0.2252 | 15.2% | 1.000 | 0 | 0 |
| sunset + faint grain | union | 0.2247 | 14.8% | 0.962 | +2.55% | 0.163 |
| sunset + faint grain | union + guard | 0.2245 | 14.8% | 0.978 | +4.78% | **1.045** |
| sunset + faint grain | gradient | 0.2238 | 13.7% | 0.879 | +4.90% | 0.159 |
| sunset + faint grain | gradient + guard | 0.2234 | 13.7% | 0.953 | **+15.6%** | **1.068** |
| sunset + grain 0.35 | every union/gradient setting | 0.2265 | 15.2% | 1.000 | 0 | 0.065 |
| shallow + faint grain | gradient | 0.2322 | 4.58% | 0.838 | -3.48% | 0.145 |
| shallow + faint grain | gradient + guard | 0.2318 | 4.59% | 0.968 | **+9.08%** | **1.049** |

V-64 on the shallow scene: union 0.1752 / +1.11%, gradient 0.1737 / +1.24%. Full table with V-64 and the robust
gate in `grain_results.json`.

**What the grain study found**

- **Under real grain the filter mostly switches itself off.** Grain of std 0.2 code already makes most 8x8 cells span
  two codes, so the min/max gate (union or gradient) rejects them: banding barely moves (0.2252 -> 0.2238) and grain
  is kept (0.88...0.96). At std 0.35 nothing is touched at all. So the grain loss of round 1 is limited to faint
  0/1-code dither in clean flat cells; heavy film grain is safe but its banding is not fixed either.
- **The guard** (`keep_grain`): a pixel with at most one eight-neighbour of its own code and at least five sharing
  one other code (centre +- 1) is a grain dot, and its offset is added back on top of the deblocked value. On clean
  skies it recovers dither (sunset 0.30 -> 0.63, shallow 0.04 -> 0.59) at no cost in banding, flicker or seams
  (max added step 0.125). On grainy frames it costs: per-frame grain makes the dots move, so flicker rises (+15.6%
  and +9.1% with the gradient gate, over the 5% limit; +4.8% with the union gate), and a cluster of three dots keeps
  its two ends but smooths its middle, a one-code difference between equal source codes (max added step ~1.05).
  That is inside grain, where it reads as grain, but it breaks the letter of the 0.25-code rule.
  A first try that added back the offset from the 8x8 cell mean made cell-sized steps of 0.93 code in per-pixel-coded
  gradients and was dropped.
- **A "robust" gate** (group std <= 0.5 code instead of min/max) was tried to let the filter act through grain. It
  lowers grainy banding (0.2055) but erases dither on clean frames (grain kept 0.004) and flickers +29% with faint
  grain. Kept in the reference for comparison, not in the draft.
- **Guard default: off.** Turn it on only if the Mac's real grainy clips show lost texture with it off and no flicker
  with it on; with the union gate it stays inside the temporal limit.

**The 0.5x staircase test**

- The design's union gate cannot reach it: 0.594x. Range 2 would, but it softens real 2-code edges (round 1).
- The **gradient gate** reaches **0.411x** (V-64 and V-128), max step 0.125, monotonic. A quad is usable when each of
  its four groups spans at most `range` codes and neighbouring group means differ by at most `range`. A steady slope
  of several codes per quad passes; a step of two codes between groups, or inside one, does not, so 2-code edges at
  x = 29, 30 and 32 are left untouched (tested for every gate and variant).
- **Cost on the GPU**: none worth measuring. The corner pass reads the same four group stats and does four more
  compares; the main kernel is unchanged. The parameter block gains one `int` (and one `float` for the guard).
- **Cost in quality**: slightly more flicker (sunset +3.95% against +2.85%, shallow +2.02% against +1.68%, all under
  5%) and more faint dither smoothed (0.30 against 0.40 kept on the sunset sky). In return banding falls a further
  20% on the sunset sky (0.1124 against 0.1400) and 3% on the shallow one.
