# Content Blocker with ABP Filter List Support

## Status
**Implemented**

## Purpose

Block ads, trackers, and promoted content using community-maintained filter lists in ABP (Adblock Plus) syntax. Network blocking, cosmetic filtering (CSS hides, `:style()` rules, procedural actions), and ABP-specific rule modifiers (`$domain=`, `$redirect=`, `$csp=`, `$removeparam=`) all flow through Brave's `adblock-rust` engine, wrapped via FFI in [`AdblockEngine`](../../../lib/services/adblock_engine.dart).

## Problem Statement

Websites embed ads, tracking scripts, and sponsored content that degrade the browsing experience. Community-maintained filter lists like EasyList catalog tens of thousands of rules. The `flutter_inappwebview` plugin's native `ContentBlocker` API has critical limitations:

- **Android**: No native content blocker engine. The plugin implements it in Java by running O(n) regex matches per resource request in `shouldInterceptRequest`, causing timeouts with 30K+ rules. CSS `display:none` is injected with an 800ms delay and no `MutationObserver`, missing dynamic SPA content.
- **iOS/macOS**: Uses WebKit's `WKContentRuleList`, which is performant but requires Apple-specific JSON rule format, not ABP syntax.

The app instead routes every ABP decision through `adblock-rust`, the same engine Brave Browser ships. The engine handles the full rule taxonomy natively, removes the need for an in-Dart parser, and stays microsecond-fast on filter lists in the hundreds of thousands.

## Solution

Four-layer content blocking, all driven by the same engine instance:

1. **Main-document blocking** — `ContentBlockerService.isBlocked(url, sourceUrl, requestType)` in `shouldOverrideUrlLoading` cancels navs that match the engine's blocking rules.
2. **Sub-resource blocking** — Android uses a native `FastSubresourceInterceptor` that holds a JNI handle to the same engine; iOS, macOS and Linux route through the JS interceptor's `blockCheckBatch` handler back into the Dart engine wrapper.
3. **CSS cosmetic filtering** — `<style>` tag injection at `DOCUMENT_START` for `##selector` hides, sourced from the engine's `cosmeticResources(url)` API plus the on-demand generic-class/id scan path (`hidden_class_id_selectors`).
4. **Procedural actions** — `:has-text()`, `:upward(N)`, `:remove()`, `:remove-attr()`, `:remove-class()`, and `:style()` rules are emitted by the engine and run by the page-side procedural shim.

Filter lists are downloaded on-demand, cached to disk, and concatenated as raw ABP text feeding `AdblockEngine.load(...)`. The parsed engine is serialized to a flatbuffer blob on disk so warm starts skip the multi-megabyte reparse.

---

## Requirements

### Requirement: CB-001 - Adblock-Rust Engine as Source of Truth

The system SHALL route every adblock decision — network blocking, cosmetic selectors, procedural actions, `$redirect=`, `$csp=`, `$removeparam=` — through a single instance of Brave's `adblock-rust` engine wrapped by [`AdblockEngine`](../../../lib/services/adblock_engine.dart). The engine is built unconditionally from the concatenated text of every enabled filter list; there is no in-Dart filter parser.

#### Scenario: Engine builds from enabled filter lists

**Given** the user has one or more enabled filter lists with downloaded cache files
**When** `ContentBlockerService.initialize` (or any list mutation) runs
**Then** `_rebuildEngine` concatenates the cache files' text
**And** calls `AdblockEngine.load(rulesText, enableUboResources: ...)` to instantiate the engine
**And** stores the handle in `_rustEngine`

#### Scenario: Serialized engine cache speeds up warm starts

**Given** a previous run wrote `<cache>/content_blocker_cache/.engine.bin`, `.engine.prefilter` and `.engine.meta`
**And** the meta names the same inputs as the current state: the app build (which fixes the pruning, rewrite and parser code), the platform the lists are pruned for, the uBO flag, and per enabled list in order its file stamp (size and modification time) or its inline rules' hash, and the hosts masked away from it
**When** the next `_rebuildEngine` runs
**Then** the engine is hydrated from the blob via `AdblockEngine.loadFromSerialized` and the interceptor prefilter is read from `.engine.prefilter`
**And** no list's text is read, pruned, rewritten or parsed
**And** the engine is in place before `initialize` returns, as on a cold build: `main()` awaits it before `runApp`, so no page loads without it

#### Scenario: Cache invalidates on any input change

**Given** the on-disk `.engine.meta` names inputs X
**When** a list is downloaded again, a list is toggled, a site masks a list away, the uBO toggle flips, or the app is upgraded
**Then** the inputs differ from X and the cache is treated as a miss
**And** the engine re-parses from rule text
**And** a fresh blob, prefilter and meta are written for the next warm start, the meta last so a write cut short never matches

Test: `test/content_blocker_engine_cache_test.dart`.

#### Scenario: A rebuild keeps the engine in place until its replacement is built

**Given** an engine built from the enabled lists
**When** a list mutation, a mask change or the uBO toggle starts a rebuild
**Then** the engine in use stays in `_rustEngine` while the rebuild reads, hashes and parses, and the new engine and its prefilter replace it in one step once built
**And** a webview built meanwhile gets the blocker shims, and a request judged meanwhile is blocked by the engine in use
**And** the rebuild reads one state of the lists, taken as it starts, so a list added, removed or switched off meanwhile neither breaks its iteration nor mixes into its cache key; the rebuild queued after the change has the last word
**And** the engine cache's writes and clears run on the rebuild queue, so two writes never interleave and a rebuild never reads a cache half written

Test: `test/content_blocker_engine_cache_test.dart` ("a rebuild keeps the engine in place until its replacement is built", "lists changed while a rebuild reads them leave it whole").

#### Scenario: No page starts loading before the engine is loaded

**Given** a site whose content blocking is on
**When** its webview reports a main-frame load starting
**Then** `ContentBlockerService.loaded` is true: `initialize` ran to its end, so the engine is the one the lists on disk build, or none when they build none
**And** a load that starts before it is an assert at `PagePhases.on` (`PagePrerequisite.contentBlocker`), as one before the DNS level sets are read is (`PagePrerequisite.dnsBlocklist`, DNS-003)

Test: `test/page_phase_test.dart`.

#### Scenario: Cache miss falls back to parse

**Given** the on-disk blob is missing, corrupt, or from a different adblock-rust ABI
**When** `_rebuildEngine` tries to deserialize
**Then** `AdblockEngine.loadFromSerialized` returns null
**And** the cache files are deleted
**And** the rule text is parsed fresh
**And** a fresh blob is written

#### Scenario: Engine unavailable means decisions return "allowed"

**Given** the native library cannot be loaded on this platform/ABI
**When** any of `isBlocked`, `isHostBlocked`, `redirectFor`, `cspFor`, `rewrittenUrl`, `proceduralActionsFor`, or `getEarlyCssScript` is called
**Then** the call returns the no-op value (`false` / `null` / empty list)
**And** the system logs a warning at engine-rebuild time so the user can see the platform gap in DevTools

---

### Requirement: CB-002 - Filter List Management

Users SHALL be able to manage multiple filter lists with download, enable/disable, custom list support, and per-list persistence. A download SHALL be given up only once nothing has come for 30 s, never for how long the list takes, so a list of megabytes over a slow route (Tor) is read whole.

#### Scenario: Default filter lists

**Given** the user opens App Settings for the first time
**Then** 6 default lists are shown: EasyList, EasyPrivacy, Fanboy's Social, Fanboy's Annoyance, EasyList Cookie and AdGuard Annoyances
**And** no lists have been downloaded yet (each shows Not downloaded)
**And** each switches on when it downloads

#### Scenario: A list that joins the defaults reaches an existing install once

**Given** an install from before EasyList Cookie and AdGuard Annoyances were defaults, with the four lists it was offered then
**When** the app starts
**Then** the two lists are added after the user's own, not downloaded and switched off
**And** a default the user removes afterwards is not added again on a later start
**And** a default the user had removed before the upgrade stays removed

#### Scenario: Download a filter list

**Given** the user taps the download button on EasyList
**When** the download completes
**Then** the list text is saved to `<cache>/content_blocker_cache/<id>.txt`, in the platform cache directory (PLATFORM-010)
**And** the engine is rebuilt with the new list included
**And** a coarse line-count proxy is stored as `ruleCount` for the settings UI

#### Scenario: A download over a slow route

**Given** the app-wide proxy is Tor, and a list comes in parts 20 s apart for 100 s
**When** the user downloads it
**Then** the whole list is saved

#### Scenario: Update all lists

**Given** the user taps "Update All"
**When** all enabled lists are downloaded
**Then** each list is updated with fresh rules
**And** the engine is rebuilt after each list lands
**And** a SnackBar shows the total successful downloads

#### Scenario: Toggle a list

**Given** EasyList is enabled with rules loaded
**When** the user disables EasyList
**Then** EasyList is excluded from the next `_rebuildEngine` concatenation
**And** the list metadata persists (not deleted)

#### Scenario: Add a custom list

**Given** the user taps "Add Custom List"
**When** they enter a name and URL
**Then** the custom list is added to the lists registry
**And** it can be downloaded, enabled/disabled, and removed like default lists
**And** a list whose rules are written in the app instead of downloaded is
covered by CB-016

#### Scenario: Remove a custom list

**Given** a custom list has been added
**When** the user removes it
**Then** the list metadata, cached text file, and its rules are removed
**And** the engine is rebuilt without it

#### Scenario: List metadata persistence

