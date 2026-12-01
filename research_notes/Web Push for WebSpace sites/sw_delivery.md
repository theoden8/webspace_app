# Running a site's own service worker `push` handler inside WebSpace's webviews

Scope: per platform, (a) providing `PushManager` in the page and the service worker (SW), (b) dispatching a synthetic `push` event with the decrypted payload so the site's own handler runs and calls `showNotification`, (c) doing it when the app process was dead, within OS time limits, and the fallback when the handler cannot run. Researched 2026-12-01. WebKit and Chromium claims come from their `main` branches as fetched that day; "Inference" marks anything not stated by a primary source.

## What WebSpace already has (repo baseline)

### Takeaway
WebSpace already holds the main Android hook the SW path needs: a per-profile `ServiceWorkerClient` for each site's container. It has no way into any SW scope on any platform. Its notification polyfill covers only page-context `Notification` and page-context `registration.showNotification`, and says outright that SW-side push "remain[s] unsupported by design". Background wakes already create headless site webviews from a Flutter engine started by a WorkManager worker with no activity.

### Cited Findings
- The page polyfill replaces `Notification` and page-context `ServiceWorkerRegistration.prototype.showNotification`/`getNotifications`, which post to the `webNotification` JS handler. Its own comment: "Notifications raised from INSIDE the worker's own `push`/`message` handler run in the worker global scope, which a page-injected script cannot reach — those (true server-driven web push) remain unsupported by design." — [lib/js/notification_polyfill.js](../../lib/js/notification_polyfill.js)
- Each attach of a site webview gives that site's WebView profile a `ServiceWorkerClient` (`SiteServiceWorkerClient(interceptor)`) via `profile.serviceWorkerController`. The client is set "before the network, so no request goes out unjudged", and it exists only where `MULTI_PROFILE` is supported and the profile is not the default one (CB-022). — [android/.../ServiceWorkerBlockers.kt](../../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/ServiceWorkerBlockers.kt), [openspec/specs/content-blocker/spec.md CB-022](../../openspec/specs/content-blocker/spec.md)
- Worker shim propagation wraps `Worker`/`SharedWorker` with blob URLs. Service workers are listed as "Out of reach: `ServiceWorkerContainer.register()` rejects `blob:` script URLs." — [openspec/specs/worker-shim-propagation/spec.md](../../openspec/specs/worker-shim-propagation/spec.md)
- The Android wake worker waits 60 s for Dart (120 s when it had to start an engine), under WorkManager's own ~10 min limit (`REFRESH_TIMEOUT_MS = 60_000L`, `COLD_REFRESH_TIMEOUT_MS = 120_000L`). — [NotificationRefreshWorker.kt](../../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/NotificationRefreshWorker.kt)
- A wake opens a headless webview with the site's posture when the site has no live webview (`WakeMode { live, headless }`, NOTIF-016). — [lib/services/background_wake_engine.dart](../../lib/services/background_wake_engine.dart), [CLAUDE.md "Per-site web push notifications"](../../CLAUDE.md)
- Neither the iOS nor the macOS Runner declares `com.apple.developer.web-browser`, `com.apple.developer.WebKit.ServiceWorkers` or `WKAppBoundDomains`. A grep of `ios/` and `macos/` found none. — repo search (`grep -rn "web-browser\|WKAppBoundDomains" ios/ macos/`)
- On Linux, the fork's content blocking is a `WebKitUserContentFilter` (content rule lists), and the fork has no web process extension. — `~/.pub-cache/git/flutter_inappwebview-*/flutter_inappwebview_linux/linux/content_blocker/`

### Inferences
- On Android, the SW push path extends CB-022's client, which already receives every SW request per site, and does not need a new interception point.
- The page-side `webNotification` handler is the existing owner of "which site a post belongs to" (NOTIF-010). Any SW-side bridge should end there, or at a native callback that knows the profile, so a second owner is not created.

### Gaps
- None for the baseline.

## Android WebView (a): can the app get a shim into the site's SW scope?

### Takeaway
Probably yes, on MULTI_PROFILE devices. Chromium routes the SW **main script** fetch, which the browser side requests, to the profile's service-worker IO client, and so to `ServiceWorkerClient.shouldInterceptRequest`. A returned `WebResourceResponse` replaces the network response. The app can therefore fetch the real script itself and return `shim + original`. The costs:
- the app must re-fetch the script itself, with the site's cookies, proxy and headers;
- it must keep a JavaScript MIME type and pass `Service-Worker-Allowed` through;
- the prepended bytes must be deterministic, because the update check compares bytes.

This is unverified on a device.

