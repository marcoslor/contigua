# shellcheck shell=bash
# e2e/menubar.sh — the menu-bar panel: the AX press helpers, notify-vm,
# menubar-vm and menubar-shots.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- AX presses -------------------------------------------------------------

# panel_open — click the app's menu bar item through System Events. The extra
# is a `.window` panel now: it opens the card, not a menu (there is no `menu 1`
# to read).
panel_open() {
    # PID-targeted: the person's installed Contigua can be running too, and
    # its status item is not ours to click.
    osascript - "$APP_PID" <<'OSA' 2>/dev/null
on run argv
    set pidText to item 1 of argv
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return "noproc"
        tell item 1 of matches
            if not (exists menu bar item 1 of menu bar 2) then return "nostatus"
            click menu bar item 1 of menu bar 2
            delay 1
            return "opened"
        end tell
    end tell
end run
OSA
}

# panel_ax — the AX labels inside the app's narrow window (the panel), one per
# line: title, else description, else value. The panel is the window under
# 420 pt wide; the Deck is the wide one.
# panel_visible — our own status-item panel is on screen (a narrow window of
# this run's PID), for a PID-targeted toggle instead of a global Esc.
panel_visible() {
    osascript - "$APP_PID" <<'OSA' 2>/dev/null
on run argv
    set pidText to item 1 of argv
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return "no"
        tell item 1 of matches
            repeat with w in windows
                try
                    set s to size of w
                    if (item 1 of s) < 420 and (item 2 of s) >= 250 then return "yes"
                end try
            end repeat
        end tell
    end tell
    return "no"
end run
OSA
}

panel_ax() {
    osascript - "$APP_PID" <<'OSA' 2>/dev/null
on run argv
    set pidText to item 1 of argv
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return "noproc"
        tell item 1 of matches
            set out to {}
            with timeout of 25 seconds
                repeat with w in windows
                    try
                        set s to size of w
                        if (item 1 of s) < 420 then
                            set out to out & my labels(w)
                        end if
                    end try
                end repeat
            end timeout
            set text item delimiters to linefeed
            return out as string
        end tell
    end tell
end run

on labels(w)
    tell application "System Events"
        set out to {}
        try
            set kids to entire contents of w
        on error
            return out
        end try
        repeat with e in kids
            try
                set bits to ""
                try
                    if (title of e as string) is not "" then set bits to (title of e as string)
                end try
                if bits is "" then
                    try
                        if (description of e as string) is not "" then set bits to (description of e as string)
                    end try
                end if
                if bits is "" then
                    try
                        if (value of e as string) is not "" then set bits to (value of e as string)
                    end try
                end if
                if bits is not "" then set end of out to bits
                try
                    if (help of e as string) is not "" then set end of out to (help of e as string)
                end try
            end try
        end repeat
        return out
    end tell
end labels
OSA
}

# shot_panel_window NAME — capture the panel's own window (the narrow one: the
# Deck is 760 pt wide) into the caller's $shots; false when it is not there.
# The window's frame comes from AX and the capture is that rectangle: the panel
# lives above the normal window levels, where the CG window list does not list
# it for `screencapture -l`.
shot_panel_window() {
    local frame x y w h
    # NAME [MIN WIDTH] [MAX WIDTH]: the panel is 300 pt, the Deck's popover 326.
    frame="$(osascript - "$APP_PID" "${2:-280}" "${3:-400}" <<'OSA' 2>/dev/null
on run argv
    set pidText to item 1 of argv
    set minWidth to (item 2 of argv) as integer
    set maxWidth to (item 3 of argv) as integer
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return ""
        tell item 1 of matches
            repeat with w in windows
                try
                    set s to size of w
                    if (item 1 of s) >= minWidth and (item 1 of s) <= maxWidth and (item 2 of s) >= 300 then
                        set p to position of w
                        return ((item 1 of p) as string) & "," & ((item 2 of p) as string) & "," & ((item 1 of s) as string) & "," & ((item 2 of s) as string)
                    end if
                end try
            end repeat
        end tell
    end tell
    return ""
end run
OSA
)"
    [ -n "$frame" ] || return 1
    x="$(echo "$frame" | cut -d, -f1)"
    y="$(echo "$frame" | cut -d, -f2)"
    w="$(echo "$frame" | cut -d, -f3)"
    h="$(echo "$frame" | cut -d, -f4)"
    screencapture -x -R"$x,$y,$w,$h" "$shots/$1" >/dev/null 2>&1 || return 1
    say "shot: $shots/$1"
}

# ax_resize_all W H PATH — set every window of this run's app to WxH through
# Accessibility, the path a tiler or a script uses, then write one
# "title<TAB>WxH" line per window: the window server's answer, not the app's.
ax_resize_all() {
    build_cgevent || { say "no AX helper"; return 1; }
    "$CGBIN" axresize --pid "$APP_PID" --width "$1" --height "$2" > "$3"
}

# ax_press NAME [PROCESS] — click the first AX button with that title/
# description in Notification Center. Names only, never the notification text.
ax_press() {
    osascript - "$1" "${2:-NotificationCenter}" <<'OSA' 2>/dev/null
on run argv
set wanted to item 1 of argv
set procName to item 2 of argv
tell application "System Events"
    if not (exists process procName) then return "noproc"
    tell process procName
        with timeout of 20 seconds
            repeat with w in windows
                if my walk(w, wanted) is "clicked" then return "clicked"
            end repeat
        end timeout
    end tell
end tell
return "notfound"
end run

on walk(container, wanted)
tell application "System Events"
    try
        set kids to UI elements of container
    on error
        return "no"
    end try
    repeat with e in kids
        try
            if role of e is "AXButton" then
                set label to ""
                try
                    set label to title of e
                end try
                if label is "" then
                    try
                        set label to description of e
                    end try
                end if
                if label is "" then
                    try
                        set label to help of e
                    end try
                end if
                if label is wanted then
                    click e
                    return "clicked"
                end if
            end if
        end try
        try
            if my walk(e, wanted) is "clicked" then return "clicked"
        end try
    end repeat
end tell
return "no"
end walk
OSA
}

