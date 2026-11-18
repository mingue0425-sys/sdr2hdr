import CryptoKit
import Metal
import XCTest
import HDRCore
@testable import HDRCalibration

/// calibrated-v10-youtube's one-shot Test: one or two frozen candidates scored in one run (Test prepared once, sealed
/// once with every file's SHA-256), a verdict per candidate on the pooled yardsticks, and the uploads above 1.25 × v9
/// reported, not gated. `--resume-sealed` (opt-in, owner's approval at run time) continues a sealed run.
final class PresetStudyTwoCandidateTests: XCTestCase {
    private typealias Fixture = PresetStudyDarkGateTests
    private var directory: URL!
    private var data: URL { directory.appendingPathComponent("data") }
    private var output: URL { directory.appendingPathComponent("out") }
    private var manifest: URL { data.appendingPathComponent("manifest.json") }
    private var candidateA: URL { output.appendingPathComponent("selected.json") }
    private var candidateB: URL { output.appendingPathComponent("rival-709.json") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("preset-study-two-\(UUID().uuidString)")
        for folder in [data, output] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("""
        {"version": 1, "pairs": [
          {"id": "u1_w20", "video": "u1", "split": "test", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"}
        ]}
        """.utf8).write(to: manifest)
        var selected = try PresetStudy.anchorRow("calibrated-v9-youtube").shape
        selected.trimTable = "lut-v2-offsets"
        var rival = selected
        rival.trimTable = "lut-v2-709"
        try PresetStudy.write(selected, to: candidateA)
        try PresetStudy.write(rival, to: candidateB)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// The seal of a two-candidate run and the progress header it wrote after preparing Test.
    private func sealAndStartProgress() throws {
        try PresetStudy.sealTest(manifestURL: manifest, output: output, candidates: [candidateA, candidateB])
        _ = try PresetStudyProgress(
            url: output.appendingPathComponent(PresetStudy.testProgressFile),
            header: PresetStudy.testProgressHeader(
                manifestSHA256: try sha256(manifest), anchor: "calibrated-v6-youtube", beat: "calibrated-v9-youtube",
                candidateSHA256: ["candidate": try sha256(candidateA), "rival709": try sha256(candidateB)],
                testPairIDs: ["u1_w20"]),
            resume: false)
    }

    // MARK: - Plan

    func testTestPlanScoresBothCandidatesOnce() throws {
        let (anchorID, anchor) = try PresetStudy.anchorRow("calibrated-v6-youtube")
        let (beatID, beat) = try PresetStudy.anchorRow("calibrated-v9-youtube")
        var rival = beat
        rival.trimTable = "lut-v2-709"
        let plan = PresetStudy.testPlan(candidates: [("candidate", beat), ("rival709", rival)], anchorID: anchorID,
                                        anchor: anchor, beatID: beatID, beat: beat)
        let ids = plan.map(\.0)
        XCTAssertEqual(Set(ids).count, ids.count, "IDs are unique: \(ids)")
        XCTAssertEqual(ids.filter { $0 == anchorID }.count, 1)
        XCTAssertEqual(ids.filter { $0 == beatID }.count, 1)
        let suffixes = ["-youtube", "-youtube-player", "-youtube-skin-only", "-youtube-player-skin-weak", "-youtube-area"]
        let candidateRows = ids.filter { $0.hasPrefix("candidate-") || $0.hasPrefix("rival709-") }
        XCTAssertEqual(candidateRows.count, 10)
        XCTAssertEqual(Set(candidateRows), Set(["candidate", "rival709"].flatMap { label in suffixes.map { label + $0 } }))
        for (id, parameters, shape) in plan where id.hasPrefix("rival709-") {
            XCTAssertEqual(shape?.trimTable, "lut-v2-709", id)
            XCTAssertEqual(parameters.youtubeTrimTable, "lut-v2-709", id)
        }
        // The anchor's and beat's own player-settings rows, once each.
        for id in ["\(anchorID)-player", "\(anchorID)-skin-only", "\(anchorID)-area", "\(beatID)-area"] {
            XCTAssertEqual(ids.filter { $0 == id }.count, 1, id)
        }
        // One candidate: the same baselines and five rows.
        let single = PresetStudy.testPlan(candidates: [("candidate", beat)], anchorID: anchorID, anchor: anchor,
                                          beatID: beatID, beat: beat).map(\.0)
        XCTAssertEqual(single.count, ids.count - 5)
    }

    // MARK: - Seal

    func testSealNamesEveryCandidateWithItsHash() throws {
        try PresetStudy.sealTest(manifestURL: manifest, output: output, candidates: [candidateA, candidateB])
        let seal = try JSONDecoder().decode(PresetStudy.TestSeal.self,
                                            from: Data(contentsOf: PresetStudy.testSealURL(manifestURL: manifest)))
        XCTAssertEqual(seal.candidates, [.init(file: candidateA.path, sha256: try sha256(candidateA)),
                                         .init(file: candidateB.path, sha256: try sha256(candidateB))])
        XCTAssertEqual(seal.outputDirectory, output.path)
        XCTAssertNil(seal.candidateFile)
        // A file that cannot be hashed is not sealed for.
        let other = directory.appendingPathComponent("data2/manifest.json")
        XCTAssertThrowsError(try PresetStudy.sealTest(manifestURL: other, output: output,
                                                      candidates: [candidateA, output.appendingPathComponent("missing.json")]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: PresetStudy.testSealURL(manifestURL: other).path))
    }

    func testSecondRunIsRefusedEvenWithOtherCandidates() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        try PresetStudy.sealTest(manifestURL: manifest, output: output, candidates: [candidateA, candidateB])
        let sealText = try Data(contentsOf: PresetStudy.testSealURL(manifestURL: manifest))
        let other = output.appendingPathComponent("other.json")
        try PresetStudy.write(try PresetStudy.anchorRow("calibrated-v7-youtube").shape, to: other)
        let elsewhere = directory.appendingPathComponent("out2")
        for (candidates, folder) in [([other], output), ([other, candidateA], elsewhere), ([candidateB], elsewhere)] {
            do {
                try await PresetStudy.test(manifestURL: manifest, output: folder, device: device, candidateURLs: candidates,
                                           anchor: "calibrated-v6-youtube", beat: "calibrated-v9-youtube")
                XCTFail("expected a refusal")
            } catch {
                XCTAssertTrue("\(error)".contains("already evaluated"), "\(error)")
            }
        }
        XCTAssertThrowsError(try PresetStudy.sealTest(manifestURL: manifest, output: elsewhere, candidates: [other]))
        XCTAssertEqual(try Data(contentsOf: PresetStudy.testSealURL(manifestURL: manifest)), sealText)
        // A progress file left by an opened Test also refuses a fresh run.
        let fresh = directory.appendingPathComponent("data3/manifest.json")
        try FileManager.default.createDirectory(at: fresh.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: output.appendingPathComponent(PresetStudy.testProgressFile))
        XCTAssertThrowsError(try PresetStudy.requireUnopenedTest(manifestURL: fresh, output: output))
    }

