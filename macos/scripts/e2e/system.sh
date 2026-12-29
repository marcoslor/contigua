# shellcheck shell=bash
# e2e/system.sh — system integrations: Spotlight (C12), intents, the MCP
# server, Focus -> Do Not Disturb, dnd-edge, panel-edge and controls.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- C12: Spotlight for phone apps ----------------------------------------

# spotlight_line — the app's newest Spotlight line from the last three minutes:
# "spotlight: indexing N apps" is the attempt, "spotlight: verified N of M ..."
# the proof that a CSSearchQuery found the items back, "spotlight: unavailable"
# the door being shut on this build.
spotlight_line() {
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND process == "Contigua"' 2>/dev/null \
        | grep -o 'spotlight: [A-Za-z][^"]*' | tail -1
}

# spotlight_refusal — what corespotlightd said when it refused the client, so a
# failed check names the gate instead of guessing at our code.
spotlight_refusal() {
    log show --last 3m \
        --predicate 'process == "corespotlightd" AND eventMessage CONTAINS "Rejecting bundle ID"' 2>/dev/null \
        | grep -o 'Rejecting bundle ID.*' | tail -1
}

# check_spotlight — the fake phone's apps reach the Spotlight index and come
# back through a CSSearchQuery within 30 s. CoreSpotlight only returns a
# bundle the items of that bundle, and mdfind cannot see CoreSpotlight items at
# all (macos/scripts/spotlight-probe.swift shows both), so the app itself asks
# its index back and logs the count; that line is the proof. The attempt alone
# is not: an index that silently holds nothing looked green here for months.
check_spotlight() {
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 60
    # The index follows the app list, and the query back gets up to 30 s.
    await_app 45 eval 'grep -qE "spotlight: (verified|unavailable)" <<< "$(spotlight_line)"'
    local line found total
    line="$(spotlight_line)"
    case "$line" in
        "spotlight: verified "*)
            found="$(sed -n 's/^spotlight: verified \([0-9]*\) of .*/\1/p' <<< "$line")"
            total="$(sed -n 's/^spotlight: verified [0-9]* of \([0-9]*\) apps.*/\1/p' <<< "$line")"
            if [ -n "$found" ] && [ "$found" -ge 1 ]; then
                ok "[SPOT-1] a CSSearchQuery found $found of $total phone apps in the Spotlight index"
            else
                bad "[SPOT-1] the app indexed $total apps but found none of them back in the index"
            fi
            ;;
        "spotlight: unavailable"*)
            bad "[SPOT-2] CoreSpotlight refused this build (${line#spotlight: }); daemon: $(spotlight_refusal)"
            ;;
        *)
            bad "[SPOT-1] the app never confirmed its apps are in the index (last line: ${line:-none}); daemon: $(spotlight_refusal)"
            ;;
    esac
    stop_fakephone
}

# --- Intents (Siri, Shortcuts, Spotlight actions) -------------------------

# intent_event <name> [key value ...] — the last JSON line the app logged for
# that intent (and matching fields), as JSON. The app writes one per intent.
intent_event() {
    python3 - "$WORK/app.log" "$@" <<'PY'
import json, sys
log, name = sys.argv[1], sys.argv[2]
want = dict(zip(sys.argv[3::2], sys.argv[4::2]))
found = None
try:
    lines = open(log, errors="replace")
except OSError:
    sys.exit(1)
for raw in lines:
    raw = raw.strip()
    if not raw.startswith("{"):
        continue
    try:
        event = json.loads(raw)
    except ValueError:
        continue
    if event.get("intent") == name and all(str(event.get(k)) == v for k, v in want.items()):
        found = event
if found is None:
    sys.exit(1)
print(json.dumps(found))
PY
}

# intent_field <json> <key> — the value as JSON ("null" when absent).
intent_field() {
    python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1]).get(sys.argv[2])))' "$1" "$2"
}

# drop_event_for <name> — the fakephone's drop event for that file, as JSON.
drop_event_for() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "drop" and event.get("files") \
            and event["files"][0].get("name") == sys.argv[2]:
        print(json.dumps(event))
        sys.exit(0)
sys.exit(1)
PY
}

# intents_metadata_ok — the built bundle carries Metadata.appintents with the
# six intents, the Focus filter, the manual DND intent, the two entities/queries
# and the provider's seven shortcuts (a plain JSON read; no Shortcuts app, no
# registration).
intents_metadata_ok() {
    python3 - "$E2E_BUNDLE/Contents/Resources/Metadata.appintents/extract.actionsdata" <<'PY'
import json, sys
try:
    with open(sys.argv[1]) as handle:
        data = json.load(handle)
except (OSError, ValueError):
    sys.exit(1)
actions = set(data.get("actions") or {})
intents = {"OpenPhoneAppIntent", "OpenPhoneScreenIntent", "PhoneBatteryIntent",
           "SendLinkToPhoneIntent", "SendFileToPhoneIntent", "RingPhoneIntent"}
shortcuts = data.get("autoShortcuts") or []
phrases = [p.get("key", "") for s in shortcuts for p in (s.get("phraseTemplates") or [])]
ok = actions == intents | {"ContiguaFocusFilter", "SetPhoneDNDIntent"} \
    and set(data.get("entities") or {}) >= {"PhoneEntity", "PhoneAppEntity"} \
    and set(data.get("queries") or {}) >= {"PhoneEntityQuery", "PhoneAppEntityQuery"} \
    and {s.get("actionIdentifier") for s in shortcuts} == intents | {"SetPhoneDNDIntent"} \
    and all(s.get("phraseTemplates") for s in shortcuts) \
    and any("${applicationName}" in p for p in phrases)
sys.exit(0 if ok else 1)
PY
}

