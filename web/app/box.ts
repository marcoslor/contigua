/** Where the phone leaves its card (docs/MEET.md): the server's one word to a page, and the page's one word to it. */
import type { Bytes } from "../core/frames.ts";

const AGAIN_MS = [500, 2_000, 5_000, 15_000, 60_000];
/** This many times in a row without a connection is a server that cannot be reached. */
const GONE = 2;

/** Hands over the card there is and each later one, until it is stopped. `gone` when the server cannot be reached. */
export function watch(id: string, card: (sealed: Bytes) => void, gone: () => void = () => {}): () => void {
  let socket: WebSocket | null = null;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let failures = 0;
  let over = false;
  const connect = (): void => {
    socket = new WebSocket(`${location.origin.replace(/^http/, "ws")}/v1/boxes/${id}`);
    socket.binaryType = "arraybuffer";
    socket.onopen = () => { failures = 0; };
    socket.onmessage = ({ data }) => { if (data instanceof ArrayBuffer && !over) card(new Uint8Array(data)); };
    socket.onclose = () => {
      if (over) return;
      timer = setTimeout(connect, AGAIN_MS[Math.min(failures, AGAIN_MS.length - 1)]);
      if (++failures === GONE) gone();
    };
  };
  connect();
  return () => {
    over = true;
    clearTimeout(timer);
    socket?.close();
  };
}

/** This browser has forgotten the phone, so nobody will look there again. */
export const drop = ({ id, writer }: { id: string; writer: string }): Promise<unknown> =>
  fetch(`/v1/boxes/${id}`, { method: "DELETE", headers: { authorization: `Bearer ${writer}` }, credentials: "omit", keepalive: true }).catch(() => {});
