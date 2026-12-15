import SwiftUI
import WidgetKit

/// The home screen, Lock Screen and Control Center widgets (HSW-001). Each
/// draws the snapshot the app wrote and sends the links it spells out; the
/// app reloads every timeline when it writes one, so a timeline holds one
/// entry and never refreshes itself. Its own file, so the widget tests
/// compile every widget without an entry point.
@main
struct HomeWidgetsBundle: WidgetBundle {
  var body: some Widget {
    SearchWidget()
    LibraryWidget()
    WebspaceWidget()
    SiteWidget()
    UnreadWidget()
    if #available(iOS 18.0, *) {
      SearchControl()
      SiteControl()
    }
  }
}
