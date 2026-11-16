# HDRWindow video-only activation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** HDRWindow shows its effect on the selected window only while a video plays there (default), with 항상 as the old behaviour.

**Architecture:** Pure, screen-free units in `HDRPlayerKit` (`WindowOverlay/VideoActivity.swift`): an assertion matcher, a frame-rate meter, the activity state machine and an opacity ramp. `HDRWindow` feeds them from `IOPMCopyAssertionsByProcess` (2 Hz) and the capture callback, starts/stops the capture from `wantsCapture`, gates `OverlayStateDecider` with `videoActive`, and sets the overlay window's alpha.

**Tech Stack:** Swift 6 / SwiftPM, AppKit, ScreenCaptureKit, IOKit.pwr_mgt, XCTest.

**Spec:** `docs/superpowers/specs/2026-11-14-hdr-window-video-activation-design.md` (amends `2026-11-14-hdr-window-overlay-design.md`).

## Global Constraints

- Every swift build/test: `CLANG_MODULE_CACHE_PATH=$PWD/.build/clang-module-cache swift <build|test> --cache-path .swiftpm/cache --config-path .swiftpm/config --security-path .swiftpm/security`; `export TMPDIR=$PWD/.build/tmp/`.
- No installs or downloads outside the repo; search with `rg`.
- No git commits unless the user asks (the HDRWindow tree is still uncommitted as a whole).
- Constants (spec): on after **2 s** of both signals; hold **5 s**; fade **0.4 s**; moving = **≥ 15** complete frames in the last **1 s**; assertion poll **2 Hz**; off-main if one poll > **2 ms**.
- Defaults key `HDRWindowActivation`, values `"video"` (default) / `"always"`, HDRWindow's own domain.
- Menu copy: submenu **켜는 조건** with **영상 재생 중에만** / **항상**; status text **영상 재생 대기 중**.
- Matching: any assertion owned by the window's owning pid, any type; never runningboardd's "Created for PID" entries.
- In 항상 the behaviour and the self-test numbers are unchanged.

## Review Focus

1. **A window move while the capture is deliberately stopped** must not restart it: `syncRegion` creates a capture only when `wantsCapture`; the region is still recorded so the capture starts at the right place later (Task 4, manual check 6).
2. **Toggling 효과 끄기/켜기, choosing another window, or changing 켜는 조건** resets `VideoActivity` and the fade to idle/0, so no stale hold carries over (Task 2 test `testResetReturnsToIdle`; Task 4 wiring).
3. **Switching to 항상 while waiting** shows at full opacity with no fade (Task 3 test `testSnapToOne`; Task 4 sets it).
4. **`IOPMCopyAssertionsByProcess` failing** (non-success return or unexpected dictionary shape) reads as not playing, logged once, never a crash (Task 1 test `testMalformedDictionaryIsNotPlaying`).
5. **A pause during the 2 s entry** (playing drops for one poll) restarts the 2 s instead of turning on early (Task 2 test `testPlayingBreakDuringEntryRestarts`).

---

### Task 1: Assertion matcher and motion meter

**Files:**
- Create: `Sources/HDRPlayer/WindowOverlay/VideoActivity.swift`
- Test: `Tests/HDRPlayerTests/VideoActivityTests.swift`

**Interfaces:**
- Produces:
  - `public enum PlaybackAssertions { public static func holds(_ byProcess: [AnyHashable: Any], pid: Int32) -> Bool }` — `byProcess` is the bridged result of `IOPMCopyAssertionsByProcess` (keys `NSNumber` pid, values arrays of assertion dictionaries). True iff the entry for `pid` is a non-empty array.
  - `public struct MotionMeter { public init(window: TimeInterval = 1, minimumFrames: Int = 15); public mutating func record(at: TimeInterval); public func isMoving(at: TimeInterval) -> Bool; public mutating func reset() }`

- [ ] **Step 1: Write failing tests** in `VideoActivityTests` (XCTest, `@testable import HDRPlayerKit`), with dictionaries copied from the probe logs:
  - `testSafariOwnerHoldsPlayback`: `[NSNumber(15840): [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "com.apple.WebCore: HTMLMediaElement playback"]]]`, pid 15840 → true.
  - `testChromeOwnerHoldsPlayback`: pid 5381 with `NoDisplaySleepAssertion`/`Video Wake Lock` → true.
  - `testOtherPidOnly`: the runningboardd entry under pid 410 (name `...:WebKit Media Playback`, "Created for PID" 15840) and query pid 15840 → false.
  - `testEmptyIsNotPlaying`: `[:]` → false; `[NSNumber(15840): []]` → false.
  - `testMalformedDictionaryIsNotPlaying`: `[NSNumber(15840): "x"]` → false.
  - `testMotionThreshold`: 15 records at t = 0.00…0.98 (step 0.07) → `isMoving(at: 0.99)` true; 14 → false.
  - `testMotionAgesOut`: 30 records in [0, 0.5) → `isMoving(at: 1.6)` false.
