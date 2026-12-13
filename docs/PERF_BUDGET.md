# 4K 60fps GPU 예산 (perf-budget)

디블로킹(움직임 보정 포함한 시간 방향)과 하이라이트 복원을 **둘 다 켰을 때** M2 Mac의 HDRPlayer가 4K 60fps를
지킬 수 있는지 코드만 읽고 따진 문서입니다. Linux에서 썼고 **GPU에서 잰 값은 아래 "측정" 표시가 붙은 것뿐**입니다.
나머지 숫자는 모두 **추정**이며, 계산은 `docs/perf-budget/estimate.py`로 다시 돌릴 수 있습니다.
Swift/Metal 코드는 바꾸지 않았습니다.

읽은 코드(브랜치 끝 커밋):

| 브랜치 | 커밋 | 본 것 |
|---|---|---|
| merge-plan | 81ab2a0 | 지금 재생 경로(`HDRProcessor.swift`, `MetalContext.swift`, `HDRPlayer/*`) |
| deblock-integrate | 37862fa | 공간 디블록(`SDRDeblock.swift`, `sdrDeblock*` 커널) |
| deblock-temporal-metal | d671413 | 시간+움직임 디블록 Metal 포트(`SDRTemporalDeblock.swift`, `sdrTemporal*` 커널) |
| highlight-recovery-metal | aa4a996 | 하이라이트 복원(`HighlightRecoveryEncoder.swift`, `highlightRecovery*` 커널) |
| deblock-motion / deblock-temporal | 5adfa05 / 96c83e4 | Python 쪽 메모리·대역 추정(비교용) |

## 1. 결론

- **지금 코드 그대로 둘 다 켜면 4K 60fps는 어렵습니다(추정).** NV12 4K에서 프레임당 DRAM 트래픽이
  약 1.3–2.2 GB, 60fps로 **80–130 GB/s**입니다. M2의 공칭 대역 약 100 GB/s(CPU, 미디어 엔진, WindowServer와 나눠 씀)를
  넘거나 거의 다 씁니다. 대역만으로 계산한 GPU 시간도 20–33 ms로 16.7 ms를 넘습니다.
- **가장 큰 위험 세 가지**
  1. **시간 디블록이 메인 스레드를 세 번 멈춥니다(코드 확인).** `TemporalDeblockEngine.process`가 커맨드 버퍼 3개를
     **같은 큐**에 넣고 `waitUntilCompleted()`를 세 번 부르며, 그 사이에 CPU가 움직임 탐색과 셀 상태 갱신을 합니다.
     `render()`는 `CAMetalDisplayLink` 콜백(메인 런루프)에서 불리므로, 이 대기에는 앞 프레임의 남은 GPU 일까지 들어갑니다.
     CPU와 GPU가 매 프레임 직렬이 되어, GPU 합계가 16.7 ms 안이어도 프레임을 놓칠 수 있습니다.
  2. **시간 디블록의 상태가 전부 r32Float입니다(코드 확인).** 메모리 약 **320 MB**, 트래픽 프레임당 약 **0.78–0.85 GB**
     (60fps로 47–51 GB/s, 추정). Python 설계 추정(+42 MB, 프레임당 약 85 MB)의 약 8–10배입니다.
     `TEMPORAL_METAL.md`가 밝힌 대로 "참조와 똑같이" 맞추려고 고른 형식이라 줄일 여지가 큽니다.
  3. **하이라이트 복원의 점프 플러딩과 32비트 텍스처(코드 확인).** 1/4 맵(960×540)인데도 디스패치가 **66개**,
     점프 플러딩 11번이 `rgba32Sint` 씨앗을 9곳씩 읽어 프레임당 **0.18–0.91 GB**(추정, 캐시 적중에 따라 크게 달라짐)입니다.
     작업 텍스처가 출력 풀 슬롯마다 따로 있어 메모리가 **97.5 MB × 3 = 약 290 MB**입니다
     (설계 문서의 "약 90 MB"는 슬롯 하나 값).
- **줄일 방법을 다 쓰면 들어갈 것으로 봅니다(추정).** 아래 4장의 제안을 모두 적용하면 프레임당 약 0.52–0.61 GB
  (31–37 GB/s), 대역으로 본 GPU 시간 8–9.4 ms, 추가 메모리 약 160 MB입니다. 단, 시간 디블록의 r16 전환과
  CPU 동기화 제거는 참조와 결과가 달라지므로 화질 지표를 다시 재야 합니다.
