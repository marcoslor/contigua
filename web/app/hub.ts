/**
 * The shared worker: one session with the phone for every window of this browser
 * (docs/design/web-client.md §6). Windows lend it a connection and show what it says.
 */
import { Apps, type App } from "../core/apps.ts";
import { base64url, hex, random } from "../core/bytes.ts";
import { GRACE_MS, initial, step, type Carrier, type CarrierAction, type CarrierEvent, type WindowId } from "../core/carrier.ts";
import { ProtocolError, Type, type Bytes, type Frame, type Message } from "../core/frames.ts";
import type { Shake } from "../core/handshake.ts";
import { back } from "../core/input.ts";
import * as notes from "../core/notes.ts";
import { newIdentity, type Identity, type PublicIdentity } from "../core/proof.ts";
import { fromNote, toNote } from "../core/sdp.ts";
import { Session, type Wire } from "../core/session.ts";
import { Transfers } from "../core/transfers.ts";
import { Link } from "./link.ts";
import * as meet from "./meet.ts";
import type { Answer, Ask, Can, Do, FromWindow, Link as Shown, PhoneApp, ToScreen, ToWindow, Vault, VaultAnswer, View, WindowKind } from "./messages.ts";
import { store, type KnownPhone, type Settings } from "./store.ts";

declare const self: { onconnect: ((e: MessageEvent) => void) | null };

interface Win { readonly id: WindowId; readonly port: MessagePort; readonly kind: WindowKind; readonly can: Can; visible: boolean; canPlay: boolean }
/** One try, from asking a window for an offer to its end. */
interface Dial { readonly n: number; readonly window: WindowId; readonly join: boolean; readonly scan: Scan | null; readonly stop: AbortController; link: Link | null; answer: ((sdp: string) => void) | null }
interface Scan { readonly temporary: boolean }

/** The offer is made again before the server lets the invitation go. */
const RENEW_BEFORE_MS = 20_000;
const CONNECT_MS = 15_000;
/** "Reaching…" turns into "Out of reach" when a try has failed and this long has gone by. */
const AWAY_MS = 10_000;
const KEY_MS = 500;
const RECENT = 6;
const NO_LONGER = new Set(["not_paired", "forgotten", "bad_pin"]);

const after = (ms: number, run: () => void): (() => void) => {
  const t = setTimeout(run, ms);
  return () => clearTimeout(t);
};

class Hub {
  private readonly windows = new Map<WindowId, Win>();
  private phones: KnownPhone[] = [];
  private phone: KnownPhone | null = null;
  private settings: Settings = { sound: true, clipboard: false, last: null, clientId: crypto.randomUUID() };
  private carrier: Carrier = initial;
  private shown: Shown = { at: "start" };
  private scan: { how: Scan; url: string | null; problem: string | null; renew: () => void } | null = null;
  private temporary = false;
  /** Who we are to a phone that is to forget us. */
  private passing: Identity | null = null;
  private vaults = 0;
  private readonly vaulted = new Map<number, (a: VaultAnswer) => void>();

  private dials = 0;
  private dial: Dial | null = null;
  private session: Session | null = null;
  private stopBackoff = (): void => {};
  private stopGrace = (): void => {};
  private stopAway = (): void => {};
  private waitingForEyes = false;

  private device: View["device"] = { screen: null, encoder: null };
  private state: View["state"] = { battery: null, charging: false, locked: false, screen: true };
  private installedApps: PhoneApp[] = [];
  private recent: string[] = [];
  private readonly icons = new Map<string, string | null>();
  private readonly screens = new Map<number, MessagePort>();
  private readonly configs = new Map<number, { stream: number; payload: Bytes }>();
  private readonly keyAsked = new Map<number, number>();
  private audioOn = false;
  private audioConfig: Bytes | null = null;
  private player: WindowId | null = null;
  private pages = new Map<number, (url: string | null) => void>();
  private lastSeq = 0;
  private readonly log: string[] = [];
  private queued = false;

