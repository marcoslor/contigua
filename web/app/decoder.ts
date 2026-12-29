/** A pane's own worker: the phone's video in, pictures on a canvas out. */
import { codecString, keyFrame } from "../core/codec.ts";
import { ProtocolError, Type, readVideoChunk, readVideoConfig, readVideoFrame, type Bytes, type VideoConfig, type VideoFrame as Unit } from "../core/frames.ts";
import { Assembler } from "../core/video.ts";
import type { FromScreen, ToScreen } from "./messages.ts";
import type { Rect } from "../core/apps.ts";

export type ToDecoder =
  | { readonly t: "canvas"; readonly canvas: OffscreenCanvas }
  | { readonly t: "port"; readonly port: MessagePort }
  | { readonly t: "content"; readonly content: Rect | null };
export type FromDecoder =
  | { readonly t: "drawn"; readonly w: number; readonly h: number }
  /** This browser cannot decode what the phone sends. */
  | { readonly t: "cannot" };

declare const self: {
  onmessage: ((e: MessageEvent<ToDecoder>) => void) | null;
  postMessage(m: FromDecoder): void;
};

const KEY = 1;
const ASK_AGAIN_MS = 500;
/** More waiting than this and the decoder is behind: what it holds is thrown away for a new whole picture. */
const BEHIND = 20;

let canvas: OffscreenCanvas | null = null;
let context: OffscreenCanvasRenderingContext2D | null = null;
let port: MessagePort | null = null;
let content: Rect | null = null;
let config: VideoConfig | null = null;
let decoder: VideoDecoder | null = null;
let joiner = new Assembler();
let needsKey = true;
let asking: ReturnType<typeof setTimeout> | null = null;
let drawn = "";

function askKey(): void {
  needsKey = true;
  if (asking !== null || !config) return;
  port?.postMessage({ t: "key" } satisfies FromScreen);
  asking = setTimeout(() => {
    asking = null;
    if (needsKey) askKey();
  }, ASK_AGAIN_MS);
}

function configure(next: VideoConfig): void {
  config = next;
  joiner.reset();
  needsKey = true; // its key frame is on the way
  if (decoder && decoder.state !== "closed") decoder.close();
  decoder = new VideoDecoder({ output: show, error: () => { if (config === next) askKey(); } });
  start();
}

function start(): void {
  try {
    decoder!.configure({ codec: codecString(config!), codedWidth: config!.width, codedHeight: config!.height, optimizeForLatency: true });
  } catch (e) {
    if (e instanceof ProtocolError || e instanceof DOMException) self.postMessage({ t: "cannot" });
    else throw e;
  }
}

function feed(unit: Unit | null): void {
  if (joiner.needsKey) askKey();
  if (!unit || !decoder || !config) return;
  const key = (unit.flags & KEY) !== 0;
  if (!key && needsKey) return askKey();
  if (decoder.state === "closed") {
    // It failed on something. A whole picture starts a new one.
    if (!key) return askKey();
    decoder = new VideoDecoder({ output: show, error: () => askKey() });
    start();
  }
  if (decoder.state !== "configured") return;
  if (!key && decoder.decodeQueueSize > BEHIND) {
    decoder.reset();
    start();
    return askKey();
  }
  if (key) {
    needsKey = false;
    if (asking !== null) clearTimeout(asking);
    asking = null;
  }
  decoder.decode(new EncodedVideoChunk({ type: key ? "key" : "delta", timestamp: unit.ptsUs, data: key ? keyFrame(config, unit.accessUnit) : unit.accessUnit }));
}

/** Drawn as it comes: the browser puts the newest on the screen at the screen's own pace. */
function show(frame: VideoFrame): void {
  const w = frame.displayWidth;
  const h = frame.displayHeight;
  const fits = content && content.w > 0 && content.h > 0 && content.x + content.w <= w && content.y + content.h <= h;
  const part = fits ? content! : { x: 0, y: 0, w, h };
  if (canvas && context) {
    if (canvas.width !== part.w || canvas.height !== part.h) {
      canvas.width = part.w;
      canvas.height = part.h;
    }
    context.drawImage(frame, part.x, part.y, part.w, part.h, 0, 0, part.w, part.h);
  }
  frame.close();
  const size = `${part.w}x${part.h}`;
  if (size !== drawn) self.postMessage({ t: "drawn", w: part.w, h: part.h });
  drawn = size;
}

function video(type: number, payload: Bytes): void {
  try {
    if (type === Type.VIDEO_CONFIG) {
      drawn = ""; // the first picture after it is told, so a cover knows when to go
      configure(readVideoConfig(payload));
    } else if (type === Type.VIDEO_CHUNK) feed(joiner.chunk(readVideoChunk(payload)));
    else feed(joiner.whole(readVideoFrame(payload)));
  } catch (e) {
    if (!(e instanceof ProtocolError)) throw e;
    joiner = new Assembler();
    askKey();
  }
}

self.onmessage = ({ data }) => {
  switch (data.t) {
    case "canvas":
      canvas = data.canvas;
      context = canvas.getContext("2d", { alpha: false, desynchronized: true });
      return;
    case "port":
      port?.close();
      port = data.port;
      port.onmessage = ({ data: m }: MessageEvent<ToScreen>) => { if (m.t === "video") video(m.type, m.payload); };
      return;
    case "content":
      content = data.content;
      return;
  }
};
