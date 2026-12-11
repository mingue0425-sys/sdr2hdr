# Scoring parallelism (branch `scoring-parallel`)

Made from `calibration-scoring-speedups` (e93fc0a). Written without a Swift
compiler, so nothing here has been built or run yet: the Mac check below is
the first build.

## What changed

All changes are marked `[scoring-parallel]` in the code.

1. **Scenes are scored in parallel** (`Sources/HDRCalibration/ScoringParallelism.swift`,
   `V2EvaluationEngine.evaluate` in `V2Runner.swift`). After a family (or a
   pair) is rendered, its scenes become jobs; up to N worker threads score them
   with `V2MetricsEvaluator.evaluateScene`. Each job writes its own result slot
   and the videos are assembled from the slots in the serial order, so every
   sum and list is built in the same order as before. GPU rendering is not
   touched and stays serial.
2. **The absolute scene evaluation is computed once, not twice.** With
   absolute and shape scoring together (`evaluateAbsoluteAndShape`, every
   preset-study row), the old loop ran `evaluateScene` on the unscaled frames
   for the absolute score and again inside the shape score. A job now runs it
   once and uses it for both: same function, same inputs. Scene scoring work
   per row falls from three `evaluateScene` calls to two (about a third less,
   including a third of the PQ/ICtCp `pow` calls).
3. **Log terms are shared** (`V2Metrics.swift`). `evaluateScene` computes
   `|log((generated + 1) / (reference + 1))|` once per paired sample and the
   luminance error and the ten region errors sum those terms, in the same index
   order and with the same counts, instead of each recomputing them (about 3x
   fewer `log` calls).

Not done: a vectorised `pow` (vForce `vvpow`/`vvpowf`, simd). Apple does not
promise that those return the same bits as libm `pow`/`powf`, so the scores
could change in the last bit; a lookup table was already rejected for the same
reason.

## Settings

| Environment variable | Effect |
| --- | --- |
| `SDR2HDR_SCORING_PARALLEL=0` (or `off`, `false`, `no`) | Parallelism off: every scene on the calling thread, as before. |
| `SDR2HDR_SCORING_THREADS=N` | At most N worker threads (never more than the active cores). `1` also turns it off. |
| neither | 4 threads (`ScoringParallelism.defaultThreadCap`), kept low because the Mac often runs other heavy jobs. |

`preset-study` prints the value it uses on stderr, e.g.
`[HDRCalibrate preset-study] scoring threads: 4`. Changes 2 and 3 have no
switch; they are exact rewrites.

Extra memory with parallelism on: per running job, the job's temporary arrays
and (shape scoring) one scaled copy of that scene's generated samples. Small
next to the prepared frames, but measure it on the 8 GB machine (step 4).

## Mac check list

1. **Build:** `swift build -c release` (no new warnings in `HDRCalibration`
   under Swift 6 strict concurrency; the new types are `@unchecked Sendable`
   boxes like the rest of the code base).
2. **Tests:**
   `swift test --filter ScoringParallelismTests` (index order, off switch,
   parallel vs serial scene scores byte-identical, shared log terms equal the
   former region errors bit for bit), then `swift test --filter HDRCalibrationTests`.
3. **Tune scores bit-identical, parallel off vs on:** run one Tune/Validation
   phase twice with
   `scripts/scoring-parallel-check.sh .build/scoring-check -- --manifest <manifest> --phase <phase> [args]`
   (e.g. the dark-gate or the short Tune command used for e4b41b5's 86-window
   check). It runs `SDR2HDR_SCORING_PARALLEL=0` then `SDR2HDR_SCORING_THREADS=4`
   into two output directories and compares every JSON/JSONL output; expect
   `IDENTICAL`. It refuses `--phase test` (Test is read once). Optionally
   compare one output against a run of `calibration-scoring-speedups` too:
   changes 2 and 3 apply with parallelism off as well.
4. **Time, peak memory, swap:** the same script prints `real`, maximum
   resident set size, peak memory footprint and swap growth for each run.
   Note them in the report for off and on; stop if swap grows by more than
   200 MB. If the Mac is busy, try `THREADS=2` as well.
