import Foundation
import HDRPlayerKit
import IOKit.pwr_mgt

/// Whether a process is playing media, from its power assertions (public
/// IOKit; spec: docs/superpowers/specs/2026-11-14-hdr-window-video-activation-design.md).
enum PlaybackAssertionSource {
    /// False when the call fails or returns something unexpected.
    static func isPlaying(pid: pid_t) -> Bool {
        var assertions: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
              let dictionary = assertions?.takeRetainedValue() as? [AnyHashable: Any] else { return false }
        return PlaybackAssertions.holds(dictionary, pid: pid)
    }

    /// Which of `pids` are playing, from one IOKit call.
    static func playingPIDs(among pids: Set<pid_t>) -> Set<Int32> {
        var assertions: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
              let dictionary = assertions?.takeRetainedValue() as? [AnyHashable: Any] else { return [] }
        return pids.filter { PlaybackAssertions.holds(dictionary, pid: $0) }
    }
}
