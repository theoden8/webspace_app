# Site acceptance of non-FCM push endpoints (apodex.ai, Firebase, OneSignal, others)

Fetched 2026-12-01. apodex.ai bundles are content-hashed Next.js chunks; the file names below will change on the next deploy, but the code was read verbatim from them on that date. Nothing was posted to any apodex API and no account was created.

## 1. apodex.ai: how it detects and uses push, and what produces "Your browser does not support push notifications"

### Takeaway
apodex.ai uses no push vendor SDK (no Firebase, no OneSignal): it registers its own `/sw.js`, subscribes with a VAPID key fetched from its own API, and POSTs `{endpoint, keys:{p256dh, auth}, browser}` to its own backend (`/user/push-subscription`). The message appears when `"serviceWorker" in navigator && "PushManager" in window` is false and the UA is not iOS. Android WebView has `navigator.serviceWorker` but no `window.PushManager`, so a `PushManager` polyfill alone flips it to "supported". The SW's `push` handler shows the notification from the payload (`event.data.json()` → `showNotification(title, {body, icon, badge, data})`); it fetches nothing.

### Cited Findings
- Root `https://apodex.ai/` redirects to `https://www.apodex.ai/`; the page loads Next.js chunks from `https://assets.apodex.ai/web-static/prod/_next/static/chunks/`. — [www.apodex.ai](https://www.apodex.ai/)
- The message text is an i18n string embedded in the page HTML: `"pushNotification":"Browser Push","pushNotSupported":"Your browser does not support push notifications. We recommend using the latest version of Chrome, Firefox, or Edge.","pushIOSNeedsPWA":"On iOS, you need to add this website to your Home Scre…` — [www.apodex.ai (HTML)](https://www.apodex.ai/)
- Support detection (function `i2`), verbatim from the bundle:
  ```js
  function i2(){return"serviceWorker"in navigator&&"PushManager"in window?"supported":function(){if("u"<typeof navigator)return!1;let e=navigator.userAgent;return/iPad|iPhone|iPod/.test(e)||e.includes("Macintosh")&&"ontouchend"in document}()&&!(window.matchMedia("(display-mode: standalone)").matches||"standalone"in navigator&&!0===navigator.standalone)?"ios_needs_pwa":"unsupported"}
  ```
  and the render: `if("unsupported"===n){... e=c("pushNotSupported") ...}` — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- API calls in the same chunk: `iZ(e)` → `e5.M("/user/push-subscription", e)` (create), `iJ(e)` → `e5.z("/user/push-subscription",{body:{endpoint:e,keys:{},browser:""}})` (delete by endpoint), `i0()` → `e5.g("/user/vapid-public-key")`, plus `/user/notification-settings` GET/PUT — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- The API base is `https://auth.apodex.ai/api` (`n="https://auth.apodex.ai".replace(/\/+$/,"");function r(){return n?\`${n}/api\`:t}`); requests carry headers `deviceType:"7"` and a `deviceID` — [chunk 2n5iapopcy8cy.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/2n5iapopcy8cy.js)
- Subscribe flow (function `i3`), verbatim:
  ```js
  let[t,,n]=await Promise.all([navigator.serviceWorker.register("/sw.js"),navigator.serviceWorker.ready,Notification.requestPermission()]);
  if("granted"!==n)return{success:!1,reason:"permission_denied"};
  let a=(await t.pushManager.subscribe({userVisibleOnly:!0,applicationServerKey:function(e){/* base64url → Uint8Array */ ... return r.buffer}(e.public_key)})).toJSON();
  if(!a.endpoint||!a.keys?.p256dh||!a.keys?.auth)return{success:!1,reason:"subscription_failed"};
  ... t=await iZ({endpoint:a.endpoint,keys:{p256dh:a.keys.p256dh,auth:a.keys.auth},browser:(e=navigator.userAgent).includes("Firefox")?"firefox":e.includes("Edg")?"edge":e.includes("Chrome")?"chrome":e.includes("Safari")?"safari":"unknown"});
  ```
  — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- Subscribed state (`i4`): `if("supported"!==i2())return!1;let e=await navigator.serviceWorker.ready,t=await e.pushManager.getSubscription();return null!==t`; the switch renders `checked:p.web_push.enabled&&!0===x` where `x` is that local result, and a separate message `pushEnabledOnOtherDevice` shows when the server says enabled but no local subscription exists — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- Unsubscribe (`i5`): `getSubscription()`, `t.unsubscribe()`, then `iJ(endpoint)` (DELETE) — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- Permission-denied message reads `"u">typeof Notification&&"denied"===Notification.permission` — [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- Service worker `https://www.apodex.ai/sw.js` (970 bytes), verbatim core:
  ```js
  self.addEventListener("push", (event) => {
    if (!event.data) return
    const payload = event.data.json()
    const { title = "Apodex", body, data } = payload
    event.waitUntil(self.registration.showNotification(title, {
      body, icon: "/web-app-manifest-192x192.png", badge: "/favicon.svg", data }))
  })
  self.addEventListener("notificationclick", (event) => {
    event.notification.close()
    const url = event.notification.data?.url || "/"
    event.waitUntil(clients.matchAll({ type: "window", includeUncontrolled: true }).then(... client.focus() ... clients.openWindow(url)))
  })
  ```
  — [apodex sw.js](https://www.apodex.ai/sw.js)
- No Firebase or OneSignal code: all 31 page chunks plus the HTML were grepped for `firebase`, `onesignal`, `fcm`; the only hits were false positives (`fetchSegmentPrefetchesUsingStaticRequest`, `MissingStaticPage`). `/firebase-messaging-sw.js` and `/OneSignalSDKWorker.js` return 404 on www.apodex.ai. — [www.apodex.ai](https://www.apodex.ai/), [firebase-messaging-sw.js (404)](https://www.apodex.ai/firebase-messaging-sw.js)
- robots.txt disallows `/api/`, `/web-api/`, `/auth/`; the VAPID key endpoint was therefore not queried. — [robots.txt](https://www.apodex.ai/robots.txt)

### Inferences
- In an Android WebView the condition fails only on `"PushManager" in window` (WebView exposes `navigator.serviceWorker`; it does not expose the Push API). A WebSpace polyfill that defines `window.PushManager` and `ServiceWorkerRegistration.prototype.pushManager` turns the message into a working switch, provided `register("/sw.js")`, `serviceWorker.ready` and the existing `Notification.requestPermission()` polyfill all resolve.
- `subscribe()` must accept `applicationServerKey` as an `ArrayBuffer` (apodex passes `r.buffer`, not a `Uint8Array`), and `toJSON()` must return `{endpoint, keys:{p256dh, auth}}` (base64url strings), or apodex reports `subscription_failed`.
- `getSubscription()` must return the stored subscription across app restarts, or the switch reads off (`x === false`) and apodex shows "enabled on another device".
- The `browser` field is UA-derived; a WebView UA containing "Chrome" sends `"chrome"`. Whether apodex's backend routes by this field or by endpoint host (e.g. assumes FCM for `chrome`) is not visible client-side.
- Because the SW handler reads `event.data.json()` and calls `showNotification`, delivery needs the decrypted payload. Either the polyfill dispatches a `push` event with a `PushMessageData`-like `data` into the SW (needs code in the SW scope), or WebSpace decrypts natively and shows `{title, body, data.url}` itself. The latter only works because apodex's payload shape is simple; it is not general.
- apodex's backend sends with its own VAPID keys to whatever endpoint is stored (standard Web Push), so an ntfy, Sunup/autopush or FCM endpoint should be equivalent to it, unless the server keeps a host allow-list like ntfy's or Discourse's below.

### Gaps
- apodex's server-side push library and any endpoint-host validation are invisible; testing needs an account (not created).
- The settings screen is behind login; its code was in a chunk loaded on the public home page, so the analysis is complete for the client, but the live behaviour of `/user/push-subscription` with a non-FCM endpoint was not tested.
- Payload shape beyond `{title, body, data:{url}}` (e.g. extra fields) is unknown.

## 2. Firebase JS SDK: what `isSupported()` requires, and whether FCM delivers to arbitrary endpoint hosts

### Takeaway
Firebase's window-side `isSupported()` requires: IndexedDB openable, `navigator.cookieEnabled`-style cookie check, `'serviceWorker' in navigator`, `'PushManager' in window`, `'Notification' in window`, `'fetch' in window`, `ServiceWorkerRegistration.prototype.hasOwnProperty('showNotification')` and `PushSubscription.prototype.hasOwnProperty('getKey')`; the SW-side check additionally requires `'PushManager' in self` and `'Notification' in self` inside the worker. The SDK sends whatever endpoint `pushManager.subscribe` returns to `fcmregistrations.googleapis.com` with no host check. Firebase officially supports "browsers that support the Push API" and Safari (Apple endpoints), which implies FCM relays to non-Google push services; no source was found on whether FCM accepts an arbitrary host (ntfy, self-hosted).

### Cited Findings
- `isWindowSupported()`, verbatim:
  ```ts
  try { await validateIndexedDBOpenable(); } catch (e) { return false; }
  return (
    typeof window !== 'undefined' &&
    isIndexedDBAvailable() &&
    areCookiesEnabled() &&
    'serviceWorker' in navigator &&
    'PushManager' in window &&
    'Notification' in window &&
    'fetch' in window &&
    ServiceWorkerRegistration.prototype.hasOwnProperty('showNotification') &&
    PushSubscription.prototype.hasOwnProperty('getKey')
  );
  ```
  — [firebase-js-sdk isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts)
- `isSwSupported()`, verbatim: `isIndexedDBAvailable() && (await validateIndexedDBOpenable()) && 'PushManager' in self && 'Notification' in self && ServiceWorkerRegistration.prototype.hasOwnProperty('showNotification') && PushSubscription.prototype.hasOwnProperty('getKey')` — [isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts)
- Defaults: `DEFAULT_SW_PATH = '/firebase-messaging-sw.js'`, `DEFAULT_SW_SCOPE = '/firebase-cloud-messaging-push-scope'`, `ENDPOINT = 'https://fcmregistrations.googleapis.com/v1'` — [constants.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/util/constants.ts)
- `getToken` calls `pushManager.subscribe({userVisibleOnly: true, applicationServerKey})` and POSTs `web: {origin, endpoint, auth, p256dh}` (plus `applicationPubKey` when a custom VAPID key is used) to `${ENDPOINT}/projects/${projectId}/registrations` — [token-manager.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/internals/token-manager.ts), [requests.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/internals/requests.ts) (from earlier notes, `Web Push for WebSpace sites/subscription_crypto.md`)
- Firebase docs: FCM web works in "browsers that support the Push API. This includes the browser versions listed in this support matrix" (links caniuse); VAPID keys are used "to authorize send requests to supported web push services"; SDK 6.7.0+ requires enabling the FCM Registration API — [Firebase: Get started with FCM in Web apps](https://firebase.google.com/docs/cloud-messaging/web/get-started)
- FCM supports Safari: "web push on iOS and iPadOS uses the same Apple Push Notification service"; "be sure to allow URLs from *.push.apple.com if you control your server push endpoints" — [Firebase blog: FCM for Safari (2023-08)](https://firebase.blog/posts/2023/08/fcm-for-safari)
- Developers have reported `messaging/unsupported-browser` from `isSupported()` on iOS/Safari with SDK 10.12.2 — [firebase-js-sdk #8760](https://github.com/firebase/firebase-js-sdk/issues/8760) (search snippet)
- Fennec/IronFox UnifiedPush reports found concern the browser losing its UnifiedPush setting or background delivery, not Firebase sites failing: IronFox setting turns itself off after restart; Fennec works only in the foreground; "ntfy doesn't work if you use a non-default autopush server" — [IronFox bugs #126](https://codeberg.org/ironfox-oss/bugs/issues/126), [fennecbuild #163](https://gitlab.com/relan/fennecbuild/-/issues/163), [Murena forum](https://community.e.foundation/t/unifiedpush-fennec-the-push-service-application-is-no-longer-available/80680), [SUMO 1572867](https://support.mozilla.org/en-US/questions/1572867) (all via search snippets)

### Inferences
- Firebase supporting Firefox desktop (endpoints on `updates.push.services.mozilla.com`) and Safari (`web.push.apple.com`) means FCM's backend sends RFC 8030/8291 requests to non-Google push services, so a Mozilla-autopush endpoint from Sunup should register and deliver like Firefox's. An ntfy or self-hosted host is untested: FCM might apply a host allow-list server-side; nothing public says either way.
- Passing Firebase's window check needs: real `window.PushManager`, a real `PushSubscription` constructor whose prototype has an own `getKey`, `ServiceWorkerRegistration.prototype.showNotification` (Android WebView has SW support, so it should already exist; verify), plus `Notification` (WebSpace's polyfill) and IndexedDB/cookies (WebView defaults).
- Firebase's SW (`firebase-messaging-sw.js`, `onBackgroundMessage`) runs `isSwSupported()` inside the worker, so `PushManager` and `Notification` must also exist on the SW global, and its `push` listener must receive a real `push` event; a page-only polyfill does not satisfy Firebase background messages.

### Gaps
- No primary source on whether `fcmregistrations.googleapis.com` accepts, or FCM delivers to, endpoints on hosts other than Google, Mozilla, Apple and Microsoft. Must be tested with a real Firebase project and an ntfy endpoint.
- `@firebase/util`'s `areCookiesEnabled`/`isIndexedDBAvailable` bodies were not read (names only).
- No report found of a Firebase-backed site working or failing on Fennec/IronFox with an ntfy endpoint specifically.

## 3. OneSignal and other stacks: do they accept non-Google/Mozilla/Apple endpoints?

### Takeaway
Several real stacks allow-list push hosts: ntfy's own web app (only FCM, Mozilla, Apple, Windows hosts, which excludes ntfy itself), Mozilla Accounts/Sync (only `*.services.mozilla.com` and Mozilla's dev/stage autopush), and Discourse (accepts any host but treats non-listed hosts as "untrusted": two per user, serialised, dropped after two failures). Mastodon, Matrix's Sygnal (by default) and the web-push libraries (Node `web-push`, `pywebpush`) accept any https/http host. OneSignal's client sends any endpoint; its server's handling is unknown, and its feature check needs a global `PushSubscriptionOptions` with an own `applicationServerKey`.

### Cited Findings
- **ntfy (as a sender of browser push)**: allow-list `"fcm.googleapis.com", "jmt17.google.com", "updates.push.services.mozilla.com", "web.push.apple.com"` plus suffixes `".mozaws.net", ".notify.windows.com"`; https only; checked at subscribe (`errHTTPBadRequestWebPushEndpointUnknown`, "invalid request: web push endpoint unknown") and again at send time; redirects refused; cites advisory GHSA-w9hq-5jg7-q4j7 — [ntfy server_webpush.go](https://github.com/binwiederhier/ntfy/blob/main/server/server_webpush.go), [ntfy errors.go](https://github.com/binwiederhier/ntfy/blob/main/server/errors.go)
- **Mozilla Accounts / Sync**: `push.allowedServerRegex` default `/^https:\/\/[a-zA-Z0-9._-]+(\.services\.mozilla\.com|autopush\.dev\.mozaws\.net|autopush\.stage\.mozaws\.net)(?::\d+)?(\/.*)?$/` — [fxa-auth-server config/index.ts](https://github.com/mozilla/fxa/blob/main/packages/fxa-auth-server/config/index.ts)
- F-Droid/UnifiedPush: "some important applications, such as Mozilla sync service, that use an allow-list of authorized push servers, defeating the purpose of self-hosting"; Sunup is "a distributor using Mozilla's push server, autopush", with a self-hostable autopush backend "currently being merged" — [F-Droid: 5 years of UnifiedPush (2026-01-08)](https://f-droid.org/2026/01/08/unifiedpush-5-years.html)
- **Discourse**: `push_notification_trusted_hosts` default `"fcm.googleapis.com|updates.push.services.mozilla.com|push.apple.com|notify.windows.com"`; described as "Subscriptions on other hosts are limited to two per user, delivered one at a time across the site, and removed after two failed or slow deliveries." Subdomains are included. Untrusted hosts go through `Jobs::DeliverUntrustedPushNotifications`; `.invalid` endpoints are refused; SSRF `DisallowedIpError` is handled — [site_settings.yml](https://github.com/discourse/discourse/blob/main/config/site_settings.yml), [server.en.yml](https://github.com/discourse/discourse/blob/main/config/locales/server.en.yml), [push_notification_pusher.rb](https://github.com/discourse/discourse/blob/main/app/services/push_notification_pusher.rb)
- **Mastodon**: `Web::PushSubscription` validates `endpoint, presence: true, url: true` (scheme http/https and a host present) and keys via a trial `Webpush::Encryption.encrypt`; no host allow-list; sends standard `aes128gcm` or legacy `aesgcm`; drops the subscription on 4xx other than 408/429 — [push_subscription.rb](https://github.com/mastodon/mastodon/blob/main/app/models/web/push_subscription.rb), [url_validator.rb](https://github.com/mastodon/mastodon/blob/main/app/validators/url_validator.rb), [web_push_key_validator.rb](https://github.com/mastodon/mastodon/blob/main/app/validators/web_push_key_validator.rb), [push_notification_worker.rb](https://github.com/mastodon/mastodon/blob/main/app/workers/web/push_notification_worker.rb)
- **Matrix Sygnal (webpush pushkin)**: optional `allowed_endpoints` glob list; when set, a non-matching domain logs "push gateway %s is not in allowed_endpoints, blocking request" and the push is dropped (key kept); when unset, any endpoint — [sygnal webpushpushkin.py](https://github.com/matrix-org/sygnal/blob/main/sygnal/webpushpushkin.py)
- **Node `web-push`**: only special-cases `https://android.googleapis.com/gcm/send` (legacy GCM key) and detects `fcm.googleapis.com/fcm/send`; otherwise signs VAPID with audience = endpoint origin, no host check — [web-push-lib.js](https://github.com/web-push-libs/web-push/blob/master/src/web-push-lib.js). `pywebpush` only checks that `endpoint` is present — [pywebpush __init__.py](https://github.com/web-push-libs/pywebpush/blob/main/pywebpush/__init__.py)
- **OneSignal Web SDK**: the loader runs `isPushNotificationsSupported()` = `supportsVapidPush() || supportsSafariLegacyPush()`, with `supportsVapidPush` = `typeof PushSubscriptionOptions !== 'undefined' && PushSubscriptionOptions.prototype.hasOwnProperty('applicationServerKey')`; otherwise `printEnvironmentNotSupported()` and the full SDK is not loaded — [detect.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/shared/useragent/detect.ts), [shimLoader.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/page/utils/shimLoader.ts)
- OneSignal registers `{type, token: w3cEndpoint, web_auth, web_p256, device_model, device_os, sdk}`; the subscription `type` (ChromePush, FirefoxPush, SafariPush, SafariLegacyPush) comes from UA browser detection, which maps only Chrome/Chromium, Firefox, Edge, Safari — [FuturePushSubscriptionRecord.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/page/userModel/FuturePushSubscriptionRecord.ts), [subscription.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/shared/helpers/subscription.ts), [detect.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/shared/useragent/detect.ts)

### Inferences
- A WebView UA reports Chrome, so OneSignal would record `ChromePush` with a non-FCM token; whether OneSignal's backend sends to the endpoint as given or assumes FCM is unknown and is the main risk for OneSignal sites.
- ntfy's own web app would refuse an ntfy endpoint as a subscription, a concrete case where a self-hosted UnifiedPush endpoint fails while a Sunup (Mozilla autopush) endpoint passes.
- Mastodon's HTTP client blocks private addresses (SSRF protection; not read in this pass), so a self-hosted endpoint on a LAN address would fail there even without an allow-list.

### Gaps
- OneSignal server-side handling of non-FCM endpoints under `ChromePush`: no source found.
- Pusher Beams web, Lemmy and Element Web were not inspected (Element Web is not known to use Web Push; unverified).
- No user reports found of specific Firebase or OneSignal sites failing on IronFox/Fennec with ntfy endpoints.

## 4. Summary: which stacks work with (a) Sunup/Mozilla autopush, (b) ntfy.sh, (c) self-hosted endpoints; what a polyfill must expose

### Takeaway
A Mozilla autopush endpoint (`updates.push.services.mozilla.com`, which Sunup yields) passes every allow-list found; ntfy.sh and self-hosted endpoints pass sites that send with plain web-push libraries (apodex likely, Mastodon, default Sygnal) but fail ntfy's web app and Mozilla Sync, and are rate-limited by Discourse; FCM- and OneSignal-backed sites are untested for (b)/(c). The polyfill must expose the standard Push API surface on both the page and the SW global, with real prototypes, to pass Firebase's and OneSignal's checks.

### Cited Findings
| Stack | (a) Mozilla autopush (Sunup) | (b) ntfy.sh | (c) self-hosted | Source |
|---|---|---|---|---|
| apodex.ai (own backend) | client accepts any endpoint | client accepts | client accepts | [chunk 344i7yk7x_lgp.js](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js) |
| ntfy web app | yes (listed) | no (not listed) | no | [server_webpush.go](https://github.com/binwiederhier/ntfy/blob/main/server/server_webpush.go) |
| Mozilla Sync / FxA | only `*.services.mozilla.com` | no | no | [fxa config](https://github.com/mozilla/fxa/blob/main/packages/fxa-auth-server/config/index.ts) |
| Discourse | trusted | untrusted (2/user, serial, dropped after 2 failures) | untrusted | [site_settings.yml](https://github.com/discourse/discourse/blob/main/config/site_settings.yml) |
| Mastodon | yes | yes | yes (URL only) | [push_subscription.rb](https://github.com/mastodon/mastodon/blob/main/app/models/web/push_subscription.rb) |
| Sygnal webpush | yes unless `allowed_endpoints` set | same | same | [webpushpushkin.py](https://github.com/matrix-org/sygnal/blob/main/sygnal/webpushpushkin.py) |
| web-push (Node), pywebpush | yes | yes | yes | [web-push-lib.js](https://github.com/web-push-libs/web-push/blob/master/src/web-push-lib.js), [pywebpush](https://github.com/web-push-libs/pywebpush/blob/main/pywebpush/__init__.py) |
| Firebase (FCM) | supported browsers include Firefox | unknown | unknown | [Firebase web get-started](https://firebase.google.com/docs/cloud-messaging/web/get-started) |
| OneSignal | client sends any endpoint; server unknown | unknown | unknown | [FuturePushSubscriptionRecord.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/page/userModel/FuturePushSubscriptionRecord.ts) |

Feature checks a polyfill must satisfy:
- apodex: `"serviceWorker" in navigator && "PushManager" in window` — [chunk](https://assets.apodex.ai/web-static/prod/_next/static/chunks/344i7yk7x_lgp.js)
- Firebase window: IndexedDB openable, cookies enabled, `serviceWorker` in navigator, `PushManager`, `Notification`, `fetch` in window, own `showNotification` on `ServiceWorkerRegistration.prototype`, own `getKey` on `PushSubscription.prototype`; SW: `PushManager` and `Notification` in `self` — [isSupported.ts](https://github.com/firebase/firebase-js-sdk/blob/main/packages/messaging/src/api/isSupported.ts)
- OneSignal: global `PushSubscriptionOptions` whose prototype has an own `applicationServerKey` — [detect.ts](https://github.com/OneSignal/OneSignal-Website-SDK/blob/main/src/shared/useragent/detect.ts)

### Inferences
- Minimum page surface: `window.PushManager` (with static `supportedContentEncodings` containing `aes128gcm`), `ServiceWorkerRegistration.prototype.pushManager`, `window.PushSubscription` with prototype methods `getKey`, `toJSON`, `unsubscribe` and an `endpoint` getter, `window.PushSubscriptionOptions` with an `applicationServerKey` prototype getter, and `subscribe()` accepting `ArrayBuffer`, `Uint8Array` or base64url string keys. The same names must exist on the SW global for Firebase background messages and for sites whose SW reads `self.registration.pushManager`.
- For allow-list compatibility, Sunup/autopush endpoints are the safest default; an ntfy or self-hosted endpoint should be offered with a warning that some sites (ntfy's own, Mozilla Sync, Discourse with limits) refuse or throttle it.
- FCM as WebSpace's own transport would give `fcm.googleapis.com` endpoints accepted everywhere, at the cost of Google dependency (covered in other notes).

### Gaps
- FCM's and OneSignal's acceptance of ntfy/self-hosted endpoints needs a live test; no public source settles it.
- Survey covers a handful of stacks; how many popular sites run their own allow-list (like ntfy's) is unknown.
