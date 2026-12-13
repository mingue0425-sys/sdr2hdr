# 브랜치 합치기 계획 (merge-plan)

`calibration-scoring-speedups`(e93fc0a)에서 갈라진 브랜치들을 어떤 순서로 합칠지 정리한 문서입니다.
2026-12-13에 새로 생긴 브랜치 8개를 넣어 16단계로 다시 짰습니다(이전 판은 8단계, 81ab2a0).
Linux에서 시험으로 합쳐 보고 Python 테스트, 셰이더 `--check`, 프록시 캐시 다이제스트만 확인했습니다.
Swift/Metal 빌드는 하지 않았습니다. 시험 합치기는 로컬 브랜치에서만 했고, 원격 브랜치에는 아무것도 합치지 않았습니다.

## 1. 결론

- **충돌은 마지막 16단계(`highlight-recovery-metal`) 한 곳뿐.** 나머지 15단계는 손대지 않고 합쳐집니다.
  충돌 파일은 이전과 같은 3개(`HDRProcessor.swift`, `MetalContext.swift`, `SDRToHDR.metal`)이고, 이번에는 공간 디블록에
  시간 디블록(`deblock-temporal-metal`)까지 들어온 트리와 만납니다. 6장 규칙대로 풀었고, 풀이를 그대로 재현하는 패치
  `docs/merge-plan/step16-highlight-recovery-metal.patch`를 같이 올렸습니다.
- **Python 테스트는 매 단계 모두 통과.** 기준 17개 파일 126개 → 16단계 26개 파일 236개.
  `Tests/verify_no_frozen_access.py`(`--scope config/pre-frozen-seal-scope.json`)와 `_test.py`도 매 단계 PASS.
- **셰이더 `emit_youtube_lut.py --check`는 9단계부터 매 단계 OK.** include를 펼친 셰이더가 10단계에서는
  `deblock-integrate`(37862fa)의, 15단계에서는 `deblock-temporal-metal`(34ccd1d)의 `SDRToHDR.metal`과 바이트 단위로 같습니다.
- **프록시 캐시 키 그대로.** 16단계에서도 `decoderSourceDigest`를 다시 계산하면 `e62fd2d6…5032`.
- **기능 스위치 기본값 그대로.** `regression-harness`의 `defaults` 검사를 16단계 트리에 돌리면
  `sdrDequantizeStrength` 0, `sceneStatisticsGridWidth` 16, `sdrDeblockStrength` 0, `highlightRecovery` 0, 어느 프리셋도 켜지 않음.
  새 스위치 `sdrDeblockTemporal`도 기본 `false`(이 검사는 아직 모르는 스위치라 15단계에서 따로 봅니다).
- **`deblock-eval`은 여전히 따로 합치지 마세요.** `deblock-integrate`가 그 변경을 품고 `FrameIO.swift`는 되돌려 둡니다.
- **바뀐 끝 커밋 주의.** 이전 판이 시험한 `deblock-integrate` 21015c9 이후 5커밋(37862fa까지)이 더 들어왔습니다.
  그중 0aff96b가 grain guard를 지워서 셰이더 파라미터 구조체의 마지막 필드가 바뀌었고, 이전 판 부록의 7단계 풀이는
  이제 맞지 않습니다. 이 판의 6장과 패치를 쓰세요.

## 2. 민규 님이 정할 것

시험 합치기로는 정할 수 없는 것들입니다. 순서표는 아래 기본값으로 짰습니다.

1. **v2-run·v3-run 정리.** `docs/REFACTORING_PLAN.md` 3장 1번: v2-run, v3-run, v6-1-attribution 같은 은퇴한 세대 명령을
   지울지, 보관 폴더로 옮길지, 그대로 둘지. 아직 정리 브랜치가 없어서 이번 순서에는 없습니다. 정하시면 16단계 뒤에 넣습니다.
   같은 질문: v6.1 attribution과 v6.2 adaptive를 아직 쓰시면 8단계에서 그 결과도 비교해야 합니다(`REFACTORING_PLAN.md` 5.4의 6번).
2. **16단계 `highlight-recovery-metal`을 지금 합칠지.** 기본 꺼짐이라 출력은 그대로지만, 아직 컴파일해 본 적 없는 초안이고
   `perf-budget`과 `highlight-lite`가 4K에서 무겁다고 추정했습니다(lite는 디스패치 66 → 10개로 줄이는 방법을 제시).
   `highlight-temporal`도 만드는 중입니다. 권하는 방법: 15단계까지 합치고 Mac 점검을 통과시킨 뒤, 16단계는 빌드와 꺼짐 확인만
   해 보고 그때 넣을지 정하기. 미루더라도 15단계까지는 영향이 없습니다.
3. **Tune 비교에 쓸 입력.** `regression-harness`의 기준 기록에 넣을 클립 두 개, 시각, 프리셋, `preset-study` 인자는
   민규 님 평소 Tune 명령에서 고르셔야 합니다(4장 예시는 `scripts/scoring-parallel-check.sh` 머리말의 예시).

## 3. 순서

