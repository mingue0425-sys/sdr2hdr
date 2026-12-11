import CoreMedia
import CoreVideo
import Foundation
import HDRCore
import Metal
import simd

public struct ReferenceFrame {
    public let timestampSeconds: Double
    public let width: Int
    public let height: Int
    public let rgbNits: [SIMD3<Float>]
    public let lumaNits: [Float]
    /// ICtCp of every sample, computed once (`withColour()`) so presets
    /// scored against the same prepared frame reuse it; nil until then.
    let colour: ReferenceColour?

    public init(timestampSeconds: Double, width: Int, height: Int, rgbNits: [SIMD3<Float>]) {
        self.timestampSeconds = timestampSeconds
        self.width = width
        self.height = height
        self.rgbNits = rgbNits
        self.lumaNits = rgbNits.map { simd_dot($0, HDRColorMath.bt2020Luminance) }
        self.colour = nil
    }

    private init(_ frame: ReferenceFrame, colour: ReferenceColour) {
        timestampSeconds = frame.timestampSeconds
        width = frame.width
        height = frame.height
        rgbNits = frame.rgbNits
        lumaNits = frame.lumaNits
        self.colour = colour
    }

    /// The same frame with its ICtCp precomputed. The values are the exact
    /// results the metrics would compute per preset (same functions, same
    /// inputs), so scores do not change.
    func withColour() -> ReferenceFrame {
        colour == nil ? ReferenceFrame(self, colour: ReferenceColour(rgbNits)) : self
    }
}

/// Reference-side ICtCp for the colour metrics: `perceptual` is
/// `PerceptualColorV2.ictcp` (Float PQ), `exact` is the yardstick's
/// `HDRColorMath.ictcp(bt2020Nits:)` in Double.
struct ReferenceColour {
    let perceptual: [SIMD3<Double>]
    let exact: [SIMD3<Double>]

    init(_ rgbNits: [SIMD3<Float>]) {
        perceptual = rgbNits.map { PerceptualColorV2.ictcp(rgbNits: $0) }
        exact = rgbNits.map { HDRColorMath.ictcp(bt2020Nits: SIMD3<Double>($0)) }
    }
}

public struct GeneratedFrame {
    public let timestampSeconds: Double
    public let width: Int
    public let height: Int
    public let rgbNits: [SIMD3<Float>]
    public let lumaNits: [Float]
    /// Causal temporal value that was encoded into this frame's shader
    /// parameters. The evaluator's current temporal state after `evaluate`
    /// belongs to the next frame because GPU completion updates it.
    public let temporalAdaptationUsed: Float
    public let sceneShadowFloorUsed: Float
    public let sceneShadowTopUsed: Float
    public let sceneStatisticsValidUsed: Bool

    public init(
        timestampSeconds: Double,
        width: Int,
        height: Int,
        rgbNits: [SIMD3<Float>],
        temporalAdaptationUsed: Float = 1,
        sceneShadowFloorUsed: Float = HDRSceneStatistics.neutral.shadowFloor,
        sceneShadowTopUsed: Float = HDRSceneStatistics.neutral.shadowTop,
        sceneStatisticsValidUsed: Bool = false
    ) {
        self.timestampSeconds = timestampSeconds
        self.width = width
        self.height = height
        self.rgbNits = rgbNits
        self.lumaNits = rgbNits.map { simd_dot($0, HDRColorMath.bt2020Luminance) }
        self.temporalAdaptationUsed = temporalAdaptationUsed
        self.sceneShadowFloorUsed = sceneShadowFloorUsed
        self.sceneShadowTopUsed = sceneShadowTopUsed
        self.sceneStatisticsValidUsed = sceneStatisticsValidUsed
    }
}

public enum HDRReferenceTransferMath {
    public static func decodeNits(signal: Float, transfer: ReferenceTransfer, targetPeakNits: Float = 1_000) -> Float {
        switch transfer {
        case .pq:
            return HDRColorMath.pqDecodeNits(signal: signal)
        case .hlg:
            return hlgDisplayNits(signal: signal, peakNits: targetPeakNits)
        case .unknown:
            return .nan
        }
    }