check_notify_vm() {
    if [ "${PD_E2E_IN_VM:-0}" != "1" ] || [ "${VISIBLE:-0}" != "1" ]; then
        skip "notify-vm" "real banners and AX presses, inside the VM's visible run"
        # The quiet watcher needs a moment to install its handlers before
        # stop_watch; without it a run this short has no QUIET line.
        sleep 1
        return 0
    fi
    clean
    local shots="$WORK/shots" device result
    mkdir -p "$shots"
    notify_rx() {
        python3 - "$WORK/events.jsonl" "$@" <<'PY'
import json, sys
path = sys.argv[1]
kind = sys.argv[2]
want_id = sys.argv[3] if len(sys.argv) > 3 else None
want_i = sys.argv[4] if len(sys.argv) > 4 else None
want_len = sys.argv[5] if len(sys.argv) > 5 else None
for line in open(path):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") != "notify" or event.get("kind") != kind:
        continue
    if want_id is not None and event.get("id") != want_id:
        continue
    if want_i is not None and str(event.get("i")) != want_i:
        continue
    if want_len is not None and str(event.get("textLen")) != want_len:
        continue
    sys.exit(0)
sys.exit(1)
PY
    }
    # banner_close — the usual close names, else the banner's top-left corner.
    banner_close() {
        ax_press "Close" >/dev/null && return 0
        ax_press "Clear" >/dev/null && return 0
        ax_press "Dismiss" >/dev/null && return 0
        ax_press "Close Notification" >/dev/null && return 0
        local frame x y
        frame="$(osascript <<'OSA' 2>/dev/null
tell application "System Events" to tell process "NotificationCenter"
    repeat with w in windows
        set s to size of w
        if (item 1 of s) > 250 and (item 1 of s) < 700 and (item 2 of s) > 40 then
            set p to position of w
            return ((item 1 of p) as string) & "," & ((item 2 of p) as string)
        end if
    end repeat
end tell
return ""
OSA
)"
        [ -n "$frame" ] || return 1
        x="$(echo "$frame" | cut -d, -f1)"
        y="$(echo "$frame" | cut -d, -f2)"
        "$CGBIN" click "$((x + 16))" "$((y + 16))" >/dev/null 2>&1 || return 1
        return 0
    }
    shot() { screencapture -x "$shots/$1" >/dev/null 2>&1 || true; }
    # banner_present — a notification window is on screen (its frame is sane).
    banner_present() {
        [ -n "$(osascript <<'OSA' 2>/dev/null
tell application "System Events" to tell process "NotificationCenter"
    repeat with w in windows
        set s to size of w
        if (item 1 of s) > 250 and (item 1 of s) < 700 and (item 2 of s) > 40 then return "yes"
    end repeat
end tell
return ""
OSA
)" ]
    }
    # One shape at a time: a single banner is unambiguous for AX and the person.
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    stop_fakephone
    FAKE_ARGS="--notify-only pd-a1" start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "NOTIFY-VM no device id"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    launch --connect "127.0.0.1:$PORT" --quit-after 150
    # The first real banner may come with the system's permission prompt.
    sleep 2
    # The system asks once per guest image; "Allow" may belong to any of these.
    for proc in NotificationCenter UserNotificationCenter Contigua "Contigua Notifications"; do
        ax_press "Allow" "$proc" >/dev/null
    done
    wait_until 10 grep -q "notify authorization" "$WORK/app.log" 2>/dev/null || true
    grep -q "notify authorization granted=true" "$WORK/app.log" 2>/dev/null \
        && ok "NOTIFY-VM macOS authorized Contigua's notifications" \
        || bad "NOTIFY-VM the guest refuses Contigua's notifications (no banner can appear; reset the guest's TCC answer)"
    wait_until 20 events_have '"id":"pd-a1"' \
        || { bad "NOTIFY-VM the phone never posted"; stop_app; stop_fakephone; return 1; }
    sleep 3
    shot "reply-banner.png"
    result="$(ax_press "Reply")"
    [ "$result" = "clicked" ] \
        && ok "NOTIFY-VM the banner's Reply button was pressed" \
        || bad "NOTIFY-VM no Reply button in the banner ($result)"
    sleep 1
    shot "reply-field.png"
    osascript -e 'tell application "System Events" to keystroke "pd-reply-1"' >/dev/null 2>&1 || true
    sleep 0.5
    ax_press "Send" >/dev/null
    sleep 0.5
    osascript -e 'tell application "System Events" to key code 36' >/dev/null 2>&1 || true
    wait_until 20 notify_rx action pd-a1 1 10 \
        && ok "NOTIFY-VM the typed reply reached the phone (i=1, length 10)" \
        || bad "NOTIFY-VM the phone got no reply action"
    shot "reply-sent.png"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # Copy code on a real banner; the guest's pasteboard is read and cleared.
    FAKE_ARGS="--notify-only pd-a4" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 90
    wait_until 20 events_have '"id":"pd-a4"' \
        || { bad "NOTIFY-VM the code shape never posted"; stop_app; stop_fakephone; return 1; }
    sleep 3
    shot "code-banner.png"
    result="$(ax_press "Copy code")"
    [ "$result" = "clicked" ] \
        && ok "NOTIFY-VM the banner's Copy code button was pressed" \
        || bad "NOTIFY-VM no Copy code button ($result)"
    sleep 1
    [ "$(pbpaste 2>/dev/null | wc -c | tr -d ' ')" = "6" ] \
        && ok "NOTIFY-VM the code is on the guest's pasteboard (6 bytes)" \
        || bad "NOTIFY-VM the pasteboard does not hold a 6-byte code"
    pbcopy < /dev/null
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # A banner clear must reach the delegate (.customDismissAction) and become
    # notify.dismiss at the phone.
    FAKE_ARGS="--notify-only pd-a2" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 90
    wait_until 20 events_have '"id":"pd-a2"' \
        || { bad "NOTIFY-VM the dismissable shape never posted"; stop_app; stop_fakephone; return 1; }
    sleep 3
    shot "dismiss-banner.png"
    banner_close
    sleep 2
    shot "dismiss-after.png"
    wait_until 20 notify_rx dismiss pd-a2 \
        && ok "NOTIFY-VM clearing the banner sent notify.dismiss (customDismissAction works)" \
        || bad "NOTIFY-VM no notify.dismiss after clearing the banner (.customDismissAction not delivered)"

    stop_fakephone
    wait_until 5 no_fakephone
    # Part 2b: a picture on a real banner. The screenshot is the proof for the
    # person; the check asserts the banner window is really there.
    FAKE_ARGS="--notify-only pd-m1" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 90
    wait_until 25 events_have '"id":"pd-m1"' \
        || { bad "NOTIFY-VM the picture notification never posted"; stop_app; stop_fakephone; return 1; }
    sleep 4
    shot "picture-banner.png"
    banner_present \
        && ok "NOTIFY-VM the picture notification is on screen (picture-banner.png)" \
        || bad "NOTIFY-VM no banner for the picture notification"
    banner_close || true
    sleep 1
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    stop_fakephone
    wait_until 5 no_fakephone
    # Part 2b: the panel's LIVE section with a row that advances. Two shots a
    # few seconds apart, the panel left open in between.
    FAKE_ARGS="--notify-only pd-l1" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 90
    wait_until 25 events_have '"id":"pd-l1"' \
        || { bad "NOTIFY-VM the Live Update never posted"; stop_app; stop_fakephone; return 1; }
    sleep 3
    shot "live-banner.png"
    result="$(panel_open)"
    [ "$result" = "opened" ] || bad "NOTIFY-VM the status item did not open the panel ($result)"
    result="$(panel_ax)"
    case "$result" in
        *"LIVE"*) ok "NOTIFY-VM the panel has a LIVE section on screen" ;;
        *) bad "NOTIFY-VM no LIVE section in the panel ($(printf '%s' "$result" | head -c 200))" ;;
    esac
    shot_panel_window "live-menu-1.png" >/dev/null 2>&1 || shot "live-menu-1.png"
    sleep 4
    shot_panel_window "live-menu-2.png" >/dev/null 2>&1 || shot "live-menu-2.png"
    result="$(panel_ax)"
    case "$result" in
        *"com.uber"*) ok "NOTIFY-VM the Live row shows its app and progress/clock" ;;
        *) bad "NOTIFY-VM the Live row is not in the panel ($(printf '%s' "$result" | head -c 200))" ;;
    esac
    osascript -e 'tell application "System Events" to key code 53' >/dev/null 2>&1 || true
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
}


