import Foundation
import HDRCore

public enum HDRPlayerCLIError: Error, LocalizedError, Equatable {
    case helpRequested
    case missingInput
    case tooManyInputs
    case invalidOption(String)
    case invalidNumber(String)
    case invalidROI(String)
    case unsupportedPreset(String)
    case unsupportedMode(String)

    public var errorDescription: String? {
        switch self {
        case .helpRequested:
            return PlayerOptions.usage
        case .missingInput:
            return "missing input video; pass a path or use --edr-test-pattern"
        case .tooManyInputs:
            return "only one input video is supported"
        case .invalidOption(let option):
            return "unknown option: \(option)"
        case .invalidNumber(let value):
            return "invalid numeric value: \(value)"
        case .invalidROI(let value):
            return "invalid diagnostic ROI: \(value); expected normalized x,y,width,height within 0...1"
        case .unsupportedPreset(let preset):
            return "unsupported preset: \(preset)"
        case .unsupportedMode(let mode):
            return "unsupported player mode: \(mode); the player presentation path currently uses EDR"
        }
    }
}

/// Player levels of `HDRConfiguration.skinHighlightProtection`.
public enum HDRSkinProtection: String, CaseIterable, Sendable {
    case off, weak, on

    public var strength: Float {
        switch self {
        case .off: return 0
        case .weak: return 0.5
        case .on: return 1
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "끔 (기본)"
        case .weak: return "약하게"
        case .on: return "켬"
        }
    }
}

/// Player levels of `HDRConfiguration.highlightAreaAwareness`.
public enum HDRAreaHighlights: String, CaseIterable, Sendable {
    case off, weak, on

    public var strength: Float {
        switch self {
        case .off: return 0
        case .weak: return 0.5
        case .on: return 1
        }
    }

    public var displayName: String {
        switch self {
        case .off: return "끔"
        case .weak: return "약하게"
        case .on: return "켬 (기본)"
        }
    }
}

/// Player levels of `HDRConfiguration.perceptualImpact` and presentation shoulder/chroma punch.
public enum HDRImpact: String, CaseIterable, Sendable {
    case standard, vivid, extreme

    public var strength: Float {
        switch self {
        case .standard: return 0
        case .vivid: return 0.65
        case .extreme: return 1
        }
    }

    public var displayName: String {
        switch self {
        case .standard: return "표준"
        case .vivid: return "선명 (기본)"
        case .extreme: return "극대화"
        }
    }
}

public struct PlayerOptions: Equatable, Sendable {
    /// The player decodes BT.709 SDR as the SDR rendition of a YouTube HDR
    /// (HLG) upload unless told otherwise; Y switches to the plain BT.709
    /// inverse OETF during playback. Calibration presets are unaffected.
    public static let defaultSDRTransferInterpretation: HDRSDRTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain

    /// The player's preset unless told otherwise: `calibrated-v10-youtube`
    /// (v6 with youtube-hlg-lut-v2 and its ICtCp colour offsets at tone 1;
    /// the player default since 2026-11-21, `docs/YOUTUBE_LUT_V10_PRESET_REPORT.md`).
    /// Like every YouTube-decode preset it resolves to `calibrated-v6-youtube`
    /// under the first YouTube decode and to `calibrated-v5` under any other
    /// decode (`HDRPresetResolver.configuration(for:decode:)`).
    /// `calibrated-v6-youtube` (the default until 2026-11-21),
    /// `calibrated-v7-youtube` (v6 plus the decode trim),
    /// `calibrated-v8-youtube` (v6 with the decode trim at tone 0.9, searched
    /// under the dark gate), `calibrated-v9-youtube` (v6 with the static 17^3
    /// LUT trim at tone 0.95, searched the same way) and
    /// `experimental-youtube-tone-trim` / `experimental-youtube-lut` (not
    /// calibrated) are selectable with `--preset` or in settings.
    /// `HDRPresetResolver.productionDefault` (calibration tools, HDRSample,
    /// HDRBenchmark) stays `calibrated-v5`.
    public static let defaultPreset = "calibrated-v10-youtube"

