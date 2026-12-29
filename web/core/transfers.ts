/** What moves between the computer and the phone: clips each way, and files to it (WEB-31 to WEB-33). */
import { hex, join, sha256 } from "./bytes.ts";
import { Type, type Bytes, type Frame, type Message } from "./frames.ts";
import { press } from "./input.ts";

export type Clip =
  | { readonly id: number; readonly from: "phone" | "here"; readonly text: string }
  | { readonly id: number; readonly from: "phone" | "here"; readonly image: Blob };

export interface TransferHooks {
  send(message: Message): void;
  frame(frame: Frame): void;
  bulk(frame: Frame): Promise<void>;
  after(ms: number, run: () => void): () => void;
  /** A copy on the phone, while the switch is on. */
  arrived(clip: Clip): void;
  changed(): void;
}

export const KEPT = 20;
export const MAX_TEXT = 1024 * 1024;
export const MAX_IMAGE = 8 * 1024 * 1024;
export const MAX_FILE = 200 * 1024 * 1024;
const PIECE = 64 * 1024;
const PASTE_KEY = 279;
const PULL_MS = 5_000;
const IMAGE_MS = 10_000;

export type Pulled = { readonly kind: "text"; readonly text: string } | { readonly kind: "image"; readonly image: Blob } | { readonly kind: "none" | "sensitive" | "too_large" | "unavailable" };
export interface DropState { readonly name: string; readonly done: number; readonly size: number; readonly index: number; readonly count: number }
export interface DropRefusal { readonly name: string; readonly code: string }

/** The phone's rule for a name, met here so a file is never refused for it. */
export function plainName(name: string): string {
  const dot = name.lastIndexOf(".");
  const clean = (s: string): string => s.normalize("NFKD").replace(/[^A-Za-z0-9 ._-]/g, "").trim();
  const ending = dot > 0 ? clean(name.slice(dot + 1)).slice(0, 12) : "";
  const stem = clean(dot > 0 ? name.slice(0, dot) : name).slice(0, 99 - ending.length) || "file";
  return ending ? `${stem}.${ending}` : stem;
}

export class Transfers {
  private readonly hooks: TransferHooks;
  /** Newest first, in memory alone. */
  clips: readonly Clip[] = [];
  drop: DropState | null = null;
  refused: DropRefusal | null = null;
  private on = false;
  private lastClip = 0;
  private lastImage = 0;
  private lastPull = 0;
  private lastDrop = 0;
  private incoming: { id: number; mime: string; size: number; parts: Bytes[]; got: number; pull: boolean } | null = null;
  private pull: { seq: number; done: (p: Pulled) => void; stop: () => void } | null = null;
  private images = new Map<number, (ok: boolean) => void>();
  private running: { id: number; ended: (code: string | null) => void } | null = null;
  private cancelled = false;

  constructor(hooks: TransferHooks) { this.hooks = hooks; }

  // ---- clips -------------------------------------------------------------------

  /** At every session and when the person changes it. Off forgets the list. */
  enable(on: boolean): void {
    this.on = on;
    if (!on) this.clips = [];
    this.hooks.changed();
  }
  announce(): void { this.hooks.send({ t: "clip.enable", on: this.on }); }

  private keep(clip: Clip): void {
    if (!this.on) return;
    const same = (c: Clip): boolean => "text" in c && "text" in clip && c.text === clip.text;
    this.clips = [clip, ...this.clips.filter((c) => !same(c))].slice(0, KEPT);
    this.hooks.changed();
  }

  /** Send Clipboard: the person's own act. */
  async give(clip: string | Blob): Promise<boolean> {
    if (typeof clip === "string") {
      if (clip === "" || new Blob([clip]).size > MAX_TEXT) return false;
      this.hooks.send({ t: "clip.set", text: clip });
      this.keep({ id: ++this.lastClip, from: "here", text: clip });
      return true;
    }
    const ok = await this.image(clip, false);
    if (ok) this.keep({ id: ++this.lastClip, from: "here", image: clip });
    return ok;
  }

