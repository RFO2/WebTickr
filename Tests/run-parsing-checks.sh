#!/bin/bash
# RFO2: Compile the analytics models and run parsing checks. Does not launch WebTickr or call a provider.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/webtickr-parsing-checks.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -parse-as-library -swift-version 6 \
  -framework AppKit -framework SwiftUI -framework Security \
  "$project_dir/Sources/Analytics.swift" "$project_dir/Sources/VisitsModel.swift" \
  "$project_dir/Tests/ParsingChecks.swift" \
  -o "$test_dir/checks"
"$test_dir/checks"
