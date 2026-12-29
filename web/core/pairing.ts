/** The six digits (docs/design/e2ee.md §4). The browser takes the Mac's part. */
import type { Bytes } from "./frames.ts";

const text = new TextEncoder();

async function sha256(...parts: Uint8Array[]): Promise<Bytes> {
  const joined = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const part of parts) {
    joined.set(part, at);
    at += part.length;
  }
  return new Uint8Array(await crypto.subtle.digest("SHA-256", joined));
}

/** What the phone sends before it learns this side's nonce. */
export const commitment = (phoneNonce: Bytes, phoneFp: Bytes, computerFp: Bytes): Promise<Bytes> =>
  sha256(text.encode("pd-commit-v2"), phoneNonce, phoneFp, computerFp);

/** `shared` is 32 bytes only this connection's two ends have. */
export async function code(
  shared: Bytes, computerFp: Bytes, phoneFp: Bytes, computerNonce: Bytes, phoneNonce: Bytes,
): Promise<string> {
  const hash = await sha256(text.encode("pd-code-v2"), shared, computerFp, phoneFp, computerNonce, phoneNonce);
  const number = new DataView(hash.buffer).getBigUint64(0) % 1_000_000n;
  return number.toString().padStart(6, "0");
}
