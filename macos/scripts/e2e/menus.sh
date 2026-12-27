# shellcheck shell=bash
# e2e/menus.sh — the whole menu bar after every rebuild (menus).
# Sourced by check-e2e.sh after e2e/lib.sh; it only defines functions and
# constants, so sourcing it starts nothing. Helpers several modules use
# live in lib.sh.

# --- MENUS: the whole menu bar after every rebuild (menu-ux) ----------------

# The items the app draws itself, and who may own them. Every one is a SwiftUI
# command's item, so SwiftUI owns it: "MenuItemCallback" for a Button or a
# Toggle, "SwiftUIMenu" for a submenu's parent. An item owned by one of the
# app's own types is one the app built with AppKit and put in the menu itself —
# the pattern that loses items on a rebuild. The owners are the system's; a new
# SwiftUI owner would have to be added, and the app's own types never are.
#
# menu_dump_ok PATH — one dump is the design and structurally sound, and no item
# in it is an AppKit item the app installed: no leading or doubled separator
# anywhere (File/Window/Help still carry the system's own trailing separator
# until the File/Window/Help cleanup), no trailing separator in the app's own
# menus, the View menu is exactly the design's items in order, exactly one of
# Framed/Compact is checked, and every item the app draws belongs to SwiftUI.
# Every dump below is taken after a step that makes SwiftUI re-evaluate the
# commands, which is where the old injected items vanished and their separators
# closed the gap.
menu_dump_ok() {
    python3 - "$1" <<'PY'
import json, re, sys
APP_ITEMS = ["Add Phone…", "Find Apps", "Phone Mirror", "Open Current App on Mac", "Continue on Phone", "Open Page on Mac", "Recent Pages", "Paste from Phone", "Show Touches",
             "Live Text", "Framed", "Compact", "Immersive", "Hide Controls", "Density",
             "Turn Off Phone Screen", "Do Not Disturb", "Ring Phone", "Install APK…",
             "Back", "Home", "Recents", "Keep on Top", "Export Diagnostics…"]
# SwiftUI items often have no target at all (nil action target); an item the
# app installed with AppKit carries one of the app's own classes.
SYSTEM_OWNERS = {"MenuItemCallback", "SwiftUIMenu", "NSMenu", "NSWindow", "NSApplication",
                 "AppKitApplication", "NSMenuItem", None}
def walk(items):
    for item in items:
        yield item
        if item.get("submenu"):
            yield from walk(item["submenu"])
root = json.load(open(sys.argv[1]))
problems = []
for line in root.get("problems") or []:
    problems.append("shape " + line)
titles = [i["title"] for i in root["items"]]
if titles != ["Contigua", "File", "Edit", "View", "Phone", "Navigate", "Window", "Help"]:
    problems.append("menus: %r" % (titles,))
WANT = {
    "View": ["Find Apps", "—", "Framed", "Compact", "Immersive", "—", "Hide Controls", "—",
             "Show Touches", "Live Text", "—", "Icon Size", "—", "Density"],
    "Phone": ["Phone Mirror", "Open … on Mac", "Continue on Phone", "Open Page on Mac", "Recent Pages", "Paste from Phone", "—", "Turn Off Phone Screen",
              "Do Not Disturb", "Ring Phone", "—", "Install APK…"],
    "Navigate": ["Back", "Home", "Recents"],
    # File's New item names the key window's app ("New Chrome Window") and
    # reads "New Window" with no app window key (MENU-2), so it is checked by
    # its shape here and by name in the multiwin check.
    "File": ["Add Phone…", "—", "New … Window", "—", "Close", "Close All"],
    # Help's one item is the diagnostics export (MENU-1, SET-WIN-11).
    "Help": ["Export Diagnostics…"],
}
for title, want in WANT.items():
    menu = next((i for i in root["items"] if i["title"] == title), None)
    if menu is None:
        problems.append("no %s menu" % title)
        continue
    seq = ["—" if item["isSeparator"] else item["title"] for item in menu["submenu"]
           if not item.get("hidden")]
    if title == "File":
        seq = ["—" if row == "—" else ("New … Window" if row.startswith("New ") and row.endswith(" Window") else row)
               for row in seq]
    if title == "Phone":
        # The handoff item names the app a fresh foreground reply reports; the
        # dump may carry any "Open <app> on Mac" (PANEL-28). Open Page on Mac
        # keeps its own name (MENU-21).
        seq = ["Open … on Mac" if row.startswith("Open ") and row.endswith(" on Mac")
               and row != "Open Page on Mac" else row
               for row in seq]
    if title == "View" and seq and seq[-1] in ("Enter Full Screen", "Exit Full Screen"):
        # AppKit appends its own item (fn-F) to the app's View NSMenu; the
        # design's list is the app's items, and the system item is checked
        # separately as last in View (MENU-4). The separator before it shows
        # in the open menu (the prototype's sheet) but not in this dump.
        visible = [i for i in menu["submenu"] if not i.get("hidden")]
        last = visible[-1]
        if "function" in last["modifiers"] and "control" not in last["modifiers"]:
            seq = seq[:-2] if len(seq) >= 2 and seq[-2] == "—" else seq[:-1]
    if seq != want:
        problems.append("%s: %r wanted %r" % (title, seq, want))
view = next((i for i in root["items"] if i["title"] == "View"), None)
if view is not None:
    by_title = {item["title"]: item for item in view["submenu"]}
    states = {name: by_title.get(name, {}).get("state") for name in ("Framed", "Compact", "Immersive")}
    if sorted(states.values()) != ["off", "off", "on"]:
        problems.append("style radios: %r" % (states,))
installed = [(i["title"], i.get("targetClass")) for i in walk(root["items"])
             if (i["title"] in APP_ITEMS or re.fullmatch(r"Open .+ on Mac", i["title"]))
             and i.get("targetClass") not in SYSTEM_OWNERS]
if installed:
    problems.append("items the app installed with AppKit: %r" % (installed,))
# Full screen is AppKit's own, last in View: the app shows no item for it
# (MENU-4, MENU-7). Its one ⌃⌘F item is hidden and allowed to keep the key
# (MENU-8); AppKit appends its own fn-F item to the same NSMenu.
mine = [i for i in walk(root["items"])
        if re.fullmatch(r"(Enter|Exit) Full Screen", i["title"])
        and "control" in i["modifiers"]]
shown = [i["title"] for i in mine
         if not (i.get("hidden") and i.get("allowsKeyWhenHidden"))]
if shown:
    problems.append("the app shows a full-screen item with ⌃⌘F: %r" % (shown,))
if len([i for i in mine if i.get("hidden")]) > 1:
    problems.append("more than one hidden full-screen alternate")
if problems:
    print("; ".join(problems)); sys.exit(1)
PY
}

# full_screen_bar_ok PATH LABEL [REQUIRED] — the bar's full-screen structure
# (MENU-4, MENU-7): the app draws no full-screen item of its own, AppKit's own
# is last in View after a separator with fn-F, and Window keeps the system's
# tiling group (Full Screen Tile, or its "Enter Full Screen" parent on some
# builds). REQUIRED=1 fails when the system item is absent; a quiet tier may
# not show it, and then the line says so instead of pretending.
full_screen_bar_ok() {
    python3 - "$1" "$2" "${3:-0}" <<'PY'
import json, re, sys
path, label, required = sys.argv[1], sys.argv[2], sys.argv[3] == "1"
root = json.load(open(path))
def walk(items):
    for item in items:
        yield item
        if item.get("submenu"):
            yield from walk(item["submenu"])
app_items = list(walk(root.get("items") or []))
# AppKit appends its own item to the app's NSMenu too. The app's only own item
# carries ⌃⌘F and is hidden with its key allowed (MENU-8); anything visible is
# a leftover (MENU-4, MENU-7).
mine = [i for i in app_items
        if re.fullmatch(r"(Enter|Exit) Full Screen", i["title"]) and "control" in i["modifiers"]]
shown = [i["title"] for i in mine
         if not (i.get("hidden") and i.get("allowsKeyWhenHidden"))]
if shown:
    print("%s: the app shows its own full-screen item %r" % (label, shown)); sys.exit(1)
if len([i for i in mine if i.get("hidden")]) > 1:
    print("%s: more than one hidden full-screen alternate" % label); sys.exit(1)
bar = root.get("displayed")
if not bar:
    print("%s: no displayed menu bar" % label); sys.exit(1)
def tiling_heading(menu, item):
    # Window's tiling group can be a disabled childless heading (its submenu
    # appears only when tiling is available); it is not a second command.
    return (menu == "Window" and not item.get("submenu")
            and item["title"] in ("Full Screen Tile", "Enter Full Screen", "Exit Full Screen")
            and not item["enabled"])

hits = [(m["title"], i) for m in bar for i in walk(m.get("submenu") or [])
        if re.fullmatch(r"(Enter|Exit) Full Screen", i["title"]) and not i.get("submenu")
        and not tiling_heading(m["title"], i)]
if len(hits) > 1:
    print("%s: %d full-screen items on the bar: %r"
          % (label, len(hits), [(m, i["title"]) for m, i in hits]))
    sys.exit(1)
view = next((m for m in bar if m["title"] == "View"), None)
window = next((m for m in bar if m["title"] == "Window"), None)
# The system's tiling group: "Move & Resize ›" always, and "Full Screen Tile"
# (a submenu when tiling is available, a disabled heading otherwise). Some
# macOS 26 builds titled the parent "Enter Full Screen ›".
tiling = [(i["title"], len(i.get("submenu") or [])) for i in (window or {}).get("submenu") or []
          if i["title"] in ("Full Screen Tile", "Enter Full Screen", "Exit Full Screen", "Move & Resize")]
if not any(title == "Move & Resize" for title, _ in tiling) or len(tiling) < 2:
    print("%s: Window lost the system's window group: %r" % (label, tiling)); sys.exit(1)
groups = [t for t in tiling if t[0] != "Move & Resize"]
if not hits:
    if required:
        print("%s: AppKit's View full-screen item is not on the displayed bar" % label); sys.exit(1)
    print("%s: AppKit has not placed its View item in this tier; Window keeps %s"
          % (label, ", ".join(t for t, _ in groups)))
    sys.exit(0)
menu, item = hits[0]
if menu != "View":
    print("%s: the full-screen item is in %s, not View" % (label, menu)); sys.exit(1)
items = (view or {}).get("submenu") or []
visible = [i for i in items if not i["isSeparator"]]
if not visible or visible[-1] is not item:
    print("%s: the full-screen item is not last in View: %r" % (label, [i["title"] for i in items]))
    sys.exit(1)
if item["keyEquivalent"] != "f" or "function" not in item["modifiers"]:
    print("%s: the system item's shortcut is %r %r, wanted fn-F"
          % (label, item["keyEquivalent"], item["modifiers"]))
    sys.exit(1)
print("%s: no app full-screen item; View ends with %s (fn-F, enabled=%s); Window keeps %s"
      % (label, item["title"], item["enabled"], ", ".join(t for t, _ in groups)))
PY
}

