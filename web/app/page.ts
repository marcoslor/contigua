/** One window: the whole of Contigua, or one app popped out or installed (docs/design/web-client.md §3, §4). */
import type { App } from "../core/apps.ts";
import { base64url, random } from "../core/bytes.ts";
import { qr } from "../core/qr.ts";
import type { Clip } from "../core/transfers.ts";
import { fileRefused, link, pullRefused, refusal, setup, type Said } from "../core/words.ts";
import { abilities, localNetwork } from "./can.ts";
import { el, fill, svg } from "./dom.ts";
import type { Answer, Ask, Can, Do, FromWindow, ToWindow, View, WindowKind } from "./messages.ts";
import { Pane, host, sizeFor } from "./pane.ts";
import { Rtc } from "./rtc.ts";
import { CODE, digitShape, mark, playDigit, shape } from "./shapes.ts";
import { Sound } from "./sound.ts";
import { store, type Installed } from "./store.ts";
import { vault } from "./vault.ts";

const ME = crypto.randomUUID();
const SAY_MS = 5_000;
/** A phone that answers within this is not announced: "Reaching…" is for one that takes longer. */
const QUIET_MS = 700;
/** Once in touch, the home waits this long for the phone's first words, so that it comes in whole. */
const WHOLE_MS = 500;
const IN_TOUCH = "contigua-in-touch";
const MIRROR = "Phone Mirror";

type InstallPrompt = Event & { prompt(): Promise<{ outcome: string }> };
type PipWindow = { requestWindow(o: { width: number; height: number }): Promise<Window> };
const pip = (window as unknown as { documentPictureInPicture?: PipWindow }).documentPictureInPicture;

/** `#pop=<app>,<window it came from>`, `#mirror`, `#search`. */
const hash = new URLSearchParams(location.hash.slice(1));
/** Where a browser gives a page every key in full screen. */
const keys = (navigator as unknown as { keyboard?: { lock?(): Promise<void>; unlock(): void } }).keyboard;
const popped = hash.has("pop") ? { app: Number(hash.get("pop")!.split(",")[0]), from: hash.get("pop")!.split(",")[1] ?? "" } : null;
const installedId = /^\/a\/([A-Za-z0-9_-]{8,32})\/$/.exec(location.pathname)?.[1] ?? null;
const root = document.body;

const button = (label: string, onclick: () => void, more: Record<string, unknown> = {}): HTMLButtonElement =>
  el("button", { type: "button", class: "b", onclick, ...more }, label);
const headline = (text: string): HTMLElement => el("h1", { class: "h" }, text);

class Page {
  private readonly port: MessagePort;
  private readonly rtc: Rtc;
  private readonly sound = new Sound();
  private readonly can: Can;
  private view!: View;
  private readonly panes = new Map<number, Pane>();
  /** The apps on the stage, first the one that has the keys. */
  private shown: number[] = [];
  private split = false;
  private at: "home" | "apps" | "clips" | "settings" = "home";
  private readonly icons = new Map<string, string>();
  private readonly iconsAsked = new Set<string>();
  private readonly answers = new Map<number, (a: Answer) => void>();
  private asks = 0;
  private lit: WakeLockSentinel | null = null;
  private installPrompt: InstallPrompt | null = null;
  private readonly installed: Installed | null;
  private pinned: { id: number; window: Window } | null = null;
  private temporary = false;
  private allowed = false;
  private claimed = false;
  private wanted: number | null = null;
  private hiddenLate: ReturnType<typeof setTimeout> | null = null;

  // The parts that stay: what is typed or focused in them is not thrown away by a new state.
  private readonly rail = el("nav", { class: "rail", "aria-label": "Apps" });
  private readonly main = el("main");
  private readonly stage = el("div", { class: "stage" });
  private readonly words = el("div", { class: "say", role: "status", "aria-live": "polite" });
  private readonly search = el("input", { class: "search", type: "search", placeholder: "Search apps", "aria-label": "Search apps", autocomplete: "off" });
  private readonly results = el("div", { class: "results", role: "listbox", "aria-label": "Apps" });
  private marked = 0;
  private stopSaying: ReturnType<typeof setTimeout> | null = null;
  private drawnKey = "";
  private place = "";
  /** Until the first picture: when it is drawn whatever is missing. */
  private quiet: { until: number; up: boolean; timer: ReturnType<typeof setTimeout> | null } | null = { until: performance.now() + QUIET_MS, up: false, timer: null };

  constructor(can: Can, installed: Installed | null) {
    this.can = can;
    this.installed = installed;
    const worker = new SharedWorker("/hub.js", { type: "module", name: "contigua" });
    this.port = worker.port;
    this.rtc = new Rtc((m, transfer) => this.tell(m, transfer));
    this.port.onmessage = ({ data }: MessageEvent<ToWindow>) => this.heard(data);
    // Held for as long as this window lives; the shared worker learns of a crash by its end.
    void navigator.locks.request(`contigua-window-${ME}`, () => new Promise(() => {}));
    const kind: WindowKind = popped || installed ? "app" : "main";
    void navigator.locks.query().then(() => this.tell({ t: "hi", window: ME, kind, visible: !document.hidden, can }));
    this.rail.hidden = true;
    root.append(this.rail, this.main, this.words);
    this.listen();
  }

  private tell(m: FromWindow, transfer: Transferable[] = []): void { this.port.postMessage(m, transfer); }
  private act(m: Do): void { this.tell({ t: "do", ...m }); }
  private ask(what: Ask): Promise<Answer> {
    const n = ++this.asks;
    this.tell({ t: "ask", n, what });
    return new Promise((done) => this.answers.set(n, done));
  }

