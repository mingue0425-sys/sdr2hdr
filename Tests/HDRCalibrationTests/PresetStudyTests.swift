import XCTest
import HDRCore
@testable import HDRCalibration

final class PresetStudyTests: XCTestCase {
    func testDefaultSearchIsTheFirstStudys() throws {
        let s = PresetStudy.globalShape(index: 0)
        XCTAssertEqual(s.peakRatio, 5.625, accuracy: 1e-5)            // 1.25 + 8.75/2
        XCTAssertEqual(s.highlightStrength, 1.0 / 3, accuracy: 1e-6)
        XCTAssertEqual(s.outputLevel, 1 + 7.0 / 17, accuracy: 1e-5)
        XCTAssertNil(s.toneTrim)
        XCTAssertNil(s.chromaTrim)
        let options = try PresetStudy.parse(arguments: ["--output-dir", "o", "--phase", "search"])
        XCTAssertEqual(options.anchor, "calibrated-v5")
        XCTAssertEqual(options.globalCount, 128)
        XCTAssertEqual(options.localCount, 64)
        XCTAssertEqual(options.localRounds, 1)
        XCTAssertFalse(options.searchTrim)
        // The first study's local step: 10% of each range, bases 19, 23, ...
        let center = PresetStudyShape(preset: .calibratedV6YouTube)
        let near = PresetStudy.localShape(center: center, index: 0)
        XCTAssertEqual(near.peakRatio, center.peakRatio + Float(1.0 / 19 - 0.5) * 2 * 0.875, accuracy: 1e-4)
        XCTAssertNil(near.toneTrim)
    }

    func testTrimAddsTwoDimensions() {
        let s = PresetStudy.globalShape(index: 0, trim: true)
        XCTAssertEqual(s.peakRatio, 5.625, accuracy: 1e-5)            // the first seven are unchanged
        XCTAssertEqual(s.toneTrim ?? -1, 1.0 / 19, accuracy: 1e-6)
        XCTAssertEqual(s.chromaTrim ?? -1, 1.0 / 23, accuracy: 1e-6)
        let near = PresetStudy.localShape(center: s, index: 3, radius: 0.05, trim: true)
        XCTAssertLessThanOrEqual(abs((near.toneTrim ?? 9) - 1.0 / 19), 0.05 + 1e-6)
        XCTAssertGreaterThanOrEqual(near.toneTrim ?? -1, 0)
        XCTAssertNotNil(near.chromaTrim)
        // A centre without a trim (an anchor preset) is a trim of 0.
        let fromAnchor = PresetStudy.localShape(center: PresetStudyShape(preset: .calibratedV6YouTube), index: 3, trim: true)
        XCTAssertLessThanOrEqual(fromAnchor.toneTrim ?? 9, 0.10 + 1e-6)
        XCTAssertGreaterThanOrEqual(fromAnchor.toneTrim ?? -1, 0)
    }

    /// The tone trim darkens, so a seed also raises the output level: without
    /// that no seed passed the black-crush gate on Tune.
    func testTrimSearchSeedsTheAnchorWithTrimsAndLevel() {
        let anchor = PresetStudyShape(preset: .calibratedV6YouTube)
        let seeds = PresetStudy.seedShapes(anchor: anchor)
        XCTAssertEqual(seeds.count, 32)
        var seen = Set<String>()
        for seed in seeds {
            var plain = seed
            plain.toneTrim = nil
            plain.chromaTrim = nil
            plain.outputLevel = anchor.outputLevel
            XCTAssertEqual(plain, anchor)
            XCTAssertTrue([0.25, 0.5, 0.75, 1].contains(seed.toneTrim ?? -1))
            XCTAssertTrue([0.5, 1].contains(seed.chromaTrim ?? -1))
            let factor = seed.outputLevel / anchor.outputLevel
            XCTAssertTrue([1, 1.1, 1.2, 1.3].contains { abs(factor - $0) < 1e-5 }, "\(factor)")
            seen.insert("\(seed.toneTrim ?? -1)/\(seed.chromaTrim ?? -1)/\((factor * 10).rounded())")
        }
        XCTAssertEqual(seen.count, 32)
        // The level stays inside the searched range.
        var high = anchor
        high.outputLevel = 7.5
        XCTAssertLessThanOrEqual(PresetStudy.seedShapes(anchor: high).map(\.outputLevel).max() ?? 9, 8)
    }

    func testGateReasonsNameTheAnchor() {
        XCTAssertEqual(PresetStudy.objectiveReason(label: "v5", split: "Validation"), "Validation objective is not better than v5")
        XCTAssertEqual(PresetStudy.shapeReason(label: "v5"), "shape objective not better than v5")
        XCTAssertEqual(PresetStudy.shapeReason(label: "v6"), "shape objective not better than v6")
    }

