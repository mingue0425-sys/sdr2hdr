import CoreVideo
import Foundation
import HDRCore
import HDRPlayerKit
import Metal

private struct BenchmarkOptions {
    var width = 1_920
    var height = 1_080
    var frames = 300
    var warmup = 30
    var mode: HDROutputMode = .edr
    var preset = HDRPresetResolver.productionDefault
    var precision: HDRDecodePrecision = .eightBit
    var chromaReconstructionMode: HDRChromaReconstructionMode = .nearest
    var presentationOnly = false
    /// HDRWindow's per-frame work: capture conversion (half-float to BGRA),
    /// processing of the BGRA frame, presentation into an EDR target.
    var overlayPipeline = false
    /// With `--overlay-input bgra` the frame arrives as 8-bit BGRA (HDRWindow
    /// while the overlay shows) and the conversion stage is skipped.
    var overlayInputBGRA = false
    var gainGuidance: HDRGainGuidance = .off
    var highlightAreaAwareness: Float = 0
    /// HDRWindow settings: broad surfaces held at SDR (0...1) and the midtone scale.
    var broadSurfaceSDR: Float = 0
    var midtoneAnchor = false
    var sdrTransfer: HDRSDRTransferInterpretation?
    var chromaExpansion: Float = 1
    /// Both YouTube decode trim strengths (`--youtube-trim 0...1`); nil keeps the preset's.
    var youtubeTrim: Float?
    /// The table the YouTube decode trim reads (`--youtube-trim-table NAME`,
    /// `HDRYouTubeTrimTable(studyName:)`); nil keeps the preset's.
    var youtubeTrimTable: HDRYouTubeTrimTable?
    /// `--pattern colour`: NV12 input with a hue sweep, varied luma and a
    /// little per-pixel noise instead of the neutral grey ramp, so table reads
    /// and colour steps see realistic, divergent inputs.
    var colourPattern = false
    /// `--perceptual-impact 0...1`: the player's HDR impact (vivid 0.65).
    var perceptualImpact: Float?

    init(arguments: [String]) {
        var index = 1
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--presentation-only" {
                presentationOnly = true
                index += 1
                continue
            }
            if argument == "--overlay-pipeline" {
                overlayPipeline = true
                index += 1
                continue
            }
            if index + 1 < arguments.count {
                switch argument {
                case "--overlay-input": overlayInputBGRA = arguments[index + 1].lowercased() == "bgra"
                case "--width": width = Int(arguments[index + 1]) ?? width
                case "--height": height = Int(arguments[index + 1]) ?? height
                case "--frames": frames = Int(arguments[index + 1]) ?? frames
                case "--warmup": warmup = Int(arguments[index + 1]) ?? warmup
                case "--mode": mode = HDROutputMode(rawValue: arguments[index + 1].uppercased()) ?? mode
                case "--preset": preset = arguments[index + 1].lowercased()
                case "--area-highlights":
                    guard let value = Float(arguments[index + 1]), (0...1).contains(value) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --area-highlights \(arguments[index + 1]) (0...1)\n".utf8))
                        exit(2)
                    }
                    highlightAreaAwareness = value
                case "--broad-surface-sdr":
                    guard let value = Float(arguments[index + 1]), (0...1).contains(value) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --broad-surface-sdr \(arguments[index + 1]) (0...1)\n".utf8))
                        exit(2)
                    }
                    broadSurfaceSDR = value
                case "--midtone-anchor":
                    guard ["on", "off"].contains(arguments[index + 1]) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --midtone-anchor \(arguments[index + 1]) (on|off)\n".utf8))
                        exit(2)
                    }
                    midtoneAnchor = arguments[index + 1] == "on"
                case "--sdr-transfer":
                    guard let parsed = HDRSDRTransferInterpretation(cliName: arguments[index + 1]) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --sdr-transfer \(arguments[index + 1])\n".utf8))
                        exit(2)
                    }
                    sdrTransfer = parsed
                case "--chroma-expansion":
                    guard let value = Float(arguments[index + 1]), (1...2).contains(value) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --chroma-expansion \(arguments[index + 1]) (1...2)\n".utf8))
                        exit(2)
                    }
                    chromaExpansion = value
                case "--youtube-trim":
                    guard let value = Float(arguments[index + 1]), (0...1).contains(value) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --youtube-trim \(arguments[index + 1]) (0...1)\n".utf8))
                        exit(2)
                    }
                    youtubeTrim = value
                case "--youtube-trim-table":
                    guard let parsed = HDRYouTubeTrimTable(studyName: arguments[index + 1]) else {
                        let names = HDRYouTubeTrimTable.allCases.map(\.studyName).joined(separator: "|")
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --youtube-trim-table \(arguments[index + 1]) (\(names))\n".utf8))
                        exit(2)
                    }
                    youtubeTrimTable = parsed
                case "--gain-guidance":
                    guard let parsed = HDRGainGuidance(cliName: arguments[index + 1]) else {
                        FileHandle.standardError.write(Data("HDRBenchmark: unsupported --gain-guidance \(arguments[index + 1]) (off|noise-gated)\n".utf8))
                        exit(2)
                    }
                    gainGuidance = parsed
                case "--precision":
                    switch arguments[index + 1].lowercased() {
                    case "automatic": precision = .automatic
                    case "8bit", "8-bit": precision = .eightBit
                    case "10bit", "10-bit", "p010": precision = .tenBitPreferred
                    default: break
                    }
                case "--pattern": colourPattern = ["colour", "color"].contains(arguments[index + 1].lowercased())
                case "--perceptual-impact": perceptualImpact = Float(arguments[index + 1])
                case "--chroma-reconstruction":
                    switch arguments[index + 1].lowercased() {
                    case "nearest": chromaReconstructionMode = .nearest
                    case "siting-aware-bilinear", "bilinear", "siting-aware":
                        chromaReconstructionMode = .sitingAwareBilinear
                    default: break
                    }
                default: break
                }
                index += 2
            } else {
                index += 1
            }
        }
        frames = max(frames, 1)
        warmup = max(warmup, 0)
    }
}

