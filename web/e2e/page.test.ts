// The page in a real browser, against the real server and a phone made of the same core (e2e/phone.ts).
//   npm run build && BROWSER=chrome|firefox|webkit npm run e2e
import assert from "node:assert/strict";
import { after, test } from "node:test";
import type { Page } from "playwright";
import { digitShape, shape } from "../app/shapes.ts";
import { BROWSER, readQr, rig, tearDown, type Rig } from "./rig.ts";

after(tearDown);

const T = { timeout: 60_000 };
const until = async <T>(what: string, look: () => Promise<T | false | null | undefined>, ms = 10_000): Promise<T> => {
  for (const end = Date.now() + ms; ;) {
    const got = await look();
    if (got) return got;
    if (Date.now() > end) throw new Error(`never: ${what}`);
    await new Promise((r) => setTimeout(r, 50));
  }
};
const said = (r: Rig, t: string): Promise<any[]> => r.phone.evaluate((name) => phone.messages.filter((m: any) => m.t === name), t);
const inTouch = (page: Page): Promise<void> => page.getByRole("heading", { name: "In touch" }).waitFor({ timeout: 15_000 })
  .catch(async (e) => { throw new Error(`not in touch, the page says: ${(await page.locator("body").innerText()).slice(0, 200)}`, { cause: e }); });

async function pair(r: Rig, page: Page): Promise<void> {
  const url = await readQr(page);
  await r.phone.evaluate((u) => phone.scan(u), url);
  await inTouch(page);
}
const open = async (page: Page, name: string): Promise<void> => page.getByRole("option", { name, exact: true }).click();
const pane = (page: Page, name: string) => page.locator(".pane").filter({ has: page.locator(".name", { hasText: name }) });

/**
 * The colour in the middle of a pane, once its cover is gone. Chrome's is read off the screen. Taking a screenshot in the
 * others can freeze the page for ten seconds while its canvas is being drawn by a worker, so there the worker is asked.
 */
async function colour(page: Page, name: string): Promise<number[]> {
  await pane(page, name).locator(".cover.clear").waitFor({ state: "attached", timeout: 15_000 });
  if (BROWSER !== "chrome") {
    const worker = `pane ${await pane(page, name).getAttribute("data-app")}`;
    const drawn = await Promise.all(page.workers().map((w) => w.evaluate(async (worker) => {
      if (self.name !== worker) return null;
      return new Promise<number[] | null>((done) => {
        const { prototype } = OffscreenCanvasRenderingContext2D;
        const draw = prototype.drawImage;
        const late = setTimeout(() => { prototype.drawImage = draw; done([]); }, 1_000);
        prototype.drawImage = function (this: OffscreenCanvasRenderingContext2D, ...a: any[]) {
          (draw as (...a: any[]) => void).apply(this, a);
          clearTimeout(late);
          prototype.drawImage = draw;
          done([...this.getImageData(this.canvas.width >> 1, this.canvas.height >> 1, 1, 1).data.slice(0, 3)]);
        };
      });
    }, worker).catch(() => null)));
    return drawn.find((c) => c !== null) ?? [];
  }
  const box = (await pane(page, name).locator("canvas").boundingBox())!;
  const shot = await page.screenshot({ clip: { x: box.x + box.width / 2, y: box.y + box.height / 2, width: 2, height: 2 } });
  return page.evaluate(async (b64) => {
    const i = await createImageBitmap(new Blob([Uint8Array.from(atob(b64), (c) => c.charCodeAt(0))]));
    const c = new OffscreenCanvas(1, 1).getContext("2d")!;
    c.drawImage(i, 0, 0);
    return [...c.getImageData(0, 0, 1, 1).data.slice(0, 3)];
  }, shot.toString("base64"));
}
/** The app's own picture is there and its cover has faded. */
async function shows(page: Page, name: string, want: number[]): Promise<void> {
  let got: number[] = [];
  await until("drawn", async () => {
    got = await colour(page, name);
    return got.length === 3 && got.every((n, i) => Math.abs(n - want[i]!) < 40);
  }).catch(() => { throw new Error(`${name} shows ${got}, not ${want}`); });
}