  private readonly apps = new Apps({
    send: (m) => this.session?.send(m),
    changed: () => this.changed(),
    gone: (app) => {
      this.screens.get(app.id)?.close();
      for (const map of [this.screens, this.configs, this.keyAsked]) map.delete(app.id);
    },
    raise: (id) => {
      const app = this.app(id);
      if (app) this.to(app.window, { t: "raise", app: id });
    },
  });
  private readonly transfers = new Transfers({
    send: (m) => this.session?.send(m),
    frame: (f) => this.session?.sendFrame(f),
    bulk: (f) => this.session?.sendBulk(f) ?? new Promise(() => {}),
    after,
    arrived: (clip) => { for (const w of this.windows.values()) if (w.visible) this.to(w.id, { t: "clip", clip }); },
    changed: () => this.changed(),
  });

  async start(): Promise<void> {
    const [phones, settings, keys] = await Promise.all([store.phones(), store.settings(), store.keyIds()]).catch((): [KnownPhone[], undefined, IDBValidKey[]] => [[], undefined, []]);
    this.phones = phones.filter((p) => keys.includes(hex(p.me.fingerprint)));
    if (settings) this.settings = settings;
    this.transfers.enable(this.settings.clipboard);
    this.phone = this.phones.find((p) => p.id === this.settings.last) ?? this.phones[0] ?? null;
    this.note(`start phones=${this.phones.length}`);
    if (this.phone) {
      this.shown = { at: "reaching" };
      this.feed({ type: "known" });
    }
    this.changed();
  }

  // ---- windows -----------------------------------------------------------------

  join(port: MessagePort): void {
    let win: Win | null = null;
    const bye = (): void => {
      if (win) this.closed(win.id);
      win = null;
      port.close();
    };
    port.onmessage = ({ data }: MessageEvent<FromWindow>) => {
      if (data.t === "hi") {
        win = { id: data.window, port, kind: data.kind, can: data.can, visible: data.visible, canPlay: false };
        this.windows.set(win.id, win);
        // A window that crashed says nothing, but the browser lets its lock go.
        void navigator.locks.request(`contigua-window-${win.id}`, { mode: "shared" }, () => {}).then(bye);
        this.feed({ type: "opened", window: win.id });
        this.eyes();
        this.to(win.id, { t: "view", view: this.view() });
        for (const [pkg, png] of this.icons) if (png) this.to(win.id, { t: "icon", pkg, png });
      } else if (data.t === "bye") bye();
      else if (win) this.from(win, data);
    };
  }

  private closed(id: WindowId): void {
    if (!this.windows.delete(id)) return;
    if (this.player === id) this.player = null;
    this.feed({ type: "closed", window: id });
    if (this.dial?.window === id) this.endDial();
    if (this.scan && this.dial === null) this.invite();
    this.sound();
    this.changed();
  }

  private to(window: WindowId, message: ToWindow, transfer: Transferable[] = []): void {
    this.windows.get(window)?.port.postMessage(message, transfer);
  }

  private from(win: Win, m: Exclude<FromWindow, { t: "hi" | "bye" }>): void {
    switch (m.t) {
      case "visible":
        win.visible = m.on;
        if (m.on) this.eyes();
        return;
      case "canPlay":
        win.canPlay = true;
        this.sound();
        return;
      case "offer": return this.dial?.n === m.dial ? void this.meet(this.dial, m.sdp) : undefined;
      case "opened": {
        const { dial } = this;
        if (dial?.n === m.dial) dial.link?.open().catch(() => this.dialEnded(dial));
        return;
      }
      case "vault":
        this.vaulted.get(m.n)?.(m.answer);
        return void this.vaulted.delete(m.n);
      case "closed": return this.dial?.n === m.dial ? this.dialEnded(this.dial) : undefined;
      case "data": return this.dial?.n === m.dial ? this.dial.link?.read(m.channel, m.bytes) : undefined;
      case "input": {
        const stream = this.apps.accepts(m.app);
        if (stream !== null) this.session?.sendFrame({ type: m.type, stream, payload: m.payload });
        return;
      }
      case "screen": return this.screen(m.app, m.port);
      case "ask": return void this.asked(m.what).then((answer) => this.to(win.id, { t: "answered", n: m.n, answer }));
      case "do": return this.act(win, m);
    }
  }

