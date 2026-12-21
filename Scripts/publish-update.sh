#!/bin/bash
# Build a TabType update that installed copies can pick up in-app.
#   ./Scripts/publish-update.sh <version>        e.g. ./Scripts/publish-update.sh 2.3.0
#
# Package-only helper used by release_update.py on the signing Mac. It
# can also be run by itself. /Applications/TabType.app must carry the
# signing certificate your users already have. It:
#   1. refuses ad-hoc signing and any certificate other than the installed app's,
#   2. bumps the version, builds with that certificate and bakes in the update
#      feed (TABTYPE_UPDATE_REPO, default Elliot-Becker/TabType),
#   3. packages dist/TabType-<version>.dmg, mounts it and checks the app inside
#      with the same rule the in-app updater uses,
#   4. writes dist/release-notes-<version>.md with the "**SHA-256**" line, and
#   5. PRINTS the `gh release create` command. It never publishes anything.
set -euo pipefail

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]{1,6}(\.[0-9]{1,6}){1,3}$ ]] || { echo "usage: $0 <version>   (e.g. 2.3.0)" >&2; exit 1; }
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
REPO="${TABTYPE_UPDATE_REPO:-Elliot-Becker/TabType}"
[[ "$REPO" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9._-]{1,100}$ ]] || { echo "Bad TABTYPE_UPDATE_REPO: $REPO" >&2; exit 1; }
INSTALLED="${TABTYPE_REFERENCE_APP:-/Applications/TabType.app}"
BUNDLE_ID=app.tabtype.TabType
PLIST="$ROOT/Resources/Info.plist"
ZIP="$ROOT/dist/TabType.zip"
DMG="$ROOT/dist/TabType-$VERSION.dmg"
NOTES="$ROOT/dist/release-notes-$VERSION.md"
WORK="$(mktemp -d "${TMPDIR:-/tmp/}tabtype-publish.XXXXXX")"
MOUNT="$WORK/mount"
MOUNTED=0
cleanup() { [[ "$MOUNTED" == 1 ]] && hdiutil detach "$MOUNT" -force >/dev/null 2>&1; rm -rf "$WORK"; }
trap cleanup EXIT
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

# 1) The certificate users already trust: the installed app's leaf.
[[ -d "$INSTALLED" ]] || fail "$INSTALLED not found. Set TABTYPE_REFERENCE_APP to a copy your users run."
SIG="$(LC_ALL=C codesign -dvv "$INSTALLED" 2>&1)" || fail "Can't read the signature of $INSTALLED."
grep -q 'Signature=adhoc' <<< "$SIG" && fail "$INSTALLED is ad-hoc signed; it can't authorize updates."
grep -Fxq "Identifier=$BUNDLE_ID" <<< "$SIG" || fail "$INSTALLED is not $BUNDLE_ID."
codesign --display --extract-certificates="$WORK/cert" "$INSTALLED" 2>/dev/null
[[ -f "$WORK/cert0" ]] || fail "No signing certificate in $INSTALLED."
LEAF="$(shasum -a 1 "$WORK/cert0" | awk '{print toupper($1)}')"
EXPIRES="$(openssl x509 -inform der -in "$WORK/cert0" -noout -enddate | cut -d= -f2)"
security find-identity -v -p codesigning | grep -Fq "$LEAF" ||
    fail "The certificate that signed $INSTALLED ($LEAF) isn't in your keychain. A different one would break updates."
INSTALLED_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$INSTALLED/Contents/Info.plist")"
REQUIREMENT="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$LEAF\""
echo "Signing certificate: $LEAF (expires $EXPIRES)"
echo "Update feed:         $REPO"
echo "Installed version:   $INSTALLED_VERSION -> $VERSION"

newer() { # newer A B: is version A strictly greater than B?
    local IFS=.; local -a a=($1) b=($2); local i
    for ((i = 0; i < 4; i++)); do
        (( ${a[i]:-0} > ${b[i]:-0} )) && return 0
        (( ${a[i]:-0} < ${b[i]:-0} )) && return 1
    done
    return 1
}
newer "$VERSION" "$INSTALLED_VERSION" || fail "$VERSION is not newer than the installed $INSTALLED_VERSION."
# Build exactly what will be tagged: only the version bump below may differ.
git diff --quiet HEAD -- Sources Resources Scripts Package.swift Package.resolved ||
    fail "Commit your changes first, so the release tag matches what was built."

