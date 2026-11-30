#!/usr/bin/env python3
"""Run the MCP behavioral eval and print (or write) its scorecard.

    # CI: deterministic, offline, no API key, no phone
    python3 tools/mcp-eval/run_eval.py --mode fake --provider scripted \
        --compare tools/mcp-eval/baseline_scripted.json

    # a real shim, a real phone, a real model
    MCP_EVAL_API_KEY=… MCP_EVAL_BASE_URL=… MCP_EVAL_MODEL=… \
    python3 tools/mcp-eval/run_eval.py --mode live \
        --shim /Applications/Contigua.app/Contents/Helpers/contigua-mcp \
        --profile eval --provider openai-compat

What it measures, per task: whether the phone ended in the required state (and
what the agent said, where the task is about understanding), the number of MCP
tool calls, wall time, and input/output/total tokens. The JSON scorecard is the
machine form; the Markdown table is the review form. `--compare` adds a delta
table and fails the run on a regression (a task that passed in the baseline and
fails now, or a lower pass rate).
"""

import argparse
import datetime
import json
import os
import sys
import time

import tasks
from client import StdioClient, stdio_fake, stdio_shim
from providers import make_agent

SCHEMA_VERSION = 1


def _now():
    return datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat()


def _client_factory(mode, shim=None, profile=None, timeout=60):
    if mode == "fake":
        command = stdio_fake()
    else:
        if not shim:
            raise ValueError("--mode live needs --shim PATH to contigua-mcp")
        if not (os.path.isfile(shim) and os.access(shim, os.X_OK)):
            raise ValueError("--shim %s is not an executable file" % shim)
        command = stdio_shim(shim, profile)
    return lambda: StdioClient(command, timeout=timeout)


def run_task(client_factory, agent, task, max_turns=20):
    """One task: drive it, then verify the phone's own state."""
    entry = {"id": task.id, "title": task.title, "passed": False, "tool_calls": 0,
             "wall_ms": 0, "input_tokens": 0, "output_tokens": 0, "total_tokens": 0,
             "errors": [], "error_codes": [], "reason": "", "turns": 0,
             "stopped": "error", "token_source": "estimated"}
    client = None
    started = time.monotonic()
    try:
        client = client_factory()
        client.initialize()
        client.list_tools()
        run = agent.run(client, task, max_turns=max_turns)
        entry.update({
            "tool_calls": run.tool_calls,
            "input_tokens": run.input_tokens,
            "output_tokens": run.output_tokens,
            "total_tokens": run.total_tokens,
            "errors": run.errors,
            "error_codes": sorted({error["code"] for error in run.errors
                                   if error.get("code")}),
            "turns": run.turns,
            "stopped": run.stopped,
            "token_source": run.token_source,
            "final_answer": run.final_answer,
        })
        try:
            passed, reason = task.verify(client, run)
        except Exception as error:  # a verifier bug is a failed task, not a crash
            passed, reason = False, "the verifier failed: %s" % error
        entry["passed"] = bool(passed)
        entry["reason"] = reason
    except Exception as error:
        entry["reason"] = "the run failed: %s" % error
    finally:
        if client is not None:
            client.close()
    entry["wall_ms"] = int((time.monotonic() - started) * 1000)
    return entry


def summarize(entries):
    total = len(entries)
    passed = sum(1 for entry in entries if entry["passed"])
    tool_calls = sum(entry["tool_calls"] for entry in entries)
    return {
        "passed": passed,
        "total": total,
        "pass_rate": round(passed / total, 4) if total else 0.0,
        "total_tool_calls": tool_calls,
        "avg_tool_calls": round(tool_calls / total, 2) if total else 0.0,
        "total_wall_ms": sum(entry["wall_ms"] for entry in entries),
        "total_input_tokens": sum(entry["input_tokens"] for entry in entries),
        "total_output_tokens": sum(entry["output_tokens"] for entry in entries),
        "total_tokens": sum(entry["total_tokens"] for entry in entries),
    }


def scorecard(mode, provider, model, entries):
    return {
        "schema_version": SCHEMA_VERSION,
        "timestamp": _now(),
        "mode": mode,
        "provider": provider,
        "model": model,
        "tasks": entries,
        "summary": summarize(entries),
    }