| 단계 | 브랜치 | 끝 커밋 | 바뀌는 것 | Mac 빌드 | Tune 점수 |
|---|---|---|---|---|---|
| 1 | regression-harness | 35b710f | `scripts/merge-step-check.sh`와 도우미, 설명 문서 | 필요 없음 | 해당 없음 |
| 2 | perf-budget | dffafc8 | 4K 60fps GPU 예산 문서와 추정 스크립트 | 필요 없음 | 해당 없음 |
| 3 | av1-main10-notes | c9dd8e1 | 문서 1개 | 필요 없음 | 해당 없음 |
| 4 | highlight-recovery | 498fddd | `tools/highlight-recovery`, 설계 문서 | 필요 없음 | 해당 없음 |
| 5 | highlight-lite | 07a83a8 | `tools/highlight-lite`(Python 연구), `docs/HIGHLIGHT_RECOVERY_LITE.md` | 필요 없음 | 해당 없음 |
| 6 | refactor-structure | dbb42b5 | 죽은 코드 제거, halton 공용화, v4 파일 쪼개기 | 필요 | e93fc0a와 비트 동일 |
| 7 | scoring-parallel | cfde5c7 | 장면 채점 병렬화 | 필요 | 6단계와 비트 동일 |
| 8 | refactor-stats | 6b3d425 | 같은 통계 함수 공용화(`CalibrationStatistics`), 새 테스트 | 필요 | 7단계와 비트 동일 |
| 9 | refactor-shader-lut | 327e725 | LUT 표를 `SDRToHDRTables.metalinc`로 분리 | 필요 | 8단계와 비트 동일 |
| 10 | deblock-integrate | 37862fa | 엔진 공간 디블록(+deblock-reference, deblock-eval), grain guard 제거 | 필요 | 9단계와 비트 동일 |
| 11 | deblock-temporal | 96c83e4 | 시간 방향 디블록 Python 참조 | 필요 없음 | 해당 없음 |
| 12 | deblock-motion | 5adfa05 | 움직임·장면 전환·워밍업 Python 참조(4차) | 필요 없음 | 해당 없음 |
| 13 | deblock-p010 | 1af6bd1 | 10비트 luma Python 연구(5차) | 필요 없음 | 해당 없음 |
| 14 | deblock-chroma | 6f6d9df | 크로마 계단 연구와 크로마 디블록 Python 시제품 | 필요 없음 | 해당 없음 |
| 15 | deblock-temporal-metal | 34ccd1d | 시간 디블록 Metal 엔진과 HDRProcessor 연결(기본 꺼짐) | 필요 | 10단계와 비트 동일 |
| 16 | highlight-recovery-metal | aa4a996 | 하이라이트 복원 Metal 커널과 Swift 연결(기본 꺼짐) | 필요 | 15단계와 비트 동일 |
| 자리 | scene-cut-study | 아직 없음 | 만드는 중 | | |
| 자리 | highlight-temporal | 아직 없음 | 만드는 중 | | |

이전 판 번호와의 대응: 1→3, 2→4, 3→6, 4→7, 5→9, 6→10, 7→16, 8→11.

순서를 이렇게 둔 이유:
- **1~5는 코드가 아닙니다.** Swift/Metal 파일을 하나도 바꾸지 않아서 먼저 넣어도 위험이 없습니다.
  `regression-harness`를 맨 앞에 둔 것은 이후 단계 검사에 쓰는 도구라서입니다(검사는 별도 워크트리의 사본으로 돌리므로
  합치는 쪽에 없어도 되지만, 기록은 함께 남는 편이 좋습니다). `highlight-lite`는 `highlight-recovery` 위에서 만들어서 바로 뒤.
- **6~9는 "동작이 같아야 하는" 변경입니다.** 기능 변경(10, 15, 16)보다 먼저 넣어야 Tune 점수를 단계마다 직전과 비교해
  "같음"을 확인할 수 있습니다. `refactor-stats`는 6과 7을 합친 커밋 위에서 만들어서 7 바로 뒤, 9와는 겹치는 파일이 없습니다.
- **10 다음 11~14는 Python뿐입니다.** 15(`deblock-temporal-metal`)가 10, 11, 12를 모두 품은 브랜치라서 그 앞에 두면
  15에서 들어오는 것은 Metal 포트 커밋뿐입니다. 13, 14는 12 위의 Python 작업이고 15와도 충돌이 없습니다(`merge-tree`로 확인).
  덕분에 Tune 비교는 10 → 15로 바로 이어집니다.
- **16을 마지막에 둔 이유.** 15와 16은 메인 커널의 텍스처·버퍼 인자, 텍스처 풀, 파이프라인 목록을 같은 자리에서 고칩니다.
  디블록 쪽을 끝까지 넣은 뒤 한 번만 풀면 충돌 풀이가 한 번으로 끝납니다. 또 16은 아직 컴파일해 본 적 없는 초안이라,
  빌드가 실패해도 그 앞 15단계는 이미 검증된 상태로 남습니다.
- **자리만 잡은 두 브랜치.** `scene-cut-study`: 12 위의 Python 작업이면 14 다음, Swift/Metal을 고친다면 16 다음에 다시 시험.
  `highlight-temporal`: Python뿐이면 5 다음 아무 데나, 복원 커널을 고친다면 16 다음에 다시 시험. 올라오면 이 문서를 고칩니다.
- **`docs/MERGE_PLAN.md` 자체.** 1단계(`regression-harness`)와 2단계(`perf-budget`)는 이 문서의 81ab2a0 판을 함께 가져옵니다.
  integration 브랜치의 그 사본은 옛 판이니 읽을 때는 `origin/merge-plan`의 이 판을 보세요. 끝에 바꿔 두고 싶으면
  `git checkout origin/merge-plan -- docs/MERGE_PLAN.md docs/merge-plan`을 커밋하면 됩니다(선택).

## 4. 준비 (Mac, 한 번)

통합 브랜치를 새로 만들고, 검사 도구는 별도 워크트리에 둡니다. 원격 브랜치는 하나도 고치지 않습니다.

Mac Claude Code에 붙여 넣을 지시문:

```
~/sdr2hdr에서 git fetch origin 하고, origin/regression-harness를 ../sdr2hdr-harness 워크트리로 꺼내 줘.
그다음 origin/calibration-scoring-speedups에서 integration 브랜치를 새로 만들고,
../sdr2hdr-harness/scripts/merge-step-check.sh record 로 기준을 ~/merge-checks/00-base에 기록해 줘.
입력·시각·프리셋·preset-study 인자는 내가 알려 줄게(docs/MERGE_STEP_CHECK.md "쓰는 법" 예시 형식).
요약 줄을 보여 주고, frames-unstable.txt가 비어 있는지 확인해 줘. 원격에는 아무것도 push하지 마.
```

확인할 것:
- 기준 기록이 PASS로 끝나고 `frames-unstable.txt`가 비어 있음(두 번 렌더한 해시가 같음).
- 이전 판으로 이미 합친 integration 브랜치가 있다면 버리고 새로 만드세요. 순서가 바뀌어 합친 커밋 해시가 달라집니다.

이후 지시문의 `$H`는 `../sdr2hdr-harness/scripts/merge-step-check.sh`입니다. `compare`의 출력 폴더가 다음 단계의 기준입니다.
기준 사슬: 00-base → 06 → 07 → 08 → 09 → 10 → 15 → 16. 빌드가 필요 없는 단계는 검사를 건너뜁니다.

## 5. 단계별 Mac 지시문

모든 빌드 단계의 공통 항목(`merge-step-check.sh compare`가 한 줄로 냄): `swift build -c release`(경고 수 증가 없음),
가드 두 개, 스위치 기본값, 고정 입력 프레임 해시, 여러 프레임 덤프(10단계부터), Tune 점수 비트 비교, 병렬=직렬(7단계부터).
`--swift-test`를 붙이면 `swift test` 전체도 돕니다. 아래 단계별 항목은 그 밖에 따로 볼 것입니다.
어느 단계든 PASS가 아니면 다음 단계로 가지 마세요.

### 1~5단계 (문서·Python만)

```
integration 브랜치에 origin/regression-harness, origin/perf-budget, origin/av1-main10-notes,
origin/highlight-recovery, origin/highlight-lite를 이 순서로 하나씩 git merge --no-ff 해 줘.
충돌이 나면 멈추고 알려 줘. 끝나면 python3 -m pytest tools/highlight-recovery tools/highlight-lite 결과와
python3 -I scripts/test_merge_step_check.py 결과를 보여 줘. Swift 빌드는 하지 마.
```

확인할 것: 충돌 없음. `git diff --stat HEAD~5 -- Sources Tests Package.swift`가 비어 있음. 테스트 통과
(Linux: `test_hr.py` 8, `test_lite.py` 7, `test_merge_step_check.py` 12).

### 6단계 refactor-structure

```
integration에 origin/refactor-structure를 git merge --no-ff 해 줘. 충돌이 나면 멈춰.
그다음 $H compare --baseline ~/merge-checks/00-base --out ~/merge-checks/06 --step 6 --swift-test 를 돌리고 요약 줄을 보여 줘.
docs/REFACTORING_PLAN.md 4장 Mac 점검도 해 줘.
```

확인할 것: compare PASS(Tune e93fc0a와 비트 동일), `ProxyFrameCacheTests` 통과(다이제스트 e62fd2d6).

### 7단계 scoring-parallel

```
integration에 origin/scoring-parallel을 git merge --no-ff 해 줘.
$H compare --baseline ~/merge-checks/06 --out ~/merge-checks/07 --step 7 를 돌리고, docs/SCORING_PARALLEL_CHECKLIST.md 항목도 확인해 줘.
병렬과 직렬 걸린 시간도 알려 줘.
```

확인할 것: compare PASS, 요약 줄에 `parallel = serial`. 걸린 시간 기록.

### 8단계 refactor-stats

```
integration에 origin/refactor-stats를 git merge --no-ff 해 줘.
$H compare --baseline ~/merge-checks/07 --out ~/merge-checks/08 --step 8 를 돌리고,
swift test --filter 'CalibrationStatisticsTests|ScoringParallelismTests' 와
python3 -I scripts/refactor_stats_line_check.py 6b3d425~1 6b3d425 결과를 보여 줘.
```

확인할 것:
- compare PASS(7단계와 비트 동일). `CalibrationStatistics`를 못 찾거나 오버로드가 모호하다는 오류·경고 없음.
- 줄 검사 종료 코드 0(Linux에서도 0, "removed lines checked: 120"). 이 브랜치 끝 커밋 앞뒤로 지정해야 합니다(`HEAD~1 HEAD` 아님).
- v6.1·v6.2를 아직 쓰시면 그 결과 JSON도 비교(2장 1번).

### 9단계 refactor-shader-lut

```
integration에 origin/refactor-shader-lut를 git merge --no-ff 해 줘.
$H compare --baseline ~/merge-checks/08 --out ~/merge-checks/09 --step 9 를 돌리고,
docs/SHADER_LUT_CHECKLIST.md 1~8과 python3 -I dataset/analysis/emit_youtube_lut.py --check . 결과를 보여 줘.
```

확인할 것: compare PASS. `--check` OK, 펼친 셰이더 1,185,018 B, SHA-256 `477589fa…c55b`(= 기준 e93fc0a의 `SDRToHDR.metal`).
번들에 `default.metallib`가 있거나 `SDRToHDR.metal`과 `SDRToHDRTables.metalinc`가 함께 있음.

### 10단계 deblock-integrate

```
integration에 origin/deblock-integrate를 git merge --no-ff 해 줘(끝 커밋 37862fa인지 먼저 확인).
$H compare --baseline ~/merge-checks/09 --out ~/merge-checks/10 --step 10 --swift-test 를 돌리고,
swift test --filter 'SDRDeblockTests|MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests|FlatAreaMetricsTests|PlayableInputReencodeTests|ProxyFrameCacheTests'
결과를 보여 줘. 그리고 docs/MERGE_PLAN.md 5장 10단계 "확인할 것"의 셰이더 비교와 HDRSample 비교를 해 줘.
```

