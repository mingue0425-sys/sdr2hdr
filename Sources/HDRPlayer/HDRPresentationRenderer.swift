import CoreGraphics
import Foundation
import HDRCore
import Metal
import QuartzCore

public struct PresentationUniforms {
    var destinationRect: SIMD4<Float>
    var orientation: UInt32
    var fallbackToSDR: UInt32
    var testPattern: UInt32
    var hasTexture: UInt32
    var masteringHeadroom: Float
    var displayHeadroom: Float
    var diagnosticROIX: Float
    var diagnosticROIY: Float
    var diagnosticROIWidth: Float
    var diagnosticROIHeight: Float
    var diagnosticEnabled: UInt32
    var antiRingingClamp: UInt32 = 0
    var perceptualImpact: Float = 0
    var shoulderMode: UInt32 = 0
}

public struct HDRPresentationDiagnosticSnapshot: Equatable, Sendable {
    public let frameIndex: UInt64
    public let fullFrame: HDRPresentationDiagnostic
    public let roi: HDRPresentationDiagnostic?

    public init(
        frameIndex: UInt64,
        fullFrame: HDRPresentationDiagnostic,
        roi: HDRPresentationDiagnostic?
    ) {
        self.frameIndex = frameIndex
        self.fullFrame = fullFrame
        self.roi = roi
    }
}

private struct HDRPresentationDebugStatsStorage {
    var mappedLuminanceSum: UInt32 = 0
    var mappedLuminanceMax: UInt32 = 0
    var pixelCount: UInt32 = 0
    var roiMappedLuminanceSum: UInt32 = 0
    var roiMappedLuminanceMax: UInt32 = 0
    var roiPixelCount: UInt32 = 0
}

private final class PresentationDebugBufferLifetime: @unchecked Sendable {
    let buffer: MTLBuffer

    init(_ buffer: MTLBuffer) {
        self.buffer = buffer
    }
}

public final class HDRPresentationRenderer: @unchecked Sendable {
    public let device: MTLDevice
    public let pipelineState: MTLRenderPipelineState

    private let samplerState: MTLSamplerState
    /// MetalFX upscale of the processed frame before presentation.
    public var upscaleMode: HDRUpscaleMode = .off
    private lazy var upscaler = PresentationUpscaler(device: device)
    /// What the last presented frame did, for debug output.
    public var upscaleDescription: String { upscaler.lastDescription }
    // The fragment function declares the texture resource unconditionally.
    // This read-only fallback can be shared by in-flight submissions.
    private let fallbackSourceTexture: MTLTexture
    // Diagnostics are opt-in. When disabled, the shader never writes this
    // buffer, so one renderer-owned zeroed instance is safe to share and
    // avoids a per-command allocation on the production path.
    private let fallbackDiagnosticBuffer: MTLBuffer
    private let diagnosticLock = NSLock()
    private var diagnosticsEnabledStorage = false
    private var lastPresentationDiagnosticStorage: HDRPresentationDiagnosticSnapshot?
    private var onNonBlackPresentedStorage: (@Sendable () -> Void)?

    public var diagnosticsEnabled: Bool {
        get {
            diagnosticLock.lock()
            defer { diagnosticLock.unlock() }
            return diagnosticsEnabledStorage
        }
        set {
            diagnosticLock.lock()
            diagnosticsEnabledStorage = newValue
            diagnosticLock.unlock()
        }
    }

    public var lastPresentationDiagnostic: HDRPresentationDiagnosticSnapshot? {
        diagnosticLock.lock()
        defer { diagnosticLock.unlock() }
        return lastPresentationDiagnosticStorage
    }

    /// Called from the command-buffer completion handler when measured mapped
    /// luminance is non-black. Callers should keep the callback thread-safe.
    public var onNonBlackPresented: (@Sendable () -> Void)? {
        get {
            diagnosticLock.lock()
            defer { diagnosticLock.unlock() }
            return onNonBlackPresentedStorage
        }
        set {
            diagnosticLock.lock()
            onNonBlackPresentedStorage = newValue
            diagnosticLock.unlock()
        }
    }