**Given** 4 lists are configured (2 enabled, 2 disabled)
**When** the app is restarted
**Then** all list metadata (name, URL, enabled state, rule count, last updated) is restored from SharedPreferences

---

### Requirement: CB-003 - Network Blocking

The system SHALL block navigation and resource requests matched by the engine, for both main-document navigations and sub-resource requests. The engine handles every ABP rule shape: bare-domain (`||domain^`), path-anchored (`||domain^/path*`), regex, `$domain=`, `$third-party`, resource-type modifiers (`$script`, `$image`, etc.), and exceptions (`@@||...`).

The engine parses the URL itself rather than taking the caller's extracted
host, so the `url` and `sourceUrl` handed to it SHALL carry the same host
normalization the DNS path applies — a single trailing root dot removed (see
[DNS-004](../dns-blocklist/spec.md)). Filter-list hostnames are written
without it, so an un-normalized `https://tracker.example.com./x` misses every
host-anchored and `$domain=` rule.

#### Scenario: Bare-domain rule blocks main-document nav

**Given** the engine knows `||tracker.net^`
**When** the webview navigates to `https://tracker.net/path`
**Then** `ContentBlockerService.isBlocked('https://tracker.net/path')` returns true
**And** `shouldOverrideUrlLoading` cancels the navigation

#### Scenario: Subdomain blocked by bare-domain rule

**Given** the engine knows `||tracker.net^`
**When** the webview navigates to `https://sub.tracker.net/path`
**Then** the engine matches (the rule covers the whole domain tree)
**And** the navigation is cancelled

#### Scenario: Exception rule overrides block

**Given** the engine knows `||tracker.net^` and `@@||cdn.tracker.net^`
**When** the webview navigates to `https://cdn.tracker.net/resource.js`
**Then** the engine returns "allowed"
**And** the navigation is permitted

#### Scenario: $domain= modifier

**Given** the engine knows `||tracker.com^$domain=news.com`
**When** `isBlocked('https://tracker.com/x', sourceUrl: 'https://news.com/article')` is called
**Then** the result is `true`
**When** the same URL is checked with `sourceUrl: 'https://blog.com/article'`
**Then** the result is `false`

#### Scenario: Resource-type modifier gates by request type

**Given** a rule `||example.com^$image`
**When** `isBlocked(url, requestType: 'image')` is called
**Then** the rule fires
**When** the same URL is checked with `requestType: 'document'`
**Then** the rule does NOT fire

#### Scenario: FQDN root dot reaches the engine normalized

**Given** the engine knows `||doubleclick.net^$domain=news.com`
**When** a sub-resource request for `https://ads.doubleclick.net./pixel.gif`
is checked with Referer `https://news.com./article`
**Then** both the URL and the `sourceUrl` are normalized to their dotless
form before the engine consult
**And** the rule fires
**And** nothing outside the host is rewritten, so path- and query-anchored
rules match exactly as before

#### Scenario: Hook ordering in shouldOverrideUrlLoading

**Given** a URL is being evaluated in `shouldOverrideUrlLoading`
**Then** the content blocker check runs after the captcha allowlist and DNS blocklist
**And** before ClearURLs processing

#### Scenario: Sub-resource blocking on Android via JNI

**Given** the engine is active on Android with `libwebspace_adblock.so` bundled
**When** a page issues a sub-resource request
**Then** `FastSubresourceInterceptor.checkUrl` first walks the DNS host-only set (fast path)
**And** while the site's content blocker is on, calls `AdblockEngineNative.checkUrl` with URL + Referer-derived sourceUrl + `Sec-Fetch-Dest`-derived requestType: it decides what the DNS check let through, and of a DNS block only says whether it would have stopped it too (CB-012)
**And** the JNI layer dispatches to the same adblock-rust engine the Dart side uses
**And** `$domain=` / path-anchored / `$script` / `$image` / regex rules fire on every sub-resource

#### Scenario: A settings write leaves the Android interceptor attached

**Given** a site's webview on Android with `FastSubresourceInterceptor` attached
**When** the app writes the webview's settings (its options once the view exists, text zoom, the end of cache first)
**Then** the plugin still calls `FastSubresourceInterceptor.checkUrl` for every sub-resource
**And** its blocks and allowed requests still reach the site's stats

The plugin calls a handler only while its rule list is non-empty and clears that list on
every settings write, so the interceptor hands out a fresh one-rule list on each read.
Test: `InterceptorRuleListTest.kt`; on an emulator, `integration_test/localcdn_per_site_test.dart`
writes the options before its page loads.

#### Scenario: Sub-resource blocking on WebKit via JS bridge

**Given** the engine is active on iOS, macOS or Linux
**And** the DNS-only Bloom prefilter has been delivered to the webview's JS interceptor
**When** the page issues a `fetch('https://tracker.example.com/beacon')` call
**Then** the JS interceptor invokes the `blockCheckBatch` handler, passing URL + `lastLoadStartUrl` as `sourceUrl`
**And** the Dart handler routes through `ContentBlockerService.isBlocked` (engine call)
**And** the result is honoured by the JS interceptor

#### Scenario: A relative request is matched as the URL it resolves to

**Given** the engine is active on iOS, macOS or Linux and knows `||example.com/rest/event/analytics`
**When** a page on `https://example.com/` calls `fetch('/rest/event/analytics')`, passes a `URL` object to `fetch`, opens an XHR to a path, or sets a relative or protocol-relative `src`/`href`
**Then** the JS interceptor resolves the value against the document's base URL and checks that absolute URL, as the page itself would request it
**And** the request is blocked, so a first-party tracker on a relative path is not let through for lacking a scheme
**And** a `data:` or `blob:` URL is never asked about

Test: `test/js/block_interceptor_shim.test.js`; on a live engine, `integration_test/content_blocker_layers_test.dart` (Linux runs it with the content rule lists off, so the interceptor is held on its own).

#### Scenario: One URL's verdict answers its host only when it is the host's

**Given** the engine knows a path rule `/ads/*` on iOS, macOS or Linux
**When** the page asks about `https://example.com/ads/a.js` before its Bloom filter has landed, or about `https://example.com/lib.js` on a host the Bloom filter names
**Then** the verdict is kept for that URL alone, so a later `https://example.com/api` is asked about and goes out, and a later `https://example.com/ads/b.js` is asked about and blocked
**And** only a block of a host the lists name, or an allow where no path rule is loaded, answers the host's later requests from the page's cache

Test: `test/js/block_interceptor_shim.test.js`; in real Chromium, `test/browser/block_accounting_real_engine.test.js`. Lineage: [BUG-045](../../../docs/bugs/045-path-verdict-cached-for-its-host.md).

#### Scenario: Android falls back to DNS-only when JNI library missing

**Given** the engine is active in Dart but `libwebspace_adblock.so` failed to load on this Android ABI
**Then** `AdblockEngineNative.active` is false
**And** `FastSubresourceInterceptor.checkUrl` skips the engine consult
**And** sub-resources only use the DNS host-only fast path
**And** the activation log emits a warning surfacing the gap

#### Scenario: Source attribution when DNS + ABP both match

**Given** a host appears in the DNS blocklist AND would be blocked by the engine
**When** a sub-resource request is blocked
**Then** the interceptor attributes the hit to `dns` (DNS is checked first)
**And** the ABP block counter is not incremented for that request
**And** every path that blocks or counts a request (navigations, popups,
`blockCheckBatch`, the PerformanceObserver batch, page-icon fetches) takes this
order through `BlockDecision.decide`, which asks the engine about a request DNS
already blocked only to mark it as one the filter lists would stop too
(`Blocked.alsoAbp`, CB-012), never to count it against them

#### Scenario: Per-source counters preserved in stats

**Given** a page load produces 10 DNS-blocked sub-resources and 3 engine-blocked sub-resources
**Then** `DnsStats.blocked` equals 13 (merged)
**And** `DnsStats.blockedByDns` equals 10
**And** `DnsStats.blockedByAbp` equals 3
**And** the stats banner displays `13 blocked`

---

### Requirement: CB-004 - Cosmetic Filtering

The system SHALL hide page elements by injecting CSS `display: none !important` rules at `DOCUMENT_START`, sourced from the engine's domain-scoped cosmetic resources and the on-demand generic-class/id scan.

#### Scenario: Domain-scoped hides injected at DOCUMENT_START

**Given** the engine's `cosmeticResources(pageUrl)` returns `hide_selectors: [".feed-promo", "#ad-leaderboard"]`
**When** the webview starts loading the page
**Then** `getEarlyCssScript` builds a `<style>` tag with those selectors as `display: none !important`
**And** the script is injected at `DOCUMENT_START` via `initialUserScripts`
**And** matching elements are never visually rendered

#### Scenario: Page reaching $generichide skips the generic scan

**Given** the engine's `cosmeticResources(pageUrl)` reports `generichide: true`
**When** the page-side generic-class/id scanner reports its classes and ids
**Then** `genericCosmeticSelectorsFor` returns an empty list
**And** no generic hides are added on top of the domain-scoped set

#### Scenario: Exception selectors carve out hides

**Given** the engine's `cosmeticResources(pageUrl)` includes `exceptions: [".real-content"]`
**When** the bridge handler computes the merged scan exceptions
**Then** the engine's `hiddenClassIdSelectors` call receives those exceptions
**And** rules whose selector matches an exception are excluded from the returned list

#### Scenario: Procedural actions emitted by the engine

**Given** the engine's `cosmeticResources(pageUrl)` returns `procedural_actions: [<JSON for :has-text(), :upward(), :remove(), :style(), :remove-attr(), :remove-class()>]`
**When** `proceduralActionsFor` is called
**Then** the JSON strings are returned verbatim
**And** the procedural shim parses each entry and runs the action against the live DOM

