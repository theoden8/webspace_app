# Home Screen Shortcut Specification

## Purpose

Allow users to add a site shortcut to the home screen. Tapping the shortcut launches WebSpace and navigates to that site. On Android the system pins the shortcut directly via `ShortcutManagerCompat.requestPinShortcut`. On iOS 16+ and macOS 13+ the system exposes WebSpace sites as App Intents (`OpenSiteIntent`) that the user adds through the Shortcuts app (and pins to the home screen / Dock from there). The iOS and macOS Runner targets keep separate copies of the App Intents + plugin Swift because the App Group id differs (sandboxed macOS requires the team-prefixed form).

## Status

- **Date**: 2026-03-08
- **Status**: In Progress

---

## Problem Statement

Users who frequently access a specific site (e.g., Gmail, Slack) want quick access from their home screen without opening WebSpace and navigating to the site manually.

---

## Requirements

### Requirement: HS-001 - Pin Shortcut to Home Screen

The system SHALL allow users to add a pinned shortcut for the current site to the Android home screen.

#### Scenario: Add shortcut from menu

**Given** the user has a site loaded (e.g., "Gmail")
**When** the user opens the overflow menu and taps "Add to Home Screen"
**Then** the system shows the Android pinned shortcut confirmation dialog
**And** the shortcut appears on the home screen with the site's name and favicon

---

### Requirement: HS-002 - Launch Site via Shortcut

The system SHALL navigate to the correct site when launched via a home screen shortcut.

#### Scenario: Open app via shortcut

**Given** the user has a "Gmail" shortcut on the home screen
**When** the user taps the shortcut
**Then** WebSpace opens
**And** the Gmail site is selected and loaded

#### Scenario: App already running

**Given** WebSpace is already running in the background
**When** the user taps a home screen shortcut
**Then** the app is brought to the foreground
**And** the correct site is selected

#### Scenario: Shortcut tap dismisses overlaying routes

**Given** WebSpace is running with a route pushed over the main page (a nested webview opened by a cross-domain link, or a settings screen)
**When** the user taps a home screen shortcut
**Then** the pushed routes are popped down to the main page
**And** the launched site is visible, not covered by the previous overlay

#### Scenario: Resume after shortcut launch does not re-navigate

**Given** the user launched WebSpace via a home shortcut for site A
**And** the user then switched to site B inside the app
**When** the user backgrounds WebSpace and returns to it (no new shortcut tap)
**Then** site B stays selected
**And** the app does not jump back to site A
(The launch siteId is consumed on first read; subsequent
`AppLifecycleState.resumed` polls return null.)

---

### Requirement: HS-003 - Shortcut Icon

