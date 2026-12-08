import AppIntents
import SwiftUI
import WidgetKit

/// The home screen, Lock Screen and Control Center widgets (HSW-001). Each
/// draws the snapshot the app wrote and sends the links it spells out; the
/// app reloads every timeline when it writes one, so a timeline holds one
/// entry and never refreshes itself.
@main
struct HomeWidgetsBundle: WidgetBundle {
  var body: some Widget {
    SearchWidget()
    SitesWidget()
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

/// A widget set to one webspace, site or search site.
protocol PicksOne: WidgetConfigurationIntent {
  var pick: String? { get }
}

extension SitesWidgetIntent: PicksOne { var pick: String? { webspace?.id } }
extension WebspaceWidgetIntent: PicksOne { var pick: String? { webspace?.id } }
extension SiteWidgetIntent: PicksOne { var pick: String? { site?.id } }
extension SearchWidgetIntent: PicksOne { var pick: String? { site?.id } }

struct PickProvider<I: PicksOne>: AppIntentTimelineProvider {
  let sites: (HomeWidgetSnapshot, String?) -> [HomeWidgetSnapshot.Site]

  func placeholder(in context: Context) -> WidgetEntry { .placeholder }

  func snapshot(for configuration: I, in context: Context) async -> WidgetEntry {
    entry(configuration)
  }

  func timeline(for configuration: I, in context: Context) async -> Timeline<WidgetEntry> {
    Timeline(entries: [entry(configuration)], policy: .never)
  }

  private func entry(_ configuration: I) -> WidgetEntry {
    let pick = configuration.pick
    return WidgetEntry.load(pick: pick) { sites($0, pick) }
  }
}

/// A widget no one configures: the Library's chips pick its webspace.
struct FixedProvider: TimelineProvider {
  let pick: () -> String?
  let sites: (HomeWidgetSnapshot, String?) -> [HomeWidgetSnapshot.Site]

  func placeholder(in context: Context) -> WidgetEntry { .placeholder }

  func getSnapshot(in context: Context, completion: @escaping (WidgetEntry) -> Void) {
    completion(entry())
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<WidgetEntry>) -> Void) {
    completion(Timeline(entries: [entry()], policy: .never))
  }

  private func entry() -> WidgetEntry {
    let pick = pick()
    return WidgetEntry.load(pick: pick) { sites($0, pick) }
  }
}

// MARK: - Search

struct SearchWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: "WebSpaceSearch", intent: SearchWidgetIntent.self,
      provider: PickProvider<SearchWidgetIntent> { s, _ in s.search.compactMap { s.site($0.id) } }
    ) { entry in
      SearchView(entry: entry)
    }
    .configurationDisplayName("Search")
    .description("Search one of your sites, or open an address.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
  }
}

struct SearchView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let picked = entry.pick.flatMap(s.site) ?? s.search.first.flatMap { s.site($0.id) }
    let url = s.searchURL(query: nil, site: entry.pick) ?? HomeWidgetLinks.search
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "magnifyingglass").font(.title2)
      }
      .widgetURL(url)
      .containerBackground(for: .widget) { Color.clear }
    case .accessoryRectangular:
      HStack {
        Image(systemName: "magnifyingglass")
        Text(picked.map { "Search \($0.name)" } ?? "Search").lineLimit(1)
      }
      .widgetURL(url)
      .containerBackground(for: .widget) { Color.clear }
    case .systemMedium:
      VStack(alignment: .leading, spacing: 12) {
        Link(destination: url) { SearchField(look: look, siteName: picked?.name) }
        HStack(spacing: 6) {
          ForEach(Array(s.search.prefix(5).enumerated()), id: \.offset) { _, search in
            if let site = s.site(search.id) {
              Link(destination: s.searchURL(query: nil, site: site.id) ?? url) {
                VStack(spacing: 4) {
                  SiteIcon(site: site, icon: entry.icons[site.id], size: 36)
                  Text(site.name).font(.caption2).foregroundStyle(look.text).lineLimit(1)
                }
                .frame(maxWidth: .infinity)
              }
            }
          }
        }
      }
      .widgetSurface(look)
    default:
      VStack(alignment: .leading, spacing: 10) {
        if let picked {
          SiteIcon(site: picked, icon: entry.icons[picked.id], size: 40)
        } else {
          Image(systemName: "magnifyingglass").font(.title).foregroundStyle(look.accent)
        }
        Spacer(minLength: 0)
        SearchField(look: look, siteName: nil)
      }
      .widgetURL(url)
      .widgetSurface(look)
    }
  }
}

// MARK: - Sites of a webspace

