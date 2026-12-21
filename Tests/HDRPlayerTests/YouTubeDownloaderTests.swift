import Foundation
import XCTest
@testable import HDRPlayerKit

final class YouTubeDownloaderTests: XCTestCase {
    func testVideoIDsAreRecognizedInEveryLinkForm() {
        let id = "jNQXAC9IVRw"
        for link in [
            "https://www.youtube.com/watch?v=\(id)",
            "https://www.youtube.com/watch?v=\(id)&t=42s&list=PL123",
            "https://youtube.com/watch?feature=share&v=\(id)",
            "https://m.youtube.com/watch?v=\(id)",
            "https://music.youtube.com/watch?v=\(id)",
            "https://youtu.be/\(id)?si=abc",
            "https://www.youtube.com/shorts/\(id)",
            "https://www.youtube.com/live/\(id)",
            "https://www.youtube.com/embed/\(id)",
            "https://www.youtube-nocookie.com/embed/\(id)",
            "youtu.be/\(id)",
            "  www.youtube.com/watch?v=\(id)\n"
        ] {
            XCTAssertEqual(YouTubeLink.videoID(from: link), id, link)
        }
        for link in [
            "https://www.youtube.com/", "https://www.youtube.com/watch?v=short", "https://www.youtube.com/@channel",
            "https://www.youtube.com/playlist?list=PL123", "https://example.com/watch?v=\(id)",
            "https://notyoutube.com/watch?v=\(id)", "/Users/me/video.mp4", ""
        ] {
            XCTAssertNil(YouTubeLink.videoID(from: link), link)
        }
        XCTAssertNil(YouTubeLink.videoID(from: URL(fileURLWithPath: "/tmp/youtu.be/\(id)")), "file URLs are never links")
    }

    func testSafariHandoffCarriesTheLink() throws {
        let link = "https://www.youtube.com/watch?v=jNQXAC9IVRw&t=5"
        var components = URLComponents(string: "hdrplayer://open")!
        components.queryItems = [URLQueryItem(name: "url", value: link)]
        let target = try XCTUnwrap(YouTubeLink.handoffTarget(components.url!))
        XCTAssertEqual(YouTubeLink.videoID(from: target), "jNQXAC9IVRw")
        XCTAssertNil(YouTubeLink.handoffTarget(URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!))
        XCTAssertTrue(YouTubeLink.bookmarklet.hasPrefix("javascript:"))
        XCTAssertTrue(YouTubeLink.bookmarklet.contains("hdrplayer://open?url="))
        XCTAssertTrue(SafariButtonPage.html.contains("hdrplayer://open?url="))
    }

    func testCommandLineAcceptsALink() throws {
        let options = try PlayerOptions.parse(arguments: ["HDRPlayer", "https://youtu.be/jNQXAC9IVRw"])
        XCTAssertEqual(options.inputURL.flatMap(YouTubeLink.videoID(from:)), "jNQXAC9IVRw")
        let file = try PlayerOptions.parse(arguments: ["HDRPlayer", "movie.mp4"])
        XCTAssertEqual(file.inputURL?.isFileURL, true)
    }

    func testProgressWeightsVideoThenAudio() {
        let tracker = DownloadProgressTracker()
        XCTAssertNil(tracker.consume("[download] Destination: x.f137.mp4"))
        XCTAssertEqual(tracker.consume("HDRPROGRESS  50.0% 137")!, 0.45, accuracy: 1e-9)
        XCTAssertEqual(tracker.consume("HDRPROGRESS 100.0% 137")!, 0.9, accuracy: 1e-9)
        XCTAssertEqual(tracker.consume("HDRPROGRESS  50.0% 140")!, 0.95, accuracy: 1e-9)
        XCTAssertEqual(tracker.consume("HDRPROGRESS 100.0% 140")!, 1.0, accuracy: 1e-9)
        XCTAssertNil(tracker.consume("HDRPROGRESS   N/A 140"))
    }

    func testErrorsAreExplained() {
        XCTAssertEqual(YouTubeDownloadError.from(stderr: "ERROR: [youtube] x: Sign in to confirm you’re not a bot.", status: 1), .botCheck)
        XCTAssertEqual(YouTubeDownloadError.from(stderr: "ERROR: [youtube] x: Video unavailable", status: 1), .unavailable)
        XCTAssertEqual(YouTubeDownloadError.from(stderr: "ERROR: [youtube] x: Private video", status: 1), .unavailable)
        XCTAssertEqual(YouTubeDownloadError.from(stderr: "WARNING: a\nERROR: something else", status: 1), .failed("ERROR: something else"))
        XCTAssertEqual(YouTubeDownloadError.from(stderr: "", status: 2), .failed("yt-dlp exited with 2"))
    }