# check_intents — the five intents through the same bridge Shortcuts runs
# (--debug-intent): open app/phone, link, 1 MiB file, battery live and after the
# phone is gone, and an unknown app as a human error with the app still alive.
check_intents() {
    # What the system reads, before anything starts (a fast plist/JSON read).
    intents_metadata_ok \
        && ok "INTENTS the bundle's Metadata.appintents lists 8 actions, 2 entities and 7 shortcuts" \
        || bad "INTENTS the bundle's Metadata.appintents is missing or incomplete ($E2E_BUNDLE)"
    clean
    start_fake || return 1
    python3 - "$WORK" <<'PY'
import os, sys
with open(os.path.join(sys.argv[1], "intent-1mb.bin"), "wb") as f:
    f.write(os.urandom(1024 * 1024))
PY
    launch --connect "127.0.0.1:$PORT" \
        --debug-intent "battery" \
        --debug-intent "open-app com.android.settings" \
        --debug-intent "open-app com.android.settings" \
        --debug-intent "open-phone" \
        --debug-intent "send-link https://example.com/intents" \
        --debug-intent "send-file $WORK/intent-1mb.bin" \
        --debug-intent "open-app org.example.missing" \
        --quit-after 120

    local line
    if wait_until 40 intent_event battery; then
        line="$(intent_event battery)"
        [ "$(intent_field "$line" ok)" = "true" ] \
            && [ "$(intent_field "$line" level)" = "87" ] \
            && [ "$(intent_field "$line" live)" = "true" ] \
            && [ "$(intent_field "$line" dialog)" = '"FakePhone: 87 %"' ] \
            && ok "INTENTS battery answers live from the phone's state (87 %)" \
            || bad "INTENTS live battery line is wrong: $line"
    else
        bad "INTENTS no battery line from the app"
    fi

    if wait_until 40 intent_event open-app args com.android.settings; then
        line="$(intent_event open-app args com.android.settings)"
        [ "$(intent_field "$line" ok)" = "true" ] \
            && [ "$(intent_field "$line" dialog)" = '"Opened Settings on FakePhone."' ] \
            && ok "INTENTS open-app ran the Spotlight open path (Settings)" \
            || bad "INTENTS open-app line is wrong: $line"
    else
        bad "INTENTS open-app com.android.settings produced no line"
    fi
    events_have '"pkg":"com.android.settings"' && events_have '"t":"window.open"' \
        && ok "INTENTS the phone opened a window for the app's package" \
        || bad "INTENTS the phone never received window.open for com.android.settings"
    [ "$(window_open_count com.android.settings)" = "1" ] \
        && ok "[WIN-2] INTENTS a second Open Phone App intent raised the window (one window.open)" \
        || bad "[WIN-2] INTENTS two intents sent $(window_open_count com.android.settings) window.open"

    if wait_until 30 intent_event open-phone; then
        line="$(intent_event open-phone)"
        [ "$(intent_field "$line" ok)" = "true" ] && events_have '"mode":"phone"' \
            && ok "INTENTS open-phone opened the whole-phone window" \
            || bad "INTENTS open-phone line is wrong: $line"
    else
        bad "INTENTS open-phone produced no line"
    fi

    if wait_until 40 intent_event send-link; then
        line="$(intent_event send-link)"
        [ "$(intent_field "$line" ok)" = "true" ] \
            && events_have '"ev":"link"' && events_have 'https://example.com/intents' \
            && ok "INTENTS send-link reached the phone through link.open" \
            || bad "INTENTS send-link line or phone event is wrong: $line"
    else
        bad "INTENTS send-link produced no line"
    fi

    if wait_until 40 intent_event send-file; then
        line="$(intent_event send-file)"
        [ "$(intent_field "$line" ok)" = "true" ] && [ "$(intent_field "$line" files)" = "1" ] \
            && ok "INTENTS send-file accepted the file (1 MiB)" \
            || bad "INTENTS send-file line is wrong: $line"
    else
        bad "INTENTS send-file produced no line"
    fi
    if wait_until 60 drop_event_for intent-1mb.bin; then
        local want
        want="$(shasum -a 256 "$WORK/intent-1mb.bin" | cut -c1-64)"
        drop_event_for intent-1mb.bin | python3 -c \
            'import json,sys; e=json.load(sys.stdin); f=e["files"][0]; sys.exit(0 if e["ok"] and f["size"]==1048576 and f["match"] and f["sha256"]==sys.argv[1] else 1)' "$want" \
            && ok "INTENTS the phone received intent-1mb.bin with a matching sha256 (${want:0:12}…)" \
            || bad "INTENTS the received file's sha256/size is wrong"
    else
        bad "INTENTS the phone never received intent-1mb.bin"
    fi

    if wait_until 30 intent_event open-app args org.example.missing; then
        line="$(intent_event open-app args org.example.missing)"
        [ "$(intent_field "$line" ok)" = "false" ] \
            && [ "$(intent_field "$line" error)" = '"app_not_found"' ] \
            && echo "$line" | grep -q "No phone app matches" \
            && ok "INTENTS an unknown app answers a human error (app_not_found)" \
            || bad "INTENTS unknown app line is wrong: $line"
    else
        bad "INTENTS unknown app produced no line"
    fi
    [ "$(e2e_app_pids | wc -l | tr -d ' ')" = "1" ] \
        && ok "INTENTS the app survived every intent (one instance)" \
        || bad "INTENTS the app died or a second instance appeared"

    # Battery after the phone is gone: the last value and its age, no wake.
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    sleep 65
    launch --connect "127.0.0.1:$PORT" --debug-intent "battery" --quit-after 12
    if wait_until 20 intent_event battery; then
        line="$(intent_event battery)"
        [ "$(intent_field "$line" ok)" = "true" ] \
            && [ "$(intent_field "$line" level)" = "87" ] \
            && [ "$(intent_field "$line" live)" = "false" ] \
            && echo "$line" | grep -qE '"FakePhone: 87 % (1|2) min ago"' \
            && ok "INTENTS battery after the phone left: last value and age" \
            || bad "INTENTS stale battery line is wrong: $line"
    else
        bad "INTENTS no battery line after the phone left"
    fi
    stop_app
}