  private act(win: Win, m: Do): void {
    switch (m.do) {
      case "scan": return this.startScan({ temporary: m.temporary });
      case "stopScan": return this.stopScan();
      case "retry":
        this.stopBackoff();
        this.waitingForEyes = false;
        if (this.carrier.phase === "none" && this.phone) this.feed({ type: "known", window: win.id });
        this.feed({ type: "backoffOver" });
        return;
      case "forget": return this.forget();
      case "use": return this.use(m.phone);
      case "open": {
        const app = this.apps.open(m.what, m.label, win.id, m.size);
        if (app.pkg) this.recent = [app.pkg, ...this.recent.filter((p) => p !== app.pkg)].slice(0, RECENT);
        this.to(win.id, { t: "raise", app: app.id });
        this.sound();
        return this.changed();
      }
      case "claim": return this.apps.give(m.app, win.id);
      case "putBack": {
        const whole = [...this.windows.values()].filter((w) => w.kind === "main");
        const target = whole.find((w) => w.id === m.to) ?? whole.find((w) => w.visible) ?? whole[0];
        if (!target) return;
        this.apps.give(m.app, target.id);
        return this.to(target.id, { t: "raise", app: m.app });
      }
      case "again": return this.apps.again(m.app);
      case "close":
        this.apps.close(m.app);
        return this.sound();
      case "show":
        this.apps.show(m.app, m.on);
        return this.sound();
      case "size": return this.apps.resize(m.app, m.size);
      case "nav": {
        const stream = this.apps.accepts(m.app);
        if (stream !== null) this.session?.send(m.action === "back" ? back(stream) : { t: "nav", stream, action: m.action });
        return;
      }
      case "text": {
        const stream = this.apps.accepts(m.app);
        if (stream !== null && m.text) this.session?.send({ t: "text", stream, text: m.text });
        return;
      }
      case "pasteImage": {
        const stream = this.apps.accepts(m.app);
        if (stream !== null) void this.transfers.paste(stream, m.image);
        return;
      }
      case "files": return this.session?.connected ? void this.transfers.files(m.files, m.target) : undefined;
      case "cancelFiles": return this.transfers.cancel();
      case "dismissFiles": return this.transfers.dismiss();
      case "sendClip": return this.session?.connected ? void this.transfers.give(m.clip) : undefined;
      case "set": return this.set(m);
      case "icon": return this.icon(m.pkg);
      case "installed":
        if (this.phone) void store.keepInstalled({ id: m.id, pkg: m.pkg, label: m.label, icon: m.icon, phone: this.phone.id });
        return;
      case "log": return this.to(win.id, { t: "log", text: this.log.join("\n") });
    }
  }

  private set(s: { sound?: boolean; clipboard?: boolean }): void {
    this.settings = { ...this.settings, ...(s.sound !== undefined && { sound: s.sound }), ...(s.clipboard !== undefined && { clipboard: s.clipboard }) };
    if (s.clipboard !== undefined) {
      this.transfers.enable(s.clipboard);
      this.transfers.announce();
    }
    this.save();
    this.sound();
    this.changed();
  }

  private save(): void { if (!this.temporary) void store.keepSettings(this.settings).catch(() => {}); }

  // ---- meeting -----------------------------------------------------------------

  private startScan(how: Scan): void {
    if (this.scan && this.scan.problem === null && this.scan.how.temporary === how.temporary) return; // another window asked
    this.feed({ type: "left" });
    this.apps.clear();
    this.endDial();
    this.scan?.renew();
    this.scan = { how, url: null, problem: null, renew: () => {} };
    this.invite();
  }

  private stopScan(): void {
    this.scan?.renew();
    this.scan = null;
    this.endDial();
    if (this.phone) {
      this.shown = { at: "reaching" };
      this.feed({ type: "known" });
    } else this.shown = { at: "start" };
    this.changed();
  }

