# shellcheck shell=bash
# e2e/mirror.sh — Phone Mirror (mirror), with the chrome and panel helpers
# it reads.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- MIRROR: the phone window mirrors display 0 and turns with it -----------

# mirror_aspect — "WxH ok|off": stream 1's first VIDEO_CONFIG and whether it
# has the fake screen's 1080x2340 aspect (within the 16 px alignment).
mirror_aspect() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "video" and e.get("stream") == 1 and e.get("config"):
        w, h = e["w"], e["h"]
        print("%dx%d %s" % (w, h, "ok" if abs(h / w - 2340 / 1080) < 0.05 else "off"))
        break
PY
}

# The latest VIDEO_CONFIG's picture size for the mirror (WxH), or nothing.
last_video_shape() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys
w = h = None
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "video" and e.get("stream") == 1 and e.get("config"):
        w, h = e["w"], e["h"]
if w and h:
    print("%dx%d" % (w, h))
PY
}

# frame_video_ratio W H BAR — the video area (window minus BAR pt above it)
# as width/height. ISS-63: the mirror's area must match the picture's shape.
frame_video_ratio() {
    python3 -c 'import sys; w, h, bar = map(float, sys.argv[1:]); print("%.6f" % (w / max(h - bar, 1)))' \
        "$1" "$2" "$3"
}

# The window's video area as width/height: the video view's own rect from the
# chrome state's geometry (` video:x,y,WxH`), whatever chrome the style adds.
window_video_ratio() {
    local size
    size="$(chrome_state | sed -n 's/.* video:[0-9-]*,[0-9-]*,\([0-9]*x[0-9]*\) .*/\1/p' | head -1)"
    [ -n "$size" ] || return 1
    frame_video_ratio "${size%x*}" "${size#*x}" 0
}

# aspect_ok RATIO W H — true when RATIO is W/H within 1%.
aspect_ok() {
    python3 -c 'import sys
r, w, h = map(float, sys.argv[1:])
want = w / h
sys.exit(0 if abs(r - want) <= 0.01 * want else 1)' "$1" "$2" "$3"
}

# check_mirror — the phone window shows display 0 at the screen's aspect; when
# the phone turns to landscape the stream and the window turn with it.
# mirror_control CMD... — one command to the mirror check's own control host
# (launched with --debug-control "$WORK/control"); its one-line answer lands in
# CONTROL_REPLY, "ok" on success.
mirror_control() {
    local dir="$WORK/control" name
    CONTROL_SEQ=$((CONTROL_SEQ + 1))
    name="m$CONTROL_SEQ"
    printf '%s\n' "$*" > "$dir/$name.tmp" && mv "$dir/$name.tmp" "$dir/$name.cmd"
    if ! wait_until 10 [ -s "$dir/$name.done" ]; then
        CONTROL_REPLY="no answer in 10 s"
        return 1
    fi
    CONTROL_REPLY="$(cat "$dir/$name.done")"
    rm -f "$dir/$name.done"
    [ "$CONTROL_REPLY" = "ok" ]
}

