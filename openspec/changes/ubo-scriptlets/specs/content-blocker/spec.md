## ADDED Requirements

### Requirement: CB-024 - Scriptlets are downloaded on request and converted on the device

The app SHALL fetch uBlock Origin's scriptlets only when the user taps
download, or under the daily check the user turned on (CB-027): the latest
release GitHub names for `gorhill/uBlock`, a plain `major.minor.patch` tag,
and the modules `src/js/resources/scriptlets.js` reaches, each from that tag,
each import a relative path inside `src/js/`, through the app-wide proxy.
The modules SHALL be read on the device into the engine's scriptlets: each
function uBO registers, with its name, aliases, dependencies and trust. A
release with a module of a shape the reader does not know SHALL be read as
none, and the release in use, if any, SHALL stay. No scriptlet SHALL ship
with the app (LICENSE-002).

#### Scenario: Nothing is fetched until the user asks

**Given** the scriptlets were never downloaded
**When** the app starts, with the daily check on or off
**Then** no request is made to GitHub

#### Scenario: A download converts the release and keeps it

**Given** the user taps download on the uBlock Origin scriptlets row
**When** the release's modules arrive
**Then** its scriptlets are in use, the row names the release and how many it holds
**And** after a restart they are in use without a download

#### Scenario: A release that cannot be read

**Given** release 1.77.4 is in use
**When** release 1.78.0 registers a scriptlet with a detail the reader does not know
**Then** 1.77.4 stays in use and the user is told the update did not land

#### Scenario: An import outside the source tree

**When** a module imports a path that leaves `src/js/`
**Then** the download stops there and nothing changes

---

### Requirement: CB-025 - Only uBO's own lists call its trusted scriptlets

A list SHALL be trusted when it is downloaded from uBlock Origin's own list
hosting over https (`ublockorigin.github.io/uAssets/` or
`raw.githubusercontent.com/uBlockOrigin/uAssets/`); a list from anywhere
else, and a list the user wrote, SHALL NOT be. A trusted list's `+js(...)`
rules SHALL be able to call every scriptlet; another list's SHALL call only
those uBO does not mark `requiresTrust`. An engine loaded from the cache
SHALL keep each list's trust.

#### Scenario: A list from elsewhere calls a trusted scriptlet

**Given** the scriptlets are in use
**And** uBlock filters holds `example.test##+js(trusted-set-flag, fromUbo, 1)`
**And** a custom list holds `example.test##+js(trusted-set-flag, fromElsewhere, 2)`
**When** a page of `example.test` loads
**Then** the call from uBlock filters runs and the custom list's does not

---

### Requirement: CB-026 - A page gets its host's scriptlets at document start

With content blocking on for the site, a document SHALL get the scriptlets
the engine assembled for its URL before the page's own scripts run: as a
document-start script for the address the webview is built for, and at load
start for every later page. The code SHALL be part of the injected script's
text, so a page whose CSP refuses `eval` runs it. It SHALL run once per
document however many times it is injected, and only in a document of the
host it was assembled for.

#### Scenario: A page's player data is pruned before the page reads it

**Given** a page that parses its player data from JSON and fetches it again, each with ad fields
**And** a rule for its host that prunes those fields
**When** the page loads under `script-src 'nonce-...'`
**Then** the page reads the data without the ad fields

#### Scenario: Injected twice

**When** the document-start script and the load-start copy both reach a document
**Then** the scriptlets run once

#### Scenario: Another host

**When** a script assembled for `www.youtube.com` reaches a document of another host
**Then** nothing runs

---

### Requirement: CB-027 - Scriptlet updates

The daily check SHALL be off by default and SHALL run only when the user
turned it on and has downloaded the scriptlets, at most once a day, at
startup, through the app-wide proxy. When it finds a newer release, a build
App Review does not see (`AppDistribution.direct`) SHALL install it; an App
Store build SHALL download no code, show that the release is out, and
install it when the user taps update. A tap SHALL always install the latest
release.

#### Scenario: An App Store build finds an update

**Given** release 1.77.4 is in use on an App Store build with the daily check on
**When** the check finds 1.78.0
**Then** no module is downloaded and the row says 1.78.0 is out
**When** the user taps update
**Then** 1.78.0 is in use

#### Scenario: A build outside the App Store finds an update

**Given** the same on a build made with `--flavor direct`, or on Android or Linux
**When** the check finds 1.78.0
**Then** 1.78.0 is in use

## MODIFIED Requirements

### Requirement: CB-002 - Filter List Management

Users SHALL be able to manage multiple filter lists with download, enable/disable, custom list support, and per-list persistence. A download SHALL be given up only once nothing has come for 30 s, never for how long the list takes, so a list of megabytes over a slow route (Tor) is read whole.

#### Scenario: Default filter lists

**Given** the user opens App Settings for the first time
**Then** 8 default lists are shown: EasyList, EasyPrivacy, Fanboy's Social, Fanboy's Annoyance, EasyList Cookie, AdGuard Annoyances, uBlock filters and uBlock filters - Quick fixes
**And** no lists have been downloaded yet (each shows Not downloaded)
**And** each switches on when it downloads

#### Scenario: A list that joins the defaults reaches an existing install once

**Given** an install from before EasyList Cookie and AdGuard Annoyances were defaults, with the four lists it was offered then
**When** the app starts
**Then** the two lists are added after the user's own, not downloaded and switched off
**And** a default the user removes afterwards is not added again on a later start
**And** a default the user had removed before the upgrade stays removed
**And** uBlock filters and its Quick fixes reach an existing install the same way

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