# check_menubar_vm — the menu bar panel on a real screen, the person's review
# copy (visible run only): online with two playing apps, ringing, dark, the
# Deck's popover and offline. The screenshots go to $WORK/menubar/ and are
# judged by eye; the checks assert the card is on screen and that the ring row
# and the reason line are the ones drawn.
check_menubar_vm() {
    # The real status item panel's AX windows are not exposed on the host's
    # session the way the VM's are; the host's panel proof is menubar-shots.
    if [ "${PD_E2E_IN_VM:-0}" != "1" ] || [ "${VISIBLE:-0}" != "1" ]; then
        skip "MENUBAR-VM" "the panel on a real screen, inside the VM's visible run"
        sleep 1
        return 0
    fi
    clean
    local shots="$WORK/menubar" result device wanted original_style
    original_style="$(defaults read -g AppleInterfaceStyle 2>/dev/null || true)"
    mkdir -p "$shots"
    shot() { screencapture -x "$shots/$1" >/dev/null 2>&1 || true; }
    # The window's own rectangle when AX can see the panel; a full-screen capture
    # keeps the visual record either way.
    shot_panel() {
        shot_panel_window "$1" || {
            shot "$1"
            bad "MENUBAR-VM no AX frame for the panel ($1: full-screen shot instead)"
        }
    }
    # The panel closes on Esc (a window-style extra), so every capture opens it
    # from a known closed state: clicking an open status item would close it.
    close_panel() {
        if [ "$(panel_visible)" = "yes" ]; then
            panel_open >/dev/null
            sleep 0.5
        fi
    }
    # The Settings scene's window title is the selected tab ("Devices",
    # "General", …); its identifier is stable.
    settings_open() {
        local f="$shots/windows-settings.txt"
        control panelwindows "$f" >/dev/null 2>&1 || return 1
        grep -q "com_apple_SwiftUI_Settings_window" "$f"
    }

    FAKE_ARGS="--media" start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "MENUBAR-VM no device id in the fakephone line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1 || true
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --quit-after 240 --debug-control "$WORK-control"
    wait_until 30 events_have '"t":"apps.list"' \
        || { bad "MENUBAR-VM the session never started"; stop_app; stop_fakephone; return 1; }
    sleep 3

    # The probe's dump/point routes need this run's controller; the real
    # status-item panel is not opened by PanelProbe.
    control panelattach >/dev/null 2>&1 || true

    # (a) online, light, two playing apps: the picker row is there.
    result="$(panel_open)"
    [ "$result" = "opened" ] \
        && ok "MENUBAR-VM the status item opened the panel" \
        || bad "MENUBAR-VM the status item did not open ($result)"
    sleep 1
    shot_panel "panel-online-light.png"
    # The status item's window is the phone card. (Its AX children are not
    # exposed to System Events, so the card is read the way the host checks read
    # it: `real` is that window.)
    if control paneldump real "$WORK/menubar/panel-online.json"; then
        if python3 "$MACOS/scripts/panel-card.py" "$WORK/menubar/panel-online.json" "sessions"; then
            ok "MENUBAR-VM the panel is the phone card: 300 pt, one control per item, the picker with two apps"
        else
            bad "MENUBAR-VM the panel's window is not the phone card"
        fi
    else
        bad "MENUBAR-VM paneldump real: $CONTROL_REPLY"
    fi

    # (a2) the real pointer (visible runs only): moving onto the DND tile
    # changes the picture, and the footer's Settings row opens Settings. A
    # quiet run cannot deliver hover to SwiftUI, so these steps live here.
    local px py
    if control panelpoint real panel.dnd "$WORK/menubar/dnd.pt" \
        && read -r px py < "$WORK/menubar/dnd.pt"; then
        shot_panel "hover-tile-before.png"
        cg_input moveat --x "$px" --y "$py"
        sleep 1
        shot_panel "hover-tile-after.png"
        if cmp -s "$shots/hover-tile-before.png" "$shots/hover-tile-after.png"; then
            bad "MENUBAR-VM moving the real pointer onto the DND tile did not change the picture"
        else
            ok "MENUBAR-VM the real pointer on the DND tile changed the picture"
        fi
    else
        bad "MENUBAR-VM panelpoint real panel.dnd: $CONTROL_REPLY"
    fi
    # A right-click with the panel open closes it first, then opens the menu.
    panel_open >/dev/null
    sleep 0.8
    if [ "$(panel_visible)" = "yes" ]; then
        "$MENUBARBIN" rclick "$APP_PID"
        sleep 1
        [ "$(panel_visible)" = "no" ] \
            && ok "MENUBAR-VM a real right-click closed the open panel first" \
            || bad "MENUBAR-VM the panel stayed open under the menu"
        osascript -e 'tell application "System Events" to key code 53' >/dev/null 2>&1 || true
        sleep 0.5
    else
        bad "MENUBAR-VM the panel did not open for the right-click check"
    fi
    # The icon's menu (CONV-MAC-10): a real right-click opens Settings… ·
    # About Contigua · Quit Contigua. Down highlights the first item and
    # Return runs it, so Settings opens through the menu a person uses. Never
    # Down-Down-Return: that would quit the app.
    close_panel
    "$MENUBARBIN" rclick "$APP_PID"
    sleep 1
    if wait_for_menu shown; then
        ok "[CONV-MAC-10] a real right-click on the icon opened its menu"
    else
        bad "MENUBAR-VM a real right-click opened no menu"
    fi
    cg_input key --keycode 125
    cg_input key --keycode 36
    wait_until 15 settings_open \
        && ok "MENUBAR-VM the menu's Settings… opened Settings" \
        || bad "MENUBAR-VM the menu's Settings… did not open Settings"
        # Close Settings by its own close button, addressed to our PID: never
        # the person's installed app, and never a synthetic ⌘W to whatever is
        # frontmost.
        osascript - "$APP_PID" <<'OSA' >/dev/null 2>&1 || true
on run argv
    set pidText to item 1 of argv
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return
        tell item 1 of matches
            set closed to false
            repeat with w in windows
                try
                    if (id of w as string) is "com_apple_SwiftUI_Settings_window" then
                        click button 1 of w
                        set closed to true
                        exit repeat
                    end if
                end try
            end repeat
            if not closed then
                try
                    click button 1 of window "Devices"
                end try
            end if
        end tell
    end tell
end run
OSA
        sleep 1
    # Put the pointer away and reopen the panel from a known closed state.
    cg_input moveat --x 4 --y 4
    close_panel
    panel_open >/dev/null

    # (b) ringing: the Ring row's own click, the phone answers ring.state, and
    # the one row reads Stop Ringing.
    control panelclick real panel.ring \
        && ok "MENUBAR-VM clicked the Ring Phone row" \
        || bad "MENUBAR-VM panelclick real panel.ring: $CONTROL_REPLY"
    wait_until 20 events_have '"ev":"ring"' \
        && ok "MENUBAR-VM the phone rang" \
        || bad "MENUBAR-VM the phone did not ring"
    sleep 1
    shot_panel "panel-ringing-light.png"
    if control paneldump real "$WORK/menubar/panel-ringing.json"; then
        if python3 "$MACOS/scripts/panel-card.py" "$WORK/menubar/panel-ringing.json" "ringing"; then
            ok "MENUBAR-VM the row reads Stop Ringing while the phone rings"
        else
            bad "MENUBAR-VM the ring row did not flip"
        fi
    fi
    control panelclick real panel.ring >/dev/null 2>&1 || true
    wait_until 20 events_have '"ev":"ring","seconds":0' \
        && ok "MENUBAR-VM the phone stopped" \
        || bad "MENUBAR-VM the phone did not stop"

    # (c) dark mode.
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1 || true
    close_panel
    result="$(panel_open)"
    sleep 1
    shot_panel "panel-online-dark.png"
    osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1 || true
    close_panel
    sleep 1

    # (d) the Deck's popover: the same card, above the grid. Open our own
    # bundle, not the person's installed app with the same name.
    open "$E2E_BUNDLE" >/dev/null 2>&1 || true
    if control deckpanel; then
        ok "MENUBAR-VM the Deck popover opened"
    else
        bad "MENUBAR-VM deckpanel: $CONTROL_REPLY"
    fi
    sleep 2
    if shot_panel_window "deck-popover-light.png" 320 340; then
        ok "MENUBAR-VM the Deck popover is on screen"
    else
        shot "deck-popover-light.png"
        bad "MENUBAR-VM no Deck popover window (full-screen shot instead)"
    fi
    # Put the switch back where it was (the popover is left open for the shot).
    control panelclick deck panel.dnd >/dev/null 2>&1 || true
    control panelclick deck panel.dnd >/dev/null 2>&1 || true

    # (e) offline: the phone goes away; the card stays, dimmed, with one reason.
    stop_fakephone
    wait_until 10 no_fakephone
    sleep 18
    close_panel
    result="$(panel_open)"
    sleep 1
    shot_panel "panel-offline-light.png"
    result="$(panel_ax)"
    # The reason is no longer a floating line: each disabled control carries
    # the short line in its subtitle, and the full sentence is its help tag and
    # VoiceOver hint (CONV-MAC-26, CONV-MAC-21).
    case "$result" in
        *"Connect your phone to use these."*) ok "MENUBAR-VM the disabled controls' help carries the full reason" ;;
        *) bad "MENUBAR-VM no offline reason in a control's help ($(printf '%s' "$result" | head -c 200))" ;;
    esac
    case "$result" in
        *"Offline"*) ok "MENUBAR-VM the header says Offline" ;;
        *) bad "MENUBAR-VM the header does not say Offline" ;;
    esac

    stop_app
    if [ "$original_style" = "Dark" ]; then
        osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1 || true
    else
        osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1 || true
    fi
    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
}

