# HDR 파일 내보내기와 2패스 사이드카 설계

`UPGRADE_OPTIONS.md`의 O0(HDR 내보내기), O1(2패스 샷 분석), R6(재생용 사이드카)를 한 구조로 묶은 설계입니다.
측정 근거는 [TWO_PASS_SCENE_ANALYSIS.md](TWO_PASS_SCENE_ANALYSIS.md)에 있습니다. 이 문서는 설계일 뿐이고 Swift 코드는 아직 없습니다.

## 1. 한 줄 요약

1패스가 프레임마다 장면 통계와 샷 경계를 담은 **사이드카**를 만들고, 그 사이드카를 오프라인 내보내기(2패스)와
HDRPlayer 실시간 재생이 똑같이 읽습니다. 엔진에는 "이 프레임의 장면 상태는 이것"을 그대로 넣는 API 하나만 더합니다.

```
            ┌──────────── 1패스 (저해상도 디코드) ─────────────┐
 원본 SDR ──┤ 프레임 통계(히스토그램) → 샷 경계 → 샷 안 평활     ├──► 사이드카 (.sdr2hdr-scene)
            └─────────────────────────────────────────────────┘          │
                                                                          ├──► 2패스: AVAssetReader → HDRProcessor(주입) → AVAssetWriter → HDR .mov/.mp4
                                                                          └──► HDRPlayer: 재생 중 프레임 시간으로 찾아 주입
```

## 2. 1패스

- **디코드:** `AVAssetReader`로 원본을 읽고, 통계는 저해상도(예: 960×540)로 냅니다. 측정 클립에서 전체 프레임 256구간 히스토그램이
  144점보다 확실히 나았으므로(v5 출렁임 p99 171 → 128, 이벤트 "전" 오차 93 → 8) **히스토그램을 기본**으로 합니다.
  GPU 히스토그램 커널 하나면 되고, 기존 `HDRSceneHistogramDiagnostics`가 출발점입니다.
- **통계 공간:** 엔진의 추정기와 같은 선형 휘도(`estimateNV12TemporalLuminance`: 디코드 → 선형 RGB → BT.709 휘도)를 씁니다.
  파이썬 시험은 Y'에서 바로 선형화했으므로 이 점은 Mac에서 대조가 필요합니다.
- **전환 판정:** 64픽셀 칸, 이웃 ±1칸 매칭, 바뀐 칸 비율 > 0.5이고 이득 < 0.3이면 새 그림, 또는 평균 1.25스톱 넘는 변화,
  그리고 3프레임 확인(`tools/two-pass/twopass.py`의 `detect_cuts`). 미래 프레임을 보므로 지연이 없습니다.
- **샷 안 평활:** 샷마다 영위상 가우시안(σ 0.25초)에 밝기 차 가중(σr 0.25스톱)을 곱한 바이래터럴. 샷 경계는 넘지 않습니다.
  평활할 값은 엔진이 실제로 쓰는 것: 평균 휘도(→ adaptation), p05·p10·p25(→ 그림자 바닥·꼭대기), 그리고 나중을 위해 p95·p99.
- **비용:** 통계는 프레임당 수 KB. 10분 4K60(36,000프레임)에서 VideoToolbox 디코드가 200 fps를 넘으면 3분 안팎입니다(추정).

## 3. 사이드카 형식

사람이 열어 볼 수 있고 버전을 올리기 쉬운 형태로, 머리말은 JSON, 본문은 프레임 순서의 고정 길이 레코드입니다.

```
파일:  <원본 이름>.sdr2hdr-scene   (원본과 같은 폴더, 또는 앱 캐시 폴더)
머리말 (JSON, 줄바꿈으로 끝):
  format: "sdr2hdr-scene", version: 1
  source: { size, modified, sha256_of_first_and_last_16MB, duration, timescale, track_id, frame_count }
  analysis: { statistics: "hist256-linear-bt709", cut_detector: "affine64-confirm3", smoothing: { sigma_s: 0.25, sigma_stops: 0.25 } }
  engine: { git_commit, sdr_transfer_interpretation }
본문 (프레임마다 32바이트, 리틀 엔디언):
  pts_value      Int64   (트랙 timescale 기준)
  flags          UInt16  (bit0 샷 시작, bit1 통계 유효, bit2 전환 판정이 불확실)
  shot_index     UInt16
  mean           Float16 (평활 후, 선형)
  p05, p10, p25  Float16 ×3 (평활 후)
  p95, p99       Float16 ×2 (평활 후, 지금은 기록만)
  raw_mean       Float16 (평활 전, 디버그·재계산용)
  reserved       6바이트
```

