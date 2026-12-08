# shellcheck shell=bash
# e2e/lib.sh — the harness every e2e check shares: the run's constants and
# PASS/FAIL counters, say/ok/bad/skip, launch and lifecycle (start_fake,
# launch, clean, finish), the shared app, the run lock and port, the helper
# binaries, the quiet watch and watchdog, the virtual display, waits and
# captures; then the helpers several check modules read (the chrome state,
# the phone's rx log, the Share and Dock registrations); then the end-of-run
# reports and the e2e bundle build.
# Sourced first by check-e2e.sh, which sets MACOS and ROOT. It only defines
# functions and assigns constants, so sourcing it starts nothing: the TLS
# python gate, caffeinate and the exit trap stay in check-e2e.sh.

FAKEPHONE="$ROOT/tools/fakephone/fakephone.py"
PROFILE="${PD_E2E_PROFILE:-e2e}"
# The fake phone needs a TLS 1.3 interpreter (docs/design/e2ee.md §6): the
# system python3 links LibreSSL, so PD_FAKE_TLS_PYTHON names python3.11+.
FAKE_PY="${PD_FAKE_TLS_PYTHON:-$(command -v python3.11 || echo /usr/bin/python3)}"
E2E_BUNDLE="${PD_E2E_PREBUILT:-$MACOS/build/e2e/Contigua.app}"
APP="$E2E_BUNDLE/Contents/MacOS/Contigua"
CGINPUT="$MACOS/scripts/cgevent-input.swift"
TOOLS="/tmp/contigua-e2e-tools"
# Named by the source's hash: other checkouts share $TOOLS, and a helper built from
# their (older or newer) source must not be taken for this one.
CGBIN="$TOOLS/cgevent-$(shasum "$CGINPUT" | cut -c1-12)"
MENUBAR_SRC="$MACOS/scripts/menubar-item.swift"
MENUBARBIN="$TOOLS/menubar-item-$(shasum "$MENUBAR_SRC" | cut -c1-12)"
AXDUMP_SRC="$MACOS/scripts/ax-dump.swift"
AXDUMPBIN="$TOOLS/ax-dump-$(shasum "$AXDUMP_SRC" | cut -c1-12)"
WATCH_SRC="$MACOS/scripts/quiet-watch.swift"
WATCHBIN="$TOOLS/quiet-watch-$(shasum "$WATCH_SRC" | cut -c1-12)"
LOAD_SRC="$MACOS/scripts/pd-load.swift"
LOADBIN="$TOOLS/pd-load-$(shasum "$LOAD_SRC" | cut -c1-12)"
VDISPLAY_SRC="$MACOS/scripts/pd-vdisplay.swift"
VDISPLAYBIN="$TOOLS/pd-vdisplay-$(shasum "$VDISPLAY_SRC" | cut -c1-12)"
# The guard (pd-watchdog.sh): no run may leave the Mac's display plumbing
# burning the way the old per-launch displays once did.
WATCHDOG="$MACOS/scripts/pd-watchdog.sh"
# PD_E2E_VISIBLE=1: the app runs as a normal foreground app on the real screens
# and the checks that need real input run too (debugging). Otherwise the run is
# quiet: see "Running the e2e checks while you work" in docs/TRY-IT.md.
VISIBLE="${PD_E2E_VISIBLE:-0}"
LOCK_DIR="/tmp/contigua-e2e.lock"
KEYCHAIN_SERVICE="app.contigua.mac.$PROFILE"
DEFAULTS_SUITE="app.contigua.mac.$PROFILE"

PASS=0
FAIL=0

say()  { printf '%s\n' "$*"; }
ok()   { PASS=$((PASS + 1)); printf 'PASS %s\n' "$*"; }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$*"; }

# The one machine-readable place for NFR limits (docs/NFR.md).
NFR_LIMITS="${CONTIGUA_NFR_LIMITS:-$MACOS/scripts/nfr-limits.json}"

# nfr_limit KEY — that limit from nfr-limits.json. A missing key is a broken
# check, not a pass: it stops the run instead of silently disabling a limit.
nfr_limit() {
    local value
    value="$(python3 - "$NFR_LIMITS" "$1" <<'PY'
import json, sys
with open(sys.argv[1]) as handle:
    limits = json.load(handle)
value = limits.get(sys.argv[2])
if isinstance(value, bool) or value is None:
    sys.exit(3)
print(value)
PY
)" || { say "NFR limits: no '$1' in $NFR_LIMITS"; exit 3; }
    printf '%s\n' "$value"
}

# PIDs of the e2e app only: the command line must start with the e2e executable.
# The user's build/Contigua.app is a different path and never matches.
e2e_app_pids() {
    ps -axww -o pid=,command= | awk -v exe="$APP --profile $PROFILE" '{
        pid = $1
        sub(/^ *[0-9]+ +/, "")
        if (index($0, exe) == 1) print pid
    }'
}

kill_e2e_app() {
    local pids
    pids="$(e2e_app_pids)"
    [ -n "$pids" ] && kill $pids >/dev/null 2>&1
    return 0
}

# release_inputs — lift any key or mouse button the rig left down (cgevent-input
# release-all). Only the run that holds the lock may: cutting another run's
# drag short is not ours to do.
release_inputs() {
    [ -n "${HOLDS_LOCK:-}" ] || return 0
    [ -x "$CGBIN" ] && "$CGBIN" release-all >/dev/null 2>&1
    return 0
}

# Only a run that holds the lock may stop processes: a run that gave up waiting
# for the lock must leave the running one's app and fakephone alone.
finish() {
    if [ -n "${HOLDS_LOCK:-}" ]; then
        release_inputs
        end_shared
        kill_e2e_app
        stop_fakephone
        stop_vdisplay
        stop_watchdog app
        unregister_share
        unregister_files
        remove_dock_apps
        sweep_test_registrations
    fi
    stop_watch
    stop_load
    stop_watchdog vdisplay
    stop_watchdog app
    kill "$CAFFEINATE_PID" >/dev/null 2>&1
    release_lock
}

