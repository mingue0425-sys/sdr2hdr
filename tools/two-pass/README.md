# two-pass

2패스 장면 분석(O1)과 재생용 사이드카(R6)를 파이썬(numpy, ffmpeg)으로 시험한 코드입니다.
결과와 결론은 `docs/TWO_PASS_SCENE_ANALYSIS.md`, 내보내기·사이드카 설계는 `docs/HDR_EXPORT_TWO_PASS_DESIGN.md`에 있습니다.

| 파일 | 내용 |
|---|---|
| `pass1_dump.py` | ffmpeg로 Y'를 꺼내 프레임마다 16×9 점, 256구간 히스토그램, 16픽셀 블록 평균을 `npz`로 저장 |
| `twopass.py` | 장면 상태(Swift 그대로 옮김), V4 곡선, 장면 전환 판정, 인과·샷 단위 양방향 평활, 지표 |
| `study.py` | 방식별 비교와 합성 이벤트 → `study_output/results.json`, `study_output/*.svg` |
| `svgplot.py` | 외부 라이브러리 없는 SVG 선 그래프 |
| `test_twopass.py` | 테스트 7개 |

```
python3 -I test_twopass.py
python3 -I pass1_dump.py <clip> pass1.npz
python3 -I study.py pass1.npz study_output
```

`study_output/`은 Caminandes 3 4K(3072프레임, 50 fps)로 만든 값입니다. 클립 자체는 저장소에 넣지 않았습니다.
