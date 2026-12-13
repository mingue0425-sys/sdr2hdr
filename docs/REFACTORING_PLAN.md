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

1. ~~**통계 helper 통합**~~ → `refactor-stats`에서 함(아래 5장). 본문이 똑같은 것만 묶었고, 다른 것은 그대로 두고 차이를 5장에 적었습니다.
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

## 5. refactor-stats: 통계 helper 정리 (A.1)

작성: 2026-12-11. 기준: `refactor-structure`(dbb42b5)에 `scoring-parallel`(cfde5c7)을 합친 커밋(충돌 없음).
Linux에서 컴파일러 없이 만들었습니다. 첫 빌드와 테스트는 Mac에서 합니다(5.4).

### 5.1 한 일

새 파일 `Sources/HDRCalibration/CalibrationStatistics.swift`(internal `enum CalibrationStatistics`)에 아래 함수를 두고, 본문이 똑같던 복사본을 지웠습니다.
식, 부동소수 연산 순서, 빈 입력일 때 값은 원본을 그대로 옮겼습니다.

| 공용 함수 | 대신한 복사본 |
|---|---|
| `sortedFinite`, `percentileNearestRank(sorted:_:)`, `percentileNearestRank([Double])` | `V2MetricsEvaluator.percentile`·`percentile(sorted:)`·`sortedFinite`, `V61ErrorAttributionMath.percentile`, V4LiveImport의 신뢰도 `percentile` 클로저 |
| `percentileNearestRank([Float]) -> Float` | `Evaluation.swift`의 Float `percentile` (1089줄 근처) |
| `finiteMean` | `V2MetricsEvaluator.average`(private), `V61ErrorAttributionMath.average` |
| `clampedCorrelation([Float], [Float])` | `MatcherDiagnostics.correlation`, `V6TransferInvariantMatcher.correlation` (두 벌이 한 글자도 같았음) |
| `confidenceQuantiles` | `Alignment.swift`의 `quantiles`, `MatcherDiagnostics.quantiles`(호출부 없던 private 복사본, 삭제) |
| `upperMedian` (정렬 후 `count / 2`, 빈 배열 0) | MatcherDiagnostics `aggregateMetrics`의 `median`(빈 배열은 바로 위 guard로 막힘), RobustnessStudy의 `median` 클로저 |
| `meanAbsLogError`, `percentileRegionError` | V6.1 `averageAbsLog`·`percentileRegionError`, V6.2 `meanAbsLog`·`percentileRegionError` |

호출부를 거의 그대로 두려고 다음은 한 줄짜리 전달 함수로 남겼습니다: `V2MetricsEvaluator.percentile`·`percentile(sorted:)`·`sortedFinite`·`average`, `V61ErrorAttributionMath.average`·`percentile`(public API), Evaluation의 Float `percentile`, 두 `median` 클로저, V4LiveImport `percentile` 클로저.
같은 타입에 같은 이름의 다른 오버로드가 있으면 모듈 함수가 가려지기 때문에 전역 함수 대신 `CalibrationStatistics.` 접두어를 씁니다.

동작이 바뀌지 않는 이유가 따로 필요한 두 곳:
- **V6.1 `percentileRegionError`의 미리 정렬 제거**: 원래 `reference.sorted()`를 넘겼지만 `percentile`이 다시 유한값만 걸러 정렬하므로 고르는 값의 집합과 순서가 같습니다. -0.0과 0.0 중 어느 쪽이 뽑히든 `low`/`high`는 비교에만 쓰여 결과가 같습니다. Python으로 NaN·inf·-0.0을 섞은 12,000회 모의 비교에서 차이 0.
- **V4LiveImport 클로저**: 원래 식은 `max(…, 0)`이 없었지만 호출 인자가 0.1, 0.5, 0.9뿐이라 같은 인덱스입니다.

검사:
- `python3 -I scripts/refactor_stats_line_check.py HEAD~1 HEAD` (이 커밋 기준): 지운 120줄이 모두 새 파일에 그대로 있거나(이름만 바뀐 줄은 스크립트의 표에 명시), 호출부 18줄이 이름만 바뀌어 같은 파일에 다시 있음. 남는 3줄은 위의 V6.1 미리 정렬.
- 새 테스트 `Tests/HDRCalibrationTests/CalibrationStatisticsTests.swift`: 지운 원본 복사본을 그대로 넣어 두고, NaN·inf·-0.0·중복·빈 배열이 섞인 68개 입력에서 공용 함수와 `bitPattern`이 같은지 비교합니다.
- `verify_no_frozen_access.py` / `_test.py`: Linux에서 PASS.

