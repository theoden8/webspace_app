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
- **Six kinds** (HSW-002): a search bar (4x1), a search bar over a row of
  sites (4x2), a search button (1x1), the library of webspaces opened in place
  (4x3), one webspace's sites as a folder (2x2), and a webspace tile (1x1)
  that opens its sites in a panel over the home screen.
- **Search screen** (HSW-003): a light screen with the keyboard up. It matches
  the user's sites by name and host, runs a search in one of the user's search
  sites (LIR-028) and opens a typed address; a search or an address enters the
  app as a `webspace://open` link (LIR-004), which routes to the site that
  claims it.
- **Folder panel** (HSW-004) and **configure screen** (HSW-005).
- **Privacy** (HSW-006): no incognito or archived site, no query kept, and the
  app-wide screenshot block covers the light screens.

## Impact

- Android only: `android/app/src/main/kotlin/.../homewidget/`, layouts and
  `xml/home_widget_*.xml`, the manifest.
- Dart: `home_widget_engine.dart` (pure), `home_widgets.dart` (the channel),
  `HomeWidgetPublisher`, a save hook on `ShellStore`.
- The widgets' strings are Android resources in English only: the native side
  cannot read the ARB files.
