# shellcheck shell=bash
# e2e/chrome.sh — the stream window's chrome (C14): chrome, bar-title,
# cover-bar-dark/-light, styles-shots and styles-fullscreen.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- C14: window chrome ----------------------------------------------------

# window_opens_resizes — "open=WxH resizes=N" for stream 1, from the phone's log.
window_opens_resizes() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys

opened, resizes = None, 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if not isinstance(msg, dict) or msg.get("stream") != 1:
        continue
    if msg.get("t") == "window.open" and opened is None:
        opened = "%dx%d" % (msg["w"], msg["h"])
    if msg.get("t") == "window.resize":
        resizes += 1
print("open=%s resizes=%d" % (opened, resizes))
PY
}

# resize_sizes — every distinct "WxH" of stream 1's window.resize messages.
resize_sizes() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys

sizes = set()
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("stream") == 1 and msg.get("t") == "window.resize":
        sizes.add("%dx%d" % (msg["w"], msg["h"]))
print(",".join(sorted(sizes)) if sizes else "none")
PY
}

# bar_band_opacity <png> <w-pt> <h-pt> — the title bar band's opacity in a window
# capture (screencapture -o -l keeps the window's alpha): the lowest alpha of
# the band's sampled pixels (4..24 pt down, 20 pt in from each side) and the
# percentage below 250. A window capture holds the window's pixels alone, so a
# see-through bar shows as low alpha there, never as the desktop's colour.
bar_band_opacity() {
    python3 - "$@" <<'PY'
import subprocess, sys
path, wpt, hpt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
size = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                       "-of", "csv=p=0", path], capture_output=True, text=True).stdout.strip().split(",")
w, h = int(size[0]), int(size[1])
scale = w / wpt
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgba", "-"],
                     capture_output=True).stdout
low = 255
count = clear = 0
for y in range(int(4 * scale), int(24 * scale), max(1, int(scale))):
    for x in range(int(20 * scale), w - int(20 * scale), max(1, int(2 * scale))):
        a = raw[(y * w + x) * 4 + 3]
        count += 1
        low = min(low, a)
        if a < 250:
            clear += 1
print("min_alpha=%d clear=%d" % (low, round(100 * clear / max(count, 1))))
PY
}

# frame_strip_spread <png> <w-pt> <h-pt> — the Framed frame's four 3 pt
# margins and the picture between them: each margin is material (little
# variation), the picture is the live stream (spread >= 40).
frame_strip_spread() {
    python3 - "$@" <<'PY'
import subprocess, sys
path, wpt, hpt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
size = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                       "-of", "csv=p=0", path], capture_output=True, text=True).stdout.strip().split(",")
w, h = int(size[0]), int(size[1])
scale = w / wpt
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                     capture_output=True).stdout
def spread(pixels):
    lo, hi = [255] * 3, [0] * 3
    for i in pixels:
        for c in range(3):
            v = raw[i + c]
            lo[c] = min(lo[c], v); hi[c] = max(hi[c], v)
    return max(hi[c] - lo[c] for c in range(3))
def row(y, xs):
    return [(int(y) * w + int(x)) * 3 for x in xs]
def col(x, ys):
    return [(int(y) * w + int(x)) * 3 for y in ys]
xs = range(int(120 * scale), w - int(120 * scale), 4)
ys = range(int(80 * scale), h - int(80 * scale), 4)
left = spread(col(int(3 * scale), ys))
right = spread(col(w - int(3 * scale) - 1, ys))
top = spread(row(int(3 * scale), xs))
bottom = spread(row(h - int(3 * scale) - 1, xs))
mid = spread(row(h // 2, range(int(20 * scale), w - int(20 * scale), 4)))
def mark(value, limit):
    return "ok" if value <= limit else "bad"
print("left=%s(%d) right=%s(%d) top=%s(%d) bottom=%s(%d) mid=%s(%d)"
      % (mark(left, 30), left, mark(right, 30), right, mark(top, 30), top,
         mark(bottom, 30), bottom, "ok" if mid >= 40 else "bad", mid))
PY
}

# stream_spread <png> <w-pt> <h-pt> — "NN": how much colour varies across the
# picture's mid row. A live fake app's columns move the row apart; a blank
# stream (hidden video layer) reads 0.
stream_spread() {
    python3 - "$@" <<'PY'
import subprocess, sys
path, wpt, hpt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
size = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height",
                       "-of", "csv=p=0", path], capture_output=True, text=True).stdout.strip().split(",")
w, h = int(size[0]), int(size[1])
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                     capture_output=True).stdout
row = h // 2
cols = range(int(w * 0.2), int(w * 0.9), 4)
lo, hi = [255] * 3, [0] * 3
for x in cols:
    i = (row * w + x) * 3
    pixel = tuple(raw[i:i + 3])
    for c, v in enumerate(pixel):
        lo[c] = min(lo[c], v); hi[c] = max(hi[c], v)
print(max(hi[c] - lo[c] for c in range(3)))
PY
}

# edge_pixels <png> <width-pt> <height-pt> — the window's own pixels just inside
# its left, right and bottom edges, as "left=… right=… bottom=…" with each
# "backdrop" or "stream".
edge_pixels() {
    python3 - "$@" <<'PY'
import subprocess, sys
path, wpt, hpt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
size = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", path],
                      capture_output=True, text=True).stdout.strip().split(",")
w, h = int(size[0]), int(size[1])
scale = w / wpt
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                     capture_output=True).stdout
def kind(x, y):
    i = (int(y) * w + int(x)) * 3
    r, g, b = raw[i], raw[i + 1], raw[i + 2]
    # The backdrop is (46, 115, 217); the samples avoid the test pattern's blue bar.
    return "backdrop" if b > 170 and r < 110 and g < 160 else "stream"
mid = h - 300 * scale
print("left=%s right=%s bottom=%s" % (kind(2 * scale, mid), kind(w - 2 * scale - 1, mid),
                                      kind(w / 10, h - 2 * scale - 1)))
PY
}

# edge_kinds <png> <w-pt> <h-pt> <bar-pt> — the window's own pixels just inside
# its left, right, bottom and (just under the bar) top edges, as "left=… right=…
# bottom=… top=…" with each "backdrop", "black" or "stream". <h-pt> is the whole
# window, bar included; <bar-pt> is the Compact bar's height (0 without one).
# Black is the video layer's own letterbox (the live-resize fill's opposite).
edge_kinds() {
    python3 - "$@" <<'PY'
import subprocess, sys
path, wpt, hpt, barpt = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
size = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", path],
                      capture_output=True, text=True).stdout.strip().split(",")
w, h = int(size[0]), int(size[1])
scale = w / wpt
raw = subprocess.run(["ffmpeg", "-v", "error", "-i", path, "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
                     capture_output=True).stdout
def kind(x, y):
    i = (int(y) * w + int(x)) * 3
    r, g, b = raw[i], raw[i + 1], raw[i + 2]
    # The backdrop is (46, 115, 217); the samples avoid the patterns' dark bars.
    if b > 170 and r < 110 and g < 160:
        return "backdrop"
    if max(r, g, b) < 40:
        return "black"
    return "stream"
mid = (barpt + (hpt - barpt) / 2) * scale
print("left=%s right=%s bottom=%s top=%s" % (
    kind(2 * scale, mid), kind(w - 2 * scale - 1, mid),
    kind(w / 10, h - 2 * scale - 1), kind(w / 10, (barpt + 2) * scale)))
PY
}