test("WEB-1, WEB-8: scan, the same six digits on both, then home", T, async () => {
  const r = await rig();
  const page = await r.page();
  const url = await readQr(page);
  assert.match(url, /^http:\/\/localhost:\d+\/p#k=[\w-]{22}$/);
  await r.phone.evaluate(() => { phone.answer = new Promise((ok) => { (globalThis as any).allow = () => ok("allow"); }); });
  await r.phone.evaluate((u) => phone.scan(u), url);
  await page.getByRole("heading", { name: "Same code on your phone?" }).waitFor({ timeout: 15_000 });
  const shown = (await page.locator(".digits").textContent())!.trim();
  assert.match(shown, /^\d{6}$/);
  assert.equal(shown, await r.phone.evaluate(() => phone.digits));
  // A digit's shape follows its value, not its place (PAIR-4).
  const [worn, own] = await page.locator(".digits").evaluate((row, shapes) => {
    const probe = row.appendChild(document.createElement("i"));
    const own = shapes.map((s) => { probe.style.clipPath = s; return probe.style.clipPath; });
    probe.remove();
    return [[...row.querySelectorAll("span")].map((e) => e.style.clipPath), own];
  }, [...shown].map((d) => shape(digitShape(d))));
  assert.deepEqual(worn, own);
  // Each digit's tile and shape move, a step after the one before (PAIR-4).
  assert.deepEqual(await page.locator(".digits").evaluate((row) => row.getAnimations({ subtree: true })
    .map((a) => a.effect!.getTiming()).filter((t) => t.iterations === Infinity).map((t) => t.delay).sort((a, b) => a! - b!)),
  [0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5].map((i) => 900 + i * 120));
  await r.phone.evaluate(() => (globalThis as any).allow());
  await inTouch(page);
  await page.getByText("82 %").waitFor();
  const hello = await r.phone.evaluate(() => phone.hello);
  assert.deepEqual([hello.client, hello.videoChunks, hello.pair, hello.codecs.includes("avc")], ["web", true, true, true]);
  assert.match(hello.name, / on /);
  await r.close();
});

test("PAIR-4: the digits stand still for someone who asked for less motion", T, async () => {
  const r = await rig();
  const page = await r.page();
  await page.emulateMedia({ reducedMotion: "reduce" });
  await r.phone.evaluate(() => { phone.answer = new Promise(() => {}); });
  await r.phone.evaluate((u) => phone.scan(u), await readQr(page));
  await page.locator(".digits").waitFor({ timeout: 15_000 });
  assert.equal(await page.locator(".digits").evaluate((row) => row.getAnimations({ subtree: true }).length), 0);
  await r.close();
});

test("WEB-12: a refusal is a sentence and one button, never a code", T, async () => {
  const r = await rig();
  const page = await r.page();
  await r.phone.evaluate(() => { phone.answer = Promise.resolve("deny"); });
  await r.phone.evaluate((u) => phone.scan(u), await readQr(page));
  await page.getByRole("heading", { name: "Pairing was denied on the phone." }).waitFor({ timeout: 15_000 });
  assert.equal(await page.getByRole("button").count(), 1);
  await page.getByRole("button", { name: "Try Again" }).click();
  await r.phone.evaluate(() => { phone.answer = Promise.resolve("allow"); });
  await pair(r, page);
  await r.close();
});

test("WEB-11: it comes back by itself, and says when the phone is away", T, async () => {
  const r = await rig();
  let page = await r.page();
  await pair(r, page);
  await page.close();
  page = await r.page();
  await inTouch(page);
  assert.equal((await r.phone.evaluate(() => phone.hello)).pair, undefined);
  await page.close();
  await r.phone.evaluate(() => { phone.here = false; });
  page = await r.page();
  await page.getByRole("heading", { name: "Reaching…" }).waitFor();
  await page.getByRole("heading", { name: "Out of reach" }).waitFor({ timeout: 30_000 });
  await r.phone.evaluate(() => { phone.here = true; });
  await page.getByRole("button", { name: "Try Again" }).click();
  await inTouch(page);
  await r.close();
});

test("WEB-11: it needs no server to find the phone where it was", T, async () => {
  const r = await rig({ alone: true });
  const page = await r.page();
  await pair(r, page);
  await page.evaluate(() => navigator.serviceWorker.ready.then(() => {}));
  await page.close();
  await r.stop();
  await inTouch(await r.page());
  await r.close();
});

test("WEB-11: a phone that moved is found by its new card, before the page opens and while it waits", T, async () => {
  const r = await rig();
  let page = await r.page();
  await pair(r, page);
  await page.close();
  await r.phone.evaluate(() => phone.move("192.168.1.21"));
  page = await r.page();
  await inTouch(page);
  // The new address was kept: the next time it is called at once, whatever the box says.
  const calls = (): Promise<number> => r.phone.evaluate(() => phone.connections.length);
  assert.equal(await calls(), 2);
  await r.phone.evaluate(async () => { await phone.move("192.168.1.22", false); phone.cut(); });
  await page.getByRole("heading", { name: "Out of reach" }).waitFor({ timeout: 30_000 });
  await r.phone.evaluate(() => phone.tell());
  await inTouch(page);
  await r.close();
});

test("WEB-7: a scan with no call says to join the same Wi-Fi", T, async () => {
  const r = await rig();
  const page = await r.page();
  await r.phone.evaluate(() => { phone.here = false; });
  await r.phone.evaluate((u) => phone.scan(u), await readQr(page));
  await page.getByText("Join the same Wi-Fi").first().waitFor({ timeout: 40_000 });
  assert.equal(await page.getByRole("button").count(), 1);
  await r.close();
});

test("WEB-22, WEB-20: apps are panes with a moving picture; one that is covered is paused", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await shows(page, "Chat", [0, 160, 0]);
  await page.getByRole("button", { name: "Home", exact: true }).click();
  await until("Chat paused", async () => (await said(r, "window.pause")).length === 1);
  await open(page, "Maps");
  await shows(page, "Maps", [192, 0, 0]);
  assert.equal(await page.locator(".pane:visible").count(), 1);
  await pane(page, "Maps").getByRole("button", { name: "Side by Side" }).click();
  await until("Chat goes on", async () => (await said(r, "window.resume")).length === 1);
  assert.equal(await page.locator(".pane:visible").count(), 2);
  // Each is laid out for its half.
  const size = await until("a new size", async () => (await said(r, "window.resize")).at(-1));
  assert.ok(size.w < 560, `${size.w}`);
  await shows(page, "Chat", [0, 160, 0]);
  await shows(page, "Maps", [192, 0, 0]);
  await page.getByRole("button", { name: "Close Maps" }).click();
  await until("closed on the phone", async () => (await said(r, "window.close")).length === 1);
  await until("one pane", async () => (await page.locator(".pane").count()) === 1);
  await r.close();
});

