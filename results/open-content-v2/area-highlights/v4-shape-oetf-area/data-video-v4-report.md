# SDR to HDR Calibrated V4

Verdict: VALIDATION_FAIL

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
| Tune | 0.298268 | NOT MEASURED | 0.577199 | NOT MEASURED | 0.217171 | NOT MEASURED |
| Validation | 0.358607 | NOT MEASURED | 0.899488 | NOT MEASURED | 0.462963 | NOT MEASURED |
| Virgin Frozen | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED | NOT MEASURED |

## Selected parameters

NOT SELECTED

## Decision

- No V4 candidate passed Validation safety and objective gates

## Worst pairs (reported, not gating)

NOT MEASURED

## Limitations

- Virgin Frozen remained sealed because V4 preconditions were not satisfied.