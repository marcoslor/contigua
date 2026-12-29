// Meeting and proving, against protocol/vectors/web.json, which the phone's tests read too.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { equal, hex, unhex } from "../core/bytes.ts";
import { ProtocolError, type Bytes } from "../core/frames.ts";
import * as notes from "../core/notes.ts";
import { code, commitment } from "../core/pairing.ts";
import { binding, check, newIdentity, prove, signed, type Role } from "../core/proof.ts";
import { fingerprint, fromNote, toNote } from "../core/sdp.ts";

const v = JSON.parse(readFileSync(new URL("../../protocol/vectors/web.json", import.meta.url), "utf8"));
const any = (h: string): Bytes => unhex(h, h.length / 2);
const ends = { browser: any(v.ends.browser), phone: any(v.ends.phone) };
const ids: Record<Role, Bytes> = { browser: any(v.identities.browser), phone: any(v.identities.phone) };
const other = (role: Role): Role => (role === "browser" ? "phone" : "browser");

for (const p of v.proofs) {
  test(`WEB-6: ${p.name}`, async () => {
    const receiver = p.receiver === null ? null : any(p.receiver);
    assert.equal(hex(signed(p.role, ends, receiver)), p.signed);
    const me = ids[other(p.role)];
    const pin = receiver && ids[p.role as Role];
    assert.ok(equal(await check(p.message, p.role, ends, me, pin), ids[p.role as Role]));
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
  await refused(check(await prove(you, "phone", ends, null), "phone", ends, me.fingerprint, you.fingerprint));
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

for (const n of v.notes) {
  test(`WEB-3: ${n.name}`, async () => {
    const note = await notes.open(any(n.key), n.direction, n.address, any(n.sealed));
    assert.equal(new TextDecoder().decode(notes.write(note)), n.plain);
    assert.equal(hex(await notes.seal(any(n.key), n.direction, n.address, note, any(n.nonce))), n.sealed);
    const refused = (key: Bytes, direction: notes.Direction, address: string, bytes: Bytes) =>
      assert.rejects(notes.open(key, direction, address, bytes), ProtocolError);
    const flipped = any(n.sealed);
    flipped[20]! ^= 1;
    await refused(any(n.key), n.direction, n.address, flipped);
    await refused(any(n.key), n.direction === "offer" ? "answer" : "offer", n.address, any(n.sealed));
    await refused(any(n.key), n.direction, "elsewhere", any(n.sealed));
    await refused(any("00".repeat(n.key.length / 2)), n.direction, n.address, any(n.sealed));
    await refused(any(n.key), n.direction, n.address, any(n.sealed).subarray(0, 20));
  });
}

test("WEB-3: the same note is never sealed the same way twice", async () => {
  const n = v.notes[0];
  const note = await notes.open(any(n.key), n.direction, n.address, any(n.sealed));
  const [a, b] = await Promise.all([1, 2].map(() => notes.seal(any(n.key), n.direction, n.address, note)));
  assert.notEqual(hex(a!), hex(b!));
});

for (const n of v.invalidNotes) {
  test(`WEB-4: refused: ${n.name}`, () => {
    assert.throws(() => notes.read(new TextEncoder().encode(n.plain)), ProtocolError);
  });
}

const OFFER = (extra: string) => [
  "v=0", "o=- 42 2 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=group:BUNDLE 0", "m=application 9 UDP/DTLS/SCTP webrtc-datachannel",
  "c=IN IP4 0.0.0.0", "a=candidate:1 1 udp 2122260223 6f1c2a9e-3b4d-4e5f-8a6b-7c8d9e0f1a2b.local 50000 typ host generation 0",
  "a=candidate:2 1 tcp 1518280447 192.168.1.20 9 typ host tcptype active", "a=candidate:3 1 udp 2122194687 fe80::1 50001 typ host",
  "a=candidate:4 1 udp 1686052607 203.0.113.9 50002 typ srflx raddr 0.0.0.0 rport 0",
  "a=ice-ufrag:aB3+", "a=ice-pwd:abcdefghijklmnopqrstuv", `a=fingerprint:sha-256 ${Array(32).fill("B1").join(":")}`, "a=setup:actpass", "a=mid:0", extra, "",
].join("\r\n");

test("WEB-4: a note keeps fields of the SDP, and this network's addresses alone", () => {
  const note = toNote(OFFER("a=sctp-port:5000"));
  assert.deepEqual(note.candidates.map((c) => c.address), ["6f1c2a9e-3b4d-4e5f-8a6b-7c8d9e0f1a2b.local", "fe80::1"]);
  const back = fromNote(notes.read(notes.write(note)), "active");
  assert.deepEqual(toNote(back), note);
  assert.deepEqual(fingerprint(back), ends.browser);
  assert.throws(() => toNote(OFFER(`a=fingerprint:sha-256 ${Array(32).fill("B2").join(":")}`)), ProtocolError);
  assert.throws(() => toNote(OFFER("a=x").replace("sha-256", "sha-1")), ProtocolError);
});
