# shellcheck shell=bash
# e2e/deck.sh — the Deck: deckstart, deckrail and deck.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- DECK: the app grid's icon kinds ---------------------------------------
icons_kind() { grep '"ev":"icon"' "$WORK/events.jsonl" 2>/dev/null | grep -c "$1" || true; }

have_layered_icons() { [ "$(icons_kind '"layers":true')" -ge 4 ]; }
have_flat_icons() { [ "$(icons_kind '"layers":false')" -ge 5 ]; }

# The icon size the grid last drew (--debug-deck-grid's geometry line), for
# DECK-6's stored-value steps.
deck_stored_zoom() {
    python3 - "$WORK/deck-grid.jsonl" <<'PY'
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
blocks = [line for line in lines if "cap" in line]
print(blocks[-1]["zoom"] if blocks else "")
PY
}

# A fresh profile's Deck is the default, 125 % (DECK-6).
deck_at_the_default_zoom() { [ "$(deck_stored_zoom)" = "1.25" ]; }

# check_deck — the grid gets both kinds of icon the phone can send: fakephone
# answers fg/bg layers for every 3rd app and a flat PNG for the rest. The Deck
# shows both without errors and the grid is captured for the human (glass is
# judged by eye in .work/glass/; this check only asserts the wire and the
# log say both kinds arrived).
# --- The Deck as a start page (ISS-74, DECK-26…DECK-31) ---------------------
#
# The person's correction is the assertion: every section sits on All Apps'
# columns, and its header starts at the grid's leading edge, at four widths.
# The drawn frames come from the layout pass (--debug-deck-sections), not from
# the model. Pins are seeded through the Pin item's own controller call (a quiet
# run cannot click a context menu) and must survive a relaunch; the light and
# dark shots are the visual record for the reviewer.
check_deckstart() {
    clean
    local sections="$WORK/deck-sections.jsonl" shots="$SHOTS/deckstart"
    # Eight pins, none of them in the three open windows: the ⌘4 proof below
    # needs the first pin to open a new window, not raise one.
    local -a pins=(com.spotify.music com.android.camera2 com.google.android.gm com.android.dialer
                   com.google.android.apps.messaging com.google.android.apps.maps
                   com.android.vending org.telegram.messenger)
    local pinned_order
    pinned_order="$(IFS=,; echo "${pins[*]}")"
    mkdir -p "$shots" "$WORK-control"

    FAKE_ARGS="--demo-apps 40 --rail-letters" start_fake || return 1
    FAKE_ARGS=""

    deckstart_launch() {  # deckstart_launch LIGHT|DARK KINDS
        [ -n "${APP_PID:-}" ] && kill -0 "$APP_PID" 2>/dev/null && stop_app
        sleep 1
        launch --debug-control "$WORK-control" --connect "127.0.0.1:$PORT" \
            --debug-deck-sections "$sections" --appearance "$1" \
            --open com.android.settings,com.android.chrome,com.whatsapp --quit-after 600
        wait_until 30 events_have '"t":"apps.list"' || bad "DECKSTART $1 no apps.list"
        wait_until 30 python3 "$MACOS/scripts/deckstart-sections.py" "$sections" \
            kinds "$2" >/dev/null 2>&1 \
            && ok "DECKSTART $1 the page reads $2" \
            || bad "DECKSTART $1 the page's sections are not $2 ($(python3 "$MACOS/scripts/deckstart-sections.py" "$sections" kinds "$2" 2>&1))"
        sleep 2
    }
    shot_deck() {  # shot_deck NAME
        local id
        id="$(await_window '$4 >= 600')" \
            && screencapture -x -l"$id" "$shots/$1.png" >/dev/null 2>&1 \
            && say "shot: $shots/$1.png" \
            || bad "DECKSTART no Deck window for $1"
    }
    section_check() {  # section_check WIDTH
        control deck-size "$1" 700 >/dev/null || bad "DECKSTART deck-size $1: $CONTROL_REPLY"
        sleep 1.2
        if python3 "$MACOS/scripts/deckstart-sections.py" "$sections" aligned "$1"; then
            ok "[DECK-26] at $1 pt every section is on All Apps' columns, its header at the grid's edge"
        else
            bad "[DECK-26] at $1 pt the sections are not aligned ($(python3 "$MACOS/scripts/deckstart-sections.py" "$sections" aligned "$1" 2>&1))"
        fi
    }

    deckstart_launch light "open:3,all:*"
    # The Open section follows the windows, front first (DECK-27).
    if python3 "$MACOS/scripts/deckstart-sections.py" "$sections" order open \
        "com.whatsapp,com.android.chrome,com.android.settings"; then
        ok "[DECK-27] Open on this Mac lists the three windows front first"
    else
        bad "[DECK-27] Open on this Mac is not the open windows ($(python3 "$MACOS/scripts/deckstart-sections.py" "$sections" order open "com.whatsapp,com.android.chrome,com.android.settings" 2>&1))"
    fi

    local n
    for n in "${pins[@]}"; do
        control deckpin "$n" || bad "DECKSTART deckpin $n: $CONTROL_REPLY"
    done
    wait_until 10 python3 "$MACOS/scripts/deckstart-sections.py" "$sections" order pinned "$pinned_order" >/dev/null 2>&1 \
        && ok "[DECK-28] the eight pins sit in pin order" \
        || bad "[DECK-28] the Pinned row is not the pin order ($(python3 "$MACOS/scripts/deckstart-sections.py" "$sections" order pinned "$pinned_order" 2>&1))"
    # The ninth pin: the item is disabled; the action refuses it too.
    if control deckpin com.google.android.youtube; then
        bad "[DECK-28] a ninth pin was taken"
    else
        ok "[DECK-28] the ninth pin is refused ($CONTROL_REPLY)"
    fi
    wait_until 10 python3 "$MACOS/scripts/deckstart-sections.py" "$sections" order pinned "$pinned_order" >/dev/null 2>&1 \
        && ok "[DECK-28] the refused ninth pin left the eight in order" \
        || bad "[DECK-28] the refused ninth pin changed the row"

    # The windows step back so the page is the shot; they are still windows on
    # this Mac, so the row keeps its three (DECK-27).
    control open --minimize-stream 1:0 --minimize-stream 2:0 --minimize-stream 3:0 >/dev/null \
        || bad "DECKSTART minimize the open windows: $CONTROL_REPLY"
    sleep 1.5

    control deck-size 1000 700 >/dev/null || bad "DECKSTART deck-size 1000: $CONTROL_REPLY"
    sleep 1.2
    shot_deck "deckstart-1000-light"
    control deck-size 760 600 >/dev/null || bad "DECKSTART deck-size 760 (light): $CONTROL_REPLY"
    sleep 1
    shot_deck "deckstart-760-light"
    control deck-size 640 600 >/dev/null || bad "DECKSTART deck-size 640 (light): $CONTROL_REPLY"
    sleep 1
    shot_deck "deckstart-640-light"
    section_check 760
    section_check 1000
    section_check 1200
    section_check 1600
    control deck-size 1000 700 >/dev/null || bad "DECKSTART deck-size 1000 (restore): $CONTROL_REPLY"

    # A search collapses the page to its results, as today (DECK-26).
    control deckquery cam >/dev/null || bad "DECKSTART deckquery cam: $CONTROL_REPLY"
    wait_until 10 python3 "$MACOS/scripts/deckstart-sections.py" "$sections" search >/dev/null 2>&1 \
        && ok "[DECK-26] while searching the sections collapse to the results alone" \
        || bad "[DECK-26] the sections stayed while searching ($(python3 "$MACOS/scripts/deckstart-sections.py" "$sections" search 2>&1))"
    control deckquery "" >/dev/null || bad "DECKSTART deckquery clear: $CONTROL_REPLY"
    sleep 1

    # The pins are this Mac's: a relaunch reads the same eight in order (DECK-28).
    deckstart_launch dark "open:3,pinned:8,all:*"
    # The windows step back so the page is the shot (the same step the light
    # pass takes; a launch-time --minimize-stream still caught stream 1).
    control open --minimize-stream 1:0 --minimize-stream 2:0 --minimize-stream 3:0 >/dev/null \
        || bad "DECKSTART minimize the open windows (dark): $CONTROL_REPLY"
    sleep 1.5
    shot_deck "deckstart-1000-dark"
    control deck-size 760 600 >/dev/null || bad "DECKSTART deck-size 760: $CONTROL_REPLY"
    sleep 1
    shot_deck "deckstart-760-dark"

    # [DECK-29] ⌘1–⌘9 open the first nine visible tiles, sections included:
    # ⌘1 raises the first open window (no second window.open), ⌘4 opens the
    # first pin (a new window.open for it).
    control deckfocus grid >/dev/null || bad "DECKSTART deckfocus: $CONTROL_REPLY"
    local opens_before wins_before
    opens_before="$(count_events '"t":"window.open"' | head -1)"
    wins_before="$(windows | wc -l | tr -d ' ')"
    control key cmd+1 || bad "DECKSTART key cmd+1: $CONTROL_REPLY"
    # The raise brings the window back from the Dock: a minimised window is not
    # in the CGWindow list, so the count grows with no window.open sent.
    if wait_until 8 eval '[ "$(windows | wc -l | tr -d " ")" -gt '"$wins_before"' ]'; then
        ok "[DECK-29] ⌘1 raised the first open tile (its window is up again)"
    else
        bad "[DECK-29] ⌘1 raised nothing"
    fi
    [ "$(count_events '"t":"window.open"' | head -1)" = "$opens_before" ] \
        && ok "[DECK-29] the raise sent no second window.open" \
        || bad "[DECK-29] ⌘1 opened a second window"
    # The raise made the stream window key; the Deck takes the keys again.
    control deckfocus grid >/dev/null || bad "DECKSTART deckfocus (⌘4): $CONTROL_REPLY"
    control key cmd+4 || bad "DECKSTART key cmd+4: $CONTROL_REPLY"
    if wait_until 15 [ "$(count_events '"t":"window.open"' | head -1)" -gt "$opens_before" ]; then
        if grep '"t":"window.open"' "$WORK/events.jsonl" | tail -1 | grep -qF 'com.spotify.music'; then
            ok "[DECK-29] ⌘4 opened the first pinned tile"
        else
            bad "[DECK-29] ⌘4 opened $(grep '"t":"window.open"' "$WORK/events.jsonl" | tail -1)"
        fi
    else
        bad "[DECK-29] ⌘4 opened nothing"
    fi
    control open --close-stream 4:0 >/dev/null 2>&1 || true
    sleep 2

    # [DECK-31] Offline dims the whole page as one: the chip says Offline, the
    # page under it is one dimmed layer (the shot is the record).
    stop_fakephone
    control deckpanel >/dev/null || bad "DECKSTART deckpanel (offline): $CONTROL_REPLY"
    deck_offline() {
        control paneldump deck "$WORK/deckstart-panel.json" >/dev/null 2>&1 || return 1
        python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("status") == "Offline" else 1)' \
            "$WORK/deckstart-panel.json"
    }
    if wait_until 60 deck_offline; then
        ok "[DECK-31] the deck says Offline when the phone is away"
        control deckpanelclose >/dev/null
        sleep 1
        shot_deck "deckstart-offline-dark"
    else
        bad "[DECK-31] the deck never said Offline ($(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status"))' "$WORK/deckstart-panel.json" 2>/dev/null))"
    fi
    stop_app
    stop_fakephone
}

