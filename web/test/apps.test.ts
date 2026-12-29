import assert from "node:assert/strict";
import test from "node:test";
import { Apps, type App, type Size } from "../core/apps.ts";
import type { Message } from "../core/frames.ts";

const A: Size = { w: 800, h: 600, dpi: 160 };
const B: Size = { w: 400, h: 600, dpi: 160 };

function rig(up = true) {
  const sent: Message[] = [];
  const gone: App[] = [];
  const raised: number[] = [];
  const apps = new Apps({ send: (m) => sent.push(m), changed: () => {}, gone: (a) => gone.push(a), raise: (id) => raised.push(id) });
  if (up) apps.began();
  const take = () => sent.splice(0);
  const live = (pkg: string, window = "w1") => {
    const app = apps.open({ kind: "app", pkg }, pkg, window, A);
    apps.heard({ t: "window.opened", stream: app.stream });
    take();
    return apps.list.find((a) => a.id === app.id)!;
  };
  const at = (id: number) => apps.list.find((a) => a.id === id);
  return { apps, take, live, at, gone, raised };
}

test("WEB-22: an app opens once; asking again shows it where it was asked", () => {
  const r = rig();
  const chat = r.apps.open({ kind: "app", pkg: "chat" }, "Chat", "w1", A);
  assert.deepEqual(r.take(), [{ t: "window.open", stream: 1, ...A, pkg: "chat", take: true }]);
  assert.equal(r.apps.accepts(chat.id), null, "no input while it opens");
  r.apps.heard({ t: "window.opened", stream: 1 });
  assert.equal(r.apps.accepts(chat.id), 1);
  assert.equal(r.apps.open({ kind: "app", pkg: "chat" }, "Chat", "w2", B).id, chat.id);
  assert.equal(r.at(chat.id)!.window, "w2");
  assert.deepEqual(r.take(), []);
  const phone = r.apps.open({ kind: "phone" }, "Phone Mirror", "w1", A);
  assert.equal(r.apps.open({ kind: "phone" }, "Phone Mirror", "w1", A).id, phone.id);
  assert.deepEqual(r.take(), [{ t: "window.open", stream: 2, ...A, mode: "phone" }]);
});

test("WEB-20: a covered app pauses, also one covered while it opened, and comes back with the size it has now", () => {
  const r = rig();
  const app = r.apps.open({ kind: "app", pkg: "a" }, "A", "w1", A);
  r.apps.show(app.id, false);
  r.take();
  r.apps.heard({ t: "window.opened", stream: 1 });
  assert.deepEqual(r.take(), [{ t: "window.pause", stream: 1 }]);
  r.apps.resize(app.id, B);
  assert.deepEqual(r.take(), []);
  r.apps.show(app.id, true);
  assert.deepEqual(r.take(), [{ t: "window.resume", stream: 1 }, { t: "window.resize", stream: 1, ...B }]);
});

test("one size is asked for at a time, and only the newest that waited", () => {
  const r = rig();
  const { id, stream } = r.live("a");
  r.apps.resize(id, B);
  r.apps.resize(id, { ...B, w: 401 });
  r.apps.resize(id, { ...B, w: 402 });
  assert.deepEqual(r.take(), [{ t: "window.resize", stream, ...B }]);
  r.apps.heard({ t: "window.resize.ack", stream });
  assert.deepEqual(r.take(), [{ t: "window.resize", stream, ...B, w: 402 }]);
  r.apps.heard({ t: "window.resize.ack", stream });
  assert.deepEqual(r.take(), []);
});

test("WEB-24: an app another computer took stays, and comes back only when a person asks", () => {
  const r = rig();
  const { id, stream } = r.live("a");
  r.apps.heard({ t: "window.closed", stream, reason: "moved_to_computer", name: "Studio Mac" });
  assert.deepEqual(r.at(id)!.state, { at: "moved", to: "Studio Mac" });
  assert.equal(r.apps.accepts(id), null);
  r.apps.lost();
  r.apps.began();
  assert.deepEqual(r.take(), [], "a new session does not take it back");
  r.apps.again(id);
  assert.deepEqual(r.take(), [{ t: "window.open", stream: 2, ...A, pkg: "a", take: true }]);
  r.apps.heard({ t: "error", code: "too_many_windows", stream: 2 });
  assert.deepEqual(r.at(id)!.state, { at: "refused", code: "too_many_windows" });
  r.apps.close(id);
  assert.deepEqual([r.take(), r.gone.length], [[], 1], "nothing is open on the phone");
});

