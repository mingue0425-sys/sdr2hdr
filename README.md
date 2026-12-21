# HDRCore

Reusable macOS/Apple Silicon SDR-to-HDR tone-expansion core.

Engineering status: **EXPERIMENTAL**. See the [September engineering audit](docs/ENGINEERING_AUDIT_2026_09_11.md)
for reproduced defects, fixes, verification, and remaining color/holdout limits.
The default preset name does not constitute a production-readiness claim.
The [SDR input policy and proxy PTS report](docs/SDR_INPUT_POLICY_AND_PTS_FIDELITY_REPORT.md)
records the versioned SDR transfer interpretation and source-PTS proxy changes.
The [open-content V4 calibration report](docs/OPEN_CONTENT_V4_CALIBRATION_REPORT.md)
records the one-use Virgin Frozen result (VIRGIN_FROZEN_FAIL: +3.48% over V2,
below the 5% gate). The [robustness study report](docs/ROBUSTNESS_STUDY_REPORT.md) measures V4 on
noisy, compressed, upscaled and banded SDR and documents the opt-in
noise-gated gain guidance (`--gain-guidance noise-gated`). Next steps and the
evidence behind them are in [improvement research notes](docs/IMPROVEMENT_RESEARCH_NOTES.md).
The [open-content v2 Frozen result](docs/OPEN_CONTENT_V2_FROZEN_RESULT.md) records the second
one-use Virgin Frozen evaluation (PROMOTE_CALIBRATED_V4: +23.07% over V2), which made
`calibrated-v5` the default preset. Since 2026-11-11 the player's own default is
`calibrated-v6-youtube` under its YouTube decode (and v5 under any other decode); the
tools' default (`HDRPresetResolver.productionDefault`) is still v5.
`calibrated-v7-youtube` (2026-11-14, opt-in) adds a fitted correction of that decode and beats v6
by about 5% on a one-shot Test ([report](docs/YOUTUBE_4K_V7_PRESET_REPORT.md)).
The [open-content v2 dataset](docs/OPEN_CONTENT_V2_DATASET.md) adds a new,
unexposed Virgin Frozen holdout and rebalances Tune across grading styles.
The [development roadmap](docs/DEVELOPMENT_ROADMAP.md) orders the next steps:
the decision protocol first, then a shape-only objective, then algorithm candidates.
The [v2 policy comparison](docs/OPEN_CONTENT_V2_POLICY_COMPARISON.md) records why the new holdout
stays sealed: no variant passes the leave-one-family-out gate (broadcast HLG vs streaming highlight shape).

The core deliberately stops at a GPU HDR frame:

```text
AVFoundation / VideoToolbox / ScreenCaptureKit
        -> CVPixelBuffer
        -> CVMetalTextureCache
        -> Metal transform + sparse temporal proxy dispatches
        -> RGBA16Float BT.2020 HDR texture
```

It does not decode, display, encode, or save video.

## API

```swift
let processor = try HDRProcessor(
    device: MTLCreateSystemDefaultDevice()!,
    configuration: .hdr
)

try processor.prepare(width: 1920, height: 1080)

let frame = try processor.process(
    pixelBuffer: pixelBuffer,
    timestamp: presentationTime,
    commandBuffer: commandBuffer
)
// Encode/commit commandBuffer in the caller's GPU schedule.
// frame.texture is RGBA16Float and remains exclusively leased while `frame`
// (or a copy) is retained, and at least through command completion.
```

`HDRProcessor.update(configuration:)` changes only constants. Metal libraries and pipeline
states remain persistent. The output pool has three reusable textures per
stream size so up to three command buffers can be in flight without a new
texture allocation.

## Color behavior

NV12 `420v` and `420f`, 10-bit bi-planar video/full-range P010, and `32BGRA` are supported. CoreVideo attachments for
primaries, transfer function, and YCbCr matrix are inspected independently.
Incomplete metadata is rejected; a fallback is used only when all applicable
attachments are absent.

The GPU path performs:

```text
NV12 Y'CbCr -> BT.709/601/2020 RGB signal
             -> SDR inverse transfer (BT.709, sRGB, gamma, or linear)
             -> linear-light luminance tone expansion
             -> luminance-preserving gain and shadow protection
             -> saturation compensation
             -> BT.709 linear RGB to BT.2020 linear RGB
             -> gamut/range compression
             -> EDR linear encoding or ST.2084 PQ encoding
```

