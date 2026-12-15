import Foundation
import Metal

// Highlight recovery (`HDRConfiguration.highlightRecovery`): the passes that
// build the per-frame recovery map sampled by the main kernels.
//
// DRAFT, NOT YET COMPILED OR RUN. Written without a Swift or Metal compiler;
// the arithmetic was checked through a CPU port that follows the Metal
// kernels and this encoder's dispatch order (tools/highlight-recovery/
// metal_port.py, compare_metal_port.py, PORT_MATCH.md). See
// docs/HIGHLIGHT_RECOVERY_METAL.md for what the Mac has to check.

/// Twin of `HighlightRecoveryDispatchParameters` in SDRToHDR.metal (same
/// field order; SIMD2<UInt32> has the size and alignment of Metal's uint2).
struct HighlightRecoveryDispatchParameters {
    var mapSize: SIMD2<UInt32> = .zero
    var mapScale: UInt32 = 1
    var jumpStep: Int32 = 1
    var sourceSize: SIMD2<UInt32> = .zero
    var targetSize: SIMD2<UInt32> = .zero
    var pullMode: UInt32 = 0
    var radiusLevels: UInt32 = 1
    var maxWithinLevel: UInt32 = 0
    var maxLevels: UInt32 = 1
    var levelSizes: (
        SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>,
        SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>, SIMD2<UInt32>
    ) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
    /// 1: the coverage pass also stores each cell's max c_all and a cell is
    /// inside when any of its pixels is fully clipped (see
    /// `highlightRecoveryInside`). Only changes anything when the map is
    /// smaller than the frame (1080p and up).
    var insideMaxPool: UInt32 = 1

    mutating func setLevelSize(_ index: Int, _ size: SIMD2<UInt32>) {
        withUnsafeMutableBytes(of: &levelSizes) { raw in
            raw.storeBytes(of: size, toByteOffset: index * MemoryLayout<SIMD2<UInt32>>.stride, as: SIMD2<UInt32>.self)
        }
    }
}

/// The geometry of one frame size's maps. Mirrors metal_port.py
/// (map_scale_for, level_sizes, radius_levels, max_within_level, jump_steps).
struct HighlightRecoveryGeometry: Equatable {
    /// Levels of the max pyramid the final pass can read
    /// (`array<texture2d<...>, 13>` in highlightRecoveryFinalMap).
    static let maxLevels = 13
    /// Twin of kHighlightRecoverySizeHigh.
    static let sizeHigh: Float = 0.12

