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
| | `sdrTemporalSmoothHold` (16 x 16 threadgroups, always) | When the frame holds, first finishes the last frame's hold (its S, W still in place) into held; then S and W; then the hold mean's per-threadgroup sums. |
| | `sdrTemporalHoldFinal` (indirect) | The frame-wide hold mean, into the record. |
| Main kernel | `nv12LumaSignal` -> `temporalDeblockedCode` | Computes the deblocked code itself from y, S and W, held, A, the cell planes and the record (the hold, then clean or grain output); dequantize where W = 0. |

`sdrTemporalOutput` writes the same code to an r32Float texture only for the probe and the source study
(`HDRProcessor.recordsTemporalDeblockOutput`); playback does not run it.

State (PERF_BUDGET 4.1 item 2): A r16Unorm (codes / 255, steps of 1/257 code), S and W one r32Uint (S x 257 low half,
W x 65535 high half), held S~ and W one r32Uint the same way; a W above 0 never rounds to 0. Main-kernel bindings:
texture 5 A, 6 planes, 8 S and W, 9 held; buffer 4 the record, 5 the cell confidence (1x1 placeholders when off).
About 127 MB at 4K. Restart (the reference's `cut=True`): the first frame, a size change, a timestamp that goes back
or jumps more than 1.5 frame intervals. The engine's textures are rewritten by the next frame, so a frame's main
kernel must run on the same queue before the next frame's deblock (Metal's hazard tracking orders them).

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

### Known difference: 16-bit state

Python keeps A, S and the held values in float64. Quantising A to 1/257 code moves outputs by a few thousandths of
a code on still scenes and flips decisions that sit at a threshold:
- Tile shifts: in the pans most frames have one differing tile, nearly always in the 16-row bottom tile row of a
  720-row frame, where the vertical shift rests on 16 samples. In the zoom 63-77% of the pixels off by more than
  0.1 code lie in tiles whose shift differed.
- The pan errors are not there: at inter-pan3-grain frame 6 only 32 of the 7113 pixels off by more than 0.1 lie in
  a differing tile. They come in cell-sized clusters (about 26 pixels in each of 276 cells) where A itself agrees to
  0.003 code, which fits a per-cell on/off decision (the cells gate of the grain pyramid, range minus allowance
  against 1 code) flipping on the quantised A; the synthetic inter-coded frames put many cells exactly at those
  limits. Not proven: the reference does not log W. They fade (7113, 3187, 337 pixels at frames 6, 10, 13).

### Known difference: exact ties

The reference compares in float64 after dividing (cost / count against 0.8 x zero / count, score against
0.9 best - 0.02). When two candidates are exactly tied in integers (for example a tile cost of 80/4032 against
0.8 x 100/4032), float64 rounding picks one side arbitrarily. Float32 on the GPU cannot reproduce that rounding;
the cross-multiplied comparison picks the mathematically exact side. On such frames 1-3 tile shifts (or a cell's
predictor) differ, and the difference decays by the hold factor 0.875 per frame.

## Tolerance for the 16-bit state (set 2026-12-12)

Metal against the float64 reference, per sequence. `scripts/deblock_temporal_compare.py` checks it after the
per-frame report and exits 1 when a sequence breaks it; `scripts/test_deblock_temporal_tolerance.py` tests the checker.

1. Pixels: no output pixel more than **1.5 codes** from the reference.
2. Cells: the mean of (Metal - reference) over every 8x8 output cell within **0.01 code** (partial cells at the
   right and bottom edges: the mean over their own pixels).
3. Pixels off: a pixel counts as off when it is more than **0.1 code** from the reference (the measure used for the
   7113, 3187, 337 pixel counts above). A run of frames with **1% or more** of the pixels off must end within
   **16 frames** of its first frame.

Decisions (path, cut, noise) are reported, as before, but not part of the tolerance.

### Result: the 16-bit state does not meet criterion 2

| Sequence | 16-bit state (f065945) | 32-bit state (100ef58) | A in 32 bits, S/W and held 16 (experiment, not committed) |
| --- | --- | --- | --- |
| still-clean, still-grain, cut10-grain, sky-sunset | pass (cell max 0.0038-0.0080) | pass | pass |
| intra-pan3-grain | **fail**: cell max 0.025, frames 2, 8, 9, 11 | pass (0.0001) | pass |
| inter-pan3-grain | **fail**: cell max 0.50, frames 3-15, 200-640 cells a frame; at most 1 of them in a tile whose shift differed | pass (0.0001) | **fail**: 0.028 on 1 cell at frame 13 |
| inter-zoom-grain | **fail**: cell max 0.64, frames 1-15, 24-630 cells a frame (0-102 in tiles whose shift differed) | **fail**: cell max 0.44, frames 1-15, 15-134 cells a frame (the exact tie at frame 1) | **fail**, as 32-bit |
| 4K skyline, 33 frames (`.build/tmp/deblock-eval/sky_tol.py`) | **fail**: cell max 0.35, 23 of 33 frames | **fail**: cell max 0.35, frames 6, 18, 19, 28 (the per-cell near-ties) | not run |

Criteria 1 and 3 pass everywhere: worst pixel 1.117 codes (zoom), at most 0.77% of pixels off by more than 0.1
(inter-pan frame 6), so no run at 1% starts. With 0.01 code as the threshold for "off" instead, the pans and the
zoom would have 2-4.5% off from frame 5 and still 1.6-2.8% at frame 15, where the sequences end.

