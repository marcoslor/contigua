import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { Type, type Bytes, type Frame, type Message } from "../core/frames.ts";
import { CEILING_MS, FLOOR_MS, Jitter, Ring } from "../core/jitter.ts";
import { KEPT, MAX_FILE, MAX_IMAGE, MAX_TEXT, Transfers, plainName, type Clip } from "../core/transfers.ts";
import { appRefused, browserName, fileRefused, link, pullRefused, refusal, setup } from "../core/words.ts";

const sha = (b: Uint8Array): string => createHash("sha256").update(b).digest("hex");

/** Hashes run on another thread and take as long as they take: settled is when none is under way. */
const hashing = new Set<Promise<unknown>>();
const digest = crypto.subtle.digest.bind(crypto.subtle);
crypto.subtle.digest = (...of) => {
  const hash = digest(...of);
  hashing.add(hash);
  void hash.finally(() => hashing.delete(hash));
  return hash;
};
const settle = async (): Promise<void> => {
  do {
    await Promise.all(hashing);
    await new Promise((r) => setTimeout(r, 5));
  } while (hashing.size);
};

function rig(on = true) {
  const sent: Message[] = [], frames: Frame[] = [], bulk: Frame[] = [], arrived: Clip[] = [];
  const timers: { ms: number; run: () => void }[] = [];
  const t = new Transfers({
    send: (m) => { sent.push(m); }, frame: (f) => { frames.push(f); }, bulk: async (f) => { bulk.push(f); },
    after: (ms, run) => { const timer = { ms, run }; timers.push(timer); return () => { const i = timers.indexOf(timer); if (i >= 0) timers.splice(i, 1); }; },
    arrived: (c) => { arrived.push(c); }, changed: () => {},
  });
  t.enable(on);
  const image = async (start: Message, bytes: Uint8Array, hash = sha(bytes)): Promise<void> => {
    t.heard(start);
    t.data({ type: Type.CLIP_DATA, stream: Number(start["id"]), payload: bytes as Bytes });
    t.heard({ t: "clip.image.end", id: start["id"], size: bytes.length, sha256: hash });
    await settle();
  };
  return { t, sent, frames, bulk, arrived, timers, image };
}
const texts = (t: Transfers): (string | null)[] => t.clips.map((c) => ("text" in c ? c.text : null));

test("WEB-32: with the switch off nothing the phone copies is kept, and off empties the list", async () => {
  const off = rig(false);
  off.t.announce();
  assert.deepEqual(off.sent, [{ t: "clip.enable", on: false }]);
  off.t.heard({ t: "clip.set", text: "a" });
  await off.image({ t: "clip.image.start", id: 1, mime: "image/png", size: 3 }, Uint8Array.of(1, 2, 3));
  assert.deepEqual([off.t.clips, off.arrived], [[], []]);

  const { t, arrived } = rig();
  t.heard({ t: "clip.set", text: "a" });
  assert.equal(arrived.length, 1);
  t.enable(false);
  assert.deepEqual(t.clips, []);
});

test("WEB-32: the newest first, a repeat moves up, and twenty at most", async () => {
  const { t } = rig();
  for (const text of ["a", "b", "a", ""]) t.heard({ t: "clip.set", text });
  assert.deepEqual(texts(t), ["a", "b"]);
  await t.give("mine");
  assert.deepEqual([texts(t), t.clips[0]!.from], [["mine", "a", "b"], "here"]);
  for (let i = 0; i < 30; i++) t.heard({ t: "clip.set", text: `n${i}` });
  assert.equal(t.clips.length, KEPT);
  assert.equal(new Set(t.clips.map((c) => c.id)).size, KEPT);
});

