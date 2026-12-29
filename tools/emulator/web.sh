#!/usr/bin/env bash
# web: a real browser and the phone's real app on one emulator boot (docs/specs/web.md): the QR's link, the six digits, an
# app's picture, a locked phone, forgetting. The checks are web/e2e/emulator.ts.
#
#   bash tools/emulator/web.sh --check    # rehearse: no device, no boot
#   timeout 1800 bash tools/emulator/web.sh
#
# Build first, the APK with this rig's server in it, each in its own heavy step:
#   android: ./gradlew :app:assembleDebug -Pcontigua.meet=http://10.0.2.2:47890 -Pcontigua.abis=arm64-v8a
#   web:     npm ci && npm run build
#
# The emulator is behind NAT, with this Mac's loopback at 10.0.2.2. The browser runs here, and the test relays its packets
# from there, so that the phone finds it on its own network.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/lib.sh"
export CONTIGUA_MEET_PORT=47890
WORK="$ROOT/.work/web-emu"
APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"

if [ "${1:-}" = --check ]; then
    bash "$HERE/preflight.sh" || exit 1
    bad=0
    miss() { echo "WEB CHECK FAIL: $*"; bad=1; }
    case "$SERIAL" in emulator-[0-9]*) ;; *) miss "serial '$SERIAL' is not an emulator serial" ;; esac
    # -c reads to the end: -q would close the pipe on unzip, which pipefail then calls a failure.
    unzip -l "$APK" | grep -c lib/arm64-v8a/libcontigua_rtc.so >/dev/null || miss "the APK has no WebRTC library"
    unzip -p "$APK" 'classes*.dex' | LC_ALL=C grep -ac "http://10.0.2.2:$CONTIGUA_MEET_PORT" >/dev/null || miss "the APK is built for another server"
    [ -f "$ROOT/web/dist/home/index.html" ] || miss "no page in web/dist"
    (cd "$ROOT/web" && node --check e2e/emulator.ts) || miss "emulator.ts"
    command -v go >/dev/null || miss "no go"
    [ "$bad" = 0 ] && echo "WEB CHECK PASS"
    exit "$bad"
fi

rm -rf "$WORK"
mkdir -p "$WORK"
cleanup() {
    local rc=$?
    emu logcat -d -s ContiguaApp ContiguaSvc > "$WORK/logcat.txt" 2>/dev/null || true
    emu logcat -d -b crash > "$WORK/crash.txt" 2>/dev/null || true
    # The only allowed kill: this emulator's own console.
    "$ADB" -s "$SERIAL" emu kill >/dev/null 2>&1 || true
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

if ! bash "$HERE/start.sh" --no-build > "$WORK/start.log" 2>&1; then
    tail -30 "$WORK/start.log"
    echo "FAIL web: start.sh"
    exit 1
fi
bash "$HERE/unlock.sh" >/dev/null 2>&1 || true
# The image starts on a mobile network alone, which is nobody's local network (WEB-7).
emu shell "svc wifi enable; sleep 5; cmd wifi connect-network AndroidWifi open" >/dev/null 2>&1
for _ in $(seq 1 30); do
    emu shell cmd wifi status 2>/dev/null | grep -c 'connected to "AndroidWifi"' >/dev/null && break
    sleep 1
done
export ADB SERIAL WORK HERE PYTHON
cd "$ROOT/web" && node --test --test-force-exit e2e/emulator.ts 2>&1 | tee "$WORK/web.out"
exit "${PIPESTATUS[0]}"
