import Foundation
import XCTest
@testable import HDRCore

/// The youtube-hlg-lut tables live in Shaders/SDRToHDRTables.metalinc (written by
/// dataset/analysis/emit_youtube_lut.py), which SDRToHDR.metal includes. The Metal
/// copies must equal the Swift twins bit for bit, and the shader inlined with
/// HDRMetalLibraryLoader.expandIncludes must define each table exactly once.
final class YouTubeTrimLUTTablesTests: XCTestCase {
    private static let shaders = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/HDRCore/Shaders")

    private static func read(_ name: String) throws -> String {
        try String(contentsOf: shaders.appendingPathComponent(name), encoding: .utf8)
    }

    /// The (x, y) literals of `constant float2 name[count] = { ... };`.
    private static func table(_ name: String, in source: String) throws -> [SIMD2<Float>] {
        let start = try XCTUnwrap(source.range(of: "constant float2 \(name)["), "\(name) missing")
        let open = try XCTUnwrap(source.range(of: "= {", range: start.upperBound..<source.endIndex))
        let close = try XCTUnwrap(source.range(of: "};", range: open.upperBound..<source.endIndex))
        var values: [SIMD2<Float>] = []
        for item in source[open.upperBound..<close.lowerBound].components(separatedBy: "float2(").dropFirst() {
            let inside = try XCTUnwrap(item.split(separator: ")").first)
            let parts = inside.components(separatedBy: ", ").map { part -> Float? in
                let trimmed = part.trimmingCharacters(in: .whitespaces)
                return Float(trimmed.hasSuffix("f") ? String(trimmed.dropLast()) : trimmed)
            }
            XCTAssertEqual(parts.count, 2, "\(name): \(inside)")
            values.append(SIMD2(try XCTUnwrap(parts[0]), try XCTUnwrap(parts[1])))
        }
        return values
    }

    func testMetalTablesEqualTheSwiftTwinsBitForBit() throws {
        let tables = try Self.read("SDRToHDRTables.metalinc")
        let twins: [(String, [SIMD2<Float>])] = [
            ("kYouTubeTrimLUT", HDRColorMath.youtubeTrimLUT),
            ("kYouTubeTrimLUTV2Chroma709", HDRColorMath.youtubeTrimLUTV2Chroma709),
            ("kYouTubeTrimLUTV2Scale", HDRColorMath.youtubeTrimLUTV2Scale),
            ("kYouTubeTrimLUTV2Offsets", HDRColorMath.youtubeTrimLUTV2Offsets)
        ]
        for (name, swift) in twins {
            let metal = try Self.table(name, in: tables)
            XCTAssertEqual(metal.count, 4913, name)
            XCTAssertEqual(metal.count, swift.count, name)
            let mismatches = zip(metal, swift).filter {
                $0.0.x.bitPattern != $0.1.x.bitPattern || $0.0.y.bitPattern != $0.1.y.bitPattern
            }
            XCTAssertTrue(mismatches.isEmpty, "\(name): \(mismatches.count) knots differ from the Swift twin")
        }
    }

    func testExpandedShaderDefinesEachTableOnce() throws {
        let shader = try Self.read("SDRToHDR.metal")
        let expanded = try HDRMetalLibraryLoader.expandIncludes(shader, resolve: { name in try Self.read(name) })
        for name in ["kYouTubeTrimLUT", "kYouTubeTrimLUTV2Chroma709", "kYouTubeTrimLUTV2Scale", "kYouTubeTrimLUTV2Offsets"] {
            XCTAssertEqual(expanded.components(separatedBy: "constant float2 \(name)[4913]").count, 2, name)
            XCTAssertFalse(shader.contains("constant float2 \(name)["), "\(name) is back in SDRToHDR.metal")
        }
        XCTAssertFalse(expanded.split(separator: "\n").contains { HDRMetalLibraryLoader.includedFileName(String($0)) != nil })
        // The tables come before their first reader.
        let defined = try XCTUnwrap(expanded.range(of: "constant float2 kYouTubeTrimLUT[4913]"))
        let used = try XCTUnwrap(expanded.range(of: "inline float2 youtubeTrimLUTSample("))
        XCTAssertLessThan(defined.lowerBound, used.lowerBound)
    }
}
