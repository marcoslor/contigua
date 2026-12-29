/** The page against the phone's real app on an emulator; tools/emulator/web.sh runs it. One phone, so each test goes on from the last. */
import assert from "node:assert/strict";
import { execFile, type ChildProcess } from "node:child_process";
import { createSocket, type RemoteInfo, type Socket } from "node:dgram";
import { writeFile } from "node:fs/promises";
import { networkInterfaces } from "node:os";
import { after, before, test } from "node:test";
import { promisify } from "node:util";
import { chromium, type Browser, type BrowserContext, type Page } from "playwright";
import { readQr, serve } from "./rig.ts";

const { ADB, SERIAL, WORK, HERE, PYTHON, CONTIGUA_WEB_PORT: PORT } = process.env as Record<string, string>;
const run = promisify(execFile);
const HOME = `http://localhost:${PORT}/home/`;
const T = { timeout: 180_000 };
/** The rest would only fail for the same reason. */
let broken = false;
const step = (name: string, run: () => Promise<void>): void => {
  void test(name, T, async (t) => {
    if (broken) return t.skip("after a failure");
    broken = true;
    await run();
    broken = false;
  });
};

const sh = async (command: string): Promise<string> => (await run(ADB!, ["-s", SERIAL!, "shell", command], { timeout: 40_000, maxBuffer: 1 << 26 })).stdout;
const rig = async (script: string, ...more: string[]): Promise<string> => (await run("bash", [`${HERE}/${script}`, ...more], { timeout: 170_000 })).stdout;
async function until<T>(what: string, look: () => Promise<T | false | null | undefined>, ms = 20_000): Promise<T> {
  for (const end = Date.now() + ms; ;) {
    const got = await look();
    if (got) return got;
    if (Date.now() > end) throw new Error(`never: ${what}`);
    await new Promise((r) => setTimeout(r, 250));
  }
}
const screen = async (): Promise<string> => sh("uiautomator dump /data/local/tmp/web.xml >/dev/null; cat /data/local/tmp/web.xml").catch(() => "");
const onPhone = (text: string): Promise<true> => until(`"${text}" on the phone`, async () => (await screen()).includes(text) || null, 30_000);
const log = (): Promise<string> => sh("logcat -d -s ContiguaApp ContiguaSvc");
const logged = (line: RegExp, ms?: number): Promise<true> => until(`${line} in the log`, async () => line.test(await log()) || null, ms);
const app = (command: string): Promise<string> => sh(`run-as app.contigua sh -c '${command}'`);
/** How many pieces of native code the app's process has mapped from its APK, which is where its libraries are loaded from. */
const libraries = async (): Promise<number> => (await app("cat /proc/$(pidof app.contigua)/maps")).split("\n").filter((l) => / r-xp .*base\.apk/.test(l)).length;
let atFirst = 0;
/** Whether the phone still holds the port the page called. */
const listens = async (): Promise<boolean> => (await sh("cat /proc/net/udp")).includes(`:${Number(called.split(" ")[1]).toString(16).toUpperCase().padStart(4, "0")} 00000000:0000`);
/** The browsers in the phone's own list of paired computers. */
const browsers = async (): Promise<{ webKey: string; temporary: boolean }[]> => {
  const list = /<string name="paired">(.*?)<\/string>/s.exec(await app("cat shared_prefs/contigua.xml"))?.[1] ?? "[]";
  return JSON.parse(list.replaceAll("&quot;", '"').replaceAll("&amp;", "&")).filter((c: { webKey?: string }) => c.webKey);
};

let browser: Browser;
let context: BrowserContext;
let server: ChildProcess | undefined;
let sockets: Socket[] = [];

/**
 * Nothing outside the emulator can call into it. So the page calls this Mac in the phone's place, a program in the guest
 * fetches the packets here and passes them on to where the phone listens (udpvia.c), and the answers go the same way back.
 */
