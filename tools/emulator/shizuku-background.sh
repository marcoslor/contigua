#!/usr/bin/env bash
# Issue #288: with Contigua in the background and "Keep running" on, Shizuku
# stopping and starting again must bring the shell service back with no tap and
# no app open (docs/specs/phone-app.md PHONE-20, PHONE-23, PHONE-32).
#
#   bash tools/emulator/shizuku-background.sh [--long S] [--check]
#
# Runs against an already booted rig (tools/emulator/start.sh) and boots
# nothing: the caller owns the emulator's whole life inside ONE call. The app
# is sent to the background (the Home key; the lock is never touched) and
# never opened again. Three rounds, each one: Shizuku's server and the shell
# service die, something waits, the server is started again the way the rig
# starts it, and the shell service must listen again within WAIT_S.
#
#   short    the server is back after 5 s (the binder push to a live process)
#   long     the server is back after --long seconds (default 150): past the
#            ladder's 60 s step, so the one bounded self-restart is spent
#   killed   the app's process is killed while the server is down (the system
#            reclaiming it), and the server comes back 20 s later
#
# Every round also checks that the app restarted its own process at most once
# (no restart loop), that Shizuku's server was never signalled by the app, and
# that no Contigua window came to the front. The app's closed-token log lines
# for each round land in $AGENT_DIR/shizuku-background-<round>.log.
set -euo pipefail

LONG_S=150
WAIT_S=15
CHECK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --check) CHECK=1 ;;
    --long) LONG_S="${2:?--long needs seconds}"; shift ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "[shizuku-background] error: unknown flag $1" >&2; exit 2 ;;
  esac
  shift
done

. "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

PKG=app.contigua
SHIZUKU_PKG=moe.shizuku.privileged.api

app_pid() { { emu shell "pidof $PKG" 2>/dev/null || true; } | tr -d '\r'; }

shizuku_server_pids() {
  { emu shell "ps -A -o PID,NAME 2>/dev/null | grep -w shizuku_server" 2>/dev/null || true; } |
    awk '{print $1}' | tr -d '\r' | sort -n | tr '\n' ' '
}

shizuku_starter() {
  local code_path abi
  code_path="$(package_code_path "$SHIZUKU_PKG")"
  abi="$(emu shell getprop ro.product.cpu.abi | tr -d '\r')"
  case "$abi" in
    arm64-v8a) abi=arm64 ;;
    armeabi-v7a) abi=arm ;;
  esac
  echo "$code_path/lib/$abi/libshizuku.so"
}

# The resumed activity's package, or empty: a Contigua window in front would
# mean the app was opened, which the round forbids.
front_package() {
  { emu shell dumpsys activity activities 2>/dev/null || true; } |
    sed -n 's/.*topResumedActivity=ActivityRecord{[^ ]* [^ ]* \([^/ ]*\)\/.*/\1/p' | head -1 | tr -d '\r'
}

if [ "$CHECK" = 1 ]; then
  [ -x "$EMULATOR" ] || die "emulator not installed"
  [ -f "$REPO_ROOT/android/app/build/outputs/apk/debug/app-debug.apk" ] ||
    die "no debug APK; run K1 first"
  case "$SERIAL" in emulator-*) ;; *) die "refusing serial $SERIAL (emulators only)" ;; esac
  case "$LONG_S" in ''|*[!0-9]*) die "--long must be whole seconds" ;; esac
  step "check: rig and APK are present; long round waits ${LONG_S}s"
  exit 0
fi

device_present || die "no emulator on $SERIAL"
[ -n "$(app_pid)" ] || die "$PKG is not running; start.sh launches it"
STARTER="$(shizuku_starter)"
emu shell "test -x $STARTER" 2>/dev/null || die "Shizuku starter $STARTER is missing"
[ -n "$(shizuku_server_pids | tr -d ' ')" ] || die "Shizuku's server is not running"
[ -n "$(device_port || true)" ] || die "the shell service is not listening before the first round"

FAILS=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; FAILS=$((FAILS + 1)); }

# The app's own lines for the whole run, from this Mac (logcat's ring buffer
# can roll over during a long round). Closed tokens only (R-PRIV-1).
LOG_ALL="$AGENT_DIR/shizuku-background-all.log"
: >"$LOG_ALL"
"$ADB" -s "$SERIAL" logcat -c >/dev/null 2>&1 || true
"$ADB" -s "$SERIAL" logcat -v time -s ContiguaApp:I ContiguaSvc:I >>"$LOG_ALL" 2>/dev/null &
LOGCAT_PID=$!
trap 'kill "$LOGCAT_PID" 2>/dev/null || true' EXIT

# --- the app goes to the background -----------------------------------------
emu shell input keyevent KEYCODE_HOME >/dev/null 2>&1 || true
sleep 2
[ "$(front_package)" != "$PKG" ] || die "Contigua is still in front after Home"
step "the app is in the background (front: $(front_package))"

