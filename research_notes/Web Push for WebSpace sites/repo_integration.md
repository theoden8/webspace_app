# Web Push for WebSpace sites: repo integration map

All paths are relative to the repo root `/home/user/webspace_app` (read at its working-tree state on 2026-12-01). "Source" links point at the file; line numbers are given in the text.

## 1. What the current notification stack does, and where it stops

### Takeaway
WebSpace polyfills only the page-context Notifications API (`Notification`, `requestPermission`, page-context `ServiceWorkerRegistration.showNotification`/`getNotifications`) and bridges it to `flutter_local_notifications`. It never touches `PushManager`. Background delivery is a periodic poll: the OS wakes the app (iOS `BGAppRefreshTask`, Android WorkManager every 15 min), the app reloads each notification site or opens it in a headless webview, and posts for it if its title's unread count rose. The spec explicitly says real server push is out of reach, because there is no subscription endpoint and the worker scope cannot be patched.

### Cited Findings
**NOTIF-002 (verbatim, spec lines 33-74):**
> "The system SHALL inject a JavaScript polyfill at `DOCUMENT_START` (with `forMainFrameOnly: false`) on every site that defines `window.Notification`, `Notification.permission`, `Notification.requestPermission()`, and the `Notification` constructor. The polyfill bridges to Dart via `addJavaScriptHandler`. WKWebView does not expose the Web Notifications API natively; on Android we polyfill anyway for code-path uniformity and consistent per-site enforcement." — [openspec/specs/web-push-notifications/spec.md:33-35](openspec/specs/web-push-notifications/spec.md)

**Scenario "True server-driven web push is out of reach by design" (verbatim, lines 69-74):**
> "**Given** a site delivers notifications from inside its Service Worker's `push` or `message` event handler (the standard Web Push pattern)
> **When** the push event fires
> **Then** WebSpace does NOT deliver the notification, because the handler runs in the worker global scope which a page-injected script cannot patch, and the app has no Web Push subscription endpoint
> **And** this is a known architectural limit: WebSpace delivers what the site's page-context JS posts while the page is running, plus what a background wake finds (NOTIF-014), not true server push" — [spec.md:69-74](openspec/specs/web-push-notifications/spec.md)

**The original design deferred the Push API on purpose:** "Web Push API (`navigator.serviceWorker.pushManager`, VAPID)... Future work, not v1." — [openspec/changes/archive/2026-09-17-web-push-notifications/design.md:33](openspec/changes/archive/2026-09-17-web-push-notifications/design.md). The proposal says the same: "Full Push API support would require a server-side push relay — out of scope." — [proposal.md:54](openspec/changes/archive/2026-09-17-web-push-notifications/proposal.md)

**Every NOTIF id in the spec, one line each** ([spec.md](openspec/specs/web-push-notifications/spec.md)):
- NOTIF-001 (l.8): `requestPermission()` is answered from the per-site toggle. Offered only where each site has its own container (iOS 17+, macOS 14+, Linux WPE 2.40+, Android `MULTI_PROFILE`). Hidden on the shared jar.
- NOTIF-002 (l.33): the polyfill described above. Page-context SW `showNotification` is bridged. A worker-scope `push` is out of reach.
- NOTIF-003 (l.76): tapping a notification activates the originating site, including from a cold start and when a screen covers the page.
- NOTIF-004 (l.115): the per-site toggle is opt-in. Every consumer reads `effectiveNotificationsEnabled`, which forces it off for archive-tier sites.
- NOTIF-005 (l.152): one refresh request (iOS BGAppRefresh / Android unique periodic work) is in place while any site has notifications on (`RefreshScheduleEngine.next`).
- NOTIF-005-I (l.172): iOS uses a `beginBackgroundTask` grace window plus `BGAppRefreshTask`.
- NOTIF-005-A (l.220): Android uses WorkManager every 15 min and no foreground service: "Apps that notify from the background are woken by a push channel (FCM, APNs) rather than staying resident".
- NOTIF-006 (l.312): a 5-min foreground timer reloads background notification sites that are not on screen.
- NOTIF-007 (l.340): OS permission is asked before the first post. Linux has none to ask.
- NOTIF-008 (l.367): wake diagnostics, trace lines, and the developer-mode "Simulate background refresh" and "Send test notification" buttons.
- NOTIF-009 (l.407): tag-replacement semantics. An untagged post gets a unique id, and the OS tag is the `siteId`.
- NOTIF-010 (l.433): the handler judges the frame from the plugin's frame identity. A cross-origin frame's post is dropped unless that origin was allowed (PERM-002).
- NOTIF-020 (l.454): a document the site does not own is asked for itself. Where no surface can ask (a headless check, a site off screen), an unanswered origin is denied.
- NOTIF-011 (l.475): any notification site vetoes the app-background JS pause, because Android's `pauseTimers()` is process-global.
- NOTIF-012 (l.517): adb Scenario P tests delivery from a server-held unread count, not from a post on load.
- NOTIF-013 (l.549): a wake lasts until its loads settle (20 s deadline) plus 15 s `afterLoad`, within the `WakeTask` budget (iOS 23 s, Android 45 s).
- NOTIF-014 (l.604): an unread-count fallback post read from the title. Baselines sit in `WakeBaselineStore` (plaintext SharedPreferences). Incognito baselines stay in memory only. Not exported.
- NOTIF-015 (l.649): no foreground service and no extra iOS background mode for notifications. "Delivering in real time from the background takes a push channel that wakes the app, which is how other apps do it, not a process kept alive."
- NOTIF-016 (l.689): a wake checks every notification site: a live one reloaded, others in a headless webview from the same `SitePosture`. The skip reasons are listed there.
- NOTIF-017 (l.827): notification sites are preloaded at launch, after the launched site settles.
- NOTIF-018 (l.879): on Linux/macOS, "Keep running when closed" makes a close hide the window, so pages keep posting.
- NOTIF-019 (l.926): a tray or menu-bar icon while hidden, listing notification sites and their unread counts.
- NOTIF-021 (l.983): a wake leaves no headless check running, a refused dispose included (`Inv_HeadlessOwned`).
- NOTIF-022 (l.1017): a wake commits the cookie jars (`CookieCommits.now`) before returning (BUG-047).

