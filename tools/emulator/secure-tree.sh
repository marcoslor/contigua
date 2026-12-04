#!/usr/bin/env bash
# secure-tree: docs/PROTOCOL.md "UI tree" item 12 on a real shell server
# (MCP-119 #411, MCP-120 #410). ONE emulator boot.
#
#   bash tools/emulator/secure-tree.sh --check   # rehearse: no device, no boot
#   bash tools/emulator/secure-tree.sh           # boot, pair, prove, kill
#
# 1. An app window (Settings) gets the debug build's PasteDebugActivity on its
#    virtual display with FLAG_SECURE (`--ez secure true`): `ui.tree`,
#    `ui.press` and `ui.type` answer `secure`, nothing is typed into its field,
#    and the window list the phone reads shows a secure, visible window on
#    that display. Restarted without the flag, the same window's tree reads.
# 2. The Phone Mirror of the unlocked rig reads; the rig is then locked
#    (lock.sh: the rig PIN, screen off) and the mirror's `ui.tree`, `ui.press`
#    and `ui.type` answer `locked`, while the app window's `ui.tree` still reads.
# Output is codes, counts, ids and states only: never a label or a package.
# The APK must already be built (K1's :app:assembleDebug); start.sh --no-build.
set -uo pipefail

MODE=boot
case "${1:-}" in
  --check) MODE=check ;;
  "") ;;
  *) echo "[secure-tree] error: unknown flag $1" >&2; exit 2 ;;
esac

. "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"
OUT="${CONTIGUA_SECURE_TREE_OUT:-$CACHE_DIR/secure-tree}"
mkdir -p "$OUT"
CLIENT="$OUT/secure_tree_proof.py"
APK="android/app/build/outputs/apk/debug/app-debug.apk"

cat > "$CLIENT" <<'PY'
import argparse, os, re, subprocess, sys, time

FAILS = []
SEQ = [100]
PROTO = [None]
ARGS = [None]


def line(kind, tag, msg):
    print("%s [%s] %s" % (kind, tag, msg), flush=True)
    if kind == "FAIL":
        FAILS.append(tag)


def check(ok, tag, msg):
    line("PASS" if ok else "FAIL", tag, msg)


def adb(*args, timeout=30):
    a = ARGS[0]
    out = subprocess.run([a.adb, "-s", a.serial] + list(args), capture_output=True, text=True,
                         timeout=timeout)
    return out.stdout


def expect(client, deckctl, want, timeout, states=None):
    """The next JSON message of type [want]; `state` messages seen on the way are kept."""
    proto = PROTO[0]
    deadline = time.time() + timeout
    while time.time() < deadline:
        frame = client.recv(max(0.05, deadline - time.time()))
        if frame is deckctl.TIMEOUT:
            break
        if frame is None:
            raise RuntimeError("the phone closed the session")
        if frame.type != proto.TYPE_JSON:
            continue
        msg = proto.unpack_json(frame)
        if msg.get("t") == "state" and states is not None:
            states.append(msg)
        if msg.get("t") == want:
            return msg
    return {}


STATES = []


def request(client, deckctl, obj, timeout=10):
    SEQ[0] += 1
    obj = dict(obj, seq=SEQ[0])
    client.send_json(obj)
    deadline = time.time() + timeout
    while time.time() < deadline:
        msg = expect(client, deckctl, obj["t"], max(0.1, deadline - time.time()), STATES)
        if not msg or msg.get("seq") == obj["seq"]:
            return msg
    return {}


def debug_log():
    return adb("logcat", "-d", "-s", "PasteDebug:I")


def start_debug(display, secure):
    """PasteDebugActivity on [display], its plain field focused; True once it says ready."""
    adb("logcat", "-c")
    adb("shell", "am", "start", "-W", "--display", str(display), "--activity-clear-top",
        "-n", "app.contigua/.app.PasteDebugActivity", "--es", "field", "plain",
        "--ez", "secure", "true" if secure else "false", timeout=40)
    want = "ready field=plain item=keep secure=%s" % ("true" if secure else "false")
    deadline = time.time() + 10
    while time.time() < deadline:
        if want in debug_log():
            return True
        time.sleep(0.3)
    return False


WINDOWS_DUMP = ("dumpsys window windows | grep -E "
                "'^ *Window #|^ *mDisplayId=|mAttrs=|fl=|isVisible='")