# clear_profile_state — the e2e profile's pairing keys and defaults, nothing else.
clear_profile_state() {
    case "$PROFILE" in
        default|"") say "refusing to clear profile '$PROFILE'"; exit 3 ;;
    esac
    # A key created by a *different* build makes macOS show a modal Keychain
    # permission dialog, which hangs the app; remove every item, not just one.
    # Bounded: a blocked `security` call is the other unbounded step `clean`
    # makes on every styles cell.
    local removed=0
    while run_limited 10 security delete-generic-password -s "$KEYCHAIN_SERVICE" >/dev/null 2>&1; do
        removed=$((removed + 1))
        [ "$removed" -lt 20 ] || break
    done
    # Pairing state = the Mac identity + per-phone pins in the profile
    # folder; the checks pair from scratch each run, so both must go.
    local support="$HOME/Library/Application Support/Contigua-$PROFILE"
    rm -f "$support/identity.json" "$support/pins.json"
    defaults delete "$DEFAULTS_SUITE" >/dev/null 2>&1
    return 0
}

clean() {
    end_shared
    kill_e2e_app
    stop_fakephone
    remove_dock_apps
    sleep 1
    rm -rf "$WORK"
    mkdir -p "$WORK" "$SHOTS"
    clear_profile_state
}

# sweep_test_registrations — remove the test copies and extensions a run (or a
# killed run) left in LaunchServices and PlugInKit. The allow-list, the removal
# and the one count line live in the script (docs/design/e2e-rig.md); it always
# exits 0, so cleanup can never turn a check's result into a failure.
sweep_test_registrations() {
    bash "$MACOS/scripts/sweep-test-registrations.sh" || true
}

# start_fake [state-file] — same port every time, never mDNS. FAKE_ALLOW_DELAY
# makes the "person" take that many seconds to tap Allow; FAKE_ARGS adds flags.
# stdout goes to fake.log, stderr to fake.err (fakephone puts the listening
# line and its receive diagnostics on stderr): grep both when a line may be
# either. Starts fakephone with FAKE_PY — it needs a TLS 1.3 python.
start_fake() {
    local state="${1:-$WORK/state.json}"
    # The phone's name may carry a space, so it cannot ride the word-split
    # FAKE_ARGS; it is one quoted element of a non-empty array.
    local args=(--port "$PORT" --no-mdns --auto-allow --allow-delay "${FAKE_ALLOW_DELAY:-0}")
    [ -n "${FAKE_NAME:-}" ] && args+=(--name "$FAKE_NAME")
    # shellcheck disable=SC2086
    "$FAKE_PY" "$FAKEPHONE" "${args[@]}" ${FAKE_ARGS:-} \
        --events "$WORK/events.jsonl" \
        --state "$state" > "$WORK/fake.log" 2> "$WORK/fake.err" &
    FAKE_PID=$!
    for _ in $(seq 1 40); do
        grep -q "listening" "$WORK/fake.log" "$WORK/fake.err" 2>/dev/null && return 0
        sleep 0.25
    done
    say "fakephone did not start:"; cat "$WORK/fake.log" "$WORK/fake.err"; return 1
}

# apply_mac_defaults — experiment keys for the run's profile (`stream.present=
# paced stream.pixels=panel`). check-e2e clears the suite at every check's
# start, so an outside `defaults write` would not survive; this is the hook the
# strategy bench uses to run the same checks with a Mac switch on.
apply_mac_defaults() {
    local pair
    for pair in ${PD_E2E_MAC_DEFAULTS:-}; do
        defaults write "$DEFAULTS_SUITE" "${pair%%=*}" -string "${pair#*=}"
    done
}

# launch <args...> — starts the app as a direct child so `wait` works. Quiet runs
# add --background: no activation, no Dock icon, windows on a virtual display.
launch() {
    local quiet=() arg previous=""
    apply_mac_defaults
    [ "$VISIBLE" = "1" ] || quiet=(--background)
    # A relaunch must never be read through the last launch's chrome state (it
    # may already say loading=0): the file starts empty with every launch.
    for arg in "$@"; do
        [ "$previous" = "--debug-chrome-state" ] && rm -f "$arg"
        previous="$arg"
    done
    "$APP" --profile "$PROFILE" ${quiet[@]+"${quiet[@]}"} "$@" > "$WORK/app.log" 2>&1 &
    APP_PID=$!
    start_watchdog app "$APP_PID"
}

# gui_run <command...> — run in the VM's logged-in GUI (Aqua) session. check-e2e
# itself runs over ssh; `open` and accessibility scripting need that session.
gui_run() {
    perl -e 'alarm 150; exec @ARGV' sudo -n launchctl asuser "$(id -u)" sudo -n -u "$(id -un)" "$@"
}

# open_quiet <open args...> — LaunchServices `open` that does not bring the app
# forward in a quiet run.
open_quiet() { if [ "$VISIBLE" = "1" ]; then open "$@"; else open -g "$@"; fi; }

# skip <name> <reason> — a step this machine cannot run. A SKIP is not a
# failure: the suite says why it did not run and moves on.
skip() { say "SKIP $1 ($2)"; }

# skip_visible <name> — a step that needs real input through the window server.
skip_visible() { skip "$1" "needs real input; PD_E2E_VISIBLE=1 runs it"; }

# cg_input <cgevent args...> — a real-input step (visible runs only): the watcher
# counts any pointer move while the marker exists.
cg_input() {
    touch "$WORK/input-step"
    "$CGBIN" "$@" >/dev/null
    local status=$?
    rm -f "$WORK/input-step"
    return $status
}

