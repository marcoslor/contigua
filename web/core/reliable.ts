/** One session's reliable frames, each way (docs/PROTOCOL.md "Reliable and lossy frames"). */
import { ProtocolError, encode, isBulk, wrap, type Bytes, type Frame } from "./frames.ts";

/** What is sent and not yet acknowledged. It outlives a connection: a join replays it. */
export class SendStream {
  static readonly CAPACITY = 16 * 1024 * 1024;
  static readonly BULK_CAPACITY = 12 * 1024 * 1024;

  private held: { seq: number; bytes: Bytes; bulk: boolean }[] = [];
  private heldBytes = 0;
  private bulkBytes = 0;
  private lastSeq = 0;
  private acked = 1;

  get nextSeq(): number { return this.lastSeq + 1; }

  /** The bytes to send, or null while there is no room: the caller waits for an ACK and asks again. */
  send(frame: Frame): Bytes | null {
    const bulk = isBulk(frame.type);
    const bytes = encode(wrap(this.nextSeq, frame));
    if (this.heldBytes + bytes.length > SendStream.CAPACITY) return null;
    if (bulk && this.bulkBytes + bytes.length > SendStream.BULK_CAPACITY) return null;
    this.lastSeq += 1;
    this.held.push({ seq: this.lastSeq, bytes, bulk });
    this.heldBytes += bytes.length;
    if (bulk) this.bulkBytes += bytes.length;
    return bytes;
  }

  /** The peer expects `next`. An older ACK, late on another path, changes nothing. */
  ack(next: number): void {
    if (next > this.nextSeq) throw new ProtocolError("an ACK for a frame never sent");
    if (next <= this.acked) return;
    this.acked = next;
    let gone = 0;
    for (const entry of this.held) {
      if (entry.seq >= next) break;
      gone += 1;
      this.heldBytes -= entry.bytes.length;
      if (entry.bulk) this.bulkBytes -= entry.bytes.length;
    }
    this.held.splice(0, gone);
  }

  unacked(): Bytes[] { return this.held.map((entry) => entry.bytes); }
}

export type Received =
  | { readonly kind: "deliver"; readonly frames: Frame[] }
  | { readonly kind: "held" }
  | { readonly kind: "duplicate" }
  /** No room: read no more from this path until the gap fills. The frame was not taken. */
  | { readonly kind: "full" };

/** Puts the peer's frames back in order and says when an ACK is due. */
export class ReceiveStream {
  static readonly MAX_FRAMES = 64;
  static readonly MAX_BYTES = 4 * 1024 * 1024;
  static readonly ACK_EVERY = 16;
  static readonly ACK_MS = 10;

  private expected = 1;
  private readonly early = new Map<number, Frame>();
  private earlyBytes = 0;
  private sinceAck = 0;
  private repeated = false;

  /** The next seq this side expects: what an ACK says. */
  get next(): number { return this.expected; }

  receive(seq: number, inner: Frame): Received {
    if (seq < this.expected || this.early.has(seq)) {
      this.repeated = true;
      return { kind: "duplicate" };
    }
    if (seq > this.expected) {
      if (this.early.size >= ReceiveStream.MAX_FRAMES || this.earlyBytes + inner.payload.length > ReceiveStream.MAX_BYTES) {
        return { kind: "full" };
      }
      this.early.set(seq, inner);
      this.earlyBytes += inner.payload.length;
      this.sinceAck += 1;
      return { kind: "held" };
    }
    const frames = [inner];
    this.expected += 1;
    for (let next = this.early.get(this.expected); next; next = this.early.get(this.expected)) {
      this.early.delete(this.expected);
      this.earlyBytes -= next.payload.length;
      frames.push(next);
      this.expected += 1;
    }
    this.sinceAck += 1;
    return { kind: "deliver", frames };
  }

  /** `now` for 16 frames or a repeat, `soon` within 10 ms for fewer, `none` when nothing is owed. */
  get ackDue(): "now" | "soon" | "none" {
    if (this.repeated || this.sinceAck >= ReceiveStream.ACK_EVERY) return "now";
    return this.sinceAck > 0 ? "soon" : "none";
  }

  ackSent(): void {
    this.sinceAck = 0;
    this.repeated = false;
  }
}
