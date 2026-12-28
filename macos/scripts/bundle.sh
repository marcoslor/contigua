#!/usr/bin/env bash
# Builds Contigua.app from the SwiftPM package and codesigns it: with
# CONTIGUA_SIGN_IDENTITY when set (a certificate name or SHA-1 from
# `security find-identity -p codesigning`), else ad-hoc. macOS will not keep a
# Local Network grant for an ad-hoc app, so a build you pair with needs one
# (docs/TRY-IT.md, step 5).
#
#   ./scripts/bundle.sh [APP] [--variant NAME] [--with-files] [--with-controls]
#
# APP defaults to build/Contigua.app; only that path is ever replaced.
# The app carries the "Open on Phone" Share extension (Contents/PlugIns/Share.appex),
# the "Contigua" one for files (Contents/PlugIns/ShareFile.appex),
# the Dock app executable (Contents/MacOS/ContiguaShim) and the stream-window
# library (Contents/Frameworks/libContiguaWindowHost.dylib). --with-files adds
# the "Phone files in Finder" File Provider extension (Contents/PlugIns/Files.appex)
# and the App Group the app shares with it; only the vm-e2e files-domain bundle
# uses it.
# --with-controls adds the Control Center extension (Contents/PlugIns/Controls.appex)
# and its App Group; only the VM controls bundle uses it, because a host run
# must have nothing to register.
# Only `--variant release` (install.sh) gets the real extension id; every other
# bundle (default `dev`, check-e2e's `e2e`) gets `app.contigua.mac.share-NAME` and
# a "(NAME)" title, so a test copy never competes with the installed app's extension.
set -euo pipefail
cd "$(dirname "$0")/.."
# One app version for every bundle, from the repo root.
APP_VERSION="$(tr -d '[:space:]' < ../VERSION)"
SIGN_ID="${CONTIGUA_SIGN_IDENTITY:--}"

APP="build/Contigua.app"
VARIANT="dev"
WITH_FILES=0
WITH_CONTROLS=0
while [ $# -gt 0 ]; do
    case "$1" in
        --variant) VARIANT="${2:?--variant needs a name}"; shift 2 ;;
        --with-files) WITH_FILES=1; shift ;;
        --with-controls) WITH_CONTROLS=1; shift ;;
        *) APP="$1"; shift ;;
    esac
done
case "$VARIANT" in
    release) SHARE_ID="app.contigua.mac.share"; SHARE_TITLE="Open on Phone"
             SHAREFILE_ID="app.contigua.mac.sharefile"; SHAREFILE_TITLE="Contigua"; SHARE_FOLDER="Contigua"; FILES_ID="app.contigua.mac.files"; FILES_TITLE="Contigua Files"
             FILES_GROUP="group.app.contigua.mac.files"
             CONTROLS_ID="app.contigua.mac.controls"; CONTROLS_TITLE="Contigua Controls" ;;
    *[!a-z0-9]*|"") echo "bundle.sh: --variant must be a-z0-9" >&2; exit 2 ;;
    *) SHARE_ID="app.contigua.mac.share-$VARIANT"; SHARE_TITLE="Open on Phone ($VARIANT)"
       SHAREFILE_ID="app.contigua.mac.sharefile-$VARIANT"; SHAREFILE_TITLE="Contigua ($VARIANT)"; SHARE_FOLDER="Contigua-$VARIANT"
       FILES_ID="app.contigua.mac.files-$VARIANT"; FILES_TITLE="Contigua Files ($VARIANT)"
       FILES_GROUP="group.app.contigua.mac.files-$VARIANT"
       CONTROLS_ID="app.contigua.mac.controls-$VARIANT"; CONTROLS_TITLE="Contigua Controls ($VARIANT)" ;;
esac

# The e2e/debug launch hooks are compiled in only for non-release bundles:
# install.sh's `--variant release` build ignores them (sec L-6). The flag is
# passed here so `build_e2e_app` and vm-e2e.sh's host build both get it.
BUILD_FLAGS=()
[ "$VARIANT" = "release" ] || BUILD_FLAGS=(-Xswiftc -DPD_TEST_HOOKS)

