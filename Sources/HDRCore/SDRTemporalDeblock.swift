import Foundation
import Metal

/// The temporal SDR luma deblock: tools/deblock-reference/motion.py
/// (\`MotionDeblock\`, round 4) on the GPU, with the frame-wide decisions on
/// the CPU. Stage map: docs/deblock-eval/TEMPORAL_METAL.md.
///
/// Per frame: (1) profile sums of the frame and the running average, then the
/// global and tile motion search on the CPU; (2) per-cell predictor choice on
/// the GPU, then the cut test and the per-cell state on the CPU; (3) the
/// average update, the single-frame (clean) or cells-gate (grain) pyramid,
/// the hold and the deblocked luma. Each stage is committed and waited for,
/// so the caller only reads \`output\` (r32Float, codes, -1 where it does not act).
final class TemporalDeblockEngine {
    // MotionDeblock / TemporalDeblock defaults (round 4 pick).
    static let alpha = 0.125
    static let resetDetail = 0.75
    static let deadband = 0.05
    static let grainOn = 0.05
    static let allowanceK = 8.0
    static let slackK = 6.0
    static let maxShift = 64
    static let tile = 64
    static let tileReach = 8
    static let minGain = 0.2
    static let cutShare = 0.5
    static let cutLevel = 2.0
    static let fadeFrames = 8.0
    static let holdK: Float = 0.875
    static let holdBand: Float = 0.6
    static let holdSoft: Float = 0.75
    static let cell = 8

    struct Decisions: Codable {
        var frame: Int
        var path: String
        var cut: Bool
        var restart: Bool
        var globalShift: [Int]?
        var tiles: [[Int]]?
        var movedShare: Double
        var resetShare: Double
        var noiseMedian: Double
        var noiseCountMax: Double
        var gpuMilliseconds: Double
        var cpuMilliseconds: Double
        var wallMilliseconds: Double
        /// Cut test inputs: share of cells reset, and of cells whose mean moved by more than cut_level.
        var resetCellShare: Double = 0
        var levelCellShare: Double = 0
        /// GPU time of each command buffer: profiles, candidates, filter.
        var stageMilliseconds: [Double] = []
    }

    private struct Pipelines {
        let columnSums, rowSums, candidates, update, cellStats, reduce, corners, smooth, holdPartial, holdFinal, output: MTLComputePipelineState
    }

    private struct Resources {
        let width: Int, height: Int, cellsX: Int, cellsY: Int, tilesX: Int, tilesY: Int
        let averages: [MTLTexture]
        let held: MTLTexture, heldWeight: MTLTexture, smooth: MTLTexture
        /// A ring of three, so a frame still being converted keeps its own (up to three frames in flight).
        let outputs: [MTLTexture]
        let deblock: DeblockTextures
        let atlas2: MTLTexture
        let plane: MTLTexture
        let columnSums: MTLBuffer, rowSums: MTLBuffer, tileShifts: MTLBuffer
        let stats: MTLBuffer, choice: MTLBuffer, cellUpdate: MTLBuffer, gate: MTLBuffer, confidence: MTLBuffer
        let partials: MTLBuffer, holdMean: MTLBuffer
    }

    private let context: MetalContext
    private let kernels: MetalContext.Kernels
    private let pipelines: Pipelines
    private var resources: Resources?
    private var current = 0
    private var outputIndex = 0
    private var started = false
    private var heldValid = false
    private var frameIndex = 0
    // Per-cell state (Double, like the reference).
    private var variance: [Double] = []
    private var noise: [Double] = []
    private var count: [Double] = []
    private var noiseCount: [Double] = []

