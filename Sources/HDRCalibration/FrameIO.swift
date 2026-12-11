@preconcurrency import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import HDRCore
import simd

public enum CalibrationPixelFormat {
    public static let sdrNV12 = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    public static let hdrP010 = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
}

public struct FrameSample {
    /// Index in the original source timeline. This may be sparse when the
    /// reader uses stride sampling.
    public let index: Int
    /// Position in `FrameSequence.samples`. Never compare this with `index`.
    public let sequencePosition: Int
    public let timestamp: CMTime
    public let pixelBuffer: CVPixelBuffer
    public let descriptor: FrameDescriptor
    public let lumaGrid: [Float]

    public init(
        index: Int,
        sequencePosition: Int? = nil,
        timestamp: CMTime,
        pixelBuffer: CVPixelBuffer,
        descriptor: FrameDescriptor,
        lumaGrid: [Float]
    ) {
        self.index = index
        self.sequencePosition = sequencePosition ?? index
        self.timestamp = timestamp
        self.pixelBuffer = pixelBuffer
        self.descriptor = descriptor
        self.lumaGrid = lumaGrid
    }
}

public struct FrameSequence {
    public let url: URL
    public let pixelFormat: OSType
    public let width: Int
    public let height: Int
    public let nominalFrameRate: Double
    public let durationSeconds: Double
    public let samples: [FrameSample]
    /// Source-timeline provenance of `samples`, when the reader recorded it.
    public let temporalProvenance: FrameTemporalProvenance?

    public init(
        url: URL,
        pixelFormat: OSType,
        width: Int,
        height: Int,
        nominalFrameRate: Double,
        durationSeconds: Double,
        samples: [FrameSample],
        temporalProvenance: FrameTemporalProvenance? = nil
    ) {
        self.url = url
        self.pixelFormat = pixelFormat
        self.width = width
        self.height = height
        self.nominalFrameRate = nominalFrameRate
        self.durationSeconds = durationSeconds
        self.samples = samples
        self.temporalProvenance = temporalProvenance
    }

    /// Same metadata, no decoded samples.
    func withoutSamples() -> FrameSequence {
        FrameSequence(
            url: url, pixelFormat: pixelFormat, width: width, height: height,
            nominalFrameRate: nominalFrameRate, durationSeconds: durationSeconds,
            samples: [], temporalProvenance: temporalProvenance
        )
    }
}

public enum FrameReader {
    /// Historical uniform-grid mapping used before the source-PTS proxy. It is
    /// retained for diagnostics of old evidence only; readers no longer use it.
    static func sourceFrameIndex(
        startSeconds: Double,
        outputIndex: Int,
        outputFramesPerSecond: Double,
        sourceFramesPerSecond: Double
    ) -> Int? {
        guard startSeconds.isFinite,
              startSeconds >= 0,
              outputIndex >= 0,
              outputFramesPerSecond.isFinite,
              outputFramesPerSecond > 0,
              sourceFramesPerSecond.isFinite,
              sourceFramesPerSecond > 0 else {
            return nil
        }

        let sourceRate = max(
            sourceFramesPerSecond,
            outputFramesPerSecond
        )
        let startPosition = startSeconds * sourceRate
        let sourceStep = sourceRate / outputFramesPerSecond
        let position = startPosition + Double(outputIndex) * sourceStep

        guard position.isFinite,
              position >= 0,
              position <= Double(Int32.max) else {
            return nil
        }

        return Int(position.rounded())
    }

    private struct ValidatedVideoMetadata {
        let sourceWidth: Int
        let sourceHeight: Int
        let proxyHeight: Int
        let nominalFrameRate: Double
        let durationSeconds: Double
    }

    /// Decodes a short consecutive proxy sequence for temporal calibration.
    /// Unlike `read`, this never spreads samples across the whole asset.
    public static func readWindow(
        url: URL,
        pixelFormat: OSType,
        startSeconds: Double,
        frameCount: Int = 16,
        framesPerSecond: Double = 30,
        proxyWidth: Int = 320,
        cache: ProxyFrameCache? = ProxyFrameCache.current
    ) async throws -> FrameSequence {
        guard let cache else {
            return try await readWindowUncached(
                url: url, pixelFormat: pixelFormat, startSeconds: startSeconds,
                frameCount: frameCount, framesPerSecond: framesPerSecond, proxyWidth: proxyWidth
            )
        }
        let request = [
            "window", String(pixelFormat), String(startSeconds.bitPattern), String(frameCount),
            String(framesPerSecond.bitPattern), String(proxyWidth)
        ]
        return try await cache.sequence(source: url, request: request) {
            try await readWindowUncached(
                url: url, pixelFormat: pixelFormat, startSeconds: startSeconds,
                frameCount: frameCount, framesPerSecond: framesPerSecond, proxyWidth: proxyWidth
            )
        }
    }

