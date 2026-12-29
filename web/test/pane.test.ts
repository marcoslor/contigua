import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import test from "node:test";
import { codecString } from "../core/codec.ts";
import { ProtocolError, Type, type Frame } from "../core/frames.ts";
import { ask, askPhone, limits, place } from "../core/geometry.ts";
import { LONG_PRESS_MS, Pointers, readKey, type Key } from "../core/input.ts";
import { qr } from "../core/qr.ts";

const press = (code: string, more: Partial<Key> = {}): Key =>
  ({ code, key: code, ctrl: false, shift: false, alt: false, meta: false, composing: false, ...more });
const pc = (code: string, more: Partial<Key> = {}) => readKey(press(code, more), false);

test("WEB-28: keys are the phone's, Esc is Back, Ctrl+Alt+Home is the way out", () => {
  assert.deepEqual(pc("Enter"), { to: "phone", keycode: 66, meta: 0 });
  assert.deepEqual(pc("Tab", { shift: true }), { to: "phone", keycode: 61, meta: 0x41 });
  assert.deepEqual(pc("F5"), { to: "phone", keycode: 135, meta: 0 });
  assert.deepEqual(pc("Escape"), { to: "back" });
  assert.deepEqual(pc("Home", { ctrl: true, alt: true }), { to: "page" });
  for (const [code, keycode] of [["KeyA", 29], ["KeyC", 31], ["KeyF", 34], ["KeyX", 52], ["KeyZ", 54], ["Digit0", 7], ["Slash", 76]] as const) {
    assert.deepEqual(pc(code, { ctrl: true }), { to: "phone", keycode, meta: 0x3000 }, code);
  }
  assert.deepEqual(pc("KeyZ", { ctrl: true, shift: true }), { to: "phone", keycode: 54, meta: 0x3041 });
  assert.deepEqual(readKey(press("KeyC", { meta: true }), true), { to: "phone", keycode: 31, meta: 0x3000 });
});

test("WEB-29, WEB-31: what types goes to the input method, and Ctrl+V to the page's paste", () => {
  assert.deepEqual(pc("KeyA", { key: "a" }), { to: "text" });
  assert.deepEqual(pc("KeyV", { ctrl: true }), { to: "text" });
  assert.deepEqual(pc("Enter", { composing: true }), { to: "text" });
  assert.deepEqual(pc("Escape", { composing: true }), { to: "text" });
  assert.deepEqual(pc("KeyQ", { key: "@", ctrl: true, alt: true }), { to: "text" }, "AltGr");
  assert.deepEqual(pc("KeyA", { meta: true }), { to: "browser" });
  assert.deepEqual(pc("ArrowLeft", { key: "ArrowLeft", alt: true }), { to: "browser" });
});

function pointers() {
  const sent: string[] = [];
  let timers: (() => void)[] = [];
  const say = (f: Frame): string => {
    const v = new DataView(f.payload.buffer);
    const n = (at: number): string => v.getFloat32(at).toFixed(2);
    if (f.type === Type.TOUCH) return `${["down", "up", "move", "cancel"][v.getUint8(0)]} ${v.getUint8(1)} ${n(2)},${n(6)}`;
    if (f.type === Type.HOVER) return `${["enter", "over", "exit"][v.getUint8(0)]} ${n(1)},${n(5)}`;
    return `scroll ${n(8)},${n(12)}`;
  };
  const p = new Pointers((fs) => sent.push(...fs.map(say)), (_ms, run) => {
    timers.push(run);
    return () => { timers = timers.filter((t) => t !== run); };
  });
  const at = (nx: number, ny: number) => ({ nx, ny });
  return { p, at, take: () => sent.splice(0), pass: () => timers.splice(0).forEach((t) => t()) };
}

test("WEB-28: a click is a touch where it was, and hover stops for it", () => {
  const { p, at, take } = pointers();
  p.move(1, at(0.1, 0.1), "mouse");
  p.move(1, at(0.2, 0.2), "mouse");
  p.press(1, at(0.2, 0.2));
  p.move(1, at(1.5, -1), "mouse");
  p.release(1);
  assert.deepEqual(take(), ["enter 0.10,0.10", "over 0.20,0.20", "exit 0.20,0.20", "down 0 0.20,0.20", "move 0 1.00,0.00", "up 0 1.00,0.00"]);
});

