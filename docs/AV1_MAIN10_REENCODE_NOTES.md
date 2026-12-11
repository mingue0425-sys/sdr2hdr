# Encoding 8-bit sources as HEVC Main10 in the player's re-encode path (notes, 2026-12-11)

Status: notes only. No code was changed. Base: `calibration-scoring-speedups` at `e93fc0a`
(SDR luma deblocking spec and plan, both dated 2026-12-12, are on this base).

## What the path does today

`Sources/HDRPlayer/PlayableInputConverter.swift`, `prepare(_:progress:)`:

| Input | What happens | Output |
| --- | --- | --- |
| AVFoundation can decode it (incl. VP9 in MP4/MOV once `SupplementalVideoDecoders.vp9IsDecodable` registered the decoder) | nothing | the input |
| VP9 (any container) and this Mac decodes VP9 | `repackageArguments`: `-c:v copy`, audio to AAC | `<name>-<key>-vp9.mp4` |
| anything else AVFoundation cannot decode: AV1 on an M2 (no AV1 decoder), VP9 on a Mac without the decoder, or a repackage that failed | `arguments(input:output:tenBit:)`: ffmpeg decode, `hevc_videotoolbox -q:v 75 -tag:v hvc1`, audio AAC | `<name>-<key>-hevc.mov` |

The HEVC branch is one ffmpeg command. The only bit-depth logic is `isTenBit(_:)` (ffprobe `pix_fmt` contains
`10le`, `10be` or `p010`): 10-bit sources get `-profile:v main10 -pix_fmt p010le`; 8-bit sources get no profile
or pixel format, so ffmpeg feeds VideoToolbox `yuv420p` and VideoToolbox writes HEVC Main (8-bit). Colour tags
are not set explicitly; ffmpeg carries the stream's primaries, transfer, matrix and range over, and the tests
(`PlayableInputConverterTests`) check that they survive.

The same converter is used by the app (`HDRPlayerApp.playableURL`), the CLI entry (`HDRPlayerCLI/main.swift`,
`prepareForPlayback`) and `HDRSample` (`AreaSheet.swift`, so sheets of AV1 sources also see the HEVC copy).

## The interaction that matters most: Main10 changes which kernel the player runs

The player picks its decode pixel format from the file, not from the source the file was made from:

1. `HDRDecodePrecisionResolver.resolve(asset:requested:)` with the default `.automatic` reads the bit depth from
   the format description or the `hvcC` SPS. A Main10 file resolves to `.tenBit`.
2. `VideoOutputConfiguration` then asks AVFoundation for `kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange`
   (P010), and the processor runs `sdrP010ToHDR`.
3. In `SDRToHDR.metal`, `sdrDequantizeStrength` lives only in `nv12LumaSignal`. `p010LumaSignal` is a plain
   scale. The deblocking spec and plan say the same for the new filter: "NV12 only, luma only. P010 and BGRA are
   untouched."

So if the converter simply wrote Main10 for 8-bit sources, AV1 playback would move from the NV12 kernel (where
dequantize and the coming deblock run) to the P010 kernel (where neither runs). The bands would come back for a
different reason than the one we set out to fix. Any Main10 change has to pick one of the three options below.

## Where a deblock pass can run, and what each needs

### Option 1. Keep deblocking at playback; extend it to P010

The converter writes Main10, the player decodes P010, and the HDRCore filter learns P010.

- Converter change: the small change in "Minimal converter change" below.
- Shader change: a P010 variant of the cell statistics pass and of the interpolation step. The spec's thresholds
  are in 8-bit codes (`T_range` 1 code, `clampCodes` 0.5–1). For P010 of an 8-bit source they become 4 codes,
  but an HEVC Main10 encode of 8-bit content does not keep exact multiples of 4: the reconstruction carries small
  sub-code deviations, so "flat" (`max − min ≤ T_range`) needs a tolerance, and genuinely 10-bit sources (HLG,
  PQ, 10-bit SDR) must not be treated as 8-bit plateaus. The filter would need to know the source was 8-bit,
  for example from a tag the converter writes or from the cache file name.
- This reopens a spec decision: P010 is a non-goal there, proposed by the coordinator, not an owner decision.
- Cost: shader and test work roughly the size of the NV12 work again; no extra conversion time.

