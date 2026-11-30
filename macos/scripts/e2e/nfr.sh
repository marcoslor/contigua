# shellcheck shell=bash
# e2e/nfr.sh — the NFR limits in docs/NFR.md, end to end (nfr).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- NFR: the limits in docs/NFR.md, end to end -----------------------------

# wait_ms <ms> <command...> — wait_until with the millisecond clock: a limit
# of 2000 ms must not round down to one second ($SECONDS truncates, so a 2 s
# wait_until can return after 1 s and fail a step that was within its limit).
wait_ms() {
    local end=$(( $(now_ms) + $1 ))
    shift
    while :; do
        "$@" && return 0
        [ "$(now_ms)" -lt "$end" ] || return 1
        sleep 0.1
    done
}

# first_event_ms KEY [VALUE] — the first event whose KEY (a dotted path) is
# VALUE (any value when omitted), in milliseconds. Empty when it never came.
first_event_ms() {
    python3 - "$WORK/events.jsonl" "$1" "${2:-}" <<'PY'
import json, sys
source, path, wanted = sys.argv[1], sys.argv[2], sys.argv[3]
for line in open(source, errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    value = event
    for key in path.split("."):
        value = value.get(key) if isinstance(value, dict) else None
    if wanted and str(value).lower() != wanted.lower():
        continue
    if event.get("ts") is not None:
        print(int(float(event["ts"]) * 1000))
    break
PY
}

# first_event_after_ms KEY [VALUE] AFTER_MS — like first_event_ms, but only an
# event at or after AFTER_MS: the phone window's first frame is not the app
# window's, and a later window reuses a stream id only by opening again.
first_event_after_ms() {
    python3 - "$WORK/events.jsonl" "$1" "${2:-}" "$3" <<'PY'
import json, sys
source, path, wanted, after = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
for line in open(source, errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ts") is None or int(float(event["ts"]) * 1000) < after:
        continue
    value = event
    for key in path.split("."):
        value = value.get(key) if isinstance(value, dict) else None
    if wanted and str(value).lower() != wanted.lower():
        continue
    print(int(float(event["ts"]) * 1000))
    break
PY
}

# first_ready_ms — the session is usable at `paired` (a fresh pairing) or
# `auth_ok` (a reconnect with the stored pin); both are the moment a person
# can act.
first_ready_ms() {
    local paired auth
    paired="$(first_event_ms state paired)"
    auth="$(first_event_ms state auth_ok)"
    if [ -z "$paired" ]; then echo "$auth"; return; fi
    if [ -z "$auth" ]; then echo "$paired"; return; fi
    [ "$paired" -lt "$auth" ] && echo "$paired" || echo "$auth"
}

# nfr_limit_s <key> — a millisecond limit as whole seconds (ceil), for wait_until.
nfr_limit_s() { local ms; ms="$(nfr_limit "$1")"; echo $(( (ms + 999) / 1000 )); }

# nfr_launch [args...] — one phase's app, quiet, with the control and chrome
# state files. `launch` truncates app.log; the events log is cleared by phase.
nfr_launch() {
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    rm -f "$WORK/chrome.txt"
    launch --connect "127.0.0.1:$PORT" --debug-control "$WORK-control" \
        --debug-chrome-state "$WORK/chrome.txt" --quit-after 420 "$@"
}

nfr_paired() {
    events_have '"state":"paired"' || events_have '"state":"auth_ok"'
}

# nfr_wait_ready <seconds> — the session is ready for a phase.
nfr_wait_ready() { wait_until "$1" nfr_paired; }

# nfr_measure <name> <limit-key> <start-ms> <event-path> [value] — one limit,
# logged with its value whether it passes or fails.
nfr_measure() {
    local name="$1" key="$2" start="$3" path="$4" value="${5:-}" limitMs limit arrived spent
    limitMs="$(nfr_limit "$key")"
    wait_until "$(nfr_limit_s "$key")" eval '[ -n "$(first_event_after_ms "$path" "${value:-}" "$start")" ]'
    arrived="$(first_event_after_ms "$path" "$value" "$start")"
    spent=$(( arrived - start ))
    say "NFR $name: ${spent} ms (limit ${limitMs} ms)"
    [ -n "$arrived" ] && [ "$spent" -le "$limitMs" ] \
        && ok "NFR $name: ${spent} ms < ${limitMs} ms" \
        || bad "NFR $name: ${spent:-?} ms, wanted <= ${limitMs} ms"
}

# nfr_writes_unchanged <phase> <before> — a read-only flow sent no write.
nfr_writes_unchanged() {
    local phase="$1" before="$2" after
    after="$(fake_counter writes)"
    [ "$after" = "$before" ] \
        && ok "NFR read-only $phase: writes stayed $after" \
        || bad "NFR read-only $phase: writes $before -> $after (last $(fake_counter last_write))"
}

# nfr_input_unchanged <mode> <before> — a frozen mode swallowed every input.
nfr_input_unchanged() {
    local mode="$1" before="$2" after
    after="$(fake_counter input)"
    [ "$after" = "$before" ] \
        && ok "NFR frozen $mode: input stayed $after" \
        || bad "NFR frozen $mode: input $before -> $after (last $(fake_counter last_input))"
}

# check_nfr — the gate in docs/NFR.md: time limits, read-only flows, frozen
# modes, stale picture, and the real-control family (the event path a person
# uses, with the phone counting the effect). Layout, contrast, honest settings
# and icon references are K2 (`nfr.sh` runs both).
check_nfr() {
    local connect_ms first_phone app_list first_app before after t0 start
    local pair_limit="$(nfr_limit connect_ms)"
    # input_at_least <n> — the fake phone's input counter, re-read on every
    # poll (a $( ) inside a wait_until argument is evaluated once, at the call).
    input_at_least() { [ "$(fake_counter input)" -ge "$1" ]; }
    clean
    python3 - "$WORK" <<'PY'
import os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("Documents", "Documents/notes", "DCIM/Camera", "many", "Android/data/x"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "Android/data/x/y"), "wb").write(b"hidden")
open(os.path.join(root, ".hidden"), "wb").write(b"hidden")
for i in range(40):
    with open(os.path.join(root, "Documents", "file%02d.txt" % i), "wb") as handle:
        handle.write(("small %d\n" % i).encode() * (i + 1))
with open(os.path.join(root, "DCIM/Camera/photo.jpg"), "wb") as handle:
    handle.write(b"\xff\xd8\xff\xe0" + os.urandom(4096))
with open(os.path.join(root, "big3.bin"), "wb") as handle:
    handle.write(os.urandom(3 * 1024 * 1024))
with open(os.path.join(root, "big32.bin"), "wb") as handle:
    handle.write(os.urandom(32 * 1024 * 1024))
for i in range(1500):
    open(os.path.join(root, "many", "m%04d.txt" % i), "wb").close()
PY
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-chunk-delay-ms 2" start_fake || return 1
    # A build's first launch pays for dyld, the scene, Live Text and the control
    # host. That cold launch is not the one a person judges: two whole runs in a
    # row on the same build measured 3216 ms cold and 1284 ms warm (ISS-46,
    # 2026-11-06). Warm the process up once against a closed port, so it cannot
    # pair or cache icons for the measured launch, then time that launch.
    launch --connect "127.0.0.1:1" --quit-after 30
    sleep 5
    stop_app
    sleep 1
    t0="$(now_ms)"
    nfr_launch --files-bridge-dir "$WORK/bridge"
    nfr_wait_ready 30 || { bad "NFR the app never paired"; stop_app; stop_fakephone; return 1; }
    connect_ms="$(first_ready_ms)"
    say "NFR connect: $((connect_ms - t0)) ms (limit ${pair_limit} ms)"
    [ $((connect_ms - t0)) -le "$pair_limit" ] \
        && ok "NFR connect: $((connect_ms - t0)) ms < ${pair_limit} ms" \
        || bad "NFR connect: $((connect_ms - t0)) ms, wanted <= ${pair_limit} ms"

    # The Deck's first list and its icons are read-only.
    nfr_measure "app list" app_list_ms "$connect_ms" msg.t apps.list
    # The session's own setup (a paired phone answers with the DND/ringer sync)
    # is not one of the read-only flows; the flow starts once it settles.
    sleep 1
    before="$(fake_counter writes)"
    wait_until 20 have_layered_icons || bad "NFR no app icons arrived"
    nfr_writes_unchanged "Deck browsing and icons" "$before"

    # Phone window: open (first frame), close — no writes.
    start="$(now_ms)"
    control open --open-phone || bad "NFR the phone window did not open: $CONTROL_REPLY"
    nfr_measure "phone window's first frame" first_frame_phone_ms "$start" config true
    before="$(fake_counter writes)"
    control open --close-stream 1:0.1 || bad "NFR the phone window did not close: $CONTROL_REPLY"
    sleep 1
    nfr_writes_unchanged "phone window open/close" "$before"

    # An app window: first frame, then close. Read-only too.
    start="$(now_ms)"
    control open --open com.android.settings || bad "NFR the app window did not open: $CONTROL_REPLY"
    nfr_measure "app window's first frame" first_frame_ms "$start" config true
    before="$(fake_counter writes)"
    control open --close-stream 2:0.1 || bad "NFR the app window did not close: $CONTROL_REPLY"
    sleep 1
    nfr_writes_unchanged "app window open/close" "$before"

    # The files bridge: list/stat/read/cancel through the app, no write.
    wait_until 30 file_has "files-bridge: ok" "$WORK/app.log" \
        || bad "NFR the files bridge never listened"
    before="$(fake_counter writes)"
    files_bridge_driver read
    nfr_writes_unchanged "files list/stat/read" "$before"
    stop_app
    stop_fakephone

    # Live Text in an app window: enter/exit sends no write, and the frozen
    # mode sends no input (clicks, scroll, typing, the nav shortcuts).
    : > "$WORK/events.jsonl"
    start_fake || return 1
    rm -f "$WORK/lt-go" "$WORK/lt-exit"
    printf '%s\n' "enter 1" "wait-analysis" "waitfile $WORK/lt-go 120" \
        "waitfile $WORK/lt-exit 120" "exit" "wait-idle 30" "nav back" > "$WORK/lt-app.txt"
    printf '%s\n' "waitfile $WORK/lt-go 120" "click 0.5 0.5" "scroll 120" \
        "type hello" "key cmd+shift+h" "key cmd+[" "hover 0.5 0.5" "wait 1" > "$WORK/input-lt-app.txt"
    nfr_launch --open com.android.settings --debug-livetext "$WORK/lt-app.txt" \
        --debug-input-script "$WORK/input-lt-app.txt"
    nfr_wait_ready 30 || bad "NFR the app never paired (Live Text)"
    wait_until 120 grep -q '"op":"analysis"' "$WORK/app.log" \
        || bad "NFR Live Text never finished its analysis"
    before="$(fake_counter input)"
    touch "$WORK/lt-go"
    sleep 4
    nfr_input_unchanged "Live Text (app window)" "$before"
    after="$(fake_counter writes)"
    touch "$WORK/lt-exit"
    wait_until 30 grep -q '"op":"idle"' "$WORK/app.log" || bad "NFR Live Text never left the mode"
    wait_until 20 input_at_least $((before + 1)) \
        && ok "NFR frozen Live Text: Back after the exit reached the phone (input $(fake_counter input))" \
        || bad "NFR frozen Live Text: Back after the exit sent nothing (input $(fake_counter input))"
    nfr_writes_unchanged "Live Text enter/exit" "$after"
    stop_app
    stop_fakephone

    # Live Text in the phone window (the 10-20 merge regressed it there).
    : > "$WORK/events.jsonl"
    start_fake || return 1
    rm -f "$WORK/lt-go" "$WORK/lt-exit"
    printf '%s\n' "enter 1" "wait-analysis" "waitfile $WORK/lt-go 120" \
        "waitfile $WORK/lt-exit 120" "exit" "wait-idle 30" "nav back" > "$WORK/lt-phone.txt"
    printf '%s\n' "waitfile $WORK/lt-go 120" "click 0.5 0.5" "scroll 120" \
        "type hello" "key cmd+shift+h" "key cmd+[" "hover 0.5 0.5" "wait 1" > "$WORK/input-lt-phone.txt"
    nfr_launch --open-phone --debug-livetext "$WORK/lt-phone.txt" \
        --debug-input-script "$WORK/input-lt-phone.txt"
    nfr_wait_ready 30 || bad "NFR the app never paired (phone Live Text)"
    wait_until 120 grep -q '"op":"analysis"' "$WORK/app.log" \
        || bad "NFR phone Live Text never finished its analysis"
    before="$(fake_counter input)"
    touch "$WORK/lt-go"
    sleep 4
    nfr_input_unchanged "Live Text (phone window)" "$before"
    after="$(fake_counter writes)"
    touch "$WORK/lt-exit"
    wait_until 30 grep -q '"op":"idle"' "$WORK/app.log" || bad "NFR phone Live Text never left the mode"
    wait_until 20 input_at_least $((before + 1)) \
        && ok "NFR frozen phone Live Text: Back after the exit reached the phone (input $(fake_counter input))" \
        || bad "NFR frozen phone Live Text: Back after the exit sent nothing (input $(fake_counter input))"
    nfr_writes_unchanged "phone Live Text enter/exit" "$after"
    stop_app
    stop_fakephone

    # Screen off: the cover swallows scroll, typing and the nav shortcuts. A
    # click on the cover is the Wake Screen button by design, so it is not
    # part of the frozen set here; the same click is covered in Live Text.
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--screen-off-after 6" start_fake || return 1
    rm -f "$WORK/off-go" "$WORK/off-wake"
    printf '%s\n' "waitfile $WORK/off-go 120" "scroll 120" "type hello" \
        "key cmd+shift+h" "key cmd+[" "waitfile $WORK/off-wake 120" "nav back" > "$WORK/input-off.txt"
    nfr_launch --open-phone --debug-input-script "$WORK/input-off.txt"
    nfr_wait_ready 30 || bad "NFR the app never paired (screen off)"
    wait_until 20 chrome_has "overlay=1" || bad "NFR the screen-off cover never appeared"
    before="$(fake_counter input)"
    touch "$WORK/off-go"
    sleep 3
    nfr_input_unchanged "screen off" "$before"
    control wake-phone >/dev/null 2>&1 || true
    wait_until 20 chrome_has "screen=on overlay=0" || bad "NFR the screen never came back"
    touch "$WORK/off-wake"
    wait_until 20 input_at_least $((before + 1)) \
        && ok "NFR frozen screen off: Back after the wake reached the phone (input $(fake_counter input))" \
        || bad "NFR frozen screen off: Back after the wake sent nothing (input $(fake_counter input))"
    stop_app
    stop_fakephone

    # Secure surface: the same frozen set behind the secure cover. There is no
    # Wake button there (the phone clears the cover itself), so nothing on the
    # window may reach the PIN pad.
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--secure-after 6" start_fake || return 1
    rm -f "$WORK/sec-go"
    printf '%s\n' "waitfile $WORK/sec-go 120" "scroll 120" "type hello" \
        "key cmd+shift+h" "key cmd+[" "wait 1" > "$WORK/input-secure.txt"
    nfr_launch --open-phone --debug-input-script "$WORK/input-secure.txt"
    nfr_wait_ready 30 || bad "NFR the app never paired (secure)"
    wait_until 20 chrome_has "overlay=1 secure=1" || bad "NFR the secure cover never appeared"
    before="$(fake_counter input)"
    touch "$WORK/sec-go"
    sleep 3
    nfr_input_unchanged "secure cover" "$before"
    stop_app
    stop_fakephone

    # Disconnected: the phone goes away; input stays home until it is back.
    : > "$WORK/events.jsonl"
    start_fake || return 1
    rm -f "$WORK/disc-go"
    # The script ends with the outage: the reconnect wait happens outside the
    # app, so its retry timers are never inside a nested script run loop.
    printf '%s\n' "waitfile $WORK/disc-go 120" "scroll 120" "type hello" \
        "key cmd+shift+h" > "$WORK/input-disc.txt"
    nfr_launch --open-phone --debug-input-script "$WORK/input-disc.txt"
    nfr_wait_ready 30 || bad "NFR the app never paired (disconnected)"
    wait_until 20 events_have '"ev":"video"' || bad "NFR no video before the disconnect"
    stop_fakephone
    wait_until 20 events_have '"state":"closed"' || bad "NFR the link never reported the disconnect"
    sleep 1
    before="$(fake_counter input)"
    touch "$WORK/disc-go"
    sleep 3
    nfr_input_unchanged "disconnected" "$before"
    start_fake || bad "NFR the phone did not come back"
    # The reconnect backoff doubles; a 64 s wait can fall between attempts.
    wait_until 150 events_have '"state":"auth_ok"' \
        || bad "NFR the window never reconnected (app: $(tail -1 "$WORK/app.log" 2>/dev/null); fake: $(tail -1 "$WORK/fake.err" 2>/dev/null); state: $(chrome_state))"
    wait_until 20 events_have '"ev":"video"' || true
    # A reconnect can flush an input the app held while the link was down; it
    # belongs to the outage, so the baseline is read after it settles.
    sleep 2
    # The new fake starts its counters at zero; the phone is back, so one Back
    # must now move them.
    after="$(fake_counter input)"
    control nav back || bad "NFR the Navigate action did not run after the reconnect: $CONTROL_REPLY"
    wait_until 40 input_at_least $((after + 1)) \
        && ok "NFR frozen disconnected: Back after the reconnect reached the phone (input $(fake_counter input))" \
        || bad "NFR frozen disconnected: Back after the reconnect sent nothing (input $(fake_counter input))"
    stop_app
    stop_fakephone

    # Frozen picture: the phone stops sending frames with the session still up.
    # The window must say so within stale_picture_ms, and say it visibly: the
    # disconnection overlay in the view tree with the app's icon
    # (stall_overlay=1 stall_icon=1), not just the `stall=` flag (WIN-39). Both
    # window styles, and the overlay goes when frames resume. One window per
    # launch so the chrome state file is that window's.
    local kind stall_ms stale_ms
    stale_ms="$(nfr_limit stale_picture_ms)"
    for kind in compact framed; do
        : > "$WORK/events.jsonl"
        defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "$([ "$kind" = framed ] && echo mat || echo bar)"
        # --stall-for: the encoder restarts after the stall, so the state must
        # clear again (a pill that never goes away would fail the last check).
        FAKE_ARGS="--stall-after 3 --stall-for 6" start_fake || return 1
        nfr_launch --open com.android.settings
        nfr_wait_ready 30 || bad "NFR the app never paired (stall, $kind)"
        wait_until 30 events_have '"ev":"stall"' || bad "NFR the fake never stalled ($kind)"
        stall_ms="$(first_event_ms ev stall)"
        if wait_ms "$stale_ms" chrome_has "stall=1"; then
            local shown_ms=$(( $(now_ms) - stall_ms ))
            ok "NFR no stale picture ($kind): the window said the picture stopped after ${shown_ms} ms (limit ${stale_ms} ms)"
        else
            bad "NFR no stale picture ($kind): the window kept the last frame as live for ${stale_ms} ms (state: $(chrome_state))"
        fi
        if wait_until 3 chrome_has "stall_overlay=1 stall_icon=1" && chrome_has "style=$kind"; then
            ok "NFR stall is visible ($kind): the \"Not responding\" overlay with its icon is in the window (state: $(chrome_state))"
        else
            bad "NFR stall is visible ($kind): the chrome has no \"Not responding\" overlay with its icon (state: $(chrome_state))"
        fi
        say "NFR stall ($kind): frames stopped, state $(chrome_state)"
        wait_until 20 events_have '"ev":"resume"' || bad "NFR the fake never resumed frames ($kind)"
        if wait_until 10 chrome_has "stall=0 stall_overlay=0"; then
            ok "NFR stall is visible ($kind): frames resumed and the overlay went away (state: $(chrome_state))"
        else
            bad "NFR stall is visible ($kind): the overlay stayed after frames resumed (state: $(chrome_state))"
        fi
        stop_app
        stop_fakephone
    done

    # A power press with app streams up (docs/PROTOCOL.md "Phone screen",
    # `power.locked`): the phone re-lights its VD group at the edge, so the
    # window holds the last frame for a grace under stale_picture_ms — no
    # "Not responding" pill and no frozen input block — and a real stall after
    # the grace still says so. The fake stalls and reports the press together.
    : > "$WORK/events.jsonl"
    defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string mat
    FAKE_ARGS="--stall-after 3 --power-locked-after 3.1" start_fake || return 1
    nfr_launch --open com.android.settings
    nfr_wait_ready 30 || bad "NFR the app never paired (power press)"
    wait_until 30 events_have '"ev":"stall"' || bad "NFR the fake never stalled (power press)"
    wait_until 10 events_have '"ev":"power_locked"' || bad "NFR the fake never sent power.locked"
    local locked_ms
    locked_ms="$(first_event_ms ev power_locked)"
    sleep 1
    if chrome_has "stall=0 stall_overlay=0"; then
        ok "NFR power press: the window held the last frame, no \"Not responding\" overlay (state: $(chrome_state))"
    else
        bad "NFR power press: the window called the phone's own press a stall (state: $(chrome_state))"
    fi
    before="$(fake_counter input)"
    control nav back || bad "NFR power press: $CONTROL_REPLY"
    wait_until 5 input_at_least $((before + 1)) \
        && ok "NFR power press: input still reached the phone inside the grace" \
        || bad "NFR power press: input was blocked inside the grace (input $before -> $(fake_counter input))"
    # The grace is 1.7 s from the report: wait from there, not from "now", so
    # the steps above cannot close the window before the re-stall.
    while [ "$(now_ms)" -lt $(( locked_ms + 1700 )) ]; do sleep 0.1; done
    say "NFR power press: $(( $(now_ms) - locked_ms )) ms after the press, waiting for a real stall"
    if wait_ms 2500 chrome_has "stall=1 stall_overlay=1"; then
        ok "NFR power press: a real stall after the grace still says \"Not responding\" (state: $(chrome_state))"
    else
        bad "NFR power press: no stall after the grace with the frames still stopped (state: $(chrome_state))"
    fi
    stop_app
    stop_fakephone

    # Occlusion: a covered window is not a live picture. AppKit throttles an
    # occluded app, so the frames stop without the phone being at fault; the
    # watchdog must not call that a stall, and the clock restarts when the
    # window is visible again. The quiet run may not cover the window (no extra
    # windows), so the app's `occlude` debug command reports what the
    # WindowServer would have said for the first window.
    : > "$WORK/events.jsonl"
    defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string bar
    # --stall-after 8: the caller has to be up and covered before the phone
    # stops, and under load `nfr_wait_ready` alone can take seconds; at 3 the
    # stall (and its 12 s resume) could be over before `occlude on`, leaving the
    # window live and the last two lines here unable to judge anything.
    FAKE_ARGS="--stall-after 8 --stall-for 12" start_fake || return 1
    nfr_launch --open com.android.settings
    nfr_wait_ready 30 || bad "NFR the app never paired (occlusion)"
    control occlude on || bad "NFR occlude on: $CONTROL_REPLY"
    local occlude_ms
    occlude_ms="$(now_ms)"
    # The stall must happen while the window is covered: a stale event from
    # before the cover would say nothing about the covered time.
    wait_until 30 eval '[ -n "$(first_event_after_ms ev stall "$occlude_ms")" ]' \
        || bad "NFR the fake never stalled while the window was covered (occlusion)"
    sleep 3
    if chrome_has "stall=0 stall_overlay=0"; then
        ok "NFR occlusion: a covered window did not call the stopped picture a stall"
    else
        bad "NFR occlusion: the covered window said the picture stopped (state: $(chrome_state))"
    fi
    control occlude off || bad "NFR occlude off: $CONTROL_REPLY"
    # The covered time must not count: no stall in the first second after the
    # window is visible again...
    sleep 1
    if chrome_has "stall=0"; then
        ok "NFR occlusion: uncovering did not stall the first second"
    else
        bad "NFR occlusion: the covered time counted as silence (state: $(chrome_state))"
    fi
    # ...and 1.5 s of real silence after that is a stall, with the overlay.
    if wait_ms "$stale_ms" chrome_has "stall=1 stall_overlay=1"; then
        ok "NFR occlusion: real silence after uncovering still stalls"
    else
        bad "NFR occlusion: a real silence after uncovering was not reported (state: $(chrome_state))"
    fi
    wait_until 20 events_have '"ev":"resume"' || bad "NFR the fake never resumed frames (occlusion)"
    if wait_until 10 chrome_has "stall=0 stall_overlay=0"; then
        ok "NFR occlusion: frames resumed and the stall went away"
    else
        bad "NFR occlusion: the stall stayed after frames resumed (state: $(chrome_state))"
    fi
    stop_app
    stop_fakephone
}
