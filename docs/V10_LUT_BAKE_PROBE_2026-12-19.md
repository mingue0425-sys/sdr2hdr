# v10 3D LUT bake: ceiling probe (2026-12-19)

Question: how much of calibrated-v10-youtube's 4K GPU time a signal-only 3D LUT could remove, before building one.

Setup: M2, `HDRBenchmark --preset calibrated-v10-youtube --sdr-transfer youtube-hlg-v2 --width 3840 --height 2160 --frames 120`,
GPU p50, median of 3 alternating runs, same session. Load average 3.2-5.4 and swap 1.3-2.4 GB throughout (other apps
open), so absolute numbers sit about 0.5 ms above the report's 4.90 ms; compare within this table only.
New benchmark options: `--pattern colour` (hue sweep, varied luma, per-pixel noise instead of the neutral grey ramp)
and `--perceptual-impact X`. "player" = colour pattern + `--perceptual-impact 0.65 --area-highlights 1`.

| run | colour | player |
|---|---:|---:|
| v9 (grey / colour) | 3.94 / 4.03 | |
| v10 grey | 5.52 | |
| **v10 baseline** | **5.55** | **6.43** |
| stub: colour step skipped (P3 limit kept) | 3.78 | 4.78 |
| stub: offset table read -> constant | 5.02 | 5.92 |
| stub: L table read -> constant | 5.15 | 6.00 |
| stub: OOTF pow pair removed | 5.41 | 6.29 |
| stub: colour-step PQ powr -> cheap | 5.20 | 6.06 |
| stub: colour-step P3 limit removed | 5.36 | 6.24 |
| **stub: every signal-only part at once** (both table reads + OOTF) = bake ceiling | **4.57** | **5.32** |
| offset table moved from program-scope `constant` to a device buffer (bit-identical) | 5.54 | 6.43 |
| v10 player at 2560x1440 / 1920x1080 | | 2.90 / 1.67 |

Findings:
- The grey input hid little: colour vs grey differs by <0.1 ms.
- Moving the table out of the constant address space changes nothing, so the bit-identical route gives no gain.
- A perfect signal-only bake would save at most ~1.0 ms (18%) at 4K. A real one adds a 3D texture sample and changes
  results (hardware trilinear instead of the tetrahedral read), so expect ~0.7-0.8 ms.
- The colour step's ICtCp round trip runs on post-curve nits (temporal adaptation, area, impact), so it cannot be baked
  from the signal; it stays ~1.2 ms.
- Pixel count dominates: the same player configuration costs 2.9 ms at 2560x1440 and 1.7 ms at 1080p. Processing at
  the on-screen size is the larger lever.

Nothing in SDRToHDR.metal or HDRProcessor.swift was kept from the probes (restored byte for byte, re-measured 5.53).
