/**
 * The page's server (docs/MEET.md): the files of web/dist, and boxes in which a phone leaves a sealed card for a browser that
 * waits there. It cannot read a card, never sees a call, and logs nothing.
 */
import { DurableObject } from "cloudflare:workers";
import { network } from "./network.ts";

interface Env {
  readonly ASSETS: Fetcher;
  readonly BOXES: DurableObjectNamespace<Box>;
  readonly WAITS: RateLimit;
  readonly WRITES: RateLimit;
  /** Shortened by the tests. */
  readonly INVITATION_MS?: string;
}

const MAX_CARD = 1024;
const INVITATION_MS = 2 * 60_000;
const PAIRED_MS = 90 * 24 * 60 * 60_000;
/** One browser waits at a box; a few more are its own that have not hung up yet. */
const MAX_WAITING = 8;

/** One box: a card, how long it is kept, and who waits for it. It sleeps while nothing comes, sockets and all. */
export class Box extends DurableObject<Env> {
  override async fetch(): Promise<Response> {
    if (this.ctx.getWebSockets().length >= MAX_WAITING) return refuse(429);
    const card = await this.ctx.storage.get<ArrayBuffer>("card");
    const { 0: theirs, 1: ours } = new WebSocketPair();
    this.ctx.acceptWebSocket(ours);
    if (card) ours.send(card);
    return new Response(null, { status: 101, webSocket: theirs });
  }

  /** False when it is for an invitation that was answered already. */
  async write(card: ArrayBuffer, invitation: boolean, keep: number): Promise<boolean> {
    if (invitation && await this.ctx.storage.get("card") !== undefined) return false;
    await this.ctx.storage.put("card", card);
    await this.ctx.storage.setAlarm(Date.now() + keep);
    for (const socket of this.ctx.getWebSockets()) {
      try {
        socket.send(card);
      } catch {
        // It hung up; the browser asks again.
      }
    }
    return true;
  }

  async empty(): Promise<void> {
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
  }

  override alarm(): Promise<void> { return this.empty(); }

  /** A browser has nothing to say here. */
  override webSocketMessage(socket: WebSocket): void { socket.close(1008); }
}

const refuse = (status: number): Response =>
  new Response(null, { status, headers: { "Cache-Control": "no-store", ...(status === 429 && { "Retry-After": "60" }) } });

/** A box's id is a hash of the token that may write it, so nothing has to be kept to check one. */
async function mayWrite(id: string, header: string | null): Promise<boolean> {
  const token = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(header ?? "")?.[1];
  if (!token) return false;
  const secret = Uint8Array.from(atob(token.replaceAll("-", "+").replaceAll("_", "/")), (c) => c.charCodeAt(0));
  const label = new TextEncoder().encode("contigua-box-v1");
  const both = new Uint8Array(label.length + secret.length);
  both.set(label);
  both.set(secret, label.length);
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", both)).subarray(0, 16);
  return btoa(String.fromCharCode(...hash)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "") === id;
}

async function boxes(request: Request, env: Env, id: string): Promise<Response> {
  const from = network(request.headers.get("CF-Connecting-IP") ?? "");
  if (request.method === "GET") {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return refuse(426);
    if (!(await env.WAITS.limit({ key: from })).success) return refuse(429);
    return env.BOXES.getByName(id).fetch(request);
  }
  const { method } = request;
  if (method !== "POST" && method !== "PUT" && method !== "DELETE") return refuse(405);
  if (!(await env.WRITES.limit({ key: from })).success) return refuse(429);
  if (!await mayWrite(id, request.headers.get("Authorization"))) return refuse(403);
  if (method === "DELETE") {
    await env.BOXES.getByName(id).empty();
    return refuse(204);
  }
  // Told beforehand, so that nothing longer is ever read.
  const length = Number(request.headers.get("Content-Length") ?? NaN);
  if (!(length > 0)) return refuse(400);
  if (length > MAX_CARD) return refuse(413);
  const card = await request.arrayBuffer();
  const keep = method === "POST" ? Number(env.INVITATION_MS ?? INVITATION_MS) : PAIRED_MS;
  return refuse(await env.BOXES.getByName(id).write(card, method === "POST", keep) ? 204 : 409);
}

export default {
  async fetch(request, env): Promise<Response> {
    const { pathname } = new URL(request.url);
    const id = /^\/v1\/boxes\/([A-Za-z0-9_-]{22})$/.exec(pathname)?.[1];
    if (id) return boxes(request, env, id);
    return pathname.startsWith("/v1/") ? refuse(404) : env.ASSETS.fetch(request);
  },
} satisfies ExportedHandler<Env>;