  /** Paste in a pane: the image, then the phone's paste key once its clipboard holds it. */
  async paste(stream: number, image: Blob): Promise<boolean> {
    const ok = await this.image(image, true);
    if (ok) for (const f of press(stream, PASTE_KEY, 0)) this.hooks.frame(f);
    return ok;
  }

  private async image(image: Blob, paste: boolean): Promise<boolean> {
    if (image.size === 0 || image.size > MAX_IMAGE || !/^image\/(png|jpeg)$/.test(image.type)) return false;
    const bytes = new Uint8Array(await image.arrayBuffer());
    const sha = hex(await sha256(bytes));
    const id = ++this.lastImage;
    const answer = new Promise<boolean>((done) => {
      const stop = this.hooks.after(IMAGE_MS, () => end(false));
      const end = (ok: boolean): void => { stop(); this.images.delete(id); done(ok); };
      this.images.set(id, end);
    });
    this.hooks.send({ t: "clip.image.start", id, mime: image.type, size: bytes.length, ...(paste && { paste: true }) });
    for (let at = 0; at < bytes.length; at += PIECE) await this.hooks.bulk({ type: Type.CLIP_DATA, stream: id, payload: bytes.subarray(at, at + PIECE) });
    this.hooks.send({ t: "clip.image.end", id, size: bytes.length, sha256: sha });
    return answer;
  }

  /** Copy from Phone. One at a time: a second ask ends the first. */
  pulled(): Promise<Pulled> {
    this.pull?.done({ kind: "unavailable" });
    return new Promise((resolve) => {
      const seq = ++this.lastPull;
      const pull = {
        seq, stop: this.hooks.after(PULL_MS, () => pull.done({ kind: "unavailable" })),
        done: (p: Pulled): void => {
          pull.stop();
          if (this.pull === pull) this.pull = null;
          resolve(p);
        },
      };
      this.pull = pull;
      this.hooks.send({ t: "clip.pull", seq, text: true, image: true });
    });
  }

  // ---- files -------------------------------------------------------------------

  /** One gesture's files, one after another. */
  async files(files: readonly File[], target: string | null): Promise<void> {
    if (files.length === 0) return;
    if (this.drop) return this.refuse(files[0]!.name, "busy");
    this.refused = null;
    this.cancelled = false;
    for (const [i, file] of files.entries()) {
      const code = await this.file(file, target, i + 1, files.length);
      if (code === null) continue;
      this.drop = null;
      if (code !== "cancelled") this.refuse(file.name, code);
      break;
    }
    this.drop = null;
    this.hooks.changed();
  }

  private refuse(name: string, code: string): void {
    this.refused = { name, code };
    this.hooks.changed();
  }

  /** Null when it landed, else why not. */
  private async file(file: File, target: string | null, index: number, count: number): Promise<string | null> {
    if (file.size > MAX_FILE) return "too_large";
    if (file.size === 0) return "empty";
    this.drop = { name: file.name, done: 0, size: file.size, index, count };
    this.hooks.changed();
    let bytes: Bytes;
    try {
      bytes = new Uint8Array(await file.arrayBuffer());
    } catch {
      return "unreadable"; // a folder, or a file that is gone
    }
    const sha = hex(await sha256(bytes));
    if (this.cancelled) return "cancelled";
    const id = ++this.lastDrop;
    const over: { code?: string | null } = {};
    const ended = new Promise<string | null>((done) => {
      this.running = { id, ended: (code) => { over.code = code; done(code); } };
    });
    this.hooks.send({
      t: "drop.start", id, name: plainName(file.name), mime: file.type || "application/octet-stream", size: bytes.length, sha256: sha, index, count,
      ...(target !== null && { target }),
    });
    for (let at = 0; at < bytes.length && !("code" in over); at += PIECE) {
      await Promise.race([ended, this.hooks.bulk({ type: Type.DROP_DATA, stream: id, payload: bytes.subarray(at, at + PIECE) })]);
    }
    const code = await ended;
    this.running = null;
    return code;
  }