    private static func readWindowUncached(
        url: URL,
        pixelFormat: OSType,
        startSeconds: Double,
        frameCount: Int,
        framesPerSecond: Double,
        proxyWidth: Int
    ) async throws -> FrameSequence {
        guard (1...512).contains(frameCount),
              (16...512).contains(proxyWidth),
              proxyWidth.isMultiple(of: 2),
              isSupported(pixelFormat: pixelFormat),
              startSeconds.isFinite,
              framesPerSecond.isFinite,
              framesPerSecond >= 0.001,
              framesPerSecond <= 1_000 else {
            throw CalibrationError.decodeFailed(
                "window decode request contains invalid or unsafe bounds"
            )
        }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw CalibrationError.decodeFailed("no video track: \(url.path)")
        }
        let duration = try await asset.load(.duration)
        let naturalSize = try await track.load(.naturalSize)
        let nominal = Double(try await track.load(.nominalFrameRate))
        let formatDescriptions = try await track.load(.formatDescriptions)
        let metadata = try validatedMetadata(
            naturalSize: naturalSize,
            nominalFrameRate: nominal,
            duration: duration,
            proxyWidth: proxyWidth,
            url: url
        )
        let sourcePosition = max(startSeconds, 0) * max(metadata.nominalFrameRate, framesPerSecond)
        guard sourcePosition.isFinite, sourcePosition <= Double(Int32.max) else {
            throw CalibrationError.decodeFailed(
                "window decode start exceeds the supported source timeline"
            )
        }
        return try await FFmpegFrameReader.read(
            url: url,
            formatDescription: formatDescriptions.first,
            pixelFormat: pixelFormat,
            maxFrames: frameCount,
            proxyWidth: proxyWidth,
            sourceWidth: metadata.sourceWidth,
            sourceHeight: metadata.sourceHeight,
            nominalFrameRate: metadata.nominalFrameRate,
            durationSeconds: metadata.durationSeconds,
            startSeconds: max(startSeconds, 0),
            samplingFPS: min(framesPerSecond, metadata.nominalFrameRate > 0 ? metadata.nominalFrameRate : framesPerSecond)
        )
    }

    public static func read(
        url: URL,
        pixelFormat: OSType,
        maxFrames: Int = 240,
        proxyWidth: Int = 320,
        cache: ProxyFrameCache? = ProxyFrameCache.current
    ) async throws -> FrameSequence {
        guard let cache else {
            return try await readUncached(url: url, pixelFormat: pixelFormat, maxFrames: maxFrames, proxyWidth: proxyWidth)
        }
        let request = ["read", String(pixelFormat), String(maxFrames), String(proxyWidth)]
        return try await cache.sequence(source: url, request: request) {
            try await readUncached(url: url, pixelFormat: pixelFormat, maxFrames: maxFrames, proxyWidth: proxyWidth)
        }
    }

    private static func readUncached(
        url: URL,
        pixelFormat: OSType,
        maxFrames: Int,
        proxyWidth: Int
    ) async throws -> FrameSequence {
        guard (1...512).contains(maxFrames),
              (16...512).contains(proxyWidth),
              proxyWidth.isMultiple(of: 2),
              isSupported(pixelFormat: pixelFormat) else {
            throw CalibrationError.decodeFailed(
                "proxy decode request contains invalid or unsafe bounds"
            )
        }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first else {
            throw CalibrationError.decodeFailed("no video track: \(url.path)")
        }
        let duration = try await asset.load(.duration)
        let naturalSize = try await track.load(.naturalSize)
        let nominalFrameRate = Double(try await track.load(.nominalFrameRate))
        let metadata = try validatedMetadata(
            naturalSize: naturalSize,
            nominalFrameRate: nominalFrameRate,
            duration: duration,
            proxyWidth: proxyWidth,
            url: url
        )
        let formatDescriptions = try await track.load(.formatDescriptions)
        let codec = formatDescriptions.first.map { fourCC(CMFormatDescriptionGetMediaSubType($0)) }
        if codec == "vp09" || codec == "av01" {
            return try await FFmpegFrameReader.read(
                url: url,
                formatDescription: formatDescriptions.first,
                pixelFormat: pixelFormat,
                maxFrames: maxFrames,
                proxyWidth: proxyWidth,
                sourceWidth: metadata.sourceWidth,
                sourceHeight: metadata.sourceHeight,
                nominalFrameRate: metadata.nominalFrameRate,
                durationSeconds: metadata.durationSeconds
            )
        }
        let estimatedFrames = metadata.nominalFrameRate > 0 && metadata.durationSeconds > 0
            ? metadata.durationSeconds * metadata.nominalFrameRate
            : Double(maxFrames)
        let strideValue = ceil(estimatedFrames / Double(maxFrames))
        guard strideValue.isFinite, strideValue <= Double(Int32.max) else {
            throw CalibrationError.decodeFailed(
                "video timeline exceeds the supported proxy sampling range"
            )
        }
        let stride = max(1, Int(strideValue))
        let settings: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: proxyWidth,
            kCVPixelBufferHeightKey as String: metadata.proxyHeight,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw CalibrationError.decodeFailed("cannot add track output: \(url.path)")
        }
        reader.add(output)
        guard reader.startReading() else {
            return try await FFmpegFrameReader.read(
                url: url,
                formatDescription: formatDescriptions.first,
                pixelFormat: pixelFormat,
                maxFrames: maxFrames,
                proxyWidth: proxyWidth,
                sourceWidth: metadata.sourceWidth,
                sourceHeight: metadata.sourceHeight,
                nominalFrameRate: metadata.nominalFrameRate,
                durationSeconds: metadata.durationSeconds
            )
        }

        var samples: [FrameSample] = []
        var frameIndex = 0
        while let sampleBuffer = output.copyNextSampleBuffer() {
            defer { frameIndex += 1 }
            guard frameIndex % stride == 0,
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { continue }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
            let grid = try OfflinePixelSampler.lumaGrid(pixelBuffer: pixelBuffer, width: 64, height: 36)
            let descriptor = FrameDescriptorBuilder.make(timestamp: timestamp, lumaGrid: grid)
            samples.append(FrameSample(
                index: frameIndex,
                sequencePosition: samples.count,
                timestamp: timestamp,
                pixelBuffer: pixelBuffer,
                descriptor: descriptor,
                lumaGrid: grid
            ))
            if samples.count >= maxFrames {
                reader.cancelReading()
                break
            }
        }
        if reader.status == .failed || samples.isEmpty {
            return try await FFmpegFrameReader.read(
                url: url,
                formatDescription: formatDescriptions.first,
                pixelFormat: pixelFormat,
                maxFrames: maxFrames,
                proxyWidth: proxyWidth,
                sourceWidth: metadata.sourceWidth,
                sourceHeight: metadata.sourceHeight,
                nominalFrameRate: metadata.nominalFrameRate,
                durationSeconds: metadata.durationSeconds
            )
        }
        let actualWidth = samples.first.map { CVPixelBufferGetWidth($0.pixelBuffer) } ?? metadata.sourceWidth
        let actualHeight = samples.first.map { CVPixelBufferGetHeight($0.pixelBuffer) } ?? metadata.sourceHeight
        let provenance = try FrameTemporalProvenance.make(
            policy: FrameTemporalProvenance.avAssetReaderPolicy,
            timestamps: samples.map(\.timestamp.seconds),
            indices: samples.map(\.index),
            isVariableFrameRate: nil
        )
        return FrameSequence(
            url: url,
            pixelFormat: pixelFormat,
            width: actualWidth,
            height: actualHeight,
            nominalFrameRate: metadata.nominalFrameRate,
            durationSeconds: metadata.durationSeconds,
            samples: samples,
            temporalProvenance: provenance
        )
    }

    private static func isSupported(pixelFormat: OSType) -> Bool {
        pixelFormat == CalibrationPixelFormat.sdrNV12 ||
            pixelFormat == CalibrationPixelFormat.hdrP010
    }

    private static func validatedMetadata(
        naturalSize: CGSize,
        nominalFrameRate: Double,
        duration: CMTime,
        proxyWidth: Int,
        url: URL
    ) throws -> ValidatedVideoMetadata {
        let durationSeconds = duration.isNumeric ? duration.seconds : 0
        guard naturalSize.width.isFinite,
              naturalSize.height.isFinite,
              naturalSize.width > 0,
              naturalSize.height > 0,
              naturalSize.width <= 65_536,
              naturalSize.height <= 65_536,
              nominalFrameRate.isFinite,
              (0...1_000).contains(nominalFrameRate),
              durationSeconds.isFinite,
              durationSeconds >= 0 else {
            throw CalibrationError.decodeFailed(
                "video metadata is invalid or unsafe: \(url.lastPathComponent)"
            )
        }

        let sourceWidth = Int(naturalSize.width.rounded())
        let sourceHeight = Int(naturalSize.height.rounded())
        let scaledHeight = Double(proxyWidth) * Double(sourceHeight) / Double(sourceWidth)
        guard scaledHeight.isFinite, scaledHeight > 0, scaledHeight <= 4_096 else {
            throw CalibrationError.decodeFailed(
                "video aspect ratio produces an unsafe proxy size: \(url.lastPathComponent)"
            )
        }
        let proxyHeight = max(2, Int(scaledHeight.rounded()) / 2 * 2)
        return ValidatedVideoMetadata(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            proxyHeight: proxyHeight,
            nominalFrameRate: nominalFrameRate,
            durationSeconds: durationSeconds
        )
    }

    private static func fourCC(_ value: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff), UInt8(value & 0xff)
        ]
        return String(bytes: bytes.map { $0 >= 32 && $0 < 127 ? $0 : 46 }, encoding: .ascii) ?? "unknown"
    }
}

