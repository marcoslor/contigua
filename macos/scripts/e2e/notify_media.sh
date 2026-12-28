# shellcheck shell=bash
# e2e/notify_media.sh — notifications and media: audio, notify, notify-actions,
# notify-media, low-battery and media.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- C14: audio phone -> Mac -------------------------------------------------
# check_audio — the Mac opens a window (which starts device audio), the
# fakephone streams a 440 Hz AAC tone, and the Mac's audio stats file must show
# a config plus frames/bytes (buffer counters count as capture evidence).

audio_stats_ok() {
    python3 - "$WORK/audio.json" <<'PY'
import json, sys
try:
    stats = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    sys.exit(1)
sys.exit(0 if stats.get("configs", 0) >= 1 and stats.get("frames", 0) >= 10 else 1)
PY
}

check_audio() {
    begin_shared || return 1
    open_shared --open com.android.settings --audio-stats "$WORK/audio.json" || return 1
    if wait_until 20 audio_stats_ok; then
        ok "[MEDIA-8] C14 Mac received audio (config + >=10 frames)"
    else
        bad "C14 no audio at the Mac: $(cat "$WORK/audio.json" 2>/dev/null || echo 'no stats file')"
    fi
    python3 - "$WORK/audio.json" <<'PY' && ok "[MEDIA-9] C14 AAC 48k stereo tone" || bad "C14 unexpected audio format: $(cat "$WORK/audio.json" 2>/dev/null)"
import json, sys
stats = json.load(open(sys.argv[1]))
assert stats.get("codec") == 3, stats
assert stats.get("sampleRate") == 48000, stats
assert stats.get("channels", 2) == 2, stats
PY
    grep -q '"t":"audio.start"' "$WORK/events.jsonl" \
        && ok "[MEDIA-8] C14 audio.start sent" || bad "C14 no audio.start in phone log"
    grep -q '"ev":"audio"' "$WORK/events.jsonl" \
        && ok "[MEDIA-8] C14 phone streamed audio" || bad "C14 no audio event in phone log"
    stop_app
    stop_fakephone
}

# --- Notifications + media controls ---------------------------------------

# check_notify — phone notifications + media controls (docs/design/notify.md).
# With the per-phone opt-in on, the phone's two posts and its removal are
# recorded by the Mac's --share-log (ids, package names and field lengths only --
# never the text); `notifyclick` runs the same routing a banner click runs and
# opens that app's window on the Mac; `mediacmd` drives what a Now Playing
# control drives. With the opt-in off (the default) the Mac forwards nothing and
# never asks the phone to enable. Two extra posts (pd-b1 with a picture, pd-b2
# without) prove the composed attachment (NOTIFY-22).
check_notify() {
    clean
    local log="$WORK/notify.log" offlog="$WORK/notify-off.log" script="$WORK/notify-input.txt" device
    log_has() { grep -qF -- "$1" "$log" 2>/dev/null; }
    off_log_has() { grep -qF -- "$1" "$offlog" 2>/dev/null; }
    # The phone was asked to share (the strict JSON form; key order is the app's).
    notify_enable_on() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if event.get("ev") == "rx" and msg.get("t") == "notify.enable" and msg.get("on") is True:
        sys.exit(0)
sys.exit(1)
PY
    }
    # Privacy: the fake's notification text must never reach a log (the media
    # title may; nothing here records it either).
    no_notify_text() {
        local file
        for file in "$@"; do
            if grep -qE 'pd-notify-(title|text)-[0-9]' "$file" 2>/dev/null; then
                say "  notification text in $file"
                return 1
            fi
        done
        return 0
    }

    # NOTIFY-22: two extra posts (one with a picture, one without) for an app
    # whose icon the fake serves, after the Mac has cached the icon.
    FAKE_ARGS="--notify-badge" start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "NOTIFY no device id in the fakephone listening line"; stop_fakephone; return 1; }
    # The per-phone opt-in is a stored default of the e2e profile, off by default
    # (check_dock seeds showAppsInDock the same way).
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    # Dock auto-identity is on by default: phase (a) opens an app window and
    # would leave a shim that phase (f) then relaunches as a Dock open, which
    # this check would read as the click's window. Dock has its own check.
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO

    # The click and the command go through the same handlers the banner click
    # and the Now Playing control run; both arrive after the window's video.
    cat > "$script" <<'EOF'
wait 3
notifyclick pd-n1
mediacmd play
EOF
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$log" \
        --open com.whatsapp --debug-input-script "$script"

    # (a) opt-in on: the Mac asks, the posts and the remove are recorded.
    wait_until 20 notify_enable_on \
        && ok "[NOTIFY-1] NOTIFY the Mac asked the phone to share (notify.enable on)" \
        || bad "[NOTIFY-1] NOTIFY the Mac never sent notify.enable on"
    wait_until 20 log_has "notify post id=pd-n1 pkg=com.android.settings" \
        && ok "[NOTIFY-3] NOTIFY pd-n1 (com.android.settings) recorded" \
        || bad "[NOTIFY-3] NOTIFY pd-n1 not recorded: $(cat "$log" 2>/dev/null | tr '\n' '|')"
    wait_until 20 log_has "notify post id=pd-n2 pkg=com.whatsapp" \
        && ok "[NOTIFY-3] NOTIFY pd-n2 (com.whatsapp) recorded" \
        || bad "[NOTIFY-3] NOTIFY pd-n2 not recorded"
    wait_until 20 log_has "notify remove id=pd-n2" \
        && ok "[NOTIFY-6] NOTIFY the removal of pd-n2 was recorded" \
        || bad "[NOTIFY-6] NOTIFY the remove was not recorded"
    log_has "thread=$device" \
        && ok "[NOTIFY-4] NOTIFY the posts are grouped under the phone ($device)" \
        || bad "[NOTIFY-4] NOTIFY the records are not grouped per phone"
    grep -qE 'titleLen=[0-9]+ bodyLen=[0-9]+' "$log" 2>/dev/null \
        && ok "[NOTIFY-14] NOTIFY the records carry field lengths, not the text" \
        || bad "[NOTIFY-14] NOTIFY the posts were recorded without lengths"
    log_has "media set playing=true" && log_has "durationMs=30000" \
        && ok "[MEDIA-1] NOTIFY media.state drove Now Playing (playing, 30 s)" \
        || bad "NOTIFY no Now Playing set: $(cat "$log" 2>/dev/null | tr '\n' '|')"

    # (c) the click opens that app's window, through the phone's window.open.
    wait_until 30 log_has "notify click id=pd-n1 pkg=com.android.settings" \
        && ok "[NOTIFY-8] NOTIFY the click recorded pd-n1 -> com.android.settings" \
        || bad "[NOTIFY-8] NOTIFY no click record: $(cat "$log" 2>/dev/null | tr '\n' '|')"
    wait_until 30 window_rx window.open "com.android.settings" \
        && ok "[NOTIFY-8] NOTIFY the click sent window.open for com.android.settings" \
        || bad "[NOTIFY-8] NOTIFY the click never reached the phone"
    wait_until 20 events_have '"ev":"video","stream":2,' \
        && ok "[NOTIFY-8] NOTIFY the Mac opened the clicked app's stream window (stream 2)" \
        || bad "[NOTIFY-8] NOTIFY no stream 2 for the clicked app"

    # (d) a Now Playing command reaches the phone as media.command.
    media_played() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "media" and event.get("kind") == "rx" and event.get("action") == "play":
        sys.exit(0)
