# Highlight recovery, offline: shot-bounded and both directions

Branch `upgrade-highlight-offline`, from `integration` (f6fd751), with the
`highlight-temporal` study (c8400b1) brought in unchanged. Python only; no
Metal or Swift is changed. This is item O3 of the upgrade list: can the
offline path (the whole clip known before any frame is written) bring
highlight-recovery flicker inside the +5% line that holds merge step 16?

Files:

- `hr_offline.py`: `OfflineRecovery` (three passes, below)
- `temporal_study.py`: new methods `offline ...`, and edge-band numbers
  (`band_flicker`, `band_accuracy`) for every method
- `offline_report.py`: prints the tables below from the JSON
- `offline_results.json`: the run these tables come from
- `offline_ablation.json`: the settings tried on moving reflections (finding 4)
- `test_offline.py`: 5 tests (`python3 -I test_offline.py`)

Reproduce: `python3 -I temporal_study.py OUT --jobs 4 --methods "off;per-frame;per-frame 1/4;temporal;temporal 1/4;offline maps only;offline;offline 1/4" --json offline_results.json`
then `python3 -I offline_report.py OUT/offline_results.json`.

Same synthetic sequences, engines, metric and pass line as
`TEMPORAL_RESULTS.md` (flicker ≤ 1.05 × off; object and peak flicker ≤ 1.05 ×
off or below 0.003 stops), so the numbers compare directly; the realtime
rows here are re-run and match that document. One correction to it: the
sequences are 640×360, not 320×180 (`synth.W, synth.H`).

New measurement, **edge band**: the same motion-followed flicker and the
same accuracy, over highlight pixels (grown 2 px) that are not clipped in
all three channels, that is the partly clipped rim that `hr_core` rebuilds
pixel by pixel. This is where `TEMPORAL_RESULTS.md` found most of the
remaining flicker.

## Method

`OfflineRecovery(engine).run(frames)`:

1. **Shots.** `frame_stats` for every frame and the same cut test as the
   realtime state (16×9 log-luma grid, clipped share). Nothing below crosses a
   cut.
2. **Map statistics in both directions** (`offline maps only`). k, glow and q
   go through the realtime running average with dead band forwards and
   backwards inside the shot, and the two are averaged (zero phase, no lag).
   The dome is rebuilt from them with each frame's own geometry, then averaged
   with the domes of ±2 frames where the blob is inside in every frame and the
   dome moved less than 0.04 stops.
3. **Per-pixel gain along each highlight's motion** (`offline`). The
   recovered gain in stops, G = log2(recovered scene luminance / SDR
   luminance), is averaged over ±2 frames (Gaussian weights, σ 1.5 frames)
   along each highlight's own motion. Motion comes from the frames, not from
   the synth: highlights are labelled (any-channel clip weight > 0.05),
   tracked by their coverage-weighted centre to the nearest blob of similar
   size, and the neighbour's G is read at the shifted position. A neighbour
   value more than 0.25 stops from the current one is not used. Colour is
   each frame's own.

All parameters were set before the first measurement and not tuned on the
results. With the filtering switched off the output equals `hr_core.recover`
exactly (tested, max difference 9e-16).

`1/4` rows use maps at a quarter of the frame each way (as the Metal draft
does at 4K) with max pooling; the other rows use full-resolution maps.

## Results

### Sequences passing, and the worst one

| engine | method | sequences passing | worst flicker vs off | worst sequence |
|---|---|---:|---:|---|
| edr-4x | per-frame | 2 / 9 | +58% | moving reflections, no noise |
| edr-4x | temporal | 2 / 9 | +56% | moving reflections, no noise |
| edr-4x | offline maps only | 3 / 9 | +55% | moving reflections, no noise |
| edr-4x | offline | 7 / 9 | +58% | moving reflections, no noise |
| edr-4x | offline 1/4 | 6 / 9 | +39% | moving reflections, no noise |
| pq-1000 | per-frame | 0 / 9 | +78% | moving reflections, no noise |
| pq-1000 | temporal | 0 / 9 | +74% | moving reflections, no noise |
| pq-1000 | offline maps only | 0 / 9 | +73% | moving reflections, no noise |
| pq-1000 | offline | 7 / 9 | +56% | moving reflections, no noise |
| pq-1000 | offline 1/4 | 4 / 9 | +35% | moving reflections, no noise |

### Key numbers (pq-1000)