- [ ] **Step 2: Run, expect FAIL** (types not defined): `… swift test … --filter VideoActivityTests`.
- [ ] **Step 3: Implement** both types in `VideoActivity.swift`. `MotionMeter` keeps a ring/array of times and drops those older than `window` on `record`.
- [ ] **Step 4: Run, expect PASS.**

### Task 2: `VideoActivity` state machine

**Files:**
- Modify: `Sources/HDRPlayer/WindowOverlay/VideoActivity.swift`
- Test: `Tests/HDRPlayerTests/VideoActivityTests.swift`

**Interfaces:**
- Consumes: nothing from Task 1 (inputs are plain Bools).
- Produces:
  - `public enum ActivationMode: String, Sendable { case video, always }`
  - `public enum VideoPhase: Equatable, Sendable { case idle, entering(since: TimeInterval), active, holding(since: TimeInterval), fadingOut(since: TimeInterval) }`
  - `public struct VideoActivity { public init(mode: ActivationMode, enterDelay: TimeInterval = 2, holdDelay: TimeInterval = 5, fadeDuration: TimeInterval = 0.4); public private(set) var phase: VideoPhase; public mutating func update(playing: Bool, moving: Bool, at: TimeInterval) -> VideoPhase; public var wantsEffect: Bool /* active or holding; always true in .always */; public func wantsCapture(playing: Bool) -> Bool /* playing || wantsEffect; true in .always */; public mutating func reset() }`

Transitions (`.video`): idle → entering(t) when playing && moving; entering → idle if either drops; entering → active once `t − since ≥ enterDelay`; active → holding(t) when !playing (motion ignored); holding → active when playing; holding → fadingOut(t) once `t − since ≥ holdDelay`; fadingOut → active when playing (the fade reverses); fadingOut → idle once `t − since ≥ fadeDuration`. `wantsEffect` is false in fadingOut. `.always`: phase is `.active` from init and on every update.

- [ ] **Step 1: Write failing tests** (times in seconds, updates every 0.1 s unless stated):
  - `testEntersAfterTwoSeconds`: playing+moving from 0 → phase `.entering` at 1.9, `.active` at 2.0.
  - `testPreviewBlipNeverActivates`: playing+moving 0…1.5, then playing false, moving true until 5 → never `.active`.
  - `testScrollWithoutPlayingNeverActivates`: moving only, 0…10 → always `.idle`.
  - `testPlayingBreakDuringEntryRestarts`: playing+moving 0…1.5, playing false at 1.6, true again from 1.7 → `.entering` at 3.6, `.active` at 3.7.
  - `testMotionBreakDuringEntryRestarts`: same with moving false at 1.6.
  - `testStillSceneStaysActive`: active at 2.0, then playing true, moving false until 20 → `.active` throughout.
  - `testPauseHoldsThenFadesThenIdles`: active, playing false from 10.0 → `.holding` at 10.0, still holding at 14.9, `.fadingOut` at 15.0 (`wantsEffect` false), `.idle` at 15.4; `wantsEffect` true while holding.
  - `testResumeDuringFade`: playing false 10.0…15.1, true at 15.2 → `.active`, never idle.
  - `testResumeDuringHold`: playing false 10.0…13.9, true at 14.0 → `.active`, never idle.
  - `testAlwaysMode`: `.always` → `.active` and `wantsEffect`/`wantsCapture(playing: false)` true with any inputs.
  - `testCaptureWantedOnlyWhenPlayingOrEffect`: idle, `wantsCapture(playing: false)` false, `wantsCapture(playing: true)` true.
  - `testResetReturnsToIdle`: active → `reset()` → `.idle`, `wantsEffect` false.
- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** `ActivationMode`, `VideoPhase`, `VideoActivity`.
- [ ] **Step 4: Run, expect PASS.**

### Task 3: `OverlayFade` and the decider reason

**Files:**
- Modify: `Sources/HDRPlayer/WindowOverlay/VideoActivity.swift` (fade), `Sources/HDRPlayer/WindowOverlay/OverlayState.swift`
- Modify: existing call sites of `OverlayStateDecider.decide` (tests in `Tests/HDRPlayerTests/WindowOverlayStateTests.swift`, `Sources/HDRWindow/OverlayRenderer.swift:254`)
- Test: `VideoActivityTests.swift`, `WindowOverlayStateTests.swift`

**Interfaces:**
- Produces:
  - `public struct OverlayFade { public init(duration: TimeInterval = 0.4); public private(set) var opacity: Float /* starts 0 */; public mutating func step(target: Float, at: TimeInterval) -> Float; public mutating func snap(to: Float) }` — moves `opacity` toward `target` by `elapsed / duration` since the previous `step` (first call after `snap`/init uses elapsed 0), clamped to 0…1.
  - `OverlayOffReason.waitingForVideo`; `OverlayStateDecider.decide(enabled:hasPermission:error:tracker:videoActive:hdrPresent:hdrChecked:displayHeadroom:)` — `videoActive: Bool` checked after the tracker cases, before `hdrPresent`; false → `.off(.waitingForVideo)`.

