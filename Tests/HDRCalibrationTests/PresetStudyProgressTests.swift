import XCTest
@testable import HDRCalibration

/// The JSON-Lines progress file every long `preset-study` phase writes and resumes from.
final class PresetStudyProgressTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("preset-study-progress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private var url: URL { directory.appendingPathComponent("phase.progress.jsonl") }

    private func header(sha: String = "abc") -> PresetStudyProgress.Header {
        .init(phase: "window-offsets", manifestSHA256: sha, fingerprint: ["maxFramesPerScene": "4"])
    }

    private func lines() throws -> [String] {
        try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func testNewProgressWritesTheHeader() throws {
        let progress = try PresetStudyProgress(url: url, header: header(), resume: false)
        XCTAssertFalse(progress.contains("anything"))
        let written = try lines()
        XCTAssertEqual(written.count, 1)
        let decoded = try JSONDecoder().decode(PresetStudyProgress.Header.self, from: Data(written[0].utf8))
        XCTAssertEqual(decoded, header())
    }

    func testExistingProgressNeedsResume() throws {
        _ = try PresetStudyProgress(url: url, header: header(), resume: false)
        XCTAssertThrowsError(try PresetStudyProgress(url: url, header: header(), resume: false)) { error in
            XCTAssertTrue("\(error)".contains("--resume"), "\(error)")
        }
        XCTAssertNoThrow(try PresetStudyProgress(url: url, header: header(), resume: true))
    }

    func testHeaderMismatchRefuses() throws {
        _ = try PresetStudyProgress(url: url, header: header(), resume: false)
        XCTAssertThrowsError(try PresetStudyProgress(url: url, header: header(sha: "def"), resume: true)) { error in
            XCTAssertTrue("\(error)".contains("manifestSHA256"), "\(error)")
        }
    }

    func testTruncatedLastLineIsIgnored() throws {
        var progress = try PresetStudyProgress(url: url, header: header(), resume: false)
        try progress.append(key: "a", [1.0, 2.0])
        try progress.append(key: "b", [3.0, 4.0])
        let data = try Data(contentsOf: url)
        try data.prefix(data.count - 6).write(to: url)

        var resumed = try PresetStudyProgress(url: url, header: header(), resume: true)
        XCTAssertEqual(resumed.value([Double].self, key: "a"), [1.0, 2.0])
        XCTAssertFalse(resumed.contains("b"))
        try resumed.append(key: "c", [5.0])

        let again = try PresetStudyProgress(url: url, header: header(), resume: true)
        XCTAssertEqual(again.value([Double].self, key: "a"), [1.0, 2.0])
        XCTAssertEqual(again.value([Double].self, key: "c"), [5.0])
        XCTAssertFalse(again.contains("b"))
        XCTAssertEqual(try lines().count, 3)
    }

    func testUndecodableRecordedValueThrows() throws {
        var progress = try PresetStudyProgress(url: url, header: header(), resume: false)
        try progress.append(key: "a", [1.0])
        XCTAssertTrue(progress.contains("a"))
        XCTAssertNil(progress.value(String.self, key: "a"))
        XCTAssertThrowsError(try progress.decodedValue(String.self, key: "a")) { error in
            XCTAssertTrue("\(error)".contains("a"), "\(error)")
        }
        XCTAssertEqual(try progress.decodedValue([Double].self, key: "a"), [1.0])
        XCTAssertNil(try progress.decodedValue([Double].self, key: "missing"))
    }

    func testRowRoundTrips() throws {
        let row = PresetStudyDarkGateTests.row(id: "grid_t075_l1100", split: "validation", objective: 0.0812, darkLoss: 0.31)
        let key = PresetStudyProgress.rowKey(split: "validation", id: row.id)
        XCTAssertEqual(key, "row/validation/grid_t075_l1100")
        var progress = try PresetStudyProgress(url: url, header: header(), resume: false)
        try progress.append(key: key, row)
        XCTAssertTrue(progress.contains(key))

        let resumed = try PresetStudyProgress(url: url, header: header(), resume: true)
        let decoded = try XCTUnwrap(resumed.value(PresetStudy.Row.self, key: key))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        XCTAssertEqual(try encoder.encode(decoded), try encoder.encode(row))
        XCTAssertNil(resumed.value(PresetStudy.Row.self, key: "row/tune/missing"))
    }
}
