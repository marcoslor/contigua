#!/usr/bin/env python3
"""MCP screenshot freshness e2e suite (docs/specs/mcp.md MCP-20/21/22/50/60/61).

A screenshot is a frame from after the call: each one asks the fakephone for a
keyframe and its `frame.seq` grows; `size` is the window's pixels, the same as
`list_windows` says. A window that is not moving (`window.still`, PHONE-21)
answers the frame it shows, marked `frame.still: true`, at once (#274). A minimised
(paused) window is resumed by the agent hold for the call and pauses again by
WIN's rule 15 s after it. Run it through driver.py (`--suite screen`); the pause
setup needs `--control`.
"""

import json
import os
import time

from common import MCP, events, mode, report, wait_event


def rx(log, kind, stream, since=0.0):
    return [e for e in log if e.get("ev") == "rx" and isinstance(e.get("msg"), dict)
            and e["msg"].get("t") == kind and e["msg"].get("stream") == stream
            and e.get("ts", 0) >= since]


def stills(log, stream, since=0.0):
    return [e for e in log if e.get("ev") == "still" and e.get("stream") == stream
            and e.get("ts", 0) >= since]


def control(directory, line, seq=[0]):
    """One debug-control command (DebugControl.swift); its one-line answer."""
    seq[0] += 1
    name = os.path.join(directory, "screen%d" % seq[0])
    with open(name + ".tmp", "w") as handle:
        handle.write(line + "\n")
    os.rename(name + ".tmp", name + ".cmd")
    deadline = time.time() + 10
    while time.time() < deadline:
        if os.path.exists(name + ".done") and os.path.getsize(name + ".done") > 0:
            with open(name + ".done") as handle:
                answer = handle.read().strip()
            os.remove(name + ".done")
            return answer
        time.sleep(0.1)
    return "no answer in 10 s"


def screenshot(client, window):
    """The screenshot's answer object, retried only while the app is not
    ready or the window is still opening; any other error fails the check."""
    last = None
    for _ in range(20):
        reply = client.tool("screenshot", {"window": window}, timeout=30)
        if not reply.get("isError"):
            return reply.get("structuredContent") or {}
        last = (reply.get("content") or [{}])[0].get("text")
        try:
            error = json.loads(last or "{}").get("error") or {}
        except ValueError:
            error = {}
        if error.get("code") != "not_ready" and error.get("state") != "opening":
            raise RuntimeError("screenshot failed (%s)" % (last or "no error text"))
        time.sleep(0.25)
    raise RuntimeError("screenshot never returned an image (%s)" % (last or "no error text"))


