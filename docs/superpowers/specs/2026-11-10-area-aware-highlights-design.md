# Area-aware highlights: design (2026-11-10)

## Goal

Make converted video read as HDR rather than as brighter SDR, on the display the
user actually has: a MacBook Air M2 with at most 2.0× EDR headroom, watched
through HDRPlayer.

The HDR look comes from the contrast between small light sources and the broad
bright surfaces around them. Today every tone-curve revision is a function of a
pixel's own luminance only, so a white wall and a lamp of the same code value
get the same expansion. With 2.0× headroom the presentation stage then squeezes
both into the same narrow range. Skin highlight protection was a colour-specific
patch for this general problem.

**What the user asked for:** upgrade "the technique that makes it look HDR";
work only inside this folder; stop and ask if new videos are needed.
**Assumption:** the main viewing path is HDRPlayer on the built-in display.

## Success criteria

1. With the feature off, output is bit-identical to today on every kernel.
2. A small bright spot keeps its full expansion; a broad bright surface of the
   same code value is expanded clearly less; there is no bright or dark band
   along the edge of the broad surface.
3. Added cost at 3840×2160 is at most 0.5 ms per frame on the user's Mac
   (`HDRBenchmark`).
4. On Tune/Validation (Frozen stays sealed), the family-balanced objective with
   the feature on is reported against off. A family more than 2% worse is
   reported to the user with the visual sheets; it does not block the player
   default by itself, because the objective measures fidelity to a master and
   this feature targets the look on a 2.0× display.
5. The user confirms the look on side-by-side sheets from Tune clips.

## Mechanism

### Bright-area mask

A small single-channel texture, built every frame from the same input frame,
in the same command buffer, before the main kernel.

- **Size:** 68 rows; columns = `round(68 × width / height)`, clamped to 16…256.
  One cell is about 1.5% of the frame height at any resolution.
- **Pass 1, coverage.** Each cell reads a 4×4 grid of points inside its source
  rectangle. Each point is decoded exactly as in the main kernel (range,
  matrix, declared transfer, linearization) to linear luminance `y`, and
  contributes its brightness weight
  `b(y) = smoothstep(s + 0.25(1 − s), s + 0.60(1 − s), y)`,
  where `s` is the curve's `shoulderStart` (0.68 − 0.20 × contrastStrength).
  The cell value is the mean of the 16 weights.
- **Pass 2, mean.** 5×5 box mean of pass 1 (edge-clamped). A region must cover
  several cells (about 5% of frame height or more) to reach a high value.
- **Pass 3, spread.** 7×7 maximum of pass 2, then a 3×3 tent blur. The maximum
  carries the interior value of a broad surface out to its edge, so edge pixels
  are treated like interior pixels and no rim appears.

Passes 2 and 3 may be merged if the result is identical.

### Applying it

In `transformSignalRGB`, after the tone curve (and gain guidance), before skin
protection:

```
m        = mask sampled bilinearly at the pixel
w        = smoothstep(0.30, 0.70, m)                 // how broad
knee     = s + 0.25(1 − s)                           // where "bright" begins
K        = toneExpand(knee)
if y > knee:
    reduced  = K + (expanded − K) × (1 − awareness × 0.75 × w)
    expanded = min(expanded, max(reduced, y))
gain     = expanded / y
```

- Only the expansion above the knee is reduced. Pixels at or below the knee
  are bit-identical; the result is continuous at the knee, keeps the curve's
  order, and never goes below the unexpanded luminance `y`.
- *Revised 2026-11-10 during implementation.* The first version multiplied the
  whole added expansion by `1 − awareness × 0.75 × w × b(y)`. A test showed
  that this inverts tone order inside a broad surface (code 0.89 came out
  darker than 0.87), because `b` rises faster than the curve. The knee form
  above replaces it. The maximum in pass 3 is 7×7 rather than 5×5, so a border
  that falls inside a mask cell still sees a full interior value.
- A small specular has low `m`, so `scale = 1`: unchanged from today.
- A specular lying inside or within about 6% of frame height of a broad bright
  surface is attenuated with it. Accepted.
