# 합치기 단계별 회귀 검사 (merge-step-check)

`docs/MERGE_PLAN.md`의 단계마다 Mac에서 한 번 돌리는 스크립트입니다. 한 번 실행으로 아래를 하고 한 줄로 요약합니다.

| 검사 | 무엇을 | 실패로 보는 것 |
|---|---|---|
| 빌드 | `swift build -c release` (`--skip-build`로 건너뜀) | 빌드 실패. 경고 수는 기준 대비 증감만 표시 |
| 가드 | `Tests/verify_no_frozen_access.py --scope …`와 `_test.py` (계획서 4장 공통 항목) | 둘 중 하나라도 실패 |
| 기능 스위치 | `HDRConfiguration.swift`의 기본값: `sdrDequantizeStrength` 0, `sceneStatisticsGridWidth` 16, `sdrDeblockStrength` 0, `highlightRecovery` 0. 트리에 있는 것만 봄. HDRCore·HDRPlayer·HDRCalibration 소스가 이 값들에 다른 숫자를 넣는 곳이 있는지도 봄 | 기본값이 바뀌었거나 프리셋 등이 켬 |
| 프레임 | 입력 × 시각 × 프리셋마다 `HDRSample --area-sheet`(16비트 P3 PNG, off \| on \| reduction)의 SHA-256 | 기준과 해시가 다름. 기록할 때 두 번 렌더해서 해시가 다르면 "불안정" |
| 여러 프레임 | `HDRSample --source-study … --dump-dir`가 있는 트리(6단계부터)에서 입력마다 크롭 영역의 프레임별 PQ luma(`off-NNNN.f32`)와 원본 luma 해시 | 기준에 있었는데 다름 |
| Tune 점수 | `HDRCalibrate preset-study <인자> --output-dir …`의 모든 JSON/JSONL을 `generatedAt`·`sourceHash`·`gitCommit`·`gitTree`를 지우고 출력 경로를 `OUT`으로 바꾼 뒤 비교 | 한 비트라도 다름 (`tune-diff.txt`에 처음 달라진 값) |
| 병렬 채점 | `ScoringParallelism.swift`가 있는 트리(4단계부터)에서 같은 Tune을 `SDR2HDR_SCORING_PARALLEL=0`으로 한 번 더 | 기본(스레드 4)과 다름 |

새 기능은 모두 기본이 꺼짐이라서 "꺼졌을 때 출력이 그대로인지"는 위의 프레임·여러 프레임·Tune 비교 자체입니다.
스위치 검사는 그 전제(기본값이 꺼짐이고 아무 프리셋도 켜지 않음)를 소스에서 확인합니다.

## 왜 이 명령들인가 (코드에서 확인한 것)

- 처리된 HDR 버퍼를 그대로 파일로 쓰는 CLI는 없습니다. `HDRSample --input`만 주면 프레임을 처리하고 아무것도 쓰지 않습니다.
  가장 가까운 것이 `--area-sheet`(플레이어와 같은 설정으로 한 프레임, 2.0x 화면 기준으로 매핑한 PNG)와
  `deblock-integrate`에서 생긴 `--source-study --dump-dir`(크롭 영역의 프레임별 PQ luma, Float32)입니다.
  PNG는 16비트로 양자화되므로 그보다 작은 차이는 숨을 수 있고, 덤프는 luma와 크롭만 봅니다. Tune 비교가 나머지를 메웁니다.
- `--area-sheet`의 두 패널은 area-aware highlights off와 on이라서 두 경로를 함께 봅니다.
- Tune은 `HDRCalibrate preset-study`입니다(`scripts/scoring-parallel-check.sh`와 같은 명령). `--seed`는 없고, 같은 매니페스트와
  인자면 같은 결과가 나와야 합니다. 이 리포트들의 변하는 필드는 `generatedAt`뿐이었지만 계획서의 jq처럼 네 필드를 다 지웁니다.
- 디블로킹 강도나 하이라이트 복원을 켜는 CLI 경로는 연구용(`--on-deblock`, `HDRBenchmark --highlight-recovery`)뿐이라
  "켜진 출력"은 이 스크립트가 보지 않습니다. 켠 상태 점검은 계획서 6·7단계 목록 그대로입니다.

## 지키는 것

- `--phase`는 `search`, `check`, `dark-gate`, `window-offsets`만 받습니다. `test`, `--resume-sealed`, `--resume`, `--output-dir`는 거부합니다.
- 입력 영상과 매니페스트 경로에 frozen, virgin, holdout, sealed, test-opened가 들어 있으면 거부합니다
  (`data_video/virgin_candidates/…`도 거부됩니다). `data_video`를 훑지 않습니다.
- `--out` 폴더가 이미 있으면 거부합니다. 저장소 안에서는 `.build/tmp`, `.build/clang-module-cache`, `.build/proxy-cache`만 씁니다
  (`HDR_PROXY_CACHE_DIR`를 주면 그걸 씁니다).

## 쓰는 법

스크립트는 `regression-harness` 브랜치의 별도 워크트리에 두고 같은 사본으로 모든 단계를 봅니다.
합치는 쪽 체크아웃에는 이 스크립트가 없어도 됩니다(`--repo`를 안 주면 현재 폴더의 git 최상위를 검사합니다).

