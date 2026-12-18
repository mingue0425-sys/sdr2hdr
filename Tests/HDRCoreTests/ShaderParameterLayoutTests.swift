import Foundation
import Metal
import XCTest
@testable import HDRCore

/// SDRToHDR.metal declares the structs that Swift hands to the GPU byte for byte
/// (`HDRShaderParameters` through setBytes, `HDRDebugStatsStorage` through a shared
/// buffer). Both sides are written by hand, so these tests read the Metal source,
/// compare field names, order and types with the Swift struct, and let the Metal
/// compiler report where each field actually sits.
final class ShaderParameterLayoutTests: XCTestCase {
    struct MetalField: Equatable {
        let type: String
        let name: String
    }

    struct SwiftField {
        let name: String
        let metalType: String
        /// The 32-bit word this field reads from the patterned bytes (see `swiftFields`).
        let word: UInt32
    }

    /// Normal floats only: the GPU may flush denormals and quiet NaNs.
    static let patternBase: UInt32 = 0x3F80_0000

    static let shaderURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/HDRCore/Shaders/SDRToHDR.metal")

    func testShaderParametersMatchMetalLayout() throws {
        let shader = try String(contentsOf: Self.shaderURL, encoding: .utf8)
        let source = try Self.structSource("SDRToHDRParameters", in: shader)
        let problems = try Self.layoutProblems(
            metalStruct: "SDRToHDRParameters",
            metalSource: source,
            swiftType: HDRShaderParameters.self,
            echoFields: true
        )
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
    }

    func testDebugStatsMatchMetalLayout() throws {
        let shader = try String(contentsOf: Self.shaderURL, encoding: .utf8)
        let source = try Self.structSource("HDRDebugStats", in: shader)
        let problems = try Self.layoutProblems(
            metalStruct: "HDRDebugStats",
            metalSource: source,
            swiftType: HDRDebugStatsStorage.self,
            echoFields: false
        )
        XCTAssertEqual(problems, [], problems.joined(separator: "\n"))
    }

    /// The check must catch the drift it exists for: two fields of the same size
    /// swapped on one side keep every offset and the total size unchanged.
    func testLayoutCheckCatchesSwappedFields() throws {
        let shader = try String(contentsOf: Self.shaderURL, encoding: .utf8)
        let source = try Self.structSource("SDRToHDRParameters", in: shader)
        let swapped = source
            .replacingOccurrences(of: "float yOffset;", with: "float @@SWAP@@;")
            .replacingOccurrences(of: "float yScale;", with: "float yOffset;")
            .replacingOccurrences(of: "float @@SWAP@@;", with: "float yScale;")
        XCTAssertNotEqual(swapped, source)
        let problems = try Self.layoutProblems(
            metalStruct: "SDRToHDRParameters",
            metalSource: swapped,
            swiftType: HDRShaderParameters.self,
            echoFields: true
        )
        XCTAssertFalse(problems.isEmpty, "a swapped pair of float fields went unnoticed")

        let dropped = source.replacingOccurrences(of: "    int sdrDeblockTemporal;\n", with: "")
        XCTAssertNotEqual(dropped, source)
        let droppedProblems = try Self.layoutProblems(
            metalStruct: "SDRToHDRParameters",
            metalSource: dropped,
            swiftType: HDRShaderParameters.self,
            echoFields: true
        )
        XCTAssertFalse(droppedProblems.isEmpty, "a field missing on the Metal side went unnoticed")
    }

    // MARK: - Metal side

    /// The text `struct <name> { ... };` from the shader source.
    static func structSource(_ name: String, in shader: String) throws -> String {
        guard let start = shader.range(of: "struct \(name) {"),
              let end = shader.range(of: "};", range: start.upperBound..<shader.endIndex) else {
            throw XCTSkip("struct \(name) not found in SDRToHDR.metal")
        }
        return String(shader[start.lowerBound..<end.upperBound])
    }

