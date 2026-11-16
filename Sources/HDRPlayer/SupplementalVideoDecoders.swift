import CoreMedia
import VideoToolbox

/// The system's optional video decoders.
///
/// macOS ships a VP9 decoder that AVFoundation uses only after a process asks
/// for it. Without that request a VP9 track reports `isDecodable == false`,
/// which is why YouTube's VP9 renditions used to be re-encoded to HEVC. On
/// this project's Mac (M2) the decoder is hardware: 3840x2160 60 fps, 8-bit
/// and 10-bit, decodes at over 200 fps. The M2 has no AV1 decoder.
///
/// The container still matters: AVFoundation opens VP9 in MP4 or MOV, not in
/// WebM (`PlayableInputConverter` repackages those).
public enum SupplementalVideoDecoders {
    /// True when this Mac decodes VP9 in hardware. Reading it registers the
    /// decoder for the process, once; read it before asking AVFoundation
    /// whether a track is decodable.
    public static let vp9IsDecodable: Bool = {
        VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
        return VTIsHardwareDecodeSupported(kCMVideoCodecType_VP9)
    }()
}