check_mirror() {
    # The opening cover (docs/UX.md): from the open until the first frame the
    # window is frozen behind the phone's name and a spinner; after 20 s it
    # says it could not open. The fake holds the first frame so a quiet run
    # can see both ends.
    clean
    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
    rm -f "$WORK/chrome.txt"
    # ISS-63: a remembered frame from another phone, style or screen (432×870
    # for this 1080×2340 phone) must not open the mirror wider than its picture.
    defaults write "$DEFAULTS_SUITE" streamFrames -dict phone -string '{{120, 30}, {432, 870}}'
    FAKE_ARGS="--first-frame-delay 25" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --quit-after 40
    if wait_until 10 chrome_has "loading=1"; then
        ok "[MIRROR-2] opening cover: loading=1 right after the window opened"
    else
        bad "[MIRROR-2] opening cover: no loading cover (state: $(chrome_state))"
    fi
    local opening_id opening_ratio opening_w opening_h
    if opening_id="$(await_window '$5 > $4 * 1.5')"; then
        read -r opening_w opening_h <<<"$(windows | awk -v i="$opening_id" '$1 == i {print $4, $5}')"
        # Compact: the window less its band, AppKit's title-bar height (the state's geometry).
        opening_ratio="$(frame_video_ratio "$opening_w" "$opening_h" "$(titlebar_height)")"
        if aspect_ok "$opening_ratio" 1080 2340; then
            ok "[MIRROR-24] a wrong-shaped saved frame opens in the phone's shape (${opening_w}x${opening_h}, video area ${opening_ratio})"
        else
            bad "[MIRROR-24] the mirror opened wrong-shaped from the saved frame (${opening_w}x${opening_h}, video area ${opening_ratio})"
        fi
    else
        bad "[MIRROR-24] no phone window to measure after the saved-frame open"
    fi
    if wait_until 25 chrome_has "loading=failed"; then
        ok "[MIRROR-2] opening cover: after 20 s without a frame it says it could not open"
    else
        bad "[MIRROR-2] opening cover: no failure after 20 s (state: $(chrome_state))"
    fi
    stop_app
    stop_fakephone

    clean
    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
    rm -f "$WORK/chrome.txt"
    # ISS-63 again, now with a picture: the first VIDEO_CONFIG's shape must
    # agree with the window's video area, even though the saved frame was not
    # the phone's shape.
    defaults write "$DEFAULTS_SUITE" streamFrames -dict phone -string '{{120, 30}, {432, 870}}'
    # The first frame 3 s in: long enough for the cover to be seen, short
    # enough for the aspect and rotation steps below.
    # --frame-events: one `frames` event a second per stream, so the panel-off
    # step can show the mirror kept rendering. --panel-ends-after: the person's
    # power button on the phone ends "Turn Off Phone Screen" a few seconds later.
    FAKE_ARGS="--first-frame-delay 3 --rotate-after 6 --screen-off-after 14 --frame-events --panel-ends-after 12" \
        start_fake || return 1
    # The pointer comes to the top edge to bring the header in (glass nav buttons).
    printf '%s\n' "wait 1" "hoverat 0 200" "wait 0.03" "hoverat 0 150" "wait 0.03" "hoverat 0 120" \
        "wait 0.03" "hoverat 0 90" "wait 0.03" "hoverat 0 70" "wait 0.03" "hoverat 0 58" > "$WORK/mirror.txt"
    mkdir -p "$WORK/control"
    # The shot this phase records is dark (docs/UX.md): the app's own
    # --appearance flag, so the person's system setting is never touched.
    dark_args=()
    [ "$VISIBLE" = 1 ] && dark_args=(--appearance dark)
    # The run's own waits (rotation, stale frame, wake, panel) exceed a minute on
    # a loaded Mac; the app must outlive them or every later control command
    # lands with no app to read it.
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/mirror.txt" \
        --debug-control "$WORK/control" --quit-after 120 ${dark_args[@]+"${dark_args[@]}"}
    if wait_until 5 chrome_has "loading=1"; then
        ok "[MIRROR-2] opening cover: the window is covered before its first frame"
    else
        bad "[MIRROR-2] opening cover: the window showed no cover before the first frame (state: $(chrome_state))"
    fi
    if wait_until 15 chrome_has "loading=0"; then
        ok "[MIRROR-2] opening cover: the first frame took the cover away"
    else
        bad "[MIRROR-2] opening cover: the cover stayed after the first frame (state: $(chrome_state))"
    fi
    local picture_shape picture_ratio
    if picture_shape="$(last_video_shape)" && [ -n "$picture_shape" ] \
        && picture_ratio="$(window_video_ratio)" \
        && aspect_ok "$picture_ratio" "${picture_shape%x*}" "${picture_shape#*x}"; then
        ok "[MIRROR-24] the first picture's shape matches the window's video area (${picture_shape}, area ${picture_ratio})"
    else
        bad "[MIRROR-24] the window's video area does not match the picture ($(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+'), picture ${picture_shape:-none})"
    fi
    # repro wake-on-open: opening the window sends one phone.wake.
    if wait_until 15 events_have '"t":"phone.wake"'; then
        ok "[MIRROR-3] repro wake-on-open: opening the phone window sent phone.wake"
    else
        bad "[MIRROR-3] repro wake-on-open: the phone got no phone.wake on open"
    fi
    local portrait landscape
    if portrait="$(await_window '$5 > $4 * 1.5')"; then
        ok "[MIRROR-4] phone window is portrait ($(windows | awk -v i="$portrait" '$1 == i {print $4 "x" $5}'))"
    else
        bad "[MIRROR-4] no portrait phone window"; stop_app; stop_fakephone; return 1
    fi
    # No full screen for the phone window (the mirror in native full screen
    # looks bad): it opts out in its collection behavior, so the green button
    # only zooms and AppKit disables the system's View item for it.
    if wait_until 3 chrome_has "can_fullscreen=0"; then
        ok "[MIRROR-4] the phone window offers no full screen ($(chrome_state))"
    else
        bad "[MIRROR-4] the phone window still offers full screen ($(chrome_state))"
    fi
    if chrome_has "collection_none=1"; then
        ok "[MIRROR-4] the phone window's collection behavior is fullScreenNone"
    else
        bad "[MIRROR-4] the phone window's collection behavior allows full screen ($(chrome_state))"
    fi
    wait_until 15 events_have '"ev":"video"' || true
    case "$(mirror_aspect)" in
        *" ok") ok "[MIRROR-4] stream has the phone screen's aspect ($(mirror_aspect))" ;;
        *) bad "[MIRROR-4] stream aspect is not the phone's ($(mirror_aspect))" ;;
    esac
    wait_until 3 chrome_is "header=shown" && sleep 0.4
    if landscape="$(await_window "\$1 == $portrait && \$4 > \$5 * 1.5")"; then
        ok "[MIRROR-5] window turned with the phone ($(windows | awk -v i="$landscape" '$1 == i {print $4 "x" $5}'))"
    else
        bad "[MIRROR-5] window did not turn to landscape"
    fi
    wait_until 10 landscape_config \
        && ok "[MIRROR-5] landscape VIDEO_CONFIG sent" || bad "[MIRROR-5] no landscape VIDEO_CONFIG"
    # One mirror per phone (the person's report, 2026-10-22): asking for the
    # phone's mirror again raises the open one. Before the fix every ask opened
    # another window on another stream. Phone ▸ Phone Mirror, the panel's row and
    # the Deck's button all end in ConnectionController.openPhoneWindow, so the
    # check asks that function three more times (`phone-mirror`). ⌘P itself is
    # the menu's key equivalent, which SwiftUI runs only for the frontmost app:
    # a quiet launch is not one, so ⌘P prints SKIP here (see the step below).
    local mirrors press before opens streams menu_flag
    before="$(count_events '"t":"window.open"')"
    for press in 1 2 3; do
        mirror_control phone-mirror || bad "MIRROR Phone Mirror ask $press: $CONTROL_REPLY"
        sleep 0.4
    done
    sleep 1
    # The asks opened nothing new (window.open), and the phone's video configs
    # name one stream: one mirror for the phone.
    opens="$(count_events '"t":"window.open"')"
    streams="$(grep '"ev":"video"' "$WORK/events.jsonl" 2>/dev/null | grep -o 'stream":[0-9]*' | sort -u | wc -l | tr -d ' ')"
    if [ "$opens" = "1" ] && [ "$streams" = "1" ]; then
        ok "[MIRROR-1] Phone Mirror asked three more times: one window.open, one stream"
    else
        bad "[MIRROR-1] Phone Mirror asked three more times: $opens window.open ($before before the asks), $streams streams (want 1 and 1)"
    fi
    # A mirror is portrait or landscape; the Deck is 760x560 (1.36), so the
    # two phone aspects pick the mirrors in either orientation — a window that
    # just opened is portrait until its first frame turns it.
    mirrors="$(windows | awk '($5 > $4 * 1.5) || ($4 > $5 * 1.5)' | wc -l | tr -d ' ')"
    if [ "$mirrors" = "1" ]; then
        ok "[MIRROR-1] Phone Mirror asked three more times: one phone window on screen"
    else
        bad "[MIRROR-1] Phone Mirror asked three more times: $mirrors phone windows on screen"
    fi
    # The menu item must be enabled while the phone is online. Read from a
    # validated menu (menudump validates it as an opened menu does); read-only.
    mirror_control menudump "$WORK/menu-mirror.json" || bad "MIRROR menu dump: $CONTROL_REPLY"
    python3 - "$WORK/menu-mirror.json" <<'PY' && ok "[MIRROR-1] Phone ▸ Phone Mirror (⌘P) is enabled while the phone is online" \
        || bad "[MIRROR-1] Phone ▸ Phone Mirror (⌘P) is disabled while the phone is online"