**The polyfill** ([lib/js/notification_polyfill.js](lib/js/notification_polyfill.js), 59 lines):
- l.11: `permission` starts at `'default'` when `CONFIG.notificationsEnabled`, else `'denied'`.
- l.40-44: it then adopts the per-frame answer from the `webNotificationPermission` handler.
- l.30-38: `requestPermission` calls `webNotificationRequestPermission`.
- l.37: `window.Notification` is defined non-writable and non-configurable.
- l.50-58: it overrides `ServiceWorkerRegistration.prototype.showNotification` (page context only) and stubs `getNotifications` to return `[]`.
- The comment at l.48-49 says worker-scope push "remain[s] unsupported by design".
- It never references `PushManager`, `pushManager` or `PushSubscription`. A grep of `lib/`, `android/`, `ios/`, `linux/` and `macos/` finds no such symbol anywhere.

**Shim wiring:**
- `ShimGroup.notificationPolyfill('notification_polyfill', frames: ShimFrames.all)` — [lib/settings/shim_group.dart:43](lib/settings/shim_group.dart)
- It is built in `PageScripts` from `posture.page.notifications` — [lib/services/page_scripts.dart:218-220](lib/services/page_scripts.dart)
- The builder is `buildNotificationPolyfillShim` → `PageJs.notificationPolyfill.withConfig({'notificationsEnabled': ...})` — [lib/services/notification_polyfill_shim.dart](lib/services/notification_polyfill_shim.dart)

**Dart handlers** ([lib/services/page_handlers.dart](lib/services/page_handlers.dart)):
- `webNotification` (l.509-538) is registered only if `config.posture.page.notifications`.
- It checks `config.speaksForSite()` and then `requesterOf(controller, config:, frame: call)` plus `_mayNotify(from, grants:)`.
- It ignores any page-supplied siteId and posts with `config.posture.siteId`.
- `webNotificationRequestPermission` (l.571-584) and `webNotificationPermission` (l.589-605) are the other two handlers.
- `_mayNotify` (l.110-119) returns `grants?.notifications(...) ?? (from.standing == Standing.own)`.

**NotificationService** ([lib/services/notification_service.dart](lib/services/notification_service.dart)):
- It is a singleton over `FlutterLocalNotificationsPlugin` (l.50-58).
- Init settings cover Android, Darwin (iOS and macOS) and Linux (`LinuxInitializationSettings(defaultActionName: 'Open')`) (l.108-131). It creates the Android channel `webspace_web_notifications` (l.135-149).
- `show({siteId, title, body, tag, siteUrl, origin})` (l.266-336) drops the post if OS permission is denied, resolves `NotificationTarget`, puts the payload `{'siteId': ...}` on it, and records `_lastPostedAt`.
- `NotificationOrigin { page, unreadFallback, test }` (l.17). Linux `osPermission()` returns true (l.225).

**BackgroundTaskService** ([lib/services/background_task_service.dart](lib/services/background_task_service.dart)):
- It uses method channel `org.codeberg.theoden8.webspace/background_task` (l.39-40) and the `onBackgroundRefresh` callback (l.46).
- It is enabled only on iOS and Android: `bool get _enabled => hostIsIOS || hostIsAndroid;` (l.50). On every other platform each method is a no-op (l.34).

**BackgroundSitesController.wake()** ([lib/controllers/background_sites_controller.dart:226-268](lib/controllers/background_sites_controller.dart)):
- It revives Tor, waits for Tor if a notification site needs it (TOR-006), runs `_wakeEngine.wake(_wakeHost, since:)`, then `await _cookies.now()` (NOTIF-022), then persists baselines.
- The dispatch at l.390-394 runs `refreshSites()` if the tick lands on screen (Android), otherwise `wake()`.

**BackgroundWakeEngine** ([lib/services/background_wake_engine.dart](lib/services/background_wake_engine.dart)):
- Types: `WakeSkip` reasons (l.21-41, including `legacyIsolation`, `localPage`, `incognito`, `proxyUnavailable`, `overlayNeedsProxy`, `torDown`, `proxyConflict`, `activationInFlight`, `blockersNotAttached`, `headlessFailed`, `appInForeground`) and `WakeTask` budgets (l.288-299).
- `static WakePlan plan(...)` (l.368-378): live first, then headless unless blocked.
- `wakeTable` (l.653-661) is "printed into `activation.tla`", with places `WakePlace` (l.549-560).

**`wakeCandidateFor`** ([lib/controllers/wake_candidates.dart:30-55](lib/controllers/wake_candidates.dart)) blocks a headless check in this order:
1. legacy isolation;
2. a non-http URL;
3. `effectiveIncognito`;
4. `waitsForTor`;
5. a proxy that cannot be bound.

**`headlessCheckConfig`** ([lib/web_view_model_headless.dart:11-18](lib/web_view_model_headless.dart)) builds a `WebViewConfig` from the same `sitePosture(...)` with `hooks.unattended()` and `initialUrl: initUrl`.

**`HeadlessSiteChecks.openHeadlessCheck`** ([lib/services/headless_site_check.dart:40-](lib/services/headless_site_check.dart)):
- It refuses an unbindable proxy (SEC-009) and an overlay with no proxy (LEAK-016).
- It builds the page scripts with `own: null` and registers page handlers with `grants: null` (l.89).
- It denies permissions and windows.

**Android**
- [NotificationRefreshWorker.kt](android/app/src/main/kotlin/org/codeberg/theoden8/webspace/NotificationRefreshWorker.kt):
  - It dispatches to Dart through `NotificationRefreshDispatcher`. If no engine is reachable it calls `WorkerFlutterEngine.start` (l.36-49).
  - Timeouts are 60 s, or 120 s when it started the engine cold (l.91-92). It always returns `Result.success()`.
- [WorkerFlutterEngine.kt](android/app/src/main/kotlin/org/codeberg/theoden8/webspace/WorkerFlutterEngine.kt): it runs the default entrypoint with `--background-wake` (l.24, 63-66) and registers `EnginePlugins`. It is main-thread confined (BUG-007).
- `kBackgroundWakeArg`/`ProcessLaunch.backgroundWake`: [lib/services/launch_context.dart:3-19](lib/services/launch_context.dart); `main.dart` switches on it at l.229.
- [BackgroundTaskAndroidPlugin.kt](android/app/src/main/kotlin/org/codeberg/theoden8/webspace/BackgroundTaskAndroidPlugin.kt): `backgroundRefreshReady` (l.53), `enqueueUniquePeriodicWork` (l.127), `UNIQUE_NAME = "webspace-notification-refresh"` (l.148), `NotificationRefreshDispatcher.dispatch` (l.159-208).

