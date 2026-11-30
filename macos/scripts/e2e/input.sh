# shellcheck shell=bash
# e2e/input.sh — input into a stream window: input (C7), hover, mouseback,
# pinch (C13), density (C16), trackpad, pause (C8) and nav (C11).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- C7: input ------------------------------------------------------------

# The same assertions for both input modes: the events the phone logged for
# the script (or the CGEvents) must show the press at the centre, the drag,
# the scroll, the text and the right-click's nav back.
assert_input() {
    local down moves up first nx ny
    down="$(grep -c '"kind":"touch","stream":1,"action":0' "$WORK/events.jsonl" || true)"
    moves="$(grep -c '"kind":"touch","stream":1,"action":2' "$WORK/events.jsonl" || true)"
    up="$(grep -c '"kind":"touch","stream":1,"action":1' "$WORK/events.jsonl" || true)"
    [ "${down:-0}" -ge 1 ] && ok "C7 touch down ($down)" || bad "C7 no touch down"
    [ "${moves:-0}" -ge 5 ] && ok "C7 drag moves ($moves)" || bad "C7 only $moves move events"
    [ "${up:-0}" -ge 1 ] && ok "C7 touch up ($up)" || bad "C7 no touch up"

    first="$(grep '"kind":"touch","stream":1,"action":0' "$WORK/events.jsonl" | head -1)"
    nx="$(echo "$first" | grep -oE '"nx":[-0-9.]+' | cut -d: -f2)"
    ny="$(echo "$first" | grep -oE '"ny":[-0-9.]+' | cut -d: -f2)"
    python3 - "$nx" "$ny" <<'PY' && ok "C7 down at center (nx=$nx ny=$ny)" || bad "C7 down not centered (nx=$nx ny=$ny)"
import sys
nx, ny = float(sys.argv[1]), float(sys.argv[2])
sys.exit(0 if abs(nx - 0.5) <= 0.03 and abs(ny - 0.5) <= 0.03 else 1)
PY

    [ "$(grep -c '"kind":"scroll","stream":1' "$WORK/events.jsonl")" -ge 1 ] \
        && ok "C7 scroll event" || bad "C7 no scroll event"
    # A wheel/trackpad move "up" (dy > 0) must reach the phone as a positive
    # vscroll with no hscroll; the scripted run adds a "down" one that must be negative.
    local scrolls
    scrolls="$(python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if '"kind":"scroll","stream":1' in l]
if not rows:
    print("none")
    sys.exit(0)
up = rows[0]
bad = []
if not up["v"] > 0: bad.append("first vscroll %s not > 0" % up["v"])
if up["h"] != 0: bad.append("first hscroll %s not 0" % up["h"])
if abs(up["nx"] - 0.5) > 0.03 or abs(up["ny"] - 0.5) > 0.03: bad.append("not at the centre")
if len(rows) > 1 and not rows[1]["v"] < 0: bad.append("second vscroll %s not < 0" % rows[1]["v"])
print("ok v=%s" % ",".join(str(r["v"]) for r in rows) if not bad else "; ".join(bad))
PY
)"
    case "$scrolls" in
        ok*) ok "C7 scroll direction ($scrolls)" ;;
        *) bad "C7 scroll direction: $scrolls" ;;
    esac
    events_have '"text":"hi"' \
        && ok "C7 typed text" || bad "C7 no text event"
    events_have '"t":"nav"' && events_have '"action":"back"' \
        && ok "C7 right click -> nav back" || bad "C7 no nav back"
}

# check_input — scripted in-process input (default). The script runs as soon
# as the first video frame size arrives; the last action's nav back is the
# signal that the whole script has been delivered.
check_input() {
    begin_shared || return 1
    # The script's right click is the "delivered" signal and asserts one Back,
    # so the Input setting is Back here; the default (Long press) has its own
    # steps in `mouseback`.
    control secondary-click back || bad "C7 secondary-click back: $CONTROL_REPLY"
    printf '%s\n' "click 0.5 0.5" "drag 0.5 0.5 0.7 0.5" "scroll 3" "scroll -2" "type hi" \
        "rightclick 0.5 0.5" > "$WORK/input.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/input.txt" || return 1
    wait_until 30 events_have '"action":"back"' \
        || { bad "C7 scripted input did not reach the phone"; say "app log: $(tail -3 "$WORK/app.log")"; }
    assert_input
    stop_app
    stop_fakephone
}

# check_input_global — real CGEvents at the window (needs the window visible and
# focused, and nothing covering it). Optional sanity check of the global path.
check_input_global() {
    [ "$VISIBLE" = "1" ] || { skip_visible "input-global (real CGEvents through the window server are its point)"; return 0; }
    clean
    start_fake || return 1
    # The real right click below is the "delivered" signal and asserts Back.
    defaults write "$DEFAULTS_SUITE" "input.secondaryClick" -string back
    launch --connect "127.0.0.1:$PORT" \
        --open com.android.settings --quit-after 60
    wait_until 30 events_have '"ev":"video","stream":1,' || bad "C7 no video config"
    local win
    win="$(await_window '$4 == 900')" || { bad "C7 no app window"; stop_app; return 1; }
    cg_input click --window "$win"
    cg_input drag --window "$win" --dx 200 --dy 0 --steps 20
    cg_input scroll --window "$win" --dy 3
    cg_input type --text hi
    cg_input rclick --window "$win"
    wait_until 15 events_have '"action":"back"'
    assert_input
    stop_app
    stop_fakephone
}

# --- Hover ----------------------------------------------------------------

# hv_hover_count <action> — how many hover frames of that action the fakephone
# received on stream 1 (0 enter, 1 move, 2 exit).
hv_hover_count() {
    local n
    n="$(grep -c "\"kind\":\"hover\",\"stream\":1,\"action\":$1," "$WORK/events.jsonl" 2>/dev/null || true)"
    echo "${n:-0}"
}