# The DECK-7 rail on its own, for the VM: the deck check's setup plus the rail
# steps only (DECK-4/5/19/20 assume a screen bigger than the 1024x768 guest).
# railpress_shots — the ISS-94 visual record on the run's own (quiet, virtual)
# display: the press and the click's linger at 760 and 1000 wide, light and
# dark. PD_RAILPRESS_SHOT_TAG names the build (feat/main); PD_RAILPRESS_SHOT_MODE
# hover captures main's hover-driven emphasis instead (it has no press state).
# The shots go to $ROOT/.work/railpress/shots/ (gitignored) and are judged by eye.
railpress_shots() {
    local out="$ROOT/.work/railpress/shots"
    local tag="${PD_RAILPRESS_SHOT_TAG:-feat}"
    local mode="${PD_RAILPRESS_SHOT_MODE:-press}"
    mkdir -p "$out"
    # The shared app is still running after `stop_app` (it only resets it), and
    # a second instance would exit at once. End it and its phone, then serve
    # the shots from a fresh phone with the same state and identity.
    end_shared
    FAKE_ARGS="--demo-apps 60 --rail-letters" start_fake || return 1
    FAKE_ARGS=""
    local appearance width id grid since state
    probe_state() {
        python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("state", ""))' "$1"
    }
    # railshot_settle SINCE GRID — a new `picked` accent line: the pick's jump
    # reached its landing. The shot is read only after this.
    railshot_settle() {
        local tries=60
        while [ "$tries" -gt 0 ]; do
            if tail -n "+$(( $1 + 1 ))" "$2" 2>/dev/null \
                | grep -q '"railAccent".*"state":"picked"'; then
                return 0
            fi
            sleep 0.1
            tries=$((tries - 1))
        done
        return 1
    }
    shot_probe() {  # shot_probe NAME — the machine's state at the shot's moment
        control deckrailemph "$out/$1.json" \
            || { bad "RAILSHOTS $1: deckrailemph: $CONTROL_REPLY"; return 1; }
        say "RAILSHOTS $1: state $(probe_state "$out/$1.json")"
    }
    for appearance in light dark; do
        for width in 760 1000; do
            rm -rf "$WORK-control"
            mkdir -p "$WORK-control"
            grid="$WORK/rail-shots-$appearance-$width.jsonl"
            launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
                --debug-control "$WORK-control" --debug-deck-grid "$grid" \
                --debug-deck-emphasis --debug-motion full --quit-after 150
            if ! wait_until 40 events_have '"t":"apps.list"'; then
                bad "RAILSHOTS $appearance $width: no apps.list"
                stop_app
                continue
            fi
            # Wait for the phone's own rendered icons, never a placeholder or
            # a cover: the grid dump says when a cell's icon landed.
            if ! wait_until 40 grep -q '"icon":"rendered"' "$grid"; then
                bad "RAILSHOTS $appearance $width: no rendered icons"
                stop_app
                continue
            fi
            control deck-size "$width" 600 || bad "RAILSHOTS deck-size $width: $CONTROL_REPLY"
            sleep 2
            id="$(await_window "\$4 >= $((width - 1)) && \$4 <= $((width + 1))")" \
                || { bad "RAILSHOTS no Deck window at $width"; stop_app; continue; }
            if [ "$mode" = "hover" ]; then
                # Main's emphasis is hover-driven and it has no click verb:
                # scroll to C with the old `deck-rail` (the same landing the
                # branch's press reaches), then hover it.
                since="$(wc -l < "$grid" | tr -d ' ')"
                control deck-rail C || bad "RAILSHOTS deck-rail C (main): $CONTROL_REPLY"
                railshot_settle "$since" "$grid" || bad "RAILSHOTS main C jump never settled"
                control deckrailenter C || bad "RAILSHOTS enter C: $CONTROL_REPLY"
                sleep 0.8
                shot_probe "hover-$tag-$appearance-$width"
                screencapture -x -o -l"$id" "$out/hover-$tag-$appearance-$width.png" \
                    && say "shot: $out/hover-$tag-$appearance-$width.png"
                control deckrailleave
            else
                since="$(wc -l < "$grid" | tr -d ' ')"
                control deckrailpress C || bad "RAILSHOTS press C: $CONTROL_REPLY"
                railshot_settle "$since" "$grid" || bad "RAILSHOTS the C jump never settled"
                sleep 0.2
                shot_probe "pressed-$tag-$appearance-$width"
                state="$(probe_state "$out/pressed-$tag-$appearance-$width.json")"
                [ "$state" = "pressed" ] \
                    || bad "RAILSHOTS pressed-$tag-$appearance-$width: the machine is $state, not pressed"
                screencapture -x -o -l"$id" "$out/pressed-$tag-$appearance-$width.png" \
                    && say "shot: $out/pressed-$tag-$appearance-$width.png"
                control deckrailup C || bad "RAILSHOTS up C: $CONTROL_REPLY"
                sleep 0.2
                control deckrailclick C 80 || bad "RAILSHOTS click C: $CONTROL_REPLY"
                sleep 0.15
                shot_probe "linger-$tag-$appearance-$width"
                state="$(probe_state "$out/linger-$tag-$appearance-$width.json")"
                [ "$state" = "lingering" ] \
                    || bad "RAILSHOTS linger-$tag-$appearance-$width: the machine is $state, not lingering"
                screencapture -x -o -l"$id" "$out/linger-$tag-$appearance-$width.png" \
                    && say "shot: $out/linger-$tag-$appearance-$width.png"
            fi
            sleep 0.3
            stop_app
        done
    done
}

# Quiet, the positions are forced (deckrailenter / deckrailmove) and the same
# shots are what proves rail-glyph.py before the boot; visible, the real pointer
# comes onto the rail at M, sideways there, down to Z and #, and out again,
# dark and then light.
check_deckrail() {
    clean
    # The host proof of the on-screen move: start from a stored frame whose rail
    # stands past the virtual display's right edge (as the VM's restored frame
    # did). PD_DECKRAIL_NO_MOVE=1 then shows gate A failing before the move.
    if [ -n "${PD_DECKRAIL_START_FRAME:-}" ]; then
        defaults write "$DEFAULTS_SUITE" deck.windowFrame "$PD_DECKRAIL_START_FRAME"
    fi
    FAKE_ARGS="--demo-apps 60 --rail-letters" start_fake || return 1
    FAKE_ARGS=""
    # The VM guest keeps its own Reduce Motion; the test hook makes the app's
    # effective setting full so the fisheye (the proof) works here.
    launch_shared --connect "127.0.0.1:$PORT" --debug-deck-grid "$WORK/deck-grid.jsonl" \
        --debug-deck-emphasis --debug-motion full
    wait_until 30 events_have '"t":"apps.list"' \
        && ok "DECKRAIL the app list was requested" || bad "DECKRAIL no apps.list"
    wait_until 30 grep -q '"count":' "$WORK/deck-grid.jsonl" \
        && ok "DECKRAIL the grid drew its cells" || bad "DECKRAIL no grid dump"
    # A stored frame cannot put the rail off-screen (placement rejects one that
    # leaves the screen); moving the window first and then growing it can, as
    # the guest's restored small frame did. PD_DECKRAIL_NO_MOVE=1 then shows
    # gate A failing before the move is allowed.
    if [ -n "${PD_DECKRAIL_START_X:-}" ]; then
        control deck-move "$PD_DECKRAIL_START_X" 150 || bad "DECKRAIL deck-move (start): $CONTROL_REPLY"
        sleep 1
    fi
    control deck-size 1000 625 || bad "DECKRAIL deck-size 1000 625: $CONTROL_REPLY"
    sleep 1
    # The host proof that the on-screen move works: start with the window's rail
    # past the virtual display's right edge (PD_DECKRAIL_START_X), and
    # PD_DECKRAIL_NO_MOVE=1 shows gate A failing before the move.

    local railshots="$WORK/deck-rail-shots"
    mkdir -p "$railshots"
    shot_rail() {
        local id
        id="$(await_window '$4 >= 600')" \
            && screencapture -x -l"$id" "$railshots/$1" >/dev/null 2>&1 \
            && say "shot: $railshots/$1" \
            || bad "DECKRAIL no Deck window for $1"
    }
    local dx px py mcentre ncentre ax ay aw wx wy sx sy scale since settle
    local deadx glyphx jy winw edgex hitrect railhit_top railhit_bottom fx fy fw fh pitch
    if [ "$VISIBLE" = 1 ]; then
        # Park the real pointer outside the Deck before any forced step.
        cg_input moveat --x 5 --y 5
        sleep 0.5
    fi
    shot_rail rail-rest.png
    # The rest geometry: the rail's top-left (window and screen points, and the
    # backing scale) and its slots, so a visible run places the pointer on the
    # drawn slot's centre instead of guessing rows.
    if control deckrailanchor "$railshots/anchor.pt" && read -r wx wy sx sy scale < "$railshots/anchor.pt"; then
        ok "DECKRAIL the rail is at window ($wx,$wy), screen ($sx,$sy), scale $scale"
        # A restored frame can put the rail past the screen's right edge (the
        # guest is 1024 pt wide) and a real pointer cannot reach off-screen:
        # bring the window back inside, then read its place again.
        if control screens "$railshots/screens.txt"; then
            python3 - "$railshots/screens.txt" "$sx" "$sy" "$scale" > "$railshots/move.txt" <<'PY'
import re, sys
lines = open(sys.argv[1]).read().splitlines()
sx, sy, scale = float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
rail_width = 26
deck = None
screens = []
for line in lines:
    match = re.match(r"deck=(-?[0-9]+),(-?[0-9]+)-([0-9]+)x([0-9]+)", line)
    if match:
        deck = tuple(float(match.group(i)) for i in range(1, 5))
    match = re.match(r"screen \d+ frame=(-?[0-9.]+),(-?[0-9.]+)-([0-9.]+)x([0-9.]+)"
                     r" visible=(-?[0-9.]+),(-?[0-9.]+)-([0-9.]+)x([0-9.]+)", line)
    if match:
        screens.append(tuple(float(match.group(i)) for i in range(1, 9)))
if not deck or not screens:
    print(0, 0); sys.exit(0)
def overlap(screen):
    x, y, w, h = screen[:4]
    return max(0, min(x + w, deck[0] + deck[2]) - max(x, deck[0])) \
        * max(0, min(y + h, deck[1] + deck[3]) - max(y, deck[1]))
vx, vy, vw, vh = max(screens, key=overlap)[4:]
# The rail's column must sit on the visible frame; move the window sideways,
# never vertically (the window's height already fits or it is the guest's).
if sx + rail_width > vx + vw - 2:
    target = vx + vw - 2 - rail_width
    print(int(round(deck[0] + (target - sx))), int(round(deck[1])))
elif sx < vx:
    print(int(round(deck[0] + (vx - sx))), int(round(deck[1])))
else:
    print(0, 0)
PY
            read -r movex movey < "$railshots/move.txt"
            if [ "${movex:-0}" != 0 ] || [ "${movey:-0}" != 0 ]; then
                if [ "${PD_DECKRAIL_NO_MOVE:-0}" = 1 ]; then
                    say "DECKRAIL not moving the window (PD_DECKRAIL_NO_MOVE=1)"
                    movex=0
                fi
            fi
            if [ "${movex:-0}" != 0 ] || [ "${movey:-0}" != 0 ]; then
                control deck-move "$movex" "$movey" || bad "DECKRAIL deck-move: $CONTROL_REPLY"
                sleep 1
                control deckrailanchor "$railshots/anchor.pt" \
                    && read -r wx wy sx sy scale < "$railshots/anchor.pt"
                ok "DECKRAIL moved the window in: the rail is now at screen ($sx,$sy)"
            fi
        fi
    else
        bad "DECKRAIL deckrailanchor: $CONTROL_REPLY"
    fi
    if control deckrailslots "$railshots/rest.json"; then
        mcentre="$(python3 - "$railshots/rest.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
m = [s for s in d["slots"] if s["first"] == 12][0]
print((m["y"] + m["height"] / 2) if d["state"] == "away" else (m["glyphTop"] + m["glyphBottom"]) / 2)
PY
)"
        local railheight
        railheight="$(python3 -c "import json;print(json.load(open('$railshots/rest.json'))['railHeight'])")"
        ok "DECKRAIL the rail is $(printf '%.1f' "$railheight") pt tall, M's centre $(printf '%.1f' "$mcentre") pt down"
    else
        bad "DECKRAIL deckrailslots (rest): $CONTROL_REPLY"
    fi
    # Gate A: the rail must stand wholly inside the screen's visible frame. The
    # real pointer cannot reach a rail past the edge, and a forced position then
    # draws a tag at rest that reads as a magnified letter.
    local onscreen=1
    if control screens "$railshots/screens.txt"; then
        if ! python3 - "$railshots/screens.txt" "$sx" "$sy" "$scale" "$railheight" > "$railshots/onscreen.txt" 2>&1 <<'PY'
import re, sys
lines = open(sys.argv[1]).read().splitlines()
sx, sy, scale, railh = (float(sys.argv[i]) for i in range(2, 6))
rail_width = 26
deck = None
screens = []
for line in lines:
    match = re.match(r"deck=(-?[0-9]+),(-?[0-9]+)-([0-9]+)x([0-9]+)", line)
    if match:
        deck = tuple(float(match.group(i)) for i in range(1, 5))
    match = re.match(r"screen \d+ frame=(-?[0-9.]+),(-?[0-9.]+)-([0-9.]+)x([0-9.]+)"
                     r" visible=(-?[0-9.]+),(-?[0-9.]+)-([0-9.]+)x([0-9.]+)", line)
    if match:
        screens.append(tuple(float(match.group(i)) for i in range(1, 9)))
if not deck or not screens:
    print("no screens report"); sys.exit(1)
def overlap(screen):
    x, y, w, h = screen[:4]
    return max(0, min(x + w, deck[0] + deck[2]) - max(x, deck[0])) \
        * max(0, min(y + h, deck[1] + deck[3]) - max(y, deck[1]))
vx, vy, vw, vh = max(screens, key=overlap)[4:]
# The rail's point is in Quartz space (top-left origin of the main screen); the
# screens report is AppKit space (bottom-left). They agree only for a screen
# whose top is the main screen's top, so convert: a closed lid or a display
# arranged above or below moved the run's display and failed this gate.
main_h = next(s for s in screens if s[0] == 0 and s[1] == 0)[3]
bottom = main_h - sy - railh
inside = sx >= vx and bottom >= vy and sx + rail_width <= vx + vw and main_h - sy <= vy + vh
print("rail x %.0f..%.0f y %.0f..%.0f on the visible frame x %.0f..%.0f y %.0f..%.0f"
      % (sx, sx + rail_width, bottom, bottom + railh, vx, vx + vw, vy, vy + vh))
