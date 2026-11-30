# shellcheck shell=bash
# e2e/pairing.sh — pairing and the connection: QR (C3), pair (C4), the
# phone's gates (B3), forgot, pairflow, the TLS matrix and direct reconnect (C10).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.


# --- C3: QR pairing -------------------------------------------------------

# check_qr — the Mac shows a QR (c/n/f/s), the phone "scans" it (--qr-uri),
# answers pair.qr on the Mac's probe, and the live session completes with
# pair.ok; no pair.request ever leaves the Mac. The Allow gate is auto.
check_qr() {
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --qr-sheet --qr-payload-file "$WORK/qr.txt" \
        --open com.android.settings --quit-after 30
    for _ in $(seq 1 40); do [ -s "$WORK/qr.txt" ] && break; sleep 0.25; done
    if [ ! -s "$WORK/qr.txt" ]; then
        bad "C3 no QR payload written"
        kill "$APP_PID" "$FAKE_PID" >/dev/null 2>&1
        return 1
    fi
    wait_until 15 windows_at_least 2 \
        && ok "[PAIR-9] C3 QR sheet is on screen (launcher + sheet)" \
        || bad "[PAIR-9] C3 no sheet window: $(windows | tr '\n' ' ')"
    case "$(cat "$WORK/qr.txt")" in
        contigua://pair?c=*"&n="*"&f="*"&s="*) ok "[PAIR-9] C3 payload is a contigua://pair c/n/f/s URI" ;;
        *) bad "[PAIR-9] C3 payload shape: $(cat "$WORK/qr.txt")" ;;
    esac
    [ "$(grep -o 'f=[0-9a-f]*' "$WORK/qr.txt" | cut -c3- | tr -d '\n' | wc -c | tr -d ' ')" = "64" ] \
        && ok "[PAIR-9] C3 the Mac fingerprint f is 64 hex" || bad "[PAIR-9] C3 f is not 64 hex"
    [ "$(grep -o 's=[0-9a-f]*' "$WORK/qr.txt" | cut -c3- | tr -d '\n' | wc -c | tr -d ' ')" = "32" ] \
        && ok "C3 the one-time secret s is 32 hex (never a v1 k= key)" \
        || bad "[PAIR-9] C3 s is not 32 hex"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "[PAIR-10] C3 live session tried pair.request while a QR was pending" \
        || ok "[PAIR-10] C3 no pair.request before the scan"

    # The phone now "scans": the same phone second start with the staged
    # pending QR; a Mac whose handshake fingerprint matches f gets pair.qr.
    stop_fakephone
    sleep 1
    "$FAKE_PY" "$FAKEPHONE" --port "$PORT" --no-mdns --auto-allow \
        --state "$WORK/state.json" --events "$WORK/events.jsonl" \
        --qr-uri "$(cat "$WORK/qr.txt")" > "$WORK/fake2.log" 2>&1 &
    FAKE_PID=$!
    qr_done() { events_have '"state":"auth_ok"' && events_have '"pkg":"com.android.settings"'; }
    await_app 30 qr_done
    grep -q '"t":"pair.qr"' "$WORK/events.jsonl" \
        && ok "[PAIR-10] C3 phone proved the scan with pair.qr" || bad "[PAIR-10] C3 no pair.qr"
    grep -q '"t":"pair.ok"' "$WORK/events.jsonl" \
        && ok "[PAIR-10] C3 pair.ok completed the QR pairing" || bad "[PAIR-10] C3 no pair.ok"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "[PAIR-10] C3 pair.request after the scan" || ok "[PAIR-10] C3 no pair.request at all"
    grep -q '"t":"apps.list"' "$WORK/events.jsonl" \
        && ok "C3 app list requested after pairing" || bad "C3 no apps.list"
    grep -q '"t":"window.open"' "$WORK/events.jsonl" && grep -q '"pkg":"com.android.settings"' "$WORK/events.jsonl" \
        && ok "C3 auto-opened app after pairing" || bad "C3 no window.open"
    # The probe session ends `paired`; the reconnect after it authenticates
    # from the stored pins alone (auth_ok, the phone's pin of this Mac).
    grep -q '"state":"paired"' "$WORK/events.jsonl" \
        && [ "$(grep -c '"state":"auth_ok"' "$WORK/events.jsonl")" -ge 1 ] \
        && ok "[PAIR-11] C3 pins stored, reconnect authenticated" \
        || bad "[PAIR-11] C3 no reconnect auth_ok ($(grep -c '"state":"auth_ok"' "$WORK/events.jsonl" 2>/dev/null))"
    stop_fakephone
}

# --- C4: pairing, auth, window.open, configs -------------------------------

