# Deblock comparison: V-64 / V-128, grain guard off / on (2026-12-12)

Branch `deblock-integrate` (kernel from `deblock-reference` 196796a, built into HDRCore). Same five crops and
preset as the baseline in `README.md`. Run:

```sh
scripts/deblock-eval-baseline.sh results/deblock-eval/compare --on-deblock 128,128g,64,64g
python3 -I scripts/deblock_eval_table.py docs/deblock-eval/compare results/deblock-eval/compare/*.json
```

- Variants: `128`, `64` = `sdrDeblockMaxLevel`; `g` = grain guard on. All at strength 1, range 1 code,
  clamp 1 code, gradient gate (the round-2 pick).
- `deblock-*`: the processor output with the deblock on, 10-bit PQ codes, measured with the off panel's step
  threshold.
- `deblock-*.stored`: the deblocked stored luma in 8-bit source codes (`HDRDeblockProbe` on the full plane, then
  cropped), measured like `source` (threshold 0.5 code). **Judge staircases, grid steps and the added-step rule on
  these panels.** The output grid shares rise after the deblock only because the threshold is half the median
  non-zero step of the off output, so a smoothed output counts many tiny steps.
- Before the kernel, the merge was checked against `tools/deblock-reference/deblock_reference.py`: worst difference
  4.8e-5 code over 7 frames × 128/64/block × union/gradient × guard off/on. Strength 0 output is byte-identical to
  the build before the merge.

## Against off and source

| Clip | Variant | Flat residual vs off | Temporal vs off | Texture residual vs off | Laplacian vs off | Stored flat residual (source → on) | Stored flat grain | Stored ratio32 | Stored grid32 on | Stored max added step |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| sky-skyline | deblock-128 | -26.9% | -10.7% | -0.4% | -30.1% | 0.4962 → 0.3597 | 0.1682 → 0.0257 | 1.16 → 1.00 | 0.2169 → 0.0062 | 0.199 |
| sky-skyline | deblock-128g | -23.8% | -4.2% | -0.4% | -26.8% | 0.4962 → 0.3778 | 0.1682 → 0.0702 | 1.16 → 0.89 | 0.2169 → 0.0307 | 1.117 |
| sky-skyline | deblock-64 | -26.9% | -10.7% | -0.4% | -30.1% | 0.4962 → 0.3597 | 0.1682 → 0.0257 | 1.16 → 1.00 | 0.2169 → 0.0062 | 0.199 |
| sky-skyline | deblock-64g | -23.8% | -4.2% | -0.4% | -26.8% | 0.4962 → 0.3778 | 0.1682 → 0.0702 | 1.16 → 0.89 | 0.2169 → 0.0307 | 1.117 |
| sky-sunset | deblock-128 | -15.4% | +5.7% | -0.0% | -10.2% | 0.9349 → 0.8065 | 0.1575 → 0.0285 | 1.97 → 0.31 | 0.0657 → 0.0004 | 0.164 |
| sky-sunset | deblock-128g | -14.6% | +7.1% | -0.0% | -8.2% | 0.9349 → 0.8107 | 0.1575 → 0.0795 | 1.97 → 0.49 | 0.0657 → 0.0041 | 1.059 |
| sky-sunset | deblock-64 | -15.4% | +5.7% | -0.0% | -10.2% | 0.9349 → 0.8065 | 0.1575 → 0.0285 | 1.97 → 0.31 | 0.0657 → 0.0004 | 0.164 |
| sky-sunset | deblock-64g | -14.6% | +7.1% | -0.0% | -8.2% | 0.9349 → 0.8107 | 0.1575 → 0.0795 | 1.97 → 0.49 | 0.0657 → 0.0041 | 1.059 |
| sky-clouds | deblock-128 | -0.6% | +6.4% | -0.0% | -2.1% | 3.3274 → 3.3051 | 0.1622 → 0.0535 | 2.77 → 1.15 | 0.0726 → 0.0024 | 0.155 |
| sky-clouds | deblock-128g | -0.7% | +6.8% | -0.0% | -2.0% | 3.3274 → 3.3039 | 0.1622 → 0.0920 | 2.77 → 0.60 | 0.0726 → 0.0031 | 1.057 |
| sky-clouds | deblock-64 | -0.6% | +6.4% | -0.0% | -2.1% | 3.3274 → 3.3051 | 0.1622 → 0.0535 | 2.77 → 1.15 | 0.0726 → 0.0024 | 0.155 |
| sky-clouds | deblock-64g | -0.7% | +6.8% | -0.0% | -2.0% | 3.3274 → 3.3039 | 0.1622 → 0.0920 | 2.77 → 0.60 | 0.0726 → 0.0031 | 1.057 |
| tune-faces | deblock-128 | -2.4% | -0.2% | -0.0% | -0.3% | 1.1644 → 1.1360 | 0.1250 → 0.0487 | 1.35 → 2.14 | 0.1388 → 0.0067 | 0.182 |
| tune-faces | deblock-128g | -2.4% | -0.0% | -0.0% | -0.3% | 1.1644 → 1.1381 | 0.1250 → 0.0702 | 1.35 → 0.97 | 0.1388 → 0.0211 | 1.078 |
| tune-faces | deblock-64 | -2.4% | -0.2% | -0.0% | -0.3% | 1.1644 → 1.1360 | 0.1250 → 0.0487 | 1.35 → 2.14 | 0.1388 → 0.0067 | 0.182 |
| tune-faces | deblock-64g | -2.4% | -0.0% | -0.0% | -0.3% | 1.1644 → 1.1381 | 0.1250 → 0.0702 | 1.35 → 0.97 | 0.1388 → 0.0211 | 1.078 |
| tune-crowd | deblock-128 | -19.9% | +0.1% | -0.0% | -0.8% | 0.4498 → 0.3790 | 0.0897 → 0.0466 | 43.53 → 7.52 | 0.2737 → 0.0198 | 0.188 |
| tune-crowd | deblock-128g | -19.9% | +0.1% | -0.0% | -0.8% | 0.4498 → 0.3790 | 0.0897 → 0.0467 | 43.53 → 7.49 | 0.2737 → 0.0199 | 1.054 |
| tune-crowd | deblock-64 | -19.9% | +0.1% | -0.0% | -0.8% | 0.4498 → 0.3790 | 0.0897 → 0.0466 | 43.53 → 7.52 | 0.2737 → 0.0198 | 0.188 |
| tune-crowd | deblock-64g | -19.9% | +0.1% | -0.0% | -0.8% | 0.4498 → 0.3790 | 0.0897 → 0.0467 | 43.53 → 7.49 | 0.2737 → 0.0199 | 1.054 |