def window_counts(display):
    """(windows, secure visible windows) on [display] in the list the phone reads; no names."""
    text = adb("shell", WINDOWS_DUMP)
    windows, secure, cur = 0, 0, None

    def close(w):
        nonlocal windows, secure
        if w and w["d"] == display:
            windows += 1
            if w["s"] and w["v"]:
                secure += 1

    for raw in text.splitlines():
        if re.match(r"^\s*Window #\d+ Window\{", raw):
            close(cur)
            cur = {"d": -1, "s": False, "v": True}
            continue
        if cur is None:
            continue
        m = re.match(r"^\s*mDisplayId=(\d+)", raw)
        if m:
            cur["d"] = int(m.group(1))
        m = re.search(r"\bfl=(0x[0-9a-fA-F]+)", raw)
        if m and int(m.group(1), 16) & 0x2000:
            cur["s"] = True
        m = re.match(r"^\s*fl=(.*)$", raw)
        if m and "SECURE" in m.group(1).split():
            cur["s"] = True
        m = re.search(r"\bisVisible=(true|false)", raw)
        if m:
            cur["v"] = m.group(1) == "true"
    close(cur)
    return windows, secure


def three(client, deckctl, stream):
    """ui.tree, ui.press (k 1) and ui.type on [stream]: their (ok, code) pairs."""
    t = request(client, deckctl, {"t": "ui.tree", "stream": stream})
    p = request(client, deckctl, {"t": "ui.press", "stream": stream, "k": 1})
    y = request(client, deckctl, {"t": "ui.type", "stream": stream, "text": "1234"})
    return [(r.get("ok"), r.get("code"), "nodes" in r) for r in (t, p, y)]


def server_lines():
    return [l for l in adb("logcat", "-d", "-s", "ContiguaSvc:I").splitlines()
            if re.search(r"ui\.(tree|press|type) stream=\d+.*failed=(secure|locked)", l)]


def main():
    ap = argparse.ArgumentParser()
    for name in ("--host", "--state", "--wt", "--adb", "--serial", "--lock"):
        ap.add_argument(name, required=True)
    ap.add_argument("--port", type=int, required=True)
    args = ap.parse_args()
    ARGS[0] = args
    sys.path.insert(0, os.path.join(args.wt, "tools", "fakephone"))
    import deckctl
    import proto
    PROTO[0] = proto

    sdk = adb("shell", "getprop", "ro.build.version.sdk").strip()
    line("INFO", "rig", "API %s" % sdk)
    state = deckctl.ClientState(args.state)
    client = deckctl.open_session(args.host, args.port, state, None, busy_retries=40)

    # --- 1. a FLAG_SECURE activity on an app window's virtual display ------
    client.send_json({"t": "window.open", "stream": 1, "pkg": "com.android.settings",
                      "w": 720, "h": 1280, "dpi": 320})
    opened = expect(client, deckctl, "window.opened", 40, STATES)
    display = opened.get("displayId")
    check(isinstance(display, int) and display > 0, "MCP-120", "app window open on display %s" % display)
    if not isinstance(display, int) or display <= 0:
        return 1
    time.sleep(2)
    check(start_debug(display, True), "MCP-120", "the secure activity started on display %d" % display)
    time.sleep(1.5)
    windows, secure = window_counts(display)
    check(secure >= 1, "MCP-120", "display %d: %d windows, %d secure and visible (dumpsys, as the phone reads)"
          % (display, windows, secure))
    adb("logcat", "-c")
    got = three(client, deckctl, 1)
    check(all(r[:2] == (False, "secure") and not r[2] for r in got), "MCP-120",
          "app window on the secure display: tree/press/type = %s" % [r[1] for r in got])
    time.sleep(1)
    typed = [l for l in debug_log().splitlines() if "plain text length" in l]
    check(not typed, "MCP-120", "the secure field received nothing (%d text changes)" % len(typed))
    lines = server_lines()
    check(sum("failed=secure" in l for l in lines) == 3, "MCP-120",
          "server log: %d secure refusals, ids and codes only" % sum("failed=secure" in l for l in lines))

    check(start_debug(display, False), "MCP-120", "the same activity restarted without FLAG_SECURE")
    time.sleep(1.5)
    windows, secure = window_counts(display)
    tree = request(client, deckctl, {"t": "ui.tree", "stream": 1})
    check(secure == 0 and tree.get("ok") is True and len(tree.get("nodes") or []) > 0, "MCP-120",
          "not secure any more (%d secure windows): tree ok=%s nodes=%d"
          % (secure, tree.get("ok"), len(tree.get("nodes") or [])))

    # --- 2. the Phone Mirror of a locked phone ------------------------------
    client.send_json({"t": "window.open", "stream": 2, "mode": "phone", "w": 540, "h": 1170, "dpi": 160})
    mirror = expect(client, deckctl, "window.opened", 40, STATES)
    check(mirror.get("displayId") == 0, "MCP-119", "Phone Mirror open on display %s" % mirror.get("displayId"))
    time.sleep(2)
    tree = request(client, deckctl, {"t": "ui.tree", "stream": 2})
    check(tree.get("ok") is True, "MCP-119",
          "unlocked rig: mirror tree ok=%s code=%s" % (tree.get("ok"), tree.get("code")))

    locked = subprocess.run(["bash", args.lock], capture_output=True, text=True, timeout=120)
    check(locked.returncode == 0, "MCP-119", "rig locked (lock.sh rc=%d)" % locked.returncode)
    deadline = time.time() + 15
    while time.time() < deadline and not any(s.get("locked") is True for s in STATES[-3:]):
        expect(client, deckctl, "state", 1, STATES)
    last = STATES[-1] if STATES else {}
    check(last.get("locked") is True, "MCP-119",
          "the phone reports locked=%s source=%s" % (last.get("locked"), last.get("lockSource")))
    adb("logcat", "-c")
    got = three(client, deckctl, 2)
    check(all(r[:2] == (False, "locked") and not r[2] for r in got), "MCP-119",
          "locked rig, Phone Mirror: tree/press/type = %s" % [r[1] for r in got])
    lines = server_lines()
    check(sum("failed=locked" in l for l in lines) == 3, "MCP-119",
          "server log: %d locked refusals" % sum("failed=locked" in l for l in lines))
    tree = request(client, deckctl, {"t": "ui.tree", "stream": 1})
    check(tree.get("ok") is True, "MCP-119",
          "locked rig, app window: tree ok=%s nodes=%d (not refused for the lock)"
          % (tree.get("ok"), len(tree.get("nodes") or [])))

    for stream in (2, 1):
        client.send_json({"t": "window.close", "stream": stream})
    print("RESULT %s (%d failed: %s)" % ("PASS" if not FAILS else "FAIL", len(FAILS), ",".join(FAILS)))
    return 1 if FAILS else 0


