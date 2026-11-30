# shellcheck shell=bash
# e2e/files.sh — phone files over the bridge: files, files-bridge,
# files-write and files-watch.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# check_files — read-only phone files, slices S1+S2 (docs/design/files.md §6,
# docs/PROTOCOL.md "Phone files"). The check builds a fake /sdcard, starts the
# fake phone on it and runs the app's --debug-fs-script (FsDebug.swift): each
# step's result is one `fsdebug: {...}` JSON line on app.log, with name hashes
# instead of names. Asserts: root listing names+sizes (hidden/Android rules),
# 1500-file paging, the three fs_denied paths, two whole-file reads by SHA-256,
# a stale etag, and a cancelled read that stops the phone's stream.
check_files() {
    clean
    python3 - "$WORK" <<'PY'
import json, os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("Documents", "Documents/notes", "DCIM/Camera", "many", "Android/data/x"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "Android/data/x/y"), "wb").write(b"hidden")
open(os.path.join(root, ".hidden"), "wb").write(b"hidden")
# ~40 files: 36 small ones across the folders, then the two big ones.
for i in range(36):
    folder = ["Documents", "DCIM/Camera", "Documents/notes", ""][i % 4]
    with open(os.path.join(root, folder, "file%02d.txt" % i), "wb") as handle:
        handle.write(("small %d\n" % i).encode() * (i + 1))
# Android's transient entries, inside a folder: never listed, never digested.
open(os.path.join(root, "DCIM/Camera/.trashed-abc"), "wb").write(b"trashed")
open(os.path.join(root, "DCIM/Camera/.pending-def"), "wb").write(b"pending")
with open(os.path.join(root, "big3.bin"), "wb") as handle:
    handle.write(os.urandom(3 * 1024 * 1024))
with open(os.path.join(root, "big32.bin"), "wb") as handle:
    handle.write(os.urandom(32 * 1024 * 1024))
for i in range(1500):
    open(os.path.join(root, "many", "m%04d.txt" % i), "wb").close()
PY
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-chunk-delay-ms 4" start_fake || return 1
    printf '%s\n' \
        "list" "listall many" "stat big3.bin" \
        "listall DCIM/Camera" "digest DCIM/Camera" "digest big3.bin" \
        "list .." "list /sdcard" "list Android/data" \
        "read big3.bin $WORK/out3.bin" \
        "read big32.bin $WORK/out32.bin" \
        "read big32.bin $WORK/stale.bin 0 1048576 stale" \
        "read big32.bin $WORK/cancel.bin 0 33554432 - 100" \
        > "$WORK/fs.txt"
    launch --connect "127.0.0.1:$PORT" --debug-fs-script "$WORK/fs.txt" --quit-after 300
    fs_done() { grep -q '"op":"done"' "$WORK/app.log" 2>/dev/null; }
    if ! wait_until 180 fs_done; then
        bad "FILES the debug script never finished: $(grep 'fsdebug:' "$WORK/app.log" | tail -3)"
        stop_app; stop_fakephone; return 1
    fi
    sleep 1   # the fake's writer logs the last FS_DATA frames it wrote
    python3 - "$WORK" "$WORK/fsroot" > "$WORK/fs-results.txt" <<'PY'
import hashlib, json, os, sys
work, root = sys.argv[1], sys.argv[2]
results = []

def report(ok, text):
    results.append(("ok " if ok else "bad ") + text)

lines = []
for raw in open(os.path.join(work, "app.log"), errors="replace"):
    at = raw.find("fsdebug: ")
    if at < 0:
        continue
    try:
        lines.append(json.loads(raw[at + len("fsdebug: "):]))
    except ValueError:
        pass

def h(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]