# full_screen_item_enabled_ok PATH enabled|disabled LABEL — AppKit reads the key
# window: the Deck and app windows may go full screen, the Phone Mirror opts
# out. An item AppKit has not placed yet is not a failure here (the structural
# check above says whether it must be there).
full_screen_item_enabled_ok() {
    python3 - "$1" "$2" "$3" "${4:-1}" <<'PY'
import json, re, sys
path, want, label, strict = sys.argv[1], sys.argv[2] == "enabled", sys.argv[3], sys.argv[4] != "0"
root = json.load(open(path))
def walk(items):
    for item in items:
        yield item
        if item.get("submenu"):
            yield from walk(item["submenu"])
item = next((i for m in root.get("displayed") or [] for i in walk(m.get("submenu") or [])
             if re.fullmatch(r"(Enter|Exit) Full Screen", i["title"]) and not i.get("submenu")), None)
if item is None:
    print("%s: the system item is not in this tier" % label); sys.exit(0)
if item["enabled"] != want:
    message = ("%s: %s is enabled=%s, wanted %s"
               % (label, item["title"], item["enabled"], "enabled" if want else "disabled"))
    if strict:
        print(message); sys.exit(1)
    print(message + " (quiet tier: the app is not frontmost; not asserted)")
    sys.exit(0)
print("%s: %s enabled=%s" % (label, item["title"], item["enabled"]))
PY
}

# menu_window_rect — the open menu's window bounds as "x,y,w,h" for
# `screencapture -R` (a menu is its own layer-101 window).
menu_window_rect() {
    "$CGBIN" all 2>/dev/null | python3 - <<'PY'
import re, sys
for line in sys.stdin:
    # The open menu is a layer-101 window. Its owner is the app on most
    # builds; a menu drawn in another process still has the same layer.
    if "layer=101" not in line or "owner=Window Server" in line:
        continue
    m = re.search(r"bounds=\{\{(-?[\d.]+), (-?[\d.]+)\}, \{(-?[\d.]+), (-?[\d.]+)\}\}", line)
    if m:
        print(",".join(str(int(float(v))) for v in m.groups()))
        sys.exit(0)
PY
}

# app_menu_rect — this run's open menu window, "x,y,w,h" in Quartz points.
# Filtered to the app's own windows: another app's menu is never ours to read.
app_menu_rect() {
    "$MENUBARBIN" layers "$APP_PID" 2>/dev/null | awk '
        $2 >= 100 && $2 < 1000 && $5 >= 100 && $6 >= 60 { print $3","$4","$5","$6; exit }'
}

# window_rect_at X Y — the app window below a menu that contains that Quartz
# point, "x,y,w,h". The hosted card is the window under its own gear.
window_rect_at() {
    "$MENUBARBIN" layers "$APP_PID" 2>/dev/null | awk -v px="$1" -v py="$2" '
        $2 < 100 && px >= $3 && px <= $3 + $5 && py >= $4 && py <= $4 + $6 {
            print $3","$4","$5","$6; exit
        }'
}

# union_rect A B — the two "x,y,w,h" rects' union, with a 10 pt margin, for a
# screenshot that shows a control and its menu together.
union_rect() {
    python3 - "$1" "$2" <<'PY'
import sys
a = [int(v) for v in sys.argv[1].split(",")]
b = [int(v) for v in sys.argv[2].split(",")]
x = min(a[0], b[0]) - 10
y = min(a[1], b[1]) - 10
right = max(a[0] + a[2], b[0] + b[2]) + 10
bottom = max(a[1] + a[3], b[1] + b[3]) + 10
print(f"{x},{y},{right - x},{bottom - y}")
PY
}

# e2e_menu_shot FILE MENU — hold one of the app's menus open through its
# tracking loop and capture the screen cropped to that menu, then wait for it to
# close. A menu that is gone at the shutter is retried once (round 5's empty
# shots).
e2e_menu_shot() {
    local file="$1" menu="$2" report="$1.json" attempt rect
    for attempt in 1 2; do
        control menutrack "$report" "$menu" 4 >/dev/null \
            || { bad "$menu menutrack: $CONTROL_REPLY"; return 1; }
        sleep 1.6
        rect="$(menu_window_rect)"
        if [ -n "$rect" ]; then
            screencapture -x -R "$rect" "$file" \
                && say "shot: $file (the open $menu menu, $rect)" \
                || bad "no screenshot of the $menu menu"
            wait_until 15 [ -s "$report" ] \
                || { bad "$menu menutrack never reported and closed"; return 1; }
            return 0
        fi
        wait_until 15 [ -s "$report" ] \
            || { bad "$menu menutrack never reported and closed"; return 1; }
        wait_until 10 eval '[ "$(popup_windows)" -eq 0 ]' \
            || { bad "$menu menu was still open before the retry"; return 1; }
        [ "$attempt" = 1 ] && skip "$menu menu shot" "no menu on screen at the shutter; retrying"
    done
    bad "$menu menu shot: no open menu window in two attempts"
    return 1
}

