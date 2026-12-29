/** How much sound to hold back so that late packets are not heard as gaps (MEDIA-21's rules, in the browser). */
export const FLOOR_MS = 40;
export const CEILING_MS = 200;
const WINDOW_MS = 10_000;

/** Lateness is against the quickest packet of the last 10 s: the two clocks never agree. */
export class Jitter {
  private seen: { at: number; offset: number }[] = [];

  /** The buffer to aim for, in ms, once a packet with this time has come. */
  note(nowMs: number, ptsMs: number): number {
    this.seen.push({ at: nowMs, offset: nowMs - ptsMs });
    while (nowMs - this.seen[0]!.at > WINDOW_MS) this.seen.shift();
    const quickest = this.seen.reduce((n, s) => Math.min(n, s.offset), Infinity);
    const late = this.seen.map((s) => s.offset - quickest).sort((a, b) => a - b);
    const p99 = late[Math.min(late.length - 1, Math.ceil(late.length * 0.99) - 1)]!;
    return Math.min(CEILING_MS, FLOOR_MS + p99);
  }
}

/** Samples of one channel layout, waiting to be played. Runs in the audio thread. */
export class Ring {
  private readonly channels: Float32Array[];
  private readonly size: number;
  private head = 0;
  private held = 0;
  private playing = false;
  /** Samples to hold before starting, and the most to keep. */
  target: number;

  constructor(channels: number, size: number, target: number) {
    this.channels = Array.from({ length: channels }, () => new Float32Array(size));
    this.size = size;
    this.target = target;
  }

  get depth(): number { return this.held; }

  push(data: readonly Float32Array[]): void {
    const n = data[0]!.length;
    // Far behind, after a stall: go on with the newest rather than stay late for ever.
    if (this.held + n > Math.min(this.size, this.target * 2 + n)) this.skip(this.held + n - this.target);
    this.channels.forEach((ring, c) => {
      const from = data[c] ?? data[0]!;
      const at = (this.head + this.held) % this.size;
      const first = Math.min(n, this.size - at);
      ring.set(from.subarray(0, first), at);
      ring.set(from.subarray(first), 0);
    });
    this.held += n;
  }

  private skip(n: number): void {
    const gone = Math.min(n, this.held);
    this.head = (this.head + gone) % this.size;
    this.held -= gone;
  }

  /** Fills every channel; silence where there is nothing. */
  pull(out: readonly Float32Array[]): void {
    const n = out[0]!.length;
    if (!this.playing && this.held >= this.target) this.playing = true;
    if (this.playing && this.held < n) this.playing = false; // ran dry: wait for the target again
    if (!this.playing) return void out.forEach((o) => o.fill(0));
    out.forEach((o, c) => {
      const ring = this.channels[c] ?? this.channels[0]!;
      for (let i = 0; i < n; i++) o[i] = ring[(this.head + i) % this.size]!;
    });
    this.skip(n);
  }
}
