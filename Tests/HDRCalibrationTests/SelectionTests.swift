import XCTest
import HDRCore
@testable import HDRCalibration

/// calibrated-v10-youtube's selection across colour forms (spec "Selection rule on Validation"), the two frozen
/// shapes, the form shortlists, the two-candidate check plan and the options that drive them.
final class SelectionTests: XCTestCase {
    private typealias Fixture = PresetStudyDarkGateTests
    private let rival = HDRYouTubeTrimTable.lutV2Chroma709
    private let challengers: [HDRYouTubeTrimTable] = [.lutV2Offsets, .lutV2ScaleICtCp]

    /// A row of `form` at one grid point, with its pooled colour yardstick and whether it passed its split's gates.
    private func row(_ form: HDRYouTubeTrimTable, point: String = "t095_l1150", split: String = "validation",
                     objective: Double, colour: Double?, passed: Bool = true) -> PresetStudy.Row {
        var row = Fixture.row(id: "\(form.studyName)_\(point)", split: split, objective: objective)
        if let colour { row.metrics.luminanceRegionErrors["colour_de_itp"] = colour }
        var shape = PresetStudyShape(preset: .calibratedV6YouTube)
        shape.toneTrim = 0.95
        shape.chromaTrim = 1
        shape.trimTable = form.studyName
        row.shape = shape
        row.constraintsPassed = passed
        row.rejectionReasons = passed ? [] : ["dark slope"]
        return row
    }

    /// Passing Tune twins for `rows`.
    private func tune(_ rows: [PresetStudy.Row]) -> [PresetStudy.Row] {
        rows.map { row in
            var twin = row
            twin.split = "tune"
            return twin
        }
    }

    private func select(_ validation: [PresetStudy.Row], tune tuneRows: [PresetStudy.Row]? = nil) -> PresetStudy.FormSelection {
        PresetStudy.selectAcrossForms(tune: tuneRows ?? tune(validation), validation: validation, rival: rival,
                                      challengers: challengers)
    }

    func testOffsetsReplaceRivalWithEightPercentAndSmallObjectiveCost() {
        let rivalRow = row(rival, objective: 0.0700, colour: 5.0)
        let worseRival = row(rival, point: "t090_l1150", objective: 0.0705, colour: 4.0)
        let offsets = row(.lutV2Offsets, objective: 0.0710, colour: 4.55)
        let scale = row(.lutV2ScaleICtCp, objective: 0.0702, colour: 4.9)
        let validation = [rivalRow, worseRival, offsets, scale]
        let selection = select(validation)
        XCTAssertEqual(selection.selectedID, offsets.id)
        XCTAssertEqual(selection.selectedForm, "lut-v2-offsets")
        XCTAssertEqual(selection.rival709ID, rivalRow.id)
        XCTAssertEqual(selection.bestByForm, ["lut-v2-709": rivalRow.id, "lut-v2-offsets": offsets.id,
                                              "lut-v2-scale": scale.id])
        XCTAssertTrue(selection.reason.contains(offsets.id), selection.reason)
        XCTAssertTrue(selection.reason.contains(rivalRow.id), selection.reason)
        let frozen = PresetStudy.frozenShapes(selection, validation: validation)
        XCTAssertEqual(frozen.map(\.file), ["selected.json", "rival-709.json"])
        XCTAssertEqual(frozen[0].shape, offsets.shape)
        XCTAssertEqual(frozen[1].shape, rivalRow.shape)
    }

    func testOffsetsNeedEightPercent() {
        let rivalRow = row(rival, objective: 0.0700, colour: 5.0)
        let offsets = row(.lutV2Offsets, objective: 0.0705, colour: 4.65)
        let scale = row(.lutV2ScaleICtCp, objective: 0.0710, colour: 4.55)
        let selection = select([rivalRow, offsets, scale])
        XCTAssertEqual(selection.selectedID, scale.id)
        XCTAssertEqual(selection.selectedForm, "lut-v2-scale")
        XCTAssertEqual(selection.rival709ID, rivalRow.id)
    }

