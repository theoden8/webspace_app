# WebSpace can carry Web Push without Google

## Bottom line

- **Yes on Android, both flavors, over UnifiedPush only.** No engine WebSpace embeds gives a third-party app a working Push API, so WebSpace is the push user agent:
  - a page-context `PushManager` polyfill, defined only when push can work;
  - a UnifiedPush distributor the user installs (Sunup, ntfy, NextPush, Conversations);
  - RFC 8291 decryption in Dart with keys WebSpace holds;
  - a native notification through `NotificationService`.
- **No FCM in any flavor.** Registering through FCM hands Google every site's VAPID key and the device's Android ID on every registration (§6).
- **apodex.ai (#1159) needs only the page polyfill to stop saying "not supported".** Its check is `"serviceWorker" in navigator && "PushManager" in window`. Its service worker shows `{title, body, data.url}` from the payload, which the baseline can post without running the worker (§4).
- **Whether apodex's backend accepts a non-FCM endpoint is untested** (spike S4). Its client accepts any endpoint.
- **Key custody is settled (S2 closed).** The Flutter `unifiedpush` package keeps keys in the connector's own database with the auth secret unsealed. Use the Kotlin connector with a WebSpace `KeyManager`, or implement AND_3.1.0 directly.
- **No foreground service on any API level (S3 closed).** Call `setExpedited` only when `SDK_INT >= 31`; below that, WorkManager would run the work as a foreground service, and today's NOTIF-015 gate would not notice.
- **Push creates one party that sees everything: the push service.** It holds the device IP, every subscribed site and every push's timing, joined under one device identity. Sites learn no IP from push, but two channels link a user across sites:
  - a self-hosted push host;
  - ntfy.sh's per-subscriber quota, whose precondition a live test confirmed on 2026-12-01.
- **Stores:** Google Play allowed with conditions, F-Droid allowed, App Store relevant only if an iOS relay is ever built (highest risk).
- **iOS is a no without a WebSpace-run APNs relay.** macOS (direct flavor) and Linux are partial and later.

## 1. Feasibility per platform

| Platform | Verdict | Blocking fact | Source |
|---|---|---|---|
| Android fdroid | **Yes, baseline: subscribe, delivery with the app killed, native notification. The site's own SW `push` handler: unverified upgrade (S1)** | WebView appends `--disable-notifications`, which also turns off `PushMessaging`. `PushManager`, `pushManager` and `PushEvent` are absent in every profile, so the app must be the push agent. Needs a distributor app. | [aw_main_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/lib/aw_main_delegate.cc), [runtime_features.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/content/child/runtime_features.cc), [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/) |
| Android Play (fmain) | **Same as fdroid; one code path, no flavor-scoped push code** | FCM rejected by decision (§6). The push code then contains no GMS, so `check_no_gms.sh` stays green on fdroid and could also run on fmain (inference) | [check_no_gms.sh](../scripts/check_no_gms.sh) |
| iOS | **No without a WebSpace-run APNs relay** | `PushAPIEnabled` defaults to false and only private SPI flips it. webpushd demands `com.apple.private.webkit.webpush`. Apple DTS: Web Push "will not work in apps with a `WKWebView`". SWs are disabled without the browser entitlement or App-Bound Domains. No UnifiedPush for iOS | [UnifiedWebPreferences.yaml](https://github.com/WebKit/WebKit/blob/main/Source/WTF/Scripts/Preferences/UnifiedWebPreferences.yaml), [PushClientConnection.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/webpushd/PushClientConnection.mm), [Apple forums 760767](https://developer.apple.com/forums/thread/760767), [WebPageIOS.mm](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/WebProcess/WebPage/ios/WebPageIOS.mm) |
| macOS | **Partial: direct flavor while resident; App Store as iOS** | SWs run in any macOS WKWebView. Private `_processPushMessage:` dispatches a real `PushEvent` into a data store's SW, which suits only `--flavor direct` (the CB-023 precedent). No transport without an APNs relay or a connection the app holds itself (inference) | [WKWebsiteDataStorePrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKWebsiteDataStorePrivate.h) |
| Linux (WPE) | **Partial: native notification while the app runs** | `ENABLE_WEB_PUSH_NOTIFICATIONS` is Cocoa-only. No GLib hook into a SW. UnifiedPush over D-Bus exists with KUnifiedPush as the only listed distributor; the app must be running (NOTIF-018) | [PlatformEnableCocoa.h](https://github.com/WebKit/WebKit/blob/main/Source/WTF/wtf/PlatformEnableCocoa.h), [UnifiedPush D-Bus spec](https://unifiedpush.org/developers/spec/dbus/), [distributors](https://unifiedpush.org/users/distributors/) |

## 2. Recommended design: Android over UnifiedPush, the app as push agent

### 2.1 Components

| # | Component | Role | New or reused |
|---|---|---|---|
| 1 | Page shim `push_manager.js` | Defines the Push API surface of §2.2 and forwards every call to Dart; judges nothing | New, beside `notification_polyfill.js` |
| 2 | Push offer, resolved per site | One boolean, `push offered`, decided once in `WebViewModel.sitePosture` from the conditions in §2.2; the shim is installed only when it is true | New field in a `SitePosture` group, no new `SiteField` |
| 3 | `PushTransport` witness | Whether a distributor is installed and chosen, probed at startup and on resume (`queryBroadcastReceivers` on REGISTER) | New, beside the startup witnesses |
| 4 | Push handlers | Resolve the requester from the platform frame (`requesterOf`); only `Standing.own` subscribes | New, beside `webNotification` |
| 5 | `web_push_engine.dart` (pure) | Subscribe rules (Push API ED), RFC 8291 decryption, payload classification | New engine |
| 6 | Push store | `SecureJsonStore<Map<SiteId, Map<origin, PushRecord>>>` on `Keystores.credentials`: private key, auth, endpoint, `applicationServerKey`, options, instance | New store, existing pattern |
| 7 | Android receiver plugin | WebSpace's own `MessagingReceiver` subclass and `KeyManager` on the Kotlin connector (§2.4); acks, keeps ciphertext, hands off (§2.5) | New Kotlin plugin in `EnginePlugins` |
| 8 | Push intake | "A push arrived for (site, origin)": decrypt, classify, post | New method on `BackgroundSitesController` |
| 9 | `NotificationOrigin.push` | Lets the background log tell a push post apart | New enum value |

### 2.2 What the page sees: `PushManager` exists only where it can work

**`PushManager` is defined for a site only when all of these hold** (one owner: the posture's push offer):
- the platform has a push transport (Android in v1);
- `effectiveNotificationsEnabled` is on, so archive-tier sites are excluded through the existing fold ([site_overrides.dart](../lib/services/site_overrides.dart));
- the device has `MULTI_PROFILE` (NOTIF-001 already hides notifications without it);
- a UnifiedPush distributor is installed and chosen (`PushTransport`);
- the site is not incognito;
- the site's route is direct: no Tor, no per-site proxy, no app-wide proxy;
- the site is not under Tracking Protection (proposed; a maintainer decision, §3.4).

**Otherwise the shim is not installed**, so a site keeps the engine's honest answer:
- apodex shows "Your browser does not support push notifications";
- Firebase's `isSupported()` returns false;
- OneSignal prints "environment not supported".

**The site's Notifications row says why server push is off** (a state-derived subtitle, e.g. "Server push: install a UnifiedPush distributor"). This replaces the earlier `AbortError` plus toast (inference: a site that sees no `PushManager` never calls `subscribe`, so the app cannot react at call time).

**Surface the shim must define**, each line required by a check read in source:

| Name | Required by | Source |
|---|---|---|
| `window.PushManager`, with static `supportedContentEncodings = ['aes128gcm']` | apodex `i2`: `"serviceWorker"in navigator&&"PushManager"in window`; Firebase `'PushManager' in window` | [apodex chunk](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js), [isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts) |
| `ServiceWorkerRegistration.prototype.pushManager` getter, with `subscribe`, `getSubscription`, `permissionState` | apodex calls `t.pushManager.subscribe(...)` and `e.pushManager.getSubscription()` | [apodex chunk](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js) |
| `window.PushSubscription` whose prototype owns `getKey`, `toJSON`, `unsubscribe` and an `endpoint` getter | Firebase `PushSubscription.prototype.hasOwnProperty('getKey')`; apodex reads `toJSON()` | [isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts) |
| `window.PushSubscriptionOptions` whose prototype owns `applicationServerKey` | OneSignal `supportsVapidPush` | [detect.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/shared/useragent/detect.ts) |
| An own `ServiceWorkerRegistration.prototype.showNotification`, and `Notification` | Firebase window check | Already defined by the existing polyfill ([notification_polyfill.js](../lib/js/notification_polyfill.js) l.52) |
| IndexedDB, cookies, `fetch`, `navigator.serviceWorker` | Firebase window check; apodex | WebView defaults on a `MULTI_PROFILE` device |

**Behaviour apodex depends on:**
- `subscribe()` accepts `applicationServerKey` as an `ArrayBuffer` (apodex passes `r.buffer`), a `Uint8Array` or a base64url string.
- `toJSON()` returns `{endpoint, expirationTime: null, keys: {p256dh, auth}}` as unpadded base64url, or apodex reports `subscription_failed`.
- `getSubscription()` returns the stored record across app restarts, or apodex's switch reads off and shows "enabled on another device".

([apodex chunk](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js), [Push API ED](https://w3c.github.io/push-api/))

**Left out on purpose** (inference):
- `window.pushManager`: WebKit's Declarative Web Push entry ([WebKit blog](https://webkit.org/blog/16535/meet-declarative-web-push/)). No check above reads it, and Chrome has none, so defining it would contradict the Chrome user agent the WebView sends.
- **The SW global.** Firebase's worker-side `isSwSupported()` needs `'PushManager' in self` and `'Notification' in self` ([isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts)). Only the S1 upgrade puts code in that scope. Until then, a Firebase site's `onBackgroundMessage` does not run; the baseline posts from the payload instead.

### 2.3 Data flow, subscribe to notification

1. The site's page calls `reg.pushManager.subscribe({userVisibleOnly: true, applicationServerKey})`.
2. The shim calls a new JS handler. Dart takes the frame origin from the platform, never from the page (PERM-001).
3. The engine applies the ED rules ([Push API ED](https://w3c.github.io/push-api/)):
   - `userVisibleOnly` false or unset → `NotAllowedError`;
   - a requester that is not `Standing.own` → `NotAllowedError`;
   - an existing record with a different key → `InvalidStateError`; with the same key → the existing subscription.
4. Dart generates a P-256 key pair and a 16-byte auth secret, writes them to the push store, then asks the Kotlin plugin to register one instance with the site's key as `vapid` ([AND_3.1.0](https://unifiedpush.org/developers/spec/android/)).
5. The distributor returns an endpoint. The store records it, and the page gets `{endpoint, keys: {p256dh, auth}}`.
6. The page POSTs the subscription to its own server, as ordinary page traffic on the site's own route.
7. The site's server sends a VAPID-signed `aes128gcm` POST of at most 4096 bytes to the endpoint ([UnifiedPush intro](https://unifiedpush.org/developers/intro/)).
8. The distributor delivers the bytes to WebSpace's receiver, which hands them on (§2.5).
9. Dart decrypts. A failure is discarded silently: "A `push` event is not fired for a push message that was not successfully decrypted" ([Push API ED](https://w3c.github.io/push-api/)).
10. Dart classifies the payload and posts under the record's `siteId`, never the payload's (NOTIF-010), with the site's cached icon. No URL in the payload is fetched (§3.4).
11. A tap goes through NOTIF-003. A `navigate` or `data.url` is opened only if the site's `SiteOrigins` owns it, else the site's home.

### 2.4 Key custody: WebSpace holds the keys (S2 closed)

**Who holds what, per setup:**

| Setup | Site's UA private key | Auth secret | Where | Backup exposure |
|---|---|---|---|---|
| Flutter `unifiedpush` 6.2.1 (rejected) | Connector's `DefaultKeyManager` | Connector, **unsealed base64** | SQLite `unifiedpush-connector`, `keys` table; private key AES-GCM sealed under Keystore alias `UnifiedPush` | The app manifest sets no `allowBackup` or `dataExtractionRules`, so the database likely rides Auto Backup with the auth secret readable (inference) |
| **Kotlin connector 3.3.6 + WebSpace `KeyManager` (recommended)** | WebSpace, `Keystores.credentials` | WebSpace | The connector's database keeps tokens, VAPID keys and the distributor, no key | Exclude the connector database from backup (new `dataExtractionRules`) |
| AND_3.1.0 directly (alternative) | WebSpace | WebSpace | All state in WebSpace's stores; tokens are secrets too | Nothing new |

Sources:
- [DefaultKeyManager.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/keys/DefaultKeyManager.kt#L14);
- [DBStore.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/DBStore.kt#L939);
- [WebPushKeysEntries23.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/keys/WebPushKeysEntries23.kt#L57);
- [Plugin.kt](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush_android/android/src/main/kotlin/org/unifiedpush/flutter/connector/Plugin.kt#L79);
- [AndroidManifest.xml](../android/app/src/main/AndroidManifest.xml).

**Other parties hold no decryption key:**
- The distributor and its server see only the site's VAPID public key and ciphertext (AND_3.1.0: content "MUST be an encrypted content that follows RFC8291").
- The site's VAPID private key stays on the site's server.

**Why the Flutter package cannot hold app keys:**
- `UnifiedPush.register({instance, features, messageForDistributor, vapid})` takes no key ([unifiedpush.dart](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush/lib/unifiedpush.dart#L95)).
- It receives through `PushService`, which has no `getKeyManager` hook ([PushService.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/PushService.kt)).

**How the Kotlin connector lets the app hold them:**
- `MessagingReceiver.getKeyManager(context)` is `open`, and `UnifiedPush.register(context, instance, messageForDistributor, vapid, keyManager)` is public ([MessagingReceiver.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L46), [UnifiedPush.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/UnifiedPush.kt#L202)).
- A `KeyManager` whose `decrypt` returns `null` makes the connector pass `PushMessage(message, false)`, the raw ciphertext ([MessagingReceiver.kt L209-222](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L209)).
- WebSpace's own subclass at default priority silences the library's `MessagingReceiverImpl` ([MessagingReceiverImpl.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/MessagingReceiverImpl.kt#L57)).

**Recommendation:**
- **v1: the Kotlin connector with a WebSpace `KeyManager`, called from a WebSpace plugin; not the Flutter package.**
  - Dart stays the one owner of RFC 8291 decryption (CLAUDE.md rule 1).
  - The upstream connector keeps the distributor edge cases: token rotation after `REGISTRATION_FAILED`, fallback on `TEMP_UNAVAILABLE`, re-registration on a distributor change.
  - Cost: Tink 1.24.0 comes along unused, and the connector keeps a second database of registration state.
  - `decrypted = false` is also what a failed connector decrypt looks like, so Dart treats it as "not yet decrypted".
- **Switch to AND_3.1.0 directly if the second database counts as a second owner of registration state.**
  - About a few hundred lines (inference) against the connector's 3,610 lines of Kotlin plus 701 of vendored Tink.
  - The token is the only authenticator of an incoming MESSAGE, so tokens must be unguessable and stored as secrets ([MessagingReceiver.kt L120-126](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L120)).
- **Detail left for implementation:** the `KeyManager` must answer `getPublicKeySet` when Dart is not attached (a distributor change re-registers). Either keep the public key and auth where Kotlin can read them, or ignore the connector's `pubKeys` and let Dart supply keys to the page (inference; not read in source).

### 2.5 Delivery with the app dead: no foreground service on any API level (S3 closed)

**What the receiver does, within its budget:**
- The connector holds a 10 s wake lock and sends `MESSAGE_ACK` after `onMessage` returns ([WakeLock.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/WakeLock.kt#L14)).
- The distributor "MUST raise the application to the foreground importance for 5 seconds" ([AND_3.1.0](https://unifiedpush.org/developers/spec/android/)).
- With a live engine, the receiver dispatches straight to Dart, as `NotificationRefreshDispatcher` does today.
- Otherwise it stores the ciphertext and enqueues one-time work; the worker starts an engine with no activity, as `WorkerFlutterEngine` does for NOTIF-016.

**Why expedited work is unsafe below API 31:**
- "To maintain backwards compatibility for expedited jobs, WorkManager might run a foreground service on platform versions older than Android 12" ([Define work requests](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)).
- In source, `workForeground` returns early only `if (!spec.expedited || Build.VERSION.SDK_INT >= 31)`; otherwise it awaits `getForegroundInfoAsync()` and calls `setForegroundAsync` ([WorkForegroundRunnable.kt](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/utils/WorkForegroundRunnable.kt#L31)).
- Without a `getForegroundInfo`, the same request fails at run time below 31 ([ListenableWorker.java](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/ListenableWorker.java#L254)).
- `RUN_AS_NON_EXPEDITED_WORK_REQUEST` does not help: the fallback fires only when `JobScheduler.schedule` fails, and below 31 the job is never marked expedited ([SystemJobInfoConverter.java](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/background/systemjob/SystemJobInfoConverter.java#L149), [SystemJobScheduler.java](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/background/systemjob/SystemJobScheduler.java#L229)).
- Precedent: Tusky (minSdk 24) expedites with `DROP_WORK_REQUEST` and a `ForegroundInfo`, so on Android 7 to 11 it runs push work as a foreground service ([NotificationWorker.kt](https://github.com/tuskyapp/Tusky/blob/43ae0bb4556392393a3d759ce42a93f3a003e83a/app/src/main/java/com/keylesspalace/tusky/worker/NotificationWorker.kt#L38)).
- WebSpace's minSdk is 24 (Flutter 3.44.9's `flutter.minSdkVersion`).

**Rule:**
- `setExpedited(RUN_AS_NON_EXPEDITED_WORK_REQUEST)` only when `SDK_INT >= 31`.
- A plain `OneTimeWorkRequest` with a network constraint below that. It may be deferred by Doze or standby buckets; the delay is unmeasured (open item S5).
- No worker overrides `getForegroundInfo` or calls `setForeground`.

**The NOTIF-015 gate would pass the violation** ([notification_no_foreground_service.test.js](../test/js/notification_no_foreground_service.test.js)):
- its permission check misses plain `FOREGROUND_SERVICE`, which the app already declares (l.14) for BGAUDIO-006;
- `SystemForegroundService` comes from work-runtime's merged manifest, not `android/app/src` ([work-runtime manifest](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/AndroidManifest.xml));
- the app would call `setExpedited`, never `startForeground`.

**Proposed tightening** (either lifts the rule from rung 6 to rung 5):
- assert `setExpedited(` appears only behind an `SDK_INT >= 31` guard, and no `getForegroundInfo` override exists; or, stronger,
- remove `androidx.work.impl.foreground.SystemForegroundService` with `tools:node="remove"` in the app manifest and assert that line, so any expedited request below 31 fails instead of showing a service (inference: nothing in the app uses `setForeground` today).

### 2.6 Where each piece lives

| Piece | Path |
|---|---|
| Page script, its `PageJs` value, its sample | `lib/js/push_manager.js` (new); [lib/services/page_js.dart](../lib/services/page_js.dart); `test/js/helpers/page_js_samples.js` |
| Shim group and install | `ShimGroup.pushManager(frames: ShimFrames.all)` in [lib/settings/shim_group.dart](../lib/settings/shim_group.dart); built in [lib/services/page_scripts.dart](../lib/services/page_scripts.dart) from the posture's push offer |
| Push offer | A field in a [SitePosture](../lib/services/site_posture.dart) group, resolved in [lib/web_view_model.dart](../lib/web_view_model.dart) `sitePosture`; Tracking Protection rule in [lib/services/site_overrides.dart](../lib/services/site_overrides.dart) |
| JS handlers | [lib/services/page_handlers.dart](../lib/services/page_handlers.dart), beside `webNotification` (l.511) and `_mayNotify` (l.110) |
| Engine | `lib/services/web_push_engine.dart` (new, no Flutter import) |
| Store and sweep | `lib/services/web_push_store.dart` (new) on [keystore.dart](../lib/services/keystore.dart); `OrphanStore.pushSubscriptions` (scope `session`) in [orphan_sweep_engine.dart](../lib/services/orphan_sweep_engine.dart) |
| Transport bridge and witness | `lib/services/push_transport.dart` (new): method channel to the Kotlin plugin, `PushTransport` probe |
| Intake and post | [background_sites_controller.dart](../lib/controllers/background_sites_controller.dart); [notification_service.dart](../lib/services/notification_service.dart) (`NotificationOrigin`) |
| Android | New `PushReceiverPlugin.kt` (plugin, `MessagingReceiver` subclass, `KeyManager`) registered in [EnginePlugins.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/EnginePlugins.kt); hand-off through [NotificationRefreshWorker.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/NotificationRefreshWorker.kt) and [WorkerFlutterEngine.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/WorkerFlutterEngine.kt); launch argument in [launch_context.dart](../lib/services/launch_context.dart); receiver and `dataExtractionRules` in [AndroidManifest.xml](../android/app/src/main/AndroidManifest.xml) |
| Gate | [test/js/notification_no_foreground_service.test.js](../test/js/notification_no_foreground_service.test.js) (§2.5) |
| Licence rows | [components.tsv](../openspec/specs/legal/components.tsv), [maven_licences.tsv](../openspec/specs/legal/maven_licences.tsv): connector 3.3.6 and Tink 1.24.0, both Apache-2.0 ([Maven](https://central.sonatype.com/artifact/org.unifiedpush.android/connector)) |

### 2.7 What it reuses

- **Per-site switch:** `notificationsEnabled` and its archive fold. No new `SiteField`, so the per-site field budget is untouched.
- **Origin judgement:** `requesterOf` / `Standing` ([site_origins.dart](../lib/services/site_origins.dart)).
- **The post:** `NotificationService.show`, its tag semantics (NOTIF-009) and tap routing (NOTIF-003).
- **Dead-process start:** `WorkerFlutterEngine` (`--background-wake`), `EnginePlugins`, `AppLog`, and `SiteEventInbox`/`Guarded` for receiver-thread state (BUG-007).
- **Crypto:** `pointycastle` 3.9.1, already a dependency, has secp256r1 ECDH, HKDF and GCM. `cryptography` 2.9.0 cannot do P-256 ECDH in pure Dart.
- **Tests:** NOTIF-012 scenario P's server-held fixture, the lifecycle tier, the PWD-005 export gate.
- **Formal model:** a direct post writes no model variable (`loaded`, `headless`, `fore`), so the baseline needs no step table and no `activation.tla` change.

### 2.8 Upgrade, unverified: the site's own `push` handler on Android (spike S1)

**Mechanism:**
- Chromium routes frameless requests to the profile's service-worker IO client: `if (frame_tree_node_id.is_null()) return browser_context_handle->GetServiceWorkerIoThreadClient()` ([aw_proxying_url_loader_factory.cc](https://chromium.googlesource.com/chromium/src/+/main/android_webview/browser/network_service/aw_proxying_url_loader_factory.cc)).
- So the CB-022 per-profile client ([ServiceWorkerBlockers.kt](../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/ServiceWorkerBlockers.kt)) probably sees the SW main script and could return `shim + original` (inference).

**What the SW shim would do:**
- define `PushManager` and `Notification` on `self`, which Firebase's `isSwSupported()` needs;
- dispatch an `ExtendableEvent('push')` with its own `waitUntil` (the real one throws on untrusted events, [W3C SW §4.4.1](https://w3c.github.io/ServiceWorker/)) and a `PushMessageData`-like `data`;
- replace `showNotification`, absent in WebView SWs ([MDN BCD](https://github.com/mdn/browser-compat-data/blob/main/api/ServiceWorkerRegistration.json)).

**Costs:**
- the app re-fetches the script with the site's cookies, `OutboundProxy.ofSite`, User-Agent and headers;
- the shim must be byte-stable per app version, or every 24 h update check reinstalls the SW;
- the wake gains a step, so `formal/verify.sh` must run;
- **privacy:** the site's handler may fetch, which tells the site the device is online at a second it chose (§3.2).

**S1 asks, on a `MULTI_PROFILE` device:**
1. Does `shouldInterceptRequest` fire for the main script on register and on `registration.update()`?
2. Is the `Service-Worker: script` header visible?
3. Does a replaced response register with a JS MIME type and `Service-Worker-Allowed`?
4. Does the overridden `waitUntil` hold the worker?
5. What is the cold timing in scenario P?

## 3. IP and cross-site identity exposure

### 3.1 What the specs promise, and what they concede

- **Metadata stays visible to the push service.** "the push service is still exposed to the metadata of messages ... This includes the timing, frequency, and size of messages." The only named mitigation is padding ([Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)).
- **The endpoint may expose nothing to anyone else.** It "MUST NOT expose information about the user to be derived by actors other than the push service, such as the user's device, identity or location" ([Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)).
- **No reuse.** A deactivated endpoint "MUST NOT be reused", to prevent "a persistent identifier that the user cannot remove" ([Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)).
- **Uncorrelatable URIs, with two concessions.** "It MUST NOT be possible to correlate any two push resource URIs based solely on their contents" ([RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2)). The concessions:
  - "A push URI necessarily identifies a push service or a single server instance", acceptable when "the resulting anonymity set ... is sufficiently large";
  - "traffic analysis could be used to correlate subscriptions."
- **Sites may share subscriptions.** "The application server is able to share the details necessary to use a push subscription with a third party at its own discretion" ([Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)).
- **VAPID names the site to the push service.** "The public key of the application server serves as a stable identifier for the server", and it is sent at subscribe time ([RFC 8292 §4.1, §5](https://www.rfc-editor.org/rfc/rfc8292)).

### 3.2 Who learns what, and how granular

The "push service" is the distributor's server: ntfy.sh or another ntfy, Mozilla autopush via Sunup, a NextPush Nextcloud, up.conversations.im.

| Party | Device IP | Which sites | Cross-site linkage | Online state | Timing |
|---|---|---|---|---|---|
| **Site's app server** | **None from push.** Baseline makes no request at delivery; a tap loads the site on its own route. S1 upgrade: the site's SW fetch reveals the IP (as any page load) | Itself | **Endpoint host:** none on a shared public host; deterministic on a self-hosted one. **ntfy quota:** same subscriber visitor key (IPv4 /32, IPv6 /64, or ntfy account) across sites (§3.3) | **ntfy:** 507 if no subscriber active for about a day, 410 after 4 days (day granularity). **autopush:** 201 for delivered, stored and dropped alike. **NextPush:** TTL raised to ≥10 s. **S1 upgrade:** to the second, when its SW fetches | Its own sends only |
| **Push service** | **Full IP, continuously**, over the distributor's persistent connection | **All:** VAPID `k` at subscribe and on every push; `sub` contact; sender IPs | **Full join** under one device identity: UAID (autopush), subscriber IP or account (ntfy), Nextcloud user (NextPush) | Continuously | Every push: size, urgency, TTL, `Topic` |
| **Third-party push SDK vendor** (OneSignal; Firebase as vendor) | As a site | **Every customer site** where the user subscribed | Self-hosted host: deterministic across customers. ntfy quota oracle: **no collusion needed**, the vendor sends for all customers | As a site | All customers' sends |
| **Distributor app on the device** | Is the device | All registrations, one per (site, origin), each with the site's VAPID key | Full; instance names are opaque, so its UI does not name sites (inference) | n/a | Every push, ciphertext only |
| **Network observer near the device** | Yes | Push host only (TLS SNI) | One connection carries every site | Connection up or down | Arrival times, correlatable with a site's sends |
| **Network observer near the site** | Site's server only | The push host it posts to | Self-hosted endpoint host visible by SNI | No | Send times |
| **Google** | Not from WebSpace's push path (no FCM) | **Only indirectly:** (a) a Play-flavor ntfy on ntfy.sh relays each push's topic, time and ciphertext through Firebase; (b) a Firebase-backed site sends its endpoint and keys to `fcmregistrations.googleapis.com` | (a) per device via Play Services; (b) per customer site | (a) via Play Services | (a) every push on ntfy.sh |

Sources:
- autopush: [webpush.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autoendpoint/src/routers/webpush.rs), [endpoint.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs), [architecture](https://mozilla-services.github.io/autopush-rs/architecture.html);
- ntfy: [server.go L1128-1139](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L1128-L1139), [server_rate_visitor.go](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_rate_visitor.go#L14-L37), [config.md](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/config.md), [phone.md](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/subscribe/phone.md#L107-L108), [server_firebase.go](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_firebase.go);
- NextPush: [UnifiedPushProviderController.php](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Controller/UnifiedPushProviderController.php), [Utils.php](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Utils.php);
- Firebase: [requests.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/internals/requests.ts).

**Reading the table** (inference unless cited):
- **IP:** only the push service (and anyone on the device's link) gets it from push. A site gets it only from a request the app makes because of a push, and the baseline makes none.
- **Online state:** the baseline leaks less than WebSpace does today. NOTIF-016's periodic wake already loads every notification site, which tells each site the device's IP and that it is online, at 15-minute granularity.
- **Linkage on a shared host:** endpoint bytes do not link. ntfy `up` topics are 14 characters, `up` plus 12 assumed random per registration; autopush endpoints are Fernet ciphertexts of `uaid ‖ chid ‖ sha256(vapid)`; NextPush tokens are 20 random bytes ([server.go L182-183](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L182-L183), [endpoint.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs), [Utils.php](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Utils.php)).
- **Linkage on a self-hosted host:** a one-user host has an anonymity set of one. Every site and every SDK vendor that sees the endpoint links the user, and the host may name them (a personal domain, a home IP).
- **Tor and proxy sites, if push were allowed:** the push service would join the real device IP with a site the user only ever reached over Tor, which is the join TOR-003's per-site circuits exist to deny. The device-side observer could time a site's sends against arrivals. Hence the refusal in §3.4.
- **Fingerprinting:** the endpoint host is readable by the page. A Chrome UA with an `ntfy.sh/up…` or Mozilla `wpush/v2` endpoint marks a UnifiedPush user; a self-hosted host is near-unique.

### 3.3 Live test, ntfy.sh, 2026-12-01: the quota oracle's precondition holds

The coordinator ran `curl` against [ntfy.sh](https://ntfy.sh/) with throwaway random topics.

| Step | Response |
|---|---|
| POST to an `up*` topic with no streaming subscriber | HTTP 507 `{"code":50701,"error":"cannot publish to UnifiedPush topic without previously active subscriber"}` |
| Same, right after a `?poll=1` request | Still 507: a poll does not count as a subscriber |
| POST with a streaming subscriber open | Charged to the subscriber's IP: HTTP 429 "daily message quota reached", because the test machine's shared egress IP was already over quota |
| Every response | `access-control-allow-origin: *` |

**What this confirms:**
- **ntfy.sh runs subscriber-based rate limiting for `up*` topics**, which the code makes opt-in (`visitor-subscriber-rate-limiting`, default `false`; [config.md](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/config.md)).
- **The cross-site oracle's precondition therefore holds on ntfy.sh.** Every `up*` topic a subscriber's stream opens gets that subscriber as its rate visitor (`SetRateVisitor(t.ID, v.MaybeUserID(), v.MaskedIP())`, [server.go L1992-2040](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L1992-L2040)). All of one device's sites draw on one daily bucket.

**What follows** (inference):
- **The attack.** Two sites, or one SDK vendor serving many, push in turn and watch for a 429 after the other's burst. That confirms two endpoints share a subscriber.
- **Granularity:** the visitor key, an IPv4 /32, an IPv6 /64 or an ntfy account. That is one device or household on IPv6, and a whole NAT or CGNAT pool on shared IPv4.
- **The exact counter is not confirmed on ntfy.sh.** ntfy master writes rate-limit headers with the remaining count ([server_middleware.go L73-85](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_middleware.go#L73-L85)); the test did not report them, so ntfy.sh may give only the 429 (open item S6).
- **CORS `*` puts the oracle in any browser page.** A script on any origin can POST to an endpoint it knows and read the status, so no server is needed.
- **Reliability cost.** Everyone behind one egress IPv4 shares the daily quota. Pushes to every site fail with 429 once it is spent, as on the test machine.
- **A subscriber must stream.** A distributor that only polls ntfy.sh gets 507 for every site's push. Whether the Play-flavor ntfy app, which uses Firebase for ntfy.sh, keeps a stream open is unverified.

### 3.4 Mitigations the design adopts

| Mitigation | Against | Basis |
|---|---|---|
| **One registration per (site, origin); a fresh one on every unsubscribe and subscribe, on site reset and delete; never a shared endpoint** | Endpoint linkage across sites and over time | Push API no-reuse rule; Chromium mints a fresh `wp:<origin>#<UUID>-V2` per subscription ([app_identifier.cc](https://chromium.googlesource.com/chromium/src/+/main/components/push_messaging/app_identifier.cc)) |
| **Opaque instance name and description** toward the distributor | The distributor's registration list naming sites | Inference |
| **Prefer a shared public push host.** The site's push row shows the endpoint host and warns when it is not a large public service. The install message names Sunup first | Self-hosted host linkage. A Mozilla autopush endpoint also passes every allow-list found (§4) | [RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2) anonymity-set clause |
| **No request at delivery.** Post from the payload with the site's cached icon; ignore payload `icon`, `image` and `badge` URLs in v1; any later fetch rides `OutboundProxy.ofSite` or is refused | An IP and online oracle: a site names an icon on its server, pushes, and reads its log | privacy_exposure §7 (inference) |
| **No `PushManager` for Tor- or proxy-routed sites** | The push service joining the real IP with a Tor-only site | Tor Browser disables all `dom.push` prefs ([tor-bugs #18801](https://archive.torproject.org/websites/lists.torproject.org/pipermail/tor-bugs/2016-April/098116.html)) |
| **No `PushManager` for incognito and archive-tier sites** | A persistent identifier surviving incognito (incognito-mode spec); app-tier state varying with archives (ARCH-001) | Firefox disabled notifications in private browsing after CVE-2023-4580 ([Bugzilla 1843046](https://bugzilla.mozilla.org/show_bug.cgi?id=1843046)) |
| **Proposed: no `PushManager` under Tracking Protection** | The endpoint host contradicting the engine identity TP spoofs | Inference; a maintainer decision |

**What remains exposed, by design:**
- the push service's full view, which the user picks by picking a distributor;
- ntfy.sh's quota oracle, which WebSpace cannot close. Sunup's status codes give none, but autopush's rate limiting was not read;
- payload size, which only the site can pad.

## 4. Which sites accept a non-Google endpoint, apodex.ai first

### apodex.ai

- **No push vendor.** All 31 page chunks and the HTML were grepped for `firebase`, `onesignal` and `fcm`, with no real hit, and `/firebase-messaging-sw.js` returns 404 ([firebase-messaging-sw.js](https://www.apodex.ai/firebase-messaging-sw.js)).
- **Flow:** it registers `/sw.js`, fetches its VAPID key from `/user/vapid-public-key`, subscribes, and POSTs `{endpoint, keys: {p256dh, auth}, browser}` to `https://auth.apodex.ai/api/user/push-subscription` ([chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js), [chunk 2n5iapopcy8cy.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/2n5iapopcy8cy.js)).
- **The client validates no host:** it rejects only a missing `endpoint`, `p256dh` or `auth`.
- **`browser` is UA-derived,** so a WebView sends `"chrome"`. Whether the backend routes on it (for example by assuming FCM) is invisible client-side.
- **Its SW posts from the payload and fetches nothing:** `const { title = "Apodex", body, data } = payload`, then `showNotification(title, {body, icon, badge, data})`, and a click opens `data.url` ([sw.js](https://www.apodex.ai/sw.js)).
- **Verdict (inference):** the baseline (polyfill plus native post from `{title, body, data.url}`) gives apodex users working push without S1, provided apodex's backend sends to the stored endpoint. That is spike S4; testing it needs an account, and none was created.

### Other stacks

| Stack | Mozilla autopush (Sunup) | ntfy.sh | Self-hosted | Source |
|---|---|---|---|---|
| apodex.ai (own backend) | Client accepts | Client accepts | Client accepts | [chunk](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js) |
| Mastodon | Yes | Yes | Yes (URL check only) | [push_subscription.rb](https://github.com/mastodon/mastodon/blob/main/app/models/web/push_subscription.rb) |
| Matrix Sygnal webpush | Yes unless `allowed_endpoints` set | Same | Same | [webpushpushkin.py](https://github.com/matrix-org/sygnal/blob/main/sygnal/webpushpushkin.py) |
| Node `web-push`, `pywebpush` | Yes | Yes | Yes | [web-push-lib.js](https://github.com/web-push-libs/web-push/blob/master/src/web-push-lib.js), [pywebpush](https://github.com/web-push-libs/pywebpush/blob/main/pywebpush/__init__.py) |
| Discourse | Trusted | Untrusted: 2 per user, serialised, dropped after 2 failures | Untrusted | [site_settings.yml](https://github.com/discourse/discourse/blob/main/config/site_settings.yml) |
| ntfy web app (as sender) | Yes (listed) | **No** | No | [server_webpush.go](https://github.com/binwiederhier/ntfy/blob/main/server/server_webpush.go) |
| Mozilla Accounts / Sync | Only `*.services.mozilla.com` | No | No | [fxa config](https://github.com/mozilla/fxa/blob/main/packages/fxa-auth-server/config/index.ts) |
| Firebase (FCM) | Likely: Firebase supports Firefox (inference) | Unknown | Unknown | [Firebase web get-started](https://firebase.google.com/docs/cloud-messaging/web/get-started) |
| OneSignal | Client sends any endpoint, recorded as `ChromePush` from the UA; server unknown | Unknown | Unknown | [FuturePushSubscriptionRecord.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/page/userModel/FuturePushSubscriptionRecord.ts) |

**Firebase sites in the baseline** (inference):
- the page polyfill passes `isWindowSupported()`, so `getToken` subscribes and sends the endpoint to FCM;
- if FCM forwards to the UnifiedPush host, WebSpace posts from the payload;
- the site's `onBackgroundMessage` does not run until S1 provides the SW-side surface;
- Firebase's wire payload shape was not read, so NOTIF-027 also reads a nested `notification.title`/`body` (unverified).

## 5. Store policy: verdicts and conditions

Policy text fetched 2026-12-01.

| Store | Verdict | Hard blocker found |
|---|---|---|
| Google Play (fmain) | **Allowed with conditions** (inference) | None |
| F-Droid (fdroid) | **Allowed** | Any Firebase or Play Services library in the flavor, which this design has none of |
| Apple App Store | **Allowed with conditions, highest risk; applies only if an iOS or Mac App Store relay is built** | None in text; 4.2 is a practical risk |

### Google Play checklist

- [ ] **Webview spam.** The listing and screenshots present a user-configured multi-site browser, not a wrapper of one named site. Play forbids apps whose "primary purpose is to ... provide a webview of a website without permission" ([Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)).
- [ ] **Each subscription is user-initiated:** the site's own permission request plus the per-site Notifications switch, so it is not "unsolicited messages" ([Spam](https://support.google.com/googleplay/android-developer/answer/9899034?hl=en)).
- [ ] **Data safety form** ([Data safety](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)):
  - payloads are end to end encrypted, "unreadable by you or anyone other than the sender and recipient", so they need no disclosure;
  - the endpoint sent to a site is a transfer "based on a specific user-initiated action", so likely not "sharing" (inference);
  - with no FCM and no WebSpace server, no new collected data type is expected (inference).
- [ ] **Privacy policy** names the user's distributor as the push transport and says endpoints go to the sites the user subscribes to. The User Data policy page was not read.
- [ ] **No foreground service:** the FGS declaration ([FGS requirements](https://support.google.com/googleplay/android-developer/answer/13392821?hl=en)) then stays as today; enforced by `setExpedited` only on API ≥ 31 (§2.5).
- [ ] **No power-management bypass:** Play prohibits apps that "attempt to bypass system power management" ([Device and Network Abuse](https://support.google.com/googleplay/android-developer/answer/9888379?hl=en)).
- [ ] **`POST_NOTIFICATIONS`:** asked in context when the user turns a site's notifications on. No declaration form was found.
- **Precedent:** ntfy, a UnifiedPush distributor, ships on Play ([ntfy docs](https://docs.ntfy.sh/subscribe/phone)).

### F-Droid checklist

- [ ] **No Firebase or Play Services:** "proprietary tracking or advertising libraries and analytics tools such as Google Play Services and Firebase" are forbidden ([Inclusion Policy](https://f-droid.org/docs/Inclusion_Policy/)). `check_no_gms.sh` already gates the fdroid APK.
- [ ] **No NonFreeNet.** It is for apps that "depend entirely on a proprietary network service" ([Anti-Features](https://f-droid.org/docs/Anti-Features/)). The user picks the distributor, and ntfy and autopush are free software.
- [ ] **No on-by-default project server that reports anything** (Tracking label). A suggested hosted default stays changeable (Tethered Network Services exemption).
- **Precedent:** no anti-feature for Tusky ([F-Droid: Tusky](https://f-droid.org/en/packages/com.keylesspalace.tusky/)) or Sunup ([F-Droid: Sunup](https://f-droid.org/en/packages/org.unifiedpush.distributor.sunup/)). Element's NonFreeNet is for its integration manager, not push ([F-Droid: Element](https://f-droid.org/en/packages/im.vector.app/)).

### App Store checklist (only if a relay is built)

All quotes from the [App Store Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) unless noted.

- [ ] **4.5.4:** push "must not be required for the app to function". Promotional pushes need in-app opt-in "via consent language displayed in your app's UI" and an opt-out, so: a per-site switch.
- [ ] **4.5.4, sensitive information:** review notes state that payloads are end to end encrypted to the NSE and that the relay keeps none.
- [ ] **5.1.1(i):** a privacy policy describing what the relay stores (APNs token, endpoint-to-token mapping), its retention, and how to delete a subscription.
- [ ] **5.1.2(i):** "obtain explicit permission" before sending an endpoint to a site, by asking per site when the site asks.
- [ ] **Nutrition label** ([App Privacy Details](https://developer.apple.com/app-store/app-privacy-details/)): Device ID collected for App Functionality, since the relay retains the token for the life of a subscription.
- [ ] **4.2 and 4.2.2:** review notes pre-empt "repackaged website" and "content aggregators" with the per-site isolation, proxies and blockers.
- [ ] **5.2.2:** state that WebSpace hosts no fixed third-party content.
- **Not read:** guidelines 4.7.1 to 4.7.5, and the Developer Program License Agreement's APNs terms.
- **Precedent:** none found. Firefox iOS relays only Mozilla's own services through autopush and APNs ([firefox-ios wiki](https://github.com/mozilla-mobile/firefox-ios/wiki/Notification-Service-and-Push)).

## 6. Why FCM is out

- **Google would see every site's VAPID key.** The UnifiedPush embedded FCM distributor registers each site with `sender`, `subscription` and `X-subscription` set to the VAPID key and subtype `wp:<channelId>` ([C2mRequests.kt L76-98](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/src/commit/2fe24cc532047a96003ace4b3c7446278c0bc508/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/c2m/C2mRequests.kt#L76)).
- **Google would tie them all to the device.** GMS registration authenticates with `Authorization: AidLogin <androidId>:<securityToken>` and a `device` field holding the Android ID ([microG RegisterRequest.java](https://github.com/microg/GmsCore/blob/f686900c68aa84d1605b52304f6615f3593c6f50/play-services-core/src/main/java/org/microg/gms/gcm/RegisterRequest.java#L71)).
- **It would split the flavors.** The library "cannot be included on app stores like F-Droid" ([embedded FCM distributor](https://unifiedpush.org/kdoc/embedded_fcm_distributor/)).
- **What WebSpace gives up** (inference):
  - `fcm.googleapis.com` endpoints, which every allow-list accepts and which match a Chrome UA;
  - delivery without a separate distributor app.
- **Precedent for the trade:** Brave ships push off by default behind "Use Google services for push messaging" ([Brave community](https://community.brave.app/t/setting-use-google-services-for-push-messaging-is-disabled-by-default-and-push-messaging-doesnt-work/98022)).

## 7. Open risks

| Risk | Why it matters | Mitigation |
|---|---|---|
| **No distributor installed** | fdroid and Play users get no push without Sunup, ntfy, NextPush or Conversations | `PushManager` stays undefined; the site's row says what to install, Sunup first |
| **Endpoint allow-lists** | ntfy's web app and Mozilla Sync refuse ntfy endpoints; Discourse throttles them (§4) | Recommend Sunup (Mozilla autopush endpoints pass every allow-list found) |
| **apodex backend, Firebase and OneSignal servers** | Their acceptance of a non-FCM endpoint is unverified | Spike S4 |
| **ntfy.sh quota** | Confirmed shared per subscriber IP: a cross-site oracle, and 429s for everyone behind one IPv4 | Show the host; recommend Sunup; document |
| **Delivery delay below API 31** | Plain work may wait for Doze or standby buckets | Measure (S5); the live-engine path is immediate |
| **Semantics diverge in the baseline** | The site's SW never sees the payload. A "ping" payload whose SW fetches content shows only a generic notice. `pushsubscriptionchange` does not fire (inference) | Payload precedence in NOTIF-027; S1 upgrade |
| **Connector database** | Holds registration tokens beside WebSpace's store; likely in Auto Backup today | `dataExtractionRules` excluding it; AND_3.1.0 directly if judged a second owner |
| **Receiver budget** | A receiver must finish "under 10 seconds" ([Android broadcasts](https://developer.android.com/develop/background-work/background-tasks/broadcasts)) | Ack and hand off only |
| **Fingerprint** | A Chrome UA with a non-FCM endpoint marks a UnifiedPush user | Hidden under Tracking Protection (proposed) |
| **NOTIF-015 drift** | The gate misses WorkManager's foreground service | Tighten the gate (§2.5) |
| **Legacy-jar devices** | No `MULTI_PROFILE` means no notifications (NOTIF-001), so no push | Same gate, documented |
| **#1159 root cause** | Could also be the toggle off or a missing `MULTI_PROFILE` | Ask the reporter for WebView version and site settings |

## 8. Open items

| Id | Question | Status |
|---|---|---|
| S1 | Does the CB-022 per-profile client see and replace the SW main script, so the site's own `push` handler and Firebase's SW check run? | **Open** (§2.8) |
| S2 | Can the app hold the keys? | **Closed:** yes with the Kotlin connector and a `KeyManager`, no with the Flutter package (§2.4) |
| S3 | Does expedited work below API 31 start a foreground service? | **Closed:** yes; expedite only on API ≥ 31 (§2.5) |
| S4 | Do apodex.ai's backend, FCM (for Firebase sites) and OneSignal's server deliver to a Sunup or ntfy endpoint? | **Open:** needs an apodex account, a Firebase project, a OneSignal app |
| S5 | Cold delivery time: engine start in scenario P, and plain-work delay on API 24 to 30 under Doze | **Open:** measure |
| S6 | Does ntfy.sh send the rate-limit headers (an exact counter) or only 429? | **Open:** a curl with a streaming subscriber from a fresh IP |
| S7 | AND_3.1.0 receiver rules (export flags, permission), read only through a summary; `getPublicKeySet` with Dart detached | **Open:** read the spec page and connector before implementing |
| Policy | Play User Data policy; Apple 4.7.1 to 4.7.5 and the APNs licence terms (relay only) | **Not read** |
| Retention | ntfy.sh and Mozilla autopush IP logging and retention; autopush and Sunup rate limiting | **Not read** |
| Linux | `unifiedpush_linux` raw delivery; WPE SW `showNotification` bypassing the app (a NOTIF-010 check worth running today) | **Open** |
| Follow-up | Skip NOTIF-016's periodic wake for a site holding a live subscription, which would cut its online-state exposure (inference) | **Idea** |

## 9. Rough size (estimate, inference)

| Area | Files | Notes |
|---|---|---|
| Page script | 3 | The file, a `PageJs` value and a sample: the page-script budget exactly |
| Dart | ~7 new, ~6 touched | Engine, store, transport bridge and witness, `ShimGroup` value, push offer in the posture, handlers, intake, `NotificationOrigin`, `OrphanStore` value, launch argument |
| Native (Kotlin) | 1-2 new, 3 touched | Plugin with `MessagingReceiver` subclass and `KeyManager` (low hundreds of lines, guess); `EnginePlugins`, worker hand-off, manifest (receiver, `dataExtractionRules`) |
| Build and licence | 2-3 | Gradle dependency on connector 3.3.6; `components.tsv` and `maven_licences.tsv` rows for it and Tink |
| Tests | ~7 | Engine boundary test on the RFC 8291 Appendix A vector plus planted corruptions; jsdom test running apodex's `i2`, Firebase's `isWindowSupported` and OneSignal's `supportsVapidPush` against the shim; a presence test over each condition in §2.2; PWD-005 export test and its `secret_stores_export.test.js` entry; NOTIF-015 gate tightening; scenario P extension |
| Specs | 1 replaced scenario, 7 requirements, 1 draft | NOTIF-023 to NOTIF-029 (§10); a LEAK-007 row; an ARCH-006 note; ECDH P-256 in EXPORT-002 |
| Formal | 0 for the baseline | The S1 upgrade adds a wake step and a `verify.sh` run |

Linux would add a Dart D-Bus connector on the existing `dbus: ^0.8.1` package, as the tray does ([status_notifier_tray.dart](../lib/services/status_notifier_tray.dart)), with no new native code (inference).

## 10. Proposed spec change (openspec/specs/web-push-notifications/spec.md)

### Replaces the NOTIF-002 scenario "True server-driven web push is out of reach by design"

#### Scenario: Server-driven web push is delivered as a notification, not through the site's worker

**Given** a site whose push offer holds (NOTIF-023), whose own document subscribed through `PushManager.subscribe()`
**When** the site's server sends a Web Push message to that subscription's endpoint
**Then** WebSpace decrypts it (NOTIF-026) and posts a notification for the site from its payload (NOTIF-027), whether or not the app was running (NOTIF-028)
**And** the site's service worker `push` handler does not run, because no script the app installs reaches the worker global scope
**And** for a site whose push offer does not hold, `PushManager` is not defined, and WebSpace delivers what the page-context JS posts plus what a background wake finds (NOTIF-014)

### Requirement: NOTIF-023 - Push API in page context, only where it can work

The system SHALL install the Push API surface at `DOCUMENT_START` in every frame of a site only when its push offer holds:
- the platform has a push transport, and the device a chosen distributor;
- `effectiveNotificationsEnabled` is on;
- the site is not incognito;
- the site's route is direct;
- the site is not under Tracking Protection.

The surface is:
- `PushManager` with `supportedContentEncodings` `["aes128gcm"]`;
- `ServiceWorkerRegistration.prototype.pushManager`;
- `PushSubscription` whose prototype owns `getKey`, `toJSON` and `unsubscribe`;
- `PushSubscriptionOptions` whose prototype owns `applicationServerKey`.

Every call SHALL be decided in Dart, which takes the requesting frame's origin from the platform (PERM-001).

#### Scenario: Feature checks pass where push works

**Given** a site whose push offer holds
**When** apodex.ai's check, Firebase's `isWindowSupported()` and OneSignal's `supportsVapidPush()` run in its page
**Then** each reports push as supported

#### Scenario: The site keeps "not supported" where push cannot work

**Given** a site that is incognito, archive-tier, routed through Tor or a proxy, under Tracking Protection, or on a device with no distributor
**When** its page tests `"PushManager" in window`
**Then** the test is false
**And** the site's Notifications row says why server push is off

#### Scenario: The site's own document subscribes

**Given** a site whose push offer holds, with an active service worker registration in a document the site owns
**When** the page calls `registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey })` with the key as an `ArrayBuffer`, `Uint8Array` or base64url string
**Then** it resolves a `PushSubscription` whose `getKey('p256dh')` is a 65-byte uncompressed P-256 key, `getKey('auth')` 16 bytes, and whose `toJSON()` gives `{endpoint, expirationTime: null, keys: {p256dh, auth}}` as unpadded base64url
**And** `getSubscription()` resolves the same subscription after an app restart
**And** a call with a different key rejects with `InvalidStateError`

#### Scenario: A subscription that is not user-visible is refused

**Given** a site whose push offer holds
**When** the page calls `subscribe({ userVisibleOnly: false, ... })` or leaves it unset
**Then** the promise rejects with `NotAllowedError` and no registration is made

#### Scenario: Another origin's document cannot subscribe

**Given** a document the site does not own (`Standing.embedded` or `Standing.foreign`)
**When** it calls `subscribe(...)`
**Then** the promise rejects with `NotAllowedError` and no registration is made

### Requirement: NOTIF-024 - The app holds every subscription key

Each subscription SHALL live in one `SecureJsonStore` on `Keystores.credentials`, keyed by `SiteId` and then by origin: private key, auth secret, endpoint, `applicationServerKey`, options and transport instance. Further:
- no other component SHALL hold the private key or the auth secret; the transport library SHALL receive ciphertext only;
- a subscription SHALL NOT appear in a site's JSON, a backup, a QR share or an Android Auto Backup;
- its `OrphanStore` scope SHALL be `session`, and removing a record SHALL unregister it at the transport.

#### Scenario: A backup carries no push secret

**Given** a site holding a subscription
**When** settings are exported
**Then** the export contains neither the private key nor the auth secret nor the endpoint
**And** after an import, `getSubscription()` resolves `null` until the site subscribes again

#### Scenario: Deleting a site unregisters its subscriptions

**Given** a site with a subscription
**When** the site is deleted or reset, or the orphan sweep finds its record
**Then** the record is removed and its registration is unregistered, and a later subscription gets a new endpoint

### Requirement: NOTIF-025 - UnifiedPush only, one registration per site and origin

On Android, in every flavor, the transport SHALL be a UnifiedPush distributor (spec AND_3.1.0), and no flavor SHALL include Firebase or Play Services for push. Each (site, origin) subscription SHALL be its own registration, carrying the site's `applicationServerKey` as its VAPID key. Its instance name and description SHALL name neither the site nor its host.

#### Scenario: Two sites never share an endpoint

**Given** two sites that both subscribe
**When** their subscriptions resolve
**Then** their endpoints differ

### Requirement: NOTIF-026 - Payload decryption

The system SHALL decrypt `aes128gcm` messages as RFC 8291 and RFC 8188 specify, as a single record. It SHALL discard without posting:
- a message whose final delimiter is not `0x02`;
- a message whose `keyid` is not a 65-byte point on P-256;
- a message whose `rs` is below 18;
- a truncated message.

#### Scenario: The RFC 8291 test vector decrypts

**Given** the RFC 8291 Appendix A keys, auth secret and message
**When** the engine decrypts it
**Then** the plaintext is "When I grow up, I want to be a watermelon."
**And** each planted corruption is discarded and posts nothing

### Requirement: NOTIF-027 - A push becomes a notification

A decrypted push SHALL be posted through `NotificationService` under the `siteId` of its subscription record, never one named in the payload, with origin `push` and the site's cached icon. The content SHALL be taken in this order:
1. a Declarative Web Push payload (`"web_push": 8030`): `title`, `body`, `navigate`;
2. else a JSON object's `title` and `body` (top level, or under `notification`), with `data.url` as the navigation hint;
3. else the site's name and a generic body.

No URL in the payload SHALL be fetched.

#### Scenario: apodex.ai's payload is shown as the site wrote it

**Given** a push whose plaintext is `{"title": "T", "body": "B", "data": {"url": "https://www.apodex.ai/x"}}`
**When** it is delivered
**Then** a notification titled "T" with body "B" is posted for the site
**And** tapping it opens `https://www.apodex.ai/x` if the site's origins own it, else the site's home

#### Scenario: An opaque payload still notifies

**Given** a push whose plaintext is neither declarative nor JSON with a title
**When** it is delivered
**Then** a notification with the site's name and a generic body is posted, tagged so a later post for the site replaces it

### Requirement: NOTIF-028 - Delivery while the app is not running, without a foreground service

The Android receiver SHALL acknowledge the message, keep only its ciphertext, and hand it to a running engine or to one-time work that starts an engine with no activity. The work SHALL be expedited only on API 31 and later, and no worker SHALL provide `ForegroundInfo`, so no foreground service runs on any API level. NOTIF-015's gate SHALL check this.

#### Scenario: A push wakes a killed app

**Given** the app process is not running and a site holds a subscription
**When** a push for it arrives
**Then** a notification for the site is posted
**And** no foreground service is started, on API 24 as on API 36

### Requirement: NOTIF-029 - Push follows the site's route and leaks nothing at delivery

A site routed through a proxy or Tor SHALL NOT be offered push, and its settings SHALL say why. A delivery SHALL make no network request on the site's behalf. The site's push row SHALL show the endpoint host and warn when it is not a large public push service. The distributor's connection SHALL be a row in the LEAK-007 coverage matrix, owned by the user's distributor app.

#### Scenario: A Tor site cannot subscribe

**Given** a site whose route is Tor
**When** its page tests `"PushManager" in window`
**Then** the test is false and no registration exists

### Draft, held until spike S1 passes: NOTIF-030 - The site's own push handler (Android)

**Given** a site on a `MULTI_PROFILE` device with a registered service worker
**When** a push for it is delivered
**Then** the site's service worker receives a `push` event whose `data` is the decrypted payload, and a notification it shows is posted under the site
**And** if it shows none before the wake's deadline, NOTIF-027's notification is posted

## 11. Engine evidence: every engine disables push for embedders

- **Android WebView:**
  - `// Web Notification API and the Push API are not supported (crbug.com/434712)` then `cl->AppendSwitch(switches::kDisableNotifications);` ([aw_main_delegate.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/lib/aw_main_delegate.cc)).
  - `GetPushMessagingService` returns `NULL` ([aw_browser_context.cc](https://chromium.googlesource.com/chromium/src/+/refs/heads/main/android_webview/browser/aw_browser_context.cc)).
  - No androidx `WebViewFeature` or `Profile` method touches push ([WebViewFeature.java](https://android.googlesource.com/platform/frameworks/support/+/refs/heads/androidx-main/webkit/webkit/src/main/java/androidx/webkit/WebViewFeature.java)).
- **WKWebView:** `PushAPIEnabled ... defaultValue: false`, flipped only by private `_pushAPIEnabled` ([WKPreferencesPrivate.h](https://github.com/WebKit/WebKit/blob/main/Source/WebKit/UIProcess/API/Cocoa/WKPreferencesPrivate.h)).
- **WPE:** `ENABLE_NOTIFICATIONS` is on, but there is no web-push build option ([OptionsWPE.cmake](https://github.com/WebKit/WebKit/blob/main/Source/cmake/OptionsWPE.cmake)).
- **The pinned fork** has no `PushManager` or `processPushMessage` (repo grep).

## 12. Crypto and subscription surface

- **Derivation** ([RFC 8291 §3.4](https://www.rfc-editor.org/rfc/rfc8291.html)):
  1. `ecdh_secret = ECDH(ua_private, as_public)`;
  2. `PRK_key = HMAC-SHA-256(auth_secret, ecdh_secret)`;
  3. `IKM` from `"WebPush: info"`;
  4. then the salt, CEK and nonce stages.
- **VAPID is not the app's to check.** The push service "MUST NOT forward the JWT or public key to the user agent" ([RFC 8292](https://www.rfc-editor.org/rfc/rfc8292.html)).
- **Keys must be stable across restarts.** Firebase compares vapidKey, endpoint, auth and p256dh on each `getToken` and re-registers on a mismatch ([token-manager.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/internals/token-manager.ts)).
- **Repo obligations:**
  - a `SecureJsonStore` on `Keystores.credentials`;
  - an `OrphanStore` value;
  - the PWD-005 export test;
  - ECDH P-256 in EXPORT-002;
  - a `components.tsv` row per Gradle artifact.

## 13. Prior art

- **GeckoView** splits the job: the engine owns `PushManager` and the SW; the embedder answers `onSubscribe` and passes "the unencrypted payload" to `onPushEvent` ([WebPushDelegate](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushDelegate.html)). WebSpace rebuilds the embedder half; S1 is the engine half.
- **Fennec and IronFox** ship Web Push over UnifiedPush ([UnifiedPush apps](https://unifiedpush.org/users/apps/)). Reports concern the setting turning itself off or foreground-only delivery, not sites refusing endpoints ([IronFox #126](https://codeberg.org/ironfox-oss/bugs/issues/126)).
- **Mozilla declined UnifiedPush upstream** ([Bugzilla 1802846](https://bugzilla.mozilla.org/show_bug.cgi?id=1802846)).
- **No Chromium fork ships a non-Google push service** ([ungoogled-chromium #1900](https://github.com/ungoogled-software/ungoogled-chromium/discussions/1900)).
- **No public PushManager polyfill for a WebView was found** (inference from absence).

## 14. Where the notes disagree, and how this report resolves it

| Conflict | Resolution |
|---|---|
| The earlier report kept FCM as a later fmain option | Dropped by the user's decision (§6) |
| The earlier report defined `PushManager` everywhere and rejected `subscribe` with `AbortError` without a distributor | Defined only where push can work; the settings row explains (§2.2) |
| The earlier report included `window.pushManager` | Dropped: no detection check reads it, and it contradicts a Chrome UA (inference) |
| transports.md: the embedded FCM distributor is LGPL | Apache-2.0 since 2026-11-04 ([commit 2fe24cc](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/commit/2fe24cc532047a96003ace4b3c7446278c0bc508)); moot now |
| `DefaultKeyManager`'s doc says shared preferences | The code uses SQLite `unifiedpush-connector`; the code wins |
| store_policy: avoid expedited work below 31 "from general knowledge" | Confirmed in androidx source (§2.5) |
| privacy_exposure: ntfy.sh's subscriber limiting unverified | Confirmed by the live test (§3.3); the header counter remains unverified |
| Whether a push can reach the site's SW on Android | Both notes hold: today's mechanism cannot; CB-022's client probably can. Baseline without it, S1 to settle |
| Where the fallback notification is decided | Dart intake only, so `NotificationService` stays the one owner |

## TL;DR

- **Ship on Android, both flavors, UnifiedPush only, no FCM.** Pieces:
  - `lib/js/push_manager.js`, installed only when the push offer holds (notifications on, distributor chosen, not incognito or archive-tier, direct route, proposed: not under Tracking Protection);
  - a pure `web_push_engine.dart` (RFC 8291 on `pointycastle`);
  - a `Keystores.credentials` store with an `OrphanStore` value;
  - a Kotlin plugin on connector 3.3.6 with a WebSpace `KeyManager` that never holds a key;
  - a post through `NotificationService`.
- **apodex.ai:** the polyfill flips its check, and the baseline posts its `{title, body, data.url}` payload. Only its backend's acceptance of a non-FCM endpoint is untested (S4).
- **Firebase sites:** the page check passes; their SW-side check and `onBackgroundMessage` need S1.
- **Do not use the Flutter `unifiedpush` package:** it leaves the auth secret unsealed in a database Auto Backup likely copies. Add `dataExtractionRules` excluding the connector database.
- **Expedite work only when `SDK_INT >= 31`**, and tighten the NOTIF-015 gate (guard on `setExpedited`, or remove `SystemForegroundService` and assert it). It would not catch a WorkManager foreground service today.
- **Privacy:**
  - the push service sees the device IP, every site and every push's timing, joined;
  - sites see no IP from push, because the baseline fetches nothing at delivery;
  - cross-site linkage comes from a self-hosted push host, and from ntfy.sh's shared per-IP quota, now confirmed live and readable from any web page through CORS `*`;
  - recommend Sunup and refuse push for Tor and proxy sites.
- **Stores:** Play allowed with conditions (listing, data safety, no FGS); F-Droid allowed (no GMS); App Store only if an iOS relay is built, highest risk.
- **Still open:**
  - S1, the SW script interception;
  - S4, apodex, FCM and OneSignal servers accepting non-FCM endpoints;
  - S5, delivery timing below API 31;
  - S6, ntfy.sh's rate-limit headers;
  - S7, AND_3.1.0 receiver rules;
  - unread: the Play User Data policy, Apple 4.7.x and APNs terms, push-service retention.
