/** Protocol v4's frames (docs/PROTOCOL.md "Framing", "Paths"). Pure bytes: no socket, no browser. */

export const Type = {
  JSON: 0x01,
  VIDEO_CONFIG: 0x02,
  VIDEO_FRAME: 0x03,
  AUDIO_CONFIG: 0x04,
  AUDIO_FRAME: 0x05,
  VIDEO_CHUNK: 0x06,
  TOUCH: 0x10,
  SCROLL: 0x11,
  KEY: 0x12,
  HOVER: 0x13,
  APK_DATA: 0x20,
  SHARE_DATA: 0x21,
  DROP_DATA: 0x22,
  CLIP_DATA: 0x23,
  FS_DATA: 0x24,
  RELIABLE: 0x30,
  ACK: 0x31,
} as const;

export const MAX_FRAME = 8 * 1024 * 1024;
const LENGTH = 4;
const HEADER = 5; // type + stream
export const RELIABLE_WRAPPER = 13; // seq + innerType + innerStream

const BULK: ReadonlySet<number> = new Set([Type.APK_DATA, Type.SHARE_DATA, Type.DROP_DATA, Type.CLIP_DATA, Type.FS_DATA]);
const RELIABLE: ReadonlySet<number> = new Set([Type.JSON, Type.TOUCH, Type.SCROLL, Type.KEY, ...BULK]);

export const isBulk = (type: number): boolean => BULK.has(type);
/** Numbered, kept and replayed. A type this build does not know is lossy. */
export const isReliable = (type: number): boolean => RELIABLE.has(type);

/** The peer broke the protocol: the session closes. */
export class ProtocolError extends Error {}

export type Bytes = Uint8Array<ArrayBuffer>;
export interface Frame {
  readonly type: number;
  readonly stream: number;
  readonly payload: Bytes;
}
export type Message = { t: string } & Record<string, unknown>;

const text = new TextEncoder();
const utf8 = new TextDecoder("utf-8", { fatal: true });

const view = (b: Bytes): DataView<ArrayBuffer> => new DataView(b.buffer, b.byteOffset, b.byteLength);

/** A u64 the wire uses for counts and times. Past 2^53 JavaScript would round it. */
function u64(v: DataView, at: number): number {
  const n = v.getBigUint64(at);
  if (n > BigInt(Number.MAX_SAFE_INTEGER)) throw new ProtocolError("a u64 past 2^53");
  return Number(n);
}

/** Builds a payload field by field. */
class Writer {
  private readonly bytes: Bytes;
  private readonly v: DataView;
  private at = 0;
  constructor(size: number) {
    this.bytes = new Uint8Array(size);
    this.v = view(this.bytes);
  }
  u8(n: number): this { this.v.setUint8(this.at, n); this.at += 1; return this; }
  u16(n: number): this { this.v.setUint16(this.at, n); this.at += 2; return this; }
  u32(n: number): this { this.v.setUint32(this.at, n); this.at += 4; return this; }
  u64(n: number): this { this.v.setBigUint64(this.at, BigInt(n)); this.at += 8; return this; }
  f32(n: number): this { this.v.setFloat32(this.at, n); this.at += 4; return this; }
  raw(b: Uint8Array): this { this.bytes.set(b, this.at); this.at += b.length; return this; }
  done(): Bytes { return this.bytes; }
}

export function encode(frame: Frame): Bytes {
  const len = HEADER + frame.payload.length;
  if (len > MAX_FRAME) throw new ProtocolError(`frame of ${len} bytes`);
  return new Writer(LENGTH + len).u32(len).u8(frame.type).u32(frame.stream).raw(frame.payload).done();
}

/** Turns bytes, cut anywhere, back into frames. */
export class FrameReader {
  private parts: Bytes[] = [];
  private held = 0;

  push(chunk: Bytes): Frame[] {
    if (chunk.length > 0) {
      this.parts.push(chunk);
      this.held += chunk.length;
    }
    const out: Frame[] = [];
    while (this.held >= LENGTH) {
      const len = view(this.peek(LENGTH)).getUint32(0);
      if (len < HEADER || len > MAX_FRAME) throw new ProtocolError(`frame length ${len}`);
      if (this.held < LENGTH + len) break;
      const bytes = this.peek(LENGTH + len);
      this.drop(LENGTH + len);
      out.push({ type: bytes[LENGTH]!, stream: view(bytes).getUint32(LENGTH + 1), payload: bytes.subarray(LENGTH + HEADER) });
    }
    return out;
  }

  /** The first `n` held bytes in one piece; joined only when they span chunks. */
  private peek(n: number): Bytes {
    const first = this.parts[0]!;
    if (first.length >= n) return first.subarray(0, n);
    const joined = new Uint8Array(n);
    let at = 0;
    for (const part of this.parts) {
      const take = part.subarray(0, n - at);
      joined.set(take, at);
      at += take.length;
      if (at === n) break;
    }
    return joined;
  }

  private drop(n: number): void {
    this.held -= n;
    let used = 0;
    while (n > 0) {
      const part = this.parts[used]!;
      if (part.length > n) {
        this.parts[used] = part.subarray(n);
        break;
      }
      n -= part.length;
      used += 1;
    }
    this.parts.splice(0, used);
  }
}