The system SHALL use the icon the drawer shows for the site as the shortcut icon when available (custom icon, then the site's page icon, then the fetched favicon; `displayedSiteIconAsPng`), on a background of its own (HS-018), falling back to the app icon. The favicon is rasterized to a PNG on the Dart side (`exportIconAsPng`) before it crosses to native, because Android's `BitmapFactory` cannot decode SVG; this covers PNG, ICO, and SVG favicons uniformly.

#### Scenario: Site has a raster favicon

**Given** the site has a cached PNG or ICO favicon URL
**When** a shortcut is created
**Then** the favicon is decoded and re-encoded to PNG and used as the shortcut icon

#### Scenario: Site has an SVG favicon

**Given** the site's favicon is an SVG (e.g. claude.ai)
**When** a shortcut is created
**Then** the SVG is rasterized to a PNG and used as the shortcut icon
**And** the shortcut does NOT fall back to the WebSpace app icon

#### Scenario: Favicon cannot be fetched or rasterized

**Given** the site has no resolvable favicon, or fetch/rasterize fails (e.g. proxy fail-closed)
**When** a shortcut is created
**Then** the shortcut icon is the WebSpace app icon

---

### Requirement: HS-004 - Platform Availability

The "Home Shortcut" menu item SHALL be shown on Android where the default launcher takes pinned shortcuts (`ShortcutManagerCompat.isRequestPinShortcutSupported`), on iOS 16+, and on macOS 13+ (the App Intents path is shared between iOS and macOS). On an Android launcher that takes none (Android TV and Google TV), Linux, web, iOS 13/14/15, and macOS 12 or earlier the menu item SHALL be hidden: offering it there could only end in "Couldn't add a home screen shortcut".

#### Scenario: Menu item shown on Android

**Given** the app is running on Android with a launcher that takes pinned shortcuts
**When** the user opens the overflow menu for a site that is not already pinned
**Then** the "Home Shortcut" option is shown

#### Scenario: Menu item hidden where the launcher cannot pin

**Given** the app is running on Android TV, whose launcher takes no pinned shortcuts
**When** the user opens the overflow menu
**Then** the "Home Shortcut" option is not shown

#### Scenario: Menu item shown on iOS 16+ or macOS 13+

**Given** the app is running on iOS 16.0+ or macOS 13.0+
**When** the user opens the overflow menu for any site
**Then** the "Home Shortcut" option is shown

#### Scenario: Menu item hidden on older iOS/macOS

**Given** the app is running on iOS 13/14/15 or macOS 12 or earlier
**When** the user opens the overflow menu
**Then** the "Home Shortcut" option is not shown

#### Scenario: Menu item hidden on Linux

**Given** the app is running on Linux
**When** the user opens the overflow menu
**Then** the "Home Shortcut" option is not shown

---

### Requirement: HS-005 - Hide When Already Pinned (Android only)

Sites in WebSpace are stable, so a home shortcut is a one-time setup per site. On Android, the "Home Shortcut" menu item SHALL be hidden while a pinned tile opens the current site, and SHALL reappear once none does: the user removed the tile from the launcher, or pointed it at another site (HS-017). On iOS this scenario does not apply: iOS does not expose an API to query whether an App Shortcut tile is currently on the home screen, so the menu item stays available on iOS regardless of pin state.

#### Scenario: Android — site already has a pinned shortcut

**Given** the user previously pinned a shortcut for the current site on Android
**When** the user opens the overflow menu
**Then** the "Home Shortcut" option is not shown for that site

#### Scenario: Android — shortcut removed from launcher

**Given** the user removed a previously pinned shortcut from their home screen
**When** the user backgrounds and re-foregrounds the app, then opens the overflow menu for that site
**Then** the "Home Shortcut" option is shown again

#### Scenario: iOS — pin state is not detected

**Given** the user has already added a shortcut for the current site to the iOS home screen
**When** the user opens the overflow menu
**Then** the "Home Shortcut" option is still shown (iOS cannot detect prior pinning)

The Android pinned tiles are queried via `ShortcutManagerCompat.getShortcuts(FLAG_MATCH_PINNED)`, keeping only enabled shortcuts (a disabled tile opens nothing, so it does not count as pinned; see HS-015), each with the site its launch intent names (HS-017), exposed through the platform channel as `getPinnedShortcuts`. The cached map is refreshed at launch once the restored sites are on the page and on `AppLifecycleState.resumed`, which covers both the in-app pin flow (the launcher's pin dialog backgrounds the app) and out-of-app removal. On iOS the same channel method returns an empty list.

A tile opens a site by the rule a tap resolves with (`ShortcutPinState.tilesReaching`, through `StartupRestoreEngine.resolveLaunch`): the site its intent names, or, for a tile an earlier version rebound by a remap (HS-011), the remap's target. The item is hidden for every site some tile opens, so the user is not offered a second, redundant tile.

#### Scenario: Android — a site a tile was pointed at hides the menu

**Given** a pinned tile was pointed at a site (HS-011, HS-013 Reassign, HS-017), or created one (HS-011)
**When** the user opens the overflow menu for that site
**Then** the "Home Shortcut" option is not shown (the existing tile already reaches it)

---

### Requirement: HS-008 - iOS App Intent for Site Launching

The system SHALL expose an App Intent named "Open Site" (on iOS 16+ and macOS 13+) that opens WebSpace and navigates to a chosen site. The intent SHALL conform to `OpenIntent` so the system brings WebSpace to the foreground when the intent runs. The intent's site parameter SHALL be backed by a dynamic `AppEntity` query that returns the user's actual WebSpace sites.

Available on iOS 16+ / macOS 13+. On older OS versions the intent type is compiled (guarded by `@available`) but never registered; the menu item is hidden per HS-004.

#### Scenario: User adds the Open Site shortcut in Shortcuts.app

**Given** the user has WebSpace installed on iOS 16 or later
**When** the user opens the Shortcuts app and adds the "Open Site" action from WebSpace
**Then** the action shows a "Site" parameter whose picker lists every site currently in WebSpace by name

#### Scenario: Every site appears as a discoverable App Shortcut

**Given** the user has multiple sites in WebSpace on iOS 16 or later
**When** the user opens the Shortcuts app and views the WebSpace section
**Then** every site materializes as its own "Open <site name> in WebSpace" entry (subject to the iOS-imposed App Shortcuts cap)
**And** the entries are not collapsed to a single placeholder (e.g. "Open %@ in WebSpace") regardless of how many sites are synced

#### Scenario: Shortcut launches WebSpace to the chosen site

**Given** the user has added a Shortcut wired to `OpenSiteIntent` with a specific site selected
**When** the user taps the Shortcut tile on their home screen
**Then** WebSpace launches (or comes to the foreground)
**And** the chosen site is selected and loaded
**And** the site opens where it was left, or at its `initUrl` with Always open Home on (HS-006)

#### Scenario: Cold launch via Shortcut

**Given** WebSpace is not running
**When** the user taps a Shortcut wired to `OpenSiteIntent` from the home screen
**Then** the app cold-launches
**And** `StartupController.restore` reads the pending siteId via `ShortcutService.getLaunchSiteId()`
**And** the chosen site is the initial active index

#### Scenario: Warm launch via Shortcut

**Given** WebSpace is already running in the background
**When** the user taps a Shortcut wired to `OpenSiteIntent`
**Then** the app comes to the foreground
**And** the pending siteId is read on the resume lifecycle event, or, when iOS runs `OpenSiteIntent.perform()` after that read, as soon as the plugin says the launch is pending (`launchPending`), once the resume sequence has run
**And** the chosen site becomes active

#### Scenario: The shortcut is stored before the app comes forward

**Given** WebSpace is in the background on iOS with site B on screen
**When** the user taps site A's Shortcut
**Then** `OpenSiteIntent` runs without opening the app (`openAppWhenRun` false), stores A's launch in the App Group, and then opens the app (`ShowWebSpaceIntent`)
**And** as the launch is stored, while the app is still in the background, a native view covers the window and iOS is asked to retake its snapshot (`requestSceneSessionRefresh`), so the picture iOS animates the app in with is not B
**And** a scene that enters the foreground with a launch pending and no cover up raises one then
**And** the native view is lifted once a frame is drawn after the app's own cover is up (`launchCovered`), or 1.5 s after the scene comes forward
**And** on macOS the intent runs the same way, with no native cover

---

### Requirement: HS-009 - Site List Synced to App Group

The system SHALL keep the App Intents site picker in sync with the user's actual WebSpace sites. Whenever the persisted site list changes (`_persistSites`) and once per launch after `StartupController.restore` finishes loading models, the system SHALL write the current `[{id, name}]` list to the shared App Group `UserDefaults` (suite `group.org.codeberg.theoden8.webspace` on iOS; the team-prefixed `<TEAMID>.group.org.codeberg.theoden8.webspace` on sandboxed macOS) under key `shortcut_sites`, and SHALL invalidate the App Shortcuts parameter cache via `AppShortcutsProvider.updateAppShortcutParameters()` so the Shortcuts app re-queries the entity provider. The per-launch sync guards against iOS materializing the per-site App Shortcuts against an empty/stale App Group (e.g. on first launch after install, before any save has run), which can otherwise surface a single stale entry whose bound target no longer matches its displayed title.

#### Scenario: Site added

**Given** WebSpace is running on iOS 16+
**When** the user creates a new site
**Then** the new site appears in the App Intents picker the next time Shortcuts.app queries

#### Scenario: Site renamed

**Given** a site exists in WebSpace
**When** the user renames it
**Then** the new name is reflected in the App Intents picker after the next save

#### Scenario: Site deleted

**Given** a site is referenced by an existing user-created Shortcut
**When** the user deletes the site in WebSpace
**Then** the deleted site no longer appears in the App Intents picker (`suggestedEntities` is live-only)
**And** invoking the orphaned Shortcut still launches WebSpace and routes the id by domain, because `entities(for:)` resolves it from the tombstone list (HS-011 / HS-014)

#### Scenario: App Group unavailable

**Given** `UserDefaults(suiteName:)` returns nil (entitlement missing)
**When** `syncSites` is invoked
**Then** the method completes without crashing
**And** logs a warning

---

### Requirement: HS-010 - "Add to Home Screen" Dialog (iOS/macOS)

On iOS and macOS, tapping the "Home Shortcut" menu item SHALL show an instructional dialog explaining that the OS surfaces WebSpace sites through the Shortcuts app. The dialog copy SHALL match the platform (iOS: "Add to Home Screen" from the share menu; macOS: add to the Dock / run from the menu bar). The system SHALL NOT attempt to pin a shortcut programmatically (neither OS has such a public API).

The dialog's primary affordance differs per platform:

- **iOS 16+** — the dialog embeds the AppIntents `ShortcutsUIButton` (via a platform view, `ShortcutsLinkNativeView`), the only public API that opens **WebSpace's own App Shortcuts page** rather than the Shortcuts app's main view. The bare `shortcuts://` scheme cannot reach that page, and the per-app deep links (`shortcuts://app-shortcut-*?bundleID=`) are undocumented, so they MUST NOT be used.
- **macOS 13+** — `ShortcutsUIButton`/`ShortcutsLink` do not exist on macOS, so the dialog keeps a plain "Open Shortcuts" button that opens `shortcuts://` (the Shortcuts app's main view) via `NSWorkspace.shared.open`.

#### Scenario: Dialog content

**Given** the user is on iOS 16+ or macOS 13+
**When** the user taps "Home Shortcut" in the overflow menu
**Then** an `AlertDialog` is shown explaining the flow ("find the Open Site action under WebSpace, pick this site, then add it")
**And** on iOS the dialog shows the native Shortcuts button and a "Cancel" button
**And** on macOS the dialog has an "Open Shortcuts" primary button and a "Cancel" button

#### Scenario: iOS — user taps the Shortcuts button

**Given** the iOS instructional dialog is shown
**When** the user taps the embedded `ShortcutsUIButton`
**Then** Shortcuts.app opens on WebSpace's App Shortcuts page (listing the per-site "Open ... in WebSpace" entries)
**And** the dialog dismisses (the button's tap is mirrored to Dart over the `org.codeberg.theoden8.webspace/shortcuts-link_<viewId>` channel)

#### Scenario: macOS — user confirms

**Given** the macOS instructional dialog is shown
**When** the user taps "Open Shortcuts"
**Then** the system opens the URL `shortcuts://` via `NSWorkspace.shared.open`
**And** the Shortcuts.app launches

#### Scenario: User cancels

**Given** the instructional dialog is shown
**When** the user taps "Cancel"
**Then** the dialog dismisses
**And** Shortcuts.app is not opened

---

### Requirement: HS-007 - Shortcut Tap Propagates To Flagged Siblings

The system SHALL reset `currentUrl` to `initUrl` for every flagged
sibling of the launched site when an Android home-shortcut is tapped.
A site is "flagged" if `alwaysOpenHome = true` or `incognito = true`.
A "sibling" is any site that shares at least one named webspace with
the launched site. The full cold/warm, "All"-webspace, and scenario
detail lives in [always-open-home/AOH-004](../always-open-home/spec.md).

This requirement layers on top of HS-006: HS-006 governs the launched
site itself; HS-007 governs the propagation to siblings in any webspace
containing the launched site.

#### Scenario: Sibling resets cross-reference

**Given** the user has set `alwaysOpenHome = true` for site B in webspace W and the app is running
**When** the user warm-taps the home shortcut for site A in webspace W
**Then** B's `currentUrl` resets to its `initUrl` per [AOH-004](../always-open-home/spec.md)
**And** B's webview is disposed so the next paint reloads at home

---

### Requirement: HS-011 - Domain Fallback For Orphaned Shortcuts (Android + iOS/macOS)

A home shortcut identifies its site by the random `siteId`. When that `siteId` no longer maps to any site — the user deleted the site and created a new one for the same address — the tap would otherwise fail (Android falls back to the home screen; iOS shows "no longer available"). The system SHALL recover by resolving the launch against the current site list with a base-domain fallback, in order:

1. **Direct match** — the `siteId` maps to a current site. Open it (HS-002), no prompt.
2. **Remembered rebind** — a prior user choice mapped this `siteId` to a live site. Open it, no prompt.
3. **Domain match** — a url is known for this `siteId` and a current site shares its base domain. The system SHALL prompt the user to open that site; on confirm it SHALL keep the choice, so later taps resolve via step 1 or 2.
4. **Offer to create** — a url is known but no current site matches. The system SHALL prompt the user to create a new site for that url; on confirm it SHALL create the site, open it, and keep the choice.

A choice is kept where the tile allows it. On **Android** the tapped tile is rewritten to open the chosen site (HS-017), so its next tap is a direct match; on **iOS/macOS**, where the app cannot rewrite a Shortcuts tile, a rebind from the stale `siteId` to the chosen site is remembered (step 2).

With no url known for the id, the system falls back to the home screen (legacy HS-002 behavior).

The resolution engine (`StartupRestoreEngine.resolveLaunch`) is platform-agnostic; the two platforms differ only in **where the url comes from**:

- **Android** — the launch intent names a `siteId` and the tile's own id but no url, so a persisted `siteId -> url` ledger supplies the url (recorded for the sites pinned tiles name, pruned to the pinned/current set; see HS-012).
- **iOS / macOS** — the launch can't be intercepted for a deleted entity unless the entity still resolves, so a deleted site is kept in a bounded **tombstone** list that `SiteEntityQuery.entities(for:)` resolves (while the picker stays live-only, HS-009). The resolved `SiteEntity` carries the url, which `OpenSiteIntent.perform()` writes into the launch payload (see HS-014). The choice for a no-match tap (reroute to an existing site or create one) is made when the handle is tapped, not at delete time, since neither OS can enumerate or disable home-screen tiles.

The ledger, tombstone list, and remembered-rebind map are machine state derived from shortcut activity: all are persisted in `SharedPreferences` (`shortcutUrlLedger`, `shortcutTombstones`, `shortcutSiteRemap`), are NOT part of settings export/import, and are bounded/pruned (HS-012, HS-014). A rebind whose resolved target is later deleted is dropped at startup. Android writes no new rebind (it rewrites the tile instead) and still reads the ones an earlier version wrote.

#### Scenario: Pinned site deleted and recreated under a new id

**Given** the user pinned a shortcut for a site at `https://www.example.com`, then deleted that site and created a new one for the same address (a new random `siteId`)
**When** the user taps the original shortcut
**Then** the app prompts "Open <matching site>?" because the ledger url's base domain matches the recreated site
**And** on confirm the matching site is selected
**And** a subsequent tap of the same shortcut opens it directly with no prompt

#### Scenario: Pinned site was deleted, no replacement

**Given** the user deleted the site a shortcut pointed to and has no other site on that domain
**When** the user taps the shortcut
**Then** the app prompts "Create a new site for <url>?" using the ledger url
**And** on confirm a new site rooted at that url is created, selected, and remembered for that shortcut

#### Scenario: Deleting a site leaves its shortcut tappable

**Given** the user pinned a shortcut for a site and then deleted that site
**When** the user taps the pinned shortcut
**Then** the launcher launches WebSpace (it MUST NOT show "shortcut isn't available")
**And** the app routes the orphaned id through the ledger per this requirement
(`removeShortcut` removes only any dynamic copy and never disables the pinned tile)

#### Scenario: User declines the prompt

**Given** an orphaned shortcut's confirm/create prompt is shown
**When** the user taps Cancel
**Then** no site is opened or created, no tile is rewritten and no rebind is remembered
**And** a later tap shows the prompt again

#### Scenario: Orphaned id with no ledger url

**Given** a tapped shortcut whose `siteId` maps to no site and for which the ledger holds no url
**When** the app resolves the launch
**Then** it launches on the home screen with no site activated (HS-002)

---

### Requirement: HS-012 - Shortcut URL Ledger Maintenance (Android)

The system SHALL maintain the HS-011 `siteId -> url` ledger against the launcher's actual pinned set, so it carries exactly the entries needed to route orphaned shortcuts and no stale cruft. On pin, at launch once the restored sites are on the page (the pin read takes the restore's proof that they are, `Reached<SitesOnPage>`), and on every `AppLifecycleState.resumed` once the launch has ended (the same cadence as the HS-005 pinned-set refresh), the system SHALL:

- record `siteId -> initUrl` for every site a pinned tile names that still exists, so a later deletion leaves a routable trail; and
- drop any ledger entry whose `siteId` is neither a current site nor in the pinned set (unreachable: the site is gone and no launcher tile points at it).

The reconcile logic is a pure function exercised in [test/startup_restore_engine_test.dart](../../../test/startup_restore_engine_test.dart).

#### Scenario: Pinning records the url

**Given** the user pins a shortcut for a site at `https://www.example.com`
**When** the pin completes
**Then** the ledger holds that site's `siteId -> https://www.example.com`

#### Scenario: The launch reconciles against the restored sites

**Given** a ledger entry for a live site whose launcher tile was removed
**When** the app launches
**Then** the reconcile runs only once the restored sites are on the page, so the entry is kept for the live site rather than dropped as a deleted one
**And** a resume that lands before the launched site is up reconciles only after it

#### Scenario: Removing the launcher tile prunes the entry

**Given** a ledger entry exists for a site that has since been deleted and whose launcher tile the user has now removed
**When** the app next reconciles on resume
**Then** the entry is dropped (neither current nor pinned)

---

### Requirement: HS-013 - Delete-Time Shortcut Prompt (Android)

When the user deletes a site that is reachable by one or more pinned tiles, the system SHALL prompt for the fate of those now-orphaned tiles, since Android cannot remove a pinned tile programmatically. A tile "reaches" the deleted site if a tap on it opened that site (HS-005: its intent names it, or a remap an earlier version wrote resolves it there) — computed via `ShortcutPinState.tilesReaching` against a **fresh** `getPinnedShortcuts()` query (not the cached map, which lags pins made this session). The prompt offers three choices, applied to every reaching tile:

- **Keep** — leave the tile(s) enabled; a tap re-routes via HS-011 (open a domain match or offer to create). This is also the outcome if the prompt is dismissed.
- **Reassign** — pick another existing site; the system rewrites each reaching tile to open it (HS-017), so a tap opens the chosen site directly.
- **Disable** — disable each reaching tile (it greys out and the launcher rejects the tap until the user removes it from the home screen) and drop the ledger and rebind entries no remaining tile needs.

The prompt appears only on **Android**, and only when at least one pinned tile reaches the deleted site (detectable via `getPinnedShortcuts`); deleting a site no tile reaches is unaffected. The prompt is Android-only because only Android can enumerate tiles (to know one exists) and disable them (so the choice has a system-UI effect). On platforms with no tile-introspection or disable API (**iOS**; macOS and Linux if/when they gain a shortcut path), a delete-time prompt would fire blindly on every deletion, so the site is tombstoned silently (HS-014) and the choice is deferred to the only moment a handle reveals itself — when it is tapped (HS-011 step 3): a tap with no live/remap/domain match offers to reroute the handle to an existing site or create a new one, and the choice is remembered as a remap.

#### Scenario: iOS records a tombstone silently on delete

**Given** the user deletes a non-archive site on iOS
**When** the deletion completes
**Then** no prompt is shown
**And** a tombstone is recorded so a Shortcut bound to the site stays resolvable and routes when tapped

#### Scenario: Tapping a handle with no match offers reroute or create

**Given** a tapped Shortcut handle resolves to no live site, remap, or domain match
**When** the launch is handled
**Then** the user is offered to reroute the handle to an existing site or create a new one
**And** the choice is remembered as a remap so the next tap resolves directly

#### Scenario: Deleting a site a tile was rebound to still prompts

**Given** a tile pinned for another site was pointed at site B (HS-011, HS-017), and no tile was pinned for B itself
**When** the user deletes B
**Then** the prompt still appears (the rebound tile reaches B)
**And** the chosen action applies to that tile, not to B's own (absent) shortcut

#### Scenario: Deleting a shortcutted site offers keep / reassign / disable

**Given** the user deletes a site that has a pinned home shortcut
**When** the deletion completes
**Then** the system prompts with Keep, Reassign, and Disable

#### Scenario: Reassign points the tile at another site

**Given** the delete-time prompt is shown
**When** the user chooses Reassign and picks another site
**Then** each reaching tile is rewritten to open the chosen site
**And** a later tap of the tile opens the chosen site with no prompt
**And** the tile shows the chosen site's name and icon (HS-016)

#### Scenario: Disable greys out the tile

**Given** the delete-time prompt is shown
**When** the user chooses Disable
**Then** the pinned shortcut is disabled
**And** the deleted id's ledger and rebind entries are dropped

#### Scenario: Deleting a site with no shortcut shows no prompt

**Given** the user deletes a site that has no pinned shortcut
**When** the deletion completes
**Then** no shortcut prompt is shown

---

### Requirement: HS-014 - Shortcut Resolution and Tombstones (iOS/macOS)

iOS/macOS cannot enumerate or remove home-screen Shortcut tiles, and they mark a tile "no longer available" whenever `SiteEntityQuery.entities(for:)` returns nothing for its bound id. To keep every WebSpace shortcut tappable, `entities(for:)` SHALL resolve **every** requested id: from the live list, then the tombstone list, and otherwise to a **placeholder** `SiteEntity(id:, name: "Removed WebSpace site", url: nil)`. `suggestedEntities()` SHALL stay **live only** (the picker and materialized App Shortcuts stay clean — HS-009). The system SHALL also:

- on deletion of any non-archive site, append `{siteId, label, url}` to a bounded tombstone list (deduped by siteId, capped — oldest evicted), persist it (`shortcutTombstones`), and re-sync the App Group (live list under `shortcut_sites`, tombstones under `shortcut_tombstones`);
- have `OpenSiteIntent.perform()` write the resolved entity's url to the App Group (`pending_shortcut_url`) so the Dart side can route by domain when a url is known.

A tap is then resolved on the Dart side (HS-011): a tombstone-resolved tile carries its url and routes by domain (open a match / offer reroute or create); a placeholder-resolved tile (no url — typically a shortcut bound to a site deleted before tombstones existed) opens WebSpace and offers to reroute the handle to an existing site. The placeholder is the only mechanism that covers shortcuts for sites deleted before tombstoning existed, since their siteIds were never recorded and iOS/macOS expose no API to enumerate or delete the tiles.

Because the OS gives no way to know whether a tile exists, the system tombstones every qualifying deletion rather than only shortcutted ones; the cap bounds growth. Archive-tier sites are never tombstoned (ARCH-006).

#### Scenario: Deleted-site Shortcut (tombstoned) still launches and routes

**Given** the user added a home Shortcut for a site, then deleted that site
**When** the user taps the Shortcut
**Then** the bound `SiteEntity` resolves from the tombstone list (it is NOT in the picker)
**And** WebSpace launches and routes the orphaned id by domain per HS-011 (open a match or offer to reroute/create)

#### Scenario: Shortcut for a pre-tombstone deletion stays tappable

**Given** a Shortcut bound to a site that was deleted before any tombstone was recorded for it
**When** the user views or taps the Shortcut
**Then** it does NOT read "no longer available" (the id resolves to a placeholder)
**And** tapping it opens WebSpace and offers to reroute the handle to an existing site

#### Scenario: Tombstoned site stays out of the picker but still runs

**Given** a site has been deleted and tombstoned
**When** the user opens the "Open Site" action in Shortcuts.app
**Then** the deleted site does NOT appear in the picker (`suggestedEntities` is live-only)
**And** an existing Shortcut already bound to it still runs (resolved via `entities(for:)`)

#### Scenario: Tombstone list is bounded

**Given** the user deletes more sites than the tombstone cap
**When** each deletion is recorded
**Then** the oldest tombstones are evicted so the list never exceeds the cap

---

### Requirement: HS-015 - A Disabled Tile Never Blocks Pinning (Android)

A pinned tile can exist in a disabled state:

- **Device restore.** Android backs up pinned tiles and restores them with the launcher layout. When it cannot vouch for the reinstalled app (signature mismatch, lower version, backup not allowed) it restores the tile disabled and hides it from the app's own `getShortcuts`. Settings import keeps each site's `siteId`, so the restored tile names the imported site.
- **Disable** from the delete prompt (HS-013) or the shortcuts list (HS-017).

`ShortcutManager.requestPinShortcut` throws `IllegalArgumentException` ("already exists but disabled") for an id that exists disabled. The system SHALL therefore pin every tile under a fresh shortcut id (HS-017), never one derived from the site, so a new pin cannot meet a disabled copy under its id. A disabled tile does not count as pinned (HS-005), so the menu offers a new tile for its site; the disabled one stays greyed out until the user removes it from the home screen. If the pin fails, the system SHALL say so rather than fail silently.

#### Scenario: Tile restored disabled after a device backup

**Given** the user restored the phone from a backup and the launcher brought back the site's tile greyed out
**And** the user imported a settings backup, so the site has the `siteId` the tile names
**When** the user opens the overflow menu for that site
**Then** "Home Shortcut" is shown (a disabled tile does not count as pinned)
**And** tapping it requests a new tile, under an id of its own

#### Scenario: Tile disabled, site re-imported

**Given** the user disabled a site's tile (HS-013, HS-017)
**And** later imported a backup that restores the site with the same `siteId`
**When** the user taps "Home Shortcut" for the site
**Then** a new tile is requested; the pin does not fail on the disabled one

#### Scenario: Pin refused

**Given** the launcher does not support pinned shortcuts, or the pin request throws
**When** the user taps "Home Shortcut"
**Then** a message says the shortcut could not be added

---

### Requirement: HS-016 - A Pinned Tile Follows Its Site (Android)

A pinned tile SHALL show the name and icon of the site a tap on it opens (the site its intent names, else the site a remap an earlier version wrote resolves it to, by the rule HS-011 applies), so a rename or a new icon reaches the home screen without pinning again. The same rewrite carries the site the tile opens (HS-017), so a tile an earlier version rebound by a remap is rewritten to name its site. Some launchers cannot edit a pinned shortcut at all, so the app is the only place to change it.

The icon is the one the drawer shows when it is known without a fetch: the custom icon (EDIT-008), else the page icon the site's webview reported (ICON-009). While neither exists the tile keeps the icon it has: a tile is never rewritten with the app icon, or with a favicon fetched for the purpose, by this sync.

The tiles are rewritten through `ShortcutManagerCompat.updateShortcuts`, the documented way to change a pinned shortcut, from the same sync that keeps the iOS picker current (`ShortcutController.syncSites`, run on every save and once the sites load at startup), when the pinned set changes, when a tile is rebound, and when a site's page icon changes. What each tile was last given is held in memory, so the first sync of a launch rewrites every tile once; that also brings a tile pinned by an earlier version up to date. A write the launcher refuses or rate-limits is retried on the next sync. A tile that opens no site (HS-011 routes it) or an archive-tier site (ARCH-006) is left as it is. iOS and macOS are out of scope: Shortcuts.app owns a tile's home-screen icon, and HS-009 already carries renames.

#### Scenario: Renaming a site renames its tile

**Given** a site with a pinned shortcut
**When** the user renames the site in the edit dialog and saves
**Then** the tile's label becomes the new name
**And** the tile keeps its icon

#### Scenario: A new custom icon reaches the tile

**Given** a site with a pinned shortcut
**When** the user picks a custom icon for the site and saves
**Then** the tile shows the custom icon

#### Scenario: Removing the custom icon

**Given** a site with a pinned shortcut and a custom icon
**When** the user resets the icon and saves
**Then** the tile shows the site's page icon once the site has reported one
**And** until then it keeps the icon it had

#### Scenario: A tile pinned by an earlier version

**Given** a tile pinned before this requirement, since when the site was renamed
**When** the app launches
**Then** the tile's label becomes the site's current name

#### Scenario: A rebound tile shows the site it opens

**Given** a tile the user pointed at another site (HS-011, HS-013 Reassign, HS-017)
**Then** the tile shows that site's name and icon

---

### Requirement: HS-017 - Shortcut Ids and the Shortcuts List (Android)

Each pinned Android tile SHALL carry an id of its own (`ShortcutId`, `tile_<time>-<random>`), minted when it is pinned and never derived from a site. Its launch intent names the site it opens (`siteId`) and the tile's id (`shortcutId`), and a tap reports both. The app points a tile at another site by rewriting its intent through `updateShortcuts`, with that site's name and icon (HS-016), so the launcher holds which site each tile opens and the app reads it back through `getPinnedShortcuts`. A tile pinned before shortcut ids keeps the id `site_<siteId>` it was pinned under; a tap on one reports that id, so it is rewritten like any other.

App Settings > Behaviour SHALL list the enabled pinned tiles under "Home screen shortcuts", the row's subtitle counting them. The row SHALL be absent while no tile is pinned, as on a TV whose launcher takes none (HS-004): there is nothing to manage, and a tile is pinned from a site's menu. Each entry shows the site the tile opens, or "Deleted site" when none, with the address it last opened. Tapping an entry picks another site (the one it opens is not offered) and rewrites the tile; Disable asks first, then disables the tile as HS-013's Disable does. The app cannot re-enable a tile it disabled, and the confirmation says so. The row is absent where no platform lists its tiles (everywhere but Android). iOS and macOS keep the HS-011 remap: the app cannot rewrite a Shortcuts tile.

#### Scenario: Pointing a tile at another site

**Given** a pinned tile opening site A
**When** the user opens App Settings > Behaviour > Home screen shortcuts, taps the tile and picks site B
**Then** a tap on the tile opens B from then on, with no prompt
**And** the tile shows B's name and icon (HS-016)
**And** A's menu offers "Home Shortcut" again, and B's does not (HS-005)

#### Scenario: A tile whose site is gone

**Given** a tile kept when its site was deleted (HS-013 Keep)
**When** the user opens the shortcuts list
**Then** the tile is listed as "Deleted site" with the address it last opened
**And** tapping it points it at a site the user picks

#### Scenario: Disabling a tile from the list

**Given** the shortcuts list shows a tile
**When** the user taps Disable and confirms
**Then** the tile is disabled and leaves the list
**And** the ledger and rebind entries no remaining tile needs are dropped
**When** the user cancels instead
**Then** nothing changes

#### Scenario: A tile pinned by an earlier version

**Given** a tile pinned as `site_<siteId>` before shortcut ids existed
**Then** it is listed and can be pointed at another site like any other

---

### Requirement: HS-018 - A Tile Carries Its Own Background (Android)

A pinned tile's icon SHALL carry a background of its own, so the launcher adds none. A site icon is often a single-colour logo on transparency, drawn for the page's colour scheme: GitHub's dark-mode logo is white. Sent as a plain bitmap, Launcher3 wraps it on a white background (`BaseIconFactory`'s `DEFAULT_WRAPPER_BACKGROUND`), whatever the system or app theme, and a white logo vanishes into it. The drawer gets this right only because the same theme picks both the logo and the drawer's background, and nothing ties a launcher to either.

The tile is the site icon HS-003 and HS-016 choose, centred on an opaque plate and sent as an adaptive bitmap (`IconCompat.createWithAdaptiveBitmap`) of 108dp, with the icon inside the 66dp circle no launcher mask cuts into. The plate is white, the launcher's own, unless the icon is lost on white: fewer than a tenth of its visible pixels stand out from white (#E6E6E6 or darker). Then it is dark. So only an icon the launcher's white wrap hid changes; a pale brand colour (Hugging Face's yellow, CoinGecko's green) keeps the white it showed on. The plate depends on the icon alone, never on a theme: a tile is written once and outlives every theme change after it. Every icon reaches the launcher through `ShortcutService.tileArguments`, which builds the tile off the UI thread (`launcherTileIcon`); tile writes keep their call order.

#### Scenario: A white logo on transparency

**Given** a site whose page icon is a white logo on transparency (GitHub in dark mode)
**When** a shortcut is pinned, or its tile is rewritten (HS-016)
**Then** the tile shows the logo on a dark plate

#### Scenario: A dark logo on transparency

**Given** a site whose page icon is a dark logo on transparency (GitHub in light mode)
**When** a shortcut is pinned
**Then** the tile shows the logo on a light plate

#### Scenario: A coloured icon

**Given** a site whose icon is a coloured disc with a white glyph inside (Discord), or a pale one (Hugging Face)
**When** a shortcut is pinned
**Then** the tile shows it on a light plate, as the launcher's own wrap did

---

### Requirement: HS-006 - A Shortcut Opens The Site Where It Was Left

A pinned shortcut SHALL open the targeted site where it was left: a site with tabs on the tab it was on (TAB-014), a site without tabs at its last `currentUrl`. Only Always open Home SHALL send it home (AOH-004; incognito implies it, AOH-005): a site without tabs then loads at its `initUrl`, and a site with tabs lands on a tab at home (TAB-014). A site whose URL gathers state it should not keep, such as a map or search site that encodes coordinates or a query in the URL (issue #298), keeps it out of the next launch by turning Always open Home on.

The rule is the same for a cold launch (including after the app was killed) and a warm tap. A warm tap the app sees while the cold launch is still restoring is handled once the launched site is up, so the cold launch's own activation cannot undo it. A warm tap of a site without Always open Home keeps the live session, matching HS-002's "App already running" scenario.

#### Scenario: A cold launch opens where the site was left

**Given** site A's `initUrl` is `https://www.google.com/maps` and Always open Home is off
**And** the previous session ended with A at `https://www.google.com/maps/@40.7,-74.0,15z`
**And** the user has force-killed the app
**When** the user taps A's home shortcut
**Then** the app starts up
**And** A opens at `https://www.google.com/maps/@40.7,-74.0,15z`, on the tab it was on when A has tabs
**And** the webspace list is never shown on the way: a launch is covered by a plain surface until it has read the shortcut, lifted at once when no site is named and once A's activation ends otherwise (at most `Motion.launchHold` after the cover is first drawn)

#### Scenario: Always open Home sends it home

**Given** the same site A with Always open Home on
**When** the user taps A's home shortcut after the app was killed
**Then** A opens at `https://www.google.com/maps`: in place when A has no tabs, on a tab at home when it has tabs (TAB-014)

#### Scenario: Warm tap leaves running session intact

**Given** the app is already running
**And** site A's webview has navigated to `https://www.google.com/maps/@40.7,-74.0,15z`
**When** the user taps A's home shortcut from the launcher
**Then** the app comes to the foreground
**And** A is selected
**And** A's webview is at `https://www.google.com/maps/@40.7,-74.0,15z` (no reset)

#### Scenario: A warm tap does not show the site the app was left on

**Given** the app is running, left in the background with site B (GitHub) on screen
**When** the user taps site A's (DDG) home shortcut
**Then** a cover hides the page from the first frame the app paints after reading the shortcut, with no fade in: A's card in the library design, a plain surface in the legacy one
**And** B is sent away and A switched to under it, at home only if its Always open Home is on
**And** the card fades only once A is on screen (or `Motion.launchHold` after it is first drawn, as every switch's card), so a tap iOS hands over while the app is still in the background, where timers run and no frame is drawn, has not spent its cover by the time the app is seen
**And** on Android, what the app paints before it reads the shortcut is outside this: the app does not know the shortcut until the OS has handed it over; on iOS the shortcut is handed over before the app comes forward (HS-008's "The shortcut is stored before the app comes forward")

#### Scenario: Non-shortcut cold launch is unchanged

**Given** the previous session ended with site A active at a deep `currentUrl`
**When** the user opens WebSpace from its app icon (no shortcut intent)
**Then** the app starts on the home screen with no site activated
**And** if A is later opened, A's webview loads its persisted `currentUrl`

---

## Implementation

### Platform Channel

Both Android and iOS share the channel `MethodChannel('org.codeberg.theoden8.webspace/shortcuts')`.

Methods:
- `pinShortcut({shortcutId, siteId, label, iconBytes?})` — **Android**: requests a pinned shortcut under the fresh `shortcutId` (HS-017) via `ShortcutManagerCompat.requestPinShortcut()`, with the app icon when no `iconBytes` are given (HS-003). **macOS 13+**: opens `shortcuts://` (the Dart UI shows the HS-010 instructional dialog first). **iOS**: retained fallback that opens `shortcuts://`; the HS-010 dialog no longer calls it — its embedded `ShortcutsUIButton` opens WebSpace's App Shortcuts page directly.
- `removeShortcut(siteId)` — Android: removes any dynamic shortcut copy but leaves the pinned launcher tile ENABLED, so an HS-011 tap on the now-orphaned shortcut still launches the app and re-routes via the ledger. (It MUST NOT call `disableShortcuts`, which makes the launcher reject the tap with "shortcut isn't available".) iOS: no-op (the App Intents site list is recomputed from `_sites.models` on every save via HS-009).
- `getLaunchSiteId()` — **Android**: returns `{siteId, shortcutId}` from the launch intent extras (`shortcutId` is `site_<siteId>` for a tile pinned before shortcut ids), then drains them (`intent.removeExtra`) so they fire once per tap. **iOS**: drains `pending_shortcut_site_id` + `pending_shortcut_url` from App Group UserDefaults (written by `OpenSiteIntent.perform()`) and returns a `{siteId, url}` map. Both platforms MUST consume-on-read: `_handleShortcutIntent` re-polls on every `AppLifecycleState.resumed`, so a non-draining read would re-navigate to the pinned site on a plain background/return with no new tap. The Dart `ShortcutService.getLaunch()` reads both shapes, and a bare `siteId` string (`ShortcutLaunch`); for HS-011 the caller uses `launch.url ?? shortcutUrlLedger[siteId]` (iOS carries the url, Android supplies it from the ledger).
- `getPinnedShortcuts()` — Android: returns `[{shortcutId, siteId}]` for the enabled pinned tiles, from `ShortcutManagerCompat.getShortcuts(FLAG_MATCH_PINNED)`, each `siteId` read from the tile's launch intent. The worker's engine answers it too (NOTIF-016). iOS: always returns an empty list (no public API for pin-state introspection).
- `disableShortcut(shortcutId)` — **Android only** (HS-013, HS-017): `ShortcutManagerCompat.disableShortcuts` greys out a pinned tile when the user opts to. No-op elsewhere.
- `updateShortcuts({tiles: [{shortcutId, siteId, label, iconBytes?}]})` — **Android only** (HS-016, HS-017): `ShortcutManagerCompat.updateShortcuts` rewrites each tile's intent to open `siteId`, its label, and its icon where `iconBytes` is given (an update without an icon keeps the tile's). Returns false when the launcher rate-limits the call or refuses an id. No-op elsewhere.
- `syncSites({sites: [{siteId, label, url?, iconUrl?}], tombstones: [{siteId, label, url?}]})` — **iOS only**: writes the live `sites` to `shortcut_sites` and the deleted-site `tombstones` to `shortcut_tombstones` in App Group UserDefaults (HS-014), then calls `WebSpaceShortcuts.updateAppShortcutParameters()` to refresh the picker. No-op on Android.
- `canPinShortcuts()` — **Android**: `ShortcutManagerCompat.isRequestPinShortcutSupported`, false on a launcher that takes no pinned shortcuts (HS-004).
- `isAppIntentsSupported()` — **iOS / macOS**: true if `#available(iOS 16, macOS 13, *)`. Dart reads the two once at startup through `ShortcutService.probe()` into `ShortcutService.offered`, the one answer to whether this device can add a shortcut, which the menu (HS-004) and App Settings (FS-008) read.

### iOS App Intents

`ios/Runner/WebSpaceAppIntents.swift` defines (all `@available(iOS 16, macOS 13, *)`;
the macOS project compiles the same file):

- `SiteEntity: AppEntity` — one synced site with `id: String` (siteId), `name: String`, and `url: String?` (so a tombstone-resolved deleted site can route by domain, HS-011/HS-014). `displayRepresentation` MUST use `DisplayRepresentation(title: LocalizedStringResource("%@", defaultValue: String.LocalizationValue(name)))`. The static `"%@"` key is stable for the compile-time App Intents metadata extractor while the runtime `defaultValue` still resolves to each site's name. Two earlier forms both collapse the materialized parameterized App Shortcuts (one per entity) down to a single visible entry in Shortcuts.app: `DisplayRepresentation(title: "\(name)")` (interpolation renders the literal `%@`), and `DisplayRepresentation(stringLiteral: name)` (resolves in the live picker but not in the materialized tiles, since a runtime string can't be a compile-time title key — the surviving tile also keeps a stale bound target).
- `SiteEntityQuery: EntityQuery` — `suggestedEntities()` returns `shortcut_sites` (live only) so the picker / materialized App Shortcuts stay clean; `entities(for:)` resolves **every** requested id from `shortcut_sites` ∪ `shortcut_tombstones`, falling back to a placeholder `SiteEntity` for any unknown id so a tile never reads "no longer available" (HS-014).
- `OpenSiteIntent: AppIntent, OpenIntent` — parameterized on `SiteEntity`. `openAppWhenRun = true` foregrounds WebSpace; `perform()` writes the chosen siteId to `pending_shortcut_site_id` and its url to `pending_shortcut_url` in App Group UserDefaults.
- `WebSpaceShortcuts: AppShortcutsProvider` — declares the discoverable "Open Site" App Shortcut with phrase template `"Open \(\.$target) in WebSpace"`.

The Swift method-channel handler lives in `ios/Runner/ShortcutsPlugin.swift`, also compiled by the macOS project, and is registered alongside the other plugins in each `AppDelegate`. The App Group id (team-prefixed on macOS) and the keys above are declared once, in `ios/Runner/AppGroup.swift`.

### Shortcut Intent

The shortcut launches `MainActivity` with:
- `action`: `ACTION_VIEW`
- `extra`: `siteId` = the ID of the site it opens
- `extra`: `shortcutId` = the tile's own ID (HS-017)
- `flags`: `FLAG_ACTIVITY_NEW_TASK | FLAG_ACTIVITY_CLEAR_TOP`

### Launch Handling

On app start and on `onNewIntent` (app already running), read the launch
`siteId` (and on Android the tapped tile's `shortcutId`) via
`ShortcutService.getLaunch()`, pair it with its
`shortcutUrlLedger` url (HS-011/HS-012), and resolve through
[`StartupRestoreEngine.resolveLaunch`](../../../lib/services/startup_restore_engine.dart):

1. `resolveLaunch(shortcutSiteId, shortcutUrl, models, rememberedRemap)`
   returns a sealed `LaunchResolution`:
   - `LaunchOpenSite(index)` — direct siteId hit or a remembered rebind;
     caller switches to `index` with no prompt.
   - `LaunchConfirmExisting(index, shortcutSiteId)` — siteId gone, a
     current site matches the url's base domain; caller prompts, and on
     confirm rewrites the tapped tile to open that site (Android, HS-017)
     or remembers `shortcutSiteId -> that site` (iOS/macOS).
   - `LaunchOfferCreate(url, shortcutSiteId)` — siteId gone, no domain
     match; caller prompts to create a site for `url`, keeping the choice
     the same way on confirm.
   - `LaunchNone` — no intent, or an orphaned siteId with no ledger url
     (home screen).
2. On cold launch the confirm/create prompts are deferred to the first
   post-frame (no UI exists mid-`StartupController.restore`); direct hits activate
   inline. The warm path (`_handleShortcutIntent`) prompts immediately.
3. The remembered rebind map (`shortcutSiteRemap`) and the url ledger
   (`shortcutUrlLedger`) are persisted in `SharedPreferences` (HS-011 /
   HS-012); dangling rebind targets are pruned at startup and the ledger
   is reconciled to the pinned set.

The rule is exercised headlessly in
[test/startup_restore_engine_test.dart](../../../test/startup_restore_engine_test.dart);
no widget tree required.

### Files

#### New
- `lib/services/shortcut_service.dart` — Flutter wrapper around the platform channel (Android pin + iOS sync/launch)
- `lib/services/startup_restore_engine.dart` — `resolveLaunch` shortcut→site resolution (HS-011), `ShortcutPinState` (which site each tile opens)
- `lib/settings/shortcut_id.dart` — `ShortcutId`, a tile's own id (HS-017)
- `lib/screens/home_shortcuts_settings.dart` — the shortcuts list in App Settings > Behaviour (HS-017)
- `ios/Runner/WebSpaceAppIntents.swift` — `SiteEntity`, `SiteEntityQuery`, `OpenSiteIntent`, `WebSpaceShortcuts` (iOS 16+)
- `ios/Runner/ShortcutsPlugin.swift` — iOS method-channel handler + `ShortcutsLinkViewFactory`/`ShortcutsLinkNativeView` platform view hosting the HS-010 `ShortcutsUIButton`
- `test/startup_restore_engine_test.dart` — unit tests for the resolution rule
- `test/shortcut_service_test.dart` — unit tests for the Dart service surface
- `openspec/specs/home-shortcut/spec.md` — this specification

#### Modified
- `android/app/src/main/kotlin/.../MainActivity.kt` — native shortcut creation and intent handling
- `ios/Runner/AppDelegate.swift` — wire `ShortcutsPlugin`
- `ios/Runner.xcodeproj/project.pbxproj` — register the new Swift files
- `lib/main.dart` — menu item, shortcut action, launch intent handling, iOS site sync

---

## Testing

### Automated

| Layer | Covers |
|---|---|
| [test/startup_restore_engine_test.dart](../../../test/startup_restore_engine_test.dart) | the resolution rules themselves: `resolveLaunch` (HS-002/HS-011), ledger reconcile (HS-012), `sitesOpened` / `tilesReaching` (HS-005/HS-013/HS-017), tombstone add + prune (HS-014), `sitesOfTiles` / `staleTiles` (HS-016) |
| [test/shortcut_service_test.dart](../../../test/shortcut_service_test.dart) | the Dart channel surface: argument shapes, per-platform no-ops, degradation on `PlatformException`; `ShortcutId` parsing; that `MainActivity.kt` builds a tile under the id Dart gives it and reads its site from the intent (HS-015/HS-017) |
| [test/home_shortcuts_settings_test.dart](../../../test/home_shortcuts_settings_test.dart) | the shortcuts list and its Behaviour row against a fake host: listing, reassign, Disable with its confirmation, the count (HS-017) |
| [integration_test/shortcut_behavior_test.dart](../../../integration_test/shortcut_behavior_test.dart) (run by [scripts/run_android_shortcut_tests.sh](../../../scripts/run_android_shortcut_tests.sh)) | the wiring in `lib/main.dart` on an Android emulator (INTEG-013): cold launch where the site was left, and home with Always open Home (HS-002/HS-006), menu gating incl. the rebound site (HS-004/HS-005), pin under a fresh id + ledger record (HS-001/HS-012/HS-015), orphan confirm / reroute / create rewriting the tile (HS-011), the shortcuts list's reassign and Disable (HS-017), delete-time Keep/Reassign/Disable (HS-013) |
| [ios/RunnerTests/SiteEntityResolutionTests.swift](../../../ios/RunnerTests/SiteEntityResolutionTests.swift) (run by `tool/swift_tests` on Linux and `xcodebuild test` on macOS) | the App Group lists as the channel's sites are written to them and read back for the picker (HS-009), and how `SiteEntityQuery.entities(for:)` resolves a bound id: live, then tombstone, else the placeholder, each id once in the order asked (HS-014) |
| [scripts/run_android_lifecycle_tests.sh](../../../scripts/run_android_lifecycle_tests.sh) | what needs a real intent: cold launch through the launcher `siteId` extra, warm tap switching sites (HS-002), warm tap preserving the live session (HS-006) |

The rest of the iOS/macOS App Intents (HS-008/HS-010, and HS-009's picker refresh, whose order `test/js/apple_shared_sources.test.js` holds) stay manual plus
the structural `%@`-key check in `test/shortcut_service_test.dart`:
Shortcuts.app cannot be driven from `simctl` headlessly.

### Manual Test: Create Shortcut

1. Open a site in WebSpace
2. Tap overflow menu (three dots)
3. Tap "Add to Home Screen"
4. Confirm in the Android system dialog
5. Verify shortcut appears on home screen with site name and icon

### Manual Test: Launch via Shortcut

1. Create a shortcut for a site
2. Close WebSpace completely
3. Tap the shortcut on the home screen
4. Verify WebSpace opens and the correct site is loaded

### Manual Test: Launch While Running

1. Create a shortcut for Site A
2. Open WebSpace and navigate to Site B
3. Tap the home screen shortcut for Site A
4. Verify the app switches to Site A

### Manual Test: Shortcut Follows Its Site (HS-016)

1. Create a shortcut for a site (Android)
2. Long-press the site in the list, Edit, change its name and its icon, Save
3. Verify the home screen tile shows the new name and icon without pinning again
4. Repeat on the launchers that cannot edit a pinned shortcut themselves (Lawnchair)

### Manual Test: Point a Shortcut at Another Site (HS-017)

1. Create a shortcut for Site A (Android)
2. Open App Settings > Behaviour > Home screen shortcuts
3. Tap the tile and pick Site B
4. Verify the home screen tile shows Site B's name and icon, and a tap opens Site B
5. Back in the list, Disable the tile and confirm; verify the tile greys out
