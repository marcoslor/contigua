/** Hex, base64url and joining, each strict about what it reads. */
import { ProtocolError, type Bytes } from "./frames.ts";

const text = new TextEncoder();
export const utf8 = (s: string): Bytes => text.encode(s);

export function join(...parts: Uint8Array[]): Bytes {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const part of parts) {
    out.set(part, at);
    at += part.length;
  }
  return out;
}

export const hex = (b: Uint8Array): string => Array.from(b, (n) => n.toString(16).padStart(2, "0")).join("");

/** `size` bytes of lowercase hex, as every message writes them. */
export function unhex(value: unknown, size: number): Bytes {
  if (typeof value !== "string" || value.length !== size * 2 || !/^[0-9a-f]*$/.test(value)) {
    throw new ProtocolError(`not ${size} bytes of hex`);
  }
  return Uint8Array.from({ length: size }, (_, i) => parseInt(value.slice(i * 2, i * 2 + 2), 16));
}

export const base64url = (b: Uint8Array): string =>
  btoa(String.fromCharCode(...b)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");

export function equal(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i]! ^ b[i]!;
  return diff === 0;
}

export const random = (size: number): Bytes => crypto.getRandomValues(new Uint8Array(size));

export const sha256 = async (...parts: Uint8Array[]): Promise<Bytes> =>
  new Uint8Array(await crypto.subtle.digest("SHA-256", join(...parts)));
