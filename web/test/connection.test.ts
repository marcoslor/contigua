// The handshake's every row, and a session over connections that come and go.
import assert from "node:assert/strict";
import test from "node:test";
import { Type, encode, FrameReader, json, readAck, readJson, unwrap, wrap, ack, type Bytes, type Frame, type Message } from "../core/frames.ts";
import { Link } from "../app/link.ts";
import { random, hex } from "../core/bytes.ts";
import { commitment } from "../core/pairing.ts";
import { newIdentity, prove } from "../core/proof.ts";
import { shake, start, type Shake, type ShakeAction, type ShakeEvent } from "../core/handshake.ts";
import { BULK_WINDOW, Channels, PING_MS, SILENT_MS, Session } from "../core/session.ts";

const says = (t: string, more: object = {}): ShakeEvent => ({ type: "message", message: { t, ...more } });
const run = (from: Shake, ...events: ShakeEvent[]): { state: Shake; actions: ShakeAction[] } => {
  let state = from;
  const actions: ShakeAction[] = [];
  for (const event of events) {
    const next = shake(state, event);
    state = next.state;
    actions.push(...next.actions);
  }
  return { state, actions };
};
const kinds = (a: readonly ShakeAction[]): string[] => a.map((x) => x.type);
const AUTH = says("web.auth");
const WELCOME = says("welcome", { session: "s" });

const states: Record<string, Shake> = {
  proving: start,
  checking: run(start, AUTH).state,
  greeting: run(start, AUTH, { type: "proved", known: true }).state,
  asking: run(start, AUTH, { type: "proved", known: false }).state,
};
states["committed"] = run(states["asking"]!, says("pair.commit", { c: "cc" })).state;
states["revealed"] = run(states["committed"]!, says("pair.reveal", { n: "nn" })).state;
states["comparing"] = run(states["revealed"]!, { type: "digits", code: "123456" }).state;
states["paired"] = run(states["comparing"]!, says("pair.ok")).state;
states["setup"] = run(states["greeting"]!, says("setup", { needs: "starting" })).state;

test("WEB-6, WEB-8: a new phone is proved, asked, compared and only then kept", () => {
  const { state, actions } = run(start, AUTH, { type: "proved", known: false }, says("pair.commit", { c: "cc" }), says("pair.reveal", { n: "nn" }),
    { type: "digits", code: "123456" }, says("pair.ok"), WELCOME);
  assert.deepEqual(state, { phase: "up", session: "s" });
  assert.deepEqual(kinds(actions), ["checkProof", "hello", "sendNonce", "checkReveal", "pin", "begin"]);
  assert.deepEqual(actions[1], { type: "hello", pair: true });
  assert.deepEqual(actions[3], { type: "checkReveal", commit: "cc", nonce: "nn" });
  assert.deepEqual(states["comparing"], { phase: "comparing", code: "123456" });
});

test("WEB-11: a pinned phone needs no digits", () => {
  const { state, actions } = run(start, AUTH, { type: "proved", known: true }, WELCOME);
  assert.equal(state.phase, "up");
  assert.deepEqual(kinds(actions), ["checkProof", "hello", "begin"]);
  assert.deepEqual(actions[1], { type: "hello", pair: false });
});

test("a phone that has to be set up says so until it is ready", () => {
  assert.deepEqual(run(states["setup"]!, says("setup", { needs: "shell_failed" })).state, { phase: "setup", needs: "shell_failed" });
  assert.equal(run(states["paired"]!, says("setup", { needs: "starting" })).state.phase, "setup");
  assert.equal(run(states["setup"]!, WELCOME).state.phase, "up");
});

