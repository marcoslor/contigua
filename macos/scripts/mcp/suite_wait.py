#!/usr/bin/env python3
"""MCP wait e2e suite (docs/specs/mcp.md MCP-96, MCP-97, MCP-111, MCP-112; plan T11).

`wait` is a clock (`ms`), a condition (`text`, `id` or `any`) or the settle
(`settle: true`). The fake phone's settle is slowed to 1200 ms through its mode
file (`slow-settle`). Run it through driver.py (`--suite wait`).
"""

import json
import time

from common import MCP, report
from suite_act import live, mode, open_window


def call(client, arguments):
    started = time.monotonic()
    reply = client.tool("wait", arguments, timeout=40)
    return reply, time.monotonic() - started


def suite(args):
    client = MCP(args.shim, args.profile)
    try:
        client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                      "clientInfo": {"name": "suite-wait", "version": "1"}})
        client.notify("notifications/initialized")
        mode(args)
        window = open_window(client)
        report(live(client, window), "MCP [MCP-96] setup: the wait window is live")

        # [MCP-96] A plain clock.
        reply, elapsed = call(client, {"window": window, "ms": 1000})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and 1.0 <= elapsed <= 1.5 and "until" not in answer
               and (answer.get("waitedMs") or 0) >= 1000,
               "[MCP-96] MCP wait ms 1000 returns in %.2f s (%s)" % (elapsed, answer.get("waitedMs")))

        # [MCP-97] Text already on screen: met, with the Continue button's ref.
        reply, elapsed = call(client, {"window": window, "text": "Continue", "timeoutMs": 3000,
                                       "observe": "tree"})
        answer = reply.get("structuredContent") or {}
        # The Continue row of the wait's own read: a ref names its read's snapshot.
        tree = answer.get("tree") or {}
        button = next((n for n in tree.get("nodes") or [] if n.get("text") == "Continue"), {})
        match = answer.get("match") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and button.get("ref") is not None and match.get("ref") == button.get("ref"),
               "[MCP-97] MCP wait text Continue is met at its ref (%s vs %s)"
               % (match.get("ref"), button.get("ref")))

        # [MCP-97] Text that never shows: timeout, not an error, inside the bound.
        reply, elapsed = call(client, {"window": window, "text": "No such words", "timeoutMs": 1500})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "timeout" and elapsed < 4.5,
               "[MCP-97] MCP wait text that never shows times out in %.2f s (%s)"
               % (elapsed, answer.get("until")))

        # [MCP-111] The settle, slowed to 1200 ms.
        mode(args, "slow-settle")
        reply, elapsed = call(client, {"window": window, "settle": True})
        mode(args)
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and (answer.get("waitedMs") or 0) >= 1200,
               "[MCP-111] MCP wait settle is met after the phone settles (%s)" % json.dumps(
                   {k: answer.get(k) for k in ("until", "waitedMs", "reason")}))

        # [MCP-112] A view id matches as a substring, and the match names it.
        reply, elapsed = call(client, {"window": window, "id": "contin", "timeoutMs": 3000,
                                       "observe": "tree"})
        answer = reply.get("structuredContent") or {}
        tree = answer.get("tree") or {}
        button = next((n for n in tree.get("nodes") or [] if n.get("text") == "Continue"), {})
        match = answer.get("match") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and match.get("id") == "continue" and match.get("ref") == button.get("ref"),
               "[MCP-112] MCP wait id contin is met at the continue view id (%s)"
               % match.get("id"))

        # [MCP-112] any: the lowest matching index wins.
        reply, elapsed = call(client, {"window": window, "timeoutMs": 3000,
                                       "any": [{"id": "continue"}, {"text": "Continue"}]})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and answer.get("matchedIndex") == 0,
               "[MCP-112] MCP wait any takes the first matching index (%s)"
               % answer.get("matchedIndex"))

        # [MCP-112] any: a later condition matches and names its index.
        reply, elapsed = call(client, {"window": window, "timeoutMs": 3000,
                                       "any": [{"text": "No such words"}, {"id": "continue"}]})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and answer.get("matchedIndex") == 1,
               "[MCP-112] MCP wait any takes a later matching index (%s)"
               % answer.get("matchedIndex"))

        # [MCP-112] any with gone: met with no match.
        reply, elapsed = call(client, {"window": window, "timeoutMs": 3000,
                                       "any": [{"id": "no-such-view", "gone": True}]})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "met"
               and answer.get("matchedIndex") == 0 and "match" not in answer,
               "[MCP-112] MCP wait any gone is met without a match")

        # [MCP-112] id with gone on a view that stays: timeout, not an error.
        reply, elapsed = call(client, {"window": window, "id": "continue", "gone": True,
                                       "timeoutMs": 1500})
        answer = reply.get("structuredContent") or {}
        report(not reply.get("isError") and answer.get("until") == "timeout"
               and "match" not in answer,
               "[MCP-112] MCP wait id gone times out while the view stays (%s)"
               % answer.get("until"))
    finally:
        client.close()