# last_resize_width — the width of the last window.resize for stream 1 (0 if none).
last_resize_width() {
    python3 - "$WORK/events.jsonl" <<'PY' || true
import json, sys

width = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("stream") == 1 and msg.get("t") == "window.resize":
        width = msg["w"]
print(width)
PY
}
resize_width_is() { [ "$(last_resize_width)" = "$1" ]; }

# win_size <id> <w> <h> — a function, so wait_until re-evaluates it per poll.
win_size() {
    windows | awk -v id="$1" '$1 == id {print $4, $5}' | head -1 | grep -qx "$2 $3"
}

# win_y <id> — the window's top edge y (CG), re-evaluated per poll.
win_y() {
    windows | awk -v id="$1" '$1 == id {print $3}' | head -1
}

# window_gone <id> — true once the window left the on-screen window list.
window_gone() {
    ! windows | awk -v id="$1" '$1 == id { found = 1 } END { exit found ? 1 : 0 }'
}

# check_chrome — the chrome by style (WindowStyle.swift). Compact: a standard
# titled window, the 900x600 pt stream under AppKit's own opaque title bar
# (the system's title and lights), the picture right under it and nothing at
# the sides or bottom. Framed: the stream inside the 38/5/5/5 pt frame. The
# virtual display (window.open of the 900x600 pt stream at the run's backing
# scale — 1792x1200 at 2x, 896x592 at 1x — every window.resize at that size)
# never changes with the style or while switching. Immersive: the window is
# exactly the stream; a click in the 72x32 hot zone before the dwell reaches
# the app as ordinary touch, a rest shows the dwell pill (the traffic lights on
# screen), a click on the minimise light minimises the window and no touch
# reaches the phone from the chrome. ⌥⌘F cycles Framed → Compact → Immersive:
# the window grows or shrinks by the difference in the styles' chrome; with
# the window right at the top of the screen it moves down by just that
# overflow; the choice lands under chrome.style.<package>. A right-edge drag
# resizes the window and the display.
check_chrome() {
    begin_shared || return 1
    rm -f "$WORK/chrome.txt"
    local on_virtual=()
    [ "$VISIBLE" = "1" ] || on_virtual=(--virtual)
    "$CGBIN" backdrop --file "$WORK/backdrop.txt" --seconds 180 ${on_virtual[@]+"${on_virtual[@]}"} &
    local backdrop=$!
    # The stream's video pixels: 900x600 pt at the run's backing scale, the
    # window's exact pixels at the encoder's 2 px alignment.
    local wake hake style_key
    wake=$((900 * RUN_SCALE)); hake=$((600 * RUN_SCALE))
    style_key="chrome.style.com.android.settings"

    # --- Compact: the stream under its band, in AppKit's transparent title bar ---
    defaults write "$DEFAULTS_SUITE" "$style_key" -string "bar"
    printf '%s\n' "hoverat 0 200" > "$WORK/chrome-compact.txt"
    open_shared --open com.android.settings --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/chrome-compact.txt" \
        || { kill "$backdrop"; return 1; }
    wait_until 30 events_have '"ev":"video","stream":1,' || { bad "C14 no video config"; kill "$backdrop"; stop_app; stop_fakephone; return 1; }
    local win compact_h titlebar
    win="$(await_window '$4 == 900 && $5 > 600 && $5 < 660')" || { bad "C14 no 900 pt Compact window over the 900x600 stream"; kill "$backdrop"; stop_app; stop_fakephone; return 1; }
    compact_h="$(windows | awk -v id="$win" '$1 == id {print $5}' | head -1)"
    titlebar=$((compact_h - 600))
    wait_until 10 chrome_frame_live || bad "C14 the Compact picture never went live: $(chrome_state)"
    chrome_has "layout:0,0,900x600" \
        && ok "[WIN-4] C14 Compact is the 900x600 pt stream under a band of AppKit's ${titlebar} pt title-bar height, nothing at the sides or bottom (900x$compact_h)" \
        || bad "[WIN-4] C14 the Compact content is not the 900x600 stream: $(chrome_state | grep -oE 'geom=.*video_gap')"
    chrome_is "style=compact lights=shown pill=hidden title_visible=no lights_managed=appkit" \
        && chrome_has " band:1" \
        && ok "[WIN-7] C14 a stored Compact choice opens with its band under AppKit's own lights" \
        || bad "[WIN-7] C14 Compact at rest: $(chrome_state)"
    wait_until 5 chrome_has " bar_title=1 " \
        && ok "[WIN-68] C14 Compact's band draws the title" \
        || bad "[WIN-68] C14 Compact has no title in its band: $(chrome_state)"
    chrome_has "can_fullscreen=1" \
        && ok "[WIN-14] C14 an app window may go full screen" \
        || bad "[WIN-14] C14 an app window lost full screen ($(chrome_state))"
    local before
    before="$(window_opens_resizes)"
    case "$before" in
        "open=${wake}x${hake} "*) ok "[WIN-5] C14 window.open is ${wake}x${hake}: the 900x600 pt stream at ${RUN_SCALE}x, no title bar in it" ;;
        *) bad "[WIN-5] C14 window.open size: $before" ;;
    esac
    chrome_has "video=0,$titlebar,900,600" \
        && chrome_has "video_gap=0" \
        && ok "[WIN-4] C14 the picture starts right under the band (video=0,$titlebar,900,600, no gap)" \
        || bad "[WIN-4] C14 the picture's rect under the band: $(chrome_state)"
    screencapture -x -o -l"$win" "$WORK/chrome-compact.png" && say "screenshot: $WORK/chrome-compact.png"
    # A window capture holds the window's own pixels, never the desktop's, so
    # a see-through band would read as low alpha here (#45).
    local opacity
    opacity="$(bar_band_opacity "$WORK/chrome-compact.png" 900 "$compact_h")"
    [ "$opacity" = "min_alpha=255 clear=0" ] \
        && ok "[WIN-67] C14 the band is opaque: nothing behind the window shows through ($opacity)" \
        || bad "[WIN-67] C14 the band is see-through: $opacity"
    local x y w h edges
    read -r x y w h <<< "$(windows | awk -v id="$win" '$1 == id {print $2, $3, $4, $5}')"
    screencapture -x -R"$x,$y,$w,$h" "$WORK/chrome-compact-frame.png"
    edges="$(edge_pixels "$WORK/chrome-compact-frame.png" "$w" "$h")"
    [ "$edges" = "left=stream right=stream bottom=stream" ] \
        && ok "[WIN-4] C14 the Compact window's sides and bottom are the stream's edges ($edges)" \
        || bad "[WIN-4] C14 Compact window edges: $edges"

    # WIN-61: real clicks through the window server on the title bar. A quiet
    # run cannot post them, so this step runs visible.
    if [ "$VISIBLE" = "1" ]; then
        local bar_touches bar_touches_after
        bar_touches="$(grep -c '"kind":"touch","stream":1,"action":0' "$WORK/events.jsonl" 2>/dev/null || true)"
        cg_input click --window "$win" --top $((titlebar / 2)) --dx -200
        sleep 0.6
        cg_input click --window "$win" --top $((titlebar - 2)) --dx 0
        sleep 1
        bar_touches_after="$(grep -c '"kind":"touch","stream":1,"action":0' "$WORK/events.jsonl" 2>/dev/null || true)"
        [ "$bar_touches_after" -eq "$bar_touches" ] \
            && ok "[WIN-61] C14 real clicks in the title bar made no touch ($bar_touches)" \
            || bad "[WIN-61] C14 a title-bar click reached the phone as a touch ($bar_touches -> $bar_touches_after)"
    else
        skip_visible "WIN-61 the title bar click as a real CGEvent"
    fi
    next_shared

    # --- Framed: the real frame round the picture ---
    rm -f "$WORK/chrome-step-framed" "$WORK/chrome-step-framed-clicks"
    printf '%s\n' "wait 0.6" "windowstyle framed" "wait 1.5" "waitfile $WORK/chrome-step-framed 60" \
        "clickat -450 300" "wait 0.3" "clickat 450 300" "wait 0.3" \
        "clickat 0 640" "wait 0.3" "clickat -450 640" "wait 0.3" \
        "clickat 0 20" "wait 0.3" "waitfile $WORK/chrome-step-framed-clicks 60" "wait 6" > "$WORK/chrome-framed.txt"
    open_shared --open com.android.settings --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/chrome-framed.txt" \
        || { kill "$backdrop"; return 1; }
    win="$(await_window '$4 == 900 && $5 > 600 && $5 < 660')" || { bad "C14 no window for the Framed switch"; kill "$backdrop"; stop_app; stop_fakephone; return 1; }
    wait_until 8 win_size "$win" 910 643 \
        && ok "[WIN-4] [WIN-71] C14 Framed is the stream plus 38 pt above and 5 pt on the other three sides (910x643)" \
        || bad "[WIN-4] C14 the Framed window is not 910x643: $(windows | awk -v id="$win" '$1 == id {print $4, $5}')"
    wait_until 5 chrome_is "style=framed" \
        && chrome_has "video=5,38,900,600" \
        && ok "[WIN-71] C14 the picture's rect is the stream inside the frame (rounded 5,38,900,600)" \
        || bad "[WIN-71] C14 the Framed picture's rect: $(chrome_state)"
    before="$(window_opens_resizes)"
    case "$before" in
        "open=${wake}x${hake} "*) ok "[WIN-5] C14 the Framed window still asks for the stream's ${wake}x${hake}, not the window's pixels" ;;
        *) bad "[WIN-5] C14 the Framed window.open size: $before" ;;
    esac
    [ "$(defaults read "$DEFAULTS_SUITE" "$style_key" 2>/dev/null)" = "mat" ] \
        && ok "[WIN-7] C14 Framed's stored value is its own (mat), never the old framed string" \
        || bad "[WIN-7] C14 the stored style key: $(defaults read "$DEFAULTS_SUITE" "$style_key" 2>&1)"
    screencapture -x -o -l"$win" "$WORK/chrome-framed.png" && say "screenshot: $WORK/chrome-framed.png"
    local strips frame_touches frame_touches_after
    strips="$(frame_strip_spread "$WORK/chrome-framed.png" 910 643)"
    say "C14 Framed bands: $strips"
    case "$strips" in
        *"left=ok"*"right=ok"*"top=ok"*"bottom=ok"*)
            ok "[WIN-71] C14 the four frame margins are the material, not the stream" ;;
        *) bad "[WIN-71] C14 the Framed margins do not read as chrome: $strips" ;;
    esac
    case "$strips" in
        *"mid=ok"*) ok "[WIN-71] C14 and the picture between them is the live stream" ;;
        *) bad "[WIN-71] C14 the Framed picture is flat: $strips" ;;
    esac
    frame_touches="$(count_events '"kind":"touch","stream":1,"action":0')"
    touch "$WORK/chrome-step-framed"
    sleep 2.5
    frame_touches_after="$(count_events '"kind":"touch","stream":1,"action":0')"
    [ "$frame_touches_after" -eq "$frame_touches" ] \
        && ok "[WIN-61] C14 presses in the four margins and a rounded corner made no touch ($frame_touches)" \
        || bad "[WIN-61] C14 a frame press reached the phone as a touch ($frame_touches -> $frame_touches_after)"
    touch "$WORK/chrome-step-framed-clicks"
    next_shared

    # --- ⌥⌘F flips the pair both ways ---
    rm -f "$WORK/chrome-step-toggle1" "$WORK/chrome-step-toggle2" "$WORK/chrome-step-toggle3"
    printf '%s\n' "wait 0.6" "click 0.5 0.5" "wait 0.8" "key opt+cmd+f" \
        "waitfile $WORK/chrome-step-toggle1 60" "wait 0.4" "key opt+cmd+f" \
        "waitfile $WORK/chrome-step-toggle2 60" "wait 0.4" "key opt+cmd+f" \
        "waitfile $WORK/chrome-step-toggle3 60" "wait 8" > "$WORK/chrome-toggle.txt"
    open_shared --open com.android.settings --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/chrome-toggle.txt" \
        || { kill "$backdrop"; return 1; }
    win="$(await_window '$4 == 900 || $4 == 910')" || { bad "C14 no window for the toggle"; kill "$backdrop"; return 1; }
    wait_until 8 win_size "$win" 910 643 \
        && ok "[WIN-7] C14 the stored framed choice opens Framed (910x643)" \
        || bad "[WIN-7] C14 the stored style did not open its window: $(windows | awk -v id="$win" '$1 == id {print $4, $5}')"
    touch "$WORK/chrome-step-toggle1"
    wait_until 8 win_size "$win" 900 "$compact_h" \
        && ok "[WIN-7] C14 ⌥⌘F from Framed takes the frame away: 900x$compact_h, the stream under its band" \
        || bad "[WIN-7] C14 ⌥⌘F did not reach Compact: $(windows | awk -v id="$win" '$1 == id {print $4, $5}')"
    touch "$WORK/chrome-step-toggle2"
    wait_until 8 win_size "$win" 900 600 \
        && ok "[WIN-7] C14 ⌥⌘F from Compact takes the band away too: 900x600 Immersive" \
        || bad "[WIN-7] C14 ⌥⌘F did not reach Immersive: $(windows | awk -v id="$win" '$1 == id {print $4, $5}')"
    chrome_is "style=immersive lights=hidden pill=hidden" \
        && ok "[WIN-77] C14 Immersive at rest: the stream alone, no lights and no pill" \
        || bad "[WIN-77] C14 Immersive at rest: $(chrome_state)"
    touch "$WORK/chrome-step-toggle3"
    wait_until 8 win_size "$win" 910 643 \
        && ok "[WIN-7] C14 and again to Framed: 910x643, the cycle complete" \
        || bad "[WIN-7] C14 the toggle cycle did not complete ($(windows | awk -v id="$win" '$1 == id {print $4, $5}'))"
    case "$(resize_sizes)" in
        "${wake}x${hake}") ok "[WIN-5] C14 the virtual display kept the stream's size through the three styles" ;;
        none) ok "[WIN-5] C14 the virtual display changed nothing: one stream size throughout" ;;
        *) bad "C14 the virtual display changed: $(resize_sizes)" ;;
    esac

    # --- Immersive: the dwell pill (WIN-77) ---
    next_shared
    defaults write "$DEFAULTS_SUITE" "$style_key" -string "pill"
    # The script hovers the hot zone, taps before the dwell is up (the app's
    # ordinary touch, which restarts the rest), and later clicks the pill's
    # minimise light once the shell has captured the pill. In a VM the scripted
    # click is an in-app NSEvent pair the window server never sees, so a visible
    # run clicks through the window server instead.
    rm -f "$WORK/chrome-step-minimise" "$WORK/chrome-step-pill"
    if [ "$VISIBLE" = "1" ]; then
        printf '%s\n' "wait 1" "waitfile $WORK/chrome-step-pill 90" "hover 0.02 0.03" "wait 0.15" "click 0.02 0.03" "wait 1.2" \
            "waitfile $WORK/chrome-step-minimise 60" "wait 8" > "$WORK/chrome-immersive.txt"
    else
        printf '%s\n' "wait 1" "waitfile $WORK/chrome-step-pill 90" "hover 0.02 0.03" "wait 0.15" "click 0.02 0.03" "wait 1.2" \
            "waitfile $WORK/chrome-step-minimise 60" "clickat -406 20" "wait 8" > "$WORK/chrome-immersive.txt"
    fi
    open_shared --open com.android.settings --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/chrome-immersive.txt" \
        || { kill "$backdrop"; return 1; }
    win="$(await_window '$4 == 900 && $5 == 600')" \
        || { bad "C14 no 900x600 pt Immersive window (the stream alone)"; kill "$backdrop"; stop_app; stop_fakephone; return 1; }
    ok "[WIN-4] [WIN-77] C14 Immersive is the 900x600 pt stream alone, no bar and no margins"
    [ "$(defaults read "$DEFAULTS_SUITE" "$style_key" 2>/dev/null)" = "pill" ] \
        && ok "[WIN-7] C14 Immersive's stored value is its own (pill)" \
        || bad "[WIN-7] C14 the stored style key: $(defaults read "$DEFAULTS_SUITE" "$style_key" 2>&1)"
    # The dwell waits for the opening cover to go: hover only once a frame is
    # live, or the script's tap lands on the cover and nothing ever rests.
    wait_until 45 chrome_has "loading=0" \
        || { bad "C14 Immersive never got its first frame: $(chrome_state)"; kill "$backdrop"; stop_app; stop_fakephone; return 1; }
    touch "$WORK/chrome-step-pill"
    wait_until 15 chrome_is "style=immersive lights=shown pill=shown" \
        && ok "[WIN-77] C14 the 400 ms rest shows the clear-glass pill with its lights ($(chrome_state))" \
        || bad "[WIN-77] C14 the rest did not show the pill: $(chrome_state)"
    local pill_touches
    pill_touches="$(count_events '"kind":"touch","stream":1,"action":0')"
    [ "$pill_touches" -ge 1 ] \
        && ok "[WIN-77] C14 the hot zone's early click reached the app as ordinary touch ($pill_touches tap)" \
        || bad "[WIN-77] C14 no touch from the hot zone's early click"
    screencapture -x -o -l"$win" "$WORK/chrome-immersive.png" && say "screenshot: $WORK/chrome-immersive.png"
    spread="$(stream_spread "$WORK/chrome-immersive.png" 900 600)"
    [ "${spread:-0}" -ge 40 ] \
        && ok "[WIN-77] C14 the Immersive stream is the live app (mid-row spread $spread)" \
        || bad "[WIN-77] C14 the Immersive stream is blank (mid-row spread ${spread:-0})"
    touch "$WORK/chrome-step-minimise"
    if [ "$VISIBLE" = "1" ]; then
        cg_input click --window "$win" --dx -406 --top 20
    fi
    sleep 1
    window_gone "$win" \
        && ok "[WIN-77] C14 a click on the pill's minimise light minimised the window" \
        || bad "[WIN-77] C14 the minimise light click did not minimise (window is still listed)"
    [ "$(count_events '"kind":"touch","stream":1,"action":0')" -eq "$pill_touches" ] \
        && ok "[WIN-77] C14 and no touch reached the phone from the chrome" \
        || bad "[WIN-77] C14 the chrome's click reached the phone as touch"

    # --- Full screen: the system's own title bar in every style (WIN-14) ---
    if [ "$VISIBLE" = "1" ]; then
        local style_name
        for style_name in framed compact immersive; do
            next_shared
            rm -f "$WORK/fs-styled" "$WORK/fs-shown" "$WORK/fs-exit"
            printf '%s\n' "wait 1" "windowstyle $style_name" "waitfile $WORK/fs-styled 30" "fullscreen" "wait 6" \
                "waitfile $WORK/fs-shown 90" "fullscreen" "wait 8" "waitfile $WORK/fs-exit 90" "wait 10" \
                > "$WORK/chrome-fs.txt"
            open_shared --open com.android.settings \
                --debug-chrome-state "$WORK/chrome.txt" --debug-input-script "$WORK/chrome-fs.txt" \
                || { kill "$backdrop"; return 1; }
            win="$(await_window '$4 == 900 || $4 == 910')" || { bad "C14 no window before full screen"; kill "$backdrop"; return 1; }
            # The windowed size to come back to is the picked style's, read
            # once the switch has landed and before full screen starts.
            wait_until 10 chrome_is "style=$style_name " || bad "C14 the $style_name switch never landed: $(chrome_state)"
            sleep 0.5
            local windowed_w windowed_h
            windowed_w="$(windows | awk -v id="$win" '$1 == id {print $4}')"
            windowed_h="$(windows | awk -v id="$win" '$1 == id {print $5}')"
            touch "$WORK/fs-styled"
            if wait_until 20 chrome_all fullscreen=yes title_visible=yes lights_managed=appkit pill=hidden bar_title=0; then
                ok "[WIN-14] C14 $style_name full screen is the system's title bar and none of ours ($(chrome_state))"
            else
                bad "[WIN-14] C14 $style_name full screen: $(chrome_state)"
                touch "$WORK/fs-shown" "$WORK/fs-exit"
                continue
            fi
            sleep 0.4
            screencapture -x "$WORK/chrome-fs-$style_name.png" && say "screenshot: $WORK/chrome-fs-$style_name.png"
            # The system's reveal: the menu bar and the window's title bar come
            # down together at the top edge. A full-screen window is not in the
            # on-screen list cgevent's --window reads, so the point is absolute.
            cg_input moveat --x 200 --y 0
            sleep 1.5
            screencapture -x "$WORK/chrome-fs-$style_name-revealed.png" && say "screenshot: $WORK/chrome-fs-$style_name-revealed.png"
            cg_input moveat --x 200 --y 400
            touch "$WORK/fs-shown"
            wait_until 12 win_size "$win" "$windowed_w" "$windowed_h" \
                && ok "[WIN-14] C14 $style_name: leaving full screen restores the windowed chrome (${windowed_w}x$windowed_h)" \
                || bad "[WIN-14] C14 $style_name: exit did not restore the window: $(windows | awk -v id="$win" '$1 == id {print $4, $5}')"
            wait_until 8 chrome_all fullscreen=no \
                && ok "[WIN-14] C14 $style_name: the style's windowed chrome is back ($(chrome_state))" \
                || bad "[WIN-14] C14 $style_name after exit: $(chrome_state)"
            touch "$WORK/fs-exit"
        done
    else
        skip_visible "C2 full screen and the system's title bar (a real Space switch and pointer)"
    fi

    # --- Settings: the real window fits the screen and General scrolls ---
    # The reported bug (1680x1050): the General tab ended at "Default window
    # density" and the rows below could not be reached. The dump is the real
    # window: its frame against the screen, the page's scroll view (a document
    # taller than its clip), and whether the last row is on screen once
    # scrolled to the end. The window is the sidebar's 720 pt. (A synthetic
    # wheel event cannot prove a person's scroll here: it is windowless under a
    # quiet run; the VM's visible run does that.)
    next_shared
    rm -f "$WORK/settings-report.txt"
    printf '%s\n' "density com.example.app0 125" "density com.example.app1 125" \
        "density com.example.app2 125" "density com.example.app3 125" \
        "density com.example.app4 125" "density com.example.app5 125" \
        "opensettings" "wait 1" > "$WORK/chrome-settings.txt"
    open_shared --open com.android.settings --debug-input-script "$WORK/chrome-settings.txt" \
        || { kill "$backdrop"; return 1; }
    sleep 2
    control settings-dump "$WORK/settings-report.txt" >/dev/null 2>&1
    local report
    report="$(cat "$WORK/settings-report.txt" 2>/dev/null)"
    if [ -z "$report" ]; then
        bad "C14 Settings: the window did not open ($CONTROL_REPLY)"
    else
        say "C14 Settings: $(echo "$report" | tr '\n' ' ')"
        case "$report" in
            *"fits=1"*) ok "C14 Settings window fits the screen's visible frame" ;;
            *) bad "C14 Settings window is taller than the screen" ;;
        esac
        case "$report" in
            *"window=720x"*) ok "C14 Settings: the window is the sidebar's 720 pt wide" ;;
            *) bad "C14 Settings: the window is not 720 pt wide ($(echo "$report" | tr '\n' ' '))" ;;
        esac
        case "$report" in
            *"scroll=1"*) ok "C14 Settings: the page's rows live in a scroll view" ;;
            *) bad "C14 Settings: no scroll view under the page" ;;
        esac
        # The window takes the room the screen allows: at the 450 pt SwiftUI
        # default the General tab was cropped at "Default window density" while
        # the top of the screen was free.
        local content cap
        content="$(sed -n 's/^content=//p' <<< "$report")"
        cap="$(sed -n 's/^cap=//p' <<< "$report")"
        if [ -n "$content" ] && [ -n "$cap" ] && [ "$content" -ge "$cap" ]; then
            ok "C14 Settings: the window takes the screen's room ($content pt of $cap)"
        else
            bad "C14 Settings: the window is shorter than the screen allows (content ${content:-?} pt, cap ${cap:-?})"
        fi
        case "$report" in
            *"at_end=1"*) ok "C14 Settings: the page scrolls to its end" ;;
            *) bad "C14 Settings: the page does not reach its end" ;;
        esac
        case "$report" in
            *"last_visible=1"*) ok "C14 Settings: the open page's last row is reachable" ;;
            *) bad "C14 Settings: the last row is not reachable ($(echo "$report" | tr '\n' ' '))" ;;
        esac
    fi

    # --- CONV-MAC-12: an AX resize stays inside the screen ---
    # A tiler or a script sets a window's size through Accessibility, far past
    # the screen. Every window type — stream, phone mirror, Deck, Settings —
    # must read back no larger than the visible frame: a window a person cannot
    # reach or shrink is the bug this rule exists for.
    rm -f "$WORK/visibleframe.txt" "$WORK/ax-size.txt"
    control open --open-phone --debug-chrome-state "$WORK/chrome.txt" \
        || bad "C12 open-phone: $CONTROL_REPLY"
    sleep 2
    control visibleframe "$WORK/visibleframe.txt" \
        || bad "C12 visibleframe: $CONTROL_REPLY"
    local max_w max_h
    if read -r max_w max_h < "$WORK/visibleframe.txt" 2>/dev/null && [ -n "${max_h:-}" ]; then
        say "C12 the screen's visible frame is ${max_w}x${max_h} pt"
        ax_resize_all 4000 4000 "$WORK/ax-size.txt"
        python3 - "$WORK/ax-size.txt" "$max_w" "$max_h" <<'PY' && ok "[WIN-19] C12 an AX resize to 4000 pt leaves every window inside the visible frame (${max_w}x${max_h})" \
            || bad "[WIN-19] C12 an AX resize left a window larger than the screen"
