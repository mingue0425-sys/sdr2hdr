import Metal
import XCTest
import HDRCore
@testable import HDRCalibration

/// Resuming `search`, `check` and `dark-gate` from their `*.progress.jsonl`: rows recorded as `row/<split>/<id>`,
/// a split's exclusions as `excluded/<split>`, and a split whose planned rows are all recorded is not prepared.
final class PresetStudyResumeTests: XCTestCase {
    private typealias Fixture = PresetStudyDarkGateTests
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("preset-study-resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func progress(resume: Bool = false) throws -> PresetStudyProgress {
        try PresetStudyProgress(url: directory.appendingPathComponent("search.progress.jsonl"),
                                header: .init(phase: "search", manifestSHA256: "abc", fingerprint: ["anchor": "v6"]),
                                resume: resume)
    }

    private func planned(_ ids: [String]) -> [PresetStudy.PlannedRow] {
        ids.map { PresetStudy.PlannedRow(id: $0, stage: "grid", parameters: PresetStudy.declaredParameters(), shape: nil) }
    }

    func testPendingRowsSkipDone() throws {
        var progress = try progress()
        try progress.append(key: PresetStudyProgress.rowKey(split: "tune", id: "a"), Fixture.row(id: "a"))
        let plan = planned(["a", "b", "c"])
        XCTAssertEqual(PresetStudy.pending(plan, progress: progress, split: "tune").map(\.id), ["b", "c"])
        XCTAssertEqual(PresetStudy.pending(plan, progress: progress, split: "validation").map(\.id), ["a", "b", "c"])
    }

    func testSplitWithAllRowsDoneIsNotPrepared() throws {
        var progress = try progress()
        let plan = planned(["a", "b"])
        XCTAssertTrue(PresetStudy.splitNeedsPreparation(plan, progress: progress, split: "tune"))
        for id in ["a", "b"] {
            try progress.append(key: PresetStudyProgress.rowKey(split: "tune", id: id), Fixture.row(id: id))
        }
        // Every row is recorded, but not the split's exclusions: the windows the rows were scored on are unknown.
        XCTAssertTrue(PresetStudy.splitNeedsPreparation(plan, progress: progress, split: "tune"))
        try progress.append(key: PresetStudy.excludedKey(split: "tune"), [String: String]())
        XCTAssertFalse(PresetStudy.splitNeedsPreparation(plan, progress: progress, split: "tune"))
        XCTAssertTrue(PresetStudy.splitNeedsPreparation(planned(["a", "b", "c"]), progress: progress, split: "tune"))
        XCTAssertTrue(PresetStudy.splitNeedsPreparation(plan, progress: progress, split: "validation"))
    }

    func testFingerprintIncludesTheTableHash() throws {
        var options = try PresetStudy.parse(arguments: [
            "--grid", "tone-level", "--trim-table", "lut-v2-709", "--colour-forms", "lut-v2-offsets,lut-v2-scale",
            "--anchor", "calibrated-v6-youtube", "--beat", "calibrated-v9-youtube"
        ])
        let header = PresetStudy.searchProgressHeader(manifestSHA256: "m", darkGateSHA256: "d", options: options)
        XCTAssertEqual(header.phase, "search")
        XCTAssertEqual(header.manifestSHA256, "m")
        XCTAssertEqual(header.fingerprint["youtubeTrimLUTV2RecordSHA256"], HDRColorMath.youtubeTrimLUTV2RecordSHA256)
        XCTAssertEqual(header.fingerprint["darkGateSHA256"], "d")
        XCTAssertEqual(header.fingerprint["trimTable"], "lut-v2-709")
        XCTAssertEqual(header.fingerprint["colourForms"], "lut-v2-offsets,lut-v2-scale")
        XCTAssertEqual(header.fingerprint["anchor"], "calibrated-v6-youtube")
        XCTAssertEqual(header.fingerprint["beat"], "calibrated-v9-youtube")
        options.colourForms = [.lutV2Offsets]
        XCTAssertNotEqual(PresetStudy.searchProgressHeader(manifestSHA256: "m", darkGateSHA256: "d", options: options), header)
        options.resume = true
        options.colourForms = [.lutV2Offsets, .lutV2ScaleICtCp]
        XCTAssertEqual(PresetStudy.searchProgressHeader(manifestSHA256: "m", darkGateSHA256: "d", options: options), header,
                       "--resume is not part of the fingerprint")
    }