    // MARK: - --resume-sealed

    func testResumeSealedRefusesAChangedCandidateFile() throws {
        try sealAndStartProgress()
        XCTAssertNoThrow(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                              candidates: [candidateA, candidateB]))
        // Other files, another order, or one of the two are not the sealed set.
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                                  candidates: [candidateB, candidateA]))
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output, candidates: [candidateA]))
        var bytes = try Data(contentsOf: candidateB)
        bytes[bytes.count - 2] = bytes[bytes.count - 2] == 0x20 ? 0x0A : 0x20
        try bytes.write(to: candidateB)
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                                  candidates: [candidateA, candidateB])) { error in
            XCTAssertTrue("\(error)".contains("SHA-256"), "\(error)")
        }
    }

    func testResumeSealedRefusesWhenTheReportExists() throws {
        try sealAndStartProgress()
        try Data("{}".utf8).write(to: output.appendingPathComponent("test.json"))
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                                  candidates: [candidateA, candidateB])) { error in
            XCTAssertTrue("\(error)".contains("test.json"), "\(error)")
        }
        // Without a seal there is nothing to resume.
        let unopened = directory.appendingPathComponent("data2/manifest.json")
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: unopened, output: output,
                                                                  candidates: [candidateA, candidateB]))
    }

    func testResumeSealedRefusesASecondResume() throws {
        try sealAndStartProgress()
        XCTAssertNoThrow(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                              candidates: [candidateA, candidateB]))
        try PresetStudy.recordResume(manifestURL: manifest, rowsAlreadyScored: ["v6-youtube"])
        let record = try JSONSerialization.jsonObject(
            with: Data(contentsOf: PresetStudy.testResumeURL(manifestURL: manifest))) as? [String: Any]
        XCTAssertEqual(Set(record?.keys.map { $0 } ?? []), ["resumedAt", "rowsAlreadyScored"])
        XCTAssertEqual(record?["rowsAlreadyScored"] as? [String], ["v6-youtube"])
        XCTAssertThrowsError(try PresetStudy.requireResumableSeal(manifestURL: manifest, output: output,
                                                                  candidates: [candidateA, candidateB])) { error in
            XCTAssertTrue("\(error)".contains("resumed"), "\(error)")
        }
        XCTAssertThrowsError(try PresetStudy.recordResume(manifestURL: manifest, rowsAlreadyScored: []))
    }

    func testResumeSealedIsOptInAndTestOnly() throws {
        XCTAssertFalse(try PresetStudy.parse(arguments: []).resumeSealed)
        XCTAssertTrue(try PresetStudy.parse(arguments: ["--resume-sealed"]).resumeSealed)
        let two = try PresetStudy.parse(arguments: ["--phase", "test", "--candidate", "a.json", "--candidate", "b.json"])
        XCTAssertEqual(two.candidatePaths, ["a.json", "b.json"])
    }

    // MARK: - Verdicts and uploads

    private func row(_ id: String, objective: Double, shape: Double, windows: [String: Double]? = nil) -> PresetStudy.Row {
        var row = Fixture.row(id: id, objective: objective, shapeObjective: shape)
        if let windows {
            row.pairObjectives = windows
            row.shapePairObjectives = windows
        } else {
            // The fixture's windows carry the absolute objective on both yardsticks.
            row.shapePairObjectives = row.shapePairObjectives.mapValues { _ in shape }
        }
        return row
    }

    private func result(_ label: String, rows: [PresetStudy.Row], videoByPairID: [String: String] = [:]) throws -> TestCandidateResult {
        PresetStudy.candidateResult(
            label: label, file: candidateA, sha256: "abc", shape: try PresetStudy.anchorRow("calibrated-v9-youtube").shape,
            rows: rows, anchorID: "v6-youtube", beatID: "v9-youtube", anchorName: "calibrated-v6-youtube",
            beatName: "calibrated-v9-youtube", familyByPairID: [:], videoByPairID: videoByPairID)
    }

    func testVerdictPerCandidate() throws {
        let rows = [row("v6-youtube", objective: 0.12, shape: 0.12), row("v9-youtube", objective: 0.10, shape: 0.10),
                    row("candidate-youtube", objective: 0.09, shape: 0.09),
                    row("rival709-youtube", objective: 0.09, shape: 0.11)]
        let candidate = try result("candidate", rows: rows)
        let rival = try result("rival709", rows: rows)
        XCTAssertEqual(candidate.verdict, "CANDIDATE_BEATS_V9")
        XCTAssertEqual(rival.verdict, "CANDIDATE_DOES_NOT_BEAT_V9")
        XCTAssertEqual(candidate.label, "candidate")
        XCTAssertEqual(rival.label, "rival709")
        XCTAssertEqual(candidate.overAnchorByPair["w0"] ?? -1, 0.75, accuracy: 1e-12)
        XCTAssertEqual(rival.shapeOverAnchorByPair["w0"] ?? -1, 0.11 / 0.12, accuracy: 1e-12)
        XCTAssertEqual(rival.shapeOverBeatByPair["w0"] ?? -1, 1.1, accuracy: 1e-12)
        XCTAssertEqual(candidate.overAnchorByFamily["all"]?["windows"], 10)
    }

    func testUploadAtOnePointThreeIsListedNotGated() throws {
        let video = ["a_w20": "a", "a_w40": "a", "b_w20": "b", "b_w40": "b"]
        let rows = [
            row("v6-youtube", objective: 0.12, shape: 0.12, windows: ["a_w20": 0.12, "a_w40": 0.12, "b_w20": 0.12, "b_w40": 0.12]),
            row("v9-youtube", objective: 0.10, shape: 0.10, windows: ["a_w20": 0.10, "a_w40": 0.10, "b_w20": 0.10, "b_w40": 0.10]),
            // Pooled below both; upload a at 1.3 × v9.
            row("candidate-youtube", objective: 0.09, shape: 0.09, windows: ["a_w20": 0.13, "a_w40": 0.13, "b_w20": 0.05, "b_w40": 0.05])
        ]
        let candidate = try result("candidate", rows: rows, videoByPairID: video)
        XCTAssertEqual(candidate.verdict, "CANDIDATE_BEATS_V9")
        XCTAssertEqual(candidate.uploadRatios.map(\.upload), ["a", "b"])
        XCTAssertEqual(candidate.uploadsAboveBeat.map(\.upload), ["a"])
        XCTAssertEqual(candidate.uploadsAboveBeat.first?.ratio ?? -1, 1.3, accuracy: 1e-9)
        XCTAssertEqual(PresetStudy.uploadReportRatio, 1.25)
    }

    func testUploadPoolingIsMeanOfWindows() {
        let candidate = row("candidate-youtube", objective: 0.15, shape: 0.15, windows: ["u_w20": 0.10, "u_w40": 0.20])
        let beat = row("v9-youtube", objective: 0.10, shape: 0.10, windows: ["u_w20": 0.10, "u_w40": 0.10])
        let ratios = PresetStudy.uploadRatios(candidate: candidate, beat: beat, videoByPairID: ["u_w20": "u", "u_w40": "u"])
        XCTAssertEqual(ratios.count, 1)
        XCTAssertEqual(ratios.first?.upload, "u")
        XCTAssertEqual(ratios.first?.windows, 2)
        XCTAssertEqual(ratios.first?.candidate ?? -1, 0.15, accuracy: 1e-12)
        XCTAssertEqual(ratios.first?.beat ?? -1, 0.10, accuracy: 1e-12)
        XCTAssertEqual(ratios.first?.ratio ?? -1, 1.5, accuracy: 1e-12)
    }

    func testOldTestReportDecodes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let url = root.appendingPathComponent("results/youtube-lut-v1/test.json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("\(url.path) is absent") }
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity",
                                                                        negativeInfinity: "-Infinity", nan: "NaN")
        let report = try decoder.decode(PresetStudy.TestReport.self, from: Data(contentsOf: url))
        XCTAssertNil(report.candidates)
        XCTAssertNil(report.decodeExcludedPairs)
        XCTAssertEqual(report.verdict, "CANDIDATE_BEATS_V8")
    }

    // MARK: - Decode exclusions (Task 19a, owner 2026-11-18)

    private static let alignmentReason =
        "alignmentFailed(\"t_w40: aligner=PAIR_NEEDS_ALIGNMENT, policy=REJECT, median confidence 0.94\")"

    /// A pair whose decode still fails when retried on its own is excluded and classified by the error's case;
    /// alignment and other failures are excluded too but not classified as decode failures.
    func testPreparationClassifiesDecodeFailuresByErrorCase() async throws {
        struct Other: Error {}
        func record(_ id: String) -> PairRecord {
            PairRecord(id: id, sdr: "s", hdr: "h", license: "l", source: "s", expectedRelation: .sameSource, notes: nil, split: .frozen)
        }
        var excluded: [String: String] = [:]
        var decodeFailed: Set<String> = []
        var calls: [[String]] = []
        let prepared: [String] = try await PresetStudy.prepareInGroups(
            ["a", "d", "l", "o"].map(record), excluded: &excluded, decodeFailed: &decodeFailed,
            prepare: { group in
                calls.append(group.map(\.id))
                if group.contains(where: { $0.id == "d" }) {
                    throw CalibrationError.decodeFailed("could not allocate offline pixel buffer")
                }
                if group.contains(where: { $0.id == "l" }) { throw CalibrationError.alignmentFailed("l: policy=REJECT") }
                if group.contains(where: { $0.id == "o" }) { throw Other() }
                return group.map(\.id)
            },
            releaseCache: {}
        )
        XCTAssertEqual(prepared, ["a"])
        XCTAssertEqual(calls, [["a", "d", "l"], ["a"], ["d"], ["l"], ["o"], ["o"]], "the group fails, then each pair is retried alone")
        XCTAssertEqual(Set(excluded.keys), ["d", "l", "o"])
        XCTAssertEqual(decodeFailed, ["d"])
        XCTAssertEqual(excluded["d"], "decodeFailed(\"could not allocate offline pixel buffer\")")
    }

    func testTestAdmitsAlignmentAndDecodeExclusionsOnly() throws {
        let decode = "decodeFailed(\"could not allocate offline pixel buffer\")"
        let excluded = ["t_w40": Self.alignmentReason, "v10_pw-4je6tgDc_w40": decode]
        let listed = try PresetStudy.requireOnlyAlignmentOrDecodeExclusions(
            excluded, decodeFailed: ["v10_pw-4je6tgDc_w40"], usableUploads: 15)
        XCTAssertEqual(listed, ["v10_pw-4je6tgDc_w40": decode])
        XCTAssertEqual(try PresetStudy.requireOnlyAlignmentOrDecodeExclusions([:], decodeFailed: [], usableUploads: 18), [:])
        // Another non-alignment failure still stops the phase, named in the error.
        XCTAssertThrowsError(try PresetStudy.requireOnlyAlignmentOrDecodeExclusions(
            excluded.merging(["o_w20": "outputWriteFailed(\"disk full\")"]) { a, _ in a },
            decodeFailed: ["v10_pw-4je6tgDc_w40"], usableUploads: 15)) { error in
            XCTAssertTrue("\(error)".contains("o_w20"), "\(error)")
            XCTAssertFalse("\(error)".contains("v10_pw-4je6tgDc_w40"), "\(error)")
        }
        // A reason that only reads like a decode failure is not classified as one: the error's case decides.
        XCTAssertThrowsError(try PresetStudy.requireOnlyAlignmentOrDecodeExclusions(
            ["x_w20": decode], decodeFailed: [], usableUploads: 15))
        // Fewer than 15 usable uploads stops the phase.
        XCTAssertThrowsError(try PresetStudy.requireOnlyAlignmentOrDecodeExclusions(
            excluded, decodeFailed: ["v10_pw-4je6tgDc_w40"], usableUploads: 14)) { error in
            XCTAssertTrue("\(error)".contains("fewer than 15 usable Test uploads"), "\(error)")
        }
        // The old guard, kept for the other phases, still refuses decode failures.
        XCTAssertThrowsError(try PresetStudy.requireOnlyAlignmentExclusions(excluded))
    }

    func testUsableUploadsCountsUploadsKeepingAScoredWindow() {
        let video = ["a_w20": "a", "a_w40": "a", "b_w20": "b"]
        XCTAssertEqual(PresetStudy.usableUploads(preparedPairIDs: ["a_w20", "a_w40", "b_w20"], videoByPairID: video), 2)
        XCTAssertEqual(PresetStudy.usableUploads(preparedPairIDs: ["a_w40"], videoByPairID: video), 1)
        XCTAssertEqual(PresetStudy.usableUploads(preparedPairIDs: [], videoByPairID: video), 0)
    }

    private func sealedFiles() throws -> [(url: URL, sha256: String)] {
        [(url: candidateA, sha256: try sha256(candidateA)), (url: candidateB, sha256: try sha256(candidateB))]
    }

    func testFewerThanFifteenUsableUploadsStopsBeforeTheSeal() throws {
        // 15 uploads, one of which loses its only window to a decode failure: 14 usable.
        var video: [String: String] = [:]
        for index in 0..<15 { video["u\(index)_w20"] = "u\(index)" }
        let prepared = (1..<15).map { "u\($0)_w20" }
        let excluded = ["u0_w20": "decodeFailed(\"could not allocate offline pixel buffer\")"]
        let seal = PresetStudy.testSealURL(manifestURL: manifest)
        XCTAssertThrowsError(try PresetStudy.admitAndSealTest(
            excluded: excluded, decodeFailed: ["u0_w20"], preparedPairIDs: prepared, videoByPairID: video,
            manifestURL: manifest, output: output, sealed: sealedFiles(), resumeSealed: false)) { error in
            XCTAssertTrue("\(error)".contains("fewer than 15 usable Test uploads"), "\(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: seal.path), "no seal before the admission passes")
        // Another failure also stops before the seal.
        XCTAssertThrowsError(try PresetStudy.admitAndSealTest(
            excluded: ["u0_w20": "invalidManifest(\"x\")"], decodeFailed: [], preparedPairIDs: prepared + ["u0_w40"],
            videoByPairID: video.merging(["u0_w40": "u0"]) { a, _ in a },
            manifestURL: manifest, output: output, sealed: sealedFiles(), resumeSealed: false))
        XCTAssertFalse(FileManager.default.fileExists(atPath: seal.path))
        // With u0's other window scored, 15 uploads are usable: the decode exclusion is listed and the seal written.
        let listed = try PresetStudy.admitAndSealTest(
            excluded: excluded, decodeFailed: ["u0_w20"], preparedPairIDs: prepared + ["u0_w40"],
            videoByPairID: video.merging(["u0_w40": "u0"]) { a, _ in a },
            manifestURL: manifest, output: output, sealed: sealedFiles(), resumeSealed: false)
        XCTAssertEqual(listed, excluded)
        XCTAssertTrue(FileManager.default.fileExists(atPath: seal.path))
    }

    func testResumeHeaderDiffersWhenTheDecodeExclusionsDiffer() throws {
        func header(_ decodeExcluded: [String]) throws -> PresetStudyProgress.Header {
            PresetStudy.testProgressHeader(
                manifestSHA256: try sha256(manifest), anchor: "calibrated-v6-youtube", beat: "calibrated-v9-youtube",
                candidateSHA256: ["candidate": try sha256(candidateA)], testPairIDs: ["u1_w20"],
                decodeExcludedPairIDs: decodeExcluded)
        }
        // No decode exclusion: the header is the one written before Task 19a.
        XCTAssertEqual(try header([]), PresetStudy.testProgressHeader(
            manifestSHA256: try sha256(manifest), anchor: "calibrated-v6-youtube", beat: "calibrated-v9-youtube",
            candidateSHA256: ["candidate": try sha256(candidateA)], testPairIDs: ["u1_w20"]))
        XCTAssertEqual(try header(["u2_w40", "u1_w40"]).fingerprint["testDecodeExcluded"], "u1_w40,u2_w40")
        let url = output.appendingPathComponent(PresetStudy.testProgressFile)
        _ = try PresetStudyProgress(url: url, header: try header(["u1_w40"]), resume: false)
        // Same scored pairs, another decode-exclusion set (none, or another window): refused.
        for other in [[], ["u2_w40"], ["u1_w40", "u2_w40"]] {
            XCTAssertThrowsError(try PresetStudyProgress(url: url, header: try header(other), resume: true)) { error in
                XCTAssertTrue("\(error)".contains("fingerprint.testDecodeExcluded"), "\(error)")
            }
        }
        XCTAssertNoThrow(try PresetStudyProgress(url: url, header: try header(["u1_w40"]), resume: true))
    }

    func testTestReportListsDecodeExclusionsAndOldReportsDecode() throws {
        let shape = try PresetStudy.anchorRow("calibrated-v9-youtube").shape
        var report = PresetStudy.TestReport(
            generatedAt: "t", manifest: "m", candidateFile: "c", candidate: shape, successCriterion: "s", verdict: "v",
            testPairs: ["a_w20"], excludedPairs: ["a_w40": "decodeFailed(\"x\")"], rows: [], anchor: nil,
            candidateOverV5ByPair: [:], shapeCandidateOverV5ByPair: [:], playerDefaultsCandidateOverV5ByPair: [:])
        XCTAssertNil(report.decodeExcludedPairs)
        report.decodeExcludedPairs = ["a_w40": "decodeFailed(\"x\")"]
        let encoded = try JSONEncoder().encode(report)
        XCTAssertEqual(try JSONDecoder().decode(PresetStudy.TestReport.self, from: encoded).decodeExcludedPairs,
                       ["a_w40": "decodeFailed(\"x\")"])
        // A report written before the field existed decodes with it nil.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "decodeExcludedPairs")
        let old = try JSONDecoder().decode(PresetStudy.TestReport.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.decodeExcludedPairs)
        XCTAssertEqual(old.excludedPairs, ["a_w40": "decodeFailed(\"x\")"])
    }

    // MARK: - Search after the Test was opened (Task 14 review)

    func testGridSearchRefusesAfterTheTestWasOpened() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let searchManifest = directory.appendingPathComponent("search-manifest.json")
        try Data("""
        {"version": 1, "pairs": [
          {"id": "a_w00", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"},
          {"id": "b_w00", "video": "b", "split": "validation", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"}
        ]}
        """.utf8).write(to: searchManifest)
        let gateURL = directory.appendingPathComponent("dark-gate.json")
        try PresetStudy.write(PresetStudy.DarkGate(manifestSHA256: try ReproducibilityV2.sha256(url: searchManifest),
                                                   anchor: "calibrated-v6-youtube", tuneLoss: 0.2, validationLoss: 0.2), to: gateURL)
        let options = try PresetStudy.parse(arguments: [
            "--grid", "tone-level", "--dark-gate", gateURL.path, "--trim-table", "lut-v2-709",
            "--colour-forms", "lut-v2-scale,lut-v2-offsets", "--anchor", "calibrated-v6-youtube", "--beat", "calibrated-v9-youtube"
        ])
        let selectedBefore = try Data(contentsOf: candidateA)
        for opened in ["test.json", PresetStudy.testProgressFile] {
            let marker = output.appendingPathComponent(opened)
            try Data("{}".utf8).write(to: marker)
            do {
                try await PresetStudy.search(manifestURL: searchManifest, output: output, device: device, options: options)
                XCTFail("expected a refusal")
            } catch {
                XCTAssertTrue("\(error)".contains("already evaluated"), "\(error)")
            }
            try FileManager.default.removeItem(at: marker)
        }
        XCTAssertEqual(try Data(contentsOf: candidateA), selectedBefore)
        XCTAssertTrue(FileManager.default.fileExists(atPath: candidateB.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("search.progress.jsonl").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("search.json").path))
    }

    /// The search header writes the colour forms in the selection's challenger order: the same forms typed in
    /// another order resume.
    func testSearchFingerprintNormalisesColourFormOrder() throws {
        func header(_ forms: String) throws -> PresetStudyProgress.Header {
            let options = try PresetStudy.parse(arguments: [
                "--grid", "tone-level", "--trim-table", "lut-v2-709", "--colour-forms", forms,
                "--anchor", "calibrated-v6-youtube", "--beat", "calibrated-v9-youtube"
            ])
            return PresetStudy.searchProgressHeader(manifestSHA256: "m", darkGateSHA256: "d", options: options)
        }
        let typed = try header("lut-v2-scale,lut-v2-offsets")
        XCTAssertEqual(typed, try header("lut-v2-offsets,lut-v2-scale"))
        XCTAssertEqual(typed.fingerprint["colourForms"], "lut-v2-offsets,lut-v2-scale")
        XCTAssertNotEqual(typed, try header("lut-v2-scale"))
    }
}