import sys
max_w, max_h = int(sys.argv[2]), int(sys.argv[3])
rows = []
for line in open(sys.argv[1]):
    parts = line.rstrip("\n").split("\t")
    if len(parts) != 2 or "x" not in parts[1]:
        continue
    title, size = parts[0], parts[1]
    w, h = (int(v) for v in size.split("x"))
    rows.append((title, w, h))
if len(rows) != 4:
    print("windows measured:", rows); sys.exit(1)
print("C12 measured:", ", ".join("%s %dx%d" % row for row in rows))
for title, w, h in rows:
    if w > max_w or h > max_h:
        print("%r is %dx%d, past %dx%d" % (title, w, h, max_w, max_h)); sys.exit(1)
PY
    else
        bad "C12 no visible frame from the app ($(cat "$WORK/visibleframe.txt" 2>/dev/null))"
    fi

    kill "$backdrop" 2>/dev/null; wait "$backdrop" 2>/dev/null
    stop_app
    stop_fakephone
}

# --- Cover bar: WIN-11's opening cover in the compact geometry ------------
#
# The visual record for the person's 11-03 report: the opening cover is one
# sheet over the content in either style — over Framed's frame band and over
# Compact's band, under AppKit's lights — and the style's chrome returns with
# the first frame. A quiet run captures the run's own virtual display; the
# record the reviewer sees is the VM's visible run. The two check names are
# the two appearances.