test("WEB-32: an image from the phone counts only whole and with its hash", async () => {
  const bytes = Uint8Array.of(1, 2, 3, 4);
  const start = (id: number, more: object = {}): Message => ({ t: "clip.image.start", id, mime: "image/png", size: 4, ...more });
  const { t, arrived, image } = rig();
  await image(start(1), bytes);
  assert.equal(arrived.length, 1);
  await image(start(2), bytes, sha(Uint8Array.of(9)));
  await image(start(3), bytes.slice(1));
  await image(start(4), new Uint8Array(5));
  await image(start(5, { mime: "image/svg+xml" }), bytes);
  await image(start(6, { size: MAX_IMAGE + 1 }), bytes);
  t.heard(start(7));
  t.heard({ t: "clip.image.abort", id: 7 });
  await settle();
  assert.equal(arrived.length, 1);
});

test("WEB-31: Copy from Phone answers with what there is, once, and never hangs", async () => {
  const { t, sent, timers, image } = rig(false);
  const text = t.pulled();
  assert.deepEqual(sent.at(-1), { t: "clip.pull", seq: 1, text: true, image: true });
  t.heard({ t: "clip.pull.result", seq: 9, kind: "text", text: "of another" });
  t.heard({ t: "clip.pull.result", seq: 1, kind: "text", text: "hi" });
  assert.deepEqual(await text, { kind: "text", text: "hi" });

  for (const [said, kind] of [["none", "none"], ["sensitive", "sensitive"], ["too_large", "too_large"], ["new", "unavailable"]] as const) {
    const p = t.pulled();
    t.heard({ t: "clip.pull.result", seq: sent.at(-1)!["seq"], kind: said });
    assert.deepEqual(await p, { kind });
  }

  const picture = t.pulled();
  await image({ t: "clip.pull.result", seq: sent.at(-1)!["seq"], kind: "image", id: 4, mime: "image/jpeg", size: 2 }, Uint8Array.of(7, 7));
  const got = await picture;
  assert.ok(got.kind === "image" && got.image.size === 2 && got.image.type === "image/jpeg");
  assert.deepEqual(t.clips, []); // the switch is off

  const first = t.pulled(), second = t.pulled();
  assert.deepEqual(await first, { kind: "unavailable" });
  assert.equal(timers.length, 1);
  timers[0]!.run();
  assert.deepEqual(await second, { kind: "unavailable" });
  const last = t.pulled();
  t.ended();
  assert.deepEqual(await last, { kind: "unavailable" });
  assert.equal(timers.length, 0);
});

test("WEB-31: a pasted image is on the phone before its paste key is pressed", async () => {
  const { t, sent, frames, bulk } = rig(false);
  const bytes = new Uint8Array(100_000).fill(5);
  const done = t.paste(3, new Blob([bytes], { type: "image/png" }));
  await settle();
  assert.deepEqual(sent, [{ t: "clip.image.start", id: 1, mime: "image/png", size: 100_000, paste: true }, { t: "clip.image.end", id: 1, size: 100_000, sha256: sha(bytes) }]);
  assert.deepEqual(bulk.map((f) => [f.type, f.stream, f.payload.length]), [[Type.CLIP_DATA, 1, 65_536], [Type.CLIP_DATA, 1, 34_464]]);
  assert.equal(frames.length, 0);
  t.heard({ t: "clip.image.done", id: 1, ok: true });
  assert.equal(await done, true);
  assert.ok(frames.length === 2 && frames.every((f) => f.type === Type.KEY && f.stream === 3));

  const refused = t.paste(3, new Blob([bytes], { type: "image/png" }));
  await settle();
  t.heard({ t: "clip.image.done", id: 2, ok: false });
  assert.equal(await refused, false);
  assert.equal(await t.paste(3, new Blob([bytes], { type: "image/gif" })), false);
  assert.equal(frames.length, 2);
});

test("WEB-31: Send Clipboard keeps to the wire's sizes", async () => {
  const { t, sent } = rig();
  assert.equal(await t.give(""), false);
  assert.equal(await t.give("é".repeat(MAX_TEXT / 2 + 1)), false);
  assert.equal(await t.give(new Blob([new Uint8Array(MAX_IMAGE + 1)], { type: "image/png" })), false);
  assert.equal(sent.length, 0);
  const image = t.give(new Blob([Uint8Array.of(1)], { type: "image/png" }));
  await settle();
  assert.equal(sent[0]!["paste"], undefined);
  t.heard({ t: "clip.image.done", id: 1, ok: true });
  assert.equal(await image, true);
  assert.equal(t.clips.length, 1);
});