- **P010(10비트)은 사정이 낫습니다.** 시간·공간 디블록이 NV12 전용이라(코드: `default: deblock = nil`) 복원만 더해집니다.
  지금 코드로 33–79 GB/s(추정), 제안 적용 후 16–18 GB/s.
- **공간 디블록(V-64, deblock-integrate)만이면 부담이 작습니다.** 프레임당 약 20–37 MB, 디스패치 9개,
  메모리 15 MB(추정). 메인 커널의 픽셀당 연산 증가는 숫자로 못 냈고 Mac에서 재야 합니다.

## 2. 지금 재생 경로의 패스 (merge-plan 81ab2a0, 코드 확인)

디스플레이 링크 콜백 한 번에 커맨드 버퍼 하나를 만들고, 새 프레임이 있으면 처리 후 화면에 그립니다
(`PlaybackController.render`). 처리는 컴퓨트 인코더 하나 안에서 순서대로 디스패치합니다(`HDRProcessor.process`).
기본 프리셋은 `calibrated-v6-youtube`(`PlayerOptions.defaultPreset`)이고, 이 프리셋은 영역 마스크·게인 가이던스를 켜지 않습니다.

| 순서 | 패스 | NV12 (8비트) | P010 (10비트) | 언제 |
|---|---|---|---|---|
| 1 | 밝은 영역 마스크: coverage → mean → max → tent (×4 디스패치, 68행 이하 작은 텍스처) | `nv12AreaCoverage` | `p010AreaCoverage` | `highlightAreaAwareness`나 `perceptualImpact` > 0 |
| 2 | 넓은 면 마스크: 같은 4단계 | `nv12BroadCoverage` | `p010BroadCoverage` | `broadSurfaceSDR` > 0 |
| 3 | **메인 변환** (Y·UV 읽기 → rgba16Float 4K 쓰기) | `sdrNV12ToHDR` 계열 | `sdrP010ToHDR` 계열 | 매 처리 프레임 |
| 4 | 장면 휘도 추정 16×9 (조밀 격자면 `…Dense`) | `estimateNV12TemporalLuminance` | `estimateP010TemporalLuminance` | 자동 추정이 켜졌을 때 |
| 5 | MetalFX 공간 업스케일 | 같음 | 같음 | `--upscale auto`이고 화면이 소스보다 5% 넘게 클 때만(4K 소스는 보통 안 함) |
| 6 | **화면 출력** 렌더 패스 (rgba16Float 소스 샘플 → rgba16Float drawable, EDR) | 같음 | 같음 | **디스플레이 콜백마다**(새 프레임이 없어도) |

- 비교 모드(`controlledAB`, `controlledV6`)는 프로세서 두 개를 돌려 3·4번이 두 번 들어갑니다.
- 출력 풀은 크기마다 rgba16Float 4K 텍스처 3장(199 MB). 마스크·디블록·복원 작업 텍스처도 이 슬롯(lease)마다 따로 만듭니다.
- 120 Hz 화면(ProMotion)에서는 6번이 영상 프레임당 두 번 돕니다.

측정값(`docs/PERFORMANCE_OPTIMIZATION_V1_REPORT.md`, **Apple M2 8 GB**, release, calibrated-v4, 처리만, 화면 출력 제외):
4K NV12 EDR **1.66 ms** p50 / 1.98 ms p95, 4K P010 EDR **1.94 ms** p50 / 1.98 ms p95.
같은 메인 커널을 대역만으로 계산하면 1.21 ms(65 GB/s 가정)라서, 메인 커널은 대역보다 연산이 조금 더 무겁습니다.
이 문서의 시간 추정은 그래서 **실제보다 짧게 나올 수 있습니다**(메인 커널 기준 약 1.4배).

## 3. 새 기능이 더하는 패스

합친 뒤 순서(merge-plan 7단계 규칙: 디블록은 텍스처 5·6, 복원 맵은 텍스처 7):