const RELAY = 47891;
const mac = Object.values(networkInterfaces()).flat().find((a) => a!.family === "IPv4" && !a!.internal)!.address;
let front: Socket;
let frontPort = 0;
async function relay(): Promise<Socket[]> {
  front = createSocket("udp4");
  await new Promise<void>((done) => { front.bind(0, () => { done(); }); });
  frontPort = front.address().port;
  const back = createSocket("udp4").bind(RELAY, "127.0.0.1");
  let page: RemoteInfo | null = null;
  let guest: RemoteInfo | null = null;
  front.on("message", (m, from) => {
    page = from;
    if (guest) back.send(m, guest.port, guest.address);
  });
  back.on("message", (m, from) => {
    guest = from;
    if (page && m.length > 0) front.send(m, page.port, page.address);
  });
  return [front, back];
}
/** Where the page last called the phone. */
let called = "";
async function through(near: boolean, address: string, port: string): Promise<string> {
  called = `${address} ${port}`;
  // The phone finds the browser on its own network, or at an address that is on none.
  await sh(`pkill udpvia; nohup /data/local/tmp/udpvia 10.0.2.2 ${RELAY} ${near ? address : "127.0.0.1"} ${called} >/dev/null 2>&1 &`);
  return `${mac} ${frontPort}`;
}

async function person(near: boolean): Promise<BrowserContext> {
  const c = await browser.newContext({ viewport: { width: 1200, height: 800 } });
  await c.exposeFunction("through", (address: string, port: string) => through(near, address, port));
  await c.addInitScript(() => {
    const { setRemoteDescription: set, addIceCandidate: add } = RTCPeerConnection.prototype;
    const via = async (text: string): Promise<string> => {
      const [, address, port] = /candidate:\S+ 1 udp \d+ (\S+) (\d+) typ host/.exec(text)!;
      return text.replace(`${address} ${port}`, await (window as any).through(address, port));
    };
    RTCPeerConnection.prototype.setRemoteDescription = async function (d: any) { return set.call(this, { type: d.type, sdp: await via(d.sdp) }); } as any;
    RTCPeerConnection.prototype.addIceCandidate = async function (i: any) { return add.call(this, { ...i, candidate: await via(i.candidate) }); } as any;
  });
  return c;
}
async function open(c: BrowserContext): Promise<Page> {
  const page = await c.newPage();
  page.on("pageerror", (e) => { console.error("page:", e.message); });
  await page.goto(HOME);
  await page.locator(".rail, .middle .b").first().waitFor({ state: "attached" });
  const go = page.getByRole("button", { name: "Continue" });
  if (await go.isVisible()) await go.click();
  return page;
}
/** What the camera does with the QR. */
async function scan(page: Page): Promise<void> {
  const { hash } = new URL(await readQr(page));
  await sh(`am start -n app.contigua/.app.MainActivity -a android.intent.action.VIEW -d 'https://web.contigua.app/p${hash}'`);
}
const inTouch = (page: Page, ms = 30_000): Promise<void> => page.getByRole("heading", { name: "In touch" }).waitFor({ timeout: ms });
async function pair(page: Page, pin?: string): Promise<void> {
  await scan(page);
  await page.getByRole("heading", { name: "Same code on your phone?" }).waitFor({ timeout: 30_000 });
  const digits = (await page.locator(".digits").textContent())!.trim();
  const { stdout } = await run(PYTHON!, [`${HERE}/poc.py`, "--adb", ADB!, "--serial", SERIAL!, "wait-prompt", "--stale", "none", "--timeout", "60"], { timeout: 120_000 });
  assert.match(stdout, new RegExp(`shows code ${digits}\\b`), "WEB-8: the same six digits on both");
  if (pin !== undefined) {
    // PAIR-42: with a screen lock set, Allow counts only once the phone has checked who is there.
    const asked = async (): Promise<boolean> => /password="true"/.test(await screen());
    await until("the phone asks for its PIN", asked, 30_000);
    assert.equal(await page.getByRole("heading", { name: "Same code on your phone?" }).count(), 1, "nothing before the PIN");
    // The field may be there before it takes a key: as a person would, once more.
    await until("the phone took its PIN", async () => {
      await sh(`input text ${pin}; input keyevent KEYCODE_ENTER; sleep 3`);
      return !(await asked());
    }, 40_000);
  }
  await inTouch(page);
}
/** What the person sees: a cover that has faded still holds its last words. */
const reaching = (page: Page) => page.getByText(/^Reaching/).filter({ visible: true });
/** Two pictures of a pane that differ mean that it moves; a flat one means that nothing came. */
async function picture(page: Page): Promise<string> {
  await page.locator(".pane .cover.clear").waitFor({ state: "attached", timeout: 60_000 });
  return (await page.locator(".pane canvas").first().screenshot()).toString("base64");
}

before(async () => {
  ({ server } = await serve(() => {}, Number(PORT)));
  browser = await chromium.launch({ channel: "chrome", args: ["--disable-features=WebRtcHideLocalIpsWithMdns"] });
  sockets = await relay();
});
after(async () => {
  await browser?.close();
  server?.kill();
  for (const s of sockets) s.close();
});

