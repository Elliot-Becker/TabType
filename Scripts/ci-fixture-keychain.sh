#!/bin/bash
# Sourced only by the disposable signing tests on a GitHub-hosted Mac.
# Keep all existing search paths. Deleting the test keychain on exit removes
# its path. Neither the app's signing key nor a trust change is needed.
if [[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted ]]; then
    paths=()
    while IFS= read -r entry; do
        if [[ -n "$entry" && "$entry" != "$KEYCHAIN" ]]; then
            paths+=("$entry")
        fi
    done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//;s/"[[:space:]]*$//')
    security list-keychains -d user -s "$KEYCHAIN" "${paths[@]}"
    security unlock-keychain -p "$PASSWORD" "$KEYCHAIN"
    echo "Test identities in the temporary keychain"
    security find-identity -p codesigning "$KEYCHAIN" | grep -E 'identities found|identities? matching|valid identities' || true
fi