- [ ] **Step 1: Write failing tests:**
  - `testFadeRampsUpInPointFourSeconds`: step(target 1) at 0, 0.2 → 0.5 (±0.01), 0.4 → 1.0, 0.6 → 1.0.
  - `testFadeReversesMidway`: up to 0.5 at 0.2, then target 0 at 0.3 → 0.25.
  - `testSnapToOne`: `snap(to: 1)` → opacity 1; next step(target 1) stays 1.
  - In `WindowOverlayStateTests`: `testWaitingForVideoReason` (videoActive false, tracking, no HDR → `.off(.waitingForVideo)`); `testTrackerReasonsWinOverWaiting` (moving + videoActive false → `.off(.moving)`); `testVideoActiveKeepsOldResults` (existing expectations with `videoActive: true`, update existing calls to pass it).
- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** `OverlayFade`, the reason and the parameter; update every `decide` call site.
- [ ] **Step 4: Run the whole `HDRPlayerTests` suite, expect PASS** (151 + new).

### Task 4: Wire it into HDRWindow

**Files:**
- Create: `Sources/HDRWindow/PlaybackAssertionSource.swift`
- Modify: `Sources/HDRWindow/WindowListSource.swift` (`TargetWindow.pid: pid_t` from `app.processID`), `Sources/HDRWindow/OverlayRenderer.swift`, `Sources/HDRWindow/OverlayWindow.swift` (`var alpha: CGFloat` → `window.alphaValue`), `Sources/HDRWindow/HDRWindowApp.swift`, `Sources/HDRWindow/MenuBarController.swift`, `Sources/HDRWindow/SelfTest.swift`

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: `enum PlaybackAssertionSource { static func isPlaying(pid: pid_t) -> Bool }` (calls `IOPMCopyAssertionsByProcess`, `takeRetainedValue()`, bridges to `[AnyHashable: Any]`, `PlaybackAssertions.holds`; non-success → false). `OverlayRenderer.activationMode: ActivationMode` (setter resets activity and fade; `.always` snaps fade to 1). `HDRWindowApp.activationMode` persisted under `HDRWindowActivation`.

- [ ] **Step 1: Measure the poll.** Time 100 calls of `PlaybackAssertionSource.isPlaying` in `SelfTest` output (median ms). If > 2 ms, poll on a utility queue and hand the Bool to the main thread; otherwise poll on the tick.
- [ ] **Step 2: Renderer wiring** in `tick`:
  - at 2 Hz: `playing = PlaybackAssertionSource.isPlaying(pid: target.pid)`;
  - `activity.update(playing:moving: motion.isMoving(at: now), at: now)`; log phase changes;
  - capture: if `activity.wantsCapture(playing:)` and no capture → let `syncRegion` create it (gate the creation branch on a `captureWanted` flag); if not wanted and a capture exists → stop it, `lastFrame = nil`, `presence.resetCheck()`, `motion.reset()`. `syncRegion` keeps recording `region` while not wanted;
  - `videoActive = activity.wantsEffect || fade.opacity > 0` into `decide`;
  - when showing: `overlay.alpha = fade.step(target: activity.wantsEffect ? 1 : 0, at: now)`; when it reaches 0 with `!wantsEffect` → `hideOverlay()`. Other hides leave the fade alone. If the overlay is hidden for another reason when the activity reaches idle, `fade.snap(to: 0)` so the next showing fades in;
  - in `captured(...)`: `motion.record(at: CACurrentMediaTime())`;
  - `start(target:)`, `enabled` changes and `activationMode` changes: `activity.reset()`, `fade.snap(to: mode == .always ? 1 : 0)`, `motion.reset()`.
- [ ] **Step 3: App and menu:** `HDRWindowApp.activationMode` (default `.video`), applied to the renderer at launch and on change; submenu **켜는 조건** (영상 재생 중에만 / 항상, checked); `statusLine()` case `.waitingForVideo` → "영상 재생 대기 중". `SelfTest.run` sets `.always` before measuring.
- [ ] **Step 4: Build and test:** release build of `HDRWindow`, full `HDRPlayerTests` and `HDRCoreTests`; expect PASS. Rebuild the app with `scripts/make-hdrwindow-app.sh`.
- [ ] **Step 5: Self-test unchanged:** `HDRWindow.app/Contents/MacOS/HDRWindow --self-test .build/tmp/hdrwindow-selftest-video.json`; criteria 1–5 pass as before, and the poll median from Step 1 is in the output.

### Task 5: Check by eye with the user

- [ ] **Step 1:** Launch `HDRWindow --log .build/tmp/hdrwindow-video.log`, select the Safari YouTube window, 켜는 조건 = 영상 재생 중에만.
- [ ] **Step 2:** Walk the user through spec success criteria 1–6 (play ≤ 3 s on; pause ~5 s then fade; scroll 10 s paused never on; 10 thumbnail previews never on; Chrome 1–2; idle log shows the capture stopped). Read the log for phase changes and capture start/stop.
- [ ] **Step 3:** Add a short "켜는 조건" paragraph to the HDRWindow section of `README.md`, and report the results in Korean.
