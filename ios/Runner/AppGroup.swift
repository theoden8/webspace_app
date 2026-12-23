import Foundation

/// The App Group the app, its share extension and its App Intents hand data
/// through, and the keys they hand it under. Compiled into all four Apple
/// targets (both Runners, both share extensions) from this one file.
enum AppGroup {
  #if os(macOS)
    /// A sandboxed macOS app addresses its group by the team-prefixed id.
    /// Spelled out rather than built from `$(TeamIdentifierPrefix)`: the
    /// release build has no team until `scripts/sign_macos.sh` signs it, so a
    /// build-time prefix would come out empty (docs/releasing-macos.md).
    static let id = "7NGC2P87LM.group.org.codeberg.theoden8.webspace"
  #else
    static let id = "group.org.codeberg.theoden8.webspace"
  #endif

  /// Nil when the build carries no App Group entitlement (an unsigned or
  /// ad-hoc build).
  static var defaults: UserDefaults? { UserDefaults(suiteName: id) }

  /// A URL the share extension hands the app (LIR-004).
  static let pendingShareUrlKey = "pending_share_url"

  /// An HTML document the iOS share extension hands the app (LIR-012): the
  /// body as a file in the group container, its title and source in defaults.
  static let pendingShareHtmlFile = "pending_share.html"
  static let pendingShareHtmlTitleKey = "pending_share_html_title"
  static let pendingShareHtmlSourceKey = "pending_share_html_source"

  /// JSON `[{id, name, url}]` of the live sites, written by
  /// `ShortcutsPlugin.syncSites` for the App Intents site picker.
  static let shortcutSitesKey = "shortcut_sites"

  /// The same for recently deleted sites: never offered in the picker, but
  /// resolved by `entities(for:)` so a Shortcut bound to one still runs and
  /// routes by domain on the Dart side (HS-011).
  static let shortcutTombstonesKey = "shortcut_tombstones"

  /// The site an `OpenSiteIntent` resolved, and its url so a deleted site can
  /// route by domain (HS-011). Drained together by
  /// `ShortcutsPlugin.getLaunchSiteId`.
  static let pendingShortcutSiteIdKey = "pending_shortcut_site_id"
  static let pendingShortcutUrlKey = "pending_shortcut_url"

  /// The folder in the group container the app writes the home widgets'
  /// snapshot and icons to, and the widget extension reads (HSW-001).
  static let homeWidgetDir = "home_widgets"

  /// The webspace open in the Webspace widget, none for its folders (HSW-009).
  static let libraryOpenedKey = "home_widget_library_opened"

  /// The page of the Webspace widget's folders, kept while a folder is open
  /// so that closing it returns there, since a widget does not scroll (HSW-009).
  static let libraryPageKey = "home_widget_library_page"

  /// The page of the Webspace widget's open folder's sites (HSW-009).
  static let libraryOpenPageKey = "home_widget_library_open_page"

  /// The Webspace widget's layout, Automatic, Grid or List (HSW-009).
  static let libraryLayoutKey = "home_widget_library_layout"

  /// The Webspace widget's last change if it was a page turn, forward or
  /// back, the side the new page comes in from; none after any other change,
  /// so a folder opened or closed is not also turned (HSW-009).
  static let libraryTurnKey = "home_widget_library_turn"
}

/// The one way the Apple targets write a line to the system log, which
/// outlives the session and which other processes on the device can read.
/// A line says whether it names what the user opened or shared (a URL, a
/// host, a site id); such a line is written by debug builds only.
enum WebSpaceLog {
  enum Carries {
    case noUserData
    case userData
  }

  static func line(_ message: @autoclosure () -> String, carries: Carries) {
    switch carries {
    case .noUserData:
      NSLog("[WebSpace] \(message())")
    case .userData:
      #if DEBUG
        NSLog("[WebSpace] \(message())")
      #endif
    }
  }
}
