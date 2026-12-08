import Foundation
import UIKit

/// Where the home widgets' snapshot and icons live: a folder in the App Group
/// container, written by the app (`HomeWidgetsPlugin`) and read by the widget
/// extension. The app replaces each file whole through a temporary one, so a
/// reader never sees half of a write. Compiled into the Runner and the
/// HomeWidgets extension from this one file.
enum HomeWidgetFiles {
  /// Nil when the build carries no App Group entitlement.
  static var dir: URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)?
      .appendingPathComponent(AppGroup.homeWidgetDir, isDirectory: true)
  }

  private static var iconDir: URL? { dir?.appendingPathComponent("icons", isDirectory: true) }
  private static var snapshotFile: URL? { dir?.appendingPathComponent("snapshot.json") }

  /// The snapshot the app last wrote, or the empty one when there is none
  /// this reader knows.
  static func read() -> HomeWidgetSnapshot {
    guard let file = snapshotFile, let data = FileManager.default.contents(atPath: file.path)
    else { return .empty }
    do {
      return try JSONDecoder().decode(HomeWidgetSnapshot.self, from: data)
    } catch {
      // JSONDecoder throws DecodingError alone; Swift asks for a whole catch.
      WebSpaceLog.line("home widget snapshot unreadable: \(error)", carries: .noUserData)
      return .empty
    }
  }

  /// Replaces the snapshot, writes `icons` by site id, and drops the icons of
  /// sites the snapshot no longer names. A snapshot this reader cannot read
  /// is refused before anything is written.
  static func write(snapshot: Data, icons: [String: Data]) throws {
    let parsed = try JSONDecoder().decode(HomeWidgetSnapshot.self, from: snapshot)
    guard let iconDir, let snapshotFile else { return }
    let fm = FileManager.default
    try fm.createDirectory(at: iconDir, withIntermediateDirectories: true)
    for (id, bytes) in icons where HomeWidgetSnapshot.safeName(id) {
      try bytes.write(to: iconDir.appendingPathComponent("\(id).img"), options: .atomic)
    }
    try snapshot.write(to: snapshotFile, options: .atomic)
    let keep = Set(parsed.sites.map { "\($0.id).img" })
    for name in try fm.contentsOfDirectory(atPath: iconDir.path) where !keep.contains(name) {
      try fm.removeItem(at: iconDir.appendingPathComponent(name))
    }
  }

  /// A site's icon at most `side` points on a side, or nil when it has none.
  static func icon(_ siteId: String, side: CGFloat) -> UIImage? {
    guard HomeWidgetSnapshot.safeName(siteId),
      let file = iconDir?.appendingPathComponent("\(siteId).img"),
      let image = UIImage(contentsOfFile: file.path)
    else { return nil }
    let px = side * 3
    guard image.size.width > px else { return image }
    return image.preparingThumbnail(
      of: CGSize(width: px, height: px * image.size.height / max(image.size.width, 1)))
  }
}
