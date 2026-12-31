# web-push-notifications Specification

## Purpose
TBD - created by archiving change web-push-notifications. Update Purpose after archive.

## Requirements

### Requirement: NOTIF-001 - Notification Permission Handling

The system SHALL handle JavaScript `Notification.requestPermission()` calls from web pages and grant or deny based on the per-site notification toggle. Offered only where each site has a container of its own (the restore's `Containers` witness): iOS 17+, macOS 14+, Linux WPE 2.40+, or an Android WebView reporting `MULTI_PROFILE`.

#### Scenario: Site requests notification permission with toggle enabled

**Given** container mode is active
**And** a site has `notificationsEnabled` set to `true`
**When** the site calls `Notification.requestPermission()`
**Then** the polyfill calls the `webNotificationRequestPermission` JS handler
**And** Dart checks the per-site toggle and returns `"granted"`
**And** the site receives `"granted"` as the permission result

#### Scenario: Site requests notification permission with toggle disabled

**Given** a site has `notificationsEnabled` set to `false`
**When** the site calls `Notification.requestPermission()`
**Then** the polyfill returns `"denied"` via the JS handler

#### Scenario: Notification toggles hidden on legacy devices

**Given** the sites share one cookie jar (`SharedJar`)
**When** the user opens site settings
**Then** the `notificationsEnabled` and `backgroundPoll` toggles are not shown

### Requirement: NOTIF-002 - JavaScript Notification Polyfill

The system SHALL inject a JavaScript polyfill at `DOCUMENT_START` (with `forMainFrameOnly: false`) on every site that defines `window.Notification`, `Notification.permission`, `Notification.requestPermission()`, and the `Notification` constructor. The polyfill bridges to Dart via `addJavaScriptHandler`. WKWebView does not expose the Web Notifications API natively; on Android we polyfill anyway for code-path uniformity and consistent per-site enforcement.

#### Scenario: Polyfill is injected on every site

**Given** a webview is being created for a site (iOS or Android)
**When** the page loads
**Then** `window.Notification` is defined before any page script runs
**And** `Notification.permission` is `"granted"` if the site has `notificationsEnabled == true`, otherwise `"denied"`
**And** the polyfill is injected with `forMainFrameOnly: false` so cross-origin iframes also see it

#### Scenario: Site creates a notification via the polyfill

**Given** a site has notification permission granted
**When** the site calls `new Notification("title", { body: "message", icon: "url" })`
**Then** the polyfill calls `flutter_inappwebview.callHandler('webNotification', ...)` with title, body, icon, tag, and `siteId`
**And** Dart receives the call and shows a native notification via `flutter_local_notifications`
**And** the notification is tagged with the originating site's `siteId`

#### Scenario: Notification constructor is a no-op when permission is denied

**Given** a site has `notificationsEnabled == false` (polyfill sees `permission === 'denied'`)
**When** the site calls `new Notification(...)`
**Then** the polyfill returns without invoking the JS bridge
**And** no native notification is shown
**And** the polyfill emits a `console.warn` breadcrumb (`[WebSpace] Notification(...) suppressed: permission denied`) so the suppression is visible in the dev-tools Console

#### Scenario: Page-context Service Worker notification is bridged

**Given** a site has notification permission granted
**And** the site calls `registration.showNotification("title", {...})` from page context (e.g. after `navigator.serviceWorker.ready`)
**When** the override runs
**Then** the polyfill calls `flutter_inappwebview.callHandler('webNotification', ...)` with the same payload shape as the `Notification` constructor
**And** a native notification is shown tagged with the originating `siteId`

#### Scenario: True server-driven web push is out of reach by design

**Given** a site delivers notifications from inside its Service Worker's `push` or `message` event handler (the standard Web Push pattern)
**When** the push event fires
**Then** WebSpace does NOT deliver the notification, because the handler runs in the worker global scope which a page-injected script cannot patch, and the app has no Web Push subscription endpoint
**And** this is a known architectural limit: WebSpace delivers what the site's page-context JS posts while the page is running, plus what a background wake finds (NOTIF-014), not true server push

### Requirement: NOTIF-003 - Notification Tap Navigation

The system SHALL navigate to the originating site when the user taps a notification. This routes through `activate`. In container mode, no domain conflicts occur — the target site simply becomes active.

#### Scenario: User taps a notification for a loaded site

**Given** a native notification was created by Site A
**And** Site A is still loaded in `_sites.loaded`
**When** the user taps the notification
**Then** the app opens (or comes to foreground)
**And** `activate` is called with Site A
**And** Site A becomes the active site

#### Scenario: User taps a notification for a site that was not yet loaded

**Given** a native notification was created by Site A
**And** Site A is not in `_sites.loaded` (e.g., app was restarted)
**When** the user taps the notification
**Then** `activate` adds Site A to `_sites.loaded`
**And** Site A's webview is created with its profile
**And** Site A becomes the active site

#### Scenario: The tap starts the app

**Given** a native notification was created by Site A
**And** no app process is running (the OS reclaimed it, or a background wake's engine posted the notification)
**When** the user taps the notification
**Then** the cold start opens Site A in place of the webspace list
**And** it reads the tap from the plugin's launch details, since a tap that launches the app reaches no tap callback on Android, and one that lands before the plugin initializes is held back the same way on iOS
**And** no shortcut-launch policy (fullscreen, kiosk, home reset) applies

#### Scenario: A screen covers the page

**Given** the app runs with a screen pushed over the page (settings, a sheet)
**When** the user taps a notification from Site A
**Then** the pushed screens close and Site A is on screen

Test: `test/notification_launch_app_test.dart`.

### Requirement: NOTIF-004 - Per-Site Notification Toggle

The system SHALL provide a per-site toggle to control whether the site is allowed to show notifications. Defaults to off (opt-in). Only visible when container mode is active.

#### Scenario: User enables notifications for a site

**Given** a site with `notificationsEnabled` set to `false`
**When** the user enables the notifications toggle in site settings
**Then** `notificationsEnabled` is set to `true`
**And** the setting is persisted

#### Scenario: User disables notifications for a site

**Given** a site with `notificationsEnabled` set to `true`
**When** the user disables the notifications toggle in site settings
**Then** `notificationsEnabled` is set to `false`
**And** any pending notification permission requests from the site are denied

Every runtime consumer SHALL read `WebViewModel.effectiveNotificationsEnabled`,
never the stored `notificationsEnabled` field. The effective getter forces
false for archive-tier sites (ARCH-006); `NotificationService` has no archive
check of its own, and the only gate on the `webNotification` JavaScript
handler is `config.notificationsEnabled`. That covers the site's own
`WebViewConfig` **and** both `launchUrlFunc` call sites, which hand the value
to `InAppWebViewScreen`.

#### Scenario: Archive-tier site posts no notification, in-page or nested

**Given** an archive-tier site whose stored `notificationsEnabled` is `true`
**When** its `WebViewConfig` is built, and when it opens an outbound link in
an `InAppWebViewScreen`
**Then** `config.notificationsEnabled` is `false` in both
**And** the polyfill's bridge handler is never registered, so nothing reaches
`flutter_local_notifications`
**And** no notification naming the archived site can outlive the archive
close in the system shade

### Requirement: NOTIF-005 - Per-Site Background Poll Toggle

The system SHALL provide a per-site toggle that opts the site into background polling. Only visible when container mode is active. In container mode, there are no domain conflicts, so all background-poll sites stay loaded concurrently with their own isolated profiles. Background behavior is platform-dependent — see NOTIF-005-I (iOS) and NOTIF-005-A (Android).

One refresh request (iOS `BGAppRefreshTaskRequest`, Android unique periodic work) SHALL be in place while any site has notifications on, loaded or not. It SHALL be submitted or cancelled when that answer changes, and submitted again as the app leaves the screen, so the iOS request's earliest start counts from then rather than landing a wake on pages the user has just seen. A site switch, an unload or a resume SHALL NOT touch it: a device log showed a submission on each, every one pushing the earliest start out again. The decision is `RefreshScheduleEngine.next` (`test/refresh_schedule_engine_test.dart`).

#### Scenario: App enters background without background-poll sites

**Given** no sites have `backgroundPoll` set to `true`
**When** the app enters the background
**Then** all webviews are paused (existing behavior)

#### Scenario: Multiple same-domain background-poll sites coexist

**Given** Site A (`github.com/personal`) has `backgroundPoll` set to `true`
**And** Site B (`github.com/work`) has `backgroundPoll` set to `true`
**And** container mode is active
**When** both sites are loaded
**Then** both stay loaded concurrently (PROF-003 — no domain conflict)

### Requirement: NOTIF-005-I - iOS Background Strategy

On iOS, the OS suspends apps within seconds of backgrounding. The system SHALL:
1. Provide a grace-period flush via `beginBackgroundTask` (~30s) for in-flight notifications.
2. Schedule `BGAppRefreshTask` for opportunistic refreshes (typically every 15-30 minutes at the system's discretion).
3. Inform the user of these limitations on first use.

#### Scenario: App enters background — grace-period flush

**Given** the platform is iOS
**And** Site A has `backgroundPoll` set to `true` and is loaded
**When** the app enters the background
**Then** the app calls `UIApplication.shared.beginBackgroundTask(expirationHandler:)`
**And** Site A's webview is NOT paused for the duration of the background task
**And** any notifications fired by Site A during the ~30 second grace period are delivered
**And** when the grace period expires, iOS suspends the app

#### Scenario: BGAppRefreshTask runs while app is suspended

**Given** the platform is iOS
**And** Site A has `backgroundPoll` set to `true`
**And** the app is in the background and has been suspended (~30s grace period elapsed)
**When** iOS opportunistically fires the registered `BGAppRefreshTask`
**Then** the app is woken with ~30 seconds of CPU time
**And** Site A's webview is reloaded, or opened headless when it has none (NOTIF-016), and the wake waits for the load to settle (NOTIF-013)
**And** Site A's normal page JS runs and may fire notifications via the polyfill
**And** if it posts nothing while its title's unread count rose, the app posts one for it (NOTIF-014)
**And** only then does the app call `task.setTaskCompleted(success: true)`; the next refresh is rescheduled when the task arrives

#### Scenario: BGAppRefreshTask launches the app in the background

**Given** the platform is iOS
**And** iOS had terminated the app, and Site A has notifications on
**When** iOS launches the app in the background to run the refresh task
**Then** the task waits for Dart to start: the plugin, which the app delegate holds from launch, sends `onBackgroundRefresh` only once `BackgroundTaskService` has installed its handler and said so (`backgroundRefreshReady`), as on Android
**And** the task waits the same way when it arrives before there is an engine at all: under the UIScene lifecycle the scene's storyboard starts the engine, after launch
**And** Site A, which has no webview in a process that draws no frames, is checked headless (NOTIF-016)
**And** its unread baseline is the one recorded before the app was terminated (NOTIF-014)

#### Scenario: User is informed of iOS background limitations

**Given** the platform is iOS
**And** the user enables `backgroundPoll` on a site for the first time
**When** the toggle is enabled
**Then** an informational dialog explains that iOS suspends WebSpace shortly after the user leaves it, that notifications arrive while it is open and for about 30 seconds after, and that iOS wakes it from time to time to reload these sites, notifying when a site's title shows a higher unread count
**And** the dialog is shown only once (a "shown" flag is persisted)
**And** the toggle is still allowed

### Requirement: NOTIF-005-A - Android Background Strategy

On Android, the system SHALL mirror the iOS opportunistic-refresh strategy: schedule a `WorkManager` periodic refresh that wakes the app every 15 minutes (system minimum) and runs the same wake as iOS (NOTIF-013, NOTIF-014). The system SHALL NOT use a foreground service to keep notification sites running (NOTIF-015). Apps that notify from the background are woken by a push channel (FCM, APNs) rather than staying resident, and a resident `specialUse` service also carries the Play review cost of `FOREGROUND_SERVICE_SPECIAL_USE`. So a site's page JS runs while the app is visible and in the short grace before Android freezes the process; after that, the wake is what reaches the user.

The `ProxyController` is a process-wide singleton, so concurrent background-poll sites with different proxy configurations remain unsupported even under the refresh model — proxies thrash when reloads run back-to-back. Two sites conflict when their effective proxies differ, compared the way PROXY-008 compares them: a site left on DEFAULT by the app-wide proxy it inherits (PROXY-009), a proxy-library reference by the proxy it names (PROXY-030).

The request SHALL carry an initial delay of one interval. WorkManager treats the first period of a `PeriodicWorkRequest` as due at enqueue time (`WorkSpec.calculateNextRunTime` returns `lastEnqueueTime` while `periodCount == 0`), so without the delay the refresh fires seconds after the first notification site is loaded and reloads the page the user just opened — the native refresh path does not exclude the active site, and `reloadAndRepaint` drops its painted frame. Nothing is lost by waiting: while a site is loaded its page JS is running and fires notifications live through the polyfill; the refresh only matters once the app has been backgrounded for a while.

#### Scenario: At least one notification site — refresh is scheduled

**Given** the platform is Android
**And** Site A has notifications enabled, loaded or not (a wake checks it either way, NOTIF-016)
**When** the app enters the background
**Then** a `WorkManager` `PeriodicWorkRequest` is enqueued under the unique name `webspace-notification-refresh` with a 15-minute interval, a 15-minute initial delay, and `NetworkType.CONNECTED` constraint
**And** no foreground service is started
**And** no persistent notification is shown
**And** the OS gives the process its normal short grace before freezing — no explicit `beginBackgroundTask`-equivalent is used (Android has none without a foreground service)

#### Scenario: A newly scheduled refresh does not fire immediately

**Given** the platform is Android
**And** no notification site was loaded, so the unique work was cancelled
**When** a notification site is loaded and the periodic refresh is enqueued afresh
**Then** the first refresh runs one interval later, not at enqueue time
**And** the site the user just opened is not reloaded underneath them

#### Scenario: WorkManager fires while the Flutter engine is alive — sites reload

**Given** the periodic refresh fires
**And** the app's Flutter engine is still alive (cached or warm)
**When** the worker invokes `onBackgroundRefresh` over the method channel
**Then** every notification site is checked: a loaded one with a live webview is reloaded in place, any other one in a headless webview (NOTIF-016)
**And** the page JS runs and may fire notifications via the polyfill
**And** the wake waits for the loads to settle (NOTIF-013) and posts for a silent site whose unread count rose (NOTIF-014)
**And** the worker returns `Result.success()` and the next refresh remains scheduled

#### Scenario: WorkManager fires with no Flutter engine — the worker starts one

**Given** Android killed the app process, or the activity was destroyed and its engine with it
**When** the periodic refresh fires
**Then** the worker starts a Flutter engine of its own, with no activity, running the app's own entrypoint and the plugins that need no activity
**And** it runs the same wake (NOTIF-013, NOTIF-014), which checks each notification site in a headless webview (NOTIF-016)
**And** the engine is destroyed once Dart reports the wake complete or the worker's deadline passes
**And** if the user opens the app while that engine runs, the activity destroys it before building its own, so two copies of the app's Dart state never run at once

The worker used to return `Result.success()` here without checking any site, so once Android had reclaimed the process no notification arrived until the user opened the app again.

#### Scenario: Conflicting proxy disables background-poll toggle

**Given** the platform is Android
**And** Site A has `backgroundPoll` set to `true` with SOCKS5 proxy
**And** the user attempts to enable `backgroundPoll` on Site B which has an HTTP proxy
**When** the user opens Site B's settings
**Then** the `backgroundPoll` toggle is disabled (greyed out)
**And** explanatory text reads: "Cannot enable: Site A polls with a different proxy. Android applies one proxy at a time process-wide."
**And** the user can disable Site A's `backgroundPoll` first to free up the slot

#### Scenario: Proxies conflict by the route they take

**Given** the platform is Android and the app-wide proxy is HTTP proxy P1
**And** Site A has `backgroundPoll` set to `true` with P1 set on the site itself
**When** the user opens the settings of Site B, which is left on DEFAULT
**Then** Site B's `backgroundPoll` toggle is not disabled for a proxy conflict
**And** two sites naming different saved proxies do conflict, although both are stored as SAVED

#### Scenario: Foreground polling still works for proxy-conflicted sites

**Given** the platform is Android
**And** Site B has `notificationsEnabled` set to `true`
**And** Site B's `backgroundPoll` is disabled due to proxy conflict
**When** the user switches to Site B
**Then** Site B's proxy is applied via `ProxyController.setProxyOverride`
**And** Site B's webview runs normally and may fire notifications via the polyfill in real-time
**And** when the user switches away from Site B, its webview is paused and notifications stop until next visit

#### Scenario: Last notification site turned off — refresh is cancelled

**Given** a `WorkManager` periodic refresh is enqueued because Site A has notifications on
**When** Site A's notifications are turned off (or Site A is deleted)
**And** no other site has notifications on
**Then** the periodic refresh is cancelled via `WorkManager.cancelUniqueWork("webspace-notification-refresh")`
**And** unloading Site A alone does not cancel it: the next wake checks Site A headless (NOTIF-016)

#### Scenario: User is informed of Android background limitations

**Given** the platform is Android
**And** the user enables `notificationsEnabled` on a site for the first time
**When** the toggle flips on
**Then** an informational dialog explains that Android can freeze WebSpace soon after the user leaves it, that notifications arrive while it is open, that Android wakes it no more than once every 15 minutes to reload these sites, notifying when a site's title shows a higher unread count, and that notifications stop if Android closes WebSpace
**And** the dialog is shown only once (a persisted "shown" flag)
**And** the toggle is still allowed

### Requirement: NOTIF-006 - Foreground Active Polling

While the app is in foreground, the system SHALL maintain a 5-minute refresh timer that triggers a reload on each background-poll site that is not the currently active site. This ensures sites that throttle their polling when not visible (`Page Visibility API`) still get a chance to check for new content.

#### Scenario: Foreground refresh timer fires

**Given** the app is in foreground
**And** Site A has `backgroundPoll == true` and is loaded
**And** Site B is the currently active site
**When** 5 minutes elapse
**Then** Site A is reloaded (or sent a refresh signal)
**And** Site B is NOT refreshed (it's the active site, the user is interacting with it)

#### Scenario: Active site does not get auto-refreshed

**Given** Site A is the currently active site
**And** Site A has `backgroundPoll == true`
**When** the foreground refresh timer fires
**Then** Site A is NOT refreshed by the timer
**And** any notifications fire through the polyfill in real-time as the user interacts

#### Scenario: Timer pauses when app is backgrounded

**Given** the foreground refresh timer is running
**When** the app enters the background
**Then** the foreground refresh timer is cancelled
**And** background refreshes are handled by NOTIF-005-I (iOS) or NOTIF-005-A (Android)

### Requirement: NOTIF-007 - Notification Permission

The system SHALL request OS-level notification permission before displaying the first notification.

#### Scenario: First notification on iOS triggers permission request

**Given** the platform is iOS
**And** the app has not yet requested notification permission
**When** a site attempts to show a notification
**Then** the system requests notification permission via `UNUserNotificationCenter`
**And** notifications are displayed only if the user allows it

#### Scenario: Linux has no permission to ask for

**Given** the platform is Linux
**When** a site attempts to show a notification
**Then** no permission is requested and the notification goes to the desktop's notification server on the session bus
**And** the post is never dropped as denied: a freedesktop server has no permission to grant

#### Scenario: First notification on Android 13+ triggers permission request

**Given** the platform is Android with API level >= 33
**And** `POST_NOTIFICATIONS` permission has not been granted
**When** a site attempts to show a notification
**Then** the system requests the `POST_NOTIFICATIONS` runtime permission
**And** notifications are displayed only if the permission is granted

### Requirement: NOTIF-008 - Wake-up Diagnostics

Because the wake-up chain (OS scheduler -> webview reload -> page JS -> `webNotification` handler -> `NotificationService.show` -> OS delivery) spans three layers that each fail silently, the system SHALL make the chain observable and foreground-triggerable so a regression can be localized without waiting on the OS background scheduler.

The two foreground triggers below are developer affordances: they SHALL appear only while developer mode (`developer-tools` DEVTOOLS-010) is on, the same flag that keeps the background log (DEVTOOLS-012), so the controls and the record of what they did come and go together.

#### Scenario: Every hop logs a trace line

**Given** a background refresh runs (real OS task or simulated)
**Then** the schedule/cancel decision logs the enabled notification-site count
**And** the wake logs, per site, whether it was reloaded live, checked headless or skipped, and why it was skipped (NOTIF-016)
**And** the native bridge logs task receipt, dispatch reachability, completion, expiration, and timeout (iOS `NSLog`, Android `Log` under tag `WebspaceBgRefresh`)

#### Scenario: The trace outlives the process that wrote it

**Given** developer mode is on
**When** a background refresh runs, in a process that later dies or in one Dart never started
**Then** the trace lines above, and the native bridge's, are kept in the background log (DEVTOOLS-012)
**And** the Background tab of Developer Tools shows them with the OS gates the refresh depends on, without logcat or Console.app

#### Scenario: Developer can simulate a background refresh in the foreground

**Given** developer mode is on and the developer-tools App Logs tab is open for a site
**When** the developer taps "Simulate background refresh"
**Then** the same wake the OS background task would run (NOTIF-013/014) executes immediately
**And** the resulting trace is visible in the App Logs tab

#### Scenario: Developer can verify OS notification delivery directly

**Given** developer mode is on and the developer-tools App Logs tab is open for a site
**When** the developer taps "Send test notification"
**Then** `NotificationService.show` posts a local notification for that `siteId`
**And** the OS permission gate and delivery are exercised independently of any page JS

#### Scenario: The triggers are hidden outside developer mode

**Given** developer mode is off
**When** the user opens the developer-tools App Logs tab for a site
**Then** neither "Simulate background refresh" nor "Send test notification" is shown

### Requirement: NOTIF-009 - Notification Replacement Semantics

The system SHALL follow Web Notifications replacement semantics when mapping a
page post onto the OS notification identity (`NotificationTarget.resolve`):
a post carrying a `tag` replaces the same site's earlier post with that tag; a
post without one is always a new notification. Android collapses on the
`(tag, id)` pair and iOS/macOS on the identifier, so an untagged post SHALL
draw a per-post-unique id — deriving the id from the title (or any other
value constant across posts) silently swallows every repeat of a site's
"New message". The id sequence SHALL be seeded so a fresh process cannot reuse
an id still held by a notification the previous process posted, and the OS tag
SHALL stay the `siteId` so a tap still routes to the originating site.

#### Scenario: Untagged posts accumulate

**Given** a site with notification permission granted
**When** the page calls `new Notification("New message")` three times without a `tag`
**Then** three separate OS notifications are posted, none replacing another

#### Scenario: A page tag replaces the site's earlier post with that tag

**Given** a site posted `new Notification("2 unread", {tag: "inbox"})`
**When** it posts `new Notification("3 unread", {tag: "inbox"})`
**Then** the second post lands on the same `(tag, id)` pair and replaces the first
**And** a different page tag, or the same page tag on another site, lands beside it

### Requirement: NOTIF-010 - A post names the frame that made it

The `Notification` polyfill is injected into every frame, and any frame can
also call the `webNotification` bridge directly. The handler SHALL read the
frame identity the plugin's bridge preamble supplies
(`JavaScriptHandlerFunctionData`) and SHALL drop a post whose frame is not
the top document and whose origin differs from the top document's, unless the
user allowed that origin for itself (PERM-002), so a cross-origin iframe cannot
post a notification under the site's identity, nor replace the site's tagged
notifications, without being asked. The target `siteId` stays the
webview's own, never the page's. The polyfill stays in frames so
`Notification.permission` reads consistently. Gated by
`test/js/page_bridge_authority.test.js`.

#### Scenario: A cross-origin iframe posts

**Given** site "Acme" has notifications enabled and embeds a cross-origin ad frame
**When** the frame calls `new Notification('Security alert', {body: '...'})`, or the bridge directly
**Then** the user is asked, under the frame's origin, and until it is allowed no OS notification is shown
**And** a post from Acme's own document, or a same-origin frame, is shown as before

### Requirement: NOTIF-020 - A page the site does not own is asked for itself

A site's notification permission SHALL serve only the documents the site owns
(PERM-001) without asking. A document of another origin (a page a link reached
in a nested screen, a tab that runs as the site, a popup, or a frame of another
origin, NOTIF-010) SHALL be asked for itself once, when it asks for permission
or posts, and its answer remembered for that origin (PERM-002); until it is
allowed its posts are dropped by `webNotification` and it is answered `denied`
by `webNotificationRequestPermission`, both judged on the frame identity the
plugin supplies. Where no surface can ask (a headless check, a site off
screen) an unanswered origin is denied. Verified by
`test/media_grant_engine_test.dart`; the handlers' calls are gated by
`test/js/page_bridge_authority.test.js`.

#### Scenario: A linked page posts under the site's name

**Given** site "Acme" has notifications enabled
**When** a link on Acme opens a page of another domain in a nested screen, and that page asks for permission
**Then** the user is asked, under that page's origin
**And** until the user allows it, it is answered `denied` and no OS notification is shown

### Requirement: NOTIF-011 - A notification site vetoes the app-background JS pause

`AppLifecycleEngine.backgroundPlan` SHALL return `jsPauseIndex: null` when
ANY site has `effectiveNotificationsEnabled`, loaded or not, and not only
when the active site does; `resumeJsIndex` SHALL mirror the decision.
Android's `pauseTimers()` is process-global and reaches every webview in the
process, including ones built after it. Pausing the site on screen freezes
the page JS of every notification site behind it, and that JS is what posts
the notification. It also stalls every headless check a wake opens for an
unloaded notification site (NOTIF-016): the check is built in the same
process, and its load never finishes. The veto first counted only loaded
sites, and on a device every wake after a paused exit ran out its deadline
with both checks still loading (BUG-024 attempt 11). Same shape as
BGAUDIO-002, and one decision on both platforms (on iOS the pause is
per-instance, so the only cost is the active site running until iOS
suspends the app). `anyNotifications` takes no loaded set, so a veto over
loaded sites alone cannot come back without changing its signature.

The `App background:` decision line SHALL carry the notification sites
enabled and loaded (`notif sites <enabled> enabled, <loaded> loaded`), so a
`jsPause=true` line can be told apart from a broken exemption.

#### Scenario: Notification site behind a plain active site

**Given** plain site A is on screen and notification site B is loaded behind it
**When** the app goes to background
**Then** no JS pause is issued and the decision line reads `jsPause=false ... notif sites 1 enabled, 1 loaded`
**And** state capture still runs for site A

#### Scenario: Unloaded notification site vetoes too

**Given** Android, plain site A is on screen and notification site B is not loaded
**When** the app goes to background and a later wake checks site B headless
**Then** no JS pause is issued (`jsPause=false ... notif sites 1 enabled, 0 loaded`)
**And** the headless check's load can finish

#### Scenario: No notification site

**Given** plain site A is on screen and no site has notifications on
**When** the app goes to background
**Then** site A is paused as before (`jsPause=true ... notif sites 0 enabled, 0 loaded`)

### Requirement: NOTIF-012 - The background-delivery test starts at the server

The adb lifecycle tier SHALL test background delivery against a server that
holds the state, the way real sites work. Scenario P in
`scripts/run_android_lifecycle_tests.sh` serves a page that shows the
server's unread count in its title (fetched on load, raised live over an
`EventSource`) and posts a notification only from its message handler, never
on load. It loads that page as a notification site *behind* a plain site on
screen, then:

1. has the server send one message while the app is visible, and requires a
   notification from the page (the live path, with the site offscreen);
2. leaves the app in the background past the cached-app freezer's debounce
   (`WS_PUSH_BACKGROUND_SECS`, default 75), has the server record a second
   message that no open stream carries (what a frozen page, or one whose
   connection was dropped, never hears), and runs the background wake
   through the debug receiver;
3. passes only if a new OS notification appears, the wake reloaded the page,
   and the wake logged one unread fallback post.

Scenario F notifies on every page load and so can only show that a reload
happened; it stays as the test of the refresh trigger, not of delivery.
`test/js/notification_live_push_scenario.test.js` gates the scenario's shape:
server-held count, no post on load, notification site offscreen, background
wait before the message, the wake driven and its post asserted, not opt-in.

#### Scenario: A reload that nobody reads fails Scenario P

**Given** a build whose wake returns before the reload settles, or posts nothing for a silent site
**When** Scenario P runs
**Then** it fails, because the page never posts on load and no notification appears for the recorded message

### Requirement: NOTIF-013 - A background wake lasts until its pages have loaded and run

The handler for an OS background wake (iOS `BGAppRefreshTask`, Android
`WorkManager`) SHALL NOT return until every notification site it
reloaded has finished loading, or `BackgroundWakeEngine.settleDeadline` (20 s)
has passed, and then SHALL keep the pages open, their JS running, for
`afterLoad` (15 s) more, never past the wake's `WakeTask` budget from its
start: 23 s on iOS, inside the refresh task's 30 s, and 45 s on Android,
inside the 60 s the worker waits for Dart. It returns sooner only when none
of its pages is left (a webview gone, or the app back on screen, which closes
the headless ones).
Returning is what completes the OS task, and iOS suspends the app once it is
complete.

A page posts what it missed once it has caught up with its server, which
comes after its load: the wake used to close it 3 s after the load stopped,
and a device log had ntfy's page post about 5 s after its load, 10 s into a
wake, about as late as that allowed (BUG-024 attempt 12). The iOS budget is
the worst case the 3 s grace already had, so no wake runs longer there than
before.

The handler used to return as soon as the reloads were issued
(`WKWebView.reload()` returns immediately), so the task completed before any
page had loaded and a wake never ran page JS at all. A load counts as settled
once it has been seen to start and stop, or when it never started within the
first second; a webview that goes away mid-wake stops counting. The
foreground branch (Android's worker firing while the app is visible) keeps
`BackgroundSitesController.refreshSites`, which reloads around the site on
screen. Visible is `resumed` or `inactive`
(`AppLifecycleEngine.refreshTickOnScreen`): `inactive` is the step between
`resumed` and `hidden` either way, and a tick Battery Saver held back runs
as the app returns, in that step, where a wake reloaded the page the user had
just opened (BUG-024 attempt 11). Structural gate:
`test/js/background_refresh_active_site.test.js`.

#### Scenario: A held-back tick lands as the app returns

**Given** Android, and the periodic refresh was deferred while the app was in the background
**When** the worker fires as the app comes back, in `AppLifecycleState.inactive`
**Then** `refreshSites` runs and the site on screen is not reloaded
**And** no background wake runs

#### Scenario: A wake does not end before the page has loaded

**Given** a background wake reloads site A, whose load takes 3 seconds
**When** the wake handler runs
**Then** it returns after site A's load has stopped and 15 seconds more have passed
**And** only then is the OS task completed

#### Scenario: A page that catches up after its load still posts

**Given** a background wake opens site A, which posts its own notification 10 seconds after its load stops
**When** the wake handler runs, on iOS or on Android
**Then** site A is still open when it posts, and the wake reports that the page posted itself

### Requirement: NOTIF-014 - A wake posts for a site whose unread count rose

A reload shows what arrived while the page was not running, and a site
need not post a notification for it. After a wake settles, for each site
that posted nothing during the wake (`NotificationService.lastPostedAt`),
the system SHALL read the unread count from the page title (the first
parenthesised integer: `(3) WhatsApp`, `Inbox (12) - Gmail`, `(99+)`) and
post one notification when it is higher than the baseline: the count
recorded when the app last left the screen, or at the previous wake. The
notification's title is the site's name and its body the page's own title,
tagged so a later rise replaces it. No baseline posts nothing: the count
may be unread the user already knew about. A notification the site posts
while the app is in the background re-records its baseline a second later
(the page may update its title after posting), so a wake does not announce
again what the site already did.

Baselines outlive the process (`WakeBaselineStore`, one plaintext
SharedPreferences entry mapping `siteId` to a count): iOS terminates a
suspended app freely and launches it again for the next refresh task, and a
baseline held only in memory made every such wake the first, which posts
nothing. Incognito sites keep theirs in memory only (INCOG: nothing derived
from the site survives a restart), so their first wake after a restart posts
nothing. Archive-tier sites never reach the wake
(`effectiveNotificationsEnabled`, ARCH-006), so the entry cannot vary with
archive presence (ARCH-001). It is machine state, not a setting, and is not
exported. Engine tests: `test/background_wake_engine_test.dart`.

#### Scenario: A silent site's unread count rose

**Given** site A's title read `(2) Chat` when the app was left
**When** a wake reloads site A, it posts nothing itself, and its title now reads `(5) Chat`
**Then** one notification titled with site A's name and bodied `(5) Chat` is posted
**And** the next wake posts nothing more unless the count rises again

#### Scenario: The site posts for itself

**Given** a wake during which site A posts its own notification
**Then** no unread fallback is posted for site A

#### Scenario: A baseline survives the process

**Given** site A's title read `(2) Chat` when the app was left, and site A is not incognito
**When** the OS terminates the app and later launches it for a wake, and site A's title now reads `(4) Chat`
**Then** one notification bodied `(4) Chat` is posted for site A

### Requirement: NOTIF-015 - No foreground service for notifications

On Android and iOS the system SHALL NOT keep a notification site running in
the background by keeping the app resident: no Android foreground service of
any type, and no iOS background mode held open for it. A desktop app that
stays running once its window is closed, where the user asks for it, is
NOTIF-018, not this. A site's page runs while the app is
visible and in the grace the OS gives on leaving it (NOTIF-005-I,
NOTIF-011); after that, the background wake (NOTIF-005-A, NOTIF-013,
NOTIF-014) is what reaches the user. Delivering in real time from the
background takes a push channel that wakes the app, which is how other apps
do it, not a process kept alive.

- A `specialUse` keep-alive service was built for this and withdrawn. The
  same holds for `dataSync`, `remoteMessaging`, `shortService` or any other
  type that would stand in for it, and for iOS's `location` or `voip`
  background modes.
- The one foreground service the app runs is background audio's
  `mediaPlayback` service (BGAUDIO-006), only while a site with that toggle
  is playing; iOS's `audio` background mode likewise belongs to background
  audio (BGAUDIO-003). Neither SHALL be started, extended or reused for a
  notification site.
- Structural gate: `test/js/notification_no_foreground_service.test.js`
  fails if an Android manifest declares a foreground-service permission or
  service other than media playback, if code outside `MediaPlaybackService`
  enters the foreground, or if iOS's `UIBackgroundModes` gains a mode.

#### Scenario: A notification site in the background

**Given** Android and a loaded site with notifications on and background audio off
**When** the app leaves the screen
**Then** no foreground service starts and no ongoing notification is shown
**And** the periodic wake is scheduled (NOTIF-005-A)

#### Scenario: A keep-alive service is proposed again

**Given** a change that declares a foreground service to keep notification sites running
**When** the JS tier runs
**Then** `notification_no_foreground_service.test.js` fails and names the manifest

### Requirement: NOTIF-016 - A wake checks every notification site

A background wake SHALL check every site whose notifications are on
(`effectiveNotificationsEnabled`), whether or not it has a webview. A site
whose webview is live is reloaded in place. Any other site is opened in a
headless webview for the wake and closed when the wake ends, however it ends.

The wake used to check only loaded sites with a live webview, and the spec
accepted that (an Android worker with no engine was a no-op). So the sites a
wake most needs to check were the ones it skipped: a site evicted by the LRU
cap or memory pressure, every site in a process iOS launched for the refresh
task (it draws no frames, so no webview is ever built), and every site after
Android reclaimed the process. Reported from a device whose background log
showed wakes with notification sites enabled and none checked.

The headless webview is built from the same `SitePosture` as the site's
own webview (`WebViewModel.headlessCheckConfig`), so it runs in the site's
container with its proxy, language, location, user agent, shims, user
scripts and blockers, and the notification polyfill reports through the
same handler (NOTIF-002, NOTIF-010). It has no user and shows nothing, so it
is stricter than the site's own webview: a main-frame navigation off the
site is cancelled rather than opened nested, no window opens, every
permission is denied, downloads are dropped, a JS dialog is dismissed, an
untrusted certificate is refused unless already pinned (TLS-trust-prompt),
and an HTTP auth challenge is answered only from saved sign-ins.

A site is skipped, and the background log says why, when checking it could
send its traffic somewhere the user did not ask for:

- the app runs the legacy cookie engine, where sites share one cookie jar
  (the toggle is hidden there, NOTIF-001);
- its proxy cannot be bound (SEC-009);
- it routes through Tor and Tor is not up (TOR-008);
- it may not run beside what runs: the activation's own rule (`RouteFree`,
  PROXY-008, TOR-014) over the running sites, the loaded ones with
  notifications on or off, a nested screen and the checks already up,
  asked as each check opens, before it awaits its route;
- an activation is in flight: its plan ran before the check was there, so
  its commit could put a site on another route beside it (a launch preload
  waits the same way, NOTIF-017); so is a nested open whose screen is not
  yet up, since its pop brings the site on screen back on its own route;
  the next wake checks the site;
- on Android, the native interceptor did not attach to the headless webview
  while the site blocks DNS, filters content or serves LocalCDN: its
  sub-resources would otherwise load unfiltered, so its load never starts;
- it is an imported page, with nothing to fetch.

A post made while the app is off screen reads the OS notification
permission and never asks for it: a prompt needs the app on screen, and on
Android the request goes through the activity, which the worker's own engine
does not have, so asking threw and ended the wake before its first post.

When the app returns to the foreground during a wake, its open headless
checks are closed at once and no further one opens: on Android the site the
user opens next moves the one process-wide proxy, and a check still loading
would follow it. The checks leave the proxy rule only once they are
disposed, in the rule's turn (`ProcessRoute.vacateEvery`): every check on
the rule then, one whose claim was queued just before the return among
them, after any open still under way has ended. A proxy write the user's
next site asks for meanwhile waits until no check loads on the old route.
A check that never opens drops its claim at once.

One wake runs at a time: a wake asked for while one runs joins it.

With HTTPS upgrade on (HTTPS-001) a headless check loads the site over https
and cancels plaintext main-frame navigations, with no http fallback: a check
that cannot reach the site over https fails rather than going out in clear.

On Android the worker's own engine (NOTIF-005-A) is told by an entrypoint
argument that it runs for a wake, and its startup auto-loads no site: with no
activity the native interceptor could find a site's own webview in no view
tree, so every check there is headless, attached by the headless webview's
id.

Selection is the engine's (`BackgroundWakeEngine.plan`), so a test drives
the selection the app runs rather than a copy of it. The checks run from the
wake's step table (`WakeTable`), which `formal/activation.tla` takes whole:
its checks are running sites there, and `activation_wake_containers.cfg`
holds `Inv_OneRoute` and `Inv_ChecksOffScreen` across taps, preloads,
memory pressure and the app's lifecycle. The symptom's lineage
is [BUG-024](../../../docs/bugs/024-background-notifications-never-arrive.md). Engine tests:
`test/background_wake_engine_test.dart` and `test/wake_candidates_test.dart`;
headless policy: `test/js/page_bridge_authority.test.js`; the Android
worker's own engine: `test/js/background_wake_cold_engine.test.js` and
emulator Scenario P2.

#### Scenario: A notification site with no webview is checked headless

**Given** site A has notifications on and no live webview
**When** a background wake runs
**Then** site A is opened in a headless webview bound to its container and proxy
**And** the wake waits for its load to settle and reads its title as for a live site (NOTIF-013, NOTIF-014)
**And** the headless webview is disposed before the wake returns

#### Scenario: A wake in a process launched for it

**Given** the OS started the process for the wake (an iOS background launch, or the Android worker's own engine)
**When** the wake runs
**Then** every notification site is checked headless, none is reported as skipped for having no webview

#### Scenario: A headless page cannot leave its site

**Given** a headless check of site A
**When** the page navigates its main frame to another site, opens a window or asks for a permission
**Then** the navigation is cancelled, no window opens and the permission is denied

#### Scenario: A headless check never goes out through another site's proxy

**Given** Android without per-site profiles (PROXY-008), site A loaded with proxy P, and site B with notifications on, no webview and proxy Q
**When** a background wake runs
**Then** site B is skipped with the reason logged, and site A is reloaded under P

#### Scenario: The site left on screen holds the route, notifications off

**Given** Android without per-site profiles (PROXY-008), site A loaded with proxy P and notifications off, and site B with notifications on, no webview and proxy Q
**When** a background wake runs
**Then** site B is skipped with the reason logged, and the proxy override stays on P
**And** a live Tor site with notifications off keeps its exit country the same way (TOR-014; BUG-037)

#### Scenario: A check waits out an activation in flight

**Given** Android without per-site profiles (PROXY-008), a tap on site A with proxy P still in flight as the app leaves the screen, and site B with notifications on, no webview and proxy Q
**When** a background wake runs before the tap commits
**Then** site B is skipped as an activation in flight, and site A loads under P with no check beside it (BUG-037)

#### Scenario: A check waits out a nested open in flight

**Given** containers on a process-wide proxy rule, site A with proxy P on screen opening a link nested, and site B with notifications on, no webview and proxy Q
**When** a background wake runs before the nested screen is up
**Then** site B is skipped as an activation in flight, and the pop that follows brings site A back under P with no check beside it (BUG-037)

#### Scenario: A check asked for just before the app returns leaves the rule

**Given** a wake whose check of site B has claimed the proxy rule but not yet opened
**When** the app returns to the foreground
**Then** the check of site B leaves the rule with the open ones, once its open has ended
**And** the site the user opens next moves the rule without failing its assert

### Requirement: NOTIF-017 - Notification sites load at launch, after the launched site

At launch, outside a background wake, the system SHALL load every
notification site's webview so it can poll and post without being opened,
once the launched site's activation has ended and, when the launch opened a
site, once that site's first page load has settled or ten seconds have
passed, whichever comes first: the launched page's requests and renderer are
what the user waits on, and every preload competes with both, while a page
that never settles must not keep every notification site from loading. Each
load SHALL be a preload
(`SiteActivationController.preload`): an activation that does not show,
started only while no activation is in flight and superseded by any input as
one would be, retried once activations settle. On the shared cookie jar a
preload SHALL restore the site's own session before its webview is built,
and SHALL skip a site whose base domain a loaded site already holds
(per-site-cookie-isolation ISO-001, ISO-003); in containers it SHALL record
the container after the launch sweep (per-site-containers CONT-004). A
preloaded site SHALL be loaded at the lowest retention tier, as an activated
one is.

#### Scenario: A notification site sharing the launched site's base domain

**Given** the shared cookie jar, a shortcut launch of Site A, and Site B, a
  notification site on Site A's base domain
**When** the launch's auto-load reaches Site B
**Then** Site B is skipped while Site A is loaded
**And** Site A keeps the jar to itself

#### Scenario: The launched page loads first

**Given** a shortcut launch of Site A and Site B, a notification site
**When** Site A's activation has ended but its first page load has not
  settled
**Then** Site B is not preloaded
**And** Site B is preloaded once Site A's load settles, or ten seconds after
  the auto-load began waiting for it

#### Scenario: A tap during the auto-load

**Given** the auto-load is restoring Site B's session
**When** the user taps Site C
**Then** Site C's activation supersedes Site B's preload
**And** Site B is preloaded again once Site C's activation has ended, unless
  Site C now holds its base domain

#### Scenario: A preloaded site that memory pressure unloaded

**Given** Site B was preloaded, then unloaded by memory pressure
  (`savedForRestore`)
**When** Site B is preloaded again
**Then** it is loaded at the lowest tier, where memory pressure can pick it

### Requirement: NOTIF-023 - A notification site keeps running off screen

While the app runs in the foreground, a loaded notification site's active tab
SHALL keep running its page while another site is on screen, so a message its
server sends reaches the page and is posted without a reload. On iOS 17 and
macOS 14 and later, WebKit suspends a web view that no window holds, which is
where Flutter leaves one it does not paint, so the site's webviews SHALL ask
WebKit not to (`InAppWebViewSettings.runsWhileDetached`). A site with
notifications off SHALL be left to WebKit's default, which saves battery.

#### Scenario: A message for a hidden notification site

**Given** Site A with notifications on, holding a connection to its server
**And** Site B on screen for several minutes
**When** Site A's server sends a message on that connection
**Then** Site A's page takes the message
**And** Site A was not reloaded

#### Scenario: A site with notifications off

**Given** Site C with notifications off
**When** its webview is built
**Then** WebKit's own scheduling of a hidden web view is left unchanged

### Requirement: NOTIF-018 - A desktop window a close only hides

On Linux and macOS the system SHALL offer an app-wide setting, Keep running
when closed, in App Settings > Behaviour, off by default. With it on, the
window's close button SHALL hide the window instead of quitting: the app keeps
running and its loaded sites with it, so a notification site behind the
hidden window still posts (NOTIF-002). Nothing the app runs pauses for a
hidden window: a desktop never reports `paused` (webview-pause-lifecycle). The
window SHALL come back:

- on macOS, on a click on the Dock icon, or `open` of the running app;
- on Linux, on a second launch of the app (PLATFORM-011);
- on either, on a click on one of its notifications (NOTIF-003);
- on either, from its icon in the menu bar or system tray (NOTIF-019).

Quitting stays: the macOS app menu's Quit and Command-Q, and Ctrl-Q on Linux
(NAV-014). With the setting off, a close quits as it always has. The runner
decides each close as it lands, from what `DesktopWindow`
([lib/services/desktop_window.dart](../../../lib/services/desktop_window.dart))
told it of the setting at start and on every change; the hide is the runner's
own (`linux/my_application.cc`, `macos/Runner/MainFlutterWindow.swift`).
Unlike NOTIF-015 it holds no OS background mode, on desktops whose apps
commonly stay resident, and only where the user asked for it.

Checks: `test/desktop_window_test.dart` (what the runner is told),
`test/notification_launch_app_test.dart` (a click shows the window), and
`integration_test/close_keeps_running_test.dart`, which both desktop tiers run.

#### Scenario: A close with the setting on

**Given** Linux or macOS, the setting on, and a loaded site with notifications on
**When** the user closes the window
**Then** the window hides and the app keeps running
**And** a message the site's server sends after that reaches the page, which posts it as a notification

#### Scenario: The window comes back

**Given** a window a close hid
**When** the user clicks the Dock icon (macOS), launches the app again (Linux), or clicks one of its notifications
**Then** the window shows again, its sites as they were

#### Scenario: A close with the setting off

**Given** the setting off
**When** the user closes the window
**Then** the app quits

### Requirement: NOTIF-019 - The tray while a close only hides the window

While Keep running when closed (NOTIF-018) is on, the system SHALL keep an
icon in the desktop's status area, with developer mode on or off: on Linux
the system tray of a desktop that hosts StatusNotifierItem (AppIndicator's
D-Bus protocol, which Plasma, Xfce, Cinnamon and Ubuntu's GNOME host; stock
GNOME needs the AppIndicator extension), and on macOS the menu bar. The
setting's hint names the icon, and on Linux the desktop it needs. With the
setting off there SHALL be no icon. Its menu SHALL hold, in order:

- Show WebSpace, which shows the window and brings it to the front;
- each site with notifications on (`effectiveNotificationsEnabled`, so never
  an archive-tier site, ARCH-006), by its name, followed by the unread count
  its page's title shows ("Chat (3)", the count `unreadCountFromTitle` reads,
  NOTIF-014), read as the menu opens and as the window hides; a press opens
  the site in the window as a tap on its notification does (NOTIF-003);
- Quit WebSpace, which quits (NAV-014's Ctrl-Q and Command-Q).

On Linux a click on the icon itself shows the window and the menu opens on a
right click; the icon is registered by its object path, so it needs no bus
name of its own, and a watcher that appears later, or returns after its shell
restarts, is registered with as it appears. A desktop with no status area
shows nothing, and the window still comes back the ways NOTIF-018 names.
A Flatpak reaches the watcher only where its manifest, or the user's
`flatpak override`, grants `--talk-name=org.kde.StatusNotifierWatcher`: the
sandbox's bus proxy answers a call to a name it may not talk to as if nothing
owned it, so where `/.flatpak-info` grants no talk the log names that
permission rather than reading as a desktop with no status area.
`DesktopTray` ([lib/controllers/desktop_tray.dart](../../../lib/controllers/desktop_tray.dart))
owns when the icon shows; `TrayMenus`
([lib/services/tray_menu_engine.dart](../../../lib/services/tray_menu_engine.dart))
what its menu holds, each line keeping its id while the app runs so a press
on a menu the desktop read before a change opens what that menu named.

Checks: `test/tray_menu_engine_test.dart` (the menu),
`test/status_notifier_tray_test.dart` (the D-Bus protocol, against a private
bus), `test/desktop_tray_test.dart` (the app), and
`integration_test/tray_test.dart`, which both desktop tiers run.

#### Scenario: The menu as the window hides

**Given** Linux or macOS, the setting on, and a loaded site Chat with notifications on whose page title reads "(2) Chat"
**When** the user closes the window and opens the tray icon's menu
**Then** it reads Show WebSpace, Chat (2), Quit WebSpace

#### Scenario: A site pressed in the tray

**Given** a window a close hid
**When** the user presses Chat in the tray icon's menu
**Then** the window shows with Chat on screen

#### Scenario: The setting turned off

**Given** the tray icon shown
**When** the user turns Keep running when closed off
**Then** the icon leaves the status area

### Requirement: NOTIF-021 - A wake leaves no headless check running

A background wake SHALL close every headless check it opened before it
returns, however it returns. A dispose the platform refuses still ends the
check and gives up its route claim (`ProcessRoute.vacate`), and the wake's
close step takes the refusal (`HeadlessCloseFailure`) as its `Refused` arm,
which drops the check and goes on to the rest as a dispose does, so no site is
left running unattended in the background holding its route (PROXY-008).

The model holds it as `Inv_HeadlessOwned` in `formal/activation.tla`: a
headless check exists only while a wake is in flight (one wake runs at a time).
TLC explores refused disposes in the refusing wake world, and catches a close
that ends the wake early (`Mutant.wakeendsearly`); the code asserts it where
`BackgroundWakeEngine` returns, which the walks reach with that mutant planted
(`test/planted_mistakes_test.dart`). Two refused disposes in a row are
`test/background_wake_engine_test.dart`; a refused dispose that still waits out
its view is `test/headless_check_quiet_test.dart`.

Known limit: after a refused dispose the native view may still be running.
`ProcessRoute.untilDestroyed` waits for the plugin to report it destroyed and,
past its wait, only logs, and the claim is released all the same, so a view the
plugin failed to tear down may load on a route the app treats as free. The
refusal is logged at warning level (`LogTag.backgroundTask`), and the gap is a
row of `docs/security/policy_debt.tsv`: keep the claim until the view is
confirmed destroyed. A `MissingPluginException` is not a refusal: it means no
native side exists (a test, or an engine torn down), so nothing is left running.

#### Scenario: A check's dispose fails in the middle of a wake

**Given** a wake running two headless checks
**When** the platform fails to dispose the first
**Then** the second is still closed
**And** the wake returns with no headless check running

### Requirement: NOTIF-022 - A wake commits its cookies before it ends

A background wake SHALL commit the cookie jars' pending writes, and wait for
the commit to end, after its pages have settled and before it returns.
Returning ends the OS task, after which the process can be frozen or killed
before Chromium's own commit, about every 30 seconds, and a page a wake
reloaded or checked headless may have rotated its session cookie (BUG-047).
The commit starts after any commit already running, so it covers every write
the wake's pages made. `BackgroundSitesController.wake` calls
`CookieCommits.now`; [test/cookie_commits_test.dart](../../../test/cookie_commits_test.dart)
holds the order and [test/js/cookie_commits_funnel.test.js](../../../test/js/cookie_commits_funnel.test.js)
the call.

#### Scenario: A wake's page rotates its session cookie

**Given** Android, a notification site whose page sets a new session cookie
during a background wake
**When** the wake's pages settle
**Then** the cookie jars are committed before the wake returns
**And** the cookie survives the OS killing the process after the wake