# check_menubar_shots — the panel's visual record on the run's own (quiet,
# virtual) display: light with two playing apps, ringing, the Deck popover, then
# offline. The VM check menubar-vm does the same in situ under the status item
# and adds dark mode; this one is the host's copy, and the only place a quiet
# run can drive the panel's rows (the status item's window is the window
# server's). The shots go to $WORK/menubar-shots/ and are judged by eye.
check_menubar_shots() {
    clean
    local shots="$WORK/menubar-shots" result device vcx vcy item_size dot_size
    local mainx mainy mainw mainh vx vy vw vh
    mkdir -p "$shots"
    shot_panel() {
        local id
        id="$(await_window '$4 >= 300 && $4 <= 340 && $5 >= 300 && $5 <= 800')" \
            || { bad "MENUBAR-SHOTS no panel window for $1"; return 1; }
        screencapture -x -l"$id" "$shots/$1" >/dev/null 2>&1 && say "shot: $shots/$1"
    }
    # shot_item NAME CENTRE_X CENTRE_Y "DISPLAY x y w h": a 300×30 pt menu bar
    # crop around the item, kept inside that display. The person's own items are
    # the neighbours: tight, and the crops stay in $WORK, never committed.
    shot_item() {
        local name="$1" cx="$2" cy="$3" x y w=300 h=30 sx sy sw sh
        read -r sx sy sw sh <<< "$4"
        x=$(( cx - w / 2 )); y=$(( cy - h / 2 ))
        [ "$x" -lt $(( sx + 4 )) ] && x=$(( sx + 4 ))
        [ $(( x + w )) -gt $(( sx + sw - 4 )) ] && x=$(( sx + sw - 4 - w ))
        [ "$y" -lt "$sy" ] && y="$sy"
        [ $(( y + h )) -gt $(( sy + sh )) ] && y=$(( sy + sh - h ))
        screencapture -x -R "${x},${y},${w},${h}" "$shots/$name" >/dev/null 2>&1 \
            && say "shot: $shots/$name rect=${x},${y},${w},${h}" \
            || bad "MENUBAR-SHOTS no $name"
    }
    # display_of main|ID — that display's "x y w h" in Quartz points.
    display_of() {
        "$MENUBARBIN" displays | awk -v want="$1" \
            '$1 == want || (want == "main" && $NF == "main=1") { print $2, $3, $4, $5; exit }'
    }
    # item_shots [PREFIX] — the item's crop on the active display and on the
    # run's own display, an inactive one: there every item is drawn dimmed,
    # ours included. The frame line says where the item is in each crop.
    item_shots() {
        local fx fy fw fh icx icy
        read -r fx fy fw fh <<< "$("$MENUBARBIN" frame "$APP_PID")" \
            || { bad "MENUBAR-SHOTS no AX frame for the status item"; return 1; }
        say "MENUBAR-SHOTS item frame=${fx},${fy},${fw}x${fh}"
        icx=$(( fx + fw / 2 )); icy=$(( fy + fh / 2 ))
        read -r mainx mainy mainw mainh <<< "$(display_of main)"
        [ -n "$mainw" ] || { bad "MENUBAR-SHOTS no main display"; return 1; }
        shot_item "${1:-menubar-item}-main.png" "$icx" "$icy" "$mainx $mainy $mainw $mainh"
        [ -n "${VDISPLAY_ID:-}" ] || return 0
        read -r vx vy vw vh <<< "$(display_of "$VDISPLAY_ID")"
        [ -n "$vw" ] || { bad "MENUBAR-SHOTS no run display $VDISPLAY_ID"; return 1; }
        # The same distance from the display's right edge, on its menu bar.
        vcx=$(( vx + vw - (mainx + mainw - icx) ))
        vcy=$(( vy + icy - mainy ))
        shot_item "${1:-menubar-item}-inactive.png" "$vcx" "$vcy" "$vx $vy $vw $vh"
    }

    FAKE_ARGS="--media" start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "MENUBAR-SHOTS no device id in the fakephone line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --quit-after 120 --debug-control "$WORK-control" \
        --open com.whatsapp
    wait_until 30 events_have '"t":"apps.list"' \
        || { bad "MENUBAR-SHOTS the session never started"; stop_app; stop_fakephone; return 1; }
    # [PANEL-25] the item is a real status item: AppKit's, sized to its own
    # template image with no foreign view over the button. A fixed length and a
    # hosting view pinned over the button were the person's padding, the
    # off-centre glyph and the icon that stayed bright on the inactive display.
    control menubaricon || true
    result="$CONTROL_REPLY"
    case "$result" in
        "length=variable image=template subviews=0 state=online dot=0 size="*)
            item_size="${result##*size=}"
            ok "MENUBAR-PANEL-25 $result" ;;
        *)
            bad "[PANEL-25] the status item is '$result' (wanted length=variable image=template subviews=0 state=online dot=0 size=WxH)" ;;
    esac
    item_shots
    control panelopen && ok "[PANEL-4] the panel host opened" \
        || bad "[PANEL-4] panelopen: $CONTROL_REPLY"
    control paneldump panel "$WORK/menubar-shots/panel.json" \
        || bad "MENUBAR-SHOTS paneldump: $CONTROL_REPLY"
    # [PANEL-28] The fake phone reports an app in front; the card asks
    # task.front when it opens and draws the handoff row only after the reply.
    local handoff=0
    for _ in $(seq 1 20); do
        if control paneldump panel "$WORK/menubar-shots/panel.json" >/dev/null 2>&1 \
            && python3 - "$WORK/menubar-shots/panel.json" <<'PY'
