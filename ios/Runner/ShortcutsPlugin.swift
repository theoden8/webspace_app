// One source, both Apple Runners: the macOS project compiles this file from
// here, as it does TorControllerPlugin.swift.
#if canImport(FlutterMacOS)
  import Cocoa
  import FlutterMacOS
#else
  import Flutter
  import UIKit
#endif

import Foundation

#if canImport(AppIntents)
import AppIntents
#endif

#if !canImport(FlutterMacOS)
  /// A plain view over the window while a shortcut's launch is pending, so
  /// the site the app was left on is not seen before Flutter's own cover
  /// (HS-006): raised as `OpenSiteIntent` stores the launch while the app is
  /// away, else as a scene comes to the front with one stored. Lifted when
  /// Dart says its cover is drawn, or `cap` after the scene comes forward.
  /// Main thread only (BUG-007: none-shared).
  final class LaunchCover {
    private static let cap: TimeInterval = 1.5
    private var view: UIView?
    private var raised = 0
    private var observers: [NSObjectProtocol] = []

    /// Each step, for the background log; set by the plugin once its channel
    /// is up.
    var trace: (String) -> Void = { _ in }

    init() {
      let center = NotificationCenter.default
      observers = [
        center.addObserver(
          forName: ShortcutsPlugin.launchPending, object: nil, queue: .main
        ) { [weak self] _ in
          self?.raiseWhileAway()
        },
        center.addObserver(
          forName: UIScene.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] note in
          guard let scene = note.object as? UIWindowScene else { return }
          self?.enter(scene)
        },
        center.addObserver(
          forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] _ in
          guard let self else { return }
          self.trace("scene active, native cover \(self.view == nil ? "down" : "up")")
        },
      ]
    }

    private var state: String {
      switch UIApplication.shared.applicationState {
      case .active: return "active"
      case .inactive: return "inactive"
      case .background: return "background"
      @unknown default: return "unknown"
      }
    }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// The intent stores a launch before it brings the app forward. iOS
    /// animates the app in from its snapshot of the last screen, so the
    /// cover goes up while the app is still away and the snapshot is taken
    /// again with it.
    private func raiseWhileAway() {
      let app = UIApplication.shared
      guard app.applicationState != .active,
        let scene = app.connectedScenes.lazy.compactMap({ $0 as? UIWindowScene }).first,
        raise(over: scene)
      else {
        trace("launch stored, app \(state), native cover \(view == nil ? "not raised" : "already up")")
        return
      }
      trace("launch stored, app \(state), native cover raised")
      app.requestSceneSessionRefresh(scene.session)
    }

    private func enter(_ scene: UIWindowScene) {
      let pending = AppGroup.defaults?.string(forKey: AppGroup.pendingShortcutSiteIdKey) != nil
      trace(
        "scene entering foreground, launch \(pending ? "pending" : "not pending"), "
          + "native cover \(view == nil ? "down" : "up")")
      if view == nil {
        guard pending, raise(over: scene) else { return }
        trace("native cover raised on entry")
      }
      raised += 1
      let mine = raised
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.cap) { [weak self] in
        guard let self, self.raised == mine, self.view != nil else { return }
        self.trace("native cover's cap ran out")
        self.lift()
      }
    }

    private func raise(over scene: UIWindowScene) -> Bool {
      guard view == nil, let window = scene.windows.first else { return false }
      let cover = UIView(frame: window.bounds)
      cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      cover.backgroundColor = .systemBackground
      window.addSubview(cover)
      view = cover
      return true
    }

    func lift() {
      if view != nil { trace("native cover lifted, app \(state)") }
      view?.removeFromSuperview()
      view = nil
    }
  }
#endif

