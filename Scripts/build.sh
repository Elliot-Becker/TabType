#!/bin/bash
# TabType build helper.
#   ./Scripts/build.sh eval     — build the tabtype-eval quality harness (release)
#   ./Scripts/build.sh install  — build and replace /Applications/TabType.app
#   ./Scripts/build.sh app      — build TabType and bundle TabType.app into dist/
#
# The app is built with xcodebuild (asset catalog); tabtype-eval needs only
# `swift build`. llama.cpp ships its Metal kernels embedded in its framework.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
CONFIG="${CONFIG:-Debug}"
DERIVED="$ROOT/.build-xcode"
PRODUCTS="$DERIVED/Build/Products/$CONFIG"
INSTALL_APP=/Applications/TabType.app
BUNDLE_ID=app.tabtype.TabType
STAGING=
INSTALL_STAGE=
PREVIOUS_APP=
INSTALL_REQUIREMENT=
ORIGINAL_FILE_ID=
RESTART_APP=
REPLACEMENT_MOVED=0

fail() { printf '%s\n' "$*" >&2; exit 1; }

bundle_id() { plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist"; }

mac_install_action() {
    xcrun swift - "$@" <<'SWIFT'
import AppKit
import Foundation

let path = CommandLine.arguments[2]
if CommandLine.arguments[1] == "trash" {
    try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
} else {
    let running = NSRunningApplication.runningApplications(withBundleIdentifier: "app.tabtype.TabType").filter {
        $0.bundleURL?.standardizedFileURL.path == path && !$0.isTerminated
    }
    for app in running {
        guard app.terminate() else { exit(1) }
    }
    let deadline = Date().addingTimeInterval(8)
    while running.contains(where: { !$0.isTerminated }) && Date() < deadline {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    guard !running.contains(where: { !$0.isTerminated }) else { exit(1) }
    if !running.isEmpty { print("restart") }
}
SWIFT
}

cleanup() {
    local status=$?
    local restored=1
    if [[ "$status" != 0 && -n "$INSTALL_STAGE" ]]; then
        if [[ "$REPLACEMENT_MOVED" == 1 ]]; then
            mv "$INSTALL_APP" "$INSTALL_STAGE/Failed.app" || restored=0
        fi
        if [[ -d "$PREVIOUS_APP" ]]; then
            if [[ "$restored" == 1 && ! -e "$INSTALL_APP" && ! -L "$INSTALL_APP" ]] &&
                mv "$PREVIOUS_APP" "$INSTALL_APP"; then
                echo "Restored $INSTALL_APP." >&2
            else
                restored=0
                echo "Restore could not complete. The previous app is at $PREVIOUS_APP." >&2
            fi
        elif [[ "$restored" == 0 ]]; then
            echo "Could not remove the failed replacement at $INSTALL_APP." >&2
        fi
    fi
    if [[ -n "$INSTALL_STAGE" && "$restored" == 1 ]]; then rm -rf "$INSTALL_STAGE" || true; fi
    if [[ -n "$STAGING" ]]; then rm -rf "$STAGING" || true; fi
    if [[ "$RESTART_APP" == restart && "$restored" == 1 && -d "$INSTALL_APP" ]]; then
        open "$INSTALL_APP" || echo "Open $INSTALL_APP to relaunch TabType." >&2
    fi
    return "$status"
}

prepare_install() {
    local install_stage="${INSTALL_APP%/*}/.tabtype-install"
    mkdir "$install_stage" || fail "Cannot reserve $install_stage. Check for an active install or a preserved backup there."
    INSTALL_STAGE="$install_stage"
    PREVIOUS_APP="$INSTALL_STAGE/Previous.app"

    if [[ ! -e "$INSTALL_APP" && ! -L "$INSTALL_APP" ]]; then return; fi
    [[ -d "$INSTALL_APP" && ! -L "$INSTALL_APP" && "$(bundle_id "$INSTALL_APP")" == "$BUNDLE_ID" ]] ||
        fail "Expected a TabType app bundle at $INSTALL_APP."
    ORIGINAL_FILE_ID="$(stat -f '%d:%i' "$INSTALL_APP")"

    local signature leaf_hash
    if ! signature="$(LC_ALL=C codesign --display --verbose=4 "$INSTALL_APP" 2>&1)"; then
        [[ "$signature" == *"code object is not signed at all"* ]] || fail "Could not read the installed app signature."
        return
    fi
    grep -Fxq "Identifier=$BUNDLE_ID" <<< "$signature" || fail "The installed app signature identifies a different application."
    # An ad-hoc signature is tied to its build hash, so only a stable signer has a reusable requirement.
    if grep -Fxq 'Signature=adhoc' <<< "$signature"; then return; fi
    INSTALL_REQUIREMENT="$(codesign --display -r- "$INSTALL_APP" 2>&1 | sed -n 's/^designated => //p')"
    [[ -n "$INSTALL_REQUIREMENT" ]] || fail "Could not read the installed app's designated requirement."
    [[ "$IDENTITY" != - ]] || fail "Use a stable signing identity to upgrade the installed TabType."

    if [[ -z "${SIGN_IDENTITY:-}" ]]; then
        codesign --display --extract-certificates="$STAGING/installed-cert" "$INSTALL_APP" 2>/dev/null ||
            fail "Could not extract the installed signing certificate. Set SIGN_IDENTITY to a matching Keychain identity."
        [[ -f "$STAGING/installed-cert0" ]] || fail "No installed signing certificate found. Set SIGN_IDENTITY to a matching Keychain identity."
        leaf_hash="$(shasum -a 1 "$STAGING/installed-cert0" | awk '{print toupper($1)}')"
        IDENTITY="$leaf_hash"
    fi
}

verify_install_bundle() {
    local bundle=$1
    [[ "$(bundle_id "$bundle")" == "$BUNDLE_ID" ]] || fail "The replacement bundle has an unexpected identifier."
    codesign --verify --deep --strict "$bundle"
    if [[ -n "$INSTALL_REQUIREMENT" ]]; then
        codesign --verify --strict -R="$INSTALL_REQUIREMENT" "$bundle" ||
            fail "The replacement does not satisfy the installed TabType signing requirement."
    fi
}

install_bundle() {
    local replacement="$INSTALL_STAGE/TabType.app"
    ditto "$APP" "$replacement"
    verify_install_bundle "$replacement"

    if [[ -n "$ORIGINAL_FILE_ID" ]]; then
        [[ ! -L "$INSTALL_APP" && "$(stat -f '%d:%i' "$INSTALL_APP")" == "$ORIGINAL_FILE_ID" ]] ||
            fail "$INSTALL_APP changed during the build."
        RESTART_APP="$(mac_install_action quit "$INSTALL_APP")" || fail "Close TabType to complete the upgrade."
        mv "$INSTALL_APP" "$PREVIOUS_APP"
    else
        [[ ! -e "$INSTALL_APP" && ! -L "$INSTALL_APP" ]] || fail "$INSTALL_APP appeared during the build."
    fi
    mv "$replacement" "$INSTALL_APP"
    REPLACEMENT_MOVED=1
    verify_install_bundle "$INSTALL_APP"
    if [[ -d "$PREVIOUS_APP" ]]; then
        mac_install_action trash "$PREVIOUS_APP" || fail "Could not move the previous TabType to Trash."
    fi
    echo "Installed: $INSTALL_APP"
    echo "Open: $INSTALL_APP"
}

build_scheme() {
    xcrun xcodebuild -scheme TabType -configuration "$CONFIG" -sdk "$APP_SDK_PATH" \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED" \
        -skipPackagePluginValidation build
}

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
            fail "Unexpected linked SDK or deployment target. Check xcrun vtool -show-build $PRODUCTS/TabType."
        xcrun vtool -set-build-version macos "$minimum" "$APP_SDK_VERSION" \
            -output "$STAGING/TabType-linked" "$binary"
        mv "$STAGING/TabType-linked" "$binary"
        matches_macos_build "$binary" "$minimum" "$APP_SDK_VERSION" ||
            fail "Could not verify the app's linked SDK."
    fi
    echo "TabType executable: macOS $minimum minimum, SDK $APP_SDK_VERSION"
}

cmd="${1:-app}"
if [[ -n "${TABTYPE_FORK_BUILD:-}" && ! "$TABTYPE_FORK_BUILD" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "TABTYPE_FORK_BUILD must contain only letters, digits, dots, underscores or hyphens." >&2
    exit 1
fi
if [[ -n "${TABTYPE_UPDATE_REPO:-}" && ! "$TABTYPE_UPDATE_REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$ ]]; then
    echo "TABTYPE_UPDATE_REPO must be a GitHub owner/name, e.g. Elliot-Becker/TabType." >&2
    exit 1
fi
case "$cmd" in
eval)
    swift build -c release --product tabtype-eval
    echo "Built: $ROOT/.build/release/tabtype-eval"
    ;;
app|install)
    APP_SDK_PATH="$(xcrun --sdk macosx --show-sdk-path)"
    APP_SDK_VERSION="$(xcrun --sdk "$APP_SDK_PATH" --show-sdk-version)"
    if [[ -n "${TABTYPE_UPDATE_REPO:-}" && "${APP_SDK_VERSION%%.*}" -lt 26 ]]; then
        fail "Select Xcode with the macOS 26 SDK or newer to build an in-app update."
    fi
    # Assemble and sign outside Finder-managed project folders. Their metadata
    # can be recreated while signing even after an explicit cleanup.
    STAGING="$(mktemp -d "${TMPDIR:-/tmp}/tabtype-build.XXXXXX")"
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    IDENTITY="${SIGN_IDENTITY:-TabType Dev}"
    if [[ "$cmd" == install ]]; then prepare_install; fi
    SIGNING_IDENTITIES="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    STABLE_SIGNING=0
    if [[ "$IDENTITY" != - ]] && grep -Fq -- "$IDENTITY" <<< "$SIGNING_IDENTITIES"; then
        STABLE_SIGNING=1
    elif [[ "${TABTYPE_REQUIRE_STABLE_SIGNING:-0}" == 1 || -n "$INSTALL_REQUIREMENT" ||
           ( "$cmd" == install && -n "${SIGN_IDENTITY:-}" && "$IDENTITY" != - ) ]]; then
        fail "Signing identity \"$IDENTITY\" is unavailable. Use an available SIGN_IDENTITY that matches the installed app."
    fi

    build_scheme
    APP="$STAGING/TabType.app"
    echo "Bundling $APP …"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

    # Executable
    cp "$PRODUCTS/TabType" "$APP/Contents/MacOS/TabType"

    # llama.cpp (binary XCFramework via TabTypeKit) — embed and point the
    # executable's rpath at Contents/Frameworks.
    mkdir -p "$APP/Contents/Frameworks"
    LLAMA_FW="$(find "$PRODUCTS" -maxdepth 2 -name "llama.framework" -type d | head -1)"
    if [ -n "$LLAMA_FW" ]; then
        cp -R "$LLAMA_FW" "$APP/Contents/Frameworks/"
        install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP/Contents/MacOS/TabType" 2>/dev/null || true
    elif [[ "$cmd" == install ]]; then
        fail "llama.framework not found in build products."
    else
        echo "WARNING: llama.framework not found in build products — the app will not launch." >&2
    fi
    check_app_sdk "$APP/Contents/MacOS/TabType"

    # SwiftPM resource bundles (emoji.json, model catalog, fonts, …). These are
    # found at runtime via `Bundle.module`, whose accessor searches
    # Bundle.main.resourceURL (Contents/Resources) and the .app root — NOT
    # Contents/MacOS. So they go in Contents/Resources.
    find "$PRODUCTS" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

    # Info.plist & Icon
    cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
    # Optional local-fork identity is part of the signed bundle. Official builds
    # keep their existing metadata when this label is absent.
    if [[ -n "${TABTYPE_FORK_BUILD:-}" ]]; then
        REVISION="$(git rev-parse --short=12 HEAD)"
        if ! git diff --quiet HEAD -- Sources Resources Scripts/build.sh; then
            REVISION="$REVISION-modified"
        fi
        /usr/libexec/PlistBuddy -c "Add :TabTypeForkBuild string $TABTYPE_FORK_BUILD" "$APP/Contents/Info.plist"
        /usr/libexec/PlistBuddy -c "Add :TabTypeSourceRevision string $REVISION" "$APP/Contents/Info.plist"
    fi
    # Optional in-app update feed, also part of the signed bundle. Builds with it
    # update from that repository's GitHub releases (see UpdateFeed.swift).
    if [[ -n "${TABTYPE_UPDATE_REPO:-}" ]]; then
        /usr/libexec/PlistBuddy -c "Add :TabTypeUpdateRepo string $TABTYPE_UPDATE_REPO" "$APP/Contents/Info.plist"
    fi
    if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
        cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
    fi

    # Finder metadata copied with resource/framework bundles is not signable.
    # Remove only packaging detritus; preserve quarantine and other protections.
    xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true
    xattr -dr com.apple.ResourceFork "$APP" 2>/dev/null || true
    # On macOS, deleting FinderInfo may leave package flags backing that value.
    # Writing zero clears those flags instead of letting them reappear at verify.
    find "$APP" -type d \( -name '*.app' -o -name '*.bundle' -o -name '*.framework' \) \
        -exec xattr -wx com.apple.FinderInfo 0000000000000000000000000000000000000000000000000000000000000000 {} +
    # Zeroing clears backing flags but creates an attribute that codesign also
    # rejects. Remove that now-empty metadata before signing.
    xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true

    # Code signature. Prefer the stable self-signed "TabType Dev" identity (set up via
    # Scripts/setup-signing.sh) so macOS keeps Accessibility/Screen Recording grants
    # across rebuilds; fall back to ad-hoc if it isn't installed.
    if [[ "$STABLE_SIGNING" == 1 ]]; then
        echo "Signing with \"$IDENTITY\" (stable — permissions persist)."
        codesign --force --deep --sign "$IDENTITY" \
            --options runtime --timestamp \
            --identifier "$BUNDLE_ID" \
            --entitlements "$ROOT/Resources/TabType.entitlements" \
            "$APP"
    else
        echo "Signing ad-hoc (run Scripts/setup-signing.sh to persist permissions)."
        codesign --force --deep --sign - \
            --identifier "$BUNDLE_ID" \
            --entitlements "$ROOT/Resources/TabType.entitlements" \
            "$APP" 2>/dev/null || codesign --force --deep --sign - "$APP"
    fi

    codesign --verify --deep --strict "$APP"
    if [[ "$cmd" == install ]]; then
        install_bundle
        exit 0
    fi
    mkdir -p "$ROOT/dist"
    # Keep a transport artifact whose signature cannot acquire Finder attributes.
    ditto -c -k --sequesterRsrc --keepParent "$APP" "$ROOT/dist/TabType.zip"
    # Fork installs can use only the verified transport artifact. Finder may add
    # metadata to a loose bundle inside a synced workspace after it is copied.
    if [[ "${TABTYPE_ARCHIVE_ONLY:-0}" == "1" ]]; then
        echo "Done: $ROOT/dist/TabType.zip (archive-only; verify after extraction)"
        exit 0
    fi
    rm -rf "$ROOT/dist/TabType.app"
    ditto "$APP" "$ROOT/dist/TabType.app"
    APP="$ROOT/dist/TabType.app"
    codesign --verify --deep --strict "$APP"
    echo "Done: $APP"
    echo "Run:  open \"$APP\"   (or: \"$APP/Contents/MacOS/TabType\" to see logs)"
    ;;
*)
    echo "usage: $0 {eval|install|app}" >&2
    exit 1
    ;;
esac