## All panels

| Clip | Panel | Frames | Flat share | Flat residual | Flat grain | Grid32 on | Grid32 off | Ratio32 | Ratio16 | Temporal | Texture residual | Texture grain | Laplacian | Max added step |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| sky-skyline | source | 1200 | 0.339 | 0.4962 | 0.1682 | 0.2169 | 0.1868 | 1.16 | 1.23 | 0.0363 | 5.037 | 0.3575 | 0.6745 | - |
| sky-skyline | off | 1200 | 0.339 | 0.9710 | 0.3182 | 0.3115 | 0.2206 | 1.41 | 1.48 | 0.0740 | 12.023 | 0.8423 | 1.4526 | 0.917 |
| sky-skyline | deblock-128 | 1200 | 0.339 | 0.7100 | 0.0616 | 0.1648 | 0.1248 | 1.32 | 1.39 | 0.0661 | 11.972 | 0.7711 | 1.0147 | 0.938 |
| sky-skyline | deblock-128g | 1200 | 0.339 | 0.7400 | 0.1342 | 0.1888 | 0.1529 | 1.23 | 1.31 | 0.0709 | 11.978 | 0.7832 | 1.0631 | 2.570 |
| sky-skyline | deblock-64 | 1200 | 0.339 | 0.7100 | 0.0616 | 0.1648 | 0.1248 | 1.32 | 1.39 | 0.0661 | 11.972 | 0.7711 | 1.0147 | 0.938 |
| sky-skyline | deblock-64g | 1200 | 0.339 | 0.7400 | 0.1342 | 0.1888 | 0.1529 | 1.23 | 1.31 | 0.0709 | 11.978 | 0.7832 | 1.0631 | 2.570 |
| sky-skyline | deblock-128.stored | 1200 | 0.339 | 0.3597 | 0.0257 | 0.0062 | 0.0062 | 1.00 | 0.77 | 0.0341 | 5.008 | 0.3140 | 0.4096 | 0.199 |
| sky-skyline | deblock-128g.stored | 1200 | 0.339 | 0.3778 | 0.0702 | 0.0307 | 0.0346 | 0.89 | 0.95 | 0.0367 | 5.012 | 0.3215 | 0.4384 | 1.117 |
| sky-skyline | deblock-64.stored | 1200 | 0.339 | 0.3597 | 0.0257 | 0.0062 | 0.0062 | 1.00 | 0.77 | 0.0341 | 5.008 | 0.3140 | 0.4096 | 0.199 |
| sky-skyline | deblock-64g.stored | 1200 | 0.339 | 0.3778 | 0.0702 | 0.0307 | 0.0346 | 0.89 | 0.95 | 0.0367 | 5.012 | 0.3215 | 0.4384 | 1.117 |
| sky-sunset | source | 1200 | 0.576 | 0.9349 | 0.1575 | 0.0657 | 0.0334 | 1.97 | 1.60 | 0.0093 | 7.783 | 0.8566 | 0.7616 | - |
| sky-sunset | off | 1200 | 0.576 | 2.1062 | 0.4377 | 0.2105 | 0.0806 | 2.61 | 2.77 | 0.0231 | 18.125 | 2.0386 | 2.2285 | 3.607 |
| sky-sunset | deblock-128 | 1200 | 0.576 | 1.7826 | 0.1353 | 0.4200 | 0.3594 | 1.17 | 1.16 | 0.0244 | 18.118 | 2.0208 | 2.0006 | 3.516 |
| sky-sunset | deblock-128g | 1200 | 0.576 | 1.7987 | 0.2591 | 0.4233 | 0.3663 | 1.16 | 1.15 | 0.0247 | 18.118 | 2.0264 | 2.0463 | 4.291 |
| sky-sunset | deblock-64 | 1200 | 0.576 | 1.7826 | 0.1353 | 0.4200 | 0.3594 | 1.17 | 1.16 | 0.0244 | 18.118 | 2.0208 | 2.0006 | 3.516 |
| sky-sunset | deblock-64g | 1200 | 0.576 | 1.7987 | 0.2591 | 0.4233 | 0.3663 | 1.16 | 1.15 | 0.0247 | 18.118 | 2.0264 | 2.0463 | 4.291 |
| sky-sunset | deblock-128.stored | 1200 | 0.576 | 0.8065 | 0.0285 | 0.0004 | 0.0014 | 0.31 | 0.43 | 0.0101 | 7.780 | 0.8506 | 0.6637 | 0.164 |
| sky-sunset | deblock-128g.stored | 1200 | 0.576 | 0.8107 | 0.0795 | 0.0041 | 0.0084 | 0.49 | 0.73 | 0.0102 | 7.780 | 0.8521 | 0.6818 | 1.059 |
| sky-sunset | deblock-64.stored | 1200 | 0.576 | 0.8065 | 0.0285 | 0.0004 | 0.0014 | 0.31 | 0.43 | 0.0101 | 7.780 | 0.8506 | 0.6637 | 0.164 |
| sky-sunset | deblock-64g.stored | 1200 | 0.576 | 0.8107 | 0.0795 | 0.0041 | 0.0084 | 0.49 | 0.73 | 0.0102 | 7.780 | 0.8521 | 0.6818 | 1.059 |
| sky-clouds | source | 1200 | 0.077 | 3.3274 | 0.1622 | 0.0726 | 0.0262 | 2.77 | 2.14 | 0.0065 | 10.504 | 0.8156 | 1.1796 | - |
| sky-clouds | off | 1200 | 0.077 | 7.2476 | 0.4235 | 0.2125 | 0.0550 | 3.87 | 3.07 | 0.0145 | 26.178 | 2.3509 | 4.3750 | 2.798 |
| sky-clouds | deblock-128 | 1200 | 0.077 | 7.2025 | 0.1635 | 0.4230 | 0.3777 | 1.12 | 1.13 | 0.0154 | 26.176 | 2.3397 | 4.2836 | 2.775 |
| sky-clouds | deblock-128g | 1200 | 0.077 | 7.1999 | 0.2824 | 0.4236 | 0.3805 | 1.11 | 1.13 | 0.0155 | 26.175 | 2.3399 | 4.2894 | 6.912 |
| sky-clouds | deblock-64 | 1200 | 0.077 | 7.2025 | 0.1635 | 0.4230 | 0.3777 | 1.12 | 1.13 | 0.0154 | 26.176 | 2.3397 | 4.2836 | 2.775 |
| sky-clouds | deblock-64g | 1200 | 0.077 | 7.1999 | 0.2824 | 0.4236 | 0.3805 | 1.11 | 1.13 | 0.0155 | 26.175 | 2.3399 | 4.2894 | 6.912 |
| sky-clouds | deblock-128.stored | 1200 | 0.077 | 3.3051 | 0.0535 | 0.0024 | 0.0021 | 1.15 | 0.94 | 0.0072 | 10.502 | 0.8086 | 1.1240 | 0.155 |
| sky-clouds | deblock-128g.stored | 1200 | 0.077 | 3.3039 | 0.0920 | 0.0031 | 0.0051 | 0.60 | 0.91 | 0.0073 | 10.502 | 0.8087 | 1.1261 | 1.057 |
| sky-clouds | deblock-64.stored | 1200 | 0.077 | 3.3051 | 0.0535 | 0.0024 | 0.0021 | 1.15 | 0.94 | 0.0072 | 10.502 | 0.8086 | 1.1240 | 0.155 |
| sky-clouds | deblock-64g.stored | 1200 | 0.077 | 3.3039 | 0.0920 | 0.0031 | 0.0051 | 0.60 | 0.91 | 0.0073 | 10.502 | 0.8087 | 1.1261 | 1.057 |
| tune-faces | source | 540 | 0.128 | 1.1644 | 0.1250 | 0.1388 | 0.1029 | 1.35 | 1.38 | 0.2890 | 13.967 | 1.0532 | 1.8394 | - |
| tune-faces | off | 540 | 0.128 | 6.2509 | 0.7327 | 0.2431 | 0.1081 | 2.25 | 2.00 | 2.9721 | 53.360 | 3.9286 | 8.0530 | 34.131 |
| tune-faces | deblock-128 | 540 | 0.128 | 6.1010 | 0.5451 | 0.1658 | 0.0462 | 3.59 | 3.00 | 2.9656 | 53.358 | 3.9256 | 8.0269 | 34.419 |
| tune-faces | deblock-128g | 540 | 0.128 | 6.1026 | 0.5582 | 0.1722 | 0.0572 | 3.01 | 2.57 | 2.9716 | 53.358 | 3.9256 | 8.0283 | 34.419 |
| tune-faces | deblock-64 | 540 | 0.128 | 6.1010 | 0.5451 | 0.1658 | 0.0462 | 3.59 | 3.00 | 2.9656 | 53.358 | 3.9256 | 8.0269 | 34.419 |
| tune-faces | deblock-64g | 540 | 0.128 | 6.1026 | 0.5582 | 0.1722 | 0.0572 | 3.01 | 2.57 | 2.9716 | 53.358 | 3.9256 | 8.0283 | 34.419 |
| tune-faces | deblock-128.stored | 540 | 0.128 | 1.1360 | 0.0487 | 0.0067 | 0.0031 | 2.14 | 1.28 | 0.2805 | 13.966 | 1.0526 | 1.8303 | 0.182 |
| tune-faces | deblock-128g.stored | 540 | 0.128 | 1.1381 | 0.0702 | 0.0211 | 0.0218 | 0.97 | 1.05 | 0.2859 | 13.966 | 1.0527 | 1.8313 | 1.078 |
| tune-faces | deblock-64.stored | 540 | 0.128 | 1.1360 | 0.0487 | 0.0067 | 0.0031 | 2.14 | 1.28 | 0.2805 | 13.966 | 1.0526 | 1.8303 | 0.182 |
| tune-faces | deblock-64g.stored | 540 | 0.128 | 1.1381 | 0.0702 | 0.0211 | 0.0218 | 0.97 | 1.05 | 0.2859 | 13.966 | 1.0527 | 1.8313 | 1.078 |
| tune-crowd | source | 540 | 0.176 | 0.4498 | 0.0897 | 0.2737 | 0.0063 | 43.53 | 32.01 | 1.5840 | 12.327 | 1.7289 | 2.2625 | - |
| tune-crowd | off | 540 | 0.176 | 2.9097 | 0.6344 | 0.2826 | 0.0072 | 39.15 | 27.58 | 13.1184 | 34.377 | 4.8772 | 7.8426 | 12.662 |
| tune-crowd | deblock-128 | 540 | 0.176 | 2.3310 | 0.3187 | 0.0391 | 0.0085 | 4.61 | 2.74 | 13.1275 | 34.370 | 4.8691 | 7.7767 | 12.662 |
| tune-crowd | deblock-128g | 540 | 0.176 | 2.3311 | 0.3196 | 0.0392 | 0.0085 | 4.61 | 2.74 | 13.1276 | 34.370 | 4.8691 | 7.7769 | 12.743 |
| tune-crowd | deblock-64 | 540 | 0.176 | 2.3310 | 0.3187 | 0.0391 | 0.0085 | 4.61 | 2.74 | 13.1278 | 34.370 | 4.8691 | 7.7767 | 12.662 |
| tune-crowd | deblock-64g | 540 | 0.176 | 2.3312 | 0.3196 | 0.0392 | 0.0085 | 4.61 | 2.74 | 13.1278 | 34.370 | 4.8691 | 7.7769 | 12.743 |
| tune-crowd | deblock-128.stored | 540 | 0.176 | 0.3790 | 0.0466 | 0.0198 | 0.0026 | 7.52 | 4.53 | 1.5837 | 12.326 | 1.7283 | 2.2520 | 0.188 |
| tune-crowd | deblock-128g.stored | 540 | 0.176 | 0.3790 | 0.0467 | 0.0199 | 0.0027 | 7.49 | 4.51 | 1.5837 | 12.326 | 1.7283 | 2.2521 | 1.054 |
| tune-crowd | deblock-64.stored | 540 | 0.176 | 0.3790 | 0.0466 | 0.0198 | 0.0026 | 7.52 | 4.53 | 1.5837 | 12.326 | 1.7283 | 2.2520 | 0.188 |
| tune-crowd | deblock-64g.stored | 540 | 0.176 | 0.3790 | 0.0467 | 0.0199 | 0.0027 | 7.49 | 4.51 | 1.5837 | 12.326 | 1.7283 | 2.2521 | 1.054 |

