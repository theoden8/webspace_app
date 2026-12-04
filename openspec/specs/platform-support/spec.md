# Platform Support Specification

## Purpose

Platform abstraction layer and support status for WebSpace app across different operating systems.

## Status

- **Status**: Completed
- **Architecture**: Clean platform abstraction ready for future platforms

---

## Requirements

### Requirement: PLATFORM-001 - Primary Platform Support

The following platforms SHALL be fully supported:
- iOS
- Android
- macOS

#### Scenario: Run on supported platforms

**Given** the app is built for iOS, Android, or macOS
**When** the app is launched
**Then** all features work including webviews, cookies, proxy, and find-in-page

---

### Requirement: PLATFORM-002 - Platform Abstraction Layer

The system SHALL use a platform abstraction layer to hide platform differences.

#### Scenario: Create platform-agnostic webview

**Given** the app is running
**When** a webview is created
**Then** the platform abstraction layer provides the correct implementation
**And** application code doesn't know which webview is used

---

### Requirement: PLATFORM-003 - Linux Support Status

Linux desktop SHALL run on the WebSpace fork of `flutter_inappwebview_linux`
(WPE WebKit, ≥ 2.40), pinned via `dependency_overrides` in
[`pubspec.yaml`](../../../pubspec.yaml). Webview, per-site containers,
cookies, and proxy all work — the fork's Linux side resolves cookie ops
to the per-WebView `WebKitNetworkSession` via
`webkit_web_view_get_network_session(webview)` and fans the proxy
override out across the default session and every cached container
session.

#### Scenario: Handle Linux platform

**Given** the app is running on Linux with the fork resolved
**When** the user opens a site
**Then** the webview loads inside its per-site
`WebKitNetworkSession` container
**And** cookies, localStorage, IndexedDB, ServiceWorkers and the HTTP
cache are isolated per site
**And** any configured proxy is applied to every loaded container's
session via `webkit_network_session_set_proxy_settings`
**And** UI, settings, and persistence work as on the other supported
platforms

---

### Requirement: PLATFORM-004 - Official Packages Only

The system SHALL only use official, stable packages:
- `flutter_inappwebview` for Android, iOS, macOS
- No unmaintained third-party packages

#### Scenario: Package security

**Given** the app dependencies
**Then** all webview packages are from official Flutter team or well-maintained sources
**And** no security/maintenance risks from abandoned packages

---

### Requirement: PLATFORM-005 - Future Linux Convergence

When Flutter's webview_flutter adds Linux support, migration SHALL require:
1. Update webview_flutter version
2. Test on Linux
3. Ship (no code changes needed)

#### Scenario: Future Linux migration

**Given** webview_flutter adds Linux support
**When** the version is updated in pubspec.yaml
**Then** the platform abstraction automatically uses the Linux implementation

---

### Requirement: PLATFORM-006 - macOS ships as a signed build

macOS SHALL be distributed, not only developed on: a notarized Developer ID
build attached to a GitHub release, and a sandboxed Mac App Store build under
the same bundle identifier as the iOS app.

A distributed macOS build SHALL keep the App Sandbox enabled, SHALL declare
`LSApplicationCategoryType` and the EXPORT-001 encryption declaration in
`macos/Runner/Info.plist`, and SHALL be signed with the team identity. The
committed entitlements name `$(AppIdentifierPrefix)`-prefixed app-group and
keychain-access-group entries, which an ad-hoc signature cannot back:
taskgated SIGKILLs such a bundle at launch as "Code Signature Invalid", so an
unsigned build is a developer artifact and never a release.

Each capability entitlement SHALL agree with its `ENABLE_*` build setting in
the configuration that uses it. Xcode merges the generated entitlements with
the file, so a capability present in one and absent from the other half-ships.

A signature applied after the build SHALL be taken from the bundle's own
entitlements rather than from the committed file, which carries neither what
the build settings generate nor what the provisioning profile adds, and SHALL
drop `com.apple.security.get-task-allow` — Xcode grants it whenever it signs
for development, and a distributed build carrying it is rejected.

