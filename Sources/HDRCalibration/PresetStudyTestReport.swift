import CryptoKit
import Foundation
import HDRCore

/// One Test upload: its scored windows' absolute objectives averaged, for a candidate and for the beat preset.
public struct UploadRatio: Codable, Equatable, Sendable {
    public var upload: String
    public var windows: Int
    public var candidate: Double
    public var beat: Double
    /// candidate / beat (NaN when the beat's mean is not above 0).
    public var ratio: Double
}

/// One scored candidate of the one-shot Test (calibrated-v10-youtube): its own rows' ratios, family summary,
/// per-upload ratios and verdict.
public struct TestCandidateResult: Codable, Equatable, Sendable {
    /// "candidate" (the selected row) | "rival709" (rival (i)'s best, when it was not selected).
    public var label: String
    public var file: String
    public var sha256: String
    public var shape: PresetStudyShape
    /// CANDIDATE_BEATS_<beat> | CANDIDATE_DOES_NOT_BEAT_<beat>: pooled over all Test windows, below the anchor and
    /// the beat preset on both yardsticks (`beatsAll`).
    public var verdict: String
    /// Per window, `<label>-youtube` / anchor and / beat, absolute and shape.
    public var overAnchorByPair: [String: Double]
    public var shapeOverAnchorByPair: [String: Double]
    public var overBeatByPair: [String: Double]
    public var shapeOverBeatByPair: [String: Double]
    /// Per window, `<label>-youtube-player` / `<anchor>-player` (skin protection and area-aware highlights on; the
    /// rows the earlier reports' `playerDefaultsCandidateOverV5ByPair` compared).
    public var playerDefaultsOverAnchorByPair: [String: Double]
    /// `familySummary` of the ratios to the anchor.
    public var overAnchorByFamily: [String: [String: Double]]
    /// Every upload, absolute, the mean of its windows' objectives, against the beat preset.
    public var uploadRatios: [UploadRatio]
    /// The uploads whose ratio is above `PresetStudy.uploadReportRatio`: reported, not gated.
    public var uploadsAboveBeat: [UploadRatio]
}

extension PresetStudy {
    /// An upload whose candidate / beat ratio is above this is listed (`uploadsAboveBeat`), not gated.
    static let uploadReportRatio = 1.25
    /// `--candidate` labels, in order: the selected row, then rival (i)'s best (`check` and `test`).
    static let candidateLabels = ["candidate", "rival709"]
    static let testProgressFile = "test.progress.jsonl"

    /// The seal beside a Test manifest (`test-opened.json`). The single-candidate overload writes `candidateFile`
    /// only (no hash); the one-shot Test of calibrated-v10-youtube writes `candidates`, every file with its SHA-256.
    struct TestSeal: Codable {
        struct SealedFile: Codable, Equatable {
            var file: String
            var sha256: String
        }

        var openedAt: String
        var candidateFile: String?
        var candidates: [SealedFile]?
        var outputDirectory: String
        var note: String
    }

