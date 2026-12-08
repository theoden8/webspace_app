// One source, both Apple Runners: the macOS project compiles this file from
// here, as it does TorControllerPlugin.swift (HS-007/HS-011/HS-014).
import Foundation

#if canImport(AppIntents)
import AppIntents

/// One synced WebSpace site as it appears to App Intents. Decoded from the
/// JSON the Dart side writes. `url` lets a deleted-site Shortcut (resolved via
/// the tombstone list) carry its address so the Dart side can route by domain.
@available(iOS 16, macOS 13, *)
struct SiteEntity: AppEntity {
  let id: String
  let name: String
  let url: String?

  static var typeDisplayRepresentation: TypeDisplayRepresentation {
    TypeDisplayRepresentation(name: "Site")
  }

  // Two earlier forms both produced a single collapsed entry:
  //   1. Interpolating name into the title initializer builds a
  //      LocalizedStringResource keyed on "%@" with no defaultValue, so iOS
  //      renders the literal "%@" and dedupes every tile to one.
  //   2. The stringLiteral initializer resolves correctly in the live
  //      Shortcuts picker, but the App Intents metadata extractor runs at
  //      compile time and cannot bake a runtime string as the title key, so
  //      the App Shortcuts the system materializes per entity still collapse
  //      to one (and the surviving tile keeps a stale bound target).
  // The fix is a static "%@" key (stable for compile-time extraction) plus a
  // runtime defaultValue so each site still resolves to its own name.
  // The regression guard in test/shortcut_service_test.dart string-matches
  // this line, so keep the two broken forms out of the source verbatim.
  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: LocalizedStringResource("%@", defaultValue: String.LocalizationValue(name))
    )
  }

  static var defaultQuery = SiteEntityQuery()

  init(_ record: SiteRecord) {
    id = record.id
    name = record.name
    url = record.url
  }
}

/// Backing query for the `OpenSiteIntent.target` parameter. Reads the synced
/// site list from App Group UserDefaults so the Shortcuts.app picker shows
/// real WebSpace sites by name. Returns an empty list if the entitlement is
/// missing or no sites have been synced yet.
@available(iOS 16, macOS 13, *)
struct SiteEntityQuery: EntityQuery {
  // Every requested id resolves, live then tombstone else a placeholder
  // (HS-014, SiteEntityResolution).
  func entities(for identifiers: [SiteEntity.ID]) async throws -> [SiteEntity] {
    let live = Self.load(key: AppGroup.shortcutSitesKey)
    let tombs = Self.load(key: AppGroup.shortcutTombstonesKey)
    let resolved = SiteEntityResolution.resolve(identifiers, live: live, tombstones: tombs)
      .map(SiteEntity.init)
    WebSpaceLog.line("SiteEntityQuery.entities(for: \(identifiers)) live=\(live.count) tombstones=\(tombs.count) resolved=\(resolved.count)", carries: .userData)
    return resolved
  }

  // The picker (and the materialized Siri/Spotlight App Shortcuts) offer only
  // live sites — deleted sites are NOT surfaced here (HS-009). A Shortcut
  // already bound to a since-deleted site is resolved at run time via
  // entities(for:), which also reads tombstones, so it keeps working without
  // cluttering the picker. If iOS turns out to validate a bound parameter
  // against this suggested set, an outdated tile would stop running — that is
  // the behaviour this split is meant to verify.
  func suggestedEntities() async throws -> [SiteEntity] {
    let live = Self.load(key: AppGroup.shortcutSitesKey).map(SiteEntity.init)
    WebSpaceLog.line("SiteEntityQuery.suggestedEntities live=\(live.count)", carries: .noUserData)
    return live
  }

  static func load(key: String) -> [SiteRecord] {
    guard let defaults = AppGroup.defaults,
          let data = defaults.data(forKey: key) ?? defaults.string(forKey: key)?.data(using: .utf8)
    else {
      return []
    }
    return SiteEntityResolution.records(from: data)
  }
}

/// App Intent the user invokes from Shortcuts.app / Spotlight / Siri to open
/// a specific WebSpace site. `perform()` runs before the app is brought
/// forward, stashes the chosen siteId in the App Group, where the cold launch
/// and each resume read it, and then opens the app (`ShowWebSpaceIntent`), so
/// the app knows the site from its first frame (HS-006). It also tells a
/// running app at once. `openAppWhenRun` must be a constant: App Intents
/// reads it at build time.
@available(iOS 16, macOS 13, *)
struct OpenSiteIntent: AppIntent {
  static var title: LocalizedStringResource = "Open Site"
  static var description = IntentDescription("Open a WebSpace site by name.")
  static var openAppWhenRun: Bool = false

  @Parameter(title: "Site")
  var target: SiteEntity

  init() {}

  init(target: SiteEntity) {
    self.target = target
  }

  func perform() async throws -> some IntentResult & OpensIntent {
    WebSpaceLog.line("OpenSiteIntent.perform id=\(target.id) url=\(target.url ?? "nil")", carries: .userData)
    if let defaults = AppGroup.defaults {
      defaults.set(target.id, forKey: AppGroup.pendingShortcutSiteIdKey)
      if let url = target.url, !url.isEmpty {
        defaults.set(url, forKey: AppGroup.pendingShortcutUrlKey)
      } else {
        defaults.removeObject(forKey: AppGroup.pendingShortcutUrlKey)
      }
    } else {
      WebSpaceLog.line("OpenSiteIntent: App Group \(AppGroup.id) unavailable", carries: .noUserData)
    }
    await MainActor.run {
      NotificationCenter.default.post(name: ShortcutsPlugin.launchPending, object: nil)
    }
    return .result(opensIntent: ShowWebSpaceIntent())
  }
}

/// Brings WebSpace to the front once `OpenSiteIntent` has stored its site.
@available(iOS 16, macOS 13, *)
struct ShowWebSpaceIntent: AppIntent {
  static var title: LocalizedStringResource = "Show WebSpace"
  static var openAppWhenRun: Bool = true
  static var isDiscoverable: Bool = false

  func perform() async throws -> some IntentResult { .result() }
}

/// Declares the discoverable App Shortcut iOS and macOS surface in
/// Shortcuts.app, Spotlight, and Siri. The phrase template includes the
/// `\(.$target)` slot so the picker prompts for a site at add-time. Updated
/// dynamically by `ShortcutsPlugin.syncSites` via
/// `updateAppShortcutParameters()` whenever the user's site list changes.
@available(iOS 16, macOS 13, *)
struct WebSpaceShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: OpenSiteIntent(),
      phrases: [
        "Open \(\.$target) in \(.applicationName)",
        "Open \(\.$target) site in \(.applicationName)",
      ],
      shortTitle: "Open Site",
      systemImageName: "globe"
    )
  }
}

#endif