  /** A new offer and QR, in a window someone is looking at. */
  private invite(): void {
    const { scan } = this;
    if (!scan) return;
    this.showScan();
    const window = [...this.windows.values()].find((w) => w.visible);
    if (!window) {
      this.waitingForEyes = true;
      return;
    }
    scan.problem = null;
    this.newDial(window.id, false, scan.how);
  }

  private showScan(): void {
    const { scan } = this;
    if (!scan) return;
    this.shown = { at: "scan", url: scan.url, temporary: scan.how.temporary, problem: scan.problem };
    this.changed();
  }

  /** The scan came to nothing: say why, and wait for the person. */
  private scanFailed(code: string): void {
    if (!this.scan) return;
    this.scan.renew();
    this.scan.url = null;
    this.scan.problem = code;
    this.showScan();
  }

  private newDial(window: WindowId, join: boolean, scan: Scan | null): void {
    this.endDial();
    this.dial = { n: ++this.dials, window, join, scan, stop: new AbortController(), link: null, answer: null };
    this.note(`dial ${this.dial.n} ${scan ? "scan" : join ? "join" : "new"}`);
    this.to(window, { t: "dial", dial: this.dial.n });
  }

  private async meet(dial: Dial, sdp: string): Promise<void> {
    const { signal } = dial.stop;
    try {
      const offer = toNote(sdp);
      const answer = dial.scan ? await this.byScan(dial, offer) : await this.byNote(offer, signal);
      if (signal.aborted) return;
      const me = await this.identity(dial);
      if (signal.aborted) return;
      this.prepare(dial, me, { browser: offer.fingerprint, phone: answer.fingerprint });
      this.to(dial.window, { t: "answer", dial: dial.n, sdp: fromNote(answer, "active") });
      const slow = after(CONNECT_MS, () => { if (dial.link?.phase === "proving") this.dialEnded(dial); });
      signal.addEventListener("abort", slow);
    } catch (e) {
      if (signal.aborted) return;
      if (!(e instanceof meet.MeetError) && !(e instanceof ProtocolError)) throw e;
      this.note(`meet failed ${e instanceof meet.MeetError ? e.status : "note"}`);
      this.dialEnded(dial, "server");
    }
  }

  /** One that is to be forgotten is never stored, so it lives here, whichever window lends the connection. */
  private async identity(dial: Dial): Promise<Identity> {
    if (dial.scan?.temporary) return newIdentity();
    if (!dial.scan && this.temporary) return this.passing!;
    const me = dial.scan ? await this.vault(dial.window, { do: "make" }) as PublicIdentity | null : this.phone!.me;
    if (!me) throw new meet.MeetError(0);
    return {
      ...me,
      sign: async (bytes) => {
        const signed = await this.vault(dial.window, { do: "sign", id: hex(me.fingerprint), bytes }) as { sig: Bytes } | null;
        if (!signed) throw new ProtocolError("no key");
        return signed.sig;
      },
    };
  }

  private vault(window: WindowId, what: Vault): Promise<VaultAnswer> {
    const n = ++this.vaults;
    this.to(window, { t: "vault", n, what });
    return new Promise((done) => this.vaulted.set(n, done));
  }

  private async byNote(offer: notes.Note, signal: AbortSignal): Promise<notes.Note> {
    const { noteKey, meet: address } = this.phone!;
    const sealed = await notes.seal(noteKey, "offer", address, offer);
    return notes.open(noteKey, "answer", address, await meet.note(address, sealed, signal));
  }

  private async byScan(dial: Dial, offer: notes.Note): Promise<notes.Note> {
    const key = random(16);
    const { signal } = dial.stop;
    const { id, seconds } = await meet.invite(await notes.seal(key, "offer", "invitation", offer), signal);
    const { scan } = this;
    if (signal.aborted || !scan) throw new meet.MeetError(0);
    scan.url = `${location.origin}/p#i=${id}&k=${base64url(key)}`;
    this.showScan();
    scan.renew = after(seconds * 1000 - RENEW_BEFORE_MS, () => this.invite());
    const sealed = await meet.answerTo(id, signal);
    scan.renew();
    return notes.open(key, "answer", "invitation", sealed);
  }

