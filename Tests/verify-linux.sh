#!/usr/bin/env bash
set -euo pipefail
ulimit -c 0
cd "$(dirname "$0")/.."
env -i HOME="$HOME" PATH="$PATH" swift test
env -i HOME="$HOME" PATH="$PATH" bash Tests/Interop/run.sh "${1:-../tulis}"
xtool dev build --triple arm64-apple-ios-simulator

sdk=$(swift sdk configure --show-configuration darwin arm64-apple-ios-simulator)
root=$(sed -n 's/^sdkRootPath: //p' <<<"$sdk")
resources=$(sed -n 's/^swiftResourcesPath: //p' <<<"$sdk")
dev=$(dirname "$(dirname "$root")")
swiftc -resource-dir "$resources" -Xfrontend -enable-cross-import-overlays \
    -typecheck -swift-version 6 -target arm64-apple-ios17.0-simulator \
    -sdk "$root" -F "$dev/Library/Frameworks" -I "$dev/usr/lib" \
    -I .build/out/Products/Debug-iphonesimulator Tests/TulisIOSTests/*.swift
echo "Typecheck XCTest simulator lulus. Eksekusi XCTest memerlukan macOS."
xtool dev build --configuration release
git diff --check