EDR output uses linear extended RGB where `1.0` is `paperWhiteNits` and
`masteringHeadroom = peakNits / paperWhiteNits` describes the content signal.
This mastering-domain limit is deliberately independent of the current
physical display headroom. PQ output uses absolute luminance normalized to the
ST.2084 10,000-nit reference.

### SDR input interpretation policy

BT.709-tagged SDR can be linearized two ways, and they are not
interchangeable. `HDRConfiguration.sdrTransferInterpretation` makes the choice
explicit and versioned:

| Policy | Stable identifier | Decode |
|---|---|---|
| `.bt709InverseOETFSceneLinear` (default) | `bt709-inverse-oetf-scene-linear-v1` | inverse BT.709 camera OETF (scene-linear) |
| `.bt1886DisplayReferred` | `bt1886-display-eotf-gamma2.4-lb0-v1` | BT.1886 reference EOTF, Lb = 0 (`V^2.4`) |

The policy rewrites only the BT.709/BT.2020 SDR transfer tag. sRGB, explicit
gamma, and linear tags are unambiguous and are decoded as tagged under either
policy. The same choice reaches the Metal shader, `HDRReference`,
`HDRFrame.metadata.sdrTransferInterpretation`, debug diagnostics, and
`OfflinePixelSampler.linearLumaGrid(..., sdrTransferInterpretation:)`.

Every preset, including the production default, keeps the historical
inverse-OETF convention, so existing output does not change. The default
inverse-OETF convention does not guarantee faithful reproduction of
display-mastered SDR, including the neutral SDR fallback. BT.1886 is an
explicit opt-in (`--sdr-transfer bt1886` in `HDRPlayer` and `HDRSample`). A
preset may adopt it only after a calibration rebase that records the policy
identifier.

### SDR renditions of YouTube HDR uploads

When an upload is HLG HDR, YouTube also serves an SDR rendition. That SDR file
is YouTube's automatic conversion, not a separate grade.
`--sdr-transfer youtube-hlg-v2` inverts that conversion: a 17-knot curve back
to the HLG signal, then the HLG inverse OETF with a luminance OOTF.

Results against YouTube's own HLG rendition (open-content v2, round 7):

| family | error / V2, default decode | error / V2, `youtube-hlg-v2` |
|---|---:|---:|
| KBS uploads | 0.905 | 0.384 |
| other uploaders (fancam) | 0.824 | 0.430 |
| fancam, Validation pairs only | 0.900 | 0.545 |

- The fancam pairs are other uploaders and were never used to fit the curve.
- The absolute level is within about 6% of the HDR rendition (median level gain 0.93–0.95). The default decode is 20–30% too dark.
- Use the flag only for such renditions. An upload that is SDR at the source has no HDR original, and the curve does not apply to it.

YouTube serves VP9 or AV1, usually in WebM. AVFoundation does not open WebM,
and decodes VP9 only after the process registers the system VP9 decoder
(`SupplementalVideoDecoders`; hardware on an M2, 3840x2160 60 fps at over
200 fps, 8-bit and 10-bit). The M2 has no AV1 decoder. `HDRPlayer` prepares
such an input once, then plays it:
- VP9 is repackaged into MP4: the same video packets, no second encode, no wait;
- AV1, or VP9 on a Mac without the decoder, is converted with VideoToolbox HEVC;
- colour tags are kept;
- 10-bit sources stay 10-bit and keep their transfer (checked with HLG);
- the copy goes to `.build/converted/` beside the binary, or to `--convert-dir DIR`;
- the copy is reused while the source file is unchanged.

```bash
./.build/release/HDRPlayer "video.webm" --sdr-transfer youtube-hlg-v2
```

`--no-convert` turns this off. `HDRSample` and `--no-convert` print the
equivalent ffmpeg command instead.

**`HDRPlayer` decodes BT.709 SDR with `youtube-hlg-v2` by default.**
- Press **Y** (보기 menu, or the settings window) for a video that was SDR at the source. This switches to the plain BT.709 inverse OETF while the video keeps playing.
- The window title shows the active decode.
- `--sdr-transfer bt709-oetf` starts in that mode.
- The calibration presets and `HDRSample` keep the historical inverse OETF.