def sha_file(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()

def visible(path):
    return sorted((name for name in os.listdir(path)
                   if not name.startswith(".trashed-")
                   and not name.startswith(".pending-")
                   and not (name.startswith(".contigua-") and name.endswith(".part"))),
                  key=lambda name: name.encode("utf-8"))

def independent_digest(path):
    """docs/PROTOCOL.md's digest, computed without the phone: 16 bytes of
    SHA-256 over `name \\0 ino \\0 size \\0 mtime \\n` in name-byte order."""
    digest = hashlib.sha256()
    for name in visible(path):
        info = os.lstat(os.path.join(path, name))
        size = 0 if os.path.isdir(os.path.join(path, name)) else info.st_size
        digest.update(name.encode("utf-8")); digest.update(b"\0")
        digest.update(str(info.st_ino).encode("ascii")); digest.update(b"\0")
        digest.update(str(size).encode("ascii")); digest.update(b"\0")
        digest.update(str(info.st_mtime_ns // 1000000).encode("ascii")); digest.update(b"\n")
    return digest.hexdigest()[:32]

def listings(path):
    return [line for line in lines if line.get("op") == "list" and line.get("ok")
            and line.get("p") == h(path)]

def failure(path, op="list"):
    for line in lines:
        if line.get("op") == op and line.get("p") == h(path) and line.get("ok") is False:
            return line.get("code")
    return None

# 1. The root listing: what a person calls phone storage, with real sizes.
expected = set()
for name in os.listdir(root):
    if name.startswith(".") or name == "Android":
        continue
    info = os.lstat(os.path.join(root, name))
    size = 0 if os.path.isdir(os.path.join(root, name)) else info.st_size
    expected.add((h(name), 1 if os.path.isdir(os.path.join(root, name)) else 0, size))
pages = listings("")
got = set()
for page in pages:
    for item in page.get("items", []):
        got.add((item["n"], item["d"], item["s"]))
report(len(got) == len(expected) and got == expected,
       "[FILES-5] FILES the root listing has every visible name and size (%d items, hidden/Android "
       "left out)" % len(got))

# 2. Paging over a 1500-file folder: every name exactly once.
pages = listings("many")
names = [item["n"] for page in pages for item in page.get("items", [])]
want = {h("m%04d.txt" % i) for i in range(1500)}
report(len(pages) >= 2 and len(names) == 1500 and len(set(names)) == 1500 and set(names) == want,
       "[FILES-6] FILES paging read all 1500 names exactly once in %d pages" % len(pages))

# 3. stat.
stat = next((line for line in lines if line.get("op") == "stat" and line.get("ok")), None)
report(bool(stat) and stat["s"] == 3 * 1024 * 1024 and stat["d"] == 0
       and stat["p"] == h("big3.bin"),
       "[FILES-6] FILES stat reports big3.bin as a 3 MiB file")

# 4. The refused paths.
denied = [failure(".."), failure("/sdcard"), failure("Android/data")]
report(denied == ["fs_denied"] * 3,
       "[FILES-5] FILES '..', an absolute path and Android/data answer fs_denied (%s)" % denied)

# 5. Whole-file reads: the phone's sha256, the app's sha256 and the file on disk agree.
def read_ok(name, size):
    want = sha_file(os.path.join(root, name))
    done = [line for line in lines if line.get("op") == "read" and line.get("ok")
            and line.get("p") == h(name) and line.get("bytes") == size]
    if not done:
        report(False, "FILES %s never read back" % name)
        return
    out = os.path.join(work, "out3.bin" if name == "big3.bin" else "out32.bin")
    report(done[-1]["sha256"] == want and sha_file(out) == want,
           "[FILES-7] FILES %s read back byte-identical (%d bytes, sha %s...)" % (name, size, want[:12]))

read_ok("big3.bin", 3 * 1024 * 1024)
read_ok("big32.bin", 32 * 1024 * 1024)

# 6. A stale etag is refused and leaves no file.
report(failure("big32.bin", op="read") == "fs_stale"
       and not os.path.exists(os.path.join(work, "stale.bin")),
       "[FILES-7] FILES a stale etag answers fs_stale and writes nothing")

# 6b. FILES-35: the listing and the digest both leave Android's transient names
# out, and the phone's digest is the documented hash (checked against the bytes
# the harness computes itself).
camera = os.path.join(root, "DCIM", "Camera")
names = [item["n"] for page in listings("DCIM/Camera") for item in page.get("items", [])]
want_names = {h(name) for name in visible(camera)}
report(len(names) == len(want_names) and set(names) == want_names,
       "[FILES-35] FILES the listing leaves the transient names out (%d items)" % len(names))
digest_line = next((line for line in lines if line.get("op") == "digest"
                    and line.get("ok") and line.get("p") == h("DCIM/Camera")), None)
report(digest_line is not None and digest_line.get("digest") == independent_digest(camera),
       "[FILES-35] FILES the phone's digest is the documented hash over the visible entries")
report(failure("big3.bin", op="digest") == "fs_not_found",
       "[FILES-35] FILES a file answers not_found for its digest")

# 7. A cancelled read stops; the fake logged no chunk after the cancel marker.
cancelled = any(line.get("op") == "read" and line.get("ok") is False
                and line.get("p") == h("big32.bin") and line.get("code") == "cancelled"
                for line in lines)
read_id, before, after = None, 0, 0
order = []   # ("sent"|"cancel", id) in the fake's write order
for raw in open(os.path.join(work, "fake.err"), errors="replace"):
    line = raw.strip()
    if line.startswith("fakephone: fs cancel id="):
        order.append(("cancel", int(line.rsplit("=", 1)[1])))
    elif line.startswith("fakephone: fs sent id="):
        order.append(("sent", int(line.split()[3].split("=")[1])))
at = next((i for i, item in enumerate(order) if item[0] == "cancel"), None)
if at is not None:
    read_id = order[at][1]
    before = sum(1 for kind, ident in order[:at] if kind == "sent" and ident == read_id)
    after = sum(1 for kind, ident in order[at + 1:] if kind == "sent" and ident == read_id)
report(cancelled and read_id is not None and before > 0 and after <= 1,
       "[FILES-7] FILES the cancelled read stopped on the phone (cancel after %d chunks, %d chunk "
       "after it)" % (before, after))

for line in results:
    print(line)
PY
    while IFS= read -r line; do
        case "$line" in
            ok\ *) ok "${line#ok }" ;;
            bad\ *) bad "${line#bad }" ;;
        esac
    done < "$WORK/fs-results.txt"
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# --- Finder bridge (docs/design/files.md §3, files-bridge) ------------------
#
# The app's side of phone files in Finder, with no File Provider on this Mac:
# the app listens on a socket in the run's work dir (`--files-bridge-dir`, a
# test hook) and scripts/files-bridge-driver.py speaks the extension's wire at
# it. Asserts hello, the root listing (hidden/Android rules), paging, stat, two
# byte-identical whole-file reads, a cancel that stops the phone's stream, the
# fs_denied path, and `offline` after fakephone is killed.

# files_bridge_socket — the socket path `--files-bridge-dir $WORK/bridge` uses
# (or BRIDGE_DIR, for the relaunch phase's own directory).
files_bridge_socket() {
    local dir="${BRIDGE_DIR:-$WORK/bridge}"
    if [ "$PROFILE" = default ]; then
        printf '%s\n' "$dir/files.sock"
    else
        printf '%s\n' "$dir/files-$PROFILE.sock"
    fi
}

# files_bridge_driver <phase> — run the driver and turn its lines into PASS/FAIL.
files_bridge_driver() {
    local phase="$1" out="$WORK/bridge-$1.txt"
    shift || true
    "$MACOS/scripts/files-bridge-driver.py" --socket "$(files_bridge_socket)" \
        --root "$WORK/fsroot" --work "$WORK" --fake-err "$WORK/fake.err" \
        --phase "$phase" "$@" > "$out" 2>&1
    while IFS= read -r line; do
        case "$line" in
            ok\ *) ok "${line#ok }" ;;
            bad\ *) bad "${line#bad }" ;;
            *) [ -n "$line" ] && say "    $line" ;;
        esac
    done < "$out"
}