/// iOS and macOS bridge for
/// [`ShortcutService`](../../lib/services/shortcut_service.dart).
///
/// Android pins shortcuts directly via `ShortcutManager.requestPinShortcut`.
/// Apple platforms have no equivalent public API, so the menu defers to the
/// Shortcuts app: this plugin keeps an App Group-backed site list in sync so
/// `WebSpaceShortcuts` / `SiteEntityQuery` (iOS 16+, macOS 13+) can surface
/// the user's real sites in the action picker. On iOS the HS-010 dialog embeds
/// a `ShortcutsUIButton` (see `ShortcutsLinkNativeView` below) that lands on
/// WebSpace's own App Shortcuts page; the `shortcuts://` deep link is kept
/// as the `pinShortcut` fallback, and is the only route on macOS.
///
/// When an `OpenSiteIntent` runs, it stashes the chosen siteId in App Group
/// UserDefaults; `getLaunchSiteId` drains that key the next time Flutter
/// asks (the cold launch's restore, each resume), and `launchPending` tells
/// a running Flutter to ask now. Main thread only (BUG-007: none-shared).
class ShortcutsPlugin: NSObject {
  private let channel: FlutterMethodChannel
  private static let channelName = "org.codeberg.theoden8.webspace/shortcuts"

  /// Posted on the main thread by `OpenSiteIntent.perform` once the launch
  /// is in the App Group.
  static let launchPending = Notification.Name("org.codeberg.theoden8.webspace.shortcutLaunchPending")
  private var pendingObserver: NSObjectProtocol?
  #if !canImport(FlutterMacOS)
    private let cover = LaunchCover()
  #endif

  init(messenger: FlutterBinaryMessenger) {
    self.channel = FlutterMethodChannel(
      name: Self.channelName,
      binaryMessenger: messenger
    )
    super.init()
    self.channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call: call, result: result)
    }
    #if !canImport(FlutterMacOS)
      cover.trace = { [weak self] step in self?.channel.invokeMethod("trace", arguments: step) }
    #endif
    pendingObserver = NotificationCenter.default.addObserver(
      forName: Self.launchPending, object: nil, queue: .main
    ) { [weak self] _ in
      self?.channel.invokeMethod("launchPending", arguments: nil)
    }
  }

  deinit {
    if let pendingObserver { NotificationCenter.default.removeObserver(pendingObserver) }
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isAppIntentsSupported":
      if #available(iOS 16, macOS 13, *) {
        result(true)
      } else {
        result(false)
      }
    case "syncSites":
      let args = call.arguments as? [String: Any]
      let sites = args?["sites"] as? [[String: Any]] ?? []
      let tombstones = args?["tombstones"] as? [[String: Any]] ?? []
      syncSites(sites, tombstones: tombstones)
      result(true)
    case "getLaunchSiteId":
      result(drainPendingLaunch())
    case "launchCovered":
      #if !canImport(FlutterMacOS)
        cover.lift()
      #endif
      result(nil)
    case "pinShortcut":
      openShortcutsApp(result: result)
    case "removeShortcut":
      // No-op: we don't pin, we don't track.
      result(nil)
    case "getPinnedShortcuts":
      // Neither platform has a public API to enumerate Shortcuts tiles.
      result([])
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func syncSites(_ rawSites: [[String: Any]], tombstones rawTombstones: [[String: Any]]) {
    guard let defaults = AppGroup.defaults else {
      WebSpaceLog.line("ShortcutsPlugin: App Group \(AppGroup.id) unavailable", carries: .noUserData)
      return
    }
    let sites = Self.normalize(rawSites)
    let tombs = Self.normalize(rawTombstones)
    WebSpaceLog.line("ShortcutsPlugin.syncSites sites=\(sites.count) tombstones=\(tombs.count)", carries: .noUserData)
    if let json = try? JSONSerialization.data(withJSONObject: sites) {
      defaults.set(json, forKey: AppGroup.shortcutSitesKey)
    }
    if let json = try? JSONSerialization.data(withJSONObject: tombs) {
      defaults.set(json, forKey: AppGroup.shortcutTombstonesKey)
    }
    #if canImport(AppIntents)
    if #available(iOS 16, macOS 13, *) {
      WebSpaceShortcuts.updateAppShortcutParameters()
    }
    #endif
  }

  private static func normalize(_ raw: [[String: Any]]) -> [[String: String]] {
    raw.compactMap { dict in
      guard let id = dict["siteId"] as? String,
            let name = dict["label"] as? String,
            !id.isEmpty
      else { return nil }
      var entry = ["id": id, "name": name]
      if let url = dict["url"] as? String, !url.isEmpty {
        entry["url"] = url
      }
      return entry
    }
  }

  private func drainPendingLaunch() -> [String: String]? {
    guard let defaults = AppGroup.defaults,
          let siteId = defaults.string(forKey: AppGroup.pendingShortcutSiteIdKey),
          !siteId.isEmpty
    else { return nil }
    let url = defaults.string(forKey: AppGroup.pendingShortcutUrlKey)
    defaults.removeObject(forKey: AppGroup.pendingShortcutSiteIdKey)
    defaults.removeObject(forKey: AppGroup.pendingShortcutUrlKey)
    var payload = ["siteId": siteId]
    if let url = url, !url.isEmpty { payload["url"] = url }
    WebSpaceLog.line("drainPendingLaunch siteId=\(siteId) url=\(url ?? "nil")", carries: .userData)
    return payload
  }

  private func openShortcutsApp(result: @escaping FlutterResult) {
    guard let url = URL(string: "shortcuts://") else {
      result(false)
      return
    }
    #if canImport(FlutterMacOS)
      result(NSWorkspace.shared.open(url))
    #else
      DispatchQueue.main.async {
        UIApplication.shared.open(url, options: [:]) { success in
          result(success)
        }
      }
    #endif
  }
}