# check_menus — the View menu has no section titles; the app draws no
# full-screen item, and AppKit's own is last in View (fn-F) with the Window
# tiling group left alone; Framed/Compact are plain radio items; every item
# the app draws itself has an SF Symbol. The whole bar is dumped after each kind
# of rebuild the menu is known to lose items on, the last one with no stream
# window open (where the person's installed app lost them). The window's
# Enter/Exit title needs native full screen (a real Space), so that step is
# visible-only.
check_menus() {
    begin_shared || return 1
    rm -f "$WORK"/menus-*.json "$WORK"/menus-step-* "$WORK/menus.txt" "$WORK/menus-touch.png" "$WORK/chrome.txt"
    # A visible run can require AppKit's View item; a quiet tier may not show
    # it at all, and the structural check says so instead of pretending.
    local fs_required=0
    [ "$VISIBLE" = 1 ] && fs_required=1
    # The review shots (visible VM only; one appearance per boot): the View and
    # Window menus under each kind of key window.
    local appearance="${PD_E2E_SHOT_APPEARANCE:-dark}"
    mkdir -p "$WORK/shots"

    # dump_and_assert N — the dump the control route wrote, checked.
    dump_and_assert() {
        local reason
        wait_until 20 [ -s "$WORK/menus-$1.json" ] || {
            bad "MENUS no dump $1 in 20 s ($WORK/menus-$1.json)"
            say "app log: $(tail -3 "$WORK/app.log")"
            return 1
        }
        if reason="$(menu_dump_ok "$WORK/menus-$1.json")"; then
            ok "[MENU-10] dump $1: the whole bar is the design after the rebuild"
        else
            bad "[MENU-10] dump $1 is not the design: $reason"
        fi
        assert_bar "$WORK/menus-$1.json" "dump $1"
    }

    # assert_bar PATH LABEL — the rules that hold across every menu in the bar
    # as a person reads it (the dump's `displayed` tree, AppKit's own additions
    # included): no title twice, no stray separator, no Apple feedback item.
    # AppKit's window-tiling group headings repeat the name of the item below
    # them (a disabled heading with no action, then the item), so a heading is
    # not a second item.
    assert_bar() {
        local path="$1" label="$2" rule verdict detail
        while IFS='|' read -r rule verdict detail; do
            [ -n "$rule" ] || continue
            case "$verdict" in
                ok) ok "[MENU-11] $label: $rule" ;;
                *) bad "[MENU-11] $label: $rule ($detail)" ;;
            esac
        done < <(python3 - "$path" <<'PY'
import json, re, sys

root = json.load(open(sys.argv[1]))
bar = root.get("displayed")
rules = ["no title appears twice across the bar",
         "no adjacent, leading or trailing separator",
         "no Send … Feedback item in Help"]
if not bar:
    for rule in rules:
        print("|".join([rule, "fail", "the dump has no displayed menu bar"]))
    raise SystemExit

occurrences = []
def walk(menu, items):
    for item in items:
        occurrences.append((menu, items, item))
        if item.get("submenu"):
            walk(menu + "/" + item["title"], item["submenu"])
for menu in bar:
    walk(menu["title"], menu.get("submenu") or [])

def heading(menu, siblings, item):
    return (not item["enabled"] and not item.get("submenu") and not item["keyEquivalent"]
            and any(other is not item and other["title"] == item["title"] for other in siblings))

# AppKit's window-tiling group parent repeats no app item: it is the system's,
# and MENU-11 excepts the group headings. On some macOS 26 builds the group
# is "Full Screen Tile ›"; on others it read "Enter Full Screen ›".
def tiling_group(menu, item):
    return (menu == "Window" and item.get("submenu")
            and item["title"] in ("Full Screen Tile", "Enter Full Screen", "Exit Full Screen"))

# AppKit's window list (Window ▸ after "Bring All to Front") is not the app's
# items: two windows may carry the same title (the Deck names the phone, and so
# does its mirror), and the window server, not this app, decides what to show.
def in_window_list(menu, siblings, item):
    if menu != "Window":
        return False
    titles = [other["title"] for other in siblings]
    if "Bring All to Front" not in titles:
        return False
    index = titles.index("Bring All to Front")
    return siblings.index(item) > index

counts = {}
for menu, siblings, item in occurrences:
    if (item["isSeparator"] or heading(menu, siblings, item) or tiling_group(menu, item)
            or in_window_list(menu, siblings, item)):
        continue
    counts[item["title"]] = counts.get(item["title"], 0) + 1
dups = sorted("%s (%d)" % (title, n) for title, n in counts.items() if n > 1)
print("|".join([rules[0], "fail" if dups else "ok", ", ".join(dups)]))

shape = []
for menu in bar:
    stack = [(menu["title"], menu.get("submenu") or [])]
    while stack:
        name, items = stack.pop()
        seq = ["—" if item["isSeparator"] else item["title"] for item in items]
        if seq and seq[0] == "—":
            shape.append(name + ": leading separator")
        if seq and seq[-1] == "—":
            shape.append(name + ": trailing separator")
        for index in range(1, len(seq)):
            if seq[index] == "—" and seq[index - 1] == "—":
                shape.append("%s: separator %d follows another" % (name, index + 1))
        for item in items:
            if item.get("submenu"):
                stack.append((name + "/" + item["title"], item["submenu"]))
print("|".join([rules[1], "fail" if shape else "ok", "; ".join(shape)]))

feedback = [menu + "/" + item["title"] for menu, _, item in occurrences
            if not item["isSeparator"]
            and (re.match(r"^Send .*Feedback", item["title"]) or "Feedback to Apple" in item["title"])]
print("|".join([rules[2], "fail" if feedback else "ok", ", ".join(feedback)]))
PY
)
    }

    # dump_stable N — the bar as it is now, after AppKit has added its own
    # items: re-dump until two dumps a second apart agree (max 10 s). AppKit
    # adds the View menu's full-screen item and Help's feedback item the first
    # time the bar is read, which is why one dump can catch it mid-build.
    dump_stable() {
        local n="$1" attempt cur prev=""
        for attempt in $(seq 1 10); do
            rm -f "$WORK/menus-$n.json"
            control menudump "$WORK/menus-$n.json" || {
                bad "MENUS menudump $n: $CONTROL_REPLY"
                return 1
            }
            cur="$(python3 - "$WORK/menus-$n.json" <<'PY'
import json, sys
print(json.dumps(json.load(open(sys.argv[1])).get("displayed"), sort_keys=True))
PY
)"
            [ -n "$prev" ] && [ "$cur" = "$prev" ] && return 0
            prev="$cur"
            sleep 1
        done
        bad "MENUS dump $n: the menu bar did not settle in 10 s"
        return 1
    }

    # dump_now N — the bar as it is now: the dump comes from the control route
    # (the app's own menudump), so it is possible at a moment no debug-input
    # script is running, e.g. after the last stream window closed.
    dump_now() {
        dump_stable "$1" && dump_and_assert "$1"
    }

    # One script for the whole check: the picks are the real items (menupick:
    # the item's own target and action), and the markers pace them so the shell
    # can read the bar between them.
    cat > "$WORK/menus.txt" <<EOF
wait 1.5
waitfile $WORK/menus-step-2 60
menupick View/Show Touches
wait 1.2
waitfile $WORK/menus-step-3 60
menupick View/Immersive
wait 1.5
waitfile $WORK/menus-step-4 60
menupick View/Compact
wait 1.5
waitfile $WORK/menus-step-7 60
menupick View/Density/125%
wait 1.2
waitfile $WORK/menus-step-touch 60
showtouches on
wait 1
hover 0.5 0.5
wait 0.3
fingerpinch 0.5 0.01 1.25 4
wait 1
waitfile $WORK/menus-step-framed 60
menupick View/Framed
stamp $WORK/menus-step-framed-picked
wait 1.5
waitfile $WORK/menus-step-full 60
fullscreen
wait 6
waitfile $WORK/menus-step-exit 60
fullscreen
wait 6
EOF
    # 0: no stream window is open — only the Deck is there, and it is key.
    # The View menu's three styles act on the key stream window, so none may be
    # checked or enabled; the Window menu lists the open window the standard
    # way, with no empty row under "Bring All to Front".
    dump_stable 0 || { stop_app; stop_fakephone; return 1; }
    assert_bar "$WORK/menus-0.json" "dump 0"
    if reason="$(full_screen_bar_ok "$WORK/menus-0.json" "dump 0" "$fs_required")"; then
        ok "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 0: $reason"
    fi
    if reason="$(full_screen_item_enabled_ok "$WORK/menus-0.json" enabled "dump 0 (the Deck can go full screen)" "$fs_required")"; then
        say "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 0: $reason"
    fi
    python3 - "$WORK/menus-0.json" <<'PY' && ok "[MENU-9] with no stream window: Framed/Compact/Immersive are disabled and none is checked" \
        || bad "[MENU-9] the styles still act with no stream window"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
styles = [by_title.get("Framed"), by_title.get("Compact"), by_title.get("Immersive")]
if None in styles:
    print("a style is missing"); sys.exit(1)
if [item["state"] for item in styles] != ["off", "off", "off"]:
    print("states:", [item["state"] for item in styles]); sys.exit(1)
if [item["enabled"] for item in styles] != [False, False, False]:
    print("enabled:", [item["enabled"] for item in styles]); sys.exit(1)
PY
    local ax_titles
    ax_titles="$(window_titles "$APP_PID")"
    python3 - "$WORK/menus-0.json" "$ax_titles" <<'PY' && ok "[MENU-7] the Window menu lists the open windows and has no empty or hidden item" \
        || bad "[MENU-7] the Window menu has an empty row or no window list"
import json, sys
root = json.load(open(sys.argv[1]))
def window_menu(items):
    return next((i for i in items if i["title"] == "Window"), None)
def problems(items, path):
    out = []
    for item in items:
        if item["hidden"]:
            out.append("%s: hidden %r" % (path, item["title"]))
        if not item["isSeparator"] and not item["title"].strip():
            out.append("%s: empty item" % path)
    return out
found = []
for tree in ("items", "displayed"):
    menu = window_menu(root.get(tree) or [])
    if menu is None:
        found.append("%s: no Window menu" % tree)
        continue
    found += problems(menu.get("submenu") or [], tree + "/Window")
window = window_menu(root["items"])
items = (window.get("submenu") if window else []) or []
titles = [i["title"] for i in items]
if "Bring All to Front" not in titles:
    found.append("no Bring All to Front")
else:
    # AppKit's own list: the items after "Bring All to Front" that open a
    # window (the window list's entries target their NSWindow).
    listed = sorted(i["title"] for i in items[titles.index("Bring All to Front") + 1:]
                    if not i["isSeparator"] and (i.get("targetClass") or "").endswith("Window"))
    # An untitled window (the status item's) is not a window a person reaches
    # from the menu, and AppKit does not list it.
    open_titles = sorted(t for t in sys.argv[2].splitlines() if t.strip() and t.strip() != "-")
    if listed != open_titles:
        found.append("window list %r, open windows %r" % (listed, open_titles))
if found:
    print("; ".join(found)); sys.exit(1)
