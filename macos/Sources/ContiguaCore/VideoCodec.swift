// The stream codecs the wire and the Mac's decoders speak (docs/PROTOCOL.md
// "Video rules"). HEVC is the phone's default when this Mac decodes it in
// hardware and the phone has a hardware encoder for the size. The decoder's
// side (media subtypes, the hardware check) is VideoCodecDecode.swift.

public enum VideoCodec: UInt8, Equatable {
    case avc = 1
    case hevc = 2

    /// The hello's name and the stats line's closed token.
    public var token: String {
        switch self {
        case .avc: return "avc"
        case .hevc: return "hevc"
        }
    }

    /// What `hello.codecs` lists: AVC always, HEVC only with hardware decode.
    public static func hardwareTokens(hevcSupported: Bool) -> [String] {
        hevcSupported ? [VideoCodec.avc.token, VideoCodec.hevc.token] : [VideoCodec.avc.token]
    }
}

/// One VIDEO_CONFIG's answer: decode it with this codec, or refuse the stream.
public enum CodecDecision: Equatable {
    case decode(VideoCodec)
    case refuse(token: String)
}

public enum VideoCodecPolicy {
    /// A config's codec number against this Mac's decoders. An unknown number
    /// and HEVC without hardware decode are refusals, never a guess.
    public static func decision(for codec: UInt8, hevcHardware: Bool) -> CodecDecision {
        switch codec {
        case VideoCodec.avc.rawValue:
            return .decode(.avc)
        case VideoCodec.hevc.rawValue:
            return hevcHardware ? .decode(.hevc) : .refuse(token: VideoCodec.hevc.token)
        default:
            return .refuse(token: "unknown")
        }
    }
}
