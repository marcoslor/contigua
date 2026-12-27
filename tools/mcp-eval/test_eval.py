#!/usr/bin/env python3
"""Tests for the MCP behavioral eval (no phone, no key, no network).

    python3 -m unittest discover -s tools/mcp-eval -p 'test_*.py' -v

They cover the fake server's wire contract and its closed error codes, all
nine tasks end to end through the stdio client, accurate scoring of a failed
or truncated run, and the JSON/Markdown scorecards with their baseline deltas.
"""

import json
import os
import tempfile
import unittest
import urllib.request
import io
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock

import client as mcp_client
import fake_mcp
import providers
import run_eval
import tasks


def _stdio_client(timeout=30):
    return mcp_client.StdioClient(mcp_client.stdio_fake(), timeout=timeout)


def _inprocess_client():
    return mcp_client.InProcessClient(fake_mcp.FakeMCPServer())


def _open(client, app):
    result = client.call("open_app", {"app": app})
    if not result.ok:
        raise AssertionError("open_app %s failed: %s" % (app, result.message))
    return result.answer


def _node(client, window, label):
    answer = client.call("ui_tree", {"window": window, "find": label, "format": "tree"}).answer
    return answer["nodes"][0]


class FakeWireTest(unittest.TestCase):
    """What the fake answers on the wire, through the client's conversation."""

    def setUp(self):
        self.server = fake_mcp.FakeMCPServer()
        self.client = mcp_client.InProcessClient(self.server)
        self.handshake = self.client.initialize()
        self.tools = {tool["name"]: tool for tool in self.client.list_tools()}

    def test_initialize_answers_the_revision_and_contigua(self):
        self.assertEqual(self.handshake["protocolVersion"], "2025-06-18")
        self.assertIn("tools", self.handshake["capabilities"])
        self.assertEqual(self.handshake["serverInfo"]["name"], "Contigua")

    def test_tools_list_declares_every_tool_with_both_schemas(self):
        expected = {"phone_status", "list_apps", "open_app", "send_link", "send_file",
                    "list_windows", "close_window", "ask_person", "screenshot", "ui_tree",
                    "wait", "tap", "swipe", "type_text", "press_key"}
        self.assertEqual(set(self.tools), expected)
        for name, tool in self.tools.items():
            self.assertEqual(tool["inputSchema"]["type"], "object", name)
            self.assertFalse(tool["inputSchema"]["additionalProperties"], name)
            self.assertEqual(tool["outputSchema"]["type"], "object", name)
            self.assertTrue(tool["description"], name)

    def test_a_notification_gets_no_reply(self):
        self.assertIsNone(self.server.handle({"jsonrpc": "2.0",
                                              "method": "notifications/initialized"}))

    def test_unknown_tool_and_bad_arguments_are_invalid_params(self):
        unknown = self.server.handle({"jsonrpc": "2.0", "id": 9, "method": "tools/call",
                                      "params": {"name": "long_press",
                                                 "arguments": {}}})
        self.assertEqual(unknown["error"]["code"], -32602)
        extra = self.server.handle({"jsonrpc": "2.0", "id": 10, "method": "tools/call",
                                    "params": {"name": "ui_tree",
                                               "arguments": {"window": 1,
                                                             "nope": True}}})
        self.assertEqual(extra["error"]["code"], -32602)
        bad_ref = self.server.handle({"jsonrpc": "2.0", "id": 11,
                                      "method": "tools/call",
                                      "params": {"name": "tap",
                                                 "arguments": {"window": 1,
                                                               "ref": "x1"}}})
        self.assertEqual(bad_ref["error"]["code"], -32602)
        self.assertIn("ref must look like e12", bad_ref["error"]["message"])

    def test_ui_tree_answer_carries_freshness_size_and_rows(self):
        window = _open(self.client, "Settings")["window"]
        answer = self.client.call("ui_tree", {"window": window, "format": "tree"}).answer
        for key in ("window", "ok", "snapshot", "state", "frame", "size", "omitted",
                    "layers", "nodes"):
            self.assertIn(key, answer)
        self.assertEqual(answer["size"], [590, 1280])
        self.assertEqual(answer["state"], "live")
        self.assertIn("seq", answer["frame"])
        self.assertIn("ageMs", answer["frame"])
        rows = {row.get("text"): row for row in answer["nodes"]}
        self.assertIs(rows["Dark theme"]["check"], False)
        self.assertTrue(rows["Dark theme"]["click"])
        self.assertIn("at", rows["Dark theme"])
        # The text mirror is the same object serialised.
        result = self.client.call("ui_tree", {"window": window, "format": "tree"})
        self.assertEqual(json.loads(result.text), result.answer)

    def test_text_format_answers_a_text_view_and_no_nodes(self):
        window = _open(self.client, "Settings")["window"]
        answer = self.client.call("ui_tree",
                                  {"window": window, "format": "text"}).answer
        self.assertEqual(answer["format"], "text")
        self.assertNotIn("nodes", answer)
        self.assertIn("# Settings", answer["text"])
        self.assertIn("Dark theme", answer["text"])
        self.assertIn("Switch", answer["text"])

    def test_find_reaches_an_off_screen_row_and_names_the_list(self):
        window = _open(self.client, "Browser")["window"]
        answer = self.client.call("ui_tree",
                                  {"window": window, "find": "Item 21",
                                   "format": "tree"}).answer
        self.assertEqual(answer["matched"], 1)
        self.assertGreater(answer["total"], 1)
        row = answer["nodes"][0]
        self.assertTrue(row["off"])
        self.assertNotIn("at", row)
        self.assertEqual(row["where"], "below")
        self.assertTrue(row["in"].startswith("e"))
        full = self.client.call("ui_tree", {"window": window, "format": "tree"}).answer
        scrollable = next(node for node in full["nodes"] if node.get("scroll"))
        self.assertEqual(row["in"], scrollable["ref"])
        self.assertIn("hidden", scrollable)
        self.assertGreater(full["omitted"], 0)

    def test_a_covered_ref_is_refused_and_nothing_is_pressed(self):
        window = _open(self.client, "Shop")["window"]
        checkout = _node(self.client, window, "Checkout")
        self.assertIn("covered", checkout)
        refused = self.client.call("tap", {"window": window,
                                           "ref": checkout["ref"]})
        self.assertFalse(refused.ok)
        self.assertEqual(refused.code, "covered")
        self.assertIn("coveredBy", refused.error)
        self.assertEqual(refused.error["coveredBy"], checkout["covered"])
        # Nothing was pressed: the screen still shows the banner.
        nodes = self.client.call("ui_tree", {"window": window, "format": "tree"}).answer["nodes"]
        self.assertTrue(any(node.get("text") == "Dismiss" for node in nodes))

    def test_a_gone_ref_says_the_screen_changed(self):
        window = _open(self.client, "Shop")["window"]
        dismiss = _node(self.client, window, "Dismiss")
        self.assertTrue(self.client.call("tap", {"window": window,
                                                 "ref": dismiss["ref"]}).ok)
        again = self.client.call("tap", {"window": window, "ref": dismiss["ref"]})
        self.assertFalse(again.ok)
        self.assertEqual(again.code, "stale_ref")
        self.assertIn("snapshot", again.error)
        self.assertIn("Call ui_tree", again.error["message"])

    def test_a_relabelled_ref_is_refused_with_what_it_reads_now(self):
        window = _open(self.client, "Weather")["window"]
        self.assertTrue(self.client.call("tap", {"window": window,
                                                 "ref": _node(self.client, window,
                                                              "Refresh")["ref"]}).ok)
        monday = _node(self.client, window, "Monday 12\u00b0")
        refused = self.client.call("tap", {"window": window, "ref": monday["ref"]})
        self.assertFalse(refused.ok)
        self.assertEqual(refused.code, "stale_ref")
        self.assertEqual(refused.error["now"], "Monday 18\u00b0")
        self.assertIn("now reads", refused.error["message"])

    def test_an_off_screen_ref_is_refused(self):
        window = _open(self.client, "Browser")["window"]
        row = _node(self.client, window, "Item 21")
        refused = self.client.call("tap", {"window": window, "ref": row["ref"]})
        self.assertFalse(refused.ok)
        self.assertEqual(refused.code, "off_screen")
        self.assertIn("scroll it into view", refused.error["message"])

    def test_typing_needs_a_focused_field(self):
        window = _open(self.client, "Notes")["window"]
        refused = self.client.call("type_text", {"window": window, "text": "hi"})
        self.assertFalse(refused.ok)
        self.assertEqual(refused.code, "no_field")
        self.assertIn("Tap the field first", refused.error["message"])

    def test_an_ambiguous_app_lists_its_matches(self):
        refused = self.client.call("open_app", {"app": "cal"})
        self.assertFalse(refused.ok)
        self.assertEqual(refused.code, "ambiguous")
        packages = {match["package"] for match in refused.error["matches"]}
        self.assertEqual(packages, {"com.example.calendar", "com.android.calculator"})

    def test_unknown_app_and_unknown_window_are_closed_codes(self):
        self.assertEqual(self.client.call("open_app", {"app": "zzz"}).code,
                         "not_found")
        computed = self.client.call("ui_tree", {"window": 99})
        self.assertEqual(computed.code, "no_window")

    def test_a_bad_link_is_refused(self):
        refused = self.client.call("send_link", {"url": "file:///etc/passwd"})
        self.assertEqual(refused.code, "bad_url")

    def test_send_link_with_a_window_navigates_it(self):
        """MCP-114: the link opens inside the named window, none is added;
        window with shape or hidden (MCP-127) is an argument error."""
        window = _open(self.client, "Settings")["window"]
        before = len(self.client.call("list_windows").answer["windows"])
        answer = self.client.call("send_link", {"url": "https://example.com/a",
                                                "window": window}).answer
        self.assertEqual((answer["window"], answer["opened"], answer["kind"]),
                         (window, "navigated", "link"))
        self.assertEqual(len(self.client.call("list_windows").answer["windows"]), before)
        both = self.server.handle({"jsonrpc": "2.0", "id": 12, "method": "tools/call",
                                   "params": {"name": "send_link",
                                              "arguments": {"url": "https://example.com",
                                                            "window": window,
                                                            "shape": "window"}}})
        self.assertEqual(both["error"]["code"], -32602)
        hidden = self.server.handle({"jsonrpc": "2.0", "id": 13, "method": "tools/call",
                                     "params": {"name": "send_link",
                                                "arguments": {"url": "https://example.com",
                                                              "window": window,
                                                              "hidden": True}}})
        self.assertEqual(hidden["error"]["code"], -32602, "MCP-127: hidden goes with no window")
        self.assertEqual(self.client.call("send_link", {"url": "https://example.com",
                                                        "window": 99}).code, "no_window")

    def test_a_bad_file_is_refused(self):
        refused = self.client.call("send_file", {"path": "/definitely/not/here"})
        self.assertEqual(refused.code, "bad_file")

    def test_the_typed_answer_never_carries_the_text(self):
        window = _open(self.client, "Notes")["window"]
        field = _node(self.client, window, "Search notes")
        self.client.call("tap", {"window": window, "ref": field["ref"]})
        answer = self.client.call("type_text", {"window": window,
                                                "text": tasks.UNICODE_QUERY,
                                                "submit": True,
                                                "observe": "tree"}).answer
        self.assertNotIn("text", answer["did"])
        self.assertEqual(answer["did"]["characters"], len(tasks.UNICODE_QUERY))
        self.assertEqual(answer["did"]["via"], "set_text")
        self.assertEqual(answer["did"]["submit"], True)
        rows = answer["tree"]["nodes"]
        self.assertTrue(any(row.get("text") == tasks.UNICODE_QUERY
                            and not row.get("edit") for row in rows))