private func makeSyntheticNV12(width: Int, height: Int, colour: Bool = false) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let attributes: CFDictionary = [
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ] as CFDictionary
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        attributes,
        &pixelBuffer
    )
    guard status == kCVReturnSuccess, let pixelBuffer else {
        throw NSError(domain: "HDRBenchmark", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "CVPixelBufferCreate failed"])
    }

    CVBufferSetAttachment(
        pixelBuffer,
        kCVImageBufferColorPrimariesKey,
        kCVImageBufferColorPrimaries_ITU_R_709_2,
        .shouldPropagate
    )
    CVBufferSetAttachment(
        pixelBuffer,
        kCVImageBufferTransferFunctionKey,
        kCVImageBufferTransferFunction_ITU_R_709_2,
        .shouldPropagate
    )
    CVBufferSetAttachment(
        pixelBuffer,
        kCVImageBufferYCbCrMatrixKey,
        kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        .shouldPropagate
    )

    let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, [])
    guard lockStatus == kCVReturnSuccess else {
        throw NSError(domain: "HDRBenchmark", code: Int(lockStatus),
            userInfo: [NSLocalizedDescriptionKey: "NV12 benchmark input lock failed"])
    }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    guard CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) != nil,
          CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) != nil else {
        throw NSError(domain: "HDRBenchmark", code: 7,
            userInfo: [NSLocalizedDescriptionKey: "NV12 benchmark input planes unavailable"])
    }

    if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt8.self) {
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        for y in 0..<CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) {
            let row = yBase.advanced(by: y * rowBytes)
            for x in 0..<CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) {
                let ramp = Float(x) / Float(max(width - 1, 1))
                if colour {
                    // Luma: a diagonal ramp plus vertical bands and +-12 code noise.
                    let band = 0.5 + 0.5 * sinf(Float(y) / Float(max(height, 1)) * 18)
                    let noise = Int((UInt32(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663) >> 8) % 25) - 12
                    let value = 16 + Int((0.55 * ramp + 0.45 * band) * 219) + noise
                    row[x] = UInt8(min(max(value, 16), 235))
                } else {
                    row[x] = UInt8(min(max(16 + Int(ramp * 219), 16), 235))
                }
            }
        }
    }
    if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt8.self) {
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let uvWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        for y in 0..<uvHeight {
            let row = uvBase.advanced(by: y * rowBytes)
            for x in 0..<uvWidth {
                if colour {
                    let hue = (Float(x) / Float(max(uvWidth, 1)) * 3 + Float(y) / Float(max(uvHeight, 1))) * 2 * Float.pi
                    let radius = 40 + 70 * (0.5 + 0.5 * sinf(Float(y) / Float(max(uvHeight, 1)) * 7))
                    row[2 * x] = UInt8(min(max(128 + Int(radius * cosf(hue)), 16), 240))
                    row[2 * x + 1] = UInt8(min(max(128 + Int(radius * sinf(hue)), 16), 240))
                } else {
                    row[2 * x] = 128
                    row[2 * x + 1] = 128
                }
            }
        }
    }
    return pixelBuffer
}

