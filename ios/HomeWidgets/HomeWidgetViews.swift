import SwiftUI
import WidgetKit

extension Color {
  init(argb: UInt32) {
    self.init(
      .sRGB,
      red: Double((argb >> 16) & 0xFF) / 255,
      green: Double((argb >> 8) & 0xFF) / 255,
      blue: Double(argb & 0xFF) / 255,
      opacity: Double((argb >> 24) & 0xFF) / 255)
  }
}

/// A widget's colours: the app's theme, else the device's dark mode; the
/// palettes themselves are the Dart side's.
struct Look {
  let surface: Color
  let field: Color
  let text: Color
  let subtext: Color
  let accent: Color
  let onAccent: Color

  init(_ p: HomeWidgetSnapshot.Palette) {
    surface = Color(argb: p.surface)
    field = Color(argb: p.field)
    text = Color(argb: p.text)
    subtext = Color(argb: p.subtext)
    accent = Color(argb: p.accent)
    onAccent = Color(argb: p.onAccent)
  }

  static func of(_ snapshot: HomeWidgetSnapshot, scheme: ColorScheme) -> Look {
    switch snapshot.theme {
    case "light": return Look(snapshot.palette.light)
    case "dark": return Look(snapshot.palette.dark)
    default: return Look(scheme == .dark ? snapshot.palette.dark : snapshot.palette.light)
    }
  }
}

/// What every widget draws from: the snapshot, the icons it shows, and the
/// webspace, site or search site it was set to.
struct WidgetEntry: TimelineEntry {
  let date: Date
  let snapshot: HomeWidgetSnapshot
  let icons: [String: UIImage]
  let pick: String?
  var search: String? = nil
  var opened: String? = nil
  /// The page of the folders, kept while one is open.
  var page = 0
  /// The page of the open folder's sites.
  var openPage = 0
  /// Whether the last page turn went forward, the side a new page comes in from.
  var forward = true
  var layout = WidgetLayout.auto
  var searchOnly = false

  static let iconSide: CGFloat = 64
  /// A widget shows at most this many sites; their icons are all it loads.
  static let iconCap = 24

  static func load(pick: String?, sites: (HomeWidgetSnapshot) -> [HomeWidgetSnapshot.Site]) -> WidgetEntry {
    let snapshot = HomeWidgetFiles.read()
    var icons: [String: UIImage] = [:]
    for site in sites(snapshot).prefix(iconCap) {
      icons[site.id] = HomeWidgetFiles.icon(site.id, side: iconSide)
    }
    return WidgetEntry(date: Date(), snapshot: snapshot, icons: icons, pick: pick)
  }

  static let placeholder = WidgetEntry(date: Date(), snapshot: .empty, icons: [:], pick: nil)
}

/// A site's icon on a rounded plate, or its letter on its colour when it has none.
struct SiteIcon: View {
  let site: HomeWidgetSnapshot.Site
  let icon: UIImage?
  let size: CGFloat

  var body: some View {
    ZStack {
      if let icon {
        Color.white
        Image(uiImage: icon).resizable().scaledToFit().padding(size * 0.14)
      } else {
        Color(argb: site.color)
        Text(site.letter)
          .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
          .foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
  }
}

struct UnreadBadge: View {
  let count: Int
  let look: Look

  var body: some View {
    Text(count > 99 ? "99+" : "\(count)")
      .font(.system(size: 11, weight: .bold, design: .rounded))
      .foregroundStyle(look.onAccent)
      .padding(.horizontal, 5)
      .frame(minWidth: 18, minHeight: 18)
      .background(Capsule().fill(look.accent))
  }
}

/// A site in a grid: its icon, its unread count, a dot while it runs, its name.
struct SiteCell: View {
  let site: HomeWidgetSnapshot.Site
  let icon: UIImage?
  let look: Look
  let size: CGFloat
  var named = true

  var body: some View {
    Link(destination: URL(string: site.link) ?? HomeWidgetLinks.search) {
      VStack(spacing: 4) {
        SiteIcon(site: site, icon: icon, size: size)
          .overlay(alignment: .topTrailing) {
            if let unread = site.unread, unread > 0 {
              UnreadBadge(count: unread, look: look).offset(x: 6, y: -6)
            }
          }
          .overlay(alignment: .bottomTrailing) {
            if site.running {
              Circle().fill(look.accent).frame(width: 8, height: 8)
                .overlay(Circle().stroke(look.surface, lineWidth: 2))
                .offset(x: 2, y: 2)
            }
          }
        if named {
          Text(site.name).font(.caption2).foregroundStyle(look.text).lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity)
    }
  }
}

/// Sites in rows of `columns`, at most `rows` of them, in the app's order.
struct SiteGrid: View {
  let sites: [HomeWidgetSnapshot.Site]
  let icons: [String: UIImage]
  let look: Look
  let columns: Int
  let rows: Int
  let size: CGFloat
  var named = true

  var body: some View {
    let shown = Array(sites.prefix(columns * rows))
    VStack(spacing: 8) {
      ForEach(0..<max(1, (shown.count + columns - 1) / columns), id: \.self) { row in
        HStack(spacing: 6) {
          ForEach(0..<columns, id: \.self) { col in
            let i = row * columns + col
            if i < shown.count {
              SiteCell(site: shown[i], icon: icons[shown[i].id], look: look, size: size, named: named)
            } else {
              Color.clear.frame(maxWidth: .infinity, maxHeight: size)
            }
          }
        }
      }
    }
  }
}

struct EmptyNote: View {
  let look: Look

  var body: some View {
    Text("Open WebSpace to add sites")
      .font(.footnote)
      .foregroundStyle(look.subtext)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// The field a search widget shows: a tap opens the app's search, since a
/// widget takes no typing.
struct SearchField: View {
  let look: Look
  let siteName: String?

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
      Text(siteName.map { "Search \($0)" } ?? "Search or address")
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .font(.subheadline)
    .foregroundStyle(look.subtext)
    .padding(.horizontal, 12)
    .frame(height: 40)
    .background(Capsule().fill(look.field))
  }
}

extension View {
  func widgetSurface(_ look: Look) -> some View {
    containerBackground(for: .widget) { look.surface }
  }
}