check_pair() {
    clean
    # The phone's person takes 8 s to compare the codes and tap Allow: longer than
    # one connect attempt (6 s) may take, so a watchdog that fires while the code
    # is up would end the pairing.
    FAKE_ALLOW_DELAY=8 start_fake || return 1
    launch --connect "127.0.0.1:$PORT" \
        --open com.android.settings,com.whatsapp --open-phone --quit-after 30
    three_streams() {
        [ "$(grep '"ev":"video"' "$WORK/events.jsonl" | grep -o 'stream":[0-9]*' | sort -u | wc -l | tr -d ' ')" = "3" ]
    }
    await_app 30 three_streams
    grep -q '"state":"paired"' "$WORK/events.jsonl" \
        && ok "[PAIR-5] C4 first launch paired after an 8 s wait for Allow" || bad "[PAIR-5] C4 first launch did not pair"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && ok "[PAIR-3] C4 pair.request sent" || bad "[PAIR-3] C4 no pair.request"
    grep -q '"t":"pair.commit"' "$WORK/events.jsonl" \
        && ok "[PAIR-3] C4 phone committed before the Mac could release anything (pair.commit)" \
        || bad "[PAIR-3] C4 no pair.commit"
    grep -q '"t":"pair.nonce"' "$WORK/events.jsonl" \
        && ok "[PAIR-3] C4 Mac released its nonce (pair.nonce)" || bad "[PAIR-3] C4 no pair.nonce"
    grep -q '"t":"pair.reveal"' "$WORK/events.jsonl" \
        && ok "[PAIR-3] C4 phone revealed its nonce (pair.reveal)" || bad "[PAIR-3] C4 no pair.reveal"
    grep -q '"t":"pair.confirm"' "$WORK/events.jsonl" \
        && bad "[PAIR-3] C4 sent pair.confirm (the code is never typed)" || ok "[PAIR-3] C4 no pair.confirm"
    mac_code() {
        log show --last 4m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -o 'pairing code derived for this screen: [0-9]*' | grep -o '[0-9]*' | tail -1
    }
    wait_until 25 [ -n "$(mac_code)" ] || true
    phone_code="$(grep -o 'Pairing code: [0-9]*' "$WORK/fake.log" | grep -o '[0-9]*' | tail -1)"
    mac="$(mac_code)"
    for c in "$mac" "$phone_code"; do
        case "$c" in
            [0-9][0-9][0-9][0-9][0-9][0-9]) : ;;
            *) bad "C4 pairing code missing or not 6 digits (mac='${mac:-none}' phone='${phone_code:-none}')" ;;
        esac
    done
    [ -n "$mac" ] && [ "$mac" = "$phone_code" ] \
        && ok "[PAIR-4] C4 the code is the same on both screens ($mac; one §4 exporter)" \
        || bad "[PAIR-4] C4 the screens' codes disagree (mac='${mac:-none}' phone='${phone_code:-none}')"
    [ "$(count_events '"t":"window.open"')" = "3" ] \
        && ok "C4 three window.open" || bad "C4 expected 3 window.open, got $(count_events '"t":"window.open"')"
    grep -q '"pkg":"com.android.settings"' "$WORK/events.jsonl" && grep -q '"pkg":"com.whatsapp"' "$WORK/events.jsonl" \
        && ok "C4 both app packages" || bad "C4 missing an app package"
    grep -q '"mode":"phone"' "$WORK/events.jsonl" \
        && ok "C4 phone mode window" || bad "C4 missing phone mode window"
    local streams
    streams="$(grep '"ev":"video"' "$WORK/events.jsonl" | grep -o 'stream":[0-9]*' | sort -u | wc -l | tr -d ' ')"
    [ "$streams" = "3" ] && ok "C4 video configs for 3 streams" || bad "C4 configs for $streams streams"

    # second launch, same fakephone + stored pins: must authenticate without pairing
    : > "$WORK/events.jsonl"
    launch --connect "127.0.0.1:$PORT" --open-phone --quit-after 8
    await_app 8 events_have '"state":"auth_ok"'
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && ok "[PAIR-8] C4 second launch auth_ok" || bad "[PAIR-8] C4 second launch did not auth"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "[PAIR-8] C4 second launch tried to pair again" || ok "[PAIR-8] C4 second launch skipped pairing"

    # PAIR-5: inside the phone's 30 s window the phone answers its own code,
    # and the Mac's sheet says to wait rather than repeating the denial.
    stop_fakephone
    wait_until 5 no_fakephone
    clean
    FAKE_ARGS="--pair-cooldown" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 30
    pair_ax() { ax_tree; }
    wait_until 25 eval 'pair_ax | grep -qF "Wait a moment, then try again."' \
        && ok "[PAIR-5] C4 the phone's cooldown reads \"Wait a moment, then try again.\"" \
        || bad "[PAIR-5] C4 the cooldown sentence is missing ($(ax_tree | tr '\n' '|' | cut -c1-220))"
    ! pair_ax | grep -qF "Pairing was denied on the phone." \
        && ok "[PAIR-5] C4 the cooldown is not shown as a fresh denial" \
        || bad "[PAIR-5] C4 the cooldown repeated the denial sentence"
    pair_ax | grep -qF "Try again" \
        && ok "[PAIR-5] C4 the sheet still offers Try again for after the window" \
        || bad "[PAIR-5] C4 the cooldown sheet lost Try again"
    stop_app
    stop_fakephone

    # PAIR-6/M8: a phone that never answers. Its prompt may be invisible when
    # its notifications are off, so at 20 s the Mac says so.
    wait_until 5 no_fakephone
    clean
    FAKE_ALLOW_DELAY=200 start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 50
    wait_until 20 eval 'pair_ax | grep -qF "Tap Allow on your phone if it shows the same code."' \
        && ok "[PAIR-6] C4 the code sheet is up while the phone decides" \
        || bad "[PAIR-6] C4 no code sheet while the phone never answered"
    ! pair_ax | grep -qF "notifications may be turned off" \
        && ok "[PAIR-6] C4 the notifications hint waits for the 20 s mark" \
        || bad "[PAIR-6] C4 the notifications hint appeared too early"
    sleep 21
    pair_ax | grep -qF "Check your phone: Contigua's notifications may be turned off." \
        && ok "[PAIR-6] C4 at 20 s the Mac names the phone's notifications as the possible cause" \
        || bad "[PAIR-6] C4 the 20 s notifications hint is missing ($(ax_tree | tr '\n' '|' | cut -c1-260))"
    stop_app
    stop_fakephone
}

# --- B3: the phone's connection gates --------------------------------------