test("WEB-33: files go one after another, with their progress", async () => {
  const { t, sent, bulk } = rig();
  const a = new File([new Uint8Array(70_000)], "Año.pdf", { type: "application/pdf" });
  const all = t.files([a, new File(["b"], "b")], "com.chat");
  await settle();
  assert.deepEqual(sent, [{ t: "drop.start", id: 1, name: "Ano.pdf", mime: "application/pdf", size: 70_000, sha256: sha(new Uint8Array(70_000)), index: 1, count: 2, target: "com.chat" }]);
  assert.equal(bulk.length, 2);
  t.heard({ t: "drop.progress", id: 1, bytes: 40_000 });
  assert.deepEqual(t.drop, { name: "Año.pdf", done: 40_000, size: 70_000, index: 1, count: 2 });
  await t.files([a], null);
  assert.deepEqual(t.refused, { name: "Año.pdf", code: "busy" });
  t.dismiss();
  t.heard({ t: "drop.result", id: 1, ok: true });
  await settle();
  assert.deepEqual([sent[1]!["name"], sent[1]!["mime"], sent[1]!["index"]], ["b", "application/octet-stream", 2]);
  t.heard({ t: "drop.result", id: 2, ok: true });
  await all;
  assert.deepEqual([t.drop, t.refused], [null, null]);
});

test("WEB-33: a refusal stops the rest and says why; a cancel says nothing", async () => {
  const { t, sent } = rig();
  const f = new File(["x"], "x.txt");
  const refusedWith = async (files: File[], act: () => void): Promise<string | undefined> => {
    const all = t.files(files, null);
    await settle();
    act();
    await all;
    assert.equal(t.drop, null);
    return t.refused?.code;
  };
  assert.equal(await refusedWith([f, f], () => { t.heard({ t: "drop.result", id: 1, ok: false, code: "no_space" }); }), "no_space");
  assert.equal(sent.length, 1);
  assert.equal(await refusedWith([f], () => { t.ended(); }), "lost");
  assert.equal(await refusedWith([f, f], () => { t.cancel(); t.heard({ t: "drop.result", id: 3, ok: false, code: "cancelled" }); }), undefined);
  assert.deepEqual(sent.at(-1), { t: "drop.cancel", id: 3 });
  assert.equal(await refusedWith([new File([], "e")], () => {}), "empty");
  const big = Object.defineProperty(new File(["x"], "big"), "size", { value: MAX_FILE + 1 });
  assert.equal(await refusedWith([big], () => {}), "too_large");
  const folder = Object.defineProperty(new File(["x"], "folder"), "arrayBuffer", { value: () => Promise.reject(new Error()) });
  assert.equal(await refusedWith([folder], () => {}), "unreadable");
});

test("WEB-33: a name the phone will take", () => {
  for (const [from, to] of [["Año nuevo.pdf", "Ano nuevo.pdf"], ["日本.png", "file.png"], ["a/b\\c.txt", "abc.txt"], ["plain", "plain"], ["日本", "file"], ["a.日本", "a"]] as const) assert.equal(plainName(from), to);
  assert.equal(plainName(`${"x".repeat(300)}.jpeg`).length, 100);
});

