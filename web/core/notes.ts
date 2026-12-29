/** Sealed notes: how the two ends meet (docs/PROTOCOL.md "Browsers", WEB-3, WEB-4). */
import { hex, join, random, unhex, utf8 } from "./bytes.ts";
import { ProtocolError, type Bytes } from "./frames.ts";

export type Direction = "offer" | "answer";
export interface Candidate { readonly address: string; readonly port: number; readonly priority: number }
export interface Note { readonly ufrag: string; readonly pwd: string; readonly fingerprint: Bytes; readonly candidates: readonly Candidate[] }

const MAX_NOTE = 4096;
export const MAX_CANDIDATES = 16;
const NONCE = 12;
const TAG = 16;

async function key(noteKey: Bytes, direction: Direction, use: "encrypt" | "decrypt"): Promise<CryptoKey> {
  const base = await crypto.subtle.importKey("raw", noteKey, "HKDF", false, ["deriveKey"]);
  const how = { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: utf8(`contigua-web-note-v1 ${direction}`) };
  return crypto.subtle.deriveKey(how, base, { name: "AES-GCM", length: 256 }, false, [use]);
}

/** Bound to its direction and to the invitation or phone it is for. */
const bound = (direction: Direction, address: string): Bytes => utf8(`${direction} ${address}`);

export async function seal(noteKey: Bytes, direction: Direction, address: string, note: Note, nonce = random(NONCE)): Promise<Bytes> {
  const plain = write(note);
  const how = { name: "AES-GCM", iv: nonce, additionalData: bound(direction, address) };
  return join(nonce, new Uint8Array(await crypto.subtle.encrypt(how, await key(noteKey, direction, "encrypt"), plain)));
}

export async function open(noteKey: Bytes, direction: Direction, address: string, sealed: Bytes): Promise<Note> {
  if (sealed.length < NONCE + TAG || sealed.length > MAX_NOTE + NONCE + TAG) throw new ProtocolError(`note of ${sealed.length} bytes`);
  const how = { name: "AES-GCM", iv: sealed.subarray(0, NONCE), additionalData: bound(direction, address) };
  let plain: ArrayBuffer;
  try {
    plain = await crypto.subtle.decrypt(how, await key(noteKey, direction, "decrypt"), sealed.subarray(NONCE));
  } catch {
    throw new ProtocolError("a note that does not open");
  }
  return read(new Uint8Array(plain));
}

export function write(note: Note): Bytes {
  const c = note.candidates.slice(0, MAX_CANDIDATES).map((x) => [x.address, x.port, x.priority]);
  const bytes = utf8(JSON.stringify({ v: 1, ufrag: note.ufrag, pwd: note.pwd, fp: hex(note.fingerprint), c }));
  read(bytes); // nothing leaves that the other side would refuse
  return bytes;
}

const ICE = /^[A-Za-z0-9+/]+$/;
const V4 = /^(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?!$)|$)){4}$/;
const V6 = /^(?=.*:.*:)[0-9a-fA-F:]{2,39}$/;
const MDNS = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\.local$/;

const whole = (n: unknown, max: number): n is number => typeof n === "number" && Number.isInteger(n) && n >= 1 && n <= max;
const ice = (s: unknown, min: number): s is string => typeof s === "string" && s.length >= min && s.length <= 256 && ICE.test(s);

export function read(plain: Bytes): Note {
  if (plain.length > MAX_NOTE) throw new ProtocolError("a note too long");
  let n: Record<string, unknown> | null;
  try {
    n = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(plain));
  } catch {
    throw new ProtocolError("an unreadable note");
  }
  if (n === null || typeof n !== "object" || Object.keys(n).sort().join() !== "c,fp,pwd,ufrag,v" || n["v"] !== 1) {
    throw new ProtocolError("a note's fields");
  }
  const { ufrag, pwd, c } = n;
  if (!ice(ufrag, 4) || !ice(pwd, 22)) throw new ProtocolError("a note's ICE name or password");
  if (!Array.isArray(c) || c.length > MAX_CANDIDATES) throw new ProtocolError("a note's candidates");
  const candidates = c.map((x: unknown): Candidate => {
    if (!Array.isArray(x) || x.length !== 3) throw new ProtocolError("a candidate");
    const [address, port, priority] = x as unknown[];
    const known = typeof address === "string" && (V4.test(address) || V6.test(address) || MDNS.test(address));
    if (!known || !whole(port, 65535) || !whole(priority, 2 ** 31 - 1)) throw new ProtocolError("a candidate");
    return { address, port, priority };
  });
  return { ufrag, pwd, fingerprint: unhex(n["fp"], 32), candidates };
}
