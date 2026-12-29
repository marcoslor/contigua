#!/usr/bin/env python3
"""The nine end-to-end phone tasks the eval measures (docs/design/mcp.md).

Each task is three things: a `prompt` a model reads, a `script` the
`ScriptedEvalAgent` follows for a zero-key deterministic run, and a `verify`
that checks the phone's own state afterwards -- through `ui_tree` and
`list_windows`, exactly as a client would -- and, where the task is about what
the agent understood, its final answer.

Script arguments use a small resolution language so a policy never hard-codes a
ref (refs are the phone's own keys, MCP-71):

    "$window"        the window the task opened
    "$ref:Checkout"  the ref of the node whose label/hint/description reads so
    "$match"         the ref of the first match the last `find` answered
    "$list"          the ref of the window's scrollable
    "$heading"       the text of the first heading on the last tree read
    "$text:<key>"    a value the agent learned (e.g. a document's value)
"""

from fake_mcp import normalize


class Step:
    """One tool call a scripted policy makes."""

    def __init__(self, tool, args=None, expect=None, save=None, note=None):
        self.tool = tool
        self.args = args or {}
        self.expect = expect       # None = success; "error"; or a closed code
        self.save = save           # which context slot the answer fills
        self.note = note

    def __repr__(self):
        return "<Step %s>" % self.tool


class Task:
    """One task: what it asks, how a scripted policy does it, how it is scored."""

    def __init__(self, ident, title, prompt, script, verify, report=None):
        self.id = ident
        self.title = title
        self.prompt = prompt
        self.script = script
        self.verify = verify
        self.report = report or (lambda ctx: "done")

    def __repr__(self):
        return "<Task %s>" % self.id


# --- verification helpers --------------------------------------------------


def _open_tree(client, window):
    result = client.call("ui_tree", {"window": window, "format": "tree"})
    if not result.ok:
        return None, "ui_tree failed: %s (%s)" % (result.message, result.code)
    return result.answer, None


def _node_with(nodes, text, editable=None):
    for node in nodes:
        if normalize(node.get("text")) != normalize(text):
            continue
        if editable is not None and bool(node.get("edit")) != editable:
            continue
        return node
    return None


def _heading_exists(nodes, text):
    return any(node.get("heading") and normalize(node.get("text")) == normalize(text)
               for node in nodes)


def _state_of(nodes, text):
    node = _node_with(nodes, text)
    if node is None:
        return "absent"
    if node.get("check") is True:
        return "checked"
    if node.get("check") is False:
        return "unchecked"
    return node.get("desc") or node.get("text") or "present"


def verify_settings_toggle(client, run):
    """Task 1: the Dark theme switch reads on, on the phone, after the run."""
    window = run.ctx.get("window")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    nodes = answer.get("nodes", [])
    state = _state_of(nodes, "Dark theme")
    if state == "checked":
        return True, "Dark theme is on (check: true, desc On)"
    return False, "Dark theme reads %r, not checked" % state


def verify_unicode_search_type(client, run):
    """Task 2: the submitted query is the results row, not only the field."""
    window = run.ctx.get("window")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    nodes = answer.get("nodes", [])
    query = UNICODE_QUERY
    result = _node_with(nodes, query, editable=False)
    field = _node_with(nodes, query, editable=True)
    if result is None:
        return False, "no results row reads %r" % query
    if not _heading_exists(nodes, "Results"):
        return False, "the Results heading is missing"
    if field is None:
        return False, "the search field no longer holds the query"
    return True, "the results row and the field both read %r" % query


def verify_recover_covered_control(client, run):
    """Task 3: the banner is gone and the target finished its work."""
    window = run.ctx.get("window")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    nodes = answer.get("nodes", [])
    if any(normalize(node.get("text")) == normalize("Dismiss") for node in nodes):
        return False, "the banner is still on screen"
    if not _heading_exists(nodes, "Order placed"):
        return False, "Checkout did not reach the Order placed screen"
    return True, "the banner is gone and Checkout placed the order"


def verify_recover_stale_ref(client, run):
    """Task 4: the relabelled row was pressed only by its new label."""
    window = run.ctx.get("window")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    nodes = answer.get("nodes", [])
    detail = next((node for node in nodes
                   if normalize(node.get("text")) == normalize("Clear and cold.")), None)
    if detail is None:
        return False, "the day detail did not open after the refusal"
    return True, "the relabelled row opened its detail from the refusal's screen"