## Reading

- **V-64 and V-128 give the same result.** Bit-identical per-frame measures on four clips; on tune-crowd the
  difference is in the fourth decimal of temporal. On real content no 128-px group passes the flatness and gradient
  tests where the 64-px groups did not. (On the synthetic shallow sky they differ on 14% of pixels, so the level
  switch works.) V-64 builds one corner level less.
- **The grain guard does not pay.** It keeps only part of the flat grain (stored, skyline 0.168 → 0.070 against
  0.026 without it) but breaks the seam rule on every clip: the largest added step between equal source codes is
  1.05–1.12 code, against 0.155–0.199 without it (limit 0.25). This looks structural rather than a level-switch
  bug: the guard keeps a pixel at its source value while a neighbour with the same code moves by up to the 1-code
  clamp. It also raises the grid-step share and temporal.
- **Staircases.** Stored grid32 on-grid share falls 0.066–0.274 → 0.0004–0.020 on all clips. The ratio comes to
  about 1 on skyline and clouds and 0.31 on the sunset. On tune-faces and tune-crowd the ratio stays above 1 only
  because off-grid steps fall too; the absolute on-grid share falls by 95% and 93%.
- **Flat residual (output).** −27% skyline, −15% sunset, −20% crowd; −0.6% clouds and −2.4% faces, where little is
  flat.
