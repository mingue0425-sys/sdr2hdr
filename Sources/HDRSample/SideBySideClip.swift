import Foundation
import Metal
import simd
import HDRCore

/// Writes a side-by-side clip, off | on, as 10-bit PQ BT.2020 ProRes 4444 (4:4:4)
/// (intra-only, so the codec adds no frame-to-frame pumping of its own on a
/// near-static sky). Frames are piped as 16-bit RGB to ffmpeg, which converts
/// them with the BT.2020 matrix and tags the file PQ / BT.2020.
final class SideBySideClip {
    static let gap = 16
    let width: Int, height: Int, panelWidth: Int
    private let process = Process()
    private let input = Pipe()
    private var row: [UInt16]

    init(output: URL, panelWidth: Int, height: Int, framesPerSecond: Double) throws {
        self.panelWidth = panelWidth
        self.height = height
        width = panelWidth * 2 + Self.gap
        guard width % 2 == 0, height % 2 == 0 else {
            throw NSError(domain: "HDRSample", code: 30, userInfo: [NSLocalizedDescriptionKey: "--clip needs an even crop size"])
        }
        row = [UInt16](repeating: 0, count: width * height * 3)
        // A dead ffmpeg must make the write throw, not end HDRSample silently.
        signal(SIGPIPE, SIG_IGN)
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let logURL = output.appendingPathExtension("log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [
            "ffmpeg", "-nostdin", "-nostats", "-v", "error", "-y",
            "-f", "rawvideo", "-pix_fmt", "rgb48le", "-s", "\(width)x\(height)", "-r", String(format: "%.6f", framesPerSecond),
            "-i", "-",
            "-vf", "scale=out_color_matrix=bt2020:out_range=tv:flags=accurate_rnd+full_chroma_int,format=yuv444p10le,setparams=color_primaries=bt2020:color_trc=smpte2084:colorspace=bt2020nc:range=tv",
            "-c:v", "prores_ks", "-profile:v", "4", "-vendor", "apl0",
            "-color_primaries", "bt2020", "-color_trc", "smpte2084", "-colorspace", "bt2020nc", "-color_range", "tv",
            output.path,
        ]
        process.standardInput = input
        process.standardOutput = log
        process.standardError = log
        try process.run()
    }

    /// One frame: two read-back crops (rgba16Float, linear BT.2020, 1.0 = SDR white).
    func append(off: [Float16], on: [Float16], paperWhiteNits: (off: Float, on: Float)) throws {
        for (panel, pixels, paperWhite) in [(0, off, paperWhiteNits.off), (1, on, paperWhiteNits.on)] {
            let x0 = panel * (panelWidth + Self.gap)
            for y in 0..<height {
                for x in 0..<panelWidth {
                    let i = (y * panelWidth + x) * 4, o = (y * width + x0 + x) * 3
                    for c in 0..<3 {
                        let nits = min(max(Float(pixels[i + c]), 0) * paperWhite, 10_000)
                        row[o + c] = UInt16((HDRColorMath.pqEncode(nits: nits) * 65535).rounded())
                    }
                }
            }
        }
        try row.withUnsafeBytes { try input.fileHandleForWriting.write(contentsOf: Data($0)) }
    }

    func finish() throws {
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "HDRSample", code: 31, userInfo: [NSLocalizedDescriptionKey: "ffmpeg exited with \(process.terminationStatus); see the .log next to the clip"])
        }
    }

    /// The read-back crop as half floats.
    static func halves(_ texture: MTLTexture) -> [Float16] {
        var halves = [Float16](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(&halves, bytesPerRow: texture.width * 8,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return halves
    }
}