    let frameWidth: Int
    let frameHeight: Int
    /// Source pixels per map cell on each axis: about 960 cells across
    /// (1/4 at 3840, 1/2 at 1920, 1 below 1920).
    let mapScale: Int
    let mapWidth: Int
    let mapHeight: Int
    /// Sizes (width, height) of every pyramid level, level 0 first, halving
    /// with rounding up until 1x1.
    let levelSizes: [(width: Int, height: Int)]
    /// Levels local_max_radius may use: halving until the shorter side is 1.
    let radiusLevels: Int
    let maxWithinLevel: Int
    let jumpSteps: [Int]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frameWidth == rhs.frameWidth && lhs.frameHeight == rhs.frameHeight
    }

    /// Map cells across: 960 unless `SDR2HDR_HR_MAP_CELLS` (120...3840) asks for
    /// another, for cost measurements only (480 gives 1/8 maps at 4K).
    static let targetCells: Int = {
        guard let raw = ProcessInfo.processInfo.environment["SDR2HDR_HR_MAP_CELLS"], let value = Int(raw) else { return 960 }
        return min(max(value, 120), 3840)
    }()

    init?(frameWidth: Int, frameHeight: Int) {
        let scale = max(1, frameWidth / Self.targetCells)
        let width = frameWidth / scale, height = frameHeight / scale
        guard width > 0, height > 0 else { return nil }
        var sizes = [(width: width, height: height)]
        while max(sizes[sizes.count - 1].width, sizes[sizes.count - 1].height) > 1 {
            let last = sizes[sizes.count - 1]
            sizes.append(((last.width + 1) / 2, (last.height + 1) / 2))
        }
        guard sizes.count <= Self.maxLevels else { return nil }
        var radiusLevels = 1
        var w = width, h = height
        while min(w, h) > 1 {
            w = (w + 1) / 2; h = (h + 1) / 2
            radiusLevels += 1
        }
        let radius = Self.sizeHigh * Float(height)
        let maxWithin = max(0, Int(ceil(log2(max(radius / 2, 1)))))
        var steps: [Int] = []
        var step = 1 << Int(ceil(log2(Double(max(width, height)))))
        while step >= 1 { steps.append(step); step /= 2 }

        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.mapScale = scale
        self.mapWidth = width
        self.mapHeight = height
        self.levelSizes = sizes
        self.radiusLevels = radiusLevels
        self.maxWithinLevel = maxWithin
        self.jumpSteps = steps
    }

    /// The max-pool inside test is on unless `SDR2HDR_HR_MAXPOOL=0` is set
    /// (an A/B switch for flicker measurements; recovery itself stays off
    /// unless `highlightRecovery` > 0).
    static let insideMaxPool: Bool = ProcessInfo.processInfo.environment["SDR2HDR_HR_MAXPOOL"] != "0"

    func baseParameters() -> HighlightRecoveryDispatchParameters {
        var p = HighlightRecoveryDispatchParameters()
        p.insideMaxPool = Self.insideMaxPool ? 1 : 0
        p.mapSize = SIMD2(UInt32(mapWidth), UInt32(mapHeight))
        p.mapScale = UInt32(mapScale)
        p.radiusLevels = UInt32(radiusLevels)
        p.maxWithinLevel = UInt32(maxWithinLevel)
        p.maxLevels = UInt32(levelSizes.count)
        for (index, size) in levelSizes.enumerated() {
            p.setLevelSize(index, SIMD2(UInt32(size.width), UInt32(size.height)))
        }
        return p
    }
}

/// The textures for one frame size. Kept per output lease, like the area
/// mask, so frames in flight never share them. At 3840x2160 (maps 960x540)
/// this is about 90 MB per lease (Float32 everywhere, so the GPU can be
/// checked against the port first); half-float pyramids, or one set shared
/// by all leases, are the obvious savings once it is.
final class HighlightRecoveryResources {
    let geometry: HighlightRecoveryGeometry
    /// Mean linear RGB and c_any (A); mean c_all and, with the max-pool
    /// inside test, max c_all (B, RG32Float).
    let cellsA: MTLTexture
    let cellsB: MTLTexture
    /// Jump-flood seeds, ping-pong (RGBA32Sint).
    let seeds: (a: MTLTexture, b: MTLTexture)
    /// d and od (RG32Float).
    let distances: MTLTexture
    /// Max pyramid of d (R32Float), one texture per level.
    let maxLevels: [MTLTexture]
    /// Push pyramids (RGBA32Float), one texture per level.
    let colourLevels: [MTLTexture]
    let slopeLevels: [MTLTexture]
    /// Pull results, level-0-sized ping-pong pairs (RGBA32Float).
    let colourPull: (a: MTLTexture, b: MTLTexture)
    let slopePull: (a: MTLTexture, b: MTLTexture)
    /// The map sampled by the main kernels (RGBA32Float): q.rgb, peak stops.
    let map: MTLTexture

    init(device: MTLDevice, geometry: HighlightRecoveryGeometry) throws {
        self.geometry = geometry
        func make(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false
            )
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw HDRProcessorError.outputTextureCreationFailed
            }
            return texture
        }
        let w = geometry.mapWidth, h = geometry.mapHeight
        cellsA = try make(.rgba32Float, w, h)
        cellsB = try make(.rg32Float, w, h)
        seeds = (try make(.rgba32Sint, w, h), try make(.rgba32Sint, w, h))
        distances = try make(.rg32Float, w, h)
        maxLevels = try geometry.levelSizes.map { try make(.r32Float, $0.width, $0.height) }
        colourLevels = try geometry.levelSizes.map { try make(.rgba32Float, $0.width, $0.height) }
        slopeLevels = try geometry.levelSizes.map { try make(.rgba32Float, $0.width, $0.height) }
        colourPull = (try make(.rgba32Float, w, h), try make(.rgba32Float, w, h))
        slopePull = (try make(.rgba32Float, w, h), try make(.rgba32Float, w, h))
        map = try make(.rgba32Float, w, h)
    }
}