import json, sys
root = json.load(open(sys.argv[1]))
rows = [row for row in root["items"] if row["kind"] == "continueOnMac"]
sys.exit(0 if rows and rows[0]["label"].startswith("Open ")
         and rows[0]["label"].endswith(" on Mac") else 1)
PY
        then handoff=1; break; fi
        sleep 0.25
    done
    [ "$handoff" = 1 ] \
        && ok "[PANEL-28] the card shows the foreground app row (Open <app> on Mac)" \
        || bad "[PANEL-28] no handoff row after the foreground reply"
    sleep 1
    shot_panel "panel-online-light.png"

    # [PANEL-3] The gear's menu anchors at the gear, not under the status item
    # (ISS-75). `gearanchor` reports the frame the gear's request pops at; the
    # menu is only opened when that frame is the gear's, because a menu under
    # the item would open on the person's own screen.
    local gear_anchor gear_pt gx gy
    if control panelpoint panel panel.gear "$shots/gear.pt" && read -r gx gy < "$shots/gear.pt"; then
        # After panelpoint's settle: the card's height (and so the gear's y)
        # follows its rows, and the anchor must be read from the same frame.
        control gearanchor || true
        gear_anchor="$CONTROL_REPLY"
        case "$gear_anchor" in
            "gear "*)
                read -r mainx mainy mainw mainh <<< "$(display_of main)"
                python3 - "$gear_anchor" "$gx" "$gy" "$mainh" <<'PY' && ok "[PANEL-3] the gear's menu anchors at the gear, not under the status item" \
                    || bad "[PANEL-3] the gear's anchor is not the gear's own frame"
