import XCTest
import HDRCore
@testable import HDRCalibration

/// calibrated-v8-youtube's search: the tone × level grid, the dark gate in
/// the rejections, and the second ("beat") preset.
final class PresetStudyGridTests: XCTestCase {
    private typealias Fixture = PresetStudyDarkGateTests
    private let gate = PresetStudy.DarkGate(manifestSHA256: "x", anchor: "calibrated-v6-youtube", tuneLoss: 0.20, validationLoss: 0.20)

    func testToneLevelGrid() throws {
        let v6 = PresetStudyShape(preset: .calibratedV6YouTube)
        let grid = PresetStudy.toneLevelGrid(anchor: v6)
        XCTAssertEqual(grid.count, 208)
        XCTAssertEqual(Set(grid.map(\.id)).count, 208)
        XCTAssertTrue(grid.allSatisfy { $0.shape.chromaTrim == 1 })
        for (_, shape) in grid {
            var curve = shape
            curve.toneTrim = v6.toneTrim
            curve.chromaTrim = v6.chromaTrim
            curve.outputLevel = v6.outputLevel
            XCTAssertEqual(curve, v6)                       // seven curve values and headroom are v6's
        }
        let tones = Set(grid.compactMap { $0.shape.toneTrim.map { Int(($0 * 100).rounded()) } })
        XCTAssertEqual(tones, Set(stride(from: 25, through: 100, by: 5)))
        let ratios = Set(grid.map { Int(($0.shape.outputLevel / v6.outputLevel * 1000).rounded()) })
        XCTAssertEqual(ratios, Set(stride(from: 1000, through: 1300, by: 25)))
        let seed21 = PresetStudy.seedShapes(anchor: v6)[21]
        let point = try XCTUnwrap(grid.first { $0.id == "grid_t075_l1100" })
        XCTAssertEqual(point.shape.toneTrim ?? -1, seed21.toneTrim ?? -2, accuracy: 1e-5)
        XCTAssertEqual(point.shape.outputLevel, seed21.outputLevel, accuracy: 1e-5)
        XCTAssertEqual(point.shape.chromaTrim, seed21.chromaTrim)
    }

    /// The same grid reading youtube-hlg-lut-v1: each level is also raised by
    /// the table's luminance shift at that tone, so the multipliers mean what
    /// they mean on the grid table.
    func testLUTToneLevelGrid() throws {
        let v6 = PresetStudyShape(preset: .calibratedV6YouTube)
        let grid = PresetStudy.toneLevelGrid(anchor: v6, table: .lut)
        XCTAssertEqual(grid.count, 208)
        XCTAssertTrue(grid.allSatisfy { $0.id.hasPrefix("lut_t") && $0.shape.trimTable == "lut" && $0.shape.chromaTrim == 1 })
        let point = try XCTUnwrap(grid.first { $0.id == "lut_t060_l1100" })
        XCTAssertEqual(point.shape.toneTrim ?? -1, 0.6, accuracy: 1e-6)
        let shift = HDRColorMath.youtubeTrimLUTLuminanceShift
        XCTAssertGreaterThan(shift, 0)
        XCTAssertEqual(point.shape.outputLevel, v6.outputLevel * 1.1 * exp2(shift * 0.6), accuracy: 1e-4)
        XCTAssertNil(PresetStudy.toneLevelGrid(anchor: v6).first?.shape.trimTable, "the grid table stays the default")
    }