# --- Automation server (MCP) -------------------------------------------------
# check_mcp — the app's private socket, the stdio shim and the 16 tools (15, and
# input_probe with --mcp-dev-tools): state,
# open an app, a screenshot, input frames, a link and a 1 MiB file. With the
# setting off a call must fail with the Settings hint. The peer-uid check
# cannot be exercised without a second local account; the unit tests cover the
# server, this run notes the skip.
check_mcp() {
    local shim="$E2E_BUNDLE/Contents/Helpers/contigua-mcp"
    local support="$HOME/Library/Application Support/Contigua-$PROFILE"
    local sock="$support/mcp.sock"
    if [ ! -x "$shim" ]; then
        bad "MCP the bundle has no Contents/Helpers/contigua-mcp"
        return 1
    fi
    clean
    # suite_act switches the phone's settle and close modes through this file
    # (fakephone.py --mode-file, plan T5).
    : > "$WORK/fake-mode"
    FAKE_ARGS="${FAKE_ARGS:-} --mode-file $WORK/fake-mode" start_fake || return 1
    rm -f "$sock"
    launch --connect "127.0.0.1:$PORT" --quit-after 60
    sleep 2
    if [ -S "$sock" ]; then
        bad "MCP a socket exists with the setting off"
    else
        local status=0
        printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"phone_status","arguments":{}}}' \
            | "$shim" --profile "$PROFILE" > "$WORK/shim-off.out" 2> "$WORK/shim-off.err" || status=$?
        if [ "$status" -ne 0 ] && grep -q 'automation_off' "$WORK/shim-off.out" && grep -q "Turn on Settings › AI agents in Contigua" "$WORK/shim-off.err"; then
            ok "[MCP-128] MCP with the setting off a call fails automation_off, the shim prints the Settings hint and exits non-zero"
        else
            bad "MCP off: status $status, stderr: $(head -1 "$WORK/shim-off.err")"
        fi
    fi
    stop_app

    python3 - "$WORK/mcp-1mb.bin" <<'PY'
import os, sys
with open(sys.argv[1], "wb") as f:
    f.write(os.urandom(1024 * 1024))
PY
    rm -rf "$WORK-control"; mkdir -p "$WORK-control"
    # --mcp-dev-tools lists input_probe (MCP-99); suite_core checks it is there.
    launch --mcp-enable --mcp-dev-tools --connect "127.0.0.1:$PORT" --quit-after 300 --debug-control "$WORK-control"
    if ! wait_until 30 test -S "$sock"; then
        bad "MCP --mcp-enable did not create $sock"
        stop_app
        return 1
    fi
    ok "MCP the setting on creates the private socket"
    # Every suite in macos/scripts/mcp/, in name order, through the driver: a
    # later suite needs no edit here. A suite with a check of its own
    # (MCP_OWN_CHECK) runs there instead.
    local suite name
    for suite in "$MACOS"/scripts/mcp/suite_*.py; do
        name="$(basename "$suite" .py)"; name="${name#suite_}"
        case " $MCP_OWN_CHECK " in *" $name "*) continue ;; esac
        mcp_run_suite "$name" "$shim"
    done
    ! grep -qiE "fatal|protocol error" "$WORK/app.log" 2>/dev/null \
        && ok "MCP the app logged no fatal/protocol error" \
        || bad "MCP the app log has fatal/protocol lines"
    mcp_relink "$shim" "$sock"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    skip "MCP a second uid" "needs another local account; the peer uid check is unit-tested"
}

# The suites of macos/scripts/mcp/ that run as their own e2e check, not
# inside check_mcp: `hidden` is check_mcp_hidden.
MCP_OWN_CHECK="hidden"

# mcp_relink <shim> <socket> — one agent session kept across a quit and a
# relaunch of the app (MCP-128, relink.py).
mcp_relink() {
    local shim="$1" sock="$2" go="$WORK/relink" pid
    rm -rf "$go"; mkdir -p "$go"
    "$FAKE_PY" "$MACOS/scripts/mcp/relink.py" --shim "$shim" --profile "$PROFILE" \
        --events "$WORK/events.jsonl" --go "$go" > "$WORK/mcp-relink.log" 2>&1 &
    pid=$!
    if wait_until 90 test -e "$go/inflight"; then
        stop_app
        wait_until 30 test -e "$go/down"
        launch --mcp-enable --mcp-dev-tools --connect "127.0.0.1:$PORT" --quit-after 120
        wait_until 30 test -S "$sock" || bad "[MCP-128] MCP the relaunched app made no socket"
    else
        bad "[MCP-128] MCP relink never had a call in flight"
        kill "$pid" 2>/dev/null
    fi
    wait "$pid" || { say "mcp relink output:"; cat "$WORK/mcp-relink.log"; }
    mcp_fold_report "$WORK/mcp-relink.log"
}

# mcp_run_suite <name> <shim> — one suite through the driver, against the app
# and fake phone already running; its PASS/FAIL lines become ok/bad.
mcp_run_suite() {
    local name="$1" shim="$2"
    if "$FAKE_PY" "$MACOS/scripts/mcp/driver.py" --suite "$name" \
            --shim "$shim" --profile "$PROFILE" --events "$WORK/events.jsonl" \
            --file "$WORK/mcp-1mb.bin" --link "https://example.com/mcp" \
            --control "$WORK-control" \
            > "$WORK/mcp-suite-$name.log" 2>&1; then
        :
    else
        say "mcp suite $name output:"; cat "$WORK/mcp-suite-$name.log"
    fi
    mcp_fold_report "$WORK/mcp-suite-$name.log"
}