### Option 2. Deblock once, before the encode, and keep it in the 10-bit file (the case for Main10)

This is where Main10 is required. The deblock output is a sub-code gradient; an 8-bit encode would round it
back to whole codes and rebuild the steps. Main10 keeps 4 levels per 8-bit code.

Two ways to do it:

- **2a. ffmpeg filter in the same command (stopgap).** Convert to 10 bits first, then deband at 10 bits, so
  nothing rounds back to 8: `-vf format=yuv420p10le,deband=...` with `-profile:v main10 -pix_fmt p010le`.
  ffmpeg's `deband` is grid-blind (close to the rejected approach B in the spec) and runs on the CPU, so it can
  smear texture and its speed at 4K has to be measured. Small code change; quality is not the project's filter.
- **2b. The project's HDRCore deblock kernel, offline.** A new conversion pipeline:
  `ffmpeg (decode, -f rawvideo -pix_fmt yuv420p) → Swift: NV12 texture → deblock-only kernel → P010 buffer →
  ffmpeg (-f rawvideo -pix_fmt p010le -i pipe:0 -i <source> -map 0:v -map 1:a? hevc_videotoolbox main10)`.
  Alternatively encode with `VTCompressionSession`/`AVAssetWriter` and mux audio separately. It needs:
  - a deblock-only kernel that writes the filtered stored luma (and chroma ×4) into a P010 texture, separate
    from `nv12LumaSignal`, which returns an expanded signal, not a stored code;
  - a frame loop in `PlayableInputConverter` (today it only spawns one ffmpeg process);
  - frame timing: raw pipes drop timestamps, so the encoder must be given the source frame rate, and
    variable-frame-rate sources need care (see `docs/SDR_INPUT_POLICY_AND_PTS_FIDELITY_REPORT.md`);
  - the filter runs at decoded resolution, which the converter already keeps (owner requirement 5 in the spec).

Either way the converted file then plays through `sdrP010ToHDR` with no deblock at playback, which is the
intended result. The filter's strength and version must go into the cache key, or a copy made with one setting
is reused for another.

### Option 3. Keep 8-bit HEVC for 8-bit sources (today)

The playback deblock (NV12) runs on the decoded HEVC. The AV1 steps are already in the source pixels, and HEVC
blocks are also aligned to the frame origin, so the spec's 8×8 cell statistics still line up. The 8-bit encode
does add one thing: HEVC's own lossy reconstruction is rounded to whole codes, which can add new one-code steps
on HEVC's transform grid (up to 32 px) in flat areas. That is a second layer of the same artefact the filter
targets, not a different one.

### Recommendation

Main10 for 8-bit sources pays off only together with Option 2 (or Option 1). On its own it switches the player
to the kernel without dequantize/deblock. Proposed order: keep today's 8-bit output until the playback deblock
has been reviewed; if the owner adopts it, prefer 2b (same filter, same grid, baked once, played as P010), and use
2a only as a quick experiment to see how much Main10 plus a generic deband changes the sky clips.

## Minimal converter change (needed by options 1 and 2)

In `PlayableInputConverter.swift`:

1. `arguments(input:output:tenBit:)`: add a parameter, for example `mainTen: Bool`, and emit
   `-profile:v main10 -pix_fmt p010le` when `tenBit || mainTen`. With option 2a, prepend
   `-vf format=yuv420p10le,deband=...` for 8-bit sources only.
2. `prepare`: decide `mainTen` from an init parameter (for example
   `init?(cacheDirectory:vp9Decodable:eightBitAsMain10: Bool = false)`), so the three call sites compile unchanged.
3. Cache name: a new suffix for promoted copies (for example `-hevc10.mov`, plus a deblock tag for option 2).
   Today `prepare` reuses any decodable `-hevc.mov`, so without a new name an old 8-bit copy would keep being
   played after the switch.
4. `UndecodableVideoAdvice.message`: the printed manual ffmpeg command should match.
5. Tests (`Tests/HDRPlayerTests/PlayableInputConverterTests.swift`): `testVP9IsConvertedOnceKeepingTagsAndHEVCIsLeftAlone`
   expects `hevc,yuv420p,...`; with the option on it becomes `hevc,yuv420p10le,...`. Add a test that the 8-bit
   to 10-bit luma mapping is exact ×4 (see risk 3) and that the precision resolver picks 10-bit for the copy.

