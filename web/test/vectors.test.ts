// The browser's codec against the shared wire contract: protocol/schema.json and protocol/vectors/,
// as K1, K2 and tools/fakephone check theirs.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import * as wire from "../core/frames.ts";
import { ReceiveStream, SendStream } from "../core/reliable.ts";
import { Assembler } from "../core/video.ts";

const load = (path: string) => JSON.parse(readFileSync(new URL(`../../protocol/${path}`, import.meta.url), "utf8"));
const bytes = (hex: string): wire.Bytes => Uint8Array.from(hex.match(/../g) ?? [], (b) => parseInt(b, 16));
const hex = (b: Uint8Array): string => Buffer.from(b).toString("hex");
const schema = load("schema.json");
const golden = load("vectors/frames.json");
const id = Object.fromEntries(schema.frameTypes.map((t: any) => [t.name, t.id]));

/** The vector's frame, read back into the vector's own field names. */
const readers: Record<string, (p: wire.Bytes) => Record<string, unknown>> = {
  JSON: (p) => ({ text: JSON.stringify(wire.readJson(p)) }),
  VIDEO_CONFIG: (p) => { const c = wire.readVideoConfig(p); return { ...c, parameterSets: hex(c.parameterSets) }; },
  VIDEO_FRAME: (p) => { const f = wire.readVideoFrame(p); return { ...f, accessUnit: hex(f.accessUnit) }; },
  VIDEO_CHUNK: (p) => { const c = wire.readVideoChunk(p); return { ...c, data: hex(c.data) }; },
  AUDIO_CONFIG: (p) => { const c = wire.readAudioConfig(p); return { ...c, setup: hex(c.setup) }; },
  AUDIO_FRAME: (p) => { const f = wire.readAudioFrame(p); return { ...f, packet: hex(f.packet) }; },
};
/** What a computer sends, built from the vector's fields. */
const writers: Record<string, (stream: number, f: any) => wire.Frame> = {
  JSON: (_s, f) => wire.json(JSON.parse(f.text)),
  TOUCH: (s, f) => wire.touch(s, f.action, f.pointerId, f.nx, f.ny),
  SCROLL: (s, f) => wire.scroll(s, f.nx, f.ny, f.hscroll, f.vscroll),
  KEY: (s, f) => wire.key(s, f.action, f.keycode, f.metaState),
  HOVER: (s, f) => wire.hover(s, f.action, f.nx, f.ny),
};

test("the constants are the schema's", () => {
  assert.deepEqual(wire.Type, id);
  for (const t of schema.frameTypes) {
    if (t.name === "RELIABLE" || t.name === "ACK") continue;
    assert.equal(wire.isReliable(t.id), t.reliable, t.name);
    assert.equal(wire.isBulk(t.id), t.bulk, t.name);
  }
  const { limits } = schema;
  assert.equal(wire.MAX_FRAME, limits.maxFrameBytes);
  assert.equal(wire.RELIABLE_WRAPPER, limits.reliableWrapperBytes);
  assert.equal(SendStream.CAPACITY, limits.replayCapacityBytes);
  assert.equal(SendStream.BULK_CAPACITY, limits.replayBulkCapacityBytes);
  assert.equal(ReceiveStream.MAX_FRAMES, limits.reorderMaxFrames);
  assert.equal(ReceiveStream.MAX_BYTES, limits.reorderMaxBytes);
});

for (const v of golden.frames) {
  test(`frame ${v.name}`, () => {
    const frame = { type: id[v.type], stream: v.stream, payload: bytes(v.payload) };
    assert.equal(hex(wire.encode(frame)), v.wire);
    const [read, ...more] = new wire.FrameReader().push(bytes(v.wire));
    assert.deepEqual([read!.type, read!.stream, hex(read!.payload), more.length], [id[v.type], v.stream, v.payload, 0]);
    readers[v.type] && assert.deepEqual(readers[v.type]!(read!.payload), v.fields);
    writers[v.type] && assert.equal(hex(wire.encode(writers[v.type]!(v.stream, v.fields))), v.wire);
    assert.ok(readers[v.type] ?? writers[v.type] ?? wire.isBulk(id[v.type]), `${v.type} is checked by fields`);
  });
}

test("every reliable wrapper and ACK, both ways", () => {
  for (const v of golden.reliable) {
    const inner = { type: id[v.inner.type], stream: v.inner.stream, payload: bytes(v.inner.payload) };
    assert.equal(hex(wire.encode(wire.wrap(v.seq, inner))), v.wire, v.name);
    const back = wire.unwrap(new wire.FrameReader().push(bytes(v.wire))[0]!);
    assert.deepEqual([back.seq, back.inner.type, back.inner.stream, hex(back.inner.payload)], [v.seq, inner.type, inner.stream, v.inner.payload]);
  }
  for (const v of golden.ack) {
    assert.equal(hex(wire.encode(wire.ack(v.ack))), v.wire);
    assert.equal(wire.readAck(new wire.FrameReader().push(bytes(v.wire))[0]!), v.ack);
  }
});

test("frames cut anywhere, and several in one piece, read the same", () => {
  const all = bytes(golden.frames.map((v: any) => v.wire).join(""));
  for (const size of [1, 3, 7, 64, all.length]) {
    const reader = new wire.FrameReader();
    const out: wire.Frame[] = [];
    for (let at = 0; at < all.length; at += size) out.push(...reader.push(all.subarray(at, at + size)));
    assert.deepEqual(out.map((f) => hex(wire.encode(f))), golden.frames.map((v: any) => v.wire), `pieces of ${size}`);
  }
});

test("video chunks join into the whole frame", () => {
  for (const v of golden.videoChunking) {
    const joiner = new Assembler();
    const out = v.chunks.map((c: any) => joiner.chunk(wire.readVideoChunk(new wire.FrameReader().push(bytes(c.wire))[0]!.payload)));
    assert.deepEqual(out.slice(0, -1), Array(v.chunks.length - 1).fill(null));
    assert.deepEqual([out.at(-1).ptsUs, out.at(-1).flags, hex(out.at(-1).accessUnit)], [v.ptsUs, v.flags, v.accessUnit]);
  }
});

for (const v of golden.invalidFrames) {
  test(`refused: ${v.name}`, () => {
    const frame = () => new wire.FrameReader().push(bytes(v.wire))[0]!;
    const stages: Record<string, () => unknown> = {
      read: frame,
      decodeReliable: () => wire.unwrap(frame()),
      encodeReliable: () => wire.wrap(1, { type: id[v.inner.type], stream: v.inner.stream, payload: bytes(v.inner.payload) }),
      decodeAck: () => wire.readAck(frame()),
      decodePayload: () => readers[v.type]!(bytes(v.payload)),
    };
    // A browser sends these and never reads them.
    if (v.stage === "decodePayload" && !readers[v.type]) return assert.ok(writers[v.type], v.type);
    assert.throws(stages[v.stage]!, wire.ProtocolError);
  });
}

test("every message a phone sends reads back whole", () => {
  for (const file of ["handshake", "control", "fs", "ui_tree"]) {
    for (const v of load(`vectors/${file}.json`).messages) {
      const frame = wire.json(v.msg);
      assert.deepEqual(wire.readJson(frame.payload), v.msg, v.name);
      assert.equal(frame.stream, v.msg.stream ?? 0, v.name);
    }
  }
  for (const bad of ["[]", "null", "{}", '{"t":1}', "{"]) assert.throws(() => wire.readJson(new TextEncoder().encode(bad)), wire.ProtocolError);
});
