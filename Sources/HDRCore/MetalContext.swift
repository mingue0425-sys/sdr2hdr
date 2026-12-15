import Foundation
import Metal

internal struct HDRShaderParameters {
    var yOffset: Float
    var yScale: Float
    var chromaOffset: Float
    var chromaScale: Float
    var matrixKind: UInt32
    var transferFunction: UInt32
    var gamma: Float
    var outputMode: UInt32
    var toneCurveRevision: UInt32
    var paperWhiteNits: Float
    var peakNits: Float
    var peakRatio: Float
    var highlightStrength: Float
    var contrastStrength: Float
    var saturationCompensation: Float
    var shadowProtection: Float
    var temporalAdaptation: Float
    var masteringHeadroom: Float
    var sceneShadowFloor: Float
    var sceneShadowTop: Float
    var sceneStatisticsValid: UInt32
    var sceneStatisticsReserved: UInt32
    var histogramStrategy: UInt32
    var sceneP01: Float
    var sceneP05: Float
    var sceneP50: Float
    var sceneP90: Float
    var sceneP99: Float
    var diagnosticROIX: Float
    var diagnosticROIY: Float
    var diagnosticROIWidth: Float
    var diagnosticROIHeight: Float
    var diagnosticROIEnabled: UInt32
    var developmentLowMidFadePosition: Float
    var developmentLowMidStrength: Float
    var developmentExpansionController: UInt32
    var developmentExpansionMinimumBudget: Float
    var developmentExpansionHighlightLow: Float
    var developmentExpansionHighlightHigh: Float
    var developmentExpansionRangeLow: Float
    var developmentExpansionRangeHigh: Float
    var developmentExpansionMidtoneLow: Float
    var developmentExpansionMidtoneHigh: Float
    var developmentExpansionCombinedHighlightWeight: Float
    var developmentExpansionCombinedRangeWeight: Float
    var developmentExpansionCombinedMidtoneWeight: Float
    var chromaReconstructionMode: UInt32
    var chromaSampleCenterX: Float
    var chromaSampleCenterY: Float
    var gainGuidanceRadius: UInt32
    var gainGuidanceTolerance: Float
    var gainGuidanceReferencePath: UInt32
    /// `HDRInputPrimaries` raw value; 0 (BT.709) skips the conversion.
    var inputPrimaries: UInt32
    /// Texture-adaptive gate (`HDRGainGuidance`); textureHigh <= textureLow disables it.
    var gainGuidanceTextureLow: Float
    var gainGuidanceTextureHigh: Float
    var gainGuidanceMinimumTolerance: Float
    /// `HDRConfiguration.skinHighlightProtection`; 0 skips it.
    var skinHighlightProtection: Float
    var skinHighlightCeiling: Float
    /// `HDRConfiguration.highlightAreaAwareness`; 0 skips the mask.
    var highlightAreaAwareness: Float
    /// `HDRConfiguration.chromaExpansion`; 1 skips it.
    var chromaExpansion: Float
    /// `HDRConfiguration.effectiveOutputLevel(for:)`; 1 leaves output unchanged.
    var outputLevel: Float
    /// `HDRConfiguration.effectiveYouTubeTrim(for:)`; both 0 skip the trim.
    var youtubeToneTrim: Float
    var youtubeChromaTrim: Float
    /// `HDRConfiguration.broadSurfaceSDR`; 0 skips the broad-surface mask and hold.
    var broadSurfaceSDR: Float
    /// `HDRConfiguration.perceptualImpact`; 0 leaves every value bit-identical.
    var perceptualImpact: Float
    /// `HDRConfiguration.highlightRecovery`; 0 skips the recovery map and step
    /// and leaves every value bit-identical. DRAFT.
    var highlightRecovery: Float
    /// `HDRConfiguration.sdrDequantizeStrength`; 0 leaves every value bit-identical.
    var sdrDequantizeStrength: Float
    /// `HDRConfiguration.sdrDeblockStrength`; 0 leaves every value bit-identical.
    var sdrDeblockStrength: Float
    /// 0 = block estimate, else 64 or 128. Int32 to match Metal `int`.
    var sdrDeblockMaxLevel: Int32
    var sdrDeblockRangeCodes: Float
    var sdrDeblockClampCodes: Float
    /// 0 = union gate, 1 = gradient gate. Int32 to match Metal `int`.
    var sdrDeblockGate: Int32
    /// 1 when the temporal deblock ran (texture 5 then holds its deblocked luma).
    /// Must stay the last field, matching `SDRToHDRParameters` in SDRToHDR.metal.
    var sdrDeblockTemporal: Int32 = 0
}