test("every message out of place ends the connection, silently before the proof", () => {
  const allowed: Record<string, string[]> = {
    proving: ["web.auth"], checking: [], greeting: ["welcome", "setup"], asking: ["pair.commit"], committed: ["pair.reveal"],
    revealed: [], comparing: ["pair.ok"], paired: ["welcome", "setup"], setup: ["welcome", "setup"],
  };
  const all = [AUTH, says("pair.commit", { c: "c" }), says("pair.reveal", { n: "n" }), says("pair.ok"), WELCOME, says("setup", { needs: "x" }), says("apps"), says("pair.commit"), says("welcome")];
  for (const [name, state] of Object.entries(states)) {
    for (const event of all) {
      const m = (event as { message: Message }).message;
      if (allowed[name]!.includes(m.t) && (Object.keys(m).length > 1 || ["web.auth", "pair.ok"].includes(m.t))) continue;
      const { state: next, actions } = shake(state, event);
      assert.deepEqual(next, { phase: "closed", code: "protocol" }, `${name} ${m.t}`);
      assert.deepEqual(kinds(actions), state.phase === "proving" ? ["close"] : ["refuse", "close"], `${name} ${m.t}`);
    }
  }
});

test("a refusal keeps the phone's code; before the proof nobody's word counts", () => {
  for (const [name, state] of Object.entries(states)) {
    const code = state.phase === "proving" ? "protocol" : "full";
    assert.deepEqual(shake(state, says("error", { code: "full" })).state, { phase: "closed", code }, name);
    assert.deepEqual(shake(state, { type: "closed" }), { state: { phase: "closed", code: "lost" }, actions: [{ type: "close" }] });
  }
});

test("a failed check closes; a late answer and an ended connection change nothing", () => {
  assert.deepEqual(kinds(shake(states["checking"]!, { type: "bad", code: "protocol" }).actions), ["close"]);
  assert.deepEqual(shake(states["revealed"]!, { type: "bad", code: "pair_commit" }),
    { state: { phase: "closed", code: "pair_commit" }, actions: [{ type: "refuse", code: "pair_commit" }, { type: "close" }] });
  const late: ShakeEvent[] = [{ type: "proved", known: true }, { type: "digits", code: "1" }];
  for (const state of [start, states["greeting"]!, states["committed"]!]) for (const e of late) assert.equal(shake(state, e).state, state);
  for (const state of [{ phase: "closed", code: "lost" }, { phase: "up", session: "s" }] as Shake[]) {
    for (const e of [...late, AUTH, WELCOME, { type: "closed" }, { type: "bad", code: "protocol" }] as ShakeEvent[]) assert.deepEqual(shake(state, e), { state, actions: [] });
  }
});

// ---- sessions ------------------------------------------------------------------

/** A phone's end, a clock that is moved by hand, and what reached each side. */
function rig() {
  let now = 1000;
  let timers: { at: number; run: () => void }[] = [];
  const messages: Message[] = [];
  const frames: Frame[] = [];
  let lost = 0;
  const session = new Session("s", {
    message: (m) => messages.push(m), frame: (f) => frames.push(f), lost: () => { lost += 1; }, now: () => now,
    after: (ms, run) => {
      const timer = { at: now + ms, run };
      timers.push(timer);
      return () => { timers = timers.filter((t) => t !== timer); };
    },
  });
  const wire = () => {
    const sent: Frame[] = [];
    let closed = false;
    return {
      sent, get closed() { return closed; }, close: () => { closed = true; },
      send: (b: Bytes) => { sent.push(...new FrameReader().push(b)); },
      reliable: () => sent.filter((f) => f.type === Type.RELIABLE).map((f) => unwrap(f)),
      acks: () => sent.filter((f) => f.type === Type.ACK).map(readAck),
    };
  };
  const pass = (ms: number) => {
    for (const end = now + ms; ;) {
      const next = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at)[0];
      if (!next) { now = end; return; }
      now = next.at;
      timers = timers.filter((t) => t !== next);
      next.run();
    }
  };
  const phone = (seq: number, m: Message) => session.receive(wrap(seq, json(m)));
  return { session, wire, pass, phone, messages, frames, lost: () => lost };
}
const text = (r: { inner: Frame }): string => readJson(r.inner.payload).t;

