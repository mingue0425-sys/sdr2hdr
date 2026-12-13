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

## Round 3 (branch deblock-temporal): a temporal deblock for grainy frames

Round 2 left two problems: the grain guard flickers (+15.6% on faint grain), and grain of std >= 0.2 code switches
the filter off, so grainy skies keep their banding. `temporal.py` finds the staircase on a running average of the
frames, where grain new every frame has averaged out and the staircase has not, and moves each frame by a smooth
correction, so the frame's own grain stays as decoded. The Metal draft is unchanged (still 196796a); this is the
Python reference only.

How it works (details in the `temporal.py` docstring):
1. Running average per pixel, weight 1/8 on the new frame. Per 8x8 cell, changes of the cell mean beyond a dead band
   (0.05 code + 3 x the cell's grain mean) are followed at once (fades, a DC level flipping); a cell whose inside
   pattern changed (moving detail, a cut) is reset to the frame.
2. The filter runs on the average with a new gate, `cells`: each 8x8 cell may span 1 code plus a noise allowance
   (8 x the noise left in the average), and the group tests use cell means (which carry 1/8 of the pixel noise),
   widened by their noise and the dead band.
3. The correction is W x (smooth value - the plane fitted to the cell of the average), not W x (smooth value -
   pixel): it carries the staircase only, never a pixel pattern of earlier frames (a first try that subtracted the
   pixel put the average's old dither pattern into the frame: +37% flicker on faint grain).
4. A picture with no grain (median cell noise < 0.05 code) takes the round 2 filter, so clean content is unchanged.

Source: `python3 -I tools/deblock-reference/temporal_study.py`, 12 frames of 1280x720 per scene, frames 0-3 are
the warm-up (frame 0 is the round 2 result) and frames 4-11 are measured; numbers in `temporal_results.json`.
R2 = 196796a single-frame settings. Grain correlation = share of the decoded grain pattern still in the output
(high-pass regression; unlike the high-pass std ratio, removing block steps does not lower it). ">0.25" = share of
sky pairs with equal source codes whose output differs by more than 0.25 code.

| Scene | Setting | Banding | Grid | Grain corr. | Temporal | >0.25 | Edge2 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| sunset (clean) | R2 V-128 gradient | 0.1115 | 0.00% | - | +1.94% | 0 | 1.00 |
| sunset (clean) | R3 temporal V-128 | 0.1115 | 0.00% | - | +1.94% | 0 | 1.00 |
| shallow (clean) | R3 temporal V-128 / V-64 | 0.1715 / 0.1744 | 0.00% | - | +3.32% / +2.24% | 0 | 1.00 |
| sunset + faint grain (0.2) | off | 0.2242 | 15.3% | 1.000 | 0 | 0 | 1.00 |
| | R2 V-128 gradient | 0.2228 | 13.9% | 0.738 | +5.00% | 0 | 1.00 |
| | R2 V-128 gradient + guard | 0.2223 | 13.9% | 0.958 | **+15.7%** | 0.005% | 1.00 |
| | R2 V-128 union + guard | 0.2234 | 14.9% | 0.970 | +4.83% | 0.004% | 1.00 |
| | **R3 temporal V-128** | **0.1075** | 0.00% | **0.996** | **+3.70%** | 0.021% | 1.00 |
| sunset + grain (0.35) | off / every R2 setting | 0.2255 | 15.3% | 1.000 | 0 | 0 | 1.00 |
| | **R3 temporal V-128** | **0.1156** | 0.06% | 0.996 | +1.46% | 0.20% | 1.00 |
| sunset + heavy grain (0.5) | off / every R2 setting | 0.2279 | 16.1% | 1.000 | 0 | 0 | 1.00 |
| | **R3 temporal V-128** | **0.1220** | 1.33% | 0.996 | +0.68% | 0.64% | 1.00 |
| shallow + faint grain (0.2) | R2 V-128 gradient + guard | 0.2326 | 4.60% | 0.958 | +9.25% | 0.004% | 1.00 |
| | R3 temporal V-128 / V-64 | 0.1679 / 0.1716 | 0.00% | 0.994 | +3.23% / +2.85% | 0.012% | 1.00 |
| sunset + faint grain, pan 3 px/frame | R2 V-128 gradient + guard | 0.2167 | 13.6% | 0.930 | +9.75% | 0.009% | 1.00 |
| | R3 temporal V-128 | 0.1031 | 0.12% | 0.997 | **+5.92%** | 0.033% | 0.98 |

**What it gives**

- **Grain no longer switches the filter off.** Banding on grainy skies falls by half (0.224 -> 0.108 at std 0.2,
  0.226 -> 0.116 at 0.35, 0.228 -> 0.122 at 0.5), close to the clean-sky result (0.1115), where every round 2
  setting left it as it was.
- **Grain kept, flicker inside the limit on still shots.** 99.6% of the decoded grain pattern stays, and flicker is
  +3.7% (faint), +1.5% and +0.7% (heavier grain): the grain guard's +15.7% is gone without needing the guard.
- **Clean content is exactly the round 2 result** (the no-grain switch), so the round 2 pick stands there.
- **V-64 and V-128** differ only on the shallow scenes, as before: V-128 removes a little more banding, V-64
  flickers a little less.

**What it costs and where it falls short**

- **Motion.** On the panning scene flicker is +5.9%, over the 5% limit: a staircase step moving through a cell
  changes its inside pattern, so 7.9% of cells reset each frame and the filter switches on and off there. Banding
  still halves (0.217 -> 0.103) and the 2-code edge keeps 0.98 of its height. Real pans and zooms move more than
  this; motion-compensating the average (or using the decoder's motion vectors) would be the fix, and is more than
  a reference can show. Until then, a shot with a lot of motion behaves like a run of resets: no worse than round 2
  in banding, with some extra flicker at the reset cells.
- **Warm-up.** After a cut or a seek every cell starts from the frame; banding reaches its level within about 4
  frames (`warmup` in the JSON).
- **Seam rule under grain.** The ">0.25" share rises with grain (0.02% faint, 0.6% heavy). Under heavy grain those
  pairs sit on block edges, where grain made two pixels of different DC levels equal and the correction removes
  the level step between them (on block edges 11% of such pairs, max 1.25; inside blocks 0.09%, max 0.54, heavy
  grain, one frame). On clean frames the rule holds as before (0, max 0.125).
- **GPU cost** (per frame, 3840x2160 for scale):
  - memory: the running average as one r16Unorm texture the size of the luma plane (16.6 MB; r16Float is too coarse
    at 128-255, where its step is 1/8 code; r32Float is 33 MB). Per-cell state: grain noise and the share left in
    the average, two r16Float on the 8x8 grid (0.5 MB). Level-8 atlas gains 4 channels (plane slopes, excess,
    slack; one more rgba32Float texture the size of the atlas, about 1.3 MB), carried up the reduce passes.
  - passes: one new cell pass (reads frame and average: d mean, |d - mean| mean, d variance; decides resets and
    updates the noise) and one new per-pixel pass that updates the average. The existing passes then read the
    average instead of the frame, and the main kernel reads the cell's plane (one atlas read) to form the
    correction. The no-grain switch needs the frame's median cell noise: a small histogram over the cell grid, or
    the previous frame's value.
  - bandwidth: about three extra full-frame 16-bit reads/writes, ~50 MB per 4K frame (3 GB/s at 60 fps), small
    against Apple GPU bandwidth. Arithmetic: the plane fit is three sums per cell; the rest is as round 2.
- **Not tried yet:** motion compensation, and the grain-switch threshold on real grain (0.05 code was set on the
  synthetic frames). The Mac's real clips should check both.

Tests: `test_deblock_reference.py` adds 6 (plane fit exact; `cells` gate staircase < 0.5x and 2-code edges kept;
clean frames equal round 2 bit for bit; a grainy staircase debanded below half with >= 95% of its grain kept;
moving texture untouched) - 23 pass.
