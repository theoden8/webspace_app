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

struct SitesWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Sites"
  static let description = IntentDescription("The sites of one webspace.")

  @Parameter(title: "Webspace")
  var webspace: WebspaceEntity?

  init() {}
}

struct WebspaceWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Webspace"
  static let description = IntentDescription("Opens one webspace.")

  @Parameter(title: "Webspace")
  var webspace: WebspaceEntity?

  init() {}
}

struct SiteWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Site"
  static let description = IntentDescription("Opens one site, with its unread count.")

  @Parameter(title: "Site")
  var site: WidgetSiteEntity?

  init() {}
}

struct SearchWidgetIntent: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "Search"
  static let description = IntentDescription("Searches, or opens an address.")

  @Parameter(title: "Search in")
  var site: SearchSiteEntity?

  init() {}
}

/// A chip on the Library widget: the webspace it shows next. One choice for
/// every Library widget, since an intent is not told which widget ran it.
struct SelectLibraryWebspace: AppIntent {
  static let title: LocalizedStringResource = "Show webspace"
  static let isDiscoverable = false

  @Parameter(title: "Webspace")
  var webspaceId: String

  init() {}

  init(webspaceId: String) {
    self.webspaceId = webspaceId
  }

  func perform() async throws -> some IntentResult {
    AppGroup.defaults?.set(webspaceId, forKey: AppGroup.libraryWebspaceKey)
    return .result()
  }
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
