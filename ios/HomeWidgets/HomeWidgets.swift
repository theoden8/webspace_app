import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Webspace

/// The one home screen and Lock Screen widget (HSW-009), whose face follows
/// its size: in one cell the webspace it is set to, its search on the Lock
/// Screen, and from a row of cells the search field over every webspace's
/// folder, or the search bar alone where its settings say so. A tap on a
/// folder opens it in the widget, its sites growing out of the folder's
/// column to fill it; the back arrow closes it.
struct WebspaceWidget: Widget {
  /// The folder open in every Webspace widget, since an intent is not told
  /// which widget ran it.
  static func opened() -> String? { AppGroup.defaults?.string(forKey: AppGroup.libraryOpenedKey) }

  static func page() -> Int { AppGroup.defaults?.integer(forKey: AppGroup.libraryPageKey) ?? 0 }

  static func openPage() -> Int { AppGroup.defaults?.integer(forKey: AppGroup.libraryOpenPageKey) ?? 0 }

  static func forward() -> Bool { AppGroup.defaults?.object(forKey: AppGroup.libraryForwardKey) as? Bool ?? true }

  static func layout() -> WidgetLayout {
    AppGroup.defaults?.string(forKey: AppGroup.libraryLayoutKey).flatMap(WidgetLayout.init(rawValue:)) ?? .auto
  }

  /// The sites whose icons an entry loads: the webspace a cell shows, and the
  /// page shown of an open folder's sites, or else of the folders.
  static func shown(_ s: HomeWidgetSnapshot, pick: String?, opened: String?, page: Int, layout: WidgetLayout, large: Bool) -> [HomeWidgetSnapshot.Site] {
    let inFolders: [HomeWidgetSnapshot.Site]
    if let space = s.space(opened) {
      let per = OpenFolder.placement(layout, count: s.sites(of: space).count, large: large).per
      inFolders = Paged(s.sites(of: space, room: per), page: page, per: per).items
    } else {
      inFolders = Paged(s.webspaces, page: page, per: FoldersView.placement(layout, count: s.webspaces.count, large: large).per).items
        .flatMap { s.sites(of: $0, room: FolderTile.shows).prefix(FolderTile.shows) }
    }
    var seen = Set<String>()
    return (Array(s.sites(of: s.spaceOrAll(pick), room: FolderTile.shows).prefix(FolderTile.shows)) + inFolders)
      .filter { seen.insert($0.id).inserted }
  }

  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "WebSpace", intent: WebspaceWidgetIntent.self, provider: WebspaceProvider()) { entry in
      WebspaceView(entry: entry)
    }
    .configurationDisplayName("Webspace")
    .description("Your webspaces' folders under a search bar, or the bar alone; in one cell, one webspace.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular])
    .contentMarginsDisabled()
  }
}

struct WebspaceProvider: AppIntentTimelineProvider {
  func placeholder(in context: Context) -> WidgetEntry { .placeholder }

  func snapshot(for configuration: WebspaceWidgetIntent, in context: Context) async -> WidgetEntry {
    Self.entry(configuration, large: context.family == .systemLarge)
  }

  func timeline(for configuration: WebspaceWidgetIntent, in context: Context) async -> Timeline<WidgetEntry> {
    Timeline(entries: [Self.entry(configuration, large: context.family == .systemLarge)], policy: .never)
  }

  static func entry(_ configuration: WebspaceWidgetIntent, large: Bool) -> WidgetEntry {
    let pick = configuration.webspace?.id
    let opened = WebspaceWidget.opened()
    let page = WebspaceWidget.page()
    let openPage = WebspaceWidget.openPage()
    let layout = WebspaceWidget.layout()
    var entry = WidgetEntry.load(pick: pick) {
      WebspaceWidget.shown($0, pick: pick, opened: opened, page: opened == nil ? page : openPage, layout: layout, large: large)
    }
    entry.layout = layout
    entry.search = configuration.search?.id
    entry.opened = opened
    entry.page = page
    entry.openPage = openPage
    entry.forward = WebspaceWidget.forward()
    entry.searchOnly = configuration.shows == .search
    return entry
  }
}