test("WEB-28, WEB-29: keys, clicks and text reach the app; Ctrl+Alt+Home leaves it", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await colour(page, "Chat");
  const box = (await pane(page, "Chat").locator("canvas").boundingBox())!;
  await page.mouse.click(box.x + box.width / 4, box.y + box.height / 2);
  const touches = await until("a touch", async () => {
    const t = await r.phone.evaluate(() => phone.input.filter((i: any) => i.type === 0x10));
    return t.length >= 2 && t;
  });
  const v = new DataView(Uint8Array.from(touches[0].payload).buffer);
  assert.ok(Math.abs(v.getFloat32(2) - 0.25) < 0.01 && Math.abs(v.getFloat32(6) - 0.5) < 0.01);
  await page.keyboard.type("héllo");
  await page.keyboard.press("Enter");
  await page.keyboard.press("Escape");
  await until("Back", async () => (await said(r, "nav")).some((m) => m.action === "back"));
  assert.equal((await said(r, "text")).map((m) => m.text).join(""), "héllo");
  const keys = await r.phone.evaluate(() => phone.input.filter((i: any) => i.type === 0x12).map((i: any) => i.payload[4]));
  assert.deepEqual(keys, [66, 66]);
  await page.keyboard.press("Control+Alt+Home");
  assert.equal(await page.evaluate(() => document.activeElement?.getAttribute("aria-label")), "Home");
  await r.close();
});

test("WEB-17: a dropped link and a closed window both lose nothing", T, async () => {
  const r = await rig();
  const first = await r.page();
  await pair(r, first);
  const second = await r.page();
  await inTouch(second);
  await open(second, "Notes");
  await shows(second, "Notes", [192, 192, 0]);
  const session = await r.phone.evaluate(() => phone.session.id);

  await r.phone.evaluate(() => phone.cut());
  await until("joined", async () => (await r.phone.evaluate(() => phone.hello))?.join === session, 20_000);
  await pane(second, "Notes").locator(".cover.clear").waitFor({ state: "attached", timeout: 20_000 });

  await second.locator(".typing").focus();
  const type = (async () => { for (const c of "abcdefghijklmnopqrst") { await second.keyboard.type(c); await second.waitForTimeout(40); } })();
  await first.close(); // whichever window carried it, one of the two closes here
  await type;
  await until("every letter once", async () => (await said(r, "text")).map((m) => m.text).join("") === "abcdefghijklmnopqrst", 20_000);
  assert.equal(await r.phone.evaluate(() => phone.session.id), session);
  await r.close();
});

