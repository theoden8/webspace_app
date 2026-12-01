# WebSpace can carry Web Push, Android first

## Bottom line

- **No engine WebSpace embeds gives a third-party app a working Push API.** WebSpace has to be the push user agent itself:
  - a page-context `PushManager` polyfill;
  - a transport the app registers with;
  - RFC 8291 decryption;
  - a native notification.
- **Android (fdroid and Play) is worth doing first.** UnifiedPush carries a site's ordinary VAPID Web Push unchanged, the connector is Apache-2.0 and has no Google code, and the repo already has:
  - the cold-start worker;
  - the per-site toggle;
  - the notification sink;
  - the secret store pattern.
- **The sound baseline turns a push into a native notification** built from the payload. The site's own service-worker `push` handler does not run.
- **Running the site's handler on Android is a plausible upgrade, not yet verified.** It would go through the CB-022 per-profile `ServiceWorkerClient`, and spike S1 settles it.
- **iOS is a no without a WebSpace-run APNs relay.** macOS and Linux are partial.
- **Issue #1159 (apodex.ai) is most likely the missing `PushManager`** (inference). The screenshots were not readable and the site's API calls are unconfirmed ([#1159](https://github.com/theoden8/webspace_app/issues/1159)).

## 1. Feasibility per platform: only Android has a server-free path today

