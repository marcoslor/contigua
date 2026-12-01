#!/bin/bash
# C4: the phone's real Session (Kotlin, `:core:c4Harness`) against deckctl.py,
# so the two ends of docs/PROTOCOL.md cannot drift apart unnoticed.
#
# Starts the harness, then over TLS 1.3: pairs (the harness approves), lists
# apps, reconnects with the stored pin, opens a window and records its stream,
# which deckctl checks frame by frame and ffprobe decodes. Exits 0 only if
# every check passed. Linux only (the harness's TLS is Conscrypt, which has
# no macOS arm64 library): on a Mac, run the whole script in one Linux
# container with JDK 17, the Android SDK, ffmpeg and python3, so the harness
# and deckctl share its loopback.
#
#   bash tools/fakephone/test_c4_interop.sh
#
# C4_GRADLE is the command that runs Gradle tasks in android/ (word-split);
# C4_START_TIMEOUT bounds the build plus the harness start, in seconds.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PY="${PD_FAKE_TLS_PYTHON:-}"
[ -n "$PY" ] || PY="$(command -v python3.11 || command -v python3)"
GRADLE="${C4_GRADLE:-$ROOT/android/gradlew -p $ROOT/android --no-daemon -q}"
START_TIMEOUT="${C4_START_TIMEOUT:-900}"
# A path without spaces: the harness splits -Pc4args on spaces.
WORK="$(mktemp -d "${TMPDIR:-/tmp}/c4-interop.XXXXXX")"
HARNESS_PID=""

die() {
    echo "C4 FAIL: $*" >&2
    echo "--- harness log (tail)" >&2
    tail -n 40 "$WORK/harness.err" >&2 2>/dev/null
    exit 1
}
note() { echo "-- $*"; }
cleanup() {
    # The harness runs in its own process group (set -m): stop Gradle and
    # the JVM it forked together.
    if [ -n "$HARNESS_PID" ]; then
        kill -TERM -- "-$HARNESS_PID" 2>/dev/null
        wait "$HARNESS_PID" 2>/dev/null
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

case "$WORK" in *" "*) echo "C4 FAIL: scratch path has a space: $WORK" >&2; exit 1 ;; esac
command -v ffmpeg >/dev/null || { echo "C4 FAIL: ffmpeg is needed for the clip" >&2; exit 1; }

note "clip: 3 s of 640x480 H.264, no B-frames"
ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=640x480:rate=30 -t 3 \
    -c:v libx264 -bf 0 -f h264 "$WORK/c4.h264" || die "ffmpeg could not make the clip"

note "harness: build and start (up to ${START_TIMEOUT}s)"
set -m
# shellcheck disable=SC2086 # GRADLE is a command line, split on purpose.
$GRADLE :core:c4Harness "-Pc4args=--h264 $WORK/c4.h264" >"$WORK/harness.out" 2>"$WORK/harness.err" &
HARNESS_PID=$!
set +m
PORT=""
for _ in $(seq 1 "$START_TIMEOUT"); do
    PORT="$(sed -n 's/^PORT=\([0-9][0-9]*\)$/\1/p' "$WORK/harness.out" | head -n 1)"
    [ -n "$PORT" ] && break
    kill -0 "$HARNESS_PID" 2>/dev/null || die "the harness exited before listening"
    sleep 1
done
[ -n "$PORT" ] || die "no PORT= within ${START_TIMEOUT}s"
note "harness on port $PORT"

DECK=("$PY" "$HERE/deckctl.py" --host 127.0.0.1 --port "$PORT" --state "$WORK/state.json")

note "apps (pairs over TLS 1.3; the harness approves)"
"${DECK[@]}" --pair apps >"$WORK/apps.txt" 2>"$WORK/apps.err" \
    || die "pair + apps failed: $(cat "$WORK/apps.err")"
grep -q "com.android.settings" "$WORK/apps.txt" || die "apps list missing com.android.settings"
grep -q "com.android.chrome" "$WORK/apps.txt" || die "apps list missing com.android.chrome"

note "apps again (the stored pin, no pairing)"
"${DECK[@]}" apps >/dev/null 2>"$WORK/apps2.err" \
    || die "second apps failed: $(cat "$WORK/apps2.err")"

note "open com.android.settings and record 2 s"
"${DECK[@]}" open com.android.settings --w 640 --h 480 --seconds 2 --out "$WORK/a.h264" \
    >"$WORK/open.txt" 2>"$WORK/open.err" || die "open failed: $(cat "$WORK/open.err")"
[ -s "$WORK/a.h264" ] || die "open recorded no video"
if command -v ffprobe >/dev/null; then
    frames="$(ffprobe -v error -count_frames -select_streams v:0 \
        -show_entries stream=nb_read_frames -of csv=p=0 "$WORK/a.h264")" \
        || die "ffprobe could not decode the recorded stream"
    [ "${frames:-0}" -gt 0 ] 2>/dev/null || die "the recorded stream decodes to no frames"
    note "recorded stream decodes: $frames frames"
fi

echo "C4 PASS"
