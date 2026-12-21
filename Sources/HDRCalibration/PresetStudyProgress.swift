import Foundation

/// A long `preset-study` phase's finished units, one JSON line each, so a
/// restarted run skips them (`--resume`).
///
/// The first line is the `Header`; every later line is `{"key": …, "value": …}`.
/// A resumed file must carry the same header (manifest hash, options), else it
/// is refused rather than overwritten. A process killed mid-write leaves a
/// partial last line: it is dropped and cut from the file before the next
/// append. A later line with the same key replaces an earlier one.
public struct PresetStudyProgress {
    public struct Header: Codable, Equatable, Sendable {
        public var phase: String
        public var manifestSHA256: String
        public var fingerprint: [String: String]

        public init(phase: String, manifestSHA256: String, fingerprint: [String: String]) {
            self.phase = phase
            self.manifestSHA256 = manifestSHA256
            self.fingerprint = fingerprint
        }
    }

    private struct Key: Decodable { var key: String }
    private struct Entry<T: Decodable>: Decodable { var key: String; var value: T }
    private struct Line<T: Encodable>: Encodable { var key: String; var value: T }

    public let url: URL
    public let header: Header
    /// The raw JSON line of each key's latest entry, decoded on demand.
    private var lines: [String: Data] = [:]

    /// New file: writes the header line. Existing file: throws unless `resume`; with `resume`, throws when the
    /// header differs (naming the differing keys). A last line that does not decode is dropped.
    public init(url: URL, header: Header, resume: Bool) throws {
        self.url = url
        self.header = header
        guard FileManager.default.fileExists(atPath: url.path) else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = try Self.encoder().encode(header)
            data.append(0x0A)
            try data.write(to: url)
            return
        }
        guard resume else {
            throw CalibrationError.incompleteEvaluation(
                "progress file \(url.path) exists; rerun with --resume to continue it, or move it away to start over")
        }
        let data = try Data(contentsOf: url)
        var parts = data.split(separator: 0x0A, omittingEmptySubsequences: false).map { Data($0) }
        if parts.last?.isEmpty == true { parts.removeLast() }
        guard let first = parts.first, let found = try? Self.decoder().decode(Header.self, from: first) else {
            throw CalibrationError.incompleteEvaluation("progress file \(url.path) has no readable header; refusing to resume it")
        }
        let differing = Self.differingKeys(found, header)
        guard differing.isEmpty else {
            throw CalibrationError.incompleteEvaluation(
                "progress file \(url.path) was written with another \(differing.joined(separator: ", ")); refusing to resume it")
        }
        var keptLength = first.count + 1
        for (index, line) in parts.enumerated().dropFirst() {
            guard let key = try? Self.decoder().decode(Key.self, from: line).key else {
                guard index == parts.count - 1 else {
                    throw CalibrationError.incompleteEvaluation("progress file \(url.path): line \(index + 1) does not decode")
                }
                Self.log("progress \(url.lastPathComponent): dropping a partial last line")
                break
            }
            lines[key] = line
            keptLength += line.count + 1
        }
        // Cut a partial last line, and end the file on a newline, so the
        // next append starts a line of its own.
        if keptLength != data.count {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            if keptLength > data.count {
                try handle.seekToEnd()
                try handle.write(contentsOf: Data([0x0A]))
            } else {
                try handle.truncate(atOffset: UInt64(keptLength))
            }
            try handle.synchronize()
        }
    }

    /// Nil when `key` is absent or its line does not decode as `T`; `decodedValue` tells the two apart.
    public func value<T: Decodable>(_ type: T.Type, key: String) -> T? {
        (try? decodedValue(type, key: key)) ?? nil
    }

    /// Nil when `key` is absent; throws when its recorded line does not decode as `T`.
    public func decodedValue<T: Decodable>(_ type: T.Type, key: String) throws -> T? {
        guard let line = lines[key] else { return nil }
        do {
            return try Self.decoder().decode(Entry<T>.self, from: line).value
        } catch {
            throw CalibrationError.incompleteEvaluation(
                "progress file \(url.path): the recorded value of \(key) does not decode as \(T.self) (\(error)); refusing to redo it")
        }
    }

    public func contains(_ key: String) -> Bool { lines[key] != nil }

    /// One line `{"key": …, "value": …}`, then `FileHandle.synchronize()`.
    public mutating func append<T: Encodable>(key: String, _ value: T) throws {
        let line = try Self.encoder().encode(Line(key: key, value: value))
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line + Data([0x0A]))
        try handle.synchronize()
        lines[key] = line
    }

    public static func rowKey(split: String, id: String) -> String { "row/\(split)/\(id)" }

    static func differingKeys(_ found: Header, _ expected: Header) -> [String] {
        var keys: [String] = []
        if found.phase != expected.phase { keys.append("phase") }
        if found.manifestSHA256 != expected.manifestSHA256 { keys.append("manifestSHA256") }
        for key in Set(found.fingerprint.keys).union(expected.fingerprint.keys).sorted()
        where found.fingerprint[key] != expected.fingerprint[key] {
            keys.append("fingerprint.\(key)")
        }
        return keys
    }

    /// One line per value (no pretty printing), non-finite numbers as
    /// strings as in `PresetStudy.write(_:to:)`.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return decoder
    }

    private static func log(_ message: String) { PresetStudy.log(message) }
}