struct SitesWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: "WebSpaceSites", intent: SitesWidgetIntent.self,
      provider: PickProvider<SitesWidgetIntent> { s, pick in s.sites(of: s.spaceOrAll(pick)) }
    ) { entry in
      SitesView(entry: entry)
    }
    .configurationDisplayName("Sites")
    .description("The sites of one webspace.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

struct SitesView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let space = s.spaceOrAll(entry.pick)
    let sites = s.sites(of: space)
    let grid = Self.grid(family)
    VStack(alignment: .leading, spacing: 8) {
      if family != .systemSmall, let space {
        Link(destination: URL(string: space.link) ?? HomeWidgetLinks.search) {
          HStack {
            Text(space.name).font(.headline).foregroundStyle(look.text)
            Spacer()
            Text("\(space.sites.count)").font(.subheadline).foregroundStyle(look.subtext)
          }
        }
      }
      if sites.isEmpty {
        EmptyNote(look: look)
      } else {
        SiteGrid(
          sites: sites, icons: entry.icons, look: look, columns: grid.columns, rows: grid.rows,
          size: grid.size, named: family != .systemSmall)
        Spacer(minLength: 0)
      }
    }
    .widgetSurface(look)
  }

  private static func grid(_ family: WidgetFamily) -> (columns: Int, rows: Int, size: CGFloat) {
    switch family {
    case .systemSmall: return (2, 2, 44)
    case .systemLarge: return (4, 4, 52)
    default: return (4, 2, 44)
    }
  }
}

// MARK: - Library

struct LibraryWidget: Widget {
  static func pick() -> String? { AppGroup.defaults?.string(forKey: AppGroup.libraryWebspaceKey) }

  var body: some WidgetConfiguration {
    StaticConfiguration(
      kind: "WebSpaceLibrary",
      provider: FixedProvider(pick: Self.pick) { s, pick in s.sites(of: s.spaceOrAll(pick ?? s.selected)) }
    ) { entry in
      LibraryView(entry: entry)
    }
    .configurationDisplayName("Library")
    .description("Your webspaces and their sites; tap a webspace to switch.")
    .supportedFamilies([.systemMedium, .systemLarge])
  }
}

struct LibraryView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let space = s.spaceOrAll(entry.pick ?? s.selected)
    let large = family == .systemLarge
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        ForEach(Array(s.webspaces.prefix(large ? 5 : 4).enumerated()), id: \.offset) { _, w in
          let on = w.id == space?.id
          Button(intent: SelectLibraryWebspace(webspaceId: w.id)) {
            Text(w.name)
              .font(.caption.weight(.semibold))
              .lineLimit(1)
              .padding(.horizontal, 10)
              .frame(height: 26)
              .foregroundStyle(on ? look.onAccent : look.text)
              .background(Capsule().fill(on ? look.accent : look.field))
          }
          .buttonStyle(.plain)
        }
        Spacer(minLength: 0)
      }
      let sites = s.sites(of: space)
      if sites.isEmpty {
        EmptyNote(look: look)
      } else {
        SiteGrid(
          sites: sites, icons: entry.icons, look: look, columns: 5, rows: large ? 3 : 1, size: 44)
        Spacer(minLength: 0)
      }
    }
    .widgetSurface(look)
  }
}

// MARK: - One webspace

struct WebspaceWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: "WebSpaceWebspace", intent: WebspaceWidgetIntent.self,
      provider: PickProvider<WebspaceWidgetIntent> { s, pick in s.sites(of: s.spaceOrAll(pick)) }
    ) { entry in
      WebspaceView(entry: entry)
    }
    .configurationDisplayName("Webspace")
    .description("Opens one webspace.")
    .supportedFamilies([.systemSmall, .accessoryRectangular])
  }
}

struct WebspaceView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let space = s.spaceOrAll(entry.pick)
    let url = space.flatMap { URL(string: $0.link) } ?? HomeWidgetLinks.search
    let sites = s.sites(of: space)
    switch family {
    case .accessoryRectangular:
      VStack(alignment: .leading) {
        Text(space?.name ?? "WebSpace").font(.headline).lineLimit(1)
        Text("\(sites.count) sites").font(.caption)
      }
      .widgetURL(url)
      .containerBackground(for: .widget) { Color.clear }
    default:
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: -10) {
          ForEach(Array(sites.prefix(4).enumerated()), id: \.offset) { _, site in
            SiteIcon(site: site, icon: entry.icons[site.id], size: 36)
              .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(look.surface, lineWidth: 2))
          }
        }
        Spacer(minLength: 0)
        Text(space?.name ?? "WebSpace").font(.headline).foregroundStyle(look.text).lineLimit(2)
        Text("\(sites.count) sites").font(.caption).foregroundStyle(look.subtext)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .widgetURL(url)
      .widgetSurface(look)
    }
  }
}

// MARK: - One site

