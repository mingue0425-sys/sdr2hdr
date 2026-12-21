# HDRWindow: the engine on one window of another app (design, 2026-11-14)

## Goal

Apply the SDR→HDR engine to one window of any app (Safari playing YouTube, a
video app, a game, Photos) without downloading or reopening its content: the
window keeps working as usual, and its picture is shown expanded on the
display's EDR headroom.

**What the user asked for (2026-11-14):** HDR on one window rather than the
whole screen; for YouTube in a browser, other apps' video, and non-video
content (games, photos) alike; a separate menu bar app; settings shared with
HDRPlayer; work only inside this folder.

**Chosen in the conversation:**
- Scope of the effect: the whole window (over a user-drawn rectangle or
  automatic video detection). Broad bright surfaces (white page backgrounds,
  light panels) stay at their SDR brightness and only smaller bright areas
  expand, through a new engine setting (below). The earlier premise that the
  existing area-aware highlights would do this was wrong: that feature removes
  at most 75% of the curve's expansion and nothing under the YouTube decode,
  whose brightness comes from the decode and the output level
  (`docs/AREA_AWARE_HIGHLIGHTS_REPORT.md`). With the shared v7 preset a white
  page would come out about 5× SDR white. On 2026-11-14 the user chose a new
  engine setting that softly limits broad bright surfaces to about 1.0–1.1×
  SDR white, off in every preset, on only in HDRWindow.
- Midtones at SDR (chosen 2026-11-14, "1 ㄱㄱ", after step 0.4 showed the
  engine lifts midtones 1.4–2.2× above SDR on screen, so a held white page
  would be darker than an unheld light grey panel): the overlay scales the
  engine's output so mid grey (code 128) comes out at its SDR luminance, and
  only what lies above it expands. The hold then works on the scaled output.
  The player is unchanged.
- Form: a menu bar app, `HDRWindow.app`, beside `HDRPlayer.app` (over a menu
  inside HDRPlayer).
- Mechanism: capture the display region the target window occupies and draw
  the processed picture in a click-through overlay at the same place (over
  capturing the window alone and ordering the overlay above it, and over a
  separate mirror window).
- Position check: on every display refresh, not on a timer.
- Settings: shared with HDRPlayer, both ways, live; outside browsers the
  decode is forced to plain BT.709.

**Assumptions (not stated by the user):**
- The display is the built-in M2 MacBook Air panel (2560×1664, 60 Hz, about
  2× EDR headroom at moderate brightness, close to 1× at full brightness).
- Screen Recording permission is acceptable, including granting it again after
  a rebuild (the app is signed ad hoc, so a new build is a new identity for
  macOS privacy settings).
- **The setting's mechanism differs from what the user approved** (a soft
  roll-off to about 1.0–1.1× on the existing mask, as skin protection does).
  Changed while writing, for review:
  - each pixel is held to its own SDR luminance instead of a common ceiling,
    because a roll-off compresses everything above the ceiling into
    1.0–1.1×, so a light grey panel and white would come out nearly equal;
  - the mask is a second one built from on-screen brightness, because the
    existing mask uses the decoded luminance and misses grey pages under the
    YouTube decode;
  - added with it: a menu toggle, an HDRWindow defaults key and an
    `HDRBenchmark` option.
- **The midtone scale is recomputed every frame**, not one number: the v5
  curve adapts to the scene, so a fixed scale would leave mid grey anywhere
  from 0.72× to 1.0× SDR (step 0.4 table v2). Per frame it is about 0.59–0.82
  for v5 and 0.55–0.56 for v6/v7.

## Success criteria

Measured and reported; 1–5 gate the work, 6 is the user's judgement.

1. **Alignment.** With the window still, the overlay is within 1 pixel of the
   window's content (checked by capturing the screen with and without the
   overlay on a test pattern window).
2. **Latency.** From the capture's frame time to presentation, median at most
   2 frames (33 ms at 60 Hz), from `SCStreamFrameInfo` display times and the
   display link's presentation times.