check_files_bridge() {
    clean
    python3 - "$WORK" <<'PY'
import os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("Documents", "Documents/notes", "DCIM/Camera", "many", "Android/data/x"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "Android/data/x/y"), "wb").write(b"hidden")
open(os.path.join(root, ".hidden"), "wb").write(b"hidden")
# ~40 files in Documents; the rest of the root is the same shape as `files`.
for i in range(40):
    with open(os.path.join(root, "Documents", "file%02d.txt" % i), "wb") as handle:
        handle.write(("small %d\n" % i).encode() * (i + 1))
with open(os.path.join(root, "DCIM/Camera/photo.jpg"), "wb") as handle:
    handle.write(b"\xff\xd8\xff\xe0" + os.urandom(4096))
with open(os.path.join(root, "Documents/report.pdf"), "wb") as handle:
    handle.write(b"%PDF-1.4\n")
with open(os.path.join(root, "big3.bin"), "wb") as handle:
    handle.write(os.urandom(3 * 1024 * 1024))
with open(os.path.join(root, "big32.bin"), "wb") as handle:
    handle.write(os.urandom(32 * 1024 * 1024))
for i in range(1500):
    open(os.path.join(root, "many", "m%04d.txt" % i), "wb").close()
PY
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-chunk-delay-ms 4" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --files-bridge-dir "$WORK/bridge"
    wait_until 30 file_has "files-bridge: ok" "$WORK/app.log" \
        && ok "BRIDGE the app listens on the test bridge socket" \
        || bad "BRIDGE no bridge socket: $(grep 'files-bridge' "$WORK/app.log" | tail -2)"
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE the app never authenticated"; stop_app; stop_fakephone; return 1; }
    files_bridge_driver online
    # A relaunch with Finder files already on: the domain is still added, the
    # bridge socket died with the old process, and v103 returned from
    # ensureDomain() before starting it — the extension then found "the app is
    # not reachable" and Finder said "Your device couldn't connect to the
    # server". The hook presents the domain as existing (no File Provider on
    # this Mac); the bridge must come up anyway and answer hello.
    stop_app
    defaults write "$DEFAULTS_SUITE" files.showInFinder -bool true
    launch --connect "127.0.0.1:$PORT" --files-domain-seen "$WORK/bridge-seen"
    if wait_until 20 [ -S "$WORK/bridge-seen/files-$PROFILE.sock" ]; then
        ok "BRIDGE a relaunch with the domain present brings the socket up"
        BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver online
    else
        bad "BRIDGE a relaunch with the domain present left no bridge socket"
        stop_app
        stop_fakephone
        return 1
    fi
    # Thumbnails (FILES-22/23/25/26/29, R-1). The fake phone serves one
    # synthetic 16x16 JPEG; the tree has a PDF and a text file next to the
    # photo, so the app's type filter can be seen keeping them off the phone.
    python3 - "$WORK" <<'THUMBFIX'