test("WEB-23: an app pops out and comes back without starting again", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Music");
  await colour(page, "Music");
  const [popup] = await Promise.all([page.waitForEvent("popup"), pane(page, "Music").getByRole("button", { name: "Pop Out" }).click()]);
  await shows(popup, "Music", [0, 0, 192]);
  assert.equal(await page.locator(".pane").count(), 0);
  await Promise.all([popup.waitForEvent("close"), popup.getByRole("button", { name: "Put Back" }).click()]);
  await shows(page, "Music", [0, 0, 192]);
  assert.equal((await said(r, "window.open")).length, 1);
  assert.equal((await said(r, "window.close")).length, 0);
  await r.close();
});

test("WEB-24: no room, and an app that moved to another computer", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await r.phone.evaluate(() => { phone.room = 0; });
  await open(page, "Chat");
  await page.getByRole("heading", { name: "No room for Chat yet" }).waitFor();
  await r.phone.evaluate(() => { phone.room = 4; });
  await page.getByRole("button", { name: "Try Again" }).click();
  await colour(page, "Chat");
  await r.phone.evaluate(() => phone.say({ t: "window.closed", stream: 2, reason: "moved_to_computer", name: "Studio Mac" }));
  await page.getByRole("heading", { name: "Moved to Studio Mac" }).waitFor();
  await page.getByRole("button", { name: "Bring It Here" }).click();
  await colour(page, "Chat");
  assert.deepEqual((await said(r, "window.open")).map((m) => m.take), [true, true, true]);
  await r.close();
});

test("WEB-25: Phone Mirror has its own shape and keys, and never wakes the phone", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await page.getByRole("button", { name: "Phone Mirror" }).click();
  await shows(page, "Phone Mirror", [128, 0, 128]);
  const [asked] = await said(r, "window.open");
  assert.equal(asked.mode, "phone");
  assert.ok(Math.abs(asked.w / asked.h - 1080 / 2340) < 0.02);
  await pane(page, "Phone Mirror").getByRole("button", { name: "Recents" }).click();
  await until("Recents", async () => (await said(r, "nav")).some((m) => m.action === "recents"));
  await r.phone.evaluate(() => phone.say({ t: "state", locked: true, battery: 82, charging: false, screen: "off" }));
  await page.getByRole("heading", { name: "Screen off" }).waitFor();
  assert.equal((await said(r, "phone.wake")).length, 0);
  await r.close();
});

test("WEB-21, WEB-34: typing searches the apps, and an address opens on the phone", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await page.keyboard.type("m");
  await until("two apps", async () => (await page.getByRole("option").count()) === 2);
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("Enter");
  await colour(page, "Music");
  await page.getByRole("button", { name: "Home", exact: true }).click();
  await page.keyboard.type("https://example.com/a");
  await page.keyboard.press("Enter");
  await shows(page, "example.com", [0, 128, 128]);
  assert.equal((await said(r, "link.open"))[0].url, "https://example.com/a");
  await r.close();
});

test("WEB-32: the clipboard list is off at first, fills while it is on, and goes with the switch", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  assert.equal((await said(r, "clip.enable")).at(-1).on, false);
  assert.equal(await page.getByRole("button", { name: "Clipboard", exact: true }).count(), 0);
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByRole("switch", { name: /Clipboard/ }).click();
  await until("told", async () => (await said(r, "clip.enable")).at(-1).on === true);
  for (const text of ["one", "two", "one"]) await r.phone.evaluate((t) => phone.say({ t: "clip.set", text: t }), text);
  await page.getByRole("button", { name: "Clipboard", exact: true }).click();
  await until("two copies", async () => (await page.locator(".clip .text").allTextContents()).join() === "one,two");
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByRole("switch", { name: /Clipboard/ }).click();
  await page.getByRole("switch", { name: /Clipboard/ }).click();
  await page.getByRole("button", { name: "Clipboard", exact: true }).click();
  assert.equal(await page.locator(".clip").count(), 0);
  await r.close();
});

