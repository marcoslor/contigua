#!/usr/bin/env bash
# End-to-end checks C3-C13 for the macOS client against tools/fakephone.
#
#   ./scripts/check-e2e.sh [pair|setup|gates|forgot|pairflow|tls|render|resize|crisp|input|hover|mouseback|input-global|pause|direct|nav|mirror|spotlight|intents|mcp|mcp-hidden|focus|controls|pinch|chrome|menus|density|trackpad|clip|sharein|links|share|apk|drop|paste|dock|shortcuts|nickname|notify|notify-actions|notify-media|low-battery|media|audio|handoff|deck|zoom|nfr|bar-title|phones|chain|all [--shard N/M]]
#
# Every check starts from a clean slate (the shared-app checks share one, see
# "The shared app" below): no Contigua or fakephone processes
# left by an earlier run, a fresh fakephone state file and no pairing key in
# the Keychain (a key created by a *different* build would make macOS prompt
# for Keychain access, which is why C4 asks for the key to be deleted first).
#
# Runs are serialized by a lock: they share the port, the work dir and the
# Contigua/fakephone processes, so an overlapping run would kill the other.
#
# Input (C7, C11) is scripted in-process (--debug-input-script): the NSEvents
# are delivered to the stream's view, so no focus change, window stacking or
# window position can swallow them. Gestures (C13) use the same driver, which
# hands the run loop back between steps so the coalesced moves flush. `input-global`
# posts real CGEvents at the window instead; it needs a visible, unobstructed
# window and focus.
#
# A stream window is the stream plus an invisible 52 pt header band above it (as
# wide as the stream, 52 pt taller); `--resize-stream` sizes the stream, so the
# size checks (C6) ask for exactly it and windows are found by the stream's width. The trackpad checks (C15) feed the driver's
# phased scroll events and a model of the raw trackpad fingers (AppKit cannot
# synthesize NSTouch); the phone-side timestamps in the event log give the cadence.
#
# The app runs under its own profile (`--profile e2e`) from its own bundle,
# build/e2e/Contigua.app, rebuilt from the current tree when it changed
# (PD_E2E_PREBUILT names a bundle built elsewhere, e.g. the host side of a VM
# run, and skips the rebuild). The
# default profile (the user's pairings, cached phones and defaults) and the
# user's build/Contigua.app are never read, rebuilt or killed here.
#
# The run's virtual display (pd-vdisplay, PD_E2E_PROFILE's serial): one display
# is created before the first launch and held for the whole run, so the app in
# background mode reuses it instead of creating and destroying its own on every
# launch. Display create/destroy is a system-wide reconfiguration; the checks
# launch the app several times, `all` about 45.
#
# Layout: this file is only the entrypoint. e2e/lib.sh holds the harness
# (launch, lifecycle, the shared app, waits, captures and the helpers several
# surfaces read), e2e-checks.sh the check names (ALL_CHECKS, the one list),
# and e2e/<surface>.sh the checks: `grep -n 'check_<name>()' scripts/e2e/*.sh`
# finds one. Every module is sourced whichever check runs, since a check may
# use a helper another surface's module defines.
set -uo pipefail

MACOS="$(cd "$(dirname "$0")/.." && pwd)"
ROOT="$(cd "$MACOS/.." && pwd)"
# shellcheck source=e2e/lib.sh
. "$MACOS/scripts/e2e/lib.sh"
# The fake phone's interpreter (FAKE_PY, set in e2e/lib.sh) must serve TLS 1.3.
"$FAKE_PY" -c 'import sys, ssl; sys.exit(0 if sys.version_info[:2] >= (3,11) and not ssl.OPENSSL_VERSION.startswith("LibreSSL") else 3)' 2>/dev/null || {
    echo "$FAKE_PY cannot serve TLS 1.3; set PD_FAKE_TLS_PYTHON to a python3.11+ built on OpenSSL 3" >&2
    exit 3
}

# macOS removes app windows from the on-screen window list (and breaks
# `screencapture -l`) while the display is asleep, and a Mac that sleeps mid-run
# can leave the run's virtual display online (pd-vdisplay then refuses to run),
# so keep it awake for the whole run. -w $$: until this script exits.
caffeinate -d -i -w $$ &
CAFFEINATE_PID=$!
disown "$CAFFEINATE_PID"
trap 'finish' EXIT
caffeinate -u -t 1

# shellcheck source=e2e-checks.sh
. "$MACOS/scripts/e2e-checks.sh"
for e2e_module in "$MACOS"/scripts/e2e/*.sh; do
    # shellcheck disable=SC1090
    [ "$e2e_module" = "$MACOS/scripts/e2e/lib.sh" ] || . "$e2e_module"
done
unset e2e_module

usage() {
    say "usage: check-e2e.sh [$(check_list)|all [--shard N/M]]"
    exit 2
}

which_check="${1:-all}"
if [ "$which_check" = "all" ]; then
    CHECKS=("${ALL_CHECKS[@]}")
elif valid_check "$which_check"; then
    CHECKS=("$which_check")
else
    usage
fi
# `all --shard N/M`: the Nth of M consecutive slices of `all` (with C9 at the
# end of each), so a full run can be spread over several idle periods.
if [ "${2:-}" = "--shard" ]; then
    [ "$which_check" = "all" ] || usage
    case "${3:-}" in
        [1-9]/[1-9]|[1-9]/[1-9][0-9]|[1-9][0-9]/[1-9][0-9]) ;;
        *) usage ;;
    esac
    shard="${3%/*}" shards="${3#*/}"
    [ "$shard" -le "$shards" ] || usage
    from=$(( (shard - 1) * ${#ALL_CHECKS[@]} / shards ))
    to=$(( shard * ${#ALL_CHECKS[@]} / shards ))
    CHECKS=("${ALL_CHECKS[@]:$from:$((to - from))}")
elif [ $# -gt 1 ]; then
    usage
fi
acquire_lock
wait_for_other_runs
# Before the build: a killed earlier run's app copy and Share extension leave
# the person's menus with the first quiet run of this one (docs/design/e2e-rig.md).
sweep_test_registrations
pick_run
mkdir -p "$WORK"
# The run's screenshots: one directory for the whole run, so a check's shots
# outlive the phases (and the checks) that follow it.
rm -rf "$SHOTS"
mkdir -p "$SHOTS"
# The window the hotkey check (C17) reads back: from here to the end of the run.
RUN_START="$(date "+%Y-%m-%d %H:%M:%S")"
say "run: port $PORT, work $WORK, profile $PROFILE, app $E2E_BUNDLE"
[ "$which_check" = "all" ] && say "checks: ${CHECKS[*]}"
build_e2e_app || exit 1
build_cgevent || exit 1
build_menubar_item || exit 1
build_ax_dump || exit 1
build_share_driver || exit 1
build_watch || exit 1
build_vdisplay || exit 1
build_load || exit 1
init_watchdog
start_load
start_vdisplay "$(vdisplay_size_for "${CHECKS[0]}")" "$(vdisplay_scale_for "${CHECKS[0]}")" || exit 1
start_watch
for check in "${CHECKS[@]}"; do
    # PD_E2E_MARKS (scripts/e2e-cost.py --by-check): when each check started.
    [ -n "${PD_E2E_MARKS:-}" ] && echo "$(date +%s) $check" >> "$PD_E2E_MARKS"
    ensure_vdisplay "$check" || exit 1
    "check_${check//-/_}"
done
[ "$which_check" = "all" ] && check_orphans

hotkey_report
quiet_report
watchdog_report
load_report
say ""
say "passed=$PASS failed=$FAIL"
[ "$FAIL" = "0" ]
