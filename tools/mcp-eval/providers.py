#!/usr/bin/env python3
"""The eval's agents: one deterministic policy and two model backends.

`ScriptedEvalAgent` executes a task's `script` with no model, no key and no
network: it follows the exact MCP calls a model would make, counts tool calls
and accounts tokens from the characters it would have sent. It is the CI mode
and the baseline generator.

`OpenAICompatProvider` and `AnthropicProvider` use Python's standard library
(`urllib.request`) to talk to an OpenAI-compatible chat completions endpoint
and the Anthropic Messages API respectively, with tool calling, a bounded
number of turns and a per-call timeout. Token counts come from the API's
`usage`; a reply that omits it is estimated, and the run says so in
`token_source`.
"""

import json
import os
import urllib.error
import urllib.request


def _chars_to_tokens(text):
    """A deterministic stand-in for a tokenizer: ~4 characters per token."""
    return max(1, (len(text) + 3) // 4)


class AgentRun:
    """Everything one task run produced, scored by run_eval."""

    def __init__(self, agent, model):
        self.agent = agent
        self.model = model
        self.final_answer = ""
        self.tool_calls = 0
        self.input_tokens = 0
        self.output_tokens = 0
        self.turns = 0
        self.errors = []          # {"tool", "code", "expected"}
        self.ctx = {}
        self.stopped = "done"     # done, max_turns, error, unresolved
        self.token_source = "estimated"

    @property
    def total_tokens(self):
        return self.input_tokens + self.output_tokens


# --- the scripted policy ---------------------------------------------------


class ScriptedEvalAgent:
    name = "scripted"

    SYSTEM = (
        "You drive a phone through Contigua's MCP tools. Call a tool, read its "
        "answer, and act on what the phone reports; never guess a ref or a window. "
        "When the task is done, answer in one sentence."
    )

    def run(self, client, task, max_turns=20):
        run = AgentRun(self.name, "scripted")
        ctx = {"window": None, "tree": None, "find": None, "heading": None}
        transcript = []
        run.ctx = ctx
        for index, step in enumerate(task.script):
            if index >= max_turns:
                run.stopped = "max_turns"
                break
            try:
                args = resolve_args(step.args, ctx)
            except LookupError as error:
                run.stopped = "unresolved"
                run.errors.append({"tool": step.tool, "code": "unresolved",
                                   "expected": False, "message": str(error)})
                break
            call = json.dumps({"tool": step.tool, "arguments": args}, sort_keys=True,
                              ensure_ascii=False)
            prompt_text = self.SYSTEM + "\n" + task.prompt + "\n" + "\n".join(transcript)
            run.input_tokens += _chars_to_tokens(prompt_text)
            run.output_tokens += _chars_to_tokens(call)
            run.turns += 1
            try:
                result = client.call(step.tool, args)
            except RuntimeError as error:
                run.stopped = "error"
                run.errors.append({"tool": step.tool, "code": "transport",
                                   "expected": False, "message": str(error)})
                break
            run.tool_calls += 1
            transcript.append("%s -> %s" % (call, _summary(result)))
            expected = step.expect
            if expected is None and not result.ok:
                run.errors.append({"tool": step.tool, "code": result.code,
                                   "expected": False, "message": result.message})
                run.stopped = "error"
                break
            if expected not in (None, "error") and result.code != expected:
                run.errors.append({"tool": step.tool, "code": result.code,
                                   "expected": False,
                                   "message": "expected %s" % expected})
                run.stopped = "error"
                break
            if expected is not None and result.ok:
                run.errors.append({"tool": step.tool, "code": "none", "expected": False,
                                   "message": "expected %s but the call succeeded"
                                              % expected})
                run.stopped = "error"
                break
            if result.is_error:
                run.errors.append({"tool": step.tool, "code": result.code,
                                   "expected": True, "message": result.message})
            self._observe(step, result, ctx)
        run.final_answer = task.report(ctx)
        return run

    def _observe(self, step, result, ctx):
        if not result.ok:
            return
        answer = result.answer or {}
        if step.tool in ("open_app", "send_link"):
            ctx["window"] = answer.get("window")
            if answer.get("tree"):
                _remember_tree(ctx, answer["tree"])
        elif step.tool == "ui_tree":
            if step.args.get("find") is not None:
                # A find answer keeps only its matches: the full tree (with the
                # scrollable a `$list` names) stays the one before it.
                ctx["find"] = answer
            else:
                _remember_tree(ctx, answer)
        elif step.tool == "wait":
            if answer.get("match"):
                ctx["heading"] = answer["match"].get("text") or ctx["heading"]
            if answer.get("tree"):
                _remember_tree(ctx, answer["tree"])


def _remember_tree(ctx, tree):
    ctx["tree"] = tree
    for node in tree.get("nodes", []):
        if node.get("heading") and node.get("text"):
            ctx["heading"] = node["text"]
            break


def _summary(result):
    """The answer as a client puts it in the model's context: the whole text
    block, an error's included, so the count sees how large answers are."""
    return result.text


def resolve_args(args, ctx):
    """Resolve the script language's `$window`, `$ref:`, `$match`, `$list`."""
    resolved = {}
    for key, value in args.items():
        resolved[key] = resolve_value(value, ctx)
    return resolved


def resolve_value(value, ctx):
    if isinstance(value, list):
        return [resolve_value(item, ctx) for item in value]
    if isinstance(value, dict):
        return {key: resolve_value(item, ctx) for key, item in value.items()}
    if not isinstance(value, str) or not value.startswith("$"):
        return value
    if value == "$window":
        if ctx.get("window") is None:
            raise LookupError("no window has been opened")
        return ctx["window"]
    if value == "$match":
        answer = ctx.get("find") or {}
        nodes = answer.get("nodes") or []
        if not nodes:
            raise LookupError("the last find matched no node")
        return nodes[0]["ref"]
    if value == "$list":
        node = _find_scrollable(ctx.get("tree") or {})
        if node is None:
            raise LookupError("the window has no scrollable")
        return node["ref"]
    if value == "$heading":
        if not ctx.get("heading"):
            raise LookupError("the last tree has no heading")
        return ctx["heading"]
    if value.startswith("$ref:"):
        label = value[len("$ref:"):]
        node = _find_node(ctx.get("tree") or {}, label)
        if node is None:
            raise LookupError("no node reads %r" % label)
        return node["ref"]
    raise LookupError("unknown template %r" % value)


def _find_node(tree, label):
    from fake_mcp import normalize
    for node in tree.get("nodes", []):
        if node.get("off"):
            continue
        for field in ("text", "hintText", "desc"):
            if node.get(field) and normalize(node[field]) == normalize(label):
                return node
    return None


def _find_scrollable(tree):
    for node in tree.get("nodes", []):
        if node.get("scroll"):
            return node
    return None


# --- the model backends ----------------------------------------------------

SYSTEM_PROMPT = (
    "You drive a phone through Contigua's MCP tools. Each tool call is a fact "
    "from the phone: read its answer, then act. Refs look like e12 and name one "
    "element for as long as it is on screen; a refused ref means the screen "
    "changed, so call ui_tree again instead of guessing. Never tap a point when "
    "a ref is available. When the task is done, answer in one short sentence."
)


class _ProviderBase:
    name = "model"

    def __init__(self, model, api_key, base_url, timeout=60):
        self.model = model
        self.api_key = api_key
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout

    def run(self, client, task, max_turns=20):
        raise NotImplementedError

    def _execute(self, client, name, arguments, run, ctx):
        run.tool_calls += 1
        try:
            result = client.call(name, arguments)
        except RuntimeError as error:
            run.errors.append({"tool": name, "code": "transport", "expected": False,
                               "message": str(error)})
            return json.dumps({"error": {"code": "transport", "message": str(error)}}), True
        if result.is_error:
            run.errors.append({"tool": name, "code": result.code, "expected": False,
                               "message": result.message})
        if name in ("open_app", "send_link") and result.ok:
            ctx["window"] = (result.answer or {}).get("window")
            if (result.answer or {}).get("tree"):
                _remember_tree(ctx, result.answer["tree"])
        elif name == "ui_tree" and result.ok:
            _remember_tree(ctx, result.answer or {})
        elif name == "wait" and result.ok:
            answer = result.answer or {}
            if answer.get("match"):
                ctx["heading"] = answer["match"].get("text") or ctx["heading"]
            if answer.get("tree"):
                _remember_tree(ctx, answer["tree"])
        elif name in ("tap", "swipe", "type_text", "press_key") and result.ok:
            if (result.answer or {}).get("tree"):
                _remember_tree(ctx, result.answer["tree"])
        if result.ok:
            return result.text, False
        return json.dumps({"error": result.error}, ensure_ascii=False), True

    def _post(self, url, body, headers):
        data = json.dumps(body).encode("utf-8")
        request = urllib.request.Request(url, data=data, headers=headers,
                                         method="POST")
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as answer:
                return json.loads(answer.read().decode("utf-8"))
        except urllib.error.HTTPError as error:
            detail = error.read().decode("utf-8", "replace")[:400]
            raise RuntimeError("HTTP %s from the provider: %s" % (error.code, detail))
        except urllib.error.URLError as error:
            raise RuntimeError("the provider is unreachable: %s" % error.reason)

    def _count(self, run, usage, input_key, output_key):
        if not isinstance(usage, dict):
            return False
        source = False
        if usage.get(input_key) is not None:
            run.input_tokens += int(usage[input_key])
            source = True
        if usage.get(output_key) is not None:
            run.output_tokens += int(usage[output_key])
            source = True
        if source:
            run.token_source = "usage"
        return source


class OpenAICompatProvider(_ProviderBase):
    """A chat completions endpoint with function calling (OpenAI-compatible)."""

    name = "openai-compat"

    def run(self, client, task, max_turns=20):
        run = AgentRun(self.name, self.model)
        ctx = {}
        run.ctx = ctx
        tools = [{"type": "function",
                  "function": {"name": tool["name"],
                               "description": tool["description"],
                               "parameters": tool["inputSchema"]}}
                 for tool in client.list_tools()]
        messages = [{"role": "system", "content": SYSTEM_PROMPT},
                    {"role": "user", "content": task.prompt}]
        for _ in range(max_turns):
            run.turns += 1
            body = {"model": self.model, "messages": messages, "tools": tools,
                    "tool_choice": "auto", "temperature": 0}
            reply = self._post(self.base_url + "/chat/completions", body,
                               {"Content-Type": "application/json",
                                "Authorization": "Bearer " + self.api_key})
            usage = reply.get("usage") or {}
            counted = self._count(run, usage, "prompt_tokens", "completion_tokens")
            if not counted:
                run.input_tokens += _chars_to_tokens(json.dumps(messages))
                run.output_tokens += _chars_to_tokens(json.dumps(reply))
            choices = reply.get("choices") or []
            if not choices:
                run.stopped = "error"
                run.errors.append({"tool": "provider", "code": "no_choice",
                                   "expected": False,
                                   "message": json.dumps(reply)[:200]})
                break
            message = choices[0].get("message") or {}
            calls = message.get("tool_calls") or []
            messages.append({"role": "assistant", "content": message.get("content"),
                             "tool_calls": calls} if calls else
                            {"role": "assistant", "content": message.get("content", "")})
            if not calls:
                run.final_answer = message.get("content") or ""
                run.stopped = "done"
                break
            for call in calls:
                function = call.get("function") or {}
                try:
                    arguments = json.loads(function.get("arguments") or "{}")
                except ValueError:
                    arguments = {}
                text, is_error = self._execute(client, function.get("name"),
                                               arguments, run, ctx)
                messages.append({"role": "tool", "tool_call_id": call.get("id"),
                                 "content": text})
        else:
            run.stopped = "max_turns"
        if run.stopped == "max_turns":
            run.final_answer = run.final_answer or "(max turns reached)"
        return run


class AnthropicProvider(_ProviderBase):
    """The Anthropic Messages API with `tool_use` / `tool_result` blocks."""

    name = "anthropic"

    def run(self, client, task, max_turns=20):
        run = AgentRun(self.name, self.model)
        ctx = {}
        run.ctx = ctx
        tools = [{"name": tool["name"], "description": tool["description"],
                  "input_schema": tool["inputSchema"]}
                 for tool in client.list_tools()]
        messages = [{"role": "user", "content": task.prompt}]
        for _ in range(max_turns):
            run.turns += 1
            body = {"model": self.model, "max_tokens": 4096, "temperature": 0,
                    "system": SYSTEM_PROMPT, "messages": messages, "tools": tools}
            reply = self._post(self.base_url + "/v1/messages", body,
                               {"Content-Type": "application/json",
                                "x-api-key": self.api_key,
                                "anthropic-version": "2023-06-01"})
            if not self._count(run, reply.get("usage"), "input_tokens", "output_tokens"):
                run.input_tokens += _chars_to_tokens(json.dumps(messages))
                run.output_tokens += _chars_to_tokens(json.dumps(reply))
            blocks = reply.get("content") or []
            messages.append({"role": "assistant", "content": blocks})
            calls = [block for block in blocks if block.get("type") == "tool_use"]
            text = "".join(block.get("text", "") for block in blocks
                           if block.get("type") == "text")
            if not calls:
                run.final_answer = text
                run.stopped = "done"
                break
            results = []
            for call in calls:
                answer_text, is_error = self._execute(
                    client, call.get("name"), call.get("input") or {}, run, ctx)
                results.append({"type": "tool_result", "tool_use_id": call.get("id"),
                                "content": answer_text, "is_error": is_error})
            messages.append({"role": "user", "content": results})
        else:
            run.stopped = "max_turns"
        if run.stopped == "max_turns":
            run.final_answer = run.final_answer or "(max turns reached)"
        return run


PROVIDERS = {
    "scripted": ScriptedEvalAgent,
    "openai-compat": OpenAICompatProvider,
    "anthropic": AnthropicProvider,
}

ENV_KEY = "MCP_EVAL_API_KEY"
ENV_BASE_URL = "MCP_EVAL_BASE_URL"
ENV_MODEL = "MCP_EVAL_MODEL"

DEFAULT_BASE_URL = {
    "openai-compat": "https://api.openai.com/v1",
    "anthropic": "https://api.anthropic.com",
}


def make_agent(provider, model=None, timeout=60):
    """A provider from `--provider`, configured from the environment."""
    if provider not in PROVIDERS:
        raise ValueError("unknown provider %r (one of %s)"
                         % (provider, ", ".join(sorted(PROVIDERS))))
    if provider == "scripted":
        return ScriptedEvalAgent()
    api_key = os.environ.get(ENV_KEY)
    if not api_key:
        raise ValueError("%s is not set: export the API key for --provider %s"
                         % (ENV_KEY, provider))
    base_url = os.environ.get(ENV_BASE_URL) or DEFAULT_BASE_URL[provider]
    chosen = model or os.environ.get(ENV_MODEL)
    if not chosen:
        raise ValueError("no model: pass --model or set %s" % ENV_MODEL)
    return PROVIDERS[provider](chosen, api_key, base_url, timeout=timeout)
