# BUG-027 — A background launch with the screen locked disables the encrypted caches

Status: **open.** Attempts 2 and 3 move the four AES keys to `first_unlock` and retry a refused open; the gaps below remain.

**Spec:** [web-push-notifications](../../openspec/specs/web-push-notifications/spec.md)
NOTIF-005-I (the wake that launches the app), [block-statistics](../../openspec/specs/block-statistics/spec.md)
STATS-009, [file-import-sites](../../openspec/specs/file-import-sites/spec.md),
[proxy-password-secure-storage](../../openspec/specs/proxy-password-secure-storage/spec.md)
(the `first_unlock` choice the credential stores already made)
**Code:** `Keystores.aeadKeys` in [lib/services/keystore.dart](../../lib/services/keystore.dart),
[lib/services/keychain_aead.dart](../../lib/services/keychain_aead.dart)
**Tests:** `test/secret_store_format_test.dart` ("a key moved out of the
unlocked class", "a key refused at first is opened again"), the BUG-027 cases
in `test/block_stats_service_test.dart`, `test/block_stats_detail_storage_test.dart`,
`test/html_import_storage_test.dart` and `test/webview_state_secure_storage_test.dart`.

## Symptom

On iOS, when a `BGAppRefreshTask` wake launches the process while the screen
is locked, for the rest of that process:

- the HTML cache neither reads nor writes (`HtmlCacheService`);
- imported pages show the fallback page (`HtmlImportStorage`);
- back/forward state is neither saved nor restored (`SecureWebViewStateStorage`);
- the protection report's itemised detail is not persisted
  (`SecureBlockStatsDetailStore`).

The data on disk is kept and comes back on the next launch made while the
device is unlocked. Nothing is lost; the stores are switched off.

## Root mechanism / invariant

The four AES keys these stores seal their files with live in the keychain
under `Keystores.aeadKeys`, which passes no `IOSOptions`, so the items carry
flutter_secure_storage's default accessibility, `unlocked`
(`kSecAttrAccessibleWhenUnlocked`). While the screen is locked,
`SecItemCopyMatching` answers `errSecInteractionNotAllowed`, which the plugin
reports as a `PlatformException`. `KeychainAead.open` reads that as "no key",
and each store keeps the failed open for the life of the process: the HTML
stores open once in `main()`, the webview state store marks itself
initialised, and the block-stats detail store memoises its first open.

The credential stores (`Keystores.credentials`) and the Tor bridge store
(`Keystores.torBridges`) chose `first_unlock` for this reason; the AEAD keys
and the archive slots (`Keystores.archive`) did not. An archive is only ever
opened by the user, so `unlocked` is right there.

The invariant: **a key a background wake can need is readable after first
unlock, or a failed open is retried once the device is unlocked, never kept
for the life of the process.**

## Fix attempts

1. **2026-10-07, #680.** *What:* the Tor bridge store, the one
   `first_unlock` store whose reader cached a failure, now answers a refused
   read with null (`TorBridgeSecureStorage.loadIfReadable`), and `TorEngine`
   stays un-hydrated on null so the next start asks again. Regression tests:
   "a refused read gives the engine nothing to keep (BUG-027)" and "a keystore
   that refuses leaves tor startable, and retries later". *Why:* the engine's
   retry path caught a throw the store never raises: `SecureJsonStore.read`
   turns a refusal into the default, bridges off, which the engine then kept
   for the process. *Why partial:* it covers the bridge store; the four AEAD
   stores above still keep a failed open.

2. **2026-12-17.** *What:* `Keystores.aeadKeys` is an `AeadKeystore`: the
   keys live under `first_unlock` in a keychain service of their own
   (`webspace_aead_keys`), and on iOS `KeychainAead.open` moves a key it finds
   only under the old `unlocked` item, writing the new copy before deleting
   the old. While the old copy is refused it makes no key, so a locked wake
   before the move fails as before rather than orphaning every sealed blob; a
   rotation deletes the old copy first, so a refused delete cannot let a
   retired key move back. *Why:* reported from a device whose protection
   report listed 8 blocked hosts against 3108 counted that week, with all
   three stores logging `Keystore refused to read ...: PlatformException` at
   09:40:50. The detail of every process a locked wake started was kept in
   memory only, and the list never caught up with the counters. A service of
   its own because the plugin (flutter_secure_storage_darwin 0.4.3) rewrites
   an item whose class changed by deleting it and adding it again, and a
   failed add after that delete would lose the key, and with it the only copy
   of every imported page. *Why partial:* see the gaps below.

3. **2026-12-17.** *What:* a store no longer keeps a failed open for the
   process: each holds its key as a `KeychainKey`, which opens it at the
   store's next use after a refusal, and runs a rotation in the same turns
   so an open in flight cannot hand out a key it forgot. The protection
   report's store now tells an unreadable store (`DetailUnreadable`) from an
   empty one, and `BlockStatsService` writes the detail only once a read has
   landed, merging the stored rows first, once; a reset during that read
   merges nothing (`_detailEpoch`). *Why:* attempt 2 leaves the first locked
   wake after the update, and any wake after a reboot before the first
   unlock, failing for the rest of its process, which the user then opens.
   *Why partial:* see the gaps below.

## Known open gaps

- While the keychain refuses a key, its store does nothing: a wake with the
  screen locked before the first unlocked launch after the update (or after
  a reboot, before the first unlock) reads no import, saves no back stack
  and persists no detail until the device is unlocked. Detail recorded in a
  process that ends before then is lost, while the counters keep it.
- Detail recorded in the processes that ran before the fix is gone; the
  plaintext counters kept their counts, so the report's lists stay short of
  its totals until a reset.
- An old copy whose delete is refused after the move stays in the keychain
  under `unlocked`; nothing reads it again unless the new copy goes missing.
- macOS keeps its items: `MacOsOptions` are unchanged, and no locked
  launch has been seen there. Android, Linux and Windows have no
  lock-state class.
