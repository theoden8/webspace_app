import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Webspace

/// The one home screen and Lock Screen widget (HSW-009), whose face follows
/// its size: in one cell the webspace it is set to, its search on the Lock
/// Screen, and from a row of cells the search field over every webspace's
/// folder. A tap on a folder opens it in the widget, its sites growing out of
/// the folder's column over the folders, which stay behind them dimmed; the
/// back arrow closes it.
struct WebspaceWidget: Widget {
  /// The folder open in every Webspace widget, since an intent is not told
  /// which widget ran it.
  static func opened() -> String? { AppGroup.defaults?.string(forKey: AppGroup.libraryOpenedKey) }

  /// The sites whose icons an entry loads: the webspace a cell shows, and an
  /// open folder's sites or else the few each folder shows.
  static func shown(_ s: HomeWidgetSnapshot, pick: String?, opened: String?) -> [HomeWidgetSnapshot.Site] {
    let inFolders: [HomeWidgetSnapshot.Site] = s.space(opened).map { s.sites(of: $0) }
      ?? s.webspaces.flatMap { s.sites(of: $0).prefix(FolderTile.shows) }
    var seen = Set<String>()
    return (Array(s.sites(of: s.spaceOrAll(pick)).prefix(FolderTile.shows)) + inFolders)
      .filter { seen.insert($0.id).inserted }
  }

  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "WebSpace", intent: WebspaceWidgetIntent.self, provider: WebspaceProvider()) { entry in
      WebspaceView(entry: entry)
    }
    .configurationDisplayName("Webspace")
    .description("Your webspaces' folders under a search field; in one cell, one webspace.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
  }
}

struct WebspaceProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> WidgetEntry { .placeholder }

  func snapshot(for configuration: WebspaceWidgetIntent, in context: Context) async -> WidgetEntry {
    Self.entry(configuration)
  }

  func timeline(for configuration: WebspaceWidgetIntent, in context: Context) async -> Timeline<WidgetEntry> {
    Timeline(entries: [Self.entry(configuration)], policy: .never)
  }

  static func entry(_ configuration: WebspaceWidgetIntent) -> WidgetEntry {
    let pick = configuration.webspace?.id
    let opened = WebspaceWidget.opened()
    var entry = WidgetEntry.load(pick: pick) { WebspaceWidget.shown($0, pick: pick, opened: opened) }
    entry.search = configuration.search?.id
    entry.opened = opened
    return entry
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
    let link = space.flatMap { URL(string: $0.link) } ?? HomeWidgetLinks.search
    let search = s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search
    let sites = s.sites(of: space)
    switch family {
    case .accessoryCircular:
      ZStack {
        AccessoryWidgetBackground()
        Image(systemName: "magnifyingglass").font(.title2)
      }
      .widgetURL(search)
      .containerBackground(for: .widget) { Color.clear }
    case .accessoryRectangular:
      VStack(alignment: .leading) {
        Text(space?.name ?? "WebSpace").font(.headline).lineLimit(1)
        Text("\(sites.count) sites").font(.caption)
      }
      .widgetURL(link)
      .containerBackground(for: .widget) { Color.clear }
    case .systemSmall:
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: -10) {
          ForEach(Array(sites.prefix(FolderTile.shows).enumerated()), id: \.offset) { _, site in
            SiteIcon(site: site, icon: entry.icons[site.id], size: 36)
              .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(look.surface, lineWidth: 2))
          }
        }
        Spacer(minLength: 0)
        Text(space?.name ?? "WebSpace").font(.headline).foregroundStyle(look.text).lineLimit(2)
        Text("\(sites.count) sites").font(.caption).foregroundStyle(look.subtext)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .widgetURL(link)
      .widgetSurface(look)
    default:
      FoldersView(entry: entry, look: look, large: family == .systemLarge)
    }
  }
}

/// The search field over every webspace's folder, one of them open over the
/// rest.
struct FoldersView: View {
  let entry: WidgetEntry
  let look: Look
  let large: Bool