struct WebspaceView: View {
  let entry: WidgetEntry
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetFamily) private var family
  @Environment(\.widgetContentMargins) private var margins

  var body: some View {
    let s = entry.snapshot
    let look = Look.of(s, scheme: scheme)
    let space = s.spaceOrAll(entry.pick)
    let link = space.flatMap { URL(string: $0.link) } ?? HomeWidgetLinks.search
    let search = s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search
    let sites = s.sites(of: space, room: FolderTile.shows)
    if entry.searchOnly && family != .accessoryCircular && family != .accessoryRectangular {
      SearchBarView(entry: entry, look: look).padding(margins)
    } else {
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
        .padding(margins)
        .widgetURL(link)
        .widgetSurface(look)
      default:
        ZStack {
          Button(intent: StayInWidget()) {
            Color.clear.contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          FoldersView(entry: entry, look: look, large: family == .systemLarge)
            .padding(margins)
        }
      }
    }
  }
}

/// The search bar alone, at any size the home screen offers.
struct SearchBarView: View {
  let entry: WidgetEntry
  let look: Look

  var body: some View {
    let s = entry.snapshot
    SearchField(look: look, siteName: entry.search.flatMap(s.site)?.name)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .widgetURL(s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search)
      .widgetSurface(look)
  }
}

/// The search field over every webspace's folder, one of them open over the
/// rest.
struct FoldersView: View {
  static func placement(_ layout: WidgetLayout, count: Int, large: Bool) -> Placement {
    Placement.of(layout, count: count, across: 4, down: large ? 3 : 1, rowsDown: large ? 6 : 2)
  }

  let entry: WidgetEntry
  let look: Look
  let large: Bool