struct SiteWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(
      kind: "WebSpaceSite", intent: SiteWidgetIntent.self,
      provider: PickProvider<SiteWidgetIntent> { s, pick in
        pick.flatMap(s.site).map { [$0] } ?? Array(s.sites.prefix(1))
      }
    ) { entry in
      SiteView(entry: entry)
    }
    .configurationDisplayName("Site")
    .description("Opens one site, with its unread count.")
    .supportedFamilies([.systemSmall, .accessoryCircular])
  }
}

struct SiteView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let site = entry.pick.flatMap(s.site) ?? s.sites.first
    let url = site.flatMap { URL(string: $0.link) } ?? HomeWidgetLinks.search
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        VStack(spacing: 0) {
          Text(site?.letter ?? "?").font(.title3.weight(.semibold))
          if let unread = site?.unread, unread > 0 {
            Text("\(unread)").font(.caption2.weight(.bold))
          }
        }
      }
      .widgetURL(url)
      .containerBackground(for: .widget) { Color.clear }
    default:
      VStack(alignment: .leading, spacing: 6) {
        if let site {
          SiteIcon(site: site, icon: entry.icons[site.id], size: 56)
            .overlay(alignment: .topTrailing) {
              if let unread = site.unread, unread > 0 {
                UnreadBadge(count: unread, look: look).offset(x: 6, y: -6)
              }
            }
          Spacer(minLength: 0)
          Text(site.name).font(.headline).foregroundStyle(look.text).lineLimit(1)
          Text(site.host).font(.caption).foregroundStyle(look.subtext).lineLimit(1)
        } else {
          EmptyNote(look: look)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .widgetURL(url)
      .widgetSurface(look)
    }
  }
}

// MARK: - Unread

struct UnreadWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(
      kind: "WebSpaceUnread",
      provider: FixedProvider(pick: { nil }) { s, _ in s.unread }
    ) { entry in
      UnreadView(entry: entry)
    }
    .configurationDisplayName("Unread")
    .description("The sites with something unread, by their titles' counts.")
    .supportedFamilies([.accessoryInline, .accessoryRectangular, .systemSmall])
  }
}

struct UnreadView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let unread = s.unread
    let url = unread.first.flatMap { URL(string: $0.link) }
    let line = unread.isEmpty
      ? "Nothing unread"
      : unread.prefix(3).map { "\($0.name) \($0.unread ?? 0)" }.joined(separator: " · ")
    switch family {
    case .accessoryInline:
      Label(line, systemImage: "bell")
        .widgetURL(url)
        .containerBackground(for: .widget) { Color.clear }
    case .accessoryRectangular:
      VStack(alignment: .leading, spacing: 1) {
        if unread.isEmpty {
          Text("Nothing unread").font(.headline)
        }
        ForEach(Array(unread.prefix(3).enumerated()), id: \.offset) { _, site in
          HStack {
            Text(site.name).lineLimit(1)
            Spacer()
            Text("\(site.unread ?? 0)").fontWeight(.bold)
          }
          .font(.caption)
        }
      }
      .widgetURL(url)
      .containerBackground(for: .widget) { Color.clear }
    default:
      VStack(alignment: .leading, spacing: 8) {
        Label("Unread", systemImage: "bell.fill").font(.caption.weight(.semibold))
          .foregroundStyle(look.subtext)
        if unread.isEmpty {
          Spacer(minLength: 0)
          Text("Nothing unread").font(.headline).foregroundStyle(look.text)
        }
        ForEach(Array(unread.prefix(3).enumerated()), id: \.offset) { _, site in
          Link(destination: URL(string: site.link) ?? HomeWidgetLinks.search) {
            HStack(spacing: 8) {
              SiteIcon(site: site, icon: entry.icons[site.id], size: 24)
              Text(site.name).font(.caption).foregroundStyle(look.text).lineLimit(1)
              Spacer(minLength: 0)
              UnreadBadge(count: site.unread ?? 0, look: look)
            }
          }
        }
        Spacer(minLength: 0)
      }
      .widgetSurface(look)
    }
  }
}

// MARK: - Control Center (iOS 18)

@available(iOS 18.0, *)
struct SearchControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(kind: "org.codeberg.theoden8.webspace.SearchControl") {
      ControlWidgetButton(action: OpenWidgetLinkIntent(siteId: nil)) {
        Label("Search", systemImage: "magnifyingglass")
      }
    }
    .displayName("Search in WebSpace")
    .description("Opens WebSpace's search.")
  }
}

@available(iOS 18.0, *)
struct SiteControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    AppIntentControlConfiguration(
      kind: "org.codeberg.theoden8.webspace.SiteControl", intent: SiteControlIntent.self
    ) { config in
      ControlWidgetButton(action: OpenWidgetLinkIntent(siteId: config.site?.id)) {
        Label(config.site?.name ?? "Site", systemImage: "globe")
      }
    }
    .displayName("Open a site")
    .description("Opens one of your sites.")
    .promptsForUserConfiguration()
  }
}
