# Temporal deblock on Metal (port of tools/deblock-reference/motion.py, round 4)

Branch `deblock-temporal-metal` (from `deblock-integrate` 37862fa, with `deblock-motion` 5adfa05 merged).
Port of `MotionDeblock(variant='64')` with its defaults; the grain guard is not ported.

## Stage map (one frame, GPU only, no CPU wait)

`TemporalDeblockEngine.encode(y:restart:configuration:commandBuffer:)` encodes two compute encoders into the
caller's command buffer (`HDRProcessor` puts them before its main encoder). Nothing calls `waitUntilCompleted`.
Every decision the reference makes on the CPU is made on the GPU and written to a per-frame `TemporalFrame` record
(ring of 3, shared storage). The CPU reads a record only after its command buffer has completed, for logs and the probe.

| Encoder | Kernels | Work |
| --- | --- | --- |
| 1 decisions | `sdrTemporalBegin`, column/row sums, `sdrTemporalProfiles` | Clear the record; profile sums of y and of A - y per 64-px band. |
| | `sdrTemporalGlobalShift` (2 x 160 threads), `sdrTemporalTileMatch` | Global shift (up to 64 px) and tile shifts (64-px tiles, +-8 px). Comparisons are cross-multiplied in sum units so no division rounds. |
| | `sdrTemporalCandidates`, `sdrTemporalCutTest` | Per 8x8 cell, predictor choice (in place, global, tile; score < 0.9 best - 0.02); cut test with atomics (over half the cells reset or moved > 2 codes). |
| | median clear / histHigh / findHigh / histLow / findLow | Exact median of the old noise (radix select on the float bits, two 16-bit passes): the fill for cells moved in from outside. |
| | `sdrTemporalCellState` | Cut decision, state warp, alpha, dead band, variance, noise, counts (float4 ping-pong), cell gate and confidence, count max. |
| | median of the new noise, `sdrTemporalFlags` | Path (clean or grain), hold on or off; writes the indirect dispatch arguments from a branch table (0 clean, 1 grain, 2 hold). |
| 2 filter | `sdrTemporalUpdateAverage` | A update (ping-pong; restart copies y). |
| | indirect: clean pyramid on y (`sdrDeblockCellStats/Reduce/Corners`) or grain pyramid on A (`sdrTemporalCellStats/Reduce/Corners`) | Only the chosen path runs; the other gets zero threadgroups. |
| | smooth, hold partial, hold final (indirect), output | S and W, the frame-wide hold mean, the hold, the deblocked luma (codes; -1 where W = 0). |
| Main kernel | `nv12LumaSignal` | Reads the deblocked luma where it is >= 0, dequantize elsewhere. |

