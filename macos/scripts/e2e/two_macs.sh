# shellcheck shell=bash
# e2e/two_macs.sh — several Macs on one phone (#558): the app is one of them,
# tools/fakephone/othermac.py is the other. Sourced by check-e2e.sh after
# e2e/lib.sh; it only defines functions.
#
# What the fake cannot say anything about stays with K1 and a real phone: sound
# (MEDIA-22), the screen hold (MIRROR-28) and notifications (NOTIFY-32).

# other_start NAME — a second Mac called NAME pairs and stays. What it hears is
# $WORK/NAME.heard; other_send gives it a message to send.
other_start() {
    local name="${1:?}"
    : > "$WORK/$name.do"
    rm -f "${WORK:?}/${name:?}.heard"
    "$FAKE_PY" "$ROOT/tools/fakephone/othermac.py" --port "$PORT" --name "$name" \
        --state "$WORK/$name.json" --do "$WORK/$name.do" --heard "$WORK/$name.heard" \
        > "$WORK/$name.log" 2>&1 &
    OTHER_PIDS="${OTHER_PIDS:-} $!"
    wait_until 20 grep -qs '"t":"connected"\|"t":"refused"' "$WORK/$name.heard"
}

other_send() { printf '%s\n' "$2" >> "$WORK/$1.do"; }

other_open() {
    other_send "$1" "{\"t\":\"window.open\",\"stream\":$2,\"w\":640,\"h\":480,\"dpi\":160,\"pkg\":\"$3\"}"
}

# other_heard NAME KEY=VALUE... — NAME heard a message with every field given.
other_heard() {
    python3 - "$WORK/$1.heard" "${@:2}" <<'PY'
import json, sys
want = [pair.split("=", 1) for pair in sys.argv[2:]]
for line in open(sys.argv[1]):
    message = json.loads(line)
    if all(str(message.get(key)) == value for key, value in want):
        sys.exit(0)
sys.exit(1)
PY
}

# other_sees NAME WINDOWS — the last state NAME heard has one other Mac, the
# app, with that many windows. Prints the app's paired name.
other_sees() {
    python3 - "$WORK/$1.heard" "$2" <<'PY'
import json, sys
states = [m for m in map(json.loads, open(sys.argv[1])) if m.get("t") == "state"]
others = (states[-1].get("others") or []) if states else []
if len(others) != 1 or others[0]["windows"] != int(sys.argv[2]): sys.exit(1)
print(others[0]["name"])
PY
}

# other_lost NAME MAC LINE — after line LINE of what NAME heard came a state
# without MAC in it: MAC's session was over by then.
other_lost() {
    python3 - "$WORK/$1.heard" "$2" "$3" <<'PY'
import json, sys
later = open(sys.argv[1]).read().splitlines()[int(sys.argv[3]):]
states = [m for m in map(json.loads, later) if m.get("t") == "state"]
sys.exit(0 if any(all(o["name"] != sys.argv[2] for o in m.get("others") or []) for m in states) else 1)
PY
}

# other_frames NAME STREAM — video frames NAME has had on that stream.
other_frames() {
    python3 - "$WORK/$1.heard" "$2" <<'PY'
import json, sys
frames = [m["frames"] for m in map(json.loads, open(sys.argv[1]))
          if m.get("t") == "video" and m["stream"] == int(sys.argv[2])]
print(frames[-1] if frames else 0)
PY
}
other_has_frames() { [ "$(other_frames "$1" "$2")" -gt "$3" ]; }

# cover_shot NAME APPEARANCE — the cover as it is drawn, for the reviewer. A Mac
# without the screen recording permission takes none; nothing is asserted on it.
cover_shot() {
    local id
    id="$(await_window '$4 == 900 || $4 == 910')" && shot_window "$id" "$SHOTS/two-macs-$1-$2.png" \
        && say "shot: $SHOTS/two-macs-$1-$2.png" || say "no shot of $1"
}

others_stop() {
    # shellcheck disable=SC2086
    [ -n "${OTHER_PIDS:-}" ] && kill $OTHER_PIDS >/dev/null 2>&1
    OTHER_PIDS=""
    return 0
}