PY

    open_shared --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
        --debug-input-script "$WORK/menus.txt" || return 1
    # The Deck's icon size is a stored choice: start from 100 %, so the View
    # menu's checkmark is the known one (DECK-6, MENU-9).
    control deckzoom 1 >/dev/null || bad "MENUS deckzoom 1: $CONTROL_REPLY"
    sleep 0.5

    # 1: a fresh launch with one stream window open.
    dump_now 1 || { stop_app; stop_fakephone; return 1; }
    if reason="$(full_screen_item_enabled_ok "$WORK/menus-1.json" enabled "dump 1 (an app window can go full screen)" "$fs_required")"; then
        say "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 1: $reason"
    fi
    if [ "$VISIBLE" = 1 ]; then
        control activate || bad "MENUS activate for the stream shots: $CONTROL_REPLY"
        sleep 1
        e2e_menu_shot "$WORK/shots/$appearance-view-stream.png" View
        e2e_menu_shot "$WORK/shots/$appearance-window-stream.png" Window
    else
        skip "MENUS the View and Window shots with an app window key" "visible VM run only"
    fi

    # The status item's own menu (CONV-MAC-10): the three app commands the
    # panel's footer used to carry. The dump is the builder's own item list, so
    # a quiet run reads the menu a person gets without popping it on screen.
    rm -f "$WORK/menus-icon.json"
    control iconmenu "$WORK/menus-icon.json" \
        || bad "MENUS iconmenu: $CONTROL_REPLY"
    python3 - "$WORK/menus-icon.json" <<'PY' && ok "[CONV-MAC-10] [PANEL-3] the icon's menu is Settings… ⌘, · About Contigua · rule · Quit Contigua ⌘Q" \
        || bad "[PANEL-3] the icon's menu is not Settings…/About/Quit"
import json, sys
rows = json.load(open(sys.argv[1]))
titles = [row["title"] for row in rows]
if titles != ["Settings…", "About Contigua", "-", "Quit Contigua"]:
    print("titles:", titles); sys.exit(1)
keys = [row["key"] for row in rows]
if keys != [",", "", "", "q"]:
    print("keys:", keys); sys.exit(1)
if [row["separator"] for row in rows] != [False, False, True, False]:
    print("separators:", rows); sys.exit(1)
if not all(row["command"] for row in rows if not row["separator"] and row["key"]):
    print("keys are not ⌘ shortcuts:", rows); sys.exit(1)
PY
    # 2: after View ▸ Show Touches was toggled (the commands read its state).
    touch "$WORK/menus-step-2"; sleep 1.5; dump_now 2
    # 3 and 4: after switching the style to Immersive and then Compact. The
    # window opens Framed, so every pick here is a real change.
    touch "$WORK/menus-step-3"; sleep 1.5
    wait_until 5 grep -q "style=immersive" "$WORK/chrome.txt" \
        && ok "[MENU-4] choosing Immersive took the window to the immersive style" \
        || bad "[MENU-4] choosing Immersive left $(grep -o 'style=[a-z]*' "$WORK/chrome.txt" | tail -1)"
    dump_now 3
    # The styles' marks and Hide Controls' enablement follow the key window:
    # the items are SwiftUI's (a rebuild cannot drop them), and MenuMarks writes
    # their values when the menu opens. Hide Controls is the Immersive pill's
    # choice, so it and its items are enabled only under Immersive.
    python3 - "$WORK/menus-3.json" <<'PY' && ok "[MENU-9] after choosing Immersive: it is checked and Hide Controls and its items are enabled" \
        || bad "[MENU-9] the View menu did not follow the style change"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
if (by_title["Framed"]["state"], by_title["Compact"]["state"],
        by_title["Immersive"]["state"]) != ("off", "off", "on"):
    print("states:", {t: by_title[t]["state"] for t in ("Framed", "Compact", "Immersive")}); sys.exit(1)
hide = by_title.get("Hide Controls")
if hide is None or not hide.get("enabled"):
    print("Hide Controls:", hide); sys.exit(1)
kids = [i for i in hide.get("submenu") or [] if not i["isSeparator"]]
if not kids or not all(i["enabled"] for i in kids):
    print("Hide Controls items:", [(i["title"], i["enabled"]) for i in kids]); sys.exit(1)
PY
    touch "$WORK/menus-step-4"; sleep 1.5
    wait_until 5 grep -q "style=compact" "$WORK/chrome.txt" \
        && ok "[MENU-4] choosing Compact took the window back to the compact style" \
        || bad "[MENU-4] choosing Compact left $(grep -o 'style=[a-z]*' "$WORK/chrome.txt" | tail -1)"
    dump_now 4
    python3 - "$WORK/menus-4.json" <<'PY' && ok "[MENU-9] back on Compact: it is checked and Hide Controls and its items are disabled" \
        || bad "[MENU-9] the View menu did not follow the style back"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
if (by_title["Framed"]["state"], by_title["Compact"]["state"],
        by_title["Immersive"]["state"]) != ("off", "on", "off"):
    print("states:", {t: by_title[t]["state"] for t in ("Framed", "Compact", "Immersive")}); sys.exit(1)
hide = by_title.get("Hide Controls")
if hide is None or hide.get("enabled"):
    print("Hide Controls:", hide); sys.exit(1)
kids = [i for i in hide.get("submenu") or [] if not i["isSeparator"]]
if kids and any(i["enabled"] for i in kids):
    print("Hide Controls items:", [(i["title"], i["enabled"]) for i in kids]); sys.exit(1)
PY
    # The Deck's icon size is a stored choice: its checkmark follows ⌘+ / ⌘−
    # while the Deck is key (DECK-6, MENU-9). This is the store the keys write;
    # the menu reads it when it opens.
    control deckzoom 1.25 >/dev/null || bad "MENUS deckzoom 1.25: $CONTROL_REPLY"
    sleep 0.5; dump_now 16
    python3 - "$WORK/menus-16.json" <<'PY' && ok "[MENU-9] after the icon size became 125 %: 125 % is checked and 100 % is not" \
        || bad "[MENU-9] the View menu did not follow the icon size"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
icon = next(i for i in view["submenu"] if i["title"] == "Icon Size")
by_title = {i["title"]: i for i in icon["submenu"] if not i["isSeparator"]}
if by_title["125 %"]["state"] != "on" or by_title["100 %"]["state"] != "off":
    print("states:", {k: v["state"] for k, v in by_title.items()}); sys.exit(1)
PY
    control deckzoom 1 >/dev/null || bad "MENUS deckzoom 1 (restore): $CONTROL_REPLY"
    sleep 0.5

    # 5: after a second stream window opened (a different key window).
    control open --open com.whatsapp --debug-chrome-state "$WORK/chrome.txt" \
        || bad "MENUS shared app: opening a second window answered '$CONTROL_REPLY'"
    sleep 1.5; dump_now 5
    # 6: after it closed and the first window is key again.
    control open --close-stream 2:0 --debug-chrome-state "$WORK/chrome.txt" \
        || bad "MENUS shared app: closing the second window answered '$CONTROL_REPLY'"
    sleep 1.5; dump_now 6
    # 7: after a Density pick rebuilt the submenu.
    touch "$WORK/menus-step-7"; sleep 1.5; dump_now 7
    # 8 and 9: after the key window changed to the phone window and back.
    control open --open-phone --debug-chrome-state "$WORK/chrome.txt" \
        || bad "MENUS shared app: opening the phone window answered '$CONTROL_REPLY'"
    sleep 1.5; dump_now 8
    if reason="$(full_screen_item_enabled_ok "$WORK/menus-8.json" disabled "dump 8 (the Phone Mirror opts out)" "$fs_required")"; then
        ok "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 8: $reason"
    fi
    if [ "$VISIBLE" = 1 ]; then
        control activate || bad "MENUS activate for the phone shots: $CONTROL_REPLY"
        sleep 1
        e2e_menu_shot "$WORK/shots/$appearance-view-phone.png" View
        e2e_menu_shot "$WORK/shots/$appearance-window-phone.png" Window
    else
        skip "MENUS the View and Window shots with the Phone Mirror key" "visible VM run only"
    fi
    control open --close-stream 3:0 --debug-chrome-state "$WORK/chrome.txt" \
        || bad "MENUS shared app: closing the phone window answered '$CONTROL_REPLY'"
    sleep 1.5; dump_now 9
    if reason="$(full_screen_item_enabled_ok "$WORK/menus-9.json" enabled "dump 9 (an app window is key again)" "$fs_required")"; then
        ok "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 9: $reason"
    fi

    # 14 and 15: the menu-bar extra scene goes away and comes back. The app's
    # body reads that setting, so SwiftUI re-evaluates the whole scene graph —
    # commands included — and rebuilds the main menu. That is the real rebuild a
    # quiet run can force (it cannot activate the app, the other way in), and it
    # is where the person's installed app lost the items while the two dividers
    # around them met.
    defaults write "$DEFAULTS_SUITE" showMenuBar -bool false
    sleep 2; dump_now 14
    defaults write "$DEFAULTS_SUITE" showMenuBar -bool true
    sleep 2; dump_now 15

    # The View menu, top to bottom: the design's items, nothing else — no
    # section title (the old Picker's "Window Style" header) and no full-screen
    # item. Separators are shown as —.
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] View menu is exactly the design's items, no section titles" \
        || bad "[MENU-4] View menu is not the design"