  private heard(m: ToWindow): void {
    if (this.rtc.heard(m)) return;
    switch (m.t) {
      case "view":
        this.view = m.view;
        if (this.wanted !== null && this.mine.some((a) => a.id === this.wanted)) this.raise(this.wanted);
        else this.draw();
        this.keepPairing();
        return this.wish();
      case "vault": return void vault(m.what).catch(() => null).then((answer) => this.tell({ t: "vault", n: m.n, answer }));
      case "sound": return this.sound.set(m.on);
      case "audio": return this.sound.heard(m.type, m.payload);
      case "icon": {
        this.icons.set(m.pkg, m.png);
        for (const e of document.querySelectorAll<HTMLElement>(`[data-pkg="${CSS.escape(m.pkg)}"]`)) this.paint(e, m.png);
        return;
      }
      case "clip": return void this.copy(m.clip, true);
      case "raise": return this.raise(m.app);
      case "log": return this.saveLog(m.text);
      case "answered":
        this.answers.get(m.n)?.(m.answer);
        this.answers.delete(m.n);
    }
  }

  private listen(): void {
    addEventListener("pagehide", (e) => { if (!e.persisted) this.tell({ t: "bye" }); });
    addEventListener("pageshow", (e) => { if (e.persisted) location.reload(); }); // back from the browser's store, its connection gone
    document.addEventListener("visibilitychange", () => {
      this.tell({ t: "visible", on: !document.hidden });
      this.visibility();
      this.wake();
    });
    const unlock = (): void => { void this.sound.unlock().then((ok) => { if (ok) this.tell({ t: "canPlay" }); }, () => {}); };
    if (this.can.sound.length > 0) for (const type of ["pointerup", "keydown"]) addEventListener(type, unlock, { once: true, capture: true });
    addEventListener("beforeinstallprompt", (e) => {
      e.preventDefault();
      this.installPrompt = e as InstallPrompt;
      if (this.view) this.draw(true);
    });
    addEventListener("appinstalled", () => {
      this.installPrompt = null;
      this.draw(true);
    });
    addEventListener("keydown", (e) => this.key(e));
    addEventListener("hashchange", () => this.wish());
    // Opened again, the installed page is not loaded again: it hears the address instead.
    const { launchQueue } = window as unknown as { launchQueue?: { setConsumer(run: (p: { targetURL?: string }) => void): void } };
    launchQueue?.setConsumer(({ targetURL }) => { if (targetURL && !this.single) location.hash = new URL(targetURL).hash; });
    document.addEventListener("fullscreenchange", () => { if (!document.fullscreenElement) keys?.unlock(); });
    addEventListener("paste", (e) => this.paste(e));
    for (const type of ["dragover", "dragleave", "drop"] as const) addEventListener(type, (e) => this.drag(e));
    this.search.addEventListener("input", () => {
      this.marked = 0;
      this.drawResults();
    });
    matchMedia("(prefers-reduced-motion: reduce)").addEventListener("change", () => this.draw(true));
  }

  /** What the icon's menu asked for, once the phone is there (WEB-39). */
  private wish(): void {
    if (this.view?.link.at !== "up" || this.single) return;
    const what = location.hash;
    if (what !== "#mirror" && what !== "#search") return;
    history.replaceState(null, "", location.pathname);
    if (what === "#mirror") return this.openMirror();
    this.at = "home";
    this.draw();
    this.search.focus();
  }

  // ---- what is on the page ------------------------------------------------------------

  private get mine(): readonly App[] { return this.view.open.filter((a) => a.window === ME); }
  /** This window is one app and nothing else. */
  private get single(): boolean { return popped !== null || this.installed !== null; }

  private draw(again = false): void {
    const { view } = this;
    this.settle();
    this.progress();
    const { at } = view.link;
    if (this.waits()) return;
    remember(at === "up" && !view.temporary);
    // An app keeps its place through a dropped link: its own cover says so.
    const working = at === "up" || (this.mine.length > 0 && (at === "reaching" || at === "away"));
    const problem = view.link.at === "scan" && view.link.problem !== null;
    root.dataset["state"] = at === "up" ? "on" : at === "away" ? "off" : problem || at === "refused" || at === "setup" ? "need" : "look";
    const app = this.mine.find((a) => a.id === this.shown[0]);
    document.title = working && this.at === "apps" && app ? app.label : at === "up" ? "Contigua" : at === "away" ? "Out of reach" : at === "reaching" ? "Reaching…" : "Contigua";
    if (!working && at !== "reaching" && at !== "away") this.at = "home"; // a phone paired next starts there
    this.rail.hidden = !working || this.single;
    if (!this.rail.hidden) this.drawRail();
    this.wake();
    if (working && (this.at === "apps" || this.single)) {
      this.drawnKey = "";
      this.comes("stage");
      return this.drawStage();
    }
    for (const p of this.panes.values()) if (this.pinned?.id !== p.id) this.act({ do: "show", app: p.id, on: false });
    // A page is made again only when what it says has changed, so a field keeps its focus.
    const key = JSON.stringify([working ? this.at : view.link, view.phone, view.phones, view.state.battery, view.settings, view.playing, view.recent, view.apps.length,
      view.clips.map((c) => c.id), view.open.map((a) => a.id), this.temporary, this.allowed, this.installPrompt !== null]);
    if (key === this.drawnKey && !again) return;
    this.drawnKey = key;
    this.comes(working ? this.at : `${at} ${problem}`);
    if (!working) return fill(this.main, this.way());
    fill(this.main, this.at === "clips" ? this.clipboard() : this.at === "settings" ? this.settings() : this.home());
    if (this.at === "home" && !matchMedia("(pointer: coarse)").matches && !document.activeElement?.closest("dialog")) this.search.focus({ preventScroll: true });
  }

