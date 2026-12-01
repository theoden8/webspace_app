# FCM token linkability, UnifiedPush connector key custody, and expedited WorkManager below API 31

Researched 2026-12-01. Scope changed partway through: FCM is out of every flavor, so question 1 is cut down to the one note asked for (do tokens from one install share an identifier), plus the facts already gathered.

Sources were read as source code at these revisions:
- android-connector `12e8b05` (2026-11-18, tag 3.3.6) and android-embedded_fcm_distributor `2fe24cc` (2026-11-04, after tag 3.1.0), both from codeberg.
- flutter-connector `00cb542` (2026-11-25; `unifiedpush` 6.2.1, `unifiedpush_android` 3.5.1), from codeberg.
- androidx `androidx-main` (work-runtime) and Tusky `43ae0bb`, both from GitHub.

The GitHub mirrors of the UnifiedPush repos are stale (the connector mirror is at 3.0.10, the FCM distributor mirror at 3.0.0), so cite codeberg. "Inference" marks reasoning that no source states.

## 1. FCM (dropped): do FCM tokens from one install, issued for different senders, share an identifier?

### Takeaway
Through the embedded distributor, every registration is a separate GMS registration. Its `sender` is the site's VAPID key and its subtype is `wp:<connector token>`. Unlike the Firebase SDK, the library sends no `appid` (Firebase Installation ID), so no source shows a shared `FID:` prefix across a device's tokens. Google can still link them all: every registration request is authenticated with the device's Android ID. Whether the token string itself carries an install-wide prefix was not verified.

