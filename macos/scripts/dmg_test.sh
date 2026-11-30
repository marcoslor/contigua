#!/usr/bin/env bash
# dmg.sh's shell checks: the image mounts, carries Contigua.app and an
# /Applications link, and its first-launch note names the quarantine step and
# the local re-sign; --no-readme drops the note. No Swift build: a minimal
# ad-hoc bundle stands in for the app.
#
#   bash macos/scripts/dmg_test.sh
set -euo pipefail
cd "$(dirname "$0")/.."

TMP="$(mktemp -d -t contigua-dmg-test)"
MNT="$TMP/mnt"
DMG="$TMP/Contigua-test.dmg"
ATTACHED=0
FAILS=0
pass() { echo "PASS $*"; }
fail() { FAILS=$((FAILS + 1)); echo "FAIL $*"; }
expect_contains() { # expect_contains <text> <needle> <name>
    case "$1" in
        *"$2"*) pass "$3" ;;
        *) fail "$3: missing '$2'" ;;
    esac
}
detach() {
    if [ "$ATTACHED" = 1 ]; then
        # A just-written image can keep a reader briefly; force and give up
        # quietly, the temporary folder goes either way.
        hdiutil detach "$MNT" -force >/dev/null 2>&1 || true
        ATTACHED=0
    fi
}
cleanup() {
    detach
    rm -rf "$TMP"
}
trap cleanup EXIT

bash -n scripts/dmg.sh && pass "bash -n scripts/dmg.sh" || fail "bash -n"

set +e
bash scripts/dmg.sh "$TMP/never.dmg" --app "$TMP/Contigua.app" \
    --with-files --without-files >/dev/null 2>&1
code=$?
set -e
[ "$code" = 2 ] && pass "both flags exit 2" || fail "both flags exit $code, want 2"
[ -f "$TMP/never.dmg" ] && fail "the contradicting run wrote $TMP/never.dmg" \
    || pass "the contradicting run writes nothing"

# A minimal ad-hoc app bundle. /usr/bin/true stands in for the binary, so the
# check needs no Swift build and no Xcode.
APP="$TMP/Contigua.app"
mkdir -p "$APP/Contents/MacOS"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key>
	<string>Contigua</string>
	<key>CFBundleIdentifier</key>
	<string>app.contigua.mac.dmgtest</string>
	<key>CFBundleName</key>
	<string>Contigua</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.0.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
</dict>
</plist>
PLIST
cp /usr/bin/true "$APP/Contents/MacOS/Contigua"
codesign --force --sign - "$APP" >/dev/null 2>&1 \
    && pass "the test bundle is ad-hoc signed" || fail "codesign of the test bundle"

set +e
out="$(bash scripts/dmg.sh "$DMG" --app "$APP" --skip-build --no-layout 2>&1)"
code=$?
set -e
[ "$code" = 0 ] && pass "dmg.sh builds an image" || fail "dmg.sh exit $code: $out"
[ -f "$DMG" ] && pass "the image exists" || fail "no image at $DMG"
expect_contains "$out" "created $DMG" "dmg.sh prints the output path"

# Verify the CoreGraphics DMG background generator produces a valid PNG.
BG_OUT="$TMP/bg.png"
if swift scripts/dmg-bg.swift "$BG_OUT" --with-instructions >/dev/null 2>&1 \
    && [ -s "$BG_OUT" ] && file "$BG_OUT" | grep -q "PNG image data"; then
    pass "dmg-bg.swift renders the @2x PNG background"
else
    fail "dmg-bg.swift failed to render a valid PNG"
fi

mkdir -p "$MNT"
set +e
out="$(hdiutil attach -nobrowse -readonly -mountpoint "$MNT" "$DMG" 2>&1)"
code=$?
set -e
if [ "$code" = 0 ]; then
    ATTACHED=1
    pass "the image mounts"
else
    fail "hdiutil attach exit $code: $out"
fi

if [ "$ATTACHED" = 1 ]; then
    [ -d "$MNT/Contigua.app" ] && pass "the image carries Contigua.app" \
        || fail "no Contigua.app in the image"
    [ -L "$MNT/Applications" ] && pass "the image carries an Applications link" \
        || fail "no Applications link in the image"
    target="$(readlink "$MNT/Applications" 2>/dev/null || true)"
    [ "$target" = "/Applications" ] && pass "the link points at /Applications" \
        || fail "the link points at '$target', want /Applications"
    note="$MNT/INSTRUCTIONS.txt"
    if [ -f "$note" ]; then
        pass "an ad-hoc build carries INSTRUCTIONS.txt"
        text="$(cat "$note")"
        expect_contains "$text" "com.apple.quarantine" "INSTRUCTIONS.txt names the quarantine step"
        expect_contains "$text" "Open Anyway" "INSTRUCTIONS.txt names Open Anyway"
        expect_contains "$text" "Local Network" "INSTRUCTIONS.txt names Local Network"
        expect_contains "$text" "docs/TRY-IT.md#download-and-local-signing" \
            "INSTRUCTIONS.txt links the local re-sign"
    else
        fail "no INSTRUCTIONS.txt for an ad-hoc build"
    fi
    detach
fi

# --no-readme: the same bundle without the note (a notarized build's shape).
set +e
out="$(bash scripts/dmg.sh "$TMP/Contigua-plain.dmg" --app "$APP" --skip-build \
    --no-readme --no-layout 2>&1)"
code=$?
set -e
[ "$code" = 0 ] && pass "--no-readme builds an image" || fail "--no-readme exit $code: $out"
set +e
out="$(hdiutil attach -nobrowse -readonly -mountpoint "$MNT" \
    "$TMP/Contigua-plain.dmg" 2>&1)"
code=$?
set -e
if [ "$code" = 0 ]; then
    ATTACHED=1
    [ -f "$MNT/INSTRUCTIONS.txt" ] \
        && fail "--no-readme still wrote INSTRUCTIONS.txt" || pass "--no-readme omits INSTRUCTIONS.txt"
    [ -d "$MNT/Contigua.app" ] && pass "--no-readme still carries the app" \
        || fail "no Contigua.app in the --no-readme image"
    detach
else
    fail "hdiutil attach of the --no-readme image exit $code: $out"
fi

echo
if [ "$FAILS" -eq 0 ]; then
    echo "dmg_test: PASS"
    exit 0
fi
echo "dmg_test: FAIL ($FAILS check(s))"
exit 1