# App Intents metadata (docs/design/intents.md). Xcode's
# ExtractAppIntentsMetadata phase is two halves, and SwiftPM runs neither:
# `-emit-const-values` makes swiftc write one `<file>.swiftconstvalues` per
# source, and appintentsmetadataprocessor turns those into the bundle's
# `Contents/Resources/Metadata.appintents`. Without that folder the system
# knows none of the app's intents: no Siri, no Shortcuts, no Spotlight actions.
# The protocol list is the one Xcode hands swiftc; it is a constant of the
# toolchain rather than of this project, so it lives in a file here.
APPINTENTS_TOOLCHAIN="${APPINTENTS_TOOLCHAIN:-$(xcode-select -p 2>/dev/null)/Toolchains/XcodeDefault.xctoolchain}"
APPINTENTS_TOOL="$APPINTENTS_TOOLCHAIN/usr/bin/appintentsmetadataprocessor"
APPINTENTS_PROTOCOLS="$PWD/scripts/appintents-protocols.json"
CONST_GATHER_FLAGS=()
if [ -x "$APPINTENTS_TOOL" ]; then
    # Swift 6.4 accepts -const-gather-protocols-list on the driver; Swift 6.3
    # (Xcode 26) only accepts it through -Xfrontend (or -const-gather-protocols-file).
    if swiftc -help-hidden 2>/dev/null | grep -q -- '-const-gather-protocols-list'; then
        CONST_GATHER_FLAGS=(-emit-const-values -const-gather-protocols-list "$APPINTENTS_PROTOCOLS")
    elif swiftc -frontend -help 2>/dev/null | grep -q -- '-const-gather-protocols-list'; then
        CONST_GATHER_FLAGS=(-emit-const-values -Xfrontend -const-gather-protocols-list -Xfrontend "$APPINTENTS_PROTOCOLS")
    elif swiftc -frontend -help 2>/dev/null | grep -q -- '-const-gather-protocols-file'; then
        CONST_GATHER_FLAGS=(-emit-const-values -Xfrontend -const-gather-protocols-file -Xfrontend "$APPINTENTS_PROTOCOLS")
    else
        CONST_GATHER_FLAGS=(-emit-const-values)
    fi
    for flag in "${CONST_GATHER_FLAGS[@]}"; do
        BUILD_FLAGS+=(-Xswiftc "$flag")
    done
else
    echo "bundle.sh: warning: no appintentsmetadataprocessor in $APPINTENTS_TOOLCHAIN; the bundle will carry no App Intents metadata" >&2
fi

swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"}
BIN="$(swift build -c release ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --show-bin-path)/Contigua"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Contigua"