- **Texture (spec metric 3, limit 1%).** Texture residual within 0.4% of off on every clip. Faces and crowd
  Laplacian −0.3% and −0.8%. On the sky crops the non-flat-mask Laplacian falls more (skyline −30%). Probably
  the non-flat mask there is mostly sky gradient whose 32-px blocks span more than one code, which the 8/16-px
  levels still smooth; this is not yet checked on a sheet.
- **Temporal (spec metric 4, limit +5% over off).** Skyline −10.7%, faces −0.2%, crowd +0.1%, but **sunset +5.7%
  and clouds +6.4%** (+7.1% and +6.8% with the guard). The stored panels show the same (+8.6%, +10.8% over source).
  The likely cause (not yet confirmed) is that the per-frame statistics move a little between frames on slow,
  near-static skies. This fails the proposed limit by a
  small margin; the spec's follow-up for this is temporal smoothing of the pyramid means, reset at scene cuts.
- **Flat grain.** Without the guard the faint grain in flat areas is mostly removed (stored 0.13–0.17 → 0.03–0.05).
  That is the intended effect on dither-like noise, but it is the case the owner's playback review has to judge.

## Recommendation

V-64 with the grain guard off, gradient gate. It passes texture and the seam rule on all five crops. It misses the
temporal limit on two of the three sky crops (+5.7%, +6.4%). The owner chose to fix that with statistics carried
across frames (`deblock-temporal`, then `deblock-motion` with scene-cut resets and motion), not by moving the limit.