**iOS**
- [ios/Runner/BackgroundTaskPlugin.swift](ios/Runner/BackgroundTaskPlugin.swift): `BGTaskScheduler.register` for `org.codeberg.theoden8.webspace.notification-refresh` (l.186, 278-291), `handleRefreshTask` (l.307), `scheduleNextRefresh` (l.356).
- `UIBackgroundModes` = `audio`, `fetch`, `processing` ([ios/Runner/Info.plist:94-99](ios/Runner/Info.plist)). There is no `remote-notification` mode, and no `aps-environment` entitlement anywhere under `ios/` or `macos/` (grep found none).

**Linux/macOS:** posts go through `flutter_local_notifications`, with no permission to ask on Linux (NOTIF-007). There is no background task on desktops (`_enabled` above). The desktop path for running in the background is NOTIF-018/019 (window hide plus tray).

**`notificationsEnabled`:**
- The field is declared at [lib/web_view_model.dart:370-375](lib/web_view_model.dart).
- `effectiveNotificationsEnabled => ArchiveFold.notifications(stored:, archived: isArchiveTier)` (l.592-597).
- It is resolved into `SitePage.notifications` at l.835.
- `SiteField.notificationsEnabled` carries `qr: QrShare.carried, review: QrReview.grantedWhenOn, legacyKeys: ['backgroundPoll']` — [lib/settings/site_field.dart:78-81](lib/settings/site_field.dart)

### Inferences
- A real Push API would be a second surface beside NOTIF-002. NOTIF-002's out-of-reach scenario, and NOTIF-005-A/NOTIF-015's wording ("woken by a push channel... rather than staying resident"), would be amended rather than contradicted: NOTIF-015 already names a push channel as the sanctioned alternative to a resident process.
- The natural Dart owner of "a push arrived for site X → post or run" is `BackgroundSitesController` (the CLAUDE.md note says to extend `NotificationService`, `BackgroundTaskService` or `BackgroundSitesController` rather than `_WebSpacePageState`), and the delivery sink is `NotificationService.show(...)`. A push-delivered post probably needs a new `NotificationOrigin` value (for example `push`) so the background log tells it apart.
- A push could reuse the wake as a targeted wake: the same `BackgroundWakeEngine.plan`, filtered to the one site the push names, with the same `WakeSkip` reasons and `headlessCheckConfig`.

### Gaps
- I did not read the full iOS Swift plugin or BackgroundTaskAndroidPlugin bodies beyond the cited lines.
- I did not verify whether `flutter_local_notifications` on macOS needs extra entitlements for a push-triggered post. It already posts locally today.

## 2. Service-worker and worker reach

### Takeaway
No app-installed script runs inside a service worker on any platform. The worker shim reaches only dedicated and shared workers through a `blob:` wrapper, and service workers are explicitly "out of reach" because `register()` rejects `blob:` URLs. On Android the only native touchpoint is per-profile network interception of service-worker requests (CB-022). There is no API in use, or in the pinned inappwebview fork, that delivers a `push` event to a service worker.

### Cited Findings
**Worker shim (WORK-*):**
- Limitations: "**Service workers.** Out of reach: `ServiceWorkerContainer.register()` rejects `blob:` script URLs." — [openspec/specs/worker-shim-propagation/spec.md:452-453](openspec/specs/worker-shim-propagation/spec.md)
- The requirements are WORK-001..009 (l.26-394). `ShimGroup.worker('worker_shim', frames: ShimFrames.all)` is at [lib/settings/shim_group.dart:60](lib/settings/shim_group.dart).

**CB-022** ([openspec/specs/content-blocker/spec.md:1298-1333](openspec/specs/content-blocker/spec.md)):
- "A service worker's requests reach the service worker controller of the WebView profile it runs in, never a webview's client... Where each site has its own container (a WebView profile, `MULTI_PROFILE`), each attach of a site's webview SHALL give the site's profile a service worker client that is the interceptor of that webview, with that profile's service workers let onto the network."
- "A webview in the default profile is left to the app-wide block made at launch."
- The feature graduated from Experimental.

**ServiceWorkerBlockers.kt** ([android/.../ServiceWorkerBlockers.kt](android/app/src/main/kotlin/org/codeberg/theoden8/webspace/ServiceWorkerBlockers.kt)):
- `attach(workers, interceptor, siteId)` sets `SiteServiceWorkerClient(interceptor)` and `blockNetworkLoads = false` (l.23-29).
- `ProfileWorkers.of(webView)` returns null for `Profile.DEFAULT_PROFILE_NAME` (l.45-48). It works per profile through `ServiceWorkerController` (l.54-65).

**App-wide SW block at launch** ([lib/main.dart:87-99, 148](lib/main.dart)):
- `blockServiceWorkerNetwork()` calls `ServiceWorkerController.setBlockNetworkLoads(true)` and `setServiceWorkerClient(null)` on Android.
- Its comment: "We never use service-worker functionality ourselves (no offline pages, no push), so blocking SW network is no functional loss."

**Not in the fork:** a grep of the pinned fork (`~/.pub-cache/git/flutter_inappwebview-ca861a2c...`) for `PushManager`, `webPush`, `_WKWebPush` or `processPushMessage` finds nothing.

**iOS limitation:** CLAUDE.md states "iOS has no way to run a page between wakes: no foreground service, no Web Push in WKWebView apps" — [CLAUDE.md "Per-site web push notifications"](CLAUDE.md)

