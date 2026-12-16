import Foundation
import XCTest

@testable import Runner

/// The Swift reader of the home widgets' snapshot (HSW-008): the one fixture
/// the Dart writer's test produces and the Kotlin reader's test reads, read
/// here into the same facts. Run headlessly by tool/swift_tests.
final class HomeWidgetSnapshotTests: XCTestCase {

  private func fixture() throws -> Data {
    var dir = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
    while dir.path != "/" {
      let file = dir.appendingPathComponent("test/fixtures/home_widget_snapshot.json")
      if FileManager.default.fileExists(atPath: file.path) { return try Data(contentsOf: file) }
      dir.deleteLastPathComponent()
    }
    throw CocoaError(.fileNoSuchFile)
  }

  func testTheFixtureReadsAsTheDartSideWroteIt() throws {
    let s = try JSONDecoder().decode(HomeWidgetSnapshot.self, from: fixture())
    XCTAssertEqual(s.theme, "dark")
    XCTAssertEqual(s.selected, "w-social")
    XCTAssertEqual(s.searchLink, "webspace://search")
    XCTAssertEqual(s.palette.dark.surface, 0xFF17_1B22)
    XCTAssertEqual(s.sites.map(\.id), ["s-mastodon", "s-ddg", "s-secret"], "an incognito site is named as any other")
    let mastodon = try XCTUnwrap(s.site("s-mastodon"))
    XCTAssertEqual(mastodon.letter, "M")
    XCTAssertEqual(mastodon.color, 4_284_139_395)
    XCTAssertEqual(mastodon.unread, 3)
    XCTAssertTrue(mastodon.running)
    XCTAssertEqual(mastodon.link, "webspace://site?id=s-mastodon")
    XCTAssertNil(s.site("s-ddg")?.unread)
    XCTAssertEqual(s.webspaces.map(\.id), ["__all_webspace__", "w-social"])
    XCTAssertEqual(s.spaceOrAll("gone")?.id, "__all_webspace__")
    XCTAssertEqual(s.sites(of: s.space("w-social")).map(\.id), ["s-mastodon"])
    let all = s.space("__all_webspace__")
    XCTAssertEqual(s.sites(of: all, room: 3).map(\.id), ["s-mastodon", "s-ddg", "s-secret"], "what fits keeps the app's order")
    XCTAssertEqual(s.sites(of: all, room: 2).map(\.id), ["s-ddg", "s-mastodon", "s-secret"], "what does not fit is most recent first")
    XCTAssertEqual(s.search.map(\.id), ["s-ddg", "s-mastodon"])
    XCTAssertEqual(s.unread.map(\.id), ["s-mastodon"])
  }

  func testASearchLinkCarriesOnlyWhatWasTypedAndTheSite() throws {
    let s = try JSONDecoder().decode(HomeWidgetSnapshot.self, from: fixture())
    XCTAssertEqual(s.searchURL(query: nil, site: nil)?.absoluteString, "webspace://search")
    XCTAssertEqual(
      s.searchURL(query: "a b&c", site: "s-ddg")?.absoluteString,
      "webspace://search?q=a%20b%26c&site=s-ddg")
  }

  func testAnotherVersionIsNotRead() throws {
    let text = String(decoding: try fixture(), as: UTF8.self)
      .replacingOccurrences(of: "\"v\": 2", with: "\"v\": 99")
    XCTAssertThrowsError(try JSONDecoder().decode(HomeWidgetSnapshot.self, from: Data(text.utf8)))
  }

  func testOnlyMintedIdsNameAFile() {
    XCTAssertTrue(HomeWidgetSnapshot.safeName("s-ddg_1"))
    XCTAssertFalse(HomeWidgetSnapshot.safeName("../x"))
    XCTAssertFalse(HomeWidgetSnapshot.safeName(""))
  }
}
