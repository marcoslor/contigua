# MCP behavioral eval

End-to-end measurement of what an agent can actually do with Contigua's
automation server ([docs/design/mcp.md](../../docs/design/mcp.md)): nine
realistic phone tasks, driven through the same stdio MCP client a real client
uses, scored on whether the phone ended in the right state.

It is Python 3.9+ standard library only. There is no new dependency and no
network code outside the optional model providers.

## What it measures

Per task, and in total:

| Metric | What it is |
|---|---|
| `passed` | the phone's own state afterwards (`ui_tree`, `list_windows`) and, where the task is about understanding, the agent's final answer |
| `tool_calls` | MCP `tools/call` requests the agent made, refusals included |
| `wall_ms` | wall time for the task's conversation plus its verification |
| `input_tokens` / `output_tokens` / `total_tokens` | from the provider's `usage` when it reports one, else an estimate at ~4 characters per token |
| `errors` / `error_codes` | every tool failure, with `expected: true` for a refusal the task deliberately meets (a covered control, a stale ref) |

The nine tasks:

| Task | What the agent must do |
|---|---|
| `settings_toggle` | open Settings and switch the Dark theme toggle on |
| `unicode_search_type` | open Notes, tap the search field, type `café — naïve résumé`, submit |
| `recover_covered_control` | press a Checkout button a consent banner covers, dismiss it, press it again |
| `recover_stale_ref` | refresh Weather, meet a relabelled row (`stale_ref`), use the screen the refusal carries, press the new ref |
| `scroll_offscreen_item` | find `Item 21` below the fold, swipe it into view, open it |
| `disambiguate_app_open` | resolve `cal` from `ambiguous` matches to `com.example.calendar` |
| `send_link_and_close` | open a link, read its heading, close the window |
| `tap_by_label` | tap a control by its words, with no read first (`target`) |
| `type_by_label` | type into a field named by its hint, in one call (`target`) |

## Offline mode: CI and regression checks

`--mode fake` runs `fake_mcp.py`, a deterministic stand-in for the shim that
speaks the same MCP JSON-RPC, with fixture apps (Settings, Notes, Shop,
Weather, Browser, Calendar/Calculator/Clock, Media). It needs no API key, no
phone and no Mac app, and it makes no network call:

```sh
# the whole suite, printed as a Markdown scorecard
python3 tools/mcp-eval/run_eval.py --mode fake --provider scripted

# fail on a regression against the recorded baseline
python3 tools/mcp-eval/run_eval.py --mode fake --provider scripted \
    --compare tools/mcp-eval/baseline_scripted.json
```

`--provider scripted` is a deterministic policy: it makes the exact MCP calls a
model would make and accounts tokens from the characters it would send, so tool
call counts and token counts are reproducible. Only `wall_ms` varies per
machine; the comparison treats it as informational and fails only on a task
that passed before and fails now (or a lower pass rate).

The tests for the eval itself (fake wire contract, all nine tasks through the
stdio client, failure accounting, scorecards and deltas) run in about a second:

```sh
python3 -m unittest discover -s tools/mcp-eval -p 'test_*.py' -v
```

## Live mode: a real shim and a model

```sh
export MCP_EVAL_API_KEY=…            # the provider's key
export MCP_EVAL_BASE_URL=…           # e.g. an OpenAI-compatible or Anthropic base URL
export MCP_EVAL_MODEL=…              # the model id

python3 tools/mcp-eval/run_eval.py \
    --mode live \
    --shim /Applications/Contigua.app/Contents/Helpers/contigua-mcp \
    --profile mcp-eval \
    --provider openai-compat          # or anthropic, or scripted
```

- `--shim` is the app's `contigua-mcp` helper. `--profile` is passed through as
  the shim's `--profile NAME`; the eval opens its own app windows in that
  profile and never touches the person's default profile.
- Turn Settings › Automation on for that profile first: with it off, every
  task fails with the shim's `Turn on Settings › Automation in Contigua`.
- `--provider openai-compat` posts to `$MCP_EVAL_BASE_URL/chat/completions`
  with function calling; `--provider anthropic` posts to
  `$MCP_EVAL_BASE_URL/v1/messages` with `tool_use`/`tool_result`. Both are
  `urllib.request`, bounded by `--max-turns` (default 20) and `--timeout`
  (default 60 s per call).
- `--provider scripted` also works against a live shim: it drives the same
  nine tasks deterministically on a real phone, which is useful for checking
  the shim and the phone without a model bill.

Select tasks with `--tasks settings_toggle,recover_stale_ref`.

## Scorecards

`--out-json PATH` writes the machine scorecard (schema version, timestamp,
mode, provider, model, per-task metrics, aggregate summary). `--out-md PATH`
writes the Markdown table; without them the Markdown is printed. `--compare
baseline.json` adds a delta table (pass/fail, tool calls, tokens, informational
wall time) and makes the command exit 1 on a regression.

The checked-in [`baseline_scripted.json`](baseline_scripted.json) is the
recorded `--mode fake --provider scripted` run of all nine tasks. Regenerate it
on purpose when a task changes:

```sh
python3 tools/mcp-eval/run_eval.py --mode fake --provider scripted \
    --out-json tools/mcp-eval/baseline_scripted.json
```

## Files

| File | What it is |
|---|---|
| `fake_mcp.py` | the deterministic fixture server; runs in-process and as a stdio subprocess (`python3 fake_mcp.py`) |
| `client.py` | the stdio and in-process MCP clients |
| `tasks.py` | the nine tasks: prompt, scripted policy steps, verifier |
| `providers.py` | `ScriptedEvalAgent`, `OpenAICompatProvider`, `AnthropicProvider` |
| `run_eval.py` | the CLI, the JSON/Markdown scorecards and the baseline diff |
| `baseline_scripted.json` | the recorded deterministic baseline |
| `test_eval.py` | the suite above |

A tool failure is a result, not an exception: the eval records the closed code
(MCP-6) and lets the task's verifier decide whether the recovery was right. A
refusal a task expects is still counted in `tool_calls` and listed in `errors`
with `expected: true`.
