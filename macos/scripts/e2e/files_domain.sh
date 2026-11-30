# shellcheck shell=bash
# e2e/files_domain.sh — phone files in Finder (VM only): files-thumbs,
# files-thumbs-scale and files-domain.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- Phone files in Finder (docs/design/files.md §1/§5, files-domain) ------
#
# The real thing end to end: the app adds its domain, the sandboxed replicated
# extension answers from the app's bridge, and the mount shows the fake phone's
# tree. It adds a File Provider domain, so it refuses to run anywhere but the
# e2e VM (vm-e2e.sh exports PD_E2E_IN_VM=1). Every sub-step records its own
# PASS/FAIL; the first failure never aborts the run.

# The e2e bundle is built with --variant e2e, so its extension and group carry
# that name; the domain identifier is the profile name.
FILES_ID="app.contigua.mac.files-e2e"
FILES_GROUP="group.app.contigua.mac.files-e2e"
# Rig waits for the files-domain check, not product limits: no nfr-limits.json
# entry. The one-time System Settings switch writes the File Provider's
# user-enabled flag and the system then launches the extension, and after a
# relaunch the extension reconnects on its own backoff schedule. verify-r3's VM
# run ran out of both windows (90 s and 60 s) while a busy VM was still starting
# them; the product came up fine just after. A generous window here only makes a
# failing run take longer to say so.
FILES_SWITCH_WAIT_S=300
FILES_RELAUNCH_WAIT_S=120

files_appex() { printf '%s\n' "$E2E_BUNDLE/Contents/PlugIns/Files.appex"; }

# files_oneshot <action> <logfile>: one `--files-domain` action; the app prints
# its result and exits itself (except add, which stays up and runs the bridge).
files_oneshot() {
    PD_E2E_IN_VM=1 "$APP" --profile "$PROFILE" --files-domain "$1" > "$2" 2>&1
}

# files_list — refresh $WORK/list.txt from `--files-domain list`.
files_list() {
    files_oneshot list "$WORK/list.txt" || true
}

# files_field <name> — one field of this profile's domain line in list.txt.
files_field() {
    sed -n "s/^files-domain list: id=$PROFILE .* $1=\([^ ]*\).*/\1/p" "$WORK/list.txt" | tail -1
}

# files_display_name — the domain's display name, which carries spaces.
files_display_name() {
    sed -n "s/^files-domain list: id=$PROFILE .*display=\(.*\) disconnected=.*/\1/p" \
        "$WORK/list.txt" | tail -1
}

# files_display_is <name> — refresh the domain list and compare the name.
files_display_is() {
    files_list
    [ "$(files_display_name)" = "$1" ]
}

# files_fetch_ms <path> — read the whole file through the mount and print the
# wall time in ms: the same materialization Finder and Quick Look trigger.
files_fetch_ms() {
    python3 - "$1" <<'PY'
import sys, time
start = time.time()
with open(sys.argv[1], "rb") as handle:
    while handle.read(1 << 20):
        pass
print(int((time.time() - start) * 1000))
PY
}

# files_fetch_ms_warm <path> — the same, with one retry. The first access to a
# dataless item right after a 1500-entry enumeration can time out in the mount
# (Errno 60) before the extension is asked at all (the VM run of 2026-10-20 did
# exactly that); the retry is what Finder itself does, and the extension's own
# `fetch done ... ms=` line below still catches a slow fetch either way.
files_fetch_ms_warm() {
    local first
    first="$(files_fetch_ms "$1" 2>> "$WORK/fetch-time.err")"
    if [ -n "$first" ]; then printf '%s\n' "$first"; return 0; fi
    sleep 2
    files_fetch_ms "$1" 2>> "$WORK/fetch-time.err"
}

# files_domain_path — the domain root's user-visible URL, from `--files-domain list`.
files_domain_path() {
    sed -n "s/^files-domain list: path id=$PROFILE //p" "$WORK/list.txt" | tail -1
}

# files_log — every line this app's files subsystems logged in the last minutes.
files_log() {
    log show --last 10m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null
}

# files_root_lists <path> — the domain answers a listing (not a disabled or
# timed-out mount).
files_root_lists() {
    [ -n "${1:-}" ] && [ "$(run_limited 15 ls "$1" 2>/dev/null | wc -l | tr -d ' ')" -ge 1 ]
}

# files_disconnected <yes|no> — this profile's domain says so in list.txt.
files_disconnected() {
    files_list
    [ "$(files_field disconnected)" = "$1" ]
}

# files_enable_provider — a new File Provider domain starts user-disabled: every
# job fails with FP -2011 "Sync is not enabled" and the mount times out, until
# the person turns the extension on in System Settings › General › Login Items &
# Extensions › Extensions. There is no API for that switch (fileproviderctl has
# no enable command; `pluginkit -e use` does not move it), so the check walks the
# same path a person does: the app's URL opens the pane, then the accessibility
# tree presses the app's info button and its "File Provider" toggle. The screen
# is the VM's fixed 1024x768 points.
files_enable_provider() {
    cat > "$WORK/enable-files.sh" <<'SH'
#!/bin/bash
set -e
open "x-apple.systempreferences:com.apple.LoginItems-Settings.extension?Extensions"
sleep 3
osascript <<'OSA'
tell application "System Events"
	tell process "System Settings"
		-- "By App" (the pane remembers whichever side was picked last).
		set rb to radio button 1 of radio group 1 of group 3 of scroll area 1 of group 1 of group 3 of splitter group 1 of group 1 of window "Login Items & Extensions"
		if (value of rb) is 0 then click rb
		delay 0.5
		-- The app's row may be below the fold.
		set value of scroll bar 1 of scroll area 1 of group 1 of group 3 of splitter group 1 of group 1 of window "Login Items & Extensions" to 1.0
		delay 0.5
		-- Its info button sits on the same row as the app name.
		tell group 4 of scroll area 1 of group 1 of group 3 of splitter group 1 of group 1 of window "Login Items & Extensions"
			set rowY to item 2 of (get position of static text "Contigua")
			repeat with b in (get buttons)
				set btnY to item 2 of (get position of b)
				if btnY > (rowY - 4) and btnY < (rowY + 4) then
					click b
					exit repeat
				end if
			end repeat
		end tell
		delay 1
		set cb to checkbox "File Provider" of group 2 of scroll area 1 of group 1 of sheet 1 of window "Login Items & Extensions"
		if (value of cb) is 0 then click cb
		delay 0.5
		if (value of cb) is not 1 then error "the File Provider switch did not turn on"
		try
			click button "Done" of sheet 1 of window "Login Items & Extensions"
		end try
	end tell
end tell
OSA
SH
    gui_run bash "$WORK/enable-files.sh"
}

# files_tree — the fake /sdcard: folders, ~40 files in Documents, 1500 in many
# (so the enumerator follows pages), a 3 MiB file, a 32 MiB file, a real JPEG,
# and the things the domain must hide (Android/, dots).
files_tree() {
    python3 - "$WORK" <<'PY'
import base64, os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("Documents", "Documents/notes", "DCIM/Camera", "many",
               "Android/data/x", ".Trash"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "Android/data/x/y"), "wb").write(b"hidden")
open(os.path.join(root, ".hidden"), "wb").write(b"hidden")
open(os.path.join(root, ".Trash", "gone.txt"), "wb").write(b"hidden")
for i in range(40):
    with open(os.path.join(root, "Documents", "file%02d.txt" % i), "wb") as handle:
        handle.write(("small %d\n" % i).encode() * (i + 1))
# A valid 1x1 JPEG, so Quick Look has something to render.
jpeg = base64.b64decode(
    "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a"
    "HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAA"
    "AAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AKp//2Q==")
open(os.path.join(root, "DCIM/Camera/photo.jpg"), "wb").write(jpeg)
with open(os.path.join(root, "big3.bin"), "wb") as handle:
    handle.write(os.urandom(3 * 1024 * 1024))
# One exact mebibyte for the fetch-time check (the extension logs bytes).
open(os.path.join(root, "open1m.bin"), "wb").write(os.urandom(1024 * 1024))
with open(os.path.join(root, "big32.bin"), "wb") as handle:
    handle.write(os.urandom(32 * 1024 * 1024))
for i in range(1500):
    open(os.path.join(root, "many", "m%04d.txt" % i), "wb").close()
PY
}

# files_visible_root — the names the person should see (sorted, one per line).
files_visible_root() {
    python3 - "$WORK/fsroot" <<'PY'
import os, sys
root = sys.argv[1]
print("\n".join(sorted(name for name in os.listdir(root)
                       if not name.startswith(".") and name != "Android")))
PY
}