    public var inputURL: URL?
    public var preset: String
    public var paperWhiteNits: Float?
    public var peakNits: Float?
    public var debug: Bool
    public var playFor: TimeInterval?
    public var edrTestPattern: Bool
    public var startFullscreen: Bool
    public var controlledAB: Bool
    public var controlledV6: Bool
    public var diagnosticJSON: Bool
    public var diagnosticROI: HDRDiagnosticROI?
    public var v6Candidate: HDRV6ToneCurveCandidate
    public var v62Candidate: HDRV62ToneCurveCandidate
    public var decodePrecision: HDRDecodePrecision
    public var chromaReconstructionMode: HDRChromaReconstructionMode
    public var sdrTransferInterpretation: HDRSDRTransferInterpretation
    public var gainGuidance: HDRGainGuidance
    /// Convert inputs AVFoundation cannot decode (YouTube VP9/AV1) once
    /// before playback. `--no-convert` turns it off.
    public var convertUndecodable: Bool = true
    /// Where converted inputs go; nil means
    /// `PlayableInputConverter.defaultCacheDirectory()`.
    public var convertDirectory: URL?
    /// MetalFX upscaling before presentation (`--upscale off|1.5x|2x|auto`).
    public var upscale: HDRUpscaleMode = .auto
    /// `HDRConfiguration.skinHighlightProtection` (`--skin-protection off|weak|on`).
    /// Off by default since `calibrated-v6-youtube` became the player default
    /// (and so under v10, which keeps v6's level range): at its output level ordinary faces and cream fabric sit above the
    /// protection's ceiling, so faces turn grey and fabric goes flat
    /// (`docs/KCHOREO_4K_PRESET_REPORT.md`). Turn it on for toon-shaded skin
    /// (MMD, anime) that glows at specular brightness. Calibration presets
    /// keep it off.
    public var skinProtection: HDRSkinProtection = .off
    /// `HDRConfiguration.highlightAreaAwareness` (`--area-highlights off|weak|on`).
    /// On by default: broad bright surfaces stay near SDR white so small
    /// lights stand out, which is what reads as HDR on a display with little
    /// EDR headroom. Calibration presets keep it off.
    public var areaHighlights: HDRAreaHighlights = .on
    /// `HDRConfiguration.perceptualImpact` (`--hdr-impact standard|vivid|extreme`).
    /// Vivid by default: boosts emissive saturated highlights, anchors dark
    /// shadows, sharpens small specular cores and preserves highlight chroma on
    /// constrained EDR displays. Calibration presets keep `perceptualImpact == 0`.
    public var hdrImpact: HDRImpact = .vivid
    /// The presentation shoulder above SDR white (`--shoulder standard|bt2390`).
    /// Presentation only; it does not enter `baseConfiguration()`.
    public var shoulder: HDRShoulder = .standard
    /// Shows the source as plain SDR (the O key): standard decode, no
    /// expansion. A viewing state, not a setting: never parsed or stored.
    public var showsSDROriginal = false
    /// A blind comparison of two presets (`--blind-ab FIRST,SECOND`): the
    /// player shows them only as "A" and "B" and writes the assignment on quit.
    public var blindAB: BlindABPair?
    /// `--blind-ab-shoulder FIRST,SECOND`: `blindAB` then holds two
    /// shoulders (`HDRShoulder` raw values) and the session switches the
    /// presentation shoulder, with preset, impact and decode fixed.
    public var blindABComparesShoulders = false
    /// Where the blind session writes its verdict log and, on quit, the
    /// assignment (`--blind-ab-log DIR`). `parse` resolves it to an absolute
    /// path and creates it when a session is requested.
    public var blindABLog: String = PlayerOptions.defaultBlindABLog
    /// Fixes the blind assignment (`--blind-ab-seed N`, for tests); nil draws
    /// it from `SystemRandomNumberGenerator`.
    public var blindABSeed: UInt64?
    public static let defaultBlindABLog = ".build/blind-ab"

