# shellcheck shell=bash
# e2e/sharing.sh — sharing between phone and Mac: clip, sharein, links, apk,
# drop, drop-sources, paste and the Share extension (share).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# check_clip — plain-text clipboard sync both ways (docs/PROTOCOL.md "Clipboard
# sync"). A fresh profile shares nothing until the person turns the switch on
# (AGENTS.md: sharing is opt-in): the phone's clip at welcome is not applied and
# the Mac's own copy is not sent. With the switch on, the fakephone sends
# pd-clip-1 right after welcome: the Mac's pasteboard must show it, and the Mac
# must not send it back. Then the Mac copies pd-clip-2 and the fakephone must log
# it. The person's pasteboard is saved first and put back when this check
# returns, failures included (text only: other types are lost).
check_clip() {
    clean
    local saved="$WORK/pasteboard.saved"
    pbpaste > "$saved" 2>/dev/null
    trap 'pbcopy < "$saved"; trap - RETURN' RETURN

    clip_is() { [ "$(pbpaste)" = "$1" ]; }
    authenticated() { events_have '"state":"auth_ok"' || events_have '"state":"paired"'; }

    # (a) A fresh profile: the setting is off by default, so nothing travels in
    # either direction — neither what the phone already had nor a later copy.
    # The Mac tells the phone its switch is off (SHARE-13); the phone's own copy
    # after that never reaches the wire.
    printf '%s' pd-clip-0 | pbcopy
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --events "$WORK/events.jsonl" --state "$WORK/state.json" \
        --clip-on-welcome pd-clip-1 --clip-copy pd-clip-3 --clip-copy-after 6 \
        > "$WORK/fake.log" 2>&1 &
    FAKE_PID=$!
    for _ in $(seq 1 40); do
        grep -q "listening" "$WORK/fake.log" && break
        sleep 0.25
    done
    grep -q "listening" "$WORK/fake.log" || { bad "CLIP fakephone did not start"; return 1; }

    launch --connect "127.0.0.1:$PORT" --quit-after 60
    wait_until 30 authenticated \
        || bad "CLIP the app never authenticated on a fresh profile"
    wait_until 20 events_have '"dir":"gate","on":false' \
        && ok "[SHARE-13] CLIP the Mac told the phone its switch is off" \
        || bad "[SHARE-13] CLIP the phone was never told the switch is off"
    clip_is pd-clip-0 \
        && ok "[SHARE-13] CLIP a fresh profile applies nothing: pd-clip-1 never landed" \
        || bad "[SHARE-13] CLIP a fresh profile applied the phone's clip ('$(pbpaste)')"
    printf '%s' pd-clip-2 | pbcopy
    sleep 4
    ! events_have '"dir":"rx","text":"pd-clip-2"' \
        && ok "[SHARE-13] CLIP a fresh profile sends nothing: the Mac's copy never reached the phone" \
        || bad "[SHARE-13] CLIP a fresh profile sent pd-clip-2 to the phone"
    wait_until 20 events_have '"dir":"suppressed"' \
        && ok "[SHARE-13] CLIP the phone kept its later copy: a suppressed copy, no clip.set" \
        || bad "[SHARE-13] CLIP the phone's copy after the gate went off was not suppressed"
    ! events_have '"dir":"rx","text":"pd-clip-3"' \
        && ok "[SHARE-13] CLIP no clip.set for the copy made after the gate went off" \
        || bad "[SHARE-13] CLIP the phone sent pd-clip-3 with the gate off"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone

    # (b) The person turns the switch on in Settings ▸ General: the phone is told
    # again, and both directions work.
    defaults write "$DEFAULTS_SUITE" shareClipboard -bool true
    printf '%s' pd-clip-0 | pbcopy
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --events "$WORK/events.jsonl" --state "$WORK/state.json" \
        --clip-copy pd-clip-1 --clip-copy-after 3 > "$WORK/fake.log" 2>&1 &
    FAKE_PID=$!
    for _ in $(seq 1 40); do
        grep -q "listening" "$WORK/fake.log" && break
        sleep 0.25
    done
    grep -q "listening" "$WORK/fake.log" || { bad "CLIP fakephone did not start"; return 1; }

    launch --connect "127.0.0.1:$PORT" --quit-after 90
    wait_until 20 events_have '"dir":"gate","on":true' \
        && ok "[SHARE-13] CLIP turning the switch on tells the phone again" \
        || bad "[SHARE-13] CLIP the phone never heard the switch turn on"
    wait_until 30 clip_is pd-clip-1 \
        && ok "[SHARE-1] CLIP phone -> Mac: pbpaste shows pd-clip-1" \
        || bad "[SHARE-1] CLIP pbpaste shows '$(pbpaste)', not pd-clip-1"
    sleep 2
    ! events_have '"dir":"rx","text":"pd-clip-1"' \
        && ok "[SHARE-1] CLIP the Mac does not send pd-clip-1 back" \
        || bad "[SHARE-1] CLIP the Mac echoed pd-clip-1 to the phone"

    printf '%s' pd-clip-2 | pbcopy
    wait_until 30 events_have '"dir":"rx","text":"pd-clip-2"' \
        && ok "[SHARE-1] CLIP Mac -> phone: fakephone logs clip.set pd-clip-2" \
        || bad "[SHARE-1] CLIP fakephone did not log clip.set pd-clip-2"

    # A Finder copy carries the file's name as text next to its URL (SHARE-2).
    # The name must never reach the phone; a non-image file sends nothing.
    printf 'Contigua e2e fixture' > "$WORK/pd-finder-copy.txt"
    PD_PB_PATH="$WORK/pd-finder-copy.txt" xcrun swift -e '
import AppKit
let path = ProcessInfo.processInfo.environment["PD_PB_PATH"]!
let board = NSPasteboard.general
board.clearContents()
let item = NSPasteboardItem()
item.setString((path as NSString).lastPathComponent, forType: .string)
item.setString(URL(fileURLWithPath: path).absoluteString, forType: .fileURL)
board.writeObjects([item])
' >/dev/null 2>&1 \
        && ok "[SHARE-2] CLIP wrote a Finder-style file copy" \
        || bad "[SHARE-2] CLIP could not write a Finder-style file copy"
    sleep 3
    ! events_have '"dir":"rx","text":"pd-finder-copy.txt"' \
        && ok "[SHARE-2] CLIP a Finder file copy never sends its name as text" \
        || bad "[SHARE-2] CLIP a Finder file copy sent its name to the phone"

    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    defaults delete "$DEFAULTS_SUITE" shareClipboard >/dev/null 2>&1
}

