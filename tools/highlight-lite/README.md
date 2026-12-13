# highlight-lite

하이라이트 복원 맵 패스를 가볍게 만드는 방식을 파이썬(numpy)으로 시험한 코드입니다.
설명과 결과, 권하는 조합, Metal 변경점은 `docs/HIGHLIGHT_RECOVERY_LITE.md`에 있습니다.

| 파일 | 내용 |
|---|---|
| `metal_port_ref.py` | `highlight-recovery-metal`(aa4a996)의 `tools/highlight-recovery/metal_port.py` 복사본 (Metal 초안의 CPU 포트, 바꾸지 않음) |
| `lite.py` | 초안 단계를 하나씩 바꾸는 옵션(`LiteOptions`): 분리형 거리, 잘린 점프 플러딩, 피라미드 깊이, 색 맵 해상도, float16, 영역·프레임 건너뛰기, 맵 크기 |
| `evaluate.py` | 합성 장면에서 종류별 오차와 초안 대비 차이 |
| `study_lite.py` | 모든 방식을 돌려 `results.json` |
| `temporal.py` | 움직이는 조명, 나타나는 조명 시퀀스 → `temporal_results.json` |
| `cost.py` | 4K 트래픽·디스패치·메모리 추정 (`perf-budget`의 `estimate.py`와 같은 규칙) → `cost_output.txt`, `cost_results.json` |
| `test_lite.py` | 테스트 7개 |

```
python3 -I test_lite.py && python3 -I study_lite.py && python3 -I temporal.py && python3 -I cost.py
```
