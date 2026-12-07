# shellcheck shell=bash
# e2e/stream.sh — the stream window's picture and geometry: render (C5),
# resize (C6), dragbar, crisp, zoom, stats, chain (C18), netvideo and Live Text.
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- C5: rendering --------------------------------------------------------

check_render() {
    begin_shared || return 1
    open_shared --open com.android.settings --open-phone --float-windows || return 1
    local app_shot="$WORK/render-app.png" phone_shot="$WORK/render-phone.png" id
    if ! wait_until 30 events_have '"ev":"video","stream":1,' \
        || ! wait_until 30 events_have '"ev":"video","stream":2,'; then
        bad "C5 video was not configured for both windows"
    fi
    if id="$(await_window '$4 == 900')" && lit_screenshot "$id" "$app_shot"; then
        ok "C5 app window not black ($STATS)"
    else
        bad "C5 app window not captured or black (${STATS:-no window})"
    fi
    if id="$(await_window '$5 > $4')" && lit_screenshot "$id" "$phone_shot"; then
        ok "C5 phone window not black ($STATS)"
    else
        bad "C5 phone window not captured or black (${STATS:-no window})"
    fi
    say "screenshots: $app_shot $phone_shot"
    stop_app
    stop_fakephone
}

# --- C6: resize -----------------------------------------------------------

# band_edges PNG — black edges of the drawn picture in a window screenshot,
# from the chrome state's frame= (window points) and video= (the picture's rect).
band_edges() {
    local file="$1" fw fh vx vy vw vh
    read -r fw fh vx vy vw vh <<<"$(chrome_state | tr ' ' '\n' \
        | awk -F'[=x,]' '/^frame=/ {printf "%s %s ", $2, $3} /^video=/ {printf "%s %s %s %s", $2, $3, $4, $5}')"
    python3 "$MACOS/scripts/band-edges.py" "$file" "$fw" "$fh" "$vx" "$vy" "$vw" "$vh"
}

# check_mirror_band — the phone mirror's black band (the person's report,
# 2026-10-22). A real phone's frame can carry a band at the right and bottom
# when its encoder size and the screen's aspect differ; --pad makes one, and
# window.content says where the picture is. At every window size the picture
# the Mac draws must have no black edge: the Mac crops to the picture.
check_mirror_band() {
    clean
    rm -f "$WORK/chrome.txt"
    FAKE_ARGS="--first-frame-delay 1 --pad" start_fake || return 1
    mkdir -p "$WORK/control"
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK/control" --quit-after 90
    if ! wait_until 20 chrome_has "loading=0"; then
        bad "BAND the mirror showed no first frame (state: $(chrome_state))"
        stop_app; stop_fakephone; return 1
    fi
    local step size previous file id edges
    # Portrait window sizes in points, odd ones included: each changes the aspect a little.
    step=0
    for size in "" 430x760 384x571 333x741 512x611 297x645; do
        step=$((step + 1))
        if [ -n "$size" ]; then
            previous="$(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+')"
            mirror_control resize-step "${size%x*}" "${size#*x}" \
                || { bad "BAND step $step: resize-step: $CONTROL_REPLY"; break; }
            wait_until 15 [ "$(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+')" != "$previous" ] \
                || { bad "BAND step $step: the window did not change size"; break; }
        fi
        # The picture of the new size: a config and its first frame, then the grab.
        sleep 2
        file="$WORK/band-$step.png"
        id="$(await_window '$5 > $4')" || { bad "BAND step $step: no phone window"; break; }
        screencapture -x -o -l"$id" "$file"
        edges="$(band_edges "$file")"
        if [ "$edges" = "top=0 bottom=0 left=0 right=0" ]; then
            ok "BAND step $step: no black edge ($(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+'), picture $(chrome_state | grep -oE 'video=[0-9,]+'))"
        else
            bad "BAND step $step: black edges $edges ($(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+'), picture $(chrome_state | grep -oE 'video=[0-9,]+'))"
        fi
    done
    stop_app
    stop_fakephone
}