### Inferences
- A W3C `PushManager` has to be a page-context polyfill, a new `PageJs` script under a new `ShimGroup` with `frames: ShimFrames.all` (CLAUDE.md "If the field controls JS in `initialUserScripts`..."). It would define `PushManager`/`registration.pushManager.subscribe/getSubscription/permissionState` and bridge through a new JS handler to Dart.
- Delivering into the service worker's `push` handler is not reachable with today's engines from the app side, since no injected code runs in the SW scope. So the realistic delivery modes are:
  - (a) post a notification from the push payload directly through `NotificationService` (the payload must then be decrypted app-side, per RFC 8291), or
  - (b) treat the push as a targeted wake: open the site (live or headless) so its page JS catches up and posts.

  Mode (a) diverges from W3C semantics: the site's SW never sees the payload.
- The Android SW block/unblock (main.dart and CB-022) matters only if the design wants the SW to fetch on push. Under CB-022 a site's SW is already on the network through its blockers once its webview has attached.

### Gaps
- I could not confirm from repo sources whether Android System WebView, WKWebView or WPE expose any native hook to dispatch a `push` event to a registered SW. The repo has none, and the fork has none.

## 3. Per-site posture and adding a per-site field

### Takeaway
A per-site push toggle or setting goes through `SiteField` (save/read/QR decision) and a `SitePosture` group (probably `SitePage`, beside `notifications`), with any archive or incognito fold in `site_overrides.dart`. The budget table records the per-site field axis at about 7 edits in 4 files against a budget of 3, with the model's constructor as debt.

### Cited Findings
**`SitePage` record:** it holds `bool notifications` among `javascript`, `userAgent`, `externalLinks` and other fields — [lib/services/site_posture.dart:70-90](lib/services/site_posture.dart). `SitePosture` has every field required (l.1-30 doc).

**SiteField enum:**
- It declares `QrShare { carried, withheld }`, `QrReview`, and `BackupShare { carried, withheld }` ("everything a site's JSON holds, but for trust the user gave other origins on this device (PERM-002)") — [lib/settings/site_field.dart:1-25](lib/settings/site_field.dart)
- Fields kept out of both backup and QR: `originChoices` (l.90-91) and `onionLocation` (l.124-125).

**`ArchiveFold.notifications`** is `stored && !archived`. `ArchiveFold.incognito` is `stored || archived` — [lib/services/site_overrides.dart:38-80](lib/services/site_overrides.dart)

**CLAUDE.md recipe "Per-site settings MUST apply to nested webviews":**
1. a `SiteField` case with arms in `web_view_model_json.dart`;
2. a `SitePosture` group field resolved in `WebViewModel.sitePosture`, with overrides via an `effective*` getter;
3. the consumer reads `config.posture.<group>.<field>`.

The budget table row reads: "per-site field | 3 | ~7 edits, 4 files". — [CLAUDE.md](CLAUDE.md)

### Inferences
- A push subscription is not configuration. It is device-local state (endpoint URL, keys, distributor token), like `originChoices` or `onionLocation`. If it lives on the model at all, it should be `qr: QrShare.withheld, backup: BackupShare.withheld`. Better still, it lives in a separate `SecureJsonStore` (section 5), not in the site's JSON.
- The toggle can probably be `notificationsEnabled` itself (push implies notifications), plus an app-level choice of transport (`AppPref`) and maybe a per-site opt-in. A new per-site boolean is a new `SiteField` (QR `review: QrReview.grantedWhenOn`, like `notificationsEnabled`).

### Gaps
- I did not read `web_view_model_json.dart` or the constructor to count the exact edit sites for a new field.

## 4. Isolation and privacy constraints (proxy, Tor, incognito, archive)

### Takeaway
Every Dart-side connection made on a site's behalf must take an `OutboundProxy` made for that site, and the app's own connections use `OutboundProxy.app`. A push transport is structurally different: the long-lived connection belongs to the device and transport, not to the site. On Android with UnifiedPush that connection is held by another app (the distributor), outside WebSpace's proxy entirely, which needs a new coverage-matrix row (LEAK-007). Archive-tier sites must get no push at all (ARCH-006 forces notifications off, and ARCH-001 forbids any archive-correlated app-tier state). Incognito sites keep nothing across restarts, and the wake already refuses a headless check for them.

### Cited Findings
**BUG-030 (status: open, narrowed):** "A proxy is resolved only as an `OutboundProxy`, and an `OutboundProxy` is a site's, which only stamping its tag makes, or the app's, by name (`OutboundProxy.app`, `OutboundProxy.ofApp`)." Its invariant: "a Tor connection made for a site carries that site's tag." — [docs/bugs/030-tor-tag-lost-before-the-resolver.md:1-30](docs/bugs/030-tor-tag-lost-before-the-resolver.md)

**`OutboundProxy`** ([lib/services/outbound_http_types.dart:21-90](lib/services/outbound_http_types.dart)):
- `OutboundProxy.ofSite(stored, site:)` stamps the site's Tor tag.
- `OutboundProxy.app` is for "Traffic that belongs to no site (a preview before a site exists, a suggestion's icon, the global scripts)" on the app-global Tor tag (PROXY-011).
- `.resolved` is "Applied at every outbound seam, Dart-side HTTP *and* the native webview proxy".

**LEAK-002:** "Every Dart-side outbound HTTP call that may carry user-identifying traffic SHALL go through `outboundHttp.clientFor(...)`". The `raw_http_client` lint enforces it — [openspec/specs/ip-leakage/spec.md:110-125](openspec/specs/ip-leakage/spec.md)

**LEAK-007 coverage matrix:** "Adding a new outbound seam without registering it here is a spec violation."
- The app-global rows are ClearURLs, DNS blocklist, content-blocker lists, LocalCDN, timezone data and OSM tiles ("Global only").
- The Linux integration tier runs under a deny-by-default egress allowlist (`scripts/egress_allowlist.txt`, INTEG-016).
- Source: [ip-leakage/spec.md:583-627](openspec/specs/ip-leakage/spec.md)
- Threat model, category 3: "App-global Dart-side outbound HTTP... Initiated from Dart with no site context, must respect the *app-global* outbound proxy." (l.36-40)

**Precedents for app-level connections:**
- `fetchViaAppProxy` is the app-wide proxy GET used for datasets and web-extension fetches — [lib/services/outbound_http.dart:479-498](lib/services/outbound_http.dart), [lib/services/web_extension_library.dart:135-137](lib/services/web_extension_library.dart)
- `OutboundProxy.app` users: `location_picker.dart:123`, `app_settings.dart:370`, `add_site.dart:131/876/974`, `dev_tools.dart:134`, `dispatch_picker_sheet.dart:195`.

