# improve-candidates

Small cloud-side trials behind `docs/IMPROVE_CANDIDATES.md` (Korean write-up, ranking and next steps).
Python 3 + numpy and ffmpeg with libvpx-vp9 only; no Swift. Run from the repository root with `python3 -I`.

| file | what |
|---|---|
| `caption_levels.py` | caption/logo white vs skin under v10 + presentation at several EDR headrooms |
| `ladder_study.py` | VP9 constant-quality ladder of a synthetic sky; banding, 8 px grid, low-frequency flicker; plain / V-64 / grain |
| `deflicker_study.py` | coarse (32 px) temporal smoothing of decoded Y against codec pumping, with a brightness-step check |
| `make_ladder.sh` | Mac: same clip at several bits-per-pixel levels (VP9 8-bit, two-pass) for viewing and measuring |
| `v10_model.py` | copy of upgrade-hdr-look `tools/hdr-look/v10_model.py` (ed8cd23) |
| `banding.py` | copy of the CAMBI-style banding score from upgrade-metrics `tools/artifact-metrics/artifact_metrics.py` (30d5421) |

Results are synthetic; confirm on real clips on the Mac before changing the engine.