    /// Fields of a struct body made of plain `<type> <name>;` declarations.
    /// Anything else (arrays, several names per line, nested types) is reported
    /// so this parser gets extended instead of silently skipping a field.
    static func metalFields(of source: String) -> (fields: [MetalField], problems: [String]) {
        guard let open = source.firstIndex(of: "{"), let close = source.lastIndex(of: "}") else {
            return ([], ["no struct body"])
        }
        var body = String(source[source.index(after: open)..<close])
        while let start = body.range(of: "/*"), let end = body.range(of: "*/", range: start.upperBound..<body.endIndex) {
            body.removeSubrange(start.lowerBound..<end.upperBound)
        }
        let code = body
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                if let comment = line.range(of: "//") { return line[..<comment.lowerBound] }
                return line
            }
            .joined(separator: "\n")
        var fields: [MetalField] = []
        var problems: [String] = []
        for declaration in code.split(separator: ";") {
            let words = declaration.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" })
            if words.isEmpty { continue }
            let isIdentifier: (Substring) -> Bool = { word in
                word.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            }
            guard words.count == 2, isIdentifier(words[0]), isIdentifier(words[1]) else {
                problems.append("unsupported Metal declaration: \(words.joined(separator: " "))")
                continue
            }
            fields.append(MetalField(type: String(words[0]), name: String(words[1])))
        }
        return (fields, problems)
    }

    /// Compiles the struct with a probe kernel. Output word 0 is
    /// `sizeof(<struct>)`; with `echoFields`, word 1 + i is field i of the bytes
    /// passed in, read by name on the GPU.
    static func runProbe(
        metalStruct: String,
        metalSource: String,
        fields: [MetalField],
        echoFields: Bool,
        bytes: [UInt8]
    ) throws -> [UInt32] {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("no Metal device")
        }
        let echoes = echoFields
            ? fields.enumerated().map { "    out[\($0.offset + 1)] = as_type<uint>(p.\($0.element.name));" }
            : []
        let kernel = """
        #include <metal_stdlib>
        using namespace metal;

        \(metalSource)

        kernel void layout_probe(constant \(metalStruct)& p [[buffer(0)]],
                                 device uint* out [[buffer(1)]],
                                 uint tid [[thread_position_in_grid]]) {
            if (tid != 0) { return; }
            out[0] = uint(sizeof(\(metalStruct)));
        \(echoes.joined(separator: "\n"))
        }
        """
        let library = try device.makeLibrary(source: kernel, options: nil)
        guard let function = library.makeFunction(name: "layout_probe") else {
            throw NSError(domain: "ShaderParameterLayoutTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "layout_probe missing"])
        }
        let pipeline = try device.makeComputePipelineState(function: function)
        let wordCount = 1 + (echoFields ? fields.count : 0)
        guard let queue = device.makeCommandQueue(),
              let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder(),
              let input = device.makeBuffer(bytes: bytes, length: bytes.count, options: .storageModeShared),
              let output = device.makeBuffer(length: wordCount * 4, options: .storageModeShared) else {
            throw NSError(domain: "ShaderParameterLayoutTests", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "could not create probe resources"])
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input, offset: 0, index: 0)
        encoder.setBuffer(output, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error { throw error }
        let words = output.contents().assumingMemoryBound(to: UInt32.self)
        return (0..<wordCount).map { words[$0] }
    }

    // MARK: - Swift side

    /// Fills a value of `T` with word i = patternBase + i and reads every stored
    /// property back through Mirror, so each field's offset comes from the real
    /// Swift layout rather than from an assumption about it.
    static func swiftFields<T>(_ type: T.Type) -> (fields: [SwiftField], bytes: [UInt8], problems: [String]) {
        let stride = MemoryLayout<T>.stride
        guard stride % 4 == 0 else {
            return ([], [], ["\(T.self) stride \(stride) is not a multiple of 4"])
        }
        var bytes = [UInt8](repeating: 0, count: stride)
        for index in 0..<(stride / 4) {
            let word = patternBase + UInt32(index)
            for byte in 0..<4 {
                bytes[index * 4 + byte] = UInt8(truncatingIfNeeded: word >> (8 * UInt32(byte)))
            }
        }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: T.self) }
        var fields: [SwiftField] = []
        var problems: [String] = []
        for child in Mirror(reflecting: value).children {
            let name = child.label ?? "?"
            switch child.value {
            case let float as Float:
                fields.append(SwiftField(name: name, metalType: "float", word: float.bitPattern))
            case let unsigned as UInt32:
                fields.append(SwiftField(name: name, metalType: "uint", word: unsigned))
            case let signed as Int32:
                fields.append(SwiftField(name: name, metalType: "int", word: UInt32(bitPattern: signed)))
            default:
                problems.append("\(T.self).\(name): unsupported Swift type \(Swift.type(of: child.value))")
            }
        }
        return (fields, bytes, problems)
    }

    // MARK: - Comparison

    static func layoutProblems<T>(
        metalStruct: String,
        metalSource: String,
        swiftType: T.Type,
        echoFields: Bool
    ) throws -> [String] {
        let metal = metalFields(of: metalSource)
        let swift = swiftFields(swiftType)
        var problems = metal.problems + swift.problems

        let metalNames = metal.fields.map(\.name)
        let swiftNames = swift.fields.map(\.name)
        if metalNames != swiftNames {
            if let first = zip(metalNames, swiftNames).enumerated().first(where: { $0.element.0 != $0.element.1 }) {
                problems.append("field \(first.offset): Metal \(metalStruct).\(first.element.0) vs Swift \(T.self).\(first.element.1)")
            }
            if metalNames.count != swiftNames.count {
                problems.append("Metal \(metalStruct) has \(metalNames.count) fields, Swift \(T.self) has \(swiftNames.count)")
            }
            problems.append("Metal only: \(Set(metalNames).subtracting(swiftNames).sorted()); Swift only: \(Set(swiftNames).subtracting(metalNames).sorted())")
        }
        for (metalField, swiftField) in zip(metal.fields, swift.fields) where metalField.name == swiftField.name {
            let metalType = metalField.type == "atomic_uint" ? "uint" : metalField.type
            if metalType != swiftField.metalType {
                problems.append("\(metalField.name): Metal \(metalField.type) vs Swift \(swiftField.metalType)")
            }
        }

        let output = try runProbe(
            metalStruct: metalStruct,
            metalSource: metalSource,
            fields: metal.fields,
            echoFields: echoFields,
            bytes: swift.bytes
        )
        if Int(output[0]) != MemoryLayout<T>.stride {
            problems.append("sizeof(\(metalStruct)) = \(output[0]), MemoryLayout<\(T.self)>.stride = \(MemoryLayout<T>.stride)")
        }
        if echoFields {
            let swiftWords = Dictionary(swift.fields.map { ($0.name, $0.word) }, uniquingKeysWith: { first, _ in first })
            for (index, field) in metal.fields.enumerated() {
                guard let expected = swiftWords[field.name] else { continue }
                let actual = output[index + 1]
                if actual != expected {
                    problems.append("\(field.name): GPU reads byte offset \(Int(actual &- patternBase) * 4), Swift writes it at \(Int(expected &- patternBase) * 4)")
                }
            }
        }
        return problems
    }
}
