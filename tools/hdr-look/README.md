# v10을 "더 HDR답게": 화면 여유(headroom) 맞춤 연구

브랜치 `upgrade-hdr-look`. 클라우드에서 Python으로만 한 연구입니다. 앱 코드와 프리셋 값은 바꾸지 않았고, 바꿀 곳은 아래 "맥에서 할 일"에 제안으로만 적었습니다.

## 한 줄 결론

맥북 에어처럼 화면 여유가 2배 안팎인 화면에서는 v10이 **밝아진 SDR**처럼 보입니다. 엔진이 1000니트급(SDR 흰색의 약 5.4배) 화면을 기준으로 만든 출력을 플레이어가 2배 안에 욱여넣으면서, 중간톤은 그대로 1.1 stop 밝게 두고 그 위를 모두 눌러 버리기 때문입니다. 화면 여유에 맞춰 **그림 전체를 먼저 낮춘 뒤** 어깨 곡선을 적용하는 방식("fit")이 하이라이트 폭을 거의 무제한 화면 수준으로 되살렸고, 띠무늬, 깜빡임, 피부색에서 나빠진 점은 측정되지 않았습니다.

## 무엇을 쟀나

- `v10_model.py`: calibrated-v10-youtube 화소 경로(youtube-hlg-v2 디코드, 17³ LUT, ICtCp 색 보정, P3 제한)와 플레이어의 `mapEDRLuminance`/`mapDirectEDR`를 numpy로 옮긴 것. 검증: 흰색 5.17배(보고서와 같음), 최대 채널 5.3775(Swift 테스트 5.3774714와 같음).
- `looks.py`: 후보들.
- `study.py`: 측정과 그림. `python3 -I tools/hdr-look/study.py` (약 11분, numpy와 PIL만 필요). 띠무늬 점수는 `upgrade-metrics` 브랜치의 `artifact_metrics.banding_score`를 git에서 바로 읽어 씁니다(복사하지 않음).
- `test_hdr_look.py`: 포팅 검증과 후보의 기본 성질 7개.
- 결과: `results/hdr-look/study.json`, 그림 PNG들.

자료: 저장소의 Caminandes SDR(15장, 4초 간격), 합성 테스트 카드, 장면 전환 2곳(11.2초 컷, 22.8~23.8초 페이드) 각 100프레임, 4K 원본 하늘 두 곳(1024×576). Caminandes는 동결 후보라서 그림으로만 썼고, 어떤 값도 여기에 맞추지 않았으며 HLG 버전은 열지 않았습니다. 후보 값(지수 0.75, 0.5)은 원리로 정한 것입니다.

단위: 화면 밝기, SDR 흰색 = 1. H = 그 순간 화면이 낼 수 있는 배수(맥북 에어는 약 2, 밝게 쓰면 더 낮음).

## 원인 (H = 2, 15장 평균)

| | 중간톤(SDR 대비) | 하이라이트 폭 p99.5/p50 | 밝은 곳 결 대비 SDR |
|---|---|---|---|
| SDR 플레이어 | 0 | 1.11 stop | 1.00 |
| v10 지금 | +1.15 stop | 1.07 stop | 1.04 |
| v10, 화면 제한 없음 | +1.20 stop | 1.46 stop | 1.40 |

중간톤은 무제한 화면과 거의 같은데 위쪽 폭은 SDR보다도 좁습니다. 회색 단계로 보면 흰색과 중간 회색의 차이가 SDR 2.7 stop, v10 지금 2.5 stop, 제한 없는 v10 3.9 stop입니다. "밝지만 HDR 같지 않은" 느낌이 숫자로 그대로 나옵니다. 테스트 카드에서도 작은 전구가 넓은 흰 벽보다 0.06 stop밖에 밝지 않아 구분이 안 됩니다.

## 후보와 결과 (H = 2)

| 후보 | 하는 일 | 중간톤 | 폭 | 결 | 전구/벽 |
|---|---|---|---|---|---|
| v10 지금 | 그대로 | +1.15 | 1.07 | 1.04 | 0.06 |
| **fit 0.5** | 전체 ×(H/P)^0.5, 그 뒤 어깨 | +0.49 | 1.38 | 1.37 | 0.13 |
| **fit 0.75** | 전체 ×(H/P)^0.75 | +0.13 | 1.45 | 1.40 | 0.21 |
| fit full | 전체 ×H/P (어깨 없음) | −0.22 | 1.46 | 1.40 | 0.35 |
| fit + detail | fit 0.75에 국소 대비 복원 | fit 0.75와 같음 | | | |
| fit per scene | 프레임마다 자기 밝은 끝에 맞춤 | +1.04 | 1.15 | 1.14 | |
| punch | 엔진의 작은 밝은 영역 강조(impact) | v10과 같음 | | | |
| punch+hold, fit | impact + 넓은 밝은 영역 억제 | +0.02 | 0.97 | 0.82 | 1.13 |