**TOR-003:** a per-site SOCKS username = `siteId`, or `__webspace_app_global__` for app-global traffic. Circuits are "isolated per site and never per destination" — [openspec/changes/add-ios-tor-proxy/specs/tor-proxy/spec.md:80-92](openspec/changes/add-ios-tor-proxy/specs/tor-proxy/spec.md). Related: TOR-006 (background grace and wake start Tor), TOR-008 (fail-closed before bootstrap), TOR-025 (external tor such as Orbot on Android, with per-site credentials).

**PROXY-008:** Android without `MULTI_PROFILE` serializes sites under one process-wide proxy rule. PROXY-013 routes each site through its own upstream via the relay where containers exist — [openspec/specs/proxy/spec.md:237-245, 887-892](openspec/specs/proxy/spec.md). BUG-037 (open) covers a background load landing on another site's route — [docs/bugs/037-background-load-on-another-route.md](docs/bugs/037-background-load-on-another-route.md)

**NOTIF-016 skip list** (a headless check is skipped when it "could send its traffic somewhere the user did not ask for"): legacy jar, unbindable proxy (SEC-009), Tor not up (TOR-008), `RouteFree` false (PROXY-008, TOR-014), an activation or nested open in flight, Android interceptor not attached, an imported page — [spec.md:715-737](openspec/specs/web-push-notifications/spec.md)

**Incognito:**
- "nothing the site stores during a session — cookies, localStorage, IndexedDB, ServiceWorker registrations, HTTP cache, the last-visited URL, the last seen page title — survives an app restart" — [openspec/specs/incognito-mode/spec.md:5-10](openspec/specs/incognito-mode/spec.md). Requirements INC-001..007 (l.34-173).
- `wakeCandidateFor` blocks headless checks for `effectiveIncognito` (`WakeSkip.incognito`: "an incognito site keeps no session a headless check can use"); see [wake_candidates.dart:44-45](lib/controllers/wake_candidates.dart) and [background_wake_engine.dart:24](lib/services/background_wake_engine.dart).
- Baselines for incognito sites are not persisted ([background_sites_controller.dart:272-278](lib/controllers/background_sites_controller.dart)).

**Archive:**
- ARCH-001: "The active app state SHALL be byte-identical regardless of whether the device has zero or N archives where all are closed. No counter, flag, version, salt, MRU entry, or feature-touched marker may vary with archive presence or count." — [openspec/specs/archive/spec.md:106-108](openspec/specs/archive/spec.md)
- ARCH-006 matrix: `notificationsEnabled` is "always `false`" because notification sites "register in iOS `BGAppRefreshTask` / Android `WorkManager`... all observable beyond archive state". `incognito` is always `true` — [archive/spec.md:295-312](openspec/specs/archive/spec.md). CLAUDE.md says a new per-site feature MUST re-run the ARCH-006 audit and extend the override matrix in `WebViewModel`.
- Precedent: NOTIF-014's `WakeBaselineStore` reasons that archive sites "never reach the wake... so the entry cannot vary with archive presence (ARCH-001)" ([spec.md:620-626](openspec/specs/web-push-notifications/spec.md)).

### Inferences
- **Site-side requests:**
  - The page's own `subscribe()` → `POST endpoint to app server` is ordinary page traffic and already goes through the site's webview proxy.
  - Any Dart-side fetch the feature makes for a site (for example a VAPID key lookup, or a fetch of an icon named in a push payload) must take `OutboundProxy.ofSite`, through `model.outboundProxy`.
- **Transport connection:**
  - The device ↔ push-server connection is not "on a site's behalf"; it carries all sites' pushes. Under BUG-030's dichotomy it is the app's, so `OutboundProxy.app` if WebSpace opens it itself (for example a built-in ntfy/WebSocket client on Linux).
  - It must then be registered as a new LEAK-007 row. If it is held by an external distributor (UnifiedPush on Android/Linux), it bypasses WebSpace's proxy entirely; that row needs an argued exemption like "the user's distributor app owns this connection".
  - The push server learns: (a) the device's IP (unless the distributor proxies), (b) the timing of pushes for every subscribed site, (c) which application servers (by their POST source) talk to this device. That correlates sites a per-site Tor circuit was meant to separate.
  - A design should at least refuse, or warn about, push for sites whose route is Tor or a proxy, much as `WakeSkip.torDown`/`proxyUnavailable` refuse headless checks.
- **Per-site subscriptions:** each site's subscription (endpoint plus keys) should be per `siteId` and per origin, never shared between sites, so the application servers cannot link sites by a shared endpoint token. This requires one push registration per site, or per site × origin.
- **Incognito:** a subscription persisted across restarts violates "nothing... survives an app restart". So an incognito site should either get no push or an in-memory subscription dropped at exit (with unsubscribe at the distributor).
- **Archive:** archive-tier sites must be forced off through an `ArchiveFold` arm (`effective*`). Any app-tier record (a distributor registration, an endpoint, an AppPref) must not vary with archive presence (ARCH-001). That means no registration for an archive site at all, and distributor-side registrations must not be keyed by an archive site's id.

### Gaps
- I did not read PROXY-011 or TOR-025 in full, or `docs/security/` reviews for push-relevant SEC findings.
- I did not check whether the egress allowlist script would need an entry for a push server in the Linux integration tier.

## 5. Secrets: subscription keys and endpoints

### Takeaway
Push subscription private keys (the P-256 ECDH key and the auth secret per RFC 8291) and distributor tokens are secrets. They belong in a `SecureJsonStore` on `Keystores.credentials` (first_unlock, so a wake with the device locked can read them), never in a site's JSON, backups or QR codes, with an `OrphanStore` entry and a PWD-005 export test.

### Cited Findings
**`Keystores`** ([lib/services/keystore.dart:18-43](lib/services/keystore.dart)):
- `credentials` uses `KeychainAccessibility.first_unlock` "so a background wake with the device locked can still read them".
- `aeadKeys` is the iOS default `unlocked`, "so a wake with the screen locked cannot read them (BUG-027)".
- `SecureJsonStore<T>` takes `keystore`, `key`, `decode`, `encode`, `isEmpty`, `onFailure` and `queue` (l.88-100).