import json, sys
root = json.load(open(sys.argv[1]))
view = next((i for i in root["items"] if i["title"] == "View"), None)
if view is None:
    print("no View menu"); sys.exit(1)
titles = [item["title"] for item in view["submenu"]]
if "Window Style" in titles:
    print("the Window Style section title is still there"); sys.exit(1)
# AppKit's own Enter Full Screen (fn-F) is the one full-screen item allowed in
# View; an app item would carry ⌃⌘F (MENU-4, MENU-7).
mine = [i["title"] for i in view["submenu"]
        if "Full Screen" in i["title"] and "control" in i["modifiers"]
        and not (i.get("hidden") and i.get("allowsKeyWhenHidden"))]
if mine:
    print("an app full-screen item is shown in View:", mine); sys.exit(1)
PY

    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] Framed/Compact/Immersive are radio items with exactly one checked, and ⌥⌘F is on the group" \
        || bad "[MENU-4] the style radios are wrong"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
styles = [by_title.get(name) for name in ("Framed", "Compact", "Immersive")]
if any(item is None for item in styles):
    print("a style is missing"); sys.exit(1)
if sorted(item["state"] for item in styles) != ["off", "off", "on"]:
    print("states:", [item["state"] for item in styles]); sys.exit(1)
if not all(item["enabled"] for item in styles):
    print("a style is disabled with a stream window key"); sys.exit(1)
if any(item["hasImage"] for item in styles):
    print("a radio item carries an icon"); sys.exit(1)
# A choice cannot also be a submenu's parent: all three are plain items.
if any(item.get("submenu") for item in styles):
    print("a style has a submenu"); sys.exit(1)
# ⌥⌘F belongs to the group, shown on the checked style, and the old separate
# toggle is gone.
checked = next((item for item in styles if item["state"] == "on"), None)
if checked is None:
    print("no checked style"); sys.exit(1)
shortcuts = [(item["title"], item["keyEquivalent"], item["modifiers"]) for item in styles
             if item["keyEquivalent"] == "f"]
if shortcuts != [(checked["title"], "f", ["command", "option"])]:
    print("⌥⌘F on the group:", shortcuts, "checked:", checked["title"]); sys.exit(1)
if "Toggle Window Style" in by_title:
    print("the separate Toggle Window Style item is still there"); sys.exit(1)
PY

    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] Icon Size is the four percentages, the stored one checked" \
        || bad "[MENU-4] the Icon Size submenu is wrong"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
icon = next(i for i in view["submenu"] if i["title"] == "Icon Size")
sub = icon.get("submenu") or []
seq = ["—" if i["isSeparator"] else i["title"] for i in sub]
want = ["75 %", "100 %", "125 %", "150 %"]
if seq != want:
    print("Icon Size:", seq, "wanted:", want); sys.exit(1)
checked = [i["title"] for i in sub if not i["isSeparator"] and i["state"] == "on"]
if checked != ["100 %"]:
    print("checked:", checked); sys.exit(1)
if any(i["keyEquivalent"] for i in sub if not i["isSeparator"]):
    print("an Icon Size item carries a key: the keys stay on Density", sub); sys.exit(1)
if not icon["hasImage"]:
    print("Icon Size has no symbol"); sys.exit(1)
PY

    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] Density is Default (N%), the other percentages, then Larger/Smaller/Actual Size" \
        || bad "[MENU-4] the Density submenu is wrong"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
density = next(i for i in view["submenu"] if i["title"] == "Density")
seq = ["—" if i["isSeparator"] else i["title"] for i in density.get("submenu") or []]
want = ["Default (100%)", "—", "75%", "125%", "150%", "—", "Larger", "Smaller", "Actual Size"]
if seq != want:
    print("Density:", seq, "wanted:", want); sys.exit(1)
by_title = {i["title"]: i for i in density["submenu"] if not i["isSeparator"]}
for title, key in [("Larger", "+"), ("Smaller", "-"), ("Actual Size", "0")]:
    item = by_title[title]
    if item["keyEquivalent"] != key or item["modifiers"] != ["command"]:
        print(title, "shortcut:", repr(item["keyEquivalent"]), item["modifiers"]); sys.exit(1)
if by_title["Default (100%)"]["state"] != "on":
    print("Default is not checked with no override:", by_title["Default (100%)"]["state"]); sys.exit(1)
PY

    # The menu is read as a person sees it (the dump's displayed tree), which
    # makes SwiftUI re-evaluate the commands: with the fake phone online, the
    # controls that can work are enabled, and the one that cannot — Turn Off
    # Phone Screen, with no phone window — stays disabled.
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-5] [MENU-21] the Phone menu: ⌘P/⇧⌘C/⌥⌘O, its controls enabled for the online phone, Turn Off Phone Screen and Open Page on Mac disabled" \
        || bad "[MENU-5] a Phone control that cannot work is enabled"
import json, sys
root = json.load(open(sys.argv[1]))
phone = next(i for i in root["items"] if i["title"] == "Phone")
by_title = {i["title"]: i for i in phone["submenu"] if not i["isSeparator"]}
if by_title["Phone Mirror"]["keyEquivalent"] != "p" or by_title["Phone Mirror"]["modifiers"] != ["command"]:
    print("Phone Mirror shortcut:", repr(by_title["Phone Mirror"]["keyEquivalent"]),
          by_title["Phone Mirror"]["modifiers"]); sys.exit(1)
handoff = next((i for i in phone["submenu"]
                 if i["keyEquivalent"] == "c" and "shift" in i["modifiers"]), None)
if handoff is None:
    print("no ⇧⌘C handoff item:", [i["title"] for i in phone["submenu"]]); sys.exit(1)
if not (handoff["title"].startswith("Open ") and handoff["title"].endswith(" on Mac")):
    print("handoff title:", handoff["title"]); sys.exit(1)
if by_title["Turn Off Phone Screen"]["enabled"]:
    print("Turn Off Phone Screen is enabled with no phone window"); sys.exit(1)
for title in ("Phone Mirror", "Paste from Phone", "Do Not Disturb", "Ring Phone", "Install APK…"):
    if not by_title[title]["enabled"]:
        print(title, "is disabled while the phone is online"); sys.exit(1)
if not handoff["enabled"]:
    print("the handoff item is disabled while the phone is online"); sys.exit(1)
# MENU-21: Open Page on Mac carries ⌥⌘O and, with no browser window key (the
# fake phone lists no browser by default), is disabled, never hidden.
page = by_title.get("Open Page on Mac")
if page is None or page.get("hidden"):
    print("no Open Page on Mac item"); sys.exit(1)
if page["keyEquivalent"] != "o" or sorted(page["modifiers"]) != ["command", "option"]:
    print("Open Page on Mac shortcut:", repr(page["keyEquivalent"]), page["modifiers"]); sys.exit(1)
if page["enabled"]:
    print("Open Page on Mac is enabled with no browser window key"); sys.exit(1)
paste = by_title.get("Paste from Phone")
if paste is None or paste["keyEquivalent"] != "v" or sorted(paste["modifiers"]) != ["command", "option"]:
    print("Paste from Phone shortcut:", paste and (repr(paste["keyEquivalent"]), paste["modifiers"])); sys.exit(1)
# Continue on Phone ⇧⌘↩ (MENU-20): the key is Return with ⇧⌘.
release = by_title.get("Continue on Phone")
if release is None or release["keyEquivalent"] != "\r" or sorted(release["modifiers"]) != ["command", "shift"]:
    print("Continue on Phone shortcut:", release and (repr(release["keyEquivalent"]), release["modifiers"])); sys.exit(1)
PY

    # The temporary Bar Prototype picker is gone: the bar has one geometry
    # (BarGeometry) and no menu item to choose another.
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] no Bar Prototype item (one bar geometry)" \
        || bad "[MENU-4] a Bar Prototype item is still in View"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
if any(i["title"] == "Bar Prototype" for i in view["submenu"]):
    print("Bar Prototype is still there"); sys.exit(1)
PY

    # Compact is a plain radio item (no submenu); the reveal choice lives in
    # Hide Controls and is enabled only under Immersive. This window opens Framed,
    # so the item and its items are present but disabled.
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-4] Hide Controls holds the delays and is disabled while Framed (its items with it)" \
        || bad "[MENU-4] Hide Controls is wrong while framed"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
imm = next(i for i in view["submenu"] if i["title"] == "Compact")
if imm.get("submenu"):
    print("Compact has a submenu"); sys.exit(1)
hide = next(i for i in view["submenu"] if i["title"] == "Hide Controls")
sub = hide.get("submenu") or []
seq = ["—" if item["isSeparator"] else item["title"] for item in sub]
want = ["Instantly", "Short", "Long", "—", "Always Visible"]
if seq != want:
    print("Hide Controls:", seq, "wanted:", want); sys.exit(1)
