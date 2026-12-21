import Foundation
import HDRCore

extension PresetStudy {
    /// calibrated-v10-youtube's selection across colour forms
    /// (docs/superpowers/specs/2026-11-16-calibrated-v10-youtube-design.md, "Selection rule on Validation").
    ///
    /// 1. A (grid point, form) row qualifies when its Validation row and its Tune twin (same ID) pass every gate (the
    ///    Validation gates include beating `--beat` on both yardsticks). Per form, the qualifying row with the lowest
    ///    Validation absolute objective is that form's best.
    /// 2. Start from rival (i)'s best.
    /// 3. Form (iii)'s best replaces it only if its Validation colour yardstick is at least 8% lower and its Validation
    ///    absolute objective at most 0.0015 higher; if not, the same test is applied to form (ii).
    /// 4. With no qualifying rival (i) row, the lowest Validation absolute objective among the other forms' bests wins;
    ///    with no qualifying row at all, nothing is selected and the study stops.
    /// 5. Frozen before Test: the selected row (`selected.json`), and rival (i)'s best (`rival-709.json`) when the
    ///    selected row is not rival (i)'s.
    public struct FormSelection: Codable, Equatable, Sendable {
        /// Study name -> the form's best qualifying row ID.
        public var bestByForm: [String: String]
        public var selectedID: String?
        public var selectedForm: String?
        /// Rival (i)'s best row, set only when the selected row is not rival (i)'s.
        public var rival709ID: String?
        public var reason: String

        public init(bestByForm: [String: String], selectedID: String?, selectedForm: String?, rival709ID: String?, reason: String) {
            self.bestByForm = bestByForm
            self.selectedID = selectedID
            self.selectedForm = selectedForm
            self.rival709ID = rival709ID
            self.reason = reason
        }
    }

    /// The grid search qualified no row of any form: `search.json` (with the selection and its reason) is written,
    /// no shape is, and the CLI exits 3 ("no v10 candidate").
    public struct NoCandidate: Error, CustomStringConvertible {
        public static let exitCode: Int32 = 3
        public var reason: String
        public var description: String { "no v10 candidate: \(reason)" }
    }

    /// A challenger's Validation colour yardstick must be at least this fraction below rival (i)'s.
    static let colourMargin = 0.08
    /// ... and its Validation absolute objective at most this much above rival (i)'s.
    static let objectiveMargin = 0.0015
    /// The challengers in the order the rule tests them: form (iii), then rival (ii).
    static let challengerOrder: [HDRYouTubeTrimTable] = [.lutV2Offsets, .lutV2ScaleICtCp]
    static let selectedShapeFile = "selected.json"
    static let rivalShapeFile = "rival-709.json"

    /// The table a row's shape reads, by study name (nil = the 13x3 grid).
    static func formName(_ row: Row) -> String { row.shape?.trimTable ?? HDRYouTubeTrimTable.grid.studyName }

    /// Rows qualify when their Tune twin (same ID) and the Validation row both pass every gate.
    static func selectAcrossForms(
        tune: [Row], validation: [Row], rival: HDRYouTubeTrimTable, challengers: [HDRYouTubeTrimTable]
    ) -> FormSelection {
        let passingTune = Set(tune.filter { $0.constraintsPassed == true }.map(\.id))
        let qualifying = validation.filter { $0.constraintsPassed == true && passingTune.contains($0.id) }
        var best: [String: Row] = [:]
        for form in [rival] + challengers {
            best[form.studyName] = qualifying.filter { formName($0) == form.studyName }.min {
                ($0.metrics.objective, $0.id) < ($1.metrics.objective, $1.id)
            }
        }
        let bestByForm = best.mapValues(\.id)
        func describe(_ row: Row) -> String {
            String(format: "%@ (%@: Validation absolute %.5f, colour %@)", row.id, formName(row), row.metrics.objective,
                   row.metrics.colourDeltaEITP.map { String(format: "%.4f", $0) } ?? "n/a")
        }
        guard let rivalBest = best[rival.studyName] else {
            let others = challengers.compactMap { best[$0.studyName] }
            guard let winner = others.min(by: { ($0.metrics.objective, $0.id) < ($1.metrics.objective, $1.id) }) else {
                return FormSelection(
                    bestByForm: bestByForm, selectedID: nil, selectedForm: nil, rival709ID: nil,
                    reason: "no row of any form (\(([rival] + challengers).map(\.studyName).joined(separator: ", "))) passes " +
                        "every gate on both Tune and Validation; the study stops before Test")
            }
            return FormSelection(
                bestByForm: bestByForm, selectedID: winner.id, selectedForm: formName(winner), rival709ID: nil,
                reason: "no \(rival.studyName) row passes every gate on Tune and Validation; lowest Validation absolute " +
                    "objective among the other forms' best rows: \(describe(winner)); only it is frozen")
        }
        var notes: [String] = []
        for form in challengers {
            guard let challenger = best[form.studyName] else {
                notes.append("\(form.studyName): no qualifying row")
                continue
            }
            guard let colour = challenger.metrics.colourDeltaEITP, let rivalColour = rivalBest.metrics.colourDeltaEITP,
                  rivalColour > 0 else {
                notes.append("\(describe(challenger)): no colour yardstick to compare")
                continue
            }
            let colourGain = (rivalColour - colour) / rivalColour
            let cost = challenger.metrics.objective - rivalBest.metrics.objective
            let comparison = String(format: "colour %+.1f%% (needs <= -%.0f%%), objective %+.5f (needs <= +%.4f)",
                                    -colourGain * 100, colourMargin * 100, cost, objectiveMargin)
            if colourGain >= colourMargin - 1e-12, cost <= objectiveMargin + 1e-12 {
                return FormSelection(
                    bestByForm: bestByForm, selectedID: challenger.id, selectedForm: form.studyName,
                    rival709ID: rivalBest.id,
                    reason: "selected \(describe(challenger)) over rival \(describe(rivalBest)): \(comparison)" +
                        (notes.isEmpty ? "" : "; before it: " + notes.joined(separator: "; ")) +
                        "; frozen: \(challenger.id) and the rival's \(rivalBest.id)")
            }
            notes.append("\(describe(challenger)): \(comparison)")
        }
        return FormSelection(
            bestByForm: bestByForm, selectedID: rivalBest.id, selectedForm: rival.studyName, rival709ID: nil,
            reason: "rival \(describe(rivalBest)) kept" +
                (notes.isEmpty ? "" : ": " + notes.joined(separator: "; ")) + "; only it is frozen")
    }