3. **GPU cost.** At most 3 ms per frame for a full-screen-sized window
   (2560×1664), release build, with the broad-surface setting on. The setting
   alone adds at most 0.5 ms at 3840×2160 in `HDRBenchmark`.
4. **White pages.** With the shared settings (each preset and decode the
   overlay can use), the midtone scale on, and the overlay's broad-surface
   setting at 1, mid grey (code 128, in a broad or a small area) comes out
   within 2% of its SDR luminance, and the engine
   output of a white area covering at least a quarter of the window (code 255)
   is within 2% of SDR white (1.0), and a light grey panel (code 242) within
   2% of its own SDR luminance, so the order of white and grey is kept. A
   small white spot (40×40 pixels on a dark background, away from broad
   surfaces) still comes out at least 1.5× SDR white. Checked in tests on the
   CPU reference and the GPU, and on screen by capturing a test page.
   The same test page also has a full-width white bar 2% of the window high
   and white text on a dark background; they are expected to expand (below
   the size floor in the known limits) and their values are reported, not
   gated, so the user sees what thin white UI does.
5. **HDR already on screen.** Playing an HDR video in Safari turns the
   effect off within 3 frames, so the original HDR shows.
6. **By eye**, on the user's display: Safari YouTube, a video app and Photos
   each show the effect without looking wrong.

Existing suites keep passing (HDRCoreTests 195, HDRPlayerTests 151,
HDRCalibrationTests 238 as of 2026-11-14), and with the new setting at 0 the
engine's output is bit-identical to before (no preset, player or calibration
result changes).

## Step 0: probe before building (throwaway)

Four questions decide details below. A small probe answers them first; its
code is not kept.

1. **Excluding the overlay from the capture.** Does
   `SCContentFilter(display:excludingWindows:)` with the overlay's `SCWindow`
   keep it out on this macOS, and does `NSWindow.sharingType = .none` alone?
   The design uses whichever works; if only the filter works, the overlay must
   exist (and be listed by `SCShareableContent`) before the stream starts.
2. **HDR capture format.** With `captureDynamicRange = .hdrLocalDisplay`
   (macOS 15+), which pixel formats and colour spaces does the stream deliver,
   and are values above 1.0 present for an HDR video in Safari?