sys.exit(0 if inside else 1)
PY
        then
            onscreen=0
            bad "DECKRAIL gate A: the rail is not wholly on the screen ($(cat "$railshots/onscreen.txt"))"
        else
            ok "DECKRAIL gate A: the rail is wholly on the screen ($(cat "$railshots/onscreen.txt"))"
        fi
    else
        onscreen=0
        bad "DECKRAIL gate A: no screens report ($CONTROL_REPLY)"
    fi
    # Gate B: effective Reduce Motion off (its plain tint would read as a tag).
    if python3 "$MACOS/scripts/deck-rail-slots.py" "$railshots/rest.json" motion-off > "$WORK/rail-motion.txt" 2>&1; then
        ok "DECKRAIL gate B: effective Reduce Motion is off ($(cat "$WORK/rail-motion.txt"))"
    else
        onscreen=0
        bad "DECKRAIL gate B: effective Reduce Motion is on (--debug-motion full did not reach the app)"
    fi
    if [ "$onscreen" = 1 ]; then
        # Gate C: the forced enter at M gives the pure layout (equal gaps, the
        # slot under the pointer at the centre, M's tag), with the real pointer
        # parked off the window (a visible run).
        if [ "$VISIBLE" = 1 ]; then cg_input moveat --x 5 --y 5; sleep 0.5; fi
        control deckrailleave
        sleep 0.3
        control deckrailenter M || bad "DECKRAIL gate C: deckrailenter M: $CONTROL_REPLY"
        sleep 0.4
        if control deckrailslots "$WORK/rail-gate.json" \
            && python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-gate.json" gaps >/dev/null \
            && python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-gate.json" centre >/dev/null \
            && python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-gate.json" tag:M >/dev/null; then
            ok "DECKRAIL gate C: the forced enter at M gives the pure layout"
        else
            onscreen=0
            bad "DECKRAIL gate C: the forced enter at M does not match the pure layout"
        fi
        # Gate D: the forced M shot is 2.2x the rest shot's M (+/-15%).
        shot_rail rail-forced-m.png
        python3 "$MACOS/scripts/rail-glyph.py" "$railshots/rail-forced-m.png" 1000 625 "$scale" "$wx" > "$railshots/forced.txt" 2>&1
        python3 "$MACOS/scripts/rail-glyph.py" "$railshots/rail-rest.png" 1000 625 "$scale" "$wx" > "$railshots/rest-glyph.txt" 2>&1
        local forced rest_peak
        forced="$(sed -n 's/^peak //p' "$railshots/forced.txt")"
        rest_peak="$(sed -n 's/^peak //p' "$railshots/rest-glyph.txt")"
        if [ -n "$forced" ] && [ -n "$rest_peak" ] \
            && python3 -c "import sys; f=float('$forced'); r=float('$rest_peak'); sys.exit(0 if r > 0 and abs(f/r - 2.2) <= 2.2*0.15 else 1)"; then
            ok "DECKRAIL gate D: the forced M is $(python3 -c "print(round(float('$forced')/float('$rest_peak'),2))") x the rest"
        else
            onscreen=0
            bad "DECKRAIL gate D: the forced M shot is not 2.2x the rest (forced '$forced', rest '$rest_peak')"
        fi
        control deckrailleave
        sleep 0.3
    fi
    # M's, Z's and #'s drawn centres at rest: where a visible run puts the
    # pointer, and the rows a move names in a quiet one.
    local zcentre hcentre
    if control deckrailslots "$railshots/rest.json"; then
        read -r zcentre hcentre < <(python3 - "$railshots/rest.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
by_index = {s["first"]: s for s in d["slots"]}
def centre(index):
    s = by_index[index]
    return (s["glyphTop"] + s["glyphBottom"]) / 2
print(centre(25), centre(26))
PY
)
    else
        bad "DECKRAIL deckrailslots (rest, centres): $CONTROL_REPLY"
    fi
    if [ "$onscreen" = 1 ]; then
        # The enter set, in order: enter at M, sideways at M (visible only: the
        # scale never depends on x), down to Z and #, out to the left. Each step
        # reads the drawn slots, so the frozen ends are checked on the way.
        # Enter at M: the real pointer moves onto the rail, or the quiet run
        # forces the same event; then the drawn state must say M. A shot is a
        # record, never the proof.
        deckrail_enter_m() {
            if [ "$VISIBLE" = 1 ]; then
                cg_input moveat --x "$(python3 -c "print(round($sx + 13))")" \
                    --y "$(python3 -c "print(round($sy + $mcentre))")"
                sleep 0.8
            else
                control deckrailenter M || bad "DECKRAIL deckrailenter M: $CONTROL_REPLY"
                sleep 0.5
            fi
        }
        deckrail_check_m() {
            local file="$1" label="$2"
            if control deckrailslots "$file"; then
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" centre \
                    && ok "[DECK-7] $label: the drawn M is under the pointer" \
                    || bad "[DECK-7] $label: the drawn M is not under the pointer"
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" tag:M \
                    && ok "[DECK-7] $label: the tag names M" \
                    || bad "[DECK-7] $label: the tag does not name M"
            else
                bad "DECKRAIL deckrailslots ($label): $CONTROL_REPLY"
            fi
        }
        if [ "$VISIBLE" = 1 ]; then
            # From outside the arc's room, straight onto the rail at M.
            cg_input moveat --x "$(python3 -c "print(round($sx - 200))")" \
                --y "$(python3 -c "print(round($sy + $mcentre))")"
            sleep 0.5
        fi
        deckrail_enter_m
        deckrail_check_m "$WORK/rail-enter.json" "the enter at M"
        if control deckrailslots "$WORK/rail-enter.json"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-enter.json" gaps \
                && ok "[DECK-7] on the enter the gaps are equal and the rest gap's" \
                || bad "[DECK-7] the enter's gaps are not equal or not the rest gap's"
        else
            bad "DECKRAIL deckrailslots (enter): $CONTROL_REPLY"
        fi
        shot_rail rail-enter-m.png
        if [ "$VISIBLE" = 1 ]; then
            # Sideways inside the column at M: leading x, then trailing x.
            local side px
            for side in leading trailing; do
                if [ "$side" = leading ]; then
                    px="$(python3 -c "print(round($sx + 3))")"
                else
                    px="$(python3 -c "print(round($sx + 23))")"
                fi
                cg_input moveat --x "$px" --y "$(python3 -c "print(round($sy + $mcentre))")"
                sleep 0.6
                shot_rail "rail-side-$side.png"
                control deckrailslots "$WORK/rail-side-$side.json" \
                    || bad "DECKRAIL deckrailslots (side $side): $CONTROL_REPLY"
            done
            if control deckrailslots "$WORK/rail-side-trailing.json" \
                && python3 - "$WORK/rail-enter.json" "$WORK/rail-side-trailing.json" <<'PY'
import json, sys
a = json.load(open(sys.argv[1]))
b = json.load(open(sys.argv[2]))
def m(d):
    return [s for s in d["slots"] if s["first"] == 12][0]["scale"]