| sequence | method | accuracy | flicker vs off | core | peak | edge band flicker | edge band accuracy | verdict |
|---|---|---:|---:|---:|---:|---:|---:|---|
| moving lights | off | 0.371 | 0.0154 | 0.0040 | 0.0003 | 0.0240 | 0.288 |  |
|  | per-frame | 0.168 | +30% | 0.0085 | 0.0070 | 0.0285 | 0.150 | over (px, obj, peak) |
|  | temporal | 0.168 | +19% | 0.0044 | 0.0043 | 0.0287 | 0.151 | over (px, obj, peak) |
|  | offline maps only | 0.168 | +19% | 0.0043 | 0.0043 | 0.0288 | 0.151 | over (px, obj, peak) |
|  | offline | 0.166 | -12% | 0.0027 | 0.0008 | 0.0217 | 0.147 | pass |
|  | offline 1/4 | 0.190 | -3% | 0.0027 | 0.0016 | 0.0244 | 0.164 | pass |
| moving reflections | off | 0.357 | 0.0141 | 0.0057 | 0.0020 | 0.0200 | 0.016 |  |
|  | per-frame | 0.110 | +38% | 0.0090 | 0.0097 | 0.0239 | 0.068 | over (px, peak) |
|  | temporal | 0.110 | +35% | 0.0087 | 0.0075 | 0.0238 | 0.074 | over (px, peak) |
|  | offline maps only | 0.110 | +35% | 0.0086 | 0.0077 | 0.0237 | 0.074 | over (px, peak) |
|  | offline | 0.112 | +22% | 0.0044 | 0.0014 | 0.0262 | 0.098 | over (px) |
|  | offline 1/4 | 0.175 | +11% | 0.0048 | 0.0025 | 0.0235 | 0.112 | over (px) |
| slow brightening | off | 0.360 | 0.0109 | 0.0040 | 0.0016 | 0.0162 | 0.284 |  |
|  | per-frame | 0.184 | +36% | 0.0050 | 0.0038 | 0.0220 | 0.142 | over (px, peak) |
|  | temporal | 0.177 | +29% | 0.0048 | 0.0037 | 0.0209 | 0.129 | over (px, peak) |
|  | offline maps only | 0.185 | +33% | 0.0046 | 0.0032 | 0.0218 | 0.142 | over (px, peak) |
|  | offline | 0.183 | +3% | 0.0034 | 0.0025 | 0.0169 | 0.139 | pass |
|  | offline 1/4 | 0.197 | +2% | 0.0032 | 0.0029 | 0.0171 | 0.160 | pass |
| moving lights, no noise | off | 0.368 | 0.0076 | 0.0004 | 0.0002 | 0.0128 | 0.284 |  |
|  | per-frame | 0.168 | +68% | 0.0067 | 0.0066 | 0.0167 | 0.148 | over (px, obj, peak) |
|  | temporal | 0.169 | +45% | 0.0023 | 0.0035 | 0.0171 | 0.149 | over (px, obj, peak) |
|  | offline maps only | 0.169 | +45% | 0.0023 | 0.0037 | 0.0172 | 0.150 | over (px, obj, peak) |
|  | offline | 0.167 | -8% | 0.0007 | 0.0005 | 0.0115 | 0.146 | pass |
|  | offline 1/4 | 0.189 | +11% | 0.0006 | 0.0011 | 0.0143 | 0.163 | over (px) |
| moving reflections, no noise | off | 0.354 | 0.0080 | 0.0039 | 0.0020 | 0.0098 | 0.011 |  |
|  | per-frame | 0.110 | +78% | 0.0085 | 0.0099 | 0.0144 | 0.067 | over (px, peak) |
|  | temporal | 0.110 | +74% | 0.0082 | 0.0076 | 0.0143 | 0.073 | over (px, peak) |
|  | offline maps only | 0.110 | +73% | 0.0081 | 0.0078 | 0.0143 | 0.074 | over (px, peak) |
|  | offline | 0.111 | +56% | 0.0040 | 0.0010 | 0.0175 | 0.098 | over (px) |
|  | offline 1/4 | 0.174 | +35% | 0.0040 | 0.0022 | 0.0148 | 0.112 | over (px) |

The full tables for both engines and all 8 methods are at the end.

### Findings

1. **Both directions on the map statistics alone does nothing.**
   `offline maps only` is within 1% of the realtime `temporal` on every
   sequence except slow brightening, where it is a little worse (pq +33%
   against +29%); pq moving lights is +19% for both. The realtime carry-over already
   took what the maps can give; the step 16 flicker is not a lag problem.
2. **Averaging the per-pixel gain along each highlight's motion does.**
   `offline` passes 7 of 9 sequences on both engines (realtime `temporal`:
   0 of 9 on pq, 2 of 9 on edr). Pixel flicker is below off on lights, still,
   noisy and cut sequences (pq moving lights −12%, no noise −8%, noise 2.0
   −14%, two cuts −8%) and +3% on slow brightening. Core flicker roughly
   halves again against `temporal` (pq moving lights 0.0044 → 0.0027) and
   peak flicker drops from 0.0043 to 0.0008.
3. **Accuracy is unchanged or a little better** (pq moving lights 0.168 →
   0.166, slow brightening 0.184 → 0.183), except reflections (0.110 →
   0.112).