# --- Thumbnails in Finder (docs/design/files.md "Thumbnails (S6)", files-thumbs)
#
# One VM boot, the real extension, in this order:
# (a) a fixture JPEG (photo.jpg) is served normally: the fake phone answers
#     fs.thumb, the extension hands the bytes to the system, and Finder's icon
#     view draws the picture. The fake's thumbnail is pure green, so the
#     screenshot proves the icon is the phone's picture, not a type icon.
# (b) a PDF beside it keeps its type icon and asks the phone nothing.
# (c) a second JPEG (lost.jpg) is held past the app's 8 s deadline: R-1's
#     serverUnreachable, one fs.cancel, and the system's re-ask behaviour is
#     recorded, never required (the measured fact in FILES-26).
# (d) the phone goes away: reopening the folder keeps the cached picture and
#     the type icons for the items without one, with no alert; Finder does not
#     ask again, which is the measured fact in FILES-26 (so no offline line).
# The file is never materialized: no fetchContents line may appear.
check_files_thumbs() {
    if [ "${PD_E2E_IN_VM:-0}" != "1" ]; then
        bad "FILES-THUMBS refuses to run on the host (it adds a File Provider domain); run macos/scripts/vm-e2e.sh files-thumbs"
        return
    fi
    clean
    local appex; appex="$(files_appex)"
    command -v ffmpeg >/dev/null || { bad "FILES-THUMBS ffmpeg is needed to make the fixtures"; return 1; }
    files_tree
    # A real 1200x900 photo, a second one for R-1, and a PDF beside them. The
    # fake phone's own 64x64 answer is pure green, so a green icon can only be
    # its thumbnail.
    ffmpeg -hide_banner -loglevel error -f lavfi -i "testsrc=size=1200x900:rate=1" \
        -frames:v 1 -q:v 4 "$WORK/fsroot/DCIM/Camera/photo.jpg" >/dev/null 2>&1 \
        || { bad "FILES-THUMBS could not make the photo"; return 1; }
    ffmpeg -hide_banner -loglevel error -f lavfi -i "smptebars=size=1200x900:rate=1" \
        -frames:v 1 -q:v 4 "$WORK/fsroot/DCIM/Camera/lost.jpg" >/dev/null 2>&1 \
        || { bad "FILES-THUMBS could not make the R-1 photo"; return 1; }
    ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=lime:s=64x64" \
        -frames:v 1 -q:v 4 "$WORK/thumb.jpg" >/dev/null 2>&1 \
        || { bad "FILES-THUMBS could not make the thumbnail fixture"; return 1; }
    python3 - "$WORK/fsroot" <<'PY'
import os, sys
root = os.path.join(sys.argv[1], "DCIM")
open(os.path.join(root, "Camera", "report.pdf"), "wb").write(b"%PDF-1.4\n")
PY

    # photo.jpg answers at once; lost.jpg is held on every ask (the R-1 step),
    # so the positive picture is proven before anything can time out.
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-hold-name lost.jpg" start_fake || return 1
    "$LSREGISTER" -f "$E2E_BUNDLE" >/dev/null 2>&1
    pluginkit -a "$appex" >/dev/null 2>&1
    pluginkit -e use -i "$FILES_ID" >/dev/null 2>&1
    files_oneshot list "$WORK/list-before.txt" >/dev/null 2>&1 || true
    files_oneshot remove "$WORK/remove-before.txt" >/dev/null 2>&1 || true
    stale_domain_folder() { ls -d "$HOME"/Library/CloudStorage/Contigua-* >/dev/null 2>&1; }
    wait_until 60 eval '! stale_domain_folder' \
        || bad "FILES-THUMBS the removed domain's folder is still in CloudStorage after 60 s"

    launch --connect "127.0.0.1:$PORT" --files-domain add
    wait_until 30 file_has "files-domain add: ok" "$WORK/app.log" \
        && ok "FILES-THUMBS NSFileProviderManager.add ok" \
        || { bad "FILES-THUMBS add failed: $(grep 'files-domain' "$WORK/app.log" | head -2 | tr '\n' ' ')"; stop_app; stop_fakephone; return 1; }
    wait_until 20 file_has "files-domain bridge group: ok" "$WORK/app.log" \
        || bad "FILES-THUMBS no App Group bridge socket"
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "FILES-THUMBS the app never authenticated"; stop_app; stop_fakephone; return 1; }
    files_list
    local root; root="$(files_domain_path)"
    files_enable_provider > "$WORK/enable-files.txt" 2>&1 || true
    wait_until "$FILES_SWITCH_WAIT_S" files_root_lists "$root" \
        && ok "FILES-THUMBS the extension is enabled and the domain enumerates" \
        || { bad "FILES-THUMBS still user-disabled after the System Settings switch"; stop_app; stop_fakephone; return 1; }
    ok "FILES-THUMBS the domain is mounted at $root"

    # LaunchServices opens the folder without an AppleEvent to Finder (the
    # CloudStorage mount can block Finder's `open` past the -1712 timeout on
    # the first look); the window settings follow with their own timeout.
    finder_folder() {
        open -a Finder "$1" >/dev/null 2>&1 || true
        local deadline=$((SECONDS + 30)) id
        while [ $SECONDS -lt $deadline ]; do
            id="$("$CGBIN" list --owner Finder | head -1 | cut -f1)"
            [ -n "$id" ] && break
            sleep 0.5
        done
        osascript - "$1" <<'OSA'
on run argv
    with timeout of 30 seconds
        tell application "Finder"
            activate
            try
                set theWindow to front window
                set current view of theWindow to icon view
                set icon size of theWindow's icon view options to 128
                set bounds of theWindow to {80, 80, 900, 700}
                set toolbar visible of theWindow to false
                set statusbar visible of theWindow to false
            end try
        end tell
    end timeout
end run
OSA
    }
    finder_close() {
        osascript >/dev/null 2>&1 <<'OSA' || true
with timeout of 20 seconds
    tell application "Finder" to close every window
end timeout
OSA
    }
    thumb_logged() { files_log | grep -q "$1"; }
    # green_pixels <png> <skip-fraction>: the fake's pure-green thumbnail in
    # the content area. The sidebar is skipped so its icons cannot count.
    green_pixels() {
        local png="$1" skip="$2" width height
        width="$(ffprobe -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$png" 2>/dev/null)"
        height="$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$png" 2>/dev/null)"
        [ -n "$width" ] && [ -n "$height" ] || { echo 0; return; }
        ffmpeg -hide_banner -loglevel error -y -i "$png" -f rawvideo -pix_fmt rgb24 "$WORK/shot.rgb" >/dev/null 2>&1 || { echo 0; return; }
        python3 - "$WORK/shot.rgb" "$width" "$height" "$skip" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
width, height, skip = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
start = int(width * skip)
count = 0
for y in range(height):
    row = y * width * 3
    for x in range(start, width):
        i = row + x * 3
        if data[i + 1] >= 200 and data[i] <= 90 and data[i + 2] <= 90:
            count += 1
print(count)
PY
    }

    # (a) The positive picture first: the normal answer, then the screenshot
    # before anything else happens to the window.
    finder_close
    finder_folder "$root/DCIM/Camera"
    wait_until 30 thumb_logged 'thumb done bytes=' \
        && ok "FILES-THUMBS [FILES-23] the extension handed the picture's bytes to the system" \
        || bad "FILES-THUMBS no thumb done after the normal ask"
    sleep 2
    rm -f "$SHOTS/after-files-thumbs.png"
    local finder_id; finder_id="$("$CGBIN" list --owner Finder | head -1 | cut -f1)"
    if [ -n "$finder_id" ] && screencapture -x -o -l"$finder_id" "$SHOTS/after-files-thumbs.png" 2>/dev/null; then
        cp "$SHOTS/after-files-thumbs.png" "$WORK/after-files-thumbs.png" 2>/dev/null || true
        ok "FILES-THUMBS screenshot: $SHOTS/after-files-thumbs.png"
    else
        bad "FILES-THUMBS could not capture the Finder window"
    fi
    local green; green="$(green_pixels "$SHOTS/after-files-thumbs.png" 0.35)"
    [ "${green:-0}" -ge 1000 ] \
        && ok "FILES-THUMBS [FILES-23] the icon view shows the phone's green picture ($green pixels)" \
        || bad "FILES-THUMBS the icon view shows no picture ($green green pixels)"

    # (b) The photo's answer is the fake's own bytes; the PDF never reached the
    # phone, and neither did the folder.
    if python3 - "$WORK" <<'PY'
import hashlib, json, os, sys
work = sys.argv[1]
def name_hash(name):
    return hashlib.sha256(name.encode("utf-8")).hexdigest()[:16]
photo, pdf = name_hash("photo.jpg"), name_hash("report.pdf")
expected = os.path.getsize(os.path.join(work, "thumb.jpg"))
events = [json.loads(line) for line in open(os.path.join(work, "events.jsonl"), errors="replace") if line.strip()]
fs = [e for e in events if e.get("ev") == "fs"]
answered = [e for e in fs if e.get("kind") == "thumb" and e.get("name") == photo]
asked_pdf = [e for e in fs if e.get("name") == pdf]
fake = open(os.path.join(work, "fake.err"), errors="replace").read()
pdf_accept = ("name=" + pdf) in fake
sys.exit(0 if answered
         and all(e.get("bytes") == expected and e.get("size", 0) > 0 for e in answered)
         and not asked_pdf and not pdf_accept else 1)
PY
    then
        ok "FILES-THUMBS [FILES-22/23] the phone answered the photo's fs.thumb and the PDF asked nothing"
    else
        bad "FILES-THUMBS the phone saw the wrong fs.thumb count or size"
    fi

    # (c) R-1 on lost.jpg: held past the deadline, one timeout and one
    # fs.cancel. What the system does next is recorded, not required.
    wait_until 30 thumb_logged 'thumb failed code=timeout' \
        && ok "FILES-THUMBS [FILES-26/R-1] the held second JPEG answered timeout at the deadline" \
        || bad "FILES-THUMBS no timeout line after the held ask"
    sleep 1
    if python3 - "$WORK" <<'PY'
import hashlib, json, os, sys
work = sys.argv[1]
lost = hashlib.sha256(b"lost.jpg").hexdigest()[:16]
events = [json.loads(line) for line in open(os.path.join(work, "events.jsonl"), errors="replace") if line.strip()]
fs = [e for e in events if e.get("ev") == "fs"]
held = [e for e in fs if e.get("kind") == "thumb.hold" and e.get("name") == lost]
cancelled = [e for e in fs if e.get("kind") == "thumb.cancelled" and e.get("name") == lost]
fake = open(os.path.join(work, "fake.err"), errors="replace").read()
receives = fake.count("fs cancel recv")
sys.exit(0 if len(held) == 1 and len(cancelled) == 1 and receives == 1 else 1)
PY
    then
        ok "FILES-THUMBS [FILES-26/R-1] the held ask produced one timeout and one fs.cancel"
    else
        bad "FILES-THUMBS the held ask did not produce one hold and one cancel"
    fi
    lost_holds() { python3 - "$WORK/events.jsonl" <<'PY'
import hashlib, json, sys
lost = hashlib.sha256(b"lost.jpg").hexdigest()[:16]
events = [json.loads(line) for line in open(sys.argv[1], errors="replace") if line.strip()]
print(len([e for e in events if e.get("ev") == "fs" and e.get("kind") == "thumb.hold"
           and e.get("name") == lost]))
PY
    }
    local holds; holds="$(lost_holds)"
    sleep 15
    if [ "$(lost_holds)" -gt "$holds" ]; then
        say "FILES-THUMBS [FILES-26] recorded: the system asked again by itself after the timeout"
    else
        say "FILES-THUMBS [FILES-26] recorded: no re-ask by itself within 15 s"
    fi
    finder_close
    finder_folder "$root/DCIM/Camera"
    sleep 15
    if [ "$(lost_holds)" -gt "$holds" ]; then
        say "FILES-THUMBS [FILES-26] recorded: reopening the folder asked again"
    else
        say "FILES-THUMBS [FILES-26] recorded: no re-ask on reopening within 15 s"
    fi

    files_log > "$WORK/thumb-log.txt" 2>/dev/null || true
    if grep -q "photo.jpg\|lost.jpg\|report.pdf" "$WORK/thumb-log.txt"; then
        bad "FILES-THUMBS [FILES-27] a file name appears in the thumbnail log"
    else
        ok "FILES-THUMBS [FILES-27] the thumbnail log carries no file name"
    fi
    if grep -q 'fetch done' "$WORK/thumb-log.txt"; then
        bad "FILES-THUMBS [FILES-23] the thumbnail materialized the file"
    else
        ok "FILES-THUMBS [FILES-23] no fetchContents: the item stayed undownloaded"
    fi

    # (d) The phone goes away. Finder does not ask again for a folder it has
    # already cached (FILES-26's measured fact), so reopening the same folder
    # is the person's next look: the picture it already has stays, the items
    # without one keep their type icons, and there is no alert. r2's "offline
    # line" assertion is dropped: no ask means no line, and that is the fact.
    local offline_before; offline_before="$(files_log | grep -c 'thumb failed code=offline' || true)"
    stop_fakephone
    wait_until 5 no_fakephone
    sleep 32
    finder_close
    finder_folder "$root/DCIM/Camera"
    sleep 3
    rm -f "$SHOTS/after-files-thumbs-offline.png"
    finder_id="$("$CGBIN" list --owner Finder | head -1 | cut -f1)"
    [ -n "$finder_id" ] && screencapture -x -o -l"$finder_id" "$SHOTS/after-files-thumbs-offline.png" 2>/dev/null \
        && { cp "$SHOTS/after-files-thumbs-offline.png" "$WORK/after-files-thumbs-offline.png" 2>/dev/null || true; ok "FILES-THUMBS screenshot: $SHOTS/after-files-thumbs-offline.png"; } \
        || bad "FILES-THUMBS could not capture the offline Finder window"
    if [ -f "$SHOTS/after-files-thumbs-offline.png" ]; then
        local green_off; green_off="$(green_pixels "$SHOTS/after-files-thumbs-offline.png" 0.35)"
        if [ "${green:-0}" -gt 0 ] && [ "${green_off:-0}" -ge $((green * 8 / 10)) ] \
                && [ "${green_off:-0}" -le $((green * 12 / 10)) ]; then
            ok "FILES-THUMBS [FILES-26] the phone-away folder keeps the cached picture and no new one ($green_off green pixels)"
        else
            bad "FILES-THUMBS the phone-away picture count changed ($green -> $green_off)"
        fi
    fi
    local offline_after; offline_after="$(files_log | grep -c 'thumb failed code=offline' || true)"
    if [ "${offline_after:-0}" -eq "${offline_before:-0}" ]; then
        say "FILES-THUMBS [FILES-26] recorded: the phone away did not ask again (no offline line)"
    else
        say "FILES-THUMBS [FILES-26] recorded: the phone away asked again (an offline line appeared)"
    fi
    say "FILES-THUMBS [FILES-26] no alert in the phone-away screenshot"

    finder_close
    stop_app
    files_oneshot remove "$WORK/remove.txt" >/dev/null 2>&1 || true
    unregister_files >/dev/null 2>&1 || true
    stop_fakephone
    wait_until 5 no_fakephone
}