    /// The repository keeps every decoded frame of a pair it prepared, and a
    /// process can create only 16,384 IOSurfaces: 162 pairs do not fit unless
    /// its cache is dropped as the preparation goes.
    func testPreparationReleasesTheCacheAfterEveryGroup() async throws {
        struct Rejected: Error {}
        func record(_ id: String) -> PairRecord {
            PairRecord(id: id, sdr: "s", hdr: "h", license: "l", source: "s", expectedRelation: .sameSource, notes: nil, split: .tune)
        }
        let records = (0..<8).map { record("p\($0)") }
        var held = 0
        var mostHeld = 0
        var calls: [[String]] = []
        var excluded: [String: String] = [:]
        let prepared: [String] = try await PresetStudy.prepareInGroups(
            records, excluded: &excluded,
            prepare: { group in
                calls.append(group.map(\.id))
                // p4 is rejected; a group holding it fails as a whole.
                if group.contains(where: { $0.id == "p4" }) { throw Rejected() }
                held += group.count
                mostHeld = max(mostHeld, held)
                return group.map(\.id)
            },
            releaseCache: { held = 0 }
        )
        XCTAssertEqual(prepared, ["p0", "p1", "p2", "p3", "p5", "p6", "p7"])
        XCTAssertEqual(Array(excluded.keys), ["p4"])
        XCTAssertEqual(calls, [["p0", "p1", "p2"], ["p3", "p4", "p5"], ["p3"], ["p4"], ["p5"], ["p6", "p7"]])
        XCTAssertLessThanOrEqual(mostHeld, 3)
        XCTAssertEqual(held, 0)
    }

