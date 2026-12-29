/** What WebCodecs wants to know about a VIDEO_CONFIG. */
import { join } from "./bytes.ts";
import { ProtocolError, type Bytes, type VideoConfig } from "./frames.ts";

export const Codec = { avc: 1, hevc: 2 } as const;
/** 1080p at 60, the largest a pane is likely to ask: what a browser is asked about before `hello`. */
export const PROBE = { avc: "avc1.640033", hevc: "hev1.1.6.L153.B0" } as const;

/** The codec string of an Annex B stream: H.264's own from its SPS; for HEVC the level that covers all we ask. */
export function codecString(config: VideoConfig): string {
  if (config.codec === Codec.hevc) return PROBE.hevc;
  if (config.codec !== Codec.avc) throw new ProtocolError(`video codec ${config.codec}`);
  const b = config.parameterSets;
  for (let i = 0; i + 6 < b.length; i++) {
    if (b[i] !== 0 || b[i + 1] !== 0 || b[i + 2] !== 1 || (b[i + 3]! & 0x1f) !== 7) continue;
    return `avc1.${[b[i + 4]!, b[i + 5]!, b[i + 6]!].map((n) => n.toString(16).padStart(2, "0")).join("")}`;
  }
  throw new ProtocolError("a VIDEO_CONFIG without an SPS");
}

/** A key frame a decoder can start with: the parameter sets, then the picture. */
export const keyFrame = (config: VideoConfig, accessUnit: Bytes): Bytes => join(config.parameterSets, accessUnit);