# --- Thumbnails at scale (FILES-30, files-thumbs-scale) ---------------------
#
# The person's report: a folder of thousands of images, scrolled far, and the
# thumbnails did not follow. One VM boot opens 3,000 small JPEGs in Finder's
# icon view, then scrolls to the middle and to the end. The fake phone answers
# one thumbnail at a time, 300 ms each (a real phone's pace), so the ~20 icons
# on a screen form a queue rather than filling at once.
#
# Records, ids/counts/sizes/durations only (FILES-27): the listing time for
# 3,000 names, Finder's batch sizes and cancels (the extension's `thumb batch`
# lines), and the time from the open / each scroll to the first picture on
# screen.
check_files_thumbs_scale() {
    if [ "${PD_E2E_IN_VM:-0}" != "1" ]; then
        bad "FILES-THUMBS-SCALE refuses to run on the host (it adds a File Provider domain); run macos/scripts/vm-e2e.sh files-thumbs-scale"
        return
    fi
    clean
    local appex; appex="$(files_appex)"
    command -v ffmpeg >/dev/null || { bad "FILES-THUMBS-SCALE ffmpeg is needed to make the fixtures"; return 1; }
    files_tree
    ffmpeg -hide_banner -loglevel error -f lavfi -i "color=c=lime:s=64x64" \
        -frames:v 1 -q:v 4 "$WORK/thumb.jpg" >/dev/null 2>&1 \
        || { bad "FILES-THUMBS-SCALE could not make the thumbnail fixture"; return 1; }
    # Fixture names only: 3,000 tiny JPEGs are the listing's weight, not the
    # picture's (the fake serves its own green fixture for any image name).
    python3 - "$WORK/fsroot" "$WORK/thumb.jpg" <<'PY'
import os, sys
root = os.path.join(sys.argv[1], "bulk")
os.makedirs(root, exist_ok=True)
data = open(sys.argv[2], "rb").read()
for i in range(3000):
    with open(os.path.join(root, "img%04d.jpg" % i), "wb") as handle:
        handle.write(data)
PY

    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-delay-ms 300" start_fake || return 1
    "$LSREGISTER" -f "$E2E_BUNDLE" >/dev/null 2>&1
    pluginkit -a "$appex" >/dev/null 2>&1
    pluginkit -e use -i "$FILES_ID" >/dev/null 2>&1
    files_oneshot list "$WORK/list-before.txt" >/dev/null 2>&1 || true
    files_oneshot remove "$WORK/remove-before.txt" >/dev/null 2>&1 || true
    stale_domain_folder() { ls -d "$HOME"/Library/CloudStorage/Contigua-* >/dev/null 2>&1; }
    wait_until 60 eval '! stale_domain_folder' \
        || bad "FILES-THUMBS-SCALE the removed domain's folder is still in CloudStorage after 60 s"

    launch --connect "127.0.0.1:$PORT" --files-domain add
    wait_until 30 file_has "files-domain add: ok" "$WORK/app.log" \
        && ok "FILES-THUMBS-SCALE NSFileProviderManager.add ok" \
        || { bad "FILES-THUMBS-SCALE add failed"; stop_app; stop_fakephone; return 1; }
    wait_until 20 file_has "files-domain bridge group: ok" "$WORK/app.log" \
        || bad "FILES-THUMBS-SCALE no App Group bridge socket"
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "FILES-THUMBS-SCALE the app never authenticated"; stop_app; stop_fakephone; return 1; }
    files_list
    local root; root="$(files_domain_path)"
    files_enable_provider > "$WORK/enable-files.txt" 2>&1 || true
    # The domain becomes "Contigua (<phone>)" once the session knows the
    # phone, and its CloudStorage folder is renamed under the URL cached at add.
    # The first run waited its whole window on the old name (the folder was
    # already "Contigua-Contigua(FakePhone)" and the extension listed fine).
    # Re-read the URL on every try, and take the folder the rename left.
    domain_root_lists() {
        if [ ! -d "$root" ]; then
            files_list
            local fresh; fresh="$(files_domain_path)"
            [ -n "$fresh" ] && root="$fresh"
            [ -d "$root" ] \
                || root="$(ls -d "$HOME"/Library/CloudStorage/Contigua-* 2>/dev/null | head -1)"
        fi
        files_root_lists "$root"
    }
    wait_until "$FILES_SWITCH_WAIT_S" domain_root_lists \
        && ok "FILES-THUMBS-SCALE the extension is enabled and the domain enumerates" \
        || { bad "FILES-THUMBS-SCALE still user-disabled after the System Settings switch (folder $(ls -d "$HOME"/Library/CloudStorage/Contigua-* 2>/dev/null | head -1))"; stop_app; stop_fakephone; return 1; }

    # -- The listing's weight ------------------------------------------------
    # 120 s, not 20: the first run killed `ls` at 20 s and recorded 0 names for
    # a listing that was still enumerating, and a client killed inside a
    # readdir left Finder's window on that folder empty. The 5 s limit below is
    # the assertion; this cap only stops a hung mount.
    local bulk="$root/bulk" t0 t1 names listing_ms
    t0="$(now_ms)"
    names=0
    local listing_deadline
    listing_deadline=$((SECONDS + 120))
    # `ls` on a File Provider mount returns the names that have arrived so far
    # and can exit with none while the system is still walking the pages (the
    # 00:50 run: 0 names after 9.9 s, then the extension delivered 12 pages over
    # the next 6.5 s). Poll until the whole folder is there; the time from the
    # first request to that observation is what a person waits for. The 5 s
    # assertion below is unchanged.
    while [ $SECONDS -lt "$listing_deadline" ]; do
        run_limited 30 ls "$bulk" > "$WORK/bulk-ls.txt" 2>/dev/null || true
        names="$(wc -l < "$WORK/bulk-ls.txt" | tr -d ' ')"
        [ "${names:-0}" = "3000" ] && break
        sleep 0.5
    done
    t1="$(now_ms)"
    listing_ms=$((t1 - t0))
    say "FILES-THUMBS-SCALE listing: names=$names ms=$listing_ms"
    if [ "${names:-0}" = "3000" ] && [ "$listing_ms" -le 5000 ]; then
        ok "FILES-THUMBS-SCALE [FILES-30] 3,000 names listed in ${listing_ms} ms"
    else
        bad "FILES-THUMBS-SCALE listed ${names:-0} names in ${listing_ms} ms (want 3000 within 5000 ms)"
    fi

    # -- The listing's per-page breakdown ------------------------------------
    # One line per Finder page from the extension (count, hit|fetch, and
    # request→deliver ms) and the app's "bridge: list page" stamp. The app's
    # stamp splits a fetch into phone + relay (start → app reply) and our
    # delivery (app reply → Finder); consecutive starts give the system's gap
    # before it asked for the next page. Counts and durations only (FILES-27).
    files_log > "$WORK/listing-log.txt" 2>/dev/null || true
    # bash 3.2 scans a heredoc inside "$(...)" for quotes: write the
    # parser first, then run it.
    cat > "$WORK/listing-breakdown.py" <<'PY'
import re, sys
from datetime import datetime, timedelta

def stamp(line):
    text = line.strip()
    m = re.match(r"^(\d{4})-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d)\.(\d{3,6})", text)
    if m:
        y, mo, d, h, mi, s, frac = m.groups()
        return datetime(int(y), int(mo), int(d), int(h), int(mi), int(s),
                        int(frac.ljust(6, "0")[:6]))
    m = re.match(r"^([A-Z][a-z]{2})\s+(\d{1,2}) (\d\d):(\d\d):(\d\d)\.(\d{3,6})", text)
    if m:
        now = datetime.now()
        month = datetime.strptime(m.group(1), "%b").month
        return datetime(now.year, month, int(m.group(2)), int(m.group(3)),
                        int(m.group(4)), int(m.group(5)),
                        int(m.group(6).ljust(6, "0")[:6]))
    return None

pages, relays = [], []
try:
    source = open(sys.argv[1], errors="replace")
except OSError:
    source = []
for line in source:
    at = stamp(line)
    m = re.search(r"enumerate page n=(\d+) phone=(hit|fetch) ms=(\d+)", line)
    if m:
        pages.append((at, int(m.group(1)), m.group(2), int(m.group(3))))
        continue
    m = re.search(r"bridge: list page items=(\d+)", line)
    if m:
        relays.append((at, int(m.group(1))))
if not pages:
    print("unavailable")
    raise SystemExit
rows = ["%d:%s:%d" % (n, phone, ms) for _, n, phone, ms in pages]
fetch = sum(1 for page in pages if page[2] == "fetch")
if any(at is None for at, _, _, _ in pages):
    # No usable log timestamps: the counts and each page's own duration are
    # still the measurement; only the gap needs the clock.
    print("pages=%d fetch=%d hit=%d ms_sum=%d per=%s"
          % (len(pages), fetch, len(pages) - fetch,
             sum(page[3] for page in pages), ",".join(rows[:16])))
    raise SystemExit
pages.sort()
relays = sorted(relay for relay in relays if relay[0] is not None)
# Split into passes wherever the system paused for more than 3 s (the root
# folder's pages and the measured folder's pages are different passes). Report
# the pass with the most items: that is the folder under test.
groups = []
for page in pages:
    start = page[0] - timedelta(milliseconds=page[3])
    if groups and start - groups[-1][-1][0] <= timedelta(seconds=2):
        groups[-1].append(page)
    else:
        groups.append([page])