3. **Captured code values versus the video's code values.** The YouTube decode
   was fitted on the SDR file's code values. Safari and other players convert
   BT.709 video into the display's colour space, so the captured sRGB values
   may differ from the file's codes, most in the shadows. Play a known SDR
   file (an existing `.build/youtube` download) in QuickTime and in Safari,
   capture it, and compare the captured values with the file's decoded codes
   at matched frames. Outcomes:
   - equal within 1–2 codes: tag the capture BT.709 and use the decode as is;
   - a consistent curve: invert it in the conversion kernel (a 256-entry table,
     fitted from the probe, stored as a file in `dataset/analysis/`);
   - inconsistent between apps: stop and report; the YouTube decode would then
     be off in browsers and the design changes.

   **Result (2026-11-14, `.build/tmp/hdrwindow-probe/results.json`):**
   inconsistent. Safari shows BT.709 video with a gamma of about 1.97
   (code 128 → 139 on screen, +11.7 at most, 0 and 255 kept); QuickTime does
   the same in the midtones but lifts black to 3 and puts white at 251
   (Safari against QuickTime: 6.5 codes at most, near code 18). The user chose
   (2026-11-14, "1") **no table**: the captured codes are used as they are,
   tagged BT.709. With the midtone scale, a window's midtones come out as the
   screen already shows them, in every app, and UI, photos and games are not
   distorted by a video correction. Cost: the YouTube decode sees video
   midtones up to about 11 codes brighter than the file's, so highlights in a
   browser start expanding about 10 codes earlier than in HDRPlayer.

   **Capture format and white level:** half-float RGBA
   (`kCVPixelFormatType_64RGBAHalf`) with `captureDynamicRange =
   .hdrLocalDisplay` and `colorSpaceName = extendedLinearSRGB` gives linear
   EDR values: **SDR white reads 1.0** (Safari's ramp white 0.996), and HDR
   content goes above it up to the display's current headroom, tone-mapped
   by macOS into whatever headroom is available at that moment (an EDR 2.0
   patch read 1.0 and an EDR 1.0 patch 0.71–0.79 while the headroom was still
   rising). The conversion uses the values as they are, and the
   HDR-presence threshold is 1.02. (A first reading of the probe took SDR
   white to be 1/headroom; the first self-test run, 2026-11-14, disproved it:
   scaling by the headroom made the overlay's own target look like HDR.) The
   10-bit PQ format of the `.captureHDRStreamLocalDisplay` preset is not
   used. Overlay exclusion: both the content filter and
   `sharingType = .none` is used (no ordering constraint at stream start).

4. **Where the engine first makes a surface brighter than SDR.** On the CPU
   reference (no screen needed), tabulate `E(code)`, the engine's on-screen
   luminance before the hold, against `S(code)`, the SDR luminance, for
   neutral codes 0–255, for `calibrated-v5` with the plain decode and v6 and
   v7 with the YouTube decode; stored in `dataset/analysis/`. Let `c₀` be the
   lowest code from which `E > S`. The hold's brightness window must start at
   or below `S(c₀)`: a broad grey surface just below the window keeps `E`,
   one inside it is pulled to `S`, and if `E > S` there a grey panel would
   come out brighter than a white one. Outcomes:
   - `c₀` at or above about code 190 (`S` ≈ 0.5) in every case: set the
     window's lower edge to `S(c₀)` or below (replacing the 0.55 in the engine
     section) and keep the design;
   - lower: report the table. Holding all broad surfaces from that code up
     also holds mid-grey ones, so the effect would remain only on small
     areas and on dark content; the user decides before building.

   **Result (2026-11-14):** `c₀` was 1 (v5) and 12 (v6/v7) in every scene
   (`dataset/analysis/broad-surface-hold-table-v1.json`); the engine lifts
   code 128 to 1.4× (v5) and 1.8× (v6/v7) its SDR luminance and code 192 to
   1.5× and 2.2×. The user chose the midtone scale (engine section, item 0).
   Second pass (`broad-surface-hold-table-v2.json`, `HDRSample
   --hold-table-anchored`): with the per-frame scale, the held luminance of a
   fully covered uniform surface,
   `w = smoothstep(0.30, 0.70, smoothstep(low, high, S))`, never decreases as
   the code rises, in every case and scene, for `low`/`high` = 0.15/0.60
   (smallest step 0.0027 per code, v5 on the criterion-4 scene). Wider or
   later windows fail for v5: 0.25/0.75 on a white page, and every window
   from `low` = 0.30. The window is set to 0.15/0.60. A uniform surface
   starts being held at about code 152 (`S` ≈ 0.31) and is fully held from
   about code 176 (`S` ≈ 0.44); with the scale, those codes are within 12% of
   their SDR luminance before the hold.

Also measured in the probe: the cost of reading one window's frame through
`CGWindowListCreateDescriptionFromArray` (expected under 1 ms; if it is more
than 2 ms, report before continuing) and whether live changes another process
makes to `UserDefaults(suiteName: "local.sdr2hdr.HDRPlayer")` reach a
key-value observer in this process.

## Engine change: SDR midtones, and broad bright surfaces kept at SDR

Two new settings, both off in every preset and set only by `HDRWindow`; the
player exposes neither. With both off the output is bit-identical to before.

0. **Midtone scale.** `HDRConfiguration.sdrMidtoneAnchor: Bool` (default
   false; HDRWindow always sets it, no menu item). Every frame the processor
   computes `g = min(S(128/255) / E₁₂₈, 1)`, where `E₁₂₈` is the luminance
   `HDRReference.process` gives a neutral code-128 pixel with the frame's
   own inputs: the configuration with both new settings off, the frame's
   resolved transfer function, the temporal adaptation and scene statistics
   encoded into that frame (`nil` statistics when they are not valid, as the
   kernel treats them). `g` multiplies the output level the kernels already
   take (`HDRShaderParameters.outputLevel`), so it acts where the YouTube
   output level does: before skin protection (whose ceiling keeps its
   on-screen meaning), with the saturation compensation still in curve units,
   and with the output ceiling scaled by `g`. No kernel changes for it.
   `HDRReference.process` applies the same `g` from its own arguments.
   `HDRProcessor.lastSDRMidtoneScale` (1 when off) reports the value of the
   latest frame; the overlay's presentation uses
   `effectiveOutputCeiling × lastSDRMidtoneScale` as its mastering headroom,
   so highlights are mapped onto the display from their real peak (about
   2.8× SDR white for v7 instead of 5×).

A second setting, `HDRConfiguration.broadSurfaceSDR` (0…1, default 0). Every
preset keeps 0; only `HDRWindow` sets it (1 by default, a menu toggle). It is
independent of the midtone scale.

What a pixel's "SDR luminance" means here: the luminance the pixel has when
shown as SDR on this Mac, `S = dot(sRGB EOTF(signal RGB), BT.709 luma)`, with
SDR white = 1.0 in EDR units. It is computed from the engine's input codes,
whatever decode the preset uses, because the question is what the window looks
like without the overlay, not what the decode makes of it.

1. **A second, display-referred bright-area mask.** Same size and filter chain
   as the area-aware mask (68 rows; 4×4 points per cell, 5×5 mean, 7×7
   maximum, 3×3 tent), but each point's brightness is
   `smoothstep(0.15, 0.60, S)` instead of the decoded-luminance test (the
   window set by step 0.4). The
   existing mask is decoded-linear: under the YouTube decode a code-242 grey
   decodes to roughly 0.7 (estimated from the HLG inverse, not measured) and
   barely counts, so a grey page would not be found.
   The existing mask and the area-aware feature are unchanged. Built only when
   the setting is above 0; with both features on, both masks are built. Two new
   textures per output in the pool, beside the existing pair.
2. **The hold, per pixel**, in `transformSignalRGB` and `HDRReference.process`,
   after the output level (with the midtone scale when it is on) and skin
   protection (on-screen units), before the saturation compensation: with
   `w = broadSurfaceSDR × smoothstep(0.30, 0.70, mask)` and `E` the
   luminance so far,
   `E' = E − w × max(E − S, 0)`, and the gain is scaled by `E' / E`. A pixel
   is only ever made darker, never below its SDR luminance. Dark text on a
   white page comes out at the lower of `E` and `S`: untouched where
   `E ≤ S` (v6/v7), pulled to its SDR luminance where the curve lifts it
   (v5 with the midtone scale lifts near-black to 1.2–2.4× `S`). For a fixed `w` the result is
   increasing in the pixel's brightness, so tones keep their order inside one
   surface; `w` varies smoothly across a surface's edge (the tent and the
   bilinear sample), so there is no hard rim. Between different broad
   surfaces `w` itself depends on brightness, so order there is not automatic:
   step 0.4 places the window, and a test checks that the output of a uniform
   broad surface does not decrease as its code rises.