test("WEB-31: a paste goes to the app with no permission, and only then", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await colour(page, "Chat");
  await page.evaluate(() => {
    const data = new DataTransfer();
    data.setData("text/plain", "pasted");
    const paste = new ClipboardEvent("paste", { bubbles: true, cancelable: true });
    Object.defineProperty(paste, "clipboardData", { value: data }); // Firefox does not take it from the constructor
    document.querySelector(".typing")!.dispatchEvent(paste);
  });
  await until("the text", async () => (await said(r, "text")).at(-1)?.text === "pasted");
  assert.equal((await said(r, "clip.set")).length, 0);
  await r.close();
});

test("WEB-33: a dropped file arrives whole, and a refused one says why", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await colour(page, "Chat");
  const drop = (size: number, name: string) => page.evaluate(([n, called]) => {
    const data = new DataTransfer();
    data.items.add(new File([new Uint8Array(n as number).fill(7)], called as string, { type: "application/pdf" }));
    document.querySelector(".screen")!.dispatchEvent(new DragEvent("drop", { dataTransfer: data, bubbles: true, cancelable: true }));
  }, [size, name]);
  await drop(1_000_000, "Año nuevo.pdf");
  await page.getByText("Sent to your phone").waitFor({ timeout: 20_000 });
  const [start] = await said(r, "drop.start");
  assert.deepEqual([start.name, start.size, start.target], ["Ano nuevo.pdf", 1_000_000, "chat"]);
  await drop(0, "nothing.pdf");
  await page.getByText("nothing.pdf is empty.").waitFor();
  await r.close();
});

test("WEB-30: sound starts with the click that opens an app, and its switch tells the truth", { ...T, skip: BROWSER !== "chrome" && "played by hand elsewhere" }, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  assert.equal((await said(r, "audio.start")).length, 0);
  await open(page, "Music");
  await until("sound asked for", async () => (await said(r, "audio.start")).length === 1);
  await r.phone.evaluate(() => phone.sing());
  await page.getByRole("button", { name: "Settings" }).click();
  assert.equal(await page.getByRole("switch", { name: "Sound" }).isChecked(), true);
  await page.getByRole("switch", { name: "Sound" }).click();
  await until("stopped", async () => (await said(r, "audio.stop")).length === 1);
  await r.close();
});