Both distributed builds SHALL embed the app's and the extension's provisioning
profiles of their channel, Developer ID for the Developer ID build and Mac App
Store for the App Store one, in place of the development profile the build
embedded: the keychain group and application identifier are restricted
entitlements, and macOS refuses to launch an app whose embedded profile does
not grant them to its signing certificate.

#### Scenario: Build without a signing identity

**Given** a machine or CI runner with no certificate for the team
**When** the release bundle is built
**Then** it is re-signed with the team-scoped groups removed so it launches
**And** it is published as a developer build, with the keychain-backed
features (cookie storage, proxy credentials, the share extension's app
group) documented as non-functional

#### Scenario: Distributed build

**Given** a Developer ID or Apple Distribution identity
**When** `scripts/sign_macos.sh` signs the bundle
**Then** the entitlements carry the real team prefix
**And** the build carries the app's and the extension's provisioning profiles
of its channel, never a development profile
**And** the Developer ID build is notarized and stapled

---

### Requirement: PLATFORM-007 - Launch screen follows the system appearance

The native launch screen on iOS and Android SHALL take its background from the
system appearance, light in light mode and dark in dark mode, and SHALL NOT
name a fixed colour. On iOS that is `LaunchScreen.storyboard`, whose view
background is `systemBackgroundColor`. On Android it is the `LaunchTheme`
window background, which has a `values-night` variant and draws
`?android:colorBackground`; Android 12+ samples the same background for its
system splash.

`main()` runs the service inits (content blocker engine, DNS lists) before
`runApp`, and the launch screen stays up until Flutter's first frame, so a
fixed white one is a white screen for that whole time on every dark-mode cold
start.

The launch screen cannot follow the in-app theme override: the OS draws it
before any app code runs.

#### Scenario: Cold start in dark mode

**Given** the system appearance is dark
**When** the app is cold-started
**Then** the launch screen is dark until Flutter's first frame replaces it

---

### Requirement: PLATFORM-008 - Linux desktop files

The Linux build SHALL name its desktop entry, its metainfo and its icon after
`APPLICATION_ID` in `linux/CMakeLists.txt`, and the desktop entry's `Icon=`
and the metainfo's `<id>`, `<launchable>` and developer id SHALL come from it
too: a desktop matches a window to its entry, and a software centre an entry
to its listing, by that ID. The entry and the metainfo are templates CMake
fills in, so the ID has one owner.

They belong to the Linux build, not to one package: the CMake install puts
them and the icon under the bundle's `share/`, at the paths a desktop reads
under a data directory, and every package, the flatpak among them, copies that
directory into its own.

#### Scenario: Package the native bundle

**Given** a bundle built by `flutter build linux`
**When** its `share/` is copied into a data directory
**Then** `applications/`, `metainfo/` and `icons/hicolor/512x512/apps/` hold
the desktop entry, the metainfo and the icon, each named by the application ID
**And** the entry's icon and the metainfo's ID name that same ID

---

### Requirement: PLATFORM-009 - The flatpak's application ID

The flatpak SHALL run as `page.codeberg.theoden8.webspace_app`, the ID
Flathub's naming rules give a project hosted at
`codeberg.org/theoden8/webspace_app`, because `org.codeberg.*` is reserved for
Codeberg's own projects. Its manifest passes its own ID to `flutter build linux`
as `WEBSPACE_APPLICATION_ID`, so the GTK application, the window's Wayland app
ID and the desktop files (PLATFORM-008) all take it.

Every other Linux build SHALL keep `org.codeberg.theoden8.webspace`, the ID
earlier releases ran under. path_provider keeps the sites and settings under
that ID, or under the executable's name where an earlier release fell back to
it (PLATFORM-010), and flutter_secure_storage_linux names its keyring entry
after the ID, so an install keeps both across an upgrade.