# check_gates — the phone's "Allow new pairings" refuses an unknown Mac before
# any code, a paired Mac still connects with it off, and "Allow connections"
# refuses the paired Mac too. The Mac shows the phone's own sentence and retries
# on its normal backoff, not in a tight loop.
check_gates() {
    clean
    local banner="$WORK/banner.txt" attempts

    # 1. Pairings off, unknown Mac: refused at the handshake, no pairing traffic.
    rm -f "$WORK/state.json"
    FAKE_ARGS="--refuse-pairings" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-banner "$banner" --quit-after 20
    wait_until 20 events_have '"state":"refused_pairing"' \
        && ok "[PAIR-12] B3 pairings off: unknown Mac refused at the handshake" \
        || bad "[PAIR-12] B3 pairings off: no refusal event"
    wait_until 10 eval '[ "$(mac_failed_line)" = "session failed: pairing_off" ]' \
        && ok "[PAIR-13] B3 pairings off: Mac read pairing_off" \
        || bad "[PAIR-13] B3 pairings off: Mac reason '$(mac_failed_line)'"
    wait_until 10 grep -qF "isn't accepting new pairings." "$banner" \
        && ok "[PAIR-13] B3 pairings off: Mac shows \"$(cat "$banner")\"" \
        || bad "[PAIR-13] B3 pairings off: banner '$(cat "$banner" 2>/dev/null)'"
    events_have '"t":"pair.request"' \
        && bad "[PAIR-12] B3 pairings off: Mac still sent pair.request" \
        || ok "[PAIR-12] B3 pairings off: no pairing request left the Mac"
    stop_app
    stop_fakephone
    sleep 1

    # 2. Pair normally, so the phone has a pin for this Mac.
    : > "$WORK/events.jsonl"
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 16
    await_app 16 events_have '"state":"paired"'
    events_have '"state":"paired"' \
        && ok "[PAIR-12] B3 paired a Mac for the gate checks" || bad "[PAIR-12] B3 could not pair"
    stop_fakephone
    sleep 1

    # 3. Pairings off, the same paired Mac: it still connects.
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--refuse-pairings" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 16
    await_app 16 events_have '"state":"auth_ok"'
    events_have '"state":"auth_ok"' \
        && ok "[PAIR-12] B3 pairings off: the paired Mac still authenticated" \
        || bad "[PAIR-12] B3 pairings off: the paired Mac was refused"
    stop_fakephone
    sleep 1

    # 4. Master off: the paired Mac is refused, and the retries use the backoff.
    : > "$WORK/events.jsonl"
    rm -f "$banner"
    FAKE_ARGS="--refuse-connections" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --debug-banner "$banner" --quit-after 45
    wait_until 20 events_have '"state":"refused_connections"' \
        && ok "[PAIR-12] B3 connections off: paired Mac refused at the handshake" \
        || bad "[PAIR-12] B3 connections off: no refusal event"
    wait_until 10 eval '[ "$(mac_failed_line)" = "session failed: connections_off" ]' \
        && ok "[PAIR-13] B3 connections off: Mac read connections_off" \
        || bad "[PAIR-13] B3 connections off: Mac reason '$(mac_failed_line)'"
    wait_until 10 grep -qF "Connections are turned off on FakePhone." "$banner" \
        && ok "[PAIR-13] B3 connections off: Mac shows \"$(cat "$banner")\"" \
        || bad "[PAIR-13] B3 connections off: banner '$(cat "$banner" 2>/dev/null)'"
    grep -qF "Turn on Allow connections in Contigua on your phone." "$banner" \
        && ok "[PAIR-35] B3 connections off: the banner names the phone's switch" \
        || bad "[PAIR-35] B3 connections off: no switch line in '$(cat "$banner" 2>/dev/null)'"
    # PAIR-35: one attempt per 30 s, never the 1/2/4 s loop.
    sleep 6
    attempts="$(count_events '"state":"refused_connections"')"
    [ "$attempts" -ge 1 ] && [ "$attempts" -le 2 ] \
        && ok "[PAIR-35] B3 connections off: $attempts attempt(s) in the first 6 s" \
        || bad "[PAIR-35] B3 connections off: $attempts attempts in the first 6 s (tight loop)"
    sleep 26
    attempts="$(count_events '"state":"refused_connections"')"
    [ "$attempts" -ge 2 ] && [ "$attempts" -le 3 ] \
        && ok "[PAIR-35] B3 connections off: $attempts attempt(s) by 32 s (one per 30 s)" \
        || bad "[PAIR-35] B3 connections off: $attempts attempts by 32 s"
    stop_app
    stop_fakephone
}

# sessions_opened — how many connections the fake accepted this run. A plain
# `grep -c` prints 0 and exits 1 when nothing matches, so the count is read with
# `|| true` and stays one number for the arithmetic test below.
sessions_opened() {
    local n
    n="$(grep -c '"ev":"session","state":"open"' "$WORK/events.jsonl" 2>/dev/null || true)"
    echo "${n:-0}"
}