print("M %.3f on the enter, %.3f at the column's trailing x" % (m(a), m(b)))
sys.exit(0 if abs(m(b) / m(a) - 1) <= 0.05 else 1)
PY
            then
                ok "[DECK-7] sideways at M the scale does not change (+/-5%)"
            else
                bad "[DECK-7] moving sideways at M changed the scale"
            fi
        else
            skip_visible "DECK-7 sideways at M (the scale never depends on x)"
        fi
        # Down the rail to Z, then #: A's top and #'s bottom do not move.
        local target
        for target in Z '#'; do
            if [ "$target" = Z ]; then
                py="$(python3 -c "print(round($sy + $zcentre))")"
                shot="rail-down-z.png"
                file="$WORK/rail-z.json"
            else
                py="$(python3 -c "print(round($sy + $hcentre))")"
                shot="rail-down-hash.png"
                file="$WORK/rail-hash.json"
            fi
            if [ "$VISIBLE" = 1 ]; then
                cg_input moveat --x "$(python3 -c "print(round($sx + 13))")" --y "$py"
                sleep 0.6
            else
                control deckrailmove "$target" || bad "DECKRAIL deckrailmove $target: $CONTROL_REPLY"
                sleep 0.6
            fi
            shot_rail "$shot"
            if control deckrailslots "$file"; then
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" frozen:"$WORK/rail-enter.json" \
                    && ok "[DECK-7] moving to $target leaves A's top and #'s bottom put" \
                    || bad "[DECK-7] moving to $target moved the frozen ends"
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" centre \
                    && ok "[DECK-7] the move to $target puts the drawn $target under the pointer" \
                    || bad "[DECK-7] the move to $target does not put it under the pointer"
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" tag:"$target" \
                    && ok "[DECK-7] the move to $target names it" \
                    || bad "[DECK-7] the move to $target does not name it"
                python3 "$MACOS/scripts/deck-rail-slots.py" "$file" gaps \
                    && ok "[DECK-7] the gaps stay equal and the rest gap's at $target" \
                    || bad "[DECK-7] the gaps at $target are not equal or not the rest gap's"
            else
                bad "DECKRAIL deckrailslots ($target): $CONTROL_REPLY"
            fi
        done
        # The light appearance, proved not posed: switch it, let the cross-fade
        # settle, then enter at M and require the drawn state before the shot.
        if [ "$VISIBLE" = 1 ]; then
            osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false' >/dev/null 2>&1 || true
            sleep 2
            control deckrailleave
            sleep 0.3
            deckrail_enter_m
            deckrail_check_m "$WORK/rail-light.json" "the light enter at M"
            shot_rail rail-enter-m-light.png
            osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true' >/dev/null 2>&1 || true
            sleep 1
        fi
        # Out to the left, past the arc's room: back at rest within 0.3 s.
        if [ "$VISIBLE" = 1 ]; then
            cg_input moveat --x "$(python3 -c "print(round($sx - 200))")" \
                --y "$(python3 -c "print(round($sy + $mcentre))")"
            sleep 0.3
        else
            control deckrailleave
            sleep 0.3
        fi
        if control deckrailslots "$WORK/rail-away.json"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-away.json" rest \
                && ok "[DECK-7] the rail is a rest box at the drawn pitch 0.3 s after the pointer leaves" \
                || bad "[DECK-7] the rail is not at rest 0.3 s after the pointer left"
        else
            bad "DECKRAIL deckrailslots (away): $CONTROL_REPLY"
        fi
        shot_rail rail-away.png
        if python3 "$MACOS/scripts/rail-glyph.py" "$railshots" 1000 625 "$scale" "$wx" > "$WORK/rail-glyph.txt" 2>&1; then
            ok "DECKRAIL the letter sizes and A's top match the pure layout ($(grep -m1 '^A.s top' "$WORK/rail-glyph.txt"))"
        else
            bad "DECKRAIL the letter sizes or A's top are off: $(tr '\n' ' ' < "$WORK/rail-glyph.txt")"
        fi
        sed -n 's/^/  /p' "$WORK/rail-glyph.txt" | head -14
    else
        bad "DECKRAIL a gate failed; the real-pointer steps are skipped"
    fi
    # Nothing clipped: with the pointer on the first and the last letter, every
    # slot and every glyph is inside the content inset.
    local edge
    for edge in A '#'; do
        control deckrailleave
        sleep 0.3
        control deckrailenter "$edge" || bad "DECKRAIL deckrailenter $edge: $CONTROL_REPLY"
        if control deckrailslots "$WORK/rail-edge.json"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-edge.json" clip \
                && ok "[DECK-7] with the pointer on $edge every slot is inside the clip" \
                || bad "[DECK-7] with the pointer on $edge a slot leaves the clip"
        else
            bad "DECKRAIL deckrailslots ($edge): $CONTROL_REPLY"
        fi
    done
    control deckrailleave
    sleep 0.3

    # The pointer never re-evaluates the grid's body: twenty moves, one runloop
    # turn each, against an idle window of the same wall time.
    local t0 dur moves idle
    control deckbodyreset
    t0="$(python3 -c 'import time;print(time.time())')"
    control deckrailsweep 20 || bad "DECKRAIL deckrailsweep 20: $CONTROL_REPLY"
    dur="$(python3 -c "import time;print(round(time.time() - $t0, 2))")"
    control deckbodycount "$WORK/body-moves.txt" \
        && moves="$(cat "$WORK/body-moves.txt")" || bad "DECKRAIL deckbodycount (moves): $CONTROL_REPLY"
    control deckbodyreset
    sleep "$dur"
    control deckbodycount "$WORK/body-idle.txt" \
        && idle="$(cat "$WORK/body-idle.txt")" || bad "DECKRAIL deckbodycount (idle): $CONTROL_REPLY"
    if [ "${moves:-999}" -le $(( ${idle:-0} + 1 )) ]; then
        ok "[DECK-7] 20 pointer moves added no grid body evaluation (moves $moves, idle $idle over ${dur} s)"
    else
        bad "[DECK-7] 20 pointer moves re-evaluated the grid $moves times (idle $idle over ${dur} s)"
    fi

    # A real click on N's drawn centre (visible), or the rail's own pick. The
    # screen points come from the rail's own geometry (deckrailpoint), the hook
    # the T click uses: the frozen span moves the letters, so the rail's own
    # resolution of a letter to its row is what a person's pointer follows.
    control deckrailleave
    sleep 0.3
    if [ "$VISIBLE" = 1 ]; then
        local mx my
        if control deckrailpoint M "$WORK/m.pt" && read -r mx my < "$WORK/m.pt"; then
            cg_input moveat --x "$mx" --y "$my"
            sleep 0.6
            control deckrailslots "$WORK/rail-n.json" \
                || bad "DECKRAIL deckrailslots (M): $CONTROL_REPLY"
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-n.json" tag:M \
                && ok "[DECK-7] the real pointer on M's drawn centre shows M's tag" \
                || bad "[DECK-7] the real pointer on M did not show M's tag"
        else
            bad "DECKRAIL deckrailpoint M: $CONTROL_REPLY"
        fi
        if control deckrailpoint N "$WORK/n.pt" && read -r px py < "$WORK/n.pt"; then
            cg_input moveat --x "$px" --y "$py"
            sleep 0.6
        else
            bad "DECKRAIL deckrailpoint N: $CONTROL_REPLY"
        fi
    else
        control deckrailenter M || bad "DECKRAIL deckrailenter M (N click): $CONTROL_REPLY"
        sleep 0.4
        control deckrailslots "$WORK/rail-n.json" \
            || bad "DECKRAIL deckrailslots (M): $CONTROL_REPLY"
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-n.json" tag:M \
            && ok "[DECK-7] the enter at M names M" \
            || bad "[DECK-7] the enter at M does not name M"
        control deckrailmove N || bad "DECKRAIL deckrailmove N: $CONTROL_REPLY"
        sleep 0.5
    fi
    if control deckrailslots "$WORK/rail-n.json"; then
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-n.json" tag:N \
            && ok "[DECK-7] the pointer on N shows N's tag" \
            || bad "[DECK-7] the pointer on N did not show N's tag"
        if [ "$VISIBLE" = 1 ]; then
            cg_input clickat --x "$px" --y "$py"
        else
            control deck-rail N
        fi
        sleep 1
        python3 "$MACOS/scripts/deck-rail-pick.py" "$WORK/deck-grid.jsonl" N \
            && ok "[DECK-7] the click on N landed on N's section" \
            || bad "[DECK-7] the click on N did not land on N"
    else
        bad "DECKRAIL deckrailslots (N): $CONTROL_REPLY"
    fi
    # A person who clicks a letter and then moves the pointer away gets the
    # rail back at rest. The real pointer only: a forced leave would prove
    # nothing about the click.
    if [ "$VISIBLE" = 1 ]; then
        cg_input moveat --x "$(python3 -c "print(round($sx + 13 - 200))")" \
            --y "$(python3 -c "print(round($sy + $mcentre))")"
        sleep 0.3
        if control deckrailslots "$WORK/rail-post-click.json"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-post-click.json" rest \
                && ok "[DECK-7] after a click and a move out the rail is at rest within 0.3 s" \
                || bad "[DECK-7] after a click and a move out the rail is not at rest"
        else
            bad "DECKRAIL deckrailslots (post-click): $CONTROL_REPLY"
        fi
    else
        skip_visible "DECK-7 the rail after a click and a move out (the real pointer)"
    fi

    # The rail's overlay fills the container; a last-column cell inside it but
    # off the rail still opens its app. The pointer leaves the rail first: the
    # click is about the rest overlay, and the magnified hit area is the arc's
    # room, which reaches a few points into the cell's trailing edge.
    control deckrailleave
    sleep 0.3
    control deckquery "" || bad "DECKRAIL deckquery: $CONTROL_REPLY"
    control deck-rail A || bad "DECKRAIL deck-rail A: $CONTROL_REPLY"
    sleep 1
    local opens_before
    opens_before="$(count_events '"t":"window.open"' | head -1)"
    control deckfocus grid || bad "DECKRAIL deckfocus grid: $CONTROL_REPLY"
    control deckclick Chrome \
        && ok "[DECK-7] the last-column cell took a click through the rail's overlay" \
        || bad "DECKRAIL deckclick Chrome: $CONTROL_REPLY"
    wait_until 20 [ "$(count_events '"t":"window.open"' | head -1)" -gt "$opens_before" ] \
        && ok "[DECK-7] the click through the overlay opened the app" \
        || bad "[DECK-7] the click through the overlay opened nothing"

    # [DECK-33] A pick's accent is the clicked letter on every frame of its
    # jump, never a row the scroll passes. I's first app shares its row with J
    # (the reported flash), J's row with K, Z is the last letter, # has an app
    # (1Password) and X sits in the last screenful, whose row cannot come to
    # the top. The click is the same press the rail's own gesture runs.
    control deckrailleave
    sleep 0.3
    control deckfocus grid || bad "[DECK-33] deckfocus grid: $CONTROL_REPLY"
    for target in I J Z '#' X; do
        control deck-scroll -100000 >/dev/null
        case "$CONTROL_REPLY" in
            ok|*"already at its end"*) ;;
            *) bad "DECKRAIL deck-scroll to the top ($target): $CONTROL_REPLY" ;;
        esac
        sleep 0.5
        since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
        control deckrailclick "$target" 80 \
            || bad "[DECK-33] deckrailclick $target: $CONTROL_REPLY"
        if settle="$(python3 "$MACOS/scripts/deck-rail-accent.py" settle "$WORK/deck-grid.jsonl" "$since" "$target" 2>&1)"; then
            ok "[DECK-33] the $target pick lit only $target from the click to the settle ($settle)"
        else
            bad "[DECK-33] the $target pick: $settle"
        fi
    done
    control deckrailleave
    sleep 0.3

    # [DECK-34] The rail's hit column is the letters' column widened by at most
    # 4 pt each side; the strip right of the letters and the window's right
    # edge are the grid's, not the rail's. The probe reads the rail's own hit
    # rect and letters' column; the pointer verbs feed the rail's own hit test.
    control deckfocus grid || bad "[DECK-34] deckfocus grid: $CONTROL_REPLY"
    control deckrailslots "$WORK/rail-hit-rest.json" \
        || bad "[DECK-34] deckrailslots (rest): $CONTROL_REPLY"
    if hitrect="$(python3 "$MACOS/scripts/deck-rail-hit.py" rect "$WORK/rail-hit-rest.json" 2>&1)"; then
        ok "[DECK-34] the hit column is the letters' column + 4 pt each side ($hitrect)"
    else
        bad "[DECK-34] the hit column: $hitrect"
    fi
    control deckrailanchor "$WORK/rail-hit-anchor.pt" \
        && read -r wx wy sx sy scale < "$WORK/rail-hit-anchor.pt" \
        || bad "[DECK-34] deckrailanchor: $CONTROL_REPLY"
    control deck-frame "$WORK/rail-hit-frame.txt" \
        && read -r fx fy fw fh < "$WORK/rail-hit-frame.txt" \
        || bad "[DECK-34] deck-frame: $CONTROL_REPLY"
    read -r deadx glyphx jy winw railhit_top railhit_bottom pitch < <(python3 - "$WORK/rail-hit-rest.json" "$fw" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
letters, pitch, hit = d["letters"], d["pitch"], d["hit"]
print(letters["right"] + 6, (letters["left"] + letters["right"]) / 2,
      9.5 * pitch, sys.argv[2], hit["top"], hit["bottom"], pitch)
PY
)
    # A hover at the letters' right edge + 6 pt is not the rail's: no pointer
    # state, no emphasis.
    control deckrailhoverat "$deadx" "$jy"
    sleep 0.3
    control deckrailslots "$WORK/rail-hit-hover.json" \
        || bad "[DECK-34] deckrailslots (dead hover): $CONTROL_REPLY"
    python3 "$MACOS/scripts/deck-rail-hit.py" state "$WORK/rail-hit-hover.json" away \
        && ok "[DECK-34] a hover 6 pt right of the letters does not enter the rail" \
        || bad "[DECK-34] a hover 6 pt right of the letters entered the rail"
    control deckrailemph "$WORK/rail-hit-emph.json" \
        || bad "[DECK-34] deckrailemph (dead hover): $CONTROL_REPLY"
    python3 "$MACOS/scripts/deck-rail-hit.py" none "$WORK/rail-hit-emph.json" \
        && ok "[DECK-34] a hover right of the letters lights nothing" \
        || bad "[DECK-34] a hover right of the letters lit the grid"
    # A click there does nothing to the rail: no jump and no accent.
    since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
    control deckrailclickat "$deadx" "$jy" 80 \
        || bad "[DECK-34] deckrailclickat (dead): $CONTROL_REPLY"
    sleep 0.5
    python3 "$MACOS/scripts/deck-rail-hit.py" nopick "$WORK/deck-grid.jsonl" "$since" \
        && ok "[DECK-34] a click 6 pt right of the letters does not jump or change the accent" \
        || bad "[DECK-34] a click 6 pt right of the letters reached the rail"
    # The window's right edge, over the scroller area: the same nothing.
    edgex="$(python3 -c "print($winw - $wx - 1)")"
    control deckrailhoverat "$edgex" "$jy"
    sleep 0.3
    control deckrailslots "$WORK/rail-hit-edge.json" \
        || bad "[DECK-34] deckrailslots (edge hover): $CONTROL_REPLY"
    python3 "$MACOS/scripts/deck-rail-hit.py" state "$WORK/rail-hit-edge.json" away \
        && ok "[DECK-34] a hover at the window's right edge does not enter the rail" \
        || bad "[DECK-34] a hover at the window's right edge entered the rail"
    since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
    control deckrailclickat "$edgex" "$jy" 80 \
        || bad "[DECK-34] deckrailclickat (edge): $CONTROL_REPLY"
    sleep 0.5
    python3 "$MACOS/scripts/deck-rail-hit.py" nopick "$WORK/deck-grid.jsonl" "$since" \
        && ok "[DECK-34] a click at the window's right edge does not reach the rail" \
        || bad "[DECK-34] a click at the window's right edge reached the rail"
    # A click on the letter's glyph still picks it.
    control deckrailleave
    sleep 0.2
    since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
    control deckrailclickat "$glyphx" "$jy" 80 \
        || bad "[DECK-34] deckrailclickat (glyph): $CONTROL_REPLY"
    python3 "$MACOS/scripts/deck-rail-hit.py" picked "$WORK/deck-grid.jsonl" "$since" J \
        && ok "[DECK-34] a click on J's glyph picks J" \
        || bad "[DECK-34] a click on J's glyph did not pick J"
    # Above the first and below the last letter is dead beyond 4 pt.
    local deady
    for deady in "$(python3 -c "print($railhit_top - 2)")" "$(python3 -c "print($railhit_bottom + 2)")"; do
        control deckrailleave
        sleep 0.2
        since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
        control deckrailclickat "$glyphx" "$deady" 60 \
            || bad "[DECK-34] deckrailclickat (crown $deady): $CONTROL_REPLY"
        sleep 0.4
        python3 "$MACOS/scripts/deck-rail-hit.py" nopick "$WORK/deck-grid.jsonl" "$since" \
            && ok "[DECK-34] a click at $deady (past the letters' end + 4 pt) is dead" \
            || bad "[DECK-34] a click at $deady reached the rail"
    done
    # The gap between J's and K's boxes still belongs to the nearest letter.
    local gap
    for gap in "J:$(python3 -c "print(10 * $pitch - 1)")" "K:$(python3 -c "print(10 * $pitch + 1)")"; do
        control deckrailleave
        sleep 0.2
        since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
        control deckrailclickat "$glyphx" "${gap#*:}" 60 \
            || bad "[DECK-34] deckrailclickat (gap ${gap%%:*}): $CONTROL_REPLY"
        python3 "$MACOS/scripts/deck-rail-hit.py" picked "$WORK/deck-grid.jsonl" "$since" "${gap%%:*}" \
            && ok "[DECK-34] the gap on ${gap%%:*}'s side belongs to ${gap%%:*}" \
            || bad "[DECK-34] the gap did not belong to ${gap%%:*}"
    done
    control deckrailleave
    sleep 0.3

    # [DECK-32] The rail's letter on the tiles. Build the start page first: one
    # open window and two pinned C apps, so a pinned tile of the emphasised
    # letter proves the sections never lift, while All Apps' C tiles do.
    control deckrailleave
    sleep 0.3
    control open --open com.android.settings \
        || bad "DECKRAIL deckopen (DECK-32): $CONTROL_REPLY"
    control deckpin com.android.chrome \
        || bad "DECKRAIL deckpin chrome (DECK-32): $CONTROL_REPLY"
    control deckpin com.android.camera2 \
        || bad "DECKRAIL deckpin camera (DECK-32): $CONTROL_REPLY"
    sleep 3
    local emphasis="$WORK/rail-emphasis.json" emphasis_error
    emphasis_check() {  # emphasis_check MODE [source:POINTER] [duration:SECS]
        sleep 0.5
        if ! control deckrailemph "$emphasis"; then
            emphasis_error="deckrailemph: $CONTROL_REPLY"
            return 1
        fi
        if ! emphasis_error="$(python3 "$MACOS/scripts/deck-rail-emphasis.py" "$emphasis" "$@" 2>&1)"; then
            return 1
        fi
        return 0
    }
    # wait_rail_settle SINCE — the grid dump has a new `picked` accent line: a
    # pick's jump reached its landing. A press that starts a jump is read only
    # after this, with the button still down.
    wait_rail_settle() {
        local since="$1" tries=50
        while [ "$tries" -gt 0 ]; do
            if tail -n "+$((since + 1))" "$WORK/deck-grid.jsonl" 2>/dev/null \
                | grep -q '"railAccent".*"state":"picked"'; then
                return 0
            fi
            sleep 0.1
            tries=$((tries - 1))
        done
        return 1
    }
    # Start at the top. C's row is the top All Apps row, but its landing is
    # below the Open/Pinned sections, so a press on C starts a jump: the
    # jump's own scroll must not end the press (DECK-32's early end is the
    # person's wheel/trackpad, never our own scroll).
    control deck-scroll -100000 >/dev/null 2>&1 || true
    sleep 0.5
    # Hover alone is not a press: the rail magnifies, the grid lights nothing.
    control deckrailenter C || bad "DECKRAIL deckrailenter C (DECK-32): $CONTROL_REPLY"
    if emphasis_check none; then
        ok "[DECK-32] a hover on C lights nothing (hover is not a press)"
    else
        bad "[DECK-32] the hover lit the grid ($emphasis_error)"
    fi
    # The button down lights C; the press's jump lands, and the emphasis is
    # read while the button is still down; the drag to D cross-fades; the
    # release after a held press or a drag ends it at once.
    since="$(wc -l < "$WORK/deck-grid.jsonl" | tr -d ' ')"
    control deckrailpress C || bad "DECKRAIL deckrailpress C (DECK-32): $CONTROL_REPLY"
    if ! wait_rail_settle "$since"; then
        bad "[DECK-32] the C jump never settled"
    fi
    if emphasis_check pressed:C source:C; then
        ok "[DECK-32] a held press keeps C after its jump lands: its All Apps tiles lift (1.08, semibold) and the rest dim to 30%; the sections stay at rest ($emphasis_error)"
    else
        bad "[DECK-32] the held press lost its emphasis during the jump ($emphasis_error)"
    fi
    control deckraildragto D || bad "DECKRAIL deckraildragto D (DECK-32): $CONTROL_REPLY"
    if emphasis_check pressed:D source:D; then
        ok "[DECK-32] dragging to D cross-fades to D's tiles ($emphasis_error)"
    else
        bad "[DECK-32] the drag to D did not light D ($emphasis_error)"
    fi
    control deckrailup D || bad "DECKRAIL deckrailup D (DECK-32): $CONTROL_REPLY"
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] releasing a held press ends the emphasis at once ($emphasis_error)"
    else
        bad "[DECK-32] the held release did not end the emphasis ($emphasis_error)"
    fi
    # A click (80 ms, one letter) lingers for 1000 ms, then the grid returns.
    control deckrailclick C 80 || bad "DECKRAIL deckrailclick C (DECK-32): $CONTROL_REPLY"
    if emphasis_check lingering:C source:C; then
        ok "[DECK-32] a click on C lingers with C lit ($emphasis_error)"
    else
        bad "[DECK-32] the click did not linger on C ($emphasis_error)"
    fi
    sleep 1.2
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] the click's 1000 ms linger ends and the whole grid returns to rest ($emphasis_error)"
    else
        bad "[DECK-32] the linger did not end ($emphasis_error)"
    fi
    # A new press during the linger replaces the letter at once and discards
    # the old clock: this press outlives the click's own deadline.
    control deckrailclick C 80 || bad "DECKRAIL deckrailclick C (DECK-32): $CONTROL_REPLY"
    sleep 0.8
    control deckrailpress D || bad "DECKRAIL deckrailpress D (DECK-32): $CONTROL_REPLY"
    sleep 0.4
    if emphasis_check pressed:D; then
        ok "[DECK-32] a press during the linger replaces it and discards its clock ($emphasis_error)"
    else
        bad "[DECK-32] the press during the linger did not replace it ($emphasis_error)"
    fi
    control deckrailup D || bad "DECKRAIL deckrailup D (DECK-32): $CONTROL_REPLY"
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] the replacing press's held release ends the emphasis ($emphasis_error)"
    else
        bad "[DECK-32] the replacing press did not end ($emphasis_error)"
    fi
    # An empty B has no apps: its jump lands on C, so the grid follows the
    # accent rather than dimming the whole page.
    control deckrailpress B || bad "DECKRAIL deckrailpress B (DECK-32): $CONTROL_REPLY"
    if emphasis_check pressed:C source:B; then
        ok "[DECK-32] the empty B lights the C its jump lands on ($emphasis_error)"
    else
        bad "[DECK-32] the empty B did not light its landing letter ($emphasis_error)"
    fi
    control deckrailup B || bad "DECKRAIL deckrailup B (DECK-32): $CONTROL_REPLY"
    sleep 0.3
    # Each early end cuts a click's linger at once: typing in search, a person's
    # scroll, and a zoom change.
    control deckrailclick C 80 || bad "DECKRAIL deckrailclick C (DECK-32): $CONTROL_REPLY"
    control deckquery "a" || bad "DECKRAIL deckquery (DECK-32): $CONTROL_REPLY"
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] typing in search ends the linger at once ($emphasis_error)"
    else
        bad "[DECK-32] the search results took the rail's emphasis ($emphasis_error)"
    fi
    control deckquery "" || bad "DECKRAIL deckquery clear (DECK-32): $CONTROL_REPLY"
    sleep 0.5
    control deckrailclick C 80 || bad "DECKRAIL deckrailclick C (DECK-32): $CONTROL_REPLY"
    control deckwheel -100 || bad "DECKRAIL deckwheel (DECK-32): $CONTROL_REPLY"
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] a person's wheel scroll ends the linger at once ($emphasis_error)"
    else
        bad "[DECK-32] the wheel left the emphasis up ($emphasis_error)"
    fi
    control deckrailclick C 80 || bad "DECKRAIL deckrailclick C (DECK-32): $CONTROL_REPLY"
    control deckzoom 1 || bad "DECKRAIL deckzoom (DECK-32): $CONTROL_REPLY"
    if emphasis_check none duration:0.2; then
        ok "[DECK-32] a zoom change ends the linger at once ($emphasis_error)"
    else
        bad "[DECK-32] the zoom left the emphasis up ($emphasis_error)"
    fi
    control deckzoom 1.25 || bad "DECKRAIL deckzoom restore (DECK-32): $CONTROL_REPLY"
    sleep 0.5

    stop_app
    # The ISS-94 visual record (opt-in; the functional check never takes it).
    if [ "${PD_RAILPRESS_SHOTS:-0}" = 1 ]; then
        railpress_shots
    fi
}

