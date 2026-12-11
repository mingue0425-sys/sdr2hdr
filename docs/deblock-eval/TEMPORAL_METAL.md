# Temporal deblock on Metal (port of tools/deblock-reference/motion.py, round 4)

Branch `deblock-temporal-metal` (from `deblock-integrate` 37862fa, with `deblock-motion` 5adfa05 merged).
Port of `MotionDeblock(variant='64')` with its defaults; the grain guard is not ported.

## Stage map (one frame)

| Stage | Where | Work |
| --- | --- | --- |
| CB1 | GPU | Profile sums of the frame y and the running average A: per 64-row band the column sums, per 64-column band the row sums. |
| Sync 1 | CPU, Double | Global shift (`global_motion_px`, up to 64 px) and tile shifts (`tile_motion`, 64-px tiles, +-8 px), ported exactly. |
| CB2 | GPU | One thread per 8x8 cell, for each candidate (in place, global, tile): mean d, mean |d - mean d|, mean |d|, mean d^2, any pixel outside. Predictor choice in candidate order (score < 0.9 best - 0.02). |
| Sync 2 | CPU, Double | Cut test (over half the cells reset or moved > 2 codes), state warp to the chosen predictor's cell, alpha, dead band, variance, noise, counts, medians, path (clean or grain). |
| CB3 | GPU | A update (ping-pong). Clean path: the existing gradient-gate pyramid on y. Grain path: the cells-gate pyramid on A (noise allowance, slack) and the cell plane. Then S and W, the frame-wide mean for the hold (two-stage reduction), the hold, and the deblocked luma (codes; -1 where W = 0). |
| Main kernel | GPU | `nv12LumaSignal` reads the deblocked luma where it is >= 0, dequantize elsewhere. |

All three command buffers run on the engine's own queue and are waited for, so the caller's command buffer only reads
the finished deblocked texture. State is r32Float for parity (A x 2, held S, held W, S, W, output: about 230 MB at
4K); r16Unorm is a later optimisation with a metrics re-check.

Restart (the reference's `cut=True`): the first frame, a size change, a timestamp that goes back or jumps.

## Exactness rules

- `np.rint` is half-to-even: Metal `rint`, Swift `.toNearestOrEven` (also for the per-cell vector rint(v / 8)).
- Search ties: the first strict minimum; 0 unless best < (1 - 0.2) x cost at 0; skip shifts with fewer than n // 2
  (global) or 3/4 valid samples (tile). Tile profiles are NaN outside the frame.
- Medians: `np.median` averages the two middle values for an even count; the fill for cells moved in from outside
  is `nanmedian` of the previous noise, the path switch uses the median of the updated noise.
- Partial cells divide by their real pixel count (cell means and the plane fit).
- Clean path: clip(y + W (S~ - y), +-1). Grain path: y + clip(W (S~ - base(A)) x fade, +-1), base = plane +
  q (rint(A) - plane). Strength is not used by the reference (validated to 1 here... see HDRConfiguration).

## Checks

Parity: `scripts/deblock_temporal_parity.py` runs the reference on synthetic sequences (still clean, still grain 0.2,
intra pan 3 grain, inter pan 3 grain, inter zoom 1% grain, cut at frame 10) and a real sunset crop, and compares
every frame's output and every decision with `HDRSample --temporal-probe`.