test("WEB-17: the same session asks for whole pictures; a new one opens every app again and takes none", () => {
  const r = rig();
  const one = r.live("a");
  const two = r.live("b");
  r.apps.show(two.id, false);
  r.take();
  r.apps.lost();
  r.apps.close(r.live("c").id); // closed while the link is down: nothing to say
  r.take();
  r.apps.resumed();
  assert.deepEqual(r.take(), [{ t: "window.keyframe", stream: one.stream }]);
  r.apps.lost();
  r.apps.began();
  assert.deepEqual(r.take().map((m) => [m.t, m["pkg"], m["take"]]), [["window.open", "a", false], ["window.open", "b", false]]);
  r.apps.heard({ t: "error", code: "in_use", stream: r.at(one.id)!.stream, name: "Studio Mac" });
  assert.deepEqual(r.at(one.id)!.state, { at: "moved", to: "Studio Mac" });
});

test("a link follows the app that took it", () => {
  const r = rig();
  const link = r.apps.open({ kind: "link", url: "https://example.com" }, "example.com", "w1", A);
  assert.deepEqual(r.take(), [{ t: "link.open", stream: 1, ...A, url: "https://example.com", take: true }]);
  r.apps.heard({ t: "window.opened", stream: 1 });
  r.apps.heard({ t: "window.title", stream: 1, pkg: "maps", label: "Maps" });
  assert.deepEqual([r.at(link.id)!.pkg, r.at(link.id)!.label], ["maps", "Maps"]);
  r.apps.began();
  assert.deepEqual(r.take().map((m) => [m.t, m["pkg"]]), [["window.open", "maps"]]);
});

test("a task an app started gets a pane of its own; one that has a pane shows it", () => {
  const r = rig();
  const a = r.live("a", "w2");
  r.apps.heard({ t: "window.task", stream: a.stream, taskId: 9, pkg: "video", label: "Video" });
  assert.deepEqual(r.take(), [{ t: "window.adopt", stream: 2, ...A, taskId: 9, pkg: "video" }]);
  const video = r.apps.byStream(2)!;
  assert.deepEqual([video.window, video.label, r.raised], ["w2", "Video", [video.id]]);
  r.apps.heard({ t: "window.opened", stream: 2 });
  r.apps.heard({ t: "window.task", stream: 2, taskId: 10, pkg: "a", label: "A", targetStream: a.stream });
  assert.deepEqual(r.raised, [video.id, a.id]);
  r.apps.began();
  assert.deepEqual(r.take().map((m) => m.t), ["window.open", "window.open"], "a new session does not know the task");
});

test("WEB-23: closing a window closes its apps and no other", () => {
  const r = rig();
  const a = r.live("a", "w1");
  r.live("b", "w2");
  r.apps.closeWindow("w1");
  assert.deepEqual(r.take(), [{ t: "window.close", stream: a.stream }]);
  assert.deepEqual(r.apps.list.map((x) => x.pkg), ["b"]);
});

test("the phone's own end of a stream closes the pane; other refusals are not the pane's", () => {
  const r = rig();
  const a = r.live("a");
  assert.equal(r.apps.heard({ t: "error", code: "launch_failed", stream: a.stream }), false);
  assert.equal(r.apps.heard({ t: "error", code: "internal" }), false);
  assert.equal(r.apps.heard({ t: "state" }), false);
  assert.equal(r.apps.heard({ t: "error", code: "no_stream", stream: a.stream }), true);
  assert.equal(r.apps.list.length, 0);
  const b = r.live("b");
  r.apps.heard({ t: "window.closed", stream: b.stream, reason: "app_exited" });
  assert.deepEqual([r.apps.list.length, r.take()], [0, []]);
  assert.equal(r.apps.heard({ t: "window.closed", stream: 99, reason: "requested" }), true);
});
