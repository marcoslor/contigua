#!/usr/bin/env python3
"""One agent session across a restart of the real app (MCP-128).

`check_mcp` (macos/scripts/e2e/system.sh) runs this beside the app, quits the
app when `<go>/inflight` appears and launches it again when `<go>/down` does.
The session keeps one shim throughout. Prints PASS/FAIL lines and a
`DRIVER passed=` summary like the suites.
"""

import argparse
import json
import os
import sys
import time

import common
from common import MCP, events, mode, report


def error_of(result):
    return json.loads(common.text_block(result)).get("error") or {} if result.get("isError") else {}


def touch(folder, name):
    with open(os.path.join(folder, name), "w"):
        pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shim", required=True)
    parser.add_argument("--profile", required=True)
    parser.add_argument("--events", required=True)
    parser.add_argument("--go", required=True, help="the folder the two sides meet in")
    args = parser.parse_args()

    client = MCP(args.shim, args.profile)
    try:
        deadline = time.time() + 60
        while not client.text("phone_status").get("connected"):
            if time.time() > deadline:
                raise RuntimeError("the phone never connected")
            time.sleep(0.5)
        window = client.text("open_app", {"app": "com.android.settings"})["window"]

        # A tap whose settle the phone never answers: the app quits with the call in flight.
        mode(args, "ignore-ui-settle")
        since = time.time()
        waiting = client.send("tools/call", {"name": "tap", "arguments": {"window": window, "x": 0.4, "y": 0.3}})

        def downs():
            return [e for e in events(args.events) if e.get("ev") == "input" and e.get("kind") == "touch"
                    and e.get("action") == 0 and (e.get("ts") or 0) >= since]
        while not downs() and time.time() < since + 15:
            time.sleep(0.05)
        touch(args.go, "inflight")
        lost = error_of(client.reply(waiting, 30)["result"])
        report(lost.get("code") == "connection_lost" and lost.get("sent") == "unknown",
               "[MCP-128] a tap in flight when Contigua quits fails connection_lost, sent: unknown")
        mode(args)

        # The quit takes a moment; the socket goes with it.
        gone = {}
        deadline = time.time() + 20
        while time.time() < deadline:
            gone = error_of(client.tool("phone_status"))
            if gone.get("code") == "app_not_running":
                break
            time.sleep(0.25)
        report(gone.get("code") == "app_not_running" and gone.get("sent") is False,
               "[MCP-128] with the setting on and Contigua closed a call fails app_not_running")
        touch(args.go, "down")

        back = {}
        deadline = time.time() + 60
        while time.time() < deadline:
            back = error_of(client.tool("tap", {"window": window, "x": 0.4, "y": 0.3}))
            if back.get("code") != "app_not_running":
                break
            time.sleep(0.25)
        report(back.get("code") == "connection_lost" and back.get("sent") is False,
               "[MCP-128] the first call to the new app is not sent: old window ids are not valid")
        report("connected" in client.text("phone_status"),
               "[MCP-128] the session goes on in the new app with no restart of its shim")
        time.sleep(0.5)
        report(len(downs()) == 1, "[MCP-128] the phone saw the tap once (%d)" % len(downs()))
    finally:
        client.close()
    print("DRIVER passed=%d failed=%d" % (common.PASSED, common.FAILED))
    return 1 if common.FAILED else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:
        print("FAIL [MCP-128] relink: %r" % error)
        sys.exit(1)