```
[NV12, 시간 디블록]  CB1 프로파일 → (CPU 대기, 움직임 탐색) → CB2 후보 → (CPU 대기, 상태 갱신)
                     → CB3 갱신·피라미드·S/W·홀드·출력 → (CPU 대기)          ← 모두 같은 큐, 메인 스레드에서 대기
[NV12, 공간 디블록]  셀 통계 → 축소 ×4 → 코너 ×4(레벨 64까지)               ← 시간 디블록 대신, 같은 인코더
[복원]               coverage → prepare → 점프 플러딩 ×11 → distance → max 피라미드 ×10
                     → ring/glow → push ×10, pull ×10 (색) → push ×10, pull ×10 (기울기) → final map
[기존]               (마스크) → 메인 변환(텍스처 5 디블록 결과, 7 복원 맵) → 휘도 추정 → 화면 출력
```

- 복원의 coverage는 **디블록 전 원본 luma**를 읽고, 메인 커널은 디블록된 luma를 씁니다(merge-plan 4장).
- 시간 디블록은 P010·BGRA에서 돌지 않습니다. 복원은 NV12·P010·BGRA 모두.
- 1080p에서도 복원 맵은 960×540(`scale = max(1, width / 960)` = 2)이라 복원 비용은 4K와 거의 같습니다.

### 3.1 패스별 트래픽 (4K, 프레임당, 추정)

텍스처를 패스마다 한 번 읽는다고 보고(이웃 읽기는 캐시 적중), 캐시가 잘 안 맞을 패스만 범위로 적었습니다.

**시간+움직임 디블록, 지금 코드** (상태 r32Float, S/W rg32Float, 출력 r32Float 3장)

| 패스 | MB | 디스패치 |
|---|---:|---:|
| CB1 열·행 합 (y 1 B + A 4 B, 두 번) | 83 | 2 |
| CB2 후보 (y 한 번, A 1–3번) | 41–108 | 1 |
| CB3 A 갱신 (y, A 읽기, A 쓰기) | 75 | 1 |
| 셀 게이트(A) + 피라미드 + 코너 | 41–49 | 9 |
| smooth (A 읽기, rg32F 쓰기) | 100 | 1 |
| 홀드 부분합 (S/W, held, held W) | 133 | 2 |
| 출력 (y, S/W, held, A 읽기; held, W, 출력 쓰기) | 274 | 1 |
| 메인 커널이 출력 r32F 읽기 | 33 | – |
| **합계** | **779–854** | **17 (커맨드 버퍼 3개, CPU 대기 3번)** |

**하이라이트 복원, 지금 코드** (맵 960×540, 11레벨, 대부분 rgba32Float)

| 패스 | MB | 디스패치 |
|---|---:|---:|
| coverage (4K 원본 전체 읽기) | 23 (P010 35) | 1 |
| prepare | 27 | 1 |
| **점프 플러딩 rgba32Sint** | **183–912** | **11** |
| distance | 17 | 1 |
| max 피라미드 | 3–6 | 10 |
| ring/glow | 23 | 1 |
| push ×2 피라미드 | 28 | 20 |
| pull ×2 피라미드 | 44 | 20 |
| final map | 32 | 1 |
| 메인 커널이 맵 샘플 | 8 | – |
| **합계** | **386–1119** | **66** |

**공간 디블록 V-64** 20–37 MB, 9 디스패치. **화면 출력** 68–100 MB(2560×1664 drawable 기준, 4K 화면이면 133 MB).

### 3.2 합계 (4K 60fps, 추정)

| 경우 | 프레임당 | 60fps 대역 | 디스패치 | 대역만으로 본 GPU 시간(65 GB/s) | 추가 메모리 |
|---|---:|---:|---:|---:|---:|
| 지금 기본 NV12 (처리+출력) | 147–179 MB | 9–11 GB/s | 3 | 2.3–2.8 ms (측정: 처리만 1.66 ms) | – |
| + 공간 디블록 | +20–37 MB | +1–2 GB/s | +9 | +0.3–0.6 ms | +15 MB |
| + 시간 디블록 (지금 코드) | +779–854 MB | +47–51 GB/s | +17 | +12–13 ms, **CPU 대기 3번** | **+320 MB** |
| + 복원 (지금 코드) | +386–1119 MB | +23–67 GB/s | +66 | +6–17 ms | **+292 MB** |
| **NV12 둘 다, 지금 코드** | **1.3–2.2 GB** | **79–129 GB/s** | **86** | **20–33 ms** | **약 610 MB** |
| NV12 둘 다, 4장 제안 적용 | 0.52–0.61 GB | 31–37 GB/s | 73 | 8.0–9.4 ms | 약 160 MB |
| P010 복원, 지금 코드 | 0.55–1.3 GB | 33–79 GB/s | 69 | 8.4–20 ms | 약 290 MB |
| P010 복원, 제안 적용 | 0.27–0.31 GB | 16–18 GB/s | 59 | 4.2–4.7 ms | 약 45 MB |