/// Rawvideo has no color metadata. Preserve the source contract explicitly;
/// P010 is a storage format, not evidence that the transfer function is HLG.
struct FFmpegProxyColorMetadata {
    let primaries: String
    let transfer: String
    let matrix: String
    let gamma: NSNumber?
    let scaleOptions: String
    let isHDRReference: Bool

    init(formatDescription: CMFormatDescription?, pixelFormat: OSType) throws {
        guard let formatDescription,
              let extensions = CMFormatDescriptionGetExtensions(formatDescription) as? [String: Any] else {
            throw CalibrationError.decodeFailed("ffmpeg proxy requires explicit source color metadata")
        }
        try self.init(extensions: extensions, pixelFormat: pixelFormat)
    }

    static func resolve(url: URL, formatDescription: CMFormatDescription?, pixelFormat: OSType) async throws -> Self {
        if let color = try? Self(formatDescription: formatDescription, pixelFormat: pixelFormat) { return color }
        // If AVFoundation does not supply the needed tags, recover explicit
        // ffprobe metadata for the fallback decoder, not invented defaults.
        let metadata = try await V4MetadataProbe.probe(url: url)
        guard metadata.probeTool == "ffprobe" else {
            throw CalibrationError.decodeFailed("no complete color metadata for ffmpeg proxy")
        }
        let primaries: CFString
        switch metadata.colorPrimaries {
        case "bt709": primaries = kCVImageBufferColorPrimaries_ITU_R_709_2
        case "bt2020": primaries = kCVImageBufferColorPrimaries_ITU_R_2020
        default: throw CalibrationError.decodeFailed("unsupported ffmpeg source primaries")
        }
        let matrix: CFString
        switch metadata.matrix {
        case "bt709": matrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case "smpte170m", "bt470bg": matrix = kCVImageBufferYCbCrMatrix_ITU_R_601_4
        case "bt2020nc": matrix = kCVImageBufferYCbCrMatrix_ITU_R_2020
        default: throw CalibrationError.decodeFailed("unsupported ffmpeg source matrix")
        }
        let transfer: CFString
        var gamma: NSNumber?
        switch metadata.transfer {
        case "bt709": transfer = kCVImageBufferTransferFunction_ITU_R_709_2
        case "iec61966-2-1": transfer = kCVImageBufferTransferFunction_sRGB
        case "linear": transfer = kCVImageBufferTransferFunction_Linear
        case "gamma22": transfer = kCVImageBufferTransferFunction_UseGamma; gamma = 2.2
        case "gamma28": transfer = kCVImageBufferTransferFunction_UseGamma; gamma = 2.8
        default:
            switch ReferenceTransfer.parse(metadata.transfer) {
            case .pq: transfer = kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
            case .hlg: transfer = kCVImageBufferTransferFunction_ITU_R_2100_HLG
            case .unknown: throw CalibrationError.decodeFailed("unsupported ffmpeg source transfer")
            }
        }
        var extensions: [String: Any] = [
            kCMFormatDescriptionExtension_ColorPrimaries as String: primaries,
            kCMFormatDescriptionExtension_TransferFunction as String: transfer,
            kCMFormatDescriptionExtension_YCbCrMatrix as String: matrix
        ]
        if let gamma { extensions[kCMFormatDescriptionExtension_GammaLevel as String] = gamma }
        if metadata.colorRange == "pc" || metadata.colorRange == "tv" {
            extensions[kCMFormatDescriptionExtension_FullRangeVideo as String] = NSNumber(value: metadata.colorRange == "pc")
        }
        return try Self(extensions: extensions, pixelFormat: pixelFormat)
    }

