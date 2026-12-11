# 브랜치 합치기 계획 (merge-plan)

`calibration-scoring-speedups`(e93fc0a)에서 갈라진 브랜치들을 어떤 순서로 합칠지 정리한 문서입니다.
Linux에서 시험으로 합쳐 보고 Python 테스트만 돌렸습니다. Swift/Metal 빌드는 하지 않았습니다.
시험 합치기는 로컬 브랜치에서만 했고, 원격의 어떤 브랜치에도 합친 결과를 올리지 않았습니다.

## 1. 결론

- **충돌 없음.** 아래 7단계를 순서대로 `git merge --no-ff` 하면 모든 단계가 손대지 않고 합쳐집니다.
  두 브랜치씩 모든 짝을 `git merge-tree`로 합쳐 봐도 충돌이 없었습니다(순서를 바꿔도 글자 충돌은 없음).
- **Python 테스트는 매 단계 모두 통과.** 기준 17개 파일 126개 → 마지막 단계 19개 파일 164개.
  `Tests/verify_no_frozen_access.py`(`--scope config/pre-frozen-seal-scope.json`)와 `_test.py`도 매 단계 PASS.
- **프록시 캐시 키 그대로.** 마지막 단계에서도 `FrameIO.swift`, `MetadataProbe.swift`, `ProxyFrameCache.swift`,
  `Decode.swift`, `V4DatasetAudit.swift`가 e93fc0a와 같고, `decoderSourceDigest`를 다시 계산하면 `e62fd2d6…5032`.
- **`deblock-eval`은 따로 합치지 마세요.** `FrameIO.swift`의 두 함수를 `private`에서 풀어서 프록시 캐시 키가 바뀝니다.
  `deblock-integrate`가 그 변경을 되돌리고 `SourceFrameReader.swift`에 사본을 두었으며, `deblock-eval` 두 커밋과
  `deblock-reference`(196796a)를 이미 품고 있으니 `deblock-integrate`를 합치면 둘 다 함께 들어옵니다.

## 2. 순서

시험한 브랜치 끝 커밋: av1-main10-notes c9dd8e1, highlight-recovery 498fddd, refactor-structure dbb42b5,
scoring-parallel cfde5c7, refactor-shader-lut 327e725, deblock-integrate 21015c9, deblock-temporal 96c83e4.

| 단계 | 브랜치 | 바뀌는 것 | Mac 빌드 | Tune 점수 |
|---|---|---|---|---|
| 1 | av1-main10-notes | 문서 1개 | 필요 없음 | 해당 없음 |
| 2 | highlight-recovery | `tools/highlight-recovery`, 설계 문서 | 필요 없음 | 해당 없음 |
| 3 | refactor-structure | 죽은 코드 제거, halton 공용화, v4 파일 쪼개기 | 필요 | 비트 동일 |
| 4 | scoring-parallel | 장면 채점 병렬화, 중복 계산 제거 | 필요 | 비트 동일 |
| 5 | refactor-shader-lut | LUT 표를 `SDRToHDRTables.metalinc`로 분리 (3단계 4커밋 포함, 새 커밋은 2개) | 필요 | 비트 동일 |
| 6 | deblock-integrate | 엔진 디블로킹(+deblock-reference, deblock-eval) | 필요 | 비트 동일 (모든 프리셋 강도 0) |
| 7 | deblock-temporal | `tools/deblock-reference` 시간 방향 참조 구현 | 필요 없음 | 해당 없음 |

순서를 이렇게 둔 이유:
- 1, 2는 코드가 아니라서 먼저 넣어도 아무 위험이 없습니다.
- 3~5는 "동작이 같아야 하는" 변경입니다. 기능 변경(6)보다 먼저 넣어야 Tune 점수를 단계마다 직전 단계와 비교해
  "같음"을 확인할 수 있습니다. 4는 3과 `V2Runner.swift`를 함께 고치지만 자동으로 합쳐지고, 결과는 두 변경의
  합 그대로입니다(3이 지운 `sceneCutMetrics`와 `halton`만 빠지고 4의 변경은 모두 남음).
- 5는 3 위에서 만든 브랜치라 3 다음이 자연스럽습니다.
- 6은 Mac에서 아직 작업 중이라 코드 변경 중 마지막에 둡니다. 5 위에 합쳐도 충돌이 없고, 합친 뒤 include를 펼친
  셰이더가 `deblock-integrate`의 `SDRToHDR.metal`과 **바이트 단위로 같습니다**
  (1,199,949 B, SHA-256 `046e8f7a993248391ce72779d46f4b2c4018ee0a811a6e26059ce5993d557b72`,
  `emit_youtube_lut.py --check` OK). 디블로킹 커널은 표 영역 밖에 들어가서 `--split`이 필요 없었습니다.
- 7은 `deblock-integrate`가 품은 196796a 위의 커밋 하나라서 6 다음에 그대로 들어갑니다.

아직 올라오지 않은 브랜치:
- **deblock-motion**: 7 다음. `deblock-temporal` 위에서 만든 Python 작업이면 충돌 가능성이 낮습니다.
- **highlight-recovery-metal**: 6 다음. `SDRToHDR.metal`, `HDRConfiguration.swift`, `HDRProcessor.swift`를
  `deblock-integrate`와 같은 자리에서 고칠 가능성이 높으니, 올라오면 6단계 결과 위에서 다시 시험 합치기를 하세요.
  표가 아직 셰이더 안에 있는 브랜치면 먼저 `python3 -I dataset/analysis/emit_youtube_lut.py --split .`을 돌린 뒤 합치면
  충돌이 표 바깥 줄로 줄어듭니다.

