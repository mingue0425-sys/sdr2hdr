import CoreVideo
import CryptoKit
import Metal
import simd
import XCTest
@testable import HDRCore

/// youtube-hlg-lut-v2 (`dataset/analysis/youtube-hlg-lut-v2.json`, `fit_youtube_lut_v2.py`): the v10 table's three
/// forms and the colour step after the curve (CPU). v9 (youtube-hlg-lut-v1) must stay bit for bit as it was.
final class YouTubeTrimLUTV2Tests: XCTestCase {
    // MARK: - v9 is unchanged

    /// The 9^3 grid of codes k/8, then 16 codes off it.
    static let goldenCodes: [SIMD3<Float>] = {
        var codes: [SIMD3<Float>] = []
        for r in 0...8 { for g in 0...8 { for b in 0...8 {
            codes.append(SIMD3(Float(r), Float(g), Float(b)) / 8)
        } } }
        for i in 0..<16 {
            codes.append(SIMD3(Float((i * 53 + 11) % 256), Float((i * 97 + 29) % 256), Float((i * 151 + 71) % 256)) / 255)
        }
        return codes
    }()

    /// 64 BGRA codes for the GPU: the codes k/8 with k in {0, 2, 5, 8}, rounded to bytes.
    static let goldenGPUCodes: [(UInt8, UInt8, UInt8)] = {
        let bytes: [UInt8] = [0, 2, 5, 8].map { UInt8((Float($0) / 8 * 255).rounded()) }
        var codes: [(UInt8, UInt8, UInt8)] = []
        for b in bytes { for g in bytes { for r in bytes { codes.append((b, g, r)) } } }
        return codes
    }()

    private var v9: HDRConfiguration {
        var value = HDRConfiguration.calibratedV9YouTube
        value.sdrTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain
        return value
    }

    private static func print(_ name: String, _ bits: [UInt32]) {
        var lines = ["BEGIN \(name)"]
        for start in stride(from: 0, to: bits.count, by: 12) {
            lines.append(bits[start..<min(start + 12, bits.count)]
                .map { String(format: "0x%08X", $0) }.joined(separator: ", ") + ",")
        }
        lines.append("END \(name)")
        Swift.print(lines.joined(separator: "\n"))
    }

    func testV9IsBitForBitUnchanged() {
        var bits: [UInt32] = []
        for code in Self.goldenCodes {
            let out = HDRReference.process(signalRGB: code, configuration: v9, temporalAdaptation: 1)
            bits += [out.x.bitPattern, out.y.bitPattern, out.z.bitPattern]
        }
        if V9Golden.cpu.isEmpty { Self.print("v9-cpu", bits) }
        XCTAssertEqual(bits.count, Self.goldenCodes.count * 3)
        XCTAssertEqual(bits.count, V9Golden.cpu.count)
        XCTAssert(bits == V9Golden.cpu, "v9's CPU output changed")
    }