  private prepare(dial: Dial, me: Identity, ends: { browser: Bytes; phone: Bytes }): void {
    const can = this.windows.get(dial.window)!.can;
    const temporary = dial.scan ? dial.scan.temporary : this.temporary;
    const wire: Wire = {
      send: (bytes) => { if (this.dial === dial) this.to(dial.window, { t: "send", dial: dial.n, bytes }); },
      close: () => this.dialEnded(dial),
    };
    const hello = { clientId: this.settings.clientId, name: can.name, codecs: can.codecs, temporary, join: dial.join && this.session ? this.session.id : null };
    dial.link = new Link(me, dial.scan ? null : this.phone!.pin, ends, hello, {
      send: wire.send,
      close: wire.close,
      state: (s) => { if (this.dial === dial) this.shook(dial, s); },
      pin: ({ fingerprint, noteKey, meet: address }) => {
        const phone: KnownPhone = { id: hex(fingerprint), name: "", pin: fingerprint, noteKey, meet: address, me: { point: me.point, fingerprint: me.fingerprint } };
        this.passing = dial.scan!.temporary ? me : null;
        const kept = [this.keep(phone, dial.scan!.temporary), ...(dial.scan!.temporary ? [] : [this.vault(dial.window, { do: "keep", id: hex(me.fingerprint) })])];
        // Paired: from here on this is the known phone's connection, whatever comes of it.
        this.scan = null;
        this.feed({ type: "known", window: dial.window });
        return Promise.all(kept).then(() => {});
      },
      begin: (welcome, path) => this.begin(dial, welcome, path, wire),
      frame: (frame) => this.frame(dial, frame),
    });
  }

  private shook(dial: Dial, s: Shake): void {
    this.note(`handshake ${s.phase}${s.phase === "closed" ? ` ${s.code}` : ""}`);
    if (s.phase === "comparing") this.shown = { at: "compare", digits: s.code };
    if (s.phase === "setup") this.shown = { at: "setup", needs: s.needs };
    if (s.phase === "closed") return this.dialEnded(dial, s.code);
    this.changed();
  }

  /** A try or a connection is over. `code` is the phone's word, `server` ours for the way there, or none. */
  private dialEnded(dial: Dial, code = "lost"): void {
    if (this.dial !== dial) return;
    this.endDial();
    if (dial.scan && this.scan) return this.scanFailed(code);
    if (NO_LONGER.has(code)) {
      this.forgotten();
      return;
    }
    if (dial.join && code === "no_session") {
      this.feed({ type: "graceOver" });
      if (this.dial) return; // the new try has begun
    }
    if (code !== "lost" && code !== "server" && code !== "busy" && code !== "protocol" && code !== "no_session") this.shown = { at: "refused", code };
    else if (this.shown.at === "refused" || this.shown.at === "setup") this.shown = { at: "reaching" };
    this.feed({ type: "failed" });
    this.changed();
  }

  private endDial(): void {
    const { dial } = this;
    if (!dial) return;
    this.dial = null;
    dial.stop.abort();
    this.to(dial.window, { t: "hang", dial: dial.n });
    if (this.session?.connected) {
      this.session.detach();
      this.apps.lost();
    }
  }

  // ---- the session ---------------------------------------------------------------

  private feed(event: CarrierEvent): void {
    const { state, actions } = step(this.carrier, event);
    this.carrier = state;
    for (const action of actions) this.carry(action);
  }