P = 5.38(v10 표시 최고점). H = 2에서 fit 0.75의 배율은 0.48, fit 0.5는 0.61입니다.

읽는 법:
- **fit 0.75**: 중간톤을 SDR 수준으로 되돌리고 남는 화면 여유를 하이라이트에 줍니다. 폭과 결이 무제한 화면 값(1.46, 1.40)에 거의 닿습니다. 대신 지금보다 전체가 약 1 stop 어둡게 느껴집니다.
- **fit 0.5**: 중간에서 타협. 중간톤은 SDR보다 0.5 stop 밝게 두고 폭은 1.38. 지금 화면에 익숙한 눈에는 이쪽이 덜 어색할 수 있습니다.
- fit + detail: 전체를 똑같이 낮추면 국소 대비가 이미 보존되어 더할 것이 없었습니다. 추천하지 않습니다.
- fit per scene: 이 영상은 눈 장면이 많아 프레임마다 밝은 끝이 높아서 효과가 작았습니다.
- punch: 이 영상은 밝은 곳이 넓어서 엔진이 강조를 스스로 꺼 버려 변화가 없습니다.
- punch+hold: 테스트 카드처럼 작은 빛이 있는 장면에서는 전구가 벽보다 1.1 stop 밝아져 가장 "HDR스러운" 차이를 만들지만, 눈밭 같은 넓은 밝은 장면은 결이 0.82로 납작해집니다. 따로 쓰기보다 나중에 장면 종류별로 볼 후보입니다.

다른 화면 여유에서 (중간톤 / 폭):
- H 1.5: 지금 +1.11 / 0.89, fit 0.5 +0.28 / 1.39, fit 0.75 −0.18 / 1.45
- H 3: 지금 +1.18 / 1.27, fit 0.5 +0.78 / 1.39, fit 0.75 +0.57 / 1.44
- H 5 이상은 모든 후보가 지금과 거의 같습니다(맞출 필요가 없어짐).

## 부작용 점검 (H = 2)

- 띠무늬(CAMBI식 점수, 10비트 PQ): 어두운 파란 하늘 SDR 0.31, 지금 0.35, fit 0.75 0.32. 구름 하늘 SDR 0.099, 지금 0.093, fit 0.099. 나빠지지 않았습니다. punch+hold만 구름에서 0.11로 조금 높습니다.
- 깜빡임(16×9 칸의 프레임 간 밝기 변화, SDR 대비): 컷 구간 지금 0.95, fit 0.75 1.01, fit per scene 1.04. 페이드 구간 모두 0.92~0.93. fit은 화면 여유가 바뀔 때만 배율이 바뀌므로 영상 때문에 깜빡이지 않습니다. 단 실제 앱에서 밝기 조절로 H가 움직일 때는 배율도 움직이므로, 이미 있는 headroom smoother를 거친 값을 써야 합니다.
- 피부(카드의 피부 패치 4개): 색상각 변화 0.3도 이하. 밝기는 SDR 대비 지금 +1.1~+1.3 stop, fit 0.75 +0.0~+0.5 stop으로 더 자연스러운 쪽입니다.
- 넘침: 모든 후보가 화면 한계를 넘지 않습니다. fit 0.75에서 SDR 흰색을 넘는 화소는 2%(지금 47%).

## 그림 (results/hdr-look)

SDR 화면에서 보도록 각 그림은 화면 최고점(H)을 흰색으로 놓고 줄였습니다. 그래서 비율은 실제와 같지만 절대 밝기는 실제 HDR 화면과 다릅니다. 최종 판단은 맥에서 눈으로 해야 합니다.
- `preview_H2.png`, `preview_H1.5.png`, `preview_H3.png`: SDR | v10 지금 | fit 0.5 | fit 0.75 | fit+detail | punch+hold fit
- `falsecolour_*.png` + `falsecolour_legend.png`: SDR 흰색 기준 stop별 색칠(노랑 0~0.5, 주황 0.5~1, 빨강 1~1.5)
- `card_H2.png`: 테스트 카드
- `curves.png`: 회색 단계별 화면 밝기, `histogram_H2.png`: 화면 밝기 분포

## 맥에서 할 일 (제안)

