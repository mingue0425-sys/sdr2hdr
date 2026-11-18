import Foundation
import HDRCore
import XCTest
@testable import HDRPlayerKit

final class BlindABSessionTests: XCTestCase {
    private let pair = BlindABPair(first: "experimental-youtube-v10-selected", second: "calibrated-v9-youtube")
    private let fixedNow: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blind-ab-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func session(seed: UInt64, directory: URL) -> BlindABSession {
        BlindABSession(presets: pair, seed: seed, logDirectory: directory, now: fixedNow)
    }

    func testAssignmentIsRandomPerSeedAndStable() throws {
        let directory = try makeDirectory()
        var presetsShownAsA = Set<String>()
        for seed in UInt64(0)..<64 {
            let first = session(seed: seed, directory: directory)
            let again = session(seed: seed, directory: directory)
            XCTAssertEqual(first.visibleLabel, "A")
            XCTAssertEqual(first.activePreset, again.activePreset, "seed \(seed) must give the same assignment")
            XCTAssertTrue([pair.first, pair.second].contains(first.activePreset))
            presetsShownAsA.insert(first.activePreset)
        }
        XCTAssertEqual(presetsShownAsA, [pair.first, pair.second], "both assignments occur over seeds")
    }

    func testToggleSwitchesThePreset() throws {
        var blind = session(seed: 7, directory: try makeDirectory())
        let presetA = blind.activePreset
        XCTAssertEqual(blind.visibleLabel, "A")
        blind.toggle()
        XCTAssertEqual(blind.visibleLabel, "B")
        XCTAssertNotEqual(blind.activePreset, presetA)
        XCTAssertTrue([pair.first, pair.second].contains(blind.activePreset))
        blind.toggle()
        XCTAssertEqual(blind.visibleLabel, "A")
        XCTAssertEqual(blind.activePreset, presetA)
    }

    func testRecordWritesNoPresetName() throws {
        let directory = try makeDirectory()
        var blind = session(seed: 3, directory: directory)
        try blind.record(.aBetter, video: "clip.mp4", seconds: 12.5)
        blind.toggle()
        try blind.record(.bBetter, video: "clip.mp4", seconds: 20)
        try blind.record(.same, video: "other.mp4", seconds: 3.25)

        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        XCTAssertEqual(Set(files.map(\.pathExtension)), ["jsonl", "seal"], "only the log and the seal exist before finish()")
        XCTAssertEqual(files.count, 2)
        let text = try String(contentsOf: blind.logURL, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        for name in [pair.first, pair.second] {
            XCTAssertFalse(text.contains(name), "the log must not contain \(name)")
        }
        let verdicts = try lines.map { line -> String in
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            return try XCTUnwrap(object["verdict"] as? String)
        }
        XCTAssertEqual(verdicts, ["A", "B", "same"])
        let last = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[2].utf8)) as? [String: Any])
        XCTAssertEqual(last["video"] as? String, "other.mp4")
        XCTAssertEqual(last["seconds"] as? Double, 3.25)
        XCTAssertEqual(last["showing"] as? String, "B")
    }

    func testSealRecoversTheAssignment() throws {
        let directory = try makeDirectory()
        var blind = session(seed: 19, directory: directory)
        let presetA = blind.activePreset
        blind.toggle()
        let presetB = blind.activePreset
        XCTAssertEqual(blind.sealURL.pathExtension, "seal")
        XCTAssertEqual(blind.sealURL.deletingPathExtension().lastPathComponent,
                       blind.logURL.deletingPathExtension().lastPathComponent, "the seal sits next to its log")
        let sealed = try String(contentsOf: blind.sealURL, encoding: .utf8)
        for name in [pair.first, pair.second] {
            XCTAssertFalse(sealed.contains(name), "the seal must not show \(name) in plain text")
        }
        XCTAssertFalse(sealed.contains("A"+"\":"), "the seal is not readable JSON")
        let decoded = try XCTUnwrap(Data(base64Encoded: sealed.trimmingCharacters(in: .whitespacesAndNewlines)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded) as? [String: Any])
        XCTAssertEqual(object["A"] as? String, presetA)
        XCTAssertEqual(object["B"] as? String, presetB)
        XCTAssertEqual(object["seed"] as? NSNumber, NSNumber(value: UInt64(19)))
        XCTAssertEqual(try BlindABSession.unseal(sealed), ["A": presetA, "B": presetB])
    }

    func testFinishRevealsTheAssignment() throws {
        let directory = try makeDirectory()
        var blind = session(seed: 11, directory: directory)
        let presetA = blind.activePreset
        try blind.record(.aBetter, video: "clip.mp4", seconds: 1)
        try blind.record(.aBetter, video: "clip.mp4", seconds: 2)
        try blind.record(.same, video: "clip.mp4", seconds: 3)
        blind.toggle()
        let presetB = blind.activePreset

        let url = try blind.finish()
        XCTAssertEqual(url.deletingLastPathComponent().standardizedFileURL, directory.standardizedFileURL)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let assignment = try XCTUnwrap(object["assignment"] as? [String: String])
        XCTAssertEqual(assignment, ["A": presetA, "B": presetB])
        let verdicts = try XCTUnwrap(object["verdicts"] as? [String: Int])
        XCTAssertEqual(verdicts, ["A": 2, "B": 0, "same": 1])
        let preferred = try XCTUnwrap(object["preferred"] as? [String: Int])
        XCTAssertEqual(preferred, [presetA: 2, presetB: 0, "same": 1])
        XCTAssertEqual(object["seed"] as? NSNumber, NSNumber(value: UInt64(11)))
        XCTAssertNotNil(object["log"] as? String)
    }

    func testOptionsParseBlindAB() throws {
        let directory = try makeDirectory().appendingPathComponent("logs", isDirectory: true)
        let options = try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--sdr-transfer", "youtube-hlg-v2",
            "--blind-ab", "experimental-youtube-v10-selected,Calibrated-V9-YouTube",
            "--blind-ab-log", directory.path, "--blind-ab-seed", "42"
        ])
        XCTAssertEqual(options.blindAB, pair)
        XCTAssertEqual(options.blindABSeed, 42)
        XCTAssertEqual(options.blindABLog, directory.standardizedFileURL.path)
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: options.blindABLog, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue, "the log directory is created at parse time")

        // The default directory is resolved against the working directory.
        let plain = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4"])
        XCTAssertNil(plain.blindAB)
        XCTAssertNil(plain.blindABSeed)
        XCTAssertTrue(plain.blindABLog.hasPrefix("/"))
        XCTAssertTrue(plain.blindABLog.hasSuffix("/.build/blind-ab"))
        XCTAssertEqual(PlayerOptions().blindABLog, ".build/blind-ab")

        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab", "experimental-youtube-v10-selected,no-such-preset"
        ])) { error in
            XCTAssertEqual(error as? HDRPlayerCLIError, .unsupportedPreset("no-such-preset"))
        }
        for bad in ["calibrated-v9-youtube", "calibrated-v9-youtube,calibrated-v9-youtube", "a,b,c"] {
            XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab", bad]), bad)
        }
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab", "calibrated-v9-youtube,experimental-youtube-v10-selected",
            "--controlled-ab"
        ]), "a controlled comparison shows its own named presets")
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab-seed", "x"
        ]))
        XCTAssertTrue(PlayerOptions.usage.contains("--blind-ab"))
    }
}