The entry's libsecret schema is `<app id>/FlutterSecureStorage`. Before
4.0.0-beta.1 the plugin named it through a pointer into a string it then
reassigned, so the entry's `xdg:schema` is the label's capacity as a digit:
`3` under the native ID, `8` under the flatpak's. 4.0.0-beta.1 names it, and a
read that finds nothing under the right name copies the old entry forward,
found by its account, leaving it in place. `pubspec.yaml` holds the plugin at
4.x, since 3.x would read the old entry as it was before the move. Known limit
of 4.0.0-beta.1: the copy runs whenever nothing is stored under the right name,
so on the Secret Service an entry emptied after the move (every key deleted)
reads the old entry's keys again.

#### Scenario: Build the flatpak

**Given** the flatpak manifest with `id: page.codeberg.theoden8.webspace_app`
**When** the flatpak is built
**Then** the app registers as `page.codeberg.theoden8.webspace_app`
**And** its desktop entry, metainfo and icon are named by that ID

#### Scenario: Build the native bundle

**Given** a build with no `WEBSPACE_APPLICATION_ID` set
**When** `flutter build linux` runs
**Then** the app and its desktop files take `org.codeberg.theoden8.webspace`

---

### Requirement: PLATFORM-010 - The app's files live in its own cache and data directories

Every store the app keeps on disk SHALL live in the platform directory its
kind names (`StoreKind`, declared where the store is made):

- **cache**, what the app downloads or derives and can fetch again: the filter
  lists and their engine cache, the DNS blocklist, LocalCDN, the ClearURLs
  rules, the site-search list, the timezone polygons, site icons. The
  platform's cache directory: `$XDG_CACHE_HOME/<app id>` on Linux, `cacheDir`
  on Android, `Library/Caches` on iOS and macOS, none of them backed up.
- **data**, what it cannot fetch again: imported HTML, saved back stacks, the
  protection report's detail. The application support directory:
  `$XDG_DATA_HOME/<app id>` on Linux, beside the preferences, `filesDir` on
  Android, `Library/Application Support` on iOS and macOS.

On Linux `<app id>` is the GApplication's id (PLATFORM-009), which
path_provider_linux reads from libgio. Before 2.2.2 it looked for the
`libgio-2.0.so` only GLib's development files install, and where they were
missing (every Flatpak runtime, and Debian or Ubuntu without `libglib2.0-dev`)
it named both directories after
the executable, `webspace_app`. `pubspec.yaml` holds it at 2.2.2 or later. An
install that already has a directory named after the executable keeps using it.

Never the documents directory. On Linux that is the user's Documents folder,
or `$HOME` where `user-dirs.dirs` names none, which is what a Flatpak sees,
and a Flatpak without home access keeps nothing written there: the downloads
were gone at every launch while their records in the preferences said
otherwise, so the content blocker ran with no rules. On iOS it is backed up to
iCloud, which re-downloadable data must not be.

An entry an earlier release kept in the documents directory SHALL move to its
new place the first time it is asked for in a process: a rename on one file
system, and across two a copy staged beside its target and renamed into place.
An entry already in its new place is left as it is.

A cache the OS or the user clears loses downloads the app still has a record
of. A download's record SHALL follow its file: a filter list or the ClearURLs
rules whose file is gone read as not downloaded, and the app-wide DNS level
whose list is gone blocks nothing. A launch the user made SHALL then fetch
each of them again (an enabled filter list from its own URL, the app-wide DNS
level, the ClearURLs rules) through the app-wide proxy, as their download
buttons would, after the first frame; a background wake's process fetches
nothing. A site's own DNS level runs at the app-wide one until it is chosen
again.

#### Scenario: A Flatpak keeps its downloads

**Given** the Flatpak, with no filesystem permission
**When** a filter list is downloaded and the app is started again
**Then** the list's file is under `~/.var/app/<app id>/cache/<app id>/content_blocker_cache/`
**And** the engine is built from it at launch

#### Scenario: An upgrade moves what the documents directory held