  cancel(): void {
    this.cancelled = true;
    if (this.running) this.hooks.send({ t: "drop.cancel", id: this.running.id });
  }

  dismiss(): void {
    this.refused = null;
    this.hooks.changed();
  }

  // ---- what the phone says -----------------------------------------------------

  /** The session is over: what was under way will get no answer. */
  ended(): void {
    this.incoming = null;
    this.pull?.done({ kind: "unavailable" });
    for (const end of [...this.images.values()]) end(false);
    this.running?.ended("lost");
  }

  heard(m: Message): boolean {
    switch (m.t) {
      case "clip.set":
        if (this.on && typeof m["text"] === "string" && m["text"] !== "") {
          const clip: Clip = { id: ++this.lastClip, from: "phone", text: m["text"] };
          this.keep(clip);
          this.hooks.arrived(clip);
        }
        return true;
      case "clip.image.start":
        if (this.on) this.expect(m, false);
        return true;
      case "clip.image.abort":
        if (this.incoming?.id === m["id"]) this.endImage(null);
        return true;
      case "clip.image.end":
        if (this.incoming?.id === m["id"]) void this.finishImage(m["sha256"]);
        return true;
      case "clip.image.done":
        this.images.get(Number(m["id"]))?.(m["ok"] === true);
        return true;
      case "clip.pull.result": return this.answered(m);
      case "drop.progress":
        if (this.drop && this.running?.id === m["id"]) {
          this.drop = { ...this.drop, done: Math.min(this.drop.size, Number(m["bytes"]) || 0) };
          this.hooks.changed();
        }
        return true;
      case "drop.result":
        if (this.running?.id === m["id"]) this.running!.ended(m["ok"] === true ? null : typeof m["code"] === "string" ? m["code"] : "failed");
        return true;
      default: return false;
    }
  }

  private answered(m: Message): boolean {
    if (this.pull?.seq !== m["seq"]) return true;
    const pull = this.pull!;
    const kind = m["kind"];
    if (kind === "text" && typeof m["text"] === "string") pull.done({ kind, text: m["text"] });
    else if (kind === "image") {
      pull.stop();
      pull.stop = this.hooks.after(IMAGE_MS, () => pull.done({ kind: "unavailable" }));
      this.expect(m, true);
    } else pull.done({ kind: kind === "none" || kind === "sensitive" || kind === "too_large" ? kind : "unavailable" });
    return true;
  }

  private expect(m: Message, pull: boolean): void {
    const { id, mime, size } = m;
    if (typeof id !== "number" || typeof size !== "number" || size < 1 || size > MAX_IMAGE || (mime !== "image/png" && mime !== "image/jpeg")) return;
    this.incoming = { id, mime, size, parts: [], got: 0, pull };
  }

  data(frame: Frame): void {
    const into = this.incoming;
    if (frame.type !== Type.CLIP_DATA || into?.id !== frame.stream) return;
    into.got += frame.payload.length;
    if (into.got > into.size) return this.endImage(null);
    into.parts.push(frame.payload);
  }

  private async finishImage(sha: unknown): Promise<void> {
    const { parts, got, size, mime } = this.incoming!;
    const into = this.incoming;
    const bytes = join(...parts);
    const good = got === size && hex(await sha256(bytes)) === sha;
    if (this.incoming === into) this.endImage(good ? new Blob([bytes], { type: mime }) : null);
  }

  private endImage(image: Blob | null): void {
    const { pull } = this.incoming!;
    this.incoming = null;
    if (pull) this.pull?.done(image ? { kind: "image", image } : { kind: "unavailable" });
    else if (image) {
      const clip: Clip = { id: ++this.lastClip, from: "phone", image };
      this.keep(clip);
      this.hooks.arrived(clip);
    }
  }
}
