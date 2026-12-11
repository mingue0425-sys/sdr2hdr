# sdr2hdr 구조 정리 계획 (refactor-structure)

작성: 2026-12-12. 기준 브랜치 `calibration-scoring-speedups` (e93fc0a).
이 브랜치는 Linux에서 컴파일러 없이 만들었습니다. 첫 실제 빌드는 Mac에서 합니다(맨 아래 점검 목록).

## 1. 지금 구조

| 타깃 | 경로 | Swift 크기 | 비고 |
|---|---|---|---|
| HDRCore (라이브러리) | Sources/HDRCore | 약 0.6 MB + 셰이더 1.13 MB | 처리 엔진, 프리셋, LUT, Metal |
| HDRCalibration | Sources/HDRCalibration | 약 1.3 MB (28.5k줄) | v2~v6.2 보정, 데이터셋 감사, 프리셋 연구 |
| HDRPlayerKit | Sources/HDRPlayer | 약 0.45 MB | 플레이어, 창 오버레이 |
| 실행 파일 | HDRCalibrate, HDRBenchmark, HDRSample, HDRPlayer(CLI), HDRWindow | | |
| 테스트 | HDRCoreTests, HDRCalibrationTests, HDRPlayerTests | | CalibrationTests.swift 하나가 169 KB |

호출 관계 요점:
- HDRCalibrate의 `cli.command` 분기 하나가 v2-run, v3-run, v4-run, v4-run-batch, v6-evaluate, v6-1-attribution, v6-2-adaptive, correctness-review, dataset-audit 등을 모두 엽니다. 세대별 러너(V2/V3/V4)가 모두 아직 CLI에서 닿습니다.
- `V4SourceHasher.sourceHash`는 Sources 아래 모든 .swift/.metal을 해시합니다. 파일을 옮기면 해시가 바뀌지만, 소스를 고치면 어차피 바뀌므로 새 위험은 아닙니다. 필수 파일 목록(V4Calibration.swift, V5Preflight.swift, CorrectnessReview.swift 등)은 3곳에 하드코딩돼 있어(V4Evidence.swift, CorrectnessReview.swift, CalibrationTests.swift) 이 파일들의 이름을 바꾸려면 세 곳을 같이 고쳐야 합니다.
- `ProxyFrameCache.decoderSourceDigest`는 FrameIO.swift, ProxyTemporalProvenance.swift, MetadataProbe.swift, V4DatasetAudit.swift, ProxyFrameCache.swift의 바이트를 해시합니다. 이 다섯 파일을 건드리면 프록시 캐시가 전부 무효가 되고 테스트 하나가 깨집니다. 이 브랜치는 다섯 파일을 건드리지 않았습니다(다이제스트 재계산으로 확인: e62fd2d6…).

## 2. 이 브랜치에서 한 일 (동작 동일, 기계적 변경만)

1. `5e7895e` 아무 데서도 참조하지 않는 코드 삭제 (Sources, Tests, scripts, 셸 스크립트 전체를 단어 단위로 검색)
   - `V2EvaluationEngine.sceneCutMetrics` (private), `V4FrozenComparison` (private)
   - `SpatialAligner`, `V4AcquisitionRecord`, `V4AcquisitionReport`
   - `V4TemporalWindowPolicy.failureDecision(reason:)`
   - `HDRSceneHistogramDiagnostics.requiredPercentiles`
2. `51836ed` v2/v3/v4 러너에 똑같이 있던 private `halton(_:base:)` 세 벌을 `CalibrationSupport.swift` 하나로 합침. 호출부는 그대로이고 모듈 함수로 연결됩니다.
3. `402ca46` 큰 파일을 타입 단위로 분리. 선언을 바이트 그대로 옮기고 원래 파일의 import를 그대로 복사했습니다. 이름, 접근 수준, 본문은 그대로입니다(삭제 줄과 추가 줄을 정렬 비교해 1,499줄 일치 확인).
   - V4Calibration.swift (2,629 → 1,829줄) → `V4Gates.swift`, `V4Evidence.swift`
   - V5Preflight.swift (1,834 → 1,206줄) → `V4TemporalWindow.swift`, `V4NewHLGHoldoutAudit.swift`
   - CorrectnessReview.swift (2,283 → 2,063줄) → `CorrectnessReviewModels.swift`

