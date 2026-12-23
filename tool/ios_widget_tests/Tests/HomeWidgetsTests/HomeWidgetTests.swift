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
    var bar = entry(nil)
    bar.searchOnly = true
    draws(WebspaceView(entry: bar), "the search bar alone")
    var open = entry(nil)
    let look = Look.of(open.snapshot, scheme: .light)
    for large in [false, true] {
      open.library.opened = nil
      draws(FoldersView(entry: open, look: look, large: large), "the folders")
      for layout in WidgetLayout.allCases {
        open.library.layout = layout
        draws(FoldersView(entry: open, look: look, large: large), "the folders, \(layout.label)")
        open.library.opened = "w-social"
        draws(FoldersView(entry: open, look: look, large: large), "Social open, \(layout.label)")
        open.library.opened = nil
      }
      open.library.layout = .auto
      open.library.opened = "w-social"
      open.search = "s-ddg"
      draws(FoldersView(entry: open, look: look, large: large), "Social open over the folders")
      open.library.page = 7
      open.library.openPage = 7
      open.library.turn = .back
      draws(FoldersView(entry: open, look: look, large: large), "a page past the last")
      open.library.opened = "w-gone"
      draws(FoldersView(entry: open, look: look, large: large), "a deleted webspace left open")
      open.library.page = 0
      open.library.openPage = 0
      open.library.turn = nil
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
    XCTAssertNil(LibraryState.stored().opened)
    _ = try await OpenLibraryFolder(webspaceId: "w-social").perform()
    XCTAssertEqual(LibraryState.stored().opened, "w-social")
    let social = Set(s.sites(of: s.space("w-social")).map(\.id))
    XCTAssertTrue(social.isSubset(of: Set(WebspaceWidget.shown(s, pick: nil, library: LibraryState(opened: "w-social", layout: .grid), large: true).map(\.id))),
                  "an open folder loads its own sites' icons")
    _ = try await CloseLibraryFolder().perform()
    XCTAssertNil(LibraryState.stored().opened)
    let firsts = Set(s.webspaces.flatMap { s.sites(of: $0).prefix(FolderTile.shows) }.map(\.id))
    XCTAssertTrue(firsts.isSubset(of: Set(WebspaceWidget.shown(s, pick: nil, library: LibraryState(layout: .grid), large: true).map(\.id))),
                  "the folders load the icons they show")
  }

  func testAPageTurnsAndOpeningAFolderStartsAtItsFirst() async throws {
    _ = try await TurnLibraryPage(page: 2, forward: true).perform()
    XCTAssertEqual(LibraryState.stored().page, 2)
    XCTAssertEqual(LibraryState.stored().turn, .forward)
    _ = try await TurnLibraryPage(page: -1, forward: false).perform()
    XCTAssertEqual(LibraryState.stored().page, 0, "no page before the first")
    XCTAssertEqual(LibraryState.stored().turn, .back, "a page turned back comes in from the leading side")
    _ = try await TurnLibraryPage(page: 1, forward: true).perform()
    _ = try await OpenLibraryFolder(webspaceId: "w-social").perform()
    XCTAssertEqual(LibraryState.stored().openPage, 0, "an opened folder starts at its first page")
    XCTAssertNil(LibraryState.stored().turn, "opening a folder turns no page, so its sites do not slide in too")
    XCTAssertEqual(LibraryState.stored().page, 1, "the folders keep their page while one is open")
    _ = try await TurnLibraryPage(page: 2, forward: true).perform()
    XCTAssertEqual(LibraryState.stored().openPage, 2)
    XCTAssertEqual(LibraryState.stored().page, 1, "a page turned in the open folder leaves the folders' page")
    _ = try await CloseLibraryFolder().perform()
    XCTAssertEqual(LibraryState.stored().page, 1, "closing returns to the folders' page it was opened from")
    XCTAssertNil(LibraryState.stored().turn, "closing turns no page, so the folders do not slide in after it")
    XCTAssertEqual(LibraryState.stored().openPage, 0)
    _ = try await TurnLibraryPage(page: 0, forward: true).perform()
  }

  func testTheLayoutButtonGoesThroughAutomaticGridAndList() async throws {
    AppGroup.defaults?.removeObject(forKey: AppGroup.libraryLayoutKey)
    AppGroup.defaults?.removeObject(forKey: AppGroup.libraryOpenedKey)
    XCTAssertEqual(LibraryState.stored().layout, .auto)
    _ = try await TurnLibraryPage(page: 1, forward: true).perform()
    var seen: [WidgetLayout] = []
    for _ in 0..<3 {
      _ = try await CycleLibraryLayout().perform()
      seen.append(LibraryState.stored().layout)
    }
    XCTAssertEqual(seen, [.grid, .list, .auto])
    XCTAssertEqual(LibraryState.stored().page, 0, "a page of one layout is not a page of another")
  }

  func testTheLayoutsPlaceItemsAsAndroidsDo() {
    XCTAssertEqual(Placement.of(.grid, count: 2, across: 4, down: 1, rowsDown: 2), Placement(form: .icons, columns: 4, rows: 1))
    XCTAssertEqual(Placement.of(.list, count: 40, across: 4, down: 1, rowsDown: 2), Placement(form: .rows, columns: 1, rows: 2))
    XCTAssertEqual(Placement.of(.auto, count: 2, across: 4, down: 1, rowsDown: 2), Placement(form: .rows, columns: 1, rows: 2),
                   "rows while they fit one across")
    XCTAssertEqual(Placement.of(.auto, count: 4, across: 4, down: 1, rowsDown: 2), Placement(form: .rows, columns: 2, rows: 2),
                   "then two across")
    XCTAssertEqual(Placement.of(.auto, count: 5, across: 4, down: 1, rowsDown: 2), Placement(form: .icons, columns: 4, rows: 1),
                   "past that, icons")
  }

  func testAPageIsClampedToWhatThereIs() {
    XCTAssertEqual(Paged(Array(0..<12), page: 0, per: 5).items, [0, 1, 2, 3, 4])
    XCTAssertEqual(Paged(Array(0..<12), page: 2, per: 5).items, [10, 11])
    XCTAssertEqual(Paged(Array(0..<12), page: 9, per: 5).page, 2)
    XCTAssertEqual(Paged([Int](), page: 3, per: 5).pages, 1)
  }

  /// A library bigger than a page, as a user's is: what the pictures show.
  private func library() throws -> HomeWidgetSnapshot {
    let s = try fixture()
    let names = ["Grafana", "pihole", "Tabby", "Codeberg", "GitLab", "Hugging Face", "Mastodon", "DuckDuckGo", "Perplexity", "Matrix", "Lemmy", "Wiki"]
    let sites = names.enumerated().map { i, name in
      HomeWidgetSnapshot.Site(
        id: "p-\(i)", name: name, host: "\(name.lowercased()).example",
        match: name.lowercased(), letter: String(name.prefix(1)),
        color: [0xFFAD5CC4, 0xFFC0596B, 0xFFC0735B, 0xFF4C8BD6, 0xFFE8A040, 0xFF6B8DD6][i % 6],
        running: i % 4 == 3, unread: i == 1 ? 4 : nil, link: "webspace://site?id=p-\(i)")
    }
    let ids = sites.map(\.id)
    let spaces = [("__all_webspace__", "All", ids), ("w-dev", "Dev", Array(ids[0..<5])), ("w-social", "Social", [ids[6], ids[9], ids[10]]),
                  ("w-search", "Search", [ids[7], ids[8], ids[11]]), ("w-ai", "AI", [ids[5], ids[8]]), ("w-home", "Home", [ids[1], ids[0]])]
    return HomeWidgetSnapshot(
      theme: "dark", palette: s.palette, selected: "w-dev", searchLink: "webspace://search",
      sites: sites,
      webspaces: spaces.map { HomeWidgetSnapshot.Space(id: $0.0, name: $0.1, all: $0.0 == "__all_webspace__", sites: $0.2, link: "webspace://webspace?id=\($0.0)") },
      search: [.init(id: ids[7], web: true)])
  }

  /// With WIDGET_PICTURES set (CI's TEST_RUNNER_WIDGET_PICTURES), each face is
  /// written there as a PNG at an iPhone's widget sizes, inside the margins
  /// WidgetKit keeps, so a change is looked at before it reaches a phone.
  func testPicturesOfEachFace() throws {
    guard let dir = ProcessInfo.processInfo.environment["WIDGET_PICTURES"], !dir.isEmpty else {
      throw XCTSkip("WIDGET_PICTURES is not set")
    }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let s = try library()
    for scheme in [ColorScheme.dark, .light] {
      let look = Look.of(s, scheme: scheme)
      func save<V: View>(_ view: V, _ name: String, _ size: CGSize) throws {
        let framed = view.padding(16).frame(width: size.width, height: size.height)
          .background(look.surface).clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
          .environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: framed)
        renderer.scale = 2
        let png = try XCTUnwrap(renderer.uiImage?.pngData(), name)
        try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(scheme).png"))
      }
      let medium = CGSize(width: 338, height: 158), large = CGSize(width: 338, height: 354)
      var e = WidgetEntry(date: Date(), snapshot: s, icons: [:], pick: "w-dev")
      e.search = s.sites[7].id
      try save(WebspaceView(entry: e), "small", CGSize(width: 158, height: 158))
      try save(SearchBarView(entry: e, look: look), "medium-search-only", CGSize(width: 338, height: 158))
      for (big, size) in [(false, medium), (true, large)] {
        for layout in WidgetLayout.allCases {
          let face = "\(big ? "large" : "medium")-\(layout.rawValue)"
          e.library.layout = layout
          e.library.opened = nil; e.library.page = 0; e.library.openPage = 0
          try save(FoldersView(entry: e, look: look, large: big), "\(face)-folders", size)
          e.library.page = 1
          try save(FoldersView(entry: e, look: look, large: big), "\(face)-folders-page2", size)
          e.library.opened = "__all_webspace__"; e.library.page = 0
          try save(FoldersView(entry: e, look: look, large: big), "\(face)-all-open", size)
          e.library.openPage = 1
          try save(FoldersView(entry: e, look: look, large: big), "\(face)-all-open-page2", size)
        }
      }
    }
  }
}