internal final class MetalContext {
    static let requiredFunctions = [
        "sdrNV12ToHDR", "sdrP010ToHDR", "sdrBGRA8ToHDR",
        "sdrNV12ToHDRDebug", "sdrP010ToHDRDebug", "sdrBGRA8ToHDRDebug",
        "sdrNV12ToHDRGuided", "sdrP010ToHDRGuided", "sdrBGRA8ToHDRGuided",
        "estimateNV12TemporalLuminance", "estimateP010TemporalLuminance",
        "estimateBGRATemporalLuminance",
        "highlightAreaCoverageNV12", "highlightAreaCoverageP010", "highlightAreaCoverageBGRA",
        "highlightAreaMean", "highlightAreaMax", "highlightAreaTent",
        "broadSurfaceCoverageNV12", "broadSurfaceCoverageP010", "broadSurfaceCoverageBGRA"
    ]

    let device: MTLDevice
    /// Which bundled layout supplied the shader library.
    let libraryOrigin: HDRMetalLibraryLoader.Origin
    let commandQueue: MTLCommandQueue
    let textureCache: TextureCache
    /// The kernels that decode a source pixel (`linearizeSignal`). They exist
    /// in two builds: without the YouTube decode trim (every preset whose
    /// effective trim is 0) and with it. The trim is a function constant, so
    /// the build without it carries none of its code.
    struct Kernels {
        let nv12Pipeline: MTLComputePipelineState
        let p010Pipeline: MTLComputePipelineState
        let bgraPipeline: MTLComputePipelineState
        let nv12DebugPipeline: MTLComputePipelineState
        let p010DebugPipeline: MTLComputePipelineState
        let bgraDebugPipeline: MTLComputePipelineState
        /// Gain-guided variants; the plain pipelines carry no guidance code.
        let nv12GuidedPipeline: MTLComputePipelineState
        let p010GuidedPipeline: MTLComputePipelineState
        let bgraGuidedPipeline: MTLComputePipelineState
        let nv12TemporalPipeline: MTLComputePipelineState
        let p010TemporalPipeline: MTLComputePipelineState
        let bgraTemporalPipeline: MTLComputePipelineState
        /// Bright-area coverage pass for area-aware highlights.
        let nv12AreaCoveragePipeline: MTLComputePipelineState
        let p010AreaCoveragePipeline: MTLComputePipelineState
        let bgraAreaCoveragePipeline: MTLComputePipelineState
        /// Coverage pass of the broad-surface mask (HDRWindow).
        let nv12BroadCoveragePipeline: MTLComputePipelineState
        let p010BroadCoveragePipeline: MTLComputePipelineState
        let bgraBroadCoveragePipeline: MTLComputePipelineState
        /// Offline calibration: the main transform at grid points only.
        /// Optional so a library without these kernels still serves playback.
        let nv12SampledPipeline: MTLComputePipelineState?
        let p010SampledPipeline: MTLComputePipelineState?
        let bgraSampledPipeline: MTLComputePipelineState?
        let nv12GuidedSampledPipeline: MTLComputePipelineState?
        let p010GuidedSampledPipeline: MTLComputePipelineState?
        let bgraGuidedSampledPipeline: MTLComputePipelineState?
        /// Dense scene statistics (`sceneStatisticsGridWidth` > 16).
        let nv12DenseTemporalPipeline: MTLComputePipelineState?
        let p010DenseTemporalPipeline: MTLComputePipelineState?
        let bgraDenseTemporalPipeline: MTLComputePipelineState?
        /// SDR luma deblock passes (`sdrDeblockStrength` > 0, NV12 only) and
        /// the luma probe used by tests and the reference check.
        let deblockCellStatsPipeline: MTLComputePipelineState?
        let deblockReducePipeline: MTLComputePipelineState?
        let deblockCornersPipeline: MTLComputePipelineState?
        let deblockProbePipeline: MTLComputePipelineState?
        /// Coverage pass of the highlight-recovery map (DRAFT). Optional so a
        /// library without it still serves playback; the setting then has no
        /// effect.
        let nv12RecoveryCoveragePipeline: MTLComputePipelineState?
        let p010RecoveryCoveragePipeline: MTLComputePipelineState?
        let bgraRecoveryCoveragePipeline: MTLComputePipelineState?
    }