private func makeSyntheticP010(width: Int, height: Int) throws -> CVPixelBuffer {
    var pixelBuffer: CVPixelBuffer?
    let attributes: CFDictionary = [
        kCVPixelBufferMetalCompatibilityKey as String: true,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:]
    ] as CFDictionary
    let status = CVPixelBufferCreate(
        kCFAllocatorDefault,
        width,
        height,
        kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
        attributes,
        &pixelBuffer
    )
    guard status == kCVReturnSuccess, let pixelBuffer else {
        throw NSError(domain: "HDRBenchmark", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "P010 CVPixelBufferCreate failed"])
    }
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
    CVBufferSetAttachment(pixelBuffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

    let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, [])
    guard lockStatus == kCVReturnSuccess else {
        throw NSError(domain: "HDRBenchmark", code: Int(lockStatus),
            userInfo: [NSLocalizedDescriptionKey: "P010 benchmark input lock failed"])
    }
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
    guard CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) != nil,
          CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) != nil else {
        throw NSError(domain: "HDRBenchmark", code: 7,
            userInfo: [NSLocalizedDescriptionKey: "P010 benchmark input planes unavailable"])
    }
    if let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0)?.assumingMemoryBound(to: UInt16.self) {
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        for y in 0..<CVPixelBufferGetHeightOfPlane(pixelBuffer, 0) {
            let row = yBase.advanced(by: y * rowBytes / MemoryLayout<UInt16>.stride)
            for x in 0..<CVPixelBufferGetWidthOfPlane(pixelBuffer, 0) {
                let ramp = Float(x) / Float(max(width - 1, 1))
                let code = UInt16(min(max(64 + Int(ramp * 876), 64), 940))
                row[x] = code << 6
            }
        }
    }
    if let uvBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1)?.assumingMemoryBound(to: UInt16.self) {
        let rowBytes = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        let uvWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let uvHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        for y in 0..<uvHeight {
            let row = uvBase.advanced(by: y * rowBytes / MemoryLayout<UInt16>.stride)
            for x in 0..<uvWidth {
                row[2 * x] = 512 << 6
                row[2 * x + 1] = 512 << 6
            }
        }
    }
    return pixelBuffer
}

private func percentile(_ values: [Double], _ fraction: Double) -> Double {
    guard !values.isEmpty else { return .nan }
    let sorted = values.sorted()
    let position = min(max(Int(Double(sorted.count - 1) * fraction), 0), sorted.count - 1)
    return sorted[position]
}

private func measuredGPUMilliseconds(_ commandBuffer: MTLCommandBuffer) throws -> Double {
    guard commandBuffer.status == .completed, commandBuffer.error == nil else {
        throw commandBuffer.error ?? NSError(domain: "HDRBenchmark", code: 5,
            userInfo: [NSLocalizedDescriptionKey: "GPU command did not complete successfully"])
    }
    let start = commandBuffer.gpuStartTime
    let end = commandBuffer.gpuEndTime
    guard start.isFinite, end.isFinite, start > 0, end > start else {
        throw NSError(domain: "HDRBenchmark", code: 6,
            userInfo: [NSLocalizedDescriptionKey: "GPU timing unavailable; no GPU performance verdict can be reported"])
    }
    return (end - start) * 1_000
}

