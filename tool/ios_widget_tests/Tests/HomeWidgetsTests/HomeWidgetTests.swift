import SwiftUI
import WidgetKit
import XCTest

@testable import HomeWidgets

/// The iOS widgets drawn on the snapshot the Dart engine builds (HSW-008's
/// fixture), as WidgetKit would draw each timeline entry, and the library's
/// chip run as WidgetKit runs its intent (HSW-009). What only SpringBoard
/// decides (where a widget sits, how it looks beside the icons) is a device's.
@MainActor
final class HomeWidgetTests: XCTestCase {
  private func fixture() throws -> HomeWidgetSnapshot {
    var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    while dir.path != "/" {
      let file = dir.appendingPathComponent("test/fixtures/home_widget_snapshot.json")
      if FileManager.default.fileExists(atPath: file.path) {
        return try JSONDecoder().decode(HomeWidgetSnapshot.self, from: Data(contentsOf: file))
      }
      dir.deleteLastPathComponent()
    }
    throw XCTSkip("the snapshot fixture is out of reach of this simulator")
  }

  private func entry(_ snapshot: HomeWidgetSnapshot, pick: String?) -> WidgetEntry {
    WidgetEntry(date: Date(), snapshot: snapshot, icons: [:], pick: pick)
  }

  private func draws<V: View>(_ view: V, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    for size in [CGSize(width: 170, height: 170), CGSize(width: 364, height: 170), CGSize(width: 364, height: 382)] {
      let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
      XCTAssertNotNil(renderer.uiImage, "\(what) draws at \(size)", file: file, line: line)
    }
  }

  private func everyView(_ entry: (String?) -> WidgetEntry) {
    draws(SearchView(entry: entry(nil)), "search")
    draws(SearchView(entry: entry("s-mastodon")), "search in Mastodon")
    draws(LibraryView(entry: entry(nil)), "library")
    draws(LibraryView(entry: entry("w-social")), "library on Social")
    draws(WebspaceView(entry: entry("w-social")), "a webspace folder")
    draws(WebspaceView(entry: entry("w-gone")), "a deleted webspace's tile")
    draws(SiteView(entry: entry("s-mastodon")), "one site")
    draws(SiteView(entry: entry(nil)), "a site never picked")
    draws(UnreadView(entry: entry(nil)), "unread counts")
  }

  func testEveryWidgetDrawsTheSnapshot() throws {
    let s = try fixture()
    everyView { self.entry(s, pick: $0) }
  }

  func testEveryWidgetDrawsBeforeTheAppWritesASnapshot() {
    everyView { self.entry(.empty, pick: $0) }
    draws(SearchView(entry: .placeholder), "the placeholder")
  }

  func testTheLibrarysChipSwitchesItsWebspace() async throws {
    AppGroup.defaults?.removeObject(forKey: AppGroup.libraryWebspaceKey)
    XCTAssertNil(LibraryWidget.pick())
    _ = try await SelectLibraryWebspace(webspaceId: "w-social").perform()
    XCTAssertEqual(LibraryWidget.pick(), "w-social")
    _ = try await SelectLibraryWebspace(webspaceId: "__all_webspace__").perform()
    XCTAssertEqual(LibraryWidget.pick(), "__all_webspace__")
  }
}