# check_hover — the Mac pointer over the video is a mouse hovering Android:
# HOVER (0x13) becomes ACTION_HOVER_ENTER/MOVE/EXIT. Moving in enters and
# moves, leaving the video exits, a click sends the exit before its touch
# DOWN and the next move enters again after the release, and Settings ▸ Input
# "Hover over Android apps" off sends no hover at all. Scripted only: the
# driver delivers the moves to the view, so no pointer, focus or window
# position is involved (a real-pointer variant would be visible-only).
check_hover() {
    begin_shared || return 1
    rm -f "$WORK"/hv-*
    cat > "$WORK/hover.txt" <<SCRIPT
hover 0.5 0.5
waitfile $WORK/hv-enter
hover 0.55 0.5
wait 0.03
hover 0.6 0.5
wait 0.03
hover 0.65 0.45
wait 0.03
hover 0.7 0.4
waitfile $WORK/hv-out
hoverout
waitfile $WORK/hv-click
click 0.5 0.5
waitfile $WORK/hv-again
hover 0.5 0.5
waitfile $WORK/hv-off
hoversetting off
waitfile $WORK/hv-moves
hover 0.3 0.3
hover 0.7 0.7
hover 0.9 0.9
wait 0.6
SCRIPT
    open_shared --open com.android.settings --debug-input-script "$WORK/hover.txt" || return 1
    wait_until 30 eval '[ "$(hv_hover_count 0)" -ge 1 ]' \
        || { bad "HV the pointer over the video sent no hover enter"; say "app log: $(tail -3 "$WORK/app.log")"; }

    # Enter carries the point in video coordinates.
    python3 - "$WORK/events.jsonl" <<'PY' && ok "HV enter at the point the pointer is over" \
        || bad "HV enter has the wrong coordinates"
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1]) if '"kind":"hover","stream":1,"action":0' in l]
e = rows[0]
sys.exit(0 if abs(e["nx"] - 0.5) <= 0.03 and abs(e["ny"] - 0.5) <= 0.03 else 1)
PY
    touch "$WORK/hv-enter"

    wait_until 10 eval '[ "$(hv_hover_count 1)" -ge 1 ]' \
        && ok "HV moves follow the enter ($(hv_hover_count 1))" \
        || bad "HV no hover move reached the phone"
    touch "$WORK/hv-out"

    wait_until 10 eval '[ "$(hv_hover_count 2)" -ge 1 ]' \
        && ok "HV leaving the video sends the exit" \
        || bad "HV no hover exit after hoverout"
    touch "$WORK/hv-click"

    wait_until 10 eval '[ "$(grep -c "\"kind\":\"touch\",\"stream\":1,\"action\":0" "$WORK/events.jsonl")" -ge 1 ]' \
        && ok "HV a click still sends its touch down" \
        || bad "HV the click made no touch down"
    touch "$WORK/hv-again"

    wait_until 10 eval '[ "$(hv_hover_count 0)" -ge 2 ]' \
        && ok "HV the next move after the release enters again" \
        || bad "HV no second enter after the click"

    # Order: the exit precedes the click's DOWN, the UP precedes the re-enter.
    python3 - "$WORK/events.jsonl" <<'PY' && ok "HV exit before the touch DOWN, enter again after the UP" \
        || bad "HV hover and touch order is wrong"
import json, sys
rows = []
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") != "input" or e.get("stream") != 1:
        continue
    if e.get("kind") == "hover":
        rows.append(("hover", e["action"]))
    elif e.get("kind") == "touch":
        rows.append(("touch", e["action"]))
down = next(i for i, r in enumerate(rows) if r == ("touch", 0))
up = next(i for i, r in enumerate(rows) if r == ("touch", 1))
exit_before_down = any(r == ("hover", 2) for r in rows[:down])
enter_after_up = any(r == ("hover", 0) for r in rows[up + 1:])
sys.exit(0 if exit_before_down and enter_after_up else 1)
PY

    # Rate: at most one move per 16 ms (62/s); the Mac coalesces, so no two
    # received moves are closer than a frame.
    python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
moves = []
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "input" and e.get("kind") == "hover" and e.get("stream") == 1 and e.get("action") == 1:
        moves.append(e["ts"])
if not moves:
    print("no moves"); sys.exit(0)
gaps = [b - a for a, b in zip(moves, moves[1:])]
span = max(moves) - min(moves)
rate = (len(moves) - 1) / span if span > 0 else 0.0
ok = (not gaps or min(gaps) >= 0.012) and rate <= 62.0
print("%s %d moves, min gap %.1f ms, %.1f/s" %
      ("ok" if ok else "bad", len(moves), (min(gaps) * 1000) if gaps else 0.0, rate))
sys.exit(0 if ok else 1)
PY
    [ $? -eq 0 ] && ok "HV the move rate is held to one per frame" || bad "HV the move rate is too high"

    # Setting off: the moves after it send nothing at all. The script turns it
    # off after hv-off and only moves after hv-moves, so the count in between
    # is the baseline.
    local before after
    touch "$WORK/hv-off"
    sleep 1.0
    before="$(grep -c '"kind":"hover"' "$WORK/events.jsonl" 2>/dev/null || true)"
    touch "$WORK/hv-moves"
    sleep 1.5
    after="$(grep -c '"kind":"hover"' "$WORK/events.jsonl" 2>/dev/null || true)"
    [ "${after:-0}" = "${before:-0}" ] \
        && ok "HV the setting off sends no hover (${after:-0} frames before and after)" \
        || bad "HV the setting off still sent $((after - before)) hover frames"

    stop_app
}


# mb_nav_count <stream> <action> — how many `nav` messages of that action and
# stream the fakephone received.
mb_nav_count() {
    python3 - "$WORK/events.jsonl" "$1" "$2" <<'PY'
import json, sys
stream, action = int(sys.argv[2]), sys.argv[3]
n = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("t") == "nav" \
            and msg.get("stream") == stream and msg.get("action") == action:
        n += 1
print(n)
PY
}

# mb_touch_count <stream> — an extra-button press must never become a TOUCH.
mb_touch_count() {
    local n
    n="$(grep -c "\"kind\":\"touch\",\"stream\":$1," "$WORK/events.jsonl" 2>/dev/null || true)"
    echo "${n:-0}"
}