  /** A page comes in when it is another one, not when something on it is new. */
  private comes(place: string): void {
    this.main.classList.toggle("same", place === this.place);
    this.place = place;
  }

  /** Nothing is drawn yet, and what there is to draw will be out of date in a moment. */
  private waits(): boolean {
    const { quiet, view } = this;
    if (!quiet) return false;
    const { at } = view.link;
    if (at === "up" && !quiet.up) {
      quiet.up = true;
      quiet.until = performance.now() + WHOLE_MS;
    }
    if (quiet.timer !== null) clearTimeout(quiet.timer);
    const whole = view.state.battery !== null && view.apps.length > 0;
    const left = quiet.until - performance.now();
    if (left > 0 && (at === "reaching" || (at === "up" && !whole))) {
      quiet.timer = setTimeout(() => this.draw(), left + 1);
      return true;
    }
    this.quiet = null;
    return false;
  }

  /** Panes follow the apps this window has; the stage shows what there is. */
  private settle(): void {
    const { view } = this;
    if (popped && !this.claimed && view.open.some((a) => a.id === popped.app)) {
      this.claimed = true;
      this.act({ do: "claim", app: popped.app });
      this.shown = [popped.app];
      this.at = "apps";
    } else if (popped && this.panes.has(popped.app) && !this.mine.some((a) => a.id === popped.app)) {
      return close(); // it was closed, or put back
    } else if (this.installed && !this.claimed && view.link.at === "up") {
      this.claimed = true;
      const { pkg, label } = this.installed;
      this.at = "apps";
      this.act({ do: "open", what: { kind: "app", pkg }, label, size: this.size(false) });
    }
    const mine = new Map(this.mine.map((a) => [a.id, a]));
    for (const [id, pane] of this.panes) {
      if (mine.has(id)) continue;
      if (this.pinned?.id === id) this.pinned.window.close();
      pane.close();
      this.panes.delete(id);
    }
    for (const app of mine.values()) {
      const pane = this.panes.get(app.id);
      if (pane) pane.show(app, view);
      else this.panes.set(app.id, new Pane(app, view, {
        tell: (m, transfer) => this.tell(m, transfer),
        act: (m) => this.act(m),
        focused: (id) => this.focused(id),
        leave: () => (this.single ? (document.activeElement as HTMLElement | null)?.blur() : (this.rail.querySelector("button") as HTMLElement | null)?.focus()),
        icon: (pkg) => this.icon(pkg),
        say: (text) => this.say(text),
      }));
    }
    const here = this.shown.filter((id) => mine.has(id) && this.pinned?.id !== id);
    if (here.length === 0) {
      const next = [...mine.keys()].filter((id) => this.pinned?.id !== id).at(-1);
      if (next !== undefined) here.push(next);
      else if (this.at === "apps" && !this.single) this.at = "home";
    }
    this.shown = here;
  }

  private raise(id: number): void {
    if (!this.mine.some((a) => a.id === id)) {
      this.wanted = id; // the view that has it is on the way
      return;
    }
    this.wanted = null;
    this.at = "apps";
    const other = this.shown.find((s) => s !== id);
    this.shown = this.split && other !== undefined ? (this.shown.includes(id) ? this.shown : [id, other]) : [id, ...this.shown.filter((s) => s !== id)];
    window.focus();
    this.draw();
    this.panes.get(id)?.focus();
  }

  private focused(id: number): void {
    if (this.shown[0] === id || !this.shown.includes(id)) return;
    // The panes keep their sides; only the one with the keys changes.
    this.shown = [id, ...this.shown.filter((s) => s !== id)];
    this.drawRail();
  }

  private get visible(): number[] {
    const pair = this.split ? this.shown.slice(0, 2) : this.shown.slice(0, 1);
    return this.split && pair.length === 1 ? [...pair, ...this.mine.map((a) => a.id).filter((id) => !pair.includes(id) && this.pinned?.id !== id).slice(0, 1)] : pair;
  }

  private drawStage(): void {
    const ids = this.visible.sort((a, b) => a - b);
    if (ids.length === 0) {
      fill(this.main, this.single ? this.middle(mark(90, "in"), headline(this.view.phone?.name ?? "")) : this.home());
      return;
    }
    fill(this.main, this.stage);
    // A pane is never taken out and put back: that would drop its keyboard.
    for (const p of [...this.panes.values()]) if (this.pinned?.id !== p.id && p.root.parentNode !== this.stage) this.stage.append(p.root);
    for (const p of this.panes.values()) {
      if (this.pinned?.id === p.id) continue;
      p.root.hidden = !ids.includes(p.id);
      p.root.style.order = String(p.id);
      this.drawTools(p);
    }
    this.stage.classList.toggle("two", ids.length === 2);
    this.visibility();
    if (document.activeElement === document.body && this.shown[0] !== undefined) this.panes.get(this.shown[0])?.focus();
  }

  /** What nobody sees is paused; a window hidden for a blink is not. */
  private visibility(): void {
    if (this.hiddenLate !== null) clearTimeout(this.hiddenLate);
    this.hiddenLate = null;
    const tell = (): void => {
      const on = this.at === "apps" || this.single ? this.visible : [];
      for (const p of this.panes.values()) {
        const seen = this.pinned?.id === p.id || (!document.hidden && on.includes(p.id));
        this.act({ do: "show", app: p.id, on: seen });
      }
    };
    if (document.hidden) this.hiddenLate = setTimeout(tell, 500);
    else tell();
  }