  private carry(action: CarrierAction): void {
    switch (action.type) {
      case "dial":
        if (this.dial?.scan && this.dial.window === action.window) return; // the scan's own connection carries on
        return this.newDial(action.window, action.join, null);
      case "backoff":
        this.stopBackoff = after(action.ms, () => {
          if ([...this.windows.values()].some((w) => w.visible)) this.feed({ type: "backoffOver" });
          else this.waitingForEyes = true;
        });
        if (this.shown.at === "reaching") {
          this.stopAway();
          this.stopAway = after(AWAY_MS, () => {
            if (this.shown.at !== "reaching" || this.session?.connected) return;
            this.shown = { at: "away" };
            this.changed();
          });
        }
        return;
      case "startGrace":
        this.stopGrace = after(GRACE_MS, () => this.feed({ type: "graceOver" }));
        this.shown = { at: "reaching" };
        return this.changed();
      case "stopTimers":
        this.stopBackoff();
        this.stopGrace();
        this.stopAway();
        return;
      case "resume": return this.apps.resumed();
      case "begin": return this.apps.began();
      case "closeApps": return this.apps.closeWindow(action.window);
      case "end":
        this.endDial();
        return this.dropSession();
      case "wipe": return;
    }
  }

  /** Someone looks at the page again: what waited for that goes on. */
  private eyes(): void {
    if (!this.waitingForEyes) return;
    this.waitingForEyes = false;
    if (this.scan) this.invite();
    else this.feed({ type: "backoffOver" });
  }

  private dropSession(): void {
    this.session?.detach();
    this.session = null;
    this.transfers.ended();
    this.audioOn = false;
    this.audioConfig = null;
    for (const done of this.pages.values()) done(null);
    this.pages.clear();
  }

  private begin(dial: Dial, welcome: Message, path: string, wire: Wire): void {
    const id = String(welcome["session"]);
    const device = (welcome["device"] ?? {}) as Record<string, unknown>;
    const name = typeof device["name"] === "string" ? device["name"] : "";
    this.device = { screen: (device["screen"] as View["device"]["screen"]) ?? null, encoder: device["encoder"] };
    if (this.phone && this.phone.name !== name) void this.keep({ ...this.phone, name }, this.temporary);
    if (this.session?.id !== id) {
      this.dropSession();
      for (const [pkg, png] of this.icons) if (png === null) this.icons.delete(pkg); // asked for, never answered
      this.session = new Session(id, {
        message: (m) => this.heard(m),
        frame: (f) => this.media(f),
        lost: () => {},
        now: () => performance.now(),
        after,
      });
    }
    this.session.attach(wire, path);
    this.shown = { at: "up" };
    this.feed({ type: "connected" });
    this.session.send({ t: "apps.list" });
    this.transfers.announce();
    this.audioOn = false;
    this.sound();
    this.changed();
  }

  private frame(dial: Dial, frame: Frame): void {
    if (this.dial !== dial) return;
    try {
      this.session?.receive(frame);
    } catch (e) {
      if (!(e instanceof ProtocolError)) throw e;
      this.note("protocol error");
      dial.link?.fail();
    }
  }

  private heard(m: Message): void {
    if (this.apps.heard(m)) return this.sound();
    if (this.transfers.heard(m)) return;
    switch (m.t) {
      case "apps":
        if (Array.isArray(m["apps"])) {
          this.installedApps = m["apps"].flatMap((a: Record<string, unknown>) =>
            typeof a?.["pkg"] === "string" && typeof a["label"] === "string" ? [{ pkg: a["pkg"], label: a["label"] }] : []);
          this.changed();
        }
        return;
      case "icon":
        if (typeof m["pkg"] === "string" && typeof m["png"] === "string") {
          const png = `data:image/png;base64,${m["png"]}`;
          this.icons.set(m["pkg"], png);
          for (const w of this.windows.keys()) this.to(w, { t: "icon", pkg: m["pkg"], png });
        }
        return;
      case "state":
        this.state = {
          battery: typeof m["battery"] === "number" ? m["battery"] : null,
          charging: m["charging"] === true, locked: m["locked"] === true, screen: m["screen"] !== "off",
        };
        return this.changed();
      case "page.front":
        this.pages.get(Number(m["seq"]))?.(m["ok"] === true && typeof m["url"] === "string" ? m["url"] : null);
        return;
      case "error": {
        const code = typeof m["code"] === "string" ? m["code"] : "";
        this.note(`error ${code.slice(0, 32)}`);
        if (NO_LONGER.has(code)) this.forgotten();
        else if (code === "connections_off") {
          this.shown = { at: "refused", code };
          this.changed();
        }
        return;
      }
    }
  }