# check_mouseback — the mouse's side Back button (otherMouseDown with
# buttonNumber 3, delivered by the scripted driver to the view under it the way
# the window dispatches it) is one Android Back per
# press in a stream window, exactly like the header's Back: no repeat while
# held (a held press drags and still counts one) and nothing on mouse-up. The
# Forward button (4) does nothing, and no extra-button press, drag or release
# ever becomes a TOUCH on that stream. Mouse utilities often deliver the Back
# button as something else: a ⌘[ keystroke counts one Back and never a KEY
# frame (a .swipe event has no CGEvent synthesizer; unit tests cover it). Both
# window kinds get it: an app window, then the phone-mode window. The driver
# waits for a file before each next press, so every count is read in between.
# PD_E2E_VISIBLE=1 adds one press as a real CGEvent through the window server.
check_mouseback() {
    begin_shared || return 1

    # Phase A: an app window (the only stream window -> stream 1). Floated, so a
    # visible run's real press lands on it and not on the Deck.
    rm -f "$WORK"/mb-step-*
    printf '%s\n' "sidebutton 3" "waitfile $WORK/mb-step-forward" "sidebutton 4" \
        "waitfile $WORK/mb-step-held" "sidebutton 3 0.4 80 6 12" \
        "waitfile $WORK/mb-step-key" "key cmd+[" \
        "waitfile $WORK/mb-step-secondary" "rightclick 0.5 0.5" \
        "waitfile $WORK/mb-step-backset" "rightclick 0.5 0.5" > "$WORK/mb-a.txt"
    open_shared --open com.android.settings --float-windows --debug-input-script "$WORK/mb-a.txt" || return 1
    wait_until 30 events_have '"ev":"video","stream":1,' \
        || { bad "MB no video config for the app window"; stop_app; stop_fakephone; return 1; }
    local win navs keys touches
    win="$(await_window '$4 == 900')" \
        || { bad "MB no 900 pt app window"; stop_app; stop_fakephone; return 1; }

    wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "1" ]' \
        && ok "MB side Back -> exactly one nav back" \
        || bad "MB side Back: $(mb_nav_count 1 back) nav back"
    touches="$(mb_touch_count 1)"
    [ "$touches" = "0" ] \
        && ok "MB the Back press made no touches" \
        || bad "MB the Back press made $touches touch frames"

    touch "$WORK/mb-step-forward"
    sleep 2
    navs="$(mb_nav_count 1 back)"
    touches="$(mb_touch_count 1)"
    [ "$navs" = "1" ] && [ "$touches" = "0" ] \
        && ok "MB Forward does nothing (still $navs nav back, $touches touches)" \
        || bad "MB Forward leaked: $navs nav back, $touches touches"

    touch "$WORK/mb-step-held"
    wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "2" ]' \
        && ok "MB a held press is exactly one more Back (drags add none)" \
        || bad "MB held press: $(mb_nav_count 1 back) nav back"
    touches="$(mb_touch_count 1)"
    [ "$touches" = "0" ] \
        && ok "MB the held press and its release made no touches" \
        || bad "MB the held press made $touches touch frames"

    # Mouse utilities also turn a Back button into a ⌘[ keystroke; the event
    # goes to the key window, which the driver makes this window.
    # ⌘[ is consumed as Back, never also forwarded as a KEY ([ is not in
    # metaKeyMap). A received nav makes fakephone log the KEYCODE_BACK down/up
    # it performs for the action, so the invariant is: every key frame in the
    # log is one of those nav-emulation pairs — no key frame of our own.
    touch "$WORK/mb-step-key"
    wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "3" ]' \
        && ok "MB Cmd-[ is exactly one more Back" \
        || bad "MB Cmd-[: $(mb_nav_count 1 back) nav back"
    keys="$(grep -c '"kind":"key","stream":1,' "$WORK/events.jsonl" 2>/dev/null || true)"
    navkeys="$(grep -c '"kind":"key","stream":1,"action":[01],"keycode":4,"meta":0,' "$WORK/events.jsonl" 2>/dev/null || true)"
    [ "$keys" = "$navkeys" ] \
        && ok "MB Cmd-[ sent no key frames (all $keys keys are fakephone's nav emulation)" \
        || bad "MB Cmd-[ leaked $((keys - navkeys)) key frames of $keys"
    # A secondary click (Settings ▸ Input, the default Long press): the touch
    # goes down at the pointer and stays down for the long-press timeout, then
    # up — no nav back. A quick two-finger click still opens the context menu.
    control secondary-click longPress || bad "MB secondary-click longPress: $CONTROL_REPLY"
    touch "$WORK/mb-step-secondary"
    if wait_until 10 eval '[ "$(mb_touch_count 1)" = "2" ]'; then
        ok "MB secondary click: the long press sent one down and one up"
    else
        bad "MB secondary click: $(mb_touch_count 1) touch frames (wanted 2)"
    fi
    hold="$(python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
down = up = None
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "input" and event.get("kind") == "touch" and event.get("stream") == 1:
        if event.get("action") == 0: down = event["ts"]
        if event.get("action") == 1: up = event["ts"]