  var body: some View {
    let s = entry.snapshot
    let columns = 4
    let folders = Array(s.webspaces.prefix(large ? columns * 3 : columns))
    let opened = s.space(entry.opened)
    let searchSite = entry.search.flatMap(s.site)
    VStack(alignment: .leading, spacing: 10) {
      Link(destination: s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search) {
        SearchField(look: look, siteName: searchSite?.name)
      }
      ZStack(alignment: .top) {
        FolderGrid(folders: folders, snapshot: s, icons: entry.icons, look: look, columns: columns)
          .opacity(opened == nil ? 1 : 0.25)
        if let opened {
          let column = folders.firstIndex { $0.id == opened.id }.map { $0 % columns } ?? columns / 2
          OpenFolder(space: opened, snapshot: s, icons: entry.icons, look: look, rows: large ? 3 : 1)
            .id(opened.id)
            .transition(
              .scale(scale: 0.2, anchor: UnitPoint(x: (CGFloat(column) + 0.5) / CGFloat(columns), y: 0.2))
                .combined(with: .opacity))
        }
      }
      .frame(maxHeight: .infinity, alignment: .top)
      .animation(.smooth(duration: 0.3), value: opened?.id)
    }
    .widgetSurface(look)
  }
}

/// A webspace's folder: a plate holding its first sites' icons, its name below.
struct FolderTile: View {
  static let shows = 4

  let space: HomeWidgetSnapshot.Space
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look
  let size: CGFloat

  var body: some View {
    let sites = Array(snapshot.sites(of: space).prefix(Self.shows))
    let inner = (size - 10) / 2
    VStack(spacing: 4) {
      VStack(spacing: 2) {
        ForEach(0..<2, id: \.self) { row in
          HStack(spacing: 2) {
            ForEach(0..<2, id: \.self) { col in
              let i = row * 2 + col
              if i < sites.count {
                SiteIcon(site: sites[i], icon: icons[sites[i].id], size: inner)
              } else {
                Color.clear.frame(width: inner, height: inner)
              }
            }
          }
        }
      }
      .padding(3)
      .frame(width: size, height: size)
      .background(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous).fill(look.field))
      Text(space.name).font(.caption2).foregroundStyle(look.text).lineLimit(1)
    }
    .frame(maxWidth: .infinity)
  }
}

struct FolderGrid: View {
  let folders: [HomeWidgetSnapshot.Space]
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look
  let columns: Int

  var body: some View {
    VStack(spacing: 8) {
      ForEach(0..<max(1, (folders.count + columns - 1) / columns), id: \.self) { row in
        HStack(spacing: 6) {
          ForEach(0..<columns, id: \.self) { col in
            let i = row * columns + col
            if i < folders.count {
              Button(intent: OpenLibraryFolder(webspaceId: folders[i].id)) {
                FolderTile(space: folders[i], snapshot: snapshot, icons: icons, look: look, size: 44)
              }
              .buttonStyle(.plain)
            } else {
              Color.clear.frame(maxWidth: .infinity, maxHeight: 44)
            }
          }
        }
      }
    }
  }
}

/// An open folder: a card of its sites over the folders, with a way back.
struct OpenFolder: View {
  let space: HomeWidgetSnapshot.Space
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look
  let rows: Int

  var body: some View {
    let sites = snapshot.sites(of: space)
    VStack(alignment: .leading, spacing: 6) {
      Button(intent: CloseLibraryFolder()) {
        HStack(spacing: 6) {
          Image(systemName: "chevron.backward")
          Text(space.name).lineLimit(1)
          Spacer(minLength: 0)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(look.text)
        .frame(height: 20)
      }
      .buttonStyle(.plain)
      if sites.isEmpty {
        EmptyNote(look: look)
      } else {
        SiteGrid(sites: sites, icons: icons, look: look, columns: 5, rows: rows, size: 40)
      }
    }
    .padding(8)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(look.surface))
    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(look.field, lineWidth: 1))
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