# check_forgot — PAIR-23: a Mac that still holds this phone's pin but was
# forgotten on the phone (Forget) is told at once and stops retrying, instead of
# waiting out its 15 s handshake timeout and looping on the backoff.
check_forgot() {
    clean
    local banner="$WORK/banner.txt" before after ctl="$WORK-control" dump="$WORK/settings.txt"
    rm -rf "$ctl"; mkdir -p "$ctl"

    # 0. Forget while connected (PAIR-30/32/33): the phone tells the live Mac it
    # was forgotten; the banner is up at once, it stays, no attempt follows, and
    # a relaunch starts in the stored state without a dial. R1 asserts the
    # rendered Deck (its AX tree, not only controller.banner) and the Settings
    # row at the same moment.
    : > "$WORK/fake-ctl"
    FAKE_ARGS="--ctl-file $WORK/fake-ctl" start_fake || return 1
    rm -f "$banner" "$dump"
    launch --connect "127.0.0.1:$PORT" --debug-control "$ctl" \
        --debug-banner "$banner" --quit-after 60
    # The app has to stay up to receive the forget (`await_app` would stop it
    # the moment it paired); the launch's --quit-after is the phase's bound.
    wait_until 20 events_have '"state":"paired"' \
        || { bad "[PAIR-30] F0 could not connect"; stop_app; stop_fakephone; return 1; }
    wait_until 10 events_have '"t":"apps.list"' \
        && ok "[PAIR-30] F0 the Mac is connected before the phone forgets it" \
        || { bad "[PAIR-30] F0 could not connect"; stop_app; stop_fakephone; return 1; }
    # Settings open and live before the forget, so its row is read at the same
    # moment as the Deck's (R1: one value, not two clocks). The pairing sheet
    # closes 0.6 s after welcome; a sheet up would swallow the Settings scene.
    sleep 2
    control settings-open >/dev/null 2>&1
    wait_until 25 windows_at_least 2 || { bad "[R1] F0 the Settings window never opened"; stop_app; stop_fakephone; return 1; }
    sleep 2
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] && control settings-select "phone:$device" >/dev/null 2>&1
    connected_shown() { control settings-report "$dump" >/dev/null 2>&1; sleep 0.4; grep -q 'header.state=Connected' "$dump" 2>/dev/null; }
    wait_until 20 connected_shown \
        || { control settings-dump "$WORK/geom.txt" >/dev/null 2>&1; say "DEBUG geom: $(cat "$WORK/geom.txt" 2>/dev/null | tr '\n' ' ')"; say "DEBUG dump: $(cat "$dump" 2>/dev/null | tr '\n' '|')"; say "DEBUG windows: $(windows | tr '\n' ' ')"; bad "[R1] F0 Settings never showed the connected state"; stop_app; stop_fakephone; return 1; }
    before="$(sessions_opened)"
    printf 'forget\n' > "$WORK/fake-ctl"
    wait_until 2 eval 'ax_tree | grep -qF "no longer trusts this Mac."' \
        && ok "[R1] F0 the rendered Deck shows the trust-lost banner within 2 s" \
        || bad "[R1] F0 no rendered banner within 2 s ($(ax_tree | tr '\n' '|' | cut -c1-220))"
    wait_until 2 eval 'ax_tree | grep -qE "(title|desc)=\[Settings\].*enabled=\[0\]"' \
        && ok "[R1] F0 the Deck's app tiles are disabled within 2 s" \
        || bad "[R1] F0 the app tiles stayed enabled ($(ax_tree | grep -c 'enabled=\[0\]' | tr -d ' ') disabled)"
    pair_again_shown() { control settings-report "$dump" >/dev/null 2>&1; sleep 0.4; grep -q 'header.state=Pair again' "$dump" 2>/dev/null; }
    wait_until 2 pair_again_shown \
        && ok "[R1] F0 Settings reads Pair again at the same moment" \
        || bad "[R1] F0 Settings header.state=$(sed -n 's/^header.state=//p' "$dump" 2>/dev/null | head -1)"
    wait_until 2 grep -q 'header.action=Pair Again…' "$dump" \
        && ok "[PAIR-34] F0 Settings offers Pair Again…" \
        || bad "[PAIR-34] F0 Settings action=$(sed -n 's/^header.action=//p' "$dump" 2>/dev/null | head -1)"
    grep -qF "no longer trusts this Mac." "$banner" \
        && ok "[PAIR-30] F0 the model banner is up too" \
        || bad "[PAIR-30] F0 no model banner: '$(cat "$banner" 2>/dev/null)'"
    sleep 4
    ax_tree | grep -qF "no longer trusts this Mac." \
        && ok "[PAIR-33] F0 the rendered banner is still there after 4 s (no dismiss)" \
        || bad "[PAIR-33] F0 the rendered banner went away"
    sleep 16
    after="$(sessions_opened)"
    [ "$after" -le "$before" ] \
        && ok "[PAIR-30] F0 no further attempt for 20 s ($before -> $after)" \
        || bad "[PAIR-30] F0 the Mac kept connecting ($before -> $after)"
    stop_app
    stop_fakephone

    # 0b. Relaunch: the stored trust loss starts the Deck in it with no dial.
    : > "$WORK/events.jsonl"
    rm -f "$banner"
    launch --debug-banner "$banner" --quit-after 8
    wait_until 2 grep -qF "no longer trusts this Mac." "$banner" \
        && ok "[PAIR-32] F0 a relaunch starts in trust lost" \
        || bad "[PAIR-32] F0 no banner on the relaunch: '$(cat "$banner" 2>/dev/null)'"
    [ "$(sessions_opened)" -eq 0 ] \
        && ok "[PAIR-30] F0 the relaunch made no attempt" \
        || bad "[PAIR-30] F0 the relaunch dialed the phone"
    stop_app

    # Reset: phase 0 left this profile pinned to a phone whose fake store is
    # empty (the forget cleared it). The existing phases start from a clean
    # slate so the next `--connect` pairs instead of meeting a stale pin.
    clean

    # 1. Pair, so the Mac holds this phone's pin.
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 20
    await_app 20 events_have '"state":"paired"'
    events_have '"state":"paired"' \
        && ok "[PAIR-23] F1 paired a Mac, so it holds the phone's pin" \
        || { bad "[PAIR-23] F1 could not pair"; stop_fakephone; return 1; }

    # 2. The phone forgets every Mac (its own identity and id stay).
    stop_fakephone
    sleep 1
    FAKE_ARGS="--forget-macs" start_fake || return 1
    before="$(sessions_opened)"
    rm -f "$banner"
    launch --connect "127.0.0.1:$PORT" --debug-banner "$banner" --quit-after 30

    # 3. The phone answers not_paired; from that moment the Mac has 2 s to say
    # so (the app's own launch time is not the connect the person waits on).
    wait_until 15 events_have '"state":"refused_not_paired"'         && ok "[PAIR-23] F2 the phone answered not_paired instead of staying silent"         || bad "[PAIR-23] F2 the phone left the Mac waiting"
    wait_until 2 grep -qF "no longer trusts this Mac." "$banner"         && ok "[PAIR-23] F2 the Mac says \"$(cat "$banner")\" within 2 s"         || bad "[PAIR-23] F2 no banner within 2 s: '$(cat "$banner" 2>/dev/null)'"
    wait_until 2 eval '[ "$(mac_failed_line)" = "session failed: not_paired" ]'         && ok "[PAIR-23] F2 the Mac read not_paired"         || bad "[PAIR-23] F2 Mac reason '$(mac_failed_line)'"

    # 4. No retry loop: twenty seconds without another connection.
    sleep 20
    after="$(sessions_opened)"
    [ "$after" -le "$((before + 1))" ] \
        && ok "[PAIR-23] F3 no further connect attempts for 20 s ($before -> $after)" \
        || bad "[PAIR-23] F3 the Mac kept connecting ($before -> $after)"
    stop_app
    stop_fakephone
}