private func runPresentationBenchmark(
    options: BenchmarkOptions,
    configuration: HDRConfiguration,
    device: MTLDevice
) throws {
    let renderer = try HDRPresentationRenderer(device: device)
    guard let queue = device.makeCommandQueue() else {
        throw NSError(domain: "HDRBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "Command queue unavailable"])
    }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba16Float,
        width: options.width,
        height: options.height,
        mipmapped: false
    )
    descriptor.storageMode = .private
    descriptor.usage = [.renderTarget]
    guard let target = device.makeTexture(descriptor: descriptor) else {
        throw NSError(domain: "HDRBenchmark", code: 4, userInfo: [NSLocalizedDescriptionKey: "Presentation target creation failed"])
    }

    let totalFrames = options.warmup + options.frames
    var gpuDurations: [Double] = []
    var cpuSubmissionDurations: [Double] = []
    gpuDurations.reserveCapacity(options.frames)
    cpuSubmissionDurations.reserveCapacity(options.frames)

    for frameIndex in 0..<totalFrames {
        let cpuStart = ProcessInfo.processInfo.systemUptime
        guard let commandBuffer = queue.makeCommandBuffer() else {
            throw HDRProcessorError.commandBufferCreationFailed
        }
        guard renderer.encodeTestPattern(
            to: target,
            commandBuffer: commandBuffer,
            masteringHeadroom: configuration.masteringHeadroom,
            displayHeadroom: 2
        ) else { throw HDRProcessorError.commandEncoderCreationFailed }
        commandBuffer.commit()
        let encodeEnd = ProcessInfo.processInfo.systemUptime
        commandBuffer.waitUntilCompleted()
        let gpuDuration = try measuredGPUMilliseconds(commandBuffer)
        if frameIndex >= options.warmup {
            gpuDurations.append(gpuDuration)
            cpuSubmissionDurations.append((encodeEnd - cpuStart) * 1_000)
        }
    }

    print("HDRPresentationBenchmark")
    print("device: \(device.name)")
    print("size: \(options.width)x\(options.height), format: rgba16Float, preset: \(options.preset), mastering: \(configuration.masteringHeadroom), effective peak nits: \(configuration.effectivePeakNits), display: 2.0, warmup: \(options.warmup), measured: \(options.frames)")
    print(String(format: "GPU p50: %.3f ms", percentile(gpuDurations, 0.50)))
    print(String(format: "GPU p95: %.3f ms", percentile(gpuDurations, 0.95)))
    print(String(format: "GPU p99: %.3f ms", percentile(gpuDurations, 0.99)))
    print(String(format: "GPU worst: %.3f ms", gpuDurations.max() ?? .nan))
    print(String(format: "CPU submission p50: %.3f ms", percentile(cpuSubmissionDurations, 0.50)))
    print(String(format: "CPU submission p95: %.3f ms", percentile(cpuSubmissionDurations, 0.95)))
    print(String(format: "CPU submission p99: %.3f ms", percentile(cpuSubmissionDurations, 0.99)))
    print("persistent presentation textures: 1")
    print("scope: offscreen test pattern, one command in flight; excludes source sampling and display pacing")
}