    public static func hlgDisplayNits(signal: Float, peakNits: Float = 1_000) -> Float {
        hlgDisplayRGBNits(signal: SIMD3(repeating: signal), peakNits: peakNits).x
    }

    /// BT.2100 HLG inverse OETF followed by the display-side OOTF. The OOTF
    /// is a vector operation: system gamma is derived from BT.2020 scene
    /// luminance and applied as one gain to RGB, preserving hue/chroma ratios.
    public static func hlgDisplayRGBNits(signal: SIMD3<Float>, peakNits: Float = 1_000) -> SIMD3<Float> {
        let a: Float = 0.17883277
        let b: Float = 1 - 4 * a
        let c: Float = 0.55991073
        func inverseOETF(_ value: Float) -> Float {
            let clamped = min(max(value, 0), 1)
            return clamped <= 0.5
                ? (clamped * clamped) / 3
                : (exp((clamped - c) / a) + b) / 12
        }
        let scene = SIMD3(
            inverseOETF(signal.x), inverseOETF(signal.y), inverseOETF(signal.z)
        )
        let sceneLuminance = max(simd_dot(scene, HDRColorMath.bt2020Luminance), 0)
        let systemGamma = 1.2 + 0.42 * log10(max(peakNits, 100) / 1_000)
        let ootfGain = sceneLuminance > 0
            ? pow(sceneLuminance, systemGamma - 1)
            : 0
        let display = scene * ootfGain * max(peakNits, 1)
        return SIMD3(
            display.x.isFinite ? max(display.x, 0) : 0,
            display.y.isFinite ? max(display.y, 0) : 0,
            display.z.isFinite ? max(display.z, 0) : 0
        )
    }
}

public enum HDRReferenceDecoder {
    public static func decode(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        width: Int = 32,
        height: Int = 18,
        transfer: ReferenceTransfer = .pq,
        referencePeakNits: Float = 1_000
    ) throws -> ReferenceFrame {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange ||
                format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange else {
            throw CalibrationError.unsupportedReference("expected P010 420, got \(format)")
        }
        let sourceWidth = CVPixelBufferGetWidth(pixelBuffer)
        let sourceHeight = CVPixelBufferGetHeight(pixelBuffer)
        guard sourceWidth > 0, sourceHeight > 0 else {
            throw CalibrationError.decodeFailed("invalid HDR dimensions")
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
            throw CalibrationError.decodeFailed("missing HDR P010 planes")
        }
        let yRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let uvRowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let fullRange = format == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        var rgb = [SIMD3<Float>](repeating: .zero, count: width * height)

        for gy in 0..<height {
            let sourceY = min(sourceHeight - 1, gy * sourceHeight / height)
            let yRow = yBase.advanced(by: sourceY * yRowBytes).assumingMemoryBound(to: UInt16.self)
            let uvY = min(max(0, CVPixelBufferGetHeightOfPlane(pixelBuffer, 1) - 1), sourceY / 2)
            let uvRow = uvBase.advanced(by: uvY * uvRowBytes).assumingMemoryBound(to: UInt16.self)
            for gx in 0..<width {
                let sourceX = min(sourceWidth - 1, gx * sourceWidth / width)
                let uvX = min(max(0, CVPixelBufferGetWidthOfPlane(pixelBuffer, 1) - 1), sourceX / 2)
                let yCode = Float(yRow[sourceX] >> 6)
                let cbCode = Float(uvRow[uvX * 2] >> 6)
                let crCode = Float(uvRow[uvX * 2 + 1] >> 6)
                let y = fullRange ? yCode / 1023 : min(max((yCode - 64) / 876, 0), 1)
                let cb = fullRange ? (cbCode - 512) / 1023 : (cbCode - 512) / 896
                let cr = fullRange ? (crCode - 512) / 1023 : (crCode - 512) / 896
                let signal = SIMD3<Float>(
                    y + 1.4746 * cr,
                    y - 0.164553 * cb - 0.571353 * cr,
                    y + 1.8814 * cb
                )
                let decoded: SIMD3<Float>
                switch transfer {
                case .pq:
                    decoded = SIMD3<Float>(
                        HDRReferenceTransferMath.decodeNits(signal: signal.x, transfer: .pq),
                        HDRReferenceTransferMath.decodeNits(signal: signal.y, transfer: .pq),
                        HDRReferenceTransferMath.decodeNits(signal: signal.z, transfer: .pq)
                    )
                case .hlg:
                    decoded = HDRReferenceTransferMath.hlgDisplayRGBNits(
                        signal: signal, peakNits: referencePeakNits
                    )
                case .unknown:
                    throw CalibrationError.unsupportedReference("unknown transfer")
                }
                rgb[gy * width + gx] = SIMD3(
                    finiteOrZero(decoded.x), finiteOrZero(decoded.y), finiteOrZero(decoded.z)
                )
            }
        }
        return ReferenceFrame(timestampSeconds: timestampSeconds, width: width, height: height, rgbNits: rgb)
    }