test("WEB-13: forgetting tells the phone and starts again", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByRole("button", { name: "Forget" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Forget" }).click();
  await until("told", async () => (await said(r, "web.forget")).length === 1);
  await readQr(page);
  assert.equal(await page.evaluate(() => new Promise((ok) => {
    const o = indexedDB.open("contigua");
    o.onsuccess = () => { o.result.transaction("phones").objectStore("phones").count().onsuccess = (e) => ok((e.target as IDBRequest).result); };
  })), 0);
  // The other way round: the phone forgets.
  await pair(r, page);
  await r.phone.evaluate(() => { phone.say({ t: "error", code: "forgotten" }); phone.known = []; });
  await page.getByRole("heading", { name: "no longer trusts this computer" }).waitFor();
  await r.close();
});

test("WEB-14: Forget when I close this keeps nothing", T, async () => {
  const r = await rig();
  const page = await r.page();
  await readQr(page);
  await page.getByRole("checkbox").check();
  await until("a new code", async () => page.getByRole("checkbox").isChecked());
  await page.waitForTimeout(500);
  await pair(r, page);
  assert.equal((await r.phone.evaluate(() => phone.hello)).temporary, true);
  await page.close();
  await readQr(await r.page());
  await r.close();
});

test("WEB-16: it says that the browser will ask about the network, only when it will, and where to change a no", T, async () => {
  const r = await rig();
  const answer = (state: string | null) => r.context.addInitScript((state) => {
    navigator.permissions.query = async (d: any) => {
      if (!/^local-network/.test(d.name) || state === null) throw new TypeError();
      return Object.assign(new EventTarget(), { state }) as PermissionStatus;
    };
  }, state);
  const look = async (): Promise<Page> => { const p = await r.context.newPage(); await p.goto(`${r.url}/home/`); return p; };
  await answer(null);
  await (await look()).locator(".qr path").waitFor({ timeout: 15_000 });
  await answer("denied");
  await (await look()).getByText("Allow “Local network”").waitFor();
  await answer("prompt");
  const page = await look();
  await page.getByRole("heading", { name: "Your browser will ask to reach your phone" }).waitFor();
  assert.equal(await page.locator(".qr").count(), 0);
  await page.getByRole("button", { name: "Continue" }).click();
  await page.locator(".qr path").waitFor({ timeout: 15_000 });
  await r.close();
});

test("WEB-11, WEB-21: a reload in touch draws the home once, whole, and nothing before it", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await page.addInitScript(() => {
    const seen: string[] = (globalThis as any).seen = [];
    const watch = (): unknown => {
      if (!document.body) return requestAnimationFrame(watch);
      const main = (): Element | null => document.querySelector("main > *");
      let last: Element | null = null;
      // Only what a frame shows counts.
      const frame = (): void => {
        const ground = `ground ${document.body.dataset["state"] ?? document.documentElement.dataset["state"]}`;
        if (seen.findLast((s) => s.startsWith("ground")) !== ground) seen.push(ground);
        if (main() !== last) {
          last = main();
          seen.push(`${document.querySelector("h1")?.textContent}, ${document.querySelectorAll(".app").length} apps, ${document.querySelector("header b")?.textContent}`);
        }
        requestAnimationFrame(frame);
      };
      frame();
    };
    watch();
    addEventListener("animationstart", (e) => { if (e.animationName === "in" && e.target === document.querySelector("main > *")) (globalThis as any).comes++; });
    (globalThis as any).comes = 0;
  });
  await page.reload();
  await inTouch(page);
  await page.waitForTimeout(1_000);
  assert.deepEqual(await page.evaluate(() => (globalThis as any).seen), ["ground on", "In touch, 4 apps, 82 %"]);
  assert.equal(await page.evaluate(() => (globalThis as any).comes), 1);
  // Something new on the home does not make it come in again.
  await r.phone.evaluate(() => phone.say({ t: "state", battery: 81, charging: false, locked: true, screen: "on" }));
  await page.getByText("81 %").waitFor();
  await page.waitForTimeout(200);
  assert.equal(await page.evaluate(() => (globalThis as any).comes), 1);
  await r.close();
});

test("CONV-MAC-22: the grain jumps eight times a second and never slides; it is still when motion is reduced", T, async () => {
  const r = await rig();
  const page = await r.page();
  await page.waitForFunction(() => document.documentElement.style.getPropertyValue("--grain") !== "", null, { timeout: 10_000 });
  const spots = await page.evaluate(() => {
    const grain = document.getAnimations().find((a) => (a as CSSAnimation).animationName === "grain")!;
    const { duration } = grain.effect!.getComputedTiming();
    grain.pause();
    // Every 25 ms of one second, from the middle of a step.
    return [duration, ...Array.from({ length: 40 }, (_, i) => {
      grain.currentTime = i * 25 + 12;
      const { e, f } = new DOMMatrix(getComputedStyle(document.body, "::before").transform);
      return `${e},${f}`;
    })];
  });
  assert.equal(spots.shift(), 1000);
  const jumps = spots.filter((s, i) => i > 0 && s !== spots[i - 1]) as string[];
  assert.equal(jumps.length, 7, `it moves ${jumps.length} times: ${jumps.join(" ")}`);
  assert.equal(new Set(spots).size, 8);
  await page.emulateMedia({ reducedMotion: "reduce" });
  assert.equal(await page.evaluate(() => getComputedStyle(document.body, "::before").animationName), "none");
  await r.close();
});

test("WEB-27: a browser that cannot is told before any QR; one without sound says so in Settings", T, async () => {
  const deaf = await rig();
  await deaf.context.addInitScript(() => { delete (globalThis as any).AudioDecoder; });
  const page = await deaf.page();
  await pair(deaf, page);
  await page.getByRole("button", { name: "Settings" }).click();
  await page.getByText("This browser can’t play your phone’s sound.").waitFor();
  await deaf.close();
  const blind = await rig();
  await blind.context.addInitScript(() => { delete (globalThis as any).VideoDecoder; });
  const other = await blind.context.newPage();
  await other.goto(`${blind.url}/home/`);
  await other.getByRole("heading", { name: "This browser can’t show your phone" }).waitFor();
  assert.equal(await other.locator(".qr").count(), 0);
  await blind.close();
});