stop_shizuku() { # stop_shizuku <round>: the server and the shell service die
  emu shell "pkill -f shizuku_server" >/dev/null 2>&1 || true
  for _ in $(seq 1 20); do
    [ -z "$(shizuku_server_pids | tr -d ' ')" ] && break
    sleep 0.5
  done
  [ -z "$(shizuku_server_pids | tr -d ' ')" ] || die "$1: shizuku_server survived pkill"
  # On a phone the user service dies with its server; on the emulator it can
  # be orphaned, so it is reaped to start from the person's state.
  for pid in $(server_pids); do emu shell "kill -9 $pid" >/dev/null 2>&1 || true; done
  for _ in $(seq 1 20); do
    [ -z "$(server_pids | tr -d ' ')" ] && break
    sleep 0.5
  done
  [ -z "$(server_pids | tr -d ' ')" ] || die "$1: the shell service survived kill -9"
}

start_shizuku() { # start_shizuku <round>
  emu shell "$STARTER" >/dev/null 2>&1 || true
  for _ in $(seq 1 30); do
    [ -n "$(shizuku_server_pids | tr -d ' ')" ] && return 0
    sleep 1
  done
  die "$1: Shizuku's server did not start"
}

round() { # round <name> <seconds down> <kill app: 0|1>
  local name="$1" down="$2" kill_app="$3" mark t0 deadline port svc elapsed restarts pid0 pidn server
  pid0="$(app_pid)"
  mark="$(wc -l <"$LOG_ALL" | tr -d ' ')"
  step "round $name: app pid ${pid0:-none}, stopping Shizuku for ${down}s (kill app: $kill_app)"
  stop_shizuku "$name"
  if [ "$kill_app" = 1 ]; then
    sleep 3
    # The system reclaiming a background process: run-as is the app's own uid,
    # so this signals only Contigua's process, never Shizuku's.
    [ -n "$pid0" ] && emu shell "run-as $PKG kill -9 $pid0" >/dev/null 2>&1 || true
    sleep 1
    step "round $name: app pid after the kill: '$(app_pid)'"
  fi
  sleep "$down"
  step "round $name: app pid before the server returns: '$(app_pid)'"
  start_shizuku "$name"
  server="$(shizuku_server_pids | tr -d ' ')"
  t0="$(date +%s)"
  deadline=$((t0 + WAIT_S))
  port=""
  svc=""
  while [ "$(date +%s)" -le "$deadline" ]; do
    svc="$(server_pids | tr -d ' ')"
    port="$(device_port || true)"
    [ -n "$svc" ] && [ -n "$port" ] && break
    port=""
    sleep 1
  done
  elapsed=$(( $(date +%s) - t0 ))
  sleep 2
  tail -n +"$((mark + 1))" "$LOG_ALL" | grep -E 'shell binding|shell restart|deck start|app start|shizuku hook|listening on' \
    >"$AGENT_DIR/shizuku-background-$name.log" || true
  pidn="$(app_pid)"
  if [ -n "$port" ]; then
    pass "round $name: the shell service listens again ${elapsed}s after Shizuku started, no tap (svc $svc, port $port, app ${pid0:-none} -> ${pidn:-none})"
  else
    fail "round $name: the shell service is not back ${WAIT_S}s after Shizuku started (app ${pid0:-none} -> ${pidn:-none})"
    tail -12 "$AGENT_DIR/shizuku-background-$name.log" | sed 's/^/    /' >&2 || true
  fi
  restarts="$(grep -c -- '--restart--> process' "$AGENT_DIR/shizuku-background-$name.log" || true)"
  if [ "${restarts:-0}" -le 1 ]; then
    pass "round $name: the app restarted its own process ${restarts:-0} time(s), at most once"
  else
    fail "round $name: the app restarted its own process $restarts times (a loop)"
  fi
  if [ "$(shizuku_server_pids | tr -d ' ')" = "$server" ]; then
    pass "round $name: Shizuku's server was never signalled (pid $server)"
  else
    fail "round $name: Shizuku's server changed ('$server' -> '$(shizuku_server_pids)')"
  fi
  if [ "$(front_package)" != "$PKG" ]; then
    pass "round $name: no Contigua window came to the front"
  else
    fail "round $name: Contigua is in front: the round needs no app open"
  fi
  step "round $name: $(grep -c 'shell binding' "$AGENT_DIR/shizuku-background-$name.log" || true) binding line(s) in $AGENT_DIR/shizuku-background-$name.log"
}

round short 5 0
round long "$LONG_S" 0
round killed 20 1

echo
if [ "$FAILS" -eq 0 ]; then
  echo "shizuku-background: PASS (3 rounds)"
  exit 0
fi
echo "shizuku-background: FAIL ($FAILS check(s) over 3 rounds)"
exit 1