# --- Bar title: Compact's band, its title, tone and opacity ----------------
#
# Compact is the stream under its band: the stream's top edge mirrored up by
# the system under clear glass, in AppKit's transparent title bar. Over each
# fixture in both appearances the check reads the band's state (WIN-67), the
# title's tone (WIN-69) and the window's own title (WIN-68), and from the
# window's own capture that the band is opaque and the title keeps
# `bar_title_contrast_min` against it. In the Phone Mirror the picture starts
# right under the band with no backing row at the seam (MIRROR-27). Visual
# record: $SHOTS/bar-title-*.

bar_title_field() { chrome_state | tr ' ' '\n' | sed -n "s/^$1=//p" | head -1; }
# bar_tone — the band's tone from the state's geometry (`tone:light|dark|none`).
bar_tone() { chrome_state | grep -oE ' tone:[a-z]+' | tail -1 | cut -d: -f2; }

# bar_title_measure <shot> <label> <right-inset> — one capture's title check:
# inside the lights and the right-hand row, and the measured contrast.
bar_title_measure() {
    local shot="$1" label="$2" right_inset="$3" rect tone frame_width limit measured
    rect="$(bar_title_field bar_title_rect)"
    tone="$(bar_tone)"
    frame_width="$(bar_title_field frame)"
    frame_width="${frame_width%%x*}"
    [ -n "$rect" ] && [ "$rect" != "none" ] || { bad "BAR-TITLE $label no title rect in the state"; return 1; }
    local rx rw right_bound
    IFS=, read -r rx _ rw _ <<<"$rect"
    right_bound=$((frame_width - right_inset))
    if [ "$rx" -ge 75 ] && [ $((rx + rw)) -le "$right_bound" ]; then
        ok "BAR-TITLE $label the title sits clear of the lights and the right-hand controls (x=$rx w=$rw)"
    else
        bad "BAR-TITLE $label the title overlaps a control: x=$rx w=$rw right-bound=$right_bound"
    fi
    limit="$(nfr_limit bar_title_contrast_min)"
    if measured="$(python3 "$MACOS/scripts/bar-title-contrast.py" "$shot" "$rect" "$frame_width" "$tone" "$limit" "$label" 2>&1)"; then
        ok "[WIN-69] BAR-TITLE $label contrast from the real capture: $measured"
    else
        bad "[WIN-69] BAR-TITLE $label contrast from the real capture: $measured"
    fi
}