# check_pairflow — ISS-8/R1–R3: the person's sequence after a forget on the
# phone, replayed on the fake. The Deck (rendered AX), Settings and the sheet
# read one link; a deny, a Cancel and Allow connections off/on never dead-end;
# the phone's post-deny cooldown is told as `pair_cooldown`, counted down, and
# ends in a new prompt when the person asks for one.
check_pairflow() {
    clean
    local ctl="$WORK-control" banner="$WORK/banner.txt" dump="$WORK/settings.txt"
    local fake_ctl="$WORK/fake-ctl" before
    pair_commits() { grep -c '"t":"pair.commit"' "$WORK/events.jsonl" 2>/dev/null || true; }
    paired_events() { grep -c '"state":"paired"' "$WORK/events.jsonl" 2>/dev/null || true; }
    rm -rf "$ctl"; mkdir -p "$ctl"; : > "$fake_ctl"
    # Fixture name only (the phone's own name is what the Mac shows).
    FAKE_NAME="Galaxy S25+" FAKE_ARGS="--ctl-file $fake_ctl" start_fake || return 1
    rm -f "$banner" "$dump"
    launch --connect "127.0.0.1:$PORT" --debug-control "$ctl" \
        --debug-banner "$banner" --quit-after 240
    wait_until 20 events_have '"state":"paired"' \
        || { bad "[R3] PF0 could not pair"; stop_app; stop_fakephone; return 1; }
    wait_until 10 events_have '"t":"apps.list"' \
        || { bad "[R3] PF0 no app list"; stop_app; stop_fakephone; return 1; }

    # R1: the phone forgets while connected; the rendered Deck and the open
    # Settings page show the same state at the same moment. The pairing sheet
    # closes 0.6 s after welcome; a sheet up would swallow the Settings scene.
    sleep 2
    control settings-open >/dev/null 2>&1
    wait_until 25 windows_at_least 2 || { bad "[R1] PF0 the Settings window never opened"; stop_app; stop_fakephone; return 1; }
    sleep 2
    device="$(sed -n 's/^fakephone \([^ ]*\) listening.*/\1/p' "$WORK/fake.log" "$WORK/fake.err" | head -1)"
    [ -n "$device" ] && control settings-select "phone:$device" >/dev/null 2>&1
    connected_shown() { control settings-report "$dump" >/dev/null 2>&1; sleep 0.4; grep -q 'header.state=Connected' "$dump" 2>/dev/null; }
    wait_until 20 connected_shown \
        || { bad "[R1] PF0 Settings never showed Connected"; stop_app; stop_fakephone; return 1; }
    printf 'forget\n' > "$fake_ctl"
    wait_until 2 eval 'ax_tree | grep -qF "no longer trusts this Mac."' \
        && ok "[R1] PF0 the rendered Deck shows the banner within 2 s" \
        || bad "[R1] PF0 no rendered banner within 2 s"
    wait_until 2 eval 'ax_tree | grep -qE "(title|desc)=\[Settings\].*enabled=\[0\]"' \
        && ok "[R1] PF0 the rendered app tiles are disabled within 2 s" \
        || bad "[R1] PF0 the rendered app tiles stayed enabled"
    pair_again_shown() { control settings-report "$dump" >/dev/null 2>&1; sleep 0.4; grep -q 'header.state=Pair again' "$dump" 2>/dev/null; }
    wait_until 2 pair_again_shown \
        && ok "[R1] PF0 Settings reads Pair again at the same moment" \
        || bad "[R1] PF0 Settings header.state=$(sed -n 's/^header.state=//p' "$dump" 2>/dev/null | head -1)"

    # The fake restarts (the phone's app), armed to deny the next two prompts.
    stop_fakephone
    wait_until 5 no_fakephone
    FAKE_NAME="Galaxy S25+" FAKE_ARGS="--deny 1 --ctl-file $fake_ctl" start_fake || return 1

    # P1: Pair Again from the Deck's banner is the control a person presses.
    before="$(pair_commits)"
    "$AXDUMPBIN" "$APP_PID" --press "Pair again" >/dev/null 2>&1 \
        && ok "[R3] PF1 the Deck banner offers Pair again" \
        || bad "[R3] PF1 no Pair again button in the Deck's AX tree"
    wait_until 20 eval '[ "$(pair_commits)" -gt "$before" ]' \
        && ok "[R3] PF1 Pair Again reaches the phone's prompt" \
        || bad "[R3] PF1 Pair Again never reached the phone"
    wait_until 5 eval 'ax_tree | grep -qF "Pairing was denied on the phone."' \
        && ok "[R2] PF1 the phone's denial reaches the sheet" \
        || bad "[R2] PF1 no denial sentence"
    ax_tree | grep -qE 'value=\[[0-9]+ s\]' \
        && ok "[R2] PF1 the denial shows the cooldown countdown" \
        || bad "[R2] PF1 no countdown under the denial"
    ax_tree | grep -qE 'desc=\[Try again\].*enabled=\[0\]' \
        && ok "[R2] PF1 Try again waits for the countdown" \
        || bad "[R2] PF1 Try again was enabled inside the phone's window"
    "$AXDUMPBIN" "$APP_PID" --press Cancel >/dev/null 2>&1 \
        && ok "[R3] PF1 Cancel is the sheet's own button" \
        || bad "[R3] PF1 no Cancel button"
    wait_until 10 eval '! ax_tree | grep -qF "Pair with Galaxy S25+"' \
        && ok "[R3] PF1 Cancel closes the sheet" \
        || bad "[R3] PF1 the sheet stayed after Cancel"

    # P1b: a second Pair Again inside the phone's 30 s window is refused with
    # pair_cooldown (no new prompt, no pair.commit): the sheet says to wait.
    # Re-arm the window so this step cannot race the 30 s.
    printf 'cooldown 30\n' > "$fake_ctl"
    sleep 0.3
    before="$(pair_commits)"
    "$AXDUMPBIN" "$APP_PID" --press "Pair again" >/dev/null 2>&1 || true
    wait_until 15 eval 'ax_tree | grep -qF "Wait a moment, then try again."' \
        && ok "[R2] PF1 a second Pair Again inside the window says to wait" \
        || bad "[R2] PF1 the second Pair Again did not meet the cooldown"
    [ "$(pair_commits)" -le "$before" ] \
        && ok "[R2] PF1 no prompt followed inside the phone's window" \
        || bad "[R2] PF1 the phone prompted inside its window"
    "$AXDUMPBIN" "$APP_PID" --press Cancel >/dev/null 2>&1 || true
    wait_until 10 eval '! ax_tree | grep -qF "Pair with Galaxy S25+"' || true

    # P2: Allow connections off says why; back on, the phone's window is still
    # running, so Pair Again meets `pair_cooldown` (not a TLS failure).
    printf 'connections off\n' > "$fake_ctl"
    sleep 0.5
    "$AXDUMPBIN" "$APP_PID" --press "Pair again" >/dev/null 2>&1 || true
    wait_until 15 eval 'ax_tree | grep -qF "Connections are turned off on Galaxy S25+."' \
        && ok "[PAIR-13] PF2 connections off is named in the sheet" \
        || bad "[PAIR-13] PF2 the connections-off refusal was not shown"
    "$AXDUMPBIN" "$APP_PID" --press Cancel >/dev/null 2>&1 || true
    wait_until 10 eval '! ax_tree | grep -qF "Pair with Galaxy S25+"' || true
    printf 'connections on\n' > "$fake_ctl"
    sleep 0.5

    # Re-arm the phone's window so this step is deterministic whatever the
    # earlier steps cost; the Mac's own 30 s deadline starts at the refusal.
    printf 'cooldown 30\n' > "$fake_ctl"
    sleep 0.3
    "$AXDUMPBIN" "$APP_PID" --press "Pair again" >/dev/null 2>&1 || true
    wait_until 15 eval 'ax_tree | grep -qF "Wait a moment, then try again."' \
        && ok "[R2] PF3 inside the phone's window the sheet says to wait" \
        || bad "[R2] PF3 no cooldown sentence"
    ! ax_tree | grep -qF "Pairing was denied on the phone." \
        && ok "[R2] PF3 the cooldown is not shown as a fresh denial" \
        || bad "[R2] PF3 the cooldown repeated the denial sentence"
    wait_until 3 eval '[ "$(mac_failed_line)" = "session failed: pair_cooldown" ]' \
        && ok "[R2] PF3 the Mac read pair_cooldown, not tls" \
        || bad "[R2] PF3 the Mac read '$(mac_failed_line)'"
    # The phone's window closes; the Mac's own countdown still runs to 0.
    printf 'cooldown end\n' > "$fake_ctl"
    # R3: the countdown ends, Try again becomes available, and the person's
    # click gets a prompt (the third one is allowed by the fake).
    wait_until 40 eval 'ax_tree | grep -qE "desc=\[Try again\].*enabled=\[1\]"' \
        && ok "[R2] PF3 Try again is offered when the countdown ends" \
        || bad "[R2] PF3 Try again never came back"
    before="$(pair_commits)"
    paired_before="$(paired_events)"
    "$AXDUMPBIN" "$APP_PID" --press "Try again" >/dev/null 2>&1 || true
    wait_until 20 eval '[ "$(pair_commits)" -gt "$before" ]' \
        && ok "[R3] PF3 Try again after the window reaches the phone's prompt" \
        || bad "[R3] PF3 Try again after the window dead-ended"
    wait_until 20 eval '[ "$(paired_events)" -gt "$paired_before" ]' \
        && ok "[R3] PF3 the pairing completes after the window" \
        || bad "[R3] PF3 the pairing did not complete"
    wait_until 15 eval '! ax_tree | grep -qF "no longer trusts this Mac."' \
        && ok "[R1] PF3 the trust-lost banner clears on the pairing" \
        || bad "[R1] PF3 the trust-lost banner stayed after pairing"

    # R4: the UI actions and the link transitions are greppable. The unified
    # log can lag a second, so each read retries.
    # grep -c, not -q: -q closes the pipe on the first match, log show takes
    # SIGPIPE, and `set -o pipefail` would read the pipeline as a miss.
    app_log_has() {
        [ "$(log show --last 6m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -cF "$1")" -gt 0 ]
    }
    wait_until 5 app_log_has "ui: pair-again source=deck" \
        && ok "[R4] PF the Deck's Pair Again logs one ui line" \
        || bad "[R4] PF no ui: pair-again source=deck line"
    wait_until 5 app_log_has "ui: pairing-sheet cancel" \
        && ok "[R4] PF Cancel logs one ui line" \
        || bad "[R4] PF no ui: pairing-sheet cancel line"
    wait_until 5 app_log_has "link: pairing(contacting) --fail:pair_cooldown--> pairing(coolingDown)" \
        && ok "[R4] PF the link machine logs the cooldown transition" \
        || bad "[R4] PF no link: ... pair_cooldown ... line"
    stop_app
    stop_fakephone
}

