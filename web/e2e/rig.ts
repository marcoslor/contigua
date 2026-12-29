/** Starts the server with the built page, a phone, and a browser to test. */
import { build } from "esbuild";
import { spawn, type ChildProcess } from "node:child_process";
import { once } from "node:events";
import { mkdtemp } from "node:fs/promises";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium, firefox, webkit, type Browser, type BrowserContext, type Page } from "playwright";

/** Chrome itself: the free build cannot decode H.264. */
export const BROWSER = process.env["BROWSER"] ?? "chrome";
const here = (p: string): string => new URL(p, import.meta.url).pathname;

export interface Rig { readonly url: string; readonly context: BrowserContext; readonly phone: Page; page(path?: string): Promise<Page>; close(): Promise<void> }

async function freePort(): Promise<number> {
  const s = createServer().listen(0, "127.0.0.1");
  await once(s, "listening");
  const { port } = s.address() as { port: number };
  s.close();
  return port;
}

let shared: Promise<{ binary: string; browser: Browser; phones: Browser; script: string }> | null = null;

async function setUp() {
  const temp = await mkdtemp(join(tmpdir(), "contigua-web-"));
  const binary = join(temp, "meet");
  const go = spawn("go", ["build", "-o", binary, "."], { cwd: here("../../meet"), stdio: "inherit" });
  if ((await once(go, "exit"))[0] !== 0) throw new Error("meet does not build");
  const { outputFiles } = await build({ entryPoints: [here("phone.ts")], bundle: true, write: false, format: "iife", target: "es2024" });
  // A phone's addresses are not hidden behind mDNS names; the page's are.
  const phones = await chromium.launch({ channel: "chrome", args: ["--disable-features=WebRtcHideLocalIpsWithMdns"] });
  const browser = BROWSER === "chrome" ? await chromium.launch({ channel: "chrome", args: ["--autoplay-policy=user-gesture-required"] }) : await { firefox, webkit }[BROWSER as "firefox" | "webkit"].launch();
  return { binary, browser, phones, script: outputFiles[0]!.text };
}

const servers = new Set<ChildProcess>();

/** A server for each test: its limits on one address are not shared. */
async function serve(binary: string): Promise<{ url: string; server: ChildProcess }> {
  const port = await freePort();
  const server = spawn(binary, ["--listen", `127.0.0.1:${port}`, "--site", here("../dist")], { stdio: "ignore" });
  servers.add(server);
  const url = `http://localhost:${port}`;
  for (let i = 0; ; i++) {
    if (await fetch(`${url}/home/`).then((r) => r.ok, () => false)) break;
    if (i > 100) throw new Error("the server does not answer; was the page built?");
    await new Promise((r) => setTimeout(r, 50));
  }
  return { url, server };
}

export async function rig(): Promise<Rig> {
  const { binary, browser, phones, script } = await (shared ??= setUp());
  const { url, server } = await serve(binary);
  const context = await browser.newContext({ viewport: { width: 1100, height: 760 } });
  const there = await phones.newContext();
  const phone = await there.newPage();
  phone.on("pageerror", (e) => { console.error("phone:", e.message); });
  phone.on("console", (m) => { if (m.type() === "error") console.error("phone:", m.text()); });
  await phone.goto(`${url}/icon.svg`);
  await phone.evaluate(script);
  await phone.evaluate((server) => globalThis.phone.start(server), url);
  return {
    url, context, phone,
    page: async (path = "/home/") => {
      const page = await context.newPage();
      page.on("pageerror", (e) => { console.error("page:", e.message); });
      page.on("console", (m) => { if (m.type() === "error") console.error("console:", m.text()); });
      await page.goto(url + path);
      // Chrome has a question about the local network, so the page prepares the person for it (WEB-16).
      await page.locator(".rail, .middle .b").first().waitFor({ state: "attached" });
      const go = page.getByRole("button", { name: "Continue" });
      if (await go.isVisible()) await go.click();
      return page;
    },
    close: async () => { await context.close(); await there.close(); server.kill(); },
  };
}