sys.exit(1)
PY
    }
    wait_until 20 media_played \
        && ok "[MEDIA-2] NOTIFY the Now Playing control reached the phone (media.command play)" \
        || bad "NOTIFY no media.command play at the phone"
    log_has "media command play" \
        && ok "NOTIFY the command went through the Now Playing handler" \
        || bad "NOTIFY the command was not recorded"

    # (e) privacy: no notification text in any log.
    no_notify_text "$WORK/app.log" "$log" "$WORK/fake.log" "$WORK/events.jsonl" \
        && ok "[NOTIFY-14] NOTIFY no notification text in the app log, share log, fake log or event log" \
        || bad "[NOTIFY-14] NOTIFY notification text leaked"

    # (g) NOTIFY-22: the attachment carries the sending app's icon. The fake
    # posts pd-b1 with a picture and pd-b2 without, for com.whatsapp, whose icon
    # it serves and the Mac caches from the app list.
    wait_until 30 log_has "notify post id=pd-b1 pkg=com.whatsapp" \
        && ok "[NOTIFY-22] NOTIFY the picture post was recorded" \
        || bad "NOTIFY pd-b1 not recorded: $(tr '\n' '|' < "$log" 2>/dev/null)"
    wait_until 30 log_has "notify post id=pd-b2 pkg=com.whatsapp" \
        && ok "[NOTIFY-22] NOTIFY the icon-only post was recorded" \
        || bad "NOTIFY pd-b2 not recorded"
    grep -qE 'notify post id=pd-b1 .*composed shape=circle badge=yes side=160 class=deck' "$log" 2>/dev/null \
        && ok "[NOTIFY-22] NOTIFY the picture is a circle with the app's badge" \
        || bad "NOTIFY pd-b1 was not composed: $(grep 'id=pd-b1' "$log" 2>/dev/null | tr '\n' '|')"
    grep -qE 'notify post id=pd-b2 .*composed shape=icon badge=no side=256 class=deck' "$log" 2>/dev/null \
        && ok "[NOTIFY-22] NOTIFY no picture: the app's icon alone" \
        || bad "NOTIFY pd-b2 was not the icon alone: $(grep 'id=pd-b2' "$log" 2>/dev/null | tr '\n' '|')"
    no_notify_text "$log" \
        && ok "[NOTIFY-22] NOTIFY the composition facts carry no text" \
        || bad "[NOTIFY-22] NOTIFY the composition line leaked text"

    # (f) "When I click a phone notification" (ROADMAP D2): Open on Mac (the
    # default, used above) opens the window and runs the action there; Open on
    # phone asks for display 0 and opens no window; Do nothing sends nothing.
    notify_open_rx() {
        python3 - "$WORK/events.jsonl" "$1" "${2:-}" <<'PY'
import json, sys
target, stream = sys.argv[2], sys.argv[3]
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "notify" and event.get("kind") == "open" and event.get("target") == target:
        if not stream or str(event.get("stream")) == stream:
            sys.exit(0)
sys.exit(1)
PY
    }
    wait_until 20 notify_open_rx window 2 \
        && ok "[NOTIFY-8] NOTIFY Open on Mac: notify.open target=window stream=2" \
        || bad "[NOTIFY-8] NOTIFY Open on Mac: no notify.open for the clicked window"

    # Open on phone: the same click, with the setting stored for this phone.
    stop_app
    defaults write "$DEFAULTS_SUITE" "notify.click.$device" -string phone
    : > "$WORK/events.jsonl"
    cat > "$script" <<'EOF'
wait 3
notifyclick pd-n1
EOF
    launch --connect "127.0.0.1:$PORT" --quit-after 45 --share-log "$WORK/notify-phone.log" \
        --open com.whatsapp --debug-input-script "$script"
    wait_until 30 notify_open_rx phone "" \
        && ok "[NOTIFY-8] NOTIFY Open on phone: notify.open target=phone" \
        || bad "[NOTIFY-8] NOTIFY Open on phone: no notify.open target=phone"
    sleep 2
    ! window_rx window.open "com.android.settings" \
        && ok "[NOTIFY-8] NOTIFY Open on phone: no Mac window for the clicked app" \
        || bad "[NOTIFY-8] NOTIFY Open on phone: the clicked app's window opened anyway"

    # Do nothing: the click is recorded, but no message and no window.
    stop_app
    defaults write "$DEFAULTS_SUITE" "notify.click.$device" -string none
    : > "$WORK/events.jsonl"
    cat > "$script" <<'EOF'
wait 3
notifyclick pd-n1
EOF
    launch --connect "127.0.0.1:$PORT" --quit-after 45 --share-log "$WORK/notify-none.log" \
        --open com.whatsapp --debug-input-script "$script"
    wait_until 20 grep -qF -- "notify click id=pd-n1" "$WORK/notify-none.log" 2>/dev/null \
        && ok "[NOTIFY-8] NOTIFY Do nothing: the click reached the routing" \
        || bad "[NOTIFY-8] NOTIFY Do nothing: the click never reached the routing"
    sleep 2
    ! notify_open_rx window "" && ! notify_open_rx phone "" \
        && ok "[NOTIFY-8] NOTIFY Do nothing: no notify.open was sent" \
        || bad "[NOTIFY-8] NOTIFY Do nothing: notify.open was sent anyway"
    ! window_rx window.open "com.android.settings" \
        && ok "[NOTIFY-8] NOTIFY Do nothing: no Mac window opened" \
        || bad "[NOTIFY-8] NOTIFY Do nothing: a window opened anyway"
    defaults delete "$DEFAULTS_SUITE" "notify.click.$device" >/dev/null 2>&1

    # (b) opt-in off (the default): nothing is forwarded, nothing is asked.
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
    : > "$WORK/events.jsonl"
    # The same phone and pairing, so only the opt-in differs between the phases.
    start_fake "$WORK/state.json" || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$offlog" --open com.whatsapp
    wait_until 30 window_rx window.open "com.whatsapp" \
        || { bad "NOTIFY off: the app never got online"; stop_app; stop_fakephone; return 1; }
    sleep 8
    ! notify_enable_on \
        && ok "[NOTIFY-1] NOTIFY off: the phone was not sent notify.enable on" \
        || bad "[NOTIFY-1] NOTIFY off: notify.enable on was sent anyway"
    ! off_log_has "notify post" && ! off_log_has "notify remove" && ! off_log_has "notify click" \
        && ok "[NOTIFY-1] NOTIFY off: no post, remove or click reached the share log" \
        || bad "[NOTIFY-1] NOTIFY off: $(cat "$offlog" 2>/dev/null | tr '\n' '|')"
    no_notify_text "$WORK/app.log" "$offlog" "$WORK/fake.log" "$WORK/events.jsonl" \
        && ok "[NOTIFY-14] NOTIFY off: no notification text anywhere" \
        || bad "[NOTIFY-14] NOTIFY off: notification text leaked"
    stop_app

    # (c) macOS notifications denied: one line under the switch, with the two
    # controls that fix or recheck it (NOTIFY-4/17). The fake permission keeps
    # the person's own System Settings untouched.
    clean
    mkdir -p "$WORK-control"
    # The page's own state with a paired phone (`devices-one`), not a live
    # session: the line is about this Mac's permission, not the phone's.
    launch --preview devices-one --debug-notify-denied \
        --debug-control "$WORK-control" --quit-after 60
    wait_until 25 windows_at_least 2 || bad "NOTIFY denied: the Settings window never opened"
    sleep 1
    control settings-report "$WORK/denied.txt" >/dev/null 2>&1 || bad "NOTIFY denied: settings-report: $CONTROL_REPLY"
    grep -qF "Notifications are turned off for Contigua in System Settings." "$WORK/denied.txt" 2>/dev/null \
        && ok "[NOTIFY-4] NOTIFY a denied macOS permission shows the one line under the phone's Notifications" \
        || bad "[NOTIFY-4] NOTIFY the denied line is missing: $(grep -E 'notifications|accessHint' "$WORK/denied.txt" 2>/dev/null | tr '\n' '|')"
    grep -qF "notificationsDenied=1" "$WORK/denied.txt" 2>/dev/null \
        && ok "[NOTIFY-17] NOTIFY the page reports the denied permission" \
        || bad "[NOTIFY-17] NOTIFY the denied state is not in the report"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_notify_actions — deeper notifications, part 1 (docs/design/notify.md):