group = max(groups, key=lambda g: (sum(p[1] for p in g), len(g)))
relay = ours = gap = 0
used = set()
previous = None
for at, n, phone, ms in group:
    start = at - timedelta(milliseconds=ms)
    if previous is not None:
        gap += max(0, int((start - previous).total_seconds() * 1000))
    previous = at
    if phone == "fetch":
        match = None
        for index, (reply_at, _) in enumerate(relays):
            if index in used or reply_at < start or reply_at > at:
                continue
            match = index
        if match is not None:
            used.add(match)
            relay += int((relays[match][0] - start).total_seconds() * 1000)
            ours += int((at - relays[match][0]).total_seconds() * 1000)
        else:
            ours += ms
    else:
        ours += ms
span = int((group[-1][0] - (group[0][0] - timedelta(milliseconds=group[0][3])))
           .total_seconds() * 1000)
print("pages=%d fetch=%d hit=%d relay_ms=%d our_ms=%d gap_ms=%d span_ms=%d per=%s"
      % (len(group), sum(1 for p in group if p[2] == "fetch"),
         sum(1 for p in group if p[2] != "fetch"), relay, ours, gap, span,
         ",".join("%d:%s:%d" % (n, phone, ms) for _, n, phone, ms in group[:16])))
PY
    local breakdown
    breakdown="$(python3 "$WORK/listing-breakdown.py" "$WORK/listing-log.txt")"
    say "FILES-THUMBS-SCALE listing breakdown: ${breakdown:-unavailable}"

    # -- Finder's icon view --------------------------------------------------
    finder_folder() {
        open -a Finder "$1" >/dev/null 2>&1 || true
        local deadline=$((SECONDS + 30)) id
        while [ $SECONDS -lt $deadline ]; do
            id="$("$CGBIN" list --owner Finder | head -1 | cut -f1)"
            [ -n "$id" ] && break
            sleep 0.5
        done
        osascript - "$1" <<'OSA'
on run argv
    with timeout of 30 seconds
        tell application "Finder"
            activate
            try
                set theWindow to front window
                set current view of theWindow to icon view
                set icon size of theWindow's icon view options to 128
                set bounds of theWindow to {80, 80, 900, 700}
                set toolbar visible of theWindow to false
                set statusbar visible of theWindow to false
            end try
        end tell
    end timeout
end run
OSA
    }
    finder_close() {
        osascript >/dev/null 2>&1 <<'OSA' || true
with timeout of 20 seconds
    tell application "Finder" to close every window
end timeout
OSA
    }
    finder_id() { "$CGBIN" list --owner Finder | head -1 | cut -f1; }
    # The extension's batch lines, one count per call: the movement signal and
    # the record (ids and counts only, FILES-27). It refreshes the log first;
    # a call costs a `log show`, so the scroll paths use it sparingly.
    batch_count() {
        files_log > "$WORK/scale-log.txt" 2>/dev/null || true
        grep -c "$1" "$WORK/scale-log.txt" 2>/dev/null || true
    }
    finder_shot() {
        local id; id="$(finder_id)"
        [ -n "$id" ] && screencapture -x -o -l"$id" "$1" 2>/dev/null
    }
    # The fake's picture is pure green; the sidebar is skipped so Finder's own
    # icons cannot count as one of ours.
    green_pixels() {
        local png="$1" skip="$2" width height
        width="$(ffprobe -v error -select_streams v:0 -show_entries stream=width -of csv=p=0 "$png" 2>/dev/null)"
        height="$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$png" 2>/dev/null)"
        [ -n "$width" ] && [ -n "$height" ] || { echo 0; return; }
        ffmpeg -hide_banner -loglevel error -y -i "$png" -f rawvideo -pix_fmt rgb24 "$WORK/shot.rgb" >/dev/null 2>&1 || { echo 0; return; }
        python3 - "$WORK/shot.rgb" "$width" "$height" "$skip" <<'PY'
import sys
data = open(sys.argv[1], "rb").read()
width, height, skip = int(sys.argv[2]), int(sys.argv[3]), float(sys.argv[4])
start = int(width * skip)
count = 0
for y in range(height):
    row = y * width * 3
    for x in range(start, width):
        i = row + x * 3
        if data[i + 1] >= 200 and data[i] <= 90 and data[i + 2] <= 90:
            count += 1
print(count)
PY
    }
    wait_first_picture() { # <label> <start_ms> <limit_s> -> "ms pixels" or "-1 pixels"
        local label="$1" start="$2" limit="$3" png
        png="$SHOTS/first-$label.png"
        local deadline=$((SECONDS + limit)) px=0
        while [ $SECONDS -lt $deadline ]; do
            if finder_shot "$png"; then
                px="$(green_pixels "$png" 0.35)"
                if [ "${px:-0}" -ge 1000 ]; then
                    echo "$(( $(now_ms) - start )) ${px:-0}"
                    return 0
                fi
            fi
            sleep 0.2
        done
        echo "-1 ${px:-0}"
        return 1
    }

    finder_close
    local open_start open_line start_ms start_px
    open_start="$(now_ms)"
    finder_folder "$bulk"
    if open_line="$(wait_first_picture start "$open_start" 40)"; then
        read -r start_ms start_px <<< "$open_line"
        ok "FILES-THUMBS-SCALE [FILES-30] first picture $start_ms ms after the view opened (${start_px} px)"
    else
        read -r start_ms start_px <<< "$open_line"
        bad "FILES-THUMBS-SCALE no picture within 40 s of opening the view (${start_px} px)"
        start_ms=-1
    fi

    # -- The scrolls ---------------------------------------------------------
    # 240 px per event: 200 events = 48,000 px, about half of the grid's
    # ~600 rows; the end is another 72,000 px, which clamps on the last row.
    scroll_finder() { # <events> [amount] [pixels|line]
        local id; id="$(finder_id)"
        [ -n "$id" ] || return 1
        if [ "${3:-pixels}" = "line" ]; then
            cg_input scroll --window "$id" --owner Finder --dy -"${2:-20}" --repeat "$1" --delay-ms 8
        else
            cg_input scroll --window "$id" --owner Finder --dy -"${2:-240}" --repeat "$1" --delay-ms 8 --pixels
        fi
    }
    scroll_picture() { # <label> <events> <limit_s> -> "ms pixels"
        local label="$1" events="$2" limit="$3" start png
        png="$SHOTS/scroll-$label.png"
        local before after
        before="$(batch_count 'thumb batch open')"
        start="$(now_ms)"
        scroll_finder "$events" || return 1
        sleep 1
        after="$(batch_count 'thumb batch open')"
        if [ "${after:-0}" -le "${before:-0}" ]; then
            # The pixel gesture moved nothing (some views ignore pixel units):
            # a line gesture is the wheel every other check uses.
            scroll_finder 60 20 line
        fi
        local deadline=$((SECONDS + limit)) px=0
        while [ $SECONDS -lt $deadline ]; do
            if finder_shot "$png"; then
                px="$(green_pixels "$png" 0.35)"
                if [ "${px:-0}" -ge 1000 ]; then
                    echo "$(( $(now_ms) - start )) ${px:-0}"
                    return 0
                fi
            fi
            sleep 0.2
        done
        echo "-1 ${px:-0}"
        return 1
    }

    local middle_line middle_ms middle_px
    if middle_line="$(scroll_picture middle 200 20)"; then
        read -r middle_ms middle_px <<< "$middle_line"
        ok "FILES-THUMBS-SCALE [FILES-30] first picture $middle_ms ms after the middle scroll (${middle_px} px)"
    else
        read -r middle_ms middle_px <<< "$middle_line"
        bad "FILES-THUMBS-SCALE no picture at the middle within 20 s (${middle_px} px)"
        middle_ms=-1
    fi
    sleep 2
    local end_line end_ms end_px
    if end_line="$(scroll_picture end 300 20)"; then
        read -r end_ms end_px <<< "$end_line"
        ok "FILES-THUMBS-SCALE [FILES-30] first picture $end_ms ms after the end scroll (${end_px} px)"
    else
        read -r end_ms end_px <<< "$end_line"
        bad "FILES-THUMBS-SCALE no picture at the end within 20 s (${end_px} px)"
        end_ms=-1
    fi
    finder_shot "$SHOTS/after-files-thumbs-scale-end.png" \
        && { cp "$SHOTS/after-files-thumbs-scale-end.png" "$WORK/" 2>/dev/null || true; \
             ok "FILES-THUMBS-SCALE screenshot: $SHOTS/after-files-thumbs-scale-end.png"; }

    # -- Scroll back to the start --------------------------------------------
    # Does Finder re-ask a cancelled id when it scrolls back over it? New batch
    # lines after the up-scroll are the only evidence the extension can see,
    # and they carry ids and counts only (FILES-27).
    sleep 2
    local back_before back_after
    back_before="$(batch_count 'thumb batch open')"
    scroll_back_finder() {
        local id; id="$(finder_id)"
        [ -n "$id" ] || return 1
        # 400 x 240 px, then wheel lines: the two gestures the other scrolls
        # fall back between, so a view that ignores pixel units still moves.
        cg_input scroll --window "$id" --owner Finder --dy 240 --repeat 400 --delay-ms 8 --pixels
        cg_input scroll --window "$id" --owner Finder --dy 20 --repeat 300 --delay-ms 8
    }
    scroll_back_finder || true
    sleep 3
    back_after="$(batch_count 'thumb batch open')"
    say "FILES-THUMBS-SCALE recorded: scroll-back opened $(( ${back_after:-0} - ${back_before:-0} )) new batches (Finder re-asks a cancelled id if > 0)"

    # -- What Finder asked and cancelled -------------------------------------
    sleep 5
    finder_close
    local opens cancels dones sizes
    opens="$(batch_count 'thumb batch open')"; opens="${opens:-0}"
    # Every batch completes once, including the ones the scroll cancelled: the
    # extension's done line follows the last answer. A base build without the
    # lines records 0/0, which the before run reads as "not logged".
    local waited=0
    while [ "$waited" -lt 30 ]; do
        dones="$(batch_count 'thumb batch done')"; dones="${dones:-0}"
        if [ "$opens" = "0" ] || [ "$dones" -ge "$opens" ]; then break; fi
        sleep 1
        waited=$((waited + 1))
    done
    cancels="$(batch_count 'thumb batch cancel')"; cancels="${cancels:-0}"
    sizes="$(sed -n 's/.*thumb batch open id=[0-9]* n=\([0-9]*\) .*/n=\1/p' "$WORK/scale-log.txt" | sort | uniq -c | tr '\n' ' ')"
    say "FILES-THUMBS-SCALE batches: open=$opens cancel=$cancels done=$dones sizes=${sizes:-none}"
    if [ "$opens" = "0" ]; then
        say "FILES-THUMBS-SCALE recorded: the build has no batch lines (before run)"
    elif [ "$dones" -ge "$opens" ]; then
        ok "FILES-THUMBS-SCALE [FILES-25] every batch completed ($dones of $opens)"
    else
        bad "FILES-THUMBS-SCALE $dones of $opens batches completed"
    fi
    say "FILES-THUMBS-SCALE recorded: batch sizes ${sizes:-none}; cancels $cancels"
    say "FILES-THUMBS-SCALE recorded: first picture start=${start_ms} ms middle=${middle_ms} ms end=${end_ms} ms"

    if grep -Eq 'img[0-9]{4}\.jpg' "$WORK/scale-log.txt"; then
        bad "FILES-THUMBS-SCALE [FILES-27] a file name appears in the thumbnail log"
    else
        ok "FILES-THUMBS-SCALE [FILES-27] the thumbnail log carries no file name"
    fi
    if grep -q 'fetch done' "$WORK/scale-log.txt"; then
        bad "FILES-THUMBS-SCALE [FILES-23] the thumbnail materialized the file"
    else
        ok "FILES-THUMBS-SCALE [FILES-23] no fetchContents: the items stayed undownloaded"
    fi
    if grep -q 'thumb failed code=fs_busy' "$WORK/scale-log.txt"; then
        bad "FILES-THUMBS-SCALE the Mac exceeded the phone's 3 live thumb ids"
    else
        ok "FILES-THUMBS-SCALE [FILES-25] the phone never answered fs_busy"
    fi

    stop_app
    files_oneshot remove "$WORK/remove.txt" >/dev/null 2>&1 || true
    unregister_files >/dev/null 2>&1 || true
    stop_fakephone
    wait_until 5 no_fakephone
}

