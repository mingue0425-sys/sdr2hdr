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
| Tune | 0.298268 | 0.180435 | 0.577199 | 0.226570 | 0.217171 | 0.008781 |
| Validation | 0.358607 | 0.214668 | 0.899488 | 0.425141 | 0.462963 | 0.266634 |
| Virgin Frozen | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED |

## Selected parameters

CalibrationParameters(paperWhiteNits: 192.57812, peakNits: 1018.5185, highlightStrength: 0.75792, contrastStrength: 0.9408163, saturationCompensation: 0.2586777, shadowProtection: 0.7245562, temporalStability: 0.8477509, displayHeadroom: 5.288859, toneCurveRevision: Optional(2), v6LowMidFadePosition: nil, v6LowMidStrength: nil, sdrTransferInterpretation: Optional("bt709-inverse-oetf-shadow-toe-0.50-0.10-0.55-v1"), declaredSourceSDRTransferInterpretation: nil, highlightAreaAwareness: nil)

## Decision

- stopped before Virgin Frozen on request (--stop-before-frozen): Tune search and Validation selection only; every pre-Frozen gate passed; Virgin Frozen stays sealed

## Worst pairs (reported, not gating)

| Pair | Split | Candidate / V2 | Candidate / default |
|---|---|---:|---:|
| video3_newjeans_how_sweet | tune | 1.120 | 1.387 |
| kbs_ivDC7Kh8l4g | validation | 0.827 | 0.836 |
| kbs_fPWoqFuf6OI | tune | 0.820 | 0.861 |
| netflix_sollevante_t090 | tune | 0.816 | 0.749 |
| kbs_Yy5W59zJn_A | validation | 0.778 | 0.881 |

## Limitations

- Virgin Frozen remained sealed because V4 preconditions were not satisfied.