    public init(
        inputURL: URL? = nil,
        preset: String = PlayerOptions.defaultPreset,
        paperWhiteNits: Float? = nil,
        peakNits: Float? = nil,
        debug: Bool = false,
        playFor: TimeInterval? = nil,
        edrTestPattern: Bool = false,
        startFullscreen: Bool = false,
        controlledAB: Bool = false,
        controlledV6: Bool = false,
        diagnosticJSON: Bool = false,
        diagnosticROI: HDRDiagnosticROI? = nil,
        v6Candidate: HDRV6ToneCurveCandidate = .bandLimited055,
        v62Candidate: HDRV62ToneCurveCandidate = .adaptiveCombined,
        decodePrecision: HDRDecodePrecision = .automatic,
        chromaReconstructionMode: HDRChromaReconstructionMode = .nearest,
        sdrTransferInterpretation: HDRSDRTransferInterpretation = PlayerOptions.defaultSDRTransferInterpretation,
        gainGuidance: HDRGainGuidance = .off
    ) {
        self.inputURL = inputURL
        self.preset = preset
        self.paperWhiteNits = paperWhiteNits
        self.peakNits = peakNits
        self.debug = debug
        self.playFor = playFor
        self.edrTestPattern = edrTestPattern
        self.startFullscreen = startFullscreen
        self.controlledAB = controlledAB
        self.controlledV6 = controlledV6
        self.diagnosticJSON = diagnosticJSON
        self.diagnosticROI = diagnosticROI
        self.v6Candidate = v6Candidate
        self.v62Candidate = v62Candidate
        self.decodePrecision = decodePrecision
        self.chromaReconstructionMode = chromaReconstructionMode
        self.sdrTransferInterpretation = sdrTransferInterpretation
        self.gainGuidance = gainGuidance
    }

    public static var usage: String {
        """
        Usage:
          HDRPlayer <video-file> [--preset \(HDRPresetResolver.supportedPresetNames.joined(separator: "|"))] [--debug]   (default \(PlayerOptions.defaultPreset); calibrated-v5 under non-YouTube decodes)
          HDRPlayer <image-file> | <youtube-link>   (a link is downloaded once as H.264 up to 1080p)
          HDRPlayer <video-file> --controlled-ab --debug
          HDRPlayer <video-file> --controlled-v6 --debug
          HDRPlayer <video-file> --debug --diagnostic-json
          HDRPlayer <video-file> --decode-precision automatic|8bit|10bit
          HDRPlayer <video-file> --chroma-reconstruction nearest|siting-aware-bilinear
          HDRPlayer <video-file> --sdr-transfer \(HDRSDRTransferInterpretation.allCases.map(\.cliName).joined(separator: "|"))
          HDRPlayer <video-file> --gain-guidance off|noise-gated
          HDRPlayer <video-file> --skin-protection off|weak|on   (default off; on keeps bright toon skin, e.g. MMD, from glowing)
          HDRPlayer <video-file> --area-highlights off|weak|on   (default on: broad bright surfaces stay near SDR white, small lights stand out)
          HDRPlayer <video-file> --hdr-impact standard|vivid|extreme   (default vivid: stronger specular pop, deeper shadows and richer colour)
          HDRPlayer <video-file> --shoulder standard|bt2390   (curve above SDR white; default standard, bt2390 = BT.2390 EETF, never below standard; opt-in)
          HDRPlayer <video-file> --upscale off|1.5x|2x|auto   (MetalFX, default auto: up to the on-screen size)
          HDRPlayer <youtube.webm> [--convert-dir DIR | --no-convert]   (VP9/AV1 inputs are converted once to HEVC)
          HDRPlayer <video-file> --controlled-ab --debug --diagnostic-roi x,y,width,height
          HDRPlayer <video-file> --paper-white 203 --peak 1000
          HDRPlayer <video-file> --blind-ab PRESET,PRESET [--blind-ab-log DIR]   (blind comparison shown as A/B; default log .build/blind-ab)
          HDRPlayer <video-file> --blind-ab-shoulder standard,bt2390 [--blind-ab-log DIR]   (blind comparison of the shoulder, preset fixed)
          HDRPlayer --edr-test-pattern [--play-for 5]

        SDR is decoded as a YouTube HDR (HLG) rendition by default (youtube-hlg-v2); Y switches to the last other decode
        (bt709-oetf unless bt709-toe, the film decode with deeper shadows and richer colour, was chosen).

        Controls: Space play/pause, Left/Right seek 5s, F fullscreen, Esc exit fullscreen, Y YouTube HDR decode on/off (back to the last other decode), O SDR original on/off,
        B quick V2/V4 A/B toggle, 6 quick V4/V6 candidate toggle, 7 quick V4/V6.2 candidate toggle, D diagnostic dump, Shift-drag generic ROI, Up/Down volume, M mute,
        [ / ] slower / faster, \\ normal speed, , / . previous / next frame,
        Command-Q quit. Blind A/B: X switch A/B, 1 A better, 2 B better, 0 same (B, 6, 7 and Y are off); the assignment is written on quit.
        """
    }