예산을 이렇게 잡자고 제안합니다(판단, 측정 아님):
- **GPU 16.7 ms 중 우리 몫은 p95 10 ms 이하.** WindowServer 합성, 120 Hz 화면의 두 번째 출력 패스, 팬 없는 MacBook Air의
  열 제한(시간이 지나면 GPU 클럭이 내려감)을 위해 여유를 둡니다.
- **대역은 우리 몫 40 GB/s 이하.** 100 GB/s는 공칭값이고 실제로 GPU가 꾸준히 쓰는 값은 60–70% 정도로 봅니다(추정).
  VideoToolbox의 4K60 디코드(프레임 쓰기와 참조 읽기)와 합성도 같은 메모리를 씁니다.
- **메인 스레드는 프레임당 4 ms 이하**(지금 CPU 제출 p95 0.03 ms 수준). GPU 완료를 기다리는 호출은 0개.
- **추가 메모리 300 MB 이하.** 측정한 M2가 8 GB 모델이라, 브라우저 등과 함께 쓰면 메모리 압박이 바로 옵니다.

Python 설계 추정과의 차이:

| 기능 | Python 쪽 추정 | 지금 Metal 코드 (추정) | 차이 이유 |
|---|---|---|---|
| deblock-temporal (96c83e4) | +16.6 MB(r16Unorm 평균), 프레임당 약 50 MB | – | Metal은 motion 버전으로 바로 감 |
| deblock-motion (5adfa05) | +42 MB, 프레임당 약 85 MB | **+320 MB, 프레임당 0.78–0.85 GB** | r32Float 패리티, 출력 3장, held/S/W 전체 해상도 텍스처, 패스 분리 |
| 복원 | 약 90 MB, 0.3–0.7 ms | **슬롯 3개 × 97.5 MB**, 6–17 ms | 슬롯마다 작업 텍스처, 점프 플러딩 11번(설계는 25–35 디스패치 예상) |

## 4. 줄이는 방법 (효과 큰 순서, 효과는 추정)

### 4.1 시간 디블록

1. **CPU 대기 없애기 (가장 먼저).** 지금 프레임당 `waitUntilCompleted` 3번이 메인 스레드와 앞 프레임 GPU 일을 묶습니다.
   - (가) 움직임 탐색과 상태 갱신을 GPU로: 프로파일 정합(전역 ±64, 타일 ±8)은 작은 1D 탐색이라 스레드그룹 하나로 충분하고,
     셀 상태(분산·잡음·카운트)는 이미 셀당 독립이라 버퍼에 두면 됩니다. 중앙값 두 번(정렬 13만 개)은 히스토그램으로.
     그러면 CB1–CB3를 호출자의 커맨드 버퍼 안에 넣을 수 있습니다.
   - (나) 빠른 임시안: 결정을 한 프레임 늦게 쓰기(프레임 n의 움직임·경로를 n+1에 적용) 또는 디스플레이 링크 밖 스레드에서
     돌리기. (가)보다 쉽지만 참조와 결과가 달라지므로 깜빡임·밴딩 지표를 다시 재야 합니다.
   - CPU 쪽 비용(중앙값 정렬, 셀 루프 13만 번, 타일 2040개 배열 할당)은 엔진이 `cpuMilliseconds`로 이미 잽니다.
2. **상태를 16비트로.** 평균 A는 r16Unorm(코드/255, 1/257 코드 해상도, deblock-temporal이 제안한 형식),
   held S·W와 smooth S/W는 r16Float/rg16Float, held W는 r8Unorm. 메모리 320 → 약 113 MB, 트래픽 절반 가까이(추정).
   패리티(`deblock_temporal_parity.py`)는 허용 오차를 정해 다시 맞춰야 합니다.