**Given** an install whose imports and lists an earlier release wrote under the documents directory
**When** the app asks for a store the first time after the upgrade
**Then** the store's directory is moved into the directory its kind names, whole
**And** nothing of it is left in the documents directory

#### Scenario: A cleared cache is fetched again

**Given** an enabled filter list, the app-wide DNS level and the ClearURLs rules were downloaded
**And** the OS or the user cleared the cache since
**When** the user starts the app
**Then** each reads as not downloaded until its download lands
**And** each is fetched again once, through the app-wide proxy
**And** a disabled filter list is not fetched

Tests: `test/file_store_test.dart`, `test/purged_download_refetch_test.dart`.

### Requirement: PLATFORM-011 - One Linux instance

On Linux the app SHALL run as one instance per application ID (PLATFORM-009)
on a session bus: a second launch, and a `webspace://` URI opened while the
app runs, SHALL hand its activation to the running instance and exit, and the
running instance SHALL bring its one window to the front, a window a close
only hid (NOTIF-018) included, and never build a second. Two instances would
share one profile: the sites, the settings and every container's data. A
build meant to run beside an installed one takes its own ID through
`WEBSPACE_APPLICATION_ID`. With no session bus, GApplication runs the launch
as an instance of its own, as every launch ran before.

A `webspace://` URI handed over this way is read when the window comes back,
as on a resume (LIR-004).

#### Scenario: A second launch

**Given** the app running, its window hidden by a close or behind others
**When** the user launches it again
**Then** the second launch exits after handing over its activation
**And** the running app's window comes to the front

#### Scenario: A launch while the window shows

**Given** the app running with its window on screen
**When** the user launches it again
**Then** no second window opens

---

### Requirement: PLATFORM-012 - The snap

The snap SHALL be built from source by `snap/snapcraft.yaml` on core22, under
strict confinement, on the GNOME extension's runtime, and SHALL run as
`org.codeberg.theoden8.webspace`, the ID every native build keeps
(PLATFORM-009): the Snap Store sets no naming rule that would move it, and its
desktop entry and metainfo are the bundle's (PLATFORM-008).

- **Base:** core22, the base of the oldest Ubuntu LTS still supported, so
  the AppImage made from it runs there (PLATFORM-013). WebKit at that commit
  needs Clang 18 and a C++ library with `<format>`, where Ubuntu 22.04 stops
  at Clang 15 and libstdc++ 12, so it builds with LLVM's release toolchain
  (the `llvm` part, pinned by SHA-256 per architecture, nothing of it primed)
  and links LLVM's libc++ in statically with its symbols hidden; every other
  library, and the snap, use the machine's libstdc++. The app builds with the
  same Clang, against the machine's libstdc++ and Ubuntu 22.04's libraries
  alone, not the GNOME SDK's.
- **WebKit:** the snap builds libwpe from git at its 1.16.3 tag's commit,
  and WebKit at 323622@main, the merge that added `WebKitFrameInfo` (first
  released in 2.56), which the plugin reads through weak symbols, for `/usr`. A release build of WebKit runs its helper
  processes only from the directory it was configured with, so the snap's
  layout binds that directory, the injected bundle's and the inspector
  resources' to the snap's copies. `linux/wpe_root.patch` lets the same build
  look for them under a directory `WEBSPACE_WPE_ROOT` names instead, which the
  AppImage sets (PLATFORM-013) and the snap does not. WebKit is built with PDF.js, whose
  Liberation Sans 1.07.4 fonts, under GPL-2.0 and compiled into the library,
  `linux/pdfjs_fonts.sh` replaces before the build with Ubuntu's 2.x release
  under the OFL (LICENSE-001); the snap check reads the built library for
  either. Its `Source/ThirdParty` is held to the
  audited table `linux/webkit_third_party.tsv` as it builds, and libwpe and
  WebKit lay their notices out in `usr/share/doc/` as a Debian package does,
  each with the source offer LGPL asks for, libwpe's with the build host's
  LGPL and Apache-2.0 texts and the header notice its tree has no file of
  (LICENSE-003, LICENSE-004).
