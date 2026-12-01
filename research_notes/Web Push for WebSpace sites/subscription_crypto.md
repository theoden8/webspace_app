# Web Push for WebSpace sites: subscription surface, cryptography, libraries, licences, key storage

Scope: what WebSpace must implement to emulate the W3C Push API for a hosted site (polyfilled `PushManager`, a transport such as UnifiedPush, RFC 8291 decryption), which libraries can do the crypto under the repo's licence policy, and where the per-site keys must live under the repo's secret rules. Researched 2026-12-01. Quotes are kept short; "Inference" marks reasoning not stated by a source.

## 1. The W3C Push API surface a polyfill must reproduce (and what real client libraries read)

### Takeaway
A faithful polyfill needs `PushManager` on both `ServiceWorkerRegistration` and (per the current editor's draft, Declarative Web Push) `Window`, with `subscribe()` / `getSubscription()` / `permissionState()` / static `supportedContentEncodings` (must contain `aes128gcm`), and a `PushSubscription` whose `endpoint`, `getKey('p256dh')` (65-byte uncompressed P-256), `getKey('auth')` (16 bytes) and `toJSON()` are what every sender library and Firebase actually consume. Firebase JS messaging calls `pushManager.subscribe({userVisibleOnly: true, applicationServerKey})` and then POSTs `{endpoint, auth, p256dh}` to FCM's registration API, so a site using Firebase would hand a non-FCM endpoint to Google; whether FCM then delivers to an arbitrary endpoint host is unverified.

### Cited Findings

**Exposure and permission**
- The draft's IDL: "Window includes PushManagerAttribute;" and "ServiceWorkerRegistration includes PushManagerAttribute;", mixin `[SecureContext]`; on a Window the PushManager's registration is null — [W3C Push API editor's draft](https://w3c.github.io/push-api/)
- The Push API is "a powerful feature identified by the powerful feature/name 'push'"; `PushPermissionDescriptor` extends `PermissionDescriptor` with `boolean userVisibleOnly = false;` and `{name:"push", userVisibleOnly:false}` is stronger than `userVisibleOnly:true` — [Push API ED](https://w3c.github.io/push-api/)

**`subscribe(options)` checklist (order as in the ED, paraphrased with the exception named)**
- No registration (window case): scope is "/" relative to the document URL; if the scope fails to parse or the scheme is not `https` → `NotAllowedError` — [Push API ED](https://w3c.github.io/push-api/)
- `userVisibleOnly` false and the UA requires true → `NotAllowedError` — [Push API ED](https://w3c.github.io/push-api/)
- `applicationServerKey` null and the push service requires one → `NotSupportedError` — [Push API ED](https://w3c.github.io/push-api/)
- `applicationServerKey` given as a DOMString is base64url-decoded; decode failure → `InvalidCharacterError` — [Push API ED](https://w3c.github.io/push-api/)
- The key must "describe a valid point on the P-256 curve", else → `InvalidAccessError` — [Push API ED](https://w3c.github.io/push-api/)
- Registration with no active worker → `InvalidStateError` — [Push API ED](https://w3c.github.io/push-api/)
- Permission "denied" → `NotAllowedError` — [Push API ED](https://w3c.github.io/push-api/)
- Existing subscription with its error set → `AbortError`; existing subscription whose options differ from the requested ones (this is the "different applicationServerKey" rule) → `InvalidStateError`; otherwise resolve with the existing subscription — [Push API ED](https://w3c.github.io/push-api/)
- Creating a new subscription that throws → reject with that exception; else set its scope and resolve — [Push API ED](https://w3c.github.io/push-api/)
- `PushSubscriptionOptionsInit`: `userVisibleOnly` defaults `false`; `applicationServerKey` is `(BufferSource or DOMString)?` defaulting to `null`; "Once set, options for a push subscription cannot change."; the application server key "MUST be a different value to the one used for message encryption" — [Push API ED](https://w3c.github.io/push-api/)

**Chrome's userVisibleOnly rule (behaviour sites expect)**
- Chrome rejects subscriptions that leave `userVisibleOnly` unset or false; the spec defines it only loosely — [W3C public-webapps-github, 2019](https://lists.w3.org/Archives/Public/public-webapps-github/2019Jul/0517.html)
- A 2021 report found Chrome and Firefox both refusing `subscribe` when `userVisibleOnly` was missing or false — [W3C public-webapps-github, 2021](https://lists.w3.org/Archives/Public/public-webapps-github/2021Oct/0400.html)
- Since Chrome 121, only extensions may set `userVisibleOnly: false` — [Chrome for Developers: Use Web Push (extensions)](https://developer.chrome.com/docs/extensions/how-to/integrate/web-push?hl=en)

**Other `PushManager` members**
- `getSubscription()`: resolve `null` if none; reject `AbortError` if the subscription has an error; else resolve a `PushSubscription` — [Push API ED](https://w3c.github.io/push-api/)
- `permissionState(options)`: reads the "push" permission state in parallel and resolves with it — [Push API ED](https://w3c.github.io/push-api/)
- `static supportedContentEncodings`: `FrozenArray<DOMString>`; "User agents MUST support the `aes128gcm` content coding."; older draft codings optional — [Push API ED](https://w3c.github.io/push-api/)

**`PushSubscription`**
- `endpoint` (`USVString`, uniquely identifies the subscription), `expirationTime` (`EpochTimeStamp?`, `null` if none), `options` (`PushSubscriptionOptions`, not serialized by `toJSON()`) — [Push API ED](https://w3c.github.io/push-api/)
- `getKey("p256dh")` returns a new ArrayBuffer of the 65-byte uncompressed public key, `getKey("auth")` a copy of the authentication secret, else `null` — [Push API ED](https://w3c.github.io/push-api/)
- `toJSON()` returns `endpoint`, `expirationTime`, `keys.{p256dh,auth}` as base64url without padding — [Push API ED](https://w3c.github.io/push-api/)
- `unsubscribe()` resolves `false` if already deactivated; else deactivates, resolves `true`, and the UA must not deliver further messages — [Push API ED](https://w3c.github.io/push-api/)

**Events**
- `pushsubscriptionchange` fires on the registration when a subscription is refreshed, expires or is revoked; `PushSubscriptionChangeEvent.newSubscription` is `null` if none could be established, `oldSubscription` `null` if the UA cannot provide it — [Push API ED](https://w3c.github.io/push-api/)
- `PushEvent` extends `ExtendableEvent` with `data` (`PushMessageData?`) and `notification` (`Notification?`, the declarative part) — [Push API ED](https://w3c.github.io/push-api/)
- `PushMessageData`: `arrayBuffer()`, `blob()`, `bytes()` (Uint8Array), `json()` (parse as JSON), `text()` (UTF-8 decode) — [Push API ED](https://w3c.github.io/push-api/)
- Payloads are encrypted per RFC 8291 and decrypted with the subscription's private key; on failure the UA acknowledges and stops: "A `push` event is not fired for a push message that was not successfully decrypted." — [Push API ED](https://w3c.github.io/push-api/)

**What sender libraries read**
- web-push (npm): the subscription is what "JSON.stringify'ing a PushSubscription" gives; encryption needs `keys.p256dh` and `keys.auth`; default `contentEncoding` is `aes128gcm` (alternative `aesgcm`); options include `TTL` (default four weeks), `urgency`, `topic` (max 32 chars), `vapidDetails` — [web-push-libs/web-push README](https://github.com/web-push-libs/web-push)
- pywebpush: `subscription_info` = `endpoint` + `keys.{auth,p256dh}`; "defaults to the RFC 8188 standard form" (`aes128gcm`), `aesgcm` optional; fills VAPID `aud` from the endpoint; licence MPL-2.0 — [web-push-libs/pywebpush](https://github.com/web-push-libs/pywebpush)

**Firebase JS SDK (`getToken`)**
- `getPushSubscription` reuses `swRegistration.pushManager.getSubscription()`, else calls `pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: base64ToArray(vapidKey) })` — [firebase-js-sdk token-manager.ts](https://raw.githubusercontent.com/firebase/firebase-js-sdk/main/packages/messaging/src/internals/token-manager.ts)
- It reads `endpoint`, `getKey('auth')`, `getKey('p256dh')`; tokens refresh after `TOKEN_EXPIRATION_MS = 7 days`; `isTokenValid` compares vapidKey, endpoint, auth and p256dh, and on mismatch deletes the old token and gets a new one — [token-manager.ts](https://raw.githubusercontent.com/firebase/firebase-js-sdk/main/packages/messaging/src/internals/token-manager.ts)
- `requestGetToken` POSTs to `${ENDPOINT}/projects/${projectId}/registrations` with body `web: { origin, endpoint, auth, p256dh }`, adding `applicationPubKey` only `if (vapidKey !== DEFAULT_VAPID_KEY)`; headers `x-goog-api-key` and `x-goog-firebase-installations-auth: FIS <token>` — [firebase-js-sdk requests.ts](https://raw.githubusercontent.com/firebase/firebase-js-sdk/main/packages/messaging/src/internals/requests.ts)
- Firebase docs: SDK 6.7.0+ requires enabling the FCM Registration API (fcmregistrations.googleapis.com) — [Firebase: Get started with FCM in Web apps](https://firebase.google.com/docs/cloud-messaging/js/client) (via search snippet)
- FCM supports the standard Web Push Protocol with VAPID — [Chrome blog: Web Push Interoperability Wins](https://developer.chrome.com/blog/web-push-interop-wins)

### Inferences
- A Firebase site therefore needs only the generic surface (`getSubscription`, `subscribe` accepting a base64url-decoded `Uint8Array`, `getKey`) and a working `serviceWorker` registration; the token it gets is an FCM token, and the site's server then sends through FCM, which in turn web-pushes to the endpoint the polyfill reported. Firebase works in Firefox (Mozilla autopush endpoints) and Safari (Apple endpoints), which implies FCM forwards to non-Google push services; whether it accepts any host (an ntfy or self-hosted UnifiedPush server) is not established.
- `getKey` must return a *new* ArrayBuffer per call and `toJSON()` must omit padding; Firebase stores base64 of the keys and compares them on each `getToken`, so keys must be stable across app restarts or every site will re-register weekly or on each load.
- The "different applicationServerKey" rule means the polyfill must persist the `applicationServerKey` (and `userVisibleOnly`) per subscription, not only the keys.
- `PushSubscription.expirationTime` can be `null` for UnifiedPush endpoints; `pushsubscriptionchange` must be fired (in the worker scope) when the distributor hands a new endpoint.
- Declaring `supportedContentEncodings = ['aes128gcm']` only is spec-conformant and matches both main sender libraries' defaults.

### Gaps
- No source found on whether FCM refuses web endpoints on unknown hosts (an allowlist) or rejects `applicationPubKey` with them; must be tested with a real Firebase project.
- OneSignal's web SDK was not inspected; which subscription fields and which VAPID key it uses is unconfirmed.
- The ED gave no date/status line in the fetched text; the precise ED date is unknown.
- web-push's licence and its p256dh/auth length validation were not visible on the fetched README.

## 2. Declarative Web Push (WebKit)

### Takeaway
A declarative message is a JSON payload with `"web_push": 8030` and a `notification` object containing at least `title` and `navigate`; the UA (here, the host app) can show it without any script, and only when `mutable` is true does a service worker get a `push` event to replace it. The payload is still delivered through the same encrypted Web Push path.

### Cited Findings
- ED: required members are `web_push` = 8030 and `notification`; inside it `title` and `navigate` are required, `body` optional; with no service worker the UA shows the notification itself; with `mutable` false it is shown directly with no push event; with `mutable` true a push event fires and, if `showNotification()` was not successfully invoked (or the event fails), the UA shows the proposed one — [Push API ED](https://w3c.github.io/push-api/)
- WebKit (Brady Eidson, 2025-03-27): example message has `"web_push": 8030` and `notification` with `title`, `lang`, `dir`, `body`, `navigate`, `silent`, `app_badge`; `web_push` "opts the rest of your push message into declarative parsing"; `navigate` is "a URL that will be navigated to by the browser upon activation" — [WebKit blog: Meet Declarative Web Push](https://webkit.org/blog/16535/meet-declarative-web-push/)
- WebKit: it "exposes `window.pushManager` to support subscription management without requiring a service worker"; a root-scoped service worker shares the window's subscription; available on iOS/iPadOS 18.4 and the macOS 15.5 beta; on older browsers "it's handled imperatively by JavaScript" — [WebKit blog](https://webkit.org/blog/16535/meet-declarative-web-push/)

### Inferences
- Declarative payloads are the cheap path for WebSpace: after RFC 8291 decryption, a JSON parse that finds `web_push: 8030` can go straight to the existing `NotificationService` (as the Notification polyfill does) with no webview running, which fits the background-wake model (NOTIF-016) and iOS, where a page cannot run between wakes.
- For non-declarative payloads the push event must run inside the site's service worker; the repo's worker shims cover Worker/SharedWorker only, and `lib/js/notification_polyfill.js` states that notifications raised in a worker's own `push` handler "remain unsupported by design". Delivering imperative `PushEvent`s is therefore a separate, harder problem than the crypto (out of this note's scope).
- `navigate` must be checked against the site's origins (`SiteOrigins.standing`) before being opened, as for any outbound link.

### Gaps
- `app_badge` semantics and the `tag`/`silent` handling in the ED were not captured in the fetched text.
- Whether WebKit's GA macOS release shipped it (beyond the 15.5 beta) was not confirmed.

## 3. Message encryption and transport: RFC 8291, RFC 8188, RFC 8030, RFC 8292, legacy aesgcm

### Takeaway
Decryption is fully specified: parse the RFC 8188 header (16-byte salt, 4-byte record size, 1-byte idlen, keyid = the sender's 65-byte ephemeral P-256 key), ECDH with the subscription private key, two HKDF stages (auth secret + "WebPush: info", then salt + aes128gcm/nonce infos), one AES-128-GCM record, strip padding to a 0x02 delimiter. The receiving side verifies nothing about VAPID; the push service does. Legacy `aesgcm` is optional and both major sender libraries default to `aes128gcm`.

### Cited Findings

**RFC 8188 header and record rules**
- Header: `salt` 16 octets; `rs` uint32 network order, "Values smaller than 18 are invalid."; `idlen` uint8; `keyid` idlen octets — [RFC 8188 §2.1](https://www.rfc-editor.org/rfc/rfc8188.html)
- Each record ends with a delimiter then zero padding: 0x01 for non-final, 0x02 for the final record; decryption must fail if the last record's delimiter is not 2, or if a record has no non-zero octet — [RFC 8188 §2](https://www.rfc-editor.org/rfc/rfc8188.html)
- Nonce = HMAC-SHA-256(PRK, nonce_info || 0x01) XOR SEQ, SEQ from zero — [RFC 8188 §2.3](https://www.rfc-editor.org/rfc/rfc8188.html)
- A partially delivered message must not be processed as complete — [RFC 8188 §4.2](https://www.rfc-editor.org/rfc/rfc8188.html)

**RFC 8291 key derivation (UA side)**
- "ecdh_secret = ECDH(ua_private, as_public)"; "PRK_key = HMAC-SHA-256(auth_secret, ecdh_secret)"; "key_info = "WebPush: info" || 0x00 || ua_public || as_public"; "IKM = HMAC-SHA-256(PRK_key, key_info || 0x01)" — [RFC 8291 §3.4](https://www.rfc-editor.org/rfc/rfc8291.html)
- Then "PRK = HMAC-SHA-256(salt, IKM)"; "cek_info = "Content-Encoding: aes128gcm" || 0x00"; "CEK = HMAC-SHA-256(PRK, cek_info || 0x01)[0..15]"; "nonce_info = "Content-Encoding: nonce" || 0x00"; "NONCE = HMAC-SHA-256(PRK, nonce_info || 0x01)[0..11]" — [RFC 8291 §3.4](https://www.rfc-editor.org/rfc/rfc8291.html)
- The UA "MUST generate and provide a hard-to-guess sequence of 16 octets" as the auth secret — [RFC 8291](https://www.rfc-editor.org/rfc/rfc8291.html)
- The sender's public key is "a 65-octet sequence that starts with a 0x04 octet" and "forms the entirety of the "keyid"" — [RFC 8291](https://www.rfc-editor.org/rfc/rfc8291.html)
- "An application server MUST encrypt a push message with a single record."; push services need not accept more than 4096 octets of body (at most 3993 octets of plaintext); a UA "MAY ignore the "rs" parameter"; padding "values other than 0x02 MUST cause the message to be discarded." — [RFC 8291 §4](https://www.rfc-editor.org/rfc/rfc8291.html)
- "The user agent and application MUST verify that the public key they receive is on the P-256 curve." — [RFC 8291 §7](https://www.rfc-editor.org/rfc/rfc8291.html)
- UAs "MUST consider HTTP header fields to have come from the push service" (headers are unauthenticated) — [RFC 8291](https://www.rfc-editor.org/rfc/rfc8291.html)
- Appendix A test vector: auth secret `BTBZMqHH6r4Tts7J_aSIgg`, UA private key `q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94`, salt `DGv6ra1nlYgDCS1FRnbzlw`, ECDH secret `kyrL1jIIOHEzg3sM2ZWRHDRB62YACZhhSlknJ672kSs`, plaintext "When I grow up, I want to be a watermelon." — [RFC 8291 App. A](https://www.rfc-editor.org/rfc/rfc8291.html)

**RFC 8030 headers**
- Senders "MUST include the TTL"; TTL 0 is delivered immediately if the UA is available; a push service returns 400 when TTL is omitted — [RFC 8030 §5.2](https://www.rfc-editor.org/rfc/rfc8030.html)
- Urgency: `very-low`, `low`, `normal` (default), `high`; "A push service MUST NOT deliver push messages with lower urgency than the value indicated by the user agent."; Urgency is not forwarded to the UA — [RFC 8030 §5.3](https://www.rfc-editor.org/rfc/rfc8030.html)
- Topic replaces outstanding messages with the same topic; ≤32 base64url chars; not forwarded to UAs — [RFC 8030 §5.4](https://www.rfc-editor.org/rfc/rfc8030.html)
- UA acknowledges by HTTP DELETE on the message resource — [RFC 8030 §6.2](https://www.rfc-editor.org/rfc/rfc8030.html)
- "Without additional safeguards, a push service can inspect and modify the message content." — [RFC 8030 §8.1](https://www.rfc-editor.org/rfc/rfc8030.html)

**RFC 8292 VAPID**
- The push service validates the JWT with key `k`, checks `aud` against the push resource origin and `exp` (≤24 h), and "MUST NOT use information from an invalid token" — [RFC 8292](https://www.rfc-editor.org/rfc/rfc8292.html)
- Restricted subscriptions: the UA passes the application server key as `"vapid"` in an `application/webpush-options+json` body at subscribe; the push service must reject messages without valid VAPID (401/403 "might be used") — [RFC 8292 §4](https://www.rfc-editor.org/rfc/rfc8292.html)
- The push service "MUST NOT forward the JWT or public key to the user agent"; no verification duty falls on the UA — [RFC 8292 §4.2](https://www.rfc-editor.org/rfc/rfc8292.html)

**Legacy aesgcm**
- The ED makes only `aes128gcm` mandatory; older draft codings are optional — [Push API ED](https://w3c.github.io/push-api/)
- web-push defaults to `aes128gcm` — [web-push README](https://github.com/web-push-libs/web-push); pywebpush defaults to the RFC 8188 form — [pywebpush](https://github.com/web-push-libs/pywebpush)

### Inferences
- The app's only VAPID role is to forward the site's `applicationServerKey` to the transport at registration (UnifiedPush's `register(..., vapid)`, see §4) so the endpoint is restricted; it never sees the JWT.
- `aesgcm` carries its salt and dh in `Encryption`/`Crypto-Key` HTTP headers rather than the body; a UnifiedPush distributor that forwards only the body could not support it, so advertising only `aes128gcm` is the safe choice (inference; distributor header forwarding not verified).
- Because headers are unauthenticated (RFC 8291) and the RFC 8291 test vector is published, the decrypt path's boundary test can be the Appendix A vector plus planted failures (bad delimiter, all-zero record, off-curve keyid, idlen ≠ 65, truncated body).
- TTL/Urgency/Topic are sender-to-push-service concerns; the app sees none of them and needs no handling, except that it could ask the push service for a minimum urgency (battery).

### Gaps
- Whether ntfy / other UnifiedPush servers enforce VAPID-restricted subscriptions and forward `Content-Encoding` was not checked.

## 4. Libraries for P-256 keys and aes128gcm decryption, with licences

### Takeaway
On Android, the UnifiedPush connector (Apache-2.0) already generates the keys and decrypts aes128gcm via Google Tink (Apache-2.0); the Flutter `unifiedpush` plugin (Apache-2.0) surfaces this to Dart (Android and Linux only). In Dart, `webpush_encryption` (Apache-2.0, UnifiedPush) implements RFC 8291 on `webcrypto` (Apache-2.0, bundles BoringSSL via FFI); the repo's existing `cryptography` 2.9.0 cannot do P-256 ECDH in pure Dart, but its existing `pointycastle` 3.9.1 has ECDH, secp256r1, HKDF and GCM. On iOS/macOS, CryptoKit has every primitive natively.

### Cited Findings

**Android / Kotlin**
- `org.unifiedpush.android:connector` 3.3.6, "The Apache License, Version 2.0"; POM dependencies `kotlin-stdlib` 2.2.10 and `com.google.crypto.tink:tink` 1.24.0 (runtime) — [Maven Central](https://central.sonatype.com/artifact/org.unifiedpush.android/connector)
- UnifiedPush docs: the connector libraries "generate encryption keys during a new registration, and automatically decrypt incoming messages" — [unifiedpush.org developer intro](https://unifiedpush.org/developers/intro/) (via search snippet)
- Tink `apps-webpush` (`com.google.crypto.tink:apps-webpush`) is "an implementation of RFC 8291"; decryption is a `HybridDecrypt` built with auth secret, recipient public key and private key, `contextInfo` must be null — [Tink apps/webpush README (mirror)](https://fuchsia.googlesource.com/third_party/tink/+show/413b6b51f5d8df19c81fbdaef7787619530d4081/apps/webpush/README.md); [tink-java-apps](https://www.github.com/tink-crypto/tink-java-apps) (via search snippets)
- The repo already ships `gradle:com.google.crypto.tink:tink-android` (Apache-2.0) — `openspec/specs/legal/components.tsv` (repo)

**Flutter plugin**
- `unifiedpush` 6.2.1, Apache-2.0, publisher unifiedpush.org, repo codeberg.org/UnifiedPush/flutter-connector; depends on `unifiedpush_android` ^3.4.0, `unifiedpush_linux` ^1.0.0 — [pub.dev/packages/unifiedpush](https://pub.dev/packages/unifiedpush)
- It covers Android and Linux; `PushEndpoint.pubKeySet` carries the keys; "The application automatically decrypt incoming notifications"; on failure `PushMessage.decrypted` is false and `content` holds the ciphertext; `register` takes an optional VAPID key; a distributor app is required, or an embedded distributor using Google Play services on Android; a `configurations.all` block forcing one `tink-android` version is needed when another library uses another Tink — [unifiedpush API docs](https://pub.dev/documentation/unifiedpush/latest/)

**Dart**
- `webpush_encryption` 1.0.1, Apache-2.0, repo codeberg.org/UnifiedPush/dart-webpush-encryption, depends on `webcrypto ^0.6.0`; RFC 8291 plus RFC 8188 basics; `WebPushKeySet.newKeyPair()`, `WebPush.decrypt(keys, bytes)`, `.serialize` to store; all six platforms; unverified uploader — [pub.dev/packages/webpush_encryption](https://pub.dev/packages/webpush_encryption)
- `webcrypto` 0.6.2, Apache-2.0, publisher google.dev ("not an officially supported Google product"); outside the browser "embeds BoringSSL through dart:ffi", built via Dart hooks needing cmake and a C compiler; supports ECDH deriveBits, HKDF, HMAC, AES-GCM — [pub.dev/packages/webcrypto](https://pub.dev/packages/webcrypto)
- `cryptography` 2.9.0 (Apache-2.0, already a direct dependency): its README lists `Ecdh.p256` but says "We don't have implementations of these in pure Dart."; `DartEcdh` "throws UnimplementedError" — local `~/.pub-cache/hosted/pub.dev/cryptography-2.9.0/README.md`, `lib/src/dart/ecdh.dart`; [pub.dev/packages/cryptography](https://pub.dev/packages/cryptography)
- `pointycastle` 3.9.1 (already a direct dependency) ships `ecc/curves/secp256r1.dart`, `ecc/ecdh.dart`, `key_derivators/hkdf.dart`, `block/modes/gcm.dart`; LICENSE is the Bouncy Castle (MIT-style) text — local `~/.pub-cache/hosted/pub.dev/pointycastle-3.9.1/`; [pub.dev/packages/pointycastle](https://pub.dev/packages/pointycastle)

**Swift (iOS/macOS)**
- CryptoKit: `P256.KeyAgreement.PrivateKey.sharedSecretFromKeyAgreement(with:)` returns a `SharedSecret` — [Apple docs](https://developer.apple.com/documentation/cryptokit/p256/keyagreement/privatekey/sharedsecretfromkeyagreement(with:)); `SharedSecret.hkdfDerivedSymmetricKey(using:salt:sharedInfo:outputByteCount:)` — [Apple docs](https://developer.apple.com/documentation/cryptokit/sharedsecret); `x963Representation` on P-256 keys — [Apple docs](https://developer.apple.com/documentation/cryptokit/p256/keyagreement/privatekey)

### Inferences
- RFC 8291's two HKDF stages each use HKDF-extract then a single expand block; CryptoKit's `hkdfDerivedSymmetricKey` does extract+expand in one call, so the first stage is `hkdf(salt: auth, info: key_info, 32)` and the second `HKDF<SHA256>.deriveKey(inputKeyMaterial: IKM, salt: salt, info: cek_info, 16)`; AES-GCM open is `AES.GCM.open(SealedBox(nonce:ciphertext:tag:), using:)` with the tag as the record's last 16 bytes.
- The least-new-dependency Dart path is pointycastle (already shipped) for ECDH P-256 + HKDF + GCM; `webpush_encryption` saves writing RFC 8291 but adds `webcrypto` and a native BoringSSL build on every platform (cmake on Linux CI, Windows irrelevant).
- If UnifiedPush delivers already-decrypted bytes on Android (connector + Tink), Dart-side decryption is only needed for iOS/macOS (where there is no UnifiedPush) and for a relay design; one owner of the decrypt rule (CLAUDE.md rule 1) argues for one Dart implementation everywhere and using the connector's raw mode, if it has one (unverified).
- Every primitive (ECDH P-256, HKDF-SHA-256, AES-128-GCM, HMAC-SHA-256) is a published standard; EXPORT-002's list currently names "AES-GCM, HMAC-SHA-256, HKDF-SHA-256, Argon2id, X25519 ... Elligator 2", so ECDH P-256 (and RFC 8291 as a construction) would need adding to EXPORT-002 and its construction written in the owning spec.

### Gaps
- Licence of the BoringSSL tree `webcrypto` bundles was not read; the repo gate reads every file a pub package builds (see §5), so it would be decided there.
- Current `apps-webpush` version and whether the connector uses it or its own RFC 8291 code on top of `tink` was not confirmed from source.
- Whether the UnifiedPush connector exposes a mode that hands over ciphertext with app-held keys (needed if the app wants to own the keys in `Keystores.credentials`) is unverified.
- Bouncy Castle Java was not researched (Tink covers the Android need).

## 5. Repo licence policy and how a new dependency is recorded

### Takeaway
Permissive licences (Apache-2.0, MIT, BSD-2/3, ISC, MPL-2.0, Zlib, ...) may be linked; LGPL only as a replaceable shared library; GPL/AGPL never (one Classpath-exception carve-out). Pub packages need no hand entry but every file they build is read by `test/js/licence_policy.test.js`; Gradle/pod/download pulls need a row in `components.tsv`.

### Cited Findings
- LICENSE-001: "No GPL or AGPL code SHALL be built, linked or bundled into a distributed artifact"; LGPL only as a replaceable shared library; `licences.tsv` "is the policy" — `openspec/specs/legal/spec.md` (repo)
- `licences.tsv` allows as `linked`: 0BSD, Apache-2.0, Apache-2.0 WITH LLVM-exception, BSD-2-Clause, BSD-3-Clause, BSL-1.0, CC0-1.0, HPND, ISC, MIT, MIT-open-group, MPL-2.0, OFL-1.1, Unicode-3.0, Unicode-DFS-2016, Unlicense, Zlib and others; LGPL-* only `shared`; "A licence not listed is refused." — `openspec/specs/legal/licences.tsv` (repo)
- `components.tsv` lists "Every third-party component a build file pulls in outside pub and Cargo" with licence, ships (`linked`/`shared`/`build`), version and what the licence was read from; Gradle rows read "its POM" (e.g. `gradle:com.google.crypto.tink:tink-android Apache-2.0 linked`) — `openspec/specs/legal/components.tsv` (repo)
- The gate fails when a pull site has no row, a row is stale, a licence is not allowed for how it ships, or "every file a pub package builds into the app" says a licence that may not link; it also reads plugin build files (`L.pluginBuildFiles(packages)`) — `test/js/licence_policy.test.js` (repo)
- New pub package or crate: "nothing is added by hand; the licence page picks it up" (LICENSE-003); a notice nested below a package's root LICENSE needs an `attributions.tsv` row — `openspec/specs/legal/spec.md` (repo)
- After builds, `tool/check_maven_licences.js` reads every resolved Maven artifact's POM and `tool/check_artifact_licences.js` scans built APK/IPA/macOS apps for GNU notices — `openspec/specs/legal/spec.md` (repo)
- Maven attribution is collected by `android/app/maven_licences.gradle` into `assets/native_notices/maven.json` — `openspec/specs/legal/spec.md` (repo)

### Inferences
- `unifiedpush` (Apache-2.0), `webpush_encryption` (Apache-2.0), `webcrypto` (Apache-2.0) are allowed on their stated licences; `webcrypto`'s bundled BoringSSL files are what the pub gate will actually judge.
- Adding `unifiedpush` brings its Android plugin's Gradle deps: rows such as `gradle:org.unifiedpush.android:connector Apache-2.0 linked` and `gradle:com.google.crypto.tink:tink Apache-2.0 linked` (read from POMs) would be needed if the plugin's `build.gradle` names them; the Tink `tink` vs `tink-android` duplicate-class substitution documented by the plugin would touch `android/app/build.gradle(.kts)`.
- An Apple-side CryptoKit implementation adds no dependency and no row.
- EXPORT-002's primitive list must gain ECDH P-256 (RFC 8291 construction) before shipping, per its scenario "it uses a primitive named above".

### Gaps
- Exact rows required depend on which plugin build files name which artifacts; not tested here (needs `flutter pub get` with the package added).

## 6. Where the per-site push keys live under the repo's secret rules, and the tests required

### Takeaway
The private key, auth secret, endpoint, `applicationServerKey` and options of each site's subscription(s) belong in one `SecureJsonStore` on `Keystores.credentials` (iOS `first_unlock`, which a locked-device background wake needs to decrypt), keyed by `SiteId` with a map per origin/scope; never in the site's JSON, a backup or a QR share; swept by a new `OrphanStore` value; forced off for archive-tier sites; and gated by an export test plus an entry in `test/js/secret_stores_export.test.js`.

### Cited Findings
- CLAUDE.md "Adding a new credential / secret": storage is "a `SecureJsonStore` ... on `Keystores.credentials`, keyed by `siteId` (per-site)"; "Never a new `FlutterSecureStorage` option set"; "`toJson` omits the field. No `includeSecrets` opt-in"; hydrate in `SiteListStore.load`; add the store to `OrphanStore` (`PageOrphanSweep` "does not compile until it sweeps the store"); tell the user post-import; regression test that the secret "never appears in `SettingsBackupService.exportToJson(...)`"; update the spec, then `npx openspec validate --no-interactive --all` — `CLAUDE.md` (repo)
- `Keystores.credentials`: "Cookies, proxy passwords and saved sign-ins. `first_unlock` so a background wake with the device locked can still read them"; `aeadKeys` stays `unlocked` so a locked wake cannot read them (BUG-027) — `lib/services/keystore.dart` (repo)
- `SecureJsonStore<T>`: one keystore entry holding a JSON document read and written whole, with `decode` that "must not throw", a `KeystoreFailurePolicy` (`stopUsing` for read-modify-write entries), `update()` as one exclusive step on a `SerialQueue`, and `removeOrphans(activeKeys, ...)` for map stores; callers "must not fall back to plaintext" — `lib/services/keystore.dart` (repo)
- `OrphanStore` values carry an `OrphanScope`: `session` ("an incognito site's entries are orphans too", INC-006) or `configuration` ("Configuration the user typed") — `lib/services/orphan_sweep_engine.dart` (repo)
- PWD-001..008: secrets in secure storage, hydration, orphan cleanup (PWD-004), "Settings backup files SHALL NOT contain" them (PWD-005), graceful degradation without plaintext fallback (PWD-006), "A site id SHALL NOT" begin with the reserved `__` prefix (PWD-008) — `openspec/specs/proxy-password-secure-storage/spec.md` (repo)
- `test/js/secret_stores_export.test.js` makes every file with a `SecureJsonStore<` "answer one of two ways": an export test that plants the secret, or listing in `OUTSIDE_BACKUPS` (app-level secrets the backup code never names); current export tests e.g. `'proxy passwords never appear in exports (PWD-005)'`, `'HTTPAUTH-006: saved sign-ins never appear in exports'` — `test/js/secret_stores_export.test.js` (repo)
- `SiteField` holds every key a site's JSON carries with `QrShare` (QR-001) and `BackupShare` (PERM-002) decisions — `lib/settings/site_field.dart` (repo)
- ARCH-006: archive-tier sites force off per-site features that touch "disk, background scheduling, OS-level UI, or per-`siteId` entries outside the archive's MK keyspace", via `effective*` getters such as `effectiveNotificationsEnabled` — `openspec/specs/archive/spec.md` (repo)
- Earlier design explicitly deferred the Push API ("Future work, not v1") and called real-time iOS background push via a relay "incompatible with the app's privacy model" — `openspec/changes/archive/2026-09-17-web-push-notifications/design.md`, `proposal.md` (repo)

### Inferences
- Shape: `SecureJsonStore<Map<SiteId, Map<origin-or-scope, PushRecord>>>` on `Keystores.credentials`, `KeystoreFailurePolicy.stopUsing`, its own `SerialQueue`; `PushRecord` = `{privateKey (raw 32 bytes or PKCS8), publicKey (65 bytes), auth (16 bytes), endpoint, applicationServerKey (65 bytes, for the InvalidStateError rule), userVisibleOnly, expirationTime, transport instance/token}`. The endpoint and `applicationServerKey` are not secret on their own, but keeping one record per subscription makes the store the single owner of the subscription (CLAUDE.md rule 1) and the endpoint is a capability to reach the user.
- Keyed by `SiteId` first (so `removeOrphans` and the per-site deletion work as for HTTP auth), then by origin/scope, since a subscription belongs to a service-worker registration and `OriginChoices` already keeps per-origin permission answers (PERM-002).
- Orphan scope: `session` — a subscription is state the site created, and incognito-mode requires nothing the site stores survives restart, so an incognito site's subscription should be dropped (and its transport registration removed) at the sweep. The sweep deleting local keys does not unregister from the distributor; an unregister step is needed so endpoints do not dangle (owner: the push engine, not the sweep).
- Backup/QR: no `SiteField` case (the store is not in site JSON), so neither carries it; the post-import notice should say push subscriptions are not restored and sites must resubscribe (fire `pushsubscriptionchange` with `newSubscription` null, or let `getSubscription()` return null).
- Archive-tier: an `effectivePushEnabled`-style override forced off (background scheduling + OS UI + per-site keystore entries outside the MK), so `PushManager` should reject with `NotAllowedError` or not be exposed there.
- `Keystores.credentials` (`first_unlock`) is the right keystore precisely because decrypting a push on a locked-device wake must read the private key; `aeadKeys`' `unlocked` class would fail there (BUG-027).
- Required tests (from the rules): an export test planting a private key/auth secret and asserting `SettingsBackupService.exportToJson` lacks it, named in `secret_stores_export.test.js`; the `OrphanStore` value (compile-enforced via `PageOrphanSweep`); an engine boundary test for RFC 8291 using the Appendix A vector; PWD-006-style degradation (no plaintext fallback when the keystore refuses); and `test/archive_neutrality_test.dart` must still pass (no app-tier state varying with archives).

### Gaps
- Whether one record per (site, origin) or per (site, SW scope) is right depends on how the polyfill models registrations inside flutter_inappwebview's service-worker support, which was not researched here.
- No repo precedent found for a store that must also tell a remote party (the distributor) on orphan removal.