check_two_macs() {
    clean
    local ctl="$WORK/fake-ctl" chrome="$WORK/chrome.txt" saved="$WORK/pasteboard.saved" app before
    local settings=com.android.settings
    # One appearance for each cover; PD_E2E_SHOT_APPEARANCE=dark swaps them.
    local first=light second=dark
    [ "${PD_E2E_SHOT_APPEARANCE:-light}" = dark ] && { first=dark; second=light; }
    mkdir -p "$WORK-control"
    pbpaste > "$saved" 2>/dev/null
    trap 'others_stop; pbcopy < "$saved"; defaults delete "$DEFAULTS_SUITE" shareClipboard >/dev/null 2>&1; trap - RETURN' RETURN
    two_ax_has() { ax_tree | grep -qF -- "$1"; }
    live() { chrome_has "loading=0" && chrome_has "stall=0"; }

    # ---- An app that goes to the other Mac and comes back ------------------
    defaults write "$DEFAULTS_SUITE" shareClipboard -bool true
    FAKE_ARGS="--ctl-file $ctl --tls-identity $WORK/phone.identity" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open "$settings" --debug-control "$WORK-control" \
        --appearance "$first" --debug-chrome-state "$chrome" --quit-after 240
    wait_until 40 live || { bad "TWO-MACS the app's window never got its picture: $(chrome_state)"; stop_app; stop_fakephone; return 1; }

    other_start Studio && other_heard Studio t=connected \
        && ok "[PAIR-45] a second Mac paired while the first one's app was streaming" \
        || { bad "[PAIR-45] the second Mac did not get in: $(tail -3 "$WORK/Studio.log")"; stop_app; stop_fakephone; return 1; }
    live && ok "[PAIR-44] the first Mac's window did not notice" \
        || bad "[PAIR-44] the first Mac's window: $(chrome_state)"
    wait_until 5 eval 'other_sees Studio 1 >/dev/null' \
        && ok "[PAIR-46] the second Mac is told of one other Mac with one window" \
        || bad "[PAIR-46] the second Mac heard: $(grep '"state"' "$WORK/Studio.heard" | tail -1)"
    app="$(other_sees Studio 1)"

    # [WIN-95] both Macs number from 1; an app that runs twice opens on each.
    other_open Studio 1 com.android.chrome
    wait_until 15 other_has_frames Studio 1 5 \
        && ok "[WIN-95] stream 1 of the second Mac has its own picture" \
        || bad "[WIN-95] no picture on the second Mac's stream 1"
    other_send Studio '{"t":"window.close","stream":1}'
    sleep 3
    live && ok "[WIN-95] closing the second Mac's stream 1 left the first Mac's alone" \
        || bad "[WIN-95] the first Mac's window after the close: $(chrome_state)"

    # [WIN-92] [WIN-93] the second Mac opens the app this one shows.
    before="$(count_events '"t":"window.open"' | head -1)"
    other_open Studio 2 "$settings"
    wait_until 15 chrome_has "cover_phase=moved cover_buttons=bring_here" \
        && ok "[WIN-93] the window stays, under the cover with Bring It Here alone" \
        || bad "[WIN-93] the window after the move: $(chrome_state)"
    wait_until 5 two_ax_has "Moved to Studio" \
        && ok "[WIN-93] the cover says \"Moved to Studio\"" \
        || bad "[WIN-93] the cover's title is missing"
    cover_shot moved "$first"
    wait_until 15 other_has_frames Studio 2 5 \
        && ok "[WIN-92] the app plays on the Mac that asked" \
        || bad "[WIN-92] no picture on the second Mac"
    sleep 3
    [ "$(count_events '"t":"window.open"' | head -1)" = "$((before + 1))" ] \
        && ok "[WIN-93] the window that lost the app does not ask for it by itself" \
        || bad "[WIN-93] the first Mac sent a window.open by itself"
    control coverclick Bring It Here || bad "[WIN-93] Bring It Here: $CONTROL_REPLY"
    wait_until 15 live \
        && ok "[WIN-93] Bring It Here brings the picture back into the same window" \
        || bad "[WIN-93] after Bring It Here: $(chrome_state)"
    wait_until 5 other_heard Studio t=window.closed stream=2 reason=moved_to_computer "name=$app" \
        && ok "[WIN-92] the other Mac is told where the app went" \
        || bad "[WIN-92] the other Mac heard: $(grep window.closed "$WORK/Studio.heard" | tail -1)"

    # [SHARE-38] a copy made on one Mac is on the other.
    other_send Studio '{"t":"clip.enable","on":true}'
    sleep 1
    other_send Studio '{"t":"clip.set","text":"pd-two-macs-1"}'
    wait_until 10 eval '[ "$(pbpaste)" = pd-two-macs-1 ]' \
        && ok "[SHARE-38] a copy on the second Mac reaches this one" \
        || bad "[SHARE-38] the second Mac's copy never reached this one"
    printf '%s' pd-two-macs-2 | pbcopy
    wait_until 10 other_heard Studio t=clip.set text=pd-two-macs-2 \
        && ok "[SHARE-38] and a copy on this Mac reaches the second" \
        || bad "[SHARE-38] the second Mac never got this Mac's copy"
    ! other_heard Studio t=clip.set text=pd-two-macs-1 \
        && ok "[SHARE-38] no copy goes back to the Mac it came from" \
        || bad "[SHARE-38] the second Mac got its own copy back"

    # [PAIR-43] three have a place; the fourth hears so.
    other_start Air
    other_start Mini
    other_heard Air t=connected && other_heard Mini t=refused && grep -q full "$WORK/Mini.heard" \
        && ok "[PAIR-43] a third Mac gets in and a fourth is told the phone is full" \
        || bad "[PAIR-43] third: $(head -1 "$WORK/Air.heard") fourth: $(head -1 "$WORK/Mini.heard")"

    # [WIN-94] this Mac's session ends, the other takes the app, this Mac returns.
    # Ended first, then opened: the other way round is a plain move (WIN-93).
    before="$(wc -l < "$WORK/Studio.heard" | tr -d ' ')"
    echo "end $app" > "$ctl"
    wait_until 10 other_lost Studio "$app" "$before" \
        || bad "[WIN-94] the first Mac's session did not end"
    other_open Studio 3 "$settings"
    wait_until 40 events_have '"take":false' \
        && ok "[WIN-94] a window that re-opens after a lost session asks with take: false" \
        || bad "[WIN-94] no window.open with take: false"
    wait_until 15 chrome_has "cover_phase=moved cover_buttons=bring_here" \
        && ok "[WIN-94] and shows where the app is instead of taking it" \
        || bad "[WIN-94] the returned window: $(chrome_state)"
    before="$(other_frames Studio 3)"
    wait_until 10 other_has_frames Studio 3 "$before" && ! other_heard Studio t=window.closed stream=3 \
        && ok "[WIN-94] the other Mac keeps the app" \
        || bad "[WIN-94] the other Mac lost the app"
    stop_app
    others_stop
    stop_fakephone
    wait_until 5 no_fakephone

    # ---- No room: the other Mac has all four windows (WIN-32) ---------------
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--tls-identity $WORK/phone.identity" start_fake || return 1
    other_start Studio
    local pkg n=0
    for pkg in com.whatsapp com.spotify.music com.google.android.gm com.google.android.apps.maps; do
        n=$((n + 1))
        other_open Studio "$n" "$pkg"
    done
    wait_until 20 other_heard Studio t=window.opened stream=4 || bad "TWO-MACS the second Mac has no four windows"
    launch --connect "127.0.0.1:$PORT" --open "$settings" --debug-control "$WORK-control" \
        --appearance "$second" --debug-chrome-state "$chrome" --quit-after 120
    wait_until 40 chrome_has "cover_phase=no_room cover_buttons=try_again" \
        && ok "[WIN-32] with the phone's four windows on another Mac, the fifth waits under the cover" \
        || bad "[WIN-32] the fifth window: $(chrome_state)"
    wait_until 5 two_ax_has "No room for Settings yet" \
        && ok "[WIN-32] the cover says \"No room for Settings yet\"" \
        || bad "[WIN-32] the cover's title is missing"
    two_ax_has "runs 4 app windows at once. Close one here or on Studio." \
        && ok "[WIN-32] and names the Mac to close one on" \
        || bad "[WIN-32] the cover's line is missing"
    cover_shot no-room "$second"
    other_send Studio '{"t":"window.close","stream":4}'
    sleep 2
    chrome_has "cover_phase=no_room" \
        && ok "[WIN-32] room alone does not open it" \
        || bad "[WIN-32] the window asked by itself: $(chrome_state)"
    control coverclick Try Again || bad "[WIN-32] Try Again: $CONTROL_REPLY"
    wait_until 15 live \
        && ok "[WIN-32] Try Again opens it in the same window" \
        || bad "[WIN-32] after Try Again: $(chrome_state)"
    stop_app
    others_stop
    stop_fakephone
    wait_until 5 no_fakephone
}