    func testCacheSitsNextToConvertedFiles() {
        let checkout = URL(fileURLWithPath: "/repo/.build/release/HDRPlayer")
        XCTAssertEqual(YouTubeDownloader.defaultCacheDirectory(executable: checkout).path, "/repo/.build/youtube")
    }

    func testArgumentsNeverReadCookies() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        guard let downloader = YouTubeDownloader(cacheDirectory: root) else {
            throw XCTSkip("yt-dlp or ffmpeg is not installed")
        }
        let arguments = downloader.arguments(id: "jNQXAC9IVRw", workDirectory: root)
        XCTAssertTrue(arguments.contains("--no-cookies"))
        XCTAssertTrue(arguments.contains("--no-cookies-from-browser"))
        XCTAssertFalse(arguments.contains { $0.contains("cookies-from-browser") && $0 != "--no-cookies-from-browser" })
        XCTAssertTrue(arguments.contains("--no-playlist"))
        XCTAssertEqual(arguments.last, "https://www.youtube.com/watch?v=jNQXAC9IVRw")
        XCTAssertEqual(arguments[arguments.firstIndex(of: "--ffmpeg-location")! + 1], downloader.ffmpegDirectory)
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-f")! + 1], YouTubeDownloader.formatSelector)
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-S")! + 1],
                       YouTubeDownloader.formatSort(vp9Decodable: downloader.vp9Decodable))
    }

    /// A portrait video is 1080x1920 or 1440x2560: a limit on the height
    /// (the first rule) left only 480x854 for it. The limit is on the short
    /// side, which is what yt-dlp's `res` sorts by.
    func testFormatChoiceLimitsTheShortSideNotTheHeight() {
        XCTAssertFalse(YouTubeDownloader.formatSelector.contains("height"))
        XCTAssertTrue(YouTubeDownloader.formatSort(vp9Decodable: true).hasPrefix("res:1440,"))
        XCTAssertTrue(YouTubeDownloader.formatSort(vp9Decodable: false).hasPrefix("res:1080,"))
    }

    /// VP9 where this Mac decodes it (YouTube has no H.264 above 1080p),
    /// H.264 otherwise; always the SDR rendition, never AV1 by choice, and a
    /// direct download before a segmented one of the same quality.
    func testFormatChoicePrefersWhatThisMacDecodes() {
        XCTAssertEqual(YouTubeDownloader.formatSort(vp9Decodable: true), "res:1440,fps:60,vcodec:vp9,proto")
        XCTAssertEqual(YouTubeDownloader.formatSort(vp9Decodable: false), "res:1080,fps:60,vcodec:h264,proto")
        let alternatives = YouTubeDownloader.formatSelector.split(separator: "/").map(String.init)
        XCTAssertEqual(alternatives.first, "bv*[dynamic_range=SDR][vcodec!^=av01]+ba[ext=m4a]")
        XCTAssertEqual(alternatives.last, "b", "anything rather than nothing")
    }

    func testAFinishedDownloadIsReusedWithoutTheNetwork() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        guard let downloader = YouTubeDownloader(cacheDirectory: root) else {
            throw XCTSkip("yt-dlp or ffmpeg is not installed")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("jNQXAC9IVRw-q2.mp4"))
        try "Me at the zoo\n".write(to: root.appendingPathComponent("jNQXAC9IVRw.title.txt"), atomically: true, encoding: .utf8)
        let download = try await downloader.download(id: "jNQXAC9IVRw")
        XCTAssertEqual(download.title, "Me at the zoo")
        XCTAssertEqual(download.url.lastPathComponent, "jNQXAC9IVRw-q2.mp4")
        do {
            _ = try await downloader.download(id: "bad")
            XCTFail("an invalid ID must not reach yt-dlp")
        } catch {
            XCTAssertEqual(error as? YouTubeDownloadError, .invalidLink("bad"))
        }
    }

    /// A file the first rule downloaded (`<id>.mp4`, H.264 capped by height,
    /// 480x854 for a portrait video) is not served as the new download.
    func testADownloadFromTheFirstRuleIsNotReused() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        guard let downloader = YouTubeDownloader(cacheDirectory: root) else {
            throw XCTSkip("yt-dlp or ffmpeg is not installed")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = root.appendingPathComponent("jNQXAC9IVRw.mp4")
        try Data("x".utf8).write(to: old)
        XCTAssertNil(downloader.cachedDownload(id: "jNQXAC9IVRw"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path), "the old file is left alone")
    }

    /// Opt-in (network): HDR_YOUTUBE_NETWORK_TEST=1. What yt-dlp picks for a
    /// portrait 4K60 upload and a landscape HDR upload, without downloading.
    func testRealFormatChoice() throws {
        guard ProcessInfo.processInfo.environment["HDR_YOUTUBE_NETWORK_TEST"] == "1" else {
            throw XCTSkip("set HDR_YOUTUBE_NETWORK_TEST=1 to query YouTube")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        let downloader = try XCTUnwrap(YouTubeDownloader(cacheDirectory: root))
        func choice(_ id: String, vp9: Bool) throws -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: downloader.ytDLP)
            process.arguments = ["--no-playlist", "--no-cookies", "--no-warnings", "-f", YouTubeDownloader.formatSelector,
                                 "-S", YouTubeDownloader.formatSort(vp9Decodable: vp9),
                                 "--print", "%(width)s %(height)s %(vcodec)s %(dynamic_range)s",
                                 "--", "https://www.youtube.com/watch?v=\(id)"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return text.split(separator: "\n").last.map { $0.split(separator: " ").map(String.init) } ?? []
        }
        // Portrait fancam, renditions up to 2160x3840; the first rule gave 480x854.
        XCTAssertEqual(try choice("-o6iP4b9BkA", vp9: true), ["1440", "2560", "vp9", "SDR"])
        let h264 = try choice("-o6iP4b9BkA", vp9: false)
        XCTAssertEqual(Array(h264.prefix(2)), ["1080", "1920"])
        XCTAssertTrue(h264.dropFirst(2).first?.hasPrefix("avc1") == true, "\(h264)")
        // Landscape K-Choreo HLG upload: the SDR rendition, not the HDR one.
        XCTAssertEqual(try choice("xWyeg5qYL2I", vp9: true), ["2560", "1350", "vp9", "SDR"])
    }

    /// Opt-in (network): HDR_YOUTUBE_NETWORK_TEST=1.
    func testRealDownloadIsPlayable() async throws {
        guard ProcessInfo.processInfo.environment["HDR_YOUTUBE_NETWORK_TEST"] == "1" else {
            throw XCTSkip("set HDR_YOUTUBE_NETWORK_TEST=1 to download from YouTube")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let downloader = try XCTUnwrap(YouTubeDownloader(cacheDirectory: root))
        let fractions = FractionLog()
        let download = try await downloader.download(id: "jNQXAC9IVRw") { fractions.append($0) }
        XCTAssertEqual(download.title, "Me at the zoo")
        XCTAssertEqual(fractions.values.last, 1)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".partial") }
        XCTAssertEqual(leftovers, [])
        let decodable = try await PlayableInputConverter.isDecodable(download.url)
        XCTAssertEqual(decodable, true, "plays without conversion")
    }

    func testParseSourceHasHDRDistinguishesNativeSDRFromHDRUploads() throws {
        XCTAssertEqual(YouTubeDownloader.parseSourceHasHDR(Data("[\"SDR\", null, \"SDR\"]".utf8)), false)
        XCTAssertEqual(YouTubeDownloader.parseSourceHasHDR(Data("[\"SDR\", null, \"HLG\", \"HDR10\"]".utf8)), true)
        XCTAssertEqual(YouTubeDownloader.parseSourceHasHDR(Data("[\"DV\", \"SDR\"]".utf8)), true)
        XCTAssertNil(YouTubeDownloader.parseSourceHasHDR(Data("[null, \"\", \"None\"]".utf8)))
        XCTAssertNil(YouTubeDownloader.parseSourceHasHDR(Data("not-json".utf8)))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hdr-yt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        guard let downloader = YouTubeDownloader(cacheDirectory: root) else {
            throw XCTSkip("yt-dlp or ffmpeg is not installed")
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("jNQXAC9IVRw-q2.mp4"))
        XCTAssertNil(downloader.cachedDownload(id: "jNQXAC9IVRw")?.sourceHasHDR)

        try Data("[\"SDR\", null]".utf8).write(to: root.appendingPathComponent("jNQXAC9IVRw.ranges.json"))
        XCTAssertEqual(downloader.cachedDownload(id: "jNQXAC9IVRw")?.sourceHasHDR, false)

        try Data("[\"SDR\", \"HLG\"]".utf8).write(to: root.appendingPathComponent("jNQXAC9IVRw.ranges.json"))
        XCTAssertEqual(downloader.cachedDownload(id: "jNQXAC9IVRw")?.sourceHasHDR, true)
    }
}

private final class FractionLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Double] = []
    var values: [Double] { lock.withLock { stored } }
    func append(_ value: Double) { lock.withLock { stored.append(value) } }
}