import base64, os, sys
work = sys.argv[1]
jpeg = ("/9j/4AAQSkZJRgABAgAAAQABAAD//gAPTGF2YzYzLjEuMTAyAP/bAEMACAoKCwoLDQ0N"
        "DQ0NEA8QEBAQEBAQEBAQEBISEhUVFRISEhAQEhIUFBUVFxcXFRUVFRcXGRkZHh4cHCMj"
        "JCsrM//EAEwAAQEAAAAAAAAAAAAAAAAAAAAGAQEBAAAAAAAAAAAAAAAAAAAFBhABAAAAAAAA"
        "AAAAAAAAAAAAABEBAAAAAAAAAAAAAAAAAAAAAP/AABEIABAAEAMBIgACEQADEQD/2gAM"
        "AwEAAhEDEQA/AJ0BVAH/2Q==")
with open(os.path.join(work, "thumb.jpg"), "wb") as handle:
    handle.write(base64.b64decode(jpeg))
open(os.path.join(work, "fsroot", "Documents", "report.pdf"), "wb").write(b"%PDF-1.4\n")
THUMBFIX
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb --thumb-fixture "$WORK/thumb.jpg"
    if python3 - "$WORK/events.jsonl" <<'THUMBCOUNT'
import json, sys
events = [json.loads(line) for line in open(sys.argv[1], errors="replace") if line.strip()]
thumbs = [e for e in events if e.get("ev") == "fs" and e.get("kind") == "thumb"]
# Exactly one ask reached the phone, for the photo, at the long side.
sys.exit(0 if len(thumbs) == 1 and thumbs[0].get("size") == 512 else 1)
THUMBCOUNT
    then
        ok "BRIDGE [FILES-22/23] one fs.thumb at 512: the PDF and the folder asked nothing"
    else
        bad "BRIDGE [FILES-22/23] the phone saw the wrong fs.thumb count or size"
    fi
    # A phone that holds every answer: 3 live, the fourth queued, then the
    # deadline on the one still held.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-mode hold" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated (hold)"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb-hold
    cp "$WORK/fake.err" "$WORK/fake-thumb-hold.err" 2>/dev/null || true
    cp "$WORK/events.jsonl" "$WORK/events-thumb-hold.jsonl" 2>/dev/null || true
    # hold_once: the first answer is held, so the fourth ask starts only when
    # two of the first three end.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-mode hold_once" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated (hold_once)"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb-once
    cp "$WORK/fake.err" "$WORK/fake-thumb-once.err" 2>/dev/null || true
    cp "$WORK/events.jsonl" "$WORK/events-thumb-once.jsonl" 2>/dev/null || true
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-mode hold" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated (timeout)"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb-timeout
    cp "$WORK/fake.err" "$WORK/fake-thumb-timeout.err" 2>/dev/null || true
    # A slow phone: one generator at 1 s a picture, 12 asks queued three at a
    # time. The last waits ~9 s before it starts — past the old 8 s measured
    # from the ask — and still answers: queue time is not the phone's work.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-delay-ms 1000" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated (slow)"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb-slow --thumb-fixture "$WORK/thumb.jpg"
    cp "$WORK/fake.err" "$WORK/fake-thumb-slow.err" 2>/dev/null || true
    log show --last 6m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null \
        | grep -oE 'thumb: .*|fs: cancel.*|bridge: fs cancel|session: fs.cancel sent.*' > "$WORK/thumb-log.txt" 2>/dev/null || true
    say "thumb queue log: $(tail -6 "$WORK/thumb-log.txt" | tr '\n' ' ')"
    sends="$(grep -c 'session: fs.cancel sent ok=true' "$WORK/thumb-log.txt" 2>/dev/null || true)"
    [ "${sends:-0}" -ge 5 ] \
        && ok "BRIDGE [FILES-25/29] the app sent all five fs.cancel messages ($sends)" \
        || bad "BRIDGE [FILES-25/29] the app sent $sends fs.cancel messages, wanted 5"
    # A phone that makes no picture: fs_no_thumb is permanent and a text file
    # never asks at all.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-thumb $WORK/thumb.jpg --fs-thumb-mode no_thumb" start_fake || return 1
    wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""' \
        || { bad "BRIDGE THUMB the app never re-authenticated (no_thumb)"; stop_app; stop_fakephone; return 1; }
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver thumb-none
    # The phone goes away: every dataless request must answer offline. The
    # session's teardown runs through its rejoin grace, so let detach() land
    # before asking the bridge (a hello during it still says connected).
    stop_fakephone
    wait_until 5 no_fakephone
    sleep 3
    BRIDGE_DIR="$WORK/bridge-seen" files_bridge_driver offline
    # Nothing about the bridge may put a name, a path or bytes in the app log:
    # os_log carries op names, counts and lengths only (design §4).
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null \
        | grep -o 'bridge: .*' > "$WORK/bridge-log.txt" 2>/dev/null || true
    if grep -q "bridge: list page" "$WORK/bridge-log.txt"; then
        ok "BRIDGE the app logged op names and counts only"
    else
        bad "BRIDGE the app logged no bridge activity: $(head -2 "$WORK/bridge-log.txt")"
    fi
    if python3 - "$WORK/fsroot" "$WORK/bridge-log.txt" <<'PY'
