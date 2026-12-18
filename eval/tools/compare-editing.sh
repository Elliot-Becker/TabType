#!/usr/bin/env bash
# Use the same fictional cases and scoring code on both source trees.
set -euo pipefail
cd "$(dirname "$0")/../.."
baseline=a22fa7e92701bf47e91110e425bb58fc484b3974
work="$(mktemp -d "${TMPDIR:-/tmp}/tabtype-editing.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
git archive "$baseline" Sources/TabTypeKit/Personalization \
    Sources/TabTypeKit/Context/SecretSanitizer.swift \
    Sources/TabTypeKit/Session/SuggestionSession.swift \
    Sources/TabType/UI/FloatingPlacement.swift | tar -x -C "$work"

replay() {
    local source="$1" kit="$1/TabTypeKit"
    shift
    swiftc -O "$kit"/Personalization/*.swift "$kit"/Context/SecretSanitizer.swift \
        eval/tools/scoped-history.swift -o "$work/history"
    "$work/history"
    swiftc -O "$@" "$kit"/Session/SuggestionSession.swift eval/tools/correction-replay.swift \
        -o "$work/correction"
    "$work/correction"
    swiftc -O "$@" "$source"/TabType/UI/FloatingPlacement.swift eval/tools/preview-replay.swift \
        -o "$work/preview"
    "$work/preview"
}

echo "TabType 2.3.1 ($baseline)"
replay "$work/Sources" -D TABTYPE_231
echo "Current checkout"
replay Sources