## 3. 합치는 방법

원격 브랜치는 하나도 고치지 않고, 새 통합 브랜치에서 단계별로 합칩니다. Mac 점검이 통과한 단계까지만 다음으로 넘어갑니다.

```
git fetch origin
git switch -c integration origin/calibration-scoring-speedups
git merge --no-ff origin/av1-main10-notes
git merge --no-ff origin/highlight-recovery
git merge --no-ff origin/refactor-structure     # Mac 점검 3
git merge --no-ff origin/scoring-parallel       # Mac 점검 4
git merge --no-ff origin/refactor-shader-lut    # Mac 점검 5
git merge --no-ff origin/deblock-integrate      # Mac 점검 6
git merge --no-ff origin/deblock-temporal
```

`deblock-integrate`에 새 커밋이 생기면 그 끝을 다시 합치면 됩니다. 시험한 21015c9 이후 커밋은 이 문서가 확인하지 않았습니다.

## 4. 단계마다 Mac에서 할 일

공통: `swift build`, `swift build -c release`(경고 수가 늘지 않았는지), `swift test`,
`python3 Tests/verify_no_frozen_access.py --scope config/pre-frozen-seal-scope.json`,
`python3 Tests/verify_no_frozen_access_test.py`.
Tune 비교는 같은 매니페스트, 같은 시드로 직전 단계와 이번 단계에서 평소 Tune 점수 명령을 돌리고
`docs/REFACTORING_PLAN.md` 4장의 jq 명령처럼 `generatedAt`, `sourceHash`, `gitCommit`, `gitTree`만 지운 뒤 비교합니다.
점수와 후보 순위가 같아야 합니다. 소스 해시는 Swift/Metal이 바뀌는 단계마다 당연히 바뀝니다.

- **3 refactor-structure**: `docs/REFACTORING_PLAN.md` 4장. `ProxyFrameCacheTests`(다이제스트 e62fd2d6)가 통과하는지.
  Tune: e93fc0a 대비 비트 동일.
- **4 scoring-parallel**: `docs/SCORING_PARALLEL_CHECKLIST.md`, `scripts/scoring-parallel-check.sh`.
  Tune: 3단계 대비 비트 동일, 그리고 `SDR2HDR_SCORING_PARALLEL=0`과 기본값(스레드 4)이 서로 비트 동일. 걸린 시간도 기록.
- **5 refactor-shader-lut**: `docs/SHADER_LUT_CHECKLIST.md` 1~8.
  번들에 `default.metallib`가 있거나, `SDRToHDR.metal`과 `SDRToHDRTables.metalinc`가 함께 있는지.
  `xcrun metal -E -P` 전처리 결과가 4단계 셰이더와 같은지. Tune: 4단계 대비 비트 동일.
- **6 deblock-integrate**: 가장 꼼꼼히 볼 단계입니다. 6은 원래 표가 들어 있는 큰 셰이더 위에서 만들어졌고,
  여기서 처음으로 분리된 셰이더와 만납니다.
  - `swift test --filter 'SDRDeblockTests|MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests|FlatAreaMetricsTests|PlayableInputReencodeTests|ProxyFrameCacheTests'`
  - `testProductionResourcesLoadWithEveryKernel`이 새 디블로킹 커널까지 올리는지. 오프라인(`default.metallib`)과
    런타임 소스 경로 둘 다에서 디블로킹 파이프라인이 만들어지는지(`libraryOrigin` 로그).
  - `xcrun metal -E -P Sources/HDRCore/Shaders/SDRToHDR.metal`의 결과가
    `git show origin/deblock-integrate:Sources/HDRCore/Shaders/SDRToHDR.metal`을 전처리한 결과와 같은지.
  - `HDRSample --deblock-probe`와 `--source-study --on-deblock 128,128g,64,64g`가 `deblock-integrate` 단독 빌드와 같은 값을 내는지.
  - Tune: 5단계 대비 비트 동일(모든 프리셋의 `sdrDeblockStrength`가 0). 강도 0 출력이 바이트 동일하다는
    `deblock-integrate` 커밋의 확인을 합친 트리에서 한 번 더.
- **1, 2, 7**: 빌드할 것 없음. `python3 -m pytest tools/highlight-recovery/test_hr.py`,
  `tools/deblock-reference/test_deblock_reference.py`, `python3 -I tools/deblock-reference/draft/cpu-check/check_draft.py`.

## 5. Linux에서 확인한 것

| 단계 | 합친 커밋(로컬) | Python 테스트 파일 | 통과 사례 |
|---|---|---|---|
| 기준 e93fc0a | | 17/17 | 126 |
| 1 | 8c2322b | 17/17 | 126 |
| 2 | f387a31 | 18/18 | 134 |
| 3 | be1e177 | 18/18 | 134 |
| 4 | a522cc3 | 18/18 | 134 |
| 5 | d96f70e | 18/18 | 141 (`test_emit_youtube_lut.py` 3 → 10) |
| 6 | 2279a9d | 19/19 | 158 (`test_deblock_reference.py` 17) |
| 7 | e62deb7 | 19/19 | 164 (`test_deblock_reference.py` 23) |

그 밖에: 각 Swift 모듈에서 최상위 선언 이름이 겹치는 곳 없음(단순 검색), `check_draft.py` OK,
마지막 단계와 e93fc0a 차이는 79개 파일. 로컬 합친 커밋 해시는 다시 합치면 달라집니다.