    public init(device: MTLDevice, colorPixelFormat: MTLPixelFormat = .rgba16Float) throws {
        self.device = device
        let library: MTLLibrary
        do {
            library = try HDRMetalLibraryLoader.load(
                device: device,
                bundle: Bundle.module,
                name: "Presentation",
                requiredFunctions: ["presentationVertex", "presentationFragment"]
            ).library
        } catch let failure as HDRMetalLibraryLoader.Failure {
            switch failure {
            case .sourceMissing, .sourceReadFailed:
                throw HDRPlayerError.presentationShaderMissing
            case .compilationFailed(let reason):
                throw HDRPlayerError.presentationShaderCompilationFailed(reason)
            }
        }
        guard let vertex = library.makeFunction(name: "presentationVertex"),
              let fragment = library.makeFunction(name: "presentationFragment") else {
            throw HDRPlayerError.presentationFunctionMissing
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
        do {
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            throw HDRPlayerError.presentationPipelineCreationFailed(String(describing: error))
        }

        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .notMipmapped
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let sampler = device.makeSamplerState(descriptor: samplerDescriptor) else {
            throw HDRPlayerError.presentationSamplerCreationFailed
        }

        let fallbackTextureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: 1,
            height: 1,
            mipmapped: false
        )
        fallbackTextureDescriptor.usage = [.shaderRead]
        fallbackTextureDescriptor.storageMode = .shared
        guard let fallbackSourceTexture = device.makeTexture(descriptor: fallbackTextureDescriptor) else {
            throw HDRPlayerError.presentationPipelineCreationFailed(
                "presentation fallback texture allocation failed"
            )
        }
        guard let fallbackDiagnosticBuffer = device.makeBuffer(
            length: MemoryLayout<HDRPresentationDebugStatsStorage>.stride,
            options: .storageModeShared
        ) else {
            throw HDRPlayerError.presentationPipelineCreationFailed(
                "presentation diagnostic fallback buffer allocation failed"
            )
        }
        fallbackDiagnosticBuffer.contents()
            .assumingMemoryBound(to: HDRPresentationDebugStatsStorage.self)
            .initialize(to: HDRPresentationDebugStatsStorage())

        self.samplerState = sampler
        self.fallbackSourceTexture = fallbackSourceTexture
        self.fallbackDiagnosticBuffer = fallbackDiagnosticBuffer
    }

    @discardableResult
    public func encode(
        texture: MTLTexture?,
        drawable: CAMetalDrawable,
        commandBuffer: MTLCommandBuffer,
        sourceSize: CGSize,
        drawableSize: CGSize,
        orientation: VideoOrientation,
        fallbackToSDR: Bool,
        testPattern: Bool,
        masteringHeadroom: Float,
        displayHeadroom: Float,
        perceptualImpact: Float = 0,
        shoulder: HDRShoulder = .standard,
        diagnosticFrameIndex: UInt64 = 0,
        diagnosticROI: HDRDiagnosticROI? = nil,
        reusesPreviousFrame: Bool = false
    ) -> Bool {
        encode(
            texture: texture,
            targetTexture: drawable.texture,
            commandBuffer: commandBuffer,
            sourceSize: sourceSize,
            drawableSize: drawableSize,
            orientation: orientation,
            fallbackToSDR: fallbackToSDR,
            testPattern: testPattern,
            masteringHeadroom: masteringHeadroom,
            displayHeadroom: displayHeadroom,
            perceptualImpact: perceptualImpact,
            shoulder: shoulder,
            diagnosticFrameIndex: diagnosticFrameIndex,
            diagnosticROI: diagnosticROI,
            reusesPreviousFrame: reusesPreviousFrame,
            present: { commandBuffer.present(drawable) }
        )
    }

    /// Encodes the production presentation shader into an offscreen texture.
    /// This is used by self-contained media verification so CI exercises the
    /// same mapping pipeline without requiring a CAMetalLayer or NSScreen.
    @discardableResult
    public func encodeOffscreen(
        texture: MTLTexture?,
        to outputTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        sourceSize: CGSize,
        drawableSize: CGSize,
        orientation: VideoOrientation,
        fallbackToSDR: Bool,
        testPattern: Bool = false,
        masteringHeadroom: Float,
        displayHeadroom: Float,
        perceptualImpact: Float = 0,
        shoulder: HDRShoulder = .standard,
        diagnosticFrameIndex: UInt64 = 0,
        diagnosticROI: HDRDiagnosticROI? = nil
    ) -> Bool {
        encode(
            texture: texture,
            targetTexture: outputTexture,
            commandBuffer: commandBuffer,
            sourceSize: sourceSize,
            drawableSize: drawableSize,
            orientation: orientation,
            fallbackToSDR: fallbackToSDR,
            testPattern: testPattern,
            masteringHeadroom: masteringHeadroom,
            displayHeadroom: displayHeadroom,
            perceptualImpact: perceptualImpact,
            shoulder: shoulder,
            diagnosticFrameIndex: diagnosticFrameIndex,
            diagnosticROI: diagnosticROI,
            reusesPreviousFrame: false,
            present: nil
        )
    }