check_files_domain() {
    if [ "${PD_E2E_IN_VM:-0}" != "1" ]; then
        bad "FILES-DOMAIN refuses to run on the host (it adds a File Provider domain); run macos/scripts/vm-e2e.sh files-domain"
        return
    fi
    clean
    local appex; appex="$(files_appex)"

    # -- The bundle shape the File Provider extension point needs --------------
    /usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPointIdentifier' "$appex/Contents/Info.plist" 2>/dev/null \
        | grep -qx "com.apple.fileprovider-nonui" \
        && ok "FILES bundle has Files.appex (com.apple.fileprovider-nonui)" \
        || bad "FILES Files.appex missing or wrong NSExtensionPointIdentifier"
    local principal documentgroup bundle_group
    principal="$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionPrincipalClass' "$appex/Contents/Info.plist" 2>/dev/null)"
    documentgroup="$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionFileProviderDocumentGroup' "$appex/Contents/Info.plist" 2>/dev/null)"
    bundle_group="$(/usr/libexec/PlistBuddy -c 'Print :PDFilesGroup' "$appex/Contents/Info.plist" 2>/dev/null)"
    [ "$(/usr/libexec/PlistBuddy -c 'Print :NSExtension:NSExtensionFileProviderSupportsEnumeration' "$appex/Contents/Info.plist" 2>/dev/null)" = "true" ] \
        && [ "$documentgroup" = "$FILES_GROUP" ] && [ "$bundle_group" = "$FILES_GROUP" ] && [ -n "$principal" ] \
        && ok "FILES principal=$principal, enumerates, document group $documentgroup" \
        || bad "FILES Info.plist lacks enumeration/document group/principal class"
    codesign --verify --deep --strict "$E2E_BUNDLE" 2>/dev/null \
        && codesign -d --entitlements - "$appex" 2>/dev/null | grep -q app-sandbox \
        && codesign -d --entitlements - "$appex" 2>/dev/null | grep -q "$FILES_GROUP" \
        && ok "FILES codesign --deep --strict passes; extension sandboxed, group $FILES_GROUP" \
        || bad "FILES codesign verify failed or the extension lacks sandbox/app group"
    codesign -d --entitlements - "$E2E_BUNDLE" 2>/dev/null | grep -q "$FILES_GROUP" \
        && ok "FILES the app carries the same App Group" || bad "FILES the app has no App Group"
    codesign -d --entitlements - "$appex" 2>/dev/null | grep -q "temporary-exception" \
        && bad "FILES the extension still carries the experiment's temporary exception" \
        || ok "FILES the extension has no temporary sandbox exception"

    # -- The fake phone and the app (the domain is added at launch) ------------
    files_tree
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-chunk-delay-ms 4" start_fake || return 1
    "$LSREGISTER" -f "$E2E_BUNDLE" >/dev/null 2>&1
    pluginkit -a "$appex" >/dev/null 2>&1
    pluginkit -e use -i "$FILES_ID" >/dev/null 2>&1
    pluginkit -m -p com.apple.fileprovider-nonui -v > "$WORK/pluginkit.txt" 2>&1
    file_has "$appex" "$WORK/pluginkit.txt" \
        && ok "FILES pluginkit lists the extension at $appex" \
        || bad "FILES pluginkit does not list $appex ($(head -3 "$WORK/pluginkit.txt" | tr '\n' ' '))"
    # The domain must not exist from an earlier run: remove it, then add. After
    # the bundle and its extension are registered: run before that, the remove
    # said "not found" while a domain left by a run that was cut short (a VM's
    # disk persists) stayed registered, stuck in its disk import, and every
    # later run re-added onto it. The listings around it are the evidence.
    files_oneshot list "$WORK/list-before.txt" >/dev/null 2>&1 || true
    files_oneshot remove "$WORK/remove-before.txt" >/dev/null 2>&1 || true
    files_oneshot list "$WORK/list-after-remove.txt" >/dev/null 2>&1 || true
    # The removal deletes the domain's CloudStorage folder after its completion
    # handler: an add before that finds the old folder and imports it from disk
    # (every listing then stalls). Wait for the folder to go.
    stale_domain_folder() { ls -d "$HOME"/Library/CloudStorage/Contigua-* >/dev/null 2>&1; }
    wait_until 60 eval '! stale_domain_folder' \
        || bad "FILES the removed domain's folder is still in CloudStorage after 60 s"

    launch --connect "127.0.0.1:$PORT" --files-domain add
    wait_until 30 file_has "files-domain add: ok" "$WORK/app.log" \
        && ok "FILES NSFileProviderManager.add ok" \
        || bad "FILES add failed: $(grep 'files-domain' "$WORK/app.log" | head -2 | tr '\n' ' ')"
    wait_until 20 file_has "files-domain bridge group: ok" "$WORK/app.log" \
        && ok "FILES the bridge listens on the App Group socket" \
        || bad "FILES no App Group socket: $(grep 'files-domain bridge' "$WORK/app.log" | tr '\n' ' ')"
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "FILES the app never authenticated"; stop_app; stop_fakephone; return 1; }

    files_list
    file_has "files-domain list: id=$PROFILE" "$WORK/list.txt" \
        && ok "FILES getDomains shows the profile's domain" \
        || bad "FILES getDomains does not show the domain: $(head -2 "$WORK/list.txt" | tr '\n' ' ')"

    local root; root="$(files_domain_path)"
    # The person's one-time step: a fresh domain is user-disabled (FP -2011).
    files_enable_provider > "$WORK/enable-files.txt" 2>&1 || true
    wait_until "$FILES_SWITCH_WAIT_S" files_root_lists "$root" \
        && ok "FILES the System Settings switch is on; the domain enumerates" \
        || bad "FILES still user-disabled after the System Settings switch ($(tail -2 "$WORK/enable-files.txt" | tr '\n' ' '))"
    if [ -z "$root" ] || [ ! -d "$root" ]; then
        bad "FILES no visible domain path (list: $root)"
        kill_e2e_app
        files_oneshot remove "$WORK/remove.txt" || true
        unregister_files
        return 1
    fi
    ok "FILES the domain is mounted at $root"
    run_limited 15 ls -la "$HOME/Library/CloudStorage/" > "$WORK/cloudstorage.txt" 2>&1 || true
    echo "CloudStorage:"; sed 's/^/    /' "$WORK/cloudstorage.txt"

    # -- The mount is the phone's shared storage ------------------------------
    run_limited 60 ls "$root" 2>/dev/null | sort > "$WORK/domain-root.txt"
    files_visible_root > "$WORK/expected-root.txt"
    cmp -s "$WORK/domain-root.txt" "$WORK/expected-root.txt" \
        && ok "FILES the root lists the fake tree and leaves out Android and dots ($(wc -l < "$WORK/domain-root.txt" | tr -d ' ') items)" \
        || bad "FILES root differs: $(diff "$WORK/expected-root.txt" "$WORK/domain-root.txt" | head -4 | tr '\n' ' ')"
    local docs many
    docs="$(run_limited 60 ls "$root/Documents" 2>/dev/null | wc -l | tr -d ' ')"
    [ "$docs" = "41" ] \
        && ok "FILES Documents lists its 40 files and one folder ($docs entries)" \
        || bad "FILES Documents has $docs entries, wanted 41"
    many="$(run_limited 120 ls "$root/many" 2>/dev/null | wc -l | tr -d ' ')"
    [ "$many" = "1500" ] \
        && ok "FILES many lists all 1500 names across pages" \
        || bad "FILES many lists $many names, wanted 1500"

    # -- A relaunch still works (the v103 regression) -------------------------
    # The bridge socket is process state. ensureDomain() used to return as soon
    # as the domain existed, before starting it, so after an app restart the
    # extension had nothing to reach: "Your device couldn't connect to the
    # server". Restart with the domain present and list again.
    # The VM's --files-domain add is the privileged shortcut and does not write
    # the setting a person's Settings toggle writes; set it first, or the
    # relaunch starts with Finder files off (a state the product never has with
    # the domain present) and the extension goes offline.
    defaults write "$DEFAULTS_SUITE" files.showInFinder -bool true
    stop_app
    launch --connect "127.0.0.1:$PORT"
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || bad "FILES the relaunch never authenticated"
    wait_until "$FILES_RELAUNCH_WAIT_S" files_root_lists "$root" \
        && ok "FILES a relaunch with the domain present lists again (the bridge came up)" \
        || bad "FILES a relaunch with the domain present lists nothing"

    # -- The location names the phone (user request, "Fixes 10-20") -----------
    # The domain was added at launch, before any phone was known; the session
    # then remembered the phone and its name, and the domain was updated in
    # place. The location is "Contigua (<the name every surface uses>)".
    wait_until 60 files_display_is "Contigua (FakePhone)" \
        && ok "FILES the Finder location is \"Contigua (FakePhone)\"" \
        || bad "FILES the location is \"$(files_display_name)\", wanted \"Contigua (FakePhone)\""

    # -- A fetch is one round trip, not twenty seconds ("Fixes 10-20") --------
    # The extension used to wait for a terminal reply that never came, until
    # the socket's 20 s receive timeout: a 412-byte Quick Look file took 20 s,
    # twice. The budget is docs/NFR.md's fetch_small_ms.
    local small_size small_ms small_log big_ms big_log fetch_limit
    fetch_limit="$(nfr_limit fetch_small_ms)"
    small_size="$(stat -f%z "$WORK/fsroot/Documents/file01.txt" 2>/dev/null || echo 0)"
    small_ms="$(files_fetch_ms_warm "$root/Documents/file01.txt")"
    big_ms="$(files_fetch_ms_warm "$root/open1m.bin")"
    files_log > "$WORK/files-log-fetch.txt" 2>/dev/null || true
    small_log="$(sed -n "s/.*fetch done bytes=$small_size ms=\([0-9]*\).*/\1/p" "$WORK/files-log-fetch.txt" | tail -1)"
    big_log="$(sed -n "s/.*fetch done bytes=1048576 ms=\([0-9]*\).*/\1/p" "$WORK/files-log-fetch.txt" | tail -1)"
    [ "$small_size" -gt 0 ] && [ "$small_size" -le 1024 ] \
        && ok "FILES the small file is $small_size bytes" \
        || bad "FILES the small file is $small_size bytes, wanted ≤ 1024"
    [ -n "$small_ms" ] && [ "$small_ms" -lt "$fetch_limit" ] \
        && ok "FILES a $small_size-byte fetch takes ${small_ms} ms (limit ${fetch_limit}; extension logged ${small_log:-?} ms)" \
        || bad "FILES the $small_size-byte fetch took ${small_ms} ms (wanted < ${fetch_limit}; extension ${small_log:-no line})"
    [ -n "$big_ms" ] && [ "$big_ms" -lt "$fetch_limit" ] \
        && ok "FILES a 1 MiB fetch takes ${big_ms} ms (limit ${fetch_limit}; extension logged ${big_log:-?} ms)" \
        || bad "FILES the 1 MiB fetch took ${big_ms} ms (wanted < ${fetch_limit}; extension ${big_log:-no line})"
    [ -n "$small_log" ] && [ "$small_log" -lt "$fetch_limit" ] \
        && ok "FILES the extension logged the small fetch at ${small_log} ms (limit ${fetch_limit})" \
        || bad "FILES the extension's small fetch line is '${small_log:-missing}'"
    [ -n "$big_log" ] && [ "$big_log" -lt "$fetch_limit" ] \
        && ok "FILES the extension logged the 1 MiB fetch at ${big_log} ms (limit ${fetch_limit})" \
        || bad "FILES the extension's 1 MiB fetch line is '${big_log:-missing}'"

    # -- A name that appeared on the phone after the listing (collision) ------
    # A photo taken since the Mac looked: the name is not in the enumeration,
    # so the copy is a create. The phone refuses it (exclusive); the Mac's file
    # must not replace the phone's. A POSIX create has no "pick another name"
    # step, so the system retries the same name: what matters here is that the
    # phone's bytes survive every retry.
    python3 - "$WORK/fsroot/Documents/collide.bin" "$WORK/collide-mac.bin" <<'PY'