So no version meets criterion 2 on the zoom and the skyline: the float64 ties already break it in 32 bits. The
16-bit state adds the pan failures, and they come from quantising A: with A in 32 bits intra-pan passes and
inter-pan fails on one cell in one frame. A in 32 bits costs 2 x 33 MB at 4K (two ping-pong textures; 127 -> 193 MB).

## Checks

Parity: `scripts/deblock_temporal_parity.py` runs the reference on synthetic sequences (still clean, still grain 0.2,
intra pan 3 grain, inter pan 3 grain, inter zoom 1% grain, cut at frame 10) and a real sunset crop, and compares
every frame's output and every decision with `HDRSample --temporal-probe`.

| Run | Path, cut, noise | Output, max abs difference (codes) |
| --- | --- | --- |
| Synthetic, 7 sequences, 32-bit state (100ef58) | all equal | <= 1.2e-4 except tie frames; inter-zoom-grain: a tie at frame 1 after the restart (integer A) grows to 1.0 code on about 2% of pixels |
| Same, 16-bit state (8619c14 and later) | all equal; 56 frames with a differing tile shift or moved share | still scenes p99.9 0.002-0.01, max 0.05; pans and zoom up to 1.1 (threshold flips, see below) |
| Real 4K sunset, 6 frames, 32-bit | all equal | 4.6e-5 |
| Real 4K skyline from 1.5 s, 33 frames (`.build/tmp/deblock-eval/full4k_ref.py`), 32-bit | all equal, cuts at 9, 10, 23, 27 | 0.925 worst, on 32 x 32 px at frames 6, 18, 28 (per-cell near-ties, gaps 1e-6 to 3.5e-16), decaying x 0.875 |
| Same, 16-bit | all equal | 0.98 worst; p99.9 per frame 0.002-0.07 |

Between the steps: the main-kernel version (80c024f) has the same decisions as the 16-bit one; where the stored luma
is equal its main-kernel output is equal except on 0.12% of those pixels (max 0.07 in the output's units, float
rounding). The fused smooth-and-hold pass (f065945) is bitwise identical to 80c024f (240 probe files, 33 skyline
dumps).

Non-temporal paths are unchanged: 42 `--deblock-probe` files (7 frames x 128/64/0 x both gates) and 21 processor
and stored dumps of the sunset crop (off, 64, 128, 0) are byte-identical to the files from before the port, after every step.

## GPU time at 4K (Apple M2 8 GB)

### Whole frame, by step

`HDRSample --temporal-probe .build/tmp/deblock-eval/probe4k --whole-frame`: 60 frames of `sdr_t600` from 1 s
(3840 x 2160, neutral chroma), `PlayerOptions` base configuration, one command buffer per frame holding the whole
processing (deblock + main kernel), first 5 frames skipped. The four builds ran interleaved, three rounds; the table
gives the median of the three p50s and p95s. No CPU wait for the GPU inside a frame in any of them; the harness
waits once per frame after commit to time it. Other apps used 3-18% of the GPU between runs.

| Commit | Step | 64t p50 / p95 (ms) | off p50 (ms) | Added by the deblock (p50) | Engine memory |
| --- | --- | --- | --- | --- | --- |
| 100ef58 | GPU only, one command buffer | 27.6 / 31.1 | 6.2 | 21.4 ms | 327 MB |
| 8619c14 | 16-bit state | 25.7 / 27.6 | 6.2 | 19.5 ms | 227 MB |
| 80c024f | output in the main kernel | 24.7 / 27.3 | 6.2 | 18.5 ms | 127 MB |
| f065945 | smooth and hold in one pass | 24.9 / 26.3 | 6.2 | 18.6 ms | 127 MB |

The last two are within run-to-run noise (about +-0.5 ms). Halving the traffic took 2.8 ms off; the remaining 18.6 ms
are far over a 10 ms share for everything we add, so traffic is not the main cost any more.

### Engine alone, with and without CPU sync (before the steps above)

`HDRSample --temporal-probe .build/tmp/deblock-eval/probe4k --timing`: 90 frames of `sdr_t600` from 1 s
(3840 x 2160 Y planes), engine only, first 5 frames skipped. Same machine, back to back, load average 5.7-6.0.

| Version | CPU sync per frame | Command buffers | Path | GPU p50 / p95 (ms) | Main-thread CPU p50 (ms) | Wall p50 (ms) |
| --- | --- | --- | --- | --- | --- | --- |
| 423521d (first port) | **yes**, 3 x `waitUntilCompleted` | 3 (GPU = sum) | clean | 29.2 / 42.8 | 17.7 (motion search, cell state) | 47.8 |
| | | | grain | 29.4 / 43.0 | 16.2 | 51.5 |
| 100ef58 | **no** | 1 (inside the caller's) | clean | 24.6 / 28.9 | 0.05 (encode only) | – |
| | | | grain | 25.9 / 26.9 | 0.05 | – |

The probe itself waits once per frame after commit to read the record and time it; the engine does not. In
`HDRProcessor` the temporal encode is 0.04-0.05 ms CPU (p50, 1230-frame source studies).
For scale, `HDRBenchmark` 4K NV12 `calibrated-v6-youtube` without deblock measured 3.03 ms p50 on this machine at the
same time (PERF_BUDGET's reference: 1.66 ms), so the machine was about 1.8x slower or busier than the reference run.

Left from PERF_BUDGET 4.1: the A-side profile and the cell gate statistics in the A update, and a fast path for
clean frames without motion.