- **Web processes (PLATFORM-015):** each runs under `webspace-confine`,
  since WebKit runs no bubblewrap sandbox in a snap.
- **One instance (PLATFORM-011):** a dbus slot gives the snap its application
  ID on the session bus, the one name strict confinement lets it own.
- **Permissions:** each plug names what needs it, and none grants the home
  directory, other users' files or removable media. Files reach the app
  through the desktop portals.
- **Tor (TOR-027):** the snap's tor is the one the app's own build makes from
  source (`linux/tor.cmake`), with Ubuntu 22.04's libevent and OpenSSL and
  their notices beside it in the bundle's `lib/tor/`, and so is the lyrebird
  beside it, built with the go snap's `go`, which fetches the Go
  `go/iptproxy/.go-version` names; the snap has no part of its own for
  either.

CI builds the snap for amd64 and arm64, each on a runner of its own
architecture, and runs it; nothing in CI logs in to the Snap Store.
Registering the name, uploading and releasing are the maintainer's
(`docs/releasing.md`).

#### Scenario: Build the snap

**Given** `snap/snapcraft.yaml`
**When** `snapcraft pack` builds it
**Then** the app registers as `org.codeberg.theoden8.webspace`
**And** its desktop entry and metainfo are named by that ID

#### Scenario: Open a site in the installed snap

**Given** the snap installed, its runtimes connected, and one site saved
**When** the app runs and a second launch hands it a `webspace://open` link to the site
**Then** the second launch exits
**And** the site's page is requested, with WebKit's web and network processes
running from the snap

### Requirement: PLATFORM-013 - The AppImage

The AppImage SHALL run on a desktop Linux whose glibc is at least the build
host's (Ubuntu 22.04's 2.35, the oldest Ubuntu LTS still supported, which
AppImageHub tests on) with nothing installed for it, carrying every
library it links but those `linux/appimage/excludelist` leaves to the machine:
glibc, the GPU driver's and the display server's client libraries, the sound
server's, fontconfig with the font libraries, and p11-kit, through which the
bundled GnuTLS finds the machine's trusted certificates where that machine
keeps them. It runs as `org.codeberg.theoden8.webspace` (PLATFORM-009).

- **One build:** the Snap workflow's job makes it from what snapcraft primed
  for the snap, the app's bundle and the WebKit and libwpe it built, with the
  rest of its libraries from the build host
  (`linux/appimage/build_appdir.sh`). Every ELF file in it finds the bundled
  libraries by a RUNPATH relative to itself, and keeps no absolute one, so no
  build machine's directory is searched. The AppImage mounts somewhere new
  each run, so `AppRun` names the bundle to WebKit (`WEBSPACE_WPE_ROOT`), GIO,
  gdk-pixbuf and GStreamer.
- **Web processes (PLATFORM-015):** WebKit's bubblewrap sandbox, from the
  `bwrap` and `xdg-dbus-proxy` the AppImage carries, else `webspace-confine`.
- **C++ library:** WebKit carries LLVM's libc++ inside it, so the AppImage
  needs no libstdc++ newer than Ubuntu 22.04's and leaves it to the machine.
- **Desktop entry and metainfo:** they pass `desktop-file-validate` and
  `appstreamcli validate`, as AppImageHub requires
  (`test/js/linux_desktop_files.test.js`, which CI runs with both installed).
- **Licences (LICENSE-001):** each bundled package's copyright file goes with
  it and `tool/check_bundle_licences.js` reads them all, through
  `debian_licences.tsv` and, for a file that is not machine-readable, a
  reading pinned to its bytes (`debian_readings.tsv`). A package the policy
  does not yet let ship is listed, with what it waits on, in
  `linux/appimage/licences_owed.tsv`, a list that only shrinks; while it holds
  a row the workflow keeps no AppDir and nothing publishes one. No GStreamer
  plugin under the GPL ships, so H.264 and AAC do not play.