**Preset `calibrated-v6-youtube` (the player's default from 2026-11-11 to 2026-11-21, now `calibrated-v10-youtube`; `--preset calibrated-v5` or the settings window for the earlier one).**
- The YouTube decode returns light relative to the HLG peak, so with `calibrated-v5` HLG reference white lands near 0.2× SDR white and only highlights rise above it.
- The new preset adds an output level of 4.26 (`HDRConfiguration.youtubeOutputLevel`) and an almost flat curve. Reference white lands near SDR white and the on-screen peak is 5.02× SDR white, like the HDR rendition.
- One-shot Test, 7 4K K-Choreo uploads seen by no calibration, error against the HDR rendition (`docs/KCHOREO_4K_PRESET_REPORT.md`):

  | | on screen (absolute) | shape only |
  |---|---:|---:|
  | v5, YouTube decode | 0.751 | 0.169 |
  | v5, plain decode | 0.228 | 0.238 |
  | `calibrated-v6-youtube` | **0.106** | **0.108** |

- It is only for the YouTube decodes. With any other decode the player uses `calibrated-v5` (Y switches both). `HDRSample`, `HDRBenchmark` and the calibration tools still default to `calibrated-v5`.
- The picture is 2.5–3× brighter than v5's YouTube mode, matching the HDR rendition's level within a few percent on the sheets (`scripts/render-youtube-preset-sheets.sh`).
- Skin protection is therefore off by default. With it on, faces are held near the 0.65 ceiling, and cream fabric (it passes the skin colour test) is flattened into grey patches.
- A preset or skin setting chosen earlier in the settings window is remembered and still wins over these defaults.

**Preset `calibrated-v7-youtube` (opt-in: `--preset calibrated-v7-youtube` or the settings window).**
- It is v6 plus a correction of the YouTube decode itself (`HDRConfiguration.youtubeToneTrim`, `youtubeChromaTrim`: two fitted 13 × 3 grids over code luma and saturation), with all nine values searched together.
- One-shot Test, 13 4K uploads (10 K-Choreo, 3 fancams) seen by no calibration and no fit (`docs/YOUTUBE_4K_V7_PRESET_REPORT.md`):

  | | on screen (absolute) | shape only |
  |---|---:|---:|
  | `calibrated-v6-youtube` | 0.1178 | 0.1221 |
  | `calibrated-v7-youtube` | **0.1122** | **0.1162** |

- The gain is small (about 5%; about 1% for the median K-Choreo window, 7–8% for fancams) and almost all of it is colour: bright pale colours and mid-saturation midtones are slightly less saturated, as in the HDR rendition.
- It costs GPU time: +0.25 ms per frame at 2560 × 1440 and +0.59 ms at 3840 × 2160 on an M2 (v6: 1.17 ms and 2.57 ms). Presets without the trim are unaffected.
- It is fitted for `youtube-hlg-v2` only. Under `youtube-hlg` the player uses v6, under any other decode v5.

**Preset `calibrated-v8-youtube` (opt-in: `--preset calibrated-v8-youtube` or the settings window).**
- v6 with the same decode correction at tone 0.9 and chroma 1 and the level raised by 15%, chosen by a tone × level search under a new dark gate that measures dark detail against the HDR master.
- One-shot Test, 18 new 4K uploads (12 K-Choreo, 6 fancams) seen by no calibration, fit or search (`docs/YOUTUBE_4K_V8_PRESET_REPORT.md`):

  | | on screen (absolute) | shape only |
  |---|---:|---:|
  | `calibrated-v6-youtube` | 0.1036 | 0.1110 |
  | `calibrated-v7-youtube` | 0.0965 | 0.1035 |
  | `calibrated-v8-youtube` | **0.0817** | **0.0840** |

- Most of the gain is tone: shadows and dark backgrounds are darker, as in the HDR rendition (shadow error −43% against v6). 94% of Test windows improve on v6; the three that get worse are one dim K-Choreo stage (up to +11%).
- Same decode rules and GPU cost as v7.

**Preset `calibrated-v9-youtube` (opt-in: `--preset calibrated-v9-youtube` or the settings window).**
- v6 with the decode correction read from a static 17³ table over the SDR R'G'B' codes (youtube-hlg-lut-v1) instead of v8's 13×3 grid, at tone 0.95 and chroma 1, chosen by v8's tone × level search and gates.
- One-shot Test, 18 new 4K uploads (2 K-Choreo, 16 fancams; 54 windows) seen by no calibration, fit or search (`docs/YOUTUBE_LUT_V9_PRESET_REPORT.md`):

  | | on screen (absolute) | shape only |
  |---|---:|---:|
  | `calibrated-v6-youtube` | 0.1059 | 0.1103 |
  | `calibrated-v8-youtube` | 0.0847 | 0.0853 |
  | `calibrated-v9-youtube` | **0.0794** | **0.0789** |

- About 6% better than v8 on Test (12% on Validation), mostly tone: luminance, midtones and shadows closer to the master. 42 of 54 windows improve on v8; one fancam is up to 1.9× worse than v8 there (still well ahead of v6).
- The player maps from its real peak, about 5.74× SDR white, not level × headroom (8.03×): the table darkens bright colours (`youtubePeakScale`).
- Known limit: pure white comes out about 13% dimmer than a slightly yellow near-white, so a warm clipped light can show a slightly dimmer core. See the report.
- Same decode rules as v7 and v8. GPU: 3.48 ms per 4K frame on an M2 (v8 3.29 ms, v6 2.72 ms).

**Preset `calibrated-v10-youtube` (the player's default since 2026-11-21; `--preset calibrated-v6-youtube` or the settings window for the previous one).**
- v6 with the decode correction read from a new static 17³ table (youtube-hlg-lut-v2), fitted only on uploads that pass a pair-quality check, plus two ICtCp colour offsets per knot limited to Display P3, at tone 1 and chroma 1. Chosen by v9's tone × level search and gates and by the owner by eye over a BT.709-capped rival.
- One-shot Test, 17 new 4K uploads (3 KBS Kpop, 14 fancams; 50 windows) seen by no calibration, fit or search (`docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`):

  | | on screen (absolute) | shape only |
  |---|---:|---:|
  | `calibrated-v6-youtube` | 0.0950 | 0.0971 |
  | `calibrated-v9-youtube` | 0.0694 | 0.0697 |
  | `calibrated-v10-youtube` | **0.0669** | **0.0669** |

- About 4% better than v9 on Test (8% on Validation), and mostly colour: the colour part of ΔE ITP falls by 21% against v9 (8.16 against 10.38), with fewer over- and under-saturated pixels. 41 of 50 windows improve on v9; none is more than 10% worse.
- On the three KBS Kpop uploads alone it does not beat v9 (+0.6%), and on the four Mintt fancams from Kuala Lumpur (three from one concert) it is 3% worse. See the report.
- The player maps from its real peak, about 5.38× SDR white, not level × headroom (8.17×).
- Same decode rules as v7–v9. GPU: +1.42 ms per 4K frame over v9 on an M2 (4.90 ms against 3.48 ms).
- It is the player's default since 2026-11-21 (owner's decision after the Test). Under `youtube-hlg` the player uses v6, under any other decode v5; `HDRSample`, `HDRBenchmark` and the calibration tools still default to `calibrated-v5`. A preset chosen earlier in the settings window still wins.

**Preset `experimental-youtube-tone-trim` (opt-in, experimental).**
- v6 with the same decode correction at tone 0.75 and chroma 1 and the level raised by 10%. Shadows and dark backgrounds are darker, as in the HDR rendition.
- It is not a calibrated preset. On Validation it scores 0.085 against v6's 0.101 (absolute) and 0.085 against 0.105 (shape), but v7's search did not select it (it failed one Tune gate, black crush) and it was never scored on Test. Under v8's new dark gate it passes every gate (it is v8's grid point `grid_t075_l1100`); v8 is the stronger tone setting that search selected. Near-black contrast loss and structure error are higher than v6's. See "A stronger candidate the gate rejected" in the report.
- Same decode rules and GPU cost as v7.

