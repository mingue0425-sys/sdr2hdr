import Foundation
import Metal

/// The temporal SDR luma deblock: tools/deblock-reference/motion.py
/// (`MotionDeblock`, round 4) entirely on the GPU. Stage map:
/// docs/deblock-eval/TEMPORAL_METAL.md.
///
/// `encode` puts one frame into the caller's command buffer and returns at
/// once: nothing waits for the GPU. The frame-wide decisions (global and tile
/// motion, the cut test, the cell state, the noise medians, the path and the
/// hold) are made by small kernels into a per-frame record; the passes of
/// the branch not taken get zero threadgroups by indirect dispatch.
/// The record can be read on the CPU after the command buffer completes.
final class TemporalDeblockEngine {
    static let tile = 64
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
        /// Cut test inputs: share of cells reset, and of cells whose mean moved by more than cut_level.
        var resetCellShare: Double
        var levelCellShare: Double
        /// CPU time to encode the frame (no GPU wait inside).
        var encodeMilliseconds: Double
        /// GPU time of a command buffer holding only this frame's deblock (the probe; 0 elsewhere).
        var gpuMilliseconds: Double = 0
    }

    /// One encoded frame: what the main kernel reads to compute the deblocked luma (nv12LumaSignal), the decision
    /// record, and the deblocked luma itself (r32Float, codes, -1 where it does not act) only when asked for.
    struct Frame {
        let average: MTLTexture
        let plane: MTLTexture
        let smooth: MTLTexture
        let held: MTLTexture
        let confidence: MTLBuffer
        let record: MTLBuffer
        let output: MTLTexture?
        let index: Int
        let encodeMilliseconds: Double
    }

    private struct Pipelines {
        let begin, sums, profiles, globalShift, tileMatch, candidates, cutTest: MTLComputePipelineState
        let medianClear, medianHistHigh, medianFindHigh, medianHistLow, medianFindLow, cellState, flags: MTLComputePipelineState
        let update, cellStats, reduce, corners, smoothHold, holdFinal, output: MTLComputePipelineState
        let cleanCellStats, cleanReduce, cleanCorners: MTLComputePipelineState
    }

    /// One indirect dispatch of a branch: 0 clean pyramid, 1 grain pyramid, 2 hold.
    private struct Branch {
        enum Kind { case cellStats, reduce(Int), corners(Int), smoothHold, holdFinal }
        let kind: Kind
        let branch: UInt32
        let threadgroups: MTLSize
        let threadsPerThreadgroup: MTLSize
    }

    private struct Resources {
        let width: Int, height: Int, cellsX: Int, cellsY: Int, tilesX: Int, tilesY: Int
        let averages: [MTLTexture]
        let held: MTLTexture, smooth: MTLTexture
        /// A ring of three, so the CPU can read a completed frame's decisions while later frames run.
        let records: [MTLBuffer]
        let deblock: DeblockTextures
        let atlas2: MTLTexture
        let plane: MTLTexture
        let columnSums: MTLBuffer, rowSums: MTLBuffer, profiles: MTLBuffer, tileShifts: MTLBuffer
        let stats: MTLBuffer, choice: MTLBuffer, cellUpdate: MTLBuffer, gate: MTLBuffer, confidence: MTLBuffer
        let states: [MTLBuffer]
        let histogram: MTLBuffer, select: MTLBuffer, arguments: MTLBuffer
        let partials: MTLBuffer
    }

    private let context: MetalContext
    private let kernels: MetalContext.Kernels
    private let pipelines: Pipelines
    private var resources: Resources?
    private var branchTables: [Int: (entries: [Branch], buffer: MTLBuffer)] = [:]
    private var current = 0
    private var stateCurrent = 0
    private var recordIndex = 0
    /// Deblocked-luma textures for the probe and the source study (a ring of three), made on first use.
    private var outputs: [MTLTexture] = []
    private var started = false
    private var frameIndex = 0

    init(context: MetalContext, kernels: MetalContext.Kernels) throws {
        self.context = context
        self.kernels = kernels
        func make(_ name: String) throws -> MTLComputePipelineState { try context.plainPipeline(named: name) }
        guard let cleanCellStats = kernels.deblockCellStatsPipeline, let cleanReduce = kernels.deblockReducePipeline,
              let cleanCorners = kernels.deblockCornersPipeline else {
            throw HDRProcessorError.shaderFunctionMissing("sdrDeblockCellStats/Reduce/Corners")
        }
        pipelines = Pipelines(
            begin: try make("sdrTemporalBegin"), sums: try make("sdrTemporalSums"),
            profiles: try make("sdrTemporalProfiles"),
            globalShift: try make("sdrTemporalGlobalShift"), tileMatch: try make("sdrTemporalTileMatch"),
            candidates: try make("sdrTemporalCandidates"), cutTest: try make("sdrTemporalCutTest"),
            medianClear: try make("sdrTemporalMedianClear"), medianHistHigh: try make("sdrTemporalMedianHistHigh"),
            medianFindHigh: try make("sdrTemporalMedianFindHigh"), medianHistLow: try make("sdrTemporalMedianHistLow"),
            medianFindLow: try make("sdrTemporalMedianFindLow"), cellState: try make("sdrTemporalCellState"),
            flags: try make("sdrTemporalFlags"),
            update: try make("sdrTemporalUpdateAverage"), cellStats: try make("sdrTemporalCellStats"),
            reduce: try make("sdrTemporalReduce"), corners: try make("sdrTemporalCorners"),
            smoothHold: try make("sdrTemporalSmoothHold"),
            holdFinal: try make("sdrTemporalHoldFinal"), output: try make("sdrTemporalOutput"),
            cleanCellStats: cleanCellStats, cleanReduce: cleanReduce, cleanCorners: cleanCorners)
        // The smooth-and-hold pass reduces over 16x16 threadgroups.
        guard pipelines.smoothHold.maxTotalThreadsPerThreadgroup >= 256 else {
            throw HDRProcessorError.pipelineCreationFailed("sdrTemporalSmoothHold allows only \(pipelines.smoothHold.maxTotalThreadsPerThreadgroup) threads per threadgroup")
        }
    }

    /// The running average after the last encoded frame (r16Unorm, codes / 255).
    var average: MTLTexture? { resources.map { $0.averages[current] } }

    /// The tile shifts (dy, dx) of the last encoded frame, valid once it completed.
    var tileShifts: [[Int]] {
        guard let r = resources else { return [] }
        let p = r.tileShifts.contents().bindMemory(to: Int32.self, capacity: r.tilesX * r.tilesY * 2)
        return (0..<(r.tilesX * r.tilesY)).map { [Int(p[$0 * 2]), Int(p[$0 * 2 + 1])] }
    }

    /// Bytes of GPU memory the engine holds.
    var allocatedBytes: Int {
        guard let r = resources else { return 0 }
        let textures: [MTLTexture] = r.averages + outputs + [r.held, r.smooth, r.deblock.atlas, r.deblock.corners, r.atlas2, r.plane]
        let buffers: [MTLBuffer] = r.records + r.states + [r.columnSums, r.rowSums, r.profiles, r.tileShifts, r.stats, r.choice, r.cellUpdate,
                                                           r.gate, r.confidence, r.histogram, r.select, r.arguments, r.partials]
            + branchTables.values.map(\.buffer)
        return textures.map(\.allocatedSize).reduce(0, +) + buffers.map(\.allocatedSize).reduce(0, +)
    }

    /// Encodes one frame into commandBuffer. y: the 8-bit luma plane (r8Unorm). restart: a cut forced by the caller
    /// (first frame, seek). writeOutput: also write the deblocked luma to a texture (probe, source study). Returns at
    /// once; read the record and the output only after the command buffer completes.
    func encode(y: MTLTexture, restart forced: Bool, configuration: HDRConfiguration, commandBuffer: MTLCommandBuffer,
                writeOutput: Bool = false) throws -> Frame {
        let start = DispatchTime.now().uptimeNanoseconds
        if resources?.width != y.width || resources?.height != y.height {
            try allocate(width: y.width, height: y.height)
            started = false
        }
        let r = resources!
        let restart = forced || !started
        started = true
        frameIndex += 1
        let lastRecord = r.records[recordIndex]
        recordIndex = (recordIndex + 1) % r.records.count
        let record = r.records[recordIndex]
        let average = r.averages[current], next = r.averages[1 - current]
        let stateIn = r.states[stateCurrent], stateOut = r.states[1 - stateCurrent]
        let table = try branchTable(r, maxLevel: configuration.sdrDeblockMaxLevel)
        var dims = TemporalDimensions(width: UInt32(r.width), height: UInt32(r.height), cellsX: UInt32(r.cellsX),
                                      cellsY: UInt32(r.cellsY), tilesX: UInt32(r.tilesX), tilesY: UInt32(r.tilesY),
                                      restart: restart ? 1 : 0, pad: 0)
        let dimsLength = MemoryLayout<TemporalDimensions>.stride
        let cellGrid = MTLSize(width: r.cellsX, height: r.cellsY, depth: 1)
        let pixels = MTLSize(width: r.width, height: r.height, depth: 1)
        var cells = UInt32(r.cellsX * r.cellsY)

        // Decisions: motion, predictor choice, cut test, cell state, medians, path.
        var encoder = try makeEncoder(commandBuffer, pass: "begin")
        encoder.label = "temporal deblock decisions"
        // Probe only (passTimer set): a new encoder per pass, so each pass gets its own GPU timestamps.
        func pass(_ name: String) throws {
            guard passTimer != nil else { return }
            encoder.endEncoding()
            encoder = try makeEncoder(commandBuffer, pass: name)
        }
        func threads(_ grid: MTLSize, _ pipeline: MTLComputePipelineState) {
            encoder.setComputePipelineState(pipeline)
            encoder.dispatchThreads(grid, threadsPerThreadgroup: context.threadgroupSize(for: pipeline))
        }
        encoder.setComputePipelineState(pipelines.begin)
        encoder.setBuffer(record, offset: 0, index: 0)
        encoder.setBytes(&dims, length: dimsLength, index: 1)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.memoryBarrier(scope: .buffers)
        func median(of state: MTLBuffer, slot: UInt32) {
            var slot = slot
            encoder.setBuffer(r.histogram, offset: 0, index: 0)
            encoder.setBuffer(r.select, offset: 0, index: 1)
            threads(MTLSize(width: 3 * 65_536, height: 1, depth: 1), pipelines.medianClear)
            encoder.memoryBarrier(scope: .buffers)
            encoder.setBuffer(state, offset: 0, index: 0)
            encoder.setBuffer(r.histogram, offset: 0, index: 1)
            encoder.setBuffer(r.select, offset: 0, index: 2)
            encoder.setBytes(&cells, length: 4, index: 3)
            threads(MTLSize(width: Int(cells), height: 1, depth: 1), pipelines.medianHistHigh)
            encoder.memoryBarrier(scope: .buffers)
            encoder.setComputePipelineState(pipelines.medianFindHigh)
            encoder.setBuffer(r.histogram, offset: 0, index: 0)
            encoder.setBuffer(r.select, offset: 0, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1024, height: 1, depth: 1))
            encoder.memoryBarrier(scope: .buffers)
            encoder.setBuffer(state, offset: 0, index: 0)
            encoder.setBuffer(r.histogram, offset: 0, index: 1)
            encoder.setBuffer(r.select, offset: 0, index: 2)
            encoder.setBytes(&cells, length: 4, index: 3)
            threads(MTLSize(width: Int(cells), height: 1, depth: 1), pipelines.medianHistLow)
            encoder.memoryBarrier(scope: .buffers)
            encoder.setComputePipelineState(pipelines.medianFindLow)
            encoder.setBuffer(r.histogram, offset: 0, index: 0)
            encoder.setBuffer(r.select, offset: 0, index: 1)
            encoder.setBuffer(record, offset: 0, index: 2)
            encoder.setBytes(&slot, length: 4, index: 3)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1024, height: 1, depth: 1))
            encoder.memoryBarrier(scope: .buffers)
        }
        if !restart {
            // Profiles of the frame and the running average, global and tile motion.
            try pass("column and row sums")
            encoder.setTexture(y, index: 0)
            encoder.setTexture(average, index: 1)
            encoder.setBuffer(r.columnSums, offset: 0, index: 0)
            encoder.setBuffer(r.rowSums, offset: 0, index: 1)
            encoder.setComputePipelineState(pipelines.sums)
            encoder.dispatchThreadgroups(MTLSize(width: r.tilesX, height: r.tilesY, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            encoder.memoryBarrier(scope: .buffers)
            try pass("profiles")
            encoder.setBuffer(r.columnSums, offset: 0, index: 0)
            encoder.setBuffer(r.rowSums, offset: 0, index: 1)
            encoder.setBuffer(r.profiles, offset: 0, index: 2)
            encoder.setBytes(&dims, length: dimsLength, index: 3)
            encoder.setBuffer(record, offset: 0, index: 4)
            threads(MTLSize(width: r.width + r.height, height: 1, depth: 1), pipelines.profiles)
            encoder.memoryBarrier(scope: .buffers)
            try pass("global shift")
            encoder.setComputePipelineState(pipelines.globalShift)
            encoder.setBuffer(r.profiles, offset: 0, index: 0)
            encoder.setBuffer(record, offset: 0, index: 1)
            encoder.setBytes(&dims, length: dimsLength, index: 2)
            encoder.dispatchThreadgroups(MTLSize(width: 2, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 160, height: 1, depth: 1))
            try pass("tile match")
            encoder.setBuffer(r.columnSums, offset: 0, index: 0)
            encoder.setBuffer(r.rowSums, offset: 0, index: 1)
            encoder.setBuffer(r.tileShifts, offset: 0, index: 2)
            encoder.setBuffer(record, offset: 0, index: 3)
            encoder.setBytes(&dims, length: dimsLength, index: 4)
            threads(MTLSize(width: r.tilesX * r.tilesY, height: 2, depth: 1), pipelines.tileMatch)
            encoder.memoryBarrier(scope: .buffers)
            // Predictor choice per cell, then the cut test counts.
            try pass("candidates")
            encoder.setTexture(y, index: 0)
            encoder.setTexture(average, index: 1)
            encoder.setBuffer(record, offset: 0, index: 0)
            encoder.setBuffer(r.tileShifts, offset: 0, index: 1)
            encoder.setBuffer(r.stats, offset: 0, index: 2)
            encoder.setBuffer(r.choice, offset: 0, index: 3)
            encoder.setComputePipelineState(pipelines.candidates)
            // 16 cells (128 pixel columns) of one cell row per threadgroup; see sdrTemporalCandidates.
            encoder.dispatchThreadgroups(MTLSize(width: (r.cellsX + 15) / 16, height: r.cellsY, depth: 1),
                                         threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
            encoder.memoryBarrier(scope: .buffers)
            try pass("cut test")
            encoder.setBuffer(r.stats, offset: 0, index: 0)
            encoder.setBuffer(r.choice, offset: 0, index: 1)
            encoder.setBuffer(record, offset: 0, index: 2)
            encoder.setBytes(&dims, length: dimsLength, index: 3)
            threads(cellGrid, pipelines.cutTest)
            encoder.memoryBarrier(scope: .buffers)
            try pass("median of the old noise")
            median(of: stateIn, slot: 0)
        }
        try pass("cell state")
        encoder.setBuffer(r.stats, offset: 0, index: 0)
        encoder.setBuffer(r.choice, offset: 0, index: 1)
        encoder.setBuffer(stateIn, offset: 0, index: 2)
        encoder.setBuffer(stateOut, offset: 0, index: 3)
        encoder.setBuffer(r.cellUpdate, offset: 0, index: 4)
        encoder.setBuffer(r.gate, offset: 0, index: 5)
        encoder.setBuffer(r.confidence, offset: 0, index: 6)
        encoder.setBuffer(record, offset: 0, index: 7)
        encoder.setBytes(&dims, length: dimsLength, index: 8)
        threads(cellGrid, pipelines.cellState)
        encoder.memoryBarrier(scope: .buffers)
        try pass("median of the new noise")
        median(of: stateOut, slot: 1)
        var entryCount = UInt32(table.entries.count)
        try pass("flags")
        encoder.setComputePipelineState(pipelines.flags)
        encoder.setBuffer(record, offset: 0, index: 0)
        encoder.setBuffer(table.buffer, offset: 0, index: 1)
        encoder.setBuffer(r.arguments, offset: 0, index: 2)
        encoder.setBytes(&entryCount, length: 4, index: 3)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()

        // Average update, the branch pyramid (clean: y, single-frame gate; grain: A, cells gate), S and W, hold, output.
        var filter = try makeEncoder(commandBuffer, pass: "A update")
        filter.label = "temporal deblock filter"
        func filterPass(_ name: String) throws {
            guard passTimer != nil else { return }
            filter.endEncoding()
            filter = try makeEncoder(commandBuffer, pass: name)
        }
        filter.setComputePipelineState(pipelines.update)
        filter.setTexture(y, index: 0)
        filter.setTexture(average, index: 1)
        filter.setTexture(next, index: 2)
        filter.setBuffer(record, offset: 0, index: 0)
        filter.setBuffer(r.stats, offset: 0, index: 1)
        filter.setBuffer(r.choice, offset: 0, index: 2)
        filter.setBuffer(r.cellUpdate, offset: 0, index: 3)
        filter.dispatchThreads(pixels, threadsPerThreadgroup: context.threadgroupSize(for: pipelines.update))
        filter.memoryBarrier(scope: [.textures, .buffers])
        var frameSize = SIMD2<UInt32>(UInt32(r.width), UInt32(r.height))
        let cellRows = UInt32(r.cellsY)
        var partialCount = UInt32(((r.width + 15) / 16) * ((r.height + 15) / 16))
        for (i, entry) in table.entries.enumerated() {
            let grain = entry.branch == 1
            try filterPass(Self.passName(entry, grain: grain))
            switch entry.kind {
            case .cellStats:
                if grain {
                    filter.setComputePipelineState(pipelines.cellStats)
                    filter.setTexture(next, index: 0)
                    filter.setTexture(r.deblock.atlas, index: 1)
                    filter.setTexture(r.atlas2, index: 2)
                    filter.setTexture(r.plane, index: 3)
                    filter.setBuffer(r.gate, offset: 0, index: 0)
                } else {
                    filter.setComputePipelineState(pipelines.cleanCellStats)
                    filter.setTexture(y, index: 0)
                    filter.setTexture(r.deblock.atlas, index: 1)
                }
            case .reduce(let from):
                filter.setComputePipelineState(grain ? pipelines.reduce : pipelines.cleanReduce)
                filter.setTexture(r.deblock.atlas, index: 0)
                if grain { filter.setTexture(r.atlas2, index: 1) }
                var levels = SIMD2<UInt32>(UInt32(from), cellRows)
                filter.setBytes(&levels, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
                filter.setBytes(&frameSize, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 1)
            case .corners(let level):
                filter.setComputePipelineState(grain ? pipelines.corners : pipelines.cleanCorners)
                filter.setTexture(r.deblock.atlas, index: 0)
                filter.setTexture(r.deblock.corners, index: 1)
                if grain { filter.setTexture(r.atlas2, index: 2) }
                var params = SIMD4<UInt32>(UInt32(level), cellRows, UInt32(r.width), UInt32(r.height))
                var gate = SIMD2<Float>(configuration.sdrDeblockRangeCodes, grain ? 2 : 1)
                filter.setBytes(&params, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
                filter.setBytes(&gate, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
            case .smoothHold:
                // S and W (both branches done by now) with the hold mean's first stage: always runs, so a direct
                // dispatch; its partial sums are written only when the frame holds.
                encodeSmoothHold(filter, r: r, y: y, average: next, record: record, lastRecord: lastRecord,
                                 configuration: configuration, threadgroups: entry.threadgroups)
                continue
            case .holdFinal:
                filter.setComputePipelineState(pipelines.holdFinal)
                filter.setBuffer(r.partials, offset: 0, index: 0)
                filter.setBytes(&partialCount, length: 4, index: 1)
                filter.setBuffer(record, offset: 0, index: 2)
            }
            filter.dispatchThreadgroups(indirectBuffer: r.arguments, indirectBufferOffset: i * 12,
                                        threadsPerThreadgroup: entry.threadsPerThreadgroup)
            filter.memoryBarrier(scope: [.textures, .buffers])
        }
        var output: MTLTexture?
        if writeOutput {
            if outputs.first?.width != r.width || outputs.first?.height != r.height {
                outputs = try (0..<3).map { _ in
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: r.width, height: r.height, mipmapped: false)
                    d.usage = [.shaderRead, .shaderWrite]
                    d.storageMode = .shared
                    guard let t = context.device.makeTexture(descriptor: d) else { throw HDRProcessorError.outputTextureCreationFailed }
                    return t
                }
            }
            let texture = outputs[recordIndex]
            try filterPass("output texture")
            filter.setComputePipelineState(pipelines.output)
            filter.setTexture(y, index: 0)
            filter.setTexture(next, index: 1)
            filter.setTexture(r.smooth, index: 2)
            filter.setTexture(r.held, index: 3)
            filter.setTexture(r.plane, index: 5)
            filter.setTexture(texture, index: 6)
            var clampCodes = configuration.sdrDeblockClampCodes
            filter.setBytes(&clampCodes, length: 4, index: 0)
            filter.setBuffer(r.confidence, offset: 0, index: 2)
            filter.setBuffer(record, offset: 0, index: 3)
            filter.dispatchThreads(pixels, threadsPerThreadgroup: context.threadgroupSize(for: pipelines.output))
            output = texture
        }
        filter.endEncoding()

        current = 1 - current
        stateCurrent = 1 - stateCurrent
        return Frame(average: next, plane: r.plane, smooth: r.smooth, held: r.held, confidence: r.confidence, record: record,
                     output: output, index: frameIndex - 1,
                     encodeMilliseconds: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }

    /// Probe only: when set, every pass is its own compute encoder with GPU timestamps (GPUPassTimer).
    var passTimer: GPUPassTimer?

    private func makeEncoder(_ commandBuffer: MTLCommandBuffer, pass name: String) throws -> MTLComputeCommandEncoder {
        let encoder = passTimer.map { commandBuffer.makeComputeCommandEncoder(descriptor: $0.descriptor(name)) }
            ?? commandBuffer.makeComputeCommandEncoder()
        guard let encoder else { throw HDRProcessorError.commandEncoderCreationFailed }
        return encoder
    }

    private static func passName(_ entry: Branch, grain: Bool) -> String {
        let branch = entry.branch == 2 ? "" : (grain ? "grain " : "clean ")
        switch entry.kind {
        case .cellStats: return branch + "cell stats"
        case .reduce(let from): return branch + "reduce from \(from)"
        case .corners(let level): return branch + "corners \(level)"
        case .smoothHold: return "smooth and hold"
        case .holdFinal: return "hold final"
        }
    }

    /// Probe only: threadgroup size per pipeline as dispatchThreads uses it (MetalContext.threadgroupSize).
    func pipelineThreadgroups() -> [(name: String, threadgroup: String, executionWidth: Int, maxThreads: Int)] {
        Mirror(reflecting: pipelines).children.compactMap { child in
            guard let name = child.label, let p = child.value as? MTLComputePipelineState else { return nil }
            let t = context.threadgroupSize(for: p)
            return (name, "\(t.width)x\(t.height)", p.threadExecutionWidth, p.maxTotalThreadsPerThreadgroup)
        }
    }

    private func encodeSmoothHold(_ encoder: MTLComputeCommandEncoder, r: Resources, y: MTLTexture, average: MTLTexture,
                                  record: MTLBuffer, lastRecord: MTLBuffer, configuration: HDRConfiguration,
                                  threadgroups: MTLSize) {
        encoder.setComputePipelineState(pipelines.smoothHold)
        encoder.setTexture(y, index: 0)
        encoder.setTexture(r.smooth, index: 1)
        encoder.setTexture(average, index: 2)
        encoder.setTexture(r.held, index: 3)
        encoder.setTexture(r.deblock.atlas, index: 5)
        encoder.setTexture(r.deblock.corners, index: 6)
        var modes = SIMD2<Int32>(Int32(configuration.sdrDeblockMaxLevel), 0)
        encoder.setBytes(&modes, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
        encoder.setBuffer(record, offset: 0, index: 1)
        encoder.setBuffer(lastRecord, offset: 0, index: 2)
        encoder.setBuffer(r.partials, offset: 0, index: 3)
        encoder.dispatchThreadgroups(threadgroups, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.memoryBarrier(scope: [.textures, .buffers])
    }

    /// Reads a completed frame's record.
    static func decisions(_ frame: Frame, width: Int, height: Int) -> Decisions {
        let f = frame.record.contents().bindMemory(to: TemporalFrameRecord.self, capacity: 1).pointee
        let cells = Double(max(f.cells, 1))
        let restart = f.restart != 0, cut = f.cut != 0
        return Decisions(
            frame: frame.index, path: f.grain != 0 ? "grain" : "clean", cut: cut, restart: restart,
            globalShift: restart ? nil : [Int(f.globalDy), Int(f.globalDx)], tiles: nil,
            movedShare: Double(f.moved) / cells,
            resetShare: (restart || cut) ? 1 : Double(f.resetPixels) / Double(width * height),
            noiseMedian: Double(f.noiseMedian), noiseCountMax: Double(f.countMax),
            resetCellShare: Double(f.resetCells) / cells, levelCellShare: Double(f.levelCells) / cells,
            encodeMilliseconds: frame.encodeMilliseconds)
    }

    // MARK: - Resources

    private func branchTable(_ r: Resources, maxLevel: Int) throws -> (entries: [Branch], buffer: MTLBuffer) {
        if let table = branchTables[maxLevel] { return table }
        func groups(_ w: Int, _ h: Int, _ tg: Int = 8) -> MTLSize {
            MTLSize(width: (w + tg - 1) / tg, height: (h + tg - 1) / tg, depth: 1)
        }
        let eight = MTLSize(width: 8, height: 8, depth: 1)
        var entries: [Branch] = []
        for branch: UInt32 in [0, 1] {
            entries.append(Branch(kind: .cellStats, branch: branch, threadgroups: groups(r.cellsX, r.cellsY), threadsPerThreadgroup: eight))
            for from in [8, 16, 32, 64] {
                entries.append(Branch(kind: .reduce(from), branch: branch,
                                      threadgroups: groups(DeblockLayout.groups(r.width, from * 2), DeblockLayout.groups(r.height, from * 2)),
                                      threadsPerThreadgroup: eight))
            }
            for level in DeblockLayout.levels where level <= maxLevel {
                entries.append(Branch(kind: .corners(level), branch: branch,
                                      threadgroups: groups(DeblockLayout.groups(r.width, level) + 2, DeblockLayout.groups(r.height, level) + 2),
                                      threadsPerThreadgroup: eight))
            }
        }
        entries.append(Branch(kind: .smoothHold, branch: 2, threadgroups: groups(r.width, r.height, 16),
                              threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)))
        entries.append(Branch(kind: .holdFinal, branch: 2, threadgroups: MTLSize(width: 1, height: 1, depth: 1),
                              threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)))
        let values = entries.map { SIMD4<UInt32>(UInt32($0.threadgroups.width), UInt32($0.threadgroups.height), 1, $0.branch) }
        guard let buffer = context.device.makeBuffer(bytes: values, length: values.count * 16, options: .storageModeShared) else {
            throw HDRProcessorError.outputTextureCreationFailed
        }
        branchTables[maxLevel] = (entries, buffer)
        return (entries, buffer)
    }

    private func allocate(width: Int, height: Int) throws {
        let device = context.device
        func texture(_ format: MTLPixelFormat, _ w: Int, _ h: Int, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = shared ? .shared : .private
            guard let t = device.makeTexture(descriptor: d) else { throw HDRProcessorError.outputTextureCreationFailed }
            return t
        }
        func buffer(_ length: Int, shared: Bool = false) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: max(length, 16), options: shared ? .storageModeShared : .storageModePrivate) else {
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
        branchTables = [:]
        resources = Resources(
            width: width, height: height, cellsX: cellsX, cellsY: cellsY, tilesX: tilesX, tilesY: tilesY,
            averages: [try texture(.r16Unorm, width, height, shared: true), try texture(.r16Unorm, width, height, shared: true)],
            held: try texture(.r32Uint, width, height), smooth: try texture(.r32Uint, width, height),
            records: try (0..<3).map { _ in try buffer(MemoryLayout<TemporalFrameRecord>.stride, shared: true) },
            deblock: deblock, atlas2: try texture(.rgba32Float, atlasSize.columns, atlasSize.atlasRows),
            plane: try texture(.rgba32Float, cellsX, cellsY),
            columnSums: try buffer(tilesY * width * 8), rowSums: try buffer(tilesX * height * 8),
            profiles: try buffer((width + height) * 8), tileShifts: try buffer(tilesX * tilesY * 8, shared: true),
            stats: try buffer(cells * 16), choice: try buffer(cells * 16), cellUpdate: try buffer(cells * 16),
            gate: try buffer(cells * 8), confidence: try buffer(cells * 4),
            states: [try buffer(cells * 16), try buffer(cells * 16)],
            histogram: try buffer(3 * 65_536 * 4), select: try buffer(32), arguments: try buffer(64 * 12),
            partials: try buffer(groups * 8))
        current = 0
        stateCurrent = 0
    }
}

struct TemporalDimensions {
    var width: UInt32
    var height: UInt32
    var cellsX: UInt32
    var cellsY: UInt32
    var tilesX: UInt32
    var tilesY: UInt32
    var restart: UInt32
    var pad: UInt32
}

/// Mirrors TemporalFrame in SDRToHDR.metal.
struct TemporalFrameRecord {
    var globalDy: Int32
    var globalDx: Int32
    var hasTile: UInt32
    var moved: UInt32
    var resetCells: UInt32
    var changed: UInt32
    var levelCells: UInt32
    var resetPixels: UInt32
    var countMaxBits: UInt32
    var restart: UInt32
    var cut: UInt32
    var restartAll: UInt32
    var grain: UInt32
    var holdActive: UInt32
    var fill: Float
    var noiseMedian: Float
    var countMax: Float
    var cells: UInt32
    var holdMean: Float
    var holdCount: Float
}


/// Runs the temporal deblock alone on a sequence of 8-bit luma planes (one
/// call per frame, in order) and returns the deblocked stored luma in codes
/// (the source code where it does not act). For tools/deblock-reference parity
/// and timing: each frame is one command buffer holding only the deblock.
public final class HDRTemporalDeblockProbe {
    private let context: MetalContext
    private let engine: TemporalDeblockEngine
    private var y: MTLTexture?

    public init(device: MTLDevice) throws {
        context = try MetalContext(device: device)
        engine = try TemporalDeblockEngine(context: context, kernels: try context.kernels(youtubeTrim: false))
    }

    public var allocatedBytes: Int { engine.allocatedBytes }

    /// One encoder per pass with GPU timestamps (to check that the timed encoding computes the same frame).
    public var passTimer: GPUPassTimer? {
        get { engine.passTimer }
        set { engine.passTimer = newValue }
    }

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
        guard let command = context.commandQueue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
        let frame = try engine.encode(y: y, restart: restart, configuration: try configuration.validated(), commandBuffer: command,
                                      writeOutput: true)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw HDRProcessorError.pipelineCreationFailed(String(describing: error)) }
        var decisions = TemporalDeblockEngine.decisions(frame, width: width, height: height)
        decisions.gpuMilliseconds = (command.gpuEndTime - command.gpuStartTime) * 1000
        if !decisions.restart { decisions.tiles = engine.tileShifts }
        var luma = [Float](repeating: 0, count: width * height)
        frame.output!.getBytes(&luma, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        for i in luma.indices where luma[i] < 0 { luma[i] = Float(codes[i]) }
        var stored = [UInt16](repeating: 0, count: width * height)
        engine.average!.getBytes(&stored, bytesPerRow: width * 2, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let average = stored.map { Float($0) / 257 }
        let data = try JSONEncoder().encode(decisions)
        let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        return (luma, average, json)
    }
}
