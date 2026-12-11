import Foundation
import Metal

/// Loads a package's Metal library from whichever layout SwiftPM produced.
///
/// * Named `<name>.metallib`: an explicitly precompiled library.
/// * `default.metallib`: what SwiftPM's build system emits for `.process`
///   shader resources when the Metal Toolchain is installed. The `.metal`
///   sources are then not bundled.
/// * `<name>.metal`: raw sources, compiled at runtime. The native build
///   system copies these when no offline toolchain is used. A source may
///   pull in a sibling resource with a quoted `#include "file"` line (the
///   offline compiler finds it next to the shader); `expandIncludes` inlines
///   it here, since `makeLibrary(source:)` has no file system to search.
///
/// A precompiled library is accepted only if it exposes every required
/// function, so an unrelated `default.metallib` can never be used.
public enum HDRMetalLibraryLoader {
    public enum Origin: String, Equatable, Sendable {
        case namedMetallib = "named-metallib"
        case defaultMetallib = "default-metallib"
        case runtimeSource = "runtime-source"
    }

    public enum Failure: Error, Equatable, LocalizedError {
        case sourceMissing
        case sourceReadFailed(String)
        case compilationFailed(String)

        public var errorDescription: String? {
            switch self {
            case .sourceMissing:
                return "No usable precompiled Metal library or shader source is bundled"
            case .sourceReadFailed(let reason):
                return "Metal shader source could not be read: \(reason)"
            case .compilationFailed(let reason):
                return "Metal shader source failed to compile: \(reason)"
            }
        }
    }

    public static func load(
        device: MTLDevice,
        bundle: Bundle,
        name: String,
        requiredFunctions: [String]
    ) throws -> (library: MTLLibrary, origin: Origin) {
        func complete(_ library: MTLLibrary) -> Bool {
            let available = Set(library.functionNames)
            return requiredFunctions.allSatisfy(available.contains)
        }
        let precompiled: [(String, Origin)] = [(name, .namedMetallib), ("default", .defaultMetallib)]
        for (resource, origin) in precompiled {
            guard let url = bundle.url(forResource: resource, withExtension: "metallib"),
                  let library = try? device.makeLibrary(URL: url),
                  complete(library) else { continue }
            return (library, origin)
        }
        guard let sourceURL = bundle.url(forResource: name, withExtension: "metal") else {
            throw Failure.sourceMissing
        }
        let source: String
        do {
            source = try expandIncludes(
                try String(contentsOf: sourceURL, encoding: .utf8),
                resolve: { file in try includedResource(file, bundle: bundle) }
            )
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.sourceReadFailed(String(describing: error))
        }
        do {
            return (try device.makeLibrary(source: source, options: nil), .runtimeSource)
        } catch {
            throw Failure.compilationFailed(String(describing: error))
        }
    }

    /// Replaces every line that holds only a quoted include (`#include "file"`,
    /// optionally followed by a `//` comment) with that file's text, so the
    /// runtime compiler sees one translation unit, exactly what the offline
    /// compiler sees after preprocessing. One trailing newline of the included
    /// file is dropped: a file that ends in a newline takes precisely the
    /// include line's place, so splitting a block out of a shader into an
    /// included file leaves the expanded source byte for byte as it was.
    /// Angle-bracket includes (`<metal_stdlib>`) and sources without quoted
    /// includes are returned unchanged. Twin: `expand_includes` in
    /// dataset/analysis/emit_youtube_lut.py.
    public static func expandIncludes(
        _ source: String,
        resolve: (String) throws -> String,
        depth: Int = 0
    ) throws -> String {
        guard depth <= 8 else { throw Failure.sourceReadFailed("#include nests deeper than 8") }
        var lines = source.components(separatedBy: "\n")
        var changed = false
        for index in lines.indices {
            guard let file = includedFileName(lines[index]) else { continue }
            var text = try resolve(file)
            if text.hasSuffix("\n") { text.removeLast() }
            lines[index] = try expandIncludes(text, resolve: resolve, depth: depth + 1)
            changed = true
        }
        return changed ? lines.joined(separator: "\n") : source
    }

    /// The file named by a line of the form `#include "file" // comment`, or nil.
    /// Names with a path separator are refused, since bundle resources are flat.
    static func includedFileName(_ line: String) -> String? {
        var rest: Substring = Substring(line).drop { $0 == " " || $0 == "\t" }
        guard rest.first == "#" else { return nil }
        rest = rest.dropFirst().drop { $0 == " " || $0 == "\t" }
        guard rest.hasPrefix("include") else { return nil }
        rest = rest.dropFirst("include".count).drop { $0 == " " || $0 == "\t" }
        guard rest.first == "\"" else { return nil }
        rest = rest.dropFirst()
        guard let close = rest.firstIndex(of: "\"") else { return nil }
        let name = String(rest[..<close])
        guard !name.isEmpty, !name.contains("/"), !name.contains("\\") else { return nil }
        let tail: Substring = rest[rest.index(after: close)...].drop { $0 == " " || $0 == "\t" }
        guard tail.isEmpty || tail.hasPrefix("//") else { return nil }
        return name
    }

    private static func includedResource(_ file: String, bundle: Bundle) throws -> String {
        let url = URL(fileURLWithPath: file)
        let ext = url.pathExtension
        let base = ext.isEmpty ? file : url.deletingPathExtension().lastPathComponent
        guard let resource = bundle.url(forResource: base, withExtension: ext.isEmpty ? nil : ext) else {
            throw Failure.sourceReadFailed("#include \"\(file)\" is not bundled next to the shader")
        }
        do {
            return try String(contentsOf: resource, encoding: .utf8)
        } catch {
            throw Failure.sourceReadFailed("#include \"\(file)\": \(error)")
        }
    }
}
