# IP-address and cross-site identity exposure from a working W3C Push API in WebSpace

Research date: 2026-12-01, about 35 tool calls. Source code was read from shallow clones at these commits:
- autopush-rs `1ff1292` (2026-11-25);
- ntfy `f2a23b1` (2026-11-27, master; I did not check which release first carries each line quoted);
- android-embedded_fcm_distributor `43c6786` (2025-05-26);
- NextPush server (uppush) `77ff1b7` (2026-11-04);
- Chromium `main` as served on 2026-12-01.

Everything under "Inferences" is my reasoning, not a source's statement. This file does not repeat `transports.md` or section 4 of `repo_integration.md`. Those notes already cover:
- the distributor list;
- ntfy's 507 and 410 codes;
- autopush's FCM and APNs bridges;
- the BUG-030 rule (a connection is either the site's or the app's);
- the LEAK-007 coverage row a distributor connection would need;
- the first sketch of what the push server learns.

## 1. Normative text: what the Push API, RFC 8030 and RFC 8292 require and admit

### Takeaway
The Push API forbids an endpoint that lets anyone but the push service derive the user's device, identity or location. It also forbids reusing a dead endpoint. RFC 8030 §8.2 forbids correlating any two push URIs by their contents, and it explicitly accepts two leaks:
- the push service's host itself;
- traffic analysis.

Both specs say metadata (who, when, how often, how large) stays visible to the push service. VAPID (RFC 8292) adds a stable per-application-server identity on every request, sent to the push service and nobody else.