확인할 것:
- compare PASS(9단계와 비트 동일, 모든 프리셋 `sdrDeblockStrength` 0). 여러 프레임 덤프는 여기서 처음 생겨 "new"로만 기록.
- `testProductionResourcesLoadWithEveryKernel`이 디블록 커널까지 올림. 오프라인(`default.metallib`)과 런타임 소스 둘 다(`libraryOrigin` 로그).
- `xcrun metal -E -P Sources/HDRCore/Shaders/SDRToHDR.metal` 결과가 `git show origin/deblock-integrate:Sources/HDRCore/Shaders/SDRToHDR.metal`
  전처리 결과와 같음(Linux: 펼친 셰이더가 바이트 동일, 1,198,372 B, `509452aa…`).
- `HDRSample --deblock-probe`와 `--source-study --on-deblock 128,64`가 `deblock-integrate` 단독 빌드와 같은 값.
  grain guard가 지워져서 이전 판의 `128g`, `64g`는 이제 받지 않습니다.

### 11~14단계 (Python만)

```
integration에 origin/deblock-temporal, origin/deblock-motion, origin/deblock-p010, origin/deblock-chroma를
이 순서로 하나씩 git merge --no-ff 해 줘. 충돌이 나면 멈춰. 끝나면 python3 -m pytest tools/deblock-reference 결과를 보여 줘.
Swift 빌드는 하지 마.
```

확인할 것: 충돌 없음. `git diff --stat HEAD~4 -- Sources Tests Package.swift`가 비어 있음. 테스트 통과
(Linux: `test_deblock_reference.py` 23, `test_motion.py` 10, `test_p010.py` 7, `chroma/test_chroma.py` 11).

### 15단계 deblock-temporal-metal

```
integration에 origin/deblock-temporal-metal을 git merge --no-ff 해 줘(끝 커밋 34ccd1d인지 먼저 확인).
$H compare --baseline ~/merge-checks/10 --out ~/merge-checks/15 --step 15 --swift-test 를 돌리고 요약 줄을 보여 줘.
그다음 docs/deblock-eval/TEMPORAL_METAL.md "Checks"의 parity 검사
(scripts/deblock_temporal_parity.py와 HDRSample --temporal-probe, scripts/deblock_temporal_compare.py)를 돌려 줘.
HDRConfiguration.swift에서 sdrDeblockTemporal 기본값이 false이고 프리셋이 켜지 않는지도 확인해 줘.
```

확인할 것:
- compare PASS(10단계와 비트 동일). 이 단계에서 들어오는 Swift/Metal은 Metal 포트 커밋뿐입니다(10~12는 이미 들어옴).
- `sdrDeblockTemporal` 기본 `false`, `HDRCore`·`HDRPlayer`·`HDRCalibration`에서 `true`로 두는 곳 없음(Linux에서 확인, `HDRSample`만 켬).
  harness의 스위치 검사는 이 스위치를 모르니 눈으로 한 번.
- parity가 `TEMPORAL_METAL.md`의 허용치 안(7개 시퀀스와 홀수 크기·level-128 시퀀스).
- `HDRSample --source-study --on-deblock 64,64t`가 `deblock-temporal-metal` 단독 빌드와 같은 값.
- `xcrun metal -E -P` 결과가 `origin/deblock-temporal-metal`의 셰이더 전처리 결과와 같음(Linux: 바이트 동일, 1,250,167 B, `752dacbf…`).
- 4K 한 프레임 시간: `HDRSample --temporal-probe … --whole-frame`. `perf-budget`(2단계)은 이 브랜치의 d671413을 읽고 쓴 문서라
  "메인 스레드를 세 번 멈춤", "상태가 전부 32비트" 같은 위험은 그 뒤 커밋(100ef58 GPU에서만 실행, 8619c14 16비트 상태)이
  다룬 것으로 보입니다(커밋 설명 기준, 재측정은 Mac에서).

### 16단계 highlight-recovery-metal (충돌, 2장 2번을 정한 뒤)

```
integration에 origin/highlight-recovery-metal을 git merge --no-ff --no-commit 해 줘. 충돌 3개가 날 거야.
origin/merge-plan의 docs/MERGE_PLAN.md 6장대로 풀어 줘: 세 파일을 우리 쪽(HEAD)으로 되돌린 뒤
git show origin/merge-plan:docs/merge-plan/step16-highlight-recovery-metal.patch | git apply --index 로 적용하고,
세 파일의 SHA-256이 6장 표와 같은지 확인한 다음 커밋해 줘. 패치가 안 맞으면 멈추고 알려 줘.
그다음 $H compare --baseline ~/merge-checks/15 --out ~/merge-checks/16 --step 16 --swift-test 를 돌리고 요약 줄을 보여 줘.
```

확인할 것:
- 빌드 성공. 이 단계는 처음 컴파일되는 코드가 들어갑니다(`docs/HIGHLIGHT_RECOVERY_METAL.md` "Mac checklist" 1~6).
- compare PASS(15단계와 비트 동일, 모든 프리셋 `highlightRecovery` 0).
- `swift test --filter 'HighlightRecoveryTests|SDRDeblockTests|MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests'`.
- `testProductionResourcesLoadWithEveryKernel`이 공간 디블록, 시간 디블록, 복원 커널을 모두 올림. 오프라인과 런타임 소스 둘 다.
  오래된 `default.metallib`가 새 커널을 가리면 복원 파이프라인이 nil이 되어 조용히 꺼진 채로 남습니다.