build_watch() {
    if [ ! -x "$WATCHBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$WATCH_SRC" -o "$WATCHBIN" >/dev/null 2>&1 || { say "could not build $WATCH_SRC"; return 1; }
    fi
}

# start_watch — samples focus, pointer and windows for the whole run (quiet-watch.swift).
# This run's processes: the e2e bundle, anything under $WORK (Dock shims made with
# --dock-dir), the profile's automatic Dock apps and the helper tools in $TOOLS.
# Its files sit next to $WORK, which every check clears.
start_watch() {
    QUIET_FILE="$WORK-quiet.txt"
    QUIET_DETAILS="$WORK-quiet-details.txt"
    rm -f "$QUIET_FILE" "$QUIET_DETAILS"
    "$WATCHBIN" --summary "$QUIET_FILE" --details "$QUIET_DETAILS" \
        --input-marker "$WORK/input-step" \
        --prefix "$E2E_BUNDLE/" --prefix "$WORK/" --prefix "$(profile_dock_dir)/" --prefix "$TOOLS/" &
    WATCH_PID=$!
}

stop_watch() {
    [ -n "${WATCH_PID:-}" ] || return 0
    kill "$WATCH_PID" >/dev/null 2>&1
    wait "$WATCH_PID" 2>/dev/null
    WATCH_PID=""
}

# start_watchdog <slot> <pid> — one of the run's processes is watched
# (pd-watchdog.sh): the run's virtual display and every app launch, the two
# things here that make macOS reconfigure what it shows. A watchdog that fires
# kills its processes and appends "WATCHDOG killed reason=…" to the run's log;
# watchdog_report below turns that into the run's FAIL. One watchdog guards the
# whole run through its targets file, one "<slot> <pid>" line per slot; <slot>
# pairs the start with the stop.
start_watchdog() {
    local slot="$1" target="$2"
    set_watchdog_target "$slot" "$target"
    if [ -z "${WD_PID:-}" ] || ! kill -0 "$WD_PID" 2>/dev/null; then
        "$WATCHDOG" --targets "$WATCHDOG_TARGETS" >> "$WATCHDOG_LOG" 2>&1 &
        WD_PID=$!
    fi
}

# set_watchdog_target <slot> [pid] — the slot's line in the targets file is
# replaced (or removed without a pid); the file is swapped in whole.
set_watchdog_target() {
    local slot="$1" target="${2:-}"
    { grep -v "^$slot " "$WATCHDOG_TARGETS" 2>/dev/null
      [ -z "$target" ] || echo "$slot $target"; } > "$WATCHDOG_TARGETS.tmp"
    mv "$WATCHDOG_TARGETS.tmp" "$WATCHDOG_TARGETS"
}

# stop_watchdog <slot> — nothing to watch in the slot any more. The watchdog
# itself stops with the last slot, so no watcher outlives the run.
stop_watchdog() {
    local slot="$1"
    [ -n "${WATCHDOG_TARGETS:-}" ] && [ -f "$WATCHDOG_TARGETS" ] || return 0
    set_watchdog_target "$slot"
    [ -s "$WATCHDOG_TARGETS" ] && return 0
    rm -f "$WATCHDOG_TARGETS"
    if [ -n "${WD_PID:-}" ]; then
        kill "$WD_PID" >/dev/null 2>&1
        wait "$WD_PID" 2>/dev/null
        WD_PID=""
    fi
    return 0
}

# init_watchdog — the run's watchdog log, empty at its start (the lock is held,
# so no other run's lines can be in it).
init_watchdog() {
    WATCHDOG_LOG="$WORK-watchdog.txt"
    WATCHDOG_TARGETS="$WORK-watchdog-targets.txt"
    : > "$WATCHDOG_LOG"
    rm -f "$WATCHDOG_TARGETS"
}

# watchdog_report — what the watchdogs saw, right before the run's summary. Any
# killed line is a FAIL: a process was taken away from the check that was using
# it, because the machine was under enough pressure to need that.
watchdog_report() {
    stop_watchdog vdisplay
    stop_watchdog app
    local line
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        say "$line"
        bad "$line"
    done < "$WATCHDOG_LOG"
}

# build_load — the run's sampler (pd-load.swift): samples WindowServer and
# colorsync CPU and watches the online display list, and reports the LOAD line.
build_load() {
    if [ ! -x "$LOADBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$LOAD_SRC" -o "$LOADBIN" >/dev/null 2>&1 || { say "could not build $LOAD_SRC"; return 1; }
    fi
}

# start_load — from before the run's display exists: the helper's own display
# appearing is one change it sees (vdisplay/adds), and the one going away at the
# end of the run (load_report) is another.
start_load() {
    LOAD_FILE="$WORK-load.txt"
    rm -f "$LOAD_FILE"
    "$LOADBIN" --summary "$LOAD_FILE" &
    LOAD_PID=$!
}

stop_load() {
    [ -n "${LOAD_PID:-}" ] || return 0
    kill "$LOAD_PID" >/dev/null 2>&1
    wait "$LOAD_PID" 2>/dev/null
    LOAD_PID=""
}

# load_report — ends what the run holds and reports what it cost, before its
# QUIET verdict. The app goes first (its windows are on the run's display, and
# the sample to come is the display's, not a window migration), then the
# display, and the last three seconds are sampled: a quiet run's whole cost is
# that one display appearing and going away (vdisplay=2). Every run reports one
# LOAD line, whatever a check says: the numbers are the point of quiet mode
# being allowed at all.
load_report() {
    kill_e2e_app
    stop_vdisplay
    sleep 3
    stop_load
    say "$(cat "$LOAD_FILE" 2>/dev/null || echo "LOAD no samples")"
}

# build_vdisplay — the run's virtual display helper (pd-vdisplay.swift). A quiet
# run holds ONE display for the whole run: the app under test finds it by its
# ids and puts its windows there, instead of creating and destroying a display
# on every launch. Each create/destroy is a system-wide reconfiguration
# (WindowServer, colorsync and every running app re-lay out), and a check
# launches the app several times.
build_vdisplay() {
    if [ ! -x "$VDISPLAYBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$VDISPLAY_SRC" -o "$VDISPLAYBIN" >/dev/null 2>&1 || { say "could not build $VDISPLAY_SRC"; return 1; }
    fi
}

# vdisplay_size_for <check> — the display a check draws on. Only the deck
# check's wide steps draw a window bigger than the default screen (the person's
# 1960x1100 Deck; DECK-4/DECK-24) and AppKit shrinks a window to the screen, so
# only that check gets a display that big. Everything else — deckrail's gate A
# included — keeps the run's 1280x800, the size the checks' screen arithmetic is
# written against.
vdisplay_size_for() {
    case "$1" in
        deck|deckstart) echo "2240x1170" ;;
        *) echo "1280x800" ;;
    esac
}

# vdisplay_scale_for <check> — the backing scale its assertions are written
# against. The crispness check describes its windows in Retina pixels (ISS-39);
# every other check runs at 1x, as before.
vdisplay_scale_for() {
    case "$1" in
        crisp) echo 2 ;;
        bar-title) echo 2 ;;
        *) echo 1 ;;
    esac
}

# ensure_vdisplay <check> — the display this check draws on, created or swapped
# at the check boundary. A swap stops this run's app first: a window left on a
# display that goes away jumps to the person's screen.
ensure_vdisplay() {
    local want want_scale
    want="$(vdisplay_size_for "$1")"
    want_scale="$(vdisplay_scale_for "$1")"
    [ "$want" = "${VDISPLAY_SIZE:-}" ] && [ "$want_scale" = "${RUN_SCALE:-}" ] && return 0
    kill_e2e_app
    sleep 1
    stop_vdisplay
    start_vdisplay "$want" "$want_scale"
}