import os, sys
root, log = sys.argv[1], sys.argv[2]
text = open(log, errors="replace").read()
names = set(os.listdir(root)) | set(os.listdir(os.path.join(root, "Documents")))
# A logged name would read like a path or a quoted name; op words ("too many
# live ids") must not trip the check.
bad = [name for name in names
       if ("/" + name) in text or (name + "/") in text or ('"' + name + '"') in text]
sys.exit(1 if bad else 0)
PY
    then
        ok "BRIDGE no file name from the tree appears in the app log"
    else
        bad "BRIDGE a file name appears in the app log"
    fi
    stop_app
}


# check_files_write — the write path (slice S4, docs/design/files.md §6): the
# driver plays the extension and drives create/modify/delete over the app's
# bridge. Asserts a 3 MiB and a 32 MiB create land byte-identical with no
# staging file left, edit/rename/move keep the item id, delete removes it, a
# stale base keeps both copies, a write into Android/data is denied, and a
# phone killed mid-write ends the request offline with nothing partial left
# after it restarts. No File Provider anywhere.
check_files_write() {
    clean
    python3 - "$WORK" <<'PY'
import os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("Documents", "DCIM/Camera", "Android/data/x"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "Android/data/x/y"), "wb").write(b"hidden")
open(os.path.join(root, ".hidden"), "wb").write(b"hidden")
with open(os.path.join(root, "Documents/notes.txt"), "wb") as handle:
    handle.write(b"small notes\n")
