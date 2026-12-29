/** What a browser and a phone share, and what follows from it: where the phone is and how to call it (docs/PROTOCOL.md "Browsers"). */
import { base64url, hex, join, random, sha256, unhex, utf8 } from "./bytes.ts";
import { ProtocolError, type Bytes } from "./frames.ts";

/** Where the phone is and the certificate it will show (WEB-4). */
export interface Card { readonly address: string; readonly port: number; readonly fingerprint: Bytes }
/** One call: the phone finds the key by the name, and the password shows that we have it (WEB-5). */
export interface Call { readonly name: string; readonly password: string }

const MAX_CARD = 512;
const IV = 12;
const TAG = 16;
const LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789";
const V4 = /^(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)(?:\.(?!$)|$)){4}$/;
const V6 = /^(?=.*:.*:)[0-9a-fA-F:]{2,39}$/;

export async function derive(key: Bytes, label: string): Promise<Bytes> {
  const base = await crypto.subtle.importKey("raw", key, "HKDF", false, ["deriveBits"]);
  const how = { name: "HKDF", hash: "SHA-256", salt: new Uint8Array(0), info: utf8(`contigua-web-v1 ${label}`) };
  return new Uint8Array(await crypto.subtle.deriveBits(how, base, 256));
}
const base64 = (b: Uint8Array): string => btoa(String.fromCharCode(...b));

/** Where the phone's card is kept, and what may write it there. */
export async function box(key: Bytes): Promise<{ id: string; writer: string }> {
  const token = await derive(key, "box");
  return { id: base64url((await sha256(utf8("contigua-box-v1"), token)).slice(0, 16)), writer: base64url(token) };
}

/** What both proofs sign while neither end knows the other (WEB-6). */
export const invitation = (key: Bytes): Promise<Bytes> => derive(key, "invitation");

/** A new name each time: the phone answers one once. */
export async function call(key: Bytes, nonce = letters(16)): Promise<Call> {
  const name = nonce + base64(await derive(key, `name ${nonce}`)).slice(0, 8);
  return { name, password: base64(await derive(key, `password ${name}`)).slice(0, 32) };
}

/** Every letter as likely as any other: a byte that would favour the first ones is drawn again. */
function letters(count: number): string {
  let out = "";
  while (out.length < count) for (const b of random(count)) if (b < 248 && out.length < count) out += LETTERS[b % 62];
  return out;
}

const cipher = async (key: Bytes, use: "encrypt" | "decrypt"): Promise<CryptoKey> =>
  crypto.subtle.importKey("raw", await derive(key, "card"), "AES-GCM", false, [use]);
const how = async (key: Bytes, iv: Bytes): Promise<AesGcmParams> =>
  ({ name: "AES-GCM", iv, additionalData: utf8(`contigua-web-card-v1 ${(await box(key)).id}`) });

/** The phone's part; here for the vectors and the stand-in for the phone. */
export async function seal(key: Bytes, card: Card, iv = random(IV)): Promise<Bytes> {
  const plain = write(card);
  read(plain);
  return join(iv, new Uint8Array(await crypto.subtle.encrypt(await how(key, iv), await cipher(key, "encrypt"), plain)));
}
export const write = (card: Card): Bytes => utf8(JSON.stringify({ v: 1, a: card.address, p: card.port, fp: hex(card.fingerprint) }));

export async function open(key: Bytes, sealed: Bytes): Promise<Card> {
  if (sealed.length < IV + TAG || sealed.length > MAX_CARD + IV + TAG) throw new ProtocolError(`card of ${sealed.length} bytes`);
  let plain: ArrayBuffer;
  try {
    plain = await crypto.subtle.decrypt(await how(key, sealed.slice(0, IV)), await cipher(key, "decrypt"), sealed.subarray(IV));
  } catch {
    throw new ProtocolError("a card that does not open");
  }
  return read(new Uint8Array(plain));
}

export function read(plain: Bytes): Card {
  if (plain.length > MAX_CARD) throw new ProtocolError("a card too long");
  let c: Record<string, unknown> | null;
  try {
    c = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(plain));
  } catch {
    throw new ProtocolError("an unreadable card");
  }
  if (c === null || typeof c !== "object" || Object.keys(c).sort().join() !== "a,fp,p,v" || c["v"] !== 1) throw new ProtocolError("a card's fields");
  const { a, p } = c;
  if (typeof a !== "string" || !(V4.test(a) || V6.test(a))) throw new ProtocolError("a card's address");
  if (typeof p !== "number" || !Number.isInteger(p) || p < 1 || p > 65535) throw new ProtocolError("a card's port");
  return { address: a, port: p, fingerprint: unhex(c["fp"], 32) };
}