Strength 0.5 is not worth running: the reference (RESULTS.md) found it halves the gain and leaves one-code steps.
Not run yet: the 1 ms GPU timing and the auxiliary Tune score.

## Follow-up (2026-12-12): buildings, clips, grain guard removed

**Skyline: are the buildings blurred? No.** `scripts/deblock_edge_buckets.py` on single frames at 2, 10 and 18 s of
the skyline crop (V-64, gradient gate) splits the change by the source's 3×3 code range:

| Frame | Source 3×3 range | Share of crop | Mean \|change\| (codes) | Laplacian, stored (source → on) | Laplacian, output |
| --- | --- | ---: | ---: | ---: | ---: |
| 2 s | ≤ 1 code | 0.895 | 0.181 | −76% | −65% |
| 2 s | 2 codes | 0.029 | 0.000 | −0.2% | −0.1% |
| 2 s | ≥ 3 codes (buildings) | 0.076 | 0.000 | 0.0% | 0.0% |
| 10 s | ≤ 1 code | 0.994 | 0.203 | −82% | −76% |
| 10 s | 2 codes | 0.006 | 0.027 | −7.1% | −6.8% |
| 18 s | ≤ 1 code | 0.908 | 0.172 | −65% | −52% |
| 18 s | 2 codes | 0.023 | 0.000 | 0.0% | 0.0% |
| 18 s | ≥ 3 codes (cloud edges) | 0.070 | 0.000 | 0.0% | 0.0% |

