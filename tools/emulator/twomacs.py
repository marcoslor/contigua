#!/usr/bin/env python3
"""The several-Macs emulator check (#558): three clients with their own pinned
identities on the real server, against the rig tools/emulator/twomacs.sh booted.

Proves, with a PASS/FAIL line each, what the JVM cannot show:

  [PAIR-45] a second and a third Mac pair, through the real prompt, while the
            first one's window plays;
  [PAIR-43] with three in, the next one hears `full` and no prompt appears;
  [WIN-92]  an app that runs once moves to the Mac that opens it, its task and
            all, and draws there; one that runs twice opens on both, and
            neither Mac is offered the other's window;
  [WIN-94]  with `take: false` nothing moves;
  [WIN-32]  the window limit is one for all, and a move is not one more;
  [WIN-95]  both use stream 1 and a close reaches only the sender's;
  [SHARE-38] a copy from one Mac is on the other, and does not come back;
  [PAIR-44] a Mac that leaves takes only its own windows;
  [MEDIA-22] what Android says to a second audio policy (reported, both answers
            are ones the server handles).

Texts, names and ids here are the check's own; no screen content is printed.
"""

import argparse
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "fakephone"))

import deckctl  # noqa: E402
from othermac import OtherMac  # noqa: E402

RESULTS = []
# Names of this run's own: the rig keeps its pairings, and the phone numbers a
# second Mac of the same name (PAIR-46).
STUDIO, MACBOOK, MINI, LATE = ("%s %d" % (name, time.time()) for name in ("Studio", "MacBook", "Mini", "Late"))


def check(ok, tag, message):
    RESULTS.append(bool(ok))
    print("%s [%s] %s" % ("PASS" if ok else "FAIL", tag, message), flush=True)
    return bool(ok)


def until(condition, seconds=15.0):
    deadline = time.time() + seconds
    while time.time() < deadline:
        if condition():
            return True
        time.sleep(0.1)
    return bool(condition())


class Rig(object):
    def __init__(self, args):
        self.args = args
        self.macs = []

    def adb(self, *cmd):
        return subprocess.run([self.args.adb, "-s", self.args.serial, "shell"] + list(cmd),
                              capture_output=True, text=True, timeout=60).stdout.replace("\r", "")

    def state(self, name):
        return os.path.join(self.args.out, name + ".json")

    def pair(self, name):
        """Through the phone's real prompt (poc.py taps Allow)."""
        for _ in range(3):
            done = subprocess.run(
                [sys.executable, os.path.join(HERE, "poc.py"), "--state", self.state(name),
                 "--addr", "127.0.0.1:%d" % self.args.port, "--serial", self.args.serial,
                 "--adb", self.args.adb, "pair", "--name", name],
                capture_output=True, text=True, timeout=150)
            if done.returncode == 0:
                return True
            # Its last line may carry the pairing code: only the kind is said.
            print("[twomacs] pairing %s did not finish (rc %d); again" % (name, done.returncode), flush=True)
            time.sleep(3)
        return False

    def mac(self, name):
        """[name]'s session. Its own last one may still be ending."""
        mac = OtherMac(self.args.port, self.state(name), name)
        deadline = time.time() + 45
        while True:
            try:
                mac.connect()
                break
            except deckctl.DeckError:
                if time.time() > deadline:
                    raise
                time.sleep(1)
        self.macs.append(mac)
        return mac

    def task_of(self, pkg):
        """How many tasks the phone has for [pkg]."""
        text = self.adb("am", "stack", "list")
        return len(re.findall(r"taskId=\d+: %s/" % re.escape(pkg), text))

    def captures(self):
        """How many captures of a Mac's own apps started, and whether the phone refused one."""
        text = self.adb("logcat", "-d", "-s", "ContiguaSvc:*")
        return len(re.findall(r"audio: capturing .*plan=per-app", text)), "can't capture for two Macs" in text


def draws(mac, stream, more=1):
    """The stream has new frames once it is asked for a keyframe."""
    before = mac.frames.get(stream, 0)
    mac.send(t="window.keyframe", stream=stream)
    return until(lambda: mac.frames.get(stream, 0) >= before + more, 20)


def opened(mac, stream, seconds=30):
    until(lambda: mac.got("window.opened", stream=stream) or mac.got("error", stream=stream), seconds)
    answers = mac.got("window.opened", stream=stream)
    return answers[-1] if answers else None