check_resize() {
    begin_shared || return 1
    # The video's pixels are the window's points at the run's backing scale
    # (VideoGeometry.displayPixels), so each pt size below is the pixel size
    # these assertions have always named, divided by that scale: at 1x the
    # window is twice as big in points and the phone sees what it saw at 2x.
    # The cap case asks for more than 2560 pt at 1x so the 2560 px cap stays in
    # play; a window bigger than the display has to be possible for any of this
    # to mean anything, and the app sets frames rather than dragging them.
    local scale="$RUN_SCALE" w h
    w=$((1600 / scale)); h=$((1200 / scale))
    open_shared --open com.android.settings --resize-stream "1:${w}x${h}-pt" || return 1
    # The window is wxh pt and the video is all of it.
    wait_until 30 video_config_have 1600 1200 \
        && ok "[WIN-5] C6 new video config 1600x1200 (the whole ${w}x${h} pt window, at ${scale}x)" || bad "[WIN-5] C6 no new config"
    events_have '"t":"window.resize"' \
        && ok "[WIN-6] C6 window.resize sent" || bad "[WIN-6] C6 no window.resize"
    screenshot "$w" "$WORK/resize.png" && say "screenshot: $WORK/resize.png"
    stop_app

    # Non-16:9 shapes: tall, then ultra-wide (capped at 2560 px, aspect kept).
    w=$((1200 / scale)); h=$((1800 / scale))
    if [ "${PD_E2E_TALL_SCREEN:-1}" = "0" ]; then
        # The VM's display cannot host this window: at 2x its guest offers no
        # mode with 952 pt of visible height (the VM screen is small and a
        # headless boot keeps the guest's own mode). A 1x screen would need
        # 1800 pt, and every other size here is written for 2x.
        skip "C6 the tall shape" "no 2x mode on this screen has 952 pt of visible height, so a ${w}x${h} pt window would be clamped"
    else
        open_shared --open com.android.settings --resize-stream "1:${w}x${h}-pt" || return 1
        if wait_until 30 video_config_have 1200 1800; then
            ok "[WIN-5] C6 tall shape resized to 1200x1800 (${w}x${h} pt at ${scale}x, the encoder's 2 px alignment)"
        else
            bad "[WIN-5] C6 no tall config (last video $(last_video_size))"
        fi
        screenshot "$w" "$WORK/resize-tall.png" && say "screenshot: $WORK/resize-tall.png"
        stop_app
    fi

    w=$((3200 / scale)); h=$((1000 / scale))
    open_shared --open com.android.settings --resize-stream "1:${w}x${h}-pt" || return 1
    wait_until 30 video_config_have 2560 800 \
        && ok "[WIN-5] C6 ultra-wide capped to 2560x800 (aspect kept)" || bad "[WIN-5] C6 no capped config"
    # dpi = 160 x the video's pixel ratio x density (VideoGeometry.dpi): the
    # capped 2560 px across the window's w pt.
    local want_dpi=$((160 * 2560 / w))
    events_have "\"dpi\":$want_dpi" \
        && ok "[WIN-5] C6 capped size lowers the dpi to $want_dpi" || bad "[WIN-5] C6 dpi did not follow the cap"
    screenshot "$w" "$WORK/resize-wide.png" || screenshot_widest "$WORK/resize-wide.png" \
        && say "screenshot: $WORK/resize-wide.png"
    stop_app

    # --- Live resize: the old frame fills the window until the answer ---
    # A fresh phone holds its VIDEO_CONFIG back for a moment after
    # window.resize (--resize-delay-ms). The app asks 2 s after the window
    # opens, so the window keeps the old frame in its new shape: while the
    # answer is pending the frame is cropped to fill it (no black bars), and
    # the answer's own frame is the normal rule again. The screenshots are
    # taken within the 2 s fill timeout (VideoLayerView.resizeFillTimeout).
    end_shared
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--resize-delay-ms 4000" start_fake || return 1
    FAKE_ARGS=""
    # Immersive: the window is exactly the stream, so each of its four edges
    # is the picture's (the default Framed draws a frame round it).
    defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "pill"
    launch_shared --connect "127.0.0.1:$PORT" || return 1
    local fw=640 fh=640 bar=0 edges win ew eh
    ew=$((fw * scale)); eh=$((fh * scale))
    open_shared --open com.android.settings --float-windows \
        --resize-stream "1:${fw}x${fh}-pt" || return 1
    wait_until 30 events_have '"ev":"video","stream":1,"config":true' \
        || bad "C6 live resize: no first video config"
    if win="$(await_window "\$4 == $fw")" && { sleep 0.2; shot_window "$win" "$WORK/resize-fill.png"; }; then
        # The screenshot is taken as the window takes its new shape (inside
        # the 2 s fill timeout); the phone's held answer comes 0.3 s later.
        wait_until 5 events_have '"ev":"resize","held":true' \
            && ok "C6 live resize: the phone held its answer (no config at the new size yet)" \
            || bad "C6 live resize: the phone did not hold the resize answer"
        edges="$(edge_kinds "$WORK/resize-fill.png" "$fw" $((fh + bar)) "$bar")"
        [ "$edges" = "left=stream right=stream bottom=stream top=stream" ] \
            && ok "[WIN-6] C6 live resize: the last frame fills the window, no black bars while the answer is held ($edges)" \
            || bad "[WIN-6] C6 live resize: bars while the answer is held ($edges)"
        say "screenshot: $WORK/resize-fill.png"
    else
        bad "C6 live resize: no window ${fw} pt wide to capture"
    fi
    wait_until 30 video_config_have "$ew" "$eh" \
        || bad "C6 live resize: no answer at ${ew}x${eh} (last video $(last_video_size))"
    local tries=12
    while [ "$tries" -gt 0 ]; do
        shot_window "$win" "$WORK/resize-fill-done.png" || break
        edges="$(edge_kinds "$WORK/resize-fill-done.png" "$fw" $((fh + bar)) "$bar")"
        [ "$edges" = "left=stream right=stream bottom=stream top=stream" ] && break
        sleep 0.25
        tries=$((tries - 1))
    done
    [ "$edges" = "left=stream right=stream bottom=stream top=stream" ] \
        && ok "[WIN-6] C6 live resize: after the answer the picture is the settled one ($edges)" \
        || bad "[WIN-6] C6 live resize: after the answer ($edges)"
    say "screenshot: $WORK/resize-fill-done.png"

    # A fast drag: ten steps 30 ms apart while the phone holds its answer. At
    # every step the last frame must cover the window (video_gap=0): the
    # display layer follows the view with no implicit animation, so no black
    # band appears while the picture catches up (the person's recording).
    end_shared
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--resize-delay-ms 6000" start_fake || return 1
    FAKE_ARGS=""
    launch_shared --connect "127.0.0.1:$PORT" --debug-chrome-state "$WORK/chrome.txt" || return 1
    # The previous phase's last line is not this window's: start clean.
    rm -f "$WORK/chrome.txt"
    local step maxgap=0 gap deadline args=(--open com.android.settings --float-windows --debug-chrome-state "$WORK/chrome.txt")
    for step in 0 1 2 3 4 5 6 7 8 9; do
        args+=(--resize-stream "1:$(printf '%dx%d-pt@0.%02d' \
            $((520 + step * 30)) $((520 + step * 22)) $((30 + step * 3)))")
    done
    open_shared "${args[@]}" || return 1
    deadline=$(( $(now_ms) + 1500 ))
    while [ "$(now_ms)" -lt "$deadline" ]; do
        gap="$(chrome_state | grep -oE 'video_gap=[0-9]+' | cut -d= -f2)"
        if [ -n "$gap" ] && [ "$gap" -gt "$maxgap" ]; then maxgap="$gap"; fi
        sleep 0.02
    done
    [ "$maxgap" -le 1 ] \
        && ok "[WIN-6] C6 fast resize: the picture covered the window at every step (max video_gap ${maxgap} px)" \
        || bad "[WIN-6] C6 fast resize: a black band while the layer caught up (max video_gap ${maxgap} px)"
    stop_app
    stop_fakephone

    # The phone window mirrors the phone's own screen: no fill, no crop, and
    # the bar above it mirrors the screen's top rows (never a black gap).
    next_shared
    open_shared --open-phone --float-windows --debug-chrome-state "$WORK/chrome.txt" || return 1
    wait_until 30 events_have '"ev":"video","stream":1,"config":true' \
        || bad "C6 phone window: no video config"
    local pw ph
    read -r win _ _ pw ph <<< "$(windows | awk '$5 > $4 {print; exit}')"
    if [ -n "${win:-}" ] && shot_window "$win" "$WORK/resize-phone.png"; then
        # The phone's own pattern has black regions at its edges; the precise
        # rule is the gap between the content and the drawn picture.
        if chrome_has "video_gap=0"; then
            ok "C6 phone window: the mirror fills the content, no black band (video_gap=0)"
        else
            bad "C6 phone window: a black band under the bar (state: $(chrome_state))"
        fi
        say "screenshot: $WORK/resize-phone.png"
    else
        bad "C6 phone window: no portrait window to capture"
    fi

    # A scripted drag on the phone window: ten monotonic proposals through the
    # same windowWillResize call AppKit makes for a mouse move. The window must
    # never snap back (v104 fought the hand: a mostly-down step after a
    # mostly-across one returned a smaller frame).
    local step prev_h="" frame_h monotonic=1
    for step in 0 1 2 3 4 5 6 7 8 9; do
        control resize-step $((500 + step * 30)) $((900 + step * 40)) \
            || { bad "C6 phone drag: resize-step: $CONTROL_REPLY"; monotonic=0; break; }
        frame_h="$(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+' | tail -1 | cut -dx -f2)"
        [ -n "$frame_h" ] || { bad "C6 phone drag: no frame in the chrome state"; monotonic=0; break; }
        if [ -n "$prev_h" ] && [ "$frame_h" -lt "$prev_h" ]; then
            bad "C6 phone drag: the window snapped back at step $step (${prev_h} -> ${frame_h})"
            monotonic=0
            break
        fi
        prev_h="$frame_h"
    done
    [ "$monotonic" = 1 ] \
        && ok "C6 phone drag: a monotonic drag keeps a monotonic window (height ${prev_h} pt)"
    # The delayed phone must not serve the next check in a shared run.
    end_shared
    check_mirror_band
}

# --- C6a: dragbar (WIN-58) -------------------------------------------------

