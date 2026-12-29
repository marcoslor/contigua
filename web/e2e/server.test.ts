// The server as Cloudflare runs it, with the limits it is published with (docs/MEET.md).
//   npm run build && node --test --test-force-exit e2e/server.test.ts
import assert from "node:assert/strict";
import { once } from "node:events";
import { get, request } from "node:http";
import { after, before, test } from "node:test";
import { random } from "../core/bytes.ts";
import * as cards from "../core/card.ts";
import { network } from "../server/network.ts";
import { serve } from "./rig.ts";

const KEEP = 3_000;
let roomy: Awaited<ReturnType<typeof serve>>;
let strict: Awaited<ReturnType<typeof serve>>;
before(async () => {
  [roomy, strict] = await Promise.all([serve((c) => { c.vars = { INVITATION_MS: `${KEEP}` }; }), serve((c, published) => { c.ratelimits = published.ratelimits; })]);
});
after(() => { roomy.server.kill(); strict.server.kill(); });

/** Each on a connection of its own, as a phone's are: Node's fetch now and then holds a request back until an idle one ends, 4 s. */
const write = (url: string, method: string, id: string, writer: string | null, body = new Uint8Array()): Promise<number> => new Promise((done, fail) => {
  const headers = { "content-length": body.length, ...(writer !== null && { authorization: `Bearer ${writer}` }) };
  request(`${url}/v1/boxes/${id}`, { method, headers, agent: false }, (res) => { res.resume(); done(res.statusCode!); }).on("error", fail).end(body);
});
const wait = async (url: string, id: string) => {
  const socket = new WebSocket(`${url.replace("http", "ws")}/v1/boxes/${id}`);
  socket.binaryType = "arraybuffer";
  const got: number[][] = [];
  socket.onmessage = ({ data }) => { got.push([...new Uint8Array(data as ArrayBuffer)]); };
  await once(socket, "open");
  return { socket, got };
};
const soon = async (look: () => boolean): Promise<void> => {
  for (let i = 0; !look(); i++) {
    if (i > 100) throw new Error("never");
    await new Promise((r) => setTimeout(r, 50));
  }
};

test("WEB-35: a card reaches who waits and who comes later; an invitation takes one and forgets it", async () => {
  const { id, writer } = await cards.box(random(16));
  const early = await wait(roomy.url, id);
  assert.equal(await write(roomy.url, "POST", id, writer, Uint8Array.of(1, 2, 3)), 204);
  await soon(() => early.got.length === 1);
  const late = await wait(roomy.url, id);
  await soon(() => late.got.length === 1);
  assert.deepEqual([early.got, late.got], [[[1, 2, 3]], [[1, 2, 3]]]);
  assert.equal(await write(roomy.url, "POST", id, writer, Uint8Array.of(4)), 409);
  await new Promise((r) => setTimeout(r, KEEP + 1_000));
  const after = await wait(roomy.url, id);
  assert.equal(await write(roomy.url, "POST", id, writer, Uint8Array.of(5)), 204);
  await soon(() => after.got.length > 0);
  assert.deepEqual(after.got, [[5]]);
  for (const { socket } of [early, late, after]) socket.close();
});

test("WEB-35: a paired browser's card is replaced, outlives an invitation's, and goes when it is deleted", async () => {
  const { id, writer } = await cards.box(random(32));
  assert.equal(await write(roomy.url, "PUT", id, writer, Uint8Array.of(1)), 204);
  assert.equal(await write(roomy.url, "PUT", id, writer, Uint8Array.of(2)), 204);
  await new Promise((r) => setTimeout(r, KEEP + 500));
  const kept = await wait(roomy.url, id);
  await soon(() => kept.got.length === 1);
  assert.deepEqual(kept.got, [[2]]);
  assert.equal(await write(roomy.url, "DELETE", id, writer), 204);
  const empty = await wait(roomy.url, id);
  await new Promise((r) => setTimeout(r, 300));
  assert.deepEqual(empty.got, []);
  for (const { socket } of [kept, empty]) socket.close();
});

