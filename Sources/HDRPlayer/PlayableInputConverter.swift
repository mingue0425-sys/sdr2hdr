import AVFoundation
import CryptoKit
import Darwin
import Foundation

/// Makes an input AVFoundation can decode, preparing a copy once if needed.
///
/// YouTube serves VP9 and AV1, usually in WebM, which AVFoundation does not
/// open.
/// - VP9 on a Mac that decodes it (`SupplementalVideoDecoders`) is repackaged
///   into MP4: the same video packets, so no quality is lost and there is no
///   encode to wait for.
/// - Anything else (AV1 on this Mac, VP9 without a decoder) is converted once
///   with VideoToolbox HEVC; 10-bit sources stay 10-bit (Main10, P010).
/// Colour tags are kept either way. The copy goes into `cacheDirectory` and is
/// reused while the source's path, size and modification time are unchanged.
public struct PlayableInputConverter: Sendable {
    public let cacheDirectory: URL
    public let ffmpeg: String
    public let ffprobe: String
    /// Whether VP9 is repackaged instead of converted.
    public let vp9Decodable: Bool

    public init?(cacheDirectory: URL, vp9Decodable: Bool = SupplementalVideoDecoders.vp9IsDecodable) {
        guard let directory = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0 + "/ffmpeg") &&
                FileManager.default.isExecutableFile(atPath: $0 + "/ffprobe")
        }) else { return nil }
        self.cacheDirectory = cacheDirectory
        self.ffmpeg = directory + "/ffmpeg"
        self.ffprobe = directory + "/ffprobe"
        self.vp9Decodable = vp9Decodable
    }

    /// `<directory of the executable>/../converted`, so a checkout's
    /// `.build/release/HDRPlayer` writes to `.build/converted`. Inside an app
    /// bundle (which must not change) it is `.build/converted` next to the app
    /// when that folder exists, else `HDRPlayer-converted` next to the app.
    public static func defaultCacheDirectory(executable: URL? = Bundle.main.executableURL) -> URL {
        let base = executable?.resolvingSymlinksInPath().deletingLastPathComponent()
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let contents = base.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        if base.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", app.pathExtension == "app" {
            let parent = app.deletingLastPathComponent()
            let build = parent.appendingPathComponent(".build", isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: build.path, isDirectory: &isDirectory), isDirectory.boolValue {
                return build.appendingPathComponent("converted", isDirectory: true)
            }
            return parent.appendingPathComponent("HDRPlayer-converted", isDirectory: true)
        }
        return contents.appendingPathComponent("converted", isDirectory: true)
    }

    public enum Outcome: Equatable, Sendable {
        case decodable
        case reused(URL)
        case converted(URL)

        public var url: URL? {
            switch self {
            case .decodable: return nil
            case .reused(let url), .converted(let url): return url
            }
        }

        /// True when the file to play is a re-encoded copy, whose block grid
        /// is the re-encoder's (see `isReencodedCopy`).
        public var isReencoded: Bool { url.map(PlayableInputConverter.isReencodedCopy) ?? false }
    }

    /// Returns `.decodable` for inputs AVFoundation can decode, otherwise the
    /// converted file. `progress` receives a fraction in 0...1.
    public func prepare(_ url: URL, progress: @Sendable (Double) -> Void = { _ in }) async throws -> Outcome {
        // Images go to the engine directly (StillImageSource), never to ffmpeg.
        if StillImageSource.isImage(url) { return .decodable }
        guard try await Self.isDecodable(url) == false else { return .decodable }
        let repackage = vp9Decodable && videoCodec(url) == "vp9"
        let converted = try convertedURL(for: url)
        let repackaged = try repackagedURL(for: url)
        // An HEVC copy made before VP9 was played directly is as good; use it.
        for existing in (repackage ? [repackaged, converted] : [converted])
        where FileManager.default.fileExists(atPath: existing.path) {
            if try await Self.isDecodable(existing) == true { return .reused(existing) }
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        let duration = probeDuration(url)
        if repackage {
            let partial = cacheDirectory.appendingPathComponent(".\(repackaged.lastPathComponent).\(UUID().uuidString).partial.mp4")
            defer { try? FileManager.default.removeItem(at: partial) }
            // A stream ffmpeg cannot copy into MP4, or one the decoder
            // refuses, falls through to the conversion.
            let copied: Bool
            do {
                try run(repackageArguments(input: url, output: partial), duration: duration, progress: progress)
                copied = true
            } catch PlayableInputError.conversionFailed(let reason) {
                fputs("\nHDRPlayer: repackaging failed (\(reason)); converting instead\n", stderr)
                copied = false
            }
            if copied, try await Self.isDecodable(partial) == true {
                try move(partial, to: repackaged)
                return .converted(repackaged)
            }
        }
        let partial = cacheDirectory.appendingPathComponent(".\(converted.lastPathComponent).\(UUID().uuidString).partial.mov")
        defer { try? FileManager.default.removeItem(at: partial) }
        try run(arguments(input: url, output: partial, tenBit: isTenBit(url)), duration: duration, progress: progress)
        guard try await Self.isDecodable(partial) == true else {
            throw PlayableInputError.conversionFailed("the converted file is still not decodable")
        }
        try move(partial, to: converted)
        return .converted(converted)
    }

    private func move(_ partial: URL, to output: URL) throws {
        guard rename(partial.path, output.path) == 0 else {
            throw PlayableInputError.conversionFailed("could not move the prepared file into \(cacheDirectory.path)")
        }
    }

    /// Blocking form for the command-line entry point, before the app runs.
    /// Prints progress to stderr and returns the URL to play.
    public func prepareForPlayback(_ url: URL) throws -> URL {
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached { [self] in
            do {
                let lastPercent = PercentPrinter(name: url.lastPathComponent)
                box.result = .success(try await prepare(url) { lastPercent.update($0) })
            } catch {
                box.result = .failure(error)
            }
            semaphore.signal()
        }
        semaphore.wait()
        let outcome = try box.result!.get()
        switch outcome {
        case .decodable:
            return url
        case .reused(let converted):
            fputs("HDRPlayer: using the prepared copy \(converted.path)\n", stderr)
            return converted
        case .converted(let converted):
            fputs("\nHDRPlayer: prepared \(converted.path)\n", stderr)
            return converted
        }
    }

    /// False when AVFoundation cannot open the container (WebM, the yt-dlp
    /// default) or cannot decode its video; nil when it opens a file without
    /// video. VP9 counts as decodable where the system decoder exists.
    static func isDecodable(_ url: URL) async throws -> Bool? {
        _ = SupplementalVideoDecoders.vp9IsDecodable
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PlayableInputError.conversionFailed("no such file: \(url.path)")
        }
        do {
            guard let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .video).first else { return nil }
            return try await track.load(.isDecodable)
        } catch {
            return false
        }
    }

    /// Suffix of the HEVC conversions (`convertedURL`).
    public static let reencodedSuffix = "-hevc.mov"

    /// True for an HEVC conversion made here (AV1, or VP9 without a decoder;
    /// an older copy is also reused after VP9 became decodable). Its blocks
    /// are the re-encoder's and an 8-bit source stays 8-bit, so the SDR luma
    /// deblock, which follows the decoded frame's grid, is turned off for it
    /// (`HDRProcessor.sdrDeblockAllowed`). A repackaged VP9 keeps its packets.
    public static func isReencodedCopy(_ url: URL) -> Bool {
        url.lastPathComponent.hasSuffix(reencodedSuffix)
    }

    /// Where the HEVC conversion of `url` goes.
    func convertedURL(for url: URL) throws -> URL {
        try cacheURL(for: url, suffix: Self.reencodedSuffix)
    }

    /// Where the repackaged VP9 of `url` goes.
    func repackagedURL(for url: URL) throws -> URL {
        try cacheURL(for: url, suffix: "-vp9.mp4")
    }

    private func cacheURL(for url: URL, suffix: String) throws -> URL {
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw PlayableInputError.conversionFailed("cannot read \(url.path)") }
        let identity = "\(url.standardizedFileURL.path)|\(info.st_size)|\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        let key = SHA256.hash(data: Data(identity.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appendingPathComponent("\(url.deletingPathExtension().lastPathComponent)-\(key)\(suffix)")
    }

    /// Video copied as it is into MP4; audio to AAC, which MP4 players expect.
    func repackageArguments(input: URL, output: URL) -> [String] {
        ["-hide_banner", "-nostdin", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-y",
         "-i", input.path, "-map", "0:v:0", "-map", "0:a?",
         "-c:v", "copy", "-c:a", "aac", "-movflags", "+faststart", output.path]
    }

    func arguments(input: URL, output: URL, tenBit: Bool) -> [String] {
        ["-hide_banner", "-nostdin", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-y",
         "-i", input.path, "-map", "0:v:0", "-map", "0:a?",
         "-c:v", "hevc_videotoolbox", "-q:v", "75", "-tag:v", "hvc1"]
            + (tenBit ? ["-profile:v", "main10", "-pix_fmt", "p010le"] : [])
            + ["-c:a", "aac", output.path]
    }

    func probeDuration(_ url: URL) -> Double {
        Double(probe(url, ["-show_entries", "format=duration"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    func videoCodec(_ url: URL) -> String {
        probe(url, ["-select_streams", "v:0", "-show_entries", "stream=codec_name"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func isTenBit(_ url: URL) -> Bool {
        let format = probe(url, ["-select_streams", "v:0", "-show_entries", "stream=pix_fmt"])
        return format.contains("10le") || format.contains("10be") || format.contains("p010")
    }

    private func probe(_ url: URL, _ entries: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = ["-v", "error"] + entries + ["-of", "csv=p=0", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return "" }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return output
    }

    private func run(_ arguments: [String], duration: Double, progress: (Double) -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = arguments
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        let errorText = ErrorCollector(errors.fileHandleForReading)
        try process.run()
        // -progress writes key=value lines; out_time_us is the position written.
        var pending = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 4096), !chunk.isEmpty {
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...newline)
                if line.hasPrefix("out_time_us="), duration > 0, let micros = Double(line.dropFirst(12)) {
                    progress(min(max(micros / 1e6 / duration, 0), 1))
                }
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let tail = errorText.finish().split(separator: "\n").suffix(3).joined(separator: " / ")
            throw PlayableInputError.conversionFailed("ffmpeg exited with \(process.terminationStatus): \(tail)")
        }
        progress(1)
    }
}

public enum PlayableInputError: Error, LocalizedError, Equatable {
    case conversionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .conversionFailed(let reason): return "could not convert the input for AVFoundation: \(reason)"
        }
    }
}

/// Drains a pipe in the background so ffmpeg never blocks on stderr.
private final class ErrorCollector: @unchecked Sendable {
    private var data = Data()
    private let done = DispatchSemaphore(value: 0)

    init(_ handle: FileHandle) {
        DispatchQueue.global(qos: .utility).async { [self] in
            data = handle.readDataToEndOfFile()
            done.signal()
        }
    }

    func finish() -> String {
        done.wait()
        return String(decoding: data, as: UTF8.self)
    }
}

private final class ResultBox: @unchecked Sendable {
    var result: Result<PlayableInputConverter.Outcome, Error>?
}

/// Prints whole-percent progress on one terminal line.
private final class PercentPrinter: @unchecked Sendable {
    private let name: String
    private let lock = NSLock()
    private var last = -1

    init(name: String) { self.name = name }

    func update(_ fraction: Double) {
        let percent = Int(fraction * 100)
        lock.lock()
        defer { lock.unlock() }
        guard percent != last else { return }
        last = percent
        fputs("\rHDRPlayer: AVFoundation cannot decode \(name); preparing a playable copy once... \(percent)%", stderr)
    }
}
