# shellcheck shell=bash
# e2e/deck.sh — the Deck: deckstart and deck.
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

    FAKE_ARGS="--demo-apps 40" start_fake || return 1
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
        python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("status") == "Out of reach" else 1)' \
            "$WORK/deckstart-panel.json"
    }
    if wait_until 60 deck_offline; then
        ok "[DECK-31] the deck says Out of reach when the phone is away"
        control deckpanelclose >/dev/null
        sleep 1
        shot_deck "deckstart-offline-dark"
    else
        bad "[DECK-31] the deck never said Out of reach ($(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status"))' "$WORK/deckstart-panel.json" 2>/dev/null))"
    fi
    stop_app
    stop_fakephone
}

check_deck() {
    clean
    # The grid's fixtures (v105's empty slot): one package with two launcher
    # activities, and one entry with no label at all.
    # A full grid (200 apps, more than the person's phone) like theirs: the
    # zoom cost grows with the number of cells the grid lays out.
    FAKE_ARGS="--dup-launcher --no-label-app com.spotify.music --demo-apps 200 --foreground-pkg none" start_fake || return 1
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
    # Put the Deck back on its default size for the visual record.
    control deck-size 760 600 || bad "DECK deck-size 760: $CONTROL_REPLY"

    # The deckMode transition (welcome -> grid) settles; a capture too early
    # shows both states overlapped, which is useless as the visual record.
    sleep 3
    local deck="$WORK/deck-grid.png" id
    if id="$(await_window '$4 >= 600')" && screencapture -x -l"$id" "$deck"; then
        ok "DECK grid captured: $deck"
    else
        bad "DECK no Deck window to capture"
    fi

    # DECK-4 on the person's wide window: at 1960 pt the tiles keep their size,
    # the block stays at the 880 pt cap with equal margins. The window may
    # be wider than the run's display: the layout follows the width it is given,
    # not what the screen can show.
    if control deck-size 1960 1100 >/dev/null; then
        if geometry="$(python3 "$MACOS/scripts/deck-geometry.py" "$WORK/deck-grid.jsonl" 1960 8 20)"; then
            ok "[DECK-4] at 1960 pt the tiles keep their size, the block is capped with equal margins ($geometry)"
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
    sleep 4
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
