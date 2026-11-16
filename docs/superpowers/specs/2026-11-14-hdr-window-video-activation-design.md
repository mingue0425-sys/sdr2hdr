# HDRWindow: the effect only while a video plays (design, 2026-11-14)

Amends `2026-11-14-hdr-window-overlay-design.md`. Everything there still
holds; this adds when the overlay is allowed to show.

## Goal

With a window selected, the effect turns on by itself while a video plays in
that window and off when it stops, so pages, text and UI are left alone the
rest of the time.

**What the user asked for (2026-11-14):** "영상 재생될때만 HDRWindow에 효과가
자동 활성". Chosen in the conversation:
- **Pause:** keep the effect a few seconds, then fade it out (option 1).
- **Muted video:** no effect (option 1). Only a playback signal from the app
  turns it on; motion alone never does.
- The design below was approved in the conversation ("시작해").

**Assumptions (not stated by the user):**
- The previous behaviour stays available as a menu choice ("항상"), for games
  and photos, which never hold a playback signal.
- The numbers (2 s to turn on, 5 s hold, 0.4 s fade, 15 frames/s) come from
  the probes below and are constants, not settings.

## Probes (throwaway, 2026-11-14)

No public macOS API says "this window is playing video". MediaRemote (Now
Playing) is private and returns nothing to third-party apps since macOS
15.4. The public IOKit call `IOPMCopyAssertionsByProcess` lists each
process's power assertions, and players take one while they play.
Logs: `.build/tmp/assert-probe/log2.txt`, `log3.txt`,
`.build/tmp/motion-probe/run1.txt`, `run2.txt`.

| app | assertion while playing, owned by the app's own process | on pause |
|---|---|---|
| Safari | `com.apple.WebCore: HTMLMediaElement playback`; type `PreventUserIdleDisplaySleep` while the page is visible, `PreventUserIdleSystemSleep` while another app is in front | gone within 1.5 s |
| Safari, muted | none | – |
| Chrome | `Video Wake Lock` (`NoDisplaySleepAssertion`), plus `Playing audio` (`NoIdleSleepAssertion`) | gone within 1.5 s |

- runningboardd also holds `WebKit Media Playback` assertions on behalf of
  Safari's helper processes. They linger about 5 s after a pause and appeared
  once without playback, so they are not used.
- Hovering YouTube thumbnails (muted previews) produced the Safari assertion
  once, for one 1.5 s sample.
- The assertion type changes with visibility. The overlay covers the window,
  so matching one type could switch the effect off as soon as it shows.
  Matching is on the owning process only, any type.

Capture frames on the selected Safari window (`SCStream` with `sourceRect`,
complete frames only):

| situation | frames/s | changed area |
|---|---:|---|
| playing | 30–60 | the video, 73% of the window, same rectangle every second |
| paused, scrolling | 33–59 | the whole window |
| playing, controls shown | 50–57 | the video plus the controls |
| paused, thumbnail preview | 35–45 | 6% of the window |
| paused, nothing touched | 0 | – |

Frame rate does not tell video from scrolling. It only tells whether this
window is the one changing, which the assertion (per process, not per window)
cannot.

## Behaviour

Menu item **켜는 조건 ▸ 영상 재생 중에만** (default) **/ 항상**. Stored in
HDRWindow's own defaults under `HDRWindowActivation` (`video` or `always`);
not shared with HDRPlayer. The existing 효과 켜기/끄기 stays the master
switch.

In **영상 재생 중에만**:
- **Signals.**
  - *Playing*: the selected window's owning process holds at least one power
    assertion, of any type. Polled twice a second.
  - *Moving*: at least 15 complete capture frames arrived in the last second.
- **On:** both signals true without a break for 2 s. This ignores the
  1.5 s preview blip and a scroll that happens while a different window of
  the same app plays.
- **Staying on:** only *playing* is needed. A still scene inside a playing
  video keeps the effect.
- **Off:** *playing* false for 5 s, then a 0.4 s fade out. If *playing*
  returns during the hold or the fade, the effect stays (and fades back in if
  it had started fading).
- **Fade in:** 0.4 s, from the first frame the overlay shows after turning
  on. Hides for other reasons (moving, HDR on screen, no headroom) stay
  instant, as now.
- **Capture:** stopped while the effect is off and *playing* is false; the
  assertion poll keeps running (one IOKit call, no GPU). It starts when
  *playing* turns true and stays on through the hold and the fade.
