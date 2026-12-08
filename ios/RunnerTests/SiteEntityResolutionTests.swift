import XCTest

// The macOS app's module takes its product name; iOS and tool/swift_tests
// name theirs Runner.
#if os(macOS)
  @testable import Webspace
#else
  @testable import Runner
#endif

/// How a Shortcut's bound site id resolves (home-shortcut HS-014): live,
/// then tombstone, else a placeholder, never dropped.
///
/// Run headlessly by tool/swift_tests on any Swift toolchain (CI's validate
/// job), and by `xcodebuild test` in the macOS app (CI's Apple job).
final class SiteEntityResolutionTests: XCTestCase {
  let live = [SiteRecord(id: "a", name: "Mail", url: "https://mail.example")]
  let tombs = [
    SiteRecord(id: "gone", name: "Old news", url: "https://news.example"),
    SiteRecord(id: "a", name: "Stale Mail", url: "https://stale.example"),
  ]

  func testHS014ALiveSiteWinsOverItsTombstone() {
    XCTAssertEqual(
      SiteEntityResolution.resolve(["a"], live: live, tombstones: tombs),
      [SiteRecord(id: "a", name: "Mail", url: "https://mail.example")])
  }

  func testHS014ADeletedSiteResolvesFromItsTombstoneWithItsUrl() {
    XCTAssertEqual(
      SiteEntityResolution.resolve(["gone"], live: live, tombstones: tombs),
      [SiteRecord(id: "gone", name: "Old news", url: "https://news.example")])
  }

  func testHS014AnUnknownIdResolvesToAPlaceholderWithNoUrl() {
    XCTAssertEqual(
      SiteEntityResolution.resolve(["never"], live: live, tombstones: tombs),
      [SiteRecord(id: "never", name: SiteEntityResolution.removedName, url: nil)])
  }

  func testHS014EveryIdOnceInTheOrderAsked() {
    let ids = SiteEntityResolution.resolve(
      ["never", "a", "gone", "a", "never"], live: live, tombstones: tombs
    ).map(\.id)
    XCTAssertEqual(ids, ["never", "a", "gone"])
  }

  func testHS014RecordsSkipEntriesWithoutAnIdOrName() {
    let json = #"[{"id":"a","name":"Mail","url":"https://mail.example"},{"id":"b"},{"name":"c"},{"id":"d","name":"D","url":7}]"#
    XCTAssertEqual(
      SiteEntityResolution.records(from: Data(json.utf8)),
      [
        SiteRecord(id: "a", name: "Mail", url: "https://mail.example"),
        SiteRecord(id: "d", name: "D", url: nil),
      ])
  }

  func testHS014RecordsOfAMalformedListAreNone() {
    XCTAssertEqual(SiteEntityResolution.records(from: Data("{".utf8)), [])
    XCTAssertEqual(SiteEntityResolution.records(from: Data(#"{"id":"a"}"#.utf8)), [])
  }
}