def write_json(path, card):
    directory = os.path.dirname(os.path.abspath(path))
    if directory:
        os.makedirs(directory, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(card, handle, indent=2, ensure_ascii=False, sort_keys=True)
        handle.write("\n")


# --- Markdown --------------------------------------------------------------

def _ms(value):
    return "%d ms" % value


def _markdown_table(entries):
    lines = ["| Task | Pass | Tool calls | Wall | Input | Output | Total | Notes |",
             "|---|---|---|---|---|---|---|---|"]
    for entry in entries:
        notes = entry["reason"] or ""
        if len(notes) > 90:
            notes = notes[:87] + "..."
        notes = notes.replace("|", "\\|")
        lines.append("| `%s` | %s | %d | %s | %d | %d | %d | %s |"
                     % (entry["id"], "yes" if entry["passed"] else "no",
                        entry["tool_calls"], _ms(entry["wall_ms"]),
                        entry["input_tokens"], entry["output_tokens"],
                        entry["total_tokens"], notes))
    return lines


def markdown(card, baseline=None):
    summary = card["summary"]
    lines = ["# Contigua MCP eval scorecard", "",
             "- mode: `%s`" % card["mode"],
             "- provider: `%s`" % card["provider"],
             "- model: `%s`" % card["model"],
             "- schema: %d" % card["schema_version"],
             "- generated: %s" % card["timestamp"],
             "",
             "**%d of %d passed (%.1f%%)**, %d tool calls (%.2f per task), "
             "%d total tokens in %s."
             % (summary["passed"], summary["total"], summary["pass_rate"] * 100,
                summary["total_tool_calls"], summary["avg_tool_calls"],
                summary["total_tokens"], _ms(summary["total_wall_ms"])),
             ""]
    lines += _markdown_table(card["tasks"])
    if baseline is not None:
        lines += ["", "## Against the baseline", "",
                  "Baseline: `%s`, %d of %d passed." % (baseline["model"],
                                                        baseline["summary"]["passed"],
                                                        baseline["summary"]["total"]), "",
                  "| Task | Before | Now | Δ tool calls | Δ tokens | Δ wall | Outcome |",
                  "|---|---|---|---|---|---|---|"]
        for row in compare_rows(baseline, card):
            lines.append("| `%s` | %s | %s | %+d | %+d | %+d ms | %s |"
                         % (row["id"], "pass" if row["passed_before"] else "fail",
                            "pass" if row["passed_now"] else "fail",
                            row["tool_calls_delta"], row["tokens_delta"],
                            row["wall_ms_delta"], row["status"]))
        regressions = regressions_of(baseline, card)
        lines += ["", "Δ wall is informational (it varies per machine); pass/fail, "
                  "tool calls and tokens are the regression signals."]
        if regressions:
            lines += ["", "**Regression:** " + "; ".join(regressions)]
        else:
            lines += ["", "No regression against the baseline."]
    lines.append("")
    return "\n".join(lines)


def compare_rows(baseline, card):
    before = {entry["id"]: entry for entry in baseline.get("tasks", [])}
    now = {entry["id"]: entry for entry in card.get("tasks", [])}
    rows = []
    for ident in [entry["id"] for entry in card.get("tasks", [])]:
        old = before.get(ident)
        new = now.get(ident, {})
        if old is None:
            status = "new"
            old = {"passed": False, "tool_calls": 0, "total_tokens": 0, "wall_ms": 0}
        elif new["passed"] and not old["passed"]:
            status = "improved"
        elif old["passed"] and not new["passed"]:
            status = "regressed"
        else:
            status = "same"
        rows.append({
            "id": ident,
            "passed_before": bool(old["passed"]),
            "passed_now": bool(new.get("passed")),
            "tool_calls_delta": new.get("tool_calls", 0) - old["tool_calls"],
            "tokens_delta": new.get("total_tokens", 0) - old["total_tokens"],
            "wall_ms_delta": new.get("wall_ms", 0) - old["wall_ms"],
            "status": status,
        })
    for ident in before:
        if ident not in now:
            old = before[ident]
            rows.append({"id": ident, "passed_before": bool(old["passed"]),
                         "passed_now": False,
                         "tool_calls_delta": -old["tool_calls"],
                         "tokens_delta": -old["total_tokens"],
                         "wall_ms_delta": -old["wall_ms"], "status": "removed"})
    return rows


def regressions_of(baseline, card):
    problems = []
    for row in compare_rows(baseline, card):
        if row["status"] in ("regressed", "removed"):
            problems.append("`%s` no longer passes" % row["id"])
    if card["summary"]["pass_rate"] < baseline["summary"]["pass_rate"]:
        problems.append("pass rate %.1f%% < baseline %.1f%%"
                        % (card["summary"]["pass_rate"] * 100,
                           baseline["summary"]["pass_rate"] * 100))
    return problems


def load_baseline(path):
    with open(path, encoding="utf-8") as handle:
        baseline = json.load(handle)
    version = baseline.get("schema_version")
    if version != SCHEMA_VERSION:
        raise ValueError("baseline schema_version %r, this tool writes %d"
                         % (version, SCHEMA_VERSION))
    for key in ("tasks", "summary"):
        if key not in baseline:
            raise ValueError("baseline has no %r" % key)
    return baseline


# --- entrypoint ------------------------------------------------------------

def run_suite(mode, provider="scripted", shim=None, profile=None, model=None,
              names=None, max_turns=20, timeout=60):
    chosen = tasks.select_tasks(names)
    agent = make_agent(provider, model)
    label = model or (agent.model if hasattr(agent, "model") else provider)
    factory = _client_factory(mode, shim, profile, timeout=timeout)
    entries = [run_task(factory, agent, task, max_turns=max_turns) for task in chosen]
    return scorecard(mode, provider, label, entries)


def main(argv=None):
    parser = argparse.ArgumentParser(
        prog="run_eval.py",
        description="Run the end-to-end MCP behavioral eval (task success, tool "
                    "calls, wall time, tokens).")
    parser.add_argument("--mode", choices=("fake", "live"), default="fake",
                        help="fake: the deterministic fixture server (no phone, no "
                             "key); live: a real contigua-mcp shim and phone")
    parser.add_argument("--shim", help="path to contigua-mcp for --mode live")
    parser.add_argument("--profile", help="the shim's --profile NAME")
    parser.add_argument("--provider", choices=("scripted", "openai-compat", "anthropic"),
                        default="scripted")
    parser.add_argument("--model", help="model id (or MCP_EVAL_MODEL)")
    parser.add_argument("--tasks", help="comma-separated task ids (default: all)")
    parser.add_argument("--max-turns", type=int, default=20,
                        help="bounded agent turns per task (default 20)")
    parser.add_argument("--timeout", type=float, default=60,
                        help="per tool call / per provider request timeout in "
                             "seconds (default 60)")
    parser.add_argument("--out-json", help="write the JSON scorecard here")
    parser.add_argument("--out-md", help="write the Markdown scorecard here")
    parser.add_argument("--compare", help="a baseline scorecard to diff against")
    args = parser.parse_args(argv)

    try:
        card = run_suite(args.mode, provider=args.provider, shim=args.shim,
                         profile=args.profile, model=args.model, names=args.tasks,
                         max_turns=args.max_turns, timeout=args.timeout)
    except ValueError as error:
        print("run_eval: %s" % error, file=sys.stderr)
        return 2

    baseline = None
    if args.compare:
        try:
            baseline = load_baseline(args.compare)
        except (OSError, ValueError) as error:
            print("run_eval: cannot read the baseline: %s" % error, file=sys.stderr)
            return 2
        card["baseline"] = {"path": args.compare,
                            "pass_rate": baseline["summary"]["pass_rate"],
                            "model": baseline.get("model")}

    if args.out_json:
        write_json(args.out_json, card)
    text = markdown(card, baseline)
    if args.out_md:
        directory = os.path.dirname(os.path.abspath(args.out_md))
        if directory:
            os.makedirs(directory, exist_ok=True)
        with open(args.out_md, "w", encoding="utf-8") as handle:
            handle.write(text)
    print(text)

    if card["summary"]["passed"] != card["summary"]["total"]:
        return 1
    if baseline is not None and regressions_of(baseline, card):
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
