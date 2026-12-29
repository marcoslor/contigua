#!/usr/bin/env bash
# mcpsteps — one boot proves the agent's newer calls on the real shell server
# (emulator): several steps in one call, stopping at a step that fails
# (MCP-135), only what changed (MCP-136), the phone's notifications (MCP-137)
# and its clipboard (MCP-138), each of the last two off until switched on.
#
#   bash tools/emulator/mcpsteps.sh --check    # rehearse: no device, no boot
#   timeout 2700 bash tools/emulator/mcpsteps.sh
#
# Build the APK and the e2e Mac app first, in their own heavy steps.
#
# On the one boot: start.sh --no-build, pair the e2e Mac app through the real
# prompt, then over MCP drive the Clock, and read a notification and a clip the
# debug build puts there. The two switches are set in this test profile's
# defaults only. Pass/fail, counts and timings only: no screen text is printed.
# Kills the emulator with `adb -s emulator-5554 emu kill`.
set -uo pipefail

MODE=run
for arg in "$@"; do
    case "$arg" in
        --check) MODE=check ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) echo "mcpsteps.sh: unknown flag $arg" >&2; exit 2 ;;
    esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/lib.sh"

WORK="${PD_MCPSTEPS_WORK:-/tmp/pd-mcpsteps-emu}"
BUNDLE="$ROOT/macos/build/e2e/Contigua.app"
APP="$BUNDLE/Contents/MacOS/Contigua"
SHIM="$BUNDLE/Contents/Helpers/contigua-mcp"
POC="$ROOT/tools/emulator/poc.py"
PROFILE="${PD_MCPSTEPS_PROFILE:-mcpsteps}"
SUPPORT="$HOME/Library/Application Support/Contigua-$PROFILE"
APP_PID=""
TAP_PID=""
FAIL=0

ok() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }
say() { printf '[mcpsteps] %s\n' "$*"; }

wait_for() { # wait_for <seconds> <command...>
    local deadline=$(( $(date +%s) + $1 ))
    shift
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if "$@"; then return 0; fi
        sleep 0.25
    done
    return 1
}

if [ "$MODE" = check ]; then
    CHECK_FAIL=0
    cfail() { echo "MCPSTEPS CHECK FAIL: $*"; CHECK_FAIL=1; }
    [ "$SERIAL" = "emulator-5554" ] || cfail "serial '$SERIAL' is not emulator-5554"
    bash -n "$0" || cfail "bash -n $0"
    [ -x "$APP" ] || cfail "no e2e Mac app at $APP"
    [ -x "$SHIM" ] || cfail "no MCP shim at $SHIM"
    if [ -x "$APP" ]; then
        stale="$(find "$ROOT/macos/Sources" -type f -newer "$APP" -print -quit 2>/dev/null)"
        [ -z "$stale" ] || cfail "the Mac app is older than $stale"
    fi
    APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
    [ -f "$APK" ] || cfail "no debug APK at $APK (build it first)"
    [ "$CHECK_FAIL" -eq 0 ] && { echo "MCPSTEPS CHECK PASS: one boot, $SERIAL, profile $PROFILE"; exit 0; }
    exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK"
exec > >(tee "$WORK/mcpsteps.out") 2>&1

stop_app() {
    if [ -n "$APP_PID" ]; then
        kill "$APP_PID" 2>/dev/null || true
        for _ in $(seq 1 20); do kill -0 "$APP_PID" 2>/dev/null || break; sleep 0.1; done
        kill -9 "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
        APP_PID=""
    fi
}

