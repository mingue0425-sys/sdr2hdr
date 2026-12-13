# 브랜치 합치기 계획 (merge-plan)

`calibration-scoring-speedups`(e93fc0a)에서 갈라진 브랜치들을 어떤 순서로 합칠지 정리한 문서입니다.
Linux에서 시험으로 합쳐 보고 Python 테스트만 돌렸습니다. Swift/Metal 빌드는 하지 않았습니다.
시험 합치기는 로컬 브랜치에서만 했고, 원격의 어떤 브랜치에도 합친 결과를 올리지 않았습니다.

## 1. 결론

- **충돌은 한 곳뿐.** 아래 8단계 중 7단계(`highlight-recovery-metal`)만 `deblock-integrate`와 충돌하고,
  나머지는 손대지 않고 합쳐집니다. 7단계 충돌 3개 파일은 4장 끝의 규칙대로 풀었고, 풀이 전체는 부록에 있습니다.
  처음 9개 브랜치는 두 개씩 모든 짝을 `git merge-tree`로 합쳐 봐도 충돌이 없었습니다.
- **Python 테스트는 매 단계 모두 통과.** 기준 17개 파일 126개 → 마지막 단계 20개 파일 171개.
  `Tests/verify_no_frozen_access.py`(`--scope config/pre-frozen-seal-scope.json`)와 `_test.py`도 매 단계 PASS.
- **프록시 캐시 키 그대로.** 마지막 단계에서도 `FrameIO.swift`, `MetadataProbe.swift`, `ProxyFrameCache.swift`,
  `Decode.swift`, `V4DatasetAudit.swift`가 e93fc0a와 같고, `decoderSourceDigest`를 다시 계산하면 `e62fd2d6…5032`.
- **`deblock-eval`은 따로 합치지 마세요.** `FrameIO.swift`의 두 함수를 `private`에서 풀어서 프록시 캐시 키가 바뀝니다.
  `deblock-integrate`가 그 변경을 되돌리고 `SourceFrameReader.swift`에 사본을 두었으며, `deblock-eval` 두 커밋과
  `deblock-reference`(196796a)를 이미 품고 있으니 `deblock-integrate`를 합치면 둘 다 함께 들어옵니다.

## 2. 순서

시험한 브랜치 끝 커밋: av1-main10-notes c9dd8e1, highlight-recovery 498fddd, refactor-structure dbb42b5,
scoring-parallel cfde5c7, refactor-shader-lut 327e725, deblock-integrate 21015c9,
highlight-recovery-metal aa4a996, deblock-temporal 96c83e4.

| 단계 | 브랜치 | 바뀌는 것 | Mac 빌드 | Tune 점수 |
|---|---|---|---|---|
| 1 | av1-main10-notes | 문서 1개 | 필요 없음 | 해당 없음 |
| 2 | highlight-recovery | `tools/highlight-recovery`, 설계 문서 | 필요 없음 | 해당 없음 |
| 3 | refactor-structure | 죽은 코드 제거, halton 공용화, v4 파일 쪼개기 | 필요 | 비트 동일 |
| 4 | scoring-parallel | 장면 채점 병렬화, 중복 계산 제거 | 필요 | 비트 동일 |
| 5 | refactor-shader-lut | LUT 표를 `SDRToHDRTables.metalinc`로 분리 (3단계 4커밋 포함, 새 커밋은 2개) | 필요 | 비트 동일 |
| 6 | deblock-integrate | 엔진 디블로킹(+deblock-reference, deblock-eval) | 필요 | 비트 동일 (모든 프리셋 강도 0) |
| 7 | highlight-recovery-metal | 하이라이트 복원 Metal 커널과 Swift 연결(기본 꺼짐), CPU 포트 (2단계 2커밋 포함, 새 커밋은 3개) | 필요 | 비트 동일 (`highlightRecovery` 기본 0) |
| 8 | deblock-temporal | `tools/deblock-reference` 시간 방향 참조 구현 | 필요 없음 | 해당 없음 |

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
- 7은 6과 같은 자리(메인 커널의 텍스처 인자, 텍스처 풀, 파이프라인 목록)를 고칩니다. 6이 Mac에서 먼저 검증된 뒤에
  올리는 편이 충돌 풀이를 한 번만 하면 됩니다. 표는 셰이더 안에 있던 시절에 만든 브랜치지만 표 영역을 건드리지 않아
  5단계 위에 `--split` 없이 합쳐집니다.