    public static func parse(arguments: [String]) throws -> PlayerOptions {
        var options = PlayerOptions()
        var positional: [String] = []
        var index = 1

        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--help", "-h":
                throw HDRPlayerCLIError.helpRequested
            case "--debug":
                options.debug = true
                index += 1
            case "--edr-test-pattern":
                options.edrTestPattern = true
                index += 1
            case "--fullscreen":
                options.startFullscreen = true
                index += 1
            case "--controlled-ab":
                options.controlledAB = true
                index += 1
            case "--controlled-v6":
                options.controlledV6 = true
                index += 1
            case "--diagnostic-json":
                options.diagnosticJSON = true
                options.debug = true
                index += 1
            case "--diagnostic-roi":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                options.diagnosticROI = try parseROI(value)
                options.debug = true
                index += 2
            case "--preset":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                let normalized = value.lowercased()
                let supported = HDRPresetResolver.supportedPresetNames
                guard supported.contains(normalized) else {
                    throw HDRPlayerCLIError.unsupportedPreset(value)
                }
                options.preset = normalized
                if let candidate = HDRV62ToneCurveCandidate(rawValue: normalized) {
                    options.v62Candidate = candidate
                } else if let candidate = HDRV6ToneCurveCandidate(rawValue: normalized) {
                    options.v6Candidate = candidate
                }
                index += 2
            case "--paper-white":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                options.paperWhiteNits = try parsePositive(value)
                index += 2
            case "--peak":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                options.peakNits = try parsePositive(value)
                index += 2
            case "--decode-precision":
                let value = try valueAfter(argument, arguments: arguments, index: index).lowercased()
                switch value {
                case "automatic":
                    options.decodePrecision = .automatic
                case "8bit", "8-bit":
                    options.decodePrecision = .eightBit
                case "10bit", "10-bit", "p010":
                    options.decodePrecision = .tenBitPreferred
                default:
                    throw HDRPlayerCLIError.invalidOption("unsupported decode precision: \(value)")
                }
                index += 2
            case "--chroma-reconstruction":
                let value = try valueAfter(argument, arguments: arguments, index: index).lowercased()
                switch value {
                case "nearest":
                    options.chromaReconstructionMode = .nearest
                case "siting-aware-bilinear", "bilinear", "siting-aware":
                    options.chromaReconstructionMode = .sitingAwareBilinear
                default:
                    throw HDRPlayerCLIError.invalidOption("unsupported chroma reconstruction: \(value)")
                }
                index += 2
            case "--sdr-transfer":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported SDR transfer interpretation: \(value)")
                }
                options.sdrTransferInterpretation = policy
                index += 2
            case "--gain-guidance":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let guidance = HDRGainGuidance(cliName: value) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported gain guidance: \(value) (off|noise-gated)")
                }
                options.gainGuidance = guidance
                index += 2
            case "--skin-protection":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let level = HDRSkinProtection(rawValue: value.lowercased()) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported skin protection: \(value) (off|weak|on)")
                }
                options.skinProtection = level
                index += 2
            case "--area-highlights":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let level = HDRAreaHighlights(rawValue: value.lowercased()) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported area highlights: \(value) (off|weak|on)")
                }
                options.areaHighlights = level
                index += 2
            case "--hdr-impact":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let level = HDRImpact(rawValue: value.lowercased()) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported HDR impact: \(value) (standard|vivid|extreme)")
                }
                options.hdrImpact = level
                index += 2
            case "--shoulder":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let shoulder = HDRShoulder(rawValue: value.lowercased()) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported shoulder: \(value) (standard|bt2390)")
                }
                options.shoulder = shoulder
                index += 2
            case "--upscale":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let mode = HDRUpscaleMode(cliName: value) else {
                    throw HDRPlayerCLIError.invalidOption("unsupported upscale: \(value) (off|1.5x|2x|auto)")
                }
                options.upscale = mode
                index += 2
            case "--no-convert":
                options.convertUndecodable = false
                index += 1
            case "--convert-dir":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                options.convertDirectory = URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
                index += 2
            case "--play-for":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                let seconds = try parsePositive(value)
                options.playFor = TimeInterval(seconds)
                index += 2
            case "--blind-ab":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard !options.blindABComparesShoulders else {
                    throw HDRPlayerCLIError.invalidOption("--blind-ab and --blind-ab-shoulder cannot be combined")
                }
                options.blindAB = try parseBlindABPair(value)
                index += 2
            case "--blind-ab-shoulder":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard options.blindAB == nil else {
                    throw HDRPlayerCLIError.invalidOption("--blind-ab and --blind-ab-shoulder cannot be combined")
                }
                options.blindAB = try parseBlindABShoulders(value)
                options.blindABComparesShoulders = true
                index += 2
            case "--blind-ab-log":
                options.blindABLog = try valueAfter(argument, arguments: arguments, index: index)
                index += 2
            case "--blind-ab-seed":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard let seed = UInt64(value) else { throw HDRPlayerCLIError.invalidNumber(value) }
                options.blindABSeed = seed
                index += 2
            case "--mode":
                let value = try valueAfter(argument, arguments: arguments, index: index)
                guard value.lowercased() == "edr" else {
                    throw HDRPlayerCLIError.unsupportedMode(value)
                }
                index += 2
            default:
                if argument.hasPrefix("-") {
                    throw HDRPlayerCLIError.invalidOption(argument)
                }
                positional.append(argument)
                index += 1
            }
        }

        guard positional.count <= 1 else { throw HDRPlayerCLIError.tooManyInputs }
        if let path = positional.first {
            // A YouTube link is downloaded before playback; anything else is a file.
            if YouTubeLink.videoID(from: path) != nil, path.contains("youtu"), let link = URL(string: path.hasPrefix("http") ? path : "https://" + path) {
                options.inputURL = link
            } else {
                options.inputURL = URL(fileURLWithPath: path).standardizedFileURL
            }
        }
        guard options.edrTestPattern || options.inputURL != nil else {
            throw HDRPlayerCLIError.missingInput
        }
        if options.edrTestPattern {
            options.inputURL = nil
        }
        // Relative to the working directory at launch, like every other path.
        options.blindABLog = URL(fileURLWithPath: options.blindABLog, isDirectory: true).standardizedFileURL.path
        if options.blindAB != nil {
            guard !options.controlledAB, !options.controlledV6 else {
                throw HDRPlayerCLIError.invalidOption("--blind-ab cannot be combined with a controlled comparison (it shows named presets)")
            }
            try FileManager.default.createDirectory(atPath: options.blindABLog, withIntermediateDirectories: true)
        }
        return options
    }

    /// `HDRConfiguration.chromaExpansion` of the film decode ("영화·드라마
    /// SDR"). Graded masters are more colourful than their SDR; see
    /// `docs/FILM_CHROMA_EXPANSION_REPORT.md` for how this was chosen.
    public static let filmChromaExpansion: Float = 1.25

    /// Only the film decode expands colour; YouTube renditions are already
    /// slightly over-saturated and plain SDR keeps its colour.
    public static func chromaExpansion(for policy: HDRSDRTransferInterpretation) -> Float {
        policy == .bt709InverseOETFShadowToe ? filmChromaExpansion : 1
    }

    /// Whether a decode switch must rebuild the whole configuration: a
    /// YouTube-decode preset (`calibrated-v6-youtube`, `calibrated-v7-youtube`)
    /// resolves to another preset under the other decodes
    /// (`HDRPresetResolver.configuration(for:decode:)`).
    public var decodeSwitchChangesPreset: Bool {
        HDRPresetResolver.youtubeDecodePresets.contains(preset.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    public func baseConfiguration() throws -> HDRConfiguration {
        guard var configuration = HDRPresetResolver.configuration(for: preset, decode: sdrTransferInterpretation) else {
            throw HDRPlayerCLIError.unsupportedPreset(preset)
        }
        configuration.outputMode = .edr
        if let paperWhiteNits { configuration.paperWhiteNits = paperWhiteNits }
        if let peakNits { configuration.peakNits = peakNits }
        // A preset's measured peak (`youtubePeakScale`) holds only for its own curve.
        if paperWhiteNits != nil || peakNits != nil { configuration.youtubePeakScale = 1 }
        configuration.inputFallbackPolicy = .bt709VideoRange
        configuration.chromaReconstructionMode = chromaReconstructionMode
        configuration.sdrTransferInterpretation = sdrTransferInterpretation
        configuration.skinHighlightProtection = skinProtection.strength
        configuration.highlightAreaAwareness = areaHighlights.strength
        configuration.perceptualImpact = hdrImpact.strength
        configuration.chromaExpansion = Self.chromaExpansion(for: sdrTransferInterpretation)
        configuration.gainGuidance = gainGuidance
        if showsSDROriginal {
            // The source as plain SDR: no curve expansion, no shadow change,
            // the standard decode, so nothing rises above SDR white.
            configuration.highlightStrength = 0
            configuration.shadowProtection = 0
            configuration.skinHighlightProtection = 0
            configuration.highlightAreaAwareness = 0
            configuration.perceptualImpact = 0
            configuration.chromaExpansion = 1
            configuration.gainGuidance = .off
            configuration.sdrTransferInterpretation = .bt709InverseOETFSceneLinear
        }
        return try configuration.validated()
    }

    /// A copy with `change` applied to the converted picture. Any setting
    /// change ends the SDR-original view.
    public func applying(_ change: (inout PlayerOptions) -> Void) -> PlayerOptions {
        var next = self
        next.showsSDROriginal = false
        change(&next)
        return next
    }

    private static func valueAfter(_ option: String, arguments: [String], index: Int) throws -> String {
        guard index + 1 < arguments.count else {
            throw HDRPlayerCLIError.invalidOption("\(option) requires a value")
        }
        return arguments[index + 1]
    }

    private static func parseBlindABPair(_ value: String) throws -> BlindABPair {
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard names.count == 2 else {
            throw HDRPlayerCLIError.invalidOption("--blind-ab needs two presets: FIRST,SECOND")
        }
        for name in names where !HDRPresetResolver.supportedPresetNames.contains(name) {
            throw HDRPlayerCLIError.unsupportedPreset(name)
        }
        guard names[0] != names[1] else {
            throw HDRPlayerCLIError.invalidOption("--blind-ab needs two different presets")
        }
        return BlindABPair(first: names[0], second: names[1])
    }

    private static func parseBlindABShoulders(_ value: String) throws -> BlindABPair {
        let names = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        guard names.count == 2 else {
            throw HDRPlayerCLIError.invalidOption("--blind-ab-shoulder needs two shoulders: FIRST,SECOND")
        }
        for name in names where HDRShoulder(rawValue: name) == nil {
            throw HDRPlayerCLIError.invalidOption("unsupported shoulder: \(name) (standard|bt2390)")
        }
        guard names[0] != names[1] else {
            throw HDRPlayerCLIError.invalidOption("--blind-ab-shoulder needs two different shoulders")
        }
        return BlindABPair(first: names[0], second: names[1])
    }

    private static func parsePositive(_ value: String) throws -> Float {
        guard let number = Float(value), number.isFinite, number > 0 else {
            throw HDRPlayerCLIError.invalidNumber(value)
        }
        return number
    }

    private static func parseROI(_ value: String) throws -> HDRDiagnosticROI {
        let components = value.split(separator: ",", omittingEmptySubsequences: false)
        guard components.count == 4,
              let x = Float(components[0]),
              let y = Float(components[1]),
              let width = Float(components[2]),
              let height = Float(components[3]),
              x.isFinite, y.isFinite, width.isFinite, height.isFinite,
              x >= 0, y >= 0, width > 0, height > 0,
              x + width <= 1, y + height <= 1 else {
            throw HDRPlayerCLIError.invalidROI(value)
        }
        return HDRDiagnosticROI(x: x, y: y, width: width, height: height)
    }
}
