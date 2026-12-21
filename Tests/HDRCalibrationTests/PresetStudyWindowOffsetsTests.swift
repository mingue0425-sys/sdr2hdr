import Metal
import XCTest
@testable import HDRCalibration

/// `preset-study --phase window-offsets`: the aligner offsets the v10 pair-quality check reads.
final class PresetStudyWindowOffsetsTests: XCTestCase {
    private func offset(accepted: Bool, coarse: Double?, hdrFirst: Double?, sdrFirst: Double?) -> WindowOffset {
        WindowOffset(pairID: "w1", video: "v", split: "tune", accepted: accepted, reason: accepted ? nil : "alignment failed",
                     coarseOffsetSeconds: coarse, hdrFirstSeconds: hdrFirst, sdrFirstSeconds: sdrFirst,
                     manifestSDRMinusHDRStartSeconds: nil)
    }

    func testSDRContentSecondsUsesTheAlignerOffset() throws {
        let entry = offset(accepted: true, coarse: 0.4, hdrFirst: 0.033, sdrFirst: 0.0)
        XCTAssertEqual(try XCTUnwrap(entry.sdrContentSeconds(hlg: 2.25)), 1.883, accuracy: 1e-12)
    }

    func testNotAcceptedHasNoSDRTime() {
        XCTAssertNil(offset(accepted: false, coarse: 0.4, hdrFirst: 0.033, sdrFirst: 0.0).sdrContentSeconds(hlg: 2.25))
        XCTAssertNil(offset(accepted: false, coarse: nil, hdrFirst: nil, sdrFirst: nil).sdrContentSeconds(hlg: 2.25))
    }

    func testPhaseParses() throws {
        XCTAssertTrue(PresetStudy.phases.contains("window-offsets"))
        let options = try PresetStudy.parse(arguments: [
            "--phase", "window-offsets", "--resume", "--manifest", "data_video/youtube-4k-v3/manifest.json",
            "--output-dir", "results/youtube-lut-v2",
        ])
        XCTAssertEqual(options.phase, "window-offsets")
        XCTAssertTrue(options.resume)
        XCTAssertFalse(try PresetStudy.parse(arguments: ["--phase", "window-offsets"]).resume)
    }

    func testManifestPairDecodesTheStartOffset() throws {
        let json = """
        {"version": 1, "pairs": [
          {"id": "a_w20", "video": "a", "split": "test", "contentFamily": "f", "sdr": "a/sdr.mp4", "hdr": "a/hdr.mp4",
           "sdrMinusHDRStartSeconds": 0.001},
          {"id": "b_w00", "video": "b", "split": "tune", "contentFamily": "f", "sdr": "b/sdr.mp4", "hdr": "b/hdr.mp4"}
        ]}
        """
        let manifest = try JSONDecoder().decode(PresetStudyManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.pairs.count, 2)
        XCTAssertEqual(try XCTUnwrap(manifest.pairs[0].sdrMinusHDRStartSeconds), 0.001, accuracy: 1e-15)
        XCTAssertNil(manifest.pairs[1].sdrMinusHDRStartSeconds)
    }

    func testExcludedWindowsKeepTheirReasonInManifestOrder() throws {
        let json = """
        {"version": 1, "pairs": [
          {"id": "a_w00", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "s", "hdr": "h"},
          {"id": "a_w10", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "s", "hdr": "h"},
          {"id": "b_w00", "video": "b", "split": "tune", "contentFamily": "f", "sdr": "s", "hdr": "h",
           "sdrMinusHDRStartSeconds": 0.0}
        ]}
        """
        let pairs = try JSONDecoder().decode(PresetStudyManifest.self, from: Data(json.utf8)).pairs
        var measured = offset(accepted: true, coarse: 0.4, hdrFirst: 0.033, sdrFirst: 0.0)
        measured.pairID = "b_w00"
        let windows = PresetStudy.windowOffsets(pairs, measured: [measured], excluded: ["a_w10": "alignmentFailed(\"x\")"])
        XCTAssertEqual(windows.map(\.pairID), ["a_w00", "a_w10", "b_w00"])
        XCTAssertEqual(windows.map(\.accepted), [false, false, true])
        XCTAssertEqual(windows[0].reason, "not prepared")
        XCTAssertEqual(windows[1].reason, "alignmentFailed(\"x\")")
        XCTAssertEqual(windows[1].video, "a")
        XCTAssertNil(windows[1].sdrContentSeconds(hlg: 2.25))
        XCTAssertEqual(windows[2], measured)
    }

    /// With both splits in the progress file the phase prepares nothing (no
    /// media is opened) and writes the report from the recorded windows.
    func testResumeSkipsRecordedSplitsAndWritesTheReport() async throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-offsets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try Data("""
        {"version": 1, "pairs": [
          {"id": "a_w00", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"},
          {"id": "b_w00", "video": "b", "split": "validation", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"}
        ]}
        """.utf8).write(to: manifestURL)
        let sha = try ReproducibilityV2.sha256(url: manifestURL)
        var progress = try PresetStudyProgress(
            url: directory.appendingPathComponent("window-offsets.progress.jsonl"),
            header: PresetStudy.windowOffsetsHeader(manifestSHA256: sha), resume: false)
        var tune = offset(accepted: true, coarse: 0.4, hdrFirst: 0.033, sdrFirst: 0.0)
        tune.pairID = "a_w00"
        var validation = offset(accepted: false, coarse: nil, hdrFirst: nil, sdrFirst: nil)
        validation.pairID = "b_w00"
        validation.split = "validation"
        try progress.append(key: "split/tune", [tune])
        try progress.append(key: "split/validation", [validation])