with open(os.path.join(root, "DCIM/Camera/photo.jpg"), "wb") as handle:
    handle.write(b"\xff\xd8\xff\xe0" + b"p" * 4096)
PY
    FAKE_ARGS="--fs-root $WORK/fsroot --fs-write-delay-ms 1" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --files-bridge-dir "$WORK/bridge"
    wait_until 30 file_has "files-bridge: ok" "$WORK/app.log" \
        && ok "WRITE the app listens on the test bridge socket" \
        || bad "WRITE no bridge socket: $(grep 'files-bridge' "$WORK/app.log" | tail -2)"
    if ! wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""'; then
        bad "WRITE the app never authenticated"
        stop_app; stop_fakephone; return 1
    fi
    files_bridge_driver write
    files_bridge_driver kill --fake-pid "$FAKE_PID"
    wait_until 10 no_fakephone
    # The phone comes back on the same tree: a killed write must have left
    # neither its staging file nor a partial target.
    FAKE_ARGS="--fs-root $WORK/fsroot" start_fake || { bad "WRITE fakephone did not restart"; stop_app; return 1; }
    sleep 1
    if python3 - "$WORK/fsroot" <<'PY'
import os, sys
root = sys.argv[1]
staging = [os.path.join(base, name) for base, _d, names in os.walk(root)
           for name in names if name.startswith(".contigua-") and name.endswith(".part")]
partial = os.path.exists(os.path.join(root, "PDWrite-kill.bin"))
print("staging=%d partial=%s" % (len(staging), partial))
sys.exit(1 if staging or partial else 0)
PY
    then
        ok "WRITE the killed write left no staging file and no partial file"
    else
        bad "WRITE the killed write left something behind on the fake tree"
    fi
    # Nothing about a write may put a name or a byte value in the app log.
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null \
        | grep -o 'bridge: write.*' > "$WORK/write-log.txt" 2>/dev/null || true
    if grep -q "bridge: write" "$WORK/write-log.txt"; then
        ok "WRITE the app logged write op names and sizes only"
    else
        bad "WRITE the app logged no write activity"
    fi
    if python3 - "$WORK/fsroot" "$WORK/write-log.txt" <<'PY'
import os, sys
root, log = sys.argv[1], sys.argv[2]
text = open(log, errors="replace").read()
names = set(os.listdir(root)) | {"a3.bin", "a32.bin", "stale.bin", "renamed.bin", "PDWrite"}
bad = [name for name in names if name and (name + " (from Mac)" in text or "/" + name in text)]
sys.exit(1 if bad else 0)
PY
    then
        ok "WRITE no file name from the tree appears in the app log"
    else
        bad "WRITE a file name appears in the app log"
    fi
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}

# check_files_watch — remote changes (slice S5, docs/design/files.md §2/§5):
# the driver plays the extension, opens folder A (bridge watch), and creates,
# edits, renames and deletes files there while fakephone watches. Each move must
# arrive as a bridge signal plus the right delta (the rename keeps the item id),
# a change in an unwatched folder B must say nothing, the Mac's own write must
# not echo, and closing A (or killing the driver) must stop the watch on the
# phone. No File Provider anywhere.
WATCH_FOLDERS=""   # the 65 folders the watch-set step touches, set by the check

