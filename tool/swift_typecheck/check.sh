#!/usr/bin/env bash
# Type-check ios/Runner/TorControllerPlugin.swift, and on Linux the other
# ios/Runner sources both Apple projects compile, without Xcode.
#
# No test tier compiles these: the Dart tiers mock them away and CI builds
# them only on the Apple job. Two compile errors reached a device build
# before this existed. It type-checks
# against hand-transcribed stub modules (stub_*.swift), so it catches wrong
# selectors, wrong argument labels and type errors -- not behaviour, not
# availability (no stub declares any), and nothing a stub gets wrong.
#
# Needs any Swift 5 toolchain. Skips (0) when none is installed.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
here="$root/tool/swift_typecheck"
swiftc="${SWIFTC:-$(command -v swiftc || true)}"
if [ -z "$swiftc" ]; then
  echo "swift_typecheck: no swiftc on PATH, skipping"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

modules="Flutter Tor IPtProxy"
# The macos/Runner stubs are Linux-only. On macOS the real Cocoa, WebKit and
# Network frameworks are present, so stub modules under those names are at
# best ambiguous against them -- and the Xcode build compiles that Runner
# file for real later in the same job, so checking it here buys nothing.
# Elsewhere there is no SDK at all, and this is the only gate it gets.
if [ "$(uname -s)" != "Darwin" ]; then
  # UIKit before Flutter and Network before WebKit: the Flutter stub types
  # its scene protocol in UIKit's terms and the WebKit stub
  # proxyConfigurations in Network's, exactly as the SDK has them.
  modules="UIKit $modules Cocoa FlutterMacOS Network WebKit CoreVideo CoreMedia CoreImage ImageIO ScreenCaptureKit WidgetKit"
fi

for module in $modules; do
  "$swiftc" -emit-module -module-name "$module" -swift-version 5 -I "$work" \
    -emit-module-path "$work/$module.swiftmodule" "$here/stub_$module.swift"
done

# canImport(FlutterMacOS) is false against the stubs, which selects the iOS
# branch; the macOS Runner compiles the same file with the other import.
sed 's/#if canImport(FlutterMacOS)/#if false/' \
  "$root/ios/Runner/TorControllerPlugin.swift" > "$work/plugin.swift"

"$swiftc" -typecheck -swift-version 5 -I "$work" "$work/plugin.swift" \
  "$root/ios/Runner/TorControlParsing.swift"
echo "swift_typecheck: TorControllerPlugin.swift type-checks"

# The sources both Runners share, once per side of their
# canImport(FlutterMacOS) switch. Linux only, for the reason the Cocoa stubs
# are: on macOS the Xcode builds later in the same job compile both sides for
# real. canImport(AppIntents) is false here, so the intents themselves are
# not checked, only what the plugins reach outside them.
if [ "$(uname -s)" != "Darwin" ]; then
  for side in false true; do
    mkdir "$work/$side"
    for name in AppGroup ContentRuleListPlugin ShareHandoff ShareIntentPlugin ShortcutsPlugin SiteEntityResolution WebSpaceAppIntents WebKitBlockReports WebKitBlockedLoads; do
      sed -e "s/#if canImport(FlutterMacOS)/#if $side/" \
        -e "s/#if !canImport(FlutterMacOS)/#if !$side/" \
        "$root/ios/Runner/$name.swift" > "$work/$side/$name.swift"
    done
    # Once as an App Store build compiles them, once as a -direct one
    # (WEBSPACE_DIRECT, CB-023), whose code the other never sees.
    "$swiftc" -typecheck -swift-version 5 -I "$work" \
      "$work/$side"/*.swift "$here/linux_foundation_gaps.swift"
    "$swiftc" -typecheck -swift-version 5 -D WEBSPACE_DIRECT -I "$work" \
      "$work/$side"/*.swift "$here/linux_foundation_gaps.swift"
  done
  echo "swift_typecheck: the shared Runner sources type-check for iOS and macOS, App Store and direct"

  # The iOS home widgets' channel (HSW-001) and the files it shares with the
  # widget extension, which no other tier compiles off an Apple machine.
  "$swiftc" -typecheck -swift-version 5 -I "$work" \
    "$root/ios/Runner/HomeWidgetsPlugin.swift" "$root/ios/Runner/AppGroup.swift" \
    "$root/ios/HomeWidgets/HomeWidgetFiles.swift" "$root/ios/HomeWidgets/HomeWidgetSnapshot.swift" \
    "$here/linux_foundation_gaps.swift"
  echo "swift_typecheck: ios/Runner/HomeWidgetsPlugin.swift type-checks"

  # The macOS screen share (SHARE-018), against stubs of the frameworks it
  # reaches; the Xcode build is the only other place it compiles.
  "$swiftc" -typecheck -swift-version 5 -I "$work" \
    "$root/macos/Runner/ScreenSharePlugin.swift"
  echo "swift_typecheck: macos/Runner/ScreenSharePlugin.swift type-checks"

  # The egress relay's channel (NETIF-003), against the relay's real C
  # header, which the Runner's bridging header names.
  "$swiftc" -typecheck -swift-version 5 -I "$work" \
    -import-objc-header "$root/macos/Runner/Runner-Bridging-Header.h" \
    "$root/macos/Runner/EgressRelayPlugin.swift"
  echo "swift_typecheck: macos/Runner/EgressRelayPlugin.swift type-checks"

  # The Site menu (A11Y-012) names its press by #selector, which needs
  # Objective-C interop: against a stub ObjectiveC module and a Cocoa that
  # re-exports it with AppKit's menus, as the real umbrella does. Its own
  # directory, so the sources above keep linux_foundation_gaps.swift's
  # Selector.
  mkdir "$work/objc"
  "$swiftc" -emit-module -module-name ObjectiveC -swift-version 5 \
    -emit-module-path "$work/objc/ObjectiveC.swiftmodule" "$here/stub_ObjectiveC.swift"
  "$swiftc" -emit-module -module-name Cocoa -swift-version 5 -I "$work/objc" \
    -emit-module-path "$work/objc/Cocoa.swiftmodule" \
    "$here/stub_Cocoa.swift" "$here/stub_AppKit_menus.swift"
  "$swiftc" -typecheck -swift-version 5 -Xfrontend -enable-objc-interop \
    -I "$work/objc" -I "$work" "$root/macos/Runner/ShortcutMenuPlugin.swift"
  echo "swift_typecheck: macos/Runner/ShortcutMenuPlugin.swift type-checks"
fi