class StdioTransportTest(unittest.TestCase):
    """The same contract over a real subprocess, as the shim is spoken to."""

    def test_initialize_handshake_over_stdio(self):
        process = _stdio_client()
        try:
            handshake = process.initialize()
            self.assertEqual(handshake["serverInfo"]["name"], "Contigua")
            tools = process.list_tools()
            self.assertEqual(len(tools), 15)
            settings = process.call("open_app", {"app": "Settings"})
            self.assertTrue(settings.ok)
            self.assertIn("Dark theme \u2014 Off [", settings.answer["text"])
            self.assertNotIn("tree", settings.answer)
        finally:
            process.close()


class TasksEndToEndTest(unittest.TestCase):
    """All nine tasks, driven through stdio by the scripted policy."""

    def test_every_task_passes(self):
        agent = providers.ScriptedEvalAgent()
        for task in tasks.TASKS:
            with self.subTest(task=task.id):
                process = _stdio_client()
                try:
                    process.initialize()
                    run = agent.run(process, task, max_turns=20)
                    passed, reason = task.verify(process, run)
                finally:
                    process.close()
                self.assertTrue(passed, "%s: %s" % (task.id, reason))
                self.assertEqual(run.stopped, "done")
                self.assertGreater(run.tool_calls, 0)
                self.assertGreater(run.total_tokens, 0)
                self.assertFalse([error for error in run.errors
                                  if not error["expected"]],
                                 "%s: unexpected error %r" % (task.id, run.errors))

    def test_the_recovery_tasks_really_meet_their_refusals(self):
        expected = {"recover_covered_control": "covered",
                    "recover_stale_ref": "stale_ref",
                    "scroll_offscreen_item": "off_screen",
                    "disambiguate_app_open": "ambiguous"}
        agent = providers.ScriptedEvalAgent()
        for ident, code in expected.items():
            with self.subTest(task=ident):
                task = tasks.TASKS_BY_ID[ident]
                process = _stdio_client()
                try:
                    process.initialize()
                    run = agent.run(process, task, max_turns=20)
                finally:
                    process.close()
                self.assertIn(code, {error["code"] for error in run.errors})

    def test_every_task_opens_its_own_window(self):
        agent = providers.ScriptedEvalAgent()
        for task in tasks.TASKS:
            with self.subTest(task=task.id):
                process = _stdio_client()
                try:
                    process.initialize()
                    run = agent.run(process, task, max_turns=20)
                finally:
                    process.close()
                self.assertIsInstance(run.ctx.get("window"), int)