  private drawTools(p: Pane): void {
    const app = p.showing;
    const key = [app.state.at, app.browser, app.pkg, app.what.kind, this.mine.length > 1, this.split, this.pinned?.id === p.id].join();
    if (p.tools.dataset["key"] === key) return;
    p.tools.dataset["key"] = key;
    const t = (label: string, run: () => void, help = ""): HTMLElement => el("button", { type: "button", onclick: run, title: help || label }, label);
    const nav = (action: "back" | "home" | "recents", label: string): HTMLElement => t(label, () => { this.act({ do: "nav", app: p.id, action }); p.focus(); });
    const live = app.state.at === "live";
    fill(p.tools,
      live && nav("back", "Back"),
      live && p.mirror && nav("home", "Home"),
      live && p.mirror && nav("recents", "Recents"),
      live && t("Copy from Phone", () => void this.pull(), "Copy what the phone has copied"),
      live && app.browser && t("Open Page Here", () => void this.openPage(p.id), "Open the page this app shows in a new tab"),
      !this.single && this.mine.length > 1 && t(this.split ? "One" : "Side by Side", () => {
        this.split = !this.split;
        this.draw();
      }),
      !popped && !this.installed && t("Pop Out", () => this.popOut(p)),
      popped && t("Put Back", () => this.act({ do: "putBack", app: p.id, to: popped.from })),
      keys?.lock && live && t("Full Screen", () => void this.fullScreen(p), "Every shortcut goes to the app. Hold Esc to leave."),
      pip && t("Keep on Top", () => void this.keepOnTop(p)),
      !this.single && app.pkg && live && "onbeforeinstallprompt" in window && t("Install", () => void this.install(app)),
      el("button", { type: "button", class: "x", "aria-label": `Close ${app.label}`, title: "Close", onclick: () => this.act({ do: "close", app: p.id }) }, svg("0 0 10 10", ["M1 1l8 8M9 1l-8 8"])),
    );
    p.tools.setAttribute("role", "toolbar");
    p.tools.setAttribute("aria-label", `${app.label}: Ctrl+Alt+Home leaves the app`);
  }

  private drawRail(): void {
    const { rail } = this;
    const visible = this.at === "apps" ? this.visible : [];
    // Made again only when it differs: a button replaced under a finger loses the click.
    const key = JSON.stringify([this.at, visible, this.mine.map((a) => [a.id, a.label, a.pkg]), this.view.settings.clipboard]);
    if (rail.dataset["key"] === key) return;
    rail.dataset["key"] = key;
    const item = (label: string, on: boolean, run: () => void, ...inside: Node[]): HTMLElement =>
      el("button", { type: "button", title: label, "aria-label": label, "aria-current": on ? "page" : undefined, onclick: run }, ...inside);
    const go = (at: Page["at"]) => () => {
      this.at = at;
      this.draw();
    };
    const focused = rail.contains(document.activeElement) ? [...rail.children].indexOf(document.activeElement!) : -1;
    fill(rail,
      item("Home", this.at === "home", go("home"), mark(26, "in")),
      ...this.mine.map((a) => item(a.label, visible.includes(a.id), () => this.raise(a.id), a.pkg ? this.icon(a.pkg) : svg("0 0 24 24", ["M8 3h8a1.500 1.500 0 0 1 1.500 1.500v15a1.500 1.500 0 0 1-1.500 1.500H8a1.500 1.500 0 0 1-1.500-1.500v-15A1.500 1.500 0 0 1 8 3zM11 18.500h2"], { class: "line" }))),
      el("span", { class: "gap" }),
      this.view.settings.clipboard && item("Clipboard", this.at === "clips", go("clips"), svg("0 0 24 24", ["M9 4.500H6.500V20.500h11V4.500H15M9 3h6v3.500H9z"], { class: "line" })),
      item("Settings", this.at === "settings", go("settings"), svg("0 0 24 24", ["M4 7h9M17 7h3M4 17h3M11 17h9M15 4.500v5M9 14.500v5"], { class: "line" })),
    );
    if (focused >= 0) (rail.children[focused] as HTMLElement | undefined)?.focus();
  }

  // ---- before there is a phone ----------------------------------------------------------

  private middle(...inside: (Node | null)[]): HTMLElement { return el("div", { class: "middle" }, ...inside); }
  private said(s: Said, ...buttons: (Node | null)[]): HTMLElement {
    return this.middle(mark(90, "out"), headline(s.title), s.line ? el("p", {}, s.line) : null, ...buttons);
  }

  private way(): HTMLElement {
    const { link: at, phone, phones } = this.view;
    const scan = (): void => this.act({ do: "scan", temporary: this.temporary });
    switch (at.at) {
      case "start":
        if (this.installed) return this.said({ title: "Pair your phone again" }, button("Pair", () => { location.href = "/home/"; }));
        if (!this.allowed) return this.middle(mark(90, "spin"));
        queueMicrotask(scan);
        return this.middle(mark(90, "spin"));
      case "scan": return at.problem ? this.said(refusal(at.problem, ""), button("Try Again", scan), this.goBack()) : this.scan(at.url);
      case "compare": {
        const still = matchMedia("(prefers-reduced-motion: reduce)").matches;
        const digits = el("div", { class: "digits", "aria-label": [...at.digits].join(" "), role: "text" },
          ...[...at.digits].map((d, i) => {
            const face = el("span");
            face.style.clipPath = shape(digitShape(d));
            const tile = el("div", { "aria-hidden": "true" }, face, el("b", {}, d));
            tile.style.animationDelay = face.style.animationDelay = `${i * CODE.arriveStepMs}ms`;
            if (!still) playDigit(tile, face, digitShape(d), i);
            return tile;
          }));
        digits.style.setProperty("--rest", shape("circle"));
        digits.style.setProperty("--small", String(CODE.arriveScale));
        return this.middle(headline("Same code on your phone?"), digits, el("p", {}, "Then tap Allow there."), button("Cancel", () => this.act({ do: "stopScan" }), { class: "b o" }));
      }
      case "setup": return this.said(setup(at.needs));
      case "refused": {
        const lost = at.code === "forgotten";
        return this.said(refusal(at.code, phone?.name ?? ""), lost ? button("Pair Again", scan) : button("Try Again", () => this.act({ do: "retry" })));
      }
      case "away": return this.middle(mark(110, "gone"), headline("Out of reach"), button("Try Again", () => this.act({ do: "retry" }), { class: "b o" }), phones.length > 1 ? this.others() : null);
      default: return this.middle(mark(110, "spin"), headline("Reaching…"), phones.length > 1 ? this.others() : null);
    }
  }