check_bar_title() {
    local fixture appearance want win shot frame_width titlebar seam opacity
    ax_has() { ax_tree | grep -qF -- "$1"; }
    # status-dark / status-light: a status bar's thin glyphs over a dark or
    # white page; the band's mean follows the page, not the glyphs (#45).
    for appearance in light dark; do
        for fixture in white-page dark-page busy-photo status-dark status-light; do
            clean
            FAKE_ARGS="--image-frame $MACOS/scripts/fixtures/bar/$fixture.png" start_fake || return 1
            defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "bar"
            launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
                --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" --quit-after 40
            wait_until 25 events_have '"ev":"video"' \
                || bad "BAR-TITLE $appearance/$fixture the stream never sent video"
            wait_until 15 chrome_frame_live \
                || bad "BAR-TITLE $appearance/$fixture the picture never went live: $(chrome_state)"
            case "$fixture" in
                dark-page | status-dark) want=light ;;
                *) want=dark ;;
            esac
            # The first shown frame is read at once; a beat for the read.
            if wait_until 5 chrome_has " tone:$want"; then
                ok "[WIN-69] BAR-TITLE $appearance/$fixture the title's ink follows the band: $want"
            else
                bad "[WIN-69] BAR-TITLE $appearance/$fixture wanted ink $want, tone=$(bar_tone)"
            fi
            chrome_all "style=compact" "title_visible=no" "lights_managed=appkit" " bar_title=1 " " band:1" \
                && ok "[WIN-67] BAR-TITLE $appearance/$fixture the band and its title show under AppKit's lights" \
                || bad "[WIN-67] BAR-TITLE $appearance/$fixture the band: $(chrome_state)"
            if wait_until 5 ax_has "Settings (FakePhone)"; then
                ok "[WIN-68] BAR-TITLE $appearance/$fixture the window's title names the app and the phone"
            else
                bad "[WIN-68] BAR-TITLE $appearance/$fixture the window's title: $(ax_tree | grep -i 'Settings' | head -2 | tr '\n' '|')"
            fi
            win="$(await_window '$4 == 900 && $5 > 600 && $5 < 660')" \
                || { bad "BAR-TITLE $appearance/$fixture no Compact window"; stop_app; stop_fakephone; continue; }
            shot="$SHOTS/bar-title-$fixture-$appearance.png"
            if shot_window "$win" "$shot"; then
                say "shot: $shot"
                opacity="$(bar_band_opacity "$shot" 900 "$(windows | awk -v id="$win" '$1 == id {print $5}' | head -1)")"
                [ "$opacity" = "min_alpha=255 clear=0" ] \
                    && ok "[WIN-67] BAR-TITLE $appearance/$fixture the band is opaque ($opacity)" \
                    || bad "[WIN-67] BAR-TITLE $appearance/$fixture the band is see-through: $opacity ($shot)"
                bar_title_measure "$shot" "$appearance/$fixture" 43
            else
                bad "BAR-TITLE $appearance/$fixture no window capture"
            fi
            stop_app
            stop_fakephone
        done

        # The Phone Mirror in Compact: the phone's name, and the picture's
        # first rows meet the band's bottom edge (MIRROR-26, MIRROR-27).
        clean
        FAKE_ARGS="--image-frame $MACOS/scripts/fixtures/bar/white-page.png" start_fake || return 1
        defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "bar"
        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open-phone \
            --debug-chrome-state "$WORK/chrome.txt" --quit-after 40
        wait_until 25 events_have '"ev":"video"' \
            || bad "BAR-TITLE phone/$appearance the stream never sent video"
        wait_until 15 chrome_frame_live || bad "BAR-TITLE phone/$appearance the picture never went live: $(chrome_state)"
        sleep 1
        chrome_all "style=compact" "title_visible=no" "video_gap=0" " band:1" \
            && ok "[MIRROR-26] BAR-TITLE phone/$appearance the Mirror wears the band" \
            || bad "[MIRROR-26] BAR-TITLE phone/$appearance: $(chrome_state)"
        win="$(await_window '$5 > $4')" || { bad "BAR-TITLE phone/$appearance no portrait window"; stop_app; stop_fakephone; continue; }
        shot="$SHOTS/bar-title-phone-$appearance.png"
        titlebar="$(titlebar_height)"
        frame_width="$(bar_title_field frame)"
        frame_width="${frame_width%%x*}"
        if shot_window "$win" "$shot"; then
            say "shot: $shot"
            if [ -n "$titlebar" ] && [ -n "$frame_width" ] \
                && seam="$(python3 "$MACOS/scripts/seam-gap.py" "$shot" "$frame_width" "$titlebar" 2>&1)"; then
                ok "[MIRROR-27] BAR-TITLE phone/$appearance no backing row under the ${titlebar} pt band ($seam)"
            else
                bad "[MIRROR-27] BAR-TITLE phone/$appearance a backing row under the band (${seam:-no seam}; titlebar=${titlebar:-?})"
            fi
        else
            bad "BAR-TITLE phone/$appearance no window capture"
        fi
        stop_app
        stop_fakephone
    done
}

