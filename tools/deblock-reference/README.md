# SDR luma deblock: CPU reference

A numpy reference of the deblock in `docs/superpowers/specs/2026-12-12-sdr-luma-deblocking-design.md`, the design's
metrics, a synthetic comparison of the three variants, and an uncompiled Metal/Swift draft for the chosen one.
Nothing here is built by SwiftPM; the engine is unchanged.

| File | What it is |
| --- | --- |
| `deblock_reference.py` | The filter: 8x8 cell stats, pyramid 16...128, per-level bilinear group means with seam blending, clamp, strength. Variants `block`, `64`, `128`; gates `union` (design), `gradient` (round 2 pick), `robust` (study only); `keep_grain` grain-dot guard. |
| `metrics.py` | Design metrics 1-4 on stored luma in code units, plus `max_added_step` (the 0.25-code seam rule). Names follow plan Task 5. |
| `synthetic.py` | VP9-like frames: DC-only blocks where the truth spans < 0.8 code, per-pixel rounding elsewhere; texture, 3- and 2-code edges, grain patch; optional per-frame grain (`grain_std`). `make_sequence` (round 4): moving sequences, pans, a zoom and a cut, coded intra or inter (skipped blocks follow the picture). |
| `compare.py` | Runs off and 24 settings (3 variants x range 1/2 x strength 0.5/1 x clamp 0.5/1) on two scenes, prints the table, writes `results.json`, names the pick. |
| `grain_study.py` | Round 2: union/gradient/robust gate x V-64/V-128 x guard on/off on clean and grainy frames, prints the table, writes `grain_results.json`. |
| `temporal.py` | Round 3 (branch deblock-temporal): the temporal deblock, a running average with per-cell resets, the `cells` gate with a noise allowance, and a correction against each cell's plane. Python only. |
| `temporal_study.py` | Round 3: R2 settings against the temporal deblock on clean, grainy (std 0.2/0.35/0.5) and panning frames, writes `temporal_results.json`. |
| `motion.py` | Round 4 (branch deblock-motion): round 3 plus motion candidates (global and 64-px tiles), a per-cell predictor, a correction from the rounded average, a held smooth value, scene-cut reset and an 8-frame fade-in. Python only. |
| `motion_study.py` | Round 4: R2, R3 and R4 on 24-frame pans (1-16 px, intra and inter coded), a zoom and cuts, with and without grain, writes `motion_results.json`. |
| `test_motion.py` | Round 4 unit tests. |
| `flicker_mc.py` | Motion-compensated flicker (branch flicker-mc): the old clip measure (`scripts/deblock_clip_flicker.py`) next to the same measure after the source's motion is taken out, and a low-pass measure of what is left. Library and command line for an off \| on HDRSample clip; numpy and ffmpeg only. |
| `flicker_mc_study.py` | Off against R2 V-64 and R4 on synthetic still, panning, zooming and cut scenes, both measures; writes `flicker_mc_results.json`. |
| `test_flicker_mc.py` | Tests for `flicker_mc.py` (the last runs the command line on an ffmpeg-made ProRes clip). |
| `FLICKER_MC.md` | What the measures mean, how to run it on the Mac's clips, and the synthetic table (in Korean). |
| `test_deblock_reference.py` | Unit tests mirroring the plan's Swift tests (Tasks 2, 3, 5). |
| `RESULTS.md` | The numbers and the pick. |
| `draft/SDRDeblock.metal.draft` | Metal kernels and the `nv12LumaSignal` change. **Not compiled.** |
| `draft/DeblockGlue.swift.draft` | Configuration, parameters, pipelines, atlas pool and encoder passes. **Not compiled.** |
| `draft/cpu-check/` | Runs the Metal draft on the CPU through a C++ stand-in for the Metal types and compares it with the reference. |

```sh
python3 -I tools/deblock-reference/test_deblock_reference.py      # ~1 s
python3 -I tools/deblock-reference/compare.py                     # ~3 min (12 frames, 2 scenes); --quick: 4 frames
python3 -I tools/deblock-reference/grain_study.py                 # ~4 min (8 frames, 5 scenes); --quick: 3 frames
python3 -I tools/deblock-reference/temporal_study.py              # ~5 min (12 frames, 7 scenes); --quick: 8 frames
python3 -I tools/deblock-reference/test_motion.py                 # ~1 min
python3 -I tools/deblock-reference/motion_study.py                # ~6 min (24 frames, 19 scenes, 4 jobs); --quick: 3 scenes
python3 -I tools/deblock-reference/test_flicker_mc.py             # ~15 s (one test needs ffmpeg)
python3 -I tools/deblock-reference/flicker_mc_study.py            # ~3 min (24 frames, 11 scenes, 4 jobs); --quick: 3 scenes
python3 -I tools/deblock-reference/draft/cpu-check/check_draft.py # needs clang++ or g++
```

Seams. The design leaves the level-switch seam to the builder. The reference blends instead of choosing one level
per pixel: each level's weight is the bilinear interpolation of corner flags (1 where every quad touching the corner
is usable), so it falls to 0 across one quad and is exactly 0 in an unusable quad; levels are mixed bottom-up
(`result = mix(result, value_L, w_L)`), which the GPU evaluates top-down with an early exit. Above level 8 the
border quads are not used, because a group mean held flat to the frame edge can sit half a code off the edge pixels.