    init(context: MetalContext, kernels: MetalContext.Kernels) throws {
        self.context = context
        self.kernels = kernels
        func make(_ name: String) throws -> MTLComputePipelineState { try context.plainPipeline(named: name) }
        pipelines = Pipelines(
            columnSums: try make("sdrTemporalColumnSums"), rowSums: try make("sdrTemporalRowSums"),
            candidates: try make("sdrTemporalCandidates"), update: try make("sdrTemporalUpdateAverage"),
            cellStats: try make("sdrTemporalCellStats"), reduce: try make("sdrTemporalReduce"),
            corners: try make("sdrTemporalCorners"), smooth: try make("sdrTemporalSmooth"),
            holdPartial: try make("sdrTemporalHoldPartial"), holdFinal: try make("sdrTemporalHoldFinal"),
            output: try make("sdrTemporalOutput"))
    }

    /// The running average after the last frame (r32Float, codes).
    var average: MTLTexture? { resources.map { $0.averages[current] } }

    /// Bytes of GPU memory the engine holds.
    var allocatedBytes: Int {
        guard let r = resources else { return 0 }
        let textures: [MTLTexture] = r.averages + r.outputs + [r.held, r.heldWeight, r.smooth, r.deblock.atlas, r.deblock.corners, r.atlas2, r.plane]
        let buffers: [MTLBuffer] = [r.columnSums, r.rowSums, r.tileShifts, r.stats, r.choice, r.cellUpdate, r.gate, r.confidence, r.partials, r.holdMean]
        return textures.map(\.allocatedSize).reduce(0, +) + buffers.map(\.allocatedSize).reduce(0, +)
    }

