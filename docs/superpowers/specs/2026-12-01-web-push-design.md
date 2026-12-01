# Web Push for sites: design

Status: draft for approval. Research behind it:
[reports/WebSpace push privacy and policy.md](../../../reports/WebSpace%20push%20privacy%20and%20policy.md)
and its notes under `research_notes/`.

## Intent

- Sites that run their own Web Push (apodex.ai, issue #1159) feature-detect
  `PushManager`, which no embedded engine gives an app (Android WebView,
  WKWebView, WPE). They show "not supported" and never notify while the app
  is away.
- WebSpace becomes the push user agent itself: it hands the site a real
  endpoint and keys, receives the site's encrypted pushes, decrypts them and
  posts the notification as the site.
- Why this shape: the user's decisions, in order:
  - no FCM in any flavor;
  - no distributor app that WebSpace builds or ships; receiving through a
    distributor the user already has (UnifiedPush) may come later as another
    transport;
  - WebSpace connects to the push server itself;
  - one connection per site, over that site's own route;
  - the push server is customizable: app-wide, with a per-site override.

## Goals

1. **Page `PushManager`.** A site's own documents see `PushManager`,
   `ServiceWorkerRegistration.prototype.pushManager`, `PushSubscription`
   and `PushSubscriptionOptions`, and `subscribe()` returns a working
   subscription. It must pass:
   - apodex.ai's check (`'serviceWorker' in navigator && 'PushManager' in window`);
   - Firebase's page-side `isWindowSupported`;
   - OneSignal's `supportsVapidPush`.

   The required names are in the report, section 2.2.
2. **App-held keys.** One P-256 key pair and one 16-byte auth secret per
   (site, origin). They are kept by the app and never by the page, and never
   reach a backup, a QR share or the site's JSON.
3. **WebSpace's own push client**, with two server kinds behind one interface:
   - **Mozilla autopush:** WebSocket, the protocol Firefox speaks. The
     default is `wss://push.services.mozilla.com/`; self-hosted works too.
   - **ntfy-compatible:** HTTP stream on `up*` topics; ntfy.sh or any ntfy
     server.
4. **One connection per site.** Each subscribed site has its own connection,
   made through `OutboundProxy.ofSite`: direct, the site's proxy, or the
   site's Tor circuit. Each site has its own autopush uaid or ntfy topics,
   so the push server sees no identifier shared across sites, and Tor and
   proxy sites get push.
5. **Delivery.**
   - **Live:** while the app process runs, each subscribed site's connection
     stays open. On Linux and macOS, closing the window only hides it
     (NOTIF-018), so delivery stays live there.
   - **Catch-up:** at every background wake (Android WorkManager, iOS
     `BGAppRefreshTask`), each subscribed site connects briefly, drains
     stored messages, acks them and posts. No webview is needed.
6. **Notification from the payload**, tried in order:
   1. a Declarative Web Push payload (`web_push: 8030`, `notification.title`/`body`/`navigate`);
   2. the common JSON shape (`title`, `body`, `data.url`; apodex.ai's);
   3. a generic notice with the site's name.

   The post always goes through `NotificationService.show` with the site's
   own `siteId` (NOTIF-010). A tap opens the payload's URL only if the
   site's `SiteOrigins` owns it, otherwise the site.
7. **Settings.**
   - **App Settings, Network: "Push server".** A kind (autopush or ntfy)
     and a URL; Mozilla autopush is the default.
   - **The site's Network screen: "Push server".** It follows the app or
     sets its own (`Scoped<T>`).
   - **The site's settings: "Push subscriptions".** It lists the origins
     subscribed, with a remove button for each.

## Non-goals

- Running the site's own service-worker `push` handler (spike S1 in the
  report). The page never sees the push. Sites that need their worker,
  Firebase background messages among them, get the payload as a
  notification and nothing more.
- UnifiedPush distributors, FCM, an APNs relay, and silent pushes
  (`userVisibleOnly: false` is refused).
- Changing the existing 15-minute headless reload of notification sites
  (NOTIF-016). Skipping it for subscribed sites is a later idea.

## Anti-goals (a failure even if it works)

- A Tor or proxied site's push traffic leaving by any route other than its
  own.
- An identifier the push server could use to join two sites:
  - a shared uaid or topic;
  - one socket for two sites.
- Push secrets in a backup, a QR share, logs, or plaintext anywhere.
- `PushManager` shown where `subscribe()` cannot succeed. A site keeps its
  honest "not supported" in each of these cases:
  - the site's notifications are off;
  - the site is archive-tier;
  - the site is incognito;
  - the device has no `MULTI_PROFILE`, where NOTIF-001 already hides
    notifications;
  - the site's push server is unreachable by design (for example, Tor is
    off for a Tor site).
- A foreground service (NOTIF-015). Any WorkManager change keeps
  `setExpedited` to API 31 and up.
- A fetch at delivery outside the site's route. Icon and image URLs in a
  payload are not fetched; the site's cached icon is used instead.

## Constraints (from CLAUDE.md and the specs)

- **Pure engines.** Decisions live in pure engines with boundary tests:
  - subscribe rules, decryption, payload classification;
  - each server protocol's state machine, driven by fakes that model the
    server.

  Fakes go in `test/helpers/` (`FakeAutopushServer`, `FakeNtfyServer`).
