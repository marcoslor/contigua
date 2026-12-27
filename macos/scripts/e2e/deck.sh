# shellcheck shell=bash
# e2e/deck.sh — the Deck: deckstart and deck.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- DECK: the app grid's icon kinds ---------------------------------------
icons_kind() { grep '"ev":"icon"' "$WORK/events.jsonl" 2>/dev/null | grep -c "$1" || true; }

have_layered_icons() { [ "$(icons_kind '"layers":true')" -ge 4 ]; }
have_flat_icons() { [ "$(icons_kind '"layers":false')" -ge 5 ]; }

# check_deck — the grid gets both kinds of icon the phone can send: fakephone
# answers fg/bg layers for every 3rd app and a flat PNG for the rest. The Deck
# shows both without errors and the grid is captured for the human (glass is
# judged by eye in .work/glass/; this check only asserts the wire and the
# log say both kinds arrived).
# --- The apps on the first page (DECK-26, DECK-28, DECK-29, DECK-31) --------
#
# Pins are seeded through the Pin item's own controller call (a quiet run cannot
# click a context menu) and must survive a relaunch: ⌘1 opens the first of them.
# The shots are the visual record for the reviewer.
check_deckstart() {
    clean
    local shots="$SHOTS/deckstart"
    local -a pins=(com.spotify.music com.android.camera2 com.google.android.gm com.android.dialer
                   com.google.android.apps.messaging com.google.android.apps.maps
                   com.android.vending org.telegram.messenger)
    mkdir -p "$shots" "$WORK-control"

    FAKE_ARGS="--demo-apps 40" start_fake || return 1
    FAKE_ARGS=""

    deckstart_launch() {
        [ -n "${APP_PID:-}" ] && kill -0 "$APP_PID" 2>/dev/null && stop_app
        sleep 1
        launch --debug-control "$WORK-control" --connect "127.0.0.1:$PORT" --quit-after 600
        wait_until 30 events_have '"t":"apps.list"' || bad "DECKSTART no apps.list"
        sleep 2
    }
    shot_deck() {  # shot_deck NAME
        local id
        id="$(await_window '$4 >= 600')" \
            && screencapture -x -l"$id" "$shots/$1.png" >/dev/null 2>&1 \
            && say "shot: $shots/$1.png" \
            || bad "DECKSTART no Deck window for $1"
    }

    deckstart_launch
    local n
    for n in "${pins[@]}"; do
        control deckpin "$n" || bad "DECKSTART deckpin $n: $CONTROL_REPLY"
    done
    # The ninth pin: the item is disabled; the action refuses it too.
    if control deckpin com.google.android.youtube; then
        bad "[DECK-28] a ninth pin was taken"
    else
        ok "[DECK-28] the ninth pin is refused ($CONTROL_REPLY)"
    fi
    control deck-size 760 600 >/dev/null || bad "DECKSTART deck-size 760: $CONTROL_REPLY"
    sleep 1
    shot_deck "deckstart-760"
    control deckpage apps >/dev/null || bad "DECKSTART deckpage apps: $CONTROL_REPLY"
    sleep 1
    shot_deck "deckstart-list"

    # The pins are this Mac's: a relaunch still has them, and ⌘1 is the first.
    deckstart_launch
    control deckfocus grid >/dev/null || bad "DECKSTART deckfocus: $CONTROL_REPLY"
    control key cmd+1 || bad "DECKSTART key cmd+1: $CONTROL_REPLY"
    if wait_until 15 events_have '"t":"window.open"'; then
        if grep '"t":"window.open"' "$WORK/events.jsonl" | tail -1 | grep -qF 'com.spotify.music'; then
            ok "[DECK-28] [DECK-29] after a relaunch ⌘1 opened the first pin"
        else
            bad "[DECK-29] ⌘1 opened $(grep '"t":"window.open"' "$WORK/events.jsonl" | tail -1)"
        fi
    else
        bad "[DECK-29] ⌘1 opened nothing"
    fi
    control open --close-stream 1:0 >/dev/null 2>&1 || true
    sleep 2

    # [DECK-31] Offline dims the apps as one: the page says Out of reach (the
    # shot is the record).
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
        shot_deck "deckstart-offline"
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
    # A full list (200 apps, more than the person's phone) like theirs.
    FAKE_ARGS="--dup-launcher --no-label-app com.spotify.music --demo-apps 200 --foreground-pkg none" start_fake || return 1
    FAKE_ARGS=""
    # The shared app's own launch: the checks after this one use it.
    launch_shared --connect "127.0.0.1:$PORT" --debug-deck-grid "$WORK/deck-grid.jsonl"
    wait_until 30 events_have '"t":"apps.list"' \
        && ok "[DECK-1] the app list was requested" || bad "[DECK-1] no apps.list"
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

    # Put the Deck back on its first page and its default size for the record.
    control deckpage catchUp || bad "DECK deckpage catchUp: $CONTROL_REPLY"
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

    # DECK-24: the green button's zoom (NSWindow.zoom, the same path a
    # title-bar double-click takes) takes the window to its largest size, and a
    # second zoom returns the frame the window came from.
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
            if [ "$zw" -ge 898 ] && [ "$zw" -le 902 ] && [ "$zh" -ge 656 ] && [ "$zh" -le 664 ]; then
                ok "[DECK-24] the standard zoom took the Deck to its largest size ${zw}x${zh}"
            else
                bad "[DECK-24] the standard zoom took the Deck to ${zw}x${zh}, not 900x660 (visible frame ${vw}x${vh})"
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
    # A stream window for the ⌘F check below; it writes the chrome state that
    # check waits for.
    control open --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" >/dev/null \
        || bad "DECK open settings: $CONTROL_REPLY"
    sleep 2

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
    frame_control deck-size 860 620 || bad "DECK frame: deck-size 860 620: $CONTROL_REPLY"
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
