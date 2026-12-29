#!/usr/bin/env bash
# twomacs — one boot proves several Macs on the real shell server (#558): the
# rows are in twomacs.py's header.
#
#   bash tools/emulator/twomacs.sh --check    # rehearse: no device, no boot
#   timeout 1800 bash tools/emulator/twomacs.sh
#
# Build the debug APK first, in its own heavy step. Boots with start.sh
# --no-build, runs the check and kills its own emulator. Output lands in
# $CONTIGUA_TWOMACS_OUT (default .work/twomacs).
set -uo pipefail

MODE=run
case "${1:-}" in
  --check) MODE=check ;;
  "") ;;
  *) echo "twomacs.sh: unknown flag $1" >&2; exit 2 ;;
esac

. "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT" || exit 1
OUT="${CONTIGUA_TWOMACS_OUT:-$REPO_ROOT/.work/twomacs}/$(date +%s)"
CLIENT="$REPO_ROOT/tools/emulator/twomacs.py"
APK="$REPO_ROOT/android/app/build/outputs/apk/debug/app-debug.apk"

if [ "$MODE" = check ]; then
  rc=0
  bash -n "$0" || rc=1
  "$PYTHON" "$CLIENT" --help >/dev/null || { echo "CHECK FAIL: twomacs.py does not start"; rc=1; }
  [ -f "$APK" ] || { echo "CHECK FAIL: no debug APK (cd android && ./gradlew :app:assembleDebug)"; rc=1; }
  [ -x "$EMULATOR" ] || { echo "CHECK FAIL: no emulator"; rc=1; }
  device_present && { echo "CHECK FAIL: $SERIAL is already up"; rc=1; }
  [ "$rc" -eq 0 ] && echo "TWOMACS CHECK PASS: one boot, $SERIAL"
  exit "$rc"
fi

mkdir -p "$OUT"
# The only kill: this emulator's own console.
trap '"$ADB" -s "$SERIAL" emu kill >/dev/null 2>&1' EXIT
bash "$REPO_ROOT/tools/emulator/start.sh" --no-build || die "the rig did not start"
bash "$REPO_ROOT/tools/emulator/unlock.sh" >/dev/null 2>&1 || true
emu logcat -c >/dev/null 2>&1 || true
"$PYTHON" "$CLIENT" --port "$PORT" --adb "$ADB" --serial "$SERIAL" --out "$OUT" 2>&1 | tee "$OUT/twomacs.log"
rc=${PIPESTATUS[0]}
emu logcat -d -s ContiguaSvc:I > "$OUT/logcat-server.txt" 2>/dev/null || true
# Why an app's window ended: the system's own words on tasks and processes.
emu logcat -d -b main,system,crash,events -s ActivityManager ActivityTaskManager lowmemorykiller AndroidRuntime \
  wm_task_removed wm_finish_activity am_kill am_proc_died am_crash lmkd > "$OUT/logcat-system.txt" 2>/dev/null || true
step "exit $rc; output in $OUT"
exit "$rc"