  private async asked(what: Ask): Promise<Answer> {
    if (!this.session?.connected) return null;
    if (what.ask === "pull") return this.transfers.pulled();
    const stream = this.apps.accepts(what.app);
    if (stream === null) return { url: null };
    const seq = ++this.lastSeq;
    const url = await new Promise<string | null>((done) => {
      this.pages.set(seq, done);
      after(5_000, () => done(null));
      this.session!.send({ t: "page.front", seq, stream });
    });
    this.pages.delete(seq);
    return { url };
  }

  private icon(pkg: string): void {
    if (this.icons.has(pkg) || !this.session) return;
    this.icons.set(pkg, null);
    this.session.send({ t: "apps.icon", pkg });
  }

  // ---- pictures and sound ----------------------------------------------------------

  private app(id: number): App | undefined { return this.apps.list.find((a) => a.id === id); }

  private media(frame: Frame): void {
    switch (frame.type) {
      case Type.VIDEO_CONFIG:
      case Type.VIDEO_FRAME:
      case Type.VIDEO_CHUNK: {
        const app = this.apps.byStream(frame.stream);
        if (!app) return;
        if (frame.type === Type.VIDEO_CONFIG) this.configs.set(app.id, { stream: frame.stream, payload: frame.payload.slice() });
        this.show(this.screens.get(app.id), frame);
        return;
      }
      case Type.AUDIO_CONFIG:
        this.audioConfig = frame.payload.slice();
        if (this.player) this.to(this.player, { t: "audio", type: frame.type, payload: frame.payload });
        return;
      case Type.AUDIO_FRAME:
        if (this.player) this.to(this.player, { t: "audio", type: frame.type, payload: frame.payload });
        return;
      case Type.CLIP_DATA: return this.transfers.data(frame);
    }
  }

  private show(port: MessagePort | undefined, frame: { type: number; payload: Bytes }): void {
    if (!port) return;
    // Frames are views into what arrived. A copy of its own may be given away, not copied again.
    const payload = frame.payload.slice();
    port.postMessage({ t: "video", type: frame.type, payload } satisfies ToScreen, [payload.buffer]);
  }

  /** A pane's decoder, new or in another window: it starts with the config and a whole picture. */
  private screen(id: number, port: MessagePort): void {
    if (!this.app(id)) return port.close();
    this.screens.get(id)?.close();
    this.screens.set(id, port);
    port.onmessage = () => this.key(id);
    const config = this.configs.get(id);
    if (config && config.stream === this.app(id)!.stream) {
      this.show(port, { type: Type.VIDEO_CONFIG, payload: config.payload });
      this.key(id);
    }
  }

  private key(id: number): void {
    const stream = this.apps.accepts(id);
    const now = performance.now();
    if (stream === null || now - (this.keyAsked.get(id) ?? -KEY_MS) < KEY_MS) return;
    this.keyAsked.set(id, now);
    this.session?.send({ t: "window.keyframe", stream });
  }

  /** One window plays, one the browser lets. The phone sends sound only while one does. */
  private sound(): void {
    const { player } = this;
    const live = this.apps.list.some((a) => a.state.at === "live");
    const able = [...this.windows.values()].filter((w) => w.canPlay && w.can.sound.length > 0);
    const wanted = this.settings.sound && live && this.session !== null;
    this.player = wanted ? (able.find((w) => w.id === player) ?? able.find((w) => w.visible) ?? able[0])?.id ?? null : null;
    if (player !== this.player) {
      if (player) this.to(player, { t: "sound", on: false });
      if (this.player) {
        this.to(this.player, { t: "sound", on: true });
        if (this.audioConfig) this.to(this.player, { t: "audio", type: Type.AUDIO_CONFIG, payload: this.audioConfig });
      }
      this.changed();
    }
    const on = this.player !== null;
    if (on === this.audioOn || !this.session) return;
    this.audioOn = on;
    this.session.send(on ? { t: "audio.start", codecs: [...this.windows.get(this.player!)!.can.sound] } : { t: "audio.stop" });
  }

