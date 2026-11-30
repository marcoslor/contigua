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
    cat > "$STAGE/First Launch & Signing.txt" <<NOTE
Contigua $APP_VERSION
=====================

1. Drag Contigua.app onto the Applications folder (the link beside it).
   Launch it from /Applications, never from this disk image: macOS would run a
   read-only copy from a random place and could not keep its permissions.

2. First launch: macOS blocks an app it has not seen before, because this build
   is ad-hoc signed, not notarized by an Apple Developer ID. After moving it to
   /Applications, either
     - open System Settings > Privacy & Security, scroll down to Security and
       press "Open Anyway" for Contigua (then authenticate), or
     - in Terminal:
         xattr -dr com.apple.quarantine /Applications/Contigua.app

3. Optional, about five seconds, no Xcode: re-sign the app with a local
   certificate so the Mac remembers its Local Network permission across
   updates. The commands are in
   https://github.com/marcoslor/contigua/blob/main/docs/TRY-IT.md#download-and-local-signing

Everything local stays local: no accounts, no tracking, nothing leaves your
network. Finder files and "Open on Phone" each need a one-time switch in
System Settings > General > Login Items & Extensions.
NOTE
fi

mkdir -p "$(dirname "$OUT_DMG")"
hdiutil create -volname "Contigua $APP_VERSION" -srcfolder "$STAGE" \
    -ov -format UDZO "$OUT_DMG" >/dev/null
echo "created $OUT_DMG ($(du -h "$OUT_DMG" | cut -f1 | tr -d ' '))"