test("WEB-17: a second connection replays what the phone missed, then says where this side goes on", () => {
  const r = rig();
  const first = r.wire();
  r.session.attach(first, "aaaaaaaa");
  for (const t of ["a", "b", "c"]) r.session.send({ t });
  r.session.receive(ack(2));
  r.session.detach();
  r.session.send({ t: "d" }); // while there is no connection
  const second = r.wire();
  r.session.attach(second, "bbbbbbbb");
  r.session.send({ t: "e" });
  assert.deepEqual(first.reliable().map((x) => x.seq), [1, 2, 3]);
  assert.deepEqual(second.reliable().map((x) => [x.seq, text(x)]), [[2, "b"], [3, "c"], [4, "path.switch"], [5, "d"], [6, "e"]]);
  const marker = readJson(second.reliable()[2]!.inner.payload);
  assert.deepEqual([marker["path"], marker["seq"]], ["bbbbbbbb", 5]);
});

test("WEB-17: messages reach the page in order and once, whatever the new connection repeats", () => {
  const r = rig();
  r.session.attach(r.wire(), "aaaaaaaa");
  r.phone(1, { t: "a" });
  r.phone(3, { t: "c" });
  r.session.attach(r.wire(), "bbbbbbbb");
  for (let seq = 80; seq > 1; seq--) r.phone(seq, { t: seq === 3 ? "c" : `m${seq}` }); // more than the window holds
  r.phone(81, { t: "path.switch", path: "bbbbbbbb", seq: 82 });
  assert.deepEqual(r.messages.map((m) => m.t), ["a", "m2", "c", ...Array.from({ length: 77 }, (_, i) => `m${i + 4}`)]);
});

test("ACKs: at once for 16 frames, else within 10 ms, and again for a repeat", () => {
  const r = rig();
  const w = r.wire();
  r.session.attach(w, "aaaaaaaa");
  r.phone(1, { t: "a" });
  assert.deepEqual(w.acks(), []);
  r.pass(10);
  assert.deepEqual(w.acks(), [2]);
  for (let seq = 2; seq < 18; seq++) r.phone(seq, { t: "a" });
  assert.deepEqual(w.acks(), [2, 18]);
  r.phone(5, { t: "a" });
  assert.deepEqual(w.acks(), [2, 18, 18]);
});

test("a ping is answered bare, and silence ends the connection but not the session", () => {
  const r = rig();
  const w = r.wire();
  r.session.attach(w, "aaaaaaaa");
  r.session.receive(json({ t: "path.ping", path: "aaaaaaaa", ts: 7 }));
  assert.deepEqual(w.sent.slice(-1).map((f) => readJson(f.payload)), [{ t: "path.pong", path: "aaaaaaaa", ts: 7 }]);
  r.pass(PING_MS);
  const ping = readJson(w.sent.at(-1)!.payload);
  assert.equal(ping.t, "path.ping");
  r.pass(30);
  r.session.receive(json({ t: "path.pong", path: "aaaaaaaa", ts: ping["ts"] }));
  assert.equal(r.session.rttMs, 30);
  r.pass(SILENT_MS + PING_MS);
  assert.deepEqual([w.closed, r.lost(), r.session.connected], [true, 1, false]);
  r.pass(60_000);
  assert.equal(r.lost(), 1);
  r.session.attach(r.wire(), "bbbbbbbb");
  assert.ok(r.session.connected);
});

test("WEB-33: a file goes in small steps, and a key never waits behind more than a step", async () => {
  const r = rig();
  const w = r.wire();
  r.session.attach(w, "aaaaaaaa");
  const piece = { type: Type.DROP_DATA, stream: 1, payload: new Uint8Array(BULK_WINDOW / 2) };
  let taken = 0;
  for (let i = 0; i < 4; i++) void r.session.sendBulk(piece).then(() => { taken += 1; });
  await Promise.resolve();
  assert.equal(taken, 2);
  r.session.send({ t: "nav" });
  assert.equal(text(w.reliable().at(-1)!), "nav");
  r.session.receive(ack(3));
  await Promise.resolve();
  assert.equal(taken, 4);
});