- Status line: **영상 재생 대기 중** while waiting.

In **항상** the behaviour is exactly today's: the effect is wanted all the
time, the opacity is 1, and the capture runs whenever a window is selected.

Known limits:
- Muted video never turns the effect on (chosen).
- Another window of the same app playing while the selected one scrolls for
  over 2 s turns it on; it then stays until that playback stops.
- Apps that take no assertion while playing need 항상.
- The fade blends the processed picture with the window below by the
  overlay's opacity; midtones are already at SDR (midtone scale), so the
  blend mostly moves highlights.

## Components

Testable without a screen, in `HDRPlayerKit` (`Sources/HDRPlayer/WindowOverlay/VideoActivity.swift`):

| unit | does |
|---|---|
| `PlaybackAssertions.holds(_:pid:)` | given the dictionary `IOPMCopyAssertionsByProcess` returns (pid → assertion dictionaries), whether `pid` owns any assertion |
| `MotionMeter` | records capture frame times; `isMoving(at:)` = at least 15 in the last second |
| `VideoActivity` | the state machine: idle → entering (both signals, 2 s) → active → holding (5 s) → idle; `wantsEffect` (active or holding) and `wantsCapture` (playing, or wantsEffect); `always` mode is always active |
| `OverlayFade` | opacity ramping towards 0 or 1 at 1/0.4 s per second; `step(target:at:)` |
| `OverlayStateDecider` | new parameter `videoActive` and reason `.waitingForVideo`, checked after the tracker reasons and before HDR on screen |

In `HDRWindow`:
- `PlaybackAssertionSource`: calls `IOPMCopyAssertionsByProcess` and
  `PlaybackAssertions.holds`. If one call takes over 2 ms (measured during
  implementation), it runs off the main thread.
- `TargetWindow` gains the owning process id (`SCRunningApplication.processID`).
- `OverlayRenderer`:
  - each tick: poll at 2 Hz, update `VideoActivity`;
  - start or stop the capture from `wantsCapture`;
  - pass `videoActive = wantsEffect || fade.opacity > 0` to the decider;
  - set the overlay window's alpha from `OverlayFade` (target 1 while
    `wantsEffect`, else 0). The fade advances only while the overlay is
    shown, so the fade-in starts with the first shown frame (after the HDR
    check); it is reset to 0 when `VideoActivity` returns to idle, and is
    left alone by the other hides (moving, HDR on screen), so a window that
    was moved reappears at full opacity as now;
  - count captured frames in `MotionMeter`;
  - log phase changes with `--log`.
- `MenuBarController` and `HDRWindowApp`: the 켜는 조건 submenu and the
  defaults key; the status line text for `.waitingForVideo`.
- `SelfTest` sets 항상, so its measurements are unchanged.

## Tests (written first)

`HDRPlayerTests`, with injected times:
- `PlaybackAssertions`: owner pid with Safari's and Chrome's dictionaries →
  true; only another pid, or an assertion "Created for" the pid by
  runningboardd → false; empty → false.
- `MotionMeter`: 15 frames within one second moving, 14 not, old frames age
  out.
- `VideoActivity`:
  - playing and moving for 2 s → active; at 1.9 s still entering;
  - a 1.5 s playing blip with motion → never active;
  - motion without playing (scrolling) → never active;
  - active, then playing false → holding; after 5 s → idle;
  - playing returns at 4 s → active, never idle;
  - active with no motion (still scene) → stays active;
  - a break in motion during entering restarts the 2 s;
  - `always` → active from the start; `wantsCapture` true;
  - idle and not playing → `wantsCapture` false.
- `OverlayFade`: 0 → 1 in 0.4 s, reverses mid-way, clamps.
- `OverlayStateDecider`: `.waitingForVideo` ordering against the existing
  reasons; `videoActive` true → today's results unchanged.

Existing suites keep passing; the self-test's numbers do not change.

## Success criteria

Checked by the user on their Mac with `HDRWindow --log` running:
1. Safari YouTube, sound on: the effect appears within 3 s of pressing play.
2. Pause: it stays about 5 s, then fades out. Resuming within 5 s: no
   flicker.
3. Paused page, scrolling for 10 s: never on.
4. Ten thumbnail previews: never on.
5. Chrome: criteria 1 and 2.
6. Nothing playing: the log shows the capture stopped.

## Out of scope

- Muted video, motion-only detection.
- Restricting the effect to the video's rectangle.
- Detecting video in apps that take no assertion.
- Making the numbers settings.