# mcp_fold_report <log> — a suite's PASS/FAIL lines as ok/bad.
mcp_fold_report() {
    local log="$1" line
    while IFS= read -r line; do
        case "$line" in
            PASS\ *) ok "${line#PASS }" ;;
            FAIL\ *) bad "${line#FAIL }" ;;
            DRIVER\ passed*) : ;;
            DRIVER\ *) say "MCP ${line#DRIVER }" ;;
        esac
    done < "$log"
    if ! grep -q '^DRIVER passed=' "$log"; then
        bad "MCP $(basename "$log" .log) never completed"
    fi
}

# check_mcp_hidden — MCP-127 on its own: a hidden open_app sends window.open,
# its screenshot answers, and window.pause follows once the agent hold ends
# (macos/scripts/mcp/suite_hidden.py).
check_mcp_hidden() {
    local shim="$E2E_BUNDLE/Contents/Helpers/contigua-mcp"
    local support="$HOME/Library/Application Support/Contigua-$PROFILE"
    local sock="$support/mcp.sock"
    if [ ! -x "$shim" ]; then
        bad "MCP the bundle has no Contents/Helpers/contigua-mcp"
        return 1
    fi
    clean
    start_fake || return 1
    rm -f "$sock"
    rm -rf "$WORK-control"; mkdir -p "$WORK-control"
    launch --mcp-enable --connect "127.0.0.1:$PORT" --quit-after 120 --debug-control "$WORK-control"
    if ! wait_until 30 test -S "$sock"; then
        bad "MCP --mcp-enable did not create $sock"
        stop_app
        return 1
    fi
    mcp_run_suite hidden "$shim"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# --- Focus → phone Do Not Disturb (docs/design/focus.md) -------------------

# focus_event <name> [key value ...] — the last focus JSON line the app logged
# for that hook (filter, reconcile, dnd) and matching fields, as JSON.
focus_event() {
    python3 - "$WORK/app.log" "$@" <<'PY'
import json, sys
log, name = sys.argv[1], sys.argv[2]
want = dict(zip(sys.argv[3::2], sys.argv[4::2]))
found = None
try:
    lines = open(log, errors="replace")
except OSError:
    sys.exit(1)
for raw in lines:
    raw = raw.strip()
    if not raw.startswith("{"):
        continue
    try:
        event = json.loads(raw)
    except ValueError:
        continue
    if event.get("focus") == name and all(str(event.get(k)).lower() == v.lower() for k, v in want.items()):
        found = event
if found is None:
    sys.exit(1)
print(json.dumps(found))
PY
}

# dnd_is <mode> — the phone's last DND event carries that mode.
dnd_is() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
mode = None
for line in open(sys.argv[1], errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "dnd":
        mode = event.get("mode")
sys.exit(0 if mode == sys.argv[2] else 1)
PY
}

# dnd_count — how many DND changes the fake phone has applied.
dnd_count() { grep -c '"ev":"dnd"' "$WORK/events.jsonl" 2>/dev/null || true; }

# dnd_rx_count — how many phone.dnd messages the fake phone has received.
dnd_rx_count() { grep -c '"t":"phone.dnd"' "$WORK/events.jsonl" 2>/dev/null || true; }

# dnd_more_than <n> — the fake phone applied more than n DND changes.
dnd_more_than() { [ "$(dnd_count)" -gt "$1" ]; }

# dnd_rx_at_least <n> — the fake phone has received at least n phone.dnd messages.
dnd_rx_at_least() { [ "$(dnd_rx_count)" -ge "$1" ]; }

# auth_count_at_least <n> — the fake phone has accepted at least n sessions
# (a drop and the Mac's reconnect is the second one; the fake's own memory, the
# DND mode and the panel hold, lives across them as the phone's service does).
auth_count_at_least() {
    local count
    count="$(grep -cF '"ev":"session","state":"open"' "$WORK/events.jsonl" 2>/dev/null || true)"
    [ "${count:-0}" -ge "$1" ]
}

# dnd_by_mac_count — how many DND changes the fake applied from a Mac command.
dnd_by_mac_count() { grep -cF '"byMac":true' "$WORK/events.jsonl" 2>/dev/null || true; }

check_focus() {
    # What the system reads, before anything starts.
    intents_metadata_ok \
        && ok "FOCUS the bundle's metadata lists the Focus filter and the DND intent" \
        || bad "FOCUS the bundle's metadata is missing the filter or the DND intent ($E2E_BUNDLE)"

    # (1) the filter silences the phone, and its end brings it back.
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-focus "on priority" --quit-after 40
    wait_until 25 dnd_is priority \
        && ok "FOCUS filter on turned the phone's DND to priority" \
        || bad "FOCUS filter on did not turn the phone's DND to priority"
    events_have '"t":"phone.dnd"' \
        && ok "FOCUS the Mac sent phone.dnd" \
        || bad "FOCUS no phone.dnd reached the phone"
    stop_app
    launch --connect "127.0.0.1:$PORT" --debug-focus "off" --quit-after 40
    wait_until 25 dnd_is off \
        && ok "FOCUS filter off turned the phone's DND back off" \
        || bad "FOCUS filter off did not turn the phone's DND off"
    stop_app

    # (2) a person's own DND is never turned off.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--dnd-person priority" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-focus "on priority" --quit-after 40
    wait_until 25 dnd_is priority \
        && ok "FOCUS a person's own priority DND stays on when the filter asks for it" \
        || bad "FOCUS a person's own priority DND was changed by the filter"
    stop_app
    local before
    before="$(dnd_count)"
    launch --connect "127.0.0.1:$PORT" --debug-focus "off" --quit-after 40
    wait_until 25 dnd_more_than "$before" \
        && sleep 1
    dnd_is priority \
        && ok "FOCUS the restore rule left the person's DND alone when the filter ended" \
        || bad "FOCUS the restore rule turned off a DND the person set"
    stop_app

    # (3) filter on while disconnected: applied once, on connect.
    stop_fakephone
    wait_until 5 no_fakephone
    start_fake || return 1
    launch --debug-focus "on alarms" --quit-after 5
    wait_until 10 focus_event filter enabled true \
        && ok "FOCUS a disconnected Mac stored the filter's wanted state" \
        || bad "FOCUS the filter's wanted state was not stored"
    stop_app
    launch --connect "127.0.0.1:$PORT" --quit-after 40
    wait_until 25 dnd_is alarms \
        && ok "FOCUS the phone that connected later got the stored filter (alarms)" \
        || bad "FOCUS a later connection never got the stored filter"
    sleep 3
    [ "$(dnd_rx_count)" = "1" ] \
        && ok "FOCUS the stored filter was applied exactly once" \
        || bad "FOCUS the stored filter was applied $(dnd_rx_count) times: $(grep '"t":"phone.dnd"' "$WORK/events.jsonl" 2>/dev/null | tr '\n' '|')"
    stop_app

    # (4) an old phone: no dnd in state, menu item disabled, nothing sent.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--dnd-unsupported" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-dnd on --quit-after 25
    wait_until 20 focus_event dnd supported false \
        && ok "FOCUS an old phone leaves the menu item disabled (no dnd in state)" \
        || bad "FOCUS --debug-dnd did not report an unsupported phone"
    [ "$(dnd_rx_count)" = "0" ] \
        && ok "FOCUS nothing is sent to a phone that cannot take it (no error spam)" \
        || bad "FOCUS a phone.dnd was sent to an old phone"
    stop_app
    stop_fakephone
}

# --- the person's own change on the phone wins (docs/specs/controls.md) ---

# check_dnd_edge — the person's report of 10-28: "Contigua keeps turning DND
# on after I turned it off on the phone". A Focus applies DND; the person turns
# it off on the phone; the session drops and comes back. The reconnect must send
# no phone.dnd (the Mac's memory already holds that value for this phone), and a
# change of the Mac-side intent still sends: the Focus ending, then a new Focus.
check_dnd_edge() {
    clean
    FAKE_ARGS="--dnd-person-after 2 --drop-after 8" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-focus "on priority" --quit-after 150
    if wait_until 25 dnd_is priority; then
        ok "[CTRL-2] the Focus started and the phone's DND came on (priority)"
    else
        bad "[CTRL-2] the Focus did not turn the phone's DND on"
    fi
    if wait_until 15 dnd_is off; then
        ok "[CTRL-4] the person turned DND off on the phone"
    else
        bad "[CTRL-4] the fake phone never reported the person's DND change"
    fi
    local sent
    sent="$(dnd_rx_count)"
    if wait_until 45 auth_count_at_least 2; then
        ok "[CTRL-3] the session dropped and the same phone reconnected"
    else
        bad "[CTRL-3] the fake phone never saw a second session (no reconnect)"
    fi
    sleep 4
    if [ "$(dnd_rx_count)" = "$sent" ]; then
        ok "[CTRL-3] the reconnect sent no phone.dnd (the stored intent was already applied)"
    else
        bad "[CTRL-3] the reconnect re-sent phone.dnd ($sent before, $(dnd_rx_count) after)"
    fi
    if dnd_is off; then
        ok "[CTRL-4] the phone stayed off across the reconnect"
    else
        bad "[CTRL-4] the reconnect turned the person's DND back on"
    fi
    stop_app

    # The Mac-side intent still applies on its edge: the Focus ends, then a new
    # Focus starts. Both are launches, which is also the Focus ending while the
    # phone and the app were apart.
    sent="$(dnd_rx_count)"
    launch --connect "127.0.0.1:$PORT" --debug-focus "off" --quit-after 60
    if wait_until 25 dnd_rx_at_least "$((sent + 1))"; then
        ok "[CTRL-2] the Focus ended and the Mac sent phone.dnd off"
    else
        bad "[CTRL-2] the Focus ended and no phone.dnd was sent"
    fi
    if wait_until 10 dnd_is off; then
        ok "[CTRL-4] the Focus end left the person's off in place (the restore rule)"
    else
        bad "[CTRL-4] the Focus end did not leave the phone off"
    fi
    stop_app
    sent="$(dnd_rx_count)"
    launch --connect "127.0.0.1:$PORT" --debug-focus "on priority" --quit-after 60
    if wait_until 25 dnd_rx_at_least "$((sent + 1))"; then
        ok "[CTRL-2] a new Focus start sent phone.dnd priority again"
    else
        bad "[CTRL-2] a new Focus start sent nothing"
    fi
    if wait_until 15 dnd_is priority; then
        ok "[CTRL-2] the phone took the new Focus (priority)"
    else
        bad "[CTRL-2] the new Focus did not reach the phone"
    fi
    stop_app
    stop_fakephone
}

# check_panel_edge — the second person report: "the phone screen sometimes goes
# black while an app window is mirrored and I'm using the phone". A hold the
# person ended with the phone's power button was re-asserted when the mirror
# reopened on a reconnect, from the Mac's remembered per-phone setting. The same
# edge rule applies: a person's wake stands until the person asks on the Mac.
check_panel_edge() {
    clean
    mkdir -p "$WORK/control"
    # The person's power press ends the hold 3 s after the request; the session
    # drops at 18 s, well after that press.
    FAKE_ARGS="--first-frame-delay 1 --panel-ends-after 3 --drop-after 18" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK/control" --quit-after 150
    if wait_until 20 chrome_has "loading=0"; then
        ok "[CTRL-6] the phone window opened with the panel on (nothing held)"
    else
        bad "[CTRL-6] the phone window never showed a frame ($(chrome_state))"
    fi
    # The person's Mac-side action: Phone ▸ Turn Off Phone Screen.
    printf 'panel-menu\n' > "$WORK/control/panel-menu.cmd"
    if ! wait_until 5 panel_menu_done; then
        bad "[CTRL-6] the menu item did not run: $(cat "$WORK/control/panel-menu.done" 2>/dev/null)"
        stop_app; stop_fakephone; return 1
    fi
    if wait_until 10 events_have '"ev":"panel","state":"off"'; then
        ok "[CTRL-6] Turn Off Phone Screen sent phone.panel off and the phone held it"
    else
        bad "[CTRL-6] the phone never held the panel"
    fi
    if wait_until 15 events_have '"ev":"panel","state":"on"'; then
        ok "[CTRL-5] the person's power press ended the hold on the phone"
    else
        bad "[CTRL-5] the person's power press did not end the hold"
    fi
    local sent held
    sent="$(panel_off_rx_count)"
    held="$(panel_off_events)"
    if wait_until 45 auth_count_at_least 2; then
        ok "[CTRL-5] the session dropped and the same phone reconnected"
    else
        bad "[CTRL-5] the fake phone never saw a second session (no reconnect)"
    fi
    sleep 4
    if [ "$(panel_off_rx_count)" = "$sent" ]; then
        ok "[CTRL-5] the reconnect and the reopened mirror did not ask for the panel again"
    else
        bad "[CTRL-5] the reopened mirror re-sent phone.panel off ($sent before, $(panel_off_rx_count) after)"
    fi
    if [ "$(panel_off_events)" = "$held" ]; then
        ok "[CTRL-5] the phone's own panel state stayed on across the reconnect"
    else
        bad "[CTRL-5] the phone went dark again after the person had turned the panel back on"
    fi
    stop_app
    stop_fakephone
}

# --- controls: Control Center snapshot and requests (docs/design/controls.md) ---

# controls_driver — the extension's side: reads the snapshot and sends one
# request line over the group socket. No widget extension is built on the host;
# --controls-dir puts both in the run's work folder.
controls_driver() { python3 "$MACOS/scripts/controls-driver.py" "$@"; }

controls_snapshot_is() { controls_driver wait "$WORK/controls" "$1" "${@:2}" >/dev/null 2>&1; }

controls_request() { controls_driver request "$WORK/controls" "$@"; }

controls_reply_is() {
    local reply
    reply="$(controls_request "$@")"
    printf '%s\n' "$reply" >> "$WORK/controls-replies.jsonl"
    python3 - "$reply" <<'PY'
import json, sys
try:
    reply = json.loads(sys.argv[1])
except ValueError:
    sys.exit(1)
sys.exit(0 if reply.get("ok") is True else 1)
PY
}

controls_error_is() {
    local expected="$1" reply
    shift
    reply="$(controls_request "$@" 2>> "$WORK/controls-driver.err")"
    printf '%s\n' "$reply" >> "$WORK/controls-replies.jsonl"
    python3 - "$reply" "$expected" <<'PY'
import json, sys
try:
    reply = json.loads(sys.argv[1])
except ValueError:
    sys.exit(1)
sys.exit(0 if reply.get("ok") is False and reply.get("error") == sys.argv[2] else 1)
PY
}

ringer_is() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
mode = None
for line in open(sys.argv[1], errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "ringer":
        mode = event.get("mode")
sys.exit(0 if mode == sys.argv[2] else 1)
PY
}

ring_received() {
    grep -q '"ev":"ring"' "$WORK/events.jsonl" 2>/dev/null
}

check_controls() {
    # (1) the snapshot the extension reads, and DND from a control.
    clean
    # A known phone id, so the hotspot switch can be on before the launch (SET-DEV-32).
    printf '{"id":"e2e0e2e0e2e0e2e0","clients":{}}' > "$WORK/state.json"
    defaults write "$DEFAULTS_SUITE" "hotspot.e2e0e2e0e2e0e2e0" -bool YES
    FAKE_ARGS="--foreground-pkg com.example.maps --ignore-task-front" start_fake || return 1
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --controls-dir "$WORK/controls" \
        --debug-control "$WORK-control" --quit-after 120
    controls_snapshot_is 25 connected=true dnd=off \
        && ok "CONTROLS the snapshot says connected with DND off" \
        || bad "CONTROLS no connected/off snapshot: $(controls_driver snapshot "$WORK/controls" 2>&1 | tail -1)"
    controls_driver snapshot "$WORK/controls" 2>/dev/null | grep -q 'FakePhone' \
        && ok "CONTROLS the snapshot names the phone" \
        || bad "CONTROLS the snapshot has no phone name"
    controls_reply_is dnd on \
        && ok "CONTROLS dnd on accepted" \
        || bad "CONTROLS dnd on was refused"
    wait_until 3 dnd_is priority \
        && ok "CONTROLS dnd on reached the phone as priority" \
        || bad "CONTROLS the phone never got phone.dnd priority"
    controls_snapshot_is 3 dnd=priority \
        && ok "CONTROLS the snapshot followed to dnd priority within 3 s" \
        || bad "CONTROLS the snapshot did not follow the DND change"
    controls_reply_is dnd off \
        && ok "CONTROLS dnd off accepted" \
        || bad "CONTROLS dnd off was refused"
    wait_until 5 dnd_is off \
        && ok "CONTROLS dnd off restored the DND Contigua set" \
        || bad "CONTROLS dnd off did not restore the phone"

    # (2) Ring and Ringer.
    controls_reply_is ring \
        && ok "CONTROLS ring accepted" \
        || bad "CONTROLS ring was refused"
    wait_until 3 ring_received \
        && ok "CONTROLS ring reached the phone as phone.ring" \
        || bad "CONTROLS the phone never got phone.ring"
    controls_snapshot_is 3 ringing=true \
        && ok "CONTROLS the snapshot says ringing" \
        || bad "CONTROLS the snapshot never said ringing"
    controls_reply_is ringer silent \
        && ok "CONTROLS ringer silent accepted" \
        || bad "CONTROLS ringer silent was refused"
    wait_until 3 ringer_is silent \
        && ok "CONTROLS ringer silent reached the phone as phone.ringer" \
        || bad "CONTROLS the phone never got phone.ringer silent"
    controls_snapshot_is 3 ringer=silent \
        && ok "CONTROLS the snapshot followed the ringer" \
        || bad "CONTROLS the snapshot did not follow the ringer"
    controls_reply_is ringer loud 2>/dev/null \
        && bad "CONTROLS a bad ringer mode was accepted" \
        || ok "CONTROLS a bad ringer mode is refused"

    # (2b) Panel P2: the Ringer module's menu chooses Vibrate, the volume slider
    # sends the phone's music stream, and the menu bar panel's gear opens the
    # icon's menu. The Settings…/Quit footer rows are gone: the icon's menu has
    # them (CONV-MAC-10).
    control panelopen || bad "CONTROLS panelopen: $CONTROL_REPLY"
    control paneldump panel "$WORK/controls-panel.json" || bad "CONTROLS paneldump: $CONTROL_REPLY"
    python3 - "$WORK/controls-panel.json" <<'PY' && ok "[PANEL-5] the panel has the gear first and the volume above the three controls; [PANEL-26] no handoff row before the phone answers task.front" \
        || bad "[PANEL-5] the panel is not the phone card"
import json, sys
root = json.load(open(sys.argv[1]))
if root["width"] != 300:
    print("width:", root["width"]); sys.exit(1)
if not root["mapped"]:
    print("items:", len(root["items"]), "controls:", len(root["controls"])); sys.exit(1)
kinds = [row["kind"] for row in root["items"]]
if kinds[:6] != ["gear", "volume", "dnd", "ringer", "ring", "hotspot"]:
    print("items:", kinds); sys.exit(1)
if "installApk" in kinds:
    print("Install APK… is a card row again:", kinds); sys.exit(1)
rows = {row["kind"]: row for row in root["items"]}
if not rows["ringer"]["enabled"]:
    print("ringer:", rows["ringer"]); sys.exit(1)
if not rows["volume"]["enabled"]:
    print("volume:", rows["volume"]); sys.exit(1)
if not rows["gear"]["enabled"] or rows["gear"]["label"] != "Settings and more":
    print("gear:", rows["gear"]); sys.exit(1)
enabled = [row for row in root["items"] if row["enabled"]]
volume_index = next(i for i, row in enumerate(enabled) if row["kind"] == "volume")
volume = root["controls"][volume_index]
if volume["height"] > 20 or volume["width"] < 150:
    print("volume control:", volume); sys.exit(1)
PY
    python3 - "$WORK/controls-panel.json" <<'PY' && ok "[CONV-MAC-10] [PANEL-17] the panel has no Settings/Quit footer rows: they are the icon's menu" \
        || bad "[PANEL-17] the panel still carries footer rows"
import json, sys
root = json.load(open(sys.argv[1]))
kinds = [row["kind"] for row in root["items"]]
if "settings" in kinds or "quit" in kinds:
    print("items:", kinds); sys.exit(1)
PY
    # What a screen reader hears on the gear (CONV-MAC-21), read from the
    # accessibility tree: its name, a help tag naming the three commands, and
    # the gear first in the card's AX order — the key order `focusOrder` names.
    local gear_ax
    gear_ax="$(ax_tree)"
    case "$gear_ax" in
        *"desc=[Settings and more] help=[Settings, About and Quit] id=[panel.gear]"*)
            ok "[PANEL-21] the gear's VoiceOver name and help tag reach the AX tree: Settings and more · Settings, About and Quit" ;;
        NO-WINDOWS|"")
            bad "CONTROLS the AX tree is empty for this run ($gear_ax)" ;;
        *) bad "CONTROLS the gear's AX name and help are missing ($(printf '%s' "$gear_ax" | grep -m1 'panel.gear\|NO-WINDOWS' | cut -c1-200))" ;;
    esac
    case "$(printf '%s\n' "$gear_ax" | grep -v '^AXWindow' | head -1)" in
        *"id=[panel.gear]"*)
            ok "[PANEL-7] the gear is the card's first control in the AX order" ;;
        *) bad "[PANEL-7] the gear is not first in the AX order ($(printf '%s' "$gear_ax" | head -2 | tr '\n' '|' | cut -c1-200))" ;;
    esac
    control panelringer panel vibrate || bad "CONTROLS panelringer: $CONTROL_REPLY"
    wait_until 3 ringer_is vibrate \
        && ok "[PANEL-10] the Ringer tile's menu sent phone.ringer vibrate" \
        || bad "[PANEL-10] the Ringer tile's menu sent no phone.ringer vibrate"
    # The run's profile has a stand-in joiner: this Mac's Wi-Fi is never touched.
    control panelhotspot panel mobile || bad "CONTROLS panelhotspot mobile: $CONTROL_REPLY"
    wait_until 5 events_have '"ev":"hotspot","on":true,"share":"mobile"' \
        && ok "[PANEL-32] Share Mobile Data turned the phone's hotspot on, sharing mobile data" \
        || bad "[PANEL-32] Share Mobile Data sent no phone.hotspot"
    # Joined, the Mac dials the phone again, and the card's controls wait for it.
    local joined_at=$SECONDS
    wait_until 30 control panelhotspot panel off || bad "CONTROLS panelhotspot off: $CONTROL_REPLY"
    echo "the card took the hotspot's Off after $((SECONDS - joined_at)) s"
    wait_until 5 events_have '"ev":"hotspot","on":false' \
        && ok "[PANEL-32] Turn Off turned it off" \
        || bad "[PANEL-32] Turn Off sent no phone.hotspot off"
    local volume_before
    volume_before="$(grep -c '"ev":"volume"' "$WORK/events.jsonl" 2>/dev/null || true)"
    control panelvolumedrag panel 0.2 "$WORK/controls-volume.json" \
        || bad "CONTROLS panelvolumedrag: $CONTROL_REPLY"
    python3 - "$WORK/controls-volume.json" <<'PY' && ok "[PANEL-13] the slider follows every drag step and ignores the phone echo mid-drag" \
        || bad "[PANEL-13] the slider did not follow the drag"
