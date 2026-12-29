/** A QR code for our own address: bytes, level M, versions 1 to 10. ISO/IEC 18004. */
import { utf8 } from "./bytes.ts";

/** Per version at level M: check bytes in a block, then the blocks as [count, data bytes]. */
const BLOCKS: readonly (readonly [number, ...(readonly [number, number])[]])[] = [
  [10, [1, 16]], [16, [1, 28]], [26, [1, 44]], [18, [2, 32]], [24, [2, 43]], [16, [4, 27]], [18, [4, 31]], [22, [2, 38], [2, 39]], [22, [3, 36], [2, 37]], [26, [4, 43], [1, 44]],
];
const ALIGN: readonly (readonly number[])[] = [[], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42], [6, 26, 46], [6, 28, 50]];

const EXP = new Uint8Array(512);
const LOG = new Uint8Array(256);
for (let i = 0, x = 1; i < 255; i++) {
  EXP[i] = EXP[i + 255] = x;
  LOG[x] = i;
  x <<= 1;
  if (x > 255) x ^= 0x11d;
}
const times = (a: number, b: number): number => (a && b ? EXP[LOG[a]! + LOG[b]!]! : 0);

function check(data: readonly number[], size: number): number[] {
  let gen = [1];
  for (let i = 0; i < size; i++) {
    const next: number[] = Array(gen.length + 1).fill(0);
    gen.forEach((g, j) => {
      next[j]! ^= g;
      next[j + 1]! ^= times(g, EXP[i]!);
    });
    gen = next;
  }
  const rest = [...data, ...Array<number>(size).fill(0)];
  for (let i = 0; i < data.length; i++) {
    const lead = rest[i]!;
    if (lead) gen.forEach((g, j) => { rest[i + j]! ^= times(g, lead); });
  }
  return rest.slice(data.length);
}

function codewords(bytes: Uint8Array, version: number): number[] {
  const [size, ...groups] = BLOCKS[version - 1]!;
  const room = groups.reduce((n, [count, data]) => n + count * data, 0);
  const bits: number[] = [];
  const put = (value: number, n: number): void => { for (let i = n - 1; i >= 0; i--) bits.push((value >> i) & 1); };
  put(4, 4);
  put(bytes.length, version < 10 ? 8 : 16);
  for (const b of bytes) put(b, 8);
  put(0, Math.min(4, room * 8 - bits.length));
  while (bits.length % 8) bits.push(0);
  const data = Array.from({ length: bits.length / 8 }, (_, i) => bits.slice(i * 8, i * 8 + 8).reduce((n, b) => n * 2 + b, 0));
  for (let pad = 0xec; data.length < room; pad ^= 0xec ^ 0x11) data.push(pad);
  const blocks: number[][] = [];
  for (const [count, length] of groups) for (let i = 0; i < count; i++) blocks.push(data.splice(0, length));
  const checks = blocks.map((b) => check(b, size));
  const woven = (rows: number[][]): number[] => Array.from({ length: Math.max(...rows.map((r) => r.length)) }, (_, i) => rows.flatMap((r) => r[i] ?? [])).flat();
  return [...woven(blocks), ...woven(checks)];
}

