# shellcheck shell=bash
# e2e/dock.sh — Dock apps and application shortcuts: dock, shortcuts.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- Dock apps (docs/design/dock.md) --------------------------------------

# dock_shim_ready — the first built bundle is complete: icon written and signed
# (the directory appears while the build is still writing into it).
dock_shim_ready() {
    local shim
    shim="$(ls -d "$(dock_dir)"/*.app 2>/dev/null | head -1)"
    [ -n "$shim" ] && [ -s "$shim/Contents/Resources/AppIcon.icns" ] \
        && codesign --verify --strict "$shim" 2>/dev/null
}

# window_close_count — window.close messages the fakephone has received (the
# app sends one when a person closes a stream window).
window_close_count() { awk '/"ev":"rx"/ && /"t":"window.close"/ {n++} END {print n+0}' "$WORK/events.jsonl"; }

# icon_pixel <png> <x> <y> — "R G B A" of one pixel of a rendered icon.
icon_pixel() {
    ffmpeg -v error -i "$1" -vf "crop=1:1:$2:$3" -f rawvideo -pix_fmt rgba - 2>/dev/null \
        | od -An -tu1 | tr -s ' ' | sed 's/^ //;s/ $//'
}

# near <pixel> <r> <g> <b> <tolerance> — the pixel's RGB is within tolerance.
near() {
    echo "$1" | awk -v r="$2" -v g="$3" -v b="$4" -v t="$5" '{
        dr = $1 - r; dg = $2 - g; db = $3 - b
        exit !((dr * dr + dg * dg + db * db) <= t * t)
    }'
}


# stream_after_close <stream> — what the fakephone received for that stream
# after the Mac's window.close for it, as the message types in arrival order
# ("none" when nothing). The phone forgets a stream at its close, so anything
# the Mac still sends for it comes back `error no_stream` (WIN-38).
stream_after_close() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
stream = int(sys.argv[2])
closed = False
late = []
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if event.get("ev") == "rx" and msg.get("t") == "window.close" and msg.get("stream") == stream:
        closed = True
        continue
    if not closed:
        continue
    if event.get("ev") == "rx" and msg.get("stream") == stream:
        late.append(str(msg.get("t")))
    elif event.get("ev") == "input" and event.get("stream") == stream:
        late.append("input:" + str(event.get("kind")))
print(",".join(late) if late else "none")
PY
}

# Read the whole dump first: under pipefail, `grep -q` closing the pipe early fails the pipeline.
registered_in_ls() { local dump; dump="$("$LSREGISTER" -dump 2>/dev/null)"; grep -qF -- "$1" <<< "$dump"; }