- **Signing and updates:** the runtime and appimagetool are release
  downloads pinned by SHA-256 (`linux/appimage/tools.tsv`). The maintainer
  signs on their own machine with the release key whose public half is
  `linux/appimage/signing_key.asc`, after checking the AppDir's build
  provenance from the tag's run (`scripts/release_appimage.sh`). Each
  AppImage's update information points AppImageUpdate at the repository's
  latest GitHub release, whose `.zsync` beside it is made from the signed
  file, and `tool/appimage_signature.js` checks its signature against the
  pinned key.

CI packs it as the release does, signed with a key made for the run, checks
that signature, and runs it on its build host and in a plain Ubuntu 22.04
container. `scripts/build_all.sh appimage` packs and signs it with the release
key as the release does, from a local snap build or a run's AppDirs.

#### Scenario: Run the AppImage

**Given** the AppImage CI packed and one site saved
**When** it runs, and a second launch hands it a `webspace://open` link to the site
**Then** every library in it resolves inside it or is one the machine keeps
**And** the second launch exits
**And** the site's page is requested, with WebKit's web and network processes
running from the AppImage

#### Scenario: Run the AppImage on the oldest supported Ubuntu LTS

**Given** the AppImage's AppDir and a plain Ubuntu 22.04 with the libraries
`linux/appimage/excludelist` leaves to a desktop machine
**When** it runs with one site saved
**Then** every library in it resolves inside it or is one the machine keeps
**And** the site's page is requested

#### Scenario: Check a release

**Given** an AppImage of a release and `linux/appimage/signing_key.asc`
**When** `tool/appimage_signature.js` reads it
**Then** it verifies only when the release key signed those bytes, the key it
carries is that key, and its updates come from the repository's latest release

### Requirement: PLATFORM-015 - A page's process runs confined on Linux

Every Linux package SHALL run WebKit's web processes, which parse and run
every page, confined, so a renderer exploit does not reach the user's files:

- **AppImage, user namespaces open:** WebKit's own bubblewrap sandbox. The
  AppImage carries `bwrap` and `xdg-dbus-proxy` from the build host, and
  `linux/wpe_root.patch` (`sandboxHelperPath`) has WebKit run them from the
  bundle (`WEBSPACE_WPE_ROOT`) and bind the bundle into each sandbox. Each web
  process gets its own mount, PID and network namespaces, WebKit's seccomp
  filter, and D-Bus only through the proxy.
- **AppImage, user namespaces closed** (Ubuntu 24.04's AppArmor rule for
  unprivileged namespaces, a container): `AppRun` asks the bundled `bwrap`
  to start and, where it cannot, turns WebKit's sandbox off and names
  `webspace-confine` in `WEBSPACE_WEB_PROCESS_CONFINE` instead.
- **Snap:** WebKit runs no bubblewrap sandbox under `$SNAP`, and strict
  confinement refuses the namespaces it needs, so the snap names
  `webspace-confine` in `WEBSPACE_WEB_PROCESS_CONFINE`, inside the snap's own
  AppArmor profile.

`webspace-confine` ([linux/webspace_confine.cc](../../../linux/webspace_confine.cc)),
installed at the bundle's `lib/`, runs a program under Landlock and a seccomp
filter. Its `web-process` profile, which the patch's launcher passes for
every process but the network process, opens what WebKit's sandbox binds:
the system's directories, the bundle, fonts and fontconfig's cache,
GStreamer's plugins and registry, the sound server's configuration and the
render, sound and video devices; nothing else of the home directory, no TCP
unless the inspector server is asked for, no new namespace, no `ptrace`, no
`TIOCSTI`. On a kernel with no Landlock it applies the seccomp filter alone
and says so in the log. The network process runs as the app does in every
package, as WebKit leaves it.

A Landlock domain refuses the mounts bubblewrap makes, so the app as a whole
is not held to chosen folders: that would leave the web process no sandbox
of its own, and the portal's file chooser hands back paths anywhere.

