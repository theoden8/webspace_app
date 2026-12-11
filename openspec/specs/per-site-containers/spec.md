# Per-Site Containers

## Status
**Implemented on Android (System WebView reporting `MULTI_PROFILE`), iOS / macOS (iOS 17+ /
macOS 14+) and Linux (WPE WebKit 2.40+ via the WebSpace fork's
`flutter_inappwebview_linux`). Older OS / WebView versions fall
through to [`CookieIsolationEngine`](../per-site-cookie-isolation/spec.md).**

## Platform Support Matrix

The Apple and Linux primitives both landed in 2023, so on those
platforms the floor is roughly "anything that can run the
September-2023 OS cohort or later". Android has no comparable floor
to quote: `MULTI_PROFILE` is detected at runtime and ships with
whatever System WebView the device happens to carry, independent of
its OS version. Devices without it keep working via the legacy
[`CookieIsolationEngine`](../per-site-cookie-isolation/spec.md)
fallback — `_useContainers` resolves to `false` at startup and the
existing capture-nuke-restore code path runs unchanged.

### Profile mode (engine-level isolation)

| Platform | Minimum OS | Native primitive | Earliest devices | Released |
|----------|------------|------------------|------------------|----------|
| Android  | Lollipop (API 21) **AND** a System WebView reporting `MULTI_PROFILE` | [`androidx.webkit.Profile`](https://developer.android.com/reference/androidx/webkit/Profile) via [`WebViewCompat.setProfile`](https://developer.android.com/reference/androidx/webkit/WebViewCompat#setProfile) | Anything that can update System WebView via Play Store; in practice Android 7.0+ (Nougat) keeps WebView fresh on most devices | Runtime-detected; no published milestone |
| iOS      | 17.0 | [`WKWebsiteDataStore(forIdentifier:)`](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/init(foridentifier:)) | iPhone XS / XR (2018) and newer; iPad Pro 11" 1st-gen / 12.9" 3rd-gen / iPad Air 3 / iPad mini 5 / iPad 7 and newer — anything with the A12 Bionic or newer | Sept 2023 |
| macOS    | 14.0 Sonoma | Same as iOS (`WKWebsiteDataStore(forIdentifier:)`) | iMac 2019+, iMac Pro 2017+, MacBook Air 2018+, MacBook Pro 2018+, Mac mini 2018+, Mac Pro 2019+, Mac Studio 2022+ | Sept 2023 |
| Linux    | WPE WebKit 2.40 | Per-container `WebKitNetworkSession` cached in `container_session_cache` (fork's `flutter_inappwebview_linux`); cookies routed via `webkit_web_view_get_network_session(webview)`; each container's session pinned to its site's proxy, which the process-wide override leaves alone (PROXY-027) | Ubuntu 23.10+, Fedora 38+, Debian trixie | Mar 2023 (WPE 2.40) |

The runtime check that decides Profile vs. legacy engine is in
[`ContainerNative.isSupported`](../../../lib/services/container_native.dart):

- **Android.** Native side checks `WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)`.
  This catches the device + WebView combination correctly (e.g. an
  Android 6 device with an outdated System WebView returns false
  even though `androidx.webkit` is present in the build).

  Do not restate this gate as a WebView version number. `androidx.webkit`
  declares `MULTI_PROFILE` as an `ApiFeature.NoFramework` with a
  runtime-only `isSupportedByWebView()`, and neither the reference docs
  nor the source publishes a minimum milestone. Measured counterexample:
  the API-34 `google_apis` emulator image ships WebView
  113.0.5672.136 and does **not** report the feature.
- **iOS / macOS.** Dart side probes the running OS
  (`appleOsMeetsFloor` over `Platform.operatingSystemVersion`: iOS 17,
  macOS 14) on top of the fork's build-time `isClassSupported`. The
  deployment floors are iOS 15 and macOS 10.15, and the fork's
  `WKWebsiteDataStore(forIdentifier:)` bind no-ops below its
  `#available(iOS 17.0, macOS 14.0, *)` guard, so without the probe every
  site below the floor would share the default store while
  `_useContainers` disabled the legacy mutex. Below the floor
  `isSupported()` is false and the legacy engine runs.
- **Linux.** Build-time check via
  `inapp.ContainerController.isClassSupported(platform: TargetPlatform.linux)`.
  The fork's CMakeLists already gates compilation on
  `webkit_network_session_new` (WPE 2.40+); below that the plugin
  doesn't link.

### Legacy fallback (CookieIsolationEngine)

Anything older than the rows above falls through to
capture-nuke-restore. Practical app-runs-at-all floor is whatever
`flutter_inappwebview` itself requires — Android API 21 / iOS 12 /
macOS 10.14 — so a 2014-era Android tablet or a 2014 MacBook Pro
still launches the app, but won't get engine-level isolation. The
mutex from [ISO-001](../per-site-cookie-isolation/spec.md#requirement-iso-001---mutual-exclusion)
applies on those devices: at most one webview per second-level
domain may be active.

## Purpose

Engine-level cookie + storage isolation between sites in WebSpace.
Replaces the cookie-only capture-nuke-restore engine on platforms with
native per-site data-store primitives:

- **Android**, System WebView reporting `MULTI_PROFILE`:
  `androidx.webkit.Profile`. Each
  site maps to a named profile `ws-<siteId>`.
- **iOS 17+ / macOS 14+**: `WKWebsiteDataStore(forIdentifier: UUID)`.
  The siteId string is hashed via SHA-256 to produce a deterministic
  UUID (`WebSpaceProfile.uuid(for:)` — added by the WebSpace fork's
  iOS / macOS plugins) and that UUID identifies the per-site data
  store.
- **Linux**, WPE WebKit 2.40+: per-container `WebKitNetworkSession`
  with on-disk roots under
  `<XDG_DATA_HOME>/flutter_inappwebview/<app id>/containers/ws-<siteId>/data`
  and `<XDG_CACHE_HOME>/flutter_inappwebview/<app id>/containers/ws-<siteId>/cache`,
  where `<app id>` is the GApplication's id, so no other app on the plugin
  shares the folder. A container an earlier build kept in the shared
  `flutter_inappwebview/containers/` moves there the first time it is
  used, so a site keeps its data across the update.
  The fork's `cookie_manager.cc` resolves cookie ops to the
  per-WebView session via `webkit_web_view_get_network_session(webview)`
  when a `webViewController:` is supplied; global ops fan out across
  the default and every cached container session, and the same
  fan-out drives `ProxyManager.setProxyOverride`.

Each `WebViewModel.siteId` owns its own cookie jar, `localStorage`,
`IndexedDB`, `ServiceWorkerController`, and HTTP cache.

**Formal model:** the isolation guarantee is relational — distinct sites never resolve to the same container (`ws-<siteId>`), so one site can never read another's storage. Model-checked in [formal/containers.tla](../../../formal/containers.tla) as `Inv_Disjoint` (the site → container binding is injective); the `alias` demonstrator binds two sites to one container and TLC rejects it.

**Profile mode
supersedes (not supplements) the legacy ISO-001 mutex** from
[per-site-cookie-isolation](../per-site-cookie-isolation/spec.md): when
`_useContainers == true` the conflict-find / unload code path is skipped
entirely, so sites that share a base domain (e.g. two `github.com`
accounts) can be loaded concurrently without unloading each other —
this applies to every webspace, including the special "All" webspace.

## Problem Statement

The legacy [`CookieIsolationEngine`](../../../lib/services/cookie_isolation.dart)
(see [openspec/specs/per-site-cookie-isolation/spec.md](../per-site-cookie-isolation/spec.md))
works around `flutter_inappwebview`'s singleton native cookie jar by
capturing each site's cookies to encrypted storage on switch, nuking
the jar, and restoring the incoming site's cookies. This is correct
for cookies but leaves three gaps:

1. **Race-prone.** The capture-nuke-restore window must complete
   before any background script reads a cookie. A site whose JS runs
   `document.cookie` between nuke and restore sees a logged-out state.
2. **Cookie-only.** `localStorage`, `IndexedDB`, ServiceWorker
   registrations, HTTP cache, and `GeolocationPermissions` are stored
   process-wide. Two sites that share a base domain (e.g.
   `github.com/personal` and `github.com/work`) share these stores
   even when their cookies are separated.
3. **Mutual-exclusion UX cost.** Per
   [openspec/specs/per-site-cookie-isolation/spec.md ISO-001](../per-site-cookie-isolation/spec.md),
   only one webview per second-level domain can be active at a time —
   activating a same-base-domain sibling unloads the current site.
   With per-site profiles the jars are partitioned at the engine
   level, so this restriction is unnecessary.

`androidx.webkit.Profile` (System WebView reporting `MULTI_PROFILE`)
is the native primitive for partitioning all of the above in one call.

## Solution

Each site gets a named profile. Lifecycle:

| Event | Action |
|---|---|
| App startup, after restoring sites | Cache `ContainerNative.isSupported()` once. Sweep profiles whose owning site no longer exists (`ContainerIsolationEngine.garbageCollectOrphans`), then drop every incognito site's container outright with `onSiteDeleted` (pre-bind, `deleteContainer` is reliable here). |
| Site activated | `ContainerIsolationEngine.ensureContainer(siteId)` (idempotent). |
| WebView created | Nothing to do: the WebView was built with `InAppWebViewSettings.containerId`, which the fork reads before any session-bound operation (CONT-005). |
| User taps "Clear Site Data" | `ContainerIsolationEngine.clearForSite(siteId)` → fork's `clearContainerData` (Apple: `WKWebsiteDataStore.removeData(ofTypes:modifiedSince:)`). Container stays in place; only its contents go. `disposeWebView` afterwards forces a fresh InAppWebView so the user sees a clean page. The app-side per-`siteId` residue the container never held, the saved nav state, is dropped alongside it in both engine modes ([tracking-protection](../tracking-protection/spec.md) ETP-022). |
| Site deleted | `SiteDeletion` (CONT-010): the commit takes the site off the list and lets go of its webview, the next frame unmounts it, then `ContainerIsolationEngine.onSiteDeleted(siteId)`. |
| Settings imported | `SiteImport` (BACKUP-017): the commit merges the backup into the list and lets go of every listed webview, and the next frame unmounts them. No container is deleted: a site it carries again keeps its container, and so does every listed site it does not carry. |
| Profile API not supported (iOS, macOS, legacy Android) | `_useContainers` is false; engine selection at the call site falls through to `CookieIsolationEngine`. No cross-engine state leaks. |

The engine selection lives in
[`_WebSpacePageState`](../../../lib/main.dart) — a single
`bool _useContainers` cached at startup gates the whole capture-nuke-
restore code path. There is no per-call branching beyond that.

## Requirements

### Requirement: CONT-001 — Engine Selection

The system SHALL select between `ContainerIsolationEngine` and
`CookieIsolationEngine` based on a single `ContainerNative.isSupported()`
check resolved at app startup (`Isolation.probe`, which the restore runs
once): `Containers` where it answers true, `SharedJar` otherwise, and no
shared jar is built where containers are supported.

#### Scenario: Profile API supported on Android

**Given** the app is launching on Android with a System WebView
  reporting `WebViewFeature.MULTI_PROFILE` true
**When** `StartupController.restore` runs
**Then** the restore's isolation is `Containers`
**And** every subsequent `activate(site)` skips the domain conflict
  (`SiteUnloadEngine`'s `Conflicts`) and the capture-nuke-restore cycle — superseding the legacy
  [ISO-001](../per-site-cookie-isolation/spec.md) mutex
**And** `activate(site)` calls
  `ContainerIsolationEngine.ensureContainer(target.siteId)` instead

#### Scenario: Profile API supported on iOS / macOS

**Given** the app is launching on iOS 17+ or macOS 14+
**When** `StartupController.restore` runs
**Then** the native plugin reports `isSupported() == true`
**And** the restore's isolation is `Containers`
**And** the same conflict-skip / engine-selection behavior as Android
  applies — sites with shared base domains can coexist

#### Scenario: Profile API supported on Linux

**Given** the app is launching on Linux against the WebSpace fork's
  `flutter_inappwebview_linux` (WPE WebKit 2.40+)
**When** `StartupController.restore` runs
**Then** `inapp.ContainerController.isClassSupported(platform: TargetPlatform.linux)`
  returns true
**And** the restore's isolation is `Containers`
**And** the WebView is constructed against its per-site
  `WebKitNetworkSession` via `InAppWebViewSettings.containerId`
**And** sites with shared base domains can coexist

#### Scenario: Profile API not supported

**Given** the app is launching on an Android System WebView that does
  not report `MULTI_PROFILE`, or iOS <17, or macOS <14, or Windows /
  web (or Linux without the fork override resolved)
**When** `StartupController.restore` runs
**Then** the restore's isolation is `SharedJar`
**And** `activate` runs the existing capture-nuke-restore flow
  unchanged
**And** `ContainerIsolationEngine` touches no ProfileStore

### Requirement: CONT-002 — Profile Lifecycle

Each `siteId` SHALL map 1:1 to a native profile named `ws-<siteId>`.
The profile is created on demand at first bind. "Clear Site Data"
wipes the profile's contents in place via the fork's
`clearContainerData` (Apple:
`WKWebsiteDataStore.removeData(ofTypes:modifiedSince:)`); the profile
itself is preserved so the live WKWebView remains functional. Site
deletion drops the profile outright through `deleteContainer`.

The split between the two primitives is deliberate. Apple's
`WKWebsiteDataStore.remove(forIdentifier:)` (what `deleteContainer`
calls into) silently no-ops while the data store is still referenced
by a live WKWebView — pending JS handler callbacks /
navigation completions / autorelease pools keep it retained past
Flutter's platform-view dispose, so the remove never actually fires.
A prior iteration of this app relied on that path for "Clear Site
Data" and shipped broken (#360). The privacy-v2 cut of the fork
added `clearContainerData`, mapping to
`WKWebsiteDataStore.removeData(ofTypes:modifiedSince:)`, which IS
designed to work on a live-bound store. Both primitives now have
their proper home: clear the data of a live container; delete a
container that nothing references.

#### Scenario: Profile created on first activation

**Given** site A has never been activated in profile mode
**When** the user activates site A
**Then** `ProfileStore.getOrCreateContainer("ws-<siteA.siteId>")` is
  called (idempotent — pre-existing profiles are reused)
**And** the named profile exists in
  `ProfileStore.allProfileNames` after the call

#### Scenario: Profile bound to WebView at construction

**Given** flutter_inappwebview is constructing the native WebView for
  site A
**When** `onWebViewCreated` fires
**Then** the native plugin calls
  `WebViewCompat.setProfile(webView, "ws-<siteA.siteId>")`
**And** any subsequent storage operation on that WebView (cookie
  read/write, `localStorage`, `IndexedDB`, ServiceWorker, HTTP cache)
  is partitioned to that profile's directory

#### Scenario: Clear Site Data wipes the live container in place

**Given** site A is loaded with a non-empty session in profile
  `ws-<siteA.siteId>` (cookies, localStorage, IndexedDB,
  ServiceWorker registrations, HTTP cache)
**When** the user taps "Clear Site Data" on site A
**Then** `ContainerIsolationEngine.clearForSite("<siteA.siteId>")` is
  called, routing into the fork's `clearContainerData`
**And** the platform-appropriate clear primitive runs against the
  live data store — `WKWebsiteDataStore.removeData(ofTypes:
  modifiedSince:)` on Apple, `Profile.getCookieManager`/`getWebStorage`/
  `getGeolocationPermissions` on Android, `webkit_website_data_manager
  _clear` on Linux
**And** the profile `ws-<siteA.siteId>` STILL EXISTS afterwards but
  with empty contents
**And** the cached `WebViewModel.webview` is nulled so the next
  `IndexedStack` rebuild constructs a fresh `InAppWebView` bound to
  the now-empty profile
**And** the app-side per-`siteId` residue is dropped too — the pending
  debounced nav-state capture is cancelled and `removeStatesForSite(siteId)`
  runs — since it does not live in the container and is replayed on the
  next activation (ETP-022)

#### Scenario: Profile deleted on site deletion

**Given** site A exists with profile `ws-<siteA.siteId>`
**When** the user deletes site A
**Then** `ContainerIsolationEngine.onSiteDeleted` is called once the
  frame after the commit has unmounted A's webview (CONT-010)
**And** `ContainerNative.deleteContainer("<siteA.siteId>")` removes
  the profile and all of its on-disk data, since nothing binds it
**And** the legacy `CookieIsolationEngine.preDeleteCookieCleanup` is
  NOT called (cookies live in the profile, so it would be a no-op
  anyway)

### Requirement: CONT-010 — A delete takes its site off the list before it deletes its container

A site's delete SHALL take it off the list, and with it the loaded set and
the screen, and let go of its webview, in the page's commit, which also
closes the tabs it hosted (LIR-023) and sweeps what the app kept for it
(CONT-004's stores); its container SHALL be deleted only after the next
frame has unmounted the site's webview. A delete that deleted the container
first, as one did, left the site on the list while it awaited: a frame or a
tap built its webview again, on the container being deleted, which iOS and
macOS then keep and Android recreates ([BUG-038](../../../docs/bugs/038-container-deleted-under-a-live-view.md)).
An archive's close keeps the same order (ARCH-014). A settings import
deletes no container: it keeps every listed site the backup does not carry,
and a site it carries again keeps its own (BACKUP-017,
[`SiteImport`](../../../lib/controllers/site_import.dart)).

#### Scenario: An import keeps every listed site's container

**Given** sites A and B are listed, and B is loaded
**When** the user imports a backup that carries A and not B
**Then** B stays listed, leaves the loaded set and the screen in the
  import's commit, and keeps its container
**And** A keeps its container (`test/site_import_test.dart`; `Inv_Retired`
  in the import worlds of `formal/activation.tla`)

#### Scenario: A tap during a delete does not keep the container

**Given** site A is on screen
**When** the user deletes A and taps it before the commit lands
**Then** the tap's activation is superseded by the commit, or, if it
  reached the container step, deletes the container it made
**And** once the delete ends A is not listed, loaded, on screen or mounted,
  and its container is not on disk (`Inv_Retired` in the delete world of
  `formal/activation.tla`)

#### Scenario: A second delete of a site already off the list changes nothing

**Given** two deletes of site A are in flight
**When** the second's commit lands after the first's
**Then** the lists and the activation version are as the first left them

### Requirement: CONT-003 — Same-Base-Domain Sites Coexist

In profile mode, two sites that share a base domain SHALL be able to
load and run concurrently with fully isolated cookies, `localStorage`,
`IndexedDB`, ServiceWorkers, and HTTP cache.

#### Scenario: Two GitHub accounts loaded simultaneously

**Given** site A (`github.com/personal`) and site B (`github.com/work`)
  both exist
**And** profile mode is active
**When** the user activates site A and then site B without unloading A
**Then** site A is NOT unloaded (no `_unloadSiteForDomainSwitch` call)
**And** both sites are in `_sites.loaded`
**And** site A's session cookies are not visible to site B and vice
  versa
**And** site B logging out does not log site A out

#### Scenario: Switching back to a still-loaded sibling preserves session

**Given** sites A and B (above) are both loaded with active sessions
**When** the user switches from A to B and back to A
**Then** site A's session is intact — no re-login, no reload, no
  capture-nuke-restore cycle ran

#### Scenario: Sites stay loaded across webspace switches

**Given** profile mode is active
**And** site A is in webspace `Work` and site B is in webspace `Personal`
**And** both A and B have been loaded
**When** the user switches webspace from `Work` to `Personal`
**Then** site A is NOT unloaded (it remains in `_sites.loaded` and its
  webview stays in the IndexedStack), even though it isn't part of the
  newly-active webspace
**Because** the per-site container isolates A's state from B's, so
  keeping A resident is harmless and avoids the cost of re-creating
  the webview if the user switches back

The orchestration lives in
[`SiteUnloadEngine.indicesToUnloadOnWebspaceSwitch`](../../../lib/services/site_unload_engine.dart),
which returns `{}` when `useContainers == true` and delegates to the
legacy `WebspaceSelectionEngine` otherwise. To prevent unbounded growth
under this policy, two backstops apply:

1. **LRU cap**
   ([`kMaxLoadedSites`](../../../lib/services/site_unload_engine.dart),
   currently 20). Activation evicts least-recently-used loaded sites
   when adding the new site would exceed the cap. The two-tier
   priority keeps the active site (hard-protected) and active-webspace
   sites (soft-keep) loaded in preference to stale sites from other
   webspaces.
2. **OS memory pressure**
   (`WidgetsBindingObserver.didHaveMemoryPressure`). Each event
   promotes one site one lifecycle tier deeper through the activation
   table's pressure plan, which picks from
   [`ActivationTable.pressureResident`](../../../lib/controllers/activation_table.dart),
   else `pressureCleared` (see webview-pause-lifecycle). The OS controls the curve: if
   pressure persists, the callback fires again and the next site is
   picked. One-per-event matches
   the OS signaling cadence and avoids over-evicting on transient
   pressure (e.g. another foregrounded app spike). Mirrors
   Flutter's own `ImageCache` reactivity pattern.

#### Scenario: Memory pressure during re-activation does not strand state

**Given** profile mode is active
**And** site A is loaded but not the currently-active site
**When** the user activates A and the OS fires
  `didHaveMemoryPressure` between the version bump and the eventual
  webview resume
**Then** A is NOT picked as the eviction victim
**Because** `activate` records its target in
  `SiteRuntime.activating` (set in the try block, cleared in
  finally); `SiteRuntime.retentionPriority` ranks it `activating`,
  which no eviction takes, alongside the `active` current site. Without the in-flight
  guard, mid-activation eviction would dispose A's webview, leaving
  `activate` to call `resumeWebView()` on a null controller
  (no-op) — the IndexedStack would re-create a fresh webview on next
  paint, silently wiping the user's URL/scroll/session.

#### Scenario: Memory pressure during a double tap does not strand state

**Given** site A is loaded but not the currently-active site
**When** the user taps A twice before the first activation lands
**And** the OS fires `didHaveMemoryPressure` while the second is in flight
**Then** A is NOT picked as the eviction victim
**Because** `SiteRuntime.activating` records the `activationVersion` the
  activation began at with its target, and only that activation clears it:
  the superseded first tap, whose target is the same, leaves the second's
  marker in place.

### Requirement: CONT-004 — Orphan Garbage Collection

The system SHALL sweep profiles whose owning site no longer exists.

#### Scenario: Startup sweep

**Given** `ProfileStore` contains profiles for siteIds A, B, C
**And** the persisted site list contains only A and C (B was deleted
  in a previous session before profile mode was enabled, or via a
  crash mid-deletion)
**When** the app launches and `StartupController.restore` runs
**Then** `ContainerIsolationEngine.garbageCollectOrphans({A, C})` is
  invoked
**And** profile `ws-B` is deleted
**And** profile `ws-A` and `ws-C` are preserved

#### Scenario: GC is a no-op when nothing is orphaned

**Given** every profile in `ProfileStore` corresponds to a live site
**When** GC runs
**Then** no profile is deleted
**And** the call returns 0

#### Scenario: A tap during the launch sweep binds after it

**Given** the launch sweep (`ContainerIsolationEngine.sweepBeforeBind`) has started, which restore does as soon as the site list is read
**And** the grid already takes taps, from the sites' commit on
**When** an activation asks for its site's container before the sweep is done
**Then** `ensureContainer` waits for the sweep, so no container is bound while `deleteContainer` may still remove it
**And** a sweep that failed holds back no container after it

Test: `test/container_isolation_engine_test.dart` ("the launch sweep").

### Requirement: CONT-005 — Native-Side Bind Before Construction

The Profile API binding SHALL run before any session-bound operation
on the WebView, on both Android and iOS / macOS. The constraints
differ in shape but are equivalent in effect:

- **Android.** `WebViewCompat.setProfile` throws
  `IllegalStateException` if the WebView has already done `loadUrl`,
  `evaluateJavascript`, `addJavascriptInterface`,
  `addDocumentStartJavaScript`, or
  `CookieManager.setAcceptThirdPartyCookies(webView, ...)`. Stock
  `InAppWebView.prepare()` runs all of those synchronously inside
  `FlutterWebViewFactory.create()`, before `onWebViewCreated` fires
  Dart-side. So the bind has to happen at the top of `prepare()`.
- **iOS / macOS.** `WKWebViewConfiguration.websiteDataStore` is
  copied at `WKWebView(frame: configuration:)` and frozen — there is
  no `setWebsiteDataStore(_:)` on a live WKWebView. So the bind has
  to happen during `preWKWebViewConfiguration(settings:)`, before the
  configuration reaches the WKWebView constructor.

In both cases, a post-hoc bind from `onWebViewCreated` is too late.
The fix lives in the WebSpace fork of `flutter_inappwebview`
(monorepo at <https://github.com/theoden8/flutter_inappwebview>,
pinned by `dependency_overrides` in
[`pubspec.yaml`](../../../pubspec.yaml)). Per-platform changes:

- `flutter_inappwebview_android`: adds `containerId: String?`
  to `InAppWebViewSettings`, binds it via
  `ProfileStore.getOrCreateContainer` + `WebViewCompat.setProfile` at
  the very top of `prepare()`.
- `flutter_inappwebview_ios`: adds the same `containerId` field
  on the Swift side, sets
  `configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier:
  WebSpaceProfile.uuid(for: profileName))` in
  `preWKWebViewConfiguration` before
  `WKWebView(frame: configuration:)` runs. The UUID is derived
  deterministically from the profile name via SHA-256 (Apple's API
  requires a UUID; our siteIds are opaque strings).
- `flutter_inappwebview_macos`: same shape as the iOS change,
  applied to the macOS plugin.

From Dart, [`WebViewFactory.createWebView`](../../../lib/services/webview.dart)
sets the stock [`inapp.InAppWebViewSettings.containerId`] field to
`ws-<siteId>` whenever container mode is supported. The fork
serializes that field through its standard `toMap()` and the native
side picks it up directly — there is no WebSpace-side subclass of
`InAppWebViewSettings` anymore.

#### Scenario: Bind happens during `prepare()`

**Given** profile mode is supported, a `siteId` is set, and the
  WebSpace fork is resolved via `dependency_overrides` in
  `pubspec.yaml`
**When** the `InAppWebView` is constructed
**Then** `InAppWebView.prepare()` reads
  `settings.containerId` and calls
  `ProfileStore.getOrCreateContainer` followed by
  `WebViewCompat.setProfile(this, profileName)` BEFORE
  `addJavascriptInterface`, `addDocumentStartJavaScript`,
  `setAcceptThirdPartyCookies`, or any other session-bound op
**And** the subsequent `webView.loadUrl(initialUrlRequest)` runs
  under the bound profile
**And** every cookie / `localStorage` / IDB / ServiceWorker / cache
  write throughout the WebView's lifetime is partitioned to that
  profile

#### Scenario: Stock plugin (or `containerId == null`) is unaffected

**Given** the `containerId` field is null (iOS, macOS, legacy
  Android with `cachedSupported == false`, or any code path that
  does not opt in)
**When** `prepare()` runs
**Then** the fork's bind block early-returns and `prepare()`
  proceeds unchanged
**And** behavior matches stock upstream `flutter_inappwebview_android`

#### Scenario: Same-base-domain sites coexist with isolated state

**Given** sites A (`github.com/personal`) and B (`github.com/work`)
  are both loaded and have completed `prepare()`
**When** A writes a session cookie via JS
**Then** B's cookie jar (read via JS or `getCookies(B.url)`) does
  NOT contain A's cookie — partitioning is enforced by the native
  Profile, not by Dart-level capture-nuke-restore

### Requirement: CONT-006 — Cookie Ops via ContainerCookieManager

Every per-site cookie operation (read, delete, block) SHALL route
through [`ContainerCookieManager`](../../../lib/services/container_cookie_manager.dart)
in profile mode, which calls the plugin's `getCookies` and `deleteCookie`
through `cookieChannel` with
`webViewController: controller.nativeController`. The WebSpace
fork honors that parameter on every platform: Android's
`MyCookieManager.java` walks to the bound
`androidx.webkit.Profile.getCookieManager()`; iOS/macOS's
`MyCookieManager.swift` walks to the WebView's
`WKWebsiteDataStore.httpCookieStore`. `ContainerCookieManager` is the
peer of [`CookieManager`](../../../lib/services/webview.dart) — the
two are siblings in `_WebSpacePageState`, never composed; exactly
one is non-null per the engine selection.

This subsumes [ISO-011](../per-site-cookie-isolation/spec.md#requirement-iso-011---per-site-cookie-blocking)
in profile mode. HttpOnly cookies, which the prior JS-eval
(`document.cookie = ...`) approach could not touch, are now
deletable because the operation happens in the native cookie store.

One cookie op does not route through `ContainerCookieManager`: the
download path's read
([DL-003](../downloads/spec.md#requirement-dl-003--https-downloads)),
which runs inside `WebViewFactory` holding the native controller and no
site model. It carries `webViewController:` directly, which is the
mechanism `ContainerCookieManager` itself uses, so the jar resolution is
identical. The invariant that matters is the argument, not the wrapper:
any op that omits it addresses the default jar, which in profile mode is
empty. [test/js/container_cookie_scope_funnel.test.js](../../../test/js/container_cookie_scope_funnel.test.js)
fails on a `cookieChannel` call that drops it, and on a handle on the
plugin's cookie manager anywhere but `cookie_manager.dart`, which would
bypass both that rule and CONT-009.

#### Scenario: Cookie blocking targets the per-site profile

**Given** profile mode is active and Site A has `_ga` blocked via
  `BlockedCookie(name: "_ga", domain: ".google.com")`
**When** the page sets `_ga` and `onCookiesChanged` fires
**Then** `ContainerCookieManager.deleteCookie(controller: ...,
  url: A.currentUrl, name: "_ga", domain: ".google.com")` runs
**And** the patched plugin routes the delete to A's profile cookie
  store via `webViewController:`
**And** Site B's profile is unaffected — its own `_ga` (if any) is
  still there

#### Scenario: HttpOnly cookies are deletable

**Given** Site A blocks an HttpOnly cookie (typical: a server-set
  session token)
**When** `ContainerCookieManager.deleteCookie` runs
**Then** the cookie is removed from the profile's cookie store —
  the delete reaches the native cookie manager, not
  `document.cookie` (which can't see HttpOnly entries)

#### Scenario: DevTools cookie inspector shows the per-site jar

**Given** profile mode is active and Site A is the current site
**When** the user opens DevTools → Cookies tab
**Then** `_refreshCookies` calls
  `ContainerCookieManager.getCookies(controller: ..., url: ...)`
  (per [DEVTOOLS-002](../developer-tools/spec.md#requirement-devtools-002---cookie-inspector))
**And** the listed cookies match Site A's per-profile jar — what
  the page itself sees, including HttpOnly entries — not the
  global default jar (which in profile mode is unused)

#### Scenario: Legacy mode is unchanged

**Given** legacy mode (`_useContainers == false`)
**When** any cookie op runs (blocking, DevTools delete, etc.)
**Then** `_profileCookieManager` is null and the call branches to
  the existing `CookieManager` path, byte-identical to
  pre-Profile-API behaviour

### Requirement: CONT-009 - A Container Jar That Fails Is Not an Empty Jar

`ContainerCookieManager` SHALL fail with `CookieJarFailure` when the
plugin's cookie channel fails, through the same `cookieChannel` the shared
jar uses ([ISO-014](../per-site-cookie-isolation/spec.md#requirement-iso-014---a-jar-that-fails-is-never-read-as-empty)),
and SHALL NOT answer a failed read with an empty list. A site's cookie
list is saved to secure storage on every page load, so an empty answer
would delete the stored copy that backups and archive moves carry.

Its callers answer the failure: the mirror after a page load keeps the
site's last saved cookies; an archive move carries the site's own list
across; a blocked cookie the jar refuses to delete stays for the next load;
the cookie inspector says the store failed (DEVTOOLS-002).

#### Scenario: A container read that fails

**Given** profile mode is active and Site A's webview is bound to its
  container
**When** a read of A's jar fails on the channel
**Then** `ContainerCookieManager.getCookies` throws `CookieJarFailure`
**And** A's cookie list and its stored copy are unchanged

#### Scenario: An archive move whose read fails

**Given** profile mode is active and Site A is being moved into an archive
**When** the read of A's live jar fails
**Then** the cookies A's model holds are the ones that cross into the
  archive

### Requirement: CONT-008 — No Unscoped Global Cookie Ops in Profile Mode

In profile mode the app SHALL NOT issue a cookie operation that carries
no site with it. Concretely, `CookieManager.deleteAllCookies()` (the
global-jar clear, which the plugin resolves against its own internal
state rather than an argument) SHALL only run when
`_useContainers == false`.

The clear reclaims nothing in profile mode — each site owns its jar and
the default jar is unused (CONT-006) — so the op is pure risk. It is the
shape that made [BUG-007](../../../docs/bugs/007-native-shared-state-races.md)
attempt 4 destructive: a container-scoped read had poisoned the fork's
static `CookieManager` memo, so an unscoped clear emptied a live
container's jar and flushed the wipe to disk, surfacing a launch later
as a logged-out site (issues #524, #525). The fork's memo is fixed as of
`v6.2.0-beta.3-privacy-v6`; this requirement keeps the app from
depending on that fix being correct.

Enforcement is three-layer: [`OrphanSweepEngine`](../../../lib/services/orphan_sweep_engine.dart)
owns the branch (`clearLegacyGlobalCookieJar` runs only under
`!useContainers`), a structural CI gate
([test/js/global_cookie_clear_funnel.test.js](../../../test/js/global_cookie_clear_funnel.test.js))
fails on a new ungated call site, and
[test/fork_cookie_manager_invariant_test.dart](../../../test/fork_cookie_manager_invariant_test.dart)
reads the fork source this checkout actually resolved and fails if a bump
reintroduces the memo mislabel underneath the app-side gate.

#### Scenario: Post-paint orphan sweep in profile mode

**Given** profile mode is active and the app has just painted after a
  home-shortcut cold launch, with Site A loaded
**When** the deferred startup GC runs `sweepOrphanStorage`
**Then** every per-site storage sweep runs (cookies, proxy passwords,
  HTML imports, webview state)
**And** `CookieManager.deleteAllCookies()` is NOT called
**And** Site A's profile cookie jar still holds its session

#### Scenario: Post-paint orphan sweep in legacy mode

**Given** legacy mode (`_useContainers == false`)
**When** the deferred startup GC runs `sweepOrphanStorage`
**Then** the per-site sweeps run first
**And** `CookieManager.deleteAllCookies()` runs last, clearing residue
  of deleted sites from the single shared jar — byte-identical to
  pre-container behaviour

#### Scenario: Settings import with no site to activate

**Given** a settings backup is imported and the restored
  `currentIndex` is null, so no site is activated
**When** the import completes
**Then** the pre-import global-jar clear runs only in legacy mode
**And** in profile mode each site's jar is left to its own container

### Requirement: CONT-007 — No GMS in Shipped Artifacts

The Profile API plugin SHALL NOT introduce any
`com.google.android.gms.*`, `com.google.firebase.*`, or
`com.google.android.play.*` classes into the shipped APK.
Enforcement: [scripts/check_no_gms.sh](../../../scripts/check_no_gms.sh)
runs against the built F-Droid APK and fails the build on any hit.

#### Scenario: F-Droid build is clean

**Given** `fvm flutter build apk --flavor fdroid --release` has
  completed
**When** `scripts/check_no_gms.sh build/app/outputs/flutter-apk/app-fdroid-release.apk`
  runs
**Then** it lists no defined packages under any forbidden prefix
**And** exits 0
**And** [test/gms_freedom_test.dart](../../../test/gms_freedom_test.dart)
  passes when run with `--tags ci`

### Requirement: CONT-011 — A Device Without Containers Says So

Where `Isolation.probe` resolves to the shared jar, App Settings SHALL show
a warning row at the head of the categories that apply to every site,
saying the sites share one storage, with an explanation behind its hint:
what the shared jar costs (same-domain sites cannot be open together;
local storage, IndexedDB, service workers and the cache are shared; link
routing, notifications and the per-site proxy router are unavailable) and
which web engines provide containers. Where containers run, the row is
absent.

#### Scenario: Android System WebView without MULTI_PROFILE

**Given** the System WebView does not report `MULTI_PROFILE`
**When** the user opens App Settings
**Then** a warning row titled "Sites share one storage" heads the
  "Every site" group
**And** its hint names the costs and the engines that provide containers

#### Scenario: Containers supported

**Given** `Isolation.probe` resolved to containers
**When** the user opens App Settings
**Then** no such row is shown

### Requirement: CONT-012 — Flows Know a Site by Its Id

A step table, the residency and jar engines, a wake and the site-set
funnel SHALL compare sites by their id, the key the model knows them by,
never as objects. An import lists a new object under a carried site's id
while a flow in flight still holds the old one, so a comparison of objects
there reads the site as gone, or as another site, where the model still
lists it. Code that means this very object, still listed after an await,
SHALL say so (`holdsObject`, `indexOfObject`). In a library that declares
step tables, the `model_identity` analyzer rule refuses an implicit
comparison of two sites: `==`, `!=`, `contains`, `indexOf`, `lastIndexOf`,
`remove`, `containsKey`, `containsValue` and a map lookup.

#### Scenario: A removal names its site by id

**Given** sites A and B are listed, A loaded
**When** a removal names A through another object carrying A's id
**Then** the listed A leaves the list and the loaded set

#### Scenario: A wake across an import

**Given** a background wake checks site A headless
**When** an import lists A again under its id before the check opens
**Then** the wake finds its plan entry for A and checks it

## Implementation Details

### Logic Engines

- [`ContainerIsolationEngine`](../../../lib/services/container_isolation_engine.dart)
  — pure-Dart engine. Methods: `ensureContainer(siteId)`,
  `clearForSite(siteId)`, `onSiteDeleted(siteId)`,
  `garbageCollectOrphans(activeSiteIds)`. No Flutter imports, no
  `setState`, no `context`. Constructor takes a [`ContainerNative`]
  instance so tests can inject a mock.
- [`CookieIsolationEngine`](../../../lib/services/cookie_isolation.dart)
  — unchanged. Used as the fallback engine when
  `ContainerNative.isSupported()` is false.
- Engine selection lives in
  [`_WebSpacePageState`](../../../lib/main.dart) as a single cached
  `bool _useContainers`, resolved during `StartupController.restore`.

### Native Bridge

[`ContainerNative`](../../../lib/services/container_native.dart) is an
abstract Dart interface with two implementations:

- `_MethodChannelContainerNative` (Android) — talks to
  [`WebSpaceContainerPlugin.kt`](../../../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/WebSpaceContainerPlugin.kt)
  via `MethodChannel('org.codeberg.theoden8.webspace/profile')`.
  `isSupported()` is cached after the first call.
- `_StubContainerNative` (iOS, macOS, fallback) — every method is a
  no-op; `isSupported()` returns `false`.

The Android plugin finds the WebViews flutter_inappwebview created
internally by inspection rather than by forking the plugin: profile
binding attaches *after* the WebView exists. (`WebInterceptPlugin` finds
its view by platform view id instead, DNS-022.)

### Per-WebView Bind Site

[`WebViewFactory.createWebView`](../../../lib/services/webview.dart)
constructs the stock [`inapp.InAppWebViewSettings`] with the desired
container name in the `containerId` field. The WebSpace fork
(resolved via `dependency_overrides` in
[`pubspec.yaml`](../../../pubspec.yaml)) reads that field during
construction and binds the WebView:

```dart
final containerId = (ContainerNative.instance.cachedSupported &&
        config.siteId != null)
    ? 'ws-${config.siteId}'
    : null;

final settings = inapp.InAppWebViewSettings(containerId: containerId)
  ..javaScriptEnabled = config.javascriptEnabled
  ..userAgent = config.userAgent
  ..thirdPartyCookiesEnabled = config.thirdPartyCookiesEnabled
  // … other fields …
  ..isInspectable = kDebugMode;

return inapp.InAppWebView(
  initialSettings: settings,
  initialUrlRequest: ...,
  onWebViewCreated: (controller) async {
    // Profile is already bound natively by the time this fires.
    // No Dart-side bind step needed.
    ...
  },
);
```

`cachedSupported` is the synchronous getter on
[`ContainerNative`](../../../lib/services/container_native.dart),
populated during `StartupController.restore` (the same pass that resolves
`_useContainers`). The first webview a process ever constructs
(before `StartupController.restore` runs to completion) sees
`cachedSupported == false` and takes the non-profile path — but by
then no site has been activated yet, so this case never fires in
practice.

The native interceptor is not race-insensitive: a ContentBlockerHandler set
after the first load lets that document's sub-resources through, so the first
load waits for `WebInterceptNative.attachToView` (DNS-022).

### Per-Site Settings Still Apply

A profile gives storage isolation, not behavior changes. Per-site
settings — language, geolocation/timezone spoof, WebRTC policy, user
scripts, content blocking, ClearURLs, DNS blocklist, cookie blocking,
the external-link mode — remain `WebViewConfig`-driven
and propagate to nested webviews via `launchUrl` →
`InAppWebViewScreen` exactly as today (per the CLAUDE.md
"Per-site settings MUST apply to nested webviews" rule).

Adding profiles changes *where cookies and storage live*, not *which
JS gets injected*.

## Files

### Modified
- `android/app/build.gradle` — adds `androidx.webkit:webkit:1.12.1`
- `android/app/src/main/kotlin/.../MainActivity.kt` —
  instantiates `WebSpaceContainerPlugin`
- `lib/main.dart` — caches `_useContainers`, gates engine selection in
  `activate` and `SiteEditingController.deleteSite`, runs orphan GC in
  `StartupController.restore`
- `lib/services/webview.dart` — sets `InAppWebViewSettings.containerId`
  (`containerIdFor`) when it builds a site's WebView

### Created
- `android/app/src/main/kotlin/.../WebSpaceContainerPlugin.kt` —
  native plugin
- `lib/services/container_native.dart` — Dart interface + Android
  MethodChannel impl + iOS / macOS stub
- `lib/services/container_isolation_engine.dart` — pure-Dart engine
- `test/container_isolation_engine_test.dart` — engine unit tests with
  `MockContainerNative`
- `scripts/check_no_gms.sh` — GMS scanner script
- `test/gms_freedom_test.dart` — CI-tagged test that shells out to
  the scanner
- `openspec/specs/per-site-containers/spec.md` — this specification

## iOS / macOS Path Forward (Not This Spec)

The Dart interface in
[`lib/services/container_native.dart`](../../../lib/services/container_native.dart)
is cross-platform from day one. The iOS/macOS implementation is
gated behind a flutter_inappwebview enhancement: the plugin's
`InAppWebViewSettings` does not yet expose `websiteDataStoreId`, and
`WKWebViewConfiguration.websiteDataStore` is set at WKWebView
construction time. There is no Android-style post-construction
reflection hook on iOS — `setWebsiteDataStore(_:)` doesn't exist on
a live WKWebView.

Three tracked options when the iOS work is scheduled:

1. **Upstream PR / vendored fork.** Add
   `String? websiteDataStoreId` to `InAppWebViewSettings`. Swift
   side wraps
   `configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(...))`
   under `if #available(iOS 17, macOS 14)`. Floor: iOS 17 / macOS 14.
   Estimated patch size: ~50 LOC.
2. **Method-swizzle `WKWebView.init(frame:configuration:)`** in our
   own Swift layer, rewriting `configuration.websiteDataStore` before
   the real init runs. Possible but fragile across iOS versions and
   raises App Store review questions.
3. **Replace the plugin's WKWebView post-construction.** Fights the
   platform-view machinery; pays a full reload on every site
   activation (no scroll/JS-heap/BFCache continuity within a
   webspace). Strict regression vs. today's capture-nuke-restore.

(1) is the recommended path. Tracking issue:
[flutter/flutter#151055](https://github.com/flutter/flutter/issues/151055).

When iOS plumbing lands:

1. Replace `_StubContainerNative` in `container_native.dart` with a
   MethodChannel impl on iOS/macOS, and switch
   `ContainerNative.instance` selection to include
   `Platform.isIOS || Platform.isMacOS`.
2. Add `WebSpaceContainerPlugin.swift` registered via the shared
   runner.
3. Adjust the bind call site: iOS needs the data store assigned to
   `WKWebViewConfiguration` *before* construction, so the
   Dart-side path threads `websiteDataStoreId` into
   `InAppWebViewSettings` rather than binding after the fact.
4. iOS-specific test: verify `websiteDataStoreId` is threaded into
   the settings dict for activation paths.

## Testing

### Unit Tests

```bash
fvm flutter test test/container_isolation_engine_test.dart
```

Engine tests cover:

- Unsupported-platform short-circuit (no native ProfileStore is
  touched when `isSupported() == false`)
- Idempotency of repeated `ensureContainer` calls
- `onSiteDeleted` only drops the named site
- Orphan GC against the live siteId set
- Empty-active-set GC (every profile dropped)

### Integration Tests

The legacy [test/cookie_isolation_integration_test.dart](../../../test/cookie_isolation_integration_test.dart)
continues to cover the fallback path; it exercises
`CookieIsolationEngine` directly and is unaffected by the new
engine selection.

### CI Integrity Check

```bash
fvm flutter build apk --flavor fdroid --release
bash scripts/check_no_gms.sh build/app/outputs/flutter-apk/app-fdroid-release.apk
fvm flutter test --tags ci test/gms_freedom_test.dart
```

CI calls `scripts/check_no_gms.sh` directly so a missing APK is a
hard failure rather than a skipped test. The Dart wrapper is for
local-dev convenience.

## Manual Testing

Profile-mode hardware (Android with a System WebView reporting
`MULTI_PROFILE`):

1. Create two sites on the same domain, e.g. `github.com/personal`
   and `github.com/work`.
2. Activate site A, log in.
3. Activate site B *without unloading A* — confirm A stays in the
   IndexedStack (no `_unloadSiteForDomainSwitch` log line) and a
   different login screen appears.
4. Log into site B with a different account.
5. Switch back to A — its session is intact, no reload, no
   capture-nuke-restore log lines.
6. Inspect app data dir
   (`/data/data/org.codeberg.theoden8.webspace/app_webview_<profile>/`):
   confirm one directory per profile, each with its own `Cookies`,
   `Local Storage/`, `IndexedDB/`, `Service Worker/`, `Cache/`.
7. Delete site A — confirm its profile dir is gone and B's is
   intact.

Legacy hardware (Android System WebView not reporting
`MULTI_PROFILE`):

1. Confirm at startup `LogService` reports `Profile API not
   supported — using CookieIsolationEngine fallback`.
2. Repeat the existing
   [openspec/specs/per-site-cookie-isolation/spec.md](../per-site-cookie-isolation/spec.md)
   manual tests — behavior must be identical to before this change.

iOS / macOS:

- Behavior is unchanged. `_useContainers` is `false`, the legacy
  engine handles isolation. Run the
  per-site-cookie-isolation manual tests.