test("WEB-38: the log leaves only when it is saved, and names nobody", T, async () => {
  const r = await rig();
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await colour(page, "Chat");
  await page.keyboard.type("secret");
  await page.getByRole("button", { name: "Settings" }).click();
  const [file] = await Promise.all([page.waitForEvent("download"), page.getByRole("button", { name: "Save Log" }).click()]);
  const text = (await (await file.createReadStream()).toArray()).join("");
  assert.match(text, /handshake up/);
  assert.doesNotMatch(text, /chat|secret|Test Phone|Pixel|[0-9a-f]{16}|[\w-]{22}|\d+\.\d+\.\d+\.\d+/i);
  await r.close();
});

test("WEB-39: the icon's menu opens Phone Mirror and Search, and the browser is asked to keep the pairing", T, async () => {
  const r = await rig();
  await r.context.addInitScript(() => {
    if (globalThis.StorageManager) StorageManager.prototype.persist = async () => { sessionStorage.setItem("asked", "1"); return true; };
  });
  const page = await r.page("/home/#mirror");
  assert.equal(await page.evaluate(() => sessionStorage.getItem("asked")), null);
  const url = await readQr(page);
  await r.phone.evaluate((u) => phone.scan(u), url);
  await pane(page, "Phone Mirror").waitFor();
  await until("the question", async () => (await page.evaluate(() => sessionStorage.getItem("asked"))) === "1");
  assert.equal(new URL(page.url()).hash, ""); // a reload does not open it again
  await page.evaluate(() => { location.hash = "search"; });
  await page.getByRole("searchbox").waitFor();
  await until("the field", () => page.getByRole("searchbox").evaluate((e) => e === document.activeElement));
  await r.close();
});

test("WEB-28: in full screen the browser's shortcuts are the app's, where it lets a page have them", T, async () => {
  const r = await rig();
  await r.context.addInitScript(() => {
    const calls: string[] = (globalThis as any).calls = [];
    Object.defineProperty(navigator, "keyboard", { value: { lock: async () => { calls.push("lock"); }, unlock: () => { calls.push("unlock"); } }, configurable: true });
  });
  const page = await r.page();
  await pair(r, page);
  await open(page, "Chat");
  await colour(page, "Chat");
  await pane(page, "Chat").getByRole("button", { name: "Full Screen" }).click();
  await until("locked", async () => (await page.evaluate(() => (globalThis as any).calls.join())) === "lock");
  assert.equal(await page.evaluate(() => document.fullscreenElement?.classList.contains("pane")), true);
  await page.evaluate(() => document.exitFullscreen());
  await until("let go", async () => (await page.evaluate(() => (globalThis as any).calls.at(-1))) === "unlock");
  await r.close();
});

test("WEB-26, WEB-37: an installed app answers from the computer; the page loads nothing of anyone else's", T, async () => {
  const r = await rig();
  const asked: string[] = [];
  r.context.on("request", (q) => asked.push(q.url()));
  const page = await r.page();
  await pair(r, page);
  await page.evaluate(() => navigator.serviceWorker.ready);
  await open(page, "Chat");
  await colour(page, "Chat");
  const id = "k7k7k7k7k7k7k7k7k7k7k7";
  await page.evaluate((i) => new Promise<void>((ok) => {
    const o = indexedDB.open("contigua");
    o.onsuccess = () => {
      const t = o.result.transaction("installed", "readwrite");
      t.objectStore("installed").put({ id: i, pkg: "chat", label: "Chat", icon: "", phone: "x" }, i);
      t.oncomplete = () => ok();
    };
  }), id);
  const manifest = await page.evaluate(async (i) => (await fetch(`/a/${i}/manifest.webmanifest`)).json(), id);
  assert.deepEqual([manifest.name, manifest.id, manifest.scope], ["Chat", `/a/${id}/`, `/a/${id}/`]);
  const app = await r.page(`/a/${id}/`);
  await shows(app, "Chat", [0, 160, 0]);
  assert.equal(await app.locator(".rail:visible").count(), 0);
  const others = asked.filter((u) => !u.startsWith(r.url) && !u.startsWith("blob:") && !u.startsWith("data:"));
  assert.deepEqual(others, []);
  assert.ok(!asked.some((u) => /chat/i.test(new URL(u).pathname + new URL(u).search)));
  await r.close();
});
