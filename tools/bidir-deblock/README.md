# Bidirectional temporal deblock in Metal (offline)

The offline mode O2 of `tools/deblock-reference/O2_BIDIR.md` (`bidir.py`, mode `both`) in the Swift/Metal engine.
Off by default and in every preset: `HDRConfiguration.sdrDeblockTemporalFuture` (needs `sdrDeblockTemporal`).

How it works
- `TemporalDeblockBackwardPass` (Sources/HDRCore/SDRTemporalDeblock.swift) runs a second temporal deblock engine
  over a chunk of frames backwards, updates only, and keeps each frame's running average (r16Unorm) and cell state.
- `HDRProcessor.prepareTemporalDeblockFuture(_:keep:)` runs it over the next frames (the chunk plus a look-ahead) and
  queues the backward states of the first `keep`; each following `process` of the same pixel buffer mixes its state
  in (`sdrTemporalBidirCells`, `sdrTemporalBidirAverage` in SDRToHDR.metal). The output pass is round 4's, on the
  mixed state; the hold runs forward. A frame that is not the next queued one drops the queue (forward deblock only),
  so playback, which never prepares states, is unchanged even with the setting on.
- Memory: about 19 MB per kept 4K frame (average + cell state), plus the backward engine (same as the forward one).

Tools
- `HDRSample --temporal-probe DIR --future`: the whole sequence's backward pass first, then every frame mixed;
  `MODE=both python3 -I scripts/deblock_temporal_parity.py ...` writes the matching reference and
  `scripts/deblock_temporal_compare.py` checks the same tolerance as the past-only port.
- `HDRSample --source-study ... --on-deblock 64b` (or `128b`): off | bidirectional clip; frames are read in chunks of
  `--future-chunk` (default 16) with `--future-lookahead` (default 16) more frames read for each backward pass.
- `tools/artifact-metrics/artifact_metrics.py` (from branch upgrade-metrics) and
  `tools/deblock-reference/flicker_mc.py` measure banding, blockiness and flicker of the clips.
- `mac/run-mac.sh`: build, tests, parity (past and both) and the sky-clip measures of 64t against 64b, in a new
  worktree; results in `.build/mac-run/<time>/SUMMARY.md`.

Not checked yet: nothing here has been compiled or run on a Mac (the cloud has no Swift/Metal toolchain). The Python
side (`MODE=both` reference) was checked against `bidir.BidirectionalDeblock.run` (max difference 7.6e-6 codes).