/// The source-independent passes. Optional in `MetalContext`: a library
/// without them leaves the feature unavailable (the setting then has no
/// effect) instead of failing playback.
struct HighlightRecoveryPipelines {
    let prepare: MTLComputePipelineState
    let jumpFlood: MTLComputePipelineState
    let distance: MTLComputePipelineState
    let maxDown: MTLComputePipelineState
    let ringGlow: MTLComputePipelineState
    let pushDown: MTLComputePipelineState
    let pullUp: MTLComputePipelineState
    let finalMap: MTLComputePipelineState

    static let functionNames = [
        "highlightRecoveryPrepare", "highlightRecoveryJumpFlood", "highlightRecoveryDistance",
        "highlightRecoveryMaxDown", "highlightRecoveryRingGlow", "highlightRecoveryPushDown",
        "highlightRecoveryPullUp", "highlightRecoveryFinalMap"
    ]

    init?(library: MTLLibrary, device: MTLDevice) {
        func pipeline(_ name: String) -> MTLComputePipelineState? {
            guard let function = library.makeFunction(name: name) else { return nil }
            return try? device.makeComputePipelineState(function: function)
        }
        guard let prepare = pipeline("highlightRecoveryPrepare"),
              let jumpFlood = pipeline("highlightRecoveryJumpFlood"),
              let distance = pipeline("highlightRecoveryDistance"),
              let maxDown = pipeline("highlightRecoveryMaxDown"),
              let ringGlow = pipeline("highlightRecoveryRingGlow"),
              let pushDown = pipeline("highlightRecoveryPushDown"),
              let pullUp = pipeline("highlightRecoveryPullUp"),
              let finalMap = pipeline("highlightRecoveryFinalMap") else { return nil }
        self.prepare = prepare
        self.jumpFlood = jumpFlood
        self.distance = distance
        self.maxDown = maxDown
        self.ringGlow = ringGlow
        self.pushDown = pushDown
        self.pullUp = pullUp
        self.finalMap = finalMap
    }
}

enum HighlightRecoveryEncoder {
    /// Encodes every pass that builds `resources.map` for this frame into
    /// `encoder`, ahead of the main kernel. `bindSource` binds the frame's
    /// input textures for the coverage pass (Y at 0, UV at 1, then cellsA and
    /// cellsB; or BGRA at 0, then cellsA and cellsB) and returns the index of
    /// the first free texture slot.
    static func encode(
        encoder: MTLComputeCommandEncoder,
        context: MetalContext,
        pipelines: HighlightRecoveryPipelines,
        coverage: MTLComputePipelineState,
        resources: HighlightRecoveryResources,
        shaderParameters: inout HDRShaderParameters,
        bindSource: (MTLComputeCommandEncoder) -> Int
    ) {
        let g = resources.geometry
        var r = g.baseParameters()
        let mapGrid = MTLSize(width: g.mapWidth, height: g.mapHeight, depth: 1)
        func dispatch(_ pipeline: MTLComputePipelineState, _ grid: MTLSize) {
            encoder.setBytes(&r, length: MemoryLayout<HighlightRecoveryDispatchParameters>.stride, index: 1)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: context.threadgroupSize(for: pipeline))
        }
        func grid(_ size: (width: Int, height: Int)) -> MTLSize { MTLSize(width: size.width, height: size.height, depth: 1) }
        func simd(_ size: (width: Int, height: Int)) -> SIMD2<UInt32> { SIMD2(UInt32(size.width), UInt32(size.height)) }

        // 1. coverage
        encoder.setComputePipelineState(coverage)
        let first = bindSource(encoder)
        encoder.setTexture(resources.cellsA, index: first)
        encoder.setTexture(resources.cellsB, index: first + 1)
        encoder.setBytes(&shaderParameters, length: MemoryLayout<HDRShaderParameters>.stride, index: 0)
        dispatch(coverage, mapGrid)

        // 2. prepare
        encoder.setComputePipelineState(pipelines.prepare)
        encoder.setTexture(resources.cellsA, index: 0)
        encoder.setTexture(resources.cellsB, index: 1)
        encoder.setTexture(resources.colourLevels[0], index: 2)
        encoder.setTexture(resources.seeds.a, index: 3)
        dispatch(pipelines.prepare, mapGrid)