class ScreenAsTextTest(unittest.TestCase):
    """The policy reads refs from the text view, the default (MCP-82)."""

    def test_a_line_of_text_is_a_row(self):
        rows = providers.text_rows("# Forecast\nMonday \u2014 cold [e7 Button]\nSearch (hint) [e9 EditText edit]\n"
                                   "[e2 RecyclerView scroll, 0 before, 9 after]\n"
                                   "Item 21 [e33 TextView off below, in e2]\nPlain")
        self.assertTrue(rows[0]["heading"])
        self.assertEqual((rows[1]["text"], rows[1]["desc"], rows[1]["ref"]), ("Monday", "cold", "e7"))
        self.assertEqual((rows[2]["text"], rows[2]["ref"]), ("Search", "e9"))
        self.assertTrue(rows[3]["scroll"])
        self.assertEqual((rows[4]["ref"], rows[4]["off"]), ("e33", True))
        self.assertNotIn("ref", rows[5])

    def test_a_refused_ref_carries_the_screen(self):
        client = _inprocess_client()
        window = _open(client, "Shop")["window"]
        checkout = _node(client, window, "Checkout")
        refused = client.call("tap", {"window": window, "ref": checkout["ref"]})
        self.assertIn("Dismiss [", refused.error["text"])
        blind = client.call("tap", {"window": window, "ref": checkout["ref"], "observe": "none"})
        self.assertNotIn("text", blind.error)

    def test_an_action_that_changed_nothing_says_so(self):
        client = _inprocess_client()
        window = _open(client, "Settings")["window"]
        self.assertIs(client.call("tap", {"window": window, "x": 0.0, "y": 1.0}).answer.get("treeChanged"), False)
        switch = _node(client, window, "Dark theme")
        self.assertNotIn("treeChanged", client.call("tap", {"window": window, "ref": switch["ref"]}).answer)