  var body: some View {
    let s = entry.snapshot
    let placement = Self.placement(entry.layout, count: s.webspaces.count, large: large)
    let columns = placement.columns
    let opened = s.space(entry.opened)
    let folders = Paged(s.webspaces, page: entry.page, per: placement.per)
    let searchSite = entry.search.flatMap(s.site)
    ZStack(alignment: .top) {
      if let opened {
        let column = folders.items.firstIndex { $0.id == opened.id }.map { $0 % columns } ?? columns / 2
        OpenFolder(space: opened, snapshot: s, icons: entry.icons, look: look, large: large, page: entry.openPage, forward: entry.forward, layout: entry.layout,
                   search: s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search)
          .id(opened.id)
          .transition(
            .scale(scale: 0.2, anchor: UnitPoint(x: (CGFloat(column) + 0.5) / CGFloat(columns), y: 0.6))
              .combined(with: .opacity))
      } else {
        VStack(alignment: .leading, spacing: 10) {
          HStack(spacing: 6) {
            Link(destination: s.searchURL(query: nil, site: entry.search) ?? HomeWidgetLinks.search) {
              SearchField(look: look, siteName: searchSite?.name)
            }
            LayoutButton(layout: entry.layout, look: look)
            PageArrows(paged: folders, inFolder: false, look: look)
          }
          Group {
            switch placement.form {
            case .icons:
              FolderGrid(folders: folders.items, snapshot: s, icons: entry.icons, look: look, columns: columns)
            case .rows:
              Placed(items: folders.items, placement: placement) { space in
                Button(intent: OpenLibraryFolder(webspaceId: space.id)) {
                  FolderRow(space: space, snapshot: s, icons: entry.icons, look: look)
                }
                .buttonStyle(.plain)
              }
            }
          }
          .id(folders.page)
          .transition(.turn(forward: entry.forward))
          .id(placement)
          .transition(.opacity)
        }
        .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(.smooth(duration: 0.3), value: opened?.id)
    .animation(.smooth(duration: 0.3), value: entry.page)
    .animation(.smooth(duration: 0.3), value: entry.openPage)
    .animation(.smooth(duration: 0.3), value: entry.layout)
    .widgetSurface(look)
  }
}

/// One page of what a widget shows, since it does not scroll: a page past the
/// last shows the last.
struct Paged<T> {
  let items: [T]
  let page: Int
  let pages: Int

  init(_ all: [T], page: Int, per: Int) {
    pages = max(1, (all.count + per - 1) / per)
    self.page = min(max(0, page), pages - 1)
    items = Array(all.dropFirst(self.page * per).prefix(per))
  }
}

/// How the Webspace widget lays out folders and sites, as Android's widget
/// does: Automatic in rows while they fit a page, one then two across, else icons.
enum WidgetLayout: String, CaseIterable {
  case auto, grid, list

  var next: WidgetLayout {
    let all = Self.allCases
    return all[(all.firstIndex(of: self)! + 1) % all.count]
  }

  var symbol: String {
    switch self {
    case .auto: return "rectangle.grid.1x2"
    case .grid: return "square.grid.2x2"
    case .list: return "list.bullet"
    }
  }

  var label: String {
    switch self {
    case .auto: return "Automatic"
    case .grid: return "Grid"
    case .list: return "List"
    }
  }
}

enum WidgetForm: Hashable {
  case rows, icons
}

/// Where a page's items go: as icons or rows, how many across and down.
struct Placement: Hashable {
  let form: WidgetForm
  let columns: Int
  let rows: Int
  var per: Int { columns * rows }

  static func of(_ layout: WidgetLayout, count: Int, across: Int, down: Int, rowsDown: Int) -> Placement {
    switch layout {
    case .grid:
      return Placement(form: .icons, columns: across, rows: down)
    case .list:
      return Placement(form: .rows, columns: 1, rows: rowsDown)
    case .auto:
      for columns in 1...2 where count <= columns * rowsDown {
        return Placement(form: .rows, columns: columns, rows: rowsDown)
      }
      return Placement(form: .icons, columns: across, rows: down)
    }
  }
}

/// Items in a page's rows, `placement.columns` across.
struct Placed<Item, Cell: View>: View {
  let items: [Item]
  let placement: Placement
  @ViewBuilder let cell: (Item) -> Cell

  var body: some View {
    VStack(spacing: 6) {
      ForEach(0..<max(1, (items.count + placement.columns - 1) / placement.columns), id: \.self) { row in
        HStack(spacing: 10) {
          ForEach(0..<placement.columns, id: \.self) { col in
            let i = row * placement.columns + col
            if i < items.count {
              cell(items[i])
            } else {
              Color.clear.frame(maxWidth: .infinity, maxHeight: 32)
            }
          }
        }
      }
    }
  }
}

/// The button that turns the widget's layout: Automatic, Grid, List.
struct LayoutButton: View {
  let layout: WidgetLayout
  let look: Look

  var body: some View {
    Button(intent: CycleLibraryLayout()) {
      Image(systemName: layout.symbol)
        .font(.body.weight(.semibold))
        .frame(width: 34, height: 34)
        .background(Circle().fill(look.field))
        .foregroundStyle(look.text)
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Layout: \(layout.label)")
  }
}

/// A webspace in a row: its folder small, its name, how many sites it holds.
struct FolderRow: View {
  let space: HomeWidgetSnapshot.Space
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look

  var body: some View {
    HStack(spacing: 8) {
      FolderTile(space: space, snapshot: snapshot, icons: icons, look: look, size: 32, named: false)
      Text(space.name).font(.subheadline.weight(.medium)).foregroundStyle(look.text).lineLimit(1)
      Spacer(minLength: 0)
      Text("\(snapshot.sites(of: space).count)").font(.caption.monospacedDigit()).foregroundStyle(look.subtext)
    }
    .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
    .contentShape(Rectangle())
  }
}

/// A site in a row: its icon, its name, its unread count.
struct SiteRow: View {
  let site: HomeWidgetSnapshot.Site
  let icon: UIImage?
  let look: Look

  var body: some View {
    Link(destination: URL(string: site.link) ?? HomeWidgetLinks.search) {
      HStack(spacing: 8) {
        SiteIcon(site: site, icon: icon, size: 32)
          .overlay(alignment: .bottomTrailing) {
            if site.running {
              Circle().fill(look.accent).frame(width: 8, height: 8)
                .overlay(Circle().stroke(look.surface, lineWidth: 2))
                .offset(x: 2, y: 2)
            }
          }
        Text(site.name).font(.subheadline.weight(.medium)).foregroundStyle(look.text).lineLimit(1)
        Spacer(minLength: 0)
        if let unread = site.unread, unread > 0 {
          UnreadBadge(count: unread, look: look)
        }
      }
      .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
    }
  }
}

extension AnyTransition {
  /// A new page comes in from the side it was turned toward. The page it
  /// replaces fades: its removal is the transition it was drawn with, which
  /// knows nothing of this turn's direction.
  static func turn(forward: Bool) -> AnyTransition {
    .asymmetric(insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity), removal: .opacity)
  }
}

/// The arrows that turn a widget's page, shown only when there is more than one.
struct PageArrows<T>: View {
  let paged: Paged<T>
  let inFolder: Bool
  let look: Look

  var body: some View {
    if paged.pages > 1 {
      HStack(spacing: 0) {
        arrow("chevron.backward", to: max(0, paged.page - 1), forward: false, on: paged.page > 0)
        Button(intent: TurnLibraryPage(page: (paged.page + 1) % paged.pages, inFolder: inFolder, forward: true)) {
          Text("\(paged.page + 1)/\(paged.pages)").font(.footnote.monospacedDigit()).foregroundStyle(look.subtext)
            .frame(minWidth: 28, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        arrow("chevron.forward", to: min(paged.pages - 1, paged.page + 1), forward: true, on: paged.page < paged.pages - 1)
      }
    }
  }

  private func arrow(_ symbol: String, to page: Int, forward: Bool, on: Bool) -> some View {
    Button(intent: TurnLibraryPage(page: page, inFolder: inFolder, forward: forward)) {
      Image(systemName: symbol)
        .font(.body.weight(.semibold))
        .frame(width: 34, height: 34)
        .background(Circle().fill(look.field).opacity(on ? 1 : 0.4))
        .foregroundStyle(on ? look.text : look.subtext.opacity(0.4))
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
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
  var named = true

  var body: some View {
    let sites = Array(snapshot.sites(of: space, room: Self.shows).prefix(Self.shows))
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
      if named {
        Text(space.name).font(.caption2).foregroundStyle(look.text).lineLimit(1)
      }
    }
    .frame(maxWidth: named ? .infinity : size)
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

/// An open folder: the widget given over to its sites, a page at a time,
/// with a way back to the folders.
struct OpenFolder: View {
  static func placement(_ layout: WidgetLayout, count: Int, large: Bool) -> Placement {
    Placement.of(layout, count: count, across: 5, down: large ? 4 : 1, rowsDown: large ? 6 : 2)
  }

  let space: HomeWidgetSnapshot.Space
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look
  let large: Bool
  let page: Int
  let forward: Bool
  let layout: WidgetLayout
  /// Where the search goes: the search field gives way to the folder, so
  /// its header keeps a way to it.
  let search: URL

  var body: some View {
    let placement = Self.placement(layout, count: snapshot.sites(of: space).count, large: large)
    let sites = Paged(snapshot.sites(of: space, room: placement.per), page: page, per: placement.per)
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 0) {
        Button(intent: CloseLibraryFolder()) {
          HStack(spacing: 6) {
            Image(systemName: "chevron.backward")
            Text(space.name).lineLimit(1)
            Spacer(minLength: 0)
          }
          .font(.subheadline.weight(.semibold))
          .foregroundStyle(look.text)
          .frame(height: 44)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        Link(destination: search) {
          Image(systemName: "magnifyingglass")
            .font(.body.weight(.semibold))
            .frame(width: 34, height: 34)
            .background(Circle().fill(look.field))
            .foregroundStyle(look.text)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        LayoutButton(layout: layout, look: look)
        PageArrows(paged: sites, inFolder: true, look: look)
      }
      if sites.items.isEmpty {
        EmptyNote(look: look)
      } else {
        Group {
          switch placement.form {
          case .icons:
            SiteGrid(sites: sites.items, icons: icons, look: look, columns: placement.columns, rows: placement.rows, size: 44)
          case .rows:
            Placed(items: sites.items, placement: placement) { site in
              SiteRow(site: site, icon: icons[site.id], look: look)
            }
          }
        }
        .id(sites.page)
        .transition(.turn(forward: forward))
        .id(placement)
        .transition(.opacity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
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
