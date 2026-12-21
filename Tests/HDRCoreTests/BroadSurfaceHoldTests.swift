import CoreVideo
import Foundation
import Metal
import simd
import XCTest
@testable import HDRCore

/// HDRWindow's engine settings: the midtone scale (`sdrMidtoneAnchor`) and
/// broad bright surfaces held at their SDR luminance (`broadSurfaceSDR`).
/// Spec: docs/superpowers/specs/2026-11-14-hdr-window-overlay-design.md.
final class BroadSurfaceHoldTests: XCTestCase {
    // MARK: - Fixtures (copied from AreaAwareHighlightTests)

    private static let frameWidth = 480, frameHeight = 270
    private static func frameCode(_ x: Int, _ y: Int) -> UInt8 {
        if (200..<335).contains(x) && (67..<202).contains(y) { return 255 }
        if (40..<43).contains(x) && (40..<43).contains(y) { return 255 }
        if (60..<72).contains(x) && (150..<162).contains(y) { return 255 }
        if (400..<424).contains(x) && (30..<54).contains(y) { return 255 }
        return 118
    }

    private func attach709(_ buffer: CVPixelBuffer) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    private func makePixelBuffer(_ width: Int, _ height: Int, _ format: OSType) throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let attributes = [kCVPixelBufferMetalCompatibilityKey as String: true,
                          kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attributes, &result), kCVReturnSuccess)
        let buffer = try XCTUnwrap(result)
        attach709(buffer)
        return buffer
    }

    private func makeGreyBGRA(width: Int, height: Int, code: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        let buffer = try makePixelBuffer(width, height, kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let v = code(x, y)
                row[4 * x] = v; row[4 * x + 1] = v; row[4 * x + 2] = v; row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func makeUniformYUV(size: Int, tenBit: Bool, white: Bool) throws -> CVPixelBuffer {
        let format = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let buffer = try makePixelBuffer(size, size, format)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let samplesPerRow = CVPixelBufferGetWidthOfPlane(buffer, plane) * (plane == 0 ? 1 : 2)
            let code8: UInt8 = plane == 1 ? 128 : (white ? 235 : 110)
            for y in 0..<rows {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                if tenBit {
                    let pointer = row.assumingMemoryBound(to: UInt16.self)
                    for x in 0..<samplesPerRow { pointer[x] = UInt16(code8) << 8 }
                } else {
                    let pointer = row.assumingMemoryBound(to: UInt8.self)
                    for x in 0..<samplesPerRow { pointer[x] = code8 }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func renderHalf(_ configuration: HDRConfiguration, _ buffer: CVPixelBuffer, device: MTLDevice) throws -> [Float16] {
        let processor = try HDRProcessor(device: device, configuration: configuration)
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        return try readRGBA16FloatPixels(from: frame.texture, device: device)
    }

    // MARK: - Cases and scenes

    private static let cases: [(String, HDRSDRTransferInterpretation)] = [
        ("calibrated-v5", .bt709InverseOETFSceneLinear),
        ("calibrated-v6-youtube", .youtubeHLGDerivedInverseLuminanceGain),
        ("calibrated-v7-youtube", .youtubeHLGDerivedInverseLuminanceGain)
    ]

    private func resolved(_ preset: String, _ decode: HDRSDRTransferInterpretation, hold: Float, anchor: Bool) throws -> HDRConfiguration {
        var c = try XCTUnwrap(HDRPresetResolver.configuration(for: preset, decode: decode))
        c.outputMode = .edr
        c.sdrTransferInterpretation = decode
        c.broadSurfaceSDR = hold
        c.sdrMidtoneAnchor = anchor
        return c
    }

    private func sdr(_ code: Int) -> Float { HDRColorMath.inverseTransfer(Float(code) / 255, function: .sRGB) }

    private func lum(_ code: Int, _ c: HDRConfiguration, mask: Float, _ statistics: HDRSceneStatistics) -> Float {
        let out = HDRReference.process(signalRGB: SIMD3(repeating: Float(code) / 255), configuration: c, transferFunction: .bt709,
                                       temporalAdaptation: 1, sceneStatistics: statistics, broadSurface: mask)
        return simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
    }

    /// Runs `body` for every case and scene with the configuration at `hold`/`anchor`.
    private func forEachCase(hold: Float, anchor: Bool, scenes: [TestHoldScene] = TestHoldScene.allCases,
                             _ body: (String, HDRConfiguration, HDRSceneStatistics) throws -> Void) throws {
        for (preset, decode) in Self.cases {
            let c = try resolved(preset, decode, hold: hold, anchor: anchor)
            for scene in scenes {
                try body("\(preset) \(scene)", c, testHoldSceneStatistics(scene, configuration: c))
            }
        }
    }

    // MARK: - Settings

    func testPresetsLeaveItOffAndRangeIsChecked() {
        for name in HDRPresetResolver.supportedPresetNames {
            XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.broadSurfaceSDR, 0, name)
            XCTAssertEqual(HDRPresetResolver.configuration(for: name)?.sdrMidtoneAnchor, false, name)
        }
        var c = HDRConfiguration.calibratedV5
        c.broadSurfaceSDR = 1.01; XCTAssertThrowsError(try c.validated())
        c.broadSurfaceSDR = -0.01; XCTAssertThrowsError(try c.validated())
        c.broadSurfaceSDR = .nan; XCTAssertThrowsError(try c.validated())
        c.broadSurfaceSDR = 1; XCTAssertNoThrow(try c.validated())
    }

    // MARK: - Midtone scale (CPU)

    func testAnchorOffChangesNothing() throws {
        for (preset, decode) in Self.cases {
            let c = try resolved(preset, decode, hold: 0, anchor: false)
            XCTAssertEqual(HDRReference.sdrMidtoneScale(configuration: c, transferFunction: .bt709, temporalAdaptation: 1,
                                                       sceneStatistics: .neutral), 1)
            for code in stride(from: 0, through: 255, by: 5) {
                let s = SIMD3<Float>(repeating: Float(code) / 255)
                XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: c, sceneStatistics: .neutral),
                               HDRReference.process(signalRGB: s, configuration: c, sceneStatistics: .neutral, broadSurface: 0),
                               "\(preset) \(code)")
            }
        }
    }

    func testAnchorPutsMidGreyAtSDR() throws {
        try forEachCase(hold: 0, anchor: true) { name, c, statistics in
            let g = HDRReference.sdrMidtoneScale(configuration: c, transferFunction: .bt709, temporalAdaptation: 1,
                                                 sceneStatistics: statistics)
            XCTAssertLessThanOrEqual(g, 1, name)
            XCTAssertGreaterThan(g, 0.3, name)
            XCTAssertEqual(lum(128, c, mask: 0, statistics), sdr(128), accuracy: sdr(128) * 0.02, name)
            // Highlights still expand.
            XCTAssertGreaterThan(lum(255, c, mask: 0, statistics), 2, name)
        }
    }

    /// Skin protection works on the scaled, on-screen value: a skin
    /// highlight comes out at rolled(g E), not g rolled(E).
    func testAnchorKeepsSkinCeilingOnScreen() throws {
        let skin = SIMD3<Float>(0.98, 0.80, 0.68)
        XCTAssertGreaterThanOrEqual(HDRReference.skinHighlightWeight(skin), 0.5, "fixture: full skin weight")
        for (preset, decode) in Self.cases {
            var unprotected = try resolved(preset, decode, hold: 0, anchor: true)
            var protected = unprotected
            unprotected.skinHighlightProtection = 0
            protected.skinHighlightProtection = 1
            let ceiling = HDRConfiguration.skinHighlightCeiling(for: HDRTransferFunction.bt709.interpreted(by: decode))
            func y(_ c: HDRConfiguration) -> Float {
                let out = HDRReference.process(signalRGB: skin, configuration: c, sceneStatistics: .neutral)
                return simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
            }
            let onScreen = y(unprotected)
            XCTAssertGreaterThan(onScreen, ceiling, "\(preset): fixture must exceed the ceiling")
            XCTAssertEqual(y(protected), HDRReference.skinRolledLuminance(onScreen, ceiling: ceiling),
                           accuracy: onScreen * 0.02, preset)
        }
    }

    // MARK: - Hold (CPU)

    func testZeroHoldOrZeroMaskChangesNothing() throws {
        for anchor in [false, true] {
            for (preset, decode) in Self.cases {
                let off = try resolved(preset, decode, hold: 0, anchor: anchor)
                let on = try resolved(preset, decode, hold: 1, anchor: anchor)
                for code in stride(from: 0, through: 255, by: 5) {
                    let s = SIMD3<Float>(repeating: Float(code) / 255)
                    let base = HDRReference.process(signalRGB: s, configuration: off, sceneStatistics: .neutral)
                    XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: off, sceneStatistics: .neutral, broadSurface: 1), base,
                                   "\(preset) anchor \(anchor) code \(code) hold 0")
                    XCTAssertEqual(HDRReference.process(signalRGB: s, configuration: on, sceneStatistics: .neutral, broadSurface: 0), base,
                                   "\(preset) anchor \(anchor) code \(code) mask 0")
                }
            }
        }
    }

    func testBroadWhiteAndGreyComeOutAtSDR() throws {
        try forEachCase(hold: 1, anchor: true) { name, c, statistics in
            let white = lum(255, c, mask: 1, statistics), grey = lum(242, c, mask: 1, statistics)
            XCTAssertEqual(white, 1, accuracy: 0.02, name)
            XCTAssertEqual(grey, sdr(242), accuracy: sdr(242) * 0.02, name)
            XCTAssertLessThan(grey, white, name)
        }
    }

    /// Inside a fully broad surface a dark pixel comes out at the lower of
    /// its unheld value and its SDR luminance: never brighter than SDR, never
    /// below it. (Under v5 with the midtone scale, near-black sits above SDR.)
    func testDarkPixelsInsideASurfaceComeOutAtMostAtSDR() throws {
        try forEachCase(hold: 1, anchor: true) { name, c, statistics in
            for code in [0, 20, 30] {
                let unheld = lum(code, c, mask: 0, statistics)
                XCTAssertEqual(lum(code, c, mask: 1, statistics), min(unheld, sdr(code)), accuracy: 1e-5, "\(name) code \(code)")
            }
        }
    }

    func testNeverBelowSDRAndMonotonicForFixedMask() throws {
        try forEachCase(hold: 1, anchor: true) { name, c, statistics in
            for mask: Float in [0.3, 0.5, 1] {
                var previous: Float = -1
                for code in 0...255 {
                    let y = lum(code, c, mask: mask, statistics)
                    XCTAssertGreaterThanOrEqual(y + 1e-5, previous, "\(name) mask \(mask) code \(code)")
                    XCTAssertGreaterThanOrEqual(y + 1e-5, min(lum(code, c, mask: 0, statistics), sdr(code)),
                                                "\(name) mask \(mask) code \(code)")
                    previous = y
                }
            }
        }
    }

    /// A uniform broad surface's output never decreases as its code rises
    /// (spec step 0.4: the brightness window 0.15/0.60 keeps the order).
    func testUniformSurfacesKeepOrder() throws {
        try forEachCase(hold: 1, anchor: true) { name, c, statistics in
            var previous: Float = -1
            for code in Array(stride(from: 0, through: 255, by: 5)) + [255] {
                let plane = [Float](repeating: sdr(code), count: 64 * 64)
                let mask = HDRReference.broadSurfaceMask(displayLuminance: plane, width: 64, height: 64)
                let size = HDRReference.highlightAreaMaskSize(width: 64, height: 64)
                let m = HDRReference.sampleHighlightAreaMask(mask, maskWidth: size.width, maskHeight: size.height,
                                                             x: 32, y: 32, width: 64, height: 64)
                XCTAssertEqual(m, HDRReference.broadSurfaceBrightness(sdr(code)), accuracy: 1e-5, "\(name) code \(code)")
                let y = lum(code, c, mask: m, statistics)
                XCTAssertGreaterThanOrEqual(y + 1e-5, previous, "\(name) code \(code)")
                previous = y
            }
        }
    }

    func testCriterion4Frame() throws {
        let width = 2560, height = 1664
        var codeS = [Float](repeating: 0, count: 256)
        for code in 0..<256 { codeS[code] = sdr(code) }
        var plane = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width { plane[y * width + x] = codeS[Int(testCriterion4Code(x: x, y: y, width: width, height: height))] } }
        let mask = HDRReference.broadSurfaceMask(displayLuminance: plane, width: width, height: height)
        let size = HDRReference.highlightAreaMaskSize(width: width, height: height)
        func m(_ x: Int, _ y: Int) -> Float {
            HDRReference.sampleHighlightAreaMask(mask, maskWidth: size.width, maskHeight: size.height, x: x, y: y, width: width, height: height)
        }
        for (preset, decode) in Self.cases {
            let c = try resolved(preset, decode, hold: 1, anchor: true)
            let off = try resolved(preset, decode, hold: 0, anchor: true)
            let statistics = testHoldSceneStatistics(.criterion4, configuration: c)
            XCTAssertEqual(lum(255, c, mask: m(640, 400), statistics), 1, accuracy: 0.02, "\(preset) white page")
            XCTAssertEqual(lum(242, c, mask: m(1920, 350), statistics), sdr(242), accuracy: sdr(242) * 0.02, "\(preset) grey panel")
            XCTAssertGreaterThanOrEqual(lum(255, c, mask: m(2020, 1320), statistics), 1.5, "\(preset) spot")
            XCTAssertEqual(lum(30, c, mask: m(605, 805), statistics),
                           min(lum(30, off, mask: 0, statistics), sdr(30)), accuracy: 1e-5, "\(preset) dark block")
            XCTAssertGreaterThan(lum(255, c, mask: m(1920, 1016), statistics), 1.2, "\(preset) thin bar (size floor)")
        }
    }

    // MARK: - GPU

    /// The case's configuration on the static curve: the processor's scene
    /// statistics then do not matter, so GPU and CPU compare exactly.
    private func staticCopy(_ preset: String, _ decode: HDRSDRTransferInterpretation, hold: Float, anchor: Bool) throws -> HDRConfiguration {
        var c = try resolved(preset, decode, hold: hold, anchor: anchor)
        c.toneCurveRevision = .shadowProtectedV3
        return c
    }

    private func render(_ processor: HDRProcessor, _ buffer: CVPixelBuffer, device: MTLDevice) throws -> [Float] {
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        return try readRGBA16FloatPixels(from: frame.texture, device: device).map(Float.init)
    }

    private func gpuLuminance(_ pixels: [Float], _ width: Int, _ x: Int, _ y: Int) -> Float {
        let i = (y * width + x) * 4
        return simd_dot(SIMD3(pixels[i], pixels[i + 1], pixels[i + 2]), HDRColorMath.bt2020Luminance)
    }

    /// GPU against the CPU reference on a criterion-4 frame: every 7th
    /// white or grey pixel and every 97th pixel.
    private func assertMatchesCPU(_ c: HDRConfiguration, name: String, width: Int = 1280, height: Int = 832,
                                  device: MTLDevice, file: StaticString = #filePath, line: UInt = #line) throws {
        let code = { (x: Int, y: Int) in testCriterion4Code(x: x, y: y, width: width, height: height) }
        let gpu = try render(try HDRProcessor(device: device, configuration: c), try makeGreyBGRA(width: width, height: height, code: code), device: device)
        var sPlane = [Float](repeating: 0, count: width * height)
        var linearPlane = [Float](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width {
            sPlane[y * width + x] = sdr(Int(code(x, y)))
            linearPlane[y * width + x] = testDecodedLuminance(code: code(x, y), configuration: c)
        } }
        let size = HDRReference.highlightAreaMaskSize(width: width, height: height)
        let broad = HDRReference.broadSurfaceMask(displayLuminance: sPlane, width: width, height: height)
        let area = HDRReference.highlightAreaMask(luminance: linearPlane, width: width, height: height, configuration: c)
        var checked = 0
        for y in 0..<height { for x in 0..<width {
            let v = code(x, y)
            guard ((v == 255 || v == 242) && (x + y * width) % 7 == 0) || (x + y * width) % 97 == 0 else { continue }
            let b = HDRReference.sampleHighlightAreaMask(broad, maskWidth: size.width, maskHeight: size.height, x: x, y: y, width: width, height: height)
            let a = HDRReference.sampleHighlightAreaMask(area, maskWidth: size.width, maskHeight: size.height, x: x, y: y, width: width, height: height)
            let cpu = HDRReference.process(signalRGB: SIMD3(repeating: Float(v) / 255), configuration: c,
                                           highlightArea: c.highlightAreaAwareness > 0 ? a : 0, broadSurface: b)
            let i = (y * width + x) * 4
            for channel in 0..<3 where abs(gpu[i + channel] - cpu[channel]) > max(abs(cpu[channel]) * 0.03, 4e-3) {
                XCTFail("\(name) (\(x), \(y)) code \(v) channel \(channel): GPU \(gpu[i + channel]) CPU \(cpu[channel]) broad \(b)", file: file, line: line)
                return
            }
            checked += 1
        } }
        XCTAssertGreaterThan(checked, 10_000, name, file: file, line: line)
    }

    func testGPUHoldMatchesCPUOnCriterion4Frame() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        for (preset, decode) in Self.cases {
            for hold: Float in [1, 0.5] {
                try assertMatchesCPU(try staticCopy(preset, decode, hold: hold, anchor: true), name: "\(preset) hold \(hold)", device: device)
            }
        }
    }

    func testGPUBothMasksTogether() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var c = try staticCopy("calibrated-v5", .bt709InverseOETFSceneLinear, hold: 1, anchor: true)
        c.highlightAreaAwareness = 1
        try assertMatchesCPU(c, name: "v5 area + hold", device: device)
    }

    func testNV12AndP010WhiteAreHeld() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let c = try resolved("calibrated-v5", .bt709InverseOETFSceneLinear, hold: 1, anchor: true)
        for tenBit in [false, true] {
            let out = try render(try HDRProcessor(device: device, configuration: c),
                                 try makeUniformYUV(size: 64, tenBit: tenBit, white: true), device: device)
            for (x, y) in [(32, 32), (0, 0), (63, 63)] {
                XCTAssertEqual(gpuLuminance(out, 64, x, y), 1, accuracy: 0.02, "tenBit \(tenBit) (\(x), \(y))")
            }
        }
    }

    func testResolutionChangeReallocatesBroadMask() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let processor = try HDRProcessor(device: device, configuration: try resolved("calibrated-v5", .bt709InverseOETFSceneLinear, hold: 1, anchor: true))
        for (width, height) in [(64, 64), (128, 96), (64, 64)] {
            let out = try render(processor, try makeGreyBGRA(width: width, height: height) { _, _ in 255 }, device: device)
            XCTAssertEqual(gpuLuminance(out, width, width / 2, height / 2), 1, accuracy: 0.02, "\(width)x\(height)")
            XCTAssertEqual(gpuLuminance(out, width, width - 1, height - 1), 1, accuracy: 0.02, "\(width)x\(height) corner")
        }
    }

    func testGPUAnchorMatchesCPU() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        for (preset, decode) in Self.cases {
            let c = try staticCopy(preset, decode, hold: 0, anchor: true)
            for code in [64, 128, 200, 255] {
                let processor = try HDRProcessor(device: device, configuration: c)
                let out = try render(processor, try makeGreyBGRA(width: 64, height: 64) { _, _ in UInt8(code) }, device: device)
                let cpu = HDRReference.process(signalRGB: SIMD3(repeating: Float(code) / 255), configuration: c)
                for channel in 0..<3 {
                    XCTAssertEqual(out[(32 * 64 + 32) * 4 + channel], cpu[channel], accuracy: max(abs(cpu[channel]) * 0.03, 4e-3),
                                   "\(preset) code \(code)")
                }
                let g = HDRReference.sdrMidtoneScale(configuration: c, transferFunction: .bt709, temporalAdaptation: processor.temporalAdaptation,
                                                     sceneStatistics: nil)
                XCTAssertLessThan(g, 1, preset)
                XCTAssertEqual(processor.lastSDRMidtoneScale, g, accuracy: 1e-4, "\(preset) code \(code)")
            }
        }
    }

    func testGPUMidGreyAtSDROnRealPresets() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let grey = try makeGreyBGRA(width: 64, height: 64) { _, _ in 128 }
        for (preset, decode) in Self.cases {
            let processor = try HDRProcessor(device: device, configuration: try resolved(preset, decode, hold: 0, anchor: true))
            var out: [Float] = []
            for _ in 0..<30 { out = try render(processor, grey, device: device) }
            XCTAssertEqual(gpuLuminance(out, 64, 32, 32), sdr(128), accuracy: sdr(128) * 0.02, preset)
        }
    }

    func testPlainProcessorReportsScaleOne() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let processor = try HDRProcessor(device: device, configuration: .calibratedV5)
        _ = try render(processor, try makeGreyBGRA(width: 16, height: 16) { _, _ in 128 }, device: device)
        XCTAssertEqual(processor.lastSDRMidtoneScale, 1)
    }

    // MARK: - Golden (removed in Task 13 of the plan)

    private static var goldenDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/tmp/broad-surface-golden")
    }

    /// With both new settings off, the engine's output is byte-identical to
    /// the output recorded before the change (`HDR_BROAD_GOLDEN_WRITE=1`
    /// records it).
    func testHoldOffMatchesPreChangeGolden() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var v5 = HDRConfiguration.calibratedV5
        v5.outputMode = .edr
        var v7 = try XCTUnwrap(HDRPresetResolver.configuration(for: "calibrated-v7-youtube", decode: .youtubeHLGDerivedInverseLuminanceGain))
        v7.outputMode = .edr
        v7.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        let frame = try makeGreyBGRA(width: Self.frameWidth, height: Self.frameHeight, code: Self.frameCode)
        let cases: [(String, HDRConfiguration, CVPixelBuffer)] = [
            ("v5-bgra-frame", v5, frame),
            ("v5-nv12-white", v5, try makeUniformYUV(size: 64, tenBit: false, white: true)),
            ("v5-p010-grey", v5, try makeUniformYUV(size: 64, tenBit: true, white: false)),
            ("v7-youtube-bgra-frame", v7, frame)
        ]
        let write = ProcessInfo.processInfo.environment["HDR_BROAD_GOLDEN_WRITE"] == "1"
        if write { try FileManager.default.createDirectory(at: Self.goldenDirectory, withIntermediateDirectories: true) }
        for (name, configuration, buffer) in cases {
            let pixels = try renderHalf(configuration, buffer, device: device)
            let data = pixels.withUnsafeBytes { Data($0) }
            let url = Self.goldenDirectory.appendingPathComponent("\(name).bin")
            if write {
                try data.write(to: url)
            } else {
                let golden = try Data(contentsOf: url)
                XCTAssertEqual(data, golden, name)
            }
        }
    }
}

