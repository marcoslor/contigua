/** One session with the phone. It outlives the connection under it (docs/PROTOCOL.md "Paths"). */
import { FrameReader, ProtocolError, Type, ack, encode, isBulk, isReliable, json, readAck, readJson, unwrap, type Bytes, type Frame, type Message } from "./frames.ts";
import { ReceiveStream, SendStream } from "./reliable.ts";

/** Bytes to the phone on the `ctl` channel. */
export interface Wire { send(bytes: Bytes): void; close(): void }

export interface Hooks {
  message(message: Message): void;
  /** Video, sound and file bytes. */
  frame(frame: Frame): void;
  /** The connection is of no use any more; the session waits for another. */
  lost(): void;
  now(): number;
  after(ms: number, run: () => void): () => void;
}

export const PING_MS = 2_000;
/** Nothing at all from the phone for this long: the connection is dead. */
export const SILENT_MS = 6_000;
/** File bytes on their way. Keys share the channel, so a file never puts more than this before one. */
export const BULK_WINDOW = 256 * 1024;

export class Session {
  readonly id: string;
  private readonly hooks: Hooks;
  private readonly out = new SendStream();
  private readonly into = new ReceiveStream();
  /** Came too early for the window; the phone's own 16 MiB limit bounds it. */
  private waiting: Frame[] = [];
  private queue: Frame[] = [];
  private bulk: { frame: Frame; taken: () => void }[] = [];
  private bulkAcks: { seq: number; size: number }[] = [];
  private wire: Wire | null = null;
  private path = "";
  private heard = 0;
  private stopPing = (): void => {};
  private stopAck: (() => void) | null = null;
  /** The last answer's round trip, for the connection's quality. */
  rttMs: number | null = null;

  constructor(id: string, hooks: Hooks) {
    this.id = id;
    this.hooks = hooks;
  }

  get connected(): boolean { return this.wire !== null; }

  /** The first connection, or a later one that joined: what the phone may have missed goes again, then our marker. */
  attach(wire: Wire, path: string): void {
    const again = this.out.nextSeq > 1 || this.into.next > 1;
    this.detach();
    this.wire = wire;
    this.path = path;
    this.heard = this.hooks.now();
    for (const bytes of this.out.unacked()) wire.send(bytes);
    if (again) this.queue.unshift(json({ t: "path.switch", path, seq: this.out.nextSeq + 1 }));
    this.pump();
    this.ping();
  }

  detach(): void {
    this.wire = null;
    this.stopPing();
    this.stopAck?.();
    this.stopAck = null;
  }

  send(message: Message): void { this.sendFrame(json(message)); }

  /** Reliable frames are kept and sent when they can be; a lossy one goes now or not at all. */
  sendFrame(frame: Frame): void {
    if (isBulk(frame.type)) throw new Error("use sendBulk");
    if (!isReliable(frame.type)) {
      this.wire?.send(encode(frame));
      return;
    }
    this.queue.push(frame);
    this.pump();
  }

  /** Resolves when the frame is on its way: then the next piece may be read. */
  sendBulk(frame: Frame): Promise<void> {
    return new Promise((taken) => {
      this.bulk.push({ frame, taken });
      this.pump();
    });
  }

  /** One frame from any channel. Throws ProtocolError when the phone broke the protocol. */
  receive(frame: Frame): void {
    this.heard = this.hooks.now();
    switch (frame.type) {
      case Type.ACK: {
        const next = readAck(frame);
        this.out.ack(next);
        this.bulkAcks = this.bulkAcks.filter((b) => b.seq >= next);
        this.pump();
        return;
      }
      case Type.RELIABLE:
        this.waiting.push(frame);
        this.take();
        return;
      case Type.JSON: return this.bare(readJson(frame.payload));
      default: this.hooks.frame(frame);
    }
  }

  private take(): void {
    for (let again = true; again;) {
      again = false;
      const later: Frame[] = [];
      for (const frame of this.waiting) {
        const { seq, inner } = unwrap(frame);
        const got = this.into.receive(seq, inner);
        if (got.kind === "full") later.push(frame);
        if (got.kind !== "deliver") continue;
        again = true;
        for (const f of got.frames) this.deliver(f);
      }
      this.waiting = later;
      again &&= later.length > 0;
    }
    this.acknowledge();
  }

  private deliver(frame: Frame): void {
    if (frame.type !== Type.JSON) return this.hooks.frame(frame);
    const message = readJson(frame.payload);
    // The phone's own marker: we have one connection, so it can name no other.
    if (message.t !== "path.switch") this.hooks.message(message);
  }

  private bare(message: Message): void {
    if (message.t === "path.ping") {
      this.wire?.send(encode(json({ t: "path.pong", path: message["path"], ts: message["ts"] })));
    } else if (message.t === "path.pong") {
      if (typeof message["ts"] === "number") this.rttMs = Math.max(0, this.hooks.now() - message["ts"]);
    } else {
      this.hooks.message(message);
    }
  }

  private acknowledge(): void {
    if (this.into.ackDue === "none" || this.wire === null) return;
    if (this.into.ackDue === "soon") {
      this.stopAck ??= this.hooks.after(ReceiveStream.ACK_MS, () => { this.stopAck = null; this.ackNow(); });
      return;
    }
    this.stopAck?.();
    this.stopAck = null;
    this.ackNow();
  }

  private ackNow(): void {
    this.wire?.send(encode(ack(this.into.next)));
    this.into.ackSent();
  }

  private pump(): void {
    if (this.wire === null) return;
    while (this.queue.length > 0) {
      const bytes = this.out.send(this.queue[0]!);
      if (bytes === null) return;
      this.queue.shift();
      this.wire.send(bytes);
    }
    while (this.bulk.length > 0) {
      const { frame, taken } = this.bulk[0]!;
      const inFlight = this.bulkAcks.reduce((n, b) => n + b.size, 0);
      if (inFlight > 0 && inFlight + frame.payload.length > BULK_WINDOW) return;
      const seq = this.out.nextSeq;
      const bytes = this.out.send(frame);
      if (bytes === null) return;
      this.bulk.shift();
      this.bulkAcks.push({ seq, size: frame.payload.length });
      this.wire.send(bytes);
      taken();
    }
  }

  private ping(): void {
    if (this.wire === null) return;
    const now = this.hooks.now();
    if (now - this.heard >= SILENT_MS) {
      const wire = this.wire;
      this.detach();
      wire.close();
      this.hooks.lost();
      return;
    }
    this.wire.send(encode(json({ t: "path.ping", path: this.path, ts: Math.round(now) })));
    this.stopPing = this.hooks.after(PING_MS, () => this.ping());
  }
}

/** `ctl` and `video` are byte streams; every `audio` message is one frame. */
export class Channels {
  private readonly ctl = new FrameReader();
  private readonly video = new FrameReader();

  read(channel: "ctl" | "video" | "audio", bytes: Bytes): Frame[] {
    if (channel !== "audio") return this[channel].push(bytes);
    const frames = new FrameReader().push(bytes);
    if (frames.length !== 1) throw new ProtocolError("an audio message is one frame");
    return frames;
  }
}
