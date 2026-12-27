#!/usr/bin/env python3
"""MCP shim e2e suite (docs/design/mcp.md "Transport", docs/specs/mcp.md).

Drives the built `contigua-mcp` directly: its `--help` and argument paths, one
call against the app's live socket, and then a listener standing in for the app
under a test profile, which can go away, come back, refuse or disconnect at an
exact moment (MCP-11, MCP-12, MCP-128, MCP-129).

Prints one PASS/FAIL line per assertion and a final `DRIVER passed=` summary,
the same shape `check_mcp` (macos/scripts/e2e/system.sh) already folds into ok/bad.
"""

import argparse
import json
import os
import select
import socket
import subprocess
import sys

PASSED = 0
FAILED = 0


def report(ok, text):
    global PASSED, FAILED
    if ok:
        PASSED += 1
        print("PASS " + text)
    else:
        FAILED += 1
        print("FAIL " + text)
    sys.stdout.flush()


def support_dir(profile):
    base = os.path.expanduser("~/Library/Application Support")
    folder = "Contigua" if profile == "default" else "Contigua-" + profile
    return os.path.join(base, folder)


def sock_path(profile):
    return os.path.join(support_dir(profile), "mcp.sock")


def run(args, stdin=None, timeout=30):
    """Run the shim, returning (returncode, stdout_text, stderr_text)."""
    proc = subprocess.run(
        args,
        input=stdin,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout)
    return (proc.returncode,
            proc.stdout.decode("utf-8", "replace"),
            proc.stderr.decode("utf-8", "replace"))


def check_help(shim):
    code, out, _ = run([shim, "--help"])
    ok = code == 0
    for needle in ("--profile", "mcp.sock", "Turn on Settings › AI agents in Contigua on this Mac."):
        if needle not in out:
            ok = False
    report(ok, "[MCP-12] --help prints the usage and exits 0")

    code, out, _ = run([shim, "-h"])
    ok = code == 0 and "--profile" in out and "mcp.sock" in out
    report(ok, "[MCP-12] -h is an alias for --help")


def check_unknown_argument(shim):
    code, _, err = run([shim, "--bogus"])
    ok = (code == 1 and "unknown argument --bogus" in err and "--profile" in err)
    report(ok, "[MCP-12] an unknown argument prints the reason and usage to stderr and exits 1")


def call_line(request_id, name="phone_status", arguments=None):
    return (json.dumps({"jsonrpc": "2.0", "id": request_id, "method": "tools/call",
                        "params": {"name": name, "arguments": arguments or {}}}) + "\n").encode()


def failure(reply):
    """The `error` object of a tool failure, {} for any other reply."""
    result = (reply or {}).get("result") or {}
    if not result.get("isError"):
        return {}
    try:
        return json.loads(result["content"][0]["text"])["error"]
    except (KeyError, IndexError, ValueError):
        return {}


def check_piped_initialize(shim, profile):
    line = b'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n'
    code, out, _ = run([shim, "--profile", profile], stdin=line, timeout=60)
    try:
        reply = json.loads(out).get("result") or {}
    except ValueError:
        reply = {}
    report(code == 0 and reply.get("protocolVersion") == "2025-06-18",
           "[MCP-11] a piped initialize is answered and the shim exits 0")
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
    with open(os.path.join(root, "VERSION")) as handle:
        version = handle.read().strip()
    report((reply.get("serverInfo") or {}).get("version") == version,
           "[MCP-3] the shim names the app's version")


def check_live_call(shim, profile):
    code, out, _ = run([shim, "--profile", profile], stdin=call_line(1), timeout=60)
    try:
        reply = json.loads(out)
    except ValueError:
        reply = {}
    report(code == 0 and reply.get("id") == 1 and (reply.get("result") or {}).get("isError") is False,
           "[MCP-11] a piped call waits for its reply and the shim exits 0")


class FakeApp:
    """A listener at a test profile's socket, in place of the app."""

    def __init__(self, path):
        try:
            os.unlink(path)
        except FileNotFoundError:
            pass
        self.path = path
        self.server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.server.bind(path)
        self.server.listen(4)
        self.conn = None
        self.buffer = b""
        self.calls = []

    def accept(self, timeout=15):
        self.server.settimeout(timeout)
        self.conn, _ = self.server.accept()
        self.conn.settimeout(15)
        self.buffer = b""

    def next_call(self):
        """The next tools/call the shim relays; its own tools/list is skipped."""
        while True:
            while b"\n" not in self.buffer:
                chunk = self.conn.recv(65536)
                if not chunk:
                    return None
                self.buffer += chunk
            line, self.buffer = self.buffer.split(b"\n", 1)
            message = json.loads(line)
            if message.get("method") == "tools/call":
                self.calls.append(message)
                return message

    def reply(self, message):
        self.conn.sendall((json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": {
            "content": [{"type": "text", "text": "{}"}], "structuredContent": {}, "isError": False}}) + "\n").encode())

    def close(self, reason=None):
        """End the connection, saying why as the app does (MCP-129)."""
        if reason:
            self.conn.sendall((json.dumps({"jsonrpc": "2.0", "method": "notifications/contigua/closing",
                                           "params": {"reason": reason}}) + "\n").encode())
        self.conn.close()

    def quit(self):
        self.server.close()
        try:
            os.unlink(self.path)
        except OSError:
            pass