### Cited Findings
- The embedded distributor hands out `https://fcm.googleapis.com/fcm/send/%s` with the FCM token, or a gateway URL when the app sends no VAPID key (`DefaultGateway` is `https://fcm.distributor.unifiedpush.org/wpfcm?t=$token`). — [Constants.kt L32](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/src/commit/2fe24cc532047a96003ace4b3c7446278c0bc508/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/Constants.kt#L32), [DefaultGateway.kt L12](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/src/commit/2fe24cc532047a96003ace4b3c7446278c0bc508/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/DefaultGateway.kt#L12)
- Registration talks to Play Services directly, with no Firebase SDK. The request carries:
  - `subtype = "wp:$channelId"`;
  - `sender`, `subscription` and `X-subscription` all set to the VAPID key;
  - `scope "GCM"`;
  - a `kid` of `0:`/`1:` plus the channel id.

  There is no `appid` extra. — [C2mRequests.kt L76–98](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/src/commit/2fe24cc532047a96003ace4b3c7446278c0bc508/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/c2m/C2mRequests.kt#L76)
- On receive, the library takes the still-encrypted body from GMS's `rawData` extra and rebroadcasts it as the UnifiedPush `bytesMessage`. — [FirebaseReceiver.kt L63–75](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/src/commit/2fe24cc532047a96003ace4b3c7446278c0bc508/embedded_fcm_distributor/src/main/java/org/unifiedpush/android/embedded_fcm_distributor/impl/FirebaseReceiver.kt#L63)
- The library credits the method to a microG developer's gist: "Same as above, but: ... `sender` = `<application server public key (base64 url encoded)>` ... `subtype = "wp:${UUID.randomUUID()}"` ... Regular WebPush server request to `https://fcm.googleapis.com/fcm/send/<token>`". — [gist mar-v-in](https://gist.github.com/mar-v-in/2a054e3a4c0a508656549fc7d0aaeb74#webpush), credited in the [README](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor)
- The Firebase SDK, by contrast, puts the Firebase Installation ID into every token request (`PARAM_INSTANCE_ID = "appid"`, set from `firebaseInstallations.getId()`). — [GmsRpc.java L100, L277](https://github.com/firebase/firebase-android-sdk/blob/main/firebase-messaging/src/main/java/com/google/firebase/messaging/GmsRpc.java#L277)
- GMS registration (microG's reimplementation) posts to `android.clients.google.com/c2dm/register3` with `Authorization: AidLogin <androidId>:<securityToken>` and a `device` field holding the Android ID. Google therefore ties every subtype registration to one device. — [microG RegisterRequest.java L37, L58, L71](https://github.com/microg/GmsCore/blob/f686900c68aa84d1605b52304f6615f3593c6f50/play-services-core/src/main/java/org/microg/gms/gcm/RegisterRequest.java#L71)
- Chrome builds the same endpoint, `kPushMessagingGcmEndpoint = "https://fcm.googleapis.com/fcm/send/"`, and switches to `https://fcm.googleapis.com/wp/` behind a feature flag. Its app ids use the `wp:` prefix. — [push_messaging_constants.cc L7–22](https://github.com/chromium/chromium/blob/main/components/push_messaging/push_messaging_constants.cc), [push_messaging_utils.cc L15–35](https://github.com/chromium/chromium/blob/main/components/push_messaging/push_messaging_utils.cc)
- Licence: the distributor repo moved from LGPL-2.1 to Apache-2.0 on 2026-11-04 ("Update license to Apache 2.0, to match what is published on Maven"). The earlier `transports.md` note of LGPL is outdated. — [commit 2fe24cc](https://codeberg.org/UnifiedPush/android-embedded_fcm_distributor/commit/2fe24cc532047a96003ace4b3c7446278c0bc508)

### Inferences
- Site servers likely cannot link two of WebSpace's FCM endpoints by token prefix, because no install-wide `appid` is sent. Google can link them through the Android ID. Since FCM is now out of scope, this matters only as a note.

### Gaps
- No real token was inspected, so whether GMS adds its own install-wide prefix when no `appid` is given is unverified.

## 2. Key custody in the UnifiedPush Android connector (3.3.6), a direct AND_3.1.0 implementation, and the Flutter `unifiedpush` package

### Takeaway
The Kotlin connector does let the app own the keys. `MessagingReceiver.getKeyManager(context)` is `open`, `UnifiedPush.register(...)` has an overload that takes a `KeyManager`, and a `KeyManager` whose `decrypt` returns `null` makes the connector pass the raw ciphertext through as `PushMessage(content, decrypted = false)`. The default `KeyManager` stores keys in the connector's own SQLite database:
- the P-256 private key is sealed with AES-GCM under an Android Keystore key with alias `UnifiedPush`;
- the auth secret and public key are stored base64 and unsealed.

The Flutter package exposes none of this. Its Android side calls `register` without a `KeyManager` and receives through the connector's `PushService`, which always uses `DefaultKeyManager`. So WebSpace cannot use the Flutter package as shipped and hold the keys itself.

A direct implementation of AND_3.1.0 is small. The protocol is a REGISTER broadcast plus an exported receiver for five actions plus MESSAGE_ACK plus a 5-second bindable service. Most of the connector's 3.6k lines are its fallback-distributor database, link UI and key store.

### Cited Findings

**Hooks for app-owned keys**
- `KeyManager` is a public interface with `decrypt(instance, sealed): ByteArray?` ("clear text or `null` if decryption failed"), `generate`, `getPublicKeySet`, `exists` and `delete`. — [KeyManager.kt L8–40](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/keys/KeyManager.kt#L8)
- `MessagingReceiver` has `open fun getKeyManager(context: Context): KeyManager { return DefaultKeyManager(context) }`. Its doc says: "If you wish to change the [KeyManager], you need to call [UnifiedPush.register], ... with the KeyManager." — [MessagingReceiver.kt L46–56](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L46)
- `UnifiedPush.register(context, instance, messageForDistributor, vapid, keyManager: KeyManager)` is the public overload. The plain overload uses `DefaultKeyManager(context)`. — [UnifiedPush.kt L202–240](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/UnifiedPush.kt#L202)
- Key generation happens on registration only through the `KeyManager` passed in (`keyManager?.run { if (!exists(instance)) generate(instance) }`). — [DBStore.kt L647–649](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/DBStore.kt#L647)
- A custom manager's `generate` can therefore write to WebSpace's own store, and `getPublicKeySet` can return WebSpace's `p256dh`/`auth`. Those keys reach the app in `onNewEndpoint` as `PushEndpoint(endpoint, pubKeys, ...)`. — [MessagingReceiver.kt L131–141](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L131)
- Raw pass-through on MESSAGE:

  ```kotlin
  keyManager.decrypt(co.instance, message)?.let { PushMessage(it, true) } ?: PushMessage(message, false)
  ```

  A `GeneralSecurityException` also yields `PushMessage(message, false)`. — [MessagingReceiver.kt L209–222](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L209)
- The VAPID key is only format-checked (`^[A-Za-z0-9_-]{87}$`) and forwarded in the REGISTER broadcast's `vapid` extra. The connector never needs the site's private key. — [UnifiedPush.kt L185, L248–281](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/UnifiedPush.kt#L248)
- Using the hook requires the app's own `MessagingReceiver` subclass. The library's `MessagingReceiverImpl` (which forwards to `PushService`) runs only "if there isn't another implementation of [MessagingReceiver] (with priority>-500) declared". — [MessagingReceiverImpl.kt L14–21, L57–80](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/MessagingReceiverImpl.kt#L57)

**Where the default `KeyManager` stores keys**
- The class doc: "For SDK >= 23, private keys are stored encrypted in shared preferences using AES-GCM, and a random key in the Android Key Store. For SDK < 23, private keys are stored in plain text in shared preferences." — [DefaultKeyManager.kt L14–24](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/keys/DefaultKeyManager.kt#L14)
- That doc is out of date: the store is now an SQLite database. `DBStore` is a `SQLiteOpenHelper` named `"unifiedpush-connector"`, with a `keys` table holding columns `auth`, `pubkey`, `privkey` and `iv`. — [DBStore.kt L20, L894, L939–942](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/DBStore.kt#L939)
- `WebPushKeysEntries23.genWebPushKeys()` stores:
  - `keys.auth.b64encode()` unsealed;
  - the public key serialized;
  - `sealedPrivateKey.b64encode()`, the PKCS8 private key encrypted with `AES/GCM/NoPadding`;
  - the IV.

  The AES key lives in `AndroidKeyStore` under alias `"UnifiedPush"`, generated with `KeyGenParameterSpec` (GCM, no user authentication). — [WebPushKeysEntries23.kt L57–70, L91–110, L147–148](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/keys/WebPushKeysEntries23.kt#L57)
- Decryption is a vendored, fixed copy of Tink's web-push app (`com.google.crypto.tink.apps.fixed_webpush.WebPushHybridDecrypt`), on top of `com.google.crypto.tink:tink:1.24.0`, "Remove once merged" ([tink-java-apps PR 5](https://github.com/tink-crypto/tink-java-apps/pull/5)). The connector is published as 3.3.6 with `minSdk = 16`. — [DefaultKeyManager.kt L5, L27–36](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/keys/DefaultKeyManager.kt#L27), [connector/build.gradle L32, L65–67, L76](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/build.gradle)

**Receiver behaviour that matters for custody and timing**
- The receiver identifies the registration by the `token` extra alone (`store.registrations.getInstance(it) ?: return`). The shipped manifest exports `MessagingReceiverImpl` with no permission. The connection token is the only authenticator of an incoming MESSAGE. — [MessagingReceiver.kt L120–126](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L120), [AndroidManifest.xml](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/AndroidManifest.xml)
- The receiver holds a 10 s wake lock (`acquire(10_000L)`) and sends `MESSAGE_ACK` (token + id) back to the distributor after `onMessage` returns. — [WakeLock.kt L14](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/WakeLock.kt#L14), [MessagingReceiver.kt L222, L227–245](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/MessagingReceiver.kt#L227)
- The library also ships an exported `RaiseToForegroundService`. It is a plain bound `Service` with an empty `Binder`, for "The distributor can bind with foreground importance to this service for 5 seconds", and it declares no `foregroundServiceType`. — [RaiseToForegroundService.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/internal/RaiseToForegroundService.kt), [AndroidManifest.xml](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/AndroidManifest.xml)

**Flutter `unifiedpush` 6.2.1 / `unifiedpush_android` 3.5.1**
- The Dart API is `UnifiedPush.register({instance, features, messageForDistributor, vapid})`, with no key or `KeyManager` parameter. — [unifiedpush.dart L95–107](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush/lib/unifiedpush.dart#L95)
- The Android plugin calls `up.register(context, instance = instance, messageForDistributor = message, vapid = vapid)`, the overload without a `KeyManager`, so `DefaultKeyManager` applies. It depends on `api("org.unifiedpush.android:connector:3.3.6")`. — [Plugin.kt L79–91](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush_android/android/src/main/kotlin/org/unifiedpush/flutter/connector/Plugin.kt#L79), [build.gradle.kts L46](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush_android/android/build.gradle.kts)
- Receiving goes through `UnifiedPushService : PushService()`. When no plugin is attached it starts its own `FlutterEngine` running the default Dart entrypoint with `--unifiedpush-bg`. It forwards `message.content` and `message.decrypted` to Dart. — [UnifiedPushService.kt L35–76](https://codeberg.org/UnifiedPush/flutter-connector/src/commit/00cb542257200fd095c75566c60a2ee975db48ac/unifiedpush_android/android/src/main/kotlin/org/unifiedpush/flutter/connector/UnifiedPushService.kt#L35)
- `PushService` has no `getKeyManager` hook. Only `MessagingReceiver`, `DBStore` and `UnifiedPush.kt` reference `KeyManager`. — [PushService.kt](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/PushService.kt) (grep of the tree)

**The AND_3.1.0 protocol, if implemented directly**
- Page header: "UnifiedPush Spec: AND_3.1.0". — [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- REGISTER carries:
  - `token`;
  - `pi`, for SDK < 34 only, "an IMMUTABLE pending intent requesting a broadcast to a dummy application", used to learn the caller's package;
  - on SDK 34+, the broadcast "MUST be send with broadcast option flag FLAG_SHARE_IDENTITY";
  - `vapid`, which should be sent; a distributor that needs it replies REGISTRATION_FAILED with "VAPID_REQUIRED";
  - an optional `message`.

  Source: [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- MESSAGE carries `token`, `bytesMessage` and an optional `id`. "The distrbutor MUST raise the application to the foreground importance for 5 seconds when sending this intent." The size is "between 1 and 4096 bytes (inclusive)", and the content "MUST be an encrypted content that follows RFC8291". — [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- MESSAGE_ACK: "Whenever the connector receives a message with the extra id it MUST reply with this action." "A distributor MAY retry to send a message that has not been acknowledged." On NEW_ENDPOINT, "A distributor MAY remove endpoints that haven't receive any MESSAGE_ACK within 30 seconds." — [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- After REGISTRATION_FAILED, "The connector MUST change the registration token ... for the next registration." After UNREGISTER, "the end user application MUST remove the connection token from the valid tokens." — [UnifiedPush Android spec](https://unifiedpush.org/developers/spec/android/)
- The connector's REGISTER implementation is about 35 lines:
  - a dummy `PendingIntent.getBroadcast(..., Intent("org.unifiedpush.dummy_app"), FLAG_IMMUTABLE)`;
  - the extras `token`, `features=[BYTES_MESSAGE]`, `application`, `pi`, `message` and `vapid`;
  - `BroadcastOptions.makeBasic().setShareIdentityEnabled(true)` on SDK ≥ 34.

  Source: [UnifiedPush.kt L248–288](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/UnifiedPush.kt#L248)
- Distributors are discovered with `queryBroadcastReceivers` on the REGISTER action. The manifest needs `<queries>` for the `LINK`, `REGISTER` and `UNREGISTER` actions. — [UnifiedPush.kt L405–425](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/java/org/unifiedpush/android/connector/UnifiedPush.kt#L405), [AndroidManifest.xml](https://codeberg.org/UnifiedPush/android-connector/src/commit/12e8b0560962e6b7044b314c7d42b69e2ec30461/connector/src/main/AndroidManifest.xml)
- Size of what a direct implementation replaces: 3,610 lines of Kotlin under `org/unifiedpush` (`UnifiedPush.kt` 892, `DBStore.kt` 992, `MessagingReceiver.kt` 251, link activity and helper 275), plus 701 lines of vendored Tink Java. — line counts of the 3.3.6 tree

### Inferences
- **Option A: the Kotlin connector with a WebSpace `KeyManager`.** WebSpace would declare its own `MessagingReceiver` subclass at default priority, which silences `MessagingReceiverImpl`. It would override `getKeyManager` and call the `KeyManager` overload of `register` from a WebSpace Kotlin plugin, not the Flutter package.
  - `generate` and `getPublicKeySet` read and write WebSpace's store.
  - `decrypt` returns `null`, so ciphertext reaches `onMessage` as `decrypted = false` and Dart decrypts. That gives one owner of the RFC 8291 rule (CLAUDE.md rule 1).
  - Cost: the connector still creates its `unifiedpush-connector` database (tokens, VAPID, distributor) and pulls in Tink 1.24.0, though no key would be in it.
  - `decrypted = false` is also what a failed decrypt looks like. WebSpace's own decrypt must treat it as "not yet decrypted", not as an error.
- **Option B: AND_3.1.0 directly in a small Kotlin plugin.** Inferred size: a few hundred lines. It needs:
  - a register/unregister broadcast;
  - one exported receiver for NEW_ENDPOINT, MESSAGE, UNREGISTERED, REGISTRATION_FAILED and TEMP_UNAVAILABLE;
  - a MESSAGE_ACK reply;
  - a bound no-op raise-to-foreground service;
  - distributor discovery through `queryBroadcastReceivers`.

  It drops Tink and the second database. The hard parts are what the connector's `DBStore` encodes:
  - token rotation after REGISTRATION_FAILED;
  - fallback distributors on TEMP_UNAVAILABLE;
  - re-registering every instance when UNREGISTERED names a new distributor.

  WebSpace's step-table and `SecureJsonStore` patterns would own that state.
- **Gate for option B.** The token is the only authenticator, so per-registration tokens must be unguessable and stored as secrets (`Keystores.credentials` / `OrphanStore`, per the CLAUDE.md credential recipe). A leaked token lets any installed app inject MESSAGE intents. Under option A, the payload still fails AEAD without the site's keys.
- **The default `KeyManager` falls short of the repo's secret rules.** The auth secret is unsealed in an app database. The app manifest sets no `allowBackup` or `dataExtractionRules`, so the default is on: `grep` of `android/app/src/main/AndroidManifest.xml` finds neither. That database would likely ride Android Auto Backup. The Keystore-sealed private key would not be usable after a restore, but the auth secret would be readable. This is inferred and the Auto Backup inclusion rules were not re-read. It argues for option A or B.
- **Flutter package.** Its Linux side (`unifiedpush_linux`, D-Bus) was not checked for raw delivery.

### Gaps
- The full text of the AND_3.1.0 receiver-side rules (exported flags, required permission) was read only through a summarizing fetch, and the summary said the page does not specify them. Read the page directly before implementing.
- Not checked: whether any distributor sends `bytesMessage` larger than 4096 bytes, or relies on the `features` extra.
- The `unifiedpush_linux` D-Bus API's raw or decrypted delivery is unverified.

## 3. Expedited WorkManager below API 31, and the NOTIF-015 no-foreground-service gate

### Takeaway
On API < 31, an expedited request is not a JobScheduler expedited job. WorkManager runs the worker as a foreground service through its own `SystemForegroundService`, after awaiting `getForegroundInfoAsync()`. The default implementation fails with an `IllegalStateException`.

`OutOfQuotaPolicy` acts only when `JobScheduler.schedule` rejects the job. Below API 31 the job is never marked expedited, so `RUN_AS_NON_EXPEDITED_WORK_REQUEST` does not stop the foreground service there. Tusky (minSdk 24) does what the docs say: it expedites with `DROP_WORK_REQUEST` and supplies a `ForegroundInfo` notification, so on Android 7 to 11 it runs push work as a foreground service.

WebSpace's minSdk is 24 (Flutter 3.44.9's `flutter.minSdkVersion`). Such a design would pass `notification_no_foreground_service.test.js` as written, because the gate reads only app sources and manifests and WorkManager's service comes from the library's merged manifest. It would still break NOTIF-015's intent on API 24 to 30. The compliant choice is to call `setExpedited` only when `SDK_INT >= 31` and enqueue plain one-time work below that.

### Cited Findings

**Android docs**
- "To maintain backwards compatibility for expedited jobs, WorkManager might run a foreground service on platform versions older than Android 12. Foreground services can display a notification to the user." — [Define work requests](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)
- "Any `ListenableWorker` must implement the `getForegroundInfo` method if you would like to request that the task run as an expedited job." "Failing to implement the corresponding `getForegroundInfo` method can lead to runtime crashes when calling `setExpedited` on older platform versions." — [Define work requests](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)
- Quota policies: "`OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST`, which causes the job to run as an ordinary work request", and "`OutOfQuotaPolicy.DROP_WORK_REQUEST`, which causes the request to cancel if there is not sufficient quota." Quota "is based on the standby bucket and process importance", and "While your app is in the foreground, quotas won't limit the execution of expedited work." — [Define work requests](https://developer.android.com/develop/background-work/background-tasks/persistent/getting-started/define-work)

**androidx.work source (`androidx-main`)**
- `workForeground(...)` begins `if (!spec.expedited || Build.VERSION.SDK_INT >= 31) return`. It then awaits `worker.getForegroundInfoAsync()`, throws `IllegalStateException("Worker was marked important ... but did not provide ForegroundInfo")` on null, and calls `foregroundUpdater.setForegroundAsync(context, worker.id, foregroundInfo)`. — [WorkForegroundRunnable.kt L31–51](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/utils/WorkForegroundRunnable.kt#L31)
- `WorkerWrapper` calls `workForeground(...)` right before `worker.startWork()`. — [WorkerWrapper.kt L357–371](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/WorkerWrapper.kt#L357)
- The default `ListenableWorker.getForegroundInfoAsync()` completes with `IllegalStateException("Expedited WorkRequests require a ListenableWorker to provide an implementation for`getForegroundInfoAsync()`")`. `CoroutineWorker.getForegroundInfo()` throws "Not implemented". — [ListenableWorker.java L254–260](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/ListenableWorker.java#L254), [CoroutineWorker.kt L100–101](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/CoroutineWorker.kt#L100)
- `SystemJobInfoConverter` marks the JobInfo expedited only `if (Build.VERSION.SDK_INT >= 31 && workSpec.expedited && !isRetry && !isDelayed)`. — [SystemJobInfoConverter.java L149–154](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/background/systemjob/SystemJobInfoConverter.java#L149)
- The out-of-quota fallback lives in `SystemJobScheduler.scheduleInternal`. Only when `mJobScheduler.schedule(jobInfo) == RESULT_FAILURE` and the policy is `RUN_AS_NON_EXPEDITED_WORK_REQUEST` does it set `workSpec.expedited = false` and reschedule. — [SystemJobScheduler.java L229–246](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/java/androidx/work/impl/background/systemjob/SystemJobScheduler.java#L229)
- The work-runtime manifest declares `<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />` and the service `androidx.work.impl.foreground.SystemForegroundService` (not exported, no `foregroundServiceType`), which the app's merged manifest receives. — [work-runtime AndroidManifest.xml L23, L41–47](https://github.com/androidx/androidx/blob/androidx-main/work/work-runtime/src/main/AndroidManifest.xml)

**Tusky (a UnifiedPush client)**
- Its push handler enqueues `OneTimeWorkRequest.Builder(NotificationWorker::class.java).setExpedited(OutOfQuotaPolicy.DROP_WORK_REQUEST)` with a `CONNECTED` network constraint. — [NotificationService.kt L175–178](https://github.com/tuskyapp/Tusky/blob/43ae0bb4556392393a3d759ce42a93f3a003e83a/app/src/main/java/com/keylesspalace/tusky/components/systemnotifications/NotificationService.kt#L175)
- `NotificationWorker : CoroutineWorker` overrides `getForegroundInfo() = ForegroundInfo(NOTIFICATION_ID_FETCH_NOTIFICATION, notification)`, using a dedicated "worker" notification. — [NotificationWorker.kt L38–52](https://github.com/tuskyapp/Tusky/blob/43ae0bb4556392393a3d759ce42a93f3a003e83a/app/src/main/java/com/keylesspalace/tusky/worker/NotificationWorker.kt#L38)
- Tusky's `minSdk` is 24, and its manifest has `android.permission.FOREGROUND_SERVICE`. — [app/build.gradle L33](https://github.com/tuskyapp/Tusky/blob/43ae0bb4556392393a3d759ce42a93f3a003e83a/app/build.gradle#L33), [AndroidManifest.xml L10](https://github.com/tuskyapp/Tusky/blob/43ae0bb4556392393a3d759ce42a93f3a003e83a/app/src/main/AndroidManifest.xml#L10)

**WebSpace's gate and build**
- The NOTIF-015 gate checks four things:
  - (a) every `android.permission.FOREGROUND_SERVICE_[A-Z_]+` in `android/app/src/**/AndroidManifest.xml` is MEDIA_PLAYBACK or MEDIA_PROJECTION;
  - (b) the app manifests' `<service>` elements with `foregroundServiceType` are exactly `.MediaPlaybackService` and `.ScreenShareService`;
  - (c) `startForeground(Service)?(` appears only in `MediaPlaybackService.kt`, `ScreenSharePlugin.kt` and `ScreenShareService.kt`;
  - (d) the iOS background modes are `audio`, `fetch` and `processing`.

  Source: [test/js/notification_no_foreground_service.test.js](../../test/js/notification_no_foreground_service.test.js)
- Its header: "Apps that notify from the background are woken by a push channel; they do not stay resident." — [test/js/notification_no_foreground_service.test.js L3–4](../../test/js/notification_no_foreground_service.test.js)
- App build: `compileSdkVersion 36`, `minSdkVersion flutter.minSdkVersion`, `targetSdkVersion 36`, `androidx.work:work-runtime-ktx:2.9.1`. The app manifest already declares plain `android.permission.FOREGROUND_SERVICE` (line 14) for BGAUDIO-006. — [android/app/build.gradle L27, L64–65, L304](../../android/app/build.gradle), [AndroidManifest.xml L14](../../android/app/src/main/AndroidManifest.xml)
- Flutter 3.44.9 (pinned by `.fvmrc`) sets `val minSdkVersion: Int = 24`. — `/root/flutter-3.44.9/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt` L26 ([upstream file](https://github.com/flutter/flutter/blob/3.44.9/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt))
- No Kotlin under `android/app/src` calls `setExpedited`, `getForegroundInfo` or `setForeground` today, and the NOTIF-005-A wake is a periodic request. — grep of `android/app/src`

### Inferences
- **On API 24 to 30, `setExpedited(...)` with any `OutOfQuotaPolicy` plus a `getForegroundInfo` turns each push into a WorkManager foreground service with a visible notification.**
  - `RUN_AS_NON_EXPEDITED_WORK_REQUEST` does not prevent it: below 31 the JobInfo is never expedited, so the "schedule failed" fallback never fires (SystemJobScheduler L238).
  - Without a `getForegroundInfo`, the same request fails at run time on those versions: `workForeground` throws before `startWork`, and `WorkerWrapper` treats that as a failure. The work does not run at all.
- **The gate as written would not catch it.**
  - (a) Plain `FOREGROUND_SERVICE` does not match `FOREGROUND_SERVICE_[A-Z_]+`, and the app already declares it.
  - (b) `SystemForegroundService` comes from the library's merged manifest, not `android/app/src`.
  - (c) The app code would call `setExpedited` / `getForegroundInfo`, never `startForeground`.

  The design would pass the test but contradict NOTIF-015's header. To lift this to the gate, add a check that `setExpedited(` appears only behind an `SDK_INT >= 31` guard or not at all, and that no worker overrides `getForegroundInfo`. Alternatively, mark `SystemForegroundService` with `tools:node="remove"` in the app manifest and assert that. Neither is implemented; both are suggestions.
- **A compliant pattern for API 24 to 30** (inferred): in the push receiver, enqueue a plain `OneTimeWorkRequest` with a network constraint, and add `setExpedited(RUN_AS_NON_EXPEDITED_WORK_REQUEST)` only when `Build.VERSION.SDK_INT >= 31`. A plain job may be deferred by Doze or standby buckets. The UnifiedPush distributor's 5-second foreground-importance raise and the receiver's 10 s wake lock cover only the receiver itself. Show the fallback notification from the receiver when the work does not finish in time, as `sw_delivery.md` proposes.
- On API 31+, an expedited job has no foreground service. A worker that overrides no `getForegroundInfo` is fine there as long as it never calls `setForeground`.

### Gaps
- `androidx-main` was read, not the 2.9.1 tag the app pins. The `SDK_INT >= 31` split in `workForeground` and `SystemJobInfoConverter` dates from 2.7.0, when expedited work arrived, but 2.9.1's exact file layout (`WorkerWrapper.java` vs `.kt`) was not confirmed.
- No measurement of how long a plain (non-expedited) one-time job waits on API 24 to 30 after a UnifiedPush MESSAGE in Doze or app-standby buckets.
- How other UnifiedPush apps (Element, Molly, Fedilab) handle API < 31 was not checked; only Tusky was.