#if os(iOS)

/// Platform-view factory for the HS-010 dialog's "open this app's
/// shortcuts" button. `ShortcutsUIButton` (AppIntents, iOS 16+) is the only
/// public API that opens WebSpace's own App Shortcuts page — the
/// `shortcuts://` scheme can only reach the app's main view, and the
/// per-app deep links are undocumented.
class ShortcutsLinkViewFactory: NSObject, FlutterPlatformViewFactory {
  static let viewType = "org.codeberg.theoden8.webspace/shortcuts-link"
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    let dark = (args as? [AnyHashable: Any])?["dark"] as? Bool ?? false
    return ShortcutsLinkNativeView(
      frame: frame, viewId: viewId, messenger: messenger, dark: dark)
  }
}

class ShortcutsLinkNativeView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let channel: FlutterMethodChannel

  init(frame: CGRect, viewId: Int64, messenger: FlutterBinaryMessenger, dark: Bool) {
    container = UIView(frame: frame)
    container.backgroundColor = .clear
    // The app's theme setting can diverge from the system appearance; the
    // button's .automatic style reads the trait collection, so pin it to
    // the theme the dialog is actually rendered in.
    container.overrideUserInterfaceStyle = dark ? .dark : .light
    channel = FlutterMethodChannel(
      name: "\(ShortcutsLinkViewFactory.viewType)_\(viewId)",
      binaryMessenger: messenger
    )
    super.init()
    // The Dart side only builds this view when _appIntentsSupported, which
    // matches this gate; below iOS 16 the view stays empty.
    #if canImport(AppIntents)
    if #available(iOS 16.0, *) {
      // Outline variant: the filled styles drop a solid slab into the
      // Material dialog; the outline takes the dialog background.
      let button = ShortcutsUIButton(style: .automaticOutline)
      button.translatesAutoresizingMaskIntoConstraints = false
      button.addTarget(self, action: #selector(didTap), for: .touchUpInside)
      container.addSubview(button)
      // Center-only constraints leave the button ambiguously sized and it
      // degrades to an icon-only tile; pinning it to the platform view's
      // bounds makes it lay out as the labeled capsule.
      NSLayoutConstraint.activate([
        button.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        button.topAnchor.constraint(equalTo: container.topAnchor),
        button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ])
    }
    #endif
  }

  func view() -> UIView { container }

  @objc private func didTap() {
    channel.invokeMethod("tapped", arguments: nil)
  }
}

#endif