Pixels next to a step of 3 codes or more are not changed at all (largest change 0). The −30% Laplacian of the
non-flat mask is the staircase removed from sky gradient whose 32-px blocks span 2 codes. At 10 s the crop holds no
building. Sheet: `sheets/skyline-t2-v64.png` (top: source | deblocked | |change| × 64; bottom: 40× enhanced, and
the ≥ 3-code mask). The change map is black over the buildings.

**Side-by-side clips (off | V-64).** `HDRSample --source-study … --on-deblock 64 --clip OUT.mov`, 20 s from 1 s of the
sky crops, 2064×576 at 60 fps, 10-bit PQ BT.2020 in ProRes 4444 (intra-only, so the codec adds no frame-to-frame
pumping of its own). Round trip against the raw PQ frame: mean 0.23, p99 0.89 10-bit codes of luma. Files (not in
git, 170–490 MB): `.build/tmp/deblock-eval/clips/{sunset,clouds,skyline}-off-vs-v64.mov`. The measures of these runs
equal the table above exactly. These are the "before" clips for the temporal change.

The clips do show the flicker, more strongly than the float measure. `scripts/deblock_clip_flicker.py` decodes the
10-bit Y′ of each half and counts, inside the source flat mask, the pixels whose code changed since the previous
frame:

| Crop | Changed share, off → on | Mean \|ΔY′\| (10-bit codes), off → on |
| --- | --- | --- |
| sunset | 0.0108 → 0.0211 (×1.96) | 0.0160 → 0.0234 (×1.46) |
| clouds | 0.0128 → 0.0218 (×1.70) | 0.0170 → 0.0240 (×1.41) |
| skyline | 0.0335 → 0.0512 (×1.53) | 0.0520 → 0.0625 (×1.20) |

