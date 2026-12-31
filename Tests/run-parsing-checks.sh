#!/bin/bash
# RFO2: Compile the analytics models in Release mode (no -DDEBUG) and run offline checks.
# Verifies Wrangler CLI fallback symbols are excluded from Release builds. Does not launch WebTickr or call a provider.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/webtickr-parsing-checks.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT

xcrun swiftc -O -parse-as-library -swift-version 6 \
  -framework AppKit -framework SwiftUI -framework Security \
  "$project_dir/Sources/Analytics.swift" "$project_dir/Sources/VisitsModel.swift" \
  "$project_dir/Tests/ParsingChecks.swift" \
  -o "$test_dir/checks-release"

# RFO2: Confirm Release binary contains no local Wrangler CLI fallback symbols or config paths.
if nm "$test_dir/checks-release" | grep -Eiq 'wranglerToken|refreshWrangler'; then
  echo "FAIL: Release binary unexpectedly contains Wrangler CLI fallback symbols." >&2
  exit 1
fi
if strings "$test_dir/checks-release" | grep -Fq 'WebTickrUseLocalWrangler'; then
  echo "FAIL: Release binary unexpectedly references WebTickrUseLocalWrangler." >&2
  exit 1
fi
if strings "$test_dir/checks-release" | grep -Fq '.wrangler/config/default.toml'; then
  echo "FAIL: Release binary unexpectedly references local Wrangler config path." >&2
  exit 1
fi

"$test_dir/checks-release"
echo "PASS: Release compilation excluded Wrangler CLI fallback paths."