cleanup() {
    local trap_rc=$?
    stop_app
    [ -n "$TAP_PID" ] && kill "$TAP_PID" 2>/dev/null || true
    "$ADB" -s "$SERIAL" forward --remove "tcp:$PORT" >/dev/null 2>&1 || true
    # The only allowed kill: this emulator's own console.
    "$ADB" -s "$SERIAL" emu kill >/dev/null 2>&1 || true
    exit "$trap_rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

bring_app_forward() {
    emu shell am start -n app.contigua/.app.MainActivity >/dev/null 2>&1 || true
    local start
    start="$(date +%s)"
    while [ $(( $(date +%s) - start )) -lt 60 ]; do
        if emu shell dumpsys activity activities 2>/dev/null |
            grep -Eq 'ResumedActivity:.*contigua/[^ ]*app\.MainActivity'; then
            sleep 2
            return 0
        fi
        sleep 1
    done
    return 1
}

pin_stored() {
    local pins="$SUPPORT/pins.json"
    [ -s "$pins" ] && grep -Eq '"phoneFingerprintHex" *: *"[0-9a-fA-F]{64}"' "$pins"
}

pair_mac_once() { # pair_mac_once <attempt>
    local attempt="$1"
    bring_app_forward || return 1
    "$PYTHON" "$POC" --addr "127.0.0.1:$PORT" --serial "$SERIAL" --adb "$ADB" \
        wait-prompt --timeout 90 --stale none --evidence "$WORK/pair-$attempt" \
        > "$WORK/mac-prompt-$attempt.log" 2>&1 &
    TAP_PID=$!
    "$APP" --profile "$PROFILE" --background --connect "127.0.0.1:$PORT" \
        --open-phone --quit-after 100 > "$WORK/app-pair-$attempt.log" 2>&1 &
    APP_PID=$!
    wait_for 100 pin_stored || true
    local paired=0
    pin_stored && paired=1
    sleep 1
    stop_app
    wait "$TAP_PID" 2>/dev/null || true
    TAP_PID=""
    [ "$paired" = 1 ]
}

app_connected() {
    /usr/bin/log show --last 3m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null |
        grep -q "hello --welcome--> welcomed"
}

# --- boot -------------------------------------------------------------------
bash "$HERE/start.sh" --no-build > "$WORK/start.log" 2>&1
if [ $? -ne 0 ]; then tail -30 "$WORK/start.log"; bad "start.sh --no-build failed"; exit 1; fi
ok "booted the real server"

rm -rf "$SUPPORT"
# #218: a fresh run starts from no remembered phone: the profile's defaults
# (its clientId, remembered phone and cached address) go with its keys.
defaults delete "app.contigua.mac.$PROFILE" >/dev/null 2>&1 || true
mkdir -p "$SUPPORT"
PAIRED=0
for attempt in 1 2; do
    if pair_mac_once "$attempt"; then PAIRED=1; break; fi
    say "pair attempt $attempt failed"
    stop_app
    sleep 3
done
[ "$PAIRED" = 1 ] && ok "the Mac app paired" || { bad "the Mac app did not pair"; exit 1; }

DEVICE="$("$PYTHON" -c 'import json, sys; print(json.load(open(sys.argv[1]))[0]["deviceId"])' "$SUPPORT/pins.json")"
[ -n "$DEVICE" ] || { bad "no device id in the pins"; exit 1; }

run_app() { # run_app <log name>
    # --share-log records the banners in a file: none reaches this Mac's own
    # Notification Center.
    "$APP" --profile "$PROFILE" --background --mcp-enable --share-log "$WORK/share.log" \
        --connect "127.0.0.1:$PORT" --quit-after 400 > "$WORK/$1.log" 2>&1 &
    APP_PID=$!
    wait_for 60 app_connected
}

agent() { # agent <off|on>
    "$PYTHON" - "$ROOT/macos/scripts/mcp" "$SHIM" "$PROFILE" "$1" "$CLIP" <<'PY'
import json, sys, time
sys.path.insert(0, sys.argv[1])
from common import MCP
shim, profile, phase, clip = sys.argv[2:6]
fails = 0


def report(good, text):
    global fails
    print(("PASS " if good else "FAIL ") + text)
    fails += 0 if good else 1
    sys.stdout.flush()


def call(name, args=None, timeout=60):
    """The answer object, and the error object when the call failed."""
    reply = client.tool(name, args or {}, timeout=timeout)
    if reply.get("isError"):
        return {}, json.loads(reply["content"][0]["text"]).get("error", {})
    return reply.get("structuredContent") or {}, None


def applied(before, changes, now):
    """Every line changes adds is on the new screen; every one it drops was on the old."""
    new, old = now.split("\n"), before.split("\n")
    for line in changes.split("\n") if changes else []:
        mark, words = line[:2], line[2:]
        if mark not in ("+ ", "- ", "~ ") or words not in (old if mark == "- " else new):
            return False
    return True


def switched_off():
    for name, tag in (("list_notifications", "MCP-137"), ("read_clipboard", "MCP-138")):
        answer, error = call(name)
        report(error is not None and error.get("code") == "switched_off" and not answer,
               "[%s] %s with its switch off is refused (%s)" % (tag, name, (error or {}).get("code")))


def steps_and_changes():
    apps, deadline = [], time.time() + 60
    while time.time() < deadline and not apps:
        apps = call("list_apps")[0].get("apps") or []
        time.sleep(0 if apps else 0.5)
    clock = [a["package"] for a in apps if "deskclock" in a.get("package", "").lower()]
    report(bool(clock), "the phone has a Clock (%d apps)" % len(apps))
    if not clock:
        return
    window = call("open_app", {"app": clock[0]})[0].get("window")
    # The rig's first reads after pairing can fail (#254), and its first launch
    # draws a few frames a second: the steps start on a screen that reads.
    opened, tree = time.time(), {}
    while time.time() - opened < 60 and not tree.get("text"):
        tree = call("ui_tree", {"window": window, "wait": "settle"})[0]
        time.sleep(0 if tree.get("text") else 1)
    report(bool(tree.get("text")), "the Clock's screen reads, %.1f s after it opened" % (time.time() - opened))

    started = time.time()
    answer, error = call("run_steps", {"window": window, "steps": [
        {"tool": "tap", "target": {"text": "Timer"}},
        {"tool": "tap", "target": {"text": "Alarm"}},
        {"tool": "wait", "text": "add alarm", "timeoutMs": 8000}]}, timeout=70)
    report(error is None and answer.get("finished") == answer.get("of") == 3
           and [s.get("action") for s in answer.get("steps") or []] == ["tap", "tap", "wait"]
           and "stopped" not in answer and "add alarm" in (answer.get("text") or "").lower(),
           "[MCP-135] three steps finish in one call of %.2f s and the last screen comes back (%s of %s, %s)"
           % (time.time() - started, answer.get("finished"), answer.get("of"), json.dumps(error or answer.get("stopped"))))

    answer, error = call("run_steps", {"window": window, "steps": [
        {"tool": "tap", "target": {"text": "Stopwatch"}},
        {"tool": "tap", "target": {"text": "zq no such words qz"}},
        {"tool": "tap", "target": {"text": "Alarm"}}]}, timeout=70)
    stopped = answer.get("stopped") or {}
    report(answer.get("finished") == 1 and stopped.get("step") == 2 and stopped.get("reason") == "failed"
           and (stopped.get("error") or {}).get("code") == "not_found",
           "[MCP-135] a step that finds nothing stops the run at step 2 (step %s, %s, %s)"
           % (stopped.get("step"), stopped.get("reason"), (stopped.get("error") or {}).get("code")))
    report("add alarm" not in (answer.get("text") or "add alarm").lower(),
           "[MCP-135] the step after it was not sent: the Stopwatch is still up")

    before = call("ui_tree", {"window": window})[0]
    answer, error = call("tap", {"window": window, "target": {"text": "Alarm"}, "observe": "changes"})
    now = call("ui_tree", {"window": window})[0]
    if "changes" in answer:
        report(answer.get("since") == before.get("snapshot") and answer["changes"] != ""
               and applied(before["text"], answer["changes"], now["text"]),
               "[MCP-136] a tap to another tab answers its changes against the last screen (%d of %d bytes)"
               % (len(answer["changes"].encode()), len(now["text"].encode())))
    else:
        # Nothing the two tabs share: the whole screen is the shorter answer.
        report(error is None and bool(answer.get("text")),
               "[MCP-136] a tap to another tab answers the whole screen when changes would be longer")
    # The Clock's alarm cards are named Alarm too: the Stopwatch has one control
    # of its name, the chosen tab, under a title that says the same (MCP-133).
    call("tap", {"window": window, "target": {"text": "Stopwatch"}})
    now = call("ui_tree", {"window": window})[0]
    answer, error = call("tap", {"window": window, "target": {"text": "Stopwatch"}, "observe": "changes"})
    size = len(answer.get("changes", "").encode())
    report("changes" in answer and "text" not in answer and size * 4 < len(now["text"].encode()),
           "[MCP-136] a tap that changes little answers little (%d bytes, the screen has %d, %s)"
           % (size, len(now["text"].encode()), (error or {}).get("code")))
    call("close_window", {"window": window})


def personal():
    found, deadline = {}, time.time() + 30
    while time.time() < deadline and not found.get("total"):
        found, error = call("list_notifications", {"query": "verification"})
        time.sleep(0 if found.get("total") else 0.5)
    rows = found.get("notifications") or [{}]
    report(found.get("total") == 1 and rows[0].get("package") == "app.contigua"
           and "482913" in (rows[0].get("text") or "") and isinstance(rows[0].get("agoMs"), int),
           "[MCP-137] the posted code is found by a word of it (total %s, age known: %s, %s)"
           % (found.get("total"), isinstance(rows[0].get("agoMs"), int), (error or {}).get("code")))
    none, error = call("list_notifications", {"query": "zq no such words qz"})
    report(error is None and none.get("total") == 0 and none.get("notifications") == [],
           "[MCP-137] a word in none of them finds none")

    started = time.time()
    answer, error = call("read_clipboard")
    report(answer.get("kind") == "text" and answer.get("text") == clip,
           "[MCP-138] the phone's clip is read whole in %.2f s (kind %s, %s)"
           % (time.time() - started, answer.get("kind"), (error or {}).get("code")))


client = MCP(shim, profile)
try:
    client.request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                  "clientInfo": {"name": "mcpsteps-emu", "version": "1"}}, timeout=30)
    client.notify("notifications/initialized")
    if phase == "off":
        switched_off()
        steps_and_changes()
    else:
        personal()
