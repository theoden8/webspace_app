# Prior art: a working W3C Push API outside Google's Chrome push stack

Research date: 2026-12-01. Relative dates on Bugzilla pages ("about 1 year ago") are as rendered on that date. Every cited line was read from the linked page during this session; anything from memory is under Inferences or Gaps, marked as such.

## Summary table

| Project | Engine | Transport / push server | Reaches the page's service worker? | FOSS / de-Googled | Sources |
|---|---|---|---|---|---|
| Firefox for Android (Fenix) | GeckoView | Mozilla autopush; FCM as the wake-up bridge to the device (`AutoPushFeature` + `AbstractFirebasePushService`) | Yes: GeckoView's `WebPushController.onPushEvent(scope, data)` hands the decrypted payload to the SW scope | FOSS code, but push needs Google FCM keys and Play Services | [Firefox push docs](https://firefox-source-docs.mozilla.org/dom/push/index.html), [Fenix FCM doc](https://firefox-source-docs.mozilla.org/mobile/android/fenix/Firebase-Cloud-Messaging-for-WebPush.html), [WebPushController](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushController.html) |
| Fennec F-Droid | GeckoView (Fenix fork) | UnifiedPush distributor (any; e.g. Sunup, which uses Mozilla autopush) | Yes, per UnifiedPush ("web applications that support Web Push") | FOSS, no Google | [UnifiedPush apps](https://unifiedpush.org/users/apps/), [F-Droid 5 years of UnifiedPush](https://f-droid.org/2026/01/08/unifiedpush-5-years.html) |
| IronFox | GeckoView (Fenix fork) | UnifiedPush, since 140.0.4 (July 2025) | Yes, per UnifiedPush; one 2025 bug report of the setting not sticking | FOSS, no Google | [UnifiedPush apps](https://unifiedpush.org/users/apps/), [IronFox bug #126](https://codeberg.org/ironfox-oss/bugs/issues/126) |
| WebLibre (experimental) | listed as "Browser" | UnifiedPush since v0.10.2 (April 2026) | Not stated | not checked | [UnifiedPush apps](https://unifiedpush.org/users/apps/) |
| Mozilla Firefox upstream | GeckoView | Declined UnifiedPush (bug 1802846, WONTFIX) | n/a | | [Bug 1802846](https://bugzilla.mozilla.org/show_bug.cgi?id=1802846) |
| ungoogled-chromium | Chromium | Push depends on FCM, which does not work with Google servers disabled; replacing it with autopush only discussed since 2020, no implementation | No (inferred) | FOSS, de-Googled | [Discussion #1900](https://github.com/ungoogled-software/ungoogled-chromium/discussions/1900) |
| Cromite | Chromium | Docs say nothing about push; FEATURES.md removes Play Services blob integrations | Unknown (likely no; inference) | FOSS, de-Googled | [Cromite README](https://github.com/uazo/cromite), [FEATURES.md](https://raw.githubusercontent.com/uazo/cromite/master/docs/FEATURES.md) |
| Vanadium (GrapheneOS) | Chromium | Unclear; forum reports it works only with sandboxed Play Services, if at all | Mixed reports | FOSS; push appears tied to Google | GrapheneOS forum threads ([33071](https://discuss.grapheneos.org/d/33071-pwa-notifications), [30761](https://discuss.grapheneos.org/d/30761-web-app-notifications-in-vanadium), [33555](https://discuss.grapheneos.org/d/33555-vanadium-and-firebase)) via search snippets |
| Brave (Android) | Chromium | Not determined; reports of push failing | Mixed | FOSS, uses Google services where present | [Brave community thread](https://community.brave.app/t/push-notification-problem-android/64027), [OneSignal SDK #526](https://github.com/OneSignal/OneSignal-Website-SDK/issues/526) |
| Android System WebView (any app) | Chromium WebView | None: no Web Push | No | n/a | [Mozilla bug 1343678](https://bugzilla.mozilla.org/show_bug.cgi?id=1343678), [chromium service-worker-discuss](https://groups.google.com/a/chromium.org/g/service-worker-discuss/c/2-G9PwduokQ) |
| WebView Kiosk (Android) | Android WebView | UnifiedPush since v0.26.0 (Jan 2024); purpose not stated as Web Push | Not stated | FOSS | [UnifiedPush apps](https://unifiedpush.org/users/apps/) |
| WKWebView apps (iOS) | WebKit | `window.PushManager` and `Notification` not exposed in WKWebView (developer report, Apr 2023; unanswered) | No | n/a | [Apple forums 728537](https://developer.apple.com/forums/thread/728537) |
| Median.co (GoNative) | WebView / WKWebView | Native OneSignal SDK over FCM/APNs, reached through a JS bridge, not the Push API | No: pushes reach native code, not the site's SW | Proprietary, Google/Apple push | [Median OneSignal docs](https://docs.median.co/docs/onesignal), [OneSignal Median integration](https://documentation.onesignal.com/docs/median-integration) |
| Electron (and Ferdium/Rambox, by inference) | Chromium content | `pushManager.subscribe()` fails "Registration failed - push service not available"; workaround `electron-push-receiver` registers with FCM like Chrome | No (native workaround only) | FOSS; workaround uses Google FCM | [OneSignal SDK #98 quoting Electron #3095](https://github.com/OneSignal/OneSignal-Website-SDK/issues/98), [electron-push-receiver](https://www.npmjs.com/package/electron-push-receiver), [Medium write-up](https://medium.com/p/ce70eea1c0b0) |
| WebView2 | Edge Chromium | User report (2020): Web Push works in Edge, not in WebView2 | No (as of 2020 report) | Proprietary | [MS Tech Community](https://techcommunity.microsoft.com/discussions/edgeinsiderdiscussions/web-push-working-in-edge-but-not-in-webview2/1672634) |
| Tauri | System webviews | Nothing found | Unknown | | Gap |

## Firefox for Android (Fenix) and GeckoView: the embedder push API

### Takeaway
GeckoView is the only engine found that exposes Web Push to an embedder as an API: the engine implements `PushManager` and the SW side; the embedder supplies subscription endpoints (`WebPushDelegate`) and injects decrypted payloads (`WebPushController.onPushEvent`). Fenix backs it with Mozilla autopush plus FCM; Fennec and IronFox back it with UnifiedPush. Mozilla declined UnifiedPush upstream.

### Cited Findings
- `WebPushDelegate` has three methods, all `@UiThread`: `GeckoResult<WebPushSubscription> onSubscribe(String scope, byte[] appServerKey)` ("A scope uniquely identifies a service worker"; `appServerKey` optional, creates a restricted subscription; "Apps will likely want to persist the returned subscription to support `onGetSubscription`"), `onGetSubscription(String scope)`, and `GeckoResult<Void> onUnsubscribe(String scope)` (resolve with an exception on failure) — [WebPushDelegate javadoc](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushDelegate.html)
- `WebPushController` (GeckoView 163.0a1 javadoc): `setDelegate`, `getDelegate`, `onPushEvent(String scope)`, `onPushEvent(String scope, byte[] data)` where `data` is "the unencrypted payload", and `onSubscriptionChanged(String scope)`, which normally tells content to re-subscribe — [WebPushController javadoc](https://mozilla.github.io/geckoview/javadoc/mozilla-central/org/mozilla/geckoview/WebPushController.html)
- Android call chain per Mozilla's push docs: `Push.sys.mjs`/`PushManager.cpp` → `GeckoViewPush.sys.mjs` → `WebPushController.java` → `WebPushEngineIntegration.kt` → `AutoPushFeature.kt` → `AbstractFirebasePushService.kt`; FCM delivers `onNewToken`; `AutoPushFeature` calls the application-services Rust push component (`push_manager.rs`, SQLite storage in `db.rs`, network in `communications.rs`), linked to autopush by a "bridge interface" — [Firefox source docs: Push](https://firefox-source-docs.mozilla.org/dom/push/index.html)
- Fenix docs: `WebPushEngineIntegration` "connects the AutoPushFeature from feature-push to the Engine"; push needs `feature-push` and `lib-push-firebase`; "Local builds of Fenix will not have Firebase enabled because there are keys that need to be kept somewhat secret" — [Fenix: Firebase Cloud Messaging for WebPush](https://firefox-source-docs.mozilla.org/mobile/android/fenix/Firebase-Cloud-Messaging-for-WebPush.html)
- Autopush developer JR Conlin (bug 1802846, comment 12): "Mozilla's Autopush service does use FCM and APNs as bridge protocols", messages stay encrypted and autopush cannot read them — [Bug 1802846](https://bugzilla.mozilla.org/show_bug.cgi?id=1802846)
- Bug 1802846 "UnifiedPush support": patches by s1m let Firefox for Android receive pushes through a UnifiedPush distributor; closed RESOLVED WONTFIX "about 1 year ago" (so roughly late 2025): "it doesn't sound like unified push is a direction we want to go in at the moment" (comment 21). Nick Alexander (comment 23): "there simply aren't many UnifiedPush users in the world". Kagami Rosylight (comment 7): the patch "is very Android implementation specific". s1m (comment 22): Fennec merged the work and IronFox planned to — [Bug 1802846](https://bugzilla.mozilla.org/show_bug.cgi?id=1802846)
- Historical: GeckoView once lacked Web Push entirely ("[geckoview] Figure out Web Push support") — [Bug 1343678](https://bugzilla.mozilla.org/show_bug.cgi?id=1343678)

### Inferences
- The GeckoView split is the model WebSpace would have to build itself: the engine owns the SW, the embedder owns the endpoint and the decryption (`onPushEvent` takes an *unencrypted* payload, so the embedder decrypts RFC 8291 aes128gcm before handing it in).
- Whether a GeckoView push wakes a SW with no open `GeckoSession` (app killed): neither javadoc nor the push docs say. Fenix's FCM service starts the process on a high-priority message, so in practice it likely does (inference, not verified).

### Gaps
- No primary source read on Fenix behaviour when the app is killed or force-stopped.
- The `concept-push` `PushProcessor` interface docs (mozac.org) returned 404; not quoted.

## UnifiedPush-backed Gecko forks: Fennec, IronFox, Mull, Sunup

### Takeaway
As of 2025-2026 Fennec F-Droid and IronFox ship Web Push over UnifiedPush; the user picks a distributor, and Sunup is a distributor that itself rides on Mozilla autopush, so pushes can still come through Mozilla's server without FCM. VAPID support in UnifiedPush itself was added only recently.

### Cited Findings
- UnifiedPush apps list: Fennec "Web Browser", July 2025, since 141.0.0; IronFox "Web Browser", July 2025, since 140.0.4; footnote: "You can get push notifications with web applications that support Web Push!"; WebLibre (experimental), April 2026, v0.10.2. Mull and Cromite are not listed — [UnifiedPush: Apps](https://unifiedpush.org/users/apps/)
- F-Droid blog (2026-01-08): "UnifiedPush has always been compatible with web push (RFC8030 and RFC8291 but RFC8292, aka VAPID, wasn't)"; specs updated during NLnet work (started end of 2024) to require encryption and VAPID authorization; NLnet funding added web push/UnifiedPush to Fennec and IronFox, "forks of Firefox", so "we can now get push notifications with web applications" — [F-Droid: 5 years of UnifiedPush](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)
- Same post: Sunup is "a distributor using Mozilla's push server, autopush", plus "a self-hostable backend for autopush" being merged; some services (Mozilla sync) allow-list push servers, which undermines self-hosting — [F-Droid: 5 years of UnifiedPush](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)
- Sunup defaults to Mozilla's push service at push.services.mozilla.com; UnifiedPush says Sunup uses autopush-rs and can be self-hosted — [Sunup Android repo](https://codeberg.org/maniacata/sunup-android), [UnifiedPush distributors](https://unifiedpush.org/users/distributors/)
- IronFox bug: on 149.0.2 with Cheogram as distributor, UnifiedPush turns itself off after a restart; Sync tab notifications arrive only after opening the app — [IronFox bugs #126](https://codeberg.org/ironfox-oss/bugs/issues/126)
- An older unresolved report of Sunup registering endpoints that never receive pushes — [FindMyDevice #319](https://gitlab.com/Nulide/findmydevice/-/issues/319)

### Inferences
- Before mid-2025, Fennec F-Droid had no working Web Push since it strips FCM (from memory; not verified here).
- Mull (DivestOS) is believed discontinued in late 2024 along with DivestOS (from memory; not verified this session).

### Gaps
- Exact IronFox implementation (whether it replaces `AutoPushFeature`'s push service with a UnifiedPush one or patches `WebPushDelegate` directly): not read from source.
- Whether Fennec/IronFox deliver to a SW while the app is killed: not documented in sources read.

## Chromium forks on Android

### Takeaway
Chromium's Push API is hard-wired to Google's GCM/FCM. De-Googled forks either lose it or keep it only where Play Services exist; no Chromium fork was found that ships a non-Google push service.

### Cited Findings
- ungoogled-chromium discussion #1900 (converted from issue #1020): notpushkin (2020-04-29): Chrome's Push API relies on FCM, which "naturally doesn't work with Google's servers disabled"; proposals to use or self-host Mozilla autopush; maintainer Eloston (2020-05-04) preferred "we should leave the default blank"; wchen342 (2020-08-12): Mozilla's servers "no longer a good option" after layoffs; arjpar (2024-03-17) suggested autopush-rs with an opt-in server; no implementation as of the thread — [ungoogled-chromium #1900](https://github.com/ungoogled-software/ungoogled-chromium/discussions/1900)
- Chromium's GCM-based Web Push subscriptions were deprecated (removal delayed to Chrome 81) — [blink-dev: Intent to Deprecate GCM-based subscriptions](https://groups.google.com/a/chromium.org/g/blink-dev/c/_3Q0vj7kQiM)
- Cromite README has no mention of push, GCM, FCM or Firebase; FEATURES.md lists "Remove binary blob (google play services) integrations" and "Disable Service and Shared workers on 3P iframe (like firefox)" — [Cromite](https://github.com/uazo/cromite), [FEATURES.md](https://raw.githubusercontent.com/uazo/cromite/master/docs/FEATURES.md)
- Vanadium: forum users ask whether it uses FCM and needs Play Services; reports of PWA notifications failing on de-Googled profiles in Vanadium and Brave, one report of a push demo working with Play Services and background sync on, one of failure even with Play Services — GrapheneOS forum threads [3141](https://discuss.grapheneos.org/d/3141-how-do-push-notifications-from-websites-work), [2587](https://discuss.grapheneos.org/d/2587-push-notification-not-working-with-pwa), [33071](https://discuss.grapheneos.org/d/33071-pwa-notifications), [33555](https://discuss.grapheneos.org/d/33555-vanadium-and-firebase) (content via search snippets; full thread pages failed to render)
- Brave: Android push problem thread without resolution; OneSignal maintainers say Brave desktop disables push by default ("I don't think this is an issue on Android") and filed brave/brave-browser#35461 — [Brave community](https://community.brave.app/t/push-notification-problem-android/64027), [OneSignal SDK #526](https://github.com/OneSignal/OneSignal-Website-SDK/issues/526)

### Inferences
- Since Cromite strips Play Services integrations and Chromium's push needs them, Cromite very likely has no working Web Push (inference).
- Bromite and Kiwi are discontinued (from memory, not re-verified).

### Gaps
- No official GrapheneOS statement on Vanadium push was found.
- Mulch (Divested's WebView/browser): nothing found.
- No Chromium fork with a UnifiedPush patch was found.

## WebView-based apps and wrappers

### Takeaway
No WebView- or WKWebView-based app was found that gives sites a working standards `PushManager`. Wrappers deliver push natively (FCM/APNs via OneSignal or Firebase) and tie it to the wrapped site's own server integration, not the site's existing Web Push subscription.

### Cited Findings
- "Android's WebView does not support Web Push" (Mozilla bug discussion); Google paper: WebView lacks Web Push APIs, apps relay native notifications into the WebView — [Bug 1343678](https://bugzilla.mozilla.org/show_bug.cgi?id=1343678); [Google research PDF](https://research.google.com/pubs/archive/94181cd63583b60835d2db9869d9a194bab308ed.pdf) (via search snippet)
- A thread asking whether an app can customise the push service in WebView — [service-worker-discuss](https://groups.google.com/a/chromium.org/g/service-worker-discuss/c/2-G9PwduokQ)
- WKWebView: "I don't have access to window.PushManager or window.Notification" after iOS 16.4; no replies — [Apple forums 728537](https://developer.apple.com/forums/thread/728537)
- WebKit's Declarative Web Push exposes `window.pushManager` and works without a service worker; a 2025 W3C list post asks, unanswered, whether it works inside WKWebView — [WebKit: Meet Declarative Web Push](https://webkit.org/?p=16535), [public-webapps-github 2025-07](https://lists.w3.org/Archives/Public/public-webapps-github/2025Jul/0553.html)
- Median.co (formerly GoNative.io) connects the web app to OneSignal's native iOS and Android SDKs through its JavaScript Bridge; requires an FCM service account JSON in OneSignal — [Median OneSignal docs](https://docs.median.co/docs/onesignal), [OneSignal: Median integration](https://documentation.onesignal.com/docs/median-integration)
- WebView Kiosk (Android) has UnifiedPush since v0.26.0 (Jan 2024) — [UnifiedPush apps](https://unifiedpush.org/users/apps/)

### Inferences
- The wrapper model (site-specific SDK) does not generalise to arbitrary third-party sites: it needs the site's own backend to send to the app's FCM/APNs token. For WebSpace, which hosts sites it does not control, only an engine-level Push API (the GeckoView model) or a polyfill that impersonates `PushManager` and decrypts aes128gcm itself would serve existing site backends.

### Gaps
- PWABuilder, Capacitor push plugins, Hermit, Native Alpha, WebApps Sandboxed Browser: not researched in budget. Hermit and Native Alpha are not on the UnifiedPush list.
- No public "PushManager WebView polyfill" project was found.

## Desktop: Electron, Ferdium/Rambox, WebView2, Tauri

### Takeaway
Electron's `PushManager.subscribe()` fails with "push service not available"; the community workaround re-implements Chrome's FCM registration natively. WebView2 had no push as of a 2020 report. Nothing found for Tauri or WebKitGTK.

### Cited Findings
- Electron issue #3095 as quoted: expected error "DOMException: Registration failed - push service not available"; "local notifications work... push notifications are not supported" — [OneSignal SDK #98](https://github.com/OneSignal/OneSignal-Website-SDK/issues/98)
- `electron-push-receiver`: "a module to bring Web Push support to Electron allowing it to receive notifications from Firebase Cloud Messaging (FCM)"; a Firebase forum user found it relies on deprecated APIs — [npm](https://www.npmjs.com/package/electron-push-receiver), [firebase-talk](https://groups.google.com/g/firebase-talk/c/PUwOOfE3nO8)
- Developer write-up: "PushManager is missing in Electron"; Slack delivers notifications over WebSockets instead — [Medium: Web Push in Node and Electron](https://medium.com/p/ce70eea1c0b0)
- Electron's `pushNotifications` API is APNs registration for the app, not Web Push — [Electron docs](https://electronjs.org/docs/latest/api/push-notifications)
- WebView2: "Web-Push working in Edge but not in WebView2" (2020 user report) — [MS Tech Community](https://techcommunity.microsoft.com/discussions/edgeinsiderdiscussions/web-push-working-in-edge-but-not-in-webview2/1672634)
- Edge does not support push messages not displayed to the user — [Microsoft Edge PWA push](https://learn.microsoft.com/en-nz/Microsoft-edge/progressive-web-apps/how-to/push)

### Inferences
- Ferdium/Rambox/Franz are Electron, so hosted sites get no Web Push; they rely on sites' open tabs and in-page `Notification` (inference, not verified in their docs).

### Gaps
- Whether Electron #3095 is still open in 2026: not read directly.
- Tauri, WebKitGTK, WPE: no source found on Push API support.
- Current WebView2 status after 2020: no source found.

## Lessons: Firebase Messaging JS SDK vs plain web-push; userVisibleOnly and silent pushes

### Takeaway
A site using the Firebase JS SDK still calls `pushManager.subscribe()` and fails the same way where the push service is missing; a browser can carry FCM-targeted sites only if its endpoint accepts VAPID/RFC 8291 like any push service. Browsers require user-visible pushes.

### Cited Findings
- The Firebase JS SDK's `pushManager.subscribe()` raises "AbortError: Registration failed - push service not available" in Electron — [Medium](https://medium.com/p/ce70eea1c0b0), [firebase-talk](https://groups.google.com/g/firebase-talk/c/PUwOOfE3nO8)
- FCM supports the web push protocol — [web.dev push FAQ](https://web.dev/articles/push-notifications-faq)
- UnifiedPush lacked VAPID (RFC 8292) until the 2024-2025 spec update — [F-Droid](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)
- Edge refuses push messages that are not shown to the user — [Microsoft Edge PWA push](https://learn.microsoft.com/en-nz/Microsoft-edge/progressive-web-apps/how-to/push)
- Some servers allow-list push service hosts (Mozilla sync example) — [F-Droid](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)
- OneSignal: incognito/private modes do not support Web Push — [OneSignal Web Push FAQ](https://documentation.onesignal.com/v9.0/docs/web-push-setup-faq)

### Inferences
- A WebSpace endpoint must accept VAPID-signed, aes128gcm-encrypted requests from arbitrary app servers; endpoints on an unfamiliar host may be refused by servers that allow-list (FCM, Mozilla, Apple, Microsoft hosts). Riding Mozilla autopush (as Sunup does) yields `updates.push.services.mozilla.com` endpoints, which allow-lists accept.
- Incognito/archive sites should get no subscription, matching browsers.

### Gaps
- No primary source read on Chromium's and Firefox's exact `userVisibleOnly` enforcement and silent-push quota behaviour.
