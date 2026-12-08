import Foundation

/// What a share extension hands the app, and how the app reads it back
/// (link-intent-routing LIR-006, LIR-007). Compiled into both Runners and
/// both share extensions, so the two ends of the hand-off are one file.
enum ShareHandoff {
  static let scheme = "webspace"
  static let shareHost = "share"
  static let htmlHost = "openhtml"

  /// `webspace://share?url=<target>`, which an extension opens the app with.
  static func shareUrl(for target: String) -> URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = shareHost
    components.queryItems = [URLQueryItem(name: "url", value: target)]
    return components.url
  }

  /// `webspace://openhtml`: the document rides the App Group container.
  static var htmlUrl: URL? {
    var components = URLComponents()
    components.scheme = scheme
    components.host = htmlHost
    return components.url
  }

  /// The http(s) target a `webspace://share` URL carries, else nil.
  static func target(ofShare url: URL) -> String? {
    guard
      let inner = URLComponents(url: url, resolvingAgainstBaseURL: false)?
        .queryItems?.first(where: { $0.name == "url" })?.value,
      let innerScheme = URL(string: inner)?.scheme?.lowercased(),
      innerScheme == "http" || innerScheme == "https"
    else { return nil }
    return inner
  }

  /// Shared text as a link: the whole text when it is one http(s) URL,
  /// else the first http(s) URL in it.
  static func firstHttpUrl(in text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let url = URL(string: trimmed),
      let scheme = url.scheme?.lowercased(),
      scheme == "http" || scheme == "https"
    {
      return trimmed
    }
    guard let regex = try? NSRegularExpression(pattern: "https?://\\S+", options: []) else {
      return nil
    }
    let range = NSRange(trimmed.startIndex..., in: trimmed)
    guard let match = regex.firstMatch(in: trimmed, options: [], range: range),
      let r = Range(match.range, in: trimmed)
    else {
      return nil
    }
    return String(trimmed[r])
  }

  static func isHtmlName(_ name: String?) -> Bool {
    guard let n = name?.lowercased() else { return false }
    return n.hasSuffix(".html") || n.hasSuffix(".htm") || n.hasSuffix(".xhtml")
  }

  /// Mirrors the Android `guessTitleFrom`: an explicit `<title>`, else the
  /// file name without its extension.
  static func guessTitle(html: String, filename: String?) -> String? {
    let pattern = "<title[^>]*>([\\s\\S]*?)</title>"
    if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
      let range = NSRange(html.startIndex..., in: html)
      if let match = regex.firstMatch(in: html, options: [], range: range),
        match.numberOfRanges > 1,
        let r = Range(match.range(at: 1), in: html)
      {
        let title = html[r].trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
      }
    }
    guard let name = filename else { return nil }
    if let dot = name.lastIndex(of: "."), dot != name.startIndex {
      return String(name[name.startIndex..<dot])
    }
    return name
  }
}
