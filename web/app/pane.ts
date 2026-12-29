/** One app on this page: its picture, its cover, and the keys and pointer that belong to it. */
import type { App, Size } from "../core/apps.ts";
import { Type } from "../core/frames.ts";
import { ask, askPhone, limits, place } from "../core/geometry.ts";
import { Pointers, press, readKey, type Point } from "../core/input.ts";
import { appRefused, link } from "../core/words.ts";
import type { FromDecoder, ToDecoder } from "./decoder.ts";
import { el, fill } from "./dom.ts";
import type { Do, FromWindow, View } from "./messages.ts";
import { mark } from "./shapes.ts";

export interface PaneHooks {
  tell(m: FromWindow, transfer?: Transferable[]): void;
  act(m: Do): void;
  /** The pane was clicked or tabbed into. */
  focused(id: number): void;
  /** Ctrl+Alt+Home. */
  leave(): void;
  icon(pkg: string): HTMLElement;
  say(text: string): void;
}

/** The size waits for the edge to rest; until then the last picture is scaled. */
const REST_MS = 120;
const MAC = /Mac/.test(navigator.platform);
const later = (ms: number, run: () => void): (() => void) => {
  const t = setTimeout(run, ms);
  return () => clearTimeout(t);
};

/** Before a pane exists its size is the stage's. */
export function sizeFor(view: View, phone: boolean, width: number, height: number, ratio: number): Size {
  const by = limits(view.device.encoder);
  const { screen } = view.device;
  return phone && screen ? askPhone(width, height, ratio, screen, by) : ask(width, height, ratio, by);
}

export class Pane {
  readonly id: number;
  readonly root: HTMLElement;
  /** Bar buttons that differ from window to window. */
  readonly tools = el("div", { class: "tools" });
  private readonly title = el("span", { class: "name" });
  private readonly body: HTMLElement;
  private readonly canvas = el("canvas", { role: "img" });
  private readonly cover = el("div", { class: "cover" });
  private readonly field: HTMLTextAreaElement;
  private readonly decoder: Worker;
  private readonly pointers: Pointers;
  private readonly watch: ResizeObserver;
  private readonly hooks: PaneHooks;
  private app: App;
  private view: View;
  private picture: { w: number; h: number } | null = null;
  private drawnStream = 0;
  private stopResize = (): void => {};
  private wheel: { at: Point; x: number; y: number } | null = null;
  private pointer = { x: 0, y: 0 };
  private cannot = false;
  private covered = "";

  constructor(app: App, view: View, hooks: PaneHooks) {
    this.id = app.id;
    this.decoder = new Worker("/decoder.js", { type: "module", name: `pane ${app.id}` });
    this.app = app;
    this.view = view;
    this.hooks = hooks;
    this.field = el("textarea", { class: "typing", rows: 1, spellcheck: false, autocapitalize: "off", autocomplete: "off" });
    this.body = el("div", { class: "screen" }, this.canvas, this.field, this.cover);
    this.root = el("section", { class: "pane", "data-app": app.id }, el("header", { class: "bar" }, this.title, this.tools), this.body);
    this.pointers = new Pointers((frames) => {
      for (const f of frames) hooks.tell({ t: "input", app: this.id, type: f.type, payload: f.payload });
    }, later);

    const canvas = this.canvas.transferControlToOffscreen();
    this.decoder.postMessage({ t: "canvas", canvas } satisfies ToDecoder, [canvas]);
    this.decoder.onmessage = ({ data }: MessageEvent<FromDecoder>) => {
      if (data.t === "cannot") this.cannot = true;
      else {
        this.picture = { w: data.w, h: data.h };
        this.drawnStream = this.app.stream;
        this.layout();
      }
      this.recover();
    };
    this.watch = new ResizeObserver(() => {
      this.layout();
      this.stopResize();
      this.stopResize = later(REST_MS, () => this.resize());
    });
    this.watch.observe(this.body);
    this.listen();
    this.connect();
    this.show(app, view);
  }

  /** Its own line to the shared worker, so a picture never waits behind the page. */
  private connect(): void {
    const { port1, port2 } = new MessageChannel();
    this.decoder.postMessage({ t: "port", port: port1 } satisfies ToDecoder, [port1]);
    this.hooks.tell({ t: "screen", app: this.id, port: port2 }, [port2]);
  }

  close(): void {
    this.watch.disconnect();
    this.stopResize();
    this.decoder.terminate();
    this.root.remove();
  }

  get mirror(): boolean { return this.app.what.kind === "phone"; }
  get showing(): App { return this.app; }
  private get live(): boolean { return this.app.state.at === "live" && this.view.link.at === "up"; }

