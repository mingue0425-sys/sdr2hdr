import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import HDRCore
import HDRPlayerKit
import ImageIO
import Metal
import simd
import UniformTypeIdentifiers

/// Renders one frame of a video as the player would, with area-aware
/// highlights off and on, and writes them side by side to a PNG for
/// inspection (8-bit sRGB, or 16-bit Display P3 with `colour: .p3`):
///
///     off | on | reduction
///
/// With `compareTransfer` the two panels are instead the given options and
/// the same options with that SDR decode (area-aware highlights as given):
///
///     --sdr-transfer | compare decode | reduction
///
/// With `comparePreset` they are the given options and the same options with
/// that preset (`--preset | --compare-preset | reduction`). Each panel is mapped
/// from its own real peak (`HDRConfiguration.effectivePresentationPeak`).
///
/// Both pictures are mapped for a 2.0x EDR display the way
/// `Presentation.metal` does and then shown at half scale (SDR white is 50%
/// linear), so highlights above SDR white stay distinguishable in an SDR
/// image. The third panel is `1 - on/off` luminance: white where the feature
/// removed the most.
enum AreaSheet {
    /// The sheet's colour space. `.srgb`: panels converted to BT.709 (negative
    /// channels clipped) and written as an 8-bit sRGB PNG. `.p3`: converted to
    /// Display P3 instead (clipped at the P3 gamut edge, not BT.709), encoded
    /// with the sRGB transfer and written as a 16-bit RGB PNG tagged Display P3.
    enum Colour: String {
        case srgb, p3
    }

    struct Summary {
        var frameSeconds: Double
        var width: Int
        var height: Int
        /// Share of pixels whose luminance the feature lowered by over 2%.
        var changedShare: Double
        /// Mean and maximum display luminance (1.0 = SDR white) after the 2.0x mapping.
        var offMean: Double, onMean: Double, offMax: Double, onMax: Double
        /// Pixels above 1.5x SDR white on the 2.0x display.
        var offBrightShare: Double, onBrightShare: Double
    }

    static func write(
        input: URL, output: URL, seconds: Double, options baseOptions: PlayerOptions, displayHeadroom: Float = 2.0,
        compareTransfer: HDRSDRTransferInterpretation? = nil,
        comparePreset: String? = nil,
        chromaExpansion: (off: Float?, on: Float?) = (nil, nil),
        dequantize: (off: Float?, on: Float?) = (nil, nil),
        statisticsGrid: (off: Int?, on: Int?) = (nil, nil),
        crop: (x: Int, y: Int, width: Int, height: Int)? = nil,
        colour: Colour = .srgb
    ) async throws -> Summary {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw NSError(domain: "HDRSample", code: 2, userInfo: [NSLocalizedDescriptionKey: "Metal device unavailable"])
        }
        var offOptions = baseOptions, onOptions = baseOptions
        if let comparePreset {
            onOptions.preset = comparePreset
        } else if let compareTransfer {
            onOptions.sdrTransferInterpretation = compareTransfer
        } else if dequantize == (nil, nil), statisticsGrid == (nil, nil) {
            offOptions.areaHighlights = .off
            onOptions.areaHighlights = .on
        }
        // With --off/--on-dequantize or --off/--on-grid the panels differ only by those values.
        var offConfiguration = try offOptions.baseConfiguration()
        var onConfiguration = try onOptions.baseConfiguration()
        if let value = chromaExpansion.off { offConfiguration.chromaExpansion = value }
        if let value = chromaExpansion.on { onConfiguration.chromaExpansion = value }
        if let value = dequantize.off { offConfiguration.sdrDequantizeStrength = value }
        if let value = dequantize.on { onConfiguration.sdrDequantizeStrength = value }
        if let value = statisticsGrid.off { offConfiguration.sceneStatisticsGridWidth = value }
        if let value = statisticsGrid.on { onConfiguration.sceneStatisticsGridWidth = value }
        offConfiguration = try offConfiguration.validated()
        onConfiguration = try onConfiguration.validated()