checked = [item["title"] for item in sub if item["state"] == "on"]
if checked != ["Short"]:
    print("checked:", checked); sys.exit(1)
if hide.get("enabled"):
    print("Hide Controls is enabled while framed"); sys.exit(1)
kids = [item for item in sub if not item["isSeparator"]]
if any(item["enabled"] for item in kids):
    print("a Hide Controls item is enabled while framed:", [(i["title"], i["enabled"]) for i in kids]); sys.exit(1)
PY

    # The bar's full-screen structure on the bar a person reads: no app item,
    # AppKit's own last in View with fn-F, Window's tiling group untouched.
    # A visible run requires AppKit's item; a quiet tier may not show it.
    if reason="$(full_screen_bar_ok "$WORK/menus-1.json" "dump 1" "$fs_required")"; then
        ok "[MENU-7] $reason"
    else
        bad "[MENU-7] dump 1: $reason"
    fi
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-8] ⌃⌘F is a hidden View item that keeps its key; AppKit's fn-F item stays visible and untouched" \
        || bad "[MENU-8] the ⌃⌘F alternate is missing, shown, or lost its key"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
app = [i for i in view["submenu"]
       if i["title"] == "Enter Full Screen" and "control" in i["modifiers"]]
if len(app) != 1:
    print("⌃⌘F items in View:", app); sys.exit(1)
item = app[0]
if not item.get("hidden") or not item.get("allowsKeyWhenHidden"):
    print("hidden/allowsKeyWhenHidden:", item.get("hidden"), item.get("allowsKeyWhenHidden")); sys.exit(1)
if item["keyEquivalent"] != "f" or sorted(item["modifiers"]) != ["command", "control"]:
    print("shortcut:", repr(item["keyEquivalent"]), item["modifiers"]); sys.exit(1)
system = [i for i in view["submenu"]
          if i["title"] == "Enter Full Screen" and "control" not in i["modifiers"]]
if any(i.get("hidden") for i in system):
    print("the system's fn-F item was hidden"); sys.exit(1)
PY

    # The app's own items carry SF Symbols (the system's items stay as AppKit
    # draws them and are not in this list).
    python3 - "$WORK/menus-1.json" <<'PY' && ok "[MENU-1] every item the app draws has an SF Symbol" \
        || bad "[MENU-1] an app item is missing its icon"
import json, sys
def walk(items):
    for item in items:
        yield item
        if item.get("submenu"):
            yield from walk(item["submenu"])
root = json.load(open(sys.argv[1]))
items = list(walk(root["items"]))
missing = []
for title in ["Add Phone…", "Find Apps", "Phone Mirror", "Open Current App on Mac", "Continue on Phone", "Open Page on Mac", "Recent Pages", "Paste from Phone",
              "Show Touches", "Live Text", "Icon Size", "Density", "Larger", "Smaller", "Actual Size", "Back",
              "Home", "Recents"]:
    found = next((i for i in items if i["title"] == title), None)
    if found is None:
        missing.append(title + " (missing)")
    elif not found["hasImage"]:
        missing.append(title)
if missing:
    print("no image:", missing); sys.exit(1)
PY

    # Show Touches on, the pointer hovering the video and a trackpad touch at
    # the stream's top edge: the dots stay on the picture, under AppKit's
    # title bar. The driver's fingers are scripted, so a quiet run captures
    # the same thing (the capture is of the window, on this run's display).
    touch "$WORK/menus-step-touch"
    sleep 1.5
    local win
    win="$(await_window '$4 == 900 && $5 > 600 && $5 < 660')" \
        && screencapture -x -o -l"$win" "$WORK/menus-touch.png" \
        && ok "MENUS captured the window with Show Touches on: $WORK/menus-touch.png" \
        || bad "MENUS no window to capture"
    wait_until 5 eval 'grep -q "touches=on" "$WORK/chrome.txt" && grep -qE "dot_count=[1-9]" "$WORK/chrome.txt"' \
        && ok "[MENU-4] the dots are drawn while the fingers are down ($(chrome_state))" \
        || bad "[MENU-4] no touch dots during the pinch: $(chrome_state)"
    # The style pick waits until the dots' shot is taken: Framed draws no dots.
    # The script picks only after the pinch's 4 s hold, so the 5 s for the
    # style start when the script stamps its pick, not when the dots show (a
    # loaded run picked 5.0 s after this step file and missed a 5 s window
    # started here).
    touch "$WORK/menus-step-framed"
    wait_until 15 test -f "$WORK/menus-step-framed-picked" \
        || bad "[MENU-4] the script never reached the Framed pick"
    wait_until 5 grep -q "style=framed" "$WORK/chrome.txt" \
        && ok "[MENU-4] choosing Framed took the window to the framed style for the rest of the run ($(chrome_state))" \
        || bad "[MENU-4] choosing Framed left $(grep -o 'style=[a-z]*' "$WORK/chrome.txt" | tail -1)"
    sleep 2

    # The menu bar is a window panel now (docs/design/mac-redesign.md §3.8):
    # the phone card, not the old status line and its "Open Contigua"/"Phone
    # screen" items.
    control panelopen || bad "MENUS panelopen: $CONTROL_REPLY"
    control paneldump panel "$WORK/menus-panel.json" || bad "MENUS paneldump: $CONTROL_REPLY"
    python3 - "$WORK/menus-panel.json" <<'PY' && ok "[PANEL-5] the menu bar hosts the phone panel, none of the old menu items" \
        || bad "[PANEL-5] the menu bar is not the panel"
import json, sys
root = json.load(open(sys.argv[1]))
if root["width"] != 300:
    print("width:", root["width"]); sys.exit(1)
kinds = [row["kind"] for row in root["items"]]
for kind in ["gear", "volume", "dnd", "ringer", "ring", "screen", "phoneScreen", "findApps"]:
    if kind not in kinds:
        print("missing", kind, kinds); sys.exit(1)
if "installApk" in kinds:
    print("Install APK… is a card row again:", kinds); sys.exit(1)
# The handoff row is the card's own (PANEL-28): it names the app the phone last
# reported in front, and the card asks task.front when it opens. It is not one
# of the old status-line items, so it belongs here.
for row in root["items"]:
    if row["kind"] == "continueOnMac" and not row["label"].startswith("Open "):
        print("handoff row:", row); sys.exit(1)
for footed in ["settings", "quit"]:
    if footed in kinds:
        print(footed, "is a row; it belongs to the icon's menu", kinds); sys.exit(1)
if kinds.index("volume") > kinds.index("dnd"):
    print("Sound is not above the modules:", kinds); sys.exit(1)
if kinds.index("dnd") > kinds.index("ringer") or kinds.index("ringer") > kinds.index("ring"):
    print("modules out of order:", kinds); sys.exit(1)
focus = next(row["label"] for row in root["items"] if row["kind"] == "dnd")
if focus != "Do Not Disturb":
    print("the Do Not Disturb module is named", repr(focus)); sys.exit(1)
labels = [row["label"] for row in root["items"]]
for gone in ["Open Contigua", "Phone screen"]:
    if gone in labels:
        print("the old menu item survived:", gone); sys.exit(1)
if len(root["controls"]) < 6:
    print("controls:", len(root["controls"])); sys.exit(1)