class TargetTest(unittest.TestCase):
    """MCP-133: one element by its words, or nothing is pressed."""

    def test_a_target_is_pressed_or_nothing_is(self):
        client = _inprocess_client()
        window = _open(client, "Settings")["window"]
        several = client.call("tap", {"window": window, "target": {"text": "Off"}})
        self.assertEqual(several.error["code"], "ambiguous", "both switches read Off")
        self.assertEqual([m["label"] for m in several.error["matches"]], ["Wi-Fi", "Dark theme"])
        pressed = client.call("tap", {"window": window, "target": {"text": "dark theme"}})
        self.assertEqual(pressed.answer["did"]["node"]["text"], "Dark theme")
        missing = client.call("tap", {"window": window, "target": {"text": "Dark"}})
        self.assertEqual(missing.error["code"], "not_found")


class TokenAccountingTest(unittest.TestCase):
    """The scripted agent counts the whole answer, not its first characters."""

    def test_a_larger_answer_costs_more_tokens(self):
        def tokens(observe):
            task = tasks.Task("t", "t", "t", [
                tasks.Step("open_app", {"app": "Browser", "observe": observe}),
                tasks.Step("list_windows")], lambda client, run: (True, ""))
            return providers.ScriptedEvalAgent().run(_inprocess_client(), task).input_tokens
        self.assertGreater(tokens("tree"), tokens("none") + 500)


