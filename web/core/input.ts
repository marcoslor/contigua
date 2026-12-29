/** A pane's keys and pointer as the phone's (WEB-28). Pure: events in, frames out. */
import { HoverAction, KeyAction, TouchAction, hover, key, scroll, touch, type Frame, type Message } from "./frames.ts";

const CTRL = 0x3000;
const SHIFT = 0x41;

/** `KeyboardEvent.code` to Android's KEYCODE_*, for keys that never type text. */
const PLAIN: Readonly<Record<string, number>> = {
  Enter: 66, NumpadEnter: 66, Backspace: 67, Delete: 112, Tab: 61, ArrowLeft: 21, ArrowRight: 22, ArrowDown: 20, ArrowUp: 19,
  Home: 122, End: 123, PageUp: 92, PageDown: 93, Insert: 124,
  ...Object.fromEntries(Array.from({ length: 12 }, (_, i) => [`F${i + 1}`, 131 + i])),
};
const PUNCTUATION: Readonly<Record<string, number>> = {
  Comma: 55, Period: 56, Space: 62, BracketRight: 72, Backslash: 73, Semicolon: 74, Quote: 75, Slash: 76, BracketLeft: 71, Minus: 69, Equal: 70,
};

function chord(code: string): number | null {
  if (/^Key[A-Z]$/.test(code)) return 29 + code.charCodeAt(3) - 65;
  if (/^Digit\d$/.test(code)) return 7 + Number(code[5]);
  return PLAIN[code] ?? PUNCTUATION[code] ?? null;
}

export interface Key { readonly code: string; readonly key: string; readonly ctrl: boolean; readonly shift: boolean; readonly alt: boolean; readonly meta: boolean; readonly composing: boolean }

export type KeyResult =
  | { readonly to: "phone"; readonly keycode: number; readonly meta: number }
  | { readonly to: "back" }
  /** The way out of a pane. */
  | { readonly to: "page" }
  /** The input method or the page's own paste handler takes it. */
  | { readonly to: "text" }
  /** The browser's. */
  | { readonly to: "browser" };

/** `command` is the key that means "control" on this computer: Ctrl, or Command on a Mac. */
export function readKey(e: Key, mac: boolean): KeyResult {
  if (e.composing) return { to: "text" };
  if (e.ctrl && e.alt && e.code === "Home") return { to: "page" };
  const command = mac ? e.meta : e.ctrl;
  if (!mac && e.meta || mac && e.ctrl) return { to: "browser" };
  if (command && !e.alt) {
    if (e.code === "KeyV") return { to: "text" }; // the paste event brings the clipboard with no permission
    const keycode = chord(e.code);
    return keycode === null ? { to: "browser" } : { to: "phone", keycode, meta: CTRL | (e.shift ? SHIFT : 0) };
  }
  if (e.code === "Escape") return { to: "back" };
  // AltGr types: Windows reports it as Ctrl+Alt, and the text arrives as input.
  if (e.alt && !e.key.match(/^.$/u) && e.code in PLAIN) return { to: "browser" };
  const keycode = PLAIN[e.code];
  return keycode === undefined ? { to: "text" } : { to: "phone", keycode, meta: e.shift ? SHIFT : 0 };
}

export const press = (stream: number, keycode: number, meta: number): Frame[] =>
  [key(stream, KeyAction.down, keycode, meta), key(stream, KeyAction.up, keycode, meta)];
export const back = (stream: number): Message => ({ t: "nav", stream, action: "back" });

export const typed = (stream: number, text: string): Message => ({ t: "text", stream, text });

export interface Point { readonly nx: number; readonly ny: number }
export type PointerKind = "mouse" | "touch";
/** Holding the right button is Android's long press. */
export const LONG_PRESS_MS = 600;
const NOTCH = 100;
const PINCH_SPREAD = 0.12;
const PINCH_ENDS_MS = 200;
const clamp = (n: number): number => Math.min(1, Math.max(0, n));

