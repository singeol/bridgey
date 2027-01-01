#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
root=$PWD
out="$root/macos/.build/interop"
mkdir -p "$out"

# The CLT-only 27 SDK references SwiftUI macros shipped with full Xcode.
# Prefer its compatible 26 SDK when both are installed. Respect SDKROOT.
if [[ -z "${SDKROOT:-}" && "$(xcode-select -p)" == /Library/Developer/CommandLineTools &&
      -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
    export SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
fi
if [[ -z "${JAVA_HOME:-}" && -x "/Applications/Android Studio.app/Contents/jbr/Contents/Home/bin/java" ]]; then
    export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi

# Compile the same sources under a headless entry point. The helper is
# outside the package, so neither the app nor its DMG contains test code.
sources=()
for file in macos/Sources/BridgeyMac/*.swift; do
    [[ "$file" == */BridgeyApp.swift ]] || sources+=("$file")
done
kem=macos/Sources/CBridgeyKEM
clang -target "$(uname -m)-apple-macosx13.0" -isysroot "${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" \
    -I"$kem/upstream/mlkem" -O2 -c "$kem/BridgeyKEM.c" -o "$out/BridgeyKEM.o"
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx13.0" \
    -I "$kem/include" "$out/BridgeyKEM.o" \
    -sdk "${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" -warnings-as-errors \
    -whole-module-optimization -Onone "${sources[@]}" ci/MacInteropPeer.swift ci/BluetoothFilePeer.swift \
    ci/BluetoothActionPeer.swift -o "$out/mac-peer"

cd android
./gradlew "$@" -Pbridgey.macTestPeer="$out/mac-peer" :app:testDebugUnitTest \
    --tests dev.bridgey.android.MacInteropTest --rerun
