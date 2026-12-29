/**
 * One connection from its first byte to a session, or to the word it was refused with
 * (docs/PROTOCOL.md "Browsers", "Session handshake", "Pairing"). Pure: checks that need
 * crypto are asked for as actions and come back as events.
 */
import type { Message } from "./frames.ts";

export type Shake =
  /** Our proof is sent; the phone's is awaited, or being checked. */
  | { readonly phase: "proving"; readonly checking: boolean }
  /** A phone we pin has our hello. */
  | { readonly phase: "greeting" }
  /** A phone we do not pin was asked to pair. */
  | { readonly phase: "asking" }
  | { readonly phase: "committed"; readonly commit: string; readonly checking: boolean }
  /** Both screens show the code; the person answers on the phone. */
  | { readonly phase: "comparing"; readonly code: string }
  /** Pinned by both; the session is next. */
  | { readonly phase: "paired" }
  /** The phone's own part is not running: its app says what it needs. */
  | { readonly phase: "setup"; readonly needs: string }
  | { readonly phase: "up"; readonly session: string }
  | { readonly phase: "closed"; readonly code: string };

export type ShakeEvent =
  | { readonly type: "message"; readonly message: Message }
  /** The proof holds; `known` when its key is the one we pin. */
  | { readonly type: "proved"; readonly known: boolean }
  /** The revealed nonce matches the commitment, and these are the digits. */
  | { readonly type: "digits"; readonly code: string }
  /** A check failed. */
  | { readonly type: "bad"; readonly code: "protocol" | "pair_commit" }
  | { readonly type: "closed" };

export type ShakeAction =
  | { readonly type: "checkProof"; readonly message: Message }
  | { readonly type: "hello"; readonly pair: boolean }
  | { readonly type: "sendNonce" }
  | { readonly type: "checkReveal"; readonly commit: string; readonly nonce: string }
  | { readonly type: "refuse"; readonly code: string }
  /** Keep the phone's identity, the key it gave us and its card. */
  | { readonly type: "pin" }
  | { readonly type: "begin"; readonly welcome: Message }
  | { readonly type: "close" };

export interface ShakeStep { readonly state: Shake; readonly actions: readonly ShakeAction[] }

export const start: Shake = { phase: "proving", checking: false };

const to = (state: Shake, ...actions: ShakeAction[]): ShakeStep => ({ state, actions });
const over = (code: string, ...actions: ShakeAction[]): ShakeStep => to({ phase: "closed", code }, ...actions, { type: "close" });
/** Out of place: say so, as the phone does. Before the proof nothing is said. */
const protocol = (state: Shake): ShakeStep =>
  state.phase === "proving" ? over("protocol") : over("protocol", { type: "refuse", code: "protocol" });

export function shake(state: Shake, event: ShakeEvent): ShakeStep {
  if (state.phase === "closed" || state.phase === "up") return to(state);
  switch (event.type) {
    case "closed": return over("lost");
    case "bad":
      return event.code === "pair_commit" ? over("pair_commit", { type: "refuse", code: "pair_commit" }) : protocol(state);
    case "proved":
      if (state.phase !== "proving" || !state.checking) return to(state);
      return to({ phase: event.known ? "greeting" : "asking" }, { type: "hello", pair: !event.known });
    case "digits":
      return state.phase === "committed" && state.checking ? to({ phase: "comparing", code: event.code }) : to(state);
    case "message": return heard(state, event.message);
  }
}

function heard(state: Exclude<Shake, { phase: "closed" | "up" }>, m: Message): ShakeStep {
  if (state.phase === "proving") {
    return m.t === "web.auth" && !state.checking ? to({ phase: "proving", checking: true }, { type: "checkProof", message: m }) : protocol(state);
  }
  if (m.t === "error") return over(typeof m["code"] === "string" ? m["code"] : "protocol");
  switch (state.phase) {
    case "asking":
      return m.t === "pair.commit" && typeof m["c"] === "string"
        ? to({ phase: "committed", commit: m["c"], checking: false }, { type: "sendNonce" }) : protocol(state);
    case "committed":
      return m.t === "pair.reveal" && typeof m["n"] === "string" && !state.checking
        ? to({ ...state, checking: true }, { type: "checkReveal", commit: state.commit, nonce: m["n"] }) : protocol(state);
    case "comparing":
      return m.t === "pair.ok" ? to({ phase: "paired" }, { type: "pin" }) : protocol(state);
    // A phone we do not pin gets here only through the digits: a welcome before them is refused above.
    case "greeting":
    case "paired":
    case "setup":
      if (m.t === "setup" && typeof m["needs"] === "string") return to({ phase: "setup", needs: m["needs"] });
      if (m.t === "welcome" && typeof m["session"] === "string") return to({ phase: "up", session: m["session"] }, { type: "begin", welcome: m });
      return protocol(state);
  }
}