    /// Recorded rows are read back, the split is prepared once for the rest, each new row is gated and recorded, and
    /// a second run prepares nothing.
    func testRunSplitScoresOnlyPendingRowsAndPreparesOnce() async throws {
        var progress = try progress()
        var recorded = Fixture.row(id: "a")
        recorded.stage = "recorded"
        try progress.append(key: PresetStudyProgress.rowKey(split: "tune", id: "a"), recorded)
        var prepared = 0, scored: [String] = [], released = 0
        func run(_ progress: inout PresetStudyProgress) async throws -> [PresetStudy.Row] {
            try await PresetStudy.runSplit(
                split: "tune", phase: "search", progress: &progress,
                nextStage: { index, rows in
                    switch index {
                    case 0: return self.planned(["a", "b"])
                    case 1: return self.planned(rows.count == 2 ? ["c"] : ["never"])
                    default: return nil
                    }
                },
                prepare: {
                    prepared += 1
                    return PresetStudy.PreparedSplit(excluded: ["w9": "alignmentFailed(\"x\")"]) { item in
                        scored.append(item.id)
                        return Fixture.row(id: item.id)
                    }
                },
                finish: { _, row in
                    var row = row
                    row.rejectionReasons = ["gated"]
                    return row
                },
                release: { released += 1 }
            ).rows
        }
        let rows = try await run(&progress)
        XCTAssertEqual(rows.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(rows.map(\.stage), ["recorded", "test", "test"])
        XCTAssertEqual(rows.map(\.rejectionReasons), [[], ["gated"], ["gated"]])
        XCTAssertEqual(scored, ["b", "c"])
        XCTAssertEqual([prepared, released], [1, 1])
        XCTAssertEqual(try progress.decodedValue([String: String].self, key: PresetStudy.excludedKey(split: "tune")),
                       ["w9": "alignmentFailed(\"x\")"])

        var resumed = try self.progress(resume: true)
        let again = try await run(&resumed)
        XCTAssertEqual(again.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(again.map(\.rejectionReasons), [[], ["gated"], ["gated"]])
        XCTAssertEqual([prepared, released], [1, 1], "a fully recorded split is not prepared")
    }

    /// A window lost for a reason other than alignment may be transient: the split is not recorded, nothing is scored.
    func testRunSplitLeavesTheSplitUnrecordedOnOtherFailures() async throws {
        var progress = try progress()
        var scored = 0
        do {
            _ = try await PresetStudy.runSplit(
                split: "tune", phase: "search", progress: &progress,
                nextStage: { index, _ in index == 0 ? self.planned(["a"]) : nil },
                prepare: {
                    PresetStudy.PreparedSplit(excluded: ["w1": "decodeFailed(\"IOSurface\")"]) { item in
                        scored += 1
                        return Fixture.row(id: item.id)
                    }
                },
                finish: { $1 }, release: {})
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue("\(error)".contains("w1"), "\(error)")
        }
        XCTAssertEqual(scored, 0)
        XCTAssertFalse(progress.contains(PresetStudy.excludedKey(split: "tune")))
        XCTAssertFalse(progress.contains(PresetStudyProgress.rowKey(split: "tune", id: "a")))
    }

    /// Rows recorded on one set of windows are not mixed with rows scored on another.
    func testRunSplitRefusesChangedExclusions() async throws {
        var progress = try progress()
        try progress.append(key: PresetStudy.excludedKey(split: "tune"), [String: String]())
        do {
            _ = try await PresetStudy.runSplit(
                split: "tune", phase: "search", progress: &progress,
                nextStage: { index, _ in index == 0 ? self.planned(["a"]) : nil },
                prepare: {
                    PresetStudy.PreparedSplit(excluded: ["w1": "alignmentFailed(\"x\")"]) { Fixture.row(id: $0.id) }
                },
                finish: { $1 }, release: {})
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue("\(error)".contains("excluded"), "\(error)")
        }
        XCTAssertFalse(progress.contains(PresetStudyProgress.rowKey(split: "tune", id: "a")))
    }

    // MARK: - The search, resumed from a complete progress file (no media is opened)

    /// A manifest whose media do not exist, a dark gate written for it, and the v10 search options.
    private func searchFixture() throws -> (manifest: URL, options: PresetStudy.Options) {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try Data("""
        {"version": 1, "pairs": [
          {"id": "a_w00", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"},
          {"id": "b_w00", "video": "b", "split": "validation", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"}
        ]}
        """.utf8).write(to: manifestURL)
        let gateURL = directory.appendingPathComponent("dark-gate.json")
        try PresetStudy.write(PresetStudy.DarkGate(manifestSHA256: try ReproducibilityV2.sha256(url: manifestURL),
                                                   anchor: "calibrated-v6-youtube", tuneLoss: 0.2, validationLoss: 0.2), to: gateURL)
        var options = try PresetStudy.parse(arguments: [
            "--grid", "tone-level", "--dark-gate", gateURL.path, "--trim-table", "lut-v2-709",
            "--colour-forms", "lut-v2-scale,lut-v2-offsets", "--anchor", "calibrated-v6-youtube", "--beat", "calibrated-v9-youtube"
        ])
        options.resume = true
        return (manifestURL, options)
    }

    /// Records every row the v10 search plans, as the search itself would after its gates. Validation rows of form
    /// (iii) are 10% lower in colour and 0.001 higher in objective than the rival's; `validationPasses` sets the gates.
    private func recordSearch(manifest: URL, options: PresetStudy.Options, validationPasses: Bool) throws -> [PresetStudy.Row] {
        var progress = try PresetStudyProgress(
            url: directory.appendingPathComponent("search.progress.jsonl"),
            header: PresetStudy.searchProgressHeader(
                manifestSHA256: try ReproducibilityV2.sha256(url: manifest),
                darkGateSHA256: try ReproducibilityV2.sha256(url: URL(fileURLWithPath: options.darkGatePath!)), options: options),
            resume: false)
        func record(_ row: PresetStudy.Row) throws {
            try progress.append(key: PresetStudyProgress.rowKey(split: row.split, id: row.id), row)
        }
        func row(_ id: String, split: String, stage: String, objective: Double, colour: Double = 5,
                 shape: PresetStudyShape?, passed: Bool?) -> PresetStudy.Row {
            var row = Fixture.row(id: id, split: split, objective: objective, shapeObjective: objective)
            row.stage = stage
            row.shape = shape
            row.metrics.luminanceRegionErrors["colour_de_itp"] = colour
            row.constraintsPassed = passed
            row.rejectionReasons = passed == false ? ["dark slope"] : []
            return row
        }
        let baselineIDs = ["v6-youtube", "decode-at-reference-white", "v5-plain", "v2-plain", "v5-youtube", "v9-youtube"]
        let anchor = try PresetStudy.anchorRow("calibrated-v6-youtube").shape
        var tuneGrid: [PresetStudy.Row] = []
        for split in ["tune", "validation"] {
            try progress.append(key: PresetStudy.excludedKey(split: split), [String: String]())
            for id in baselineIDs { try record(row(id, split: split, stage: "baseline", objective: 0.1, shape: nil, passed: nil)) }
        }
        for (index, point) in PresetStudy.toneLevelGrid(anchor: anchor, table: .lutV2Chroma709).enumerated() {
            let gridRow = row(point.id, split: "tune", stage: "grid", objective: 0.08 + Double(index) * 1e-5, shape: point.shape,
                              passed: true)
            tuneGrid.append(gridRow)
            try record(gridRow)
        }
        let shortlist = PresetStudy.validationShortlist(tuneGrid)
        XCTAssertEqual(shortlist.count, 32)
        var validation: [PresetStudy.Row] = []
        for (rank, rival) in shortlist.enumerated() {
            validation.append(row(rival.id, split: "validation", stage: "grid", objective: 0.07 + Double(rank) * 1e-5,
                                  shape: rival.shape, passed: validationPasses))
        }
        for (form, colour, cost) in [(HDRYouTubeTrimTable.lutV2ScaleICtCp, 4.9, 0.0005), (.lutV2Offsets, 4.5, 0.001)] {
            for (rank, point) in PresetStudy.formShortlist(shortlist, form: form).enumerated() {
                try record(row(point.id, split: "tune", stage: "form", objective: 0.08, shape: point.shape, passed: true))
                validation.append(row(point.id, split: "validation", stage: "form", objective: 0.07 + Double(rank) * 1e-5 + cost,
                                      colour: colour, shape: point.shape, passed: validationPasses))
            }
        }
        for validationRow in validation { try record(validationRow) }
        return validation
    }

    private func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity",
                                                                        nan: "NaN")
        return decoder
    }