class Shim:
    def __init__(self, shim, profile):
        self.proc = subprocess.Popen([shim, "--profile", profile], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.seen = []

    def send(self, line):
        self.proc.stdin.write(line)
        self.proc.stdin.flush()

    def read(self, timeout=15):
        """The next reply; notifications are kept in `seen`."""
        while True:
            ready, _, _ = select.select([self.proc.stdout], [], [], timeout)
            line = self.proc.stdout.readline() if ready else b""
            if not line:
                return {}
            message = json.loads(line)
            self.seen.append(message)
            if "id" in message:
                return message

    def finish(self):
        self.proc.stdin.close()
        self.proc.wait(timeout=15)
        return self.proc.returncode, self.proc.stderr.read().decode("utf-8", "replace")


def check_nothing_to_link_to(shim, profile):
    """The test profile never turned the setting on and has no socket."""
    code, out, err = run([shim, "--profile", profile], stdin=call_line(1))
    error = failure(json.loads(out or "{}"))
    report(error.get("code") == "automation_off" and error.get("sent") is False,
           "[MCP-128] with the setting off a call fails automation_off, sent: false")
    report(code == 1 and "contigua-mcp: Turn on Settings › AI agents in Contigua on this Mac" in err,
           "[MCP-11] a call that failed for the link makes the exit 1, with its sentence")


def check_lost_and_restarted(shim, profile, path):
    first = FakeApp(path)
    client = Shim(shim, profile)
    client.send(call_line(1))
    first.accept()
    first.reply(first.next_call())
    report(client.read().get("id") == 1, "[MCP-128] the first call links and is answered")
    client.send(call_line(2, "tap", {"window": 3, "x": 0.5, "y": 0.5}))
    first.next_call()
    first.close("quitting")
    first.quit()
    error = failure(client.read())
    report(error.get("code") == "connection_lost" and error.get("sent") == "unknown",
           "[MCP-128] a call in flight when the app goes fails connection_lost, sent: unknown")

    second = FakeApp(path)
    client.send(call_line(3, "tap", {"window": 3, "x": 0.5, "y": 0.5}))
    second.accept()
    error = failure(client.read())
    report(error.get("code") == "connection_lost" and error.get("sent") is False,
           "[MCP-128] the next call links again but is not sent: old window ids are not valid")
    client.send(call_line(4, "list_windows"))
    second.reply(second.next_call())
    report(client.read().get("id") == 4 and [m["id"] for m in second.calls] == [4],
           "[MCP-128] the call after it goes through, and the new app never saw a tap")
    report([m["id"] for m in first.calls] == [1, 2], "[MCP-128] no call was sent twice")
    report(not any(m.get("method", "").startswith("notifications/contigua") for m in client.seen),
           "[MCP-129] the closing line is not relayed")
    code, err = client.finish()
    report(code == 1 and "was not sent" in err, "[MCP-11] the exit names the last link failure")
    second.close()
    second.quit()


def check_silent_close(shim, profile, path):
    app = FakeApp(path)
    client = Shim(shim, profile)
    client.send(call_line(1))
    client.proc.stdin.close()
    app.accept()
    app.next_call()
    app.close()
    error = failure(client.read())
    client.proc.wait(timeout=15)
    err = client.proc.stderr.read().decode("utf-8", "replace")
    report(error.get("code") == "connection_lost" and client.proc.returncode == 1
           and "contigua-mcp: The connection to Contigua ended" in err,
           "[MCP-11] a connection that ends with a call owed exits 1 with a sentence")
    app.quit()


def check_disconnect(shim, profile, path):
    app = FakeApp(path)
    client = Shim(shim, profile)
    client.send(call_line(1))
    app.accept()
    app.next_call()
    app.close("disconnected")
    report(failure(client.read()).get("code") == "disconnected",
           "[MCP-129] Disconnect agent ends the running call as disconnected")
    client.send(call_line(2))
    error = failure(client.read())
    linked = True
    try:
        app.accept(timeout=1)
    except OSError:
        linked = False
    report(error.get("code") == "disconnected" and error.get("sent") is False and not linked,
           "[MCP-128] after Disconnect agent the shim never links again")
    client.send(b'{"jsonrpc":"2.0","id":3,"method":"tools/list"}\n')
    report(len((client.read().get("result") or {}).get("tools") or []) > 0,
           "[MCP-128] a disconnected shim still lists the tools")
    client.finish()
    app.quit()


def check_refused(shim, profile, path):
    app = FakeApp(path)
    client = Shim(shim, profile)
    client.send(call_line(1))
    app.accept()
    app.close("too_many_clients")
    error = failure(client.read())
    report(error.get("code") == "too_many_clients" and error.get("sent") is False,
           "[MCP-129] a refused connection fails too_many_clients, sent: false")
    client.send(call_line(2))
    app.accept()
    app.reply(app.next_call())
    report(client.read().get("id") == 2, "[MCP-129] the next call tries again")
    client.finish()
    app.close()
    app.quit()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shim", required=True)
    parser.add_argument("--profile", required=True)
    args = parser.parse_args()

    check_help(args.shim)
    check_unknown_argument(args.shim)
    check_piped_initialize(args.shim, args.profile)
    check_live_call(args.shim, args.profile)

    # A profile of the suite's own, which no app runs under. 32 characters is
    # the longest a profile name can be.
    test_profile = args.profile[:23] + "-shimtest"
    made = not os.path.isdir(support_dir(test_profile))
    os.makedirs(support_dir(test_profile), exist_ok=True)
    path = sock_path(test_profile)
    try:
        check_nothing_to_link_to(args.shim, test_profile)
        check_lost_and_restarted(args.shim, test_profile, path)
        check_silent_close(args.shim, test_profile, path)
        check_disconnect(args.shim, test_profile, path)
        check_refused(args.shim, test_profile, path)
    finally:
        if made:
            try:
                os.rmdir(support_dir(test_profile))
            except OSError:
                pass

    print("DRIVER passed=%d failed=%d" % (PASSED, FAILED))
    return 1 if FAILED else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print("FAIL " + repr(error))
        sys.exit(1)