// ---- payloads ----------------------------------------------------------------

function need(p: Bytes, size: number, what: string, exact = false): DataView<ArrayBuffer> {
  if (exact ? p.length !== size : p.length < size) throw new ProtocolError(`${what} of ${p.length} bytes`);
  return view(p);
}

/** The header's stream is the message's own `stream`, when it has one. */
export function json(message: Message): Frame {
  const stream = typeof message["stream"] === "number" ? message["stream"] : 0;
  return { type: Type.JSON, stream, payload: text.encode(JSON.stringify(message)) };
}

export function readJson(payload: Bytes): Message {
  let value: unknown;
  try {
    value = JSON.parse(utf8.decode(payload));
  } catch {
    throw new ProtocolError("unreadable JSON");
  }
  if (typeof value !== "object" || value === null || typeof (value as Message).t !== "string") {
    throw new ProtocolError("JSON without t");
  }
  return value as Message;
}

export interface VideoConfig { codec: number; width: number; height: number; parameterSets: Bytes }
export function readVideoConfig(p: Bytes): VideoConfig {
  const v = need(p, 5, "VIDEO_CONFIG");
  return { codec: v.getUint8(0), width: v.getUint16(1), height: v.getUint16(3), parameterSets: p.subarray(5) };
}

export interface VideoFrame { ptsUs: number; flags: number; accessUnit: Bytes }
export function readVideoFrame(p: Bytes): VideoFrame {
  const v = need(p, 9, "VIDEO_FRAME");
  return { ptsUs: u64(v, 0), flags: v.getUint8(8), accessUnit: p.subarray(9) };
}

export interface VideoChunk { ptsUs: number; flags: number; index: number; count: number; data: Bytes }
export function readVideoChunk(p: Bytes): VideoChunk {
  const v = need(p, 13, "VIDEO_CHUNK");
  const index = v.getUint16(9);
  const count = v.getUint16(11);
  if (index >= count) throw new ProtocolError(`chunk ${index} of ${count}`);
  return { ptsUs: u64(v, 0), flags: v.getUint8(8), index, count, data: p.subarray(13) };
}

export interface AudioConfig { codec: number; sampleRate: number; channels: number; frameMs: number; setup: Bytes }
export function readAudioConfig(p: Bytes): AudioConfig {
  const v = need(p, 8, "AUDIO_CONFIG");
  return { codec: v.getUint8(0), sampleRate: v.getUint32(1), channels: v.getUint8(5), frameMs: v.getUint16(6), setup: p.subarray(8) };
}

export interface AudioFrame { ptsUs: number; packet: Bytes }
export function readAudioFrame(p: Bytes): AudioFrame {
  return { ptsUs: u64(need(p, 8, "AUDIO_FRAME"), 0), packet: p.subarray(8) };
}

export const TouchAction = { down: 0, up: 1, move: 2, cancel: 3 } as const;
export const KeyAction = { down: 0, up: 1 } as const;
export const HoverAction = { enter: 0, move: 1, exit: 2 } as const;

export const touch = (stream: number, action: number, pointerId: number, nx: number, ny: number): Frame =>
  ({ type: Type.TOUCH, stream, payload: new Writer(10).u8(action).u8(pointerId).f32(nx).f32(ny).done() });
export const scroll = (stream: number, nx: number, ny: number, hscroll: number, vscroll: number): Frame =>
  ({ type: Type.SCROLL, stream, payload: new Writer(16).f32(nx).f32(ny).f32(hscroll).f32(vscroll).done() });
export const key = (stream: number, action: number, keycode: number, metaState: number): Frame =>
  ({ type: Type.KEY, stream, payload: new Writer(9).u8(action).u32(keycode).u32(metaState).done() });
export const hover = (stream: number, action: number, nx: number, ny: number): Frame =>
  ({ type: Type.HOVER, stream, payload: new Writer(9).u8(action).f32(nx).f32(ny).done() });

// ---- the path layer's two frames ------------------------------------------------

export function wrap(seq: number, inner: Frame): Frame {
  if (!isReliable(inner.type)) throw new ProtocolError(`type ${inner.type} travels bare`);
  const payload = new Writer(RELIABLE_WRAPPER + inner.payload.length)
    .u64(seq).u8(inner.type).u32(inner.stream).raw(inner.payload).done();
  return { type: Type.RELIABLE, stream: inner.stream, payload };
}

/** An inner type this build does not know is still returned: it is acked and dropped. */
export function unwrap(outer: Frame): { seq: number; inner: Frame } {
  const v = need(outer.payload, RELIABLE_WRAPPER, "RELIABLE");
  const stream = v.getUint32(9);
  if (stream !== outer.stream) throw new ProtocolError("RELIABLE names two streams");
  return { seq: u64(v, 0), inner: { type: v.getUint8(8), stream, payload: outer.payload.subarray(RELIABLE_WRAPPER) } };
}

export const ack = (next: number): Frame => ({ type: Type.ACK, stream: 0, payload: new Writer(8).u64(next).done() });
export function readAck(frame: Frame): number {
  if (frame.stream !== 0) throw new ProtocolError("an ACK on a stream");
  return u64(need(frame.payload, 8, "ACK", true), 0);
}