    func testResumedSearchSelectsAcrossFormsAndFreezesTwoShapes() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let (manifest, options) = try searchFixture()
        let validation = try recordSearch(manifest: manifest, options: options, validationPasses: true)
        try await PresetStudy.search(manifestURL: manifest, output: directory, device: device, options: options)
        let report = try decoder().decode(PresetStudy.SearchReport.self,
                                          from: Data(contentsOf: directory.appendingPathComponent("search.json")))
        let selection = try XCTUnwrap(report.selection)
        let rivalBest = validation.filter { $0.stage == "grid" }.min { $0.metrics.objective < $1.metrics.objective }!
        let offsetsID = "lut-v2-offsets_" + rivalBest.id.dropFirst("lut-v2-709_".count)
        XCTAssertEqual(selection.selectedID, offsetsID)
        XCTAssertEqual(selection.selectedForm, "lut-v2-offsets")
        XCTAssertEqual(selection.rival709ID, rivalBest.id)
        XCTAssertEqual(report.selectedID, offsetsID)
        XCTAssertTrue(report.selectionReason.contains(offsetsID) && report.selectionReason.contains(rivalBest.id),
                      report.selectionReason)
        XCTAssertEqual(report.candidates.count, 208 + 64)
        XCTAssertEqual(report.validated.count, 96)
        XCTAssertEqual(report.baselines.count, 12)
        XCTAssertEqual(report.tunePairs, ["a_w00"])
        XCTAssertEqual(report.validationPairs, ["b_w00"])
        let selected = try JSONDecoder().decode(PresetStudyShape.self,
                                                from: Data(contentsOf: directory.appendingPathComponent("selected.json")))
        let rival = try JSONDecoder().decode(PresetStudyShape.self,
                                             from: Data(contentsOf: directory.appendingPathComponent("rival-709.json")))
        XCTAssertEqual(selected.trimTable, "lut-v2-offsets")
        XCTAssertEqual(rival, rivalBest.shape)
        XCTAssertEqual(selected.toneTrim, rival.toneTrim)
        XCTAssertEqual(selected.outputLevel, rival.outputLevel)
    }

    /// No row qualifies: search.json carries the reason, no shape is written (a stale one is removed), and the
    /// search throws `NoCandidate` (the CLI's exit 3).
    func testResumedSearchWithoutQualifyingRowWritesTheReasonAndNoShape() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let (manifest, options) = try searchFixture()
        _ = try recordSearch(manifest: manifest, options: options, validationPasses: false)
        try Data("{}".utf8).write(to: directory.appendingPathComponent("selected.json"))
        do {
            try await PresetStudy.search(manifestURL: manifest, output: directory, device: device, options: options)
            XCTFail("expected NoCandidate")
        } catch let stop as PresetStudy.NoCandidate {
            XCTAssertFalse(stop.reason.isEmpty)
        }
        let report = try decoder().decode(PresetStudy.SearchReport.self,
                                          from: Data(contentsOf: directory.appendingPathComponent("search.json")))
        let selection = try XCTUnwrap(report.selection)
        XCTAssertNil(selection.selectedID)
        XCTAssertNil(selection.selectedForm)
        XCTAssertNil(selection.rival709ID)
        XCTAssertFalse(selection.reason.isEmpty)
        XCTAssertNil(report.selectedID)
        for file in ["selected.json", "rival-709.json"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path), file)
        }
    }
}
