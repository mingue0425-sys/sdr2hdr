import HDRCore
import XCTest
@testable import HDRPlayerKit

/// `calibrated-v6-youtube` belongs to the YouTube decodes: the player uses it
/// there and `calibrated-v5` under every other decode. It is the player's
/// default preset; the tools' default (`productionDefault`) stays v5.
final class YouTubePresetTests: XCTestCase {
    func testPresetIsSelectableAndValid() throws {
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains("calibrated-v6-youtube"))
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v6-youtube"), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.productionDefault, "calibrated-v5")
        let preset = try HDRConfiguration.calibratedV6YouTube.validated()
        XCTAssertEqual(preset.youtubeOutputLevel, 4.263531, accuracy: 1e-6)
        XCTAssertEqual(preset.paperWhiteNits, HDRConfiguration.calibratedV5.paperWhiteNits)
        // Mastering headroom is the curve's largest value (luminance 1 at the
        // temporal factor's 1.06 bound), so nothing clips below it and the
        // presentation maps the real on-screen peak (about 5x SDR white).
        let curveMaximum = HDRReference.toneExpand(1, configuration: preset, temporalAdaptation: 1.06)
        XCTAssertEqual(preset.masteringHeadroom, curveMaximum, accuracy: 1e-4)
        XCTAssertGreaterThan(preset.masteringHeadroom, HDRReference.toneExpand(1, configuration: preset))
        XCTAssertEqual(preset.effectiveOutputCeiling(for: .youtubeHLGInverseLuminanceGain), 5.02, accuracy: 0.01)
    }

    func testPlayerUsesItOnlyWithTheYouTubeDecode() throws {
        let youtube = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v6-youtube"
        ]).baseConfiguration()
        XCTAssertEqual(youtube.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(youtube.youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
        XCTAssertEqual(youtube.highlightStrength, HDRConfiguration.calibratedV6YouTube.highlightStrength)

        for decode in ["bt709-oetf", "bt709-toe"] {
            let other = try PlayerOptions.parse(arguments: [
                "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v6-youtube", "--sdr-transfer", decode
            ]).baseConfiguration()
            XCTAssertEqual(other.youtubeOutputLevel, 1, decode)
            XCTAssertEqual(other.highlightStrength, HDRConfiguration.calibratedV5.highlightStrength, decode)
            XCTAssertEqual(other.peakNits, HDRConfiguration.calibratedV5.peakNits, decode)
        }
        // A decode switch must rebuild the configuration for this preset only.
        XCTAssertTrue(PlayerOptions().decodeSwitchChangesPreset)
        XCTAssertFalse(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v5"
        ]).decodeSwitchChangesPreset)
        // The player's default (v10) falls back to this preset under the first YouTube decode;
        // an explicit v5 keeps level 1 under the YouTube decode.
        var fallback = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        fallback.sdrTransferInterpretation = .youtubeHLGDerivedInverse
        XCTAssertEqual(try fallback.baseConfiguration().youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"]).baseConfiguration()
        XCTAssertEqual(defaults.skinHighlightProtection, 0)
        let v5 = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v5"]).baseConfiguration()
        XCTAssertEqual(v5.youtubeOutputLevel, 1)
    }

    /// `calibrated-v7-youtube` is the candidate of `results/youtube-4k-v2/candidate.json`:
    /// v6's seven kinds of value re-selected, plus the decode trim.
    func testV7IsListedAndCarriesTheCandidate() throws {
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains("calibrated-v7-youtube"))
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v7-youtube"), .calibratedV7YouTube)
        let preset = try HDRConfiguration.calibratedV7YouTube.validated()
        XCTAssertEqual(preset.paperWhiteNits, HDRConfiguration.calibratedV5.paperWhiteNits)
        XCTAssertEqual(preset.peakNits / preset.paperWhiteNits, 2.3575923, accuracy: 1e-5)
        XCTAssertEqual(preset.highlightStrength, 0.10753498, accuracy: 1e-7)
        XCTAssertEqual(preset.contrastStrength, 0.71291035, accuracy: 1e-7)
        XCTAssertEqual(preset.saturationCompensation, 0.73246497, accuracy: 1e-7)
        XCTAssertEqual(preset.shadowProtection, 0.84294474, accuracy: 1e-7)
        XCTAssertEqual(preset.temporalStability, 0.6597434, accuracy: 1e-7)
        XCTAssertEqual(preset.youtubeOutputLevel, 4.3437433, accuracy: 1e-6)
        XCTAssertEqual(preset.youtubeToneTrim, 0.043879293, accuracy: 1e-8)
        XCTAssertEqual(preset.youtubeChromaTrim, 0.9281699, accuracy: 1e-7)
        XCTAssertEqual(preset.toneCurveRevision, .sceneRelativeV4)
        XCTAssertEqual(preset.outputMode, .edr)
        // Mastering headroom is the curve's largest value, as for v6.
        XCTAssertEqual(preset.masteringHeadroom, 1.1671278, accuracy: 1e-6)
        let curveMaximum = HDRReference.toneExpand(1, configuration: preset, temporalAdaptation: 1.06)
        XCTAssertEqual(preset.masteringHeadroom, curveMaximum, accuracy: 1e-4)
        XCTAssertEqual(preset.effectiveOutputCeiling(for: .youtubeHLGInverseLuminanceGain), 5.07, accuracy: 0.01)
        // The trim is the decode's: effective under youtube-hlg-v2 only.
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverseLuminanceGain).chroma, 0.9281699, accuracy: 1e-7)
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverse).chroma, 0)
    }

    /// v7's trim was fitted to the `youtube-hlg-v2` decode. Under the first
    /// YouTube decode the player uses v6, under any other decode v5.
    func testV7FollowsTheDecode() throws {
        let v2 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain
        let v1 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverse
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: v2), .calibratedV7YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: v1), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: .default), .calibratedV5)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: .bt709InverseOETFShadowToe), .calibratedV5)
        XCTAssertEqual(HDRPresetResolver.configuration(for: " Calibrated-V7-YouTube ", decode: v2), .calibratedV7YouTube)
        // v6 is unchanged under both YouTube decodes.
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v6-youtube", decode: v1), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v6-youtube", decode: v2), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: "calibrated-v6-youtube", decode: .default), .calibratedV5)

        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v7-youtube"])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        var configuration = try options.baseConfiguration()
        XCTAssertEqual(configuration.youtubeChromaTrim, HDRConfiguration.calibratedV7YouTube.youtubeChromaTrim)
        XCTAssertEqual(configuration.youtubeOutputLevel, HDRConfiguration.calibratedV7YouTube.youtubeOutputLevel)
        XCTAssertEqual(configuration.peakNits, HDRConfiguration.calibratedV7YouTube.peakNits)

        options.sdrTransferInterpretation = v1
        configuration = try options.baseConfiguration()
        XCTAssertEqual(configuration.youtubeChromaTrim, 0)
        XCTAssertEqual(configuration.youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
        XCTAssertEqual(configuration.peakNits, HDRConfiguration.calibratedV6YouTube.peakNits)

        options.sdrTransferInterpretation = .default
        configuration = try options.baseConfiguration()
        XCTAssertEqual(configuration.youtubeChromaTrim, 0)
        XCTAssertEqual(configuration.youtubeOutputLevel, 1)
        XCTAssertEqual(configuration.peakNits, HDRConfiguration.calibratedV5.peakNits)
    }

    /// Since 2026-11-21 the player's default is v10 (owner's decision after the v10 Test).
    func testPlayerDefaultIsV10() throws {
        XCTAssertEqual(PlayerOptions.defaultPreset, "calibrated-v10-youtube")
        XCTAssertEqual(PlayerOptions().preset, "calibrated-v10-youtube")
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"]).baseConfiguration()
        XCTAssertEqual(defaults.youtubeToneTrim, 1)
        XCTAssertEqual(defaults.youtubeChromaTrim, 1)
        XCTAssertEqual(defaults.youtubeTrimTable, .lutV2Offsets)
        XCTAssertEqual(defaults.youtubeOutputLevel, HDRConfiguration.calibratedV10YouTube.youtubeOutputLevel)
        XCTAssertEqual(defaults.youtubePeakScale, HDRConfiguration.calibratedV10YouTube.youtubePeakScale)
        XCTAssertEqual(defaults.skinHighlightProtection, 0)
        // Y and the other decodes still fall back: v6 under the first YouTube decode, v5 otherwise.
        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        options.sdrTransferInterpretation = .youtubeHLGDerivedInverse
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
        options.sdrTransferInterpretation = .default
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, 1)
        XCTAssertEqual(try options.baseConfiguration().peakNits, HDRConfiguration.calibratedV5.peakNits)
    }

    /// `experimental-youtube-tone-trim` is `seed_21` of the v7 search
    /// (`results/youtube-4k-v2/search.json`): v6's seven values, level x1.1,
    /// tone trim 0.75, chroma trim 1. It is not a calibrated preset.
    func testExperimentalToneTrimIsSeed21OnV6() throws {
        let name = "experimental-youtube-tone-trim"
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(name))
        XCTAssertTrue(HDRPresetResolver.youtubeDecodePresets.contains(name))
        let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name)).validated()
        XCTAssertEqual(preset, .experimentalYouTubeToneTrim)
        XCTAssertEqual(preset.youtubeOutputLevel, 4.6898847, accuracy: 1e-6)
        XCTAssertEqual(preset.youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel * 1.1, accuracy: 1e-5)
        XCTAssertEqual(preset.youtubeToneTrim, 0.75)
        XCTAssertEqual(preset.youtubeChromaTrim, 1)
        // Everything else is v6.
        var rest = preset
        rest.youtubeOutputLevel = HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel
        rest.youtubeToneTrim = 0
        rest.youtubeChromaTrim = 0
        XCTAssertEqual(rest, .calibratedV6YouTube)
        XCTAssertEqual(preset.effectiveOutputCeiling(for: .youtubeHLGInverseLuminanceGain), 5.52, accuracy: 0.01)
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverseLuminanceGain).tone, 0.75)
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverse).tone, 0)
    }

    /// Like v7, it belongs to youtube-hlg-v2: v6 under the first YouTube
    /// decode, v5 under any other, and the default preset is untouched.
    func testExperimentalToneTrimFollowsTheDecode() throws {
        let name = "experimental-youtube-tone-trim"
        let v2 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain
        let v1 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverse
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: v2), .experimentalYouTubeToneTrim)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: v1), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .default), .calibratedV5)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .bt709InverseOETFShadowToe), .calibratedV5)

        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", name])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0.75)
        options.sdrTransferInterpretation = v1
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0)
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
        options.sdrTransferInterpretation = .default
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, 1)
        XCTAssertEqual(PlayerOptions.defaultPreset, "calibrated-v10-youtube")

        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let fallback = sdr.configuration(for: .experimentalYouTubeToneTrim)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
        XCTAssertEqual(fallback.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
    }

    /// On a display without EDR the YouTube decodes must not reach the
    /// screen: at output level 1 they leave mid-grey near 0.09 linear.
    func testSDRFallbackDecodesYouTubePresetsAsPlainSDR() throws {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let hdr = DisplayCapabilities(screenName: "HDR", potentialHeadroom: 2, currentHeadroom: 2, referenceHeadroom: 1, refreshRate: 60)
        let options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        let base = try options.baseConfiguration()
        XCTAssertEqual(base.sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(hdr.configuration(for: base).sdrTransferInterpretation, .youtubeHLGDerivedInverseLuminanceGain)
        let fallback = sdr.configuration(for: base)
        XCTAssertEqual(fallback.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
        XCTAssertEqual(fallback.chromaExpansion, 1)
        XCTAssertNoThrow(try fallback.validated())
    }

    /// `calibrated-v8-youtube` is `grid_t090_l1150` of the v8 search
    /// (`results/youtube-4k-v3/selected.json`): v6's seven values, level
    /// 4.903061, tone trim 0.9, chroma trim 1.
    func testV8IsGridT090L1150OnV6() throws {
        let name = "calibrated-v8-youtube"
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(name))
        XCTAssertTrue(HDRPresetResolver.youtubeDecodePresets.contains(name))
        let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name)).validated()
        XCTAssertEqual(preset, .calibratedV8YouTube)
        XCTAssertEqual(preset.youtubeOutputLevel, 4.903061)
        XCTAssertEqual(preset.youtubeToneTrim, 0.9)
        XCTAssertEqual(preset.youtubeChromaTrim, 1)
        var rest = preset
        rest.youtubeOutputLevel = HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel
        rest.youtubeToneTrim = 0
        rest.youtubeChromaTrim = 0
        XCTAssertEqual(rest, .calibratedV6YouTube)
        XCTAssertEqual(preset.effectiveOutputCeiling(for: .youtubeHLGInverseLuminanceGain), 5.77, accuracy: 0.01)
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverseLuminanceGain).tone, 0.9)
        XCTAssertEqual(preset.effectiveYouTubeTrim(for: .youtubeHLGInverse).tone, 0)
    }

    /// Like v7, v8 belongs to youtube-hlg-v2: v6 under the first YouTube
    /// decode, v5 under any other; the player default stays v6.
    func testV8FollowsTheDecode() throws {
        let name = "calibrated-v8-youtube"
        let v2 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverseLuminanceGain
        let v1 = HDRSDRTransferInterpretation.youtubeHLGDerivedInverse
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: v2), .calibratedV8YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: " Calibrated-V8-YouTube ", decode: v2), .calibratedV8YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: v1), .calibratedV6YouTube)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .default), .calibratedV5)
        XCTAssertEqual(HDRPresetResolver.configuration(for: name, decode: .bt709InverseOETFShadowToe), .calibratedV5)

        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", name])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0.9)
        options.sdrTransferInterpretation = v1
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0)
        options.sdrTransferInterpretation = .default
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, 1)
        XCTAssertEqual(PlayerOptions.defaultPreset, "calibrated-v10-youtube")
    }

    /// Without active EDR v8 falls back like v6: no level, no trim.
    func testV8SafeSDRFallbackDropsLevelAndTrim() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let fallback = sdr.configuration(for: .calibratedV8YouTube)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
    }

    /// v9 (the static LUT): the player maps from its real peak, about 5.74x
    /// SDR white, not level x headroom (8.03x); it follows the decode like v8.
    func testV9PresentationHeadroomIsItsRealPeak() throws {
        let name = "calibrated-v9-youtube"
        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", name])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        let v9 = try options.baseConfiguration()
        XCTAssertEqual(v9.youtubeToneTrim, 0.95)
        XCTAssertEqual(v9.youtubeTrimTable, .lut)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v9, isStillImage: false), 5.74, accuracy: 0.02)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v9, isStillImage: true),
                       v9.masteringHeadroom, accuracy: 1e-6)
        options.sdrTransferInterpretation = .youtubeHLGDerivedInverse
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0)
        XCTAssertEqual(try options.baseConfiguration().youtubeTrimTable, .grid)
        // Grid presets keep level x headroom.
        let v8 = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v8-youtube"])
            .baseConfiguration()
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v8, isStillImage: false), 5.77, accuracy: 0.01)
    }

    /// `--peak` / `--paper-white` change the curve's own peak, so v9's
    /// measured peak no longer holds: the presentation maps from the ceiling.
    func testV9NitsOverridesDropThePeakScale() throws {
        for extra in [["--peak", "4000"], ["--paper-white", "100"]] {
            let v9 = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v9-youtube"] + extra)
                .baseConfiguration()
            XCTAssertEqual(v9.youtubePeakScale, 1, "\(extra)")
            XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v9, isStillImage: false),
                           v9.masteringHeadroom * v9.youtubeOutputLevel, accuracy: 1e-4, "\(extra)")
        }
    }

    /// Without active EDR v9 falls back like v6: no level, no trim, plain headroom.
    func testV9SafeSDRFallbackDropsLevelAndTrim() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let fallback = sdr.configuration(for: .calibratedV9YouTube)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: fallback, isStillImage: false),
                       fallback.masteringHeadroom, accuracy: 1e-6)
    }

    /// `calibrated-v10-youtube`, the v10 Test winner the owner chose by eye
    /// (opt-in; the player default stays v6).
    private let v10Name = "calibrated-v10-youtube"

    /// v10 is listed (the popup and HDRWindow read `supportedPresetNames`),
    /// maps from its real peak, and follows the decode like v9; the player
    /// default stays v6.
    func testV10IsSelectable() throws {
        let preset = HDRConfiguration.calibratedV10YouTube
        XCTAssertEqual(HDRPresetResolver.configuration(for: v10Name), preset)
        XCTAssertTrue(HDRPresetResolver.supportedPresetNames.contains(v10Name))
        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--preset", v10Name])
        XCTAssertTrue(options.decodeSwitchChangesPreset)
        let v10 = try options.baseConfiguration()
        XCTAssertEqual(v10.youtubeToneTrim, 1)
        XCTAssertEqual(v10.youtubeChromaTrim, 1)
        XCTAssertEqual(v10.youtubeTrimTable, .lutV2Offsets)
        XCTAssertEqual(v10.youtubeOutputLevel, 6.933975)
        let real = preset.effectivePresentationPeak(for: .youtubeHLGInverseLuminanceGain)
        XCTAssertLessThan(real, preset.effectiveOutputCeiling(for: .youtubeHLGInverseLuminanceGain))
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v10, isStillImage: false), real, accuracy: 1e-4)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: v10, isStillImage: true),
                       v10.masteringHeadroom, accuracy: 1e-6)
        options.sdrTransferInterpretation = .youtubeHLGDerivedInverse
        XCTAssertEqual(try options.baseConfiguration().youtubeToneTrim, 0)
        XCTAssertEqual(try options.baseConfiguration().youtubeTrimTable, .grid)
        options.sdrTransferInterpretation = .default
        XCTAssertEqual(try options.baseConfiguration().youtubeOutputLevel, 1)
        XCTAssertEqual(PlayerOptions.defaultPreset, "calibrated-v10-youtube")
    }

    /// Without active EDR v10 falls back like v6: no level,
    /// no trim (so no colour step), plain decode, plain headroom.
    func testV10SafeSDRFallbackDropsLevelAndTrim() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        var configuration = HDRConfiguration.calibratedV10YouTube
        configuration.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let fallback = sdr.configuration(for: configuration)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
        XCTAssertEqual(fallback.sdrTransferInterpretation, .bt709InverseOETFSceneLinear)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: fallback, isStillImage: false),
                       fallback.masteringHeadroom, accuracy: 1e-6)
    }

    /// Without active EDR v7 falls back like v6: no level, no trim.
    func testV7SafeSDRFallbackDropsLevelAndTrim() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let fallback = sdr.configuration(for: .calibratedV7YouTube)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
    }

    /// The presentation maps from the core's real ceiling: level x headroom
    /// under the YouTube decode, the plain headroom for stills and other decodes.
    func testPresentationHeadroomFollowsTheLevel() throws {
        let youtube = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v6-youtube"
        ]).baseConfiguration()
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: youtube, isStillImage: false), 5.02, accuracy: 0.01)
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: youtube, isStillImage: true),
                       youtube.masteringHeadroom, accuracy: 1e-6)
        let plain = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--preset", "calibrated-v6-youtube", "--sdr-transfer", "bt709-oetf"
        ]).baseConfiguration()
        XCTAssertEqual(PlaybackController.presentationMasteringHeadroom(for: plain, isStillImage: false),
                       HDRConfiguration.calibratedV5.masteringHeadroom, accuracy: 1e-4)
    }

    /// Without active EDR the safe SDR fallback drops the level with the curve.
    func testSafeSDRFallbackDropsTheLevel() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let hdr = DisplayCapabilities(screenName: "HDR", potentialHeadroom: 4, currentHeadroom: 2, referenceHeadroom: 1, refreshRate: 120)
        XCTAssertEqual(sdr.configuration(for: .calibratedV6YouTube).youtubeOutputLevel, 1)
        XCTAssertEqual(hdr.configuration(for: .calibratedV6YouTube).youtubeOutputLevel,
                       HDRConfiguration.calibratedV6YouTube.youtubeOutputLevel)
    }

    /// The fallback shows the plain decode, so it drops the decode trim too.
    func testSDRFallbackDropsTheTrim() {
        let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 1, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)
        let hdr = DisplayCapabilities(screenName: "HDR", potentialHeadroom: 4, currentHeadroom: 2, referenceHeadroom: 1, refreshRate: 120)
        var trimmed = HDRConfiguration.calibratedV6YouTube
        trimmed.youtubeToneTrim = 1
        trimmed.youtubeChromaTrim = 1
        let fallback = sdr.configuration(for: trimmed)
        XCTAssertEqual(fallback.youtubeToneTrim, 0)
        XCTAssertEqual(fallback.youtubeChromaTrim, 0)
        XCTAssertEqual(fallback.youtubeOutputLevel, 1)
        XCTAssertEqual(hdr.configuration(for: trimmed).youtubeToneTrim, 1)
        XCTAssertEqual(hdr.configuration(for: trimmed).youtubeChromaTrim, 1)
    }
}