test("WEB-36: it refuses another's token, no token, a card too long or empty, and any other request", async () => {
  const { id, writer } = await cards.box(random(32));
  const other = await cards.box(random(32));
  const card = new Uint8Array(1024);
  assert.equal(await write(roomy.url, "PUT", id, other.writer, card), 403);
  assert.equal(await write(roomy.url, "DELETE", id, other.writer), 403);
  assert.equal(await write(roomy.url, "PUT", id, null, card), 403);
  assert.equal(await write(roomy.url, "PUT", id, writer, new Uint8Array(1025)), 413);
  assert.equal(await write(roomy.url, "PUT", id, writer, new Uint8Array()), 400);
  assert.equal(await write(roomy.url, "PUT", id, writer, card), 204);
  assert.equal(await write(roomy.url, "PATCH", id, writer, card), 405);
  assert.equal((await fetch(`${roomy.url}/v1/boxes/${id}`)).status, 426);
  assert.equal((await fetch(`${roomy.url}/v1/boxes/short`)).status, 404);
  // A browser has nothing to say to it.
  const { socket } = await wait(roomy.url, id);
  socket.send("x");
  await once(socket, "close");
});

test("WEB-36: one address may write 10 times and wait 30 times a minute", async () => {
  const { id, writer } = await cards.box(random(32));
  // A minute may turn over in between, which starts the count again.
  const refused = async (allowed: number, ask: () => Promise<number>): Promise<void> => {
    let let_in = 0;
    while (await ask() !== 429) assert.ok(++let_in <= 2 * allowed, `${let_in} let in`);
    assert.ok(let_in >= allowed, `only ${let_in} let in`);
  };
  await refused(10, () => write(strict.url, "PUT", id, writer, Uint8Array.of(1)));
  // A new box for each: one box has room for 8.
  await refused(30, async () => {
    const { id } = await cards.box(random(32));
    const ask = get(`${strict.url}/v1/boxes/${id}`, { headers: { connection: "upgrade", upgrade: "websocket", "sec-websocket-version": "13", "sec-websocket-key": "AAAAAAAAAAAAAAAAAAAAAA==" }, agent: false });
    return new Promise((done, fail) => {
      ask.on("upgrade", (res, socket) => { socket.destroy(); done(res.statusCode!); });
      ask.on("response", (res) => { res.resume(); done(res.statusCode!); });
      ask.on("error", fail);
    });
  });
});

test("WEB-36: one computer is one address, whichever of its IPv6 addresses it uses", () => {
  assert.equal(network("203.0.113.7"), "203.0.113.7");
  assert.equal(network("2001:db8:1:2:aaaa::1"), network("2001:DB8:0001:2:bbbb:cccc:dddd:eeee"));
  assert.notEqual(network("2001:db8:1:2::1"), network("2001:db8:1:3::1"));
  assert.equal(network("2001:db8::1"), "2001:db8:0:0");
});

test("WEB-37: every file comes with the content policy, and the page's address is /home/", async () => {
  for (const path of ["/home/", "/hub.js", "/p/", "/a/chat/"]) {
    const { status, headers } = await fetch(roomy.url + path);
    assert.equal(status, 200, path);
    assert.match(headers.get("content-security-policy") ?? "", /^default-src 'none'; script-src 'self';.* connect-src 'self';.* frame-ancestors 'none'$/, path);
    assert.deepEqual([headers.get("x-frame-options"), headers.get("referrer-policy"), headers.get("x-content-type-options")], ["DENY", "no-referrer", "nosniff"], path);
  }
  const root = await fetch(roomy.url, { redirect: "manual" });
  assert.deepEqual([root.status, new URL(root.headers.get("location")!, roomy.url).pathname], [302, "/home/"]);
  assert.match((await fetch(`${roomy.url}/.well-known/assetlinks.json`)).headers.get("content-type") ?? "", /^application\/json/);
});
