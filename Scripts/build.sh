#!/bin/bash
# TabType build helper.
#   ./Scripts/build.sh eval     — build the tabtype-eval quality harness (release)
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

build_scheme() {
    xcrun xcodebuild -scheme TabType -configuration "$CONFIG" \
        -destination 'platform=macOS' \
        -derivedDataPath "$DERIVED" \
        -skipPackagePluginValidation build
}

cmd="${1:-app}"
if [[ -n "${TABTYPE_FORK_BUILD:-}" && ! "$TABTYPE_FORK_BUILD" =~ ^[A-Za-z0-9._-]+$ ]]; then
    echo "TABTYPE_FORK_BUILD must contain only letters, digits, dots, underscores or hyphens." >&2
    exit 1
fi
case "$cmd" in
eval)
    swift build -c release --product tabtype-eval
    echo "Built: $ROOT/.build/release/tabtype-eval"
    ;;
app)
    build_scheme

    # Assemble and sign outside Finder-managed project folders. Their metadata
    # can be recreated while signing even after an explicit cleanup.
    STAGING="$(mktemp -d "${TMPDIR:-/tmp}/tabtype-build.XXXXXX")"
    trap 'rm -rf "$STAGING"' EXIT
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
    else
        echo "WARNING: llama.framework not found in build products — the app will not launch." >&2
    fi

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
    IDENTITY="${SIGN_IDENTITY:-TabType Dev}"
    if [[ "$IDENTITY" != "-" ]] && security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
        echo "Signing with \"$IDENTITY\" (stable — permissions persist)."
        codesign --force --deep --sign "$IDENTITY" \
            --options runtime --timestamp \
            --identifier app.tabtype.TabType \
            --entitlements "$ROOT/Resources/TabType.entitlements" \
            "$APP"
    else
        if [[ "${TABTYPE_REQUIRE_STABLE_SIGNING:-0}" == "1" ]]; then
            echo "A stable signing identity is required for this build. No ad-hoc fallback was used." >&2
            exit 1
        fi
        echo "Signing ad-hoc (run Scripts/setup-signing.sh to persist permissions)."
        codesign --force --deep --sign - \
            --identifier app.tabtype.TabType \
            --entitlements "$ROOT/Resources/TabType.entitlements" \
            "$APP" 2>/dev/null || codesign --force --deep --sign - "$APP"
    fi

    codesign --verify --deep --strict "$APP"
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
    echo "usage: $0 {eval|app}" >&2
    exit 1
    ;;
esac