print("%.2f" % ((up - down) if down is not None and up is not None else 0))
PY
)"
    if awk -v h="$hold" 'BEGIN { exit !(h >= 0.5) }'; then
        ok "MB secondary click: the touch was held ${hold}s (Android's long press)"
    else
        bad "MB secondary click: the touch was held only ${hold}s"
    fi
    [ "$(mb_nav_count 1 back)" = "3" ] \
        && ok "MB secondary click: the default long press sent no Back" \
        || bad "MB secondary click leaked a Back: $(mb_nav_count 1 back)"
    control secondary-click back || bad "MB secondary-click back: $CONTROL_REPLY"
    touch "$WORK/mb-step-backset"
    wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "4" ]' \
        && ok "MB secondary click with the Back setting -> exactly one nav back" \
        || bad "MB secondary click Back: $(mb_nav_count 1 back) nav back"
    [ "$(mb_touch_count 1)" = "2" ] \
        && ok "MB secondary click with the Back setting made no touch" \
        || bad "MB secondary click Back made $(mb_touch_count 1) touch frames"
    control secondary-click longPress >/dev/null 2>&1 || true

    # Phase B: the phone-mode window (also a stream window -> stream 1 again).
    next_shared
    printf '%s\n' "sidebutton 3" > "$WORK/mb-b.txt"
    open_shared --open-phone --float-windows --debug-input-script "$WORK/mb-b.txt" || return 1
    wait_until 30 events_have '"ev":"video","stream":1,' \
        || { bad "MB no video config for the phone window"; stop_app; stop_fakephone; return 1; }
    win="$(await_window '$5 > $4')" \
        || { bad "MB no portrait phone window"; stop_app; stop_fakephone; return 1; }
    wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "1" ]' \
        && ok "MB the phone window's side Back is exactly one nav back" \
        || bad "MB phone window: $(mb_nav_count 1 back) nav back"
    touches="$(mb_touch_count 1)"
    [ "$touches" = "0" ] \
        && ok "MB no touches in the phone window either" \
        || bad "MB the phone window made $touches touch frames"
    if [ "$VISIBLE" = "1" ]; then
        cg_input bpress --window "$win" --button 3
        wait_until 10 eval '[ "$(mb_nav_count 1 back)" = "2" ]' \
            && ok "MB a real side Back CGEvent through the window server is one more nav back" \
            || bad "MB real side Back: $(mb_nav_count 1 back) nav back"
    else
        skip_visible "MB side Back as a real CGEvent through the window server"
    fi
    stop_app
}

# --- C13: pinch / rotate gestures ------------------------------------------
# check_pinch — trackpad pinch and rotate are synthesized as a two-pointer
# TOUCH sequence: down(0), down(1), coalesced moves, up(1), up(0). The pair's
# distance follows the pinch scale, its pixel-space angle follows the rotation;
# the right click at the end of the script says the whole script was delivered.
#
# The script leads with "wait 1.5": right after launch the opening app's stream
# window is key, then the deck and the pairing sheet take it back in turn — a
# key change mid-gesture cancels the gesture by design, and a script armed on
# the video-size note starts inside that churn. C15's scripts wait for the same
# reason; the gestures land the same either way, just after the windows settle.
check_pinch() {
    begin_shared || return 1
    # The closing right click is the "delivered" signal and asserts Back.
    control secondary-click back || bad "C13 secondary-click back: $CONTROL_REPLY"
    printf '%s\n' "wait 1.5" "pinch 0.5 0.5 1.5" "pinch 0.5 0.5 0.6" \
        "rotate 0.5 0.5 90" "rightclick 0.5 0.5" > "$WORK/pinch.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/pinch.txt" || return 1
    wait_until 30 events_have '"action":"back"' \
        || { bad "C13 scripted gestures did not reach the phone"; say "app log: $(tail -3 "$WORK/app.log")"; }
    local verdicts
    verdicts="$(python3 - "$WORK/events.jsonl" <<'PY' || true
import json, math, sys

path = sys.argv[1]
touches = []
video = (0.0, 0.0)
for line in open(path):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "video" and event.get("config") and event.get("stream") == 1:
        video = (float(event["w"]), float(event["h"]))
    if event.get("ev") != "input" or event.get("kind") != "touch" or event.get("stream") != 1:
        continue
    touches.append({
        "action": int(event["action"]),
        "pointer": int(event.get("pointer", event.get("pointerId"))),
        "nx": float(event["nx"]),
        "ny": float(event["ny"]),
    })

if video == (0.0, 0.0):
    video = (1000.0, 1000.0)


def verdict(good, label, detail=""):
    print(("ok: " if good else "bad: ") + label + ((": " + detail) if detail else ""))


def gestures(events):
    """One gesture per pointer-0 down; everything after it belongs to it."""
    found, current = [], None
    for event in events:
        if event["action"] == 0 and event["pointer"] == 0:
            current = []
            found.append(current)
        if current is not None:
            current.append(event)
    return found


def move_pairs(events):
    """(pointer 0, pointer 1) pairs in order: one pair per coalesced move."""
    pairs, pending = [], None
    for event in events:
        if event["action"] != 2:
            continue
        if event["pointer"] == 0:
            pending = event
        elif pending is not None:
            pairs.append((pending, event))
            pending = None
    return pairs


def pixel_span(a, b):
    return math.hypot((a["nx"] - b["nx"]) * video[0], (a["ny"] - b["ny"]) * video[1])


def pixel_angle(a, b):
    return math.degrees(math.atan2((a["ny"] - b["ny"]) * video[1], (a["nx"] - b["nx"]) * video[0]))


def normalized_span(a, b):
    return math.hypot(a["nx"] - b["nx"], a["ny"] - b["ny"])


def midpoint(a, b):
    return ((a["nx"] + b["nx"]) / 2, (a["ny"] + b["ny"]) / 2)


def near(a, b, tolerance):
    return abs(a - b) <= tolerance


def ordered(events):
    actions = [e["action"] for e in events]
    pointers = [e["pointer"] for e in events]
    head = actions[:2] == [0, 0] and pointers[:2] == [0, 1]
    tail = len(actions) >= 4 and actions[-2:] == [1, 1] and pointers[-2:] == [1, 0]
    return actions, pointers, head and tail


def check_gesture(events, label):
    actions, pointers, good = ordered(events)
    verdict(good, "C13 %s: down(0), down(1) ... up(1), up(0)" % label,
            "actions=%s pointers=%s" % (actions, pointers))
    return good


def check_pinch(events, scale, label):
    if not check_gesture(events, label):
        return
    down, first = events[0], events[1]
    start = normalized_span(down, first)
    verdict(near(start, 0.16, 0.02), "C13 %s: starts 0.16 apart (0.08 half-span)" % label,
            "%.3f" % start)
    mid = midpoint(down, first)
    verdict(near(mid[0], 0.5, 0.005) and near(mid[1], 0.5, 0.005),
            "C13 %s: pair is symmetric around the cursor" % label, "midpoint=%.3f,%.3f" % mid)
    pairs = move_pairs(events)
    if len(pairs) < 2:
        verdict(False, "C13 %s: several coalesced move pairs" % label, "got %d" % len(pairs))
        return
    verdict(True, "C13 %s: coalesced move pairs" % label, "got %d" % len(pairs))
    spans = [normalized_span(a, b) for a, b in pairs]
    ascending = all(b >= a - 1e-6 for a, b in zip(spans, spans[1:]))
    monotonic = ascending if scale > 1 else all(b <= a + 1e-6 for a, b in zip(spans, spans[1:]))
    expected = 0.16 * scale
    detail = "spans=%.3f..%.3f expected=%.3f" % (spans[0], spans[-1], expected)
    verdict(monotonic, "C13 %s: distance %s across the moves" % (label, "grows" if scale > 1 else "shrinks"),
            detail)
    verdict(near(spans[-1], expected, 0.012), "C13 %s: final distance is 0.16 x %.2f" % (label, scale), detail)
    up = (events[-2], events[-1])  # up(1), up(0)
    verdict(near(normalized_span(*up), normalized_span(*pairs[-1]), 0.01),
            "C13 %s: ups at the last move's position" % label,
            "up=%.3f last=%.3f" % (normalized_span(*up), normalized_span(*pairs[-1])))


def check_rotate(events, degrees, label):
    if not check_gesture(events, label):
        return
    down, first = events[0], events[1]
    pairs = move_pairs(events)
    if len(pairs) < 2:
        verdict(False, "C13 %s: several coalesced move pairs" % label, "got %d" % len(pairs))
        return
    verdict(True, "C13 %s: coalesced move pairs" % label, "got %d" % len(pairs))
    start = pixel_span(down, first)
    spans = [pixel_span(a, b) for a, b in pairs]
    worst = max(abs(s - start) for s in spans)
    verdict(worst <= 0.08 * start, "C13 %s: rotation keeps the pair's distance" % label,
            "start=%.0fpx worst=%.0fpx" % (start, worst))
    turned = pixel_angle(pairs[-1][0], pairs[-1][1]) - pixel_angle(down, first)
    turned = (turned + 180) % 360 - 180
    verdict(near(turned, -degrees, 12),
            "C13 %s: pair turns %.0f deg counter-clockwise" % (label, degrees),
            "turned=%.1f" % turned)
    for pair in pairs:
        mid = midpoint(*pair)
        if not (near(mid[0], 0.5, 0.01) and near(mid[1], 0.5, 0.01)):
            verdict(False, "C13 %s: pair stays around the cursor" % label, "midpoint=%.3f,%.3f" % mid)
            return
    verdict(True, "C13 %s: pair stays around the cursor" % label)


found = gestures(touches)
verdict(len(found) == 3, "C13 three gesture TOUCH sequences", "got %d" % len(found))
if len(found) == 3:
    check_pinch(found[0], 1.5, "pinch 1.5")
    check_pinch(found[1], 0.6, "pinch 0.6")
    check_rotate(found[2], 90, "rotate 90")
PY
)"
    if [ -z "$verdicts" ]; then
        bad "C13 the gesture checker produced no verdicts"
    else
        while IFS= read -r line; do
            case "$line" in
                "ok: "*)  ok "${line#ok: }" ;;
                "bad: "*) bad "${line#bad: }" ;;
            esac
        done <<< "$verdicts"
    fi
    stop_app
    stop_fakephone
}