const MASKS: readonly ((x: number, y: number) => boolean)[] = [
  (x, y) => (x + y) % 2 === 0, (_x, y) => y % 2 === 0, (x) => x % 3 === 0, (x, y) => (x + y) % 3 === 0,
  (x, y) => (Math.floor(y / 2) + Math.floor(x / 3)) % 2 === 0, (x, y) => ((x * y) % 2) + ((x * y) % 3) === 0,
  (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0, (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
];

function remainder(value: number, by: number, bits: number): number {
  let rest = value << bits;
  for (let i = 31 - Math.clz32(rest); i >= bits; i = 31 - Math.clz32(rest)) rest ^= by << (i - bits);
  return rest;
}

/** Rows of dark and light, without the quiet border. */
export function qr(text: string): boolean[][] {
  const bytes = utf8(text);
  const version = BLOCKS.findIndex(([, ...groups], i) => groups.reduce((n, [c, d]) => n + c * d, 0) - (i < 9 ? 2 : 3) >= bytes.length) + 1;
  if (version === 0) throw new RangeError(`${bytes.length} bytes do not fit`);
  const size = 17 + 4 * version;
  const cells: (boolean | null)[][] = Array.from({ length: size }, () => Array(size).fill(null));
  const fixed: boolean[][] = Array.from({ length: size }, () => Array(size).fill(false));
  const set = (x: number, y: number, dark: boolean): void => {
    if (x < 0 || y < 0 || x >= size || y >= size) return;
    cells[y]![x] = dark;
    fixed[y]![x] = true;
  };
  for (const [cx, cy] of [[3, 3], [size - 4, 3], [3, size - 4]] as const) {
    for (let y = -4; y <= 4; y++) for (let x = -4; x <= 4; x++) {
      const ring = Math.max(Math.abs(x), Math.abs(y));
      set(cx + x, cy + y, ring !== 2 && ring !== 4);
    }
  }
  const at = ALIGN[version - 1]!;
  for (const cy of at) for (const cx of at) {
    if (fixed[cy]![cx]) continue;
    for (let y = -2; y <= 2; y++) for (let x = -2; x <= 2; x++) set(cx + x, cy + y, Math.max(Math.abs(x), Math.abs(y)) !== 1);
  }
  for (let i = 8; i < size - 8; i++) for (const [x, y] of [[i, 6], [6, i]] as const) if (!fixed[y]![x] || i > 0) set(x, y, i % 2 === 0);
  const format = (mask: number): void => {
    const value = ((mask << 10) | remainder(mask, 0x537, 10)) ^ 0x5412; // level M is 00
    const bit = (i: number): boolean => ((value >> i) & 1) === 1;
    for (let i = 0; i < 15; i++) {
      set(8, i < 6 ? i : i < 8 ? i + 1 : size - 15 + i, bit(i));
      set(i < 8 ? size - 1 - i : i < 9 ? 7 : 14 - i, 8, bit(i));
    }
    set(8, size - 8, true);
  };
  format(0);
  if (version >= 7) {
    const value = (version << 12) | remainder(version, 0x1f25, 12);
    for (let i = 0; i < 18; i++) {
      const dark = ((value >> i) & 1) === 1;
      set(size - 11 + (i % 3), Math.floor(i / 3), dark);
      set(Math.floor(i / 3), size - 11 + (i % 3), dark);
    }
  }
  const bits = codewords(bytes, version).flatMap((b) => Array.from({ length: 8 }, (_, i) => (b >> (7 - i)) & 1));
  let next = 0;
  for (let right = size - 1, up = true; right > 0; right -= 2, up = !up) {
    if (right === 6) right = 5;
    for (let i = 0; i < size; i++) {
      const y = up ? size - 1 - i : i;
      for (const x of [right, right - 1]) if (!fixed[y]![x]) cells[y]![x] = bits[next++] === 1;
    }
  }
  let best: { score: number; rows: boolean[][] } | null = null;
  for (const [i, mask] of MASKS.entries()) {
    format(i);
    const rows = cells.map((row, y) => row.map((dark, x) => (fixed[y]![x] ? dark === true : (dark === true) !== mask(x, y))));
    const score = penalty(rows);
    if (!best || score < best.score) best = { score, rows };
  }
  return best!.rows;
}

function penalty(rows: boolean[][]): number {
  const size = rows.length;
  const lines = [...rows, ...rows.map((_, x) => rows.map((r) => r[x]!))].map((l) => l.map((d) => (d ? "1" : "0")).join(""));
  let score = 0;
  for (const line of lines) {
    for (const [run] of line.matchAll(/0{5,}|1{5,}/g)) score += run.length - 2;
    for (const _ of line.matchAll(/(?=10111010000|00001011101)/g)) score += 40;
  }
  let dark = 0;
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    const d = rows[y]![x]!;
    if (d) dark += 1;
    if (x > 0 && y > 0 && rows[y]![x - 1] === d && rows[y - 1]![x] === d && rows[y - 1]![x - 1] === d) score += 3;
  }
  return score + Math.floor(Math.abs((dark * 20) / (size * size) - 10)) * 10;
}
