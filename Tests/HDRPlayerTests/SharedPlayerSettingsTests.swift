import Foundation
import HDRCore
import XCTest
@testable import HDRPlayerKit

@MainActor
final class SharedPlayerSettingsTests: XCTestCase {
    private let presetKey = HDRPlayerApplication.presetDefaultsKey
    private let transferKey = HDRPlayerApplication.sdrTransferDefaultsKey
    private let skinKey = HDRPlayerApplication.skinDefaultsKey
    private let areaKey = HDRPlayerApplication.areaDefaultsKey

    private var defaults: SharedPlayerSettingsValues {
        let options = PlayerOptions()
        return SharedPlayerSettingsValues(preset: options.preset, sdrTransfer: options.sdrTransferInterpretation,
                                          skinProtection: options.skinProtection, areaHighlights: options.areaHighlights)
    }

    func testReadsThePlayersValues() {
        let store = InMemorySettingsStore([presetKey: "calibrated-v7-youtube", transferKey: "youtube-hlg-v2",
                                           skinKey: "weak", areaKey: "off"])
        let settings = SharedPlayerSettings(store: store)
        XCTAssertEqual(settings.values, SharedPlayerSettingsValues(
            preset: "calibrated-v7-youtube", sdrTransfer: .youtubeHLGDerivedInverseLuminanceGain, skinProtection: .weak, areaHighlights: .off))
    }

    func testMissingKeysUsePlayerDefaults() {
        XCTAssertEqual(SharedPlayerSettings(store: InMemorySettingsStore()).values, defaults)
    }

    func testUnknownStoredValuesFallBackWithoutWriting() {
        let store = InMemorySettingsStore([presetKey: "calibrated-v99", transferKey: "nope", skinKey: "x", areaKey: "y"])
        let settings = SharedPlayerSettings(store: store)
        XCTAssertEqual(settings.values, defaults)
        XCTAssertEqual(store.setCount, 0)
    }

    func testWriteSetsOnlyChangedKeys() {
        let store = InMemorySettingsStore([presetKey: "calibrated-v7-youtube", transferKey: "youtube-hlg-v2", skinKey: "off", areaKey: "on"])
        let settings = SharedPlayerSettings(store: store)
        var changed = settings.values
        changed.skinProtection = .on
        settings.write(changed)
        XCTAssertEqual(store.setKeys, [skinKey])
        XCTAssertEqual(store.values[skinKey], "on")
        XCTAssertEqual(settings.values, changed)
        settings.write(changed)
        XCTAssertEqual(store.setCount, 1, "equal values write nothing")
    }

    func testOutsideChangeNotifiesOnceWithNewValues() {
        let store = InMemorySettingsStore([presetKey: "calibrated-v7-youtube", transferKey: "youtube-hlg-v2"])
        let settings = SharedPlayerSettings(store: store)
        var received: [SharedPlayerSettingsValues] = []
        settings.onOutsideChange = { received.append($0) }
        store.values[presetKey] = "calibrated-v5"
        store.fireObservers()
        XCTAssertEqual(received.map(\.preset), ["calibrated-v5"])
        store.fireObservers()
        XCTAssertEqual(received.count, 1, "unchanged values do not notify")
        // Our own write is not reported as an outside change.
        var own = settings.values
        own.areaHighlights = .weak
        settings.write(own)
        store.fireObservers()
        XCTAssertEqual(received.count, 1)
    }

