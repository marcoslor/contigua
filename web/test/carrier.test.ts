// Every state with every event (docs/design/web-client.md §6, the carrier).
import assert from "node:assert/strict";
import test from "node:test";
import { initial, step, type Carrier, type CarrierEvent } from "../core/carrier.ts";

const open = (window: string): CarrierEvent => ({ type: "opened", window });
const close = (window: string): CarrierEvent => ({ type: "closed", window });
const e = (type: "known" | "connected" | "failed" | "backoffOver" | "graceOver" | "forgotten" | "left"): CarrierEvent => ({ type });

/** Runs events; returns the last step as short words. */
function run(...events: CarrierEvent[]): { state: Carrier; did: string[] } {
  let state = initial;
  let did: string[] = [];
  for (const event of events) {
    const next = step(state, event);
    state = next.state;
    did = next.actions.map((a) => [a.type, ...Object.entries(a).filter(([k]) => k !== "type").map(([, v]) => String(v))].join(" "));
  }
  return { state, did };
}
const carried = [e("known"), open("a"), e("connected"), open("b"), open("c")];
const reaching = [...carried, e("failed")];
const waiting = [...reaching, e("failed")];

const rows: [string, CarrierEvent[], string[], Partial<Extract<Carrier, { phase: "dialling" }>> | Record<string, unknown>][] = [
  // None
  ["a window with no phone known waits", [open("a")], [], { phase: "none", windows: ["a"] }],
  ["it dials when a phone is known", [open("a"), e("known")], ["dial a false"], { phase: "dialling", carrier: "a" }],
  ["a window with a phone known dials", [e("known"), open("a")], ["dial a false"], { phase: "dialling", carrier: "a" }],
  ["a closed window is not dialled later", [open("a"), open("b"), close("a"), e("known")], ["dial b false"], { carrier: "b" }],
  ["forgetting wipes", [open("a"), e("forgotten")], ["wipe"], { phase: "none", windows: ["a"], known: false }],
  ["a scan's own window carries", [open("a"), open("b"), { type: "known", window: "b" }], ["dial b false"], { phase: "dialling", carrier: "b" }],
  ["a window that has closed carries nothing", [open("a"), open("b"), close("b"), { type: "known", window: "b" }], ["dial a false"], { carrier: "a" }],
  ["leaving a phone nobody uses wipes nothing", [e("known"), e("left"), open("a")], [], { phase: "none", known: false }],
  ["nothing else moves None", [open("a"), e("connected"), e("failed"), e("backoffOver"), e("graceOver")], [], { phase: "none", windows: ["a"] }],
  // Dialling, first time
  ["connected begins a session", [e("known"), open("a"), e("connected")], ["stopTimers", "begin false"], { phase: "carried", carrier: "a" }],
  ["a failure waits 1 s", [e("known"), open("a"), e("failed")], ["backoff 1000"], { trying: false, failures: 1 }],
  ["then dials again", [e("known"), open("a"), e("failed"), e("backoffOver")], ["dial a false"], { trying: true }],
  ["the backoff stops growing at 15 s", [e("known"), open("a"), ...Array.from({ length: 7 }, () => [e("failed"), e("backoffOver")]).flat(), e("failed")], ["backoff 15000"], { failures: 8 }],
  ["a second failure of one try counts once", [e("known"), open("a"), e("failed"), e("failed")], [], { failures: 1 }],
  ["a stray backoff changes nothing", [e("known"), open("a"), e("backoffOver")], [], { trying: true }],
  ["no session, so its grace changes nothing", [e("known"), open("a"), e("graceOver")], [], { session: false }],
  ["known again changes nothing", [e("known"), open("a"), e("known")], [], { phase: "dialling" }],
  ["the next window takes the next try", [e("known"), open("a"), open("b"), e("failed"), e("backoffOver")], ["dial b false"], { carrier: "b" }],
  ["the dialling window closes: another, after the backoff", [e("known"), open("a"), open("b"), close("a")], ["closeApps a", "backoff 1000"], { carrier: "b", windows: ["b"] }],
  ["another window closes: the try goes on", [e("known"), open("a"), open("b"), close("b")], ["closeApps b"], { carrier: "a", trying: true }],
  ["the last window closes", [e("known"), open("a"), close("a")], ["closeApps a", "stopTimers", "end"], { phase: "none", known: true }],
  ["forgotten while dialling", [e("known"), open("a"), e("forgotten")], ["stopTimers", "end", "wipe"], { phase: "none", known: false, windows: ["a"] }],
  // Carried
  ["another window opens", carried, [], { phase: "carried", carrier: "a", windows: ["a", "b", "c"] }],
  ["the carrier closes: another joins at once", [...carried, close("a")], ["closeApps a", "startGrace", "dial b true"], { phase: "dialling", carrier: "b", session: true }],
  ["its connection fails: another joins at once", reaching, ["startGrace", "dial b true"], { windows: ["a", "b", "c"], carrier: "b" }],
  ["one window alone tries again itself", [e("known"), open("a"), e("connected"), e("failed")], ["startGrace", "dial a true"], { carrier: "a" }],
  ["a window that carries nothing closes", [...carried, close("b")], ["closeApps b"], { phase: "carried", windows: ["a", "c"] }],
  ["the last one closes", [e("known"), open("a"), e("connected"), close("a")], ["closeApps a", "stopTimers", "end"], { phase: "none" }],
  ["left for another phone", [...carried, e("left")], ["stopTimers", "end"], { phase: "none", windows: ["a", "b", "c"], known: false }],
  ["left while dialling", [e("known"), open("a"), e("left")], ["stopTimers", "end"], { phase: "none", known: false }],
  ["forgotten while carried", [...carried, e("forgotten")], ["stopTimers", "end", "wipe"], { phase: "none", windows: ["a", "b", "c"] }],
  ["nothing else moves Carried", [...carried, e("known"), e("connected"), e("backoffOver"), e("graceOver")], [], { phase: "carried", carrier: "a" }],
  // Dialling, with a session to join
  ["a join resumes the session", [...reaching, e("connected")], ["stopTimers", "resume"], { phase: "carried", carrier: "b" }],
  ["a failed join tries the next window", [...waiting, e("backoffOver")], ["dial c true"], { carrier: "c" }],
  ["30 s over during a try: ask for a new session", [...reaching, e("graceOver")], ["dial b false"], { session: false }],
  ["30 s over during the backoff: the next try is new", [...waiting, e("graceOver"), e("backoffOver")], ["dial c false"], { session: false }],
  ["the new session opens the apps again", [...reaching, e("graceOver"), e("connected")], ["stopTimers", "begin true"], { phase: "carried" }],
  // Afterwards
  ["a window opened after the last closed dials", [e("known"), open("a"), e("connected"), close("a"), open("b")], ["dial b false"], { hadSession: false }],
  ["a new phone after forgetting dials", [...carried, e("forgotten"), e("known")], ["dial a false"], { phase: "dialling" }],
];

for (const [name, events, did, state] of rows) {
  test(name, () => {
    const end = run(...events);
    assert.deepEqual(end.did, did);
    assert.partialDeepStrictEqual(end.state, state);
  });
}