| Platform | Verdict | Blocking fact | Source |
|---|---|---|---|
| Android fdroid | **Partial: subscribe plus native notification, yes; the site's SW handler is unverified** | WebView appends `--disable-notifications`, which also turns off `PushMessaging`, so `PushManager`, `pushManager` and `PushEvent` are absent in every profile. The app must be the push agent. UnifiedPush needs a distributor app the user installs. | [aw_main_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/lib/aw_main_delegate.cc), [runtime_features.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/content/child/runtime_features.cc), [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/) |
| Android Play (fmain) | **Partial: as fdroid, plus an optional FCM fallback** | Same engine limit. The embedded FCM distributor says FCM accepts Web Push "out of the box" with VAPID. That rests on UnifiedPush's docs, not Firebase's, so it is unverified. Play policy was not read. | [embedded FCM distributor](https://unifiedpush.org/kdoc/embedded_fcm_distributor/) |
| iOS | **No without a WebSpace-run relay** | `PushAPIEnabled` defaults to false and only private SPI flips it. webpushd demands `com.apple.private.webkit.webpush`. Apple DTS says Web Push "will not work in apps with a `WKWebView`". SWs are disabled in a WKWebView without the browser entitlement or App-Bound Domains. There is no UnifiedPush for iOS. | [UnifiedWebPreferences.yaml](https://github.com/WebKit/WebKit/blob/main/Source/WTF/Scripts/Preferences/UnifiedWebPreferences.yaml), [PushClientConnection.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/webpushd/PushClientConnection.mm), [Apple forums 760767](https://developer.apple.com/forums/thread/760767), [WebPageIOS.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/ios/WebPageIOS.mm) |
| macOS | **Partial: direct flavor while the app is resident; App Store as iOS** | SWs run in any macOS WKWebView. Private `_processPushMessage:` dispatches a real `PushEvent` into a data store's SW, which only suits `--flavor direct` (the CB-023 precedent). No transport exists without an APNs relay or a connection the app holds itself (inference). | [WebPage.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/WebPage.h), [WKWebsiteDataStorePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebsiteDataStorePrivate.h) |
| Linux (WPE) | **Partial: native notification while the app runs** | `ENABLE_WEB_PUSH_NOTIFICATIONS` is Cocoa-only and webpushd has no CMake build. There is no GLib hook into a SW. UnifiedPush over D-Bus exists, but KUnifiedPush is the only listed distributor, and the app must be running (NOTIF-018) unless D-Bus activation is added. | [PlatformEnableCocoa.h](https://github.com/WebKit/WebKit/blob/main/Source/WTF/wtf/PlatformEnableCocoa.h), [UnifiedPush D-Bus spec](https://unifiedpush.org/developers/spec/dbus/), [UnifiedPush distributors](https://unifiedpush.org/users/distributors/) |

**Not fully verified:**
- Google Play policy, App Store Review Guidelines and the F-Droid Inclusion Policy were not fetched. Only F-Droid's anti-feature list was read ([F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)).
- The FCM direct-VAPID path rests on one UnifiedPush page. No Firebase doc on a native app using the `/wp/` endpoint was found.

## 2. Recommended design: Android over UnifiedPush, the app as push agent

### Components

| # | Component | Role | New or reused |
|---|---|---|---|
| 1 | Page shim `push_manager.js` | Defines `PushManager`, `PushSubscription`, `PushSubscriptionOptions`, the `registration.pushManager` getter and `window.pushManager`. `supportedContentEncodings = ['aes128gcm']`. It forwards calls to Dart and judges nothing itself. | New, beside `notification_polyfill.js` |
| 2 | Push handlers | Resolve the requester from the platform frame (`requesterOf`). Only `Standing.own` may subscribe. | New handlers beside `webNotification` |
| 3 | `web_push_engine.dart` (pure) | Owns the subscribe rules (ED checklist), the RFC 8291 decryption and the classification of a payload as declarative, JSON or opaque | New engine |
| 4 | Push store | `SecureJsonStore<Map<SiteId, Map<origin, PushRecord>>>` on `Keystores.credentials`, holding keys, auth, endpoint, `applicationServerKey`, options and the transport instance | New store, existing pattern |
| 5 | Transport bridge | One UnifiedPush registration per (site, origin), with the site's VAPID key passed and an opaque instance name | New, `unifiedpush` package or Kotlin connector |
| 6 | Android receiver plugin | Within the ~10 s receiver budget: map the instance, keep the ciphertext, `MESSAGE_ACK`, then hand off to the live engine or to work | New Kotlin plugin in `EnginePlugins` |
| 7 | Push intake | Takes "a push arrived for (site, origin)": decrypt, classify, post | New method on `BackgroundSitesController` |
| 8 | `NotificationOrigin.push` | Lets the background log tell a push post apart | New enum value |

### Data flow, subscribe to notification

1. The site's page calls `reg.pushManager.subscribe({userVisibleOnly: true, applicationServerKey})`.
2. The shim calls a new JS handler. Dart takes the frame origin from the platform, never from the page (PERM-001).
3. The engine applies the ED rules ([Push API ED](https://w3c.github.io/push-api/)):
   - `userVisibleOnly` false → `NotAllowedError` (Chrome 121+ allows false only for extensions, [Chrome docs](https://developer.chrome.com/docs/extensions/how-to/integrate/web-push?hl=en));
   - not own, notifications off, incognito, archive-tier or a Tor/proxy route → `NotAllowedError`;
   - an existing record with a different key → `InvalidStateError`, the same key → the existing subscription.
4. The engine generates a P-256 key pair and a 16-byte auth secret, then registers with the distributor, passing the site's key as `vapid` ([AND_3.1.0](https://unifiedpush.org/developers/spec/android/)).
5. The distributor returns an endpoint. The store writes the record, and the page gets `{endpoint, keys: {p256dh, auth}}`.
6. The page POSTs the subscription to its own server. That is ordinary page traffic on the site's own route.
7. The site's server sends a VAPID-signed `aes128gcm` POST of at most 4096 bytes to the endpoint ([UnifiedPush intro](https://unifiedpush.org/developers/intro/)).
8. The distributor delivers the bytes to WebSpace's receiver:
   - with a live engine, the receiver dispatches straight to Dart, as `NotificationRefreshDispatcher` does today;
   - otherwise it enqueues expedited one-time work, and the worker starts an engine with no activity, as `WorkerFlutterEngine` does for NOTIF-016.
9. Dart decrypts with the record's keys. A failure is discarded silently: "A `push` event is not fired for a push message that was not successfully decrypted" ([Push API ED](https://w3c.github.io/push-api/)).
10. Dart classifies the payload and calls `NotificationService.show(...)` with the record's `siteId`, never the payload's (NOTIF-010).
11. A tap goes through NOTIF-003. A declarative `navigate` URL is opened only if the site's `SiteOrigins` owns it; otherwise the tap opens the site's home.

**Why the receiver keeps ciphertext, not plaintext** (inference):
- Nothing decrypted waits on disk between the receiver and the worker.
- One Dart decrypt rule then serves any later platform (Linux, a macOS or iOS relay) under CLAUDE.md rule 1.
- The private key stays in `Keystores.credentials` (`first_unlock`), which a locked-device wake can read ([keystore.dart](../lib/services/keystore.dart)).

### Where each piece lives

| Piece | Path |
|---|---|
| Page script, its `PageJs` value, its sample | `lib/js/push_manager.js` (new); [lib/services/page_js.dart](../lib/services/page_js.dart); `test/js/helpers/page_js_samples.js` |
| Shim group and install | `ShimGroup.pushManager(frames: ShimFrames.all)` in [lib/settings/shim_group.dart](../lib/settings/shim_group.dart); built in [lib/services/page_scripts.dart](../lib/services/page_scripts.dart) from `posture.page.notifications` |
| JS handlers | [lib/services/page_handlers.dart](../lib/services/page_handlers.dart), beside `webNotification` (l.509-605) and `_mayNotify` (l.110-119) |
| Engine | `lib/services/web_push_engine.dart` (new, no Flutter import) |
| Store and sweep | `lib/services/web_push_store.dart` (new) on [keystore.dart](../lib/services/keystore.dart); `OrphanStore.pushSubscriptions` (scope `session`) in [orphan_sweep_engine.dart](../lib/services/orphan_sweep_engine.dart) |
| Transport bridge | `lib/services/push_transport.dart` (new) |
| Intake and post | [lib/controllers/background_sites_controller.dart](../lib/controllers/background_sites_controller.dart); [lib/services/notification_service.dart](../lib/services/notification_service.dart) (`NotificationOrigin`, l.17) |
| Android receiver | New `PushReceiverPlugin.kt` registered in [EnginePlugins.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/EnginePlugins.kt); hand-off through [NotificationRefreshWorker.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/NotificationRefreshWorker.kt) and `WorkerFlutterEngine.kt`; the launch argument in [lib/services/launch_context.dart](../lib/services/launch_context.dart); a receiver in `AndroidManifest.xml` |
| Licence rows | [openspec/specs/legal/components.tsv](../openspec/specs/legal/components.tsv), `maven_licences.tsv` |

### What it reuses

- **Per-site switch:** `notificationsEnabled` and its `effectiveNotificationsEnabled` archive fold. There is no new `SiteField`, so the per-site field budget (3, now ~7 edits) is not touched ([site_overrides.dart](../lib/services/site_overrides.dart)).
- **Origin judgement:** `requesterOf` / `Standing` ([site_origins.dart](../lib/services/site_origins.dart)).
- **The post itself:** `NotificationService.show`, its tag semantics (NOTIF-009) and tap routing (NOTIF-003).
- **Dead-process start:** `WorkerFlutterEngine` (`--background-wake`), `EnginePlugins`, `AppLog`, and `SiteEventInbox`/`Guarded` for receiver-thread state (BUG-007).
- **Crypto:** `pointycastle` 3.9.1, already a dependency, ships secp256r1 ECDH, HKDF and GCM. `cryptography` 2.9.0 cannot do P-256 ECDH in pure Dart (`DartEcdh` "throws UnimplementedError").
- **Tests:** NOTIF-012 scenario P's server-held fixture, the lifecycle tier, the PWD-005 export gate.
- **Formal model:** a direct post touches no model variable (`loaded`, `headless`, `fore`), so it needs no step table and no new flow in `activation.tla`. That is the cheapest formal path ([background_wake_engine.dart](../lib/services/background_wake_engine.dart) l.653-661).

### Upgrade, unverified: the site's own `push` handler on Android (spike S1)

**Mechanism:**
- Chromium sends frameless requests to the profile's service-worker IO client: `if (frame_tree_node_id.is_null()) return browser_context_handle->GetServiceWorkerIoThreadClient()`, "because it is not set to true on browser side requested main scripts" ([aw_proxying_url_loader_factory.cc](https://chromium.googlesource.com/chromium/src/+/main/android_webview/browser/network_service/aw_proxying_url_loader_factory.cc)).
- So CB-022's `SiteServiceWorkerClient` probably sees the SW main script (inference), and it could return `shim + original`.

**What the shim would do:**
- trap `onpush`;
- on a same-origin, top-window `message` carrying a private marker, dispatch an `ExtendableEvent('push')`. That event needs an own `waitUntil`, because the real one throws on untrusted events ([W3C SW §4.4.1](https://w3c.github.io/ServiceWorker/)), and a `PushMessageData`-like `data`;
- replace `showNotification`, which does not exist in WebView SWs ([MDN BCD](https://github.com/mdn/browser-compat-data/blob/main/api/ServiceWorkerRegistration.json)).

**Delivery path:** the targeted wake loads the site headless, which starts its SW, then the page shim posts the payload to it.

**Costs:**
- The app must re-fetch the script itself, with the site's cookies, `OutboundProxy.ofSite`, User-Agent and headers.
- The shim must be byte-stable per app version, or every 24 h update check reinstalls the SW.
- The wake gains a step (post after commit), so `formal/verify.sh` must run.

**Spike S1 asks, on a `MULTI_PROFILE` device:**
1. Does `shouldInterceptRequest` fire for the main script on register and on `registration.update()`?
2. Is the `Service-Worker: script` header visible?
3. Does a replaced response register with a JS MIME type and `Service-Worker-Allowed`?
4. Does the overridden `waitUntil` hold the worker?
5. What is the cold timing in scenario P?

### Other spikes before sign-off

- **S2, key ownership.** Can the UnifiedPush connector register with app-supplied keys, or hand over ciphertext?
  - `MessagingReceiver.onReceive` decrypts itself, falling back to plain text ([MessagingReceiver.kt](https://github.com/UnifiedPush/android-connector/blob/main/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt)).
  - Alternatives: implement the AND_3.1.0 intents directly (inference), or accept connector-held keys and list it as debt.
- **S3, NOTIF-015 gate.** Does expedited work on API < 31 run as a foreground service, which the NOTIF-015 gate refuses ([notification_no_foreground_service.test.js](../test/js/notification_no_foreground_service.test.js))?
- **S4, real backends.** Does a real Firebase-JS site accept a UnifiedPush endpoint? Does apodex.ai?

## 3. Open risks

| Risk | Why it matters | Mitigation |
|---|---|---|
| **No distributor installed** | fdroid users get nothing without ntfy, Sunup, NextPush or Conversations | Reject `subscribe` with `AbortError` (Chromium's "push service not available" shape) and toast which app to install, as `_warnNotConfigured` does |
| **Endpoint host allow-lists** | Some servers allow-list push hosts; the F-Droid blog cites Mozilla sync ([F-Droid](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)) | Sunup rides Mozilla autopush, which gives Mozilla endpoints (inference: accepted wherever Firefox is) |
| **Firebase-JS sites** | The SDK POSTs `{endpoint, auth, p256dh}` to `fcmregistrations`, and FCM then pushes to that endpoint ([requests.ts](https://raw.githubusercontent.com/firebase/firebase-js-sdk/main/packages/messaging/src/internals/requests.ts)). Firefox and Safari working implies FCM forwards to non-Google hosts; arbitrary hosts are unverified | Spike S4 |
| **FCM direct-VAPID (fmain)** | Unverified whether one FCM registration takes many sites' VAPID keys; Play policy unread | Ship UnifiedPush in both flavors first; FCM later, flavor-scoped, `check_no_gms.sh` still green on fdroid |
| **Semantics diverge** | In the baseline the site's SW never sees the payload. A "ping" payload whose SW fetches the content shows only a generic notice. `pushsubscriptionchange` does not fire in the SW (inference) | Fallback order in §10; S1 upgrade |
| **Key custody** | If the connector keeps private keys at rest outside `Keystores.credentials`, the repo's secret rule is broken | Spike S2 |
| **Cross-site correlation** | The push server sees device IP, the timing for every subscribed site, and which app servers post. That joins sites a per-site Tor circuit separates (TOR-003) | v1 refuses push for Tor and proxy routes (§11) |
| **Receiver budget** | A BroadcastReceiver must finish "under 10 seconds" ([Android broadcasts](https://developer.android.com/develop/background-work/background-tasks/broadcasts)). Expedited work has an unpublished quota ([WorkManager](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)) | Ack and hand off only; `RUN_AS_NON_EXPEDITED_WORK_REQUEST`; measure in scenario P |
| **Legacy-jar devices** | No `MULTI_PROFILE` means NOTIF-001 hides notifications, so there is no push either | Same gate; documented |
| **#1159 root cause** | Could also be the toggle off or a missing `MULTI_PROFILE` | Ask the reporter for WebView version and site settings |

## 4. Rough size (estimate, inference)

| Area | Files | Notes |
|---|---|---|
| Page script | 3 | The file, a `PageJs` value and a sample: the page-script budget exactly |
| Dart | ~6 new, ~5 touched | Engine, store, transport bridge, `ShimGroup` value, handlers, intake, `NotificationOrigin`, `OrphanStore` value, launch argument |
| Native (Kotlin) | 1-2 new, 3 touched | Receiver plugin (low hundreds of lines, guess); `EnginePlugins`, worker hand-off, manifest |
| Build and licence | 2-3 | `pubspec.yaml` or Gradle; `components.tsv` rows for the connector and Tink (Apache-2.0); possibly a Tink substitution, since the repo already ships `tink-android` |
| Tests | ~6 | Engine boundary test on the RFC 8291 Appendix A vector plus planted failures; jsdom test of the shim; PWD-005 export test and its `secret_stores_export.test.js` entry; NOTIF-015 gate re-run; scenario P extension |
| Specs | 1 replaced scenario, 7 new requirements | NOTIF-023 to NOTIF-029 (§5); a LEAK-007 row; an ARCH-006 matrix note; ECDH P-256 added to EXPORT-002 ([legal spec](../openspec/specs/legal/spec.md)) |
| Formal | 0 for the baseline | A direct post writes no model variable; the S1 upgrade adds a wake step and a `verify.sh` run |

Linux would add a Dart D-Bus connector on the existing `dbus: ^0.8.1` package (the tray precedent, [status_notifier_tray.dart](../lib/services/status_notifier_tray.dart)), with no new native code (inference).

## 5. Proposed spec change (openspec/specs/web-push-notifications/spec.md)

### Replaces the NOTIF-002 scenario "True server-driven web push is out of reach by design"

#### Scenario: Server-driven web push is delivered as a notification, not through the site's worker

**Given** a site with notifications on, on a platform with a push transport (NOTIF-025), whose own document subscribed through `PushManager.subscribe()` (NOTIF-023)
**When** the site's server sends a Web Push message to that subscription's endpoint
**Then** WebSpace decrypts it (NOTIF-026) and posts a notification for the site from its payload (NOTIF-027), whether or not the app was running (NOTIF-028)
**And** the site's service worker `push` handler does not run, because no script the app installs reaches the worker global scope, so the site's own wording is shown only when the payload carries it
**And** on a platform without a push transport, `PushManager` is not defined, and WebSpace delivers what the site's page-context JS posts plus what a background wake finds (NOTIF-014)

### Requirement: NOTIF-023 - Push API in page context

The system SHALL define `PushManager`, `PushSubscription`, `PushSubscriptionOptions`, `ServiceWorkerRegistration.prototype.pushManager` and `window.pushManager` at `DOCUMENT_START` in every frame of every site, on a platform with a push transport. `PushManager.supportedContentEncodings` SHALL be `["aes128gcm"]`. Every call SHALL be decided in Dart, which takes the requesting frame's origin from the platform (PERM-001), never from the page.

#### Scenario: The site's own document subscribes

**Given** a site with notifications on and an active service worker registration in a document the site owns
**When** the page calls `registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })`
**Then** it resolves a `PushSubscription` whose `endpoint` is the transport's, whose `getKey('p256dh')` is a 65-byte uncompressed P-256 key and `getKey('auth')` 16 bytes, and whose `toJSON()` gives both as unpadded base64url
**And** a second call with the same key resolves the same subscription, and one with a different key rejects with `InvalidStateError`

#### Scenario: A subscription that is not user-visible is refused

**Given** a site with notifications on
**When** the page calls `subscribe({ userVisibleOnly: false, ... })` or leaves it unset
**Then** the promise rejects with `NotAllowedError` and no transport registration is made

#### Scenario: Another origin's document cannot subscribe

**Given** a document the site does not own (`Standing.embedded` or `Standing.foreign`)
**When** it calls `subscribe(...)`
**Then** the promise rejects with `NotAllowedError` and no transport registration is made

#### Scenario: No distributor is installed

**Given** an Android device with no UnifiedPush distributor
**When** the site's own document calls `subscribe(...)`
**Then** the promise rejects with `AbortError`
**And** the app shows a message naming what to install, as a blocker with no data does

### Requirement: NOTIF-024 - A subscription is a device secret

Each subscription's private key, auth secret, endpoint, `applicationServerKey`, options and transport instance SHALL live in one `SecureJsonStore` on `Keystores.credentials`, keyed by `SiteId` and then by origin. It SHALL NOT appear in a site's JSON, a backup or a QR share. Its `OrphanStore` scope SHALL be `session`, and removing a record SHALL unregister it at the transport.

#### Scenario: A backup carries no push secret

**Given** a site holding a subscription
**When** settings are exported
**Then** the export contains neither the private key nor the auth secret nor the endpoint
**And** after an import, `getSubscription()` resolves `null` until the site subscribes again

#### Scenario: Incognito and archive-tier sites hold no subscription

**Given** a site that is incognito, or archive-tier (`effectiveNotificationsEnabled` false)
**When** its document calls `subscribe(...)`
**Then** the promise rejects with `NotAllowedError`, and no record or transport registration exists for it, so the app-tier state does not vary with archives (ARCH-001)

#### Scenario: Deleting a site unregisters its subscriptions

**Given** a site with a subscription
**When** the site is deleted or the orphan sweep finds its record
**Then** the record is removed and its transport registration is unregistered

### Requirement: NOTIF-025 - One transport registration per site and origin

On Android, both flavors, the transport SHALL be a UnifiedPush distributor (spec AND_3.1.0). Each (site, origin) subscription SHALL be its own registration, carrying the site's `applicationServerKey` as its VAPID key. Its instance name and description SHALL name neither the site nor its host.

#### Scenario: Two sites never share an endpoint

**Given** two sites that both subscribe
**When** their subscriptions resolve
**Then** their endpoints differ, so no application server can link the two sites by endpoint

### Requirement: NOTIF-026 - Payload decryption

The system SHALL decrypt `aes128gcm` messages as RFC 8291 and RFC 8188 specify, as a single record. It SHALL discard any of these without posting:
- a message whose final delimiter is not `0x02`;
- a message whose `keyid` is not a 65-byte point on P-256;
- a message whose `rs` is below 18;
- a truncated message.

HTTP headers that come with a message SHALL be treated as the push service's, not the site's.

#### Scenario: The RFC 8291 test vector decrypts

**Given** the RFC 8291 Appendix A keys, auth secret and message
**When** the engine decrypts it
**Then** the plaintext is "When I grow up, I want to be a watermelon."
**And** each planted corruption (bad delimiter, off-curve key, truncated body) is discarded and posts nothing

### Requirement: NOTIF-027 - A push becomes a notification

A decrypted push SHALL be posted through `NotificationService` under the `siteId` of the subscription record it arrived for, never one named in the payload, with origin `push`. The content SHALL be taken in this order:
1. a Declarative Web Push payload (`"web_push": 8030`): its `title`, `body` and `navigate`;
2. else a JSON object's `title` and `body`;
3. else the site's name and a generic body.

#### Scenario: A declarative payload is shown as the site wrote it

**Given** a push whose plaintext is `{"web_push": 8030, "notification": {"title": "T", "body": "B", "navigate": "https://site.example/inbox"}}`
**When** it is delivered
**Then** a notification titled "T" with body "B" is posted for the site
**And** tapping it opens the site at `navigate` when the site's origins own that URL, else at its home

#### Scenario: An opaque payload still notifies

**Given** a push whose plaintext is neither declarative nor JSON with a title
**When** it is delivered
**Then** a notification with the site's name and a generic body is posted, tagged so that a later post for the same site replaces it

### Requirement: NOTIF-028 - Delivery while the app is not running

The Android receiver SHALL acknowledge the message, keep only its ciphertext, and hand it to a running engine or to one-time work that starts an engine with no activity, as NOTIF-016's wake does. It SHALL NOT start a foreground service, and NOTIF-015 holds unchanged.

#### Scenario: A push wakes a killed app

**Given** the app process is not running and a site holds a subscription
**When** a push for it arrives
**Then** a notification for the site is posted within the worker's timeout
**And** no foreground service is started

### Requirement: NOTIF-029 - Push follows the site's route

A site whose traffic goes through a proxy or Tor SHALL NOT subscribe (`NotAllowedError`), and its settings SHALL say why. The push server sees the device's address and the timing of every subscribed site, outside that site's route. The distributor's connection SHALL be a row in the LEAK-007 coverage matrix, owned by the user's distributor app.

#### Scenario: A Tor site cannot subscribe

**Given** a site whose route is Tor
**When** its own document calls `subscribe(...)`
**Then** the promise rejects with `NotAllowedError` and no registration is made

### Draft, held until spike S1 passes: NOTIF-030 - The site's own push handler (Android)

**Given** a site on a `MULTI_PROFILE` device with a registered service worker
**When** a push for it is delivered
**Then** the site's service worker receives a `push` event whose `data` is the decrypted payload, and a notification it shows is posted under the site
**And** if it shows none before the wake's deadline, NOTIF-027's notification is posted

## 6. Engines: every one disables push for embedders

- **Android WebView:**
  - `// Web Notification API and the Push API are not supported (crbug.com/434712)` then `cl->AppendSwitch(switches::kDisableNotifications);` ([aw_main_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/lib/aw_main_delegate.cc)).
  - The browser side returns `NULL` from `GetPushMessagingService` ([aw_browser_context.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/browser/aw_browser_context.cc)).
  - No androidx `WebViewFeature` or `Profile` method touches push ([WebViewFeature.java](https://android.googlesource.com/platform/frameworks/support/+/refs/heads/androidx-main/webkit/webkit/src/main/java/androidx/webkit/WebViewFeature.java)).
- **WKWebView:**
  - `PushAPIEnabled ... defaultValue: false`, and only private `_pushAPIEnabled` flips it ([WKPreferencesPrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKPreferencesPrivate.h)).
  - Declarative Web Push's data-store switch is on the private `_WKWebsiteDataStoreConfiguration` ([header](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/_WKWebsiteDataStoreConfiguration.h)).
- **WPE:**
  - `ENABLE_NOTIFICATIONS` is on, but there is no web-push build option ([OptionsWPE.cmake](https://github.com/WebKit/WebKit/blob/main/Source/cmake/OptionsWPE.cmake)).
  - Flipping `PushAPIEnabled` through `WebKitFeature` would expose an interface with no backend (inference, untested).
- **Debug-only paths, not usable:** CDP `ServiceWorker.deliverPushMessage` needs remote debugging in WebView ([service_worker_handler.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/content/browser/devtools/protocol/service_worker_handler.cc)).
- **None of this is in the fork.** A grep of the pinned flutter_inappwebview fork finds no `PushManager` or `processPushMessage` (repo note).

## 7. Transports and store policy

| Transport | Carries a site's Web Push unchanged? | Platforms | Fit |
|---|---|---|---|
| UnifiedPush | Yes: RFC 8291 `aes128gcm`, ≤4096 bytes, VAPID optional, `VAPID_REQUIRED` failure where a distributor needs it ([intro](https://unifiedpush.org/developers/intro/)) | Android (AND_3.1.0), Linux (DBUS_0.3.0, `Distributor2`/`Connector2`) | fdroid and fmain; no GMS |
| Embedded FCM distributor | "Google FCM servers can handle webpush requests out of the box, but they require a VAPID authorization"; a gateway is needed only without VAPID ([kdoc](https://unifiedpush.org/kdoc/embedded_fcm_distributor/)) | Android with Play Services | fmain only; blocked from fdroid by CONT-007 ([check_no_gms.sh](../scripts/check_no_gms.sh)) |
| APNs via a WebSpace-run relay | Only through a bridge such as autopush, which keeps payloads encrypted ([autopush install](https://mozilla-services.github.io/autopush-rs/install.html)) | iOS, macOS | Needs a server, an APNs key, `aps-environment` and `remote-notification` (the last fails the NOTIF-015 gate). The archived design called a relay "incompatible with the app's privacy model" ([design.md](../openspec/changes/archive/2026-09-17-web-push-notifications/design.md)) |

**Distributor facts:**
- ntfy returns 507 without a rate visitor and 410 after four days with no subscriber ([ntfy config](https://docs.ntfy.sh/config/)).
- Sunup uses Mozilla autopush-rs and can be self-hosted ([distributors](https://unifiedpush.org/users/distributors/)).
- Conversations routes through a rewrite proxy at up.conversations.im.
- ntfy's iOS upstream relay wakes only ntfy's own app, which is signed with its APNs key (inference).

**Store policy, verified:**
- F-Droid NonFreeNet applies to apps that "depend entirely on a proprietary network service" ([Anti-Features](https://f-droid.org/docs/Anti-Features/)).
- ntfy, NextPush and autopush are free software, so a UnifiedPush-only fdroid flavor should not earn it (inference).

**Store policy, not verified:** Play policy on FCM and background starts, and App Store Review Guideline 4.5.4.

## 8. Subscription surface, crypto and keys

**What sender libraries and Firebase read:**
- `endpoint`, `getKey('p256dh')`, `getKey('auth')` and `toJSON()`.
- web-push defaults to `aes128gcm` ([web-push](https://github.com/web-push-libs/web-push)).
- Firebase compares vapidKey, endpoint, auth and p256dh on each `getToken`, and re-registers on a mismatch ([token-manager.ts](https://raw.githubusercontent.com/firebase/firebase-js-sdk/main/packages/messaging/src/internals/token-manager.ts)). Keys must therefore be stable across restarts.

**Derivation, as RFC 8291 §3.4 specifies:**
1. `ecdh_secret = ECDH(ua_private, as_public)`;
2. `PRK_key = HMAC-SHA-256(auth_secret, ecdh_secret)`;
3. `IKM` from `"WebPush: info"`;
4. then the salt, CEK and nonce stages.

([RFC 8291](https://www.rfc-editor.org/rfc/rfc8291.html))

**VAPID is not the app's to check.** The push service validates the JWT, and "MUST NOT forward the JWT or public key to the user agent" ([RFC 8292](https://www.rfc-editor.org/rfc/rfc8292.html)).

**Libraries:**

| Option | Licence | Cost |
|---|---|---|
| `pointycastle` (present) | MIT-style | No new dependency; RFC 8291 written by hand |
| UnifiedPush connector 3.3.6 + Tink 1.24.0 | Apache-2.0 ([Maven](https://central.sonatype.com/artifact/org.unifiedpush.android/connector)) | Decrypts itself; key custody is spike S2 |
| `webpush_encryption` + `webcrypto` | Apache-2.0 ([pub](https://pub.dev/packages/webpush_encryption)) | Bundles BoringSSL through FFI and needs cmake |
| CryptoKit | Platform | Apple only |

**Repo obligations:**
- a `SecureJsonStore` on `Keystores.credentials`;
- an `OrphanStore` value;
- the PWD-005 export test;
- ECDH P-256 added to EXPORT-002;
- a `components.tsv` row for each Gradle artifact.

## 9. Delivery into page or worker, and dead-process timing

| Platform | Into the site's SW | Into the page | Dead-process budget |
|---|---|---|---|
| Android | Upgrade S1 (unverified) | A targeted wake (the wake table filtered to one site) can load the page | Receiver ~10 s: the UnifiedPush connector holds a wake lock with `acquire(10_000L)`. The distributor raises the app to foreground importance for 5 s ([AND_3.1.0](https://unifiedpush.org/developers/spec/android/)). Expedited work fits "a few minutes"; the app's own worker allows 60 s warm and 120 s cold |
| iOS | No: SWs are disabled ([WebPage.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/WebPage.cpp)) | Only while live | A Notification Service Extension gets "no more than 30 seconds" ([Apple](https://developer.apple.com/documentation/usernotifications/unnotificationserviceextension/didreceive(_:withcontenthandler:))) |
| macOS direct | Yes, through private `_processPushMessage:`, if it works without a webpushd subscription (unverified) | Yes | The app must be alive (NOTIF-018 keeps it resident) |
| Linux | No public hook | Yes while running | The app must be alive |

**Timing evidence:**
- FCM's handler gets "several seconds"; the 2018 "~20 seconds" figure is outdated ([Firebase priority](https://firebase.google.com/docs/cloud-messaging/android-message-priority)).
- Tusky's UnifiedPush receiver only enqueues expedited work ([Tusky](https://github.com/tuskyapp/Tusky/blob/develop/app/src/main/java/com/keylesspalace/tusky/receiver/UnifiedPushBroadcastReceiver.kt)), the same pattern as here.
- No measured cold-start figure (engine, WebView, page and SW) exists. Measure it in scenario P.

## 10. The fallback notification mirrors Chrome's forced notice

- **Precedence:** declarative → JSON → generic (NOTIF-027).
- **Chrome:** when a handler shows nothing and the site has no budget left, Chrome shows "This site has been updated in the background." under a forced tag ([push_messaging_notification_manager.cc](https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/push_messaging/push_messaging_notification_manager.cc)).
- **WebKit:** shows an immutable declarative message without running the SW, and counts silent pushes ([WebsiteDataStore.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/WebsiteData/WebsiteDataStore.cpp)).
- **Why always post on Android:** FCM may deprioritise apps whose high-priority messages produce no user-facing notification ([Firebase](https://firebase.google.com/docs/cloud-messaging/android-message-priority)). It is the same incentive for a future fmain FCM path.
- **Where the fallback is decided:** in Dart at the intake, not in the receiver. `NotificationService` stays the one owner of posts (this departs from a receiver-side fallback in one note, §13).

## 11. Isolation and privacy

- **Proxy and Tor:**
  - The page's POST of its subscription runs on the site's route.
  - The distributor's connection belongs to another app, outside `OutboundProxy` (BUG-030's dichotomy has no third case), so it needs an argued LEAK-007 row ([ip-leakage spec](../openspec/specs/ip-leakage/spec.md) l.583).
  - The push server can link sites by device and timing, so v1 refuses Tor and proxy routes, as `WakeSkip.torDown` and `proxyUnavailable` refuse headless checks.
- **Per-site separation:**
  - one registration per (site, origin), never a shared endpoint;
  - an opaque instance name, so the distributor's registration list does not reveal which sites the user has (inference).
- **Incognito:** "nothing the site stores ... survives an app restart" ([incognito spec](../openspec/specs/incognito-mode/spec.md)). v1 gives no subscription. OneSignal notes private modes do not support Web Push ([OneSignal FAQ](https://documentation.onesignal.com/v9.0/docs/web-push-setup-faq)).
- **Archive-tier:** `effectiveNotificationsEnabled` is already forced off (ARCH-006). No registration, store entry or pref may vary with archives (ARCH-001, [archive spec](../openspec/specs/archive/spec.md) l.106-108).
- **Linux caveat:** a WPE service worker's `showNotification` goes straight to the system service and bypasses the app ("glib API needs to find their own solution to handling pageless notifications", [WebKitNotificationProvider.cpp](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/glib/WebKitNotificationProvider.cpp)). That is worth its own check against NOTIF-010 today.

## 12. Prior art: GeckoView is the model, and no WebView app polyfills push

- **GeckoView** splits the job ([WebPushDelegate](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushDelegate.html), [WebPushController](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushController.html)):
  - the engine owns `PushManager` and the SW;
  - the embedder answers `onSubscribe(scope, appServerKey)` and calls `onPushEvent(scope, data)` with "the unencrypted payload".
  - WebSpace would rebuild the embedder half and, without S1, lacks the engine half.
- **Fennec and IronFox** have shipped Web Push over UnifiedPush since July 2025 ([UnifiedPush apps](https://unifiedpush.org/users/apps/)).
- **Mozilla declined UnifiedPush upstream** (bug 1802846, WONTFIX: "there simply aren't many UnifiedPush users in the world", [Bugzilla](https://bugzilla.mozilla.org/show_bug.cgi?id=1802846)).
- **Chromium forks:** none ships a non-Google push service ([ungoogled-chromium #1900](https://github.com/ungoogled-software/ungoogled-chromium/discussions/1900)).
- **Electron:** fails with "Registration failed - push service not available" ([OneSignal SDK #98](https://github.com/OneSignal/OneSignal-Website-SDK/issues/98)).
- **Wrappers:** Median uses native OneSignal SDKs, not the Push API ([Median](https://docs.median.co/docs/onesignal)).
- **No public "PushManager WebView polyfill" project was found.** WebSpace would be early here (inference from absence).

## 13. Where the notes disagree, and how this report resolves it

| Conflict | Notes | Resolution |
|---|---|---|
| Can a push reach a site's SW on Android? | repo_integration.md: no app script runs in SW scope, and the blob wrapper cannot register SWs ([worker-shim spec](../openspec/specs/worker-shim-propagation/spec.md) l.452). sw_delivery.md: the CB-022 per-profile client likely sees the SW main script, so a shim can be prepended. engines.md: unverified | Both hold. repo_integration describes today's mechanism; sw_delivery a different, unused one, read from a Chromium comment, not the public API. **Baseline: page polyfill plus native notification. SW injection: upgrade gated on spike S1** |
| Who holds keys and decrypts | subscription_crypto §4 and sw_delivery: the connector already decrypts. repo_integration §5 and subscription_crypto §6: keys belong in `Keystores.credentials` | Prefer app-held keys (secret rules, ciphertext at rest, one decrypt owner across platforms); spike S2 decides; connector-held keys become listed debt if S2 fails |
| Which frames get the page shim | sw_delivery: top frame. repo_integration: `ShimFrames.all` | Install in all frames (the CLAUDE.md rule for site shims); Dart refuses non-own requesters |
| Where the receiver-time fallback lives | sw_delivery: show it in the receiver | Dart intake only, so `NotificationService` stays the one owner (rule 1) |
| The Apple DTS quote's thread | transports.md cites 728537 (from a search summary); engines.md read the accepted answer in 760767; prior_art.md read 728537 as an unanswered developer report | The DTS statement is credited to [760767](https://developer.apple.com/forums/thread/760767); 728537 is a developer report |
| FCM handler time | the 2018 blog says ~20 s; current docs say "several seconds" | Current docs win; design never relies on either |
| UnifiedPush D-Bus version | the brief assumed v1 | The spec is DBUS_0.3.0, `Distributor2`/`Connector2` ([D-Bus spec](https://unifiedpush.org/developers/spec/dbus/)) |

## TL;DR

- **Feasible now:**
  - Android, both flavors: `subscribe()` with VAPID, server pushes arriving with the app killed, and a native notification from the payload, over UnifiedPush.
  - Linux while the app runs, later.
  - iOS: no without a WebSpace-run APNs relay.
  - macOS: direct flavor only, through private SPI, while resident.
- **Build first:**
  - the page polyfill (`lib/js/push_manager.js`);
  - a pure `web_push_engine.dart` (ED subscribe rules, RFC 8291 on `pointycastle`, payload classification);
  - a `Keystores.credentials` store with an `OrphanStore` value;
  - a Kotlin receiver in `EnginePlugins` that hands ciphertext to the existing cold-start worker;
  - the post through `NotificationService` with `NotificationOrigin.push`.
- **Size:** about 10 new files, 1-2 Kotlin files, no new per-site field, no formal-model change. Specs: NOTIF-002's scenario replaced, NOTIF-023 to NOTIF-029, a LEAK-007 row, and ECDH P-256 in EXPORT-002.
- **Breaks or narrows:**
  - the site's SW `push` handler does not run in the baseline;
  - Tor and proxy sites, incognito and archive-tier sites get no push;
  - fdroid users need a distributor app.
- **Still open:**
  - S1, SW-script interception through CB-022;
  - S2, key custody with the UnifiedPush connector;
  - S3, expedited work against the NOTIF-015 gate;
  - S4, whether Firebase-JS sites and apodex.ai accept a UnifiedPush endpoint;
  - Play and App Store policy, and FCM's direct-VAPID path, both unverified.