    func testDecodeFollowsTargetWithoutWriting() throws {
        let store = InMemorySettingsStore([presetKey: "calibrated-v7-youtube", transferKey: "youtube-hlg-v2"])
        let values = SharedPlayerSettings(store: store).values
        let safari = try OverlaySettingsResolver.configuration(values, bundleID: "com.apple.Safari", broadSurfaceSDR: 1)
        XCTAssertEqual(safari.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(safari.youtubeOutputLevel, HDRConfiguration.calibratedV7YouTube.youtubeOutputLevel)
        for bundle in ["com.apple.Photos", nil] as [String?] {
            let other = try OverlaySettingsResolver.configuration(values, bundleID: bundle, broadSurfaceSDR: 1)
            XCTAssertEqual(other.sdrTransferInterpretation, .bt709InverseOETFSceneLinear, bundle ?? "nil")
            var expected = try XCTUnwrap(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: .bt709InverseOETFSceneLinear))
            XCTAssertEqual(expected.youtubeOutputLevel, 1)
            XCTAssertEqual(other.youtubeOutputLevel, expected.youtubeOutputLevel, bundle ?? "nil")
            XCTAssertEqual(other.toneCurveRevision, expected.toneCurveRevision, bundle ?? "nil")
            XCTAssertEqual(other.highlightStrength, expected.highlightStrength, bundle ?? "nil")
            expected.outputMode = .edr
            XCTAssertEqual(other.peakNits, expected.peakNits, bundle ?? "nil")
        }
        XCTAssertEqual(OverlaySettingsResolver.effectiveDecode(.youtubeHLGDerivedInverseLuminanceGain, bundleID: "com.google.Chrome"),
                       .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(store.setCount, 0)
    }

    func testBrowserListIsExact() {
        XCTAssertEqual(OverlaySettingsResolver.browserBundleIDs, [
            "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "company.thebrowser.Browser",
            "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser", "com.naver.Whale"
        ])
    }

    func testBroadSurfaceReachesConfiguration() throws {
        let values = SharedPlayerSettingsValues(preset: "calibrated-v5", sdrTransfer: .bt709InverseOETFSceneLinear,
                                                skinProtection: .weak, areaHighlights: .on)
        for bundle in ["com.apple.Safari", "com.apple.Photos", nil] as [String?] {
            let c = try OverlaySettingsResolver.configuration(values, bundleID: bundle, broadSurfaceSDR: 1)
            XCTAssertEqual(c.broadSurfaceSDR, 1)
            XCTAssertTrue(c.sdrMidtoneAnchor)
            XCTAssertEqual(c.skinHighlightProtection, HDRSkinProtection.weak.strength)
            XCTAssertEqual(c.highlightAreaAwareness, HDRAreaHighlights.on.strength)
        }
        XCTAssertEqual(try OverlaySettingsResolver.configuration(values, bundleID: nil, broadSurfaceSDR: 0).broadSurfaceSDR, 0)
    }

    func testOwnBundleIDUsesStandardDefaults() {
        XCTAssertTrue(UserDefaultsSettingsStore.defaults(forSuite: "local.sdr2hdr.HDRPlayer", mainBundleID: "local.sdr2hdr.HDRPlayer") === UserDefaults.standard)
        XCTAssertFalse(UserDefaultsSettingsStore.defaults(forSuite: "local.sdr2hdr.HDRPlayer", mainBundleID: "local.sdr2hdr.HDRWindow") === UserDefaults.standard)
    }

    func testHDRImpactRoundTripsAndNotifies() throws {
        let impactKey = HDRPlayerApplication.impactDefaultsKey
        let store = InMemorySettingsStore([impactKey: "extreme"])
        let settings = SharedPlayerSettings(store: store)
        XCTAssertEqual(settings.values.hdrImpact, .extreme)

        var received: [HDRImpact] = []
        settings.onOutsideChange = { received.append($0.hdrImpact) }
        store.values[impactKey] = "standard"
        store.fireObservers()
        XCTAssertEqual(received, [.standard])

        var updated = settings.values
        updated.hdrImpact = .vivid
        settings.write(updated)
        XCTAssertEqual(store.values[impactKey], "vivid")
        let config = try OverlaySettingsResolver.configuration(updated, bundleID: "com.apple.Safari", broadSurfaceSDR: 1)
        XCTAssertEqual(config.perceptualImpact, HDRImpact.vivid.strength, accuracy: 1e-6)
    }

    func testNonBrowserKeepsFilmShadowToeDecodeWhileDroppingYouTubeHLG() throws {
        XCTAssertEqual(
            OverlaySettingsResolver.effectiveDecode(.bt709InverseOETFShadowToe, bundleID: "com.apple.QuickTimePlayerX"),
            .bt709InverseOETFShadowToe
        )
        XCTAssertEqual(
            OverlaySettingsResolver.effectiveDecode(.bt709InverseOETFShadowToe, bundleID: nil),
            .bt709InverseOETFShadowToe
        )
        XCTAssertEqual(
            OverlaySettingsResolver.effectiveDecode(.youtubeHLGDerivedInverseLuminanceGain, bundleID: "com.apple.QuickTimePlayerX"),
            .bt709InverseOETFSceneLinear
        )
        let values = SharedPlayerSettingsValues(
            preset: "calibrated-v10-youtube",
            sdrTransfer: .bt709InverseOETFShadowToe,
            skinProtection: .off,
            areaHighlights: .on,
            hdrImpact: .vivid
        )
        let quickTime = try OverlaySettingsResolver.configuration(values, bundleID: "com.apple.QuickTimePlayerX", broadSurfaceSDR: 1)
        XCTAssertEqual(quickTime.sdrTransferInterpretation, .bt709InverseOETFShadowToe)
        XCTAssertEqual(quickTime.chromaExpansion, PlayerOptions.filmChromaExpansion)
        XCTAssertEqual(quickTime.youtubeOutputLevel, 1)
        XCTAssertEqual(quickTime.perceptualImpact, HDRImpact.vivid.strength, accuracy: 1e-6)
    }
}