def suite(args):
    client = MCP(args.shim, args.profile)
    try:
        client.request("initialize", {
            "protocolVersion": "2025-06-18", "capabilities": {},
            "clientInfo": {"name": "contigua-e2e-screen", "version": "1"},
        }, timeout=30)
        client.notify("notifications/initialized")
        deadline = time.time() + 60
        while time.time() < deadline and not client.text("phone_status").get("connected"):
            time.sleep(0.5)
        window = None
        deadline = time.time() + 30
        while time.time() < deadline and window is None:
            reply = client.tool("open_app", {"app": "com.android.settings"})
            if not reply.get("isError"):
                window = (reply.get("structuredContent") or {}).get("window")
            else:
                time.sleep(0.5)
        if not isinstance(window, int):
            raise RuntimeError("open_app gave no window")
        wait_event(args.events, lambda e: e.get("ev") == "rx" and isinstance(e.get("msg"), dict)
                   and e["msg"].get("t") == "window.open", 30, "window.open")

        # [MCP-60] Two screenshots: each asks for a keyframe, the seq grows.
        # The phone's `window.keyframe` line reaches events.jsonl asynchronously
        # through the debug log, so a screenshot can return a few ms before its
        # own line lands: wait for it (up to 2 s), then still require the count
        # to be exactly one. The wait only stops the check racing the log.
        first = screenshot(client, window)
        before = len(rx(events(args.events), "window.keyframe", window))
        second = screenshot(client, window)
        try:
            wait_event(args.events,
                       lambda _e: len(rx(events(args.events), "window.keyframe", window)) > before,
                       2, "the second screenshot's window.keyframe")
        except RuntimeError:
            # A line that never lands is the count check's finding, below, with
            # the number it saw; a timeout message here would say it twice.
            pass
        after = len(rx(events(args.events), "window.keyframe", window))
        seq1 = (first.get("frame") or {}).get("seq")
        seq2 = (second.get("frame") or {}).get("seq")
        report(isinstance(seq1, int) and isinstance(seq2, int) and seq2 > seq1,
               "MCP [MCP-60] a second screenshot is a later frame (seq %s then %s)" % (seq1, seq2))
        report(first.get("state") == "live" and second.get("state") == "live",
               "MCP [MCP-21] both screenshots say state live (%s, %s)"
               % (first.get("state"), second.get("state")))
        report(after - before == 1,
               "MCP [MCP-60] one window.keyframe per screenshot (%d)" % (after - before))
        image = second.get("image") or [0, 0]
        report(max(image) <= 1280 and min(image) > 0,
               "MCP [MCP-60] the image's longest side is at most 1280 px (%sx%s)" % tuple(image))

        # [MCP-117] ocr and grid are optional: without them the answer has no
        # ocr key; with them ocr is a list (empty is a real answer) and the grid
        # leaves the PNG's pixel dimensions alone.
        plain = client.tool("screenshot", {"window": window}, timeout=30).get("structuredContent") or {}
        report("ocr" not in plain,
               "MCP [MCP-117] a screenshot without ocr answers no ocr key (%r)"
               % (plain.get("ocr"),))
        lines = client.tool("screenshot", {"window": window, "ocr": True, "picture": False}, timeout=30)
        report(isinstance((lines.get("structuredContent") or {}).get("ocr"), list)
               and "image" not in lines["structuredContent"]
               and all(c.get("type") != "image" for c in lines.get("content") or []),
               "MCP [MCP-117] picture: false answers the lines without the picture")
        read = client.tool("screenshot", {"window": window, "ocr": True, "grid": True},
                           timeout=30).get("structuredContent") or {}
        report(isinstance(read.get("ocr"), list),
               "MCP [MCP-117] ocr: true answers an ocr array (%r)" % (read.get("ocr"),))
        report((read.get("image") or [0, 0]) == image,
               "MCP [MCP-117] grid: true keeps the PNG's pixel size (%s, was %s)"
               % (read.get("image"), image))
        rows = [w for w in client.text("list_windows").get("windows") or [] if w.get("id") == window]
        row = rows[0] if rows else {}
        report(row.get("size") == second.get("size") and "width" not in row,
               "MCP [MCP-50] list_windows' size is the screenshot's size (%s)" % row.get("size"))
        report(row.get("state") == "live" and isinstance((row.get("frame") or {}).get("seq"), int),
               "MCP [MCP-20] list_windows' row carries state and frame")
        report(row.get("label") == "Settings" and isinstance(row.get("title"), str),
               "MCP [MCP-50] list_windows' row carries the app's label and the phone's task title (%r/%r)"
               % (row.get("label"), row.get("title")))

        # [MCP-60, MCP-61] #274: a window that is not moving. The phone says
        # `window.still` once a second instead of sending frames (PHONE-21), and
        # a key request reaches no input frame to encode. The call must answer
        # the frame the window shows, marked still, with its real age, at once.
        mode(args, "still")
        stilled = wait_event(args.events,
                              lambda e: e.get("ev") == "still" and e.get("stream") == window,
                              15, "a still report")
        report(bool(stilled), "MCP [MCP-60] the still window reports window.still")
        called = time.time()
        shot = screenshot(client, window)
        done = time.time()
        log = events(args.events)
        report((shot.get("frame") or {}).get("still") is True,
               "MCP [MCP-61] a still window's screenshot answers the shown frame with "
               "frame.still: true (%s)" % (shot.get("frame") or {}).get("still"))
        frame = shot.get("frame") or {}
        report(isinstance(frame.get("seq"), int) and (frame.get("ageMs") or 0) >= 0,
               "MCP [MCP-60] the still answer carries that frame's own seq and age "
               "(%s, %s ms)" % (frame.get("seq"), frame.get("ageMs")))
        report(done - called < 2,
               "MCP [MCP-61] the still answer comes at once, not at the bound (%.2f s)"
               % (done - called))
        report(len(stills(log, window, since=called - 1)) > 0,
               "MCP [MCP-60] the phone kept saying the window is still")
        # The picture moves again: once a frame newer than the still answer is
        # on the display, the phone's still no longer vouches for anything, and
        # the next screenshot is a keyframe with no flag.
        mode(args)
        frozen = (shot.get("frame") or {}).get("seq") or 0
        deadline = time.time() + 15
        newest = frozen
        while time.time() < deadline and newest <= frozen:
            rows = [w for w in client.text("list_windows").get("windows") or []
                    if w.get("id") == window]
            newest = ((rows[0].get("frame") or {}).get("seq") if rows else 0) or 0
            if newest <= frozen:
                time.sleep(0.2)
        report(newest > frozen, "MCP [MCP-60] the window's picture moves again (seq %s)"
               % newest)
        moving = screenshot(client, window)
        report((moving.get("frame") or {}).get("still") is None
               and isinstance((moving.get("frame") or {}).get("seq"), int),
               "MCP [MCP-61] a window that moves again answers a keyframe, no still flag (%s)"
               % (moving.get("frame") or {}).get("still"))
        # The hold runs to 15 s after the last call on the window: this one.
        held_from = time.time()

        # [MCP-22] A minimised window: the call resumes it, and it pauses again
        # by WIN's rule 15 s after the call.
        if not args.control:
            report(False, "MCP [MCP-22] the suite needs --control for the pause setup")
            return
        # The second screenshot holds the window (list_windows names none):
        # minimised now, it stays live until the hold ends, then pauses.
        last_call = held_from
        answer = control(args.control, "open --minimize-stream %d:0" % window)
        report(answer == "ok", "MCP [MCP-22] setup: minimise the window (%s)" % answer)
        paused = wait_event(args.events, lambda e: e.get("ev") == "rx" and isinstance(e.get("msg"), dict)
                            and e["msg"].get("t") == "window.pause"
                            and e["msg"].get("stream") == window
                            and e.get("ts", 0) >= last_call, 25, "window.pause")
        report(paused.get("ts", 0) - last_call >= 14,
               "MCP [MCP-22] a window minimised during the hold pauses only when it ends (%.1f s)"
               % (paused.get("ts", 0) - last_call))
        time.sleep(1)
        called = time.time()
        shot = screenshot(client, window)
        done = time.time()
        log = events(args.events)
        resumes = rx(log, "window.resume", window, since=paused.get("ts", 0))
        keyframes = rx(log, "window.keyframe", window, since=called - 0.5)
        report(bool(resumes) and bool(keyframes) and resumes[0]["ts"] <= keyframes[0]["ts"],
               "MCP [MCP-22] the call resumes the paused window before its keyframe")
        report(shot.get("state") == "live",
               "MCP [MCP-22] the held window's screenshot says state live (%s)" % shot.get("state"))
        early = rx(events(args.events), "window.pause", window, since=done)
        repaused = None
        deadline = done + 20
        while time.time() < deadline and repaused is None:
            later = rx(events(args.events), "window.pause", window, since=done)
            repaused = later[0] if later else None
            time.sleep(0.2)
        held = (repaused["ts"] - done) if repaused else None
        report(not early and repaused is not None and 14 <= held <= 20,
               "MCP [MCP-22] the window pauses again 15 s after the call (%s s)"
               % (None if held is None else round(held, 1)))
        client.text("close_window", {"window": window})
    finally:
        # The mode file outlives this suite: clear it even when a check above
        # stopped early, so a later suite never sees a still phone.
        mode(args)
        client.close()