/// HDRWindow's frame: three command buffers per frame (conversion,
/// processing, presentation), each timed; one frame in flight.
private func runOverlayPipelineBenchmark(options: BenchmarkOptions, configuration: HDRConfiguration, device: MTLDevice) throws {
    let conversion = try CaptureConversion(device: device)
    let processor = try HDRProcessor(device: device, configuration: configuration)
    try processor.prepare(width: options.width, height: options.height)
    let presentation = try HDRPresentationRenderer(device: device)
    guard let queue = device.makeCommandQueue() else {
        throw NSError(domain: "HDRBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "Command queue unavailable"])
    }
    // A capture-like source: a horizontal ramp with a white quarter, in
    // extended linear sRGB half floats.
    let sourceDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: options.width,
                                                                    height: options.height, mipmapped: false)
    sourceDescriptor.usage = [.shaderRead]
    sourceDescriptor.storageMode = .shared
    let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: options.width,
                                                                    height: options.height, mipmapped: false)
    targetDescriptor.usage = [.renderTarget, .shaderRead]
    targetDescriptor.storageMode = .private
    guard let source = device.makeTexture(descriptor: sourceDescriptor), let target = device.makeTexture(descriptor: targetDescriptor) else {
        throw NSError(domain: "HDRBenchmark", code: 4, userInfo: [NSLocalizedDescriptionKey: "Texture creation failed"])
    }
    var row = [Float16](repeating: 1, count: options.width * 4)
    for y in 0..<options.height {
        for x in 0..<options.width {
            let v: Float = (x < options.width / 2 && y < options.height / 2) ? 1 : Float(x) / Float(options.width)
            row[x * 4] = Float16(v); row[x * 4 + 1] = Float16(v * 0.9); row[x * 4 + 2] = Float16(v * 0.8)
        }
        source.replace(region: MTLRegionMake2D(0, y, options.width, 1), mipmapLevel: 0, withBytes: row, bytesPerRow: options.width * 8)
    }
    let converted = try conversion.makeOutputBuffer(width: options.width, height: options.height)
    let size = CGSize(width: options.width, height: options.height)
    var stages: [[Double]] = [[], [], [], []]
    for frameIndex in 0..<(options.warmup + options.frames) {
        var convert: MTLCommandBuffer?
        if !options.overlayInputBGRA || frameIndex == 0 {
            guard let buffer = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
            _ = try conversion.encode(source: source, whiteScale: 1, output: converted, commandBuffer: buffer)
            buffer.commit()
            convert = buffer
        }
        guard let process = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
        let processed = try processor.process(pixelBuffer: converted, commandBuffer: process)
        process.commit()
        guard let present = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
        presentation.encodeOffscreen(texture: processed.texture, to: target, commandBuffer: present, sourceSize: size,
                                     drawableSize: size, orientation: .identity, fallbackToSDR: false,
                                     masteringHeadroom: max(configuration.masteringHeadroom * processor.lastSDRMidtoneScale, 1),
                                     displayHeadroom: 2)
        present.commit()
        present.waitUntilCompleted()
        if frameIndex >= options.warmup {
            stages[0].append(try convert.map(measuredGPUMilliseconds) ?? 0)
            stages[1].append(try measuredGPUMilliseconds(process))
            stages[2].append(try measuredGPUMilliseconds(present))
            stages[3].append((present.gpuEndTime - (convert ?? process).gpuStartTime) * 1_000)
        }
    }
    print("HDROverlayPipelineBenchmark")
    print("device: \(device.name)")
    print("size: \(options.width)x\(options.height), input: \(options.overlayInputBGRA ? "BGRA as captured (no conversion)" : "captured half float -> BGRA (BT.709 tag)"), preset: \(options.preset), area highlights: \(configuration.highlightAreaAwareness), broad surface sdr: \(configuration.broadSurfaceSDR), midtone anchor: \(configuration.sdrMidtoneAnchor ? "on" : "off"), sdr transfer: \(configuration.sdrTransferInterpretation.cliName), warmup: \(options.warmup), measured: \(options.frames)")
    for (name, values) in zip(["conversion", "processing", "presentation (span starts with the earlier buffers; overlaps them)", "frame (first start to last end)"], stages) {
        print(String(format: "%@ GPU p50: %.3f ms, p95: %.3f ms", name, percentile(values, 0.5), percentile(values, 0.95)))
    }
    print("scope: one frame in flight, offscreen presentation; excludes capture, compositing and display pacing")
}