    private static func finiteOrZero(_ value: Float) -> Float {
        value.isFinite ? max(value, 0) : 0
    }

}

public final class HDRCoreOfflineEvaluator {
    private let device: MTLDevice
    private let processor: HDRProcessor
    private let gridWidth: Int
    private let gridHeight: Int
    private var readbackTexture: MTLTexture?

    public init(device: MTLDevice, configuration: HDRConfiguration, gridWidth: Int = 32, gridHeight: Int = 18) throws {
        self.device = device
        self.processor = try HDRProcessor(device: device, configuration: configuration)
        // Offline evaluation must execute the same causal GPU estimator as
        // production. It waits only because calibration needs a readback;
        // the estimator itself remains the production 16x9/64-bin path.
        self.processor.automaticTemporalEstimationEnabled = true
        self.gridWidth = gridWidth
        self.gridHeight = gridHeight
        self.readbackTexture = nil
    }

    public var automaticTemporalEstimationEnabled: Bool {
        get { processor.automaticTemporalEstimationEnabled }
        set { processor.automaticTemporalEstimationEnabled = newValue }
    }

    /// Renders only the gridWidth x gridHeight sample points instead of the
    /// whole frame (about 14,000 times fewer main-pass pixels at 3840x2160 with
    /// a 32x18 grid). Every point reads the same full-resolution inputs, so
    /// the values should match the full render; off until
    /// `sparseRenderMaximumDifference` has confirmed that on the Mac.
    /// Set SDR2HDR_SPARSE_RENDER=1 to turn it on for every evaluator.
    public var sparseRender = ProcessInfo.processInfo.environment["SDR2HDR_SPARSE_RENDER"] == "1"

