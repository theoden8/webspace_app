import AppIntents
import WidgetKit

/// A webspace a widget can be set to, as the snapshot names it.
struct WebspaceEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Webspace"
  static let defaultQuery = WebspaceQuery()

  let id: String
  let name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

  init(_ space: HomeWidgetSnapshot.Space) {
    id = space.id
    name = space.name
  }
}

struct WebspaceQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [WebspaceEntity] {
    let snapshot = HomeWidgetFiles.read()
    return identifiers.compactMap { snapshot.space($0).map(WebspaceEntity.init) }
  }

  func suggestedEntities() async throws -> [WebspaceEntity] {
    HomeWidgetFiles.read().webspaces.map(WebspaceEntity.init)
  }
}

/// A site a widget can be set to, as the snapshot names it.
struct WidgetSiteEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Site"
  static let defaultQuery = WidgetSiteQuery()

  let id: String
  let name: String
  let host: String

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(title: "\(name)", subtitle: "\(host)")
  }

  init(_ site: HomeWidgetSnapshot.Site) {
    id = site.id
    name = site.name
    host = site.host
  }
}

struct WidgetSiteQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [WidgetSiteEntity] {
    let snapshot = HomeWidgetFiles.read()
    return identifiers.compactMap { snapshot.site($0).map(WidgetSiteEntity.init) }
  }

  func suggestedEntities() async throws -> [WidgetSiteEntity] {
    HomeWidgetFiles.read().sites.map(WidgetSiteEntity.init)
  }
}

/// A site a search can run in: the snapshot's search sites, in the app's order.
struct SearchSiteEntity: AppEntity {
  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Search site"
  static let defaultQuery = SearchSiteQuery()

  let id: String
  let name: String

  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct SearchSiteQuery: EntityQuery {
  private static func all() -> [SearchSiteEntity] {
    let snapshot = HomeWidgetFiles.read()
    return snapshot.search.compactMap { search in
      snapshot.site(search.id).map { SearchSiteEntity(id: $0.id, name: $0.name) }
    }
  }

  func entities(for identifiers: [String]) async throws -> [SearchSiteEntity] {
    Self.all().filter { identifiers.contains($0.id) }
  }

  func suggestedEntities() async throws -> [SearchSiteEntity] { Self.all() }
}

/// What a home screen Webspace widget shows: iOS has no size one row high,
/// so a bar alone is a choice rather than a size.
enum WidgetShows: String, AppEnum {
  case folders
  case search

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Shows"
  static let caseDisplayRepresentations: [WidgetShows: DisplayRepresentation] = [
    .folders: "Folders under the search bar",
    .search: "The search bar only",
  ]
}

struct WebspaceWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Webspace"
  static let description = IntentDescription("What the widget shows, the webspace a small one shows, and the site a search runs in.")

  @Parameter(title: "Shows", default: .folders)
  var shows: WidgetShows

  @Parameter(title: "Webspace")
  var webspace: WebspaceEntity?

  @Parameter(title: "Search in")
  var search: SearchSiteEntity?

  init() {}
}

extension LibraryState {
  /// The state every Webspace widget shows, as the App Group keeps it.
  static func stored() -> LibraryState {
    let d = AppGroup.defaults
    return LibraryState(
      opened: d?.string(forKey: AppGroup.libraryOpenedKey),
      page: d?.integer(forKey: AppGroup.libraryPageKey) ?? 0,
      openPage: d?.integer(forKey: AppGroup.libraryOpenPageKey) ?? 0,
      layout: d?.string(forKey: AppGroup.libraryLayoutKey).flatMap(WidgetLayout.init(rawValue:)) ?? .auto,
      turn: d?.string(forKey: AppGroup.libraryTurnKey).flatMap(PageTurn.init(rawValue:)))
  }

  /// A tap's change, kept for the redraw WidgetKit makes after the intent.
  static func change(_ action: LibraryAction) {
    let next = stored().after(action)
    let d = AppGroup.defaults
    d?.set(next.opened, forKey: AppGroup.libraryOpenedKey)
    d?.set(next.page, forKey: AppGroup.libraryPageKey)
    d?.set(next.openPage, forKey: AppGroup.libraryOpenPageKey)
    d?.set(next.layout.rawValue, forKey: AppGroup.libraryLayoutKey)
    d?.set(next.turn?.rawValue, forKey: AppGroup.libraryTurnKey)
  }
}

/// A folder on the Webspace widget, opened in it.
struct OpenLibraryFolder: AppIntent {
  static let title: LocalizedStringResource = "Open webspace"
  static let isDiscoverable = false

  @Parameter(title: "Webspace")
  var webspaceId: String

  init() {}

  init(webspaceId: String) {
    self.webspaceId = webspaceId
  }

  func perform() async throws -> some IntentResult {
    LibraryState.change(.open(webspaceId))
    return .result()
  }
}

/// The open folder's back arrow on the Webspace widget.
struct CloseLibraryFolder: AppIntent {
  static let title: LocalizedStringResource = "Close webspace"
  static let isDiscoverable = false

  func perform() async throws -> some IntentResult {
    LibraryState.change(.close)
    return .result()
  }
}

/// An arrow on the Webspace widget: the next or the previous page of what it
/// shows, since a widget does not scroll.
struct TurnLibraryPage: AppIntent {
  static let title: LocalizedStringResource = "Turn page"
  static let isDiscoverable = false

  @Parameter(title: "Page")
  var page: Int

  @Parameter(title: "Forward")
  var forward: Bool

  init() {}

  init(page: Int, forward: Bool) {
    self.page = page
    self.forward = forward
  }

  func perform() async throws -> some IntentResult {
    LibraryState.change(.turn(page: page, forward: forward))
    return .result()
  }
}

/// The Webspace widget's layout button: Automatic, then Grid, then List.
struct CycleLibraryLayout: AppIntent {
  static let title: LocalizedStringResource = "Change layout"
  static let isDiscoverable = false

  init() {}

  func perform() async throws -> some IntentResult {
    LibraryState.change(.cycleLayout)
    return .result()
  }
}

/// A tap on the Webspace widget that lands on none of its buttons: it does
/// nothing, where WidgetKit would otherwise open the app, so a tap that
/// misses a page arrow by a little turns no page and leaves the home screen.
struct StayInWidget: AppIntent {
  static let title: LocalizedStringResource = "Stay"
  static let isDiscoverable = false

  init() {}

  func perform() async throws -> some IntentResult { .result() }
}

/// A Control Center control's press: the app opened on a link the snapshot
/// spells out (HSW-007).
@available(iOS 18.0, *)
struct OpenWidgetLinkIntent: AppIntent {
  static let title: LocalizedStringResource = "Open in WebSpace"
  static let isDiscoverable = false

  @Parameter(title: "Site")
  var siteId: String?

  init() {}

  init(siteId: String?) {
    self.siteId = siteId
  }

  func perform() async throws -> some IntentResult & OpensIntent {
    let snapshot = HomeWidgetFiles.read()
    let link = siteId.flatMap { snapshot.site($0)?.link }.flatMap(URL.init(string:))
    let url = link ?? snapshot.searchURL(query: nil, site: nil) ?? HomeWidgetLinks.search
    return .result(opensIntent: OpenURLIntent(url))
  }
}

@available(iOS 18.0, *)
struct SiteControlIntent: ControlConfigurationIntent {
  static let title: LocalizedStringResource = "Open site"

  @Parameter(title: "Site")
  var site: WidgetSiteEntity?

  init() {}
}

enum HomeWidgetLinks {
  /// The search link when no snapshot names one.
  static let search = URL(string: "webspace://search")!
}