def run(rig):
    if not check(rig.pair(STUDIO), "PAIR-45", "the first Mac paired"):
        return
    a = rig.mac(STUDIO)
    a.send(t="apps.list")
    until(lambda: a.got("apps"), 30)
    apps = {app["pkg"]: bool(app.get("multi")) for app in (a.got("apps") or [{}])[-1].get("apps", [])}
    singles = [p for p in rig.args.single if p in apps and not apps[p]]
    twice = next((p for p in rig.args.twice if apps.get(p)), None)
    check(len(singles) >= 2 and twice, "WIN-24",
          "the rig has %d apps that run once and %s that runs twice" % (len(singles), "one" if twice else "none"))
    if len(singles) < 2:
        return
    once, other = singles[0], singles[1]

    a.open(1, once)
    check(opened(a, 1) and draws(a, 1), "PAIR-44", "the first Mac's window draws")

    # --- a second and a third Mac pair while it plays
    for name in (MACBOOK, MINI):
        check(rig.pair(name), "PAIR-45", "%s paired while another Mac is connected" % name)
    check(draws(a, 1) and not a.gone.is_set() and not a.got("window.closed"), "PAIR-45",
          "the first Mac's session and window went on through both pairings")
    b = rig.mac(MACBOOK)
    check(until(lambda: b.others() and (STUDIO, 1) in b.others()), "PAIR-46",
          "the second Mac is told of the first and its one window")
    c = rig.mac(MINI)
    check(until(lambda: a.others() is not None and len(a.others()) == 2), "PAIR-43", "three Macs are served together")
    late = OtherMac(rig.args.port, rig.state(LATE), LATE)
    try:
        late.connect()
        check(False, "PAIR-43", "a fourth Mac got in")
        late.close()
    except deckctl.DeckError as refused:
        check("full" in str(refused), "PAIR-43", "a fourth hears full")

    # --- an app that runs once
    b.open(7, once, take=False)
    check(until(lambda: b.got("error", code="in_use", stream=7, name=STUDIO)) and not a.got("window.closed"),
          "WIN-94", "with take: false the app stays and the answer names its Mac")
    b.open(8, once)
    check(opened(b, 8) and draws(b, 8), "WIN-92", "the app opens and draws on the Mac that asked")
    check(until(lambda: a.got("window.closed", stream=1, reason="moved_to_computer", name=MACBOOK))
          and len(a.got("window.closed")) == 1, "WIN-92", "the other's window says once where it went")
    check(rig.task_of(once) == 1, "WIN-92", "the phone has one task of it (%d)" % rig.task_of(once))
    a.open(2, once)
    check(opened(a, 2) and draws(a, 2) and until(lambda: b.got("window.closed", stream=8, name=STUDIO)),
          "WIN-92", "and it comes back the same way")

    # --- an app that runs twice, on stream 1 of both
    if twice:
        a.open(3, twice)
        opened(a, 3)
        b.open(1, twice)
        check(opened(b, 1) and draws(b, 1) and draws(a, 3) and not a.got("window.closed", stream=3), "WIN-92",
              "an app that runs twice draws on both Macs")
        check(not a.got("window.task"), "WIN-92", "the first Mac is not offered the second one's window")
        a.send(t="window.close", stream=3)
        until(lambda: a.got("window.closed", stream=3), 10)
        check(draws(b, 1) and not b.got("window.closed", stream=1), "WIN-95",
              "closing one Mac's leaves the other's alone")
    else:
        b.open(1, other)
        opened(b, 1)

    # --- the limit: a has 1, b has 1; two more fill it
    spare = [p for p in singles[1:] if p != once][:3]
    for stream, pkg in enumerate(spare[:2], start=10):
        c.open(stream, pkg)
        opened(c, stream)
    full = until(lambda: sum(n for _, n in (a.others() or [])) == 3, 10)
    if full and len(spare) > 2:
        c.open(20, spare[2])
        check(until(lambda: c.got("error", code="too_many_windows", stream=20)), "WIN-32",
              "the fifth window is refused though no Mac has four")
        c.open(21, once)
        check(opened(c, 21) and until(lambda: a.got("window.closed", stream=2, name=MINI)), "WIN-32",
              "an app that only moves still opens at the limit")
    else:
        check(False, "WIN-32", "the rig could not fill the limit (%d apps to spare)" % len(spare))

    # --- a copy
    for mac in (a, b):
        mac.send(t="clip.enable", on=True)
    time.sleep(1)
    a.send(t="clip.set", text="twomacs check")
    check(until(lambda: b.got("clip.set", text="twomacs check")), "SHARE-38", "a copy on one Mac is on the other")
    time.sleep(2)
    check(not a.got("clip.set", text="twomacs check") and not c.got("clip.set"), "SHARE-38",
          "it does not come back, and a Mac with sharing off gets nothing")

    # --- sound for two
    for mac in (b, c):
        mac.send(t="audio.start", codecs=[2, 3])
    until(lambda: rig.captures()[0] >= 2 or rig.captures()[1], 10)
    running, refused = rig.captures()
    check(running >= 2 or refused, "MEDIA-22", "%d captures of a Mac's own apps; the phone %s two at once"
          % (running, "refuses" if refused else "allows"))

    # --- one leaves for good: 30 s without a path end its session
    check(not b.got("window.closed", stream=1), "WIN-95", "the second Mac's window is still there%s" % (
        "".join(" (closed: %s)" % m.get("reason") for m in b.got("window.closed", stream=1))))
    c.close()
    check(until(lambda: b.others() is not None and len(b.others()) == 1, 50), "PAIR-44",
          "a Mac that left is gone from the others' list after its 30 s")
    check(draws(b, 1) and not b.got("window.closed", stream=1), "PAIR-44", "its leaving touched no other window")


def main():
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("--port", type=int, required=True)
    p.add_argument("--adb", required=True)
    p.add_argument("--serial", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--single", nargs="+", default=[
        "org.fossify.messages", "com.android.settings", "acr.browser.lightning", "com.google.android.deskclock",
        "com.google.android.contacts", "com.google.android.dialer", "com.android.camera2", "com.google.android.calendar"])
    p.add_argument("--twice", nargs="+", default=["com.android.chrome", "com.google.android.documentsui",
                                                 "com.android.documentsui"])
    rig = Rig(p.parse_args())
    try:
        run(rig)
    finally:
        for mac in rig.macs:
            mac.close()
    print("[twomacs] passed=%d failed=%d" % (RESULTS.count(True), RESULTS.count(False)), flush=True)
    return 0 if RESULTS and all(RESULTS) else 1


if __name__ == "__main__":
    sys.exit(main())