3. **패스 합치기.**
   - 출력 패스를 메인 커널 안으로: 출력 r32F 3장(100 MB)과 그 쓰기·읽기(66 MB/프레임)가 사라집니다.
     held/held W 쓰기는 메인 커널이 하거나 smooth 패스로 옮깁니다.
   - smooth와 홀드 부분합을 한 패스로(같은 픽셀을 읽음).
   - A 프로파일(열·행 합의 A 쪽)은 전 프레임 A 갱신 때 같이 만들기. 그러면 CB1은 y만 읽습니다.
   - 셀 게이트 통계(A의 8×8 평균·최소·최대)를 A 갱신 패스에서 스레드그룹 단위로 같이 쓰기.
   - 위 2·3을 다 하면 프레임당 약 0.26–0.31 GB, 디스패치 14개(추정).
4. **깨끗한 장면은 빠른 길.** 경로가 clean이고 움직임이 없으면 공간 디블록과 같은 비용(9 디스패치, 약 20–37 MB)만 들게 하는 분기.

### 4.2 하이라이트 복원

1. **작업 텍스처를 슬롯마다 두지 않기.** 메인 커널이 읽는 `map`만 슬롯마다 두고, 나머지는 하나를 공유
   (같은 큐에서 순서대로 실행되고 Metal 해저드 추적이 켜져 있음). 292 → 약 114 MB(32비트 그대로일 때).
2. **점프 플러딩 줄이기.** 가장 큰 불확실성이자 가장 큰 비용입니다.
   - 씨앗 좌표는 960 미만이라 `rgba16Sint`(8 B)로 충분: 트래픽 절반.
   - 거리가 크기 가드(`sizeHigh` 0.12 × 높이, 맵에서 약 65칸) 넘는 곳은 결과에 안 쓰인다면 시작 스텝을 1024 대신 128로:
     11번 → 8번. 쓰이는지 `hr_core.py`로 확인 필요.
   - 아예 2패스 분리 거리 변환(행, 열; Felzenszwalb/Meijster)으로 바꾸기: 정확한 유클리드 거리, 패스 2개.
     씨앗 좌표 자체가 필요한 곳이 있으면 이 방법은 못 씁니다(확인 필요).
3. **반정밀도.** 피라미드·풀·맵을 rgba16Float로. 값이 선형 휘도와 정지값(stops)이라 반정밀도로 충분할 가능성이 크지만
   `compare_metal_port.py`에 float16 모드를 넣어 오차를 확인해야 합니다. 2·3을 함께 하면 프레임당 약 115 MB, 메모리 약 45 MB(추정).
4. **클리핑 없는 프레임 건너뛰기.** coverage가 클리핑 셀 수를 버퍼에 원자적으로 더하고, 다음 프레임은 그 값이 0이면
   나머지 65 디스패치를 건너뜀(한 프레임 늦은 판단, 처음 나타나는 하이라이트는 한 프레임 늦게 복원). 보통 영상에서 평균 비용이 크게 줌.
5. **작은 레벨 묶기.** 60×34 이하 레벨(약 6단계 × 4종)은 스레드그룹 하나가 한 번에 처리하면 디스패치 약 24개가 줄어
   디스패치 사이 빈 시간(추정 0.3–1 ms 전체)이 줄어듭니다.

### 4.3 공통

- **해상도 낮추기.** 복원은 이미 1/4입니다. 시간 디블록의 A, held, S/W를 1/2 해상도로 두는 것은 블록 경계(8×8 격자)를
  흐리게 하므로 권하지 않습니다.
- **화면 출력.** 4K 소스를 더 작은 화면에 그릴 때 밉맵 없이 쌍선형으로 샘플합니다. 대역 비용은 작지만(약 1 ms 추정)
  120 Hz에서는 두 번 듭니다.
- **비교 모드(A/B)에서는 새 기능을 끄기**: 처리가 두 번이라 예산을 바로 넘습니다.

## 5. Mac에서 재는 방법

