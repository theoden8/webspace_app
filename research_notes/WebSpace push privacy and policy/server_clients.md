# Push servers WebSpace could talk to directly

Researched 2026-12-01. Sources read:

- autopush-rs at master `1ff12925` (2026-11-25), cloned from <https://github.com/mozilla-services/autopush-rs>.
- ntfy at master `f2a23b1d` (2026-11-27), cloned from <https://github.com/binwiederhier/ntfy>.
- NextPush server at `77ff1b77` (2026-11-04), cloned from <https://codeberg.org/NextPush/uppush>.

Paths like `autopush-common/src/lib.rs` are relative to those checkouts. Links to source files point at `master` on GitHub, so the line numbers apply to the commits above. "Inference" marks anything not stated by a source.

---

## 1. Mozilla autopush

### 1.1 Endpoints

The autopush-rs docs list these deployments (<https://mozilla-services.github.io/autopush-rs/>):

| Deployment | WebSocket | Push endpoint host |
|---|---|---|
| Production | `wss://push.services.mozilla.com/` | `https://updates.push.services.mozilla.com/` |
| Stage | `wss://autoconnect.stage.mozaws.net/` | `https://updates-autopush.stage.mozaws.net/` |
| Dev | `wss://autoconnect.dev.mozaws.net/` | `https://updates-autopush.dev.mozaws.net/` |

### 1.2 Connecting: subprotocol, headers, User-Agent

- **Subprotocol.** The server does not ask for one. [`autoconnect/autoconnect-ws/src/lib.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-ws/src/lib.rs) upgrades with a plain `actix_ws::handle(&req, body)`, and nothing in `autoconnect/` mentions `push-notification` or `protocols` (grep, no hits).
  - Inference: Firefox sends `Sec-WebSocket-Protocol: push-notification`, but this server neither checks nor needs it. Sending it costs nothing and makes the client look like Firefox.
- **User-Agent.** Optional. The same file reads it and falls back to an empty string:

  ```rust
  .get(USER_AGENT)
  .unwrap_or(&HeaderValue::from_static(""))
  ```

  - It is parsed into `UserAgentInfo` for metrics: the `ua_info.metrics_os` tag in [`identified/on_server_notif.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-ws/autoconnect-ws-sm/src/identified/on_server_notif.rs).
  - No code path rejects a connection because of its User-Agent.
  - Inference: Mozilla's deployed proxy or WAF could still filter on it. Nothing public says so.
- **Timeouts** (defaults in [`autoconnect-settings/src/lib.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-settings/src/lib.rs); production values are not published):
  - `open_handshake_timeout: Duration::from_secs(5)`: the client has about 5 s to send `hello`.
  - `auto_ping_interval: Duration::from_secs(300)` and `auto_ping_timeout: Duration::from_secs(4)`: the server sends a WebSocket ping frame every 5 min and expects a pong within 4 s.

### 1.3 Messages

Every message is JSON with a `messageType` field. The authoritative list is [`autoconnect/autoconnect-common/src/protocol.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-common/src/protocol.rs):

- `ClientMessage` (client to server): `Hello`, `Register`, `Unregister`, `BroadcastSubscribe`, `Ack`, `Nack`, `Ping`.
- `ServerMessage` (server to client): `Hello`, `Register`, `Unregister`, `Broadcast`, `Notification`, `Ping`.

The older prose spec (<https://mozilla-push-service.readthedocs.io/en/latest/design/>) describes the same messages and adds the rules quoted below. Where the two disagree, the code wins.

#### `hello` (client to server)

```rust
Hello {
    uaid: Option<String>,
    #[serde(rename = "channelIDs", ...)]
    _channel_ids: Option<Vec<Uuid>>,
    broadcasts: Option<HashMap<String, String>>,
},
```

- **`uaid`.** The old spec says: "If the UserAgent has a previously assigned UAID, it should send it. Otherwise send an empty string."
  - The server treats an unparseable uaid as absent. [`unidentified.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-ws/autoconnect-ws-sm/src/unidentified.rs): "Ignore invalid uaids (treat as None) so they'll be issued a new one".
- **`channelIDs`.** Parsed into `_channel_ids` and then ignored. The leading underscore marks it unused.
- **`use_webpush`.** Not a client field at all. A test in `unidentified.rs` says "Ensure that we do not need to pass the "use_webpush" flag."
- **`broadcasts`.** Optional. These are Megaphone broadcast subscriptions (`megaphone_api_url` in settings), which Firefox uses for remote settings. A Web Push client can omit them.
- Only one `hello` is allowed per socket: "An UserAgent MUST transmit a hello message only once on its WebSocket" (old spec).

#### `hello` (server reply)

```rust
Hello { uaid: String, status: u32, use_webpush: bool, broadcasts: HashMap<..> }
```

The server sends `uaid: uaid.as_simple().to_string()` (32 hex digits, no hyphens), `use_webpush: true` and `status: 200`.

**Rule:** if the uaid that comes back differs from the one sent, the client "MUST delete all existing channelIDs and their associated versions" (old spec). Every endpoint issued under the old uaid is dead from then on.

#### When the server hands out a new uaid

1. **The record is missing.** `get_or_create_user` creates a new user when `db.get_user(&uaid)` returns `None`. That covers a uaid never seen, an invalid one, one expired by router TTL (§1.6), and one dropped in cases 3 and 4 below.
2. **The uaid is still connected elsewhere.** If the stored `connected_at` is newer than now, the server fails with `SMErrorKind::AlreadyConnected` and does not reset.
3. **Too many stored messages.** `check_msg_limit` in [`identified/on_server_notif.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoconnect/autoconnect-ws/autoconnect-ws-sm/src/identified/on_server_notif.rs): "Exceeded the max limit of stored messages: drop the user to trigger a re-register".
   - The default limit is `msg_limit: 150` (`autoconnect-settings/src/lib.rs`). This counts messages delivered from storage in one session.
   - The server calls `remove_user` and closes the socket with `SMErrorKind::UaidReset`, which `error.rs` maps to `CloseCode::Normal`. The next `hello` then gets a fresh uaid.
4. **Old record version.** `old_record_version` is set when the stored `record_version` is below `USER_RECORD_VERSION`. After all messages are acked, `post_process_all_acked` removes the user with `UaExpiration` reason `old_record_version` (`identified/on_client_msg.rs`).

#### `register`

```rust
Register { channel_id: String, key: Option<String> }
```

- **`channelID`.** "It is **required** that ChannelID's and UAID's be UUID's" (old spec).
- **`key`.** The application server's VAPID public key in base64url. [`autopush-common/src/endpoint.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autopush-common/src/endpoint.rs), `make_endpoint`:
  - **With a key:** the server base64url-decodes it, takes its SHA-256 and appends that to `uaid‖chid`. It Fernet-encrypts the result and returns `…/wpush/v2/<token>`.
    - On the push side, `version_2_validation` in [`autoendpoint/src/extractors/subscription.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoendpoint/src/extractors/subscription.rs) requires a VAPID header (`VapidError::MissingKey`). The header's public key must hash to the token's last 32 bytes (`VapidError::KeyMismatch`).
    - Result: only the holder of that VAPID key can push. This matches `applicationServerKey` in the W3C Push API.
  - **Without a key:** `…/wpush/v1/<token>`. Anyone holding the URL can push.
  - **A key that will not decode** yields `PayloadError("Error decoding VAPID key")`. `register()` maps any `do_register` error to `(400, "Failed to generate endpoint")`.
- **Reply:** `Register { channelID, status, pushEndpoint }` with status 200, or 400 as above. The old spec also lists 409 (channelID in use by another UA) and 500.
- **Side effect:** the first `register` on a new uaid writes the user record (`deferred_add_user`).

#### `notification` (server to client)

The fields come from the serde attributes in [`autopush-common/src/notification.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autopush-common/src/notification.rs):

- **Sent:**
  - `channelID`
  - `version`, a string
  - `data`, only if present, base64url: "This string is Base64 URL-encoded" (old spec)
  - `headers`, only if present
  - `reliability_id`, only in builds with the `reliable_report` feature
- **Not sent:** `ttl`, `timestamp`, `topic` and `sortkey_timestamp` are all `#[serde(skip_serializing)]`. A client gets no TTL and must use its own receive time.
- **`headers` keys** ([`autoendpoint/src/extractors/notification_headers.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoendpoint/src/extractors/notification_headers.rs)):
  - `encoding`: the sender's `Content-Encoding`, i.e. `aes128gcm` or the legacy `aesgcm`
  - `encryption`: the legacy `Encryption` header
  - `crypto_key`, with an underscore: the legacy `Crypto-Key` header
  - Only for a request with a body: "Messages without a body shouldn't pass along unnecessary headers".
- Inference: an RFC 8291 (`aes128gcm`) client reads only `data` and `headers.encoding`. The salt and key sit in the body's header block. The `aesgcm` legacy path also needs `encryption` and `crypto_key`. The autopush docs say over half of senders still use `aesgcm` ([post_quantum.md](https://github.com/mozilla-services/autopush-rs/blob/master/docs/src/post_quantum.md)), so a client that wants to work with real sites has to support both.

#### `ack`, `nack`, `unregister`, `ping`

- **`ack`:** `{"messageType":"ack","updates":[{"channelID":…,"version":…,"code":…}]}`. `code` is optional (`ClientAck`): 100 delivered (default), 101 decryption error, 102 not delivered (`reliability_state`).
  - The old spec: "The ack MUST be sent as soon as the message has been processed."
  - Delivery stalls until acks arrive. The architecture docs say "When the Push server has sent a client a notification, no further notifications will be accepted for delivery" until it is acked (<https://mozilla-services.github.io/autopush-rs/architecture.html>, Push Characteristics).
  - Stored messages go out in batches of "approximately 10" (`post_process_all_acked`). Each ack of a stored message deletes it.
- **`nack`:** `{ code, version }`. Only used for metrics. Codes 301 to 303 are recorded; anything else counts as 0.
- **`unregister`:** `{ channelID, code? }`. The reply is `{channelID, status}`, and the old spec calls status 200 "idempotent, including for unknown channelIDs".
- **`ping`:** send `{}`. The server answers `{}`.
  - `ping()` returns `ExcessivePing` (the connection closes with `CloseCode::Error`) when the last ping was under 45 s ago: `if sec_since_epoch() - self.last_ping >= 45`.
  - The old spec: "A UserAgent MUST NOT send a Ping more frequently than once a minute or its connection MAY be dropped."

#### Server-initiated disconnects

The server closes the socket with `CloseCode::Normal` for `UaidReset` and with `CloseCode::Error` for every other `SMError` (`autoconnect-ws-sm/src/error.rs`):

- `AlreadyConnected`
- `ExcessivePing`
- protocol or parse errors
- the 5 s handshake timeout
- a missed pong to the 5-minute WebSocket ping

### 1.4 While the client is offline

- autoendpoint stores the message. When the client is connected, the endpoint "delivers it directly, bypassing storage" (architecture.html). After `hello`, the server sends what is stored, then live messages (old spec).
- **TTL:** taken from the sender's `TTL` header and capped silently: `min(ttl, max_notification_ttl)` with the comment "Enforce a maximum TTL, but don't error" (`notification_headers.rs`).
  - `MAX_NOTIFICATION_TTL_SECS: u64 = 30 * 86400` ([`autopush-common/src/lib.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autopush-common/src/lib.rs)).
  - A missing `TTL` header is an error (`ApiErrorKind::NoTTL`; errors.md "Missing TTL Header").
  - TTL 0 messages are delivered only to a connected client. They are held in `unacked_ttl0_notifs`, never stored.
- **Topic messages** replace each other per topic (the `chidmessageid` format `01:{chid}:{topic}`).
- **Per-uaid cap:** no hard storage cap was found. The limit is that a session delivering more than `msg_limit` (default 150) stored messages resets the uaid (§1.3).
  - Inference: a client offline long enough to collect more than about 150 messages loses its uaid on reconnect. Every subscription must then be renewed with every site. Production's value is not published.

### 1.5 Endpoint format and payload size

- **Format:** `https://updates.push.services.mozilla.com/wpush/v1/<fernet token>` or `…/wpush/v2/<fernet token>` (`make_endpoint`). The docs add: "Mozilla reserves the right to change the endpoint at any time. Please do not "optimize" by only storing the last token element of the URI." ([http.md](https://github.com/mozilla-services/autopush-rs/blob/master/docs/src/http.md))
- **Payload size.** The sources disagree:
  - The code's default is `max_data_bytes: 5630`, with the comment "if you encode a block of 4096 bytes, you'll get a 4216 byte data block … presume base64 encoding, so we can bump things up to 5630 bytes max" ([`autoendpoint/src/settings.rs`](https://github.com/mozilla-services/autopush-rs/blob/master/autoendpoint/src/settings.rs)).
  - http.md speaks of "the normal 4096 bytes".
  - errors.md: "413 - **Payload too large** … The max data that can be sent is 4028 characters" (errno 104).
  - Inference: plan for the RFC 8030 / RFC 8291 norm of 4096 bytes of ciphertext. Production's limit is not published.

### 1.6 How long an idle uaid lives

`autopush-common/src/lib.rs`:

> messages left unread for more than 30 days should be considered "abandoned" and any router info assigned to a User Agent that has not contacted Autopush in 60 days can be discarded.

- The constant is `MAX_ROUTER_TTL_SECS: u64 = 60 * 86400`.
- On Bigtable, router cells carry a timestamp of "now + `MAX_ROUTER_TTL`" and are rewritten by `update_user` "during the `HELLO` handler" (`db/bigtable/bigtable_client/mod.rs`).
- Inference: a client must send a `hello` at least once every 60 days or lose its uaid and every endpoint it issued.

### 1.7 Terms: may a non-Firefox client use Mozilla's production server?

No explicit permission and no explicit ban was found.

- **Terms of service.** Mozilla's services terms (<https://www.mozilla.org/en-US/about/legal/terms/services/>, "Last Updated September 16, 2026") list Mozilla VPN, Firefox Relay, Firefox Monitor, Firefox Notes, Firefox Sync and Pocket. They do not mention push or autopush. They keep a general "We may suspend or terminate your access to the Services at any time for any reason".
  - Inference: the push service probably falls outside these terms, since push needs no Mozilla account. That leaves no written grant either way.
- **The autopush docs** say the service "uses websockets to talk to Firefox" (<https://mozilla-services.github.io/autopush-rs/>). They describe no third-party client policy, rate limit or ban, and the source has no client allowlist.
- **Sunup** (<https://codeberg.org/Sunup/android>) is a UnifiedPush distributor that uses Mozilla's server by default.
  - Its README describes it as a "UnifiedPush provider using [Autopush]". Its default API URL is `"https://push.services.mozilla.com"`, and urgency stays "`false` until this is supported by the main server".
  - The README says "It is possible to host your own Autopush server" and does not mention any agreement with Mozilla.
- **unifiedpush.org** (<https://unifiedpush.org/users/distributors/>) says only that "Sunup uses Mozilla's autopush-rs server". It does not say whether Mozilla sanctions this.
- **Contact with Mozilla:**
  - The Sunup author (p1gp1g) sent autopush-rs PR #815, "Add urgency support", writing "I've written a UnifiedPush … distributor that uses autopush (Sunup)" (<https://github.com/mozilla-services/autopush-rs/pull/815>).
  - Maintainer jrconlin's concern was only that "we're changing the client protocol, and we'd want to make sure that we don't break anything". He closed the PR on 2025-02-14 "in favor of #841".
  - Current master contains no urgency code (grep, no hits).
  - Issue #1114 (2026-03-11, open, no maintainer reply; <https://github.com/mozilla-services/autopush-rs/issues/1114>) relays that "Firefox on Android team preferred to not merge UnifiedPush support unless they know if there is enough demand".
  - Inference: Mozilla engineers know Sunup uses production and have engaged on protocol changes without objecting, but nothing written allows it.
- **A secondhand planning source.** A search result summarising a 2024 UnifiedPush statement of work (COVESA wiki, `UnifiedPush_SoW_15JUL2024.pdf`; the fetch redirected to a login page, so it is not verified) described a goal to connect to Mozilla's public servers "if Mozilla does not block unknown clients".
  - Inference: UnifiedPush itself treats access as tolerated, not guaranteed.
- **Risk summary (inference):**
  - A WebSpace client on Mozilla's production server works today on the same footing as Sunup: unwritten tolerance.
  - Mozilla could block by User-Agent, IP or behaviour without notice.
  - A client that sends no User-Agent shows up only as an unknown OS in metrics.

### 1.8 Self-hosting autopush

Running it takes:

- One connection node (`autoconnect`).
- One endpoint node (`autoendpoint`).
- A storage backend. The docs say "you will need to run at least one connection node, one endpoint node, and a local storage system" ([running.md](https://github.com/mozilla-services/autopush-rs/blob/master/docs/src/running.md)).

Storage options ([datastore.md](https://github.com/mozilla-services/autopush-rs/blob/master/docs/src/datastore.md)):

| Backend | Status |
|---|---|
| Bigtable | Primary: "Autopush uses Google Cloud Bigtable" (architecture.md) |
| Redis/Valkey | "compile the autopush code with `--features=redis`"; "very responsive, but also quite memory intensive" |
| PostgreSQL | "compile the autopush code with `--features=postgres`"; schema in `autopush-common/src/db/postgres/schema.psql` |

Setup notes:

- running.md has "Setup with Docker and Redis", which uses `docker-compose-redis.yml`. That compose file *builds* the `autoconnect` and `autoendpoint` images from the Dockerfile; its only stock image is `redis:latest`.
- The docs say "docker images built automatically for every tagged release". No registry name is given in that section.
- Keys come from `make gen-key`, which sets `AUTOCONNECT__CRYPTO_KEY`, `AUTOEND__CRYPTO_KEYS` and `AUTOEND__AUTH_KEYS`.
- A reverse proxy must point two (sub)domains at ports 8080 (autoconnect) and 8082 (autoendpoint).
- Sunup's README gives the same Redis route.
- Inference: about two Rust daemons plus Redis behind TLS, comparable to ntfy plus a reverse proxy. Redis's memory use bounds how many offline messages a small host can hold, and datastore.md exposes a Redis notification-TTL setting below 30 days for that reason.

---

## 2. ntfy as a Web Push endpoint

### 2.1 Subscribe APIs

[docs/subscribe/api.md](https://docs.ntfy.sh/subscribe/api/):

- `<topic>/json` is a JSON stream, one object per line.
- `<topic>/sse` is Server-Sent Events.
- `<topic>/raw` is one line per message.
- "The WebSockets endpoint is available at `<topic>/ws`".
- `poll=1` "return[s] cached messages and close[s] the connection". It defaults to `since=all`, and "a poll without `since=` returns a topic's **entire cache**".
- `since=` "takes a duration (e.g. `10m` or `30s`), a Unix timestamp (e.g. `1635528757`)", a message ID (`since=nFS3knfcQ1xe`), `all` or `latest`.
  - The docs advise: "If you are polling repeatedly, **pass `since=<last message ID>`**".
- Messages carry `id`, `time`, `expires` and `event` (`open`, `keepalive`, `message`, …). The docs also say "Keepalive messages are sent as empty lines" on raw.
- Several topics share one connection: `topic1,topic2/json` (the "Subscribe to multiple topics" section).

### 2.2 A binary RFC 8291 body POSTed to an `up*` topic

[`server/server.go`](https://github.com/binwiederhier/ntfy/blob/main/server/server.go), `parsePublishParams`:

```go
unifiedpush = readBoolParam(r, false, "x-unifiedpush", "unifiedpush", "up")
contentEncoding := readParam(r, "content-encoding")
if unifiedpush || contentEncoding == "aes128gcm" {
    firebase = false
    unifiedpush = true
}
```

- Any POST with `Content-Encoding: aes128gcm`, or `?up=1` on the URL, takes the UnifiedPush path. This holds whatever the topic name.
- `handleBodyAsMessageAutoDetect`: valid UTF-8 is stored as text ("Do not trim"). Otherwise the body becomes `m.Message = base64.StdEncoding.EncodeToString(...)` with `m.Encoding = encodingBase64` (`"base64"`, "Used mainly for binary UnifiedPush messages").
  - The encoding is **standard** base64, not base64url.
- UP messages are not forwarded upstream (`upstream: !unifiedpush`).
- Inference:
  - A legacy `aesgcm` sender sets `Content-Encoding: aesgcm`, which does not trigger the UP path. Its body would then fall to the attachment path unless the endpoint URL carries `?up=1`.
  - The `aesgcm` salt and key live in the `Encryption` and `Crypto-Key` headers, and nothing indicates ntfy keeps them. So an endpoint handed to sites should carry `?up=1`, and in practice only `aes128gcm` works through ntfy.

### 2.3 Cache duration on ntfy.sh

- The default is `DefaultCacheDuration = 12 * time.Hour` (`server/config.go`). config.md: "By default, ntfy keeps messages **in-memory for 12 hours**".
- ntfy.sh's privacy page ([docs/privacy.md](https://docs.ntfy.sh/privacy/)): "Messages you publish are temporarily cached on our servers (default: 12 hours)".
- Inference: ntfy.sh runs the 12 h default. A WebSpace client away for more than 12 h loses messages, unlike autopush's up to 30 days.

### 2.4 The "previously active subscriber" rule for `up*` topics

[docs/config.md](https://docs.ntfy.sh/config/), subscriber-based rate limiting (`visitor-subscriber-rate-limiting: true`):

- "A "rate visitor" is the first subscriber to the topic." A client subscribing over an HTTP stream or a WebSocket is registered automatically. This "requires **read-write permission** on the topic".
- With no rate visitor, a publish gets "`HTTP 507 Insufficient Storage`".
- "The rate visitor stays registered while the subscriber keeps a stream open, and for 24 hours after it was last seen (subscribe, poll, or a stream that closed)." The rule is 24 hours, not 12.
- "If the topic has had no subscriber for 4 days, publishing a UnifiedPush message to it leads to an `HTTP 410 Gone` response instead (error code 41002), which tells app servers such as Mastodon to remove the subscription".
- Inference:
  - A WebSpace client must subscribe or poll an `up*` topic at least once a day, or senders get 507 and drop the message.
  - After 4 days of silence, senders get 410 and delete the subscription for good.
  - Whether ntfy.sh enables `visitor-subscriber-rate-limiting` is not stated in the docs read. The default ban weights (`50701:0.05`, `41002:0.05`) suggest these codes are expected in operation.

### 2.5 Authentication and reservations

- Subscribing to a protected topic uses "basic auth" (`Authorization: Basic …`), the `auth` query parameter, or access tokens (`tk_…`, publish.md) (api.md "Authentication").
- docs/subscribe/web.md: "If topic reservations are enabled, you can claim ownership over topics and define access to it".
- On a deny-all private server, the app server needs anonymous write: `ntfy access '*' 'up*' write-only` (config.md).
- Inference: a client can reserve its `up…` topic under an account, keep it readable only by itself and leave anonymous write open so sites can push. On ntfy.sh, reservations come with an account tier; pricing was not checked.

---

## 3. NextPush and Gotify

### NextPush

The NextPush server is a Nextcloud app, "UnifiedPush provider for Nextcloud - server application" (<https://codeberg.org/NextPush/uppush>). It needs Redis on the Nextcloud instance. The README documents no client API: only installation and the `/_matrix/push/v1/notify` gateway mapping.

The routes in `appinfo/routes.php` are under `/index.php/apps/uppush/`:

| Method | Path | Purpose |
|---|---|---|
| `GET` | `/` | check |
| `PUT` | `/keepalive/` | keepalive setting |
| `PUT` | `/max_message_ttl/` | message TTL setting |
| `PUT` | `/device/` | create a device |
| `GET` | `/device/{deviceId}` | `syncDevice`, the SSE stream |
| `DELETE` | `/device/{deviceId}` | delete a device |
| `DELETE` | `/message/{messageId}` | delete a message |
| (further) | app routes | `createApp` and others |

- The controller base64-encodes messages (`base64_encode($messageStr)`).
- Inference:
  - An app could speak this API directly, with Nextcloud credentials: an app password, since these are Nextcloud app routes.
  - It is undocumented and shaped for the NextPush Android distributor, so WebSpace would be tracking a private API.
  - It also asks the user to run Nextcloud.

### Gotify

Gotify's push API is `POST /message` with the application token in `X-Gotify-Key`, form fields `title`, `message` (required) and `priority`, and an optional `extras` (<https://gotify.net/docs/pushmsg>). The intro says clients "receive messages" and "cannot send messages", while applications "can only send messages" (<https://gotify.net/docs/>). The pages read do not mention UnifiedPush, Web Push, the WebSocket `/stream` or client tokens.

Inference:

- Gotify has no RFC 8030 endpoint, so a site's Web Push request (a binary `aes128gcm` body with VAPID) cannot be posted to it as is.
- An app could open Gotify's client stream directly, but something must translate Web Push into Gotify messages, such as a server plugin or a gateway.
- unifiedpush.org lists Gotify only as a backend KUnifiedPush can use, among "lightweight solutions" (<https://unifiedpush.org/users/distributors/>).
- Not a direct fit.

---

## TL;DR

- **Mozilla autopush (production):**
  - Protocol: JSON over `wss://push.services.mozilla.com/`, with `hello`, then `register{channelID, key}` returning a `/wpush/v2/` endpoint bound to that VAPID key (`/v1/` without a key), then `notification{channelID, version, data (base64url), headers.encoding|encryption|crypto_key}` and `ack`. No TTL is sent to the client.
  - Limits: ping at most every 45 s; storage up to 30 days; uaid deleted after 60 days without a `hello`; uaid reset when a session drains more than 150 stored messages (default).
  - No subprotocol or User-Agent is required.
  - Payload limit about 4 KB; the docs disagree.
- **Terms:**
  - Nothing grants or forbids third-party clients.
  - Sunup has done this for over a year with Mozilla maintainers aware of it (PR #815) and no objection on record.
  - Firefox Android declined UnifiedPush for lack of demand (issue #1114).
  - Mozilla can cut access without notice.
- **Self-hosting autopush:** two Rust daemons plus Redis or Postgres (Bigtable in production), built from the repo's compose file.
- **ntfy as an endpoint:**
  - Subscribe via JSON, SSE, raw or WebSocket, with `since=<id|unix|duration|all|latest>` and `poll=1`.
  - An `aes128gcm` or `?up=1` POST with a binary body is stored as standard base64 with `encoding: "base64"`.
  - ntfy.sh caches for 12 h.
  - The `up*` rate visitor lasts 24 h after last seen; without one, publishes get 507; after 4 days, 410 Gone.
  - Topics can be reserved and protected.
- **NextPush and Gotify:**
  - NextPush has an undocumented device/SSE API tied to Nextcloud.
  - Gotify has no Web Push endpoint.
  - Neither is a clean direct client target.