# start_vdisplay — starts the helper and reads the one line it prints
# ("id=… w=… h=… scale=…"): the id is the display the run's app should use, the
# size and scale are what the display-dependent expectations below are read
# from (never hardcoded again). Nothing is passed on to the app.
#
# A quiet run holds the display or it does not run: every check below is written
# against it, and falling back to a display per app launch is the many-
# reconfigurations path this display exists to avoid. The helper prints
# "FAIL vdisplay: …" (and exits non-zero) when it cannot create one or finds one
# of its identity already online; the run stops there, "all" included.
start_vdisplay() {
    local size="${1:-1280x800}" scale="${2:-1}"
    # A visible run is on the person's own screens: the app looks for no display
    # of its own there and makes none, so this run makes none either. Those
    # screens are Retina at 2x — the scale the numbers these checks have always
    # been written against.
    if [ "$VISIBLE" = "1" ]; then
        VDISPLAY_ID=""
        VDISPLAY_SIZE="$size"
        RUN_SCALE=2
        return 0
    fi
    VDISPLAY_FILE="$WORK-vdisplay.txt"
    rm -f "$VDISPLAY_FILE"
    "$VDISPLAYBIN" --profile "$PROFILE" --size "$size" --scale "$scale" > "$VDISPLAY_FILE" 2>&1 &
    VDISPLAY_PID=$!
    start_watchdog vdisplay "$VDISPLAY_PID"
    local tries=40
    while [ "$tries" -gt 0 ]; do
        grep -qE '^(id=|FAIL)' "$VDISPLAY_FILE" && break
        sleep 0.25
        tries=$((tries - 1))
    done
    VDISPLAY_ID="$(sed -n 's/^id=\([0-9]*\).*/\1/p' "$VDISPLAY_FILE" | head -1)"
    VDISPLAY_SIZE="$(sed -n 's/^id=[0-9]* w=\([0-9]*\) h=\([0-9]*\).*/\1x\2/p' "$VDISPLAY_FILE" | head -1)"
    RUN_SCALE="$(sed -n 's/^id=[0-9]* .*scale=\([0-9]*\).*/\1/p' "$VDISPLAY_FILE" | head -1)"
    if [ -z "$VDISPLAY_ID" ]; then
        say "FAIL vdisplay: no virtual display for the run ($(tr '\n' ' ' < "$VDISPLAY_FILE"))"
        say "the run stops here: its checks are written against that display"
        stop_vdisplay
        return 1
    fi
    say "run display: virtual display $VDISPLAY_ID, ${VDISPLAY_SIZE:-$size} at scale ${RUN_SCALE:-1} (held for the check)"
    return 0
}

# stop_vdisplay — the display goes away with the helper, once the app is gone.
stop_vdisplay() {
    stop_watchdog vdisplay
    [ -n "${VDISPLAY_PID:-}" ] || return 0
    kill "$VDISPLAY_PID" >/dev/null 2>&1
    wait "$VDISPLAY_PID" 2>/dev/null
    VDISPLAY_PID=""
    return 0
}

# quiet_report — the QUIET line; in a quiet run any non-zero count is one FAIL.
quiet_report() {
    stop_watch
    local line
    line="$(cat "$QUIET_FILE" 2>/dev/null)"
    [ -n "$line" ] || line="focus_changes=? pointer_moves=? visible_windows=? dock_icons=?"
    say "QUIET $line"
    if [ "$VISIBLE" = "1" ]; then
        say "(PD_E2E_VISIBLE=1: the run is visible on purpose; QUIET is not enforced)"
    elif [ "$line" != "focus_changes=0 pointer_moves=0 visible_windows=0 dock_icons=0" ]; then
        bad "QUIET the run disturbed the desktop ($line); details: $QUIET_DETAILS"
        head -20 "$QUIET_DETAILS" 2>/dev/null
    fi
}

wait_app() {
    wait "$APP_PID" 2>/dev/null
}

# stop_app — the checks are done once their events arrived; the app's own
# --quit-after is only a safety bound. The shared app (below) is not stopped:
# its windows close and its stream state is forgotten, ready for the next check.
stop_app() {
    if [ -n "${SHARED_PID:-}" ] && [ "$APP_PID" = "$SHARED_PID" ]; then
        control reset || say "shared app: reset answered '$CONTROL_REPLY'"
        return 0
    fi
    kill "$APP_PID" >/dev/null 2>&1
    wait "$APP_PID" 2>/dev/null
}

# --- The shared app -------------------------------------------------------
#
# The checks that test neither launch, pairing nor first run (the window,
# input, chrome, audio and drop checks) share one running app and one phone
# instead of each launching its own: launch_shared starts it (a fresh launch,
# from a clean slate and pairing from scratch like any other), begin_shared
# hands it from one check to the next. Between checks the app gets a `reset`
# through its --debug-control folder (DebugControl.swift): every stream window
# closes as the person closes one and the stream state is forgotten (stream ids
# from 1, no remembered frames or styles: `reset prefs`), and the phone's event
# log starts empty. Between two phases of one check (next_shared) a plain
# `reset` keeps the remembered frames and styles, as a relaunch did. A check opens its windows with open_shared, which takes a launch's
# per-window options (--open, --float-windows, --debug-input-script, ...).
# stop_app resets the shared app; stop_fakephone leaves the shared phone up.
# Any check that runs `clean` (every check that needs a fresh launch) ends them.

CONTROL_SEQ=0

# control <command...> — runs one command in the shared app and waits for its
# answer (CONTROL_REPLY); true when the answer is "ok".
control() {
    local dir="$WORK-control" name
    CONTROL_SEQ=$((CONTROL_SEQ + 1))
    name="c$CONTROL_SEQ"
    printf '%s\n' "$*" > "$dir/$name.tmp" && mv "$dir/$name.tmp" "$dir/$name.cmd"
    if ! wait_until 10 [ -s "$dir/$name.done" ]; then
        CONTROL_REPLY="no answer in 10 s"
        return 1
    fi
    CONTROL_REPLY="$(cat "$dir/$name.done")"
    rm -f "$dir/$name.done"
    [ "$CONTROL_REPLY" = "ok" ]
}

