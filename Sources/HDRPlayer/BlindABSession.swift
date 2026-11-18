import Foundation

/// The two presets of a blind comparison (`--blind-ab FIRST,SECOND`), in
/// command-line order. The order says nothing about which one is "A".
public struct BlindABPair: Equatable, Sendable {
    public var first: String
    public var second: String

    public init(first: String, second: String) {
        self.first = first
        self.second = second
    }
}

/// A blind A/B comparison between two presets. The seed decides which preset
/// is "A"; only "A" and "B" are ever shown, and the verdict log carries no
/// preset name. `finish()` writes the assignment next to the log.
public struct BlindABSession: Sendable {
    public enum Verdict: String, Codable, Sendable {
        case aBetter = "A", bBetter = "B", same
    }

    private let presetA: String
    private let presetB: String
    private let seed: UInt64
    private let now: @Sendable () -> Date
    private let startedAt: Date
    private var showsB = false
    private var counts: [Verdict: Int] = [:]
    /// The JSON-Lines verdict log (no preset names).
    public let logURL: URL
    /// The file `finish()` writes: the assignment and the summary.
    public let assignmentURL: URL
    /// Written when the session starts, so a crash or force quit cannot lose
    /// the assignment: base64 of `{"first","second","seed"}` with the presets
    /// in command-line order (already visible in `ps`). The assignment itself
    /// is not stored; `unseal(_:)` recomputes it from the seed with `swaps`,
    /// so the encoded text depends on the assignment only through the seed
    /// digits. Do not open it unless recovering after a crash.
    public let sealURL: URL

    public enum RecordError: Error, Equatable {
        /// EDR is inactive: the SDR fallback drops the level and the trims,
        /// so A and B render identically and a verdict means nothing.
        case edrInactive
    }

    public init(presets: BlindABPair, seed: UInt64, logDirectory: URL, now: @escaping @Sendable () -> Date) {
        let swapped = Self.swaps(seed: seed)
        presetA = swapped ? presets.second : presets.first
        presetB = swapped ? presets.first : presets.second
        self.seed = seed
        self.now = now
        startedAt = now()
        // The file name carries the start time and a random tag, never the seed.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let tag = UUID().uuidString.prefix(8).lowercased()
        let stem = "blind-ab-\(formatter.string(from: startedAt))-\(tag)"
        logURL = logDirectory.appendingPathComponent("\(stem).jsonl")
        assignmentURL = logDirectory.appendingPathComponent("\(stem)-assignment.json")
        sealURL = logDirectory.appendingPathComponent("\(stem).seal")
        // Best effort here; `writeSeal()` reports a failure to the caller.
        try? writeSeal()
    }

    /// Writes the sealed assignment (see `sealURL`).
    public func writeSeal() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let pair = Self.swaps(seed: seed) ? (presetB, presetA) : (presetA, presetB)
        let sealed = try encoder.encode(Seal(first: pair.0, second: pair.1, seed: seed)).base64EncodedString() + "\n"
        try FileManager.default.createDirectory(at: sealURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(sealed.utf8).write(to: sealURL, options: .atomic)
    }

    /// The assignment `["A": …, "B": …]` from a seal file's text.
    public static func unseal(_ text: String) throws -> [String: String] {
        guard let data = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let seal = try? JSONDecoder().decode(Seal.self, from: data) {
            let swapped = swaps(seed: seal.seed)
            return ["A": swapped ? seal.second : seal.first, "B": swapped ? seal.first : seal.second]
        }
        // Seals written before the command-line-order format.
        let legacy = try JSONDecoder().decode(LegacySeal.self, from: data)
        return ["A": legacy.A, "B": legacy.B]
    }

    /// The warning printed when a session starts on a display without active
    /// EDR (verdicts are refused until EDR is active); nil when EDR is active.
    public static func edrWarning(for display: DisplayCapabilities) -> String? {
        guard !display.isActivelyUsingEDR else { return nil }
        return "blind A/B: EDR is not active on \(display.screenName) (current headroom \(String(format: "%.3f", display.currentHeadroom))); "
            + "A and B render identically in the SDR fallback, so verdicts are refused until EDR is active"
    }