  show(app: App, view: View): void {
    const wasLive = this.live;
    if (app.content !== this.app.content) this.decoder.postMessage({ t: "content", content: app.content } satisfies ToDecoder);
    this.app = app;
    this.view = view;
    this.title.textContent = app.label;
    this.canvas.setAttribute("aria-label", app.label);
    this.field.setAttribute("aria-label", app.label);
    if (wasLive && !this.live) this.release();
    this.recover();
  }

  // ---- the cover -----------------------------------------------------------------

  private recover(): void {
    const { app, view } = this;
    const drawn = this.drawnStream === app.stream && this.picture !== null;
    const { state } = app;
    let key = "";
    if (state.at === "refused") key = `refused ${state.code}`;
    else if (state.at === "moved") key = `moved ${state.to}`;
    else if (this.cannot) key = "cannot";
    else if (view.link.at !== "up") key = view.link.at === "away" ? "away" : "reaching";
    else if (!drawn) key = `opening ${app.label}`;
    else if (this.mirror && !view.state.screen) key = "dark";
    if (key === this.covered) return;
    this.covered = key;
    this.root.classList.toggle("covered", key !== "");
    this.cover.className = `cover ${key === "" ? "clear" : key.startsWith("opening") ? "look" : key.startsWith("refused") || key === "cannot" ? "need" : "held"}`;
    if (key === "") return; // it fades with what it said
    const again = (label: string): HTMLElement => el("button", { class: "b", onclick: () => this.hooks.act({ do: "again", app: this.id }) }, label);
    const h = (text: string): HTMLElement => el("h2", { class: "h" }, text);
    if (state.at === "refused") {
      const said = appRefused(state.code, app.label, this.mirror);
      fill(this.cover, h(said.title), said.line && el("p", {}, said.line), state.code !== "windows_unsupported" && again("Try Again"));
    } else if (state.at === "moved") fill(this.cover, h(state.to ? `Moved to ${state.to}` : "Moved to another computer"), again("Bring It Here"));
    else if (key === "cannot") fill(this.cover, h("This browser can’t show this picture"));
    else if (key === "dark") fill(this.cover, h("Screen off"));
    else if (key === "away") fill(this.cover, mark(90, "gone"), h("Out of reach"));
    else if (key === "reaching") fill(this.cover, mark(90, "spin"), h("Reaching…"));
    else fill(this.cover, el("div", { class: "alive" }, app.pkg ? this.hooks.icon(app.pkg) : mark(44, "in")), h(app.label));
    this.cover.setAttribute("role", "status");
  }

  // ---- its place -------------------------------------------------------------------

  private layout(): void {
    const { clientWidth: w, clientHeight: h } = this.body;
    if (!this.picture || w === 0) return;
    const at = place(this.mirror ? this.picture : this.stale() ? this.picture : { w, h }, { w, h });
    Object.assign(this.canvas.style, { left: `${at.x}px`, top: `${at.y}px`, width: `${at.w}px`, height: `${at.h}px` });
  }

  /** The picture is still of another shape than the pane: scaled whole, not stretched. */
  private stale(): boolean {
    const { clientWidth: w, clientHeight: h } = this.body;
    return Math.abs(this.picture!.w / this.picture!.h / (w / h) - 1) > 0.02;
  }

  private resize(): void {
    const { clientWidth: w, clientHeight: h } = this.body;
    if (w === 0 || h === 0) return; // hidden
    const ratio = this.root.ownerDocument.defaultView?.devicePixelRatio ?? 1;
    this.hooks.act({ do: "size", app: this.id, size: sizeFor(this.view, this.mirror, w, h, ratio) });
  }

  // ---- keys and pointer ---------------------------------------------------------------

  focus(): void { this.field.focus({ preventScroll: true }); }

  /** Nothing stays pressed and nothing half written is sent (WEB-29). */
  private release(): void {
    this.pointers.cancel();
    this.wheel = null;
    this.field.value = "";
    this.field.classList.remove("composing");
  }

  private at(e: MouseEvent): Point {
    const r = this.canvas.getBoundingClientRect();
    this.pointer = { x: e.clientX, y: e.clientY };
    return { nx: (e.clientX - r.left) / Math.max(1, r.width), ny: (e.clientY - r.top) / Math.max(1, r.height) };
  }