### Cited Findings
- **Push API, Security and privacy considerations, on metadata.** "The contents of a push message are encrypted [[RFC8291]]. However, the push service is still exposed to the metadata of messages sent by an application server to a user agent over a push subscription. This includes the timing, frequency, and size of messages. Other than changing push services, which user agents may disallow, the only known mitigation is to increase the apparent message size by padding." — [W3C Push API (Editor's Draft)](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Push API, on third parties.** "There is no guarantee that a push message was sent by an application server having the same origin as the web application. The application server is able to share the details necessary to use a push subscription with a third party at its own discretion." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Push API, the endpoint rule.** "The push endpoint MUST NOT expose information about the user to be derived by actors other than the push service, such as the user's device, identity or location. See the Privacy Considerations in [[RFC8030]] for the exact requirements." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Push API, the reuse rule.** "The push endpoint of a deactivated push subscription MUST NOT be reused for a new push subscription. This prevents the creation of a persistent identifier that the user cannot remove. This also prevents reuse of the details of one push subscription to send push messages to another push subscription." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Push API, attribution.** Waking a service worker can cause "resource usage, such as network traffic, that the user agent SHOULD attribute to the web application that created the push subscription." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Push API, on cross-origin reuse.** The spec text I read has no explicit rule forbidding one endpoint across origins. Cross-origin separation comes only from the two rules above and RFC 8030's uncorrelatable-URI rule. The only key-reuse rule is that `applicationServerKey` "MUST be a different value to the one used for message encryption [[RFC8291]]." — [W3C Push API](https://w3c.github.io/push-api/)
- **RFC 8030 §8.2, Privacy Considerations:**
  - "Push message confidentiality does not ensure that the identity of who is communicating and when they are communicating is protected."
  - "The URIs provided for push resources MUST NOT provide any basis to correlate communications for a given user agent. It MUST NOT be possible to correlate any two push resource URIs based solely on their contents. This allows a user agent to control correlation across different applications or over time."
  - "User and device information MUST NOT be exposed through a push or push message URI."
  - "push URIs established by the same user agent or push message URIs for the same subscription MUST NOT include any information that allows them to be correlated with the user agent."
  - "Note: This need not be perfect as long as the resulting anonymity set ([RFC6973], Section 6.1.1) is sufficiently large. A push URI necessarily identifies a push service or a single server instance. It is also possible that traffic analysis could be used to correlate subscriptions."
  - "A user agent MUST be able to create new subscriptions with new identifiers at any time."

  Source: [RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2)
- **RFC 8030 §8.1, on the Topic header.** "The Topic header field exposes information that allows more granular correlation of push messages on the same subject. This might be used to aid traffic analysis of push messages by the push service." — [RFC 8030 §8.1](https://www.rfc-editor.org/rfc/rfc8030#section-8.1)
- **RFC 8030 §8.5, Logging Risks.** "Server request logs can reveal subscription-related URIs or relationships between subscription-related URIs for the same user agent." — [RFC 8030 §8.5](https://www.rfc-editor.org/rfc/rfc8030#section-8.5)
- **RFC 8030 §8.4.** "A push service is also able to deny service to user agents. Intentional failure to deliver messages is difficult to distinguish from faults." — [RFC 8030 §8.4](https://www.rfc-editor.org/rfc/rfc8030#section-8.4)
- **RFC 8292, why authentication is not mandatory.** Requiring push services to authenticate application servers "would also degrade the privacy-preserving properties the protocol provides." — [RFC 8292 §1](https://www.rfc-editor.org/rfc/rfc8292#section-1)
- **RFC 8292, what VAPID reveals and to whom.** All of it is sent to the push service in the `Authorization: vapid t=<JWT>, k=<key>` header:
  - At minimum VAPID "provides a stable identity for the application server, though this could also include contact information, such as an email address."
  - "A consistent identity can be used by a push service to establish behavioral expectations for an application server."
  - The `aud` claim "MUST include the Unicode serialization of the origin ... of the push resource URL", binding the token to a push service and making it "reusable for all push resource URLs that share the same origin".
  - The optional `sub` claim "SHOULD include a contact URI for the application server as either a 'mailto:' ... or an 'https:' URI."
  - "The public key of the application server serves as a stable identifier for the server."
  - "An application server that changes its signing key breaks linkability between push messages that it sends under different keys."
  - "Application servers are therefore encouraged to reuse tokens."

  Source: [RFC 8292 §1.1, §2, §2.1, §4, §5](https://www.rfc-editor.org/rfc/rfc8292)
- **RFC 8292 §4.1, restricted subscriptions.** The user agent sends the application server's public key to the push service when it creates the subscription (a `"vapid"` member in an `application/webpush-options+json` body). So the push service learns each site's key at subscribe time, before any push. — [RFC 8292 §4.1](https://www.rfc-editor.org/rfc/rfc8292#section-4.1)

### Inferences
- The specs place the push service inside the trust boundary for metadata. The guarantee is only that the site, network observers and other sites cannot link endpoints by their bytes. A WebSpace design satisfies the spec if every (site, origin) endpoint is uncorrelatable by content. It does not have to hide anything from the distributor's server, and the specs do not expect it to.
- RFC 8030's note ("A push URI necessarily identifies a push service or a single server instance ... the resulting anonymity set ... is sufficiently large") is the normative hook for the self-hosted-host problem (section 3). A host that serves one user has an anonymity set of one. That arguably fails the "sufficiently large" condition even when every path is random.
- The VAPID `k` (the site's public key) is effectively a site identifier toward the push service, and `sub` often names the site's operator. So the push service can label each subscription with the site even without reverse-resolving sender IPs.

### Gaps
- I quoted the W3C Editor's Draft as served on 2026-12-01, not a dated Working Draft.
- I did not find spec text that addresses a user agent sharing one push channel across several origins. WebSpace's one-registration-per-(site, origin) plan matches Chromium's per-subscription identifiers (section 3), but no Push API sentence requires it.

## 2. Does a site's server learn the device's IP or online state from push itself?

### Takeaway
No transport I checked lets the device contact the application server during delivery, so push alone never gives a site the device's IP. The only path is a request the app makes because of a delivery: an icon fetch, a service-worker fetch, or the user tapping. None of the servers checked implement RFC 8030 push receipts. TTL=0 gives no live online/offline oracle:
- autopush answers 201 whether the message was delivered, stored or dropped;
- NextPush raises TTL 0 to at least 10 seconds.

ntfy is the exception, with two slower signals:
- a coarse liveness signal (507 if no subscriber was active within about a day, 410 after 4 days);
- in current master, rate-limit headers on each publish that report the remaining daily message quota of the subscriber's visitor bucket (IP prefix or account). Every UnifiedPush topic of one device draws on that one bucket (see Inferences: a likely cross-site correlation oracle).

### Cited Findings
- **RFC 8030 receipts and TTL:**
  - Receipts are requested with `Prefer: respond-async`.
  - The push service returns a receipt subscription link (`urn:ietf:params:push:receipt`). It then answers 204 to the application server when the user agent acknowledges, or 410 if it gives up.
  - "A Push message with a zero TTL is immediately delivered if the user agent is available to receive the message ... an application server cannot rely on receiving acknowledgement receipts for zero TTL push messages."
  - "If the user agent is unavailable, a push message with a zero TTL expires and is never delivered."

  Source: [RFC 8030 §5.1, §5.2, §6.2](https://www.rfc-editor.org/rfc/rfc8030#section-5.1)
- **Receipts in the server sources:**
  - I searched autopush-rs, ntfy's `server/*.go` and NextPush's `lib/` for `respond-async`, `urn:ietf:params:push:receipt` and receipt handling.
  - autopush-rs has none, apart from the device-side websocket ACK ("Acknowledge receipt of one or more Push Notifications").
  - ntfy and NextPush have none.
  - Inference from absence in code: no receipt subscriptions exist on these three servers. Sources: [autopush-rs on_client_msg.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autoconnect/autoconnect-ws/autoconnect-ws-sm/src/identified/on_client_msg.rs), [ntfy server](https://github.com/binwiederhier/ntfy/tree/f2a23b1d3838372b70a6cadb0f0c236775d11269/server), [uppush lib](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib)
- **autopush, TTL=0 to an offline device:**
  - If no node holds the client, or the node does not accept, then `if notification.headers.ttl == 0` the router logs "Notification has a TTL of zero and was not successfully delivered, dropping it" and returns `make_delivered_response`.
  - `make_delivered_response` and `make_stored_response` both return `StatusCode::CREATED` with the same `Location` (`/m/<message_id>`) and `TTL` headers.

  Source: [autopush-rs autoendpoint/src/routers/webpush.rs L81-185, L355-392](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autoendpoint/src/routers/webpush.rs)
- **ntfy, the 507/410 liveness signal:**
  - A UnifiedPush publish with no live "rate visitor" is refused with 507 ("cannot publish to UnifiedPush topic without previously active subscriber"), or with 410 if the topic is abandoned.
  - The code comment: "A topic abandoned for unifiedPushAbandonedAfter gets a 410 instead". `unifiedPushAbandonedAfter = 4 * oneDay`.
  - A rate visitor is live while a subscriber is connected, or for `rateVisitorLiveFor = oneDay` after its subscriber was last active.

  Sources: [ntfy server.go L1128-1139](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L1128-L1139); [server_rate_visitor.go L14-37](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_rate_visitor.go#L14-L37)
- **ntfy, the shared quota on `up*` topics:**
  - Topic messages are charged to the subscriber's visitor: `unifiedPushTopicPrefix = "up" // Temporarily, we rate limit all "up*" topics based on the subscriber`.
  - `SetRateVisitor(t.ID, v.MaybeUserID(), v.MaskedIP())` is called for every `up*` topic a subscriber's stream opens.

  Sources: [server.go L182](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L182), [server.go L1992-2040](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L1992-L2040)
- **ntfy, the rate-limit headers.** When a publish is charged to that visitor, ntfy calls `vrate.MessageAllowed()` and then `setRateLimitHeaders(w, d)`:
  - It writes a policy header (`"<kind>";q=<quota>;w=<window>`) and a current-state header (`"<kind>";r=<Remaining>;t=<reset>`).
  - `MessageAllowed` draws from `v.env.limiter.Allow(v.key, ...)`, keyed by the visitor's key (IP prefix, or user).

  Sources: [server.go L1140-1144](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L1140-L1144), [server_middleware.go L73-85](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_middleware.go#L73-L85), [visitor.go L89-104, L189-194](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/visitor.go#L89-L194)
- **ntfy, IP keying and opt-in.**
  - Visitor IP keying is masked to `visitor-prefix-bits-ipv4` (default 32) and `visitor-prefix-bits-ipv6` (default 64).
  - Subscriber-based limiting is opt-in (`visitor-subscriber-rate-limiting`, default `false`).

  Source: [ntfy docs/config.md](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/config.md) (table rows `visitor-subscriber-rate-limiting`, `visitor-prefix-bits-*`)
- **NextPush, TTL=0.** It does not honour TTL 0: `// TODO manage 0 seconds ttl` then `max($pushConfig->ttl, 10)`. A successful push returns 201 with `TTL` and `Location` headers; failures are 404, 401, 403 or 500. — [uppush UnifiedPushProviderController.php L100-115, L319-336](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Controller/UnifiedPushProviderController.php)

### Inferences
- **IP.** Under all four transports, the site's server talks only to the push service, and the push service talks only to the device. Unless an RFC 8030 receipt were relayed (none of these servers implements one), the site learns the device IP only from a request the app makes because of the push:
  - an icon or image fetch;
  - a service worker's `fetch()`;
  - a page load when the user taps.

  Each of those goes over the site's own route if WebSpace routes it through `OutboundProxy.ofSite` or the site's webview proxy.
- **Online oracle.** autopush returns the same 201 and headers for delivered, stored and TTL-0-dropped messages, so a status-code oracle does not exist there. Response latency may still differ: the direct path makes an HTTP call to the connection node, while the stored path writes to Bigtable and re-reads the router table. I did not measure whether that gap is observable; treat it as a theoretical timing channel.
- **ntfy liveness (507/410).** These codes tell a site "no subscriber for over a day" or "for over four days". That reveals long-offline or uninstalled state, not live presence.
- **ntfy cross-site oracle (strongest finding, from code reading, not documented as such):**
  - On a server with `visitor-subscriber-rate-limiting: true`, every `up*` topic the device's distributor subscribes to is charged to the same visitor key: the device's IP prefix, or its ntfy account.
  - Each site's publish response carries a RateLimit header with the remaining count of that shared daily bucket.
  - Two colluding sites (or one tracker present on many sites) could push in turn and watch the counter fall by the other's pushes, confirming the two endpoints belong to one subscriber.
  - A 429 for one site after another site's burst is the same signal.
  - The bucket is keyed by IP prefix, so devices behind one NAT or /64 share it. The signal identifies "same network or account", which for a home or mobile IPv6 /64 is usually one device or household.
  - I did not verify whether ntfy.sh enables subscriber rate limiting or emits these headers today, or which release introduced the headers.

### Gaps
- FCM Web Push (`fcm.googleapis.com/fcm/send/...`) and Mozilla's production autopush: I found no documentation of their response to TTL=0 for an offline device, or of receipt support. FCM's behaviour is closed source.
- I did not test latency differences empirically on any service.
- Whether Conversations' `up.conversations.im` rewrite proxy changes status codes was not checked.

## 3. Endpoint linkability across sites, per transport

### Takeaway
On public shared hosts the endpoint bytes do not link two sites' subscriptions:
- ntfy.sh `up` topics are random per registration;
- autopush endpoints are Fernet ciphertexts;
- NextPush tokens are random per app;
- Chrome-style FCM uses a new Instance ID per subscription.

The host is the leak:
- A self-hosted ntfy, autopush or NextPush host used by one person is a cross-site identifier, visible to every site and to every third-party SDK vendor that sees the endpoint.
- For the UnifiedPush embedded FCM distributor, the endpoint is `https://fcm.googleapis.com/fcm/send/<token>`, minted by Google Services Framework per `wp:<channelId>` subtype with the site's VAPID key as sender. Whether those tokens share an install-level prefix is undocumented.

### Cited Findings
- **ntfy topics.** UnifiedPush topics start with `up`, and `unifiedPushTopicLength = 14` (`up` plus 12 characters). The example endpoint in the Matrix gateway comments is `"pushkey": "https://ntfy.sh/upDAHJKFFDFD?up=1"`. — [ntfy server.go L182-183](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L182-L183); [server_matrix.go L54](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_matrix.go)
- **autopush endpoints:**
  - The server builds them as `.../wpush/v1/<fernet(uaid ‖ chid)>`, or `.../wpush/v2/<fernet(uaid ‖ chid ‖ sha256(vapid_key))>` when a VAPID key was given.
  - The source comment: "v1 is the uaid + chid / v2 is the uaid + chid + sha256(key).bytes".

  Source: [autopush-common/src/endpoint.rs L9-47](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs#L9-L47)
- **autopush, why the UAID is hidden.** "since the endpoint contains an identifier that can be easily traced back to a specific device, and therefore a specific user, there is the risk that a user might inadvertently disclose personal information via their metadata. To prevent this, the server obscures the UAID and CHID pair to prevent casual determination. As an example, it is possible for a user to get a Push endpoint for two different accounts from the same User Agent. If the UAID were disclosed, then a site may be able to associate a single user to both of those accounts." — [autopush-rs architecture, "Push Endpoint Length"](https://mozilla-services.github.io/autopush-rs/architecture.html)
- **autopush, the UAID's lifetime.** It is "a persistent identifier of the browser instance". The architecture doc (as summarised by search) says it stays the same across restarts. — [autopush-rs architecture](https://mozilla-services.github.io/autopush-rs/architecture.html)
- **NextPush:**
  - The push route is `POST /push/{token}` in the Nextcloud app, served under the user's Nextcloud host (`index.php/apps/uppush/...`).
  - Tokens come from `Utils` "Generates a random UUID": `base64_encode(random_bytes(20))`, url-safe.

  Source: [uppush appinfo/routes.php L50-59](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/appinfo/routes.php); [uppush lib/Utils.php L14-18](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Utils.php)
- **UnifiedPush embedded FCM distributor:**
  - Endpoint constant: `ENDPOINT = "https://fcm.googleapis.com/fcm/send/%s"` (filled with the FCM token).
  - Registration: an intent to Google Services Framework (`GSF_PACKAGE`) with `EXTRA_SCOPE "GCM"`, `EXTRA_SENDER = vapid`, `EXTRA_SUBTYPE = "wp:$channelId"`, and a `kid` of `0:<channelId>` or `1:<channelId>`.
  - Without VAPID, endpoints go through a gateway; the default is `https://fcm.distributor.unifiedpush.org/wpfcm?t=<token>` ("Please host your own gateway if possible").

  Sources: [Constants.kt L31](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/Constants.kt); [Utils.kt L80-105](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/Utils.kt); [DefaultGateway.kt](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/DefaultGateway.kt)
- **Chromium:**
  - Each new subscription gets a fresh app id: "String that should be passed to push services like GCM to identify a particular Service Worker (so we can route incoming messages). Example: `wp:https://foo.example.com:8443/#9CC55CCE-B8F9-4092-A364-3B0F73A3AB5F`".
  - New ids carry a `-V2` suffix and "All new push subscriptions use Instance ID tokens". The GUID is `base::Uuid::GenerateRandomV4()` per subscription.

  Sources: [components/push_messaging/app_identifier.h L58-61](https://chromium.googlesource.com/chromium/src/+/main/components/push_messaging/app_identifier.h); [app_identifier.cc L22-96](https://chromium.googlesource.com/chromium/src/+/main/components/push_messaging/app_identifier.cc)
- **FCM token structure.** Community reports (not Google docs): the part of an FCM token before the colon matches the instance ID, and tokens look like `<id>:APA91b...`. Firebase's own token docs describe the lifecycle, not the format. — [Firebase: manage tokens](https://firebase.google.com/docs/cloud-messaging/manage-tokens) (no format given); the Stack Overflow claim was surfaced by search only, and its mirror returned 401, so it is unverified.

### Inferences
- **ntfy.sh.** Two sites' topics `upXXXXXXXXXXXX` share only the host `ntfy.sh` and the `?up=1` suffix, with a very large anonymity set. The topic's randomness is per registration, so content-unlinkable. I did not read the Android app's topic generator: the 12-character random suffix is assumed from the length constant.
- **Self-hosted ntfy (e.g. `ntfy.alice.example`), NextPush (the user's Nextcloud host) and self-hosted autopush.** The host alone links every subscription across every site. It may also name the person (a personal domain). This defeats RFC 8030 §8.2 through the anonymity-set clause. It is the dominant cross-site identifier in the UnifiedPush world.
- **Conversations (`up.conversations.im`).** That host is shared, so content linkability depends on its token format, which I did not check.
- **Mozilla autopush (Sunup).** The Fernet ciphertext uses a random IV per encryption (a Fernet property, not verified in this code), so two endpoints for one UAID do not match bytewise. Only the push service, holding the key, can link them. Sunup endpoints share `updates.push.services.mozilla.com` (or Sunup's configured server) with every Firefox user, which is a large anonymity set.
- **Embedded FCM in WebSpace's fmain flavor.** Each (site, origin) registration would be a separate `wp:<channelId>` subtype with a different sender (the site's VAPID key). Whether GSF returns tokens whose pre-colon part is a per-app (package) Instance ID shared across subtypes is the open question:
  - If it is shared, every endpoint WebSpace gives every site would carry the same install-wide prefix: a stable cross-site identifier visible to every site and SDK vendor.
  - Chrome avoids this by minting a separate Instance ID per subscription.
  - This must be tested empirically on a device before shipping. Compare tokens from two registrations, and if the prefix matches, rotate or reject.
- **Self-hosted FCM gateway.** A gateway endpoint (`https://<gateway>/wpfcm?t=<token>`) exposes the raw FCM token in the URL, plus the gateway host. A self-hosted gateway host links like a self-hosted ntfy host.

### Gaps
- No Google documentation states how Google Services Framework derives tokens for `subtype`-scoped registrations from a native app, or whether they share an Instance ID prefix. This needs a device test.
- I did not read the ntfy-android topic generator, Sunup's or KUnifiedPush's registration code, or Conversations' rewrite-proxy token format.

## 4. The push service's view, and how it compares with Google Play Services today

### Takeaway
Every push service here learns:
- the device's IP continuously, over the distributor's persistent connection;
- the set of sites the device subscribes to (VAPID `k` at subscribe time, VAPID `k`/`sub` and sender IP on every push);
- the timing, frequency and size of each site's pushes.

Each service can join all of it under one per-device identifier: the UAID (autopush), the subscriber visitor/IP or account (ntfy), the Nextcloud account (NextPush), or the FCM token/Android ID (FCM). On a stock Android phone, Google already holds a persistent Play Services connection and sees every FCM app's push timing. FCM-backed site push therefore adds per-website granularity, not a new channel. With UnifiedPush, the user moves this view to a party of their choice, which may be themselves.

### Cited Findings
- **The push service's view, per the specs:**
  - The Push API says the push service sees "timing, frequency, and size" ([W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)).
  - RFC 8292: VAPID gives "a stable identity for the application server", and the subscription request carries the server's public key ([RFC 8292](https://www.rfc-editor.org/rfc/rfc8292#section-4.1)).
- **autopush:**
  - The endpoint plaintext is `uaid ‖ chid ‖ sha256(vapid key)` ([endpoint.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs)).
  - The router "check[s] the node_id for the corresponding UAID". Subscribed channels are stored as chids under the UAID record ([autopush-rs architecture](https://mozilla-services.github.io/autopush-rs/architecture.html)).
- **ntfy:** it records the subscriber's masked IP (or user id) against each `up*` topic as its rate visitor (`SetRateVisitor(t.ID, v.MaybeUserID(), v.MaskedIP())`). — [ntfy server.go L2036](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L2036)
- **ntfy Play flavor and FCM.** "The ntfy Android app uses Firebase only for the main host `ntfy.sh`, and only in the Google Play flavor of the app. It won't use Firebase for any self-hosted servers, and not at all in the F-Droid flavor." — [ntfy docs: phone](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/subscribe/phone.md#L107-L108)
- **What ntfy sends through Firebase.** ntfy's Firebase forwarder puts the message's `topic`, `time`, `message` and `encoding` fields into the FCM data map. UnifiedPush binary messages use the base64 encoding ("Used mainly for binary UnifiedPush messages"). It sends only a `poll_request` when anonymous read is not allowed. — [server_firebase.go L229-258](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_firebase.go); [server.go L180](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L180)
- **Embedded FCM.** It hands each site's VAPID public key to Google Services Framework as `EXTRA_SENDER`/`EXTRA_SUB` at registration. — [Utils.kt L80-96](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/Utils.kt)
- **Chrome already uses FCM.** Chrome's own Web Push endpoints are FCM URLs (already cited in transports.md: [Chrome: Web Push interop wins](https://developer.chrome.com/blog/web-push-interop-wins)).
- **Chrome's admin documentation.** Google's Chrome Enterprise page on Web Push Messaging states, as summarised by search, that Chrome "collects and sends data to Google to monitor usage and ensure user data is secure and protected" when push is used. — [Google: Web Push Messaging (Chrome Enterprise)](https://support.google.com/chrome/a/answer/13617302) (search summary; not fetched)

### Inferences
- **What the push service can build.** A list of the form (device id, current IP, [site VAPID key → site identity via `sub` or sender IP/rDNS], push timestamps and sizes), live. This is the same view Google has of a Chrome user's web push, and Mozilla of a Firefox user's.
- **What changes for WebSpace users:**
  - **Play flavor with embedded FCM or a Play-flavor ntfy on ntfy.sh.** Google gets per-site keys (embedded FCM) or per-topic timing and ciphertext (ntfy.sh's FCM relay), on top of the app-level push metadata it already has for every FCM app.
  - **F-Droid ntfy with self-hosted ntfy or NextPush.** The view stays with the user's own server.
  - **Sunup.** Mozilla gets the view.
- **Per-site Tor or proxy routes.** The push service's view is the cross-site join that per-site routes were built to prevent (see section 7). The push service sees the real device IP (the distributor's) next to the list of sites, even for sites the user only ever reached over Tor.
- **Logging.** RFC 8030 §8.5 notes that logs alone reveal relationships between one user agent's URIs. Retention is the operator's policy.

### Gaps
- I found no Mozilla statement of autopush IP logging or retention. Search returned only unrelated Mozilla retention notices (subscription services: 90 days; an old bug: 7 days for another feature), so this is open.
- I found no Google statement of what FCM retains about Web Push senders or VAPID keys, and no source on what a stock phone's Play Services connection reports. The comparison above rests on general knowledge and is marked as inference.
- ntfy.sh's privacy policy and log retention were not read.

## 5. Third-party push SDK vendors (OneSignal, Firebase) receiving endpoints from many sites

### Takeaway
A vendor that sends pushes for many customer sites receives each site's subscription (endpoint, `p256dh`, `auth`). The Push API explicitly allows this sharing. On public shared hosts with per-subscription random endpoints, the vendor cannot link one user across its customers from the endpoint alone. With a self-hosted ntfy, NextPush or autopush host, or an FCM token with a shared install-level prefix, the endpoint links the user across every customer site that uses the vendor. The vendor also sees the same push-service responses (section 2), so the ntfy quota oracle needs no collusion between sites, only one vendor.

### Cited Findings
- **The Push API allows sharing.** "The application server is able to share the details necessary to use a push subscription with a third party at its own discretion." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Endpoint formats** that are host-unique (self-hosted) or content-random (public): see section 3's sources ([ntfy server.go](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L182-L183), [autopush endpoint.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs), [uppush Utils.php](https://codeberg.org/NextPush/uppush/src/commit/77ff1b7737602e66251d76b680fffde7f1800bec/lib/Utils.php)).
- **UnifiedPush endpoint checks.** UnifiedPush tells application servers to resolve and reject endpoints on non-global IPs (already cited in transports.md: [UnifiedPush intro](https://unifiedpush.org/developers/intro/)). So a vendor resolves the endpoint host, which also reveals self-hosting.

### Inferences
- **Linkage per transport:**
  - Shared public host with random path (ntfy.sh, Mozilla, FCM with per-registration Instance IDs): little linkage beyond the host. Linking would need timing correlation, or the ntfy quota oracle (section 2).
  - Self-hosted host: the vendor links the user across its customer sites deterministically, and may resolve the host to a name or IP the user owns. A home Nextcloud on a residential IP would hand the vendor something close to the user's home IP.
  - FCM tokens: depends on the unresolved prefix question (section 3).
- **WebSpace's control.** WebSpace cannot stop sites from sharing endpoints with vendors. It can only choose what endpoints look like: prefer shared public hosts, or warn when the distributor host is not a well-known public one.
- **Firebase-JS sites.** A site using Firebase JS for web push expects a `fcm.googleapis.com` endpoint, while a WebSpace endpoint may be ntfy. Firebase's web SDK takes the browser's PushSubscription and registers it with FCM's backend. I did not verify whether it accepts a non-FCM endpoint.

### Gaps
- I did not read OneSignal or Firebase web SDK documentation on how they store, dedupe or "merge" subscriptions across sites or apps. I found no source on whether either vendor attempts cross-customer linkage.
- I did not verify whether the Firebase JS SDK (`getToken`) works with a non-Google push endpoint.

## 6. Fingerprinting by endpoint host, and what privacy browsers do (Tor Browser, Brave, Firefox private browsing, Safari)

### Takeaway
A page that subscribes learns the push service host from `subscription.endpoint`. When the endpoint host contradicts the user agent, that adds fingerprinting bits: a Chrome UA with an ntfy, Mozilla or Nextcloud endpoint is rare, and self-hosted hosts are unique. Precedents:
- Tor Browser turns all `dom.push` prefs off.
- Brave ships Chromium's push off by default behind "Use Google services for push messaging".
- Firefox disabled notifications in private browsing after CVE-2023-4580.

I found no primary statement for Safari's private browsing.

### Cited Findings
- **Tor Browser:**
  - Ticket #18801 (Mike Perry, 2016-04-12) quotes his earlier comment: "We should disable all of the dom.push.* prefs." and "Even though it seems that only ServiceWorkers can use Push, it would be good for us to ensure now that if we decide to enable ServiceWorkers, push stays off." — [tor-bugs archive #18801](https://archive.torproject.org/websites/lists.torproject.org/pipermail/tor-bugs/2016-April/098116.html); [gitlab issue 18801](https://gitlab.torproject.org/tpo/applications/tor-browser/-/issues/18801) (403 to my fetch)
  - Later thread comments, as summarised by search and not fetched: disabling service workers and `dom.push.enabled` "is not enough to stop Firefox polling the Mozilla Push Server", with a suggestion to blank `dom.push.serverURL` as well; and `dom.push.enabled` "is false in esr68 desktop, but not on mobile AFAIK". — [tor-bugs #18801 follow-ups](https://lists.torproject.org/pipermail/tor-bugs/2016-April/098385.html)
  - A `dom.push.enabled=false` exception in SessionStore on ESR 68: [tor-bugs #31573](https://lists.torproject.org/pipermail/tor-bugs/2019-October/202786.html).
  - A 2018 user report "Your browser does not support push notifications": [tbb-bugs #27729](https://lists.torproject.org/pipermail/tbb-bugs/2018-September/022886.html).
- **Brave:**
  - Brave's support article, as summarised by search (fetch returned 403), lists "Google Cloud Messaging is disabled" and "Firebase Cloud Messaging is disabled" among Chromium features it removes, and says "All features that send data to Google are removed from settings." — [Brave: What does Brave remove from the Chromium engine?](https://support.brave.app/hc/en-us/articles/36223805247245-What-does-brave-remove-from-the-Chromium-engine)
  - Users report that the "Use Google services for push messaging" option in `brave://settings/privacy` is off by default, and that push subscription fails until it is on. — [Brave community thread](https://community.brave.app/t/setting-use-google-services-for-push-messaging-is-disabled-by-default-and-push-messaging-doesnt-work/98022)
  - A Brave community question asking what data Google receives when the option is on had no authoritative answer in results. — [Brave community](https://community.brave.app/t/what-data-does-google-gets-when-google-services-for-push-messaging-is-enabled/439886)
- **Firefox private browsing:**
  - Bug 1843046 (CVE-2023-4580): notifications were stored as raw data on disk even in private browsing, so Mozilla "disabled notifications in private browsing mode entirely". — [Bugzilla 1843046](https://bugzilla.mozilla.org/show_bug.cgi?id=1843046) (search summary)
  - Bug 1852438 (open) reports notifications silently stopping in permanent private browsing. — [Bugzilla 1852438](https://bugzilla.mozilla.org/show_bug.cgi?id=1852438) (search summary)
  - Service workers in private browsing were enabled later (bug 1320796, fixed in the 138 branch). — [Bugzilla 1320796](https://bugzilla.mozilla.org/show_bug.cgi?id=1320796) (search summary)
- **ungoogled-chromium.** A discussion "Implement Push API using Mozilla's servers" exists, showing de-Googled Chromium forks lack push by default. — [ungoogled-chromium discussion #1900](https://github.com/ungoogled-software/ungoogled-chromium/discussions/1900) (title only)

### Inferences
- **Fingerprinting bits:**
  - A Chrome-UA WebSpace site that reports an `fcm.googleapis.com` endpoint (fmain with embedded FCM) blends in.
  - The same UA with `ntfy.sh/up…` or a Mozilla `wpush/v2` endpoint is consistent with neither Chrome nor Firefox. It marks the user as a UnifiedPush user (few bits).
  - A self-hosted host is a near-unique identifier (many bits).
  - Under Tracking Protection, where WebSpace spoofs engine identity (user-agent-identity spec), the endpoint host is a second signal that can contradict the spoofed UA. `PushManager` presence itself is a bit wherever the real engine (iOS WKWebView) lacks it.
- **Tor Browser's reasoning.** The reasoning in the ticket is defensive ("ensure ... push stays off"). The follow-up shows the concrete leak was the persistent push-server connection (Firefox polls the Mozilla Push Server). That is the same correlation channel as section 4: a persistent, non-Tor-isolated connection tied to a UAID.
- **Brave's default-off.** It is consistent with the "no data to Google by default" policy in its removal list. The setting name says the trade: push works only by using Google's service.
- **WebSpace parallels:**
  - Firefox disabled notifications in private browsing over on-disk state. WebSpace's incognito spec (nothing survives a restart) points the same way: no persistent subscription for incognito sites.
  - Tor Browser's choice is the precedent for refusing push on Tor-routed sites.

### Gaps
- I found no primary source on Safari's handling of Web Push in private browsing. I also could not confirm Brave's own documentation of the setting's rationale (403), or the date of the Brave article.
- I did not fetch the 2016 tor-bugs follow-ups directly. The `dom.push.serverURL` and ESR68 statements come from search snippets.
- I did not quantify the anonymity sets (number of ntfy.sh UnifiedPush users) needed to estimate the bits.

## 7. Proxy and Tor sites: what is linked, by whom, and what delivery-time requests reveal

### Takeaway
The distributor app holds the device-to-push-service connection outside any per-site proxy. So for a site WebSpace routes over Tor or a proxy:
- **The push service** learns the device's real IP, that it receives pushes from that site (VAPID key, `sub`, sender IP), and when.
- **The site** does not learn the real IP from push, but it learns the push host. A self-hosted host links its Tor identity to everything else the host is tied to.
- **Network observers on the device's link** see a connection to the push host and the arrival time of each push, which they can correlate with the site's sending time.

A delivery-time fetch (an icon or image URL from the payload, a service worker `fetch`) reveals the device's route to whatever host it names. If WebSpace makes it, it must ride the site's route.

### Cited Findings
- **Where IP and metadata sit.** The device's IP and message metadata sit with the push service ([W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations); [RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2)). Traffic analysis is acknowledged as an unprevented correlation route: "It is also possible that traffic analysis could be used to correlate subscriptions." ([RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2))
- **Subscriber IP on ntfy.** ntfy records the subscriber IP (masked) for each `up*` topic it subscribes to. That is the distributor's IP, not any site proxy's. — [ntfy server.go L2036](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go#L2036)
- **Tor Browser's leak.** The persistent push-server connection ("Firefox polling the Mozilla Push Server") was the leak Tor Browser worried about. — [tor-bugs #18801 follow-up](https://lists.torproject.org/pipermail/tor-bugs/2016-April/098385.html) (search summary)
- **Payload size limit.** A UnifiedPush message is at most 4096 bytes, so declarative content (title, body, icon URL) has to fit in about 3993 bytes of cleartext (already cited in transports.md: [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)).

### Inferences
- **What each party can link for a Tor-routed site X:**
  - **The push service:** device IP + (X's VAPID key/`sub`) + every other subscribed site, under one device id. This is the full cross-site join that per-site circuits (TOR-003) exist to deny.
  - **Site X:** the endpoint host. It is linkable only if self-hosted (section 3), and on ntfy through the quota oracle (section 2). X does not get the IP unless a delivery triggers a request off X's route.
  - **A network observer on the device side:** the push connection and its timing.
  - **A network observer on X's side, or X itself, colluding with the push service:** send time to delivery time, which de-anonymises the circuit by timing.
- **Delivery-time requests.** Under a declarative payload, the requests WebSpace would make are the notification `icon`, `image` and `badge` URLs. Under a service-worker model, it would be whatever the `push` handler fetches.
  - Each fetch reveals to the named host that this user received a push now, and from which route.
  - Through `OutboundProxy.ofSite`, the host sees X's Tor exit with X's circuit tag: the same identity X already has, so nothing new.
  - Fetched directly, the host sees the device's real IP at a moment X chose. That is an IP oracle for X: it names an icon on its own server, pushes, and reads its access log.
  - So every delivery-time fetch must go through the site's route, or be refused when the route is down (as `WakeSkip.torDown` and `proxyUnavailable` refuse headless checks). Another option is to drop remote images and show the site's cached icon.
- **Tapping a notification.** A tap that opens the site loads it in the site's own webview and proxy. Nothing new is exposed.

### Gaps
- I did not verify the Declarative Web Push JSON field names (`notification.icon` etc.) against WebKit's documentation in this pass.
- I did not check whether any UnifiedPush distributor (ntfy-android, Sunup, NextPush) offers a SOCKS proxy or Tor setting. Search found nothing on ntfy plus Tor or Orbot. Orbot's VPN mode would carry a distributor's traffic over Tor, as for any app (general knowledge, unverified here), but then one circuit carries all sites' pushes.

## 8. Mitigations used by browsers or proposed

### Takeaway
Mitigations in use or in the sources:
- **Per-subscription identifiers:** Chromium's per-subscription app id and Instance ID; autopush's encrypted UAID/CHID.
- **Shared public push hosts:** large anonymity sets per RFC 8030's note.
- **Padding** against size analysis (the Push API's only named metadata mitigation).
- **Rotating VAPID keys** (breaks linkability, per RFC 8292).
- **Refusing push in private or anonymity modes:** Tor Browser, Firefox private browsing, Brave's default-off.

No source describes a push service reachable over Tor for a third-party app, or Tor isolation per subscription.

### Cited Findings
- **Padding.** "the only known mitigation is to increase the apparent message size by padding." — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **New subscriptions.** "A user agent MUST be able to create new subscriptions with new identifiers at any time." — [RFC 8030 §8.2](https://www.rfc-editor.org/rfc/rfc8030#section-8.2)
- **No endpoint reuse.** No reuse of a deactivated endpoint, to prevent "a persistent identifier that the user cannot remove". — [W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations)
- **Chromium.** A new random UUID and Instance ID per subscription (`wp:<origin>#<UUID>-V2`). — [app_identifier.cc](https://chromium.googlesource.com/chromium/src/+/main/components/push_messaging/app_identifier.cc)
- **autopush.** It obscures the UAID/CHID pair so one user's endpoints for two accounts cannot be associated. — [autopush-rs architecture](https://mozilla-services.github.io/autopush-rs/architecture.html)
- **Refusal precedents:**
  - Tor Browser disables all `dom.push` prefs ([tor-bugs #18801](https://archive.torproject.org/websites/lists.torproject.org/pipermail/tor-bugs/2016-April/098116.html)).
  - Firefox disabled notifications in private browsing ([Bugzilla 1843046](https://bugzilla.mozilla.org/show_bug.cgi?id=1843046), search summary).
  - Brave disables GCM and FCM by default ([Brave support](https://support.brave.app/hc/en-us/articles/36223805247245-What-does-brave-remove-from-the-Chromium-engine), search summary).
- **The VAPID-only FCM route.** The embedded FCM distributor's own advice ("Please host your own gateway if possible") applies only to apps without VAPID. — [DefaultGateway.kt](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/DefaultGateway.kt)

### Inferences
Candidate WebSpace policy, derived from the above:
1. **Refuse push for archive and incognito sites.** By default, refuse or warn for sites whose route is Tor or a per-site proxy, naming what the push service learns (Tor Browser precedent).
2. **One registration per (site, origin, subscribe call).** Mint a new registration on every unsubscribe/subscribe and on site reset, matching Chromium. On fmain with embedded FCM, verify that tokens for different subtypes share no prefix before relying on it.
3. **Prefer shared public hosts.** Show the distributor host in the site's push settings and warn when it is not a large public service, since it is a cross-site identifier to every site.
4. **Route every delivery-time fetch through the site's `OutboundProxy.ofSite`.** Or show only the cached site icon. Never fetch on the app's route or directly.
5. **Treat ntfy servers with subscriber rate limiting as leaking a shared quota counter across sites.** One option is a separate ntfy account or a separate distributor instance per Tor-routed site. That defeats the purpose of one distributor connection, so the realistic answer is "no push for Tor sites".
6. **Pad decrypted-payload expectations.** The site controls padding; WebSpace cannot pad on the sender side. So padding is the site's mitigation, not WebSpace's.

### Gaps
- No source found on running UnifiedPush distributors over Tor or onion push servers (ntfy, Sunup, NextPush), or on Orbot per-app routing of a distributor.
- No source found on any proposal for per-subscription push-connection isolation (one connection per site) in browsers. It is likely impractical for battery reasons, but that is not sourced.

## 9. Per-party exposure matrix (synthesis)

### Takeaway
The push service (and Google whenever FCM is in the path) is the only party that by design sees device IP + full site list + timing, joined. Sites see the IP only through delivery-time requests WebSpace makes. Self-hosted push hosts and ntfy's shared quota bucket are the two concrete cross-site linkage channels toward sites and SDK vendors.

### Cited Findings
- Each row below rests on the sources in sections 2 to 7. The key ones:
  - push-service metadata exposure ([W3C Push API](https://w3c.github.io/push-api/#security-and-privacy-considerations));
  - VAPID stable identity ([RFC 8292](https://www.rfc-editor.org/rfc/rfc8292));
  - autopush endpoint encryption ([endpoint.rs](https://github.com/mozilla-services/autopush-rs/blob/1ff129253247b1e7aa78f6e1ecfa59939ff1b86f/autopush-common/src/endpoint.rs));
  - ntfy rate visitor and headers ([server.go](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server.go), [server_middleware.go](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/server/server_middleware.go#L73-L85));
  - ntfy's use of Firebase for ntfy.sh in its Play flavor ([phone.md](https://github.com/binwiederhier/ntfy/blob/f2a23b1d3838372b70a6cadb0f0c236775d11269/docs/subscribe/phone.md#L107-L108));
  - the embedded FCM registration ([Utils.kt](https://github.com/UnifiedPush/android-embedded_fcm_distributor/blob/43c678683438b4189d453587a93182fd37fe0335/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/Utils.kt)).

### Inferences

| Party | Device IP | Which sites | Cross-site linkage | Online state | Timing |
|---|---|---|---|---|---|
| Push service (ntfy server, autopush, NextPush's Nextcloud, FCM) | Continuously, over the distributor's persistent connection | All: VAPID `k` at subscribe and per push; `sub`; sender IPs | Full: one device id (UAID / IP-or-account / Nextcloud user / FCM token or Android ID) | Continuously | Every push: size, urgency, TTL, Topic |
| Google, when the ntfy Play flavor uses ntfy.sh, or with embedded FCM | Continuously (Play Services) | Embedded FCM: each site's VAPID key at registration. ntfy.sh via FCM: topic ids only | Per device | Continuously | Every push |
| Distributor app on the device | Yes (it is the device) | All registrations (one per site) | Full | n/a | Every push |
| A site's app server | Never from push; only if a delivery causes a request off its route | Itself | Via a self-hosted endpoint host; via ntfy's shared quota headers (if enabled); via timing if colluding with the push service | ntfy: 507 after about a day of no subscriber, 410 after 4 days. autopush: none by status code. NextPush: none (TTL ≥ 10 s) | Its own sends only |
| Third-party SDK vendor (OneSignal, Firebase) | As for a site | Every customer site where the user subscribed | Self-hosted host or shared FCM-token prefix gives deterministic linkage across customers; the ntfy quota oracle without collusion | As for a site | All customers' sends |
| Network observer near the device | Yes | Push host only (TLS) | The connection is shared by all sites | Connection up or down | Arrival times, which can be correlated with senders |
| Network observer near the site | Site's server IP only | Push host the site posts to | Endpoint host if self-hosted (SNI) | No | Send times |

### Gaps
- FCM's and Mozilla's retention and logging, the GSF token prefix question, Safari's behaviour and per-distributor Tor support remain open (see sections 3, 4, 6, 7).