private func run(options: BenchmarkOptions) throws {
    guard let device = MTLCreateSystemDefaultDevice() else {
        throw NSError(domain: "HDRBenchmark", code: 1, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
    }
    guard let resolvedConfiguration = HDRPresetResolver.configuration(for: options.preset) else {
        throw NSError(
            domain: "HDRBenchmark",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "unsupported preset: \(options.preset)"]
        )
    }
    if options.presentationOnly {
        try runPresentationBenchmark(options: options, configuration: resolvedConfiguration, device: device)
        return
    }
    if options.overlayPipeline {
        var configuration = resolvedConfiguration
        configuration.outputMode = options.mode
        configuration.highlightAreaAwareness = options.highlightAreaAwareness
        configuration.broadSurfaceSDR = options.broadSurfaceSDR
        configuration.sdrMidtoneAnchor = options.midtoneAnchor
        if let transfer = options.sdrTransfer { configuration.sdrTransferInterpretation = transfer }
        try runOverlayPipelineBenchmark(options: options, configuration: configuration, device: device)
        return
    }
    let pixelBuffer = try options.precision == .tenBitPreferred
        ? makeSyntheticP010(width: options.width, height: options.height)
        : makeSyntheticNV12(width: options.width, height: options.height, colour: options.colourPattern)
    var configuration = resolvedConfiguration
    configuration.outputMode = options.mode
    configuration.chromaReconstructionMode = options.chromaReconstructionMode
    configuration.gainGuidance = options.gainGuidance
    configuration.highlightAreaAwareness = options.highlightAreaAwareness
    configuration.broadSurfaceSDR = options.broadSurfaceSDR
    configuration.sdrMidtoneAnchor = options.midtoneAnchor
    if let transfer = options.sdrTransfer { configuration.sdrTransferInterpretation = transfer }
    configuration.chromaExpansion = options.chromaExpansion
    if let trim = options.youtubeTrim {
        configuration.youtubeToneTrim = trim
        configuration.youtubeChromaTrim = trim
    }
    if let table = options.youtubeTrimTable { configuration.youtubeTrimTable = table }
    if let impact = options.perceptualImpact { configuration.perceptualImpact = min(max(impact, 0), 1) }
    let processor = try HDRProcessor(device: device, configuration: configuration)
    try processor.prepare(width: options.width, height: options.height)
    guard let queue = device.makeCommandQueue() else {
        throw NSError(domain: "HDRBenchmark", code: 2, userInfo: [NSLocalizedDescriptionKey: "Command queue unavailable"])
    }

    let totalFrames = options.warmup + options.frames
    var gpuDurations: [Double] = []
    var cpuSubmissionDurations: [Double] = []
    gpuDurations.reserveCapacity(options.frames)
    cpuSubmissionDurations.reserveCapacity(options.frames)

    for frameIndex in 0..<totalFrames {
        let cpuStart = ProcessInfo.processInfo.systemUptime
        guard let commandBuffer = queue.makeCommandBuffer() else {
            throw HDRProcessorError.commandBufferCreationFailed
        }
        _ = try processor.process(pixelBuffer: pixelBuffer, commandBuffer: commandBuffer)
        commandBuffer.commit()
        let encodeEnd = ProcessInfo.processInfo.systemUptime
        commandBuffer.waitUntilCompleted()
        let gpuDuration = try measuredGPUMilliseconds(commandBuffer)

        if frameIndex >= options.warmup {
            gpuDurations.append(gpuDuration)
            cpuSubmissionDurations.append((encodeEnd - cpuStart) * 1_000)
        }
    }

    let gpuP50 = percentile(gpuDurations, 0.50)
    let gpuP95 = percentile(gpuDurations, 0.95)
    let gpuP99 = percentile(gpuDurations, 0.99)
    let cpuP50 = percentile(cpuSubmissionDurations, 0.50)
    let cpuP95 = percentile(cpuSubmissionDurations, 0.95)
    let cpuP99 = percentile(cpuSubmissionDurations, 0.99)
    let fps = gpuP50 > 0 ? 1_000 / gpuP50 : .nan
    let precisionLabel = options.precision == .tenBitPreferred ? "P010 10-bit" : "NV12 8-bit"

    print("HDRBenchmark")
    print("device: \(device.name)")
    let reconstructionLabel = options.chromaReconstructionMode == .nearest
        ? "nearest"
        : "siting-aware-bilinear"
    print("size: \(options.width)x\(options.height), mode: \(options.mode.rawValue), precision: \(precisionLabel), chroma: \(reconstructionLabel), preset: \(options.preset), gain guidance: \(options.gainGuidance.isEnabled ? "r\(options.gainGuidance.radius) t\(options.gainGuidance.tolerance)" : "off"), area highlights: \(options.highlightAreaAwareness), broad surface sdr: \(options.broadSurfaceSDR), midtone anchor: \(options.midtoneAnchor ? "on" : "off"), sdr transfer: \(options.sdrTransfer?.cliName ?? "preset"), chroma expansion: \(options.chromaExpansion), youtube trim: \(configuration.youtubeToneTrim)/\(configuration.youtubeChromaTrim), youtube trim table: \(configuration.youtubeTrimTable.studyName), warmup: \(options.warmup), measured: \(options.frames)")
    print(String(format: "GPU p50: %.3f ms", gpuP50))
    print(String(format: "GPU p95: %.3f ms", gpuP95))
    print(String(format: "GPU p99: %.3f ms", gpuP99))
    print(String(format: "GPU worst: %.3f ms", gpuDurations.max() ?? .nan))
    print(String(format: "CPU submission p50: %.3f ms", cpuP50))
    print(String(format: "CPU submission p95: %.3f ms", cpuP95))
    print(String(format: "CPU submission p99: %.3f ms", cpuP99))
    print(String(format: "GPU FPS equivalent: %.2f", fps))
    let metrics = processor.runtimeMetrics
    print("output texture allocations: \(metrics.outputTextureAllocations) persistent texture(s)")
    print("output texture logical memory: \(metrics.outputTextureLogicalBytes) bytes")
    print("temporal estimate buffers: \(metrics.temporalEstimateBufferAllocations) persistent buffer(s)")
    print("scope: synthetic transform, one command in flight; excludes decode, presentation and display pacing")
}

do {
    try run(options: BenchmarkOptions(arguments: CommandLine.arguments))
} catch {
    fputs("HDRBenchmark failed: \(error.localizedDescription)\n", stderr)
    exit(1)
}