The app logs which confinement its web processes run under
(`WebProcessConfinement`, `Web processes:`).

#### Scenario: The AppImage where bubblewrap starts

**Given** the AppImage on a machine whose kernel lets an unprivileged user
make namespaces
**When** a site's page is requested
**Then** the web process runs in a mount namespace other than the app's

#### Scenario: The AppImage where bubblewrap cannot start

**Given** the AppImage in a plain Ubuntu 22.04 container
**When** a site's page is requested
**Then** the web process runs with no new privileges and a seccomp filter
**And** the log has `webspace-confine`'s line for it

#### Scenario: The snap

**Given** the snap installed and one site saved
**When** a site's page is requested
**Then** the log has `webspace-confine`'s line for the web process

#### Scenario: What the helper lets a program reach

**Given** `webspace-confine` built on a kernel with Landlock
**When** `test/linux/confine/check.sh` runs programs under it
**Then** each reads the system's files and the places it is given, and no other
file of a home directory, writes only where it is given, makes no namespace and
types nothing into a terminal
**And** a copy of the helper with any of its planted mistakes fails the check

---

## Platform Capabilities Matrix

| Feature | iOS | Android | macOS | Linux |
|---------|-----|---------|-------|-------|
| Webview | flutter_inappwebview | flutter_inappwebview | flutter_inappwebview | flutter_inappwebview (WPE WebKit, fork) |
| Cookies | Full (per-site container) | Full (per-site container, SDK ≥110) | Full (per-site container) | Full (per-site container, WPE ≥ 2.40) |
| Proxy | Full (per-site) | Full (global override) | Full (per-site) | Full (fan-out across default + every container session) |
| Find-in-page | Yes | Yes | Yes | Yes |
| Theme injection | Yes | Yes | Yes | Yes |
| Keep running when closed (NOTIF-018) | No | No | Yes | Yes |

---

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                        Application Layer                     │
│  (main.dart, screens/, widgets/)                            │
└──────────────────┬──────────────────────────────────────────┘
                   │
                   ▼
┌─────────────────────────────────────────────────────────────┐
│                   Platform Abstraction Layer                 │
│  • UnifiedWebViewController (interface)                      │
│  • UnifiedCookieManager                                      │
│  • UnifiedFindMatchesResult                                  │
│  • WebViewFactory                                            │
└──────────────────┬──────────────────────────────────────────┘
                   │
        ┌──────────┴──────────┐
        ▼                     ▼
┌──────────────────┐  ┌──────────────────┐
│  iOS / Android   │  │     Linux        │
│    macOS         │  │   (Pending)      │
│ (InAppWebView)   │  │                  │
└──────────────────┘  └──────────────────┘
```

---

## Bug Fixes in Platform Layer

1. `currentIndex` sentinel (was 10000, now properly null)
2. Cookie timing bug (now uses correct URL from onLoadStop)
3. FindToolbar constructor syntax (removed invalid parentheses)
4. Null-safety improvements throughout

---

## Known Issues (Linux with webview_cef)

If webview_cef is used on Linux:

### CEF Cache Path Warning
```
[WARNING:resource_util.cc(83)] Please customize CefSettings.root_cache_path
```
**Impact**: Cosmetic only, doesn't affect functionality

### Platform Thread Warning
```
[ERROR:flutter/shell/common/shell.cc(1178)] The 'webview_cef' channel sent a message from native to Flutter on a non-platform thread
```
**Impact**: Bug in webview_cef plugin, not our code. App works correctly.

---

## Files

### Platform Abstraction
- `lib/platform/platform_info.dart` - Platform detection utilities
- `lib/platform/unified_webview.dart` - Unified cookie and find-matches abstractions
- `lib/platform/webview_factory.dart` - Factory for platform-specific webviews

### Tests
- `test/platform_test.dart` - Tests for unified cookie serialization
- `test/web_view_model_test.dart` - Tests for WebViewModel logic