check_files_watch() {
    clean
    python3 - "$WORK" <<'PY'
import os, sys
work = sys.argv[1]
root = os.path.join(work, "fsroot")
for folder in ("A", "B"):
    os.makedirs(os.path.join(root, folder), exist_ok=True)
open(os.path.join(root, "A", "seed.txt"), "wb").write(b"seed\n")
# Android's transient entries, at two depths: neither is a phone file.
open(os.path.join(root, "A", ".trashed-x"), "wb").write(b"trashed\n")
open(os.path.join(root, "A", ".pending-x"), "wb").write(b"pending\n")
# [FILES-33] B is the folder Finder is not showing: five files the reconnect's
# resync must compare without a listing from the extension.
for index in range(1, 6):
    open(os.path.join(root, "B", "b%d.txt" % index), "wb").write(b"b\n")
# [FILES-31] the folder the record outlives the app for: five files now, two
# gone and one added while the app is stopped.
os.makedirs(os.path.join(root, "P"), exist_ok=True)
for index in range(1, 6):
    open(os.path.join(root, "P", "p%d.txt" % index), "wb").write(b"file\n")
# 65 folders for the watch-set cap: the 65th touch drops the least recently
# touched and the phone never watches more than 64.
for index in range(65):
    os.makedirs(os.path.join(root, "W%02d" % index), exist_ok=True)
PY
    WATCH_FOLDERS="$(python3 -c 'print(",".join("W%02d" % i for i in range(65)))')"
    # The record and log are per profile and outlive a run: start from none so
    # the first listing's diff is this run's.
    rm -f "$HOME/Library/Application Support/Contigua-$PROFILE/files-ids.json" \
          "$HOME/Library/Application Support/Contigua-$PROFILE/files-replica.json"
    FAKE_ARGS="--fs-root $WORK/fsroot" start_fake || return 1
    # The ten minutes are shortened for this run only (design "S5 round 3").
    PD_FILES_WATCH_TTL=20 launch --connect "127.0.0.1:$PORT" --files-bridge-dir "$WORK/bridge"
    wait_until 30 file_has "files-bridge: ok" "$WORK/app.log" \
        && ok "WATCH the app listens on the test bridge socket" \
        || bad "WATCH no bridge socket: $(grep 'files-bridge' "$WORK/app.log" | tail -2)"
    if ! wait_until 30 eval 'events_have "\"state\":\"paired\"" || events_have "\"state\":\"auth_ok\""'; then
        bad "WATCH the app never authenticated"
        stop_app; stop_fakephone; return 1
    fi
    # Idle before anyone opens a folder.
    if grep -q "watch on" "$WORK/fake.err" 2>/dev/null; then
        bad "WATCH the phone watched something before a folder was opened"
    else
        ok "WATCH nothing is watched while no folder is open"
    fi
    files_bridge_driver watch
    if grep -q "watch on 1" "$WORK/fake.err" 2>/dev/null; then
        ok "WATCH the phone watched the open folder"
    else
        bad "WATCH the phone never watched the folder"
    fi
    if grep -q "changes" "$WORK/fake.err" 2>/dev/null; then
        ok "WATCH the phone reported coalesced changes as counts"
    else
        bad "WATCH the phone logged no change batch"
    fi
    # The watch set: 65 folders keep at most 64 (LRU), and a folder untouched
    # for the test-shortened TTL is unwatched. The driver plays the extension.
    "$MACOS/scripts/files-bridge-driver.py" --socket "$(files_bridge_socket)" \
        --root "$WORK/fsroot" --work "$WORK" --fake-err "$WORK/fake.err" \
        --phase watchset --ttl 20 --watch-folders "$WATCH_FOLDERS" \
        > "$WORK/bridge-watchset.txt" 2>&1
    while IFS= read -r line; do
        case "$line" in
            ok\ *) ok "${line#ok }" ;;
            bad\ *) bad "${line#bad }" ;;
            *) [ -n "$line" ] && say "    $line" ;;
        esac
    done < "$WORK/bridge-watchset.txt"
    if grep -q "fakephone: watch on 64" "$WORK/fake.err" 2>/dev/null; then
        ok "WATCH the phone never watched more than 64 folders"
    else
        bad "WATCH the phone's watch count went past 64: $(grep "watch on" "$WORK/fake.err" | tail -1)"
    fi
    if [ "$(grep -c "fakephone: watch off" "$WORK/fake.err" 2>/dev/null || true)" -ge 2 ]; then
        ok "WATCH watches were dropped: the LRU at the cap and the TTL expiry"
    else
        bad "WATCH no watch off beyond the first: $(grep "watch off" "$WORK/fake.err" | tail -1)"
    fi
    # Names never reach the app log; counts and ids only (design §4).
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null \
        | grep -o 'bridge: .*' > "$WORK/watch-log.txt" 2>/dev/null || true
    if python3 - "$WORK/watch-log.txt" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