import json, sys
try:
    trace = json.load(open(sys.argv[1]))
except (OSError, ValueError) as error:
    print("no trace:", error); sys.exit(1)
steps = [row for row in trace if 1 <= row["step"] <= 10]
if len(steps) != 10:
    print("steps:", len(steps)); sys.exit(1)
for row in steps:
    if abs(row["display"] - row["target"]) > 0.04:
        print("step", row["step"], "showed", row["display"], "not", row["target"],
              "phone", row["phone"]); sys.exit(1)
if not any(abs(row["display"] - row["phone"]) > 0.02 for row in steps):
    print("no phone echo landed during the drag:", steps); sys.exit(1)
if abs(trace[-1]["display"] - 0.2) > 0.04:
    print("release showed", trace[-1]); sys.exit(1)
PY
    local volume_after volume_sends
    volume_after="$(grep -c '"ev":"volume"' "$WORK/events.jsonl" 2>/dev/null || true)"
    volume_sends=$(( ${volume_after:-0} - ${volume_before:-0} ))
    [ "$volume_sends" -ge 2 ] && [ "$volume_sends" -le 4 ] \
        && ok "[PANEL-13] the drag sent phone.volume $volume_sends times (throttled to 10/s plus the release)" \
        || bad "[PANEL-13] the drag sent phone.volume $volume_sends times, not the throttled count"
    wait_until 20 events_have '"ev":"volume","level":3' \
        && ok "[PANEL-13] the panel's volume slider sent phone.volume 3/15" \
        || bad "[PANEL-13] the panel's volume slider sent no phone.volume"
    control panelclose || bad "CONTROLS panelclose: $CONTROL_REPLY"

    # The Deck's popover compiles the same view without the footer.
    control deckpanel || bad "CONTROLS deckpanel: $CONTROL_REPLY"
    rm -f "$WORK/controls-deck-panel.json"
    local tries=20
    while [ "$tries" -gt 0 ]; do
        control paneldump deck "$WORK/controls-deck-panel.json" >/dev/null 2>&1 && break
        tries=$((tries - 1)); sleep 0.5
    done
    python3 - "$WORK/controls-deck-panel.json" <<'PY' && ok "[PANEL-18] the Deck popover has the card's controls and no Settings/Quit footer" \
        || bad "[PANEL-18] the Deck popover kept the menu bar footer"
