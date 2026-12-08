import Foundation

/// A site as the App Group lists it for the Shortcuts picker: live in
/// `shortcut_sites`, deleted in `shortcut_tombstones` (HS-014).
struct SiteRecord: Equatable {
  let id: String
  let name: String
  let url: String?
}

enum SiteEntityResolution {
  static let removedName = "Removed WebSpace site"

  /// Every requested id resolves: a live site, then a tombstone, else a
  /// placeholder, so a tile bound to a site deleted before tombstones existed
  /// still opens WebSpace, which offers to reroute it (HS-014). The first
  /// entry with an id wins, each id appears once, in the order asked.
  static func resolve(_ identifiers: [String], live: [SiteRecord], tombstones: [SiteRecord])
    -> [SiteRecord]
  {
    var byId: [String: SiteRecord] = [:]
    for record in live + tombstones where byId[record.id] == nil { byId[record.id] = record }
    var seen = Set<String>()
    var resolved: [SiteRecord] = []
    for id in identifiers where seen.insert(id).inserted {
      resolved.append(byId[id] ?? SiteRecord(id: id, name: removedName, url: nil))
    }
    return resolved
  }

  /// The sites the Dart side sends over the shortcuts channel,
  /// `[{siteId, label, url?}]`: an entry without a non-empty id or a label
  /// is skipped, an empty url is none (HS-009).
  static func records(fromChannel raw: [[String: Any]]) -> [SiteRecord] {
    raw.compactMap { dict in
      guard let id = dict["siteId"] as? String, !id.isEmpty,
        let name = dict["label"] as? String
      else { return nil }
      let url = (dict["url"] as? String).flatMap { $0.isEmpty ? nil : $0 }
      return SiteRecord(id: id, name: name, url: url)
    }
  }

  /// Writes the records under `key` as `records(from:)` reads them back.
  static func save(_ records: [SiteRecord], key: String, in defaults: UserDefaults) {
    let list: [[String: String]] = records.map { record in
      var entry = ["id": record.id, "name": record.name]
      if let url = record.url { entry["url"] = url }
      return entry
    }
    if let json = try? JSONSerialization.data(withJSONObject: list) {
      defaults.set(json, forKey: key)
    }
  }

  /// The records in a list `save` wrote, `[{id, name, url?}]`; an entry
  /// without a string id and name is skipped, a non-string url is none.
  static func records(from data: Data) -> [SiteRecord] {
    guard let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return []
    }
    return raw.compactMap { dict in
      guard let id = dict["id"] as? String, let name = dict["name"] as? String else {
        return nil
      }
      return SiteRecord(id: id, name: name, url: dict["url"] as? String)
    }
  }
}