# check_dock — K3: the app creates a Dock app for a fakephone app in a temp folder;
# `open` on it -> window.open for that package and a window; quitting the shim -> the
# window closes; a second run with --dock-remove -> the bundle is gone and unregistered.
# And the automatic identity (docs/design/dock.md §Lifecycle): an app window the app
# opens itself makes the shim exist and run while the window is open and brings it
# down with the window; with the setting off nothing is created and "Add to Dock"
# still works; turning the setting off stops a running automatic shim (its window
# stays) but leaves a hand-added one running.
check_dock() {
    clean
    local dir pkg="com.whatsapp" shim id
    dir="$(dock_dir)"
    remove_dock_apps
    mkdir -p "$dir"
    start_fake || return 1
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" \
        --debug-control "$WORK-control" --quit-after 120
    shim_made() { ls -d "$dir"/*.app >/dev/null 2>&1; }
    wait_until 30 shim_made || { bad "DOCK no Dock app created in $dir"; stop_app; stop_fakephone; return 1; }
    shim="$(ls -d "$dir"/*.app | head -1)"
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$shim/Contents/Info.plist" 2>/dev/null)"
    [ "$(basename "$shim")" = "WhatsApp (FakePhone).app" ] && [ "$id" = "app.contigua.dock.$PROFILE.$(/usr/libexec/PlistBuddy -c 'Print :PDDeviceId' "$shim/Contents/Info.plist").com-whatsapp" ] \
        && ok "DOCK created $(basename "$shim") ($id)" || bad "DOCK unexpected bundle $(basename "$shim") ($id)"
    wait_until 15 dock_shim_ready
    [ -s "$shim/Contents/Resources/AppIcon.icns" ] && codesign --verify --strict "$shim" 2>/dev/null \
        && ok "DOCK has AppIcon.icns from the phone's icon and is signed" || bad "DOCK no icon or bad signature"
    wait_until 10 registered_in_ls "$id" && ok "DOCK registered with LaunchServices" || bad "DOCK not registered with LaunchServices"

    local before
    before="$(windows | wc -l | tr -d ' ')"
    open_quiet "$shim"
    wait_until 20 window_rx window.open "$pkg" \
        && ok "DOCK open -> fakephone got window.open for $pkg" || bad "DOCK no window.open for $pkg"
    wait_until 15 windows_at_least $((before + 1)) \
        && ok "DOCK the app window appeared ($(windows | wc -l | tr -d ' ') windows)" || bad "DOCK no new window"
    wait_until 5 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "DOCK the shim runs as its own app (pid $(dock_shim_pids | tr '\n' ' '))" || bad "DOCK the shim is not running"

    # The shim launched again (Launchpad, Spotlight, a Dock click) raises the
    # window it stands for instead of relaunching the app on the phone.
    local dock_opens dock_wins
    dock_opens="$(count_events '"t":"window.open"' | head -1)"
    dock_wins="$(windows | wc -l | tr -d ' ')"
    open_quiet "$shim"
    sleep 3
    [ "$(count_events '"t":"window.open"' | head -1)" = "$dock_opens" ] \
        && ok "[WIN-2] DOCK a second shim launch sent no window.open (still $dock_opens)" \
        || bad "[WIN-2] DOCK the shim relaunched the app on the phone"
    [ "$(windows | wc -l | tr -d ' ')" = "$dock_wins" ] \
        && ok "[WIN-2] DOCK the second shim launch raised the one window" \
        || bad "[WIN-2] DOCK the shim made a second window"
    control keywindow "$WORK/keywindow.txt" >/dev/null 2>&1 || true
    [ "$(sed -n 2p "$WORK/keywindow.txt" 2>/dev/null)" = "WhatsApp (FakePhone)" ] \
        && ok "[WIN-2] DOCK the raised window is key and front" \
        || bad "[WIN-2] DOCK the shim did not raise the window ($(tr '\n' '|' < "$WORK/keywindow.txt" 2>/dev/null))"

    kill $(dock_shim_pids) >/dev/null 2>&1
    wait_until 15 window_rx window.close \
        && ok "DOCK quitting the shim -> window.close" || bad "DOCK quitting the shim did not close the window"
    wait_until 10 eval '[ "$(windows | wc -l | tr -d " ")" -le "$before" ]' \
        && ok "DOCK the window is gone" || bad "DOCK the window is still open"
    stop_app
    remove_dock_apps

    # Automatic identity (default on): a window the app opens itself builds and
    # launches its shim, and the shim exits when the window closes.
    local auto_opens auto_closes
    auto_opens="$(window_open_count "$pkg")"
    auto_closes="$(window_close_count)"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" --close-stream 1:20 --quit-after 60
    wait_until 30 eval '[ "$(window_open_count "$pkg")" -gt "$auto_opens" ]' \
        && ok "DOCK auto: window.open arrived for $pkg" || bad "DOCK auto: no window.open for $pkg"
    wait_until 30 shim_made \
        && ok "DOCK auto: the window's Dock app was created ($(ls "$dir" | head -1))" \
        || bad "DOCK auto: no Dock app was created in $dir"
    wait_until 10 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "DOCK auto: the shim runs for the window (pid $(dock_shim_pids | tr '\n' ' '))" \
        || bad "DOCK auto: the shim is not running"
    # The close timer counts from the app becoming ready, so wait for the close
    # itself before judging the shim: a loaded Mac can run that timer seconds
    # late, and the exit has to be measured from the close.
    wait_until 30 eval '[ "$(window_close_count)" -gt "$auto_closes" ]' \
        && ok "DOCK auto: the window closed" || bad "DOCK auto: the window never closed"
    wait_until 20 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "DOCK auto: closing the window made the shim exit" || bad "DOCK auto: the shim outlives the window"
    stop_app
    wait_until 5 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "DOCK auto: quitting the app leaves no shim behind" || bad "DOCK auto: a shim survived the app"
    remove_dock_apps

    # A slow shim registers its observers after the host bound it
    # (--dock-debug-listen-delay, written into the bundle as PDListenDelay). The
    # bind's one `opened` is gone by then, so the shim must say it is listening
    # and be answered (docs/design/dock.md §Launch → window). While that answer
    # was lost, the shim quit at 30 s and closed the window with it.
    local ack_opens ack_closes ack_windows ack_started ack_pid ack_dump ack_ms
    ack_opens="$(window_open_count "$pkg")"
    ack_closes="$(window_close_count)"
    ack_started="$(date +%s)"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" \
        --dock-debug-listen-delay 2 --quit-after 60
    wait_until 30 eval '[ "$(window_open_count "$pkg")" -gt "$ack_opens" ]' \
        && ok "[DOCK-17] dock ack: window.open arrived for $pkg" \
        || { bad "[DOCK-17] dock ack: no window.open for $pkg"; stop_app; stop_fakephone; return 1; }
    wait_until 30 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "[DOCK-17] dock ack: the late-listening shim runs" \
        || { bad "[DOCK-17] dock ack: the shim never ran"; stop_app; stop_fakephone; return 1; }
    ack_pid="$(dock_shim_pids | head -1)"
    ack_windows="$(windows | wc -l | tr -d ' ')"
    while [ $(( $(date +%s) - ack_started )) -lt 40 ]; do sleep 1; done
    if [ -n "$ack_pid" ] && kill -0 "$ack_pid" 2>/dev/null; then
        ok "[DOCK-17] dock ack: the shim is alive 40 s after launch (pid $ack_pid)"
    else
        bad "[DOCK-17] dock ack: the shim quit before 40 s (pid ${ack_pid:-none}; launched at $ack_started, checked at $(date +%s))"
    fi
    [ "$(window_close_count)" = "$ack_closes" ] \
        && ok "[DOCK-17] dock ack: the window is still open at 40 s" \
        || bad "[DOCK-17] dock ack: the window closed at $(date +%s) (launched at $ack_started, $(( $(window_close_count) - ack_closes )) window.close sent)"
    [ "$(windows | wc -l | tr -d ' ')" -ge "$ack_windows" ] \
        && ok "[DOCK-17] dock ack: the app still has its window" \
        || bad "[DOCK-17] dock ack: a window disappeared ($ack_windows -> $(windows | wc -l | tr -d ' '))"
    # Read the whole dump first: under pipefail, grep -q closing the pipe early fails the pipeline.
    ack_dump="$(log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "app"' 2>/dev/null)"
    if [ -n "$ack_pid" ] && grep -qF "dock: shim $ack_pid quit; closing stream" <<< "$ack_dump"; then
        bad "[DOCK-17] dock ack: the host closed the shim's stream (shim $ack_pid quit)"
        grep -F "dock: shim $ack_pid quit; closing stream" <<< "$ack_dump" | tail -1 | sed 's/^/  /'
    else
        ok "[DOCK-17] dock ack: no 'shim quit; closing stream' for it"
    fi
    # The handshake lands at once: the shim logs how long after listening it was bound.
    ack_dump="$(log show --last 3m --info --predicate 'process == "ContiguaShim"' 2>/dev/null)"
    ack_ms="$(grep -oE "dock shim $ack_pid bound, [0-9]+ ms after listening" <<< "$ack_dump" \
        | head -1 | grep -oE '[0-9]+ ms' | tr -dc '0-9')"
    if [ -n "$ack_ms" ] && [ "$ack_ms" -le 1500 ]; then
        ok "[DOCK-17] dock ack: bound $ack_ms ms after listening"
    else
        bad "[DOCK-17] dock ack: no bind within 1.5 s of listening (${ack_ms:-no log line})"
    fi
    stop_app
    remove_dock_apps

    # A bound shim outlived a killed app (ISS-6, DOCK-19): the shim watches the
    # host's process and quits when it ends, so no icon stays in the Dock until
    # the person quits it. SIGTERM is the check; a force quit takes the same
    # didTerminateApplication road.
    local term_opens term_pid term_started
    term_opens="$(window_open_count "$pkg")"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" --quit-after 60
    wait_until 30 shim_made \
        || { bad "[DOCK-19] dock term: no Dock app created"; stop_app; stop_fakephone; return 1; }
    shim="$(ls -d "$dir"/*.app | head -1)"
    wait_until 15 dock_shim_ready \
        || { bad "[DOCK-19] dock term: the bundle never finished"; stop_app; stop_fakephone; return 1; }
    open_quiet "$shim"
    wait_until 20 eval '[ "$(window_open_count "$pkg")" -gt "$term_opens" ]' \
        || { bad "[DOCK-19] dock term: no window.open for $pkg"; stop_app; stop_fakephone; return 1; }
    wait_until 15 eval '[ -n "$(dock_shim_pids)" ]' \
        || { bad "[DOCK-19] dock term: the shim never ran"; stop_app; stop_fakephone; return 1; }
    term_pid="$(dock_shim_pids | head -1)"
    shim_gone() { ! kill -0 "$1" 2>/dev/null; }
    sleep 1
    term_started="$(path_now)"
    kill -TERM "$APP_PID" >/dev/null 2>&1
    if wait_until 3 shim_gone "$term_pid"; then
        local term_dt
        term_dt="$(python3 -c "print('%.2f' % ($(path_now) - float('$term_started')))")"
        ok "[DOCK-19] dock term: the bound shim quit ${term_dt}s after the app was killed (pid $term_pid)"
    else
        bad "[DOCK-19] dock term: the shim outlived the killed app (pid $term_pid)"
    fi
    wait "$APP_PID" 2>/dev/null
    remove_dock_apps

    # A shim bundle from an older Contigua carries an older executable, which
    # still loses the bind's answer. The next app list replaces it while its
    # shim is not running (docs/design/dock.md §Lifecycle). The installed copy
    # is re-signed per bundle, so the bundle records the source shim's hash.
    local refresh_shim="$dir/WhatsApp (FakePhone).app" refresh_pids refresh_hash
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" --quit-after 60
    # Wait for the whole bundle: stopping the app between the executable copy
    # and the plist would age a half-built bundle.
    wait_until 30 eval '[ -s "$refresh_shim/Contents/Resources/AppIcon.icns" ] && /usr/libexec/PlistBuddy -c "Print :PDShimHash" "$refresh_shim/Contents/Info.plist" >/dev/null 2>&1' \
        || { bad "[DOCK-18] dock refresh: no complete shim to age"; stop_app; stop_fakephone; return 1; }
    stop_app
    refresh_pids="$(dock_shim_pids)"
    [ -n "$refresh_pids" ] && kill $refresh_pids >/dev/null 2>&1
    refresh_hash="$(shasum -a 256 "$E2E_BUNDLE/Contents/MacOS/ContiguaShim" | awk '{print $1}')"
    [ -n "$refresh_hash" ] \
        || { bad "[DOCK-18] dock refresh: no shim executable in the e2e bundle"; stop_app; stop_fakephone; return 1; }
    /usr/libexec/PlistBuddy -c 'Delete :PDShimHash' "$refresh_shim/Contents/Info.plist" >/dev/null 2>&1
    printf 'old shim' > "$refresh_shim/Contents/MacOS/ContiguaShim"
    [ "$(stat -f%z "$refresh_shim/Contents/MacOS/ContiguaShim" 2>/dev/null)" = "8" ] \
        && ok "[DOCK-18] dock refresh: aged the bundle (no shim hash, old executable)" \
        || bad "[DOCK-18] dock refresh: could not age the bundle (hash $(/usr/libexec/PlistBuddy -c 'Print :PDShimHash' "$refresh_shim/Contents/Info.plist" 2>/dev/null))"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --quit-after 40
    wait_until 30 eval '[ -n "$refresh_hash" ] && [ "$(/usr/libexec/PlistBuddy -c "Print :PDShimHash" "$refresh_shim/Contents/Info.plist" 2>/dev/null)" = "$refresh_hash" ]' \
        && ok "[DOCK-18] dock refresh: an older bundle was rebuilt with this build's shim" \
        || bad "[DOCK-18] dock refresh: the old bundle was not rebuilt (hash $(/usr/libexec/PlistBuddy -c 'Print :PDShimHash' "$refresh_shim/Contents/Info.plist" 2>/dev/null))"
    [ -x "$refresh_shim/Contents/MacOS/ContiguaShim" ] \
        && [ "$(stat -f%z "$refresh_shim/Contents/MacOS/ContiguaShim" 2>/dev/null)" -gt 1000 ] \
        && ok "[DOCK-18] dock refresh: the replaced executable is this build's" \
        || bad "[DOCK-18] dock refresh: the executable was not replaced ($(stat -f%z "$refresh_shim/Contents/MacOS/ContiguaShim" 2>/dev/null) bytes)"
    stop_app
    remove_dock_apps

    # The race, made deterministic (reviewer 10-30): a window that closes before
    # its identity finishes launching. The pending work is dropped, so no shim is
    # ever built for a stream that is gone (docs/design/dock.md §Lifecycle).
    local race_opens race_closes
    race_opens="$(window_open_count "$pkg")"
    race_closes="$(window_close_count)"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" --close-stream 1:3 \
        --dock-launch-delay 6 --quit-after 40
    wait_until 30 eval '[ "$(window_open_count "$pkg")" -gt "$race_opens" ]' \
        && ok "DOCK auto race: window.open arrived for $pkg" \
        || { bad "DOCK auto race: no window.open for $pkg"; stop_app; stop_fakephone; return 1; }
    wait_until 15 eval '[ "$(window_close_count)" -gt "$race_closes" ]' \
        && ok "DOCK auto race: the window closed before its identity launched" \
        || bad "DOCK auto race: the window never closed"
    sleep 8
    [ -z "$(dock_shim_pids)" ] \
        && ok "DOCK auto race: no shim was built for the closed stream" \
        || bad "DOCK auto race: a shim was built for a window that was gone"
    [ "$(window_open_count "$pkg")" = "$((race_opens + 1))" ] \
        && ok "DOCK auto race: no window came back with it" \
        || bad "DOCK auto race: a late launch brought its window back"
    stop_app
    wait_until 5 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "DOCK auto race: quitting the app leaves no shim behind" || bad "DOCK auto race: a shim survived the app"
    remove_dock_apps

    # The same race with the launch already in flight: the pid that lands after
    # its window closed is quit at once and logged, never bound.
    race_opens="$(window_open_count "$pkg")"
    race_closes="$(window_close_count)"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" --close-stream 1:3 \
        --dock-bind-delay 7 --quit-after 40
    wait_until 30 eval '[ "$(window_open_count "$pkg")" -gt "$race_opens" ]' \
        && ok "DOCK auto race: window.open arrived for $pkg (late launch)" \
        || { bad "DOCK auto race: no window.open for $pkg (late launch)"; stop_app; stop_fakephone; return 1; }
    wait_until 15 eval '[ "$(window_close_count)" -gt "$race_closes" ]' \
        && ok "DOCK auto race: the window closed while the launch was in flight" \
        || bad "DOCK auto race: the window never closed (late launch)"
    sleep 9
    [ -z "$(dock_shim_pids)" ] \
        && ok "DOCK auto race: a launch landing after its window closed is quit, not bound" \
        || bad "DOCK auto race: a shim outlived the window it was launched for"
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "app"' 2>/dev/null \
        | grep -q "dock auto: late launch for closed stream 1" \
        && ok "DOCK auto race: the late launch was logged as a decision" \
        || bad "DOCK auto race: no 'late launch for closed stream' line"
    stop_app
    remove_dock_apps

    # A launch still in flight when the app quits: the shim it started is stopped
    # with the app, so the second assertion holds for a launch at quit too.
    race_opens="$(window_open_count "$pkg")"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" \
        --dock-bind-delay 20 --quit-after 6
    wait_until 30 eval '[ "$(window_open_count "$pkg")" -gt "$race_opens" ]' \
        && ok "DOCK auto race: window.open arrived for $pkg (quit)" \
        || { bad "DOCK auto race: no window.open for $pkg (quit)"; stop_app; stop_fakephone; return 1; }
    wait_until 15 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "DOCK auto race: the shim runs while its launch callback has not landed" \
        || bad "DOCK auto race: the shim never started"
    wait_until 15 eval '[ -z "$(e2e_app_pids)" ]' \
        || { bad "DOCK auto race: the app did not quit"; stop_app; stop_fakephone; return 1; }
    wait_until 5 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "DOCK auto race: quitting the app stops a shim it launched but never bound" \
        || bad "DOCK auto race: a shim it launched but never bound survived the app"
    remove_dock_apps


    # Turning the setting off while an automatic identity runs: the shim stops,
    # the window stays (the identity was only the Dock tile), and nothing
    # re-identifies the window while the setting is off.
    printf 'wait 25\ndockapps off\n' > "$WORK/dock-off-script.txt"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" \
        --debug-input-script "$WORK/dock-off-script.txt" --quit-after 80
    wait_until 30 window_rx window.open "$pkg" \
        && ok "DOCK toggle: window.open arrived for $pkg" \
        || { bad "DOCK toggle: no window.open for $pkg"; stop_app; stop_fakephone; return 1; }
    wait_until 30 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "DOCK toggle: the automatic shim runs while the setting is on" \
        || bad "DOCK toggle: the shim never ran"
    local kept
    kept="$(windows | wc -l | tr -d ' ')"
    wait_until 30 eval '[ "$(defaults read "$DEFAULTS_SUITE" showAppsInDock 2>/dev/null)" = "0" ]' \
        && ok "DOCK toggle: the setting is off" || bad "DOCK toggle: the setting never turned off"
    wait_until 20 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "DOCK toggle: the running automatic shim quit" || bad "DOCK toggle: the shim kept running"
    wait_until 10 eval '[ "$(windows | wc -l | tr -d " ")" -ge "$kept" ]' \
        && ok "DOCK toggle: the window stayed open" || bad "DOCK toggle: the window closed with the shim"
    sleep 5
    [ -z "$(dock_shim_pids)" ] \
        && ok "DOCK toggle: no identity comes back while the setting is off" \
        || bad "DOCK toggle: an identity started while the setting was off"
    stop_app
    # The next phase waits for a bundle to appear; a leftover one would satisfy
    # that wait at once and its shim would be the one opened and (replaced by
    # the app's own --dock-add) stopped.
    remove_dock_apps

    # Pinned (Add to Dock) identities follow the existing rule: turning the
    # setting off leaves them running with their window.
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" \
        --debug-input-script "$WORK/dock-off-script.txt" --quit-after 80
    wait_until 30 shim_made \
        || { bad "DOCK pinned: no Dock app in $dir"; stop_app; stop_fakephone; return 1; }
    shim="$(ls -d "$dir"/*.app | head -1)"
    open_quiet "$shim"
    wait_until 20 window_rx window.open "$pkg" \
        && ok "DOCK pinned: the shim opened its window" || bad "DOCK pinned: no window.open for $pkg"
    wait_until 20 eval '[ -n "$(dock_shim_pids)" ]' \
        && ok "DOCK pinned: the shim runs" || bad "DOCK pinned: the shim is not running"
    wait_until 30 eval '[ "$(defaults read "$DEFAULTS_SUITE" showAppsInDock 2>/dev/null)" = "0" ]' \
        && ok "DOCK pinned: the setting turned off" || bad "DOCK pinned: the setting never turned off"
    sleep 5
    [ -n "$(dock_shim_pids)" ] \
        && ok "DOCK pinned: the hand-added shim keeps running" \
        || bad "DOCK pinned: the setting stopped a hand-added shim"
    wait_until 5 windows_at_least 1 \
        && ok "DOCK pinned: its window is still open" || bad "DOCK pinned: the window is gone"
    stop_app
    remove_dock_apps

    # Setting off: the window opens, nothing is created.
    defaults write "$DEFAULTS_SUITE" showAppsInDock -bool NO
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$pkg" --quit-after 25
    wait_until 20 window_rx window.open "$pkg" \
        && ok "DOCK off: window.open arrived for $pkg" || { bad "DOCK off: no window.open"; stop_app; stop_fakephone; return 1; }
    sleep 15
    [ -n "$(ls -d "$dir"/*.app 2>/dev/null)" ] \
        && bad "DOCK off: a Dock app was created anyway" \
        || ok "DOCK off: no Dock app is created automatically"
    stop_app

    # ... but the menu command keeps working.
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$pkg" --quit-after 60
    wait_until 30 shim_made && ok "DOCK off: Add to Dock still works" || bad "DOCK off: Add to Dock no longer works"
    stop_app

    # Removing by hand: --dock-remove unregisters and deletes the bundle.
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-remove "$pkg" --quit-after 60
    wait_until 30 eval '! shim_made' && ok "DOCK --dock-remove deleted the bundle" || bad "DOCK the bundle is still there"
    wait_until 10 eval '! registered_in_ls "$id"' \
        && ok "DOCK unregistered from LaunchServices" || bad "DOCK still registered with LaunchServices"
    stop_app
    defaults delete "$DEFAULTS_SUITE" showAppsInDock >/dev/null 2>&1
    remove_dock_apps

    # Icons (docs/design/dock.md §Icons): an adaptive app's shim carries one
    # 1024 px render in the macOS grid — PDIconVersion, clear corners, the bg
    # colour at the centre and the fg just off it — not a 96 px upscale.
    local adaptive="com.android.chrome" chrome version big corner centre inside
    chrome="$dir/Chrome (FakePhone).app"
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "$adaptive" --quit-after 60
    wait_until 30 eval '[ -d "$chrome" ]' \
        || { bad "DOCK icon: no shim for $adaptive"; stop_app; stop_fakephone; return 1; }
    # The bundle's folder exists a moment before its .icns is written (the
    # same gap the flat icons below wait out): stopping the app here would
    # leave the shim iconless and fail a check the app never finished.
    wait_until 30 eval '[ -f "$chrome/Contents/Resources/AppIcon.icns" ]'
    stop_app
    version="$(/usr/libexec/PlistBuddy -c 'Print :PDIconVersion' "$chrome/Contents/Info.plist" 2>/dev/null)"
    case "$version" in
        ''|*[!0-9]*) bad "DOCK icon: no PDIconVersion in the shim" ;;
        *) [ "$version" -ge 1 ] && ok "DOCK icon: PDIconVersion $version" \
               || bad "DOCK icon: PDIconVersion is $version" ;;
    esac
    if [ ! -f "$chrome/Contents/Resources/AppIcon.icns" ]; then
        bad "DOCK icon: the shim has no AppIcon.icns ($(ls "$chrome/Contents/Resources" 2>/dev/null | tr '\n' ' '))"
    else
        # sips renders the largest representation of the .icns, so its pixel
        # side is the top size the bundle carries.
        big="$WORK/shim-icon.png"
        sips -s format png "$chrome/Contents/Resources/AppIcon.icns" --out "$big" >/dev/null 2>&1
        local side
        side="$(sips -g pixelWidth "$big" 2>/dev/null | awk '/pixelWidth/ {print $2}')"
        [ "$side" = "1024" ] \
            && ok "DOCK icon: the .icns's largest image is 1024 px" \
            || bad "DOCK icon: the .icns's largest image is ${side:-none} px"
        if [ "$side" = "1024" ]; then
            corner="$(icon_pixel "$big" 2 2)"
            centre="$(icon_pixel "$big" 512 512)"
            inside="$(icon_pixel "$big" 256 512)"
            if [ "$(echo "$corner" | awk '{print $4}')" = "0" ]; then
                ok "DOCK icon: the canvas corners are transparent"
            else
                bad "DOCK icon: a corner pixel is not transparent ($corner)"
            fi
            near "$centre" 255 255 255 4 \
                && ok "DOCK icon: the centre is the phone's bg colour ($centre)" \
                || bad "DOCK icon: the centre is not the bg colour ($centre)"
            near "$inside" 51 144 236 12 \
                && ok "DOCK icon: the fg layer is drawn on top ($inside)" \
                || bad "DOCK icon: the fg layer is missing ($inside)"
        fi
    fi

    # A shim from an older renderer is rebuilt the next time it is followed,
    # and LaunchServices re-reads it so the Dock shows the new icon.
    /usr/libexec/PlistBuddy -c 'Set :PDIconVersion 0' "$chrome/Contents/Info.plist" 2>/dev/null
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --open "$adaptive" --close-stream 1:12 --quit-after 45
    wait_until 40 eval '[ "$(/usr/libexec/PlistBuddy -c "Print :PDIconVersion" "$chrome/Contents/Info.plist" 2>/dev/null)" -ge 1 ] 2>/dev/null' \
        && ok "DOCK icon: an old-version shim was rebuilt" \
        || bad "DOCK icon: the old-version shim was not rebuilt"

    # A flat-only app's shim carries the same renderer (docs/design/dock.md
    # §Icons), drawn from the Dock's own 864 px flat: the rounded square covers
    # its tile and the disc keeps its white plate.
    local cover_app="$dir/Camera (FakePhone).app" plate_app="$dir/Gallery (FakePhone).app" flat_edge
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "com.android.camera2" --quit-after 90
    # The phone answers one session at a time; a busy one is retried with a
    # backoff, so this can take a while on a loaded host. Wait for the icon
    # itself, not the bundle's folder: the bundle exists a moment before its
    # .icns is written, and stopping the app in that gap leaves it iconless.
    wait_until 60 eval '[ -f "$cover_app/Contents/Resources/AppIcon.icns" ]' \
        || { bad "DOCK icon: no shim icon for the covering flat icon"; stop_app; stop_fakephone; return 1; }
    stop_app
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --dock-add "com.android.gallery3d" --quit-after 90
    wait_until 60 eval '[ -f "$plate_app/Contents/Resources/AppIcon.icns" ]' \
        || { bad "DOCK icon: no shim icon for the plating flat icon"; stop_app; stop_fakephone; return 1; }
    stop_app
    if [ -f "$cover_app/Contents/Resources/AppIcon.icns" ] \
        && [ -f "$plate_app/Contents/Resources/AppIcon.icns" ]; then
        sips -s format png "$cover_app/Contents/Resources/AppIcon.icns" \
            --out "$WORK/shim-cover.png" >/dev/null 2>&1
        sips -s format png "$plate_app/Contents/Resources/AppIcon.icns" \
            --out "$WORK/shim-plate.png" >/dev/null 2>&1
        flat_edge="$(icon_pixel "$WORK/shim-cover.png" 120 512)"
        near "$flat_edge" 0 128 96 8 \
            && ok "DOCK icon: a flat square covers its tile ($flat_edge)" \
            || bad "DOCK icon: the flat square did not cover ($flat_edge)"
        flat_edge="$(icon_pixel "$WORK/shim-plate.png" 120 512)"
        near "$flat_edge" 255 255 255 4 \
            && ok "DOCK icon: a flat disc keeps its white plate ($flat_edge)" \
            || bad "DOCK icon: the flat disc's plate is not white ($flat_edge)"
        flat_edge="$(icon_pixel "$WORK/shim-plate.png" 512 512)"
        near "$flat_edge" 200 60 60 8 \
            && ok "DOCK icon: the disc's own colour is inside the plate ($flat_edge)" \
            || bad "DOCK icon: the disc is not drawn ($flat_edge)"
    else
        bad "DOCK icon: a flat app's shim has no AppIcon.icns"
    fi
    remove_dock_apps

    # A visible run (the VM) records what the person sees: the Dock with a
    # phone app's shim next to the native icons, and the Deck grid.
    if [ "$VISIBLE" = "1" ]; then
        sleep 2
        screencapture -x "$WORK/shot-dock.png" >/dev/null 2>&1 \
            && ok "DOCK screenshot: $WORK/shot-dock.png" || say "no Dock screenshot"
        local deck_window
        if deck_window="$(await_window '$4 >= 600')"; then
            screencapture -x -l"$deck_window" "$WORK/shot-deck.png" >/dev/null 2>&1 \
                && ok "DOCK screenshot: Deck grid $WORK/shot-deck.png" || say "no Deck screenshot"
        fi
    fi
    stop_app
    remove_dock_apps

    stop_fakephone
    wait_until 5 no_fakephone
}

# --- Application shortcuts (docs/specs/dock.md) ---------------------------

# origins_of <bundle> — the shim's PDOrigins as one spaced string ("dock manual").
origins_of() {
    python3 - "$1/Contents/Info.plist" <<'PY'
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as handle:
        print(" ".join(plistlib.load(handle).get("PDOrigins", [])))
except Exception:
    print("")
PY
}

# check_shortcuts — DOCK-3 and DOCK-4: the Deck tile's menu actions (through the
# debug control route the Dock checks use, because a context menu cannot be
# clicked in a quiet run). Add to Applications creates the shim in the run's
# folder with the manual reason and opens no window; Add to Dock adds its reason
# and launches; Remove from Applications takes only manual; Remove from Dock App
# removes the bundle. Save all, reconcile, forget and Spotlight follow below.
check_shortcuts() {
    clean
    local dir="$WORK/dock-apps" pkg="com.whatsapp" shim label="WhatsApp (FakePhone).app"
    remove_dock_apps
    mkdir -p "$dir" "$WORK-control"
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --debug-control "$WORK-control" --quit-after 300
    wait_until 30 events_have '"t":"apps.icon"' \
        || { bad "SHORTCUTS the app list never arrived"; stop_app; stop_fakephone; return 1; }
    shim="$dir/$label"

    # Add to Applications: the action the tile's item runs.
    control shortcut add "$pkg" || bad "SHORTCUTS shortcut add: $CONTROL_REPLY"
    wait_until 30 eval '[ -d "$shim" ]' \
        || { bad "SHORTCUTS no shortcut bundle in $dir ($(ls "$dir" 2>/dev/null | tr '\n' ' '))"; stop_app; stop_fakephone; return 1; }
    [ "$(origins_of "$shim")" = "manual" ] \
        && ok "[DOCK-4] Add to Applications creates the shortcut with the manual reason" \
        || bad "[DOCK-4] the shortcut's reasons are '$(origins_of "$shim")'"
    [ -s "$shim/Contents/Resources/AppIcon.icns" ] \
        && ok "[DOCK-4] the shortcut carries the app's own icon" \
        || bad "[DOCK-4] the shortcut has no AppIcon.icns"
    [ "$(count_events '"t":"window.open"' | head -1)" = "0" ] \
        && ok "[DOCK-14] adding a shortcut launched nothing" \
        || bad "[DOCK-14] adding a shortcut opened a window"

    # Add to Dock on the same app: both reasons, and the Dock identity runs.
    control dock add "$pkg" || bad "SHORTCUTS dock add: $CONTROL_REPLY"
    wait_until 20 window_rx window.open "$pkg" \
        && ok "[DOCK-3] Add to Dock launched the app's window" \
        || bad "[DOCK-3] Add to Dock opened no window"
    wait_until 20 eval '[ "$(origins_of "$shim")" = "dock manual" ]' \
        && ok "[DOCK-3] Add to Dock kept the shortcut's manual reason" \
        || bad "[DOCK-3] the reasons after Add to Dock are '$(origins_of "$shim")'"

    # Remove from Applications: only manual goes; the Dock shim and its window stay.
    control shortcut remove "$pkg" || bad "SHORTCUTS shortcut remove: $CONTROL_REPLY"
    wait_until 20 eval '[ "$(origins_of "$shim")" = "dock" ]' \
        && ok "[DOCK-4] Remove from Applications removes only manual" \
        || bad "[DOCK-4] the reasons after Remove from Applications are '$(origins_of "$shim")'"
    [ -d "$shim" ] && ok "[DOCK-4] the Dock's shim stays" || bad "[DOCK-4] the Dock's shim was deleted"
    [ -n "$(dock_shim_pids)" ] && ok "[DOCK-4] its running identity stays" \
        || bad "[DOCK-4] Remove from Applications stopped the Dock identity"

    # Remove from Dock App: the bundle goes and the shim stops.
    control dock remove "$pkg" || bad "SHORTCUTS dock remove: $CONTROL_REPLY"
    wait_until 20 eval '[ ! -d "$shim" ]' \
        && ok "[DOCK-3] Remove from Dock App removes the bundle" \
        || bad "[DOCK-3] the bundle is still there after Remove from Dock App"
    wait_until 10 eval '[ -z "$(dock_shim_pids)" ]' \
        && ok "[DOCK-3] its shim stopped" || bad "[DOCK-3] the shim kept running"

    stop_app
    remove_dock_apps

    # --- Save all (docs/design/dock.md §Shortcuts, SET-DEV-25) -------------
    # 40 fakephone apps, the switch on through the page's own write path: one
    # shortcut per app, each with its icon, and no window opened along the way.
    count_shims() { ls -d "$dir"/*.app 2>/dev/null | wc -l | tr -d ' '; }
    count_icons() { local n=0 app; for app in "$dir"/*.app; do [ -s "$app/Contents/Resources/AppIcon.icns" ] && n=$((n + 1)); done; echo "$n"; }
    stop_fakephone
    FAKE_ARGS="--demo-apps 40" start_fake || { stop_fakephone; return 1; }
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --debug-control "$WORK-control" --quit-after 420
    wait_until 30 events_have '"t":"apps.icon"' \
        || { bad "SHORTCUTS the save-all app list never arrived"; stop_app; stop_fakephone; return 1; }
    control shortcutsall on || bad "SHORTCUTS save-all phase: shortcutsall on: $CONTROL_REPLY"
    wait_until 60 eval '[ "$(count_shims)" = "40" ]' || true
    if [ "$(count_shims)" != "40" ]; then
        control shortcutstats "$WORK/shortcut-stats.txt" >/dev/null 2>&1
        say "shortcuts after 60 s: $(tr '\n' ' ' < "$WORK/shortcut-stats.txt" 2>/dev/null)"
    fi
    wait_until 180 eval '[ "$(count_shims)" = "40" ]' \
        && ok "[DOCK-5] Save all made all 40 app shortcuts ($(ls "$dir" 2>/dev/null | tr '\n' ' ' | cut -c1-80)…)" \
        || bad "[DOCK-5] Save all made $(count_shims) of 40 shortcuts"
    [ "$(count_icons)" = "40" ] \
        && ok "[DOCK-6] every one of the 40 shortcuts carries its .icns" \
        || bad "[DOCK-6] only $(count_icons) of 40 shortcuts have an .icns"
    control deckquery "" >/dev/null 2>&1 \
        && ok "[DOCK-6] the Deck still answers while the shims are written" \
        || bad "[DOCK-6] the Deck stopped answering during the build"
    [ "$(count_events '"t":"window.open"' | head -1)" = "0" ] \
        && ok "[DOCK-14] Save all opened no window" \
        || bad "[DOCK-14] Save all opened a window"

    # Two shortcuts the person keeps another way: one manual, one Dock. Turning
    # the switch off removes only `all`, so exactly those two stay.
    control shortcut add com.whatsapp || bad "SHORTCUTS save-all phase: shortcut add: $CONTROL_REPLY"
    control dock add com.android.chrome || bad "SHORTCUTS save-all phase: dock add: $CONTROL_REPLY"
    wait_until 30 eval '[ "$(origins_of "$dir/WhatsApp (FakePhone).app")" = "manual all" ]' \
        && ok "[DOCK-2] WhatsApp carries all and manual" \
        || bad "[DOCK-2] WhatsApp's reasons are '$(origins_of "$dir/WhatsApp (FakePhone).app")'"
    wait_until 30 eval '[ "$(origins_of "$dir/Chrome (FakePhone).app")" = "dock all" ]' \
        && ok "[DOCK-2] Chrome carries all and dock" \
        || bad "[DOCK-2] Chrome's reasons are '$(origins_of "$dir/Chrome (FakePhone).app")'"
    control shortcutsall off || bad "SHORTCUTS save-all phase: shortcutsall off: $CONTROL_REPLY"
    wait_until 120 eval '[ "$(count_shims)" = "2" ]' \
        && ok "[DOCK-5] Save all off left only the manual and Dock shortcuts (2)" \
        || bad "[DOCK-5] Save all off left $(count_shims) shortcuts ($(ls "$dir" 2>/dev/null | tr '\n' ' '))"
    [ "$(origins_of "$dir/WhatsApp (FakePhone).app")" = "manual" ] \
        && ok "[DOCK-5] the manual shortcut lost only all" \
        || bad "[DOCK-5] WhatsApp's reasons after off: '$(origins_of "$dir/WhatsApp (FakePhone).app")'"
    [ "$(origins_of "$dir/Chrome (FakePhone).app")" = "dock" ] \
        && ok "[DOCK-5] the Dock shortcut lost only all" \
        || bad "[DOCK-5] Chrome's reasons after off: '$(origins_of "$dir/Chrome (FakePhone).app")'"

    stop_app
    stop_fakephone
    remove_dock_apps

    # --- Reconcile on an app list, and Spotlight (DOCK-7, DOCK-9) ----------
    # The phone drops WhatsApp (installed before the list arrives) and adds
    # Notes between two app lists: the uninstalled app's shim goes even with
    # Save all and manual on it, the new app gains Save all's reason, and the
    # index holds no item for an app that has a shim.
    FAKE_ARGS="--demo-apps 20 --drop-after 60 --apps-revise --apps-drop com.whatsapp --apps-add com.example.notes=Notes" \
        start_fake || { stop_fakephone; return 1; }
    launch --connect "127.0.0.1:$PORT" --dock-dir "$dir" --debug-control "$WORK-control" --quit-after 420
    wait_until 30 events_have '"t":"apps.icon"' \
        || { bad "SHORTCUTS the reconcile app list never arrived"; stop_app; stop_fakephone; return 1; }
    control shortcut add com.whatsapp || bad "SHORTCUTS reconcile: shortcut add: $CONTROL_REPLY"
    wait_until 30 eval '[ -d "$dir/WhatsApp (FakePhone).app" ]' \
        || { bad "SHORTCUTS reconcile: no WhatsApp shim before the change"; stop_app; stop_fakephone; return 1; }
    control shortcutsall on || bad "SHORTCUTS reconcile: shortcutsall on: $CONTROL_REPLY"
    wait_until 180 eval '[ "$(count_shims)" = "20" ]' \
        && ok "[DOCK-7] Save all made the 20 shortcuts before the app list changed" \
        || bad "[DOCK-7] only $(count_shims) of 20 shortcuts before the change"
    [ "$(origins_of "$dir/WhatsApp (FakePhone).app")" = "manual all" ] \
        && ok "[DOCK-7] the app that will be uninstalled carries manual and all" \
        || bad "[DOCK-7] WhatsApp's reasons before the change: '$(origins_of "$dir/WhatsApp (FakePhone).app")'"
    wait_until 120 eval '[ ! -d "$dir/WhatsApp (FakePhone).app" ]' \
        && ok "[DOCK-7] the uninstalled app's shim went, manual and all included" \
        || bad "[DOCK-7] the uninstalled app still has its shim"
    wait_until 120 eval '[ "$(origins_of "$dir/Notes (FakePhone).app")" = "all" ]' \
        && ok "[DOCK-7] the new app gained Save all's reason" \
        || bad "[DOCK-7] the new app's shim is '$(origins_of "$dir/Notes (FakePhone).app")'"
    [ "$(count_shims)" = "20" ] \
        && ok "[DOCK-7] the list is 20 again (19 kept, one added)" \
        || bad "[DOCK-7] the folder holds $(count_shims) shims, wanted 20"
    # Every app has a shim, so nothing of that phone is a CoreSpotlight item.
    local dev spot
    dev="$(/usr/libexec/PlistBuddy -c 'Print :PDDeviceId' "$dir/Notes (FakePhone).app/Contents/Info.plist" 2>/dev/null)"
    [ -n "$dev" ] || bad "[DOCK-8] no device id in the shim"
    sleep 2
    spot="$(/usr/bin/log show --last 5m --info \
        --predicate 'subsystem == "app.contigua.mac" AND process == "Contigua"' 2>/dev/null \
        | grep -o "spotlight: indexing [0-9]* apps for $dev" | tail -1)"
    [ "$spot" = "spotlight: indexing 0 apps for $dev" ] \
        && ok "[DOCK-9] no app with a shortcut is also a CoreSpotlight item (last index: $spot)" \
        || bad "[DOCK-9] the last Spotlight index was '${spot:-none}', wanted no items"

    # --- Forget removes every shim (DOCK-8) --------------------------------
    control settings-open >/dev/null 2>&1 || bad "[DOCK-8] settings-open: $CONTROL_REPLY"
    wait_until 25 windows_at_least 2 \
        || { bad "[DOCK-8] the Settings window never opened"; stop_app; stop_fakephone; return 1; }
    control settings-select "phone:$dev" >/dev/null 2>&1
    sleep 1
    control settings-forget "$dev" >/dev/null 2>&1 || bad "[DOCK-8] settings-forget: $CONTROL_REPLY"
    sleep 1
    control key tab >/dev/null 2>&1
    control key space >/dev/null 2>&1
    wait_until 30 eval '[ "$(count_shims)" = "0" ]' \
        && ok "[DOCK-8] forgetting the phone removed every shim, whatever its reasons" \
        || bad "[DOCK-8] $(count_shims) shims survived the forget ($(ls "$dir" 2>/dev/null | tr '\n' ' '))"

    stop_app
    stop_fakephone
    remove_dock_apps
    wait_until 5 no_fakephone
}
