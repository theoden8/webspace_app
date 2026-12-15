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

  /// WidgetKit sets the family itself, so the folders are drawn as the
  /// medium and large faces draw them, and the rest as one cell.
  private func everyView(_ entry: (String?) -> WidgetEntry) {
    draws(WebspaceView(entry: entry("w-social")), "Social in one cell")
    draws(WebspaceView(entry: entry("w-gone")), "a deleted webspace in one cell")
    var open = entry(nil)
    let look = Look.of(open.snapshot, scheme: .light)
    for large in [false, true] {
      open.opened = nil
      draws(FoldersView(entry: open, look: look, large: large), "the folders")
      open.opened = "w-social"
      open.search = "s-ddg"
      draws(FoldersView(entry: open, look: look, large: large), "Social open over the folders")
      open.page = 7
      draws(FoldersView(entry: open, look: look, large: large), "a page past the last")
      open.opened = "w-gone"
      draws(FoldersView(entry: open, look: look, large: large), "a deleted webspace left open")
      open.page = 0
    }
  }

  func testEveryWidgetDrawsTheSnapshot() throws {
    let s = try fixture()
    everyView { self.entry(s, pick: $0) }
  }

  func testEveryWidgetDrawsBeforeTheAppWritesASnapshot() {
    everyView { self.entry(.empty, pick: $0) }
    draws(WebspaceView(entry: .placeholder), "the placeholder")
  }

  func testAFolderOpensInPlaceAndCloses() async throws {
    let s = try fixture()
    AppGroup.defaults?.removeObject(forKey: AppGroup.libraryOpenedKey)
    XCTAssertNil(WebspaceWidget.opened())
    _ = try await OpenLibraryFolder(webspaceId: "w-social").perform()
    XCTAssertEqual(WebspaceWidget.opened(), "w-social")
    let social = Set(s.sites(of: s.space("w-social")).map(\.id))
    XCTAssertTrue(social.isSubset(of: Set(WebspaceWidget.shown(s, pick: nil, opened: "w-social", page: 0, large: true).map(\.id))),
                  "an open folder loads its own sites' icons")
    _ = try await CloseLibraryFolder().perform()
    XCTAssertNil(WebspaceWidget.opened())
    let firsts = Set(s.webspaces.flatMap { s.sites(of: $0).prefix(FolderTile.shows) }.map(\.id))
    XCTAssertTrue(firsts.isSubset(of: Set(WebspaceWidget.shown(s, pick: nil, opened: nil, page: 0, large: true).map(\.id))),
                  "the folders load the icons they show")
  }

  func testAPageTurnsAndOpeningAFolderStartsAtItsFirst() async throws {
    _ = try await TurnLibraryPage(page: 2).perform()
    XCTAssertEqual(WebspaceWidget.page(), 2)
    _ = try await TurnLibraryPage(page: -1).perform()
    XCTAssertEqual(WebspaceWidget.page(), 0, "no page before the first")
    _ = try await TurnLibraryPage(page: 1).perform()
    _ = try await OpenLibraryFolder(webspaceId: "w-social").perform()
    XCTAssertEqual(WebspaceWidget.page(), 0)
    _ = try await TurnLibraryPage(page: 1).perform()
    _ = try await CloseLibraryFolder().perform()
    XCTAssertEqual(WebspaceWidget.page(), 0)
  }

  func testAPageIsClampedToWhatThereIs() {
    XCTAssertEqual(Paged(Array(0..<12), page: 0, per: 5).items, [0, 1, 2, 3, 4])
    XCTAssertEqual(Paged(Array(0..<12), page: 2, per: 5).items, [10, 11])
    XCTAssertEqual(Paged(Array(0..<12), page: 9, per: 5).page, 2)
    XCTAssertEqual(Paged([Int](), page: 3, per: 5).pages, 1)
  }
}