    func testV9GPUIsBitForBitUnchanged() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        var bits: [UInt32] = []
        for bgr in Self.goldenGPUCodes {
            let processor = try HDRProcessor(device: device, configuration: v9)
            let gpu = try TrimTestSupport.firstPixel(processor, try TrimTestSupport.makeBGRA(size: 2, bgr: bgr), device: device)
            bits += [gpu.x.bitPattern, gpu.y.bitPattern, gpu.z.bitPattern]
        }
        if V9Golden.gpu.isEmpty { Self.print("v9-gpu", bits) }
        XCTAssertEqual(bits.count, 64 * 3)
        XCTAssertEqual(bits.count, V9Golden.gpu.count)
        XCTAssert(bits == V9Golden.gpu, "v9's GPU output changed")
    }

    // MARK: - The v2 tables

    static let v2Tables: [HDRYouTubeTrimTable] = [.lutV2Chroma709, .lutV2ScaleICtCp, .lutV2Offsets]
    static let colourStepTables: [HDRYouTubeTrimTable] = [.lutV2ScaleICtCp, .lutV2Offsets]
    static let white = HDRColorMath.youtubeColourStepWhiteNits
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    private func configuration(_ table: HDRYouTubeTrimTable, tone: Float = 0.95, chroma: Float = 1,
                               decode: HDRSDRTransferInterpretation = .youtubeHLGDerivedInverseLuminanceGain) -> HDRConfiguration {
        var value = HDRConfiguration.calibratedV9YouTube
        value.sdrTransferInterpretation = decode
        value.youtubeTrimTable = table
        value.youtubeToneTrim = tone
        value.youtubeChromaTrim = chroma
        return value
    }

    private func rgb(_ value: SIMD4<Float>) -> SIMD3<Float> { SIMD3(value.x, value.y, value.z) }

    private func knot(_ table: [SIMD2<Float>], _ r: Int, _ g: Int, _ b: Int) -> SIMD2<Float> {
        let n = HDRColorMath.youtubeTrimLUTV2Knots
        return table[(r * n + g) * n + b]
    }

    /// The same test `limitToDisplayP3` makes (in Double).
    private func isInsideP3(_ bt2020: SIMD3<Float>) -> Bool {
        (HDRColorMath.bt2020ToDisplayP3Double * SIMD3<Double>(bt2020)).min() >= 0
    }

    func testStudyNamesRoundTrip() {
        XCTAssertEqual(HDRYouTubeTrimTable.allCases, [.grid, .lut, .lutV2Chroma709, .lutV2ScaleICtCp, .lutV2Offsets])
        XCTAssertEqual(HDRYouTubeTrimTable.allCases.map(\.rawValue), [0, 1, 2, 3, 4])
        XCTAssertEqual(HDRYouTubeTrimTable.allCases.map(\.studyName),
                       ["grid", "lut", "lut-v2-709", "lut-v2-scale", "lut-v2-offsets"])
        for table in HDRYouTubeTrimTable.allCases {
            XCTAssertEqual(HDRYouTubeTrimTable(studyName: table.studyName), table)
        }
        XCTAssertNil(HDRYouTubeTrimTable(studyName: "cube"))
        XCTAssertNil(HDRYouTubeTrimTable(studyName: "LUT"))
        XCTAssertEqual(HDRYouTubeTrimTable.allCases.filter(\.hasColourStep), [.lutV2ScaleICtCp, .lutV2Offsets])
    }

    func testV2TablesMatchTheRecord() throws {
        struct Record: Decodable {
            var version: String, knots: Int, luminanceShift: Float, offsetBlend: String?
            var luminance: [Float], chroma709: [Float], chromaScaleICtCp: [Float], dT: [Float], dP: [Float]
        }
        let url = Self.root.appendingPathComponent("dataset/analysis/youtube-hlg-lut-v2.json")
        let bytes = try Data(contentsOf: url)
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        XCTAssertEqual(record.version, "youtube-hlg-lut-v2")
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2Knots, 17)
        XCTAssertEqual(record.knots, HDRColorMath.youtubeTrimLUTV2Knots)
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2LuminanceShift, record.luminanceShift)
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2OffsetsTetrahedral, record.offsetBlend == "tetrahedral")
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2RecordSHA256,
                       SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        let chroma709 = HDRColorMath.youtubeTrimLUTV2Chroma709, scale = HDRColorMath.youtubeTrimLUTV2Scale
        let offsets = HDRColorMath.youtubeTrimLUTV2Offsets
        for table in [chroma709, scale, offsets] { XCTAssertEqual(table.count, 17 * 17 * 17) }
        // Spot knots, printed by a python3 -I one-liner from the record:
        // (index, luminance, chroma709, chromaScaleICtCp, dT, dP).
        let spots: [(Int, Float, Float, Float, Float, Float)] = [
            (0, -1.42745211, 0, 0, 0, 0),
            (1321, -0.596520256, -0.0260481008, -0.0653937517, -0.00650166626, 0.00289804615),
            (2456, -0.5317047, -0.0644183135, -0.0511046444, 0, 0),
            (4624, -1.07247509, 0.094515766, 0.208375871, -0.0155471678, 0.0386574273),
            (4912, -0.461787948, 0.131227201, 0.104522871, 0, 0)
        ]
        for (i, lum, c709, s, dT, dP) in spots {
            XCTAssertEqual(chroma709[i], SIMD2(lum, c709), "knot \(i)")
            XCTAssertEqual(scale[i], SIMD2(lum, s), "knot \(i)")
            XCTAssertEqual(offsets[i], SIMD2(dT, dP), "knot \(i)")
        }
        var mismatches = 0
        for i in 0..<chroma709.count {
            // The emitter writes the same luminance into both tables.
            if chroma709[i].x != scale[i].x { mismatches += 1 }
            if chroma709[i] != SIMD2(record.luminance[i], record.chroma709[i])
                || scale[i] != SIMD2(record.luminance[i], record.chromaScaleICtCp[i])
                || offsets[i] != SIMD2(record.dT[i], record.dP[i]) { mismatches += 1 }
        }
        XCTAssertEqual(mismatches, 0)
        // The trim's (L, C): (L, chroma709) for rival (i), (L, 0) for the colour-step forms, all trilinear.
        for signal: SIMD3<Float> in [SIMD3(0.3, 0.6, 0.2), SIMD3(0.9, 0.1, 0.45), SIMD3(4.25, 9.5, 12.75) / 16] {
            let v709 = HDRColorMath.youtubeTrimCorrection(signal, table: .lutV2Chroma709)
            XCTAssertEqual(v709, HDRColorMath.youtubeTrimLUTTrilinear(chroma709, signal))
            XCTAssertEqual(HDRColorMath.youtubeTrimCorrection(signal, table: .lutV2Offsets), SIMD2(v709.x, 0))
            XCTAssertEqual(HDRColorMath.youtubeTrimCorrection(signal, table: .lutV2ScaleICtCp), SIMD2(v709.x, 0))
        }
    }

    func testV2TablesAreRefusedOnTheGPUForNow() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let context = try MetalContext(device: device)
        for table in Self.v2Tables {
            XCTAssertThrowsError(try context.kernels(youtubeTrim: true, table: table), "\(table)") { error in
                guard case HDRProcessorError.pipelineCreationFailed(let reason) = error else {
                    return XCTFail("\(table): \(error)")
                }
                XCTAssertEqual(reason, "youtube-hlg-lut-v2 is not in the shader yet")
            }
            XCTAssertFalse(context.trimKernelsLoaded(table: table))
            XCTAssertNoThrow(try context.kernels(youtubeTrim: false, table: table), "no trim, no table")
        }
        XCTAssertNoThrow(try context.kernels(youtubeTrim: true, table: .lut))
        XCTAssertThrowsError(try HDRProcessor(device: device, configuration: configuration(.lutV2Offsets)))
    }

    func testLuminanceShiftPerTable() {
        XCTAssertEqual(HDRColorMath.youtubeTrimLuminanceShift(for: .grid), 0)
        XCTAssertEqual(HDRColorMath.youtubeTrimLuminanceShift(for: .lut), HDRColorMath.youtubeTrimLUTLuminanceShift)
        XCTAssertEqual(HDRColorMath.youtubeTrimLuminanceShift(for: .lut), 0.5)
        for table in Self.v2Tables {
            XCTAssertEqual(HDRColorMath.youtubeTrimLuminanceShift(for: table), HDRColorMath.youtubeTrimLUTV2LuminanceShift)
        }
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2LuminanceShift, 0.5)
    }

    func testOffsetsBlendIsTetrahedralOnTheDiagonal() {
        XCTAssertTrue(HDRColorMath.youtubeTrimLUTV2OffsetsTetrahedral)
        let table = HDRColorMath.youtubeTrimLUTV2Offsets
        for k in 0...16 { XCTAssertEqual(knot(table, k, k, k), .zero, "diagonal knot \(k)") }
        // Grey reads only diagonal knots, so it gets no colour at all.
        for code in 0...1023 {
            XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(repeating: Float(code) / 1023)), .zero, "grey \(code)")
        }
        // At a knot: the knot.
        let at = HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(4, 9, 12) / 16)
        XCTAssertEqual(at.x, knot(table, 4, 9, 12).x, accuracy: 1e-7)
        XCTAssertEqual(at.y, knot(table, 4, 9, 12).y, accuracy: 1e-7)
        // Inside a cell: fractions (0.25, 0.5, 0.75) sort b > g > r, so the corners are the base, + b, + b + g and
        // (1, 1, 1), each with weight 0.25.
        let inside = HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(4.25, 9.5, 12.75) / 16)
        let expected = (knot(table, 4, 9, 12) + knot(table, 4, 9, 13) + knot(table, 4, 10, 13) + knot(table, 5, 10, 13)) * 0.25
        XCTAssertEqual(inside.x, expected.x, accuracy: 1e-6)
        XCTAssertEqual(inside.y, expected.y, accuracy: 1e-6)
        XCTAssertNotEqual(inside, HDRColorMath.youtubeTrimLUTTrilinear(table, SIMD3(4.25, 9.5, 12.75) / 16),
                          "not the trilinear blend")
        // Fractions (0.8, 0.1, 0.4): r > b > g.
        let other = HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(10.8, 2.1, 7.4) / 16)
        let otherExpected = knot(table, 10, 2, 7) * 0.2 + knot(table, 11, 2, 7) * 0.4 + knot(table, 11, 2, 8) * 0.3
            + knot(table, 11, 3, 8) * 0.1
        XCTAssertEqual(other.x, otherExpected.x, accuracy: 1e-6)
        XCTAssertEqual(other.y, otherExpected.y, accuracy: 1e-6)
        // Out-of-range signal is clamped to the cube.
        XCTAssertEqual(HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(1.4, -0.2, 2)), HDRColorMath.youtubeTrimLUTV2Offset(SIMD3(1, 0, 1)))
    }

    func testColourStepKeepsLuminance() {
        let inputs: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0.30, 0.51, 0.26), SIMD3(0.28, 0.48, 0.32)), (SIMD3(1.69, 0.38, 0.17), SIMD3(0.86, 0.32, 0.24)),
            (SIMD3(1.06, 2.26, 3.17), SIMD3(0.30, 0.83, 0.89)), (SIMD3(5.13, 5.46, 1.07), SIMD3(0.96, 0.97, 0.48)),
            (SIMD3(0.11, 0.21, 0.54), SIMD3(0.10, 0.30, 0.50)), (SIMD3(1.5, 0.02, 0.01), SIMD3(0.9, 0.2, 0.15)),
            (SIMD3(0.02, 1.97, 0.03), SIMD3(0.2, 0.85, 0.3)), (SIMD3(0.6, 0.6, 0.6), SIMD3(0.5, 0.5, 0.5))
        ]
        for table in Self.colourStepTables {
            for strength: Float in [0, 0.5, 1] {
                for (input, signal) in inputs {
                    let out = HDRColorMath.youtubeColourStep(input, signal: signal, table: table, strength: strength)
                    let before = simd_dot(input, HDRColorMath.bt2020Luminance)
                    XCTAssertEqual(simd_dot(out, HDRColorMath.bt2020Luminance), before, accuracy: before * 1e-5,
                                   "\(table) strength \(strength) \(input)")
                    XCTAssertGreaterThanOrEqual((HDRColorMath.bt2020ToDisplayP3 * out).min(), -1e-6 * before,
                                                "\(table) \(input): inside Display P3")
                }
            }
        }
    }

    /// The fixture (`fit_youtube_lut_v2.py fixture`) is in nits; the step works in relative BT.2020 (SDR white 1).
    private func assertMatchesPython(_ rows: [(input: SIMD3<Double>, signal: SIMD3<Double>, expected: SIMD3<Double>)],
                                     _ step: (SIMD3<Float>, SIMD3<Float>) -> SIMD3<Float>, _ name: String) {
        XCTAssertEqual(rows.count, 16)
        let white = Double(Self.white)
        for (row, (input, signal, expected)) in rows.enumerated() {
            let out = step(SIMD3<Float>(input / white), SIMD3<Float>(signal))
            for channel in 0..<3 {
                let want = expected[channel] / white
                XCTAssertEqual(Double(out[channel]), want, accuracy: 1e-5 * max(1, abs(want)), "\(name) row \(row) channel \(channel)")
            }
        }
    }

    func testColourStepMatchesPython() {
        assertMatchesPython(V2Fixture.lutV2ScaleColourStep, {
            HDRColorMath.youtubeColourStep($0, signal: $1, table: .lutV2ScaleICtCp, strength: 1)
        }, "scale")
        assertMatchesPython(V2Fixture.lutV2OffsetsColourStep, {
            HDRColorMath.youtubeColourStep($0, signal: $1, table: .lutV2Offsets, strength: 1)
        }, "offsets")
    }

    func testP3LimitMatchesPython() {
        // `v10_joint_table.limit(nits, 'P3')` of the fixture's inputs (rows 12-14 are BT.2020 primaries outside P3).
        let rows = zip(V2Fixture.lutV2ScaleColourStep, V2Fixture.p3Limit).map { ($0.input, $0.signal, $1) }
        for (row, fixture) in V2Fixture.lutV2ScaleColourStep.enumerated() {
            XCTAssertEqual(fixture.input, V2Fixture.lutV2OffsetsColourStep[row].input)
        }
        assertMatchesPython(rows, { input, _ in HDRColorMath.limitToDisplayP3(input) }, "P3 limit")
    }

    func testP3LimitLeavesInsideColoursAndRemovesNegatives() {
        // BT.709's blue is Display P3's blue (on its edge), so the BT.709 colours here keep a little of every channel.
        let inside: [SIMD3<Float>] = [SIMD3(0.5, 0.4, 0.3), HDRColorMath.bt709ToBT2020 * SIMD3(1, 0.01, 0.01),
                                      HDRColorMath.bt709ToBT2020 * SIMD3(0.01, 1, 0.01),
                                      HDRColorMath.bt709ToBT2020 * SIMD3(0.01, 0.01, 1), SIMD3(2.5, 2.5, 2.5), .zero]
        for colour in inside {
            XCTAssertEqual(HDRColorMath.limitToDisplayP3(colour), colour, "\(colour) is inside Display P3")
        }
        let outside: [SIMD3<Float>] = [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), SIMD3(0.2, 1, 0.1), SIMD3(3, 0.1, 0.05)]
        for colour in outside {
            XCTAssertLessThan((HDRColorMath.bt2020ToDisplayP3 * colour).min(), 0, "\(colour) starts outside")
            let limited = HDRColorMath.limitToDisplayP3(colour)
            let p3 = HDRColorMath.bt2020ToDisplayP3 * limited
            XCTAssertGreaterThanOrEqual(p3.min(), -1e-6, "\(colour): no negative P3 channel")
            XCTAssertLessThan(p3.min(), 1e-6, "\(colour): moved only to the edge")
            let y = simd_dot(colour, HDRColorMath.bt2020Luminance)
            XCTAssertEqual(simd_dot(limited, HDRColorMath.bt2020Luminance), y, accuracy: y * 1e-5, "\(colour): luminance kept")
        }
    }

    func testGreyRampAddsNoColour() {
        for table in Self.v2Tables {
            var worst: Float = 0
            for code in 0...1023 {
                let out = rgb(HDRReference.process(signalRGB: SIMD3(repeating: Float(code) / 1023),
                                                   configuration: configuration(table)))
                let itp = HDRColorMath.ictcp(bt2020Nits: SIMD3<Double>(out) * Double(Self.white))
                worst = max(worst, Float(720 * hypot(itp.y / 2, itp.z)))
            }
            XCTAssertLessThan(worst, 0.01, "\(table): grey ramp colour, dE ITP")
        }
    }

    private static let codes: [SIMD3<Float>] = {
        var codes: [SIMD3<Float>] = []
        for r in 0...5 { for g in 0...5 { for b in 0...5 { codes.append(SIMD3(Float(r), Float(g), Float(b)) / 5) } } }
        return codes + [SIMD3(0.8, 0.3, 0.2), SIMD3(0.2, 0.7, 0.9), SIMD3(0.95, 0.85, 0.1)]
    }()

    func testColourStepIsOffWithoutTheTrim() {
        for table in Self.colourStepTables {
            for code in Self.codes {
                XCTAssertEqual(HDRReference.process(signalRGB: code, configuration: configuration(table, decode: .youtubeHLGDerivedInverse)),
                               HDRReference.process(signalRGB: code, configuration: configuration(.grid, decode: .youtubeHLGDerivedInverse)),
                               "\(table) \(code): another decode")
                XCTAssertEqual(HDRReference.process(signalRGB: code, configuration: configuration(table, tone: 0, chroma: 0)),
                               HDRReference.process(signalRGB: code, configuration: configuration(.grid, tone: 0, chroma: 0)),
                               "\(table) \(code): both strengths 0")
            }
        }
    }

    /// The step-less output: rival (i)'s table (the same luminance) at chroma 0, where v9's chroma step is off too.
    func testColourStepAtChromaZeroAddsNothing() {
        for table in Self.colourStepTables {
            var inside = 0
            for code in Self.codes {
                let stepless = HDRReference.process(signalRGB: code, configuration: configuration(.lutV2Chroma709, tone: 0.95, chroma: 0))
                let out = HDRReference.process(signalRGB: code, configuration: configuration(table, tone: 0.95, chroma: 0))
                if isInsideP3(rgb(stepless)) {
                    inside += 1
                    XCTAssertEqual(out, stepless, "\(table) \(code)")
                } else {
                    // Decoded BT.709 light leaves Display P3 only by rounding, on its blue edge.
                    XCTAssertGreaterThan((HDRColorMath.bt2020ToDisplayP3 * rgb(stepless)).min(), -1e-6, "\(table) \(code)")
                    for channel in 0..<3 {
                        XCTAssertEqual(out[channel], stepless[channel], accuracy: 1e-6 * max(1, stepless[channel]), "\(table) \(code)")
                    }
                }
            }
            XCTAssertGreaterThan(inside, Self.codes.count * 9 / 10)
        }
    }

    func testColourStepIsOnWithChromaTrimAlone() {
        let code = SIMD3<Float>(0.8, 0.3, 0.2)
        XCTAssertNotEqual(HDRColorMath.youtubeTrimLUTV2Offset(code), .zero)
        XCTAssertNotEqual(HDRColorMath.youtubeTrimLUTTrilinear(HDRColorMath.youtubeTrimLUTV2Scale, code).y, 0)
        for table in Self.colourStepTables {
            let on = HDRReference.process(signalRGB: code, configuration: configuration(table, tone: 0, chroma: 1))
            let off = HDRReference.process(signalRGB: code, configuration: configuration(table, tone: 0, chroma: 0))
            XCTAssertNotEqual(on, off, "\(table): the step is applied")
            XCTAssertEqual(simd_dot(rgb(on), HDRColorMath.bt2020Luminance), simd_dot(rgb(off), HDRColorMath.bt2020Luminance),
                           accuracy: 1e-5, "\(table): at the same luminance")
        }
    }

    func testNearWhiteAndRaysOnTheEmittedTable() {
        func luminance(_ code: SIMD3<Float>, _ configuration: HDRConfiguration) -> Float {
            simd_dot(rgb(HDRReference.process(signalRGB: code, configuration: configuration, temporalAdaptation: 1)),
                     HDRColorMath.bt2020Luminance)
        }
        // Float32 noise only: a fall larger than one part in 1e5 is a real fall.
        func falls(_ path: [SIMD3<Float>], _ configuration: HDRConfiguration) -> Float {
            var peak: Float = 0, worst: Float = 0
            for code in path {
                let y = luminance(code, configuration)
                peak = max(peak, y)
                if peak > 0 { worst = max(worst, (peak - y) / peak) }
            }
            return worst
        }
        for tone: Float in [0.95, 1] {
            for table in Self.v2Tables {
                let preset = configuration(table, tone: tone)
                var rays: Float = 0, nearWhite: Float = 0
                for r in 0...16 { for g in 0...16 { for b in 0...16 where max(r, max(g, b)) == 16 {
                    let end = SIMD3<Float>(Float(r), Float(g), Float(b)) / 16
                    rays = max(rays, falls((0...64).map { end * Float($0) / 64 }, preset))
                } } }
                for axis in 0..<3 { for a in 0...16 { for b in 0...16 {
                    let path: [SIMD3<Float>] = (0...32).map { step in
                        var code = SIMD3<Float>(repeating: 0)
                        code[axis] = 0.75 + 0.25 * Float(step) / 32
                        code[(axis + 1) % 3] = Float(a) / 16
                        code[(axis + 2) % 3] = Float(b) / 16
                        return code
                    }
                    nearWhite = max(nearWhite, falls(path, preset))
                } } }
                XCTAssertLessThanOrEqual(rays, 1e-5, "\(table) tone \(tone): rays from black")
                XCTAssertLessThanOrEqual(nearWhite, 1e-5, "\(table) tone \(tone): near-white knot paths")
            }
        }
    }

    func testDecodeUnitsMatchFitYouTubeTrim() {
        // fit_youtube_trim.decode_v2 (BT.709 linear relative to the HLG peak), printed by a python3 -I one-liner.
        let expected: [(SIMD3<Double>, SIMD3<Double>)] = [
            (SIMD3(0, 0, 0), SIMD3(0, 0, 0)),
            (SIMD3(1, 1, 1), SIMD3(1.0000000292399305, 1.0000000292399305, 1.0000000292399305)),
            (SIMD3(0.5, 0.5, 0.5), SIMD3(0.089669143419990063, 0.089669143419990063, 0.089669143419990063)),
            (SIMD3(0.2, 0.4, 0.9), SIMD3(0.013057623998001994, 0.049482502587428499, 0.46864149753348411)),
            (SIMD3(0.9, 0.1, 0.3), SIMD3(0.40394070098302315, 0.0030708008758033841, 0.02464988934964003)),
            (SIMD3(0.03, 0.6, 0.15), SIMD3(0.00030060463143611184, 0.13193245282111227, 0.0077850741323729168)),
            (SIMD3(0.75, 0.75, 0.2), SIMD3(0.25588854492365487, 0.25588854492365487, 0.014305258828986494)),
            (SIMD3(0.33, 0.05, 0.66), SIMD3(0.029708995463329727, 0.00085017333759746948, 0.14047275862856101))
        ]
        let decode = HDRTransferFunction.bt709.interpreted(by: .youtubeHLGDerivedInverseLuminanceGain)
        XCTAssertEqual(decode, .youtubeHLGInverseLuminanceGain)
        for (code, want) in expected {
            let signal = SIMD3<Float>(code)
            let perChannel = SIMD3<Float>(HDRColorMath.inverseTransfer(signal.x, function: decode),
                                          HDRColorMath.inverseTransfer(signal.y, function: decode),
                                          HDRColorMath.inverseTransfer(signal.z, function: decode))
            let linear = HDRColorMath.youtubeHLGLuminanceGain(perChannel)
            for channel in 0..<3 {
                XCTAssertEqual(Double(linear[channel]), want[channel], accuracy: 1e-5, "\(code) channel \(channel)")
            }
        }
    }
}

