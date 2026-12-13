import Foundation
import Metal
import HDRCore

/// Preset study for SDR that YouTube derived automatically from an HLG upload,
/// scored the way the player shows it: the player's default decode
/// (`youtube-hlg-v2`) followed by the preset.
///
/// The V4 runner cannot answer this. Its declared-source path replaces the
/// preset on these pairs with a fixed reconstruction (no expansion), so every
/// candidate scores the same there, and its baselines keep their historical
/// decode. Here the decode is held fixed and only the preset changes.
///
/// Two yardsticks, both at v5's paper white (EDR 1.0 = SDR white = 203.3
/// nits, the convention of `scripts/append_master_panel.py`):
/// - `absolute`: no level normalization. This is the level the player shows,
///   and the search objective.
/// - `shape`: one gain per content family (`family-midtone-gain`, the
///   objective `calibrated-v5` was selected with). A candidate must not lose
///   to v5 here either.
/// Hard-safety observations are always unscaled. V4 weights throughout.
///
/// The first study (`results/kchoreo-4k/shape-only-6d/`) searched the six
/// curve values under `shape` alone. Its winner was the decode with no
/// expansion, which scores well on shape but sits about 5x below the masters
/// on screen: the YouTube decode returns light relative to the HLG peak. The
/// seventh value, `outputLevel` (`HDRConfiguration.youtubeOutputLevel`), is
/// the missing dimension.
///
/// Gates (fixed before the second search, on Tune/Validation evidence only).
/// With level free, one-sided gates move in opposite directions: shadow lift
/// rises with level, black crush falls. Anchoring both on one row pins the
/// level beside that row (on v5 the lift gate capped level at about 2.6). Each
/// gate is therefore anchored on the row that is conservative on its side:
/// - black crush, shadow error, temporal flicker, clipping, per-pair
///   catastrophic regression, and on Validation highlight / midtone / hue
///   regression: against v5 under the YouTube decode, the preset replaced;
/// - shadow lift: against the reference-white decode (the declared
///   reconstruction already promoted for these families) + 0.005;
/// - objective: below v5 on both yardsticks.
///
/// A later study anchors on another preset (`--anchor`, e.g.
/// `calibrated-v6-youtube`): that preset under the YouTube decode replaces v5
/// in every gate above and in the verdict, and v5 is only reported. `--trim`
/// adds the two decode-trim strengths (`HDRConfiguration.youtubeToneTrim`,
/// `youtubeChromaTrim`) to the searched values.
///
/// Splits are by upload. `search` and `check` read only Tune and Validation;
/// `test` reads only Test, once, after the candidate is fixed.
public struct PresetStudyManifest: Codable, Sendable {
    public struct Pair: Codable, Sendable {
        public var id: String
        public var video: String
        public var split: String
        public var contentFamily: String
        public var sdr: String
        public var hdr: String
        /// SDR start minus HDR start of the window's sections (the v10 Test
        /// manifest); nil in manifests that do not record it.
        public var sdrMinusHDRStartSeconds: Double?
    }

    public var version: Int
    public var pairs: [Pair]

    public static func load(from url: URL) throws -> PresetStudyManifest {
        let manifest = try JSONDecoder().decode(PresetStudyManifest.self, from: Data(contentsOf: url))
        let splits = Set(manifest.pairs.map(\.split))
        guard splits.isSubset(of: ["tune", "validation", "test"]),
              Set(manifest.pairs.map(\.id)).count == manifest.pairs.count else {
            throw CalibrationError.invalidManifest("preset-study manifest: unknown split or duplicate pair ID")
        }
        // An upload belongs to exactly one split.
        let splitByVideo = Dictionary(grouping: manifest.pairs, by: \.video).mapValues { Set($0.map(\.split)) }
        if let leak = splitByVideo.first(where: { $0.value.count > 1 }) {
            throw CalibrationError.invalidManifest("preset-study manifest: upload \(leak.key) is in several splits")
        }
        return manifest
    }
}

/// The values a preset contributes to the player's picture under the YouTube
/// decode. In EDR playback paper white enters only through peak / paper
/// white, so the shape carries that ratio; a preset built from it keeps v5's
/// paper white.
public struct PresetStudyShape: Codable, Equatable, Sendable {
    public var peakRatio: Float
    public var highlightStrength: Float
    public var contrastStrength: Float
    public var saturationCompensation: Float
    public var shadowProtection: Float
    public var temporalStability: Float
    /// `HDRConfiguration.youtubeOutputLevel`.
    public var outputLevel: Float
    /// `HDRConfiguration.masteringHeadroom`; nil = `peakRatio` (the search).
    /// A shipped preset sets it to the curve's value at luminance 1, the
    /// largest it can emit, so the presentation maps no unused headroom.
    public var masteringHeadroom: Float?
    /// `HDRConfiguration.youtubeToneTrim` / `youtubeChromaTrim`; nil = 0 (the
    /// first study and every preset before v7).
    public var toneTrim: Float?
    public var chromaTrim: Float?
    /// `HDRConfiguration.youtubeTrimTable` by its study name
    /// (`HDRYouTubeTrimTable.studyName`: "lut" for youtube-hlg-lut-v1,
    /// "lut-v2-709" / "lut-v2-scale" / "lut-v2-offsets" for youtube-hlg-lut-v2);
    /// nil is the 13x3 grid (every shape before v9).
    public var trimTable: String?
    /// `HDRConfiguration.sceneStatisticsGridWidth` / `sdrDequantizeStrength`;
    /// nil = 16 / 0 (every shape before the 2026-12 quality checks).
    public var sceneStatisticsGridWidth: Int?
    public var sdrDequantizeStrength: Float?
    /// The spatial deblock (`HDRConfiguration.sdrDeblockStrength`, `…MaxLevel`,
    /// `…RangeCodes`, `…ClampCodes`, `…GradientGate`); nil = the configuration
    /// default (0, 128, 1, 1, true; every shape before the 2026-12 deblock check).
    /// The temporal deblock is not carried: scoring samples frames independently.
    public var sdrDeblockStrength: Float?
    public var sdrDeblockMaxLevel: Int?
    public var sdrDeblockRangeCodes: Float?
    public var sdrDeblockClampCodes: Float?
    public var sdrDeblockGradientGate: Bool?

    /// The tone curve's largest value: luminance 1 (V4: shoulder 1, low-mid
    /// transition 1, no shadow weight) at the temporal factor's upper bound
    /// (`HDRTemporalControlState.adaptation(for:)`, 1.06), capped at the peak
    /// ratio. Test scored the candidate at 1 + (P-1)s*1.08; scores were the
    /// same there and at headroom = P, so this value in between scores the same.
    public var curveMaximum: Float {
        min(peakRatio, 1 + (peakRatio - 1) * min(highlightStrength * 1.06, 1) * 1.08)
    }

    public init(
        peakRatio: Float, highlightStrength: Float, contrastStrength: Float,
        saturationCompensation: Float, shadowProtection: Float, temporalStability: Float,
        outputLevel: Float = 1
    ) {
        self.peakRatio = peakRatio
        self.highlightStrength = highlightStrength
        self.contrastStrength = contrastStrength
        self.saturationCompensation = saturationCompensation
        self.shadowProtection = shadowProtection
        self.temporalStability = temporalStability
        self.outputLevel = outputLevel
    }

    public init(preset configuration: HDRConfiguration) {
        self.init(
            peakRatio: configuration.peakNits / configuration.paperWhiteNits,
            highlightStrength: configuration.highlightStrength,
            contrastStrength: configuration.contrastStrength,
            saturationCompensation: configuration.saturationCompensation,
            shadowProtection: configuration.shadowProtection,
            temporalStability: configuration.temporalStability,
            outputLevel: configuration.youtubeOutputLevel
        )
        let ratio = configuration.peakNits / configuration.paperWhiteNits
        masteringHeadroom = abs(configuration.masteringHeadroom - ratio) > 1e-4 ? configuration.masteringHeadroom : nil
        toneTrim = configuration.youtubeToneTrim > 0 ? configuration.youtubeToneTrim : nil
        chromaTrim = configuration.youtubeChromaTrim > 0 ? configuration.youtubeChromaTrim : nil
        trimTable = configuration.youtubeTrimTable == .grid ? nil : configuration.youtubeTrimTable.studyName
        sceneStatisticsGridWidth = configuration.sceneStatisticsGridWidth == 16 ? nil : configuration.sceneStatisticsGridWidth
        sdrDequantizeStrength = configuration.sdrDequantizeStrength > 0 ? configuration.sdrDequantizeStrength : nil
        if configuration.sdrDeblockStrength > 0 {
            sdrDeblockStrength = configuration.sdrDeblockStrength
            sdrDeblockMaxLevel = configuration.sdrDeblockMaxLevel == 128 ? nil : configuration.sdrDeblockMaxLevel
            sdrDeblockRangeCodes = configuration.sdrDeblockRangeCodes == 1 ? nil : configuration.sdrDeblockRangeCodes
            sdrDeblockClampCodes = configuration.sdrDeblockClampCodes == 1 ? nil : configuration.sdrDeblockClampCodes
            sdrDeblockGradientGate = configuration.sdrDeblockGradientGate ? nil : false
        }
    }

    /// Whether either trim is above 0.
    public var hasTrim: Bool { (toneTrim ?? 0) > 0 || (chromaTrim ?? 0) > 0 }

    /// Parameters for one evaluation of this shape under `decode`.
    func parameters(
        paperWhiteNits: Float,
        decode: HDRSDRTransferInterpretation,
        areaAwareness: Float? = nil,
        skinProtection: Float? = nil
    ) -> CalibrationParameters {
        CalibrationParameters(
            paperWhiteNits: paperWhiteNits,
            peakNits: paperWhiteNits * peakRatio,
            highlightStrength: highlightStrength,
            contrastStrength: contrastStrength,
            saturationCompensation: saturationCompensation,
            shadowProtection: shadowProtection,
            temporalStability: temporalStability,
            displayHeadroom: masteringHeadroom ?? peakRatio,
            toneCurveRevision: HDRToneCurveRevision.sceneRelativeV4.rawValue,
            sdrTransferInterpretation: decode == .default ? nil : decode.rawValue,
            highlightAreaAwareness: areaAwareness,
            skinHighlightProtection: skinProtection,
            youtubeOutputLevel: outputLevel == 1 ? nil : outputLevel,
            youtubeToneTrim: toneTrim.flatMap { $0 > 0 ? $0 : nil },
            youtubeChromaTrim: chromaTrim.flatMap { $0 > 0 ? $0 : nil },
            youtubeTrimTable: trimTable,
            sceneStatisticsGridWidth: sceneStatisticsGridWidth,
            sdrDequantizeStrength: sdrDequantizeStrength,
            sdrDeblockStrength: sdrDeblockStrength,
            sdrDeblockMaxLevel: sdrDeblockMaxLevel,
            sdrDeblockRangeCodes: sdrDeblockRangeCodes,
            sdrDeblockClampCodes: sdrDeblockClampCodes,
            sdrDeblockGradientGate: sdrDeblockGradientGate
        )
    }
}

