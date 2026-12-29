import assert from "node:assert/strict";
import test from "node:test";
import { ProtocolError, Type, json, type Frame } from "../core/frames.ts";
import { code, commitment } from "../core/pairing.ts";
import { ReceiveStream, SendStream } from "../core/reliable.ts";
import { Assembler } from "../core/video.ts";

const note = (n: number): Frame => json({ t: "ping", ts: n });
const bulk = (size: number): Frame => ({ type: Type.FS_DATA, stream: 1, payload: new Uint8Array(size) });
const hex = (b: Uint8Array): string => Buffer.from(b).toString("hex");
const bytes = (h: string) => Uint8Array.from(h.match(/../g)!, (b) => parseInt(b, 16));

test("sent frames are kept until acknowledged, and a late ACK changes nothing", () => {
  const out = new SendStream();
  const sent = [1, 2, 3, 4].map((n) => out.send(note(n))!);
  out.ack(3);
  assert.deepEqual(out.unacked(), sent.slice(2));
  out.ack(2);
  assert.deepEqual(out.unacked(), sent.slice(2));
  out.ack(5);
  assert.deepEqual(out.unacked(), []);
  assert.throws(() => out.ack(6), ProtocolError);
});

test("a file waits for room and never keeps a key press out", () => {
  const out = new SendStream();
  const mib = 1024 * 1024;
  let files = 0;
  while (out.send(bulk(mib))) files += 1;
  assert.equal(files, 11); // 12 MiB, less the wrappers
  assert.equal(out.nextSeq, 12, "a refused frame uses no number");
  assert.ok(out.send(note(1)));
  out.ack(2);
  assert.ok(out.send(bulk(mib)));
});

test("frames out of order wait, then come out in order", () => {
  const into = new ReceiveStream();
  assert.deepEqual(into.receive(2, note(2)), { kind: "held" });
  assert.deepEqual(into.receive(3, note(3)), { kind: "held" });
  assert.deepEqual(into.receive(2, note(2)), { kind: "duplicate" });
  assert.deepEqual(into.receive(1, note(1)), { kind: "deliver", frames: [note(1), note(2), note(3)] });
  assert.equal(into.next, 4);
  assert.deepEqual(into.receive(1, note(1)), { kind: "duplicate" });
});

test("a full window takes no more until the gap fills", () => {
  const into = new ReceiveStream();
  for (let seq = 2; seq < 66; seq++) assert.equal(into.receive(seq, note(seq)).kind, "held");
  assert.equal(into.receive(66, note(66)).kind, "full");
  const all = into.receive(1, note(1));
  assert.equal(all.kind === "deliver" && all.frames.length, 65);
  assert.equal(into.receive(66, note(66)).kind, "deliver");

  const byBytes = new ReceiveStream();
  for (let seq = 2; seq < 6; seq++) assert.equal(byBytes.receive(seq, bulk(1024 * 1024)).kind, "held");
  assert.equal(byBytes.receive(6, bulk(1)).kind, "full");
});

test("an ACK is due at once for 16 frames or a repeat, and soon for fewer", () => {
  const into = new ReceiveStream();
  assert.equal(into.ackDue, "none");
  for (let seq = 1; seq < 16; seq++) into.receive(seq, note(seq));
  assert.equal(into.ackDue, "soon");
  into.receive(16, note(16));
  assert.equal(into.ackDue, "now");
  into.ackSent();
  assert.equal(into.ackDue, "none");
  into.receive(16, note(16));
  assert.equal(into.ackDue, "now");
});

test("a join replays only what the phone has not had, each frame once", () => {
  const out = new SendStream();
  const into = new ReceiveStream();
  for (let n = 1; n <= 5; n++) out.send(note(n));
  for (let seq = 1; seq <= 3; seq++) into.receive(seq, note(seq));
  out.ack(2); // the phone's later ACKs were lost with the connection
  const replayed = out.unacked().map((_, i) => into.receive(i + 2, note(i + 2)).kind);
  assert.deepEqual(replayed, ["duplicate", "duplicate", "deliver", "deliver"]);
});

const chunk = (ptsUs: number, index: number, count: number, flags = 0) => ({ ptsUs, flags, index, count, data: Uint8Array.of(index) });

test("a lost piece hides the picture until the next key frame", () => {
  const joiner = new Assembler();
  assert.ok(joiner.chunk(chunk(1, 0, 1, 1)));
  assert.equal(joiner.chunk(chunk(2, 0, 3)), null);
  assert.equal(joiner.chunk(chunk(2, 2, 3)), null); // piece 1 never came
  assert.equal(joiner.needsKey, true);
  assert.equal(joiner.whole({ ptsUs: 3, flags: 0, accessUnit: new Uint8Array(1) }), null);
  assert.ok(joiner.whole({ ptsUs: 4, flags: 1, accessUnit: new Uint8Array(1) }));
  assert.equal(joiner.needsKey, false);
  assert.ok(joiner.whole({ ptsUs: 5, flags: 0, accessUnit: new Uint8Array(1) }));
});

test("a frame that starts before the last one ended is a break, unless it is a key frame", () => {
  const joiner = new Assembler();
  joiner.chunk(chunk(1, 0, 2));
  assert.equal(joiner.chunk(chunk(2, 0, 1)), null);
  assert.equal(joiner.needsKey, true);
  joiner.chunk(chunk(3, 0, 2));
  assert.ok(joiner.chunk(chunk(4, 0, 1, 1)));
  joiner.chunk(chunk(5, 0, 2));
  joiner.reset();
  assert.equal(joiner.needsKey, false);
});

// docs/design/e2ee.md §4, the constants Kotlin and Swift test too.
test("the pairing code and commitment are the phone's and the Mac's", async () => {
  const zero = new Uint8Array(32);
  assert.equal(hex(await commitment(new Uint8Array(16), zero, zero)), "4db996acf8699876c00680a004258f80b6027b3e486fef58cbd47b3c4c2d55b0");
  assert.equal(await code(zero, zero, zero, new Uint8Array(16), new Uint8Array(16)), "063680");
  const shared = bytes("8198969f9157f30874bf2dc035c9f6ba2b789e635f831f3a981706a08649f0fd");
  const mac = bytes("20ac3461fdd5af5cc0b6c0c7ca6cf2df8edb8eb1322096c3fc9e06297e97dc41");
  const phone = bytes("88227c41edbdf92b83c27bff6ae8570eb14144050a5b0903e351a777e09ecfe5");
  const nm = bytes("3fb962da6c0eaaee44a7a16a2bcf9c97");
  const np = bytes("3341237e0f5483a474b2c4e1f67c1648");
  assert.equal(hex(await commitment(np, phone, mac)), "1416bfb0ad52d1e41616118ef7a672aca9bd2bd1c8bf72dde845536749ca53f0");
  assert.equal(await code(shared, mac, phone, nm, np), "694339");
});
