#!/bin/bash
# Only called on the temporary, pre-sign copy built with this SDK.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_SDK_VERSION="${2:?Expected macOS SDK version}"

fail() { printf '%s\n' "$*" >&2; exit 1; }

# AppKit chooses the native window design from the executable's linked SDK.
# Check every slice independently of the minimum supported OS and the test host.
matches_macos_build() {
    xcrun vtool -show-build "$1" | awk -v minimum="$2" -v sdk="$3" '
        $1 == "platform" { platforms++; if ($2 != "MACOS") bad = 1 }
        $1 == "minos"    { minimums++; if ($2 != minimum) bad = 1 }
        $1 == "sdk"      { sdks++; if ($2 != sdk) bad = 1 }
        END { exit !(platforms && platforms == minimums && platforms == sdks && !bad) }
    '
}

check_app_sdk() {
    local binary="$1" minimum
    minimum="$(plutil -extract LSMinimumSystemVersion raw -o - "$ROOT/Resources/Info.plist")"
    if ! matches_macos_build "$binary" "$minimum" "$APP_SDK_VERSION"; then
        # swiftlang/swift-build#1887 can record the deployment target twice.
        # Only repair that exact case on our staged copy, before signing, using
        # the SDK passed to xcodebuild. Never change the deployment target.
        matches_macos_build "$binary" "$minimum" "$minimum" ||
            fail "Unexpected linked SDK or deployment target. Check xcrun vtool -show-build $binary."
        xcrun vtool -set-build-version macos "$minimum" "$APP_SDK_VERSION" \
            -output "$binary.linked" "$binary"
        chmod +x "$binary.linked"
        mv "$binary.linked" "$binary"
        matches_macos_build "$binary" "$minimum" "$APP_SDK_VERSION" ||
            fail "Could not verify the app's linked SDK."
    fi
    echo "TabType executable: macOS $minimum minimum, SDK $APP_SDK_VERSION"
}

check_app_sdk "${1:?Expected staged executable}"