test("hover goes now or never; media and files reach the page as frames", () => {
  const r = rig();
  const hover = { type: Type.HOVER, stream: 1, payload: new Uint8Array(9) };
  r.session.sendFrame(hover);
  const w = r.wire();
  r.session.attach(w, "aaaaaaaa");
  assert.equal(w.sent.filter((f) => f.type === Type.HOVER).length, 0);
  r.session.sendFrame(hover);
  assert.equal(w.sent.at(-1)!.type, Type.HOVER);
  const video = { type: Type.VIDEO_CHUNK, stream: 1, payload: new Uint8Array(20) };
  const file = { type: Type.CLIP_DATA, stream: 1, payload: new Uint8Array(4) };
  r.session.receive(video);
  r.session.receive(wrap(1, file));
  assert.deepEqual(r.frames.map((f) => f.type), [video.type, file.type]);
});

test("WEB-18: ctl and video are byte streams, an audio message is one frame", () => {
  const c = new Channels();
  const bytes = encode(json({ t: "a" }));
  assert.equal(c.read("ctl", bytes.subarray(0, 4)).length, 0);
  assert.equal(c.read("video", bytes).length, 1);
  assert.equal(c.read("ctl", bytes.subarray(4)).length, 1);
  assert.equal(c.read("audio", bytes).length, 1);
  assert.throws(() => c.read("audio", bytes.subarray(0, 6)));
});

test("WEB-6, WEB-11: nobody is told of a new pairing until this browser has it stored", async () => {
  const [me, phone] = [await newIdentity(), await newIdentity()];
  const ends = { browser: random(32), phone: random(32) };
  const states: Shake["phase"][] = [];
  let stored = (): void => {};
  let begun = 0;
  const invitation = random(32);
  const link = new Link(me, { invitation }, ends, { clientId: "c", name: "n", codecs: ["avc"], temporary: false, join: null }, {
    send: () => {}, close: () => {}, frame: () => {}, begin: () => { begun++; },
    state: (s) => { states.push(s.phase); },
    pin: () => new Promise<void>((done) => { stored = done; }),
  });
  const say = (m: Message): void => link.read("ctl", encode(json(m)));
  const at = async (phase: Shake["phase"]): Promise<void> => {
    for (let i = 0; i < 200 && link.phase !== phase; i++) await new Promise((r) => setTimeout(r, 5));
    assert.equal(link.phase, phase, states.join());
  };
  await link.open();
  say({ ...(await prove(phone, "phone", ends, invitation)), key: hex(random(32)) });
  await at("asking");
  const np = random(16);
  say({ t: "pair.commit", c: hex(await commitment(np, phone.fingerprint, me.fingerprint)) });
  await at("committed");
  say({ t: "pair.reveal", n: hex(np) });
  await at("comparing");
  say({ t: "pair.ok" });
  say({ t: "welcome", session: "s" });
  await new Promise((r) => setTimeout(r, 20));
  assert.equal(link.phase, "paired");
  assert.equal(begun, 0);
  stored();
  await at("up");
  assert.equal(begun, 1);
});

test("WEB-6: our proof is the first thing said, however long signing takes and however early the phone's comes", async () => {
  const [mine, phone] = [await newIdentity(), await newIdentity()];
  const ends = { browser: random(32), phone: random(32) };
  let sign!: () => void;
  const slow = new Promise<void>((ok) => { sign = ok; });
  const said: string[] = [];
  const reader = new FrameReader();
  const link = new Link({ ...mine, sign: async (b) => { await slow; return mine.sign(b); } }, { pin: phone.fingerprint }, ends,
    { clientId: "c", name: "n", codecs: ["avc"], temporary: false, join: null }, {
      send: (b) => { for (const f of reader.push(b)) said.push(readJson(f.payload).t); },
      close: () => said.push("closed"), state: () => {}, pin: async () => {}, begin: () => {}, frame: () => {},
    });
  const opening = link.open();
  link.read("ctl", encode(json(await prove(phone, "phone", ends, mine.fingerprint))));
  await new Promise((r) => setTimeout(r, 50));
  assert.deepEqual(said, []);
  sign();
  await opening;
  for (let i = 0; i < 100 && said.length < 2; i++) await new Promise((r) => setTimeout(r, 5));
  assert.deepEqual(said, ["web.auth", "hello"]);
});
