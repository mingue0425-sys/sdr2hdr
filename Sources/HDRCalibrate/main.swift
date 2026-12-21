import Foundation
import HDRCalibration
import HDRCore
import Metal

private struct CLI {
    let command: String
    let manifest: URL?
    let output: URL
    let candidate: URL?
    let preparedPlan: URL?
    let preparedFrozenPlan: URL?
    let seed: UInt64
    let root: URL?
    let dryRun: Bool
    let selectionCount: Int
    let sdrTransferInterpretation: HDRSDRTransferInterpretation
    let stopBeforeFrozen: Bool
    let levelNormalization: V2LevelNormalization?
    let variants: [String]
    let declaredSource: HDRSDRTransferInterpretation?
    let declaredSourceFamilies: [String]?
    let highlightAreaAwareness: Float?
    let guidanceSet: String?

    init(arguments: [String]) throws {
        guard arguments.count > 1 else { throw CLIError.usage }
        if arguments[1] == "--help" || arguments[1] == "-h" { throw CLIError.usage }
        command = arguments[1]
        var manifest: URL?
        var output = URL(fileURLWithPath: "results/calibration-report.json", relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        var candidate: URL?
        var preparedPlan: URL?
        var preparedFrozenPlan: URL?
        var seed: UInt64 = 42
        var root: URL?
        var dryRun = false
        var selectionCount = 6
        var sdrTransferInterpretation = HDRSDRTransferInterpretation.default
        var stopBeforeFrozen = false
        var guidanceSet: String?
        var levelNormalization: V2LevelNormalization?
        var variants: [String] = []
        var declaredSource: HDRSDRTransferInterpretation?
        var declaredSourceFamilies: [String]?
        var highlightAreaAwareness: Float?
        var index = 2
        while index < arguments.count {
            switch arguments[index] {
            case "--manifest":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                manifest = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--output":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                output = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--candidate":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                candidate = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--prepared-plan":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                preparedPlan = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--prepared-frozen-plan":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                preparedFrozenPlan = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--seed":
                guard index + 1 < arguments.count, let value = UInt64(arguments[index + 1]) else { throw CLIError.usage }
                seed = value
                index += 2
            case "--root":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                root = URL(
                    fileURLWithPath: arguments[index + 1],
                    relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                ).standardizedFileURL
                index += 2
            case "--select":
                guard index + 1 < arguments.count, let value = Int(arguments[index + 1]), value > 0 else { throw CLIError.usage }
                selectionCount = value
                index += 2
            case "--dry-run":
                dryRun = true
                index += 1
            case "--stop-before-frozen":
                stopBeforeFrozen = true
                index += 1
            case "--guidance-set":
                guard index + 1 < arguments.count, arguments[index + 1] == "texture-v1" else { throw CLIError.usage }
                guidanceSet = arguments[index + 1]
                index += 2
            case "--sdr-transfer":
                guard index + 1 < arguments.count,
                      let value = HDRSDRTransferInterpretation(cliName: arguments[index + 1]) else { throw CLIError.usage }
                sdrTransferInterpretation = value
                index += 2
            case "--variant":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                variants.append(arguments[index + 1])
                index += 2
            case "--level-normalization":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                let name = arguments[index + 1]
                if name == "off" {
                    levelNormalization = nil
                } else if let value = V2LevelNormalization(cliName: name) {
                    levelNormalization = value
                } else {
                    throw CLIError.usage
                }
                index += 2
            case "--declared-source":
                guard index + 1 < arguments.count,
                      let value = HDRSDRTransferInterpretation(cliName: arguments[index + 1]) else { throw CLIError.usage }
                declaredSource = value
                index += 2
            case "--highlight-area-awareness":
                guard index + 1 < arguments.count, let value = Float(arguments[index + 1]),
                      (0...1).contains(value) else { throw CLIError.usage }
                highlightAreaAwareness = value
                index += 2
            case "--declared-source-families":
                guard index + 1 < arguments.count else { throw CLIError.usage }
                let families = arguments[index + 1].split(separator: ";").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }.filter { !$0.isEmpty }
                guard !families.isEmpty else { throw CLIError.usage }
                declaredSourceFamilies = families
                index += 2
            case "--help", "-h":
                throw CLIError.usage
            default:
                throw CLIError.unknownOption(arguments[index])
            }
        }
        self.manifest = manifest
        self.output = output
        self.candidate = candidate
        self.preparedPlan = preparedPlan
        self.preparedFrozenPlan = preparedFrozenPlan
        self.seed = seed
        self.root = root
        self.dryRun = dryRun
        self.selectionCount = selectionCount
        self.sdrTransferInterpretation = sdrTransferInterpretation
        self.stopBeforeFrozen = stopBeforeFrozen
        self.guidanceSet = guidanceSet
        self.levelNormalization = levelNormalization
        self.variants = variants
        // A declared-source policy needs its families. Families alone are
        // allowed for v4-run-batch, whose variants declare the policy.
        guard declaredSource == nil || declaredSourceFamilies != nil else { throw CLIError.usage }
        self.declaredSource = declaredSource
        self.declaredSourceFamilies = declaredSourceFamilies
        self.highlightAreaAwareness = highlightAreaAwareness
    }