class FailureAccountingTest(unittest.TestCase):
    """A failed or truncated run is scored honestly: false, with its counts."""

    def test_hitting_max_turns_fails_and_counts_its_calls(self):
        task = tasks.TASKS_BY_ID["scroll_offscreen_item"]
        agent = providers.ScriptedEvalAgent()
        entry = run_eval.run_task(_inprocess_client, agent, task, max_turns=1)
        self.assertFalse(entry["passed"])
        self.assertEqual(entry["stopped"], "max_turns")
        self.assertEqual(entry["tool_calls"], 1)
        self.assertGreater(entry["input_tokens"], 0)
        self.assertGreater(entry["output_tokens"], 0)
        self.assertGreaterEqual(entry["wall_ms"], 0)
        self.assertEqual(entry["reason"], "Item 21 did not open after the swipes")
        self.assertEqual(entry["total_tokens"],
                         entry["input_tokens"] + entry["output_tokens"])

    def test_an_unexpected_tool_error_stops_the_run_and_is_counted(self):
        broken = tasks.Task(
            "broken", "a policy that taps the wrong thing",
            "Fail on purpose.",
            [tasks.Step("open_app", {"app": "Settings"}),
             tasks.Step("ui_tree", {"window": 99})],
            tasks.verify_settings_toggle)
        entry = run_eval.run_task(_inprocess_client,
                                  providers.ScriptedEvalAgent(), broken, max_turns=5)
        self.assertFalse(entry["passed"])
        self.assertEqual(entry["stopped"], "error")
        self.assertEqual(entry["tool_calls"], 2)
        self.assertEqual(entry["error_codes"], ["no_window"])
        self.assertFalse(entry["errors"][0]["expected"])

    def test_an_agent_that_does_nothing_still_reports_its_metrics(self):
        lazy = tasks.Task("lazy", "does nothing", "Do nothing.",
                          [], lambda client, run: (False, "nothing was done"))
        entry = run_eval.run_task(_inprocess_client,
                                  providers.ScriptedEvalAgent(), lazy, max_turns=5)
        self.assertFalse(entry["passed"])
        self.assertEqual(entry["tool_calls"], 0)
        self.assertEqual(entry["reason"], "nothing was done")


