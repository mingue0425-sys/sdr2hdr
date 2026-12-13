# Deblock evaluation at source resolution

Tools that measure the yardsticks of `docs/superpowers/specs/2026-12-12-sdr-luma-deblocking-design.md` on real
video, and the no-deblock baseline. The kernel itself is on branch `deblock-reference`; nothing here changes HDRCore
or its shaders.

## The command

```sh
.build/release/HDRSample --input VIDEO --source-study OUT.json --crop x,y,w,h \
    [--from S] [--seconds N] [--lead-in 0.5] [--preset NAME] \
    [--on-dequantize K] [--on-grid N] [--on-chroma K] [--dump-dir DIR --dump-frames N]
```

- **Decode.** Frames come from ffmpeg (`SourceFrameReader`) as 8-bit NV12 at the source size, with no scaling
  and no re-encode. The source luma was checked byte-identical to a raw ffmpeg NV12 decode.
  On this Mac (M2) the player decodes VP9 the same way, without re-encoding. `SupplementalVideoDecoders`
  registers the hardware VP9 decoder; VP9 in MP4 plays directly; VP9 in WebM is only repackaged (packet copy).
  `PlayableInputConverter` re-encodes only AV1, or VP9 on a Mac without a decoder. Those copies go to 8-bit HEVC
  when the source is 8-bit, which would put new block steps on the HEVC grid.
- **Crop.** x and y must be multiples of 32, so the crop's blocks are the codec's blocks. Width and height must be
  multiples of 32 unless the crop reaches the frame edge.
- **Panels.**
  - `source`: stored luma codes.
  - `off`: the player's output for the preset, as BT.2020 luminance in 10-bit PQ codes.
  - `on`: present only with an `--on-…` override.
  - `deblock-<spec>` and `deblock-<spec>.stored`: with `--on-deblock 128,64,0` (`--deblock-gate gradient|union`).
    Output in PQ codes, and the deblocked stored luma in source codes. (The grain-guard variants `128g`/`64g` of
    `COMPARE.md` were removed afterwards.)
  - `--clip OUT.mov` with one compared panel: a 10-bit PQ off | on ProRes 4444 clip of the crop.
- **Lead-in.** Frames in the 0.5 s before `--from` settle the scene statistics and are not measured.
- **Output.** JSON with a summary per panel and every frame's measures (`perFrame`).
  `scripts/deblock_eval_table.py OUT_DIR REPORT…` prints a table and writes summary-only copies.

## The measures (`FlatAreaMetrics`, Sources/HDRCalibration)

The definitions follow `tools/deblock-reference/metrics.py` (branch `deblock-reference`). On the same three
sunset frames, every shared measure matches it exactly: flat share, residual, on/off-grid step counts and shares,
and max added step.

| Measure | Definition |
| --- | --- |
| Flat share | Share of the crop whose aligned 32×32 source block spans ≤ 1 code |
| Flat residual | Std of (value − 49×49 box mean) in the flat mask: banding at the plateau scale |
| Flat grain | Std of (value − 3×3 box mean) in the flat mask: faint grain or dither that a deblock could wipe |
| Grid32 / Grid16 on, off | Share of adjacent pairs in the flat mask with a step above the threshold, on lines ≡ 0 mod 32 (16), and off them. Ratio = on / off |
| Temporal | Mean \|value(t) − value(t−1)\| over pixels flat in both frames |
| Texture residual, texture grain, Laplacian | Residual (49 box), grain (3 box) and mean \|4v − neighbours\| in the non-flat mask: the safety measures for faces and crowds |
| Max added step | Largest adjacent difference in the flat mask between pixels with equal source codes |

The step threshold is 0.5 code for `source`. For `off` and `on` it is half the median non-zero step of the off
output in the same frame, which is one source step as it appears after the curve. The off output already has
"added" steps between equal source codes, because output luminance also depends on chroma and on the spatial
masks. Compare on against off, not against 0.

## Baseline, no deblock (2026-12-12, preset: the player default)

`scripts/deblock-eval-baseline.sh` runs the crops below; summaries are in `docs/deblock-eval/baseline/`.

