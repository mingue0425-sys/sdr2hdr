import AVFoundation
import Foundation
import HDRCore
import simd
import XCTest
@testable import HDRPlayerKit

final class PlayableInputConverterTests: XCTestCase {
    /// VP9 this Mac decodes is repackaged (WebM to MP4): the same video
    /// packets, no second encode, no wait.
    func testVP9IsRepackagedWithoutReencoding() async throws {
        guard SupplementalVideoDecoders.vp9IsDecodable else { throw XCTSkip("this Mac has no VP9 decoder") }
        try await withConverter(vp9Decodable: true) { converter, root in
            let sdr = root.appendingPathComponent("sdr.webm")
            try encode(converter, sdr, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p", color: ("bt709", "bt709", "bt709"), size: "640x360")
            let fractions = FractionLog()
            let first = try await converter.prepare(sdr) { fractions.append($0) }
            guard case .converted(let output) = first else { return XCTFail("expected a repackaged file, got \(first)") }
            XCTAssertEqual(fractions.values.last, 1)
            XCTAssertEqual(output.pathExtension, "mp4")
            XCTAssertEqual(try probe(converter, output), "vp9,yuv420p,tv,bt709,bt709,bt709")
            XCTAssertEqual(try videoPacketHash(converter, output), try videoPacketHash(converter, sdr))
            let isDecodable = try await PlayableInputConverter.isDecodable(output)
            XCTAssertEqual(isDecodable, true)
            let second = try await converter.prepare(sdr)
            XCTAssertEqual(second, .reused(output))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: converter.cacheDirectory.path), [output.lastPathComponent],
                           "no partial files are left behind")
            let decodable = try await converter.prepare(output)
            XCTAssertEqual(decodable, .decodable)
        }
    }

    func testTenBitHLGVP9IsRepackagedAsTenBitHLG() async throws {
        guard SupplementalVideoDecoders.vp9IsDecodable else { throw XCTSkip("this Mac has no VP9 decoder") }
        try await withConverter(vp9Decodable: true) { converter, root in
            let hlg = root.appendingPathComponent("hlg.webm")
            try encode(converter, hlg, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p10le", color: ("bt2020", "arib-std-b67", "bt2020nc"), size: "640x360")
            let outcome = try await converter.prepare(hlg)
            let output = try XCTUnwrap(outcome.url)
            XCTAssertEqual(try probe(converter, output), "vp9,yuv420p10le,tv,bt2020nc,arib-std-b67,bt2020")
            let isDecodable = try await PlayableInputConverter.isDecodable(output)
            XCTAssertEqual(isDecodable, true)
        }
    }

    /// An HEVC copy made before VP9 was played directly is still used.
    func testAnEarlierHEVCConversionIsReused() async throws {
        guard SupplementalVideoDecoders.vp9IsDecodable else { throw XCTSkip("this Mac has no VP9 decoder") }
        try await withConverter(vp9Decodable: false) { earlier, root in
            let sdr = root.appendingPathComponent("sdr.webm")
            try encode(earlier, sdr, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p", color: ("bt709", "bt709", "bt709"), size: "640x360")
            let first = try await earlier.prepare(sdr)
            let hevc = try XCTUnwrap(first.url)
            XCTAssertEqual(hevc.pathExtension, "mov")
            let now = try XCTUnwrap(PlayableInputConverter(cacheDirectory: earlier.cacheDirectory, vp9Decodable: true))
            let outcome = try await now.prepare(sdr)
            XCTAssertEqual(outcome, .reused(hevc))
        }
    }

    /// Without a VP9 decoder the input is converted to HEVC, as before.
    func testVP9IsConvertedOnceKeepingTagsAndHEVCIsLeftAlone() async throws {
        try await withConverter(vp9Decodable: false) { converter, root in
            let sdr = root.appendingPathComponent("sdr.webm")
            try encode(converter, sdr, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p", color: ("bt709", "bt709", "bt709"))
            let fractions = FractionLog()
            let first = try await converter.prepare(sdr) { fractions.append($0) }
            guard case .converted(let output) = first else { return XCTFail("expected a conversion, got \(first)") }
            XCTAssertEqual(fractions.values.last, 1)
            XCTAssertEqual(try probe(converter, output), "hevc,yuv420p,tv,bt709,bt709,bt709")
            let isDecodable = try await PlayableInputConverter.isDecodable(output)
            XCTAssertEqual(isDecodable, true)
            let second = try await converter.prepare(sdr)
            XCTAssertEqual(second, .reused(output))
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: converter.cacheDirectory.path), [output.lastPathComponent],
                           "no partial files are left behind")
            let decodable = try await converter.prepare(output)
            XCTAssertEqual(decodable, .decodable)

            // New bytes at the same path get a new conversion.
            try encode(converter, sdr, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p", color: ("bt709", "bt709", "bt709"), pattern: "smptebars")
            let third = try await converter.prepare(sdr)
            guard case .converted(let changed) = third else { return XCTFail("expected a new conversion, got \(third)") }
            XCTAssertNotEqual(changed, output)
        }
    }

    func testTenBitHLGStaysTenBitHLG() async throws {
        try await withConverter(vp9Decodable: false) { converter, root in
            let hlg = root.appendingPathComponent("hlg.webm")
            try encode(converter, hlg, codec: ["-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8"],
                       format: "yuv420p10le", color: ("bt2020", "arib-std-b67", "bt2020nc"))
            let outcome = try await converter.prepare(hlg)
            let output = try XCTUnwrap(outcome.url)
            XCTAssertEqual(try probe(converter, output), "hevc,yuv420p10le,tv,bt2020nc,arib-std-b67,bt2020")
        }
    }

    func testDefaultCacheDirectorySitsBesideTheBuildProducts() {
        let executable = URL(fileURLWithPath: "/repo/.build/release/HDRPlayer")
        XCTAssertEqual(PlayableInputConverter.defaultCacheDirectory(executable: executable).path, "/repo/.build/converted")
    }

    func testAppBundlesNeverConvertIntoTheirOwnBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-app-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("HDRPlayer.app/Contents/MacOS/HDRPlayer")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        XCTAssertEqual(PlayableInputConverter.defaultCacheDirectory(executable: executable).lastPathComponent, "HDRPlayer-converted")
        try FileManager.default.createDirectory(at: root.appendingPathComponent(".build"), withIntermediateDirectories: true)
        let inCheckout = PlayableInputConverter.defaultCacheDirectory(executable: executable)
        XCTAssertEqual(inCheckout.deletingLastPathComponent().lastPathComponent, ".build")
        XCTAssertEqual(inCheckout.lastPathComponent, "converted")
    }

    func testAreaHighlightsOption() throws {
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
        XCTAssertEqual(defaults.areaHighlights, .on)
        XCTAssertEqual(try defaults.baseConfiguration().highlightAreaAwareness, 1)
        XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "weak"])
            .baseConfiguration().highlightAreaAwareness, 0.5)
        XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "off"])
            .baseConfiguration().highlightAreaAwareness, 0)
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights", "max"]))
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--area-highlights"]))
        XCTAssertEqual(HDRAreaHighlights.allCases.map(\.strength), [0, 0.5, 1])
    }

    /// O shows the source as plain SDR: the standard decode, no expansion,
    /// nothing above SDR white; leaving it restores the converted picture.
    func testSDROriginalIsThePlainDecodedPicture() throws {
        var options = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
        let converted = try options.baseConfiguration()
        XCTAssertGreaterThan(HDRReference.process(signalRGB: SIMD3(repeating: 1), configuration: converted).y, 1.2)
        options.showsSDROriginal = true
        let original = try options.baseConfiguration()
        for v: Float in [0.0, 0.03, 0.2, 0.5, 0.9, 1.0] {
            let out = HDRReference.process(signalRGB: SIMD3(repeating: v), configuration: original)
            XCTAssertEqual(out.y, HDRColorMath.inverseTransfer(v, function: .bt709), accuracy: 1e-4, "\(v)")
            XCTAssertLessThanOrEqual(out.y, 1.0001)
        }
        // A saturated colour is not pushed past SDR white either.
        let red = HDRReference.process(signalRGB: SIMD3(1, 0.1, 0.1), configuration: original)
        XCTAssertLessThanOrEqual(max(red.x, max(red.y, red.z)), 1.0001)
        options.showsSDROriginal = false
        XCTAssertEqual(try options.baseConfiguration(), converted)
    }

    /// Changing any setting while the SDR original is shown ends that view
    /// and applies the change to the converted picture.
    func testSettingChangeLeavesSDROriginal() throws {
        var shown = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
        shown.showsSDROriginal = true
        let changes: [(String, (inout PlayerOptions) -> Void, (HDRConfiguration) -> Bool)] = [
            ("area", { $0.areaHighlights = .weak }, { $0.highlightAreaAwareness == 0.5 }),
            ("skin", { $0.skinProtection = .off }, { $0.skinHighlightProtection == 0 }),
            ("decode", { $0.sdrTransferInterpretation = .bt709InverseOETFSceneLinear },
             { $0.sdrTransferInterpretation == .bt709InverseOETFSceneLinear }),
            ("preset", { $0.preset = "calibrated-v4" }, { _ in true })
        ]
        for (name, change, holds) in changes {
            let next = shown.applying(change)
            XCTAssertFalse(next.showsSDROriginal, name)
            let configuration = try next.baseConfiguration()
            XCTAssertGreaterThan(configuration.highlightStrength, 0, name)
            XCTAssertTrue(holds(configuration), name)
        }
        XCTAssertTrue(shown.showsSDROriginal, "applying returns a copy")
    }

    func testUpscaleOptionAndTimeFormatting() throws {
        XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"]).upscale, .auto)
        XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--upscale", "2x"]).upscale, .x2)
        XCTAssertEqual(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--upscale", "off"]).upscale, .off)
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--upscale", "4x"]))
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov"])
        // Off by default since calibrated-v6-youtube became the player default (still so under v10).
        XCTAssertEqual(defaults.skinProtection, .off)
        XCTAssertEqual(try defaults.baseConfiguration().skinHighlightProtection, 0)
        let on = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--skin-protection", "on"])
        XCTAssertEqual(try on.baseConfiguration().skinHighlightProtection, 1)
        let weak = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--skin-protection", "weak"])
        XCTAssertEqual(try weak.baseConfiguration().skinHighlightProtection, 0.5)
        let off = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--skin-protection", "off"])
        XCTAssertEqual(try off.baseConfiguration().skinHighlightProtection, 0)
        XCTAssertThrowsError(try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.mov", "--skin-protection", "max"]))
        XCTAssertEqual(PlaybackBarView.format(0), "0:00")
        XCTAssertEqual(PlaybackBarView.format(65.9), "1:05")
        XCTAssertEqual(PlaybackBarView.format(3_725), "1:02:05")
        XCTAssertEqual(PlaybackBarView.format(.nan), "0:00")
    }

    func testConversionOptionsParse() throws {
        let defaults = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.webm"])
        XCTAssertTrue(defaults.convertUndecodable)
        XCTAssertNil(defaults.convertDirectory)
        let off = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.webm", "--no-convert"])
        XCTAssertFalse(off.convertUndecodable)
        let directory = try PlayerOptions.parse(arguments: ["HDRPlayer", "/tmp/a.webm", "--convert-dir", "/tmp/conv"])
        XCTAssertEqual(directory.convertDirectory?.path, "/tmp/conv")
        XCTAssertTrue(PlayerOptions.usage.contains("--convert-dir"))
    }

    // MARK: - Helpers

    private func withConverter(
        vp9Decodable: Bool, _ body: (PlayableInputConverter, URL) async throws -> Void
    ) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-convert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        guard let converter = PlayableInputConverter(
            cacheDirectory: root.appendingPathComponent("converted"), vp9Decodable: vp9Decodable
        ) else {
            throw XCTSkip("ffmpeg and ffprobe are required")
        }
        try await body(converter, root)
    }

    private func encode(
        _ converter: PlayableInputConverter, _ url: URL, codec: [String], format: String,
        color: (String, String, String), pattern: String = "testsrc2", size: String = "128x72"
    ) throws {
        let status = run(converter.ffmpeg, [
            "-hide_banner", "-nostdin", "-loglevel", "error", "-y",
            "-f", "lavfi", "-i", "\(pattern)=s=\(size):r=30:d=0.5",
            "-f", "lavfi", "-i", "sine=d=0.5",
            "-vf", "format=\(format),setparams=range=tv:color_primaries=\(color.0):color_trc=\(color.1):colorspace=\(color.2)",
        ] + codec + [
            "-pix_fmt", format, "-color_range", "tv", "-color_primaries", color.0,
            "-color_trc", color.1, "-colorspace", color.2, "-c:a", "libopus", "-shortest", url.path
        ]).status
        guard status == 0 else { throw XCTSkip("fixture encoding unavailable") }
    }

    private func probe(_ converter: PlayableInputConverter, _ url: URL) throws -> String {
        let result = run(converter.ffprobe, [
            "-v", "error", "-select_streams", "v:0", "-show_entries",
            "stream=codec_name,pix_fmt,color_range,color_space,color_transfer,color_primaries", "-of", "csv=p=0", url.path
        ])
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// MD5 of the video packets as stored (stream copy, nothing decoded).
    private func videoPacketHash(_ converter: PlayableInputConverter, _ url: URL) throws -> String {
        let result = run(converter.ffmpeg, ["-v", "error", "-i", url.path, "-map", "0:v:0", "-c", "copy", "-f", "md5", "-"])
        let hash = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, hash.hasPrefix("MD5=") else { throw XCTSkip("packet hash unavailable") }
        return hash
    }

    private func run(_ executable: String, _ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (-1, "") }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, output)
    }
}

private final class FractionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    func append(_ value: Double) { lock.lock(); stored.append(value); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return stored }
}