# check_sharein — Share phone -> Mac (docs/design/sharein.md). The fakephone shares a
# link, an image, a file: URL and a plain text. The app runs with --share-log (links are
# recorded as "would open", never opened; notifications recorded, not shown) and
# --share-dir in the work dir, so the person's browser and ~/Downloads are never touched.
# The pasteboard is saved first and put back when this check returns (text only).
check_sharein() {
    clean
    local saved="$WORK/pasteboard.saved" dir="$WORK/share-dir" log="$WORK/share.log" image="$WORK/pd-share.png"
    pbpaste > "$saved" 2>/dev/null
    trap 'pbcopy < "$saved"; trap - RETURN' RETURN
    printf '%s' pd-share-0 | pbcopy
    python3 - "$image" <<'PY2'
import struct, sys, zlib
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
rows = b"".join(b"\x00" + bytes((x * 7 + y * 3) % 256 for x in range(64 * 3)) for y in range(64))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 64, 64, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY2
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --events "$WORK/events.jsonl" --state "$WORK/state.json" \
        --share "text:https://example.com/sharein" --share "image:$image" \
        --share "text:file:///etc/hosts" --share "text:pd-share-text-1" > "$WORK/fake.log" 2>&1 &
    FAKE_PID=$!
    for _ in $(seq 1 40); do
        grep -q "listening" "$WORK/fake.log" && break
        sleep 0.25
    done
    grep -q "listening" "$WORK/fake.log" || { bad "SHAREIN fakephone did not start"; return 1; }

    launch --connect "127.0.0.1:$PORT" --quit-after 60 --share-dir "$dir" --share-log "$log"
    log_has() { grep -qF -- "$1" "$log" 2>/dev/null; }
    clip_is() { [ "$(pbpaste)" = "$1" ]; }
    saved_image() { [ -f "$dir/pd-share.png" ]; }

    wait_until 30 log_has "would open https://example.com/sharein" \
        && ok "[SHARE-4] SHAREIN url -> the Mac would open https://example.com/sharein" \
        || bad "[SHARE-4] SHAREIN no 'would open https://example.com/sharein' in the share log"
    wait_until 30 saved_image && [ "$(shasum -a 256 < "$dir/pd-share.png" | cut -d' ' -f1)" = "$(shasum -a 256 < "$image" | cut -d' ' -f1)" ] \
        && ok "[SHARE-5] SHAREIN image -> share dir has pd-share.png with the same sha256" \
        || bad "[SHARE-5] SHAREIN image missing or different in $dir ($(ls -a "$dir" 2>/dev/null | tr '\n' ' '))"
    wait_until 30 clip_is pd-share-text-1 \
        && ok "[SHARE-4] SHAREIN text -> pbpaste shows pd-share-text-1" \
        || bad "[SHARE-4] SHAREIN pbpaste shows '$(pbpaste)', not pd-share-text-1"
    log_has "notify Copied from FakePhone: file:///etc/hosts" && ! log_has "would open file:" \
        && ok "[SHARE-4] SHAREIN a file: URL is copied as text, never opened" \
        || bad "[SHARE-4] SHAREIN file: URL handling wrong: $(cat "$log" 2>/dev/null | tr '\n' '|')"
    log_has "notify Image from FakePhone: pd-share.png" \
        && ok "[SHARE-4] SHAREIN notifications recorded (Copied from / Image from FakePhone)" \
        || bad "[SHARE-4] SHAREIN no image notification in the share log"
    sleep 2
    ! events_have '"dir":"rx","text":"pd-share-text-1"' \
        && ok "[SHARE-1] SHAREIN the shared text is not echoed back as clip.set" \
        || bad "[SHARE-1] SHAREIN the Mac echoed the shared text to the phone"
    [ -z "$(ls -A "$dir" | grep '^\.')" ] \
        && ok "[SHARE-5] SHAREIN no partial files left in the share dir" \
        || bad "[SHARE-5] SHAREIN leftovers in $dir: $(ls -A "$dir" | tr '\n' ' ')"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_links — links Mac -> phone (docs/design/links.md). A contigua://open URL
# goes to the running e2e app, which sends link.open: the fakephone logs it and a
# stream window opens with video. A file: link is refused on the Mac and never
# reaches the phone. `open -a` names the e2e bundle so LaunchServices cannot hand the
# URL to another Contigua copy; the check first makes sure LaunchServices knows the
# running e2e process by that bundle, so `open` delivers to it instead of starting a
# second instance (which would run without --profile).
check_links() {
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 90

    authenticated() { events_have '"state":"auth_ok"' || events_have '"state":"paired"'; }
    wait_until 30 authenticated \
        || { bad "LINKS the app never authenticated"; stop_app; stop_fakephone; return 1; }

    local registered
    registered="$(lsappinfo info -only bundlepath "$(lsappinfo find pid="$APP_PID" 2>/dev/null)" 2>/dev/null)"
    case "$registered" in
        *"$E2E_BUNDLE"*) ;;
        *) bad "LINKS LaunchServices does not list pid $APP_PID as $E2E_BUNDLE ($registered)"
           stop_app; stop_fakephone; return 1 ;;
    esac

    link_logged() {
        python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "link" and event.get("url") == sys.argv[2]:
        sys.exit(0)
sys.exit(1)
PY
    }
    stream_video() { events_have '"ev":"video"'; }

    open_quiet -a "$E2E_BUNDLE" "contigua://open?url=https%3A%2F%2Fexample.com"
    wait_until 30 link_logged "https://example.com" \
        && ok "[SHARE-8] LINKS fakephone logs link.open https://example.com" \
        || bad "[SHARE-8] LINKS fakephone did not log link.open https://example.com"
    wait_until 30 stream_video && wait_until 15 windows_at_least 2 \
        && ok "[SHARE-8] LINKS a stream window opened with video ($(windows | wc -l | tr -d ' ') windows)" \
        || bad "[SHARE-8] LINKS no stream window/video for the link"
    local link_want="$((900 * RUN_SCALE))x$((600 * RUN_SCALE))"
    wait_until 5 [ "$(rx_size link.open)" = "$link_want" ] \
        && ok "[WIN-5] LINKS the link window asked for its 900x600 pt stream ($link_want)" \
        || bad "[WIN-5] LINKS link.open asked for $(rx_size link.open), not $link_want"

    open_quiet -a "$E2E_BUNDLE" "contigua://open?url=file%3A%2F%2F%2Fetc%2Fhosts"
    sleep 3
    ! events_have 'file:///etc/hosts' \
        && ok "[SHARE-7] LINKS a file: link never reaches the phone" \
        || bad "[SHARE-7] LINKS the Mac sent a file: link to the phone"

    [ "$(e2e_app_pids | wc -l | tr -d ' ')" = "1" ] && ! pgrep -fx "$APP" >/dev/null \
        && ok "[SHARE-9] LINKS the URL went to the running e2e app (one instance)" \
        || bad "[SHARE-9] LINKS open started another Contigua instance"
    pkill -fx "$APP" >/dev/null 2>&1
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_apk — APK install from the Mac (docs/design/apk.md). Small .apk/.apks files are
# opened with `open -a` on the e2e bundle; the fakephone acts like pm (a part holding
# PD_FAKE_DOWNGRADE fails with INSTALL_FAILED_VERSION_DOWNGRADE).
apk_log() {
    log show --last 3m --info \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
        | grep -o 'apk: .*'
}