/** One pane's pointers. `after` runs its timers. */
export class Pointers {
  private readonly send: (frames: Frame[]) => void;
  private readonly after: (ms: number, run: () => void) => () => void;
  /** The pointer's last place while it hovered. */
  private last: Point = { nx: 0, ny: 0 };
  /** The browser's pointer id to the phone's small one. */
  private readonly down = new Map<number, { id: number; at: Point }>();
  private hovering = false;
  private long: { released: boolean; ready: boolean } | null = null;
  private pinch: { at: Point; spread: number; stop: () => void } | null = null;
  stream = 0;

  constructor(send: (frames: Frame[]) => void, after: (ms: number, run: () => void) => () => void) {
    this.send = send;
    this.after = after;
  }

  press(pointer: number, at: Point, secondary = false): void {
    this.leave();
    this.endPinch();
    if (this.down.has(pointer)) return;
    const used = new Set([...this.down.values()].map((d) => d.id));
    let id = 0;
    while (used.has(id)) id += 1;
    this.down.set(pointer, { id, at });
    this.touch(TouchAction.down, id, at);
    if (!secondary) return;
    const long: { released: boolean; ready: boolean } = { released: false, ready: false };
    this.long = long;
    this.after(LONG_PRESS_MS, () => {
      long.ready = true;
      if (long.released && this.long === long) this.release(pointer);
    });
  }

  move(pointer: number, at: Point, kind: PointerKind): void {
    const held = this.down.get(pointer);
    if (held) {
      if (this.long && !this.long.ready) return; // a move would make it a drag, not a long press
      held.at = at;
      this.touch(TouchAction.move, held.id, at);
    } else if (kind === "mouse" && !this.pinch) {
      this.send([hover(this.stream, this.hovering ? HoverAction.move : HoverAction.enter, clamp(at.nx), clamp(at.ny))]);
      this.hovering = true;
      this.last = at;
    }
  }

  release(pointer: number): void {
    const held = this.down.get(pointer);
    if (!held) return;
    if (this.long && !this.long.ready) {
      this.long.released = true;
      return;
    }
    this.long = null;
    this.down.delete(pointer);
    this.touch(TouchAction.up, held.id, held.at);
  }

  /** The pointer is over something else. */
  leave(): void {
    if (this.hovering) this.send([hover(this.stream, HoverAction.exit, clamp(this.last.nx), clamp(this.last.ny))]);
    this.hovering = false;
  }

  wheel(at: Point, dx: number, dy: number): void {
    if (this.down.size === 0 && !this.pinch) this.send([scroll(this.stream, clamp(at.nx), clamp(at.ny), dx / NOTCH, -dy / NOTCH)]);
  }

  /** A trackpad's pinch, which browsers report as a wheel with Ctrl. Two fingers on the phone. */
  zoom(at: Point, dy: number): void {
    if (this.down.size > 0) return;
    this.leave();
    if (!this.pinch) {
      this.pinch = { at, spread: PINCH_SPREAD, stop: () => {} };
      this.fingers(TouchAction.down);
    }
    this.pinch.spread = Math.min(0.45, Math.max(0.01, this.pinch.spread * Math.exp(-dy / NOTCH)));
    this.fingers(TouchAction.move);
    this.pinch.stop();
    this.pinch.stop = this.after(PINCH_ENDS_MS, () => this.endPinch());
  }

  /** Nothing stays pressed when the pane loses its place, its link or the window's focus. */
  cancel(): void {
    this.leave();
    this.endPinch();
    this.long = null;
    for (const { id, at } of this.down.values()) this.touch(TouchAction.cancel, id, at);
    this.down.clear();
  }

  private endPinch(): void {
    if (!this.pinch) return;
    this.pinch.stop();
    this.fingers(TouchAction.up);
    this.pinch = null;
  }

  private fingers(action: number): void {
    const { at, spread } = this.pinch!;
    this.touch(action, 0, { nx: at.nx, ny: at.ny - spread });
    this.touch(action, 1, { nx: at.nx, ny: at.ny + spread });
  }

  private touch(action: number, id: number, at: Point): void {
    this.send([touch(this.stream, action, id, clamp(at.nx), clamp(at.ny))]);
  }
}
