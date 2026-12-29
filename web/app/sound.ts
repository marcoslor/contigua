/** The phone's sound, in the one window that plays it (WEB-30). */
import { Type, readAudioConfig, readAudioFrame, type AudioConfig, type Bytes } from "../core/frames.ts";
import { Jitter } from "../core/jitter.ts";
import type { ToSpeaker } from "./speaker.ts";

const OPUS = 2;
const AAC = 3;
const settings = (c: AudioConfig): AudioDecoderConfig => ({
  codec: c.codec === OPUS ? "opus" : "mp4a.40.2", sampleRate: c.sampleRate, numberOfChannels: c.channels, ...(c.setup.length > 0 && { description: c.setup }),
});

/** The codecs this browser plays, as the wire numbers them. */
export async function canPlay(): Promise<number[]> {
  if (!("AudioDecoder" in globalThis) || !("AudioWorkletNode" in globalThis)) return [];
  const tries = await Promise.all([OPUS, AAC].map(async (codec) => {
    const c = settings({ codec, sampleRate: 48_000, channels: 2, frameMs: 20, setup: codec === AAC ? Uint8Array.of(0x11, 0x90) : new Uint8Array(0) });
    return (await AudioDecoder.isConfigSupported(c).catch(() => null))?.supported ? codec : null;
  }));
  return tries.filter((c) => c !== null);
}

export class Sound {
  private context: AudioContext | null = null;
  private speaker: AudioWorkletNode | null = null;
  private decoder: AudioDecoder | null = null;
  private jitter = new Jitter();
  private targetMs = 0;
  private on = false;

  /** Called from a click, which is what browsers wait for. True once sound can really play. */
  async unlock(): Promise<boolean> {
    if (!this.context) {
      this.context = new AudioContext({ sampleRate: 48_000, latencyHint: "interactive" });
      await this.context.audioWorklet.addModule("/speaker.js");
      this.speaker = new AudioWorkletNode(this.context, "speaker", { numberOfInputs: 0, outputChannelCount: [2] });
      this.speaker.connect(this.context.destination);
    }
    await this.context.resume();
    if (!this.on) void this.context.suspend(); // nothing to play yet
    return true;
  }

  set(on: boolean): void {
    this.on = on;
    void (on ? this.context?.resume() : this.context?.suspend());
    if (!on) this.stop();
  }

  private stop(): void {
    if (this.decoder && this.decoder.state !== "closed") this.decoder.close();
    this.decoder = null;
  }

  heard(type: number, payload: Bytes): void {
    if (!this.on) return;
    if (type === Type.AUDIO_CONFIG) {
      this.stop();
      this.jitter = new Jitter();
      this.decoder = new AudioDecoder({ output: (d) => this.play(d), error: () => {} });
      this.decoder.configure(settings(readAudioConfig(payload)));
      return;
    }
    if (this.decoder?.state !== "configured") return;
    const { ptsUs, packet } = readAudioFrame(payload);
    this.targetMs = this.jitter.note(performance.now(), ptsUs / 1000);
    this.decoder.decode(new EncodedAudioChunk({ type: "key", timestamp: ptsUs, data: packet }));
  }

  private play(d: AudioData): void {
    const data = Array.from({ length: Math.min(2, d.numberOfChannels) }, (_, planeIndex) => {
      const plane = new Float32Array(d.numberOfFrames);
      d.copyTo(plane, { planeIndex, format: "f32-planar" });
      return plane;
    });
    d.close();
    this.speaker?.port.postMessage({ data, targetMs: this.targetMs } satisfies ToSpeaker, data.map((p) => p.buffer));
  }
}