check_apk() {
    clean
    start_fake || return 1
    # Quiet runs hand the files to the app's Open With handler through its
    # request folder: LaunchServices' `open -a` brings the running app forward
    # even with -g, so that route is the visible run's.
    local requests=()
    if [ "$VISIBLE" = "1" ]; then
        open_apk() { open -a "$E2E_BUNDLE" "$1"; }
    else
        mkdir -p "$WORK/open-requests"
        requests=(--open-requests "$WORK/open-requests")
        open_apk() {
            printf '%s\n' "$1" > "$WORK/open-requests/$(basename "$1").tmp"
            mv "$WORK/open-requests/$(basename "$1").tmp" "$WORK/open-requests/$(date +%s%N)-$(basename "$1").path"
        }
        skip_visible "APK the files arrive through LaunchServices (open -a, Finder's Open With)"
    fi
    launch --connect "127.0.0.1:$PORT" ${requests[@]+"${requests[@]}"} --quit-after 300

    authenticated() { events_have '"state":"auth_ok"' || events_have '"state":"paired"'; }
    wait_until 30 authenticated \
        || { bad "APK the app never authenticated"; stop_app; stop_fakephone; return 1; }

    python3 - "$WORK" <<'PY'
import os, sys, zipfile
work = sys.argv[1]
def apk(path, marker=b""):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED) as z:
        z.writestr("AndroidManifest.xml", b"\x03\x00\x08\x00" + marker)
        z.writestr("classes.dex", os.urandom(3 * 1024 * 1024))
apk(os.path.join(work, "tiny.apk"))
apk(os.path.join(work, "old.apk"), b"PD_FAKE_DOWNGRADE")
split = os.path.join(work, "split.apk")
apk(split)
with zipfile.ZipFile(os.path.join(work, "bundle.apks"), "w", zipfile.ZIP_DEFLATED) as z:
    z.write(os.path.join(work, "tiny.apk"), "splits/base-master.apk")
    z.write(split, "splits/base-arm64_v8a.apk")
    z.writestr("toc.pb", b"\x00")
