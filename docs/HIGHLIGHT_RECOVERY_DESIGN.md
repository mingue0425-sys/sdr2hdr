# Highlight recovery: design note (2026-12-11)

Status: Python reference prototype and synthetic study only
(`tools/highlight-recovery/`). Nothing here touches the Metal shader, the
Swift engine, the deblocking or the dequantize code. Nothing was compiled or
run on a GPU or on real video.

## The problem

Clipped SDR highlights (lamps, the sun and the sky around it, speculars) come
out of the engine as flat plateaus, often with the wrong hue.

How the engine handles them today (`Sources/HDRCore/Shaders/SDRToHDR.metal`):

- `transformSignalRGB` (line 6332) works on one pixel at a time. `toneExpand`
  (line 230) clamps luminance to 1 (line 231), so every fully clipped pixel
  lands on the same value, `toneExpand(1)`: 3.16x paper white for the `hdr`
  preset. A clipped lamp is a uniform disc at that value.
- A pixel with only some channels clipped keeps the clipped ratios. An orange
  lamp core (R clipped, G partly, B not) turns yellow or white; a sky next to
  the sun turns pale. Its luminance is also computed from the clipped
  channels, which puts it on the steep part of the shoulder below where it
  belongs.
- With `perceptualImpact` on, the curve is driven partly by the largest linear
  channel (`emissiveMix`, line 6345) and small bright areas get `coreBoost`
  (line 6418). Both are pointwise: they lift saturated and small highlights
  but cannot put any shape inside a clipped area.
- Area awareness (line 6365) holds broad bright areas down. It reduces, it does
  not reconstruct.
- Saturation compensation (`chromaReduction`, line 6449) pulls colour towards
  grey above paper white, which adds to the washed-out look of lights.

Earlier evidence: the v10 spike `dataset/analysis/v10_clipped_lights.py`
(`v10-clipped-lights-v1.json`) asked whether the YouTube HLG masters' brightness
inside clipped areas can be predicted from shape. Best held-out model −1.25%
overall against a 3% kill line, so it was not built. It worked on 256×144
frames (one pixel is 15×15 at 4K, so lamps and speculars were averaged away),
luminance only, and found no consistent core-brighter-than-rim trend in those
masters. Two lessons carry over: a global score dilutes anything that only
touches clipped pixels (8% of pixels there), and a master graded from a camera
that clipped also has a plateau, so a peak shape can be right for the eye and
still score as a miss. This note therefore treats colour and shape separately,
and asks for a highlight metric of its own.

## What the prototype does

`tools/highlight-recovery/hr_core.py`, numpy only. Each step maps to a small
GPU pass.

1. **Clip weights per channel.** `smoothstep(0.93, 0.985, signal)` per channel;
   `c_any` and `c_all` are the max and min.
2. **Colour of the light.** Channel ratios to luma, `q = rgb / Y`, from pixels
   that are bright (largest linear channel 0.15–0.5 and up) and unclipped are
   spread into clipped areas by a push-pull pyramid (normalised convolution).
   Where no bright colour is near, the colour falls back to neutral.
3. **Channel reconstruction.** For a pixel with some channels unclipped, the
   luminance is the least-squares fit of the unclipped channels to that
   colour; the clipped channels are raised to match (never lowered). A fully
   clipped pixel takes the lower bound its colour implies (every true channel
   is at least the clip), with the colour pulled 65% towards neutral and the
   lift capped at 1 stop.
4. **Peak inside fully clipped blobs.** Depth `d` (distance to the blob's rim,
   jump flooding), radius `rc` (max of `d` nearby, from a max pyramid), and the
   log-luminance slope `k` just outside the rim (spread inward by push-pull).
   For a Gaussian light clipped at radius `rc`, the hidden excess is exactly
   `log2 I(d) = k·d·(1 − d / (2·rc))`; that profile is used. Two guards switch
   it off: size (any interior deeper than 3–12% of frame height means a broad
   surface: sky, wall, white backdrop) and glow (no light 1.5–4.5 map pixels
   outside the rim means a hard edge: graphics, text).
5. **Back into the engine's curve.** The recovered scene luminance goes
   through the engine's own curve up to the clip, and whatever is above the
   clip is added as stops into the headroom left below the output peak, with a
   soft cap (`h·(1 − e^(−s/h))`). Unclipped pixels are untouched; output is
   never darker than today; the rim is continuous.

