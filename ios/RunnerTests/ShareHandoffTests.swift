import XCTest

// The macOS app's module takes its product name; iOS and tool/swift_tests
// name theirs Runner.
#if os(macOS)
  @testable import Webspace
#else
  @testable import Runner
#endif

/// The hand-off from the iOS and macOS share extensions to the app
/// (link-intent-routing LIR-006, LIR-007): the URL an extension opens the app
/// with, what the app reads back from it, and the link taken from shared text.
///
/// Run headlessly by tool/swift_tests on any Swift toolchain (CI's validate
/// job), and by `xcodebuild test` in the macOS app (CI's Apple job).
final class ShareHandoffTests: XCTestCase {

  func testLIR006ASharedLinkRoundTripsThroughTheShareUrl() throws {
    for target in [
      "https://example.com/a?b=c&d=e#f",
      "http://example.com/path with space",
      "https://example.com/?next=https%3A%2F%2Fother.example%2F",
    ] {
      let url = try XCTUnwrap(ShareHandoff.shareUrl(for: target))
      XCTAssertEqual(url.scheme, "webspace")
      XCTAssertEqual(url.host, "share")
      XCTAssertEqual(ShareHandoff.target(ofShare: url), target)
    }
  }

  func testLIR006TheAppTakesOnlyAnHttpTarget() throws {
    for target in ["javascript:alert(1)", "file:///etc/passwd", "webspace://share?url=x", "not a url"] {
      let url = try XCTUnwrap(ShareHandoff.shareUrl(for: target))
      XCTAssertNil(ShareHandoff.target(ofShare: url), target)
    }
    XCTAssertNil(ShareHandoff.target(ofShare: try XCTUnwrap(URL(string: "webspace://share"))))
  }

  func testLIR006AnHtmlShareWakesTheAppWithNoPayload() throws {
    let url = try XCTUnwrap(ShareHandoff.htmlUrl)
    XCTAssertEqual(url.absoluteString, "webspace://openhtml")
  }

  func testLIR007SharedTextYieldsItsFirstHttpLink() {
    XCTAssertEqual(ShareHandoff.firstHttpUrl(in: "  https://example.com/x \n"), "https://example.com/x")
    XCTAssertEqual(
      ShareHandoff.firstHttpUrl(in: "Read this: http://a.example/1 and https://b.example/2"),
      "http://a.example/1")
    XCTAssertNil(ShareHandoff.firstHttpUrl(in: "no link here, only ftp://x.example"))
  }

  func testLIR006AnHtmlFileIsNamedByItsTitleElseItsFileName() {
    XCTAssertTrue(ShareHandoff.isHtmlName("Page.HTML"))
    XCTAssertTrue(ShareHandoff.isHtmlName("a.xhtml"))
    XCTAssertFalse(ShareHandoff.isHtmlName("a.txt"))
    XCTAssertFalse(ShareHandoff.isHtmlName(nil))
    XCTAssertEqual(
      ShareHandoff.guessTitle(html: "<TITLE lang=en>\n Notes \n</TITLE>", filename: "x.html"), "Notes")
    XCTAssertEqual(ShareHandoff.guessTitle(html: "<title> </title>", filename: "report.v2.html"), "report.v2")
    XCTAssertEqual(ShareHandoff.guessTitle(html: "", filename: ".html"), ".html")
    XCTAssertNil(ShareHandoff.guessTitle(html: "", filename: nil))
  }
}