  private goBack(): HTMLElement | null {
    return this.view.phones.length > 0 ? button("Cancel", () => this.act({ do: "stopScan" }), { class: "b o" }) : null;
  }

  private scan(url: string | null): HTMLElement {
    const code = el("div", { class: "qr" });
    if (url) {
      const rows = qr(url);
      code.append(svg(`-3 -3 ${rows.length + 6} ${rows.length + 6}`, [rows.flatMap((r, y) => r.map((dark, x) => (dark ? `M${x} ${y}h1v1h-1z` : ""))).join("")], { role: "img", "aria-label": "QR code for your phone’s camera", "aria-hidden": "false" }));
    }
    const keep = el("input", { type: "checkbox", checked: this.temporary, onchange: () => {
      this.temporary = keep.checked;
      this.act({ do: "scan", temporary: this.temporary });
    } });
    return this.middle(headline("Scan with your phone"), code, el("label", { class: "check" }, keep, "Forget when I close this"), this.goBack());
  }

  private others(): HTMLElement {
    return el("div", { class: "phones" }, ...this.view.phones.filter((p) => p.id !== this.view.phone?.id)
      .map((p) => button(p.name || "Another phone", () => this.act({ do: "use", phone: p.id }), { class: "b o s" })));
  }

  // ---- home -------------------------------------------------------------------------------

  private home(): HTMLElement {
    const { state, phone } = this.view;
    const file = el("input", { type: "file", multiple: true, hidden: true, onchange: () => {
      if (file.files?.length) this.act({ do: "files", files: [...file.files], target: null });
      file.value = "";
    } });
    this.drawResults();
    return el("div", { class: "home" },
      el("header", {}, mark(52, "in"), headline("In touch"), el("span", { class: "gap" }),
        el("span", {}, phone?.name ?? ""), state.battery === null ? null : el("b", { "aria-label": `Battery ${state.battery} percent` }, `${state.battery} %`)),
      el("div", { class: "row" }, this.search, button(MIRROR, () => this.openMirror()), button("Send Files", () => file.click(), { class: "b o" }), file),
      this.results);
  }

  private get found(): { pkg: string; label: string }[] {
    const { apps, recent, open } = this.view;
    const want = this.search.value.trim().toLocaleLowerCase();
    if (!want) {
      const first = [...new Set([...open.flatMap((a) => a.pkg ?? []), ...recent])];
      const rest = apps.filter((a) => !first.includes(a.pkg));
      return [...first.flatMap((pkg) => apps.find((a) => a.pkg === pkg) ?? []), ...rest];
    }
    const score = (label: string): number => {
      const l = label.toLocaleLowerCase();
      return l.startsWith(want) ? 0 : l.split(/\s+/).some((w) => w.startsWith(want)) ? 1 : l.includes(want) ? 2 : 3;
    };
    return apps.map((a) => ({ a, s: score(a.label) })).filter(({ s }) => s < 3).sort((x, y) => x.s - y.s).map(({ a }) => a);
  }

  private drawResults(): void {
    const { found } = this;
    const searching = this.search.value.trim() !== "";
    const url = link(this.search.value);
    if (url) return fill(this.results, button("Open on Phone", () => this.openLink(url)));
    this.marked = Math.max(0, Math.min(this.marked, found.length - 1));
    const open = new Set(this.view.open.map((a) => a.pkg));
    fill(this.results, ...(found.length > 0 ? found.map((a, i) => el("button", {
      type: "button", class: `app${searching && i === this.marked ? " marked" : ""}${open.has(a.pkg) ? " live" : ""}`, role: "option", "aria-selected": searching && i === this.marked ? "true" : "false",
      onclick: () => this.openApp(a),
    }, this.icon(a.pkg), el("span", {}, a.label))) : searching ? [el("p", {}, "No app by that name")] : []));
  }

  private size(phone: boolean): ReturnType<typeof sizeFor> {
    const w = this.main.clientWidth - (this.single ? 0 : 8);
    return sizeFor(this.view, phone, w, this.main.clientHeight - (this.single ? 0 : 16) - 36, devicePixelRatio);
  }
  private openApp(a: { pkg: string; label: string }): void {
    this.search.value = "";
    this.act({ do: "open", what: { kind: "app", pkg: a.pkg }, label: a.label, size: this.size(false) });
  }
  private openMirror(): void { this.act({ do: "open", what: { kind: "phone" }, label: MIRROR, size: this.size(true) }); }
  private openLink(url: string): void {
    this.search.value = "";
    this.act({ do: "open", what: { kind: "link", url }, label: host(url), size: this.size(false) });
  }