PY

    apk_event() {
        python3 - "$WORK/events.jsonl" "$1" "$2" <<'PY'
import json, sys
want_ok = sys.argv[3] == "ok"
n = 0
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "apk" and e.get("ok") == want_ok:
        n += 1
        if n == int(sys.argv[2]):
            print(json.dumps(e))
            sys.exit(0)
sys.exit(1)
PY
    }
    apk_found() { apk_event "$@" >/dev/null; }
    apps_lists() { grep -c '"t":"apps.list"' "$WORK/events.jsonl" 2>/dev/null || echo 0; }
    log_has() { apk_log | grep -qF -- "$1"; }

    local before event want
    before="$(apps_lists)"
    open_apk "$WORK/tiny.apk"
    if wait_until 30 apk_found 1 ok; then
        event="$(apk_event 1 ok)"
        want="$(shasum -a 256 "$WORK/tiny.apk" | cut -c1-64)"
        echo "$event" | python3 -c 'import json,sys; f=json.load(sys.stdin)["files"]; sys.exit(0 if len(f)==1 and f[0]["match"] and f[0]["sha256"]==sys.argv[1] else 1)' "$want" \
            && ok "[FILES-16] APK fakephone got tiny.apk with a matching sha256 (${want:0:12}…)" \
            || bad "[FILES-16] APK sha256 mismatch: $event (want $want)"
    else
        bad "APK fakephone never received the install"
    fi
    wait_until 15 log_has "apk: phone received all" && log_has "apk: sending 1 part(s)" \
        && ok "[FILES-16] APK progress shown ($(apk_log | grep -m1 'apk: sending'); $(apk_log | grep -m1 'received all'))" \
        || bad "[FILES-16] APK no progress logged: $(apk_log | tail -3)"
    # The result's sentence names the app and is private (CONV-PD-05); the log's
    # closed code says what happened, and ApkInstallMessage's wording is K2's
    # (ApkBundleTests).
    wait_until 15 log_has "apk: result ok: installed" \
        && ok "[FILES-18] APK result: the install finished (ok)" \
        || bad "[FILES-18] APK no success result: $(apk_log | tail -2)"
    apps_refreshed() { [ "$(apps_lists)" -gt "$before" ]; }
    wait_until 10 apps_refreshed \
        && ok "[FILES-18] APK the app list was refreshed after the install" \
        || bad "[FILES-18] APK no apps.list after the install"

    open_apk "$WORK/old.apk"
    wait_until 30 log_has "apk: result failed: INSTALL_FAILED_VERSION_DOWNGRADE" \
        && ok "[FILES-18] APK downgrade failure: the phone's INSTALL_FAILED_VERSION_DOWNGRADE code" \
        || bad "[FILES-18] APK no downgrade result: $(apk_log | tail -2)"

    open_apk "$WORK/bundle.apks"
    if wait_until 30 apk_found 2 ok; then
        event="$(apk_event 2 ok)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); f=e["files"]; sys.exit(0 if [x["name"] for x in f]==["base-master.apk","base-arm64_v8a.apk"] and all(x["match"] for x in f) else 1)' \
            && ok "[FILES-16] APK .apks sent base + split, both sha256 match" \
            || bad "[FILES-16] APK .apks parts wrong: $event"
    else
        bad "APK the .apks install never arrived"
    fi

    [ "$(e2e_app_pids | wc -l | tr -d ' ')" = "1" ] \
        && ok "[FILES-16] APK the files went to the running e2e app (one instance)" \
        || bad "[FILES-16] APK open started another Contigua instance"

    # FILES-16: the phone is paired but away. The install waits, on screen,
    # with Cancel, and lands when the link returns.
    apk_ax() { ax_tree; }
    stop_fakephone
    wait_until 5 no_fakephone
    sleep 2
    open_apk "$WORK/tiny.apk"
    wait_until 20 eval 'apk_ax | grep -qF "Waiting for your phone…"' \
        && ok "[FILES-16] APK a paired phone that is away shows the Waiting phase" \
        || bad "[FILES-16] APK no Waiting phase while the phone is away"
    apk_ax | grep -qF "Connect your phone to install apps on it." \
        && ok "[FILES-16] APK the sentence names the connection, not pairing again" \
        || bad "[FILES-16] APK the offline sentence: $(apk_ax | grep -i 'install apps' | head -1)"
    start_fake || return 1
    wait_until 60 eval 'events_have "\"state\":\"auth_ok\"" || events_have "\"state\":\"paired\""' \
        && ok "[FILES-16] APK the Mac reconnected when the phone came back" \
        || bad "[FILES-16] APK the Mac never reconnected after the phone returned"
    wait_until 90 apk_found 1 ok \
        && ok "[FILES-16] APK the waiting install proceeded when the phone came back" \
        || bad "[FILES-16] APK the waiting install never landed ($(grep -c '"ev":"apk"' "$WORK/events.jsonl" 2>/dev/null || echo 0) apk events; pill: $(apk_ax | grep -iE 'install|waiting|phone' | head -3 | tr '\n' '|'))"

    # Cancel in the waiting phase drops the file: nothing is sent later.
    stop_fakephone
    wait_until 5 no_fakephone
    sleep 2
    open_apk "$WORK/tiny.apk"
    wait_until 20 eval 'apk_ax | grep -qF "Waiting for your phone…"' \
        && ok "[FILES-16] APK Cancel is available while waiting" \
        || bad "[FILES-16] APK no Waiting phase for the Cancel case"
    "$AXDUMPBIN" "$APP_PID" --press Cancel > "$WORK/apk-cancel.txt" 2>&1 \
        && ok "[FILES-16] APK the waiting pill's Cancel was pressed" \
        || bad "[FILES-16] APK the Cancel press: $(head -2 "$WORK/apk-cancel.txt" | tr '\n' ' ')"
    wait_until 10 eval 'apk_ax | grep -qF "Install cancelled."' \
        && ok "[FILES-16] APK Cancel says the install was cancelled" \
        || bad "[FILES-16] APK Cancel left the waiting phase up"
    start_fake || return 1
    sleep 8
    ! apk_found 1 ok \
        && ok "[FILES-16] APK a cancelled waiting install never reaches the phone" \
        || bad "[FILES-16] APK the cancelled install landed on the phone"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_drop — a file dropped on a window (docs/design/dragdrop.md). The scripted
# `dropfile` feeds the same handler a Finder drag ends in, so the path under test
# is the window's own drop destination -> FileDropSender; fakephone acts like
# Downloads/Contigua (a chunk holding PD_FAKE_DOWNSIZE trips the 200 MiB rule).
# Clipboard images have no DebugInput action, so nothing is scripted for them.
drop_log() {
    log show --last 3m --info \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
        | grep -o 'drop: .*'
}

check_drop() {
    # A slow phone: its confirmation for the tail is repeated after the Mac's
    # reader is at EOF, which is the offset race the sender must ignore.
    FAKE_ARGS="--drop-ack-delay 0.3" begin_shared || return 1

    python3 - "$WORK" <<'PY'
import os, sys
work = sys.argv[1]
# 32 MiB: enough chunks that the phone's 250 ms progress lags the wire.
with open(os.path.join(work, "drop-32mb.bin"), "wb") as f:
    f.write(os.urandom(32 * 1024 * 1024))
# 3 MB of random bytes: a real chunked transfer, small enough to hash quickly.
with open(os.path.join(work, "drop-3mb.bin"), "wb") as f:
    f.write(os.urandom(3 * 1024 * 1024))
# The negative case: the trip stands in for a file over the cap.
with open(os.path.join(work, "tripped.bin"), "wb") as f:
    f.write(b"PD_FAKE_DOWNSIZE" + os.urandom(64 * 1024))
# SHARE-17: one app-window drop with a target, one Deck drop without, and the
# three files a Finder copy + ⌘V turns into one batch.
with open(os.path.join(work, "drop-target.bin"), "wb") as f:
    f.write(b"target" + os.urandom(1024))
with open(os.path.join(work, "deck-drop.bin"), "wb") as f:
    f.write(b"deck" + os.urandom(1024))
for index in range(1, 4):
    with open(os.path.join(work, "paste-%d.txt" % index), "wb") as f:
        f.write(("paste %d" % index).encode())
PY

    # drop_event <name> <ok|bad> — the first event for that file and outcome.
    drop_event() {
        python3 - "$WORK/events.jsonl" "$1" "$2" <<'PY'
import json, sys
name, want_ok = sys.argv[2], sys.argv[3] == "ok"
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "drop" and e.get("ok") == want_ok and e.get("files") \
            and e["files"][0].get("name") == name:
        print(json.dumps(e))
        sys.exit(0)
sys.exit(1)
PY
    }
    drop_found() { drop_event "$@" >/dev/null; }
    # drop_start_event <name> - the first `drop.start` for that file.
    drop_start_event() {
        python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
name = sys.argv[2]
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "drop.start" and e.get("name") == name:
        print(json.dumps(e))
        sys.exit(0)
sys.exit(1)
PY
    }
    drop_start_found() { drop_start_event "$@" >/dev/null; }
    # batch_starts - the three ⌘V files each name the window and their i of 3.
    batch_starts() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
seen = {}
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "drop.start" and str(e.get("name", "")).startswith("paste-"):
        seen[e["name"]] = (e.get("target"), e.get("index"), e.get("count"))
want = {"paste-%d.txt" % i: ("com.android.settings", i, 3) for i in range(1, 4)}
sys.exit(0 if seen == want else 1)
PY
    }
    batch_results() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