import json, sys
try:
    root = json.load(open(sys.argv[1]))
except (OSError, ValueError) as error:
    print("no dump:", error); sys.exit(1)
kinds = [row["kind"] for row in root["items"]]
want = ["volume", "dnd", "ringer", "ring", "hotspot"]
if kinds != want:
    print("items:", kinds); sys.exit(1)
if "settings" in kinds or "quit" in kinds:
    print("footer in the popover:", kinds); sys.exit(1)
PY
    control panelclose >/dev/null 2>&1
    stop_app

    # (3) a person's own DND is never touched by the control.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--dnd-person priority" start_fake || return 1
    rm -rf "$WORK/controls"
    launch --connect "127.0.0.1:$PORT" --controls-dir "$WORK/controls" --quit-after 90
    controls_snapshot_is 25 dnd=priority \
        && ok "CONTROLS a person's DND shows in the snapshot" \
        || bad "CONTROLS the person's DND never reached the snapshot"
    controls_reply_is dnd off \
        && ok "CONTROLS dnd off accepted for a person's DND" \
        || bad "CONTROLS dnd off was refused for a person's DND"
    sleep 2
    dnd_is priority \
        && ok "CONTROLS the restore rule left the person's DND alone" \
        || bad "CONTROLS the control turned off a DND the person set"
    controls_snapshot_is 3 dnd=priority \
        && ok "CONTROLS the snapshot still says priority" \
        || bad "CONTROLS the snapshot changed a person's DND"
    stop_app

    # (4) an old phone: no ringer in state, a clear refusal, no silent no-op.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--ringer-unsupported" start_fake || return 1
    rm -rf "$WORK/controls"
    launch --connect "127.0.0.1:$PORT" --controls-dir "$WORK/controls" --quit-after 60
    controls_snapshot_is 25 connected=true \
        && ok "CONTROLS the old phone still connects" \
        || bad "CONTROLS the old phone never connected"
    controls_error_is no_ringer ringer silent \
        && ok "CONTROLS a phone without ringer support answers no_ringer" \
        || bad "CONTROLS a phone without ringer support did not answer no_ringer"
    grep -q '"t":"phone.ringer"' "$WORK/events.jsonl" \
        && bad "CONTROLS a phone.ringer was sent to a phone that cannot take it" \
        || ok "CONTROLS nothing is sent to a phone without ringer support"

    # (5) fakephone gone: the snapshot says disconnected, requests say why.
    stop_fakephone
    controls_snapshot_is 5 connected=false \
        && ok "CONTROLS the snapshot says disconnected when the phone goes" \
        || bad "CONTROLS the snapshot stayed connected after the phone left"
    controls_error_is not_connected ring \
        && ok "CONTROLS a request without a phone answers not_connected" \
        || bad "CONTROLS a request without a phone did not answer not_connected"
    python3 - "$WORK/controls-replies.jsonl" <<'PY'
import json, sys
for line in open(sys.argv[1], errors="replace"):
    try:
        reply = json.loads(line)
    except ValueError:
        continue
    if reply.get("error") == "not_connected" and "connected" in (reply.get("message") or ""):
        sys.exit(0)
sys.exit(1)
PY
    [ $? = 0 ] \
        && ok "CONTROLS the not_connected reply says \"Phone isn't connected\"" \
        || bad "CONTROLS the not_connected reply has no message"
    stop_app
    stop_fakephone
}