  // ---- clipboard ---------------------------------------------------------------------------

  private clipboard(): HTMLElement {
    const { clips } = this.view;
    return el("div", { class: "sheet" }, el("header", {}, headline("Clipboard"), el("span", { class: "gap" }), button("Send Clipboard", () => void this.sendClipboard())),
      clips.length === 0 ? el("p", {}, "What you copy on the phone shows up here.") : null,
      ...clips.map((c) => {
        const inside = "text" in c ? el("span", { class: "text" }, c.text.slice(0, 400)) : el("img", { alt: "Copied image", src: URL.createObjectURL(c.image), onload: (e: Event) => URL.revokeObjectURL((e.target as HTMLImageElement).src) });
        return el("button", { type: "button", class: "clip", title: "Copy", onclick: () => void this.copy(c, false) }, inside, el("small", {}, c.from === "phone" ? "Phone" : "This computer"));
      }));
  }

  /** `quiet` is a copy that arrived by itself: where the browser wants a click, the list has it. */
  private async copy(what: Clip | { text: string } | { image: Blob }, quiet: boolean): Promise<void> {
    try {
      if ("text" in what) await navigator.clipboard.writeText(what.text);
      else await navigator.clipboard.write([new ClipboardItem({ "image/png": await png(what.image) })]);
      if (!quiet) this.say("Copied");
    } catch {
      if (!quiet) this.say("Your browser wants a click for that.", button("Copy", () => void this.copy(what, false), { class: "b s" }));
    }
  }

  private async pull(): Promise<void> {
    const got = await this.ask({ ask: "pull" });
    if (!got || !("kind" in got)) return this.say(pullRefused("unavailable"));
    if (got.kind === "text") return this.copy({ text: got.text }, false);
    if (got.kind === "image") return this.copy({ image: got.image }, false);
    this.say(pullRefused(got.kind));
  }

  private async sendClipboard(): Promise<void> {
    try {
      for (const item of await navigator.clipboard.read()) {
        const image = item.types.find((t) => t === "image/png");
        if (image) return this.act({ do: "sendClip", clip: await item.getType(image) });
        if (item.types.includes("text/plain")) {
          const text = await (await item.getType("text/plain")).text();
          if (text) return this.act({ do: "sendClip", clip: text });
        }
      }
      this.say("There is nothing to send.");
    } catch {
      this.say("Your browser didn’t let this page read the clipboard. Paste here instead.");
    }
  }

  private async openPage(app: number): Promise<void> {
    const got = await this.ask({ ask: "page", app });
    const url = got && "url" in got && got.url && /^https?:\/\//i.test(got.url) ? got.url : null;
    if (!url) return this.say("There is no page to open.");
    // `noopener` answers null whether it opened or not, so the link is offered as well.
    const tab = window.open(url, "_blank");
    if (tab) tab.opener = null;
    else this.say("Your browser held the tab back.", button("Open", () => window.open(url, "_blank", "noopener"), { class: "b s" }));
  }

  // ---- settings -----------------------------------------------------------------------------

  private settings(): HTMLElement {
    const { settings: s, phone, phones, playing, open } = this.view;
    const toggle = (label: string, on: boolean, change: (on: boolean) => void, note?: string): HTMLElement => {
      const box = el("input", { type: "checkbox", role: "switch", checked: on, onchange: () => change(box.checked) });
      return el("label", { class: "setting" }, el("span", {}, label, note ? el("small", {}, note) : null), box);
    };
    const live = open.some((a) => a.state.at === "live");
    const sound = this.can.sound.length === 0
      ? el("p", { class: "setting" }, "This browser can’t play your phone’s sound.")
      : toggle("Sound", s.sound && (playing || !live), (on) => this.act({ do: "set", sound: on }));
    return el("div", { class: "sheet" }, el("header", {}, headline("Settings")),
      sound,
      toggle("Clipboard", s.clipboard, (on) => this.act({ do: "set", clipboard: on }), "Shows what you copy on the phone, and copies it here where the browser allows it."),
      el("h2", {}, "Phones"),
      ...phones.map((p) => el("div", { class: "setting" }, el("span", {}, p.name || "Phone"),
        p.id === phone?.id ? button("Forget", () => this.sure(`Forget ${p.name || "this phone"}?`, "Forget", () => this.act({ do: "forget" })), { class: "b o s" }) : button("Use", () => this.act({ do: "use", phone: p.id }), { class: "b o s" }))),
      el("div", { class: "row" }, button("Add a Phone", () => this.act({ do: "scan", temporary: false }), { class: "b s" }),
        this.installPrompt ? button("Install Contigua", () => void this.prompt(), { class: "b s" }) : null,
        button("Save Log", () => this.act({ do: "log" }), { class: "b o s" })));
  }

  private sure(question: string, yes: string, run: () => void): void {
    const box = el("dialog", { onclose: () => box.remove() }, el("h2", { class: "h" }, question),
      el("div", { class: "row" }, button("Cancel", () => box.close(), { class: "b o" }), button(yes, () => { box.close(); run(); })));
    root.append(box);
    box.showModal();
  }