ok = set()
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "drop" and e.get("ok") and e.get("files"):
        ok.add(e["files"][0].get("name"))
sys.exit(0 if {"paste-%d.txt" % i for i in (1, 2, 3)} <= ok else 1)
PY
    }
    log_has() { drop_log | grep -qF -- "$1"; }
    fake_log_has() { grep -qF -- "$1" "$WORK/fake.log" "$WORK/fake.err" 2>/dev/null; }

    # The waits keep the drops apart: FileDropSender takes one file at a time
    # and would refuse the next while the one before is still in flight.
    printf '%s\n' "dropfile $WORK/drop-32mb.bin" "wait 20" \
        "dropfile $WORK/drop-3mb.bin" "wait 8" "dropfile $WORK/tripped.bin" "wait 12" \
        "dropfile $WORK/drop-target.bin" "wait 10" \
        "deckdrop $WORK/deck-drop.bin" "wait 8" \
        "pastefiles $WORK/paste-1.txt $WORK/paste-2.txt $WORK/paste-3.txt" \
        "keyraw cmd+v" "wait 20" \
        > "$WORK/drop.txt"
    open_shared --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
        --debug-input-script "$WORK/drop.txt" || return 1

    local event want
    # The 32 MiB drop with the late tail confirmation: every byte exactly once.
    if wait_until 90 drop_found drop-32mb.bin ok; then
        event="$(drop_event drop-32mb.bin ok)"
        want="$(shasum -a 256 "$WORK/drop-32mb.bin" | cut -c1-64)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); f=e["files"]; sys.exit(0 if len(f)==1 and f[0]["name"]=="drop-32mb.bin" and f[0]["size"]==32*1024*1024 and f[0]["match"] and f[0]["sha256"]==sys.argv[1] else 1)' "$want" \
            && ok "[FILES-13] DROP fakephone got drop-32mb.bin (32 MiB) with a matching sha256 (${want:0:12}…)" \
            || bad "[FILES-13] DROP 32 MiB sha256/size mismatch: $event (want $want)"
    else
        bad "DROP fakephone never received the 32 MiB file"
    fi
    wait_until 30 fake_log_has "33554432 bytes (drop-32mb.bin) -> sha ok" \
        && ok "[FILES-13] DROP fakephone received all 33554432 bytes over DROP_DATA" \
        || bad "[FILES-13] DROP fakephone did not log the full 32 MiB: $(grep -i drop "$WORK/fake.log" "$WORK/fake.err" | tail -3)"
    # The late confirmation must not have moved the sender back into the file.
    sleep 1
    if fake_log_has "more bytes than announced"; then
        bad "[FILES-13] DROP the sender re-sent bytes after EOF: $(grep -h 'more bytes than announced' "$WORK/fake.log" "$WORK/fake.err" | tail -2)"
    else
        ok "[FILES-13] DROP no tail re-send: received bytes == announced bytes"
    fi

    if wait_until 60 drop_found drop-3mb.bin ok; then
        event="$(drop_event drop-3mb.bin ok)"
        want="$(shasum -a 256 "$WORK/drop-3mb.bin" | cut -c1-64)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); f=e["files"]; sys.exit(0 if len(f)==1 and f[0]["name"]=="drop-3mb.bin" and f[0]["size"]==3*1024*1024 and f[0]["match"] and f[0]["sha256"]==sys.argv[1] else 1)' "$want" \
            && ok "[FILES-13] DROP fakephone got drop-3mb.bin (3 MB) with a matching sha256 (${want:0:12}…)" \
            || bad "[FILES-13] DROP sha256/size mismatch: $event (want $want)"
    else
        bad "DROP fakephone never received the file"
    fi
    # The log carries the size and a closed outcome, never the file's name
    # (CONV-PD-05); the sentence the pill shows is pinned by K2 (FileDropTests).
    wait_until 15 log_has "drop: sending 3145728 bytes" \
        && ok "[FILES-13] DROP the window's handler announced the file's 3145728 bytes" \
        || bad "[FILES-13] DROP no drop: sending line: $(drop_log | tail -3)"
    wait_until 15 log_has "drop: ok: saved" \
        && ok "[FILES-13] DROP result: the phone saved the file" \
        || bad "[FILES-13] DROP no success result: $(drop_log | tail -2)"
    # No chunk leaves before the phone's opening drop.progress (the sender waits for
    # it), so the whole file arriving proves the progress message was parsed; the
    # byte count is the wire's DROP_DATA total.
    wait_until 15 fake_log_has "3145728 bytes (drop-3mb.bin) -> sha ok" \
        && ok "[FILES-13] DROP fakephone received all 3145728 bytes over DROP_DATA" \
        || bad "[FILES-13] DROP fakephone did not log the full 3 MB: $(grep -i drop "$WORK/fake.log" | tail -2)"

    if wait_until 60 drop_found tripped.bin bad; then
        event="$(drop_event tripped.bin bad)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); sys.exit(0 if e["code"]=="too_large" and not e["files"][0].get("match") else 1)' \
            && ok "[FILES-15] DROP the over-cap trip answered ok=false too_large" \
            || bad "[FILES-15] DROP the negative event is wrong: $event"
    else
        bad "DROP the PD_FAKE_DOWNSIZE trip never reached fakephone"
    fi
    wait_until 15 log_has "drop: failed: too_large" \
        && ok "[FILES-15] DROP the refusal is the phone's too_large code" \
        || bad "[FILES-15] DROP no refusal result: $(drop_log | tail -2)"

    # B1: the outcome pill is not a fixture of the window. The sender's own
    # timeout is the only hide (5 s), so the chrome state must show the outcome
    # and then nothing about a second later.
    if chrome_has "drop_pill=shown"; then
        ok "[FILES-14] DROP the outcome pill is on the window after the drop (state: $(chrome_state))"
    else
        bad "[FILES-14] DROP no drop pill on the window after the drop (state: $(chrome_state))"
    fi
    if wait_until 7 chrome_has "drop_pill=hidden"; then
        ok "[FILES-14] DROP the outcome pill hid after the transfer's 5 s timeout (state: $(chrome_state))"
    else
        bad "[FILES-14] DROP the outcome pill was still on the window 7 s after the outcome (state: $(chrome_state))"
    fi

    # SHARE-17: the app window's package rides drop.start; the Deck's drop is
    # the same path with no target. The dropped file's own fields are 1 of 1.
    if wait_until 40 drop_start_found drop-target.bin; then
        event="$(drop_start_event drop-target.bin)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); sys.exit(0 if e.get("target")=="com.android.settings" and e.get("index")==1 and e.get("count")==1 else 1)' \
            && ok "[SHARE-17] DROP an app window's drop names its package (index 1 of 1)" \
            || bad "[SHARE-17] DROP the app window's target/batch is wrong: $event"
    else
        bad "[SHARE-17] DROP no drop.start for the app-window drop"
    fi
    if wait_until 40 drop_start_found deck-drop.bin; then
        event="$(drop_start_event deck-drop.bin)"
        echo "$event" | python3 -c 'import json,sys; e=json.load(sys.stdin); sys.exit(0 if e.get("target") is None and e.get("index")==1 and e.get("count")==1 else 1)' \
            && ok "[SHARE-17] DROP a Deck drop carries no target (the chooser stays)" \
            || bad "[SHARE-17] DROP the Deck drop named a target: $event"
    else
        bad "[SHARE-17] DROP no drop.start for the Deck drop"
    fi
    if wait_until 60 batch_starts; then
        ok "[SHARE-17] DROP ⌘V with a 3-file copy sent 3 drop.start with target and i of 3"
    else
        bad "[SHARE-17] DROP the ⌘V batch did not send 3 drop.start: $(grep -h 'drop.start' "$WORK/events.jsonl" | tail -3)"
    fi
    wait_until 30 batch_results \
        && ok "[SHARE-17] DROP the phone saved all 3 files of the ⌘V batch" \
        || bad "[SHARE-17] DROP not every ⌘V file got a successful drop.result"

    [ "$(e2e_app_pids | wc -l | tr -d ' ')" = "1" ] \
        && ok "DROP the app survived the failed drop (one instance)" \
        || bad "DROP the app died or a second instance appeared"
    stop_app
}