- 8은 `deblock-integrate`가 품은 196796a 위의 커밋 하나라서 그대로 들어갑니다(7 앞이나 뒤 어디든 충돌 없음).

아직 올라오지 않은 브랜치:
- **deblock-motion**: 8 다음. `deblock-temporal` 위에서 만든 Python 작업이면 충돌 가능성이 낮습니다.
  Metal/Swift를 고친다면 7단계 결과 위에서 다시 시험 합치기를 하세요.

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
git merge --no-ff origin/highlight-recovery-metal   # 충돌: 4장 끝 규칙대로 풀기, Mac 점검 7
git merge --no-ff origin/deblock-temporal
```

`deblock-integrate`나 `highlight-recovery-metal`에 새 커밋이 생기면 그 끝을 다시 합치면 됩니다.
시험한 21015c9, aa4a996 이후 커밋은 이 문서가 확인하지 않았습니다.

## 4. 단계마다 Mac에서 할 일

공통: `swift build`, `swift build -c release`(경고 수가 늘지 않았는지), `swift test`,
`python3 Tests/verify_no_frozen_access.py --scope config/pre-frozen-seal-scope.json`,
`python3 Tests/verify_no_frozen_access_test.py`.
Tune 비교는 같은 매니페스트, 같은 시드로 직전 단계와 이번 단계에서 평소 Tune 점수 명령을 돌리고
`docs/REFACTORING_PLAN.md` 4장의 jq 명령처럼 `generatedAt`, `sourceHash`, `gitCommit`, `gitTree`만 지운 뒤 비교합니다.
점수와 후보 순위가 같아야 합니다. 소스 해시는 Swift/Metal이 바뀌는 단계마다 당연히 바뀝니다.

**한 번에 돌리기:** 빌드, 고정 입력의 출력 해시, Tune 점수 비트 비교, 기능 스위치 기본값 확인을 단계마다 한 줄로 내는
`scripts/merge-step-check.sh`가 `regression-harness` 브랜치에 있습니다. 쓰는 법과 단계별 예시는 `docs/MERGE_STEP_CHECK.md`.
아래 단계별 항목 중 `--filter` 테스트, 셰이더 전처리 비교, 디블로킹·복원을 켠 점검은 그대로 따로 합니다.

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
- **7 highlight-recovery-metal**: 이 문서가 직접 고친 코드가 들어가는 단계입니다(아래 충돌 풀이).
  - `docs/HIGHLIGHT_RECOVERY_METAL.md`의 Mac 점검 목록 전부.
  - `swift test --filter 'HighlightRecoveryTests|SDRDeblockTests|MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests'`.
  - `testProductionResourcesLoadWithEveryKernel`이 디블로킹과 복원 커널을 모두 올리는지. 오프라인과 런타임 소스 경로 둘 다.
  - `HDRShaderParameters`(Swift)와 `SDRToHDRParameters`(Metal)의 필드 순서가 같은지: `… perceptualImpact,
    highlightRecovery, sdrDequantizeStrength, sdrDeblockStrength … sdrDeblockGrainGuard`(마지막). 자동 병합 결과라 손대지 않았지만
    여기서 어긋나면 모든 출력이 틀어지니 한 번 눈으로 확인.
  - 디블로킹 강도 0.5와 복원 0.5를 함께 켠 NV12 클립 하나: 둘 다 동작하는지, 하얗게 날아간 영역이 그대로 255인지
    (복원 커버리지 패스는 디블로킹 전 원본 luma를 읽고, 메인 커널은 디블로킹된 luma를 읽습니다).
  - P010과 BGRA 클립에서 복원만 켜 보기(P010 커널의 맵 인덱스를 5 → 7로 옮겼으니).
  - Tune: 6단계 대비 비트 동일(모든 프리셋 `highlightRecovery` 0, `sdrDeblockStrength` 0).
- **1, 2, 8**: 빌드할 것 없음. `python3 -m pytest tools/highlight-recovery/test_hr.py`,
  `tools/highlight-recovery/test_metal_port.py`, `tools/deblock-reference/test_deblock_reference.py`,
`python3 -I tools/deblock-reference/draft/cpu-check/check_draft.py`.

### 7단계 충돌 풀이 규칙

`HDRProcessor.swift`, `MetalContext.swift`, `SDRToHDR.metal` 세 파일, 모두 "같은 자리에 둘 다 새로 넣음" 충돌입니다.

1. **텍스처 인덱스가 겹칩니다.** 6은 YUV 메인 커널의 texture(5), (6)에 디블로킹 아틀라스와 코너를, 7은 texture(5)에
   복원 맵을 넣었습니다. 디블로킹을 5, 6에 그대로 두고 **YUV 커널(NV12, P010의 기본, Guided, Debug, Sampled, GuidedSampled 10개)의
   복원 맵을 texture(7)로** 옮겼습니다. NV12 커널은 충돌 줄에서, P010 커널은 충돌 없이 합쳐진 줄에서 고쳤습니다.
   BGRA 커널은 원래대로 texture(4). Swift 쪽은 `isYUV` 분기에서 5, 6(디블로킹) 다음에 `index: 7`(복원)을 묶습니다.
2. `OutputTexturePool.Entry`: 두 필드 모두 둡니다. `deblockTextures(for:)`와 `highlightRecoveryResources(for:)`는
   git이 한 함수로 섞어 놓았으니 두 함수로 되돌립니다(본문은 각 브랜치 그대로).
3. 프레임 인코딩: 디블로킹 `switch` 다음에 복원 준비를, 디블로킹 패스 다음에 복원 패스를 둡니다. 둘은 서로의 결과를 읽지 않습니다.
4. `HDRShaderParameters(...)` 호출: `highlightRecovery:`를 `sdrDequantizeStrength:` 앞에, 디블로킹 인자는 그 뒤에(구조체 순서).
5. `MetalContext.Kernels`: 디블로킹 파이프라인 4개 다음에 복원 커버리지 파이프라인 3개, 생성부도 같은 순서(쉼표 하나 추가).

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
| 7 | 27351c9 | 20/20 | 165 (`test_hr.py` 8, `test_metal_port.py` 7) |
| 8 | a99c6b9 | 20/20 | 171 (`test_deblock_reference.py` 23) |

그 밖에: 각 Swift 모듈에서 최상위 선언 이름이 겹치는 곳 없음(단순 검색), `check_draft.py` OK,
7단계 뒤 Metal 함수 이름 겹침(오버로드)은 기준과 같은 7개뿐, `emit_youtube_lut.py --check` OK(펼친 셰이더 1,229,178 B,
SHA-256 `296ffbb55dbc732e4ec03698337d87f691a218b5a9d8389e1cd6bce60b037a97`), 프록시 캐시 다이제스트 `e62fd2d6` 그대로.
마지막 단계와 e93fc0a 차이는 87개 파일. 로컬 합친 커밋 해시는 다시 합치면 달라집니다.
1~6단계 해시는 이전 시험(같은 브랜치 끝)과 같고, 7, 8단계는 이번에 새로 합친 것입니다.

## 부록: 7단계 충돌 풀이 (`git show --remerge-diff`)

자동 병합(충돌 표시 포함)에서 풀이 결과까지의 차이입니다. 직접 풀 때 이 내용과 같게 만들면 됩니다.

<details><summary>remerge-diff 312줄</summary>

```diff
diff --git a/Sources/HDRCore/HDRProcessor.swift b/Sources/HDRCore/HDRProcessor.swift
remerge CONFLICT (content): Merge conflict in Sources/HDRCore/HDRProcessor.swift
index d92d2f5..74032ce 100644
--- a/Sources/HDRCore/HDRProcessor.swift
+++ b/Sources/HDRCore/HDRProcessor.swift
@@ -103,13 +103,10 @@ private final class OutputTexturePool: @unchecked Sendable {
         var areaMaskTextures: (a: MTLTexture, b: MTLTexture)? = nil
         /// Ping-pong pair for the broad-surface mask (HDRWindow).
         var broadMaskTextures: (a: MTLTexture, b: MTLTexture)? = nil
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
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
 
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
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
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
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
 
@@ -1443,7 +1441,6 @@ public final class HDRProcessor {
         let broadMask = configuration.broadSurfaceSDR > 0
             ? try outputPool.broadMaskTextures(for: lease.id, width: width, height: height)
             : nil
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
         // SDR luma deblock: 8-bit NV12 only, on the decoded frame's own grid.
         let deblock: (y: MTLTexture, textures: DeblockTextures)?
         switch inputTextures.pixelFormat {
@@ -1455,7 +1452,7 @@ public final class HDRProcessor {
             }
         default:
             deblock = nil
-=======
+        }
         // Highlight recovery (DRAFT): the map passes need every kernel; with
         // one missing the step is skipped and the parameter is zeroed, so
         // the main kernel neither samples the placeholder nor recovers.
@@ -1474,7 +1471,6 @@ public final class HDRProcessor {
         } else {
             recovery = nil
             parameters.highlightRecovery = 0
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         }
 
         writeHDRMultiFlightDeepProgress("compute-encoder-start frame=\(progressFrame)")
@@ -1525,11 +1521,10 @@ public final class HDRProcessor {
                 encoder.dispatchThreads(maskGrid, threadsPerThreadgroup: context.threadgroupSize(for: filter))
             }
         }
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
         if let deblock {
             try DeblockLayout.encode(encoder, context: context, kernels: kernels, y: deblock.y,
                                      textures: deblock.textures, configuration: configuration)
-=======
+        }
         if let recovery {
             HighlightRecoveryEncoder.encode(
                 encoder: encoder,
@@ -1547,7 +1542,6 @@ public final class HDRProcessor {
                 encoder.setTexture(inputTextures.bgra, index: 0)
                 return 1
             }
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         }
         let mainPipeline = sampledTarget?.pipeline ?? pipeline
         let mainOutputTexture = sampledTarget?.texture ?? lease.texture
@@ -1558,13 +1552,10 @@ public final class HDRProcessor {
             encoder.setTexture(mainOutputTexture, index: 2)
             encoder.setTexture(areaMask?.b ?? context.areaPlaceholderTexture, index: 3)
             encoder.setTexture(broadMask?.b ?? context.areaPlaceholderTexture, index: 4)
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
             // Not read at strength 0 (nv12LumaSignal returns before touching them).
             encoder.setTexture(deblock?.textures.atlas ?? context.areaPlaceholderTexture, index: 5)
             encoder.setTexture(deblock?.textures.corners ?? context.areaPlaceholderTexture, index: 6)
-=======
-            encoder.setTexture(recovery?.resources.map ?? context.areaPlaceholderTexture, index: 5)
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+            encoder.setTexture(recovery?.resources.map ?? context.areaPlaceholderTexture, index: 7)
         } else {
             encoder.setTexture(inputTextures.bgra, index: 0)
             encoder.setTexture(mainOutputTexture, index: 1)
@@ -1876,7 +1867,7 @@ public final class HDRProcessor {
                 for: color.metadata.transferFunction.interpreted(by: configuration.sdrTransferInterpretation)).chroma,
             broadSurfaceSDR: configuration.broadSurfaceSDR,
             perceptualImpact: configuration.perceptualImpact,
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
+            highlightRecovery: configuration.highlightRecovery,
             sdrDequantizeStrength: configuration.sdrDequantizeStrength,
             sdrDeblockStrength: configuration.sdrDeblockStrength,
             sdrDeblockMaxLevel: Int32(configuration.sdrDeblockMaxLevel),
@@ -1884,10 +1875,6 @@ public final class HDRProcessor {
             sdrDeblockClampCodes: configuration.sdrDeblockClampCodes,
             sdrDeblockGate: configuration.sdrDeblockGradientGate ? 1 : 0,
             sdrDeblockGrainGuard: configuration.sdrDeblockGrainGuard ? 1 : 0
-=======
-            highlightRecovery: configuration.highlightRecovery,
-            sdrDequantizeStrength: configuration.sdrDequantizeStrength
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
         )
         return (parameters, temporalSnapshot.sequence, shadowCoordinates.sequence)
     }
diff --git a/Sources/HDRCore/MetalContext.swift b/Sources/HDRCore/MetalContext.swift
remerge CONFLICT (content): Merge conflict in Sources/HDRCore/MetalContext.swift
index 22f605b..0b6f10d 100644
--- a/Sources/HDRCore/MetalContext.swift
+++ b/Sources/HDRCore/MetalContext.swift
@@ -148,21 +148,18 @@ internal final class MetalContext {
         let nv12DenseTemporalPipeline: MTLComputePipelineState?
         let p010DenseTemporalPipeline: MTLComputePipelineState?
         let bgraDenseTemporalPipeline: MTLComputePipelineState?
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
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
@@ -313,16 +310,13 @@ internal final class MetalContext {
             nv12DenseTemporalPipeline: try? pipeline("estimateNV12TemporalLuminanceDense"),
             p010DenseTemporalPipeline: try? pipeline("estimateP010TemporalLuminanceDense"),
             bgraDenseTemporalPipeline: try? pipeline("estimateBGRATemporalLuminanceDense"),
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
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
index 4e5cf57..be89ca5 100644
--- a/Sources/HDRCore/Shaders/SDRToHDR.metal
+++ b/Sources/HDRCore/Shaders/SDRToHDR.metal
@@ -2098,12 +2098,9 @@ kernel void sdrNV12ToHDR(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -2122,7 +2119,7 @@ kernel void sdrP010ToHDR(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -2158,12 +2155,9 @@ kernel void sdrNV12ToHDRGuided(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -2183,7 +2177,7 @@ kernel void sdrP010ToHDRGuided(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 gid [[thread_position_in_grid]]
 ) {
@@ -2220,12 +2214,9 @@ kernel void sdrNV12ToHDRDebug(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     device HDRDebugStats* stats [[buffer(1)]],
     device atomic_uint* histograms [[buffer(2)]],
@@ -2249,7 +2240,7 @@ kernel void sdrP010ToHDRDebug(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     device HDRDebugStats* stats [[buffer(1)]],
     device atomic_uint* histograms [[buffer(2)]],
@@ -2312,12 +2303,9 @@ kernel void sdrNV12ToHDRSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -2339,7 +2327,7 @@ kernel void sdrP010ToHDRSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -2380,12 +2368,9 @@ kernel void sdrNV12ToHDRGuidedSampled(
     texture2d<half, access::write> outputTexture [[texture(2)]],
     texture2d<float, access::sample> areaMask [[texture(3)]],
     texture2d<float, access::sample> broadMask [[texture(4)]],
-<<<<<<< 2279a9d (Merge remote-tracking branch 'origin/deblock-integrate' into trial-merge)
     texture2d<float, access::read> deblockAtlas [[texture(5)]],
     texture2d<float, access::read> deblockCorners [[texture(6)]],
-=======
-    texture2d<float, access::read> recoveryMap [[texture(5)]],
->>>>>>> aa4a996 (docs: highlight recovery Metal draft notes and Mac checklist)
+    texture2d<float, access::read> recoveryMap [[texture(7)]],
     constant SDRToHDRParameters& p [[buffer(0)]],
     uint2 cell [[thread_position_in_grid]]
 ) {
@@ -2408,7 +2393,7 @@ kernel void sdrP010ToHDRGuidedSampled(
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
