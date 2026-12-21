import Foundation
import HDRCore
import XCTest
@testable import HDRPlayerKit

final class BlindABSessionTests: XCTestCase {
    private let pair = BlindABPair(first: "calibrated-v10-youtube", second: "calibrated-v9-youtube")
    private let fixedNow: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("blind-ab-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private let edr = DisplayCapabilities(screenName: "HDR", potentialHeadroom: 4, currentHeadroom: 2.5, referenceHeadroom: 1, refreshRate: 120)
    private let sdr = DisplayCapabilities(screenName: "SDR", potentialHeadroom: 4, currentHeadroom: 1, referenceHeadroom: 1, refreshRate: 60)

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
        try blind.record(.aBetter, video: "clip.mp4", seconds: 12.5, display: edr)
        blind.toggle()
        try blind.record(.bBetter, video: "clip.mp4", seconds: 20, display: edr)
        try blind.record(.same, video: "other.mp4", seconds: 3.25, display: edr)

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
        XCTAssertEqual(last["edrHeadroom"] as? Double, 2.5, "each verdict carries the usable EDR headroom")
    }

    func testVerdictIsRefusedWhileEDRIsInactive() throws {
        // Without EDR the level and trims are dropped, so A and B render
        // identically: a verdict would compare a picture with itself.
        let directory = try makeDirectory()
        var blind = session(seed: 3, directory: directory)
        XCTAssertNotNil(BlindABSession.edrWarning(for: sdr))
        XCTAssertNil(BlindABSession.edrWarning(for: edr))
        for display in [sdr, DisplayCapabilities.fallback] {
            XCTAssertThrowsError(try blind.record(.aBetter, video: "clip.mp4", seconds: 1, display: display)) { error in
                XCTAssertEqual(error as? BlindABSession.RecordError, .edrInactive)
            }
        }
        XCTAssertEqual(blind.verdictCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: blind.logURL.path), "no verdict line is written")
        try blind.record(.same, video: "clip.mp4", seconds: 2, display: edr)
        XCTAssertEqual(blind.verdictCount, 1)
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
        let decoded = try XCTUnwrap(Data(base64Encoded: sealed.trimmingCharacters(in: .whitespacesAndNewlines)))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: decoded) as? [String: Any])
        // Command-line order and the seed only: the assignment is recomputed.
        XCTAssertNil(object["A"])
        XCTAssertNil(object["B"])
        XCTAssertEqual(object["first"] as? String, pair.first)
        XCTAssertEqual(object["second"] as? String, pair.second)
        XCTAssertEqual(object["seed"] as? NSNumber, NSNumber(value: UInt64(19)))
        XCTAssertEqual(try BlindABSession.unseal(sealed), ["A": presetA, "B": presetB])

        // Seals written before this format named A and B directly.
        let legacy = Data(#"{"A":"x","B":"y","seed":5}"#.utf8).base64EncodedString()
        XCTAssertEqual(try BlindABSession.unseal(legacy), ["A": "x", "B": "y"])
    }

    func testSealTextDependsOnTheAssignmentOnlyThroughTheSeed() throws {
        let directory = try makeDirectory()
        // Two seeds of the same digit count with opposite assignments.
        let seeds = Array(UInt64(10)..<100)
        let kept = try XCTUnwrap(seeds.first { !BlindABSession.swaps(seed: $0) })
        let swapped = try XCTUnwrap(seeds.first { BlindABSession.swaps(seed: $0) })
        let one = session(seed: kept, directory: directory)
        let other = session(seed: swapped, directory: directory)
        XCTAssertNotEqual(one.activePreset, other.activePreset, "the two sessions have opposite assignments")
        let textOne = try String(contentsOf: one.sealURL, encoding: .utf8)
        let textOther = try String(contentsOf: other.sealURL, encoding: .utf8)

        // Decoded, the seals differ only in the seed digits.
        let jsonOne = String(decoding: try XCTUnwrap(Data(base64Encoded: textOne.trimmingCharacters(in: .whitespacesAndNewlines))), as: UTF8.self)
        let jsonOther = String(decoding: try XCTUnwrap(Data(base64Encoded: textOther.trimmingCharacters(in: .whitespacesAndNewlines))), as: UTF8.self)
        XCTAssertEqual(jsonOne.replacingOccurrences(of: "\"seed\":\(kept)", with: "\"seed\":SEED"),
                       jsonOther.replacingOccurrences(of: "\"seed\":\(swapped)", with: "\"seed\":SEED"))
        // Encoded, everything before the seed digits is the same text, so
        // no fixed base64 position names "A".
        let seedOffset = try XCTUnwrap(jsonOne.range(of: "\"seed\":")).upperBound.utf16Offset(in: jsonOne)
        let sharedPrefix = zip(textOne, textOther).prefix { $0 == $1 }.count
        XCTAssertGreaterThanOrEqual(sharedPrefix, seedOffset / 3 * 4)

        XCTAssertEqual(try BlindABSession.unseal(textOne), ["A": one.activePreset, "B": pair.first == one.activePreset ? pair.second : pair.first])
        XCTAssertEqual(try BlindABSession.unseal(textOther), ["A": other.activePreset, "B": pair.first == other.activePreset ? pair.second : pair.first])
    }

    func testFinishRevealsTheAssignment() throws {
        let directory = try makeDirectory()
        var blind = session(seed: 11, directory: directory)
        let presetA = blind.activePreset
        try blind.record(.aBetter, video: "clip.mp4", seconds: 1, display: edr)
        try blind.record(.aBetter, video: "clip.mp4", seconds: 2, display: edr)
        try blind.record(.same, video: "clip.mp4", seconds: 3, display: edr)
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
            "--blind-ab", "calibrated-v10-youtube,Calibrated-V9-YouTube",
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
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab", "calibrated-v10-youtube,no-such-preset"
        ])) { error in
            XCTAssertEqual(error as? HDRPlayerCLIError, .unsupportedPreset("no-such-preset"))
        }
        for bad in ["calibrated-v9-youtube", "calibrated-v9-youtube,calibrated-v9-youtube", "a,b,c"] {
            XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/video.mp4", "--blind-ab", bad]), bad)
        }
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab", "calibrated-v9-youtube,calibrated-v10-youtube",
            "--controlled-ab"
        ]), "a controlled comparison shows its own named presets")
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: [
            "HDRPlayer", "/tmp/video.mp4", "--blind-ab-seed", "x"
        ]))
        XCTAssertTrue(PlayerOptions.usage.contains("--blind-ab"))
    }
}
