import XCTest
@testable import HDRCalibration

/// Per-window dark metrics and the `dark-gate` phase of calibrated-v8-youtube.
final class PresetStudyDarkGateTests: XCTestCase {
    /// A row whose pooled metrics carry the dark keys and whose windows are
    /// `scoredWindows` of `windows` scored.
    static func row(id: String = "r", split: String = "tune", objective: Double = 0.1, shapeObjective: Double = 0.1,
                    darkLoss: Double? = 0.2, slope: Double = 0.8, clipSlope: Double = 0.5,
                    windows: Int = 10, scoredWindows: Int = 10, crush: Double = 0.0002,
                    windowCrush: [Double]? = nil) -> PresetStudy.Row {
        var metrics = V2MetricsEvaluator.aggregate([])
        metrics.objective = objective
        metrics.invalidSampleCount = 0
        metrics.blackCrushRatio = crush
        let share = Double(scoredWindows) / Double(windows)
        if let darkLoss {
            metrics.luminanceRegionErrors = ["dark_slope_scored": share, "dark_slope_loss": darkLoss * share,
                                             "dark_slope": slope * share, "dark_slope_clip": clipSlope * share]
        } else {
            metrics.luminanceRegionErrors = ["dark_slope_scored": 0, "dark_slope_loss": 0, "dark_slope": 0, "dark_slope_clip": 0]
        }
        var shapeMetrics = metrics
        shapeMetrics.objective = shapeObjective
        var pairs: [String: PresetStudy.PairDarkMetrics] = [:]
        var objectives: [String: Double] = [:]
        for index in 0..<windows {
            let scored = index < scoredWindows && darkLoss != nil
            pairs["w\(index)"] = .init(darkSlopeLoss: scored ? darkLoss : nil, darkSlopeScoredShare: scored ? 1 : 0,
                                       blackCrushRatio: windowCrush?[index] ?? crush)
            objectives["w\(index)"] = objective
        }
        return PresetStudy.Row(
            id: id, stage: "test", split: split, shape: nil, parameters: PresetStudy.declaredParameters(),
            metrics: metrics, pairObjectives: objectives, shapeMetrics: shapeMetrics, shapePairObjectives: objectives,
            levelGain: nil, constraintsPassed: nil, rejectionReasons: [], pairDarkMetrics: pairs
        )
    }