PY
    control panelclose || bad "MENUS panelclose: $CONTROL_REPLY"

    if [ "$VISIBLE" = "1" ]; then
        # The pair's marks were asserted in the shared block above, which this
        # run executes too; this block adds what needs a real Space and real
        # input. The app must be front for a real key to reach its menu
        # equivalents (setup); the keys are then pressed through cgevent with
        # an app window key, both ways.
        control activate || bad "MENUS activate: $CONTROL_REPLY"
        sleep 1
        if cg_input key --keycode 3 --ctrl --cmd; then
            wait_until 20 chrome_has "fullscreen=yes" \
                && ok "[MENU-4] ⌃⌘F entered full screen with an app window key ($(chrome_state))" \
                || bad "[MENU-4] ⌃⌘F did not enter full screen: $(chrome_state)"
            cg_input key --keycode 3 --ctrl --cmd \
                || bad "MENUS the second ⌃⌘F press did not post"
            wait_until 20 chrome_has "fullscreen=no" \
                && ok "[MENU-4] ⌃⌘F left full screen again" \
                || bad "[MENU-4] ⌃⌘F did not leave full screen: $(chrome_state)"
        else
            bad "MENUS the ⌃⌘F press did not post"
        fi
        if cg_input key --keycode 3 --fn; then
            wait_until 20 chrome_has "fullscreen=yes" \
                && ok "[MENU-4] fn-F entered full screen with an app window key" \
                || bad "[MENU-4] fn-F did not enter full screen: $(chrome_state)"
            cg_input key --keycode 3 --fn || bad "MENUS the second fn-F press did not post"
            wait_until 20 chrome_has "fullscreen=no" \
                && ok "[MENU-4] fn-F left full screen again" \
                || bad "[MENU-4] fn-F did not leave full screen: $(chrome_state)"
        else
            bad "MENUS the fn-F press did not post"
        fi
        touch "$WORK/menus-step-full"
        sleep 7
        # The title can only follow the window if the window went to a Space.
        chrome_has "fullscreen=yes" \
            && ok "[MENU-7] the shared app entered a Space (fullscreen=yes)" \
            || bad "[MENU-7] the shared app did not enter full screen: $(chrome_state)"
        dump_now 10
        if reason="$(full_screen_bar_ok "$WORK/menus-10.json" "dump 10 (in full screen)" 1)"; then
            case "$reason" in
                *"Exit Full Screen"*) ok "[MENU-7] $reason" ;;
                *) bad "[MENU-7] in full screen the system item did not read Exit Full Screen: $reason" ;;
            esac
        else
            bad "[MENU-7] dump 10: $reason"
        fi
        # Leave full screen; the next checks share this app.
        touch "$WORK/menus-step-exit"
        sleep 7

        # 12: the last stream window closed, no window can put the items back.
        # The person's installed app lost them exactly here (the two dividers
        # around them met). A quiet run cannot do this step: the app stops
        # answering its control channel once its last window is gone.
        control open --close-stream 1:0 --debug-chrome-state "$WORK/chrome.txt" \
            || bad "MENUS shared app: closing the last stream window answered '$CONTROL_REPLY'"
        sleep 1.5; dump_now 12
        if reason="$(full_screen_bar_ok "$WORK/menus-12.json" "dump 12 (the Deck is key)" 1)"; then
            ok "[MENU-7] $reason"
        else
            bad "[MENU-7] dump 12: $reason"
        fi
        if reason="$(full_screen_item_enabled_ok "$WORK/menus-12.json" enabled "dump 12 (the Deck can go full screen)" 1)"; then
            ok "[MENU-7] $reason"
        else
            bad "[MENU-7] dump 12: $reason"
        fi
        # The Deck is the window a person reads these menus over; the app must
        # be front and the Deck visible after the last stream window closed.
        control deckfocus grid || bad "MENUS deckfocus for the Deck shots: $CONTROL_REPLY"
        sleep 1
        e2e_menu_shot "$WORK/shots/$appearance-view-deck.png" View
        e2e_menu_shot "$WORK/shots/$appearance-window-deck.png" Window
        # 13: a stream window open again.
        control open --open com.android.settings --debug-chrome-state "$WORK/chrome.txt" \
            || bad "MENUS shared app: reopening a stream window answered '$CONTROL_REPLY'"
        sleep 2; dump_now 13
    else
        skip_visible "MENUS the full-screen key presses and the Exit Full Screen title (a real Space)"
        skip_visible "MENUS the bar and the View/Window shots with the Deck key (a quiet app stops answering then)"
    fi

    # A menu held open for 5 s while the state under it changes (MENU-17): the
    # person's 10-27 report was a submenu that kept appearing and disappearing
    # while they hovered it. A battery report, a Now Playing change and an
    # occlusion flip are not values the menu shows, so nothing may rebuild its
    # items — a rebuild closes the menu under the pointer.
    rm -f "$WORK/menus-track.json"
    control menutrack "$WORK/menus-track.json" "View/Density" 5 \
        || bad "MENUS menutrack: $CONTROL_REPLY"
    control menu-burst on || bad "MENUS menu-burst on: $CONTROL_REPLY"
    wait_until 25 [ -s "$WORK/menus-track.json" ] \
        || bad "MENUS no tracked-menu report in 25 s (the menu never closed)"
    control menu-burst off >/dev/null 2>&1
    python3 - "$WORK/menus-track.json" <<'PY' && ok "[MENU-17] a menu open for 5 s: 12 state changes, no rebuild, its items and submenu are the same objects, it stayed open" \
        || bad "[MENU-17] the open menu was rebuilt or closed under the pointer"
import json, sys

report = json.load(open(sys.argv[1]))
problems = []
if not report.get("opened"):
    problems.append("the menu never opened")
if report.get("state_changes", 0) < 10:
    problems.append("%d state changes while it was open" % report.get("state_changes", 0))
if report.get("builds_during", 0) != 0:
    problems.append("%d rebuilds while it tracked" % report["builds_during"])
if report.get("items_changed"):
    problems.append("its items were replaced (%d -> %d)" % (report["item_count_before"], report["item_count_after"]))
if not report.get("submenu_same_object"):
    problems.append("the submenu object changed")
if not report.get("submenu_opened"):
    problems.append("the submenu never opened")
if not any(path.startswith("View/Density") for path in report.get("tracking_at_end") or []):
    problems.append("it was not still open at the end: %r" % (report.get("tracking_at_end"),))
print("; ".join(problems))
sys.exit(1 if problems else 0)
PY

    # The same 10 s cap closes it (cancelTracking). The report is written while
    # the menu is still open (that is what `tracking_at_end` measures), so a
    # popup left on screen here is the round-3 wedge: the next step's menu
    # would be refused as "a menu track is already running".
    wait_until 10 eval '[ "$(popup_windows)" -eq 0 ]' \
        && ok "[MENU-17] the tracked menu closed by its own cap" \
        || { bad "[MENU-17] the menu the check opened was still tracking after its cap"
             "$CGBIN" all 2>/dev/null | awk '$0 ~ /layer=[0-9]+/ { for (i = 1; i <= NF; i++) if ($i ~ /^layer=/) { split($i, p, "="); if (p[2] >= 100) print "  popup: " $0 } }'; }


    # ISS-93: the values a person reads come from a menu that is really
    # tracking. `menudump`'s route writes the marks itself before it reads
    # them, so it passed while a real open showed the launch values; this
    # reads the items mid-track, after AppKit's own tracking loop has begun.
    view_marks() {  # FILE SCENE
        python3 - "$1" "$2" <<'PY'
import json, sys

report = json.load(open(sys.argv[1]))
scene = sys.argv[2]
marks = report.get("marks") or []
rows = {}
for row in marks:
    if not row["separator"]:
        rows.setdefault(row["title"], []).append(row)
problems = []

def one(title):
    found = rows.get(title) or []
    if len(found) != 1:
        problems.append("%s: %d rows" % (title, len(found)))
        return {}
    return found[0]

for title in ("Framed", "Compact", "Immersive"):
    item = one(title)
    wanted = "on" if scene == "stream-framed" and title == "Framed" else "off"
    if item.get("state") != wanted:
        problems.append("%s checked %r" % (title, item.get("state")))
    wanted_enabled = scene in ("stream-framed", "stream-immersive")
    if bool(item.get("enabled")) != wanted_enabled:
        problems.append("%s enabled %r" % (title, item.get("enabled")))
for title in ("Hide Controls", "Density"):
    item = one(title)
    # Hide Controls is the Immersive pill's choice, so it is disabled in this
    # Framed scene; Density needs an app window, which this scene has.
    wanted = scene == "stream-framed" and title == "Density"
    if bool(item.get("enabled")) != wanted:
        problems.append("%s enabled %r" % (title, item.get("enabled")))
for title in ("Show Touches", "Live Text"):
    item = one(title)
    wanted_enabled = scene == "stream-framed"
    if bool(item.get("enabled")) != wanted_enabled:
        problems.append("%s enabled %r" % (title, item.get("enabled")))
    if item.get("state") != ("on" if wanted_enabled and title == "Show Touches" else "off"):
        problems.append("%s checked %r" % (title, item.get("state")))
visible = [row for row in marks
           if row["title"] == "Enter Full Screen" and not row["hidden"]]
if len(visible) != 1:
    problems.append("%d visible Enter Full Screen items" % len(visible))
icon = one("Icon Size")
children = {row["title"]: row for row in icon.get("children") or [] if not row["separator"]}
if scene in ("deck", "icon-100"):
    wanted, other = "100 %", "75 %"
elif scene == "icon-75":
    wanted, other = "75 %", "100 %"
else:
    wanted = other = None
if wanted:
    if children.get(wanted, {}).get("state") != "on":
        problems.append("%s checked %r" % (wanted, children.get(wanted, {}).get("state")))
    if children.get(other, {}).get("state") != "off":
        problems.append("%s still checked %r" % (other, children.get(other, {}).get("state")))
if problems:
    print("; ".join(problems))
sys.exit(1 if problems else 0)
PY
    }
    tracked_view() {  # FILE
        rm -f "$1"
        control menutrack "$1" View 3 || bad "MENUS menutrack View: $CONTROL_REPLY"
        wait_until 20 [ -s "$1" ] || bad "MENUS no tracked View report in 20 s"
    }
    # ISS-88: the Deck key with a stream window still open behind it. The
    # stream window is framed with Show Touches on (the script above set both);
    # with a non-stream window key, none of the stream-only View items may stay
    # checked or enabled, and the keys that carry them must not run on the
    # hidden window or leak into the Deck's search field. `deckfocus` makes the
    # Deck key the way a click does (the Deck's own makeKey).
    dump_now 17
    python3 - "$WORK/menus-17.json" <<'PY' && ok "MENUS setup: the stream window is key, framed, with Show Touches on" \
        || bad "MENUS setup: the stream window is not key/framed with Show Touches on"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