### Cited Findings
- `ServiceWorkerClient.shouldInterceptRequest`: "Notify the host application of a resource request and allow the application to return the data. If the return value is `null`, the Service Worker will continue to load the resource as usual. Otherwise, the return response and data will be used." It runs off the UI thread. — [Android ServiceWorkerClient](https://developer.android.com/reference/android/webkit/ServiceWorkerClient)
- androidx `Profile.getServiceWorkerController()` "Returns the service worker controller of the profile". It requires `WebViewFeature.MULTI_PROFILE` and can be called from any thread. So each container has its own controller and client. — [androidx.webkit.Profile](https://developer.android.com/reference/androidx/webkit/Profile)
- Chromium `aw_proxying_url_loader_factory.cc` `GetIoThreadClient`: "|frame_tree_node_id_| is set to be invalid for service workers. |request_.originated_from_service_worker| is insufficient here because it is not set to true on browser side requested main scripts. if (frame_tree_node_id.is_null()) return browser_context_handle->GetServiceWorkerIoThreadClient()". Requests without a frame, which includes browser-side SW main-script fetches, therefore go to the service-worker client of that browser context (profile). — [Chromium aw_proxying_url_loader_factory.cc](https://chromium.googlesource.com/chromium/src/+/main/android_webview/browser/network_service/aw_proxying_url_loader_factory.cc)
- `AwContentBrowserClient::WillCreateURLLoaderFactory`: "A service worker and worker subresources set nullptr to |frame|". These get a proxying factory with no web-contents key, i.e. the SW path. — [Chromium aw_content_browser_client.cc](https://chromium.googlesource.com/chromium/src/+/main/android_webview/browser/aw_content_browser_client.cc)
- The Service Workers spec requires a SW script to carry a JavaScript MIME type, or registration rejects with `SecurityError`. It reads `Service-Worker-Allowed` from the script response for the max scope. Script requests carry the `Service-Worker` header ("The Service-Worker header is present on service worker script requests, and Service worker scripts are served with a JavaScript MIME type"). — [W3C Service Workers](https://w3c.github.io/ServiceWorker/)
- Update check: "Set hasUpdatedResources to true if ... newestWorker's script resource map[url]'s body is not byte-for-byte identical with response's body". Imported classic scripts are also re-fetched and byte-compared. — [W3C Service Workers, Update](https://w3c.github.io/ServiceWorker/)
- BCD records Android WebView as not supporting `PushManager`, `PushEvent`, `ServiceWorkerRegistration.pushManager`, `ServiceWorkerRegistration.showNotification` (impl bug crbug.com/40443309) or `Notification`. — [MDN browser-compat-data api/*.json](https://github.com/mdn/browser-compat-data/tree/main/api)

### Inferences
- **Main script.** Because the main script goes to the SW IO client, CB-022's `SiteServiceWorkerClient` can recognise it, either by the `Service-Worker: script` request header if WebView exposes it in `WebResourceRequest.getRequestHeaders()`, or by URL. It can then return a body of `<shim>\n<original>`. Prepending to the main script is enough: classic `importScripts()` runs during top-level evaluation, after the shim, so `importScripts` need not be intercepted.
- **Module SWs** (`type: 'module'`) can also take a prepended non-module-dependent shim. The shim must not use `import`.
- **What the app must reproduce.** The app has to perform the original fetch itself, because `shouldInterceptRequest` cannot "modify" a network response, only replace it. That fetch must carry the site's cookies from the profile's cookie manager, its outbound proxy (WebSpace's `OutboundProxy` rule), its User-Agent and Accept-Language. The returned `WebResourceResponse` must carry the status, a JS `Content-Type`, `Service-Worker-Allowed` and the CSP headers. WebSpace builds the response itself, so it controls those headers. Note that the repo records Android exposing response headers to callbacks only for status >= 400, which is not an issue here because the app makes the fetch.
- **Update churn.** The shim is part of the stored script bytes, so it must be byte-stable per app version. It must not embed per-wake data such as a subscription or a timestamp, or every update check re-installs the SW. A new app version that changes the shim causes one update per site, which is acceptable.
- **Precondition.** This works only where the SW runs in the site's own profile (MULTI_PROFILE). In the default profile, a single global `ServiceWorkerController` client would serve every legacy-engine site. It could still intercept, but would have to resolve the site by origin.

### Gaps
- Not verified on a device: does WebView actually call `ServiceWorkerClient.shouldInterceptRequest` for the main script on **registration** and on the 24 h **update** check? Is the `Service-Worker: script` header visible? Does a replaced response without the HTTP cache's validators behave? The Chromium comment implies "yes" for main scripts but does not state the public-API behaviour.
- Whether `importScripts` subresources go through the same client was not confirmed from source. The design above does not depend on it.
- No source found on whether WebView forces `updateViaCache`/cache semantics that would skip the client.

## Android WebView (b): synthetic `push` event in the SW, and `showNotification`

### Takeaway
It can be done, with caveats.
- **Getting the event in.** The prepended SW shim listens for a `message` from the site's own page. That event is trusted, so its `waitUntil` keeps the SW alive. The shim then builds an `ExtendableEvent('push')` and dispatches it on `self`.
- **`waitUntil`.** The synthetic event's `waitUntil` must be overridden on the instance, because the spec makes `waitUntil` throw on untrusted events.
- **`data`.** The shim attaches a `PushMessageData`-like `data` object (`json()`, `text()`, `arrayBuffer()`, `blob()`, `bytes()`).
- **`showNotification`.** It does not exist in WebView SWs, so the SW shim must replace `ServiceWorkerRegistration.prototype.showNotification` and bridge it out. Two routes: `clients.matchAll()` then `postMessage` to the page, whose polyfill already calls `webNotification`; or a sentinel `fetch` that the per-profile `ServiceWorkerClient` intercepts.

### Cited Findings
- `ExtendableEvent.waitUntil`: "To add lifetime promise promise ... to event ...: If event's isTrusted attribute is false, throw an "InvalidStateError" DOMException. If event is not active, throw an "InvalidStateError" DOMException." — [W3C Service Workers §4.4.1](https://w3c.github.io/ServiceWorker/)
- The `ExtendableEvent` constructor is supported in WebView Android (BCD `webview_android: mirror` of Chrome Android). `PushEvent` and its constructor are `false` in WebView. — [MDN BCD ExtendableEvent.json](https://github.com/mdn/browser-compat-data/blob/main/api/ExtendableEvent.json), [PushEvent.json](https://github.com/mdn/browser-compat-data/blob/main/api/PushEvent.json)
- `ServiceWorkerRegistration.showNotification` is unsupported in WebView Android (crbug 40443309). — [MDN BCD ServiceWorkerRegistration.json](https://github.com/mdn/browser-compat-data/blob/main/api/ServiceWorkerRegistration.json)
- `shouldInterceptRequest` receives a `WebResourceRequest` (URL, method, headers). The public API exposes no request body. — [Android ServiceWorkerClient](https://developer.android.com/reference/android/webkit/ServiceWorkerClient)

### Inferences (design sketch, unverified)
- **SW shim, prepended:**
  1. It defines `self.PushEvent` as a subclass of `ExtendableEvent`.
  2. It traps `self.onpush` with an accessor that registers via `addEventListener`. WebView has no `onpush` IDL attribute, so `self.onpush = fn` would otherwise be a dead expando.
  3. On `message` events carrying a private marker from a same-origin window client, it calls `event.waitUntil(dispatchPush(payload))`. `dispatchPush` creates `new PushEvent('push')`, uses `Object.defineProperty` to set `data` and a `waitUntil` that collects promises, dispatches on `self`, then awaits `Promise.allSettled(collected)`.
  4. It reports back whether `showNotification` was called, which feeds the fallback below.
- **Message authenticity.** A page script of the site could forge the marker. That is harmless: it only makes the site's own SW run the site's own handler. The marker must not be readable by foreign frames. Restrict the sender with `event.source.type === 'window'` and same origin, and accept only from the top frame. This is consistent with PERM-001 standing.
- **The `showNotification` bridge.**
  - The postMessage-to-page route keeps NOTIF-010's owner, the native `webNotification` handler deciding the site, but it needs a live client page. During a wake that page exists anyway, because the wake loads it.
  - The sentinel-`fetch` route lets the native per-profile client name the site, since the profile is the site's container. It works with no page. But the payload must travel in the URL or headers, because there is no body. That is fine for title, body, icon and tag (a few KB).
- **`notificationclick`.** It can be synthesised the same way when the user taps: open the site, then post a marker message to dispatch an `ExtendableEvent('notificationclick')` with a fake `notification` object. `clients.openWindow`/`focus` from a WebView SW would also need shimming. Not researched.
- **`PushManager` in the page.**
  - The page shim (document start, `ShimFrames` top frame) defines `PushManager`, `PushSubscription` and a `ServiceWorkerRegistration.prototype.pushManager` getter.
  - `subscribe({userVisibleOnly, applicationServerKey})` calls a new JS handler. The app creates a P-256 key pair and a 16-byte auth secret, obtains an endpoint from its push distributor, and returns `{endpoint, keys: {p256dh, auth}}`.
  - In the SW scope, `self.registration.pushManager.getSubscription()` can be answered from data the native side injects with each push message, not baked into the shim bytes, which avoids update churn.

### Gaps
- No source confirms how WebView behaves when a SW calls the native `showNotification` (reject with `TypeError` vs silent). The shim replaces it regardless.
- Untested: whether `Object.defineProperty(event, 'waitUntil', ...)` on an `ExtendableEvent` instance is allowed in Chromium. It should be, since `waitUntil` is a prototype method and an own property shadows it. Wrapping in a plain `Event` subclass is a fallback.

## Android WebView (c): waking the SW when the app was dead, and time budgets

### Takeaway
No API starts a WebView SW without a document. The app must load an in-scope page of the site in a (headless) webview of the site's profile; the page's SW-controlled load starts the SW. WebSpace already does this for NOTIF-016 wakes from a WorkManager worker with no activity. The delivery entry points have short budgets: FCM `onMessageReceived` gets "several seconds", and a UnifiedPush `onReceive` has about 10 s under a 10 s wake lock. Both therefore hand off to **expedited WorkManager**, which then has minutes. A cold engine plus a page load plus the SW handler fits inside that, not inside the receiver.

### Cited Findings
- FCM: "several seconds are given to process the message payload in the `onMessageReceived` handler ... with slightly more time allocated for high priority messages than normal priority ones"; "There is a brief exemption for expedited jobs scheduled immediately after a high priority FCM". FCM may deprioritise when "messages don't result in user-facing notifications". — [Firebase: Android message priority](https://firebase.google.com/docs/cloud-messaging/android-message-priority)
- FCM receive guide: "For long-running tasks (10 seconds or more) use WorkManager", and "schedule a task using `WorkManager` to handle any tasks that might take more than a couple of seconds to complete". — [Firebase: Receive messages (Android)](https://firebase.google.com/docs/cloud-messaging/android/receive-messages)
- The "~20 seconds" figure is from a 2018 Firebase blog ("the FCM handler only has approximately 20 seconds"). The current docs give no number, so treat it as outdated. — [Firebase blog 2018](https://firebase.blog/posts/2018/09/handle-fcm-messages-on-android); current: [message priority](https://firebase.google.com/docs/cloud-messaging/android-message-priority)
- A high-priority FCM message exempts the app from Android 12+ restrictions on starting a foreground service from the background, unless FCM downgraded it ("check ... `RemoteMessage.getPriority` ... `PRIORITY_HIGH`"). — [Android FGS background-start restrictions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start)
- `BroadcastReceiver`: even with `goAsync()`, "the system expects you to finish with the broadcast very quickly (under 10 seconds)". "The system can stop the process at any moment after onReceive() ... To keep the process alive, schedule a JobService". — [Android broadcasts](https://developer.android.com/develop/background-work/background-tasks/broadcasts)
- UnifiedPush connector `MessagingReceiver.onReceive`:
  - It takes a `WakeLock` with `acquire(10_000L) // 10 secs`, commented "timeout of 10 seconds that the system allows".
  - It decrypts the RFC 8291 message (`keyManager.decrypt(instance, message)`), falling back to plain text.
  - It calls `onMessage` synchronously, then releases the wake lock.
  - Sources: [MessagingReceiver.kt](https://github.com/UnifiedPush/android-connector/blob/main/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt), [WakeLock.kt](https://github.com/UnifiedPush/android-connector/blob/main/connector/src/main/java/org/unifiedpush/android/connector/internal/WakeLock.kt)
- UnifiedPush Android spec:
  - The message "MUST be an encrypted content that follows RFC8291. Its size is between 1 and 4096 bytes (inclusive). It means the cleartext content is at most 3993 bytes."
  - "The distributor MUST raise the application to the foreground importance for 5 seconds when sending this intent", via `setTemporaryAppAllowlist`, `PowerExemptionManager.addToTemporaryAllowList`, or binding to the app's raise-to-foreground service.
  - Distributors should honour RFC 8030 urgency.
  - Source: [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- Tusky (a UnifiedPush client): `onMessage` only calls `fetchNotificationsOnPushMessage`, which runs `enqueueOneTimeWorker` → `OneTimeWorkRequest...setExpedited(OutOfQuotaPolicy.DROP_WORK_REQUEST).setConstraints(...NetworkType.CONNECTED)`. — [Tusky UnifiedPushBroadcastReceiver.kt](https://github.com/tuskyapp/Tusky/blob/develop/app/src/main/java/com/keylesspalace/tusky/receiver/UnifiedPushBroadcastReceiver.kt), [Tusky NotificationService.kt](https://github.com/tuskyapp/Tusky/blob/develop/app/src/main/java/com/keylesspalace/tusky/components/systemnotifications/NotificationService.kt)
- WorkManager expedited work "best fits short tasks that start immediately and complete within a few minutes". It runs under "a system-level quota that limits foreground execution time", and "When your app uses its execution time and reaches its allocated quota, you can no longer execute expedited work until the quota refreshes." — [Android: Define work requests](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)
- WebSpace already starts a Flutter engine with no activity from its worker (`WorkerFlutterEngine`, `--background-wake`) and opens headless site webviews in it. — [CLAUDE.md](../../CLAUDE.md), [NotificationRefreshWorker.kt](../../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/NotificationRefreshWorker.kt)

### Inferences
- **Receiver.** Decrypt in the receiver (UnifiedPush's connector already does it), persist the plaintext keyed by site, and post **nothing yet**. Enqueue expedited work with `OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST` (Tusky drops instead). The worker reuses the NOTIF-016 headless path with one change: once the page commits, the page shim posts the stored payload to `navigator.serviceWorker.controller` (or to `(await navigator.serviceWorker.ready).active`).
- **Where the page comes from.** An in-scope navigation is handed to the site's SW `fetch` handler first. A headless load of the site's home URL is therefore often served from the SW's cache and is cheap. It still runs the document-start shims, which is what's needed.
- **Fallback in the receiver.** If the work is dropped (quota) or does not finish inside the worker's timeout, show the fallback notification described below. This keeps FCM from deprioritising "no user-facing notification" patterns.
- **Time.** No measured figure was found. Use the app's own constants as a working bound: 60 s warm, 120 s cold, both within expedited work's "few minutes". This is far beyond the ~10 s receiver budget, so the handler must never run in the receiver.

### Gaps
- No primary source found for realistic end-to-end timing (cold Flutter engine + WebView init + page load + SW start + handler) on Android. It needs measurement in the lifecycle tier (NOTIF-012 scenario P is the natural place).
- Whether WebView keeps a SW alive after the headless page is disposed is not documented. The shim should await the handler's promises before the page is torn down.
- Expedited-quota sizes are not published (the docs say it is "based on" standby bucket and process importance).

## iOS (WKWebView): can a site's SW run at all?

### Takeaway
On iOS, no as WebSpace ships today. WebKit disables service workers in a WKWebView unless one of these holds:
- the host process has `com.apple.developer.WebKit.ServiceWorkers`, a private entitlement apps cannot get;
- it has `com.apple.developer.web-browser`, the managed default-browser entitlement;
- the view is limited to App-Bound Domains, of which there are at most 10, and which revokes user scripts and message handlers on other domains.

WebSpace has none of these, so its sites' SWs do not run and a SW push shim has nothing to attach to. Even with the browser entitlement, no API injects into a SW scope or intercepts an https SW script, and an NSE has ≤30 s. The realistic iOS path is native payload-to-notification, optionally with page-context delivery when the site is loaded.

### Cited Findings
- WebKit `WebPage::updatePreferences`: if `serviceWorkersEnabled` and `!parentProcessHasServiceWorkerEntitlement() && !shouldAllowServiceWorkersForAppBoundViews` then `settings.setServiceWorkersEnabled(false)`, where `shouldAllowServiceWorkersForAppBoundViews = m_limitsNavigationsToAppBoundDomains`. — [WebKit WebPage.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/WebPage.cpp)
- iOS `WebPage::parentProcessHasServiceWorkerEntitlement()` = `hasEntitlement(xpc, "com.apple.developer.WebKit.ServiceWorkers") || hasEntitlement(xpc, "com.apple.developer.web-browser")`. On non-iOS platforms it is `{ return true; }`. — [WebKit WebPageIOS.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/ios/WebPageIOS.mm), [WebPage.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/WebPage.h)
- Apple: apps with the default-browser managed entitlement can "Load pages from all domains with full script access" and "Use Service Workers in WKWebView instances". Criteria include specifying the HTTP/HTTPS schemes, not using `WKAppBoundDomains`, presenting a URL field/search/bookmarks on launch, and navigating "directly to the specified destination and render the expected web content". — [Apple: Preparing your app to be the default web browser](https://developer.apple.com/documentation/xcode/preparing-your-app-to-be-the-default-browser)
- App-Bound Domains: up to 10 via `WKAppBoundDomains`. Outside them, "JavaScript injection, custom style sheets, cookie manipulation, and message handler use is denied" (`evaluateJavaScript`, `addUserScript`, `messageHandlers`, `WKHTTPCookieStore`). — [WebKit blog: App-Bound Domains](https://webkit.org/blog/10882/app-bound-domains/)
- Developers report SW registration failing in WKWebView without App-Bound Domains, e.g. a 1500-tenant shell: "Service workers fail to register". The thread has no Apple reply. — [Apple Developer Forums 781744](https://developer.apple.com/forums/thread/781744); WebKit bug thread: "with AppBoundDomains set, navigator.serviceWorker is exposed" (2023) — [WebKit bug 206741](https://bugs.webkit.org/show_bug.cgi?id=206741)
- WebKit's private store SPI `-[WKWebsiteDataStore _processPushMessage:completionHandler:]` exists on iOS 16+ (see macOS section), but on iOS it only helps if SWs are enabled per the entitlement gate above. — [WKWebsiteDataStorePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebsiteDataStorePrivate.h)
- Notification Service Extension: "Your extension has a limited amount of time (no more than 30 seconds) to modify the content and execute the contentHandler block. If you don't execute that block in a timely manner, the system calls your extension's serviceExtensionTimeWillExpire()". — [Apple: didReceive(_:withContentHandler:)](https://developer.apple.com/documentation/usernotifications/unnotificationserviceextension/didreceive(_:withcontenthandler:))
- `WKUserScript`, `WKUserContentController` and `WKURLSchemeHandler` headers contain no worker-scope injection option. The configuration header points to `+[WKWebView handlesURLScheme:]` for scheme availability, and http/https are WebKit-handled. — [WKWebViewConfiguration.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebViewConfiguration.h) (grep of WKUserScript*/WKUserContentController*/WKURLSchemeHandler.h for "worker" returned nothing)

### Inferences
- **What remains on iOS.**
  1. An NSE (`mutable-content: 1`) decrypts the RFC 8291 payload with keys in a shared app-group keychain and renders a notification natively: Declarative Web Push JSON if present, else a generic one.
  2. When the app is foregrounded, or the site is live during a `BGAppRefreshTask`, the app can additionally post the payload into the **page** via a page-context `CustomEvent`/`postMessage`. Only page-side code of the site would react, which is rare.
- Running a WKWebView inside an NSE is not attempted. The 30 s cap and the extension's memory limit make it impractical, and SWs would still be disabled there by the gate above (inference).
- Applying for the default-browser entitlement would conflict with WebSpace's model. WebSpace presents a site library, not a URL field, and it routes and blocks navigations, which the criteria forbid in the default configuration. Treat it as not available.

### Gaps
- No Apple primary source gives the NSE memory limit. The commonly cited "24 MB" could not be confirmed.
- Not checked: whether `com.apple.developer.WebKit.ServiceWorkers` is ever granted to third parties. A WebKit bug comment says "the entitlement is not available in the app console" ([bug 206741](https://bugs.webkit.org/show_bug.cgi?id=206741)).

## macOS (WKWebView): SWs run; a WebKit SPI dispatches real push events

### Takeaway
macOS is the most capable platform. SWs are enabled in any WKWebView, because the entitlement gate is iOS-only. WebKit has a **private** SPI, `-[WKWebsiteDataStore _processPushMessage:completionHandler:]` (macOS 13+). It hands a push message to the SW registered in that data store, waking the SW without any page, and the site's real `push` handler runs with a real `PushEvent`. The SW's `showNotification` reaches the app through the private `_WKWebsiteDataStoreDelegate`'s `websiteDataStore:showNotification:`. Because it is private API, it fits the `--flavor direct` build only, which already ships a private WebKit delegate for CB-023. It does not fit the Mac App Store.

### Cited Findings
- Non-iOS: `parentProcessHasServiceWorkerEntitlement() const { return true; }`. — [WebKit WebPage.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/WebPage.h)
- SPI on `WKWebsiteDataStore (WKPrivate)`:
  - `_processPushMessage:(NSDictionary *)pushMessage completionHandler:(void(^)(bool))` — `WK_API_AVAILABLE(macos(13.0), ios(16.0))`;
  - `_processPersistentNotificationClick:` / `_processPersistentNotificationClose:` (same availability);
  - `_getPendingPushMessages:`;
  - `_setServiceWorkerOverridePreferences:` (macOS 13.3).
  - Source: [WKWebsiteDataStorePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebsiteDataStorePrivate.h)
- The message dictionary (`WebPushMessage::fromDictionary`):
  - `WebKitPushRegistrationURLKey` → `NSURL` (the SW registration scope);
  - `WebKitPushDataKey` → `NSData` or `NSNull`;
  - `WebKitPushPartitionKey` → `NSString`;
  - optional `WebKitNotificationPayloadKey` → `NSDictionary`, the Declarative payload.
  - Source: [WebPushMessageCocoa.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/Shared/Cocoa/WebPushMessageCocoa.mm)
- Permission is decided in the UI process. When built-in notifications are off, `permission` starts as `Prompt` and is looked up in `dataStore->client().notificationPermissions()` by origin. In the network process, `Prompt` → "won't be processed ... removing push subscription"; `Denied` → not processed; `Granted` → `ensureSWServer()->processPushMessage(pushData, payload, registrationURL, ...)`. A non-declarative message whose handler did not show a notification increments a "silent push count". — [NetworkProcessProxy.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/Network/NetworkProcessProxy.cpp), [NetworkProcess.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/NetworkProcess/NetworkProcess.cpp)
- `_WKWebsiteDataStoreDelegate` (private protocol) has:
  - `notificationPermissionsForWebsiteDataStore:` (`NSDictionary<NSString*, NSNumber*>`);
  - `websiteDataStore:showNotification:(_WKNotificationData *)`;
  - `websiteDataStore:openWindow:fromServiceWorkerOrigin:completionHandler:`;
  - `websiteDataStore:navigateToNotificationActionURL:`;
  - `getDisplayedNotificationsForWorkerOrigin:`;
  - `workerOrigin:updatedAppBadge:`.
  - Source: [_WKWebsiteDataStoreDelegate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKWebsiteDataStoreDelegate.h)
- Declarative path in `WebsiteDataStore::processPushMessage`: an immutable declarative message is shown "right now". A mutable one goes to the SW, and the result payload, or the original as fallback, is shown via `showPersistentNotification`. This needs `isDeclarativeWebPushEnabled` (`_WKWebsiteDataStoreConfiguration`, macOS 14.4 / iOS 17.4). — [WebsiteDataStore.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebsiteData/WebsiteDataStore.cpp), [_WKWebsiteDataStoreConfiguration.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKWebsiteDataStoreConfiguration.h)
- Subscriptions normally go through a push daemon named by `_WKWebsiteDataStoreConfiguration.webPushMachServiceName` (macOS 13 / iOS 16), with `webPushPartitionString`. — [_WKWebsiteDataStoreConfiguration.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKWebsiteDataStoreConfiguration.h)
- Repo precedent: the `--flavor direct` iOS/macOS build compiles a private WebKit delegate method in its `-direct` configurations alone (`WebKitBlockReports`, CB-023). — [CLAUDE.md map, WebKitBlockReports](../../CLAUDE.md)

### Inferences
- **The direct-flavor macOS path.**
  1. Page shim: replace `PushManager.prototype.subscribe`/`getSubscription`. WebSpace runs no webpushd, so the real subscribe would fail; the shim returns the app's endpoint and keys.
  2. The app keeps a per-site permission map and answers `notificationPermissionsForWebsiteDataStore:` with it, which also keeps the `Prompt` branch from wiping subscriptions.
  3. On a push, call `_processPushMessage:` on the site's `WKWebsiteDataStore(forIdentifier:)` with `{registrationURL: scope, data: plaintext, partition: …}`.
  4. Receive `showNotification:` and route it through `NotificationService`, under NOTIF-010's site owner, here the data store, which is the site's container.
- **Why the app process must be alive.** The SW runs in WebKit's processes, which are children of the app, so the app must be running. A dead app on macOS needs relaunch. Desktop runners stay resident in the tray while a close only hides the window (NOTIF-018), so this is less of a constraint than on mobile.
- **SW-side `pushManager` still talks to the absent daemon.** `self.registration.pushManager.getSubscription()` inside the SW would return null or reject. Most `push` handlers do not call it. `pushsubscriptionchange` would not fire.
- **App Store risk.** Mac App Store review rejects private API use, so the App Store build falls back to native rendering, as on iOS.

### Gaps
- Not verified: whether `pushAPIEnabled` (the Push API preference) is on by default for a third-party WKWebView on macOS, and whether `_processPushMessage:` succeeds when the SW was registered while `PushManager.subscribe` never reached a daemon. The SW server may require a stored subscription for the scope. `_scopeURL:hasPushSubscriptionForTesting:` suggests subscriptions are tracked, but `NetworkProcess::processPushMessage` as read checks only permission and session.
- Whether the fork's `WKWebsiteDataStore(forIdentifier:)` stores accept the SPI identically was not checked.

## Linux (WPE WebKit)

### Takeaway
No public WPE/WebKitGTK API injects into SW scopes, rewrites an https response body, or dispatches a push message. The GLib port does not expose the Push API at all. The only SW-reaching option is a TLS-intercepting local proxy, which is not recommended. Notably, a SW's `showNotification` in WPE goes straight to the system notification service, bypassing the app. Linux should use native rendering of the payload, plus page-context delivery when the site is loaded.

### Cited Findings
- WebKit GLib API grep: no `pushmessage`/`WebPush` symbol under `Source/WebKit/UIProcess/API/glib` or `/wpe`. `WebKitWebsiteDataManager` only exposes a `service-worker-registrations-directory`. — [WebKitWebsiteDataManager.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/glib/WebKitWebsiteDataManager.cpp)
- `WebKitUserScript` injection targets are `WEBKIT_USER_CONTENT_INJECT_TOP_FRAME` / `ALL_FRAMES`, with no worker scope. — [WebKitUserContent.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/glib/WebKitUserContent.cpp)
- Pageless notifications in GLib: `WebKitNotificationProvider::show(WebPageProxy* page, ...)` — "if (!page || !m_webContext) { // FIXME: glib API needs to find their own solution to handling pageless notifications. show(webNotification, resources);" which calls `NotificationService::singleton().showNotification(...)`, i.e. not the `WebKitWebView::show-notification` signal. A process-wide `s_serviceWorkerNotificationProvider` is created with a null context. — [WebKitNotificationProvider.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/glib/WebKitNotificationProvider.cpp), [WebKitWebContext.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/glib/WebKitWebContext.cpp)
- WebSpace's fork blocks on Linux with `WebKitUserContentFilter` (content rule lists), which can only block or allow requests. — `flutter_inappwebview_linux/linux/content_blocker/` in the pinned fork

### Inferences
- `WebKitURISchemeRequest` handlers cannot take `http`/`https`, and SW registration requires an http(s) script URL, so a custom scheme cannot carry the site's SW.
- A local MITM proxy could rewrite the SW script. WebSpace has proxy and relay infrastructure, and WPE can be told to accept a certificate per host. But it breaks TLS identity guarantees the app relies on (TLS-012/013 pinning). Rejected.
- If a site's SW does call `showNotification` on Linux today, for example from a `message` handler, the notification bypasses WebSpace's per-site permission and the NOTIF-010 owner. Worth a separate check against the polyfill's assumptions.

### Gaps
- Not checked: whether the user's fork patches the GLib notification provider or adds a web process extension that could see SW contexts.
- WPE release notes were not searched for any 2.5x Push API work.

## Fallback when the site's handler cannot run

### Takeaway
Render a notification natively from the decrypted payload, in this order:
1. A **Declarative Web Push** payload (`web_push: 8030`, `notification.title`/`body`/`navigate`/`app_badge`) as the site meant it.
2. Otherwise, a JSON payload with an obvious `title`/`body`. This is a heuristic.
3. Otherwise, the site's title plus a generic "New notification", which mirrors Chrome's forced notification.

Chrome itself shows "This site has been updated in the background." when a `userVisibleOnly` push handler shows nothing and the origin has no silent-push budget left. WebKit counts silent pushes, and its declarative design always shows the proposed notification if the handler fails.

### Cited Findings
- Declarative Web Push format:
  - top-level `"web_push": 8030` ("the magic value that opts the rest of your push message into declarative parsing");
  - `notification.title` (required, non-empty), `navigate` (required URL);
  - optional `body`, `lang`, `dir`, `silent`, `app_badge`.
  - If a SW exists, it gets a `push` event with the proposed notification; "If the event handler fails to display a replacement notification in time, the fallback is used".
  - Available in iOS/iPadOS 18.4 and the macOS 15.5 beta (at time of post).
  - Source: [WebKit blog: Meet Declarative Web Push](https://webkit.org/blog/16535/meet-declarative-web-push/)
- WebKit: an immutable declarative message is shown without running the SW. A mutable one runs the SW and shows the result payload; `RELEASE_ASSERT(resultPayload)` when a payload went in. — [WebsiteDataStore.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebsiteData/WebsiteDataStore.cpp)
- Chrome `PushMessagingNotificationManager`: "The site failed to show a notification when one was needed, and they don't have enough budget to cover the cost of suppressing, so we will show a generic notification". It is tagged `kPushMessagingForcedNotificationTag`, with body `IDS_PUSH_MESSAGING_GENERIC_NOTIFICATION_BODY` = "This site has been updated in the background." — [push_messaging_notification_manager.cc](https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/push_messaging/push_messaging_notification_manager.cc), [generated_resources.grd](https://chromium.googlesource.com/chromium/src/+/main/chrome/app/generated_resources.grd)
- WebKit increments a per-origin silent push count when a non-declarative push was "not handled properly". — [NetworkProcess.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/NetworkProcess/NetworkProcess.cpp)
- FCM may deprioritise apps whose high-priority messages don't produce user-facing notifications. — [Firebase: Android message priority](https://firebase.google.com/docs/cloud-messaging/android-message-priority)

### Inferences
- **Android: show then replace.** Show the fallback immediately in the receiver when the payload is declarative, or when the per-site setting says "don't run the site". Otherwise show it only if the SW shim reports that no `showNotification` happened before the worker's timeout. Use a stable per-site tag so that a late site notification replaces the fallback, as Chrome's forced tag is replaced.
- **iOS and App Store macOS.** The fallback is the only path. The NSE renders it within 30 s.
- **Click target.** For a declarative payload's `navigate`, open the site and navigate there only if the URL is within the site's `SiteOrigins` (PERM-001). Otherwise open the site's home.
- **Not researched here.** Firefox/GeckoView behaviour when a SW shows nothing; this researcher found no source. As a commonly reported behaviour, not verified: Firefox counts it against a quota rather than forcing a generic notification.

### Gaps
- No primary source fetched for Firefox/GeckoView's handling of pushes that show no notification.
- Decryption (RFC 8291 aes128gcm, VAPID), endpoint provisioning and distributor choice are outside this scope. The UnifiedPush connector already decrypts on Android ([MessagingReceiver.kt](https://github.com/UnifiedPush/android-connector/blob/main/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt)).

## Per-platform summary

### Takeaway
- **Android (MULTI_PROFILE), feasible, unverified on device:**
  - (a) Prepend a shim to the SW main script via the CB-022 per-profile `ServiceWorkerClient`, and add a page shim for `PushManager`.
  - (b) A trusted `message` from the site's page triggers a synthetic `ExtendableEvent('push')` with an overridden `waitUntil` and a fake `data`. A bridged `showNotification` goes back to `webNotification` or the profile client.
  - (c) The receiver decrypts and enqueues expedited work. The worker reuses the NOTIF-016 headless load, which starts the SW, then posts the payload. The fallback notification covers timeouts.
- **macOS:**
  - Direct flavor: a real SW `push` via the private `_processPushMessage:` SPI, with notifications via the private delegate, no page needed, app alive.
  - Mac App Store: native fallback only.
- **iOS:** clear no for SW handlers (SWs disabled without the browser or private entitlement). NSE native rendering ≤30 s, plus page-context delivery when live.
- **Linux (WPE):** clear no for SW handlers through public API. Native rendering, plus page-context delivery when live. Beware that SW `showNotification` bypasses the app.

### Cited Findings
- See the sections above. Each line in the summary restates their sourced findings and inferences.

### Inferences
- Supporting arbitrary sites' push needs a single owner for "a push for site X arrived". That owner chooses the delivery mode per platform (SW dispatch / page post / native render), and the fallback in the same place, rather than one path per platform.

### Gaps
- Every Android mechanism above needs a device spike before design sign-off. The questions: does `shouldInterceptRequest` fire for SW main-script registration and updates, and with which headers? Does the overridden `waitUntil` work? What does the cold-start timing look like?