# check_drop_sources — SHARE-18 (docs/design/dragdrop.md): a drag carrying image
# data and one carrying an http(s) link become files for the existing drop path;
# a text/html answer refuses with the spec's copy and the drop pill. The refusal
# is captured light and dark for review. A file promise needs a real
# NSFilePromiseReceiver, which the scripted input cannot make: K2 covers both
# delivery and the 30 s silence.
check_drop_sources() {
    clean
    local shots="$ROOT/.work/paste-drop"
    mkdir -p "$shots"
    python3 - "$WORK" <<'PY'
import os, struct, sys, zlib
work = sys.argv[1]
serve = os.path.join(work, "http")
os.makedirs(serve, exist_ok=True)
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
rows = b"".join(b"\x00" + bytes((x * 7 + y * 13) % 256 for x in range(32 * 3)) for y in range(32))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 32, 32, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(os.path.join(serve, "source.png"), "wb").write(png)
open(os.path.join(serve, "page.html"), "w").write("<html><body>not an image</body></html>")
PY
    local http_port
    http_port="$(python3 - <<'PY'
import socket
s = socket.socket()
s.bind(("127.0.0.1", 0))
print(s.getsockname()[1])
s.close()
PY
)"
    ( cd "$WORK/http" && python3 -m http.server "$http_port" --bind 127.0.0.1 \
        > "$WORK/http.log" 2>&1 ) &
    local http_pid=$!
    trap 'kill $http_pid 2>/dev/null; wait $http_pid 2>/dev/null; trap - RETURN' RETURN
    python3 - "$http_port" <<'PY'
import socket, sys, time
port = int(sys.argv[1])
for _ in range(100):
    s = socket.socket(); s.settimeout(0.1)
    try:
        s.connect(("127.0.0.1", port)); s.close(); sys.exit(0)
    except OSError:
        time.sleep(0.05)
    finally:
        s.close()