if by_title["Framed"]["state"] != "on" or not by_title["Framed"]["enabled"]:
    print("Framed:", by_title["Framed"]); sys.exit(1)
if by_title["Compact"]["state"] != "off" or by_title["Immersive"]["state"] != "off":
    print("styles:", {t: by_title[t]["state"] for t in ("Framed", "Compact", "Immersive")}); sys.exit(1)
if by_title["Hide Controls"]["enabled"]:
    print("Hide Controls is enabled while framed"); sys.exit(1)
if by_title["Show Touches"]["state"] != "on" or not by_title["Show Touches"]["enabled"]:
    print("Show Touches:", by_title["Show Touches"]); sys.exit(1)
PY
    tracked_view "$WORK/menus-viewtrack-stream.json"
    view_marks "$WORK/menus-viewtrack-stream.json" stream-framed \
        && ok "[MENU-9] with a framed stream window key, read while View tracks: Framed checked, the three styles, Show Touches and Density enabled, Hide Controls disabled, Live Text unchecked, one Enter Full Screen" \
        || bad "[MENU-9] a real View open does not follow the key stream window"
    control deckfocus grid || bad "MENUS deckfocus grid (the Deck key): $CONTROL_REPLY"
    sleep 1
    dump_stable 18 || { stop_app; stop_fakephone; return 1; }
    assert_bar "$WORK/menus-18.json" "dump 18"
    python3 - "$WORK/menus-18.json" <<'PY' && ok "[MENU-9] the Deck key with a stream window open behind it: Framed/Compact/Immersive, Hide Controls, Show Touches, Live Text and Density are off and disabled" \
        || bad "[MENU-9] the Deck key left a stream-only View item checked or enabled"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
problems = []
for title in ("Framed", "Compact", "Immersive"):
    item = by_title.get(title)
    if item is None or item["state"] != "off" or item["enabled"]:
        problems.append("%s: %r" % (title, item))
for title in ("Hide Controls", "Show Touches", "Live Text", "Density"):
    item = by_title.get(title)
    if item is None or item["enabled"]:
        problems.append("%s enabled: %r" % (title, item))
for title in ("Show Touches", "Live Text"):
    item = by_title.get(title)
    if item is None or item["state"] != "off":
        problems.append("%s checked: %r" % (title, item))
if problems:
    print("; ".join(problems)); sys.exit(1)
PY
    python3 - "$WORK/menus-18.json" <<'PY' && ok "[MENU-6] the Deck key disables Navigate's three stream items" \
        || bad "[MENU-6] a Navigate item stays enabled with the Deck key"
import json, sys
root = json.load(open(sys.argv[1]))
navigate = next(i for i in root["items"] if i["title"] == "Navigate")
by_title = {item["title"]: item for item in navigate["submenu"]}
problems = [title for title in ("Back", "Home", "Recents")
            if by_title.get(title, {}).get("enabled") is not False]
if problems:
    print("enabled with the Deck key:", problems); sys.exit(1)
PY
    python3 - "$WORK/menus-18.json" <<'PY' && ok "[MENU-5] the Deck key disables Turn Off Phone Screen; the phone's own items keep their rule" \
        || bad "[MENU-5] the Deck key changed the Phone menu's own mapping"
import json, sys
root = json.load(open(sys.argv[1]))
phone = next(i for i in root["items"] if i["title"] == "Phone")
by_title = {item["title"]: item for item in phone["submenu"] if not item["isSeparator"]}
problems = []
if by_title["Turn Off Phone Screen"]["enabled"]:
    problems.append("Turn Off Phone Screen is enabled with the Deck key")
# MENU-20: the Deck carries no task to move.
if by_title["Continue on Phone"]["enabled"]:
    problems.append("Continue on Phone is enabled with the Deck key")
for title in ("Phone Mirror", "Paste from Phone", "Do Not Disturb", "Ring Phone", "Install APK…"):
    if not by_title[title]["enabled"]:
        problems.append(title + " is disabled while the phone is online")
if problems:
    print("; ".join(problems)); sys.exit(1)
PY
    # The keys the disabled items carry: ⇧⌘T, ⌥⌘F, ⌘+/⌘−/⌘0 must not reach the
    # hidden stream window (its style, touches and density stay) and must not
    # type into the Deck's search field.
    local density_before density_after
    density_before="$(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>/dev/null || echo none)"
    control deckfocus search || bad "MENUS deckfocus search for the Deck-key keys: $CONTROL_REPLY"
    control deckquery keep || bad "MENUS deckquery for the Deck-key keys: $CONTROL_REPLY"
    sleep 0.3
    local stroke
    for stroke in "shift+cmd+t" "option+cmd+f" "cmd+=" "cmd+-" "cmd+0"; do
        control key "$stroke" || bad "MENUS key $stroke with the Deck key: $CONTROL_REPLY"
    done
    sleep 1
    density_after="$(defaults read "$DEFAULTS_SUITE" "chrome.density.com.android.settings" 2>/dev/null || echo none)"
    control decksearch "$WORK/menus-decksearch.json" || bad "MENUS decksearch after the keys: $CONTROL_REPLY"
    python3 - "$WORK/menus-decksearch.json" <<'PY' && ok "[MENU-9] ⇧⌘T, ⌥⌘F and ⌘+/⌘−/⌘0 with the Deck key leave the Deck's search field alone" \
        || bad "[MENU-9] a stream-only key leaked into the Deck's search field"
import json, sys
root = json.load(open(sys.argv[1]))
if not root["focused"] or root["text"] != "keep" or root["keyWindow"] != "deck":
    print(root); sys.exit(1)
PY
    grep -q "style=framed" "$WORK/chrome.txt" 2>/dev/null \
        && grep -q "touches=on" "$WORK/chrome.txt" 2>/dev/null \
        && [ "$density_before" = "$density_after" ] \
        && ok "[MENU-9] the same keys did not reach the stream window behind the Deck (style, touches and density unchanged)" \
        || bad "[MENU-9] a stream-only key acted on the hidden stream window: $(chrome_state), density $density_before -> $density_after"

    control deckzoom 1 >/dev/null || bad "MENUS deckzoom 1 for the tracked View: $CONTROL_REPLY"
    sleep 0.5
    tracked_view "$WORK/menus-viewtrack-deck.json"
    view_marks "$WORK/menus-viewtrack-deck.json" deck \
        && ok "[MENU-9] the Deck key with a stream window open behind it, read while View tracks: every stream-only item is off and disabled, one Enter Full Screen, Icon Size 100 % checked" \
        || bad "[MENU-9] a real View open shows the launch values, not the Deck key's"
    control menupick "View/Icon Size/75 %" || bad "MENUS icon size pick 75 %: $CONTROL_REPLY"
    sleep 1
    tracked_view "$WORK/menus-viewtrack-icon.json"
    view_marks "$WORK/menus-viewtrack-icon.json" icon-75 \
        && ok "[MENU-9] after picking 75 %, the first View open marks 75 % (not the previous 100 %)" \
        || bad "[MENU-9] the Icon Size mark is one pick behind on the first open after the pick"
    control deckzoom 1 >/dev/null || bad "MENUS deckzoom 1 (restore): $CONTROL_REPLY"

    # A relaunch: the same bar, built once from scratch. The shared app is
    # replaced, so the shell takes the new PID for the bookkeeping.
    kill "$SHARED_PID" >/dev/null 2>&1
    wait "$SHARED_PID" 2>/dev/null
    launch --connect "127.0.0.1:$PORT" --open com.android.settings --debug-control "$WORK-control" \
        --debug-chrome-state "$WORK/chrome.txt"
    SHARED_PID="$APP_PID"
    # The stream window is what the View menu follows: dump once it exists (a
    # dump taken before it would say, correctly, that nothing is checked).
    rm -f "$WORK/chrome.txt"
    wait_until 20 eval 'grep -q "frame=" "$WORK/chrome.txt" 2>/dev/null' \
        || bad "MENUS the relaunched stream window never appeared"
    sleep 1
    # The relaunched app's Deck takes the key window (its own open is a task
    # after launch), so the style pair is off and disabled: a rebuild cannot
    # leave a mark on it. The rest of the bar is checked as a person reads it.
    dump_stable 11 || { stop_app; stop_fakephone; return 1; }
    assert_bar "$WORK/menus-11.json" "dump 11"
    python3 - "$WORK/menus-11.json" <<'PY' && ok "[MENU-9] after a relaunch the Deck is key: the style pair is off and disabled" \
        || bad "[MENU-9] a relaunch left the style pair on or enabled"
import json, sys
root = json.load(open(sys.argv[1]))
view = next(i for i in root["items"] if i["title"] == "View")
by_title = {item["title"]: item for item in view["submenu"]}
pair = [by_title.get("Framed"), by_title.get("Compact")]
if None in pair or [item["state"] for item in pair] != ["off", "off"] \
        or [item["enabled"] for item in pair] != [False, False]:
    print("pair:", pair); sys.exit(1)
PY
    stop_app
    stop_fakephone
}
