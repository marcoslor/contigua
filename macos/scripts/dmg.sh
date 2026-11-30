#!/usr/bin/env bash
# Packages Contigua.app into a drag-and-drop disk image with built-in hdiutil
# only: Contigua-<VERSION>.dmg carrying the app, an Applications symlink and,
# for an ad-hoc (not notarized) build, a first-launch note that names the
# quarantine step and the local re-sign (docs/TRY-IT.md,
# "Download and local signing").
#
#   ./scripts/dmg.sh [OUTPUT_DMG] [--app PATH] [--with-files | --without-files]
#                    [--skip-build] [--readme | --no-readme] [--no-layout]
#
# OUTPUT_DMG defaults to build/Contigua-<VERSION>.dmg, with VERSION read from the
# repo root. Without --app the bundle is built first, with
# ./scripts/bundle.sh build/dmg-stage/Contigua.app --variant release (plus
# --with-files unless --without-files is given). --app packages an existing
# bundle and never builds it. --skip-build packages the default stage as it is.
# The note is written for ad-hoc builds; --readme forces it and --no-readme
# drops it, e.g. for a Developer ID build that is notarized before it ships.
# --no-layout skips the Finder icon/background layout pass (useful for fast
# headless tests).
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed -e 's/^# \{0,1\}//'
}

APP_VERSION="$(tr -d '[:space:]' < ../VERSION)"
OUT_DMG="build/Contigua-$APP_VERSION.dmg"
APP_PATH="build/dmg-stage/Contigua.app"
SAW_WITH=0
SAW_WITHOUT=0
SKIP_BUILD=0
README_MODE="auto" # auto | always | never
APPLY_LAYOUT=1

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP_PATH="${2:?--app needs a path}"; SKIP_BUILD=1; shift 2 ;;
        --with-files) SAW_WITH=1; shift ;;
        --without-files) SAW_WITHOUT=1; shift ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --readme) README_MODE="always"; shift ;;
        --no-readme) README_MODE="never"; shift ;;
        --no-layout) APPLY_LAYOUT=0; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "dmg.sh: unknown option $1 (see --help)" >&2; exit 2 ;;
        *) OUT_DMG="$1"; shift ;;
    esac
done

if [ "$SAW_WITH" = 1 ] && [ "$SAW_WITHOUT" = 1 ]; then
    echo "dmg.sh: --with-files and --without-files contradict each other" >&2
    exit 2
fi

if [ "$SKIP_BUILD" = 0 ]; then
    if [ "$SAW_WITHOUT" = 1 ]; then
        echo "warning: --without-files: this image carries no Finder files extension" >&2
        ./scripts/bundle.sh "$APP_PATH" --variant release
    else
        ./scripts/bundle.sh "$APP_PATH" --variant release --with-files
    fi
fi

if [ ! -d "$APP_PATH" ]; then
    echo "dmg.sh: no app bundle at $APP_PATH" >&2
    echo "dmg.sh: build one with ./scripts/bundle.sh, or drop --skip-build" >&2
    exit 1
fi

# Ad-hoc and unnotarized builds are the ones macOS quarantines, so they get the
# note. A Developer ID build that is notarized does not (--no-readme, or the
# automatic test below once a team identifier is present).
SIGN_INFO="$(codesign -dv "$APP_PATH" 2>&1 || true)"
ADHOC=0
case "$SIGN_INFO" in
    *Signature=adhoc*|*TeamIdentifier=not\ set*) ADHOC=1 ;;
esac
WRITE_README=0
case "$README_MODE" in
    always) WRITE_README=1 ;;
    never) WRITE_README=0 ;;
    auto) [ "$ADHOC" = 1 ] && WRITE_README=1 ;;
esac

STAGE="$(mktemp -d -t contigua-dmg)"
RW_DMG=""
ATTACHED_DEV=""
cleanup() {
    set +e
    if [ -n "$ATTACHED_DEV" ]; then
        hdiutil detach "$ATTACHED_DEV" -force >/dev/null 2>&1 || true
    fi
    [ -n "$RW_DMG" ] && rm -f "$RW_DMG"
    rm -rf "$STAGE"
}
trap cleanup EXIT

# ditto keeps the bundle's signature, symlinks and extended attributes intact.
ditto "$APP_PATH" "$STAGE/Contigua.app"
ln -s /Applications "$STAGE/Applications"

if [ "$WRITE_README" = 1 ]; then
    cat > "$STAGE/INSTRUCTIONS.txt" <<NOTE
Contigua $APP_VERSION — Quick Install
=====================================

1. INSTALL
   Drag Contigua.app into the Applications folder beside it.
   Always open Contigua from /Applications (never from inside this disk image).