    func requiredManifest() throws -> URL {
        guard let manifest else { throw CLIError.missingManifest }
        return manifest
    }

    func requiredRoot() throws -> URL {
        guard let root else { throw CLIError.missingRoot }
        return root
    }

    func requiredPreparedPlan() throws -> URL {
        guard let preparedPlan else { throw CLIError.missingPreparedPlan }
        return preparedPlan
    }
}

private enum CLIError: Error, LocalizedError {
    case usage
    case missingManifest
    case missingRoot
    case missingCandidate
    case missingPreparedPlan
    case unknownOption(String)

    var errorDescription: String? {
        switch self {
        case .usage: return Self.usageText
        case .missingManifest: return "--manifest is required"
        case .missingRoot: return "--root is required"
        case .missingCandidate: return "--candidate is required"
        case .missingPreparedPlan: return "--prepared-plan is required"
        case .unknownOption(let option): return "unknown option: \(option)\n\n\(Self.usageText)"
        }
    }

    static let usageText = """
    Usage:
      HDRCalibrate validate-dataset --manifest dataset/manifest.json --output results/dataset.json
      HDRCalibrate align           --manifest dataset/manifest.json --output results/alignment.json
      HDRCalibrate baseline        --manifest dataset/manifest.json --output results/baseline.json
      HDRCalibrate search          --manifest dataset/manifest.json --seed 42 --output results/calibration.json
      HDRCalibrate validate        --manifest dataset/manifest.json --candidate results/candidate.json
      HDRCalibrate frozen-test     --manifest dataset/manifest.json --candidate results/candidate.json
      HDRCalibrate run             --manifest dataset/manifest.json --seed 42 --output results/calibration.json
      HDRCalibrate v2-audit        --manifest data_video/manifest-v2.json --output results/data-video-v2-dataset-audit.json
      HDRCalibrate v2-run          --manifest data_video/manifest-v2.json --seed 20260823 --output results/data-video-v2-final.json
      HDRCalibrate v3-run          --manifest data_video/manifest-v2.json --seed 20260824 --output results/data-video-v3-final.json
      HDRCalibrate v4-run          --manifest data_video/manifest-v4.json --prepared-plan results/v6-prepared-evaluation-plan.json --prepared-frozen-plan /path/to/admitted-v6-frozen-plan.json --seed 20260824 [--sdr-transfer bt709-oetf|bt709-toe|bt1886] [--level-normalization off|family-midtone-gain] [--highlight-area-awareness 0...1] [--stop-before-frozen] --output results/data-video-v4-final.json
      HDRCalibrate v4-run-batch    --manifest data_video/open-content-v2/manifest.json --prepared-plan results/open-content-v2/v6-prepared-evaluation-plan.json --seed 20260824 --variant NAME,SDR_TRANSFER,LEVEL_NORMALIZATION[,declared=youtube-hlg][,area=0...1][,chroma=1...2] [--variant ...] [--highlight-area-awareness 0...1] [--declared-source-families "K-Choreo;KBS Music Bank One-take"] --output results/open-content-v2/batch.json
          (always --stop-before-frozen; each variant writes to <output dir>/v4-NAME/ and reuses one materialization)
      HDRCalibrate correctness-review --manifest data_video/manifest-v4.json [--prepared-frozen-plan /path/to/admitted-v6-frozen-plan.json] --output results/correctness-review-fixes.json
      HDRCalibrate matcher-diagnostic --manifest data_video/manifest-v4.json --output results/v6-matcher-diagnostic.json
      HDRCalibrate v6-curve-audit --output /tmp/v6-tone-curve-audit.json
      HDRCalibrate v6-evaluate --manifest data_video/visual-regression/v6-development-manifest.json --output /tmp/v6-development-evaluation.json
      HDRCalibrate v6-1-attribution --manifest data_video/visual-regression/v6-development-manifest.json --output /tmp/v6.1-error-attribution.json
      HDRCalibrate v6-2-adaptive --manifest data_video/visual-regression/v6-development-manifest.json --output /tmp/v6.2-scene-adaptive.json
      HDRCalibrate prepare-frozen-plan --manifest data_video/open-content/manifest.json --prepared-plan results/open-content-v1/v6-prepared-evaluation-plan.json --output results/open-content-v1/v6-frozen-prepared-evaluation-plan.json
      HDRCalibrate robustness-study --manifest data_video/open-content/manifest.json [--guidance-set texture-v1] --output results/robustness-study.json
      HDRCalibrate verify-prepared-plan --prepared-plan results/v6-prepared-evaluation-plan.json
      HDRCalibrate dataset-audit   --manifest data_video/manifest-v4.json --output results/dataset-v4-final.json
      HDRCalibrate dataset-audit-preflight --manifest data_video/manifest-v4.json --output results/dataset-v4-final.json
      HDRCalibrate preset-study    --manifest data_video/kchoreo-4k/manifest.json --output-dir results/kchoreo-4k --phase search|check|test|crosscheck|dark-gate|window-offsets [--candidate results/kchoreo-4k/selected.json [--candidate results/kchoreo-4k/rival-709.json]] [--global 128 --local 64 --local-rounds 1] [--anchor calibrated-v6-youtube] [--trim] [--grid tone-level --dark-gate F --trim-table T --colour-forms lut-v2-scale,lut-v2-offsets --beat P] [--v4-manifest M --exclude-families "A;B"] [--resume] [--resume-sealed]
          (YouTube-HLG SDR scored as the player shows it: youtube-hlg-v2 decode + preset; search reads Tune/Validation only, test reads Test once;
           --anchor is the preset the gates and the verdict compare against, --trim also searches the decode trim strengths;
           --grid searches the tone/level grid against the dark gate (from --phase dark-gate) under each --colour-forms form;
           window-offsets and dark-gate are the preparation phases; crosscheck needs --v4-manifest; --resume continues search, check or dark-gate;
           check and test take up to two --candidate (selected.json, then rival-709.json) and test needs --beat;
           --resume-sealed continues a sealed test once: use it only with the owner's explicit approval)
      HDRCalibrate dataset-import-live --root "/path/to/LIVE" --manifest data_video/manifest-v4.json --select 6 [--dry-run]

    The calibration tool never treats a missing or non-PQ HDR reference as ground truth.
    """
}