    /// Index of `kYouTubeTrimConstant` in SDRToHDR.metal.
    static let youtubeTrimFunctionConstantIndex = 0
    /// Index of `kYouTubeTrimTableConstant` (uint): the table the trim reads,
    /// `HDRYouTubeTrimTable.rawValue` (0 when the trim is off).
    static let youtubeTrimTableFunctionConstantIndex = 1

    private let library: MTLLibrary
    private let plainKernels: Kernels
    private let trimKernelsLock = NSLock()
    private var trimKernels: [HDRYouTubeTrimTable: Kernels] = [:]
    /// The remaining bright-area mask passes; they read no source pixel.
    let areaMeanPipeline: MTLComputePipelineState
    let areaMaxPipeline: MTLComputePipelineState
    let areaTentPipeline: MTLComputePipelineState
    /// 1x1 zero mask bound when the feature is off (the kernels do not sample it).
    let areaPlaceholderTexture: MTLTexture
    /// 1x1 r32Uint and a zero buffer bound in the temporal deblock's main-kernel slots when it is off (not read).
    let temporalPlaceholderTexture: MTLTexture
    let temporalPlaceholderBuffer: MTLBuffer
    /// The source-independent highlight-recovery passes (DRAFT); nil when the
    /// library lacks them.
    let highlightRecoveryPipelines: HighlightRecoveryPipelines?