class ScorecardTest(unittest.TestCase):
    """The JSON and Markdown forms, and the baseline delta."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)

    def _baseline_path(self, names="settings_toggle,disambiguate_app_open"):
        path = os.path.join(self.directory.name, "baseline.json")
        run_eval.write_json(path, run_eval.run_suite("fake", provider="scripted",
                                                     names=names))
        return path

    def test_the_json_scorecard_has_every_required_metric(self):
        card = run_eval.scorecard("fake", "scripted", "scripted", _entries())
        for key in ("schema_version", "timestamp", "mode", "model", "tasks", "summary"):
            self.assertIn(key, card)
        entry = card["tasks"][0]
        for key in ("id", "passed", "tool_calls", "wall_ms", "input_tokens",
                    "output_tokens", "total_tokens", "errors", "error_codes",
                    "reason"):
            self.assertIn(key, entry)
        summary = card["summary"]
        for key in ("pass_rate", "passed", "total", "total_tool_calls",
                    "avg_tool_calls", "total_wall_ms", "total_tokens"):
            self.assertIn(key, summary)
        self.assertEqual(summary["passed"], 2)
        self.assertEqual(summary["total"], 2)
        self.assertEqual(summary["pass_rate"], 1.0)
        self.assertEqual(summary["total_tool_calls"], 6)
        self.assertEqual(summary["avg_tool_calls"], 3.0)
        self.assertEqual(summary["total_tokens"], 300)

    def test_markdown_is_a_table_with_the_summary(self):
        text = run_eval.markdown(run_eval.scorecard(
            "fake", "scripted", "scripted", _entries()))
        self.assertIn("# Contigua MCP eval scorecard", text)
        self.assertIn("| Task | Pass | Tool calls | Wall | Input | Output | Total |",
                      text)
        self.assertIn("`a_task`", text)
        self.assertIn("**2 of 2 passed (100.0%)**", text)

    def test_compare_reports_a_regression(self):
        baseline = run_eval.scorecard("fake", "scripted", "scripted", _entries())
        now_entries = _entries()
        now_entries[1]["passed"] = False
        now_entries[1]["reason"] = "broke"
        now = run_eval.scorecard("fake", "scripted", "scripted", now_entries)
        rows = run_eval.compare_rows(baseline, now)
        self.assertEqual(rows[1]["status"], "regressed")
        self.assertEqual(rows[0]["status"], "same")
        problems = run_eval.regressions_of(baseline, now)
        self.assertEqual(len(problems), 2)  # the task and the pass rate
        text = run_eval.markdown(now, baseline)
        self.assertIn("## Against the baseline", text)
        self.assertIn("**Regression:**", text)

    def test_compare_reports_improvement_and_cost_deltas(self):
        before = _entries()
        before[0]["passed"] = False
        after = _entries()
        after[0]["tool_calls"] = 5
        after[0]["total_tokens"] = 200
        rows = run_eval.compare_rows(run_eval.scorecard(
            "fake", "scripted", "scripted", before),
            run_eval.scorecard("fake", "scripted", "scripted", after))
        self.assertEqual(rows[0]["status"], "improved")
        self.assertEqual(rows[0]["tool_calls_delta"], 2)
        self.assertEqual(rows[0]["tokens_delta"], 50)

    def test_an_unknown_baseline_schema_is_refused(self):
        path = os.path.join(self.directory.name, "old.json")
        run_eval.write_json(path, {"schema_version": 999, "tasks": [], "summary": {}})
        with self.assertRaises(ValueError):
            run_eval.load_baseline(path)

    def test_the_cli_writes_both_files_and_compares(self):
        baseline_path = self._baseline_path()
        out_json = os.path.join(self.directory.name, "now.json")
        out_md = os.path.join(self.directory.name, "now.md")
        code = _quiet_main(
            ["--mode", "fake", "--provider", "scripted",
             "--tasks", "settings_toggle,disambiguate_app_open",
             "--out-json", out_json, "--out-md", out_md,
             "--compare", baseline_path])
        self.assertEqual(code, 0)
        with open(out_json, encoding="utf-8") as handle:
            card = json.load(handle)
        self.assertEqual(card["summary"]["total"], 2)
        self.assertEqual(card["summary"]["passed"], 2)
        with open(out_md, encoding="utf-8") as handle:
            text = handle.read()
        self.assertIn("| `settings_toggle` | yes |", text)
        self.assertIn("No regression against the baseline.", text)

    def test_the_cli_fails_when_a_task_fails(self):
        code = _quiet_main(["--mode", "fake", "--provider", "scripted",
                            "--tasks", "scroll_offscreen_item", "--max-turns", "1",
                            "--out-md", os.path.join(self.directory.name, "x.md")])
        self.assertEqual(code, 1)

    def test_an_unknown_task_filter_is_an_error(self):
        self.assertEqual(_quiet_main(["--tasks", "no_such_task"]), 2)


def _quiet_main(argv):
    """`run_eval.main` prints its scorecard; a test keeps its own output clean."""
    with redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
        return run_eval.main(argv)


class OfflineTest(unittest.TestCase):
    """`--mode fake` with the scripted policy never touches the network."""

    def test_no_network_call_and_no_key_is_needed(self):
        saved = {name: os.environ.pop(name, None)
                 for name in (providers.ENV_KEY, providers.ENV_BASE_URL,
                              providers.ENV_MODEL)}
        try:
            def refuse(*args, **kwargs):
                raise AssertionError("the scripted eval opened the network")

            with mock.patch.object(urllib.request, "urlopen", refuse):
                card = run_eval.run_suite("fake", provider="scripted",
                                          names="settings_toggle")
            self.assertEqual(card["summary"]["passed"], 1)
        finally:
            for name, value in saved.items():
                if value is not None:
                    os.environ[name] = value

    def test_a_model_provider_without_a_key_says_which_variable(self):
        saved = os.environ.pop(providers.ENV_KEY, None)
        try:
            with self.assertRaises(ValueError) as caught:
                providers.make_agent("openai-compat", "some-model")
            self.assertIn(providers.ENV_KEY, str(caught.exception))
        finally:
            if saved is not None:
                os.environ[providers.ENV_KEY] = saved


def _entries():
    return [
        {"id": "a_task", "title": "first", "passed": True, "tool_calls": 3,
         "wall_ms": 40, "input_tokens": 100, "output_tokens": 50, "total_tokens": 150,
         "errors": [], "error_codes": [], "reason": "done", "turns": 3,
         "stopped": "done", "token_source": "estimated"},
        {"id": "b_task", "title": "second", "passed": True, "tool_calls": 3,
         "wall_ms": 40, "input_tokens": 100, "output_tokens": 50, "total_tokens": 150,
         "errors": [{"tool": "tap", "code": "covered", "expected": True,
                     "message": "recovered"}],
         "error_codes": ["covered"], "reason": "recovered", "turns": 3,
         "stopped": "done", "token_source": "estimated"},
    ]


if __name__ == "__main__":
    unittest.main()