test("WEB-30: the sound buffer follows how late packets are", () => {
  const steady = new Jitter();
  for (let i = 0; i < 100; i++) assert.equal(steady.note(1_000 + i * 20, i * 20), FLOOR_MS);
  const late = new Jitter();
  let aim = 0;
  for (let i = 0; i < 100; i++) aim = late.note(1_000 + i * 20 + (i % 10 === 0 ? 50 : 0), i * 20);
  assert.equal(aim, FLOOR_MS + 50);
  assert.equal(late.note(9_000, 2_000), FLOOR_MS + 50); // one in a hundred is let go
  for (let i = 0; i < 5; i++) aim = late.note(9_000, 2_000);
  assert.equal(aim, CEILING_MS);
  // Ten seconds on, the bad moment is forgotten.
  for (let i = 0; i < 600; i++) aim = late.note(20_000 + i * 20, 20_000 + i * 20);
  assert.equal(aim, FLOOR_MS);
});

test("WEB-30: the ring waits for its target, plays in order, falls silent when dry, and drops the oldest when far behind", () => {
  const ring = new Ring(2, 100, 20);
  const push = (from: number, n: number): void => ring.push([Float32Array.from({ length: n }, (_, i) => from + i)]);
  const pull = (n: number): number[][] => { const out = [new Float32Array(n), new Float32Array(n)]; ring.pull(out); return out.map((o) => [...o]); };
  const run = (from: number, n: number): number[] => Array.from({ length: n }, (_, i) => from + i);
  push(1, 10);
  assert.deepEqual(pull(4)[0], [0, 0, 0, 0]);
  push(11, 10);
  assert.deepEqual(pull(12), [run(1, 12), run(1, 12)]); // one channel plays on both sides
  assert.deepEqual(pull(12)[0], run(0, 12).fill(0)); // only 8 left
  push(21, 12);
  assert.deepEqual(pull(20)[0], run(13, 20));
  for (let i = 0; i < 12; i++) push(100 + i * 10, 10); // around the end of the ring, and far too much
  assert.ok(ring.depth <= 50);
  const got = pull(10)[0]!;
  assert.deepEqual(got, run(got[0]!, 10));
  while (ring.depth >= 10) pull(10);
  assert.ok(got[0]! > 100);
});

test("WEB-12, WEB-24, WEB-33: every refusal is a sentence, and no code is ever shown", () => {
  const codes = ["connections_off", "pairing_off", "full", "busy", "version", "forgotten", "not_paired", "bad_pin", "pair_denied", "pair_cooldown", "pair_timeout", "pair_not_local", "server", "some_new_code"];
  const said = [
    ...codes.map((c) => refusal(c, "Ana’s Phone")), ...["shizuku_missing", "shizuku_stopped", "shizuku_permission", "shell_failed", "starting"].map(setup),
    ...["too_many_windows", "windows_unsupported", "some_new_code"].flatMap((c) => [appRefused(c, "Chat", false), appRefused(c, "Phone Mirror", true)]),
    ...["too_large", "empty", "unreadable", "busy", "lost", "some_new_code"].map((c) => ({ title: fileRefused(c, "A.pdf") })),
    ...(["none", "sensitive", "too_large", "unavailable"] as const).map((k) => ({ title: pullRefused(k) })),
  ];
  for (const s of said) for (const line of Object.values(s)) assert.match(line, /^[A-Z][^_]+$/);
  assert.match(refusal("full", "").title, /^Your phone /);
});

test("WEB-13: the phone hears which browser this is", () => {
  const chrome = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36";
  assert.equal(browserName(chrome), "Chrome on Windows");
  assert.equal(browserName(`${chrome} Edg/140.0.0.0`), "Edge on Windows");
  assert.equal(browserName("Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0"), "Firefox on Linux");
  assert.equal(browserName("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15"), "Safari on a Mac");
  assert.equal(browserName("?"), "A browser on a computer");
});

test("WEB-34: only an address the phone would take", () => {
  for (const good of ["https://example.com/a?b#c", " http://example.com ", "geo:1,2", "tel:123", "mailto:a@b.c"]) assert.equal(link(good), good.trim());
  for (const bad of ["", "example.com", "javascript:alert(1)", "file:///etc", "https://", "https:///x", "https://a b", "intent://x", `https://a/${"x".repeat(8192)}`]) assert.equal(link(bad), null, bad);
});
