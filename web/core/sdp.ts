/** Between a browser's SDP and a note's fields. SDP itself never travels (WEB-4). */
import { hex } from "./bytes.ts";
import { ProtocolError, type Bytes } from "./frames.ts";
import { MAX_CANDIDATES, type Candidate, type Note } from "./notes.ts";

const one = (sdp: string, name: string): string => {
  const values = new Set([...sdp.matchAll(new RegExp(`^a=${name}:(.*?)\\r?$`, "gm"))].map((m) => m[1]!));
  const [value, ...more] = values;
  if (value === undefined || more.length > 0) throw new ProtocolError(`SDP with ${values.size} ${name}`);
  return value;
};

export function fingerprint(sdp: string): Bytes {
  const m = /^sha-256 ((?:[0-9A-F]{2}:){31}[0-9A-F]{2})$/i.exec(one(sdp, "fingerprint"));
  if (!m) throw new ProtocolError("SDP without a SHA-256 fingerprint");
  return Uint8Array.from(m[1]!.split(":"), (h) => parseInt(h, 16));
}

/** What the other end needs from this side's description. UDP on this network alone. */
export function toNote(sdp: string): Note {
  const candidates: Candidate[] = [];
  for (const [, line] of sdp.matchAll(/^a=candidate:(.*?)\r?$/gm)) {
    const [, component, transport, priority, address, port, , type] = line!.split(" ");
    if (component !== "1" || transport?.toLowerCase() !== "udp" || type !== "host") continue;
    candidates.push({ address: address!, port: Number(port), priority: Number(priority) });
  }
  candidates.sort((a, b) => b.priority - a.priority);
  return { ufrag: one(sdp, "ice-ufrag"), pwd: one(sdp, "ice-pwd"), fingerprint: fingerprint(sdp), candidates: candidates.slice(0, MAX_CANDIDATES) };
}

export type Setup = "actpass" | "active";

/** The other end's description, written here from its fields. The phone answers as DTLS client. */
export function fromNote(note: Note, setup: Setup): string {
  const colons = hex(note.fingerprint).toUpperCase().match(/../g)!.join(":");
  return [
    "v=0", "o=- 1 1 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=group:BUNDLE 0",
    "m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "c=IN IP4 0.0.0.0", "a=mid:0",
    `a=ice-ufrag:${note.ufrag}`, `a=ice-pwd:${note.pwd}`, `a=fingerprint:sha-256 ${colons}`, `a=setup:${setup}`,
    "a=sctp-port:5000", "a=max-message-size:65536",
    ...note.candidates.map((c, i) => `a=candidate:${i + 1} 1 udp ${c.priority} ${c.address} ${c.port} typ host`),
    "a=end-of-candidates", "",
  ].join("\r\n");
}