**`OrphanStore`** ([lib/services/orphan_sweep_engine.dart:3-37](lib/services/orphan_sweep_engine.dart)):
- Values: cookies, proxyPasswords, httpAuthCredentials, htmlImports, webViewState, blockStatsSites, siteIcons, iconImages.
- Each takes an `OrphanScope`: `session` (incognito entries are orphans, INC-006) or `configuration`.
- "A new store is a new value here; [OrphanSweepTargets.removeOrphans] switches over it, so the binding does not compile until the store is swept."

**PWD-005 gate:** "Every secret store keeps its secret out of a backup... A new store fails here until it says which" — [test/js/secret_stores_export.test.js:1-60](test/js/secret_stores_export.test.js)

**CLAUDE.md "Adding a new credential / secret"** asks for:
- a `SecureJsonStore` on `Keystores.credentials`, never a new option set (BUG-027);
- no JSON serialization;
- hydration on load;
- an `OrphanStore` entry;
- a post-import notice;
- a regression test that the secret never appears in `exportToJson`.

The budget table: "secret store | 2 | 6".

**QR-003** excludes secrets, identity, session and content keys from the QR payload — [openspec/specs/site-settings-qr/spec.md:114-150](openspec/specs/site-settings-qr/spec.md). `SiteField` withholds device-local trust from both (section 3).

### Inferences
- The scope is `OrphanScope.session`: a subscription is session-like state the site created, not typed configuration. This also makes incognito sites' entries orphans at the startup sweep, which matches INC-006.
- On site delete the sweep should also unsubscribe at the distributor. The sweep's `removeOrphans` is the hook.
- On settings import the subscriptions do not travel, so after an import the sites must re-subscribe. The site's server still holds a stale endpoint, which the "Tell the user post-import" step could mention.

### Gaps
- I did not inspect `ProxyPasswordSecureStorage` (the template) or `SiteListStore.load` hydration in detail.

## 6. Permissions and origins: whose subscription is it?

### Takeaway
Today the notification permission is per site for its own documents (`Standing.own` → granted when the toggle is on) and per origin for any other document (PERM-002 `OriginChoices`, `SitePermission.notifications`). Both are judged on the platform-reported frame origin, never the page's word. A push subscription would follow the same split: owned by the site for its own origin, and asked for separately (or refused) for embedded or foreign origins. A headless check answers no foreign origin.

### Cited Findings
**`Standing { own, embedded, foreign }`** ([lib/services/site_origins.dart:59-73](lib/services/site_origins.dart)):
- `SiteOrigins.owns(origin)` matches the site's scheme and domain claims (or its onion) (l.25-35).
- `standing(top:, frame:)` gives foreign if the top is not owned, own if the frame is the top's origin, else embedded (l.37-42).
- `originOf` normalizes to `scheme://host[:port]` (l.44-56).

**PERM-001:** "A site's capture grants... SHALL serve only the documents the site owns... The requesting frame's origin SHALL come from the platform... never from the page" — [openspec/specs/web-camera-access/spec.md:583-600](openspec/specs/web-camera-access/spec.md)

**PERM-002:** every other origin is asked once per capability ("the camera, the microphone, screen sharing, the device's live location, notifications and protected content"). The answer is remembered per origin across restarts; "A site off screen asks no other origin: an unanswered one is denied." — [web-camera-access/spec.md:627-650](openspec/specs/web-camera-access/spec.md)

**`SitePermission`:** `notifications(capture: null)` is one of six. `OriginChoices` "stays on this device: a backup and a QR share leave it out" — [lib/settings/origin_choices.dart:7-40](lib/settings/origin_choices.dart)

**Handler logic:** `_mayNotify` falls back to `from.standing == Standing.own` when `grants` is null, as in a headless check ([page_handlers.dart:110-119](lib/services/page_handlers.dart); [headless_site_check.dart:89](lib/services/headless_site_check.dart)). `webNotificationPermission` reads `grants?.notificationState(...)` (page_handlers.dart:595-604).

**NOTIF-010 / NOTIF-020:** a cross-origin frame's post is dropped unless its origin is allowed. A document the site does not own is asked for itself — [spec.md:433-473](openspec/specs/web-push-notifications/spec.md)

### Inferences
- The subscription should belong to (site, origin), where the origin is the SW registration's origin, taken from the platform frame identity (`requesterOf`), never a page-supplied scope.
- For `Standing.own` a subscription is allowed iff the site's notifications are on.
- For `embedded` or `foreign` it should either be refused outright (simplest, and arguably right because a third-party iframe's SW is storage-partitioned and its pushes would arrive under the site's name) or gated by a PERM-002 answer for `SitePermission.notifications`.
- A move of the site's mode to Block must forget foreign answers (`afterModeChange`) and should also unsubscribe.
- Delivery must post with the site's `siteId` (NOTIF-010's "The target `siteId` stays the webview's own, never the page's"), so a push is routed by the app's own (siteId, origin) → subscription table, never by anything in the payload.

### Gaps
- I did not read `GrantStore.notifications`/`notificationState` in `media_grant_engine.dart`.

## 7. Native plumbing precedents (Android plugins, flavors, Linux D-Bus)

### Takeaway
Android plugins that need no activity are registered once in `EnginePlugins`, so the worker's cold engine gets them too, and they log through `AppLog`. There are no flavor-specific dependencies today, and a CI gate forbids any GMS, Firebase or Play class in the F-Droid APK, so FCM is ruled out for the shipped F-Droid flavor. Linux already uses the Dart `dbus` package (`^0.8.1`) for the StatusNotifierItem tray, which is the precedent for a Dart-side UnifiedPush D-Bus connector on Linux.

### Cited Findings
**`EnginePlugins`:** "The plugins that need no activity, registered on every engine the app runs: the activity's, and the one [WorkerFlutterEngine] starts for a background wake (NOTIF-016). One list, so the worker's engine cannot miss one". `AppLog.attach(engine)` comes first — [android/.../EnginePlugins.kt:6-33](android/app/src/main/kotlin/org/codeberg/theoden8/webspace/EnginePlugins.kt)

