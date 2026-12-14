# 눈 판정 기록 (블라인드 A/B, 업그레이드 1번의 M2)

`scripts/blind-ab.sh`(HDRPlayer `--blind-ab`)가 남기는 판정을 저장소에 데이터로 모으는 곳이에요.
지금까지는 판정이 `.build/blind-ab/`에만 남고 공유된 적이 없어서, v10 보고서도 "Blind A/B tallies: not shared yet"으로
끝났어요. 여기 모인 기록이 "표준(v10)이 더 낫다" 같은 눈의 판단을 남기고, 원해상도 지표(`tools/artifact-metrics`)가 눈과
같은 방향인지 확인하는 기준이 돼요.

## 파일

| 파일 | 내용 |
| --- | --- |
| `clips.json` | 고정 클립 목록과 비교 쌍(제안). 세션은 이 목록에서만 고르고, Test 창은 넣지 않아요. |
| `sessions/<세션>.json` | 세션 하나: 어느 프리셋이 A/B였는지, 판정마다 시각·영상·위치·EDR 여유·고른 프리셋. `eye.py collect`가 만들어요. |
| `summary.json`, `summary.md` | 쌍별 집계: 이긴 수, 같음, 부호 검정 p, 영상별 표. `collect`나 `tally`가 다시 써요. |

## 한 세션의 순서 (Mac)

```sh
# 1. 세션 (A/B만 보이고 프리셋 이름은 숨겨져요. X 전환, 1 A가 나음, 2 B가 나음, 0 같음, Command-Q 끝)
scripts/blind-ab.sh data_video/sky-check/BN5dc3FbY3U/sdr_t600.mkv calibrated-v10-youtube calibrated-v6-youtube

# 2. 끝나면 모으기 (이미 모은 세션은 건너뜀)
python3 -I tools/artifact-metrics/eye.py collect .build/blind-ab

# 3. 커밋 (results/는 .gitignore에 있어서 -f가 필요)
git add -f results/eye && git commit -m "eye: blind A/B session"
```

- 플레이어가 강제 종료돼 assignment 파일이 없으면 `--use-seal`로 seal에서 복원해요(세션 파일에 `assignment_from: "seal"`).
- 한 세션은 한 쌍, 클립 3–5개, 10–15분 정도가 적당해요. 판정은 장면마다 1개면 충분하고, 같은 장면을 여러 번 누르면 그만큼
  가중이 커지니 피하세요.
- EDR이 꺼져 있으면 플레이어가 판정을 거부해요(A와 B가 같은 그림이 되기 때문). 로그의 `edrHeadroom`이 그 확인이에요.

## 쓰는 곳

1. **눈의 판단을 기록으로:** "v10이 v6보다 낫다"를 쌍별 승패와 p로 남겨요. 사람이 한 명이라 p < 0.05도 "이 시청자에게는
   우연이 아님"까지만 뜻해요. 보고서에 그 한계를 같이 적어요.
2. **합격 여유 정하기:** 로드맵의 "합격 여유(+2–5%)"를 시청자 판정으로 정할 때, Tune 점수 차이와 눈 판정이 갈리는 지점을 봐요.
3. **지표 검증:** 같은 클립에서 `artifact_metrics.py`의 밴딩·블록·`mc_lf` 차이가 눈 판정과 같은 방향인지 봐요. 영상별 표
   (`summary.md`)와 지표 JSON을 클립 이름으로 맞춰 보면 돼요. 방향이 자주 엇갈리는 지표는 게이트에 넣지 않아요.

## 아직 못 하는 것

- `--blind-ab`는 **프리셋 두 개**를 비교해요. 디블록 켬/끔(V-64)은 프리셋이 아니라서 지금은 블라인드로 비교할 수 없어요.
  업그레이드 문서의 R2(V-64 설정 토글)를 만들 때 디블록을 켠 프리셋 이름(예: `calibrated-v10-youtube+deblock64`)을 하나
  두면 이 흐름에 그대로 들어와요.
- 세션 파일에는 seed를 옮기지 않아요. 진행 중인 세션의 `.seal`은 여전히 열지 마세요.