    func testObjectiveMarginIsBinding() {
        let rivalRow = row(rival, objective: 0.0700, colour: 5.0)
        let offsets = row(.lutV2Offsets, objective: 0.0716, colour: 4.0)
        let scale = row(.lutV2ScaleICtCp, objective: 0.0700, colour: 4.8)
        let selection = select([rivalRow, offsets, scale])
        XCTAssertNotEqual(selection.selectedForm, "lut-v2-offsets")
        XCTAssertEqual(selection.selectedID, rivalRow.id)
        XCTAssertNil(selection.rival709ID)
    }

    func testRivalWinsFreezesOneShape() {
        let rivalRow = row(rival, objective: 0.0700, colour: 5.0)
        let offsets = row(.lutV2Offsets, objective: 0.0690, colour: 4.9)
        let validation = [rivalRow, offsets]
        let selection = select(validation)
        XCTAssertEqual(selection.selectedID, rivalRow.id)
        XCTAssertEqual(selection.selectedForm, "lut-v2-709")
        XCTAssertNil(selection.rival709ID)
        XCTAssertTrue(selection.reason.contains(rivalRow.id), selection.reason)
        let frozen = PresetStudy.frozenShapes(selection, validation: validation)
        XCTAssertEqual(frozen.map(\.file), ["selected.json"])
        XCTAssertEqual(frozen[0].shape, rivalRow.shape)
    }

    func testNoRivalRowSelectsLowestObjectiveOfOthers() {
        let rivalRow = row(rival, objective: 0.0650, colour: 5.0, passed: false)
        let offsets = row(.lutV2Offsets, objective: 0.0720, colour: 3.0)
        let scale = row(.lutV2ScaleICtCp, objective: 0.0710, colour: 4.5)
        let validation = [rivalRow, offsets, scale]
        let selection = select(validation)
        XCTAssertEqual(selection.selectedID, scale.id)
        XCTAssertEqual(selection.selectedForm, "lut-v2-scale")
        XCTAssertNil(selection.rival709ID)
        XCTAssertNil(selection.bestByForm["lut-v2-709"])
        XCTAssertEqual(PresetStudy.frozenShapes(selection, validation: validation).map(\.file), ["selected.json"])
    }

    func testNothingQualifiesFreezesNothing() {
        let validation = [row(rival, objective: 0.07, colour: 5, passed: false),
                          row(.lutV2Offsets, objective: 0.07, colour: 4, passed: false),
                          row(.lutV2ScaleICtCp, objective: 0.07, colour: 4, passed: false)]
        let selection = select(validation)
        XCTAssertNil(selection.selectedID)
        XCTAssertNil(selection.selectedForm)
        XCTAssertNil(selection.rival709ID)
        XCTAssertTrue(selection.bestByForm.isEmpty)
        XCTAssertFalse(selection.reason.isEmpty)
        XCTAssertTrue(PresetStudy.frozenShapes(selection, validation: validation).isEmpty)
    }

    func testTuneTwinMustPass() {
        let rivalRow = row(rival, objective: 0.0700, colour: 5.0)
        let offsets = row(.lutV2Offsets, objective: 0.0700, colour: 3.0)
        var tuneRows = tune([rivalRow, offsets])
        tuneRows[1].constraintsPassed = false
        tuneRows[1].rejectionReasons = ["shape objective not better than v9"]
        let selection = select([rivalRow, offsets], tune: tuneRows)
        XCTAssertEqual(selection.selectedID, rivalRow.id)
        XCTAssertNil(selection.bestByForm["lut-v2-offsets"])
        // A Validation row without any Tune twin does not qualify either.
        let orphan = select([rivalRow, offsets], tune: tune([rivalRow]))
        XCTAssertEqual(orphan.selectedID, rivalRow.id)
    }

    func testFormShortlistKeepsToneAndLevel() {
        let grid = PresetStudy.toneLevelGrid(anchor: PresetStudyShape(preset: .calibratedV6YouTube), table: rival)
        let shortlist = [grid[0], grid[27]].map { point -> PresetStudy.Row in
            var row = Fixture.row(id: point.id)
            row.shape = point.shape
            return row
        }
        let forms = PresetStudy.formShortlist(shortlist, form: .lutV2Offsets)
        XCTAssertEqual(forms.map(\.id), ["lut-v2-offsets_t025_l1000", "lut-v2-offsets_t035_l1025"])
        for (form, source) in zip(forms, shortlist) {
            var expected = source.shape!
            expected.trimTable = "lut-v2-offsets"
            XCTAssertEqual(form.shape, expected)
            XCTAssertEqual(form.shape.toneTrim, source.shape?.toneTrim)
            XCTAssertEqual(form.shape.outputLevel, source.shape?.outputLevel)
        }
        XCTAssertEqual(PresetStudy.formShortlist(shortlist, form: .lutV2ScaleICtCp).first?.id, "lut-v2-scale_t025_l1000")
    }