건드리지 않은 파일: Decode.swift, FrameIO.swift, MetadataProbe.swift, ProxyTemporalProvenance.swift, ProxyFrameCache.swift, V4DatasetAudit.swift(프록시 캐시 다이제스트 그대로), SDRToHDR.metal, 디블록·하이라이트 작업 파일(HDRProcessor, MetalContext, HDRConfiguration, PresetStudy, Models, HDRBenchmark, HDRSample, CalibrationTests.swift). 지금 원격의 deblock-*·highlight-recovery-metal·refactor-shader-lut 브랜치와 겹치는 파일은 없습니다.

### 5.2 그대로 둔 것 (구현이 달라서)

| 위치 | 다른 점 |
|---|---|
| `Evaluation.percentile([Double])` (260줄 근처, 채점 경로) | 빈 입력이 0이 아니라 NaN |
| `RobustnessStudy.percentile([Float])` | 유한값을 거르지 않음 |
| `Models.swift` `MetricVector.init(values:)` 안 `percentile` | 빈 입력 NaN. 디블록 작업 파일이라 미룸 |
| `V4DatasetAudit.swift` 신뢰도 `percentile` 클로저 | 공용 함수와 같은 식이지만 프록시 캐시 다이제스트 대상이라 미룸(6. fourCC와 같은 커밋에) |
| `HDRBenchmark/main.swift` `percentile` | 빈 입력 NaN, 유한값을 거르지 않음. 다른 타깃이고 디블록 작업 파일 |
| `DarkSlope.median`, PresetStudy `familySummary`의 `median` | 짝수 개일 때 가운데 둘의 평균(진짜 중앙값). PresetStudy는 빈 입력 NaN |
| `V6TransferInvariantMatcher.medianAbsolute` | Float, 절댓값 먼저 |
| `V2MetricsEvaluator.correlation` | 평균은 유한값만, 합은 전체, [-1, 1]로 자름, 없으면 nil |
| `Evaluation.correlation` | 평균에 유한값 거르기 없음, 분모 > 0, 자르지 않음, 없으면 nil |
| `V61ErrorAttributionMath.pearson` | 유한 쌍만 남긴 뒤 계산, 자르지 않음, Spearman과 사유까지 담은 결과 구조체 |
| HDRCore(HDRConfiguration 3벌, HDRDebug, HDRTemporalHistogramAttribution), HDRPlayer(PlayerMetrics, OverlayMetrics), 테스트의 RealMediaRegressionRunner | 다른 모듈. HDRCore는 실서비스 렌더 경로이고 HDRConfiguration은 작업 중 |

다른 것을 합치려면 이름에 방식을 드러낸 새 함수(예: `percentileNearestRankOrNaN`, `pearsonClamped`)로 따로 두는 것이 안전합니다. 하나로 맞추면 점수가 바뀝니다.

### 5.3 다음 후보

- V4DatasetAudit 클로저와 HDRCore 쪽 정리는 각각 다이제스트 무효화 커밋, 디블록·하이라이트 합치기 뒤로.
- A.2 SHA-256, A.3 writeJSON은 그대로 다음 순서.

### 5.4 Mac 점검 목록 (refactor-stats)

1. 빌드: `swift build`, `swift build -c release`. 새 경고가 없는지. 특히 `CalibrationStatistics`를 못 찾는다는 오류나, 같은 이름 오버로드 때문에 호출이 모호하다는 오류가 없는지.
2. 새 테스트: `swift test --filter CalibrationStatisticsTests` 전부 통과.
3. 이전 테스트: `swift test --filter ScoringParallelismTests`, 그리고 `swift test` 전체. ProxyFrameCache 다이제스트 테스트(e62fd2d6…)는 그대로 통과해야 합니다(다섯 파일 안 건드림).
4. 줄 검사: `python3 -I scripts/refactor_stats_line_check.py HEAD~1 HEAD` 가 종료 코드 0 (이 브랜치의 끝 커밋 기준. 다른 커밋을 얹은 뒤에는 BASE/HEAD를 이 커밋 앞뒤로 지정).
5. Tune 점수 비트 동일: 합친 커밋(refactor-structure + scoring-parallel, 이 브랜치의 첫 부모)과 이 브랜치 끝에서 평소 Tune 명령을 같은 매니페스트·시드로 돌려 4장의 jq 명령으로 비교. 점수와 후보 순위가 같아야 합니다. `SDR2HDR_SCORING_PARALLEL=0`과 기본값도 서로 같아야 합니다(`scripts/scoring-parallel-check.sh`).
6. v6.1 attribution과 v6.2 adaptive를 아직 쓴다면 한 번씩 돌려 이전 결과 JSON과 같은지(지역 오차가 공용 함수로 바뀐 곳). 안 쓰면 2번 테스트로 충분합니다.
7. 소스 해시는 바뀌므로 freeze/seal 비교 게이트는 새 해시 기준으로 다시 만들기(4장 5번과 같음).
