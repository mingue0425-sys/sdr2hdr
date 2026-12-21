import CoreVideo
import Metal
import simd
import XCTest
@testable import HDRCore

/// youtube-hlg-lut-v2 on the GPU: the three forms in the trim's slot and the colour step after the curve
/// (`transformSignalRGB`), against the CPU twin (`HDRReference.process`) fed the same quantized signal.
final class YouTubeTrimLUTV2GPUTests: XCTestCase {
    private static let v2Tables: [HDRYouTubeTrimTable] = [.lutV2Chroma709, .lutV2ScaleICtCp, .lutV2Offsets]
    private static let white = Double(HDRColorMath.youtubeColourStepWhiteNits)

    private func configuration(_ table: HDRYouTubeTrimTable, tone: Float = 0.95, chroma: Float = 1) -> HDRConfiguration {
        var value = HDRConfiguration.calibratedV9YouTube
        value.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        value.youtubeTrimTable = table
        value.youtubeToneTrim = tone
        value.youtubeChromaTrim = chroma
        return value
    }

    private func rgb(_ value: SIMD4<Float>) -> SIMD3<Float> { SIMD3(value.x, value.y, value.z) }

    /// The tolerance of `YouTubeTrimLUTTests.testGPUMatchesTheCPUReference`.
    private func tolerance(_ cpu: Float) -> Float { max(abs(cpu) * 0.01, 2e-3) }

    /// The nearest 8-bit code to a knot coordinate x / 16.
    private static func byte(_ x: Float) -> UInt8 { UInt8((x / 16 * 255).rounded()) }

    /// (r, g, b) in knot units: knots k / 16, mid-cells (k + 0.5) / 16, then the brightest code.
    private static let knotPoints: [SIMD3<Float>] = [
        SIMD3(4, 9, 12), SIMD3(12, 3, 7), SIMD3(16, 8, 0), SIMD3(2, 14, 10), SIMD3(10, 2, 7), SIMD3(13, 13, 4),
        SIMD3(1, 5, 15), SIMD3(16, 0, 0), SIMD3(0, 16, 0), SIMD3(0, 0, 16), SIMD3(8, 8, 8), SIMD3(15, 6, 11)
    ]
    private static let midPoints: [SIMD3<Float>] = [
        SIMD3(4.5, 9.5, 12.5), SIMD3(12.5, 3.5, 7.5), SIMD3(10.5, 2.5, 7.5), SIMD3(1.5, 13.5, 6.5),
        SIMD3(14.5, 10.5, 0.5), SIMD3(6.5, 6.5, 15.5), SIMD3(15.5, 15.5, 15.5), SIMD3(15.5, 0.5, 0.5)
    ]
    private static let bgraCodes: [(UInt8, UInt8, UInt8)] =
        (knotPoints + midPoints).map { (byte($0.z), byte($0.y), byte($0.x)) } + [(255, 255, 255)]