- 10분 4K60이면 약 1.2 MB입니다.
- **곡선 파라미터가 아니라 통계를 저장합니다.** 그림자 바닥·꼭대기와 adaptation은 프리셋을 바꾸면 달라지지만 통계는 그대로이므로,
  사이드카 하나로 어느 프리셋이든 쓸 수 있습니다. 엔진이 통계 → 장면 상태 변환을 지금처럼 합니다.
- 원본이 바뀌었는지는 크기·수정 시각·앞뒤 16 MB 해시로 봅니다. 맞지 않으면 사이드카를 쓰지 않고 지금의 인과 경로로 돌아갑니다.
- 평활 폭 같은 분석 설정이 바뀌면 `analysis`가 달라지므로 다시 만듭니다.

## 4. 엔진 API: 장면 상태 주입

지금 있는 `updateSceneStatistics(_:sceneCut:)`과 `updateTemporalEstimate`는 받은 값을 **다시 인과 평활**하고,
GPU 추정기의 비동기 결과가 그 뒤에 덮어쓸 수 있습니다. 2패스에는 맞지 않으므로 새 모드를 하나 둡니다.

```swift
public enum HDRSceneStateSource: Sendable {
    case causal                    // 지금 동작 (기본값)
    case external                  // 호출한 쪽이 프레임마다 넣음, 추정기 결과는 무시
}

extension HDRProcessor {
    public var sceneStateSource: HDRSceneStateSource { get set }

    /// 다음에 처리할 프레임 하나에만 쓰는 장면 상태. 다시 평활하지 않고, 한 프레임 늦추지도 않습니다.
    public func setExternalSceneState(_ statistics: HDRSceneStatistics, averageLuminance: Float, for timestamp: CMTime)
}
```

- `external`에서는 GPU 16×9 추정기를 돌리지 않아도 됩니다(프레임당 비용이 조금 줄어듦).
- 통계 → 그림자 바닥·꼭대기·adaptation 변환은 지금 함수를 그대로 씁니다. 그림자 쪽의 `max(stability, 0.965)` 평활은
  `external`에서 건너뜁니다(이미 평활됨).
- 처리할 때 타임스탬프로 상태를 찾으므로, 여러 프레임을 동시에 GPU에 올려도 섞이지 않습니다.
- 시험: 같은 사이드카를 넣었을 때 `HDRFrameDiagnosticSnapshot`의 `sceneShadowFloor/Top`·`temporalAdaptation`이
  사이드카 값에서 계산한 값과 같아야 합니다(Swift 단위 시험, Mac에서).

## 5. 2패스: HDR 파일 쓰기

```
AVAssetReader(원본, 10비트 요청 가능하면 420v/x420)
  → HDRProcessor(sceneStateSource = .external, 출력 모드 PQ 또는 선형)
  → 변환 커널(BT.2020 원색, PQ 또는 HLG, 10비트 YCbCr 4:2:0, limited)
  → AVAssetWriter(HEVC Main10, VideoToolbox 하드웨어)
오디오: AVAssetReader → AVAssetWriter 그대로 복사(재인코딩 없음)
```

- **출력 전달 함수:** HLG를 기본으로 합니다. 비교 기준(YouTube HDR)이 HLG이고, 다른 기기에서 무난합니다.
  - BT.2408의 HLG 기준 흰색(203 니트 = HLG 신호 75%)이 v10의 paperWhite 203.3과 거의 같아 기준 흰색을 그대로 맞출 수 있습니다.
  - HLG는 1000 니트 기준이므로 v10(1121 니트)·v5(1409 니트)의 최고 밝기는 1000 니트 위에서 부드럽게 눌러야 합니다.
    누르는 방식은 측정이 필요합니다(BT.2408 방식의 PQ→HLG 변환이 출발점).
  - PQ는 옵션입니다. 엔진에 이미 `HDROutputMode.pq`가 있습니다. 이때 MaxCLL/MaxFALL은 **2패스에서 실제 출력 픽셀로** 재고,
    파일을 다 쓴 뒤에 넣을 수 없으므로 아래 두 방법 중 하나를 씁니다: (a) 1패스 통계와 곡선으로 미리 계산(추정값), (b) 2패스를 한 번 더 돌림.
    처음에는 (a)로 하고, 오차를 Mac에서 재 봅니다.
- **색 태그:** `kCVImageBufferColorPrimaries_ITU_R_2020`, 전달 함수 HLG(`ITU_R_2100_HLG`) 또는 PQ(`SMPTE_ST_2084_PQ`),
  행렬 `ITU_R_2020`. PQ면 마스터링 디스플레이 정보(P3 D65, 최고 밝기)와 콘텐츠 밝기 정보도 넣습니다.
