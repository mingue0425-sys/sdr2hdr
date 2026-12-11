import CoreMedia
import CoreVideo
import Foundation
import Metal
import simd
import XCTest
@testable import HDRCore

final class PerceptualImpactTests: XCTestCase {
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

    private func makeColorBGRA(width: Int, height: Int, pixel: (Int, Int) -> SIMD3<UInt8>) throws -> CVPixelBuffer {
        let buffer = try makePixelBuffer(width, height, kCVPixelFormatType_32BGRA)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt8.self)
            for x in 0..<width {
                let rgb = pixel(x, y)
                row[4 * x] = rgb.z
                row[4 * x + 1] = rgb.y
                row[4 * x + 2] = rgb.x
                row[4 * x + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func makeYUV(width: Int, height: Int, tenBit: Bool, lumaCode: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        let format = tenBit ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let buffer = try makePixelBuffer(width, height, format)
        CVPixelBufferLockBaseAddress(buffer, [])
        for plane in 0..<2 {
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            let rows = CVPixelBufferGetHeightOfPlane(buffer, plane)
            let cols = CVPixelBufferGetWidthOfPlane(buffer, plane)
            for y in 0..<rows {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                if plane == 0 {
                    if tenBit {
                        let ptr = row.assumingMemoryBound(to: UInt16.self)
                        for x in 0..<cols { ptr[x] = UInt16(lumaCode(x, y)) << 8 }
                    } else {
                        let ptr = row.assumingMemoryBound(to: UInt8.self)
                        for x in 0..<cols { ptr[x] = lumaCode(x, y) }
                    }
                } else {
                    if tenBit {
                        let ptr = row.assumingMemoryBound(to: UInt16.self)
                        for x in 0..<(cols * 2) { ptr[x] = UInt16(128) << 8 }
                    } else {
                        let ptr = row.assumingMemoryBound(to: UInt8.self)
                        for x in 0..<(cols * 2) { ptr[x] = 128 }
                    }
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    private func render(_ processor: HDRProcessor, _ buffer: CVPixelBuffer, timestamp: CMTime = .invalid, device: MTLDevice) throws -> [Float] {
        let command = try processor.makeCommandBuffer()
        let frame = try processor.process(pixelBuffer: buffer, timestamp: timestamp, commandBuffer: command)
        command.commit()
        command.waitUntilCompleted()
        XCTAssertEqual(command.status, .completed)
        return try readRGBA16FloatPixels(from: frame.texture, device: device).map(Float.init)
    }

    func testAllPresetsKeepPerceptualImpactZeroAndValidateBounds() throws {
        for name in HDRPresetResolver.supportedPresetNames {
            let preset = try XCTUnwrap(HDRPresetResolver.configuration(for: name), name)
            XCTAssertEqual(preset.perceptualImpact, 0, name)
        }
        var c = HDRConfiguration.calibratedV5
        c.perceptualImpact = -0.01
        XCTAssertThrowsError(try c.validated())
        c.perceptualImpact = 1.01
        XCTAssertThrowsError(try c.validated())
        c.perceptualImpact = .nan
        XCTAssertThrowsError(try c.validated())
        for valid: Float in [0, 0.65, 1] {
            c.perceptualImpact = valid
            XCTAssertNoThrow(try c.validated())
        }
    }

    func testMaxRGBEmissiveDriverBoostsSaturatedPrimariesWhileHoldingSkin() throws {
        var baseline = HDRConfiguration.calibratedV5
        baseline.outputMode = .edr
        baseline.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        baseline.chromaExpansion = 1.25
        baseline.skinHighlightProtection = 1

        var vivid = baseline
        vivid.perceptualImpact = 0.65

        for primary in [SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 1), SIMD3<Float>(1, 0, 1)] {
            let baseOut = HDRReference.process(signalRGB: primary, configuration: baseline, sceneStatistics: .neutral)
            let vividOut = HDRReference.process(signalRGB: primary, configuration: vivid, sceneStatistics: .neutral)
            let basePeak = max(baseOut.x, max(baseOut.y, baseOut.z))
            let vividPeak = max(vividOut.x, max(vividOut.y, vividOut.z))
            let baseLuma = simd_dot(SIMD3(baseOut.x, baseOut.y, baseOut.z), HDRColorMath.bt2020Luminance)
            let vividLuma = simd_dot(SIMD3(vividOut.x, vividOut.y, vividOut.z), HDRColorMath.bt2020Luminance)
            XCTAssertGreaterThan(vividPeak, basePeak * 1.45, "saturated primary \(primary) must enter the HDR shoulder")
            XCTAssertGreaterThan(vividLuma, baseLuma * 1.45, "saturated primary \(primary) luminance must expand")
        }

        let skin = SIMD3<Float>(0.98, 0.80, 0.68)
        let skinOut = HDRReference.process(signalRGB: skin, configuration: vivid, sceneStatistics: .neutral)
        let skinLuma = simd_dot(SIMD3(skinOut.x, skinOut.y, skinOut.z), HDRColorMath.bt2020Luminance)
        let skinCeiling = HDRConfiguration.skinHighlightCeiling(for: .bt709ShadowToe)
        XCTAssertLessThanOrEqual(skinLuma, HDRReference.skinRolledLuminance(4.0, ceiling: skinCeiling) + 0.05)
    }

    func testShadowAnchorDeepensDarkShadowsWithoutCrushingBlack() throws {
        for decode in [HDRSDRTransferInterpretation.bt709InverseOETFSceneLinear, .bt709InverseOETFShadowToe] {
            var base = HDRConfiguration.calibratedV5
            base.outputMode = .edr
            base.sdrTransferInterpretation = decode

            for impact: Float in [0.65, 1.0] {
                var enhanced = base
                enhanced.perceptualImpact = impact
                var previous: Float = -1
                for code in 0...255 {
                    let s = SIMD3<Float>(repeating: Float(code) / 255)
                    let out = HDRReference.process(signalRGB: s, configuration: enhanced, sceneStatistics: .neutral)
                    let luma = simd_dot(SIMD3(out.x, out.y, out.z), HDRColorMath.bt2020Luminance)
                    XCTAssertGreaterThan(luma, previous - 1e-6, "decode \(decode) impact \(impact) code \(code)")
                    if code > 0 {
                        XCTAssertGreaterThan(luma, previous, "strict monotonicity prevents black crush at code \(code)")
                    }
                    previous = luma
                }
                let darkSignal = SIMD3<Float>(repeating: 28.0 / 255.0)
                let baseDark = HDRReference.process(signalRGB: darkSignal, configuration: base, sceneStatistics: .neutral)
                let enhancedDark = HDRReference.process(signalRGB: darkSignal, configuration: enhanced, sceneStatistics: .neutral)
                XCTAssertLessThan(
                    simd_dot(SIMD3(enhancedDark.x, enhancedDark.y, enhancedDark.z), HDRColorMath.bt2020Luminance),
                    simd_dot(SIMD3(baseDark.x, baseDark.y, baseDark.z), HDRColorMath.bt2020Luminance)
                )
            }
        }
    }

    func testSmallSpecularCoreBoostsSpotWithoutBreakingCriterion4WhitePage() throws {
        var base = HDRConfiguration.calibratedV5
        base.outputMode = .edr
        base.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        base.sdrMidtoneAnchor = true
        base.broadSurfaceSDR = 1
        base.highlightAreaAwareness = 1

        var vivid = base
        vivid.perceptualImpact = 0.65

        let stats = testHoldSceneStatistics(.criterion4, configuration: vivid)
        let whitePage = HDRReference.process(
            signalRGB: SIMD3(repeating: 1),
            configuration: vivid,
            sceneStatistics: stats,
            highlightArea: 1,
            broadSurface: 1
        )
        let whitePageLuma = simd_dot(SIMD3(whitePage.x, whitePage.y, whitePage.z), HDRColorMath.bt2020Luminance)
        XCTAssertEqual(whitePageLuma, 1.0, accuracy: 0.02, "broad white page must stay at SDR white")

        let baseSpot = HDRReference.process(
            signalRGB: SIMD3(repeating: 0.92),
            configuration: base,
            sceneStatistics: stats,
            highlightArea: 0.02,
            broadSurface: 0.02
        )
        let vividSpot = HDRReference.process(
            signalRGB: SIMD3(repeating: 0.92),
            configuration: vivid,
            sceneStatistics: stats,
            highlightArea: 0.02,
            broadSurface: 0.02
        )
        XCTAssertGreaterThan(
            simd_dot(SIMD3(vividSpot.x, vividSpot.y, vividSpot.z), HDRColorMath.bt2020Luminance),
            simd_dot(SIMD3(baseSpot.x, baseSpot.y, baseSpot.z), HDRColorMath.bt2020Luminance) * 1.06
        )

        var ytVivid = HDRConfiguration.calibratedV10YouTube
        ytVivid.outputMode = .edr
        ytVivid.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        ytVivid.highlightAreaAwareness = 1
        ytVivid.perceptualImpact = 0.65
        let ytBroad = HDRReference.process(signalRGB: SIMD3(repeating: 0.92), configuration: ytVivid, sceneStatistics: .neutral, highlightArea: 1)
        let ytSpot = HDRReference.process(signalRGB: SIMD3(repeating: 0.92), configuration: ytVivid, sceneStatistics: .neutral, highlightArea: 0)
        XCTAssertLessThan(
            simd_dot(SIMD3(ytBroad.x, ytBroad.y, ytBroad.z), HDRColorMath.bt2020Luminance),
            simd_dot(SIMD3(ytSpot.x, ytSpot.y, ytSpot.z), HDRColorMath.bt2020Luminance) * 0.75
        )
    }

    func testGPUMatchesCPUAcrossBGRA8NV12P010AndGuidedKernel() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let width = 128, height = 96

        var bgraConfig = HDRConfiguration.calibratedV5
        bgraConfig.outputMode = .edr
        bgraConfig.toneCurveRevision = .shadowProtectedV3
        bgraConfig.sdrTransferInterpretation = .bt709InverseOETFShadowToe
        bgraConfig.chromaExpansion = 1.25
        bgraConfig.highlightAreaAwareness = 1
        bgraConfig.broadSurfaceSDR = 1
        bgraConfig.sdrMidtoneAnchor = true
        bgraConfig.perceptualImpact = 0.65

        let pixelAt: (Int, Int) -> SIMD3<UInt8> = { x, y in
            if (16..<22).contains(x) && (16..<22).contains(y) { return SIMD3(255, 255, 255) }
            if (40..<48).contains(x) && (20..<28).contains(y) { return SIMD3(255, 16, 16) }
            if (64..<72).contains(x) && (20..<28).contains(y) { return SIMD3(20, 40, 255) }
            if (88..<120).contains(x) && (56..<88).contains(y) { return SIMD3(250, 204, 173) }
            return SIMD3(28, 30, 34)
        }
        let bgraBuffer = try makeColorBGRA(width: width, height: height, pixel: pixelAt)
        let gpuBGRA = try render(try HDRProcessor(device: device, configuration: bgraConfig), bgraBuffer, device: device)

        var sPlane = [Float](repeating: 0, count: width * height)
        var linearPlane = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let c = pixelAt(x, y)
                let signal = SIMD3<Float>(Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255)
                sPlane[y * width + x] = HDRReference.sdrDisplayLuminance(signal)
                let linear = SIMD3<Float>(
                    HDRColorMath.inverseTransfer(signal.x, function: .bt709ShadowToe),
                    HDRColorMath.inverseTransfer(signal.y, function: .bt709ShadowToe),
                    HDRColorMath.inverseTransfer(signal.z, function: .bt709ShadowToe)
                )
                linearPlane[y * width + x] = min(max(simd_dot(linear, HDRColorMath.bt709Luminance), 0), 1)
            }
        }
        let maskSize = HDRReference.highlightAreaMaskSize(width: width, height: height)
        let broadMask = HDRReference.broadSurfaceMask(displayLuminance: sPlane, width: width, height: height)
        let areaMask = HDRReference.highlightAreaMask(
            luminance: linearPlane, width: width, height: height, configuration: bgraConfig, transferFunction: .bt709
        )

        for (x, y) in [(18, 18), (44, 24), (68, 24), (10, 10), (60, 60)] {
            let c = pixelAt(x, y)
            let signal = SIMD3<Float>(Float(c.x) / 255, Float(c.y) / 255, Float(c.z) / 255)
            let a = HDRReference.sampleHighlightAreaMask(areaMask, maskWidth: maskSize.width, maskHeight: maskSize.height, x: x, y: y, width: width, height: height)
            let b = HDRReference.sampleHighlightAreaMask(broadMask, maskWidth: maskSize.width, maskHeight: maskSize.height, x: x, y: y, width: width, height: height)
            let cpu = HDRReference.process(
                signalRGB: signal,
                configuration: bgraConfig,
                highlightArea: a,
                broadSurface: b
            )
            let idx = (y * width + x) * 4
            for ch in 0..<3 {
                XCTAssertEqual(gpuBGRA[idx + ch], cpu[ch], accuracy: max(abs(cpu[ch]) * 0.035, 5e-3), "(\(x),\(y)) ch \(ch)")
            }
        }

        // Verify NV12, P010 and noise-gated guidance also execute cleanly and match unguided on flat midtones.
        for tenBit in [false, true] {
            var yuvConfig = HDRConfiguration.calibratedV5
            yuvConfig.outputMode = .edr
            yuvConfig.perceptualImpact = 0.65
            let unguidedBuffer = try makeYUV(width: 64, height: 64, tenBit: tenBit) { _, _ in 118 }
            let unguided = try render(try HDRProcessor(device: device, configuration: yuvConfig), unguidedBuffer, device: device)
            yuvConfig.gainGuidance = .noiseGatedCandidate
            let guided = try render(try HDRProcessor(device: device, configuration: yuvConfig), unguidedBuffer, device: device)
            for i in stride(from: 0, to: unguided.count, by: 16) {
                XCTAssertEqual(guided[i], unguided[i], accuracy: 1e-4, "tenBit \(tenBit) flat midtone index \(i)")
            }
        }
    }

    func testAdaptiveShadowStabilityDampsIntraShotShadowPumping() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var base = HDRConfiguration.calibratedV5
        base.outputMode = .edr
        base.sdrTransferInterpretation = .bt709InverseOETFShadowToe

        var stable = base
        stable.perceptualImpact = 0.65

        let frameA = try makeColorBGRA(width: 64, height: 64) { x, _ in x < 16 ? SIMD3(20, 20, 20) : SIMD3(90, 90, 90) }
        let frameB = try makeColorBGRA(width: 64, height: 64) { x, _ in x < 48 ? SIMD3(18, 18, 18) : SIMD3(90, 90, 90) }

        let procBase = try HDRProcessor(device: device, configuration: base)
        let procStable = try HDRProcessor(device: device, configuration: stable)

        _ = try render(procBase, frameA, timestamp: CMTime(value: 0, timescale: 30), device: device)
        _ = try render(procStable, frameA, timestamp: CMTime(value: 0, timescale: 30), device: device)

        let baseBefore = try render(procBase, frameB, timestamp: CMTime(value: 1, timescale: 30), device: device)[(32 * 64 + 8) * 4]
        let baseAfter = try render(procBase, frameA, timestamp: CMTime(value: 2, timescale: 30), device: device)[(32 * 64 + 8) * 4]

        let stableBefore = try render(procStable, frameB, timestamp: CMTime(value: 1, timescale: 30), device: device)[(32 * 64 + 8) * 4]
        let stableAfter = try render(procStable, frameA, timestamp: CMTime(value: 2, timescale: 30), device: device)[(32 * 64 + 8) * 4]

        let baseJump = abs(baseAfter - baseBefore) / max(baseBefore, 1e-5)
        let stableJump = abs(stableAfter - stableBefore) / max(stableBefore, 1e-5)
        XCTAssertLessThanOrEqual(stableJump, baseJump + 1e-4)
    }
}
