import CoreMedia
import CoreVideo
import Foundation
import HDRCalibration
import HDRCore
import HDRPlayerKit
import Metal
import simd

/// Measures the deblocking design's flat-area and texture yardsticks
/// (`FlatAreaMetrics`) on a crop of a real video at source resolution, frame
/// by frame, and writes one JSON report.
///
/// Frames come from `SourceFrameReader` (ffmpeg, no scaling, no re-encode), so
/// a VP9 source keeps its own block grid. Panels:
///
/// - `source`: the stored 8-bit luma codes of the crop;
/// - `off`: the player's output for the preset (`--preset`), as BT.2020
///   luminance in 10-bit PQ codes (0…1023);
/// - `on` (only with an `--on-…` override): the same with that override.
///
/// The flat mask comes from the source codes. Grid steps use 0.5 code for the
/// source and, for off and on, half the median non-zero step of the off output
/// in the same frame (one source step as it appears after the curve).
enum SourceStudy {
    struct Overrides: Codable {
        var dequantize: Float?
        var grid: Int?
        var chroma: Float?
        var isEmpty: Bool { dequantize == nil && grid == nil && chroma == nil }

        func apply(to configuration: inout HDRConfiguration) {
            if let dequantize { configuration.sdrDequantizeStrength = dequantize }
            if let grid { configuration.sceneStatisticsGridWidth = grid }
            if let chroma { configuration.chromaExpansion = chroma }
        }
    }

    /// One deblock setting compared against off: `128`, `64` or `0` (block
    /// estimate), `64t` / `128t` for the temporal deblock, or `64b` / `128b`
    /// for the offline bidirectional temporal deblock (past and future frames).
    struct DeblockVariant: Codable {
        var name: String
        var maxLevel: Int
        var gradientGate: Bool
        var temporal: Bool
        /// Bidirectional (sdrDeblockTemporalFuture); nil in reports written before it existed.
        var future: Bool?

        init?(_ spec: String, gradientGate: Bool) {
            let future = spec.hasSuffix("b")
            let temporal = future || spec.hasSuffix("t")
            guard let level = Int(temporal ? String(spec.dropLast()) : spec),
                  (temporal ? [64, 128] : [0, 64, 128]).contains(level) else { return nil }
            name = "deblock-" + spec
            maxLevel = level
            self.gradientGate = gradientGate
            self.temporal = temporal
            self.future = future
        }

        func apply(to configuration: inout HDRConfiguration) {
            configuration.sdrDeblockStrength = 1
            configuration.sdrDeblockMaxLevel = maxLevel
            configuration.sdrDeblockRangeCodes = 1
            configuration.sdrDeblockClampCodes = 1
            configuration.sdrDeblockGradientGate = gradientGate
            configuration.sdrDeblockTemporal = temporal
            configuration.sdrDeblockTemporalFuture = future ?? false
        }
    }

    struct Report: Codable {
        var input: String
        var crop: [Int]
        var fromSeconds: Double
        var seconds: Double
        var leadInSeconds: Double
        var framesPerSecond: Double
        var frameSize: [Int]
        var preset: String
        var on: Overrides?
        var deblock: [DeblockVariant]?
        /// Bidirectional variants: frames converted per backward pass, and the frames after them it also reads.
        var futureChunk: Int?
        var futureLookahead: Int?
        /// Temporal variants: every frame's path and cut decisions and timings (lead-in included).
        var temporal: [String: [HDRTemporalDeblockFrame]]?
        /// Per panel, every frame's GPU time of its command buffer (the conversion, and the temporal deblock when on).
        var commandGPUMilliseconds: [String: [Double]]?
        var decode: String
        var units: [String: String]
        var summary: [String: FlatAreaAccumulator.Summary]
        var perFrame: [String: [FlatAreaMetrics.Frame]]
    }