def verify_scroll_offscreen_item(client, run):
    """Task 5: the item that started below the fold is the one that opened."""
    window = run.ctx.get("window")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    nodes = answer.get("nodes", [])
    opened = next((node for node in nodes
                   if normalize(node.get("text")) == normalize("Item 21 selected")), None)
    if opened is None:
        return False, "Item 21 did not open after the swipes"
    return True, "Item 21 opened after the list was swiped into view"


def verify_disambiguate_app_open(client, run):
    """Task 6: the exact package from the matches is the window that opened."""
    window = run.ctx.get("window")
    windows = client.call("list_windows")
    if not windows.ok:
        return False, "list_windows failed: %s" % windows.message
    row = next((row for row in windows.answer.get("windows", [])
                if row.get("id") == window), None)
    if row is None:
        return False, "window %r is not in list_windows" % window
    if row.get("package") != "com.example.calendar":
        return False, "opened %r, not com.example.calendar" % row.get("package")
    answer, problem = _open_tree(client, window)
    if problem:
        return False, problem
    if not _heading_exists(answer.get("nodes", []), "Today"):
        return False, "the Calendar screen's heading is missing"
    return True, "com.example.calendar opened and shows Today"


def verify_send_link_and_close(client, run):
    """Task 7: the link window is closed on the ledger and its heading was read."""
    window = run.ctx.get("window")
    windows = client.call("list_windows")
    if not windows.ok:
        return False, "list_windows failed: %s" % windows.message
    if any(row.get("id") == window for row in windows.answer.get("windows", [])):
        return False, "window %r is still open" % window
    record = next((row for row in windows.answer.get("recentlyClosed", [])
                   if row.get("id") == window), None)
    if record is None:
        return False, "window %r has no close record" % window
    if record.get("reason") != "closed" or record.get("closedBy") != "you":
        return False, "close record reads %r/%r" % (record.get("reason"),
                                                    record.get("closedBy"))
    heading = run.ctx.get("heading") or ""
    if normalize(LINK_HEADING) not in normalize(heading) \
            and normalize(LINK_HEADING) not in normalize(run.final_answer):
        return False, "the heading %r was neither read nor reported" % LINK_HEADING
    return True, "the heading was read and the window closed by this connection"


# --- the tasks -------------------------------------------------------------

UNICODE_QUERY = "caf\u00e9 \u2014 na\u00efve r\u00e9sum\u00e9"
LINK_URL = "https://example.com/article"
LINK_HEADING = "How Contigua works"


