# SDR to HDR Calibrated V4

Verdict: INCOMPLETE_EVALUATION

## Protocol

- Manifest: repo:data_video/open-content-v2/manifest.json
- Split seed: 92
- Search seed: 20260824
- Global/local candidates: 128/64
- Aggregation: video to content-family balanced mean
- Virgin Frozen: sealed until candidate, code, manifest and objective hashes were frozen; opened once after selection.

## V2 vs V4

| Split | V2 objective | V4 objective | V2 shadow | V4 shadow | V2 shadow lift | V4 shadow lift |
|---|---:|---:|---:|---:|---:|---:|
| Tune | 0.298268 | 0.133194 | 0.577199 | 0.172161 | 0.217171 | 0.031070 |
| Validation | 0.358607 | 0.194565 | 0.899488 | 0.378384 | 0.462963 | 0.366013 |
| Virgin Frozen | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED |

## Selected parameters

CalibrationParameters(paperWhiteNits: 203.77142, peakNits: 1201.8372, highlightStrength: 0.83105105, contrastStrength: 0.95, saturationCompensation: 0.16465937, shadowProtection: 0.6759799, temporalStability: 0.22535142, displayHeadroom: 5.8979673, toneCurveRevision: Optional(2), v6LowMidFadePosition: nil, v6LowMidStrength: nil, sdrTransferInterpretation: Optional("bt709-inverse-oetf-shadow-toe-0.50-0.10-0.55-v1"), declaredSourceSDRTransferInterpretation: Optional("youtube-hlg-sdr-inverse-17knot-lumgain-v2"), highlightAreaAwareness: nil)

## Decision

- stopped before Virgin Frozen on request (--stop-before-frozen): Tune search and Validation selection only; every pre-Frozen gate passed; Virgin Frozen stays sealed

## Worst pairs (reported, not gating)

| Pair | Split | Candidate / V2 | Candidate / default |
|---|---|---:|---:|
| netflix_sollevante_t090 | tune | 0.831 | 0.763 |
| aswf_stem2_t450 | validation | 0.762 | 0.765 |
| netflix_sparks_f02067 | validation | 0.689 | 0.689 |
| netflix_sollevante_t175 | tune | 0.670 | 0.624 |
| netflix_sollevante_t150 | tune | 0.669 | 0.586 |

## Limitations

- Virgin Frozen remained sealed because V4 preconditions were not satisfied.