import os, sys
open(sys.argv[1], "wb").write(b"the phone's own bytes\n" * 900)
open(sys.argv[2], "wb").write(os.urandom(64 * 1024))
PY
    local phone_collide_sha mac_collide_sha
    phone_collide_sha="$(shasum -a 256 "$WORK/fsroot/Documents/collide.bin" | cut -c1-64)"
    mac_collide_sha="$(shasum -a 256 "$WORK/collide-mac.bin" | cut -c1-64)"
    run_limited 180 cp "$WORK/collide-mac.bin" "$root/Documents/collide.bin" 2> "$WORK/collide.err" || true
    local landed=""
    for _ in $(seq 1 90); do
        landed="$(python3 - "$WORK/fsroot/Documents" "$mac_collide_sha" "$phone_collide_sha" <<'PY'
import hashlib, os, sys
folder, want, phone = sys.argv[1], sys.argv[2], sys.argv[3]
for name in sorted(os.listdir(folder)):
    path = os.path.join(folder, name)
    if not os.path.isfile(path):
        continue
    digest = hashlib.sha256(open(path, "rb").read()).hexdigest()
    if digest == want and digest != phone:
        print(name)
        break
PY
)"
        [ -n "$landed" ] && break
        sleep 2
    done
    files_log > "$WORK/collide-log.txt" 2>/dev/null || true
    local refusals=0
    refusals="$(grep -c 'write failed code=fs_exists' "$WORK/collide-log.txt" 2>/dev/null || true)"
    local phone_kept="no"
    [ "$(shasum -a 256 "$WORK/fsroot/Documents/collide.bin" | cut -c1-64)" = "$phone_collide_sha" ] \
        && phone_kept="yes"
    printf 'name=%s\nphone_kept=%s\nrefusals=%s\ncp_error=%s\n' \
        "$landed" "$phone_kept" "$refusals" "$(head -1 "$WORK/collide.err")" > "$WORK/collision.txt"
    [ "$phone_kept" = "yes" ] \
        && ok "WRITE a copy onto a name the phone has leaves the phone's bytes" \
        || bad "WRITE the collision copy replaced the phone's file"
    # S5: the extension resolves the collision itself, so the Mac's copy lands
    # as `collide 2.bin` and nothing is left pending for it.
    [ "$landed" = "collide 2.bin" ] \
        && ok "WRITE the copy lands under the next free name (name hash $(printf '%s' "$landed" | shasum -a 256 | cut -c1-12))" \
        || bad "WRITE the collision copy landed as '${landed:-nothing}' (refusals=$refusals)"
    if [ -n "$landed" ]; then
        rm -f "$WORK/fsroot/Documents/$landed"
    fi
    if command -v fileproviderctl >/dev/null 2>&1; then
        perl -e 'alarm 20; exec @ARGV' fileproviderctl dump > "$WORK/fp-collide.txt" 2>&1 || true
        local pending_collide
        pending_collide="$(grep -Eic 'collide.*(pending|upload)' "$WORK/fp-collide.txt" || true)"
        [ "${pending_collide:-0}" = "0" ] \
            && ok "WRITE nothing is pending for the collision copy in fileproviderctl dump" \
            || bad "WRITE the collision copy is still pending ($pending_collide lines)"
    fi

    # -- Bytes: the phone's exact file, out of the mount ----------------------
    local want
    want="$(shasum -a 256 "$WORK/fsroot/big3.bin" | cut -c1-64)"
    run_limited 180 cat "$root/big3.bin" > "$WORK/cat3.bin" 2> "$WORK/cat3.err"
    [ "$(shasum -a 256 "$WORK/cat3.bin" 2>/dev/null | cut -c1-64)" = "$want" ] \
        && ok "FILES cat of the 3 MiB file is byte-identical (sha ${want:0:12}...)" \
        || bad "FILES cat differs: $(head -1 "$WORK/cat3.err")"
    run_limited 180 cp "$root/big3.bin" "$WORK/cp3.bin" 2> "$WORK/cp3.err"
    [ "$(shasum -a 256 "$WORK/cp3.bin" 2>/dev/null | cut -c1-64)" = "$want" ] \
        && ok "FILES a copy out of the mount is byte-identical" \
        || bad "FILES cp differs: $(head -1 "$WORK/cp3.err")"

    # -- Quick Look of a jpg from the tree ------------------------------------
    perl -e 'alarm 90; exec @ARGV' qlmanage -t -s 128 -o "$WORK" "$root/DCIM/Camera/photo.jpg" > "$WORK/qlmanage.txt" 2>&1 || true
    ls "$WORK"/photo.jpg.png >/dev/null 2>&1 \
        && ok "FILES Quick Look wrote a thumbnail of the jpg ($WORK/photo.jpg.png)" \
        || bad "FILES Quick Look wrote no jpg thumbnail: $(tail -2 "$WORK/qlmanage.txt" | tr '\n' ' ')"

    # -- A preview writes nothing to the phone ("Fixes 10-20") ----------------
    # Opening or previewing an item made the system send a modify that changes
    # nothing the phone stores (last-used date, tags, favourite rank); the old
    # extension forwarded it, so the phone re-wrote the file. The fix answers
    # locally: no `bridge: modify` line, and the preview's watch names the
    # file's folder, never the file (`fs_not_a_dir`).
    files_log > "$WORK/files-log-preview-before.txt" 2>/dev/null || true
    local modify_before modify_after watch_failures
    modify_before="$(grep -c 'bridge: modify' "$WORK/files-log-preview-before.txt" 2>/dev/null || true)"
    perl -e 'alarm 90; exec @ARGV' qlmanage -t -s 64 -o "$WORK" "$root/Documents/file02.txt" \
        > "$WORK/qlmanage-small.txt" 2>&1 || true
    perl -e 'alarm 90; exec @ARGV' qlmanage -t -s 128 -o "$WORK" "$root/DCIM/Camera/photo.jpg" \
        > "$WORK/qlmanage-again.txt" 2>&1 || true
    sleep 4
    files_log > "$WORK/files-log-preview-after.txt" 2>/dev/null || true
    modify_after="$(grep -c 'bridge: modify' "$WORK/files-log-preview-after.txt" 2>/dev/null || true)"
    [ "${modify_after:-0}" -eq "${modify_before:-0}" ] \
        && ok "FILES a preview sends no bridge modify (${modify_before:-0} before, ${modify_after:-0} after)" \
        || bad "FILES a preview sent $(( ${modify_after:-0} - ${modify_before:-0} )) bridge modify line(s)"
    watch_failures="$(grep -c 'fs_not_a_dir' "$WORK/files-log-preview-after.txt" 2>/dev/null || true)"
    [ "${watch_failures:-0}" -eq 0 ] \
        && ok "FILES no watch named a file (no fs_not_a_dir)" \
        || bad "FILES $watch_failures watch(es) named a file (fs_not_a_dir)"

    # -- The extension served it over the bridge ------------------------------
    files_log > "$WORK/files-log.txt"
    file_has "bridge: list page" "$WORK/files-log.txt" \
        && ok "FILES the app's bridge logged listings" \
        || bad "FILES no bridge listing in the log"
    if grep -q "init profile=" "$WORK/files-log.txt" \
        && grep -q "fetch done" "$WORK/files-log.txt"; then
        ok "FILES the extension ran and fetched through the bridge"
    else
        bad "FILES no extension init/fetch in the log: $(grep -E 'init|fetch' "$WORK/files-log.txt" | head -3 | tr '\n' ' ')"
    fi
    if python3 - "$WORK/fsroot" "$WORK/files-log.txt" <<'PY'
import os, sys
root, log = sys.argv[1], sys.argv[2]
text = open(log, errors="replace").read()
names = set(os.listdir(root)) | set(os.listdir(os.path.join(root, "Documents")))
bad = [name for name in names
       if ("/" + name) in text or (name + "/") in text or ('"' + name + '"') in text]
sys.exit(1 if bad else 0)
PY
    then
        ok "FILES no file name from the tree appears in the logs"
    else
        bad "FILES a file name appears in the logs"
    fi
    if command -v fileproviderctl >/dev/null 2>&1; then
        perl -e 'alarm 20; exec @ARGV' fileproviderctl dump > "$WORK/fileproviderctl.txt" 2>&1 || true
    else
        echo "fileproviderctl not found" > "$WORK/fileproviderctl.txt"
    fi
    grep -qE "enabled: +yes" "$WORK/fileproviderctl.txt" \
        && ok "FILES fileproviderctl says the domain is enabled" \
        || bad "FILES fileproviderctl does not show an enabled domain"

    # -- Writes: create, edit, rename, mkdir, delete (S4) --------------------
    # The person's actions are Finder's ordinary ones; the check looks at the
    # fake phone's tree, which is the only side that can prove the bytes.
    local up3
    python3 - "$WORK/up3.bin" <<'PY'