    /// "A" or "B": the only name shown while the session runs.
    public var visibleLabel: String { showsB ? "B" : "A" }

    /// The preset behind `visibleLabel`. Applied to the engine; never printed.
    public var activePreset: String { showsB ? presetB : presetA }

    /// Verdicts recorded so far.
    public var verdictCount: Int { counts.values.reduce(0, +) }

    public mutating func toggle() {
        showsB.toggle()
    }

    /// Appends one verdict to the log: label shown, verdict, video, position
    /// and the usable EDR headroom. No preset name is written. Throws
    /// `RecordError.edrInactive`, writing nothing, while EDR is inactive.
    public mutating func record(_ verdict: Verdict, video: String, seconds: Double, display: DisplayCapabilities) throws {
        guard display.isActivelyUsingEDR else { throw RecordError.edrInactive }
        let line = LogLine(
            time: Self.timestamp(now()),
            showing: visibleLabel,
            verdict: verdict.rawValue,
            video: video,
            seconds: seconds.isFinite ? seconds : 0,
            edrHeadroom: Double(display.usableHeadroom)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(line)
        data.append(0x0A)
        try FileManager.default.createDirectory(at: logURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: logURL.path) {
            let handle = try FileHandle(forWritingTo: logURL)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: logURL, options: .atomic)
        }
        counts[verdict, default: 0] += 1
    }

    /// Writes the assignment and a summary of the verdicts; returns the file.
    @discardableResult
    public func finish() throws -> URL {
        let a = counts[.aBetter, default: 0]
        let b = counts[.bBetter, default: 0]
        let same = counts[.same, default: 0]
        var preferred = [presetA: a, presetB: b]
        preferred["same"] = same
        let summary = Summary(
            assignment: ["A": presetA, "B": presetB],
            verdicts: ["A": a, "B": b, "same": same],
            preferred: preferred,
            seed: seed,
            started: Self.timestamp(startedAt),
            finished: Self.timestamp(now()),
            log: logURL.path
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: assignmentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(summary).write(to: assignmentURL, options: .atomic)
        return assignmentURL
    }

    /// One line per verdict for the console at the end of a session.
    public var revealDescription: String {
        let a = counts[.aBetter, default: 0]
        let b = counts[.bBetter, default: 0]
        let same = counts[.same, default: 0]
        return "A = \(presetA), B = \(presetB); A better \(a), B better \(b), same \(same)"
    }

    /// SplitMix64 of the seed; its top bit decides the assignment.
    static func swaps(seed: UInt64) -> Bool {
        var z = seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return z >> 63 == 1
    }

    private static func timestamp(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    /// Command-line order and the seed; never the assignment.
    private struct Seal: Codable {
        var first: String
        var second: String
        var seed: UInt64
    }

    private struct LegacySeal: Decodable {
        var A: String
        var B: String
    }

    private struct LogLine: Encodable {
        var time: String
        var showing: String
        var verdict: String
        var video: String
        var seconds: Double
        var edrHeadroom: Double
    }

    private struct Summary: Encodable {
        var assignment: [String: String]
        var verdicts: [String: Int]
        var preferred: [String: Int]
        var seed: UInt64
        var started: String
        var finished: String
        var log: String
    }
}

/// What a key does while a blind session is active; nil passes the key on.
public enum BlindABKeyAction: Equatable, Sendable {
    /// X: switch between A and B.
    case switchPreset
    /// 1: A better, 2: B better, 0: same (also on the numeric keypad).
    case verdict(BlindABSession.Verdict)
    /// B, 6 and 7 would show a named preset; Y would change the decode.
    case disabled

    public init?(keyCode: UInt16) {
        switch keyCode {
        case 7: self = .switchPreset
        case 18, 83: self = .verdict(.aBetter)  // 1, numpad 1
        case 19, 84: self = .verdict(.bBetter)  // 2, numpad 2
        case 29, 82: self = .verdict(.same)     // 0, numpad 0
        // B, 6 and 7 show named presets; Y changes the decode, under which
        // both presets can resolve to the same one.
        case 11, 22, 26, 16: self = .disabled
        default: return nil
        }
    }
}