- **인코더 설정:** `AVVideoCodecType.hevc`, 프로필 Main10, 평균 비트레이트는 원본의 1.5–2배(10비트 + 넓어진 밝기 범위), 키프레임 간격 2초.
  정확한 값은 Mac에서 CAMBI와 크기로 정합니다.
- **컨테이너:** 기본 `.mov`, 옵션 `.mp4`. 둘 다 HEVC 10비트 HDR을 QuickTime·iOS·tvOS에서 재생합니다(`hvc1` 태그).
- **진행·취소:** 프레임 단위 진행률, 취소하면 쓰다 만 파일을 지웁니다.
- **어디에 두나:** 처음에는 CLI(`HDRSample` 옆의 새 실행 파일 또는 `HDRPlayerCLI export`)로 만들고, 다음에 HDRPlayer 메뉴에 붙입니다.
  `HDRSample`에 이미 `AVAssetReader` 루프가 있어 출발점으로 씁니다.

## 6. 실시간 재생에서 사이드카 쓰기

- **파일을 열 때:** 맞는 사이드카가 있으면 바로 `external` 모드로 재생합니다. 없으면 지금처럼 `causal`로 재생하면서
  뒤에서 1패스를 돌려 사이드카를 만듭니다. 1패스가 재생 위치를 앞질러 간 구간부터 `external`로 바꿉니다.
- **바꿀 때 튀지 않게:** `causal`에서 `external`로 넘어갈 때는 다음 샷 시작에서 바꿉니다.
- **찾기(시크):** 사이드카는 pts로 정렬되어 있으므로 이진 탐색으로 바로 찾습니다. 아직 분석하지 않은 위치로 가면 그 위치부터
  1패스를 다시 시작하고, 그동안은 `causal`입니다.
- **재생 속도:** 1패스는 디코드 전용 세션 하나를 더 쓰므로 4K60 재생 중에 함께 돌릴 여유가 있는지 Mac에서 봐야 합니다.
  여유가 없으면 해상도를 낮추거나(통계는 960×540이면 충분하다고 봄), 재생 중에는 1패스를 멈춥니다.
- **실시간만으로 얻을 수 있는 부분:** 사이드카가 없어도, 144점 대신 전체 프레임 히스토그램을 쓰고 한 프레임 늦추는 것을 없애면
  v5에서 이벤트 오차와 출렁임이 크게 줄었습니다(분석 문서 4절의 "dense, 인과, 대기 없음"). 이것은 사이드카와 따로 먼저 할 수 있습니다.

## 7. 변환한 HDR 파일을 HDRPlayer로 열 때

이미 HDR(PQ/HLG, BT.2020)인 파일을 열면 엔진을 다시 거치지 않고 그대로 보여 주는 경로가 필요합니다.

- 판정: 트랙의 전달 함수 태그가 PQ 또는 HLG이면 "HDR 원본"으로 봅니다.
- 표시: AVFoundation의 HDR 재생(`AVPlayerLayer` 또는 EDR 레이어에 디코드 결과를 그대로)으로 넘깁니다. 디스플레이 매핑만 남깁니다.
- 사용자가 원하면 지금처럼 엔진을 거치게 하는 선택은 두지 않습니다(SDR→HDR 엔진은 HDR 입력을 위한 것이 아님).

## 8. 하지 않는 것

- 사이드카에 곡선 자체나 픽셀 맵을 저장하지 않습니다(프리셋을 바꾸면 쓸모가 없어짐).
- 사이드카에 하이라이트 복원·디블록 상태는 아직 넣지 않습니다. O2·O3에서 샷 경계(`shot_index`)를 쓰도록 자리만 둡니다.
- `stability` 동작 문제(분석 문서 3절)는 이 설계와 따로 정합니다. `external` 모드는 그 값에 의존하지 않습니다.

## 9. 순서와 비용(추정)

| 단계 | 내용 | Mac 필요 | 추정 |
|---|---|---|---|
| 1 | 실시간 경로에 전체 프레임 히스토그램 + 대기 제거(사이드카 없이) | 예 | 2–3일 |
| 2 | `external` 주입 API와 시험 | 예 | 2–3일 |
| 3 | 1패스 CLI(Swift)와 사이드카 쓰기·읽기 | 예 | 3–4일 |
| 4 | 2패스 내보내기 CLI(HLG 기본, PQ 옵션, 오디오 복사) | 예 | 3–5일 |
| 5 | HDRPlayer: 사이드카 사용, 뒤에서 1패스, "그대로 재생" 경로 | 예 | 4–5일 |
| 6 | 여러 클립에서 판정·평활 폭 확인, CAMBI·눈으로 확인 | 예 | 2–3일 |

모든 단계가 Swift 빌드와 실제 렌더가 필요하므로 Mac에서 해야 합니다. 이 환경에서 한 것은 파이썬 측정과 이 설계까지입니다.
