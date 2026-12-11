import Foundation
import Metal

/// Atlas and corner textures of the SDR luma deblock for one decoded-frame
/// size. The size is the input Y plane's: the codec's block grid belongs to
/// the decoded resolution, not to any scaled output.
struct DeblockTextures {
    let width: Int
    let height: Int
    /// rgba32Float: (mean, min, max, pixel count) per group, levels 8...128 stacked.
    let atlas: MTLTexture
    /// r32Float: corner weights per level.
    let corners: MTLTexture
}

enum DeblockLayout {
    static let levels = [8, 16, 32, 64, 128]

    static func groups(_ pixels: Int, _ level: Int) -> Int { (pixels + level - 1) / level }

    /// Size of the atlas (levels stacked) and of the corner texture (each level + 2 rows).
    static func size(width: Int, height: Int) -> (columns: Int, atlasRows: Int, cornerColumns: Int, cornerRows: Int) {
        var atlasRows = 0
        var cornerRows = 0
        for level in levels {
            atlasRows += groups(height, level)
            cornerRows += groups(height, level) + 2
        }
        let columns = groups(width, 8)
        return (columns, atlasRows, columns + 2, cornerRows)
    }

    static func makeTextures(device: MTLDevice, width: Int, height: Int) -> DeblockTextures? {
        let size = size(width: width, height: height)
        let atlasDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: size.columns, height: size.atlasRows, mipmapped: false
        )
        atlasDescriptor.usage = [.shaderRead, .shaderWrite]
        atlasDescriptor.storageMode = .private
        let cornerDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: size.cornerColumns, height: size.cornerRows, mipmapped: false
        )
        cornerDescriptor.usage = [.shaderRead, .shaderWrite]
        cornerDescriptor.storageMode = .private
        guard let atlas = device.makeTexture(descriptor: atlasDescriptor),
              let corners = device.makeTexture(descriptor: cornerDescriptor) else { return nil }
        return DeblockTextures(width: width, height: height, atlas: atlas, corners: corners)
    }

    /// Encodes the cell statistics, the 8 -> 128 reduction and the corner
    /// weights. The main kernel (or the probe) then reads atlas and corners.
    static func encode(
        _ encoder: MTLComputeCommandEncoder, context: MetalContext, kernels: MetalContext.Kernels,
        y: MTLTexture, textures: DeblockTextures, configuration: HDRConfiguration
    ) throws {
        guard let cellStats = kernels.deblockCellStatsPipeline,
              let reduce = kernels.deblockReducePipeline,
              let cornersPipeline = kernels.deblockCornersPipeline else {
            throw HDRProcessorError.shaderFunctionMissing("sdrDeblockCellStats/Reduce/Corners")
        }
        let width = y.width
        let height = y.height
        let cellRows = groups(height, 8)
        var frameSize = SIMD2<UInt32>(UInt32(width), UInt32(height))
        // 1. Cell statistics, one thread per 8x8 cell.
        encoder.setComputePipelineState(cellStats)
        encoder.setTexture(y, index: 0)
        encoder.setTexture(textures.atlas, index: 1)
        encoder.dispatchThreads(
            MTLSize(width: groups(width, 8), height: cellRows, depth: 1),
            threadsPerThreadgroup: context.threadgroupSize(for: cellStats)
        )
        // 2. Reduce 8 -> 16 -> 32 -> 64 -> 128; each pass reads the rows the previous one wrote.
        encoder.setComputePipelineState(reduce)
        encoder.setTexture(textures.atlas, index: 0)
        for from in [8, 16, 32, 64] {
            encoder.memoryBarrier(resources: [textures.atlas])
            var levels = SIMD2<UInt32>(UInt32(from), UInt32(cellRows))
            encoder.setBytes(&levels, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
            encoder.setBytes(&frameSize, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            encoder.dispatchThreads(
                MTLSize(width: groups(width, from * 2), height: groups(height, from * 2), depth: 1),
                threadsPerThreadgroup: context.threadgroupSize(for: reduce)
            )
        }
        encoder.memoryBarrier(resources: [textures.atlas])
        // 3. Corner weights per level; levels above the cap are never read.
        encoder.setComputePipelineState(cornersPipeline)
        encoder.setTexture(textures.atlas, index: 0)
        encoder.setTexture(textures.corners, index: 1)
        var gate = SIMD2<Float>(configuration.sdrDeblockRangeCodes, configuration.sdrDeblockGradientGate ? 1 : 0)
        let cap = configuration.sdrDeblockMaxLevel == 0 ? 32 : configuration.sdrDeblockMaxLevel
        for level in levels where level <= cap {
            var params = SIMD4<UInt32>(UInt32(level), UInt32(cellRows), UInt32(width), UInt32(height))
            encoder.setBytes(&params, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
            encoder.setBytes(&gate, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            encoder.dispatchThreads(
                MTLSize(width: groups(width, level) + 2, height: groups(height, level) + 2, depth: 1),
                threadsPerThreadgroup: context.threadgroupSize(for: cornersPipeline)
            )
        }
        encoder.memoryBarrier(resources: [textures.corners])
    }
}

/// Runs the deblock alone on an 8-bit luma plane and returns the stored
/// values it feeds to the curve, in 8-bit codes (the centre code where it
/// does not act). For tests and the check against tools/deblock-reference.
public final class HDRDeblockProbe {
    private let context: MetalContext
    private let kernels: MetalContext.Kernels
    private var resources: (width: Int, height: Int, y: MTLTexture, textures: DeblockTextures, output: MTLBuffer)?

    public init(device: MTLDevice) throws {
        context = try MetalContext(device: device)
        kernels = try context.kernels(youtubeTrim: false)
    }

    public func luma(codes: [UInt8], width: Int, height: Int, configuration: HDRConfiguration) throws -> [Float] {
        guard width > 0, height > 0, codes.count == width * height else { throw HDRProcessorError.invalidDimensions }
        let configuration = try configuration.validated()
        guard let probe = kernels.deblockProbePipeline else {
            throw HDRProcessorError.shaderFunctionMissing("sdrDeblockLumaProbe")
        }
        if resources?.width != width || resources?.height != height {
            let device = context.device
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false
            )
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .shared
            guard let y = device.makeTexture(descriptor: descriptor),
                  let textures = DeblockLayout.makeTextures(device: device, width: width, height: height),
                  let output = device.makeBuffer(length: width * height * MemoryLayout<Float>.stride,
                                                 options: .storageModeShared)
            else { throw HDRProcessorError.outputTextureCreationFailed }
            resources = (width, height, y, textures, output)
        }
        let (_, _, y, textures, output) = resources!
        codes.withUnsafeBytes { bytes in
            y.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                      withBytes: bytes.baseAddress!, bytesPerRow: width)
        }
        guard let command = context.commandQueue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else {
            throw HDRProcessorError.commandEncoderCreationFailed
        }
        try DeblockLayout.encode(encoder, context: context, kernels: kernels, y: y, textures: textures,
                                 configuration: configuration)
        encoder.setComputePipelineState(probe)
        encoder.setTexture(y, index: 0)
        encoder.setTexture(textures.atlas, index: 5)
        encoder.setTexture(textures.corners, index: 6)
        var params = SIMD4<Float>(configuration.sdrDeblockStrength, configuration.sdrDeblockClampCodes,
                                  configuration.sdrDeblockRangeCodes, configuration.sdrDeblockGrainGuard ? 1 : 0)
        var modes = SIMD2<Int32>(Int32(configuration.sdrDeblockMaxLevel), configuration.sdrDeblockGradientGate ? 1 : 0)
        encoder.setBytes(&params, length: MemoryLayout<SIMD4<Float>>.stride, index: 0)
        encoder.setBytes(&modes, length: MemoryLayout<SIMD2<Int32>>.stride, index: 1)
        encoder.setBuffer(output, offset: 0, index: 2)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: context.threadgroupSize(for: probe))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw HDRProcessorError.pipelineCreationFailed(String(describing: error)) }
        let pointer = output.contents().bindMemory(to: Float.self, capacity: width * height)
        return Array(UnsafeBufferPointer(start: pointer, count: width * height))
    }
}