    /// Runs one frame. y: the 8-bit luma plane (r8Unorm). restart: a cut forced by the caller (first frame, seek).
    func process(y: MTLTexture, restart forced: Bool, configuration: HDRConfiguration) throws -> (output: MTLTexture, decisions: Decisions) {
        let wallStart = DispatchTime.now().uptimeNanoseconds
        var gpu = 0.0
        var cpu = 0.0
        var stages: [Double] = []
        if resources?.width != y.width || resources?.height != y.height {
            try allocate(width: y.width, height: y.height)
            started = false
        }
        let r = resources!
        let cells = r.cellsX * r.cellsY
        var decisions = Decisions(frame: frameIndex, path: "clean", cut: false, restart: false, globalShift: nil, tiles: nil,
                                  movedShare: 0, resetShare: 0, noiseMedian: 0, noiseCountMax: 0,
                                  gpuMilliseconds: 0, cpuMilliseconds: 0, wallMilliseconds: 0)
        frameIndex += 1
        var restartAll = false
        var holdActive = false

        func run(_ body: (MTLComputeCommandEncoder) throws -> Void) throws {
            guard let command = context.commandQueue.makeCommandBuffer(),
                  let encoder = command.makeComputeCommandEncoder() else { throw HDRProcessorError.commandEncoderCreationFailed }
            try body(encoder)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            if let error = command.error { throw HDRProcessorError.pipelineCreationFailed(String(describing: error)) }
            let ms = (command.gpuEndTime - command.gpuStartTime) * 1000
            gpu += ms
            stages.append(ms)
        }
        func clock<T>(_ body: () throws -> T) rethrows -> T {
            let start = DispatchTime.now().uptimeNanoseconds
            defer { cpu += Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6 }
            return try body()
        }

        if forced || !started {
            decisions.restart = true
            decisions.resetShare = 1
            restartState(cells: cells, keepNoise: false)
            restartAll = true
            started = true
        } else {
            let average = r.averages[current]
            // 1. Profiles.
            try run { encoder in
                encoder.setTexture(y, index: 0)
                encoder.setTexture(average, index: 1)
                encoder.setComputePipelineState(pipelines.columnSums)
                encoder.setBuffer(r.columnSums, offset: 0, index: 0)
                encoder.dispatchThreads(MTLSize(width: r.width, height: r.tilesY, depth: 1),
                                        threadsPerThreadgroup: context.threadgroupSize(for: pipelines.columnSums))
                encoder.setComputePipelineState(pipelines.rowSums)
                encoder.setBuffer(r.rowSums, offset: 0, index: 0)
                encoder.dispatchThreads(MTLSize(width: r.height, height: r.tilesX, depth: 1),
                                        threadsPerThreadgroup: context.threadgroupSize(for: pipelines.rowSums))
            }
            let motion = clock { searchMotion(r) }
            decisions.globalShift = [motion.global.dy, motion.global.dx]
            decisions.tiles = motion.tiles.map { [$0.dy, $0.dx] }
            let hasGlobal = motion.global != (0, 0)
            let hasTile = motion.tiles.contains { $0 != (0, 0) }
            let tilePointer = r.tileShifts.contents().bindMemory(to: SIMD2<Int32>.self, capacity: motion.tiles.count)
            for (i, t) in motion.tiles.enumerated() { tilePointer[i] = SIMD2(Int32(t.dy), Int32(t.dx)) }
            // 2. Predictor choice per cell.
            try run { encoder in
                encoder.setComputePipelineState(pipelines.candidates)
                encoder.setTexture(y, index: 0)
                encoder.setTexture(average, index: 1)
                var params = TemporalCandidateParams(globalShift: SIMD2(Int32(motion.global.dy), Int32(motion.global.dx)),
                                                     hasGlobal: hasGlobal ? 1 : 0, hasTile: hasTile ? 1 : 0,
                                                     tilesX: UInt32(r.tilesX))
                encoder.setBytes(&params, length: MemoryLayout<TemporalCandidateParams>.stride, index: 0)
                encoder.setBuffer(r.tileShifts, offset: 0, index: 1)
                encoder.setBuffer(r.stats, offset: 0, index: 2)
                encoder.setBuffer(r.choice, offset: 0, index: 3)
                encoder.dispatchThreads(MTLSize(width: r.cellsX, height: r.cellsY, depth: 1),
                                        threadsPerThreadgroup: context.threadgroupSize(for: pipelines.candidates))
            }
            let cutFound = clock { updateState(r, decisions: &decisions) }
            if cutFound {
                decisions.cut = true
                restartState(cells: cells, keepNoise: true)
                restartAll = true
            } else {
                holdActive = heldValid
            }
        }

        // Path (TemporalDeblock: median cell noise below grain_on, or no frame-to-frame sample yet: clean).
        let (median, grain, countMax) = clock { () -> (Double, Bool, Double) in
            let median = Self.median(noise)
            let countMax = noiseCount.max() ?? 0
            return (median, !(median < Self.grainOn || countMax == 0), countMax)
        }
        decisions.noiseMedian = median
        decisions.noiseCountMax = countMax
        decisions.path = grain ? "grain" : "clean"
        if grain {
            clock {
                let gate = r.gate.contents().bindMemory(to: SIMD2<Float>.self, capacity: cells)
                let fade = r.confidence.contents().bindMemory(to: Float.self, capacity: cells)
                for i in 0..<cells {
                    let s = variance[i].squareRoot()
                    let allowance = Self.allowanceK * noise[i] * s
                    let slack = Self.slackK * (noise[i] / Double(Self.cell) * s) + Self.deadband + 3 * noise[i] / Double(Self.cell)
                    gate[i] = SIMD2(Float(allowance), Float(slack))
                    fade[i] = Float(min(max((count[i] - 1) / Self.fadeFrames, 0), 1))
                }
            }
        }

        // 3. Average update, pyramid, S and W, hold, output.
        let next = 1 - current
        outputIndex = (outputIndex + 1) % r.outputs.count
        let output = r.outputs[outputIndex]
        try run { encoder in
            encoder.setComputePipelineState(pipelines.update)
            encoder.setTexture(y, index: 0)
            encoder.setTexture(r.averages[current], index: 1)
            encoder.setTexture(r.averages[next], index: 2)
            var update = TemporalUpdateParams(restartAll: restartAll ? 1 : 0, cellsX: UInt32(r.cellsX))
            encoder.setBytes(&update, length: MemoryLayout<TemporalUpdateParams>.stride, index: 0)
            encoder.setBuffer(r.stats, offset: 0, index: 1)
            encoder.setBuffer(r.choice, offset: 0, index: 2)
            encoder.setBuffer(r.cellUpdate, offset: 0, index: 3)
            let pixels = MTLSize(width: r.width, height: r.height, depth: 1)
            encoder.dispatchThreads(pixels, threadsPerThreadgroup: context.threadgroupSize(for: pipelines.update))
            encoder.memoryBarrier(scope: .textures)
            let average = r.averages[next]
            var single = configuration
            single.sdrDeblockGradientGate = true
            let cellRows = r.cellsY
            if grain {
                encoder.setComputePipelineState(pipelines.cellStats)
                encoder.setTexture(average, index: 0)
                encoder.setTexture(r.deblock.atlas, index: 1)
                encoder.setTexture(r.atlas2, index: 2)
                encoder.setTexture(r.plane, index: 3)
                encoder.setBuffer(r.gate, offset: 0, index: 0)
                encoder.dispatchThreads(MTLSize(width: r.cellsX, height: r.cellsY, depth: 1),
                                        threadsPerThreadgroup: context.threadgroupSize(for: pipelines.cellStats))
                var frameSize = SIMD2<UInt32>(UInt32(r.width), UInt32(r.height))
                encoder.setComputePipelineState(pipelines.reduce)
                encoder.setTexture(r.deblock.atlas, index: 0)
                encoder.setTexture(r.atlas2, index: 1)
                for from in [8, 16, 32, 64] {
                    encoder.memoryBarrier(scope: .textures)
                    var levels = SIMD2<UInt32>(UInt32(from), UInt32(cellRows))
                    encoder.setBytes(&levels, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
                    encoder.setBytes(&frameSize, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
                    encoder.dispatchThreads(MTLSize(width: DeblockLayout.groups(r.width, from * 2), height: DeblockLayout.groups(r.height, from * 2), depth: 1),
                                            threadsPerThreadgroup: context.threadgroupSize(for: pipelines.reduce))
                }
                encoder.memoryBarrier(scope: .textures)
                encoder.setComputePipelineState(pipelines.corners)
                encoder.setTexture(r.deblock.atlas, index: 0)
                encoder.setTexture(r.deblock.corners, index: 1)
                encoder.setTexture(r.atlas2, index: 2)
                var gate = SIMD2<Float>(configuration.sdrDeblockRangeCodes, 2)
                for level in DeblockLayout.levels where level <= configuration.sdrDeblockMaxLevel {
                    var params = SIMD4<UInt32>(UInt32(level), UInt32(cellRows), UInt32(r.width), UInt32(r.height))
                    encoder.setBytes(&params, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                    encoder.setBytes(&gate, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
                    encoder.dispatchThreads(MTLSize(width: DeblockLayout.groups(r.width, level) + 2, height: DeblockLayout.groups(r.height, level) + 2, depth: 1),
                                            threadsPerThreadgroup: context.threadgroupSize(for: pipelines.corners))
                }
                encoder.memoryBarrier(scope: .textures)
            } else {
                try DeblockLayout.encode(encoder, context: context, kernels: kernels, y: y, textures: r.deblock, configuration: single)
            }
            encoder.setComputePipelineState(pipelines.smooth)
            encoder.setTexture(grain ? average : y, index: 0)
            encoder.setTexture(r.smooth, index: 1)
            encoder.setTexture(r.deblock.atlas, index: 5)
            encoder.setTexture(r.deblock.corners, index: 6)
            var modes = SIMD2<Int32>(Int32(configuration.sdrDeblockMaxLevel), grain ? 0 : 1)
            encoder.setBytes(&modes, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
            encoder.dispatchThreads(pixels, threadsPerThreadgroup: context.threadgroupSize(for: pipelines.smooth))
            encoder.memoryBarrier(scope: .textures)
            let groups = MTLSize(width: (r.width + 15) / 16, height: (r.height + 15) / 16, depth: 1)
            if holdActive {
                encoder.setComputePipelineState(pipelines.holdPartial)
                encoder.setTexture(r.smooth, index: 0)
                encoder.setTexture(r.held, index: 1)
                encoder.setTexture(r.heldWeight, index: 2)
                encoder.setBuffer(r.partials, offset: 0, index: 0)
                encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
                encoder.memoryBarrier(scope: .buffers)
                encoder.setComputePipelineState(pipelines.holdFinal)
                encoder.setBuffer(r.partials, offset: 0, index: 0)
                var partialCount = UInt32(groups.width * groups.height)
                encoder.setBytes(&partialCount, length: 4, index: 1)
                encoder.setBuffer(r.holdMean, offset: 0, index: 2)
                encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
                encoder.memoryBarrier(scope: .buffers)
            }
            encoder.setComputePipelineState(pipelines.output)
            encoder.setTexture(y, index: 0)
            encoder.setTexture(average, index: 1)
            encoder.setTexture(r.smooth, index: 2)
            encoder.setTexture(r.held, index: 3)
            encoder.setTexture(r.heldWeight, index: 4)
            encoder.setTexture(r.plane, index: 5)
            encoder.setTexture(output, index: 6)
            var params = TemporalOutputParams(cells: SIMD2(UInt32(r.cellsX), UInt32(r.cellsY)), clampCodes: configuration.sdrDeblockClampCodes,
                                              grainPath: grain ? 1 : 0, holdActive: holdActive ? 1 : 0,
                                              holdK: Self.holdK, holdBand: Self.holdBand, holdSoft: Self.holdSoft)
            encoder.setBytes(&params, length: MemoryLayout<TemporalOutputParams>.stride, index: 0)
            encoder.setBuffer(r.holdMean, offset: 0, index: 1)
            encoder.setBuffer(r.confidence, offset: 0, index: 2)
            encoder.dispatchThreads(pixels, threadsPerThreadgroup: context.threadgroupSize(for: pipelines.output))
        }
        current = next
        heldValid = true
        decisions.gpuMilliseconds = gpu
        decisions.cpuMilliseconds = cpu
        decisions.stageMilliseconds = stages
        decisions.wallMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - wallStart) / 1e6
        return (output, decisions)
    }

    // MARK: - State

    /// MotionDeblock._restart. keepNoise: a cut inside a film keeps the frame-wide noise estimate (its median).
    private func restartState(cells: Int, keepNoise: Bool) {
        variance = [Double](repeating: 1, count: cells)
        count = [Double](repeating: 1, count: cells)
        heldValid = false
        if keepNoise, noise.count == cells {
            let m = Self.median(noise)
            noise = [Double](repeating: m, count: cells)
            noiseCount = [Double](repeating: 1, count: cells)
        } else {
            noise = [Double](repeating: 0, count: cells)
            noiseCount = [Double](repeating: 0, count: cells)
        }
    }

    /// MotionDeblock._update after the GPU's choice: cut test, state from the chosen predictor's cell, then the
    /// round 3 state update. Writes the per-cell (alpha, band, reset) for the average update. True on a cut.
    private func updateState(_ r: Resources, decisions: inout Decisions) -> Bool {
        let cells = r.cellsX * r.cellsY
        let stats = r.stats.contents().bindMemory(to: SIMD4<Float>.self, capacity: cells)
        let choice = r.choice.contents().bindMemory(to: SIMD4<Int32>.self, capacity: cells)
        var reset = [Bool](repeating: false, count: cells)
        var changed = 0
        var levelChanged = 0
        var resetCells = 0
        var moved = 0
        var resetPixels = 0
        for i in 0..<cells {
            let s = stats[i]
            reset[i] = Double(s.y) > Self.resetDetail
            if reset[i] || abs(Double(s.x)) > Self.cutLevel { changed += 1 }
            if reset[i] { resetCells += 1 }
            if abs(Double(s.x)) > Self.cutLevel { levelChanged += 1 }
            if choice[i].x > 0 { moved += 1 }
            if reset[i] {
                let cx = i % r.cellsX, cy = i / r.cellsX
                resetPixels += (min(8, r.width - cx * 8)) * (min(8, r.height - cy * 8))
            }
        }
        decisions.movedShare = Double(moved) / Double(cells)
        decisions.resetCellShare = Double(resetCells) / Double(cells)
        decisions.levelCellShare = Double(levelChanged) / Double(cells)
        if Double(changed) / Double(cells) > Self.cutShare {
            decisions.resetShare = 1
            return true
        }
        decisions.resetShare = Double(resetPixels) / Double(r.width * r.height)
        let fill = Self.median(noise.filter { !$0.isNaN })
        var newVariance = variance, newNoise = noise, newCount = count, newNoiseCount = noiseCount
        let update = r.cellUpdate.contents().bindMemory(to: SIMD4<Float>.self, capacity: cells)
        for i in 0..<cells {
            let cx = i % r.cellsX, cy = i / r.cellsX
            var sx = cx, sy = cy
            let c = choice[i]
            if c.x > 0 {
                sy = cy - Int((Double(c.y) / Double(Self.cell)).rounded(.toNearestOrEven))
                sx = cx - Int((Double(c.z) / Double(Self.cell)).rounded(.toNearestOrEven))
            }
            let outside = sy < 0 || sy >= r.cellsY || sx < 0 || sx >= r.cellsX
            let j = min(max(sy, 0), r.cellsY - 1) * r.cellsX + min(max(sx, 0), r.cellsX - 1)
            let v = outside ? 1 : variance[j]
            let n = outside ? fill : noise[j]
            let k = outside ? 0 : count[j]
            let nk = outside ? 0 : noiseCount[j]
            let a = max(Self.alpha, 1 / (k + 1))
            let band = Self.deadband + 3 * n / Double(Self.cell)
            update[i] = SIMD4(Float(a), Float(band), reset[i] ? 1 : 0, 0)
            let s = stats[i]
            let meanD = Double(s.x)
            let sd = max(Double(s.z) - meanD * meanD, 0).squareRoot()
            let frameNoise = sd / (1 + v).squareRoot()
            newVariance[i] = reset[i] ? 1 : (1 - a) * (1 - a) * v + a * a
            let wn = max(Self.alpha, 1 / (nk.rounded(.down) + 1))
            newNoise[i] = (reset[i] ? n * n : (1 - wn) * n * n + wn * frameNoise * frameNoise).squareRoot()
            newNoiseCount[i] = reset[i] ? nk : nk.rounded(.down) + 1
            newCount[i] = reset[i] ? 1 : k + 1
        }
        variance = newVariance
        noise = newNoise
        count = newCount
        noiseCount = newNoiseCount
        return false
    }

    /// np.median: the mean of the two middle values for an even count.
    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let m = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[m] : (sorted[m - 1] + sorted[m]) / 2
    }

    // MARK: - Motion search (motion.global_motion_px, motion.tile_motion)

    private func searchMotion(_ r: Resources) -> (global: (dy: Int, dx: Int), tiles: [(dy: Int, dx: Int)]) {
        let w = r.width, h = r.height
        let col = r.columnSums.contents().bindMemory(to: SIMD2<Float>.self, capacity: r.tilesY * w)
        let row = r.rowSums.contents().bindMemory(to: SIMD2<Float>.self, capacity: r.tilesX * h)
        // Full-frame profiles: per-row means over all columns, per-column means over all rows.
        var rowsY = [Double](repeating: 0, count: h), rowsA = rowsY
        for b in 0..<r.tilesX {
            for y in 0..<h {
                let s = row[b * h + y]
                rowsY[y] += Double(s.x)
                rowsA[y] += Double(s.x) + Double(s.y)
            }
        }
        var colsY = [Double](repeating: 0, count: w), colsA = colsY
        for b in 0..<r.tilesY {
            for x in 0..<w {
                let s = col[b * w + x]
                colsY[x] += Double(s.x)
                colsA[x] += Double(s.x) + Double(s.y)
            }
        }
        let globalRows = Self.profileShift(rowsY.map { $0 / Double(w) }, rowsA.map { $0 / Double(w) })
        let globalCols = Self.profileShift(colsY.map { $0 / Double(h) }, colsA.map { $0 / Double(h) })
        var tiles: [(dy: Int, dx: Int)] = []
        let reach = Self.tileReach
        for ty in 0..<r.tilesY {
            let y0 = ty * Self.tile, y1 = min(y0 + Self.tile, h)
            for tx in 0..<r.tilesX {
                let x0 = tx * Self.tile, x1 = min(x0 + Self.tile, w)
                // Column profile: means over the tile's rows (its row band), columns x0-reach ..< x1+reach for A.
                let rowsInBand = Double(y1 - y0)
                let p = (x0..<x1).map { Double(col[ty * w + $0].x) / rowsInBand }
                let q = ((x0 - reach)..<(x1 + reach)).map { x -> Double in
                    guard x >= 0, x < w else { return .nan }
                    let s = col[ty * w + x]
                    return (Double(s.x) + Double(s.y)) / rowsInBand
                }
                let dx = Self.match(p, q, reach)
                let colsInBand = Double(x1 - x0)
                let pr = (y0..<y1).map { Double(row[tx * h + $0].x) / colsInBand }
                let qr = ((y0 - reach)..<(y1 + reach)).map { y -> Double in
                    guard y >= 0, y < h else { return .nan }
                    let s = row[tx * h + y]
                    return (Double(s.x) + Double(s.y)) / colsInBand
                }
                let dy = Self.match(pr, qr, reach)
                tiles.append((dy, dx))
            }
        }
        return ((globalRows, globalCols), tiles)
    }

    /// motion._profile_shift.
    static func profileShift(_ p: [Double], _ q: [Double]) -> Int {
        let dp = zip(p.dropFirst(), p).map { $0 - $1 }
        let dq = zip(q.dropFirst(), q).map { $0 - $1 }
        let n = dp.count
        var best = 0, bestCost = Double.infinity
        var zeroCost: Double?
        for s in -maxShift...maxShift {
            if n - abs(s) < n / 2 { continue }
            let aStart = max(s, 0), aEnd = n + min(s, 0)
            let bStart = max(-s, 0)
            var total = 0.0
            for i in 0..<(aEnd - aStart) { total += abs(dp[aStart + i] - dq[bStart + i]) }
            let cost = total / Double(aEnd - aStart)
            if s == 0 { zeroCost = cost }
            if cost < bestCost { best = s; bestCost = cost }
        }
        guard let zeroCost, bestCost < (1 - minGain) * zeroCost else { return 0 }
        return best
    }

    /// motion._match: q holds the average's profile from reach before p's first position to reach after its last.
    static func match(_ p: [Double], _ q: [Double], _ reach: Int) -> Int {
        let dp = zip(p.dropFirst(), p).map { $0 - $1 }
        let dq = zip(q.dropFirst(), q).map { $0 - $1 }
        let n = dp.count
        var zero: Double?
        var best = 0, bestCost = Double.infinity
        for s in -reach...reach {
            var total = 0.0, valid = 0
            for i in 0..<n {
                let b = dq[reach - s + i]
                if b.isNaN { continue }
                total += abs(dp[i] - b)
                valid += 1
            }
            if valid < n * 3 / 4 { continue }
            let cost = total / Double(valid)
            if s == 0 { zero = cost }
            if cost < bestCost { best = s; bestCost = cost }
        }
        guard let zero else { return 0 }
        return bestCost < (1 - minGain) * zero ? best : 0
    }

    // MARK: - Resources

    private func allocate(width: Int, height: Int) throws {
        let device = context.device
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = shared ? .shared : .private
            guard let t = device.makeTexture(descriptor: d) else { throw HDRProcessorError.outputTextureCreationFailed }
            return t
        }
        func buffer(_ length: Int) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: max(length, 16), options: .storageModeShared) else {
                throw HDRProcessorError.outputTextureCreationFailed
            }
            return b
        }
        let cellsX = DeblockLayout.groups(width, 8), cellsY = DeblockLayout.groups(height, 8)
        let tilesX = DeblockLayout.groups(width, Self.tile), tilesY = DeblockLayout.groups(height, Self.tile)
        let cells = cellsX * cellsY
        guard let deblock = DeblockLayout.makeTextures(device: device, width: width, height: height) else {
            throw HDRProcessorError.outputTextureCreationFailed
        }
        let atlasSize = DeblockLayout.size(width: width, height: height)
        let groups = ((width + 15) / 16) * ((height + 15) / 16)
        resources = Resources(
            width: width, height: height, cellsX: cellsX, cellsY: cellsY, tilesX: tilesX, tilesY: tilesY,
            averages: [try texture(.r32Float, width, height, shared: true), try texture(.r32Float, width, height, shared: true)],
            held: try texture(.r32Float, width, height), heldWeight: try texture(.r32Float, width, height),
            smooth: try texture(.rg32Float, width, height),
            outputs: try (0..<3).map { _ in try texture(.r32Float, width, height, shared: true) },
            deblock: deblock, atlas2: try texture(.rgba32Float, atlasSize.columns, atlasSize.atlasRows),
            plane: try texture(.rgba32Float, cellsX, cellsY),
            columnSums: try buffer(tilesY * width * 8), rowSums: try buffer(tilesX * height * 8),
            tileShifts: try buffer(tilesX * tilesY * 8),
            stats: try buffer(cells * 16), choice: try buffer(cells * 16), cellUpdate: try buffer(cells * 16),
            gate: try buffer(cells * 8), confidence: try buffer(cells * 4),
            partials: try buffer(groups * 8), holdMean: try buffer(8))
        current = 0
        heldValid = false
    }
}

