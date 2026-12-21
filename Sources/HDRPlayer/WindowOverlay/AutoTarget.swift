import Foundation

/// An on-screen window HDRWindow could follow on its own.
public struct WindowCandidate: Equatable, Sendable {
    public let id: UInt32
    public let pid: Int32
    public init(id: UInt32, pid: Int32) {
        self.id = id
        self.pid = pid
    }
}

/// 자동 (영상 재생 중인 창): which window to follow.
public enum AutoTargetPicker {
    /// `windows` are on screen, front to back; `playing` the processes that
    /// hold a playback assertion. The current window is kept while it plays,
    /// and while nothing else plays (a pause); otherwise the frontmost
    /// playing window is taken. Nil when the current window is gone and
    /// nothing plays.
    public static func pick(windows: [WindowCandidate], playing: Set<Int32>, current: UInt32?) -> UInt32? {
        let currentWindow = current.flatMap { id in windows.first { $0.id == id } }
        if let currentWindow, playing.contains(currentWindow.pid) { return currentWindow.id }
        if let front = windows.first(where: { playing.contains($0.pid) }) { return front.id }
        return currentWindow?.id
    }
}
