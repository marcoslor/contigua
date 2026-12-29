/**
 * Which window holds the connection, for one browser (docs/design/web-client.md §6).
 * Pure: the shared worker feeds it events and carries out what it returns.
 */

export type WindowId = string;

export type Carrier =
  /** No connection and none wanted: no window, or no phone known. */
  | { readonly phase: "none"; readonly windows: readonly WindowId[]; readonly known: boolean }
  | {
      readonly phase: "dialling";
      readonly windows: readonly WindowId[];
      readonly carrier: WindowId;
      /** Failures in a row, for the backoff. */
      readonly failures: number;
      /** False while the backoff runs. */
      readonly trying: boolean;
      /** The phone may still hold the session: join it. */
      readonly session: boolean;
      /** A session was up before, so its apps are opened again in a new one. */
      readonly hadSession: boolean;
    }
  | { readonly phase: "carried"; readonly windows: readonly WindowId[]; readonly carrier: WindowId };

export type CarrierEvent =
  | { readonly type: "opened"; readonly window: WindowId }
  | { readonly type: "closed"; readonly window: WindowId }
  /** A phone is paired, or a scan has begun a pairing in `window`, which holds that connection already. */
  | { readonly type: "known"; readonly window?: WindowId }
  | { readonly type: "connected" }
  | { readonly type: "failed" }
  | { readonly type: "backoffOver" }
  /** 30 s without a connection: the phone has ended the session. */
  | { readonly type: "graceOver" }
  | { readonly type: "forgotten" }
  /** The person leaves this phone for another; nothing of it is deleted. */
  | { readonly type: "left" };

export type CarrierAction =
  /** Replaces a try still under way. */
  | { readonly type: "dial"; readonly window: WindowId; readonly join: boolean }
  | { readonly type: "backoff"; readonly ms: number }
  | { readonly type: "startGrace" }
  | { readonly type: "stopTimers" }
  /** The same session on a new path: replay what was not acknowledged. */
  | { readonly type: "resume" }
  | { readonly type: "begin"; readonly reopenApps: boolean }
  | { readonly type: "closeApps"; readonly window: WindowId }
  /** Close the connection, if there is one, and drop the session. */
  | { readonly type: "end" }
  | { readonly type: "wipe" };

export interface CarrierStep { readonly state: Carrier; readonly actions: readonly CarrierAction[] }

export const GRACE_MS = 30_000;
const BACKOFF_MS = [1_000, 2_000, 4_000, 8_000, 15_000];

export const initial: Carrier = { phase: "none", windows: [], known: false };

const stay = (state: Carrier): CarrierStep => ({ state, actions: [] });
const without = (windows: readonly WindowId[], gone: WindowId): WindowId[] => windows.filter((w) => w !== gone);
/** The window after `last`, so one that cannot connect is not tried for ever. */
const nextAfter = (windows: readonly WindowId[], last: WindowId): WindowId =>
  windows[(windows.indexOf(last) + 1) % windows.length]!;

export function step(state: Carrier, event: CarrierEvent): CarrierStep {
  switch (state.phase) {
    case "none": return none(state, event);
    case "dialling": return dialling(state, event);
    case "carried": return carried(state, event);
  }
}

function start(windows: readonly WindowId[], first?: WindowId): CarrierStep {
  const carrier = first !== undefined && windows.includes(first) ? first : windows[0]!;
  return {
    state: { phase: "dialling", windows, carrier, failures: 0, trying: true, session: false, hadSession: false },
    actions: [{ type: "dial", window: carrier, join: false }],
  };
}

function none(state: Extract<Carrier, { phase: "none" }>, event: CarrierEvent): CarrierStep {
  switch (event.type) {
    case "opened": {
      const windows = [...without(state.windows, event.window), event.window];
      return state.known ? start(windows) : stay({ ...state, windows });
    }
    case "closed": return stay({ ...state, windows: without(state.windows, event.window) });
    case "known": return state.windows.length > 0 ? start(state.windows, event.window) : stay({ ...state, known: true });
    case "forgotten": return { state: { ...state, known: false }, actions: [{ type: "wipe" }] };
    case "left": return stay({ ...state, known: false });
    case "connected":
    case "failed":
    case "backoffOver":
    case "graceOver": return stay(state);
  }
}