    private init(extensions: [String: Any], pixelFormat: OSType) throws {
        guard let primaries = extensions[kCMFormatDescriptionExtension_ColorPrimaries as String] as? String,
              let transfer = extensions[kCMFormatDescriptionExtension_TransferFunction as String] as? String,
              let matrix = extensions[kCMFormatDescriptionExtension_YCbCrMatrix as String] as? String else {
            throw CalibrationError.decodeFailed("ffmpeg proxy requires explicit source color metadata")
        }
        let matrixName: String
        if matrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String { matrixName = "bt709" }
        else if matrix == kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String { matrixName = "bt601" }
        else if matrix == kCVImageBufferYCbCrMatrix_ITU_R_2020 as String { matrixName = "bt2020" }
        else { throw CalibrationError.decodeFailed("unsupported ffmpeg proxy YCbCr matrix") }
        isHDRReference = pixelFormat == CalibrationPixelFormat.hdrP010
        if isHDRReference {
            guard primaries == kCVImageBufferColorPrimaries_ITU_R_2020 as String,
                  matrixName == "bt2020", ReferenceTransfer.parse(transfer) != .unknown else {
                throw CalibrationError.unsupportedReference("proxy reference requires BT.2020 PQ or HLG")
            }
        }
        self.primaries = primaries
        self.transfer = transfer
        self.matrix = matrix
        gamma = extensions[kCMFormatDescriptionExtension_GammaLevel as String] as? NSNumber
        // Rawvideo has no range metadata.  `auto` is not a source contract:
        // it lets the decoder guess differently across codecs/platforms and
        // can turn a tag-only relabel into a numeric range error.  Require the
        // explicit CoreMedia range bit, or let resolve(url:) recover it from
        // the complete ffprobe stream metadata.
        guard let fullRange = extensions[kCMFormatDescriptionExtension_FullRangeVideo as String] as? NSNumber else {
            throw CalibrationError.decodeFailed("ffmpeg proxy requires explicit source color range")
        }
        let inputRange = fullRange.boolValue ? "pc" : "tv"
        // Both supported proxy CV pixel formats are video-range. Do the actual
        // conversion in swscale instead of merely tagging full-range raw bytes.
        scaleOptions = "in_range=\(inputRange):out_range=tv:in_color_matrix=\(matrixName):out_color_matrix=\(matrixName)"
    }

    func apply(to pixelBuffer: CVPixelBuffer) throws {
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, primaries as CFString, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, transfer as CFString, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, matrix as CFString, .shouldPropagate)
        if let gamma { CVBufferSetAttachment(pixelBuffer, kCVImageBufferGammaLevelKey, gamma, .shouldPropagate) }
        if !isHDRReference {
            _ = try HDRInputMetadata.resolve(pixelBuffer: pixelBuffer, fallbackPolicy: .requireMetadata)
        }
    }
}

/// Chooses VideoToolbox or software decoding for one ffmpeg proxy read.
///
/// The Apple media engine is shared, so concurrent VideoToolbox sessions mostly
/// queue on it. On an M2, three parallel 4K VP9 decodes reach 192 fps, against
/// 153 fps for one, while the CPU stays idle. A software decode beside one
/// hardware session reaches 271 fps. Concurrent reads therefore hold at most
/// `hardwareSlots` VideoToolbox sessions and decode the rest in software.
///
/// Both lanes produce identical pixels. VP9 decoding is bit-exact. The software
/// lane also converts to the layout the hardware lane hands swscale (NV12 for
/// 8-bit, P010 for 10-bit 4:2:0) before scaling. Only VP9 4:2:0 sources, where
/// that identity was checked, use the software lane. Every other source keeps
/// the historical `-hwaccel videotoolbox` arguments.
struct FFmpegDecodeLane {
    enum Mode: String, Sendable {
        case hardware
        case software
    }

    let mode: Mode
    /// Explicit pixel layout fed to swscale on the software lane.
    let scalerInputFormat: String?
    private let slotPool: FFmpegHardwareSlotPool?

    var inputArguments: [String] { mode == .hardware ? ["-hwaccel", "videotoolbox"] : [] }

    func release() { slotPool?.release() }

    /// The layout VideoToolbox downloads for an ffprobe `codec_name,pix_fmt`,
    /// or nil when the source may not use the software lane.
    static func hardwareDownloadFormat(codecName: String, pixelFormat: String) -> String? {
        guard codecName == "vp9" else { return nil }
        switch pixelFormat {
        case "yuv420p": return "nv12"
        case "yuv420p10le": return "p010le"
        default: return nil
        }
    }

    static func acquire(
        sourceDownloadFormat: String?,
        pool: FFmpegHardwareSlotPool = .shared
    ) -> FFmpegDecodeLane {
        guard let sourceDownloadFormat else {
            return FFmpegDecodeLane(mode: .hardware, scalerInputFormat: nil, slotPool: nil)
        }
        if pool.tryAcquire() {
            return FFmpegDecodeLane(mode: .hardware, scalerInputFormat: nil, slotPool: pool)
        }
        return FFmpegDecodeLane(mode: .software, scalerInputFormat: sourceDownloadFormat, slotPool: nil)
    }

    static func probeDownloadFormat(ffprobe: String, url: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffprobe)
        process.arguments = [
            "-v", "error", "-select_streams", "v:0",
            "-show_entries", "stream=codec_name,pix_fmt", "-of", "csv=p=0", url.path
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let line = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline).first else { return nil }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.count >= 2 else { return nil }
        return hardwareDownloadFormat(codecName: fields[0], pixelFormat: fields[1])
    }
}

/// Process-wide count of VideoToolbox proxy sessions. HDR_HW_DECODE_SLOTS
/// (0-8, default 1) sets the limit; it never changes decoded pixels.
final class FFmpegHardwareSlotPool: @unchecked Sendable {
    static let shared = FFmpegHardwareSlotPool(limit: {
        if let text = ProcessInfo.processInfo.environment["HDR_HW_DECODE_SLOTS"],
           let value = Int(text) {
            return min(max(value, 0), 8)
        }
        return 1
    }())

    let limit: Int
    private let lock = NSLock()
    private var inUse = 0

    init(limit: Int) {
        self.limit = limit
    }

    func tryAcquire() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard inUse < limit else { return false }
        inUse += 1
        return true
    }

    func release() {
        lock.lock()
        defer { lock.unlock() }
        inUse = max(inUse - 1, 0)
    }

    var activeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return inUse
    }
}