  private saveLog(text: string): void {
    const a = el("a", { href: URL.createObjectURL(new Blob([text], { type: "text/plain" })), download: "contigua-log.txt" });
    a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 1_000);
  }

  // ---- windows -------------------------------------------------------------------------------

  private popOut(p: Pane): void {
    const { width, height } = p.root.getBoundingClientRect();
    const opened = window.open(`/home/#pop=${p.id},${ME}`, "_blank", `popup,width=${Math.round(width)},height=${Math.round(height)}`);
    if (!opened) this.say("Your browser held the window back. Allow pop-ups for this page.");
  }

  private async keepOnTop(p: Pane): Promise<void> {
    if (this.pinned?.id === p.id) return this.pinned.window.close();
    this.pinned?.window.close();
    const { width, height } = p.root.getBoundingClientRect();
    let on: Window;
    try {
      on = await pip!.requestWindow({ width: Math.round(Math.min(width, 480)), height: Math.round(Math.min(height, 800)) });
    } catch {
      return this.say("Your browser held the window back.");
    }
    for (const sheet of document.querySelectorAll<HTMLLinkElement>('link[rel="stylesheet"]')) on.document.head.append(sheet.cloneNode());
    on.document.title = p.showing.label;
    on.document.body.className = "pinned";
    on.document.body.dataset["state"] = "on";
    on.document.body.append(p.root);
    p.root.hidden = false;
    this.pinned = { id: p.id, window: on };
    on.addEventListener("pagehide", () => {
      this.pinned = null;
      p.tools.dataset["key"] = "";
      if (this.panes.has(p.id)) this.raise(p.id);
    });
    p.tools.dataset["key"] = "";
    this.drawTools(p);
    this.draw();
    this.visibility();
    p.focus();
  }

  private async install(app: App): Promise<void> {
    const known = (await store.everyInstalled()).find((i) => i.pkg === app.pkg);
    const id = known?.id ?? base64url(random(16));
    this.act({ do: "installed", id, pkg: app.pkg!, label: app.label, icon: this.icons.get(app.pkg!) ?? "" });
    // Its own address is what the browser installs; that page offers it.
    setTimeout(() => {
      if (!window.open(`/a/${id}/`, "_blank")) this.say("Your browser held the window back. Allow pop-ups for this page.");
    }, 100);
  }

  private async prompt(): Promise<void> {
    await this.installPrompt?.prompt();
    this.installPrompt = null;
    this.draw(true);
  }

  /** Asked once, when there is something to lose. */
  private keepPairing(): void {
    if (this.asked || this.view.link.at !== "up" || this.view.temporary) return;
    this.asked = true;
    void navigator.storage.persist?.().catch(() => {});
  }
  private asked = false;

  private async fullScreen(p: Pane): Promise<void> {
    try {
      await p.root.requestFullscreen();
      await keys!.lock!();
    } catch { /* the browser said no, and shows that itself */ }
    p.focus();
  }

  /** The screen stays on while the phone's sound plays in a pane someone can see. */
  private wake(): void {
    const want = !document.hidden && this.view?.playing === true && this.at === "apps" && this.shown.length > 0;
    if (want && !this.lit && "wakeLock" in navigator) {
      void navigator.wakeLock.request("screen").then((l) => { this.lit = l; l.onrelease = () => { this.lit = null; }; }, () => {});
    } else if (!want && this.lit) void this.lit.release();
  }

  // ---- keys, paste and drops outside a pane -----------------------------------------------------

  private key(e: KeyboardEvent): void {
    if (this.at !== "home" || this.view?.link.at !== "up" || this.single || (e.target as Element).closest?.("dialog,.rail")) return;
    const { found } = this;
    if (e.key === "Escape" && this.search.value) {
      e.preventDefault();
      this.search.value = "";
    } else if (e.key === "Enter" && e.target === this.search && this.search.value.trim()) {
      const url = link(this.search.value);
      const app = found[this.marked];
      if (url) this.openLink(url);
      else if (app) this.openApp(app);
      return;
    } else if ((e.key === "ArrowDown" || e.key === "ArrowUp") && this.search.value.trim()) {
      e.preventDefault();
      this.marked += e.key === "ArrowDown" ? 1 : -1;
    } else if ((e.ctrlKey || e.metaKey) && e.code === "KeyF") {
      e.preventDefault();
      this.search.focus();
      return;
    } else if (e.key.length === 1 && !e.ctrlKey && !e.metaKey && !e.altKey && e.key !== " " && document.activeElement !== this.search) {
      this.search.focus(); // the letter lands in it
      return;
    } else return;
    this.drawResults();
    this.results.querySelector(".marked")?.scrollIntoView({ block: "nearest" });
  }

  private paste(e: ClipboardEvent): void {
    if ((e.target as Element).closest?.("textarea,input") || this.at !== "clips") return;
    const text = e.clipboardData?.getData("text/plain");
    const image = [...(e.clipboardData?.files ?? [])].find((f) => f.type === "image/png" || f.type === "image/jpeg");
    if (image ?? text) this.act({ do: "sendClip", clip: image ?? text! });
  }

  private drag(e: DragEvent): void {
    e.preventDefault(); // a file dropped beside a pane must not replace the page
    const over = [...this.panes.values()].find((p) => p.root.contains(e.target as Node));
    for (const p of this.panes.values()) p.root.classList.toggle("target", e.type === "dragover" && p === over);
    const data = e.dataTransfer;
    if (!data) return;
    if (e.type === "dragover") data.dropEffect = this.view?.link.at === "up" ? "copy" : "none";
    if (e.type !== "drop" || this.view?.link.at !== "up") return;
    if (over) return over.dropped(data);
    if (data.files.length > 0) return this.act({ do: "files", files: [...data.files], target: null });
    const url = link(data.getData("text/plain"));
    if (url) this.openLink(url);
  }

  // ---- small things ------------------------------------------------------------------------------

  private paint(e: HTMLElement, png: string): void {
    e.style.backgroundImage = `url("${png}")`;
    e.textContent = "";
  }

  private icon(pkg: string): HTMLElement {
    const label = this.view.apps.find((a) => a.pkg === pkg)?.label ?? "";
    const e = el("span", { class: "icon", "data-pkg": pkg, "aria-hidden": "true" }, label.slice(0, 1));
    const png = this.icons.get(pkg);
    if (png) this.paint(e, png);
    else if (!this.iconsAsked.has(pkg)) this.seen.observe(e);
    return e;
  }
  /** An icon is asked for when it comes into view: a phone has hundreds. */
  private readonly seen = new IntersectionObserver((entries) => {
    for (const { isIntersecting, target } of entries) {
      if (!isIntersecting) continue;
      this.seen.unobserve(target);
      const pkg = (target as HTMLElement).dataset["pkg"]!;
      this.act({ do: "icon", pkg });
    }
  }, { rootMargin: "200px" });

  private say(text: string, more?: HTMLElement): void {
    if (this.stopSaying !== null) clearTimeout(this.stopSaying);
    fill(this.words, el("div", {}, text, more));
    this.stopSaying = setTimeout(() => fill(this.words), SAY_MS);
  }

  /** Files on their way, over whatever the page shows. */
  private progress(): void {
    const { drop, refusedDrop } = this.view;
    if (refusedDrop) {
      this.say(fileRefused(refusedDrop.code, refusedDrop.name));
      this.act({ do: "dismissFiles" });
    } else if (drop) {
      if (this.stopSaying !== null) clearTimeout(this.stopSaying);
      const bar = el("progress", { max: drop.size, value: drop.done });
      fill(this.words, el("div", {}, drop.count > 1 ? `${drop.name}, ${drop.index} of ${drop.count}` : drop.name, bar, button("Cancel", () => this.act({ do: "cancelFiles" }), { class: "b s" })));
      this.stopSaying = setTimeout(() => fill(this.words), 60_000);
      this.sending = true;
    } else if (this.sending) {
      this.sending = false;
      this.say("Sent to your phone");
    }
  }
  private sending = false;

  /** The person has said yes to the browser's own question, or there is none. */
  allow(): void {
    this.allowed = true;
    if (this.view) this.draw(true);
  }
}

