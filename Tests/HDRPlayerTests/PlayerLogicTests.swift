import AVFoundation
import CoreMedia
import CoreGraphics
import CoreVideo
import HDRCore
import XCTest
import Metal
@testable import HDRPlayerKit

final class PlayerLogicTests: XCTestCase {
    func testAspectFitPreservesAspectRatioAndCenters() {
        let geometry = AspectFitGeometry(
            sourceSize: CGSize(width: 1920, height: 1080),
            drawableSize: CGSize(width: 1000, height: 1000)
        )
        XCTAssertEqual(geometry.destinationRect.size.width, 1000, accuracy: 0.001)
        XCTAssertEqual(geometry.destinationRect.size.height, 562.5, accuracy: 0.001)
        XCTAssertEqual(geometry.destinationRect.origin.y, 218.75, accuracy: 0.001)
        XCTAssertEqual(geometry.normalizedRect.origin.y, 0.21875, accuracy: 0.001)
    }

    func testTrackTransformOrientationSwapsPortraitDimensions() {
        XCTAssertEqual(
            VideoTransformResolver.orientation(for: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)),
            .rotate90
        )
        XCTAssertEqual(
            VideoOrientation.rotate90.displaySize(for: CGSize(width: 1920, height: 1080)),
            CGSize(width: 1080, height: 1920)
        )
    }

    func testTrackTransformPreservesHorizontalVerticalAndRotatedMirrors() {
        XCTAssertEqual(
            VideoTransformResolver.orientation(for: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 1920, ty: 0)),
            .mirrorX
        )
        XCTAssertEqual(
            VideoTransformResolver.orientation(for: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 1080)),
            .mirrorY
        )
        let rotatedMirror = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        let resolved = VideoTransformResolver.orientation(for: rotatedMirror)
        XCTAssertTrue(resolved.mirroredX || resolved.mirroredY)
        XCTAssertTrue(resolved.swapsDimensions)

        let point = VideoOrientation.mirrorX.sourcePoint(forDisplayPoint: CGPoint(x: 0.2, y: 0.3))
        XCTAssertEqual(point.x, 0.8, accuracy: 0.000_001)
        XCTAssertEqual(point.y, 0.3, accuracy: 0.000_001)
    }

    func testTrackTransformResolvesEveryRotationAndReflectionBasis() {
        func matrix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGAffineTransform {
            CGAffineTransform(a: a, b: b, c: c, d: d, tx: 0, ty: 0)
        }
        let cases: [(VideoOrientation, CGAffineTransform)] = [
            (.identity, matrix(1, 0, 0, 1)),
            (.rotate90, matrix(0, 1, -1, 0)),
            (.rotate180, matrix(-1, 0, 0, -1)),
            (.rotate270, matrix(0, -1, 1, 0)),
            (.mirrorX, matrix(-1, 0, 0, 1)),
            (.mirrorY, matrix(1, 0, 0, -1)),
            (.rotate90MirrorX, matrix(0, 1, 1, 0)),
            (.rotate90MirrorY, matrix(0, -1, -1, 0)),
            // These four affine matrices are equivalent to an earlier
            // canonical basis element; the resolver intentionally returns
            // that canonical decomposition because tx/ty are not orientation
            // bits.
            (.mirrorY, matrix(1, 0, 0, -1)),
            (.mirrorX, matrix(-1, 0, 0, 1)),
            (.rotate90MirrorY, matrix(0, -1, -1, 0)),
            (.rotate90MirrorX, matrix(0, 1, 1, 0))
        ]
        for (expected, transform) in cases {
            XCTAssertEqual(VideoTransformResolver.orientation(for: transform), expected)
        }
    }

    func testFrameSelectorSuppressesDuplicatesAndResetsAfterSeek() {
        var selector = FrameTimestampSelector()
        let target = CMTime(value: 0, timescale: 120)
        let first = CMTime(value: 0, timescale: 30)
        XCTAssertEqual(selector.decide(frameTime: first, targetTime: target), .process)
        XCTAssertEqual(selector.decide(frameTime: first, targetTime: CMTime(value: 1, timescale: 120)), .reuse)
        selector.reset()
        XCTAssertEqual(selector.decide(frameTime: first, targetTime: target), .process)
    }

    func testFrameSelectorDropsAnAlreadyLateVFRFrame() {
        var selector = FrameTimestampSelector(lateTolerance: CMTime(value: 1, timescale: 120))
        let target = CMTime(value: 120, timescale: 30)
        let late = CMTime(value: 0, timescale: 30)
        XCTAssertEqual(selector.decide(frameTime: late, targetTime: target, dropIfLate: true), .lateDrop)
    }

    func testPausedSeekRedrawGateRejectsLateCompletions() {
        var gate = PlaybackSeekRedrawGate()
        let seekA = gate.begin()
        let seekB = gate.begin()
        let seekC = gate.begin()
        XCTAssertFalse(gate.accepts(completionFor: seekA))
        XCTAssertFalse(gate.accepts(completionFor: seekB))
        XCTAssertTrue(gate.accepts(completionFor: seekC))
    }

    func testPausedSeekCoordinatorPresentsOnlyTheLatestCompletedSeek() {
        var coordinator = PlaybackSeekRedrawCoordinator()
        let seekA = coordinator.begin(wasPlaying: false)
        let seekB = coordinator.begin(wasPlaying: false)

        XCTAssertNil(coordinator.complete(token: seekA, succeeded: true))
        let action = coordinator.complete(token: seekB, succeeded: true)
        XCTAssertEqual(
            action,
            PlaybackSeekRedrawAction(
                generation: seekB,
                requestMediaDataChange: true,
                requestRedraw: true,
                resumePlayback: false
            )
        )
        XCTAssertNil(coordinator.complete(token: seekB, succeeded: true))
    }

    func testPlayingSeekResumesOnlyAfterOneFreshFrameRedrawRequest() {
        var coordinator = PlaybackSeekRedrawCoordinator()
        let seek = coordinator.begin(wasPlaying: true)
        XCTAssertNil(coordinator.complete(token: seek, succeeded: false))
        XCTAssertNil(coordinator.complete(token: seek, succeeded: true))

        let retry = coordinator.begin(wasPlaying: true)
        let action = coordinator.complete(token: retry, succeeded: true)
        XCTAssertEqual(action?.generation, retry)
        XCTAssertTrue(action?.requestMediaDataChange == true)
        XCTAssertTrue(action?.requestRedraw == true)
        XCTAssertTrue(action?.resumePlayback == true)

        coordinator.invalidate()
        XCTAssertNil(coordinator.complete(token: retry, succeeded: true))
    }

    func testTheSeeksOwnOutputFlushKeepsTheResume() {
        var coordinator = PlaybackSeekRedrawCoordinator()
        let seek = coordinator.begin(wasPlaying: true)
        coordinator.outputFlushed()
        XCTAssertEqual(coordinator.complete(token: seek, succeeded: true)?.resumePlayback, true)
        // With no seek pending, a flush is a discontinuity: nothing to complete.
        coordinator.outputFlushed()
        XCTAssertNil(coordinator.complete(token: seek, succeeded: true))
    }

    func testTwentyFourFPSSourceIsNotProcessedAtOneHundTwentyHz() {
        var selector = FrameTimestampSelector()
        var processed = 0
        var reused = 0
        for tick in 0..<120 {
            let target = CMTime(value: Int64(tick), timescale: 120)
            let sourceFrame = Int(floor(Double(tick) * 24.0 / 120.0))
            let sourceTime = CMTime(value: Int64(sourceFrame), timescale: 24)
            switch selector.decide(frameTime: sourceTime, targetTime: target) {
            case .process: processed += 1
            case .reuse: reused += 1
            case .lateDrop: break
            }
        }
        XCTAssertEqual(processed, 24)
        XCTAssertEqual(reused, 96)
    }

    func testDisplayPolicyUsesHeadroomAndSafeSDRFallback() throws {
        let base = try HDRConfiguration.hdr.validated()
        let hdr = DisplayCapabilities(
            screenName: "HDR",
            potentialHeadroom: 4,
            currentHeadroom: 2,
            referenceHeadroom: 1,
            refreshRate: 120
        )
        let hdrConfig = hdr.configuration(for: base)
        XCTAssertEqual(hdrConfig.masteringHeadroom, base.masteringHeadroom, accuracy: 0.001)
        XCTAssertGreaterThan(hdrConfig.highlightStrength, 0)

        let sdr = DisplayCapabilities(
            screenName: "SDR",
            potentialHeadroom: 1,
            currentHeadroom: 1,
            referenceHeadroom: 1,
            refreshRate: 60
        )
        let sdrConfig = sdr.configuration(for: base)
        XCTAssertEqual(sdrConfig.masteringHeadroom, base.masteringHeadroom, accuracy: 0.001)
        XCTAssertEqual(sdrConfig.highlightStrength, 0, accuracy: 0.001)
        XCTAssertEqual(sdrConfig.shadowProtection, 0, accuracy: 0.001)
        XCTAssertFalse(sdr.isActivelyUsingEDR)

        let activation = DisplayCapabilities(
            screenName: "HDR activation",
            potentialHeadroom: 2,
            currentHeadroom: 1,
            referenceHeadroom: 1,
            refreshRate: 60
        )
        XCTAssertFalse(activation.isActivelyUsingEDR)
        XCTAssertEqual(activation.usableHeadroom, 1, accuracy: 0.001)
        XCTAssertFalse(activation.presentsExtendedBT2020)
        XCTAssertEqual(
            DisplayCapabilities.colorSpace(
                forEDR: activation.presentsExtendedBT2020
            )?.name as String?,
            CGColorSpace.extendedLinearSRGB as String
        )
        XCTAssertTrue(hdr.presentsExtendedBT2020)
        XCTAssertEqual(
            DisplayCapabilities.colorSpace(forEDR: hdr.presentsExtendedBT2020)?.name as String?,
            CGColorSpace.extendedLinearITUR_2020 as String
        )
    }

    func testCLIParserAcceptsUnicodeAndSpacesAndPattern() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/한국 영상.mp4", "--preset", "vivid", "--debug", "--play-for", "5"
        ])
        XCTAssertEqual(options.inputURL?.path, "/tmp/한국 영상.mp4")
        XCTAssertEqual(options.preset, "vivid")
        XCTAssertTrue(options.debug)
        XCTAssertEqual(options.playFor ?? 0, 5, accuracy: 0.001)

        let pattern = try PlayerOptions.parse(arguments: ["HDRPlayer", "--edr-test-pattern"])
        XCTAssertTrue(pattern.edrTestPattern)
        XCTAssertNil(pattern.inputURL)
    }

    func testCLIParserAcceptsNormalizedDiagnosticROI() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--diagnostic-roi", "0.40,0.18,0.22,0.31"
        ])
        XCTAssertTrue(options.debug)
        XCTAssertEqual(options.diagnosticROI, HDRDiagnosticROI(x: 0.40, y: 0.18, width: 0.22, height: 0.31))
    }

    func testCLIParserAcceptsV6DevelopmentCandidateAndControlledMode() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "v6-candidate-bandlimited-045", "--controlled-v6", "--debug"
        ])
        XCTAssertEqual(options.v6Candidate, .bandLimited045)
        XCTAssertEqual(options.preset, "v6-candidate-bandlimited-045")
        XCTAssertTrue(options.controlledV6)
        let configuration = try options.baseConfiguration()
        XCTAssertEqual(configuration.toneCurveRevision, .sceneRelativeV6Candidate)
        XCTAssertEqual(configuration.developmentLowMidFadePosition, 0.45, accuracy: 0)
        XCTAssertEqual(configuration.developmentLowMidStrength, 0.08, accuracy: 0)
    }

    func testCLIParserRejectsOutOfBoundsDiagnosticROI() {
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--diagnostic-roi", "0.90,0.10,0.20,0.20"
        ])) { error in
            XCTAssertEqual(error as? HDRPlayerCLIError, .invalidROI("0.90,0.10,0.20,0.20"))
        }
    }

    func testQuickABPresetConfigurationsAreExact() {
        XCTAssertEqual(HDRABPreset.calibratedV2.configuration, HDRConfiguration.calibratedV2)
        XCTAssertEqual(HDRABPreset.calibratedV4.configuration, HDRConfiguration.calibratedV4)
        XCTAssertNotEqual(HDRABPreset.calibratedV2.configuration, HDRABPreset.calibratedV4.configuration)
    }

    @MainActor
    func testQuickABToggleSwitchesV2AndV4WithoutReplacingThePlayer() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(
            url: nil,
            configuration: .calibratedV4,
            device: device
        )
        let player = controller.player
        XCTAssertEqual(controller.activeABPreset, .calibratedV4)
        XCTAssertEqual(controller.processor.configuration, .calibratedV4)
        XCTAssertEqual(controller.toggleABPreset(), .calibratedV2)
        XCTAssertEqual(controller.activeABPreset, .calibratedV2)
        XCTAssertEqual(controller.processor.configuration, .calibratedV2)
        XCTAssertTrue(player === controller.player)
        XCTAssertEqual(controller.toggleABPreset(), .calibratedV4)
        XCTAssertEqual(controller.activeABPreset, .calibratedV4)
        XCTAssertEqual(controller.processor.configuration, .calibratedV4)
    }

    /// O after B/6/7: the base configuration (for example the SDR original)
    /// must replace the quick A/B preset on screen.
    @MainActor
    func testBaseConfigurationReplacesAQuickPreset() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        var original = HDRConfiguration.calibratedV4
        original.highlightStrength = 0
        for enterQuickMode: (PlaybackController) -> Void in [
            { _ = $0.toggleABPreset() }, { _ = $0.toggleV6Preset() }, { _ = $0.toggleV62Preset() },
        ] {
            let controller = try PlaybackController(url: nil, configuration: .calibratedV4, device: device)
            enterQuickMode(controller)
            XCTAssertGreaterThan(controller.processor.configuration.highlightStrength, 0)
            XCTAssertTrue(controller.setBaseConfiguration(original))
            XCTAssertEqual(controller.processor.configuration.highlightStrength, 0)
            XCTAssertEqual(controller.activeABPreset, .calibratedV4)
            XCTAssertFalse(controller.activeV6PresetIsOn)
            XCTAssertFalse(controller.activeV62PresetIsOn)
        }
    }

    /// A controlled comparison shows its own fixed presets, so a base
    /// configuration cannot be shown and the caller is told.
    @MainActor
    func testBaseConfigurationIsRefusedDuringControlledComparison() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        var original = HDRConfiguration.calibratedV4
        original.highlightStrength = 0
        let controller = try PlaybackController(
            url: nil, configuration: .calibratedV4, device: device, controlledAB: true
        )
        XCTAssertFalse(controller.setBaseConfiguration(original))
    }

    @MainActor
    func testControlledABToggleChangesPresentationSourceOnly() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(
            url: nil,
            configuration: .calibratedV4,
            device: device,
            controlledAB: true
        )
        XCTAssertTrue(controller.controlledComparisonEnabled)
        XCTAssertEqual(controller.processor.configuration, .calibratedV4)
        XCTAssertEqual(controller.toggleABPreset(), .calibratedV2)
        XCTAssertEqual(controller.processor.configuration, .calibratedV4)
        XCTAssertEqual(controller.toggleABPreset(), .calibratedV4)
        XCTAssertEqual(controller.processor.configuration, .calibratedV4)
    }

    @MainActor
    func testQuickV6ToggleKeepsPlayerAndV4ProductionProcessor() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(
            url: nil,
            configuration: .calibratedV4,
            device: device,
            v6Candidate: .bandLimited045
        )
        let player = controller.player
        XCTAssertEqual(controller.activePresetName, "calibrated-v4")
        XCTAssertEqual(controller.toggleV6Preset(), "v6-candidate-bandlimited-045")
        XCTAssertEqual(controller.processor.configuration.toneCurveRevision, .sceneRelativeV6Candidate)
        XCTAssertTrue(controller.activeV6PresetIsOn)
        XCTAssertTrue(player === controller.player)
        XCTAssertEqual(controller.toggleV6Preset(), "calibrated-v4")
        XCTAssertEqual(controller.processor.configuration, HDRConfiguration.calibratedV4)
        XCTAssertFalse(controller.activeV6PresetIsOn)
    }

    func testV62CandidatePresetIsSelectableWithoutCreatingProductionPreset() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset",
            HDRV62ToneCurveCandidate.adaptiveCombined.rawValue
        ])
        let configuration = try options.baseConfiguration()
        XCTAssertEqual(options.v62Candidate, HDRV62ToneCurveCandidate.adaptiveCombined)
        XCTAssertEqual(configuration.toneCurveRevision, HDRToneCurveRevision.sceneAdaptiveV62Candidate)
        XCTAssertEqual(configuration.paperWhiteNits, HDRConfiguration.calibratedV4.paperWhiteNits)
        XCTAssertEqual(configuration.highlightStrength, HDRConfiguration.calibratedV4.highlightStrength)
        XCTAssertTrue(PlayerOptions.usage.contains(HDRV62ToneCurveCandidate.adaptiveCombined.rawValue))
    }

    @MainActor
    func testQuickV62ToggleKeepsPlayerAndV4AsTheOffEndpoint() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(
            url: nil,
            configuration: .calibratedV4,
            device: device,
            v62Candidate: .adaptiveHighlight
        )
        let player = controller.player
        XCTAssertEqual(controller.activePresetName, HDRABPreset.calibratedV4.rawValue)
        XCTAssertEqual(controller.toggleV62Preset(), HDRV62ToneCurveCandidate.adaptiveHighlight.rawValue)
        XCTAssertEqual(controller.processor.configuration.toneCurveRevision, .sceneAdaptiveV62Candidate)
        XCTAssertTrue(controller.activeV62PresetIsOn)
        XCTAssertTrue(player === controller.player)
        XCTAssertEqual(controller.toggleV62Preset(), HDRABPreset.calibratedV4.rawValue)
        XCTAssertEqual(controller.processor.configuration, HDRConfiguration.calibratedV4)
        XCTAssertFalse(controller.activeV62PresetIsOn)
    }

    @MainActor
    func testBlindABDisablesNamedToggles() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(url: nil, configuration: .calibratedV4, device: device)
        XCTAssertNil(controller.blindLabel)
        var options = PlayerOptions(preset: "calibrated-v10-youtube")
        options.areaHighlights = .weak
        let blind = try options.baseConfiguration()
        XCTAssertTrue(controller.showBlindPreset(blind, label: "A"))
        XCTAssertEqual(controller.blindLabel, "A")
        XCTAssertEqual(controller.activePresetName, "A")
        XCTAssertEqual(controller.processor.diagnosticPresetLabel, "A")
        let shown = controller.processor.configuration
        XCTAssertEqual(shown.highlightAreaAwareness, HDRAreaHighlights.weak.strength, "player settings stay as set")

        // B, 6 and 7 would show a named preset: they change nothing.
        _ = controller.toggleABPreset()
        XCTAssertEqual(controller.processor.configuration, shown)
        XCTAssertEqual(controller.toggleV6Preset(), "A")
        XCTAssertFalse(controller.activeV6PresetIsOn)
        XCTAssertEqual(controller.toggleV62Preset(), "A")
        XCTAssertFalse(controller.activeV62PresetIsOn)
        XCTAssertEqual(controller.processor.configuration, shown)
        XCTAssertEqual(controller.activePresetName, "A")

        // Switching keeps the blind label on every path.
        XCTAssertTrue(controller.showBlindPreset(try PlayerOptions(preset: "calibrated-v9-youtube").baseConfiguration(), label: "B"))
        XCTAssertEqual(controller.activePresetName, "B")
        XCTAssertEqual(controller.processor.diagnosticPresetLabel, "B")
        controller.setBaseConfiguration(shown)
        XCTAssertEqual(controller.processor.diagnosticPresetLabel, "B")

        // Keys while a session is active.
        XCTAssertEqual(BlindABKeyAction(keyCode: 7), .switchPreset)
        XCTAssertEqual(BlindABKeyAction(keyCode: 18), .verdict(.aBetter))
        XCTAssertEqual(BlindABKeyAction(keyCode: 19), .verdict(.bBetter))
        XCTAssertEqual(BlindABKeyAction(keyCode: 29), .verdict(.same))
        XCTAssertEqual(BlindABKeyAction(keyCode: 83), .verdict(.aBetter), "numpad 1")
        XCTAssertEqual(BlindABKeyAction(keyCode: 84), .verdict(.bBetter), "numpad 2")
        XCTAssertEqual(BlindABKeyAction(keyCode: 82), .verdict(.same), "numpad 0")
        // B, 6, 7 name presets; Y would change the decode, under which both
        // presets resolve to the same one.
        for disabled: UInt16 in [11, 22, 26, 16] {
            XCTAssertEqual(BlindABKeyAction(keyCode: disabled), .disabled)
        }
        for passThrough: UInt16 in [49, 123, 124, 3, 31, 2] {
            XCTAssertNil(BlindABKeyAction(keyCode: passThrough))
        }
    }

    /// The decode is fixed for a blind session: under any non-YouTube decode
    /// both presets resolve to calibrated-v5, so A and B would be the same.
    @MainActor
    func testBlindABLocksTheDecode() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blind-ab-app-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let pair = BlindABPair(first: "calibrated-v10-youtube", second: "calibrated-v9-youtube")
        var options = PlayerOptions()
        options.blindAB = pair
        options.blindABSeed = 5
        options.blindABLog = directory.path
        let store = InMemorySettingsStore()
        let app = HDRPlayerApplication(options: options, documentMode: true, settingsStore: store)
        XCTAssertTrue([pair.first, pair.second].contains(app.options.preset))
        let preset = app.options.preset

        app.applySDRTransfer(.bt709InverseOETFShadowToe)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        app.toggleYouTubeDecode(nil)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        app.applySharedSettings(SharedPlayerSettingsValues(
            preset: "calibrated-v6-youtube", sdrTransfer: .bt709InverseOETFSceneLinear,
            skinProtection: .on, areaHighlights: .weak
        ))
        XCTAssertEqual(app.options.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(app.options.preset, preset)
        XCTAssertEqual(app.options.skinProtection, .on, "other shared settings still apply")
        XCTAssertNil(store.string(forKey: HDRPlayerApplication.sdrTransferDefaultsKey))
        XCTAssertNil(store.string(forKey: HDRPlayerApplication.presetDefaultsKey))
    }

    @MainActor
    func testControlledV6ToggleChangesPresentationSourceOnly() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let controller = try PlaybackController(
            url: nil,
            configuration: .calibratedV4,
            device: device,
            controlledV6: true,
            v6Candidate: .bandLimited035
        )
        XCTAssertTrue(controller.controlledComparisonEnabled)
        XCTAssertTrue(controller.controlledV6ComparisonEnabled)
        XCTAssertEqual(controller.processor.configuration, HDRConfiguration.calibratedV4)
        XCTAssertEqual(controller.toggleV6Preset(), "v6-candidate-bandlimited-035")
        XCTAssertEqual(controller.processor.configuration, HDRConfiguration.calibratedV4)
        XCTAssertEqual(controller.toggleV6Preset(), "calibrated-v4")
        XCTAssertEqual(controller.processor.configuration, HDRConfiguration.calibratedV4)
    }

    func testCalibratedV1PresetIsSelectableAndValid() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v1"
        ])
        let configuration = try options.baseConfiguration()
        XCTAssertEqual(options.preset, "calibrated-v1")
        XCTAssertEqual(configuration.highlightStrength, 0.7680667, accuracy: 0.000001)
        XCTAssertEqual(configuration.contrastStrength, 0.72261286, accuracy: 0.000001)
        XCTAssertTrue(configuration.peakNits > configuration.paperWhiteNits)
    }

    func testCalibratedV2PresetIsSelectableAndValid() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v2"
        ])
        let configuration = try options.baseConfiguration()
        XCTAssertEqual(options.preset, "calibrated-v2")
        XCTAssertEqual(configuration, playerDecode(HDRConfiguration.calibratedV2))
        XCTAssertEqual(
            configuration.masteringHeadroom,
            configuration.peakNits / configuration.paperWhiteNits,
            accuracy: 0.000_01
        )
    }

    func testCalibratedV4PresetIsSelectableWithExactProductionValues() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v4"
        ])
        let configuration = try options.baseConfiguration()

        XCTAssertEqual(options.preset, "calibrated-v4")
        XCTAssertTrue(PlayerOptions.usage.contains("calibrated-v4"))
        XCTAssertEqual(configuration.paperWhiteNits, 190)
        XCTAssertEqual(configuration.peakNits, 1008.6863)
        XCTAssertEqual(configuration.highlightStrength, 0.6208221)
        XCTAssertEqual(configuration.contrastStrength, 0.90542316)
        XCTAssertEqual(configuration.saturationCompensation, 0.43140942)
        XCTAssertEqual(configuration.shadowProtection, 0.4755874)
        XCTAssertEqual(configuration.temporalStability, 0.7308984)
        XCTAssertEqual(configuration.outputMode, .edr)
        XCTAssertEqual(configuration.toneCurveRevision, .sceneRelativeV4)
        XCTAssertEqual(configuration.sceneHistogramStrategy, .linear64)
        XCTAssertEqual(configuration.masteringHeadroom, 5.308875)
        XCTAssertEqual(configuration, playerDecode(HDRConfiguration.calibratedV4))
        XCTAssertEqual(try configuration.validated(), configuration)
    }

    func testPlayerOptionsDefaultsToCalibratedV10YouTube() throws {
        let options = PlayerOptions()
        XCTAssertEqual(options.preset, "calibrated-v10-youtube")
        XCTAssertEqual(PlayerOptions.defaultPreset, "calibrated-v10-youtube")

        let parsed = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        XCTAssertEqual(parsed.preset, "calibrated-v10-youtube")
        XCTAssertEqual(try parsed.baseConfiguration(), playerDecode(HDRConfiguration.calibratedV10YouTube))
        let v5 = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v5"])
        XCTAssertEqual(try v5.baseConfiguration(), playerDecode(HDRConfiguration.calibratedV5))
        let previous = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v4"])
        XCTAssertEqual(try previous.baseConfiguration(), playerDecode(HDRConfiguration.calibratedV4))
    }

    func testRejectedV3CandidateIsExplicitlySelectableButDoesNotReplaceV4() throws {
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v3-candidate"
        ])
        let configuration = try options.baseConfiguration()
        XCTAssertEqual(configuration, playerDecode(HDRConfiguration.calibratedV3Candidate))
        XCTAssertEqual(configuration.toneCurveRevision, .shadowProtectedV3)
        XCTAssertNotEqual(configuration, HDRConfiguration.calibratedV2)
        XCTAssertNotEqual(configuration, HDRConfiguration.calibratedV4)
    }

    func testMasteringAndPhysicalDisplayHeadroomStaySeparated() throws {
        let base = HDRConfiguration.calibratedV2
        let capabilities = DisplayCapabilities(
            screenName: "M2 panel", potentialHeadroom: 2, currentHeadroom: 1.44,
            referenceHeadroom: 1, refreshRate: 60
        )
        let runtime = capabilities.configuration(for: base)
        XCTAssertEqual(runtime.masteringHeadroom, 4.8668838, accuracy: 0.000_01)
        XCTAssertEqual(capabilities.displayState.usableHeadroom, 1.44, accuracy: 0.000_01)
    }

    func testEDRMapperDoesNotIncreaseLuminanceAtOrBelowReferenceWhite() {
        for input: Float in [0, 0.01, 0.25, 0.5, 0.99, 1] {
            XCTAssertEqual(
                EDRDisplayMapper.mapLuminance(
                    input,
                    masteringHeadroom: HDRConfiguration.calibratedV4.masteringHeadroom,
                    displayHeadroom: 1.5
                ),
                input,
                accuracy: 0
            )
        }
    }

    func testStartupMetricsAndSourceUnavailableReasonsAreOrderedAndAggregated() {
        let metrics = PlayerMetrics()
        metrics.markAppLaunch()
        metrics.markPlayerCreated()
        metrics.markPrepareCalled()
        metrics.markReadyToPlay()
        metrics.markPlaybackStarted()
        metrics.recordDisplayCallback()
        metrics.markFirstPixelBufferAvailable()
        metrics.markFirstPixelBufferCopied()
        metrics.recordProcessedFrame()
        metrics.markFirstHDRProcessedFrame()
        metrics.recordPresentedFrame()
        metrics.markFirstDrawablePresented()
        metrics.markFirstNonBlackPresentedFrame()
        metrics.recordSourceUnavailable(reason: .noNewPixelBuffer)
        metrics.recordSourceUnavailable(reason: .copyPixelBufferFailed)
        let snapshot = metrics.snapshot()

        XCTAssertTrue(snapshot.startup.timestampsAreOrdered)
        XCTAssertNotNil(snapshot.startup.playToFirstPixelBuffer)
        XCTAssertNotNil(snapshot.startup.playToFirstProcessedFrame)
        XCTAssertNotNil(snapshot.startup.playToFirstPresentedFrame)
        XCTAssertEqual(snapshot.sourceUnavailableFrames, 2)
        XCTAssertEqual(snapshot.sourceUnavailableBreakdown.noNewPixelBuffer, 1)
        XCTAssertEqual(snapshot.sourceUnavailableBreakdown.copyPixelBufferFailed, 1)
    }

    func testEDRMapperIsFiniteMonotonicAndPreservesReferenceWhite() {
        let mastering: Float = 4.8668838
        let inputs: [Float] = [0.25, 0.5, 1, 1.5, 2, 3, 4, mastering]
        for display: Float in [1.1, 1.25, 1.5, 2] {
            let outputs = inputs.map {
                EDRDisplayMapper.mapLuminance($0, masteringHeadroom: mastering, displayHeadroom: display)
            }
            XCTAssertEqual(outputs[2], 1, accuracy: 0.000_001)
            XCTAssertTrue(outputs.allSatisfy { $0.isFinite && $0 <= display + 0.000_01 })
            for index in 1..<outputs.count {
                XCTAssertGreaterThan(outputs[index], outputs[index - 1])
            }
            XCTAssertGreaterThan(outputs[3], 1)
            XCTAssertEqual(outputs.last!, display, accuracy: 0.000_01)
        }
    }

    func testEDRHeadroomSmoothingAvoidsAbruptChanges() {
        var smoother = EDRHeadroomSmoother(initial: 1.1, timeConstantSeconds: 0.18)
        _ = smoother.step(timestamp: 0)
        smoother.setTarget(2)
        let first = smoother.step(timestamp: 1.0 / 60.0)
        XCTAssertGreaterThan(first, 1.1)
        XCTAssertLessThan(first, 1.3)
        var previous = first
        for frame in 2...120 {
            let current = smoother.step(timestamp: Double(frame) / 60)
            XCTAssertGreaterThanOrEqual(current, previous)
            previous = current
        }
        XCTAssertEqual(previous, 2, accuracy: 0.01)
    }

    func testDisplayHeadroomNeverExceedsCurrentOrPotentialCapability() {
        let limited = HDRDisplayState(currentEDRHeadroom: 4, potentialEDRHeadroom: 1.5)
        XCTAssertLessThanOrEqual(limited.usableHeadroom, limited.currentEDRHeadroom)
        XCTAssertLessThanOrEqual(limited.usableHeadroom, limited.potentialEDRHeadroom)
        XCTAssertLessThanOrEqual(limited.currentEDRHeadroom, limited.potentialEDRHeadroom)

        let invalid = HDRDisplayState(currentEDRHeadroom: .nan, potentialEDRHeadroom: .infinity)
        XCTAssertEqual(invalid.usableHeadroom, 1, accuracy: 0.000_001)
    }

    func testPresentationCallSiteClampsSmoothedHeadroomToCurrentCapability() {
        let capabilityDrop = HDRDisplayState(currentEDRHeadroom: 1.5, potentialEDRHeadroom: 4)
        XCTAssertEqual(
            EDRHeadroomSafety.clampPresentationHeadroom(4, to: capabilityDrop),
            1.5,
            accuracy: 0.000_001
        )

        let potentialMismatch = HDRDisplayState(currentEDRHeadroom: 6, potentialEDRHeadroom: 2)
        XCTAssertEqual(
            EDRHeadroomSafety.clampPresentationHeadroom(6, to: potentialMismatch),
            2,
            accuracy: 0.000_001
        )
        XCTAssertEqual(
            EDRHeadroomSafety.clampPresentationHeadroom(.nan, to: .sdr),
            1,
            accuracy: 0.000_001
        )
    }

    func testEDRHeadroomDecreaseClampsImmediatelyAndIncreaseRamps() {
        var smoother = EDRHeadroomSmoother(initial: 4, timeConstantSeconds: 0.18)
        _ = smoother.step(timestamp: 0)
        smoother.setTarget(1.5)
        XCTAssertLessThanOrEqual(smoother.value, 1.5)
        XCTAssertEqual(smoother.step(timestamp: 1.0 / 60.0), 1.5, accuracy: 0.000_001)

        smoother.setTarget(4)
        let first = smoother.step(timestamp: 2.0 / 60.0)
        XCTAssertGreaterThan(first, 1.5)
        XCTAssertLessThan(first, 4)

        smoother.setTarget(.nan)
        XCTAssertEqual(smoother.step(timestamp: 3.0 / 60.0), 1, accuracy: 0.000_001)
        smoother.setTarget(.infinity)
        let longGap = smoother.step(timestamp: 10)
        XCTAssertLessThanOrEqual(longGap, 64)
        XCTAssertTrue(longGap.isFinite)
        XCTAssertEqual(smoother.step(timestamp: 9), longGap, accuracy: 0.000_001)

        var firstObservation = EDRHeadroomSmoother(initial: 1)
        firstObservation.setTarget(4)
        XCTAssertEqual(firstObservation.step(timestamp: 0), 1, accuracy: 0.000_001)
        XCTAssertLessThan(firstObservation.step(timestamp: 1.0 / 60.0), 4)
    }

    func testPresentationPatternPreservesValuesAboveOneInEDRPath() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("Metal device unavailable")
        }
        let renderer = try HDRPresentationRenderer(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 7,
            height: 1,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = device.makeTexture(descriptor: descriptor),
              let queue = device.makeCommandQueue(),
              let commandBuffer = queue.makeCommandBuffer() else {
            XCTFail("Unable to create offscreen Metal target")
            return
        }
        renderer.encodeTestPattern(to: target, commandBuffer: commandBuffer)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        var values = [Float16](repeating: 0, count: 7 * 4)
        target.getBytes(
            &values,
            bytesPerRow: 7 * 8,
            from: MTLRegionMake2D(0, 0, 7, 1),
            mipmapLevel: 0
        )
        XCTAssertEqual(Float(values[0]), 1.0, accuracy: 0.01)
        XCTAssertEqual(Float(values[24]), 4.0, accuracy: 0.02)
    }

    func testPresentationPatternMapsMasteringHighlightsWithoutHardClipPlateau() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let renderer = try HDRPresentationRenderer(device: device)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 7, height: 1, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let target = device.makeTexture(descriptor: descriptor),
              let queue = device.makeCommandQueue(), let commandBuffer = queue.makeCommandBuffer() else {
            return XCTFail("Unable to create Metal resources")
        }
        renderer.encodeTestPattern(
            to: target, commandBuffer: commandBuffer,
            masteringHeadroom: 4.8668838, displayHeadroom: 1.5
        )
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        var values = [Float16](repeating: 0, count: 28)
        target.getBytes(&values, bytesPerRow: 56, from: MTLRegionMake2D(0, 0, 7, 1), mipmapLevel: 0)
        let red = stride(from: 0, to: 28, by: 4).map { Float(values[$0]) }
        XCTAssertEqual(red[0], 1, accuracy: 0.01)
        XCTAssertTrue(red.allSatisfy { $0.isFinite && $0 <= 1.501 })
        for index in 1..<red.count { XCTAssertGreaterThan(red[index], red[index - 1]) }
        XCTAssertEqual(
            red.last!,
            EDRDisplayMapper.mapLuminance(4, masteringHeadroom: 4.8668838, displayHeadroom: 1.5),
            accuracy: 0.01
        )
    }

    func testDecodePrecisionKeepsEightBitDefaultAndExposesP010OptIn() throws {
        let key = kCVPixelBufferPixelFormatTypeKey as String
        let eightBit = HDRVideoOutputConfiguration.pixelBufferAttributes(for: .automatic)[key] as? OSType
        XCTAssertEqual(eightBit, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)

        let preferredTenBit = HDRVideoOutputConfiguration.pixelBufferAttributes(for: .tenBitPreferred)[key] as? OSType
        XCTAssertEqual(preferredTenBit, kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)

        let parsed = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--decode-precision", "10bit"
        ])
        XCTAssertEqual(parsed.decodePrecision, .tenBitPreferred)

        let reconstruction = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--chroma-reconstruction", "siting-aware-bilinear"
        ])
        XCTAssertEqual(reconstruction.chromaReconstructionMode, .sitingAwareBilinear)
        XCTAssertEqual(
            try reconstruction.baseConfiguration().chromaReconstructionMode,
            .sitingAwareBilinear
        )
        let defaultConfiguration = try PlayerOptions.parse(
            arguments: ["HDRPlayer", "/tmp/video.mp4"]
        ).baseConfiguration()
        XCTAssertEqual(defaultConfiguration.chromaReconstructionMode, .nearest)
        XCTAssertEqual(defaultConfiguration.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain,
                       "the player decodes SDR as a YouTube HDR rendition unless told otherwise")
    }

    /// calibrated-v5 stays the tools' default and the player's preset under
    /// non-YouTube decodes, with its frozen promoted values.
    func testCalibratedV5MatchesTheFrozenPromotedCandidate() throws {
        XCTAssertEqual(HDRPresetResolver.productionDefault, "calibrated-v5")
        let configuration = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v5"
        ]).baseConfiguration()
        XCTAssertEqual(configuration.paperWhiteNits, 203.30556, accuracy: 1e-4)
        XCTAssertEqual(configuration.peakNits, 1_408.8245, accuracy: 1e-3)
        XCTAssertEqual(configuration.highlightStrength, 0.86, accuracy: 1e-6)
        XCTAssertEqual(configuration.toneCurveRevision, .sceneRelativeV4)
        // The player default decode is its own choice; the promoted preset itself is unchanged.
        XCTAssertEqual(configuration.sdrTransferInterpretation, PlayerOptions.defaultSDRTransferInterpretation)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v5")?.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    }

    @MainActor
    func testSDRTransferCanBeSwitchedDuringPlayback() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device unavailable") }
        var configuration = try PlayerOptions.parse(arguments: ["HDRPlayer", "--edr-test-pattern"]).baseConfiguration()
        XCTAssertEqual(configuration.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        configuration.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let controller = try await PlaybackController.make(url: nil, configuration: configuration, device: device)
        defer { controller.stop() }
        XCTAssertEqual(controller.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        controller.setSDRTransferInterpretation(.bt709InverseOETFSceneLinear)
        XCTAssertEqual(controller.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    }

    /// The film decode carries the film chroma expansion; every other decode
    /// and the SDR original keep colour unchanged.
    @MainActor
    func testFilmDecodeTurnsOnChromaExpansionAndOthersDoNot() async throws {
        let film = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--sdr-transfer", "bt709-toe"])
        XCTAssertGreaterThan(PlayerOptions.filmChromaExpansion, 1)
        XCTAssertEqual(try film.baseConfiguration().chromaExpansion, PlayerOptions.filmChromaExpansion)
        var original = film
        original.showsSDROriginal = true
        XCTAssertEqual(try original.baseConfiguration().chromaExpansion, 1)
        for policy in HDRSDRTransferInterpretation.allCases where policy != .bt709InverseOETFShadowToe {
            var options = film
            options.sdrTransferInterpretation = policy
            XCTAssertEqual(try options.baseConfiguration().chromaExpansion, 1, "\(policy)")
        }

        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal device unavailable") }
        let controller = try await PlaybackController.make(
            url: nil, configuration: try PlayerOptions.parse(arguments: ["HDRPlayer", "--edr-test-pattern"]).baseConfiguration(),
            device: device)
        defer { controller.stop() }
        XCTAssertEqual(controller.chromaExpansion, 1)
        controller.setSDRTransferInterpretation(.bt709InverseOETFShadowToe)
        XCTAssertEqual(controller.chromaExpansion, PlayerOptions.filmChromaExpansion)
        controller.setSDRTransferInterpretation(.youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(controller.chromaExpansion, 1)
    }

    /// The settings panel selects the decode it shows (it used to toggle
    /// YouTube/plain whatever was chosen), and Y returns to that decode.
    @MainActor
    func testSettingsSelectionAndYKeepTheFilmDecode() {
        let app = HDRPlayerApplication(options: PlayerOptions())
        XCTAssertEqual(app.options.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        app.applySDRTransfer(.bt709InverseOETFShadowToe)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFShadowToe)
        app.toggleYouTubeDecode(nil)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        app.toggleYouTubeDecode(nil)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFShadowToe)
        app.applySDRTransfer(.bt709InverseOETFSceneLinear)
        app.toggleYouTubeDecode(nil)
        app.toggleYouTubeDecode(nil)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    }

    func testSDRTransferInterpretationOptionReachesConfiguration() throws {
        let parsed = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--sdr-transfer", "bt1886"
        ])
        XCTAssertEqual(parsed.sdrTransferInterpretation, .bt1886DisplayReferred)
        XCTAssertEqual(try parsed.baseConfiguration().sdrTransferInterpretation, .bt1886DisplayReferred)
        let explicitLegacy = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--sdr-transfer", "bt709-oetf"
        ])
        XCTAssertEqual(explicitLegacy.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--sdr-transfer", "gamma2.2"
        ]))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--sdr-transfer"
        ]))
    }

    func testYouTubeHLGDecodeIsSelectableAndListedInUsage() throws {
        let parsed = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mov", "--sdr-transfer", "youtube-hlg-v2"
        ])
        XCTAssertEqual(try parsed.baseConfiguration().sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        for policy in HDRSDRTransferInterpretation.allCases {
            XCTAssertTrue(PlayerOptions.usage.contains(policy.cliName), "usage must list \(policy.cliName)")
        }
    }

    func testUndecodableVideoAdviceGivesAShellSafeConversion() {
        let url = URL(fileURLWithPath: "/tmp/My Fancam's [4K].webm")
        let advice = UndecodableVideoAdvice.message(url: url, codec: "vp09")
        XCTAssertTrue(advice.contains("cannot decode VP9 video"))
        XCTAssertTrue(advice.contains("-i '/tmp/My Fancam'\\''s [4K].webm'"), advice)
        XCTAssertTrue(advice.contains("'/tmp/My Fancam'\\''s [4K]-hevc.mov'"), advice)
        // zsh treats an unquoted 0:a? as a glob and refuses to run the command.
        XCTAssertTrue(advice.contains("-map '0:a?'"))
        XCTAssertTrue(advice.contains("--sdr-transfer youtube-hlg-v2"))
        XCTAssertTrue(UndecodableVideoAdvice.message(url: url, codec: "av01").contains("AV1"))
    }

    /// VP9 in MP4 plays where the system VP9 decoder exists
    /// (`SupplementalVideoDecoders`) and is flagged where it does not.
    func testUndecodableVideoAdviceFollowsTheVP9DecoderAndPassesHEVC() async throws {
        guard let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { throw XCTSkip("ffmpeg is required for codec fixtures") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-undecodable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cases: [(String, [String], Bool)] = [
            ("vp9.mp4", ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
             !SupplementalVideoDecoders.vp9IsDecodable),
            ("hevc.mov", ["-c:v", "hevc_videotoolbox", "-tag:v", "hvc1"], false)
        ]
        for (name, codec, undecodable) in cases {
            let url = root.appendingPathComponent(name)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: ffmpeg)
            process.arguments = ["-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-f", "lavfi",
                                 "-i", "testsrc2=s=128x72:r=30:d=0.5", "-pix_fmt", "yuv420p"] + codec + [url.path]
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw XCTSkip("\(name) encoding unavailable") }
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try XCTUnwrap(tracks.first)
            let advice = try await UndecodableVideoAdvice.check(track: track, url: url)
            XCTAssertEqual(advice != nil, undecodable, name)
        }
    }

    func testGainGuidanceOptionIsOptInAndReachesConfiguration() throws {
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        XCTAssertEqual(try defaults.baseConfiguration().gainGuidance, .off, "production output must stay unguided by default")
        let guided = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--gain-guidance", "noise-gated"
        ])
        XCTAssertEqual(guided.gainGuidance, .noiseGatedCandidate)
        XCTAssertEqual(try guided.baseConfiguration().gainGuidance, .noiseGatedCandidate)
        let off = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--gain-guidance", "off"
        ])
        XCTAssertEqual(off.gainGuidance, .off)
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--gain-guidance", "strong"
        ]))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--gain-guidance"
        ]))
        XCTAssertTrue(PlayerOptions.usage.contains("--gain-guidance off|noise-gated"))
    }

    @MainActor
    func testHDRImpactOptionReachesConfigurationAndSafeSDRFallbackDropsIt() throws {
        let defaults = PlayerOptions()
        XCTAssertEqual(defaults.hdrImpact, .vivid)
        XCTAssertEqual(try defaults.baseConfiguration().perceptualImpact, HDRImpact.vivid.strength, accuracy: 1e-6)

        let standard = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--hdr-impact", "standard"])
        XCTAssertEqual(standard.hdrImpact, .standard)
        XCTAssertEqual(try standard.baseConfiguration().perceptualImpact, 0, accuracy: 1e-6)

        let extreme = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--hdr-impact", "extreme"])
        XCTAssertEqual(extreme.hdrImpact, .extreme)
        XCTAssertEqual(try extreme.baseConfiguration().perceptualImpact, 1, accuracy: 1e-6)

        var sdrOriginal = extreme
        sdrOriginal.showsSDROriginal = true
        XCTAssertEqual(try sdrOriginal.baseConfiguration().perceptualImpact, 0, accuracy: 1e-6)

        let sdrDisplay = DisplayCapabilities(
            screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60
        )
        XCTAssertEqual(sdrDisplay.configuration(for: try extreme.baseConfiguration()).perceptualImpact, 0, accuracy: 1e-6)

        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--hdr-impact", "ultra"]))
        XCTAssertTrue(PlayerOptions.usage.contains("--hdr-impact standard|vivid|extreme"))

        let app = HDRPlayerApplication(options: PlayerOptions())
        app.toggleYouTubeDecode(nil)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFShadowToe)
    }

    func testPerceptualEDRMapperExpandsUpperHighlightContrastWhilePreservingBounds() {
        let samples: [Float] = [0, 0.25, 0.5, 1, 1.1, 1.25, 1.5, 2, 2.5, 3.5, 4.5]
        for mastering: Float in [4.8668838, 6.933975] {
            let fullSamples = samples + [mastering]
            for display: Float in [1.25, 1.5, 2.0, 3.5] {
                for impact: Float in [HDRImpact.vivid.strength, HDRImpact.extreme.strength] {
                    let mapped = fullSamples.map {
                        EDRDisplayMapper.mapLuminance($0, masteringHeadroom: mastering, displayHeadroom: display, perceptualImpact: impact)
                    }
                    XCTAssertEqual(mapped[0], 0, accuracy: 1e-6)
                    XCTAssertEqual(mapped[3], 1, accuracy: 1e-6)
                    XCTAssertEqual(mapped.last!, display, accuracy: 1e-5)
                    for i in 4..<mapped.count {
                        XCTAssertGreaterThan(mapped[i], mapped[i - 1])
                        XCTAssertLessThanOrEqual(mapped[i], fullSamples[i] + 1e-6)
                        XCTAssertLessThanOrEqual(mapped[i], display + 1e-5)
                    }
                }
            }
        }
        let standardSpan = EDRDisplayMapper.mapLuminance(6.0, masteringHeadroom: 6.933975, displayHeadroom: 2.0, perceptualImpact: 0) -
            EDRDisplayMapper.mapLuminance(2.5, masteringHeadroom: 6.933975, displayHeadroom: 2.0, perceptualImpact: 0)
        let vividSpan = EDRDisplayMapper.mapLuminance(6.0, masteringHeadroom: 6.933975, displayHeadroom: 2.0, perceptualImpact: HDRImpact.vivid.strength) -
            EDRDisplayMapper.mapLuminance(2.5, masteringHeadroom: 6.933975, displayHeadroom: 2.0, perceptualImpact: HDRImpact.vivid.strength)
        XCTAssertGreaterThan(vividSpan, standardSpan * 1.25)
    }

    func testPresentationDirectEDRPreservesSaturatedHighlightChroma() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal unavailable") }
        let renderer = try HDRPresentationRenderer(device: device)
        let srcDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        srcDesc.usage = [.shaderRead]
        srcDesc.storageMode = .shared
        let dstDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 1, height: 1, mipmapped: false)
        dstDesc.usage = [.renderTarget, .shaderRead]
        dstDesc.storageMode = .shared
        guard let source = device.makeTexture(descriptor: srcDesc),
              let target = device.makeTexture(descriptor: dstDesc),
              let queue = device.makeCommandQueue() else {
            return XCTFail("Unable to create Metal resources")
        }
        var input: [Float16] = [Float16(4.8), Float16(3.6), Float16(0.2), Float16(1.0)]
        source.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &input, bytesPerRow: 8)

        func renderPixel(impact: Float) throws -> SIMD3<Float> {
            let cmd = try XCTUnwrap(queue.makeCommandBuffer())
            renderer.encodeOffscreen(
                texture: source,
                to: target,
                commandBuffer: cmd,
                sourceSize: CGSize(width: 1, height: 1),
                drawableSize: CGSize(width: 1, height: 1),
                orientation: .identity,
                fallbackToSDR: false,
                masteringHeadroom: 5.0,
                displayHeadroom: 2.0,
                perceptualImpact: impact
            )
            cmd.commit()
            cmd.waitUntilCompleted()
            var out = [Float16](repeating: 0, count: 4)
            target.getBytes(&out, bytesPerRow: 8, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
            return SIMD3(Float(out[0]), Float(out[1]), Float(out[2]))
        }

        let standardRGB = try renderPixel(impact: 0)
        let vividRGB = try renderPixel(impact: HDRImpact.vivid.strength)
        let lumaWeights = SIMD3<Float>(0.2627, 0.6780, 0.0593)
        let standardChroma = max(standardRGB.x, max(standardRGB.y, standardRGB.z)) - simd_dot(standardRGB, lumaWeights)
        let vividChroma = max(vividRGB.x, max(vividRGB.y, vividRGB.z)) - simd_dot(vividRGB, lumaWeights)
        XCTAssertLessThanOrEqual(max(vividRGB.x, max(vividRGB.y, vividRGB.z)), 2.002)
        XCTAssertGreaterThan(vividChroma, standardChroma * 1.8)
    }
}