enum FFmpegFrameReader {
    static func read(
        url: URL,
        formatDescription: CMFormatDescription?,
        pixelFormat: OSType,
        maxFrames: Int,
        proxyWidth: Int,
        sourceWidth: Int,
        sourceHeight: Int,
        nominalFrameRate: Double,
        durationSeconds: Double,
        startSeconds: Double? = nil,
        samplingFPS: Double? = nil
    ) async throws -> FrameSequence {
        guard let directory = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0 + "/ffmpeg") &&
                FileManager.default.isExecutableFile(atPath: $0 + "/ffprobe")
        }) else {
            throw CalibrationError.decodeFailed("AVAssetReader failed and the ffmpeg/ffprobe fallback is unavailable")
        }
        let executable = directory + "/ffmpeg"
        let isP010 = pixelFormat == CalibrationPixelFormat.hdrP010
        let color = try await FFmpegProxyColorMetadata.resolve(url: url, formatDescription: formatDescription, pixelFormat: pixelFormat)
        let proxyHeight = max(2, Int((Double(proxyWidth) * Double(sourceHeight) / Double(max(sourceWidth, 1))).rounded() / 2) * 2)
        let outputPixelFormat = isP010 ? "p010le" : "nv12"
        let distributedFPS = durationSeconds > 0
            ? max(0.25, Double(maxFrames) / durationSeconds)
            : max(nominalFrameRate, 1)
        let requestedFPS = samplingFPS ?? distributedFPS
        let outputFPS = nominalFrameRate > 0
            ? min(requestedFPS, nominalFrameRate)
            : min(requestedFPS, 1_000)
        guard outputFPS.isFinite,
              outputFPS >= 0.001,
              outputFPS <= 1_000,
              proxyHeight <= 4_096 else {
            throw CalibrationError.decodeFailed(
                "ffmpeg proxy rate or dimensions exceed safe bounds"
            )
        }
        // The source packet table supplies true presentation-order ordinals
        // and VFR evidence without decoding.
        let table = try FFmpegPacketTableProbe.probe(
            ffprobe: directory + "/ffprobe",
            url: url
        )
        // Source timestamps are preserved (-copyts, passthrough): frames are
        // decimated by slot selection, never duplicated or re-timed.
        var filters: [String] = []
        if let selection = FFmpegProxySelection.filter(requestedFPS: outputFPS, nominalFrameRate: nominalFrameRate) {
            filters.append(selection)
        }
        filters.append("showinfo")
        let lane = FFmpegDecodeLane.acquire(
            sourceDownloadFormat: FFmpegDecodeLane.probeDownloadFormat(
                ffprobe: directory + "/ffprobe", url: url
            )
        )
        defer { lane.release() }
        if let layout = lane.scalerInputFormat {
            filters.append("format=\(layout)")
        }
        filters.append("scale=\(proxyWidth):\(proxyHeight):flags=bicubic:\(color.scaleOptions)")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        // This is an offline proxy reader, but it must still be bounded and
        // non-interactive. stderr carries showinfo and is drained
        // concurrently so a full pipe can never block rawvideo on stdout.
        var arguments = ["-hide_banner", "-nostdin", "-nostats", "-loglevel", "info"] + lane.inputArguments
        if let startSeconds {
            arguments += ["-ss", String(format: "%.6f", startSeconds)]
        }
        arguments += [
            "-copyts",
            "-i", url.path,
            "-an", "-vf", filters.joined(separator: ","), "-fps_mode", "passthrough",
            "-pix_fmt", outputPixelFormat, "-frames:v", String(maxFrames),
            "-f", "rawvideo", "pipe:1"
        ]
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stderrCollector = PipeCollector(stderr.fileHandleForReading)
        try process.run()
        defer { stop(process, stdout: stdout) }

        let frameBytes = isP010
            ? proxyWidth * proxyHeight * 2 + proxyWidth * max(1, proxyHeight / 2) * 2
            : proxyWidth * proxyHeight + proxyWidth * max(1, proxyHeight / 2)
        var decoded: [(pixelBuffer: CVPixelBuffer, grid: [Float])] = []
        do {
            while let data = try readExactly(stdout.fileHandleForReading, count: frameBytes) {
                guard data.count == frameBytes else {
                    throw CalibrationError.frameReadFailed("ffmpeg returned a truncated raw frame for \(url.lastPathComponent)")
                }
                let pixelBuffer = try makePixelBuffer(
                    data: data,
                    width: proxyWidth,
                    height: proxyHeight,
                    pixelFormat: pixelFormat,
                    color: color
                )
                let grid = try OfflinePixelSampler.lumaGrid(pixelBuffer: pixelBuffer, width: 64, height: 36)
                decoded.append((pixelBuffer, grid))
            }
        } catch {
            FileHandle.standardError.write(Data(
                "ffmpeg proxy read of \(url.lastPathComponent) stopped after \(decoded.count) frames: \(error)\n".utf8
            ))
            throw error
        }
        process.waitUntilExit()
        let log = String(decoding: stderrCollector.finish(), as: UTF8.self)
        guard process.terminationStatus == 0, !decoded.isEmpty else {
            throw CalibrationError.decodeFailed("ffmpeg could not decode \(url.lastPathComponent)")
        }
        // showinfo may log one frame beyond the -frames:v limit; pairing is by
        // output order and only the delivered prefix is used.
        let shown = try FFmpegShowinfoParser.parse(log)
        guard shown.count >= decoded.count else {
            throw CalibrationError.decodeFailed(
                "ffmpeg reported \(shown.count) source timestamps for \(decoded.count) frames of \(url.lastPathComponent)"
            )
        }
        let provenance = try table.provenance(
            forFrameSeconds: shown.prefix(decoded.count).map(\.seconds),
            policy: FrameTemporalProvenance.ffmpegSourcePTSPolicy
        )
        var samples: [FrameSample] = []
        samples.reserveCapacity(decoded.count)
        for (position, frame) in decoded.enumerated() {
            let timestamp = CMTime(seconds: provenance.sourceTimestampsSeconds[position], preferredTimescale: 90_000)
            samples.append(FrameSample(
                index: provenance.sourceFrameIndices[position],
                sequencePosition: position,
                timestamp: timestamp,
                pixelBuffer: frame.pixelBuffer,
                descriptor: FrameDescriptorBuilder.make(timestamp: timestamp, lumaGrid: frame.grid),
                lumaGrid: frame.grid
            ))
        }
        return FrameSequence(
            url: url,
            pixelFormat: pixelFormat,
            width: proxyWidth,
            height: proxyHeight,
            nominalFrameRate: nominalFrameRate,
            durationSeconds: durationSeconds,
            samples: samples,
            temporalProvenance: provenance
        )
    }

    /// Ends an ffmpeg proxy process. An early exit leaves ffmpeg blocked
    /// writing a frame nobody reads, and SIGTERM alone cannot end that write
    /// (ffmpeg waits for its muxer thread). Closing the read end makes the
    /// write fail, so ffmpeg exits.
    static func stop(_ process: Process, stdout: Pipe) {
        if process.isRunning {
            try? stdout.fileHandleForReading.close()
            process.terminate()
        }
        process.waitUntilExit()
    }

    private static func readExactly(_ handle: FileHandle, count: Int) throws -> Data? {
        var data = Data()
        data.reserveCapacity(count)
        // Per-chunk pool: pipe reads return autoreleased NSData that would
        // otherwise live until the whole decode finishes.
        do {
            while data.count < count, try autoreleasepool(invoking: {
                guard let chunk = try handle.read(upToCount: count - data.count), !chunk.isEmpty else { return false }
                data.append(chunk)
                return true
            }) {}
        } catch {
            // The pipe read itself failed: the frame read stopped early.
            throw CalibrationError.frameReadFailed("raw frame pipe read failed after \(data.count) of \(count) bytes: \(error)")
        }
        return data.isEmpty ? nil : data
    }

    private static func makePixelBuffer(
        data: Data,
        width: Int,
        height: Int,
        pixelFormat: OSType,
        color: FFmpegProxyColorMetadata
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes: CFDictionary = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ] as CFDictionary
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, pixelFormat, attributes, &pixelBuffer)
        guard status == kCVReturnSuccess, let pixelBuffer else {
            throw CalibrationError.frameReadFailed("could not allocate offline pixel buffer")
        }
        try color.apply(to: pixelBuffer)
        guard CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess else {
            throw CalibrationError.frameReadFailed("could not lock offline pixel buffer")
        }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let bytesPerSample = pixelFormat == CalibrationPixelFormat.hdrP010 ? 2 : 1
        let yBytes = width * height * bytesPerSample
        guard data.count == yBytes + width * (height / 2) * bytesPerSample,
              CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) != nil,
              CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) != nil else {
            throw CalibrationError.decodeFailed("invalid raw frame or missing proxy planes")
        }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) {
            let destinationRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            data.withUnsafeBytes { source in
                for row in 0..<height {
                    let sourceOffset = row * width * bytesPerSample
                    let destination = yBase.advanced(by: row * destinationRowBytes)
                    destination.copyMemory(from: source.baseAddress!.advanced(by: sourceOffset), byteCount: width * bytesPerSample)
                }
            }
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) {
            let uvHeight = max(1, height / 2)
            let uvBytesPerRow = width * bytesPerSample
            let destinationRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            data.withUnsafeBytes { source in
                for row in 0..<uvHeight {
                    let sourceOffset = yBytes + row * uvBytesPerRow
                    let destination = uvBase.advanced(by: row * destinationRowBytes)
                    destination.copyMemory(from: source.baseAddress!.advanced(by: sourceOffset), byteCount: uvBytesPerRow)
                }
            }
        }
        return pixelBuffer
    }
}