import json, sys
root = json.load(open(sys.argv[1]))
phone = next(i for i in root["items"] if i["title"] == "Phone")
item = next(i for i in phone["submenu"] if i["title"] == "Phone Mirror")
raise SystemExit(0 if item["enabled"] else 1)
PY
    # ⌘P: the key needs the frontmost app. A quiet run must not activate the app
    # (focus_changes stays 0), so the key press is the VM run's step.
    skip "MIRROR ⌘P press" "a quiet launch is not the frontmost app; the key needs a visible run"

    # repro stale-frame: the panel times out, the fake stops frames, and the
    # window shows "screen off" within the limit docs/NFR.md sets — never the
    # last frame as if live.
    local stale_ms stale_s
    stale_ms="$(nfr_limit stale_picture_ms)"
    stale_s="$(( (stale_ms + 999) / 1000 ))"
    wait_until 20 events_have '"ev":"screen","state":"off"' \
        || bad "MIRROR the fake never reported the screen off"
    if wait_until "$stale_s" chrome_has "screen=off overlay=1"; then
        ok "[MIRROR-6] repro stale-frame: screen off put the cover up within ${stale_ms} ms ($(chrome_state))"
    else
        bad "[MIRROR-6] repro stale-frame: the window kept the last frame as live ($(chrome_state))"
    fi
    if [ "$(phone_screen_log)" -ge 1 ]; then
        ok "[MIRROR-21] the app logged phone window: screen=off overlay=1"
    else
        say "MIRROR the unified log has no screen-off line on this Mac (empty log store); the chrome state is the evidence"
    fi
    local frames_before_wake
    frames_before_wake="$(last_frame_event)"
    # The Wake Screen route (the button is unit-tested; a scripted click needs
    # real input): one more phone.wake, the fake sends screen on, frames resume.
    # A resumed encoder with the same picture needs no new VIDEO_CONFIG (a sync
    # frame carries no new parameter sets), so the frames themselves are the
    # evidence, not a second identical config.
    printf 'wake-phone\n' > "$WORK/control/wake.cmd"
    if wait_until 10 wake_done_ok; then
        ok "[MIRROR-7] Wake Screen ran"
    else
        bad "[MIRROR-7] Wake Screen did not run: $(cat "$WORK/control/wake.done" 2>/dev/null)"
    fi
    if [ "$(grep -c '"t":"phone.wake"' "$WORK/events.jsonl")" -ge 2 ]; then
        ok "[MIRROR-7] Wake Screen sent phone.wake ($(grep -c '"t":"phone.wake"' "$WORK/events.jsonl") total)"
    else
        bad "[MIRROR-7] Wake Screen sent no phone.wake"
    fi
    wait_until 10 events_have '"ev":"screen","state":"on"' \
        && ok "[MIRROR-7] the fake came back on" || bad "[MIRROR-7] the fake never reported screen on"
    if wait_until 10 chrome_has "screen=on overlay=0"; then
        ok "[MIRROR-7] the cover cleared after the wake ($(chrome_state))"
    else
        bad "[MIRROR-7] the cover stayed up after the wake ($(chrome_state))"
    fi
    if wait_until 10 more_frame_events "$frames_before_wake"; then
        ok "[MIRROR-7] frames resumed after the wake (frame events to $(last_frame_event))"
    else
        bad "[MIRROR-7] frames did not resume after the wake (frame events $(last_frame_event))"
    fi
    # "Turn Off Phone Screen" (docs/design/phone-mirror.md): Phone ▸ the item's
    # own action, the phone hears phone.panel off, the mirror keeps sending
    # frames and the bar says so; the phone's power press ends it and the Mac
    # follows the echoed state.
    if wait_until 3 chrome_has "panel_off=0"; then
        ok "[MIRROR-9] Turn Off Phone Screen is off by default (panel_off=0)"
    else
        bad "[MIRROR-9] the phone window does not report panel_off ($(chrome_state))"
    fi
    local frames_before
    frames_before="$(last_frame_event)"
    printf 'panel-menu\n' > "$WORK/control/panel-menu.cmd"
    if wait_until 5 panel_menu_done; then
        ok "[MIRROR-9] the Turn Off Phone Screen menu item ran"
    else
        bad "[MIRROR-9] the menu item did not run: $(cat "$WORK/control/panel-menu.done" 2>/dev/null)"
    fi
    # The fake's own event for the request (its rx JSON sorts keys, so the
    # request line itself is not a stable match).
    if wait_until 10 events_have '"ev":"panel","state":"off"'; then
        ok "[MIRROR-9] the menu item sent phone.panel off and the phone applied it"
    else
        bad "[MIRROR-9] the phone got no phone.panel off"
    fi
    if wait_until 5 chrome_has "panel_off=1"; then
        ok "[MIRROR-10] the bar and the chrome state follow the phone's panel=off"
    else
        bad "[MIRROR-10] the indicator did not follow state.panel ($(chrome_state))"
    fi
    if wait_until 8 more_frame_events "$frames_before"; then
        ok "[MIRROR-9] the mirror keeps sending frames while the panel is off (frame events to $(last_frame_event))"
    else
        bad "[MIRROR-9] the mirror stopped sending frames with the panel off (frame events $(last_frame_event))"
    fi
    if wait_until 15 events_have '"ev":"panel","state":"on"'; then
        ok "[MIRROR-12] the phone ended the panel-off (the person's power button)"
    else
        bad "[MIRROR-12] the phone never ended the panel-off"
    fi
    if wait_until 5 chrome_has "panel_off=0"; then
        ok "[MIRROR-12] the indicator went away when the phone ended it"
    else
        bad "[MIRROR-12] the indicator stayed after the phone ended it ($(chrome_state))"
    fi

    # The bar's Back / Home / Recents buttons take a real click: the debug
    # route hit-tests each button's window location and posts the mouse events
    # to the control it finds, so the button's own mouseDown/mouseUp run. v103
    # moved the buttons into glass capsules and their hit test stopped matching
    # the point; the old route called the action and never saw it.
    for button in back home recents; do
        before="$(nav_rx_count "$button")"
        printf 'nav-click %s\n' "$button" > "$WORK/control/nav-$button.cmd"
        if wait_until 5 nav_click_done "$button"; then
            if wait_until 10 nav_clicked "$button" "$before"; then
                ok "[MIRROR-13] a click on the $button bar button -> nav $button"
            else
                bad "[MIRROR-13] the $button bar button sent no nav $button"
            fi
        else
            bad "MIRROR the $button bar button click did not run: $(cat "$WORK/control/nav-$button.done" 2>/dev/null)"
        fi
    done

    # The bar's keyboard route (MIRROR-13, misses.md M1): Tab is the phone's (a
    # Mac with Full Keyboard Access on spends it on the window's focus order, so
    # only the bar's own state is asserted here), ⌃Tab is the Mac's and takes the
    # focus into the bar, Return presses the focused button, ←/→ and Tab move,
    # Esc gives the keyboard back without sending Back.
    local tab_key_before tab_key_after back_before back_after
    tab_key_before="$(grep -c '"kind":"key"[^}]*"keycode":61' "$WORK/events.jsonl" 2>/dev/null || echo 0)"
    mirror_control key tab || bad "MIRROR-13 keyboard: key tab: $CONTROL_REPLY"
    if chrome_has "bar_focus=none"; then
        ok "[MIRROR-13] Tab did not move the bar's focus"
    else
        bad "[MIRROR-13] Tab moved the bar's focus ($(chrome_state))"
    fi
    mirror_control key ctrl+tab || bad "MIRROR-13 keyboard: key ctrl+tab: $CONTROL_REPLY"
    if wait_until 5 chrome_has "bar_focus=0"; then
        ok "[MIRROR-13] ⌃Tab put the keyboard on the bar's first button (Back)"
    else
        bad "[MIRROR-13] ⌃Tab did not focus the bar ($(chrome_state))"
    fi
    if [ "$VISIBLE" = 1 ]; then
        sleep 1
        # The mirror window is the one whose frame the chrome state reports (the
        # phone turned to landscape earlier, so size alone does not find it).
        local bar_frame bar_w bar_h bar_id
        bar_frame="$(sed -n 's/.* frame=\([0-9]*\)x\([0-9]*\).*/\1 \2/p' "$WORK/chrome.txt")"
        read -r bar_w bar_h <<<"$bar_frame"
        mirror_control bar-appearance "$WORK/bar-appearance.txt" \
            && say "shot appearance: $(cat "$WORK/bar-appearance.txt")"
        if bar_id="$(await_window "\$4 == $bar_w && \$5 == $bar_h")" \
            && screencapture -x -l"$bar_id" "$SHOTS/bar-focus.png"; then
            say "shot: $SHOTS/bar-focus.png"
        else
            bad "MIRROR-13 keyboard: no shot of the focus ring"
        fi
    fi
    # Return presses Back: the same nav the click and the menu send.
    back_before="$(nav_rx_count back)"
    mirror_control key return || bad "MIRROR-13 keyboard: key return: $CONTROL_REPLY"
    if wait_until 10 nav_clicked back "$back_before"; then
        ok "[MIRROR-13] Return on the focused Back sent nav back"
    else
        bad "[MIRROR-13] Return on the bar sent no nav back"
    fi
    # Tab while the bar has the focus moves to the next button and stays out of
    # the phone.
    tab_key_after="$(grep -c '"kind":"key"[^}]*"keycode":61' "$WORK/events.jsonl" 2>/dev/null || echo 0)"
    mirror_control key right || bad "MIRROR-13 keyboard: key right: $CONTROL_REPLY"
    if wait_until 5 chrome_has "bar_focus=1"; then
        ok "[MIRROR-13] → moved the keyboard to the next bar button (Home)"
    else
        bad "[MIRROR-13] → did not move the bar's focus ($(chrome_state))"
    fi
    # Esc gives the keyboard back to the picture; a focused Esc must not become
    # the phone's Back, which is what Esc means on the picture.
    back_before="$(nav_rx_count back)"
    mirror_control key esc || bad "MIRROR-13 keyboard: key esc: $CONTROL_REPLY"
    if wait_until 5 chrome_has "bar_focus=none"; then
        ok "[MIRROR-13] Esc returned the keyboard to the picture"
    else
        bad "[MIRROR-13] Esc left the bar's focus on ($(chrome_state))"
    fi
    sleep 0.5
    back_after="$(nav_rx_count back)"
    if [ "$back_after" = "$back_before" ]; then
        ok "[MIRROR-13] the Esc that left the bar sent no Back to the phone"
    else
        bad "[MIRROR-13] the Esc that left the bar also sent Back"
    fi
    if [ "$(grep -c '"kind":"key"[^}]*"keycode":61' "$WORK/events.jsonl" 2>/dev/null || echo 0)" = "$tab_key_after" ]; then
        ok "[MIRROR-13] the bar's keys never reached the phone while it had the keyboard"
    else
        bad "[MIRROR-13] a bar key leaked to the phone"
    fi

    # A person's click on the bar control (the menu route above is a different
    # control): the click goes through the button's own mouse events, and the
    # glyph must follow the phone's `state.panel` within panel_glyph_ms. The
    # fake answers at once, so the limit is the Mac's hop from the report to the
    # redraw. A second run reports 1000 ms late (--panel-delay-ms): the glyph
    # must stay put until the report arrives — it follows the phone, never the
    # click.
    local glyph_ms glyph_limit
    glyph_limit="$(nfr_limit panel_glyph_ms)"
    for fake_delay in 0 1000; do
        # A fresh profile per run: "Turn Off Phone Screen" is remembered per
        # phone, so the first run's clicks would otherwise reopen it already off.
        clean
    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
        mkdir -p "$WORK/control"
        printf '%s\n' "wait 1" "hoverat 0 200" "wait 0.03" "hoverat 0 120" \
            "wait 0.03" "hoverat 0 70" "wait 0.03" "hoverat 0 58" > "$WORK/panel-hover.txt"
        FAKE_ARGS="--panel-delay-ms $fake_delay" start_fake || return 1
        launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
            --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/panel-hover.txt" \
            --debug-control "$WORK/control" --quit-after 60
        if ! wait_until 15 chrome_has "loading=0"; then
            bad "MIRROR panel glyph (report +${fake_delay} ms): the window never showed a frame"
            stop_app; stop_fakephone; return 1
        fi
        if ! wait_until 5 chrome_has "panel_off=0"; then
            bad "MIRROR panel glyph (report +${fake_delay} ms): panel_off is not reported"
            stop_app; stop_fakephone; return 1
        fi
        sleep 0.6
        rm -f "$WORK/control/panel-click.done"
        printf 'panel-click\n' > "$WORK/control/panel-click.cmd"
        if ! wait_until 5 panel_click_done; then
            bad "MIRROR panel glyph: the bar control click did not run: $(cat "$WORK/control/panel-click.done" 2>/dev/null)"
            stop_app; stop_fakephone; return 1
        fi
        if [ "$fake_delay" = "0" ]; then
            # Both ways: the same click turns it off, then back on.
            for glyph_want in 1 0; do
                if [ "$glyph_want" = "0" ]; then
                    rm -f "$WORK/control/panel-click.done"
                    printf 'panel-click\n' > "$WORK/control/panel-click.cmd"
                    wait_until 5 panel_click_done \
                        || bad "MIRROR panel glyph: the second bar control click did not run"
                fi
                if ! wait_until 5 chrome_has "panel_off=$glyph_want"; then
                    bad "MIRROR panel glyph: the glyph did not follow state.panel (panel_off=$glyph_want, $(chrome_state))"
                    continue
                fi
                glyph_ms="$(panel_glyph_ms)"
                if python3 -c "import sys; sys.exit(0 if 0 <= $glyph_ms <= $glyph_limit else 1)"; then
                    ok "[MIRROR-10] a bar-control click redrew the glyph in ${glyph_ms} ms (panel_off=$glyph_want, limit ${glyph_limit} ms)"
                else
                    bad "[MIRROR-10] a bar-control click took ${glyph_ms} ms to redraw the glyph (panel_off=$glyph_want, limit ${glyph_limit} ms)"
                fi
            done
        else
            sleep 0.3
            if chrome_has "panel_off=0"; then
                ok "[MIRROR-10] the glyph waits for the phone's report (+${fake_delay} ms), not the click"
            else
                bad "[MIRROR-10] the glyph changed on the click, before the phone reported (report +${fake_delay} ms)"
            fi
            if wait_until 5 chrome_has "panel_off=1"; then
                glyph_ms="$(panel_glyph_ms)"
                if python3 -c "import sys; sys.exit(0 if 900 <= $glyph_ms <= $fake_delay + $glyph_limit else 1)"; then
                    ok "[MIRROR-10] the glyph followed the late report in ${glyph_ms} ms (Mac hop $((glyph_ms - fake_delay)) ms)"
                else
                    bad "[MIRROR-10] the late report took ${glyph_ms} ms to redraw the glyph (limit $((fake_delay + glyph_limit)) ms)"
                fi
            else
                bad "MIRROR the glyph never followed the late state.panel"
            fi
        fi
        stop_app
        stop_fakephone
        wait_until 5 no_fakephone
    done

    # A secure surface (fakephone --secure-after): Android blanks the phone's
    # PIN pad, keyguard bouncer or a FLAG_SECURE app, so the phone reports
    # state.secure and sends black frames. The window shows the same blurred
    # cover with "Android doesn't let Contigua show this screen." and no
    # button, within 2 s of the phone's report, and clears when it reports the
    # surface gone.
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--secure-after 4" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --quit-after 35
    if wait_until 20 events_have '"ev":"secure","state":"on"'; then
        local secure_at elapsed
        secure_at="$(python3 -c 'import time; print(time.time())')"
        # wait_until counts whole seconds, so it brackets the wait; the limit is
        # measured on the clock.
        if wait_until 5 chrome_has "overlay=1 secure=1"; then
            elapsed="$(python3 -c "import time; print('%.2f' % (time.time() - $secure_at))")"
            if python3 -c "import sys; sys.exit(0 if $elapsed <= 2 else 1)"; then
                ok "[MIRROR-8] a secure surface covers the window within 2 s (${elapsed}s)"
            else
                bad "[MIRROR-8] a secure surface took ${elapsed}s to cover the window"
            fi
        else
            bad "MIRROR a secure surface did not cover the window ($(chrome_state))"
        fi
    else
        bad "MIRROR the fake never reported a secure surface"
    fi
    if [ "$(secure_log_count)" -ge 1 ]; then
        ok "[MIRROR-21] the app logged phone window: secure=1 overlay=1"
    else
        say "MIRROR the unified log has no secure line on this Mac (empty log store); the chrome state is the evidence"
    fi
    if wait_until 15 chrome_has "secure=0"; then
        ok "[MIRROR-8] the secure cover cleared when the phone reported the surface gone"
    else
        bad "[MIRROR-8] the secure cover stayed up ($(chrome_state))"
    fi
    stop_app
    stop_fakephone
    # The Mac button tells the truth (fakephone --panel-refuse): a phone that
    # answers `phone.panel` with error unavailable never turned its screen off,
    # so the button stays unchecked and a 2 s pill says so.
    wait_until 5 no_fakephone
    rm -f "$WORK/control/panel-menu.done" "$WORK/control/panel-menu.cmd"
    FAKE_ARGS="--panel-refuse --first-frame-delay 1" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK/control" --quit-after 30
    if wait_until 20 chrome_has "loading=0"; then
        ok "[MIRROR-11] refusal: the refused phone's window opened"
    else
        bad "[MIRROR-11] refusal: the phone window never got its first frame ($(chrome_state))"
    fi
    if wait_until 3 chrome_has "panel_off=0"; then
        ok "[MIRROR-11] refusal: the button starts unchecked"
    else
        bad "[MIRROR-11] refusal: the button did not start unchecked ($(chrome_state))"
    fi
    printf 'panel-menu\n' > "$WORK/control/panel-menu.cmd"
    if wait_until 5 panel_menu_done; then
        ok "[MIRROR-11] refusal: Turn Off Phone Screen ran"
    else
        bad "[MIRROR-11] refusal: the menu item did not run: $(cat "$WORK/control/panel-menu.done" 2>/dev/null)"
    fi
    # The error is answered at once, and the pill lasts 2 s: read it before
    # anything else could take it down.
    if wait_until 3 chrome_has "panel_off=0 panel_pill=1 panel_pill_failed=1"; then
        ok "[MIRROR-11] refusal: a 2 s pill says the phone didn't turn its screen off, button unchecked"
    else
        bad "[MIRROR-11] refusal: no failure pill or the button moved ($(chrome_state))"
    fi
    if wait_until 10 events_have '"t":"phone.panel"'; then
        ok "[MIRROR-11] refusal: the phone heard phone.panel"
    else
        bad "[MIRROR-11] refusal: the phone got no phone.panel"
    fi
    if grep -F '"t":"phone.panel"' "$WORK/events.jsonl" | grep -qF '"ignorePower":false'; then
        ok "[MIRROR-9] the request carries ignorePower (off by default)"
    else
        bad "[MIRROR-9] phone.panel carried no ignorePower field"
    fi
    stop_app
    stop_fakephone

    # PANEL-12/PANEL-19 (misses.md M3): a mirror open does not make Turn Off
    # Screen possible while the phone is away. With the fake stopped the tile is
    # disabled with the offline sentence and a click sends nothing; before the
    # fix the request went into a dead session and the 2 s pill blamed the
    # phone for not turning its screen off.
    wait_until 5 no_fakephone
    clean
    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
    mkdir -p "$WORK/control"
    start_fake || return 1
    dark_args=()
    [ "$VISIBLE" = 1 ] && dark_args=(--appearance dark)
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK/control" --quit-after 90 \
        ${dark_args[@]+"${dark_args[@]}"}
    if ! wait_until 25 chrome_has "loading=0"; then
        bad "PANEL offline tile: the mirror never showed a frame"
        stop_app; stop_fakephone; return 1
    fi
    # The same panel a person reads (the menu bar's content), over the mirror.
    mirror_control panelopen || bad "PANEL offline tile: panelopen: $CONTROL_REPLY"
    rm -f "$WORK/panel-up.json"
    mirror_control paneldump panel "$WORK/panel-up.json" \
        || bad "PANEL offline tile: paneldump (online): $CONTROL_REPLY"
    python3 - "$WORK/panel-up.json" <<'PY' \
        && ok "[PANEL-12] a connected phone with a mirror open leaves Turn Off Screen enabled" \
        || bad "[PANEL-12] Turn Off Screen is disabled while the phone is connected"
