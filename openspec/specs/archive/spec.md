# Webspace Archive

## Status

Implemented; manual hardware validation pending. All requirements
ARCH-001 through ARCH-009 are wired end-to-end:

- **ARCH-001 (active-state neutrality):** enforced by filtering on
  `WebViewModel.isArchiveTier` in `_persistSites`,
  `ShortcutController.syncSites`, and `BackupController.export`. Regression tests in
  `test/archive_neutrality_test.dart`.
- **ARCH-002 (passphrase KDF):** `ArchiveStorage.ensureKdfSalt` (16 random
  bytes per install, minted with the slot pool) + `ArchiveCrypto.deriveKey`
  (Argon2id 64 MiB / t=3 / p=4 / 32 bytes). `ArchiveCrypto.deriveSalt` is the
  superseded passphrase-derived salt, kept only to open pre-upgrade slots,
  which are re-sealed under the stored salt on first open.
- **ARCH-003 (fixed slot pool):** 16 slots × 128 KiB each in
  `flutter_secure_storage`; slot bytes = full AEAD wire size with
  length-prefixed plaintext padding.
- **ARCH-004 (open/close lifecycle):** `ArchiveController.open` /
  `moveIn` / `close` / `closeAll` (`lib/controllers/archive_controller.dart`),
  each committing its rows through the page's `_commitSites`. In-memory key
  only; zeroed on close.
- **ARCH-005 (multi-archive concurrency):** per-handle slices in
  `ArchiveController`; closing one leaves the others intact.
- **ARCH-006 (per-site override matrix):** `effectiveNotificationsEnabled`
  / `effectiveLocalCdnEnabled` getters; home-shortcut menu hides for
  archive-tier sites; persistence and iOS App Intents shortcut sync
  filter on `isArchiveTier`. The effective getters are the whole
  mechanism, so a consumer that reads the raw field instead is the
  recurring failure — the legacy cookie engine and the nested-webview
  launch both did.
- **ARCH-007 (opaque container ids):** HMAC-derived
  `archiveContainerKey`, the site's `containerKey`, bound through its
  `SitePosture` and named by every container operation; teardown on
  close via `ContainerNative.deleteContainer`.
- **ARCH-008 (settings entry point):** Restore archive / Close all
  archives tiles in the Data section of `AppSettingsScreen`; per-site
  "Close archive" item in the site context menu.
- **ARCH-009 (background snapshot mask):** `_maskBackground` overlay
  paints over the running tree on `inactive` / `paused` / `hidden` when
  at least one archive is open.

**Archive-tier collections:** an open archive's named collections are
materialised into `_sites.webspaces` (marked `isArchiveTier`, a runtime-only
flag) so a restored archive keeps its grouping. `ShellStore.saveWebspaces`
filters on the flag so they never enter app-tier SharedPreferences;
their membership rides the archive's own encrypted state and is
re-captured on close. Reopening restores the grouping; closing falls
back to the "All" view if the user was inside an archive collection.