/** For early.ts, for as long as this tab lives. */
function remember(inTouch: boolean): void {
  try {
    if (inTouch) sessionStorage.setItem(IN_TOUCH, "1");
    else sessionStorage.removeItem(IN_TOUCH);
  } catch { /* no storage: a reload starts on the usual ground */ }
}

/** Clipboards take PNG alone. */
async function png(image: Blob): Promise<Blob> {
  if (image.type === "image/png") return image;
  const bitmap = await createImageBitmap(image);
  const canvas = new OffscreenCanvas(bitmap.width, bitmap.height);
  canvas.getContext("2d")!.drawImage(bitmap, 0, 0);
  bitmap.close();
  return canvas.convertToBlob({ type: "image/png" });
}

/** Fine light and dark specks, as both apps draw them (docs/design/one-look.md "Colour"). */
async function grain(): Promise<void> {
  const side = 1009; // a prime: a small tile shows its pattern
  const canvas = new OffscreenCanvas(side, side);
  const context = canvas.getContext("2d")!;
  const tile = context.createImageData(side, side);
  const pixels = new Uint32Array(tile.data.buffer);
  let state = 0x436f6e74;
  for (let i = 0; i < pixels.length; i++) {
    state ^= state << 13;
    state ^= state >>> 17;
    state ^= state << 5;
    const value = (state >>> 0) / 0xffffffff;
    pixels[i] = ((Math.abs(value - 0.5) * 2 * 28) << 24) | (value > 0.5 ? 0xffffff : 0);
  }
  context.putImageData(tile, 0, 0);
  const root = document.documentElement.style;
  root.setProperty("--grain-size", `${side / Math.max(1, devicePixelRatio)}px`); // a speck is one pixel of the screen
  root.setProperty("--grain-in", "1");
  root.setProperty("--grain", `url("${URL.createObjectURL(await canvas.convertToBlob())}")`);
}

async function open(): Promise<void> {
  setTimeout(() => void grain().catch(() => {}), 200);
  if ("serviceWorker" in navigator) void navigator.serviceWorker.register("/sw.js").catch(() => {});
  const still = (state: string, ...inside: (Node | string)[]): void => {
    root.dataset["state"] = state;
    fill(root, el("main", {}, el("div", { class: "middle" }, ...inside)));
  };
  const can = await abilities();
  if (!can) return still("need", mark(90, "out"), headline("This browser can’t show your phone"), el("p", {}, "Chrome, Edge, Firefox and Safari can, on a computer and up to date."));
  const installed = installedId ? (await store.installed(installedId).catch(() => undefined)) ?? null : null;
  if (installedId && !installed) return still("need", mark(90, "out"), headline("Pair your phone again"), button("Open Contigua", () => { location.href = "/home/"; }));
  if (installed) {
    document.querySelector('link[rel="manifest"]')?.setAttribute("href", `/a/${installed.id}/manifest.webmanifest`);
    document.title = installed.label;
  }
  const network = await localNetwork();
  if (network?.state === "denied") {
    network.onchange = () => location.reload();
    return still("need", mark(90, "out"), headline("Your browser keeps this page off your network"), el("p", {}, "Allow “Local network” for this page in the browser’s site settings, then reload."));
  }
  // A browser that reached the phone before does so again, whatever it calls that.
  const known = await store.phones().then((p) => p.length > 0, () => false);
  if (network?.state === "prompt" && !popped && !known) {
    await new Promise<void>((go) => still("look", mark(90, "in"), headline("Your browser will ask to reach your phone"), button("Continue", go)));
  }
  root.replaceChildren();
  const page = new Page(can, installed);
  page.allow();
}

void open();