/// v9's output before youtube-hlg-lut-v2 existed, as Float bit patterns (r, g, b per code), captured on the tree of
/// commit c168500 by the two tests above.
enum V9Golden {
    static let cpu: [UInt32] = [
        0x00000000, 0x00000000, 0x00000000, 0x3A862438, 0x398CC164, 0x3CAD5A47, 0x3B617ABB, 0x3A6C98C8, 0x3D91B1E4, 0x3C07ADE5, 0x3B0E5E78, 0x3E2F5708,
        0x3C802E25, 0x3B868010, 0x3EA5A61E, 0x3CE16738, 0x3BFC15E0, 0x3F0E66B8, 0x3D38FE3C, 0x3C42CA08, 0x3F6EC99D, 0x3D801D7A, 0x3C866E94, 0x3FA59094,
        0x3DD3D2FE, 0x3CDE44B0, 0x4008DF19, 0x3B9768D3, 0x3C5368FB, 0x3AA1E140, 0x3C036403, 0x3C9D3A26, 0x3CA5DE38, 0x3C1D64F7, 0x3C99577D, 0x3D8B35C9,
        0x3C6ACE93, 0x3CAD07F4, 0x3E200811, 0x3CABE2BD, 0x3CBD86A7, 0x3E955032, 0x3D072748, 0x3CDEC804, 0x3F0860A1, 0x3D38733C, 0x3CE9FEF0, 0x3F4BC6DD,
        0x3D7EC813, 0x3CF98AB4, 0x3F960659, 0x3DD74203, 0x3D2ADB08, 0x3FFFCC37, 0x3CA5B048, 0x3D675906, 0x3BB12580, 0x3CDFF6D4, 0x3D97A006, 0x3CD495B6,
        0x3D014E29, 0x3DA187A4, 0x3DAAACE4, 0x3D15F10D, 0x3DA72B3B, 0x3E342F76, 0x3D3A9E33, 0x3DB2F0F6, 0x3EAAD926, 0x3D5DDC78, 0x3DAF3DD7, 0x3F0B5C57,
        0x3D8A8230, 0x3DAF263B, 0x3F5A06D7, 0x3DBB0CF6, 0x3DB2566E, 0x3FB08EA7, 0x3E13CEB5, 0x3DD6597B, 0x3FF78DDD, 0x3D492142, 0x3E0A3DE7, 0x3C654388,
        0x3D84CAB6, 0x3E36C93A, 0x3D1BCCCC, 0x3D922295, 0x3E41800B, 0x3DD12F73, 0x3D925AFB, 0x3E36D43B, 0x3E412E32, 0x3DA35A83, 0x3E3BAED5, 0x3EADDF97,
        0x3DC89F6C, 0x3E4CA23B, 0x3F1EF04C, 0x3DE67DAC, 0x3E49A576, 0x3F7A0FA4, 0x3E0340A4, 0x3E37C540, 0x3FBCA922, 0x3E3F8084, 0x3E34D540, 0x4035A3F6,
        0x3DE35AF0, 0x3E9069F2, 0x3D2856CC, 0x3DF69CDC, 0x3EA165FE, 0x3D7186F0, 0x3E0BF35C, 0x3EBDCC15, 0x3DFFEC7C, 0x3E070B0C, 0x3EB133EE, 0x3E5B493B,
        0x3E0098A8, 0x3EA0A4E7, 0x3EA9BD51, 0x3E17CDB2, 0x3EB02847, 0x3F1A8AFD, 0x3E301418, 0x3EB89311, 0x3F8175CA, 0x3E4FBE47, 0x3EB95881, 0x3FDA1F2B,
        0x3E7BDD39, 0x3EA232C0, 0x404340D4, 0x3E603345, 0x3F111C8D, 0x3D9D2B24, 0x3E5785EB, 0x3F057E2B, 0x3DCCC860, 0x3E649FB1, 0x3F188487, 0x3E16CD3E,
        0x3E65AAF4, 0x3F1AA2C7, 0x3E7571A3, 0x3E5E7021, 0x3F116A0A, 0x3EBD18D4, 0x3E614171, 0x3F0CB233, 0x3F14A97C, 0x3E78B988, 0x3F11804C, 0x3F73A2BA,
        0x3E8D5462, 0x3F14141F, 0x3FD01B35, 0x3EAA9CD9, 0x3F0B8D43, 0x404CADE2, 0x3EC05DCA, 0x3F830D24, 0x3DE2E830, 0x3EBB7CF0, 0x3F6E5134, 0x3E1D42F0,
        0x3EB40021, 0x3F61B14F, 0x3E4D08D0, 0x3EB0AA79, 0x3F714AD5, 0x3E860F62, 0x3EB1A110, 0x3F6E388E, 0x3ECD90A0, 0x3EAB399F, 0x3F5F2399, 0x3F17742C,
        0x3EB4E10B, 0x3F61F4D8, 0x3F6EBFEA, 0x3EC56445, 0x3F64FC09, 0x3FC94152, 0x3EE750F2, 0x3F6056EC, 0x404EA654, 0x3F22B3CD, 0x3FE32D99, 0x3E2DF428,
        0x3F233F43, 0x3FD88BED, 0x3E67BC58, 0x3F198BDF, 0x3FC0BC9C, 0x3E962D62, 0x3F0B344B, 0x3FB59132, 0x3EA43034, 0x3F079E80, 0x3FB8FEA2, 0x3ED56C7C,
        0x3F072B53, 0x3FB54A99, 0x3F1C3364, 0x3F13DC1E, 0x3FC1583B, 0x3F7B01AA, 0x3F1DFA21, 0x3FC558D3, 0x3FD08538, 0x3F1DE95D, 0x3FAF6BB0, 0x404051C5,
        0x3FA83E0E, 0x406AE9DF, 0x3EB3E078, 0x3FADE0C1, 0x407093B2, 0x3ECB5DD0, 0x3FA0EBD8, 0x40501C9A, 0x3F015AE0, 0x3F850138, 0x401F0690, 0x3F0C56DA,
        0x3F8B91F9, 0x4026D944, 0x3F2A2E5C, 0x3F9400CA, 0x404AE24D, 0x3F48C0D8, 0x3FAE8A24, 0x406C7083, 0x3FA3E263, 0x3FB54785, 0x4070423B, 0x3FFFE3B6,
        0x3F9CBFD4, 0x4043D031, 0x404EE65B, 0x3C3DD7A8, 0x3AA742DC, 0x399EB6F8, 0x3C4DA783, 0x3AE89542, 0x3C8AEA89, 0x3C81F934, 0x3B137048, 0x3D8C7574,
        0x3CC16690, 0x3B800178, 0x3E362540, 0x3D0AD3C4, 0x3BD11C60, 0x3EB878DC, 0x3D3F7084, 0x3C1FD2A4, 0x3F205B5A, 0x3D7927D8, 0x3C5FF170, 0x3F727D0C,
        0x3D9CA116, 0x3C9540B8, 0x3FAA66EC, 0x3DED1410, 0x3CED7760, 0x400D35AA, 0x3C9DE7E0, 0x3CA3150F, 0x3B1E9938, 0x3C9E3C53, 0x3C9E3C51, 0x3C9E3C56,
        0x3CBD4089, 0x3CAA42AF, 0x3DADF5CA, 0x3CE6E43F, 0x3CAFC7BB, 0x3E549E80, 0x3D18BBB0, 0x3CC73DAE, 0x3EC42F63, 0x3D445290, 0x3CE0D3F8, 0x3F18287A,
        0x3D86D9E4, 0x3D06D6D2, 0x3F71B180, 0x3DB22F2F, 0x3D22314E, 0x3FACFF29, 0x3E018D2A, 0x3D500AFC, 0x40095E6E, 0x3D33A3EC, 0x3DAA714E, 0x3C063F2C,
        0x3D3BB31A, 0x3DB38912, 0x3CEB4D84, 0x3D43A93B, 0x3DB4BF34, 0x3DBC9311, 0x3D635116, 0x3DB75D0E, 0x3E4011BD, 0x3D8046B1, 0x3DB95892, 0x3EA8E172,
        0x3D990CA1, 0x3DC31810, 0x3F1811B0, 0x3DBD070B, 0x3DCAA6EC, 0x3F7418D1, 0x3DF27150, 0x3DD44D1B, 0x3FAB89D8, 0x3E2F8511, 0x3DF9A638, 0x400423B1,
        0x3DA83D80, 0x3E40ADFF, 0x3C958028, 0x3DB0007B, 0x3E4AF77B, 0x3D2408BC, 0x3DC2ADCE, 0x3E4C2B64, 0x3DE2FC55, 0x3DCA2D1E, 0x3E52E6B1, 0x3E5D4492,
        0x3DDC987A, 0x3E55693D, 0x3EC32BA3, 0x3DEEEB3F, 0x3E52414F, 0x3F211833, 0x3E06FB74, 0x3E54B169, 0x3F85616A, 0x3E2074B0, 0x3E4EBF16, 0x3FD76924,
        0x3E62A898, 0x3E4E6679, 0x402F45DD, 0x3E13AF27, 0x3EB6A4DF, 0x3D14ABEC, 0x3E182E0C, 0x3EBAAE29, 0x3D771678, 0x3E1FAEA9, 0x3EBCFB59, 0x3E040C62,
        0x3E267B76, 0x3EBC6619, 0x3E6D14AA, 0x3E2550DB, 0x3EBC443A, 0x3EC63C7F, 0x3E397E3D, 0x3EC2B310, 0x3F298AB2, 0x3E48AFF4, 0x3EC38BB2, 0x3F89600D,
        0x3E5EC63C, 0x3EBE58F7, 0x3FE55FE0, 0x3E8FFC5E, 0x3EB3B437, 0x406298C2, 0x3E807393, 0x3F23E51D, 0x3D8FC0F4, 0x3E807D86, 0x3F227241, 0x3DC0D7A8,
        0x3E80C629, 0x3F21DFEA, 0x3E1F3268, 0x3E805237, 0x3F206D7F, 0x3E80873C, 0x3E771CE8, 0x3F1D268E, 0x3EC9778B, 0x3E7A18DA, 0x3F1C3654, 0x3F250E81,
        0x3E85E9ED, 0x3F1C4AE5, 0x3F84B880, 0x3E979952, 0x3F1DDE4B, 0x3FE323BB, 0x3EB90866, 0x3F157679, 0x4061C717, 0x3ED22BC1, 0x3F8B301B, 0x3DE45B60,
        0x3ED0176A, 0x3F86AD7E, 0x3E11E694, 0x3ECE0320, 0x3F83942E, 0x3E51A8F8, 0x3EC766CC, 0x3F8263F5, 0x3E91BBA2, 0x3EBEC1D7, 0x3F802250, 0x3ED5A4EF,
        0x3EBCA99B, 0x3F761C7F, 0x3F24E0C3, 0x3EC38D15, 0x3F7448F0, 0x3F810ED5, 0x3ED56783, 0x3F772793, 0x3FDB3763, 0x3EFED608, 0x3F75EB19, 0x40662534,
        0x3F31832D, 0x3FF21B76, 0x3E39A708, 0x3F2F5F92, 0x3FE9E2E4, 0x3E5F6B40, 0x3F2C6CEE, 0x3FDE4260, 0x3E970958, 0x3F24C424, 0x3FD0495D, 0x3EC096F6,
        0x3F17E3C1, 0x3FCAC81F, 0x3EE96F0C, 0x3F165BBC, 0x3FC9DC4B, 0x3F2A9237, 0x3F20939C, 0x3FD21A73, 0x3F873FB8, 0x3F2AD3B5, 0x3FD56635, 0x3FE17B43,
        0x3F35AA30, 0x3FC984AF, 0x405E6A48, 0x3FBD0B91, 0x40829439, 0x3EC81A50, 0x3FB88C56, 0x407E5B46, 0x3ED02E68, 0x3FB4B8A7, 0x406B02DF, 0x3F0A90F4,
        0x3FA56606, 0x40417242, 0x3F30D23C, 0x3F99C571, 0x4028F5CB, 0x3F495844, 0x3FA18320, 0x404D3772, 0x3F6374EC, 0x3FB330B0, 0x4072DC87, 0x3FA6483D,
        0x3FBD61B3, 0x407B1685, 0x4004EE16, 0x3FBC6C97, 0x406B61C1, 0x4078B56F, 0x3D451E60, 0x3BADAC04, 0x3AA4CC48, 0x3D5383CC, 0x3BBEF1C4, 0x3CA6B540,
        0x3D4C2BF5, 0x3BC3F086, 0x3D8ACED6, 0x3D76D885, 0x3C005B70, 0x3E27F4FB, 0x3D9E6BD7, 0x3C3575C0, 0x3EB2A035, 0x3DB80A78, 0x3C6B25C4, 0x3F1B5D4C,
        0x3DCA74C3, 0x3C8FF8FC, 0x3F68F68E, 0x3DE4F285, 0x3CB614C8, 0x3FAC93CD, 0x3E236784, 0x3D132860, 0x401FA4BF, 0x3D6C9FF9, 0x3CCDFA12, 0x3B519298,
        0x3D65DC33, 0x3CACB060, 0x3C9197B8, 0x3D8C1D53, 0x3CE23358, 0x3DAE458A, 0x3D97330C, 0x3CEABE7A, 0x3E3EF856, 0x3DA8C083, 0x3CFAD300, 0x3EB353BA,
        0x3DBAEC93, 0x3D053F09, 0x3F164921, 0x3DC6935D, 0x3D04BC56, 0x3F5D7612, 0x3DE64663, 0x3D15CBEA, 0x3FA7AEA2, 0x3E21E156, 0x3D43D5B0, 0x401A68E6,
        0x3DB24217, 0x3DB83628, 0x3C1BA108, 0x3DB6EC97, 0x3DBB7DA9, 0x3CF47026, 0x3DBA0853, 0x3DBA084F, 0x3DBA0856, 0x3DC75901, 0x3DBEBA31, 0x3E56A511,
        0x3DD27065, 0x3DBDAF16, 0x3EBF0455, 0x3DEEECC9, 0x3DC75DD9, 0x3F21C3C8, 0x3E0A9889, 0x3DD63AB4, 0x3F74958A, 0x3E209B7F, 0x3DE550D9, 0x3FAD4903,
        0x3E4B5D7E, 0x3DFBE0A2, 0x400DCAB0, 0x3E0AD79B, 0x3E55CB77, 0x3CABCA48, 0x3E09C2C7, 0x3E54C8C7, 0x3D2960B0, 0x3E09A999, 0x3E52DD03, 0x3DD77BAD,
        0x3E14A220, 0x3E5826FE, 0x3E5E86C2, 0x3E1E5125, 0x3E5E901E, 0x3ECA5189, 0x3E27F203, 0x3E5B30BD, 0x3F255214, 0x3E38CD16, 0x3E5D5519, 0x3F879788,
        0x3E510707, 0x3E582AF2, 0x3FD07DB1, 0x3E8CC44A, 0x3E765F28, 0x4004DF91, 0x3E51D032, 0x3ECA6EB5, 0x3D1F3698, 0x3E4EF55E, 0x3EC70900, 0x3D7D4BD0,
        0x3E4E8891, 0x3EC19144, 0x3E04B65F, 0x3E598E77, 0x3EC927A7, 0x3E767C08, 0x3E62D46E, 0x3ECABBBF, 0x3ED32A55, 0x3E6E6D5D, 0x3ECB2692, 0x3F2F600F,
        0x3E7E2333, 0x3EC80EB9, 0x3F88B80F, 0x3E8A4868, 0x3EC323F1, 0x3FE164BB, 0x3EA0A2A5, 0x3EB15E3E, 0x405CC054, 0x3E9F48D6, 0x3F30B0C5, 0x3D896B60,
        0x3E9D7AD5, 0x3F2DFC31, 0x3DBA34C0, 0x3E9C92AB, 0x3F2900C3, 0x3E24D2E8, 0x3E9E9A42, 0x3F24772A, 0x3E88E806, 0x3EA365A2, 0x3F242D29, 0x3ED940A6,
        0x3EA09313, 0x3F24EAA2, 0x3F2CE7E3, 0x3EA94D49, 0x3F21D13A, 0x3F85A3BF, 0x3EB46B69, 0x3F21837D, 0x3FE328F0, 0x3ED35533, 0x3F1A175A, 0x406551C1,
        0x3EF14BAE, 0x3F919D0B, 0x3DE11ED8, 0x3EEF93CB, 0x3F8FC533, 0x3E0AB808, 0x3EEE7611, 0x3F8BFC68, 0x3E561C04, 0x3EECBCBC, 0x3F8753C5, 0x3EA08F08,
        0x3EE7B64C, 0x3F85C28D, 0x3EE887BD, 0x3EDD79C1, 0x3F8525FD, 0x3F30636E, 0x3EE37254, 0x3F8266A0, 0x3F8957DD, 0x3EF9155D, 0x3F7FF43C, 0x3FDF8A9E,
        0x3F0AC14C, 0x3F76BB9D, 0x406431A6, 0x3F44EC19, 0x3FFC39B8, 0x3E423080, 0x3F423ED7, 0x3FF7D7F2, 0x3E5A8A60, 0x3F41C703, 0x3FF0B49E, 0x3E9869D8,
        0x3F3FD829, 0x3FE4098F, 0x3ED5B8CC, 0x3F3AF0AB, 0x3FD8DD17, 0x3F0D9803, 0x3F2F6660, 0x3FD94166, 0x3F3A5FFC, 0x3F31223B, 0x3FE06A7A, 0x3F8EACDA,
        0x3F3F5F70, 0x3FDF0CCC, 0x3FEB12D1, 0x3F47719E, 0x3FCDFA47, 0x406065FE, 0x3FCEA529, 0x408A9D4F, 0x3ED4CDD0, 0x3FC86408, 0x4086D82E, 0x3ED6E6B8,
        0x3FC804B7, 0x40817FF5, 0x3F0C1628, 0x3FC3EAEB, 0x4067D3C0, 0x3F416750, 0x3FB4B3A6, 0x4040E7B4, 0x3F6A0E1E, 0x3FB48446, 0x40486FC5, 0x3F85AB93,
        0x3FC1311B, 0x40724347, 0x3FAF954D, 0x3FC904E7, 0x4081A53C, 0x40092197, 0x3FC6631D, 0x406C064D, 0x4078F121, 0x3DE4477D, 0x3C492044, 0x3B3ED970,
        0x3DF5A2A3, 0x3C5AE45C, 0x3CC18A3A, 0x3DFC38A0, 0x3C67AB68, 0x3DA6DBF2, 0x3DFBBC32, 0x3C7195D0, 0x3E2B24F6, 0x3E11F9A7, 0x3C94B784, 0x3EAC67FE,
        0x3E206C00, 0x3CB0D95C, 0x3F179D0D, 0x3E31D16C, 0x3CD6E7B0, 0x3F781A68, 0x3E34FB0E, 0x3CF5A1E8, 0x3FB74CC4, 0x3E5EF877, 0x3D31EDEC, 0x402958F1,
        0x3E0D94C4, 0x3D18F827, 0x3BB78758, 0x3E0C2582, 0x3D01AA84, 0x3CB1F900, 0x3E161A24, 0x3D1C0DEC, 0x3DBE4477, 0x3E1ED979, 0x3D1DAB30, 0x3E4FAAED,
        0x3E24CBCD, 0x3D2E9E40, 0x3EBA0F5E, 0x3E2E8640, 0x3D36BA00, 0x3F1E78A8, 0x3E31ADCC, 0x3D3B3D4C, 0x3F6EADCF, 0x3E3E918C, 0x3D523D28, 0x3FB82930,
        0x3E6C1107, 0x3D638B8C, 0x40343320, 0x3E1E0B72, 0x3DC7A9A1, 0x3C38A1D0, 0x3E251185, 0x3DCF4A10, 0x3D092F02, 0x3E1EDE44, 0x3DB6C08A, 0x3DAA0267,
        0x3E3B3FD6, 0x3DDBEECC, 0x3E5AD6C4, 0x3E39CD30, 0x3DD55AAB, 0x3EBE6C4B, 0x3E420E58, 0x3DD9D152, 0x3F1EE90A, 0x3E4EA447, 0x3DE58654, 0x3F73A184,
        0x3E5E6884, 0x3DF3750A, 0x3FB714A4, 0x3E8217F1, 0x3E063C0F, 0x401C8006, 0x3E51CEDE, 0x3E58D0AE, 0x3CB72C78, 0x3E5302EB, 0x3E59261F, 0x3D3D2E7C,
        0x3E61A15C, 0x3E65EADE, 0x3DDE8B33, 0x3E6501FF, 0x3E6501FB, 0x3E650203, 0x3E65E545, 0x3E5F5F0F, 0x3EC9F662, 0x3E75E3AF, 0x3E660E1B, 0x3F271086,
        0x3E823643, 0x3E68465A, 0x3F7CD20C, 0x3E923788, 0x3E76B828, 0x3FBCFACC, 0x3EAB4DEC, 0x3E85AA6A, 0x4012E961, 0x3E8CFDB6, 0x3EC9B677, 0x3D236118,
        0x3E8C0E97, 0x3EC7EE57, 0x3D7FCA40, 0x3E8D2E5C, 0x3EC847F8, 0x3E028459, 0x3E92BC5C, 0x3ECD1B97, 0x3E75C096, 0x3E97F6C3, 0x3EC7DC98, 0x3ECC622B,
        0x3EA16453, 0x3ED07702, 0x3F2D209C, 0x3EA4C725, 0x3ECBC9EB, 0x3F8722D2, 0x3EB13BC7, 0x3EC9B9D8, 0x3FDF6966, 0x3ED71E2B, 0x3ECD5FC7, 0x403A4913,
        0x3EC538AE, 0x3F310309, 0x3D8C1CD8, 0x3EC30F0B, 0x3F2F1D69, 0x3DB82694, 0x3EC385DB, 0x3F2C2597, 0x3E27C3BE, 0x3EC6A794, 0x3F2B3A96, 0x3E8BDFFA,
        0x3ECCAB12, 0x3F2BE281, 0x3EE0F697, 0x3ECDEE61, 0x3F29EF56, 0x3F3041CF, 0x3ED5723E, 0x3F285670, 0x3F885D9A, 0x3EE20E9C, 0x3F26C08B, 0x3FE0CF08,
        0x3EF71D5F, 0x3F1AD203, 0x4057EFF4, 0x3F0CF9EA, 0x3F930D1C, 0x3DE5D3C8, 0x3F0BC6A3, 0x3F9203DD, 0x3E084680, 0x3F0BCAE2, 0x3F8EAF39, 0x3E5A9268,
        0x3F0BD7A9, 0x3F8A4000, 0x3EA7F788, 0x3F0CE591, 0x3F8956EE, 0x3EF7AEA4, 0x3F0BDC42, 0x3F89D0A8, 0x3F3A14D9, 0x3F0DD327, 0x3F83C4D9, 0x3F898396,
        0x3F167B85, 0x3F82FE64, 0x3FDE104C, 0x3F21A66E, 0x3F7F721B, 0x4066C2F0, 0x3F5AD462, 0x3FFFA82C, 0x3E461448, 0x3F58DE91, 0x3FFE1134, 0x3E58E018,
        0x3F5881C8, 0x3FF837DC, 0x3E9892E0, 0x3F57E267, 0x3FED7DB9, 0x3EDBF4A0, 0x3F59948A, 0x3FE404CE, 0x3F1AE85E, 0x3F578410, 0x3FDFDAE2, 0x3F5219B1,
        0x3F56C364, 0x3FE2FE82, 0x3F95C051, 0x3F64E631, 0x3FE47F07, 0x3FEF4339, 0x3F690519, 0x3FD3CE76, 0x405E2791, 0x3FDB3010, 0x408C94DA, 0x3ED87280,
        0x3FD843B2, 0x408B91ED, 0x3EDAD770, 0x3FD791EF, 0x40889E80, 0x3F06BC6C, 0x3FD6E9A3, 0x407FA3E1, 0x3F3B8B3C, 0x3FD29750, 0x405FFF57, 0x3F802DD0,
        0x3FCA8938, 0x404A4731, 0x3F98AA04, 0x3FD3334A, 0x40683BCE, 0x3FBC2D86, 0x3FDFE545, 0x4080EEA4, 0x400E3D95, 0x3FDAE77A, 0x406AB5C5, 0x407688E9,
        0x3E6582C8, 0x3CCA3610, 0x3BBFE100, 0x3E668B9B, 0x3CCC6268, 0x3CDB6528, 0x3E723DA5, 0x3CDA68D2, 0x3DB5AC73, 0x3E687DBA, 0x3CD7088A, 0x3E3303B4,
        0x3E7481CE, 0x3CEAA608, 0x3EA63AF5, 0x3E829E12, 0x3D04274C, 0x3F127D66, 0x3E8BAF44, 0x3D175134, 0x3F7160AE, 0x3E8D3B84, 0x3D28CAE0, 0x3FBD03E9,
        0x3E90BDBC, 0x3D4C2F30, 0x4022FFF2, 0x3E82D663, 0x3D507515, 0x3C0EE508, 0x3E8487B5, 0x3D4472A6, 0x3CE5CED0, 0x3E85C8AE, 0x3D58085A, 0x3DC77C0A,
        0x3E893907, 0x3D606B1A, 0x3E4F28C2, 0x3E8E7608, 0x3D69463C, 0x3EBCC5F9, 0x3E90CE8F, 0x3D7CBB4C, 0x3F1CCF16, 0x3E98014F, 0x3D882F42, 0x3F7C9868,
        0x3E985B6C, 0x3D8DF198, 0x3FC36D64, 0x3EAEC4B4, 0x3DA13448, 0x4040303E, 0x3E8E8F5D, 0x3DEF88FF, 0x3C764C50, 0x3E900DAE, 0x3DEEC15A, 0x3D140B8C,
        0x3E8BC765, 0x3DDD46E8, 0x3DBD6268, 0x3E979631, 0x3DF78F1E, 0x3E5764EB, 0x3E9A2C3C, 0x3DF847F0, 0x3EBFD1E2, 0x3E998307, 0x3E00254C, 0x3F1AA8E3,
        0x3EA12A25, 0x3E04BDD0, 0x3F78DA2A, 0x3EA47A03, 0x3E0A6D82, 0x3FBFCBF6, 0x3EB56118, 0x3E13869F, 0x40317540, 0x3EA04143, 0x3E617F4C, 0x3CCBC980,
        0x3EA5EDEE, 0x3E697879, 0x3D4F06B0, 0x3EAB8006, 0x3E6F28A8, 0x3DF06962, 0x3EA7B654, 0x3E664A2C, 0x3E5C5D6B, 0x3EB5BACF, 0x3E785DD3, 0x3ECD4080,
        0x3EB605FF, 0x3E77B9A9, 0x3F246462, 0x3EB97CEE, 0x3E73E1E0, 0x3F80CAD5, 0x3EC3F7ED, 0x3E811A9B, 0x3FC575E7, 0x3EDA4099, 0x3E8B1FFA, 0x402CEB28,
        0x3EC2584D, 0x3EC8D5E8, 0x3D29AC70, 0x3EC2A415, 0x3EC8A8D0, 0x3D88673C, 0x3EC94A3D, 0x3ECE2FE7, 0x3E0D524C, 0x3ED6AAE0, 0x3ED9E312, 0x3E80C979,
        0x3ED6C413, 0x3ED6C40F, 0x3ED6C416, 0x3ED1C6A7, 0x3ECD1041, 0x3F27BD30, 0x3EDEB32E, 0x3ED37180, 0x3F82BD7E, 0x3EEC7667, 0x3ED69B0E, 0x3FCCDEA0,
        0x3F0AE8B5, 0x3EEF6488, 0x4022D938, 0x3EF6CED3, 0x3F2BB073, 0x3D8B80A8, 0x3EF91833, 0x3F2D34BD, 0x3DB8A8D0, 0x3EFDF5C0, 0x3F2E4904, 0x3E2C6620,
        0x3F01C5DA, 0x3F2FCC45, 0x3E8FA0F2, 0x3F06CE66, 0x3F2F64F3, 0x3EEC6E80, 0x3F06ED86, 0x3F2BBEB7, 0x3F2F3880, 0x3F0A804C, 0x3F2C1B90, 0x3F84C02E,
        0x3F100905, 0x3F2BD0E3, 0x3FDA918C, 0x3F1BFB40, 0x3F247F95, 0x4045CDB1, 0x3F28333C, 0x3F912020, 0x3DE69738, 0x3F285469, 0x3F9197C0, 0x3E071670,
        0x3F29C0E0, 0x3F902327, 0x3E5E52EC, 0x3F2A136A, 0x3F8D4CC7, 0x3EAB4EB4, 0x3F2B7029, 0x3F8A52A0, 0x3F006F3A, 0x3F2B7808, 0x3F884658, 0x3F3BF4A8,
        0x3F2F3955, 0x3F87AA4E, 0x3F8C33A1, 0x3F39A5BD, 0x3F889903, 0x3FE1A45D, 0x3F463FF8, 0x3F8454C0, 0x405E39E0, 0x3F771BD1, 0x3FFE0DD6, 0x3E46C300,
        0x3F76DE05, 0x3FFEC3AA, 0x3E585C90, 0x3F770550, 0x3FFB22A6, 0x3E97A2C4, 0x3F75C026, 0x3FF2BCE4, 0x3EDA8328, 0x3F788337, 0x3FEA3035, 0x3F1EA491,
        0x3F7F130A, 0x3FE3D927, 0x3F620B00, 0x3F80E089, 0x3FE6C887, 0x3F9CA786, 0x3F88AB2A, 0x3FEAF198, 0x3FF438A4, 0x3F8BEB08, 0x3FE27FAC, 0x40678171,
        0x3FE72835, 0x408AC289, 0x3ED69A98, 0x3FE81BB9, 0x408C36FA, 0x3EDBA8A0, 0x3FE740F5, 0x408AF259, 0x3F0132C4, 0x3FE71417, 0x4085A570, 0x3F2F2304,
        0x3FEB5F1F, 0x40781689, 0x3F80C474, 0x3FEB1E94, 0x405DACE3, 0x3FABBAC9, 0x3FED12F2, 0x406348E4, 0x3FCE2C42, 0x3FFACD00, 0x408184D5, 0x4013F7A8,
        0x4001312E, 0x40772112, 0x408121A5, 0x3EBACE10, 0x3D2495C4, 0x3C1C2CE0, 0x3EC0351D, 0x3D29F330, 0x3CF4899C, 0x3EC780F0, 0x3D32255A, 0x3DB5D1B2,
        0x3EC55E47, 0x3D32F032, 0x3E357EE4, 0x3EC31B85, 0x3D34F498, 0x3E9EAF83, 0x3ECA808C, 0x3D425658, 0x3F09AC42, 0x3EDB2B3E, 0x3D5C7A9C, 0x3F6B0DD0,
        0x3EDA25D5, 0x3D6C631C, 0x3FBCCA19, 0x3EDF5081, 0x3D8C0B50, 0x40316976, 0x3EDCDA9A, 0x3D8F1604, 0x3C599400, 0x3ED8CEF2, 0x3D90301B, 0x3D17DC98,
        0x3EDF003C, 0x3D92A109, 0x3DCD1992, 0x3EE13F26, 0x3D980E4F, 0x3E4EE073, 0x3EE600CE, 0x3DA50C5D, 0x3EB97911, 0x3EEBF701, 0x3DA54AF2, 0x3F1DC332,
        0x3EECFC31, 0x3DB15966, 0x3F77E836, 0x3EEE2FE1, 0x3DBCC86C, 0x3FC79B94, 0x3EF38E13, 0x3DCEDB28, 0x403B03B0, 0x3EE61083, 0x3E08C67F, 0x3C9E18F8,
        0x3EE7FED7, 0x3E09B8A0, 0x3D2AFD1C, 0x3EE8D4C1, 0x3E0A80C6, 0x3DD73CB0, 0x3EED2488, 0x3E0DD772, 0x3E54C1CC, 0x3EF8F213, 0x3E107BE8, 0x3EC0DE44,
        0x3EFA7BD1, 0x3E15688B, 0x3F212ABA, 0x3EFA52AD, 0x3E1D357A, 0x3F79FCD1, 0x3EFA6E35, 0x3E21CD03, 0x3FC6AD6E, 0x3EFDCE8A, 0x3E28FEB9, 0x4035C6BE,
        0x3EFF4A9F, 0x3E78424E, 0x3CF4D450, 0x3F022726, 0x3E7CFDEE, 0x3D5D18C8, 0x3F008B75, 0x3E795FF9, 0x3DF0F038, 0x3EFD0140, 0x3E7B84FC, 0x3E637EC3,
        0x3F03F0DD, 0x3E82F4CB, 0x3EC56266, 0x3F068D4B, 0x3E85F6F9, 0x3F222BCD, 0x3F08316C, 0x3E87C1EC, 0x3F7C0AEE, 0x3F09B21F, 0x3E8C191B, 0x3FC58748,
        0x3F0C5EA6, 0x3E940765, 0x402BA7A5, 0x3F0C461B, 0x3ECD2194, 0x3D37F3C0, 0x3F0F1689, 0x3ED1B86B, 0x3D965214, 0x3F159172, 0x3EDA7F44, 0x3E1261B4,
        0x3F148F9F, 0x3ED9B61C, 0x3E81557F, 0x3F158105, 0x3EDC1D5C, 0x3ED4AAC7, 0x3F1A734F, 0x3EE33E36, 0x3F2B23AB, 0x3F1B39DF, 0x3EE17AB7, 0x3F813D8D,
        0x3F1F45BF, 0x3EE25A46, 0x3FCE559E, 0x3F2B6D0D, 0x3EF3850B, 0x4034AE78, 0x3F270894, 0x3F2C9CAE, 0x3D91D448, 0x3F29630A, 0x3F2ECE3F, 0x3DC6BF10,
        0x3F2B5888, 0x3F30125E, 0x3E352280, 0x3F2C6B89, 0x3F3015CA, 0x3E954FA3, 0x3F2F86BA, 0x3F319DD4, 0x3EEF89E9, 0x3F31561C, 0x3F315619, 0x3F31561F,
        0x3F360C9B, 0x3F32B941, 0x3F8760C0, 0x3F3DCDA1, 0x3F3624BF, 0x3FC50F5D, 0x3F501432, 0x3F3F7343, 0x4022E8C3, 0x3F5472C4, 0x3F9032B4, 0x3DEB0000,
        0x3F55D88B, 0x3F913478, 0x3E0A7920, 0x3F572158, 0x3F90796C, 0x3E63A2F8, 0x3F56E358, 0x3F8E7D77, 0x3EAE5BC2, 0x3F574C8C, 0x3F8B6D72, 0x3F04A64B,
        0x3F5988D3, 0x3F873E7F, 0x3F43E3BA, 0x3F5FF6F4, 0x3F8976EF, 0x3F8BDEC9, 0x3F67C66B, 0x3F8B247C, 0x3FDB4406, 0x3F71D8EA, 0x3F86A7E7, 0x404AA2BA,
        0x3F92A5EB, 0x3FFD3EF6, 0x3E492D90, 0x3F92CD9E, 0x3FFE429B, 0x3E598C40, 0x3F92D9CB, 0x3FFBAB3B, 0x3E984294, 0x3F920DF4, 0x3FF5E229, 0x3EDA05E4,
        0x3F931C73, 0x3FEE8F94, 0x3F219548, 0x3F97D689, 0x3FE74752, 0x3F6EBBB2, 0x3F9EE484, 0x3FE90E1E, 0x3FA5DF10, 0x3FA6BDBF, 0x3FF3719A, 0x3FFAAF4E,
        0x3FB2D12D, 0x3FFA4E9F, 0x40768FC9, 0x3FFC01FB, 0x40892CBA, 0x3ED5AD40, 0x3FFFA067, 0x408BFC87, 0x3EDB8688, 0x3FFF361D, 0x408BA056, 0x3EFD99B8,
        0x3FFF1F11, 0x408870D2, 0x3F27E840, 0x4002F794, 0x40832CC8, 0x3F7A6378, 0x4008A568, 0x4076B59F, 0x3FB750AE, 0x400F07A3, 0x407227CD, 0x3FEF7D0A,
        0x4018F251, 0x40853AE8, 0x402420C8, 0x401DAEE5, 0x4082B559, 0x40879AD4, 0x3F1307A5, 0x3D818A84, 0x3C75D810, 0x3F17A2F7, 0x3D8700B4, 0x3D100A68,
        0x3F17C526, 0x3D86CFC4, 0x3DB42D72, 0x3F1A5C8B, 0x3D8A675C, 0x3E332AE6, 0x3F16AC73, 0x3D8909EA, 0x3E994E6E, 0x3F1BE1AF, 0x3D90EF56, 0x3F04E40F,
        0x3F25F831, 0x3D9F4714, 0x3F61ABF3, 0x3F2337A6, 0x3DA52CA4, 0x3FB75EB2, 0x3F2D27C0, 0x3DC4F814, 0x403D7090, 0x3F2A1CB0, 0x3DC0CD7E, 0x3C9DA7F8,
        0x3F2D7771, 0x3DCD5A92, 0x3D3B7828, 0x3F29A9A4, 0x3DCDAEE0, 0x3DD7A12A, 0x3F2AEE73, 0x3DCF97F8, 0x3E4B1953, 0x3F2F87C2, 0x3DDA2308, 0x3EB3D458,
        0x3F392E98, 0x3DEF5544, 0x3F1D26A4, 0x3F389855, 0x3DF3E360, 0x3F77965E, 0x3F34D48D, 0x3DF5D1B0, 0x3FC74184, 0x3F2F52AE, 0x3DFF2BA4, 0x403B7CEB,
        0x3F319010, 0x3E20C064, 0x3CCFCEB0, 0x3F35976D, 0x3E258557, 0x3D4924C8, 0x3F355552, 0x3E2A514B, 0x3DEBD888, 0x3F31126F, 0x3E2749C4, 0x3E52F6EC,
        0x3F36684C, 0x3E2E1206, 0x3EB89262, 0x3F3DBE29, 0x3E3489BA, 0x3F1D8FB2, 0x3F408C8F, 0x3E3D7BCB, 0x3F7BE411, 0x3F3E2A01, 0x3E40B406, 0x3FCAF7CC,
        0x3F391130, 0x3E43EEBA, 0x403DDA63, 0x3F421024, 0x3E8811B3, 0x3D143E60, 0x3F44C2F1, 0x3E8AEA40, 0x3D7E1CD8, 0x3F4264D1, 0x3E89A3C4, 0x3DFF2684,
        0x3F3BB8D4, 0x3E911E19, 0x3E76BFA7, 0x3F43C419, 0x3E914CA9, 0x3EC5CBC3, 0x3F46AFEB, 0x3E9386BB, 0x3F20C842, 0x3F49E09D, 0x3E97A39A, 0x3F7D675A,
        0x3F46C4FC, 0x3E9A0BD4, 0x3FC7ED2E, 0x3F460A2C, 0x3EA1A441, 0x4038E40C, 0x3F521E73, 0x3EDBC902, 0x3D549F90, 0x3F55CB3C, 0x3EE0DBA6, 0x3DA54940,
        0x3F573501, 0x3EE3209E, 0x3E186AE8, 0x3F53038F, 0x3EE321AE, 0x3E844B38, 0x3F52E638, 0x3EEB3ACE, 0x3ED99E08, 0x3F57F512, 0x3EED0CEE, 0x3F28EF40,
        0x3F5A2B24, 0x3EF0A38A, 0x3F81150E, 0x3F5BE081, 0x3EF33B95, 0x3FCD14CC, 0x3F6140A2, 0x3F015CD7, 0x403AE9E6, 0x3F6B9B5D, 0x3F32087C, 0x3D9EA108,
        0x3F6BE58A, 0x3F32C0DF, 0x3DDF92B8, 0x3F6C2420, 0x3F331676, 0x3E36C474, 0x3F6ECDAD, 0x3F35772D, 0x3E94692C, 0x3F70AFE9, 0x3F3749DB, 0x3EE8BCD7,
        0x3F7199D2, 0x3F3942C0, 0x3F33F135, 0x3F71AB13, 0x3F3AF2D4, 0x3F84047D, 0x3F745952, 0x3F3C20DE, 0x3FC9E9FD, 0x3F83FC79, 0x3F447A19, 0x40459718,
        0x3F8D287B, 0x3F91DF5A, 0x3DF67A30, 0x3F8C25EB, 0x3F90B35E, 0x3E15B0B8, 0x3F8AF81B, 0x3F8F17DB, 0x3E67B2EC, 0x3F8AAB5C, 0x3F8E3240, 0x3EB25BB4,
        0x3F8A17C0, 0x3F8CBCA4, 0x3F071F9F, 0x3F8930BC, 0x3F8A9763, 0x3F47A384, 0x3F8E0A52, 0x3F8E0A4F, 0x3F8E0A54, 0x3F919A2A, 0x3F8F356F, 0x3FD17206,
        0x3FA0C440, 0x3F991466, 0x4036E79B, 0x3FB871E0, 0x40006DC2, 0x3E50AE78, 0x3FB67C0D, 0x3FFE7688, 0x3E5E4570, 0x3FB539AC, 0x3FFAEBB8, 0x3E9B5694,
        0x3FB42722, 0x3FF697E5, 0x3EDF2290, 0x3FB3FA41, 0x3FF04118, 0x3F2740A4, 0x3FB7AB1B, 0x3FEAEED1, 0x3F7A1EC0, 0x3FC45C82, 0x3FEC8E11, 0x3FB3EEA5,
        0x3FD048C8, 0x3FF3B87E, 0x3FF710EB, 0x3FE0CAB7, 0x40034838, 0x406B0457, 0x401435E8, 0x408D4FD4, 0x3EDE82A8, 0x4013D6C0, 0x408DB3F3, 0x3EDF0650,
        0x401349AA, 0x408D0A42, 0x3F007908, 0x401339DF, 0x408A9535, 0x3F2A1CEC, 0x4016FDD8, 0x4086DF9F, 0x3F80D738, 0x401FE7C9, 0x408266AB, 0x3FC5F466,
        0x402A6340, 0x40807E4F, 0x4006FD7E, 0x4037ECC0, 0x4085171F, 0x40352950, 0x4045F498, 0x408C003F, 0x408FDFAC, 0x3F57C5DA, 0x3DBE1B76, 0x3CB464C0,
        0x3F5AE780, 0x3DCC896A, 0x3D34DAC8, 0x3F5EC331, 0x3DC53018, 0x3DABB6A0, 0x3F674A04, 0x3DCDDA28, 0x3E24E525, 0x3F5C8725, 0x3DC5ED92, 0x3E86B3D3,
        0x3F5C4528, 0x3DC85340, 0x3EDFB5C2, 0x3F6C2E0C, 0x3DDB0724, 0x3F3FBD10, 0x3F77E843, 0x3DEDE964, 0x3FA88ABE, 0x3F81984C, 0x3E071AE4, 0x40332593,
        0x3F89C503, 0x3E0D664D, 0x3CF4C1E0, 0x3F886539, 0x3E111498, 0x3D5F12A0, 0x3F79EB29, 0x3E13DD8B, 0x3DEAA608, 0x3F76ED17, 0x3E042D76, 0x3E34DF29,
        0x3F8187F7, 0x3E0EAE94, 0x3EA1407D, 0x3F8C9A50, 0x3E17969A, 0x3F0EE3B1, 0x3F92CE55, 0x3E275468, 0x3F6DEA09, 0x3F916588, 0x3E2DEC8A, 0x3FC3F0F4,
        0x3F868DFB, 0x3E2644F6, 0x4037D7F0, 0x3F80EB29, 0x3E37899C, 0x3D04EFD8, 0x3F8E6DDB, 0x3E4EB88A, 0x3D76E600, 0x3F883CEC, 0x3E55F4F1, 0x3E0343FC,
        0x3F7DDBC4, 0x3E5746A7, 0x3E5921EC, 0x3F84FECC, 0x3E4FB307, 0x3EA93DCD, 0x3F8C0FAF, 0x3E5CB548, 0x3F0F7E16, 0x3F93C016, 0x3E6E1122, 0x3F6D74C8,
        0x3F94198F, 0x3E73DBDA, 0x3FC42D1A, 0x3F8EC263, 0x3E6C73C0, 0x403EB15D, 0x3F911D26, 0x3E931235, 0x3D351EE8, 0x3F92C26D, 0x3E973ED1, 0x3D915558,
        0x3F917A4A, 0x3E9ACE48, 0x3E0C56DC, 0x3F8A4A9B, 0x3EA978F3, 0x3E854044, 0x3F879494, 0x3EA2051E, 0x3EBB728D, 0x3F8D7CAD, 0x3EA58339, 0x3F139529,
        0x3F96EFF2, 0x3EAB811E, 0x3F6F4429, 0x3F9AB571, 0x3EB62DD0, 0x3FC75468, 0x3F950EF2, 0x3EB19652, 0x403E3A39, 0x3FA42682, 0x3EEE8D97, 0x3D806690,
        0x3FABAFCA, 0x3EFC7926, 0x3DC60638, 0x3FA34F3C, 0x3EF3DF32, 0x3E25B128, 0x3F9C27DE, 0x3EF34825, 0x3E89F1DA, 0x3F97DCDC, 0x3F04B28B, 0x3EE91AAA,
        0x3F9B04D5, 0x3F01E463, 0x3F24F9B1, 0x3F9F7A2C, 0x3F044C8A, 0x3F799F8B, 0x3F9E541C, 0x3F06EF1B, 0x3FC377E6, 0x3F9A2C86, 0x3F09D085, 0x40336A97,
        0x3FB18E0D, 0x3F397A89, 0x3DB37ED0, 0x3FB2BB04, 0x3F3B9E86, 0x3DF08B78, 0x3FB0147D, 0x3F3AA253, 0x3E425588, 0x3FAF101D, 0x3F3B92FC, 0x3E9817A2,
        0x3FAAB8B3, 0x3F3D4418, 0x3EEF698A, 0x3FA30E49, 0x3F464DAC, 0x3F3A3CF7, 0x3FA80188, 0x3F4745C9, 0x3F822742, 0x3FAC2C79, 0x3F4C5C5E, 0x3FC8C89B,
        0x3FB295F2, 0x3F53467E, 0x403FB541, 0x3FCD9DEC, 0x3F96265A, 0x3E06AE80, 0x3FC7D4EB, 0x3F923C81, 0x3E23A110, 0x3FC07682, 0x3F8D6E3E, 0x3E6DAAC0,
        0x3FBB0C17, 0x3F8A5B97, 0x3EAF50D8, 0x3FC0FDE4, 0x3F8FEE9F, 0x3F06B6F3, 0x3FC30057, 0x3F9451FD, 0x3F4E8014, 0x3FBDE29C, 0x3F97FBA0, 0x3F9467A9,
        0x3FC15621, 0x3F9D3AAC, 0x3FD0186A, 0x3FD20E7E, 0x3FA49803, 0x4041F910, 0x3FFC5596, 0x4002617F, 0x3E5C4D30, 0x3FF832F5, 0x40003555, 0x3E67FC30,
        0x3FF36CF9, 0x3FFB0484, 0x3EA3A710, 0x3FF0B1EF, 0x3FF77BB3, 0x3EEE7EC0, 0x3FF0B7EE, 0x3FF6623B, 0x3F33332C, 0x3FF72B5B, 0x3FFB6950, 0x3F8603B2,
        0x3FFD3A33, 0x3FFFB745, 0x3FBAD881, 0x40024F19, 0x40024F16, 0x40024F1A, 0x400E5380, 0x400BBED4, 0x40532A40, 0x4036ED11, 0x408DF3D2, 0x3EE3F010,
        0x4039DE41, 0x4090AE5C, 0x3EE83EA8, 0x403C83B1, 0x40927135, 0x3F09C2E0, 0x403E8F58, 0x40923142, 0x3F3A82D8, 0x403FC53A, 0x408DE5D6, 0x3F8D9AF8,
        0x4044FA93, 0x4087D3EA, 0x3FDDCCBA, 0x405295F6, 0x408920F8, 0x401952BD, 0x40479518, 0x4090EEE6, 0x4022ADBF, 0x4083C26E, 0x409DF84D, 0x40A071C0,
        0x3FC8669E, 0x3E30904E, 0x3D278AC0, 0x3FB71A94, 0x3E2E62B0, 0x3D812D2C, 0x3FB509AF, 0x3E4C03A8, 0x3E02A0D4, 0x3FD323CC, 0x3E3AE240, 0x3E209DA0,
        0x3FD3433A, 0x3E3BB74C, 0x3E81713C, 0x3FC9C376, 0x3E346298, 0x3EC6E509, 0x3FC6F04E, 0x3E338686, 0x3F1A9012, 0x3FD62DF5, 0x3E44963C, 0x3F8B4E1A,
        0x4005B3C5, 0x3E804FB6, 0x4035CC1B, 0x3FFB3C05, 0x3E6DE526, 0x3D57FD80, 0x3FFFE98E, 0x3E70D690, 0x3D8C9BD0, 0x3FA60A8D, 0x3E5140F4, 0x3E050486,
        0x3FC11054, 0x3E670204, 0x3E446254, 0x3FF7FC64, 0x3E664DA8, 0x3E9546C5, 0x3FE5AE77, 0x3E50F220, 0x3EDD9D0B, 0x3FE3DCA6, 0x3E52B134, 0x3F2F2FBE,
        0x3FF9649A, 0x3E7B0484, 0x3FA23BF9, 0x400FCC8C, 0x3E981294, 0x4042CE9E, 0x3FE46DEC, 0x3E8101D2, 0x3D5362A0, 0x400FD106, 0x3EA0C5C1, 0x3DA35C00,
        0x4007D939, 0x3EA38715, 0x3E18BD60, 0x3FD05DFC, 0x3EA22981, 0x3E7EB3C6, 0x3FF0EFF0, 0x3E99A059, 0x3EA57D0F, 0x3FF3A184, 0x3E90FEF1, 0x3EF5CF43,
        0x3FE2D4C0, 0x3E8AD463, 0x3F32C32F, 0x400C2A21, 0x3EA1335A, 0x3FB50061, 0x4016F7E2, 0x3EBD2B7C, 0x404B02EC, 0x3FFD8286, 0x3EB33E78, 0x3D8244F8,
        0x4002B95D, 0x3EBBA129, 0x3DB53310, 0x400F3F9E, 0x3ED2BE8F, 0x3E22E168, 0x400E1185, 0x3EEA5AF9, 0x3E952FC0, 0x3FD9C0CC, 0x3ED7461E, 0x3EC64FE5,
        0x3FE09448, 0x3ECCF89D, 0x3F03B3BD, 0x3FF9DE52, 0x3ED1FD7A, 0x3F4C906D, 0x40115B8E, 0x3EE2EFEC, 0x3FBC6AAF, 0x4011544F, 0x3EF15E48, 0x40406685,
        0x400E97BF, 0x3F03951A, 0x3DA8ABF8, 0x40134BB0, 0x3F080679, 0x3DD4CB08, 0x3FFCE955, 0x3EF8D2B8, 0x3E2D7BC8, 0x4008EAF8, 0x3F0F9738, 0x3E98B48A,
        0x3FEC1B7E, 0x3F1F67B6, 0x3F01E011, 0x3FDAD09B, 0x3F14B39A, 0x3F1AD8A3, 0x3FFC0667, 0x3F1C4630, 0x3F60FBF7, 0x4010CE49, 0x3F220BD1, 0x3FBE2C2C,
        0x4017065D, 0x3F2D8DE5, 0x40430579, 0x4022F4A2, 0x3F4C446E, 0x3DE78580, 0x4030850F, 0x3F5B4047, 0x3E081ED0, 0x40272CE6, 0x3F564D56, 0x3E5F1A90,
        0x402B249F, 0x3F62F5E0, 0x3EB49070, 0x4010AF07, 0x3F52BCD1, 0x3F01ACA7, 0x40001A12, 0x3F699117, 0x3F4F3E63, 0x400C7934, 0x3F6997B8, 0x3F84C47B,
        0x401A414F, 0x3F7AEE57, 0x3FD00072, 0x4016B6DF, 0x3F7DFBB2, 0x403A5D76, 0x40381148, 0x3F9E9735, 0x3E21D8E0, 0x403F03DC, 0x3FA33EF3, 0x3E2D2EC8,
        0x403C5E04, 0x3FA4A53B, 0x3E8C9C30, 0x4031D17D, 0x3F9F76C3, 0x3ECC6A48, 0x40458E79, 0x3FB6F2FE, 0x3F2A0CEC, 0x4022CA37, 0x3FA5AEB7, 0x3F6659C4,
        0x4015089D, 0x3FB24DB6, 0x3FA6FF69, 0x4020BA3C, 0x3FBBDA69, 0x3FE5AA05, 0x402ABF18, 0x3FC728BF, 0x4047D607, 0x4054B321, 0x4004BBA0, 0x3E762600,
        0x405812DB, 0x40064CDA, 0x3E7D4750, 0x40565796, 0x4006A8C5, 0x3EBB1C5C, 0x40579281, 0x4009E472, 0x3F0F7814, 0x405D90CB, 0x401028F1, 0x3F520410,
        0x4069A970, 0x401CAB14, 0x3FA2D581, 0x40663BBC, 0x402193C0, 0x3FE7E366, 0x404E0256, 0x40195E5E, 0x4014663A, 0x40646C3D, 0x402F5EF0, 0x407A1BA1,
        0x40877E16, 0x408C0484, 0x3EEC95A0, 0x40924B0E, 0x40972DD4, 0x3EFF7190, 0x40988ACA, 0x409D822C, 0x3F2088D0, 0x409FDD99, 0x40A4CD02, 0x3F61C430,
        0x409CC19B, 0x40A11C1B, 0x3FA282D8, 0x409D4916, 0x40A100B6, 0x3FE88308, 0x40A86E6A, 0x40AB5599, 0x4035FC70, 0x40B5CCC1, 0x40B771DE, 0x4089EB73,
        0x409C2C50, 0x409C2C4E, 0x409C2C53, 0x3C2F2EEA, 0x3C8D12C9, 0x3DC95005, 0x3E87BD05, 0x3EBDE6DC, 0x3FDD345C, 0x3F6AEA66, 0x3FEA58D8, 0x3F0B5BBD,
        0x3F079DF6, 0x3E101FB3, 0x3CAE11F8, 0x3FA4A06E, 0x3F49E243, 0x3F4169A4, 0x3C138836, 0x3ABCDC30, 0x3D7A9CFE, 0x3E5FD91B, 0x3E6E23A9, 0x3FA8DCDE,
        0x3F30828F, 0x3F96F865, 0x3EC30736, 0x3F179097, 0x3DF9DC0C, 0x403A0FAA, 0x3FA59F74, 0x3F11AB60, 0x3F1584AC, 0x3F4B3204, 0x400693DB, 0x3E8FEBF8,
        0x3E3D5F2E, 0x3E09D527, 0x3F83452B, 0x3F141D98, 0x3F4AA240, 0x3E8E1840, 0x3F228083, 0x3DAF8DE0, 0x400A5D98, 0x3FA7781E, 0x3ED2CB72, 0x3EDD632B,
        0x3F00B1AA, 0x3FA75F8D, 0x3E295534,
    ]
    static let gpu: [UInt32] = [
        0x00000000, 0x00000000, 0x00000000, 0x3D46A000, 0x3BAF0000, 0x3AA62000, 0x3EB9E000, 0x3D23C000, 0x3C1B6000, 0x3FC86000, 0x3E30A000, 0x3D278000,
        0x3CA70000, 0x3D694000, 0x3BB2A000, 0x3DB3C000, 0x3DB9C000, 0x3C1CE000, 0x3EE50000, 0x3E094000, 0x3C9E2000, 0x3FE4C000, 0x3E816000, 0x3D53C000,
        0x3E5E8000, 0x3F100000, 0x3D9C2000, 0x3E9EC000, 0x3F2FA000, 0x3D88A000, 0x3F260000, 0x3F2B8000, 0x3D90E000, 0x4022C000, 0x3F4B2000, 0x3DE6A000,
        0x3FA84000, 0x406AE000, 0x3EB3E000, 0x3FCEC000, 0x408AA000, 0x3ED4E000, 0x3FFBA000, 0x40892000, 0x3ED5A000, 0x40878000, 0x408C0000, 0x3EECA000,
        0x3B632000, 0x3A6E4000, 0x3D92C000, 0x3D4DE000, 0x3BC5A000, 0x3D8C0000, 0x3EC66000, 0x3D314000, 0x3DB70000, 0x3FB54000, 0x3E4C0000, 0x3E02E000,
        0x3D026000, 0x3DA2E000, 0x3DAC0000, 0x3DBB8000, 0x3DBB8000, 0x3DBB8000, 0x3EE7A000, 0x3E0AE000, 0x3DD88000, 0x4007C000, 0x3EA3E000, 0x3E19C000,
        0x3E630000, 0x3F17E000, 0x3E168000, 0x3E9C0000, 0x3F27E000, 0x3E252000, 0x3F2A6000, 0x3F2F0000, 0x3E354000, 0x4026C000, 0x3F550000, 0x3E5F2000,
        0x3FA0A000, 0x404FA000, 0x3F018000, 0x3FC82000, 0x40818000, 0x3F0C8000, 0x3FFEE000, 0x408BA000, 0x3EFE2000, 0x4098A000, 0x409DA000, 0x3F210000,
        0x3CDFE000, 0x3BF96000, 0x3F0DA000, 0x3DB8A000, 0x3C6B4000, 0x3F1A8000, 0x3EC96000, 0x3D414000, 0x3F08E000, 0x3FC9C000, 0x3E346000, 0x3EC5C000,
        0x3D5EA000, 0x3DB0C000, 0x3F0AE000, 0x3DF02000, 0x3DC8E000, 0x3F20C000, 0x3EF92000, 0x3E15C000, 0x3F202000, 0x3FF42000, 0x3E91A000, 0x3EF52000,
        0x3E600000, 0x3F0BE000, 0x3F13E000, 0x3EA06000, 0x3F240000, 0x3F2C0000, 0x3F304000, 0x3F304000, 0x3F304000, 0x40000000, 0x3F682000, 0x3F4DC000,
        0x3F93C000, 0x404A8000, 0x3F47A000, 0x3FB4A000, 0x40482000, 0x3F858000, 0x40086000, 0x4076A000, 0x3FB68000, 0x409D4000, 0x40A10000, 0x3FE78000,
        0x3DD3E000, 0x3CDE4000, 0x4008E000, 0x3E23C000, 0x3D136000, 0x401FC000, 0x3EDDE000, 0x3D8B6000, 0x40312000, 0x4005C000, 0x3E804000, 0x4035C000,
        0x3E13E000, 0x3DD68000, 0x3FF8A000, 0x3E4C2000, 0x3DFDC000, 0x400DA000, 0x3EFCE000, 0x3E298000, 0x4035A000, 0x40170000, 0x3EBDA000, 0x404B0000,
        0x3EAA0000, 0x3F0AA000, 0x404CA000, 0x3ED2C000, 0x3F190000, 0x40650000, 0x3F4F2000, 0x3F3E4000, 0x4023E000, 0x40168000, 0x3F7CC000, 0x403A4000,
        0x3F9CC000, 0x4043E000, 0x404EE000, 0x3FC68000, 0x406C0000, 0x4078E000, 0x401D6000, 0x4082A000, 0x40878000, 0x409C2000, 0x409C2000, 0x409C2000,
    ]
}

