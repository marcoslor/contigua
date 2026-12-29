/**
 * A window's part in this browser's private keys. Safari's shared workers can neither store a key nor be handed one, so the
 * windows keep them, and the one that lends its connection signs for it (docs/design/web-client.md §6).
 */
import { newIdentity, signer, type OwnIdentity } from "../core/proof.ts";
import { hex } from "../core/bytes.ts";
import type { Vault, VaultAnswer } from "./messages.ts";
import { store } from "./store.ts";

/** Made for a scan that has not paired yet. */
const made = new Map<string, OwnIdentity>();

export async function vault(m: Vault): Promise<VaultAnswer> {
  switch (m.do) {
    case "make": {
      const me = await newIdentity();
      made.set(hex(me.fingerprint), me);
      return { point: me.point, fingerprint: me.fingerprint };
    }
    case "keep": {
      const me = made.get(m.id);
      made.clear();
      if (me) await store.keepKey(m.id, me.privateKey);
      return null;
    }
    case "sign": {
      const key = made.get(m.id)?.privateKey ?? await store.key(m.id);
      return key ? { sig: await signer(key)(m.bytes) } : null;
    }
  }
}
