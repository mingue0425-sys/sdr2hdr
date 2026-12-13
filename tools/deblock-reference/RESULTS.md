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

## Round 4 (branch deblock-motion): motion, scene cuts and warm-up

Round 3 flickered +5.9% on its 3 px/frame pan and needed about 4 frames after a cut or a seek, then switched from
the single-frame path to the temporal one in a single frame. `motion.py` (class `MotionDeblock`, a subclass of
round 3's `TemporalDeblock`, which is unchanged) adds, per frame (details in its docstring):

1. **Motion candidates**: a global translation from row and column profiles (up to 64 px), and one per 64x64 tile
   (+-8 px, so a zoom or a local move), each kept only when it matches clearly better than no motion.
2. **Per-cell predictor**: each 8x8 cell takes the running average in place (intra-coded frames: the staircase
   stays on the block grid) or moved by a candidate (skipped inter blocks: the staircase moves with the picture),
   whichever matches the frame best; its state comes along.
3. **Correction from the rounded average** where the average has settled on whole codes, so a staircase step
   inside a cell (inter blocks) comes out too; round 3's plane stays where it has not.
4. **Smooth value held** from frame to frame (weight 0.875, ramped to 0 for differences of 0.15 to 0.6 code and by
   last frame's filter weight), so group means do not jitter as the staircase moves. Clean frames get it too.
5. **Scene cut**: when over half the cells reset or change level by more than 2 codes, everything restarts from
   the frame (round 3 did not reset sky-to-sky cuts, whose pattern does not change).
6. **Warm-up**: a reset cell averages with weight 1/n until it reaches 1/8, and the correction fades in over 8
   frames, so there is no one-frame switch.

New synthetic sequences (`synthetic.make_sequence`): 24 frames of 1280x720 sunset sky with texture and edges, pans
of 1, 3, 8 and 16 px/frame, a 1%/frame zoom, a sky-to-sky cut at frame 12, grain std 0.2 or none, coded 'intra'
(every frame afresh) or 'inter' (blocks predicted from the previous picture where close enough, as an encoder's
skip). Measured on frames 8-23. Source: `python3 -I tools/deblock-reference/motion_study.py`, numbers in
`motion_results.json`. Flicker relative to the source, limit +5%; peak@start = largest one-pair flicker in the
first 8 frames.

| Scene | R3 (96c83e4) flicker / banding | R4 flicker / banding | Off banding | R3 / R4 peak@start |
| --- | --- | --- | --- | --- |
| still, grain 0.2 | +4.36% / 0.112 | **-0.20% / 0.091** | 0.226 | +174% / +30% |
| still, grain 0.35 | +1.43% / 0.121 | -0.29% / 0.091 | 0.228 | +32% / +5% |
| still, clean | +1.83% / 0.111 | +0.01% / 0.099 | 0.226 | +9% / +32% |
| intra pan 1 px, grain | +8.80% / 0.103 | **+1.05%** / 0.095 | 0.226 | +194% / +48% |
| intra pan 3 px, grain | +10.99% / 0.103 | **+1.23%** / 0.096 | 0.226 | +313% / +66% |
| intra pan 8 px, grain | +5.26% / 0.106 | -0.03% / 0.089 | 0.226 | +48% / +14% |
| intra pan 16 px, grain | +0.98% / 0.105 | +0.16% / 0.104 | 0.225 | +18% / +3% |
| intra pan 3 px, clean | +14.40% / 0.108 | **+3.28%** / 0.099 | 0.226 | +63% / +38% |
| inter pan 1 px, grain | +20.13% / 0.158 | -10.85% / 0.170 | 0.249 | +144% / +21% |
| inter pan 3 px, grain | +19.57% / 0.141 | -29.84% / 0.138 | 0.237 | +122% / +12% |
| inter pan 8 px, grain | -8.13% / 0.111 | -20.68% / 0.078 | 0.225 | +33% / +5% |
| inter pan 16 px, grain | -2.98% / 0.109 | -6.81% / 0.085 | 0.226 | +13% / +2% |
| inter pan 3 px, clean | -15.81% / 0.137 | -64.62% / 0.121 | 0.237 | +13% / +9% |
| zoom 1%, inter, grain | +16.06% / 0.147 | **-3.82%** / 0.156 | 0.235 | +94% / +7% |
| zoom 1%, inter, clean | +15.08% / 0.145 | -24.46% / 0.155 | 0.235 | +4% / -18% |
| zoom 1%, intra, grain | +5.58% / 0.117 | +1.75% / 0.150 | 0.227 | +93% / +23% |
| cut, still, grain (settled) | +7.18% (+3.78%) / 0.121 | +8.36% (-0.84%) / 0.140 | 0.229 | after cut +28% / +23% |
| cut, inter pan 3 px, grain (settled) | +18.93% (+19.84%) / 0.130 | -0.13% (-9.23%) / 0.162 | 0.232 | after cut +23% / +16% |

Negative flicker means calmer than the source: on inter content the source's staircase itself moves and flickers,
and R4 removes it. Round 3's own protocol for the pan ('sunset+faint grain, pan 3 px', wrapping, 12 frames from
frame 4): R3 +5.92% / 0.103, R4 +11.93% / 0.118, because frames 4-8 are R4's fade-in; the same scene over 24
frames from frame 8: **R3 +4.40% / 0.111, R4 +2.93% / 0.096** (grain kept 0.990, 2-code edge kept 1.00).
Leaving out the motion search (steps 3-6 only) changes little on intra content (banding even a little lower), but
the grainy inter zoom goes over the limit (+6.8%) and so does the cut on the inter pan (+8.2%); on the inter pans
flicker stays below the source either way (3 px: -12.9% without, -29.8% with) and banding is lower without
(0.116 against 0.138). The search is what keeps zooms inside the limit; it is a cheap step to drop if real clips
show no zooms.

**What it gives**

- **Flicker inside +5% on every moving scene once settled**, grain or not, intra or inter, 1 to 16 px/frame and
  the zoom, where round 3 was over the limit on 9 of the 16 non-cut scenes (up to +20%). Banding falls further on
  most scenes (0.103 -> 0.096 on the intra 3 px pan, 0.112 -> 0.091 still with grain), and 99-100% of the grain
  pattern stays.
- **No switch spike at the start of a shot**: the largest one-pair flicker in the first 8 frames falls from
  +122%..+313% to +12%..+66% on grainy scenes.
- **Cuts are found** on the frame they happen (sky to sky included) and everything restarts there.

**Where it falls short**

- **The 8 frames after a cut or a seek.** The correction fades in over 8 frames instead of 4, so over a run that
  includes a cut on a still grainy shot flicker is +8.4% (R3 +7.2%), and banding takes 8 frames to reach its
  level. A 4-frame fade raised it to +9.8%, and fading the rounded base too did not help; settled flicker is
  -0.8%.
- **Banding a little worse than R3 on three scenes**: the intra zoom (0.117 -> 0.150), the inter zoom (0.147 ->
  0.156) and the 1 px inter pan (0.158 -> 0.170), where tiles that are partly moving pick no motion and their
  cells reset more often. Still well below off (0.227-0.249).
- **Seam rule on clean frames**: the hold adds small steps between equal source codes, max 0.23 code still and on
  intra pans (R3 0.125) but 0.26 on the clean inter pan (a handful of pixels; share above 0.25 rounds to 0). A
  fully soft ramp keeps it at 0.22 but lets the clean intra pan back up to +7.5%.
- All numbers are synthetic: real encoder motion (sub-pixel, rotation, a pan with a still logo on top) will need
  the Mac's clips, and the decoder's own motion vectors would replace steps 1-2 where they are available.

**GPU cost** (per frame, 3840x2160 for scale; on top of round 3's ~50 MB and 17 MB of state):

- **Motion search**: row and column sums of the frame (3840 + 2160 values) and the same sums per 64x64 tile with an
  8-px margin can be accumulated in round 3's existing cell pass, which already reads the frame; the average's
  sums come from the pass that writes it. One small new pass searches them: 129 x 6000 absolute differences for
  the global shift and 17 x 128 for each of the ~2000 tiles, about 5 M operations, negligible.
- **Per-cell choice**: the cell pass reads the average at up to 3 places (in place, global, tile) instead of 1:
  two more full-frame 16-bit reads, ~33 MB. Per-cell pick and frames-since-reset: two r8 textures on the cell
  grid (0.26 MB). The cut test is a counter of reset cells in the same pass.
- **Average update**: it now reads the average at an offset, so it needs a second r16Unorm texture to ping-pong
  (+16.6 MB of memory, no extra traffic).
- **Hold**: last frame's smooth value and weight, one r16Unorm plus one r8Unorm texture the size of the luma
  plane (25 MB), read and written each frame (~50 MB of traffic). The rounded base and the fade are arithmetic in
  the main kernel.
- **Total**: about 85 MB more traffic per 4K frame (~135 MB with round 3, ~8 GB/s at 60 fps, a few percent of an
  Apple GPU's bandwidth), about 42 MB more memory, and one tiny new pass. The Metal draft is unchanged.

Tests: `test_motion.py` (10: shift on a frame edge, global pan found and flat frames give none, tile motion
follows a zoom, inter pan and still grain inside +5% with banding below half/0.7x of off, cut found on the frame
and none on a 16 px pan, fade-in after a cut, the 0.25 seam rule on a clean still sky, and R4 with every
addition off equal to round 3); `test_deblock_reference.py` still 23 pass.

## Scene-cut study (branch scene-cut-study): cut test and the 8 frames after a cut

Round 4 restarts everything when over half the 8x8 cells reset or change level by more than 2 codes in one frame,
then fades the correction in over 8 frames. This study asks where that test restarts wrongly or misses, what each
mistake costs, and whether the 8 frames after a cut (+8.4% flicker over a 24-frame run, round 4) can be calmer.
All new behaviour is behind options of `MotionDeblock`; **the defaults are unchanged** and `motion_study.py`
reproduces `motion_results.json` exactly (every value but the run times).

Source: `python3 -I tools/deblock-reference/scene_cut_study.py` (~24 min, 4 jobs), numbers in
`scene_cut_results.json`. Scenes (`scene_events.py`): 32 frames of the round 4 sky at 1280x720, grain std 0.2
unless 'clean', the event from frame 12, still (intra) or a 3 px/frame inter pan. The **oracle** restarts exactly
where restarting is right (the cut frame; for a fade through black onto another picture, its first frame) and
tests nothing. Window = the event's frames and the 8 after it; banding is round 4's (9x9 box against the truth).

**New options** (`motion.py`):
- `cut_test='affine'`: fit one frame-wide gain and offset from the chosen prediction to the frame on the cell
  means (two passes, worst fifth of the cells left out, gain kept in 0..4), then run the same changed-cell test on
  what the fit does not explain. A fade, a flash, an exposure or gain change is explained; another picture is not.
- `cut_test='hist'` / `'cells+hist'`: earth mover's distance between the frame's and the last frame's luma
  percentiles after removing mean and std (alone, or as a veto on the cell test). Binned histograms were useless
  here: whole-code skies jump between bins when they brighten by a fraction of a code.
- `cut_confirm=n`: after a restart, the next n frames are also tested against the state from before it; if one
  matches that picture again, the restarts since are undone and the old state continues (a flash, lightning).
  True cuts still restart on their own frame, nothing is delayed.
- `warm_correction='spatial'`: while a cell warms up, the correction fades from a one-frame estimate (the cells
  gate on the average box-filtered 5x5, allowance and slack divided by 5) instead of from 0.
  (`'average'`, averaging the correction over the frames since the reset, was tried and is worse.)

### Cut test: restarts and banding in the window

| Scene | R4 restarts | R4 banding | affine + confirm 3 restarts | its banding | oracle | off |
| --- | --- | --- | --- | --- | --- | --- |
| cut (sky to another sky) | 12 | 0.172 | 12 | 0.172 | 0.172 | 0.232 |
| cut to the same sky +0.5 code | none | 0.087 | none | 0.087 | 0.166 | 0.229 |
| jump cut, same sky moved 200 px | 12 | 0.161 | none | **0.113** | 0.161 | 0.226 |
| cross-fade 8 frames | 9 (12-20) | 0.206 | none | **0.148** | 0.148 | 0.231 |
| cross-fade 16 frames | 17 (12-28) | 0.229 | none | **0.166** | 0.166 | 0.233 |
| fade to black and back | 16 | 0.182 (= off) | none | **0.141** | 0.141 | 0.182 |
| fade to black, cut, fade in | 16 | 0.178 (= off) | none | **0.142** | 0.152 | 0.178 |
| camera flash, 1 frame | 12, 13 | 0.175 | undone | **0.106** | 0.106 | 0.224 |
| lightning, 3 frames | 12-15 | 0.169 | undone | **0.111** | 0.106 | 0.210 |
| subtitle on, off 12 frames later | none | 0.095 | none | 0.095 | 0.095 | 0.228 |
| slow brightening 0.3 code/frame | none | 0.098 | none | 0.098 | 0.098 | 0.228 |
| exposure ramp 3 codes/frame | 8 | 0.193 | none | **0.120** | 0.120 | 0.228 |
| gain ramp 4%/frame | 8 | 0.175 | none | **0.130** | 0.130 | 0.213 |
| pan: cut | 12 | 0.189 | 12 | 0.189 | 0.189 | 0.230 |
| pan: camera flash | 12, 13 | 0.214 | none | **0.133** | 0.133 | 0.237 |
| pan: fade to black and back | 16 | 0.181 (= off) | none | **0.139** | 0.139 | 0.181 |
| pan: exposure ramp | 8 | 0.213 | none | **0.150** | 0.150 | 0.233 |
| clean: cut / flash | 12 / 12, 13 | 0.120 / 0.104 | 12 / none | 0.120 / 0.106 | 0.120 / 0.106 | 0.232 / 0.224 |

- **Round 4's test restarts on every frame of any change faster than 2 codes per frame**: cross-fades, fades
  through black, exposure and gain ramps, a flash and the frame after it. Each restart sets the fade back to 0, so
  through a fade nothing is corrected (banding equals off) and for 8 frames after it the correction fades in
  again. Flicker barely shows it (the source moves a lot in those frames); banding does.
- **affine + confirm 3 matches the oracle or does better on every scene.** The affine fit alone removes all
  the photometric false restarts (the changed share stays at 0-7%, against 99-100% for the cell test); lightning,
  which brightens part of the frame, still restarts it (68-90%), and the confirmation undoes those three restarts
  when frame 15 matches the picture before them. On the clean flash the cell test's restarts cost nothing (clean
  frames take the single-frame path), and `cells + confirm 3` undoes them too.
- **Missed cuts cost nothing here.** The test misses a cut to the same sky +0.5 code (all of them) and, with the
  affine fit, a jump cut on the same sky; both keep more correction than restarting (0.087 vs 0.166, 0.113 vs
  0.161), because the cells whose pattern changed reset on their own and the rest carry over. The affine test's
  margin on a true sky-to-sky cut is thin, though: 60% changed cells at 1280x720 against the 50% limit, and only
  17% at 640x360, where the cut is missed (banding in the window then 0.143 against the oracle's 0.188, again
  better). Real cuts between unlike pictures change far more cells; a real missed cut between similar shots is the
  case to watch on the Mac's clips.
- **The histogram distance does not separate cuts from the rest on these pictures**: a cut moves it 0.10, a
  0.3 code/frame brightening 0.08 per frame, a subtitle 0.64. Alone it restarts on the subtitle (flicker +44.6%
  over the run) and on every frame of the slow brightening; as a veto it stops the flash and the ramps but not the
  fades. Not recommended.
- The subtitle (4% of cells) never triggers a restart with any cell-based test.

### The 8 frames after a cut

After-cut flicker = the 7 frame pairs after the cut (the pair across the cut left out); banding over frames 12-20;
run = frames 8-31.

| Setting | still: after-cut flicker | banding | run flicker | pan 3 px inter: after-cut | banding | run |
| --- | --- | --- | --- | --- | --- | --- |
| R4 fade 8 (current) | +18.4% | 0.172 | +5.43% | +11.1% | 0.189 | -3.57% |
| fade 4 | +22.8% | 0.152 | +6.34% | +15.6% | 0.177 | -2.44% |
| fade 16 | +9.2% | 0.199 | +3.54% | +5.5% | 0.207 | -3.53% |
| no fade | +20.1% | 0.138 | +5.51% | +17.9% | 0.168 | -1.79% |
| base fade (R4 option) | +21.9% | 0.138 | +5.98% | +23.4% | 0.169 | -0.30% |
| average the correction | +34.0% | 0.152 | +10.08% | +17.9% | 0.174 | -1.67% |
| **spatial seed** | **+3.7%** | **0.115** | **+0.31%** | +22.2% | 0.140 | -0.50% |
| spatial seed, fade 16 | +4.0% | 0.113 | +0.67% | +28.9% | 0.137 | +4.54% |

- **Why the window flickers**: the settled correction (0.197 code on average in the sky) has to appear in frames
  where the source changes by grain alone. Fading the exact settled correction in linearly over 8 frames would
  give +41% on its own; a longer fade only spreads the same change thinner (fade 16: +9.2%, but banding stays high
  twice as long and the start of every shot is slower, +1.45% run flicker on the still scene without a cut).
- **The spatial seed puts most of the correction on the cut frame itself**, where the picture changes anyway:
  one grainy frame box-filtered 5x5 already gets banding to 0.113 there (settled 0.100, off 0.232). On the still
  cut the window drops from +18.4% to +3.7% with lower banding throughout (0.172 -> 0.115), and the whole run from
  +5.43% to +0.31%. It also makes a wrong restart cheap: with the current test, banding over a flash window goes
  0.175 -> 0.109, a fade through black 0.182 -> 0.108, an exposure ramp 0.193 -> 0.118.
- **On the inter pan it is worse**: +11.1% -> +22.2% after the cut (banding still lower, 0.189 -> 0.140, run
  flicker -0.50%, inside the limit). The seed is measured against each fixed cell's plane, and skipped inter blocks
  carry their staircase steps off the block grid, so the seed leaves a +-0.5-code saw that moves with the picture
  (the reason round 4 measures its correction from the rounded average). Fixing that needs a seed that follows
  the picture; not attempted.
- Stills and settled scenes are unchanged by the seed (it only acts while a cell warms up).

### What to take from it

1. **Use `cut_test='affine', cut_confirm=3`.** It removes every false restart found here and loses nothing on
   true cuts. GPU cost: the cell pass already has the cell means of the frame and the average; the fit is two
   reductions over the cell grid (~130 k cells at 4K) and a second cell pass for the compensated test (one more
   read of the frame and the average, ~33 MB at 4K). The confirmation keeps one copy of the state from before a
   restart (average, cell state and hold, ~42 MB at 4K) and runs one more cut test for up to 3 frames after a
   restart; nothing between cuts.
2. **The spatial seed is the way to calm the 8 frames after a cut on still and intra-coded shots** (+18.4% ->
   +3.7%), but not yet on inter pans (+11.1% -> +22.2%). Worth trying on the Mac's real clips before choosing;
   cost while any cell warms up: one 5x5 box filter and one more pyramid pass.
3. Missed cuts between similar pictures were harmless in every synthetic case; confirm with real cuts.
4. All of this is synthetic and Python only; `motion.py` defaults and the Metal draft are unchanged.

Tests: `test_motion.py` now 14 (adds: the affine test finds the 1280x720 cut and no restart on an exposure ramp,
the confirmation undoes lightning and keeps a cut, the spatial seed corrects the cut frame, options off equal
round 4).