# --- C16: density ----------------------------------------------------------

# The dpi the phone last got for a stream (its window.open or window.resize).
stream_dpi() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys

last = None
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if msg.get("t") in ("window.open", "window.resize") and msg.get("stream") == int(sys.argv[2]):
        last = msg.get("dpi")
print(last if last is not None else "none")
PY
}

# stream_dpi_is STREAM DPI — for wait_until (a plain [ ] would evaluate its
# command substitution once, before the app had a chance to resize).
stream_dpi_is() { [ "$(stream_dpi "$1")" = "$2" ]; }

# density_stored_is PACKAGE VALUE — the stored override, for wait_until.
density_stored_is() {
    [ "$(defaults read "$DEFAULTS_SUITE" "chrome.density.$1" 2>/dev/null)" = "$2" ]
}

# check_density — View ▸ Density (WindowDensity.swift): an app's override
# changes the dpi the phone gets for that app's windows (160 × backing scale ×
# density, over the window's 900x600 pt stream quantised to 16 px) and leaves
# another app's windows alone; "Default" clears it and the window follows
# Settings → General again. The choice lands under chrome.density.<package>
# (the style store's scheme), and the profile reset forgets it.
check_density() {
    # A phone that answers a resize with nothing (an old build: no
    # `window.resize.ack`, and a same-size dpi change keeps the encoder, so no
    # new CONFIG either). One unanswered request used to swallow every later
    # press, so the window stayed at the first density until it was reopened:
    # the burst must still reach the phone's last value (WIN-37). This runs
    # before the shared app, against its own phone, so nothing acking can
    # answer for it.
    clean
    FAKE_ARGS="--no-resize-ack" start_fake || return 1
    grep -q "window.resize acks off" "$WORK/fake.err" \
        || { bad "C16 the old-phone phase's fakephone does not say acks are off"; end_shared; return 1; }
    say "C16 old-phone phase: fakephone answers no resize"
    launch_shared --connect "127.0.0.1:$PORT"
    open_shared --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" || return 1
    wait_until 20 events_have '"ev":"video","stream":1,' \
        || { bad "C16 no video for the old-phone burst window"; end_shared; return 1; }
    sleep 1
    # The launch's pairing sheet takes the key window from the first stream
    # window and leaves none when it closes (C13's scripts wait out the same
    # churn). A person brings the window back by clicking its Deck tile; the
    # keys below need it key or they land nowhere.
    control open --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" || return 1
    control keywindow "$WORK/keywindow.txt" >/dev/null 2>&1 || true
    [ "$(sed -n 2p "$WORK/keywindow.txt" 2>/dev/null)" = "Settings (FakePhone)" ] \
        && ok "C16 the old-phone window is key before the burst" \
        || bad "C16 the old-phone window is not key before the burst ($(tr '\n' '|' < "$WORK/keywindow.txt" 2>/dev/null))"
    local press pw0 top0
    pw0=$((900 * RUN_SCALE))
    top0=$(python3 -c "print(int(160 * $pw0 / 900 * 1.5 + 0.5))")
    for press in 1 2 3 4 5 6 7 8 9 10; do
        control key "cmd+=" || bad "C16 old-phone burst press $press: $CONTROL_REPLY"
    done
    wait_until 20 density_stored_is com.android.settings 1.5 \
        || bad "[WIN-37] C16 the old-phone burst left the override: $(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>&1)"
    wait_until 8 stream_dpi_is 1 "$top0" \
        && ok "[WIN-37] an old phone that answers nothing still gets the last density ($top0)" \
        || bad "[WIN-37] C16 the old-phone burst stopped at dpi $(stream_dpi 1) (wanted $top0)"
    end_shared

    begin_shared || return 1
    # The app's dpi: 160 × the exact video width / the 900 pt stream, at the
    # run's backing scale (VideoGeometry.dpi).
    local pw base high
    pw=$((900 * RUN_SCALE))
    base=$(python3 -c "print(int(160 * $pw / 900 + 0.5))")
    high=$(python3 -c "print(int(160 * $pw / 900 * 1.25 + 0.5))")
    rm -f "$WORK/density-step-restore"
    printf '%s\n' "wait 0.8" "density com.android.settings 125" \
        "waitfile $WORK/density-step-restore 60" \
        "density com.android.settings default" "wait 6" > "$WORK/density.txt"
    open_shared --open com.android.settings,com.whatsapp --debug-input-script "$WORK/density.txt" || return 1
    wait_until 30 events_have '"ev":"video","stream":2,' \
        || { bad "C16 no video for the second app's window"; stop_app; stop_fakephone; return 1; }

    wait_until 20 stream_dpi_is 1 "$high" \
        && ok "[WIN-10] C16 View ▸ Density 125% took the settings window's dpi to $high" \
        || bad "[WIN-10] C16 settings window dpi: $(stream_dpi 1) (wanted $high)"
    [ "$(stream_dpi 2)" = "$base" ] \
        && ok "[WIN-10] C16 the other app's window kept its dpi ($base)" \
        || bad "[WIN-10] C16 the other app's window followed: $(stream_dpi 2) (wanted $base)"
    python3 - "$WORK/events.jsonl" "$base" <<'PY' && ok "[WIN-10] C16 and was never resized for the override" \
        || bad "[WIN-10] C16 the other app's window saw a density resize"
import json, sys

base, seen = int(sys.argv[2]), False
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if msg.get("t") in ("window.open", "window.resize") and msg.get("stream") == 2:
        seen = True
        if msg.get("dpi") != base:
            sys.exit(1)
sys.exit(0 if seen else 1)
PY
    [ "$(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>/dev/null)" = "1.25" ] \
        && ok "[WIN-10] C16 the override is stored under the package's key" \
        || bad "[WIN-10] C16 the stored key: $(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>&1)"

    touch "$WORK/density-step-restore"
    wait_until 20 stream_dpi_is 1 "$base" \
        && ok "[WIN-10] C16 Default cleared the override: the window is back at $base" \
        || bad "[WIN-10] C16 after Default the window's dpi is $(stream_dpi 1) (wanted $base)"
    if defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" >/dev/null 2>&1; then
        bad "[WIN-10] C16 Default left the stored override behind"
    else
        ok "[WIN-10] C16 Default removed the stored override"
    fi

    # The burst (the 10-27 report): ten ⌘+ presses as fast as the control route
    # can post them, from 100 % to the 150 % clamp and past it. The Mac sends one
    # request per new value and nothing at the clamp — every repeated request
    # re-attached the phone's encoder and cost frames — so the phone sees two
    # distinct resizes, never the same one twice (docs/NFR.md `density_burst_*`).
    # `key` is a real key event through the application's own dispatch: the menu
    # equivalent first, then the window's responder chain, the person's path.
    next_shared
    open_shared --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" || return 1
    wait_until 20 events_have '"ev":"video","stream":1,' \
        || { bad "C16 no video for the burst window"; stop_app; stop_fakephone; return 1; }
    sleep 1
    local press top
    for press in 1 2 3 4 5 6 7 8 9 10; do
        control key "cmd+=" || bad "C16 burst press $press: $CONTROL_REPLY"
    done
    sleep 2
    top=$(python3 -c "print(int(160 * $pw / 900 * 1.5 + 0.5))")
    wait_until 20 density_stored_is com.android.settings 1.5 \
        && ok "[WIN-10] C16 ten ⌘+ presses reach the 150% clamp and stop there" \
        || bad "[WIN-10] C16 the burst left the override: $(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>&1), dpi now $(stream_dpi 1)"
    if python3 - "$WORK/events.jsonl" "$high" "$top" <<'PY'
import json, sys

high, top = int(sys.argv[2]), int(sys.argv[3])
sent = []
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if msg.get("t") == "window.resize" and msg.get("stream") == 1:
        sent.append((msg.get("w"), msg.get("h"), msg.get("dpi")))
if len(sent) != 2:
    print("%d resizes, wanted 2: %r" % (len(sent), sent)); sys.exit(1)
if [dpi for _, _, dpi in sent] != [high, top]:
    print("resizes %r, wanted dpi %d then %d" % (sent, high, top)); sys.exit(1)
PY
    then
        ok "[MENU-4] the burst sent one resize per new density and nothing at the clamp"
    else
        bad "[MENU-4] the burst sent a request the Mac already had"
    fi

    # The profile reset (--debug-control reset prefs) forgets overrides too.
    printf '%s\n' "wait 0.6" "density com.android.settings 150" "wait 5" > "$WORK/density-reset.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/density-reset.txt" || return 1
    wait_until 20 density_stored_is com.android.settings 1.5 \
        && ok "[WIN-10] C16 150% is stored for the app" \
        || bad "[WIN-10] C16 150% was not stored: $(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>&1)"
    control reset prefs && ok "C16 the profile reset ran" \
        || bad "C16 the profile reset answered '$CONTROL_REPLY'"
    if defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" >/dev/null 2>&1; then
        bad "C16 the profile reset left the override behind"
    else
        ok "C16 the profile reset forgot the override"
    fi
    stop_app
    stop_fakephone
}