    func testCheckPlanForTwoCandidates() throws {
        let (anchorID, anchor) = try PresetStudy.anchorRow("calibrated-v6-youtube")
        var candidate = PresetStudyShape(preset: .calibratedV6YouTube)
        candidate.toneTrim = 0.95
        candidate.chromaTrim = 1
        candidate.trimTable = "lut-v2-offsets"
        var rivalShape = candidate
        rivalShape.trimTable = "lut-v2-709"
        let plan = PresetStudy.checkPlan(candidates: [("candidate", candidate), ("rival709", rivalShape)],
                                         anchorID: anchorID, anchor: anchor)
        let ids = plan.map(\.0)
        XCTAssertEqual(Set(ids).count, ids.count, "\(ids)")
        for label in ["candidate", "rival709"] {
            for suffix in ["", "-headroom-at-curve-maximum", "-player", "-skin-only", "-area-only", "-no-trim", "-tone-only",
                           "-chroma-only"] {
                XCTAssertTrue(ids.contains(label + suffix), label + suffix)
            }
        }
        for id in [anchorID, "\(anchorID)-player", "decode-at-reference-white", "v5-plain", "v5-youtube"] {
            XCTAssertEqual(ids.filter { $0 == id }.count, 1, id)
        }
        XCTAssertEqual(plan.first { $0.0 == "rival709" }?.2, rivalShape)
        XCTAssertEqual(plan.first { $0.0 == "candidate" }?.2, candidate)
        // One candidate: the single-candidate plan as before.
        let single = PresetStudy.checkPlan(candidates: [("candidate", candidate)], anchorID: anchorID, anchor: anchor).map(\.0)
        XCTAssertEqual(single, [anchorID, "decode-at-reference-white", "v5-plain", "v5-youtube", "candidate",
                                "candidate-headroom-at-curve-maximum", "\(anchorID)-player", "candidate-player",
                                "candidate-skin-only", "candidate-area-only", "candidate-no-trim", "candidate-tone-only",
                                "candidate-chroma-only"])
        XCTAssertEqual(PresetStudy.checkPlan(candidates: [], anchorID: anchorID, anchor: anchor).map(\.0),
                       [anchorID, "decode-at-reference-white", "v5-plain", "v5-youtube"])
    }

    func testOptionsParseRepeatedCandidateAndForms() throws {
        let options = try PresetStudy.parse(arguments: [
            "--candidate", "a.json", "--candidate", "b.json", "--colour-forms", "lut-v2-scale,lut-v2-offsets"
        ])
        XCTAssertEqual(options.candidatePaths, ["a.json", "b.json"])
        XCTAssertEqual(options.candidatePath, "a.json")
        XCTAssertEqual(options.colourForms, [.lutV2ScaleICtCp, .lutV2Offsets])
        let defaults = try PresetStudy.parse(arguments: [])
        XCTAssertEqual(defaults.colourForms, [])
        XCTAssertEqual(defaults.candidatePaths, [])
        XCTAssertNil(defaults.candidatePath)
        XCTAssertEqual(try PresetStudy.parse(arguments: ["--colour-forms", ""]).colourForms, [])
        XCTAssertEqual(try PresetStudy.parse(arguments: ["--candidate", "a.json"]).candidatePaths, ["a.json"])
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--candidate", "a", "--candidate", "b", "--candidate", "c"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--colour-forms", "lut-v2-scale,cube"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--colour-forms", "lut-v2-709"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--colour-forms", "lut-v2-scale,lut-v2-scale"]))
    }

    /// The v9 study's report (written before `selection` existed) still decodes.
    func testSearchReportWithoutSelectionDecodes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("results/youtube-lut-v1/search.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("\(url.path) is absent") }
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity",
                                                                        negativeInfinity: "-Infinity", nan: "NaN")
        let report = try decoder.decode(PresetStudy.SearchReport.self, from: Data(contentsOf: url))
        XCTAssertNil(report.selection)
        XCTAssertNotNil(report.selectedID)
    }
}