public enum OfflinePixelSampler {
    public static func lumaGrid(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int
    ) throws -> [Float] {
        guard width > 0, height > 0 else { throw CalibrationError.decodeFailed("invalid proxy size") }
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isP010 = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let isNV12 = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        var result = [Float](repeating: 0, count: width * height)
        let sourceWidth = max(1, CVPixelBufferGetWidth(pixelBuffer))
        let sourceHeight = max(1, CVPixelBufferGetHeight(pixelBuffer))
        if isNV12 || isP010 {
            guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
                throw CalibrationError.decodeFailed("missing luma plane")
            }
            let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            for y in 0..<height {
                let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
                for x in 0..<width {
                    let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                    let value: Float
                    if isP010 {
                        let row = base.advanced(by: sourceY * rowBytes).assumingMemoryBound(to: UInt16.self)
                        let code = Float(row[sourceX] >> 6)
                        let full = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                        value = full ? code / 1023 : min(max((code - 64) / 876, 0), 1)
                    } else {
                        let row = base.advanced(by: sourceY * rowBytes).assumingMemoryBound(to: UInt8.self)
                        let code = Float(row[sourceX])
                        let full = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                        value = full ? code / 255 : min(max((code - 16) / 219, 0), 1)
                    }
                    result[y * width + x] = value
                }
            }
            return result
        }
        guard pixelFormat == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw CalibrationError.decodeFailed("unsupported proxy pixel format \(pixelFormat)")
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
            let row = base.advanced(by: sourceY * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                let offset = sourceX * 4
                let blue = Float(row[offset]) / 255
                let green = Float(row[offset + 1]) / 255
                let red = Float(row[offset + 2]) / 255
                result[y * width + x] = 0.2126 * red + 0.7152 * green + 0.0722 * blue
            }
        }
        return result
    }

    /// Returns the same linear BT.709 luminance domain consumed by the SDR to
    /// HDR shader. `lumaGrid` is intentionally an encoded Y proxy for frame
    /// matching; diagnostic attribution must use this method instead so its
    /// bins and scalar tone-curve contributions are in the shader's domain.
    ///
    /// `sdrTransferInterpretation` must match the configuration whose output
    /// is compared against these samples. The default is the historical
    /// convention used by every recorded preparation plan.
    public static func linearLumaGrid(
        pixelBuffer: CVPixelBuffer,
        width: Int,
        height: Int,
        sdrTransferInterpretation: HDRSDRTransferInterpretation = .default
    ) throws -> [Float] {
        guard width > 0, height > 0 else { throw CalibrationError.decodeFailed("invalid proxy size") }
        let pixelFormat = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isP010 = pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let isNV12 = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        let isFullRange = pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
            pixelFormat == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let metadata = try HDRInputMetadata.resolve(
            pixelBuffer: pixelBuffer,
            fallbackPolicy: isFullRange || pixelFormat == kCVPixelFormatType_32BGRA
                ? .bt709FullRange : .bt709VideoRange
        )
        let matrix = metadata.yCbCrMatrix
        let decode = metadata.transferFunction.interpreted(by: sdrTransferInterpretation)

        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let sourceWidth = max(1, CVPixelBufferGetWidth(pixelBuffer))
        let sourceHeight = max(1, CVPixelBufferGetHeight(pixelBuffer))
        var result = [Float](repeating: 0, count: width * height)

        func inverse(_ value: Float) -> Float {
            HDRColorMath.inverseTransfer(min(max(value, 0), 1), function: decode)
        }

        func linearLuminance(y: Float, cb: Float, cr: Float) -> Float {
            let rgb: SIMD3<Float>
            switch matrix {
            case .bt601:
                rgb = SIMD3(
                    y + 1.402000 * cr,
                    y - 0.344136 * cb - 0.714136 * cr,
                    y + 1.772000 * cb
                )
            case .bt2020:
                rgb = SIMD3(
                    y + 1.474600 * cr,
                    y - 0.164553 * cb - 0.571353 * cr,
                    y + 1.881400 * cb
                )
            case .bt709:
                rgb = SIMD3(
                    y + 1.574800 * cr,
                    y - 0.187324 * cb - 0.468124 * cr,
                    y + 1.855600 * cb
                )
            }
            let linear = SIMD3(inverse(rgb.x), inverse(rgb.y), inverse(rgb.z))
            return max(simd_dot(linear, HDRColorMath.bt709Luminance), 0)
        }

        if isNV12 || isP010 {
            guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
                  let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
                throw CalibrationError.decodeFailed("missing YUV plane")
            }
            let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
            let uvRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
            let uvWidth = max(1, CVPixelBufferGetWidthOfPlane(pixelBuffer, 1))
            let uvHeight = max(1, CVPixelBufferGetHeightOfPlane(pixelBuffer, 1))
            for y in 0..<height {
                let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
                let uvY = min(uvHeight - 1, sourceY / 2)
                for x in 0..<width {
                    let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                    let uvX = min(uvWidth - 1, sourceX / 2)
                    let ySignal: Float
                    let cbSignal: Float
                    let crSignal: Float
                    if isP010 {
                        let yRow = yBase.advanced(by: sourceY * yRowBytes).assumingMemoryBound(to: UInt16.self)
                        let uvRow = uvBase.advanced(by: uvY * uvRowBytes).assumingMemoryBound(to: UInt16.self)
                        let yCode = Float(yRow[sourceX] >> 6)
                        let cbCode = Float(uvRow[uvX * 2] >> 6)
                        let crCode = Float(uvRow[uvX * 2 + 1] >> 6)
                        ySignal = isFullRange ? yCode / 1023 : min(max((yCode - 64) / 876, 0), 1)
                        let chromaScale: Float = isFullRange ? 1 : 1023 / 896
                        cbSignal = (cbCode / 1023 - 512 / 1023) * chromaScale
                        crSignal = (crCode / 1023 - 512 / 1023) * chromaScale
                    } else {
                        let yRow = yBase.advanced(by: sourceY * yRowBytes).assumingMemoryBound(to: UInt8.self)
                        let uvRow = uvBase.advanced(by: uvY * uvRowBytes).assumingMemoryBound(to: UInt8.self)
                        let yCode = Float(yRow[sourceX])
                        let cbCode = Float(uvRow[uvX * 2])
                        let crCode = Float(uvRow[uvX * 2 + 1])
                        ySignal = isFullRange ? yCode / 255 : min(max((yCode - 16) / 219, 0), 1)
                        let chromaScale: Float = isFullRange ? 1 : 255 / 224
                        cbSignal = (cbCode / 255 - 128 / 255) * chromaScale
                        crSignal = (crCode / 255 - 128 / 255) * chromaScale
                    }
                    result[y * width + x] = linearLuminance(y: ySignal, cb: cbSignal, cr: crSignal)
                }
            }
            return result
        }

        guard pixelFormat == kCVPixelFormatType_32BGRA,
              let base = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            throw CalibrationError.decodeFailed("unsupported proxy pixel format \(pixelFormat)")
        }
        let rowBytes = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
            let row = base.advanced(by: sourceY * rowBytes).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                let offset = sourceX * 4
                let rgb = SIMD3(
                    inverse(Float(row[offset + 2]) / 255),
                    inverse(Float(row[offset + 1]) / 255),
                    inverse(Float(row[offset]) / 255)
                )
                result[y * width + x] = max(simd_dot(rgb, HDRColorMath.bt709Luminance), 0)
            }
        }
        return result
    }

    public static func chromaMagnitude(pixelBuffer: CVPixelBuffer) -> Float {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let isP010 = format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
            format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        let isNV12 = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ||
            format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        guard isNV12 || isP010 else { return 0 }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else { return 0 }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let stepX = max(1, width / 16)
        let stepY = max(1, height / 9)
        var total: Float = 0
        var count = 0
        for y in stride(from: 0, to: height, by: stepY) {
            if isP010 {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt16.self)
                for x in stride(from: 0, to: width, by: stepX) {
                    let cb = (Float(row[x * 2] >> 6) - 512) / 512
                    let cr = (Float(row[x * 2 + 1] >> 6) - 512) / 512
                    total += hypot(cb, cr)
                    count += 1
                }
            } else {
                let row = base.advanced(by: y * rowBytes).assumingMemoryBound(to: UInt8.self)
                for x in stride(from: 0, to: width, by: stepX) {
                    let cb = (Float(row[x * 2]) - 128) / 128
                    let cr = (Float(row[x * 2 + 1]) - 128) / 128
                    total += hypot(cb, cr)
                    count += 1
                }
            }
        }
        return count > 0 ? total / Float(count) : 0
    }
}