3. **Display mapping.** The presentation shader leaves values up to 1.0 alone
   (`EDRDisplayMapper`), so a held white page shows at exactly the brightness
   it has without the overlay.

Where it touches: `HDRConfiguration` (both fields, range check in
`validated()`), `HDRProcessor.makeShaderParameters` (per-frame `g` into
`outputLevel`, `lastSDRMidtoneScale`),
the `SDRToHDRParameters` twins in `MetalContext.swift` and `SDRToHDR.metal`,
three new coverage kernels (NV12, P010, BGRA) beside the existing
`highlightAreaCoverage*` ones, a second mask texture on all nine conversion
kernels (realtime, guided and debug, each for NV12, P010 and BGRA), the mask
encoding and pool in
`HDRProcessor.swift`, `HDRReference` (mask and hold), and a
`--broad-surface-sdr <0…1>` option in `HDRBenchmark` for criterion 3.

Known limits:
- **Size floor.** The mask has 68 rows, and its 5×5 mean gives a full-width
  strip `t` rows thick the value `t/5`. A strip thinner than 1.5 rows (2.2%
  of the window height, 37 pixels on a 1664-pixel window) is not held at all,
  and it takes 3.5 rows (5.1%, 86 pixels) to be held fully. Thin white UI
  (search fields, gutters between thumbnails, thin toolbars, white text in
  dark mode) therefore expands towards the display's peak.
