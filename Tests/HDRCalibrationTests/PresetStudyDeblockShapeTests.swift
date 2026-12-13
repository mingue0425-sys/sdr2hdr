import Foundation
import XCTest
import HDRCore
@testable import HDRCalibration

/// The spatial deblock knobs travel from a configuration through
/// `PresetStudyShape` and `CalibrationParameters` back to a configuration,
/// and a shape without them encodes exactly as before.
final class PresetStudyDeblockShapeTests: XCTestCase {
    func testDefaultPresetCarriesNoDeblockFields() throws {
        let shape = PresetStudyShape(preset: .calibratedV10YouTube)
        XCTAssertNil(shape.sdrDeblockStrength)
        XCTAssertNil(shape.sdrDeblockMaxLevel)
        XCTAssertNil(shape.sdrDeblockRangeCodes)
        XCTAssertNil(shape.sdrDeblockClampCodes)
        XCTAssertNil(shape.sdrDeblockGradientGate)
        let json = String(decoding: try JSONEncoder().encode(shape), as: UTF8.self)
        XCTAssertFalse(json.contains("sdrDeblock"))
        let parameters = shape.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(parameters), as: UTF8.self).contains("sdrDeblock"))
        let configuration = try parameters.configuration()
        XCTAssertEqual(configuration.sdrDeblockStrength, 0)
        XCTAssertEqual(configuration.sdrDeblockMaxLevel, 128)
    }

    func testSpatialDeblockRoundTrips() throws {
        var preset = HDRConfiguration.calibratedV10YouTube
        preset.sdrDeblockStrength = 1
        preset.sdrDeblockMaxLevel = 64
        preset.sdrDeblockRangeCodes = 1
        preset.sdrDeblockClampCodes = 0.5
        preset.sdrDeblockGradientGate = false
        let shape = PresetStudyShape(preset: preset)
        XCTAssertEqual(shape.sdrDeblockStrength, 1)
        XCTAssertEqual(shape.sdrDeblockMaxLevel, 64)
        XCTAssertNil(shape.sdrDeblockRangeCodes)            // the default, omitted
        XCTAssertEqual(shape.sdrDeblockClampCodes, 0.5)
        XCTAssertEqual(shape.sdrDeblockGradientGate, false)
        let decoded = try JSONDecoder().decode(PresetStudyShape.self, from: JSONEncoder().encode(shape))
        XCTAssertEqual(decoded, shape)
        let configuration = try decoded.parameters(paperWhiteNits: PresetStudy.scoringPaperWhiteNits, decode: PresetStudy.decode)
            .configuration()
        XCTAssertEqual(configuration.sdrDeblockStrength, 1)
        XCTAssertEqual(configuration.sdrDeblockMaxLevel, 64)
        XCTAssertEqual(configuration.sdrDeblockRangeCodes, 1)
        XCTAssertEqual(configuration.sdrDeblockClampCodes, 0.5)
        XCTAssertFalse(configuration.sdrDeblockGradientGate)
        XCTAssertFalse(configuration.sdrDeblockTemporal)
    }

    /// A candidate file written before these fields (results/youtube-lut-v2/selected.json's keys) still decodes.
    func testOldShapeJSONDecodes() throws {
        let json = #"{"chromaTrim":1,"contrastStrength":0.29,"highlightStrength":0.03,"masteringHeadroom":1.18,"outputLevel":6.9,"peakRatio":5.5,"saturationCompensation":0.17,"shadowProtection":0.5,"temporalStability":0.81,"toneTrim":1,"trimTable":"lut-v2-offsets"}"#
        let shape = try JSONDecoder().decode(PresetStudyShape.self, from: Data(json.utf8))
        XCTAssertNil(shape.sdrDeblockStrength)
        XCTAssertNil(shape.sdrDeblockGradientGate)
    }
}