건드리지 않은 파일: Decode.swift, V2Metrics.swift, Evaluation.swift, ColourYardstick.swift, HDRProcessor.swift, MetalContext.swift, SDRToHDR.metal, PlayableInputConverter.swift, 디블로킹 계획이 건드리는 파일(PresetStudy.swift, Models.swift, HDRConfiguration.swift, HDRBenchmark/main.swift, HDRSample, CalibrationTests.swift), 프록시 캐시 다이제스트 대상 다섯 파일.

다른 브랜치와 겹칠 수 있는 곳: V4Calibration.swift (scoring-parallel이 CalibrationV4Runner를 고치면 halton 삭제 부분만 가까움, 러너 본문은 그대로 같은 파일에 있음), V2Runner.swift / V3Runner.swift (halton, sceneCutMetrics 삭제).

## 3. 다음 계획 (가치 높고 위험 낮은 순)

### A. 가치 높음, 위험 낮음 (병행 작업이 합쳐진 뒤 바로)

1. **통계 helper 통합**: `percentile` 13벌, `median` 5벌, `correlation` 4벌. 단, 구현이 다릅니다(보간 vs 최근접 인덱스, Float vs Double, 빈 배열일 때 0 vs nil). 똑같은 것끼리만 묶고, 다른 것은 이름에 방식을 드러내기(`percentileNearest`, `percentileLinear`). Evaluation.swift, V2Metrics.swift가 포함되므로 scoring-parallel이 합쳐진 뒤. Tune 점수 비트 동일 확인 필수.
2. **SHA-256 helper 통합**: 5벌. `ReproducibilityV2.sha256(url:)`(DatasetV2.swift)은 파일 전체를 메모리에 올리고, `V4DatasetIntegrity.sha256(url:)`은 1 MB씩 스트리밍합니다. 스트리밍 쪽 하나로 합치면 해시는 같고 큰 영상에서 메모리가 줄어듭니다.
3. **JSON 쓰기 helper**: `writeJSON` 4벌이 조금씩 다릅니다(디렉터리 생성 여부, 비유한 실수에서 throw 여부). 옵션을 명시한 함수 하나로.
4. **`PresetStudy.halton`을 공용 halton으로 연결**: 디블로킹 작업이 합쳐진 뒤.
5. **HDRCore `smoothStep` 4벌** (HDRV6ToneCurveDevelopment.swift 한 파일 안에만 2벌): `HDRColorMath` 하나로. 실서비스 경로라 렌더 결과 비트 동일 확인 필요.
6. **`fourCC` 4벌**: FrameIO/MetadataProbe의 두 벌은 프록시 캐시 다이제스트 대상이라, 디코더를 어차피 바꿔 캐시가 무효가 되는 커밋에 함께 넣기.

### B. 가치 높음, 위험 중간 (컴파일러가 있는 Mac에서)

1. **SDRToHDR.metal 1.13 MB 중 1.04 MB가 LUT 표**입니다(622~5556줄: `kYouTubeTrimLUT`, `kYouTubeTrimLUTV2Chroma709/Scale/Offsets`, 각 4,913개). 같은 데이터가 Swift에도 있습니다(YouTubeTrimLUT.swift 배열, YouTubeTrimLUTV2.swift base64). `HDRMetalLibraryLoader`의 런타임 소스 컴파일 경로가 .metal 하나를 문자열로 컴파일하기 때문에 `#include`로 쪼갤 수 없습니다. 제안 순서:
   - (1) 표 하나를 원본으로 두고 Metal 표와 Swift 쌍둥이를 스크립트로 생성, 테스트가 양쪽 SHA를 비교 (위험 낮음, 지금 바로 가능).
   - (2) 로더가 여러 .metal 리소스를 이어 붙여 컴파일하도록 바꾼 뒤 `Tables.metal` / 톤 곡선 / 커널로 분리.
   - (1)+(2)는 `refactor-shader-lut` 브랜치에서 했습니다: 표는 `SDRToHDRTables.metalinc`, 로더가 인용 부호 include를 펼침. docs/SHADER_LUT_CHECKLIST.md 참고.
   - (3) 표를 번들 바이너리에서 MTLBuffer로 읽기: 셰이더 컴파일이 빨라지지만 constant → device 주소 공간이 바뀌어 성능과 비트 동일을 측정해야 함.