check_cover_bar() {
    local appearance="$1" shots="$SHOTS/cover-bar" id style key width window style_name
    clean
    mkdir -p "$shots"
    local style_store="chrome.style.com.android.settings"

    # The opening cover is one sheet over the stored style's content: Framed's
    # 5/38 pt frame band and Compact's band are under it; AppKit's lights
    # stay above it. The fake holds the first frame (and its video config), so no
    # scripted driver runs.
    for style in framed compact; do
        if [ "$style" = "framed" ]; then key=mat; width=910; window='$4 == 910 && $5 == 643'
        else key=bar; width=900; window='$4 == 900 && $5 > 600 && $5 < 660'; fi
        # After clean: it clears the profile's defaults, the stored style too.
        clean
        defaults write "$DEFAULTS_SUITE" "$style_store" -string "$key"
        FAKE_ARGS="--first-frame-delay 30" start_fake || return 1
        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open com.android.settings \
            --debug-chrome-state "$WORK/chrome.txt" --quit-after 25
        wait_until 20 chrome_has "loading=1 cover_phase=opening" \
            || bad "COVER-BAR $appearance $style no opening state: $(chrome_state)"
        id="$(await_window "$window")" \
            || bad "COVER-BAR $appearance no $style window ($window)"
        sleep 0.6
        if [ -n "$id" ]; then
            shot_window "$id" "$shots/$style-opening-$appearance.png" \
                && ok "COVER-BAR $appearance $style opening shot: $shots/$style-opening-$appearance.png" \
                || bad "COVER-BAR $appearance no $style opening shot"
        fi
        wait_until 8 chrome_has "cover_phase=slow cover_buttons=cancel" \
            || bad "COVER-BAR $appearance $style no slow state: $(chrome_state)"
        if [ -n "$id" ]; then
            shot_window "$id" "$shots/$style-slow-$appearance.png" \
                && ok "COVER-BAR $appearance $style slow shot: $shots/$style-slow-$appearance.png" \
                || bad "COVER-BAR $appearance no $style slow shot"
        fi
        stop_app
        stop_fakephone
    done

    # The first frame restores the stored style's windowed chrome: Compact
    # the system's title and lights, Framed its material frame and title.
    for style in framed compact; do
        if [ "$style" = "framed" ]; then key=mat; width=910; window='$4 == 910 && $5 == 643'
        else key=bar; width=900; window='$4 == 900 && $5 > 600 && $5 < 660'; fi
        # After clean: it clears the profile's defaults, the stored style too.
        clean
        defaults write "$DEFAULTS_SUITE" "$style_store" -string "$key"
        start_fake || return 1
        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open com.android.settings \
            --debug-chrome-state "$WORK/chrome.txt" --quit-after 25
        wait_until 20 events_have '"ev":"video"' || bad "COVER-BAR $appearance $style no video"
        wait_until 15 chrome_has "loading=0" \
            || bad "COVER-BAR $appearance $style the first frame did not land: $(chrome_state)"
        if [ "$style" = "compact" ]; then
            wait_until 10 chrome_all "title_visible=no" "lights_managed=appkit" " bar_title=1 " " band:1" \
                || bad "COVER-BAR $appearance compact's band did not come with the first frame: $(chrome_state)"
        else
            wait_until 10 chrome_all "title_visible=no" " bar_title=1 " \
                || bad "COVER-BAR $appearance framed has no frame title: $(chrome_state)"
        fi
        id="$(await_window "$window")" \
            || bad "COVER-BAR $appearance no live $style window"
        sleep 0.5
        if [ -n "$id" ]; then
            shot_window "$id" "$shots/$style-live-$appearance.png" \
                && ok "COVER-BAR $appearance $style live shot: $shots/$style-live-$appearance.png" \
                || bad "COVER-BAR $appearance no $style live shot"
        fi
        stop_app
        stop_fakephone
    done

    # WIN-7: a first frame that lands late, as a real phone's does (0.4-0.7 s
    # on a phone, ~0.12 s from the fake): the title bar is opaque throughout,
    # never the desktop (#45).
    clean
    defaults write "$DEFAULTS_SUITE" "$style_store" -string "bar"
    FAKE_ARGS="--first-frame-delay 1" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open com.android.settings \
        --debug-chrome-state "$WORK/chrome.txt" --quit-after 25
    wait_until 20 chrome_has "loading=0" \
        || bad "COVER-BAR $appearance late: the first frame did not land: $(chrome_state)"
    id="$(await_window '$4 == 900 && $5 > 600 && $5 < 660')" \
        || bad "COVER-BAR $appearance late: no live compact window"
    sleep 1
    if [ -n "$id" ] && shot_window "$id" "$shots/compact-late-$appearance.png"; then
        local opacity
        opacity="$(bar_band_opacity "$shots/compact-late-$appearance.png" 900 "$(windows | awk -v id="$id" '$1 == id {print $5}' | head -1)")"
        [ "$opacity" = "min_alpha=255 clear=0" ] \
            && ok "[WIN-67] COVER-BAR $appearance a late first frame: the band is opaque ($opacity)" \
            || bad "[WIN-67] COVER-BAR $appearance a late first frame left the band see-through ($opacity): $shots/compact-late-$appearance.png"
    else
        bad "COVER-BAR $appearance late: no window capture"
    fi
    stop_app
    stop_fakephone

    # The VM run copies $WORK back to the host, not the run's shot dir.
    mkdir -p "$WORK/cover-bar"
    cp -R "$shots/." "$WORK/cover-bar/"
    say "shots: $WORK/cover-bar ($appearance)"
}