check_dragbar() {
    clean
    # Compact: the stream under its band, nothing at the sides or bottom, so
    # every other edge of the window is the picture's edge.
    defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "bar"
    # The phone answers a resize the way the real one did while the person
    # dragged: 30-55 ms to encode its first frame at the new size, plus the
    # link. 150 ms keeps the last frame filling the window long enough to see
    # what the screen shows while it catches up.
    FAKE_ARGS="--resize-delay-ms 150" start_fake || return 1
    FAKE_ARGS=""
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --debug-control "$WORK-control" --quit-after 180
    local tries=60
    while ! control open --open com.android.settings --float-windows \
        --resize-stream "1:480x400-pt@0.2" --debug-chrome-state "$WORK/chrome.txt"; do
        tries=$((tries - 1))
        if [ "$CONTROL_REPLY" != "not online" ] || [ "$tries" -le 0 ]; then
            bad "DRAGBAR open: $CONTROL_REPLY"
            stop_app; stop_fakephone; return 1
        fi
        sleep 0.5
    done
    if ! wait_until 30 events_have '"ev":"video","stream":1,"config":true'; then
        bad "DRAGBAR no first video config"
        stop_app; stop_fakephone; return 1
    fi
    local bar id
    id="$(await_window '$4 == 480 && $5 > 400 && $5 < 460')" \
        || { bad "DRAGBAR no 480 pt Compact window over the 480x400 stream"; stop_app; stop_fakephone; return 1; }
    wait_until 10 chrome_has "loading=0" \
        || bad "DRAGBAR the first frame never filled the window (state: $(chrome_state))"
    sleep 1
    bar="$(titlebar_height)"
    [ -n "$bar" ] || { bad "DRAGBAR no title bar height in the state"; stop_app; stop_fakephone; return 1; }

    local spec name amount steps out cap before after before_config summary
    # 25 pt per data step: about 1500 pt/s at a 60 Hz cadence. The window
    # starts at 480 pt wide; right +300 and bottom +200 fit the 1280x800 run
    # display, and top +100 (growing upward) still fits.
    for spec in "right:300:12" "bottom:200:8" "top:100:4"; do
        IFS=: read -r name amount steps <<<"$spec"
        out="$WORK/dragbar-$name"
        rm -rf "$out"; mkdir -p "$out"
        before="$(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+' | tail -1)"
        before_config="$(last_config_size)"
        # `screencapture -l` reads the window's own pixels with no shadow, as
        # the chrome check does; a process per shot reaches about 7 frames a
        # second, which the report states.
        ( n=0; end=$(( $(now_ms) + 900 ))
          while [ "$(now_ms)" -lt "$end" ]; do
              n=$((n + 1))
              screencapture -x -o -l"$id" "$out/f-$n.png" 2>/dev/null || break
          done ) &
        cap=$!
        # The window's own live-resize path, one step every 16 ms. A quiet
        # host run may not post real mouse events (the pointer must stay on
        # the person's screen); `--post-to-pid` events do not start AppKit's
        # frame drag, and a visible run is not allowed for this check.
        control resize-drag "$name" "$amount" "$steps" 16 \
            || bad "DRAGBAR $name: resize-drag: $CONTROL_REPLY"
        wait "$cap"
        after="$(chrome_state | grep -oE 'frame=[0-9]+x[0-9]+' | tail -1)"
        if [ "$after" = "$before" ]; then
            bad "DRAGBAR $name: the drag did not resize the window ($before)"
        else
            say "DRAGBAR $name: window $before -> $after"
        fi
        wait_until 10 config_changed_from "$before_config" \
            || bad "DRAGBAR $name: the phone did not answer the drag's resize (last $(last_config_size))"
        summary="$(python3 "$MACOS/scripts/window-bands.py" --dir "$out" --bar "$bar" --scale "${RUN_SCALE:-1}")"
        case "$summary" in
            *"bad=none"*)
                ok "[WIN-58] DRAGBAR $name edge: no black strip wider than 2 px on any frame ($summary)" ;;
            *)
                bad "[WIN-58] DRAGBAR $name edge: a black strip on the screen ($summary)" ;;
        esac
        [ -f "$out/worst-$name.png" ] && say "crop: $out/worst-$name.png"
        sleep 0.4
    done
    stop_app
    stop_fakephone
}

# --- C6b: crispness (ISS-39) ---------------------------------------------

# The last app stream's video config, as "WxH" pixels.
last_config_size() {
    python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
size = ""
for line in open(sys.argv[1], errors="replace"):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    if event.get("ev") == "video" and event.get("config") and event.get("stream") == 1:
        size = "%dx%d" % (event.get("w"), event.get("h"))
print(size)
PY
}

# config_changed_from <WxH> — the newest config is a different, real size.
config_changed_from() {
    local now
    now="$(last_config_size)"
    [ -n "$now" ] && [ "$now" != "$1" ]
}

# window_at <W> — the first window is W points wide and its first frame is up.
window_at() {
    python3 - "$(chrome_state)" "$1" <<'PY'
import re, sys
state, width = sys.argv[1], int(sys.argv[2])
frame = re.search(r"frame=(\d+)x(\d+)", state)
sys.exit(0 if frame and int(frame.group(1)) == width and "loading=0" in state else 1)
PY
}

# check_crisp — the phone draws a still pattern of 1 px line pairs and small
# text; the Mac's window is captured at backing pixels and compared with the
# encoder's own source. The pair is one size whose pixels are not multiples of
# 16 (2406x1386 at 2x) and one that is (2400x1376). On a phone that reports its
# encoder alignment the moved metric is the proof (ISS-39).
check_crisp() {
    local control="1200x688" odd="1203x693"
    local cr="$WORK/crisp" scale="$RUN_SCALE"
    check_crisp_size() {
        local label="$1" w="${2%x*}" h="${2#*x}"
        local want_w=$((w * scale)) want_h=$((h * scale)) win crop gt initial metrics psnr contrast shot_h
        rm -f "$WORK/chrome.txt"
        open_shared --open com.android.settings --float-windows \
            --resize-stream "1:${w}x${h}-pt" --debug-chrome-state "$WORK/chrome.txt" \
            || { bad "[CRISP] $label: the window did not open"; return 1; }
        initial="$(last_config_size)"
        wait_until 30 config_changed_from "$initial" \
            || { bad "[CRISP] $label: no config after the resize (still ${initial:-none})"; return 1; }
        win="$(await_window "\$4 == $w")" \
            || { bad "[CRISP] $label: no ${w}x${h} pt window"; return 1; }
        # The answer's own frame, then a moment of stillness: the pattern is
        # static, so this is the fresh keyframe the resize's new encoder sent.
        wait_until 10 window_at "$w" \
            || { bad "[CRISP] $label: the window never settled at ${w} pt wide ($(chrome_state | grep -oE ' frame=[0-9x]+' | tr '\n' ' '))"; return 1; }
        sleep 1
        shot_window "$win" "$WORK/crisp-$label-window.png" \
            || { bad "[CRISP] $label: no window capture"; return 1; }
        # The video is the window's bottom h*scale rows (in Immersive, all of
        # it). This is the drawn rect for these two sizes both before the fix
        # (the quantisation is stretched) and after it (1:1).
        shot_h="$(sips -g pixelHeight "$WORK/crisp-$label-window.png" 2>/dev/null \
            | awk '/pixelHeight/{print $2}')"
        [ -n "$shot_h" ] || { bad "[CRISP] $label: cannot read the capture"; return 1; }
        crop="0,$((shot_h / scale - h)),$w,$h"
        gt="$(last_config_size)"
        [ -f "$cr/pattern-$gt.png" ] \
            || { bad "[CRISP] $label: the phone wrote no pattern for $gt (have: $(ls "$cr" 2>/dev/null | tr '\n' ' '))"; return 1; }
        metrics="$(python3 "$MACOS/scripts/crisp-metric.py" \
            --capture "$WORK/crisp-$label-window.png" --reference "$cr/pattern-$gt.png" \
            --regions "$cr/pattern-$gt.json" --crop "$crop" --scale "$scale" \
            --save-crop "$SHOTS/crisp-$label.png" \
            --save-zoom "$SHOTS/crisp-$label-zoom4.png" 2>&1)" \
            || { bad "[CRISP] $label: the metric failed: $metrics"; return 1; }
        psnr="$(sed -n 's/.*psnr=\([0-9.]*\).*/\1/p' <<<"$metrics")"
        contrast="$(sed -n 's/.*contrast=\([0-9.]*\).*/\1/p' <<<"$metrics")"
        say "CRISP $label window=${w}x${h}pt stream=$gt $metrics"
        echo "$psnr $contrast" > "$WORK/crisp-$label.txt"
        [ "$gt" = "${want_w}x${want_h}" ] \
            && ok "[CRISP] $label: the stream is the window's ${want_w}x${want_h} backing pixels" \
            || bad "[CRISP] $label: the stream is $gt, not the window's ${want_w}x${want_h} backing pixels"
    }

    end_shared
    rm -rf "$cr"
    mkdir -p "$cr" "$SHOTS"
    : > "$WORK/events.jsonl"
    FAKE_ARGS="--encoder-report --encoder-align 2 --crisp-pattern $cr" start_fake || return 1
    FAKE_ARGS=""
    # Immersive: the window is exactly the stream (the default Framed adds
    # a frame round it), so the window's width is the stream's.
    defaults write "$DEFAULTS_SUITE" "chrome.style.com.android.settings" -string "pill"
    launch_shared --connect "127.0.0.1:$PORT" || return 1

    check_crisp_size control "$control"
    next_shared
    check_crisp_size odd "$odd"

    local c_psnr c_con o_psnr o_con
    read -r c_psnr c_con < "$WORK/crisp-control.txt" 2>/dev/null || true
    read -r o_psnr o_con < "$WORK/crisp-odd.txt" 2>/dev/null || true
    if [ -n "${c_psnr:-}" ] && [ -n "${o_psnr:-}" ]; then
        # The fixed non-multiple size must reach the control within this margin:
        # the same encoder, bitrate and decoder, so the only difference left is
        # the size's phase against the window's pixels.
        if python3 - "$c_psnr" "$c_con" "$o_psnr" "$o_con" <<'PY'
import sys
control_psnr, control_con, odd_psnr, odd_con = (float(v) for v in sys.argv[1:5])
# The measured pair: 49.31 dB / 1.000 control and 52.66 dB / 1.000 on the
# non-multiple size with the fix; 40.89 dB / 0.801 when it was stretched.
# 1 dB and 0.03 leave room for one encoder keyframe's own noise.
sys.exit(0 if odd_psnr >= control_psnr - 1.0 and odd_con >= control_con - 0.03 else 1)
PY
        then
            ok "[CRISP] non-multiple size scores like the control (psnr ${o_psnr} vs ${c_psnr} dB, contrast ${o_con} vs ${c_con})"
        else
            bad "[CRISP] non-multiple size is worse than the control (psnr ${o_psnr} vs ${c_psnr} dB, contrast ${o_con} vs ${c_con})"
        fi
    fi
    say "screenshots: $SHOTS/crisp-control.png $SHOTS/crisp-control-zoom4.png $SHOTS/crisp-odd.png $SHOTS/crisp-odd-zoom4.png"
    end_shared
}

