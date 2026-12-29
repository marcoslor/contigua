#!/usr/bin/env python3
"""A second Mac for the checks that need two on one phone (#558): it pairs, stays
connected and does what a file tells it, so a check can run the Mac app as one
Mac and this as the other.

    othermac.py --port 47800 --name Studio --state FILE --do FILE --heard FILE

`--do` is read as it grows, one JSON message a line, each sent to the phone as it
is (`{"t":"window.open","stream":1,"w":640,"h":480,"dpi":160,"pkg":"…"}`).
`--heard` gets one line a message the phone sent, and `{"t":"video","stream":S,
"frames":N}` at most twice a second for a stream that has frames. A refusal at
the door is one `{"t":"refused","why":"…"}` line and exit 1. SIGTERM leaves.
"""

import argparse
import json
import os
import queue
import signal
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import deckctl  # noqa: E402
import proto  # noqa: E402

VIDEO_EVERY = 0.5


class OtherMac(object):
    """One Mac: a deckctl client, every JSON message it has heard and how many
    video frames each stream has had."""

    def __init__(self, port, state_path, name, on_heard=None):
        self.state = deckctl.ClientState(state_path)
        self.state.name = name
        self.port = port
        self.heard = []
        self.frames = {}
        self.client = None
        self.gone = threading.Event()
        self._on_heard = on_heard or (lambda message: None)
        self._told = {}
        # The client is one thread's: what is sent goes out from there.
        self._outbox = queue.Queue()

    def connect(self):
        """Pairs if the phone does not know this Mac, then listens."""
        self.client = deckctl.open_session("127.0.0.1", self.port, self.state, lambda code: None)
        threading.Thread(target=self._listen, args=(self.client,), daemon=True).start()
        return self

    def _listen(self, client):
        try:
            while True:
                while not self._outbox.empty():
                    client.send_json(self._outbox.get())
                frame = client.recv(timeout=0.02)
                if frame is None:
                    return
                if frame is deckctl.TIMEOUT:
                    continue
                if frame.type == proto.TYPE_JSON:
                    self._hear(proto.unpack_json(frame))
                elif frame.type == proto.TYPE_VIDEO_FRAME:
                    self._count(frame.stream)
        except OSError:
            return
        finally:
            self.gone.set()

    def _hear(self, message):
        self.heard.append(message)
        self._on_heard(message)

    def _count(self, stream):
        self.frames[stream] = self.frames.get(stream, 0) + 1
        now = time.time()
        if now - self._told.get(stream, 0) >= VIDEO_EVERY:
            self._told[stream] = now
            self._on_heard({"t": "video", "stream": stream, "frames": self.frames[stream]})

    def send(self, **message):
        self._outbox.put(message)

    def open(self, stream, pkg, **extra):
        self.send(t="window.open", stream=stream, w=640, h=480, dpi=160, pkg=pkg, **extra)

    def got(self, kind, **fields):
        return [m for m in list(self.heard) if m.get("t") == kind
                and all(m.get(k) == v for k, v in fields.items())]

    def others(self):
        """The last `state.others`, as (name, windows); None before any state."""
        states = self.got("state")
        return [(o["name"], o["windows"]) for o in states[-1].get("others", [])] if states else None

    def close(self):
        if self.client is not None:
            self.client.close()


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--name", required=True, help="the name the phone pairs it under")
    p.add_argument("--state", required=True, metavar="FILE", help="its identity and pins")
    p.add_argument("--do", required=True, metavar="FILE", help="messages to send, one a line")
    p.add_argument("--heard", required=True, metavar="FILE", help="what the phone sent, one a line")
    args = p.parse_args()

    lock = threading.Lock()
    heard = open(args.heard, "a")

    def write(message):
        with lock:
            heard.write(json.dumps(message, separators=(",", ":")) + "\n")
            heard.flush()

    mac = OtherMac(args.port, args.state, args.name, write)
    signal.signal(signal.SIGTERM, lambda *_: mac.gone.set())
    try:
        mac.connect()
    except (deckctl.DeckError, OSError) as exc:
        write({"t": "refused", "why": str(exc)})
        return 1
    write({"t": "connected"})
    open(args.do, "a").close()
    with open(args.do) as orders:
        pending = ""
        while not mac.gone.wait(0.05):
            pending += orders.read()
            while "\n" in pending:
                line, pending = pending.split("\n", 1)
                if line.strip():
                    mac.send(**json.loads(line))
    mac.close()
    write({"t": "left"})
    return 0


if __name__ == "__main__":
    sys.exit(main())