4. **Moving reflections still fail**: pq +22% (no noise +56%), edr +18%
   (+58%). Peak flicker passes there now (0.0075 → 0.0014); what is left is
   pixel flicker, and the edge band gets a little worse than per-frame (pq
   0.0239 → 0.0262) and less accurate (0.068 → 0.098). It is not the
   tracking: frame to frame, the tracked centre of each reflection wobbles
   by 0.01–0.12 px on average against its true motion (0.24 px at most). It
   is not the filter settings either: a ±1 window, a 0.1-stop gate, both,
   and the gain filter without the map step all land at +22% to +28% on pq
   moving reflections (`offline_ablation.json`). These
   highlights are 2–6 px wide; my reading (not proven) is that their rebuilt
   shape changes with their sub-pixel position, which no averaging of a
   gain that moves with them can remove. A fix would be in the per-pixel
   step for very small highlights (for example fitting one shape per
   tracked highlight and moving it), not more smoothing.
5. **Scene cuts**: found at exactly 16 and 32 on both engines, no false cuts
   anywhere. The frames after a cut use nothing from before it (tested).
   Accuracy after a cut matches per-frame (pq 0.0979 vs 0.0973).
6. **Full-resolution maps against 1/4 (the edge band).** With the offline
   filter, full-resolution maps are better on every sequence except moving
   reflections:
   - edge band flicker: pq moving lights 0.0217 (1/4: 0.0244), no noise
     0.0115 (0.0143), noise 2.0 0.0470 (0.0494); reflections 0.0262 (0.0235)
   - edge band accuracy: better at full resolution everywhere (pq moving
     lights 0.147 vs 0.164, reflections 0.098 vs 0.112)
   - overall: 7 of 9 pass at full resolution, 4 of 9 (pq) and 6 of 9 (edr) at
     1/4; at 1/4 moving lights with no noise is still +11%.
   So the 1/4 map is a real part of the edge band, and offline should use
   full-resolution maps. On reflections the 1/4 map flickers less (+11% vs
   +22%) only because it blurs the small highlights, and costs accuracy
   (0.175 vs 0.112).

## Cost

Measured here (Python, NumPy, 640×360, 4 jobs at once on 4 cores, so the
absolute times are slow): per-frame 1.28 s per frame, realtime `temporal`
1.38 s, `offline` 1.68 s (+31% over per-frame), `offline 1/4` 0.90 s. The
extra is the labelling, tracking and four warped reads of the gain.

At 4K on the Mac (estimate from PERF_BUDGET 3.1, not measured): the maps
are 16 times larger at full resolution than the 960×540 draft. The jump
flood alone goes from 183–912 MB to about 3–15 GB of traffic per frame, the
rest of the map passes from about 200 MB to about 3 GB, so about 0.1–0.3 s
of GPU time per 4K frame at 65 GB/s. The gain filter itself is small (five
16-bit gain frames of 17 MB each, about 0.1 GB per frame). A 3-minute 30 fps
clip would take very roughly 10–30 minutes for this pass. Memory at full
resolution in rgba32Float is about 130 MB per map texture; the 16-bit and
separable-distance choices from `HIGHLIGHT_RECOVERY_LITE.md` would cut that,
and a 1/2 map is a middle option that was not measured here.

## Not checked

- Real clips: only the synthetic sequences. No SDR/HDR pair with clipped
  lights was run here (none in this cloud session).
- The Mac: no Metal, no timing, no look on a display.
- Colour flicker: only the luminance gain is filtered and only luminance
  error is measured.
- Fast or crossing highlights, highlights entering or leaving the frame, and
  camera pans (every highlight moves together, which the blob tracker should
  handle, but it was not measured).
- The 1/2 map.

## What the Mac side would need (not made)

1. An export path (O0) that can read frames ahead: this needs ±2 frames of
   look-ahead inside a shot and a first pass for the shot list.
2. Full-resolution recovery maps in the offline path (the realtime 1/4 map
   stays for playback).
3. A small blob pass on the coverage (label, centre, area) per frame, on the
   CPU at reduced size or on the GPU, and the matching on the CPU.
4. A gain pass: write G per frame (r16Float), then a pass that reads the
   current and ±2 neighbour G at the tracked offsets and writes the filtered G
   before the main kernel applies the curve. This changes the main kernel:
   it must take the recovered gain from a texture instead of computing it.
5. The CPU twin (HDRReference) needs the same to stay comparable.
6. Before merging step 16 for playback: the realtime path keeps failing the
   line (this study does not change that); offline is the place where the
   recovery passes.

## Full tables

### edr-4x