2. FIRST LAUNCH (macOS security prompt)
   Contigua is an open-source alpha and is not yet signed with a paid Apple
   Developer ID, so macOS blocks the first launch ("Apple could not verify").

   Option A — System Settings (no Terminal):
     a. Double-click Contigua in Applications once, then click Done.
     b. Open System Settings > Privacy & Security, scroll to Security,
        and click "Open Anyway" next to Contigua.

   Option B — Terminal (one command):
     xattr -dr com.apple.quarantine /Applications/Contigua.app

3. ALLOW LOCAL NETWORK
   When Contigua searches for your phone on Wi-Fi, click Allow on the macOS
   Local Network prompt.

GOOD TO KNOW
------------
- Finder files & "Open on Phone" Share menu: enable Contigua once in
  System Settings > General > Login Items & Extensions.
- Updates: because this build is ad-hoc signed, macOS asks for Local Network
  permission again after each update. To make it stick across updates
  (optional, ~5 seconds, no Xcode), see:
  https://github.com/marcoslor/contigua/blob/main/docs/TRY-IT.md#download-and-local-signing
- Privacy: everything stays on your local Wi-Fi — no accounts, no tracking.
NOTE
fi

mkdir -p "$(dirname "$OUT_DMG")"
VOL_NAME="Contigua $APP_VERSION"

if [ "$APPLY_LAYOUT" = 1 ]; then
    # Generate the hidden @2x background image with built-in Swift/CoreGraphics.
    BG_ARGS=()
    [ "$WRITE_README" = 1 ] && BG_ARGS+=(--with-instructions)
    if swift scripts/dmg-bg.swift "$STAGE/.background/background.png" ${BG_ARGS[@]+"${BG_ARGS[@]}"} >/dev/null 2>&1; then
        chflags hidden "$STAGE/.background" 2>/dev/null || true
    fi

    # Build a temporary read-write image, apply Finder icon layout + background,
    # then convert to a compressed read-only UDZO image. If Finder cannot run
    # (e.g. a headless SSH session without Aqua), fall back cleanly to the plain
    # image rather than failing the release build.
    RW_DMG="$STAGE.rw.dmg"
    hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGE" \
        -ov -format UDRW "$RW_DMG" >/dev/null

    ATTACH_OUT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" 2>/dev/null || true)"
    ATTACHED_DEV="$(printf '%s\n' "$ATTACH_OUT" | awk '/^\/dev\// { print $1; exit }')"
    MOUNT_DIR="$(printf '%s\n' "$ATTACH_OUT" | awk -F'\t' '/\/Volumes\// { print $NF; exit }')"

    if [ -n "$MOUNT_DIR" ] && [ -d "$MOUNT_DIR" ]; then
        WIN_H=300
        APP_Y=142
        if [ "$WRITE_README" = 1 ]; then
            WIN_H=428
            APP_Y=130
        fi
        WIN_BOTTOM=$((180 + WIN_H))
        HAS_BG=0
        [ -f "$MOUNT_DIR/.background/background.png" ] && HAS_BG=1
        VOL_DISK="$(basename "$MOUNT_DIR")"

        # Set Finder window geometry, icon positions, and background picture.
        if ! osascript <<OSA >/dev/null 2>&1
tell application "Finder"
    tell disk "$VOL_DISK"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 180, 760, $WIN_BOTTOM}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 92
        set text size of viewOptions to 13
        if $HAS_BG is 1 then
            set background picture of viewOptions to file ".background:background.png"
        end if
        set position of item "Contigua.app" of container window to {155, $APP_Y}
        set position of item "Applications" of container window to {405, $APP_Y}
        if $WRITE_README is 1 then
            set position of item "INSTRUCTIONS.txt" of container window to {280, 312}
        end if
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
OSA
        then
            echo "warning: Finder layout skipped (no GUI session); packaging plain DMG" >&2
        fi
        sync
        sleep 1
        hdiutil detach "$ATTACHED_DEV" >/dev/null 2>&1 || hdiutil detach "$ATTACHED_DEV" -force >/dev/null 2>&1 || true
        ATTACHED_DEV=""
        rm -f "$OUT_DMG"
        hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$OUT_DMG" >/dev/null
    else
        echo "warning: could not mount read-write image for layout; packaging plain DMG" >&2
        hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGE" \
            -ov -format UDZO "$OUT_DMG" >/dev/null
    fi
else
    hdiutil create -volname "$VOL_NAME" -srcfolder "$STAGE" \
        -ov -format UDZO "$OUT_DMG" >/dev/null
fi
echo "created $OUT_DMG ($(du -h "$OUT_DMG" | cut -f1 | tr -d ' '))"
