#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc TypingQuiet/Core/*.swift core_smoke.swift -o "$tmp/core"
"$tmp/core"
swiftc TypingQuiet/Core/Models.swift TypingQuiet/Services/AmbientBaselineStore.swift \
    TypingQuiet/Services/HistoryStore.swift TypingQuiet/Services/AnalysisReport.swift \
    Tests/StorageSmoke.swift -o "$tmp/storage"
"$tmp/storage"