### Skin highlight protection

SDR has no way to tell bright diffuse skin from a specular highlight: both sit near the top of the code range. The expansion curve sends that range towards peak brightness.

On toon-shaded CG and anime (MMD renders, for example), large bright skin areas then glow white:
- with `calibrated-v5`, skin at (255, 232, 220) came out at 1032 nits;
- pure white comes out at 1323 nits.

`HDRPlayer` has skin protection off by default since `calibrated-v6-youtube` became its default (`--skin-protection off|weak|on`, also in settings). At that preset's level ordinary faces and cream fabric sit above the ceiling and would turn grey and flat. Turn it on for toon-shaded skin such as MMD.

How it works:
- **Candidates:** bright warm or neutral pixels.
- **Skin colour:** not blue-dominant, hue from pale pink (−25°) through cream yellow to pale cream with green a hair above red (up to about 80°; past 60° only saturation below 0.3), saturation 0.025–0.55. The brightest cream-lit toon skin is often (246, 252, 218); compression noise flips red and green pixel to pixel, so a red-largest test left glowing blotches on close-up foreheads.
- **Ring test:** 16 samples on two rings around the pixel (radius 1.2% and 2.4% of the frame height). Each is checked for being at least 85% as bright as the pixel, and for being skin-coloured.
- **Compressed:**
  - skin-coloured pixels inside a broad bright area, including its edges next to dark hair;
  - highlights of any colour surrounded by equally bright skin, such as a white toon highlight on the nose.
