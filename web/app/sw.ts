/** Keeps the page's own files for a start without the internet, and answers for each installed app (WEB-26). */
import { store } from "./store.ts";

interface Wait extends Event { waitUntil(p: Promise<unknown>): void }
interface Fetching extends Wait { readonly request: Request; respondWith(r: Promise<Response>): void }
declare const self: {
  skipWaiting(): Promise<void>;
  readonly clients: { claim(): Promise<void> };
  addEventListener(type: "install" | "activate", run: (e: Wait) => void): void;
  addEventListener(type: "fetch", run: (e: Fetching) => void): void;
};
declare const FILES: readonly string[]; // set by the build
const CACHE = "contigua";

self.addEventListener("install", (e) => e.waitUntil(caches.open(CACHE).then((c) => c.addAll(FILES)).then(() => self.skipWaiting())));
self.addEventListener("activate", (e) => e.waitUntil(self.clients.claim()));

self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin || url.pathname.startsWith("/v1/")) return;
  const app = /^\/a\/([A-Za-z0-9_-]{8,32})\/(manifest\.webmanifest|icon\.png)$/.exec(url.pathname);
  if (app) return e.respondWith(app[2] === "icon.png" ? icon(app[1]!) : manifest(app[1]!));
  const page = /^\/(home|a\/[A-Za-z0-9_-]{8,32})\/$/.test(url.pathname) ? "/home/" : url.pathname;
  if (FILES.includes(page)) e.respondWith(fresh(e.request, page));
});

/** The newest from the server; what was kept when there is none. */
async function fresh(request: Request, page: string): Promise<Response> {
  try {
    // An installed app's address is its own business: the server is asked for the page alone.
    const r = await fetch(page === "/home/" ? page : request, { cache: "no-cache" });
    if (r.ok) await (await caches.open(CACHE)).put(page, r.clone());
    return r;
  } catch (e) {
    const kept = await caches.match(page);
    if (kept) return kept;
    throw e;
  }
}

async function manifest(id: string): Promise<Response> {
  const app = await store.installed(id);
  if (!app) return new Response(null, { status: 404 });
  const scope = `/a/${id}/`;
  return new Response(JSON.stringify({
    id: scope, name: app.label, short_name: app.label, start_url: scope, scope, display: "standalone", launch_handler: { client_mode: "focus-existing" },
    background_color: "#BFE4FF", theme_color: "#2A2BEB", icons: [192, 512].map((n) => ({ src: `${scope}icon.png`, type: "image/png", sizes: `${n}x${n}` })),
  }), { headers: { "content-type": "application/manifest+json" } });
}

/** The phone's picture of the app, on the size a launcher wants. */
async function icon(id: string): Promise<Response> {
  const app = await store.installed(id);
  if (!app) return new Response(null, { status: 404 });
  const canvas = new OffscreenCanvas(512, 512);
  const context = canvas.getContext("2d")!;
  context.fillStyle = "#2A2BEB";
  if (app.icon) {
    const [, base64] = app.icon.split(",");
    const picture = await createImageBitmap(new Blob([Uint8Array.from(atob(base64!), (c) => c.charCodeAt(0))], { type: "image/png" }));
    context.imageSmoothingQuality = "high";
    context.drawImage(picture, 0, 0, 512, 512);
  } else context.fillRect(0, 0, 512, 512);
  return new Response(await canvas.convertToBlob({ type: "image/png" }), { headers: { "content-type": "image/png" } });
}