  // ---- phones ----------------------------------------------------------------------

  /** Resolves once it is stored, or cannot be. */
  private async keep(phone: KnownPhone, temporary: boolean): Promise<void> {
    const old = this.phones.find((p) => p.id === phone.id);
    if (old && hex(old.me.fingerprint) !== hex(phone.me.fingerprint)) void store.dropKey(hex(old.me.fingerprint)).catch(() => {});
    this.phones = [...this.phones.filter((p) => p.id !== phone.id), phone];
    this.phone = phone;
    this.temporary = temporary;
    this.settings = { ...this.settings, last: phone.id };
    if (temporary) return;
    this.save();
    await store.keepPhone(phone).catch(() => {});
  }

  private drop(phone: KnownPhone): void {
    this.phones = this.phones.filter((p) => p.id !== phone.id);
    void store.forgetPhone(phone.id).catch(() => {});
    void store.dropKey(hex(phone.me.fingerprint)).catch(() => {});
    this.phone = null;
    this.passing = null;
    this.temporary = false;
    this.recent = [];
    this.installedApps = [];
    this.icons.clear();
    this.apps.clear();
    this.transfers.enable(this.settings.clipboard); // what was copied goes with the phone when the switch is off
  }

  /** The phone does not know this browser any more. */
  private forgotten(): void {
    if (this.phone) this.drop(this.phone);
    this.feed({ type: "forgotten" });
    this.shown = { at: "refused", code: "forgotten" };
    this.changed();
  }

  /** The person's Forget. The phone is told, when it is there. */
  private forget(): void {
    const { phone } = this;
    if (!phone) return;
    this.session?.send({ t: "web.forget" });
    this.drop(phone);
    // The word goes out before the connection does.
    after(this.session?.connected ? 300 : 0, () => {
      this.feed({ type: "forgotten" });
      this.shown = { at: "start" };
      this.changed();
    });
    this.changed();
  }

  private use(id: string): void {
    const phone = this.phones.find((p) => p.id === id);
    if (!phone || phone === this.phone) return;
    this.feed({ type: "left" });
    this.apps.clear();
    this.icons.clear();
    this.installedApps = [];
    this.recent = [];
    this.phone = phone;
    this.settings = { ...this.settings, last: id };
    this.save();
    this.shown = { at: "reaching" };
    this.feed({ type: "known" });
    this.changed();
  }

  // ---- what windows show -------------------------------------------------------------

  /** Counts, states and codes; never a name, a text or a key (AGENTS.md). */
  private note(line: string): void {
    this.log.push(`${new Date().toISOString()} ${line}`);
    if (this.log.length > 500) this.log.shift();
  }

  private changed(): void {
    if (this.queued) return;
    this.queued = true;
    queueMicrotask(() => {
      this.queued = false;
      const view = this.view();
      for (const id of this.windows.keys()) this.to(id, { t: "view", view });
    });
  }

  private view(): View {
    const brief = (p: KnownPhone): { id: string; name: string } => ({ id: p.id, name: p.name });
    return {
      link: this.shown, phone: this.phone && brief(this.phone), phones: this.phones.map(brief), device: this.device, state: this.state,
      apps: this.installedApps, recent: this.recent, open: this.apps.list, settings: { sound: this.settings.sound, clipboard: this.settings.clipboard },
      playing: this.player !== null, clips: this.transfers.clips, drop: this.transfers.drop, refusedDrop: this.transfers.refused, temporary: this.temporary,
    };
  }
}

const hub = new Hub();
const ready = hub.start();
self.onconnect = (e) => void ready.then(() => hub.join(e.ports[0]!));