    static func run(input: URL, output: URL, crop: (x: Int, y: Int, width: Int, height: Int), from: Double,
                    seconds: Double, leadIn: Double, options: PlayerOptions, on overrides: Overrides,
                    deblock: [DeblockVariant] = [], futureChunk: Int = 16, futureLookahead: Int = 16,
                    dumpDirectory: URL?, dumpFrames: Int, clip: URL? = nil) async throws -> Report {
        guard crop.x % FlatAreaMetrics.group == 0, crop.y % FlatAreaMetrics.group == 0, crop.width > 2, crop.height > 2 else {
            throw NSError(domain: "HDRSample", code: 20, userInfo: [NSLocalizedDescriptionKey:
                "--crop must start on the \(FlatAreaMetrics.group)-pixel grid (x and y multiples of \(FlatAreaMetrics.group))"])
        }
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw NSError(domain: "HDRSample", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
        }
        let offConfiguration = try options.baseConfiguration().validated()
        var onConfiguration = offConfiguration
        overrides.apply(to: &onConfiguration)
        onConfiguration = try onConfiguration.validated()

        let start = max(from - leadIn, 0)
        let reader = try await SourceFrameReader(url: input, startSeconds: start, durationSeconds: from - start + seconds)
        guard crop.x + crop.width <= reader.width, crop.y + crop.height <= reader.height else {
            throw NSError(domain: "HDRSample", code: 21, userInfo: [NSLocalizedDescriptionKey:
                "--crop exceeds the \(reader.width)x\(reader.height) frame"])
        }
        let fps = reader.framesPerSecond > 0 ? reader.framesPerSecond : 30
        // A crop that is not a multiple of the grid must end at the frame edge, or its last blocks would be partial.
        for (end, size, frameSize) in [(crop.x + crop.width, crop.width, reader.width), (crop.y + crop.height, crop.height, reader.height)]
            where size % FlatAreaMetrics.group != 0 && end != frameSize {
            throw NSError(domain: "HDRSample", code: 22, userInfo: [NSLocalizedDescriptionKey:
                "--crop width and height must be multiples of \(FlatAreaMetrics.group) or reach the frame edge"])
        }

        return try measure(reader: reader, input: input, output: output, crop: crop, from: from, seconds: seconds,
                           start: start, fps: fps, options: options, overrides: overrides, deblock: deblock,
                           futureChunk: max(futureChunk, 1), futureLookahead: max(futureLookahead, 0),
                           offConfiguration: offConfiguration, onConfiguration: onConfiguration,
                           device: device, queue: queue, dumpDirectory: dumpDirectory, dumpFrames: dumpFrames, clip: clip)
    }