1. **배율 하나 추가**: 플레이어가 `masteringHeadroom`과 `displayHeadroom`을 넘기는 곳(`Sources/HDRWindow/OverlayRenderer.swift` 580행 근처, 그리고 `PlaybackController`의 같은 경로)에서
   `k = H < P ? pow(H / P, s) : 1` (H = smoother를 거친 headroom, P = `mastering`, s = 0.5 또는 0.75)를 계산하고, `Presentation.metal`의 `mapDirectEDR`에 넘기는 입력 빛에 k를 곱하고 `masteringHeadroom`도 `P × k`로 넘깁니다. 셰이더에는 `sourceGain` 값 하나만 늘면 됩니다. 엔진(SDRToHDR.metal)과 v10 프리셋 값은 그대로입니다.
2. **설정**: `HDRConfiguration`에 `headroomFitStrength`(0 = 지금과 같음, 0.5, 0.75)를 두고 기본값은 0으로 시작하면 기존 테스트가 그대로 통과합니다.
3. **실제 화면 확인**: 맥북 에어에서 밝기를 평소대로 두고 `DisplayCapabilities`가 읽는 현재 headroom 값을 기록하세요(이 연구는 2를 가정했습니다). 그다음 같은 장면을 s = 0, 0.5, 0.75로 번갈아 보며 고르면 됩니다. 순서를 섞어서 어떤 값인지 모르는 상태로 보면 더 정확합니다.
4. **확인할 숫자**: Swift 쪽 결과가 이 연구와 같은지 보려면 회색 단계(코드 0.5, 0.95)를 H = 2로 렌더해 `curves.png`의 값과 비교하면 됩니다(H = 2, 0.5 코드 / 0.95 코드: SDR 0.19 / 0.88, 지금 0.43 / 1.84, fit 0.5 0.26 / 1.67, fit 0.75 0.21 / 1.50).

이 연구에서 하지 못한 것: 실제 화면에서의 눈 판단, Metal 코드의 정밀도 차이, 다른 영상(특히 작은 빛이 많은 밤 장면).

## 맥에서 한 번에 돌리기: `mac/run-mac.sh`

sdr2hdr 체크아웃 폴더에서 터미널에 붙여 넣으세요. 처음에는 짧은 판(`QUICK=1`)을 권합니다.

```sh
git fetch origin +refs/heads/upgrade-hdr-look:refs/remotes/origin/upgrade-hdr-look
git show origin/upgrade-hdr-look:tools/hdr-look/mac/run-mac.sh > /tmp/sdr2hdr-run-mac.sh && ROUND=fit QUICK=1 bash /tmp/sdr2hdr-run-mac.sh
```

하는 일(순서대로, `STEPS`로 고를 수 있음):

1. `check`: git, swift, python3(numpy, Pillow), ffmpeg가 있는지 봅니다. 없으면 설치 방법만 알려 주고 멈춥니다(설치하지 않음).
2. `setup`: upgrade-hdr-look과 upgrade-metrics를 받아 오고, `.build/mac-run/<시각>/worktree`에 **새 로컬 브랜치**(`mac-run/<ROUND>-<시각>`)로 작업 폴더를 만든 뒤 패치(`ROUND=fit`이면 `headroom-fit.patch`, 기본은 `highlights.patch`)를 적용합니다. 지금 체크아웃, main, integration은 그대로이고 push는 없습니다.
3. `build`, `test`: HDRSample과 HDRPlayer 릴리스 빌드, Swift 테스트 전체(`TEST_FILTER`로 줄일 수 있음), Python 테스트.
4. `headroom`: 플레이어 창이 15초 열렸다 닫히며 이 화면의 지금 EDR 여유(H)를 읽습니다. 평소 보는 밝기로 두세요.
5. `look`: Caminandes 세 곳(눈밭, 제목 하늘, 어두운 하늘)을 실제 엔진으로 v10 렌더하고, Python 모델과 얼마나 같은지, 그리고 fit 0 / 0.5 / 0.75에서의 숫자와 미리보기 그림을 만듭니다.
6. `metrics`, `flicker`: `data_video/sky-check/BN5dc3FbY3U`의 하늘 클립이 있으면 v10으로 off | V-64 클립을 만들고 upgrade-metrics의 지표와 flicker_mc를 잽니다. 예전 v6 클립(`.build/tmp/deblock-eval/clips`)이 있으면 그것도 잽니다. 없으면 건너뜁니다.
7. `view`: fit 0 / 0.5 / 0.75를 섞은 순서로 번호만 붙여 각각 40초씩 보여 주고, 하나 끝날 때마다 1~5점을 입력받습니다. 어느 번호가 어느 값인지는 끝난 뒤 요약에 나옵니다.

결과는 모두 `.build/mac-run/<시각>/`에 모이고, 요약은 `SUMMARY.md`입니다. 스크립트는 아무것도 지우지 않습니다. 다 본 뒤 작업 폴더를 치우는 명령은 요약 맨 끝에 있습니다.

