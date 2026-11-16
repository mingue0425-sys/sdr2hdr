import CoreVideo
import HDRCore
import Metal

/// The number of captured pixels brighter than SDR white in one converted
/// frame. `brightPixels` is valid once the command buffer has completed.
public final class CaptureCount {
    private let buffer: MTLBuffer
    public let totalPixels: Int

    init(buffer: MTLBuffer, totalPixels: Int) {
        self.buffer = buffer
        self.totalPixels = totalPixels
    }

    public var brightPixels: Int { Int(buffer.contents().load(as: UInt32.self)) }
    public var brightShare: Double { totalPixels > 0 ? Double(brightPixels) / Double(totalPixels) : 0 }
}

/// Holds Core Video objects until a command buffer completes.
private final class TextureLifetime: @unchecked Sendable {
    let objects: [AnyObject]
    init(objects: [AnyObject]) { self.objects = objects }
}

public enum CaptureConversionError: Error {
    case shaderUnavailable(String)
    case pixelBufferCreationFailed
    case textureCreationFailed
    case encoderCreationFailed
}

/// Converts a ScreenCaptureKit frame (`kCVPixelFormatType_64RGBAHalf`,
/// extended linear sRGB with `.hdrLocalDisplay`; its scale is in
/// `CaptureScaleTimeline`, and `whiteScale` brings SDR white to 1.0) into the 8-bit sRGB BGRA buffer the engine takes, tagged
/// BT.709 so the shared SDR decode applies. The captured codes are used as
/// they are (spec step 0.3: no correction table).
public final class CaptureConversion {
    /// A channel above this (SDR white = 1) counts as HDR. Peak-normalised
    /// captures times the reported headroom put SDR white a few percent off
    /// 1.0 (0.975 measured), hence the margin.
    public static let brightThreshold: Float = 1.1

    private let device: MTLDevice
    private let pipeline: MTLComputePipelineState
    private let textureCache: CVMetalTextureCache

    public init(device: MTLDevice) throws {
        self.device = device
        let library: MTLLibrary
        do {
            library = try HDRMetalLibraryLoader.load(device: device, bundle: Bundle.module, name: "CaptureConversion",
                                                     requiredFunctions: ["captureToSDRCodes"]).library
        } catch {
            throw CaptureConversionError.shaderUnavailable(String(describing: error))
        }
        guard let function = library.makeFunction(name: "captureToSDRCodes") else {
            throw CaptureConversionError.shaderUnavailable("captureToSDRCodes")
        }
        pipeline = try device.makeComputePipelineState(function: function)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess, let cache else {
            throw CaptureConversionError.textureCreationFailed
        }
        textureCache = cache
    }

    /// An IOSurface-backed, Metal-compatible 32BGRA buffer tagged BT.709.
    public func makeOutputBuffer(width: Int, height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess,
              let buffer else { throw CaptureConversionError.pixelBufferCreationFailed }
        Self.tagBT709(buffer)
        return buffer
    }

    /// Tags a BGRA buffer BT.709 so the engine applies the shared SDR decode
    /// (also ScreenCaptureKit's own sRGB BGRA frames, fed to the engine as they are).
    public static func tagBT709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    /// A Metal texture view of a captured `RGhA` pixel buffer.
    public func sourceTexture(for capture: CVPixelBuffer) throws -> MTLTexture {
        try texture(for: capture, format: .rgba16Float)
    }

    /// Encodes the conversion of `source` into `output`. `whiteScale`
    /// multiplies the captured values so SDR white is 1.0
    /// (`CaptureScaleTimeline.whiteScale(for:currentHeadroom:)`).
    public func encode(source: MTLTexture, whiteScale: Float, output: CVPixelBuffer,
                       commandBuffer: MTLCommandBuffer) throws -> CaptureCount {
        try encode(source: source, sourceWrapper: nil, whiteScale: whiteScale, output: output, commandBuffer: commandBuffer)
    }

    /// Encodes the conversion of a captured `RGhA` pixel buffer into
    /// `output`, keeping the capture's texture wrapper alive until the GPU
    /// has finished with it.
    public func encode(capture: CVPixelBuffer, whiteScale: Float, output: CVPixelBuffer,
                       commandBuffer: MTLCommandBuffer) throws -> CaptureCount {
        let source = try wrappedTexture(for: capture, format: .rgba16Float)
        return try encode(source: source.texture, sourceWrapper: source.wrapper, whiteScale: whiteScale, output: output,
                          commandBuffer: commandBuffer)
    }

    private func encode(source: MTLTexture, sourceWrapper: CVMetalTexture?, whiteScale: Float, output: CVPixelBuffer,
                        commandBuffer: MTLCommandBuffer) throws -> CaptureCount {
        let wrappedTarget = try wrappedTexture(for: output, format: .bgra8Unorm)
        // A CVMetalTexture must outlive the GPU's use of its texture (as
        // HDRProcessor's GPUInputLifetime does); the pixel buffers too.
        let lifetime = TextureLifetime(objects: [sourceWrapper, wrappedTarget.wrapper, output].compactMap { $0 })
        commandBuffer.addCompletedHandler { _ in withExtendedLifetime(lifetime) {} }
        let target = wrappedTarget.texture
        guard let counter = device.makeBuffer(length: MemoryLayout<UInt32>.stride, options: .storageModeShared),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw CaptureConversionError.encoderCreationFailed
        }
        counter.contents().storeBytes(of: UInt32(0), as: UInt32.self)
        var parameters = (max(whiteScale, 0.0001), Self.brightThreshold)
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(target, index: 1)
        encoder.setBytes(&parameters, length: MemoryLayout<(Float, Float)>.stride, index: 0)
        encoder.setBuffer(counter, offset: 0, index: 1)
        let width = pipeline.threadExecutionWidth
        let height = max(1, pipeline.maxTotalThreadsPerThreadgroup / width)
        encoder.dispatchThreads(MTLSize(width: target.width, height: target.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
        encoder.endEncoding()
        return CaptureCount(buffer: counter, totalPixels: target.width * target.height)
    }

    private func texture(for buffer: CVPixelBuffer, format: MTLPixelFormat) throws -> MTLTexture {
        try wrappedTexture(for: buffer, format: format).texture
    }

    private func wrappedTexture(for buffer: CVPixelBuffer, format: MTLPixelFormat) throws -> (texture: MTLTexture, wrapper: CVMetalTexture) {
        var cvTexture: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, textureCache, buffer, nil, format,
            CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &cvTexture)
        guard status == kCVReturnSuccess, let cvTexture, let texture = CVMetalTextureGetTexture(cvTexture) else {
            throw CaptureConversionError.textureCreationFailed
        }
        return (texture, cvTexture)
    }
}