    /// The record of the one `--resume-sealed` run: beside the seal, written once.
    static func testResumeURL(manifestURL: URL) -> URL {
        manifestURL.deletingLastPathComponent().appendingPathComponent("test-resumed.json")
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The Test's rows: the baselines once (anchor, reference-white decode, v5-plain, v2-plain, the anchor's player,
    /// skin-only and area rows, v5-youtube unless it is the anchor, the beat and its area row), then per candidate
    /// `<label>-youtube`, `-youtube-player`, `-youtube-skin-only`, `-youtube-player-skin-weak` and `-youtube-area`.
    static func testPlan(
        candidates: [(label: String, shape: PresetStudyShape)], anchorID: String, anchor: PresetStudyShape,
        beatID: String, beat: PresetStudyShape
    ) -> [(String, CalibrationParameters, PresetStudyShape?)] {
        let pw = scoringPaperWhiteNits
        let v5 = PresetStudyShape(preset: .calibratedV5)
        var plan: [(String, CalibrationParameters, PresetStudyShape?)] = [
            (anchorID, anchor.parameters(paperWhiteNits: pw, decode: decode), anchor),
            ("decode-at-reference-white", declaredParameters(), nil),
            ("v5-plain", historicalParameters(.calibratedV5, revision: .sceneRelativeV4), nil),
            ("v2-plain", historicalParameters(.calibratedV2, revision: .legacyV2), nil),
            // Skin protection and area-aware highlights on: the player's defaults until 2026-11-11.
            ("\(anchorID)-player", anchor.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1, skinProtection: 1), anchor),
            ("\(anchorID)-skin-only", anchor.parameters(paperWhiteNits: pw, decode: decode, skinProtection: 1), anchor),
        ]
        if anchorID != "v5-youtube" {
            // Reported, not gated.
            plan.append(("v5-youtube", v5.parameters(paperWhiteNits: pw, decode: decode), v5))
        }
        plan.append((beatID, beat.parameters(paperWhiteNits: pw, decode: decode), beat))
        // The player's defaults since 2026-11-11: area-aware highlights on, skin protection off.
        plan.append(("\(anchorID)-area", anchor.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1), anchor))
        plan.append(("\(beatID)-area", beat.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1), beat))
        for (label, candidate) in candidates {
            let id = "\(label)-youtube"
            plan.append((id, candidate.parameters(paperWhiteNits: pw, decode: decode), candidate))
            plan.append(("\(id)-player", candidate.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1, skinProtection: 1), candidate))
            plan.append(("\(id)-skin-only", candidate.parameters(paperWhiteNits: pw, decode: decode, skinProtection: 1), candidate))
            // The player's "약하게" (weak) skin setting with area-aware highlights on.
            plan.append(("\(id)-player-skin-weak", candidate.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1, skinProtection: 0.5), candidate))
            plan.append(("\(id)-area", candidate.parameters(paperWhiteNits: pw, decode: decode, areaAwareness: 1), candidate))
        }
        return plan
    }

    /// Per upload (windows grouped by `videoByPairID`; a window it does not name is its own upload), over the
    /// windows both rows scored: the mean absolute objective of each and candidate / beat. Sorted by upload.
    static func uploadRatios(candidate: Row, beat: Row, videoByPairID: [String: String]) -> [UploadRatio] {
        let windows = candidate.pairObjectives.keys.filter { beat.pairObjectives[$0] != nil }
        return Dictionary(grouping: windows) { videoByPairID[$0] ?? $0 }.map { upload, ids in
            let count = Double(ids.count)
            let c = ids.reduce(0) { $0 + candidate.pairObjectives[$1]! } / count
            let b = ids.reduce(0) { $0 + beat.pairObjectives[$1]! } / count
            return UploadRatio(upload: upload, windows: ids.count, candidate: c, beat: b, ratio: b > 0 ? c / b : .nan)
        }.sorted { $0.upload < $1.upload }
    }

    /// Row a / row b per window (absolute or shape), over the windows both scored with b above 0.
    static func pairRatios(_ rows: [Row], _ a: String, _ b: String, shape: Bool = false) -> [String: Double] {
        guard let x = rows.first(where: { $0.id == a }), let y = rows.first(where: { $0.id == b }) else { return [:] }
        let numerator = shape ? x.shapePairObjectives : x.pairObjectives
        let denominator = shape ? y.shapePairObjectives : y.pairObjectives
        return numerator.reduce(into: [:]) { result, item in
            if let base = denominator[item.key], base > 0 { result[item.key] = item.value / base }
        }
    }

    /// One candidate's result from the Test rows: the verdict on its `<label>-youtube` row against the anchor and
    /// the beat (pooled, both yardsticks; "INCOMPLETE" if a row is missing), its ratios, family summary and uploads.
    static func candidateResult(
        label: String, file: URL, sha256: String, shape: PresetStudyShape, rows: [Row],
        anchorID: String, beatID: String, anchorName: String, beatName: String,
        familyByPairID: [String: String], videoByPairID: [String: String]
    ) -> TestCandidateResult {
        let id = "\(label)-youtube"
        func row(_ id: String) -> Row? { rows.first { $0.id == id } }
        var verdict = "INCOMPLETE"
        var uploads: [UploadRatio] = []
        if let c = row(id), let a = row(anchorID), let b = row(beatID) {
            verdict = Self.verdict(anchor: anchorName, beat: beatName, wins: beatsAll(c, [a, b]))
            uploads = uploadRatios(candidate: c, beat: b, videoByPairID: videoByPairID)
        }
        let overAnchor = pairRatios(rows, id, anchorID)
        let shapeOverAnchor = pairRatios(rows, id, anchorID, shape: true)
        return TestCandidateResult(
            label: label, file: file.path, sha256: sha256, shape: shape, verdict: verdict,
            overAnchorByPair: overAnchor, shapeOverAnchorByPair: shapeOverAnchor,
            overBeatByPair: pairRatios(rows, id, beatID), shapeOverBeatByPair: pairRatios(rows, id, beatID, shape: true),
            playerDefaultsOverAnchorByPair: pairRatios(rows, "\(id)-player", "\(anchorID)-player"),
            overAnchorByFamily: familySummary(absolute: overAnchor, shape: shapeOverAnchor, familyByPairID: familyByPairID),
            uploadRatios: uploads,
            uploadsAboveBeat: uploads.filter { $0.ratio > uploadReportRatio }
        )
    }

    /// The v10 criterion: the beat criterion, judged per candidate, with the per-upload list reported.
    static func testCriterion(anchor: String, beat: String) -> String {
        successCriterion(anchor: anchor, beat: beat) + " Each scored candidate is judged by this criterion on its own. " +
            "Reported, not gated: every Test upload whose absolute objective (its scored windows averaged) is above " +
            "\(uploadReportRatio) times \(beat)'s on that upload, and the colour part of ΔE ITP."
    }

    // MARK: - Seal and resume

    /// Writes the seal naming every candidate file and its SHA-256; fails if one exists (leaving it), or if a file
    /// cannot be read.
    static func sealTest(manifestURL: URL, output: URL, candidates: [URL]) throws {
        let sealed: [(url: URL, sha256: String)] = try candidates.map { url in
            let data = try Data(contentsOf: url)
            return (url: url, sha256: sha256(data))
        }
        try sealTest(manifestURL: manifestURL, output: output, sealed: sealed)
    }

    /// The seal for files already hashed (the bytes `test` decoded).
    static func sealTest(manifestURL: URL, output: URL, sealed: [(url: URL, sha256: String)]) throws {
        try writeSeal(TestSeal(
            openedAt: ISO8601DateFormatter().string(from: Date()), candidateFile: nil,
            candidates: sealed.map { .init(file: $0.url.path, sha256: $0.sha256) }, outputDirectory: output.path,
            note: "The Test split of the manifest in this directory has been read for these candidates. preset-study " +
                "refuses to read it again; only --resume-sealed, with the owner's explicit approval, continues this run once."
        ), manifestURL: manifestURL)
    }

    static func writeSeal(_ seal: TestSeal, manifestURL: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(seal).write(to: testSealURL(manifestURL: manifestURL), options: .withoutOverwriting)
    }

    /// The progress header's key for the sorted IDs of the Test windows excluded on a transient frame-read failure.
    static let testFrameReadExcludedKey = "testFrameReadExcluded"

    /// `test.progress.jsonl`'s header: the manifest, the anchor and beat, each candidate file's SHA-256 by label,
    /// the sorted prepared Test pair IDs, the v2 table record and the preparation; and, when any, the sorted IDs of
    /// the windows excluded because a transient frame read failed after retries (absent when none, so a header
    /// without such exclusions is the one written before 2026-11-18).
    static func testProgressHeader(
        manifestSHA256: String, anchor: String, beat: String, candidateSHA256: [String: String], testPairIDs: [String],
        frameReadExcludedPairIDs: [String] = []
    ) -> PresetStudyProgress.Header {
        var header = checkProgressHeader(manifestSHA256: manifestSHA256, anchor: anchor, candidateSHA256: candidateSHA256)
        header.phase = "test"
        header.fingerprint["beat"] = beat
        header.fingerprint["testPairs"] = testPairIDs.sorted().joined(separator: ",")
        if !frameReadExcludedPairIDs.isEmpty {
            header.fingerprint[testFrameReadExcludedKey] = frameReadExcludedPairIDs.sorted().joined(separator: ",")
        }
        return header
    }

    /// The header line of an existing progress file.
    static func recordedProgressHeader(url: URL) throws -> PresetStudyProgress.Header {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CalibrationError.incompleteEvaluation("no Test progress file \(url.path); nothing to resume")
        }
        let data = try Data(contentsOf: url)
        guard let first = data.split(separator: 0x0A, omittingEmptySubsequences: false).first,
              let header = try? PresetStudyProgress.decoder().decode(PresetStudyProgress.Header.self, from: Data(first)) else {
            throw CalibrationError.incompleteEvaluation("progress file \(url.path) has no readable header; refusing to resume it")
        }
        return header
    }

    /// `--resume-sealed`'s guard, in place of `requireUnopenedTest`: the seal exists, was written for `output`, and
    /// names exactly these files in this order with their current SHA-256s; `test.json` is absent; the Test was not
    /// resumed before; the progress file exists and its header names this manifest and these files. (The anchor,
    /// beat and preparation are compared by `test`, and the prepared pair IDs after it prepares Test.)
    static func requireResumableSeal(manifestURL: URL, output: URL, candidates: [URL]) throws {
        func refuse(_ reason: String) -> Error {
            CalibrationError.incompleteEvaluation("--resume-sealed refused: \(reason)")
        }
        let sealURL = testSealURL(manifestURL: manifestURL)
        guard FileManager.default.fileExists(atPath: sealURL.path) else {
            throw refuse("Test of \(manifestURL.path) was not opened (no \(sealURL.path)); nothing to resume")
        }
        let reportURL = output.appendingPathComponent("test.json")
        guard !FileManager.default.fileExists(atPath: reportURL.path) else {
            throw refuse("the Test report \(reportURL.path) exists; the run finished")
        }
        let resumeURL = testResumeURL(manifestURL: manifestURL)
        guard !FileManager.default.fileExists(atPath: resumeURL.path) else {
            throw refuse("the Test was resumed before (\(resumeURL.path)); a second resume is not allowed")
        }
        let seal = try JSONDecoder().decode(TestSeal.self, from: Data(contentsOf: sealURL))
        guard let sealed = seal.candidates else {
            throw refuse("the seal \(sealURL.path) names no candidate SHA-256 (written before the one-shot Test)")
        }
        guard seal.outputDirectory == output.path else {
            throw refuse("the seal was written for output directory \(seal.outputDirectory), not \(output.path)")
        }
        guard sealed.map(\.file) == candidates.map(\.path) else {
            throw refuse("the seal names \(sealed.map(\.file)), not \(candidates.map(\.path)) (same files, same order)")
        }
        let current = try candidates.map { sha256(try Data(contentsOf: $0)) }
        for (entry, sha) in zip(sealed, current) where entry.sha256 != sha {
            throw refuse("\(entry.file) changed since the seal (SHA-256 \(sha), sealed \(entry.sha256))")
        }
        let header = try recordedProgressHeader(url: output.appendingPathComponent(testProgressFile))
        let labels = Array(candidateLabels.prefix(candidates.count))
        let manifestSHA256 = try ReproducibilityV2.sha256(url: manifestURL)
        var differing: [String] = []
        if header.phase != "test" { differing.append("phase") }
        if header.manifestSHA256 != manifestSHA256 { differing.append("manifestSHA256") }
        if header.fingerprint["candidates"] != labels.sorted().joined(separator: ",") { differing.append("fingerprint.candidates") }
        for (label, sha) in zip(labels, current) where header.fingerprint["candidate.\(label)"] != sha {
            differing.append("fingerprint.candidate.\(label)")
        }
        guard differing.isEmpty else {
            throw refuse("the progress header differs in \(differing.joined(separator: ", "))")
        }
    }

    /// Writes `test-resumed.json` beside the seal; fails if it exists (a second resume).
    static func recordResume(manifestURL: URL, rowsAlreadyScored: [String]) throws {
        struct Record: Encodable { let resumedAt: String; let rowsAlreadyScored: [String] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Record(resumedAt: ISO8601DateFormatter().string(from: Date()), rowsAlreadyScored: rowsAlreadyScored))
            .write(to: testResumeURL(manifestURL: manifestURL), options: .withoutOverwriting)
    }
}