# the phone's buttons and reply field on the banner, a clear in both directions,
# per-app mute and Copy code. Quiet share-log run: ids, indexes, lengths and the
# category hash only; the fake code is compared by hash and never printed.
check_notify_actions() {
    clean
    local log="$WORK/notify-actions.log" script="$WORK/notify-actions-input.txt" device
    local code_hash code_types alpha bravo removed_line child_line
    log_has() { grep -qF -- "$1" "$log" 2>/dev/null; }
    # quiet_posts — ten posts of the NOTIFY-19 key are in the share log.
    quiet_posts() {
        local n
        n="$(grep -c "notify post id=pd-q1 " "$WORK/notify-quiet.log" 2>/dev/null)" || n=0
        [ "${n:-0}" -ge 10 ]
    }
    # hold_post — the 100 ms re-post of NOTIFY-19 has been delivered.
    hold_post() {
        local n
        n="$(grep -c "notify post id=pd-q2 " "$WORK/notify-quiet.log" 2>/dev/null)" || n=0
        [ "${n:-0}" -ge 1 ]
    }
    # quiet_add_post — the quiet first post of NOTIFY-19 has been delivered.
    quiet_add_post() {
        local n
        n="$(grep -c "notify post id=pd-q3 " "$WORK/notify-quiet.log" 2>/dev/null)" || n=0
        [ "${n:-0}" -ge 1 ]
    }
    # progress_posts — the six posts of the NOTIFY-19 progress series arrived.
    progress_posts() {
        local n
        n="$(grep -c "notify post id=pd-p1 " "$WORK/notify-quiet.log" 2>/dev/null)" || n=0
        [ "${n:-0}" -ge 6 ]
    }
    # group_hash ID — the 16-hex group hash the fake phone sent for that post.
    group_hash() {
        python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "notify" and event.get("kind") == "post" and event.get("id") == sys.argv[2]:
        print(event.get("group", ""))
        break
PY
    }
    # groups_done — the three group posts and the summary's removal arrived.
    groups_done() {
        local n
        n="$(grep -c "notify post id=pd-g" "$WORK/notify-groups.log" 2>/dev/null)" || n=0
        [ "${n:-0}" -ge 3 ] && grep -q "notify remove id=pd-g3" "$WORK/notify-groups.log" 2>/dev/null
    }
    # notify_rx KIND ID [I] [TEXTLEN] — a fakephone notification event.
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

    start_fake || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "NOTIFY-ACTIONS no device id in the fakephone listening line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    # No Dock auto-identity: it would open windows behind this check's back
    # (docs/design/dock.md has its own check).
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    # The mute test: one package muted before the launch; its post must be dropped.
    defaults write "$DEFAULTS_SUITE" "notify.mute.$device" -array com.slack

    # A reply action, a plain button, a dismiss, an ongoing dismiss (refused on
    # the Mac) and Copy code, all through the handlers a banner response runs.
    cat > "$script" <<'EOF'
wait 3
notifyaction pd-a1 1 pd-reply-1
notifyaction pd-a1 0
notifycopy pd-a4
notifydismiss pd-a3
notifydismiss pd-a2
EOF
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$log" \
        --open com.whatsapp --debug-input-script "$script"

    # (a) the wire carried the shapes: counts and the category hash, no text.
    wait_until 20 log_has "notify post id=pd-a1 pkg=com.whatsapp" \
        && ok "[NOTIFY-3] NOTIFY-ACTIONS pd-a1 (reply shape) recorded" \
        || bad "[NOTIFY-3] NOTIFY-ACTIONS pd-a1 not recorded: $(cat "$log" 2>/dev/null | tr '\n' '|')"
    log_has "actions=2 reply=1" \
        && ok "[NOTIFY-3] NOTIFY-ACTIONS the reply shape advertised 2 actions, one reply" \
        || bad "[NOTIFY-3] NOTIFY-ACTIONS the reply shape's action counts are wrong"
    log_has "code=0 ongoing=0 category=pd.n." \
        && ok "[NOTIFY-9] NOTIFY-ACTIONS the category is a shape hash" \
        || bad "[NOTIFY-9] NOTIFY-ACTIONS no category hash for pd-a1"
    wait_until 20 log_has "notify post id=pd-a4 pkg=com.whatsapp" \
        && ok "[NOTIFY-10] NOTIFY-ACTIONS pd-a4 (code shape) recorded" \
        || bad "[NOTIFY-10] NOTIFY-ACTIONS pd-a4 not recorded"
    grep -q "notify post id=pd-a4 .*code=1" "$log" 2>/dev/null \
        && ok "[NOTIFY-10] NOTIFY-ACTIONS the code was found in the notification" \
        || bad "[NOTIFY-10] NOTIFY-ACTIONS the code was not found"

    # (b) muted: com.slack's post is dropped before it is shown.
    wait_until 20 log_has "notify muted pkg=com.slack" \
        && ok "[NOTIFY-13] NOTIFY-ACTIONS the muted package was dropped" \
        || bad "[NOTIFY-13] NOTIFY-ACTIONS no muted line"
    ! log_has "notify post id=pd-a5" \
        && ok "[NOTIFY-13] NOTIFY-ACTIONS the muted package got no banner" \
        || bad "[NOTIFY-13] NOTIFY-ACTIONS the muted package was posted anyway"

    # (c) reply and button: the phone logs the right index and text length.
    wait_until 20 log_has "notify action id=pd-a1 i=1 textLen=10" \
        && ok "[NOTIFY-9] NOTIFY-ACTIONS the reply action was sent" \
        || bad "[NOTIFY-9] NOTIFY-ACTIONS no reply action in the share log"
    wait_until 20 notify_rx action pd-a1 1 10 \
        && ok "[NOTIFY-9] NOTIFY-ACTIONS the phone got the reply (i=1, length 10)" \
        || bad "[NOTIFY-9] NOTIFY-ACTIONS the phone logged no reply action"
    wait_until 20 notify_rx action pd-a1 0 0 \
        && ok "[NOTIFY-9] NOTIFY-ACTIONS the phone got the button (i=0, no text)" \
        || bad "[NOTIFY-9] NOTIFY-ACTIONS the phone logged no button action"

    # (d) dismiss: the clearable one goes out, the ongoing one does not.
    wait_until 20 notify_rx dismiss pd-a2 \
        && ok "[NOTIFY-6] NOTIFY-ACTIONS the phone got notify.dismiss for the banner" \
        || bad "[NOTIFY-6] NOTIFY-ACTIONS the phone logged no dismiss"
    log_has "notify dismiss id=pd-a3 refused=ongoing" \
        && ok "[NOTIFY-6] NOTIFY-ACTIONS the ongoing notification was refused" \
        || bad "[NOTIFY-6] NOTIFY-ACTIONS the ongoing refusal is not in the share log"
    ! notify_rx dismiss pd-a3 \
        && ok "[NOTIFY-6] NOTIFY-ACTIONS no dismiss was sent for the ongoing notification" \
        || bad "[NOTIFY-6] NOTIFY-ACTIONS the ongoing notification was dismissed anyway"

    # (e) the phone taking a notification away clears the banner (notify.remove).
    wait_until 20 log_has "notify remove id=pd-n2" \
        && ok "[NOTIFY-6] NOTIFY-ACTIONS the phone's notify.remove reached the Mac" \
        || bad "[NOTIFY-6] NOTIFY-ACTIONS notify.remove was not recorded"

    # (f) Copy code: value and length by hash, the concealed/transient types,
    # then the clipboard is cleared again. Nothing here prints the code.
    wait_until 20 log_has "notify copy id=pd-a4 len=6" \
        && ok "[NOTIFY-10] NOTIFY-ACTIONS Copy code copied a 6-char code" \
        || bad "[NOTIFY-10] NOTIFY-ACTIONS no copy line"
    if [ -n "$(pbpaste 2>/dev/null)" ]; then
        code_hash="$(pbpaste | shasum -a 256 | cut -d' ' -f1)"
        code_types="$(xcrun swift -e 'import AppKit; print((NSPasteboard.general.types ?? []).map { $0.rawValue }.joined(separator: ","))' 2>/dev/null)"
        [ "$(printf '%s' 482913 | shasum -a 256 | cut -d' ' -f1)" = "$code_hash" ] \
            && ok "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard holds the code (hash match)" \
            || bad "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard does not hold the code"
        case "$code_types" in
            *org.nspasteboard.ConcealedType*) ok "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard item is concealed" ;;
            *) bad "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard item is not concealed ($code_types)" ;;
        esac
        case "$code_types" in
            *org.nspasteboard.TransientType*) ok "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard item is transient" ;;
            *) bad "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard item is not transient" ;;
        esac
        pbcopy < /dev/null
    else
        bad "[NOTIFY-10] NOTIFY-ACTIONS the pasteboard is empty after Copy code"
    fi

    # (g) privacy: no notification or reply text in any log.
    ! grep -qE 'pd-notify-(title|text)-[0-9]|pd-reply-1|482913' \
        "$WORK/app.log" "$log" "$WORK/fake.log" "$WORK/fake.err" "$WORK/events.jsonl" 2>/dev/null \
        && ok "[NOTIFY-14] NOTIFY-ACTIONS no notification or reply text reached a log" \
        || bad "[NOTIFY-14] NOTIFY-ACTIONS notification text leaked"

    # (h) [NOTIFY-19] an update the phone did not mark alerting replaces the
    # delivered banner without presenting it: one key posted ten times, the
    # first alerting and the nine quiet (a progress bar's wire). The Mac's own
    # record carries, for each id, its post's `alert`, the banners it holds and
    # the running presented/quiet counts; the last line is the end state. A
    # share-log run: nothing reaches Notification Center.
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--notify-quiet" start_fake '' || return 1
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    launch --connect "127.0.0.1:$PORT" --quit-after 30 --share-log "$WORK/notify-quiet.log"
    wait_until 20 quiet_posts \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS the same key was posted ten times" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS fewer than ten posts of the quiet key"
    python3 - "$WORK/notify-quiet.log" <<'PY' \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS 1 presented, 9 quiet replacements, 1 delivered banner" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS the quiet updates did not replace quietly"