sys.exit(1)
PY
    [ $? = 0 ] || { bad "DROP-SOURCES: the local server did not start"; return 1; }

    drop_named() {
        python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
name = sys.argv[2]
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "drop" and e.get("ok") and e.get("files") \
            and e["files"][0].get("name") == name:
        print(json.dumps(e)); sys.exit(0)
sys.exit(1)
PY
    }
    drop_has() { drop_named "$1" >/dev/null; }
    no_drop_named() { ! drop_named "$1" >/dev/null; }
    png_size() { wc -c < "$WORK/http/source.png" | tr -d ' '; }

    # phase APPEARANCE TAG
    drop_sources_phase() {
        local appearance="$1" tag="$2"
        rm -f "$WORK/events.jsonl" "$WORK/chrome.txt"
        FAKE_ARGS="" start_fake || return 1
        printf '%s\n' \
            "dropimage $WORK/http/source.png" "wait 8" \
            "dropurl http://127.0.0.1:$http_port/source.png" "wait 5" \
            "dropurl http://127.0.0.1:$http_port/page.html" "wait 2" \
            > "$WORK/drop-sources.txt"
        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
            --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
            --debug-input-script "$WORK/drop-sources.txt"
        if ! wait_until 30 chrome_has "frame="; then
            bad "DROP-SOURCES $tag: no app window"; stop_app; stop_fakephone; return 1
        fi
        local size
        size="$(png_size)"
        if wait_until 40 drop_has "Image.png"; then
            drop_named "Image.png" | python3 -c 'import json,sys; f=json.load(sys.stdin)["files"][0]; sys.exit(0 if f.get("mime")=="image/png" and f.get("size")==int(sys.argv[1]) else 1)' "$size" \
                && ok "[SHARE-18] DROP-SOURCES $tag: image data became Image.png (${size} bytes, image/png)" \
                || bad "DROP-SOURCES $tag: Image.png has the wrong size or MIME"
        else
            bad "DROP-SOURCES $tag: the phone never received Image.png"
        fi
        if wait_until 40 drop_has "source.png"; then
            drop_named "source.png" | python3 -c 'import json,sys; f=json.load(sys.stdin)["files"][0]; sys.exit(0 if f.get("mime")=="image/png" and f.get("size")==int(sys.argv[1]) else 1)' "$size" \
                && ok "[SHARE-18] DROP-SOURCES $tag: the link's image became source.png (${size} bytes, image/png)" \
                || bad "DROP-SOURCES $tag: source.png has the wrong size or MIME"
        else
            bad "DROP-SOURCES $tag: the phone never received the image link"
        fi
        if wait_until 30 chrome_has "drop_refusal=not_image"; then
            chrome_has "drop_pill=shown" \
                && ok "[SHARE-18] DROP-SOURCES $tag: a text/html answer showed the refusal pill" \
                || bad "DROP-SOURCES $tag: the refusal token has no pill"
            screenshot 900 "$shots/drop-refusal-$tag.png" \
                && ok "[SHARE-18] DROP-SOURCES $tag: refusal screenshot" \
                || bad "DROP-SOURCES $tag: no refusal screenshot"
        else
            bad "DROP-SOURCES $tag: no not_image refusal (state: $(chrome_state))"
        fi
        no_drop_named "page.html" \
            && ok "[SHARE-18] DROP-SOURCES $tag: the text/html answer sent no file" \
            || bad "DROP-SOURCES $tag: the text/html answer was sent as a file"
        stop_app
        stop_fakephone
        wait_until 5 no_fakephone
    }

    for spec in ${PD_E2E_DROP_SOURCE_PHASES:-light dark}; do
        drop_sources_phase "$spec" "$spec"
    done

    say "screenshots: $shots/drop-refusal-{light,dark}.png"
}

# check_paste — ⌘V with an image (SHARE-16, docs/design/dragdrop.md). The image
# goes to the phone as clip.image.*; the fake's `clip.image.done` is the gate for
# exactly one KEY 279 (no meta). Without an answer the timeout sends no key and
# shows the failure pill. The three pill states are captured light and dark for
# review (the pasteboard is saved and put back, text only, as check_clip does).
check_paste() {
    clean
    local saved="$WORK/pasteboard.saved" shots="$ROOT/.work/paste-drop"
    mkdir -p "$shots"
    pbpaste > "$saved" 2>/dev/null
    trap 'pbcopy < "$saved" 2>/dev/null; trap - RETURN' RETURN
    python3 - "$WORK/paste.png" <<'PY2'
import struct, sys, zlib
def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xffffffff)
rows = b"".join(b"\x00" + bytes((x * 5 + y * 11) % 256 for x in range(48 * 3)) for y in range(48))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 48, 48, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY2

    printf '%s\n' "pasteimage $WORK/paste.png" "keyraw cmd+v" "wait 9" > "$WORK/paste.txt"

    paste_key_count() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
count = 0
for line in open(sys.argv[1]):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("ev") == "input" and e.get("kind") == "key" and e.get("action") == 0 \
            and e.get("keycode") == 279 and e.get("meta") == 0:
        count += 1
print(count)
PY
    }
    one_paste_key() { [ "$(paste_key_count)" = "1" ]; }
    no_paste_key() { [ "$(paste_key_count)" = "0" ]; }
    clip_seen() { grep -q '"dir":"rx".*"paste":true' "$WORK/events.jsonl" 2>/dev/null; }

    # phase APPEARANCE done|none TAG
    paste_phase() {
        local appearance="$1" expect="$2" tag="$3"
        rm -f "$WORK/events.jsonl" "$WORK/chrome.txt"
        if [ "$expect" = "done" ]; then
            FAKE_ARGS="--clip-done-delay 2"
        else
            FAKE_ARGS="--no-clip-done"
        fi
        start_fake || return 1
        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
            --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
            --debug-input-script "$WORK/paste.txt"
        if ! wait_until 30 chrome_has "frame="; then
            bad "PASTE $tag: no app window"; stop_app; stop_fakephone; return 1
        fi
        if ! wait_until 15 clip_seen; then
            bad "PASTE $tag: the phone never received the image (paste flag missing)"; \
                stop_app; stop_fakephone; return 1
        fi
        if [ "$expect" = "done" ]; then
            if wait_until 5 chrome_has "paste_pill=pasting"; then
                chrome_has "paste_button=0" \
                    && ok "[SHARE-16] PASTE $tag: the Pasting pill has no button" \
                    || bad "PASTE $tag: the Pasting pill offered a button"
                screenshot 900 "$shots/paste-pasting-$tag.png" \
                    && ok "[SHARE-16] PASTE $tag: the Pasting pill is up while the phone writes the clip" \
                    || bad "PASTE $tag: no Pasting screenshot"
            else
                bad "PASTE $tag: no Pasting pill"
            fi
            if wait_until 15 one_paste_key; then
                ok "[SHARE-16] PASTE $tag: the confirmation sent exactly one KEY 279 with no meta"
            else
                bad "PASTE $tag: no single KEY 279 after clip.image.done ($(paste_key_count) keys)"
            fi
            sleep 1
            [ "$(paste_key_count)" = "1" ] \
                && ok "[SHARE-16] PASTE $tag: the paste sends one key, never a repeat" \
                || bad "PASTE $tag: the paste repeated its key"
            wait_until 5 chrome_has "paste_pill=pasted" \
                && screenshot 900 "$shots/paste-pasted-$tag.png" \
                && ok "[SHARE-16] PASTE $tag: the Image pasted pill and its Share button" \
                || bad "PASTE $tag: no Image pasted pill"
            chrome_has "paste_button=1" \
                && ok "[SHARE-16] PASTE $tag: the outcome pill's one button is reachable" \
                || bad "PASTE $tag: the outcome pill has no button"
        else
            # The 3 s wait passes with no answer: the failure pill, and not one key.
            if wait_until 10 chrome_has "paste_pill=failed"; then
                screenshot 900 "$shots/paste-failed-$tag.png"
                ok "[SHARE-16] PASTE $tag: no confirmation showed the Nothing pasted pill"
            else
                bad "PASTE $tag: no failure pill after the timeout (state: $(chrome_state))"
            fi
            no_paste_key \
                && ok "[SHARE-16] PASTE $tag: the timeout sent no key" \
                || bad "PASTE $tag: a key was sent without a confirmation"
            chrome_has "paste_button=1" \
                && ok "[SHARE-16] PASTE $tag: the failure pill's Share button is there" \
                || bad "PASTE $tag: the failure pill has no button"
        fi
        stop_app
        stop_fakephone
        wait_until 5 no_fakephone
    }

    for spec in ${PD_E2E_PASTE_PHASES:-light:done dark:done light:none dark:none}; do
        paste_phase "${spec%%:*}" "${spec##*:}" "${spec%%:*}"
    done

    say "screenshots: $shots/paste-pasting-{light,dark}.png $shots/paste-pasted-{light,dark}.png $shots/paste-failed-{light,dark}.png"
}

