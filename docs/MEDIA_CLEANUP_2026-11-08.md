# Media cleanup, 2026-11-08

The disk was 98% full. Media that the current manifest (`data_video/open-content-v2/manifest.json`: Tune, Validation and the sealed Frozen holdout) does not reference were removed. All 116 manifest files were checked to be unchanged afterwards.

Results were reduced without loss as well:
- `results/`: uncompressed twins of committed `.json.xz` files were removed after a SHA-256 match (3.2 GB). Untracked result JSON was compressed in place to `.json.xz` and verified (3.3 GB down to under 0.5 GB).
- `.build/tmp/raw-results`: removed. All 14 files matched the committed `.xz` files byte for byte.

## K-Choreo full originals (23.2 GB, 38 files)

These are the full YouTube renditions that the 10-second windows (`<id>_{sdr,hdr}_w*_10s.mp4`) were cut from. Removing them is the `--drop-originals` step of `dataset/acquisition/open-content-v2/add_kchoreo_from_list.py`. Their SHA-256 values stay in `provenance-kbs-youtube.json`, so a window can be re-derived and checked if the upload is fetched again.

## Earlier-round media (6.8 GB, 17 files)

These are not used by the current manifest. They are needed only to rerun V4-era evaluations byte for byte. Netflix Open Content and ASWF DPEL can be fetched again from their public sources.

| size | path |
|---:|---|
| 107 MB | `data_video/v4/solemates/solemates_hdr_pq.mov` |
| 63 MB | `data_video/v4/solemates/solemates_sdr.mov` |
| 471 MB | `data_video/video6/[K-Choreo 8K HDR] 르세라핌 직캠 'HOT' (LE SSERAFIM Choreography) 🎧공간음향.Ver @MusicBank 250314 [9AUdaAiXoXA].f628.mp4` |
| 537 MB | `data_video/video6/[K-Choreo 8K HDR] 르세라핌 직캠 'HOT' (LE SSERAFIM Choreography) 🎧공간음향.Ver @MusicBank 250314 [9AUdaAiXoXA].f642.mp4` |
| 107 MB | `sdr2hdr-real-media/aswf-dpel/solemates/quick_times-sdr_hdr-v1.0.0/unh0400_0010_21_2k_1000nits_Rec2020_ACES2_ProRes4444XQ.mov` |
| 63 MB | `sdr2hdr-real-media/aswf-dpel/solemates/quick_times-sdr_hdr-v1.0.0/unh0400_0010_21_2k_100nits_Rec709_ACES2_ProRes422HQ.mov` |
| 999 MB | `sdr2hdr-real-media/aswf-dpel/stem3-warped/warped_hdr_t118_120f.mov` |
| 964 MB | `sdr2hdr-real-media/aswf-dpel/stem3-warped/warped_hdr_t197_120f.mov` |
| 111 MB | `sdr2hdr-real-media/aswf-dpel/stem3-warped/warped_sdr_t118_120f.mov` |
| 117 MB | `sdr2hdr-real-media/aswf-dpel/stem3-warped/warped_sdr_t197_120f.mov` |
| 266 MB | `sdr2hdr-real-media/netflix-opencontent/nocturne/raw/nocturne_hdr_p3_f11961_120f.mov` |
| 281 MB | `sdr2hdr-real-media/netflix-opencontent/nocturne/raw/nocturne_hdr_p3_f19935_120f.mov` |
| 275 MB | `sdr2hdr-real-media/netflix-opencontent/nocturne/raw/nocturne_hdr_p3_f27909_120f.mov` |
| 829 MB | `sdr2hdr-real-media/netflix-opencontent/sparks/sparks_hdr10_f04133_96f.mov` |
| 844 MB | `sdr2hdr-real-media/netflix-opencontent/sparks/sparks_hdr10_f08266_96f.mov` |
| 383 MB | `sdr2hdr-real-media/netflix-opencontent/sparks/sparks_sdr_f04133_96f.mov` |
| 385 MB | `sdr2hdr-real-media/netflix-opencontent/sparks/sparks_sdr_f08266_96f.mov` |

K-Choreo originals:

- `data_video/kchoreo-v2/-cnGceAdbs4/-cnGceAdbs4.f628.mp4` (522 MB)
- `data_video/kchoreo-v2/-cnGceAdbs4/-cnGceAdbs4.f642.mp4` (582 MB)
- `data_video/kchoreo-v2/2IGhGkJIq0k/2IGhGkJIq0k.f628.mp4` (652 MB)
- `data_video/kchoreo-v2/2IGhGkJIq0k/2IGhGkJIq0k.f642.mp4` (733 MB)
- `data_video/kchoreo-v2/72EnmzVeOOw/72EnmzVeOOw.f628.mp4` (491 MB)
- `data_video/kchoreo-v2/72EnmzVeOOw/72EnmzVeOOw.f642.mp4` (556 MB)
- `data_video/kchoreo-v2/7PMhlVxFfZg/7PMhlVxFfZg.f628.mp4` (651 MB)
- `data_video/kchoreo-v2/7PMhlVxFfZg/7PMhlVxFfZg.f642.mp4` (726 MB)
- `data_video/kchoreo-v2/9AUdaAiXoXA/9AUdaAiXoXA.f628.mp4` (471 MB)
- `data_video/kchoreo-v2/9AUdaAiXoXA/9AUdaAiXoXA.f642.mp4` (537 MB)
- `data_video/kchoreo-v2/BVf-pipXhN8/BVf-pipXhN8.f628.mp4` (581 MB)
- `data_video/kchoreo-v2/BVf-pipXhN8/BVf-pipXhN8.f642.mp4` (648 MB)
- `data_video/kchoreo-v2/BXa_OjjJIDY/BXa_OjjJIDY.f628.mp4` (490 MB)
- `data_video/kchoreo-v2/BXa_OjjJIDY/BXa_OjjJIDY.f642.mp4` (559 MB)
- `data_video/kchoreo-v2/GXUlNQMZuzo/GXUlNQMZuzo.f628.mp4` (618 MB)
- `data_video/kchoreo-v2/GXUlNQMZuzo/GXUlNQMZuzo.f642.mp4` (702 MB)
- `data_video/kchoreo-v2/WSMX4_qI_Hg/WSMX4_qI_Hg.f628.mp4` (545 MB)
- `data_video/kchoreo-v2/WSMX4_qI_Hg/WSMX4_qI_Hg.f642.mp4` (613 MB)
- `data_video/kchoreo-v2/aAmajD-DzTY/aAmajD-DzTY.f628.mp4` (435 MB)
- `data_video/kchoreo-v2/aAmajD-DzTY/aAmajD-DzTY.f642.mp4` (493 MB)
- `data_video/kchoreo-v2/d7s-2eLvT8Q/d7s-2eLvT8Q.f628.mp4` (765 MB)
- `data_video/kchoreo-v2/d7s-2eLvT8Q/d7s-2eLvT8Q.f642.mp4` (859 MB)
- `data_video/kchoreo-v2/fPWoqFuf6OI/fPWoqFuf6OI.f628.mp4` (612 MB)
- `data_video/kchoreo-v2/fPWoqFuf6OI/fPWoqFuf6OI.f642.mp4` (685 MB)
- `data_video/kchoreo-v2/iSEvfuJO0hQ/iSEvfuJO0hQ.f628.mp4` (587 MB)
- `data_video/kchoreo-v2/iSEvfuJO0hQ/iSEvfuJO0hQ.f642.mp4` (663 MB)
- `data_video/kchoreo-v2/ivDC7Kh8l4g/ivDC7Kh8l4g.f628.mp4` (608 MB)
- `data_video/kchoreo-v2/ivDC7Kh8l4g/ivDC7Kh8l4g.f642.mp4` (675 MB)
- `data_video/kchoreo-v2/jIv-ebTYGrU/jIv-ebTYGrU.f628.mp4` (545 MB)
- `data_video/kchoreo-v2/jIv-ebTYGrU/jIv-ebTYGrU.f642.mp4` (616 MB)
- `data_video/kchoreo-v2/rjQX-XKilF8/rjQX-XKilF8.f628.mp4` (620 MB)
- `data_video/kchoreo-v2/rjQX-XKilF8/rjQX-XKilF8.f642.mp4` (700 MB)
- `data_video/kchoreo-v2/xWyeg5qYL2I/xWyeg5qYL2I.f628.mp4` (637 MB)
- `data_video/kchoreo-v2/xWyeg5qYL2I/xWyeg5qYL2I.f642.mp4` (706 MB)
- `data_video/kchoreo-v2/yFTAYXDTjqI/yFTAYXDTjqI.f628.mp4` (372 MB)
- `data_video/kchoreo-v2/yFTAYXDTjqI/yFTAYXDTjqI.f642.mp4` (426 MB)
- `data_video/kchoreo-v2/zWpnFNYlggE/zWpnFNYlggE.f628.mp4` (701 MB)
- `data_video/kchoreo-v2/zWpnFNYlggE/zWpnFNYlggE.f642.mp4` (786 MB)