import sys
lines = open(sys.argv[1]).read().splitlines()
posts = [line for line in lines if line.startswith("notify post id=pd-q1 ")]
alerting = [line for line in posts if " alert=1" in line]
quiet = [line for line in posts if " alert=0" in line]
if len(posts) != 10:
    print("posts:", len(posts)); sys.exit(1)
if len(alerting) != 1 or len(quiet) != 9:
    print("posts:", len(posts), "alerting:", len(alerting), "quiet:", len(quiet)); sys.exit(1)
last = posts[-1]
if " banners=1 presented=1 quiet=9" not in last:
    print("last post:", last); sys.exit(1)
PY
    ! grep -qE 'pd-notify-(title|text)-[0-9]' \
        "$WORK/notify-quiet.log" "$WORK/app.log" "$WORK/events.jsonl" 2>/dev/null \
        && ok "[NOTIFY-14] NOTIFY-ACTIONS the quiet posts carried no text in a log" \
        || bad "[NOTIFY-14] NOTIFY-ACTIONS the quiet posts leaked text"

    # (h2) [NOTIFY-19] the hold case: the same app re-posts 100 ms later (an
    # action or an icon) inside the Mac's 300 ms hold, with alert:false. The
    # post that supersedes one still waiting inherits its delivery state, so the
    # one banner that reaches Notification Center presents.
    wait_until 10 hold_post \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS the re-posted key reached the Mac" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS no re-post inside the hold reached the Mac"
    python3 - "$WORK/notify-quiet.log" <<'PY' \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS a quiet re-post inside the hold still presents the banner" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS the quiet re-post inside the hold presented nothing"
import sys
lines = open(sys.argv[1]).read().splitlines()
posts = [line for line in lines if line.startswith("notify post id=pd-q2 ")]
if len(posts) != 1:
    print("posts:", len(posts)); sys.exit(1)
if " alert=1 banners=1 presented=1 quiet=0" not in posts[0]:
    print("post:", posts[0]); sys.exit(1)
PY
    # (h3) [NOTIFY-19] a first post with alert:false (a LOW channel, or a
    # notification the Mac first sees mid-life) is added quietly: one banner in
    # the list, nothing presented.
    wait_until 10 quiet_add_post \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS no quiet first post reached the Mac"
    python3 - "$WORK/notify-quiet.log" <<'PY' \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS a first post with alert:false is listed quietly, not presented" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS a first post with alert:false presented a banner"
import sys
lines = open(sys.argv[1]).read().splitlines()
posts = [line for line in lines if line.startswith("notify post id=pd-q3 ")]
if len(posts) != 1:
    print("posts:", len(posts)); sys.exit(1)
if " alert=0 banners=1 presented=0 quiet=1" not in posts[0]:
    print("post:", posts[0]); sys.exit(1)
PY
    # (h4) [NOTIFY-19] row 6: the bar moving is not news. Five ticks whose text
    # changes and whose bar moves are quiet, the post that drops the bar alerts.
    wait_until 20 progress_posts \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS the progress series did not arrive"
    python3 - "$WORK/notify-quiet.log" <<'PY' \
        && ok "[NOTIFY-19] NOTIFY-ACTIONS a moving progress bar is quiet; the post that drops it alerts" \
        || bad "[NOTIFY-19] NOTIFY-ACTIONS the progress ticks did not follow the rule"
import sys
lines = open(sys.argv[1]).read().splitlines()
posts = [line for line in lines if line.startswith("notify post id=pd-p1 ")]
if len(posts) != 6:
    print("posts:", len(posts)); sys.exit(1)
alerting = [line for line in posts if " alert=1 " in line]
quiet = [line for line in posts if " alert=0 " in line]
if len(alerting) != 2 or len(quiet) != 4:
    print("alerting:", len(alerting), "quiet:", len(quiet)); sys.exit(1)
if " alert=1 " not in posts[0]:
    print("first:", posts[0]); sys.exit(1)
if " alert=1 banners=1 presented=2 quiet=4" not in posts[-1]:
    print("last:", posts[-1]); sys.exit(1)
PY
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # (i) [NOTIFY-20] a group summary never lands on top of its child: the phone
    # sends a child, leaves its summary on the phone, forwards a lone summary,
    # then removes that summary before the child that supersedes it. Every
    # grouped post is threaded under <phoneId>.<group hash>; no group key ever
    # appears in a log.
    FAKE_ARGS="--notify-groups" start_fake '' || return 1
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    launch --connect "127.0.0.1:$PORT" --quit-after 30 --share-log "$WORK/notify-groups.log"
    wait_until 20 groups_done \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the group wire arrived (child, lone summary, removal, child)" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS the group wire did not arrive: $(tr '\n' '|' < "$WORK/notify-groups.log" 2>/dev/null)"
    alpha="$(group_hash pd-g1)"
    bravo="$(group_hash pd-g3)"
    [ -n "$alpha" ] && [ -n "$bravo" ] && [ "$alpha" != "$bravo" ] \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the phone sent a group hash, not the group key" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS no distinct group hashes in the phone's events"
    [ "$(grep -c "notify post id=pd-g1 " "$WORK/notify-groups.log" 2>/dev/null)" = "1" ] \
        && [ "$(grep -c "notify post id=pd-g" "$WORK/notify-groups.log" 2>/dev/null)" = "3" ] \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the summary of a group with a child never posted" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS a second banner landed for the child's group"
    grep -q "notify post id=pd-g1 .* thread=$device.$alpha" "$WORK/notify-groups.log" 2>/dev/null \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the child is threaded under the phone and its group" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS the child's thread carries no group hash"
    grep -q "notify post id=pd-g3 .* thread=$device.$bravo" "$WORK/notify-groups.log" 2>/dev/null \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS a summary with no children banners, threaded under its group" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS the lone summary did not banner under its group"
    grep -q "notify post id=pd-g4 .* thread=$device.$bravo" "$WORK/notify-groups.log" 2>/dev/null \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the child after the summary joined its thread" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS the late child's thread is wrong"
    removed_line="$(grep -n "notify remove id=pd-g3" "$WORK/notify-groups.log" 2>/dev/null | cut -d: -f1)"
    child_line="$(grep -n "notify post id=pd-g4" "$WORK/notify-groups.log" 2>/dev/null | cut -d: -f1)"
    [ -n "$removed_line" ] && [ -n "$child_line" ] && [ "$removed_line" -lt "$child_line" ] \
        && ok "[NOTIFY-20] NOTIFY-ACTIONS the summary was removed before the child posted" \
        || bad "[NOTIFY-20] NOTIFY-ACTIONS the summary removal did not precede the child"
    ! grep -qE 'pd-group-(alpha|bravo)' \
        "$WORK/notify-groups.log" "$WORK/app.log" "$WORK/fake.log" "$WORK/fake.err" "$WORK/events.jsonl" 2>/dev/null \
        && ok "[NOTIFY-14] NOTIFY-ACTIONS no group key reached a log" \
        || bad "[NOTIFY-14] NOTIFY-ACTIONS a group key leaked into a log"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "notify.mute.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_notify_media — notification pictures and Android 16 Live Updates