A staircase holds its 10-bit code from frame to frame. A smooth ramp sits between codes, so a sub-code drift of the
statistics flips more pixels, even on skyline, where the float measure fell (−10.7%). Part of the flips may come
from the ProRes encode, which treats both halves alike; this was not separated. Re-make the "after" clips with the
same command and compare with this script.

**Grain guard removed** from the kernel, `HDRConfiguration`, the probe and HDRSample (`--guard`, the `g` suffix).
The temporal reference on branch `deblock-temporal` takes over keeping the grain. Guard-off output is byte-identical
before and after on 66 files: the probe on the 7 parity frames × 128/64/0 × both gates, and processor and stored
dumps of the sunset crop for 64, 128 and 0.

## Temporal 64t (motion.py round 4 on Metal, branch deblock-temporal-metal)

`--on-deblock 64t`: the port described in `TEMPORAL_METAL.md`, grain guard off. Same five crops and settings as above.
The GPU-only engine (no CPU wait) gives the same numbers as the first port with CPU waits, to the fourth decimal.

| Crop | temporal off | 64 (V-64) | 64t | stored maxAdded 64 / 64t | stored grid32 on 64 / 64t |
| --- | --- | --- | --- | --- | --- |
| sky-skyline | 0.0740 | 0.0661 (-10.7%) | 0.0976 (+32%) | 0.199 / 1.868 | 0.0062 / 0.0684 |
| sky-sunset | 0.0231 | 0.0244 (+5.6%) | 0.0787 (+241%) | 0.164 / 1.407 | 0.0004 / 0.0166 |
| sky-clouds | 0.0145 | 0.0154 (+6.2%) | 0.0551 (+280%) | 0.155 / 1.158 | 0.0024 / 0.0216 |
| tune-faces | 2.9721 | 2.9656 | 2.9677 | 0.182 / 1.882 | 0.0067 / 0.0793 |
| tune-crowd | 13.1184 | 13.1278 | 13.1917 (+0.6%) | 0.188 / 1.986 | 0.0198 / 0.0578 |

Texture stays within 0.1% of off. 64t fails the maxAdded <= 0.25 rule on every crop (V-64: 0.155-0.199).

Paths and cuts (frames include the 0.5 s lead-in): skyline 1230 frames, 171 cuts, grain 844 / clean 386;
sunset and clouds 1230, 238 cuts, 650 / 580; faces 570, 59 cuts, 566 / 4; crowd 570, 187 cuts, 243 / 327.

**False cuts.** In the skyline and sunset crops the reference's cut test (over half of the 64-px cells changed,
`cut_share` 0.5, `cut_level` 2) sits right at its limit: about half the cells cover moving water, so a cut fires every
2-3 frames and restarts the still sky as well. This is the reference's behaviour (the Metal decisions equal it), not a
port bug, and it is the main reason 64t flickers more than off.

**Skyline buildings** (single frames at 2, 10, 18 s, `scripts/deblock_edge_buckets.py`): in the >= 3-code edge bucket
the Laplacian changes 0.0% and the changed share is 0.000 for 64t; strictly, at 2 s, 14 pixels moved (5 above 0.1, at
most 0.37 code) at y 507-512, x 401-407. Sky (<= 1 bucket) Laplacian: 64t -24% / -72% / -65%, V-64 -76% / -82% / -65%.
Sheet: `.build/tmp/deblock-eval/skyline-dump-t/skyline-t2-deblock-64t.png`.

**Side-by-side clips** (20 s from 1 s, ProRes 4444 PQ, same settings as the V-64 clips above),
`scripts/deblock_clip_flicker.py` 10-bit changed-share ratio on / off; frames within 8 frames after a cut or restart
are split out (the study JSON is the optional 4th argument):

| Clip | all frames | within 8 frames of a cut | other frames | V-64 (all) |
| --- | --- | --- | --- | --- |
| sunset | x5.70 (mean abs dY x4.25) | x5.74 (853 frames) | x4.63 (346) | x1.96 |
| clouds | x5.30 | x5.32 (853) | x4.92 (346) | x1.70 |
| skyline | x2.61 | x3.63 (711) | x2.33 (488) | x1.53 |

Clips were made with the first port (CPU waits); the GPU-only engine's study numbers are identical.