check_cover_bar_dark() { check_cover_bar dark; }
check_cover_bar_light() { check_cover_bar light; }

# --- Styles: the three styles over the three fixtures -------------------------
#
# The reviewer's visual record (ISS-45): every style × app / Phone Mirror ×
# appearance × windowed, and — in a visible run, where the pointer and the
# Space are real — full screen hidden and revealed, over the bar fixtures.
# Phone Mirror never goes full screen (WIN-72), so its full-screen cells do
# not exist. A quiet run takes the windowed cells only.
check_styles_shots() {
    local appearance style fixture surface key window id full windowed_w windowed_h
    local style_store="chrome.style.com.android.settings"
    local shots="$SHOTS/styles"
    mkdir -p "$shots"
    for appearance in light dark; do
        for fixture in white-page dark-page busy-photo; do
            for surface in app mirror; do
                for style in compact framed immersive; do
                    clean
                    FAKE_ARGS="--image-frame $MACOS/scripts/fixtures/bar/$fixture.png" start_fake || return 1
                    if [ "$style" = "framed" ]; then key=mat; window='$4 == 910 && $5 == 643'
                    elif [ "$style" = "immersive" ]; then key=pill; window='$4 == 900 && $5 == 600'
                    else key=bar; window='$4 == 900 && $5 > 600 && $5 < 660'; fi
                    defaults write "$DEFAULTS_SUITE" "$style_store" -string "$key"
                    defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "$key"
                    rm -f "$WORK/ss-begin" "$WORK/ss-hidden" "$WORK/ss-revealed" "$WORK/ss-exit" "$WORK/ss-done"
                    printf '%s\n' "wait 1" "waitfile $WORK/ss-begin 90" "fullscreen" "wait 5" \
                        "waitfile $WORK/ss-hidden 90" "waitfile $WORK/ss-revealed 90" \
                        "waitfile $WORK/ss-exit 90" "fullscreen" "wait 8" \
                        "waitfile $WORK/ss-done 90" "wait 5" > "$WORK/styles-fs.txt"
                    if [ "$surface" = "mirror" ]; then
                        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open-phone \
                            --debug-chrome-state "$WORK/chrome.txt" --quit-after 70
                    else
                        local driver=()
                        [ "$VISIBLE" = "1" ] && driver=(--debug-input-script "$WORK/styles-fs.txt")
                        launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
                            --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
                            ${driver[@]+"${driver[@]}"} --quit-after 90
                    fi
                    wait_until 30 events_have '"ev":"video"' \
                        || bad "STYLES-SHOTS $appearance/$fixture/$style/$surface no video"
                    wait_until 30 chrome_frame_live \
                        || bad "STYLES-SHOTS $appearance/$fixture/$style/$surface never reached a live picture: $(chrome_state)"
                    if [ "$surface" = "app" ]; then
                        if [ "$style" = "compact" ]; then
                            wait_until 10 chrome_all "title_visible=no" "lights_managed=appkit" " bar_title=1 " " band:1" \
                                || bad "STYLES-SHOTS $appearance/$fixture/$style has no band and title: $(chrome_state)"
                        elif [ "$style" = "framed" ]; then
                            wait_until 10 chrome_has "bar_title=1" \
                                || bad "STYLES-SHOTS $appearance/$fixture/$style no framed title: $(chrome_state)"
                        else
                            chrome_has "bar_title=0 bar_title_rect=none" \
                                && ok "[WIN-77] STYLES-SHOTS $appearance/$fixture/immersive the pill has no title" \
                                || bad "STYLES-SHOTS $appearance/$fixture/immersive drew a bar title: $(chrome_state)"
                        fi
                    fi
                    sleep 0.3
                    if ! chrome_frame_live; then
                        bad "STYLES-SHOTS $appearance/$fixture/$style/$surface is not live for its shot: $(chrome_state)"
                        stop_app
                        continue
                    fi
                    if [ "$surface" = "mirror" ]; then
                        id="$(await_window '$5 > $4')" || bad "STYLES-SHOTS $appearance/$fixture/$style no mirror window"
                    else
                        id="$(await_window "$window")" \
                            || bad "STYLES-SHOTS $appearance/$fixture/$style no window ($window)"
                    fi
                    if [ -n "$id" ]; then
                        shot_window "$id" "$shots/$style-$surface-$fixture-$appearance-windowed.png" \
                            && ok "STYLES-SHOTS $appearance/$fixture/$style/$surface windowed" \
                            || bad "STYLES-SHOTS $appearance/$fixture/$style/$surface no windowed shot"
                    fi
                    if [ "$surface" = "mirror" ]; then
                        chrome_has "can_fullscreen=0" \
                            && ok "[WIN-72] STYLES-SHOTS $appearance/$fixture/$style the Phone Mirror cannot go full screen" \
                            || bad "[WIN-72] STYLES-SHOTS $appearance/$fixture/$style the Phone Mirror offered full screen"
                    elif [ "$VISIBLE" = "1" ]; then
                        windowed_w="$(windows | awk -v id="$id" '$1 == id {print $4}' | head -1)"
                        windowed_h="$(windows | awk -v id="$id" '$1 == id {print $5}' | head -1)"
                        touch "$WORK/ss-begin"
                        full="$id"
                        # Full screen is the system's own title bar in every
                        # style, with none of our chrome (WIN-14).
                        if wait_until 20 chrome_all fullscreen=yes lights_managed=appkit title_visible=yes pill=hidden bar_title=0; then
                            ok "[WIN-14] STYLES-SHOTS $appearance/$fixture/$style full screen is the system's title bar ($(chrome_state))"
                        else
                            bad "[WIN-14] STYLES-SHOTS $appearance/$fixture/$style did not enter the system title bar: $(chrome_state)"
                            stop_app
                            continue
                        fi
                        sleep 0.4
                        shot_window "$full" "$shots/$style-app-$fixture-$appearance-full.png" \
                            && ok "STYLES-SHOTS $appearance/$fixture/$style full" \
                            || bad "STYLES-SHOTS $appearance/$fixture/$style no full shot"
                        touch "$WORK/ss-hidden"
                        touch "$WORK/ss-revealed"
                        sleep 0.5
                        touch "$WORK/ss-exit"
                        wait_until 15 win_size "$id" "$windowed_w" "$windowed_h" \
                            || bad "STYLES-SHOTS $appearance/$fixture/$style did not leave full screen"
                        touch "$WORK/ss-done"
                    else
                        skip_visible "STYLES-SHOTS $appearance/$fixture/$style full screen (a real Space and pointer)"
                    fi
                    stop_app
                done
            done
        done
    done
    mkdir -p "$WORK/styles-shots"
    cp -R "$shots/." "$WORK/styles-shots/"
    say "shots: $WORK/styles-shots"
}

