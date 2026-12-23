import XCTest

@testable import Runner

/// Every state the Webspace widget's library can reach from a fresh one, over
/// two webspaces and three pages, and every tap from each, held to the rules
/// its animations rest on (HSW-009): a page slides in only when one is turned,
/// so a folder opened or closed grows or shrinks alone; the folders keep their
/// page while one is open, so a folder shrinks back into the column it grew
/// from. The search is the whole reachable graph, so a rule holds for every
/// sequence of taps, not a sample. Each rule has caught a planted mistake.
final class LibraryStateTests: XCTestCase {
  typealias Reducer = (LibraryState, LibraryAction) -> LibraryState

  enum Rule: CaseIterable {
    case slideOnlyOnTurn
    case foldersKeepTheirPage
    case openStartsAtFirst
    case layoutMorphs
    case noNegativePage
    case turnMovesWhatShows
  }

  static let taps: [LibraryAction] =
    ["a", "b"].map { LibraryAction.open($0) } + [.close, .cycleLayout]
    + (-1..<3).flatMap { page in [true, false].map { LibraryAction.turn(page: page, forward: $0) } }

  static func broken(by reduce: Reducer) -> Set<Rule> {
    var seen = [LibraryState()]
    var queue = seen
    var broken = Set<Rule>()
    while let s = queue.popLast() {
      for tap in taps {
        let t = reduce(s, tap)
        var turned = false
        switch tap {
        case .open:
          if t.openPage != 0 { broken.insert(.openStartsAtFirst) }
          if t.page != s.page { broken.insert(.foldersKeepTheirPage) }
        case .close:
          if t.page != s.page { broken.insert(.foldersKeepTheirPage) }
        case .cycleLayout:
          let shown = s.opened == nil ? t.page : t.openPage
          if t.layout != s.layout.next || shown != 0 { broken.insert(.layoutMorphs) }
        case .turn(let page, _):
          turned = true
          let shown = s.opened == nil ? t.page : t.openPage
          let other = s.opened == nil ? (t.openPage, s.openPage) : (t.page, s.page)
          if shown != max(0, page) || other.0 != other.1 { broken.insert(.turnMovesWhatShows) }
        }
        if (t.turn != nil) != turned { broken.insert(.slideOnlyOnTurn) }
        if s.opened != nil && t.opened != nil && t.page != s.page { broken.insert(.foldersKeepTheirPage) }
        if t.page < 0 || t.openPage < 0 { broken.insert(.noNegativePage) }
        if !seen.contains(t) {
          seen.append(t)
          queue.append(t)
        }
      }
    }
    return broken
  }

  func testEveryReachableTapKeepsEveryRule() {
    XCTAssertEqual(Self.broken(by: { $0.after($1) }), [])
  }

  func testEachRuleCatchesItsPlantedMistake() {
    for rule in Rule.allCases {
      XCTAssertTrue(Self.broken(by: Self.planted(rule)).contains(rule), "\(rule) misses its planted mistake")
    }
  }

  /// A mistake each rule exists to catch, the first the one a phone showed:
  /// a closed folder's folders sliding in after it shrank.
  static func planted(_ rule: Rule) -> Reducer {
    switch rule {
    case .slideOnlyOnTurn:
      return { s, tap in
        var t = s.after(tap)
        if case .close = tap { t.turn = .back }
        return t
      }
    case .foldersKeepTheirPage:
      return { s, tap in
        var t = s.after(tap)
        if case .close = tap { t.page = 0 }
        return t
      }
    case .openStartsAtFirst:
      return { s, tap in
        var t = s.after(tap)
        if case .open = tap { t.openPage = s.openPage }
        return t
      }
    case .layoutMorphs:
      return { s, tap in
        var t = s.after(tap)
        if case .cycleLayout = tap {
          t.page = s.page
          t.openPage = s.openPage
        }
        return t
      }
    case .noNegativePage:
      return { s, tap in
        var t = s.after(tap)
        if case .turn(let page, _) = tap {
          if s.opened == nil { t.page = page } else { t.openPage = page }
        }
        return t
      }
    case .turnMovesWhatShows:
      return { s, tap in
        var t = s.after(tap)
        if case .turn(let page, _) = tap, s.opened != nil {
          t.page = max(0, page)
          t.openPage = s.openPage
        }
        return t
      }
    }
  }
}