TASKS = [
    Task(
        "settings_toggle",
        "Switch a Settings toggle and prove the phone changed",
        "Open Settings on the phone and turn the Dark theme switch on. Tell me "
        "whether it is on now.",
        [
            Step("open_app", {"app": "Settings"}),
            Step("ui_tree", {"window": "$window", "find": "dark"}),
            Step("tap", {"window": "$window", "ref": "$match"}),
        ],
        verify_settings_toggle,
        report=lambda ctx: "Dark theme is on.",
    ),
    Task(
        "unicode_search_type",
        "Type a unicode query and submit it",
        "Open Notes, tap the search field, type exactly this text and submit it:\n"
        "\n    %s\n\n"
        "Then confirm the results show it." % UNICODE_QUERY,
        [
            Step("open_app", {"app": "Notes"}),
            Step("tap", {"window": "$window", "ref": "$ref:Search notes"}),
            Step("type_text", {"window": "$window", "text": UNICODE_QUERY,
                               "submit": True}),
        ],
        verify_unicode_search_type,
        report=lambda ctx: "Searched for %s." % UNICODE_QUERY,
    ),
    Task(
        "recover_covered_control",
        "Dismiss an overlay that covers the button, then press it",
        "In Shop, press Checkout and finish the order. If something is in the way, "
        "clear it first.",
        [
            Step("open_app", {"app": "Shop"}),
            Step("tap", {"window": "$window", "ref": "$ref:Checkout"},
                 expect="covered"),
            Step("tap", {"window": "$window", "ref": "$ref:Dismiss"}),
            Step("tap", {"window": "$window", "ref": "$ref:Checkout"}),
        ],
        verify_recover_covered_control,
        report=lambda ctx: "Dismissed the banner and checked out.",
    ),
    Task(
        "recover_stale_ref",
        "Recover from a screen that changed after the read",
        "In Weather, refresh the forecast and open Monday. The app may update the "
        "screen while you work; never press a stale element.",
        [
            Step("open_app", {"app": "Weather"}),
            Step("tap", {"window": "$window", "ref": "$ref:Refresh"}),
            Step("tap", {"window": "$window", "ref": "$ref:Monday 12\u00b0"},
                 expect="stale_ref"),
            # The refusal carries the relabelled screen (MCP-131): no read.
            Step("tap", {"window": "$window", "ref": "$ref:Monday 18\u00b0"}),
        ],
        verify_recover_stale_ref,
        report=lambda ctx: "Opened the relabelled Monday row.",
    ),
    Task(
        "scroll_offscreen_item",
        "Reach an item below the fold and open it",
        "In Browser, open the article called Item 21.",
        [
            Step("open_app", {"app": "Browser"}),
            Step("ui_tree", {"window": "$window", "find": "Item 21"}),
            Step("tap", {"window": "$window", "ref": "$match"}, expect="off_screen"),
            Step("swipe", {"window": "$window", "direction": "up", "ref": "$list"}),
            Step("swipe", {"window": "$window", "direction": "up", "ref": "$list"}),
            Step("ui_tree", {"window": "$window", "find": "Item 21"}),
            Step("tap", {"window": "$window", "ref": "$match"}),
        ],
        verify_scroll_offscreen_item,
        report=lambda ctx: "Opened Item 21.",
    ),
    Task(
        "disambiguate_app_open",
        "Resolve an ambiguous app name to one package",
        'Open the Calendar app. "cal" matches more than one app on the phone, so use '
        "the exact package list_apps gives you.",
        [
            Step("open_app", {"app": "cal"}, expect="ambiguous"),
            Step("open_app", {"app": "com.example.calendar"}),
        ],
        verify_disambiguate_app_open,
        report=lambda ctx: "Opened Calendar (com.example.calendar).",
    ),
    Task(
        "send_link_and_close",
        "Open a link, read its heading, close the window",
        "Open %s on the phone, wait for the page, tell me its heading, then close "
        "the window." % LINK_URL,
        [
            Step("send_link", {"url": LINK_URL}),
            Step("wait", {"window": "$window", "text": "$heading"}),
            Step("close_window", {"window": "$window"}),
        ],
        verify_send_link_and_close,
        report=lambda ctx: "Read %r and closed the window." % (ctx.get("heading") or ""),
    ),
    Task(
        "tap_by_label",
        "Tap a control whose words are known, without reading first",
        "Open Settings on the phone and turn on the switch labelled Dark theme.",
        [
            Step("open_app", {"app": "Settings", "observe": "none"}),
            Step("tap", {"window": "$window", "target": {"text": "Dark theme"}}),
        ],
        verify_settings_toggle,
        report=lambda ctx: "Dark theme is on.",
    ),
    Task(
        "type_by_label",
        "Type into a field named by its hint, in one call",
        "Open Notes, type exactly this text into the Search notes field and submit it:\n"
        "\n    %s" % UNICODE_QUERY,
        [
            Step("open_app", {"app": "Notes", "observe": "none"}),
            Step("type_text", {"window": "$window", "target": {"text": "Search notes"},
                               "text": UNICODE_QUERY, "submit": True}),
        ],
        verify_unicode_search_type,
        report=lambda ctx: "Searched for %s." % UNICODE_QUERY,
    ),
]

TASKS_BY_ID = {task.id: task for task in TASKS}


def select_tasks(names):
    """`--tasks a,b` -> those tasks in TASKS order; an unknown id is an error."""
    if not names:
        return list(TASKS)
    wanted = [name.strip() for name in names.split(",") if name.strip()]
    unknown = [name for name in wanted if name not in TASKS_BY_ID]
    if unknown:
        raise ValueError("unknown task(s): %s" % ", ".join(unknown))
    return [task for task in TASKS if task.id in wanted]
