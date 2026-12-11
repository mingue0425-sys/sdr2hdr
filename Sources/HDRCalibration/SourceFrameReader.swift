import CoreVideo
import Foundation

/// Decodes an SDR video with ffmpeg at its own resolution into 8-bit NV12
/// pixel buffers, tagged with the stream's colour metadata, one frame at a
/// time. Unlike the calibration proxies it never scales, and unlike the
/// player's playable-input path it never re-encodes (VP9 stays VP9 decoded):
/// the codec's block grid is the one the frames carry.
public final class SourceFrameReader {
    public let width: Int
    public let height: Int
    public let framesPerSecond: Double
    private let process: Process
    private let stdout: Pipe
    private let color: FFmpegProxyColorMetadata
    private let frameBytes: Int

    /// Frames from `startSeconds` (accurate seek) for `durationSeconds` (nil: to the end).
    public init(url: URL, startSeconds: Double = 0, durationSeconds: Double? = nil) async throws {
        guard let directory = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0 + "/ffmpeg") &&
                FileManager.default.isExecutableFile(atPath: $0 + "/ffprobe")
        }) else {
            throw CalibrationError.decodeFailed("ffmpeg/ffprobe not found")
        }
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: directory + "/ffprobe")
        probe.arguments = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height,avg_frame_rate",
                           "-of", "csv=p=0", url.path]
        let probeOut = Pipe()
        probe.standardOutput = probeOut
        try probe.run()
        let probeData = probeOut.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        let fields = String(decoding: probeData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ",").map(String.init)
        guard probe.terminationStatus == 0, fields.count >= 3, let width = Int(fields[0]), let height = Int(fields[1]),
              width > 0, height > 0, width % 2 == 0, height % 2 == 0 else {
            throw CalibrationError.decodeFailed("ffprobe could not read the size of \(url.lastPathComponent)")
        }
        let rate = fields[2].split(separator: "/").compactMap { Double($0) }
        self.width = width
        self.height = height
        framesPerSecond = rate.count == 2 && rate[1] > 0 ? rate[0] / rate[1] : (rate.first ?? 0)
        color = try await FFmpegProxyColorMetadata.resolve(
            url: url, formatDescription: nil, pixelFormat: CalibrationPixelFormat.sdrNV12)
        frameBytes = width * height + width * (height / 2)

        process = Process()
        process.executableURL = URL(fileURLWithPath: directory + "/ffmpeg")
        var arguments = ["-hide_banner", "-nostdin", "-nostats", "-loglevel", "error",
                         "-ss", String(format: "%.6f", startSeconds), "-i", url.path]
        if let durationSeconds { arguments += ["-t", String(format: "%.6f", durationSeconds)] }
        // Same size: swscale only repacks yuv420p to NV12 (and converts range if the source is full range).
        arguments += ["-an", "-vf", "scale=iw:ih:\(color.scaleOptions)", "-fps_mode", "passthrough",
                      "-pix_fmt", "nv12", "-f", "rawvideo", "pipe:1"]
        process.arguments = arguments
        stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.standardError
        try process.run()
    }

    deinit { FFmpegFrameReader.stop(process, stdout: stdout) }

    /// The next frame, or nil at the end.
    public func next() throws -> CVPixelBuffer? {
        guard let data = try FFmpegFrameReader.readExactly(stdout.fileHandleForReading, count: frameBytes) else {
            return nil
        }
        guard data.count == frameBytes else {
            throw CalibrationError.frameReadFailed("ffmpeg returned a truncated raw frame")
        }
        return try FFmpegFrameReader.makePixelBuffer(
            data: data, width: width, height: height, pixelFormat: CalibrationPixelFormat.sdrNV12, color: color)
    }
}
