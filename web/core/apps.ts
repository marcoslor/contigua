/** The phone's apps this browser has open: one stream each, in one of its windows (WEB-20, WEB-22 to WEB-25). */
import type { Message } from "./frames.ts";
import type { WindowId } from "./carrier.ts";

export type What =
  | { readonly kind: "app"; readonly pkg: string }
  | { readonly kind: "phone" }
  | { readonly kind: "link"; readonly url: string }
  /** A task an open app started. */
  | { readonly kind: "task"; readonly pkg: string; readonly taskId: number };

export interface Size { readonly w: number; readonly h: number; readonly dpi: number }
export interface Rect { readonly x: number; readonly y: number; readonly w: number; readonly h: number }

export type AppState =
  | { readonly at: "opening" }
  | { readonly at: "live" }
  /** The phone said no; `code` is its word. */
  | { readonly at: "refused"; readonly code: string }
  /** Another computer has it. */
  | { readonly at: "moved"; readonly to: string };

export interface App {
  /** Its own for as long as it is open here; the stream changes with every try. */
  readonly id: number;
  readonly what: What;
  readonly window: WindowId;
  readonly stream: number;
  readonly state: AppState;
  readonly pkg: string | null;
  readonly label: string;
  readonly shown: boolean;
  /** It shows a page that could be opened here. */
  readonly browser: boolean;
  /** Where the picture sits in the frame. */
  readonly content: Rect | null;
}

interface Held { app: App; size: Size; asked: Size; answered: boolean; paused: boolean }

export interface AppsHooks {
  send(message: Message): void;
  changed(): void;
  /** Its picture and the memory of it are of no more use. */
  gone(app: App): void;
  /** Show this app: another one asked for it. */
  raise(id: number): void;
}

const sameSize = (a: Size, b: Size): boolean => a.w === b.w && a.h === b.h && a.dpi === b.dpi;
const str = (v: unknown): string | null => (typeof v === "string" ? v : null);

export class Apps {
  private readonly hooks: AppsHooks;
  private held: Held[] = [];
  private lastId = 0;
  private lastStream = 0;
  private up = false;

  constructor(hooks: AppsHooks) { this.hooks = hooks; }

  get list(): readonly App[] { return this.held.map((h) => h.app); }
  byStream(stream: number): App | undefined { return this.held.find((h) => h.app.stream === stream)?.app; }
  private find(id: number): Held | undefined { return this.held.find((h) => h.app.id === id); }

  /** Opens it, or finds the one that is open and gives it to the window that asked. */
  open(what: What, label: string, window: WindowId, size: Size): App {
    const same = this.held.find((h) =>
      what.kind === "phone" ? h.app.what.kind === "phone" : what.kind === "app" && h.app.pkg === what.pkg && h.app.what.kind !== "phone");
    if (same) {
      this.give(same.app.id, window);
      if (same.app.state.at === "moved" || same.app.state.at === "refused") this.again(same.app.id);
      return same.app;
    }
    this.lastId += 1;
    const pkg = "pkg" in what ? what.pkg : null;
    const app: App = { id: this.lastId, what, window, stream: 0, state: { at: "opening" }, pkg, label, shown: true, browser: false, content: null };
    const held: Held = { app, size, asked: size, answered: true, paused: false };
    this.held.push(held);
    this.ask(held, true);
    this.hooks.changed();
    return held.app;
  }

  /** Try again, or bring it here: a person asked, so it may leave another computer. */
  again(id: number): void {
    const held = this.find(id);
    if (!held || held.app.state.at === "live" || held.app.state.at === "opening") return;
    this.ask(held, true);
    this.hooks.changed();
  }

  give(id: number, window: WindowId): void { this.change(id, { window }); }

  close(id: number): void {
    const held = this.find(id);
    if (!held) return;
    if (this.up && (held.app.state.at === "live" || held.app.state.at === "opening")) this.hooks.send({ t: "window.close", stream: held.app.stream });
    this.drop(held);
  }

  closeWindow(window: WindowId): void {
    for (const h of [...this.held]) if (h.app.window === window) this.close(h.app.id);
  }

  clear(): void { for (const h of [...this.held]) this.drop(h); }

  show(id: number, shown: boolean): void {
    const held = this.find(id);
    if (!held || held.app.shown === shown) return;
    this.change(id, { shown });
    this.settle(held);
  }

  resize(id: number, size: Size): void {
    const held = this.find(id);
    if (!held) return;
    held.size = size;
    this.settle(held);
  }

  /** What an app may be sent: nothing while it opens, is away, or the link is down. */
  accepts(id: number): number | null {
    const app = this.find(id)?.app;
    return this.up && app?.state.at === "live" ? app.stream : null;
  }

  /** The same session goes on over a new connection: ask for whole pictures again. */
  resumed(): void {
    this.up = true;
    for (const h of this.held) {
      if (h.app.state.at === "live" && !h.paused) this.hooks.send({ t: "window.keyframe", stream: h.app.stream });
      this.settle(h);
    }
  }