바꿀 수 있는 값(명령 앞에 붙임): `QUICK=1`, `STEPS="..."`, `HEADROOM=2.0`(측정 대신 고정), `FIT_STRENGTHS="0 0.5 0.75"`, `VIEW_VIDEO=/path/to/clip.mp4`(눈으로 볼 영상), `VIEW_SECONDS=40`, `SKY_DIR=...`, `OLD_CLIPS=...`, `CLIP_SECONDS`, `METRIC_FRAMES`.

플레이어에서 따로 보려면 빌드된 작업 폴더에서: `SDR2HDR_HEADROOM_FIT=0.75 .build/release/HDRPlayer 영상.mp4 --preset calibrated-v10-youtube` (0이나 변수 없음 = 지금과 같음).

클라우드에서는 Swift를 빌드할 수 없어 패치는 컴파일해 보지 못했습니다. 스크립트 흐름은 가짜 swift로 끝까지 돌려 확인했습니다. 빌드가 실패하면 스크립트가 멈추고 로그 위치를 알려 줍니다.

## 2차: 중간톤은 그대로, 하이라이트만 키우기 (`highlights.py`, `highlights.patch`)

맥 블라인드 점수(지금 v10 4점, fit 0.5 3점, fit 0.75 2점)로 화면 전체를 낮추는 방향은 버렸습니다. 이번 후보들은 v10의 중간톤을 그대로 두고, 주변보다 밝은 곳과 밝은 영역 안의 질감만 화면 여유(H)까지 씁니다. 모두 표시 단계(Presentation.metal)에서만 동작하고, 변수(`SDR2HDR_HIGHLIGHTS`)가 없거나 `off`이면 지금과 같습니다.

- `pop`: 주변보다 확실히 밝고 충분히 밝은 점(조명, 반사, 빛나는 가장자리)에 최대 1스톱을 더 준 뒤 기존 어깨 곡선을 지납니다.
- `detail`: 밝은 영역(주변 평균 0.7 이상) 안에서는 어깨 곡선을 주변 평균에만 걸고 세부 대비를 되돌려, 눈밭과 구름 질감이 덜 납작해집니다.
- `pop+detail`: 둘 다.
- `shoulder3`: 어깨 곡선이 v10 최고값 5.38 대신 3.0까지만 화면에 맞춥니다(그 위는 잘림).

클라우드 결과 (Caminandes 15장, H = 2):

| 후보 | 중간값 변화(스톱) | 중간톤 픽셀 중 바뀐 비율 | 밝기 폭 p99.5/p50 (스톱) | 밝은 곳 질감 (SDR 대비) |
|---|---|---|---|---|
| v10 지금 | 0 | 0 | 1.07 | 1.04 |
| pop | +0.02 | 1.1% | 1.26 | 1.15 |
| detail | 0.00 | 0.7% | 1.28 | 1.33 |
| pop+detail | +0.02 | 1.8% | 1.33 | 1.44 |
| shoulder3 | +0.02 | 0 | 1.16 | 1.13 |

SDR의 밝기 폭은 1.11이라, 지금 v10은 밝은 쪽이 SDR보다 오히려 좁습니다. 어두운 하늘 크롭은 하이라이트가 없는 매끈한 하늘이라 어느 후보도 바꾸지 않습니다. 프레임 사이 변화는 v10 대비 1~3% 늘어납니다. 그림: `results/hdr-look/highlights_preview_H2.png`, `highlights_crops_H2.png`.

맥에서 비교하기 (기본 `ROUND=highlights`: check, setup, build, test, headroom, view):

```sh
cd /Volumes/game/sdr2hdr
git fetch origin +refs/heads/upgrade-hdr-look:refs/remotes/origin/upgrade-hdr-look
git show origin/upgrade-hdr-look:tools/hdr-look/mac/run-mac.sh > /tmp/sdr2hdr-run-mac.sh && bash /tmp/sdr2hdr-run-mac.sh
```

view 단계는 `VIEW_LOOKS="off pop detail pop+detail shoulder3"`를 섞은 순서로 40초씩 보여 주고 1~5점을 받습니다. 요약에는 각 번호가 실제로 어떤 모양으로 재생됐는지(플레이어 로그의 `highlights mode=... base=yes`)도 적힙니다. 1차(fit)를 다시 돌리려면 `ROUND=fit`.

클라우드에서는 Swift와 Metal을 빌드할 수 없어 `highlights.patch`는 컴파일해 보지 못했습니다. Python 모델(`highlights.py`)과 같은 식으로 옮겼고, 맥의 `test` 단계에서 `HighlightLookTests`(회색은 그대로, 작은 밝은 점만 밝아짐)가 확인합니다.