# --- Zoom: a stream window's double-click resize ----------------------------

# check_zoom — double-clicking a live stream window's title bar must resize it
# as smoothly as a live drag does, and must not re-render the phone per
# animation step. `--debug-stream-zoom` zooms the window through NSWindow.zoom
# (the title bar's own path), unzooms, then makes the same size change with a
# scripted live drag; the fake phone's log is the authority for the resize
# requests each phase sent and their sizes.
check_zoom() {
    clean
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open com.android.settings --float-windows \
        --debug-stream-zoom "$WORK/stream-zoom.json" --quit-after 60
    wait_until 25 window_rx window.open "com.android.settings" \
        || bad "ZOOM the app window never opened"
    if wait_until 60 [ -s "$WORK/stream-zoom.json" ]; then
        local limit report
        limit="$(nfr_limit stream_zoom_frame_p95_ms)"
        if report="$(python3 "$MACOS/scripts/stream-zoom.py" \
                "$WORK/stream-zoom.json" "$WORK/events.jsonl" "$limit")"; then
            ok "[WIN-41] ZOOM the zoom is handled like a live resize, once at the end ($report)"
        else
            bad "[WIN-41] ZOOM the zoom is not a live resize ($report)"
        fi
    else
        bad "ZOOM no measurement (--debug-stream-zoom)"
    fi
    stop_app
    stop_fakephone
}

