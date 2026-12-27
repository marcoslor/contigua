#!/usr/bin/env python3
"""MCP read-less e2e suite (docs/specs/mcp.md MCP-34, MCP-74, MCP-75, MCP-82,
MCP-104, MCP-106; plan T9, #170).

`list_apps` with a query, `ui_tree`'s text view and `find` over the fake
phone's fixed tree: a Continue button, a password field, a search field
showing its hint, and a list with three rows on screen and five below it.
Run it through driver.py (`--suite read`).
"""

import json
import time

from common import MCP, events, report
from suite_act import mode, open_window


def by_text(tree, text):
    return next((n for n in tree.get("nodes") or [] if n.get("text") == text), None)


def tree_reads(path, stream):
    """How many nodes each of the fake phone's ui.tree answers held, in order."""
    return [e.get("nodes") for e in events(path)
            if e.get("ev") == "ui.tree" and e.get("stream") == stream]


def suite(args):
    client = MCP(args.shim, args.profile)
    try:
        client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                      "clientInfo": {"name": "suite-read", "version": "1"}})
        client.notify("notifications/initialized")
        mode(args)
        window = open_window(client)
        time.sleep(1.0)

        # [MCP-34] A query keeps the matches; without one, every app.
        every = client.text("list_apps")
        sett = client.text("list_apps", {"query": "sett"})
        labels = [a.get("label") for a in sett.get("apps") or []]
        report(labels == ["Settings"] and sett.get("total") == 1,
               "[MCP-34] MCP list_apps {query: sett} answers Settings alone, total 1 (%s, %s)"
               % (labels, sett.get("total")))
        folded = client.text("list_apps", {"query": "SÉTT"})
        report([a.get("label") for a in folded.get("apps") or []] == ["Settings"],
               "[MCP-34] MCP list_apps ignores case and accents in query")
        one = client.text("list_apps", {"limit": 1})
        report(len(every.get("apps") or []) > 1 and every.get("total") == len(every["apps"])
               and len(one.get("apps") or []) == 1 and one.get("total") == every.get("total"),
               "[MCP-34] MCP list_apps without query answers every app and total; limit caps the rows only")

        # [MCP-74] [MCP-104] [MCP-106] The text view names what the tree holds.
        plain = client.text("ui_tree", {"window": window, "format": "tree"})
        button = by_text(plain, "Continue") or {}
        lists = [n for n in plain.get("nodes") or [] if n.get("scroll")]
        listing = lists[0] if lists else {}
        view = client.text("ui_tree", {"window": window, "format": "text"})
        text = view.get("text") or ""
        report(view.get("format") == "text" and "nodes" not in view
               and ("Continue [%s Button]" % button.get("ref")) in text.split("\n"),
               "[MCP-74] MCP ui_tree {format: text} has the line Continue [%s Button]" % button.get("ref"))
        report("Search (hint) [e9 EditText edit focus]" in text.split("\n")
               and "[e3 EditText edit pwd]" in text.split("\n"),
               "[MCP-104] MCP the text view reads a shown hint as a hint, and a password field with no text")
        hidden = listing.get("hidden") or [0, 0]
        line = "[%s RecyclerView scroll, %d before, %d after]" % (listing.get("ref"), hidden[0], hidden[1])
        report(hidden[1] > 0 and line in text.split("\n"),
               "[MCP-106] MCP the text view ends the list's line with its counts (%s)" % line)

        # [MCP-75] [MCP-106] find reaches a row below the display and names
        # the list to swipe; a plain read never asks for off-screen rows.
        reads_before = len(tree_reads(args.events, window))
        found = client.text("ui_tree", {"window": window, "find": "row 7", "format": "tree"})
        time.sleep(0.3)
        reads = tree_reads(args.events, window)[reads_before:]
        nodes = found.get("nodes") or []
        match = nodes[0] if len(nodes) == 1 else {}
        report(match.get("text") == "Row 7" and match.get("off") is True and "at" not in match
               and match.get("where") == "below"
               and match.get("in") == listing.get("ref") and found.get("matched") == 1
               and found.get("total") == len(plain.get("nodes") or []) + (plain.get("omitted") or 0),
               "[MCP-106] MCP ui_tree {find} answers an off-screen row off, with no at, where and in the list's ref (%s)"
               % {k: match.get(k) for k in ("ref", "off", "where", "in")})
        report(len(reads) == 1 and reads[0] == found.get("total")
               and reads[0] > len(plain.get("nodes") or []),
               "[MCP-106] MCP find reads the off-screen rows too (%s nodes, a plain read %d)"
               % (reads, len(plain.get("nodes") or [])))
        none = client.tool("ui_tree", {"window": window, "find": "nowhere at all", "format": "tree"})
        answer = none.get("structuredContent") or {}
        report(not none.get("isError") and answer.get("nodes") == [] and answer.get("matched") == 0,
               "[MCP-75] MCP ui_tree {find} with no match answers nodes [] and matched 0, not an error")

        # [MCP-116] root keeps one subtree, in the tree, the text view and find;
        # a root the read does not name is stale, and one that is no key is an
        # argument error.
        listing_ref = listing.get("ref")
        scoped = client.text("ui_tree", {"window": window, "root": listing_ref, "format": "tree"})
        scoped_refs = [n.get("ref") for n in scoped.get("nodes") or []]
        report(scoped_refs == [listing_ref, "e12", "e13", "e14"],
               "[MCP-116] MCP ui_tree {root} keeps the list and its rows only (%s)" % scoped_refs)
        scoped_view = client.text("ui_tree", {"window": window, "root": listing_ref, "format": "text"})
        scoped_lines = (scoped_view.get("text") or "").split("\n")
        report(len(scoped_lines) == 4 and scoped_lines[1] == "Row 1 [e12 TextView]"
               and not any("Continue" in line for line in scoped_lines),
               "[MCP-116] MCP ui_tree {root, format: text} reads the subtree only (%s)" % scoped_lines)
        inside = client.text("ui_tree", {"window": window, "root": listing_ref, "find": "row 3", "format": "tree"})
        # find reads the off-screen rows too (MCP-106), so the subtree's total
        # is its on-screen 4 rows plus the list's hidden ones.
        subtree_total = 4 + hidden[0] + hidden[1]
        report([n.get("ref") for n in inside.get("nodes") or []] == ["e14"]
               and inside.get("matched") == 1 and inside.get("total") == subtree_total,
               "[MCP-116] MCP ui_tree {root, find} searches only the subtree and counts it")
        outside = client.text("ui_tree", {"window": window, "root": listing_ref, "find": "continue", "format": "tree"})
        report(outside.get("nodes") == [] and outside.get("matched") == 0
               and outside.get("total") == subtree_total,
               "[MCP-116] MCP ui_tree {root, find} never reaches a row outside the subtree")
        missing_root = client.tool("ui_tree", {"window": window, "root": "e999", "format": "tree"})
        failure = json.loads(((missing_root.get("content") or [{}])[0].get("text")) or "{}").get("error") or {}
        report(missing_root.get("isError") and failure.get("code") == "stale_ref"
               and "e999" in (failure.get("message") or "")
               and "window %d" % window in (failure.get("message") or "")
               and "snapshot" in (failure.get("message") or ""),
               "[MCP-116] MCP ui_tree {root} on a ref the read does not name fails stale_ref")
        try:
            client.text("ui_tree", {"window": window, "root": "s1e5"})
            report(False, "MCP ui_tree by a root that is no key must fail")
        except RuntimeError as error:
            report("-32602" in str(error) and "root must look like e12" in str(error),
                   "[MCP-116] MCP ui_tree {root} that is no key fails -32602")

        # [MCP-116] A partly clipped row says clipped; a whole one does not, and
        # the text view prints the state.
        mode(args, "clipped-tree")
        marked = client.text("ui_tree", {"window": window, "format": "tree"})
        marked_view = client.text("ui_tree", {"window": window, "format": "text"})
        mode(args)
        clipped = [n for n in marked.get("nodes") or [] if n.get("clipped")]
        whole = by_text(marked, "Continue") or {}
        report(len(clipped) == 1 and clipped[0].get("text") == "Clipped row"
               and not whole.get("clipped")
               and "Clipped row [e40 TextView clipped]" in (marked_view.get("text") or "").split("\n"),
               "[MCP-116] MCP ui_tree marks a partly clipped row clipped, and the text view says so")

        # [MCP-82] observe: "text" answers the text view in place of the tree.
        waited = client.text("wait", {"window": window, "ms": 50, "observe": "text"})
        report("tree" not in waited
               and ("Continue [%s Button]" % button.get("ref")) in (waited.get("text") or "").split("\n"),
               "[MCP-82] MCP wait {observe: text} carries the text view, not the tree")

        # [MCP-34] An unknown app points at list_apps' query.
        missing = client.tool("open_app", {"app": "zz no such app"})
        report(missing.get("isError")
               and "Call list_apps with a query to find it." in (missing.get("content") or [{}])[0].get("text", ""),
               "[MCP-34] MCP open_app on an unknown app says to call list_apps with a query")
    finally:
        mode(args)
        client.close()