    func testGPUMatchesTheCPUReferenceForEachV2Form() throws {
        // The shader's offset blend is the record's (HDRColorMath.youtubeTrimLUTV2OffsetsTetrahedral).
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let shader = try String(contentsOf: root.appendingPathComponent("Sources/HDRCore/Shaders/SDRToHDR.metal"), encoding: .utf8)
        XCTAssertTrue(shader.contains(
            "constant bool kYouTubeTrimLUTV2OffsetsTetrahedral = \(HDRColorMath.youtubeTrimLUTV2OffsetsTetrahedral);"))
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        for table in Self.v2Tables {
            let config = configuration(table)
            var worst: Float = 0, worstRatio: Float = 0, worstAt = ""
            var moved = 0
            for bgr in Self.bgraCodes {
                let processor = try HDRProcessor(device: device, configuration: config)
                let signal = SIMD3<Float>(Float(bgr.2), Float(bgr.1), Float(bgr.0)) / 255
                let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: bgr), device: device)
                let cpu = HDRReference.process(signalRGB: signal, configuration: config)
                // Where the form's own colour (rival (i)'s chroma, or the colour step) moves a channel well past
                // the tolerance, so the parity below sees it.
                let without = HDRReference.process(signalRGB: signal, configuration: configuration(table, chroma: 0))
                if (0..<3).contains(where: { abs(cpu[$0] - without[$0]) > 2 * tolerance(cpu[$0]) }) { moved += 1 }
                for channel in 0..<3 {
                    let difference = abs(gpu[channel] - cpu[channel])
                    if difference / tolerance(cpu[channel]) > worstRatio {
                        worstRatio = difference / tolerance(cpu[channel])
                        worst = difference
                        worstAt = "bgr=\(bgr) channel \(channel) cpu \(cpu[channel])"
                    }
                    XCTAssertEqual(gpu[channel], cpu[channel], accuracy: tolerance(cpu[channel]),
                                   "\(table) bgr=\(bgr) channel \(channel)")
                }
            }
            XCTAssertGreaterThanOrEqual(moved, 3, "\(table): the form changes some of these colours")
            print("v2-gpu-parity BGRA \(table.studyName): worst |gpu-cpu| \(worst) (\(worstRatio) of tolerance) at \(worstAt); moved \(moved)")
        }
    }

    /// calibrated-v10-youtube (`.lutV2Offsets` at strength 1) where the CPU's Display P3 limit moves a channel by
    /// more than twice the tolerance: found by a short CPU search over saturated 8-bit codes, keeping the codes whose
    /// output is the colour step's own (the stages after it leave them alone), so the limit's move reaches the output.
    func testGPUMatchesTheCPUWhereTheDisplayP3LimitActs() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var config = HDRConfiguration.calibratedV10YouTube
        config.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        XCTAssertEqual(config.youtubeTrimTable, .lutV2Offsets)
        XCTAssertEqual(config.youtubeChromaTrim, 1)
        // Strength 0: the step is the limit alone, a no-op on the curve's in-gamut colours; its output is the
        // step's input when nothing after the step acts.
        var unstepped = config
        unstepped.youtubeChromaTrim = 0
        var limited: [(bgr: (UInt8, UInt8, UInt8), move: Float, channel: Int)] = []
        let levels: [UInt8] = [0, 40, 90, 140, 200, 255]
        for r in levels { for g in levels { for b in levels {
            let signal = SIMD3<Float>(Float(r), Float(g), Float(b)) / 255
            let cpu = HDRReference.process(signalRGB: signal, configuration: config)
            let input = rgb(HDRReference.process(signalRGB: signal, configuration: unstepped))
            let stepped = HDRColorMath.youtubeColourStep(input, signal: signal, table: .lutV2Offsets, strength: 1)
            guard (0..<3).allSatisfy({ abs(stepped[$0] - cpu[$0]) <= 1e-4 * max(abs(cpu[$0]), 1) }) else { continue }
            let before = HDRColorMath.youtubeColourStepBeforeLimit(input, signal: signal, table: .lutV2Offsets, strength: 1)
            let moves = (0..<3).map { abs(Float(before[$0]) - stepped[$0]) / tolerance(cpu[$0]) }
            let channel = (0..<3).max { moves[$0] < moves[$1] }!
            if moves[channel] > 2 { limited.append(((b, g, r), moves[channel], channel)) }
        } } }
        XCTAssertFalse(limited.isEmpty, "precondition: some code has the Display P3 limit move a channel past 2x the tolerance")
        let checked = limited.sorted { $0.move > $1.move }.prefix(6)
        for item in checked {
            let processor = try HDRProcessor(device: device, configuration: config)
            let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: item.bgr), device: device)
            let signal = SIMD3<Float>(Float(item.bgr.2), Float(item.bgr.1), Float(item.bgr.0)) / 255
            let cpu = HDRReference.process(signalRGB: signal, configuration: config)
            for channel in 0..<3 {
                XCTAssertEqual(gpu[channel], cpu[channel], accuracy: tolerance(cpu[channel]),
                               "bgr=\(item.bgr) channel \(channel) (the limit moves channel \(item.channel) by \(item.move)x the tolerance)")
            }
        }
        print("v2-gpu-p3-limit: \(limited.count) of \(levels.count * levels.count * levels.count) codes moved > 2x tolerance; "
              + "checked \(checked.map { "bgr=\($0.bgr) \($0.move)x" }.joined(separator: ", "))")
    }

    func testNV12AndP010MatchTheCPUReferenceForEachV2Form() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        // The shader's video-range BT.709 matrix (`ycbcrToRGB`), on the same codes.
        func signal(y: Float, cb: Float, cr: Float) -> SIMD3<Float> {
            SIMD3(y + 1.5748 * cr, y - 0.187324 * cb - 0.468124 * cr, y + 1.8556 * cb)
        }
        var cases: [(String, CVPixelBuffer, SIMD3<Float>)] = []
        for tenBit in [false, true] {
            for code: (y: UInt8, cb: UInt8, cr: UInt8) in [(120, 128, 128), (90, 110, 160), (180, 140, 110), (40, 150, 120),
                                                           (150, 90, 170), (110, 170, 100), (200, 120, 140)] {
                let y = (Float(code.y) - 16) / 219, cb = (Float(code.cb) - 128) / 224, cr = (Float(code.cr) - 128) / 224
                cases.append(("\(tenBit ? "P010" : "NV12") \(code)",
                              try TrimTestSupport.makeYUV(size: 16, tenBit: tenBit, code: code), signal(y: y, cb: cb, cr: cr)))
            }
        }
        // 1 - 1/1024 in every channel: full-range P010 luma 1022 (1022/1023), neutral chroma, in the top cell.
        cases.append(("P010 full 1022", try Self.makeFullRangeP010(width: 16, height: 16, luma: { _ in 1022 }),
                      SIMD3<Float>(repeating: 1022.0 / 1023.0)))
        for table in Self.v2Tables {
            let config = configuration(table)
            var worst: [String: (Float, Float, String)] = [:]
            for (name, buffer, signal) in cases {
                let processor = try HDRProcessor(device: device, configuration: config)
                let gpu = try TrimTestSupport.firstPixel(processor, buffer, device: device)
                let cpu = HDRReference.process(signalRGB: signal, configuration: config)
                let path = String(name.prefix(4))
                for channel in 0..<3 {
                    let difference = abs(gpu[channel] - cpu[channel])
                    if difference / tolerance(cpu[channel]) > (worst[path]?.1 ?? -1) {
                        worst[path] = (difference, difference / tolerance(cpu[channel]), "\(name) channel \(channel)")
                    }
                    XCTAssertEqual(gpu[channel], cpu[channel], accuracy: tolerance(cpu[channel]),
                                   "\(table) \(name) channel \(channel)")
                }
            }
            for (path, value) in worst.sorted(by: { $0.key < $1.key }) {
                print("v2-gpu-parity \(path) \(table.studyName): worst |gpu-cpu| \(value.0) (\(value.1) of tolerance) at \(value.2)")
            }
        }
    }

    /// The CPU reference ramp (Double colour step) stays < 0.01 dE ITP: `YouTubeTrimLUTV2Tests.testGreyRampAddsNoColour`.
    /// On the GPU every output channel of every grey code is within one RGBA16Float ULP (at the CPU channel's
    /// magnitude) plus 1e-6 relative of the CPU's: the output's half-float rounding of a ~2e-6 channel spread that
    /// exists before the step can split a grey by one ULP, which alone reads as up to ~0.08 dE ITP. The GPU's raw
    /// dE ITP maximum is printed, not asserted.
    func testGPUGreyRampAddsNoColour() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        // The 1024-step ramp code / 1023, one code per pixel of a full-range P010 frame.
        let buffer = try Self.makeFullRangeP010(width: 32, height: 32, luma: { UInt16($0) })
        for table in Self.v2Tables {
            let processor = try HDRProcessor(device: device, configuration: configuration(table))
            let command = try processor.makeCommandBuffer()
            let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status, .completed)
            let pixels = try readRGBA16FloatPixels(from: frame.texture, device: device).map(Float.init)
            XCTAssertEqual(pixels.count, 1024 * 4)
            var worst: Double = 0, worstCode = 0
            var worstULP: Float = 0, worstULPAt = ""
            for code in 0..<1024 {
                let out = SIMD3<Double>(Double(pixels[code * 4]), Double(pixels[code * 4 + 1]), Double(pixels[code * 4 + 2]))
                let itp = HDRColorMath.ictcp(bt2020Nits: out * Self.white)
                let colour = 720 * hypot(itp.y / 2, itp.z)
                if colour > worst { worst = colour; worstCode = code }
                let cpu = HDRReference.process(signalRGB: SIMD3(repeating: Float(code) / 1023), configuration: configuration(table))
                for channel in 0..<3 {
                    let ulp = Float(Float16(cpu[channel]).ulp)
                    let difference = abs(pixels[code * 4 + channel] - cpu[channel])
                    if difference / ulp > worstULP { worstULP = difference / ulp; worstULPAt = "code \(code) channel \(channel)" }
                    XCTAssertLessThanOrEqual(difference, ulp + 1e-6 * abs(cpu[channel]),
                                             "\(table) grey code \(code) channel \(channel): GPU \(pixels[code * 4 + channel]), CPU \(cpu[channel])")
                }
            }
            print("v2-gpu-grey-ramp \(table.studyName): raw max \(worst) dE ITP at code \(worstCode) (GPU "
                  + "\(pixels[worstCode * 4]), \(pixels[worstCode * 4 + 1]), \(pixels[worstCode * 4 + 2])); "
                  + "worst |gpu-cpu| \(worstULP) half ULP at \(worstULPAt)")
        }
    }

    /// A full-range P010 frame: luma 10-bit code per pixel (row-major), neutral chroma (512).
    static func makeFullRangeP010(width: Int, height: Int, luma: (Int) -> UInt16) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
                                           attributes, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        XCTAssertEqual(CVPixelBufferLockBaseAddress(buffer, []), kCVReturnSuccess)
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let samples = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                    .assumingMemoryBound(to: UInt16.self)
                for x in 0..<samples {
                    row[x] = (plane == 0 ? luma(y * width + x) : 512) << 6
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        TrimTestSupport.tagBT709(buffer, matrix: true)
        return buffer
    }
}