# check_stats — the per-window stats line and the phone's counters (ISS-40).
# The fake phone reports 60 fps, 7 dropped deltas, a QP of 24 and one forced
# 300 ms gap; the Mac's 5 s line must show them. A covered window is paused and
# must log nothing until it is visible again.
check_stats() {
    clean
    FAKE_ARGS="--stats-drop 7 --stats-qp 24 --stats-retrans 2 --stats-no-frame --frame-gap-after 8 --frame-gap-ms 300 --no-backlog-restart" start_fake || return 1
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    launch --connect "127.0.0.1:$PORT" --open com.android.settings \
        --debug-control "$WORK-control" --quit-after 150
    if ! wait_until 25 window_rx window.open "com.android.settings"; then
        bad "STATS the app window never opened"
        stop_app; stop_fakephone
        return 1
    fi
    stats_log() {
        /usr/bin/log show --last 5m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -F " stats stream="
    }
    stats_lines_file() {
        stats_log > "$WORK/stats.txt"
        grep -c . "$WORK/stats.txt" 2>/dev/null || true
    }
    stats_ready() { [ "$(stats_lines_file)" -ge 1 ]; }
    if ! wait_until 20 stats_ready; then
        bad "STATS no stats line within 20 s"
        stop_app; stop_fakephone
        return 1
    fi
    ok "STATS the first stats line appeared"
    # The fake encoder and the first frames take a few seconds: wait past the
    # 5 s warm-up lines, then judge the steady ones.
    sleep 20
    stats_lines_file >/dev/null
    python3 - "$WORK/stats.txt" > "$WORK/stats-metrics.txt" <<'PY'
import statistics, sys
rows = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    if " stats stream=" not in line:
        continue
    fields = {}
    for word in line.split():
        if "=" in word:
            key, value = word.split("=", 1)
            fields[key] = value
    if fields.get("stream") == "1":
        rows.append(fields)
def number(key, row):
    try:
        return float(row[key])
    except (KeyError, ValueError):
        return None
steady = [r for r in rows if (number("rx_fps", r) or 0) > 0]
recent = steady[-3:] if steady else rows
rx = [v for v in (number("rx_fps", r) for r in recent) if v is not None]
shown = [v for v in (number("shown_fps", r) for r in recent) if v is not None]
e2e = [v for v in (number("e2e_p50", r) for r in recent) if v is not None]
drop = sum([int(number("phone_drop", r) or 0) for r in rows] + [0])
episodes = sum([int(number("drop_ep", r) or 0) for r in rows] + [0])
# The forced 300 ms gap is one freeze between 250 and 600 ms on some line.
# Startup can add its own, longer gaps on the first lines: judge every line
# on its own instead of summing them.
forced = [r for r in rows
          if int(number("freeze_n", r) or 0) == 1
          and 250 <= (number("freeze_ms", r) or 0) <= 600]
freeze = 1 if forced else 0
qp = [v for v in (number("qp_p95", r) for r in recent) if v is not None]
# `phone_n` counts the phone's 2 s messages folded into each 5 s line: the
# fake phone sends one every 2 s, so each steady line covers at least two.
phone = [int(number("phone_n", r) or 0) for r in recent]
# The fake phone's pts follows wall clock across its forced gap, so the gap is
# a freeze and not a hitch. Startup can still hand over a burst late; the
# steady lines are the ones the line-level contract is about.
hitch = max([int(number("hitch_n", r) or 0) for r in recent] + [0])
# X0: the socket's own reading is a number on every steady line (the first
# line of a window has no earlier reading for the out-of-order delta).
tcp_ok = 1 if recent and all(
    number(key, r) is not None
    for r in recent for key in ("tcp_srtt", "tcp_rttvar", "tcp_ooo_kb")) else 0
# The fake phone sends two resends and one timeout per 2 s message, so a 5 s
# line sums exactly 2× and 1× its phone_n.
resend_ok = 1 if recent and all(
    number("ph_retrans", r) == 2 * (number("phone_n", r) or 0)
    and number("ph_rto", r) == (number("phone_n", r) or 0)
    and number("ph_lost", r) == 0
    for r in recent) else 0
print(len(rows),
      round(statistics.median(rx), 1) if rx else "-",
      round(statistics.median(shown), 1) if shown else "-",
      round(statistics.median(e2e), 1) if e2e else "-",
      drop, episodes, freeze,
      round(statistics.median(qp), 1) if qp else "-",
      hitch,
      ",".join(str(value) for value in phone) if phone else "-",
      tcp_ok, resend_ok)
PY
    local lines rx shown e2e drop episodes freeze qp hitch phone_n tcp_ok resend_ok
    read -r lines rx shown e2e drop episodes freeze qp hitch phone_n tcp_ok resend_ok < "$WORK/stats-metrics.txt"
    # An empty or short metrics line must fail an assertion below, not stop the
    # check with `unbound variable`.
    lines="${lines:-0}"
    rx="${rx:--}"
    shown="${shown:--}"
    e2e="${e2e:--}"
    drop="${drop:-0}"
    episodes="${episodes:-0}"
    freeze="${freeze:-0}"
    qp="${qp:--}"
    hitch="${hitch:-0}"
    phone_n="${phone_n:--}"
    tcp_ok="${tcp_ok:-0}"
    resend_ok="${resend_ok:-0}"
    say "STATS lines=$lines rx_fps=$rx shown_fps=$shown e2e_p50=$e2e phone_drop=$drop drop_ep=$episodes freeze_n=$freeze qp_p95=$qp hitch_n=$hitch phone_n=$phone_n tcp_ok=$tcp_ok resend_ok=$resend_ok"
    if [ "$phone_n" != "-" ] && printf '%s\n' "$phone_n" | tr ',' '\n' | awk '$1 < 2 { exit 1 }'; then
        ok "STATS every steady line folded in at least two phone messages (phone_n=$phone_n)"
    else
        bad "STATS a steady line carried fewer than two phone messages (phone_n=$phone_n)"
    fi
    [ "${lines:-0}" -ge 3 ] \
        && ok "STATS $lines lines in the 20 s watch" \
        || bad "STATS only ${lines:-0} lines in the 20 s watch"
    # The fake phone's encoder is 60 fps; +-25% is 45..75, wide enough for a
    # quiet run's scheduling and narrow enough to catch a stalled picture.
    if [ "$rx" != "-" ] && awk -v v="$rx" 'BEGIN { exit !(v >= 45 && v <= 75) }'; then
        ok "STATS rx_fps=$rx is within +-25% of the fake phone's 60 fps (45..75)"
    else
        bad "STATS rx_fps=$rx is outside 45..75"
    fi
    if [ "$e2e" != "-" ] && awk -v v="$e2e" 'BEGIN { exit !(v >= 0 && v <= 250) }'; then
        ok "STATS e2e_p50=${e2e} ms is plausible for the fake phone's own pts clock"
    else
        bad "STATS e2e_p50=$e2e ms is missing or implausible"
    fi
    [ "$drop" = "21" ] && [ "$episodes" = "3" ] \
        && ok "STATS phone_drop sums the 7 deltas in each of the fake phone's three messages (21) and drop_ep their three episodes" \
        || bad "STATS phone_drop=$drop drop_ep=$episodes, expected 21 and 3"
    [ "$freeze" = "1" ] \
        && ok "STATS one line counts the forced 300 ms gap as a single 250..600 ms freeze" \
        || bad "STATS no line reported freeze_n=1 with 250..600 ms (startup gaps excluded)"
    [ "$qp" = "24.0" ] \
        && ok "STATS the fake codec's QP 24 reaches qp_p95" \
        || bad "STATS qp_p95=$qp, expected 24.0"
    [ "$hitch" = "0" ] \
        && ok "STATS hitch_n=0 on the fake phone's steady encoder (its forced gap is a freeze, not a hitch)" \
        || bad "STATS hitch_n=$hitch, expected 0 (the fake phone's pts follows wall clock)"
    [ "$tcp_ok" = "1" ] \
        && ok "STATS every steady line carries the socket's tcp_srtt, tcp_rttvar and tcp_ooo_kb" \
        || bad "STATS a steady line is missing a numeric tcp_srtt/tcp_rttvar/tcp_ooo_kb"
    [ "$resend_ok" = "1" ] \
        && ok "STATS ph_retrans and ph_rto sum the fake phone's per-message resends (2 and 1) and ph_lost stays 0" \
        || bad "STATS ph_retrans/ph_rto/ph_lost do not sum the phone's messages"

    # The summary script must read the same saved lines (the reviewer uses it
    # on the real phone).
    if python3 "$MACOS/scripts/stats-summary.py" --file "$WORK/stats.txt" > "$WORK/stats-summary.txt" \
            && grep -q "stream 1:" "$WORK/stats-summary.txt" \
            && grep -q "rx_fps" "$WORK/stats-summary.txt"; then
        ok "STATS stats-summary.py reads the lines"
    else
        bad "STATS stats-summary.py did not summarise the lines"
    fi

    # A covered window is paused: no line while covered, lines again after.
    local before after resumed
    stats_lines_file >/dev/null
    before="$(grep -c . "$WORK/stats.txt" 2>/dev/null || true)"
    # The app's own minimize path (windowDidMiniaturize -> setPaused), the
    # same one a person's click takes; occlude only changes the watchdog's
    # window state and does not pause the stream.
    control open --minimize-stream 1:3 --deminimize-stream 1:13 \
        || bad "STATS control open (minimize): $CONTROL_REPLY"
    sleep 2
    stats_lines_file >/dev/null
    before="$(grep -c . "$WORK/stats.txt" 2>/dev/null || true)"
    sleep 6
    stats_lines_file >/dev/null
    after="$(grep -c . "$WORK/stats.txt" 2>/dev/null || true)"
    [ "$after" = "$before" ] \
        && ok "STATS a minimized window logs nothing ($before lines before and after 6 s)" \
        || bad "STATS a minimized window logged $((after - before)) more lines"
    sleep 8
    stats_lines_file >/dev/null
    resumed="$(grep -c . "$WORK/stats.txt" 2>/dev/null || true)"
    [ "$resumed" -gt "$after" ] \
        && ok "STATS lines resume after the window is visible again" \
        || bad "STATS no line after the window was shown again"

    # Every field of the documented line is present.
    local line field missing=""
    line="$(tail -1 "$WORK/stats.txt")"
    case "$line" in *"stats stream="*) ;; *) missing=" stats" ;; esac
    for field in stream size view place rx_fps shown_fps int_p95 int_p99 \
                 freeze_n freeze_ms hitch_n hitch_ms late_p99 mac_drop \
                 mac_drop_flush mac_drop_not_ready mac_drop_before_config \
                 mac_drop_paced mac_drop_awaiting_key chain_fed \
                 phone_drop \
                 drop_ep drop_ms skip kf kf_req key_not_idr ph_key_not_idr \
                 kbps target_kbps qp_p50 qp_p95 enc_p50 enc_p95 queue_p95 \
                 e2e_p50 e2e_p95 max_gap_ms tcp_srtt tcp_rttvar tcp_ooo_kb \
                 ph_retrans ph_rto ph_lost codec qp_avg; do
        case "$line" in
            *"$field="*) ;;
            *) missing="$missing $field" ;;
        esac
    done
    [ -z "$missing" ] \
        && ok "STATS the line carries every documented field" \
        || bad "STATS the line is missing:$missing"
    case "$line" in
        *"codec=avc"*) ok "STATS the line names the default codec=avc" ;;
        *) bad "STATS the line has no codec=avc" ;;
    esac
    case "$line" in
        *"qp_avg=24.0"*) ok "STATS the line carries the phone's qp_avg=24.0" ;;
        *) bad "STATS the line has no qp_avg=24.0" ;;
    esac

    # WIN-66 (ISS-10): the phone's no-frame episode reaches the Mac's log as
    # its record and then its end, once each (the fake phone repeats the open
    # episode in a second message, so a duplicate line would show here).
    no_frame_log() {
        /usr/bin/log show --last 5m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -F " no frame "
    }
    local no_frame_lines no_frame_open no_frame_ended
    no_frame_lines="$(no_frame_log)"
    no_frame_open="$(printf '%s\n' "$no_frame_lines" | grep -cF " no frame for 1.5s phase=draining " || true)"
    no_frame_ended="$(printf '%s\n' "$no_frame_lines" | grep -cF " no frame ended outcome=late after 2600ms" || true)"
    if [ "$no_frame_open" = "1" ] \
            && printf '%s\n' "$no_frame_lines" | grep -qF "display=virtual task=launched on=on keyguard=showing doze=idle screen=on nudge=0 out=0 kf=0 bytes=0"; then
        ok "[WIN-66] STATS the Mac logs the phone's no-frame record once with its closed tokens"
    else
        bad "[WIN-66] STATS the no-frame record line is missing or repeated ($no_frame_open)"
    fi
    [ "$no_frame_ended" = "1" ] \
        && ok "[WIN-66] STATS the Mac logs the episode's late end once" \
        || bad "[WIN-66] STATS the ended line is missing or repeated ($no_frame_ended)"

    # The closing totals line (WIN-55/56): complete over the window's whole
    # life, including the minimize stop above (covered_ms). The bench reads
    # these, so the check proves every field and a lifetime counter.
    stats_total_log() {
        /usr/bin/log show --last 5m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -F " stats total stream=1 "
    }
    stats_total_ready() { [ -n "$(stats_total_log)" ]; }
    control open --close-stream 1:0 || bad "STATS the window did not close: $CONTROL_REPLY"
    if wait_until 5 stats_total_ready; then
        ok "STATS the closing totals line appeared"
    else
        bad "STATS no stats total line after the window closed"
    fi
    local total_line total_missing=""
    total_line="$(stats_total_log | tail -1)"
    for field in secs rx_frames shown_frames hitch_n hitch_ms late_p99 \
                 phone_n phone_frames kf kf_req key_not_idr ph_key_not_idr \
                 drop_ep drop_ms susp_n susp_ms \
                 bytes rx_kbps e2e_p50 e2e_p95 covered_ms max_gap_ms tcp_ooo_kb tcp_srtt_max \
                 ph_retrans ph_rto ph_lost codec qp_avg; do
        case "$total_line" in
            *"$field="*) ;;
            *) total_missing="$total_missing $field" ;;
        esac
    done
    [ -z "$total_missing" ] \
        && ok "STATS the totals line carries every documented field" \
        || bad "STATS the totals line is missing:$total_missing"
    local total_codec total_qp total_rx
    total_field() {
        printf '%s\n' "$total_line" | tr ' ' '\n' | grep -F "$1=" | head -1 | cut -d= -f2
    }
    total_codec="$(total_field codec)"
    total_qp="$(total_field qp_avg)"
    total_rx="$(total_field rx_kbps)"
    [ "$total_codec" = "avc" ] \
        && ok "STATS totals codec=avc on the default H.264 arm" \
        || bad "STATS totals codec=${total_codec:-missing}, expected avc"
    [ "$total_qp" = "24.0" ] \
        && ok "STATS totals qp_avg=24.0 counts the fake phone's QP" \
        || bad "STATS totals qp_avg=${total_qp:-missing}, expected 24.0"
    if awk -v v="$total_rx" 'BEGIN { exit !(v > 0) }'; then
        ok "STATS totals rx_kbps=$total_rx is the Mac's received rate"
    else
        bad "STATS totals rx_kbps=${total_rx:-missing} is not positive"
    fi
    local total_drop_ep total_covered total_secs total_rx total_gap total_keys
    total_gap="$(total_field max_gap_ms)"
    total_keys="$(total_field key_not_idr)"
    total_drop_ep="$(total_field drop_ep)"
    total_covered="$(total_field covered_ms)"
    total_secs="$(total_field secs)"
    total_rx="$(total_field rx_frames)"
    [ "$total_drop_ep" = "3" ] \
        && ok "STATS totals drop_ep=3 folds the whole life's three episodes into one line" \
        || bad "STATS totals drop_ep=$total_drop_ep, expected 3"
    if [ -n "$total_covered" ] && awk -v v="$total_covered" 'BEGIN { exit !(v > 0) }'; then
        ok "STATS totals covered_ms=$total_covered counts the minimized pause"
    else
        bad "STATS totals covered_ms=${total_covered:-missing} does not count the minimized pause"
    fi
    if awk -v s="$total_secs" -v r="$total_rx" 'BEGIN { exit !(s > 0 && r > 0) }'; then
        ok "STATS totals secs=$total_secs rx_frames=$total_rx cover a live window"
    else
        bad "STATS totals secs=${total_secs:-missing} rx_frames=${total_rx:-missing} are not positive"
    fi
    if awk -v v="$total_gap" 'BEGIN { exit !(v > 0 && v <= 2500) }'; then
        ok "STATS totals max_gap_ms=$total_gap is a measured gap under the frozen mark"
    else
        bad "STATS totals max_gap_ms=${total_gap:-missing} is missing or over 2500"
    fi
    # The fake phone flags a key frame only for a real IDR (proto.is_idr), so
    # a non-zero count here would mean the Mac's check reads the wrong units.
    [ "$total_keys" = "0" ] \
        && ok "STATS totals key_not_idr=0 on the fake phone's IDR key frames" \
        || bad "STATS totals key_not_idr=$total_keys, expected 0"
    stop_app
    stop_fakephone
}