public enum FrameDescriptorBuilder {
    public static func downsample(
        _ values: [Float],
        sourceWidth: Int,
        sourceHeight: Int,
        width: Int,
        height: Int
    ) -> [Float] {
        guard sourceWidth > 0, sourceHeight > 0, width > 0, height > 0, !values.isEmpty else { return [] }
        return (0..<height).flatMap { y in
            (0..<width).map { x in
                let sourceX = min(sourceWidth - 1, x * sourceWidth / width)
                let sourceY = min(sourceHeight - 1, y * sourceHeight / height)
                return values[min(values.count - 1, sourceY * sourceWidth + sourceX)]
            }
        }
    }

    public static func make(timestamp: CMTime, lumaGrid: [Float]) -> FrameDescriptor {
        let finite = lumaGrid.filter(\.isFinite)
        let mean = finite.isEmpty ? 0 : finite.reduce(0, +) / Float(finite.count)
        let variance = finite.isEmpty ? 0 : finite.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(finite.count)
        let histogram = makeHistogram(finite)
        var edgeEnergy: Float = 0
        let width = 64
        let height = max(1, lumaGrid.count / width)
        if width > 1, height > 1 {
            for y in 0..<(height - 1) {
                for x in 0..<(width - 1) {
                    let index = y * width + x
                    edgeEnergy += abs(lumaGrid[index + 1] - lumaGrid[index])
                    edgeEnergy += abs(lumaGrid[index + width] - lumaGrid[index])
                }
            }
            edgeEnergy /= Float((width - 1) * (height - 1) * 2)
        }
        return FrameDescriptor(
            timestampSeconds: timestamp.isNumeric ? timestamp.seconds : 0,
            meanLuma: mean,
            variance: variance,
            histogram: histogram,
            edgeEnergy: edgeEnergy
        )
    }

