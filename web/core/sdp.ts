/** The two descriptions of a call. Neither ever travels: ours stays in the browser, and the phone's is written here (WEB-4, WEB-5). */
import { hex } from "./bytes.ts";
import type { Call, Card } from "./card.ts";
import { ProtocolError, type Bytes } from "./frames.ts";

/** Our own certificate for this call, as the browser describes it. */
export function fingerprint(sdp: string): Bytes {
  const values = new Set([...sdp.matchAll(/^a=fingerprint:(.*?)\r?$/gm)].map((m) => m[1]!));
  const m = values.size === 1 ? /^sha-256 ((?:[0-9A-F]{2}:){31}[0-9A-F]{2})$/i.exec([...values][0]!) : null;
  if (!m) throw new ProtocolError("SDP without one SHA-256 fingerprint");
  return Uint8Array.from(m[1]!.split(":"), (h) => parseInt(h, 16));
}

/** One way to the phone. A later one is worth as much as the first. */
export const candidate = ({ address, port }: Card): string => `candidate:1 1 udp 2122260223 ${address} ${port} typ host`;

/** The phone's side: it only answers checks (`ice-lite`) and is the DTLS client. Open-ended, for a newer address can follow. */
export function answer(call: Call, cards: readonly [Card, ...Card[]]): string {
  const colons = hex(cards[0].fingerprint).toUpperCase().match(/../g)!.join(":");
  return [
    "v=0", "o=- 1 1 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=ice-lite", "a=group:BUNDLE 0",
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "c=IN IP4 0.0.0.0", "a=mid:0",
    `a=ice-ufrag:${call.name}`, `a=ice-pwd:${call.password}`, `a=fingerprint:sha-256 ${colons}`, "a=setup:active",
    "a=sctp-port:5000", "a=max-message-size:65536", ...cards.map((c) => `a=${candidate(c)}`), "",
  ].join("\r\n");
}