| Clip | Input | Crop | Time |
| --- | --- | --- | --- |
| sky-skyline | `data_video/sky-check/BN5dc3FbY3U/sdr_t60.mkv` (outside every split) | 2368,32,1024,576 | 1–21 s of the section (≈ 0:58–1:18) |
| sky-sunset | `…/sdr_t600.mkv` | 1408,288,1024,576 | 1–21 s (≈ 9:57–10:17) |
| sky-clouds | `…/sdr_t600.mkv` | 2688,224,1024,576 | 1–21 s |
| tune-faces | Tune `k4k_OeDWcncRfwc_w40` | 1056,352,1024,576 | 0.5–9.5 s |
| tune-crowd | Tune `y4k_NGexPyAJgMA_w40` | 288,1568,1024,576 | 0.5–9.5 s |

| Clip | Panel | Frames | Flat share | Flat residual | Flat grain | Grid32 on | Grid32 off | Ratio32 | Ratio16 | Temporal | Texture residual | Texture grain | Laplacian | Max added step |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| sky-skyline | source | 1200 | 0.339 | 0.4962 | 0.1682 | 0.2169 | 0.1868 | 1.16 | 1.23 | 0.0363 | 5.037 | 0.3575 | 0.6745 | - |
| sky-skyline | off | 1200 | 0.339 | 0.9710 | 0.3182 | 0.3115 | 0.2206 | 1.41 | 1.48 | 0.0740 | 12.023 | 0.8423 | 1.4526 | 0.917 |
| sky-sunset | source | 1200 | 0.576 | 0.9349 | 0.1575 | 0.0657 | 0.0334 | 1.97 | 1.60 | 0.0093 | 7.783 | 0.8566 | 0.7616 | - |
| sky-sunset | off | 1200 | 0.576 | 2.1062 | 0.4377 | 0.2105 | 0.0806 | 2.61 | 2.77 | 0.0231 | 18.125 | 2.0386 | 2.2285 | 3.607 |
| sky-clouds | source | 1200 | 0.077 | 3.3274 | 0.1622 | 0.0726 | 0.0262 | 2.77 | 2.14 | 0.0065 | 10.504 | 0.8156 | 1.1796 | - |
| sky-clouds | off | 1200 | 0.077 | 7.2476 | 0.4235 | 0.2125 | 0.0550 | 3.87 | 3.07 | 0.0145 | 26.178 | 2.3509 | 4.3750 | 2.798 |
| tune-faces | source | 540 | 0.128 | 1.1644 | 0.1250 | 0.1388 | 0.1029 | 1.35 | 1.38 | 0.2890 | 13.967 | 1.0532 | 1.8394 | - |
| tune-faces | off | 540 | 0.128 | 6.2509 | 0.7327 | 0.2431 | 0.1081 | 2.25 | 2.00 | 2.9721 | 53.360 | 3.9286 | 8.0530 | 34.131 |
| tune-crowd | source | 540 | 0.176 | 0.4498 | 0.0897 | 0.2737 | 0.0063 | 43.53 | 32.01 | 1.5840 | 12.327 | 1.7289 | 2.2625 | - |
| tune-crowd | off | 540 | 0.176 | 2.9097 | 0.6344 | 0.2826 | 0.0072 | 39.15 | 27.58 | 13.1184 | 34.377 | 4.8772 | 7.8426 | 12.662 |

Reading the baseline:
- Compare `on` against `off`. Comparing `off` against `source` doesn't work, because the step threshold is
  set differently for each (see above).
- The grid ratio is biased towards the grid. The flat mask is built from aligned 32×32 blocks, so a pair inside a
  block differs by at most one code, but a pair across two flat blocks can differ by more. Where the flat area is
  broken into small pieces (tune-crowd: dark gaps between heads), the ratio is very high even in the source
  (43.5). The sky crops are the ones that answer the staircase question. The Tune windows are there for the
  texture measures.
- Tune windows are 10 s long, so 9 s are measured after the 0.5 s lead-in.

The deblock variants against this baseline are in `COMPARE.md`.