- **How:** above 0.9× paper white, the slope eases from 1 to 0.02, so skin settles at about SDR white (at most about 1.1×) and its shading keeps its order.
  - The ceiling sits just under paper white because many displays have little EDR headroom: about 2× on a MacBook Air, less at high brightness.
  - The player squeezes everything above SDR white into that narrow range and desaturates the top of it. Skin even 1.3–1.5× paper white then ends up next to real whites and reads as glowing white.
  - The YouTube decodes use a lower ceiling, 0.65×. They render skin about 1.5× more saturated, and saturated bright colour looks brighter than its luminance.
- **Kept:** eye glints on the iris, glints on darker skin, neutral white, cool and strongly saturated colours.

| `calibrated-v5`, BT.709 decode | before | broad skin | small glint |
|---|---:|---:|---:|
| pale pink (255, 238, 238) | 1153 nits | 222 nits | 1153 nits |
| peach (255, 232, 220) | 1032 nits | 219 nits | 1032 nits |
| white (255, 255, 255) | 1323 nits | 1323 nits | 1323 nits |

Measured on a real MMD render (1080p60 H.264) through the player pipeline. Values are in multiples of paper white (1.0 = SDR white):

| `calibrated-v5`, bright skin | median | p90 | p99 | white |
|---|---:|---:|---:|---:|
| BT.709 decode, protection off (face close-up) | 3.07 | 5.12 | 5.77 | 6.27 |
| BT.709 decode, protection on | 1.04 | 1.08 | 1.10 | 6.27 |
| YouTube decode, protection off | 0.70 | 1.23 | 3.43 | 6.20 |
| YouTube decode, protection on | 0.69 | 0.75 | 0.80 | 6.20 |

Thin limbs count as broad skin as well. In a full-body shot with raised arms, BT.709 skin p90 went from 4.82 to 1.11.

Calibration presets keep it off (`HDRConfiguration.skinHighlightProtection = 0`).

### Upscaling, settings and the playback bar

`HDRPlayer` upscales the processed HDR frame with **MetalFX spatial scaling** before presentation:
- `--upscale off|1.5x|2x|auto`; the default `auto` goes up to the size the video occupies on screen.
- Factors never exceed the on-screen size, and a video already at least as large as its window is not upscaled.
- The scaler runs in its HDR mode on the linear EDR frame. The presentation shader then clamps each sample to the 2×2 source texels around it (anti-ringing), so sharpening adds no halo.
- On a hard HDR edge (0.2 → 2.0) at 4× display size:
  - 10–90% edge width: 2 px, against 4 px for bilinear;
  - overshoot: 0% with the clamp, against 15.5% without it.
- Cost: about 1 ms of GPU per frame for 360×640 → 704×1280 on an M2. GPU render p50 went from 1.9 to 3.0 ms.

The window has a playback bar: play/pause, position, a seek slider, duration and a settings button.
- It appears when the mouse moves and hides after a few seconds of playback.
- The settings window (⌘, or the gear) switches preset, SDR decode and upscaling while the video plays.
- The app remembers these choices.

### Opening videos from Finder

```bash
scripts/make-hdrplayer-app.sh   # builds HDRPlayer.app in this folder
```

Then, for any video:
- **Right-click → Open With → HDRPlayer**; or
- **Get Info → Open with: HDRPlayer → Change All…**, after which a double-click opens HDRPlayer.