test("WEB-28: two fingers keep their own numbers, and a lost pane lifts them all", () => {
  const { p, at, take } = pointers();
  p.press(11, at(0, 0));
  p.press(12, at(1, 1));
  p.release(11);
  p.press(13, at(0.5, 0.5));
  p.cancel();
  p.release(12);
  assert.deepEqual(take(), ["down 0 0.00,0.00", "down 1 1.00,1.00", "up 0 0.00,0.00", "down 0 0.50,0.50", "cancel 1 1.00,1.00", "cancel 0 0.50,0.50"]);
});

test("the right button is a long press, however short the click", () => {
  const { p, at, take, pass } = pointers();
  p.press(1, at(0.5, 0.5), true);
  p.move(1, at(0.6, 0.6), "mouse");
  p.release(1);
  assert.deepEqual(take(), ["down 0 0.50,0.50"]);
  pass();
  assert.deepEqual(take(), ["up 0 0.50,0.50"]);
  assert.equal(LONG_PRESS_MS, 600);
});

test("the wheel scrolls; with Ctrl it is two fingers that end by themselves", () => {
  const { p, at, take, pass } = pointers();
  p.wheel(at(0.5, 0.5), 0, 100);
  assert.deepEqual(take(), ["scroll 0.00,-1.00"]);
  p.zoom(at(0.5, 0.5), -10);
  const start = take();
  assert.deepEqual(start.slice(0, 2), ["down 0 0.50,0.38", "down 1 0.50,0.62"]);
  assert.equal(start.length, 4);
  pass();
  assert.deepEqual(take().map((s) => s.slice(0, 4)), ["up 0", "up 1"]);
});

test("WEB-22: an app is laid out for its pane, within what the phone encodes", () => {
  const phone = limits({ widthAlign: 2, heightAlign: 2, maxWidth: 8192, maxHeight: 8192, maxPixels60: 36864000 });
  assert.deepEqual(ask(801, 600, 1, phone), { w: 800, h: 600, dpi: 160 });
  assert.deepEqual(ask(800, 600, 2, phone), { w: 1600, h: 1200, dpi: 320 });
  const small = ask(4000, 2000, 2, limits(undefined));
  assert.ok(small.w <= 2560 && small.w % 16 === 0 && small.h % 16 === 0 && Math.abs(small.w / small.h - 2) < 0.02, JSON.stringify(small));
  assert.deepEqual(ask(100, 100, 1, phone).w, 320);
});

test("WEB-25: Phone Mirror keeps the phone's shape and dp width", () => {
  const size = askPhone(1000, 1170, 1, { w: 1080, h: 2340, dpi: 450 }, limits({ widthAlign: 2, heightAlign: 2 }));
  assert.deepEqual(size, { w: 540, h: 1170, dpi: 225 });
  assert.deepEqual(place({ w: 540, h: 1170 }, { w: 1000, h: 1170 }), { x: 230, y: 0, w: 540, h: 1170 });
  assert.deepEqual(place({ w: 800, h: 600 }, { w: 801, h: 600 }), { x: 0, y: 0, w: 801, h: 600 });
});

test("a decoder is told the stream's own profile and level", () => {
  const sps = Uint8Array.of(0, 0, 0, 1, 0x67, 0x64, 0x00, 0x28, 1, 2);
  assert.equal(codecString({ codec: 1, width: 1, height: 1, parameterSets: sps }), "avc1.640028");
  assert.throws(() => codecString({ codec: 1, width: 1, height: 1, parameterSets: sps.subarray(0, 4) }), ProtocolError);
  assert.throws(() => codecString({ codec: 9, width: 1, height: 1, parameterSets: sps }), ProtocolError);
});

test("WEB-1: the QR is the one a phone's camera reads", () => {
  const print = (rows: boolean[][]) => createHash("sha256").update(rows.map((r) => r.map(Number).join("")).join("\n")).digest("hex").slice(0, 16);
  // Both were read back by the system's own QR reader on a Mac, 2026-12-29.
  assert.deepEqual([1, 200].map((n) => { const r = qr("w".repeat(n)); return [r.length, print(r)]; }), GOLDEN);
  assert.throws(() => qr("w".repeat(300)), RangeError);
});
const GOLDEN = [[21, "b9fb1fe4f8daaeb0"], [57, "8c9fdd4ce3270b99"]];