public enum PresetStudy {
    public static let decode: HDRSDRTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
    /// v5's paper white: EDR 1.0 = SDR white = 203.3 nits for both yardsticks.
    public static let scoringPaperWhiteNits: Float = HDRConfiguration.calibratedV5.paperWhiteNits

    struct Bounds {
        static let peakRatio: ClosedRange<Float> = 1.25...10
        static let highlightStrength: ClosedRange<Float> = 0...1
        static let contrastStrength: ClosedRange<Float> = 0...1
        static let saturationCompensation: ClosedRange<Float> = 0...1
        static let shadowProtection: ClosedRange<Float> = 0...1
        static let temporalStability: ClosedRange<Float> = 0.20...0.98
        static let outputLevel: ClosedRange<Float> = 1...8
        static let trim: ClosedRange<Float> = 0...1
        static var all: [ClosedRange<Float>] {
            [peakRatio, highlightStrength, contrastStrength, saturationCompensation, shadowProtection,
             temporalStability, outputLevel]
        }
    }

    public struct Row: Codable, Sendable {
        public var id: String
        public var stage: String
        public var split: String
        public var shape: PresetStudyShape?
        public var parameters: CalibrationParameters
        /// Absolute at 203.3-nit white (the search objective).
        public var metrics: V2MetricBreakdown
        public var pairObjectives: [String: Double]
        /// Shape-only (family-midtone-gain) at the same white.
        public var shapeMetrics: V2MetricBreakdown
        public var shapePairObjectives: [String: Double]
        public var levelGain: Double?
        public var constraintsPassed: Bool?
        public var rejectionReasons: [String]
        /// Per window: dark slope loss and black crush (calibrated-v8-youtube's
        /// dark gate). Absent in results written before it.
        public var pairDarkMetrics: [String: PairDarkMetrics]?
        /// Per window: the colour yardstick (`ColourYardstick`, absolute
        /// engine). Absent in results written before it.
        public var pairColourDeltaEITP: [String: Double]?
    }

    public struct SearchReport: Codable, Sendable {
        public var generatedAt: String
        public var manifest: String
        public var decode: String
        public var scoringPaperWhiteNits: Float
        /// The anchor preset (`--anchor`); nil in reports of the first study (`calibrated-v5`).
        public var anchor: String?
        public var tunePairs: [String]
        public var validationPairs: [String]
        /// Pairs the preparation rejected (alignment policy), before any scoring.
        public var excludedPairs: [String: String]
        public var baselines: [Row]
        public var candidates: [Row]
        public var validated: [Row]
        public var selectedID: String?
        public var selected: PresetStudyShape?
        public var selectionReason: String
        /// The selection across colour forms (`selectAcrossForms`, the grid search); nil in reports written before
        /// it and in the other searches.
        public var selection: FormSelection?
    }

    /// The Test report. Since calibrated-v10-youtube's one-shot Test, `candidates` holds every scored candidate's
    /// result; the single-candidate fields (`candidateFile`, `candidate`, `verdict` and the ratios) are kept and
    /// filled from the first candidate, so the earlier reports decode and read as before.
    public struct TestReport: Codable, Sendable {
        public var generatedAt: String
        public var manifest: String
        public var candidateFile: String
        public var candidate: PresetStudyShape
        public var successCriterion: String
        /// The first candidate's verdict; each candidate's is in `candidates`.
        public var verdict: String
        public var testPairs: [String]
        /// Every Test window the preparation left out, before any score (alignment policy, and since 2026-11-18 a
        /// transient frame-read failure that persisted after retries), ID → reason.
        public var excludedPairs: [String: String]
        /// The part of `excludedPairs` left out because a transient frame read (`CalibrationError.frameReadFailed`)
        /// still failed after retries (owner, 2026-11-18); nil in reports written before.
        public var frameReadExcludedPairs: [String: String]?
        public var rows: [Row]
        /// The anchor preset (`--anchor`); nil in the first study's report (`calibrated-v5`).
        public var anchor: String?
        /// Candidate / anchor per pair. The names date from the first study,
        /// whose anchor was v5; with `anchor` set they are against that preset.
        public var candidateOverV5ByPair: [String: Double]
        public var shapeCandidateOverV5ByPair: [String: Double]
        public var playerDefaultsCandidateOverV5ByPair: [String: Double]
        /// `familySummary`; nil in the first study's report.
        public var candidateOverAnchorByFamily: [String: [String: Double]]?
        /// Per window, candidate / beat preset, absolute (calibrated-v8-youtube).
        public var candidateOverBeatByPair: [String: Double]?
        /// Every scored candidate, in `--candidate` order; nil in reports written before the one-shot Test.
        public var candidates: [TestCandidateResult]?
    }

    public static let defaultAnchor = "calibrated-v5"
    public static let phases = ["search", "check", "test", "crosscheck", "dark-gate", "window-offsets"]

    public struct Options: Equatable, Sendable {
        public var manifestPath: String?
        public var outputDirectory: String?
        public var phase: String?
        /// `--candidate FILE`, at most twice: `check` and `test` score both ("candidate", then "rival709"); the other
        /// phases take one.
        public var candidatePaths: [String] = []
        /// The first `--candidate`.
        public var candidatePath: String? {
            get { candidatePaths.first }
            set { candidatePaths = newValue.map { [$0] } ?? [] }
        }
        public var globalCount = 128
        public var localCount = 64
        /// 1 = the first study's local step; 2 adds a second round at half the radius.
        public var localRounds = 1
        /// A `HDRPresetResolver` name: the preset every gate and the verdict compare against.
        public var anchor = PresetStudy.defaultAnchor
        /// Search the two decode-trim strengths as well (nine values instead of seven).
        public var searchTrim = false
        public var v4ManifestPath: String?
        public var excludedFamilies: [String] = []
        /// `--grid tone-level`: calibrated-v8-youtube's fixed tone × level grid.
        public var searchGrid = false
        /// `--dark-gate FILE`: the frozen dark gate (`dark-gate` phase).
        public var darkGatePath: String?
        /// `--beat PRESET`: a second preset the candidate must also beat.
        public var beat: String?
        /// `--trim-table grid|lut|lut-v2-709|lut-v2-scale|lut-v2-offsets`
        /// (`HDRYouTubeTrimTable.studyName`): the table the tone × level grid's trim reads.
        public var trimTable: HDRYouTubeTrimTable = .grid
        /// `--colour-forms lut-v2-scale,lut-v2-offsets`: the colour forms the grid's shortlist is also evaluated
        /// under (on Tune and Validation) and selected across (`selectAcrossForms`); empty = rival only.
        public var colourForms: [HDRYouTubeTrimTable] = []
        /// `--resume`: continue the phase's `*.progress.jsonl` instead of refusing it.
        public var resume = false
        /// `--resume-sealed` (`test` only): continue a sealed one-shot Test that stopped before its report, once,
        /// preparing Test a second time and scoring only the rows missing from `test.progress.jsonl`. Opt-in: used
        /// only with the owner's explicit approval at run time.
        public var resumeSealed = false

        public init() {}
    }

    /// "calibrated-v5" -> "v5", "calibrated-v6-youtube" -> "v6".
    static func anchorLabel(_ anchor: String) -> String {
        var label = Substring(anchor)
        if label.hasPrefix("calibrated-") { label = label.dropFirst("calibrated-".count) }
        if label.hasSuffix("-youtube") { label = label.dropLast("-youtube".count) }
        return String(label)
    }

    /// The anchor preset under the YouTube decode: row ID and shape.
    static func anchorRow(_ anchor: String) throws -> (id: String, shape: PresetStudyShape) {
        guard let configuration = HDRPresetResolver.configuration(for: anchor) else {
            throw CalibrationError.invalidManifest("preset-study: unknown anchor preset \(anchor)")
        }
        return ("\(anchorLabel(anchor))-youtube", PresetStudyShape(preset: configuration))
    }

    static func verdict(anchor: String, wins: Bool) -> String {
        (wins ? "CANDIDATE_BEATS_" : "CANDIDATE_DOES_NOT_BEAT_") + anchorLabel(anchor).uppercased()
    }

    /// With a beat preset the verdict names it: the candidate must beat both.
    static func verdict(anchor: String, beat: String?, wins: Bool) -> String {
        verdict(anchor: beat ?? anchor, wins: wins)
    }

    /// Below every row on both yardsticks.
    static func beatsAll(_ candidate: Row, _ rows: [Row]) -> Bool {
        rows.allSatisfy {
            candidate.metrics.objective < $0.metrics.objective && candidate.shapeMetrics.objective < $0.shapeMetrics.objective
        }
    }

    /// Preregistered before Test is read (calibrated-v8-youtube: anchor and beat).
    public static func successCriterion(anchor: String, beat: String?) -> String {
        guard let beat else { return successCriterion(anchor: anchor) }
        return "On Test, the candidate's objective is below \(anchor)'s and below \(beat)'s on both yardsticks (absolute " +
            "and shape, 203.3-nit white, preset settings: skin protection and area-aware highlights off, decode " +
            "youtube-hlg-v2), pooled over all Test windows. Reported, not gated: per-family subsets, per-window ratios, " +
            "the player's defaults (area-aware highlights on, skin protection off), the dark numbers, v5, and the " +
            "reference-white decode with no expansion."
    }

    /// Preregistered before Test is read.
    public static func successCriterion(anchor: String) -> String {
        if anchor == defaultAnchor {
            return "On Test, the candidate's objective is below v5-youtube's and below v5-plain's on both yardsticks " +
                "(absolute and shape, 203.3-nit white, preset settings: skin protection and area-aware highlights off). " +
                "Reported, not gated: the reference-white decode with no expansion, and the player-default rows."
        }
        return "On Test, the candidate's objective is below \(anchor)'s on both yardsticks (absolute and shape, " +
            "203.3-nit white, preset settings: skin protection and area-aware highlights off, decode youtube-hlg-v2), " +
            "pooled over all Test windows. Reported, not gated: per-family subsets, per-window ratios, v5, the " +
            "reference-white decode with no expansion, and the player-default rows."
    }

