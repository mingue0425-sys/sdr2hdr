# 셰이더 LUT 표 분리 (refactor-shader-lut)

`refactor-structure`(dbb42b5)에서 갈라진 브랜치입니다. REFACTORING_PLAN.md B-1의 (1)+(2)를 한 번에 했습니다.

## 바뀐 것

- **원본은 JSON 기록 두 개**: `dataset/analysis/youtube-hlg-lut-v1.json`, `youtube-hlg-lut-v2.json`.
  생성기 `dataset/analysis/emit_youtube_lut.py`가 Swift 쌍둥이(`YouTubeTrimLUT.swift`, `YouTubeTrimLUTV2.swift`)와
  Metal 표를 함께 씁니다. 이전에도 이 생성기가 있었고, 지금 저장소의 세 파일을 기록에서 다시 만들면 바이트 단위로 같습니다.
- **Metal 표는 `Sources/HDRCore/Shaders/SDRToHDRTables.metalinc`로 이동** (1,065,225 B). `SDRToHDR.metal`은
  1,185,018 B → 119,915 B가 되고, 표 자리에 `#include "SDRToHDRTables.metalinc" // ...` 한 줄만 남습니다.
- **확장자가 `.metalinc`인 이유**: `.metal`이면 SwiftPM이 따로 컴파일해 표가 두 번 정의되고, `.h`는 빌드 시스템이
  헤더로 다룰 수 있어서 피했습니다. 모르는 확장자는 `.process("Shaders")`가 리소스로 그대로 복사합니다.
- **두 컴파일 경로 모두 같은 텍스트를 봅니다**:
  - 오프라인(Metal Toolchain, `default.metallib`): clang이 `#include "..."`를 셰이더와 같은 폴더에서 찾습니다.
  - 런타임 소스 컴파일: `HDRMetalLibraryLoader.expandIncludes`가 인용 부호 include 줄을 번들 리소스 내용으로
    바꿉니다(포함 파일의 마지막 줄바꿈 하나를 떼므로 include 줄 자리에 정확히 들어감). `<metal_stdlib>` 같은 꺾쇠
    include와 include 없는 소스(Presentation.metal)는 손대지 않습니다. 파일이 없으면 `sourceReadFailed`.
    `Failure`에 새 case를 넣지 않았습니다(MetalContext, HDRPresentationRenderer의 switch를 그대로 두기 위해).
- **소스 해시**: `V4SourceHasher.sourceHash`가 `.metalinc`도 해시합니다(V4Evidence.swift). 기존 트리에는
  `.metalinc`가 없으니 이 변경만으로 옛 트리의 해시가 바뀌지는 않습니다. 이 브랜치의 해시는 소스가 바뀌었으니 당연히 다릅니다.
- `config/pre-frozen-seal-scope.json`의 `shaderFiles`에 `SDRToHDRTables.metalinc` 추가.
- `RUN_MACOS_VERIFY.sh`는 봉인 기준 해시가 있어 손대지 않았습니다. 그 캐시 키는 `*.swift`/`*.metal`만 보지만,
  표를 바꾸는 유일한 길(생성기)이 Swift 쌍둥이도 함께 바꾸므로 실제 표 변경은 캐시 키에 잡힙니다.
  `.metalinc`만 손으로 고치면 아래 `--check`와 테스트가 잡습니다.
- 손대지 않은 파일: Decode.swift, V2Metrics.swift, Evaluation.swift, HDRProcessor.swift, MetalContext.swift,
  디블로킹/dequantize 코드, CalibrationTests.swift. 셰이더의 커널, 톤 곡선 코드는 한 글자도 바뀌지 않았습니다.

## 같은 값이라는 증거 (Linux에서 확인)

- `git show refactor-structure:Sources/HDRCore/Shaders/SDRToHDR.metal` 과, 새 `SDRToHDR.metal`의 include 줄을
  `.metalinc` 내용으로 바꾼 텍스트가 **바이트 단위로 같음**: 둘 다 1,185,018 B,
  SHA-256 `477589face78e1d97d17f9a3ae5deed83d87841e7e4b0a798441d5ab8f02c55b`.
- 네 표(`kYouTubeTrimLUT`, `kYouTubeTrimLUTV2Chroma709/Scale/Offsets`, 각 4,913개)의 Metal 리터럴이 Swift
  쌍둥이의 base64 Float32와 **비트 패턴까지 같음**(test_emit_youtube_lut.py).
- `python3 -I dataset/analysis/test_emit_youtube_lut.py`: 10개 통과. 컴파일러가 없어 Swift/Metal 빌드는 하지 못했습니다.

## 생성기 사용법

