# Hagezi DNS Blocklist Domain Blocking

## Status
**Implemented**

## Purpose

Block navigation to ad, malware, and tracker domains at the webview level using curated domain blocklists from the [Hagezi](https://github.com/hagezi/dns-blocklists) project. This is orthogonal to ClearURLs (which strips query parameters) — DNS blocking prevents navigation to entire domains.

## Problem Statement

Many websites load resources from known ad-serving, malware, and tracking domains. Users who value privacy and security should be able to block navigation to these domains entirely. Hagezi maintains curated DNS blocklists at 5 severity levels (~114K–522K domains), providing a well-maintained source of blocked domains.

## Solution

A singleton `DnsBlockService` downloads domain lists from Hagezi mirrors, caches them to disk, and loads them into a `Set<String>` for O(1) lookups. A global severity level slider (0–5) in App Settings controls which list is downloaded. A per-site toggle allows disabling blocking for sites that break. The blocking hook is inserted in `shouldOverrideUrlLoading` before ClearURLs processing.

---

## Requirements

### Requirement: DNS-001 - Blocklist Download with Mirror Fallback

Users SHALL be able to download a DNS blocklist at their chosen severity level. The system SHALL try 3 mirror URLs in order on failure. A mirror SHALL be left only once nothing has come from it for 30 s, never for how long its list takes, so a list of megabytes over a slow route (Tor) is read whole.

#### Scenario: Download blocklist

**Given** the user opens App Settings
**And** selects severity level "Pro" on the slider
**When** the user taps the download button
**Then** the system tries `cdn.jsdelivr.net` first
**And** on success, saves the domain list to disk
**And** parses domains into memory
**And** shows a SnackBar with domain count (e.g., "DNS blocklist updated (392,490 domains)")

#### Scenario: Primary mirror fails

**Given** the primary mirror (`cdn.jsdelivr.net`) returns a non-200 status or sends nothing for 30 s
**When** the download is attempted
**Then** the system tries `gitlab.com/hagezi/mirror` next
**And** then `codeberg.org/hagezi/mirror2` if that also fails

#### Scenario: Over a slow route

**Given** the app-wide proxy is Tor, and a mirror sends its list in parts 20 s apart for 100 s
**When** the download is attempted
**Then** the whole list is read from that mirror

#### Scenario: All mirrors fail

**Given** all 3 mirrors fail
**When** the download is attempted
**Then** a failure SnackBar is shown
**And** any previously cached blocklist remains available

#### Scenario: A mirror answers 200 with something that is not a blocklist

**Given** a mirror returns HTTP 200 whose body parses to fewer than 1000
entries, or whose entries are not bare domains (an error page, a truncated
transfer)
**When** the download is attempted
**Then** the body is discarded without touching the on-disk cache or the
in-memory domain set
**And** the next mirror is tried
**And** if no mirror yields a valid body, the previously cached blocklist
remains available

---

### Requirement: DNS-002 - Severity Levels

The system SHALL support 6 levels (0–5), each corresponding to a specific Hagezi domain list file.

| Level | Name | File |
|-------|------|------|
| 0 | Off | — (clears blocklist) |
| 1 | Light | `wildcard/light-onlydomains.txt` |
| 2 | Normal | `wildcard/multi-onlydomains.txt` |
| 3 | Pro | `wildcard/pro-onlydomains.txt` |
| 4 | Pro++ | `wildcard/pro.plus-onlydomains.txt` |
| 5 | Ultimate | `wildcard/ultimate-onlydomains.txt` |

Upstream publishes the same list in several syntaxes. Only the
`-onlydomains` variant is one bare domain per line, which is what the
parser expects; `wildcard/<level>.txt` prefixes every entry with `*.`
and `adblock/<level>.txt` wraps them as `||domain^`. Upstream retired
the flat `domains/` tree these levels used to point at.

#### Scenario: Level paths track the upstream layout

**Given** the app resolves the file path for any level 1-5
**Then** the path names an `-onlydomains.txt` file
**And** no path refers to the retired `domains/` tree

#### Scenario: Set level to Off

**Given** the user sets the slider to 0 (Off)
**When** the user taps the download button
**Then** the domain set is cleared
**And** the cached file is deleted
**And** the level and timestamp are cleared from SharedPreferences
**And** a SnackBar shows "DNS blocklist disabled"

---

### Requirement: DNS-003 - Blocklist Caching

Downloaded blocklists SHALL be cached on disk and loaded at app startup without network access.

#### Scenario: Load cached blocklist on startup

**Given** a blocklist has been previously downloaded at level 3
**When** the app starts
**Then** the cached domain file is loaded from disk
**And** the domains are parsed into memory
**And** domain blocking is available immediately

#### Scenario: First launch without blocklist

**Given** no blocklist has been downloaded
**When** the app starts
**Then** no domains are loaded
**And** `isBlocked()` always returns false

---

### Requirement: DNS-004 - Domain Matching

The system SHALL block URLs whose host matches a domain in the blocklist, including subdomain matching via domain hierarchy walk-up. Partial string matches SHALL NOT occur. Host extraction SHALL drop a single trailing root dot before the walk-up, on every platform: chromium keeps the FQDN form (`tracker.net.`) in the URL and DNS resolves it identically, while blocklist entries never carry it, so leaving it on makes the walk-up miss every parent and allow the request.

#### Scenario: Exact domain match

**Given** `tracker.net` is in the blocklist
**When** the webview navigates to `https://tracker.net/path`
**Then** navigation is cancelled

#### Scenario: Subdomain blocked by parent

**Given** `tracker.net` is in the blocklist
**When** the webview navigates to `https://sub.tracker.net/path`
**Then** navigation is cancelled (parent domain `tracker.net` is blocked)

#### Scenario: No partial string match

**Given** `tracker.net` is in the blocklist
**When** the webview navigates to `https://mytracker.net/path`
**Then** navigation is allowed (`mytracker.net` is not a subdomain of `tracker.net`)

#### Scenario: Parent domain not blocked by child

**Given** `ads.example.com` is in the blocklist
**When** the webview navigates to `https://example.com/`
**Then** navigation is allowed (only `ads.example.com` and its subdomains are blocked)

#### Scenario: FQDN root dot does not bypass the blocklist

**Given** `doubleclick.net` is in the blocklist
**When** a request is made to `https://ads.doubleclick.net./collect`
**Then** the extracted host is `ads.doubleclick.net`
**And** the request is blocked by the parent-domain walk-up
**And** `https://notdoubleclick.net./x` is still allowed (no partial match)
**And** the same holds for `https://doubleclick.net.:443/x` (port present) and
`https://DoubleClick.NET./x` (mixed case)

---

### Requirement: DNS-005 - Per-Site Toggle

Each site SHALL have a `dnsBlockEnabled` setting that controls whether DNS
blocking is applied: the site's own choice, or null (the default) to follow
its Tracking Protection, which is on for a new site (ETP-002). A
`dnsBlockLevel` setting (default: `null`) controls how strict it is when
applied. The toggle wins: with it off the site blocks nothing regardless of
its level.

Both settings SHALL apply to every request path the site drives — navigation,
the iOS/macOS JS interceptor, and the Android native sub-resource interceptor
(DNS-022) — and SHALL ride the nested-webview config so a cross-domain link
inherits them.

#### Scenario: Disable DNS blocking for a site

**Given** a site has DNS blocking disabled in its settings
**When** the site navigates to a blocked domain
**Then** navigation is allowed

#### Scenario: Default follows Tracking Protection

**Given** a new site is created
**Then** `dnsBlockEnabled` is null
**And** the site blocks, since its Tracking Protection is on

#### Scenario: Default level follows the app-wide one

**Given** a new site is created
**Then** `dnsBlockLevel` defaults to `null`
**And** the site blocks at whatever level App Settings is on

#### Scenario: Setting persists

**Given** a site has DNS blocking disabled, or a level of its own
**When** the app is restarted
**Then** the setting remains

#### Scenario: Enabling the toggle with no blocklist warns

**Given** no blocklist has been downloaded
**When** the user enables the DNS Blocklist toggle in site settings
**Then** the toggle flips (the setting persists and takes effect once the blocklist is downloaded)
**And** a SnackBar warns that the feature has no downloaded data and points at App Settings
**And** while the toggle is on without data, a warning icon renders next to the title and the "Not configured" subtitle is amber

#### Scenario: The level row appears only when the blocker is on

**Given** a site with DNS blocking on and a blocklist downloaded
**Then** a "Blocklist level" row sits under the toggle
**And** its subtitle names the level in use, or that the site follows the app
setting
**And** the level is picked on a stepped slider labelled with every level,
whose leftmost stop is the app-wide setting, the same control App Settings
uses for the app-wide level

---

### Requirement: DNS-006 - App Settings UI

App Settings SHALL display a severity level slider and download button in the Privacy section.

#### Scenario: Slider and download UI

**Given** the user opens App Settings
**Then** a slider with 6 positions (Off through Ultimate) is shown
**And** labels for each level are displayed below the slider
**And** a download/sync button is shown to the right
**And** `test/dns_dataset_row_test.dart` ("DNS-006: the level slider") holds it

#### Scenario: Slider does not auto-download

**Given** the user moves the slider from Pro to Ultimate
**Then** no download occurs automatically
**And** the download icon changes to indicate a new level is selected
**And** `test/dns_dataset_row_test.dart` ("DNS-006: the level slider") holds it

#### Scenario: Spinning icon during download

**Given** the user taps the download button
**When** the download is in progress
**Then** the sync icon spins continuously
**And** the slider is disabled
**And** `test/dns_dataset_row_test.dart` ("DNS-006: the level slider") holds it

#### Scenario: Slider resets on screen open

**Given** the downloaded level is Pro (3)
**When** the user opens App Settings
**Then** the slider is set to position 3 (Pro)
**And** `test/dns_dataset_row_test.dart` ("DNS-006: the level slider") holds it

---

### Requirement: DNS-007 - Last Updated Display

App Settings SHALL display when the blocklist was last downloaded, along with the level name and domain count.

#### Scenario: Show blocklist info

**Given** a Pro blocklist was downloaded with 392,490 domains on 2026-02-17 at 14:30
**When** the user opens App Settings
**Then** the DNS Blocklist tile shows "Pro - 392K domains"
**And** shows "Updated: 2026-02-17 14:30:00"

#### Scenario: No blocklist downloaded

**Given** no blocklist has been downloaded
**When** the user opens App Settings
**Then** the DNS Blocklist tile shows "Not configured"

---

### Requirement: DNS-008 - Request Interception Hooks

The system SHALL use multiple interception hooks to block and record DNS requests across different request types and platforms.

#### Blocking: Native FastSubresourceInterceptor (Android)

On Android, sub-resource blocking runs entirely in Java via a custom `FastSubresourceInterceptor` that subclasses `ContentBlockerHandler`. The handler is injected into each `InAppWebView` by replacing the `contentBlockerHandler` public field. It uses an O(1) `HashSet<String>` lookup with domain hierarchy walk-up — no Dart roundtrip, no regex matching.

The blocked domains are sent to Java once at startup via MethodChannel. Each handler is created with a `siteId` so blocked requests are attributed to the correct site.

**Important constraint:** flutter_inappwebview's `shouldInterceptRequest` Dart callback uses a synchronous blocking platform channel. If `useShouldInterceptRequest` is true, the Dart roundtrip runs first and returns early, **skipping** `contentBlockerHandler` entirely. Therefore `useShouldInterceptRequest` MUST be false (or only enabled when LocalCDN has cached resources).

**Catches:** All sub-resource requests (`<script>`, `<img>`, `<link>`, CSS, fonts, fetch, XHR)
**Does NOT catch:** Navigations (handled by shouldOverrideUrlLoading), iOS/macOS requests

#### Blocking: shouldOverrideUrlLoading (all platforms)

Fires for navigation-level requests (link clicks, page loads, redirects). Judged after the tracking-domain block and the external-scheme hand-off, and BEFORE ClearURLs processing and the captcha allow (CAPTCHA-008). Records all navigations (allowed + blocked). Blocks navigations to blocklisted domains.

**Catches:** Link clicks, typed URLs, redirects, `window.location` changes
**Does NOT catch:** Sub-resources

#### Recording: PerformanceObserver JS injection (all platforms)

Injected at `DOCUMENT_START` with `buffered: true`, observes the Resource Timing API to record all loaded resources. Reports URLs back to Dart via `addJavaScriptHandler`. Cannot block — recording only. Deduplicates via a `seen` map in JS.

**Catches:** All completed resources including blocked ones (browser creates a performance entry even for 403 responses)
**Does NOT catch:** WebSocket connections, resources inside cross-origin iframes

#### Recording: onLoadStart (all platforms)

Records the page URL when a navigation starts. Ensures the banner shows immediately even for loads that bypass shouldOverrideUrlLoading (an imported file's `initialData`, a load the app issues).

#### Blocking: iOS JS Interceptor

iOS/macOS cannot intercept sub-resources natively. WKWebView runs its network
stack in a separate process and exposes no equivalent to Android's
`shouldInterceptRequest`. The only native option is `WKContentRuleList`, but it
has a ~150K rule limit and compilation takes tens of seconds, while even the
smallest Hagezi blocklist ("Light") is 146K domains.

Instead, iOS uses a JavaScript interceptor injected at `DOCUMENT_START`.
The interceptor is shared with the ABP content blocker: the Bloom filter
shipped to JS is built from DNS ∪ ABP blocked domains, and the Dart
`blockCheckBatch` handler decides DNS vs ABP on each positive hit, recording
the decision with the matching [BlockSource] so per-site stats stay
disentangleable.

- Overrides `window.fetch` — async check via `blockCheckBatch` handler, reject if blocked
- Overrides `XMLHttpRequest.prototype.open`/`send` — abort if blocked
- Patches `src`/`href` setters on `HTMLImageElement`, `HTMLScriptElement`,
  `HTMLLinkElement`, `HTMLIFrameElement` — defers the assignment pending the check
- `MutationObserver` on `document.documentElement` — catches statically-parsed
  elements (e.g., `<img src="tracker.com">` in initial HTML), clears the src
  attribute and removes the element if blocked

To minimize Dart roundtrips, the iOS interceptor uses three tiers:

**1. Per-document host cache** — instant lookup:
Each document's interceptor keeps a host -> verdict cache (500 entries, FIFO)
filled from the bloom's misses and Dart's answers, so a host costs at most one
round trip per document. There is no app-wide host cache: one would record
every host every site requested, readable by any page through the bridge
(DNS-018) and kept in plaintext preferences, and nothing read it for a
decision. A build that wrote one under `dns_domain_cache` has the value removed
at launch.

**2. Bloom filter (JS byte array)** — microsecond lookup:
Built from the merged DNS ∪ ABP blocked domains (~430 KB for 588K domains
at 5% false positive rate). Fetched by each document through
`getBlockBloom`, which hands it over as base64 encoded once per filter (a
JSON array of its bytes is nearly four times the size, and every frame asks),
and fetched again, with the host cache emptied, when the
lists change under an open page (DNS-023). Uses FNV-1a hash with Kirsch-Mitzenmacher double-hashing
for k hash functions. JS implementation byte-compatible with Dart
`BloomFilter` class. Rebuilt lazily; invalidated whenever either the DNS
blocklist or the aggregated ABP rule set changes.

- Bloom says "definitely not" → allow without roundtrip (the PerformanceObserver batch records it), add to JS cache
- Bloom says "possibly yes" → roundtrip to Dart `blockCheckBatch` handler for confirmation, add result to JS cache

The checks one burst of requests asks (every check issued before the page's
current task ends: an image grid, the next step of a chunk waterfall) go to
Dart in one `blockCheckBatch` call, answered in the order asked. Each URL is
still judged and recorded on its own, so a batch decides and counts exactly
what as many single calls would; it only spares the bridge, which on iOS
crosses the main thread twice per call.

**3. Dart authoritative check** — handles false positives + blocks:
Only ~5% of first-time allowed URLs + all blocked URLs hit Dart. Dart does
the proper O(1) HashSet lookup with hierarchy walk-up and records the request.

On a typical page with 50 unique domains: ~47 pass the Bloom filter instantly,
~3 trigger Dart roundtrips (bloom false positives, cached for the document).

**Catches:** `fetch()`, `XMLHttpRequest`, dynamically created resource elements,
property-set src/href, elements inserted into DOM after script runs.

**Does NOT catch:** Resources loaded before the interceptor runs (rare at
DOCUMENT_START), static elements whose load completes before MutationObserver
fires (the initial request may go out but response is discarded when src is
cleared — some privacy leak), WebSocket, cross-origin iframe contents,
`navigator.sendBeacon()` (can be added).

#### Summary: Platform coverage

| Request type | Android block | Android record | iOS/macOS block | iOS/macOS record |
|---|---|---|---|---|
| Navigation (links, redirects) | shouldOverrideUrlLoading | shouldOverrideUrlLoading + onLoadStart | shouldOverrideUrlLoading | shouldOverrideUrlLoading + onLoadStart |
| Static sub-resources (`<script>`, `<img>`, `<link>`) | FastSubresourceInterceptor (Java) | PerformanceObserver | JS interceptor (MutationObserver + src setter) | JS interceptor + PerformanceObserver |
| `fetch()` API | FastSubresourceInterceptor (Java) | PerformanceObserver | JS interceptor (fetch override) | JS interceptor + PerformanceObserver |
| `XMLHttpRequest` | FastSubresourceInterceptor (Java) | PerformanceObserver | JS interceptor (XHR override) | JS interceptor + PerformanceObserver |
| `navigator.sendBeacon()` | FastSubresourceInterceptor (Java) | PerformanceObserver | No | PerformanceObserver |
| WebSocket | No | No | No | No |
| Cross-origin iframe resources | No | No | No | No |

#### Scenario: Hook ordering in shouldOverrideUrlLoading

**Given** a URL matches a captcha challenge domain that the DNS blocklist names
**When** `shouldOverrideUrlLoading` is called
**Then** the navigation is cancelled: the blocklist is judged before the
captcha allow, which only lets an unlisted challenge load in place (CAPTCHA-008)

#### Scenario: Blocked URL skips ClearURLs

**Given** a URL is on the DNS blocklist
**When** `shouldOverrideUrlLoading` is called
**Then** navigation is cancelled immediately
**And** ClearURLs processing is not performed (no point cleaning a blocked URL),
so no cleaned copy of it is reissued

---

### Requirement: DNS-009 - License Attribution

The Hagezi DNS blocklists SHALL be credited under GPL-3.0 in the app's license page.

#### Scenario: License visible

**Given** the user opens the Licenses page
**Then** an entry for "Hagezi DNS Blocklists (domain data)" is shown
**And** it displays the GPL-3.0 license text

---

### Requirement: DNS-010 - Performance

The system SHALL parse 522K domains (Ultimate list) in under 5 seconds and perform lookups in under 1ms per call.

#### Scenario: Parse performance

**Given** a 522K domain list
**When** `loadDomainsFromString()` is called
**Then** parsing completes in under 5 seconds

#### Scenario: Lookup performance

**Given** 522K domains are loaded
**When** `isBlocked()` is called 1000 times
**Then** average lookup time is under 1ms per call

---

### Requirement: DNS-011 - Backward Compatibility

Existing sites SHALL run DNS blocking on deserialization as they did when saved. A site with no value follows its Tracking Protection, which a site saved before the umbrella existed reads as on; the older `dnsBlockEnabled` key reads as ETP-002 says.

#### Scenario: Upgrade from older version

**Given** a user upgrades from a version without DNS blocking
**When** their sites are loaded from SharedPreferences
**Then** every site runs DNS blocking

---

### Requirement: DNS-024 - Severity Level in Settings Backup

The chosen DNS severity level SHALL round-trip through settings
export/import as user intent. The downloaded domain blob, last-updated
timestamp, and domain decision cache SHALL NOT be exported — they are
machine state and are repopulated by re-downloading after import.

Import SHALL apply the restored level through `DnsBlockService` (not by
writing the `dns_block_level` pref directly), so the persisted level
stays coherent with the on-disk blob: `dns_blocklist.txt` is not
level-tagged, so when the imported level differs from the level the
cached blob was downloaded at, that stale blob is dropped.

#### Scenario: Level exported

**Given** the user has DNS level "Pro" (3) configured
**When** settings are exported
**Then** the backup includes `"dnsBlockLevel": 3`
**And** the backup does not include the domain blob, timestamp, or domain cache

#### Scenario: Level restored on fresh install

**Given** a backup with `dnsBlockLevel: 3`
**When** the user imports it on a device with no blocklist downloaded
**Then** the persisted level becomes 3 and the slider reflects it
**And** `hasBlocklist` remains false until the user re-downloads

#### Scenario: Imported level supersedes a mismatched cached blob

**Given** the importing device has a "Ultimate" (5) blob cached
**When** a backup with `dnsBlockLevel: 3` is imported
**Then** the stale level-5 blob is dropped
**And** the level becomes 3 with `hasBlocklist` false until re-download

#### Scenario: Out-of-range level ignored

**Given** a tampered backup with `dnsBlockLevel: 9`
**When** the user imports it
**Then** the level is left unchanged

---

### Requirement: DNS-012 - Per-Site DNS Statistics

The system SHALL track allowed and blocked DNS request counts per site at runtime, with a log of recent queries. Recording happens regardless of whether the per-site DNS blocking toggle is on or off — stats always record when a blocklist is loaded.

#### Scenario: Record DNS requests

**Given** a DNS blocklist is loaded
**When** the webview loads resources (navigations, scripts, images, fetch/XHR)
**Then** each request is recorded as allowed or blocked in per-site stats via multiple hooks (see DNS-008)
**And** the domain, timestamp, and block status are stored in a log (capped at 500 entries)

#### Scenario: Stats recorded even when blocking is off

**Given** a DNS blocklist is loaded
**And** DNS blocking is disabled for a site
**When** the webview loads resources
**Then** requests are still recorded (with blocked=true for domains on the list, even though they were not actually blocked)

#### Scenario: Duplicate recording

**Given** the same URL is intercepted by multiple hooks (e.g., PerformanceObserver and shouldInterceptFetchRequest)
**Then** duplicate entries may appear in the log — this is expected and reflects the actual request pipeline

#### Scenario: Stats not persisted

**Given** DNS stats have been recorded for a site
**When** the app is restarted
**Then** the stats are reset (runtime-only, not persisted to storage)

#### Scenario: Clear stats

**Given** DNS stats have been recorded for a site
**When** the user taps "Clear" in the Blocking tab of Developer Tools
**Then** all stats and log entries for that site are reset to zero

---

### Requirement: DNS-013 - Live DNS Activity Banner

A collapsible banner SHALL appear at the top of the webview showing live DNS activity for the active site. The banner uses subtle grey styling (not alarming red) and can be toggled off in App Settings.

#### Scenario: Banner visible when queries recorded

**Given** a DNS blocklist is loaded
**And** at least one DNS query has been recorded for the site
**When** the user views the site
**Then** a compact grey banner at the top shows blocked and allowed counts

#### Scenario: Banner hidden when no queries

**Given** no DNS queries have been recorded for the site
**When** the user views the site
**Then** no banner is shown

#### Scenario: Expand banner

**Given** the DNS banner is visible
**When** the user taps it
**Then** it expands to show how many requests each blocker stopped for the site, the DNS blocklist and the filter lists, named as the protection report names them
**And** the 5 hosts with the most requests blocked, each with its count, busiest first (monospace)
**And** a count folded from repeated requests (the Android interceptor's batches) counts every request it folds

Test: `test/stats_banner_test.dart`; the setting in `test/site_webview_stack_test.dart`.

#### Scenario: Toggle banner off in App Settings

**Given** the user opens App Settings
**When** the user disables the "DNS Block Banner" toggle
**Then** the banner is hidden for all sites
**And** the setting persists across app restarts

#### Scenario: Banner hidden when no blocklist

**Given** no DNS blocklist has been downloaded
**When** the user views any site
**Then** no banner is shown

---

### Requirement: DNS-014 - Blocking Log in Developer Tools

Developer Tools SHALL include a Blocking tab: a Pi-hole-style log of every
request the site's blockers judged, each allowed or blocked, and a blocked
one tagged with the blocker that stopped it (DNS for the DNS blocklist, ABP
for the content blocker's filter lists). It reads the site's block stats
alone (`DnsBlockService.statsForSite`), where both blockers record their
verdicts (CB-012), so the two blockers share one log and no second count of
either exists.

#### Scenario: Blocking tab in Developer Tools

**Given** a DNS blocklist is configured, or the content blocker's engine has rules
**And** the user opens Developer Tools for a site
**Then** a "Blocking" tab with a shield icon is shown
**And** with neither, the tab is not shown

Test: `test/dev_tools_copy_test.dart`, "the tab is there while a DNS
blocklist is loaded" and "the tab is gone while neither blocker has data";
the engine alone in `integration_test/blocker_warning_test.dart`.

#### Scenario: Stats cards

**Given** requests have been recorded for a site
**When** the user views the Blocking tab
**Then** four stat cards are shown: Total, Allowed, Blocked, Block %

#### Scenario: Each blocked row names its blocker

**Given** the log holds a request the DNS blocklist blocked and one an ABP filter list blocked
**When** the user views the Blocking tab
**Then** the first row is tagged DNS and the second ABP
**And** the ABP row names the request type and URL its rule matched in place of the host (CB-012)
**And** a DNS row the filter lists would have stopped too is tagged "DNS, also ABP" (CB-012)
**And** an allowed row carries no tag

#### Scenario: Filter by verdict

**Given** the log contains allowed entries and entries each blocker blocked
**When** the user selects the "Allowed", "DNS" or "ABP" filter chip
**Then** only the allowed entries, or only the entries that blocker stops, are shown, so the ABP chip also shows the DNS blocks tagged "DNS, also ABP"
**And** each chip shows its count, so the DNS and ABP counts can add up to more than Blocked

#### Scenario: Search queries

**Given** the log contains entries
**When** the user types a domain in the search field
**Then** only entries matching the search are shown

#### Scenario: Copy log

**Given** entries are recorded
**When** the user taps "Copy"
**Then** only the entries the filter chip and the search query leave visible are
copied to the clipboard, as `[timestamp] ALLOWED domain`,
`[timestamp] BLOCKED DNS domain`, `[timestamp] BLOCKED DNS+ABP domain` or
`[timestamp] BLOCKED ABP type url`
**And** the Copy button is disabled when those filters leave no entries

---

### Requirement: DNS-015 - DNS Stats in Site Settings

The per-site settings screen SHALL display a compact DNS stats summary below the DNS Blocklist toggle.

#### Scenario: Stats visible

**Given** DNS blocking is active
**And** DNS requests have been recorded for the current site
**When** the user opens site settings
**Then** a row of stat chips shows total, allowed, blocked counts, and block rate percentage
**And** `test/site_privacy_screen_test.dart` ("DNS-015: the site's DNS counters below the blocklist") holds it

#### Scenario: Stats hidden when no requests

**Given** no DNS requests have been recorded for the current site
**When** the user opens site settings
**Then** no stats row is shown
**And** `test/site_privacy_screen_test.dart` ("DNS-015: the site's DNS counters below the blocklist") holds it

---

### Requirement: DNS-016 - Host Decision Cache

The system SHALL keep one host-decision cache, in memory and DNS-only
(`_dnsBlockCache`): keyed by host, its value is the host's **level mask** (0
when no downloaded list names it) rather than a blocked/allowed bit, so a
site's level bit-tests the cached answer instead of being baked into it. Read
and written by `hostLevelMask()`, which `isBlocked()` and its level-aware
siblings share. It SHALL be bounded at 5000 entries with FIFO eviction on
insert, ring-buffer-backed for O(1) eviction without iterator allocation, and
cleared when the level groups change.

No record of the hosts a site requested SHALL be written to disk. An earlier
build kept a merged DNS and ABP cache under `dns_domain_cache` in plaintext
preferences, naming every host every site asked for, archive-tier and
incognito sites' included, and nothing read it for a decision (BUG-035); it
is never written, and a launch removes the stored value.

#### Scenario: Two sites at different levels share one cached walk

**Given** site A at Light and site B at Pro both request a host Pro names and
Light does not
**Then** the suffix walk runs once and the mask is cached
**And** A allows the request while B blocks it

#### Scenario: The cache is cleared when the lists change

**Given** a host whose answer is cached
**When** a level is downloaded or the lists are cleared
**Then** the next check of that host walks the new groups

#### Scenario: The cache stays within its cap

**Given** a page that requests far more than 5000 distinct hosts
**Then** the cache evicts the oldest entries and every answer stays correct

#### Scenario: A launch removes the retired host cache

**Given** an earlier build left a value under `dns_domain_cache`
**When** the app launches
**Then** the value is removed and nothing writes it again

### Requirement: DNS-018 - Bloom delivery carries no host list

The `getBlockBloom` JS handler is reachable from any page: the
interceptor that calls it is injected `forMainFrameOnly: false`, and no
origin allowlist gates the bridge. Its response SHALL therefore carry
only rule-derived Bloom state (bits, bit count, k, and the hostless-rule
token bloom). It SHALL NOT carry the merged domain cache or any other
per-host record of what the user has browsed, on any site.

The JS interceptor SHALL treat a cold host cache as correct: the Bloom
filter alone decides whether a host needs adjudication, and a miss costs
at most one Dart round-trip per first-seen host.

#### Scenario: A page cannot read other sites' browsing history

**Given** the user has visited several sites and the merged domain cache
holds hosts from all of them
**When** page JS on any site calls `getBlockBloom`
**Then** the response contains no host names
**And** the app-wide domain cache is not serialised into it

#### Scenario: Blocking still works with a cold JS cache

**Given** a freshly created webview whose JS host cache is empty
**When** the page requests a sub-resource on a blocked host
**Then** the host hits the Bloom filter
**And** the `blockCheckBatch` round-trip adjudicates it and the request is blocked

#### Scenario: A burst of requests is one round trip

**Given** a page whose Bloom filter says "possibly yes" for several hosts
**When** it sets the `src` of several images and starts a `fetch` in one task
**Then** the interceptor sends their URLs to `blockCheckBatch` in one call
**And** each request gets the verdict for its own URL, in the order asked

---

### Requirement: DNS-017 - Android Pull-Based Event Delivery

The Android native DNS handler SHALL deliver DNS events (both blocked and
allowed) to Dart using a signal-then-pull pattern: native code accumulates
events per site, signals Dart when new events arrive, and Dart pulls the
batch in a single call. A signal SHALL be suppressed while an earlier one for
the site is outstanding, and Dart's pull SHALL retire it, so no recorded
event waits for a later one to be delivered. Repeats SHALL be counted per
host and verdict, never folded into another verdict's record.

#### Scenario: Both allowed and blocked events captured

**Given** `FastSubresourceInterceptor.checkUrl()` is called for a sub-resource
**When** the check completes (either allowed or blocked)
**Then** Java records `{host, blocked}` in the per-site events list
**And** the page receives a 403 empty response if blocked, or proceeds normally if allowed

#### Scenario: Single event signals Dart

**Given** the events list for a site is empty
**When** the first event is recorded (allowed or blocked)
**Then** Dart receives a `blockEventsReady` method call with the siteId only
(no event data in the signal payload)

#### Scenario: Burst of events coalesced

**Given** 100 sub-resources are checked within 10ms
**When** the first event fires the signal
**Then** subsequent events append to the per-site list without firing new signals
**And** Dart's single `fetchEvents` call retrieves all 100 events atomically
(as `{host, blocked, source, count}` records, one per host and verdict)

#### Scenario: Signal repeats after completion

**Given** Dart has completed a `fetchEvents` call and cleared the list
**When** a new event occurs
**Then** a new `blockEventsReady` signal is sent

#### Scenario: An event during Dart's drain is not stranded

**Given** Dart's `blockEventsReady` handler has fetched the site's events but
has not returned yet
**When** a new event is recorded for the site
**Then** a new `blockEventsReady` signal is sent without waiting for that reply
(regression: `SiteEventInboxTest.anEventAfterTheDrainWakesBeforeDartAnswers`)

#### Scenario: One host, two verdicts

**Given** a host's page assets are allowed and its ad paths are blocked by the
engine within one drain window
**When** Dart fetches the events
**Then** it receives one allowed record and one `abp` record for the host, each
with its own count
(regression: `SiteEventInboxTest.oneHostAllowedAndBlockedKeepsBothVerdicts`)

#### Scenario: Stats update without PerformanceObserver lag

**Given** a page makes 50 sub-resource requests
**When** the page loads on Android
**Then** allowed and blocked counts in the stats banner update in near real-time
(via the native event pipeline)
**And** do NOT depend on the PerformanceObserver completion timing

---

### Requirement: DNS-019 - Level-Membership Storage

The downloaded blocklists SHALL be held as a per-domain **level-membership
mask**: one bit per severity level, set when that level's own list names the
domain. "Blocked at level N" SHALL mean "bit N is set", never "some lower
level named it".

Hagezi describes the five levels as building on each other, and they do not.
Across the published lists, 21,921 of the 297,756 domains drop out of a
higher level — 1,455 are in Light and in nothing above it, 11,518 are in
Normal and not in Pro. A "lowest level that names it" model would block those
at every level above, which would make the **app-wide** level's behaviour
change depending on which per-site levels happened to be downloaded. The mask
is the only model that keeps a level meaning exactly what its own list says.

Domains SHALL be stored as disjoint groups keyed by that mask, so the entry
count across all groups is exactly the union of the downloaded lists — what a
flat set of that union costs — and one downloaded level is one group, which is
where an install that never sets a per-site level stays. Measured on the real
lists: Pro alone is 225,134 domains in 1 group; Pro plus Light is 229,939 in 3.

Groups are built by [`DnsLevelSetsBuilder`](../../../lib/services/dns_level_mask_engine.dart),
which is fed one domain at a time. A level's raw parsed list SHALL NOT be
materialised as a set alongside the groups it is being folded into — that is
the one place this structure could cost more memory than the flat set it
replaces.

The whole blocklist SHALL be cached in **one** file (`dns_blocklist_levels.txt`)
of `#<mask-hex>` sections, so a domain is stored once however many levels name
it and disk stays the size of the largest list rather than the sum of the
downloaded ones. The set of downloaded levels is persisted under
`dns_block_downloaded_levels`.

#### Scenario: A domain carries a bit per level that names it

**Given** `shared.example` appears in the Light and Pro lists and
`light.example` only in Light
**When** both are downloaded
**Then** `shared.example` carries the Light and Pro bits
**And** `light.example` carries the Light bit only

#### Scenario: A level blocks only what its own list named

**Given** `light.example` is named by Light and by no higher level
**When** a site running at Pro requests it
**Then** the request is allowed
**And** a site running at Light blocks it

#### Scenario: Downloading a lower level does not change the app-wide one

**Given** the app-wide level is Pro
**When** a site causes Light to be downloaded
**Then** every site on the app-wide level blocks exactly what Pro named,
unchanged

#### Scenario: The union is stored once

**Given** several levels are downloaded
**Then** each domain appears exactly once in the cache file
**And** the domain count equals the union of the downloaded lists

#### Scenario: The pre-mask cache is migrated

**Given** an install that cached one flat list under `dns_blocklist.txt` at
level 3
**When** the app starts after upgrading
**Then** those domains are folded in carrying the level-3 bit
**And** the flat file is deleted
**And** the blocklist is available without a network request

---

### Requirement: DNS-020 - Per-Site Severity Level

Each site SHALL have a `dnsBlockLevel` setting (default `null`, meaning
"follow the app-wide level"). A site with a resolved level of N SHALL block
exactly the domains whose mask carries level N's bit — what level N's own
list named, not what any lower level did. Level 0 blocks nothing.

The per-host decision cache SHALL store the host's level mask, not a blocked
or allowed bit, so one cached answer serves every site whatever level it runs
at: each site bit-tests the same number.

The site's own toggle and its level SHALL be resolved into one number at the
call site (`WebViewConfig.effectiveDnsLevel`): 0 when the toggle is off,
otherwise the resolved level. Decision sites SHALL consult that number rather
than the toggle and the level separately.

#### Scenario: A site relaxes below the app-wide level

**Given** the app-wide level is Pro and the Light list is downloaded
**And** a site is set to Light
**When** the site requests a domain the Pro list names and Light does not
**Then** the request is allowed
**And** the same domain is still blocked for every other site

#### Scenario: A site raises above the app-wide level

**Given** the app-wide level is Pro and the Ultimate list is downloaded
**And** a site is set to Ultimate
**When** the site requests a domain that only the Ultimate list names
**Then** the request is blocked
**And** it is allowed for sites on the app-wide level

#### Scenario: One host, several levels, one walk

**Given** two sites at different levels request the same host
**Then** the host's level mask is computed once and cached
**And** each site's decision is one bit test on that mask

#### Scenario: Stats record what the site actually did

**Given** a site whose DNS blocking is off navigates to a blocklisted domain
**Then** the navigation is allowed
**And** the request is recorded as allowed, not as a block

---

### Requirement: DNS-021 - On-Demand Level Download

Picking a per-site level whose list is not downloaded SHALL fetch that level's
list, through the same mirror sequence and body validation as the app-wide
download, and fold it into the partition. The app-wide download SHALL keep
fetching exactly one level, so an install that never uses a per-site level
downloads no more than before.

Until the list lands, a site level that is not in `downloadedLevels` SHALL
resolve to the app-wide level. Its bit means nothing until then, so evaluating
against the mask would block nothing at all, which is the one direction a
relaxation must never take. Level 0 needs no list and SHALL always resolve to
itself.

A newly fetched level SHALL be folded into the stored partition — its bit set
on the domains it names and cleared on the ones it does not — rather than kept
as a separate list.

A level no site asks for and that is not the app-wide level SHALL be dropped —
its bit cleared, and any domain no remaining level names removed — during the
deferred startup sweep, and not on the per-save path, where an unsaved edit
would not yet name it.

#### Scenario: Picking an undownloaded level

**Given** a site is set to Light while only the Pro list is downloaded
**Then** the row reports the level is not downloaded and names the level in
use
**And** the site blocks at Pro until the Light list arrives
**And** the Light list is fetched

#### Scenario: Dragging across levels fetches only where the drag settles

**Given** a site on the app-wide level and no other level downloaded
**When** the user drags the level slider from the app-wide stop to Ultimate
**Then** the site's level follows the thumb across every stop it crosses
**And** only Ultimate's list is fetched

#### Scenario: A failed fetch leaves the site protected

**Given** every mirror fails for the requested level
**Then** the user is told the download failed
**And** the site keeps blocking at the app-wide level

#### Scenario: An abandoned level is reclaimed

**Given** the only site running at Light is moved back to the app-wide level
**When** the app next runs its deferred startup sweep
**Then** the Light bit is cleared from every domain
**And** the domains no other level named are freed

#### Scenario: A level that lands while the sweep waits is kept

**Given** the deferred startup sweep has read the levels the sites ask for
**And** a download the user started (the app-wide level, or a site's level fetched before its Save) is still in flight ahead of it
**When** the download lands and the sweep runs
**Then** the level it brought is kept: a prune keeps every level folded in after its set was read, and the app-wide level as it is when the prune runs
**And** the app-wide level never names a level the sweep dropped

Test: `test/dns_block_level_storage_test.dart` ("a level that lands after the sweep read the levels is kept", "a site level fetched before its Save survives the sweep").

---

### Requirement: DNS-022 - Android Sub-Resources Honour the Site's Level

The native sub-resource interceptor SHALL evaluate each request at the level of
the site whose webview it is attached to. The blocklist it consults is
app-wide, so the level passed at attach time is the only place an Android
sub-resource learns the site's DNS posture.

The blob pushed to the native side SHALL carry the groups: a `#<mask-hex>`
marker line introduces each one, and a domain appears once however many levels
name it. A blob with no marker SHALL load as level 1 so an older payload still
parses.

The interceptor's per-host cache SHALL hold level masks, so a level change
moves the site's decisions without invalidating the cache. A refresh that names no
level SHALL reuse the level last reported for that site rather than assuming
full strength.

The interceptor SHALL attach to each webview by its platform view id, for its
own site alone, and the webview's first load SHALL wait for the attach to reply:
the fork makes a widget's initial load as it creates the native view, before
Dart hears of it, so a load handed to the widget would send the first
document's sub-resources past the site's level, the adblock engine and LocalCDN.

#### Scenario: The first load waits for the attach

**Given** a site webview is being created on Android
**When** the platform reports the view created
**Then** it carries no initial load: the factory asks the interceptor to attach to that view by its id
**And** the page's URL or imported file loads only once the attach replies, as does any first load another path issues (the back/forward restore, the proxy path's deferred load, a reload)
**And** no other webview is labelled with the site's id by that attach, so a site's sub-resources never run at another's level or count against another's report

Test: `test/webview_controller_lifetime_test.dart` ("Android holds the first load until the interceptor attaches").

#### Scenario: A site with DNS blocking off fetches a sub-resource

**Given** a site has the DNS blocklist switched off
**When** its page fetches a blocklisted sub-resource on Android
**Then** the request is allowed

#### Scenario: A site's level changes while its webview is attached

**Given** an attached interceptor for a site at Pro
**When** the site is moved to Light and the webview re-attaches
**Then** the interceptor evaluates at Light
**And** the cached host masks are still used

#### Scenario: The list of the site's level lands while its webview is attached

**Given** a site asks for Pro, whose list is not downloaded, so its webview attached at the app-wide level
**When** the Pro list lands, or any change moves the level the site resolves to
**Then** the attached view is attached again at the level the site now resolves to, without a rebuild
**And** so is a popup the site opened (`window.open`), which is one of its views
**And** a view that has left the tree is not

Tests: `test/webview_controller_lifetime_test.dart` ("a level that lands later reaches the attached view", "a level that lands later reaches the site's popup").

**Known limit:** a webview whose build reply lands after its site was
unloaded attaches untracked, so a later level change does not reach it. The
frame that no longer builds it unmounts it, so its native view goes; its site
keeps the controller that reply handed it until the site's next build. Closing
this keys the attach by the slot whose frame builds the view, since a hosted
tab (LIR-018) builds with a posture whose site is not its slot's.

#### Scenario: The app-wide level moves while a webview is attached

**Given** an attached interceptor for a site that follows the app-wide level, at Light
**When** the user downloads Pro as the app-wide level
**Then** the attached view is attached again at Pro, without a rebuild
**And** every listener told of the download reads Pro as the app-wide level: the partition and the level are put in force together, so the view's follower does not compare the old level with itself and stay where it was

Tests: `test/webview_controller_lifetime_test.dart` ("an app-wide download reaches the attached view"), `test/dns_block_level_storage_test.dart` ("a listener told of the download reads the new app-wide level").

#### Scenario: Every live view runs its site's level under every interleaving

**Given** live site webviews whose sites follow the app-wide level, ask for a level of their own, or have DNS blocking off
**When** downloads of the app-wide level and of a site's level, and the clear, interleave with activations that build and drop those webviews
**Then** at every step each live view's interceptor was last told the level its site resolves to under the lists in force (`Inv_Told` in `formal/activation.tla`)
**And** the download, the level a site asks for and the clear run from one step table (`DnsTable`), whose fold writes the lists, the app-wide level and what each view was told as one step and asserts the views were told what the model says
**And** a site's first view built, where the site runs (the site a loaded slot runs as, so a hosted tab's view is its host's though the host is not loaded, LIR-018; a nested screen's or a wake's check), and its last view gone are the views' own steps (`ViewsTable`), the first attaching at the level its write gives and asserting that is the level its site resolves to; a view built after its site stopped running attaches at that level and is told nothing more

Tests: `test/view_blockers_test.dart` ("a hosted tab's view is told as the lists move, its host not loaded"); `test/activation_schedules_test.dart` ("DNS downloads"), replayed against the model by `formal/trace/check_steps.sh`; `formal/check.sh` (`activation_dns*.cfg`, the `foldbeforelevel` and `builtatglobal` mutants).

#### Scenario: A background wake's check follows the lists as a site's webview does

**Given** a background wake checks a notification site in a headless webview (NOTIF-016), whose interceptor attached at the level the site resolved to then
**When** a download the user started lands while the check loads, and moves the level the site resolves to
**Then** the check's interceptor is attached again at the new level: it is one of the views the lists tell, by its headless id, from its attach until its dispose
**And** on iOS and macOS its page fetches the bloom again, as a site's webview does (DNS-023)
**And** a check that has been disposed is told nothing

Tests: `test/headless_check_blockers_test.dart`; `test/activation_schedules_test.dart` ("a DNS download landing beside a wake's checks"), replayed against the model, whose `ViewBuilt` takes a site a wake lists.

### Requirement: DNS-023 - WebKit Pages Follow a List Change

On iOS and macOS the sub-resource interceptor SHALL be injected into every
webview whose site asks for the DNS blocklist or the content blocker, whether
or not either has data when the webview is built: an empty bloom misses every
host at no cost, while an interceptor left out at build leaves the webview
unblocked for its life. When the DNS level sets or the filter-list rules change,
each live webview whose site asks for a blocker SHALL fetch the bloom again and
drop the verdicts its document cached against the old lists; the old bloom
answers until the new one lands.

Known limit: the refetch is evaluated in the top document. A frame keeps the
bloom it loaded with until it navigates.

#### Scenario: A list downloaded while a page is open blocks on that page

**Given** a site with the DNS blocklist on, opened before any list was downloaded
**When** the user downloads a list
**Then** the page's interceptor fetches the new bloom
**And** a host it had allowed under the empty one is checked again rather than allowed from its cache

Test: `test/js/block_interceptor_shim.test.js` ("a reload of the bloom blocks what the old one let through").

## Implementation Details

### DnsBlockService Singleton

`DnsBlockService` follows the same singleton pattern as `ClearUrlService`:

```dart
static DnsBlockService? _instance;
static DnsBlockService get instance => _instance ??= DnsBlockService._();
```

Key properties:
- `hasBlocklist` — whether domains are loaded
- `level` — the currently downloaded level (0–5)
- `domainCount` — number of domains in the set
- `_blockedDomains` — `Set<String>` for O(1) lookups

### Domain File Format

One domain per line. Lines starting with `#` are comments. Empty lines are skipped.

```
# Example blocklist
tracker.net
ad.example.com
malware.evil.org
```

### Domain Hierarchy Matching

The hot path uses a hand-rolled host extractor (skipping `Uri.parse`'s
full RFC 3986 validation), a substring-based hierarchy walk (no per-step
`sublist+join` allocations), and a bounded DNS-only host-decision cache:

```dart
bool isBlocked(String url) {
  if (_blockedDomains.isEmpty) return false;

  final host = _fastHost(url);  // scheme://host[:port] without Uri.parse
  if (host == null || host.isEmpty) return false;

  final cached = _dnsBlockCache[host];
  if (cached != null) return cached;

  final result = _hostIsBlocked(host);
  _dnsBlockCache.put(host, result);
  return result;
}

bool _hostIsBlocked(String host) {
  if (_blockedDomains.contains(host)) return true;
  // Walk up: sub.tracker.net → tracker.net (but NOT mytracker.net).
  // indexOf-based slicing avoids per-step list/string allocations.
  int dot = host.indexOf('.');
  while (dot >= 0 && dot < host.length - 1) {
    final parent = host.substring(dot + 1);
    if (!parent.contains('.')) break;  // stop at eTLD label
    if (_blockedDomains.contains(parent)) return true;
    dot = host.indexOf('.', dot + 1);
  }
  return false;
}
```

`_fastHost` handles `scheme://[user[:pass]@]host[:port][/...]` and IPv6
literals (`[2001:db8::1]:443`), case-folds the host (matching `Uri.host`
semantics per RFC 3986), and returns `null` for inputs without `://` so
that `data:`, `about:`, `javascript:`, and relative URLs short-circuit
to "not blocked", matching the previous `Uri.tryParse` behavior.

### Caches

Two parallel host-decision caches with distinct lifecycles:

**`_dnsBlockCache`** (DNS-only, in-memory, hot path)

Read by `isBlocked()`. Populated on first miss. Backed by a ring buffer
rather than `LinkedHashMap` because `Map.keys.first` allocates an
iterator on every FIFO eviction (~830 ns/call when the working set
exceeds the cap); `_HostFifoCache` evicts via `_ring[head++ % cap]`,
zero allocation per evict. Cleared whenever `_blockedDomains` changes
(via `_notifyBlocklistChanged`). Not persisted: cold-cache cost after
restart is one cheap walk per first-seen host, and skipping persistence
keeps `isBlocked()` purely synchronous.

The cap is `_maxDomainCacheEntries = 5000`. The merged cache an earlier build
persisted is gone; its key survives only as `_retiredDomainCacheKey`, which the
load removes (DNS-016).

### Mirror Fallback

Three mirrors are tried in order with 15-second timeouts:
1. `https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/`
2. `https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/`
3. `https://codeberg.org/hagezi/mirror2/raw/branch/main/dns-blocklists/`

Mirror bases and level paths are joined by `dnsMirrorUrlsForLevel`, which
the regression test in `test/dns_block_service_test.dart` asserts against
so a path that drifts from the upstream layout fails CI instead of
surfacing as a download error at every severity level.

A 200 response is not trusted on status alone. The body is parsed into a
candidate set first and only committed (disk + memory + level + timestamp)
once `DnsBlockService.looksLikeDomainList` accepts it, so a mirror serving
an HTML error page cannot replace a working cached list with garbage.

### Per-Site DNS Statistics

`DnsBlockService` tracks per-site statistics via `DnsStats` objects keyed by `siteId`:

```dart
class DnsStats {
  int allowed = 0;
  int blocked = 0;
  final List<DnsLogEntry> log = [];  // Capped at 500 entries
  int get total => allowed + blocked;
  double get blockRate => total > 0 ? blocked / total * 100 : 0;
}
```

A listener pattern (`addDnsLogListener`/`removeDnsLogListener`) notifies UI widgets of new log entries for live updates.

### Native Android Sub-Resource Blocking

flutter_inappwebview's `shouldInterceptRequest` Dart callback uses a synchronous
blocking platform channel that serializes concurrent sub-resource loads — only ~1
request gets through to Dart. This makes Dart-side sub-resource blocking impossible.

The solution is `FastSubresourceInterceptor` (`WebInterceptPlugin.kt`), a Kotlin class that
subclasses `ContentBlockerHandler` and runs entirely in Java:

```kotlin
class FastSubresourceInterceptor(
    private val blockedDomains: HashSet<String>,
    private val onBlocked: (String) -> Unit
) : ContentBlockerHandler() {
    init {
        // Dummy rule so Java guard `ruleList.size() > 0` passes
        ruleList.add(ContentBlocker(trigger, action))
    }
    override fun checkUrl(webView, request): WebResourceResponse? {
        val host = URI(request.url).host
        if (isBlockedDomain(host)) {  // O(1) HashSet + hierarchy walk-up
            onBlocked(host)
            return WebResourceResponse("text/plain", "utf-8", null)
        }
        return null
    }
}
```

The `WebInterceptPlugin` manages the lifecycle:
1. `setDnsBlockedDomains` — receives the DNS host-only list from Dart, stores it in a Java `HashSet`; ABP rules live in the native adblock-rust engine instead (pushed via `setAdblockEngine`), and the interceptor consults it for any URL the DNS host-only check let through
2. `attachToView(viewId, siteId)` — finds the webview behind the platform view
   id, replaces its `contentBlockerHandler` with a `FastSubresourceInterceptor`
   for that site; `attachToWebViews()` re-reads each attached view's settings
3. **Pull-based event delivery** — Java accumulates blocked events in a
   per-site list. On first block, signals Dart via `dnsBlockedReady(siteId)`
   (siteId-only payload, no data). If more blocks arrive while the signal is
   in flight, they silently append to the list — no duplicate signals. Dart
   responds to the signal by calling `fetchBlocked(siteId)`, which atomically
   drains the list and returns it. This coalesces bursts of blocked events
   into a single MethodChannel roundtrip, regardless of how many fire.

**Critical constraint:** `useShouldInterceptRequest` must be `false` (or only
enabled for LocalCDN). When true, the Dart callback runs and returns early,
skipping `contentBlockerHandler.checkUrl()` entirely.

### Recording Hooks

**shouldOverrideUrlLoading** (all platforms) — navigation blocking + recording:
one `BlockDecision.decide` verdict at the site's own level
([block_decision.dart](../../../lib/services/block_decision.dart)), recorded
once through `DnsBlockService.recordVerdict`, whether or not a list is loaded.

**onLoadStart** (all platforms) — records page URL for immediate banner display.

**PerformanceObserver JS** (iOS/macOS) — injected at `DOCUMENT_START` with
`buffered: true`, records all completed resources via Resource Timing API.
Reports each host once, in batches, via `addJavaScriptHandler('blockResourceLoadedBatch')`.

### Storage

- Domain file: `<cache>/dns_blocklist/` (the platform cache directory, PLATFORM-010)
- Level: SharedPreferences key `dns_block_level`
- Timestamp: SharedPreferences key `dns_block_last_updated`

### WebViewModel Integration

`dnsBlockEnabled` field added to `WebViewModel`:
- Constructor default: `true`
- Serialized to JSON as `'dnsBlockEnabled'`
- Deserialized with `?? true` fallback for backward compatibility
- Passed through to `WebViewConfig.dnsBlockEnabled`

---

## Files

### Created
- `lib/services/dns_block_service.dart` — Singleton service: download, cache, parse, lookup
- `lib/services/dns_block_stats.dart` — the request log and per-site stats
- `lib/services/dns_block_lists.dart` — the level names and the mirror URLs each level downloads from
- `lib/services/web_intercept_native.dart` — Dart-side interface for native Android DNS blocker
- `lib/widgets/stats_banner.dart` — Live DNS activity banner widget for webview overlay
- `android/app/src/main/kotlin/.../WebInterceptPlugin.kt` — Native Android plugin: FastSubresourceInterceptor (Java HashSet), WebInterceptPlugin (MethodChannel + view traversal)
- `test/dns_block_service_test.dart` — 12 unit tests for domain matching logic
- `test/dns_block_benchmark_test.dart` — Performance benchmark (522K domains parse + lookup)
- `openspec/specs/dns-blocklist/spec.md` — This specification

### Modified
- `lib/web_view_model.dart` — Added `dnsBlockEnabled` field, serialization, pass to WebViewConfig with `siteId`
- `lib/services/webview.dart` — WebViewConfig with siteId, PerformanceObserver injection, native handler attach
- `lib/screens/settings.dart` — Per-site DNS Blocklist toggle with stats summary chips
- `lib/screens/dev_tools.dart` — Blocking tab with the request log, stats cards, filters, copy/clear actions
- `lib/screens/app_settings.dart` — Privacy section with slider, download, DNS Block Banner toggle, native domain sync
- `lib/main.dart` — DnsBlockService + WebInterceptNative initialization, StatsBanner in webview stack
- `android/app/src/main/kotlin/.../MainActivity.kt` — WebInterceptPlugin registration
- `test/web_view_model_test.dart` — Tests for dnsBlockEnabled serialization and defaults

---

## Testing

### Unit Tests

```bash
# DNS block service tests (domain matching, hierarchy, edge cases)
fvm flutter test test/dns_block_service_test.dart

# Performance benchmark (522K domain parse + lookup)
fvm flutter test test/dns_block_benchmark_test.dart

# WebViewModel serialization tests (dnsBlockEnabled field)
fvm flutter test test/web_view_model_test.dart
```

DNS block service tests cover:
- Exact domain match blocking
- Subdomain blocking (parent domain in list blocks children)
- No partial string matches (`tracker.net` does NOT block `mytracker.net`)
- Comment lines skipped
- Empty lines skipped
- Empty input → no blocking
- Domain hierarchy walk-up
- `hasBlocklist` state
- Multiple domains loaded correctly
- Invalid URL handling
- Level names defined for 0–5

Benchmark tests cover:
- Parse 522K domains in under 5 seconds (measured ~919ms)
- Lookup under 1ms per call for 1000 lookups (measured ~11.4us/call)

### Manual Testing

1. Open App Settings, set slider to Pro (3), tap download button
2. Verify spinning icon during download, then "DNS blocklist updated (N domains)" SnackBar
3. Navigate to a known blocked domain (e.g., an ad tracker from the list)
4. Verify navigation is cancelled
5. Open site Settings, disable DNS Blocklist toggle, save
6. Navigate to the same blocked domain
7. Verify navigation is now allowed
8. Set slider to Off (0), tap download, verify "DNS blocklist disabled" SnackBar
9. Navigate to the previously blocked domain, verify it loads normally
10. Check Licenses page shows "Hagezi DNS Blocklists (domain data)" with GPL-3.0

#### DNS Transparency Testing

11. With DNS blocking enabled, browse a website that loads third-party trackers
12. Verify the DNS banner appears at the top showing blocked and allowed counts
13. Tap the banner to expand it, verify recently blocked domains are shown
14. Open Developer Tools, switch to the Blocking tab
15. Verify stats cards show Total, Allowed, Blocked, Block % with correct values, and each blocked row is tagged DNS or ABP
16. Use filter chips to show only allowed entries, or only those DNS or ABP blocked
17. Search for a specific domain in the query log
18. Tap "Copy" and verify the log is copied to clipboard
19. Tap "Clear" and verify stats and log are reset
20. Open site Settings, verify DNS stats row appears below the DNS toggle
21. Disable DNS blocking for the site, verify the banner disappears
