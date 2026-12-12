#!/bin/bash
# Opt-in end-to-end test of the in-app update installer, without GitHub.
# Builds tiny certificate-signed TabType.app fixtures and DMGs in a temporary
# folder, signed by two throwaway identities in a disposable keychain, then runs
# UpdateInstallerFixtureTests: an old copy in /tmp updates itself to a newer
# one, and wrong-signer, replayed, mislabelled and wrong-feed images are refused.
# Never touches /Applications, the login keychain or trust settings.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="$(mktemp -d "${TMPDIR:-/tmp/}tabtype-update-install.XXXXXX")"
KEYCHAIN="$FIXTURES/test.keychain-db"
PASSWORD="$(uuidgen)"
cleanup() {
    for mount in "$FIXTURES"/mnt-*; do [[ -d "$mount" ]] && hdiutil detach "$mount" -force >/dev/null 2>&1 || true; done
    security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
    rm -rf "$FIXTURES"
}
trap cleanup EXIT
security create-keychain -p "$PASSWORD" "$KEYCHAIN"
security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
cat > "$FIXTURES/certificate.cnf" <<'EOF'
[req]
distinguished_name=dn
prompt=no
x509_extensions=signing
[dn]
CN=TabType Update Test
[signing]
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=codeSigning
EOF
for identity in a b; do
    openssl req -x509 -newkey rsa:2048 -days 1 -nodes \
        -config "$FIXTURES/certificate.cnf" \
        -keyout "$FIXTURES/$identity.key" -out "$FIXTURES/$identity.crt" >/dev/null 2>&1
    openssl pkcs12 -export -in "$FIXTURES/$identity.crt" -inkey "$FIXTURES/$identity.key" \
        -out "$FIXTURES/$identity.p12" -passout "pass:$PASSWORD" >/dev/null 2>&1
    security import "$FIXTURES/$identity.p12" -k "$KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign >/dev/null
done
security set-key-partition-list -S apple-tool:,apple: -s -k "$PASSWORD" "$KEYCHAIN" >/dev/null
source "$ROOT/Scripts/ci-fixture-keychain.sh"
fingerprint() { openssl x509 -in "$FIXTURES/$1.crt" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d ':'; }

printf 'int main(void) { return 0; }\n' > "$FIXTURES/main.c"
xcrun clang -arch arm64 -mmacosx-version-min=14.0 "$FIXTURES/main.c" -o "$FIXTURES/TabType"

# make_app <name> <signer a|b> <bundle id> <version> <update repo or ->
make_app() {
    local app="$FIXTURES/apps/$1/TabType.app"
    mkdir -p "$app/Contents/MacOS"
    cp "$FIXTURES/TabType" "$app/Contents/MacOS/TabType"
    cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>TabType</string>
<key>CFBundleIdentifier</key><string>$3</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$4</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
    if [[ "$5" != - ]]; then
        /usr/libexec/PlistBuddy -c "Add :TabTypeUpdateRepo string $5" "$app/Contents/Info.plist"
    fi
    codesign --force --timestamp=none --keychain "$KEYCHAIN" --sign "$(fingerprint "$2")" \
        --identifier "$3" "$app" >/dev/null
    codesign --verify --strict "$app"
}

make_dmg() {
    ln -s /Applications "$FIXTURES/apps/$1/Applications"
    hdiutil create -quiet -volname "TabType" -srcfolder "$FIXTURES/apps/$1" -ov -format UDZO "$FIXTURES/$1.dmg"
}

REPO=Elliot-Becker/TabType
make_app installed a app.tabtype.TabType 2.2.0 "$REPO"
make_app redesign a app.tabtype.TabType.redesigntest 2.2.0 "$REPO"
for spec in "genuine a 2.3.0 $REPO" "other-signer b 2.3.0 $REPO" "older a 2.1.0 $REPO" \
            "other-feed a 2.3.0 someone/TabType" "upstream-feed a 2.3.0 -"; do
    set -- $spec
    make_app "$1" "$2" app.tabtype.TabType "$3" "$4"
    make_dmg "$1"
done

cd "$ROOT"
TABTYPE_UPDATE_FIXTURES="$FIXTURES" DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
    swift test --filter UpdateInstallerFixtureTests
