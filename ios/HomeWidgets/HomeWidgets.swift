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

  static func turn() -> PageTurn? { AppGroup.defaults?.string(forKey: AppGroup.libraryTurnKey).flatMap(PageTurn.init(rawValue:)) }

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
    entry.turn = WebspaceWidget.turn()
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
        OpenFolder(space: opened, snapshot: s, icons: entry.icons, look: look, large: large, page: entry.openPage, turn: entry.turn, layout: entry.layout,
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
          Morphing(items: folders.items, placement: placement) { space, cell in
            Button(intent: OpenLibraryFolder(webspaceId: space.id)) {
              FolderCell(space: space, snapshot: s, icons: entry.icons, look: look, form: placement.form, cell: cell)
            }
            .buttonStyle(.plain)
          }
          .id(folders.page)
          .transition(.turn(entry.turn))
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

extension HomeWidgetSnapshot.Space: Identifiable {}
extension HomeWidgetSnapshot.Site: Identifiable {}

/// Items placed by position and known by id, so a change of layout moves each
/// one from its place in one to its place in the other, as the app's library
/// morphs between its layouts, where a widget would otherwise swap two views.
struct Morphing<Item: Identifiable, Cell: View>: View {
  static var iconCell: CGFloat { 62 }
  static var rowCell: CGFloat { 32 }

  let items: [Item]
  let placement: Placement
  @ViewBuilder let cell: (Item, CGSize) -> Cell

  var body: some View {
    GeometryReader { geo in
      let gap: CGFloat = placement.form == .icons ? 6 : 10
      let width = (geo.size.width - gap * CGFloat(placement.columns - 1)) / CGFloat(placement.columns)
      let height = placement.form == .icons ? Self.iconCell : Self.rowCell
      let pitch = height + (placement.form == .icons ? 8 : 6)
      ZStack(alignment: .topLeading) {
        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
          cell(item, CGSize(width: width, height: height))
            .frame(width: width, height: height, alignment: .topLeading)
            .offset(x: CGFloat(i % placement.columns) * (width + gap), y: CGFloat(i / placement.columns) * pitch)
        }
      }
      .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
    }
  }
}

/// A webspace's folder in either form: the plate, its name below it as an
/// icon or beside it in a row, with its count; each part moves between them.
struct FolderCell: View {
  let space: HomeWidgetSnapshot.Space
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let look: Look
  let form: WidgetForm
  let cell: CGSize

  var body: some View {
    let icon = form == .icons
    let plate: CGFloat = icon ? 44 : 32
    ZStack(alignment: .topLeading) {
      FolderTile(space: space, snapshot: snapshot, icons: icons, look: look, size: plate, named: false)
        .frame(width: plate, height: plate)
        .offset(x: icon ? (cell.width - plate) / 2 : 0)
      Text(space.name)
        .font(icon ? .caption2 : .subheadline.weight(.medium))
        .foregroundStyle(look.text)
        .lineLimit(1)
        .frame(width: icon ? cell.width : max(0, cell.width - plate - 40), height: icon ? 14 : plate, alignment: icon ? .center : .leading)
        .offset(x: icon ? 0 : plate + 8, y: icon ? plate + 4 : 0)
      Text("\(snapshot.sites(of: space).count)")
        .font(.caption.monospacedDigit())
        .foregroundStyle(look.subtext)
        .frame(width: 28, height: plate, alignment: .trailing)
        .offset(x: cell.width - 28)
        .opacity(icon ? 0 : 1)
    }
    .frame(width: cell.width, height: cell.height, alignment: .topLeading)
    .contentShape(Rectangle())
  }
}

/// A site in either form: its icon, its name below it or beside it, its
/// unread count on the icon's corner or at the row's end.
struct SiteMorphCell: View {
  let site: HomeWidgetSnapshot.Site
  let icon: UIImage?
  let look: Look
  let form: WidgetForm
  let cell: CGSize

  var body: some View {
    let big = form == .icons
    let side: CGFloat = big ? 44 : 32
    let iconX = big ? (cell.width - side) / 2 : 0
    Link(destination: URL(string: site.link) ?? HomeWidgetLinks.search) {
      ZStack(alignment: .topLeading) {
        SiteIcon(site: site, icon: icon, size: side)
          .overlay(alignment: .bottomTrailing) {
            if site.running {
              Circle().fill(look.accent).frame(width: 8, height: 8)
                .overlay(Circle().stroke(look.surface, lineWidth: 2))
                .offset(x: 2, y: 2)
            }
          }
          .offset(x: iconX)
        Text(site.name)
          .font(big ? .caption2 : .subheadline.weight(.medium))
          .foregroundStyle(look.text)
          .lineLimit(1)
          .frame(width: big ? cell.width : max(0, cell.width - side - 44), height: big ? 14 : side, alignment: big ? .center : .leading)
          .offset(x: big ? 0 : side + 8, y: big ? side + 4 : 0)
        if let unread = site.unread, unread > 0 {
          UnreadBadge(count: unread, look: look)
            .offset(x: big ? iconX + side - 12 : cell.width - 30, y: big ? -6 : (side - 18) / 2)
        }
      }
      .frame(width: cell.width, height: cell.height, alignment: .topLeading)
    }
  }
}

/// Which way the widget's last page turn went.
enum PageTurn: String {
  case forward, back
}

extension AnyTransition {
  /// A new page comes in from the side it was turned toward. The page it
  /// replaces fades: its removal is the transition it was drawn with, which
  /// knows nothing of this turn's direction.
  /// A view that appears for any other change (a folder opened or closed, a
  /// layout turned) comes with its container and is not turned as well.
  static func turn(_ turn: PageTurn?) -> AnyTransition {
    guard let turn else { return .identity }
    return .asymmetric(insertion: .move(edge: turn == .forward ? .trailing : .leading).combined(with: .opacity), removal: .opacity)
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
  let turn: PageTurn?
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
        Morphing(items: sites.items, placement: placement) { site, cell in
          SiteMorphCell(site: site, icon: icons[site.id], look: look, form: placement.form, cell: cell)
        }
        .id(sites.page)
        .transition(.turn(turn))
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