  /** A new session knows no app: open them again, taking none from another computer (WIN-94). */
  began(): void {
    this.up = true;
    for (const h of this.held) if (h.app.state.at === "live" || h.app.state.at === "opening") this.ask(h, false);
    this.hooks.changed();
  }

  lost(): void { this.up = false; }

  /** True when the message was about an app. */
  heard(m: Message): boolean {
    const held = this.held.find((h) => h.app.stream === m["stream"]);
    switch (m.t) {
      case "window.opened":
        if (held?.app.state.at !== "opening") return true;
        this.change(held.app.id, { state: { at: "live" } });
        this.settle(held);
        return true;
      case "window.content":
        if (held) this.change(held.app.id, { content: { x: Number(m["x"]), y: Number(m["y"]), w: Number(m["w"]), h: Number(m["h"]) } });
        return true;
      case "window.title":
        if (held && held.app.what.kind !== "phone") {
          this.change(held.app.id, { pkg: str(m["pkg"]) ?? held.app.pkg, label: str(m["label"]) ?? held.app.label, browser: m["browser"] === true });
        }
        return true;
      case "window.resize.ack":
        if (held) {
          held.answered = true;
          this.settle(held);
        }
        return true;
      case "window.closed":
        if (!held) return true;
        if (m["reason"] === "moved_to_computer") this.change(held.app.id, { state: { at: "moved", to: str(m["name"]) ?? "" } });
        else this.drop(held);
        return true;
      case "window.task": {
        const other = this.byStream(Number(m["targetStream"]));
        if (other) this.hooks.raise(other.id);
        else if (held && typeof m["taskId"] === "number" && typeof m["pkg"] === "string") this.adopt(held, m["pkg"], m["taskId"], str(m["label"]));
        return true;
      }
      case "error": return held !== undefined && this.refused(held, str(m["code"]) ?? "", str(m["name"]));
      case "window.still": return true;
      default: return false;
    }
  }

  private adopt(from: Held, pkg: string, taskId: number, label: string | null): void {
    this.lastId += 1;
    const app: App = {
      id: this.lastId, what: { kind: "task", pkg, taskId }, window: from.app.window, stream: 0, state: { at: "opening" },
      pkg, label: label ?? pkg, shown: true, browser: false, content: null,
    };
    const held: Held = { app, size: from.size, asked: from.size, answered: true, paused: false };
    this.held.push(held);
    this.ask(held, true);
    this.hooks.raise(app.id);
    this.hooks.changed();
  }

  private refused(held: Held, code: string, name: string | null): boolean {
    if (code === "in_use") this.change(held.app.id, { state: { at: "moved", to: name ?? "" } });
    else if (held.app.state.at === "opening") this.change(held.app.id, { state: { at: "refused", code } });
    else if (code === "no_stream") this.drop(held);
    else return false;
    return true;
  }

  private ask(held: Held, take: boolean): void {
    this.lastStream += 1;
    const { size, app } = held;
    held.asked = size;
    held.answered = true;
    held.paused = false;
    held.app = { ...app, stream: this.lastStream, state: { at: "opening" }, content: null };
    if (!this.up) return; // `began` asks again
    const to = { stream: this.lastStream, w: size.w, h: size.h, dpi: size.dpi };
    const { what } = app;
    // A task is known to one session only. Later its app is asked for.
    if (what.kind === "task" && take && app.stream === 0) this.hooks.send({ t: "window.adopt", ...to, taskId: what.taskId, pkg: what.pkg });
    else if (what.kind === "phone") this.hooks.send({ t: "window.open", ...to, mode: "phone" });
    else if (what.kind === "link" && app.pkg === null) this.hooks.send({ t: "link.open", ...to, url: what.url, take });
    else this.hooks.send({ t: "window.open", ...to, pkg: app.pkg!, take });
  }

  /** Brings the phone to what this side wants: running or paused, and one size at a time. */
  private settle(held: Held): void {
    if (!this.up || held.app.state.at !== "live") return;
    const { stream, shown } = held.app;
    if (held.paused === shown) {
      held.paused = !shown;
      this.hooks.send({ t: shown ? "window.resume" : "window.pause", stream });
    }
    if (shown && held.answered && !sameSize(held.asked, held.size)) {
      held.asked = held.size;
      held.answered = false;
      this.hooks.send({ t: "window.resize", stream, ...held.size });
    }
  }

  private change(id: number, change: Partial<App>): void {
    const held = this.find(id);
    if (!held) return;
    held.app = { ...held.app, ...change };
    this.hooks.changed();
  }

  private drop(held: Held): void {
    this.held = this.held.filter((h) => h !== held);
    this.hooks.gone(held.app);
    this.hooks.changed();
  }
}
