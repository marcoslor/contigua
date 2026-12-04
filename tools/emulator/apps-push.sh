#!/usr/bin/env bash
# apps-push — one boot proves DECK-35 on the real shell server (emulator): while
# the e2e Mac app stays connected, an `adb install` of a probe app and its
# `adb uninstall` each reach the Mac's app list with no reconnect and no request,
# through the phone's own `apps` push.
#
#   bash tools/emulator/apps-push.sh --check    # rehearse: no device, no boot
#   timeout 1800 bash tools/emulator/apps-push.sh
#
# CONTIGUA_SERIAL / CONTIGUA_PORT / CONTIGUA_AVD pick the rig (lib.sh); the
# serial must be an emulator-<port> one, and only that emulator is touched.
#
# Build the APK and the e2e Mac app first, in their own heavy steps:
#   heavy.sh bash ~/dev/pocketdeck/.agent/k1-host.sh <wt>/android :app:assembleDebug
#   heavy.sh macos/scripts/bundle.sh macos/build/e2e/Contigua.app --variant e2e
#
# On the one boot: start.sh --no-build, pair the e2e Mac app through the real
# prompt, connect it once, then install the probe (a manifest-only APK built
# here: one launcher activity, no code) and uninstall it. The Mac's own app
# cache (written on every `apps` it receives) must gain and then lose the probe;
# the phone must log one `apps push: sent` for each; the Mac must stay on its
# one welcome. The probe is the only package added or removed, and it is gone
# at the end. Output is counts, states and the probe's own package only.
# Kills its own emulator with `adb -s $CONTIGUA_SERIAL emu kill`.
set -uo pipefail

MODE=run
for arg in "$@"; do
    case "$arg" in
        --check) MODE=check ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) echo "apps-push.sh: unknown flag $arg" >&2; exit 2 ;;
    esac
done

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
. "$HERE/lib.sh"

WORK="${PD_APPSPUSH_WORK:-/tmp/pd-apps-push-emu}"
BUNDLE="$ROOT/macos/build/e2e/Contigua.app"
APP="$BUNDLE/Contents/MacOS/Contigua"
POC="$ROOT/tools/emulator/poc.py"
PROFILE="${PD_APPSPUSH_PROFILE:-apps-push}"
SUPPORT="$HOME/Library/Application Support/Contigua-$PROFILE"
CACHES="$HOME/Library/Caches/Contigua-$PROFILE"
BUILD_TOOLS="$ANDROID_HOME/build-tools/36.0.0"
ANDROID_JAR="$ANDROID_HOME/platforms/android-36/android.jar"
KEYSTORE="${PD_APPSPUSH_KEYSTORE:-$HOME/.android/debug.keystore}"
PROBE_PKG="app.contigua.pushprobe"
PROBE_APK="$WORK/probe.apk"
APP_PID=""
TAP_PID=""
FAIL=0

ok() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; FAIL=$((FAIL + 1)); }
say() { printf '[apps-push] %s\n' "$*"; }

wait_for() { # wait_for <seconds> <command...>
    local deadline=$(( $(date +%s) + $1 ))
    shift
    while [ "$(date +%s)" -lt "$deadline" ]; do
        if "$@"; then return 0; fi
        sleep 0.25
    done
    return 1
}

if [ "$MODE" = check ]; then
    CHECK_FAIL=0
    cfail() { echo "APPSPUSH CHECK FAIL: $*"; CHECK_FAIL=1; }
    case "$SERIAL" in emulator-[0-9]*) ;; *) cfail "serial '$SERIAL' is not an emulator-<port> serial" ;; esac
    bash -n "$0" || cfail "bash -n $0"
    [ -x "$APP" ] || cfail "no e2e Mac app at $APP"
    if [ -x "$APP" ]; then
        stale="$(find "$ROOT/macos/Sources" -type f -newer "$APP" -print -quit 2>/dev/null)"
        [ -z "$stale" ] || cfail "the Mac app is older than $stale"
    fi
    APK="$ROOT/android/app/build/outputs/apk/debug/app-debug.apk"
    [ -f "$APK" ] || cfail "no debug APK at $APK (build it first)"
    for tool in aapt2 zipalign apksigner; do
        [ -x "$BUILD_TOOLS/$tool" ] || cfail "no $tool in $BUILD_TOOLS"
    done
    [ -f "$ANDROID_JAR" ] || cfail "no $ANDROID_JAR"
    [ -f "$KEYSTORE" ] || cfail "no signing keystore at $KEYSTORE"
    [ "$CHECK_FAIL" -eq 0 ] && { echo "APPSPUSH CHECK PASS: one boot, $SERIAL, profile $PROFILE"; exit 0; }
    exit 1
fi