import json, sys
root = json.load(open(sys.argv[1]))
tile = next(row for row in root["items"] if row["kind"] == "screen")
if not tile["enabled"]:
    print("online tile:", tile); sys.exit(1)
PY
    stop_fakephone
    # "Reconnecting…" then "Offline" after 15 s without a session (panel.md).
    panel_is_offline() {
        mirror_control paneldump panel "$WORK/panel-offline.json" >/dev/null 2>&1 || return 1
        python3 - "$WORK/panel-offline.json" <<'PY'
import json, sys
try:
    root = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(1)
sys.exit(0 if root.get("status") == "Offline" else 1)
PY
    }
    if wait_until 30 panel_is_offline; then
        ok "[PANEL-12] the panel reads Offline after the phone went away"
    else
        bad "[PANEL-12] the panel never read Offline ($(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status"))' "$WORK/panel-offline.json" 2>/dev/null))"
    fi
    python3 - "$WORK/panel-offline.json" <<'PY' \
        && ok "[PANEL-19] offline: Turn Off Screen is disabled with \"Connect your phone to use these.\"" \
        || bad "[PANEL-19] offline: Turn Off Screen stayed enabled or lost its reason"
import json, sys
root = json.load(open(sys.argv[1]))
tile = next(row for row in root["items"] if row["kind"] == "screen")
if tile["enabled"]:
    print("offline tile:", tile); sys.exit(1)