        await XCTAssertThrowsErrorAsync(
            try await PresetStudy.windowOffsets(manifestURL: manifestURL, output: directory, device: device, resume: false))
        try await PresetStudy.windowOffsets(manifestURL: manifestURL, output: directory, device: device, resume: true)
        let report = try JSONDecoder().decode(
            WindowOffsetsReport.self, from: Data(contentsOf: directory.appendingPathComponent("window-offsets.json")))
        XCTAssertEqual(report.manifestSHA256, sha)
        XCTAssertEqual(report.windows, [tune, validation])
    }

    /// A two-window fixture manifest (one Tune, one Validation) whose media do not exist.
    private func fixture() throws -> (directory: URL, manifest: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("window-offsets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifestURL = directory.appendingPathComponent("manifest.json")
        try Data("""
        {"version": 1, "pairs": [
          {"id": "a_w00", "video": "a", "split": "tune", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"},
          {"id": "b_w00", "video": "b", "split": "validation", "contentFamily": "f", "sdr": "missing.mp4", "hdr": "missing.mp4"}
        ]}
        """.utf8).write(to: manifestURL)
        return (directory, manifestURL)
    }

    /// A window that failed to prepare for a reason other than alignment
    /// (decode, IOSurface) stops the phase before its split is recorded, so
    /// `--resume` prepares that split again.
    func testNonAlignmentFailureLeavesTheSplitUnrecorded() async throws {
        let (directory, manifestURL) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        let progressURL = directory.appendingPathComponent("window-offsets.progress.jsonl")
        do {
            try await PresetStudy.windowOffsets(manifestURL: manifestURL, output: directory, resume: false) { _, records in
                ([], Dictionary(uniqueKeysWithValues: records.map { ($0.id, "decodeFailed(\"transient\")") }))
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue("\(error)".contains("a_w00"), "\(error)")
        }
        let header = PresetStudy.windowOffsetsHeader(manifestSHA256: try ReproducibilityV2.sha256(url: manifestURL))
        XCTAssertFalse(try PresetStudyProgress(url: progressURL, header: header, resume: true).contains("split/tune"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("window-offsets.json").path))

        // Aligner rejections are recorded: the retry finishes.
        var measuredSplits: [String] = []
        try await PresetStudy.windowOffsets(manifestURL: manifestURL, output: directory, resume: true) { split, records in
            measuredSplits.append(split)
            return ([], Dictionary(uniqueKeysWithValues: records.map { ($0.id, "alignmentFailed(\"rejected\")") }))
        }
        XCTAssertEqual(measuredSplits, ["tune", "validation"])
        let report = try JSONDecoder().decode(
            WindowOffsetsReport.self, from: Data(contentsOf: directory.appendingPathComponent("window-offsets.json")))
        XCTAssertEqual(report.windows.map(\.accepted), [false, false])
    }

    /// A recorded split that no longer decodes stops the run instead of being prepared and appended again.
    func testUndecodableRecordedSplitStopsTheRun() async throws {
        let (directory, manifestURL) = try fixture()
        defer { try? FileManager.default.removeItem(at: directory) }
        var progress = try PresetStudyProgress(
            url: directory.appendingPathComponent("window-offsets.progress.jsonl"),
            header: PresetStudy.windowOffsetsHeader(manifestSHA256: try ReproducibilityV2.sha256(url: manifestURL)),
            resume: false)
        try progress.append(key: "split/tune", ["not": "windows"])
        do {
            try await PresetStudy.windowOffsets(manifestURL: manifestURL, output: directory, resume: true) { split, _ in
                XCTFail("\(split) was prepared again")
                return ([], [:])
            }
            XCTFail("expected an error")
        } catch {
            XCTAssertTrue("\(error)".contains("split/tune"), "\(error)")
        }
    }

    private func XCTAssertThrowsErrorAsync(_ body: @autoclosure () async throws -> Void, line: UInt = #line) async {
        do {
            try await body()
            XCTFail("expected an error", line: line)
        } catch {}
    }

    /// The report carries the field names `dataset/analysis/v10_pair_quality.py` reads.
    func testReportUsesThePairQualityFieldNames() throws {
        let report = WindowOffsetsReport(generatedAt: "t", manifest: "m", manifestSHA256: "abc",
                                         windows: [offset(accepted: true, coarse: 0.4, hdrFirst: 0.033, sdrFirst: 0.0)])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
        XCTAssertEqual(object["manifestSHA256"] as? String, "abc")
        let window = try XCTUnwrap((object["windows"] as? [[String: Any]])?.first)
        for key in ["pairID", "accepted", "coarseOffsetSeconds", "hdrFirstSeconds", "sdrFirstSeconds"] {
            XCTAssertNotNil(window[key], key)
        }
    }
}