if __name__ == "__main__":
    sys.exit(main())
PY

if [ "$MODE" = check ]; then
  rc=0
  bash -n "$0" || { echo "CHECK FAIL: bash -n"; rc=1; }
  "$PYTHON" -m py_compile "$CLIENT" || { echo "CHECK FAIL: py_compile"; rc=1; }
  [ -x "$ADB" ] || { echo "CHECK FAIL: no adb at $ADB"; rc=1; }
  [ -f "$APK" ] || { echo "CHECK FAIL: no $APK (K1 :app:assembleDebug)"; rc=1; }
  if device_present; then echo "CHECK FAIL: $SERIAL is already up"; rc=1; fi
  [ "$rc" = 0 ] && echo "CHECK OK"
  exit $rc
fi

if device_present; then echo "[secure-tree] abort: $SERIAL already up (not this run's)"; exit 2; fi
kill_emu() { "$ADB" -s "$SERIAL" emu kill >/dev/null 2>&1 || true; }
trap kill_emu EXIT
T0=$(date +%s)
bash "$REPO_ROOT/tools/emulator/start.sh" --no-build > "$OUT/start.log" 2>&1 \
  || { tail -30 "$OUT/start.log"; echo "[secure-tree] start.sh failed"; exit 1; }
echo "[secure-tree] booted in $(( $(date +%s) - T0 ))s"
STATE="$CACHE_DIR/deckctl-state-$(date +%s).json"
paired=0
for attempt in 1 2 3 4; do
  bash "$REPO_ROOT/tools/emulator/unlock.sh" >/dev/null 2>&1 || true
  if "$PYTHON" "$REPO_ROOT/tools/emulator/poc.py" --state "$STATE" --addr "127.0.0.1:$PORT" \
       --serial "$SERIAL" --adb "$ADB" pair > "$OUT/pair-$attempt.log" 2>&1; then paired=1; break; fi
  sleep 4
done
[ "$paired" = 1 ] || { echo "[secure-tree] pairing failed"; tail -5 "$OUT"/pair-*.log; exit 1; }
echo "[secure-tree] paired"
bash "$REPO_ROOT/tools/emulator/unlock.sh" > "$OUT/unlock.log" 2>&1 || true
"$PYTHON" "$CLIENT" --host 127.0.0.1 --port "$PORT" --state "$STATE" --wt "$REPO_ROOT" \
  --adb "$ADB" --serial "$SERIAL" --lock "$REPO_ROOT/tools/emulator/lock.sh" | tee "$OUT/proof.log"
rc=${PIPESTATUS[0]}
# The AVD keeps userdata: leave it as start.sh expects, unlocked with no rig PIN.
bash "$REPO_ROOT/tools/emulator/unlock.sh" >> "$OUT/unlock.log" 2>&1 || true
emu shell "locksettings clear --old ${CONTIGUA_PIN:-1234}" >/dev/null 2>&1 \
  && echo "[secure-tree] rig PIN cleared" || echo "[secure-tree] warn: rig PIN not cleared (start.sh clears it next boot)"
echo "[secure-tree] total $(( $(date +%s) - T0 ))s"
exit "$rc"
