# 원해상도 결함 지표 (업그레이드 항목 1)

Tune은 약 320 px 축소본으로 점수를 매겨서 4K의 블록 경계와 밴딩이 보이지 않습니다.
이 도구는 같은 클립을 원해상도에서 재어 deblock 끔과 켬(V-64)의 차이를 숫자로 보여 줍니다.

## 재는 것

- **밴딩**: CAMBI 방식을 흉내 낸 점수(libvmaf의 CAMBI와 같은 값은 아님). 평평한 곳에서 1~4 코드 계단이 넓게 이어지는 정도. 5단계 축척, 상위 20% 평균.
- **블록 격자**: 평평한 곳에서 8 px, 32 px 경계의 계단 크기 ÷ 그 밖의 계단 크기. 1에 가까울수록 격자가 없음.
- **깜빡임**: flicker-mc 브랜치의 `flicker_mc.py` mc_lf(움직임 보정 후 저주파 깜빡임)와 기존 지표.
- **축소 보기**: 같은 밴딩 점수를 1/12 면적 평균(Tune 프록시와 비슷한 크기)에서 다시 잼.

## Mac에서 실제 클립 재기

`HDRSample --source-study`가 만든 off | 16 px | on 클립을 그대로 읽습니다.
이미 있는 클립(플레이어 기본 v6로 만든 것):

```
cd tools/artifact-metrics
python3 artifact_metrics.py ../../.build/tmp/deblock-eval/clips/sunset-off-vs-v64.mov \
  ../../data_video/sky-check/BN5dc3FbY3U/sdr_t600.mkv 1408,288,1024,576 --from 1 \
  --json ../../results/artifact-metrics/mac/sunset-v6.json
```

clouds는 `sdr_t600.mkv 2688,224,1024,576`, skyline은 `sdr_t60.mkv 2368,32,1024,576`입니다.

v10으로 만들 때는 `--preset calibrated-v10-youtube`만 더하면 됩니다. `--source-study`는 기본 YouTube 디코드(youtube-hlg-v2)를 쓰므로 v10이 그대로 적용됩니다.

```
swift run -c release HDRSample --source-study /tmp/sunset-v10.json \
  --input data_video/sky-check/BN5dc3FbY3U/sdr_t600.mkv --crop 1408,288,1024,576 \
  --from 1 --seconds 20 --on-deblock 64 --deblock-gate gradient \
  --preset calibrated-v10-youtube --clip .build/tmp/deblock-eval/clips/sunset-off-vs-v64-v10.mov
```

(인자는 HDRSample 사용법 문구와 맞췄지만, 여기서는 Swift를 빌드할 수 없어 실행해 보지는 않았습니다.)

1200프레임 클립 하나에 10~30분 걸립니다. `--banding-every 4`(기본)를 키우면 더 빨라집니다.

진짜 CAMBI와 맞춰 보려면 `vmaf --feature cambi` 또는 ffmpeg libvmaf 필터를 쓸 수 있지만, 여기서는 설치되어 있지 않아 실행해 보지 않았습니다.

## 클라우드에서 쓴 대체 클립

하늘 클립(BN5dc3FbY3U)은 저장소에 없고 내려받을 수 없어서, 저장소의
`DVB_LiveLinear_03_HEVC_UHD_SDR.mp4`(Caminandes, 8비트 HEVC UHD) 하늘 크롭 3개로 대신했습니다.
`standin_clip.py`가 엔진 없이 off와 on을 흉내 냅니다: on은 Python deblock 참조(V-64), 출력은 v5 모델로 PQ 10비트. **v10은 흉내 내지 않았습니다.**
`run_standin.sh`로 다시 만들 수 있습니다.

| 크롭 (역할) | 밴딩 원해상도 | 밴딩 축소 보기 | 8 px 격자 | mc_lf |
|---|---|---|---|---|
| cam-bluesky (sunset 대신) | 0.209 → 0.036 (−83%) | 0.0003 → 0.0001 | 4.38 → 1.34 | 0.171 → 0.190 (+11%) |
| cam-clouds (clouds 대신) | 0.216 → 0.042 (−81%) | 0 → 0 | 4.65 → 1.35 | 0.174 → 0.192 (+11%) |
| cam-palesky (skyline 대신) | 0.287 → 0.150 (−48%) | 0.095 → 0.088 (−7%) | 26.4 → 1.79 | 0.412 → 0.389 (−6%) |

결과 JSON: `results/artifact-metrics/standin/`.

읽는 법: V-64는 원해상도에서 밴딩과 블록 격자를 크게 줄이지만, 축소 보기에서는 거의 안 보입니다. Tune 점수가 −4.1e-6만 움직인 이유와 맞습니다.
mc_lf가 페이드 인 크롭 두 곳에서 11% 늘었습니다. 실제 클립에서도 늘어나는지 Mac에서 확인이 필요합니다(이전 COMPARE.md의 sunset, clouds 기존 지표 +5.7%, +6.4%와 같은 방향).

## 한계

- 밴딩 점수는 균일한 1코드 디더(0/1 무작위)를 밴드의 약 70%로 봅니다. 가우스 잡음(0.5코드)은 잘 걸러냅니다.
- 대체 클립은 8비트 SDR 소스이고 출력 모델이 v5라서, 절대값은 실제 앱 출력과 다릅니다. 비율만 보세요.

테스트: `python3 test_artifact_metrics.py` (13개).
블라인드 A/B 기록은 `results/eye/README.md`를 보세요.