step("WEB-10: with no browser paired the phone listens for none and loads no library", async () => {
  atFirst = await libraries();
  assert.doesNotMatch(await log(), /web: /);
});

step("WEB-7: a browser on another network is told to join this one, on both ends", async () => {
  const c = await person(false);
  const page = await open(c);
  await scan(page);
  await page.getByRole("heading", { name: "Join the same Wi-Fi" }).waitFor({ timeout: 30_000 });
  await onPhone("Join the same Wi-Fi");
  await sh("input keyevent KEYCODE_BACK");
  assert.equal((await browsers()).length, 0);
  await c.close();
});

step("WEB-2, WEB-6, WEB-8, WEB-9: the camera's link pairs with the same digits on both", async () => {
  context = await person(true);
  const page = await open(context);
  await pair(page);
  assert.match((await browsers()).map((b) => b.webKey).join(), /^[0-9a-f]{64}$/);
  assert.equal(await libraries(), atFirst + 1, "WEB-10: the library came with the first browser");
  assert.equal(await listens(), true);
});

step("WEB-19, WEB-22: an app of the phone's is on the screen, takes a click and keeps moving for a minute", async () => {
  const page = context.pages()[0]!;
  await page.getByRole("option", { name: "Clock", exact: true }).click();
  const first = await picture(page);
  await writeFile(`${WORK}/clock.png`, first, "base64");
  await page.getByRole("option", { name: "Clock", exact: true }).waitFor({ state: "attached" }).catch(() => {});
  const box = (await page.locator(".pane canvas").first().boundingBox())!;
  await page.mouse.click(box.x + box.width * 0.7, box.y + box.height - 30);
  await until("the click changed the picture", async () => (await picture(page)) !== first);
  for (let i = 0; i < 12; i++) {
    await page.waitForTimeout(5_000);
    assert.equal(await reaching(page).count(), 0, `${i * 5} s`);
  }
  assert.equal(await page.locator(".pane").count(), 1);
});

step("WEB-11: it comes back by itself while the phone is locked, and the phone stays locked", async () => {
  await context.pages()[0]!.close();
  await rig("lock.sh");
  await logged(/web \d+: handed_over -> closed/);
  const page = await open(context);
  await inTouch(page);
  await page.getByRole("option", { name: "Clock", exact: true }).click();
  await writeFile(`${WORK}/locked.png`, await picture(page), "base64");
  assert.match(await sh("dumpsys window"), /(isKeyguardShowing|mKeyguardShowing)=true/);
});

step("WEB-17: a link that drops comes back to the same app", async () => {
  const page = context.pages()[0]!;
  await sh("svc wifi disable");
  await until("the page noticed", async () => (await reaching(page).count()) === 1);
  await sh("svc wifi enable");
  await until("back", async () => (await reaching(page).count()) === 0, 60_000);
  await until("a picture again", async () => (await page.locator(".pane .cover.clear").count()) === 1, 60_000);
});

step("WEB-13: the page forgets the phone, and the phone forgets the browser and listens no more", async () => {
  const page = context.pages()[0]!;
  await page.getByRole("button", { name: "Home", exact: true }).click();
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByRole("button", { name: "Forget" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Forget" }).click();
  await until("no browser on the phone", async () => (await browsers()).length === 0);
  await logged(/web: door open -> closed\n(?![^]*web: door)/);
  assert.equal(await listens(), false);
  await context.close();
});

step("WEB-14, WEB-8: with a PIN on the phone Allow asks for it; one that is to be forgotten is, once its session is over", async () => {
  await rig("unlock.sh");
  const c = await person(true);
  const page = await open(c);
  await readQr(page);
  await page.getByRole("checkbox").check();
  await page.waitForTimeout(1_000);
  await pair(page, "1234");
  assert.deepEqual((await browsers()).map((b) => b.temporary), [true]);
  await c.close();
  await until("forgotten after its grace", async () => (await browsers()).length === 0, 60_000);
});

step("the log names no address, key or browser", async () => {
  const mine = (await log()).split("\n").filter((l) => /\bweb\b/.test(l)).join("\n");
  assert.ok(mine.length > 0);
  assert.doesNotMatch(mine, /\d+\.\d+\.\d+\.\d+|[0-9a-f]{16}|Chrome|contigua\.app/);
});
