// swift-tools-version:5.9
// The iOS widget extension's code (ios/HomeWidgets) under XCTest on an iOS
// simulator: each file under Sources/HomeWidgets is a link to the one the
// Xcode project compiles, all but the bundle's entry point
// (HomeWidgetsBundle.swift), so the module is the widgets themselves. WidgetKit
// and AppIntents exist only in Apple's SDKs, so this runs on macOS alone.
// Run: tool/ios_widget_tests/run.sh
import PackageDescription

let package = Package(
  name: "HomeWidgetTests",
  platforms: [.iOS(.v17)],
  products: [.library(name: "HomeWidgets", targets: ["HomeWidgets"])],
  targets: [
    .target(name: "HomeWidgets", path: "Sources/HomeWidgets"),
    .testTarget(name: "HomeWidgetsTests", dependencies: ["HomeWidgets"], path: "Tests/HomeWidgetsTests"),
  ]
)