- **Reach.** The 7×7 maximum carries `w` about 6% of the window height beyond
  a broad surface. A small highlight that close is held with it, and so is
  the edge of a video playing on a light page: there the video's highlights
  are pulled towards SDR in a band about 6% of the window wide. With the
  midtone scale its midtones are already at SDR, so the band shows only on
  highlights.
- **Temporal.** The mask has no temporal filter, and the hold acts on the
  whole on-screen value (a change of 0.1 in `w` can move a white pixel by
  about 0.2× SDR white under v7 with the scale), so it is more sensitive to
  mask changes than the area-aware feature. The midtone scale follows the
  processor's smoothed scene statistics; under v5 it moves between about
  0.59 and 0.82 as the scene changes, so the overlay's white peak moves
  between about 3.8× and 5.3× (v6/v7 stay within 2%). Measured, not gated:
  the calibration tool's flicker and highlight-pumping metrics on three
  cached clips, scale and hold off, and both on, reported with the work.
- **The overlay is darker than the player** below the highlights: with the
  same preset, a video's midtones in the overlay are at SDR, in HDRPlayer
  1.4–2.2× above it. Intended (the window should look like itself, with
  highlights expanded), and noted in the report.
- A broad bright area inside a video (sky, a lit wall) is also held at SDR,
  which is the intent.
- No correction table (step 0.3): `S` is computed from the captured codes,
  which are the screen's own, so "kept at SDR" means exactly as the screen
  showed it.
- **Headroom changes.** While the display's headroom is rising, macOS
  tone-maps HDR content into the headroom available, so an HDR picture may
  read below its final level for a moment; HDR detection uses the
  threshold 1.02 and is unaffected for SDR content.

## Components

New executable target `HDRWindow` (`Sources/HDRWindow/`), depending on
`HDRCore` and `HDRPlayerKit`. Assembled into `HDRWindow.app` in the repository
root by `scripts/make-hdrwindow-app.sh` (same pattern as
`make-hdrplayer-app.sh`: release build, ad hoc signature, `LSUIElement` so
there is no Dock icon). Logic that can be tested without a screen lives in
`HDRPlayerKit` (`Sources/HDRPlayer/WindowOverlay/`), so `HDRPlayerTests`
covers it.