names = ("A", "B", "seed.txt", "one.txt", "one-renamed.txt", "two.txt", "after.txt")
sys.exit(1 if any(("/" + name) in text or ('"' + name + '"') in text for name in names) else 0)
PY
    then
        ok "WATCH the app log carries no file names"
    else
        bad "WATCH a file name appears in the app log"
    fi
    # [FILES-31] The replica record outlives the app: the phone loses two files
    # and gains one while the app is stopped, and the first listing after the
    # restart must report exactly that within 5 s.
    files_bridge_driver persist --stage before
    sleep 1  # the record and log are written in one coalesced save (250 ms)
    stop_app
    python3 - "$WORK" <<'PY'
import os, sys
folder = os.path.join(sys.argv[1], "fsroot", "P")
names = sorted(os.listdir(folder))
os.unlink(os.path.join(folder, names[0]))
os.unlink(os.path.join(folder, names[1]))
open(os.path.join(folder, "p6.txt"), "wb").write(b"six\n")
PY
    PD_FILES_WATCH_TTL=20 launch --connect "127.0.0.1:$PORT" --files-bridge-dir "$WORK/bridge"
    wait_until 30 file_has "files-bridge: ok" "$WORK/app.log" \
        && ok "PERSIST the restarted app listens on the test bridge socket" \
        || bad "PERSIST no bridge socket after the restart: $(grep 'files-bridge' "$WORK/app.log" | tail -2)"
    files_bridge_driver persist --stage after
    log show --last 3m --info \
        --predicate 'subsystem == "app.contigua.mac" AND category == "files"' 2>/dev/null \
        | grep -o 'bridge: .*' > "$WORK/persist-log.txt" 2>/dev/null || true
    if python3 - "$WORK/persist-log.txt" <<'PY'
import sys
text = open(sys.argv[1], errors="replace").read()
names = ("P", "p1.txt", "p6.txt")
sys.exit(1 if any(("/" + name) in text or ('"' + name + '"') in text for name in names) else 0)
PY
    then
        ok "PERSIST [FILES-31] the app log carries no file names"
    else
        bad "PERSIST [FILES-31] a file name appears in the app log"
    fi
    # [FILES-33] The reconnect resync: B is in the record but not on screen, and
    # its watch is allowed to lapse before the session drops, so only the ready's
    # one fs.digest can notice the phone's two deleted and one added file.
    files_bridge_driver resync --stage before
    sleep 21  # the test TTL is 20 s: the watch set is empty for the reconnect
    stop_fakephone
    wait_until 5 no_fakephone
    python3 - "$WORK" <<'PY'
import os, sys
folder = os.path.join(sys.argv[1], "fsroot", "B")
names = sorted(name for name in os.listdir(folder)
               if not name.startswith(".trashed-") and not name.startswith(".pending-"))
os.unlink(os.path.join(folder, names[0]))
os.unlink(os.path.join(folder, names[1]))
open(os.path.join(folder, "b-new.txt"), "wb").write(b"new\n")
PY
    FAKE_ARGS="--fs-root $WORK/fsroot" start_fake || return 1
    # The driver waits for the app's bridge to say connected, then reads the
    # working set: it never lists the folder itself.
    files_bridge_driver resync --stage after
    stop_app
    stop_fakephone
    wait_until 5 no_fakephone
}
