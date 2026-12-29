/** The audio thread: plays what `sound.ts` decoded. */
import { Ring } from "../core/jitter.ts";

declare const sampleRate: number;
declare function registerProcessor(name: string, processor: unknown): void;
declare class AudioWorkletProcessor { readonly port: MessagePort }

export type ToSpeaker = { readonly data: readonly Float32Array[]; readonly targetMs: number };

class Speaker extends AudioWorkletProcessor {
  private readonly ring = new Ring(2, sampleRate, sampleRate / 25);
  constructor() {
    super();
    this.port.onmessage = ({ data }: MessageEvent<ToSpeaker>) => {
      this.ring.target = Math.round((data.targetMs / 1000) * sampleRate);
      this.ring.push(data.data);
    };
  }
  process(_in: unknown, [out]: [Float32Array[]]): boolean {
    this.ring.pull(out);
    return true;
  }
}
registerProcessor("speaker", Speaker);
