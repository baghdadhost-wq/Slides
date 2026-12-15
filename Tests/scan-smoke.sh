#!/bin/bash
set -euo pipefail
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sdk=$(xcrun --sdk macosx --show-sdk-path)
arch=$(uname -m)
flags=(-target "$arch-apple-ios17.0-macabi" -sdk "$sdk" -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" -L "$sdk/System/iOSSupport/usr/lib")
zip_source=$(find "$HOME/Library/Developer/Xcode/DerivedData" -type d -path '*/checkouts/ZIPFoundation/Sources/ZIPFoundation' -print -quit)
test -n "$zip_source"
swiftc "${flags[@]}" -parse-as-library -whole-module-optimization -emit-module -emit-module-path "$work/ZIPFoundation.swiftmodule" -module-name ZIPFoundation -emit-object "$zip_source"/*.swift -o "$work/zip.o"
swiftc "${flags[@]}" -I "$work" App/ScanEngine.swift App/ScanStorage.swift Tests/ScanSmoke.swift "$work/zip.o" -o "$work/scan"
"$work/scan"