#### Scenario: A procedural re-run looks only around what changed

**Given** the procedural shim has run its rules over the document
**When** the page changes the children of some elements (a re-render as the user types)
**Then** the debounced re-run checks a rule only against the elements under those, and those and their ancestors
**And** a rule whose selector holds `:has()`, where a change under one element can make another match, queries the whole document
**And** an action already in force on an element is not written again, so `:style()` adds its declarations once however often it re-runs

#### Scenario: Late-added or class-flipped elements hide reactively

**Given** the early `<style>` tag is installed at `DOCUMENT_START`
**When** a matching element is appended to the DOM after page load, OR an existing element gains a matching class/attribute later
**Then** the CSS engine re-matches automatically and the element is hidden — no JS sweep needed

---

### Requirement: CB-005 - Generic Cosmetic Selectors via Engine

Generic `##.x` cosmetic rules (no domain prefix) SHALL be looked up on demand via the engine's `hidden_class_id_selectors` API, gated on the loaded page actually using a class or id one of the rules targets. The result is injected as `display: none !important` into a `<style>` tag the same way domain-scoped rules are.

#### Scenario: JS scanner collects classes and ids on DOMContentLoaded

**Given** the engine is active for a page
**When** the page reaches DOMContentLoaded
**Then** the scanner shim built by `buildGenericCosmeticScannerShim` walks every element
**And** collects unique `classList` tokens and non-empty `id` attributes
**And** sends them to the `genericCosmeticScan` bridge handler

#### Scenario: Bridge handler returns engine-matched selectors

**Given** the page reports classes `["ad-banner", "real-content"]` and ids `["leaderboard"]`
**When** the bridge handler calls `ContentBlockerService.genericCosmeticSelectorsFor`
**Then** the service forwards to `AdblockEngine.hiddenClassIdSelectors`
**And** the engine returns only those generic selectors that target a listed class or id

#### Scenario: Returned selectors are injected as display:none

**Given** the engine returns `[".ad-banner", "#leaderboard"]`
**When** the shim's bridge promise resolves
**Then** a `<style id="_webspace_generic_cosmetic_style">` element is appended to `<head>`
**And** its `textContent` contains `\.ad-banner { display: none !important; }` and `#leaderboard { display: none !important; }`
**And** matching elements' computed `display` is `none`

#### Scenario: Empty engine response is a no-op

