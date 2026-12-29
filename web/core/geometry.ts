/** A pane's size as the phone's display, and a point in it as the phone's (WIN-5). */
import type { Rect, Size } from "./apps.ts";

export interface Limits { readonly widthAlign: number; readonly heightAlign: number; readonly maxWidth: number; readonly maxHeight: number; readonly maxPixels60: number }
const DEFAULT: Limits = { widthAlign: 16, heightAlign: 16, maxWidth: 2560, maxHeight: 2560, maxPixels60: 2560 * 1600 };
const MIN = 320;

export function limits(encoder: unknown): Limits {
  const e = (encoder ?? {}) as Partial<Record<keyof Limits, unknown>>;
  const n = (k: keyof Limits): number => (typeof e[k] === "number" && e[k] > 0 ? e[k] : DEFAULT[k]);
  return { widthAlign: n("widthAlign"), heightAlign: n("heightAlign"), maxWidth: n("maxWidth"), maxHeight: n("maxHeight"), maxPixels60: n("maxPixels60") };
}

/** CSS pixels to an exact picture the phone can encode; the app keeps the pane's size in dp. */
export function ask(width: number, height: number, ratio: number, by: Limits): Size {
  const w = Math.max(1, width * ratio);
  const h = Math.max(1, height * ratio);
  const fit = Math.min(1, by.maxWidth / w, by.maxHeight / h, Math.sqrt(by.maxPixels60 / (w * h)));
  const step = (n: number, align: number, max: number): number => Math.min(max, Math.max(Math.ceil(MIN / align) * align, Math.floor((n * fit) / align) * align));
  const size = { w: step(w, by.widthAlign, by.maxWidth), h: step(h, by.heightAlign, by.maxHeight) };
  return { ...size, dpi: Math.round((160 * size.w) / Math.max(1, width)) };
}

/** The whole phone in the pane, with the phone's own dp width. */
export function askPhone(width: number, height: number, ratio: number, screen: { w: number; h: number; dpi: number }, by: Limits): Size {
  const fit = Math.min(1, (width * ratio) / screen.w, (height * ratio) / screen.h);
  const size = ask(screen.w * fit, screen.h * fit, 1, by);
  return { ...size, dpi: Math.max(72, Math.round((screen.dpi * size.w) / screen.w)) };
}

/** Where a picture goes in a box: a pixel for a pixel when it nearly fits, whole and centred when not. */
export function place(picture: { w: number; h: number }, box: { w: number; h: number }): Rect {
  if (picture.w <= 0 || picture.h <= 0) return { x: 0, y: 0, ...box };
  const same = Math.abs((picture.w / picture.h) / (box.w / box.h) - 1) <= 0.02;
  if (same) return { x: 0, y: 0, ...box };
  const scale = Math.min(box.w / picture.w, box.h / picture.h);
  const w = picture.w * scale;
  const h = picture.h * scale;
  return { x: (box.w - w) / 2, y: (box.h - h) / 2, w, h };
}
