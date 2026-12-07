#!/usr/bin/env python3
"""MCP windows-ledger e2e suite (docs/specs/mcp.md MCP-53, MCP-124, plan T7).

Two shim clients share the phone: a window one opens and the other closes is
answered to the first as closed by `another_agent`, and a client that exits
takes the windows it opened with it, while a window the person opened stays.
Run it through driver.py (`--suite windows`).
"""

import json
import os
import time

from common import MCP, events, report


def open_settings(client):
    deadline = time.time() + 30
    while time.time() < deadline:
        apps = (client.tool("list_apps").get("structuredContent") or {}).get("apps") or []
        if any(a.get("package") == "com.android.settings" for a in apps):
            break
        time.sleep(0.5)
    last = None
    for _ in range(40):
        reply = client.tool("open_app", {"app": "com.android.settings"})
        if not reply.get("isError"):
            window = (reply.get("structuredContent") or {}).get("window")
            if window:
                return window
        last = (reply.get("content") or [{}])[0].get("text")
        time.sleep(0.25)
    raise RuntimeError("open_app gave no window (%s)" % last)


def control(directory, line, seq=[0]):
    """One debug-control command (DebugControl.swift); its one-line answer."""
    seq[0] += 1
    name = os.path.join(directory, "windows%d" % seq[0])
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


def persons_window(client, package):
    """The id of the window the person opened on `package`, once listed."""
    deadline = time.time() + 15
    while time.time() < deadline:
        for row in client.text("list_windows").get("windows") or []:
            if row.get("package") == package and row.get("openedBy") == "person":
                return row.get("id")
        time.sleep(0.25)
    return None


def error_of(reply):
    try:
        return json.loads(reply["content"][0]["text"]).get("error") or {}
    except (KeyError, IndexError, ValueError):
        return {}


def suite(args):
    a = MCP(args.shim, args.profile)
    b = MCP(args.shim, args.profile)
    try:
        for client in (a, b):
            client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                          "clientInfo": {"name": "suite-windows", "version": "1"}})
            client.notify("notifications/initialized")

        # [MCP-53] A opens, B closes: A sees why and by whom.
        window = open_settings(a)
        b.text("close_window", {"window": window})
        time.sleep(0.5)
        listing = a.text("list_windows")
        record = [r for r in listing.get("recentlyClosed") or [] if r.get("id") == window]
        report(bool(record) and record[0].get("closedBy") == "another_agent"
               and record[0].get("reason") == "closed",
               "[MCP-53] MCP a window another agent closed is in recentlyClosed with closedBy another_agent (%r)"
               % (record[:1],))
        reply = a.tool("tap", {"window": window, "x": 0.5, "y": 0.5})
        error = error_of(reply)
        closed = error.get("closed") or {}
        report(reply.get("isError") and error.get("code") == "no_window"
               and closed.get("reason") == "closed" and closed.get("closedBy") == "another_agent"
               and isinstance(closed.get("closedAgoMs"), int),
               "[MCP-53] MCP a tap on it fails no_window with that closed record (%r)" % (error,))
    finally:
        a.close()

    # [MCP-124] The person opens WhatsApp; A opens Settings and exits without
    # Keep. A's window closes with it (MCP-52's closed, by another_agent to B,
    # one window.close on the phone); the person's window stays open.
    persons = None
    if args.control:
        answer = control(args.control, "open --open com.whatsapp")
        report(answer == "ok", "[MCP-124] MCP the person's window opened through the Deck's path (%r)" % answer)
        persons = persons_window(b, "com.whatsapp")
    a = MCP(args.shim, args.profile)
    try:
        a.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                 "clientInfo": {"name": "suite-windows-a", "version": "1"}})
        a.notify("notifications/initialized")
        window = open_settings(a)
    finally:
        a.close()
    try:
        record, listing = [], {}
        deadline = time.time() + 10
        while time.time() < deadline:
            listing = b.text("list_windows")
            record = [r for r in listing.get("recentlyClosed") or [] if r.get("id") == window]
            if record:
                break
            time.sleep(0.25)
        still = [w for w in listing.get("windows") or [] if w.get("id") == window]
        report(not still and bool(record) and record[0].get("reason") == "closed"
               and record[0].get("closedBy") == "another_agent",
               "[MCP-124] MCP a window whose client exited closes: recentlyClosed closed by another_agent (%r)"
               % (record[:1] or still[:1],))
        closes = [e for e in events(args.events) if e.get("ev") == "rx" and isinstance(e.get("msg"), dict)
                  and e["msg"].get("t") == "window.close" and e["msg"].get("stream") == window]
        report(len(closes) == 1, "[MCP-124] MCP the phone saw one window.close for it (%d)" % len(closes))
        if args.control:
            kept = [w for w in listing.get("windows") or [] if w.get("id") == persons]
            report(persons is not None and bool(kept),
                   "[MCP-124] MCP the window the person opened stays open (%r)" % (persons,))
            if persons is not None:
                b.text("close_window", {"window": persons, "force": True})
    finally:
        b.close()