# (docs/design/notify.md, "Part 2b design"). Quiet share-log run: the post line
# carries the picture's mime/size/dimensions and its temp path, the live lines
# carry ids, progress buckets and timestamps, and `livedump` reads the panel's
# LIVE section (one row per live item). Nothing reaches Notification Center; no
# picture bytes are logged.
check_notify_media() {
    clean
    local log="$WORK/notify-media.log" script="$WORK/notify-media-input.txt" device path dir mode
    log_has() { grep -qF -- "$1" "$log" 2>/dev/null; }
    # live_rx ID — one line per applied update, oldest first.
    live_lines() { grep -E "notify live id=$1 progress=" "$log" 2>/dev/null || true; }

    FAKE_ARGS="--notify-media" start_fake '' || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "NOTIFY-MEDIA no device id in the fakephone listening line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    # A live row click runs the click route; "none" keeps it from opening a window.
    defaults write "$DEFAULTS_SUITE" "notify.click.$device" -string none

    cat > "$script" <<EOF
wait 3
panelopen
notifyclick pd-l1
livedump $WORK/notify-media-live-1.json
wait 3
livedump $WORK/notify-media-live-2.json
paneldump panel $WORK/notify-media-panel.json
wait 6
livedump $WORK/notify-media-live-3.json
wait 3
livedump $WORK/notify-media-live-4.json
panelclose
EOF
    # The picture and Live Update shapes arrive on notify.enable; the fake also
    # ends pd-m1 after 8 s and pd-l1 after its twenty seconds of updates.
    launch --connect "127.0.0.1:$PORT" --quit-after 70 \
        --open com.whatsapp --share-log "$log" --debug-input-script "$script"

    # (a) the picture joins its post: mime, dimensions, size and a temp file.
    wait_until 20 log_has "notify post id=pd-m1 pkg=com.whatsapp" \
        || { bad "NOTIFY-MEDIA pd-m1 not recorded: $(tr '\n' '|' < "$log" 2>/dev/null)"; stop_app; stop_fakephone; return 1; }
    grep -qE 'image=image/png w=160 h=160 size=[0-9]+ attachment=' "$log" 2>/dev/null \
        && ok "NOTIFY-MEDIA the picture joined the post (composed png 160x160)" \
        || bad "NOTIFY-MEDIA the post carries no image facts"
    path="$(sed -n 's/^notify post id=pd-m1 .*attachment=\([^ ]*\).*/\1/p' "$log" | head -1)"
    if [ -n "$path" ] && [ -f "$path" ]; then
        ok "NOTIFY-MEDIA the attachment temp file exists"
        mode="$(stat -f %Lp "$path" 2>/dev/null)"
        [ "$mode" = "600" ] \
            && ok "NOTIFY-MEDIA the temp file is 0600" \
            || bad "NOTIFY-MEDIA the temp file is $mode, not 600"
        dir="$(dirname "$path")"
        mode="$(stat -f %Lp "$dir" 2>/dev/null)"
        [ "$mode" = "700" ] \
            && ok "NOTIFY-MEDIA its directory is 0700" \
            || bad "NOTIFY-MEDIA its directory is $mode, not 700"
        case "$path" in
            */Caches/Contigua-"$PROFILE"/notify/*) ok "NOTIFY-MEDIA the temp file is in the profile's caches" ;;
            *) bad "NOTIFY-MEDIA the temp file is outside the profile's caches ($path)" ;;
        esac
    else
        bad "NOTIFY-MEDIA no attachment temp file"
    fi

    # (b) an oversized picture is refused and the banner still posts without it.
    wait_until 20 log_has "notify post id=pd-m2 pkg=com.whatsapp" \
        && ok "NOTIFY-MEDIA the oversized picture's banner still posted" \
        || bad "NOTIFY-MEDIA pd-m2 not recorded"
    log_has "notify image id=pd-m2 refused=bytes" \
        && ok "NOTIFY-MEDIA the oversized picture was refused" \
        || bad "NOTIFY-MEDIA the oversized picture was not refused"
    ! grep -qE 'notify post id=pd-m2 .*image=image/jpeg w=160 h=120' "$log" 2>/dev/null \
        && ok "NOTIFY-MEDIA the refused picture was not attached" \
        || bad "NOTIFY-MEDIA the refused picture was attached anyway"

    # (c) the phone taking pd-m1 away removes the attachment temp file.
    wait_until 25 log_has "notify remove id=pd-m1" \
        && ok "NOTIFY-MEDIA the phone removed the picture notification" \
        || bad "NOTIFY-MEDIA no notify.remove for pd-m1"
    if [ -n "$path" ] && [ ! -e "$path" ]; then
        ok "NOTIFY-MEDIA the temp file went away with the banner"
    else
        bad "NOTIFY-MEDIA the temp file outlived its banner"
    fi

    # (d) Live Updates: one banner, in-place updates at most once per second.
    grep -q "notify post id=pd-l1 pkg=com.uber .* live=1" "$log" 2>/dev/null \
        && ok "NOTIFY-MEDIA the first live post is marked live" \
        || bad "NOTIFY-MEDIA pd-l1 was not recorded as live"
    [ "$(grep -c "notify post id=pd-l1 " "$log" 2>/dev/null)" = "1" ] \
        && ok "NOTIFY-MEDIA live updates never posted a second banner" \
        || bad "NOTIFY-MEDIA a live update posted another banner"
    local updates
    updates="$(live_lines pd-l1)"
    [ "$(printf '%s\n' "$updates" | grep -c .)" -ge 2 ] \
        && ok "NOTIFY-MEDIA live updates arrived in place ($(printf '%s\n' "$updates" | grep -c .) lines)" \
        || bad "NOTIFY-MEDIA no in-place live updates in the share log"
    printf '%s\n' "$updates" | python3 -c '
import sys, re
times = []
for line in sys.stdin:
    m = re.search(r" at=(\d+)$", line.strip())
    if m:
        times.append(int(m.group(1)))
if len(times) < 2:
    print("fewer than two timed updates"); sys.exit(1)
gaps = [b - a for a, b in zip(times, times[1:])]
if min(gaps) < 950:
    print("updates %.0f ms apart" % min(gaps)); sys.exit(1)
print("gaps at least %d ms" % min(gaps))
' > "$WORK/notify-media-gaps.txt" 2>&1 \
        && ok "NOTIFY-MEDIA live updates are coalesced to one per second ($(cat "$WORK/notify-media-gaps.txt"))" \
        || bad "NOTIFY-MEDIA live updates are faster than one per second ($(cat "$WORK/notify-media-gaps.txt"))"
    wait_until 10 log_has "notify live id=pd-l1 end" \
        && ok "NOTIFY-MEDIA the ended live item was removed from the section" \
        || bad "NOTIFY-MEDIA no live-end line"
    wait_until 10 log_has "notify remove id=pd-l1" \
        && ok "NOTIFY-MEDIA the phone's notify.remove ended the live item" \
        || bad "NOTIFY-MEDIA no notify.remove for pd-l1"

    # (e) the panel's LIVE section: the rows, an advancing item, the end.
    for f in 1 2 3 4; do
        wait_until 30 [ -s "$WORK/notify-media-live-$f.json" ] \
            || { bad "NOTIFY-MEDIA no livedump $f"; break; }
    done
    wait_until 20 [ -s "$WORK/notify-media-panel.json" ] \
        || bad "NOTIFY-MEDIA no panel dump"
    python3 - "$WORK" <<'PY' && ok "NOTIFY-MEDIA the panel's LIVE section has one row per live item, no track text" \
        || bad "NOTIFY-MEDIA the panel's LIVE rows do not match"
import json, sys, os
work = sys.argv[1]
panel = json.load(open(os.path.join(work, "notify-media-panel.json")))
live = json.load(open(os.path.join(work, "notify-media-live-2.json")))["live"]
rows = [row for row in panel["items"] if row["kind"] == "live"]
if len(rows) != len(live):
    print("panel live rows:", len(rows), "live items:", len(live)); sys.exit(1)
if not panel["mapped"] and len(panel["controls"]) < 4:
    print("controls:", len(panel["controls"])); sys.exit(1)
# A live row's id is panel.live and its Dismiss is panel.liveDismiss (one
# item per row); every other row's id is unique.
ids = [row["id"] for row in panel["items"] if row["kind"] not in ("live", "liveDismiss")]
if len(ids) != len(set(ids)):
    print("duplicate ids:", ids); sys.exit(1)
PY
    python3 - "$WORK" <<'PY' && ok "NOTIFY-MEDIA the Live section lists both items and drops the ended one" \
        || bad "NOTIFY-MEDIA the Live section does not match"
import json, sys, os
work = sys.argv[1]
def load(n):
    path = os.path.join(work, "notify-media-live-%d.json" % n)
    return {row["id"]: row for row in json.load(open(path))["live"]}
first, second, third, fourth = load(1), load(2), load(3), load(4)
if set(first) != {"pd-l1", "pd-l2"}:
    print("first rows:", sorted(first)); sys.exit(1)
if first["pd-l1"]["pkg"] != "com.uber" or first["pd-l1"]["chipLen"] != 5:
    print("pd-l1 row:", first["pd-l1"]); sys.exit(1)
if not first["pd-l2"]["chrono"] or not first["pd-l2"]["countDown"]:
    print("pd-l2 is not a countdown chronometer:", first["pd-l2"]); sys.exit(1)
if ":" not in first["pd-l2"]["title"]:
    print("pd-l2 has no clock:", first["pd-l2"]["title"]); sys.exit(1)
if not (0 <= first["pd-l1"]["progress"] < second["pd-l1"]["progress"] <= 1):
    print("pd-l1 did not advance:", first["pd-l1"]["progress"], second["pd-l1"]["progress"]); sys.exit(1)
# LIVE-11/PANEL-15: app · state word · age; the progress is drawn, not text.
title = first["pd-l1"]["title"]
if title.count(" · ") != 2 or "▮" in title or "▯" in title:
    print("not app · state · age:", len(title)); sys.exit(1)
if "pd-l1" in third or "pd-l1" in fourth:
    print("the ended item is still listed:", sorted(third), sorted(fourth)); sys.exit(1)
PY

    # (f) a live row's click runs the click route; "none" opened nothing.
    log_has "notify click id=pd-l1" \
        && ok "NOTIFY-MEDIA clicking a live row ran the click route" \
        || bad "NOTIFY-MEDIA the live row click was not recorded"
    ! grep -q '"kind":"open"' "$WORK/events.jsonl" 2>/dev/null \
        && ok "NOTIFY-MEDIA the 'do nothing' choice sent no notify.open" \
        || bad "NOTIFY-MEDIA a notify.open was sent anyway"

    # (g) nothing about the notification or the picture reached a log.
    ! grep -qE 'pd-notify-(title|text)-[0-9]|/9j/4AAQ|[A-Za-z0-9+/]{200,}' \
        "$WORK/app.log" "$log" "$WORK/fake.log" "$WORK/fake.err" "$WORK/events.jsonl" 2>/dev/null \
        && ok "NOTIFY-MEDIA no notification text or picture bytes reached a log" \
        || bad "NOTIFY-MEDIA notification text or picture bytes leaked"

    stop_fakephone
    wait_until 10 no_fakephone
    # A disconnect deletes the attachment directory (nothing outlives the phone).
    sleep 2
    [ -z "$(ls -A "$HOME/Library/Caches/Contigua-$PROFILE/notify" 2>/dev/null)" ] \
        && ok "NOTIFY-MEDIA the disconnect left no attachment behind" \
        || bad "NOTIFY-MEDIA an attachment survived the disconnect"
    stop_app

    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "notify.click.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
}

# check_media — "Media part 2" (docs/design/notify.md, v0.2 #9): the artwork,
# the position bar and seek, the choice among several playing apps and the
# phone's media volume, then an older phone that knows none of it. Quiet
# share-log run: the log carries bytes, dimensions and hash prefixes, never the
# picture or any track text.
check_media() {
    clean
    local log="$WORK/media.log" script="$WORK/media-input.txt" device
    local oldlog="$WORK/media-older.log" oldscript="$WORK/media-older-input.txt"
    log_has() { grep -qF -- "$1" "$log" 2>/dev/null; }
    old_log_has() { grep -qF -- "$1" "$oldlog" 2>/dev/null; }
    # media_events KIND [EXTRA] — the fake's media events of that kind.
    seen_choose() { media_events choose | grep -q '"key": "s2"'; }
    seen_second_seek() {
        [ "$(media_count rx action=seek)" -ge 2 ] && media_events rx action=seek | grep -q '"positionMs": 5000'
    }
    media_events() {
        python3 - "$WORK/events.jsonl" "$1" "${2:-}" <<'PY'
import json, sys
kind, extra = sys.argv[2], sys.argv[3]
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") != "media" or event.get("kind") != kind:
        continue
    if extra and not all(str(event.get(k)) == v for k, v in (x.split("=", 1) for x in extra.split(","))):
        continue
    print(json.dumps(event, sort_keys=True))
PY
    }
    media_count() { media_events "$1" "${2:-}" | grep -c . ; }
    # ring_label — the panel's Ring row label right now (the model both the
    # panel and its dump read).
    ring_label() {
        control paneldump panel "$WORK/media-panel-ring.json" >/dev/null 2>&1 || return 0
        python3 - "$WORK/media-panel-ring.json" <<'PY'
import json, sys
root = json.load(open(sys.argv[1]))
print(next((row["label"] for row in root["items"] if row["kind"] == "ring"), ""))
PY
    }

    # (a) two playing apps: the list, the state, the artwork.
    FAKE_ARGS="--media --volume 15 --foreground-pkg none" start_fake '' || return 1
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] || { bad "MEDIA no device id in the fakephone listening line"; stop_fakephone; return 1; }
    defaults write "$DEFAULTS_SUITE" "notify.$device" -bool YES
    defaults write "$DEFAULTS_SUITE" "showAppsInDock" -bool NO
    # The debug script arms on the window's first video size change, so a window
    # is opened (quiet: on the run's virtual display).
    cat > "$script" <<'EOF'
wait 4
mediacmd seek 45000
wait 2
mediacmd volume 99
wait 2
mediacmd choose s2
wait 3
mediacmd seek 5000
wait 2
EOF
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --quit-after 75 --share-log "$log" \
        --open com.whatsapp --debug-input-script "$script" --debug-control "$WORK-control"

    wait_until 20 log_has "media sessions n=2 chosen=s1" \
        && ok "[MEDIA-5] MEDIA the phone listed both playing apps, the first chosen" \
        || bad "[MEDIA-5] MEDIA no media.sessions line: $(tr '\n' '|' < "$log" 2>/dev/null)"
    wait_until 20 log_has "media set playing=true" \
        && ok "[MEDIA-1] MEDIA media.state drove Now Playing" \
        || bad "[MEDIA-1] MEDIA no media.state record"
    grep -qE "media set .*canSeek=1 volume=8 volumeMax=15" "$log" 2>/dev/null \
        && ok "[MEDIA-3] MEDIA the state carries canSeek and the session volume (8/15)" \
        || bad "[MEDIA-3] MEDIA no canSeek/volume in the state record: $(grep 'media set' "$log" 2>/dev/null | head -1)"
    wait_until 20 grep -q "media art w=160 h=120 bytes=" "$log" 2>/dev/null \
        && ok "[MEDIA-4] MEDIA the artwork arrived (jpeg 160x120)" \
        || bad "[MEDIA-4] MEDIA no media art record"
    # Artwork once per change: one send for the first session so far.
    [ "$(grep -c "media art w=" "$log" 2>/dev/null)" = "1" ] \
        && [ "$(media_count art)" = "1" ] \
        && ok "[MEDIA-4] MEDIA the artwork was sent once, not once per state" \
        || bad "[MEDIA-4] MEDIA artwork sent $(grep -c 'media art w=' "$log" 2>/dev/null) times ($(media_count art) from the phone)"

    # (b) the position bar: 45 s asked, the track is 30 s, so 30 s goes out.
    wait_until 20 grep -q "media command seek positionMs=30000" "$log" 2>/dev/null \
        && ok "[MEDIA-3] MEDIA a seek past the end was clamped to the track (30000 ms)" \
        || bad "[MEDIA-3] MEDIA no clamped seek record: $(grep 'media command' "$log" 2>/dev/null | tr '\n' '|')"
    wait_until 20 [ "$(media_count rx action=seek)" -ge 1 ] \
        && ok "[MEDIA-3] MEDIA the phone received the seek" \
        || bad "[MEDIA-3] MEDIA the phone received no seek"
    media_events rx action=seek | grep -q '"positionMs": 30000' \
        && ok "[MEDIA-3] MEDIA the seek reached the phone with the clamped value" \
        || bad "[MEDIA-3] MEDIA the seek value at the phone: $(media_events rx action=seek | tr '\n' '|')"
    # The next state confirms where the session now is (the fake answers).
    wait_until 20 grep -qE "media set .*elapsedMs=30000" "$log" 2>/dev/null \
        && ok "[MEDIA-3] MEDIA the next media.state confirmed the new position" \
        || bad "[MEDIA-3] MEDIA no state after the seek: $(grep 'media set' "$log" 2>/dev/null | tail -1)"

    # (c) volume: 99 asked, the session tops at 15.
    wait_until 20 grep -q "media command volume level=15" "$log" 2>/dev/null \
        && ok "[MEDIA-11] MEDIA the volume was clamped to the session maximum (15)" \
        || bad "[MEDIA-11] MEDIA no clamped volume record: $(grep 'media command' "$log" 2>/dev/null | tr '\n' '|')"
    media_events rx action=volume | grep -q '"level": 15' \
        && ok "[MEDIA-11] MEDIA the volume reached the phone as 15" \
        || bad "[MEDIA-11] MEDIA the volume at the phone: $(media_events rx action=volume | tr '\n' '|')"
    wait_until 20 grep -qE "media set .*volume=15 volumeMax=15" "$log" 2>/dev/null \
        && ok "[MEDIA-11] MEDIA the next media.state reflects the new volume" \
        || bad "[MEDIA-11] MEDIA the volume did not come back in a state"

    # (d) choosing: the second app takes over, its state and art follow.
    wait_until 20 seen_choose \
        && ok "[MEDIA-5] MEDIA media.choose reached the phone" \
        || bad "[MEDIA-5] MEDIA the phone saw no media.choose ($(media_events choose | tr '\n' '|'))"
    wait_until 20 log_has "media sessions n=2 chosen=s2" \
        && ok "[MEDIA-5] MEDIA the next sessions list shows the picked app" \
        || bad "[MEDIA-5] MEDIA the chosen key never moved: $(grep 'media sessions' "$log" 2>/dev/null | tr '\n' '|')"
    wait_until 20 grep -qE "media set .*key=s2" "$log" 2>/dev/null \
        && ok "[MEDIA-5] MEDIA the next media.state carries the picked session's key" \
        || bad "[MEDIA-5] MEDIA no state for the picked session"
    wait_until 20 [ "$(grep -c 'media art w=' "$log" 2>/dev/null)" = "2" ] \
        && ok "[MEDIA-4] MEDIA the picked app's artwork arrived once more" \
        || bad "[MEDIA-4] MEDIA the picked app's artwork did not arrive"
    wait_until 20 seen_second_seek \
        && ok "[MEDIA-3] MEDIA a seek on the picked session reached the phone (5000 ms)" \
        || bad "[MEDIA-3] MEDIA no second seek at the phone ($(media_events rx | tr '\n' '|'))"

    # (e) no track text or picture bytes in any log.
    ! grep -qE 'pd-media-(title|artist|album)-9|/9j/4AAQ' \
        "$WORK/app.log" "$log" "$WORK/fake.log" "$WORK/fake.err" "$WORK/events.jsonl" 2>/dev/null \
        && ok "[MEDIA-13] MEDIA no track text or artwork bytes reached a log" \
        || bad "[MEDIA-13] MEDIA track text or artwork bytes leaked"

    # (e2) the menu bar panel (docs/design/mac-redesign.md §3.8): a window
    # panel, not a menu — the volume is an inline slider and every item has its
    # own laid-out control — and the real controls reach the phone: the slider
    # drag sends the media volume, the Ring row rings and stops it.
    control panelopen || bad "MEDIA panelopen: $CONTROL_REPLY"
    control paneldump panel "$WORK/media-panel.json" || bad "MEDIA paneldump: $CONTROL_REPLY"
    python3 - "$WORK/media-panel.json" <<'PY' && ok "MEDIA the panel is the phone card: 300 pt, one control per item, the volume an inline slider" \
        || bad "MEDIA the panel's controls are not the phone card"
import json, sys
root = json.load(open(sys.argv[1]))
if root["width"] != 300:
    print("width:", root["width"]); sys.exit(1)
if not root["mapped"]:
    print("items:", len(root["items"]), "controls:", len(root["controls"])); sys.exit(1)
kinds = [row["kind"] for row in root["items"]]
# The merged phone card (PANEL-5, UX.md §3): the gear heads it and the
# Settings…/Quit rows live in the icon's own menu, not on the card.
want = ["gear", "volume", "dnd", "ringer", "ring", "hotspot", "sessions", "phoneScreen",
        "findApps"]
if kinds != want:
    print("items:", kinds); sys.exit(1)
enabled = [row for row in root["items"] if row["enabled"]]
volume_index = next(i for i, row in enumerate(enabled) if row["kind"] == "volume")
volume = root["controls"][volume_index]
if volume["height"] > 20 or volume["width"] < 150:
    print("volume control:", volume); sys.exit(1)
if any("Open Contigua" in row["label"] or "Phone screen" in row["label"] for row in root["items"]):
    print("a menu item survived in the panel"); sys.exit(1)
PY
    # The slider was at 1.0 (15/15); drag it to a fifth of the track: the
    # phone's own music stream gets level 3, not the media session's.
    control paneldrag panel panel.volume 0.2 || bad "MEDIA paneldrag: $CONTROL_REPLY"
    wait_until 20 events_have '"ev":"volume","level":3,"max":15' \
        && ok "MEDIA dragging the panel's slider sent the phone volume (3/15)" \
        || bad "MEDIA the panel drag reached no phone volume ($(grep '"ev":"volume"' "$WORK/events.jsonl" 2>/dev/null | tr '\n' '|'))"
    control panelclick panel panel.ring || bad "MEDIA panelclick ring: $CONTROL_REPLY"
    wait_until 20 events_have '"ev":"ring"' \
        && ok "MEDIA clicking the panel's Ring row rang the phone" \
        || bad "MEDIA the panel's Ring row sent no phone.ring"
    # The phone answered ring.state, so the row is Stop Ringing now and its own
    # click sends the stop.
    wait_until 15 [ "$(ring_label)" = "Stop Ringing" ] \
        && ok "MEDIA the row flipped to Stop Ringing while the phone rings" \
        || bad "MEDIA the ring row did not flip ($(ring_label))"
    control panelclick panel panel.ring || bad "MEDIA panelclick stop: $CONTROL_REPLY"
    wait_until 10 events_have '"ev":"ring","seconds":0' \
        && ok "MEDIA clicking Stop Ringing stopped the phone" \
        || bad "MEDIA no phone.ring.stop from the flipped row"
    control panelclose || bad "MEDIA panelclose: $CONTROL_REPLY"

    # The next fakephone start empties the shared event log; keep this phase's.
    cp "$WORK/events.jsonl" "$WORK/media-events-phase1.jsonl" 2>/dev/null
    stop_app
    stop_fakephone
    wait_until 10 no_fakephone
    sleep 2

    # (f) an older phone: today's media.state only; no sessions, no artwork,
    # no canSeek/volume, and the Mac keeps its single-session behaviour. It
    # also cannot read the music stream, so the panel's slider is off with the
    # reason line instead of guessing a level.
    FAKE_ARGS="--older-phone --volume-unsupported" start_fake '' || return 1
    cat > "$oldscript" <<'EOF'
wait 5
mediacmd play
wait 1
EOF
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$oldlog" \
        --open com.whatsapp --debug-input-script "$oldscript" --debug-control "$WORK-control"
    wait_until 20 old_log_has "media set playing=true" \
        && ok "[MEDIA-7] MEDIA the older phone's state still reaches Now Playing" \
        || bad "[MEDIA-7] MEDIA no state from the older phone: $(tr '\n' '|' < "$oldlog" 2>/dev/null)"
    grep -qE "media set .*canSeek=0 volume=-1 volumeMax=-1 key=-" "$oldlog" 2>/dev/null \
        && ok "[MEDIA-7] MEDIA the older phone's state carries none of the new fields" \
        || bad "[MEDIA-7] MEDIA unexpected older-phone record: $(grep 'media set' "$oldlog" 2>/dev/null | head -1)"
    ! grep -q "media sessions" "$oldlog" 2>/dev/null \
        && ok "[MEDIA-7] MEDIA no session list from the older phone" \
        || bad "[MEDIA-7] MEDIA the older phone produced a media.sessions line"
    ! grep -q "media art" "$oldlog" 2>/dev/null \
        && ok "[MEDIA-7] MEDIA no artwork from the older phone" \
        || bad "[MEDIA-7] MEDIA the older phone produced a media art line"
    wait_until 25 old_log_has "media command play" \
        && ok "[MEDIA-7] MEDIA a transport command still works with the older phone" \
        || bad "[MEDIA-7] MEDIA the older phone got no command"
    # The panel's slider is the phone stream: an old phone sends no
    # volume/volumeMax, so it is disabled and the reason line names why.
    control panelopen || bad "MEDIA old panelopen: $CONTROL_REPLY"
    control paneldump panel "$WORK/media-panel-old.json" || bad "MEDIA old paneldump: $CONTROL_REPLY"
    python3 - "$WORK/media-panel-old.json" <<'PY' && ok "MEDIA the older phone's panel disables the slider and says why" \
        || bad "MEDIA the older phone's panel did not disable the slider"
import json, sys
root = json.load(open(sys.argv[1]))
volume = next((row for row in root["items"] if row["kind"] == "volume"), None)
if not volume or volume["enabled"]:
    print("volume:", volume); sys.exit(1)
if "hasn't sent a volume" not in root["reason"]:
    print("reason:", root["reason"]); sys.exit(1)
PY
    control panelclose >/dev/null 2>&1

    stop_app
    stop_fakephone
    wait_until 10 no_fakephone

    defaults delete "$DEFAULTS_SUITE" "notify.$device" >/dev/null 2>&1
    defaults delete "$DEFAULTS_SUITE" "showAppsInDock" >/dev/null 2>&1
}

# --- the low-battery warning (NOTIFY-26) -------------------------------------
# check_low_battery — the fakephone's battery falls 16 -> 15 -> 14 and then
# charges: one warning, taken back by the charger. A second discharge warns
# again, and a relaunch while the phone is still low does not repeat it. The
# share log stands in for Notification Center, so nothing is posted.
check_low_battery() {
    clean
    local log="$WORK/battery.log" ctl="$WORK/battery-ctl"
    warnings() { grep -c '^battery warn ' "$log" 2>/dev/null; }
    clears() { grep -c '^battery clear ' "$log" 2>/dev/null; }
    warned_times() { [ "$(warnings)" = "$1" ]; }
    cleared_times() { [ "$(clears)" = "$1" ]; }
    # The fake polls the file every 50 ms and runs its last line, so each level
    # is seen in the event log before the next one is written.
    battery() {
        printf 'battery %s\n' "$*" > "$ctl.tmp" && mv "$ctl.tmp" "$ctl"
        wait_until 10 events_have "battery $*" || bad "BATTERY the fake phone never read 'battery $*'"
        sleep 0.5
    }

    printf 'battery 16\n' > "$ctl"
    FAKE_ARGS="--ctl-file $ctl" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$log"
    wait_until 20 events_have '"t":"apps.list"' || bad "BATTERY the Mac never connected"
    battery 15
    wait_until 10 warned_times 1 && grep -q '^battery warn phone=[^ ]* level=15$' "$log" \
        && ok "[NOTIFY-26] BATTERY 16 to 15 warned once, at 15" \
        || bad "[NOTIFY-26] BATTERY 15: $(tr '\n' '|' < "$log" 2>/dev/null)"
    battery 14
    # The charger's line is the proof that the Mac had read 14 before it.
    battery 14 charging
    wait_until 10 cleared_times 1 \
        && ok "[NOTIFY-26] BATTERY charging took the warning back" \
        || bad "[NOTIFY-26] BATTERY charging: $(tr '\n' '|' < "$log" 2>/dev/null)"
    warned_times 1 && ok "[NOTIFY-26] BATTERY 14 did not warn again" \
        || bad "[NOTIFY-26] BATTERY 14 warned again: $(warnings)"

    battery 13
    wait_until 10 warned_times 2 && ok "[NOTIFY-26] BATTERY the next discharge warns again" \
        || bad "[NOTIFY-26] BATTERY 13 after the charger: $(warnings) warnings"
    stop_app
    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-log "$log"
    # The first launch paired; only the relaunch signs in with the stored key.
    wait_until 20 events_have '"state":"auth_ok"' || bad "BATTERY the relaunched Mac never connected"
    battery 12
    battery 12 charging
    wait_until 10 cleared_times 2 \
        && ok "[NOTIFY-26] BATTERY the relaunched Mac takes the earlier warning back" \
        || bad "[NOTIFY-26] BATTERY relaunch: $(tr '\n' '|' < "$log" 2>/dev/null)"
    warned_times 2 && ok "[NOTIFY-26] BATTERY a relaunch did not repeat the warning" \
        || bad "[NOTIFY-26] BATTERY a relaunch warned again: $(warnings)"
    stop_app
    stop_fakephone
}