if root["reason"] != "Connect your phone to use these.":
    print("reason:", root["reason"]); sys.exit(1)
PY
    # [MIRROR-14] The mirror bar's own Turn Off Phone Screen is disabled with
    # the offline reason too, and a click at it sends no phone.panel.
    chrome_has "bar_offline=1" \
        && ok "[WIN-22] the bar is offline after the phone went away" \
        || bad "[WIN-22] the bar does not report the link down: $(chrome_state)"
    chrome_has "bar_enabled=none" \
        && ok "[WIN-22] every phone-side bar control is disabled offline (Turn Off Phone Screen included)" \
        || bad "[WIN-22] a bar control stayed enabled offline: $(chrome_state)"
    local bar_requests bar_panels
    bar_requests="$(sed -n 's/.* panel_requests=\([0-9]*\).*/\1/p' <<< "$(chrome_state)")"
    bar_panels="$(count_events '"t":"phone.panel"' | head -1)"
    mirror_control panel-click || true
    sleep 1
    [ "$(sed -n 's/.* panel_requests=\([0-9]*\).*/\1/p' <<< "$(chrome_state)")" = "$bar_requests" ] \
        && [ "$(count_events '"t":"phone.panel"' | head -1)" = "$bar_panels" ] \
        && ok "[MIRROR-14] a click on the dimmed Turn Off Phone Screen sent no phone.panel" \
        || bad "[MIRROR-14] the disabled bar button still sent a request"

    # A click on the disabled tile sends nothing: the Mac's own count of
    # phone.panel messages stays at zero, and the probe refuses the click.
    if mirror_control panelclick panel panel.screen; then
        bad "PANEL-19 offline: the disabled tile took a click"
    else
        ok "[PANEL-19] offline: a click on the disabled tile is refused ($CONTROL_REPLY)"
    fi
    if wait_until 5 chrome_has "panel_requests=0"; then
        ok "[PANEL-12] offline: the click sent zero phone.panel"
    else
        bad "[PANEL-12] offline: a click sent phone.panel ($(chrome_state))"
    fi
    # The shot the brief asks for: the disabled tile and its reason (visible
    # runs only: a quiet run may not touch the person's appearance).
    if [ "$VISIBLE" = 1 ]; then
        sleep 1
        local panel_id
        if panel_id="$(await_window '$4 == 320')" \
            && screencapture -x -l"$panel_id" "$SHOTS/panel-offline.png"; then
            say "shot: $SHOTS/panel-offline.png"
        else
            bad "PANEL offline tile: no shot of the panel"
        fi
    fi
    stop_app
    stop_fakephone

    # MIRROR-2 (misses.md M2): a phone that cannot capture display 0 answers
    # window.open with error{mirror_unavailable} (fakephone
    # --mirror-unavailable). The window says one sentence at once and offers
    # Close only: no Try Again, no 20 s generic failure, and no second
    # window.open. Before the fix it sat on the cover for 20 s, said "Couldn't
    # open your phone." and Try Again failed the same way.
    wait_until 5 no_fakephone
    clean
    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
    mkdir -p "$WORK/control"
    FAKE_ARGS="--mirror-unavailable" start_fake || return 1
    dark_args=()
    [ "$VISIBLE" = 1 ] && dark_args=(--appearance dark)
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK/control" --quit-after 45 \
        ${dark_args[@]+"${dark_args[@]}"}
    if wait_until 15 chrome_has "loading=failed"; then
        ok "[MIRROR-2] a phone that can't mirror says so as the window opens"
    else
        bad "[MIRROR-2] a phone that can't mirror got no sentence ($(chrome_state))"
    fi
    if wait_until 3 chrome_has "cover_buttons=close"; then
        ok "[MIRROR-2] the sentence offers Close only (no Try Again)"
    else
        bad "[MIRROR-2] the refused cover offers Try Again ($(chrome_state))"
    fi
    if log show --last 2m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "video"' 2>/dev/null \
        | grep -q "opening refused"; then
        ok "[MIRROR-21] the app logged the refusal as a state, nothing about content"
    else
        say "MIRROR the unified log has no refusal line on this Mac; the chrome state is the evidence"
    fi
    # Past the 20 s mark the generic failure must not take the sentence over.
    sleep 21
    if chrome_has "loading=failed cover_phase=failed cover_buttons=close"; then
        ok "[MIRROR-2] the refusal stands 20 s later (no generic failure, no retry loop)"
    else
        bad "[MIRROR-2] the cover changed after 20 s ($(chrome_state))"
    fi
    if [ "$(count_events '"t":"window.open"')" = "1" ]; then
        ok "[MIRROR-2] one window.open: the refused phone was never asked again"
    else
        bad "[MIRROR-2] window.open was sent $(count_events '"t":"window.open"') times"
    fi
    if [ "$VISIBLE" = 1 ]; then
        sleep 1
        if screenshot_portrait "$SHOTS/mirror-unavailable.png"; then
            say "shot: $SHOTS/mirror-unavailable.png"
        else
            bad "MIRROR-2 no shot of the refused cover"
        fi
    fi
    stop_app
    stop_fakephone
}