# --- TLS transport matrix (docs/design/e2ee.md §6; the relay row stays with
# the relay's own checks, the code-equality row rides `pair`) ----------------

# mac_failed_line — the last `session failed:` detail this run's app logged.
mac_failed_line() {
    log show --last 5m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
        | grep -o 'session failed: [a-z_-]*' | tail -1
}

# probe_close ×3 — the Mac's Bonjour resolve shape: open a TCP connection and
# close it without sending anything (review R4-b).
probe_close_x3() {
    "$FAKE_PY" - "$PORT" <<'PY'
import socket, sys
for _ in range(3):
    probe = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5)
    probe.close()
PY
}

check_tls() {
    local line rotated_fp pidA pidB exporters
    clean
    say "TLS: the phone is a TLS-only listener; the matrix (§6) runs against it"
    start_fake || return 1

    # (1) plaintext refused: a plain TCP client never gets a protocol byte.
    out="$(printf '{"t":"hello","v":1,"clientId":"probe","name":"nc"}\n' | nc -w 2 127.0.0.1 "$PORT" 2>/dev/null || true)"
    case "$out" in
        *'"t":"welcome"'*|*'"t":"error"'*|*'"t":"challenge"'*)
            bad "TLS1 plaintext was answered with protocol bytes" ;;
        *) ok "TLS1 a plaintext connection is refused (no welcome) and the session stays dead" ;;
    esac

    # (R4-b) open-and-close probes are quiet: no session events, no pairing
    # prompt, no error log; the next real session still pairs.
    stop_fakephone
    sleep 1
    start_fake || return 1
    probe_close_x3 || { bad "TLS R4-b probes could not connect"; stop_fakephone; return 1; }
    events_have '"state":"open"' \
        && bad "TLS R4-b a probe got a session event" \
        || ok "TLS R4-b aborted connections left no session events"
    events_have '"t":"pair.' \
        && bad "TLS R4-b a probe reached pairing traffic" \
        || ok "TLS R4-b aborted connections never reach pairing"
    if grep -q "session error" "$WORK/fake.err" 2>/dev/null; then
        bad "TLS R4-b the phone logged a session error for the probes"
    else
        ok "TLS R4-b the phone logged nothing at error level"
    fi
    launch --connect "127.0.0.1:$PORT" --quit-after 20
    await_app 20 events_have '"state":"paired"'
    if grep -q '"state":"paired"' "$WORK/events.jsonl"; then
        ok "TLS R4-b the phone stayed healthy: the next real session pairs"
    else
        bad "TLS R4-b no pairing after the aborted probes"
    fi
    stop_app
    stop_fakephone
    sleep 1

    # (7) two sessions, never resumed: every accept is a full TLS 1.3
    # handshake, so each session's 8-hex exporter prefix differs (R3; R5
    # keeps the full hash out of the log). --connect on
    # both: mDNS discovery could otherwise answer for a phone this rig no
    # longer controls, and the claim is about the two handshakes below.
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 20
    await_app 20 events_have '"state":"auth_ok"'
    pidA="$APP_PID"
    stop_fakephone
    sleep 1
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 9
    await_app 9 events_have '"state":"auth_ok"'
    pidB="$APP_PID"
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && ok "TLS7 the second session completed" || bad "TLS7 no second session"
    exporters="$(log show --last 6m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND (processID == $pidA OR processID == $pidB)" 2>/dev/null \
        | grep -oE 'v2 exporter ready [0-9a-f]{8}' | sort -u | wc -l | tr -d ' ')"
    [ "$exporters" -ge 2 ] \
        && ok "TLS7 $exporters distinct exporters over 2 sessions (full handshakes, no resumption)" \
        || bad "TLS7 exporters repeat like a resumed session would ($exporters distinct)"
    stop_app
    stop_fakephone
    sleep 1

    # (3) the phone's cert rotated: the Mac refuses at TLS verify
    # ("certificate changed"), the pin survives (re-pair keeps it, §7), and the
    # person's re-pair restores it.
    FAKE_ARGS="--tls-identity $WORK/rotated-phone.identity" start_fake || return 1
    rotated_fp="$(grep -ho 'fakephone identity fp: [0-9a-f]*' "$WORK/fake.err" "$WORK/fake.log" "$WORK/fake3.log" 2>/dev/null | tail -1 | cut -d' ' -f4)"
    launch --connect "127.0.0.1:$PORT" --quit-after 16
    wait_app
    line="$(mac_failed_line)"
    case "$line" in
        "session failed: pin-mismatch")
            ok "TLS3 rotated phone cert refused (pin-mismatch)" ;;
        *)
            bad "TLS3 expected session failed: pin-mismatch, got: ${line:-nothing}" ;;
    esac
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && bad "TLS3 authenticated with a rotated phone" || ok "TLS3 no auth against the rotated phone"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "TLS3 pairing traffic hit the rotated phone" \
        || ok "TLS3 no pairing traffic under a stale pin"
    [ -f "$HOME/Library/Application Support/Contigua-$PROFILE/pins.json" ] \
        && ok "TLS3 the pin record survived the refusal (re-pair keeps it, §7)" \
        || bad "TLS3 the pin record vanished on a refused session"
    stop_app
    stop_fakephone
    sleep 1
    # the person's re-pair step (§7): drop the phone from My Devices and pair
    # again (--reset-pairing clears the Mac's pin + mirror; the phone's own pin
    # of the Mac is untouched and the reconnect lands pinless: the rotated
    # phone's cert becomes the stored pin on welcome).
    FAKE_ARGS="--tls-identity $WORK/rotated-phone.identity" start_fake || return 1
    launch --reset-pairing --connect "127.0.0.1:$PORT" --quit-after 18
    rotated_pinned() {
        events_have '"state":"auth_ok"' && [ -n "$rotated_fp" ] && grep -q "\"phoneFingerprintHex\":\"$rotated_fp\"" \
            "$HOME/Library/Application Support/Contigua-$PROFILE/pins.json" 2>/dev/null
    }
    await_app 18 rotated_pinned
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && ok "TLS3 the re-pair reconnect authenticated" \
        || bad "TLS3 the re-pair never reconnected"
    if [ -n "$rotated_fp" ] && grep -q "\"phoneFingerprintHex\":\"$rotated_fp\"" \
            "$HOME/Library/Application Support/Contigua-$PROFILE/pins.json" 2>/dev/null; then
        ok "TLS3 the rotated phone's fingerprint is the stored pin now"
    else
        bad "TLS3 the pin store does not hold the rotated phone's fingerprint"
    fi
    stop_app
    stop_fakephone
    sleep 1

    # (2) a v1 phone: `version`, then nothing (the v1 path is gone). A clean
    # slate: the row above left the Mac pinned to the rotated phone.
    clean
    FAKE_ARGS="--legacy-phone" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 14
    wait_app
    line="$(mac_failed_line)"
    case "$line" in
        "session failed: version")
            ok "TLS2 a v1 phone is refused with the version reason" ;;
        *) bad "TLS2 expected session failed: version, got: ${line:-nothing}" ;;
    esac
    stop_app
    stop_fakephone
    sleep 1

    # (4) the MAC's cert rotated: the phone refuses the reconnect with bad_pin
    # ("This Mac's certificate changed; pair again") — the design's refusal
    # row; the un-blocked re-pair (phone-side purge) is out of the matrix.
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 20
    await_app 20 events_have '"state":"auth_ok"'
    grep -q '"state":"paired"' "$WORK/events.jsonl" \
        && ok "TLS4 paired before the Mac rotation" || bad "TLS4 never paired"
    stop_app
    sleep 1
    # The phone holds the old session's slot through its 30 s path grace
    # (PATH-6), so the next connection would be answered `busy`, not judged on
    # the rotated certificate. A restarted phone frees the slot and keeps the
    # pin in state.json, which is what this row is about.
    stop_fakephone
    wait_until 5 no_fakephone
    start_fake || return 1
    "$FAKE_PY" - "$WORK/macrot.identity" "$HOME/Library/Application Support/Contigua-$PROFILE/identity.json" <<'PY'
