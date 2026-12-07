#!/usr/bin/env python3
"""MCP hand-over e2e suite (docs/specs/mcp.md MCP-126).

Client A hands a Settings window to the person with `ask_person`; while the
person has it, client B's `ui_tree` and `tap` on it answer `person_has_it`, and
the fake phone sees no `ui.tree` and no input for that window. The person's Done
(the strip's real button, through the debug-control folder) ends it and A's
call answers `done`. Run it through driver.py (`--suite handover`).
"""

import json
import time

from common import MCP, events, report
from suite_act import live, open_window
from suite_windows import control, error_of

REASON = "Log in with your account, then press Done."


def started(client, window, seconds=10):
    """Polls until a call on `window` answers person_has_it: the hand-over is on."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        # A clock wait with no observe reads nothing and sends nothing to the phone.
        probe = client.tool("wait", {"window": window, "ms": 1, "observe": "none"})
        if error_of(probe).get("code") == "person_has_it":
            return True
        time.sleep(0.1)
    return False


def for_window(window, start, path):
    """What the fake phone received for `window` from event `start` on."""
    out = []
    for event in events(path)[start:]:
        if event.get("ev") == "input" and event.get("stream") == window:
            out.append("input:%s" % event.get("kind"))
        msg = event.get("msg") if event.get("ev") == "rx" else None
        if isinstance(msg, dict) and msg.get("stream") == window and msg.get("t", "").startswith("ui."):
            out.append(msg["t"])
    return out


def suite(args):
    a = MCP(args.shim, args.profile)
    b = MCP(args.shim, args.profile)
    try:
        for client in (a, b):
            client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                          "clientInfo": {"name": "suite-handover", "version": "1"}})
            client.notify("notifications/initialized")
        window = open_window(a)
        report(live(a, window), "MCP [MCP-126] setup: the hand-over window is live")
        # A read before the hand-over reaches the phone: the log can see one.
        a.text("ui_tree", {"window": window})

        # A's ask_person waits; its reply is read at the end.
        a.next_id += 1
        ask_id = a.next_id
        a._write({"jsonrpc": "2.0", "id": ask_id, "method": "tools/call",
                  "params": {"name": "ask_person", "arguments": {"window": window, "reason": REASON}}})
        on = started(b, window)
        report(on, "[MCP-126] MCP ask_person hands the window to the person (another call on it is refused)")
        start = len(events(args.events))

        tree = b.tool("ui_tree", {"window": window})
        report(tree.get("isError") and error_of(tree).get("code") == "person_has_it",
               "[MCP-126] MCP ui_tree during a hand-over answers person_has_it (%r)" % (error_of(tree),))
        tap = b.tool("tap", {"window": window, "x": 0.5, "y": 0.5})
        report(tap.get("isError") and error_of(tap).get("code") == "person_has_it",
               "[MCP-126] MCP tap during a hand-over answers person_has_it (%r)" % (error_of(tap),))
        time.sleep(0.8)  # let anything sent land in the log
        seen = for_window(window, start, args.events)
        report(on and not seen,
               "[MCP-126] MCP the fake phone saw no ui.tree and no input during the hand-over (%r)" % (seen,))

        # The person's Done ends it; A's call answers done.
        answer = control(args.control, "handoverdone %d" % window) if args.control else "no control folder"
        report(answer == "ok", "[MCP-126] MCP the person's Done (%r)" % answer)
        line = a.proc.stdout.readline() if answer == "ok" else ""
        reply = json.loads(line) if line else {}
        result = (reply.get("result") or {}).get("structuredContent") or {}
        report(reply.get("id") == ask_id and result.get("answer") == "done",
               "[MCP-126] MCP ask_person answers done after Done (%r)" % (result,))
        after = b.tool("ui_tree", {"window": window})
        report(not after.get("isError"), "[MCP-126] MCP after Done the agent reads the window again")
        b.text("close_window", {"window": window})
    finally:
        a.close()
        b.close()
