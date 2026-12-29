#!/usr/bin/env python3
"""Two and three Macs on one fake phone (#558): the same rules the real phone's
K1 proves (AdmissionTest, SeveralMacsTest), so a check of the Mac app against
the fake says something about the phone. No video, no ffmpeg.

    python3.11 tools/fakephone/test_several_macs.py
"""

import os
import queue
import shutil
import sys
import tempfile
import threading
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import deckctl  # noqa: E402
import fakephone  # noqa: E402
import proto  # noqa: E402

CHAT = "com.whatsapp"
TWICE = "com.android.chrome"


class Mac(object):
    """One Mac: a deckctl client, and every JSON message it has heard."""

    def __init__(self, work, port, name):
        self.state = deckctl.ClientState(os.path.join(work, name.replace(" ", "-") + str(id(self))))
        self.state.name = name
        self.port = port
        self.heard = []
        self.client = None
        # The client is one thread's: what a test sends goes out from there.
        self.outbox = queue.Queue()

    def connect(self):
        self.client = deckctl.open_session("127.0.0.1", self.port, self.state, lambda code: None)
        threading.Thread(target=self._listen, args=(self.client,), daemon=True).start()
        return self

    def _listen(self, client):
        while True:
            try:
                while not self.outbox.empty():
                    client.send_json(self.outbox.get())
                frame = client.recv(timeout=0.02)
            except OSError:
                return
            if frame is None:
                return
            if frame is not deckctl.TIMEOUT and frame.type == proto.TYPE_JSON:
                self.heard.append(proto.unpack_json(frame))

    def send(self, **message):
        self.outbox.put(message)

    def open(self, stream, pkg, **extra):
        self.send(t="window.open", stream=stream, w=640, h=480, dpi=160, pkg=pkg, **extra)

    def got(self, kind, **fields):
        return [m for m in list(self.heard) if m.get("t") == kind
                and all(m.get(k) == v for k, v in fields.items())]

    def others(self):
        states = self.got("state")
        return [(o["name"], o["windows"]) for o in states[-1].get("others", [])] if states else None

    def close(self):
        if self.client is not None:
            self.client.close()


class SeveralMacsTests(unittest.TestCase):
    def setUp(self):
        self.work = tempfile.mkdtemp(prefix="fakephone-several-")
        # The windows are real, their encoders are not.
        for name in ("start", "start_after"):
            patch = mock.patch.object(fakephone.WindowStream, name, lambda *a, **k: None)
            patch.start()
            self.addCleanup(patch.stop)
        args = fakephone.build_parser().parse_args([
            "--state", os.path.join(self.work, "phone.json"), "--no-mdns", "--auto-allow", "--allow-delay", "0"])
        self.phone = fakephone.FakePhone(args)
        self.runner = threading.Thread(target=self.phone.run, daemon=True)
        self.runner.start()
        self.wait("the phone listens", lambda: self.phone._srv is not None)
        self.port = self.phone._srv.getsockname()[1]
        self.macs = []

    def tearDown(self):
        for mac in self.macs:
            mac.close()
        self.phone._stop.set()
        self.runner.join(15)
        shutil.rmtree(self.work, ignore_errors=True)

    def wait(self, what, condition, seconds=5.0):
        deadline = time.time() + seconds
        while time.time() < deadline:
            if condition():
                return
            time.sleep(0.01)
        self.fail("never: %s; heard %r" % (what, [m.heard for m in getattr(self, "macs", [])]))

    def mac(self, name):
        mac = Mac(self.work, self.port, name)
        self.macs.append(mac)
        return mac.connect()

    def test_the_others_are_named_and_counted_PAIR_46(self):
        a = self.mac("Studio")
        self.wait("a's state", lambda: a.got("state"))
        self.assertNotIn("others", a.got("state")[-1])
        b = self.mac("MacBook")
        self.wait("each hears of the other",
                  lambda: a.others() == [("MacBook", 0)] and b.others() == [("Studio", 0)])
        b.open(1, CHAT)
        self.wait("a hears of b's window", lambda: a.others() == [("MacBook", 1)])
        next(s for s in self.phone._sessions if s.client_name == "MacBook").close()
        self.wait("a is alone again", lambda: a.others() == [])

    def test_two_macs_with_one_name_are_told_apart_PAIR_46(self):
        a, b = self.mac("MacBook"), self.mac("MacBook")
        self.wait("numbered", lambda: a.others() == [("MacBook 2", 0)] and b.others() == [("MacBook", 0)])

    def test_the_fourth_mac_hears_full_PAIR_43(self):
        for name in ("a", "b", "c"):
            self.mac(name)
        late = Mac(self.work, self.port, "d")
        with self.assertRaises(deckctl.DeckError) as refused:
            late.connect()
        self.assertIn("full", str(refused.exception))
        self.assertEqual(3, len(self.phone._sessions))

    def test_an_app_comes_to_the_mac_that_opens_it_WIN_92(self):
        a, b = self.mac("Studio"), self.mac("MacBook")
        a.open(1, CHAT)
        self.wait("a opened it", lambda: a.got("window.opened", stream=1))
        b.open(7, CHAT, take=False)
        self.wait("b is refused", lambda: b.got("error", code="in_use", stream=7, name="Studio"))
        self.assertEqual([], a.got("window.closed"))
        b.open(7, CHAT)
        self.wait("b opened it", lambda: b.got("window.opened", stream=7))
        self.wait("a lost it", lambda: a.got("window.closed", stream=1, reason="moved_to_computer", name="MacBook"))
        self.assertEqual(a.got("window.opened")[0]["taskId"], b.got("window.opened")[0]["taskId"])
        self.wait("the counts follow", lambda: a.others() == [("MacBook", 1)] and b.others() == [("Studio", 0)])
        a.open(1, CHAT)
        self.wait("and back, on the same stream id", lambda: b.got("window.closed", stream=7, name="Studio"))

    def test_an_app_that_runs_twice_opens_on_both_WIN_92(self):
        a, b = self.mac("Studio"), self.mac("MacBook")
        a.open(1, TWICE)
        b.open(1, TWICE, take=False)
        self.wait("both have it", lambda: a.got("window.opened") and b.got("window.opened"))
        self.assertEqual([], a.got("window.closed"))

    def test_the_window_cap_is_the_phones_WIN_32(self):
        a, b = self.mac("Studio"), self.mac("MacBook")
        for stream in (1, 2, 3):
            a.open(stream, "com.a%d" % stream)
        b.open(1, CHAT)
        self.wait("four windows", lambda: self.phone.app_window_count() == 4)
        b.open(2, "com.b2")
        self.wait("the fifth is refused", lambda: b.got("error", code="too_many_windows", stream=2))
        b.open(3, "com.a1")
        self.wait("an app that only moves still opens", lambda: b.got("window.opened", stream=3))

    def test_a_copy_reaches_the_other_macs_SHARE_38(self):
        a, b, c = self.mac("a"), self.mac("b"), self.mac("c")
        for mac, on in ((a, True), (b, True), (c, False)):
            mac.send(t="clip.enable", on=on)
        self.wait("the switches", lambda: [s.clip_gate for s in self.phone._sessions] == [True, True, False])
        a.send(t="clip.set", text="from a")
        self.wait("b has it", lambda: b.got("clip.set", text="from a"))
        self.assertEqual([], a.got("clip.set") + c.got("clip.set"))


if __name__ == "__main__":
    unittest.main(verbosity=2)