import sys
words = sys.argv[1].split()
x, y = int(words[1]), int(words[2])
gx, gy = int(float(sys.argv[2])), int(float(sys.argv[3]))
# The gear is 22 pt square: its bottom-left is the anchor, under the click.
# `gearanchor` is AppKit (y up); panelpoint is Quartz (y down).
quartz_y = int(sys.argv[4]) - y
if abs(x - (gx - 11)) > 4 or abs(quartz_y - (gy + 11)) > 4:
    print("anchor", x, quartz_y, "gear bottom-left", gx - 11, gy + 11); sys.exit(1)
PY
                ;;
            *)
                bad "[PANEL-3] the gear's menu still anchors at the status item ($gear_anchor)" ;;
        esac
        # The real render: the hosted card with the gear's menu held open at
        # the gear. A quiet run cannot press Escape, so `gearhold` closes it.
        if [ "${gear_anchor%% *}" = "gear" ]; then
            control gearhold 4 || bad "MENUBAR-SHOTS gearhold: $CONTROL_REPLY"
            control panelclick panel panel.gear >/dev/null 2>&1 &
            local menu_click_pid=$!
            sleep 1
            local menu_rect panel_rect region
            menu_rect="$(app_menu_rect)"
            panel_rect="$(window_rect_at "$gx" "$gy")"
            if [ -n "$menu_rect" ] && [ -n "$panel_rect" ]; then
                region="$(union_rect "$menu_rect" "$panel_rect")"
                screencapture -x -R "$region" "$shots/gear-menu.png" >/dev/null 2>&1 \
                    && say "shot: $shots/gear-menu.png (the gear's menu, $region)" \
                    || bad "MENUBAR-SHOTS no gear menu screenshot"
            else
                bad "MENUBAR-SHOTS no menu or panel window for the gear's menu ($menu_rect / $panel_rect)"
            fi
            wait "$menu_click_pid" || bad "MENUBAR-SHOTS the gear's menu did not close"
        fi
    else
        bad "MENUBAR-SHOTS panelpoint panel panel.gear: $CONTROL_REPLY"
    fi

    # The real pointer (visible runs only): moving onto the DND tile changes
    # the picture, and the footer's Settings row opens Settings. The panel host
    # is the shared PhonePanelView in a real window, so these are the control's
    # own hover and click paths, not a forced state.
    # The Settings scene's window title is the selected tab ("Devices",
    # "General", …); its identifier is stable.
    settings_open() {
        local f="$shots/windows-settings.txt"
        control panelwindows "$f" >/dev/null 2>&1 || return 1
        grep -q "com_apple_SwiftUI_Settings_window" "$f"
    }
    if [ "$VISIBLE" = 1 ]; then
        local px py
        if control panelpoint panel panel.dnd "$shots/dnd.pt" \
            && read -r px py < "$shots/dnd.pt"; then
            # Start from a known pointer-away state, or a leftover hover makes
            # the before and after shots identical.
            cg_input moveat --x 4 --y 4
            sleep 0.5
            shot_panel "hover-tile-before.png"
            cg_input moveat --x "$px" --y "$py"
            sleep 1
            shot_panel "hover-tile-after.png"
            if cmp -s "$shots/hover-tile-before.png" "$shots/hover-tile-after.png"; then
                bad "MENUBAR-SHOTS moving the real pointer onto the DND tile did not change the picture"
            else
                ok "MENUBAR-SHOTS the real pointer on the DND tile changed the picture"
            fi
        else
            bad "MENUBAR-SHOTS panelpoint panel panel.dnd: $CONTROL_REPLY"
        fi
        if control panelpoint panel panel.gear "$shots/gear.pt" \
            && read -r px py < "$shots/gear.pt"; then
            cg_input clickat --x "$px" --y "$py"
            sleep 1
            if wait_for_menu shown; then
                ok "[CONV-MAC-10] the panel's gear opened the icon's menu"
            else
                bad "MENUBAR-SHOTS the gear opened no menu"
            fi
            # What a screen reader hears on the gear (CONV-MAC-21): its name,
            # and a help tag that names the three commands behind it.
            result="$(ax_tree)"
            case "$result" in
                *"Settings and more"*) ok "MENUBAR-SHOTS the gear's VoiceOver name is Settings and more" ;;
                *) bad "MENUBAR-SHOTS the gear has no VoiceOver name ($(printf '%s' "$result" | tr '\n' '|' | cut -c1-200))" ;;
            esac
            case "$result" in
                *"Settings, About and Quit"*) ok "MENUBAR-SHOTS the gear's help tag names Settings, About and Quit" ;;
                *) bad "MENUBAR-SHOTS the gear has no help tag ($(printf '%s' "$result" | tr '\n' '|' | cut -c1-200))" ;;
            esac
            cg_input key --keycode 125
            cg_input key --keycode 36
            wait_until 15 settings_open \
                && ok "MENUBAR-SHOTS the gear's Settings… opened Settings" \
                || bad "MENUBAR-SHOTS the gear's Settings… did not open Settings"
            osascript - "$APP_PID" <<'OSA' >/dev/null 2>&1 || true