# check_trackpad — a two-finger scroll is a one-finger touch drag, a wheel is
# still SCROLL, and raw trackpad fingers (modelled by the scripted driver) make
# the pinch and rotate pointers. Momentum events must reach the phone as nothing.
check_trackpad() {
    begin_shared || return 1
    # The closing right click is the "delivered" signal; make it a Back rather
    # than the default long press, whose touch would be a fifth gesture.
    control secondary-click back || bad "C15 secondary-click back: $CONTROL_REPLY"
    # The script starts at the first video config. The main thread is busy with
    # the opening frames for a few hundred ms after that, which would stretch one
    # step of the first gesture past the cadence C15 measures. Settle first: the
    # first frame is shown within milliseconds, and the rest is margin.
    printf '%s\n' "wait 1.5" "trackscroll 200" "scroll 3" "fingerscroll -200" "fingerpinch 0.5 0.5 1.8" \
        "fingerrotate 0.5 0.5 90" "rightclick 0.5 0.5" > "$WORK/trackpad.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/trackpad.txt" || return 1
    wait_until 40 events_have '"action":"back"' \
        || { bad "C15 scripted trackpad gestures did not reach the phone"; say "app log: $(tail -3 "$WORK/app.log")"; }
    local verdicts
    verdicts="$(python3 - "$WORK/events.jsonl" "$RUN_SCALE" <<'PY' || true
import json, math, sys

touches, scrolls = [], []
video = (1000.0, 1000.0)
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "video" and event.get("config") and event.get("stream") == 1:
        video = (float(event["w"]), float(event["h"]))
    if event.get("ev") != "input" or event.get("stream") != 1:
        continue
    if event.get("kind") == "touch":
        touches.append({"action": int(event["action"]), "pointer": int(event["pointer"]),
                        "nx": float(event["nx"]), "ny": float(event["ny"]), "ts": float(event["ts"])})
    elif event.get("kind") == "scroll":
        scrolls.append(event)

DOWN, UP, MOVE, CANCEL = 0, 1, 2, 3


def verdict(good, label, detail=""):
    print(("ok: " if good else "bad: ") + label + ((": " + detail) if detail else ""))


def near(a, b, tolerance):
    return abs(a - b) <= tolerance


gestures, current = [], None
for event in touches:
    if event["action"] == DOWN and event["pointer"] == 0:
        current = []
        gestures.append(current)
    if current is not None:
        current.append(event)

verdict(len(gestures) == 4, "C15 four touch gestures (2 drags, pinch, rotate)", "got %d" % len(gestures))
verdict(len(scrolls) == 1 and scrolls[0]["v"] > 0, "C15 the wheel is one SCROLL frame, the trackpad scrolls none",
        "scroll frames=%s" % [round(s["v"], 2) for s in scrolls])
if len(gestures) != 4:
    sys.exit(0)

# Video height in points is its pixels divided by the backing scale of the run;
# 200 pt of scroll moves the finger by 200 / that, normalized.
height_pt = video[1] / float(sys.argv[2])
expected = 200.0 / height_pt


def check_drag(events, sign, label):
    actions = [e["action"] for e in events]
    moves = [e for e in events if e["action"] == MOVE]
    verdict(events[0]["action"] == DOWN and actions[-1] == UP and CANCEL not in actions,
            "C15 %s: DOWN, MOVEs, UP (no cancel)" % label, "actions=%s" % actions[:3] + "..." + str(actions[-2:]))
    verdict(all(e["pointer"] == 0 for e in events), "C15 %s: one finger only" % label)
    verdict(near(events[0]["nx"], 0.5, 0.03) and near(events[0]["ny"], 0.5, 0.03),
            "C15 %s: DOWN at the cursor" % label, "nx=%.3f ny=%.3f" % (events[0]["nx"], events[0]["ny"]))
    verdict(len(moves) >= 10, "C15 %s: a MOVE per scroll event" % label, "moves=%d" % len(moves))
    ys = [e["ny"] for e in moves]
    mono = all(b * sign >= a * sign - 1e-6 for a, b in zip(ys, ys[1:]))
    verdict(mono and near(events[-1]["ny"], 0.5 + sign * expected, 0.02),
            "C15 %s: the finger travels %s by 200 pt, 1:1" % (label, "down" if sign > 0 else "up"),
            "end ny=%.3f expected %.3f" % (events[-1]["ny"], 0.5 + sign * expected))
    # The phone stamps events on arrival: the cadence and the lift are what its
    # velocity tracker sees.
    gaps = [b["ts"] - a["ts"] for a, b in zip(moves, moves[1:])]
    lift = events[-1]["ts"] - moves[-1]["ts"]
    verdict(gaps and max(gaps) < 0.1 and lift < 0.05,
            "C15 %s: MOVEs a display refresh apart, UP right after the last (fling-compatible)" % label,
            "max gap %.0f ms, lift %.0f ms" % (max(gaps) * 1000 if gaps else -1, lift * 1000))


check_drag(gestures[0], +1, "trackscroll")
check_drag(gestures[1], -1, "fingerscroll")


def span_and_angle(a, b):
    dx, dy = (a["nx"] - b["nx"]) * video[0], (a["ny"] - b["ny"]) * video[1]
    return math.hypot(dx, dy), math.degrees(math.atan2(dy, dx))


def pairs(events):
    out, pending = [], None
    for e in events:
        if e["action"] != MOVE:
            continue
        if e["pointer"] == 0:
            pending = e
        elif pending is not None:
            out.append((pending, e))
            pending = None
    return out


def check_pair(events, label):
    actions = [e["action"] for e in events]
    pointers = [e["pointer"] for e in events]
    ordered = actions[:2] == [DOWN, DOWN] and pointers[:2] == [0, 1] and actions[-2:] == [UP, UP] and pointers[-2:] == [1, 0]
    verdict(ordered, "C15 %s: DOWN(0) DOWN(1) ... UP(1) UP(0)" % label, "actions=%s pointers=%s" % (actions[:3], pointers[-2:]))
    return ordered


down_span, down_angle = None, None
if check_pair(gestures[2], "fingerpinch"):
    g = gestures[2]
    down_span, _ = span_and_angle(g[0], g[1])
    moves = pairs(g)
    last_span, _ = span_and_angle(*moves[-1])
    verdict(len(moves) >= 4 and near(last_span / down_span, 1.8, 0.12), "C15 fingerpinch: spread x1.8 from the landing",
            "ratio %.2f over %d pairs" % (last_span / down_span, len(moves)))
    mid = ((moves[-1][0]["nx"] + moves[-1][1]["nx"]) / 2, (moves[-1][0]["ny"] + moves[-1][1]["ny"]) / 2)
    verdict(near(mid[0], 0.5, 0.01) and near(mid[1], 0.5, 0.01), "C15 fingerpinch: anchored at the cursor",
            "mid=%.3f,%.3f" % mid)
    verdict(down_span > 60 and down_span < 400, "C15 fingerpinch: the landing span is 32 mm x 4 pt/mm = 128 pt", "%.0f px" % down_span)

if check_pair(gestures[3], "fingerrotate"):
    g = gestures[3]
    start_span, start_angle = span_and_angle(g[0], g[1])
    moves = pairs(g)
    end_span, end_angle = span_and_angle(*moves[-1])
    turned = (end_angle - start_angle + 180) % 360 - 180
    verdict(near(end_span, start_span, 0.06 * start_span), "C15 fingerrotate: the pair keeps its span",
            "%.0f -> %.0f px" % (start_span, end_span))
    verdict(near(turned, -90, 8), "C15 fingerrotate: turns 90 deg counter-clockwise", "turned=%.1f" % turned)
PY
)"
    if [ -z "$verdicts" ]; then
        bad "C15 the trackpad checker produced no verdicts"
    else
        while IFS= read -r line; do
            case "$line" in
                "ok: "*)  ok "${line#ok: }" ;;
                "bad: "*) bad "${line#bad: }" ;;
            esac
        done <<< "$verdicts"
    fi
    control secondary-click longPress >/dev/null 2>&1 || true
    stop_app
    stop_fakephone
}