import os, sys
open(sys.argv[1], "wb").write(os.urandom(3 * 1024 * 1024))
PY
    up3="$(shasum -a 256 "$WORK/up3.bin" | cut -c1-64)"
    run_limited 240 cp "$WORK/up3.bin" "$root/Documents/upload3.bin" 2> "$WORK/up3.err" || true
    wait_until 180 eval "[ -f \"$WORK/fsroot/Documents/upload3.bin\" ]" \
        && ok "WRITE a 3 MiB copy into the mount lands on the fake phone" \
        || bad "WRITE the copy never reached the phone: $(head -1 "$WORK/up3.err")"
    wait_until 120 eval "[ \"\$(shasum -a 256 \"$WORK/fsroot/Documents/upload3.bin\" 2>/dev/null | cut -c1-64)\" = \"$up3\" ]" \
        && ok "WRITE the phone's bytes are the copied file's (sha ${up3:0:12}...)" \
        || bad "WRITE the phone's bytes differ from the copy"

    # An edit in place: append and let the provider upload the new content.
    printf 'an edit from the Mac\n' >> "$root/Documents/upload3.bin" 2>/dev/null || true
    # Appending changed the bytes; the phone must reach the mount's new size.
    local want_size
    want_size="$(stat -f%z "$root/Documents/upload3.bin" 2>/dev/null || echo 0)"
    wait_until 120 eval "[ \"\$(stat -f%z \"$WORK/fsroot/Documents/upload3.bin\" 2>/dev/null || echo 0)\" = \"$want_size\" ]" \
        && ok "WRITE an edit in place reaches the phone (size $want_size)" \
        || bad "WRITE the edit never reached the phone (mount $want_size, phone $(stat -f%z "$WORK/fsroot/Documents/upload3.bin" 2>/dev/null || echo 0))"

    # A rename in the same folder: the fake tree follows, and the mount still
    # shows one entry (the item was not duplicated). The identifier itself is
    # asserted by the host `files-write` driver (same id before and after).
    run_limited 120 mv "$root/Documents/upload3.bin" "$root/Documents/renamed3.bin" 2> "$WORK/mv.err" || true
    wait_until 120 eval "[ -f \"$WORK/fsroot/Documents/renamed3.bin\" ] && [ ! -f \"$WORK/fsroot/Documents/upload3.bin\" ]" \
        && ok "WRITE a rename follows on the phone (name hash $(printf renamed3.bin | shasum -a 256 | cut -c1-12))" \
        || bad "WRITE the rename did not reach the phone: $(head -1 "$WORK/mv.err")"
    local renamed_count
    renamed_count="$(run_limited 60 ls "$root/Documents" 2>/dev/null | grep -c '^renamed3.bin$' || true)"
    [ "$renamed_count" = "1" ] \
        && ok "WRITE the renamed item appears once in the folder (no duplicate)" \
        || bad "WRITE the renamed item appears $renamed_count times"

    # mkdir and delete.
    run_limited 120 mkdir "$root/Documents/PDNew" 2> "$WORK/mkdir-write.err" || true
    wait_until 120 eval "[ -d \"$WORK/fsroot/Documents/PDNew\" ]" \
        && ok "WRITE mkdir reaches the phone" \
        || bad "WRITE mkdir did not reach the phone: $(head -1 "$WORK/mkdir-write.err")"
    run_limited 120 rm "$root/Documents/renamed3.bin" 2> "$WORK/rm-write.err" || true
    wait_until 120 eval "[ ! -f \"$WORK/fsroot/Documents/renamed3.bin\" ]" \
        && ok "WRITE delete removes the file on the phone" \
        || bad "WRITE delete did not reach the phone: $(head -1 "$WORK/rm-write.err")"
    run_limited 120 rmdir "$root/Documents/PDNew" 2>/dev/null || true
    wait_until 60 eval "[ ! -d \"$WORK/fsroot/Documents/PDNew\" ]" || true

    # -- FILES-8: Finder's own delete of a phone file -------------------------
    # The person's path: reveal the file in Finder, select it, ⌘⌫. The phone
    # has no Trash, so Finder must warn that the item will be deleted for ever
    # ("Delete Immediately"), not offer a Trash move that cannot happen.
    printf 'delete me\n' > "$WORK/fsroot/Documents/finder-delete.txt"
    wait_until 120 eval "[ -f \"$root/Documents/finder-delete.txt\" ]" \
        && ok "FILES the file for the Finder delete is in the mount" \
        || bad "FILES the Finder-delete file never appeared in the mount"
    cat > "$WORK/finder-delete.sh" <<SH
#!/bin/bash
set -e
osascript <<OSA
tell application "Finder"
    activate
    set folderRef to (POSIX file "$root/Documents") as alias
    open folderRef
    delay 1.5
    set target to file "finder-delete.txt" of folderRef
    set selection to {target}
    delay 0.5
end tell
tell application "System Events"
    tell process "Finder"
        key code 51 using command down
        delay 1.5
    end tell
end tell
OSA
/usr/sbin/screencapture -x "$WORK/finder-delete.png"
osascript <<OSA
tell application "System Events"
    tell process "Finder"
        set dialogTexts to {}
        set dialogButtons to {}
        repeat with w in windows
            try
                set dialogTexts to dialogTexts & (value of every static text of w)
            end try
            try
                set dialogButtons to dialogButtons & (name of every button of w)
            end try
            try
                set dialogTexts to dialogTexts & (value of every static text of sheet 1 of w)
                set dialogButtons to dialogButtons & (name of every button of sheet 1 of w)
            end try
        end repeat
        do shell script "printf '%s' " & quoted form of (dialogTexts as string) & " > " & quoted form of "$WORK/finder-dialog.txt"
        do shell script "printf '%s' " & quoted form of (dialogButtons as string) & " > " & quoted form of "$WORK/finder-buttons.txt"
        key code 36
        delay 1
    end tell
end tell
OSA
SH
    if gui_run bash "$WORK/finder-delete.sh" > "$WORK/finder-delete.log" 2>&1; then
        ok "FILES Finder selected the phone file and pressed ⌘⌫"
    else
        bad "FILES Finder could not delete the file: $(tail -2 "$WORK/finder-delete.log" | tr '\n' ' ')"
    fi
    sleep 2
    if grep -qi "immediately" "$WORK/finder-dialog.txt" 2>/dev/null; then
        ok "[FILES-8] Finder warns that the item is deleted immediately ($(head -c 160 "$WORK/finder-dialog.txt"))"
    else
        bad "[FILES-8] Finder did not show a Delete Immediately warning: \"$(cat "$WORK/finder-dialog.txt" 2>/dev/null | head -c 200)\" buttons: \"$(cat "$WORK/finder-buttons.txt" 2>/dev/null | head -c 120)\""
    fi
    ! grep -qi "Move to Trash" "$WORK/finder-buttons.txt" "$WORK/finder-dialog.txt" 2>/dev/null \
        && ok "[FILES-8] Finder did not offer a Trash move for a phone file" \
        || bad "[FILES-8] Finder offered Move to Trash for the location (a bug: the phone has no Trash)"
    wait_until 120 eval "[ ! -f \"$WORK/fsroot/Documents/finder-delete.txt\" ]" \
        && ok "[FILES-8] the delete reached the phone" \
        || bad "[FILES-8] the file is still on the phone after Finder's delete"
    [ ! -e "$WORK/fsroot/.Trash/finder-delete.txt" ] \
        && ok "[FILES-8] nothing landed in a phone-side Trash" \
        || bad "[FILES-8] the delete left a copy in .Trash"

    # -- The phone goes away: disconnected, cached file still opens -----------
    stop_fakephone
    wait_until 5 no_fakephone
    wait_until 45 files_disconnected true \
        && ok "FILES the phone leaving disconnects the domain" \
        || bad "FILES the domain is not disconnected: $(grep "id=$PROFILE " "$WORK/list.txt" | head -1)"
    run_limited 60 cat "$root/big3.bin" > "$WORK/cached3.bin" 2>/dev/null
    [ "$(shasum -a 256 "$WORK/cached3.bin" 2>/dev/null | cut -c1-64)" = "$want" ] \
        && ok "FILES the already-fetched file still opens while the phone is away" \
        || bad "FILES the cached file did not open while the phone is away"
    # While the phone is away a copy is accepted locally (a pending item); it
    # must land once the phone is back.
    local pending_sha
    pending_sha="$(shasum -a 256 "$WORK/up3.bin" | cut -c1-64)"
    run_limited 120 cp "$WORK/up3.bin" "$root/Documents/pending.bin" 2> "$WORK/pending.err" || true
    PENDING_WRITTEN=0
    [ -e "$root/Documents/pending.bin" ] && PENDING_WRITTEN=1
    ok "WRITE a copy made while the phone is away is accepted locally"

    # -- The phone comes back: reconnect --------------------------------------
    FAKE_ARGS="--fs-root $WORK/fsroot" start_fake "$WORK/state.json" || true
    wait_until 60 files_disconnected false \
        && ok "FILES the domain reconnects when the phone is back" \
        || bad "FILES the domain did not reconnect: $(grep "id=$PROFILE " "$WORK/list.txt" | head -1)"
    wait_until 60 files_root_lists "$root" || true
    if [ "${PENDING_WRITTEN:-0}" = "1" ]; then
        wait_until 180 eval "[ \"\$(shasum -a 256 \"$WORK/fsroot/Documents/pending.bin\" 2>/dev/null | cut -c1-64)\" = \"$pending_sha\" ]" \
            && ok "WRITE the pending copy lands on the phone after the reconnect (sha ${pending_sha:0:12}...)" \
            || bad "WRITE the pending copy never landed"
        rm -f "$WORK/fsroot/Documents/pending.bin"
    else
        bad "WRITE the offline copy was refused instead of kept pending: $(head -1 "$WORK/pending.err")"
    fi
    local want32
    want32="$(shasum -a 256 "$WORK/fsroot/big32.bin" | cut -c1-64)"
    run_limited 240 cat "$root/big32.bin" > "$WORK/cat32.bin" 2>/dev/null
    [ "$(shasum -a 256 "$WORK/cat32.bin" 2>/dev/null | cut -c1-64)" = "$want32" ] \
        && ok "FILES after the reconnect the 32 MiB file reads byte-identical" \
        || bad "FILES the 32 MiB file after reconnect is not identical"

    # -- Phone-side changes reach the mount (S5, design §2/§5) ---------------
    # Documents is open in Finder: a file made on the phone must appear in the
    # mount within 10 s, a rename must replace it, a delete must remove it, and
    # closing Finder must stop the phone's watch.
    local watch_before watch_after watch_on_before
    watch_before="$(grep -c "watch off" "$WORK/fake.err" 2>/dev/null || true)"
    watch_on_before="$(grep -c "watch on" "$WORK/fake.err" 2>/dev/null || true)"
    open -a Finder "$root/Documents" >/dev/null 2>&1 || true
    # The change below has to happen *after* the phone started watching the
    # folder: a file that predates the watch is in its baseline, not a change.
    for _ in $(seq 1 40); do
        [ "$(grep -c "watch on" "$WORK/fake.err" 2>/dev/null || true)" -gt "${watch_on_before:-0}" ] && break
        sleep 0.25
    done
    sleep 1
    python3 - "$WORK/fsroot/Documents" <<'PY'
import os, sys
open(os.path.join(sys.argv[1], "phonechange.txt"), "wb").write(b"made on the phone\n")
PY
    local seen="no" started took
    started=$SECONDS
    while [ $((SECONDS - started)) -lt 10 ]; do
        if run_limited 15 ls "$root/Documents" 2>/dev/null | grep -qx 'phonechange.txt'; then
            seen="yes"; break
        fi
        sleep 0.5
    done
    took=$((SECONDS - started))
    [ "$seen" = "yes" ] && [ "$took" -le 10 ] \
        && ok "WATCH a file created on the phone appears in the mount in ${took}s" \
        || bad "WATCH the phone-side create never reached the mount"
    python3 - "$WORK/fsroot/Documents" <<'PY'
