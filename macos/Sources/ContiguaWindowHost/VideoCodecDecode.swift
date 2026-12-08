// The decoder's side of VideoCodec (VideoCodec.swift): the CoreMedia subtype
// and this Mac's hardware HEVC decode, the default the pure policy is asked with.

import ContiguaCore
import CoreMedia
import VideoToolbox

extension VideoCodec {
    var mediaSubtype: CMVideoCodecType {
        switch self {
        case .avc: return kCMVideoCodecType_H264
        case .hevc: return kCMVideoCodecType_HEVC
        }
    }

    public static var hevcHardwareSupported: Bool {
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC)
    }
}

extension VideoCodecPolicy {
    /// A config's codec number against this Mac's hardware decoders.
    static func decision(for codec: UInt8) -> CodecDecision {
        decision(for: codec, hevcHardware: VideoCodec.hevcHardwareSupported)
    }
}