    public static func distance(_ lhs: FrameDescriptor, _ rhs: FrameDescriptor) -> Double {
        let histogramDistance = zip(lhs.histogram, rhs.histogram).reduce(0) { $0 + abs(Double($1.0 - $1.1)) }
        let meanDistance = abs(Double(lhs.meanLuma - rhs.meanLuma))
        let varianceDistance = abs(Double(lhs.variance - rhs.variance))
        let edgeDistance = abs(Double(lhs.edgeEnergy - rhs.edgeEnergy))
        return histogramDistance * 0.65 + meanDistance * 0.20 + varianceDistance * 0.10 + edgeDistance * 0.05
    }

    /// Alignment-only distance. SDR and HLG/PQ versions of the same frame
    /// are expected to have different code-value brightness. Comparing a
    /// freely shifted histogram plus normalized low-frequency statistics is
    /// therefore safer than using encoded luma bins directly.
    public static func alignmentDistance(_ lhs: FrameDescriptor, _ rhs: FrameDescriptor) -> Double {
        let histogramDistance = shiftedHistogramDistance(lhs.histogram, rhs.histogram)
        let meanDistance = boundedLogDistance(lhs.meanLuma, rhs.meanLuma)
        let varianceDistance = boundedLogDistance(lhs.variance, rhs.variance)
        let edgeDistance = boundedLogDistance(lhs.edgeEnergy, rhs.edgeEnergy)
        return histogramDistance * 0.72 + meanDistance * 0.10 + varianceDistance * 0.10 + edgeDistance * 0.08
    }

    /// Adds a spatial rank/contrast signature when the proxy grids are
    /// available. Pearson correlation is intentionally used here instead of
    /// encoded-luma subtraction because the SDR and HLG masters can apply
    /// different monotonic tone curves.
    public static func alignmentDistance(
        _ lhs: FrameDescriptor,
        _ rhs: FrameDescriptor,
        lhsGrid: [Float],
        rhsGrid: [Float]
    ) -> Double {
        let histogramDistance = shiftedHistogramDistance(lhs.histogram, rhs.histogram)
        let meanDistance = boundedLogDistance(lhs.meanLuma, rhs.meanLuma)
        let varianceDistance = boundedLogDistance(lhs.variance, rhs.variance)
        let edgeDistance = boundedLogDistance(lhs.edgeEnergy, rhs.edgeEnergy)
        let spatialDistance = gridCorrelationDistance(lhsGrid, rhsGrid)
        return spatialDistance * 0.62 + histogramDistance * 0.20 + meanDistance * 0.08 + varianceDistance * 0.05 + edgeDistance * 0.05
    }

    private static func shiftedHistogramDistance(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 1 }
        var best = Double.greatestFiniteMagnitude
        for shift in -4...4 {
            var distance = 0.0
            for index in lhs.indices {
                let rhsIndex = index + shift
                let rhsValue = rhs.indices.contains(rhsIndex) ? rhs[rhsIndex] : 0
                distance += abs(Double(lhs[index] - rhsValue))
            }
            best = min(best, distance)
        }
        return min(best, 1)
    }

    private static func boundedLogDistance(_ lhs: Float, _ rhs: Float) -> Double {
        let left = max(Double(lhs), 1e-4)
        let right = max(Double(rhs), 1e-4)
        return min(abs(log(left / right)), 1)
    }

    private static func gridCorrelationDistance(_ lhs: [Float], _ rhs: [Float]) -> Double {
        guard lhs.count == rhs.count, lhs.count > 1 else { return 0.5 }
        let leftMean = lhs.reduce(0, +) / Float(lhs.count)
        let rightMean = rhs.reduce(0, +) / Float(rhs.count)
        var numerator = 0.0
        var leftVariance = 0.0
        var rightVariance = 0.0
        for index in lhs.indices {
            let left = Double(lhs[index] - leftMean)
            let right = Double(rhs[index] - rightMean)
            numerator += left * right
            leftVariance += left * left
            rightVariance += right * right
        }
        let denominator = sqrt(leftVariance * rightVariance)
        guard denominator > 1e-9 else { return 0.5 }
        let correlation = max(-1, min(1, numerator / denominator))
        return (1 - correlation) * 0.5
    }

    private static func makeHistogram(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return Array(repeating: 0, count: 16) }
        var histogram = Array(repeating: Float(0), count: 16)
        for value in values {
            let index = min(15, max(0, Int(value * 16)))
            histogram[index] += 1
        }
        let count = Float(values.count)
        return histogram.map { $0 / count }
    }
}