# launch_shared <launch args...> — a fresh launch (after clean and start_fake,
# like any check's) that the following shared checks keep using.
launch_shared() {
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --debug-control "$WORK-control" "$@"
    SHARED_PID="$APP_PID"
    SHARED_FAKE_PID="$FAKE_PID"
}

shared_alive() {
    [ -n "${SHARED_PID:-}" ] && kill -0 "$SHARED_PID" 2>/dev/null \
        && [ -n "${SHARED_FAKE_PID:-}" ] && kill -0 "$SHARED_FAKE_PID" 2>/dev/null
}

# begin_shared — the start of a shared check: the running shared app, reset and
# with an empty phone event log and work dir, or else a fresh one.
begin_shared() {
    if shared_alive && control reset prefs; then
        # Keep the phone's own files: its state, the TLS identity next to it
        # (a restart must serve the certificate the Mac pinned, not mint a
        # new one the pin refuses), and its logs. Everything else is the
        # previous check's.
        find "$WORK" -mindepth 1 -maxdepth 1 ! -name events.jsonl ! -name state.json \
            ! -name 'state.json.identity' ! -name 'fake*.log' ! -name fake.err ! -name app.log -exec rm -rf {} +
        : > "$WORK/events.jsonl"
        APP_PID="$SHARED_PID"
        FAKE_PID="$SHARED_FAKE_PID"
        return 0
    fi
    shared_alive && say "shared app: reset answered '$CONTROL_REPLY'; launching a new one"
    clean
    start_fake || return 1
    launch_shared --connect "127.0.0.1:$PORT"
    # The windows open once the session is ready (open_shared waits for it).
}

# next_shared — between two phases of one shared check: the phase's windows
# close and the phone's event log starts empty, as a relaunch against a fresh
# fakephone gave.
next_shared() {
    stop_app
    : > "$WORK/events.jsonl"
}

# open_shared <launch args...> — the check's windows in the shared app; the
# session may still be getting ready after a fresh launch.
open_shared() {
    local tries=60
    while ! control open "$@"; do
        tries=$((tries - 1))
        if [ "$CONTROL_REPLY" != "not online" ] || [ "$tries" -le 0 ]; then
            bad "shared app: open $* answered '$CONTROL_REPLY'"
            return 1
        fi
        sleep 0.5
    done
    APP_PID="$SHARED_PID"
}

# end_shared — the shared app and its phone stop (by their own PIDs only: an
# orphan of any check must still be found by C9).
end_shared() {
    [ -n "${SHARED_PID:-}" ] || return 0
    kill "$SHARED_PID" >/dev/null 2>&1
    wait "$SHARED_PID" 2>/dev/null
    [ -n "${SHARED_FAKE_PID:-}" ] && kill "$SHARED_FAKE_PID" >/dev/null 2>&1
    SHARED_PID=""
    SHARED_FAKE_PID=""
    wait_until 5 no_fakephone
}

acquire_lock() {
    local waited=0 holder
    until mkdir "$LOCK_DIR" 2>/dev/null; do
        holder="$(cat "$LOCK_DIR/pid" 2>/dev/null || true)"
        if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
            rm -rf "$LOCK_DIR"
            continue
        fi
        if [ "$waited" -ge 600 ]; then
            say "e2e lock still held by pid ${holder:-unknown} after 10 minutes"
            exit 3
        fi
        sleep 2
        waited=$((waited + 2))
    done
    echo $$ > "$LOCK_DIR/pid"
    HOLDS_LOCK=1
}

release_lock() {
    if [ "$(cat "$LOCK_DIR/pid" 2>/dev/null)" = "$$" ]; then
        release_inputs
        rm -rf "$LOCK_DIR"
    fi
    return 0
}

# A run from another checkout or an older copy of this script does not take
# the lock, and its clean-up kills every Contigua process it finds. Wait for
# any such run to finish before starting one of our own.
wait_for_other_runs() {
    local waited=0 others
    while :; do
        # A run is a bash whose script ($4) is check-e2e.sh. A wrapper that only
        # names it later on its command line (a lock script waiting its turn, or
        # holding the lock for this very run) is not one.
        others="$(ps -axo pid=,ppid=,command= | awk -v me="$$" \
            '$1 != me && $2 != me && $3 ~ /bash$/ && $4 ~ /check-e2e\.sh$/ {print $1}')"
        [ -z "$others" ] && return 0
        if [ "$waited" -ge 600 ]; then
            say "other check-e2e runs still active after 10 minutes: $others"
            exit 3
        fi
        sleep 5
        waited=$((waited + 5))
    done
}

# Each run gets its own port and work dir: other harnesses on this Mac use the
# fixed 47000 and /tmp/contigua-e2e, and their clean-up would break this run.
pick_run() {
    PORT="${PD_E2E_PORT:-$(python3 - <<'PY'
import socket
for port in range(47000, 47200):
    probe = socket.socket()
    try:
        probe.bind(("127.0.0.1", port))
    except OSError:
        continue
    finally:
        probe.close()
    print(port)
    break
PY
)}"
    WORK="/tmp/contigua-e2e-$PORT"
    # A check's screenshots outlive its phases: clean() empties WORK, and the
    # shots a check takes in an early phase are still the record of it.
    SHOTS="$WORK-shots"
    mkdir -p "$SHOTS"
}

# Only this run's fakephones (every one is started with this run's --events).
# WORK is unset if the run gave up waiting for the lock before choosing a port.
# The shared phone (above) stays up for the next shared check.
stop_fakephone() {
    [ -n "${SHARED_PID:-}" ] && return 0
    [ -n "${WORK:-}" ] && pkill -f -- "--events $WORK/events.jsonl" >/dev/null 2>&1
    # The phones check runs two fake phones with their own logs.
    [ -n "${WORK:-}" ] && pkill -f -- "--events $WORK/phones-" >/dev/null 2>&1
}

