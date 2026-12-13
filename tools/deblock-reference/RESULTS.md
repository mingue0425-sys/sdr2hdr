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

## Round 5 (branch deblock-p010): 10-bit luma (P010)

The engine's dequantize and the deblock draft are 8-bit NV12 only. `p010.py` runs the round 2 single-frame filter
and round 4's `MotionDeblock` on 10-bit stored luma (codes 0...1023, limited range 64...940), with every threshold
restated in 10-bit codes. What the kernels need to change is in `P010_KERNEL_CHANGES.md`.

### Where 10-bit staircases come from and how tall they are

`p010_encoder_study.py` renders round 4's sunset sky (1280x720, 24 frames, 1 px/frame pan, two sky levels) as a
10-bit master and encodes it with libvpx-vp9 (profile 2), SVT-AV1 and x265 Main10 at a streaming and a high
quality, from three kinds of source: an 8-bit master written into 10 bits (`m8`, codes x4), a native 10-bit master
(`m10`), and an 8-bit VP9/AV1 stream decoded and re-encoded to HEVC Main10 (`re`, the common "10-bit file of 8-bit
content"). An 8-bit HEVC encode (`c8`) is the 8-bit control. Jumps are measured between the means of neighbouring
8x8 cells, which sees through the in-loop filters that spread a jump into 1-code sub-steps. Numbers in
`p010_encoder_results.json`; sky75 shown, sky220 the same picture.

| Source | Cell jump p99 (codes) | Jumps > 2 codes | Grid enrichment at 64 | Banding vs truth |
| --- | --- | --- | --- | --- |
| 8-bit master x4 | 3.0 | 4.4% | 1.0 | 0.87 |
| 10-bit master | 0.5 | 0 | - | 0.12 |
| m8 -> VP9 / AV1 / HEVC 10, stream | 1.5 / 3.2 / 2.6 | 0.1% / 3.6% / 2.8% | 1.1 / 7.1 / 2.7 | 0.73 / 0.85 / 0.97 |
| m10 -> VP9 / AV1 / HEVC 10, stream | 1.0 / 2.2 / 2.0 | 0.0% / 1.4% / 0.9% | 4.8 / 7.7 / 3.6 | 0.50 / 0.87 / 1.22 |
| m10 -> VP9 / AV1 / HEVC 10, high | 0.9 / 1.3 / 0.8 | 0 / 0.1% / 0 | 5.5 / 4.5 / 1.9 | 0.42 / 0.34 / 0.21 |
| re VP9 8 / AV1 8 -> HEVC 10 | 3.0 / 3.7 | 5.0% / 6.9% | 1.6 / 4.3 | 0.88 / 0.98 |
| c8 HEVC 8-bit (x4), control | 3.6 | 6.3% | 1.9 | 1.20 |

- **8-bit-origin content keeps its 8-bit staircase.** Encoding an 8-bit master or re-encoding an 8-bit stream in
  10 bits spreads each 4-code step into 1-code sub-steps but leaves banding where it was (0.73-0.98 against 0.87
  for the master). The step the filter has to remove is one 8-bit code, 4 10-bit codes.
- **Native 10-bit content** gets codec jumps of up to about 2 codes (p99 1.0-2.2 at streaming quality, under 1.3
  at high quality), on the block grid: none for VP9 at 8-bit origin, strong for AV1 (enrichment 4-8 at 64), weak
  to moderate for HEVC. Banding is 0.2-0.9 against the master's 0.12.
- HEVC Main10 at streaming quality on the 10-bit master reads 1.22 mostly because of a level bias (the decode sits
  about 1 code below the master over the sky), not a staircase; no deblock moves it (-1% below).
- Re-encodes are not exact multiples of 4 (0.90-0.96 of pixels on one residue mod 4), so a "this is 8-bit x4"
  test does not find them; the threshold choice can't rely on detecting 8-bit origin.

**Choice: STEP = 4 10-bit codes** for every staircase threshold (range, clamp, dead band, grain switch, resets,
hold band, tie offset, cut level: the 8-bit value x 4). Lattice thresholds (where round 4 rounds to whole codes)
are in 10-bit codes (lattice 1), or 4 for an exact 8-bit picture (`p010.lattice_of`). Noise-derived and unitless
settings are unchanged. STEP 1 with lattice 1 is the 8-bit filter exactly (`test_p010.py`).

### One change to round 4: the blended plane

With STEP 4 and round 4's base (running average rounded to whole codes where settled, each cell's own plane
elsewhere), grainy 10-bit decodes got steps of up to 4-5 codes between neighbours with equal codes on 0.4-1.1% of
sky pairs. Two causes: the noise left in the average at grain std 0.8 (about 0.2 code) is as large as the rounding
window (0.2-0.35 code), so the choice between the rounded value and the plane flips from pixel to pixel; and 95% of
the remaining seams sat on cell boundaries, where neighbouring cells' planes disagree (a cell straddling one of the
codec's ramps). `p010.blended_plane` mixes the four surrounding cells' planes bilinearly, each evaluated at the
pixel, with no rounding (`MotionDeblockP010` default: plane 'blend', base 'plane'). It is continuous by
construction. The 8-bit default is unchanged (round 4's base); whether the blended plane helps 8-bit was not
measured.

### Results

`p010_study.py` on the decodes above, frames 8-23. Banding: mean |box9(out) - truth| over the sky in codes,
change against off. MC flicker: mean frame-to-frame change after moving the previous frame by the 1 px pan,
relative to the source, limit +5%. Seam max: largest step between neighbours with equal source codes, in codes
(limit 1, a quarter of an 8-bit code); on grain scenes measured on the decode without grain plus the correction.
Each cell: banding change / MC flicker / seam max. Numbers in `p010_results.json`.

| Scene (sky75 unless named) | Off banding | R2 STEP 4 | R4 STEP 2 | **R4 STEP 4** | R4 STEP 6 | R4 STEP 4, round-4 base |
| --- | --- | --- | --- | --- | --- | --- |
| m8 -> VP9 10, stream | 0.730 | -45% / -4.1% / 0.42 | -8% / +6.4% / 0.56 | **-56% / -32.5% / 0.70** | -64% / -35.5% / 1.00 | -56% / -32.5% / 0.70 |
| m8 -> AV1 10, stream | 0.851 | -22% / -1.5% / 0.50 | -9% / +21.5% / 0.41 | **-31% / -11.1% / 0.85** | -48% / -30.2% / 1.33 | same |
| m8 -> HEVC 10, stream | 0.973 | -15% / -5.6% / 0.50 | -6% / +5.4% / 0.40 | **-22% / -9.2% / 0.82** | -27% / -12.4% / 1.00 | same |
| m10 -> VP9 10, stream | 0.501 | -26% / -11.3% / 0.42 | -33% / -19.8% / 0.44 | **-48% / -50.3% / 0.72** | -54% / -56.6% / 1.18 | -49% / -52.5% / 2.99 |
| m10 -> AV1 10, stream | 0.870 | -18% / -5.9% / 0.50 | -8% / +11.6% / 0.51 | **-26% / -12.8% / 0.86** | -33% / -20.9% / 0.58 | same |
| m10 -> HEVC 10, stream | 1.219 | -1% / -4.9% / 0.50 | -1% / -3.8% / 0.37 | **-1% / -16.1% / 0.49** | 0% / -18.0% / 0.55 | same |
| m10 -> VP9 10, high | 0.416 | -20% / -11.4% / 0.42 | -39% / -28.2% / 0.41 | **-51% / -41.7% / 0.42** | -59% / -65.1% / 0.38 | -53% / -48.4% / 2.00 |
| m10 -> AV1 10, high | 0.342 | -34% / -11.8% / 0.43 | -36% / +8.2% / 0.44 | **-54% / -20.0% / 0.51** | -59% / -31.5% / 0.41 | -54% / -24.1% / 2.03 |
| m10 -> HEVC 10, high | 0.215 | -41% / -5.3% / 0.24 | -39% / +36.5% / 0.35 | **-51% / +5.6% / 0.34** | -54% / -7.3% / 0.30 | -51% / +2.3% / 1.71 |
| re VP9 8 -> HEVC 10 | 0.875 | -18% / +3.0% / 0.50 | -1% / +5.9% / 0.49 | **-25% / -9.3% / 1.15** | -61% / -40.3% / 0.98 | same |
| re AV1 8 -> HEVC 10 | 0.978 | -25% / +0.2% / 0.50 | -1% / +10.9% / 0.33 | **-27% / +6.4% / 0.87** | -49% / -5.5% / 0.78 | same |
| sky220 re AV1 8 -> HEVC 10 | 1.020 | -25% / +9.9% / 0.50 | -2% / +59.8% / 0.29 | **-30% / +55.5% / 0.96** | -37% / +44.1% / 0.77 | same |
| c8 HEVC 8-bit x4, control | 1.197 | -14% / +0.3% / 0.53 | 0% / +5.7% / 0.01 | **-16% / -2.9% / 1.02** | -16% / -7.8% / 0.99 | same |
| m8 -> HEVC 10 + grain 0.8 | 0.976 | 0% / -12.5% / 4.99 | -11% / +0.9% / 0.63 | **-25% / +0.5% / 0.91** | -27% / +0.5% / 0.94 | -24% / -1.1% / 4.06 |
| m10 -> AV1 10 + grain 0.8 | 0.873 | 0% / -12.5% / 5.01 | -14% / +1.2% / 0.45 | **-30% / +0.7% / 0.51** | -34% / +0.7% / 0.59 | -30% / -1.7% / 2.35 |
| re VP9 8 -> HEVC 10 + grain 0.8 | 0.878 | 0% / -13.7% / 4.99 | -8% / +1.2% / 0.62 | **-55% / -4.5% / 0.93** | -56% / -4.5% / 1.04 | -56% / -6.2% / 5.05 |

"same" means identical to R4 STEP 4 (on these clean scenes the filter stays on its single-frame path, so the base
never applies). The other 17 clean scenes (sky220, and the high-quality m8 encodes) look the same: R4 STEP 4
banding -18% to -69%, seam max 0.25-1.05, MC flicker inside +5% except sky220 m10 -> AV1 10 stream (+2.6%, fine)
and the two noted below.

Grain kept (share of the added grain still in the output, grain scenes): R4 STEP 4 0.999 on all three, round-4
base 0.965-0.972, R2 STEP 4 0.79-0.83 (R2 smooths grain it should not, which is also why its seam figure there is
5 codes: the correction contains the grain it removed).

Faint static texture on the 10-bit master (no codec; uniform noise of amplitude A codes, share kept):

| A (codes) | 1 | 2 | 3 | 4 | 6 |
| --- | --- | --- | --- | --- | --- |
| R2 STEP 4 | 0.76 | 0.75 | 1.00 | 1.00 | 1.00 |
| **R4 STEP 4 (blended plane)** | **1.00** | **0.995** | 1.00 | 1.00 | 1.00 |
| R4 STEP 4, round-4 base | 0.78 | 0.41 | 1.00 | 1.00 | 1.00 |
| R4 STEP 6 | 0.15 | 0.04 | 0.54 | 1.00 | 1.00 |
| R4 STEP 2 | 1.00 | 1.00 | 1.00 | 1.00 | 1.00 |

**What it gives**

- **Banding down 22-56% on 8-bit-origin content in 10 bits** (m8 encodes and re-encodes) and 26-54% on native
  10-bit decodes, with MC flicker at or below the source on most scenes, and no seam over 1 code with grain.
- **Grain kept** (0.999) and **faint texture kept** (A >= 1 code: 99.5-100%). The blended plane is what keeps
  both: round 4's rounded base removes 22-59% of 1-2 code texture on a 10-bit master and leaves 2-5 code seams.
- STEP 2 does almost nothing on 8-bit-origin content (-1% to -10%), because the staircase it has to take out is 4
  codes tall; STEP 6 takes a little more banding out but erases texture up to 3 codes. STEP 4 is the choice.

**Where it falls short**

- **MC flicker over +5% on two re-encodes from AV1 8-bit** (sky75 +6.4%, sky220 +55.5%) and on m10 -> HEVC high
  (+5.6%), c8 sky220 (+8.5%). On sky220 re AV1 the source barely changes between frames (0.02 code per pixel per
  frame after the pan; the truth changes 0.12): the codec froze the sky between refreshes. R4's output changes
  0.126, about as much as the truth, so the ratio is large against a frozen source rather than the output being
  unstable. R4 STEP 2 on the same scene reads +59.8%. Real clips will tell whether this is visible.
- **HEVC's level bias** (m10 -> HEVC stream) is not banding and stays (-1%).
- **Raw (unmoved) flicker reads high on clean pans** and is not the measure to use: the codecs keep the staircase
  still in skipped blocks while the picture pans, so a smooth gradient that follows the pan reads as +70...+90%
  even where the truth itself reads +180...+230%. The 8-bit control shows the same, so a 1.5-2x clip flicker ratio
  on 8-bit pans may be this too. `p010_results.json` keeps both.
- **Synthetic only**: x265 stands in for VideoToolbox HEVC, SVT-AV1 for libaom/hardware AV1, one sky scene with a
  1 px pan. Seam max on clean re-encodes reaches 1.05-1.15 codes on two scenes (a handful of pixels).

**GPU cost**: the read and threshold changes cost nothing. The blended plane replaces round 4's per-pixel rounding
with a per-cell plane fit (three more sums in the existing cell pass, a 0.5 MB texture at 4K) and 12 reads plus a
bilinear mix in the main kernel. The lattice histogram is not needed with the blended plane.

Tests: `test_p010.py` (7: STEP 1 equals round 4 exactly; 8-bit x 4 at STEP 4 equals 8-bit at STEP 1, single
frame and temporal, with and without grain; lattice detection; threshold values; 4-px codec ramps flattened at
STEP 4 and kept at STEP 1; blended plane continuous across a cell edge; clamp within STEP on off-lattice input).