    func testShapeWithoutTrimEncodesAsBefore() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let text = String(decoding: try encoder.encode(PresetStudyShape(preset: .calibratedV6YouTube)), as: UTF8.self)
        XCTAssertFalse(text.contains("toneTrim"))
        XCTAssertFalse(text.contains("chromaTrim"))
        // results/kchoreo-4k/candidate.json
        let first = """
        {
          "contrastStrength": 0.29470345,
          "highlightStrength": 0.03439131,
          "masteringHeadroom": 1.1677150888592684,
          "outputLevel": 4.263531,
          "peakRatio": 5.5154357,
          "saturationCompensation": 0.16810873,
          "shadowProtection": 0.5066481,
          "temporalStability": 0.81007504
        }
        """
        let decoded = try JSONDecoder().decode(PresetStudyShape.self, from: Data(first.utf8))
        XCTAssertNil(decoded.toneTrim)
        XCTAssertNil(decoded.chromaTrim)
        XCTAssertEqual(decoded.outputLevel, 4.263531, accuracy: 1e-6)
    }

    func testTrimReachesTheConfiguration() throws {
        var shape = PresetStudyShape(preset: .calibratedV6YouTube)
        shape.toneTrim = 0.7
        shape.chromaTrim = 0.4
        let parameters = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        let configuration = try parameters.configuration()
        XCTAssertEqual(configuration.youtubeToneTrim, 0.7, accuracy: 1e-6)
        XCTAssertEqual(configuration.youtubeChromaTrim, 0.4, accuracy: 1e-6)

        shape.toneTrim = 0
        let chromaOnly = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        XCTAssertNil(chromaOnly.youtubeToneTrim)
        XCTAssertEqual(chromaOnly.youtubeChromaTrim ?? -1, 0.4, accuracy: 1e-6)

        var declared = parameters
        declared.declaredSourceSDRTransferInterpretation = PresetStudy.decode.rawValue
        let fixed = try declared.configuration(declaredSource: true)
        XCTAssertEqual(fixed.youtubeToneTrim, 0)
        XCTAssertEqual(fixed.youtubeChromaTrim, 0)
        // Without the trim the encoding has no trim key.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = PresetStudyShape(preset: .calibratedV6YouTube)
            .parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        XCTAssertFalse(String(decoding: try encoder.encode(plain), as: UTF8.self).contains("Trim"))
    }

    func testOptionsParse() throws {
        let options = try PresetStudy.parse(arguments: [
            "--manifest", "m.json", "--output-dir", "out", "--phase", "search", "--anchor", "calibrated-v6-youtube",
            "--trim", "--local-rounds", "2", "--global", "256", "--local", "96"
        ])
        XCTAssertEqual(options.manifestPath, "m.json")
        XCTAssertEqual(options.outputDirectory, "out")
        XCTAssertEqual(options.phase, "search")
        XCTAssertEqual(options.anchor, "calibrated-v6-youtube")
        XCTAssertTrue(options.searchTrim)
        XCTAssertEqual(options.localRounds, 2)
        XCTAssertEqual(options.globalCount, 256)
        XCTAssertEqual(options.localCount, 96)
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--anchor", "calibrated-v9"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--local-rounds", "0"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--local-rounds", "3"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--global", "many"]))
        XCTAssertThrowsError(try PresetStudy.parse(arguments: ["--no-such-option"]))
    }

    /// Test is read once per manifest: the seal sits beside the manifest, so
    /// another output directory, or a run that died after printing scores,
    /// cannot open it again.
    func testTestSealIsBesideTheManifestAndRefusesASecondOpening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("preset-study-seal-\(UUID().uuidString)")
        let data = root.appendingPathComponent("data"), first = root.appendingPathComponent("out1"), second = root.appendingPathComponent("out2")
        for directory in [data, first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = data.appendingPathComponent("manifest.json")
        let seal = PresetStudy.testSealURL(manifestURL: manifest)
        XCTAssertEqual(seal.path, data.appendingPathComponent("test-opened.json").path)

        XCTAssertNoThrow(try PresetStudy.requireUnopenedTest(manifestURL: manifest, output: first))
        try PresetStudy.sealTest(manifestURL: manifest, output: first, candidateURL: first.appendingPathComponent("candidate.json"))
        let text = String(decoding: try Data(contentsOf: seal), as: UTF8.self)
        XCTAssertTrue(text.contains("candidate.json"))
        XCTAssertTrue(text.contains("out1"))
        // The same directory and any other one are refused.
        XCTAssertThrowsError(try PresetStudy.requireUnopenedTest(manifestURL: manifest, output: first))
        XCTAssertThrowsError(try PresetStudy.requireUnopenedTest(manifestURL: manifest, output: second))
        // Sealing twice does not replace the record of the first opening.
        XCTAssertThrowsError(try PresetStudy.sealTest(manifestURL: manifest, output: second, candidateURL: second.appendingPathComponent("other.json")))
        XCTAssertEqual(String(decoding: try Data(contentsOf: seal), as: UTF8.self), text)

        // A report without a seal (the studies before the seal existed) still refuses.
        let old = root.appendingPathComponent("old-data/manifest.json")
        try Data("{}".utf8).write(to: second.appendingPathComponent("test.json"))
        XCTAssertThrowsError(try PresetStudy.requireUnopenedTest(manifestURL: old, output: second))
    }

    /// A Test pair may be left out by the alignment policy (and, since 2026-11-18, a transient frame-read failure,
    /// `PresetStudyTwoCandidateTests`) only: any other preparation failure would shrink Test silently and still
    /// seal a verdict.
    func testTestRefusesExclusionsOtherThanAlignment() {
        let alignment = "alignmentFailed(\"y4k_x_w40: aligner=PAIR_NEEDS_ALIGNMENT, policy=REJECT, median confidence 0.94\")"
        func admit(_ excluded: [String: String]) throws {
            _ = try PresetStudy.requireOnlyAlignmentOrFrameReadExclusions(excluded, frameReadFailed: [], usableUploads: 15)
        }
        XCTAssertNoThrow(try admit([:]))
        XCTAssertNoThrow(try admit(["y4k_x_w40": alignment]))
        XCTAssertThrowsError(try admit([
            "y4k_x_w40": alignment, "y4k_y_w20": "preparationFailed(\"could not allocate offline pixel buffer\")"
        ])) { error in
            XCTAssertTrue("\(error)".contains("y4k_y_w20"), "\(error)")
            XCTAssertFalse("\(error)".contains("y4k_x_w40"), "\(error)")
        }
    }

    func testAnchorLabelsAndVerdictNames() {
        XCTAssertEqual(PresetStudy.anchorLabel("calibrated-v5"), "v5")
        XCTAssertEqual(PresetStudy.anchorLabel("calibrated-v6-youtube"), "v6")
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v5", wins: true), "CANDIDATE_BEATS_V5")
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v6-youtube", wins: true), "CANDIDATE_BEATS_V6")
        XCTAssertEqual(PresetStudy.verdict(anchor: "calibrated-v6-youtube", wins: false), "CANDIDATE_DOES_NOT_BEAT_V6")
        let criterion = PresetStudy.successCriterion(anchor: "calibrated-v6-youtube")
        XCTAssertTrue(criterion.contains("calibrated-v6-youtube"))
        XCTAssertTrue(criterion.contains("both yardsticks"))
        XCTAssertTrue(PresetStudy.successCriterion(anchor: "calibrated-v5").contains("below v5-youtube's and below v5-plain's"))
    }
}