# The CGEvent helper is compiled once: `swift file.swift` re-interprets the
# source on every call, which is seconds per window lookup.
build_cgevent() {
    if [ ! -x "$CGBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$CGINPUT" -o "$CGBIN" >/dev/null 2>&1 || { say "could not build $CGINPUT"; return 1; }
    fi
}



# build_menubar_item — the status item's own frame and its real clicks (a left
# click toggles the panel, a right click opens its menu), found by process id.
build_menubar_item() {
    if [ ! -x "$MENUBARBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$MENUBAR_SRC" -o "$MENUBARBIN" >/dev/null 2>&1 \
            || { say "could not build $MENUBAR_SRC"; return 1; }
    fi
}

build_ax_dump() {
    if [ ! -x "$AXDUMPBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O "$AXDUMP_SRC" -o "$AXDUMPBIN" >/dev/null 2>&1 \
            || { say "could not build $AXDUMP_SRC"; return 1; }
    fi
}

# wait_for_menu <shown|gone> — the status item's own menu, by the window server
# (a menu is a window far above the panel's level). Real input opens it, so a
# visible check reads the menu a person sees, not a model of it.
wait_for_menu() {
    local want="$1"
    for _ in $(seq 1 40); do
        [ "$("$MENUBARBIN" menu "$APP_PID")" = "$want" ] && return 0
        sleep 0.1
    done
    return 1
}

# ax_tree — what a screen reader hears inside this run's windows, one element
# per line ("AXButton title=[…] desc=[…] help=[…] id=[panel.gear]"). SwiftUI
# keeps that in the accessibility server, not in the views a probe can walk.
ax_tree() { "$AXDUMPBIN" "$APP_PID" 2>&1; }

# windows() — the CGWindow list of Contigua's own windows without a title:
# Only this run's app: the installed app and other checkouts put Contigua
# windows on the same screen, and a check must never match theirs (a phone
# window of the person's own app is portrait and never turns).
windows() {
    if [ -n "${APP_PID:-}" ]; then "$CGBIN" list --pid "$APP_PID"; else "$CGBIN" list; fi
}

# popup_windows — menu and other popup windows on screen (layer >= 100), of any
# app: a check uses it to prove that the menu it opened is closed again. The
# Window Server's menu-bar window sits at a giant layer and is not a popup.
popup_windows() {
    "$CGBIN" all 2>/dev/null | awk '
        $0 !~ /owner=Window Server/ {
            for (i = 1; i <= NF; i++) {
                if ($i ~ /^layer=/) { split($i, part, "=")
                    if (part[2] >= 100 && part[2] < 10000) n++ } } }
        END { print n + 0 }'
}

# window_titles [pid>0] — the Dock/⌘-Tab-style AX title of each window, one per
# line. A pid pins this run's app: other checkouts run their own Contigua.
window_titles() { if [ -n "$1" ]; then "$CGBIN" titles --pid "$1"; else "$CGBIN" titles; fi; }

titles_have() { window_titles "$APP_PID" | grep -qF -- "$1"; }

titles_line() { window_titles "$APP_PID" | grep -qxF -- "$1"; }

windows_at_least() { [ "$(windows | wc -l | tr -d ' ')" -ge "$1" ]; }

# wait_until <seconds> <command...> — polls every 0.25 s until the command
# succeeds, for at most <seconds> of wall time. A deadline, not a try count: a
# probe that itself blocks (run_limited 15 ls on a stalled mount) would stretch
# a count of 4 tries per second into hours.
wait_until() {
    local end=$((SECONDS + $1))
    shift
    while :; do
        "$@" && return 0
        [ "$SECONDS" -lt "$end" ] || return 1
        sleep 0.25
    done
}

# events_have <text> — the fakephone event log contains the text.
events_have() { grep -qF -- "$1" "$WORK/events.jsonl" 2>/dev/null; }

# last_video_size — the newest video config's pixels, for a FAIL message: a
# window the screen clamps is what C6 usually catches.
last_video_size() {
    grep '"ev":"video"' "$WORK/events.jsonl" 2>/dev/null | grep '"config":true' | tail -1 \
        | grep -o '"w":[0-9]*,"h":[0-9]*' | tail -1
}

# video_config_have W H — a VIDEO_CONFIG of stream 1 at exactly W x H. The
# event carries `codec` between `config` and `w` (HEVC), so a raw contiguous
# text match cannot be used.
video_config_have() {
    grep -F '"ev":"video"' "$WORK/events.jsonl" 2>/dev/null \
        | grep -F '"stream":1' | grep -F '"config":true' \
        | grep -qF "\"w\":$1,\"h\":$2"
}

# await_app <seconds> <command...> — a positive step's end: the app has done what
# the step needs once the command succeeds, so it is stopped then instead of
# running out its --quit-after (which stays the step's upper bound).
await_app() {
    local seconds="$1"
    shift
    wait_until "$seconds" "$@"
    stop_app
}

# await_window <awk-condition> — prints the id of the first Contigua window
# matching the condition, once it exists.
await_window() {
    local condition="$1" tries=160 id
    while [ "$tries" -gt 0 ]; do
        id="$(windows | awk "$condition {print \$1; exit}")"
        if [ -n "$id" ]; then
            echo "$id"
            return 0
        fi
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

# screenshot <width> <file> — capture the app's window of that point width.
screenshot() {
    local width="$1" file="$2" id
    id="$(await_window "\$4 == $width")" || { say "no window of width $width"; return 1; }
    screencapture -x -l"$id" "$file"
}

# screenshot_portrait <file> — capture the phone (portrait) window.
screenshot_portrait() {
    local file="$1" id
    id="$(await_window '$5 > $4')" || { say "no portrait window"; return 1; }
    screencapture -x -l"$id" "$file"
}

# shot_window <window-id> <file> — the window's own pixels only, no shadow:
# the edge checks sample just inside the frame, so the capture must be exactly
# the window (screencapture -o drops the shadow -l would add).
shot_window() {
    local id="$1" file="$2"
    screencapture -x -o -l"$id" "$file"
}

# screenshot_widest <file> — capture the widest window (wide resize, clamped by
# the display so the requested point width may not exist).
screenshot_widest() {
    local file="$1" id
    id="$(windows | sort -k4 -n | tail -1 | awk '{print $1}')"
    [ -n "$id" ] || { say "no windows"; return 1; }
    screencapture -x -l"$id" "$file"
}

# brightness <png> — prints "YMIN YMAX" (YMAX-YMIN > 60 means "not black").
brightness() {
    ffmpeg -hide_banner -i "$1" -vf signalstats,metadata=print -f null - 2>&1 \
        | grep -oE 'YMIN=[0-9]+|YMAX=[0-9]+' | head -2 | tr '\n' ' '
}

# spread <brightness> — YMAX-YMIN from a brightness reading.
spread() {
    local lo hi
    lo="$(echo "$1" | grep -oE 'YMIN=[0-9]+' | cut -d= -f2)"
    hi="$(echo "$1" | grep -oE 'YMAX=[0-9]+' | cut -d= -f2)"
    echo $(( ${hi:-0} - ${lo:-0} ))
}

# lit_screenshot <window-id> <file> — captures until the window shows a picture.
# The first decoded frame can arrive a moment after the video config, so this
# polls for it rather than sampling once. Sets STATS to the last reading.
lit_screenshot() {
    local id="$1" file="$2" tries=40
    STATS="no capture"
    while [ "$tries" -gt 0 ]; do
        if screencapture -x -l"$id" "$file" 2>/dev/null; then
            STATS="$(brightness "$file")"
            [ "$(spread "$STATS")" -gt 60 ] && return 0
        fi
        sleep 0.25
        tries=$((tries - 1))
    done
    return 1
}

count_events() {
    local n
    n="$(grep -c "$1" "$WORK/events.jsonl" 2>/dev/null || true)"
    echo "${n:-0}"
}

# fake_counter writes|input — the fake phone's cumulative counter (the newest
# `counters` event). 0 before the phone has seen anything. A read-only flow's
# side effects are the difference between two reads (docs/NFR.md).
fake_counter() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
value = 0
for line in open(sys.argv[1], errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "counters":
        value = event.get(sys.argv[2], value)
print(value if isinstance(value, str) else int(value))
PY
}

# --- Shared helpers: read by several check modules ------------------------

# chrome_state — the chrome the app last wrote (--debug-chrome-state):
# "style=compact|framed|immersive lights=shown|hidden pill=shown|hidden
#  title_visible=yes|no lights_managed=us|appkit fullscreen=yes|no clicks=N"
# (N = clicks that reached the bar or the pill; in full screen the system's
# title bar shows the title and places the lights in every style, WIN-14).
chrome_state() { cat "$WORK/chrome.txt" 2>/dev/null; }
chrome_is() { case "$(chrome_state)" in "$1"*) return 0 ;; *) return 1 ;; esac; }

# chrome_has <text> — the chrome state file contains text.
chrome_has() { case "$(chrome_state)" in *"$1"*) return 0 ;; *) return 1 ;; esac; }
# no_fakephone — true once no fakephone process is left (its port is free).
no_fakephone() { ! pgrep -f -- "--events $WORK/events.jsonl" >/dev/null; }