rm -rf "$WORK"
mkdir -p "$WORK"
exec > >(tee "$WORK/apps-push.out") 2>&1

# --- the probe: a manifest-only APK, built before the boot -------------------
build_probe() {
    mkdir -p "$WORK/probe"
    cat > "$WORK/probe/AndroidManifest.xml" <<'XML'
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="app.contigua.pushprobe" android:versionCode="1" android:versionName="1">
    <uses-sdk android:minSdkVersion="26" android:targetSdkVersion="36" />
    <application android:label="Push Probe" android:hasCode="false">
        <activity android:name=".Main" android:exported="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
XML
    "$BUILD_TOOLS/aapt2" link -o "$WORK/probe/unsigned.apk" \
        --manifest "$WORK/probe/AndroidManifest.xml" -I "$ANDROID_JAR" || return 1
    "$BUILD_TOOLS/zipalign" -f 4 "$WORK/probe/unsigned.apk" "$WORK/probe/aligned.apk" || return 1
    "$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-pass pass:android \
        --key-pass pass:android --ks-key-alias androiddebugkey \
        --out "$PROBE_APK" "$WORK/probe/aligned.apk" || return 1
}
build_probe > "$WORK/probe.log" 2>&1 && ok "built the probe APK" || { bad "probe build failed"; tail -20 "$WORK/probe.log"; exit 1; }

stop_app() {
    if [ -n "$APP_PID" ]; then
        kill "$APP_PID" 2>/dev/null || true
        for _ in $(seq 1 20); do kill -0 "$APP_PID" 2>/dev/null || break; sleep 0.1; done
        kill -9 "$APP_PID" 2>/dev/null || true
        wait "$APP_PID" 2>/dev/null || true
        APP_PID=""
    fi
}

cleanup() {
    local trap_rc=$?
    stop_app
    [ -n "$TAP_PID" ] && kill "$TAP_PID" 2>/dev/null || true
    # Leave the AVD as it was found: the probe is ours and goes with the run.
    probe_installed && emu uninstall "$PROBE_PKG" >/dev/null 2>&1 || true
    "$ADB" -s "$SERIAL" forward --remove "tcp:$PORT" >/dev/null 2>&1 || true
    # The only allowed kill: this emulator's own console.
    "$ADB" -s "$SERIAL" emu kill >/dev/null 2>&1 || true
    exit "$trap_rc"
}
trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

probe_installed() {
    emu shell pm list packages "$PROBE_PKG" 2>/dev/null | tr -d '\r' | grep -qx "package:$PROBE_PKG"
}

bring_app_forward() {
    emu shell am start -n app.contigua/.app.MainActivity >/dev/null 2>&1 || true
    local start
    start="$(date +%s)"
    while [ $(( $(date +%s) - start )) -lt 60 ]; do
        if emu shell dumpsys activity activities 2>/dev/null |
            grep -Eq 'ResumedActivity:.*contigua/[^ ]*app\.MainActivity'; then
            sleep 2
            return 0
        fi
        sleep 1
    done
    return 1
}

pin_stored() {
    local pins="$SUPPORT/pins.json"
    [ -s "$pins" ] && grep -Eq '"phoneFingerprintHex" *: *"[0-9a-fA-F]{64}"' "$pins"
}

pair_mac_once() { # pair_mac_once <attempt>
    local attempt="$1"
    bring_app_forward || return 1
    "$PYTHON" "$POC" --addr "127.0.0.1:$PORT" --serial "$SERIAL" --adb "$ADB" \
        wait-prompt --timeout 90 --stale none --evidence "$WORK/pair-$attempt" \
        > "$WORK/mac-prompt-$attempt.log" 2>&1 &
    TAP_PID=$!
    "$APP" --profile "$PROFILE" --background --connect "127.0.0.1:$PORT" \
        --open-phone --quit-after 100 > "$WORK/app-pair-$attempt.log" 2>&1 &
    APP_PID=$!
    wait_for 100 pin_stored || true
    local paired=0
    pin_stored && paired=1
    sleep 1
    stop_app
    wait "$TAP_PID" 2>/dev/null || true
    TAP_PID=""
    [ "$paired" = 1 ]
}

welcomes() { # the Mac app's welcomes since it started (one per session)
    /usr/bin/log show --last 10m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null |
        grep -c "hello --welcome--> welcomed"
}

app_connected() { [ "$(welcomes)" -ge 1 ]; }

# The Mac's own list: AppsCache writes it on every `apps` the Mac receives.
mac_list() { cat "$CACHES"/apps-*.json 2>/dev/null; }
mac_has_probe() { mac_list | grep -q "\"$PROBE_PKG\""; }
mac_lacks_probe() { [ -n "$(mac_list)" ] && ! mac_has_probe; }
mac_count() { mac_list | "$PYTHON" -c 'import json,sys; print(len(json.load(sys.stdin)))' 2>/dev/null || echo 0; }

