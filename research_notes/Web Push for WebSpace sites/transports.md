# Push transports for standard Web Push (RFC 8030/8291/8292) into WebSpace sites

Research date: 2026-12-01. About 19 tool calls. Several primary pages were thin or did not answer, so the Gaps sections below matter as much as the findings. Every claim marked as an inference is my reasoning, not a source's statement.

## UnifiedPush: does it carry a site's ordinary Web Push unchanged, and on which platforms?

### Takeaway
The UnifiedPush protocol is Web Push. The app server posts RFC 8291-encrypted (`aes128gcm`) messages of at most 4096 bytes to a capability-URL endpoint. VAPID (RFC 8292) is optional but supported, and the app passes the site's VAPID public key at registration. This covers Android (spec AND_3.1.0) and Linux over D-Bus (spec DBUS_0.3.0). I found no Apple story. So a site's existing Web Push backend should deliver unchanged to an endpoint from any compliant distributor. The UnifiedPush pages I read do not say whether a distributor's server actually checks the VAPID JWT.

### Cited Findings
- UnifiedPush splits the system into an application server, a push server and a distributor. Web Push "is used for the connection between the application server and the push server", "Push notifications are encrypted following RFC8291", and "Push notifications may be authenticated with VAPID." — [UnifiedPush intro](https://unifiedpush.org/developers/intro/)
- Libraries that implement an older draft of RFC 8291 (draft 4) won't work. To check support, the `content-encoding` header "must be `aes128gcm`." — [UnifiedPush intro](https://unifiedpush.org/developers/intro/)
- "Some push providers require a VAPID key to get registrations", and some other providers may ignore VAPID authorizations. — [UnifiedPush intro](https://unifiedpush.org/developers/intro/)
- The intro tells application servers to reject push endpoints that resolve to non-global IPs ("At a minimum, private IP addresses such as RFC 1918 and RFC 4193 must be denied"). The link between the push server and the distributor is deliberately not standardized. — [UnifiedPush intro](https://unifiedpush.org/developers/intro/)
- Android spec "AND_3.1.0":
  - The VAPID public key "is provided by the end user application, and send during the registration intent" (P-256, base64url).
  - If the distributor requires VAPID and the app sends none, registration fails with `VAPID_REQUIRED`.
  - The message MUST be RFC 8291 encrypted content, and "Its size is between 1 and 4096 bytes (inclusive)", so "the cleartext content is at most 3993 bytes."
  - The endpoint is at most 1000 bytes; "authorization is managed using capability URLs."
  - The distributor SHOULD follow RFC 8030 §5.3 urgency.
  - The connector MUST `MESSAGE_ACK` any message carrying an `id`.

  Source: [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- The Android spec says nothing about TTL or rate limits on pushes. The only limit it states is on registrations per app ("SHOULD be over 1000"). — [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- Linux spec "DBUS_0.3.0":
  - The interfaces are `org.unifiedpush.Distributor2` (`Register`, `Unregister`, object `/org/unifiedpush/Distributor`) and `org.unifiedpush.Connector2` (`Message`, `NewEndpoint`, `Unregistered`), not version 1 as the brief assumed.
  - `Register` takes `service`, `token`, `description` and `vapid` in an `a{sv}`. Its failure reasons include `VAPID_REQUIRED` and `UNAUTHORIZED`.
  - Messages MUST follow RFC 8291 and be 1 to 4096 bytes, passed raw to the connector.
  - A distributor may restrict registrations to sandboxed (Flatpak) apps, checked through SO_PEERCRED and `/proc/<pid>/root/.flatpak-info`.

  Source: [UnifiedPush D-Bus spec](https://unifiedpush.org/developers/spec/dbus/)
- Connector libraries:
  - Android "Core library to support UnifiedPush on Android (Java/Kotlin)".
  - An official "Flutter library to support UnifiedPush (Flutter)".
  - Linux: libunifiedpush (GObject introspection, so usable from C and Python), unifiedpush-rs, and KUnifiedPush ("KDE framework based implementation").
  - An embedded distributor "that works with Google Play Services".
  - On the server side, "you should use a Web Push library".

  Source: [UnifiedPush implementations](https://unifiedpush.org/developers/implementations/)
- Distributors listed:
  - KUnifiedPush (Linux): "able to use ntfy server, Gotify server, Mozilla's autopush-rs server or NextPush".
  - ntfy (Android, self-hostable).
  - Sunup (Android): "uses Mozilla's autopush-rs server".
  - gCompat-UP (Google).
  - NextPush: "can be hosted as a Nextcloud app".
  - Conversations (XMPP): through a "rewrite proxy" at up.conversations.im, which can be self-hosted.

  The page says nothing about iOS. — [UnifiedPush distributors](https://unifiedpush.org/users/distributors/)

### Inferences
- A site's `PushManager.subscribe()` maps naturally onto one UnifiedPush registration per site and subscription. The site's `applicationServerKey` would go in the `vapid` extra or field, the distributor's endpoint would become `subscription.endpoint`, and the app would generate the RFC 8291 `p256dh` and `auth` keys and decrypt. Both specs say the distributor only relays the raw encrypted bytes, so decryption falls to the app or its connector.
- Because the push server answers to RFC 8030 posts and the cleartext ceiling is 3993 bytes (the standard Web Push limit), most existing Web Push backends (web-push libraries) should need no change. A backend that still uses the `aesgcm` draft encoding would fail, as it does against modern browsers.
- The fdroid flavor can use UnifiedPush with no proprietary library. It depends on the user having a distributor (ntfy, Sunup, NextPush, Conversations) installed.

### Gaps
- I could not find the connector 3.x API details: whether it is named `PushManager` or `WebPush`, its key-generation and decryption helpers, or its licence. The `/developers/android/` page now redirects to a list with no versions. The embedded FCM distributor is LGPL-2.1 ([GitHub](https://github.com/UnifiedPush/android-embedded_fcm_distributor)), and I assume the connector is similar, but this is unverified.
- I found no statement on whether a given distributor's push server verifies the VAPID JWT signature (`Authorization: vapid t=,k=`) or only checks that it is present.
- I found no UnifiedPush spec or distributor for iOS or macOS.

## Which distributors' servers accept a site's VAPID Web Push unchanged (ntfy, NextPush, Sunup/autopush, Conversations, embedded FCM)?

### Takeaway
All listed distributors implement the same UnifiedPush-side contract, so in principle any of them accepts RFC 8030 posts. Server-specific facts I could confirm:
- ntfy rate-limits `up*` topics per subscriber and returns 507 or 410 in some states.
- autopush-rs (Sunup's server) is Mozilla's MPL-2.0 Web Push server, with FCM and APNs bridges that keep payloads encrypted.
- The embedded FCM distributor gets a Google FCM Web Push endpoint that works with no gateway when the app server uses VAPID.

### Cited Findings
- ntfy:
  - "The topic names used by UnifiedPush all start with the `up*` prefix."
  - On a server with `auth-default-access: deny-all`, the app server needs anonymous write to the topic.
  - With `visitor-subscriber-rate-limiting: true`, messages on `up*` topics count toward the topic's "rate visitor".
  - Publishing with no registered rate visitor returns HTTP 507. Publishing to a topic with no subscriber for 4 days returns HTTP 410 Gone, which tells app servers to drop the subscription.

  Source: [ntfy config docs](https://docs.ntfy.sh/config/)
- ntfy `message-size-limit`: "message sizes >4K are not recommended, and largely untested". With FCM or APNs the limit should stay at 4K. — [ntfy config docs](https://docs.ntfy.sh/config/)
- ntfy's own Web Push support (`web-push-public-key`, `web-push-private-key`, `web-push-file`) is for ntfy acting as a Web Push sender to its own web app ("Web Push is only supported for the same server"). This is the opposite direction from what WebSpace needs. — [ntfy config docs](https://docs.ntfy.sh/config/)
- autopush is "Mozilla Push server and Push Endpoint utilizing Rust, Actix, and a key/value data store", with "a Push endpoint that implements the WebPush standard for its http API" (RFC 8030). It is offered under MPL-2.0. — [autopush-rs docs](https://mozilla-services.github.io/autopush-rs/)
- autopush endpoint URLs encrypt the UAID and subscription info. Endpoint nodes look up the connection node and attempt delivery, storing the message if the client is offline. Each message carries a TTL field. — [autopush architecture](https://mozilla-services.github.io/autopush-rs/architecture.html)
- autopush bridges into "proprietary mobile messaging systems" (APNs, FCM), and "we want to make sure that messages remain encrypted while passing through these systems." — [autopush install](https://mozilla-services.github.io/autopush-rs/install.html)
- autopush's FCM bridge: "FCM requires a server authentication key". The credentials are set in `autoendpoint` as `AUTOEND__FCM__CREDENTIALS` (project ID plus a service account), and it talks to FCM through the HTTP v1 API. — [autopush FCM](https://mozilla-services.github.io/autopush-rs/fcm.html)
- Embedded FCM distributor (`org.unifiedpush.android:embedded-fcm-distributor`):
  - "Google FCM servers can handle webpush requests out of the box, but they require a VAPID authorization."
  - If the app server uses VAPID, no gateway is needed. Otherwise a gateway "will add VAPID authorizations to the push requests".
  - It ships a "DefaultGateway you can use for your tests, or if you have a small userbase" and advises "Please host your own gateway if possible."
  - Some apps send non-standard VAPID, where the "`Authorization` headers doesn't start with `vapid [...]`".

  Source: [embedded FCM distributor kdoc](https://unifiedpush.org/kdoc/embedded_fcm_distributor/)

### Inferences
- Sunup, KUnifiedPush on autopush, and any self-hosted autopush give endpoints that are standard Mozilla-style Web Push endpoints, the same server family Firefox sites already push to. That is the strongest "unchanged" guarantee among the distributors.
- Web Push to Firefox always carries VAPID or works without it. Sites that push to Chrome must already send VAPID, because FCM requires it. So in practice nearly every site backend sends VAPID, which makes the embedded FCM distributor usable without a gateway.
- Conversations needs its rewrite proxy (up.conversations.im) in the path, which means a third party sees the endpoint traffic unless the proxy is self-hosted.

### Gaps
- I could not confirm per distributor whether the server requires a `TTL` header (RFC 8030 makes it mandatory for senders, but I did not verify enforcement), honours `Urgency`, or verifies VAPID signatures. These pages did not cover it: ntfy UnifiedPush/Matrix gateway internals, NextPush's server, and autopush's VAPID verification.
- I did not confirm ntfy.sh's public rate limits or pricing.

## FCM for the Play flavor: can a site's VAPID Web Push reach a native Android app directly?

### Takeaway
Per the UnifiedPush embedded-FCM docs, yes: FCM accepts standard Web Push requests to app instances "out of the box" when the request carries VAPID. A gateway is needed only for app servers that send no VAPID. Whether one FCM registration can accept many different sites' VAPID keys was not documented in what I read.

### Cited Findings
- "Google FCM servers can handle webpush requests out of the box, but they require a VAPID authorization." The VAPID header is "optional with most distributors, but required by FCM." — [embedded FCM distributor kdoc](https://unifiedpush.org/kdoc/embedded_fcm_distributor/)
- Chrome's own Web Push endpoints are FCM URLs. Legacy `android.googleapis.com/gcm/send/...` endpoints are accepted as standard Web Push endpoints, and VAPID replaced the `gcm_sender_id` requirement. — [Chrome: Web Push interop wins](https://developer.chrome.com/blog/web-push-interop-wins)
- autopush (Firefox's push service) can bridge to FCM through the HTTP v1 API with the bridge project's service-account credentials. — [autopush FCM](https://mozilla-services.github.io/autopush-rs/fcm.html)

### Inferences
- The embedded FCM distributor appears to obtain a Web Push-capable FCM endpoint (likely `fcm.googleapis.com/wp/...`) bound to a native Firebase token. This is an inference from the "out of the box" statement; I did not see the URL form documented.
- FCM Web Push subscriptions are normally bound to the VAPID public key given at subscribe time. If the same holds here, WebSpace would need one FCM Web Push registration per site key. This is unverified.
- Fallback relay design, if direct FCM Web Push is not viable: a server that accepts RFC 8030 posts and forwards the still-encrypted body via the FCM HTTP v1 API, as autopush's bridge does.
  - What the relay sees: the encrypted payload, headers, the mapping from endpoint to FCM token, and the site servers' IPs and send timing.
  - What Google sees: the app's FCM traffic.
  - Self-hosted autopush with an FCM bridge is a ready, MPL-2.0 implementation of this design.
- Neither path belongs in the fdroid flavor, since the Firebase/Play Services library is proprietary. In fmain, FCM could be the fallback when no UnifiedPush distributor is installed, which is the pattern the embedded distributor exists for.

### Gaps
- I found no Firebase documentation describing a native app's use of the `/wp/` Web Push endpoint or its quotas. The search returned only browser material, so the "out of the box" claim rests on UnifiedPush's docs.
- I found no FCM pricing or payload-limit statement for this path. FCM data messages are commonly cited at 4 KB, but I did not verify it here.

## iOS/macOS: is anything feasible without running an APNs provider server?

### Takeaway
No source shows a path that avoids an APNs provider. Apple's Web Push (`web.push.apple.com`) serves Safari and Home Screen web apps, and an Apple engineer stated Web Push does not work in apps that use WKWebView. The only relays that exist (ntfy.sh's upstream poll relay, autopush's APNs bridge) are run under a specific app's APNs key, so WebSpace would have to run its own APNs-bridged push server, for example autopush.

### Cited Findings
- An Apple DTS engineer said Web Push Notifications will not work in apps with a WKWebView, though Service Workers do. — [Apple Developer Forums thread 728537](https://developer.apple.com/forums/thread/728537) (summarised by search; post date not checked)
- Web Push is supported for web apps added to the Home Screen as of iOS/iPadOS 16.4. Senders should allow `https://*.push.apple.com`. — [Apple: Sending web push notifications](https://developer.apple.com/documentation/usernotifications/sending-web-push-notifications-in-web-apps-and-browsers)
- WebKit's Declarative Web Push exposes `window.pushManager` without a service worker. A developer reported that WKWebView did not seem to support it in initial tests. — [WebKit: Meet Declarative Web Push](https://webkit.org/?p=16535); [Apple forums thread 760767](https://developer.apple.com/forums/thread/760767) (forum report, not confirmed by Apple)
- ntfy's iOS path:
  - With `upstream-base-url`, "all incoming messages will publish a poll request to the configured upstream server", which "publishes the poll request message to Firebase, which forwards it to APNS".
  - Without it, delivery "can take hours".
  - A self-hosted server sends the text "New message" so iOS can show a generic popup.

  Source: [ntfy config docs](https://docs.ntfy.sh/config/)
- autopush bridges to APNs, keeping messages encrypted in transit through the bridge. — [autopush install](https://mozilla-services.github.io/autopush-rs/install.html)

### Inferences
- ntfy's upstream relay wakes only the ntfy iOS app, because it is signed with ntfy's APNs key. A third-party app such as WebSpace cannot receive those pushes. Building the same scheme for WebSpace means running WebSpace's own relay with WebSpace's APNs key.
- A viable Apple design: a WebSpace-run autopush (or equivalent) that issues RFC 8030 endpoints and bridges to APNs with the encrypted body. A Notification Service Extension (NSE) would then decrypt and render.
  - The ~4 KB APNs payload limit (not verified here) and the base64 overhead of the encrypted body may not fit a full 4096-byte Web Push message. Fetch-on-wake may be needed.
- Running a site's JavaScript service worker `push` handler inside an NSE is not plausible: no WKWebView in an extension, a short time budget, a small memory budget. The NSE could only show a notification built from a decrypted payload that follows a convention such as Declarative Web Push JSON. Otherwise it could only show a generic notice and let the app run the service worker later.
- Background App Refresh (already used by WebSpace, NOTIF-005-I) stays the no-server fallback. It is a pull, not a push, and its timing is at the OS's discretion.

### Gaps
- I could not quote Apple's `UNNotificationServiceExtension` page; the fetch returned only the title. The ~30 s time limit, `serviceExtensionTimeWillExpire`, the `mutable-content: 1` requirement and the ~24 MB memory figure are from general knowledge and unverified.
- I found nothing on UnifiedPush for iOS.
- I did not read App Store Review Guideline 4.5.4 (push notifications) or any rule on relaying third-party content.

## Linux desktop distributors (2026 status)

### Takeaway
The D-Bus spec (DBUS_0.3.0, `Distributor2`/`Connector2`) is current. KUnifiedPush is the listed Linux distributor and can sit on ntfy, Gotify, autopush-rs or NextPush servers. Client libraries exist in C/GObject, Rust and KDE.

### Cited Findings
- KUnifiedPush is the only Linux distributor listed. It "is able to use ntfy server, Gotify server, Mozilla's autopush-rs server or NextPush." — [UnifiedPush distributors](https://unifiedpush.org/users/distributors/)
- Libraries: libunifiedpush (GObject introspection: C, Python), unifiedpush-rs, and KUnifiedPush. — [UnifiedPush implementations](https://unifiedpush.org/developers/implementations/)
- With several distributors present, a connector may use `UNIFIEDPUSH_DISTRIBUTOR` or ask the user. — [UnifiedPush D-Bus spec](https://unifiedpush.org/developers/spec/dbus/)

### Inferences
- On Linux, WebSpace could register over D-Bus through a small native binding (libunifiedpush) and need no server of its own when a distributor is present. Without one (common outside KDE), there is no fallback push. WebSpace's desktop tray mode (NOTIF-018/019) keeps the app alive, so it could also hold a direct Web Push connection itself, for example a built-in autopush websocket client. That is an inference and unverified.

### Gaps
- I did not confirm whether ntfy's desktop client or Mollysocket act as D-Bus distributors in 2026.

## Store policy (Google Play, F-Droid, App Store)

### Takeaway
I verified only F-Droid's anti-feature definitions. The F-Droid page does not mention FCM or UnifiedPush. A UnifiedPush-only fdroid flavor carries no proprietary library. Whether depending on a third-party push server (for example ntfy.sh) earns `NonFreeNet` depends on that service being proprietary, and ntfy, NextPush and autopush are all free software.

### Cited Findings
- NonFreeNet: "applied to apps that promote or depend entirely on a proprietary network service." — [F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)
- NonFreeDep: "applied to apps that require things that are not Free Software in order to run." — [F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)
- Tracking: applies to apps that "track you and/or report your activity to somewhere, either without your permission or by default". Opt-in features with informed consent are exempt. — [F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)
- The F-Droid Anti-Features page does not mention Firebase, FCM, Play Services, push or UnifiedPush. — [F-Droid Anti-Features](https://f-droid.org/docs/Anti-Features/)

### Inferences
- An embedded-FCM or Firebase library in the fdroid flavor would be refused, because proprietary libraries are excluded from the repository (implied by the page's note that tracking is often built on proprietary libraries, which then won't appear). Keeping FCM in fmain only matches the existing flavor split.
- A WebSpace-run relay or APNs bridge sees, per push:
  - the site's server IP;
  - timing;
  - the payload size;
  - the mapping from endpoint to device.

  It never sees the plaintext, since the payload stays `aes128gcm`-encrypted end to end to the app. Running it is an ongoing operational cost (a server, an APNs key, FCM service-account credentials).

### Gaps
- I did not fetch the following within the call budget; a follow-up should:
  - Google Play policy on FCM, foreground services and background service starts for push;
  - F-Droid Inclusion Policy text;
  - how Tusky, Molly or Element ship UnifiedPush versus FCM on F-Droid;
  - App Store Review Guidelines on push and on relaying third-party content.