2. **커널 변형 30개**(NV12/P010/BGRA × 일반/Guided/Debug/Sampled + 통계, 커버리지): 템플릿이나 function constant로 줄이기. 디블로킹과 하이라이트 복원 작업이 이 부분을 고치는 중이라 그 뒤에.
3. **CalibrationV4Runner (약 1,470줄)를 단계별 extension 파일로** (검색, 검증, Frozen, 보고). private 멤버가 파일을 넘나들어 private → internal 변경이 필요하므로 컴파일러가 있어야 안전합니다. scoring-parallel 뒤.
4. **V4CorrectnessReview (약 1,890줄)를 점검 묶음별 extension으로**. private 아티팩트 타입 16개의 접근 수준 조정 필요.
5. **CalibrationTests.swift 169 KB를 주제별 파일로** (디블로킹 계획이 이 파일을 고치므로 그 뒤).

### C. 결정이 필요한 것

1. **은퇴한 세대 정리**: v2-run, v3-run, v6-1-attribution 등이 아직 CLI에 있습니다. 다시 돌릴 일이 없다면 보관 폴더로 옮기거나 삭제하면 HDRCalibration이 크게 줄어듭니다. 어떤 명령을 계속 쓸지 정해 주세요.
2. **호출부가 없지만 남겨 둔 공개 API**: `NoiseEstimation.lumaSignalSigma` (디블로킹에서 쓸 수 있어 보류), `V4FileDigest.localURL`, `HDRSceneStatistics.linearAverage` (HDRConfiguration.swift, 작업 중), `PlaybackController.clearDiagnosticROI`. 앞으로 쓸 계획이 없으면 삭제.
3. **V5Preflight.swift 이름**: 안에 V4/V6 타입이 있습니다. 바꾸려면 필수 파일 목록 세 곳을 함께 수정.
4. **docs/ 보고서 40여 개**: 목차 문서 하나(DOCS_INDEX.md)로 현재 유효한 것과 기록용을 구분.

## 4. Mac 점검 목록

1. 빌드: `swift build` 와 `swift build -c release` (경고 수가 늘지 않았는지도 확인).
2. 테스트: `swift test` 전체. 특히 HDRCalibrationTests의 source hash 필수 파일 테스트, ProxyFrameCache 다이제스트 테스트(이 브랜치에서 다이제스트는 그대로여야 함).
3. 정적 점검: `python3 Tests/verify_no_frozen_access.py --scope config/pre-frozen-seal-scope.json`, `python3 Tests/verify_no_frozen_access_test.py` (Linux에서 둘 다 PASS 확인함).
4. Tune 점수 비트 동일: `calibration-scoring-speedups`(e93fc0a)와 `refactor-structure`에서 평소 쓰는 Tune 점수 명령을 같은 매니페스트, 같은 시드로 각각 돌리고 결과 JSON을 비교. 커밋, 트리, 소스 해시, 시각 필드만 달라야 하고 점수와 후보 순위는 같아야 합니다. 예:
   ```
   # 필드 이름은 실제 결과 JSON에 맞게 고쳐 쓰기
   jq 'del(..|.generatedAt?, .sourceHash?, .gitCommit?, .gitTree?)' before.json > a.json
   jq 'del(..|.generatedAt?, .sourceHash?, .gitCommit?, .gitTree?)' after.json > b.json
   cmp a.json b.json
   ```
5. 소스 해시가 바뀌므로 기존 freeze/seal 아티팩트와 비교하는 게이트는 새 소스 해시 기준으로 다시 만들어야 합니다(어떤 소스 변경에서도 마찬가지).
