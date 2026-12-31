import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { CODE, digitShape, MOVES, shape, type ShapeName } from "../app/shapes.ts";

test("WEB-8, PAIR-4: a digit has one shape, the one it has on the phone and the Mac", () => {
  // CoShape.of in Look.kt and CoLook.swift; UiStateTest and DiscoveryAndStoresTests hold the same list.
  assert.deepEqual([..."0123456789"].map(digitShape),
    ["circle", "cookie", "clover", "burst", "flower", "puff", "circle", "cookie", "clover", "burst"]);
});

test("PAIR-4: the outlines are the phone's and the Mac's: a circle whose radius swells", () => {
  const swells: Record<ShapeName, [lobes: number, depth: number]> =
    { circle: [0, 0], cookie: [9, 0.06], clover: [4, 0.17], burst: [10, 0.1], flower: [8, 0.12], puff: [6, 0.11] };
  for (const [name, [lobes, depth]] of Object.entries(swells) as [ShapeName, [number, number]][]) {
    const points = [...shape(name).matchAll(/([\d.]+)% ([\d.]+)%/g)].map(([, x, y]) => [Number(x) - 50, Number(y) - 50] as const);
    assert.equal(points.length, 120);
    points.forEach(([x, y], i) => {
      const want = 50 * (1 - depth + depth * Math.cos(lobes * (i / 120) * 2 * Math.PI));
      assert.ok(Math.abs(Math.hypot(x, y) - want) < 0.1, `${name} at point ${i}: ${Math.hypot(x, y)}, not ${want}`);
    });
  }
});

test("PAIR-4: the digits move as on the phone and the Mac", () => {
  const all = JSON.parse(readFileSync(new URL("../../protocol/vectors/pairing_code.json", import.meta.url), "utf8"));
  assert.deepEqual([..."0123456789"].map(digitShape), all.shapes);
  assert.deepEqual(MOVES, all.moves);
  for (const [name, ms] of Object.entries(CODE)) assert.equal(ms, all[name], name);
  // Every digit of six is done, and stands still, before the first moves again.
  assert.ok(CODE.firstMs + 5 * CODE.stepMs + CODE.moveMs < CODE.cycleMs);
});