# --- C18: chain (WIN-87) ----------------------------------------------------

# check_chain — the reference chain across config changes and resize storms.
# The fake phone re-sends its VIDEO_CONFIG every 4 s WITHOUT restarting the
# encoder (what the phone's resume does): the deltas that follow reference the
# frames the Mac just flushed, so a Mac that feeds them shows garbage until the
# next IDR. On top of that the phone mirror is resized every 2-4 s for 60 s.
# Pass: every break is restored by a keyframe within 600 ms, no delta reaches
# the layer while the chain is broken (`chain_fed=0`), and no display-layer
# failure. The reasons are printed for the report.
check_chain() {
    clean
    # Phase A: no storm, just the fake encoder's own 10 s GOP. The reviewer's
    # real-phone session showed one mac_drop in every 5 s line with kf=1; the
    # split names the path that discards at a keyframe.
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows
    if ! wait_until 30 events_have '"ev":"video","stream":1,"config":true'; then
        bad "[WIN-87] CHAIN the phone mirror never showed its first frame"
        stop_app; stop_fakephone; return 1
    fi
    sleep 35
    stop_app
    stop_fakephone
    /usr/bin/log show --last 4m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
        > "$WORK/chain-baseline.txt"
    python3 - "$WORK/chain-baseline.txt" > "$WORK/chain-baseline-summary.txt" <<'PY'
import sys
rows = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    if " stats stream=" not in line:
        continue
    fields = {}
    for word in line.split():
        if "=" in word:
            key, value = word.split("=", 1)
            fields[key] = value
    try:
        kf = int(fields.get("kf", "0"))
    except ValueError:
        continue
    if kf >= 1:
        keys = ("mac_drop", "mac_drop_flush", "mac_drop_not_ready",
                "mac_drop_before_config", "mac_drop_paced", "chain_fed")
        rows.append("kf=%d %s" % (kf, " ".join("%s=%s" % (k, fields.get(k, "-")) for k in keys)))
print(" | ".join(rows[-4:]) if rows else "none")
PY
    say "CHAIN baseline lines with kf>=1: $(cat "$WORK/chain-baseline-summary.txt")"

    # Phase B: the phone re-sends its config every 4 s without restarting the
    # encoder (what a resume does). Those configs are byte for byte the
    # applied one, so the Mac keeps its decoder and chain (WIN-63); the breaks
    # come from the resizes, every 2-4 s for 60 s, each a new size.
    clean
    rm -rf "$WORK-control"
    mkdir -p "$WORK-control"
    rm -f "$WORK/chrome.txt"
    FAKE_ARGS="--config-every 4" start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --open-phone --float-windows \
        --debug-chrome-state "$WORK/chrome.txt" --debug-control "$WORK-control"
    if ! wait_until 30 chrome_has "loading=0"; then
        bad "[WIN-87] CHAIN the phone mirror never showed its first frame (state: $(chrome_state))"
        stop_app; stop_fakephone; return 1
    fi
    # 60 s: a resize every 2-4 s through the window's own windowWillResize
    # path, while the phone's configs land every 4 s on their own.
    local deadline=$(( $(now_ms) + 60000 )) step=0 w h
    while [ "$(now_ms)" -lt "$deadline" ]; do
        w=$((480 + (step % 5) * 28))
        h=$((860 + (step % 4) * 40))
        control resize-step "$w" "$h" || bad "[WIN-87] CHAIN resize-step $w $h: $CONTROL_REPLY"
        step=$((step + 1))
        if [ $((step % 3)) -eq 0 ]; then sleep 4; else sleep 2; fi
    done
    # The last break may still be waiting for its keyframe; give it the same
    # 600 ms the rule gives the phone, then read the whole run's lines.
    sleep 1
    stop_app
    stop_fakephone
    /usr/bin/log show --last 6m --info --style syslog \
        --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
        > "$WORK/chain-log.txt"
    python3 - "$WORK/chain-log.txt" > "$WORK/chain-summary.txt" <<'PY'
import re
import sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read()
reasons = re.findall(r"chain broken reason=([a-z_]+)", text)
restored = [int(ms) for ms in re.findall(r"chain restored after (\d+)", text)]
stats = [line for line in text.splitlines() if " stats stream=" in line]
fed = []
for line in stats:
    match = re.search(r"chain_fed=(\d+)", line)
    if match:
        fed.append(int(match.group(1)))
failed = len(re.findall(r"display layer failed", text))
print(len(reasons), len(restored), max(restored or [0]), max(fed or [0]),
      min(fed or [0]), len(fed), failed,
      ",".join(sorted(set(reasons))) or "none")
PY
    read -r breaks restores longest fed_max fed_min stat_lines layer_failures reason_tokens \
        < "$WORK/chain-summary.txt"
    say "CHAIN breaks=$breaks restored=$restores longest_ms=$longest chain_fed_max=$fed_max lines=$stat_lines failures=$layer_failures reasons=$reason_tokens"
    [ "$breaks" -ge 10 ] \
        && ok "[WIN-87] CHAIN the storm broke the chain $breaks times (reasons: $reason_tokens)" \
        || bad "[WIN-87] CHAIN only $breaks chain breaks in 60 s of config and resize storms"
    [ "$restores" -ge 1 ] && [ "$longest" -le 600 ] \
        && ok "[WIN-87] CHAIN every restore (${restores} of them) came within ${longest} ms" \
        || bad "[WIN-87] CHAIN restore took ${longest} ms over ${restores} restores (limit 600)"
    [ "$fed_max" = "0" ] && [ "$stat_lines" -ge 3 ] \
        && ok "[WIN-87] CHAIN no delta reached the layer while awaiting a key (chain_fed=0 on $stat_lines lines)" \
        || bad "[WIN-87] CHAIN chain_fed reached $fed_max: deltas were fed after a break (${stat_lines} lines)"
    [ "$layer_failures" = "0" ] \
        && ok "[WIN-87] CHAIN no display layer failed" \
        || bad "[WIN-87] CHAIN $layer_failures display layer failures"
    case ",$reason_tokens," in
        *,config,*) ok "[WIN-87] CHAIN the reason tokens are closed ($reason_tokens)" ;;
        *) bad "[WIN-87] CHAIN no config break was logged (reasons: $reason_tokens)" ;;
    esac
}