function dialling(state: Extract<Carrier, { phase: "dialling" }>, event: CarrierEvent): CarrierStep {
  switch (event.type) {
    case "opened": return stay({ ...state, windows: [...without(state.windows, event.window), event.window] });
    case "closed": {
      const windows = without(state.windows, event.window);
      const closeApps: CarrierAction = { type: "closeApps", window: event.window };
      if (windows.length === 0) return over([closeApps]);
      if (event.window !== state.carrier) return { state: { ...state, windows }, actions: [closeApps] };
      const carrier = nextAfter(state.windows, state.carrier);
      return retry({ ...state, windows, carrier }, [closeApps]);
    }
    case "failed": return state.trying ? retry({ ...state, carrier: nextAfter(state.windows, state.carrier) }, []) : stay(state);
    case "backoffOver":
      if (state.trying) return stay(state);
      return { state: { ...state, trying: true }, actions: [{ type: "dial", window: state.carrier, join: state.session }] };
    case "connected":
      return {
        state: { phase: "carried", windows: state.windows, carrier: state.carrier },
        actions: [{ type: "stopTimers" }, state.session ? { type: "resume" } : { type: "begin", reopenApps: state.hadSession }],
      };
    case "graceOver": {
      if (!state.session) return stay(state);
      const next = { ...state, session: false };
      // The join under way names a session the phone has ended: ask for a new one.
      return { state: next, actions: state.trying ? [{ type: "dial", window: state.carrier, join: false }] : [] };
    }
    case "forgotten": return forgotten(state.windows, true);
    case "left": return forgotten(state.windows, false);
    case "known": return stay(state);
  }
}

function carried(state: Extract<Carrier, { phase: "carried" }>, event: CarrierEvent): CarrierStep {
  switch (event.type) {
    case "opened": return stay({ ...state, windows: [...without(state.windows, event.window), event.window] });
    case "closed": {
      const windows = without(state.windows, event.window);
      const closeApps: CarrierAction = { type: "closeApps", window: event.window };
      if (windows.length === 0) return over([closeApps]);
      if (event.window !== state.carrier) return { state: { ...state, windows }, actions: [closeApps] };
      return lost(windows, nextAfter(state.windows, state.carrier), [closeApps]);
    }
    case "failed": return lost(state.windows, nextAfter(state.windows, state.carrier), []);
    case "forgotten": return forgotten(state.windows, true);
    case "left": return forgotten(state.windows, false);
    case "known":
    case "connected":
    case "backoffOver":
    case "graceOver": return stay(state);
  }
}

function retry(state: Extract<Carrier, { phase: "dialling" }>, before: CarrierAction[]): CarrierStep {
  const ms = BACKOFF_MS[Math.min(state.failures, BACKOFF_MS.length - 1)]!;
  return { state: { ...state, failures: state.failures + 1, trying: false }, actions: [...before, { type: "backoff", ms }] };
}

/** A working connection is gone: another window joins the same session at once. */
function lost(windows: readonly WindowId[], carrier: WindowId, before: CarrierAction[]): CarrierStep {
  return {
    state: { phase: "dialling", windows, carrier, failures: 0, trying: true, session: true, hadSession: true },
    actions: [...before, { type: "startGrace" }, { type: "dial", window: carrier, join: true }],
  };
}

const over = (before: CarrierAction[]): CarrierStep =>
  ({ state: { phase: "none", windows: [], known: true }, actions: [...before, { type: "stopTimers" }, { type: "end" }] });

const forgotten = (windows: readonly WindowId[], wipe: boolean): CarrierStep =>
  ({ state: { phase: "none", windows, known: false }, actions: [{ type: "stopTimers" }, { type: "end" }, ...(wipe ? [{ type: "wipe" } as const] : [])] });