// MARK: - Scenes (twin: Sources/HDRSample/HoldScenes.swift; keep both in step)

func testCriterion4Code(x: Int, y: Int, width: Int, height: Int) -> UInt8 {
    let u = Double(height) / 1664
    func inRange(_ v: Int, _ lower: Double, _ upper: Double) -> Bool {
        Double(v) >= lower * u && Double(v) < upper * u
    }
    if x < width / 2 {
        if inRange(x, 600, 610) && inRange(y, 800, 810) { return 30 }
        return 255
    }
    if Double(y) < 700 * u { return 242 }
    if inRange(y, 1000, 1033) { return 255 }
    if inRange(x, 2000, 2040) && inRange(y, 1300, 1340) { return 255 }
    return 30
}

enum TestHoldScene: String, CaseIterable {
    case whitePage, criterion4, darkVideo
    static let width = 2560, height = 1664

    func code(x: Int, y: Int) -> UInt8 {
        switch self {
        case .whitePage: return 255
        case .criterion4: return testCriterion4Code(x: x, y: y, width: Self.width, height: Self.height)
        case .darkVideo: return (2000..<2040).contains(x) && (1300..<1340).contains(y) ? 255 : 30
        }
    }
}

func testDecodedLuminance(code: UInt8, configuration: HDRConfiguration) -> Float {
    let s = Float(code) / 255
    let signal = SIMD3<Float>(repeating: s)
    let decode = HDRTransferFunction.bt709.interpreted(by: configuration.sdrTransferInterpretation)
    var linear = SIMD3<Float>(repeating: HDRColorMath.inverseTransfer(s, function: decode))
    if decode == .youtubeHLGInverseLuminanceGain {
        linear = HDRColorMath.youtubeHLGLuminanceGain(linear)
    }
    let trim = configuration.effectiveYouTubeTrim(for: decode)
    linear = HDRColorMath.youtubeTrim(linear, signal: signal, tone: trim.tone, chroma: trim.chroma)
    return min(max(simd_dot(linear, HDRColorMath.bt709Luminance), 0), 1)
}

func testHoldSceneStatistics(_ scene: TestHoldScene, configuration: HDRConfiguration) -> HDRSceneStatistics {
    let w = TestHoldScene.width, h = TestHoldScene.height
    var samples: [Float] = []
    for gy in 0..<9 {
        for gx in 0..<16 {
            let x = min((gx * w + w / 2) / 16, w - 1)
            let y = min((gy * h + h / 2) / 9, h - 1)
            samples.append(testDecodedLuminance(code: scene.code(x: x, y: y), configuration: configuration))
        }
    }
    return HDRSceneStatistics(samples: samples)
}