순서대로 하면 앞 단계 숫자로 뒤 단계를 해석할 수 있습니다. 같은 4K 60fps 클립(NV12 하나, P010 하나),
전원 연결, 다른 앱 닫기, 화면 밝기 고정.

### 5.1 코드 변경 없이 바로 되는 것

1. **기준값(처리만).**
   ```
   swift build -c release
   .build/release/HDRBenchmark --width 3840 --height 2160 --frames 300 --warmup 30 --preset calibrated-v6-youtube
   .build/release/HDRBenchmark --width 3840 --height 2160 --frames 300 --warmup 30 --preset calibrated-v6-youtube --precision 10bit
   .build/release/HDRBenchmark --presentation-only --width 3840 --height 2160
   ```
   GPU p50/p95/p99와 CPU 제출 시간이 나옵니다. 성능 보고서의 1.66/1.94 ms와 비슷해야 합니다.
2. **복원만** (highlight-recovery-metal이나 7단계 통합 브랜치): 위 명령에 `--highlight-recovery 1`. 0과 1의 차이가 복원 비용.
   1920×1080도 같이(맵 크기가 같아 비용이 비슷해야 함).
3. **시간 디블록만**: 벤치마크 옵션이 없어서 `HDRSample`의 연구 경로를 씁니다.
   ```
   .build/release/HDRSample --input clip-4k60.mp4 --source-study td.json --crop 0,0,3840,2160 \
       --on-deblock 64t --seconds 10
   ```
   보고서에 프레임마다 `gpuMilliseconds`(커맨드 버퍼 3개 합), `cpuMilliseconds`(CPU 탐색·갱신), `wallMilliseconds`(대기 포함)가 있습니다.
   **wall − gpu − cpu가 대기·제출 지연**입니다. 메모리는 `HDRProcessor.temporalDeblockAllocatedBytes`(보고서에 없으면 5.3의 방법).
4. **실제 재생.**
   ```
   .build/release/HDRPlayer clip-4k60.mp4 --play-for 30
   ```
   끝날 때 `late dropped`, `drawable misses`, `GPU render p50/p95`(처리+화면 출력, 커맨드 버퍼 기준),
   `CPU submission p50/p95`가 나옵니다. 지금은 플레이어에서 디블록·복원을 켤 옵션이 없어서 기준값만 됩니다(5.4).

### 5.2 Instruments (Metal System Trace)

```
xcrun xctrace record --template 'Metal System Trace' --time-limit 20s --output hdr.trace \
    --launch -- .build/release/HDRPlayer clip-4k60.mp4 --play-for 15
open hdr.trace
```

볼 것, 이 순서로:
1. **GPU 트랙**: 프레임마다 커맨드 버퍼가 몇 개인지(시간 디블록이면 4개), 각 인코더 길이, 커맨드 버퍼 사이 빈 칸.
2. **CPU 트랙의 메인 스레드**: `waitUntilCompleted`로 막힌 구간(시간 디블록 3번)과 디스플레이 링크 콜백 간격.
3. **Display 트랙**: vsync마다 화면이 바뀌었는지, 놓친 프레임.
4. **GPU Counters**(같은 템플릿의 카운터 트랙, Xcode 15 이상): 메모리 읽기·쓰기 대역, ALU 사용률, 제한 요인.
   3장의 추정 대역과 비교하면 어느 패스가 캐시에 잘 맞는지 바로 보입니다.
5. 10분 재생을 한 번 더 기록해 처음과 끝의 GPU 시간을 비교(열 제한). `sudo powermetrics --samplers gpu_power -i 1000`으로
   GPU 클럭과 전력도 같이 보면 좋습니다.

### 5.3 패스별 시간과 메모리 (Xcode GPU 캡처)

- Xcode에서 HDRPlayer 스킴을 실행하고 Debug ▸ Capture GPU Workload로 한 프레임을 캡처합니다.
  **Performance** 화면에 디스패치마다 GPU 시간, 메모리 대역, 제한 요인이 나옵니다. 우선 볼 곳:
  `highlightRecoveryJumpFlood` 11개의 합, `sdrTemporalOutput`, `sdrTemporalHoldPartial`, 메인 커널.