    @discardableResult
    private func encode(
        texture: MTLTexture?,
        targetTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        sourceSize: CGSize,
        drawableSize: CGSize,
        orientation: VideoOrientation,
        fallbackToSDR: Bool,
        testPattern: Bool,
        masteringHeadroom: Float,
        displayHeadroom: Float,
        perceptualImpact: Float,
        shoulder: HDRShoulder,
        diagnosticFrameIndex: UInt64,
        diagnosticROI: HDRDiagnosticROI?,
        reusesPreviousFrame: Bool,
        present: (() -> Void)?
    ) -> Bool {
        let geometry = AspectFitGeometry(sourceSize: sourceSize, drawableSize: drawableSize)
        let rect = geometry.normalizedRect
        // Upscale before the presentation pass, to the on-screen size of the
        // video in texture orientation.
        var presented = texture
        if let texture, !testPattern, upscaleMode != .off {
            var target = CGSize(width: rect.width * drawableSize.width, height: rect.height * drawableSize.height)
            if orientation.rotation % 2 == 1 { target = CGSize(width: target.height, height: target.width) }
            presented = upscaler.upscale(texture, mode: upscaleMode, targetPixelSize: target, commandBuffer: commandBuffer,
                                         contentUnchanged: reusesPreviousFrame) ?? texture
        } else {
            upscaler.forgetLastFrame()
        }

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targetTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            return false
        }
        let diagnosticsEnabled = self.diagnosticsEnabled
        let diagnosticLifetime: PresentationDebugBufferLifetime?
        let diagnosticBuffer: MTLBuffer
        if diagnosticsEnabled {
            // This buffer is writable when diagnostics are enabled. Allocate
            // one per command buffer so concurrent submissions never alias a
            // writable resource. The lifetime object is captured by the
            // completion handler below and therefore remains alive until the
            // GPU has retired this submission.
            guard let buffer = device.makeBuffer(
                length: MemoryLayout<HDRPresentationDebugStatsStorage>.stride,
                options: .storageModeShared
            ) else {
                return false
            }
            buffer.contents()
                .assumingMemoryBound(to: HDRPresentationDebugStatsStorage.self)
                .initialize(to: HDRPresentationDebugStatsStorage())
            let lifetime = PresentationDebugBufferLifetime(buffer)
            diagnosticLifetime = lifetime
            diagnosticBuffer = lifetime.buffer
        } else {
            diagnosticLifetime = nil
            diagnosticBuffer = fallbackDiagnosticBuffer
        }
        // The UI stores ROI coordinates with a top-left origin; the vertex
        // shader's local UV has a bottom-left origin.
        let shaderROI = diagnosticROI.map {
            HDRDiagnosticROI(x: $0.x, y: 1 - $0.y - $0.height, width: $0.width, height: $0.height)
        }
        var uniforms = PresentationUniforms(
            destinationRect: SIMD4(
                Float(rect.origin.x),
                Float(rect.origin.y),
                Float(rect.size.width),
                Float(rect.size.height)
            ),
            orientation: orientation.rawValue,
            fallbackToSDR: fallbackToSDR ? 1 : 0,
            testPattern: testPattern ? 1 : 0,
            hasTexture: texture == nil ? 0 : 1,
            masteringHeadroom: masteringHeadroom,
            displayHeadroom: displayHeadroom,
            diagnosticROIX: shaderROI?.x ?? 0,
            diagnosticROIY: shaderROI?.y ?? 0,
            diagnosticROIWidth: shaderROI?.width ?? 0,
            diagnosticROIHeight: shaderROI?.height ?? 0,
            diagnosticEnabled: diagnosticsEnabled ? 1 : 0,
            antiRingingClamp: presented !== texture ? 1 : 0,
            perceptualImpact: perceptualImpact,
            shoulderMode: shoulder.shaderMode
        )
        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PresentationUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PresentationUniforms>.stride, index: 0)
        encoder.setFragmentTexture(presented ?? fallbackSourceTexture, index: 0)
        encoder.setFragmentTexture(texture ?? fallbackSourceTexture, index: 1)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.setFragmentBuffer(diagnosticBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        present?()
        if let diagnosticLifetime {
            commandBuffer.addCompletedHandler { [weak self, diagnosticLifetime] commandBuffer in
                guard commandBuffer.status == .completed else { return }
                self?.updatePresentationDiagnostic(
                    from: diagnosticLifetime.buffer,
                    frameIndex: diagnosticFrameIndex,
                    masteringHeadroom: masteringHeadroom,
                    displayHeadroom: displayHeadroom,
                    roi: diagnosticROI
                )
            }
        }
        return true
    }

    /// Test-only presentation entry point. It uses the same render pipeline as
    /// the CAMetalLayer path but omits drawable presentation, allowing CI to
    /// verify that EDR values above 1.0 survive the shader.
    @discardableResult
    public func encodeTestPattern(
        to outputTexture: MTLTexture,
        commandBuffer: MTLCommandBuffer,
        fallbackToSDR: Bool = false,
        masteringHeadroom: Float = 4.8668838,
        displayHeadroom: Float = 4.8668838,
        perceptualImpact: Float = 0,
        shoulder: HDRShoulder = .standard
    ) -> Bool {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = outputTexture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var uniforms = PresentationUniforms(
            destinationRect: SIMD4(0, 0, 1, 1),
            orientation: VideoOrientation.identity.rawValue,
            fallbackToSDR: fallbackToSDR ? 1 : 0,
            testPattern: 1,
            hasTexture: 0,
            masteringHeadroom: masteringHeadroom,
            displayHeadroom: displayHeadroom,
            diagnosticROIX: 0,
            diagnosticROIY: 0,
            diagnosticROIWidth: 0,
            diagnosticROIHeight: 0,
            diagnosticEnabled: 0,
            perceptualImpact: perceptualImpact,
            shoulderMode: shoulder.shaderMode
        )
        encoder.setRenderPipelineState(pipelineState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PresentationUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PresentationUniforms>.stride, index: 0)
        encoder.setFragmentTexture(fallbackSourceTexture, index: 0)
        encoder.setFragmentTexture(fallbackSourceTexture, index: 1)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        encoder.setFragmentBuffer(fallbackDiagnosticBuffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        encoder.endEncoding()
        return true
    }

    private func updatePresentationDiagnostic(
        from buffer: MTLBuffer,
        frameIndex: UInt64,
        masteringHeadroom: Float,
        displayHeadroom: Float,
        roi: HDRDiagnosticROI?
    ) {
        let storage = buffer.contents().assumingMemoryBound(to: HDRPresentationDebugStatsStorage.self).pointee
        let count = max(storage.pixelCount, 1)
        let full = HDRPresentationDiagnostic(
            masteringHeadroom: masteringHeadroom,
            physicalDisplayHeadroom: displayHeadroom,
            mappedEDRAverage: Float(storage.mappedLuminanceSum) / Float(count) / 256,
            mappedEDRMax: Float(storage.mappedLuminanceMax) / 256
        )
        let roiDiagnostic: HDRPresentationDiagnostic?
        if let roi, !roi.isEmpty, storage.roiPixelCount > 0 {
            roiDiagnostic = HDRPresentationDiagnostic(
                masteringHeadroom: masteringHeadroom,
                physicalDisplayHeadroom: displayHeadroom,
                mappedEDRAverage: Float(storage.roiMappedLuminanceSum) / Float(storage.roiPixelCount) / 256,
                mappedEDRMax: Float(storage.roiMappedLuminanceMax) / 256
            )
        } else {
            roiDiagnostic = nil
        }
        let snapshot = HDRPresentationDiagnosticSnapshot(
            frameIndex: frameIndex,
            fullFrame: full,
            roi: roiDiagnostic
        )
        diagnosticLock.lock()
        lastPresentationDiagnosticStorage = snapshot
        diagnosticLock.unlock()
        let callback = diagnosticLock.withLock { onNonBlackPresentedStorage }
        if let mappedAverage = full.mappedEDRAverage, mappedAverage > 0.001 {
            callback?()
        }
    }
}