    /// The table travels with a shape into the evaluated configuration and
    /// back; nil (every earlier artifact) is the grid and is not encoded.
    func testTrimTableReachesTheConfiguration() throws {
        var shape = PresetStudyShape(preset: .experimentalYouTubeLUT)
        XCTAssertEqual(shape.trimTable, "lut")
        let parameters = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        XCTAssertEqual(parameters.youtubeTrimTable, "lut")
        XCTAssertEqual(try parameters.configuration().youtubeTrimTable, .lut)
        shape.trimTable = nil
        let grid = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        XCTAssertEqual(try grid.configuration().youtubeTrimTable, .grid)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(grid), as: UTF8.self).contains("youtubeTrimTable"))
        var unknown = parameters
        unknown.youtubeTrimTable = "cube"
        XCTAssertThrowsError(try unknown.configuration())
        XCTAssertNil(PresetStudyShape(preset: .calibratedV7YouTube).trimTable)
        XCTAssertEqual(try PresetStudy.parse(arguments: ["--trim-table", "lut"]).trimTable, .lut)
        XCTAssertEqual(try PresetStudy.parse(arguments: []).trimTable, .grid)
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--trim-table", "cube"]))
    }

    /// `--trim-table` takes every study name of `HDRYouTubeTrimTable`.
    func testV2TrimTableNamesParse() throws {
        for (name, table) in [("grid", HDRYouTubeTrimTable.grid), ("lut", .lut), ("lut-v2-709", .lutV2Chroma709),
                              ("lut-v2-scale", .lutV2ScaleICtCp), ("lut-v2-offsets", .lutV2Offsets)] {
            XCTAssertEqual(try PresetStudy.parse(arguments: ["--trim-table", name]).trimTable, table, name)
        }
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--trim-table", "lut-v3"]))
    }

    /// A v2 grid names its points after the table and raises each level by
    /// the v2 record's own luminance shift at that tone.
    func testV2ToneLevelGridUsesItsOwnShift() throws {
        let v6 = PresetStudyShape(preset: .calibratedV6YouTube)
        let shiftV2 = HDRColorMath.youtubeTrimLuminanceShift(for: .lutV2Chroma709)
        XCTAssertEqual(shiftV2, HDRColorMath.youtubeTrimLUTV2LuminanceShift)
        XCTAssertGreaterThan(shiftV2, 0)
        let grid = PresetStudy.toneLevelGrid(anchor: v6, table: .lutV2Chroma709)
        XCTAssertEqual(grid.count, 208)
        XCTAssertEqual(Set(grid.map(\.id)).count, 208)
        XCTAssertTrue(grid.allSatisfy { $0.id.hasPrefix("lut-v2-709_t") && $0.shape.trimTable == "lut-v2-709" })
        let point = try XCTUnwrap(grid.first { $0.id == "lut-v2-709_t095_l1150" })
        XCTAssertEqual(point.shape.toneTrim ?? -1, 0.95, accuracy: 1e-6)
        XCTAssertEqual(point.shape.outputLevel, v6.outputLevel * 1.15 * exp2(shiftV2 * 0.95), accuracy: 1e-6)
        XCTAssertEqual(point.shape.trimTable, "lut-v2-709")
        for table in [HDRYouTubeTrimTable.lutV2ScaleICtCp, .lutV2Offsets] {
            let other = PresetStudy.toneLevelGrid(anchor: v6, table: table)
            XCTAssertTrue(other.allSatisfy { $0.id.hasPrefix(table.studyName + "_t") && $0.shape.trimTable == table.studyName })
            XCTAssertEqual(other.map(\.shape.outputLevel), grid.map(\.shape.outputLevel))
        }
        XCTAssertTrue(PresetStudy.toneLevelGrid(anchor: v6, table: .grid).allSatisfy { $0.id.hasPrefix("grid_t") && $0.shape.trimTable == nil })
    }

    /// Every study name reaches the evaluated configuration as its table.
    func testTrimTableNamesReachTheConfiguration() throws {
        var shape = PresetStudyShape(preset: .calibratedV9YouTube)
        for table in HDRYouTubeTrimTable.allCases {
            shape.trimTable = table.studyName
            let parameters = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
            XCTAssertEqual(parameters.youtubeTrimTable, table.studyName)
            XCTAssertEqual(try parameters.configuration().youtubeTrimTable, table, table.studyName)
        }
        var unknown = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        unknown.youtubeTrimTable = "lut-v3"
        XCTAssertThrowsError(try unknown.configuration())
    }

    /// A preset used as anchor or beat keeps its table through the shape.
    func testShapeFromPresetKeepsEveryTable() throws {
        for table in HDRYouTubeTrimTable.allCases {
            var preset = HDRConfiguration.calibratedV9YouTube
            preset.youtubeTrimTable = table
            let shape = PresetStudyShape(preset: preset)
            XCTAssertEqual(shape.trimTable, table == .grid ? nil : table.studyName, table.studyName)
            let parameters = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
            XCTAssertEqual(try parameters.configuration().youtubeTrimTable, table, table.studyName)
        }
        XCTAssertEqual(PresetStudyShape(preset: .calibratedV9YouTube).trimTable, "lut")
        XCTAssertEqual(try PresetStudy.anchorRow("calibrated-v9-youtube").shape.trimTable, "lut")
    }

    func testDarkGateReplacesCrushClause() {
        let anchor = Fixture.row(id: "v6-youtube", shapeObjective: 0.2, crush: 0.0002)
        let lift = Fixture.row(id: "decode-at-reference-white")
        // More crush than the anchor, dark loss within 0.215, every window below 5%.
        let candidate = Fixture.row(id: "c", shapeObjective: 0.1, darkLoss: 0.21, crush: 0.0003)
        XCTAssertTrue(PresetStudy.tuneRejections(candidate, baseline: anchor, liftBaseline: lift, label: "v6").contains("black crush"))
        XCTAssertEqual(PresetStudy.tuneRejections(candidate, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate), [])
        var windows = [Double](repeating: 0.0003, count: 10)
        windows[3] = 0.06
        let backstop = Fixture.row(id: "c", shapeObjective: 0.1, darkLoss: 0.21, crush: 0.0003, windowCrush: windows)
        XCTAssertEqual(PresetStudy.tuneRejections(backstop, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate),
                       ["black crush backstop"])
        let flat = Fixture.row(id: "c", shapeObjective: 0.1, darkLoss: 0.3)
        XCTAssertEqual(PresetStudy.tuneRejections(flat, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate), ["dark slope"])
    }

    func testUnmeasurableDarkLossIsRejected() {
        let anchor = Fixture.row(id: "v6-youtube", shapeObjective: 0.2)
        let lift = Fixture.row(id: "decode-at-reference-white")
        let blind = Fixture.row(id: "c", shapeObjective: 0.1, darkLoss: nil)
        XCTAssertEqual(PresetStudy.tuneRejections(blind, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate), ["dark slope"])
        let validation = Fixture.row(id: "c", split: "validation", objective: 0.05, shapeObjective: 0.1, darkLoss: nil)
        let anchorValidation = Fixture.row(id: "v6-youtube", split: "validation", shapeObjective: 0.2)
        XCTAssertTrue(PresetStudy.validationRejections(validation, baseline: anchorValidation, liftBaseline: lift, label: "v6",
                                                       darkGate: gate).contains("dark slope"))
    }

    func testBeatAddsObjectiveReasons() {
        let anchor = Fixture.row(id: "v6-youtube", split: "validation", objective: 0.10, shapeObjective: 0.10)
        let v7 = Fixture.row(id: "v7-youtube", split: "validation", objective: 0.08, shapeObjective: 0.08)
        let lift = Fixture.row(id: "decode-at-reference-white", split: "validation")
        let between = Fixture.row(id: "c", split: "validation", objective: 0.09, shapeObjective: 0.09, darkLoss: 0.2)
        XCTAssertEqual(PresetStudy.validationRejections(between, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate),
                       [])
        let reasons = PresetStudy.validationRejections(between, baseline: anchor, liftBaseline: lift, label: "v6", darkGate: gate,
                                                       beat: (v7, "v7"))
        XCTAssertEqual(reasons, ["Validation objective is not better than v7", "shape objective not better than v7"])
        let tuneAnchor = Fixture.row(id: "v6-youtube", shapeObjective: 0.10)
        let tuneV7 = Fixture.row(id: "v7-youtube", shapeObjective: 0.08)
        let tune = Fixture.row(id: "c", shapeObjective: 0.09, darkLoss: 0.2)
        XCTAssertEqual(PresetStudy.tuneRejections(tune, baseline: tuneAnchor, liftBaseline: Fixture.row(), label: "v6", darkGate: gate,
                                                  beat: (tuneV7, "v7")), ["shape objective not better than v7"])
    }

    func testValidationShortlistTwoPerTone() {
        var rows: [PresetStudy.Row] = []
        for tone: Float in [0.25, 0.5, 0.75] {
            for (index, objective) in [0.4, 0.1, 0.3, 0.2].enumerated() {
                var row = Fixture.row(id: "t\(tone)_\(index)", objective: objective)
                var shape = PresetStudyShape(preset: .calibratedV6YouTube)
                shape.toneTrim = tone
                row.shape = shape
                rows.append(row)
            }
        }
        let shortlist = PresetStudy.validationShortlist(rows)
        XCTAssertEqual(shortlist.count, 6)
        XCTAssertEqual(Set(shortlist.map(\.id)), ["t0.25_1", "t0.25_3", "t0.5_1", "t0.5_3", "t0.75_1", "t0.75_3"])
    }

    func testBeatRowIsReallyV7() throws {
        let (id, shape) = try PresetStudy.anchorRow("calibrated-v7-youtube")
        XCTAssertEqual(id, "v7-youtube")
        XCTAssertEqual(shape.toneTrim ?? -1, 0.043879293, accuracy: 1e-6)
        XCTAssertEqual(shape.chromaTrim ?? -1, 0.9281699, accuracy: 1e-6)
        XCTAssertEqual(shape.outputLevel, 4.3437433, accuracy: 1e-6)
    }

    func testOptionsParseGridDarkGateBeat() throws {
        let options = try PresetStudy.parse(arguments: [
            "--phase", "search", "--grid", "tone-level", "--dark-gate", "g.json", "--beat", "calibrated-v7-youtube"
        ])
        XCTAssertTrue(options.searchGrid)
        XCTAssertEqual(options.darkGatePath, "g.json")
        XCTAssertEqual(options.beat, "calibrated-v7-youtube")
        XCTAssertFalse(try PresetStudy.parse(arguments: []).searchGrid)
        XCTAssertNil(try PresetStudy.parse(arguments: []).beat)
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--grid", "foo"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--beat", "calibrated-v9"]))
    }

    func testBeatCriterionAndVerdict() {
        let criterion = PresetStudy.successCriterion(anchor: "calibrated-v6-youtube", beat: "calibrated-v7-youtube")
        XCTAssertTrue(criterion.contains("below calibrated-v6-youtube's and below calibrated-v7-youtube's on both yardsticks"))
        XCTAssertTrue(criterion.contains("pooled over all Test windows"))
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v6-youtube", beat: "calibrated-v7-youtube", wins: true), "CANDIDATE_BEATS_V7")
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v6-youtube", beat: "calibrated-v7-youtube", wins: false),
                       "CANDIDATE_DOES_NOT_BEAT_V7")
        // Without a beat, the old text and names.
        XCTAssertEqual(PresetStudy.successCriterion(anchor: "calibrated-v6-youtube", beat: nil),
                       PresetStudy.successCriterion(anchor: "calibrated-v6-youtube"))
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v6-youtube", beat: nil, wins: true), "CANDIDATE_BEATS_V6")
    }

    func testVerdictNeedsBothRows() {
        let v6 = Fixture.row(id: "v6-youtube", objective: 0.12, shapeObjective: 0.12)
        let v7 = Fixture.row(id: "v7-youtube", objective: 0.11, shapeObjective: 0.10)
        let candidate = Fixture.row(id: "candidate-youtube", objective: 0.10, shapeObjective: 0.105)
        XCTAssertTrue(PresetStudy.beatsAll(candidate, [v6]))
        XCTAssertFalse(PresetStudy.beatsAll(candidate, [v6, v7]))      // loses to v7 on shape
        let better = Fixture.row(id: "candidate-youtube", objective: 0.10, shapeObjective: 0.09)
        XCTAssertTrue(PresetStudy.beatsAll(better, [v6, v7]))
    }
}
