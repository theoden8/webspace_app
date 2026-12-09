#!/usr/bin/env bash
# The iOS SDK an App Store upload must be built with (ITMS-90725): from April
# 2027, the iOS 27 SDK or later, which ships in Xcode 27. The SDK is the one of
# the Xcode that builds, so nothing in the project names it; this script owns
# the floor, picks a CI runner's Xcode by it and refuses a built app below it.
#
# Usage: scripts/apple_sdk.sh select          # xcode-select the newest Xcode at the floor
#        scripts/apple_sdk.sh check <app>     # fail when <app> was built below the floor
set -euo pipefail

ios_sdk_floor=27

usage() { echo "usage: apple_sdk.sh select | check <app bundle>" >&2; exit 2; }

# The SDK a built app names in its Info.plist, e.g. iphoneos26.2 -> 26.2.
built_sdk() {
  local plist="$1/Info.plist"
  [ -f "$plist" ] || { echo "::error::no Info.plist in $1" >&2; exit 1; }
  python3 -I -c '
import plistlib, sys
with open(sys.argv[1], "rb") as f:
    print(plistlib.load(f).get("DTSDKName", ""))
' "$plist" | sed -E 's/^[a-z]+//'
}

major() { echo "${1%%.*}"; }

case "${1:-}" in
  check)
    app="${2:-}"; [ -n "$app" ] || usage
    [ -d "$app" ] || { echo "::error::no app bundle at $app" >&2; exit 1; }
    sdk="$(built_sdk "$app")"
    if [ -z "$sdk" ] || [ "$(major "$sdk")" -lt "$ios_sdk_floor" ]; then
      echo "::error::$app was built with the iOS ${sdk:-unknown} SDK; App Store Connect needs iOS $ios_sdk_floor or later (ITMS-90725): build it with Xcode $ios_sdk_floor" >&2
      exit 1
    fi
    echo "OK: $app built with the iOS $sdk SDK (floor $ios_sdk_floor)"
    ;;
  select)
    best=; best_sdk=; best_beta=
    for xcode in /Applications/Xcode*.app; do
      [ -d "$xcode" ] || continue
      sdk="$(DEVELOPER_DIR="$xcode/Contents/Developer" xcrun --sdk iphoneos --show-sdk-version 2>/dev/null)" || continue
      [ "$(major "$sdk")" -ge "$ios_sdk_floor" ] || continue
      case "$xcode" in *[Bb]eta*) beta=1 ;; *) beta=0 ;; esac
      # A release Xcode over a beta; among equals, the newer SDK.
      if [ -z "$best" ] || [ "$beta" -lt "$best_beta" ] || {
           [ "$beta" -eq "$best_beta" ] &&
           [ "$(printf '%s\n%s\n' "$best_sdk" "$sdk" | sort -V | tail -1)" = "$sdk" ]; }; then
        best="$xcode"; best_sdk="$sdk"; best_beta="$beta"
      fi
    done
    if [ -z "$best" ]; then
      echo "::error::no Xcode on this machine has the iOS $ios_sdk_floor SDK (ITMS-90725); installed: $(ls -d /Applications/Xcode*.app 2>/dev/null | xargs -n1 basename | tr '\n' ' ')" >&2
      exit 1
    fi
    [ "$best_beta" -eq 0 ] || echo "::warning::only a beta Xcode has the iOS $ios_sdk_floor SDK here: $best; App Store Connect refuses a beta's build"
    sudo xcode-select -s "$best/Contents/Developer"
    echo "Selected $best (iOS SDK $best_sdk)"
    xcodebuild -version
    ;;
  *) usage ;;
esac