- **Memory** 화면에 텍스처마다 크기가 나옵니다. 3.2의 추가 메모리(시간 디블록 약 320 MB, 복원 약 290 MB)와 비교.
- 명령줄로는 `footprint -p $(pgrep HDRPlayer)`나 `vmmap --summary $(pgrep HDRPlayer)`에서 IOAccelerator/IOSurface 영역 크기.

### 5.4 코드가 필요한 측정 (이 브랜치에서는 하지 않음, Mac 세션 몫)

- **플레이어 옵션**: `--deblock 64|64t`와 `--highlight-recovery 0…1`을 `PlayerOptions`에 추가해야 5.1-4와 5.2를 기능을 켠 채로 잴 수 있습니다.
- **패스별 GPU 타임스탬프**: Apple GPU는 `MTLCounterSamplingPoint.atStageBoundary`만 지원하고 디스패치 경계 샘플링은 안 됩니다.
  그래서 재는 빌드에서만 단계마다 컴퓨트 인코더를 나누고(`MTLComputePassDescriptor.sampleBufferAttachments`에
  `MTLCounterSampleBuffer`(`MTLCommonCounterSet.timestamp`)를 붙여 인코더 시작·끝 인덱스 지정), 완료 후
  `resolveCounterRange`로 읽어 `device.sampleTimestamps(_:gpuTimestamp:)`로 CPU 시간과 맞춥니다.
  인코더를 나누는 것 자체가 비용을 더하므로 환경 변수로만 켜고 평소 빌드는 그대로 둡니다.
  더 간단한 대안: 단계마다 커맨드 버퍼를 나눠 `gpuStartTime`/`gpuEndTime`을 기록(시간 디블록 엔진이 이미 이렇게 함).
- **메모리 합계**: `HDRRuntimeMetrics`에 디블록·복원 텍스처 바이트를 더해 `--play-for` 끝에 출력.

### 5.5 통과 기준 (제안)

4K 60fps NV12 클립, 둘 다 켜고 30초:
- `late dropped` 0, `drawable misses` 0 (디스플레이 링크 재시작 0).
- `GPU render p95` ≤ 10 ms (화면 출력 포함).
- `CPU submission p95` ≤ 4 ms, 메인 스레드의 GPU 대기 0번.
- 추가 GPU 메모리 ≤ 300 MB.
- 10분 재생 끝에서도 위 기준 유지.

## 6. 이 문서가 확인하지 않은 것

- 어떤 GPU 시간도 직접 재지 않았습니다. 측정값은 성능 보고서의 M2 기준값 두 개뿐입니다.
- 트래픽은 "패스마다 텍스처 한 번"이라는 단순 모델입니다. 텍스처 압축(Apple GPU의 무손실 압축), SLC(8 MB) 적중,
  타일 메모리는 반영하지 않았습니다. 점프 플러딩과 CB2 후보 패스는 범위가 5배까지 벌어집니다.
- 연산(ALU) 비용은 메인 커널 측정값으로 비율만 짐작했습니다. 디블록을 읽는 메인 커널의 픽셀당 연산 증가,
  coverage의 픽셀당 선형화(pow)는 숫자로 내지 않았습니다.
- 디스패치 사이 빈 시간(작은 레벨 패스가 많은 복원에서 0.3–1 ms 정도로 짐작)은 근거가 약합니다.
- 시간 디블록과 복원을 함께 넣은 통합 브랜치는 없습니다. merge-plan은 공간 디블록(deblock-integrate)과 복원을 합쳤고,
  deblock-temporal-metal은 그 계획에 아직 없습니다. 둘 다 텍스처 5를 디블록 결과에 쓰므로 7단계 규칙(복원 맵 7)과는 맞습니다.

## 계산 다시 돌리기

```
python3 -I docs/perf-budget/estimate.py                          # 4K, 2560x1664 화면
python3 -I docs/perf-budget/estimate.py --drawable 3840x2160     # 4K 외장 모니터
python3 -I docs/perf-budget/estimate.py --width 1920 --height 1080
python3 -I docs/perf-budget/estimate.py --gbps 80                # 다른 대역 가정
```

형식(바이트 수)이나 패스를 바꾸면 스크립트의 표를 고치면 됩니다. Mac에서 GPU 카운터로 잰 패스별 대역이 생기면
그 값으로 범위를 좁혀 이 문서를 고쳐 주세요.
