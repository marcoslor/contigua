// Meeting and proving, against protocol/vectors/web.json, which the phone's tests read too.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { equal, hex, unhex } from "../core/bytes.ts";
import { ProtocolError, type Bytes } from "../core/frames.ts";
import * as cards from "../core/card.ts";
import { code, commitment } from "../core/pairing.ts";
import { binding, check, newIdentity, prove, signed, type Role } from "../core/proof.ts";
import { answer, candidate, fingerprint } from "../core/sdp.ts";

const v = JSON.parse(readFileSync(new URL("../../protocol/vectors/web.json", import.meta.url), "utf8"));
const any = (h: string): Bytes => unhex(h, h.length / 2);
const ends = { browser: any(v.ends.browser), phone: any(v.ends.phone) };
const ids: Record<Role, Bytes> = { browser: any(v.identities.browser), phone: any(v.identities.phone) };
const other = (role: Role): Role => (role === "browser" ? "phone" : "browser");

for (const p of v.proofs) {
  test(`WEB-6: ${p.name}`, async () => {
    assert.equal(hex(signed(p.role, ends, any(p.to))), p.signed);
    const knows = p.to === hex(ids[other(p.role)]);
    const pin = knows ? ids[p.role as Role] : null;
    assert.ok(equal(await check(p.message, p.role, ends, knows ? ids[other(p.role)] : await cards.invitation(any(v.keys[0].key)), pin), ids[p.role as Role]));
  });
}

test("WEB-6: a proof is good for one connection, one role, one receiver and one key", async () => {
  const [me, you, stranger] = await Promise.all([newIdentity(), newIdentity(), newIdentity()]);
  const good = await prove(you, "phone", ends, me.fingerprint);
  assert.ok(await check(good, "phone", ends, me.fingerprint, you.fingerprint));
  const refused = (p: Promise<unknown>) => assert.rejects(p, ProtocolError);
  await refused(check(good, "phone", { ...ends, browser: ends.phone }, me.fingerprint, you.fingerprint));
  await refused(check(good, "phone", { ...ends, phone: ends.browser }, me.fingerprint, you.fingerprint));
  await refused(check(good, "browser", ends, me.fingerprint, you.fingerprint));
  await refused(check(good, "phone", ends, stranger.fingerprint, you.fingerprint));
  await refused(check(good, "phone", ends, me.fingerprint, stranger.fingerprint));
  const [invited, elsewhere] = await Promise.all([1, 2].map((n) => cards.invitation(new Uint8Array(16).fill(n))));
  const first = await prove(you, "phone", ends, invited!);
  assert.ok(await check(first, "phone", ends, invited!, null));
  await refused(check(first, "phone", ends, me.fingerprint, you.fingerprint));
  await refused(check(first, "phone", ends, elsewhere!, null)); // someone in the middle who has not seen the QR
  await refused(check({ ...good, t: "hello" }, "phone", ends, me.fingerprint, null));
  await refused(check({ ...good, point: "04" + "00".repeat(64) }, "phone", ends, me.fingerprint, null));
  await refused(check({ ...good, sig: "00".repeat(64) }, "phone", ends, me.fingerprint, null));
  await refused(check({ t: "web.auth" }, "phone", ends, me.fingerprint, null));
});

test("WEB-6: page code cannot copy the identity key out", async () => {
  await assert.rejects(crypto.subtle.exportKey("pkcs8", (await newIdentity()).privateKey));
});

test("WEB-8: the two DTLS fingerprints take the exporter's place in the six digits", async () => {
  const shared = await binding(ends);
  const p = v.pairing;
  assert.equal(hex(shared), v.binding);
  assert.equal(hex(await commitment(any(p.phoneNonce), ids.phone, ids.browser)), p.commit);
  assert.equal(await code(shared, ids.browser, ids.phone, any(p.computerNonce), any(p.phoneNonce)), p.code);
});

for (const k of v.keys) {
  test(`WEB-3, WEB-5: what follows from a key of ${k.key.length / 2} bytes`, async () => {
    assert.deepEqual(await cards.box(any(k.key)), { id: k.box, writer: k.writer });
    assert.equal(hex(await cards.invitation(any(k.key))), k.invitation);
    assert.deepEqual(await cards.call(any(k.key), k.nonce), { name: k.name, password: k.pwd });
  });
}

test("WEB-5: every call has a name of its own that ICE takes", async () => {
  const made = await Promise.all(Array.from({ length: 200 }, () => cards.call(any(v.keys[0].key))));
  assert.equal(new Set(made.map((c) => c.name)).size, 200);
  for (const c of made) assert.match(`${c.name} ${c.password}`, /^[A-Za-z0-9]{16}[A-Za-z0-9+/]{8} [A-Za-z0-9+/]{32}$/);
});

for (const c of v.cards) {
  test(`WEB-3: a card, ${c.name}`, async () => {
    const card = await cards.open(any(c.key), any(c.sealed));
    assert.equal(new TextDecoder().decode(cards.write(card)), c.plain);
    assert.equal(hex(await cards.seal(any(c.key), card, any(c.nonce))), c.sealed);
    assert.notEqual(hex(await cards.seal(any(c.key), card)), hex(await cards.seal(any(c.key), card)));
    const refused = (key: Bytes, bytes: Bytes) => assert.rejects(cards.open(key, bytes), ProtocolError);
    const flipped = any(c.sealed);
    flipped[20]! ^= 1;
    await refused(any(c.key), flipped);
    await refused(any("00".repeat(c.key.length / 2)), any(c.sealed));
    await refused(any(c.key), any(c.sealed).subarray(0, 20));
    await refused(any(c.key), new Uint8Array(1024));
  });
}

for (const c of v.invalidCards) {
  test(`WEB-4: refused: ${c.name}`, () => {
    assert.throws(() => cards.read(new TextEncoder().encode(c.plain)), ProtocolError);
  });
}

test("WEB-4, WEB-5: the phone's side of a call is written from its card alone", () => {
  const [one, two] = [{ address: "192.168.1.20", port: 5, fingerprint: ends.phone }, { address: "fd00::5", port: 6, fingerprint: ends.phone }];
  const sdp = answer({ name: "n".repeat(24), password: "p".repeat(32) }, [one, two]);
  assert.deepEqual(fingerprint(sdp), ends.phone);
  for (const line of ["a=ice-lite", "a=setup:active", `a=ice-ufrag:${"n".repeat(24)}`, `a=ice-pwd:${"p".repeat(32)}`, `a=${candidate(one)}`, `a=${candidate(two)}`]) {
    assert.ok(sdp.split("\r\n").includes(line), line);
  }
  assert.throws(() => fingerprint(`${sdp}a=fingerprint:sha-256 ${Array(32).fill("B2").join(":")}\r\n`), ProtocolError);
  assert.throws(() => fingerprint(sdp.replace("sha-256", "sha-1")), ProtocolError);
});