on run argv
    set pidText to item 1 of argv
    tell application "System Events"
        set matches to every process whose unix id is (pidText as integer)
        if (count of matches) is 0 then return
        tell item 1 of matches
            set closed to false
            repeat with w in windows
                try
                    if (id of w as string) is "com_apple_SwiftUI_Settings_window" then
                        click button 1 of w
                        set closed to true
                        exit repeat
                    end if
                end try
            end repeat
            if not closed then
                try
                    click button 1 of window "Devices"
                end try
            end if
        end tell
    end tell
end run
OSA
            sleep 1
        else
            bad "MENUBAR-SHOTS panelpoint panel panel.gear: $CONTROL_REPLY"
        fi
        cg_input moveat --x 4 --y 4
    else
        skip_visible "MENUBAR-SHOTS a real pointer on the panel tile and footer row"
    fi
    # Make sure the pointer is not left over the panel for the ringing shot.
    control panelhoverout >/dev/null 2>&1 || true

    # Ringing: the row's own click; the phone answers ring.state, so the same
    # row reads Stop Ringing in the shot.
    control panelclick panel panel.ring || bad "MENUBAR-SHOTS panelclick ring: $CONTROL_REPLY"
    wait_until 20 events_have '"ev":"ring"' \
        && ok "[PANEL-11] the phone is ringing for the shot" \
        || bad "[PANEL-11] the phone did not ring"
    sleep 1
    shot_panel "panel-ringing-light.png"
    control panelclick panel panel.ring >/dev/null 2>&1 || true
    wait_until 10 events_have '"ev":"ring","seconds":0' \
        || bad "MENUBAR-SHOTS the phone kept ringing"

    # The Deck's popover: the same card above the grid (its own window).
    control panelclose >/dev/null 2>&1 || true
    control deckpanel && ok "[PANEL-18] the Deck popover opened" \
        || bad "[PANEL-18] deckpanel: $CONTROL_REPLY"
    sleep 2
    local id
    id="$(await_window '$4 >= 320 && $4 <= 340 && $5 >= 300')" \
        && screencapture -x -l"$id" "$shots/deck-popover-light.png" >/dev/null 2>&1 \
        && say "shot: $shots/deck-popover-light.png" \
        || bad "MENUBAR-SHOTS no Deck popover window"

    # Offline: away, the card stays and its controls dim as one group with the
    # Sound module's one reason (PANEL-19).
    stop_fakephone
    wait_until 10 no_fakephone
    sleep 18
    control panelopen >/dev/null 2>&1 || true
    sleep 1
    shot_panel "panel-offline-light.png"
    result="$(control paneldump panel "$WORK/menubar-shots/panel-offline.json" && echo dumped)"
    [ -n "$result" ] \
        && python3 - "$WORK/menubar-shots/panel-offline.json" <<'PY' \
        && ok "[PANEL-19] the offline card carries the offline reason" \
        || bad "[PANEL-19] no reason in the offline card"
import json, sys
root = json.load(open(sys.argv[1]))
if root["reason"] != "Connect your phone to use these.":
    print("reason:", repr(root["reason"])); sys.exit(1)
PY

    stop_app
    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1

    # The agent dot (PANEL-1/PANEL-25): the same item with an automation client
    # connected. A socket client is what the count follows; the probe says the
    # dot is in the drawing and the crop shows the glyph with it.
    FAKE_ARGS="--media" start_fake || return 1
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --mcp-enable --connect "127.0.0.1:$PORT" --quit-after 90 --debug-control "$WORK-control"
    wait_until 30 events_have '"t":"apps.list"' \
        || { bad "MENUBAR-SHOTS the dot session never started"; stop_app; stop_fakephone; return 1; }
    local sock="$HOME/Library/Application Support/Contigua-$PROFILE/mcp.sock" agent_pid dot=0
    if ! wait_until 20 test -S "$sock"; then
        bad "MENUBAR-SHOTS no automation socket for the dot"
    else
        python3 - "$sock" >/dev/null 2>&1 <<'PY' &