**ARCH-010 (export opt-in):** when one or more archives are open, the
settings export prompts whether to bundle them. Each open archive is
sealed into a self-contained base64 section (`Archive.exportSection`,
AES-256-GCM under the archive key, no slot AAD, prefixed with the exporting
install's ARCH-002 salt so another device can derive the same key) stored under
the optional `extraSections` key in the backup JSON. The prompt only
appears while archives are open — at which point their content is
already visible in the switcher — so a backup taken with none open is
byte-identical to one produced without the feature (the key is omitted
entirely). Import detects `extraSections` and prompts for a passphrase
per round (`Archive.importSections`); sections that decrypt are written
to the slot pool (not opened); the rest can be restored by entering
another passphrase, or skipped.

## Purpose

Webspaces accumulate over time. Users who keep collections for occasional use — old projects, dormant accounts, research that comes and goes — end up with a cluttered switcher and an ever-growing active footprint. Archiving lets a webspace be set aside until needed and restored with a passphrase. The feature is gated such that the active app state is unaffected when no archives are restored; automated tests assert this invariant so regressions stay easy to bisect and users who never touch the feature see no change in behavior.

**Formal model:** ARCH-001 active-state byte-identity is a 2-safety hyperproperty (it relates a 0-archive run to an N-closed-archive run), so it is model-checked by **self-composition** in [formal/archive.tla](../../../formal/archive.tla) as `ByteIdentity` (the app-tier state never diverges with archive presence); the `Leak` demonstrator folds the archive count into app-tier state and TLC rejects it. Proved for unbounded writes/archives in [formal/proofs/archive_identity.tla](../../../formal/proofs/archive_identity.tla).

## Problem Statement

The current model assumes every webspace is live:

- Every webspace is enumerated in the switcher.
- Every site under every webspace contributes to startup index loading and lazy-loading priority.
- Every per-site cookie jar lives in the active [`cookie_secure_storage`](../cookie-secure-storage/spec.md) namespace, keyed by `siteId`.
- Every site's container directory, icon cache, etc. lives on disk indefinitely.

For a user who maintains webspaces they touch once a quarter — dormant accounts, archived projects, one-off research — this is constant overhead on a feature they rarely use. The user-facing fix would be "let me put a webspace away and bring it back when I need it," with an extra password gate so the put-away content carries the same secure-at-rest property as the rest of the secure-storage cookies.

This spec adds an archive feature that satisfies both. Crucially, when no archive has been restored in the current process, the app behaves *byte-identically* to a build without the feature — a property we assert with automated regression tests so the feature stays easy to bisect.

## Solution

### User-facing model

- The user creates an archive while moving a site into it. If the passphrase matches no existing archive, the UI offers to create one and move the site into it.
- The user opens an archive by typing its passphrase into the same screen. Webspaces and sites in that archive appear in the switcher alongside the user's regular webspaces.
- The Backup and archives screen lists archives open in this process. Each entry shows its sites and offers close and removal while keeping its sites and collections.
- The user closes an archive by long-pressing one of its webspaces ("Close this archive") or by using "Close all archives" in settings. Closing flushes any cookie changes back to the encrypted store and tears down the archive's per-site containers.
- Multiple archives can be open at once. Each is independent.
- Archives auto-close on process exit (cold launch, force-stop, OS-killed-under-memory-pressure, reboot). Within a running process, an archive stays open until the user closes it explicitly.

### Internal model

- An *archive key* `MK_arch` is derived from the user's passphrase via Argon2id over the install's stored random salt. On a given install the same passphrase always produces the same key — the passphrase **is** the archive's identity there; across installs the same passphrase yields different keys, which is what stops one precomputed table from covering every device. An exported section carries its salt so it can still be restored elsewhere.
- All archive state — webspace list, per-site `WebViewModel` JSON, cookies — is packed into a single ciphertext entry per archive in `flutter_secure_storage`, encrypted under `MK_arch` with AES-256-GCM.
- The ciphertext entry lives in one of a fixed pool of K slots allocated at first launch. Slots are indistinguishable from random when unpopulated; slot count is constant regardless of how many archives exist. Restoration scans the pool, trial-decrypting each slot with the candidate key.
- Per-site features that touch disk, background scheduling, or OS-level UI are disabled or forced for archive-tier sites (notifications, home-shortcuts, LocalCDN, file-import-sites, authenticated proxies). Incognito mode is forced on so localStorage / IndexedDB / ServiceWorker state stays inside the container and doesn't persist beyond a session.
- Per-site containers for archive-tier sites use opaque, key-derived identifiers and are torn down on archive close. Cookies survive across sessions via the archive's ciphertext entry; container-internal state (localStorage, IndexedDB, ServiceWorkers, HTTP cache) does not.

## Requirements

### Requirement: ARCH-001 — Active state neutrality

The active app state SHALL be byte-identical regardless of whether the device has zero or N archives where all are closed. No counter, flag, version, salt, MRU entry, or feature-touched marker may vary with archive presence or count.

#### Scenario: SharedPreferences unchanged after archive create/open/close cycle

**Given** a fresh app install with no archives
**And** a snapshot of the SharedPreferences XML on disk after first launch
**When** the user creates an archive, adds a site to it, closes it, reopens it, and closes it again
**Then** the SharedPreferences XML on disk equals the snapshot byte-for-byte
**And** the `AppPref` registry contains no archive-related key

#### Scenario: app-tier WebViewModel collection unchanged

**Given** a process with M app-tier sites in `_sites.models`
**When** the user opens an archive, switches between its sites, and closes the archive
**Then** `_sites.models.length == M` before and after
**And** `_sites.loaded` for app-tier indices is unchanged
**And** the selected app-tier index and `_sites.selectedWebspaceId` are unchanged

#### Scenario: settings-backup export bytes equal across archive operations

**Given** an export of the current settings produced via `SettingsBackupService.exportToJson(...)`
**When** the user opens an archive, performs operations on it, closes it
**And** re-runs `SettingsBackupService.exportToJson(...)` with the same `exportedAt` timestamp pinned
**Then** the two JSON strings are equal

#### Scenario: feature gate not used yields baseline behavior

**Given** an app process where no archive has been created and no passphrase has been entered
**When** the app runs normally through startup, site activation, settings, export, import
**Then** every code path that touches `ArchiveStorage` returns early as a no-op
**And** no `flutter_secure_storage` write occurs that wouldn't have occurred on a build without the feature, except for the one-time slot-pool initialization (the K slots plus the ARCH-002 salt entry, written together and independently of whether any archive exists)

### Requirement: ARCH-002 — Passphrase-based key derivation

Archive keys SHALL be derived from the user's passphrase via Argon2id over a **random per-install salt**, deterministically within one install — the same passphrase produces the same key on the device that minted the salt. The salt SHALL be 16 bytes from `Random.secure()`, stored in `flutter_secure_storage` under a single fixed entry name. No key and no passphrase-derived material is persisted.

The salt SHALL NOT be a function of the passphrase. A passphrase-derived salt carries no anti-precomputation entropy: it maps passphrase P to the same `MK_arch` on every install, which turns the Argon2id cost into a one-time table-building cost amortized across all users instead of a per-target cost, and lets a precomputed wordlist table trial-decrypt a seized device's slots at AES-GCM speed.

#### Scenario: Derivation parameters are explicit and stable

**Given** the archive key derivation service
**When** a key is derived from passphrase P
**Then** the salt is the 16 random bytes stored for this install by `ArchiveStorage.ensureKdfSalt`
**And** the key is `Argon2id(password: P, salt: salt, m: 64MiB, t: 3, p: 4, hashLen: 32)`
**And** the derivation completes in roughly 0.5–2 seconds on target hardware
**And** the parameters are constants in `ArchiveCrypto`, not configurable at runtime

#### Scenario: The salt is minted with the slot pool, not with the first archive

**Given** a device where the slot pool has been initialized and no archive has ever been created
**When** the secure-storage namespace is inspected
**Then** the salt entry is present and holds the fixed entry length
**And** its presence, name, and length are identical to those on a device holding N closed archives (ARCH-001)

#### Scenario: Two installs derive different keys from one passphrase

**Given** two installs of the same app build with different stored salts
**When** each derives a key from the same passphrase P
**Then** the two 32-byte `MK_arch` values differ
**And** a table precomputed against one install is worthless against the other

#### Scenario: Same passphrase across devices via an exported section

**Given** an archive exported with `Archive.exportSection` on device A
**When** the section is imported on device B under the same passphrase P
**Then** device B derives the section's key using the salt carried in the section's cleartext header
**And** the archive is re-sealed under device B's own stored salt before it is written to a slot

#### Scenario: An archive sealed before the stored salt still opens

**Given** a slot sealed under the legacy `HKDF-SHA256(P, info: "archive-salt-v1")` salt
**When** the user opens it with passphrase P after upgrading
**Then** the open path first tries the stored-salt key, then the legacy key
**And** the slot is re-sealed under the stored-salt key on that first successful open
**And** subsequent opens of that archive need only the stored-salt derivation

#### Scenario: Key material lives only in memory

**Given** an archive has been opened
**When** the archive is closed (explicitly, via process exit, or via OS-kill)
**Then** the `Uint8List` holding `MK_arch` is zero-filled before being released
**And** no `MK_arch` byte is ever written to disk
**And** the passphrase string is dropped from the dialog state without being stored

### Requirement: ARCH-003 — Fixed slot pool storage

Archive state SHALL be stored in a fixed pool of `K = 16` slots in `flutter_secure_storage`. The pool is allocated on first launch and never grows or shrinks. Slot entry names are constants in code, not key-derived; slot value bodies are AEAD ciphertext, padded to a uniform size when unpopulated.

#### Scenario: Pool initialized on first launch

**Given** a fresh app install
**When** the app reaches the post-startup point where the slot pool is checked
**Then** if any of the K slot entries is missing, all K are written with random bytes of the fixed slot size
**And** the missing-entry check is idempotent — subsequent launches do not rewrite existing slots

#### Scenario: Slot size constant

**Given** the slot pool
**When** any slot is read
**Then** its byte length is exactly the configured slot size constant (whether the slot holds an archive or random padding)

#### Scenario: Trial decryption resolves an archive

**Given** archive A occupies one of the K slots, encrypted under `MK_A`
**When** the user enters a passphrase that derives to `MK_A`
**Then** the open routine reads each slot in order, attempts `AES-256-GCM-decrypt(slot_bytes[head], key=MK_A, nonce=slot_bytes[12:24], AAD=slot_index_bytes)` for each
**And** the slot whose GCM tag verifies yields the archive plaintext
**And** all other slots fail GCM verification and are skipped silently

#### Scenario: Wrong passphrase yields no archive

**Given** no archive on the device is encrypted under the candidate key
**When** the user enters a passphrase whose derived key matches no slot
**Then** every slot fails GCM verification
**And** the open routine returns "no archive found"
**And** no UI distinguishes this response from "archive opened, contents empty" beyond the resulting state visible in the switcher

#### Scenario: Create when no archive exists for this passphrase

**Given** a passphrase whose derived key matches no slot in the pool
**When** the user confirms "create new archive with this passphrase" while moving a site
**Then** a random slot among those that did not decrypt is overwritten with the new archive's ciphertext
**And** the previous random padding in that slot is irrecoverable

### Requirement: ARCH-004 — Open/close lifecycle

The archive open/close lifecycle SHALL keep `MK_arch` in memory only, persisting it for the lifetime of the running process unless explicitly closed.

#### Scenario: Stay open across backgrounding

**Given** an archive is open
**When** the app is backgrounded and resumed within the same process
**Then** the archive remains open
**And** the user is not re-prompted for the passphrase

#### Scenario: Close on explicit user action

**Given** an archive is open with sites loaded
**When** the user invokes "Close this archive" on any of its sites or "Close all archives" from settings
**Then** any pending cookie changes for that archive are flushed back to its ciphertext slot
**And** the archive's per-site containers are torn down via `ContainerNative.deleteContainer`
**And** the archive's `WebViewModel` instances are dropped from the runtime
**And** `MK_arch` is zero-filled in memory
**And** the switcher no longer shows the archive's webspaces

#### Scenario: Closing keeps the app-tier sites where they were

**Given** a site moved into an open archive keeps its row above app-tier sites, and app-tier sites below it are loaded, one of them on screen
**When** the archive is closed
**Then** the same app-tier sites stay loaded and the same one stays on screen
**And** a site of the archive that was on screen leaves the page on the webspace list
**And** a Tor site of the archive no longer holds the Tor runtime up (TOR-002)
**Because** the close goes through `_commitSites(ArchiveClosed(...))`, whose `SiteRuntime.apply` takes each closed site out of the loaded set and off the screen, which hold sites rather than rows, and which reconciles the Tor refcount after every change (BUG-029)

#### Scenario: Close on process exit

**Given** an archive is open
**When** the process exits (cold-launch the app again, force-stop, OS-kills under memory pressure, device reboots)
**Then** on next launch the archive is closed (the only way to reopen is to enter the passphrase again)
**And** any cookie changes that were not flushed before the exit are lost — flushes happen on close, on explicit save points, and on app-pause

### Requirement: ARCH-005 — Multi-archive concurrency

The system SHALL allow any number of archives to be open at the same time, each independent.

#### Scenario: Open second archive while first remains open

**Given** archive A is open
**When** the user enters a passphrase that opens archive B
**Then** archive B's webspaces appear in the switcher alongside archive A's and the app-tier webspaces
**And** archive A's state is unchanged

#### Scenario: Closing one archive does not affect the other

**Given** archives A and B are open
**When** the user closes archive A
**Then** archive A's webspaces and sites are removed from the runtime
**And** archive B's webspaces and sites remain in the switcher and continue to function
**And** `MK_B` is unaffected

#### Scenario: Independent ciphertext

**Given** archives A and B both occupy slots in the pool
**When** the user updates a site in archive A and closes it
**Then** only A's slot is overwritten
**And** B's slot bytes are unchanged

### Requirement: ARCH-006 — Per-site feature overrides for archive-tier sites

For sites in archive-tier webspaces, per-site features that touch disk, background scheduling, OS-level UI, or per-`siteId` entries outside the archive's MK keyspace SHALL be forced off or routed through the archive's key. The forced overrides are enforced at `WebViewModel` construction and are not user-configurable for archive sites.

The override matrix:

| Field | Archive-tier value | Reason |
|---|---|---|
| `notificationsEnabled` | always `false` | Notif sites auto-load at startup, register in iOS `BGAppRefreshTask` / Android `WorkManager`, prioritized in `SiteRetentionPriority` — all observable beyond archive state. |
| `localCdnEnabled` | always `false` | Per-site CDN cache writes site-correlated files to disk. |
| `incognito` | always `true` | Forces per-session localStorage / IndexedDB / ServiceWorker / HTTP-cache scope inside the container; nothing survives a session beyond cookies. |
| Home-shortcut action | unavailable | Pinning to launcher writes a system-level shortcut visible in launcher state. |
| File-imported sites | unavailable | `HtmlImportStorage` lands HTML in the app-tier encrypted store keyed by app-tier paths. |
| Per-site authenticated proxies | password not persisted | `ProxyPasswordSecureStorage` keys by `siteId` in app-tier secure storage; unauthenticated (host/port-only) proxies are fine. |
| Auto-load at startup | never | Archive `siteId`s never enter `_loadedIndices` at startup regardless of any per-site flag — loading happens only after archive open. |
| Tracking-protection's LocalCDN sub-component | silently no-op | The umbrella ETP feature still applies (ClearURLs, DNS, content blocker, fingerprinting shim, Lockdown Mode (ETP-032) — all runtime-only); only the LocalCDN sub-component is skipped. |
| HTML caching (`htmlCachingEnabled`) | no effect | `htmlSourceFor` ([html_source.dart](../../../lib/services/html_source.dart)) returns `HtmlSource.none` for archive-tier sites, so `loadsCacheFirst` is false and the first-paint path in `lib/widgets/site_webview_stack.dart` always loads live. The engine's HTTP cache a load fills lives in the site's opaque container, which goes on close. |
| Webview navigation state (`SecureWebViewStateStorage.saveState` / `loadState`) | disabled | A per-`siteId` encrypted file containing `controller.saveState()` bytes (back/forward URL stack, Apple form data). Gated by an explicit `isArchiveTier` check in `_captureStateBytes` and the load path in `activate`. Archive sites lose the in-process back/forward stack on memory-pressure eviction; acceptable trade for not leaking the URL stack to disk. `_closeArchive` calls `removeState(siteId)` for every owned site as a defensive back-erasure pass — covers any pre-fix bytes plus future code paths that forget the gate. |
| `cameraMode` (web camera access) | effectively `block` | `effectiveCameraMode` denies without prompting: the Block/Use-file/Allow popup, the file picker, and Android's OS permission dialog are OS-level UI, and a real grant lights the system camera indicator. Stored mode and any picked `virtualCameraSource` preserved for when the site leaves the archive. See [web-camera-access](../web-camera-access/spec.md) CAM-006. |
| Cookie persistence in the legacy engine | never written | `CookieIsolationEngine` reads `effectiveIncognito`, not the raw `incognito` field, at every guard. The raw field made an archive site's non-Secure cookies land in plaintext SharedPreferences (`cookies_fallback`) keyed by its cleartext `siteId` — underneath `_saveWebViewModels`'s `!isArchiveTier` filter, and a direct ARCH-001 break. See [per-site-cookie-isolation](../per-site-cookie-isolation/spec.md) ISO-005. |
| Tor exit-country pin | uses a kept GeoIP table, never downloads one | The table a pin needs (TOR-014) is a file outside the archive's keyspace; downloaded for an archived site alone, its presence and timestamp would say one pinned a country. `SiteUnloadEngine.torExitPinIsArchiveOnly` decides it. With no table kept, the pin fails closed (`exitCountryData`) rather than being dropped, since dropping it would route the site through a country it did not ask for. |
| Saved sign-ins (HTTP authentication) | never read or saved | `HttpAuthSecureStorage` keys by `siteId` in app-tier secure storage. `effectiveHttpAuthMemory` is `off`, so the sign-in prompt still works for the session but offers no Remember and reads nothing; the Saved sign-ins row is hidden. See [http-auth-prompt](../http-auth-prompt/spec.md) HTTPAUTH-004. |
| Nested webviews (`InAppWebViewScreen`) | inherit the effective values | The two `launchUrlFunc` call sites pass `effectiveNotificationsEnabled` / `effectiveCameraMode` / `effectiveMicrophoneMode` / `effectiveProtectedContentAllowed` / `effectiveIncognito`, not the stored fields. Passing a raw value let an archive site post OS notifications naming itself from a nested webview, and those persist in the shade after the archive is closed. |
| Logging that mentions any per-`siteId` identifier | `LogSensitivity.sensitive` | The tier-aware [`LogService`](../../../lib/services/log_service.dart) routes sensitive entries to a memory-only ring; they never reach disk, `debugPrint`, exports, or `adb logcat` / Console.app. Any new log call that includes a `siteId`, container name, cookie hostname, URL, or page title MUST be tagged sensitive (audit per #354 already covers every existing call site in `lib/`). The archive runtime flow (`_materialiseArchive`, `_openArchive`, `_closeArchive`, `_moveSiteToArchive`, `_promptRestoreArchive`) adds no log calls at all — strongest possible posture. |

Adding any new per-site feature SHALL re-run this audit. The CLAUDE.md per-site checklist gains an explicit "archive-tier compatibility" item.

#### Scenario: Notifications disabled in archive sites

**Given** an archive is being opened and its plaintext webspace list includes a site whose stored `notificationsEnabled` is `true`
**When** the runtime constructs the `WebViewModel` for that site
**Then** the effective `notificationsEnabled` is `false`
**And** the JS Notification polyfill is not injected for that site
**And** the site is not added to the `BGAppRefreshTask` / `WorkManager` periodic refresh set
**And** the site does not enter `_loadedIndices` at startup

#### Scenario: Legacy cookie engine writes nothing for an archive site

**Given** the device has no container support, so `CookieIsolationEngine` is
the live engine
**And** an archive-tier site is loaded with a live session in the shared jar
**When** the user switches sites, triggering
`unloadSiteForDomainSwitch` / `restoreCookiesForSite`, or deletes a site,
triggering `preDeleteCookieCleanup`
**Then** `CookieSecureStorage.saveCookiesForSite` is never called with a
non-empty list for the archive site's `siteId`
**And** the app-tier cookie store has no entry keyed by that `siteId`
**And** an app-tier site loaded at the same time still round-trips its own
cookies normally

#### Scenario: Nested webview from an archive site posts no notifications

**Given** an archive-tier site whose stored `notificationsEnabled` is `true`
**When** it opens an outbound link in an `InAppWebViewScreen`
**Then** the nested `WebViewConfig.notificationsEnabled` is `false`
**And** the `webNotification` JavaScript handler is not registered, so
nothing reaches `NotificationService`

#### Scenario: Settings UI hides overridden controls for archive sites

**Given** the user is editing a site in an archive-tier webspace
**When** the per-site settings sheet renders
**Then** the controls for the fields in the override matrix are absent or disabled
**And** the subtitle for each absent control explains briefly ("not available for archived webspaces")

#### Scenario: A file-import site cannot be moved into an archive

**Given** an app-tier site whose `initUrl` is a file import (`file://`), whose
only HTML copy lives in app-tier `HtmlImportStorage`
**When** the user opens its list menu, and when a move is requested for it
**Then** the "Move to archive" entry is absent from the menu
**And** the move is refused before any passphrase prompt, so no archive is
opened or created and the site stays app-tier
**And** no app-tier HTML blob is orphaned by an archive that neither seals nor
erases it

### Requirement: ARCH-007 — Container lifecycle for archive-tier sites

For archive-tier sites on container-capable platforms, per-site containers SHALL use opaque, key-derived identifiers and SHALL be torn down on archive close. The archive feature is unavailable on platforms without container support.

Every webview that runs as an archive-tier site SHALL bind by that opaque identifier: the site's own webview, and a nested `InAppWebViewScreen` opened from its links, from its URL bar, or routed to it (link-intent-routing LIR-015). The bound container is therefore part of the site's `SitePosture` (`container.containerId`), which the nested chain (`LaunchUrlFunc`, `launchUrl`, `InAppWebViewScreen`) carries whole (NESTED-010). A nested screen that bound `ws-<siteId>` instead would, on Android, where incognito sites still bind a named profile, run in a persistent profile named after the archived site's cleartext id, signed out of the site, and left on disk by the close.

Every operation on an archive-tier site's container (clearing its data, wiping it before a link opens in it, deleting the site) SHALL address the same opaque container its webviews bind. Native containers are named by a `ContainerKey`, which a site's model gives as `containerKey`: its `SiteId` on the app tier, the opaque key on the archive tier; no container operation takes a `SiteId`.

On close, after deleting the archive's opaque containers, `_closeArchive` SHALL also delete `ws-<siteId>` for each of the archive's sites whose id no app-tier site holds, so a path that ever binds one without the opaque id leaves nothing behind. An id an app-tier site also holds (a backup can bring one back) is skipped: that container is the app-tier site's own.

#### Scenario: Opaque container id for archive sites

**Given** an archive site with stored `siteId = S`
**And** the archive is open with key `MK_arch`
**When** the container is created for that site
**Then** the container name is `ws-<X>` where `X = HMAC-SHA256(MK_arch, "container:" + S)` truncated and re-encoded to match the radix-36 / dash / radix-36 shape of an app-tier `siteId`
**And** the radix-36 string lengths fall within the same range as the app-tier siteId distribution

#### Scenario: Container torn down on archive close

**Given** archive A is open and has containers `C_1, C_2, ... C_n`
**When** the archive is closed
**Then** for each `C_i`, `ContainerNative.deleteContainer(C_i)` is called
**And** no on-disk container directory survives the close (best-effort — see Limitations)

#### Scenario: A nested screen of an archive site binds its opaque container

**Given** an open archive holding site S, whose container is `ws-<X>`
**When** the user taps a cross-domain link in S and it opens in a nested screen, on Android
**Then** the nested webview binds `ws-<X>`
**And** no container named `ws-<S>` is created
**And** the nested screen's site info sheet (NAV-011) names `ws-<X>`

#### Scenario: Close sweeps a cleartext-named container

**Given** a container `ws-<S>` exists for archive site S (left by a build before this rule)
**And** no app-tier site has id S
**When** the archive is closed
**Then** `ws-<S>` is deleted with the archive's opaque containers

#### Scenario: Clearing an archive site's data clears its opaque container

**Given** an open archive holding site S, whose container is `ws-<X>`
**When** the user clears S's site data
**Then** `ws-<X>` is cleared
**And** no operation addresses `ws-<S>`

#### Scenario: Close leaves an app-tier site's container alone

**Given** archive A holds site S and an app-tier site also has id S (restored from an old backup)
**When** A is closed
**Then** the app-tier site's container `ws-<S>` is not deleted

#### Scenario: Cookies survive across archive sessions

**Given** the user logs in to site S in archive A and closes the archive
**When** the user reopens archive A in a later session
**Then** the cookies the user obtained during the previous session are present in S's freshly-recreated container
**Because** cookies were flushed to the archive's ciphertext slot on close and rehydrated into the container on open via the existing `cookie_secure_storage` capture-restore API

#### Scenario: Feature unavailable when containers are not supported

**Given** the runtime check `ContainerNative.isSupported() == false`
**When** the user opens the settings screen
**Then** the archive entry point is disabled with a subtitle explaining the platform requirement

#### Scenario: An app-tier site holding an archived id is not the archive's

**Given** an app-tier site a backup brought back under the id of a site sealed in an archive
**When** the archive opens beside it and closes again
**Then** the archive's own site is told apart by its opaque container key, not its id
**And** the close seals and drops only that site, and erases none of the app-tier site's container, back stacks, cookies or proxy password

### Requirement: ARCH-008 — Settings UI entry point

The user-facing entry point for opening an archive SHALL live inside the existing settings-backup / restore section. It SHALL NOT be a separate "Archives" UI surface, and SHALL be visible identically regardless of whether the user has any archives. Creating an archive SHALL require moving a site into it.

#### Scenario: Entry point co-located with restore

**Given** the user opens the settings screen and navigates to settings-backup
**When** they reach the restore section
**Then** they see an "Open archives" action that opens an archive after the user enters its secret

#### Scenario: Passphrase opens an existing archive

**Given** the user enters a passphrase whose derived key matches an archive slot
**When** they confirm
**Then** the archive opens and its webspaces become visible in the switcher

#### Scenario: Passphrase with no match leaves archives unchanged

**Given** the user enters a passphrase that matches no archive slot
**When** they confirm
**Then** the app reports that no archive matches
**And** no archive is created

#### Scenario: Manage open archives

**Given** one or more archives open in the current process
**When** the user opens Backup and archives
**Then** each open archive appears with its sites
**And** each has its own close action
**And** each site can be moved out of its archive
**And** the user can remove an archive while keeping its sites and collections in the regular library
**And** no index of closed archives is persisted

#### Scenario: Interrupted removal resumes on the next open

**Given** an archive removal was interrupted between writing the regular library and clearing its slot
**When** that archive is next opened
**Then** an encrypted transfer marker is compared with the regular library
**And** a transferred site or collection is not added a second time
**And** an item whose regular-library write did not land remains in the archive

#### Scenario: Empty archive is reclaimed

**Given** an open archive with no sites or collections
**When** a move out or an aborted creation leaves it empty
**Then** its slot is replaced with random bytes of the same length
**And** its in-memory key is cleared

#### Scenario: Close-this-archive action visible only on archive sites

**Given** the user opens the long-press / context menu on a webspace
**When** the webspace belongs to an open archive
**Then** the menu includes "Close this archive"
**And** when the webspace belongs to the app-tier, the menu does not include this item

#### Scenario: Close-all-archives action

**Given** the user opens the settings-backup section
**When** at least one archive is open
**Then** a "Close all archives" action is visible
**And** when no archive is open, the action is absent — its absence does not indicate anything about whether archives exist, because the action is purely about state in the running process

### Requirement: ARCH-009 — Background snapshot masking

When at least one archive is open and the app is backgrounded, the visible UI SHALL be masked to the app-tier slice before the OS snapshots the app for the task switcher / recents preview.

#### Scenario: iOS task switcher does not show archive sites

**Given** an archive is open and an archive site is the currently displayed view
**When** `applicationWillResignActive` fires (the app goes `inactive`)
**Then** an opaque mask paints over the whole page
**And** the masked view is what the OS captures for the task switcher preview
**And** the mask holds through `paused` and `hidden`, even if the archive closes meanwhile
**And** on `applicationDidBecomeActive` (`resumed`) the mask goes and the archive's site shows again

#### Scenario: Android recents does not show archive sites

**Given** the same setup on Android
**When** `onPause` fires
**Then** the UI mask runs before the system captures the recents thumbnail

### Requirement: ARCH-010 — Settings export/import never includes archives without explicit opt-in

`SettingsBackupService.createBackup` / `exportToJson` SHALL operate exclusively on the app-tier `_sites.models` and `AppPref` values. Archive-tier state is not included in exports by default. A user-controlled "include open archives" tick on the export dialog MAY add archive blobs to the export file at the user's explicit request; the resulting file's archive section is itself encrypted under each included archive's `MK_arch`.

#### Scenario: Default export excludes archives entirely

**Given** an archive is open with sites
**When** the user exports settings without ticking "include open archives"
**Then** the export JSON contains only app-tier sites, app-tier webspaces, and `AppPref` values
**And** the export bytes are equal to the bytes a user without any archives would produce with identical app-tier state

#### Scenario: Default import targets only app-tier

**Given** the user imports a backup JSON
**When** the import flow runs
**Then** the restored webspaces and sites enter `_sites.models` (app-tier)
**And** no archive is created or opened by the import flow

#### Scenario: Import while an archive is open

**Given** an archive is open with sites materialised in `_sites.models`
**When** the user confirms a settings import
**Then** every open archive is closed and sealed as it stands before the runtime lists are cleared
**And** a close that finds fewer of its rows in the runtime than the archive opened with leaves the sealed state as opened rather than sealing the truncated set

#### Scenario: V1 scope note

**Given** the v1 implementation
**When** the user is on the export dialog
**Then** the "include open archives" tick MAY be absent in v1 — the export remains app-tier-only.
**Note:** v1 ships export/import as app-tier-only; the tick is deferred to a follow-up. The byte-identity invariant in ARCH-001 makes adding the tick later additive, not breaking.

### Requirement: ARCH-011 — An archive with no room left changes nothing

An archive's sealed state SHALL fit its one slot (`kArchiveSlotMaxPayload`). Every path that seals into an archive SHALL check that the state it is about to write fits (`Archive.fits`) before it changes anything, and when it does not fit SHALL leave everything as it was and say so with one neutral message ("An archive is full and was left open as it was. Close some of its tabs or move sites out of it, then try again."):

- **Closing an archive** SHALL leave it open: its sites stay in the lists, its slice stays registered, and its slot keeps the last state that fitted. "Close all archives" closes every other archive and reports the one left open.
- **Moving a site into an archive** SHALL leave the site in the app tier: its tier, container, cookies and tabs untouched.
- **Importing settings while an archive is open** (ARCH-010) SHALL seal the open archives before it applies anything; when one does not fit, nothing of the import is applied.

`Archive.save` refusing a state that does not fit stays as the last line, never the first.

#### Scenario: A full archive stays open

**Given** an open archive whose sites have grown past what its slot holds
**When** the user closes it
**Then** it stays open with every site and tab where it was
**And** its slot still holds the state sealed at the last close or move
**And** after the user closes some of its tabs, closing it seals and closes it

#### Scenario: A site that does not fit is not moved

**Given** an open archive near its slot size and an app-tier site with many tabs
**When** the user moves the site into the archive
**Then** the site stays in the app tier with its cookies and tabs as they were

#### Scenario: An import waits for a full archive

**Given** an open archive that does not fit its slot
**When** the user confirms a settings import
**Then** no app preference, site or collection of the import is applied
**And** the archive stays open

### Requirement: ARCH-012 — Opening an archive restores what it sealed

Closing an archive SHALL seal each of its sites with its tab list (TAB-009), which tab is active, its address and its page title, and opening the archive SHALL bring each site back exactly so. This holds for every site, Always open Home and incognito ones included: an archive is encrypted, and opening one is neither a cold start nor a shortcut launch, so it is not the fresh entry that sends such a site home (AOH-002, TAB-014, INC-008). Moving a site into an archive and back out SHALL leave its tabs as they were. Per-tab back stacks are not sealed (ARCH-006: archive-tier sites write no navigation state), so each tab reloads with no history.

The sealed form is `WebViewModel.toArchiveJson`, read back by `WebViewModel.fromJson(..., isArchiveTier: true)`.

#### Scenario: Close and open bring every site back

**Given** an archive holding a site with a tab tree whose active tab is not the first, an Always open Home site and an incognito site each away from home, a kiosk site and a site with Tabs off
**When** the user closes the archive and opens it again, twice
**Then** each site has the same tabs, the same active tab, address and title as before the first close
**And** no tab was added

#### Scenario: Moving in and out keeps the tree

**Given** an app-tier site with tabs
**When** the user moves it into an archive and back out
**Then** its tabs and active tab are as they were

### Requirement: ARCH-013 — Archive operations run one at a time

Opening, creating and closing an archive, moving a site in or out, exporting
the open archives and restoring sections SHALL run one at a time, and a
prompt SHALL run outside that order. A move found its archive open in the
same turn it moves the site in; one that creates its archive creates it and
moves in one turn after the prompt. A close that ran between a move's steps
would seal a state the move then changes, or leave a site on the archive tier
with its app-tier data erased and no archive to hold it.

#### Scenario: A close lands while a move reads the site's cookies

**Given** an open archive and an app-tier site being moved into it
**When** the archive is closed while the move reads the site's cookies
**Then** the close waits for the move, and seals the moved site with the rest

#### Scenario: Two closes, and an open during a close

**Given** an open archive
**When** it is closed twice at once, or opened again while it closes
**Then** it is sealed once, and the open brings each of its sites back once

Tests: `test/archive_round_trip_test.dart` ("archive operations one at a time").

### Requirement: ARCH-014 — A close takes its sites off the list before it deletes their containers

A close SHALL take the archive's sites off the lists, and so out of the
loaded sites and off the screen, in the page's one commit before it deletes
any of their containers; the commit supersedes an activation in flight. It
SHALL then wait for the frame that unmounts their webviews before deleting
the containers, since a container a mounted webview still binds is not
deleted. An activation the close superseded that made the container of a
site no longer on the list SHALL delete it again. Once the close has run,
none of the archive's sites is loaded, on screen or mounted, and none's
container is on disk (best-effort, see Limitations).

Disposing the sites' webviews first and taking them off the list last left
them loaded across every await of the close: a frame in between built a
disposed site again on the container the close was deleting, and a delete
that ran while a webview still bound the container left it on disk.

#### Scenario: A frame during a close builds no archived site again

**Given** an open archive whose site S is loaded behind the site on screen
**When** the archive is closed and a frame lands while the close waits on
its storage
**Then** the frame mounts no webview for S
**And** S's container is deleted

#### Scenario: A tap in flight on an archived site leaves no container

**Given** a tap opening archived site S waits on the platform
**When** the archive closes before the tap's container call returns
**Then** the tap bails and deletes S's container again

Checks: `activation_archive_containers` with `Inv_Sealed` and the
`closenoframe` mutant (`test/formal_model/checks.dart`); the archive
schedules in `test/activation_schedules_test.dart`.

### Requirement: ARCH-015 — A restored section grants nothing until this device agrees

An archive section a backup restores (`Archive.importSections`) SHALL pass
through the same sanitizer an app-tier import's sites do
(`sanitizeImportedSites`, through `sanitizeImportedArchive`) before it is
written to a slot: a `real` capture grant goes back to `ask`, live location
to off, a remembered protected-content answer and the notification and
background-audio switches are cleared, and every user script is switched off.
The section is a file the user was given, so what it carries is consent from
the exporting device (SEC-041). A local close and reopen does not come this
way, so consent given on this device stays. Site ids stay as they were, so
the section's cookies stay keyed to their sites.

#### Scenario: A backup's archive section asks again

**Given** a backup whose archive section holds a site with a `real` camera grant, live location, notifications on and an enabled user script
**When** the user restores the section and opens the archive
**Then** the site asks for the camera, has location off and notifications off, and runs none of its scripts

### Requirement: ARCH-016 — An archived site joins the lists under an id no listed site holds

An archive open SHALL admit its sites against the ids listed at that moment:
the app tier's and every other open archive's (`Admitted.of`,
`lib/services/archive_ids.dart`). A site whose archived id a listed site
holds SHALL run under a fresh id while its archive is open. Its container key,
cookies, sealed record, collections and app-tier membership SHALL stay under
the archived id, so opening and closing an archive changes nothing it holds.
A site moved into an open archive whose id the archive already seals another
site under SHALL be sealed under a fresh id. A site an archive seals under the
same id as another of its sites, which a build before ARCH-016 could seal by
moving a site in beside its namesake, SHALL get a fresh id to run and be
sealed under, and so a container of its own. No site joins the lists under a
listed site's id (R8, SEC-044): a lookup by id names one site, and a close
takes only the archive's own sites out of the collections. `ArchiveOpened`
takes only admitted sites, and `SiteRuntime.apply` asserts every join.

The fresh id is drawn at random on each open, not derived from the archive's
key. Nothing persists under it, and the close erases what a path that forgot
the archive gate left there. A derived id would be a stable pseudonym of the
archived site: one such leak would link that open to every later one.

#### Scenario: An archive holds an app-tier site's id

**Given** an app-tier site with id `shared`, in a collection, and an archive whose site was sealed under `shared`
**When** the user opens the archive and closes it again
**Then** while open the two sites have different ids, the app-tier site stays in its collection after the close, and the archive seals its site under `shared` with the same container

#### Scenario: The app tier keeps its bytes across the clash

**Given** that app-tier site with a session, a proxy password, a back stack and its collection saved
**When** the archive opens, its site gets a new session and page, the page saves its lists and sweeps orphaned state, and the archive closes and the page saves and sweeps again
**Then** the app tier's preferences, keychain and back stacks are byte-identical to before the open, both while the archive is open and after it closes, and every store's sweep counts `shared` live

### Requirement: ARCH-017 — A settings import replaces the sites in the archives' turn

A settings import SHALL seal every open archive (ARCH-010) and apply what it
imports, up to and including the replace of the sites, in one turn of the
archives' queue (`ArchiveController.closeAllThen`), so no archive opens
between the seal and the replace. An archive open the user starts meanwhile
SHALL wait for that turn and admit its sites (ARCH-016) against the rows the
import leaves. The replace SHALL carry the `ArchivesClosed` that turn makes,
which `SiteRuntime.apply` asserts is still held. An import that fails in the
turn SHALL let go of it with the archives closed and the rows as they were.
Lineage: [BUG-046](../../../docs/bugs/046-archive-admitted-against-stale-rows.md).

#### Scenario: An archive opened while an import applies

**Given** an archive that seals a site under `shared`, and a settings import applying a backup with an app-tier site under `shared`
**When** the user opens the archive before the import's replace lands
**Then** the open waits for the import, the archive keeps its row beside the imported one, and the two sites have different ids

#### Scenario: An import fails in the archives' turn

**Given** an open archive and a settings import
**When** the import fails after sealing the archive and before its replace
**Then** the archive is closed, the rows are as they were, and the next open goes ahead

## Implementation Details

### Crypto primitives

A new dependency, [`cryptography`](https://pub.dev/packages/cryptography), provides Argon2id, HKDF, HMAC-SHA-256, and AES-256-GCM. The package is pure-Dart, has no native FFI, and works on every target platform.

Wrappers live in `lib/services/archive_crypto.dart` and expose only what the archive service needs:

```dart
class ArchiveCrypto {
  static Future<Uint8List> deriveSalt(String passphrase);
  static Future<Uint8List> deriveKey(String passphrase, Uint8List salt);
  static Future<Uint8List> hmacName(Uint8List key, String label);
  static Future<Uint8List> seal(Uint8List key, Uint8List plaintext, Uint8List aad);
  static Future<Uint8List?> open(Uint8List key, Uint8List ciphertext, Uint8List aad);
  static void zeroize(Uint8List key);
}
```

`seal` returns `nonce || ciphertext || tag`; `open` validates the tag and returns null on failure (i.e. wrong key) without throwing — the open routine relies on a null return to discriminate between "this slot is for someone else" and "this slot decrypted, the archive is found".

### Key derivation

`lib/services/archive_key_derivation.dart` is a thin wrapper around `ArchiveCrypto.deriveSalt + deriveKey`. The salt domain string is the constant `"archive-salt-v1"`. Argon2id parameters: memory 64 MiB, time 3 iterations, parallelism 4, output 32 bytes. These constants are not user-configurable.

### Slot pool

`lib/services/archive_storage.dart` owns the K slots in `flutter_secure_storage`. Slot count `K = 16`. Slot size `S = 128 KiB` (covers a typical archive — webspace list, cookies and tab lists for ~50 sites — with comfortable headroom; a change that would not fit is refused before anything moves, ARCH-011). Slot entry names are `ws_slot_00 ... ws_slot_15` — fixed constants.

Initialization on first launch writes `K` slots of `S` random bytes each. The check is idempotent: missing slots are filled; existing ones are not rewritten.

Open flow:
1. Read all K slots.
2. For each slot, attempt `ArchiveCrypto.open(MK, slot_bytes, aad: slot_index_bytes)`.
3. The first slot whose GCM verifies is the archive. Others are silently skipped.
4. If none verify, return "no archive."

Write flow (create or update):
1. If updating: write to the same slot the archive was loaded from.
2. If creating: pick a random slot whose bytes don't decrypt under `MK`, overwrite with the new ciphertext padded to `S`.

### Archive service

`lib/services/archive.dart` is the orchestrator. Public API:

```dart
class Archive {
  Future<OpenArchiveResult> open(String passphrase);
  Future<void> create(String passphrase, {String? initialWebspaceName});
  Future<void> close(ArchiveHandle handle);
  Future<void> save(ArchiveHandle handle);
  List<ArchiveHandle> get openArchives;
}
```

`ArchiveHandle` is an opaque token containing the in-memory `MK_arch` (`Uint8List`), the slot index it was loaded from, and the archive's plaintext state. The handle owns the lifetime of the key: on close, `ArchiveCrypto.zeroize(key)` runs before the handle is discarded.

### Runtime integration

`_WebSpacePageState` gains a separate `List<WebViewModel> _archiveWebViewModels` and `List<Webspace> _archiveWebspaces`. These are parallel to `_sites.models` / `_sites.webspaces` and never merged in persistence or export paths. The UI's switcher concatenates the two for display (app-tier first, archive-tier appended in archive-open order). When an archive closes, only its slice of the archive-tier collections is removed; the app-tier slice is byte-untouched (see ARCH-001).

The archive-tier flag is a single boolean on `WebViewModel` (`isArchiveTier`), defaulted to false and never serialized. It's set when the archive's plaintext is materialized into `WebViewModel` instances on open. The override matrix in ARCH-006 reads this flag in the `effective*` getters that `WebViewModel.sitePosture` resolves every webview's posture through (and in the per-site settings sheet builder) to clamp the per-site fields.

### Container lifecycle

`ContainerIsolationEngine` gains two methods:

- `Future<String> ensureArchiveContainer(WebViewModel site, Uint8List archiveKey)` — computes the opaque container id from `HMAC(archiveKey, "container:" + site.siteId)`, calls `getOrCreateContainer`, returns the id.
- `Future<void> tearDownArchiveContainers(Iterable<String> containerIds)` — calls `deleteContainer` on each.

The opaque id is formatted to match the app-tier siteId shape (radix-36 / dash / radix-36). The formatting helper is shared between the app-tier `_generateSiteId` and the archive opaque-id deriver — both produce strings of the same shape so a directory listing under `<XDG_DATA_HOME>/flutter_inappwebview/<app id>/containers/` shows uniform-looking names.

### Cookie persistence

Archive cookies live in the archive's ciphertext slot, not in the app-tier `secure_cookies` entry. `CookieSecureStorage` gains an archive-aware variant that takes an archive key + slot index and reads/writes the archive's slot contents. The plaintext format inside the slot is the same JSON map shape used by app-tier `secure_cookies`, so the per-site loading code path is the same once the archive is decrypted.

App-tier `CookieSecureStorage` behavior is unchanged.

### Settings UI

The settings-backup section offers "Open archives" and lists archives open in this process with their sites. Entering a secret opens an existing archive; an unmatched secret leaves archives unchanged. A new archive is created only while moving a site into it.

The per-webspace long-press menu adds "Close this archive" when the webspace's home model has `isArchiveTier == true`. The settings-backup section adds "Close all archives" when `Archive.openArchives.isNotEmpty`.

### Background snapshot

`AppLifecycleListener` (already present in the app for the pause-lifecycle work) gains a callback that, on `inactive` / `paused`, switches the IndexedStack to an app-tier index when any archive is open. On `resumed`, the previous archive-tier index is restored from memory.

## Testing

### Active state neutrality

`test/archive_neutrality_test.dart` runs the following with an injected `FakeFlutterSecureStorage` + `MemoryArchiveStorage`:

- Initial SharedPreferences snapshot vs post-archive-cycle snapshot — assert byte-equal.
- `_sites.models` length, `_sites.loaded`, `_sites.selectedWebspaceId` before / after archive ops — assert equal.
- `SettingsBackupService.exportToJson` before / after archive ops with `exportedAt` pinned — assert byte-equal.
- A "feature-not-used" run (no passphrase ever entered) vs a "feature-used" run that opens and closes archives — assert app-tier state files identical.

These tests run in CI and are the regression-prevention spine of ARCH-001.

### Crypto correctness

`test/archive_crypto_test.dart`:

- KDF determinism: same passphrase, repeated derivation, yields the same 32-byte key.
- KDF independence: different passphrases yield independent keys (Hamming distance check on ~hash output).
- AEAD round-trip: `seal` then `open` returns the original plaintext with matching AAD.
- AEAD failure: tampered ciphertext, wrong AAD, or wrong key returns null from `open`.

### Slot pool

`test/archive_storage_test.dart`:

- First-launch initialization writes K slots of S bytes each.
- Trial-decrypt scans all slots and returns the right one.
- Trial-decrypt returns null when no slot matches.
- Create occupies a slot that didn't previously decrypt.
- Re-create with the same passphrase reuses the same slot.

### Lifecycle

`test/archive_test.dart`:

- Open / close cycle leaves `MK_arch` zeroized.
- Multiple archives open concurrently; closing one preserves the other.
- Process-exit simulation drops all archive state.

## Limitations

- **Best-effort deletion.** Flutter `flutter_secure_storage` and underlying OS-level secure stores do not guarantee bit-level erasure of overwritten or deleted entries. The same caveat applies to per-site container directory deletion — the underlying filesystem may retain freed blocks. Documented; not addressable at app layer.
- **A container the process has used.** Android's WebView keeps a profile loaded until the process exits once any webview or cookie call has used it, and refuses to delete it until then; iOS and macOS refuse to delete a data store a webview still holds, which a close waits out (ARCH-014). On Android a close therefore leaves the containers of the archive's sites it opened on disk until the next launch, whose container sweep deletes every container no open site owns (`ContainerIsolationEngine.garbageCollectOrphans`).
- **Memory zeroization is best-effort.** Dart strings are immutable; the passphrase string can't be reliably zero-filled. We keep the passphrase as a `String` only for the brief moment between dialog submit and KDF call, then immediately drop it. The derived `MK_arch` is held in `Uint8List` and zero-filled on close.
- **Live-device forensics is out of scope.** An adversary executing code inside the running app process while an archive is open can read `MK_arch` and the archive's plaintext from memory. There is no software-only mitigation at the app layer.
- **Slot size cap.** An archive holds at most 128 KiB of packed state (cookies, webspace JSON and tab lists). A close, move or import that would exceed it is refused with nothing changed (ARCH-011). v1 does not split archives across slots.
- **Slot collision is bounded, not eliminated.** The slot for a new archive is picked at random among the slots the process does not know to be occupied: open handles plus every slot that decrypted or was written since launch (`_knownOccupied`, memory only, since a persisted occupancy marker would vary with archive count and break ARCH-001). A closed archive under a passphrase that has not been entered since launch is invisible to the scan and still eligible, with probability `unseen / (16 - known)` per create or import; it is lost if picked. Entering each passphrase once after launch removes the risk for that archive.
- **Per-site browser state beyond cookies does not migrate on move-to-archive.** Cookies are captured from the running container and pushed into the new opaque container on next webview build. `localStorage`, `IndexedDB`, `ServiceWorker` registrations, and `HTTP cache` are not — the new container is a fresh slate. Sites that store user preferences (theme, language, layout) in `localStorage` will revert to defaults the first time they're opened from an archive after a move. The move-to-archive snackbar warns the user. Mitigation would require fork-side API to read/write per-container `localStorage`; tracked but out of scope for v1.
- **Dart-side console leakage is closed.** Every `LogService` call in `lib/` that interpolated a URL, host, site JSON, or stack trace is now `LogSensitivity.sensitive` (download / blob errors, share-intent failures, malformed-site-JSON boot warnings, proxy-apply failures), so it lands in the memory-only ring and never reaches disk / `debugPrint` / `adb logcat` / Console.app.
- **Native (fork) console leakage — Android mitigated in release, iOS/macOS low-exposure.** The leaking lines are upstream `flutter_inappwebview` code (re-audited at `v6.2.0-beta.3-privacy-v3`, unchanged):
  - `InAppBrowserManager.java:129` — `Log.d(LOG_TAG, url + " cannot be opened: ...")`
  - `InAppWebViewClient.java:131` — `Log.d(LOG_TAG, "Request '" + url + "' automatically allowed...")`
  - `MyCookieManager.swift:211` (iOS) / `:207` (macOS) — `print("... No HOST found for URL: \(url)")`
  - Container, profile, and Linux per-session managers are clean; WebSpace's own fork patches add no log calls.

  **Android:** the release build now runs R8 in optimize-only mode (`minifyEnabled true` + `-dontshrink -dontobfuscate` + `-assumenosideeffects` for `android.util.Log.d`/`.v` in `android/app/proguard-rules.pro`). This strips those `Log.d` calls — app-side and inherited-upstream alike — from release APKs, so they no longer reach `adb logcat`. Debug builds still emit them. **iOS/macOS:** Swift `print` writes to stdout, which is captured only under an attached Xcode/debug session, not the persistent unified log — so it's effectively invisible on a normally-installed release build. The proper fix for both is still a fork-side redaction; tracked, but the in-release exposure is now low.

## Files

### Created

- `lib/services/archive_crypto.dart` — Argon2id / HKDF / HMAC / AES-GCM wrappers
- `lib/services/archive_key_derivation.dart` — passphrase → `MK_arch` derivation
- `lib/services/archive_storage.dart` — fixed slot pool
- `lib/services/archive.dart` — orchestrator (open / create / close)
- `test/archive_crypto_test.dart`
- `test/archive_storage_test.dart`
- `test/archive_test.dart`
- `test/archive_neutrality_test.dart`
- `openspec/specs/archive/spec.md` — this specification

### Modified

- `pubspec.yaml` — adds `cryptography: ^2.7.0`
- `lib/web_view_model.dart` — `isArchiveTier` flag (runtime-only, never serialized) + override matrix in the `effective*` getters, applied by `sitePosture`
- `lib/services/cookie_secure_storage.dart` — archive-aware variants
- `lib/services/container_isolation_engine.dart` — `ensureArchiveContainer` / `tearDownArchiveContainers`
- `lib/main.dart` — `_archiveWebViewModels` / `_archiveWebspaces` parallel collections, runtime integration, background-snapshot mask
- `lib/screens/settings.dart` — passphrase field in restore dialog, "Close all archives" action
- `CLAUDE.md` — adds the active-state-neutrality invariant and the per-site override audit rule
