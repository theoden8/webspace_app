## Why

Issue #1204 asks for an Android home screen widget that searches with the same
search the URL bar runs, and that opens a site by typing its name. The library
already shows the user's webspaces as tiles; the same tiles on the home screen
reach a site in one tap without the app's own launcher.

## What Changes

- **Snapshot** (HSW-001). The app writes what the widgets show (its app-tier,
  non-incognito sites, the webspaces, the sites a search can run in, its
  colours) to a file of its own after each save and whenever it leaves the
  screen. The widgets read only that file.
- **One widget** (HSW-002): Webspace, resized between a webspace's folder
  (1x1) that opens its sites in a panel over the home screen, a search bar
  (4x1) and the bar over every webspace's folder (4x2), a folder opening in
  place where its sites fit.
- **Search screen** (HSW-003): a panel over the home screen with the keyboard up. It matches
  the user's sites by name and host, runs a search in one of the user's search
  sites (LIR-028) and opens a typed address; a search or an address enters the
  app as a `webspace://open` link (LIR-004), which routes to the site that
  claims it.
- **Folder panel** (HSW-004) and **configure screen** (HSW-005).
- **Links decided in Dart** (HSW-007). Every tap is a `webspace://site`,
  `webspace://webspace` or `webspace://search` link the snapshot spells out;
  one Dart engine decides what each does, the address-or-search rule
  included, so the native widgets decide nothing.
- **One format** (HSW-008): one fixture the Dart, Kotlin and Swift tests share.
- **iOS** (HSW-009): a WidgetKit extension with one widget whose face follows
  its size (a webspace in one cell, search over the folders from a row, a
  folder opening in place), and two Control Center controls on iOS 18.
- **Privacy** (HSW-006): no incognito or archived site, no query kept, and the
  app-wide screenshot block covers the light screens.

## Impact

- Android: `android/app/src/main/kotlin/.../homewidget/`, layouts and
  `xml/home_widget_*.xml`, the manifest.
- iOS: `ios/HomeWidgets/` (a new extension target,
  `org.codeberg.theoden8.webspace.HomeWidgets`, which joins the App Group),
  `ios/Runner/HomeWidgetsPlugin.swift`.
- Dart: `home_widget_engine.dart` (pure), `home_widgets.dart` (the channel),
  `HomeWidgetPublisher`, a save hook on `ShellStore`.
- The widgets' strings are English only on both platforms: the native side
  cannot read the ARB files.
- macOS widgets would need their own extension target; not in this change.