All maps can be built at a lower resolution (`map_scale`) and sampled
bilinearly, as the area mask is today.

## Results on synthetic frames

`tools/highlight-recovery/study.py` → `RESULTS.md`, `results.json`. 640×360,
8-bit, 0.6-code noise, 0.8 px optical blur. Target: the engine's curve up to
the clip, then one scene stop above the clip is one output stop, soft-capped
at the output peak (so the current engine is exact everywhere below the clip
and every error is in the highlights). Mean |log2 luminance error| in stops
over each object's clipped and nearly clipped pixels; ΔE ITP in brackets.

`hdr` preset on a 4× EDR display (0.34 stops of headroom above the clipped value):

| class | current | naive dome | colour only | recovery | maps ½ | maps ¼ |
|---|---:|---:|---:|---:|---:|---:|
| lights (7) | 0.276 (27.2) | 0.227 | 0.174 | **0.111** (15.7) | 0.115 | 0.127 |
| sun and sky | 0.297 (36.0) | 0.261 | **0.088** (13.6) | 0.088 | 0.088 | 0.088 |
| speculars (8) | 0.228 (13.1) | 0.228 | 0.185 | **0.056** (3.6) | 0.086 | 0.112 |
| broad wall (flat, above clip) | 0.259 | 0.123 | 0.251 | 0.251 | 0.254 | 0.254 |
| graphics, signed (+ = false boost) | −0.058 | **+0.069** | −0.053 | −0.049 | −0.053 | −0.054 |

PQ export at 1000 nits (0.64 stops of headroom): lights 0.369 → 0.168,
sun 0.422 → 0.171, speculars 0.347 → 0.117, graphics −0.061 → −0.051.

- Temporal (a lamp moving 0.4 px per frame, new noise each frame): the frame-to-
  frame change of the region error stays at 0.0004–0.0014 stops for every
  method; the recovered peak moves by at most 0.001 stops a frame.
- Ring 2–6 px outside clipped areas: no worse than today for any class
  (lights 0.023 → 0.018; sun 0.290 → 0.124).
- Map resolution: colour does not care (sun identical at ½ and ¼); the peak
  does. At full resolution, 3-px subtitle strokes get a false +0.10 stops; at
  ½ and ¼ they get nothing, but neither does a specular without a glossy lobe
  or a 3-px bulb.
- The naive blurred-mask dome is the only method that helps the flat wall,
  because it adds light wherever there is clipped area; it also adds +0.07
  (EDR) to +0.18 stops (PQ) to white graphics.

Tests: `python3 -I tools/highlight-recovery/test_hr.py` (8 tests: jump
flooding against brute force, push-pull, unclipped frame unchanged, never
darker, Gaussian peak within 25%, partial-clip hue within 10%, broad area gets
no peak, white blob on a blue surround stays near white).

## What it can and cannot recover

Can, from the SDR alone:
- The hue of a light where at least one channel is unclipped (orange lamps,
  coloured LEDs, the sky around the sun). This is the most solid gain: it is
  a constraint, not a guess.
- The brightness of such pixels, which today are pushed down the shoulder.
- A plausible peak inside clipped blobs whose surroundings fall off like a
  light (a glow, a glossy lobe), sized from the rim slope.

Cannot:
- How bright a fully clipped core really was. The Gaussian profile is a
  model; a light with a flat top (an LED panel, a window) gets a peak it did
  not have, and a very bright small source gets the same as a moderate one
  once the headroom saturates.
- A flat over-exposed surface's true level (the wall: all methods but the
  naive dome stay 0.25 stops low; the naive dome only helps by luck).