State is r32Float / float buffers for parity (about 327 MB at 4K). Restart (the reference's `cut=True`): the first
frame, a size change, a timestamp that goes back or jumps more than 1.5 frame intervals.

The first port (2fff35d to 423521d) used three command buffers on the engine's own queue with a CPU wait after each
(motion search and cell state on the CPU in Double). `docs/PERF_BUDGET.md` on `perf-budget` (4.1, item 1) names
these waits as the first thing to remove: they serialise the display-link callback with the GPU, including the
previous frame's remaining work.

## Exactness rules

- `np.rint` is half-to-even: Metal `rint`, Swift `.toNearestOrEven` (also for the per-cell vector rint(v / 8)).
- Search ties: the first strict minimum (the smaller shift); 0 unless best < (1 - 0.2) x cost at 0; skip shifts with
  fewer than n // 2 (global) or 3/4 valid samples (tile). Tile profiles are NaN outside the frame.
- Medians: `np.median` averages the two middle values for an even count; the fill for cells moved in from outside
  is `nanmedian` of the previous noise, the path switch uses the median of the updated noise.
- Partial cells divide by their real pixel count (cell means and the plane fit).
- Clean path: clip(y + W (S~ - y), +-1). Grain path: y + clip(W (S~ - base(A)) x fade, +-1), base = plane +
  q (rint(A) - plane). Strength is not used by the reference.

### Known difference: exact ties

The reference compares in float64 after dividing (cost / count against 0.8 x zero / count, score against
0.9 best - 0.02). When two candidates are exactly tied in integers (for example a tile cost of 80/4032 against
0.8 x 100/4032), float64 rounding picks one side arbitrarily. Float32 on the GPU cannot reproduce that rounding;
the cross-multiplied comparison picks the mathematically exact side. On such frames 1-3 tile shifts (or a cell's
predictor) differ, and the difference decays by the hold factor 0.875 per frame.

## Checks

Parity: `scripts/deblock_temporal_parity.py` runs the reference on synthetic sequences (still clean, still grain 0.2,
intra pan 3 grain, inter pan 3 grain, inter zoom 1% grain, cut at frame 10) and a real sunset crop, and compares
every frame's output and every decision with `HDRSample --temporal-probe`.

| Run | Path, cut, noise | Output, max abs difference (codes) |
| --- | --- | --- |
| Synthetic, 7 sequences | all equal | <= 1.2e-4 except tie frames; inter-zoom-grain: a tie at frame 1 after the restart (integer A) grows to 1.0 code on about 2% of pixels |
| Real 4K sunset, 6 frames | all equal | 4.6e-5 |
| Real 4K skyline from 1.5 s, 33 frames (`.build/tmp/deblock-eval/full4k_ref.py`) | all equal, cuts at 9, 10, 23, 27 | 0.925 worst, on 32 x 32 px at frames 6, 18, 28 (per-cell near-ties, gaps 1e-6 to 3.5e-16), decaying x 0.875 |

Non-temporal paths are unchanged: 42 `--deblock-probe` files (7 frames x 128/64/0 x both gates) and 21 processor
and stored dumps of the sunset crop (off, 64, 128, 0) are byte-identical to the files from before the port.

## GPU time at 4K (Apple M2 8 GB)

`HDRSample --temporal-probe .build/tmp/deblock-eval/probe4k --timing`: 90 frames of `sdr_t600` from 1 s
(3840 x 2160 Y planes), engine only, first 5 frames skipped. Same machine, back to back, load average 5.7-6.0.

| Version | CPU sync per frame | Command buffers | Path | GPU p50 / p95 (ms) | Main-thread CPU p50 (ms) | Wall p50 (ms) |
| --- | --- | --- | --- | --- | --- | --- |
| 423521d (first port) | **yes**, 3 x `waitUntilCompleted` | 3 (GPU = sum) | clean | 29.2 / 42.8 | 17.7 (motion search, cell state) | 47.8 |
| | | | grain | 29.4 / 43.0 | 16.2 | 51.5 |
| this version | **no** | 1 (inside the caller's) | clean | 24.6 / 28.9 | 0.05 (encode only) | – |
| | | | grain | 25.9 / 26.9 | 0.05 | – |

The probe itself waits once per frame after commit to read the record and time it; the engine does not. In
`HDRProcessor` the temporal encode is 0.04-0.05 ms CPU (p50, 1230-frame source studies).
For scale, `HDRBenchmark` 4K NV12 `calibrated-v6-youtube` without deblock measured 3.03 ms p50 on this machine at the
same time (PERF_BUDGET's reference: 1.66 ms), so the machine was about 1.8x slower or busier than the reference run.

The engine is about 25 ms of GPU per 4K frame: over the whole 16.7 ms frame and far over a 10 ms budget for
everything we add. Next steps from PERF_BUDGET 4.1: 16-bit state (A r16Unorm, S/W r16Float, held W r8Unorm,
327 -> about 113 MB), fusing the output pass into the main kernel, smooth and hold partial in one pass, the A-side
profile and cell gate statistics in the A update, and a fast path for clean frames without motion.