```
cd ~/sdr2hdr
git fetch origin
git worktree add ../sdr2hdr-harness origin/regression-harness
H=../sdr2hdr-harness/scripts/merge-step-check.sh

git switch -c integration origin/calibration-scoring-speedups
$H record --out ~/merge-checks/0-base --step 0-base \
  --input ~/clips/clip-a.mp4 --input ~/clips/clip-b.mp4 --at 2 --at 8 \
  --preset calibrated-v6-youtube --preset calibrated-v10-youtube \
  -- --manifest data_video/youtube-4k-v10/manifest.json --phase dark-gate --anchor calibrated-v6-youtube

git merge --no-ff origin/av1-main10-notes        # 1: 문서뿐, 검사 생략
git merge --no-ff origin/highlight-recovery      # 2: Python 도구뿐, 검사 생략
git merge --no-ff origin/refactor-structure
$H compare --baseline ~/merge-checks/0-base --out ~/merge-checks/3 --step 3
git merge --no-ff origin/scoring-parallel
$H compare --baseline ~/merge-checks/3 --out ~/merge-checks/4 --step 4
git merge --no-ff origin/refactor-shader-lut
$H compare --baseline ~/merge-checks/4 --out ~/merge-checks/5 --step 5
git merge --no-ff origin/deblock-integrate
$H compare --baseline ~/merge-checks/5 --out ~/merge-checks/6 --step 6
git merge --no-ff origin/highlight-recovery-metal   # 충돌은 MERGE_PLAN.md 4장 끝 규칙대로
$H compare --baseline ~/merge-checks/6 --out ~/merge-checks/7 --step 7
git merge --no-ff origin/deblock-temporal         # 8: Python 도구뿐, 검사 생략
```

- `compare`의 출력 폴더는 그 자체로 다음 단계의 기준입니다. 입력, 시각, 프리셋, 크롭, Tune 인자는 기준 폴더의 `config.sh`에서
  그대로 가져오므로 `compare`에는 다시 주지 않습니다(주면 거부).
- 상대 경로 매니페스트는 검사하는 저장소 기준입니다. 입력 영상은 절대 경로로 저장됩니다.
- `--` 뒤 Tune 인자가 없으면 Tune과 병렬 비교를 건너뜁니다. 위 예시 인자는 `scripts/scoring-parallel-check.sh` 머리말의 예시와 같습니다.
  평소 쓰는 Tune 명령의 `preset-study` 인자를 그대로 넣으면 됩니다(`--output-dir` 빼고).
- 6단계에서 처음 생기는 여러 프레임 덤프는 "new: the baseline has none"으로 기록만 되고, 7단계부터 비교됩니다.
  크롭 기본값은 `0,0,256,256`, 1초, 8프레임(`--study-crop`, `--study-seconds`, `--study-frames`). x, y는 32의 배수여야 합니다.
  ffmpeg가 PATH에 있어야 합니다.
- `--swift-test`를 주면 `swift test` 전체도 돌립니다. 단계별 `--filter` 테스트와 `xcrun metal -E -P` 비교는 계획서 4장 목록대로 따로 합니다.
- 빌드를 이미 했으면 `--skip-build`(바이너리는 `.build/release`, 다른 곳이면 `--bin DIR`).

## 결과 읽기

마지막 줄 하나가 요약이고 `OUT/summary.txt`에도 남습니다. 종료 코드는 PASS 0, FAIL 1, 거부·인자 오류 2입니다.

```
[merge-step-check] step=4 commit=1a2b3c4 PASS | build ok, warnings 12 (0) | guard ok | flags off: ok 2 | frames 8/8 | tune 6/6 same (412s) | parallel = serial (1290s serial)
```

FAIL이면 아래 줄에 이유가 붙습니다. 볼 파일:

- `frames-compare.txt`, `study-compare.txt`: 달라진 파일 이름. PNG는 `frames/`, 기준 것은 기준 폴더 `frames/`에 있어 나란히 열어 볼 수 있습니다.
- `frames-unstable.txt`: 같은 빌드로 두 번 렌더했는데 해시가 다른 입력. 그 입력은 해시로 비교할 수 없으니 다른 클립이나 시각으로 바꿔 기준을 다시 찍으세요.
- `tune-diff.txt`: 달라진 리포트마다 처음 몇 군데의 JSON 경로와 값(기준 → 이번).
- `parallel-compare.txt`: 병렬과 직렬이 다른 파일.
- `build.log`, `test.log`, `guard.log`, `defaults.txt`, `tune/run.log`.

## 이 브랜치에서 확인한 것 (Linux, Swift 없음)

- `bash -n` 통과. shellcheck는 이 환경에 설치하지 못해 돌리지 못했습니다. macOS 기본 bash 3.2에서 안 되는 문법
  (연관 배열, `${x,,}`, `mapfile`, 빈 배열 그대로 펼치기)은 쓰지 않았지만 실제 3.2에서는 돌려 보지 못했습니다.
- `HDRSample`·`HDRCalibrate` 자리에 인자대로 정해진 바이트를 쓰는 가짜 실행 파일을 두고 기록 → 비교(같음),
  출력·점수 변경(FAIL과 `tune-diff.txt`), 병렬≠직렬, 불안정 렌더, 3→6단계 사이 덤프 새로 생김, 거부 경우 7개를 확인했습니다.
- 스위치 검사를 `merge-plan`, `scoring-parallel`, `refactor-shader-lut`, `deblock-integrate`, `highlight-recovery-metal` 트리에 돌려 모두 통과.
- `python3 -I scripts/test_merge_step_check.py` 12개 통과. `verify_no_frozen_access.py --target`으로 새 파일 세 개 PASS.
- 실제 Swift 빌드, GPU 렌더, preset-study는 Mac에서 처음 돌아갑니다. 첫 `record`에서 두 번 렌더한 해시가 같은지(불안정 없음)부터 보세요.