VideoToolbox settings: `hevc_videotoolbox -profile:v main10 -pix_fmt p010le -q:v 75 -tag:v hvc1`. Constant
quality (`-q:v`) is only available on Apple Silicon; Intel Macs would need a bitrate (`-b:v`). If the Main10
session cannot be created, fall back to today's 8-bit command and say so on stderr, like the repackage fallback.

## Cost

Not measured; these are expectations to check on the M2 with the commands below.

- **File size:** same `-q:v 75`, Main10 instead of Main. For 8-bit-origin content expect somewhere between
  no change and about 20% larger; flat, banded content often compresses as well or better at 10 bits, noisy
  content worse.
- **Conversion speed:** the HEVC encode is in hardware in both cases, so it should be close. Extra CPU: the
  `yuv420p → p010le` conversion in ffmpeg (one pass over every frame). The AV1 software decode (dav1d, since the
  M2 has no AV1 decoder) is probably the slowest step already. Option 2a adds a CPU deband at 4K (unknown, could
  be the new bottleneck). Option 2b adds about 1 ms of GPU per 4K frame (the spec's budget) plus copying
  about 12 MB in and 25 MB out per 4K frame through pipes.
- **Playback memory:** a 4K P010 frame is 24.9 MB against 12.4 MB for NV12, for every buffer the video output
  and texture cache hold. On the 8 GB Mac that is tens of MB more, depending on pool depth.
- **Playback GPU:** `sdrP010ToHDR` vs `sdrNV12ToHDR` with dequantize: similar; reading 16-bit planes costs a
  little more bandwidth.

Measurement on the Mac (one 4K AV1 clip, 8-bit):

```sh
time ffmpeg -hide_banner -i in.webm -map 0:v:0 -c:v hevc_videotoolbox -q:v 75 -tag:v hvc1 -an main8.mov
time ffmpeg -hide_banner -i in.webm -map 0:v:0 -c:v hevc_videotoolbox -q:v 75 -tag:v hvc1 \
  -profile:v main10 -pix_fmt p010le -an main10.mov
ls -l main8.mov main10.mov
ffprobe -v error -select_streams v:0 -show_entries stream=profile,pix_fmt,color_range,color_primaries,color_transfer,color_space -of csv=p=0 main10.mov
```

## Risks

1. **Kernel switch (the main one):** Main10 alone turns off dequantize and the planned deblock at playback, as
   described above. Forcing `--decode-precision 8bit` for these copies would truncate the 10 bits and undo the
   change.
2. **Preset behaviour:** presets were tuned on NV12 input. The P010 path of an 8-bit source should match NV12
   to within the encode's sub-code differences (that is the point), but the YouTube preset tests compare NV12
   only. Worth one A/B sheet before it becomes the default.
3. **8→10-bit mapping:** for limited-range sources ffmpeg's converter shifts left by 2 (exact ×4, white 235 →
   940). For full-range sources it uses bit replication (`x<<2 | x>>6`, 255 → 1023), which is also correct for
   full range. An untagged source is treated as limited. Verify with ffprobe on a real YouTube file.
4. **Stale cache:** see the cache-name change; old `-hevc.mov` copies would otherwise win.
5. **Baked-in filtering (option 2):** the filtered copy cannot be compared with the unfiltered source at
   playback, and it changes what `HDRSample` sheets see for AV1 inputs. Keep it behind an option, off by
   default, until the owner adopts deblocking.
6. **Temporal crawl (option 2):** the spec's per-frame statistics apply unchanged; a baked-in crawl is harder
   to notice and to undo than one at playback.
7. **Hardware:** Main10 encode needs a VideoToolbox HEVC 10-bit encoder; older Intel Macs may refuse or fall back
   to software. The fallback must keep today's behaviour.
8. **Scope:** only the HEVC branch changes. VP9 that the Mac decodes is still played or repackaged as is, so
   YouTube VP9 (the source of the 2026-12-11 sky measurements) is unaffected by any of this.