import json, os, subprocess, sys
identity_dir, identity_file = sys.argv[1], sys.argv[2]
os.makedirs(identity_dir, exist_ok=True)
key = os.path.join(identity_dir, "key.pem")
cert = os.path.join(identity_dir, "cert.pem")
subprocess.run(["/usr/bin/openssl", "ecparam", "-name", "prime256v1", "-genkey",
                "-noout", "-out", key], check=True,
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
subprocess.run(["/usr/bin/openssl", "req", "-new", "-x509", "-key", key, "-days", "366",
                "-subj", "/CN=Contigua rotated", "-out", cert], check=True,
               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
os.chmod(key, 0o600)
der = subprocess.run(["/usr/bin/openssl", "pkcs8", "-topk8", "-nocrypt", "-in", key],
                     check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode()
pem = subprocess.run(["/usr/bin/openssl", "x509", "-in", cert],
                     check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode()
with open(identity_file) as fp:
    identity = json.load(fp)
# The stored shapes are FULL PEM text (CryptoKit's pemRepresentation), key first
# written 0600 by the atomic save below; keep the §3 fields exactly.
identity["certPem"] = pem
identity["keyP8"] = der
tmp = identity_file + ".tmp"
with open(tmp, "w") as fp:
    json.dump(identity, fp)
os.chmod(tmp, 0o600)
os.replace(tmp, identity_file)
PY
    : > "$WORK/events.jsonl"
    launch --quit-after 16
    wait_app
    line="$(mac_failed_line)"
    case "$line" in
        "session failed: bad_pin")
            ok "TLS4 rotated Mac cert refused by the phone (bad_pin)" ;;
        *) bad "TLS4 expected session failed: bad_pin, got: ${line:-nothing}" ;;
    esac
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && bad "TLS4 authenticated with a rotated Mac cert" || ok "TLS4 no auth with the rotated Mac cert"
    stop_app
    stop_fakephone

    # (8) log hygiene: no key material, no exporter bytes, no secrets in any
    # log this run produced (R3 hygiene; hashes and fingerprints are allowed).
    if grep -IHnE 'BEGIN [A-Z ]*PRIVATE|-----BEGIN CERTIFICATE|EXPORTER_SECRET|exportKeyingMaterial|contigua-memory-only' "$WORK/app.log" "$WORK/fake.log" "$WORK/fake.err" "$WORK/events.jsonl" 2>/dev/null | grep -q .; then
        bad "TLS8 key material in a log"
    else
        ok "TLS8 no key material, exporter bytes or secrets in any log"
    fi
    stop_fakephone
    wait_until 5 no_fakephone
}

# --- C10: direct reconnect to a dozing phone (no mDNS) ---------------------

# check_direct — pair over --connect, then restart the app with no discovery
# at all: it must reconnect through the remembered IPv4 address. A different
# device id behind the same address must be refused and the address dropped.
check_direct() {
    clean
    # Phase A: pair; `welcome` stores the pin (pins.json) + address (prefs).
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 16
    address_cached() { defaults read "$DEFAULTS_SUITE" cachedAddresses 2>/dev/null | grep -qF "127.0.0.1:$PORT"; }
    await_app 16 eval 'events_have "\"state\":\"paired\"" && address_cached'
    grep -q '"state":"paired"' "$WORK/events.jsonl" \
        && ok "C10a paired" || bad "C10a first launch did not pair"
    local cached
    cached="$(defaults read "$DEFAULTS_SUITE" cachedAddresses 2>/dev/null || true)"
    case "$cached" in
        *127.0.0.1:$PORT*) ok "C10a cached address stored ($cached)" ;;
        *) bad "C10a no cached address: $cached" ;;
    esac
    stop_fakephone
    sleep 1

    # Phase B: same phone, same port, no mDNS, app launched without --connect.
    : > "$WORK/events.jsonl"
    start_fake || return 1
    launch --quit-after 20
    await_app 20 events_have '"state":"auth_ok"'
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && ok "C10b reconnected through the cached address (auth_ok)" \
        || bad "C10b no auth_ok via the cached address"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "C10b paired again instead of using the stored pin" \
        || ok "C10b used the stored pin"
    stop_fakephone
    sleep 1

    # Phase C: a different phone (its own TLS identity) now answers on
    # that address: the Mac's pin check refuses the TLS handshake before
    # any pairing traffic (v2 keeps C10's device-id rule as a pin mismatch).
    : > "$WORK/events.jsonl"
    rm -f "$WORK/state-other.json"
    start_fake "$WORK/state-other.json" || return 1
    launch --quit-after 16
    wait_app
    mac_pin_refusal() {
        log show --last 4m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -qF 'session failed: pin-mismatch'
    }
    wait_until 20 mac_pin_refusal \
        && ok "C10c refused the different phone at TLS verify (pin-mismatch)" \
        || bad "C10c the session did not fail with pin-mismatch"
    grep -q '"state":"auth_ok"' "$WORK/events.jsonl" \
        && bad "C10c authenticated against a different phone" \
        || ok "C10c refused the different phone (no auth_ok)"
    grep -q '"t":"pair.request"' "$WORK/events.jsonl" \
        && bad "C10c tried to pair with a foreign phone" \
        || ok "C10c sent no pairing traffic to the foreign phone"
    cached="$(defaults read "$DEFAULTS_SUITE" cachedAddresses 2>/dev/null || true)"
    case "$cached" in
        *127.0.0.1:$PORT*) bad "C10c cached address kept after the mismatch" ;;
        *) ok "C10c cached address dropped after the mismatch" ;;
    esac
    stop_fakephone
}
