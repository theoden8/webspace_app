#!/usr/bin/env bash
# Runs tool/ios_widget_tests: the iOS widgets' code under XCTest on an iOS
# simulator. Needs Xcode: skips (0) without xcodebuild locally; under CI=true
# a missing Xcode or simulator fails, so the tier cannot silently stop being
# one.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fail() {
  if [ "${CI:-}" = true ]; then
    echo "::error::ios_widget_tests: $1" >&2
    exit 1
  fi
  echo "ios_widget_tests: $1, skipping"
  exit 0
}
command -v xcodebuild >/dev/null 2>&1 || fail "no xcodebuild on PATH"
udid="$(xcrun simctl list devices available -j \
  | jq -r '[.devices | to_entries[] | select(.key | test("iOS-(1[7-9]|[2-9][0-9])")) | .value[] | select(.name | test("^iPhone"))] | last | .udid // empty')"
[ -n "$udid" ] || fail "no iPhone simulator on iOS 17 or later"
cd "$here"
schemes="$(xcodebuild -list -json | jq -r '(.workspace // .project).schemes[]')"
# SwiftPM names the scheme Package-wide ("<name>-Package") when a package has
# several products, else after the package itself.
scheme="$(grep -- '-Package$' <<<"$schemes" | head -1 || true)"
[ -n "$scheme" ] || scheme="$(grep -x -e 'HomeWidgetTests' -e 'HomeWidgets' <<<"$schemes" | head -1 || true)"
[ -n "$scheme" ] || fail "no scheme in: $schemes"
# WIDGET_PICTURES reaches the tests, which write each face there as a PNG.
TEST_RUNNER_WIDGET_PICTURES="${WIDGET_PICTURES:-}" xcodebuild test \
  -scheme "$scheme" \
  -destination "id=$udid" \
  -derivedDataPath "${TMPDIR:-/tmp}/webspace-ios-widget-tests" \
  CODE_SIGNING_ALLOWED=NO