struct TemporalCandidateParams {
    var globalShift: SIMD2<Int32>
    var hasGlobal: Int32
    var hasTile: Int32
    var tilesX: UInt32
    var pad0: UInt32 = 0
    var pad1: UInt32 = 0
    var pad2: UInt32 = 0
}

struct TemporalUpdateParams {
    var restartAll: Int32
    var cellsX: UInt32
}

struct TemporalOutputParams {
    var cells: SIMD2<UInt32>
    var clampCodes: Float
    var grainPath: Int32
    var holdActive: Int32
    var holdK: Float
    var holdBand: Float
    var holdSoft: Float
}

/// Runs the temporal deblock alone on a sequence of 8-bit luma planes (one
/// call per frame, in order) and returns the deblocked stored luma in codes
/// (the source code where it does not act). For tools/deblock-reference parity.
public final class HDRTemporalDeblockProbe {
    private let context: MetalContext
    private let engine: TemporalDeblockEngine
    private var y: MTLTexture?

    public init(device: MTLDevice) throws {
        context = try MetalContext(device: device)
        engine = try TemporalDeblockEngine(context: context, kernels: try context.kernels(youtubeTrim: false))
    }

    public var allocatedBytes: Int { engine.allocatedBytes }

    /// Returns (deblocked codes, the running average after the frame, the decisions as JSON-ready values).
    public func frame(codes: [UInt8], width: Int, height: Int, configuration: HDRConfiguration, restart: Bool = false)
        throws -> (luma: [Float], average: [Float], decisions: [String: Any]) {
        if y?.width != width || y?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            y = context.device.makeTexture(descriptor: d)
        }
        guard let y else { throw HDRProcessorError.outputTextureCreationFailed }
        codes.withUnsafeBytes { y.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: width) }
        let result = try engine.process(y: y, restart: restart, configuration: try configuration.validated())
        var luma = [Float](repeating: 0, count: width * height)
        result.output.getBytes(&luma, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        for i in luma.indices where luma[i] < 0 { luma[i] = Float(codes[i]) }
        var average = [Float](repeating: 0, count: width * height)
        engine.average!.getBytes(&average, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let data = try JSONEncoder().encode(result.decisions)
        let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (luma, average, json)
    }
}
