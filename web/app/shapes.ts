/** The mark and the expressive shapes (docs/design/one-look.md "Shapes"). */
import { svg } from "./dom.ts";

const N = 120;
type Radius = (t: number) => number;
const wave = (n: number, a: number): Radius => (t) => 1 - a + a * Math.cos(n * t);
/** The numbers and the order of `CoShape` on the phone (Look.kt) and the Mac (CoLook.swift). */
const RADII = {
  circle: wave(0, 0), cookie: wave(9, 0.06), clover: wave(4, 0.17), burst: wave(10, 0.1), flower: wave(8, 0.12), puff: wave(6, 0.11),
} satisfies Record<string, Radius>;
export type ShapeName = keyof typeof RADII;
const NAMES = Object.keys(RADII) as ShapeName[];

/** A pairing code's digit wears the same shape on every screen (PAIR-4). */
export const digitShape = (digit: string): ShapeName => NAMES[Number(digit) % NAMES.length]!;

/** A shape for `clip-path`. */
export const shape = (name: ShapeName): string => `polygon(${Array.from({ length: N }, (_, i) => {
  const t = (i / N) * 2 * Math.PI;
  const r = RADII[name](t) * 50;
  return `${(50 + r * Math.cos(t)).toFixed(1)}% ${(50 + r * Math.sin(t)).toFixed(1)}%`;
}).join()})`;

const O = `${Array.from({ length: 90 }, (_, i) => {
  const t = (i / 90) * 2 * Math.PI;
  const r = 14 * (0.9 + 0.1 * Math.cos(8 * t));
  return `${i ? "L" : "M"}${(69 + r * Math.cos(t)).toFixed(1)},${(57 + r * Math.sin(t)).toFixed(1)}`;
}).join("")}Z`;

/** "Co": the C is the computer, the O the phone. Its class says how close they are. */
export function mark(size: number, how: "in" | "out" | "gone" | "spin"): SVGSVGElement {
  const s = svg("8 22 112 62", ["M49,33.5A20.5,20.5 0 1 0 36,71H69", O], { class: `mark ${how}`, width: String(size * 1.3), height: String(size * 0.72) });
  s.lastElementChild!.setAttribute("class", "o");
  return s;
}
