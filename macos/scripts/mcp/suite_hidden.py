#!/usr/bin/env python3
"""MCP hidden windows e2e suite (docs/specs/mcp.md MCP-127).

`open_app` with `hidden: true` opens a window that streams but is not put on
screen: the fake phone gets one `window.open`, a `screenshot` of the window
answers a PNG, and once the agent hold ends (15 s after the last call on the
window, MCP-22) the Mac sends `window.pause`, since a hidden window counts as
fully covered (WIN-18); `list_windows` then says it is paused. That the window
is never on screen or key is proved in K2 (HiddenAgentWindowTests). Run it
through driver.py (`--suite hidden`), or alone as the e2e check `mcp-hidden`.
"""

import json
import time

from common import MCP, events, report

PACKAGE = "com.google.android.apps.maps"


def rx(log, kind, stream, since=0.0):
    return [e for e in log if e.get("ev") == "rx" and isinstance(e.get("msg"), dict)
            and e["msg"].get("t") == kind and e["msg"].get("stream") == stream
            and e.get("ts", 0) >= since]


def wait_for_apps(client, package):
    deadline = time.time() + 30
    while time.time() < deadline:
        apps = (client.tool("list_apps").get("structuredContent") or {}).get("apps") or []
        if any(a.get("package") == package for a in apps):
            return True
        time.sleep(0.5)
    return False


def screenshot(client, window):
    """The screenshot's reply, retried only while the window is still opening."""
    reply = {}
    for _ in range(20):
        reply = client.tool("screenshot", {"window": window}, timeout=30)
        if not reply.get("isError"):
            return reply
        text = (reply.get("content") or [{}])[0].get("text") or "{}"
        try:
            error = json.loads(text).get("error") or {}
        except ValueError:
            error = {}
        if error.get("code") != "not_ready" and error.get("state") != "opening":
            return reply
        time.sleep(0.25)
    return reply


def suite(args):
    client = MCP(args.shim, args.profile)
    window = None
    try:
        client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                      "clientInfo": {"name": "suite-hidden", "version": "1"}})
        client.notify("notifications/initialized")
        report(wait_for_apps(client, PACKAGE), "MCP [MCP-127] setup: the phone lists Maps")
        # An earlier suite may have left Maps open: the hidden open must be new.
        for row in client.text("list_windows").get("windows") or []:
            if row.get("package") == PACKAGE:
                client.tool("close_window", {"window": row.get("id"), "force": True})
        time.sleep(0.5)

        started = time.time()
        opened = client.tool("open_app", {"app": PACKAGE, "hidden": True, "observe": "none"}, timeout=30)
        body = opened.get("structuredContent") or {}
        window = body.get("window")
        report(not opened.get("isError") and body.get("opened") == "new" and isinstance(window, int),
               "[MCP-127] MCP a hidden open_app answers a new window (%r)"
               % {k: body.get(k) for k in ("window", "opened", "state")})
        opens = rx(events(args.events), "window.open", window, since=started - 0.5)
        report(len(opens) == 1, "[MCP-127] MCP a hidden open_app sends one window.open (%d)" % len(opens))

        shot = screenshot(client, window)
        done = time.time()
        images = [c for c in shot.get("content") or [] if c.get("type") == "image"]
        report(not shot.get("isError") and len(images) == 1,
               "[MCP-127] MCP a screenshot of the hidden window answers a PNG (%s)"
               % ("image" if images else (shot.get("content") or [{}])[0].get("text")))
        keyframes = rx(events(args.events), "window.keyframe", window, since=started)
        report(bool(keyframes), "[MCP-127] MCP the screenshot asked the hidden window for a keyframe")

        # The hold runs from each call's start to 15 s after its end: no pause
        # before, one pause after.
        paused = None
        deadline = done + 22
        while time.time() < deadline and paused is None:
            later = rx(events(args.events), "window.pause", window, since=started)
            paused = later[0] if later else None
            time.sleep(0.2)
        held = (paused["ts"] - done) if paused else None
        report(paused is not None and 14 <= held <= 20,
               "[MCP-127] MCP window.pause follows once the hold ends (%s s after the last call)"
               % (None if held is None else round(held, 1)))
        rows = client.text("list_windows").get("windows") or []
        state = next((r.get("state") for r in rows if r.get("id") == window), None)
        report(state == "paused", "[MCP-127] MCP list_windows says the hidden window is paused (%s)" % state)
    finally:
        if window is not None:
            client.tool("close_window", {"window": window})
        client.close()