# check_netvideo — stream.net=video marks the dialled stream socket (N1). The
# session's strategy line carries the value getsockopt reads back, so the run
# proves the option landed instead of trusting the write.
check_netvideo() {
    clean
    defaults write "$DEFAULTS_SUITE" stream.net -string video
    start_fake || return 1
    launch --connect "127.0.0.1:$PORT" --quit-after 60
    net_strategy() {
        /usr/bin/log show --last 2m --info --style syslog \
            --predicate "subsystem == \"app.contigua.mac\" AND processID == $APP_PID" 2>/dev/null \
            | grep -F "session mac strategy:"
    }
    video_line() { net_strategy | grep -F "net=video net_svc=3"; }
    if wait_until 20 video_line; then
        ok "N1 stream.net=video marks the stream socket (the read-back is 3)"
    else
        bad "N1 no 'session mac strategy: net=video net_svc=3' line; saw: $(net_strategy | tail -1)"
    fi
    stop_app
    stop_fakephone
    defaults delete "$DEFAULTS_SUITE" stream.net >/dev/null 2>&1
}


# --- Live Text (ROADMAP v0.2 #3) ------------------------------------------

# frames_n — the newest frame counter line's cumulative count (--frame-events).
frames_n() {
    grep '"ev":"frames"' "$WORK/events.jsonl" 2>/dev/null | tail -1 \
        | grep -o '"n":[0-9]*' | cut -d: -f2
}

# The mode's script (--debug-livetext, DebugLiveText.swift): enter on the
# video-filled stream, read the word back through VisionKit, stay in the mode
# while the harness sends input that must not reach the phone, copy the frozen
# frame, leave, then enter again and resize the window: that drops to idle.
check_livetext() {
    clean
    # nav_count — how many `nav back` messages the phone received (rx events).
    nav_count() {
        python3 - "$WORK/events.jsonl" <<'PY'
import json, sys
n = 0
for line in open(sys.argv[1]):
    try:
        event = json.loads(line)
    except ValueError:
        continue
    msg = event.get("msg") if event.get("ev") == "rx" else None
    if isinstance(msg, dict) and msg.get("t") == "nav" \
            and msg.get("stream") == 1 and msg.get("action") == "back":
        n += 1
print(n)
PY
    }
    # The script's own result lines, counted by re-reading the log on every
    # poll (a $( ) inside a wait_until argument is evaluated once, at the call).
    idle_count() { grep -c '"op":"idle"' "$WORK/app.log" 2>/dev/null; }
    two_idles() { [ "$(idle_count)" -ge 2 ]; }
    FAKE_ARGS="--text-frame CONTIGUA --frame-events" start_fake || return 1
    FAKE_ARGS=""
    rm -f "$WORK/lt-copy-go" "$WORK/livetext.png"
    # The phone window's Back button and the Navigate shortcut run the same
    # controller action this check drives.
    printf '%s\n' \
        "wait-warm 180" \
        "enter 1" \
        "wait-analysis CONTIGUA" \
        "drag-check" \
        "nav back" \
        "waitfile $WORK/lt-copy-go 120" \
        "copy-image $WORK/livetext.png" \
        "exit" \
        "wait-idle" \
        "enter 1" \
        "wait-analysis" \
        "resize 1 1200 800" \
        "wait-idle" \
        "nav back" > "$WORK/livetext.txt"
    launch --connect "127.0.0.1:$PORT" --open com.android.settings \
        --debug-livetext "$WORK/livetext.txt" \
        --quit-after 320
    wait_until 30 events_have '"ev":"video","stream":1,"config":true' \
        || { bad "LT no video config"; stop_app; stop_fakephone; return 1; }

    # The launch warm-up finished (LiveTextWarmer): the analysis below is the
    # one a person gets minutes into a session, not a cold service's first call.
    if wait_until 200 grep -q '"op":"warm"' "$WORK/app.log"; then
        grep '"op":"warm"' "$WORK/app.log" | tail -1 | grep -q '"ok":true' \
            && ok "LT the launch warm-up finished" \
            || bad "LT the launch warm-up never finished ($(grep '"op":"warm"' "$WORK/app.log" | tail -1))"
    else
        bad "LT the warm-up never reported"
    fi

    # Enter + VisionKit: the frozen frame carries CONTIGUA.
    if wait_until 120 grep -q '"ok":true,"op":"analysis"' "$WORK/app.log"; then
        local line
        line="$(grep '"ok":true,"op":"analysis"' "$WORK/app.log" | tail -1)"
        case "$line" in
            *'"state":"shown"'*) ok "LT enter froze the frame and VisionKit finished" ;;
            *) bad "LT analysis did not reach shown ($line)" ;;
        esac
        case "$line" in
            *'"hasText":true'*) ok "LT the overlay found text" ;;
            *) bad "LT no text in the frozen frame ($line)" ;;
        esac
        case "$line" in
            *'"contains":true'*) ok "LT the analysis reads CONTIGUA" ;;
            *) bad "LT the analysis does not contain CONTIGUA ($line)" ;;
        esac
        # Entry starts with VisionKit's Live Text button on: every recognised
        # item is highlighted. (Before v103's hotfix it started off, so the
        # person saw the text but no highlights until they pressed the button.)
        case "$line" in
            *'"highlights":true'*) ok "LT the Live Text highlight button is on after the analysis" ;;
            *) bad "LT the Live Text highlight button is off after the analysis ($line)" ;;
        esac
        # The person waits in the mode for the words: the entry is done when the
        # analysis is (v105 took 8-13 s and left, or never had text at all).
        local ms
        ms="$(grep -o '"ms":[0-9]*' <<< "$line" | cut -d: -f2)"
        if [ -n "${ms:-}" ] && [ "${ms:-0}" -lt 3000 ]; then
            ok "LT the analysis read the frame ${ms} ms after entering (< 3000)"
        else
            bad "LT the analysis took ${ms:-?} ms after entering (limit 3000)"
        fi
        # The entry diagnostics: the frozen frame's size, its pixel format and
        # its mean luma, so a blank frame is visible in the log next time.
        # The three facts, not their order: the log's keys are sorted.
        if grep -q '"frameFormat":"BGRA"' <<< "$line" \
            && grep -q '"frameW":896' <<< "$line" \
            && grep -q '"frameH":592' <<< "$line"; then
            ok "LT the entry logs the frozen frame's size and format"
        else
            bad "LT the entry does not log the frame diagnostics ($line)"
        fi
        local mean
        mean="$(grep -o '"frameMean":[0-9]*' <<< "$line" | cut -d: -f2)"
        if [ -n "${mean:-}" ] && [ "${mean:-0}" -gt 20 ]; then
            ok "LT the frozen frame is not blank (mean luma $mean)"
        else
            bad "LT the frozen frame looks blank (mean luma ${mean:-?})"
        fi
    else
        bad "LT no analysis result (app log: $(tail -3 "$WORK/app.log"))"
    fi

    # The overlay takes the person's drag through the window's own hit test:
    # v104 set the highlight flag and the drag stopped reaching VisionKit.
    if wait_until 20 grep -q '"op":"drag"' "$WORK/app.log"; then
        local drag
        drag="$(grep '"op":"drag"' "$WORK/app.log" | tail -1)"
        case "$drag" in
            *'"hit":"overlay"'*)
                ok "LT a drag at a recognised word hits the analysis overlay" ;;
            *) bad "LT the drag does not hit the overlay ($drag)" ;;
        esac
        # The quiet run's app is inactive, so VisionKit never starts the
        # selection itself (it needs the person's active window); the hit route
        # above is the e2e part, and LiveTextInteractionTests pins the set.
        case "$drag" in
            *'"supplementary":true'*) ok "LT the Live Text button is still there" ;;
            *) bad "LT the supplementary Live Text button is hidden ($drag)" ;;
        esac
    else
        bad "LT no drag-check result (app log: $(tail -3 "$WORK/app.log"))"
    fi

    # VM screenshots (visible runs only): the bar over the bright text frame,
    # once in the mode (controls dimmed, "Live Text" pill) and once at rest.
    if [ "$VISIBLE" = "1" ]; then
        local shotwin
        shotwin="$(await_window '$4 > 200 && $5 > 200')" || shotwin=""
        if [ -n "$shotwin" ]; then
            screencapture -x -o -l"$shotwin" "$WORK/livetext-dimmed.png" \
                && say "screenshot: $WORK/livetext-dimmed.png"
        fi
    fi

    # The mode freezes the bar: a Back press (the bar's button and ⌘[ run this
    # one controller action) must reach no phone while the picture is frozen.
    if wait_until 15 grep -q '"op":"nav"' "$WORK/app.log"; then
        local navs_frozen
        navs_frozen="$(nav_count)"
        [ "${navs_frozen:-0}" = "0" ] \
            && ok "LT in the mode a Back press sent no nav to the phone (bar and shortcut frozen)" \
            || bad "LT a Back press reached the phone in the mode ($navs_frozen nav)"
    else
        bad "LT no nav result in the mode"
    fi

    # While frozen the phone sends no frames (the mode paused the stream).
    local frames_frozen frames_after
    frames_frozen="$(frames_n)"
    sleep 1
    frames_after="$(frames_n)"
    if [ -z "${frames_frozen:-}" ]; then
        say "LT no frame counter yet when the mode froze (the stream paused before its first count)"
    elif [ "${frames_after:-0}" = "${frames_frozen:-0}" ]; then
        ok "LT the phone stopped sending frames while frozen (n=$frames_after)"
    else
        bad "LT frames kept flowing in the mode (n ${frames_frozen:-0} -> ${frames_after:-0})"
    fi


    # Copy Window Image: a PNG of exactly the stream's pixels.
    touch "$WORK/lt-copy-go"
    if wait_until 20 grep -q '"op":"copy"' "$WORK/app.log"; then
        local copy pw ph
        copy="$(grep '"op":"copy"' "$WORK/app.log" | tail -1)"
        if [ -s "$WORK/livetext.png" ]; then
            read -r pw ph <<< "$(python3 - "$WORK/livetext.png" <<'PY'