- `HDRShaderParameters`(Swift)와 `SDRToHDRParameters`(Metal) 필드 순서: `… perceptualImpact, highlightRecovery,
  sdrDequantizeStrength, sdrDeblockStrength, sdrDeblockMaxLevel, sdrDeblockRangeCodes, sdrDeblockClampCodes, sdrDeblockGate,
  sdrDeblockTemporal`(마지막). 자동 병합 결과라 손대지 않았지만 어긋나면 모든 출력이 틀어지니 눈으로 한 번.
- NV12 클립 하나에서 공간 디블록 0.5 + 복원 0.5, 그리고 시간 디블록(`64t`) + 복원 0.5를 각각 켜 보기: 둘 다 동작하는지,
  하얗게 날아간 영역이 그대로인지. 복원 커버리지 패스는 디블록 전 원본 luma를 읽고, 메인 커널은 디블록된 luma를 씁니다.
- P010과 BGRA 클립에서 복원만 켜 보기(P010 커널의 맵 인덱스를 5 → 7로 옮겼으니).
- 비용: `HDRBenchmark --width 3840 --height 2160 --highlight-recovery 1`과 0. `highlight-lite`의 추정과 비교.

## 6. 16단계 충돌 풀이 규칙

세 파일 모두 "같은 자리에 둘 다 새로 넣음" 충돌입니다. 이전 판 7단계와 같은 규칙에, 시간 디블록 몫이 더해졌습니다.

1. **텍스처 인덱스.** 메인 YUV 커널: 공간 디블록 아틀라스·코너 texture(5), (6), 시간 디블록 texture(8), (9)와 buffer(4), (5)
   (시간 디블록이 켜지면 5, 6에 평균과 평면이 들어감). 복원 맵은 비어 있는 **texture(7)**로 옮깁니다.
   NV12 커널 5개(기본, Guided, Debug, Sampled, GuidedSampled)는 충돌 줄에서, P010 커널 5개는 충돌 없이 합쳐진 줄에서 5 → 7.
   BGRA 커널은 그대로 texture(4). Swift 쪽은 `isYUV` 분기에서 디블록 묶음(5, 6, 8, 9, buffer 4, 5) 다음에 `index: 7`(복원).
2. `OutputTexturePool.Entry`: 두 필드 모두 둡니다. `deblockTextures(for:)`와 `highlightRecoveryResources(for:)`는
   git이 한 함수로 섞어 놓으니 두 함수로 되돌립니다(본문은 각 브랜치 그대로).
3. 프레임 인코딩: 디블록 준비 `switch`(시간 디블록 분기 포함) 다음에 복원 준비를, 공간 디블록 패스 다음에 복원 패스를 둡니다.
   서로의 결과를 읽지 않습니다. 시간 디블록은 메인 인코더 앞, 같은 커맨드 버퍼에 따로 인코딩됩니다.
4. `HDRShaderParameters(...)` 호출: `highlightRecovery:`를 `sdrDequantizeStrength:` 앞에, 디블록 인자는 그 뒤에(구조체 순서).
   `sdrDeblockTemporal`은 기본값 0이 있어 호출에 없고, 시간 디블록이 돌 때만 1로 바뀝니다.
5. `MetalContext.Kernels`: 디블록 파이프라인 4개 다음에 복원 커버리지 파이프라인 3개, 생성부도 같은 순서(쉼표 하나 추가).
   `temporalPlaceholderTexture`·`temporalPlaceholderBuffer`와 `highlightRecoveryPipelines`는 셋 다 둡니다.

**패치로 풀기.** `docs/merge-plan/step16-highlight-recovery-metal.patch`는 15단계 트리의 세 파일에서 풀이 결과까지의 차이입니다.
`git merge --no-commit` 뒤 `git checkout HEAD -- <세 파일>` → `git apply --index <패치>` 순서로 Linux에서 풀이 결과와
같은 트리(`0da835f78e23`)가 나오는 것을 확인했습니다. `deblock-temporal-metal`(34ccd1d)이나 `highlight-recovery-metal`(aa4a996)에
새 커밋이 생기면 패치가 안 맞을 수 있으니 그때는 위 규칙대로 직접 푸세요.

풀이 뒤 세 파일의 SHA-256(앞 16자리):

| 파일 | SHA-256 |
|---|---|
| `Sources/HDRCore/HDRProcessor.swift` | `72e9af0c9e9ccdcc` |
| `Sources/HDRCore/MetalContext.swift` | `d27e7c6961655772` |
| `Sources/HDRCore/Shaders/SDRToHDR.metal` | `6ef451a9f14f78c5` |

## 7. Linux에서 확인한 것

| 단계 | 합친 커밋(로컬) | Python 테스트 파일 | 통과 사례 | 펼친 셰이더 |
|---|---|---|---|---|
| 기준 e93fc0a | | 17/17 | 126 | 1,185,018 B `477589fa` |
| 1 regression-harness | a2524c7 | 18/18 | 138 | 같음 |
| 2 perf-budget | e504196 | 18/18 | 138 | 같음 |
| 3 av1-main10-notes | 80d798f | 18/18 | 138 | 같음 |
| 4 highlight-recovery | 0fc179b | 19/19 | 146 | 같음 |
| 5 highlight-lite | 9b25c23 | 20/20 | 153 | 같음 |
| 6 refactor-structure | 8c1b881 | 20/20 | 153 | 같음 |
| 7 scoring-parallel | be1c73f | 20/20 | 153 | 같음 |
| 8 refactor-stats | 5745759 | 20/20 | 153 | 같음 |
| 9 refactor-shader-lut | fb1a438 | 20/20 | 160 | `--check` OK, 같음 |
| 10 deblock-integrate | f00af54 | 21/21 | 177 | 1,198,372 B `509452aa` (= 브랜치 셰이더) |
| 11 deblock-temporal | 59710a3 | 21/21 | 183 | 같음 |
| 12 deblock-motion | 3c54a2c | 22/22 | 193 | 같음 |
| 13 deblock-p010 | a3950cc | 23/23 | 200 | 같음 |
| 14 deblock-chroma | 0ab79a7 | 24/24 | 211 | 같음 |
| 15 deblock-temporal-metal | ad9bbc0 | 25/25 | 229 | 1,250,167 B `752dacbf` (= 브랜치 셰이더) |
| 16 highlight-recovery-metal | 69bcf22 | 26/26 | 236 | 1,279,396 B `0e61d0e0` |