# --- Styles: full screen, app by style and appearance -------------------------
#
# The reviewer's full-screen proof (WIN-14): Framed, Compact and Immersive ×
# light/dark all look the same in full screen — the picture fills the screen
# and the window's own title bar is the system's, with none of our chrome —
# captured at entry and once the system has brought the menu bar and the
# title bar down at the top edge; leaving restores the style's windowed size.
# The Phone Mirror never goes full screen (WIN-72), so its cells only assert
# that it cannot.
check_styles_fullscreen() {
    local appearance style windowed_w windowed_h win full
    local shots="$WORK-shots/fullscreen"
    mkdir -p "$shots"
    if [ "$VISIBLE" != "1" ]; then
        skip_visible "STYLES-FULLSCREEN full screen (a real Space and pointer)"
        return 0
    fi
    for appearance in light dark; do
        for style in framed compact immersive; do
            clean
            FAKE_ARGS="--image-frame $MACOS/scripts/fixtures/bar/busy-photo.png" start_fake || return 1
            defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "$(style_key "$style")"
            rm -f "$WORK/fs-go" "$WORK/fs-shown" "$WORK/fs-exit"
            printf '%s\n' "waitfile $WORK/fs-go 90" "fullscreen" "wait 6" \
                "waitfile $WORK/fs-shown 90" "fullscreen" "wait 8" "waitfile $WORK/fs-exit 90" "wait 10" > "$WORK/fs.txt"
            launch --connect "127.0.0.1:$PORT" --appearance "$appearance" \
                --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
                --debug-input-script "$WORK/fs.txt" --quit-after 80
            wait_until 25 events_have '"ev":"video","stream":1,' \
                || { bad "STYLES-FULLSCREEN $appearance/$style no video"; stop_app; continue; }
            win="$(await_window '$4 == 900 || $4 == 910')" \
                || { bad "STYLES-FULLSCREEN $appearance/$style no window"; stop_app; continue; }
            windowed_w="$(windows | awk -v id="$win" '$1 == id {print $4}')"
            windowed_h="$(windows | awk -v id="$win" '$1 == id {print $5}')"
            cg_input moveat --x 200 --y 400
            touch "$WORK/fs-go"
            if wait_until 20 chrome_all fullscreen=yes title_visible=yes lights_managed=appkit pill=hidden bar_title=0; then
                ok "[WIN-14] STYLES-FULLSCREEN $appearance/$style is the system's title bar and none of ours ($(chrome_state))"
            else
                bad "[WIN-14] STYLES-FULLSCREEN $appearance/$style full screen: $(chrome_state)"
                touch "$WORK/fs-shown" "$WORK/fs-exit"
                stop_app
                continue
            fi
            local fw fh
            fw="$(chrome_state | sed -n 's/.*geom=win:[0-9-]*,[0-9-]*,\([0-9]*\)x[0-9]*.*/\1/p')"
            fh="$(chrome_state | sed -n 's/.*geom=win:[0-9-]*,[0-9-]*,[0-9]*x\([0-9]*\).*/\1/p')"
            full="$(await_window "\$4 == $fw && \$5 == $fh")" \
                || { bad "STYLES-FULLSCREEN $appearance/$style no $fw x $fh full-screen window"; stop_app; continue; }
            wait_until 15 chrome_frame_live \
                || bad "STYLES-FULLSCREEN $appearance/$style is not live: $(chrome_state)"
            sleep 0.4
            shot_window "$full" "$shots/$style-app-busy-photo-$appearance-full.png" \
                && ok "STYLES-FULLSCREEN $appearance/$style full-screen shot" \
                || bad "STYLES-FULLSCREEN $appearance/$style no full-screen shot"
            cg_input moveat --x 200 --y 0
            sleep 1.5
            screencapture -x "$shots/$style-app-busy-photo-$appearance-full-revealed.png" \
                && ok "STYLES-FULLSCREEN $appearance/$style the system's reveal at the top edge, captured" \
                || bad "STYLES-FULLSCREEN $appearance/$style no revealed shot"
            cg_input moveat --x 200 --y 400
            touch "$WORK/fs-shown"
            wait_until 15 win_size "$win" "$windowed_w" "$windowed_h" \
                && ok "[WIN-14] STYLES-FULLSCREEN $appearance/$style leaving full screen restores ${windowed_w}x$windowed_h" \
                || bad "[WIN-14] STYLES-FULLSCREEN $appearance/$style exit did not restore ${windowed_w}x$windowed_h"
            touch "$WORK/fs-exit"
            stop_app
        done
        # The Phone Mirror cannot go full screen in any style (WIN-72).
        for style in framed compact immersive; do
            clean
            FAKE_ARGS="--image-frame $MACOS/scripts/fixtures/bar/busy-photo.png" start_fake || return 1
            defaults write "$DEFAULTS_SUITE" "chrome.style.phone" -string "$(style_key "$style")"
            launch --connect "127.0.0.1:$PORT" --appearance "$appearance" --open-phone \
                --debug-chrome-state "$WORK/chrome.txt" --quit-after 40
            wait_until 20 events_have '"ev":"video"' || bad "STYLES-FULLSCREEN $appearance/$style mirror no video"
            wait_until 12 chrome_all can_fullscreen=0 "style=$style" \
                && ok "[WIN-72] STYLES-FULLSCREEN $appearance/$style the Phone Mirror cannot go full screen" \
                || bad "[WIN-72] STYLES-FULLSCREEN $appearance/$style the Phone Mirror offered full screen: $(chrome_state)"
            stop_app
        done
    done
    mkdir -p "$WORK/shots/fullscreen"
    cp -R "$shots/." "$WORK/shots/fullscreen/" 2>/dev/null || true
    say "shots: $shots"
}