export async function tearDown(): Promise<void> {
  if (!shared) return;
  const { browser, phones } = await shared;
  for (const s of servers) s.kill(); // a test that failed did not get to it
  // Firefox now and then never says that it closed.
  await Promise.race([Promise.all([browser.close(), phones.close()]), new Promise((r) => setTimeout(r, 5_000).unref())]);
}

/** Reads the QR on the page back into its address, as a camera would. */
export async function readQr(page: Page): Promise<string> {
  const d = await page.locator(".qr path").getAttribute("d", { timeout: 15_000 });
  const cells = [...d!.matchAll(/M(\d+) (\d+)h1/g)].map(([, x, y]) => [Number(x), Number(y)] as const);
  const size = Math.max(...cells.map(([x]) => x)) + 1;
  const dark = Array.from({ length: size }, () => Array<boolean>(size).fill(false));
  for (const [x, y] of cells) dark[y]![x] = true;
  return decode(dark);
}

function decode(dark: boolean[][]): string {
  const size = dark.length;
  const version = (size - 17) / 4;
  const aligns = [[], [6, 18], [6, 22], [6, 26], [6, 30], [6, 34], [6, 22, 38], [6, 24, 42]][version - 1]!;
  const fixed = (x: number, y: number): boolean =>
    (x < 9 && y < 9) || (x >= size - 8 && y < 9) || (x < 9 && y >= size - 8) || x === 6 || y === 6 ||
    (version >= 7 && ((x >= size - 11 && y < 6) || (y >= size - 11 && x < 6))) ||
    aligns.some((cy) => aligns.some((cx) => !((cx < 9 && cy < 9) || (cx > size - 9 && cy < 9) || (cx < 9 && cy > size - 9)) && Math.abs(x - cx) <= 2 && Math.abs(y - cy) <= 2));
  let format = 0;
  for (let i = 14; i >= 0; i--) format = format * 2 + Number(dark[i < 6 ? i : i < 8 ? i + 1 : size - 15 + i]![8]);
  const mask = ((format ^ 0x5412) >> 10) & 7;
  const flips = [
    (x: number, y: number) => (x + y) % 2, (_x: number, y: number) => y % 2, (x: number) => x % 3, (x: number, y: number) => (x + y) % 3,
    (x: number, y: number) => (Math.floor(y / 2) + Math.floor(x / 3)) % 2, (x: number, y: number) => ((x * y) % 2) + ((x * y) % 3),
    (x: number, y: number) => (((x * y) % 2) + ((x * y) % 3)) % 2, (x: number, y: number) => (((x + y) % 2) + ((x * y) % 3)) % 2,
  ][mask]!;
  const bits: number[] = [];
  for (let right = size - 1, up = true; right > 0; right -= 2, up = !up) {
    if (right === 6) right = 5;
    for (let i = 0; i < size; i++) {
      const y = up ? size - 1 - i : i;
      for (const x of [right, right - 1]) if (!fixed(x, y)) bits.push(Number(dark[y]![x]) ^ (flips(x, y) === 0 ? 1 : 0));
    }
  }
  const words = Array.from({ length: Math.floor(bits.length / 8) }, (_, i) => bits.slice(i * 8, i * 8 + 8).reduce((n, b) => n * 2 + b, 0));
  const [blocks, length] = [[1, 16], [1, 28], [1, 44], [2, 32], [2, 43], [4, 27], [4, 31]][version - 1]! as [number, number];
  const data = Array.from({ length: blocks }, (_, b) => Array.from({ length }, (_, i) => words[i * blocks + b]!)).flat();
  const count = ((data[0]! & 15) << 4) | (data[1]! >> 4);
  return new TextDecoder().decode(Uint8Array.from({ length: count }, (_, i) => ((data[i + 1]! & 15) << 4) | (data[i + 2]! >> 4)));
}

/** `phone` inside the phone's page. */
declare global { var phone: any }