# The phone's lines: counts only (the server logs no package on these).
phone_log() { emu logcat -d -s ContiguaSvc:I 2>/dev/null | tr -d '\r'; }
pushes() { phone_log | grep -c "apps push: sent"; }

# --- boot -------------------------------------------------------------------
CONTIGUA_PORT="$PORT" bash "$HERE/start.sh" --no-build > "$WORK/start.log" 2>&1
if [ $? -ne 0 ]; then tail -30 "$WORK/start.log"; bad "start.sh --no-build failed"; exit 1; fi
ok "booted the real server"

# A probe left by an earlier, killed run would make the first step a no-op.
if probe_installed; then emu uninstall "$PROBE_PKG" >/dev/null 2>&1; fi
probe_installed && { bad "a stale probe could not be removed"; exit 1; }

rm -rf "$SUPPORT" "$CACHES"
# A fresh run starts from no remembered phone (#218).
defaults delete "app.contigua.mac.$PROFILE" >/dev/null 2>&1 || true
mkdir -p "$SUPPORT"
PAIRED=0
for attempt in 1 2; do
    if pair_mac_once "$attempt"; then PAIRED=1; break; fi
    say "pair attempt $attempt failed"
    stop_app
    sleep 3
done
[ "$PAIRED" = 1 ] && ok "the Mac app paired" || { bad "the Mac app did not pair"; exit 1; }

rm -rf "$CACHES"
"$APP" --profile "$PROFILE" --background \
    --connect "127.0.0.1:$PORT" --quit-after 600 > "$WORK/app.log" 2>&1 &
APP_PID=$!
wait_for 60 app_connected && ok "the Mac app is connected" || { bad "no welcome"; exit 1; }
wait_for 30 mac_lacks_probe && ok "the Mac's list arrived without the probe: apps=$(mac_count)" \
    || { bad "the Mac's first list never arrived"; exit 1; }
sleep 3 # past the phone's 2 s burst cap: nothing from the connect is still pending
P0=$(pushes)

# --- install ----------------------------------------------------------------
BEFORE=$(mac_count)
emu_long install "$PROBE_APK" > "$WORK/install.log" 2>&1 && probe_installed \
    && ok "installed the probe with adb" || { bad "adb install failed"; cat "$WORK/install.log"; exit 1; }
T0=$(date +%s)
if wait_for 15 mac_has_probe; then
    ok "[DECK-35] install: the Mac's list gained the probe in $(( $(date +%s) - T0 ))s: apps $BEFORE -> $(mac_count)"
else
    bad "[DECK-35] install: the Mac's list never gained the probe (apps=$(mac_count))"
fi
P1=$(pushes)
[ "$P1" -gt "$P0" ] && ok "[DECK-35] the phone pushed: $(phone_log | grep 'apps push:' | tail -1 | sed 's/.*apps push:/apps push:/')" \
    || bad "[DECK-35] no 'apps push: sent' line on the phone"

# --- uninstall ----------------------------------------------------------------
sleep 3
BEFORE=$(mac_count)
emu uninstall "$PROBE_PKG" > "$WORK/uninstall.log" 2>&1 && ! probe_installed \
    && ok "uninstalled the probe with adb" || { bad "adb uninstall failed"; cat "$WORK/uninstall.log"; }
T0=$(date +%s)
if wait_for 15 mac_lacks_probe; then
    ok "[DECK-35] uninstall: the Mac's list lost the probe in $(( $(date +%s) - T0 ))s: apps $BEFORE -> $(mac_count)"
else
    bad "[DECK-35] uninstall: the Mac's list still has the probe"
fi
P2=$(pushes)
[ "$P2" -gt "$P1" ] && ok "[DECK-35] the phone pushed again: $(phone_log | grep 'apps push:' | tail -1 | sed 's/.*apps push:/apps push:/')" \
    || bad "[DECK-35] no second 'apps push: sent' line on the phone"

# --- one session throughout ----------------------------------------------------
W=$(welcomes)
[ "$W" = 1 ] && ok "[DECK-35] the Mac stayed on one session (welcomes=1)" || bad "[DECK-35] the Mac reconnected (welcomes=$W)"
phone_log | grep -E "apps push: (watching|refused|sent|unchanged|stopped)" | sed 's/.*apps push:/apps push:/' > "$WORK/phone-push.log"
say "phone push lines: $(wc -l < "$WORK/phone-push.log" | tr -d ' ')"

stop_app
[ "$FAIL" -eq 0 ] && { echo "APPS-PUSH PASS"; exit 0; }
echo "APPS-PUSH FAIL ($FAIL)"
exit 1
