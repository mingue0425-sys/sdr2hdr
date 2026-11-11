import AVFoundation
import CoreVideo
import Foundation
import HDRCore
import HDRPlayerKit
import Metal

private func argumentValue(_ name: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}

private func run(arguments: [String]) async throws {
    guard let inputPath = argumentValue("--input", in: arguments) else {
        throw NSError(domain: "HDRSample", code: 1, userInfo: [NSLocalizedDescriptionKey: "Usage: HDRSample --input /path/to/video [--frames N] [--mode EDR|PQ] [--preset calibrated-v4] [--precision automatic|8bit|10bit] [--sdr-transfer bt709-oetf|bt709-toe|bt1886] [--gain-guidance off|noise-gated] | --input /path/to/video --area-sheet out.png [--at seconds] [--preset NAME] [--sdr-transfer NAME] [--compare-sdr-transfer NAME] [--off-chroma K] [--on-chroma K]"])
    }
    // Area-aware highlights comparison sheet: the frame at --at seconds as
    // the player renders it, off | on | reduction, written to a PNG.
    if let sheetPath = argumentValue("--area-sheet", in: arguments) {
        var options = PlayerOptions()
        if let preset = argumentValue("--preset", in: arguments) { options.preset = preset }
        if let value = argumentValue("--sdr-transfer", in: arguments) {
            guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
            }
            options.sdrTransferInterpretation = policy
        }
        var compareTransfer: HDRSDRTransferInterpretation?
        if let value = argumentValue("--compare-sdr-transfer", in: arguments) {
            guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
                throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
            }
            compareTransfer = policy
        }
        // Overrides of the player's chroma expansion for the two panels.
        let offChroma = argumentValue("--off-chroma", in: arguments).flatMap(Float.init)
        let onChroma = argumentValue("--on-chroma", in: arguments).flatMap(Float.init)
        let seconds = Double(argumentValue("--at", in: arguments) ?? "0") ?? 0
        let summary = try await AreaSheet.write(
            input: URL(fileURLWithPath: inputPath), output: URL(fileURLWithPath: sheetPath), seconds: seconds, options: options,
            compareTransfer: compareTransfer, chromaExpansion: (offChroma, onChroma)
        )
        print(String(
            format: "area sheet %@: frame %.2fs %dx%d, changed %.1f%% of pixels, display mean %.3f -> %.3f, max %.2f -> %.2f, above 1.5x white %.1f%% -> %.1f%%",
            sheetPath, summary.frameSeconds, summary.width, summary.height, summary.changedShare * 100,
            summary.offMean, summary.onMean, summary.offMax, summary.onMax,
            summary.offBrightShare * 100, summary.onBrightShare * 100
        ))
        return
    }
    let requestedFrames = max(Int(argumentValue("--frames", in: arguments) ?? "1") ?? 1, 1)
    let outputMode = HDROutputMode(rawValue: (argumentValue("--mode", in: arguments) ?? "EDR").uppercased()) ?? .edr
    let presetName = argumentValue("--preset", in: arguments) ?? HDRPresetResolver.productionDefault
    let precision: HDRDecodePrecision
    switch (argumentValue("--precision", in: arguments) ?? "automatic").lowercased() {
    case "automatic": precision = .automatic
    case "8bit", "8-bit": precision = .eightBit
    case "10bit", "10-bit", "p010": precision = .tenBitPreferred
    default:
        throw NSError(domain: "HDRSample", code: 8, userInfo: [NSLocalizedDescriptionKey: "Unsupported decode precision"])
    }
    guard var configuration = HDRPresetResolver.configuration(for: presetName) else {
        throw NSError(domain: "HDRSample", code: 7, userInfo: [NSLocalizedDescriptionKey: "Unsupported preset: \(presetName)"])
    }
    if let value = argumentValue("--sdr-transfer", in: arguments) {
        guard let policy = HDRSDRTransferInterpretation(cliName: value) else {
            throw NSError(domain: "HDRSample", code: 9, userInfo: [NSLocalizedDescriptionKey: "Unsupported SDR transfer interpretation: \(value)"])
        }
        configuration.sdrTransferInterpretation = policy
    }
    if let value = argumentValue("--gain-guidance", in: arguments) {
        guard let guidance = HDRGainGuidance(cliName: value) else {
            throw NSError(domain: "HDRSample", code: 10, userInfo: [NSLocalizedDescriptionKey: "Unsupported gain guidance: \(value) (off|noise-gated)"])
        }
        configuration.gainGuidance = guidance
    }
    guard let device = MTLCreateSystemDefaultDevice() else {
        throw NSError(domain: "HDRSample", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
    }

    let asset = AVURLAsset(url: URL(fileURLWithPath: inputPath))
    guard let track = try await UndecodableVideoAdvice.videoTrack(of: asset, url: asset.url) else {
        throw NSError(domain: "HDRSample", code: 3, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
    }
    if let advice = try await UndecodableVideoAdvice.check(track: track, url: asset.url) {
        throw NSError(domain: "HDRSample", code: 7, userInfo: [NSLocalizedDescriptionKey: advice])
    }
    let precisionDecision = await HDRDecodePrecisionResolver.resolve(
        asset: asset,
        requested: precision
    )
    let reader = try AVAssetReader(asset: asset)
    let outputSettings = HDRVideoOutputConfiguration.pixelBufferAttributes(
        forResolvedPrecision: precisionDecision.resolved
    )
        .reduce(into: [String: Any]()) { result, item in
            result[item.key] = item.value
        }
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: outputSettings)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
        throw NSError(domain: "HDRSample", code: 4, userInfo: [NSLocalizedDescriptionKey: "Cannot add AVAssetReader output"])
    }
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? NSError(domain: "HDRSample", code: 5, userInfo: [NSLocalizedDescriptionKey: "AVAssetReader failed to start"])
    }

    configuration.outputMode = outputMode
    let processor = try HDRProcessor(device: device, configuration: configuration)
    guard let queue = device.makeCommandQueue() else {
        throw HDRProcessorError.commandQueueCreationFailed
    }

    print("decode precision decision: \(precisionDecision.diagnosticDescription)")
    print("sdr transfer interpretation: \(configuration.sdrTransferInterpretation.rawValue)")
    print("gain guidance: \(configuration.gainGuidance.isEnabled ? "radius \(configuration.gainGuidance.radius), tolerance \(configuration.gainGuidance.tolerance)" : "off")")
    var processed = 0
    while processed < requestedFrames, let sampleBuffer = output.copyNextSampleBuffer() {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer),
              let commandBuffer = queue.makeCommandBuffer() else {
            throw HDRProcessorError.commandBufferCreationFailed
        }
        if processed == 0,
           let actual = HDRInputPixelFormat(coreVideoFormat: CVPixelBufferGetPixelFormatType(pixelBuffer)),
           actual.bitDepth != precisionDecision.resolved.bitDepth {
            print(
                "AUTOMATIC_DECODE_PRECISION_MISMATCH expected=\(precisionDecision.resolved.rawValue) " +
                "actual=\(actual.diagnosticName)"
            )
        }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        _ = try processor.process(pixelBuffer: pixelBuffer, timestamp: timestamp, commandBuffer: commandBuffer)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commandBuffer.addCompletedHandler { _ in
                continuation.resume()
            }
            commandBuffer.commit()
        }
        guard commandBuffer.status == .completed else {
            throw commandBuffer.error ?? NSError(domain: "HDRSample", code: 6, userInfo: [NSLocalizedDescriptionKey: "Metal processing failed"])
        }
        processed += 1
        print("processed frame \(processed) at \(timestamp.seconds)s -> \(outputMode.rawValue) RGBA16Float")
    }
    print("HDRSample complete: \(processed) frame(s); no output encoding was performed")
}

@main
private struct HDRSampleMain {
    static func main() async {
        do {
            try await run(arguments: CommandLine.arguments)
        } catch {
            fputs("HDRSample failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
