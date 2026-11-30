#!/usr/bin/env bash
# Packages Contigua.app into a drag-and-drop disk image with built-in hdiutil
# only: Contigua-<VERSION>.dmg carrying the app, an Applications symlink and,
# for an ad-hoc (not notarized) build, a first-launch note that names the
# quarantine step and the local re-sign (docs/TRY-IT.md,
# "Download and local signing").
#
#   ./scripts/dmg.sh [OUTPUT_DMG] [--app PATH] [--with-files | --without-files]
#                    [--skip-build] [--readme | --no-readme]
#
# OUTPUT_DMG defaults to build/Contigua-<VERSION>.dmg, with VERSION read from the
# repo root. Without --app the bundle is built first, with
# ./scripts/bundle.sh build/dmg-stage/Contigua.app --variant release (plus
# --with-files unless --without-files is given). --app packages an existing
# bundle and never builds it. --skip-build packages the default stage as it is.
# The note is written for ad-hoc builds; --readme forces it and --no-readme
# drops it, e.g. for a Developer ID build that is notarized before it ships.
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

while [ $# -gt 0 ]; do
    case "$1" in
        --app) APP_PATH="${2:?--app needs a path}"; SKIP_BUILD=1; shift 2 ;;
        --with-files) SAW_WITH=1; shift ;;
        --without-files) SAW_WITHOUT=1; shift ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --readme) README_MODE="always"; shift ;;
        --no-readme) README_MODE="never"; shift ;;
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
trap 'rm -rf "$STAGE"' EXIT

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
hdiutil create -volname "Contigua $APP_VERSION" -srcfolder "$STAGE" \
    -ov -format UDZO "$OUT_DMG" >/dev/null
echo "created $OUT_DMG ($(du -h "$OUT_DMG" | cut -f1 | tr -d ' '))"
