#!/usr/bin/env python3
"""The fake phone's switch rule (PATH-9, E-3): the Mac decides a switch.

A `path.switch` moves the fake's sending path and replays from the last ack,
and it **never closes the old path**: the old path stays attached as a
standby, still read and still answering pings. Only its own socket error or
EOF, or the Mac closing it, ends a path. Run with the same TLS-capable python
that starts fakephone: python3.11 tools/fakephone/test_paths_switch.py
"""

import os
import sys
import threading
import unittest
from unittest import mock

import OpenSSL.SSL

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import fakephone  # noqa: E402
import paths  # noqa: E402
import proto  # noqa: E402


class FakeTransport(object):
    def __init__(self, path_id):
        self.id = path_id
        self.writes = []
        self.closed = False

    def send(self, data):
        if self.closed:
            raise OSError("path closed")
        self.writes.append(data)

    def close(self):
        self.closed = True


class PathSwitchTests(unittest.TestCase):
    def testASwitchKeepsTheOldPathAsAStandby(self):
        clock = {"now": 1_000}
        hub = paths.PathHub(now=lambda: clock["now"])
        old, new = FakeTransport("aaaa0001"), FakeTransport("bbbb0002")
        hub.start(old)
        hub.attach(new, joined=True)
        # The marker arrived on the path being left (the planned case).
        hub.move_to("bbbb0002")
        hub.replay_on_current()
        self.assertEqual("bbbb0002", hub.current_path)
        # The session's 250 ms tick ran and the 2 s backstop passed. The fake
        # used to drain the old path here (the old phone's rule); the phone
        # keeps it as a standby now, and only the Mac may close it.
        clock["now"] += 5_000
        tick = getattr(hub, "close_drained", None)
        if tick is not None:
            tick()
        self.assertEqual(2, hub.path_count, "the switch detached the old path")
        self.assertFalse(old.closed, "the phone closed the old path on a switch")

    def testAnUnplannedSwitchAlsoKeepsTheOldPath(self):
        hub = paths.PathHub(now=lambda: 1_000)
        old, new = FakeTransport("aaaa0001"), FakeTransport("bbbb0002")
        hub.start(old)
        hub.attach(new, joined=True)
        hub.move_to("bbbb0002")
        self.assertEqual(2, hub.path_count)
        self.assertFalse(old.closed)


class TransportErrorTests(unittest.TestCase):
    """A dead path's TLS write is an OSError to the hub, never a crash.

    The S4 black-hole check found this: the Mac closed a path after a planned
    switch's drain while the fake's video writer was mid-send, pyOpenSSL raised
    its own Error, `PathHub.send` caught only OSError, and the stream's writer
    thread died — the picture never came back after the link did.
    """

    class BrokenSocket(object):
        def sendall(self, data):
            raise OpenSSL.SSL.Error([])

        def shutdown(self, how):
            pass

        def close(self):
            pass

    def testAnSSLSendErrorBecomesAPathFailure(self):
        transport = paths.Transport("aaaa0001", self.BrokenSocket())
        with self.assertRaises(OSError):
            transport.send(b"x")
        hub = paths.PathHub(now=lambda: 1_000)
        hub.start(transport)
        frame = proto.pack_frame(proto.TYPE_VIDEO_FRAME, 1, b"x")
        self.assertFalse(hub.send(frame))
        self.assertEqual(0, hub.path_count, "the failed path stayed attached")


class LoneRejoinTests(unittest.TestCase):
    """The path that ends an outage is pinged at once, as the phone does (D-1,
    PATH-13): a session with one path has no other ping, and without a pong the
    fake dropped a good path every 5 s."""

    def testALoneRejoinedPathIsPingedAndStays(self):
        clock = {"now": 1_000}
        with mock.patch.object(paths, "now_ms", lambda: clock["now"]):
            session = object.__new__(fakephone.Session)
            session.hub = paths.PathHub(now=lambda: clock["now"])
            session._attach_lock = threading.Lock()
            session._welcomed, session._ending = True, False
            session._path_conns, session.session_id = {}, "s"
            session.phone = mock.Mock()
            session.phone.args = mock.Mock(ping_on_welcome=False, no_pong=[], slow_pong=[], drop_path=[])
            session.device_message = lambda: {}
            sent = []
            session.hub.send_json_on = lambda path, message: sent.append((path, message["t"]))
            with mock.patch.object(fakephone, "PathConn"):
                self.assertEqual("attached", session.attach_conn(mock.Mock(), {"path": "aaaa0001"}))
            self.assertEqual([("aaaa0001", "welcome"), ("aaaa0001", "path.ping")], sent)


if __name__ == "__main__":
    unittest.main()