# secure_log_count — how many secure-cover lines the app wrote in the last 2 minutes.
secure_log_count() { log show --last 2m --info \
    --predicate 'subsystem == "app.contigua.mac" AND category == "video"' 2>/dev/null |
    grep -c 'phone window: secure=1 overlay=1' ; }

# nav_rx_count <action> — stream 1's `nav` messages of that action, as the
# fakephone received them.
nav_rx_count() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
action = sys.argv[2]
count = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("t") == "nav" \
            and msg.get("stream") == 1 and msg.get("action") == action:
        count += 1
print(count)
PY
}

nav_click_done() { [ "$(cat "$WORK/control/nav-$1.done" 2>/dev/null)" = "ok" ]; }
nav_clicked() { [ "$(nav_rx_count "$1")" -gt "$2" ]; }

# chrome_frame_live — a live picture is on screen: the opening cover is gone,
# no window is opening and the newest frame is under a second old. A capture
# taken before this proves the cover, not the style.
chrome_frame_live() {
    local state age
    state="$(chrome_state)"
    case "$state" in *"loading=0"*) ;; *) return 1 ;; esac
    case "$state" in *"cover_phase=0"*) ;; *) return 1 ;; esac
    case "$state" in *"opening=0"*) ;; *) return 1 ;; esac
    case "$state" in *"cover_visible=0"*) ;; *) return 1 ;; esac
    age="$(printf '%s\n' "$state" | sed -n 's/.* frame_age_ms=\([-0-9]*\).*/\1/p')"
    [ -n "$age" ] || return 1
    case "$age" in -*) return 1 ;; esac
    [ "$age" -le 1000 ]
}
# chrome_all <field>... — every field anywhere in the state (the state's first
# field is the style; a later field never starts the line).
# style_key STYLE — the stored value of a style's debug name (WIN-7).
style_key() {
    case "$1" in
        framed) echo mat ;;
        compact) echo bar ;;
        immersive) echo pill ;;
    esac
}