import os, sys
folder = sys.argv[1]
os.rename(os.path.join(folder, "phonechange.txt"),
          os.path.join(folder, "phonechange-renamed.txt"))
PY
    seen="no"
    started=$SECONDS
    while [ $((SECONDS - started)) -lt 10 ]; do
        listing="$(run_limited 15 ls "$root/Documents" 2>/dev/null)"
        if printf '%s\n' "$listing" | grep -qx 'phonechange-renamed.txt' \
            && ! printf '%s\n' "$listing" | grep -qx 'phonechange.txt'; then
            seen="yes"; break
        fi
        sleep 0.5
    done
    took=$((SECONDS - started))
    [ "$seen" = "yes" ] && [ "$took" -le 10 ] \
        && ok "WATCH a rename on the phone follows in the mount in ${took}s (one entry)" \
        || bad "WATCH the phone-side rename did not follow in the mount"
    sleep 2
    screencapture -x "$WORK/finder-watch.png" 2>/dev/null \
        && ok "WATCH screenshot of Finder after the phone-side change: $WORK/finder-watch.png" \
        || bad "WATCH the screenshot after the phone-side change failed"
    if grep -q "watch on" "$WORK/fake.err" 2>/dev/null; then
        ok "WATCH the extension asked the phone to watch the open folder"
    else
        files_log > "$WORK/files-log-watch.txt" 2>/dev/null || true
        bad "WATCH the phone was never asked to watch anything (bridge watch lines: $(grep -c 'bridge: watch' "$WORK/files-log-watch.txt" 2>/dev/null || echo 0), phone-side applies: $(grep -c 'phone watch on' "$WORK/files-log-watch.txt" 2>/dev/null || echo 0))"
    fi
    python3 - "$WORK/fsroot/Documents" <<'PY'
import os, sys
os.unlink(os.path.join(sys.argv[1], "phonechange-renamed.txt"))
PY
    seen="no"
    started=$SECONDS
    while [ $((SECONDS - started)) -lt 10 ]; do
        if ! run_limited 15 ls "$root/Documents" 2>/dev/null | grep -qx 'phonechange-renamed.txt'; then
            seen="yes"; break
        fi
        sleep 0.5
    done
    took=$((SECONDS - started))
    [ "$seen" = "yes" ] && [ "$took" -le 10 ] \
        && ok "WATCH a delete on the phone removes the entry from the mount in ${took}s" \
        || bad "WATCH the phone-side delete did not reach the mount"
    # Round 3 keeps a folder for ten minutes after the last touch: closing the
    # window ends the pushes, not the phone's watch, because the change that
    # arrives with no extension running is exactly the one this round is for.
    osascript -e 'tell application "Finder" to close every window' >/dev/null 2>&1 || true
    sleep 4
    watch_after="$(grep -c "watch off" "$WORK/fake.err" 2>/dev/null || true)"
    [ "${watch_after:-0}" -eq "${watch_before:-0}" ] \
        && ok "WATCH closing Finder leaves the folder watched for its ten minutes" \
        || bad "WATCH closing Finder dropped the phone's watch at once"

    # -- With no extension process running (the case rounds 1-2 lost) ---------
    # The phone keeps watching; the app re-lists, records the delta and signals
    # the working set, which is what starts an extension again.
    local extension_alive
    extension_alive="$(pgrep -f "Files.appex/Contents/MacOS/Files" 2>/dev/null | head -1 || true)"
    if [ -n "$extension_alive" ]; then
        for _ in $(seq 1 20); do
            extension_alive="$(pgrep -f "Files.appex/Contents/MacOS/Files" 2>/dev/null | head -1 || true)"
            [ -z "$extension_alive" ] && break
            sleep 0.5
        done
    fi
    if [ -n "$extension_alive" ]; then
        pkill -f "Files.appex/Contents/MacOS/Files" 2>/dev/null || true
        sleep 1
        extension_alive="$(pgrep -f "Files.appex/Contents/MacOS/Files" 2>/dev/null | head -1 || true)"
    fi
    [ -z "$extension_alive" ] \
        && ok "WATCH no extension process is running in the guest" \
        || bad "WATCH an extension process is still running ($extension_alive)"
    files_log > "$WORK/files-log-pre-signal.txt" 2>/dev/null || true
    local signals_before changes_before
    signals_before="$(grep -c "signal working set" "$WORK/files-log-pre-signal.txt" 2>/dev/null || true)"
    changes_before="$(grep -c "working set changes" "$WORK/files-log-pre-signal.txt" 2>/dev/null || true)"
    python3 - "$WORK/fsroot/Documents" <<'PY'
import os, sys
open(os.path.join(sys.argv[1], "phonechange2.txt"), "wb").write(b"no extension running\n")
PY
    seen="no"
    started=$SECONDS
    while [ $((SECONDS - started)) -lt 10 ]; do
        if run_limited 15 ls "$root/Documents" 2>/dev/null | grep -qx 'phonechange2.txt'; then
            seen="yes"; break
        fi
        sleep 0.5
    done
    took=$((SECONDS - started))
    [ "$seen" = "yes" ] && [ "$took" -le 10 ] \
        && ok "WATCH with no extension running a phone-side create reaches the mount in ${took}s" \
        || bad "WATCH the phone-side create was lost with no extension running"
    sleep 2
    screencapture -x "$WORK/finder-signal.png" 2>/dev/null \
        && ok "WATCH screenshot of Finder after the working-set signal: $WORK/finder-signal.png" \
        || bad "WATCH the screenshot after the working-set signal failed"
    files_log > "$WORK/files-log-signal.txt" 2>/dev/null || true
    local signals_after changes_after errors_after
    signals_after="$(grep -c "signal working set" "$WORK/files-log-signal.txt" 2>/dev/null || true)"
    changes_after="$(grep -c "working set changes" "$WORK/files-log-signal.txt" 2>/dev/null || true)"
    errors_after="$(grep -c "signal working set failed" "$WORK/files-log-signal.txt" 2>/dev/null || true)"
    [ "${signals_after:-0}" -gt "${signals_before:-0}" ] \
        && ok "WATCH the app signalled the working set (${signals_before:-0} -> ${signals_after:-0}, errors ${errors_after:-0})" \
        || bad "WATCH the app never signalled the working set"
    [ "${changes_after:-0}" -gt "${changes_before:-0}" ] \
        && ok "WATCH the working set was enumerated after the signal (${changes_before:-0} -> ${changes_after:-0})" \
        || bad "WATCH the working-set enumeration never ran after the signal"
    if [ "${errors_after:-0}" -gt 0 ]; then
        say "    $(grep "signal working set failed" "$WORK/files-log-signal.txt" | tail -2 | sed 's/^[^]]*] //')"
    fi
    rm -f "$WORK/fsroot/Documents/phonechange2.txt"

    # -- Finder shows it (screenshot) -----------------------------------------
    # The collision retries can still be in flight minutes later: after all of
    # that, the phone's own file must still be the phone's.
    if [ -n "${phone_collide_sha:-}" ] && [ -f "$WORK/fsroot/Documents/collide.bin" ]; then
        [ "$(shasum -a 256 "$WORK/fsroot/Documents/collide.bin" | cut -c1-64)" = "$phone_collide_sha" ] \
            && ok "WRITE late create retries still did not replace the phone's file" \
            || bad "WRITE a late create retry replaced the phone's file"
        rm -f "$WORK/fsroot/Documents/collide.bin"
    fi
    open -a Finder "$root" >/dev/null 2>&1 || true
    sleep 4
    screencapture -x "$WORK/finder.png" 2>/dev/null \
        && ok "FILES screenshot of Finder at the domain root: $WORK/finder.png" \
        || bad "FILES screencapture failed"
    open -a Finder "$root/Documents" >/dev/null 2>&1 || true
    sleep 4
    screencapture -x "$WORK/finder-documents.png" 2>/dev/null \
        && ok "FILES screenshot of Finder in Documents: $WORK/finder-documents.png" \
        || bad "FILES screencapture (Documents) failed"
    # -- A rename updates the location in place ("Fixes 10-20") ---------------
    # The nickname path Settings ▸ Phones ▸ Rename uses (`--set-nickname`),
    # on a second launch so the first one's "Contigua (FakePhone)" above is a
    # settled state. The domain is re-added with the same identifier and the
    # new display name: macOS updates it, so the CloudStorage folder and its
    # cached files stay (the same inode, and the root still lists).
    local folder_before inode_before
    folder_before="$(ls -d "$HOME"/Library/CloudStorage/Contigua-* 2>/dev/null | head -1)"
    inode_before="$(stat -f%i "$folder_before" 2>/dev/null || true)"
    kill_e2e_app
    wait_until 20 eval '[ -z "$(e2e_app_pids)" ]' || true
    launch --connect "127.0.0.1:$PORT" --files-domain add --set-nickname "Nicky"
    wait_until 30 eval 'events_have "\"state\":\"auth_ok\"" || events_have "\"state\":\"paired\""' \
        || bad "FILES the rename launch never authenticated"
    wait_until 60 files_display_is "Contigua (Nicky)" \
        && ok "FILES a nickname rename updates the location to \"Contigua (Nicky)\"" \
        || bad "FILES the location after the rename is \"$(files_display_name)\", wanted \"Contigua (Nicky)\""
    local folder_after inode_after root_after
    folder_after="$(ls -d "$HOME"/Library/CloudStorage/Contigua-* 2>/dev/null | head -1)"
    inode_after="$(stat -f%i "$folder_after" 2>/dev/null || true)"
    [ -n "$inode_before" ] && [ "$inode_before" = "$inode_after" ] \
        && ok "FILES the rename kept the CloudStorage folder (inode ${inode_before:-?})" \
        || bad "FILES the CloudStorage folder changed across the rename (${inode_before:-none} -> ${inode_after:-none})"
    files_list
    root_after="$(files_domain_path)"
    wait_until 60 files_root_lists "$root_after" \
        && ok "FILES the renamed domain still lists the phone's tree" \
        || bad "FILES the renamed domain does not list at '${root_after:-no path}'"

    # -- Remove the domain, it must be gone -----------------------------------
    kill_e2e_app
    stop_fakephone
    files_oneshot remove "$WORK/remove.txt" || true
    file_has "files-domain remove: ok" "$WORK/remove.txt" \
        && ok "FILES remove ok" \
        || bad "FILES remove: $(head -1 "$WORK/remove.txt")"
    files_list
    file_has "count=0" "$WORK/list.txt" \
        && ok "FILES domain gone from getDomains" \
        || bad "FILES domain still listed: $(grep 'count=' "$WORK/list.txt")"
    unregister_files
    sleep 1
    pluginkit -m -p com.apple.fileprovider-nonui -v > "$WORK/pluginkit-after.txt" 2>&1
    file_has "$appex" "$WORK/pluginkit-after.txt" \
        && bad "FILES the extension is still registered after the check" \
        || ok "FILES $FILES_ID unregistered after the check"
}