private func writeDatasetReport(_ report: DatasetReport, output: URL) throws {
    try DatasetScanner.write(report, to: output)
    print("dataset report: \(output.path)")
    print("pairs: \(report.pairs.count), valid: \(report.validPairs.count), status: \(report.counts)")
}

private func loadCalibrationReport(from url: URL) throws -> CalibrationReport {
    try JSONDecoder().decode(CalibrationReport.self, from: Data(contentsOf: url))
}

private func run(arguments: [String]) async throws {
    if arguments.count > 1, arguments[1] == "preset-study" {
        try await PresetStudy.runCLI(arguments: Array(arguments.dropFirst(2)))
        return
    }
    let cli = try CLI(arguments: arguments)
    if cli.command == "verify-prepared-plan" {
        let artifact = try V6PreparedEvaluationPlanLoader.loadSealed(
            from: try cli.requiredPreparedPlan()
        )
        guard artifact.plan.preparation == .v6 else {
            throw CalibrationError.incompleteEvaluation(
                "PreparedEvaluationPlan does not use the current fully sealed V6 preparation configuration"
            )
        }
        print("PreparedEvaluationPlan verified: \(artifact.planSHA256)")
        return
    }
    if cli.command == "dataset-import-live" {
        let root = try cli.requiredRoot()
        let manifest = try cli.requiredManifest()
        _ = try await V4LiveImporter.importDataset(
            rootURL: root,
            manifestURL: manifest,
            outputDirectory: cli.output.deletingLastPathComponent(),
            selectionCount: cli.selectionCount,
            dryRun: cli.dryRun
        )
        return
    }
    if cli.command == "correctness-review" {
        let manifestURL = try cli.requiredManifest()
        let report = try await V4CorrectnessReview.run(
            manifestURL: manifestURL,
            outputDirectory: cli.output.deletingLastPathComponent(),
            preparedFrozenPlanURL: cli.preparedFrozenPlan
        )
        print("correctness verdict: \(report.verdict)")
        print("Tune structural completeness: \(report.tune.evaluatedVideoCount)/\(report.tune.requestedVideoCount)")
        print("Validation structural completeness: \(report.validation.evaluatedVideoCount)/\(report.validation.requestedVideoCount)")
        print("Virgin Frozen objective: NOT MEASURED")
        print("correctness report: \(cli.output.deletingLastPathComponent().appendingPathComponent("correctness-review-fixes.json").path)")
        guard report.verdict == "CORRECTNESS_READY_FOR_V6" else {
            throw CalibrationError.incompleteEvaluation(
                "correctness-review did not reach CORRECTNESS_READY_FOR_V6: \(report.verdict)"
            )
        }
        return
    }
    if cli.command == "matcher-diagnostic" {
        let report = try await V6MatcherDiagnostics.run(
            manifestURL: try cli.requiredManifest(), outputURL: cli.output
        )
        print("V6 matcher diagnostics: \(report.pairs.count) Tune/Validation pairs")
        print("Frozen files accessed: \(report.frozenFilesAccessed)")
        print("matcher diagnostic report: \(cli.output.path)")
        return
    }
    if cli.command == "v2-audit" {
        let manifestURL = try cli.requiredManifest()
        let manifest = try PairManifest.load(from: manifestURL)
        let audit = try DatasetV2Discovery.audit(rootURL: manifestURL.deletingLastPathComponent())
        let split = DatasetV2Discovery.splitDocument(manifest: manifest, seed: 92)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: cli.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(audit).write(to: cli.output)
        try encoder.encode(split).write(to: cli.output.deletingLastPathComponent().appendingPathComponent("data-video-v2-split.json"))
        print("V2 audit: valid=\(audit.validPairCount), rejected=\(audit.rejectedGroupCount)")
        return
    }

    if cli.command == "v6-curve-audit" {
        let audit = HDRV6ToneCurveDevelopment.audit()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: cli.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(audit).write(to: cli.output, options: .atomic)
        print("V6 curve audit: candidates=\(audit.candidates.count), dense samples=\(audit.denseSampleCount)")
        print("V6 curve audit: \(cli.output.path)")
        return
    }

    if cli.command == "prepare-frozen-plan" {
        // Decodes and aligns Virgin Frozen media to seal its preparation plan;
        // no objective is evaluated and the holdout stays unexposed.
        let outputDirectory = cli.output.deletingLastPathComponent()
        let result = try await V6FrozenPlanPreparation.run(
            manifestURL: try cli.requiredManifest(),
            auditURL: outputDirectory.appendingPathComponent("dataset-v4-final.json"),
            tuneValidationPlanURL: try cli.requiredPreparedPlan(),
            outputURL: cli.output
        )
        print("Virgin Frozen plan: pairs=\(result.pairIDs.joined(separator: ",")) acceptedFrames=\(result.acceptedFrameCount)")
        print("plan sha256: \(result.planSHA256)")
        print("Frozen objective evaluated: NO")
        print("plan: \(result.planURL.path)")
        return
    }

    if cli.command == "robustness-study" {
        let report = cli.guidanceSet == "texture-v1"
            ? try await RobustnessStudy.run(
                manifestURL: try cli.requiredManifest(), outputURL: cli.output,
                guidanceCandidates: RobustnessStudy.textureAdaptiveCandidates, adaptiveCandidates: []
            )
            : try await RobustnessStudy.run(manifestURL: try cli.requiredManifest(), outputURL: cli.output)
        print("robustness study: Tune pairs=\(report.pairs.count), variants=\(report.variants.count), configurations=\(report.configurations.joined(separator: ","))")
        print("Validation/Frozen accessed: \(report.validationOrFrozenAccessed ? "YES" : "NO")")
        print("robustness report: \(cli.output.path)")
        return
    }

    if cli.command == "v6-evaluate" {
        let report = try await V6ToneCurveDevelopmentRunner.run(
            manifestURL: try cli.requiredManifest(),
            outputURL: cli.output
        )
        print("V6 development evaluation: Tune pairs=\(report.tunePairCount), Validation pairs=\(report.validationPairCount)")
        print("V6 development evaluation: \(cli.output.path)")
        return
    }

    if cli.command == "v6-1-attribution" {
        let report = try await V61ErrorAttributionRunner.run(
            manifestURL: try cli.requiredManifest(),
            outputURL: cli.output
        )
        print("V6.1 attribution: Tune/Validation pairs=\(report.preparedPairIDs.count), scenes=\(report.sceneBreakdown.count)")
        print("V6.1 attribution: Frozen objective evaluations=\(report.frozenObjectiveEvaluations)")
        print("V6.1 attribution report: \(cli.output.path)")
        return
    }

    if cli.command == "v6-2-adaptive" {
        let report = try await V62SceneAdaptiveExpansionRunner.run(
            manifestURL: try cli.requiredManifest(),
            outputURL: cli.output
        )
        print("V6.2 scene-adaptive evaluation: scenes=\(report.demandScenes.count), candidates=\(report.candidates.count)")
        print("V6.2 verdict: \(report.verdict)")
        print("V6.2 protected objective evaluations=\(report.frozenObjectiveEvaluations + report.virginFrozenObjectiveEvaluations)")
        print("V6.2 report: \(cli.output.path)")
        return
    }

    if cli.command == "v2-run" {
        let manifestURL = try cli.requiredManifest()
        var configuration = V2SearchConfiguration()
        configuration.searchSeed = cli.seed
        let runner = try CalibrationV2Runner(
            manifestURL: manifestURL,
            outputDirectory: cli.output.deletingLastPathComponent(),
            configuration: configuration
        )
        let report = try await runner.run()
        print("V2 verdict: \(report.verdict.rawValue)")
        print("V2 report: \(cli.output.path)")
        return
    }

    if cli.command == "v3-run" {
        let manifestURL = try cli.requiredManifest()
        var configuration = V3SearchConfiguration()
        configuration.searchSeed = cli.seed
        let runner = try CalibrationV3Runner(
            manifestURL: manifestURL,
            outputDirectory: cli.output.deletingLastPathComponent(),
            configuration: configuration
        )
        let report = try await runner.run()
        print("V3 verdict: \(report.verdict.rawValue)")
        print("V3 report: \(cli.output.path)")
        return
    }

    if cli.command == "v4-run-batch" {
        let manifestURL = try cli.requiredManifest()
        let parent = cli.output.deletingLastPathComponent()
        let audit = parent.appendingPathComponent("dataset-v4-final.json")
        let manifest = try V4Manifest.load(from: manifestURL)
        struct Variant {
            let name: String
            let transfer: HDRSDRTransferInterpretation
            let level: V2LevelNormalization?
            let declared: HDRSDRTransferInterpretation?
            let area: Float?
            let chroma: Float?
        }
        let parsed = try cli.variants.map { text -> Variant in
            let fields = text.split(separator: ",").map(String.init)
            guard (3...6).contains(fields.count), !fields[0].isEmpty,
                  fields[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                  let transfer = HDRSDRTransferInterpretation(cliName: fields[1]) else { throw CLIError.usage }
            let level: V2LevelNormalization?
            if fields[2] == "off" { level = nil } else if let value = V2LevelNormalization(cliName: fields[2]) { level = value } else { throw CLIError.usage }
            var declared: HDRSDRTransferInterpretation?
            var area: Float?
            var chroma: Float?
            for field in fields.dropFirst(3) {
                if field.hasPrefix("declared=") {
                    guard declared == nil, cli.declaredSourceFamilies != nil,
                          let value = HDRSDRTransferInterpretation(cliName: String(field.dropFirst("declared=".count))) else {
                        throw CLIError.usage
                    }
                    declared = value
                } else if field.hasPrefix("area=") {
                    guard area == nil, let value = Float(field.dropFirst("area=".count)), (0...1).contains(value) else {
                        throw CLIError.usage
                    }
                    area = value
                } else if field.hasPrefix("chroma=") {
                    guard chroma == nil, let value = Float(field.dropFirst("chroma=".count)), (1...2).contains(value) else {
                        throw CLIError.usage
                    }
                    chroma = value
                } else {
                    throw CLIError.usage
                }
            }
            return Variant(name: fields[0], transfer: transfer, level: level, declared: declared, area: area, chroma: chroma)
        }
        guard !parsed.isEmpty, Set(parsed.map(\.name)).count == parsed.count else { throw CLIError.usage }
        let cache = V4PreparedPairCache()
        for variant in parsed {
            let directory = parent.appendingPathComponent("v4-" + variant.name)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let target = directory.appendingPathComponent("dataset-v4-final.json")
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.copyItem(at: audit, to: target)
            var configuration = try V4CalibrationConfiguration(manifest: manifest)
            configuration.searchSeed = cli.seed
            configuration.sdrTransferInterpretation = variant.transfer
            configuration.levelNormalization = variant.level
            if let declared = variant.declared {
                configuration.declaredSourceSDRTransferInterpretation = declared
                configuration.declaredSourceFamilies = cli.declaredSourceFamilies
            }
            // A variant's own area=<0...1> wins over the run-level flag.
            configuration.highlightAreaAwareness = variant.area ?? cli.highlightAreaAwareness
            configuration.chromaExpansion = variant.chroma
            let runner = try CalibrationV4Runner(
                manifestURL: manifestURL,
                outputDirectory: directory,
                configuration: configuration,
                preparedEvaluationPlanURL: try cli.requiredPreparedPlan(),
                preparedFrozenPlanURL: nil,
                stopBeforeFrozen: true,
                preparedPairCache: cache
            )
            let report = try await runner.run()
            print("V4 batch \(variant.name): \(report.verdict.rawValue) (\(directory.path))")
        }
        print("V4 batch materialization reuse: hits=\(cache.hits) misses=\(cache.misses)")
        return
    }

    if cli.command == "v4-run" {
        let manifestURL = try cli.requiredManifest()
        var configuration = try V4CalibrationConfiguration(manifest: try V4Manifest.load(from: manifestURL))
        configuration.searchSeed = cli.seed
        configuration.sdrTransferInterpretation = cli.sdrTransferInterpretation
        configuration.levelNormalization = cli.levelNormalization
        configuration.declaredSourceSDRTransferInterpretation = cli.declaredSource
        configuration.declaredSourceFamilies = cli.declaredSourceFamilies
        configuration.highlightAreaAwareness = cli.highlightAreaAwareness
        let runner = try CalibrationV4Runner(
            manifestURL: manifestURL,
            outputDirectory: cli.output.deletingLastPathComponent(),
            configuration: configuration,
            preparedEvaluationPlanURL: try cli.requiredPreparedPlan(),
            preparedFrozenPlanURL: cli.preparedFrozenPlan,
            stopBeforeFrozen: cli.stopBeforeFrozen
        )
        let report = try await runner.run()
        print("V4 verdict: \(report.verdict.rawValue)")
        print("V4 report: \(cli.output.path)")
        return
    }

    if cli.command == "validate-dataset" {
        let report = try await DatasetScanner.scan(manifestURL: try cli.requiredManifest())
        try writeDatasetReport(report, output: cli.output)
        return
    }

    if cli.command == "dataset-audit" || cli.command == "dataset-audit-v4" {
        let manifestURL = try cli.requiredManifest()
        let report = try await V4DatasetAuditor.audit(manifestURL: manifestURL)
        try V4ReportWriter.write(report, to: cli.output)
        let main = report.pairs.filter { $0.suitability == .mainCalibration }.count
        let conditional = report.pairs.filter { $0.suitability == .conditional || $0.suitability == .diagnosticOnly }.count
        let rejected = report.pairs.filter { $0.suitability == .reject }.count
        print("V4 dataset audit: pairs=\(report.pairs.count), main=\(main), conditional=\(conditional), rejected=\(rejected)")
        print("V4 virgin frozen pairs: \(report.diversity.virginFrozenPairs); objective evaluation: NOT PERFORMED")
        print("V4 structural dataset verdict: \(report.verdict.rawValue)")
        print("V4 readiness scope: DATASET_INTEGRITY_ONLY (Pre-V6 holdout readiness is evaluated separately by correctness-review)")
        print("V4 report: \(cli.output.path)")
        return
    }

    if cli.command == "dataset-audit-preflight" {
        let manifestURL = try cli.requiredManifest()
        let auditURL = cli.output
        let lockURL = manifestURL.deletingLastPathComponent().appendingPathComponent("dataset-v4-lock.json")
        let evidence = try V4DatasetEvidenceValidator.validate(
            manifestURL: manifestURL,
            auditURL: auditURL,
            lockURL: lockURL,
            mediaScope: .tuneValidationOnly
        )
        print("V6 preflight audit evidence: manifest=\(evidence.manifestHash), lock=\(evidence.lockHash), audit=\(evidence.auditHash)")
        print("V6 preflight audit: Tune/Validation media validated; Virgin Frozen media not opened")
        return
    }

    if cli.command == "align" {
        let manifestURL = try cli.requiredManifest()
        let dataset = try await DatasetScanner.scan(manifestURL: manifestURL)
        var aligned: [PairAlignmentReport] = []
        for validation in dataset.validPairs {
            let urls = validation.pair.resolvedURLs(relativeTo: manifestURL)
            do {
                let sdr = try await FrameReader.read(url: urls.sdr, pixelFormat: CalibrationPixelFormat.sdrNV12, maxFrames: 240)
                let hdr = try await FrameReader.read(url: urls.hdr, pixelFormat: CalibrationPixelFormat.hdrP010, maxFrames: 240)
                let result = TemporalAligner.align(sdr: sdr, hdr: hdr)
                aligned.append(PairAlignmentReport(pairID: validation.pair.id, result: result))
            } catch {
                aligned.append(PairAlignmentReport(
                    pairID: validation.pair.id,
                    result: AlignmentResult(status: "REJECT", coarseOffsetSeconds: 0, matches: [], rejectedFrames: 0, medianConfidence: 0, notes: [error.localizedDescription])
                ))
            }
        }
        try FileManager.default.createDirectory(at: cli.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(AlignmentReportDocument(manifestPath: manifestURL.path, pairs: aligned)).write(to: cli.output)
        print("alignment report: \(cli.output.path), pairs: \(aligned.count)")
        return
    }

    let manifest = try cli.requiredManifest()
    let experiment = ExperimentConfig(seed: cli.seed)
    let runner = CalibrationRunner(manifestURL: manifest, experiment: experiment)

    switch cli.command {
    case "baseline":
        let baselineOnly = try await runner.baselineOnly()
        try CalibrationRunner.writeReport(baselineOnly, to: cli.output)
        try CalibrationReportWriter.writeCSV(baselineOnly, to: cli.output.deletingPathExtension().appendingPathExtension("csv"))
        try CalibrationReportWriter.writeHTML(baselineOnly, to: cli.output.deletingPathExtension().appendingPathExtension("html"))
        print("baseline verdict: \(baselineOnly.verdict.rawValue)")
    case "search", "run":
        let report = try await runner.run()
        try CalibrationRunner.writeReport(report, to: cli.output)
        try CalibrationReportWriter.writeCSV(report, to: cli.output.deletingPathExtension().appendingPathExtension("csv"))
        try CalibrationReportWriter.writeHTML(report, to: cli.output.deletingPathExtension().appendingPathExtension("html"))
        print("calibration verdict: \(report.verdict.rawValue)")
        print("report: \(cli.output.path)")
    case "validate", "frozen-test":
        guard let candidateURL = cli.candidate else { throw CLIError.missingCandidate }
        let report = try loadCalibrationReport(from: candidateURL)
        guard let parameters = report.selectedCandidate?.parameters else {
            print("verdict: DATASET_INSUFFICIENT (candidate contains no selected parameters)")
            return
        }
        let split: DatasetSplit = cli.command == "validate" ? .validation : .frozen
        let metrics = try await runner.evaluate(candidate: parameters, split: split)
        print("split: \(split.rawValue)")
        if let metrics {
            print(String(format: "objective: %.6f, scenes: %d, pairs: %d", metrics.objective, metrics.sceneCount, metrics.pairCount))
        } else {
            print("metrics: NOT MEASURED (no pairs in split)")
        }
    default:
        throw CLIError.unknownOption(cli.command)
    }
}

@main
struct HDRCalibrateMain {
    static func main() async {
        do {
            try await run(arguments: CommandLine.arguments)
        } catch CLIError.usage {
            print(CLIError.usageText)
        } catch {
            fputs("HDRCalibrate error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