- The constants 0.25/0.60 (brightness), 0.30/0.70 (breadth) and 0.75 (maximum
  reduction) are initial values. They are tuned on Tune clips only.
- All transitions are smoothsteps, so a region that grows or shrinks changes
  its scale gradually. No temporal filter in this version.

## Configuration

- `HDRConfiguration.highlightAreaAwareness: Float`, 0…1, default 0.
- Every calibration preset, including `calibrated-v5`, keeps 0. Existing
  results stay valid.
- At 0 the processor skips the mask passes, binds a 1×1 placeholder texture,
  and the kernels do not sample it.
- `SDRToHDRParameters` gains `highlightAreaAwareness` at the end of the struct
  (Swift mirror updated in the same order).
- `HDRCalibrate` gains `--highlight-area-awareness <0…1>` so `v4-run
  --stop-before-frozen` can compare on against off.

## Player

- `--area-highlights off|weak|on` → 0 / 0.5 / 1. Default `on`.
- Settings window: one row with the same three choices (Korean label).
- **`O` key: SDR original.** Toggles between the converted picture and the
  source shown as plain SDR (standard decode, no expansion, nothing above SDR
  white). `B`, `6`, `7`, `Y` keep their meaning. The on-screen help line lists
  the new key.

## Components

| unit | change |
|---|---|
| `Sources/HDRCore/Shaders/SDRToHDR.metal` | mask kernels for NV12, P010, BGRA; mask texture argument and the scale step in all nine conversion kernels |
| `Sources/HDRCore/MetalContext.swift` | pipelines for the mask kernels |
| `Sources/HDRCore/HDRProcessor.swift` | mask textures per output slot, pass encoding, placeholder texture, parameter |
| `Sources/HDRCore/HDRConfiguration.swift` | the setting, validation, Codable default |
| `Sources/HDRCore/HDRReference.swift` | CPU mirror of the mask and the scale step |
| `Sources/HDRCalibrate`, `Sources/HDRCalibration` | the calibration flag and its record in run metadata |
| `Sources/HDRPlayer` (`PlayerOptions`, `HDRMetalView`, `PlaybackController`, settings window) | option, `O` key, settings row |
| `Tests/HDRCoreTests/AreaAwareHighlightTests.swift` | new |
| `Tests/HDRPlayerTests/PlayerLogicTests.swift` | option parsing, original toggle |

The mask is an internal detail of `HDRProcessor`: callers set one number and
get the same output texture as before.

## Tests (written first)

1. Awareness 0: output of every kernel family equals the current output bit for
   bit on the existing fixtures.
2. Small spot (about 0.5% of frame height) at code 1.0 on mid grey: output
   luminance equals the awareness-0 output within float tolerance.
3. Broad surface (half the frame) at code 1.0: output luminance is
   `K + (expanded − K) × 0.25` within tolerance at awareness 1.
4. Edge: along a row crossing the border of the broad surface, luminance inside
   the surface is flat within 2% up to the border (no rim).
5. Mid grey and dark pixels next to the broad surface are unchanged.
6. GPU output matches the CPU reference for NV12, P010 and BGRA.
7. The scale is monotonic in region size (regions of increasing size never get
   brighter).
8. Player: option parsing; `O` toggles and restores the previous configuration.

## Evaluation

1. `swift test` with the repo's cache flags; all existing tests stay green.
2. `HDRBenchmark` at 1080p and 4K, on against off.
3. `v4-run --stop-before-frozen` on Tune/Validation, on against off, with
   `HDR_PROXY_CACHE_DIR` set. Report per-family ratios and the pair guardrail.
4. Side-by-side sheets (off | on) from Tune clips, rendered offscreen into
   `.build/tmp`, shown to the user.

No Frozen media is opened. No download is needed.

## Out of scope

- A better compression curve for the 2.0× display in `Presentation.metal`.
  Decide after seeing this feature's effect.
- Promoting the feature into a production calibration preset. That needs a
  Frozen evaluation and separate approval.
- Temporal filtering of the mask, unless the sheets or playback show flicker.
- Any change to skin highlight protection or its ceilings (0.9 / 0.65).