        // VP9/AV1 inputs are converted once to HEVC, as the player does (cache: .build/converted).
        var input = input
        if let converter = PlayableInputConverter(cacheDirectory: PlayableInputConverter.defaultCacheDirectory()),
           let converted = try await converter.prepare(input).url {
            input = converted
            // A re-encoded copy has the re-encoder's block grid: no deblock there, as in the player.
            if PlayableInputConverter.isReencodedCopy(converted) {
                offConfiguration.sdrDeblockStrength = 0
                onConfiguration.sdrDeblockStrength = 0
            }
        }
        let asset = AVURLAsset(url: input)
        guard let track = try await UndecodableVideoAdvice.videoTrack(of: asset, url: input) else {
            throw NSError(domain: "HDRSample", code: 3, userInfo: [NSLocalizedDescriptionKey: "No video track found"])
        }
        if let advice = try await UndecodableVideoAdvice.check(track: track, url: input) {
            throw NSError(domain: "HDRSample", code: 7, userInfo: [NSLocalizedDescriptionKey: advice])
        }
        let precision = await HDRDecodePrecisionResolver.resolve(asset: asset, requested: .automatic)
        return try render(asset: asset, track: track, precision: precision.resolved, output: output, seconds: seconds,
                          offConfiguration: offConfiguration, onConfiguration: onConfiguration,
                          displayHeadroom: displayHeadroom, crop: crop, colour: colour, device: device, queue: queue)
    }

    /// The synchronous part: decode up to the frame, convert it both ways, compose and write.
    private static func render(
        asset: AVURLAsset, track: AVAssetTrack, precision: HDRResolvedDecodePrecision, output: URL, seconds: Double,
        offConfiguration: HDRConfiguration, onConfiguration: HDRConfiguration, displayHeadroom: Float,
        crop: (x: Int, y: Int, width: Int, height: Int)?, colour: Colour, device: MTLDevice, queue: MTLCommandQueue
    ) throws -> Summary {
        let reader = try AVAssetReader(asset: asset)
        // Half a second of lead-in lets the scene statistics settle as in playback.
        let start = max(seconds - 0.5, 0)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: .positiveInfinity)
        let settings = HDRVideoOutputConfiguration.pixelBufferAttributes(forResolvedPrecision: precision)
            .reduce(into: [String: Any]()) { $0[$1.key] = $1.value }
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        trackOutput.alwaysCopiesSampleData = false
        reader.add(trackOutput)
        guard reader.startReading() else {
            throw reader.error ?? NSError(domain: "HDRSample", code: 5, userInfo: [NSLocalizedDescriptionKey: "AVAssetReader failed to start"])
        }

        let offProcessor = try HDRProcessor(device: device, configuration: offConfiguration)
        let onProcessor = try HDRProcessor(device: device, configuration: onConfiguration)
        var last: (off: [Float], on: [Float], width: Int, height: Int, seconds: Double)?
        while let sample = trackOutput.copyNextSampleBuffer() {
            guard let pixelBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
            var textures: [MTLTexture] = []
            for processor in [offProcessor, onProcessor] {
                guard let command = queue.makeCommandBuffer() else { throw HDRProcessorError.commandBufferCreationFailed }
                let frame = try processor.process(pixelBuffer: pixelBuffer, timestamp: timestamp, commandBuffer: command)
                command.commit()
                command.waitUntilCompleted()
                guard command.status == .completed else {
                    throw command.error ?? NSError(domain: "HDRSample", code: 6, userInfo: [NSLocalizedDescriptionKey: "Metal processing failed"])
                }
                textures.append(frame.texture)
            }
            if timestamp.seconds >= seconds - 1e-3 || last == nil {
                last = (try read(textures[0], device: device, queue: queue), try read(textures[1], device: device, queue: queue),
                        textures[0].width, textures[0].height, timestamp.seconds)
            }
            if timestamp.seconds >= seconds - 1e-3 { break }
        }
        reader.cancelReading()
        guard let frame = last else {
            throw NSError(domain: "HDRSample", code: 11, userInfo: [NSLocalizedDescriptionKey: "No frame decoded at \(seconds)s"])
        }

        // Panels are reduced to at most 960 px wide by point sampling; a crop
        // (source pixels, clamped to the frame) is shown at full resolution.
        let region: (x: Int, y: Int, width: Int, height: Int) = crop.map { c in
            let x = min(max(c.x, 0), frame.width - 1), y = min(max(c.y, 0), frame.height - 1)
            return (x, y, min(c.width, frame.width - x), min(c.height, frame.height - y))
        } ?? (0, 0, frame.width, frame.height)
        let step = crop != nil ? 1 : max(1, Int((Double(frame.width) / 960).rounded(.up)))
        let panelWidth = region.width / step, panelHeight = region.height / step
        let gap = 4
        let sheetWidth = panelWidth * 3 + gap * 2
        // sRGB: 8-bit RGBX; Display P3: 16-bit RGB.
        var bytes = [UInt8](repeating: 0, count: colour == .srgb ? sheetWidth * panelHeight * 4 : 0)
        var words = [UInt16](repeating: 0, count: colour == .p3 ? sheetWidth * panelHeight * 3 : 0)
        let toOutput = colour == .p3 ? HDRColorMath.bt2020ToDisplayP3 : simd_inverse(HDRColorMath.bt709ToBT2020)
        // Video frames are BT.709-tagged; each panel maps from its own real peak.
        func ceiling(_ configuration: HDRConfiguration) -> Float {
            configuration.effectivePresentationPeak(for: HDRTransferFunction.bt709.interpreted(by: configuration.sdrTransferInterpretation))
        }
        let offMastering = ceiling(offConfiguration), onMastering = ceiling(onConfiguration)
        var summary = Summary(frameSeconds: frame.seconds, width: frame.width, height: frame.height, changedShare: 0,
                              offMean: 0, onMean: 0, offMax: 0, onMax: 0, offBrightShare: 0, onBrightShare: 0)

        func display(_ pixels: [Float], _ index: Int, _ mastering: Float) -> (rgb: SIMD3<Float>, luminance: Float, sourceLuminance: Float) {
            let rgb = SIMD3(pixels[index], pixels[index + 1], pixels[index + 2])
            let source = max(simd_dot(rgb, HDRColorMath.bt2020Luminance), 0)
            let mapped = EDRDisplayMapper.mapLuminance(source, masteringHeadroom: mastering, displayHeadroom: displayHeadroom)
            var out = source > 0 ? rgb * (mapped / source) : .zero
            // The shader's chroma compression toward neutral at the display ceiling.
            let chroma = out - SIMD3(repeating: mapped)
            let positive = max(chroma.x, max(chroma.y, chroma.z))
            if positive > 0, mapped + positive > displayHeadroom {
                out = SIMD3(repeating: mapped) + chroma * min(max((displayHeadroom - mapped) / positive, 0), 1)
            }
            return (simd_clamp(out, .zero, SIMD3(repeating: displayHeadroom)), mapped, source)
        }
        func transfer(_ linear: Float) -> Float {
            let v = min(max(linear, 0), 1)
            return v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055
        }
        func put(_ x: Int, _ y: Int, _ rgb: SIMD3<Float>) {
            switch colour {
            case .srgb:
                let i = (y * sheetWidth + x) * 4
                for c in 0..<3 { bytes[i + c] = UInt8((transfer(rgb[c]) * 255).rounded()) }
                bytes[i + 3] = 255
            case .p3:
                let i = (y * sheetWidth + x) * 3
                for c in 0..<3 { words[i + c] = UInt16((transfer(rgb[c]) * 65535).rounded()) }
            }
        }

        var count = 0.0
        for py in 0..<panelHeight {
            for px in 0..<panelWidth {
                let index = ((region.y + py * step) * frame.width + region.x + px * step) * 4
                let off = display(frame.off, index, offMastering), on = display(frame.on, index, onMastering)
                put(px, py, simd_max(toOutput * off.rgb, .zero) / displayHeadroom)
                put(panelWidth + gap + px, py, simd_max(toOutput * on.rgb, .zero) / displayHeadroom)
                let reduction = off.sourceLuminance > 1e-4 ? max(1 - on.sourceLuminance / off.sourceLuminance, 0) : 0
                put(2 * (panelWidth + gap) + px, py, SIMD3(repeating: reduction))
                count += 1
                if reduction > 0.02 { summary.changedShare += 1 }
                summary.offMean += Double(off.luminance); summary.onMean += Double(on.luminance)
                summary.offMax = max(summary.offMax, Double(off.luminance)); summary.onMax = max(summary.onMax, Double(on.luminance))
                if off.luminance > 1.5 { summary.offBrightShare += 1 }
                if on.luminance > 1.5 { summary.onBrightShare += 1 }
            }
        }
        summary.changedShare /= count; summary.offMean /= count; summary.onMean /= count
        summary.offBrightShare /= count; summary.onBrightShare /= count

        let data = colour == .p3 ? words.withUnsafeBytes { Data($0) } : Data(bytes)
        let bits = colour == .p3 ? 16 : 8, channels = colour == .p3 ? 3 : 4
        let space = CGColorSpace(name: colour == .p3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
        let bitmapInfo = colour == .p3
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: sheetWidth, height: panelHeight, bitsPerComponent: bits,
                                  bitsPerPixel: bits * channels, bytesPerRow: sheetWidth * channels * bits / 8,
                                  space: space, bitmapInfo: bitmapInfo,
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "HDRSample", code: 12, userInfo: [NSLocalizedDescriptionKey: "Cannot create \(output.path)"])
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "HDRSample", code: 13, userInfo: [NSLocalizedDescriptionKey: "Cannot write \(output.path)"])
        }
        return summary
    }

    private static func read(_ texture: MTLTexture, device: MTLDevice, queue: MTLCommandQueue) throws -> [Float] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: texture.width, height: texture.height, mipmapped: false
        )
        descriptor.storageMode = .shared
        guard let shared = device.makeTexture(descriptor: descriptor), let command = queue.makeCommandBuffer(),
              let blit = command.makeBlitCommandEncoder() else { throw HDRProcessorError.commandBufferCreationFailed }
        blit.copy(from: texture, to: shared)
        blit.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        var halves = [Float16](repeating: 0, count: texture.width * texture.height * 4)
        shared.getBytes(&halves, bytesPerRow: texture.width * 8,
                        from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        return halves.map(Float.init)
    }
}