**Given** the engine returns `[]` (no generic rules target the page's classes/ids)
**Then** no `<style>` tag is created
**And** the existing cosmetic shim's CSS is unaffected

#### Scenario: Bridge missing degrades silently

**Given** `window.flutter_inappwebview` is undefined (cold-load race or bridge teardown)
**Then** the scanner shim returns without throwing
**And** the page renders normally

#### Scenario: Generic shim only injected when engine is loaded

**Given** the engine library is not available on this platform
**Then** `buildGenericCosmeticScannerShim` is not added to `initialUserScripts`
**And** the bridge handler would return `[]` regardless of payload

---

### Requirement: CB-006 - Per-Site Toggle

Each site SHALL have a `contentBlockEnabled` setting that controls whether ABP
filtering is applied: the site's own choice, or null (the default) to follow
its Tracking Protection, which is on for a new site (ETP-002). A
`disabledFilterLists` setting
(default: empty) that controls *which* lists apply when it is (CB-015). The
toggle wins: with it off the site runs no filter list.

Both settings SHALL ride the nested-webview config so a cross-domain link
inherits them.

#### Scenario: Disable content blocking for a site

**Given** a site has content blocking disabled in its settings
**When** the site loads
**Then** no domain blocking, CSS hiding, or text hiding is applied

#### Scenario: A site with the blocker off fetches a listed sub-resource on Android

**Given** a site runs with the content blocker off
**When** its page fetches a sub-resource a filter list blocks, on Android
**Then** the request is allowed: the attach tells the native interceptor the site runs no list, and the interceptor consults the app-wide engine only for a site that does
**And** an interceptor attached before the site's settings are known judges by the lists, as an unknown site's level is the strongest

Test: `test/webview_controller_lifetime_test.dart` ("a site with its content blocker off attaches without the lists").

#### Scenario: Default follows Tracking Protection

**Given** a new site is created
**Then** `contentBlockEnabled` is null
**And** the site runs its filter lists, since its Tracking Protection is on

#### Scenario: Default list selection is every app-wide list

**Given** a new site is created
**Then** `disabledFilterLists` is empty
**And** the site runs whatever App Settings has enabled

#### Scenario: Setting persists

**Given** a site has content blocking disabled
**When** the app is restarted
**Then** the setting remains disabled

#### Scenario: Enabling the toggle with no rules loaded warns

**Given** no filter lists have been downloaded (engine has no rules)
**When** the user enables the Content Blocker toggle in site settings
**Then** the toggle flips (the setting persists and takes effect once lists are downloaded)
**And** a SnackBar warns that the feature has no downloaded data and points at App Settings
**And** while the toggle is on without data, a warning icon renders next to the title and the "Not configured" subtitle is amber

#### Scenario: Enabling Tracking Protection with unconfigured blockers warns

**Given** a site that follows Tracking Protection for the DNS blocklist and Content Blocker
**And** at least one of them has no downloaded data
**When** the user enables the Tracking Protection toggle
**Then** the same SnackBar warning fires, naming each unconfigured feature the umbrella turns on
**And** the Tracking Protection tile carries the warning icon while a blocker it runs is unconfigured
**And** that blocker's subtitle reads "Not configured" in amber
**And** a blocker the site switched off is not named

#### Scenario: Propagates to nested webviews

**Given** a site has content blocking enabled
**When** a cross-domain link opens in a nested InAppBrowser
**Then** the nested webview also has content blocking enabled
**And** it carries the same `disabledFilterLists`

#### Scenario: The list row appears only when the blocker is on

**Given** a site with the content blocker on and at least one list enabled
app-wide
**Then** a "Filter lists" row sits under the toggle
**And** its subtitle reports how many of those lists apply to this site

---

### Requirement: CB-007 - License Attribution

The EasyList filter lists SHALL be credited under CC BY-SA 3.0 (the EasyList Cookie List under the CC BY 3.0 its header names), the AdGuard Annoyances filter under GPL-3.0, and `adblock-rust` plus its transitive dependencies SHALL be credited in the app's license page; the README names EasyList and `adblock-rust` in its License section. The app ships none of these lists: it downloads each from its publisher when the user asks.

#### Scenario: EasyList license visible

**Given** the user opens the Licenses page
**Then** an entry for "EasyList filter lists (filter data)" is shown
**And** it displays the CC BY-SA 3.0 license text crediting "The EasyList authors"
**And** an entry for "AdGuard filters (filter data)" names GPL-3.0 and the AdguardFilters repository

#### Scenario: Adblock-rust deps listed

**Given** the user opens the Licenses page
**Then** the engine's `depLicenses()` output is rendered as a section
**And** every crate in the adblock-rust transitive dependency tree appears with its SPDX license

#### Scenario: README attribution

**Given** a user reads the README
**Then** EasyList and `adblock-rust` are named in the License section
**And** it points at the in-app license page and the legal spec for the license details

---

### Requirement: CB-008 - Engine Rebuild Listener Notification

Whenever the engine is rebuilt (download, toggle, remove, add custom list, uBO toggle), the system SHALL fire registered listeners so dependent caches (DNS bloom, native interceptor) can invalidate.

#### Scenario: Rules change fires listener

**Given** a caller has subscribed via `ContentBlockerService.addRulesChangedListener`
**When** any of `downloadList`, `downloadAllLists`, `toggleList`, `removeList`, `addCustomList`, `setUseUboResources`, or `initialize` completes
**Then** `_rebuildEngine` runs and invokes the listener after the engine is updated

#### Scenario: Main wiring invalidates DNS Bloom

**Given** app startup has registered `ContentBlockerService.addRulesChangedListener` from `main.dart`
**When** the listener fires
**Then** `DnsBlockService.invalidateMergedBloom` clears the cached Bloom

#### Scenario: Native Android engine kept in sync

**Given** the engine is loaded or rebuilt
**When** `_rebuildEngine` finishes loading the Dart-side engine
**Then** `WebInterceptNative.sendAdblockEngine(SerializedEngine(blob), ...)` hands the native side the same engine, serialized, and `_rebuildEngine` awaits the reply
**And** the native side hydrates it off the main thread while the engine in use still answers, then swaps it in under the write lock and frees the old one, so a sub-resource checked meanwhile is judged by the engine in use and never by none (BUG-007 attempt 9)
**And** when the reply reports the engine inactive, the rules text is pushed instead (`EngineRulesText`) and parsed natively: without an engine the interceptor applies no ABP rule to sub-resources, so it never runs without the engine Dart runs
**And** clears its per-host decision cache so stale `ALLOWED` verdicts don't shadow the new rules

---

### Requirement: CB-009 - Backward Compatibility

Existing sites SHALL run the content blocker on deserialization as they did when saved. A site with no value follows its Tracking Protection, which a site saved before the umbrella existed reads as on; the older `contentBlockEnabled` key reads as ETP-002 says.

#### Scenario: Upgrade from older version

**Given** a user upgrades from a version without content blocking
**When** their sites are loaded from SharedPreferences
**Then** every site runs the content blocker

---

### Requirement: CB-010 - Redirect Resource Pool Toggle

The system SHALL serve `$redirect=` and `$rewrite=abp-resource:` rules from a pool of resources ([`redirect_resources.rs`](../../../rust/webspace_adblock/src/redirect_resources.rs)), under the names filter lists give them: uBlock Origin's resource names and their aliases, as its Resources Library documents them, and Adblock Plus's `abp-resource:` names, as its filter documentation lists them. The pool holds three kinds:

| Kind | What | Where from |
|---|---|---|
| Bodies that do nothing | an empty script, page, text, stylesheet and JSON value; transparent GIF and PNG images; silent MP3s; `noop-1s.mp4`, a second of the same MP3 silence in an MP4 track; a VMAP playlist with no ad breaks | made by `redirect_resources.rs` |
| Stand-ins written here | FuckAdBlock and BlockAdBlock that never detect (`nofab.js`, also served as `nobab.js`), `eval()` that runs nothing (`noeval.js`, `noeval-silent.js`), `popads.js`, `prebid-ads.js`, FingerprintJS 2 and 3 that collect nothing (`fingerprint2.js`, `fingerprint3.js`), the AMP boilerplate lifted (`ampproject_v0.js`) | [`rust/webspace_adblock/resources/`](../../../rust/webspace_adblock/resources/), each written from the public documentation of what it stands in for, which its header names along with the behaviour it gives |
| DuckDuckGo's tracker surrogates | stand-ins for Google Analytics (`ga.js`, `analytics.js`, `inpage_linkid.js`, `cx/api.js`), Tag Manager, Publisher Tags, IMA, AdSense, Amazon's ad tags, DoubleClick's ad status, comScore, Chartbeat and Outbrain | `duckduckgo/tracker-surrogates` (Apache-2.0; its files from Mozilla's webcompat shims and uBlock Origin's `google-ima.js` MPL-2.0), taken by `rust/webspace_adblock/build.rs` at the commit it pins |

Each surrogate SHALL be held to the SHA-256 that [`surrogates.tsv`](../../../rust/webspace_adblock/surrogates.tsv) pins beside the names it is served under, and a fetch that fails or a file whose digest differs SHALL fail the build, never leave the pool without it. A build with no network SHALL name a checkout of the pinned commit in `WEBSPACE_SURROGATES_SOURCE`, held to the same digests. Nothing of the upstream tree is committed; its licence file reaches the licences page from the build (LICENSE-003), and its row in `components.tsv` holds the licence and the pin (LICENSE-001).

No resource SHALL come from GPL code: uBlock Origin's own resources, AdGuard's redirects and the surrogates of Privacy Badger and NoScript are not used, and a name is taken from documentation, never from their code. Left out, so that a rule naming one blocks: `nobab2.js`, `hd-main.js` and `popads-dummy.js`, whose behaviour no public documentation states; `click2load.html`, uBlock Origin's click-to-load page, which needs its interface.

A rule naming a resource outside the pool SHALL block the request. The pool SHALL be gated behind a user-facing toggle persisted as `useUboResources` (default: `true`).

#### Scenario: Default on

**Given** the user opens App Settings for the first time
**Then** the "Serve uBO redirect stubs" toggle is on by default

#### Scenario: On → $redirect= returns stub bodies

**Given** the toggle is on
**And** a filter rule contains `$redirect=noopjs` or similar
**When** a matching request is intercepted
**Then** `ContentBlockerService.redirectFor` returns a `data:` URL with the matching body (noop.js, 1x1.gif)
**And** the request is served the stub instead of being dropped

#### Scenario: A surrogate stands in for the library the page expects

**Given** the toggle is on
**And** a filter rule contains `$redirect=google-analytics_analytics.js` or one of its aliases
**When** the page's request for Google Analytics' `analytics.js` is intercepted
**Then** it is served DuckDuckGo's surrogate, which defines `ga` and calls the callbacks the page passed it
**And** every name and alias in the pool serves its body through the engine (`every_name_and_alias_serves_its_body_cb_010`)

#### Scenario: A surrogate's file is not the one pinned

**Given** a file `surrogates.tsv` names is missing at the pinned commit, cannot be fetched, or has another SHA-256
**When** the adblock library builds, online or from `WEBSPACE_SURROGATES_SOURCE`
**Then** the build fails, naming each such file
**And** what the library compiled in is held to the same digests (`each_surrogate_is_the_file_surrogates_tsv_pins_cb_010`)

#### Scenario: A stand-in written here gives the API its header documents

**Given** a script in `rust/webspace_adblock/resources/`
**Then** it is served under its file name (`each_script_in_resources_is_served_under_its_name_cb_010`)
**And** in a page it adds only the globals it stands in for and gives them the documented behaviour (`test/js/redirect_scripts.test.js`)

#### Scenario: A resource outside the pool blocks

**Given** the toggle is on
**And** a filter rule names a `$redirect=` resource the pool does not hold
**When** a matching request is intercepted
**Then** `redirectFor` returns null
**And** the request is blocked with the empty-body response

#### Scenario: Off → $redirect= rules become plain blocks

**Given** the toggle is off
**When** a matching request is intercepted
**Then** `redirectFor` returns null
**And** the interceptor falls through to the empty-body block response

#### Scenario: Toggle flips engine without app restart

**Given** the user flips the toggle
**Then** `setUseUboResources` persists the value
**And** `_clearEngineCache` deletes the serialized blob (the cached engine was built with the old uBO flag)
**And** `_rebuildEngine` runs, reinstantiating the engine with the new flag
**And** subsequent decisions reflect the new flag

#### Scenario: Toggle greyed out on unsupported platforms

**Given** the engine library cannot be loaded on this platform
**When** the user opens App Settings
**Then** the "Serve uBO redirect stubs" toggle is disabled
**And** the subtitle reads "Native adblock library not available on this platform"

---

### Requirement: CB-011 - Settings Backup Round-Trip

The `useUboResources` preference SHALL round-trip through settings export/import via the `AppPref` registry. The retired `useRustAdblockEngine` toggle SHALL NOT round-trip.

The filter-list selection SHALL also round-trip, as user intent: each
list's `id`, `name`, `url`, and `enabled` flag ride a dedicated
`contentBlockerLists` backup field. Download-side metadata (rule counts,
skipped counts, last-updated timestamps) and the cached rule blobs SHALL
NOT be exported — they are machine state, repopulated by re-downloading
after import. The selection rides a dedicated field rather than the
`AppPref` registry because applying it on import must run
through `ContentBlockerService` (replacing `_lists` and rebuilding the
engine), which the registry's blind pref-write path cannot do.

`exportListSelection()` produces the export entries;
`importListSelection(entries)` applies them, preserving prior
download metadata for any imported `id` that matches a list already
present (its cache file may still be on disk) so the engine rebuild
reuses the existing blob.

#### Scenario: useUboResources preserved across devices

**Given** the user has flipped the toggle off
**When** they export settings and restore on another device
**Then** the imported pref preserves the value
**And** the integrity test in `test/settings_backup_test.dart` exercises this automatically

#### Scenario: Imported useRustAdblockEngine pref is ignored

**Given** an old backup JSON contains `useRustAdblockEngine: false`
**When** the user restores it on a current build
**Then** the key is silently ignored
**And** the engine is loaded as the unconditional default
**And** no warning is required (forward-compat shape: unknown keys ignore)

#### Scenario: Filter-list selection round-trips

**Given** the user has EasyList enabled and a custom list disabled
**When** they export settings and restore on another device
**Then** both lists appear with their enabled/disabled state preserved
**And** the engine rebuilds from whatever cache files are present (none on a
fresh device, so the user re-downloads to activate blocking)

#### Scenario: Download metadata excluded from export

**Given** a filter list has a rule count and a last-updated timestamp
**When** settings are exported
**Then** its exported entry contains only `{id, name, url, enabled}`

---

### Requirement: CB-013 - Imported list ids are path-safe

A filter-list `id` becomes a filename by concatenation (`<id>.txt`) in the
content-blocker cache directory, and an imported backup supplies it verbatim.
`importListSelection` SHALL therefore drop any entry whose `id` does not match
`^[A-Za-z0-9_-]{1,64}$` — the same shape `sanitizedSiteId` enforces for sites.
Every id the app mints (`custom_<base36>`) and every built-in id matches, so
a legitimate backup round-trips unchanged.

The store is guarded independently: `FileStore` implementations SHALL refuse a
name containing `/`, `\` or `..`, so a list id that reached the cache before
this validation existed still cannot address a file outside the directory.

#### Scenario: Traversal id is dropped on import

**Given** a backup whose `contentBlockerLists` contains an entry with
`id: "../../../../evil"`
**When** the user imports that backup
**Then** the entry does not appear in the restored list set
**And** the remaining entries import normally
**And** no later list update can write outside the cache directory

#### Scenario: Store refuses a traversal name whatever the caller passes

**Given** a `FileStore` for the content-blocker cache directory
**When** any read, write, delete or exists call is made with a name
containing `/`, `\` or `..`
**Then** the call throws `ArgumentError`
**And** nothing is created outside the store's directory

---

### Requirement: CB-014 - `$removeparam=` rewrites are validated and main-frame-only

The `$removeparam=` rewrite in `shouldOverrideUrlLoading` cancels the
navigation and issues `controller.loadUrl` on the **top-level** webview,
with a URL the filter engine produced from a page-supplied one. It
SHALL therefore run below the `isForMainFrame` gate, and its result
SHALL be re-checked with `ExternalUrlParser.isLoadableWebUrl` before it
is loaded. Same contract as CURL-014 / CURL-015 for ClearURLs, which the
rewrite sits directly beneath.

#### Scenario: A subframe navigation cannot drive a top-frame load

**Given** a cross-origin iframe navigates to a URL a `$removeparam=` rule
rewrites
**When** `shouldOverrideUrlLoading` fires with `isForMainFrame == false`
**Then** the navigation is allowed in place and no `loadUrl` is issued

#### Scenario: A non-http(s) rewrite result is not loaded

**Given** the engine returns a rewritten URL whose scheme is not `http`
or `https`
**When** the rewrite block runs on a main-frame navigation
**Then** no `loadUrl` is issued and the original navigation proceeds

---

### Requirement: CB-012 - Engine Blocks Reach the Site's Blocking Log

Every network block the engine decides SHALL reach the site's block stats as
an `abp` verdict through `DnsBlockService.recordVerdict`, on every consult
path: the Dart paths, which all take their verdict from `BlockDecision.decide`
and record it with `judgeAndRecord` (navigations, popups, `blockCheckBatch`,
the PerformanceObserver batch, page-icon fetches), and the Android native
interceptor's drained block events, every repeat a drain folds counted.

The developer tools SHALL read those stats alone and keep no count of engine
decisions of their own, so the Blocking log (DNS-014), the stats banner and
the protection report cannot disagree about what the engine blocked. A
request the DNS blocklist already blocked is DNS's; the engine is asked about
it only to mark it as one the filter lists also stop (CB-003, "Source
attribution when DNS + ABP both match").

The unit of every count SHALL be one request the page made, counted once,
where its outcome is known:

| Outcome | Counted by |
|---|---|
| goes out (allowed) | Android: the native interceptor. WebKit: the resource observer, once per resource the page loaded, the top frame's own document included |
| a navigation stopped | the navigation check that stops it (`judgeNavigation`), which counts nothing it lets go ahead |
| blocked in the page before it is sent (WebKit) | the page interceptor's ask, or its report of a block its host cache answered (`countsForPage`) |
| blocked by WebKit's content rule lists | WebKit's report where there is one (CB-023), else the page interceptor's ask about an element WebKit had already issued, counted only for a verdict the rule lists share (they hold the filter lists, not the DNS list), or a load error on such an element no ask covered |
| blocked natively (Android) | the native interceptor |

So `allowed` equals the requests that went out, and `blocked` the requests
made less those. A count that disagrees with what a server saw arrive is a
bug, held by `integration_test/block_accounting_test.dart` on every engine CI
runs, whose list of known gaps only shrinks.

History: a second set of counters kept by `ContentBlockerService` for an ABP
tab of their own fell behind the site's stats on every consult path added
without them, and was removed for it
([BUG-004](../../../docs/bugs/004-abp-devtools-undercount.md)).

#### Scenario: An Android native engine block reaches the log

**Given** the native interceptor drains an `abp`-sourced block event with `count: k`
**Then** the site's `blockedByAbp` advances by `k`
**And** the Blocking log shows one row tagged ABP, with its ABP filter chip counting `k`

Test: `test/dev_tools_copy_test.dart`, "an engine block drained from Android
reaches the log as ABP"; the report's side in
`test/block_stats_integration_test.dart`.

#### Scenario: A DNS block the filter lists would also stop is shown as such

The DNS list is asked first and takes the credit, so on its own the ABP count
says only what ABP caught beyond the DNS list, not how far the filter lists
reach.

**Given** the site keeps content blocking on and a request is on the DNS blocklist
**When** the engine would have blocked it too
**Then** the verdict is a DNS block marked `alsoAbp` (Android's block event carries `alsoAbp: true`)
**And** it counts once, against DNS, in the site's stats, the banner and the protection report
**And** the Blocking log tags its row "DNS, also ABP", and the ABP filter chip takes it in and counts it (`DnsStats.stoppedBy`)
**And** with content blocking off, the engine is not asked

Test: `test/block_decision_test.dart`, "a request both lists block counts
against DNS, marked as one ABP stops too"; `test/dns_stats_test.dart`;
`test/dev_tools_copy_test.dart`, "a DNS block ABP would also stop is tagged
with both"; `SiteEventInboxTest.aDnsBlockSaysWhetherTheEngineWouldStopItToo`;
the Android interceptor's own decision, with a fake engine, in
`InterceptorDecisionTest` (DNS alone, DNS also ABP, an engine block with its
request, the engine never asked with content blocking off).

#### Scenario: An ABP row names the request its rule matched

A filter rule matches a URL, not a host, so a row naming only the host reads
as a block of the whole domain when one path on it was blocked.

**Given** the engine blocks `https://api.example.com/_private/stats` while other requests to `api.example.com` go out
**Then** the Android interceptor's block event carries the request the engine judged (`url`, `sourceUrl`, `requestType`), and each blocked URL is its own event in a drain
**And** every platform records an ABP verdict on a URL with that request (`DnsLogEntry.matched`)
**And** the Blocking log row reads `xmlhttprequest https://api.example.com/_private/stats`, while the allowed requests stay one row per host
**And** a DNS block or an allowed request is never logged with a URL, since its verdict is the host's (an assert in `DnsStats.record`)
**And** the protection report still names the host alone (STATS-008), so no path or query reaches its encrypted store

Test: `test/dns_stats_test.dart`, "an ABP block keeps the request its rule
matched" and "a DNS verdict cannot name a matched request";
`SiteEventInboxTest.anAbpBlockNamesTheRequestItsRuleMatched`;
`test/block_stats_integration_test.dart`, "an ABP block drained with its URL
is named by its host alone".

#### Scenario: The counts add up to what arrived

**Given** a page served from a loopback server whose every request is declared (its document, parsed and appended sub-resources, fetches, some the filter lists block, some on a host the DNS list names, one both stop)
**When** the page has loaded in a site's webview with both blockers on
**Then** the site's `allowed` equals the requests the server received
**And** `blocked` equals the requests the page made less those received
**And** `blockedByDns`, `blockedByAbp` and the DNS blocks the filter lists also stop equal the declaration's

Test: `integration_test/block_accounting_test.dart` (the Android emulator tier
`scripts/run_android_block_accounting_tests.sh`, and the Linux and macOS
desktop jobs).

#### Scenario: Each request counts once on WebKit

**Given** the WebKit page interceptor asks the app about a request
**Then** a verdict that lets it go counts nothing at the ask, since the resource observer counts it where it loads
**And** a block made before the request went out counts at the ask, and a repeat its host cache answers counts through `blockRecordBatch`
**And** a request WebKit had already issued counts as blocked only for a filter-list verdict, and not at all where WebKit reports its blocks itself
**And** a load error the page saw counts only when a list names the request and no ask covered it, so one that fires before the observer asks is left to the ask
**And** each ask names the request's type in the engine's words, so a rule limited to scripts or images is judged as WebKit judges it

Test: `test/block_decision_test.dart`, "countsForPage"; `test/js/block_interceptor_shim.test.js`;
that a navigation counts only when stopped, `test/webview_controller_lifetime_test.dart`,
"an allowed navigation counts nothing".

#### Scenario: A Dart path cannot ask the engine outside the funnel

**Given** a Dart path that needs to know whether the engine blocks a request
**Then** it asks `BlockDecision.decide` through `_LiveBlockLists`, whose verdict `judgeAndRecord` records
**And** a direct call of `ContentBlockerService.isBlocked` or `isHostBlocked` elsewhere fails `test/js/block_verdict_funnel.test.js`

---

### Requirement: CB-015 - Per-Site Filter-List Mask

Each site SHALL have a `disabledFilterLists` setting (default: empty) naming
filter list ids the site opts out of. It is a mask over the app-wide
selection: a list not enabled in App Settings is not in the engine at all, so
naming it here does nothing.

The mask SHALL be carried by the rules, not by the decision path. At engine
build time each masked list's text is rewritten with adblock-rust's own domain
scoping by
[`scopeRulesAwayFromHosts`](../../../lib/services/filter_list_mask.dart):

- network rules gain `$domain=~<host>`, merged into an existing `domain=` or
  `from=` option rather than appended as a second one, which would replace it;
- cosmetic rules gain `~<host>` in their domain list.

One engine therefore answers every site, and no per-request work consults the
mask. The rewrite MUST classify rules the way adblock-rust 0.13 does — the
LAST `$` opens the option list, options split on `,`, and
`detect_filter_type`'s comment and cosmetic tests decide the shape — because a
rule the rewrite mis-parses is silently dropped rather than visibly wrong.

`<host>` is the site's registrable host, which is what `$domain=` matches
against. Negated domains cover subdomains, so `example.com` covers
`www.example.com`.

The mask SHALL be persisted (`content_blocker_list_masks`) so the first engine
build of a launch already carries it — otherwise every launch parses the whole
rule set twice. It is derived from the sites and rewritten whenever they are
saved, so a stale copy self-heals.

Rebuilding is the cost of a mask change, so the mask SHALL be re-applied only
when it actually differs from the one in force.

**Left global by design.** Three rule shapes SHALL NOT be scoped, because
scoping them changes what they do for every site rather than exempting one:

- `$badfilter` — it cancels another rule by matching its options, so an added
  `$domain=` breaks the cancellation everywhere;
- cosmetic unhide (`#@#`, `#@?#`, `#@$#`, `#@%#`) — adblock-rust rejects a rule
  that is both an unhide and domain-negated (`DoubleNegation`) and drops it;
- generic scriptlet, procedural and action rules (`##+js(...)`,
  `##sel:remove()`, `#?#...`) — a generic rule with only negated hostnames goes
  on applying elsewhere *only* for plain hides (`hidden_generic_rule`); for
  these shapes it would apply nowhere. Generic procedurals also ride the
  synthetic-host backfill, which is queried once for every site.

Archive-tier sites SHALL carry no mask (ARCH-006): the rewrite changes the
shared engine cache blob, whose contents must not vary with whether an archive
is open.

The iOS/macOS interceptor's prefilter is derived from the same rewritten text,
so `parseAbpNetworkPrefilter` SHALL strip a rule's options before classifying
it. A regex rule reads as a regex only by its trailing `/`, and every masked
rule now carries a `$domain=` after it: classified as a plain pattern, a regex
would be tokenized on a literal it does not guarantee, and the prefilter would
hard-allow a request the engine blocks.

#### Scenario: A masked regex rule still forces a round-trip

**Given** a masked list carries a regex network rule
**When** the interceptor prefilter is rebuilt
**Then** the rule contributes no token
**And** the prefilter reports untokenizable rules, so a host-Bloom miss still
round-trips to the engine

#### Scenario: A site switches one list off

**Given** EasyList and EasyPrivacy are enabled app-wide
**And** a site switches EasyList off
**When** that site's page requests a URL only an EasyList rule blocks
**Then** the request is allowed
**And** the same request is still blocked on every other site
**And** EasyPrivacy still applies to the site

#### Scenario: The negation reaches subdomains

**Given** a site on `example.com` masks a list off
**When** a page on `www.example.com` requests a URL that list blocks
**Then** the request is allowed

#### Scenario: An already-scoped rule keeps its scoping

**Given** a masked list carries `||ads.example^$domain=news.example`
**Then** the rule still applies on `news.example`
**And** it applies on neither the masked site nor anywhere else it did not
before

#### Scenario: A masked generic hide stays generic

**Given** a masked list carries `##.ad-banner`
**Then** the selector is still hidden on other sites through the generic
class/id scanner
**And** on the masked site it comes back as an exception, so the scanner drops
it

#### Scenario: Android sub-resources carry the mask

**Given** a site masks a list off
**When** its page fetches a sub-resource on Android
**Then** the native engine, which is fed the same rewritten rules, allows it

#### Scenario: A mask that did not change costs nothing

**Given** the sites are saved with no change to any site's list selection
**Then** the engine is not rebuilt

---

### Requirement: CB-016 - Local Filter Lists

Users SHALL be able to write a filter list in the app instead of pointing at a
URL, for rules one site or platform needs that no published list carries. A
local list is a `FilterList` whose `rules` field is non-null; its `url` is
empty.

- `addLocalList(name, rules)` creates it enabled and rebuilds the engine at
  once; there is nothing to download.
- `updateLocalList(id, name, rules)` edits it in place.
- `downloadList` returns false for it and `downloadAllLists` skips it.
- `_rebuildEngineInner` takes its text from `rules`, not the cache directory,
  so it passes through the same CB-015 mask rewrite as any other list.
- The rules persist inside the `content_blocker_lists` entry, not as a cache
  file: they are user intent, and nothing can re-fetch them.

This amends CB-011: a local list's export entry SHALL also carry `rules`, and
`importListSelection` SHALL restore it as a local list. Download lists still
export `{id, name, url, enabled}` only.

List ids are minted from the current millisecond; minting SHALL step past an
id already in the registry, since two lists added within one millisecond
would otherwise share an id and one cache file.

#### Scenario: Write a local list

**Given** the user taps "Write Local List" and enters a name and
`||ads.example^`
**When** they tap Add
**Then** the list appears enabled with its rule count
**And** `ads.example` is blocked without any download

#### Scenario: Edit a local list

**Given** a local list exists
**When** the user edits its rules and saves
**Then** the engine is rebuilt from the new text
**And** rules removed from the text no longer block

#### Scenario: A local list survives a backup

**Given** a local list and a download list
**When** settings are exported and imported on another device
**Then** the local list is restored with its rules and blocks immediately
**And** the download list's entry carries no rules

#### Scenario: A site masks a local list

**Given** a local list is enabled
**When** a site switches it off in its Content Blocker settings
**Then** its rules do not apply on that site (CB-015)

---

### Requirement: CB-017 - uBO Pre-Parser Directives

adblock-rust 0.13 reads every line starting with `!` as a comment, so it
implements neither `!#include` nor `!#if`. uBlock Origin's own lists depend
on both: `filters.txt` holds a quarter of its rules and pulls the rest in from
ten sublists. The app SHALL resolve both directives before the engine sees a
list, in [`filter_list_preparser.dart`](../../../lib/services/filter_list_preparser.dart),
so a list written for uBO resolves as it does there:

- **`!#if` / `!#else` / `!#endif`** test the tokens uBO lists use (`env_`,
  `ext_`, `cap_`, `adguard_`) joined by `!`, `&&` and `||`, `&&` binding
  tighter, grouped by parentheses. A block whose expression does not parse or
  names an unknown token is kept, both branches. An unknown `cap_` token is
  false.
- **The environment** names the engine the rules run in: `ublock` always
  (the engine takes uBO syntax and scriptlets), `chromium` on Android,
  `safari` on the WebKit hosts (iOS, macOS, Linux WPE), `mobile` on Android
  and iOS.
- **Pruning** happens at engine build time, before the CB-015 mask rewrite, so
  a list is stored whole and the environment is applied where it runs.
- **`!#include`** is expanded at download time, recursively, each path
  resolved against the directory of the list that names it. An
  include inside a false `!#if` is not fetched, an absolute URL, a path from
  the host's root or one containing `..` is refused, and a sublist is fetched
  at most once. A
  percent-encoded dot and a backslash are refused as well, since a server may
  decode either into a climb out of the directory.
- **A sublist that cannot be fetched fails the whole download**:
  nothing is cached and the list keeps its previous state. A list may name at
  most 64 sublists.

#### Scenario: uBO's main list arrives whole

**Given** the user adds `https://ublockorigin.github.io/uAssets/filters/filters.txt`
**When** it is downloaded
**Then** its ten `!#include` sublists are fetched from the same directory
**And** their rules reach the engine

#### Scenario: A branch for another browser is dropped

**Given** a list carries `!#if env_firefox` ... `!#else` ... `!#endif`
**When** the engine is built on Android
**Then** the `!#else` branch is compiled and the Firefox branch is not

#### Scenario: An include that leaves the directory is refused

**Given** a list carries `!#include ../other.txt` or an absolute URL
**When** it is downloaded
**Then** the path is not fetched

#### Scenario: A missing sublist fails the list

**Given** a list includes a sublist that answers 404
**When** it is downloaded
**Then** the download reports failure and no partial list is cached

---

### Requirement: CB-018 - uBlock Origin Backup Import

The user SHALL be able to import the backup file uBlock Origin's dashboard
saves (`my-ublock-backup_*.txt`), from App Settings > Content Blocker. The
file is accepted on the same test uBO's own restore applies: an object with
`userSettings`, a trusted-site list (`whitelist` array or the older
`netWhitelist` string) and a list selection (`selectedFilterLists` or the
older `filterLists` map). The parser and planner are pure Dart, in
[`ubo_backup_import.dart`](../../../lib/services/ubo_backup_import.dart).

What maps:

- **Filter lists.** A key the app already has as a list id (`easylist`,
  `easyprivacy`, `fanboy-social`) enables that list rather than adding uBO's
  mirror of it. Other keys resolve to a URL through uBO's `assets.json`,
  fetched through the outbound proxy at import time and never committed. A
  URL entry (a list the user imported into uBO) is added as is. A key that
  cannot be resolved, because the registry is unreachable or uBO retired it,
  is reported, not guessed.
- **My filters** (`userFilters`) become one CB-016 local list, named "uBlock
  Origin: My filters" in the UI locale, enabled when the backup selects
  `user-filters`. A later import replaces that list's rules instead of adding
  a second one.
- **Trusted sites** that name a whole host (`example.com`,
  `https://example.com/*`) switch the content blocker off on the app-tier
  sites on that host or its subdomains, as uBO's hostname directive covers
  subdomains: each becomes the site's own off, which wins over its
  Tracking Protection (ETP-002). Every archive-tier site is left alone
  (ARCH-006). The affected webviews are recreated so the change applies at
  once.

What does not map, and is counted in the confirmation dialog: trusted-site
directives narrower or wider than a host (a path, a regex), trusted hosts
with no matching site here, and uBO's dynamic filtering, URL rules and
per-site switches beyond uBO's own defaults.

Nothing is applied until the user confirms a dialog that lists all of the
above. After confirming, every list the import added or enabled that has no
download yet is downloaded, with CB-017 applied.

#### Scenario: Moving from uBO

**Given** a uBO backup selecting `user-filters`, `ublock-filters`, `easylist`
and one imported URL, with `news.example` trusted
**When** the user imports it and confirms
**Then** EasyList is enabled, uBlock filters and the URL are added and
downloaded, the user's filters become an enabled local list
**And** the content blocker is off on the News site

#### Scenario: A narrower trust is reported, not widened

**Given** a backup trusting `https://docs.example/private/page`
**Then** the dialog counts it under "Not imported"
**And** no site's content blocker changes because of it

#### Scenario: Not a uBO backup

**Given** the user picks a WebSpace settings backup or any other file
**Then** a snackbar says the file is not a uBlock Origin backup
**And** nothing changes

---

### Requirement: CB-019 - Early cosmetic CSS never becomes the document root

The early `<style>` SHALL be inserted under the document's root element,
never into the `Document` itself. The `onLoadStart` copy can run after a
navigation commits and before the parser has made `<html>`, which happens
whenever the server sends its headers before its body. On such a document
the shim SHALL wait for the root and insert the `<style>` then, unless a
copy is already there. A node appended to the `Document` becomes its root,
and the parser then drops the page's `<html>` and everything under it
([BUG-031](../../../docs/bugs/031-content-blocker-style-becomes-document-root.md)).

#### Scenario: The shim lands before the parser has made <html>

**Given** a page whose server sends its headers before its body
**And** the early CSS shim runs after the navigation commits, before any of
the body is parsed
**When** the body arrives
**Then** the document's root is the page's `<html>`, with its `<body>`
**And** the shim's `<style>` is inside it

#### Scenario: The document-start copy got there first

**Given** the `onLoadStart` copy is waiting for the root
**When** the root appears and the DOCUMENT_START copy inserts its `<style>`
**Then** the waiting copy inserts nothing

#### Scenario: No shim becomes the root

**Given** any script in `lib/js`, run with its sample config
**When** it runs on a document that has no root element
**Then** the document still has no root element afterwards

---

### Requirement: CB-020 - WebKit content rule lists (iOS, macOS and Linux)

iOS, macOS and Linux webviews SHALL attach the network rules of the enabled
filter lists as compiled WebKit content rule lists whenever the site's content
blocker runs, so WebKit blocks a request before it is sent, including the requests the page's own HTML
starts before the page interceptor sees them. The lists are converted by
adblock-rust (`ws_filters_to_content_rule_lists`) from the same rules text the
engine parses, compiled once per rule set into the store this host's webviews
attach from, and found again by name on later launches; a webview only names them
(`contentRuleListIdentifiers`, a setting of the webview fork). The page
interceptor and the cosmetic pass keep running: the lists carry no cosmetic
rules, redirects, `$csp`, `$removeparam` or scriptlets, and WebKit reports no
match back to an App Store build (a direct build can ask it to, CB-023). No switch gates them: Linux ran them behind an Experimental switch
(DEVTOOLS-011) until they graduated, and its stored value is no longer read.

The rule set is named by the head of the engine inputs key, so a change of
enabled lists, of their per-site masks, or of the app build names a new set.
Implementation: `planRuleLists` (`content_rule_list_engine.dart`) decides,
`ContentRuleLists` (`content_rule_lists.dart`) runs the plan against the store
`MethodChannelContentRuleListStore.here` names: on iOS and macOS the Runner's
`ContentRuleListPlugin`, which compiles into `WKContentRuleListStore.default()`;
on Linux the webview fork's own store, since WPE has no default one and only the
fork opens the store its webviews read.

#### Scenario: Only network rules, under WebKit's cap

**Given** enabled lists whose network rules convert to more than 150,000 WebKit rules
**When** the rules are converted
**Then** they are split into lists of at most 150,000 rules
**And** each list holds a slice of the block rules followed by every exception rule
**And** no list holds a cosmetic rule
**And** no list holds a `$method` rule (a WebKit rule without a method trigger blocks every method, and WebKit before 7622 ignores that trigger)

#### Scenario: Warm launch reads no rules

**Given** WebKit's store holds every list of the current rule set
**When** the engine is rebuilt at launch
**Then** the lists are attached by name
**And** the rules text is neither read nor converted

#### Scenario: A new rule set compiles once, off the page's way

**Given** the store lacks a list of the current rule set
**When** the engine is rebuilt
**Then** the rules are converted on a background isolate and each list compiled into the store, one set at a time
**And** a change made while a set compiles waits for it, and of the changes that waited only the newest set compiles: WebKit parses a list on the main thread as its compile starts, half a second for the default lists on WPE
**And** until the set is compiled, webviews created keep the set attached before it, or after a launch a complete set of ours already in the store, so a recompile never leaves them with no list
**And** webviews created after it attach every list of the set
**And** our lists of other rule sets are removed from the store, and lists we did not name are left alone

#### Scenario: A refused list leaves nothing half attached

**Given** WebKit refuses to compile one list of a set
**When** the compile fails
**Then** the lists of the set already compiled are removed
**And** webviews attach no list

#### Scenario: Per-site off

**Given** a site with the content blocker off
**When** its webview is created
**Then** its `contentRuleListIdentifiers` is empty

#### Scenario: Every WebKit host attaches without developer mode

**Given** an iOS, macOS or Linux build with developer mode off and a site with the content blocker on
**When** its webview is created after the rule set is in the store
**Then** it attaches every list of the set
**And** the Experimental group offers no WebKit content blocking switch

#### Scenario: Linux compiles into the webview plugin's store

**Given** the Linux app
**When** a rule set is compiled
**Then** it goes into the webview fork's `WebKitUserContentFilterStore` over the fork's store channel
**And** a webview created after it attaches the set by name before its first load

#### Scenario: Settings updates keep the lists

**Given** a webview with lists attached by name
**When** the app updates its settings (JavaScript switch, text zoom) with the same identifiers and no `contentBlockers`
**Then** the webview keeps its lists

---

### Requirement: CB-021 - A List Change Lands Whole

Every change to the set of filter lists (add, edit, remove, toggle, a backup's
list selection, a uBO import) and its save SHALL run one at a time. A download
SHALL fetch outside that turn and land inside it: its text and metadata go to
the list of the same id and URL in the set as it is then, or nowhere, so an
import or a removal made while it fetched is never undone and no list the set
no longer has gets a file. A list file SHALL be written beside its name and
renamed over it, so a kill mid-write leaves the old file or the new one and an
engine is never built from a list cut short.

A stored list entry without a string id, name and URL SHALL be dropped, and a
wrong-typed optional field read as absent. The service's launch read SHALL end
in one of three states, pending, ready or unreadable; a page that wants the
content blocker may start loading once it is ready or unreadable, and an
unreadable one blocks nothing and reads as not configured.

#### Scenario: A list removed while it downloads

**Given** a filter list is downloading
**When** the user removes it before the download ends
**Then** the download lands nothing: no file, no rules, no entry

#### Scenario: An import replaces the set while a list downloads

**Given** a filter list is downloading
**When** a backup's list selection replaces the set, keeping that list's id and URL
**Then** the download lands on the imported entry, with its date and rule count
**But** when the import gives the id another URL, the download lands nothing

Tests: `test/filter_list_preparser_test.dart` ("a download whose list changed while it fetched"), `test/file_store_test.dart`, `test/content_blocker_service_test.dart` ("an entry a wrong type would break reads as absent, not a throw").

### Requirement: CB-022 - A Site's Service Workers Through Its Blockers (Android)

A service worker's requests reach the service worker controller of the
WebView profile it runs in, never a webview's client, so the interceptor each
site webview runs never sees them. Where each site has its own container (a
WebView profile, `MULTI_PROFILE`), each attach of a site's webview SHALL give
the site's profile a service worker client that is the interceptor of that
webview, with that profile's service workers let onto the network. A
worker's request then meets the site's own DNS level, filter lists and
LocalCDN, as a request of its pages does, counts in the site's report, and
follows a later change of those settings. The client SHALL be in place
before the network opens. A webview in the default profile is left to the
app-wide block made at launch.

Each attach SHALL log whether the profile's service workers had the network
before it, which tells whether the app-wide block at launch reaches a site's
container.

This was an Experimental switch (DEVTOOLS-011), Service workers through
blockers, which defaulted off; it graduated, and runs with developer mode on
or off. The switch's pref (`experimentalServiceWorkers`) is no longer read.

#### Scenario: A worker's tracker request is blocked at the site's level

**Given** a site with a container, at a DNS level that names `tracker.example`
**When** the site's service worker fetches `https://cdn.tracker.example/x`
**Then** the request is blocked and counted as a DNS block for that site
**And** a request to a host the level does not name goes out

#### Scenario: A reattach hands the workers to the new view

**Given** a site's profile whose workers go through its webview's interceptor
**When** the site's webview is rebuilt and attaches again
**Then** the workers' requests meet the new view's interceptor
**And** the log says whether its service workers had the network

Tests: `android/app/src/test/kotlin/org/codeberg/theoden8/webspace/ServiceWorkerBlockersTest.kt`.


### Requirement: CB-023 - WebKit's Own Block Reports (Experimental, Direct Builds)

An iOS or macOS build made with `--flavor direct` SHALL be able to count each
request one of the app's content rule lists (CB-020) blocks as WebKit itself
reports it, which covers what the page interceptor never sees: loads a
stylesheet starts, beacons, workers, the parser's preloads. WebKit reports
through `_webView:contentRuleListWithIdentifier:performedAction:forURL:`, a
navigation delegate method Apple does not publish, so:

- the Runner compiles the code (`ios/Runner/WebKitBlockReports.swift`, both
  Runners) only into the `-direct` configurations (`WEBSPACE_DIRECT`), and a
  build for either App Store carries no part of it;
  `scripts/check_webkit_block_reports.sh` checks a built app, in CI and in
  `sign_macos.sh mas`, and `test/js/webkit_block_reports_build.test.js` holds
  the Swift, the Xcode projects and both checks to each other;
- it runs only while developer mode and its Experimental switch are on
  (DEVTOOLS-011), read once at launch (`WebKitBlockReports.start`), so every
  page of a run counts one way.

The method is added to the webview plugin's view class as the Runner
creates its plugins, before any view sets itself as its own navigation
delegate, since WebKit asks then, once, whether the delegate answers it. It
counts `blockedLoad` actions of the app's own lists (`wcrl-`), a URL's loads
being its calls over the lists that reported it (WebKit calls once per list
that acted), and hands them to the page interceptor, which passes them to the
app beside its own reports (`blockRecordBatch`, `why: webkit`).

#### Scenario: A reported block counts once, in the site's order

**Given** WebKit reports a URL one of the app's lists blocked
**Then** it counts once against DNS when the DNS list names it, marked as one the filter lists also stop, else against the filter lists, under the first request type one of their rules matches (`BlockDecision.reported`)
**And** a URL no list names counts nothing, so a page that calls the hand-off itself records no block a list did not make
**And** the page interceptor counts no ask about an element WebKit had already issued and reports no load errors, which the report counts instead

Test: `test/block_decision_test.dart`, "BlockDecision.reported";
`test/js/block_interceptor_shim.test.js`, "where WebKit reports its blocks";
the reports-to-loads count (`WebKitBlockedLoads`, a file of its own with no
WebKit, compiled into every build), `ios/RunnerTests/WebKitBlockedLoadsTests.swift`,
run headlessly under XCTest on any Swift toolchain by `tool/swift_tests/run.sh`
(CI's validate job) and in Xcode. The hook itself runs only on a device.

#### Scenario: An App Store build carries none of it

**Given** an iOS or macOS build made without `--flavor direct`
**Then** the Runner's binary does not contain the method's name
**And** `reportBlocks` answers false, so the switch is not offered and the pages count as without it

Test: `test/js/webkit_block_reports_build.test.js`; on the built apps,
`scripts/check_webkit_block_reports.sh` in the Apple CI job.

## Implementation Details

### Architecture: Why Not flutter_inappwebview ContentBlocker

The `flutter_inappwebview` plugin provides a `contentBlockers` parameter on `InAppWebViewSettings` that maps to platform-specific implementations:

- **iOS/macOS (WebKit):** Rules compiled into `WKContentRuleList` bytecode. Performant but the rule format is Apple-specific JSON, not ABP.
- **Android (no native API):** The plugin runs O(n) regex per resource in `shouldInterceptRequest` and applies CSS with an 800ms `Handler.postDelayed`. Times out on 30K+ rules and misses dynamic SPA content.

Our implementation routes everything through `adblock-rust` and the page-side cosmetic shim, giving identical semantics across platforms.

### ContentBlockerService Singleton

```dart
static ContentBlockerService? _instance;
static ContentBlockerService get instance => _instance ??= ContentBlockerService._();
```

Key methods (all engine-backed):
- `isBlocked(url, sourceUrl, requestType)` — engine's `shouldBlock`
- `isHostBlocked(host)` — synthesises `https://<host>/` and asks the engine
- `redirectFor(url, ...)` — engine's `$redirect=` lookup; null when no rule fires
- `rewrittenUrl(url, ...)` — engine's `$removeparam=` lookup
- `cspFor(url, ...)` — engine's `$csp=` lookup
- `getEarlyCssScript(pageUrl)` — domain-scoped hides via `cosmeticResources(pageUrl).hide_selectors`
- `getCosmeticScript(pageUrl)` — same `<style>` tag; no JS-side text rules (engine emits procedural actions instead)
- `proceduralActionsFor(pageUrl)` — engine's `cosmeticResources(pageUrl).procedural_actions`
- `genericCosmeticSelectorsFor({pageUrl, classes, ids})` — engine's `hiddenClassIdSelectors` with merged exceptions

### Default Filter Lists

| Name | URL |
|------|-----|
| EasyList | `https://easylist.to/easylist/easylist.txt` |
| EasyPrivacy | `https://easylist.to/easylist/easyprivacy.txt` |
| Fanboy's Social | `https://easylist.to/easylist/fanboy-social.txt` |
| Fanboy's Annoyance | `https://easylist.to/easylist/fanboy-annoyance.txt` |

All licensed under GPL-3.0 / CC BY-SA 3.0 (dual-licensed, used under CC BY-SA 3.0).

### Storage

- Filter list files: `<cache>/content_blocker_cache/<id>.txt`
- Engine cache: `<cache>/content_blocker_cache/.engine.bin` + `.engine.prefilter` (interceptor prefilter, JSON) + `.engine.meta` (hash of the build inputs, written last)
- List metadata: SharedPreferences key `content_blocker_lists` (JSON string)

### Hook Point in WebView

```dart
shouldOverrideUrlLoading: (controller, navigationAction) async {
  final url = navigationAction.request.url.toString();
  if (isCaptchaChallenge(url)) return ALLOW;
  if (config.dnsBlockEnabled && DnsBlockService.instance.isBlocked(url)) return CANCEL;
  if (config.contentBlockEnabled && ContentBlockerService.instance.isBlocked(url)) {
    return CANCEL;
  }
  // ClearURLs processing...
}
```

### Cosmetic Script Injection

Two-phase injection:

1. **DOCUMENT_START** (`initialUserScripts` + `onLoadStart`): `<style>` tag with engine-supplied domain-scoped selectors as `display: none !important`. Prevents flash of unstyled content. The `onLoadStart` copy can run before `<html>` exists, so the shim waits for the root (CB-019).
2. **onLoadStop**: re-asserts the same `<style>` tag (idempotent). Selector hides are owned entirely by the CSS engine; the procedural shim runs separately for `:has-text()` / `:upward()` / `:remove()` rules emitted by the engine.

Late-added or class-flipped elements hide reactively without any JS sweep.

### WebViewModel Integration

`contentBlockEnabled` field on `WebViewModel`:
- Constructor default: `true`
- Serialized to JSON as `'contentBlockEnabled'`
- Deserialized with `?? true` fallback for backward compatibility
- Passed through to `WebViewConfig.contentBlockEnabled`
- Propagated to nested InAppBrowser via `launchUrlFunc`

---

## Files

### Created
- `lib/services/content_blocker_service.dart` — Singleton service: list management, download, cache, engine instantiation, public API surface
- `lib/services/filter_list.dart` — a filter list entry, its JSON, and which default lists an install is offered
- `lib/services/adblock_engine.dart` — Dart FFI wrapper around `webspace_adblock`
- `rust/webspace_adblock/` — Rust crate wrapping `adblock-rust` (Brave) with cbindgen-generated C header
- `lib/services/content_blocker_shim.dart` — Pure-Dart builders for the early-CSS and cosmetic JS shims
- `lib/services/generic_cosmetic_shim.dart` — Page-side class/id scanner
- `lib/services/procedural_cosmetic_shim.dart` — Page-side runner for engine-emitted procedural actions
- `lib/services/content_rule_list_engine.dart` — CB-020: which compiled WebKit content rule lists to attach, compile or drop
- `lib/services/content_rule_lists.dart` — CB-020: runs that plan against this host's store: the Runner's `ContentRuleListPlugin` on iOS and macOS, the webview fork's store channel on Linux
- `ios/Runner/ContentRuleListPlugin.swift` — CB-020: compiles, lists and removes rule lists in WebKit's default store; both Apple Runners compile it
- `openspec/specs/content-blocker/spec.md` — This specification

### Modified
- `lib/web_view_model.dart` — Added `contentBlockEnabled` field, serialization, pass to WebViewConfig
- `lib/services/webview.dart` — Added `contentBlockEnabled` to WebViewConfig, domain block hook in `shouldOverrideUrlLoading`, cosmetic + procedural shim injection
- `lib/services/dns_block_service.dart` — `BlockSource` enum, `blockedByDns` / `blockedByAbp` counters, DNS-only `getMergedBlockBloom` (ABP lives in the engine)
- `lib/services/web_intercept_native.dart` — `sendDnsDomains`, `sendAdblockEngine`, `isAdblockEngineSupported`
- `android/app/src/main/kotlin/.../WebInterceptPlugin.kt` — DNS host-only fast path, JNI bridge to `adblock-rust` via `AdblockEngineNative`
- `lib/widgets/stats_banner.dart` — Shows banner when either DNS or engine has rules
- `lib/screens/settings.dart` — Per-site Content Blocker toggle
- `lib/screens/app_settings.dart` — Content Blocker list management UI, redirect stubs toggle
- `lib/screens/inappbrowser.dart` — Propagate `contentBlockEnabled` to nested webview
- `lib/main.dart` — `ContentBlockerService.initialize`, change-listener wiring for DNS bloom invalidation, license registration

### Removed
- `lib/services/abp_filter_parser.dart` — Legacy Dart parser; superseded by adblock-rust
- `lib/services/abp_filter_parser_async.dart` — Background-isolate wrapper for the legacy parser
- `lib/settings/app_prefs.dart::useRustAdblockEngine` — Toggle retired; engine is now the unconditional path

---

## Testing

```bash
fvm flutter test test/content_blocker_service_test.dart  # service surface + singleton
fvm flutter test test/adblock_engine_test.dart           # FFI smoke + rule parity
npm run test:js                                          # cosmetic + procedural shim behaviour
npm run test:browser                                     # shims in real Chromium, early CSS at document start
```

### Manual Testing

1. Open App Settings, scroll to Content Blocker section
2. Tap download on EasyList, verify rule count appears
3. Tap "Update All", verify all lists download
4. Open a news site, verify ad slots are hidden before they paint
5. Open LinkedIn, verify "Promoted" posts are hidden (engine procedural `:has-text()` rules)
6. Toggle "Serve uBO redirect stubs" off, reload a tracker-heavy site, verify some tracker scripts now drop instead of returning stubs or surrogates (sites may break — that's the trade-off the user opted into)
7. Open site Settings, disable Content Blocker, reload page, verify ads and promoted content reappear
8. Add a custom filter list via "Add Custom List" dialog, verify it can be downloaded, toggled, and removed
9. Check Licenses page shows "EasyList filter lists (filter data)" + adblock-rust transitive deps
10. Restart app, verify the engine loads from the cached blob (log line `Engine active: ... (cached ...)`)