/// `python3 -I dataset/analysis/fit_youtube_lut_v2.py fixture . dataset/analysis/youtube-hlg-lut-v2.json`, pasted
/// as printed, plus `p3Limit`: `v10_joint_table.limit(nits, 'P3')` of the same 16 inputs (a python3 -I one-liner).
enum V2Fixture {
    // Generated by dataset/analysis/fit_youtube_lut_v2.py fixture from youtube-hlg-lut-v2 (offsetBlend tetrahedral, cap 30.0).
    // (input linear BT.2020 nits, SDR R'G'B' signal, expected output linear BT.2020 nits): the colour step at SDR white 203.30556 nits, then the Display P3 limit.
    static let lutV2ScaleColourStep: [(input: SIMD3<Double>, signal: SIMD3<Double>, expected: SIMD3<Double>)] = [
        (SIMD3<Double>(61.179173449544976, 103.52476009034589, 53.337322275159678), SIMD3<Double>(0.27600257275180384, 0.47645543268489104, 0.31674775665953325), SIMD3<Double>(62.101802411695388, 103.07969772814945, 54.338631772837147)),
        (SIMD3<Double>(94.919087808864873, 96.306690228226884, 31.093402641094059), SIMD3<Double>(0.45409351385681362, 0.45038236045061131, 0.21733798822378383), SIMD3<Double>(94.877747682076787, 96.294092468777833, 31.420575191071876)),
        (SIMD3<Double>(344.27558851091771, 78.078302858656869, 34.939337344252756), SIMD3<Double>(0.86282374023061559, 0.32457652703597262, 0.23845037186074386), SIMD3<Double>(328.89279090334117, 83.623026868664326, 39.690400627985632)),
        (SIMD3<Double>(85.307110831443339, 30.352697945314191, 22.630412584370966), SIMD3<Double>(0.50839442790796852, 0.22386199649666108, 0.20939021182015993), SIMD3<Double>(86.769126701760698, 29.836030165331312, 22.060921618030786)),
        (SIMD3<Double>(215.87667329028298, 459.71794529539841, 644.22741628080826), SIMD3<Double>(0.29574046485884947, 0.83016316701391657, 0.89299800722434552), SIMD3<Double>(227.44285074724061, 456.80598831954592, 626.28259354362979)),
        (SIMD3<Double>(1042.4077503798642, 1109.5975110910531, 218.51984195086899), SIMD3<Double>(0.96417387411120381, 0.97218480921111272, 0.48437364726461613), SIMD3<Double>(1036.9061837120341, 1105.9210338883704, 284.92647107494292)),
        (SIMD3<Double>(123.38490871847594, 315.13932273192779, 82.744083077390229), SIMD3<Double>(0.16809872728521974, 0.74869793179056832, 0.35744685796940168), SIMD3<Double>(126.74025298576505, 313.57203880207976, 85.79921908784722)),
        (SIMD3<Double>(278.2957425911693, 658.07901921717644, 734.8681930092298), SIMD3<Double>(0.2135344268066523, 0.90325160362480839, 0.91458066986573983), SIMD3<Double>(278.46544400949267, 658.0235399046212, 734.75072945642944)),
        (SIMD3<Double>(555.30811846726738, 279.2914527846587, 236.97034206960896), SIMD3<Double>(0.90942035074718186, 0.66200035251933009, 0.64268354431083474), SIMD3<Double>(485.06349112115146, 303.55149698708999, 270.78069003885537)),
        (SIMD3<Double>(370.63655347505738, 92.130226432324235, 349.94732801880133), SIMD3<Double>(0.86207802809365275, 0.35541048361266092, 0.78404473998723612), SIMD3<Double>(351.91286153688509, 101.11142138737229, 330.20809855228021)),
        (SIMD3<Double>(22.836974766137818, 41.722026948166913, 109.13340041882155), SIMD3<Double>(0.1020243548116965, 0.30443724901176827, 0.49626011430180467), SIMD3<Double>(22.354645356870297, 41.626587545465028, 112.3613237045966)),
        (SIMD3<Double>(351.60676766662198, 52.948581691088741, 15.643800636584851), SIMD3<Double>(0.88892398220727442, 0.19814792347775298, 0.11602659433032514), SIMD3<Double>(343.14747689230751, 56.063333213978154, 17.506433923152279)),
        (SIMD3<Double>(300, 5, 2), SIMD3<Double>(0.90000000000000002, 0.20000000000000001, 0.14999999999999999), SIMD3<Double>(268.36803192671471, 16.403767161849188, 11.746439749044143)),
        (SIMD3<Double>(4, 400, 6), SIMD3<Double>(0.20000000000000001, 0.84999999999999998, 0.29999999999999999), SIMD3<Double>(80.065735593079694, 364.21285104991927, 78.195923235289769)),
        (SIMD3<Double>(3, 8, 150), SIMD3<Double>(0.14999999999999999, 0.29999999999999999, 0.90000000000000002), SIMD3<Double>(6.7074948755337003, 11.446176272188969, 94.174259420795536)),
        (SIMD3<Double>(124.23633759377479, 124.23630032285858, 124.23636244105224), SIMD3<Double>(0.5, 0.5, 0.5), SIMD3<Double>(124.23633676560874, 124.2363007918122, 124.23636074811229)),
    ]
    static let lutV2OffsetsColourStep: [(input: SIMD3<Double>, signal: SIMD3<Double>, expected: SIMD3<Double>)] = [
        (SIMD3<Double>(61.179173449544976, 103.52476009034589, 53.337322275159678), SIMD3<Double>(0.27600257275180384, 0.47645543268489104, 0.31674775665953325), SIMD3<Double>(61.101121711394072, 103.64271194248985, 52.334503318307149)),
        (SIMD3<Double>(94.919087808864873, 96.306690228226884, 31.093402641094059), SIMD3<Double>(0.45409351385681362, 0.45038236045061131, 0.21733798822378383), SIMD3<Double>(95.06965781288271, 96.339709227827584, 30.048855899361396)),
        (SIMD3<Double>(344.27558851091771, 78.078302858656869, 34.939337344252756), SIMD3<Double>(0.86282374023061559, 0.32457652703597262, 0.23845037186074386), SIMD3<Double>(327.34100112571133, 84.280218997279974, 39.050921899181823)),
        (SIMD3<Double>(85.307110831443339, 30.352697945314191, 22.630412584370966), SIMD3<Double>(0.50839442790796852, 0.22386199649666108, 0.20939021182015993), SIMD3<Double>(87.686130562817624, 29.569142113326052, 21.0500141131389)),
        (SIMD3<Double>(215.87667329028298, 459.71794529539841, 644.22741628080826), SIMD3<Double>(0.29574046485884947, 0.83016316701391657, 0.89299800722434552), SIMD3<Double>(223.779021757424, 461.47811162209706, 589.09521203427221)),
        (SIMD3<Double>(1042.4077503798642, 1109.5975110910531, 218.51984195086899), SIMD3<Double>(0.96417387411120381, 0.97218480921111272, 0.48437364726461613), SIMD3<Double>(1037.2754638888239, 1105.8069384339778, 284.59505143979663)),
        (SIMD3<Double>(123.38490871847594, 315.13932273192779, 82.744083077390229), SIMD3<Double>(0.16809872728521974, 0.74869793179056832, 0.35744685796940168), SIMD3<Double>(120.73102018799501, 315.80190782555076, 86.925260539127891)),
        (SIMD3<Double>(278.2957425911693, 658.07901921717644, 734.8681930092298), SIMD3<Double>(0.2135344268066523, 0.90325160362480839, 0.91458066986573983), SIMD3<Double>(279.96010496859094, 659.47176918354069, 711.57118670663931)),
        (SIMD3<Double>(555.30811846726738, 279.2914527846587, 236.97034206960896), SIMD3<Double>(0.90942035074718186, 0.66200035251933009, 0.64268354431083474), SIMD3<Double>(480.09964382528614, 305.36402133978686, 272.04732028329499)),
        (SIMD3<Double>(370.63655347505738, 92.130226432324235, 349.94732801880133), SIMD3<Double>(0.86207802809365275, 0.35541048361266092, 0.78404473998723612), SIMD3<Double>(349.39648323189374, 99.814144292303013, 356.18797125343065)),
        (SIMD3<Double>(22.836974766137818, 41.722026948166913, 109.13340041882155), SIMD3<Double>(0.1020243548116965, 0.30443724901176827, 0.49626011430180467), SIMD3<Double>(22.693807305068944, 41.245172025141123, 115.21970277690384)),
        (SIMD3<Double>(351.60676766662198, 52.948581691088741, 15.643800636584851), SIMD3<Double>(0.88892398220727442, 0.19814792347775298, 0.11602659433032514), SIMD3<Double>(342.77091793981953, 56.389309679724335, 15.447580517463702)),
        (SIMD3<Double>(300, 5, 2), SIMD3<Double>(0.90000000000000002, 0.20000000000000001, 0.14999999999999999), SIMD3<Double>(268.25708791331834, 16.402020555814786, 12.257893226456503)),
        (SIMD3<Double>(4, 400, 6), SIMD3<Double>(0.20000000000000001, 0.84999999999999998, 0.29999999999999999), SIMD3<Double>(80.20142693477294, 363.69066880446888, 83.565121328925599)),
        (SIMD3<Double>(3, 8, 150), SIMD3<Double>(0.14999999999999999, 0.29999999999999999, 0.90000000000000002), SIMD3<Double>(6.6702610459793181, 11.589463562894553, 92.70094650217078)),
        (SIMD3<Double>(124.23633759377479, 124.23630032285858, 124.23636244105224), SIMD3<Double>(0.5, 0.5, 0.5), SIMD3<Double>(124.23633759378637, 124.23630032285442, 124.23636244104834)),
    ]
    // v10_joint_table.limit(input nits, 'P3'), linear BT.2020 nits, one per fixture row.
    static let p3Limit: [SIMD3<Double>] = [
        SIMD3<Double>(61.17917344954499, 103.52476009034591, 53.337322275159678),
        SIMD3<Double>(94.919087808864901, 96.306690228226898, 31.093402641094066),
        SIMD3<Double>(344.27558851091777, 78.078302858656883, 34.939337344252756),
        SIMD3<Double>(85.307110831443353, 30.352697945314194, 22.630412584370966),
        SIMD3<Double>(215.87667329028304, 459.71794529539841, 644.22741628080826),
        SIMD3<Double>(1042.4077503798644, 1109.5975110910533, 218.51984195086902),
        SIMD3<Double>(123.38490871847598, 315.13932273192785, 82.744083077390229),
        SIMD3<Double>(278.29574259116936, 658.07901921717644, 734.8681930092298),
        SIMD3<Double>(555.30811846726749, 279.29145278465876, 236.97034206960896),
        SIMD3<Double>(370.6365534750575, 92.130226432324235, 349.94732801880133),
        SIMD3<Double>(22.836974766137821, 41.722026948166913, 109.13340041882155),
        SIMD3<Double>(351.60676766662203, 52.948581691088734, 15.643800636584857),
        SIMD3<Double>(267.91415554858406, 16.396621726988414, 13.838816298294219),
        SIMD3<Double>(80.151368735320929, 363.88330823648334, 81.584358328761112),
        SIMD3<Double>(6.9937883624956694, 10.344430397955994, 105.50266420502913),
        SIMD3<Double>(124.23633759377482, 124.2363003228586, 124.23636244105224),
    ]
}