| sequence | method | accuracy | flicker vs off | core | object | peak | edge band flicker | edge band accuracy | verdict |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| moving lights | off | 0.276 | 0.0153 | 0.0039 | 0.0016 | 0.0001 | 0.0240 | 0.258 |  |
| moving lights | per-frame | 0.109 | +16% | 0.0046 | 0.0033 | 0.0018 | 0.0277 | 0.128 | over (px, obj) |
| moving lights | temporal | 0.110 | +10% | 0.0024 | 0.0029 | 0.0010 | 0.0279 | 0.129 | over (px) |
| moving lights | offline maps only | 0.110 | +10% | 0.0023 | 0.0029 | 0.0010 | 0.0280 | 0.129 | over (px) |
| moving lights | offline | 0.108 | -16% | 0.0019 | 0.0013 | 0.0002 | 0.0214 | 0.125 | pass |
| moving lights | per-frame 1/4 | 0.126 | +28% | 0.0031 | 0.0039 | 0.0024 | 0.0323 | 0.147 | over (px, obj) |
| moving lights | temporal 1/4 | 0.127 | +28% | 0.0026 | 0.0034 | 0.0013 | 0.0329 | 0.149 | over (px, obj) |
| moving lights | offline 1/4 | 0.124 | -6% | 0.0019 | 0.0021 | 0.0009 | 0.0241 | 0.142 | pass |
| moving reflections | off | 0.233 | 0.0135 | 0.0049 | 0.0105 | 0.0002 | 0.0197 | 0.016 |  |
| moving reflections | per-frame | 0.053 | +22% | 0.0049 | 0.0081 | 0.0048 | 0.0231 | 0.064 | over (px, peak) |
| moving reflections | temporal | 0.053 | +20% | 0.0047 | 0.0084 | 0.0037 | 0.0230 | 0.070 | over (px, peak) |
| moving reflections | offline maps only | 0.053 | +20% | 0.0047 | 0.0084 | 0.0038 | 0.0230 | 0.070 | over (px, peak) |
| moving reflections | offline | 0.056 | +18% | 0.0027 | 0.0081 | 0.0009 | 0.0259 | 0.094 | over (px) |
| moving reflections | per-frame 1/4 | 0.103 | +47% | 0.0153 | 0.0201 | 0.0194 | 0.0211 | 0.065 | over (px, obj, peak) |
| moving reflections | temporal 1/4 | 0.087 | +22% | 0.0074 | 0.0098 | 0.0023 | 0.0217 | 0.094 | over (px) |
| moving reflections | offline 1/4 | 0.088 | +9% | 0.0030 | 0.0087 | 0.0007 | 0.0235 | 0.109 | over (px) |
| slow brightening | off | 0.273 | 0.0109 | 0.0040 | 0.0019 | 0.0016 | 0.0162 | 0.257 |  |
| slow brightening | per-frame | 0.124 | +25% | 0.0034 | 0.0019 | 0.0017 | 0.0212 | 0.124 | over (px) |
| slow brightening | temporal | 0.116 | +18% | 0.0032 | 0.0016 | 0.0017 | 0.0201 | 0.111 | over (px) |
| slow brightening | offline maps only | 0.124 | +23% | 0.0031 | 0.0017 | 0.0015 | 0.0210 | 0.124 | over (px) |
| slow brightening | offline | 0.122 | -4% | 0.0026 | 0.0015 | 0.0013 | 0.0164 | 0.120 | pass |
| slow brightening | per-frame 1/4 | 0.138 | +35% | 0.0054 | 0.0025 | 0.0029 | 0.0217 | 0.147 | over (px) |
| slow brightening | temporal 1/4 | 0.131 | +27% | 0.0044 | 0.0022 | 0.0027 | 0.0209 | 0.135 | over (px) |
| slow brightening | offline 1/4 | 0.136 | -3% | 0.0025 | 0.0019 | 0.0018 | 0.0167 | 0.141 | pass |
| still, noise 0.6 | off | 0.265 | 0.0104 | 0.0039 | 0.0010 | 0.0000 | 0.0161 | 0.231 |  |
| still, noise 0.6 | per-frame | 0.112 | +6% | 0.0041 | 0.0013 | 0.0011 | 0.0172 | 0.144 | over (px) |
| still, noise 0.6 | temporal | 0.112 | -0% | 0.0031 | 0.0010 | 0.0008 | 0.0168 | 0.144 | pass |
| still, noise 0.6 | offline maps only | 0.112 | -0% | 0.0031 | 0.0010 | 0.0008 | 0.0168 | 0.144 | pass |
| still, noise 0.6 | offline | 0.112 | -16% | 0.0016 | 0.0006 | 0.0004 | 0.0151 | 0.143 | pass |
| still, noise 0.6 | per-frame 1/4 | 0.138 | -1% | 0.0026 | 0.0014 | 0.0006 | 0.0169 | 0.154 | pass |
| still, noise 0.6 | temporal 1/4 | 0.136 | -2% | 0.0025 | 0.0009 | 0.0006 | 0.0168 | 0.154 | pass |
| still, noise 0.6 | offline 1/4 | 0.136 | -14% | 0.0019 | 0.0007 | 0.0007 | 0.0150 | 0.154 | pass |
| still, noise 2.0 | off | 0.276 | 0.0316 | 0.0114 | 0.0022 | 0.0000 | 0.0492 | 0.246 |  |
| still, noise 2.0 | per-frame | 0.113 | -2% | 0.0071 | 0.0026 | 0.0018 | 0.0516 | 0.154 | pass |
| still, noise 2.0 | temporal | 0.113 | -5% | 0.0061 | 0.0021 | 0.0011 | 0.0507 | 0.154 | pass |
| still, noise 2.0 | offline maps only | 0.113 | -5% | 0.0059 | 0.0021 | 0.0012 | 0.0506 | 0.154 | pass |
| still, noise 2.0 | offline | 0.112 | -14% | 0.0043 | 0.0019 | 0.0008 | 0.0474 | 0.152 | pass |
| still, noise 2.0 | per-frame 1/4 | 0.145 | -3% | 0.0073 | 0.0028 | 0.0021 | 0.0510 | 0.164 | pass |
| still, noise 2.0 | temporal 1/4 | 0.143 | -4% | 0.0069 | 0.0020 | 0.0014 | 0.0509 | 0.164 | pass |
| still, noise 2.0 | offline 1/4 | 0.142 | -11% | 0.0059 | 0.0021 | 0.0019 | 0.0475 | 0.162 | pass |
| moving lights, noise 2.0 | off | 0.287 | 0.0342 | 0.0113 | 0.0025 | 0.0003 | 0.0518 | 0.271 |  |
| moving lights, noise 2.0 | per-frame | 0.110 | +1% | 0.0072 | 0.0041 | 0.0021 | 0.0556 | 0.138 | over (obj) |
| moving lights, noise 2.0 | temporal | 0.111 | -2% | 0.0052 | 0.0035 | 0.0011 | 0.0554 | 0.138 | over (obj) |
| moving lights, noise 2.0 | offline maps only | 0.111 | -2% | 0.0050 | 0.0034 | 0.0011 | 0.0554 | 0.138 | over (obj) |
| moving lights, noise 2.0 | offline | 0.108 | -18% | 0.0044 | 0.0020 | 0.0004 | 0.0463 | 0.133 | pass |
| moving lights, noise 2.0 | per-frame 1/4 | 0.131 | +8% | 0.0079 | 0.0048 | 0.0035 | 0.0592 | 0.156 | over (px, obj, peak) |
| moving lights, noise 2.0 | temporal 1/4 | 0.132 | +7% | 0.0067 | 0.0043 | 0.0021 | 0.0596 | 0.157 | over (px, obj) |
| moving lights, noise 2.0 | offline 1/4 | 0.128 | -13% | 0.0050 | 0.0028 | 0.0013 | 0.0487 | 0.150 | pass |
| two cuts | off | 0.228 | 0.0212 | 0.0038 | 0.0042 | 0.0002 | 0.0236 | 0.148 |  |
| two cuts | per-frame | 0.074 | +3% | 0.0034 | 0.0043 | 0.0025 | 0.0243 | 0.078 | pass |
| two cuts | temporal | 0.074 | +2% | 0.0025 | 0.0044 | 0.0017 | 0.0243 | 0.080 | over (obj) |
| two cuts | offline maps only | 0.074 | +2% | 0.0025 | 0.0044 | 0.0017 | 0.0243 | 0.080 | pass |
| two cuts | offline | 0.074 | -10% | 0.0019 | 0.0032 | 0.0005 | 0.0215 | 0.086 | pass |
| two cuts | per-frame 1/4 | 0.097 | +5% | 0.0040 | 0.0087 | 0.0095 | 0.0248 | 0.086 | over (obj, peak) |
| two cuts | temporal 1/4 | 0.091 | +5% | 0.0032 | 0.0053 | 0.0018 | 0.0248 | 0.095 | over (obj) |
| two cuts | offline 1/4 | 0.091 | -9% | 0.0020 | 0.0038 | 0.0009 | 0.0218 | 0.097 | pass |
| moving lights, no noise | off | 0.273 | 0.0074 | 0.0002 | 0.0014 | 0.0000 | 0.0127 | 0.254 |  |
| moving lights, no noise | per-frame | 0.109 | +45% | 0.0032 | 0.0030 | 0.0016 | 0.0162 | 0.127 | over (px, obj) |
| moving lights, no noise | temporal | 0.110 | +35% | 0.0011 | 0.0028 | 0.0008 | 0.0166 | 0.128 | over (px) |
| moving lights, no noise | offline maps only | 0.110 | +35% | 0.0011 | 0.0028 | 0.0008 | 0.0167 | 0.128 | over (px) |
| moving lights, no noise | offline | 0.108 | -11% | 0.0004 | 0.0012 | 0.0001 | 0.0113 | 0.124 | pass |
| moving lights, no noise | per-frame 1/4 | 0.125 | +71% | 0.0015 | 0.0037 | 0.0022 | 0.0211 | 0.146 | over (px, obj) |
| moving lights, no noise | temporal 1/4 | 0.126 | +71% | 0.0009 | 0.0033 | 0.0011 | 0.0216 | 0.147 | over (px, obj) |
| moving lights, no noise | offline 1/4 | 0.123 | +10% | 0.0003 | 0.0019 | 0.0006 | 0.0142 | 0.141 | over (px) |
| moving reflections, no noise | off | 0.230 | 0.0072 | 0.0026 | 0.0103 | 0.0002 | 0.0095 | 0.011 |  |
| moving reflections, no noise | per-frame | 0.052 | +58% | 0.0046 | 0.0080 | 0.0049 | 0.0136 | 0.063 | over (px, peak) |
| moving reflections, no noise | temporal | 0.053 | +56% | 0.0045 | 0.0082 | 0.0038 | 0.0136 | 0.069 | over (px, peak) |
| moving reflections, no noise | offline maps only | 0.053 | +55% | 0.0044 | 0.0082 | 0.0038 | 0.0135 | 0.069 | over (px, peak) |
| moving reflections, no noise | offline | 0.055 | +58% | 0.0025 | 0.0080 | 0.0008 | 0.0172 | 0.094 | over (px) |
| moving reflections, no noise | per-frame 1/4 | 0.102 | +104% | 0.0148 | 0.0199 | 0.0195 | 0.0115 | 0.065 | over (px, obj, peak) |
| moving reflections, no noise | temporal 1/4 | 0.086 | +57% | 0.0069 | 0.0096 | 0.0021 | 0.0121 | 0.095 | over (px) |
| moving reflections, no noise | offline 1/4 | 0.087 | +39% | 0.0025 | 0.0086 | 0.0005 | 0.0148 | 0.109 | over (px) |

