/** What a window and the shared worker say to each other. Types alone. */
import type { App, Size, What } from "../core/apps.ts";
import type { Bytes } from "../core/frames.ts";
import type { PublicIdentity } from "../core/proof.ts";
import type { Clip, DropRefusal, DropState, Pulled } from "../core/transfers.ts";

export type Channel = "ctl" | "video" | "audio";

/** A whole Contigua, one app installed or popped out. */
export type WindowKind = "main" | "app";
export interface Can { readonly codecs: readonly ("avc" | "hevc")[]; readonly sound: readonly number[]; readonly name: string }

export type Do =
  | { readonly do: "scan"; readonly temporary: boolean }
  | { readonly do: "stopScan" }
  | { readonly do: "retry" }
  | { readonly do: "forget" }
  | { readonly do: "use"; readonly phone: string }
  | { readonly do: "open"; readonly what: What; readonly label: string; readonly size: Size }
  | { readonly do: "claim"; readonly app: number }
  /** Back to the window it was popped out of, or any whole Contigua. */
  | { readonly do: "putBack"; readonly app: number; readonly to: string }
  | { readonly do: "again" | "close"; readonly app: number }
  | { readonly do: "show"; readonly app: number; readonly on: boolean }
  | { readonly do: "size"; readonly app: number; readonly size: Size }
  | { readonly do: "nav"; readonly app: number; readonly action: "back" | "home" | "recents" }
  | { readonly do: "text"; readonly app: number; readonly text: string }
  | { readonly do: "pasteImage"; readonly app: number; readonly image: Blob }
  | { readonly do: "files"; readonly files: readonly File[]; readonly target: string | null }
  | { readonly do: "cancelFiles" | "dismissFiles" }
  | { readonly do: "sendClip"; readonly clip: string | Blob }
  | { readonly do: "set"; readonly sound?: boolean; readonly clipboard?: boolean }
  | { readonly do: "icon"; readonly pkg: string }
  | { readonly do: "installed"; readonly id: string; readonly pkg: string; readonly label: string; readonly icon: string }
  | { readonly do: "log" };

/** Asked with a number and answered with it. */
export type Ask = { readonly ask: "pull" } | { readonly ask: "page"; readonly app: number };
export type Answer = Pulled | { readonly url: string | null } | null;

/** What the shared worker asks of a window's keys (vault.ts). */
export type Vault = { readonly do: "make" } | { readonly do: "keep"; readonly id: string } | { readonly do: "sign"; readonly id: string; readonly bytes: Bytes };
export type VaultAnswer = PublicIdentity | { readonly sig: Bytes } | null;

export type FromWindow =
  | { readonly t: "hi"; readonly window: string; readonly kind: WindowKind; readonly visible: boolean; readonly can: Can }
  | { readonly t: "bye" }
  | { readonly t: "visible"; readonly on: boolean }
  /** A click has let this window play sound. */
  | { readonly t: "canPlay" }
  /** Our own side of the call, which goes no further than the worker. */
  | { readonly t: "offer"; readonly dial: number; readonly sdp: string }
  | { readonly t: "opened" | "closed"; readonly dial: number }
  | { readonly t: "data"; readonly dial: number; readonly channel: Channel; readonly bytes: Bytes }
  | { readonly t: "input"; readonly app: number; readonly type: number; readonly payload: Bytes }
  | { readonly t: "screen"; readonly app: number; readonly port: MessagePort }
  | { readonly t: "ask"; readonly n: number; readonly what: Ask }
  | { readonly t: "vault"; readonly n: number; readonly answer: VaultAnswer }
  | ({ readonly t: "do" } & Do);

export type ToWindow =
  | { readonly t: "view"; readonly view: View }
  | { readonly t: "vault"; readonly n: number; readonly what: Vault }
  | { readonly t: "dial"; readonly dial: number }
  /** The phone's side, as the worker wrote it: the call begins. */
  | { readonly t: "answer"; readonly dial: number; readonly sdp: string }
  /** The phone may also be here. */
  | { readonly t: "also"; readonly dial: number; readonly candidate: string }
  | { readonly t: "send"; readonly dial: number; readonly bytes: Bytes }
  | { readonly t: "hang"; readonly dial: number }
  | { readonly t: "sound"; readonly on: boolean }
  | { readonly t: "audio"; readonly type: number; readonly payload: Bytes }
  | { readonly t: "icon"; readonly pkg: string; readonly png: string }
  | { readonly t: "clip"; readonly clip: Clip }
  | { readonly t: "raise"; readonly app: number }
  | { readonly t: "log"; readonly text: string }
  | { readonly t: "answered"; readonly n: number; readonly answer: Answer };

/** What a decoder hears on its own port. */
export type ToScreen = { readonly t: "stream" } | { readonly t: "video"; readonly type: number; readonly payload: Bytes };
export type FromScreen = { readonly t: "key" };

export type Link =
  | { readonly at: "start" }
  | { readonly at: "scan"; readonly url: string | null; readonly temporary: boolean; readonly problem: string | null }
  | { readonly at: "compare"; readonly digits: string }
  | { readonly at: "reaching" }
  | { readonly at: "away" }
  | { readonly at: "setup"; readonly needs: string }
  | { readonly at: "refused"; readonly code: string }
  | { readonly at: "up" };

export interface PhoneApp { readonly pkg: string; readonly label: string }
export interface View {
  readonly link: Link;
  readonly phone: { readonly id: string; readonly name: string } | null;
  readonly phones: readonly { readonly id: string; readonly name: string }[];
  readonly device: { readonly screen: { readonly w: number; readonly h: number; readonly dpi: number } | null; readonly encoder: unknown };
  readonly state: { readonly battery: number | null; readonly charging: boolean; readonly locked: boolean; readonly screen: boolean };
  readonly apps: readonly PhoneApp[];
  readonly recent: readonly string[];
  readonly open: readonly App[];
  readonly settings: { readonly sound: boolean; readonly clipboard: boolean };
  /** Sound really plays in some window. */
  readonly playing: boolean;
  readonly clips: readonly Clip[];
  readonly drop: DropState | null;
  readonly refusedDrop: DropRefusal | null;
  readonly temporary: boolean;
}
