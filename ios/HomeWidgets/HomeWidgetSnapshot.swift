import Foundation

/// What the app last told the home widgets (HSW-001), read whole from the one
/// file the app replaces whole. Every fact a widget draws, and the link a tap
/// on it sends, is decided on the Dart side (`home_widget_engine.dart`); this
/// only reads it, as the Android reader does (HSW-008). Plain Foundation, so
/// `tool/swift_tests` runs its test on Linux.
struct HomeWidgetSnapshot: Decodable, Equatable {
  static let version = 2

  struct Palette: Decodable, Equatable {
    let surface: UInt32
    let field: UInt32
    let text: UInt32
    let subtext: UInt32
    let accent: UInt32
    let onAccent: UInt32
  }

  struct Palettes: Decodable, Equatable {
    let light: Palette
    let dark: Palette
  }

  struct Site: Decodable, Equatable {
    let id: String
    let name: String
    let host: String
    /// Lowercased name and host: what typed text is looked for in.
    let match: String
    let letter: String
    let color: UInt32
    let running: Bool
    let unread: Int?
    let link: String
  }

  /// A webspace and its sites in display order; `all` is the All webspace.
  struct Space: Decodable, Equatable {
    let id: String
    let name: String
    let all: Bool
    let sites: [String]
    /// The same sites most recently used first, absent from older apps.
    var recent: [String]? = nil
    let link: String
  }

  /// A site a search can run in.
  struct Search: Decodable, Equatable {
    let id: String
    let web: Bool
  }

  let theme: String
  let palette: Palettes
  let selected: String?
  let searchLink: String
  let sites: [Site]
  let webspaces: [Space]
  let search: [Search]

  enum CodingKeys: String, CodingKey {
    case v, theme, palette, selected, searchLink, sites, webspaces, search
  }

  init(
    theme: String, palette: Palettes, selected: String?, searchLink: String,
    sites: [Site], webspaces: [Space], search: [Search]
  ) {
    self.theme = theme
    self.palette = palette
    self.selected = selected
    self.searchLink = searchLink
    self.sites = sites
    self.webspaces = webspaces
    self.search = search
  }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    let v = try c.decode(Int.self, forKey: .v)
    guard v == Self.version else {
      throw DecodingError.dataCorruptedError(
        forKey: .v, in: c, debugDescription: "snapshot version \(v), reader \(Self.version)")
    }
    theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "system"
    palette = try c.decodeIfPresent(Palettes.self, forKey: .palette) ?? Self.defaultPalettes
    selected = try c.decodeIfPresent(String.self, forKey: .selected)
    searchLink = try c.decodeIfPresent(String.self, forKey: .searchLink) ?? "webspace://search"
    sites = try c.decodeIfPresent([Site].self, forKey: .sites) ?? []
    webspaces = try c.decodeIfPresent([Space].self, forKey: .webspaces) ?? []
    search = try c.decodeIfPresent([Search].self, forKey: .search) ?? []
  }

  static let defaultPalettes = Palettes(
    light: Palette(
      surface: 0xFFFB_FCFE, field: 0xFFF0_F3F8, text: 0xFF1D_232C, subtext: 0xFF6B_7482,
      accent: 0xFF6B_8DD6, onAccent: 0xFFFF_FFFF),
    dark: Palette(
      surface: 0xFF17_1B22, field: 0xFF25_2C36, text: 0xFFE6_EAF0, subtext: 0xFF9A_A3B0,
      accent: 0xFF6B_8DD6, onAccent: 0xFFFF_FFFF))

  static let empty = HomeWidgetSnapshot(
    theme: "system", palette: defaultPalettes, selected: nil, searchLink: "webspace://search",
    sites: [], webspaces: [], search: [])

  func site(_ id: String) -> Site? { sites.first { $0.id == id } }

  func space(_ id: String?) -> Space? { webspaces.first { $0.id == id } }

  /// The webspace a widget set to `id` shows: that one, else All.
  func spaceOrAll(_ id: String?) -> Space? {
    space(id) ?? webspaces.first { $0.all } ?? webspaces.first
  }

  /// A webspace's sites in the app's order, or most recently used first
  /// when there are more than `room` of them, so what a widget shows of a
  /// list it cannot hold whole is what the user opens most (HSW-009).
  func sites(of space: Space?, room: Int = .max) -> [Site] {
    guard let space else { return sites }
    let ids = space.sites.count > room ? (space.recent ?? space.sites) : space.sites
    return ids.compactMap(site)
  }

  /// Sites with an unread count, in the app's order.
  var unread: [Site] { sites.filter { ($0.unread ?? 0) > 0 } }

  /// The search link with what was typed and the site it runs in; the app
  /// decides whether it is an address or a search (HSW-007).
  func searchURL(query: String?, site: String?) -> URL? {
    guard var parts = URLComponents(string: searchLink) else { return nil }
    var items = parts.queryItems ?? []
    if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
    if let site { items.append(URLQueryItem(name: "site", value: site)) }
    parts.queryItems = items.isEmpty ? nil : items
    return parts.url
  }

  /// A site id names a file only as the app minted it: no path in it.
  static func safeName(_ id: String) -> Bool {
    !id.isEmpty && id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
  }
}