# check_share — the "Open on Phone" Share extension (docs/design/links.md).
# K6: the e2e bundle carries Share.appex under its own id, signs strictly, and PlugInKit
# lists it while registered. K7a: the extension's hand-off code (share-driver handoff)
# sends a link found in shared text -> link.open; non-link text sends nothing.
# K7b: the real sandboxed extension through AppKit's share services (the same entry
# the Share menu uses; the menu UI itself is not scripted) -> link.open.
check_share() {
    clean
    local appex="$E2E_BUNDLE/Contents/PlugIns/Share.appex"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$appex/Contents/Info.plist" 2>/dev/null)" = "com.apple.share-services" ] \
        && [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$appex/Contents/Info.plist" 2>/dev/null)" = "$SHARE_ID" ] \
        && ok "[SHARE-9] SHARE bundle has Share.appex ($SHARE_ID, com.apple.share-services)" \
        || bad "[SHARE-9] SHARE Share.appex missing or wrong Info.plist"
    codesign --verify --deep --strict "$E2E_BUNDLE" 2>/dev/null \
        && codesign -d --entitlements - "$appex" 2>/dev/null | grep -q app-sandbox \
        && ok "[SHARE-9] SHARE codesign --deep --strict passes; the extension is sandboxed" \
        || bad "[SHARE-9] SHARE codesign verify failed or the extension is not sandboxed"

    "$LSREGISTER" -f "$E2E_BUNDLE" >/dev/null 2>&1
    pluginkit -a "$appex" >/dev/null 2>&1
    pluginkit -e use -i "$SHARE_ID" >/dev/null 2>&1
    wait_until 10 share_listed \
        && ok "[SHARE-9] SHARE pluginkit lists $SHARE_ID" || bad "[SHARE-9] SHARE pluginkit does not list $SHARE_ID"

    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 120
    authenticated() { events_have '"state":"auth_ok"' || events_have '"state":"paired"'; }
    wait_until 30 authenticated \
        || { bad "SHARE the app never authenticated"; stop_app; stop_fakephone; unregister_share; return 1; }

    link_event() { grep -F '"ev": "link"' "$WORK/events.jsonl" 2>/dev/null | grep -qF "\"url\": \"$1\"" \
        || grep -F '"ev":"link"' "$WORK/events.jsonl" 2>/dev/null | grep -qF "\"url\":\"$1\""; }

    "$SHAREBIN" handoff "$E2E_BUNDLE" "look at https://example.com/handoff please" > "$WORK/share-a.log" 2>&1
    wait_until 20 link_event "https://example.com/handoff" \
        && ok "[SHARE-9] SHARE hand-off: text with a link -> fakephone logs link.open" \
        || bad "[SHARE-9] SHARE hand-off did not reach the phone ($(cat "$WORK/share-a.log"))"
    ! "$SHAREBIN" handoff "$E2E_BUNDLE" "no link in here" >/dev/null 2>&1 \
        && ! "$SHAREBIN" handoff "$E2E_BUNDLE" "file:///etc/hosts" >/dev/null 2>&1 \
        && ok "[SHARE-7] SHARE hand-off refuses text without a link and file: URLs" \
        || bad "[SHARE-7] SHARE hand-off accepted non-link text or a file: URL"

    "$SHAREBIN" service "$SHARE_TITLE" "https://example.com/extension" > "$WORK/share-b.log" 2>&1
    wait_until 20 link_event "https://example.com/extension" \
        && ok "[SHARE-9] SHARE the sandboxed extension -> fakephone logs link.open" \
        || bad "[SHARE-9] SHARE the extension did not reach the phone ($(tr '\n' ' ' < "$WORK/share-b.log"))"

    [ "$(e2e_app_pids | wc -l | tr -d ' ')" = "1" ] && ! pgrep -fx "$APP" >/dev/null \
        && ok "[SHARE-9] SHARE the links went to the running e2e app (one instance)" \
        || bad "[SHARE-9] SHARE the hand-off started another Contigua instance"
    pkill -fx "$APP" >/dev/null 2>&1
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
    unregister_share
    wait_until 10 eval '! share_listed' \
        && ok "[SHARE-9] SHARE $SHARE_ID unregistered after the check" || bad "[SHARE-9] SHARE $SHARE_ID still registered"
}