check_deck() {
    clean
    if [ "${PD_E2E_IN_VM:-0}" = 1 ]; then
        # The VM is a test box: the real-pointer proof needs the fisheye, which
        # Reduce Motion legitimately disables. Turn it off for this run.
        sudo -n defaults write /Library/Preferences/com.apple.universalaccess reduceMotion -bool false 2>/dev/null \
            || defaults write com.apple.universalaccess reduceMotion -bool false 2>/dev/null || true
        sleep 1
    fi
    # The grid's fixtures (v105's empty slot): one package with two launcher
    # activities, and one entry with no label at all.
    # A full grid (200 apps, more than the person's phone) like theirs: the
    # zoom cost grows with the number of cells the grid lays out.
    FAKE_ARGS="--dup-launcher --no-label-app com.spotify.music --demo-apps 200 --rail-letters --foreground-pkg none" start_fake || return 1
    FAKE_ARGS=""
    # The shared app's own launch: the checks after this one use it.
    launch_shared --connect "127.0.0.1:$PORT" --debug-deck-grid "$WORK/deck-grid.jsonl" \
        --debug-deck-zoom "$WORK/deck-zoom.json"
    wait_until 30 events_have '"t":"apps.list"' \
        && ok "[DECK-1] the app list was requested" || bad "[DECK-1] no apps.list"
    # [DECK-6] A profile with no stored choice opens at the default, 125 %, and
    # View ▸ Icon Size checks it (the person: "make less dense the default").
    # The geometry checks below publish 100 % numbers, so they pin 100 % after
    # this; a fresh Deck is the default only here.
    wait_until 20 deck_at_the_default_zoom \
        && ok "[DECK-6] a fresh profile's Deck is the default 125 %" \
        || bad "[DECK-6] a fresh profile drew at $(deck_stored_zoom), not 125 %"
    control menudump "$WORK/deck-fresh-menu.json" >/dev/null \
        || bad "DECK menudump (fresh profile): $CONTROL_REPLY"
    python3 - "$WORK/deck-fresh-menu.json" <<'PY' \
        && ok "[DECK-6] a fresh profile checks 125 % in View ▸ Icon Size" \
        || bad "[DECK-6] the View menu's Icon Size on a fresh profile is wrong"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(item for item in root["items"] if item["title"] == "View")
icon = next(item for item in view["submenu"] if item["title"] == "Icon Size")
checked = [item["title"] for item in icon["submenu"]
           if not item["isSeparator"] and item["state"] == "on"]
if checked != ["125 %"]:
    print("checked:", checked); sys.exit(1)
PY
    control deckzoom 1 >/dev/null || bad "DECK deckzoom 1 (DECK-4): $CONTROL_REPLY"
    wait_until 30 have_layered_icons \
        && ok "[DECK-2] layered icon replies arrived ($(icons_kind '"layers":true'))" \
        || bad "[DECK-2] no layered icon replies"
    wait_until 5 have_flat_icons \
        && ok "[DECK-2] flat icon replies arrived ($(icons_kind '"layers":false'))" \
        || bad "[DECK-2] no flat icon replies"
    local total
    total="$(count_events '"ev":"icon"')"
    [ "$total" -ge 13 ] && ok "[DECK-2] $total icon replies in total" || bad "[DECK-2] only $total icon replies"
    ! grep -qiE "fatal|protocol error" "$WORK/app.log" 2>/dev/null \
        && ok "DECK the app logged no fatal/protocol error" \
        || bad "DECK the app log has fatal/protocol lines"
    # A flat-only reply is drawn by its own shape (docs/design/dock.md §Icons):
    # fakephone's green rounded square covers its tile and its red disc keeps a
    # white plate. The grid dump carries the colour just inside the body's
    # leading edge, where a cover shows the icon and a plate shows the plate.
    wait_until 20 grep -q 'CameraLauncher","ink"' "$WORK/deck-grid.jsonl" 2>/dev/null \
        && ok "[DECK-2] the grid reported what its tiles drew" || bad "[DECK-2] no ink in the grid dump"
    wait_until 20 grep -q 'GalleryActivity","ink"' "$WORK/deck-grid.jsonl" 2>/dev/null \
        && ok "[DECK-2] the plating app's tile was drawn" || bad "[DECK-2] the plating app never drew"
    python3 - "$WORK/deck-grid.jsonl" <<'PY' \
        && ok "[DECK-2] a flat square covers its tile and a flat disc keeps its plate" \
        || bad "[DECK-2] the flat replies did not draw as a cover and a plate"
import json, sys

lines = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
# The biggest dump is the whole grid (its last one, when every icon has
# landed); later lines are search results.
grids = [line for line in lines if "items" in line]
whole = max(line["count"] for line in grids)
grid = [line for line in grids if line["count"] == whole][-1]
ink = {}
for item in grid["items"]:
    if "ink" in item:
        ink[item["id"].split("/")[0]] = tuple(int(v) for v in item["ink"].split(","))

cover = ink.get("com.android.camera2")
plate = ink.get("com.android.gallery3d")
if cover is None or any(abs(a - b) > 6 for a, b in zip(cover, (0, 128, 96))):
    print("the covering flat icon's edge is", cover)
    sys.exit(1)
if plate is None or any(v < 248 for v in plate):
    print("the plating flat icon's edge is", plate)
    sys.exit(1)
PY
    # The cells the grid drew (--debug-deck-grid): both entries of the repeated
    # package are there with their own id and words under them, and the entry
    # the phone sent without a label still has words (the package's last part).
    # Equal ids drew neither cell — the person's empty slot.
    if wait_until 30 grep -q '"count":201' "$WORK/deck-grid.jsonl" 2>/dev/null; then
        if python3 "$MACOS/scripts/deck-grid.py" "$WORK/deck-grid.jsonl" 201; then
            ok "[DECK-3] every cell has words and its own id (2 settings cells, the label-less one falls back)"
        else
            bad "[DECK-3] the grid has an empty or repeated cell ($(tail -1 "$WORK/deck-grid.jsonl"))"
        fi
    else
        bad "DECK no grid dump (--debug-deck-grid)"
    fi

    # The Deck's double-click zoom (NSWindow.zoom, the same path the title
    # bar's double-click takes) and a scripted live drag-resize must draw their
    # frames at the NFR limit, and the grid must fit the width it is drawn at on
    # every sampled frame: a layout fed by a stored, debounced width clips the
    # edge columns while the window animates.
    if wait_until 45 [ -s "$WORK/deck-zoom.json" ]; then
        local zoom_limit drag_limit
        zoom_limit="$(nfr_limit deck_zoom_frame_p95_ms)"
        drag_limit="$(nfr_limit deck_drag_frame_p95_ms)"
        if python3 "$MACOS/scripts/deck-zoom.py" "$WORK/deck-zoom.json" "$zoom_limit" "$drag_limit" "$VISIBLE"; then
            ok "[DECK-5] zoom/unzoom keep p95 under ${zoom_limit} ms, drag under the measured limit (${drag_limit} ms quiet, two display intervals visible), and every drawn frame fits ($(python3 "$MACOS/scripts/deck-zoom.py" "$WORK/deck-zoom.json" "$zoom_limit" "$drag_limit" "$VISIBLE" 2>&1); $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print("zoom p95=%s ms, unzoom p95=%s ms, drag p95=%s ms, relayouts=%s, bad frames=%s" % (d["zoom"]["p95"], d["unzoom"]["p95"], d["drag"]["p95"], d.get("relayouts"), sum(d[p].get("badFrames", 0) for p in ("zoom","unzoom","drag"))))' "$WORK/deck-zoom.json"))"
        else
            bad "[DECK-5] the zoom drags a clipped or slow grid ($(python3 "$MACOS/scripts/deck-zoom.py" "$WORK/deck-zoom.json" "$zoom_limit" "$drag_limit" "$VISIBLE" 2>&1))"
        fi
    else
        bad "DECK no zoom measurement (--debug-deck-zoom)"
    fi

    # D's block is 96 pt tiles on a fixed 16 pt pitch at every width, centred
    # and never wider than 880 pt: a resize only changes the column count, and
    # past the cap it adds margins instead of scaling a tile (DECK-4,
    # --debug-deck-grid's geometry lines). The zoom probe above owns the window
    # while it runs, so resize only after it has reported.
    local geometry
    local wide_pt wide_cols
    for size in "640 5" "760 6" "1200 8" "1500 8"; do
        read -r wide_pt wide_cols <<< "$size"
        if control deck-size "$wide_pt" 700 >/dev/null; then
            if geometry="$(python3 "$MACOS/scripts/deck-geometry.py" "$WORK/deck-grid.jsonl" "$wide_pt" "$wide_cols")"; then
                ok "[DECK-4] at $wide_pt pt the block keeps one tile size with $wide_cols columns ($geometry)"
            else
                bad "[DECK-4] at $wide_pt pt the block is not D's ($geometry)"
            fi
        else
            bad "DECK deck-size $wide_pt: $CONTROL_REPLY"
        fi
    done
    # Put the Deck back on its default size for the visual record. R1's rail
    # needs 540 pt under the toolbar, which the 600 pt default leaves.
    control deck-size 760 600 || bad "DECK deck-size 760: $CONTROL_REPLY"

    # The A–Z rail (R1): rest, the letter under the pointer magnified, and the
    # accent after a jump. A quiet run cannot move the pointer, so deckrailenter
    # enters at the letter the shot needs; the real pointer is proved in the VM.
    local railshots="$WORK/deck-rail-shots"
    mkdir -p "$railshots"
    shot_rail() {
        local id
        id="$(await_window '$4 >= 600')" \
            && screencapture -x -l"$id" "$railshots/$1" >/dev/null 2>&1 \
            && say "shot: $railshots/$1" \
            || bad "DECK no Deck window for the rail shot $1"
    }
    shot_rail rail-rest.png
    local px py wx wy sx sy scale
    # The rail's magnification for the shot. A quiet run forces the enter; the
    # real pointer's enter, sideways move, sweep to Z and #, leave and click are
    # deckrail's, in the VM.
    if [ "$VISIBLE" = 1 ]; then
        skip_visible "DECK the real pointer's rail enter and moves (VM: deckrail)"
    else
        control deckrailenter M && ok "[DECK-7] forced the rail's enter at M for the shot" \
            || bad "[DECK-7] deckrailenter M: $CONTROL_REPLY"
        sleep 1
        shot_rail rail-hover-m.png
        control deckrailleave || bad "DECK deckrailleave: $CONTROL_REPLY"
    fi

    # A letter click scrolls to that letter's first app. A quiet run cannot
    # point, so deck-rail runs the rail's own scroll; a visible VM run clicks
    # the rail with the real pointer. The cell dump is the authority for where
    # that app is, and railTop proves its row is on screen after the scroll.
    if [ "$VISIBLE" = 1 ]; then
        if control deckrailpoint T "$WORK/deck-rail-shots/t.pt" \
            && read -r px py < "$WORK/deck-rail-shots/t.pt"; then
            cg_input clickat --x "$px" --y "$py"
            if rail="$(python3 "$MACOS/scripts/deck-rail.py" "$WORK/deck-grid.jsonl" T)"; then
                ok "DECK the real pointer clicked the rail's T and landed on it ($rail)"
            else
                bad "DECK the real pointer on the rail's T: $rail"
            fi
        else
            bad "DECK deckrailpoint T: $CONTROL_REPLY"
        fi
    fi
    if control deck-rail T >/dev/null; then
        if rail="$(python3 "$MACOS/scripts/deck-rail.py" "$WORK/deck-grid.jsonl" T)"; then
            ok "[DECK-7] the rail's T click lands on its first app ($rail)"
        else
            bad "[DECK-7] the rail's T click: $rail"
        fi
    else
        bad "DECK deck-rail T: $CONTROL_REPLY"
    fi
    sleep 1
    shot_rail rail-jump-t.png

    # The deckMode transition (welcome -> grid) settles; a capture too early
    # shows both states overlapped, which is useless as the visual record.
    sleep 3
    local deck="$WORK/deck-grid.png" id
    if id="$(await_window '$4 >= 600')" && screencapture -x -l"$id" "$deck"; then
        ok "DECK grid captured: $deck"
    else
        bad "DECK no Deck window to capture"
    fi

    # A drag from A to Z on the rail picks every letter on the way and lands on
    # Z's first app (a visible VM run only: it is the real pointer).
    if [ "$VISIBLE" = 1 ]; then
        if control deckrailpoint A "$WORK/deck-rail-shots/a.pt" \
            && control deckrailpoint Z "$WORK/deck-rail-shots/z.pt"; then
            local ax ay zx zy
            read -r ax ay < "$WORK/deck-rail-shots/a.pt"
            read -r zx zy < "$WORK/deck-rail-shots/z.pt"
            cg_input dragat --x "$ax" --y "$ay" --x2 "$zx" --y2 "$zy" --steps 40
            # Z's app is in the grid's last row, which cannot reach the top;
            # the pick is the proof it landed, and the shot shows Z's apps.
            if python3 - "$WORK/deck-grid.jsonl" <<'PY'
import json, sys
lines = [json.loads(line) for line in open(sys.argv[1]) if line.strip()]
picks = [line["rail"] for line in lines if "rail" in line]
if not picks or picks[-1].get("letter") != "Z":
    print("last pick:", picks[-1] if picks else None); sys.exit(1)
print("last pick Z at index %s" % picks[-1].get("index"))
PY
            then
                ok "DECK dragging the real pointer from A to Z reached Z (the shot shows its apps at the bottom)"
            else
                bad "DECK dragging the real pointer A to Z did not reach Z"
            fi
            sleep 1
            shot_rail rail-drag-z.png
        else
            bad "DECK deckrailpoint A or Z: $CONTROL_REPLY"
        fi
    else
        skip_visible "DECK a real A-to-Z rail drag"
    fi

    # A 450 pt window cannot hold 27 letters at 20 pt: the rail condenses to
    # every other letter (14 slots at 280 pt) instead of hiding. Hover T shows
    # the real letter under the pointer and its tag.
    if control deck-size 760 450 >/dev/null; then
        sleep 1
        control deckrailenter T && ok "[DECK-7] the short rail's enter at T is forced" \
            || bad "[DECK-7] deckrailenter T (short): $CONTROL_REPLY"
        sleep 1
        shot_rail rail-short.png
        control deckrailleave || bad "DECK deckrailleave (short): $CONTROL_REPLY"
    else
        bad "DECK deck-size 760 450: $CONTROL_REPLY"
    fi
    control deck-size 760 600 || bad "DECK deck-size 760 600 (restore): $CONTROL_REPLY"

    # DECK-7: the rail's magnification. A quiet run cannot move the pointer, so
    # the enter and the moves are forced; the real pointer is proved in the VM.
    # On enter the span is computed at that y and frozen: A's top and #'s bottom
    # must not move while the pointer sweeps to # and Z, the gaps stay equal and
    # the rest gap's, and the drawn letter under the pointer is the one the tag
    # names and a click picks.
    control deck-size 1000 625 || bad "DECK deck-size 1000 625 (rail): $CONTROL_REPLY"
    sleep 1
    control deckrailleave
    sleep 0.5
    shot_rail rail-rest.png
    if control deckrailanchor "$railshots/anchor.pt" \
        && read -r wx wy sx sy scale < "$railshots/anchor.pt"; then
        ok "[DECK-7] the rail is at window ($wx,$wy) at scale $scale"
    else
        bad "DECK deckrailanchor (rail): $CONTROL_REPLY"
    fi
    control deckrailenter M && ok "[DECK-7] the pointer enters the rail at M" \
        || bad "[DECK-7] deckrailenter M: $CONTROL_REPLY"
    sleep 0.6
    shot_rail rail-enter-m.png
    if control deckrailslots "$WORK/rail-m.json"; then
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-m.json" gaps \
            && ok "[DECK-7] on the enter every gap is equal and the rest gap's" \
            || bad "[DECK-7] the enter's gaps are not equal or not the rest gap's"
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-m.json" centre \
            && ok "[DECK-7] the enter at M puts the drawn M under the pointer" \
            || bad "[DECK-7] the enter at M does not put M under the pointer"
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-m.json" tag:M \
            && ok "[DECK-7] the tag names M when the pointer is on the rail" \
            || bad "[DECK-7] the tag at the rail does not name M"
    else
        bad "DECK deckrailslots (M): $CONTROL_REPLY"
    fi
    local target shot file
    for target in '#' Z; do
        if [ "$target" = '#' ]; then
            shot="rail-down-hash.png"; file="$WORK/rail-hash.json"
        else
            shot="rail-down-z.png"; file="$WORK/rail-z.json"
        fi
        control deckrailmove "$target" || bad "[DECK-7] deckrailmove $target: $CONTROL_REPLY"
        sleep 0.6
        shot_rail "$shot"
        if control deckrailslots "$file"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$file" frozen:"$WORK/rail-m.json" \
                && ok "[DECK-7] moving to $target leaves A's top and #'s bottom put" \
                || bad "[DECK-7] moving to $target moved the frozen ends"
            python3 "$MACOS/scripts/deck-rail-slots.py" "$file" centre \
                && ok "[DECK-7] the move to $target puts the drawn $target under the pointer" \
                || bad "[DECK-7] the move to $target does not put it under the pointer"
            python3 "$MACOS/scripts/deck-rail-slots.py" "$file" tag:"$target" \
                && ok "[DECK-7] the tag names $target" \
                || bad "[DECK-7] the tag does not name $target"
            python3 "$MACOS/scripts/deck-rail-slots.py" "$file" gaps \
                && ok "[DECK-7] the gaps stay equal and the rest gap's at $target" \
                || bad "[DECK-7] the gaps at $target are not equal or not the rest gap's"
        else
            bad "DECK deckrailslots ($target): $CONTROL_REPLY"
        fi
    done
    # The click picks the letter under the pointer: move to N and pick, and the
    # grid lands in N's section with the tag naming N.
    control deckrailmove N || bad "[DECK-7] deckrailmove N: $CONTROL_REPLY"
    sleep 0.5
    if control deckrailslots "$WORK/rail-n.json"; then
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-n.json" tag:N \
            && ok "[DECK-7] the tag names N with the pointer on N" \
            || bad "[DECK-7] the tag with the pointer on N does not name N"
    else
        bad "DECK deckrailslots (N): $CONTROL_REPLY"
    fi
    control deck-rail N || bad "DECK deck-rail N: $CONTROL_REPLY"
    sleep 1
    python3 "$MACOS/scripts/deck-rail-pick.py" "$WORK/deck-grid.jsonl" N \
        && ok "[DECK-7] the click on N landed on N's section" \
        || bad "[DECK-7] the click on N did not land on N"
    # Leaving: the rail is at rest within 0.3 s.
    control deckrailleave
    sleep 0.3
    if control deckrailslots "$WORK/rail-away.json"; then
        python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-away.json" rest \
            && ok "[DECK-7] the rail is a rest box at the drawn pitch 0.3 s after the pointer leaves" \
            || bad "[DECK-7] the rail is not at rest 0.3 s after the pointer left"
    else
        bad "DECK deckrailslots (away): $CONTROL_REPLY"
    fi
    shot_rail rail-away.png
    if python3 "$MACOS/scripts/rail-glyph.py" "$railshots" 1000 625 "$scale" "$wx" > "$WORK/rail-glyph.txt" 2>&1; then
        ok "[DECK-7] the shots match the layout: $(grep -m1 '^A.s top' "$WORK/rail-glyph.txt")"
    else
        bad "[DECK-7] the shots do not match the layout: $(tr '\n' ' ' < "$WORK/rail-glyph.txt")"
    fi
    sed -n 's/^/  /p' "$WORK/rail-glyph.txt" | head -14
    # Nothing clipped: with the pointer on the first and the last letter, every
    # slot and every glyph is inside the content inset.
    local edge
    for edge in A '#'; do
        control deckrailleave
        sleep 0.3
        control deckrailenter "$edge" || bad "DECK deckrailenter $edge: $CONTROL_REPLY"
        if control deckrailslots "$WORK/rail-edge.json"; then
            python3 "$MACOS/scripts/deck-rail-slots.py" "$WORK/rail-edge.json" clip \
                && ok "[DECK-7] with the pointer on $edge every slot is inside the clip" \
                || bad "[DECK-7] with the pointer on $edge a slot leaves the clip"
        else
            bad "DECK deckrailslots ($edge): $CONTROL_REPLY"
        fi
    done
    control deckrailleave
    sleep 0.3

    # DECK-7: the pointer never re-evaluates the grid's body. Twenty moves, one
    # runloop turn each, against an idle window of the same length (the quiet
    # run flushes the window's own transaction about twice a second, so the
    # bound is the idle count plus one).
    local t0 dur moves idle
    control deckbodyreset
    t0="$(python3 -c 'import time;print(time.time())')"
    control deckrailsweep 20 || bad "DECK deckrailsweep 20: $CONTROL_REPLY"
    dur="$(python3 -c "import time;print(round(time.time() - $t0, 2))")"
    control deckbodycount "$WORK/body-moves.txt" \
        && moves="$(cat "$WORK/body-moves.txt")" || bad "DECK deckbodycount (moves): $CONTROL_REPLY"
    control deckbodyreset
    sleep "$dur"
    control deckbodycount "$WORK/body-idle.txt" \
        && idle="$(cat "$WORK/body-idle.txt")" || bad "DECK deckbodycount (idle): $CONTROL_REPLY"
    if [ "${moves:-999}" -le $(( ${idle:-0} + 1 )) ]; then
        ok "[DECK-7] 20 pointer moves added no grid body evaluation (moves $moves, idle $idle over ${dur} s)"
    else
        bad "[DECK-7] 20 pointer moves re-evaluated the grid $moves times (idle $idle over ${dur} s)"
    fi
    control deckrailleave

    # DECK-7: the letter a rail click lands on stays lit, not the letter of the
    # row it shares. The fake phone's --rail-letters fixtures put I mid-row
    # with J beside it and X beside Y in the last screenful (whose row cannot
    # come to the top). A scroll by other means hands the accent back to the
    # top row's letter; the jump's own animated scroll must not.
    control deck-scroll -100000 || bad "DECK deck-scroll to the top: $CONTROL_REPLY"
    sleep 0.5
    local railletter railjson railstart
    railjson="$WORK/deck-grid.jsonl"
    for railletter in I X; do
        control deck-rail "$railletter" >/dev/null || bad "DECK deck-rail $railletter: $CONTROL_REPLY"
        sleep 1
        python3 "$MACOS/scripts/deck-rail-accent.py" pick "$railjson" "$railletter" \
            && ok "[DECK-7] the rail's $railletter click keeps $railletter lit, not its row's letter" \
            || bad "[DECK-7] the rail's $railletter click lit another letter"
        railstart="$(wc -l < "$railjson" | tr -d ' ')"
        control deck-scroll -120 >/dev/null || bad "DECK deck-scroll after $railletter: $CONTROL_REPLY"
        sleep 0.5
        python3 "$MACOS/scripts/deck-rail-accent.py" top "$railjson" "$railstart" \
            && ok "[DECK-7] a scroll after the $railletter pick hands the accent back to the top row" \
            || bad "[DECK-7] after a scroll the accent is not the top row's letter"
    done
    control deck-scroll -100000 || bad "DECK deck-scroll to the top (restore): $CONTROL_REPLY"

    # DECK-4 on the person's wide window: at 1960 pt the tiles keep their size,
    # the block stays at the 880 pt cap with margins, and it reserves the rail's
    # 44 pt, so the letter column never sits over the last cell. The window may
    # be wider than the run's display: the layout follows the width it is given,
    # not what the screen can show.
    if control deck-size 1960 1100 >/dev/null; then
        if geometry="$(python3 "$MACOS/scripts/deck-geometry.py" "$WORK/deck-grid.jsonl" 1960 8 20)"; then
            ok "[DECK-4] at 1960 pt the tiles keep their size, the block is capped with margins and the rail keeps its room ($geometry)"
        else
            bad "[DECK-4] at 1960 pt the block is not the capped one ($geometry)"
        fi
    else
        bad "DECK deck-size 1960: $CONTROL_REPLY"
    fi
    # DECK-24: the green button's zoom (NSWindow.zoom, the same path a
    # title-bar double-click takes) is the system's standard zoom — the screen's
    # visible frame, never a width computed from the grid — and a second zoom
    # returns the frame the window came from, so the icon size never changes.
    local zx zy zw zh vw vh bx by bw bh ax ay aw ah
    control deck-frame "$WORK/deck-zoom-frame-before.txt" \
        && read -r bx by bw bh < "$WORK/deck-zoom-frame-before.txt" \
        || bad "DECK the frame before the standard zoom: $CONTROL_REPLY"
    if control deckzoomwindow; then
        sleep 2
        if control deck-frame "$WORK/deck-zoom-frame.txt" \
            && read -r zx zy zw zh < "$WORK/deck-zoom-frame.txt" \
            && control deck-screen "$WORK/deck-screen.txt" \
            && read -r vw vh < "$WORK/deck-screen.txt"; then
            if [ "$zw" -ge $(( vw - 2 )) ] && [ "$zw" -le $(( vw + 2 )) ] \
                && [ "$zh" -ge $(( vh - 2 )) ] && [ "$zh" -le $(( vh + 2 )) ]; then
                ok "[DECK-24] the standard zoom took the Deck to the screen's visible frame ${zw}x${zh}"
            else
                bad "[DECK-24] the standard zoom took the Deck to ${zw}x${zh}, not the ${vw}x${vh} visible frame"
            fi
            if control deckzoomwindow; then
                sleep 2
                if control deck-frame "$WORK/deck-zoom-frame-back.txt" \
                    && read -r ax ay aw ah < "$WORK/deck-zoom-frame-back.txt"; then
                    if [ "$ax" -ge $(( bx - 2 )) ] && [ "$ax" -le $(( bx + 2 )) ] \
                        && [ "$ay" -ge $(( by - 2 )) ] && [ "$ay" -le $(( by + 2 )) ] \
                        && [ "$aw" -ge $(( bw - 2 )) ] && [ "$aw" -le $(( bw + 2 )) ] \
                        && [ "$ah" -ge $(( bh - 2 )) ] && [ "$ah" -le $(( bh + 2 )) ]; then
                        ok "[DECK-24] a second zoom returned the frame it came from (${aw}x${ah} at ${ax},${ay})"
                    else
                        bad "[DECK-24] a second zoom returned ${aw}x${ah} at ${ax},${ay}, not the ${bw}x${bh} at ${bx},${by} it came from"
                    fi
                else
                    bad "DECK the frame after the second standard zoom: $CONTROL_REPLY"
                fi
            else
                bad "DECK the second deckzoomwindow: $CONTROL_REPLY"
            fi
        else
            bad "DECK deckzoomwindow's frame: $CONTROL_REPLY"
        fi
    else
        bad "DECK deckzoomwindow: $CONTROL_REPLY"
    fi
    # DECK-6: the icon size is an explicit, stored choice. ⌘0 returns to the
    # default, 125 %; ⌘+ steps it while the Deck is key; the same key with a
    # stream window key belongs to that window's density and must leave the
    # Deck's choice alone.
    control deckzoom 1.5 >/dev/null || bad "DECK deckzoom 1.5 (DECK-6): $CONTROL_REPLY"
    control deckfocus grid >/dev/null || bad "DECK deckfocus (DECK-6 ⌘0): $CONTROL_REPLY"
    sleep 0.3
    control key cmd+0 || bad "DECK key cmd+0 (DECK-6): $CONTROL_REPLY"
    sleep 0.6
    control deck-size 1500 900 >/dev/null || bad "DECK deck-size 1500 (DECK-6 ⌘0): $CONTROL_REPLY"
    sleep 0.6
    if [ "$(deck_stored_zoom)" = "1.25" ]; then
        ok "[DECK-6] ⌘0 returned the Deck's icon size from 150 % to the default 125 %"
    else
        bad "[DECK-6] ⌘0 left the icon size at $(deck_stored_zoom)"
    fi
    control deckzoom 1 >/dev/null || bad "DECK deckzoom 1 (DECK-6): $CONTROL_REPLY"
    sleep 0.3
    control key cmd+= || bad "DECK key cmd+= (DECK-6): $CONTROL_REPLY"
    sleep 0.6
    control deck-size 1500 900 >/dev/null || bad "DECK deck-size 1500 (DECK-6): $CONTROL_REPLY"
    sleep 0.6
    if [ "$(deck_stored_zoom)" = "1.25" ]; then
        ok "[DECK-6] ⌘+ stepped the Deck's icon size to 125%"
    else
        bad "[DECK-6] ⌘+ left the icon size at $(deck_stored_zoom)"
    fi
    # The same window the ⌘F check below opens; it carries the chrome state
    # that check waits for, and the raise there finds the file already written.
    control open --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" >/dev/null \
        || bad "DECK open settings (DECK-6): $CONTROL_REPLY"
    sleep 2
    control key cmd+= || bad "DECK key cmd+= with a stream window key (DECK-6): $CONTROL_REPLY"
    sleep 0.6
    control deck-size 1500 900 >/dev/null || bad "DECK deck-size 1500 (DECK-6 stream): $CONTROL_REPLY"
    sleep 0.6
    if [ "$(deck_stored_zoom)" = "1.25" ]; then
        ok "[DECK-6] with a stream window key ⌘+ left the Deck's 125% alone"
    else
        bad "[DECK-6] a stream window's ⌘+ changed the Deck's icon size to $(deck_stored_zoom)"
    fi
    # The stream window's own density: ⌘0 clears the override this check made.
    control key cmd+0 >/dev/null || bad "DECK key cmd+0 (stream density): $CONTROL_REPLY"
    control deckzoom 1 >/dev/null || bad "DECK deckzoom 1 (DECK-6 restore): $CONTROL_REPLY"
    control deck-size 760 600 || bad "DECK deck-size 760 600 (wide checks): $CONTROL_REPLY"

    # ⌘F is the Deck's Find (focus the search field, select its text) and the
    # phone app's find-in-page when a stream window is key: a real key event
    # through the application's own dispatch (menu equivalents, local monitors,
    # the key window's responder chain), never a shortcut that calls the action.
    # ⌘K stays the app-wide Find Apps.
    local n
    for n in typed before after help stream after-k; do rm -f "$WORK/deck-search-$n.json"; done
    deck_search() {
        control decksearch "$WORK/deck-search-$1.json" || bad "DECK decksearch $1: $CONTROL_REPLY"
    }
    # Setup: text already in the field, then the field left unfocused. The ⌘F
    # press below is the real key event under test; this only stages the text.
    control deckfocus search || bad "DECK deckfocus search: $CONTROL_REPLY"
    control deckquery set || bad "DECK deckquery: $CONTROL_REPLY"
    sleep 0.3
    deck_search typed
    python3 - "$WORK/deck-search-typed.json" <<'PY' && ok "DECK setup: the search field holds text" \
        || bad "DECK setup: the search field has no text"
import json, sys
root = json.load(open(sys.argv[1]))
if root["text"] != "set":
    print(root); sys.exit(1)
PY
    control deckfocus grid || bad "DECK deckfocus grid: $CONTROL_REPLY"
    deck_search before
    python3 - "$WORK/deck-search-before.json" <<'PY' && ok "DECK setup: the search field is not focused and still holds the text" \
        || bad "DECK setup: the search field is focused before ⌘F"
import json, sys
root = json.load(open(sys.argv[1]))
if root["focused"] or root["text"] != "set":
    print(root); sys.exit(1)
PY
    control key cmd+f || bad "DECK key cmd+f: $CONTROL_REPLY"
    sleep 0.5
    deck_search after
    python3 - "$WORK/deck-search-after.json" <<'PY' && ok "[DECK-9] ⌘F focuses the search field and selects its text" \
        || bad "[DECK-9] ⌘F did not leave the search field focused with its text selected"
import json, sys
root = json.load(open(sys.argv[1]))
if not root["focused"]:
    print("not focused:", root); sys.exit(1)
if root["text"] != "set" or root["selection"] != [0, 3]:
    print("text/selection:", root["text"], root["selection"]); sys.exit(1)
PY
    # ⌘F is deliberately not a menu item (a menu item would eat it in every
    # stream window), so the field's own help tag and AX help have to name it
    # (CONV-MAC-06, misses.md M4).
    deck_search help
    python3 - "$WORK/deck-search-help.json" <<'PY' && ok "[DECK-9] the search field's help tag and AX help name ⌘F (CONV-MAC-06)" \
        || bad "[DECK-9] the search field's help does not name ⌘F, so nothing tells a person the key"
import json, sys
root = json.load(open(sys.argv[1]))
if root["tooltip"] != "Find (⌘F)" or root["help"] != "Find (⌘F)":
    print("tooltip:", root["tooltip"], "help:", root["help"]); sys.exit(1)
PY
    # A stream window is key: the same ⌘F belongs to the phone's app.
    control open --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
        || bad "DECK shared app: opening a stream window answered '$CONTROL_REPLY'"
    wait_until 20 grep -q "style=" "$WORK/chrome.txt" || bad "DECK no stream window for the ⌘F check"
    sleep 1
    deck_search stream
    python3 - "$WORK/deck-search-stream.json" <<'PY' && ok "[DECK-9] the stream window is key and the Deck search is not focused" \
        || bad "[DECK-9] the Deck search field took focus with a stream window key"
import json, sys
root = json.load(open(sys.argv[1]))
if root["focused"] or root["keyWindow"] != "other":
    print(root); sys.exit(1)
PY
    control key cmd+f || bad "DECK key cmd+f with a stream window: $CONTROL_REPLY"
    wait_until 10 grep -q '"kind":"key","stream":1,"action":0,"keycode":34,"meta":12288' "$WORK/events.jsonl" \
        && ok "[DECK-9] ⌘F with a stream window key reached the phone as meta+F" \
        || bad "[DECK-9] ⌘F with a stream window key did not reach the phone ($(grep '"kind":"key"' "$WORK/events.jsonl" | tail -1))"
    deck_search after-k
    python3 - "$WORK/deck-search-after-k.json" <<'PY' && ok "[DECK-9] the Deck search field stayed out of the stream window's ⌘F" \
        || bad "[DECK-9] the Deck search field took the stream window's ⌘F"
import json, sys
root = json.load(open(sys.argv[1]))
if root["focused"] or root["keyWindow"] != "other":
    print(root); sys.exit(1)
PY
    # ⌘K still brings the Deck up and focuses search from anywhere.
    control key cmd+k || bad "DECK key cmd+k: $CONTROL_REPLY"
    sleep 0.5
    deck_search after-k2
    python3 - "$WORK/deck-search-after-k2.json" <<'PY' && ok "[DECK-10] ⌘K still brings the Deck up and focuses search" \
        || bad "[DECK-10] ⌘K did not bring the Deck up with search focused"
import json, sys
root = json.load(open(sys.argv[1]))
if not root["focused"] or root["keyWindow"] != "deck":
    print(root); sys.exit(1)
PY
    control open --close-stream 1:0 --debug-chrome-state "$WORK/chrome.txt" \
        || bad "DECK shared app: closing the stream window answered '$CONTROL_REPLY'"
    # DECK-7 click-through: the rail's overlay fills the container so it can
    # clip the growing rail. A click on a last-column cell inside that frame but
    # off the rail must still reach the cell. It opens a stream, so it runs
    # after the ⌘F/⌘K steps (which expect the first stream) and before the
    # popover; the frame check at the end of the run stops the app.
    # The stream closed above tears down in its own time: resizing the Deck
    # under its teardown stalls the control channel, so settle first and do
    # not resize.
    sleep 4
    control deckquery "" || bad "DECK deckquery (click-through): $CONTROL_REPLY"
    sleep 0.5
    control deck-rail A || bad "DECK deck-rail A (click-through): $CONTROL_REPLY"
    sleep 1
    local opens_before
    opens_before="$(count_events '"t":"window.open"' | head -1)"
    control deckfocus grid || bad "DECK deckfocus grid (click-through): $CONTROL_REPLY"
    # The Deck is 760 pt wide: 6 columns, so the sixth cell of the first row is
    # in the last column, under the overlay's frame and off the rail.
    control deckclick Authenticator 5 \
        && ok "[DECK-7] the last-column cell took a click through the rail's overlay" \
        || bad "[DECK-7] deckclick Authenticator 5: $CONTROL_REPLY"
    wait_until 20 [ "$(count_events '"t":"window.open"' | head -1)" -gt "$opens_before" ] \
        && ok "[DECK-7] the click through the overlay opened the app" \
        || bad "[DECK-7] the click through the overlay opened nothing"

    # The status pill opens the same phone controls in a popover (docs/DESIGN.md
    # "Deck"): one component, P3's tiles, and no Settings/Quit footer (the Deck
    # has its own gear and the app menu has both). Its DND tile is the real
    # control — the click reaches the phone.
    control deckpanel || bad "DECK deckpanel: $CONTROL_REPLY"
    # The popover presents on the next run-loop turns and is its own window.
    rm -f "$WORK/deck-panel.json"
    local tries=20
    while [ "$tries" -gt 0 ]; do
        control paneldump deck "$WORK/deck-panel.json" >/dev/null 2>&1 && break
        tries=$((tries - 1)); sleep 0.5
    done
    if [ ! -s "$WORK/deck-panel.json" ]; then
        control panelwindows "$WORK/deck-windows.txt" >/dev/null 2>&1
        bad "DECK no panel dump from the popover ($(tr '\n' '|' < "$WORK/deck-windows.txt" 2>/dev/null))"
    fi
    python3 - "$WORK/deck-panel.json" <<'PY' && ok "[DECK-20] the popover hosts the shared panel (300 pt, the same items)" \
        || bad "[DECK-20] the popover is not the shared panel"
import json, sys
root = json.load(open(sys.argv[1]))
if root["width"] != 300:
    print("width:", root["width"]); sys.exit(1)
if not root["mapped"]:
    print("items:", len(root["items"]), "controls:", len(root["controls"])); sys.exit(1)
kinds = [row["kind"] for row in root["items"]]
want = ["volume", "dnd", "ringer", "ring", "screen", "phoneScreen", "findApps"]
if kinds != want:
    print("the Deck popover items:", kinds); sys.exit(1)
if "settings" in kinds or "quit" in kinds:
    print("the Deck popover kept the menu bar footer:", kinds); sys.exit(1)
PY
    local dnd_before dnd_after
    dnd_before="$(grep -c '"ev":"dnd"' "$WORK/events.jsonl" 2>/dev/null || echo 0)"
    control panelclick deck panel.dnd || bad "DECK the popover's DND click: $CONTROL_REPLY"
    dnd_after() { grep -c '"ev":"dnd"' "$WORK/events.jsonl" 2>/dev/null || echo 0; }
    wait_until 20 [ "$(dnd_after)" -gt "$dnd_before" ] \
        && ok "[DECK-20] clicking the popover's DND tile reached the phone ($(grep -o '"ev":"dnd"[^}]*' "$WORK/events.jsonl" 2>/dev/null | tail -1))" \
        || bad "[DECK-20] the popover's DND tile sent no new phone.dnd"

    # The visual record for DECK-4/DECK-24 (the reviewer looks before the
    # person does): the Deck at the sizes the brief names, from the run's own
    # display, light and dark. The 125 % row sets the grid's zoom the way ⌘+
    # does, and the last row is the standard zoom's own frame. Each appearance
    # is the app's own override (the person's system setting is never touched),
    # and each is a fresh launch: the shared app follows the system's
    # appearance otherwise.
    local shotdir="$WORK/deck-wide" shotlook deck_id lists_before
    mkdir -p "$shotdir"
    # The popover from DECK-20 would sit over the grid, and a reconnecting link
    # dims the whole content: the record is the connected Deck alone.
    control deckpanelclose
    sleep 0.5
    deck_linked() {
        [ "$(grep -o '"state":"[a-z_]*"' "$WORK/events.jsonl" 2>/dev/null | tail -1)" = '"state":"auth_ok"' ]
    }
    deck_shot() {
        wait_until 15 deck_linked
        deck_id="$(await_window '$4 >= 600')" \
            && screencapture -x -l"$deck_id" "$shotdir/$1.png" >/dev/null 2>&1 \
            && say "shot: $shotdir/$1.png" \
            || bad "DECK no Deck window for the shot $1"
    }
    deck_size() {  # deck_size WIDTH HEIGHT SHOT_NAME
        control deck-size "$1" "$2" >/dev/null || bad "DECK deck-size $1 $2 ($3): $CONTROL_REPLY"
        sleep 1.5
        deck_shot "$3"
    }
    deck_row() {
        shotlook="$1"
        control deckzoom 1 >/dev/null || bad "DECK deckzoom 1: $CONTROL_REPLY"
        deck_size 760 600 "wide-760x600-$shotlook"
        deck_size 1440 900 "wide-1440x900-$shotlook"
        deck_size 1500 900 "wide-1500x900-$shotlook"
        deck_size 1960 1100 "wide-1960x1100-$shotlook"
        control deckzoom 1.25 >/dev/null || bad "DECK deckzoom 1.25: $CONTROL_REPLY"
        deck_size 1000 625 "wide-1000x625-125-$shotlook"
        control deckzoom 1 >/dev/null || bad "DECK deckzoom 1: $CONTROL_REPLY"
        control deck-size 1960 1100 >/dev/null || bad "DECK deck-size 1960 1100 (zoom): $CONTROL_REPLY"
        sleep 1
        control deckzoomwindow >/dev/null || bad "DECK deckzoomwindow (shot): $CONTROL_REPLY"
        sleep 2
        deck_shot "wide-after-zoom-$shotlook"
    }
    apps_asked() { [ "$(count_events '"t":"apps.list"')" -gt "$lists_before" ]; }
    # deck_appearance light|dark: a fresh shared app in that appearance. It is
    # killed by its own pid first: stop_app only resets it, and a second
    # instance would wait for the phone's one session.
    deck_appearance() {
        kill_e2e_app
        SHARED_PID=""
        lists_before="$(count_events '"t":"apps.list"')"
        launch_shared --connect "127.0.0.1:$PORT" --appearance "$1"
        if wait_until 30 apps_asked; then
            ok "DECK the $1 Deck came up and asked for its apps"
        else
            bad "DECK the $1 Deck never asked for its apps"
        fi
        sleep 3
        control deckpanelclose >/dev/null
    }
    deck_appearance light
    deck_row light
    deck_appearance dark
    deck_row dark
    control deckzoom 1 >/dev/null
    kill_e2e_app
    SHARED_PID=""

    # DECK-19/CONV-MAC-12: does the Deck remember its frame across a launch?
    # Resize it, quit the way ⌘Q does, relaunch and read the frame again.
    stop_app
    kill_e2e_app
    wait_until 5 [ -z "$(e2e_app_pids)" ] || kill_e2e_app
    local frame_dir="$WORK/frames"
    rm -rf "$frame_dir"
    mkdir -p "$frame_dir"
    frame_control() {
        local fdir="$frame_dir" fname
        CONTROL_SEQ=$((CONTROL_SEQ + 1))
        fname="f$CONTROL_SEQ"
        printf '%s\n' "$*" > "$fdir/$fname.tmp" && mv "$fdir/$fname.tmp" "$fdir/$fname.cmd"
        if ! wait_until 10 [ -s "$fdir/$fname.done" ]; then
            CONTROL_REPLY="no answer in 10 s"
            return 1
        fi
        CONTROL_REPLY="$(cat "$fdir/$fname.done")"
        rm -f "$fdir/$fname.done"
        [ "$CONTROL_REPLY" = "ok" ]
    }
    frame_app_gone() { ! kill -0 "$APP_PID" 2>/dev/null; }
    # The Deck window is built with the app: wait for it before resizing.
    frame_wait_deck() {
        local tries=40
        while [ "$tries" -gt 0 ]; do
            frame_control deck-frame "$1" && return 0
            tries=$((tries - 1))
            sleep 0.25
        done
        return 1
    }
    launch --connect "127.0.0.1:$PORT" --debug-control "$frame_dir" --quit-after 60
    frame_wait_deck "$WORK/deck-frame-0.txt" || bad "DECK frame: the Deck gave no frame"
    frame_control deck-size 1000 700 || bad "DECK frame: deck-size 1000 700: $CONTROL_REPLY"
    frame_control deck-move 1700 300 || bad "DECK frame: deck-move 1700 300: $CONTROL_REPLY"
    sleep 1
    frame_control deck-frame "$WORK/deck-frame-1.txt" || bad "DECK frame: the resized Deck gave no frame"
    frame_control screens "$WORK/deck-screens-1.txt" || bad "DECK frame: no screen report before the quit"
    printf 'quit\n' > "$frame_dir/quit.cmd"
    wait_until 10 frame_app_gone || bad "DECK frame: the app did not quit"
    wait "$APP_PID" 2>/dev/null
    launch --connect "127.0.0.1:$PORT" --debug-control "$frame_dir" --quit-after 40
    frame_wait_deck "$WORK/deck-frame-2.txt" || bad "DECK frame: the relaunched Deck gave no frame"
    # The opening window is placed on its first render: read it once it has
    # settled rather than in the middle of that.
    sleep 1
    frame_control deck-frame "$WORK/deck-frame-2.txt" || bad "DECK frame: the relaunched Deck gave no frame"
    frame_control screens "$WORK/deck-screens-2.txt" || bad "DECK frame: no screen report after the relaunch"
    say "DECK frame before quit: $(cat "$WORK/deck-frame-1.txt" 2>/dev/null); $(tr '\n' ' ' < "$WORK/deck-screens-1.txt" 2>/dev/null)"
    say "DECK frame after relaunch: $(cat "$WORK/deck-frame-2.txt" 2>/dev/null); $(tr '\n' ' ' < "$WORK/deck-screens-2.txt" 2>/dev/null)"
    if python3 - "$WORK/deck-frame-1.txt" "$WORK/deck-frame-2.txt" <<'PY'
import sys
before = [int(v) for v in open(sys.argv[1]).read().split()]
after = [int(v) for v in open(sys.argv[2]).read().split()]
if len(before) != 4 or len(after) != 4:
    print(before, after); sys.exit(1)
if any(abs(a - b) > 2 for a, b in zip(before, after)):
    print("before:", before, "after:", after); sys.exit(1)
PY
    then
        ok "[DECK-19] the Deck came back at the frame it had (within 2 pt, $(cat "$WORK/deck-frame-2.txt"))"
    else
        bad "[DECK-19] the Deck did not remember its frame (before $(cat "$WORK/deck-frame-1.txt" 2>/dev/null), after $(cat "$WORK/deck-frame-2.txt" 2>/dev/null))"
    fi
    stop_app
}