# --- C8: pause/resume -----------------------------------------------------

# pause_verdict — "scripted=N others=N unanswered=N stray=N" over stream 1's
# window.pause/window.resume pairs so far.
pause_verdict() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys

marks = []
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("stream") == 1 and msg.get("t") in ("window.pause", "window.resume"):
        marks.append((msg["t"], event["ts"]))

pairs, open_pause, stray = [], None, 0
for kind, ts in marks:
    if kind == "window.pause":
        if open_pause is not None:
            stray += 1
        open_pause = ts
    elif open_pause is not None:
        pairs.append(ts - open_pause)
        open_pause = None
    else:
        stray += 1
scripted = [gap for gap in pairs if 3.5 <= gap <= 6.5]
others = [gap for gap in pairs if not 3.5 <= gap <= 6.5]
print("scripted=%d others=%d unanswered=%d stray=%d" % (len(scripted), len(others), 1 if open_pause is not None else 0, stray))
PY
}

check_pause() {
    begin_shared || return 1
    local opened verdict
    open_shared --open com.android.settings --minimize-stream 1:6 --deminimize-stream 1:11 || return 1
    opened="$(date +%s)"
    # Another window passing over the test window makes macOS report it occluded,
    # which is a pause/resume pair of its own. The scripted minimize holds the
    # stream paused for the 5 s between the two timers; count that pair, require
    # every pause to be answered by a resume, and report any short pair that is
    # not ours instead of letting it decide the verdict. The window is watched
    # for the same 16 s a launch with --quit-after 16 gave it.
    while [ $(($(date +%s) - opened)) -lt 16 ]; do sleep 0.5; done
    verdict="$(pause_verdict)"
    say "C8 pause/resume pairs: $verdict"
    case "$verdict" in
        *"scripted=1 "*) ok "C8 exactly one scripted window.pause/window.resume pair (5 s apart)" ;;
        *) bad "C8 scripted pair: $verdict" ;;
    esac
    case "$verdict" in
        *"unanswered=0 stray=0"*) ok "C8 every window.pause is answered by a window.resume" ;;
        *) bad "C8 unbalanced pause/resume: $verdict" ;;
    esac
    stop_app
}