  private listen(): void {
    const { body, field, pointers } = this;
    body.addEventListener("pointerdown", (e) => {
      if (this.covered) return;
      e.preventDefault(); // keeps the field's focus
      this.focus();
      if (e.button === 3 || e.button === 1) {
        if (e.button === 3 || this.mirror) this.hooks.act({ do: "nav", app: this.id, action: e.button === 3 ? "back" : "home" });
        return;
      }
      if (e.button !== 0 && e.button !== 2) return;
      body.setPointerCapture(e.pointerId);
      pointers.press(e.pointerId, this.at(e), e.button === 2);
    });
    body.addEventListener("pointermove", (e) => {
      if (this.covered) return;
      for (const c of e.buttons ? (e.getCoalescedEvents?.() ?? [e]) : [e]) pointers.move(e.pointerId, this.at(c), e.pointerType === "mouse" ? "mouse" : "touch");
    });
    const up = (e: PointerEvent): void => pointers.release(e.pointerId);
    body.addEventListener("pointerup", up);
    body.addEventListener("pointercancel", up);
    body.addEventListener("pointerleave", () => pointers.leave());
    body.addEventListener("contextmenu", (e) => e.preventDefault());
    body.addEventListener("wheel", (e) => {
      e.preventDefault();
      if (this.covered) return;
      const unit = e.deltaMode === WheelEvent.DOM_DELTA_LINE ? 33 : e.deltaMode === WheelEvent.DOM_DELTA_PAGE ? 300 : 1;
      if (e.ctrlKey) return pointers.zoom(this.at(e), e.deltaY * unit);
      const first = this.wheel === null;
      this.wheel = { at: this.at(e), x: (this.wheel?.x ?? 0) + e.deltaX * unit, y: (this.wheel?.y ?? 0) + e.deltaY * unit };
      if (first) requestAnimationFrame(() => {
        const w = this.wheel;
        this.wheel = null;
        if (w) pointers.wheel(w.at, w.x, w.y);
      });
    }, { passive: false });

    field.addEventListener("focus", () => {
      this.root.classList.add("focused");
      this.hooks.focused(this.id);
    });
    field.addEventListener("blur", () => {
      this.root.classList.remove("focused");
      this.release();
    });
    field.addEventListener("keydown", (e) => this.key(e));
    field.addEventListener("compositionstart", () => {
      const r = body.getBoundingClientRect();
      field.style.left = `${Math.max(8, Math.min(r.width - 200, this.pointer.x - r.left))}px`;
      field.style.top = `${Math.max(8, Math.min(r.height - 40, this.pointer.y - r.top + 18))}px`;
      field.classList.add("composing");
    });
    const typed = (): void => {
      const text = field.value;
      field.value = "";
      field.classList.remove("composing");
      if (text && !this.covered) this.hooks.act({ do: "text", app: this.id, text });
    };
    field.addEventListener("compositionend", () => queueMicrotask(typed)); // the finished text is in the field just after
    field.addEventListener("input", (e) => { if (!(e as InputEvent).isComposing) typed(); });
    field.addEventListener("paste", (e) => this.paste(e));
  }

  private key(e: KeyboardEvent): void {
    if (e.isComposing && e.code === "Escape") {
      // Esc drops what was being written; the input method's end then finds nothing.
      this.field.value = "";
      return;
    }
    const got = readKey({ code: e.code, key: e.key, ctrl: e.ctrlKey, shift: e.shiftKey, alt: e.altKey, meta: e.metaKey, composing: e.isComposing || e.keyCode === 229 }, MAC);
    if (got.to === "text" || got.to === "browser") return;
    e.preventDefault();
    e.stopPropagation();
    if (got.to === "page") return this.hooks.leave();
    if (this.covered) {
      if (e.code === "Enter") this.cover.querySelector("button")?.click();
      return;
    }
    if (got.to === "back") return this.hooks.act({ do: "nav", app: this.id, action: "back" });
    for (const f of press(0, got.keycode, got.meta)) this.hooks.tell({ t: "input", app: this.id, type: Type.KEY, payload: f.payload });
  }

  private paste(e: ClipboardEvent): void {
    e.preventDefault();
    const data = e.clipboardData;
    if (!data || this.covered) return;
    const image = [...data.files].find((f) => /^image\/(png|jpeg)$/.test(f.type));
    if (image) return this.hooks.act({ do: "pasteImage", app: this.id, image });
    if (data.files.length > 0) return this.hooks.say("Drop files on the app to send them.");
    const text = data.getData("text/plain");
    if (text) this.hooks.act({ do: "text", app: this.id, text });
  }

  /** Files or an address dropped on this pane. */
  dropped(data: DataTransfer): void {
    if (this.covered) return;
    if (data.files.length > 0) return this.hooks.act({ do: "files", files: [...data.files], target: this.mirror ? null : this.app.pkg });
    const url = link(data.getData("text/uri-list").split("\n").find((l) => !l.startsWith("#")) ?? data.getData("text/plain"));
    if (url) this.hooks.act({ do: "open", what: { kind: "link", url }, label: host(url), size: sizeFor(this.view, false, this.body.clientWidth, this.body.clientHeight, devicePixelRatio) });
  }
}

export const host = (url: string): string => (/^https?:/i.test(url) ? new URL(url).hostname : url.split(":")[0]!);
