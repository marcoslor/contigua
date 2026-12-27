# shellcheck shell=bash
# e2e/settings.sh — the phone's name and the Settings window: nickname,
# settings and handoff (Open Current App on Mac).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- Phone nickname (docs/ROADMAP.md #1, #2) --------------------------------

# check_nickname — a nickname names the phone everywhere. It is set the way
# Settings stores it (a `phoneNicknames` map in the profile's defaults, written
# before launch) and through the real rename path (--set-nickname calls the
# same method the Rename dialog's button does). Assertions: the app window's
# title is "Settings (Nicky)" (the Dock/⌘-Tab identity), the Dock shim is
# "WhatsApp (Nicky).app", the phone window is titled with the nickname, and a
# rename retitles the window and rebuilds the shim.
check_nickname() {
    clean
    local dir pkg="com.whatsapp" devid
    dir="$(dock_dir)"
    remove_dock_apps
    mkdir -p "$dir"
    # A fixed device id in the fresh state file, so the nickname exists before
    # the phone is ever met.
    devid="e2e0nick0name0001"
    printf '{"id": "%s", "clients": {}}' "$devid" > "$WORK/state.json"
    # A [String: String] map, as Settings stores it (old-style plist for `defaults`).
    defaults write "$DEFAULTS_SUITE" phoneNicknames "{ $devid = Nicky; }"
    grep -q "$devid" <(defaults read "$DEFAULTS_SUITE" phoneNicknames 2>/dev/null) \
        || { bad "NICK the nickname never reached the defaults suite"; return 1; }

    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" \
        --open com.android.settings --open-phone --quit-after 120
    wait_until 30 events_have '"state":"auth_ok"' \
        || wait_until 30 events_have '"state":"paired"' \
        || { bad "NICK the app never authenticated"; stop_app; stop_fakephone; return 1; }

    # The Dock shim carries the nickname in its name, not the phone's own.
    shim_name_is() { ls -d "$dir"/*.app 2>/dev/null | grep -qF -- "$1"; }
    wait_until 30 shim_name_is "WhatsApp (Nicky).app" \
        && ok "NICK the Dock shim is \"WhatsApp (Nicky).app\"" \
        || bad "NICK no renamed shim in $dir: $(ls -d "$dir"/*.app 2>/dev/null | tr '\n' ' ')"
    local shim
    shim="$(ls -d "$dir/WhatsApp ("*.app 2>/dev/null | head -1)"
    [ -n "$shim" ] && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$shim/Contents/Info.plist" 2>/dev/null)" = "WhatsApp (Nicky)" ] \
        && ok "NICK the shim's CFBundleName is \"WhatsApp (Nicky)\"" \
        || bad "NICK unexpected shim Info.plist in ${shim:-none}"

    # The app window title (and with it the Dock/⌘-Tab entry).
    wait_until 20 titles_have "Settings (Nicky)" \
        && ok "[WIN-3] NICK the app window is titled \"Settings (Nicky)\"" \
        || bad "[WIN-3] NICK no \"Settings (Nicky)\" window: ($(window_titles | tr '\n' '|'))"
    # The phone window names the phone with the nickname alone.
    wait_until 20 titles_line "Nicky" \
        && ok "NICK the phone window is titled with the nickname" \
        || bad "NICK no \"Nicky\" title: ($(window_titles | tr '\n' '|'))"
    stop_app

    # A rename through the real code path retitles the open window and rebuilds
    # the shim. The app list still runs this app; no new shim may appear.
    local before
    before="$(ls -d "$dir"/*.app 2>/dev/null | wc -l | tr -d ' ')"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" \
        --open com.android.settings --set-nickname "Nicky 2" --quit-after 120
    wait_until 30 events_have '"state":"auth_ok"' \
        && ok "NICK second launch reconnected" || bad "NICK second launch did not authenticate"
    wait_until 30 titles_have "Settings (Nicky 2)" \
        && ok "[WIN-3] NICK the rename retitled the app window" \
        || bad "[WIN-3] NICK the rename did not retitle: ($(window_titles | tr '\n' '|'))"
    wait_until 30 shim_name_is "WhatsApp (Nicky 2).app" \
        && ok "NICK the rename rebuilt the Dock shim" \
        || bad "NICK no rebuilt shim: $(ls -d "$dir"/*.app 2>/dev/null | tr '\n' ' ')"
    [ "$(ls -d "$dir"/*.app 2>/dev/null | wc -l | tr -d ' ')" -le "$before" ] \
        && ok "NICK no shim was left behind by the rename ($(ls "$dir" 2>/dev/null | tr '\n' ' '))" \
        || bad "NICK more shims than before: $(ls "$dir" 2>/dev/null | tr '\n' ' ')"
    stop_app

    defaults delete "$DEFAULTS_SUITE" phoneNicknames >/dev/null 2>&1
    stop_fakephone
    remove_dock_apps
    wait_until 5 no_fakephone
}


# check_settings — the Settings window's sidebar (docs/specs/settings.md):
# the SET-WIN rules for the sidebar and the SET-DEV rules for a phone's page.
# The window reports what it renders (`settings-report`, a read of the real
# view), and the rows are moved by real key events through the app's own key
# dispatch. The stored selection is forgotten before a state that asserts the
# default, and kept for the persistence check.
check_settings() {
    clean
    local ctl="$WORK-control" dump="$WORK/settings.txt" script="$WORK/settings-input.txt"
    rm -rf "$ctl"; mkdir -p "$ctl"
    dump_has() { grep -qF -- "$1" "$dump" 2>/dev/null; }
    dump_line() { grep -qF -- "$1" "$dump" 2>/dev/null; }
    dump_rows() { grep -c '^row|' "$dump" 2>/dev/null || true; }
    dump_in_use() { awk -F'|' '$1=="row" && $6=="1"' "$dump" 2>/dev/null | wc -l | tr -d ' '; }
    report_value() { sed -n "s/^$1=//p" "$dump" | head -1; }
    forget_selection() { defaults delete "$DEFAULTS_SUITE" settings.selection >/dev/null 2>&1 || true; }
    state() {
        # STATE — a preview run with Settings open; the stored selection is
        # forgotten unless KEEP is set (the persistence check).
        [ -n "${APP_PID:-}" ] && stop_app
        rm -f "$dump"
        [ -n "${KEEP:-}" ] || forget_selection
        printf 'wait 2\nopensettings\nwait 2\n' > "$script"
        launch --preview "$1" --debug-control "$ctl" --debug-input-script "$script" --quit-after 120
        wait_until 25 windows_at_least 2 || { bad "SET Settings: the window never opened"; return 1; }
        sleep 1
        control settings-report "$dump" || { bad "SET report: $CONTROL_REPLY"; return 1; }
        wait_until 10 [ -s "$dump" ] || { bad "SET the window never wrote $dump"; return 1; }
    }
    # The report after a step, without relaunching.
    reread() { rm -f "$dump"; control settings-report "$dump" >/dev/null 2>&1; sleep 0.6; }
    window_title() {
        control settings-dump "$WORK/settings-geom.txt" >/dev/null 2>&1
        sed -n 's/^title=//p' "$WORK/settings-geom.txt" | head -1
    }
    # The Settings window's real frame (SettingsProbe): origin, size, and the
    # visible frame of its screen.
    geom() { control settings-dump "$WORK/settings-geom.txt" >/dev/null 2>&1; cat "$WORK/settings-geom.txt" 2>/dev/null; }
    geom_value() { geom | sed -n "s/^$1=//p" | head -1; }
    # centre_gap — |window centre − visible frame centre| per axis, in points.
    centre_gap() {
        geom | awk -F'[=,x]' '
            $1 == "origin" { x = $2; y = $3 }
            $1 == "window" { w = $2; h = $3 }
            $1 == "visible_frame" { vx = $2; vy = $3; vw = $4; vh = $5 }
            END {
                dx = (x + w / 2) - (vx + vw / 2); if (dx < 0) dx = -dx
                dy = (y + h / 2) - (vy + vh / 2); if (dy < 0) dy = -dy
                printf "%d %d\n", dx, dy
            }'
    }
    settings_open() { control settings-dump "$WORK/settings-geom.txt" >/dev/null 2>&1; }
    settings_closed() { ! settings_open; }

    # --- 0 phones: General opens, the Phones group is empty (SET-WIN-02) ----
    # SET-WIN-09 opens from a frame this profile has never placed.
    defaults delete "$DEFAULTS_SUITE" settings.windowOrigin >/dev/null 2>&1 || true
    state devices-zero || return 1
    [ "$(report_value phones)" = "0" ] && ok "SET [SET-WIN-02] no phones: the sidebar lists none" \
        || bad "SET [SET-WIN-02] phones=$(report_value phones), wanted 0"
    [ "$(report_value selection)" = "General" ] && [ "$(report_value page)" = "general" ] \
        && ok "SET [SET-WIN-02] with no phones the window opens on General" \
        || bad "SET [SET-WIN-02] selection=$(report_value selection) page=$(report_value page)"
    [ "$(window_title)" = "General" ] && ok "SET [SET-WIN-01] the window title is the open page's name (General)" \
        || bad "SET [SET-WIN-01] title='$(window_title)'"
    dump_line "empty=No phones yet." && ok "SET [SET-WIN-02] the Phones group says No phones yet." \
        || bad "SET [SET-WIN-02] no empty sentence: $(tr '\n' '|' < "$dump" 2>/dev/null)"

    # --- where the window opens, and where it comes back to (SET-WIN-09) ----
    gap="$(centre_gap)"
    gap_x="${gap%% *}"; gap_y="${gap##* }"
    [ "${gap_x:-99}" -le 2 ] && [ "${gap_y:-99}" -le 2 ] \
        && ok "SET [SET-WIN-09] a fresh profile opens the window centred on the screen's visible frame (gap $gap_x,$gap_y pt)" \
        || bad "SET [SET-WIN-09] the window opened at $(geom_value origin) on $(geom_value visible_frame), centre gap $gap_x,$gap_y pt"
    # Moved 200 pt left and 150 pt down through Accessibility (AX axes: top-left,
    # y down), the path a tiler takes. A real ⌘W closes the window; it reopens
    # through the menu item's own action (control settings-open), because a
    # quiet run's app has no key window to send ⌘, to.
    fresh="$(geom_value origin)"
    "$CGBIN" axmove --pid "$APP_PID" --dx -200 --dy 150 --title General || true
    sleep 1
    moved="$(geom_value origin)"
    [ -n "$moved" ] && [ "$moved" != "$fresh" ] \
        && ok "SET [SET-WIN-09] the window moved (AX) from $fresh to $moved" \
        || bad "SET [SET-WIN-09] the window did not move (origin='$moved')"
    control key "cmd+w" >/dev/null 2>&1
    wait_until 10 settings_closed || bad "SET [SET-WIN-09] ⌘W did not close the Settings window"
    control settings-open >/dev/null 2>&1
    wait_until 12 settings_open || { bad "SET [SET-WIN-09] Settings did not reopen: $CONTROL_REPLY"; return 1; }
    sleep 1
    [ "$(geom_value origin)" = "$moved" ] \
        && ok "SET [SET-WIN-09] closing and reopening (⌘,) brings the window back to $moved" \
        || bad "SET [SET-WIN-09] reopened at $(geom_value origin), wanted $moved"
    KEEP=1 state devices-zero || return 1
    sleep 1
    [ "$(geom_value origin)" = "$moved" ] \
        && ok "SET [SET-WIN-09] a relaunch opens the window where it was left ($moved)" \
        || bad "SET [SET-WIN-09] relaunched at $(geom_value origin), wanted $moved"

    # Add Phone… opens the Deck's one sheet and leaves the page where it was.
    control settings-add >/dev/null 2>&1
    sleep 1
    reread
    [ "$(report_value sheet)" = "addPhone" ] && ok "SET [SET-WIN-02] Add Phone… opens the add-phone sheet" \
        || bad "SET [SET-WIN-02] sheet=$(report_value sheet)"
    [ "$(report_value selection)" = "General" ] && ok "SET [SET-WIN-02] Add Phone… does not change the page" \
        || bad "SET [SET-WIN-02] Add Phone… moved the page to $(report_value selection)"

    # --- 1 phone: it opens, and the sidebar says so (SET-WIN-03) ------------
    state devices-one || return 1
    [ "$(report_value phones)" = "1" ] && [ "$(report_value selection)" = "Galaxy S25+" ] \
        && ok "SET [SET-WIN-03] one phone: the window opens on it" \
        || bad "SET [SET-WIN-03] phones=$(report_value phones) selection=$(report_value selection)"
    dump_has "row|Galaxy S25+|SM-S936B|Connected||1|0|0" \
        && ok "SET [SET-DEV-01] the row names the phone, its model and Connected, marked In Use" \
        || bad "SET [SET-DEV-01] row: $(grep '^row|' "$dump" 2>/dev/null | tr '\n' '|')"
    [ "$(dump_in_use)" = "1" ] && ok "SET [SET-DEV-02] exactly one phone carries the in-use mark" \
        || bad "SET [SET-DEV-02] $(dump_in_use) rows carry the in-use mark"
    [ "$(report_value share)" = "1" ] && ok "SET [SET-DEV-09] sharing reads on from the stored opt-in" \
        || bad "SET [SET-DEV-09] share=$(report_value share)"
    [ "$(report_value click)" = "Open on this Mac" ] && ok "SET [SET-DEV-10] the click target reads Open on this Mac" \
        || bad "SET [SET-DEV-10] click=$(report_value click)"
    [ "$(report_value mutedCount)" = "2" ] && ok "SET [SET-DEV-11] the muted row counts two apps" \
        || bad "SET [SET-DEV-11] mutedCount=$(report_value mutedCount)"
    # Add Phone… with a phone open: the sheet, the same page.
    control settings-add >/dev/null 2>&1
    sleep 1
    reread
    [ "$(report_value sheet)" = "addPhone" ] && [ "$(report_value selection)" = "Galaxy S25+" ] \
        && ok "SET [SET-WIN-02] Add Phone… opens the sheet and keeps the phone's page" \
        || bad "SET [SET-WIN-02] sheet=$(report_value sheet) selection=$(report_value selection)"

    # --- 3 phones: ↓/↑ move the page, and each page is that phone's ---------
    state devices-three || return 1
    [ "$(report_value selection)" = "Galaxy S25+" ] && [ "$(report_value header.inUse)" = "1" ] \
        && ok "SET [SET-WIN-03] three phones: the in-use phone opens" \
        || bad "SET [SET-WIN-03] selection=$(report_value selection) inUse=$(report_value header.inUse)"
    [ "$(report_value focus)" = "sidebar" ] \
        && ok "SET [SET-WIN-08] the sidebar has the keyboard when the window opens" \
        || bad "SET [SET-WIN-08] focus=$(report_value focus)"
    [ "$(report_value title)" = "Galaxy S25+" ] && [ "$(window_title)" = "Galaxy S25+" ] \
        && ok "SET [SET-WIN-06] the phone page's title is its name" \
        || bad "SET [SET-WIN-06] report title=$(report_value title) window='$(window_title)'"

    control key down >/dev/null 2>&1
    sleep 0.6
    reread
    [ "$(report_value selection)" = "Pixel 9" ] && [ "$(report_value title)" = "Pixel 9" ] \
        && ok "SET [SET-WIN-08] ↓ opens the next phone's page (Pixel 9)" \
        || bad "SET [SET-WIN-08] ↓ selection=$(report_value selection)"
    [ "$(report_value header.state)" = "Offline" ] \
        && [ "$(report_value header.lastSeen)" = "2 hours ago" ] \
        && [ "$(report_value header.inUse)" = "0" ] \
        && [ "$(report_value header.action)" = "Use This Phone" ] \
        && ok "SET [SET-WIN-06] an offline phone's header says Offline, when it was last seen, and Use This Phone" \
        || bad "SET [SET-WIN-06] header state=$(report_value header.state) lastSeen=$(report_value header.lastSeen) action=$(report_value header.action)"
    [ "$(window_title)" = "Pixel 9" ] && ok "SET [SET-WIN-06] the window title follows the page (Pixel 9)" \
        || bad "SET [SET-WIN-06] title='$(window_title)'"

    control key down >/dev/null 2>&1
    sleep 0.6
    reread
    [ "$(report_value selection)" = "Pixel 8" ] \
        && [ "$(report_value header.state)" = "Pair again" ] \
        && [ "$(report_value header.action)" = "Pair Again…" ] \
        && ok "SET [SET-WIN-06] a keyless phone's header offers Pair Again…, not Use" \
        || bad "SET [SET-WIN-06] selection=$(report_value selection) state=$(report_value header.state) action=$(report_value header.action)"
    [ "$(report_value share)" = "0" ] && [ "$(report_value mutedCount)" = "None" ] \
        && ok "SET [SET-DEV-16] the page's own stores still show (sharing off, no muted apps)" \
        || bad "SET [SET-DEV-16] share=$(report_value share) muted=$(report_value mutedCount)"

    control key up >/dev/null 2>&1
    sleep 0.6
    reread
    [ "$(report_value selection)" = "Pixel 9" ] && ok "SET [SET-WIN-08] ↑ returns to the previous row (Pixel 9)" \
        || bad "SET [SET-WIN-08] ↑ selection=$(report_value selection)"

    # --- plain section headings: the phone's name appears once (SET-WIN-06) -
    [ "$(report_value "title.phone")" = "Phone" ] \
        && [ "$(report_value "title.notifications")" = "Notifications" ] \
        && [ "$(report_value "title.applications")" = "Applications" ] \
        && [ "$(report_value "title.screen")" = "Screen" ] \
        && [ "$(report_value "title.forget")" = "Forget" ] \
        && ok "SET [SET-WIN-06] the section headings are plain: Phone, Notifications, Applications, Screen, Forget" \
        || bad "SET [SET-WIN-06] headings: $(grep '^title\.' "$dump" | tr '\n' '|')"
    if grep '^title\.' "$dump" | grep -qE 'Galaxy|Pixel| — '; then
        bad "SET [SET-WIN-06] a section heading carries the phone's name: $(grep '^title\.' "$dump" | tr '\n' '|')"
    else
        ok "SET [SET-WIN-06] no section heading carries the phone's name"
    fi

    # --- Tab leaves the sidebar for the detail (SET-WIN-08) -----------------
    control key tab >/dev/null 2>&1
    sleep 0.6
    reread
    if [ "$(report_value focus)" != "sidebar" ] && [ -n "$(report_value focus)" ]; then
        ok "SET [SET-WIN-08] Tab moves the keyboard into the detail ($(report_value focus))"
    else
        bad "SET [SET-WIN-08] Tab left focus at '$(report_value focus)'"
    fi

    # --- ⌘, reopens the last selection (SET-WIN-04) -------------------------
    # Pixel 9 was chosen above and the selection was stored; a relaunch with the
    # same staged phones keeps it. The pin is in place before this launch so
    # the Forget check below removes a pin the app actually holds.
    local support="$HOME/Library/Application Support/Contigua-$PROFILE"
    mkdir -p "$support"
    printf '[{"deviceId":"preview-2","phoneFingerprintHex":"%s","certPem":"fixture-pin"}]' \
        "$(printf 'a%.0s' $(seq 1 64))" > "$support/pins.json"
    KEEP=1 state devices-three || return 1
    [ "$(report_value selection)" = "Pixel 9" ] && ok "SET [SET-WIN-04] the window reopens the last selection (Pixel 9)" \
        || bad "SET [SET-WIN-04] selection=$(report_value selection)"

    # --- Forget the open phone: the next one takes the page (SET-WIN-05) ----
    # Pixel 9 is still the open page; its Forget button opens the confirmation.
    control settings-forget preview-2 >/dev/null 2>&1 || bad "SET settings-forget: $CONTROL_REPLY"
    sleep 0.6
    reread
    [ "$(report_value forgetDialog)" = "Pixel 9" ] \
        && ok "SET [SET-DEV-07] Forget asks first, naming the phone (Pixel 9)" \
        || bad "SET [SET-DEV-07] the confirmation names '$(report_value forgetDialog)'"
    control key esc >/dev/null 2>&1
    sleep 0.8
    reread
    [ -z "$(report_value forgetDialog)" ] && dump_has "row|Pixel 9|" \
        && ok "SET [SET-DEV-07] Esc cancels: the phone and its pairing stay" \
        || bad "SET [SET-DEV-07] Esc left the dialog ('$(report_value forgetDialog)') or removed the phone"
    grep -q 'preview-2' "$support/pins.json" 2>/dev/null \
        && ok "SET [SET-DEV-07] Esc left the pin store untouched" \
        || bad "SET [SET-DEV-07] Esc removed the pin"
    control settings-forget preview-2 >/dev/null 2>&1
    sleep 0.8
    reread
    [ "$(report_value forgetDialog)" = "Pixel 9" ] \
        && ok "SET [SET-DEV-07] the confirmation opens again for the same phone" \
        || bad "SET [SET-DEV-07] the second confirmation names '$(report_value forgetDialog)'"
    # The destructive button is not the default: Tab moves to it, Space presses
    # it, both as real key events through the dialog's own buttons.
    control key tab >/dev/null 2>&1
    control key space >/dev/null 2>&1
    sleep 1.5
    reread
    [ -z "$(report_value forgetDialog)" ] && ! dump_has "row|Pixel 9|" \
        && ok "SET [SET-DEV-07] confirming removes the phone from the list" \
        || bad "SET [SET-DEV-07] after confirm: dialog='$(report_value forgetDialog)' row=$(grep '^row|Pixel 9' "$dump" | head -1)"
    ! grep -q 'preview-2' "$support/pins.json" 2>/dev/null \
        && ok "SET [SET-DEV-07] confirming removes its pin" \
        || bad "SET [SET-DEV-07] the pin survived the confirmation"
    [ "$(report_value selection)" = "Galaxy S25+" ] \
        && ok "SET [SET-WIN-05] forgetting the open phone selects the phone in use" \
        || bad "SET [SET-WIN-05] after forgetting Pixel 9 the page is '$(report_value selection)'"
    rm -f "$support/pins.json"

    # --- muted apps: the list, its column, order and search (SET-DEV-11) ---
    state devices-muted || return 1
    [ "$(report_value mutedOpen)" = "1" ] && ok "SET [SET-DEV-11] the muted list opens" \
        || bad "SET [SET-DEV-11] the muted list stayed closed"
    dump_has "muted|System UI|com.android.systemui|1|1" \
        && ok "SET [SET-DEV-11] a system package reads System UI with its package underneath, muted and seen" \
        || bad "SET [SET-DEV-11] system row: $(grep '^muted|System UI' "$dump" | tr '\n' '|')"
    dump_has "muted|WhatsApp||1|1" && ok "SET [SET-DEV-11] a named app shows its name only, muted and seen" \
        || bad "SET [SET-DEV-11] WhatsApp row missing"
    grep -q '^muted|.*|1|1$' "$dump" && first_muted="$(grep -n '^muted|' "$dump" | head -1 | cut -d: -f1)" || first_muted=""
    first_plain="$(grep -n '^muted|.*|0$' "$dump" | head -1 | cut -d: -f1)"
    [ -n "$first_muted" ] && [ -n "$first_plain" ] && [ "$first_muted" -lt "$first_plain" ] \
        && ok "SET [SET-DEV-11] muted apps sort first" \
        || bad "SET [SET-DEV-11] mute order: first muted=$first_muted first unmuted=$first_plain"
    control key cmd+f >/dev/null 2>&1
    control key s >/dev/null 2>&1
    control key y >/dev/null 2>&1
    control key s >/dev/null 2>&1
    sleep 0.3
    reread
    [ "$(report_value query)" = "sys" ] && [ "$(report_value focused)" = "search" ] \
        && ok "SET [SET-DEV-20] ⌘F leaves the search field focused ($(report_value query))" \
        || bad "SET [SET-DEV-20] query=$(report_value query) focus=$(report_value focused)"
    control key cmd+f >/dev/null 2>&1
    sleep 0.3
    control key c >/dev/null 2>&1
    sleep 0.4
    reread
    [ "$(report_value query)" = "c" ] \
        && ok "SET [SET-DEV-20] ⌘F selects the typed text (typing replaces it)" \
        || bad "SET [SET-DEV-20] the text was not selected (query $(report_value query))"
    control key esc >/dev/null 2>&1
    sleep 0.4
    reread
    [ "$(report_value mutedOpen)" = "0" ] && ok "SET [SET-DEV-21] Esc closes the muted list" \
        || bad "SET [SET-DEV-21] Esc left the list open"

    # --- offline: settings stay editable, nothing claims they applied ------
    state devices-offline || return 1
    dump_has "row|Galaxy S25+|SM-S936B|Offline|" && ok "SET [SET-DEV-16] the in-use phone reads Offline with last seen" \
        || bad "SET [SET-DEV-16] offline row: $(grep '^row|' "$dump" | tr '\n' '|')"
    [ "$(report_value header.state)" = "Offline" ] && [ "$(report_value header.inUse)" = "1" ] \
        && ok "SET [SET-DEV-16] its page header still reads Offline and In Use" \
        || bad "SET [SET-DEV-16] header=$(report_value header.state) inUse=$(report_value header.inUse)"
    [ "$(report_value lowBattery)" = "1" ] && ok "SET [SET-DEV-28] the low-battery warning is on by default" \
        || bad "SET [SET-DEV-28] lowBattery=$(report_value lowBattery)"
    [ "$(report_value newPhotos)" = "0" ] && ok "SET [SET-DEV-30] New photos is off by default" \
        || bad "SET [SET-DEV-30] newPhotos=$(report_value newPhotos)"
    [ "$(report_value shareChats)" = "0" ] && ok "SET [SET-DEV-31] Chats when sharing is off by default" \
        || bad "SET [SET-DEV-31] shareChats=$(report_value shareChats)"
    [ "$(report_value share)" = "0" ] && ok "SET [SET-DEV-16] its sharing switch still shows the stored off" \
        || bad "SET [SET-DEV-16] share=$(report_value share)"
    [ "$(report_value mutedCount)" = "None" ] && ok "SET [SET-DEV-12] no muted apps reads None" \
        || bad "SET [SET-DEV-12] mutedCount=$(report_value mutedCount)"

    # --- trust lost: row and header read Pair again (PAIR-34, SET-DEV-17/26) ---
    state devices-trust-lost || return 1
    [ "$(report_value selection)" = "Galaxy S25+" ] \
        && [ "$(report_value header.state)" = "Pair again" ] \
        && [ "$(report_value header.inUse)" = "1" ] \
        && ok "[SET-DEV-17] a trust-lost phone's page header reads Pair again and In Use" \
        || bad "[SET-DEV-17] selection=$(report_value selection) state=$(report_value header.state) inUse=$(report_value header.inUse)"
    [ "$(report_value header.action)" = "Pair Again…" ] \
        && ok "[PAIR-34] [SET-DEV-26] a trust-lost phone's header offers Pair Again… as its action" \
        || bad "[PAIR-34] [SET-DEV-26] header.action=$(report_value header.action)"
    dump_has "row|Galaxy S25+|SM-S936B|Pair again|" \
        && ok "[SET-DEV-17] its sidebar row reads Pair again" \
        || bad "[SET-DEV-17] row: $(grep '^row|' "$dump" | tr '\n' '|')"
    awk -F'|' '$1=="row" && $2=="Galaxy S25+" && $7=="1" && $8=="0" { found=1 } END { exit !found }' "$dump" \
        && ok "[SET-DEV-17] the row marks Pair again and does not pretend it can be used" \
        || bad "[SET-DEV-17] row flags: $(grep '^row|Galaxy S25+' "$dump" | head -1)"

    # --- missing listener access: the page says how to fix it --------------
    stop_app
    local device
    FAKE_ARGS="--notify-no-access" start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "SET no device id in the fakephone listening line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    rm -f "$dump"; forget_selection
    launch --connect "127.0.0.1:$PORT" --debug-control "$ctl" --quit-after 90
    wait_until 30 events_have '"state":"auth_ok"' || wait_until 30 events_have '"state":"paired"' \
        || { bad "SET the app never authenticated"; stop_app; stop_fakephone; return 1; }
    control settings-open || bad "SET settings-open: $CONTROL_REPLY"
    wait_until 25 windows_at_least 2 || bad "SET Settings: the window never opened"
    sleep 1
    hint_shown() {
        control settings-report "$dump" >/dev/null 2>&1
        sleep 0.5
        grep -qF 'accessHint=Allow notification access on the phone.' "$dump" 2>/dev/null
    }
    wait_until 25 hint_shown || bad "SET the no-access hint never appeared"
    [ "$(report_value share)" = "1" ] && ok "SET [SET-DEV-09] the Mac asked the phone to share" \
        || bad "SET [SET-DEV-09] share=$(report_value share)"
    [ "$(report_value accessHint)" = "Allow notification access on the phone." ] \
        && ok "SET [SET-DEV-09] the page says \"Allow notification access on the phone.\" under the switch" \
        || bad "SET [SET-DEV-09] accessHint=$(report_value accessHint)"
    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    FAKE_ARGS=""
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# --- Open Current App on Mac (docs/ROADMAP.md #9, docs/design/handoff.md) -----------

# check_handoff — the --continue-on-mac hook runs the menu command (the same
# ConnectionController.continueOnMac the ⌘⇧C/menu items call) once the session
# is ready. The fakephone stages the three phone answers: the foreground app
# moved to the new display (default), relaunched fresh (the move was refused),
# and nothing continuable (the foreground is the home screen/SystemUI). The
# moved and fresh answers open a window titled with the app the phone reports
# ("Settings (FakePhone)") and stream video; nothing opens nothing but a notice.
check_handoff() {
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --continue-on-mac --quit-after 30

    wait_until 30 events_have '"t":"task.continue"' \
        && ok "[SHARE-10] HO the Mac sent task.continue" || bad "[SHARE-10] HO no task.continue reached the phone"
    local ho_want="$((900 * RUN_SCALE))x$((600 * RUN_SCALE))"
    wait_until 5 [ "$(rx_size task.continue)" = "$ho_want" ] \
        && ok "[WIN-5] HO the handoff window asked for its 900x600 pt stream ($ho_want)" \
        || bad "[WIN-5] HO task.continue asked for $(rx_size task.continue), not $ho_want"
    wait_until 30 events_have '"ev":"task.continue","stream":1,"mode":"moved"' \
        && ok "[SHARE-10] HO the phone moved the foreground app (started=moved)" \
        || bad "[SHARE-10] HO no moved answer: $(tail -2 "$WORK/events.jsonl" | tr '\n' ' ')"
    wait_until 30 events_have '"ev":"video","stream":1,' \
        || bad "[SHARE-10] HO no video for the continued app"
    wait_until 15 windows_at_least 2 \
        && ok "[SHARE-10] HO a window opened for the continued app ($(windows | wc -l | tr -d ' ') windows)" \
        || bad "[SHARE-10] HO no window opened"
    wait_until 15 titles_have "Settings (FakePhone)" \
        && ok "[SHARE-10] HO the window is titled \"Settings (FakePhone)\" (the app the phone reports)" \
        || bad "[SHARE-10] HO no titled window: $(window_titles "$APP_PID" | tr '\n' '|')"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # The move was refused: the phone still opens the stream and says so
    # (window.opened started="fresh"); the Mac opens the window all the same.
    clean
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --events "$WORK/events.jsonl" --state "$WORK/state.json" \
        --handoff-mode fresh > "$WORK/fake.log" 2>&1 &
    FAKE_PID=$!
    for _ in $(seq 1 40); do grep -q "listening" "$WORK/fake.log" && break; sleep 0.25; done
    grep -q "listening" "$WORK/fake.log" || { bad "HO fresh: fakephone did not start"; return 1; }
    launch --connect "127.0.0.1:$PORT" --continue-on-mac --quit-after 30
    wait_until 30 events_have '"t":"task.continue"' || bad "HO fresh: no task.continue"
    wait_until 30 events_have '"ev":"task.continue","stream":1,"mode":"fresh"' \
        && ok "[SHARE-10] HO fresh: the phone answered that it relaunched the app" \
        || bad "[SHARE-10] HO fresh: no fresh answer"
    wait_until 30 events_have '"ev":"video","stream":1,' \
        && ok "[SHARE-10] HO fresh: the app still streams into its window" || bad "[SHARE-10] HO fresh: no video"
    wait_until 15 titles_have "Settings (FakePhone)" \
        && ok "[SHARE-10] HO fresh: the window is titled after the relaunched app" \
        || bad "[SHARE-10] HO fresh: no titled window"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # Nothing continuable: no window after the notice, only the short notice
    # on the Mac. The pairing sheet keeps window counts unstable, so the phone
    # side (no display, refusal answer) and the missing title are the evidence.
    clean
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --events "$WORK/events.jsonl" --state "$WORK/state.json" \
        --handoff-mode nothing > "$WORK/fake.log" 2>&1 &
    FAKE_PID=$!
    for _ in $(seq 1 40); do grep -q "listening" "$WORK/fake.log" && break; sleep 0.25; done
    grep -q "listening" "$WORK/fake.log" || { bad "HO nothing: fakephone did not start"; return 1; }
    launch --connect "127.0.0.1:$PORT" --continue-on-mac --quit-after 30
    wait_until 30 events_have '"t":"task.continue"' \
        && ok "[SHARE-10] HO nothing: the command still reaches the phone" || bad "[SHARE-10] HO nothing: no task.continue"
    wait_until 30 events_have '"ev":"task.continue","stream":1,"mode":"nothing"' \
        && ok "[SHARE-10] HO nothing: the phone refused (nothing continuable in the foreground)" \
        || bad "[SHARE-10] HO nothing: the phone did not refuse"
    ! events_have '"ev":"video"' \
        && ok "[SHARE-10] HO nothing: no video, the phone opened no display" \
        || bad "[SHARE-10] HO nothing: video streamed for a refused handoff"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}
