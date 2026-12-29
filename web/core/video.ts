/** VIDEO_CHUNKs back into access units (docs/PROTOCOL.md "Video rules", R4). One per stream. */
import type { Bytes, VideoChunk, VideoFrame } from "./frames.ts";

const KEY = 1;

export class Assembler {
  private open: { first: VideoChunk; parts: Bytes[] } | null = null;
  /** A frame was lost: a decoder may see nothing until the next key frame (MEDIA-19). */
  private broken = false;

  /** True when a key frame has to be asked for. */
  get needsKey(): boolean { return this.broken; }

  /** A new VIDEO_CONFIG: the next frame is its key frame. */
  reset(): void {
    this.open = null;
    this.broken = false;
  }

  chunk(c: VideoChunk): VideoFrame | null {
    const open = this.open;
    const follows = open !== null && open.first.ptsUs === c.ptsUs && open.first.flags === c.flags &&
      open.first.count === c.count && open.parts.length === c.index;
    if (!follows) {
      if (open !== null) this.broken = true; // the frame before never finished
      this.open = null;
      if (c.index !== 0) {
        this.broken = true;
        return null;
      }
      this.open = { first: c, parts: [] };
    }
    const parts = this.open!.parts;
    parts.push(c.data);
    if (parts.length < c.count) return null;
    this.open = null;
    const accessUnit = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
    let at = 0;
    for (const part of parts) {
      accessUnit.set(part, at);
      at += part.length;
    }
    return this.pass({ ptsUs: c.ptsUs, flags: c.flags, accessUnit });
  }

  whole(frame: VideoFrame): VideoFrame | null {
    if (this.open !== null) this.broken = true;
    this.open = null;
    return this.pass(frame);
  }

  private pass(frame: VideoFrame): VideoFrame | null {
    if ((frame.flags & KEY) !== 0) this.broken = false;
    return this.broken ? null : frame;
  }
}