import struct, sys
data = open(sys.argv[1], "rb").read(33)
if data[:8] != b"\x89PNG\r\n\x1a\n":
    sys.exit(1)
w, h = struct.unpack(">II", data[16:24])
print(w, h)
PY
)"
            local want_w want_h
            want_w="$(grep -o '"w":[0-9]*' <<< "$copy" | cut -d: -f2)"
            want_h="$(grep -o '"h":[0-9]*' <<< "$copy" | cut -d: -f2)"
            if [ "${pw:-0}" = "${want_w:-x}" ] && [ "${ph:-0}" = "${want_h:-x}" ]; then
                ok "LT copy-image wrote a ${pw}x${ph} PNG, the stream's own pixels"
            else
                bad "LT copy-image is ${pw:-?}x${ph:-?}, the frame says ${want_w:-?}x${want_h:-?}"
            fi
        else
            bad "LT copy-image wrote no file ($copy)"
        fi
    else
        bad "LT no copy-image result"
    fi

    # Exit: live video again, the phone's frames flow (the counter moves).
    if wait_until 20 grep -q '"op":"idle"' "$WORK/app.log" \
        && grep '"op":"idle"' "$WORK/app.log" | tail -1 | grep -q '"ok":true' \
        && grep '"op":"idle"' "$WORK/app.log" | tail -1 | grep -q '"state":"idle"'; then
        ok "LT exit left the mode"
    else
        bad "LT exit stayed in the mode"
    fi
    local resumed
    resumed="$(frames_n)"
    # "Changed", not "grew": a resumed stream may restart the fakephone's
    # encoder, and its frame counter with it.
    if wait_until 20 eval '[ -n "$(frames_n)" ] && [ "$(frames_n)" != "${resumed:-0}" ]'; then
        ok "LT video frames render again after exit (n $resumed -> $(frames_n))"
    else
        bad "LT no frames after exit (n $resumed -> $(frames_n))"
    fi
    if [ "$VISIBLE" = "1" ] && [ -n "${shotwin:-}" ]; then
        screencapture -x -o -l"$shotwin" "$WORK/livetext-bar.png" \
            && say "screenshot: $WORK/livetext-bar.png"
    fi

    # A stream resize while in the mode drops back to idle.
    # The second enter runs VisionKit again; under load that alone can take
    # half a minute.
    if wait_until 220 grep -qF '"op":"resize"' "$WORK/app.log"; then
        wait_until 15 two_idles \
            && ok "LT a stream resize while in the mode dropped back to idle" \
            || bad "LT the resize did not return the mode to idle"
    else
        bad "LT the second enter/resize phase did not run"
    fi

    # VisionKit's service sometimes answers "no text" for a frame full of words
    # (v105's "analysis ready, 0 characters"); the mode asks again
    # (LiveTextView.analysisAttempts). Both analyses this run took — the second
    # enter included — must carry the text.
    local analyses textless
    analyses="$(grep -c '"op":"analysis"' "$WORK/app.log")"
    textless="$(grep '"op":"analysis"' "$WORK/app.log" | grep -c '"hasText":false')"
    if [ "${analyses:-0}" -ge 2 ] && [ "${textless:-1}" = "0" ]; then
        ok "LT both analyses read text (no empty answer kept)"
    else
        bad "LT ${textless:-?} of ${analyses:-?} analysis result(s) came back with no text"
    fi

    # Out of the mode the same press works again (the script's last Back runs
    # after the second phase's idle).
    wait_until 15 [ "$(grep -c '"op":"nav"' "$WORK/app.log")" -ge 2 ] \
        && ok "LT after the exit the Back press ran" \
        || bad "LT the second Back press did not run"
    wait_until 15 [ "$(nav_count)" -ge 1 ] \
        && ok "LT after the exit Back sends nav again ($(nav_count) nav)" \
        || bad "LT Back still sent nothing after the exit ($(nav_count) nav)"
    stop_app
    stop_fakephone
}