| unit | does | depends on |
|---|---|---|
| `WindowTracker` | given a `CGWindowID`, reads its frame and on-screen state; a state machine: tracking → moving → settling (150 ms) → tracking, and hidden (minimised, other Space, closed) | CoreGraphics |
| `OverlayGeometry` | converts CoreGraphics global rectangles (top-left origin) to AppKit screen rectangles and to capture source rectangles in display points and pixels; picks the display that holds most of the window | CoreGraphics |
| `RegionCapture` | one `SCStream` on that display, `sourceRect` = the window's rectangle, native pixel size, cursor off, overlay excluded (step 0.1); restarts or updates its configuration when the rectangle settles; delivers frames with their display time | ScreenCaptureKit |
| `CaptureConversion` | one Metal kernel: captured linear half-float pixels (SDR white = 1.0) → an sRGB 8-bit BGRA `CVPixelBuffer` tagged BT.709 (step 0.3: no table), and counts pixels above 1.02 × SDR white | Metal |
| `HDRPresence` | hysteresis on that count: HDR present after 3 consecutive frames with more than 0.1% of pixels above 1.02 × SDR white; absent again after 1 s without | – |
| `SharedPlayerSettings` | reads and writes HDRPlayer's four keys (`HDRPlayerPreset`, `HDRPlayerSDRTransfer`, `HDRPlayerSkinProtection`, `HDRPlayerAreaHighlights`) in the `local.sdr2hdr.HDRPlayer` domain, with the player's own parsing (`PlayerOptions`); notifies on outside changes | Foundation |
| `OverlayRenderer` | an `HDRProcessor` and the player's `HDRPresentationRenderer`, `EDRHeadroomSmoother` and display capabilities, in its own borderless, transparent, click-through window (`ignoresMouseEvents`, all Spaces, full-screen auxiliary) with a `CAMetalDisplayLink` | HDRCore, HDRPlayerKit |
| `MenuBarController` | the status item and its menu | AppKit |

`HDRMetalView` is not reused: it is bound to `PlaybackController`. The
overlay's view repeats its EDR layer setup (about 100 lines) rather than
reworking the player's 1,300-line controller for a second frame source.

## Data flow