```
python3 -I dataset/analysis/emit_youtube_lut.py dataset/analysis/youtube-hlg-lut-v1.json .      # v1 표 다시 쓰기
python3 -I dataset/analysis/emit_youtube_lut.py --v2 dataset/analysis/youtube-hlg-lut-v2.json . # v2 표 다시 쓰기
python3 -I dataset/analysis/emit_youtube_lut.py --check .   # 생성 결과와 저장소가 같은지만 확인 (아무것도 안 씀)
```

`--split`은 표가 아직 셰이더 안에 있는 브랜치(예: 이 브랜치를 합치기 전의 다른 브랜치)를 같은 구조로 바꿉니다.
펼친 결과가 원래 파일과 다르면 아무것도 쓰지 않고 멈춥니다.

## Mac 점검 목록

1. 생성기 점검: `python3 -I dataset/analysis/emit_youtube_lut.py --check .` → `check: OK`, 위 SHA-256과 같은지.
   `python3 -I dataset/analysis/test_emit_youtube_lut.py` → 10개 통과.
2. 빌드: `swift build`, `swift build -c release`. 경고 수가 늘지 않았는지. 번들 안에 무엇이 들었는지 확인:
   `find .build -path '*HDRCore_HDRCore.bundle*' \( -name '*.metal*' -o -name '*.metallib' \)`
   - `default.metallib`만 있으면 오프라인 경로(include가 컴파일러에서 풀림).
   - `SDRToHDR.metal`과 `SDRToHDRTables.metalinc`가 둘 다 있으면 런타임 경로. **`.metalinc`가 빠져 있으면 실패**이니 알려 주세요.
   - 오프라인 컴파일이 `'SDRToHDRTables.metalinc' file not found`로 실패하면 SwiftPM이 셰이더를 다른 폴더로 복사해서
     컴파일하는 경우입니다. 그때는 이 브랜치 대신 표를 다시 넣은 단일 파일로 돌아가면 됩니다(아래 9).
3. 오프라인 전처리 결과 동일(Metal Toolchain이 있을 때):
   ```
   git show refactor-structure:Sources/HDRCore/Shaders/SDRToHDR.metal > /tmp/old.metal
   xcrun metal -E -P /tmp/old.metal -o /tmp/old.i
   xcrun metal -E -P Sources/HDRCore/Shaders/SDRToHDR.metal -o /tmp/new.i
   cmp /tmp/old.i /tmp/new.i && echo SAME
   ```
4. 테스트 먼저 좁게: `swift test --filter 'MetalLibraryLoaderTests|YouTubeTrimLUTTablesTests|YouTubeTrimLUTV2GPUTests|YouTubeTrimLUTTests'`.
   새 테스트: include 인라인(실제 GPU 컴파일), 없는 include는 `sourceReadFailed`, 펼치기 규칙, 표와 Swift 쌍둥이 비트 비교,
   펼친 셰이더에 표가 한 번씩만 정의됨. `testProductionResourcesLoadWithEveryKernel`이 실제 셰이더를 올리는지.
5. 전체 `swift test`. HDRCalibrationTests의 source hash 테스트 포함.
6. 런타임 경로를 일부러 한 번: Metal Toolchain이 있는 Mac이라도 `HDRPlayer`/`HDRBenchmark`를 돌려 `libraryOrigin`이
   무엇인지 로그로 확인. 런타임 경로가 실제로 쓰이는 환경(툴체인 없는 Mac)이 있으면 거기서도 한 번 실행.
7. Tune 점수 비트 동일: `refactor-structure`(dbb42b5)와 `refactor-shader-lut`에서 같은 매니페스트, 같은 시드로
   평소 Tune 점수 명령을 돌리고 결과 JSON 비교(REFACTORING_PLAN.md 4장의 jq 예시). 커밋, 트리, 소스 해시, 시각 필드만
   달라야 하고 점수와 후보 순위는 같아야 합니다.
8. 정적 점검: `python3 Tests/verify_no_frozen_access.py --scope config/pre-frozen-seal-scope.json`,
   `python3 Tests/verify_no_frozen_access_test.py` (Linux에서 둘 다 PASS).
9. 되돌리기가 필요하면: 표를 다시 셰이더 안으로 넣는 것은 include 줄을 `.metalinc` 내용으로 바꾸는 것과 같습니다
   (위 3의 펼친 텍스트가 그대로 옛 파일). 이 브랜치를 버리는 것이 가장 간단합니다.

## 다른 브랜치와 합칠 때

디블로킹, 하이라이트 복원, sparse render 작업이 `SDRToHDR.metal`을 고칩니다. 표 영역(옛 619~5553줄)은 그 작업들이
건드리지 않으므로, 합칠 때는 그쪽 변경을 이 브랜치의 작은 셰이더에 다시 적용하거나, 그 브랜치에서
`python3 -I dataset/analysis/emit_youtube_lut.py --split .`을 먼저 돌린 뒤 합치면 충돌이 표 바깥 줄로 줄어듭니다.
