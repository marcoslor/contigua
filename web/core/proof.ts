/** Who is at the other end: `web.auth` (docs/PROTOCOL.md "Browsers", WEB-6). */
import { hex, join, sha256, unhex, utf8 } from "./bytes.ts";
import { ProtocolError, type Bytes, type Message } from "./frames.ts";

const EC = { name: "ECDSA", namedCurve: "P-256" } as const;
const SIGN = { name: "ECDSA", hash: "SHA-256" } as const;
const NOBODY = new Uint8Array(32);

export type Role = "browser" | "phone";
/** The two DTLS certificates of one connection, read from the connection itself. */
export interface Ends { readonly browser: Bytes; readonly phone: Bytes }
export interface PublicIdentity { readonly point: Bytes; readonly fingerprint: Bytes }
/** Who we are and a way to sign as that, wherever the key is. */
export interface Identity extends PublicIdentity { sign(bytes: Bytes): Promise<Bytes> }
export interface OwnIdentity extends Identity { readonly privateKey: CryptoKey }

export const signer = (key: CryptoKey) => async (bytes: Bytes): Promise<Bytes> => new Uint8Array(await crypto.subtle.sign(SIGN, key, bytes));

/** A key page code cannot copy out. */
export async function newIdentity(): Promise<OwnIdentity> {
  const pair = await crypto.subtle.generateKey(EC, false, ["sign", "verify"]);
  const point = new Uint8Array(await crypto.subtle.exportKey("raw", pair.publicKey));
  return { privateKey: pair.privateKey, point, fingerprint: await sha256(point), sign: signer(pair.privateKey) };
}

export const signed = (role: Role, ends: Ends, receiver: Bytes | null): Bytes =>
  join(utf8("contigua-web-auth-v1"), utf8(role), ends.browser, ends.phone, receiver ?? NOBODY);

/** `receiver` is the pinned fingerprint, or null while this side does not know it. */
export async function prove(me: Identity, role: Role, ends: Ends, receiver: Bytes | null): Promise<Message> {
  return { t: "web.auth", point: hex(me.point), sig: hex(await me.sign(signed(role, ends, receiver))) };
}

/**
 * The fingerprint of the key that signed, or a ProtocolError. With a `pin` only that key will do, and it has to know `me`;
 * without one the other side may not know me yet.
 */
export async function check(message: Message, from: Role, ends: Ends, me: Bytes, pin: Bytes | null): Promise<Bytes> {
  if (message.t !== "web.auth") throw new ProtocolError(`${message.t} before web.auth`);
  const point = unhex(message["point"], 65);
  const sig = unhex(message["sig"], 64);
  const fingerprint = await sha256(point);
  if (pin !== null && hex(pin) !== hex(fingerprint)) throw new ProtocolError("not the pinned key");
  let key: CryptoKey;
  try {
    key = await crypto.subtle.importKey("raw", point, EC, false, ["verify"]);
  } catch {
    throw new ProtocolError("not a P-256 point");
  }
  const says = (receiver: Bytes | null): Promise<boolean> => crypto.subtle.verify(SIGN, key, sig, signed(from, ends, receiver));
  if (await says(me) || (pin === null && await says(null))) return fingerprint;
  throw new ProtocolError("the proof fails");
}

/** What takes the TLS exporter's place in the six digits (WEB-8). */
export const binding = (ends: Ends): Promise<Bytes> => sha256(utf8("contigua-web-bind-v1"), ends.browser, ends.phone);
