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

/** When a code's digits arrive and move (PAIR-4). These numbers and MOVES are the phone's (PairingMoves.kt) and the Mac's
 *  (PairingMoves.swift); the tests of all three hold them to protocol/vectors/pairing_code.json. */
export const CODE = { arriveStepMs: 60, arriveScale: 0.4, firstMs: 900, stepMs: 120, moveMs: 900, cycleMs: 3600 };
/** at (0 to 1 of the move), x and y (parts of the tile), scaleX, scaleY, turn (degrees, the shape's alone). */
type Key = [at: number, x: number, y: number, scaleX: number, scaleY: number, turn: number];
export const MOVES: Record<ShapeName, Key[]> = {
  circle: [[0, 0, 0, 1, 1, 0], [0.18, 0, 0.07, 1.12, 0.86, 0], [0.45, 0, -0.26, 0.94, 1.08, 0], [0.7, 0, 0.06, 1.1, 0.88, 0], [0.85, 0, -0.05, 0.98, 1.03, 0], [1, 0, 0, 1, 1, 0]],
  cookie: [[0, 0, 0, 1, 1, 0], [0.25, -0.08, 0, 1, 1, -40], [0.7, 0.06, 0, 1, 1, 140], [1, 0, 0, 1, 1, 120]],
  clover: [[0, 0, 0, 1, 1, 0], [0.2, 0, 0, 0.92, 0.92, -20], [0.7, 0, 0, 1.06, 1.06, 205], [1, 0, 0, 1, 1, 180]],
  burst: [[0, 0, 0, 1, 1, 0], [0.25, 0, 0, 0.82, 0.82, -12], [0.5, 0, 0, 1.16, 1.16, 44], [0.75, 0, 0, 0.97, 0.97, 34], [1, 0, 0, 1, 1, 36]],
  flower: [[0, 0, 0, 1, 1, 0], [0.2, -0.06, 0, 1, 1, -24], [0.45, 0.06, 0, 1, 1, 22], [0.7, -0.03, 0, 1, 1, -10], [1, 0, 0, 1, 1, 0]],
  puff: [[0, 0, 0, 1, 1, 0], [0.2, 0, 0, 1.14, 0.86, 0], [0.42, 0, 0, 0.9, 1.12, 0], [0.64, 0, 0, 1.06, 0.95, 0], [0.82, 0, 0, 0.98, 1.02, 0], [1, 0, 0, 1, 1, 0]],
};

/** The digit's tile moves in the way of its shape, once a cycle and after its neighbour; only the shape turns. */
export function playDigit(tile: Element, face: Element, name: ShapeName, index: number): void {
  const timing = { delay: CODE.firstMs + index * CODE.stepMs, duration: CODE.cycleMs, iterations: Infinity };
  const keys = MOVES[name];
  const frames = (of: (k: Key) => string): Keyframe[] => [
    ...keys.map((k) => ({ offset: k[0] * CODE.moveMs / CODE.cycleMs, transform: of(k), easing: "cubic-bezier(.42, 0, .58, 1)" })),
    { offset: 1, transform: of(keys.at(-1)!) },
  ];
  tile.animate(frames(([, x, y, sx, sy]) => `translate(${x * 100}%, ${y * 100}%) scale(${sx}, ${sy})`), timing);
  face.animate(frames((k) => `rotate(${k[5]}deg)`), timing);
}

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