1. The user picks a window from the menu (`SCShareableContent` windows, on
   screen, not this app's, listed as "app — title").
2. `RegionCapture` starts on the window's display with the window's rectangle.
3. Each captured frame goes through `CaptureConversion`. Its count feeds
   `HDRPresence`; its buffer replaces the pending input.
4. On each display link update, before drawing:
   - `WindowTracker` reads the frame. If it differs from the capture's
     rectangle, the overlay is hidden for this frame and the tracker enters
     moving; after 150 ms without change the capture and the overlay take the
     new rectangle, and the overlay is shown again with the first frame of the
     new size.
   - If HDR is present, or the display has no current EDR headroom, or the
     window is hidden, nothing is drawn and the overlay is hidden.
   - Otherwise the newest input goes through `HDRProcessor` (the shared
     settings resolved for this window, plus `sdrMidtoneAnchor = true` and
     `broadSurfaceSDR`) and the presentation shader (mastering headroom as in
     the engine section, item 0) into the overlay, in one command buffer, as
     in the player.
5. With no new frame (the stream sends none while the picture is unchanged)
   the last processed frame stays.

## Settings

- Shared with HDRPlayer, both ways: preset, SDR decode, skin protection,
  area-aware highlights. Upscaling is not used by the overlay.
- A change in either app reaches the other while it runs. HDRPlayer gains an
  observer on its four keys that applies an outside change as if made in its
  settings window (`applySDRTransfer`, preset and toggle paths), and
  `HDRPlayer.app` is rebuilt.
- **Outside browsers the decode is plain BT.709.** For any app whose bundle
  identifier is not in the browser list, `HDRWindow` uses
  `bt709InverseOETFSceneLinear` regardless of the shared decode, without
  writing that back; the preset then resolves as it does in the player
  (`HDRPresetResolver.configuration(for:decode:)`: v6/v7 → v5). Browser list:
  `com.apple.Safari`, `com.apple.SafariTechnologyPreview`,
  `com.google.Chrome`, `company.thebrowser.Browser`, `org.mozilla.firefox`,
  `com.microsoft.edgemac`, `com.brave.Browser`, `com.naver.Whale`.
- The menu shows the decode actually in effect for the current window.
- **Not shared:** the broad-surface setting (`broadSurfaceSDR`, on = 1 by
  default, off = 0) is the overlay's own, stored in HDRWindow's defaults
  domain under `HDRWindowBroadSurfaceSDR`. The midtone scale is always on in
  the overlay and is not a setting.

## Menu

- 창 선택 ▸ (the window list; the current one checked)
- 효과 켜기/끄기
- 프리셋 ▸, SDR 디코드 ▸, 피부 보호 ▸, 넓은 밝은 영역 억제 ▸ (shared values)
- 넓은 흰 면 SDR 유지 (the overlay's own toggle, on by default)
- Status line: the effect's state and why it is off when it is (HDR on screen,
  no EDR headroom, window hidden, moving, no permission), and the median
  latency and GPU time
- 화면 기록 권한 열기… (when permission is missing)
- 종료

## Errors and edge cases

| case | behaviour |
|---|---|
| no Screen Recording permission | the window list is empty; the menu offers to open System Settings (`CGRequestScreenCaptureAccess`) |
| HDR already on screen | overlay hidden (step `HDRPresence`) |
| display has no current EDR headroom | overlay hidden, not the player's safe SDR fallback; status says so |
| window minimised or on another Space | overlay hidden, capture paused |
| window closed | effect off, status says so |
| stream stopped by the system | restart once; if it stops again, effect off with the error in the status |
| window across two displays | only the display with most of it is covered (a limit) |
| window goes full screen | the tracker sees the new frame; the overlay follows into the full-screen Space |
| engine or conversion error | overlay hidden, error in the status |

## Tests (written first)

Engine (`HDRCoreTests`):
- `broadSurfaceSDR = 0` and `sdrMidtoneAnchor = false`: output bit-identical
  to the current engine on the existing fixtures, every input format.
- The midtone scale on the CPU reference: code 128 within 2% of `S(128)` for
  every case and scene; `g ≤ 1`; skin protection's ceiling unchanged in
  on-screen units. On the GPU: a uniform code-128 frame within 2% of
  `S(128)` after the processor has settled (static-curve copies for exact
  parity, the real presets for the 2% check), and `lastSDRMidtoneScale`
  equal to the reference's `g` for the statistics that frame used.
- The hold on the CPU reference: white and code-242 grey surfaces within 2% of
  their SDR luminance, the 40×40 spot at least 1.5×, dark text unchanged, for
  `calibrated-v5` with the plain decode and v6/v7 with the YouTube decode
  (criterion 4); monotonic in brightness for fixed mask values; never below
  `S`.
- Uniform broad surfaces, codes 0–255 in steps of 5, whole-frame on the CPU
  reference: output does not decrease as the code rises, for the same presets
  and decodes.
- The display-referred mask: CPU reference against the GPU kernels (NV12,
  P010, BGRA), same tolerance as the existing area-mask parity tests.
- GPU against CPU reference for whole frames with the setting at 0.5 and 1.
- `validated()` rejects values outside 0…1.

Without a screen or permission (`HDRPlayerTests`):
- `WindowTracker`: injected frame sequences with timestamps: still → moving →
  settled after 150 ms → shown; minimised, other Space and closed → hidden.
- `OverlayGeometry`: global → AppKit and → capture rectangles on 1× and 2×
  displays, two-display layouts, choice of display for a straddling window.
- `HDRPresence`: 3 consecutive frames to turn on, 1 s to turn off, no
  flapping on alternating frames.
- `SharedPlayerSettings`: reads the player's values, writes them back,
  forces plain decode outside browsers without writing it, preset resolution
  matches the player's.
- `CaptureConversion` (GPU): known half-float inputs → expected BGRA codes
  and count, against a CPU reference (`MetalTestSupport`).

With permission (skipped without it): a test window with a pattern as the
target, end to end, checking alignment and that the overlay is not in its own
capture.

## Out of scope

- Several windows at once.
- A user-drawn rectangle or automatic detection of the video area.
- Upscaling.
- Recording or saving the processed picture.
- Changing what HDRPlayer does, beyond observing the shared settings; the
  player does not get the broad-surface setting.
- Tuning the hold's constants (brightness window, 0.30/0.70 breadth) or the
  midtone scale's anchor code (128) on data beyond step 0.4; the by-eye check
  (criterion 6) may adjust them, re-running `--hold-table-anchored` first.