# --- Share extension ------------------------------------------------------

SHARE_ID="app.contigua.mac.share-e2e"
SHARE_TITLE="Open on Phone (e2e)"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

# The share driver links the extension's own hand-off code (LinkShare.swift), so its
# name hashes both sources.
build_share_driver() {
    local hash
    hash="$(cat "$MACOS/scripts/share-driver.swift" "$MACOS/Sources/ContiguaWindowHost/LinkShare.swift" | shasum | cut -c1-12)"
    SHAREBIN="$TOOLS/share-driver-$hash"
    if [ ! -x "$SHAREBIN" ]; then
        mkdir -p "$TOOLS"
        swiftc -O -parse-as-library "$MACOS/scripts/share-driver.swift" "$MACOS/Sources/ContiguaWindowHost/LinkShare.swift" \
            -o "$SHAREBIN" >/dev/null 2>&1 || { say "could not build share-driver.swift"; return 1; }
    fi
}

share_listed() { pluginkit -m -i "$SHARE_ID" 2>/dev/null | grep -q "$SHARE_ID"; }

# unregister_share — the e2e bundle and its extension leave LaunchServices and
# PlugInKit, so nothing of the test copy stays in the person's share menu.
unregister_share() {
    [ -d "$E2E_BUNDLE/Contents/PlugIns/Share.appex" ] && pluginkit -r "$E2E_BUNDLE/Contents/PlugIns/Share.appex" >/dev/null 2>&1
    "$LSREGISTER" -u "$E2E_BUNDLE" >/dev/null 2>&1
    return 0
}

# unregister_files — the File Provider extension leaves PlugInKit too (it is
# only ever registered inside the e2e VM, but cleanup does not rely on that).
unregister_files() {
    local appex="$E2E_BUNDLE/Contents/PlugIns/Files.appex"
    [ -d "$appex" ] && pluginkit -r "$appex" >/dev/null 2>&1
    "$LSREGISTER" -u "$E2E_BUNDLE" >/dev/null 2>&1
    return 0
}

file_has() { grep -qF -- "$1" "$2" 2>/dev/null; }

# run_limited <seconds> <command...> — a provider that never answers must not
# hang the run (ls/cat on a stalled domain would).
run_limited() { local secs="$1"; shift; perl -e 'alarm shift; exec @ARGV' "$secs" "$@"; }

# Dock apps of this run live only in $WORK/dock-apps, never in ~/Applications.
dock_dir() { echo "$WORK/dock-apps"; }

dock_shim_pids() { [ -n "${WORK:-}" ] && pgrep -f -- "$(dock_dir)/.*/Contents/MacOS/ContiguaShim"; }

# Dock apps made from the profile folder are the automatic ones (a check that
# opens app windows without --dock-dir). Every run cleans its own.
profile_dock_dir() { echo "$HOME/Library/Application Support/Contigua-$PROFILE/Dock Apps"; }