**Flavors** ([android/app/build.gradle:86-104](android/app/build.gradle)): `fdroid` (debug signing), `fdebug` and `fmain` (release signing). The dependencies block (l.288-316) has no flavor-scoped `fmainImplementation`: `androidx.webkit:webkit:1.14.0`, `androidx.credentials:credentials:1.5.0`, `androidx.work:work-runtime-ktx:2.9.1`, plus desugar.

**CONT-007:** "SHALL NOT introduce any `com.google.android.gms.*`, `com.google.firebase.*`, or `com.google.android.play.*` classes into the shipped APK", checked on the built F-Droid APK by `scripts/check_no_gms.sh` — [openspec/specs/per-site-containers/spec.md:694-712](openspec/specs/per-site-containers/spec.md), [scripts/check_no_gms.sh:1-20](scripts/check_no_gms.sh), [test/gms_freedom_test.dart:8-22](test/gms_freedom_test.dart)

**Manifest:** the permissions include `POST_NOTIFICATIONS` and the `FOREGROUND_SERVICE_MEDIA_PLAYBACK` / `_MEDIA_PROJECTION` types only — [android/app/src/main/AndroidManifest.xml:2-42](android/app/src/main/AndroidManifest.xml). The NOTIF-015 gate allows only those two foreground-service types (`ALLOWED_TYPES`), and pins iOS `UIBackgroundModes` to exactly `['audio','fetch','processing']` — [test/js/notification_no_foreground_service.test.js:24-26, 79-83](test/js/notification_no_foreground_service.test.js)

**Linux D-Bus:** `dbus: ^0.8.1` ("Named for the failures file_picker's Linux portal reports... already locked through it") — [pubspec.yaml:58-60](pubspec.yaml). `StatusNotifierTray` imports `package:dbus/dbus.dart` and speaks StatusNotifierItem plus dbusmenu, with a Flatpak `--talk-name` caveat — [lib/services/status_notifier_tray.dart:6, 24-31](lib/services/status_notifier_tray.dart); NOTIF-019 [spec.md:926-960](openspec/specs/web-push-notifications/spec.md)

**`BUG-007`** rules apply to any new native state touched from callbacks or IO threads (`Guarded<T>`, `SiteEventInbox`, structural gate `test/js/native_shared_state.test.js`) — CLAUDE.md "Adding native code that mutates shared state".

### Inferences
- **Android:** a UnifiedPush connector receiver (a `BroadcastReceiver`/`Service` the distributor calls) would live in a new Kotlin plugin registered in `EnginePlugins`, logging through `AppLog`.
  - When a push arrives with no engine, it needs the same cold-start path the worker uses (`WorkerFlutterEngine.start` with `--background-wake`, or a sibling argument such as `--push`). The receiver gets only about 10 s of BroadcastReceiver time, so it likely has to enqueue an expedited or one-time WorkManager job that runs the existing worker machinery.
  - Expedited work on API < 31 may run as a foreground service, which the NOTIF-015 gate would flag. This needs checking.
  - Incoming events from the receiver thread should go through `SiteEventInbox` or `Guarded`.
- **FCM:** permissible at most in `fmain`, behind flavor-scoped dependencies, and `check_no_gms.sh` would still need to pass on F-Droid. No such split exists today, so it would be a new pattern. A UnifiedPush-only design avoids it.
- **iOS/macOS:** real push requires APNs (an `aps-environment` entitlement and the `remote-notification` background mode). The `remote-notification` mode would fail the NOTIF-015 `UIBackgroundModes` gate as written, so that gate and NOTIF-015 must be amended deliberately. APNs also needs a WebSpace-operated relay, a server the project does not run today.
- **Linux:** a UnifiedPush D-Bus connector can be written in Dart on the existing `dbus` package, owned by a service plus a `DesktopWindow`-like runner hook. Flatpak would need a `--talk-name` or `--own-name` grant, as with the tray. Without NOTIF-018 (keep running) the app is not alive to receive anything, unless D-Bus activation is set up.

### Gaps
- I did not read `BackgroundTaskAndroidPlugin.kt` lines 53-232 in full, the debug `NotificationRefreshDebugReceiver`, or `LaunchChannels`.

## 8. Formal-model obligations

### Takeaway
The wake is already a step table printed into `formal/activation.tla`: its headless checks are running sites under `Inv_OneRoute`, `Inv_ChecksOffScreen` and `Inv_HeadlessOwned`, with dedicated worlds. A push-triggered flow that opens a site live or headless would either reuse the wake's table (a wake restricted to one site, which keeps the existing proofs) or be a new flow, which the "flow in the model" budget and the pre-push `verify.sh` rule make costly.

### Cited Findings
**Wake table:** "A background wake as a step table (NOTIF-013, NOTIF-014, NOTIF-016), printed into `activation.tla`: the checks it runs headless are running sites (`headless`), so the proxy rules range over them... Each check asks the activation's `RouteFree` and claims its place before its route and open await" — [lib/services/background_wake_engine.dart:653-661](lib/services/background_wake_engine.dart). The places are `wake`, `background`, `foreground`, `wAsk`, `wApply`, `wOpen`, `wMiddle`, `wClose`, `wCloseNext` and `done` (l.549-560).

**Invariants** ([formal/activation.tla](formal/activation.tla)):
- `Inv_OneRoute` (l.311): a running set includes `headless` (l.310).
- `Inv_ChecksOffScreen == fore => headless = {}` (l.318).
- `Inv_HeadlessOwned == headless # {} => \E g \in Flows : fl[g].kind = "wake"` (l.322).
- `Reach_WakeBeside` (l.525).

**Worlds:** `wakeContainers`, `wakeTorContainers` and `wakeArchiveContainers` (NOTIF-021), with env `Env.notifyAll` / `Env.wakesUp` — [test/formal_model/checks.dart:519-560, 883-892](test/formal_model/checks.dart). The wake table is registered in [test/formal_model/models.dart:31, 58, 153, 203](test/formal_model/models.dart).

**BUG-024** ("Notifications never arrive while WebSpace is in the background", status: open) and **BUG-037** ("A site loaded in the background runs on another site's proxy", status: open, model `Inv_OneRoute`) — [docs/bugs/024-...md:1-12](docs/bugs/024-background-notifications-never-arrive.md), [docs/bugs/037-...md:1-10](docs/bugs/037-background-load-on-another-route.md)

