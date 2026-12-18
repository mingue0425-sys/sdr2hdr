import Foundation

/// Finds the command-line tools the player shells out to (ffmpeg, ffprobe, yt-dlp).
///
/// Search order:
/// 1. `HDR_TOOL_DIR`, when set (an explicit override);
/// 2. every absolute directory on `PATH`, in order (MacPorts, ~/.local/bin, pipx, mise, ...);
/// 3. `standardDirectories`, because an app launched from Finder gets a minimal
///    PATH that lacks Homebrew.
///
/// The calibration readers (HDRCalibration) keep their fixed Homebrew-first
/// lookup on purpose: the tool identity is part of the proxy-cache key and of
/// recorded results, so it must not depend on the caller's PATH.
public enum ToolLocator {
    public static let overrideVariable = "HDR_TOOL_DIR"
    public static let standardDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]

    /// Directories in search order, without duplicates; relative PATH entries are skipped.
    public static func searchDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        var ordered: [String] = []
        func add(_ raw: String) {
            var directory = raw
            while directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
            guard directory.hasPrefix("/"), !ordered.contains(directory) else { return }
            ordered.append(directory)
        }
        if let override = environment[overrideVariable], !override.isEmpty { add(override) }
        for entry in (environment["PATH"] ?? "").split(separator: ":") { add(String(entry)) }
        standardDirectories.forEach(add)
        return ordered
    }

    /// The first directory in search order that holds every one of `tools` as an executable.
    public static func directory(
        containing tools: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        searchDirectories(environment: environment).first { directory in
            tools.allSatisfy { isExecutable(directory + "/" + $0) }
        }
    }

    /// The full path of `tool`, or nil.
    public static func path(
        of tool: String,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        directory(containing: [tool], environment: environment, isExecutable: isExecutable).map { $0 + "/" + tool }
    }

    /// PATH for a child process: `first` (e.g. the ffmpeg directory found), then the
    /// search directories, then /bin.
    public static func childPATH(
        first: [String] = [],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        var ordered: [String] = []
        for directory in first + searchDirectories(environment: environment) + ["/bin"] where !ordered.contains(directory) {
            ordered.append(directory)
        }
        return ordered.joined(separator: ":")
    }

    /// One message for every "tool not found" error.
    public static func notFoundMessage(_ tools: [String], korean: Bool = false) -> String {
        let names = tools.joined(separator: korean ? ", " : " or ")
        let hint = "PATH, \(standardDirectories.joined(separator: ", "))"
        return korean
            ? "\(names)를 찾을 수 없습니다 (\(hint) 확인, 또는 \(overrideVariable) 지정)"
            : "\(names) not found (searched \(hint); set \(overrideVariable) to override)"
    }
}