    /// The synchronous part: decode, convert, measure and write.
    private static func measure(
        reader: SourceFrameReader, input: URL, output: URL, crop: (x: Int, y: Int, width: Int, height: Int),
        from: Double, seconds: Double, start: Double, fps: Double, options: PlayerOptions, overrides: Overrides,
        deblock: [DeblockVariant], futureChunk: Int, futureLookahead: Int,
        offConfiguration: HDRConfiguration, onConfiguration: HDRConfiguration,
        device: MTLDevice, queue: MTLCommandQueue, dumpDirectory: URL?, dumpFrames: Int, clip clipURL: URL?
    ) throws -> Report {
        var panels: [(name: String, processor: HDRProcessor, configuration: HDRConfiguration)] = [
            ("off", try HDRProcessor(device: device, configuration: offConfiguration), offConfiguration)
        ]
        if !overrides.isEmpty {
            panels.append(("on", try HDRProcessor(device: device, configuration: onConfiguration), onConfiguration))
        }
        for variant in deblock {
            var configuration = offConfiguration
            variant.apply(to: &configuration)
            configuration = try configuration.validated()
            panels.append((variant.name, try HDRProcessor(device: device, configuration: configuration), configuration))
        }
        // The deblocked stored luma in source codes (dequantize off), measured like the source panel.
        // A clip run skips the stored probe; the clip shows off | the one compared panel.
        let probe = deblock.isEmpty || clipURL != nil ? nil : try HDRDeblockProbe(device: device)
        let clip = try clipURL.map { url -> (writer: SideBySideClip, panel: String) in
            guard panels.count == 2 else {
                throw NSError(domain: "HDRSample", code: 32, userInfo: [NSLocalizedDescriptionKey: "--clip needs exactly one --on-… override or one --on-deblock variant"])
            }
            return (try SideBySideClip(output: url, panelWidth: crop.width, height: crop.height, framesPerSecond: fps), panels[1].name)
        }
        var storedConfigurations: [(name: String, configuration: HDRConfiguration)] = []
        for (variant, panel) in zip(deblock, panels.suffix(deblock.count)) where !variant.temporal {
            storedConfigurations.append((variant.name + ".stored", panel.configuration))
        }
        // A temporal variant's stored panel is its processor's own deblocked luma (stateful, every frame).
        let temporalNames = Set(deblock.filter(\.temporal).map(\.name))
        // The stored temporal luma is written only for the study (playback computes it in the main kernel).
        for panel in panels where temporalNames.contains(panel.name) { panel.processor.recordsTemporalDeblockOutput = clipURL == nil }
        var temporalFrames: [String: [HDRTemporalDeblockFrame]] = [:]
        var commandGPU: [String: [Double]] = [:]
        let readback: MTLTexture = try {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: crop.width, height: crop.height, mipmapped: false)
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw HDRProcessorError.outputTextureCreationFailed
            }
            return texture
        }()
        var accumulators: [String: FlatAreaAccumulator] = ["source": FlatAreaAccumulator()]
        for panel in panels { accumulators[panel.name] = FlatAreaAccumulator() }
        if probe != nil { for stored in storedConfigurations { accumulators[stored.name] = FlatAreaAccumulator() } }
        if clipURL == nil { for name in temporalNames { accumulators[name + ".stored"] = FlatAreaAccumulator() } }
        if let dumpDirectory { try FileManager.default.createDirectory(at: dumpDirectory, withIntermediateDirectories: true) }

        // Bidirectional panels: frames are read ahead in chunks. Each chunk's backward pass runs over the chunk and
        // the next `futureLookahead` frames (read but not yet converted), so each converted frame sees up to that many
        // frames ahead of the chunk's end. The reader makes a new pixel buffer per frame, so holding them is safe.
        let futureNames = Set(deblock.filter { $0.future == true }.map(\.name))
        let futurePanels = panels.filter { futureNames.contains($0.name) }
        var pending: [CVPixelBuffer] = []
        var readerDone = false, preparedLeft = 0
        func readAhead(_ count: Int) throws {
            while !readerDone && pending.count < count {
                if let next = try reader.next() { pending.append(next) } else { readerDone = true }
            }
        }

        var index = 0, measured = 0
        while true {
            if !futurePanels.isEmpty && preparedLeft == 0 {
                try readAhead(futureChunk + futureLookahead)
                preparedLeft = min(futureChunk, pending.count)
                for panel in futurePanels {
                    try panel.processor.prepareTemporalDeblockFuture(pending, keep: preparedLeft)
                }
            } else {
                try readAhead(1)
            }
            guard !pending.isEmpty else { break }
            let pixelBuffer = pending.removeFirst()
            if preparedLeft > 0 { preparedLeft -= 1 }
            let frameSeconds = start + Double(index) / fps
            index += 1
            let timestamp = CMTime(seconds: frameSeconds, preferredTimescale: 60_000)
            var outputs: [String: [Float]] = [:]
            var clipFrames: [String: [Float16]] = [:]
            var temporalStored: [String: [Float]] = [:]
            for panel in panels {
                guard let command = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
                let frame = try panel.processor.process(pixelBuffer: pixelBuffer, timestamp: timestamp, commandBuffer: command)
                guard let blit = command.makeBlitCommandEncoder() else { throw HDRProcessorError.commandBufferCreationFailed }
                blit.copy(from: frame.texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: crop.x, y: crop.y, z: 0),
                          sourceSize: MTLSize(width: crop.width, height: crop.height, depth: 1),
                          to: readback, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
                blit.endEncoding()
                command.commit()
                command.waitUntilCompleted()
                guard command.status == .completed else {
                    throw command.error ?? NSError(domain: "HDRSample", code: 6, userInfo: [NSLocalizedDescriptionKey: "Metal processing failed"])
                }
                commandGPU[panel.name, default: []].append((command.gpuEndTime - command.gpuStartTime) * 1000)
                outputs[panel.name] = pqLuma(readback, paperWhiteNits: panel.configuration.paperWhiteNits)
                if clip != nil { clipFrames[panel.name] = SideBySideClip.halves(readback) }
                if temporalNames.contains(panel.name), let last = panel.processor.lastTemporalDeblock {
                    temporalFrames[panel.name, default: []].append(last.frame)
                    if let output = last.output {
                        var values = [Float](repeating: 0, count: crop.width * crop.height)
                        output.getBytes(&values, bytesPerRow: crop.width * 4,
                                        from: MTLRegionMake2D(crop.x, crop.y, crop.width, crop.height), mipmapLevel: 0)
                        temporalStored[panel.name] = values
                    }
                }
            }
            // The lead-in only settles the scene statistics, as in playback.
            guard frameSeconds >= from - 0.5 / fps else { continue }
            if let clip {
                try clip.writer.append(off: clipFrames["off"]!, on: clipFrames[clip.panel]!,
                                       paperWhiteNits: (panels[0].configuration.paperWhiteNits, panels[1].configuration.paperWhiteNits))
            }
            let source = sourceLuma(pixelBuffer, crop: crop)
            let flat = FlatAreaMetrics.flatMask(source: source, width: crop.width, height: crop.height)
            let sourceFrame = FlatAreaMetrics.measure(values: source, source: nil, width: crop.width, height: crop.height,
                                                      originX: crop.x, originY: crop.y, flat: flat, threshold: 0.5)
            accumulators["source"]!.add(sourceFrame, values: source, flat: flat)
            if clip == nil {
                for (name, raw) in temporalStored {
                    // -1 where the filter did not act: the stored code itself.
                    let values = zip(raw, source).map { $0 < 0 ? $1 : $0 }
                    let frame = FlatAreaMetrics.measure(values: values, source: source, width: crop.width, height: crop.height,
                                                        originX: crop.x, originY: crop.y, flat: flat, threshold: 0.5)
                    accumulators[name + ".stored"]!.add(frame, values: values, flat: flat)
                    if let dumpDirectory, measured < dumpFrames {
                        try dump(values, to: dumpDirectory.appendingPathComponent(String(format: "\(name).stored-%04d.f32", measured)))
                    }
                }
            }
            if let probe {
                let plane = fullLuma(pixelBuffer)
                for stored in storedConfigurations {
                    let full = try probe.luma(codes: plane.codes, width: plane.width, height: plane.height,
                                              configuration: stored.configuration)
                    var values = [Float](repeating: 0, count: crop.width * crop.height)
                    for y in 0..<crop.height {
                        for x in 0..<crop.width { values[y * crop.width + x] = full[(crop.y + y) * plane.width + crop.x + x] }
                    }
                    let frame = FlatAreaMetrics.measure(values: values, source: source, width: crop.width, height: crop.height,
                                                        originX: crop.x, originY: crop.y, flat: flat, threshold: 0.5)
                    accumulators[stored.name]!.add(frame, values: values, flat: flat)
                    if let dumpDirectory, measured < dumpFrames {
                        try dump(values, to: dumpDirectory.appendingPathComponent(String(format: "\(stored.name)-%04d.f32", measured)))
                    }
                }
            }
            let off = outputs["off"]!
            let threshold = FlatAreaMetrics.stepThreshold(values: off, width: crop.width, height: crop.height, mask: flat)
                ?? .infinity
            for panel in panels {
                let values = outputs[panel.name]!
                let frame = FlatAreaMetrics.measure(values: values, source: source, width: crop.width, height: crop.height,
                                                    originX: crop.x, originY: crop.y, flat: flat, threshold: threshold)
                accumulators[panel.name]!.add(frame, values: values, flat: flat)
            }
            if let dumpDirectory, measured < dumpFrames {
                try dump(source.map { UInt8($0) }, to: dumpDirectory.appendingPathComponent(String(format: "src-%04d.u8", measured)))
                for panel in panels {
                    try dump(outputs[panel.name]!, to: dumpDirectory.appendingPathComponent(String(format: "\(panel.name)-%04d.f32", measured)))
                }
            }
            measured += 1
        }
        guard measured > 0 else {
            throw NSError(domain: "HDRSample", code: 11, userInfo: [NSLocalizedDescriptionKey: "No frame decoded from \(from)s"])
        }
        try clip?.writer.finish()

        let report = Report(
            input: input.path, crop: [crop.x, crop.y, crop.width, crop.height], fromSeconds: from, seconds: seconds,
            leadInSeconds: from - start, framesPerSecond: fps, frameSize: [reader.width, reader.height],
            preset: options.preset, on: overrides.isEmpty ? nil : overrides, deblock: deblock.isEmpty ? nil : deblock,
            futureChunk: futurePanels.isEmpty ? nil : futureChunk,
            futureLookahead: futurePanels.isEmpty ? nil : futureLookahead,
            temporal: temporalFrames.isEmpty ? nil : temporalFrames,
            commandGPUMilliseconds: commandGPU,
            decode: "ffmpeg software decode, NV12 at source size, no scaling, no re-encode",
            units: ["source": "8-bit stored luma codes", "off": "BT.2020 output luminance, 10-bit PQ codes (0-1023)",
                    "on": "as off", "deblock-*": "as off",
                    "deblock-*.stored": "deblocked stored luma in 8-bit codes (dequantize off), thresholds as source"],
            summary: accumulators.mapValues(\.summary),
            perFrame: accumulators.mapValues(\.perFrame)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(report).write(to: output)
        return report
    }

    /// The whole luma plane (plane 0 of NV12), rows packed.
    private static func fullLuma(_ pixelBuffer: CVPixelBuffer) -> (codes: [UInt8], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        var codes = [UInt8](repeating: 0, count: width * height)
        codes.withUnsafeMutableBufferPointer { out in
            for y in 0..<height { (out.baseAddress! + y * width).update(from: base + y * rowBytes, count: width) }
        }
        return (codes, width, height)
    }

    /// The crop's stored luma codes (plane 0 of NV12).
    private static func sourceLuma(_ pixelBuffer: CVPixelBuffer, crop: (x: Int, y: Int, width: Int, height: Int)) -> [Float] {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        var values = [Float](repeating: 0, count: crop.width * crop.height)
        for y in 0..<crop.height {
            let row = base + (crop.y + y) * rowBytes + crop.x
            for x in 0..<crop.width { values[y * crop.width + x] = Float(row[x]) }
        }
        return values
    }

    /// BT.2020 luminance of the read-back crop (1.0 = SDR white) as 10-bit PQ codes.
    private static func pqLuma(_ texture: MTLTexture, paperWhiteNits: Float) -> [Float] {
        var halves = [Float16](repeating: 0, count: texture.width * texture.height * 4)
        texture.getBytes(&halves, bytesPerRow: texture.width * 8,
                         from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        var values = [Float](repeating: 0, count: texture.width * texture.height)
        for i in values.indices {
            let rgb = SIMD3<Float>(Float(halves[i * 4]), Float(halves[i * 4 + 1]), Float(halves[i * 4 + 2]))
            let nits = max(simd_dot(rgb, HDRColorMath.bt2020Luminance), 0) * paperWhiteNits
            values[i] = HDRColorMath.pqEncode(nits: min(nits, 10_000)) * 1023
        }
        return values
    }

    private static func dump<T>(_ values: [T], to url: URL) throws {
        try values.withUnsafeBytes { Data($0) }.write(to: url)
    }
}