**CLAUDE.md rules:**
- "await step in an engine | 1 (a `Step`)".
- "flow in the model | its own checks and one per flow it shares a variable with".
- "Formal verification runs before the push... A change under `formal/`, to a step table, a `Def`, an engine a table runs or the printer is pushed only after... `./formal/verify.sh --resume`".
- "A new step on a hot flow is measured."

### Inferences
**What a push can reuse from the wake without new model work:**
- `plan` and `WakeSkip` (route safety, Tor, incognito, legacy jar);
- `RouteFree` asked at `wAsk`;
- the headless open and close with the refused-dispose arm (NOTIF-021);
- closing every check on foreground;
- `CookieCommits.now` (NOTIF-022);
- "one wake runs at a time: a wake asked for while one runs joins it" (NOTIF-016).

**Lowest-risk design:** a push becomes a wake input naming one site, so `WakeFlow.plan` is filtered to that site (or the payload is posted directly with no webview at all). Either way no new flow kind enters `activation.tla`.

- A direct post (decrypt the payload in Dart → `NotificationService.show`) touches no model variable (no `loaded`, `headless` or `fore`), so it needs no table at all. That is the cheapest in formal terms.
- A new flow kind (for example a "push" flow that opens a site) would need its own checks, worlds where it meets the activation, wake, preload and import flows, footprints, and mutants in `mutants.dart` / `planted_mistakes_test.dart`.

### Gaps
- I did not read `formal/README.md#composition-by-footprint` or count the existing wake actions' footprints.

## 9. Licence policy for a new native library

### Takeaway
A new Gradle dependency (for example `org.unifiedpush.android:connector`) is caught by `test/js/licence_policy.test.js` until `openspec/specs/legal/components.tsv` has a `gradle:<group>:<artifact>` row (licence, `linked`, version, what it was read from). Every transitive Maven artifact's POM licence must map through `maven_licences.tsv` to an SPDX id that `licences.tsv` allows, which `tool/check_maven_licences.js` checks in CI. No GPL/AGPL may be linked, and LGPL ships only as a replaceable shared library (LICENSE-001, LICENSE-004).

### Cited Findings
**LICENSE-001:** "No GPL or AGPL code SHALL be built, linked or bundled into a distributed artifact, whatever brings it in: a pub package, a crate, a pod, a Gradle dependency... LGPL code SHALL ship only as a shared library the user can replace" — [openspec/specs/legal/spec.md:130-152](openspec/specs/legal/spec.md). Related: LICENSE-002 (l.248), LICENSE-003 (attribution collected, l.281), LICENSE-004 (l.349).

**`components.tsv`:** "Every third-party component a build file pulls in outside pub and Cargo... test/js/licence_policy.test.js fails on a pull site with no row, a row no build file pulls in, a licence licences.tsv does not allow for how the component ships, and a pin that is not the build's". Existing rows include `gradle:androidx.work:work-runtime-ktx	Apache-2.0	linked		its POM` — [openspec/specs/legal/components.tsv:1-8, 18-20](openspec/specs/legal/components.tsv)

**`licences.tsv`:** the allowed SPDX ids with `linked`/`shared`, for example `Apache-2.0 linked`. An unlisted licence is refused — [licences.tsv:1-15](openspec/specs/legal/licences.tsv)

**Maven transitive artifacts:** `android/app/maven_licences.gradle` resolves every artifact on the release runtime classpath and its POM licences into `assets/native_notices/maven.json`, checked by `tool/check_maven_licences.js` against `maven_licences.tsv` patterns — [android/app/maven_licences.gradle:1-8](android/app/maven_licences.gradle), [openspec/specs/legal/maven_licences.tsv:1-12](openspec/specs/legal/maven_licences.tsv)

**A pub package** (for example a Dart UnifiedPush plugin) is covered by the same test via `pubspec.yaml` and plugins' own `android/build.gradle` deps (test fixture at [test/js/licence_policy.test.js:175-191](test/js/licence_policy.test.js)).

### Inferences
- Adding the UnifiedPush Android connector needs:
  - a `components.tsv` row;
  - POM licences for it and its transitive deps resolvable through `maven_licences.tsv` (a `gradle:<group>:<artifact>` hand row if a POM names none);
  - the F-Droid APK still passing `check_no_gms.sh`, so the connector's transitive deps must carry no GMS (for example no Play Services-based embedded FCM distributor).
- A Rust or Dart crypto library for RFC 8291 decryption: the pub package `cryptography: ^2.7.0` and `pointycastle` are already dependencies ([pubspec.yaml:43, 79](pubspec.yaml)) and may suffice.

### Gaps
- I did not verify the UnifiedPush connector's actual licence or its transitive dependencies (for example whether recent versions pull in Google Tink, or an embedded FCM distributor in a separate artifact). That needs an external check of its POM.

## 10. GitHub issue #1159

### Takeaway
Issue #1159, "Unable to turn on notifications", was opened 2026-12-01 by `Flashwalker`. It reports that on the site apodex.ai the user cannot turn on push notifications, and attaches two phone screenshots. It is open, with no labels and no comments.

### Cited Findings
- Title "Unable to turn on notifications". Body: "On apodex.ai site i'm unable to turn on push notifications." plus two screenshots (`IMG_20261127_143731`, `Screenshot_2026-12-01-09-29-33-94_...`). State open, 0 comments, no labels, created 2026-12-01T02:30:22Z — [theoden8/webspace_app#1159](https://github.com/theoden8/webspace_app/issues/1159) (read via `gh api`)

### Inferences
- The screenshots' filenames suggest an Android phone. Their contents were not viewable here.
- The most likely mechanism is that the site's "enable push" control feature-detects `PushManager` / `registration.pushManager.subscribe()`. WebSpace provides no `PushManager` (section 1), and Android System WebView does not support the Push API natively. So the site's toggle fails or stays off even if the WebSpace per-site notifications toggle is on.
- An alternative cause: the user had not enabled the per-site `notificationsEnabled`, or the device lacks `MULTI_PROFILE` and the toggle is hidden (NOTIF-001). The issue gives no detail either way.

### Gaps
- The screenshot contents and the user's device, WebView version and per-site settings are unknown. Nothing in the issue confirms which API apodex.ai calls.