# 2) A release branch can already carry the exact version and build tested in CI.
SOURCE_VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$PLIST")"
if [[ "$SOURCE_VERSION" != "$VERSION" ]]; then
    newer "$VERSION" "$SOURCE_VERSION" || fail "$VERSION is older than the source version $SOURCE_VERSION."
    CURRENT_BUILD="$(plutil -extract CFBundleVersion raw -o - "$PLIST")"
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
    plutil -replace CFBundleVersion -string "$(( CURRENT_BUILD + 1 ))" "$PLIST"
fi
CONFIG=Release SIGN_IDENTITY="$LEAF" TABTYPE_REQUIRE_STABLE_SIGNING=1 TABTYPE_UPDATE_REPO="$REPO" \
    TABTYPE_ARCHIVE_ONLY=1 ./Scripts/build.sh app
# A loose bundle in a synced folder can pick up Finder attributes that break its
# signature, so unpack the transport archive into the private work folder.
ditto -x -k "$ZIP" "$WORK/app"
APP="$WORK/app/TabType.app"

# check_app <app>: the in-app updater's own acceptance rules.
check_app() {
    codesign --verify --deep --strict --all-architectures -R="$REQUIREMENT" "$1" || fail "$1 doesn't match the installed signing certificate."
    local info="$1/Contents/Info.plist"
    [[ "$(plutil -extract CFBundleIdentifier raw -o - "$info")" == "$BUNDLE_ID" ]] || fail "$1: wrong bundle id."
    [[ "$(plutil -extract CFBundleShortVersionString raw -o - "$info")" == "$VERSION" ]] || fail "$1: wrong version."
    [[ "$(plutil -extract CFBundleVersion raw -o - "$info")" == "$(plutil -extract CFBundleVersion raw -o - "$PLIST")" ]] || fail "$1: wrong build."
    [[ "$(plutil -extract TabTypeUpdateRepo raw -o - "$info" 2>/dev/null)" == "$REPO" ]] || fail "$1: missing update feed."
}
check_app "$APP"

# 3) Disk image, then check what users will actually download.
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/TabType.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "TabType $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
hdiutil verify "$DMG"
hdiutil attach "$DMG" -nobrowse -readonly -noautoopen -mountpoint "$MOUNT" >/dev/null
MOUNTED=1
check_app "$MOUNT/TabType.app"
hdiutil detach "$MOUNT" >/dev/null
MOUNTED=0

SIZE="$(stat -f %z "$DMG")"
(( SIZE <= 300 * 1024 * 1024 )) || fail "The DMG is over the updater's 300 MB limit."
SHA="$(shasum -a 256 "$DMG" | awk '{print $1}')"

# 4) Release notes with the checksum line the updater reads.
python3 -B - "$VERSION" "$SHA" "$NOTES" <<'PYTHON'
import sys
from pathlib import Path
from Scripts.release_update import release_notes

version, sha, output = sys.argv[1:]
notes = Path(f"docs/releases/{version}.md")
Path(output).write_text(release_notes(notes.read_text() if notes.is_file() else f"TabType {version}", sha))
PYTHON
[[ "$(grep -Eo 'SHA-256\**[[:space:]]*`[0-9a-fA-F]{64}`' "$NOTES" | wc -l | tr -d ' ')" == 1 ]] ||
    fail "Release notes must contain exactly one checksum line."

# The automated publisher verifies this output before it creates a draft.
if [[ "${TABTYPE_AUTOMATED_RELEASE:-}" == 1 ]]; then
    echo "Verified $DMG ($SIZE bytes) with SHA-256 $SHA"
    exit 0
fi

# 5) Print, don't publish.
cat <<EOF

Built and verified:
  $DMG ($SIZE bytes)
  SHA-256 $SHA
  Notes   $NOTES

Nothing has been published. If the version changed, commit Resources/Info.plist
and push before creating the draft. The tag must match the build.
  gh release create v$VERSION "$DMG" --repo $REPO --target "\$(git rev-parse HEAD)" \\
      --title "TabType $VERSION" --notes-file "$NOTES" --draft

Check the draft on GitHub, then make it visible to the updater (drafts and
pre-releases are ignored):

  gh release edit v$VERSION --repo $REPO --draft=false

Signing certificate expires $EXPIRES. Plan a manual reinstall before then:
a renewed certificate is a different certificate, and installed copies will
refuse updates signed with it.
EOF