import socket, sys, time
client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(100):
    try:
        client.connect(sys.argv[1])
        break
    except OSError:
        time.sleep(0.1)
time.sleep(60)
PY
        agent_pid=$!
        for _ in $(seq 1 100); do
            control menubaricon || true
            case "$CONTROL_REPLY" in
                *"dot=1"*) dot=1; dot_size="${CONTROL_REPLY##*size=}"; break ;;
            esac
            sleep 0.1
        done
        [ "$dot" = 1 ] \
            && ok "[PANEL-1] the item carries the agent dot while a client is connected" \
            || bad "[PANEL-1] no agent dot with a client connected ($CONTROL_REPLY)"
        # [PANEL-25] The dot is drawn in a slot the image reserves in both
        # states: the item's image size never changes when an agent connects
        # (ISS-75), so the status item never shifts.
        if [ -n "$item_size" ] && [ "$dot_size" = "$item_size" ]; then
            ok "[PANEL-25] the agent dot keeps the item's image size ($item_size with and without)"
        else
            bad "[PANEL-25] the agent dot changed the item's image size (plain=$item_size dot=$dot_size)"
        fi
        # [PANEL-7] The card opens on its first tile, never on Disconnect
        # (ISS-75): with the agent row up the opening ring is still DND. A
        # quiet run cannot press a key into a non-activating panel, so the
        # check reads where the ring landed.
        control panelopen >/dev/null 2>&1 \
            || bad "MENUBAR-SHOTS panelopen for the agent: $CONTROL_REPLY"
        control panelfocus panel || true
        case "$CONTROL_REPLY" in
            panel.dnd)
                ok "[PANEL-7] the card opens on Do Not Disturb, not Disconnect, with an agent connected" ;;
            *)
                bad "[PANEL-7] the card opens on '$CONTROL_REPLY' with an agent connected" ;;
        esac
        control panelclose >/dev/null 2>&1 || true
        # The crop is taken while the client is still connected: the dot is in
        # the drawing, not a second view over the button.
        item_shots menubar-item-dot
        kill "$agent_pid" 2>/dev/null
        wait "$agent_pid" 2>/dev/null
        # And it leaves with the client: the image follows the count both ways.
        dot=0
        for _ in $(seq 1 100); do
            control menubaricon || true
            case "$CONTROL_REPLY" in *"dot=0"*) dot=1; break ;; esac
            sleep 0.1
        done
        [ "$dot" = 1 ] \
            && ok "[PANEL-1] the dot leaves when the client disconnects" \
            || bad "[PANEL-1] the dot stayed after the client left ($CONTROL_REPLY)"
    fi
    stop_app
    stop_fakephone
    wait_until 10 no_fakephone
    shoot_panel_states
}

# shoot_panel_states — the panel's states in both appearances, for the review:
# the rest state (Sound above the modules, Turn Off Screen disabled because no
# Phone Mirror is open), the same panel with the pointer forced onto the Focus
# module, an Apps button and the gear, and with Do Not Disturb on. Each
# appearance and phone state is its own launch, so no hover or menu state
# carries over.
shoot_panel_states() {
    local shots="$WORK/menubar-shots" app id
    mkdir -p "$shots"
    shoot_state() {
        local id
        id="$(await_window '$4 >= 300 && $4 <= 340 && $5 >= 300 && $5 <= 800')" \
            || { bad "PANEL-STATES no panel window for $1"; return 1; }
        screencapture -x -l"$id" "$shots/$1" >/dev/null 2>&1 && say "shot: $shots/$1"
    }
    for app in light dark; do
        FAKE_ARGS="--media" start_fake || return 1
        rm -rf "$WORK-control"
        mkdir -p "$WORK-control"
        launch --connect "127.0.0.1:$PORT" --quit-after 120 --debug-control "$WORK-control" --appearance "$app"
        wait_until 30 events_have '"t":"apps.list"' \
            || { bad "PANEL-STATES the session never started"; stop_app; stop_fakephone; return 1; }
        control panelopen && ok "[PANEL-4] the panel host opened ($app)" \
            || bad "[PANEL-4] panelopen: $CONTROL_REPLY"
        sleep 1
        shoot_state "states-$app-rest.png"
        # Turn Off Screen is disabled here (no Phone Mirror); the rest shot is
        # also the disabled-tile record, named for the review.
        cp "$shots/states-$app-rest.png" "$shots/states-$app-screen-disabled.png"
        say "shot: $shots/states-$app-screen-disabled.png"
        for id in panel.dnd panel.findApps panel.gear; do
            control panelhover panel "$id" || bad "PANEL-STATES panelhover $id: $CONTROL_REPLY"
            sleep 1
            shoot_state "states-$app-hover-${id#panel.}.png"
            control panelhoverout || bad "PANEL-STATES panelhoverout: $CONTROL_REPLY"
        done
        stop_app
        stop_fakephone
        wait_until 10 no_fakephone
    done
    for app in light dark; do
        FAKE_ARGS="--media --dnd-person priority" start_fake || return 1
        rm -rf "$WORK-control"
        mkdir -p "$WORK-control"
        launch --connect "127.0.0.1:$PORT" --quit-after 120 --debug-control "$WORK-control" --appearance "$app"
        wait_until 30 events_have '"t":"apps.list"' \
            || { bad "PANEL-STATES the DND session never started"; stop_app; stop_fakephone; return 1; }
        control panelopen || bad "PANEL-STATES panelopen (DND): $CONTROL_REPLY"
        sleep 1
        shoot_state "states-$app-dnd-on.png"
        stop_app
        stop_fakephone
        wait_until 10 no_fakephone
    done
}
