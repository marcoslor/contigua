/** What this browser is able to do, asked before anything is shown (WEB-16, WEB-27). */
import { PROBE } from "../core/codec.ts";
import { browserName } from "../core/words.ts";
import type { Can } from "./messages.ts";
import { canPlay } from "./sound.ts";

/** Null when the phone cannot be shown here at all. */
export async function abilities(): Promise<Can | null> {
  if (!("SharedWorker" in window) || !("RTCPeerConnection" in window) || !("VideoDecoder" in window) || !("locks" in navigator) || !isSecureContext) return null;
  if (!("transferControlToOffscreen" in HTMLCanvasElement.prototype)) return null;
  const can = async (codec: string, hardware: boolean): Promise<boolean> =>
    (await VideoDecoder.isConfigSupported({ codec, codedWidth: 1920, codedHeight: 1088, ...(hardware && { hardwareAcceleration: "prefer-hardware" }) }).catch(() => null))?.supported === true;
  if (!(await can(PROBE.avc, false))) return null;
  return { codecs: (await can(PROBE.hevc, true)) ? ["avc", "hevc"] : ["avc"], sound: await canPlay(), name: browserName(navigator.userAgent) };
}

/** Whether the browser will ask before this page may reach the phone's network. */
export async function localNetwork(): Promise<PermissionStatus | null> {
  for (const name of ["local-network", "local-network-access"]) {
    try {
      return await navigator.permissions.query({ name } as unknown as PermissionDescriptor);
    } catch { /* this browser has no such question */ }
  }
  return null;
}
