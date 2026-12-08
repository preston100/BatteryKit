#!/bin/bash
# Builds and runs the charging-policy unit tests. No root needed, nothing is installed.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
cat Tests/PolicyTests.swift > "$OUT/main.swift"
xcrun --sdk macosx swiftc -swift-version 5 Shared/Shared.swift Shared/Policy.swift "$OUT/main.swift" -o "$OUT/tests"
"$OUT/tests"
