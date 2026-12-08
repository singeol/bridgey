#!/bin/sh
# Build the unsigned developer prototype with full Xcode on Apple Silicon.
set -eu
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
build=${1:?"Pass a build directory"}
sdk=$(xcrun --sdk driverkit --show-sdk-path)
gen="$build/generated"
bundle="$build/BridgeyEthernet.dext"
mkdir -p "$gen" "$bundle"
xcrun --sdk driverkit iig --def "$source_dir/BridgeyEthernet.iig" \
    --header "$gen/BridgeyEthernet.h" --impl "$gen/BridgeyEthernet.iig.cpp" \
    --deployment-target 24.0 -- -D__IIG=1 -x c++ -std=gnu++17 -isysroot "$sdk" -Wno-deprecated-declarations
# DriverKit 24 supports separate RX and TX pools at interface registration.
compile() {
    xcrun --sdk driverkit clang++ -target arm64e-apple-driverkit24.0 -isysroot "$sdk" \
        -std=gnu++17 -fno-exceptions -fno-rtti -I"$gen" -I"$source_dir" "$@"
}
for unit in BridgeyEthernet RNDISLink; do
    compile -Wall -Wextra -Werror -Wno-deprecated-declarations -c "$source_dir/$unit.cpp" -o "$build/$unit.o"
done
compile -Wno-deprecated-declarations -c "$gen/BridgeyEthernet.iig.cpp" -o "$build/dispatch.o"
compile "$build/BridgeyEthernet.o" "$build/RNDISLink.o" "$build/dispatch.o" \
    -framework DriverKit -framework USBDriverKit -framework NetworkingDriverKit -o "$bundle/BridgeyEthernet"
cp "$source_dir/Info.plist" "$bundle/Info.plist"
plutil -lint "$bundle/Info.plist" "$source_dir/BridgeyEthernet.entitlements"