- 매 단계: 가드 PASS, 프록시 캐시 다이제스트 `e62fd2d6` 그대로.
- Swift/Tests를 바꾸는 단계는 6, 7, 8, 9, 10, 15, 16뿐(합친 커밋과 첫 부모의 차이로 확인). 나머지는 문서·Python·스크립트.
- 16단계 트리: 각 Swift 모듈에서 최상위 타입 이름이 겹치는 곳 없음(단순 검색), Metal 함수 이름 겹침(오버로드)은 기준과 같은 7개뿐,
  `merge_step_check.py defaults` OK 4.
- `git merge-tree`로 짝 확인(충돌 없음): refactor-stats와 refactor-shader-lut·deblock-integrate, highlight-lite와 highlight-recovery-metal,
  deblock-p010·deblock-chroma와 deblock-temporal-metal, deblock-p010과 deblock-chroma, regression-harness와 perf-budget.
  충돌: highlight-recovery-metal과 deblock-integrate, highlight-recovery-metal과 deblock-temporal-metal(같은 세 파일).
- `python3 -I scripts/refactor_stats_line_check.py 6b3d425~1 6b3d425` 종료 코드 0.
- 로컬 합친 커밋 해시는 다시 합치면 달라집니다. 테스트는 `git ls-files`의 `test_*.py`, `*_test.py` 파일마다 pytest로 돌렸습니다
  (`verify_no_frozen_access_test.py`는 스크립트로 실행).

## 부록: 16단계 충돌 풀이 (`git show --remerge-diff`)

자동 병합(충돌 표시 포함)에서 풀이 결과까지의 차이입니다. 패치를 쓰지 않고 직접 풀 때 이 내용과 같게 만들면 됩니다.

<details><summary>remerge-diff 370줄</summary>

