import Foundation

/// Single source of truth for command-line and benchmark preset names. The
/// default remains the promoted calibrated V4 configuration.
public enum HDRPresetResolver {
    public static let productionDefault = "calibrated-v5"

    public static var supportedPresetNames: [String] {
        ["natural", "hdr", "vivid", "calibrated-v1", "calibrated-v2", "calibrated-v4", "calibrated-v3-candidate", "calibrated-v5",
         "calibrated-v6-youtube", "calibrated-v7-youtube", "calibrated-v8-youtube", "calibrated-v9-youtube", "experimental-youtube-tone-trim", "experimental-youtube-lut",
         "experimental-youtube-v10-selected", "experimental-youtube-v10-rival709"] +
            HDRV6ToneCurveCandidate.allCases.map(\.rawValue) +
            HDRV62ToneCurveCandidate.allCases.map(\.rawValue)
    }

    public static func configuration(for name: String) -> HDRConfiguration? {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let candidate = HDRV62ToneCurveCandidate(rawValue: normalized) {
            return candidate.configuration()
        }
        if let candidate = HDRV6ToneCurveCandidate(rawValue: normalized) {
            return candidate.configuration()
        }
        switch normalized {
        case "natural": return .natural
        case "hdr": return .hdr
        case "vivid": return .vivid
        case "calibrated-v1": return .calibratedV1
        case "calibrated-v2": return .calibratedV2
        case "calibrated-v4": return .calibratedV4
        case "calibrated-v3-candidate": return .calibratedV3Candidate
        case "calibrated-v5": return .calibratedV5
        case "calibrated-v6-youtube": return .calibratedV6YouTube
        case "calibrated-v7-youtube": return .calibratedV7YouTube
        case "calibrated-v8-youtube": return .calibratedV8YouTube
        case "calibrated-v9-youtube": return .calibratedV9YouTube
        case "experimental-youtube-tone-trim": return .experimentalYouTubeToneTrim
        case "experimental-youtube-lut": return .experimentalYouTubeLUT
        case "experimental-youtube-v10-selected": return .experimentalYouTubeV10Selected
        case "experimental-youtube-v10-rival709": return .experimentalYouTubeV10Rival709
        default: return nil
        }
    }

    /// Presets calibrated for the YouTube HLG-derived decodes only.
    public static let youtubeDecodePresets: Set<String> = [
        "calibrated-v6-youtube", "calibrated-v7-youtube", "calibrated-v8-youtube", "calibrated-v9-youtube", "experimental-youtube-tone-trim",
        "experimental-youtube-lut", "experimental-youtube-v10-selected", "experimental-youtube-v10-rival709"
    ]

    /// The YouTube-decode presets whose decode trim was fitted to
    /// `youtube-hlg-v2`.
    static let youtubeTrimPresets: Set<String> = [
        "calibrated-v7-youtube", "calibrated-v8-youtube", "calibrated-v9-youtube", "experimental-youtube-tone-trim", "experimental-youtube-lut",
        "experimental-youtube-v10-selected", "experimental-youtube-v10-rival709"
    ]

    /// The preset for a playback decode. A YouTube-decode preset belongs to
    /// the decode it was calibrated with:
    /// - under any non-YouTube decode it resolves to `calibratedV5` (its curve
    ///   was never calibrated there and its output level does not apply);
    /// - a preset with the decode trim (`youtubeTrimPresets`), which was
    ///   fitted to `youtube-hlg-v2`, resolves to `calibratedV6YouTube` under
    ///   the first YouTube decode.
    public static func configuration(
        for name: String,
        decode: HDRSDRTransferInterpretation
    ) -> HDRConfiguration? {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if youtubeDecodePresets.contains(normalized) {
            switch decode {
            case .youtubeHLGDerivedInverseLuminanceGain: break
            case .youtubeHLGDerivedInverse:
                if youtubeTrimPresets.contains(normalized) { return .calibratedV6YouTube }
            default: return .calibratedV5
            }
        }
        return configuration(for: normalized)
    }
}