chrome_all() {
    local field
    for field in "$@"; do chrome_has "$field" || return 1; done
}

# phone_screen_log — how many times the app logged the sleeping-panel line in
# the last 2 minutes (states only, never pixels).
phone_screen_log() { log show --last 2m --info \
    --predicate 'subsystem == "app.contigua.mac" AND category == "video"' 2>/dev/null |
    grep -c 'phone window: screen=off overlay=1' ; }

wake_done_ok() { [ "$(cat "$WORK/control/wake.done" 2>/dev/null)" = "ok" ]; }

panel_menu_done() { [ "$(cat "$WORK/control/panel-menu.done" 2>/dev/null)" = "ok" ]; }

panel_click_done() { [ "$(cat "$WORK/control/panel-click.done" 2>/dev/null)" = "ok" ]; }

# panel_off_rx_count — how many phone.panel off requests the fake has received.
panel_off_rx_count() {
    grep -F '"t":"phone.panel"' "$WORK/events.jsonl" 2>/dev/null | grep -cF '"off":true' || true
}

# panel_off_events — how many times the fake reported state.panel off (the hold
# is actually on: the person's screen is dark).
panel_off_events() { grep -cF '"ev":"panel","state":"off"' "$WORK/events.jsonl" 2>/dev/null || true; }


# panel_glyph_ms — the click -> glyph time the app recorded for its last panel
# click: `panel_click_at` is the control's own click, `panel_glyph_at` the
# `state.panel` that redrew the bar (host uptime ms, in the chrome state). -1
# until both are written.
panel_glyph_ms() {
    python3 - "$(chrome_state)" <<'PY'
import sys
fields = dict(part.split("=", 1) for part in sys.argv[1].split() if "=" in part)
try:
    print(int(fields["panel_glyph_at"]) - int(fields["panel_click_at"]))
except (KeyError, ValueError):
    print(-1)
PY
}

# last_frame_event — the last `frames` counter stream 1 reported (--frame-events).
last_frame_event() {
    python3 - "$WORK/events.jsonl" <<'FRAMES'
import json, sys
last = 0
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "frames" and e.get("stream") == 1:
        last = max(last, int(e.get("n") or 0))
print(last)
FRAMES
}

more_frame_events() { [ "$(last_frame_event)" -gt "$1" ]; }

# landscape_config — stream 1 has had a VIDEO_CONFIG wider than tall.
landscape_config() {
    python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "video" and e.get("stream") == 1 and e.get("config") and e["w"] > e["h"]:
        sys.exit(0)
sys.exit(1)
PY
}