    // MARK: - CLI

    public static func parse(arguments: [String]) throws -> Options {
        var options = Options()
        var index = 0
        func value() throws -> String {
            guard index + 1 < arguments.count else { throw CalibrationError.invalidManifest("preset-study: \(arguments[index]) needs a value") }
            index += 1
            return arguments[index]
        }
        func count(atLeast minimum: Int, atMost maximum: Int = .max) throws -> Int {
            let option = arguments[index]
            let text = try value()
            guard let number = Int(text), number >= minimum, number <= maximum else {
                throw CalibrationError.invalidManifest("preset-study: \(option) \(text) is not a count in \(minimum)...\(maximum == .max ? "" : String(maximum))")
            }
            return number
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--manifest": options.manifestPath = try value()
            case "--output-dir": options.outputDirectory = try value()
            case "--phase": options.phase = try value()
            case "--candidate":
                guard options.candidatePaths.count < 2 else {
                    throw CalibrationError.invalidManifest("preset-study: --candidate is given at most twice")
                }
                options.candidatePaths.append(try value())
            case "--colour-forms":
                let names = try value().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                var forms: [HDRYouTubeTrimTable] = []
                for name in names {
                    guard let form = HDRYouTubeTrimTable(studyName: name), form.hasColourStep, !forms.contains(form) else {
                        let allowed = HDRYouTubeTrimTable.allCases.filter(\.hasColourStep).map(\.studyName).joined(separator: ",")
                        throw CalibrationError.invalidManifest(
                            "preset-study: --colour-forms takes distinct colour-step forms (\(allowed)), not \(name)")
                    }
                    forms.append(form)
                }
                options.colourForms = forms
            case "--global": options.globalCount = try count(atLeast: 0)
            case "--local": options.localCount = try count(atLeast: 0)
            case "--local-rounds": options.localRounds = try count(atLeast: 1, atMost: 2)
            case "--anchor":
                options.anchor = try value().trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                _ = try anchorRow(options.anchor)
            case "--trim": options.searchTrim = true
            case "--grid":
                let grid = try value()
                guard grid == "tone-level" else { throw CalibrationError.invalidManifest("preset-study: unknown grid \(grid)") }
                options.searchGrid = true
            case "--dark-gate": options.darkGatePath = try value()
            case "--trim-table":
                let name = try value()
                guard let table = HDRYouTubeTrimTable(studyName: name) else {
                    let names = HDRYouTubeTrimTable.allCases.map(\.studyName).joined(separator: "|")
                    throw CalibrationError.invalidManifest("preset-study: unknown trim table \(name) (\(names))")
                }
                options.trimTable = table
            case "--beat":
                options.beat = try value().trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                _ = try anchorRow(options.beat!)
            case "--resume": options.resume = true
            case "--resume-sealed": options.resumeSealed = true
            case "--v4-manifest": options.v4ManifestPath = try value()
            case "--exclude-families": options.excludedFamilies = try value().split(separator: ";").map(String.init)
            default: throw CalibrationError.invalidManifest("preset-study: unknown option \(arguments[index])")
            }
            index += 1
        }
        return options
    }

    public static func runCLI(arguments: [String]) async throws {
        let options = try parse(arguments: arguments)
        guard let outputDirectory = options.outputDirectory, let phase = options.phase else {
            throw CalibrationError.invalidManifest(
                "usage: HDRCalibrate preset-study --manifest M --output-dir D --phase search|check|test|crosscheck|dark-gate|window-offsets " +
                    "[--candidate selected.json [--candidate rival-709.json]] [--global 128 --local 64 --local-rounds 1] " +
                    "[--anchor calibrated-v5] [--trim] [--grid tone-level --dark-gate F --trim-table T " +
                    "--colour-forms lut-v2-scale,lut-v2-offsets --beat P] " +
                    "[--v4-manifest M --exclude-families \"A;B\"] [--resume] " +
                    "[--resume-sealed: test only; continues a sealed Test once; use only with the owner's explicit approval]"
            )
        }
        if options.resumeSealed, phase != "test" {
            throw CalibrationError.invalidManifest("preset-study: --resume-sealed applies to --phase test only")
        }
        if options.resume, phase == "test" {
            throw CalibrationError.invalidManifest(
                "preset-study test is not resumed with --resume (Test is read once); --resume-sealed continues a sealed run " +
                    "once, and only with the owner's explicit approval")
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func url(_ path: String) -> URL { URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL }
        let output = url(outputDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CalibrationError.incompleteEvaluation("no Metal device")
        }
        func manifest() throws -> URL {
            guard let manifestPath = options.manifestPath else { throw CalibrationError.invalidManifest("preset-study \(phase) needs --manifest") }
            return url(manifestPath)
        }
        func candidate() throws -> URL {
            guard let candidatePath = options.candidatePath else { throw CalibrationError.invalidManifest("preset-study \(phase) needs --candidate") }
            guard options.candidatePaths.count == 1 else {
                throw CalibrationError.invalidManifest("preset-study \(phase) takes one --candidate (only check and test take two)")
            }
            return url(candidatePath)
        }
        guard phases.contains(phase) else { throw CalibrationError.invalidManifest("preset-study: unknown phase \(phase)") }
        // [scoring-parallel] SDR2HDR_SCORING_THREADS / SDR2HDR_SCORING_PARALLEL=0.
        log(ScoringParallelism.summary)
        switch phase {
        case "window-offsets":
            try await windowOffsets(manifestURL: try manifest(), output: output, device: device, resume: options.resume)
        case "dark-gate":
            try await darkGate(manifestURL: try manifest(), output: output, device: device, anchor: options.anchor,
                               resume: options.resume)
        case "search":
            do {
                try await search(manifestURL: try manifest(), output: output, device: device, options: options)
            } catch let stop as NoCandidate {
                // search.json (with the reason) is written; no shape is.
                log("no v10 candidate: \(stop.reason)")
                exit(NoCandidate.exitCode)
            }
        case "check":
            try await check(manifestURL: try manifest(), output: output, device: device,
                            candidateURLs: options.candidatePaths.map(url), anchor: options.anchor, resume: options.resume)
        case "test":
            try await test(manifestURL: try manifest(), output: output, device: device,
                           candidateURLs: options.candidatePaths.map(url), anchor: options.anchor, beat: options.beat,
                           resumeSealed: options.resumeSealed)
        case "crosscheck":
            guard let v4ManifestPath = options.v4ManifestPath else { throw CalibrationError.invalidManifest("preset-study crosscheck needs --v4-manifest") }
            try await crosscheck(
                v4ManifestURL: url(v4ManifestPath), excludedFamilies: Set(options.excludedFamilies), output: output,
                device: device, candidateURL: try candidate()
            )
        default:
            throw CalibrationError.invalidManifest("preset-study: unknown phase \(phase)")
        }
    }

    // MARK: - Engines

    /// One engine renders each pair once; absolute and shape-only scoring
    /// (one level gain per content family) share that render.
    struct Engines {
        let engine: V2EvaluationEngine
        let familyByPairID: [String: String]

        func releaseEvaluators() {
            engine.releaseEvaluators()
        }
    }

    static func makeEngines(device: MTLDevice, familyByPairID: [String: String], declaredPairIDs: Set<String>) -> Engines {
        let weights = V4CalibrationConfiguration().weights
        let engine = V2EvaluationEngine(device: device, weights: weights)
        // Only the declared reference row carries a declared policy.
        engine.configureDeclaredSource(pairIDs: declaredPairIDs)
        return Engines(engine: engine, familyByPairID: familyByPairID)
    }

    static func makeEngines(device: MTLDevice, manifest: PresetStudyManifest) -> Engines {
        makeEngines(
            device: device,
            familyByPairID: Dictionary(uniqueKeysWithValues: manifest.pairs.map { ($0.id, $0.contentFamily) }),
            declaredPairIDs: Set(manifest.pairs.map(\.id))
        )
    }

    static func evaluate(
        _ engines: Engines, _ prepared: [PreparedPair], _ parameters: CalibrationParameters,
        id: String, stage: String, split: DatasetSplit, shape: PresetStudyShape?
    ) throws -> Row {
        let threshold = V4CalibrationConfiguration().confidenceThreshold
        let (absolute, shaped) = try engines.engine.evaluateAbsoluteAndShape(
            preparedPairs: prepared, parameters: parameters, label: id, split: split, confidenceThreshold: threshold,
            familyByPairID: engines.familyByPairID
        )
        func objectives(_ evaluation: V2DatasetEvaluation) -> [String: Double] {
            Dictionary(uniqueKeysWithValues: evaluation.videos.map { ($0.pairID, $0.metrics.objective) })
        }
        return Row(
            id: id, stage: stage, split: split == .frozen ? "test" : split.rawValue, shape: shape,
            parameters: parameters,
            metrics: absolute.metrics, pairObjectives: objectives(absolute),
            shapeMetrics: shaped.metrics, shapePairObjectives: objectives(shaped),
            levelGain: shaped.videos.first?.levelGain,
            constraintsPassed: nil, rejectionReasons: [],
            pairDarkMetrics: Dictionary(uniqueKeysWithValues: absolute.videos.map {
                ($0.pairID, PairDarkMetrics(darkSlopeLoss: $0.metrics.darkSlopeLoss,
                                            darkSlopeScoredShare: $0.metrics.darkSlopeScoredShare,
                                            blackCrushRatio: $0.metrics.blackCrushRatio))
            }),
            pairColourDeltaEITP: Dictionary(uniqueKeysWithValues: absolute.videos.compactMap { video in
                video.metrics.colourDeltaEITP.map { (video.pairID, $0) }
            })
        )
    }

    // MARK: - Phases

    /// Tune: baselines, then the candidates (the grid, or seeds, global and local rounds), then with `--colour-forms`
    /// the grid's shortlist under each form, all against the Tune gates. Validation: baselines, then the shortlist
    /// and each form's shortlist against the Validation gates. The grid search selects across forms
    /// (`selectAcrossForms`) and freezes `selected.json` (plus `rival-709.json` when the selected row is not the
    /// rival's); with no qualifying row it writes `search.json` and throws `NoCandidate`. Every row is recorded in
    /// `search.progress.jsonl` (`--resume`).
    static func search(manifestURL: URL, output: URL, device: MTLDevice, options: Options) async throws {
        // The frozen shapes a Test was opened for (its report or progress in this directory, or the manifest's
        // seal) are not overwritten or removed by a later search, grid or seeded: refused before anything is
        // prepared or written.
        try requireUnopenedTest(manifestURL: manifestURL, output: output)
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let (anchorID, anchor) = try anchorRow(options.anchor)
        let label = anchorLabel(options.anchor)
        let tuneCount = manifest.pairs.filter { $0.split == "tune" }.count
        let validationCount = manifest.pairs.filter { $0.split == "validation" }.count
        guard tuneCount > 0, validationCount > 0 else {
            throw CalibrationError.invalidManifest("preset-study search needs Tune and Validation pairs")
        }
        let darkGateURL = options.darkGatePath.map { URL(fileURLWithPath: $0) }
        let darkGate = try darkGateURL.map { try loadDarkGate($0, manifestURL: manifestURL) }
        if options.searchGrid, darkGate == nil {
            throw CalibrationError.invalidManifest("preset-study search --grid needs --dark-gate (run --phase dark-gate first)")
        }
        if !options.colourForms.isEmpty {
            guard options.searchGrid, options.beat != nil, !options.trimTable.hasColourStep else {
                throw CalibrationError.invalidManifest(
                    "preset-study search --colour-forms needs --grid tone-level, --beat and a rival --trim-table without a colour step")
            }
        }
        var progress = try PresetStudyProgress(
            url: output.appendingPathComponent("search.progress.jsonl"),
            header: searchProgressHeader(manifestSHA256: try ReproducibilityV2.sha256(url: manifestURL),
                                         darkGateSHA256: try darkGateURL.map { try ReproducibilityV2.sha256(url: $0) },
                                         options: options),
            resume: options.resume)
        let repository = V2PreparedRepository(
            manifestURL: manifestURL, device: device, configuration: preparationConfiguration()
        )
        log("prepare Tune \(tuneCount), then Validation \(validationCount); Test is not read")
        let engines = makeEngines(device: device, manifest: manifest)
        let pw = scoringPaperWhiteNits
        func planned(_ shape: PresetStudyShape, id: String, stage: String) -> PlannedRow {
            PlannedRow(id: id, stage: stage, parameters: shape.parameters(paperWhiteNits: pw, decode: decode), shape: shape)
        }

        let v5 = PresetStudyShape(preset: .calibratedV5)
        var baselinePlan: [PlannedRow] = [
            planned(anchor, id: anchorID, stage: "baseline"),
            PlannedRow(id: "decode-at-reference-white", stage: "baseline", parameters: declaredParameters(), shape: nil),
            PlannedRow(id: "v5-plain", stage: "baseline", parameters: historicalParameters(.calibratedV5, revision: .sceneRelativeV4), shape: nil),
            PlannedRow(id: "v2-plain", stage: "baseline", parameters: historicalParameters(.calibratedV2, revision: .legacyV2), shape: nil)
        ]
        if anchorID != "v5-youtube" {
            // Reported, not gated.
            baselinePlan.append(planned(v5, id: "v5-youtube", stage: "baseline"))
        }
        var beat: (id: String, label: String)?
        if let beatName = options.beat {
            let (id, beatShape) = try anchorRow(beatName)
            beat = (id, anchorLabel(beatName))
            baselinePlan.append(planned(beatShape, id: id, stage: "baseline"))
        }
        func isCandidate(_ row: Row) -> Bool { row.stage != "baseline" }
        /// The split's anchor, reference-white and beat rows (stage 0, so present before any candidate).
        func gateRows(_ rows: [Row]) -> (anchor: Row, lift: Row, beat: (row: Row, label: String)?) {
            func baseline(_ id: String) -> Row { rows.first { !isCandidate($0) && $0.id == id }! }
            return (baseline(anchorID), baseline("decode-at-reference-white"), beat.map { (baseline($0.id), $0.label) })
        }
        func bestPassing(_ rows: [Row]) -> Row? {
            rows.filter { isCandidate($0) && $0.constraintsPassed == true }.min { $0.metrics.objective < $1.metrics.objective }
        }
        /// The rival's rows evaluated on Validation: the grid's best two per tone that pass Tune, or the Tune top 8.
        func shortlist(_ tuneRows: [Row]) -> [Row] {
            let passing = tuneRows.filter { isCandidate($0) && $0.constraintsPassed == true }
            return options.searchGrid
                ? validationShortlist(passing.filter { $0.stage == "grid" })
                : Array(passing.sorted { $0.metrics.objective < $1.metrics.objective }.prefix(8))
        }
        /// The shortlist under each colour form (same tone and level).
        func formRows(_ shortlist: [Row]) -> [PlannedRow] {
            options.colourForms.flatMap { form in
                formShortlist(shortlist, form: form).map { planned($0.shape, id: $0.id, stage: "form") }
            }
        }
        func logBaseline(_ row: Row) {
            log(String(format: "%@ %@: absolute %.5f | shape %.5f", row.id, row.split, row.metrics.objective, row.shapeMetrics.objective))
        }

        // Tune.
        let grid = options.searchGrid ? toneLevelGrid(anchor: anchor, table: options.trimTable) : []
        func tuneStage(_ index: Int, _ rows: [Row]) -> [PlannedRow]? {
            if index == 0 { return baselinePlan }
            if options.searchGrid {
                switch index {
                case 1: return grid.map { planned($0.shape, id: $0.id, stage: "grid") }
                case 2: return formRows(shortlist(rows))
                default: return nil
                }
            }
            if index == 1 {
                // The anchor's values with the trim on (and the level it darkens raised):
                // the hypothesis the grids were fitted for.
                let seeds = options.searchTrim
                    ? seedShapes(anchor: anchor).enumerated().map { planned($1, id: String(format: "seed_%02d", $0), stage: "seed") }
                    : []
                return seeds + (0..<options.globalCount).map {
                    planned(globalShape(index: $0, trim: options.searchTrim), id: String(format: "global_%03d", $0), stage: "global")
                }
            }
            // Local rounds around the best passing candidate so far; the second halves the radius.
            let round = index - 1
            guard round <= options.localRounds else { return nil }
            let stage = round == 1 ? "local" : "local\(round)"
            let radius: Float = round == 1 ? 0.10 : 0.05
            let center = bestPassing(rows)?.shape ?? anchor
            return (0..<options.localCount).map {
                planned(localShape(center: center, index: $0, radius: radius, trim: options.searchTrim),
                        id: String(format: "%@_%03d", stage, $0), stage: stage)
            }
        }
        var started = Date()
        var scoredThisRun = 0
        let tune = try await runSplit(
            split: "tune", phase: "search", progress: &progress, nextStage: tuneStage,
            prepare: {
                let prepared = try await prepareSplit(repository, manifest, split: "tune", manifestURL: manifestURL, engines: engines)
                started = Date()
                return prepared
            },
            finish: { rows, row in
                guard isCandidate(row) else { return row }
                let gates = gateRows(rows)
                var row = row
                row.rejectionReasons = tuneRejections(row, baseline: gates.anchor, liftBaseline: gates.lift, label: label,
                                                      darkGate: darkGate, beat: gates.beat)
                row.constraintsPassed = row.rejectionReasons.isEmpty
                return row
            },
            release: engines.releaseEvaluators,
            scored: { row, rows in
                guard isCandidate(row) else { return logBaseline(row) }
                scoredThisRun += 1
                let count = rows.filter(isCandidate).count
                guard count == 1 || count % 16 == 0 else { return }
                let best = bestPassing(rows), anchorTune = gateRows(rows).anchor
                log(String(format: "tune %d candidates (%@)  %.1f s/candidate  best passing absolute %.5f shape %.5f (%@ %.5f / %.5f)",
                           count, row.stage, Date().timeIntervalSince(started) / Double(scoredThisRun),
                           best?.metrics.objective ?? .nan, best?.shapeMetrics.objective ?? .nan, label,
                           anchorTune.metrics.objective, anchorTune.shapeMetrics.objective))
            }
        )

        // Validation.
        let tuneShortlist = shortlist(tune.rows)
        let tuneByID = Dictionary(tune.rows.filter(isCandidate).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func validationStage(_ index: Int, _ rows: [Row]) -> [PlannedRow]? {
            switch index {
            case 0: return baselinePlan
            case 1:
                return tuneShortlist.compactMap { row in row.shape.map { planned($0, id: row.id, stage: row.stage) } } +
                    formRows(tuneShortlist)
            default: return nil
            }
        }
        let validation = try await runSplit(
            split: "validation", phase: "search", progress: &progress, nextStage: validationStage,
            prepare: { try await prepareSplit(repository, manifest, split: "validation", manifestURL: manifestURL, engines: engines) },
            finish: { rows, row in
                guard isCandidate(row) else { return row }
                let gates = gateRows(rows)
                var row = row
                row.rejectionReasons = validationRejections(row, baseline: gates.anchor, liftBaseline: gates.lift, label: label,
                                                            darkGate: darkGate, beat: gates.beat)
                row.constraintsPassed = row.rejectionReasons.isEmpty
                return row
            },
            release: engines.releaseEvaluators,
            scored: { row, _ in
                guard isCandidate(row) else { return logBaseline(row) }
                log(String(format: "validate %@: absolute Tune %.5f Validation %.5f | shape Validation %.5f  %@",
                           row.id, tuneByID[row.id]?.metrics.objective ?? .nan, row.metrics.objective, row.shapeMetrics.objective,
                           row.rejectionReasons.isEmpty ? "PASS" : row.rejectionReasons.joined(separator: "; ")))
            }
        )

        let candidates = tune.rows.filter(isCandidate)
        let validated = validation.rows.filter(isCandidate)
        let anchorValidation = gateRows(validation.rows).anchor
        func versusAnchor(_ row: Row) -> String {
            String(format: "absolute %.5f vs %.5f, shape %.5f vs %.5f", row.metrics.objective, anchorValidation.metrics.objective,
                   row.shapeMetrics.objective, anchorValidation.shapeMetrics.objective)
        }
        var selection: FormSelection?
        let winner: Row?
        let reason: String
        if options.searchGrid {
            let selected = selectAcrossForms(tune: candidates, validation: validated, rival: options.trimTable,
                                             challengers: challengerOrder.filter(options.colourForms.contains))
            selection = selected
            winner = selected.selectedID.flatMap { id in validated.first { $0.id == id } }
            reason = selected.reason + (winner.map { "; gates against \(anchorID)" + (options.beat.map { " and \($0)" } ?? "") +
                ", " + versusAnchor($0) } ?? "")
        } else {
            winner = validated.filter { $0.constraintsPassed == true }.min { $0.metrics.objective < $1.metrics.objective }
            reason = winner.map {
                "lowest Validation absolute objective among the Tune top 8 that pass every gate against \(anchorID)" +
                    (options.beat.map { " and \($0)" } ?? "") + ": " + versusAnchor($0)
            } ?? "no Tune-top-8 candidate passed the Validation gates against \(anchorID)"
        }
        let report = SearchReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            manifest: manifestURL.path, decode: decode.rawValue, scoringPaperWhiteNits: pw,
            anchor: options.anchor == defaultAnchor ? nil : options.anchor,
            tunePairs: scoredPairIDs(manifest, split: "tune", excluded: tune.excluded),
            validationPairs: scoredPairIDs(manifest, split: "validation", excluded: validation.excluded),
            excludedPairs: tune.excluded.merging(validation.excluded) { first, _ in first },
            baselines: (tune.rows + validation.rows).filter { !isCandidate($0) }, candidates: candidates, validated: validated,
            selectedID: winner?.id, selected: winner?.shape, selectionReason: reason, selection: selection
        )
        try write(report, to: output.appendingPathComponent("search.json"))
        let frozen = selection.map { frozenShapes($0, validation: validated) } ?? winner?.shape.map { [(selectedShapeFile, $0)] } ?? []
        // The directory holds this search's shapes only: a shape left by an earlier run must not reach check or Test.
        for file in [selectedShapeFile, rivalShapeFile] where !frozen.contains(where: { $0.file == file }) {
            let url = output.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
                log("removed \(file) left by an earlier run")
            }
        }
        for (file, shape) in frozen {
            try write(shape, to: output.appendingPathComponent(file))
        }
        log("selected: \(winner?.id ?? "none") (\(reason)); frozen: \(frozen.map(\.file).joined(separator: ", "))")
        if options.searchGrid, winner == nil {
            throw NoCandidate(reason: reason)
        }
    }

    /// Both yardsticks for fixed rows on Tune/Validation (no search): the anchor's rows and, per `--candidate`
    /// (at most two: "candidate", then "rival709"), `checkPlan`'s rows. Rows are recorded in `check.progress.jsonl`.
    static func check(
        manifestURL: URL, output: URL, device: MTLDevice, candidateURLs: [URL], anchor anchorName: String = defaultAnchor,
        resume: Bool = false
    ) async throws {
        guard candidateURLs.count <= 2 else { throw CalibrationError.invalidManifest("preset-study check takes at most two --candidate") }
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let (anchorID, anchor) = try anchorRow(anchorName)
        let labels = candidateLabels
        let candidates = try zip(labels, candidateURLs).map { label, url in
            (label: label, shape: try JSONDecoder().decode(PresetStudyShape.self, from: Data(contentsOf: url)))
        }
        let plan = checkPlan(candidates: candidates, anchorID: anchorID, anchor: anchor).map {
            PlannedRow(id: $0.0, stage: "check", parameters: $0.1, shape: $0.2)
        }
        var progress = try PresetStudyProgress(
            url: output.appendingPathComponent("check.progress.jsonl"),
            header: checkProgressHeader(
                manifestSHA256: try ReproducibilityV2.sha256(url: manifestURL), anchor: anchorName,
                candidateSHA256: Dictionary(uniqueKeysWithValues: try zip(labels, candidateURLs).map { ($0, try ReproducibilityV2.sha256(url: $1)) })),
            resume: resume)
        let repository = V2PreparedRepository(
            manifestURL: manifestURL, device: device, configuration: preparationConfiguration()
        )
        let engines = makeEngines(device: device, manifest: manifest)
        var rows: [Row] = []
        for split in ["tune", "validation"] {
            rows += try await runSplit(
                split: split, phase: "check", progress: &progress, nextStage: { index, _ in index == 0 ? plan : nil },
                prepare: { try await prepareSplit(repository, manifest, split: split, manifestURL: manifestURL, engines: engines) },
                finish: { $1 }, release: engines.releaseEvaluators,
                scored: { row, _ in
                    log(String(format: "%@ %@: absolute %.5f shape %.5f", row.id, row.split, row.metrics.objective, row.shapeMetrics.objective))
                }
            ).rows
        }
        try write(rows, to: output.appendingPathComponent("check.json"))
    }

    /// The one-shot Test (calibrated-v10-youtube): one or two frozen candidates ("candidate", then "rival709"),
    /// scored in one run. Refused if Test was opened before (`requireUnopenedTest`); every candidate is loaded (the
    /// bytes hashed are the bytes decoded); Test is prepared once and may lose windows to the alignment policy and,
    /// since 2026-11-18 (owner), to a transient frame-read failure that persisted after retries
    /// (`CalibrationError.frameReadFailed`; every other decode failure stops the phase), as long as at least 15
    /// uploads then keep a window (`admitAndSealTest`); the seal names every candidate file with its SHA-256; then
    /// `testPlan`'s rows are scored, each appended to `test.progress.jsonl` (header: manifest, anchor, beat,
    /// candidate SHA-256s, sorted prepared pair IDs, sorted frame-read-excluded IDs when any), and `test.json` holds
    /// every candidate's result (`candidateResult`) and the frame-read exclusions (`frameReadExcludedPairs`).
    ///
    /// `resumeSealed` (`--resume-sealed`, opt-in, used only with the owner's explicit approval at run time): in place
    /// of `requireUnopenedTest`, `requireResumableSeal`; the progress header must match; `test-resumed.json` is
    /// written beside the seal before Test is prepared again (so a second resume is refused); the prepared pair IDs
    /// must equal the header's; only the rows missing from the progress file are scored.
    static func test(
        manifestURL: URL, output: URL, device: MTLDevice, candidateURLs: [URL], anchor anchorName: String = defaultAnchor,
        beat beatName: String?, resumeSealed: Bool = false
    ) async throws {
        guard (1...candidateLabels.count).contains(candidateURLs.count) else {
            throw CalibrationError.invalidManifest("preset-study test takes one or two --candidate")
        }
        guard Set(candidateURLs.map(\.standardizedFileURL.path)).count == candidateURLs.count else {
            throw CalibrationError.invalidManifest("preset-study test: the two --candidate name the same file")
        }
        guard let beatName else {
            throw CalibrationError.invalidManifest(
                "preset-study test needs --beat: the candidate is judged against the anchor and the beat preset")
        }
        let reportURL = output.appendingPathComponent("test.json")
        let progressURL = output.appendingPathComponent(testProgressFile)
        // Test is opened once, for the candidates fixed by `search`.
        if resumeSealed {
            try requireResumableSeal(manifestURL: manifestURL, output: output, candidates: candidateURLs)
        } else {
            try requireUnopenedTest(manifestURL: manifestURL, output: output)
        }
        let (anchorID, anchor) = try anchorRow(anchorName)
        let (beatID, beatShape) = try anchorRow(beatName)
        let candidates = try zip(candidateLabels, candidateURLs).map { label, url in
            let data = try Data(contentsOf: url)
            return (label: label, url: url, sha256: sha256(data), shape: try JSONDecoder().decode(PresetStudyShape.self, from: data))
        }
        let manifest = try PresetStudyManifest.load(from: manifestURL)
        let manifestSHA256 = try ReproducibilityV2.sha256(url: manifestURL)
        func header(testPairIDs: [String], frameReadExcludedPairIDs: [String]) -> PresetStudyProgress.Header {
            testProgressHeader(manifestSHA256: manifestSHA256, anchor: anchorName, beat: beatName,
                               candidateSHA256: Dictionary(uniqueKeysWithValues: candidates.map { ($0.label, $0.sha256) }),
                               testPairIDs: testPairIDs, frameReadExcludedPairIDs: frameReadExcludedPairIDs)
        }
        let plan = testPlan(candidates: candidates.map { ($0.label, $0.shape) }, anchorID: anchorID, anchor: anchor,
                            beatID: beatID, beat: beatShape)
        if resumeSealed {
            // Everything but the pair IDs and the frame-read-excluded IDs is known before Test is prepared again; those
            // are checked after.
            let recorded = try recordedProgressHeader(url: progressURL)
            var expected = header(testPairIDs: [], frameReadExcludedPairIDs: [])
            expected.fingerprint["testPairs"] = recorded.fingerprint["testPairs"]
            expected.fingerprint[testFrameReadExcludedKey] = recorded.fingerprint[testFrameReadExcludedKey]
            let differing = PresetStudyProgress.differingKeys(recorded, expected)
            guard differing.isEmpty else {
                throw CalibrationError.incompleteEvaluation(
                    "--resume-sealed refused: \(progressURL.path) was written with another \(differing.joined(separator: ", "))")
            }
            let progress = try PresetStudyProgress(url: progressURL, header: recorded, resume: true)
            let scored = plan.map(\.0).filter { progress.contains(PresetStudyProgress.rowKey(split: "test", id: $0)) }
            try recordResume(manifestURL: manifestURL, rowsAlreadyScored: scored)
            log("resuming the sealed Test (owner-approved): \(scored.count) of \(plan.count) rows already scored")
        }
        let testRecords = records(manifest, split: "test", manifestURL: manifestURL)
        guard !testRecords.isEmpty else { throw CalibrationError.invalidManifest("no Test pairs") }
        let repository = V2PreparedRepository(
            manifestURL: manifestURL, device: device, configuration: preparationConfiguration()
        )
        log("prepare Test \(testRecords.count) (\(resumeSealed ? "second and last time, --resume-sealed" : "one-time"))")
        var excluded: [String: String] = [:]
        var frameReadFailed: Set<String> = []
        let prepared = try await prepareTolerant(repository, testRecords, excluded: &excluded, frameReadFailed: &frameReadFailed)
        repository.releaseCache()
        let pairIDs = prepared.map(\.record.id)
        let videoByID = Dictionary(uniqueKeysWithValues: manifest.pairs.map { ($0.id, $0.video) })
        // Alignment and transient frame-read exclusions only, and at least 15 usable uploads when any frame read
        // was excluded (owner, 2026-11-18); then the seal (not when resuming).
        let frameReadExcluded = try admitAndSealTest(
            excluded: excluded, frameReadFailed: frameReadFailed, preparedPairIDs: pairIDs, videoByPairID: videoByID,
            manifestURL: manifestURL, output: output, sealed: candidates.map { (url: $0.url, sha256: $0.sha256) },
            resumeSealed: resumeSealed)
        // Resumed: a header whose pair IDs or frame-read-excluded IDs differ from these is refused here.
        var progress = try PresetStudyProgress(
            url: progressURL, header: header(testPairIDs: pairIDs, frameReadExcludedPairIDs: Array(frameReadExcluded.keys)),
            resume: resumeSealed)
        let engines = makeEngines(device: device, manifest: manifest)
        var rows: [Row] = []
        for (id, parameters, shape) in plan {
            let key = PresetStudyProgress.rowKey(split: "test", id: id)
            if let row = try progress.decodedValue(Row.self, key: key) {
                rows.append(row)
                continue
            }
            let row = try evaluate(engines, prepared, parameters, id: id, stage: "test", split: .frozen, shape: shape)
            try progress.append(key: key, row)
            rows.append(row)
            log(String(format: "%@: Test absolute %.5f shape %.5f", id, row.metrics.objective, row.shapeMetrics.objective))
        }
        let familyByID = Dictionary(uniqueKeysWithValues: manifest.pairs.map { ($0.id, $0.contentFamily) })
        let results = candidates.map {
            candidateResult(label: $0.label, file: $0.url, sha256: $0.sha256, shape: $0.shape, rows: rows,
                            anchorID: anchorID, beatID: beatID, anchorName: anchorName, beatName: beatName,
                            familyByPairID: familyByID, videoByPairID: videoByID)
        }
        func row(_ id: String) -> Row? { rows.first { $0.id == id } }
        for result in results {
            if let c = row("\(result.label)-youtube"), let a = row(anchorID), let b = row(beatID) {
                log(String(format: "%@ verdict %@: absolute %.5f vs %@ %.5f / %@ %.5f; shape %.5f vs %.5f / %.5f", result.label,
                           result.verdict, c.metrics.objective, anchorID, a.metrics.objective, beatID, b.metrics.objective,
                           c.shapeMetrics.objective, a.shapeMetrics.objective, b.shapeMetrics.objective))
            }
            for (family, summary) in result.overAnchorByFamily.sorted(by: { $0.key < $1.key }) {
                log(String(format: "%@ %@: %d windows, absolute improves on %.0f%% (median ratio %.3f), shape improves on %.0f%% (median ratio %.3f)",
                           result.label, family, Int(summary["windows"] ?? 0),
                           (summary["absoluteImprovedShare"] ?? .nan) * 100, summary["absoluteMedianRatio"] ?? .nan,
                           (summary["shapeImprovedShare"] ?? .nan) * 100, summary["shapeMedianRatio"] ?? .nan))
            }
            for upload in result.uploadsAboveBeat {
                log(String(format: "%@ upload %@ above %.2f x %@ (reported, not gated): %.5f vs %.5f = %.3f over %d windows",
                           result.label, upload.upload, uploadReportRatio, beatID, upload.candidate, upload.beat, upload.ratio,
                           upload.windows))
            }
        }
        let first = results[0]
        let report = TestReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()),
            manifest: manifestURL.path, candidateFile: first.file, candidate: first.shape,
            successCriterion: testCriterion(anchor: anchorName, beat: beatName), verdict: first.verdict,
            testPairs: pairIDs, excludedPairs: excluded, frameReadExcludedPairs: frameReadExcluded, rows: rows,
            anchor: anchorName == defaultAnchor ? nil : anchorName,
            candidateOverV5ByPair: first.overAnchorByPair,
            shapeCandidateOverV5ByPair: first.shapeOverAnchorByPair,
            playerDefaultsCandidateOverV5ByPair: first.playerDefaultsOverAnchorByPair,
            candidateOverAnchorByFamily: first.overAnchorByFamily,
            candidateOverBeatByPair: first.overBeatByPair,
            candidates: results
        )
        try write(report, to: reportURL)
    }

    /// The record that a manifest's Test split was opened: beside the
    /// manifest, so it holds for every output directory.
    static func testSealURL(manifestURL: URL) -> URL {
        manifestURL.deletingLastPathComponent().appendingPathComponent("test-opened.json")
    }

    /// Throws when Test of this manifest was opened before (its seal exists),
    /// or when the output directory already holds a Test report or a Test
    /// progress file (a Test opened for this directory that has no report yet).
    static func requireUnopenedTest(manifestURL: URL, output: URL) throws {
        let reportURL = output.appendingPathComponent("test.json")
        let progressURL = output.appendingPathComponent(testProgressFile)
        let sealURL = testSealURL(manifestURL: manifestURL)
        for url in [reportURL, progressURL, sealURL] where FileManager.default.fileExists(atPath: url.path) {
            throw CalibrationError.incompleteEvaluation("Test was already evaluated: \(url.path)")
        }
    }

    /// Writes a seal naming one candidate file without its hash (the studies before the one-shot Test); fails if
    /// one exists, leaving it as it is. `test` seals with `sealTest(manifestURL:output:candidates:)`.
    static func sealTest(manifestURL: URL, output: URL, candidateURL: URL) throws {
        try writeSeal(TestSeal(
            openedAt: ISO8601DateFormatter().string(from: Date()), candidateFile: candidateURL.path, candidates: nil,
            outputDirectory: output.path,
            note: "The Test split of the manifest in this directory has been read for this candidate. preset-study refuses to read it again."
        ), manifestURL: manifestURL)
    }

    /// The fewest Test uploads that must keep at least one scored window when frame-read exclusions are admitted
    /// (owner, 2026-11-18: the condition for leaving such windows out).
    static let minimumTestUploads = 15

    /// The Test phase's guard, before the seal and any score (it replaces the alignment-only guard; owner,
    /// 2026-11-18): a Test window may be left out by the alignment policy (reason `alignmentFailed…`, as before) or
    /// because a transient frame read still failed after retries (its ID in `frameReadFailed`, classified by the
    /// error's case, `CalibrationError.frameReadFailed`, in `prepareInGroups`); any other failure, including every
    /// `decodeFailed` (input and validation), stops the phase. When any frame-read exclusion is admitted, fewer than
    /// `minimumUploads` usable uploads also stops it; a Test without one is admitted at any size, as before.
    /// Returns the frame-read exclusions (ID → reason).
    static func requireOnlyAlignmentOrFrameReadExclusions(
        _ excluded: [String: String], frameReadFailed: Set<String>, usableUploads: Int,
        minimumUploads: Int = minimumTestUploads
    ) throws -> [String: String] {
        let frameRead = excluded.filter { frameReadFailed.contains($0.key) }
        let others = excluded.filter { !$0.value.hasPrefix("alignmentFailed") && frameRead[$0.key] == nil }
        guard others.isEmpty else {
            let list = others.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "; ")
            throw CalibrationError.incompleteEvaluation(
                "Test not scored: pairs failed to prepare for a reason other than alignment or a transient frame-read failure (\(list))")
        }
        guard frameRead.isEmpty || usableUploads >= minimumUploads else {
            throw CalibrationError.incompleteEvaluation(
                "Test not scored: fewer than \(minimumUploads) usable Test uploads (\(usableUploads) keep a scored window; " +
                    "excluded: \(excluded.keys.sorted().joined(separator: ", ")))")
        }
        return frameRead
    }

    /// The uploads (the manifest's `video`; a window it does not name is its own upload, as in `uploadRatios`)
    /// that keep at least one prepared, so scored, Test window.
    static func usableUploads(preparedPairIDs: [String], videoByPairID: [String: String]) -> Int {
        Set(preparedPairIDs.map { videoByPairID[$0] ?? $0 }).count
    }

    /// The Test admission, then the seal (not when resuming a sealed run): `requireOnlyAlignmentOrFrameReadExclusions`
    /// over the prepared windows' uploads, one log line per frame-read exclusion, then `sealTest`. Nothing is sealed
    /// when the admission throws. Returns the frame-read exclusions.
    static func admitAndSealTest(
        excluded: [String: String], frameReadFailed: Set<String>, preparedPairIDs: [String], videoByPairID: [String: String],
        manifestURL: URL, output: URL, sealed: [(url: URL, sha256: String)], resumeSealed: Bool
    ) throws -> [String: String] {
        let usable = usableUploads(preparedPairIDs: preparedPairIDs, videoByPairID: videoByPairID)
        let frameReadExcluded = try requireOnlyAlignmentOrFrameReadExclusions(
            excluded, frameReadFailed: frameReadFailed, usableUploads: usable)
        for (id, reason) in frameReadExcluded.sorted(by: { $0.key < $1.key }) {
            log("Test excludes \(id): frame read failed after retries (\(reason))")
        }
        log("Test admitted: \(preparedPairIDs.count) windows of \(usable) uploads; \(excluded.count) excluded " +
            "(\(frameReadExcluded.count) frame read, \(excluded.count - frameReadExcluded.count) alignment)")
        if !resumeSealed {
            // Nothing of Test has been scored or printed yet. From here on it is
            // spent, whether or not this run reaches its report.
            try sealTest(manifestURL: manifestURL, output: output, sealed: sealed)
        }
        return frameReadExcluded
    }

    /// Reported, not gated: per content family and over all windows ("all"),
    /// the number of windows, the share whose candidate / anchor ratio is
    /// below 1, and the median ratio, on each yardstick.
    static func familySummary(
        absolute: [String: Double], shape: [String: Double], familyByPairID: [String: String]
    ) -> [String: [String: Double]] {
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return .nan }
            return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
        }
        var groups: [String: [String]] = ["all": Array(absolute.keys)]
        for id in absolute.keys { groups[familyByPairID[id] ?? "?", default: []].append(id) }
        return groups.mapValues { ids in
            let a = ids.compactMap { absolute[$0] }
            let s = ids.compactMap { shape[$0] }
            return [
                "windows": Double(ids.count),
                "absoluteImprovedShare": a.isEmpty ? .nan : Double(a.filter { $0 < 1 }.count) / Double(a.count),
                "absoluteMedianRatio": median(a),
                "shapeImprovedShare": s.isEmpty ? .nan : Double(s.filter { $0 < 1 }.count) / Double(s.count),
                "shapeMedianRatio": median(s)
            ]
        }
    }

    public struct CrosscheckReport: Codable, Sendable {
        public var generatedAt: String
        public var manifest: String
        public var excludedFamilies: [String]
        public var candidate: PresetStudyShape
        public var pairs: [String: String]
        public var excludedPairs: [String: String]
        public var rows: [Row]
        public var candidateOverV5ByFamily: [String: [String: Double]]
    }

    /// The candidate against v5 on another dataset's Tune/Validation pairs
    /// under the plain BT.709 decode and the film decode, at v5's paper white.
    /// The output level does not apply to those decodes. Frozen pairs are
    /// dropped before any media path is resolved; the manifest is decoded
    /// without its file checks.
    static func crosscheck(
        v4ManifestURL: URL, excludedFamilies: Set<String>, output: URL, device: MTLDevice, candidateURL: URL
    ) async throws {
        let candidate = try JSONDecoder().decode(PresetStudyShape.self, from: Data(contentsOf: candidateURL))
        let manifest = try JSONDecoder().decode(V4Manifest.self, from: Data(contentsOf: v4ManifestURL))
        let kept = manifest.pairs.filter {
            $0.split != .frozen && !$0.virginFrozen && !excludedFamilies.contains($0.contentFamily ?? "UNCLASSIFIED")
        }
        let records = kept.map { pair -> PairRecord in
            let urls = pair.resolvedURLs(relativeTo: v4ManifestURL, roots: manifest.roots)
            return PairRecord(
                id: pair.id, sdr: urls.sdr.path, hdr: urls.hdr.path, license: pair.license, source: pair.source,
                expectedRelation: pair.expectedRelation.legacyRelation(), notes: pair.notes, split: pair.split
            )
        }
        let repository = V2PreparedRepository(
            manifestURL: v4ManifestURL, device: device, configuration: preparationConfiguration()
        )
        log("crosscheck: prepare \(records.count) Tune/Validation pairs of \(Set(kept.map { $0.contentFamily ?? "UNCLASSIFIED" }).sorted())")
        var excluded: [String: String] = [:]
        let prepared = try await prepareTolerant(repository, records, excluded: &excluded)
        repository.releaseCache()
        let familyByID = [String: String](uniqueKeysWithValues: kept.map { ($0.id, $0.contentFamily ?? "UNCLASSIFIED") })
        let engines = makeEngines(device: device, familyByPairID: familyByID, declaredPairIDs: [])
        let v5 = PresetStudyShape(preset: .calibratedV5)
        var rows: [Row] = []
        var ratios: [String: [String: Double]] = [:]
        for (split, label) in [(DatasetSplit.tune, "tune"), (.validation, "validation")] {
            let subset = prepared.filter { $0.record.split == split }
            guard !subset.isEmpty else { continue }
            for (id, policy) in [("plain", HDRSDRTransferInterpretation.default), ("toe", .bt709InverseOETFShadowToe)] {
                var pair: [String: Row] = [:]
                for (name, shape) in [("v5", v5), ("candidate", candidate)] {
                    let row = try evaluate(engines, subset, shape.parameters(paperWhiteNits: scoringPaperWhiteNits, decode: policy),
                                           id: "\(name)-\(id)", stage: "crosscheck", split: split, shape: shape)
                    rows.append(row)
                    pair[name] = row
                    log(String(format: "%@ %@ (%@): absolute %.5f shape %.5f", label, name, id, row.metrics.objective, row.shapeMetrics.objective))
                }
                guard let a = pair["candidate"], let b = pair["v5"] else { continue }
                for (yardstick, numerator, denominator) in [("shape", a.shapePairObjectives, b.shapePairObjectives),
                                                            ("absolute", a.pairObjectives, b.pairObjectives)] {
                    let key = "\(label)/\(id)/\(yardstick)"
                    for (family, ids) in Dictionary(grouping: numerator.keys, by: { familyByID[$0] ?? "?" }) {
                        let num = ids.compactMap { numerator[$0] }.reduce(0, +)
                        let den = ids.compactMap { denominator[$0] }.reduce(0, +)
                        if den > 0 { ratios[key, default: [:]][family] = num / den }
                    }
                }
            }
        }
        let report = CrosscheckReport(
            generatedAt: ISO8601DateFormatter().string(from: Date()), manifest: v4ManifestURL.path,
            excludedFamilies: excludedFamilies.sorted(), candidate: candidate,
            pairs: familyByID, excludedPairs: excluded, rows: rows, candidateOverV5ByFamily: ratios
        )
        try write(report, to: output.appendingPathComponent("crosscheck.json"))
    }

    // MARK: - Pieces

    static func records(_ manifest: PresetStudyManifest, split: String, manifestURL: URL) -> [PairRecord] {
        let base = manifestURL.deletingLastPathComponent()
        let datasetSplit: DatasetSplit = split == "tune" ? .tune : (split == "validation" ? .validation : .frozen)
        return manifest.pairs.filter { $0.split == split }.map { pair in
            PairRecord(
                id: pair.id,
                sdr: base.appendingPathComponent(pair.sdr).standardizedFileURL.path,
                hdr: base.appendingPathComponent(pair.hdr).standardizedFileURL.path,
                license: "Standard YouTube License; user-provided for private research",
                source: "YouTube upload \(pair.video)",
                expectedRelation: .sameSource,
                notes: nil,
                split: datasetSplit
            )
        }
    }

    /// Prepares in groups of three (the repository decodes a group
    /// concurrently). A group that fails is retried pair by pair, and a pair
    /// the preparation rejects (alignment policy) is left out and recorded.
    /// Successful pairs are cached by the repository until their group is
    /// done, so a retry re-reads nothing. No objective exists at this point.
    static func prepareTolerant(
        _ repository: V2PreparedRepository, _ records: [PairRecord], excluded: inout [String: String]
    ) async throws -> [PreparedPair] {
        var frameReadFailed: Set<String> = []
        return try await prepareTolerant(repository, records, excluded: &excluded, frameReadFailed: &frameReadFailed)
    }

    /// `prepareTolerant`, also naming in `frameReadFailed` the excluded pairs whose last error (the pair retried on
    /// its own, after the reader's own attempts) was `CalibrationError.frameReadFailed`.
    static func prepareTolerant(
        _ repository: V2PreparedRepository, _ records: [PairRecord], excluded: inout [String: String],
        frameReadFailed: inout Set<String>
    ) async throws -> [PreparedPair] {
        try await prepareInGroups(
            records, excluded: &excluded, frameReadFailed: &frameReadFailed,
            prepare: { try await repository.prepare(records: $0).map { $0.releasingDecodedSequences() } },
            releaseCache: { repository.releaseCache() }
        )
    }

    static func prepareInGroups<Pair>(
        _ records: [PairRecord], excluded: inout [String: String],
        prepare: ([PairRecord]) async throws -> [Pair],
        releaseCache: () -> Void
    ) async throws -> [Pair] {
        var frameReadFailed: Set<String> = []
        return try await prepareInGroups(records, excluded: &excluded, frameReadFailed: &frameReadFailed,
                                         prepare: prepare, releaseCache: releaseCache)
    }

    /// `frameReadFailed` gets the IDs of the excluded pairs whose error is `CalibrationError.frameReadFailed`: classified
    /// by the error's case where it is caught, not by the reason text.
    static func prepareInGroups<Pair>(
        _ records: [PairRecord], excluded: inout [String: String], frameReadFailed: inout Set<String>,
        prepare: ([PairRecord]) async throws -> [Pair],
        releaseCache: () -> Void
    ) async throws -> [Pair] {
        var result: [Pair] = []
        var index = 0
        while index < records.count {
            let chunk = Array(records[index..<min(index + 3, records.count)])
            index += chunk.count
            // The repository's cache keeps every decoded frame of the group;
            // the caller's copies are slimmed. Drop it once the group (and its
            // retry) is done: a process can create only 16,384 IOSurfaces.
            defer { releaseCache() }
            if let prepared = try? await prepare(chunk) {
                result += prepared
                continue
            }
            for record in chunk {
                do {
                    result += try await prepare([record])
                } catch {
                    excluded[record.id] = "\(error)"
                    if case CalibrationError.frameReadFailed = error { frameReadFailed.insert(record.id) }
                    log("excluded \(record.id): \(error)")
                }
            }
        }
        return result
    }

    /// The V4 runner's preparation (`V4CalibrationRunner.preparationConfiguration`).
    static func preparationConfiguration() -> V2SearchConfiguration {
        let v4 = V4CalibrationConfiguration()
        var value = V2SearchConfiguration()
        value.searchSeed = v4.searchSeed
        value.maxFramesPerScene = v4.maxFramesPerScene
        value.referenceTargetPeakNits = v4.referenceTargetPeakNits
        value.weights = v4.weights
        value.alignmentSearchThreshold = 0
        return value
    }

    /// The YouTube decode with no expansion at the 1000-nit HLG nominal white:
    /// the V4 runner's declared-source reconstruction. At the 203.3-nit
    /// scoring white it is the same picture as the decode alone with output
    /// level 1000 / 203.3, i.e. HLG reference white at SDR white.
    static func declaredParameters() -> CalibrationParameters {
        var value = CalibrationParameters(configuration: .calibratedV5)
        value.declaredSourceSDRTransferInterpretation = decode.rawValue
        return value
    }

    /// A preset on its historical decode (the V4 runner's `parameters`).
    static func historicalParameters(_ preset: HDRConfiguration, revision: HDRToneCurveRevision) -> CalibrationParameters {
        var value = CalibrationParameters(configuration: preset)
        value.displayHeadroom = value.peakNits / value.paperWhiteNits
        value.toneCurveRevision = revision.rawValue
        return value
    }

    /// The V4 runner's Tune constraints on the absolute yardstick, anchored as
    /// in the type comment; the candidate must also beat v5 on shape.
    static func objectiveReason(label: String, split: String) -> String { "\(split) objective is not better than \(label)" }
    static func shapeReason(label: String) -> String { "shape objective not better than \(label)" }

    static func tuneRejections(
        _ row: Row, baseline: Row, liftBaseline: Row, label: String = "v5",
        darkGate: DarkGate? = nil, beat: (row: Row, label: String)? = nil
    ) -> [String] {
        let s = V4SafetyThresholds()
        let m = row.metrics
        let b = baseline.metrics
        var reasons: [String] = []
        if !m.objective.isFinite || m.invalidSampleCount != 0 { reasons.append("invalid/non-finite") }
        if m.clippingRatio > b.clippingRatio + s.zeroTolerance { reasons.append("clipping") }
        if let darkGate {
            reasons += darkReasons(row, darkGate)
        } else if m.blackCrushRatio > b.blackCrushRatio + s.zeroTolerance {
            reasons.append("black crush")
        }
        if m.shadowError > b.shadowError + s.shadowErrorTolerance { reasons.append("shadow safety") }
        if m.shadowLiftRatio > liftBaseline.metrics.shadowLiftRatio + s.shadowLiftTolerance { reasons.append("shadow lift safety") }
        if m.temporalFlicker > b.temporalFlicker * (1 + s.temporalFlickerRelativeTolerance) + s.temporalFlickerAbsoluteTolerance {
            reasons.append("temporal flicker")
        }
        if catastrophic(row.pairObjectives, baseline.pairObjectives) { reasons.append("catastrophic per-pair regression") }
        if !(row.shapeMetrics.objective < baseline.shapeMetrics.objective) { reasons.append(shapeReason(label: label)) }
        if let beat, !(row.shapeMetrics.objective < beat.row.shapeMetrics.objective) { reasons.append(shapeReason(label: beat.label)) }
        return reasons
    }

    /// calibrated-v8-youtube's dark gate in place of black crush against the
    /// anchor: the pooled dark slope loss within the frozen limit (a row with
    /// no value fails), and no window above the absolute crush backstop.
    static func darkReasons(_ row: Row, _ gate: DarkGate) -> [String] {
        var reasons: [String] = []
        if let loss = row.metrics.darkSlopeLoss, loss <= gate.limit(split: row.split) {} else { reasons.append("dark slope") }
        if (row.pairDarkMetrics ?? [:]).values.contains(where: { $0.blackCrushRatio > gate.crushBackstop }) {
            reasons.append("black crush backstop")
        }
        return reasons
    }

    /// The V4 runner's Validation rejections on the absolute yardstick,
    /// anchored as in the type comment; plus a win over v5 on shape.
    static func validationRejections(
        _ row: Row, baseline: Row, liftBaseline: Row, label: String = "v5",
        darkGate: DarkGate? = nil, beat: (row: Row, label: String)? = nil
    ) -> [String] {
        let s = V4SafetyThresholds()
        let m = row.metrics
        let b = baseline.metrics
        var reasons: [String] = []
        if m.objective >= b.objective { reasons.append(objectiveReason(label: label, split: "Validation")) }
        if m.shadowError > b.shadowError + s.shadowErrorTolerance { reasons.append("shadow error regression") }
        if m.shadowLiftRatio > liftBaseline.metrics.shadowLiftRatio + s.shadowLiftTolerance { reasons.append("shadow lift regression") }
        if m.temporalFlicker > b.temporalFlicker * (1 + s.temporalFlickerRelativeTolerance) + s.temporalFlickerAbsoluteTolerance {
            reasons.append("temporal flicker regression")
        }
        if m.highlightError > b.highlightError * (1 + s.highlightRelativeTolerance) + 0.005 { reasons.append("highlight regression") }
        if m.midtoneError > b.midtoneError * (1 + s.midtoneRelativeTolerance) + 0.005 { reasons.append("midtone regression") }
        if m.hueP95Error > b.hueP95Error * (1 + s.hueRelativeTolerance) + 0.002 { reasons.append("hue regression") }
        let crushFails = darkGate == nil && m.blackCrushRatio > b.blackCrushRatio + s.zeroTolerance
        if m.clippingRatio > b.clippingRatio + s.zeroTolerance || crushFails || m.invalidSampleCount != 0 {
            reasons.append("hard safety gate")
        }
        if let darkGate { reasons += darkReasons(row, darkGate) }
        if catastrophic(row.pairObjectives, baseline.pairObjectives) { reasons.append("catastrophic per-pair regression") }
        if !(row.shapeMetrics.objective < baseline.shapeMetrics.objective) { reasons.append(shapeReason(label: label)) }
        if let beat {
            if !(m.objective < beat.row.metrics.objective) { reasons.append(objectiveReason(label: beat.label, split: "Validation")) }
            if !(row.shapeMetrics.objective < beat.row.shapeMetrics.objective) { reasons.append(shapeReason(label: beat.label)) }
        }
        return reasons
    }

    static func catastrophic(_ objectives: [String: Double], _ baseline: [String: Double]) -> Bool {
        let tolerance = V4SafetyThresholds().catastrophicSceneRegression
        return objectives.contains { id, objective in
            guard let reference = baseline[id] else { return false }
            return objective > reference * (1 + tolerance)
        }
    }

    /// The anchor's values with the tone trim at 0.25, 0.5, 0.75 and 1, the
    /// chroma trim at 0.5 and 1, and the output level raised by 1, 1.1, 1.2
    /// and 1.3 (32 shapes). The tone trim darkens, most of all near black;
    /// at the anchor's own level every trimmed seed failed the black-crush
    /// gate on Tune, and black crush falls as the level rises.
    static func seedShapes(anchor: PresetStudyShape) -> [PresetStudyShape] {
        var seeds: [PresetStudyShape] = []
        for tone: Float in [0.25, 0.5, 0.75, 1] {
            for chroma: Float in [0.5, 1] {
                for level: Float in [1, 1.1, 1.2, 1.3] {
                    var shape = anchor
                    shape.toneTrim = tone
                    shape.chromaTrim = chroma
                    shape.outputLevel = min(anchor.outputLevel * level, Bounds.outputLevel.upperBound)
                    seeds.append(shape)
                }
            }
        }
        return seeds
    }

    /// calibrated-v8-youtube's grid: the anchor's seven curve values and
    /// headroom, chroma trim 1, tone trim 0.25...1 in steps of 0.05 (16) ×
    /// output level × 1.000...1.300 in steps of 0.025 (13) = 208 shapes, with
    /// IDs such as `grid_t075_l1100` (tone 0.75, level × 1.1 = v7's `seed_21`).
    ///
    /// With another table the shapes read it, IDs start with its study name
    /// (`lut_t060_l1100` for youtube-hlg-lut-v1, `lut-v2-709_t095_l1150` for
    /// youtube-hlg-lut-v2 rival (i)), and each level is also multiplied by
    /// exp2(`youtubeTrimLuminanceShift(for: table)` x tone), the table's own
    /// restoring factor, which undoes the shift the table took to never
    /// brighten. The grid's shift is 0, so its levels are unchanged.
    static func toneLevelGrid(
        anchor: PresetStudyShape, table: HDRYouTubeTrimTable = .grid
    ) -> [(id: String, shape: PresetStudyShape)] {
        var grid: [(id: String, shape: PresetStudyShape)] = []
        for tone in stride(from: 25, through: 100, by: 5) {
            for level in stride(from: 1000, through: 1300, by: 25) {
                var shape = anchor
                shape.toneTrim = Float(tone) / 100
                shape.chromaTrim = 1
                let shift = exp2(HDRColorMath.youtubeTrimLuminanceShift(for: table) * (Float(tone) / 100))
                shape.outputLevel = min(anchor.outputLevel * (Float(level) / 1000) * shift, Bounds.outputLevel.upperBound)
                shape.trimTable = table == .grid ? nil : table.studyName
                grid.append((String(format: "%@_t%03d_l%04d", table.studyName, tone, level), shape))
            }
        }
        return grid
    }

    /// The best two by Tune absolute objective per tone trim. Tune is
    /// in-sample for the trim grids and that optimism grows with tone, so an
    /// overall top 8 would be neighbours at high tone.
    static func validationShortlist(_ passing: [Row]) -> [Row] {
        Dictionary(grouping: passing) { $0.shape?.toneTrim ?? -1 }.values
            .flatMap { $0.sorted { $0.metrics.objective < $1.metrics.objective }.prefix(2) }
            .sorted { $0.metrics.objective < $1.metrics.objective }
    }

    static func globalShape(index: Int, trim: Bool = false) -> PresetStudyShape {
        let bases = [2, 3, 5, 7, 11, 13, 17]
        let values = Bounds.all.enumerated().map { dimension, range in
            range.lowerBound + Float(halton(index + 1, base: bases[dimension])) * (range.upperBound - range.lowerBound)
        }
        var result = shape(values)
        if trim {
            let range = Bounds.trim
            result.toneTrim = range.lowerBound + Float(halton(index + 1, base: 19)) * (range.upperBound - range.lowerBound)
            result.chromaTrim = range.lowerBound + Float(halton(index + 1, base: 23)) * (range.upperBound - range.lowerBound)
        }
        return result
    }

    /// `radius` is a fraction of each value's range.
    static func localShape(center: PresetStudyShape, index: Int, radius: Float = 0.10, trim: Bool = false) -> PresetStudyShape {
        let bases = [19, 23, 29, 31, 37, 41, 43]
        let centers = [center.peakRatio, center.highlightStrength, center.contrastStrength,
                       center.saturationCompensation, center.shadowProtection, center.temporalStability,
                       center.outputLevel]
        func near(_ value: Float, _ range: ClosedRange<Float>, base: Int) -> Float {
            let reach = (range.upperBound - range.lowerBound) * radius
            let offset = Float(halton(index + 1, base: base) - 0.5) * 2 * reach
            return min(max(value + offset, range.lowerBound), range.upperBound)
        }
        var result = shape(Bounds.all.enumerated().map { dimension, range in
            near(centers[dimension], range, base: bases[dimension])
        })
        if trim {
            result.toneTrim = near(center.toneTrim ?? 0, Bounds.trim, base: 47)
            result.chromaTrim = near(center.chromaTrim ?? 0, Bounds.trim, base: 53)
        }
        return result
    }

    static func shape(_ values: [Float]) -> PresetStudyShape {
        PresetStudyShape(
            peakRatio: values[0], highlightStrength: values[1], contrastStrength: values[2],
            saturationCompensation: values[3], shadowProtection: values[4], temporalStability: values[5],
            outputLevel: values[6]
        )
    }

    static func halton(_ index: Int, base: Int) -> Double {
        var result = 0.0
        var fraction = 1.0
        var value = index
        while value > 0 {
            fraction /= Double(base)
            result += fraction * Double(value % base)
            value /= base
        }
        return result
    }

    static func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    static func log(_ message: String) {
        FileHandle.standardError.write(Data(("[HDRCalibrate preset-study] " + message + "\n").utf8))
    }
}
