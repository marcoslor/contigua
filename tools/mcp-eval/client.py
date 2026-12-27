#!/usr/bin/env python3
"""The eval's MCP client: the same JSON-RPC conversation over two transports.

`StdioClient` talks to a real `contigua-mcp` shim (or to `fake_mcp.py` as a
subprocess) exactly as docs/design/mcp.md's transport table describes: one
JSON-RPC object per line on stdin/stdout, an `initialize` handshake, then
`tools/list` and `tools/call`. `InProcessClient` runs `fake_mcp.FakeMCPServer`
with no process so a unit test can poke one answer without paying for a spawn.

A tool failure is a result, not an exception: the closed code and its sentence
come back on `ToolResult.error` so the eval can count and verify recoveries.
"""

import json
import select
import subprocess
import sys
import os


class ToolResult:
    """One `tools/call` answer: the answer, or the closed error it carries."""

    def __init__(self, name, result):
        self.name = name
        self.result = result or {}
        self.is_error = bool(self.result.get("isError"))
        self.answer = self.result.get("structuredContent")
        self.error = None
        if self.is_error:
            self.error = _error_payload(self.result)
        self.content = self.result.get("content", [])

    @property
    def ok(self):
        return not self.is_error

    @property
    def code(self):
        return (self.error or {}).get("code")

    @property
    def message(self):
        return (self.error or {}).get("message", "")

    @property
    def text(self):
        for block in self.content:
            if block.get("type") == "text":
                return block.get("text", "")
        return ""

    def __repr__(self):
        if self.ok:
            return "<ToolResult %s ok>" % self.name
        return "<ToolResult %s %s>" % (self.name, self.code)


def _error_payload(result):
    """The `{"error": {...}}` object a tool failure puts in its text block."""
    for block in result.get("content", []):
        if block.get("type") != "text":
            continue
        try:
            payload = json.loads(block.get("text", ""))
        except ValueError:
            return {"code": "failed", "message": block.get("text", "")}
        if isinstance(payload, dict) and isinstance(payload.get("error"), dict):
            return payload["error"]
    return {"code": "failed", "message": "the tool failed with no error object"}


class _ClientBase:
    def __init__(self):
        self.next_id = 0
        self.tools = None

    def _read(self, timeout):
        raise NotImplementedError

    def _write(self, message):
        raise NotImplementedError

    def request(self, method, params=None, timeout=30):
        self.next_id += 1
        message = {"jsonrpc": "2.0", "id": self.next_id, "method": method}
        if params is not None:
            message["params"] = params
        self._write(message)
        reply = self._read(timeout)
        while "id" not in reply:  # a notification (`tools/list_changed`, MCP-128)
            reply = self._read(timeout)
        if reply.get("id") != self.next_id:
            raise RuntimeError("reply id %r for request %r"
                               % (reply.get("id"), self.next_id))
        if "error" in reply:
            raise RuntimeError("%s: %s" % (method, reply["error"].get("message")))
        return reply["result"]

    def notify(self, method, params=None):
        message = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            message["params"] = params
        self._write(message)

    def initialize(self, timeout=30):
        answer = self.request("initialize", {"clientInfo": {"name": "contigua-mcp-eval",
                                                            "version": "1"},
                                             "protocolVersion": "2025-06-18"},
                              timeout=timeout)
        self.notify("notifications/initialized")
        return answer

    def list_tools(self, timeout=30):
        if self.tools is None:
            self.tools = self.request("tools/list", timeout=timeout)["tools"]
        return self.tools

    def call(self, name, arguments=None, timeout=60):
        result = self.request("tools/call",
                              {"name": name, "arguments": arguments or {}},
                              timeout=timeout)
        return ToolResult(name, result)

    def close(self):
        pass


class StdioClient(_ClientBase):
    """A newline-delimited JSON-RPC client over a child process's stdio."""

    def __init__(self, command, timeout=30):
        _ClientBase.__init__(self)
        self.command = list(command)
        self.timeout = timeout
        self.proc = subprocess.Popen(
            self.command, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, text=True, bufsize=1)

    def _write(self, message):
        self.proc.stdin.write(json.dumps(message, ensure_ascii=False,
                                         separators=(",", ":")) + "\n")
        self.proc.stdin.flush()

    def _read(self, timeout):
        ready, _, _ = select.select([self.proc.stdout], [], [], timeout)
        if not ready:
            raise RuntimeError("no reply within %ss" % timeout)
        line = self.proc.stdout.readline()
        if not line:
            stderr = ""
            try:
                stderr = self.proc.stderr.read() or ""
            except (OSError, ValueError):
                pass
            raise RuntimeError("the connection closed: %s" % stderr.strip())
        return json.loads(line)

    def close(self):
        try:
            if self.proc.stdin and not self.proc.stdin.closed:
                self.proc.stdin.close()
        except OSError:
            pass
        try:
            self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait(timeout=5)
        for stream in (self.proc.stdout, self.proc.stderr):
            try:
                if stream is not None and not stream.closed:
                    stream.close()
            except OSError:
                pass

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()


class InProcessClient(_ClientBase):
    """`fake_mcp.FakeMCPServer` without a process; one dispatch table, two paths."""

    def __init__(self, server=None):
        _ClientBase.__init__(self)
        if server is None:
            import fake_mcp
            server = fake_mcp.FakeMCPServer()
        self.server = server
        self.pending = []

    def _write(self, message):
        reply = self.server.handle_line(json.dumps(message, ensure_ascii=False))
        if reply is not None:
            self.pending.append(json.loads(reply))

    def _read(self, timeout):
        if not self.pending:
            raise RuntimeError("no reply")
        return self.pending.pop(0)


def stdio_fake(script_path=None):
    """The command that runs the fake as a stdio MCP server."""
    path = script_path or os.path.join(os.path.dirname(os.path.abspath(__file__)),
                                       "fake_mcp.py")
    return [sys.executable, path, "--stdio"]


def stdio_shim(shim, profile=None):
    """The command that runs the real shim for a profile (docs/design/mcp.md)."""
    command = [shim]
    if profile:
        command += ["--profile", profile]
    return command