```diff
diff --git a/Sources/HDRCore/HDRProcessor.swift b/Sources/HDRCore/HDRProcessor.swift
remerge CONFLICT (content): Merge conflict in Sources/HDRCore/HDRProcessor.swift
index 60c8549..b7f923e 100644
--- a/Sources/HDRCore/HDRProcessor.swift
+++ b/Sources/HDRCore/HDRProcessor.swift
@@ -103,13 +103,10 @@ private final class OutputTexturePool: @unchecked Sendable {
         var areaMaskTextures: (a: MTLTexture, b: MTLTexture)? = nil
         /// Ping-pong pair for the broad-surface mask (HDRWindow).
         var broadMaskTextures: (a: MTLTexture, b: MTLTexture)? = nil
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
         /// SDR luma deblock atlas and corners, sized to the input Y plane.
         var deblockTextures: DeblockTextures? = nil
-=======
         /// Highlight-recovery map and its working textures (DRAFT).
         var highlightRecoveryResources: HighlightRecoveryResources? = nil
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
     }
 
     private let device: MTLDevice
@@ -189,21 +186,13 @@ private final class OutputTexturePool: @unchecked Sendable {
         try maskTextures(for: leaseID, width: width, height: height, slot: \.broadMaskTextures)
     }
 
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     /// The lease's deblock textures for an input of this size. A new input
     /// size (1440p -> 2160p) makes new ones, so a stale atlas is never read.
     func deblockTextures(for leaseID: Int, width: Int, height: Int) throws -> DeblockTextures {
-=======
-    /// The lease's highlight-recovery textures, created on first use, with
-    /// the same lifetime rules as `areaMaskTextures`. nil when the frame is
-    /// too small or too large for the maps (the step is then skipped).
-    func highlightRecoveryResources(for leaseID: Int, width: Int, height: Int) throws -> HighlightRecoveryResources? {
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         try lock.withLock {
             guard let index = entries.firstIndex(where: { $0.id == leaseID && $0.inFlight }) else {
                 throw HDRProcessorError.outputTextureCreationFailed
             }
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
             if let textures = entries[index].deblockTextures, textures.width == width, textures.height == height {
                 return textures
             }
@@ -212,13 +201,22 @@ private final class OutputTexturePool: @unchecked Sendable {
             }
             entries[index].deblockTextures = textures
             return textures
-=======
+        }
+    }
+
+    /// The lease's highlight-recovery textures, created on first use, with
+    /// the same lifetime rules as `areaMaskTextures`. nil when the frame is
+    /// too small or too large for the maps (the step is then skipped).
+    func highlightRecoveryResources(for leaseID: Int, width: Int, height: Int) throws -> HighlightRecoveryResources? {
+        try lock.withLock {
+            guard let index = entries.firstIndex(where: { $0.id == leaseID && $0.inFlight }) else {
+                throw HDRProcessorError.outputTextureCreationFailed
+            }
             if let resources = entries[index].highlightRecoveryResources { return resources }
             guard let geometry = HighlightRecoveryGeometry(frameWidth: width, frameHeight: height) else { return nil }
             let resources = try HighlightRecoveryResources(device: device, geometry: geometry)
             entries[index].highlightRecoveryResources = resources
             return resources
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         }
     }
 
@@ -1523,7 +1521,6 @@ public final class HDRProcessor {
         let broadMask = configuration.broadSurfaceSDR > 0
             ? try outputPool.broadMaskTextures(for: lease.id, width: width, height: height)
             : nil
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
         // SDR luma deblock: 8-bit NV12 only, on the decoded frame's own grid.
         let deblock: (y: MTLTexture, textures: DeblockTextures)?
         var temporalDeblockFrame: TemporalDeblockEngine.Frame?
@@ -1542,7 +1539,7 @@ public final class HDRProcessor {
             }
         default:
             deblock = nil
-=======
+        }
         // Highlight recovery (DRAFT): the map passes need every kernel; with
         // one missing the step is skipped and the parameter is zeroed, so
         // the main kernel neither samples the placeholder nor recovers.
@@ -1561,7 +1558,6 @@ public final class HDRProcessor {
         } else {
             recovery = nil
             parameters.highlightRecovery = 0
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         }
 
         writeHDRMultiFlightDeepProgress("compute-encoder-start frame=\(progressFrame)")
@@ -1614,11 +1610,10 @@ public final class HDRProcessor {
                 encoder.dispatchThreads(maskGrid, threadsPerThreadgroup: context.threadgroupSize(for: filter))
             }
         }
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
         if let deblock {
             try DeblockLayout.encode(encoder, context: context, kernels: kernels, y: deblock.y,
                                      textures: deblock.textures, configuration: configuration)
-=======
+        }
         if let recovery {
             HighlightRecoveryEncoder.encode(
                 encoder: encoder,
@@ -1636,7 +1631,6 @@ public final class HDRProcessor {
                 encoder.setTexture(inputTextures.bgra, index: 0)
                 return 1
             }
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         }
         let mainPipeline = sampledTarget?.pipeline ?? pipeline
         let mainOutputTexture = sampledTarget?.texture ?? lease.texture
@@ -1647,7 +1641,6 @@ public final class HDRProcessor {
             encoder.setTexture(mainOutputTexture, index: 2)
             encoder.setTexture(areaMask?.b ?? context.areaPlaceholderTexture, index: 3)
             encoder.setTexture(broadMask?.b ?? context.areaPlaceholderTexture, index: 4)
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
             // Not read at strength 0 (nv12LumaSignal returns before touching them).
             // Temporal: the main kernel computes the deblocked luma from the engine's state (A, planes, S and W, held).
             encoder.setTexture(temporalDeblockFrame?.average ?? deblock?.textures.atlas ?? context.areaPlaceholderTexture, index: 5)
@@ -1656,9 +1649,8 @@ public final class HDRProcessor {
             encoder.setTexture(temporalDeblockFrame?.held ?? context.temporalPlaceholderTexture, index: 9)
             encoder.setBuffer(temporalDeblockFrame?.record ?? context.temporalPlaceholderBuffer, offset: 0, index: 4)
             encoder.setBuffer(temporalDeblockFrame?.confidence ?? context.temporalPlaceholderBuffer, offset: 0, index: 5)
-=======
-            encoder.setTexture(recovery?.resources.map ?? context.areaPlaceholderTexture, index: 5)
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+            // Highlight recovery map (DRAFT): 7, after the deblock slots 5 and 6.
+            encoder.setTexture(recovery?.resources.map ?? context.areaPlaceholderTexture, index: 7)
         } else {
             encoder.setTexture(inputTextures.bgra, index: 0)
             encoder.setTexture(mainOutputTexture, index: 1)
@@ -1970,17 +1962,13 @@ public final class HDRProcessor {
                 for: color.metadata.transferFunction.interpreted(by: configuration.sdrTransferInterpretation)).chroma,
             broadSurfaceSDR: configuration.broadSurfaceSDR,
             perceptualImpact: configuration.perceptualImpact,
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
+            highlightRecovery: configuration.highlightRecovery,
             sdrDequantizeStrength: configuration.sdrDequantizeStrength,
             sdrDeblockStrength: configuration.sdrDeblockStrength,
             sdrDeblockMaxLevel: Int32(configuration.sdrDeblockMaxLevel),
             sdrDeblockRangeCodes: configuration.sdrDeblockRangeCodes,
             sdrDeblockClampCodes: configuration.sdrDeblockClampCodes,
             sdrDeblockGate: configuration.sdrDeblockGradientGate ? 1 : 0
-=======
-            highlightRecovery: configuration.highlightRecovery,
-            sdrDequantizeStrength: configuration.sdrDequantizeStrength
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         )
         return (parameters, temporalSnapshot.sequence, shadowCoordinates.sequence)
     }
diff --git a/Sources/HDRCore/MetalContext.swift b/Sources/HDRCore/MetalContext.swift
remerge CONFLICT (content): Merge conflict in Sources/HDRCore/MetalContext.swift
index 6171f4b..2525c09 100644
--- a/Sources/HDRCore/MetalContext.swift
+++ b/Sources/HDRCore/MetalContext.swift
@@ -149,21 +149,18 @@ internal final class MetalContext {
         let nv12DenseTemporalPipeline: MTLComputePipelineState?
         let p010DenseTemporalPipeline: MTLComputePipelineState?
         let bgraDenseTemporalPipeline: MTLComputePipelineState?
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
         /// SDR luma deblock passes (`sdrDeblockStrength` > 0, NV12 only) and
         /// the luma probe used by tests and the reference check.
         let deblockCellStatsPipeline: MTLComputePipelineState?
         let deblockReducePipeline: MTLComputePipelineState?
         let deblockCornersPipeline: MTLComputePipelineState?
         let deblockProbePipeline: MTLComputePipelineState?
-=======
         /// Coverage pass of the highlight-recovery map (DRAFT). Optional so a
         /// library without it still serves playback; the setting then has no
         /// effect.
         let nv12RecoveryCoveragePipeline: MTLComputePipelineState?
         let p010RecoveryCoveragePipeline: MTLComputePipelineState?
         let bgraRecoveryCoveragePipeline: MTLComputePipelineState?
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
     }
 
     /// Index of `kYouTubeTrimConstant` in SDRToHDR.metal.
@@ -182,15 +179,12 @@ internal final class MetalContext {
     let areaTentPipeline: MTLComputePipelineState
     /// 1x1 zero mask bound when the feature is off (the kernels do not sample it).
     let areaPlaceholderTexture: MTLTexture
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     /// 1x1 r32Uint and a zero buffer bound in the temporal deblock's main-kernel slots when it is off (not read).
     let temporalPlaceholderTexture: MTLTexture
     let temporalPlaceholderBuffer: MTLBuffer
-=======
     /// The source-independent highlight-recovery passes (DRAFT); nil when the
     /// library lacks them.
     let highlightRecoveryPipelines: HighlightRecoveryPipelines?
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
 
     init(device: MTLDevice, commandQueue suppliedQueue: MTLCommandQueue? = nil) throws {
         self.device = device
@@ -245,7 +239,6 @@ internal final class MetalContext {
         var zero: Float16 = 0
         placeholderTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 2)
         self.areaPlaceholderTexture = placeholderTexture
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
         let uintPlaceholder = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: 1, height: 1, mipmapped: false)
         uintPlaceholder.usage = [.shaderRead]
         uintPlaceholder.storageMode = .shared
@@ -258,9 +251,7 @@ internal final class MetalContext {
         memset(temporalBuffer.contents(), 0, 256)
         self.temporalPlaceholderTexture = temporalTexture
         self.temporalPlaceholderBuffer = temporalBuffer
-=======
         self.highlightRecoveryPipelines = HighlightRecoveryPipelines(library: library, device: device)
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
     }
 
     /// The kernels for a frame. The build with the trim reading `table` is
@@ -352,16 +343,13 @@ internal final class MetalContext {
             nv12DenseTemporalPipeline: try? pipeline("estimateNV12TemporalLuminanceDense"),
             p010DenseTemporalPipeline: try? pipeline("estimateP010TemporalLuminanceDense"),
             bgraDenseTemporalPipeline: try? pipeline("estimateBGRATemporalLuminanceDense"),
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
             deblockCellStatsPipeline: try? pipeline("sdrDeblockCellStats"),
             deblockReducePipeline: try? pipeline("sdrDeblockReduce"),
             deblockCornersPipeline: try? pipeline("sdrDeblockCorners"),
-            deblockProbePipeline: try? pipeline("sdrDeblockLumaProbe")
-=======
+            deblockProbePipeline: try? pipeline("sdrDeblockLumaProbe"),
             nv12RecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageNV12"),
             p010RecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageP010"),
             bgraRecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageBGRA")
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         )
     }
 
diff --git a/Sources/HDRCore/Shaders/SDRToHDR.metal b/Sources/HDRCore/Shaders/SDRToHDR.metal
remerge CONFLICT (content): Merge conflict in Sources/HDRCore/Shaders/SDRToHDR.metal
index 093d26c..68041a5 100644
--- a/Sources/HDRCore/Shaders/SDRToHDR.metal
+++ b/Sources/HDRCore/Shaders/SDRToHDR.metal
@@ -3218,16 +3218,13 @@ kernel void sdrNV12ToHDR(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
     texture2d<uint, access::read> temporalSmooth [[texture(8)]],
     texture2d<uint, access::read> temporalHeld [[texture(9)]],
     device const TemporalFrame* temporalFrame [[buffer(4)]],
     device const float* temporalConfidence [[buffer(5)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -3246,7 +3243,7 @@ kernel void sdrP010ToHDR(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -3282,16 +3279,13 @@ kernel void sdrNV12ToHDRGuided(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
     texture2d<uint, access::read> temporalSmooth [[texture(8)]],
     texture2d<uint, access::read> temporalHeld [[texture(9)]],
     device const TemporalFrame* temporalFrame [[buffer(4)]],
     device const float* temporalConfidence [[buffer(5)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -3311,7 +3305,7 @@ kernel void sdrP010ToHDRGuided(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -3348,16 +3342,13 @@ kernel void sdrNV12ToHDRDebug(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
     texture2d<uint, access::read> temporalSmooth [[texture(8)]],
     texture2d<uint, access::read> temporalHeld [[texture(9)]],
     device const TemporalFrame* temporalFrame [[buffer(4)]],
     device const float* temporalConfidence [[buffer(5)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     device HDRDebugStats* stats [[buffer(1)]],
     device atomic_uint* histograms [[buffer(2)]],
@@ -3381,7 +3372,7 @@ kernel void sdrP010ToHDRDebug(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     device HDRDebugStats* stats [[buffer(1)]],
     device atomic_uint* histograms [[buffer(2)]],
@@ -3444,16 +3435,13 @@ kernel void sdrNV12ToHDRSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
     texture2d<uint, access::read> temporalSmooth [[texture(8)]],
     texture2d<uint, access::read> temporalHeld [[texture(9)]],
     device const TemporalFrame* temporalFrame [[buffer(4)]],
     device const float* temporalConfidence [[buffer(5)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -3475,7 +3463,7 @@ kernel void sdrP010ToHDRSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -3516,16 +3504,13 @@ kernel void sdrNV12ToHDRGuidedSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< ad9bbc0 (Merge remote-tracking branch 'origin/deblock-temporal-metal' into trial)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
     texture2d<uint, access::read> temporalSmooth [[texture(8)]],
     texture2d<uint, access::read> temporalHeld [[texture(9)]],
     device const TemporalFrame* temporalFrame [[buffer(4)]],
     device const float* temporalConfidence [[buffer(5)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -3548,7 +3533,7 @@ kernel void sdrP010ToHDRGuidedSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
```

</details>