How the app behaves:
- Double-clicking the app itself asks for a file.
- File → Open (⌘O) replaces the current video.
- WebM/VP9 is converted on first open into `.build/converted/`.
- The app remembers your last Y choice.

### YouTube links and Safari

`HDRPlayer` can play a YouTube video from its link:
- File → "유튜브 링크 열기…" (⌘L) takes a pasted link and pre-fills one from the clipboard;
- File → "Safari 현재 탭의 유튜브 열기" (⌘⇧L) reads Safari's front tab (macOS asks once for Automation permission);
- `hdrplayer://open?url=<link>` opens a link, which is what the Safari button uses;
- on the command line, `HDRPlayer https://youtu.be/<id>`.

How the video is fetched:
- The installed `yt-dlp` downloads the SDR rendition with AAC audio and merges them into MP4 with ffmpeg. On a Mac that decodes VP9 (Apple silicon) it takes VP9 with the short side up to 1440; otherwise H.264 with the short side up to 1080. AVFoundation decodes either directly.
- The limit is on the short side. Until 2026-11-13 it was on the height, which gave portrait videos 480x854; those files (`<id>.mp4`) stay in the cache unused, and new downloads are `<id>-q2.mp4`.
- A video with only a rendition this Mac cannot decode (AV1 on an M2) is converted to HEVC afterwards.
- Browser cookies are never read (`--no-cookies --no-cookies-from-browser`). A bot check is reported as such.
- Files go to `.build/youtube/<id>.mp4` with the title in `<id>.title.txt`. A finished download is reused; partial downloads are removed.

The Safari button is a bookmarklet that sends the current tab to `hdrplayer://`. File → "Safari에 HDR 버튼 추가하는 법…" opens a local page with the button and the steps: drag it to the Favourites bar, then press it on a YouTube page.