        // 3. jump flooding, ping-pong a -> b -> a ...
        encoder.setComputePipelineState(pipelines.jumpFlood)
        var seedSource = resources.seeds.a, seedDestination = resources.seeds.b
        for step in g.jumpSteps {
            r.jumpStep = Int32(step)
            encoder.setTexture(seedSource, index: 0)
            encoder.setTexture(seedDestination, index: 1)
            dispatch(pipelines.jumpFlood, mapGrid)
            swap(&seedSource, &seedDestination)
        }

        // 4. distances (seedSource holds the last pass's output)
        encoder.setComputePipelineState(pipelines.distance)
        encoder.setTexture(seedSource, index: 0)
        encoder.setTexture(resources.cellsB, index: 1)
        encoder.setTexture(resources.distances, index: 2)
        encoder.setTexture(resources.maxLevels[0], index: 3)
        dispatch(pipelines.distance, mapGrid)

        // 5. max pyramid
        encoder.setComputePipelineState(pipelines.maxDown)
        for level in 1..<g.levelSizes.count {
            r.sourceSize = simd(g.levelSizes[level - 1])
            r.targetSize = simd(g.levelSizes[level])
            encoder.setTexture(resources.maxLevels[level - 1], index: 0)
            encoder.setTexture(resources.maxLevels[level], index: 1)
            dispatch(pipelines.maxDown, grid(g.levelSizes[level]))
        }

        // 6. rim slope and glow
        encoder.setComputePipelineState(pipelines.ringGlow)
        encoder.setTexture(resources.cellsA, index: 0)
        encoder.setTexture(resources.cellsB, index: 1)
        encoder.setTexture(resources.distances, index: 2)
        encoder.setTexture(resources.slopeLevels[0], index: 3)
        dispatch(pipelines.ringGlow, mapGrid)

        // 7. push-pull, both pyramids. Push: level L-1 -> L. Pull: from the
        // top (the push level itself) down to level 0, ping-pong, so the
        // result ends in the returned texture.
        func pushPull(_ levels: [MTLTexture], _ pull: (a: MTLTexture, b: MTLTexture), mode: UInt32) -> MTLTexture {
            encoder.setComputePipelineState(pipelines.pushDown)
            for level in 1..<g.levelSizes.count {
                r.sourceSize = simd(g.levelSizes[level - 1])
                r.targetSize = simd(g.levelSizes[level])
                encoder.setTexture(levels[level - 1], index: 0)
                encoder.setTexture(levels[level], index: 1)
                dispatch(pipelines.pushDown, grid(g.levelSizes[level]))
            }
            encoder.setComputePipelineState(pipelines.pullUp)
            r.pullMode = mode
            var coarse = levels[g.levelSizes.count - 1]
            var destination = pull.a, spare = pull.b
            for level in stride(from: g.levelSizes.count - 2, through: 0, by: -1) {
                r.sourceSize = simd(g.levelSizes[level + 1])
                r.targetSize = simd(g.levelSizes[level])
                encoder.setTexture(levels[level], index: 0)
                encoder.setTexture(coarse, index: 1)
                encoder.setTexture(destination, index: 2)
                dispatch(pipelines.pullUp, grid(g.levelSizes[level]))
                coarse = destination
                swap(&destination, &spare)
            }
            return coarse
        }
        let colour = pushPull(resources.colourLevels, resources.colourPull, mode: 0)
        let slope = pushPull(resources.slopeLevels, resources.slopePull, mode: 1)

        // 8. the map
        encoder.setComputePipelineState(pipelines.finalMap)
        encoder.setTexture(colour, index: 0)
        encoder.setTexture(slope, index: 1)
        encoder.setTexture(resources.distances, index: 2)
        encoder.setTexture(resources.map, index: 3)
        for index in 0..<HighlightRecoveryGeometry.maxLevels {
            // Unused array slots get level 0; the kernel never reads them.
            let texture = index < resources.maxLevels.count ? resources.maxLevels[index] : resources.maxLevels[0]
            encoder.setTexture(texture, index: 4 + index)
        }
        dispatch(pipelines.finalMap, mapGrid)
    }
}