    func testRowWithoutPairDarkMetricsDecodes() throws {
        let data = try JSONEncoder().encode(Self.row())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object["pairDarkMetrics"])
        object["pairDarkMetrics"] = nil
        let decoded = try JSONDecoder().decode(PresetStudy.Row.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.pairDarkMetrics)
    }

    func testValidationPassesAndFails() {
        let plain = Self.row(id: "decode-at-reference-white", slope: 0.5, clipSlope: 0.3)
        let pass = PresetStudy.validateDarkMetric(anchorTune: Self.row(slope: 0.6, clipSlope: 0.4, scoredWindows: 8), plainTune: plain)
        XCTAssertTrue(pass.passed, pass.reasons.joined(separator: "; "))
        XCTAssertFalse(pass.anchorSlopeAtLeastOne)
        XCTAssertEqual(pass.tuneCoverage, 0.8, accuracy: 1e-12)
        XCTAssertEqual(pass.anchorSlope ?? -1, 0.6, accuracy: 1e-12)
        XCTAssertEqual(pass.plainDecodeSlope ?? -1, 0.5, accuracy: 1e-12)

        let sparse = PresetStudy.validateDarkMetric(anchorTune: Self.row(slope: 0.6, clipSlope: 0.4, scoredWindows: 6), plainTune: plain)
        XCTAssertFalse(sparse.passed)
        XCTAssertTrue(sparse.reasons.contains { $0.contains("coverage") })

        let blunt = PresetStudy.validateDarkMetric(anchorTune: Self.row(slope: 0.6, clipSlope: 0.5, scoredWindows: 8), plainTune: plain)
        XCTAssertFalse(blunt.passed)
        XCTAssertTrue(blunt.reasons.contains { $0.contains("clip") })

        let steep = PresetStudy.validateDarkMetric(anchorTune: Self.row(slope: 1.1, clipSlope: 0.6), plainTune: plain)
        XCTAssertTrue(steep.anchorSlopeAtLeastOne)
    }

    func testDarkGateLimit() {
        let gate = PresetStudy.DarkGate(manifestSHA256: "x", anchor: "calibrated-v6-youtube", tuneLoss: 0.20, validationLoss: 0.30)
        XCTAssertEqual(gate.limit(split: "tune"), 0.215, accuracy: 1e-12)
        XCTAssertEqual(gate.limit(split: "validation"), 0.32, accuracy: 1e-12)
        XCTAssertEqual(gate.crushBackstop, 0.05)
    }

    func testDarkGateRefusesOtherManifest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = directory.appendingPathComponent("manifest.json")
        try Data("{}".utf8).write(to: manifest)
        let gateURL = directory.appendingPathComponent("dark-gate.json")
        try JSONEncoder().encode(PresetStudy.DarkGate(manifestSHA256: "00", anchor: "a", tuneLoss: 0.2, validationLoss: 0.2)).write(to: gateURL)
        XCTAssertThrowsError(try PresetStudy.loadDarkGate(gateURL, manifestURL: manifest))
        let hash = try ReproducibilityV2.sha256(url: manifest)
        try JSONEncoder().encode(PresetStudy.DarkGate(manifestSHA256: hash, anchor: "a", tuneLoss: 0.2, validationLoss: 0.2)).write(to: gateURL)
        XCTAssertEqual(try PresetStudy.loadDarkGate(gateURL, manifestURL: manifest).tuneLoss, 0.2)
    }

    func testDarkGateIsAPhase() {
        XCTAssertTrue(PresetStudy.phases.contains("dark-gate"))
        XCTAssertEqual(PresetStudy.phases, ["search", "check", "test", "crosscheck", "dark-gate", "window-offsets"])
    }

    /// Tune and Validation together exceed the 16,384 IOSurfaces a process can
    /// create (youtube-4k-v3: 183 windows, about 162 fit), so a split's
    /// prepared pairs are dropped before the next split is prepared: each
    /// phase runs its splits through `runSplit` one after the other.
    func testSplitsAreHeldOneAtATime() async throws {
        final class Held { nonisolated(unsafe) static var live = 0; init() { Held.live += 1 }; deinit { Held.live -= 1 } }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("preset-study-splits-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var progress = try PresetStudyProgress(url: directory.appendingPathComponent("search.progress.jsonl"),
                                               header: .init(phase: "search", manifestSHA256: "m", fingerprint: [:]),
                                               resume: false)
        var mostLive = 0
        var seen: [String] = []
        // Evaluators cached per window keep that window's frame buffers alive
        // (dark-gate run, 2026-11-15): they are released after each split too.
        var evaluators: [Held] = []
        for split in ["tune", "validation"] {
            _ = try await PresetStudy.runSplit(
                split: split, phase: "search", progress: &progress,
                nextStage: { index, _ in
                    index == 0 ? [PresetStudy.PlannedRow(id: "a", stage: "grid", parameters: PresetStudy.declaredParameters(), shape: nil)] : nil
                },
                prepare: {
                    seen.append("prepare \(split), evaluators \(evaluators.count)")
                    mostLive = max(mostLive, Held.live)
                    let pairs = (0..<(split == "tune" ? 5 : 4)).map { _ in Held() }
                    return PresetStudy.PreparedSplit(excluded: [:]) { item in
                        evaluators = pairs
                        seen.append("\(split):\(pairs.count)")
                        mostLive = max(mostLive, Held.live)
                        return Self.row(id: item.id, split: split)
                    }
                },
                finish: { $1 },
                release: { evaluators = [] })
        }
        XCTAssertEqual(seen, ["prepare tune, evaluators 0", "tune:5", "prepare validation, evaluators 0", "validation:4"])
        XCTAssertEqual(mostLive, 5)          // never 9: Tune was gone before Validation was prepared
        XCTAssertEqual(Held.live, 0)
    }
}