### pq-1000

| sequence | method | accuracy | flicker vs off | core | object | peak | edge band flicker | edge band accuracy | verdict |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| moving lights | off | 0.371 | 0.0154 | 0.0040 | 0.0022 | 0.0003 | 0.0240 | 0.288 |  |
| moving lights | per-frame | 0.168 | +30% | 0.0085 | 0.0046 | 0.0070 | 0.0285 | 0.150 | over (px, obj, peak) |
| moving lights | temporal | 0.168 | +19% | 0.0044 | 0.0036 | 0.0043 | 0.0287 | 0.151 | over (px, obj, peak) |
| moving lights | offline maps only | 0.168 | +19% | 0.0043 | 0.0036 | 0.0043 | 0.0288 | 0.151 | over (px, obj, peak) |
| moving lights | offline | 0.166 | -12% | 0.0027 | 0.0015 | 0.0008 | 0.0217 | 0.147 | pass |
| moving lights | per-frame 1/4 | 0.192 | +37% | 0.0053 | 0.0047 | 0.0042 | 0.0330 | 0.169 | over (px, obj, peak) |
| moving lights | temporal 1/4 | 0.193 | +36% | 0.0045 | 0.0042 | 0.0025 | 0.0335 | 0.171 | over (px, obj) |
| moving lights | offline 1/4 | 0.190 | -3% | 0.0027 | 0.0026 | 0.0016 | 0.0244 | 0.164 | pass |
| moving reflections | off | 0.357 | 0.0141 | 0.0057 | 0.0146 | 0.0020 | 0.0200 | 0.016 |  |
| moving reflections | per-frame | 0.110 | +38% | 0.0090 | 0.0119 | 0.0097 | 0.0239 | 0.068 | over (px, peak) |
| moving reflections | temporal | 0.110 | +35% | 0.0087 | 0.0120 | 0.0075 | 0.0238 | 0.074 | over (px, peak) |
| moving reflections | offline maps only | 0.110 | +35% | 0.0086 | 0.0120 | 0.0077 | 0.0237 | 0.074 | over (px, peak) |
| moving reflections | offline | 0.112 | +22% | 0.0044 | 0.0101 | 0.0014 | 0.0262 | 0.098 | over (px) |
| moving reflections | per-frame 1/4 | 0.202 | +65% | 0.0216 | 0.0256 | 0.0270 | 0.0213 | 0.066 | over (px, obj, peak) |
| moving reflections | temporal 1/4 | 0.174 | +37% | 0.0122 | 0.0139 | 0.0041 | 0.0220 | 0.097 | over (px, peak) |
| moving reflections | offline 1/4 | 0.175 | +11% | 0.0048 | 0.0117 | 0.0025 | 0.0235 | 0.112 | over (px) |
| slow brightening | off | 0.360 | 0.0109 | 0.0040 | 0.0023 | 0.0016 | 0.0162 | 0.284 |  |
| slow brightening | per-frame | 0.184 | +36% | 0.0050 | 0.0025 | 0.0038 | 0.0220 | 0.142 | over (px, peak) |
| slow brightening | temporal | 0.177 | +29% | 0.0048 | 0.0021 | 0.0037 | 0.0209 | 0.129 | over (px, peak) |
| slow brightening | offline maps only | 0.185 | +33% | 0.0046 | 0.0021 | 0.0032 | 0.0218 | 0.142 | over (px, peak) |
| slow brightening | offline | 0.183 | +3% | 0.0034 | 0.0018 | 0.0025 | 0.0169 | 0.139 | pass |
| slow brightening | per-frame 1/4 | 0.199 | +48% | 0.0077 | 0.0033 | 0.0051 | 0.0224 | 0.166 | over (px, obj, peak) |
| slow brightening | temporal 1/4 | 0.192 | +38% | 0.0063 | 0.0029 | 0.0048 | 0.0216 | 0.153 | over (px, peak) |
| slow brightening | offline 1/4 | 0.197 | +2% | 0.0032 | 0.0023 | 0.0029 | 0.0171 | 0.160 | pass |
| still, noise 0.6 | off | 0.365 | 0.0104 | 0.0039 | 0.0013 | 0.0000 | 0.0161 | 0.260 |  |
| still, noise 0.6 | per-frame | 0.168 | +23% | 0.0072 | 0.0018 | 0.0030 | 0.0176 | 0.167 | over (px, peak) |
| still, noise 0.6 | temporal | 0.168 | +13% | 0.0056 | 0.0014 | 0.0025 | 0.0172 | 0.167 | over (px) |
| still, noise 0.6 | offline maps only | 0.168 | +13% | 0.0056 | 0.0014 | 0.0025 | 0.0172 | 0.167 | over (px) |
| still, noise 0.6 | offline | 0.167 | -11% | 0.0023 | 0.0008 | 0.0009 | 0.0153 | 0.166 | pass |
| still, noise 0.6 | per-frame 1/4 | 0.214 | +4% | 0.0035 | 0.0018 | 0.0010 | 0.0173 | 0.178 | pass |
| still, noise 0.6 | temporal 1/4 | 0.211 | +4% | 0.0035 | 0.0012 | 0.0010 | 0.0172 | 0.178 | pass |
| still, noise 0.6 | offline 1/4 | 0.210 | -10% | 0.0026 | 0.0009 | 0.0011 | 0.0152 | 0.177 | pass |
| still, noise 2.0 | off | 0.376 | 0.0316 | 0.0114 | 0.0025 | 0.0000 | 0.0492 | 0.275 |  |
| still, noise 2.0 | per-frame | 0.165 | +7% | 0.0119 | 0.0034 | 0.0045 | 0.0527 | 0.177 | over (px, obj, peak) |
| still, noise 2.0 | temporal | 0.165 | +3% | 0.0101 | 0.0026 | 0.0032 | 0.0518 | 0.177 | over (peak) |
| still, noise 2.0 | offline maps only | 0.165 | +2% | 0.0099 | 0.0025 | 0.0033 | 0.0518 | 0.177 | over (peak) |
| still, noise 2.0 | offline | 0.164 | -9% | 0.0064 | 0.0021 | 0.0018 | 0.0481 | 0.175 | pass |
| still, noise 2.0 | per-frame 1/4 | 0.221 | +3% | 0.0099 | 0.0035 | 0.0036 | 0.0520 | 0.188 | over (obj, peak) |
| still, noise 2.0 | temporal 1/4 | 0.218 | +2% | 0.0094 | 0.0024 | 0.0024 | 0.0519 | 0.188 | pass |
| still, noise 2.0 | offline 1/4 | 0.217 | -7% | 0.0079 | 0.0023 | 0.0031 | 0.0481 | 0.185 | over (peak) |
| moving lights, noise 2.0 | off | 0.382 | 0.0342 | 0.0113 | 0.0032 | 0.0004 | 0.0518 | 0.301 |  |
| moving lights, noise 2.0 | per-frame | 0.165 | +12% | 0.0131 | 0.0053 | 0.0079 | 0.0571 | 0.159 | over (px, obj, peak) |
| moving lights, noise 2.0 | temporal | 0.165 | +7% | 0.0095 | 0.0042 | 0.0045 | 0.0569 | 0.160 | over (px, obj, peak) |
| moving lights, noise 2.0 | offline maps only | 0.165 | +6% | 0.0092 | 0.0042 | 0.0045 | 0.0569 | 0.160 | over (px, obj, peak) |
| moving lights, noise 2.0 | offline | 0.162 | -14% | 0.0064 | 0.0021 | 0.0011 | 0.0470 | 0.155 | pass |
| moving lights, noise 2.0 | per-frame 1/4 | 0.197 | +17% | 0.0128 | 0.0059 | 0.0065 | 0.0606 | 0.178 | over (px, obj, peak) |
| moving lights, noise 2.0 | temporal 1/4 | 0.198 | +14% | 0.0106 | 0.0052 | 0.0039 | 0.0610 | 0.179 | over (px, obj, peak) |
| moving lights, noise 2.0 | offline 1/4 | 0.194 | -10% | 0.0071 | 0.0034 | 0.0023 | 0.0494 | 0.172 | over (obj) |
| two cuts | off | 0.312 | 0.0212 | 0.0039 | 0.0061 | 0.0010 | 0.0237 | 0.165 |  |
| two cuts | per-frame | 0.120 | +7% | 0.0057 | 0.0062 | 0.0065 | 0.0250 | 0.091 | over (px, peak) |
| two cuts | temporal | 0.120 | +6% | 0.0041 | 0.0063 | 0.0044 | 0.0249 | 0.092 | over (px, peak) |
| two cuts | offline maps only | 0.121 | +6% | 0.0040 | 0.0062 | 0.0044 | 0.0250 | 0.093 | over (px, peak) |
| two cuts | offline | 0.120 | -8% | 0.0026 | 0.0043 | 0.0012 | 0.0218 | 0.099 | pass |
| two cuts | per-frame 1/4 | 0.159 | +9% | 0.0061 | 0.0111 | 0.0136 | 0.0254 | 0.097 | over (px, obj, peak) |
| two cuts | temporal 1/4 | 0.150 | +8% | 0.0052 | 0.0074 | 0.0033 | 0.0254 | 0.107 | over (px, obj, peak) |
| two cuts | offline 1/4 | 0.149 | -7% | 0.0028 | 0.0053 | 0.0021 | 0.0221 | 0.109 | pass |
| moving lights, no noise | off | 0.368 | 0.0076 | 0.0004 | 0.0019 | 0.0002 | 0.0128 | 0.284 |  |
| moving lights, no noise | per-frame | 0.168 | +68% | 0.0067 | 0.0041 | 0.0066 | 0.0167 | 0.148 | over (px, obj, peak) |
| moving lights, no noise | temporal | 0.169 | +45% | 0.0023 | 0.0034 | 0.0035 | 0.0171 | 0.149 | over (px, obj, peak) |
| moving lights, no noise | offline maps only | 0.169 | +45% | 0.0023 | 0.0034 | 0.0037 | 0.0172 | 0.150 | over (px, obj, peak) |
| moving lights, no noise | offline | 0.167 | -8% | 0.0007 | 0.0015 | 0.0005 | 0.0115 | 0.146 | pass |
| moving lights, no noise | per-frame 1/4 | 0.191 | +81% | 0.0031 | 0.0044 | 0.0037 | 0.0215 | 0.168 | over (px, obj, peak) |
| moving lights, no noise | temporal 1/4 | 0.192 | +79% | 0.0023 | 0.0039 | 0.0021 | 0.0220 | 0.169 | over (px, obj) |
| moving lights, no noise | offline 1/4 | 0.189 | +11% | 0.0006 | 0.0023 | 0.0011 | 0.0143 | 0.163 | over (px) |
| moving reflections, no noise | off | 0.354 | 0.0080 | 0.0039 | 0.0144 | 0.0020 | 0.0098 | 0.011 |  |
| moving reflections, no noise | per-frame | 0.110 | +78% | 0.0085 | 0.0118 | 0.0099 | 0.0144 | 0.067 | over (px, peak) |
| moving reflections, no noise | temporal | 0.110 | +74% | 0.0082 | 0.0118 | 0.0076 | 0.0143 | 0.073 | over (px, peak) |
| moving reflections, no noise | offline maps only | 0.110 | +73% | 0.0081 | 0.0118 | 0.0078 | 0.0143 | 0.074 | over (px, peak) |
| moving reflections, no noise | offline | 0.111 | +56% | 0.0040 | 0.0099 | 0.0010 | 0.0175 | 0.098 | over (px) |
| moving reflections, no noise | per-frame 1/4 | 0.201 | +123% | 0.0210 | 0.0256 | 0.0272 | 0.0117 | 0.066 | over (px, obj, peak) |
| moving reflections, no noise | temporal 1/4 | 0.174 | +75% | 0.0114 | 0.0135 | 0.0040 | 0.0124 | 0.098 | over (px, peak) |
| moving reflections, no noise | offline 1/4 | 0.174 | +35% | 0.0040 | 0.0116 | 0.0022 | 0.0148 | 0.112 | over (px) |

