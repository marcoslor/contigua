/** The meeting server's four requests a browser makes (docs/MEET.md). */
import type { Bytes } from "../core/frames.ts";

declare const MEET: string; // set by the build; empty when the server also serves the page

export class MeetError extends Error {
  readonly status: number;
  constructor(status: number) {
    super(`meet ${status}`);
    this.status = status;
  }
}

async function ask(path: string, signal: AbortSignal, body?: Bytes): Promise<Response> {
  let r: Response;
  try {
    r = await fetch(`${MEET}/v1/${path}`, { signal, cache: "no-store", credentials: "omit", ...(body && { method: "POST", body }) });
  } catch {
    throw new MeetError(0);
  }
  if (!r.ok) throw new MeetError(r.status);
  return r;
}
const bytes = async (r: Response): Promise<Bytes> => new Uint8Array(await r.arrayBuffer());

export async function invite(offer: Bytes, signal: AbortSignal): Promise<{ id: string; seconds: number }> {
  const { invite: id, seconds } = await (await ask("invites", signal, offer)).json();
  if (typeof id !== "string" || !/^[A-Za-z0-9_-]{22}$/.test(id) || typeof seconds !== "number") throw new MeetError(0);
  return { id, seconds };
}

/** Waits for the phone; the server answers 204 when it should be asked again. */
export async function answerTo(id: string, signal: AbortSignal): Promise<Bytes> {
  for (;;) {
    const r = await ask(`invites/${id}/answer`, signal);
    if (r.status === 200) return bytes(r);
  }
}

export const note = async (phone: string, offer: Bytes, signal: AbortSignal): Promise<Bytes> => bytes(await ask(`phones/${phone}/notes`, signal, offer));