Applying the engine inside Safari itself is not possible today. Safari 26 accepts a WebGPU canvas `toneMapping: "extended"` setting but still displays it as SDR ([WebKit bug 272702](https://bugs.webkit.org/show_bug.cgi?id=272702)), so highlights could not exceed SDR white.

### Images

`HDRPlayer` also opens still images (JPEG, PNG, HEIC, TIFF, WebP, GIF), from the command line, File → Open or Finder's Open With. The same engine and settings apply: preset, upscaling and skin protection.
- The image is decoded once with ImageIO, its EXIF orientation applied, and scaled so its longer side is at most 4096 px.
- It is drawn into an sRGB buffer, so Display P3 colours are converted into sRGB, because the engine accepts BT.709-family primaries only. Transparency is composited over black.
- It enters the engine as one sRGB-tagged frame, processed for 30 frames so scene statistics and temporal adaptation settle, as at a video's start. The display link then pauses until a setting or the display's headroom changes.
- The SDR decode choice (Y, the YouTube decode) is a reinterpretation of BT.709-tagged video, so it is disabled for images.
- The bar shrinks to a settings button.
- The app is signed ad hoc and lives only in this folder.

## Commands

```bash
swift build -c release
swift test
python3 Tests/verify_no_frozen_access.py
python3 Tests/verify_no_frozen_access_test.py
bash Tests/verify_script_cache_test.sh
swift run -c release HDRBenchmark --width 1920 --height 1080 --frames 300 --warmup 30
swift run -c release HDRBenchmark --width 3840 --height 2160 --frames 300 --warmup 30
swift run -c release HDRBenchmark --presentation-only --width 3840 --height 2160 --frames 300 --warmup 30
swift run -c release HDRSample --input /path/to/video.mov --frames 3 --mode EDR
swift run -c release HDRSample --input /path/to/video.mov --frames 3 --sdr-transfer bt1886
swift run -c release HDRPlayer test.mp4 --debug --play-for 10
swift run -c release HDRPlayer test.mp4 --sdr-transfer bt1886
swift run -c release HDRPlayer test.mp4 --gain-guidance noise-gated
swift run -c release HDRPlayer --edr-test-pattern --play-for 5
# after `swift build -c release`:
./.build/release/HDRPlayer test.mp4
```

Shader libraries load from whichever layout the build produced, via
`HDRMetalLibraryLoader`. With the Metal Toolchain installed
(`xcodebuild -downloadComponent metaltoolchain`), the default build system
precompiles each target's shaders into `default.metallib`. Without the
toolchain, `swift build`/`swift test` need `--build-system native`; the
bundled `.metal` sources are then compiled at runtime. A precompiled library
is used only if it exposes every required kernel.

`HDRSample` demonstrates `AVAssetReader -> CVPixelBuffer -> HDRProcessor` and
waits only because it is a command-line validation tool. The realtime API does
not wait, read texture bytes, or perform CPU frame conversion.

The scalar `HDRReference` implementation is test-only in intent and is not
called by `HDRProcessor`.

## HDRPlayer presentation policy

`HDRPlayer` keeps AVPlayer as the audio and media-clock master. It suppresses
AVPlayer's default video presentation, pulls the current PTS-matched frame from
`AVPlayerItemVideoOutput`, sends it through `HDRProcessor`, and encodes the
presentation draw into the same command buffer as the transform.

The layer uses `RGBA16Float` and requests extended dynamic range on capable
screens. Its color space is `extendedLinearITUR_2020` only while current EDR
headroom is active; the SDR fallback is tagged `extendedLinearSRGB`. The player uses Direct EDR policy and
intentionally leaves `CAMetalLayer.edrMetadata` nil; attaching CAEDRMetadata
here would introduce a second system tone-mapping stage. HDRCore emits its
mastering-domain signal, then the fused presentation shader smoothly compresses
only values above reference white from `masteringHeadroom` into the current
physical EDR range. Values at or below 1.0 are unchanged. The mapping is
monotonic and luminance-preserving, and the current/potential display values are
rechecked while the window is on screen and when it moves between screens.

If the display has no current EDR headroom, the player temporarily gives
HDRCore a neutral SDR-safe expansion configuration; the presentation shader
then converts linear BT.2020 to linear sRGB and clamps only in that explicit SDR
fallback branch. The content preset remains unchanged and is restored when EDR
becomes active. The EDR presentation branch never clamps to 1.0. Dynamic EDR
changes use a short time-based smoother that is independent of scene adaptation.
`--edr-test-pattern` renders 1.0, 1.1, 1.25, 1.5, 2.0, 3.0, and 4.0 mastering
patches and logs their mapped values for the current screen.

Controls: Space play/pause, Left/Right seek five seconds, F fullscreen, Esc
exit fullscreen, Up/Down volume, Command-Q quit. `--play-for` is intended for
repeatable wall-clock validation and exits cleanly after the requested time.

## Offline HDR calibration

`HDRCalibrate` is separate from the realtime player. It requires an explicit
authorized SDR/HDR same-content manifest and never treats filenames as proof of
pairing. PQ is decoded to absolute nits; HLG is kept distinct and analyzed with
the documented scene-referred system-gamma model.

```bash
swift run -c release HDRCalibrate validate-dataset \
  --manifest dataset/manifest.json \
  --output results/dataset-report.json

swift run -c release HDRCalibrate run \
  --manifest dataset/manifest.json \
  --seed 42 \
  --output results/calibration.json
```

The tool validates metadata, rejects unknown HDR references, aligns
brightness-invariant structure/PTS descriptors, decodes P010 PQ or modelled HLG,
evaluates the existing HDRCore GPU path offline, records scene-level
luminance/highlight/shadow/color/temporal errors, and keeps
TUNE/VALIDATION/FROZEN splits separate. It emits JSON, CSV, and HTML reports.

The local `data_video/manifest.json` experiment can be rerun with:

```bash
./.build/release/HDRCalibrate validate-dataset \
  --manifest data_video/manifest.json \
  --output results/data-video-dataset-final.json
HDR_CALIBRATION_DEBUG=1 ./.build/debug/HDRCalibrate search \
  --manifest data_video/manifest.json \
  --output results/data-video-calibration-final.json \
  --seed 42
```

The resulting promoted candidate is exported as `results/calibrated-v1.json` and
is selectable without replacing the existing presets:

```bash
./.build/release/HDRPlayer test.mp4 --preset calibrated-v1
```

The larger V2 workflow audits every `data_video` group, holds out whole videos,
uses Tune-only low-discrepancy/global and local search, selects on Validation,
then opens Frozen exactly once. Reproduce the recorded experiment with:

```bash
./.build/release/HDRCalibrate v2-audit \
  --root data_video \
  --output results/data-video-v2-dataset-audit.json
./.build/release/HDRCalibrate v2-run \
  --manifest data_video/manifest-v2.json \
  --seed 20260823 \
  --output results/data-video-v2-final.json
```

The historical V2 preset remains A/B selectable alongside V1 and the promoted
V4 preset:

```bash
./.build/release/HDRPlayer test.mp4 --preset calibrated-v2
```

The V3 structural audit separates mastering and display headroom, repairs the
previously dead `shadowProtection` control, and evaluates `temporalStability`
with sequential scene windows. Reproduce it with:

```bash
./.build/release/HDRCalibrate v3-run \
  --manifest data_video/manifest-v2.json \
  --seed 20260824 \
  --output results/data-video-v3-final.json
```

V3 improved the aggregate Tune and Validation objectives but regressed the
legacy Frozen video's shadow error and shadow-lift occupancy. It therefore was
not promoted. The validated V4 candidate is now the production default;
`calibrated-v2` remains available for A/B and historical reproduction, and the
rejected V3 candidate is retained for diagnostics only:

```bash
./.build/release/HDRPlayer test.mp4 --preset calibrated-v3-candidate
```

The repository's example manifest remains intentionally empty and returns
`DATASET_INSUFFICIENT` rather than fitting against a fabricated HDR target.

## V4/V6 correctness workflow

V4/V6 separates Tune/Validation diagnostics from a one-use Virgin Frozen
evaluation. `correctness-review` may prepare and seal the Tune/Validation plan,
but it must report zero objective Frozen evaluations. A V6 Frozen plan is
accepted only when it was explicitly admitted before objective decoding and
its canonical plan hash, sidecar, pair order, media identities, and preparation
configuration all match.

`prepare-frozen-plan` builds that plan: it decodes and aligns only the Virgin
Frozen pairs with the Tune/Validation preparation settings and seals the
decisions, without evaluating any objective. Run-level policies (for example
`--sdr-transfer`) are compared with `v4-run --stop-before-frozen`, which stops
after Validation selection and the pre-Frozen gates, so the one-use holdout
is opened once, for the chosen policy only.

```bash
./RUN_MACOS_VERIFY.sh fast
./RUN_MACOS_VERIFY.sh full
./.build/debug/HDRCalibrate verify-prepared-plan \
  --prepared-plan results/v6-prepared-evaluation-plan.json
```

Fast mode caches expensive preparation/evaluation work. Explicit manifest/lock
control files, Swift/Metal sources and cached output artifacts are byte-bound
to the cache entry. Tune/Validation media bytes are validated against their
locked digests even on cache hits. Both
fast and full modes re-run semantic gates and the Swift canonical plan-hash
validator. Missing, stale, incomplete, or consumed holdout evidence fails
closed; it is never converted into a passing verdict.

The audit changed source metric grids from encoded Y' to metadata-aware linear
luminance, preserved source color metadata through FFmpeg proxy/window decoding,
and explicitly normalized raw proxy samples to video range. It advanced the preparation policy to
`v6-prepared-evaluation-plan-v5-linear-source-luminance`. Previous prepared
plans are rejected; old objective scores are historical evidence, not scores
for this implementation. Regenerate Tune/Validation evidence before promotion.

The FFmpeg proxy now keeps source timing (`ffmpeg-proxy-copyts-slot-select-source-pts-v1`).
It decodes with `-copyts` and `-fps_mode passthrough`. Below the native rate it
decimates with slot-based `select` and never duplicates frames, and it reads
each frame's integer PTS from `showinfo`. Each frame maps to its
presentation-order source ordinal through an ffprobe packet table. A
synthesized, duplicated, or non-monotone frame fails closed.
`FrameSequence.temporalProvenance` records source timestamps, ordinals, skipped
frames, and VFR status. The preparation identifier advanced to
`v6-prepared-evaluation-plan-v6-source-pts-proxy`. As a result, plans prepared
with the old `fps`-resampled proxy are rejected.

The V4/V6 evaluator now writes exclusive per-asset consumption receipts to
`.hdr-frozen-consumption/` before opening objective media. Preserve this directory
when cleaning results or moving the repository. A crash, partial receipt, or
failed evaluation does not permit retry. This local guard is independent of
output/candidate/plan names; it cannot prevent manual deletion, another checkout,
alternate encodes, or direct use of historical evaluators. Independent holdout
custody is still required for a strong one-use protocol.