    /// The shapes frozen before Test: `selected.json`, plus `rival-709.json` when `rival709ID` is set; none when
    /// nothing was selected.
    static func frozenShapes(_ selection: FormSelection, validation: [Row]) -> [(file: String, shape: PresetStudyShape)] {
        func shape(_ id: String?) -> PresetStudyShape? {
            id.flatMap { id in validation.first { $0.id == id }?.shape }
        }
        guard let selected = shape(selection.selectedID) else { return [] }
        var shapes = [(file: selectedShapeFile, shape: selected)]
        if let rival = shape(selection.rival709ID) { shapes.append((rivalShapeFile, rival)) }
        return shapes
    }

    /// The shortlist's grid points under another form: the same tone and level, `trimTable` = the form's study name,
    /// and the ID's table prefix replaced by it (`lut-v2-709_t095_l1150` -> `lut-v2-offsets_t095_l1150`).
    static func formShortlist(_ shortlist: [Row], form: HDRYouTubeTrimTable) -> [(id: String, shape: PresetStudyShape)] {
        shortlist.compactMap { row in
            guard var shape = row.shape else { return nil }
            let prefix = formName(row) + "_"
            let point: Substring
            if row.id.hasPrefix(prefix) {
                point = row.id.dropFirst(prefix.count)
            } else if let underscore = row.id.firstIndex(of: "_") {
                point = row.id[row.id.index(after: underscore)...]
            } else {
                point = Substring(row.id)
            }
            shape.trimTable = form == .grid ? nil : form.studyName
            return ("\(form.studyName)_\(point)", shape)
        }
    }

    /// `check`'s rows: the anchor's, then each candidate's under its label ("candidate", "rival709"): the preset
    /// settings, headroom at the curve maximum, the player's defaults, skin only, area only, and with a trim what
    /// each trim contributes. The anchor's player row comes once, after the first candidate's headroom row (the
    /// single-candidate plan's order).
    static func checkPlan(
        candidates: [(label: String, shape: PresetStudyShape)], anchorID: String, anchor: PresetStudyShape
    ) -> [(String, CalibrationParameters, PresetStudyShape?)] {
        let pw = scoringPaperWhiteNits
        let v5 = PresetStudyShape(preset: .calibratedV5)
        var plan: [(String, CalibrationParameters, PresetStudyShape?)] = [
            (anchorID, anchor.parameters(paperWhiteNits: pw, decode: decode), anchor),
            ("decode-at-reference-white", declaredParameters(), nil),
            ("v5-plain", historicalParameters(.calibratedV5, revision: .sceneRelativeV4), nil)
        ]
        if anchorID != "v5-youtube" {
            plan.append(("v5-youtube", v5.parameters(paperWhiteNits: pw, decode: decode), v5))
        }
        for (index, (label, candidate)) in candidates.enumerated() {
            plan.append((label, candidate.parameters(paperWhiteNits: pw, decode: decode), candidate))
            var tight = candidate
            tight.masteringHeadroom = candidate.curveMaximum
            plan.append(("\(label)-headroom-at-curve-maximum", tight.parameters(paperWhiteNits: pw, decode: decode), tight))
            if index == 0 {
                plan.append(("\(anchorID)-player", anchor.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1, skinProtection: 1), anchor))
            }
            plan.append(("\(label)-player", candidate.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1, skinProtection: 1), candidate))
            plan.append(("\(label)-skin-only", candidate.parameters(paperWhiteNits: pw, decode: decode, skinProtection: 1), candidate))
            plan.append(("\(label)-area-only", candidate.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1), candidate))
            if candidate.hasTrim {
                // What each trim contributes.
                var noTrim = candidate, toneOnly = candidate, chromaOnly = candidate
                noTrim.toneTrim = nil
                noTrim.chromaTrim = nil
                toneOnly.chromaTrim = nil
                chromaOnly.toneTrim = nil
                plan.append(("\(label)-no-trim", noTrim.parameters(paperWhiteNits: pw, decode: decode), noTrim))
                plan.append(("\(label)-tone-only", toneOnly.parameters(paperWhiteNits: pw, decode: decode), toneOnly))
                plan.append(("\(label)-chroma-only", chromaOnly.parameters(paperWhiteNits: pw, decode: decode), chromaOnly))
            }
        }
        return plan
    }
}
