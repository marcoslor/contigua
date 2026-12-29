#!/usr/bin/env bash
# build.sh OUT ABI... : the phone's WebRTC library, OUT/<abi>/libcontigua_rtc.so for each ABI.
#
# Built once per machine: the result is kept in ~/.cache/contigua/webrtc under a hash of everything it is made from, and every
# checkout takes it from there. `host` is an ABI of its own: the same library for this computer's JVM, for the interop test.
# Needs cmake, ninja, git, and the NDK version below in $ANDROID_HOME/ndk (sdkmanager --install "ndk;<version>").
set -euo pipefail

NDK_VERSION=29.0.14206865
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="${1:?usage: build.sh OUT ABI...}"
shift
CACHE="${CONTIGUA_WEBRTC_CACHE:-$HOME/.cache/contigua/webrtc}"
JOBS="${CONTIGUA_WEBRTC_JOBS:-4}"

hash() { if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi | cut -c1-16; }
KEY="$(cat "$HERE/build.sh" "$HERE/versions.txt" "$HERE/rtc.cpp" "$HERE/exports.map" "$HERE/juice-lite.patch" | hash)"

fetch() { # name -> $WORK/name at its pinned commit, submodules at the commits it names
    local name="$1" repo commit
    read -r _ repo commit _ < <(grep "^$name " "$HERE/versions.txt")
    git init -q "$WORK/$name"
    git -C "$WORK/$name" fetch -q --depth 1 "$repo" "$commit"
    git -C "$WORK/$name" -c advice.detachedHead=false checkout -q FETCH_HEAD
    [ "$(git -C "$WORK/$name" rev-parse HEAD)" = "$commit" ] || { echo "webrtc: $name is not $commit" >&2; exit 1; }
    git -C "$WORK/$name" submodule -q update --init --recursive --depth 1
}

sources() {
    [ -n "${WORK:-}" ] && return
    for tool in cmake ninja git; do command -v "$tool" >/dev/null || { echo "webrtc: needs $tool" >&2; exit 1; }; done
    WORK="$(mktemp -d)"
    trap 'rm -rf "$WORK"' EXIT
    fetch mbedtls & local first=$!
    fetch libdatachannel
    git -C "$WORK/libdatachannel/deps/libjuice" apply "$HERE/juice-lite.patch"
    wait "$first"
    python3 "$WORK/mbedtls/scripts/config.py" -f "$WORK/mbedtls/include/mbedtls/mbedtls_config.h" set MBEDTLS_SSL_DTLS_SRTP
}

build() { # abi
    local abi="$1" b="$WORK/$1" ndk cxx flags=(-G Ninja -DCMAKE_BUILD_TYPE=MinSizeRel -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DCMAKE_POSITION_INDEPENDENT_CODE=ON)
    local hide="-ffunction-sections -fdata-sections -fvisibility=hidden -ffile-prefix-map=$WORK=."
    local link=()
    if [ "$abi" = host ]; then
        cxx=(c++ "-I$JAVA_HOME/include" "-I$JAVA_HOME/include/$(uname | tr '[:upper:]' '[:lower:]')")
    else
        ndk="${ANDROID_HOME:-$HOME/Library/Android/sdk}/ndk/$NDK_VERSION"
        [ -d "$ndk" ] || { echo "webrtc: needs NDK $NDK_VERSION: sdkmanager --install \"ndk;$NDK_VERSION\"" >&2; exit 1; }
        flags+=("-DCMAKE_TOOLCHAIN_FILE=$ndk/build/cmake/android.toolchain.cmake" "-DANDROID_ABI=$abi" -DANDROID_PLATFORM=android-34 "-DCMAKE_FIND_ROOT_PATH=$b/inst")
        local triple
        case "$abi" in
            arm64-v8a) triple=aarch64-linux-android34 ;;
            armeabi-v7a) triple=armv7a-linux-androideabi34 ;;
            x86_64) triple=x86_64-linux-android34 ;;
            *) echo "webrtc: no ABI $abi" >&2; exit 1 ;;
        esac
        cxx=("$(echo "$ndk"/toolchains/llvm/prebuilt/*/bin/clang++)" "--target=$triple" -static-libstdc++)
        link=(-Wl,--gc-sections -Wl,--exclude-libs,ALL "-Wl,--version-script=$HERE/exports.map" -Wl,-z,max-page-size=16384 -Wl,--build-id=none -s -landroid)
    fi
    cmake -S "$WORK/mbedtls" -B "$b/mbedtls" "${flags[@]}" "-DCMAKE_C_FLAGS=$hide" -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF "-DCMAKE_INSTALL_PREFIX=$b/inst" >/dev/null
    nice cmake --build "$b/mbedtls" -j"$JOBS" --target install >/dev/null
    cmake -S "$WORK/libdatachannel" -B "$b/rtc" "${flags[@]}" "-DCMAKE_C_FLAGS=$hide" "-DCMAKE_CXX_FLAGS=$hide" -DUSE_MBEDTLS=ON -DNO_MEDIA=ON -DNO_WEBSOCKET=ON \
        -DNO_EXAMPLES=ON -DNO_TESTS=ON -DBUILD_SHARED_LIBS=OFF "-DCMAKE_PREFIX_PATH=$b/inst" "-DMbedTLS_DIR=$b/inst/lib/cmake/MbedTLS" >/dev/null
    nice cmake --build "$b/rtc" -j"$JOBS" >/dev/null
    local libs=()
    while IFS= read -r lib; do libs+=("$lib"); done < <(find "$b/rtc" -name '*.a')
    mkdir -p "$CACHE/$KEY/$abi"
    local name=libcontigua_rtc.so
    [ "$abi" = host ] && [ "$(uname)" = Darwin ] && name=libcontigua_rtc.dylib
    # shellcheck disable=SC2086
    "${cxx[@]}" -std=c++17 -Os -shared -fPIC $hide -DRTC_STATIC "-I$WORK/libdatachannel/include" "$HERE/rtc.cpp" "${libs[@]}" \
        "$b/inst/lib/libmbedtls.a" "$b/inst/lib/libmbedx509.a" "$b/inst/lib/libmbedcrypto.a" "${link[@]+"${link[@]}"}" -o "$CACHE/$KEY/$abi/$name.new"
    mv "$CACHE/$KEY/$abi/$name.new" "$CACHE/$KEY/$abi/$name"
}

for abi in "$@"; do
    if [ -z "$(find "$CACHE/$KEY/$abi" -name 'libcontigua_rtc.*' ! -name '*.new' 2>/dev/null)" ]; then
        sources
        build "$abi"
    fi
    mkdir -p "$OUT/$abi"
    cp "$CACHE/$KEY/$abi/"libcontigua_rtc.* "$OUT/$abi/"
done