# The stream-window library (docs/design/window-host.md §"The split"): the
# `.dynamic` ContiguaWindowHost product, which each Dock shim will `dlopen` from
# here. SwiftPM links a target of the same package into the app statically, so
# today the app carries the same code and loads no copy; should it ever link the
# dylib, its load command must resolve here and never in the build folder.
HOST_LIB_SRC="$(dirname "$BIN")/libContiguaWindowHost.dylib"
HOST_LIB="$APP/Contents/Frameworks/libContiguaWindowHost.dylib"
[ -f "$HOST_LIB_SRC" ] || { echo "bundle.sh: no libContiguaWindowHost.dylib next to $BIN" >&2; exit 1; }
mkdir -p "$APP/Contents/Frameworks"
cp "$HOST_LIB_SRC" "$HOST_LIB"
install_name_tool -id @rpath/libContiguaWindowHost.dylib "$HOST_LIB"
# A build-folder rpath would point a shim back at .build; the library needs none.
while IFS= read -r rpath; do
    case "$rpath" in /*) install_name_tool -delete_rpath "$rpath" "$HOST_LIB" ;; esac
done < <(otool -l "$HOST_LIB" | awk '/cmd LC_RPATH/ { getline; getline; sub(/^ *path /, ""); sub(/ \(offset .*\)$/, ""); print }')
HOST_LIB_LOAD="$(otool -L "$APP/Contents/MacOS/Contigua" | awk '/libContiguaWindowHost\.dylib/ { print $1 }')"
if [ -n "$HOST_LIB_LOAD" ]; then
    [ "$HOST_LIB_LOAD" = "@rpath/libContiguaWindowHost.dylib" ] ||
        install_name_tool -change "$HOST_LIB_LOAD" @rpath/libContiguaWindowHost.dylib "$APP/Contents/MacOS/Contigua"
    otool -l "$APP/Contents/MacOS/Contigua" | grep -q "path @executable_path/../Frameworks " ||
        install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/Contigua"
fi

# The app icon: actool compiles the Icon Composer package into the layered icon
# (Assets.car) the system lights itself, and the flat .icns older readers use.
ACTOOL="$(xcrun --find actool 2>/dev/null || true)"
if [ -n "$ACTOOL" ]; then
    ICON_WORK="$(mktemp -d)"
    "$ACTOOL" Resources/AppIcon.icon --compile "$APP/Contents/Resources" \
        --app-icon AppIcon --platform macosx --target-device mac \
        --minimum-deployment-target 26.0 \
        --output-partial-info-plist "$ICON_WORK/icon.plist" > "$ICON_WORK/actool.log" 2>&1 ||
        { cat "$ICON_WORK/actool.log" >&2; echo "bundle.sh: actool failed on Resources/AppIcon.icon" >&2; exit 1; }
    for made in Assets.car AppIcon.icns; do
        [ -f "$APP/Contents/Resources/$made" ] || { echo "bundle.sh: actool made no $made" >&2; exit 1; }
    done
    rm -rf "$ICON_WORK"
else
    echo "bundle.sh: warning: no actool (install Xcode); the app will have no icon" >&2
fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>Contigua</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIconName</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>app.contigua.mac</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Contigua</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSLocalNetworkUsageDescription</key>
	<string>Contigua connects to Android phones on your local network to run their apps in Mac windows.</string>
	<key>NSLocationWhenInUseUsageDescription</key>
	<string>macOS requires this to join your phone's hotspot by name. Contigua never reads your location.</string>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLName</key>
			<string>app.contigua.mac.open</string>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>contigua</string>
			</array>
		</dict>
	</array>
	<key>NSServices</key>
	<array>
		<dict>
			<key>NSMenuItem</key>
			<dict>
				<key>default</key>
				<string>Open on Phone</string>
			</dict>
			<key>NSMessage</key>
			<string>openOnPhone</string>
			<key>NSPortName</key>
			<string>Contigua</string>
			<key>NSSendTypes</key>
			<array>
				<string>public.url</string>
				<string>public.utf8-plain-text</string>
			</array>
			<key>NSRequiredContext</key>
			<dict/>
		</dict>
		<dict>
			<key>NSMenuItem</key>
			<dict>
				<key>default</key>
				<string>Install on Phone</string>
			</dict>
			<key>NSMessage</key>
			<string>installOnPhone</string>
			<key>NSPortName</key>
			<string>Contigua</string>
			<key>NSSendFileTypes</key>
			<array>
				<string>com.android.package-archive</string>
				<string>app.contigua.apks</string>
				<string>app.contigua.xapk</string>
			</array>
			<key>NSRequiredContext</key>
			<dict/>
		</dict>
		<dict>
			<key>NSMenuItem</key>
			<dict>
				<key>default</key>
				<string>Send to Phone</string>
			</dict>
			<key>NSMessage</key>
			<string>sendToPhone</string>
			<key>NSPortName</key>
			<string>Contigua</string>
			<key>NSSendFileTypes</key>
			<array>
				<string>public.data</string>
			</array>
			<key>NSRequiredContext</key>
			<dict/>
		</dict>
	</array>
	<key>UTImportedTypeDeclarations</key>
	<array>
		<dict>
			<key>UTTypeIdentifier</key>
			<string>com.android.package-archive</string>
			<key>UTTypeDescription</key>
			<string>Android app</string>
			<key>UTTypeConformsTo</key>
			<array>
				<string>public.data</string>
				<string>public.zip-archive</string>
			</array>
			<key>UTTypeTagSpecification</key>
			<dict>
				<key>public.filename-extension</key>
				<array>
					<string>apk</string>
				</array>
				<key>public.mime-type</key>
				<string>application/vnd.android.package-archive</string>
			</dict>
		</dict>
		<dict>
			<key>UTTypeIdentifier</key>
			<string>app.contigua.apks</string>
			<key>UTTypeDescription</key>
			<string>Android app bundle (split APKs)</string>
			<key>UTTypeConformsTo</key>
			<array>
				<string>public.data</string>
				<string>public.zip-archive</string>
			</array>
			<key>UTTypeTagSpecification</key>
			<dict>
				<key>public.filename-extension</key>
				<array>
					<string>apks</string>
				</array>
			</dict>
		</dict>
		<dict>
			<key>UTTypeIdentifier</key>
			<string>app.contigua.xapk</string>
			<key>UTTypeDescription</key>
			<string>Android app bundle (XAPK)</string>
			<key>UTTypeConformsTo</key>
			<array>
				<string>public.data</string>
				<string>public.zip-archive</string>
			</array>
			<key>UTTypeTagSpecification</key>
			<dict>
				<key>public.filename-extension</key>
				<array>
					<string>xapk</string>
				</array>
			</dict>
		</dict>
	</array>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key>
			<string>Android app</string>
			<key>CFBundleTypeRole</key>
			<string>Viewer</string>
			<key>LSHandlerRank</key>
			<string>Alternate</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>com.android.package-archive</string>
				<string>app.contigua.apks</string>
				<string>app.contigua.xapk</string>
			</array>
		</dict>
		<dict>
			<key>CFBundleTypeName</key>
			<string>File for the phone</string>
			<key>CFBundleTypeRole</key>
			<string>Viewer</string>
			<key>LSHandlerRank</key>
			<string>None</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>public.item</string>
			</array>
		</dict>
	</array>
	<key>NSBonjourServices</key>
	<array>
		<string>_contigua._tcp</string>
	</array>
</dict>
</plist>
PLIST
# Read at launch: only the release build may use the default profile.
plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$APP/Contents/Info.plist"
plutil -insert PDBuildVariant -string "$VARIANT" "$APP/Contents/Info.plist"
# The e2e app starts as an agent, so a quiet (--background) run never has a Dock
# icon, not even while it launches; a visible run makes itself a regular app.
[ "$VARIANT" = "e2e" ] && plutil -insert LSUIElement -bool true "$APP/Contents/Info.plist"

# ExtractAppIntentsMetadata, second half: the const-values files the compiler
# wrote above (Contigua's own, not the dependencies') become
# Resources/Metadata.appintents. Same arguments Xcode's phase passes, bar the
# per-source dependency files it only uses to decide whether to re-run.
if [ -x "$APPINTENTS_TOOL" ]; then
    CONST_LIST="$(find .build/out/Intermediates.noindex/Contigua.build -path "*/Release/*" \
        -name "Contigua.SwiftFileList" 2>/dev/null | head -1 || true)"
    CONST_VALUES="$(mktemp -t contigua-constvals)"
    CONST_SOURCES=""
    trap 'rm -f "$CONST_VALUES" ${CONST_SOURCES:+"$CONST_SOURCES"}' EXIT
    if [ -f "$CONST_LIST" ]; then
        CONST_DIR="$(dirname "$CONST_LIST")"
        find "$CONST_DIR" -maxdepth 1 -name "*.swiftconstvalues" > "$CONST_VALUES"
        SRC_LIST="$CONST_LIST"
    elif [ -d "$(dirname "$BIN")/Contigua.build" ]; then
        # Native SwiftPM build layout (Swift 6.3 / Xcode 26): const-values live
        # under <bin-path>/Contigua.build alongside the object files.
        find "$(dirname "$BIN")/Contigua.build" -name "*.swiftconstvalues" > "$CONST_VALUES"
        CONST_SOURCES="$(mktemp -t contigua-sources)"
        find "$PWD/Sources/Contigua" -name "*.swift" | sort > "$CONST_SOURCES"
        SRC_LIST="$CONST_SOURCES"
    else
        SRC_LIST=""
    fi
    if [ -n "$SRC_LIST" ] && [ -s "$CONST_VALUES" ]; then
        "$APPINTENTS_TOOL" \
            --toolchain-dir "$APPINTENTS_TOOLCHAIN" \
            --module-name Contigua \
            --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
            --xcode-version "$(xcodebuild -version | tail -1)" \
            --platform-family macOS \
            --deployment-target 26.0 \
            --bundle-identifier app.contigua.mac \
            --output "$APP/Contents/Resources" \
            --target-triple "$(uname -m)-apple-macos26.0" \
            --binary-file "$APP/Contents/MacOS/Contigua" \
            --source-file-list "$SRC_LIST" \
            --swift-const-vals-list "$CONST_VALUES" \
            --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization
    else
        echo "bundle.sh: warning: no Release swiftconstvalues under .build; App Intents metadata not extracted" >&2
    fi
    rm -f "$CONST_VALUES" ${CONST_SOURCES:+"$CONST_SOURCES"}
    trap - EXIT
fi

# Share extension: swiftc, because SwiftPM cannot link an app extension's entry point.
APPEX="$APP/Contents/PlugIns/Share.appex"
mkdir -p "$APPEX/Contents/MacOS"
swiftc -O -application-extension -module-name Share -target "$(uname -m)-apple-macos26.0" \
    -swift-version 5 Extensions/Share/ShareViewController.swift Sources/ContiguaWindowHost/LinkShare.swift \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$APPEX/Contents/MacOS/Share"
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>Share</string>
	<key>CFBundleIdentifier</key>
	<string>$SHARE_ID</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>$SHARE_TITLE</string>
	<key>CFBundleDisplayName</key>
	<string>$SHARE_TITLE</string>
	<key>CFBundlePackageType</key>
	<string>XPC!</string>
	<key>CFBundleShortVersionString</key>
	<string>$APP_VERSION</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>26.0</string>
	<key>NSExtension</key>
	<dict>
		<key>NSExtensionPointIdentifier</key>
		<string>com.apple.share-services</string>
		<key>NSExtensionPrincipalClass</key>
		<string>ShareViewController</string>
		<key>NSExtensionAttributes</key>
		<dict>
			<key>NSExtensionActivationRule</key>
			<dict>
				<key>NSExtensionActivationSupportsWebURLWithMaxCount</key>
				<integer>1</integer>
				<key>NSExtensionActivationSupportsText</key>
				<true/>
			</dict>
		</dict>
	</dict>
</dict>
</plist>
PLIST
codesign --force --sign "$SIGN_ID" --entitlements Extensions/Share/Share.entitlements "$APPEX"

# The "Contigua" share extension for files (SHARE-30): the picker, and a sandbox
# rule for the app's socket in its profile's folder. The release copy talks to
# the default profile; a variant to the profile of its own name.
SHAREFILE_APPEX="$APP/Contents/PlugIns/ShareFile.appex"
SHAREFILE_ENTITLEMENTS="build/ShareFile-$VARIANT.entitlements"
mkdir -p "$SHAREFILE_APPEX/Contents/MacOS" build
swiftc -O -application-extension -parse-as-library -module-name ShareFile -target "$(uname -m)-apple-macos26.0" \
    -swift-version 5 Extensions/ShareFile/ShareFileViewController.swift Sources/ContiguaCore/ShareSheetWire.swift \
    Sources/Contigua/ShareSheetMachine.swift Sources/Contigua/SoftEdge.swift Sources/Contigua/ShareSheetView.swift \
    -Xlinker -e -Xlinker _NSExtensionMain -o "$SHAREFILE_APPEX/Contents/MacOS/ShareFile"
sed -e "s/__SHARE_FOLDER__/$SHARE_FOLDER/" Extensions/ShareFile/ShareFile.entitlements > "$SHAREFILE_ENTITLEMENTS"
sed -e "s/__SHAREFILE_ID__/$SHAREFILE_ID/" -e "s/__SHAREFILE_TITLE__/$SHAREFILE_TITLE/" \
    -e "s/__SHARE_FOLDER__/$SHARE_FOLDER/" Extensions/ShareFile/Info.plist > "$SHAREFILE_APPEX/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$SHAREFILE_APPEX/Contents/Info.plist"
codesign --force --sign "$SIGN_ID" --entitlements "$SHAREFILE_ENTITLEMENTS" "$SHAREFILE_APPEX"

# File Provider extension (docs/design/files.md §1): the same swiftc shape as
# Share, because SwiftPM cannot link an app extension's entry point. It is a
# replicated provider, so it needs an App Group (the app's side is
# FilesBridge.swift) and no portal capability. Opt-in (--with-files) because the
# extension only belongs in the bundle that shows phone files in Finder: a host
# e2e run must not have a File Provider extension to register.
if [ "$WITH_FILES" = 1 ]; then
    # The group is per bundle: production keeps the plain id, every test copy
    # its own, so one copy's domain and socket never meet another's.
    /usr/libexec/PlistBuddy -c "Add :PDFilesGroup string $FILES_GROUP" "$APP/Contents/Info.plist"
    FILES_ENTITLEMENTS="build/Files-$VARIANT.entitlements"
    APP_ENTITLEMENTS="build/ContiguaFiles-$VARIANT.entitlements"
    sed -e "s/__FILES_GROUP__/$FILES_GROUP/" Extensions/Files/Files.entitlements > "$FILES_ENTITLEMENTS"
    sed -e "s/__FILES_GROUP__/$FILES_GROUP/" Extensions/Files/ContiguaFiles.entitlements > "$APP_ENTITLEMENTS"
    FILES_APPEX="$APP/Contents/PlugIns/Files.appex"
    mkdir -p "$FILES_APPEX/Contents/MacOS"
    swiftc -O -application-extension -module-name Files -target "$(uname -m)-apple-macos26.0" \
        -swift-version 5 Extensions/Files/Files.swift Sources/Contigua/FilesCore.swift \
        Sources/Contigua/FilesChanges.swift Sources/Contigua/FilesThumbPolicy.swift \
        Sources/Contigua/FilesThumbScheduler.swift Sources/Contigua/FilesPageCache.swift \
        -Xlinker -e -Xlinker _NSExtensionMain -o "$FILES_APPEX/Contents/MacOS/Files"
    sed -e "s/__FILES_ID__/$FILES_ID/" -e "s/__FILES_TITLE__/$FILES_TITLE/" \
        -e "s/__FILES_GROUP__/$FILES_GROUP/" \
        Extensions/Files/Info.plist > "$FILES_APPEX/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$FILES_APPEX/Contents/Info.plist"
    codesign --force --sign "$SIGN_ID" --entitlements "$FILES_ENTITLEMENTS" "$FILES_APPEX"
fi

# Control Center extension (docs/design/controls.md): the same swiftc shape as
# Share. It is a widget extension, so it has its own @main (WidgetBundle) and is
# compiled as a library entry point; ControlsCore.swift is shared with the app.
# Opt-in (--with-controls) because a host e2e run must have no control extension
# to register, and the brief forbids registering one on this Mac.
if [ "$WITH_CONTROLS" = 1 ]; then
    case "$APP" in /*) CONTROLS_APPEX="$APP/Contents/PlugIns/Controls.appex" ;; *) CONTROLS_APPEX="$PWD/$APP/Contents/PlugIns/Controls.appex" ;; esac
    mkdir -p "$CONTROLS_APPEX/Contents/MacOS" "$CONTROLS_APPEX/Contents/Resources"
    # Compile to objects first so the const-values files exist: the extension's
    # control actions are App Intents, and the system learns them only from
    # Resources/Metadata.appintents (the same processor the app uses).
    CONTROLS_SRC=("$PWD/Extensions/Controls/Controls.swift" "$PWD/Sources/ContiguaCore/ControlsCore.swift")
    CONTROLS_OBJ="$(mktemp -d -t contigua-controls)"
    (
        cd "$CONTROLS_OBJ"
        swiftc -c -O -parse-as-library -application-extension -module-name Controls \
            -target "$(uname -m)-apple-macos26.0" -swift-version 5 \
            ${CONST_GATHER_FLAGS[@]+"${CONST_GATHER_FLAGS[@]}"} \
            ${CONTROLS_SRC[@]+"${CONTROLS_SRC[@]}"}
        swiftc -O -o "$CONTROLS_APPEX/Contents/MacOS/Controls" *.o
    )
    if [ -x "$APPINTENTS_TOOL" ]; then
        printf '%s\n' "${CONTROLS_SRC[@]}" > "$CONTROLS_OBJ/sources.txt"
        find "$CONTROLS_OBJ" -maxdepth 1 -name "*.swiftconstvalues" > "$CONTROLS_OBJ/const.txt"
        "$APPINTENTS_TOOL" \
            --toolchain-dir "$APPINTENTS_TOOLCHAIN" \
            --module-name Controls \
            --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
            --xcode-version "$(xcodebuild -version | tail -1)" \
            --platform-family macOS \
            --deployment-target 26.0 \
            --bundle-identifier "$CONTROLS_ID" \
            --output "$CONTROLS_APPEX/Contents/Resources" \
            --target-triple "$(uname -m)-apple-macos26.0" \
            --binary-file "$CONTROLS_APPEX/Contents/MacOS/Controls" \
            --source-file-list "$CONTROLS_OBJ/sources.txt" \
            --swift-const-vals-list "$CONTROLS_OBJ/const.txt" \
            --compile-time-extraction --deployment-aware-processing --no-app-shortcuts-localization
    else
        echo "bundle.sh: warning: no appintentsmetadataprocessor; the controls extension carries no action metadata" >&2
    fi
    rm -rf "$CONTROLS_OBJ"
    sed -e "s/__CONTROLS_ID__/$CONTROLS_ID/" -e "s/__CONTROLS_TITLE__/$CONTROLS_TITLE/" \
        Extensions/Controls/Info.plist > "$CONTROLS_APPEX/Contents/Info.plist"
    plutil -replace CFBundleShortVersionString -string "$APP_VERSION" "$CONTROLS_APPEX/Contents/Info.plist"
    codesign --force --sign "$SIGN_ID" --entitlements Extensions/Controls/Controls.entitlements "$CONTROLS_APPEX"
fi

# Dock app executable (docs/design/dock.md, docs/design/window-host.md §"The
# split"): a thin launcher that `dlopen`s ContiguaWindowHost from the host's
# Contents/Frameworks and calls its one entry. It holds no logic, so its bytes
# rarely change; compiling it alone also keeps AppKit out of the 35 KB stub.
swiftc -O -module-name ContiguaShim -target "$(uname -m)-apple-macos26.0" -swift-version 5 \
    Shim/main.swift -o "$APP/Contents/MacOS/ContiguaShim"

# MCP stdio shim (docs/design/mcp.md): MCP clients launch this, and it relays to
# the app's private socket. It is signed before the bundle so signing the app
# seals its nested code.
mkdir -p "$APP/Contents/Helpers"
swiftc -O -module-name ContiguaMCP -target "$(uname -m)-apple-macos26.0" -swift-version 5 \
    Shim/mcp.swift -o "$APP/Contents/Helpers/contigua-mcp"
codesign --force --sign "$SIGN_ID" "$APP/Contents/Helpers/contigua-mcp"
# The stream-window library is nested code too: signed before the bundle. No
# hardened runtime, like the shims that will load it (window-host.md §"Spike results").
codesign --force --sign "$SIGN_ID" "$HOST_LIB"

if [ "$WITH_CONTROLS" = 1 ]; then
    # The app carries the App Group the controls extension shares with it (an
    # unsandboxed app may hold an app group, docs/design/files.md §1).
    codesign --force --sign "$SIGN_ID" --entitlements Extensions/Controls/ContiguaControls.entitlements "$APP"
elif [ "$WITH_FILES" = 1 ]; then
    # The app carries the App Group the Files extension shares with it (an
    # unsandboxed app may hold an app group, docs/design/files.md §1).
    codesign --force --sign "$SIGN_ID" --entitlements "$APP_ENTITLEMENTS" "$APP"
else
    codesign --force --sign "$SIGN_ID" "$APP"
fi
echo "built $APP"