- **Page script.** It is one file, `lib/js/push_manager.js`, read through
  `PageJs`, with a sample config in `test/js/helpers/page_js_samples.js`.
  It installs through a `ShimGroup` with `ShimFrames.all`. Dart decides who
  may subscribe from the platform's frame origin (`requesterOf`,
  `Standing.own` only), never from the page.
- **Per-site push server.** It is one `SiteField` plus a `SitePosture`
  field, so it reaches headless checks and nested screens too. The
  app-wide server is one `AppPref`.
- **Secrets.**
  - Storage: a `SecureJsonStore` on `Keystores.credentials` (`first_unlock`,
    so a locked-device wake can read it).
  - Sweep: an `OrphanStore` value with scope `session`, so incognito and
    deleted sites lose theirs.
  - Gates: an export test in the PWD-005 style, an entry in
    `test/js/secret_stores_export.test.js`, and no plaintext fallback
    (PWD-006).
- **Ids are types.** Extension types, for example `PushChannelId` and
  `PushTopic`, never `String`.
- **Connections.** Every connection goes through `OutboundHttpFactory` and
  `OutboundProxy.ofSite`, so `raw_http_client` holds. A WebSocket is opened
  over the factory's client.
- **Errors.** No catch-alls: socket, WebSocket and format failures are
  caught by type.
- **Strings.** User-facing strings go through ARB, with translations in
  their own commit.
- **Specs.** Replace NOTIF-002's out-of-reach scenario. Add NOTIF-023
  onward (adapted from the report's section 10 to this design), a LEAK-007
  coverage row for the push connection (site route), an ARCH-006 audit
  note, and ECDH P-256 and HKDF in EXPORT-002's primitives.
- **Formal model.** The push connections and the catch-up write no
  variable of `activation.tla` (no webview, no `loaded`, no `headless`), so
  they run outside the wake's step table. The catch-up runs in
  `BackgroundSitesController.wake` beside the wake engine, not inside it.
  The builder must confirm this holds; if any part reads or writes a model
  variable, it needs a step table and a `verify.sh` run.
- **No Android SDK here.** Dart and JS are tested here; native changes, if
  any, are checked by CI. The design aims for no new native code: the
  client is Dart.

## Approaches considered

| Approach | Trade-off | Decision |
|---|---|---|
| A. A UnifiedPush distributor app on the device | Real-time when the app is dead; the user installs another app; Android only | Not now. Never one built by WebSpace. An existing distributor may come later as another transport |
| B. WebSpace's own client to a push server | No extra app; works on every platform; with the app dead, a push lands at the next wake | **Chosen** |
| Shared connection for the app | One socket; the push server joins every site with the device IP; Tor and proxy sites excluded | Rejected by the user |
| One connection per site over its route | N sockets; nothing shared across sites; Tor and proxy sites supported | **Chosen**, with no shared option |

## Data flow

1. **Subscribe.** The site's page calls
   `reg.pushManager.subscribe({userVisibleOnly: true, applicationServerKey})`.
   The shim calls the `webPushSubscribe` handler.
2. **Decide.** Dart resolves the requester from the platform. The engine
   applies the spec's rules:
   - `NotAllowedError` when the requester is not own, notifications are
     off, or the site is ineligible;
   - `InvalidStateError` for a different key on an existing subscription;
   - the existing subscription for the same key.
3. **Register.** The site's push client connects if needed (autopush:
   `hello` with the site's uaid) and registers a channel bound to the
   site's VAPID key. Autopush returns a `/wpush/v2/` endpoint, which
   refuses unsigned senders. ntfy uses a fresh `up*` topic, with the
   endpoint carrying `?up=1`.
4. **Store and return.** The store writes the record (keys, auth, endpoint,
   channel or topic, VAPID key). The page gets
   `{endpoint, expirationTime: null, keys: {p256dh, auth}}`.
5. **Receive.** The site's server POSTs an `aes128gcm` push. The push
   server delivers it on the site's open connection, or keeps it until the
   next connection: autopush for up to its TTL (30 days at most), ntfy.sh
   for 12 h.
6. **Post.** The client hands the bytes to the engine, which decrypts and
   classifies them. `NotificationService.show` posts as the site, and the
   client acks: autopush `ack`, ntfy's last id saved.
7. **Lost state.** A record is marked lost when:
   - autopush resets the uaid (60 days idle, or more than 150 stored
     messages);
   - ntfy answers 410.

   `getSubscription()` then returns null, so the site re-subscribes when
   next opened. The site's "Push subscriptions" row says it was lost.

## Left to the builder

- **Crypto library.** `pointycastle` (already a dependency) or
  `cryptography` plus `pointycastle` for ECDH. The RFC 8291 Appendix A
  vector must pass either way.
- **Files.** The split of files under `lib/services/` and
  `lib/controllers/`, within the layer rules.
- **Timings.** Reconnect backoff, and how long a catch-up waits for stored
  messages (autopush sends them right after `hello`; for ntfy, `poll=1`
  since the last id).
- **Copy.** The exact settings copy.