finally:
    client.close()
sys.exit(1 if fails else 0)
PY
}

CLIP="pdsteps4417"
SUITE="app.contigua.mac.$PROFILE"
listener_enabled() {
    emu shell settings get secure enabled_notification_listeners 2>/dev/null | tr -d '\r' | grep -q 'app.contigua'
}

# --- both switches off, as they come ------------------------------------------
run_app app-off && ok "the Mac app is connected" || { bad "no welcome"; exit 1; }
agent off || FAIL=$((FAIL + 1))
stop_app

# --- switched on for this test profile ----------------------------------------
defaults write "$SUITE" automation.readNotifications -bool YES
defaults write "$SUITE" automation.readClipboard -bool YES
defaults write "$SUITE" "notify.$DEVICE" -bool YES
emu shell cmd notification allow_listener app.contigua/app.contigua.app.PdNotificationListener >/dev/null 2>&1
wait_for 20 listener_enabled && ok "the test phone lets Contigua read notifications" || bad "no notification access"
run_app app-on && ok "the Mac app is connected again" || { bad "no second welcome"; exit 1; }
debug_broadcast app.contigua.DEBUG_NOTIFY --es kind code --ei id 7001 > "$WORK/broadcast.log" ||
    bad "the test notification was not posted"
emu shell am start -W -n app.contigua/.app.PasteDebugActivity --es field plain \
    --es action copy --es text "$CLIP" > "$WORK/clip.log" 2>&1 || bad "the test clip was not copied"
sleep 2
agent on || FAIL=$((FAIL + 1))
for word in 482913 "$CLIP"; do
    if grep -rqF -- "$word" "$WORK/share.log" "$WORK/app-on.log" 2>/dev/null; then
        bad "[MCP-14] the Mac app's log carries what the agent read"
    fi
done
stop_app
[ "$FAIL" -eq 0 ] && say "MCPSTEPS EMULATOR PASS" || say "MCPSTEPS EMULATOR FAIL: $FAIL"
exit "$([ "$FAIL" -eq 0 ] && echo 0 || echo 1)"