- The colour of a fully clipped core whose surroundings are another colour
  (a white light on a red wall reads as slightly red; kept at 35% of the
  surround's colour).
- A tiny white graphic against a specular without glow: they are identical
  in the SDR. The glow guard and the map resolution decide which way it
  errs.

Headroom limits everything: on a 4× EDR display the `hdr` preset leaves 0.34
stops above a clipped pixel. Recovery shapes that range; it cannot widen it.

## Fitting it into the engine (GPU plan, not built)

Same shape as the area mask (`highlightAreaCoverage*` → mean/max/tent →
sampled in the main kernel):

1. Coverage pass over the frame into a map (RGBA16F): mean linear RGB and
   `c_any`/`c_all` per cell.
2. Colour push-pull (down and up, about 2 passes per level) at ⅛ of the frame
   (colour is smooth), RGBA16F: `q.rgb`, weight.
3. Inside-distance by jump flooding at ¼, limited to the size guard's reach
   (0.12 × map height → about 7 passes at 4K); outside distance only to 4.5 px
   (one 9×9 pass).
4. One pass for rim slope and glow, a push-pull for them (can share the
   colour pyramid's dispatches), a max-pyramid lookup for `rc`, then a pass
   that writes one RGBA16F recovery map: `q.rgb` and peak stops.
5. In `transformSignalRGB`: one bilinear sample, the least-squares channel
   fit (a dozen ALU ops), the luminance fed to `toneExpand` (it becomes the
   driver luminance, next to `emissiveMix`), and the soft-capped excess added
   after the curve and before area awareness, skin protection, saturation
   compensation and the gamut step. Area awareness and `broadSurfaceSDR` then
   still hold broad areas down.

Cost estimate (not measured): about 25–35 small dispatches on maps of 130k–
520k pixels plus one full-frame read. On an M2 that is likely 0.3–0.7 ms at
4K, mostly dispatch overhead, against 0.18 ms for the area mask and a 2.36 ms
frame. Skip every pass when the dense statistics' top histogram bin is empty
(no clipped pixels), which is most frames of most content. Temporal: the maps
are rebuilt per frame; the synthetic motion test showed no flicker, but a
temporal filter on the recovery map (like the scene statistics' adaptation)
should be measured before shipping.

## Evaluating it on real pairs

The calibration scorer cannot see this: it samples 576 points per frame on
proxies 320 px wide (`PreparedEvaluationPlan.swift`, line 39), so a lamp is
one or two points and its core is averaged with its rim. A highlight metric of
its own:

- **Frames:** the Tune pairs, decoded at ≥ 960 px wide (1/4 of 4K), every
  frame the scorer uses.
- **Mask:** SDR pixels whose largest channel is ≥ 0.985 after range expansion,
  plus the band 0.93–0.985, labelled into regions (8-connected); regions
  smaller than 3 px dropped; a ring 2–6 px outside each region kept apart.
- **Per region, against the master:** (1) |log2 luminance| error with the
  frame's median error over all its clipped pixels removed (grading level per
  video is not this feature's job: the v10 spike showed a per-frame constant
  explains most of it); (2) ΔE ITP of the partly clipped band and of the core;
  (3) correlation of log luminance inside the region; (4) plateau share in
  both master and output (if the master is flat too, the region says nothing
  about the peak and is reported apart); (5) signed error on the ring.
- **Classes to report apart:** small (< 0.3% of frame) vs broad regions, and
  regions that are static over 2 s (likely graphics).
- **Arms:** off, colour only, colour + peak, at map ¼; the same on the global
  scorer to make sure nothing else moves.
- **Kill line (proposal):** colour only must cut partial-band ΔE ITP by ≥ 15%
  on Tune and Validation with no family worse by > 5%; the peak must not
  raise the centred luminance error and must improve correlation on regions
  whose master is not flat; the global scorer must not get worse by > 0.5%;
  graphics-like static regions must not get brighter on average.
- Then look at it on the 2.0× display with `O` (SDR original) next to it, as
  for area-aware highlights.

## What the Mac needs to check

1. Run the tests and the study (`python3 -I tools/highlight-recovery/test_hr.py`,
   `python3 -I tools/highlight-recovery/study.py`) to confirm the numbers.
2. If the user wants it built: Metal passes as above behind a
   `highlightRecovery` setting (default 0 = bit-identical), CPU twin in
   `HDRReference`, GPU-vs-reference test, `HDRBenchmark` at 4K and 1080p.
3. The highlight metric above on Tune pairs, colour only first.
4. Watching it on real clips: stage lights, a sunset, glossy products, and
   content with burnt-in white subtitles and logos.

## Files

- `tools/highlight-recovery/hr_core.py`: engine twin, recovery, ΔE ITP.
- `tools/highlight-recovery/synth.py`: scenes (lights, sunset, speculars,
  graphics with a broad wall).
- `tools/highlight-recovery/study.py`: study; writes `RESULTS.md`, `results.json`.
- `tools/highlight-recovery/test_hr.py`: tests.