/// A preset as the player runs it: identical except for the player's SDR
/// decode and its on-by-default highlight/impact settings.
private func playerDecode(_ preset: HDRConfiguration) -> HDRConfiguration {
    var configuration = preset
    configuration.sdrTransferInterpretation = PlayerOptions.defaultSDRTransferInterpretation
    configuration.skinHighlightProtection = PlayerOptions().skinProtection.strength
    configuration.highlightAreaAwareness = HDRAreaHighlights.on.strength
    configuration.perceptualImpact = PlayerOptions().hdrImpact.strength
    return configuration
}

/// HDRWindow plan, Task 10: settings changed by another process (HDRWindow)
/// apply once and are not written back.
final class SharedSettingsPlayerTests: XCTestCase {
    @MainActor
    func testOutsideChangeAppliesOnceWithoutWriteBack() {
        let store = InMemorySettingsStore()
        let app = HDRPlayerApplication(options: PlayerOptions(), documentMode: true, settingsStore: store)
        var values = SharedPlayerSettingsValues(preset: "calibrated-v5", sdrTransfer: .bt709InverseOETFSceneLinear,
                                                skinProtection: app.options.skinProtection, areaHighlights: app.options.areaHighlights)
        app.applySharedSettings(values)
        XCTAssertEqual(app.options.preset, "calibrated-v5")
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
        XCTAssertEqual(store.setCount, 0, "an outside change is not written back")
        let before = app.options
        app.applySharedSettings(values)
        XCTAssertEqual(app.options, before)
        values.areaHighlights = .off
        app.applySharedSettings(values)
        XCTAssertEqual(app.options.areaHighlights, .off)
        XCTAssertEqual(store.setCount, 0)
        app.applyAreaHighlights(.on)
        XCTAssertEqual(store.setKeys, [HDRPlayerApplication.areaDefaultsKey], "the player's own change is still saved")
    }

    @MainActor
    func testDocumentModeReadsTheStore() {
        let store = InMemorySettingsStore([HDRPlayerApplication.presetDefaultsKey: "calibrated-v5",
                                           HDRPlayerApplication.skinDefaultsKey: "weak",
                                           HDRPlayerApplication.sdrTransferDefaultsKey: "bt709-oetf"])
        let app = HDRPlayerApplication(options: PlayerOptions(), documentMode: true, settingsStore: store)
        XCTAssertEqual(app.options.preset, "calibrated-v5")
        XCTAssertEqual(app.options.skinProtection, .weak)
        XCTAssertEqual(app.options.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    }
}