# --- C11: navigation shortcuts --------------------------------------------

# check_nav — ⌘[ and Esc in an app window are `nav back`; ⇧⌘H and ⌘↑ in the
# phone window are `nav home` / `nav recents` (fakephone logs them as rx "nav").
# Two launches: with both windows open they overlap, and a click aimed at one
# can land on the other in front.
check_nav() {
    begin_shared || return 1

    nav_count() {
        python3 - "$WORK/events.jsonl" "$1" "$2" <<'PY'
import json, sys
stream, action = int(sys.argv[2]), sys.argv[3]
count = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("t") == "nav" \
            and msg.get("stream") == stream and msg.get("action") == action:
        count += 1
print(count)
PY
    }

    # nav_at_least <count> <action> — stream 1 has received that many nav actions.
    nav_at_least() { [ "$(nav_count 1 "$2")" -ge "$1" ]; }

    # Phase A: an app window -> ⌘[ and Esc are `nav back` on stream 1.
    printf '%s\n' "key cmd+[" "key esc" > "$WORK/input-back.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/input-back.txt" || return 1
    wait_until 30 nav_at_least 1 back \
        && ok "C11 ⌘[ in an app window -> nav back" || bad "C11 no nav back after ⌘["
    wait_until 30 nav_at_least 2 back \
        && ok "C11 Esc in an app window -> nav back" || bad "C11 no second nav back after Esc"

    # Phase B: a phone-mode window -> ⇧⌘H home, ⌘↑ recents (both stream 1).
    next_shared
    printf '%s\n' "key cmd+shift+h" "key cmd+up" > "$WORK/input-phone.txt"
    open_shared --open-phone --debug-input-script "$WORK/input-phone.txt" || return 1
    wait_until 30 nav_at_least 1 home \
        && ok "C11 ⇧⌘H in the phone window -> nav home" || bad "C11 no nav home"
    wait_until 30 nav_at_least 1 recents \
        && ok "C11 ⌘↑ in the phone window -> nav recents" || bad "C11 no nav recents"
    stop_app
    stop_fakephone
}