    public func evaluate(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        configuration: HDRConfiguration,
        averageLuminance: Float? = nil,
        sceneCut: Bool = false
    ) throws -> GeneratedFrame {
        try processor.update(configuration: configuration)
        if let averageLuminance, !processor.automaticTemporalEstimationEnabled {
            processor.updateTemporalEstimate(averageLuminance: averageLuminance, sceneCut: sceneCut)
        }
        let temporalAdaptationUsed = processor.temporalAdaptation
        let sceneShadowUsed = processor.sceneShadowCoordinates
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        try processor.prepare(width: width, height: height)
        let commandBuffer = try processor.makeCommandBuffer()
        let stagingTexture = try makeReadbackTexture(width: gridWidth, height: gridHeight)
        processor.sampledOutput = sparseRender ? HDRProcessor.SampledOutput(texture: stagingTexture) : nil
        defer { processor.sampledOutput = nil }
        let frame = try processor.process(
            pixelBuffer: pixelBuffer,
            timestamp: CMTime(seconds: timestampSeconds, preferredTimescale: 600),
            commandBuffer: commandBuffer
        )
        // Full render: one whole-frame copy into a reused shared texture (as
        // before the sample-only work). A per-texel blit loop was slower: the
        // driver builds a texture view and a dispatch for each of the 576 copies.
        let fullTexture: MTLTexture? = sparseRender ? nil : try makeFullReadbackTexture(width: width, height: height)
        if let fullTexture {
            guard let blit = commandBuffer.makeBlitCommandEncoder() else {
                throw CalibrationError.decodeFailed("could not create offline readback blit encoder")
            }
            blit.copy(
                from: frame.texture,
                sourceSlice: 0,
                sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: width, height: height, depth: 1),
                to: fullTexture,
                destinationSlice: 0,
                destinationLevel: 0,
                destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
            )
            blit.endEncoding()
        }
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        guard commandBuffer.status == .completed else {
            throw CalibrationError.decodeFailed(commandBuffer.error?.localizedDescription ?? "HDRCore command buffer failed")
        }
        var values = [Float16](repeating: 0, count: gridWidth * gridHeight * 4)
        if let fullTexture {
            // Only the sampled rows are read (18 rows, not the 66 MB frame); the
            // texels picked are the same, so the result is bit-identical.
            var row = [Float16](repeating: 0, count: width * 4)
            for gy in 0..<gridHeight {
                let y = min(height - 1, gy * height / gridHeight)
                fullTexture.getBytes(
                    &row,
                    bytesPerRow: width * MemoryLayout<Float16>.size * 4,
                    from: MTLRegionMake2D(0, y, width, 1),
                    mipmapLevel: 0
                )
                for gx in 0..<gridWidth {
                    let x = min(width - 1, gx * width / gridWidth)
                    for c in 0..<4 { values[(gy * gridWidth + gx) * 4 + c] = row[x * 4 + c] }
                }
            }
        } else {
            stagingTexture.getBytes(
                &values,
                bytesPerRow: gridWidth * MemoryLayout<Float16>.size * 4,
                from: MTLRegionMake2D(0, 0, gridWidth, gridHeight),
                mipmapLevel: 0
            )
        }
        var rgb = [SIMD3<Float>](repeating: .zero, count: gridWidth * gridHeight)
        for index in 0..<(gridWidth * gridHeight) {
            let offset = index * 4
            rgb[index] = SIMD3(
                max(Float(values[offset]), 0) * configuration.paperWhiteNits,
                max(Float(values[offset + 1]), 0) * configuration.paperWhiteNits,
                max(Float(values[offset + 2]), 0) * configuration.paperWhiteNits
            )
        }
        return GeneratedFrame(
            timestampSeconds: timestampSeconds,
            width: gridWidth,
            height: gridHeight,
            rgbNits: rgb,
            temporalAdaptationUsed: temporalAdaptationUsed,
            sceneShadowFloorUsed: sceneShadowUsed.floor,
            sceneShadowTopUsed: sceneShadowUsed.top,
            sceneStatisticsValidUsed: sceneShadowUsed.valid
        )
    }

    /// Evaluates a sparse spatial sample with neutral, non-evolving temporal
    /// state. Sparse alignment samples are not consecutive video frames and
    /// must never be fed through the production temporal controller as if they
    /// formed a causal sequence.
    ///
    /// With `sparseRender` on and SDR2HDR_SPARSE_RENDER_VERIFY=1, every call
    /// also renders the full frame and compares the grid points. The largest
    /// difference so far is kept in `sparseRenderLargestDifference` and any
    /// non-zero difference is printed to standard error.
    public func evaluateSpatiallyIndependent(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        configuration: HDRConfiguration,
        sceneStatistics: HDRSceneStatistics? = nil
    ) throws -> GeneratedFrame {
        let generated = try evaluateNeutral(
            pixelBuffer: pixelBuffer, timestampSeconds: timestampSeconds,
            configuration: configuration, sceneStatistics: sceneStatistics)
        if sparseRender, Self.sparseRenderVerification {
            sparseRender = false
            defer { sparseRender = true }
            let full = try evaluateNeutral(
                pixelBuffer: pixelBuffer, timestampSeconds: timestampSeconds,
                configuration: configuration, sceneStatistics: sceneStatistics)
            let difference = Self.largestDifference(full.rgbNits, generated.rgbNits)
            sparseRenderLargestDifference = max(sparseRenderLargestDifference, difference)
            if difference > 0 {
                FileHandle.standardError.write(Data(
                    "sparse-render difference \(difference) nits at t=\(timestampSeconds)\n".utf8))
            }
        }
        return generated
    }

    private func evaluateNeutral(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        configuration: HDRConfiguration,
        sceneStatistics: HDRSceneStatistics?
    ) throws -> GeneratedFrame {
        let previousAutomatic = automaticTemporalEstimationEnabled
        automaticTemporalEstimationEnabled = false
        clearTemporalHistory()
        defer {
            clearTemporalHistory()
            automaticTemporalEstimationEnabled = previousAutomatic
        }
        if let sceneStatistics {
            processor.updateSceneStatistics(sceneStatistics)
        }
        return try evaluate(
            pixelBuffer: pixelBuffer,
            timestampSeconds: timestampSeconds,
            configuration: configuration
        )
    }

    private static let sparseRenderVerification =
        ProcessInfo.processInfo.environment["SDR2HDR_SPARSE_RENDER_VERIFY"] == "1"

    /// Largest full-versus-sample-only difference seen in verification, nits.
    public private(set) var sparseRenderLargestDifference: Float = 0

    private static func largestDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
        var maximum: Float = a.count == b.count ? 0 : .infinity
        for (x, y) in zip(a, b) {
            let d = abs(x - y)
            maximum = max(maximum, max(d.x, max(d.y, d.z)))
        }
        return maximum
    }

    /// Renders the same frame with neutral temporal state twice, once in
    /// full and once sample-only, and returns the largest absolute difference
    /// in nits over the grid (0 means bit-identical). Run it on a few Tune
    /// frames per input format before turning `sparseRender` on.
    public func sparseRenderMaximumDifference(
        pixelBuffer: CVPixelBuffer,
        timestampSeconds: Double,
        configuration: HDRConfiguration
    ) throws -> Float {
        let previous = sparseRender
        defer { sparseRender = previous }
        sparseRender = false
        let full = try evaluateNeutral(
            pixelBuffer: pixelBuffer, timestampSeconds: timestampSeconds,
            configuration: configuration, sceneStatistics: nil)
        sparseRender = true
        let sampled = try evaluateNeutral(
            pixelBuffer: pixelBuffer, timestampSeconds: timestampSeconds,
            configuration: configuration, sceneStatistics: nil)
        return Self.largestDifference(full.rgbNits, sampled.rgbNits)
    }

    public func resetTemporalState(averageLuminance: Float = 0.5) {
        processor.resetTemporalState(averageLuminance: averageLuminance)
    }

    /// Applies a production-compatible source-statistics update after a frame
    /// has been processed. Callers must provide the same 16x9 linear-light
    /// samples used by the runtime estimator; the shared histogram quantizer
    /// is used rather than exact CPU percentiles.
    public func updateSceneStatistics(sdrBT709Signals: [Float], sceneCut: Bool = false) {
        processor.updateSceneStatistics(
            HDRSceneStatistics(productionLinearSamples: sdrBT709Signals.map { HDRColorMath.inverseBT709($0) }),
            sceneCut: sceneCut
        )
    }

    public func updateTemporalEstimate(averageLuminance: Float, sceneCut: Bool = false) {
        processor.updateTemporalEstimate(averageLuminance: averageLuminance, sceneCut: sceneCut)
    }

    public func clearTemporalHistory() {
        processor.clearTemporalHistory()
    }

    public var temporalAdaptation: Float { processor.temporalAdaptation }

    public var sceneShadowCoordinates: (floor: Float, top: Float, valid: Bool) {
        processor.sceneShadowCoordinates
    }

    private func makeReadbackTexture(width: Int, height: Int) throws -> MTLTexture {
        if let readbackTexture,
           readbackTexture.width == width,
           readbackTexture.height == height {
            return readbackTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let created = device.makeTexture(descriptor: descriptor) else {
            throw CalibrationError.decodeFailed("could not allocate offline shared readback texture")
        }
        readbackTexture = created
        return created
    }

    /// The whole-frame readback texture for the full render, made once per size.
    private var fullReadbackTexture: MTLTexture?

    private func makeFullReadbackTexture(width: Int, height: Int) throws -> MTLTexture {
        if let fullReadbackTexture, fullReadbackTexture.width == width, fullReadbackTexture.height == height {
            return fullReadbackTexture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = [.shaderRead, .shaderWrite]
        guard let created = device.makeTexture(descriptor: descriptor) else {
            throw CalibrationError.decodeFailed("could not allocate offline full-frame readback texture")
        }
        fullReadbackTexture = created
        return created
    }
}