# remove_dock_apps — this run's shims stop, leave LaunchServices and the disk.
remove_dock_apps() {
    [ -n "${WORK:-}" ] || return 0
    local pids app
    pids="$(dock_shim_pids)"
    [ -n "$pids" ] && kill $pids >/dev/null 2>&1
    pids="$(pgrep -f -- "$(profile_dock_dir)/.*/Contents/MacOS/ContiguaShim")"
    [ -n "$pids" ] && kill $pids >/dev/null 2>&1
    for app in "$(dock_dir)"/*.app "$(profile_dock_dir)"/*.app; do
        [ -d "$app" ] || continue
        # Bounded: a stalled LaunchServices made this step the VM run's hang.
        run_limited 15 "$LSREGISTER" -u "$app" >/dev/null 2>&1 || true
        rm -rf "$app"
    done
    return 0
}

# window_rx <t> <pkg-or-empty> — the fakephone received a JSON message of type t
# (for window.open: for that package).
window_rx() {
    python3 - "$WORK/events.jsonl" "$1" "${2:-}" <<'PY'
import json, sys
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if event.get("ev") == "rx" and msg.get("t") == sys.argv[2] and (not sys.argv[3] or msg.get("pkg") == sys.argv[3]):
        sys.exit(0)
sys.exit(1)
PY
}

# rx_size <type> — the last message of that type the phone received, as WxH
# pixels from its own w/h fields (a link or handoff open's stream size).
rx_size() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
size = "none"
for line in open(sys.argv[1], errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") != "rx":
        continue
    msg = event.get("msg") or {}
    if msg.get("t") == sys.argv[2]:
        size = "%sx%s" % (msg.get("w"), msg.get("h"))
print(size)
PY
}
# window_open_count <pkg> — how many window.open the fakephone received for the
# package (the raise rule: one, however many times the entry point is used).
window_open_count() {
    python3 - "$WORK/events.jsonl" "$1" <<'PY'
import json, sys
count = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") or {}
    if event.get("ev") == "rx" and msg.get("t") == "window.open" and msg.get("pkg") == sys.argv[2]:
        count += 1
print(count)
PY
}

# titlebar_height — AppKit's title bar in points, from the chrome state's geometry:
# the window's height less its content layout rect's.
titlebar_height() {
    local geom win_h layout_h
    geom="$(chrome_state | sed -n 's/.* \(geom=.*\)/\1/p')"
    win_h="$(sed -n 's/.*win:[0-9-]*,[0-9-]*,[0-9]*x\([0-9]*\).*/\1/p' <<< "$geom")"
    layout_h="$(sed -n 's/.*layout:[0-9-]*,[0-9-]*,[0-9]*x\([0-9]*\).*/\1/p' <<< "$geom")"
    [ -n "$win_h" ] && [ -n "$layout_h" ] && echo $((win_h - layout_h))
}

# now_ms — wall-clock milliseconds, the unit every person-facing limit uses.
now_ms() { python3 -c 'import time; print(int(time.time() * 1000))'; }

# path_now — decimal epoch seconds, for the grace's 4 s and 30 s bounds.
path_now() { python3 -c 'import time; print("%.3f" % time.time())'; }

# --- C9: no leftovers -----------------------------------------------------




check_orphans() {
    end_shared
    sleep 1
    local n
    n="$(e2e_app_pids | wc -l | tr -d ' ')"
    [ "$n" = "0" ] && ok "C9 no orphan Contigua processes" || bad "C9 $n orphan Contigua processes"
    n="$(pgrep -f -- "--events $WORK/events.jsonl" | wc -l | tr -d ' ')"
    [ "$n" = "0" ] && ok "C9 no orphan fakephone processes" || bad "C9 $n orphan fakephone processes"
}

# hotkey_report — ControlCenter logs one "hotkeys perform:" line per press and
# per repeat of a held media key. A quiet run presses none at all; a visible run
# may press keys for real, but six of them in a row within two seconds is a key
# that is down, not being pressed — the shape of the incident where a stuck
# brightness-down key ran ControlCenter's hotkey 12 times a second for four
# hours (qol-1027b item 1).
hotkey_report() {
    local times total streak
    times="$(/usr/bin/log show --start "$RUN_START" --style compact \
        --predicate 'process == "ControlCenter" AND eventMessage CONTAINS "hotkeys perform:"' 2>/dev/null \
        | awk '$1 ~ /^[0-9][0-9][0-9][0-9]-/ { print $1 " " $2 }')"
    total="$(printf '%s' "$times" | grep -c . || true)"
    if [ "$VISIBLE" != "1" ]; then
        [ "$total" = 0 ] \
            && ok "C17 no ControlCenter hotkey in a quiet run" \
            || bad "C17 $total ControlCenter hotkey lines in a quiet run: $(printf '%s' "$times" | head -3 | tr '\n' ' ')"
        return 0
    fi
    # A held key repeats: consecutive lines are at most 2 s apart and pile up.
    streak="$(printf '%s\n' "$times" | python3 -c '
import datetime
import sys

run = 0
longest = 0
last = None
for line in sys.stdin:
    fields = line.split()
    if len(fields) < 2:
        continue
    stamp = datetime.datetime.strptime(fields[0] + " " + fields[1].split(".")[0],
                                       "%Y-%m-%d %H:%M:%S")
    if last is not None and (stamp - last).total_seconds() <= 2:
        run += 1
    else:
        run = 1
    last = stamp
    longest = max(longest, run)
print(longest)
')"
    [ "$streak" -le 5 ] \
        && ok "C17 no key repeats: longest ControlCenter hotkey run $streak in 2 s ($total presses)" \
        || bad "C17 $streak ControlCenter hotkey lines in a row within 2 s (a held key)"
}

# newer_than <file> <path...> — some file under the paths changed after <file>
# (true when <file> does not exist).
newer_than() {
    local stamp="$1"
    shift
    [ -e "$stamp" ] || return 0
    [ -n "$(find "$@" -newer "$stamp" -print -quit 2>/dev/null)" ]
}

APP_SOURCES=("$MACOS/Sources" "$MACOS/Shim" "$MACOS/Extensions" "$MACOS/Package.swift"
             "$MACOS/Package.resolved" "$MACOS/scripts/bundle.sh")

# build_e2e_app — bundles the current tree to build/e2e/Contigua.app, once per
# run and only when a source changed since the bundle was made (bundle.sh's
# `swift build` costs half a minute of CPU even when it has nothing to do).
# PD_E2E_REBUILD=1 bundles anyway. PD_E2E_PREBUILT names a bundle built
# elsewhere (vm-e2e.sh builds it on the host and copies it into the guest);
# then nothing is rebuilt here.
build_e2e_app() {
    [ -z "${PD_E2E_PREBUILT:-}" ] || return 0
    if [ "${PD_E2E_REBUILD:-0}" != "1" ] && ! newer_than "$APP" "${APP_SOURCES[@]}"; then
        say "bundle: $E2E_BUNDLE is newer than its sources; not rebuilt (PD_E2E_REBUILD=1 does)"
        return 0
    fi
    if ! "$MACOS/scripts/bundle.sh" "$E2E_BUNDLE" --variant e2e > "$WORK/bundle.log" 2>&1; then
        say "could not bundle $E2E_BUNDLE:"; tail -20 "$WORK/bundle.log"; return 1
    fi
}