    init(device: MTLDevice, commandQueue suppliedQueue: MTLCommandQueue? = nil) throws {
        self.device = device
        guard let commandQueue = suppliedQueue ?? device.makeCommandQueue() else {
            throw HDRProcessorError.commandQueueCreationFailed
        }
        self.commandQueue = commandQueue
        self.textureCache = try TextureCache(device: device)

        let library: MTLLibrary
        do {
            let loaded = try HDRMetalLibraryLoader.load(
                device: device,
                bundle: Bundle.module,
                name: "SDRToHDR",
                requiredFunctions: Self.requiredFunctions
            )
            library = loaded.library
            libraryOrigin = loaded.origin
        } catch let failure as HDRMetalLibraryLoader.Failure {
            switch failure {
            case .sourceMissing: throw HDRProcessorError.shaderSourceMissing
            case .sourceReadFailed(let reason): throw HDRProcessorError.shaderSourceReadFailed(reason)
            case .compilationFailed(let reason): throw HDRProcessorError.shaderCompilationFailed(reason)
            }
        }
        self.library = library
        self.plainKernels = try Self.makeKernels(library: library, device: device, youtubeTrim: false, table: .grid)
        do {
            func areaPipeline(_ name: String) throws -> MTLComputePipelineState {
                guard let function = library.makeFunction(name: name) else {
                    throw HDRProcessorError.shaderFunctionMissing(name)
                }
                return try device.makeComputePipelineState(function: function)
            }
            self.areaMeanPipeline = try areaPipeline("highlightAreaMean")
            self.areaMaxPipeline = try areaPipeline("highlightAreaMax")
            self.areaTentPipeline = try areaPipeline("highlightAreaTent")
        } catch let error as HDRProcessorError {
            throw error
        } catch {
            throw HDRProcessorError.pipelineCreationFailed(String(describing: error))
        }
        let placeholder = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false
        )
        placeholder.usage = [.shaderRead]
        placeholder.storageMode = .shared
        guard let placeholderTexture = device.makeTexture(descriptor: placeholder) else {
            throw HDRProcessorError.outputTextureCreationFailed
        }
        var zero: Float16 = 0
        placeholderTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zero, bytesPerRow: 2)
        self.areaPlaceholderTexture = placeholderTexture
        let uintPlaceholder = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Uint, width: 1, height: 1, mipmapped: false)
        uintPlaceholder.usage = [.shaderRead]
        uintPlaceholder.storageMode = .shared
        guard let temporalTexture = device.makeTexture(descriptor: uintPlaceholder),
              let temporalBuffer = device.makeBuffer(length: 256, options: .storageModeShared) else {
            throw HDRProcessorError.outputTextureCreationFailed
        }
        var zeroWord: UInt32 = 0
        temporalTexture.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &zeroWord, bytesPerRow: 4)
        memset(temporalBuffer.contents(), 0, 256)
        self.temporalPlaceholderTexture = temporalTexture
        self.temporalPlaceholderBuffer = temporalBuffer
        self.highlightRecoveryPipelines = HighlightRecoveryPipelines(library: library, device: device)
    }

    /// The kernels for a frame. The build with the trim reading `table` is
    /// compiled the first time a frame needs it.
    private var plainPipelines: [String: MTLComputePipelineState] = [:]

    /// A kernel that reads no function constant (the temporal deblock passes), built once.
    func plainPipeline(named name: String) throws -> MTLComputePipelineState {
        trimKernelsLock.lock()
        defer { trimKernelsLock.unlock() }
        if let built = plainPipelines[name] { return built }
        guard let function = library.makeFunction(name: name) else { throw HDRProcessorError.shaderFunctionMissing(name) }
        do {
            let built = try device.makeComputePipelineState(function: function)
            plainPipelines[name] = built
            return built
        } catch {
            throw HDRProcessorError.pipelineCreationFailed(String(describing: error))
        }
    }

    func kernels(youtubeTrim: Bool, table: HDRYouTubeTrimTable = .grid) throws -> Kernels {
        guard youtubeTrim else { return plainKernels }
        trimKernelsLock.lock()
        defer { trimKernelsLock.unlock() }
        if let built = trimKernels[table] { return built }
        let built = try Self.makeKernels(library: library, device: device, youtubeTrim: true, table: table)
        trimKernels[table] = built
        return built
    }

    var trimKernelsLoaded: Bool {
        trimKernelsLock.lock()
        defer { trimKernelsLock.unlock() }
        return !trimKernels.isEmpty
    }

    func trimKernelsLoaded(table: HDRYouTubeTrimTable) -> Bool {
        trimKernelsLock.lock()
        defer { trimKernelsLock.unlock() }
        return trimKernels[table] != nil
    }

    private static func makeKernels(
        library: MTLLibrary, device: MTLDevice, youtubeTrim: Bool, table: HDRYouTubeTrimTable
    ) throws -> Kernels {
        let constants = MTLFunctionConstantValues()
        var compiled = youtubeTrim
        constants.setConstantValue(&compiled, type: .bool, index: youtubeTrimFunctionConstantIndex)
        // The table, and with tables 3 and 4 the colour step after the curve.
        var tableValue: UInt32 = youtubeTrim ? table.rawValue : 0
        constants.setConstantValue(&tableValue, type: .uint, index: youtubeTrimTableFunctionConstantIndex)
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard library.functionNames.contains(name) else {
                throw HDRProcessorError.shaderFunctionMissing(name)
            }
            do {
                let function = try library.makeFunction(name: name, constantValues: constants)
                return try device.makeComputePipelineState(function: function)
            } catch {
                throw HDRProcessorError.pipelineCreationFailed(String(describing: error))
            }
        }
        return Kernels(
            nv12Pipeline: try pipeline("sdrNV12ToHDR"),
            p010Pipeline: try pipeline("sdrP010ToHDR"),
            bgraPipeline: try pipeline("sdrBGRA8ToHDR"),
            nv12DebugPipeline: try pipeline("sdrNV12ToHDRDebug"),
            p010DebugPipeline: try pipeline("sdrP010ToHDRDebug"),
            bgraDebugPipeline: try pipeline("sdrBGRA8ToHDRDebug"),
            nv12GuidedPipeline: try pipeline("sdrNV12ToHDRGuided"),
            p010GuidedPipeline: try pipeline("sdrP010ToHDRGuided"),
            bgraGuidedPipeline: try pipeline("sdrBGRA8ToHDRGuided"),
            nv12TemporalPipeline: try pipeline("estimateNV12TemporalLuminance"),
            p010TemporalPipeline: try pipeline("estimateP010TemporalLuminance"),
            bgraTemporalPipeline: try pipeline("estimateBGRATemporalLuminance"),
            nv12AreaCoveragePipeline: try pipeline("highlightAreaCoverageNV12"),
            p010AreaCoveragePipeline: try pipeline("highlightAreaCoverageP010"),
            bgraAreaCoveragePipeline: try pipeline("highlightAreaCoverageBGRA"),
            nv12BroadCoveragePipeline: try pipeline("broadSurfaceCoverageNV12"),
            p010BroadCoveragePipeline: try pipeline("broadSurfaceCoverageP010"),
            bgraBroadCoveragePipeline: try pipeline("broadSurfaceCoverageBGRA"),
            nv12SampledPipeline: try? pipeline("sdrNV12ToHDRSampled"),
            p010SampledPipeline: try? pipeline("sdrP010ToHDRSampled"),
            bgraSampledPipeline: try? pipeline("sdrBGRA8ToHDRSampled"),
            nv12GuidedSampledPipeline: try? pipeline("sdrNV12ToHDRGuidedSampled"),
            p010GuidedSampledPipeline: try? pipeline("sdrP010ToHDRGuidedSampled"),
            bgraGuidedSampledPipeline: try? pipeline("sdrBGRA8ToHDRGuidedSampled"),
            nv12DenseTemporalPipeline: try? pipeline("estimateNV12TemporalLuminanceDense"),
            p010DenseTemporalPipeline: try? pipeline("estimateP010TemporalLuminanceDense"),
            bgraDenseTemporalPipeline: try? pipeline("estimateBGRATemporalLuminanceDense"),
            deblockCellStatsPipeline: try? pipeline("sdrDeblockCellStats"),
            deblockReducePipeline: try? pipeline("sdrDeblockReduce"),
            deblockCornersPipeline: try? pipeline("sdrDeblockCorners"),
            deblockProbePipeline: try? pipeline("sdrDeblockLumaProbe"),
            nv12RecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageNV12"),
            p010RecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageP010"),
            bgraRecoveryCoveragePipeline: try? pipeline("highlightRecoveryCoverageBGRA")
        )
    }

    func threadgroupSize(for pipeline: MTLComputePipelineState) -> MTLSize {
        let executionWidth = max(1, pipeline.threadExecutionWidth)
        let maxThreads = max(executionWidth, pipeline.maxTotalThreadsPerThreadgroup)
        let y = max(1, min(8, maxThreads / executionWidth))
        return MTLSize(width: executionWidth, height: y, depth: 1)
    }
}
