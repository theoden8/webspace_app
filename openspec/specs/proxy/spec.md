# Proxy Feature Specification

## Purpose

The proxy feature allows users to configure HTTP, HTTPS, and SOCKS5 proxies
for their web views on supported platforms. Three delivery paths coexist:

- **Android** — one process-wide override via `inapp.ProxyController` (a
  WebView singleton). Where the WebView gives each site a profile
  (`MULTI_PROFILE`), the override names a loopback relay that routes each
  site to its own upstream, so sites with different proxies stay loaded
  together (PROXY-013). Without profiles, activating a site disposes any
  other loaded site whose effective proxy differs before the override
  flips to its own proxy, so per-site routing is honored at the cost of
  cold-starting mismatched sites on switch (PROXY-008).
  This mutual exclusion is model-checked in
  [formal/proxy.tla](../../../formal/proxy.tla) as `Inv_ProxyCoherent`
  (every loaded site shares the active proxy); the `mismatch`
  demonstrator co-loads a mismatched site and TLC rejects it.
- **Linux** — per `WebKitNetworkSession` (WPE 2.40+, the only WPE the
  fork builds against): the fork pins a container's session to the proxy
  its WebView is built with, and binds an incognito WebView's ephemeral
  session the same way, so sites with different proxies stay loaded
  together (PROXY-027).
- **iOS 17+ / macOS 14+** — true concurrent per-site override via
  `WKWebsiteDataStore.proxyConfigurations`, set on the per-site data store
  created by the WebSpace fork's `preWKWebViewConfiguration` hook
  (resolved via `dependency_overrides` in
  [`pubspec.yaml`](../../../pubspec.yaml)).

The serialisation on Android without per-site profiles is observable to the
user; see
[PROXY-008](#requirement-proxy-008---android--ios-concurrency-asymmetry).

The integrity contract for which traffic actually flows through the
configured proxy — per-site vs. app-global, fail-closed-on-SOCKS5 from
Dart, WebRTC lockdown, DNS leak posture — lives in
[`openspec/specs/ip-leakage/spec.md`](../ip-leakage/spec.md). Any code
that adds a new outbound seam MUST be reflected there.

## Status

- **Status**: Completed
- **Platforms**: Android (concurrent per-site through the relay with
  `MULTI_PROFILE`, a serialised global override without it),
  iOS 17+ / macOS 14+ (concurrent per-site),
  Linux (concurrent per-site, per network session);
  Windows (system default — UI hidden).

---

## Requirements

### Requirement: PROXY-001 - Supported Proxy Types

The system SHALL support the following proxy types:

1. **DEFAULT** - Use system proxy settings (no override); a system proxy
   that asks for a password is not supported (HTTPAUTH-002)
2. **HTTP** - HTTP proxy protocol
3. **HTTPS** - HTTPS proxy protocol (HTTP CONNECT over TLS to the proxy)
4. **SOCKS5** - SOCKS5 proxy protocol (ideal for Tor, SSH tunnels, etc.)

#### Scenario: Select HTTP proxy type

**Given** the user is on the settings screen for a site
**When** the user selects "HTTP" from the Proxy Type dropdown
**And** enters "proxy.example.com:8080" as the address
**And** saves settings
**Then** the site uses the HTTP proxy for all requests

---

### Requirement: PROXY-002 - Per-Webview Proxy Configuration

Each webview SHALL have its own proxy configuration in the data model
(`WebViewModel.proxySettings`). The configuration is persisted per site and
restored on app restart.

#### Scenario: Configure different proxies per site (iOS / macOS)

**Given** Site A and Site B exist on iOS 17+ / macOS 14+
**And** Site A and Site B share a base domain (so both can be loaded
concurrently under [container mode](../per-site-containers/spec.md))
**When** the user configures Site A with SOCKS5 proxy "localhost:9050"
**And** configures Site B with HTTP proxy "proxy.company.com:8080"
**Then** Site A routes traffic through the SOCKS5 proxy
**And** Site B routes traffic through the HTTP proxy at the same time

#### Scenario: Configure different proxies per site (Android)

**Given** Site A and Site B exist on Android
**When** the user configures Site A with SOCKS5 proxy "localhost:9050"
**And** configures Site B with HTTP proxy "proxy.company.com:8080"
**Then** the data model stores both per-site values independently
**And** activating a site disposes any other loaded site whose effective
proxy differs before the global override flips (see PROXY-008 for the
underlying API constraint)

---

### Requirement: PROXY-003 - Runtime Proxy Switching

Users SHALL be able to change proxy settings without restarting the app.

#### Scenario: Change proxy at runtime (Android)

**Given** a site is currently using DEFAULT proxy on Android
**When** the user changes to SOCKS5 proxy "localhost:9050"
**And** saves settings
**Then** the proxy change takes effect on the next request via
`ProxyController.setProxyOverride`
**And** no app restart is required

#### Scenario: Change proxy at runtime (iOS / macOS)

**Given** a site is currently using DEFAULT proxy on iOS 17+ / macOS 14+
**When** the user changes to SOCKS5 proxy "localhost:9050"
**And** saves settings
**Then** the live `WKWebView` is discarded by
`WebViewModel.updateProxySettings` (which calls `disposeWebView`)
**And** the next render reconstructs the WebView with the new
`proxySettings` map applied to the per-site `WKWebsiteDataStore`
**And** subsequent requests route through the new proxy
**And** no app restart is required

The `WKWebsiteDataStore.proxyConfigurations` API is bound at
`WKWebView.init` and frozen on the live view, so swapping the proxy
without rebuilding the WebView is not possible — the dispose-and-rebuild
behavior is intentional.

---

### Requirement: PROXY-004 - Proxy Settings Persistence

Proxy settings SHALL persist across app restarts.

#### Scenario: Restore proxy settings on restart

**Given** a site is configured with SOCKS5 proxy "localhost:9050"
**When** the app is closed and reopened
**Then** the site still uses the SOCKS5 proxy configuration

---

### Requirement: PROXY-005 - Proxy Address Validation

The system SHALL validate proxy addresses before applying them.

#### Scenario: Validate proxy address format

**Given** the user is configuring a proxy
**When** the user enters an invalid address (e.g., "proxy.example.com" without port)
**Then** an error message is displayed: "Format: host:port"
**And** the settings are not saved

#### Scenario: Validate port range

**Given** the user is configuring a proxy
**When** the user enters "proxy.example.com:99999"
**Then** an error message is displayed: "Invalid port number"
**And** the settings are not saved

#### Scenario: The screens take what the proxy takes

**Given** the user is configuring a proxy, per site or app-wide
**When** the user enters a bracketed IPv6 literal such as "[::1]:1080"
**Then** it is accepted, as both proxy mechanisms route it (PROXY-017)
**And** an address with no host (":8080") or a colon outside brackets is refused with "Format: host:port"
**And** the screens, both proxy mechanisms and the outbound client parse an address through one function, `ProxyAddressParse.of`

Tests: `test/proxy_test.dart` ("Proxy address parsing"), `test/site_network_screen_test.dart` ("the screen takes what the proxy itself takes").

#### Scenario: Native side rejects malformed maps

**Given** the iOS / macOS path receives a `proxySettings` map missing
required keys (`type`, `host`, `port`) or with an out-of-range port
**Then** `inapp.ProxySettings.fromMap` returns an empty array
**And** the per-site data store's `proxyConfigurations` is cleared
**And** the site falls back to system default routing

---

### Requirement: PROXY-006 - Platform-Aware UI

Proxy configuration UI SHALL only be displayed on supported platforms.

#### Scenario: Hide proxy UI on unsupported platforms

**Given** the app is running on Windows
**When** the user opens site settings
**Then** the proxy configuration options are not displayed
**And** the site uses system default proxy automatically

#### Scenario: Show proxy UI on supported platforms

**Given** the app is running on Android, iOS 17+, macOS 14+, or Linux
**When** the user opens site settings
**Then** the proxy type dropdown and address field are displayed

`PlatformInfo.isProxySupported` is true on iOS 17+ / macOS 14+ only
(`appleOsMeetsFloor` over `Platform.operatingSystemVersion`); the fork's
`proxyConfigurations` bind is `#available(iOS 17.0, macOS 14.0, *)` and
no-ops below it. Below the floor the controls are hidden and a persisted
non-DEFAULT proxy (from a backup, a QR, or the app-wide proxy) makes the
webview fail closed (`proxyUnavailable`, blank load) instead of routing
through the system default (LEAK-003).

---

### Requirement: PROXY-007 - Localhost Bypass

The proxy configuration SHALL bypass localhost addresses to ensure local
resources work correctly. It SHALL achieve this without installing a
bypass list of its own.

#### Scenario: Access localhost without proxy (Android)

**Given** a SOCKS5 proxy is configured on Android
**When** the site accesses localhost:3000
**Then** the request connects directly, not through the proxy

Chromium bypasses loopback destinations of its own accord, so the app
passes an empty `bypassRules`. The earlier `<local>` entry was never what
made loopback reachable; it additionally exempted every dotless hostname,
which LEAK-011 now forbids. Defeating the loopback default takes an
explicit `<-loopback>`, which the browser test tier passes so a fake
origin on 127.0.0.1 goes through the proxy under test.

On iOS / macOS the `Network.framework` `ProxyConfiguration` API does not
expose a per-config bypass list; localhost routing is governed by
Apple's defaults (loopback addresses bypass automatically for HTTP
CONNECT and SOCKS5 proxies).

---

### Requirement: PROXY-008 - Android / iOS Concurrency Asymmetry

The system SHALL preserve per-site proxy semantics on every supported
platform. The runtime mechanism differs: iOS 17+ / macOS 14+ MUST run
distinct-proxy sites concurrently; Android whose WebView reports
`MULTI_PROFILE` MUST route each site concurrently through the relay
(PROXY-013) and MUST NOT dispose them; Android whose WebView does not MUST
serialise them by disposing any loaded site whose effective proxy differs
before the process-wide override flips. The restore decides which of the
two Android bindings a run takes, once (PROXY-027).

Disposed means quiet, not only dropped. The Android plugin destroys a
native webview only after it has loaded `about:blank`, and until then it can
still send: on the emulator its icon fetch left through the next site's proxy
once the override had flipped, after it had been told to stop. Every
webview that runs as a site SHALL therefore keep its site's place on the
process-wide rule until it has been told to load nothing more from the
network, to stop what it is loading, and its native view has been destroyed
(the fork answers `whenWebViewDestroyed` once it has, on Android and Linux),
and an override write asked for meanwhile SHALL wait for that, for at most
a few seconds, so a destroy that never comes does not hold every later
switch: the site's own webview, a nested screen
opened as the site (whose route's future completes before it leaves the
tree), and a background wake's headless check of it (NOTIF-016). A popup a
page opened holds no place of its own: it runs on its opener's, so it SHALL
stop loading and close when its opener is told to. Android blocks the
webview's network loads and then stops it: Chromium applies the block to a
request only as its interception starts, so one already past that point is
cancelled by the stop, not the block (BUG-037). Only Android without
per-site profiles has the one rule: every other host binds a proxy per store
or routes it (PROXY-027).

A request a disposed webview had already handed to Chromium's network service
(a favicon or other image fetch) can still outlive `WebView.destroy()` and
reach the next site's proxy after the override flips. The serialise-and-destroy
above closes the common case, not this residual; on Android without per-site
profiles it is not closable without a per-site network context (`MULTI_PROFILE`,
PROXY-013) or dropping per-site proxy, and per-site proxy is kept. It is
accepted as a platform limitation, tracked as SEC-052
(`docs/security/2026-11-07-review.md`) and BUG-037.

Every nested screen SHALL open through the activation's nested open, a
typed address, a link menu's Open and a nested fallback as much as a routed
link: it is what puts the site's route in force and lists the screen on the
rule. A screen pushed past it would run on whatever route was in force and
hold none of its own.

#### Scenario: iOS / macOS — concurrent per-site proxy

**Given** container mode is active on iOS 17+ / macOS 14+
**And** Site A (`accountA.example.com`) and Site B (`accountB.example.com`)
are both loaded
**When** Site A is configured with proxy P1 and Site B with proxy P2
**Then** each site genuinely uses its own proxy at the same time
**Because** the proxy is attached to the per-site `WKWebsiteDataStore`,
which is partitioned per `siteId`

#### Scenario: Android — proxy-mismatch unload on activation

**Given** Site A is loaded on Android with HTTP proxy P1
**And** Site B is configured with SOCKS5 proxy P2
**And** router mode is NOT active
**When** the user activates Site B
**Then** every loaded site whose effective proxy differs from Site B
(including Site A) is disposed *before*
`ProxyController.setProxyOverride` applies P2 globally
**And** the data model preserves Site A's P1 setting

#### Scenario: Android — a disposed webview sends nothing through the next proxy

**Given** Site A is loaded on Android with HTTP proxy P1
**And** router mode is NOT active
**When** Site A is disposed so that Site B, on proxy P2, can load
**Then** Site A's webview is told to block network loads and to stop what
it is loading before `ProxyController.setProxyOverride` applies P2
**And** P2 is applied only once the plugin reports Site A's native webview
destroyed, or the wait for it has run out
**And** no request for Site A reaches P2, an icon fetched while the plugin
tears the webview down included

#### Scenario: Android — a nested screen and a wake check leave their route quiet

**Given** router mode is NOT active
**When** a nested screen running as Site A pops, or a background wake ends
its headless check of Site A
**Then** that webview is told to block network loads and to stop what it
is loading, and its native view is destroyed, before Site A leaves the
process-wide rule
**And** an override write for another proxy asked for meanwhile waits

#### Scenario: Android — a popup goes with the webview that opened it

**Given** router mode is NOT active and Site A's webview has a popup open
**When** Site A's webview is told to block network loads (it is unloaded,
or the nested screen it ran in pops)
**Then** the popup is told to block network loads first and its window
closes
**And** Site A leaves the process-wide rule only after both

#### Scenario: Android — a typed address opens its nested screen on its route

**Given** router mode is NOT active and Site A is on screen
**When** the user types another site's address into Site A's URL bar and it
opens in a nested screen
**Then** the screen opens through the activation's nested open
**And** it is listed on the process-wide rule as Site A's nested screen

#### Scenario: Android — no background load on another route

**Given** Site A is loaded on Android with HTTP proxy P1
**And** router mode is NOT active
**And** Site B is a notification site configured with proxy P2
**When** the app auto-loads notification sites at launch
**Then** Site B is not loaded in the background
**Because** a background load runs no residency plan, so it cannot unload
Site A, and building Site B's webview applies P2 to the process-wide
override, which would carry Site A's requests through P2
**And** Site B loads when the user activates it, which unloads Site A first
**And** `formal/activation.tla`'s `Inv_OneRoute` holds every interleaving of
taps and preloads to it (`activation_proxy.cfg`; the `preloadmismatch`
mutant is the guard without the check). History:
[BUG-037](../../../docs/bugs/037-background-load-on-another-route.md)

#### Scenario: Android — a loaded site's proxy changed in its settings

**Given** Sites A and B are loaded on Android with HTTP proxy P1
**And** router mode is NOT active
**When** the user saves Site A's settings with proxy P2
**Then** Site B is unloaded before the override flips to P2
**And** Site A's webview takes P2
**And** a site whose webview is not built takes its new proxy only when it
is built, so saving it moves no rule under the loaded sites

#### Scenario: Android — a nested open asks again before the proxy moves

**Given** Site A is loaded on Android with HTTP proxy P1
**And** the user opens a link nested in Site B, configured with proxy P2
**When** a site on P1 loads while the open unloads Site A, or while the
override flips
**Then** the open unloads it too before its screen goes up
**And** the screen and every loaded site run one route (`Inv_OneRoute`
over the running sites: `activation_nested*.cfg`; `nestedonce` is the open
that does not ask again once the proxy moved)

#### Scenario: Android — a site's own nested screen beside its moved slot

**Given** Site A, on HTTP proxy P1, is on screen on Android with router mode
NOT active
**And** Site A has a nested screen up, which runs as Site A on P1
**When** Site A's active tab moves to a tab that runs as Site C, on proxy
P2 (a child tab, LIR-032, or a reroute, LIR-034)
**Then** Site A's slot leaves the loaded sites in that turn and does not
open again while the screen is up
**And** once the screen pops, the slot opens as Site C, whose plan finds
the screen gone
**And** a nested open of Site A while its slot runs as Site C unloads that
slot first: the screen runs as Site A, whatever the slot shows
**And** `Inv_OneRoute` reads a slot as the site it runs as and a nested
screen or a wake's check as its own site
(`activation_tabs_child_nested_containers.cfg`; `reopenbesidenested` and
`screenskipsslot` are the two halves undone)

#### Scenario: Android — a nested open is an input

**Given** a tap on Site A is in flight
**When** a link opens Site B nested, on another proxy
**Then** the open supersedes the tap, as a second tap would
**And** a tap that lands while the open unloads supersedes the open, whose
unloads then spare the tapped site (PAUSE-006)
**And** when the open unloaded the site on screen, that site comes back
once the screen pops
**And** however the open ends, its claim on the override goes with it, so
the next write is not refused for a screen that never went up (the walks'
`ProcessRoute`, empty once settled)

#### Scenario: Android — a preload asks again at its commit

**Given** a notification site is preloading at launch on proxy P1
**When** a nested screen on P2 goes up before the preload commits
**Then** the preload does not load (`preloadunchecked` is the commit that
does not ask)

#### Scenario: The process-wide rule moves one write at a time

**Given** two writes of the process-wide override, one with a credentialed
proxy that starts the relay first
**Then** the second's relay and override calls begin only once the first's
have landed (`ProcessRoute`)
**And** in a debug build a write asserts that nothing else running on the
rule needs another route

#### Scenario: Android — no unload under router mode

**Given** the same two sites on Android
**And** router mode is active
**When** the user activates Site B
**Then** Site A remains loaded
**And** `SiteUnloadEngine.indicesToUnloadForProxyMismatch` is called with
a `RoutedProxy` topology, under which only sites sharing the default
profile contend

#### Scenario: Mixing platforms via settings backup

**Given** a settings backup is exported on iOS with two distinct
per-site proxies
**When** the backup is imported on Android
**Then** both per-site values are preserved in the data model
**And** whichever site is currently active drives the global
`ProxyController` state; switching between them cold-starts the other
under the proxy-mismatch unload rule above

### Requirement: PROXY-009 - Per-site DEFAULT inherits global

When a site's [ProxyType] is `DEFAULT`, the effective proxy SHALL fall
through to the app-global outbound proxy configured in App Settings →
Outbound proxy. This applies in both directions: webview navigation
(`ProxyManager.setProxySettings` on Android, `proxySettings` on
iOS / macOS via `resolveEffectiveProxy`) and Dart-side outbound HTTP via
the `outboundHttp` factory.

See [LEAK-001](../ip-leakage/spec.md) for the full precedence ladder and
fail-closed semantics.

#### Scenario: Site with DEFAULT inherits global HTTP proxy

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**And** site "Acme" has Proxy Type `DEFAULT`
**When** the user opens "Acme"
**Then** webview navigation routes through `HTTP 10.0.0.1:8080`
**And** any per-site Dart-side fetch (favicon, download) routes through
`HTTP 10.0.0.1:8080` as well

---

### Requirement: PROXY-010 - A field the selected type hides keeps its stored value

A proxy configuration SHALL survive a round trip through a type that does not
render it. Switching a setting from a typed gateway to DEFAULT, to TOR, or to
a library entry (PROXY-030) and back SHALL restore the address and credentials
the user last entered, so trying another route for an afternoon does not cost
a configuration they then have to retype.

- **One place decides it.** `applyProxyForm` in
  [lib/services/proxy_form_engine.dart](../../../lib/services/proxy_form_engine.dart)
  is the only reader of this rule, shared by the per-site Network screen
  (NET-001) and the app-wide proxy form, so the two cannot disagree about it
  (PROXY-019). A field the selected type renders is authoritative and
  emptying it is how its value is removed; a field the type does not render
  SHALL NOT be written back, because its controller still holds whatever was
  last drawn.
- **What carries over.** The address under DEFAULT, TOR, a saved proxy and a
  saved gateway; the credentials under those types, and while saved
  credentials are picked. A typed gateway SHALL instead drop a
  saved-credentials reference, which fits saved gateways only and would fail
  closed on a typed one (PROXY-030).
- **A stored address is not a destination.** Because a setting keeps an
  address its type does not use, no consumer SHALL dial the stored address
  without resolving the type first: `resolveEffectiveProxy`, then
  `expandTorProxy` for TOR. A rule or route built for a Tor site out of that
  leftover address would reach an unrelated proxy in clear. Both the
  process-wide rule (`webview_proxy.dart`) and the router's routes
  (`proxy_router_engine.dart`) SHALL carry the endpoint the runtime serves
  with the site's own credential, and drop the route when the runtime is not
  up rather than send the site elsewhere (TOR-008). Gated by
  `test/js/process_wide_tor_isolation.test.js`.

#### Scenario: A trip through the library keeps the typed gateway

**Given** a site's proxy is SOCKS5 `127.0.0.1:1080` with credentials
**When** the user picks a saved proxy, saves, switches back to SOCKS5 and
saves again
**Then** the address and credentials are the ones first entered

#### Scenario: A typed gateway drops a saved credential it cannot use

**Given** a setting on a saved gateway with saved credentials picked
**When** the user switches the type to SOCKS5 and saves
**Then** the stored saved-credentials reference is null
**And** the address and credentials are what the fields held on screen

#### Scenario: A Tor site never dials the address it kept

**Given** a site that was SOCKS5 `10.0.0.1:8080` and is now TOR
**When** a proxy rule or a router route is built for it
**Then** it names the loopback endpoint the Tor runtime serves, carrying the
site's isolation tag as the SOCKS username
**And** `10.0.0.1:8080` appears in no rule and no route

---

### Requirement: PROXY-019 - Credentials are the fields, and the form can be tested

The proxy credential pair SHALL be stored as the form holds it: a visible
username or password field is written verbatim on save, and emptying a
field is the only way to remove that credential. No separate flag SHALL
gate whether credentials are saved.

The rule for which fields are authoritative lives in one place,
`applyProxyForm` in
[lib/services/proxy_form_engine.dart](../../../lib/services/proxy_form_engine.dart),
shared by the per-site and app-wide proxy forms. A field the selected type
does not render is not written back and keeps its stored value, which
PROXY-010 states in full.

The forms SHALL also offer a connection test that sends one request
through the configuration currently in the form — not the persisted copy
— and reports which of these happened: reachable, credentials rejected,
or not reached. The test SHALL route through the same
`resolveEffectiveProxy` / `outboundHttp` seam as any other Dart-side
call, so a configuration that fails closed there (Tor not bootstrapped,
malformed address) reports as not reached rather than silently probing
over the device IP.

A route that resolves to Tor, including a DEFAULT site under an app-wide
Tor, SHALL hold the runtime for the length of the test
(`TorTestHolder`), since a Tor choice not yet saved has no other holder,
and SHALL give it up to the test's timeout to come up or fail before the
probe. A Tor route that is still blocked SHALL say what the runtime is
doing (`TorRoute`): not running, starting, bootstrapping and how far, or
the runtime's own error (for an external tor, which address did not
answer), never a bare "not bootstrapped". The connection indicator
(PROXY-031) SHALL NOT start Tor: an indicator coming on screen is not the
user asking for it.

The probe target is the site's own origin where there is one, and the
fixed `https://example.com` otherwise. A site whose host is a private or
loopback literal falls back to the fixed target: PROXY-007 exempts those
from the proxy, so testing against one would report success without a
byte having crossed it.

With no site to ask for, a route that resolves to Tor SHALL ask the Tor
Project's check, `https://check.torproject.org/api/ip`, in place of
example.com, and report what it answers: that the request left from a Tor
exit, with that exit's address, or that it did not, with the address it
came from. example.com was chosen so no third party learns which proxy the
user is setting up; through Tor the check learns only that a Tor client
asked. A reply the verdict cannot be read from (another status, a body
that is not `{"IsTor": bool, "IP": string}`, more than 4 KiB) reports the
route reachable, without a verdict. A site's own test keeps the site's
origin: whether the site answers over Tor is its question.

#### Scenario: A password with no username survives a save

**Given** a site's proxy is SOCKS5 with a password stored and no username
**When** the user opens site settings and saves
**Then** the credentials section is already expanded, showing the stored
password
**And** its subtitle says the pair is incomplete
**And** the saved settings still carry the password

#### Scenario: Clearing a field removes the credential

**Given** a site's proxy has both a username and a password
**When** the user clears both fields and saves
**Then** the stored username and password are both null

#### Scenario: Switching to TOR and back keeps the manual configuration

**Given** a site's proxy is SOCKS5 `127.0.0.1:1080` with credentials
**When** the user switches the type to TOR, saves, switches back to
SOCKS5 and saves again
**Then** the address and credentials are the original ones (PROXY-010)

#### Scenario: The test names a rejected credential

**Given** a proxy that answers with `407 Proxy Authentication Required`
**When** the user taps Test connection
**Then** the result reads as rejected credentials, not as an unreachable
proxy

#### Scenario: The test never falls back to a direct connection

**Given** a site set to TOR while the Tor runtime is not bootstrapped
**When** the user taps Test connection
**Then** `outboundHttp.clientFor` returns blocked
**And** the result reads as not reached, carrying the reason
**And** no request leaves over the device IP

#### Scenario: Testing a Tor choice before saving it

**Given** Tor (external) is on and nothing has started Tor
**And** the user picks Tor for a site and does not save
**When** the user taps Test connection
**Then** Tor is started for the test and the external tor is asked
**And** the result is the request's outcome, or names the address that did
not answer
**And** the test's hold on Tor ends with the test

#### Scenario: The app-wide Tor test asks whether it is Tor

**Given** the app-wide proxy is Tor, and Tor is up
**When** the user taps Test connection
**Then** the request goes to `https://check.torproject.org/api/ip` through
Tor on the app-global circuit
**And** the result reads "Tor works, through exit" and the exit's address
when the check answers `IsTor: true`
**And** reads as not through Tor, with the address seen, when it answers
`IsTor: false`

---

### Requirement: PROXY-021 - Android authenticated proxy via local relay

On Android, a proxy whose effective settings carry credentials SHALL be
served through a native loopback relay rather than by embedding credentials
in the `inapp.ProxyController` proxy rule. Android WebView's
`ProxyController` has no proxy-authentication primitive and Chromium rejects
a proxy rule containing userinfo, which silently degrades to a direct
connection. The relay ([`ProxyRelay`](../../../android/app/src/main/kotlin/org/codeberg/theoden8/webspace/proxy/ProxyRelay.kt))
SHALL accept HTTP proxy traffic on a loopback address, forward it to the
configured upstream, and inject the upstream credentials — HTTP
`Proxy-Authorization: Basic` for HTTP/HTTPS upstreams, the RFC 1929
username/password handshake for SOCKS5. WebView SHALL be pointed at
`http://<loopback address>:<port>` with no credentials in the rule; the
address is the one PROXY-024 binds, not a fixed `127.0.0.1`.

The relay SHALL bind a fresh random ephemeral port chosen by the OS on every
(re)start, SHALL bind to the loopback interface only, and SHALL NOT persist
the port. Unauthenticated Android proxies, and all non-Android platforms,
SHALL continue to use the direct `ProxyController` / native per-store path
and SHALL NOT start the relay.

#### Scenario: Authenticated HTTP proxy routes through the relay

- **GIVEN** the app runs on Android
- **AND** a site's effective proxy is `HTTP proxy.example.com:8080` with a username and password
- **WHEN** the proxy is applied
- **THEN** the native relay is started for that upstream
- **AND** `ProxyController` is set to `http://127.0.0.1:<ephemeral-port>` with no credentials
- **AND** the relay forwards `CONNECT` requests to the upstream with a `Proxy-Authorization: Basic` header derived from the credentials

#### Scenario: Authenticated SOCKS5 proxy performs RFC 1929 handshake

- **GIVEN** the app runs on Android
- **AND** a site's effective proxy is `SOCKS5 proxy.example.com:1080` with a username and password
- **WHEN** a request is made through the relay
- **THEN** the relay performs the SOCKS5 greeting offering username/password auth
- **AND** completes the RFC 1929 username/password sub-negotiation with the configured credentials before issuing the SOCKS CONNECT

#### Scenario: Unauthenticated proxy bypasses the relay

- **GIVEN** the app runs on Android
- **AND** a site's effective proxy has no credentials
- **WHEN** the proxy is applied
- **THEN** `ProxyController` is pointed directly at the upstream
- **AND** any relay started for a previous credentialed config is stopped

#### Scenario: Each start binds an independent loopback endpoint

- **WHEN** the relay is started
- **THEN** the bound port is an OS-assigned ephemeral port on the loopback interface
- **AND** neither the address nor the port is written to persistent storage

---

### Requirement: PROXY-023 - The relay serves only this app

Loopback keeps the listener off the network but not away from the device:
every other app holding `INTERNET` can reach `127.0.0.1:<port>`, and the relay
answers with the user's upstream credentials attached — an open proxy on their
account for as long as a credentialed site is loaded. Each accepted connection
SHALL therefore be checked against `/proc/net/tcp{,6}`: the peer's connection
appears as a row whose local port is the peer's and whose remote port is the
relay's, and field 7 names the UID owning it. The row SHALL be required to
carry this process's own UID; the port pair alone is the row *any* caller
creates, so a check that matched it and stopped would classify every caller as
OWN and reject nothing.

A readable table with no row for the peer, or one owned by another UID, is a
foreign process and the connection SHALL be closed before any upstream
connection is opened. An unreadable table is unverifiable, not hostile, and
SHALL be accepted, logged once per relay rather than per connection.

**Coverage.** `/proc/net` is readable only up to API 28: Android 10 denies it
outright rather than filtering it per-UID, so from API 29 every peer is
UNKNOWN and the check is inert. The app's `minSdkVersion` is 24, so this
covers API 24-28 and nothing above. No supported replacement exists —
`ConnectivityManager.getConnectionOwnerUid` answers only for the caller's own
`VpnService` tunnel, and TCP has no `SO_PEERCRED` — so on API 29+ no peer
lookup can answer. What stands there instead is the listener's address, not
this check: see PROXY-024.

Page script cannot reach the relay in the first place: `fetch` sends an
origin-form request line, which carries no host to forward and is answered with
`400`. This requirement is about other apps.

#### Scenario: A connection from another process is refused

- **GIVEN** the relay is running with a credentialed upstream on a readable table
- **WHEN** a connection arrives whose peer row carries another app's UID
- **THEN** the connection is closed without a response
- **AND** no upstream connection is opened, so no credentials are sent

#### Scenario: A matching port pair is not on its own sufficient

- **GIVEN** a readable table whose row for the peer is owned by another UID
- **WHEN** the peer is classified
- **THEN** it is FOREIGN, even though its local and remote ports match the
  relay's connection exactly

#### Scenario: The WebView's own connection is served

- **GIVEN** the relay is running
- **WHEN** the WebView in this process connects to it
- **THEN** the peer is found in this process's socket table and served normally

#### Scenario: An unreadable socket table does not break proxying

- **GIVEN** a device whose policy denies reading `/proc/net/tcp`
- **WHEN** a connection arrives
- **THEN** it is served, and the unverifiable check is logged once

---

### Requirement: PROXY-024 - The relay's loopback address is unguessable

On API 29+ no peer lookup can answer (PROXY-023), so the only thing between a
local app with `INTERNET` and the user's upstream credentials is the cost of
finding the listener. An ephemeral port alone is about 15 bits and a local
process scans that range in seconds.

The relay SHALL therefore bind a **random address within 127/8** drawn from a
cryptographic source, not `127.0.0.1`, and hand that address to
`ProxyController` alongside the port. The whole of 127/8 routes to the loopback
interface, and a connection to the same port on a different 127/8 address is
refused rather than aliased, so the address is roughly 24 further bits an
attacker must guess and not a decoration on the port.

The address SHALL be verified reachable from this process before it is used:
the relay connects to its own listener and falls back to `127.0.0.1` if that
fails. A device that will not route the random address loses the extra bits,
never proxying — and losing proxying is the IP leak PROXY-022 exists to
prevent.

#### Scenario: The listener is not on 127.0.0.1

- **WHEN** the relay starts on a device that routes 127/8 normally
- **THEN** its bound address is within 127/8 and is not `127.0.0.1`
- **AND** the proxy rule handed to `ProxyController` names that address

#### Scenario: The address is a barrier, not an alias

- **GIVEN** the relay is bound to a random 127/8 address
- **WHEN** a connection is made to `127.0.0.1` on the same port
- **THEN** it is refused

#### Scenario: An unroutable random address falls back rather than failing

- **GIVEN** a device on which the random 127/8 address binds but does not accept
  a connection from this process
- **WHEN** the relay starts
- **THEN** it rebinds on `127.0.0.1` and proxying continues

---

### Requirement: PROXY-022 - Auth proxy relay fails closed

The Android authenticated-proxy relay SHALL never open a direct connection
to an origin on behalf of a client; it SHALL only connect to the configured
upstream. When the upstream is unreachable or rejects authentication, the
relay SHALL return an error status (HTTP `502`) to the client and close the
connection.

A `CONNECT` through tor's SOCKS port SHALL be answered `200` before tor is
asked, and the relay SHALL wait up to 30 s for its reply. Chromium on Android
abandons a proxy tunnel 10 s after the `CONNECT`
(`kHttpProxyConnectJobTunnelTimeout`) and then gives the TLS handshake 30 s
(`kSSLHandshakeTimeout`); tor attaching a stream to a fresh circuit routinely
takes longer than the first, so answering only once tor has answered made a
Tor site time out. What the client sends in the meantime stays in the socket
until the splice reads it. When tor then fails, the relay SHALL close the
connection with nothing written to it, which the client sees as a failed
handshake. Any other SOCKS5 upstream SHALL be answered only once it has
replied, so its failure is a `502` the client can report as a proxy
failure. When the relay cannot bind its listener at all,
`ProxyManager.setProxySettings` SHALL throw and SHALL NOT clear the existing
proxy override — clearing it would let traffic flow directly and leak the
user's IP.

#### Scenario: Unreachable upstream does not leak direct

- **GIVEN** the relay is configured with an upstream that is unreachable
- **WHEN** a client opens a `CONNECT` request through the relay
- **THEN** the relay responds with `502`
- **AND** the relay does not connect the client directly to the requested origin

#### Scenario: A slow tor upstream does not time the tunnel out

- **GIVEN** the relay's upstream is a tor SOCKS port that takes 15 s to
  attach a stream
- **WHEN** a WebView opens a `CONNECT` through the relay
- **THEN** the relay answers `200` at once
- **AND** the WebView's TLS handshake completes through tor once it attaches

#### Scenario: A tor upstream that fails after the early answer

- **GIVEN** the relay answered a `CONNECT` through tor's SOCKS port
- **WHEN** tor replies that the host is unreachable
- **THEN** the relay closes the connection without writing to it
- **AND** the relay does not connect the client directly to the requested origin

#### Scenario: Any other SOCKS5 upstream answers before the client is answered

- **GIVEN** the relay's upstream is a SOCKS5 proxy that is not tor
- **WHEN** a client opens a `CONNECT` and the upstream replies that the host
  is unreachable
- **THEN** the client is answered `502`, not `200`

#### Scenario: Bind failure does not fall back to direct

- **GIVEN** applying a credentialed Android proxy
- **WHEN** the relay cannot bind a loopback port
- **THEN** `setProxySettings` throws
- **AND** the existing proxy override is left intact rather than cleared

---

### Requirement: PROXY-012 - Relay verifies the upstream's TLS identity

When the upstream proxy's type is HTTPS, the relay SHALL complete a TLS
handshake that verifies the server's certificate *identity* against the
configured upstream hostname — not only its chain against the system trust
store — before writing anything to the socket. A socket straight off
`SSLSocketFactory` performs no hostname check, and the first bytes the relay
writes are the user's `Proxy-Authorization: Basic` credentials followed by the
`CONNECT host:port` target, so an unverified handshake hands both to whoever
answered at that address.

When the handshake fails the relay SHALL close the socket and fail the
connection under PROXY-022 (`502` to the client). It SHALL NOT retry without
verification, downgrade to a plaintext hop, or fall back to a direct
connection.

#### Scenario: Certificate issued for another host is rejected

- **GIVEN** the upstream is `HTTPS proxy.example.com:8443` with credentials
- **AND** the host answering at that address presents a chain-valid certificate whose CN/SAN names `evil.example`
- **WHEN** a client opens a `CONNECT` request through the relay
- **THEN** the TLS handshake fails and the socket is closed
- **AND** the relay responds `502` to the client
- **AND** no `Proxy-Authorization` header and no `CONNECT` target is ever written to that socket

#### Scenario: Matching certificate proceeds to credential injection

- **GIVEN** the upstream is `HTTPS proxy.example.com:8443` with credentials
- **AND** the upstream presents a chain-valid certificate naming `proxy.example.com`
- **WHEN** a client opens a `CONNECT` request through the relay
- **THEN** the handshake completes
- **AND** the relay writes the `CONNECT` line and the `Proxy-Authorization: Basic` header over the encrypted socket

### Requirement: PROXY-013 - Per-site proxy router

Where container mode is available, the app SHALL route each site through
its own upstream proxy concurrently, rather than serialising mismatched
sites under PROXY-008. Android's delivery is below. Apple does not run the
router at all: it binds each store's own upstream (PROXY-026).

`ProxyController` SHALL be pointed once at a loopback relay
(`http://<127/8 host>:<ephemeral>`, no bypass entries -- LEAK-011) and
SHALL NOT be repointed on site activation. The host is the address the
relay actually bound, which is a random one in 127/8 rather than
`127.0.0.1`; the challenge answer is pinned to it as well as to the realm,
so a page serving its own `401` has to name an address it cannot read. The relay SHALL select each connection's
upstream from the `Proxy-Authorization` credential the WebView presents,
which the app answers per-WebView through `onReceivedHttpAuthRequest`.

Router mode SHALL be gated on `WebViewFeature.MULTI_PROFILE`. Chromium's
`HttpAuthCache` is owned by the `HttpNetworkSession` and its proxy entries
are not partitioned by `NetworkAnonymizationKey`, so without a per-profile
session every site would present the first site's credential. Where the
gate fails, PROXY-008 applies unchanged. The gate is per device; whether a
given site actually receives a profile is PROXY-018.

Where the gate holds, router mode SHALL be how Android carries every proxy,
for the whole run: the restore decides the binding from the isolation it
probed (`ProxyBinding.routed`, PROXY-027), and no setting turns it off.
It SHALL run with developer mode on or off. It shipped as an Experimental
switch behind developer mode (DEVTOOLS-011), and then as a **Proxy router**
switch in App settings > Network that kept PROXY-008 as the way back; both
are gone, and the pref they stored (`experimentalProxyRouter`) is no longer
read.

There SHALL be no fallback to PROXY-008 where the binding routes. A start
that fails (the relay does not bind, rejects the route table, the rule does
not apply, or the PROXY-015 proof does not hold) SHALL stand the router down
for the run: the relay stopped, the rule taken off it if it was pointed
there, and no other start tried until the next launch. A site with no proxy
then goes direct; a proxied site SHALL NOT load, and shows the block
(LEAK-010) instead. A proxied site built while a start is in flight SHALL
wait for it rather than show the block.

A DEFAULT site SHALL reach its origin the way the WebView reaches it with
no override (PROXY-001): through the proxy Android reports for that
destination, the network's HTTP proxy or the local one a PAC file runs
behind, with the system's bypass list applied, and directly only where the
system names none. The relay's own credential SHALL NOT reach that proxy,
and neither does any other: a system proxy that asks for a password refuses
the relay, and the site's load fails (HTTPAUTH-002).
A site with a proxy of its own reaches it directly, never through the
system's.

Every site's traffic waits on the relay's listener while router mode runs,
so the listener SHALL outlive a failed accept: an accept that fails while
it is bound (descriptors exhausted, say) is retried with a backoff, and the
loop ends only when the relay is stopped. A relay that stops answering
anyway is bound again (PROXY-032).

For the same reason a connection SHALL cost the relay no more than it
must. An established tunnel SHALL hold no thread of its own: one splice
thread carries every open tunnel and ends when the last one closes. Each
direction of a tunnel ends on its own: one side's end of stream is passed
on once what it sent has been written, and the tunnel closes when both
have ended or either side fails. A TLS upstream (an HTTPS proxy) is
spliced above its TLS layer, never on the socket beneath it.

Plain-http requests SHALL share one client connection, and one upstream
connection per destination (or per upstream proxy), as HTTP/1.1 keeps them
(RFC 9112 section 9.3). Each request on a kept connection SHALL be admitted
on its own credential and target exactly as the first was, so reuse carries
no request past a check, and framed by its own length; a request naming
both `Content-Length` and `Transfer-Encoding` is refused `400`, since the
next hop may frame it by the other. A response with no length ends the
client's connection. A request with no body that finds a reused upstream
connection closed is sent once more on a fresh one when its method is
idempotent (RFC 9110 section 9.2.2); any other closes the client's
connection unanswered, which the client, having reused it too, resends
where it may. An upgrade (`101`) is asked for as the client asked and then
spliced like a tunnel.

Router mode SHALL start only where some route resolves to a proxy: a
site's own, the app-wide one a DEFAULT site inherits (PROXY-009), or Tor.
With every route direct, the relay would carry every connection and the
PROXY-015 probe would hold the launch for nothing, so neither runs. The
launch starts it where a route is proxied, its checks ordered around the
launched site (PROXY-015); until the launch has decided, a route refresh
leaves the start to it. A run that starts with no proxy starts the router
with its first one: the refresh that installs the new route starts it,
before the proxied site's webview is built again.

Router mode costs a site with no proxy of its own two things it has with
the router off, because the one rule sends its traffic to the relay too:

| Cost | Why |
|---|---|
| No HTTP/3 | The WebView's rule takes only an HTTP, HTTPS or SOCKS proxy (`ProxyConfig.addProxyRule`), and Chromium carries a site's traffic through those as TCP tunnels, never QUIC; it admits a QUIC proxy only to Chrome's own IP Protection chains. The tunnel is TLS end to end, so the relay cannot carry it onward as QUIC without terminating it, which it SHALL NOT do |
| Fewer connections at once | Chromium caps the connections one network session holds through one proxy: 32 by default through WebView 148, 128 from WebView 149, against 256 for the whole session going direct. Each site's profile is a session of its own, so the cap is per site. An HTTP/2 site needs few; a busy HTTP/1.1 site may queue |

A site with a proxy of its own pays both under PROXY-008 too. Neither can
be avoided while the rule names the relay: its bypass list matches
destinations, not the site that asks, and a profile carries no proxy of its
own. An install with no proxy pays neither, since the router does not start.

#### Scenario: The default install engages router mode

**Given** an Android device whose WebView reports `MULTI_PROFILE`
**And** developer mode is off
**And** some site has a proxy
**When** the app starts
**Then** the relay is bound and two sites' containers are probed one after
the other (PROXY-015)
**And** router mode activates once both are attributed, the other sites
checked after the launch
**And** App settings offers no switch that turns it off

#### Scenario: A WebView without per-site profiles keeps PROXY-008

**Given** an Android device whose WebView does not report `MULTI_PROFILE`
**When** the app starts with two sites on different proxies
**Then** router mode does not activate
**And** opening one unloads the other under PROXY-008

#### Scenario: No proxy anywhere binds no relay, until the first one

**Given** an Android device whose WebView reports `MULTI_PROFILE`
**And** no site has a proxy, the app-wide proxy is unset and no site is on Tor
**When** the app starts
**Then** no relay is bound and no container is probed
**When** a proxy is then set on a site
**Then** the router starts before that site's webview is built again
**And** no rule ever names that site's proxy

#### Scenario: A start that fails leaves proxied sites blocked for the run

**Given** an Android device whose WebView reports `MULTI_PROFILE`
**And** the relay does not bind, or the PROXY-015 proof does not hold
**When** the start fails
**Then** the rule is taken off the relay, and a site with no proxy loads directly
**And** a proxied site shows the block and reaches no upstream
**And** no other start is tried until the next launch

#### Scenario: Two same-domain sites with different proxies stay loaded

**Given** container mode is active on Android
**And** Site A (`accountA.example.com`) uses SOCKS5 `127.0.0.1:9050`
**And** Site B (`accountB.example.com`) uses HTTP `10.0.0.1:8080`
**When** the user activates Site B while Site A is loaded
**Then** Site A is NOT disposed
**And** each site's next request reaches its own upstream

#### Scenario: The process-wide rule names the relay, not a site's proxy

**Given** router mode has come up
**When** `ProxyController.setProxyOverride` is applied
**Then** the rule URL is `http://<the address the relay bound>:<relay port>`
**And** it carries no site's proxy host, port, or credentials
**And** it is not reapplied when a site is activated

#### Scenario: A site left on the system default still reaches its origin

**Given** router mode is active
**And** Site C has proxy type `DEFAULT` and no app-global proxy is set
**When** Site C loads
**Then** its traffic arrives at the relay like every other site's
**And** where the network has a proxy, the relay tunnels through it, or
forwards plain http to it in absolute form, without the relay's credential
**And** a destination the system's bypass list names, or any destination
where the network has no proxy, gets a direct connection
**And** an onion host is refused before any proxy is asked (LEAK-016)

#### Scenario: A failed accept does not end the relay

**Given** router mode is active
**When** the listener's accept fails while it is bound
**Then** the relay retries it with a backoff and serves the next connection
**And** only stopping the relay ends the loop

#### Scenario: A deleted site's credential stops routing

**Given** router mode is active and Site A has a route
**When** Site A is deleted
**Then** the route table is reinstalled without Site A's credential
**And** a connection bearing that credential is answered `502`

#### Scenario: Falling back when the router cannot come up

**Given** the relay fails to bind, or rejects the route table, or the
process-wide override fails to apply
**Then** router mode is NOT reported active
**And** the proxy override is NOT cleared
**And** the app falls back to the PROXY-008 serialisation

#### Scenario: An open tunnel holds no thread

**Given** router mode is active
**And** sixteen tunnels are open and idle
**Then** no relay worker thread is held by any of them
**And** one splice thread carries them all, and ends when the last closes

#### Scenario: Requests on a kept connection are each admitted

**Given** router mode is active and a client keeps one connection open
**When** its first request bears Site A's credential and its second Site B's
**Then** each request reaches its own site's route
**And** a later request bearing an unknown credential is answered `502` and
the connection closes
**And** two requests to one origin on that connection share one upstream
connection

#### Scenario: Background-poll sites no longer contend

**Given** router mode is active
**And** two notification sites have different proxies
**Then** both may be enabled for background polling at once
**And** each poll reaches its own upstream with no reconfiguration

---

### Requirement: PROXY-018 - A site with no container profile is not its own identity

Router mode SHALL attribute traffic per *container profile*, not per site.
A site the app does not bind to a container profile -- an incognito site,
and an archive-tier site, which is always incognito -- SHALL present a
single shared credential rather than one of its own, and the app SHALL
keep evicting mismatched-proxy siblings within that group exactly as
PROXY-008 requires.

PROXY-013 gates on `MULTI_PROFILE` because Chromium's `HttpAuthCache`
lives in the `HttpNetworkSession` and its proxy entries are not
partitioned by `NetworkAnonymizationKey`. That gate answers whether the
*device* can give a site its own session; it does not answer whether
*this* site got one. A site that does not runs in the default profile,
sharing one session and one cached proxy credential with every other such
site -- the precise condition PROXY-013 names as unsafe.

Which sites those are is not this requirement's to decide: it is whatever
`siteOwnsContainerProfile` says, the same predicate the bind itself uses.
On Android today the answer is "all of them" -- incognito and
archive-tier sites bind a named profile there because Android has no
ephemeral one and an unbound site would leave its storage in the default
store (ARCH-006/ARCH-007), so the shared group is empty and this
requirement is inert. It was not inert before that rule changed, and one
predicate driving the bind, the routing identity, the eviction and the
probe is what makes routing follow the rule instead of restating it.

A per-site credential in that group is not a boundary. Chromium attaches
a cached proxy credential preemptively, so the first such site to
authenticate routes every later one, including after it has unloaded,
and nothing surfaces: the relay answers 200 and the page loads. One
shared identity whose upstream follows the active site of the group
removes the ambiguity, because a stale cached credential is then the
same credential and its route is current.

The shared identity SHALL carry no route when no site of the group is
active or loaded, so the relay answers `502` rather than sending the
next such site out through the previous one's upstream. Its route SHALL
be installed before the activating site can issue a request.

The PROXY-015 check SHALL attribute the shared identity like any other,
from the default profile its sites run in, before one of them presents it.

#### Scenario: Two sites the app did not bind to a profile

**Given** router mode is active on Android
**And** Site A is incognito with proxy P1
**And** Site B is incognito with proxy P2
**When** the user activates Site B while Site A is loaded
**Then** Site A is disposed before Site B's first request
**And** the shared identity's route names P2

#### Scenario: An incognito site does not evict a container-bound sibling

**Given** router mode is active on Android
**And** Site A is a normal site with proxy P1, loaded
**And** Site B is incognito with proxy P2
**When** the user activates Site B
**Then** Site A stays loaded
**Because** Site A has its own network session and its own cached
credential

#### Scenario: An unloaded shared-profile site has no route

**Given** router mode is active
**And** no incognito or archive-tier site is active or loaded
**Then** the route table has no entry for the shared identity

#### Scenario: A slot that comes to run as a shared-profile site leaves first

**Given** router mode is active on Android
**And** Site A runs in the shared profile with proxy P1, its slot on a tab
that runs as Site C, outside the shared profile
**And** Site B, in the shared profile with proxy P2, is being activated
**When** a reroute or a tab switch brings A's slot back to run as A
**Then** A's slot leaves the loaded sites in that turn and opens again as
its own activation, whose plan unloads what the shared identity's route
would move
**And** Site B never commits beside A on another route (BUG-037)

---

### Requirement: PROXY-014 - Relay stays unencrypted on loopback

The WebView-facing side of the relay SHALL be a plain HTTP proxy.

An HTTPS proxy rule causes Chromium to fail proxy authentication with
`net::ERR_PROXY_AUTH_UNSUPPORTED` without ever invoking
`onReceivedHttpAuthRequest`, which is the only per-WebView channel that
can carry a site's identity. TLS to a loopback listener in the same
process protects nothing, so the cost of omitting it is zero and the cost
of adding it is the whole feature.

#### Scenario: The relay is addressed over http

**Given** router mode is active
**Then** the proxy rule scheme is `http`
**And** the relay performs no TLS handshake with the WebView

### Requirement: PROXY-017 - Both proxy mechanisms agree on egress

For any per-site proxy configuration, router mode and the native
per-WebView binding SHALL send that site's traffic to the same
`(scheme, host, port)`, and SHALL agree on whether the site egresses
through a proxy at all.

Android routes by credential through the loopback relay because
`ProxyController` is process-wide; every other platform binds a proxy per
WebView. Two decision paths answering one question is how PROXY-016 got
in: the router encoded a Tor site's stale address as plain `http` while
the native path blocked it. The address parse SHALL therefore be a single
shared rule rather than a copy on each side.

#### Scenario: The same site configuration is resolved by both paths

**Given** any per-site proxy setting, including one inheriting the
  app-global proxy
**Then** the upstream router mode installs matches the upstream the
  native per-WebView binding would use
**And** where one refuses to egress, so does the other

#### Scenario: An IPv6 proxy literal

**Given** a site whose proxy address is a bracketed IPv6 literal
**Then** both mechanisms route it to that host and port
**And** neither drops the site for being unparseable

---

### Requirement: PROXY-016 - A Tor site is blocked, never downgraded

The route table SHALL NOT encode a `ProxyType.TOR` site as any other
proxy type, and SHALL NOT encode the address such a site carries. A TOR
route SHALL be the loopback SOCKS5 endpoint the Tor runtime is actually
serving, carrying that site's isolation tag as the SOCKS username -- the
same expansion the native per-WebView path applies, so PROXY-017 holds.
Where the runtime is not up the expansion yields nothing and the site
SHALL receive no route, so the relay answers `502` and the site cannot
reach the network.

Selecting TOR deliberately preserves the previous manual proxy address so
switching back restores it (PROXY-010), so a TOR setting normally carries
a stale address belonging to an unrelated proxy. Encoding it as a plain
proxy would send a site the user put on Tor through an unrelated host in
clear, which is the failure TOR-008 forbids: a missing resolver must never
mean "connect anyway".

This requirement used to say a TOR site receives no route at all, on the
grounds that the Tor runtime was Apple-only while the router was
Android-only, which is where the router runs. On Apple a Tor site's store
binds tor's SOCKS5 port directly with the site's own credential (PROXY-026),
so the route table is not in its path.

#### Scenario: A per-site Tor setting reaches the router

**Given** router mode is active
**And** the Tor runtime is up on a loopback SOCKS5 port
**And** a site's proxy type is TOR carrying a leftover manual address
**Then** the route table sends that site to the loopback SOCKS5 port
**And** the leftover manual address is not the upstream of any route

#### Scenario: The Tor runtime is not up

**Given** router mode is active
**And** a site's proxy type is TOR
**And** the Tor runtime is not serving a SOCKS5 endpoint
**Then** the route table contains no entry for that site
**And** the relay answers `502` for its traffic

#### Scenario: A default site inherits an app-global Tor setting

**Given** router mode is active
**And** the app-global outbound proxy is TOR
**And** the Tor runtime is not up
**And** a site is left on DEFAULT
**Then** the route table contains no entry for that site

---

### Requirement: PROXY-025 - A proxy credential reaches the platform's auth API

Where a per-site proxy carries credentials, the app SHALL deliver them in
every form the target platform reads, not only the one the URL carries.

`ProxyRule` exposes `url`, `username` and `password`. Linux's WPE binding
reads `url` alone, so credentials SHALL remain embedded as
`scheme://user:pass@host:port` userinfo. Apple's binding builds its
`ProxyConfiguration` endpoint from `URL.host` and `URL.port`, which
discards userinfo, and takes the credential from `username`/`password` to
hand to `ProxyConfiguration.applyCredential`; those fields SHALL therefore
be set whenever credentials exist.

A credentialed proxy delivered by URL alone authenticates with nothing on
Apple. The proxy answers `407`, the page fails, and the settings screen
still reports the proxy as configured -- the same "configured and not in
force" shape as BUG-014, arrived at from the app's side rather than the
platform's.

The app SHALL NOT refuse a credentialed proxy on Apple on the grounds that
the platform cannot authenticate. It can: BUG-014 attempt 80 measured two
container stores reaching two different upstreams through one relay
endpoint, told apart only by the credential each presented. WebKit bug
264309, which reported the header never being sent, is RESOLVED/MOVED and
was filed against a build two years older.

#### Scenario: A credentialed proxy is bound to a site

**Given** a site's proxy carries a username and password
**When** the per-WebView proxy settings are built
**Then** the rule's `username` and `password` fields carry them
**And** the rule's URL still carries them as userinfo

#### Scenario: An uncredentialed proxy

**Given** a site's proxy carries no credentials
**When** the per-WebView proxy settings are built
**Then** the rule's `username` and `password` fields are absent

---

### Requirement: PROXY-026 - Apple binds each store's real upstream, not a relay

Apple SHALL NOT run router mode. Each site's container data store SHALL
carry `proxyConfigurations` naming that site's **own upstream**, with its
credential in `ProxyRule.username`/`password` (PROXY-025).

The relay exists because Android has exactly one process-wide
`ProxyController` rule and Chromium caches a proxy credential per
`HttpNetworkSession` without partitioning it, so per-site proxies there need
something in front of them to fan out. Apple has neither problem:
`WKWebsiteDataStore` carries one proxy configuration per store, and BUG-014
BUG-014's remeasurement measured that delivering distinct upstreams AND distinct
credentials per store, on SOCKS5 (RFC 1929) and HTTP CONNECT (Basic) alike,
at any frame and on later navigations. A relay on Apple is therefore a local
hop that buys nothing while adding the credential-forwarding step PROXY-025
was a defect in. For Tor it is also strictly worse: `IsolateSOCKSAuth` keys a
circuit on the SOCKS credential tuple, and binding the site's own tuple to
the store hands tor the real per-site identity rather than depending on the
relay to re-present it upstream.

The implementation SHALL remain reachable behind
`ProxyRouterService.appleRelayEnabled`, which SHALL default false, so the two
platforms' router behaviour stays comparable in tests without a device. The
paragraphs below describe that path and apply only when it is enabled.

Every store SHALL be pointed at the relay, including a site whose own
effective proxy is DEFAULT. A store left unproxied would miss the
attribution probe and stand router mode down for every site; the relay
dials DEFAULT routes straight out.

The credential SHALL be presented preemptively via `applyCredential`
rather than in answer to a `407`. Android answers the challenge through
`onReceivedHttpAuthRequest`; WebKit exposes no equivalent for a proxy
challenge, and the relay's `407` is what an unattributable tunnel receives
rather than a step in the normal path.

A WebView the app cannot name a site for SHALL NOT be routed. It has no
row in the route table, and the shared-profile identity belongs to a group
it is not part of, so routing it there would put it on another site's
circuit; it keeps its own rule instead.

The relay on this platform SHALL be the in-process `LocalProxyRelay`
rather than the Android relay plugin, and SHALL speak HTTP CONNECT even
where the upstream is SOCKS5.

#### Scenario: Two sites with different proxies stay loaded

**Given** two sites on macOS have different upstream proxies
**When** both are loaded at once
**Then** each store's proxy configuration names that site's own upstream
**And** each presents its own credential
**And** neither site is unloaded for a proxy mismatch

#### Scenario: A site left on the system default

**Given** router mode is active on macOS
**And** a site's effective proxy is DEFAULT
**Then** that site's store is still pointed at the relay
**And** the relay dials its origin directly

#### Scenario: A webview with no site identity

**Given** router mode is active on macOS
**And** a webview is built without a site id
**Then** its store is not pointed at the relay
**And** it carries its own proxy rule instead

#### Scenario: The attribution probe travels the relay

**Given** router mode is activating on macOS
**When** the PROXY-015 probe drives a site's container
**Then** the probe's webview carries that site's relay credential
**And** the relay records the probe nonce against that site

---

### Requirement: PROXY-015 - Router mode verifies attribution on the device

Before router mode is treated as active, the app SHALL prove on the
running device that profiles present their own proxy credential, and no
webview SHALL present a routing identity's credential before this run has
shown that identity's profile presents its own.

A check drives the profile an identity runs in (a site's container, or the
default profile for the identity every site without one shares, PROXY-018)
to fetch a unique probe host under `.webspace-probe.invalid`. The relay
SHALL answer probe hosts itself and SHALL NOT open any upstream for them,
recording only which credential carried which nonce. A check passes only
when its nonce comes back attributed to the identity it checked; a probe
that reports nothing is asked once more, and one that comes back carrying
another identity's credential is not.

A profile that shares another's auth cache shows it only to a check that
starts after the other's ended: Chromium then sends the cached credential
with the probe before any challenge. Checks run side by side all start
cold, each answers its challenge with its own credential, and a device
whose profiles share one cache passes them all. The launch SHALL therefore
wait for a proof of two identities checked one after the other, the first
of them the identity of the site the launch opens when the route table
holds it, so the launched webview waits for no third check; a failed
proof, a probe that fails to run, or a missing pair prevents activation and
stands the router down for the run (PROXY-013): no proxied site loads, and
there is no PROXY-008 to fall back to. The other identities, and any that appear
later in the run, SHALL be checked after the proof, a few at a time, each
against profiles whose caches are already warm, so the launch waits about
two probes however many sites there are. None of them SHALL start before
the launched page has settled or its wait has run out, so their probes do
not load beside it.

A webview's challenge for an identity not yet checked SHALL wait for that
identity's check, which runs at once if it is still queued: a site opened
before its check is held, and nothing reaches its upstream meanwhile. A
check that fails after the proof SHALL stop routing the identity it
checked and the identity whose credential its probe carried, whose
credentials are answered `502` for the rest of the run, so their sites
fail closed. Router mode stays up for every other identity: standing it
down mid-run would move loaded sites onto another route.

Until the proof passes, no challenge is answered: the grid takes taps
while the proof runs, and a site opened then waits for it. A proof that
fails takes the rule off the relay, so the requests that waited fail and a
site with no proxy goes direct; no site has loaded through another route,
which is what a stand-down after the proof would risk. Router mode does
not stand down once its proof has passed (BUG-037).

This exists because the failure it detects is otherwise invisible.
Chromium caches a proxy credential per `HttpNetworkSession` and does not
partition proxy entries by `NetworkAnonymizationKey`, so on a device
where container profiles shared a session, every site would present
whichever credential was cached first. Pages would load, the relay would
return `200`, and one site would be exiting through another site's proxy
with nothing raised anywhere. A successful check also warms its profile's
auth cache, so a service worker, which cannot answer a challenge, has a
credential to send.

#### Scenario: A device that attributes correctly activates

**Given** router mode is starting with sites A, B and C
**When** A's container fetches its probe host, and then B's
**And** the relay records each nonce against the site that fetched it
**Then** router mode activates
**And** C is checked after the launch

#### Scenario: The launched site is proven first

**Given** router mode is starting with sites A, B and C
**And** the launch opens C
**When** the launch's proof runs
**Then** C is checked first and A after it
**And** C's webview presents its credential without waiting for another
check

#### Scenario: Queued checks wait for the launched page

**Given** router mode came up after checking C and A, at a launch that
opened C
**And** C's page has not settled
**Then** B is not checked yet
**And** B is checked at once if B's webview asks
**And** otherwise B is checked once C's page has settled

#### Scenario: A device that mixes credentials is refused

**Given** router mode is starting with sites A and B
**When** B's probe, which starts after A's ended, comes back carrying A's
credential
**Then** router mode is NOT activated
**And** the relay is stopped
**And** the app falls back to the PROXY-008 serialisation
**And** the failure is logged naming the identity that could not be proven

#### Scenario: A site opened while the launch checks is placed as under PROXY-008

**Given** router mode is starting with sites A and B, on different
proxies, and its proof is still running
**When** the user opens A and then B
**Then** opening B unloads A
**And** if the proof then fails, only B is loaded when the relay stands
down

#### Scenario: An unproven site is treated as a failed one

**Given** site B's probe never reaches the relay, asked twice
**Then** router mode is NOT activated

#### Scenario: A site opened before its check waits for it

**Given** router mode came up after checking A and B
**And** D's check has not run yet
**When** D's webview is challenged by the relay
**Then** the challenge is answered only once D's check has passed

#### Scenario: A late failed check fails closed

**Given** router mode came up after checking A and B
**When** C's probe comes back carrying A's credential
**Then** neither A's nor C's credential routes for the rest of the run
**And** their challenges are not answered
**And** B keeps its route and router mode stays up

#### Scenario: An identity new to the run is checked as it appears

**Given** router mode is active and the launched page has settled
**When** a route for a new identity is installed
**Then** that identity is checked without waiting for a webview to ask

#### Scenario: A real WebView that fails the check falls back

**Given** an Android emulator whose WebView reports `MULTI_PROFILE`
**And** the probe is crossed so each site's nonce is fetched from the other
site's container
**When** the app starts
**Then** router mode is NOT active
**And** each site still reaches its own upstream, one at a time, under
PROXY-008

#### Scenario: A probe cannot egress

**Given** a probe request for `<nonce>.webspace-probe.invalid`
**Then** the relay answers it locally
**And** no upstream connection is opened for it
**And** the hostname cannot resolve, being under the RFC 2606 reserved
`.invalid` TLD

---

### Requirement: PROXY-027 - Where a proxy is enforced is named, not re-derived

The app SHALL decide once per process whether a per-site proxy is carried
by the site's own network store, by a single process-wide rule naming the
relay (PROXY-013), or by a single process-wide rule naming the site's own
proxy (PROXY-008), and every path that binds a store, flips a process-wide
override, or tears one down SHALL read that decision rather than test the
platform again.

Linux binds per store too. WPE scopes a proxy to a `WebKitNetworkSession`,
and every site's webviews run in a session of their own, the container's
or an incognito webview's ephemeral one, which holds the proxy it is built
with; the fork's process-wide override leaves such a session alone, so
nothing needs one rule. Every Linux build has those sessions: the fork's
Linux plugin needs WPE 2.40+ to compile and lists Linux as a container
platform, so the restore always chooses containers there. Older WPE is not
supported. An earlier form kept Linux process-wide and bound a container's
proxy per site at the call site anyway, so sites that could have stayed
loaded together were unloaded against each other, and an edited proxy
never reached a container's pinned session until its webview was rebuilt.

The decision SHALL be a pure function of the platform and, on Android, of
whether the restore found per-site profiles, evaluated through a seam that
takes both as arguments, so the cases are assertable on a host that is not
the one they describe. The restore SHALL decide it from the isolation it
probed, before any site's webview is built, and it SHALL be latched: a
WebView built under one binding must not be driven by another for the rest
of the run.

Router mode is the third value. It was once kept apart from the binding as
runtime state, because it could stand down mid-launch to PROXY-008. It no
longer does (PROXY-013), so whether the rule names the relay is as fixed for
the run as where the rule lives, and every path that must tell the two
Android rules apart reads one decision.

The Apple decision SHALL NOT be gated on developer mode or any other
opt-in. An earlier form of it was, on the belief that only one
`WKWebsiteDataStore`'s `proxyConfigurations` is honoured per process;
BUG-014 attempts 80 and 90 measured several stores reaching several
distinct upstreams at once, so the gate guarded nothing and would cost
every Apple user their per-site proxy.

#### Scenario: Apple

**Given** the host is iOS or macOS
**Then** the binding is per store
**And** it is per store whatever else is configured

#### Scenario: Android with per-site profiles

**Given** the host is Android and its WebView reports `MULTI_PROFILE`
**Then** the binding routes through the relay
**And** no process-wide rule ever names a site's proxy

#### Scenario: Android without them

**Given** the host is Android and its WebView does not report
`MULTI_PROFILE`
**Then** the binding is process-wide, naming the site's own proxy

#### Scenario: Linux

**Given** the host is Linux
**Then** the binding is per store
**And** each site's webview is built with its proxy, on its container's
session or its incognito webview's ephemeral one
**And** no process-wide override is written
**And** two loaded sites with different proxies stay loaded together
**And** a site whose proxy is edited has its webview rebuilt with the new
one

#### Scenario: One decision, not many tests

**Given** a path that binds a store, flips a process-wide override, or
tears one down
**Then** it reads the named binding
**And** it does not test the platform itself

---

### Requirement: PROXY-028 - A proxy change is in force for everything after it

On iOS and macOS, and on Android where the proxy router carries the site
(PROXY-013), once a site's effective proxy changes, no request the site
makes afterwards SHALL travel a connection opened on its previous route,
including requests to a host it had already reached.

A container's `WKWebsiteDataStore` keeps one network session for as long as
the store lives, and WebKit applies a SOCKS proxy change to that live
session in place: new connections take the new proxy, and connections
already pooled keep the old route and carry the site's next requests to the
same host (BUG-014 instance 8). The fork SHALL therefore make WebKit
rebuild a store's sessions whenever the store is given a proxy other than
the one it last had, which closes the connections opened on the old route.
A proxy the store already has is set as is: rebuilding then would cancel
the loads of the WebViews already on it. Cookies and storage are not
touched.

On Android the relay is the one proxy every profile's connections go to for
the whole run, so a profile's pooled tunnels to it outlive a route edit, and
the relay would carry them on to the old upstream. The relay SHALL therefore
hold every connection it carries past its handshake (a `CONNECT` tunnel, an
upgrade after `101`, spliced or pumped through a TLS upstream) to the
credential it was let through on and the route that credential had then, and
SHALL close it once the table no longer gives that credential that route:
when a table is installed, and when the relay stops. A table that gives a
credential the route it had, parsed anew, leaves its connections open. A
plain-http request needs no such hold, since each one is admitted on its own
credential (PROXY-013). `ProxyRelayConnectionsTest` and `SplicerTest` drive
the relay over real sockets; that Chromium then opens a new tunnel for the
site's next request is not measured on a device.

#### Scenario: A site moved from direct to Tor leaves through Tor

**Given** a site loaded a page directly
**When** the user moves it to Tor and it loads the same host again
**Then** the far side sees a Tor exit, not the device's address

#### Scenario: The same host after a proxy change uses the new proxy

**Given** a site loaded host H through proxy A over a kept-alive connection
**When** its proxy becomes B and it requests H again
**Then** the request reaches H through B
**And** proxy A carries nothing for the site after the change

#### Scenario: A route edit on Android closes the relay's tunnels on the old route

**Given** the proxy router carries sites A and B, each holding a tunnel
**When** site A's proxy changes, or is removed, and the relay is given the new table
**Then** the relay closes site A's tunnel
**And** site B's tunnel, whose route did not change, stays open

#### Scenario: Stopping the relay closes its tunnels

**Given** the proxy router carries a site holding a tunnel
**When** the relay stops
**Then** the tunnel closes

### Requirement: PROXY-029 - A site moved off its proxy stops using it

On every platform that binds a proxy per container (iOS 17+, macOS 14+, and
Linux), once a site's effective proxy
resolves to none, its next WebView SHALL NOT issue a request through the
proxy its container was given before.

The fork (`privacy-v12`) keeps one proxy entry per container for the life of
the process. A WebView built with `InAppWebViewSettings.proxySettings` writes
it, and `ProxyController.setProxyOverride(containerId:)` writes the same
entry; a WebView built naming no proxy leaves it in force, and only
`ProxyController.clearProxyOverride(containerId:)` or deleting the container
takes it off. The app therefore records every container it builds a WebView
on with a proxy (`ProxyManager.noteStoreProxy`, gated by
`test/js/container_proxy_ledger_funnel.test.js`), and a site build whose
binding names no proxy for such a container defers its first load, clears
the container through `ProxyController` from `setController`, and loads
after the clear returns.

The proxy is still set at WebView construction rather than through
`ProxyController`: construction binds it before the store's first request
with no await in between, and an incognito store has no container id to
address. `ProxyController` is used only for the clear, which construction
cannot express.

A failed clear SHALL leave the page blank rather than load it through the
proxy the site gave up, and the next build SHALL ask again. A site whose
proxy is unavailable (PROXY-016, LEAK-003) SHALL NOT have its container
cleared: that page stays blank, and a stale proxy is still a proxy.

#### Scenario: Proxy removed

**Given** a site on iOS 17+ loaded through SOCKS5 proxy A
**When** the user sets the site's proxy to DEFAULT with no app-wide proxy
**Then** the rebuilt WebView issues no request until its container's proxy
is cleared
**And** its first request goes direct, not through A

#### Scenario: Container never given a proxy

**Given** a site that has used DEFAULT since the app started
**When** its WebView is built
**Then** nothing is cleared and the first load is not deferred

#### Scenario: Clear fails

**Given** the clear for a site's container fails
**Then** the page stays blank
**And** the next build of that site clears again before loading

---

### Requirement: PROXY-030 - A proxy library of saved proxies, gateways and credentials

The app SHALL keep a proxy library of three kinds of named entry:

- a **gateway**: a type (HTTP, HTTPS or SOCKS5) and an address;
- **credentials**: a username and password, and the gateways they work on,
  at least one;
- a **saved proxy**: a gateway choice (typed, or a saved gateway) and a
  credentials choice (typed, or saved credentials that list that gateway).

The library SHALL be offered with developer mode on or off. It shipped first
behind developer mode and an Experimental **Saved proxies** switch
(DEVTOOLS-011); it graduated, and the switch and its pref
(`experimentalProxyLibrary`, written by v0.3.3 and no longer read) went with
it.

With both halves typed, a saved proxy is simply a proxy, and the user never
has to create a gateway or credentials entry for it. Those entries exist for
what is shared: one account that works on several gateways, several accounts
on one gateway. Tor SHALL NOT be a gateway: it is one built-in route with
per-site circuits (TOR-003), not an endpoint to share.

Wherever a proxy is chosen (a site's Network screen and the app-wide outbound
proxy), the app SHALL offer the saved proxies and the saved gateways by name
beside the plain types. A setting on a saved gateway SHALL offer the saved
credentials that list it, and typed credentials; a setting on a typed gateway
SHALL offer typed credentials only. Credentials SHALL NOT be offered for a
gateway they do not list, and moving a setting to such a gateway SHALL drop
the saved credentials rather than keep a pairing that cannot sign in.

A setting SHALL store references (`ProxyType.SAVED` + `savedProxyId`,
`ProxyType.GATEWAY` + `gatewayId`, `credentialsId`), not copies. They SHALL be
resolved at use by `resolveEffectiveProxy`, so every outbound seam that
already resolves through it (the native binding, the Android override and
relay, the router, Dart-side HTTP) takes the entries' current values. Editing
an entry SHALL therefore change every route that uses it, directly or through
a saved proxy, and SHALL dispose every loaded webview, as an app-wide proxy
change does.

A reference that does not resolve SHALL fail closed: a missing saved proxy,
gateway or credentials, or credentials paired with a gateway they do not
list. It resolves to SAVED with no address, which every seam treats as
unroutable, and SHALL NOT fall through to the app-wide proxy or to a direct
connection. Deleting an entry SHALL first say how many sites use it, through
a saved proxy included, and whether the app-wide proxy does, and that they
will be blocked. Deleting a gateway SHALL remove it from every credentials
entry's list. The Network row (NET-002), the site info sheet and the
connection indicator SHALL name what failed.

A setting SHALL keep its typed address and credentials across a switch to
the library and back (PROXY-010).

Settings that resolve to the same route have equal effective proxies, so
Android SHALL load them together under PROXY-008; one gateway with two sets
of credentials is two routes, kept apart unless router mode (PROXY-013) is
on.

Sharing a site by QR SHALL carry the resolved type, address and username in
place of the references, never a password; a reference that does not resolve
SHALL carry no proxy. A received payload that names the library SHALL be
refused, since the encoder never emits one.

#### Scenario: The library needs no developer mode

- **GIVEN** developer mode is off and the library holds saved proxy "Work VPN"
- **WHEN** the user opens a site's Network screen
- **THEN** its proxy picker offers "Work VPN"
- **AND** App Settings shows the Saved proxies row
- **AND** the Experimental group has no Saved proxies switch

#### Scenario: One VPN, typed once

- **GIVEN** the user adds a saved proxy "Home", SOCKS5 `192.0.2.1:1080`, with
  both halves typed
- **AND** sites Mail and Chat pick "Home"
- **THEN** both route through `192.0.2.1:1080`
- **AND** no gateway or credentials entry was created

#### Scenario: One account on several gateways

- **GIVEN** gateways "VPN US" and "VPN DE", and credentials "Alice" that list
  both
- **AND** site Mail uses "VPN US" with "Alice", and site Chat uses "VPN DE"
  with "Alice"
- **WHEN** the user changes Alice's password
- **THEN** both sites sign in with the new password

#### Scenario: Several accounts on one gateway

- **GIVEN** gateway "VPN DE" and credentials "Alice" and "Mail session" that
  both list it
- **AND** site Mail uses "VPN DE" with "Mail session"
- **THEN** Mail signs in to `de.gw:1080` as the Mail session user
- **AND** on Android without router mode, activating Mail unloads a loaded
  site that uses "VPN DE" with "Alice"

#### Scenario: Credentials are offered only where they fit

- **GIVEN** "Mail session" lists "VPN DE" only
- **WHEN** a site picks "VPN US"
- **THEN** "Mail session" is not offered
- **AND** a site that had "VPN DE" with "Mail session" and moves to "VPN US"
  has its credentials dropped

#### Scenario: A deleted entry blocks, it does not go direct

- **GIVEN** Mail uses saved proxy "Work VPN" and the app-wide proxy is HTTP
  `1.2.3.4:8080`
- **WHEN** the user deletes the gateway "Work VPN" is built on
- **THEN** the confirmation says one site uses it and will be blocked
- **AND** Mail's webview fails closed rather than loading
- **AND** no request from Mail goes through `1.2.3.4:8080` or direct

#### Scenario: A pairing that does not fit blocks

- **GIVEN** a site on "VPN US" with credentials that do not list it (a
  hand-edited backup, or a list edited since)
- **THEN** the site fails closed
- **AND** its Network row reads that the credentials don't fit the gateway

#### Scenario: The app-wide proxy can use the library

- **GIVEN** the app-wide proxy names "Work VPN"
- **AND** a site whose proxy type is DEFAULT
- **THEN** the site and the app's own downloads route through "Work VPN"

#### Scenario: A shared site carries the route, not the references

- **GIVEN** Mail uses "VPN DE" with "Mail session"
- **WHEN** the user shares Mail by QR
- **THEN** the payload's proxy is SOCKS5 `de.gw:1080` with the Mail session
  username
- **AND** the payload carries no password and no library id

---

### Requirement: PROXY-031 - A proxy in use says whether it answers

Wherever the app shows a proxy the user relies on, it SHALL show whether that
proxy answers: a coloured dot and one line, reading that the proxy works, that
it rejected the credentials, or that it could not be reached, and a progress
mark while it is checking. The check SHALL be one request sent through the
resolved proxy by the same `testProxyConnection` seam the connection test uses
(PROXY-019), so a route that fails closed there reads as not reached and never
probes over the device IP.

The indicator SHALL appear on every saved proxy in the library, under a
site's proxy picker and under the app-wide picker while they use the library,
and in a Connection row of the URL-bar site info sheet. That row SHALL name
the route the site's traffic takes: direct, the app-wide proxy, a saved proxy
or gateway by name, the site's own proxy, or Tor; the indicator is absent for
a direct route. The row SHALL be absent where the platform binds no per-site
proxy (PROXY-006).

A check SHALL run only when an indicator is shown and its last answer is
older than two minutes, or when the user taps it again; never on a timer,
which would be traffic the user did not cause. Answers SHALL be kept per
proxy configuration, password included, so every surface showing one proxy
agrees and an edited proxy is checked afresh. A route that does not resolve
SHALL name what failed without a probe. An indicator whose proxy changes
under it, as while an address is typed, SHALL wait a second before probing,
so no intermediate `host:port` is sent a request.

#### Scenario: The list shows which proxies are up

- **GIVEN** three saved proxies, one reachable, one refusing its password,
  one not listening
- **WHEN** the user opens Saved proxies
- **THEN** the rows read "The proxy works", "The proxy rejected these
  credentials" and "Could not reach the proxy"

#### Scenario: The site info sheet names the route

- **GIVEN** a site that names "Work VPN"
- **WHEN** the user opens the site info sheet from the URL bar
- **THEN** its Connection row reads "Work VPN", with the proxy's type and
  address beneath, and whether it answers

#### Scenario: No background probing

- **GIVEN** the saved proxies list was checked a minute ago
- **WHEN** the user opens it again
- **THEN** no request is sent
- **AND** tapping a row's check button sends one

### Requirement: PROXY-032 - A relay that stops answering is bound again

Every site's traffic waits on the router's relay (PROXY-013), so a relay
that stops answering SHALL be noticed and bound again, rather than leaving
every site failing until the app is restarted. A main-frame load that fails
with `ERR_PROXY_CONNECTION_FAILED` while the router runs SHALL ask whether
the relay still serves. Android files that error under
`PROXY_AUTHENTICATION`, so its name in the description is what identifies it.

The relay serves when a request sent to its endpoint is answered. A listener
whose accept loop is wedged still completes the TCP handshake from its
backlog, so an open socket proves nothing. The check SHALL reach no
upstream: its request line is malformed and is answered `400` before any
route is read.

- A relay that does not answer SHALL be stopped and bound again for the
  same run: the same realm and credentials on a new endpoint, the route
  table installed there and the process-wide rule pointed at it. The load
  that failed is then issued again. The PROXY-015 proof is not redone: it
  is of each profile's credential, not of the endpoint.
- A relay that answers SHALL have the rule pointed at it again, since a rule
  moved off it fails the same way. The load SHALL NOT be issued again, so a
  load that keeps failing cannot loop.
- Every site that loses the relay at once SHALL share one recovery.
- A relay that cannot be bound again SHALL take the router down for the run,
  and a proxied site shows the block (LEAK-010). The rule stays on the dead
  endpoint, where it leaks nothing; taking it off would send a proxied site
  that is already loaded out direct (BUG-037).

The relay SHALL log the end of its accept loop, whatever closed the
listener, and the app SHALL log a call the relay's channel refuses rather
than drop it. A relay that stops answering then says when. Lineage:
[BUG-042](../../../docs/bugs/042-router-relay-stops-answering.md).

#### Scenario: A relay that stopped answering is bound again

- **GIVEN** router mode runs with the relay on `127.63.9.212:43210`
- **AND** the relay's listener stops answering while the app is in the
  background
- **WHEN** a site's main-frame load fails with `ERR_PROXY_CONNECTION_FAILED`
- **THEN** the relay is stopped and bound again on a new port, with every
  route and the same credentials
- **AND** the process-wide rule names the new port
- **AND** the failed load is issued again and reaches the relay

#### Scenario: A relay that answers is not reloaded into a loop

- **GIVEN** router mode runs and the relay answers its check
- **WHEN** a main-frame load fails with `ERR_PROXY_CONNECTION_FAILED`
- **THEN** the rule is pointed at the relay again
- **AND** the load is not issued again

#### Scenario: A relay that cannot be bound again fails closed

- **GIVEN** the relay stopped answering and will not bind again
- **WHEN** a main-frame load fails with `ERR_PROXY_CONNECTION_FAILED`
- **THEN** router mode is down for the run and a proxied site shows the block
- **AND** the rule is not taken off the relay

### Requirement: PROXY-033 - A tunnel ends as its far side ended it

The router's relay (PROXY-013) sits between the WebView and every origin, so
the error a page shows is whatever the relay hands the WebView. A side of a
tunnel that fails (a reset, a timeout, a failed write) SHALL end the other
side with a reset, not a close: Chromium reports a reset as
`ERR_CONNECTION_RESET` and a close as `ERR_CONNECTION_CLOSED`, and without
the relay the WebView would have seen the reset. A side that closes cleanly
SHALL still be passed on as a close, after what it sent.

Each tunnel's end SHALL be logged in one line: the site, the target and the
address the relay reached, how long it lasted, which side ended it and with
what error, and how many bytes each side sent. A direct connect that fails
on one of a name's addresses SHALL log that address and its error. A page
that fails during its TLS handshake then says whether the far side answered
the client's hello at all.

#### Scenario: An origin that resets the handshake is reported as a reset

- **GIVEN** a site in router mode on a direct route
- **AND** its origin resets the connection once the client's TLS hello arrives
- **WHEN** the site loads the origin
- **THEN** the WebView reports `ERR_CONNECTION_RESET`, as it does with no relay
- **AND** the relay logs that reading from the upstream failed, with the bytes
  the client sent and none from the upstream

### Requirement: PROXY-034 - A change of the app-wide proxy reaches the relay before any webview is rebuilt

A proxy setting SHALL be a value: no holder of one (the app-wide proxy, a
site, a saved proxy, a settings form) can have it changed under it, so the
app-wide proxy and a site's proxy change only through their saves. An edit
of a settings form before a save moves nothing, and the save that follows
sees the change it applies: its route refresh and its webview reset run.
Every field of `UserProxySettings` is final, so a write in place does not
compile, and a change is a new value made by `copyWith`.

In router mode (PROXY-013), a change of the app-wide proxy SHALL have the
relay take the routes it implies before the loaded webviews are let go, so
a webview rebuilt for the change presents a credential the relay already
routes, rather than one it answers as unknown. Route tables SHALL be
installed one at a time, in the order they were asked for, and the relay's
challenge to a credential SHALL be answered only once any table in flight
has landed: a webview that reaches the relay first (one built before the
change, or a site that just joined) waits a moment for its route instead of
failing with `ERR_TUNNEL_CONNECTION_FAILED`.

#### Scenario: The app-wide proxy is switched back while its routes were dropped

- **GIVEN** router mode runs and the app-wide proxy is Tor, which nothing
  answers, so every site following it has no route
- **WHEN** the user picks no proxy and the setting saves
- **THEN** the save reports a change, and the relay takes a direct route for
  each site following the app-wide proxy
- **AND** only then are the loaded webviews let go, so none is rebuilt while
  the relay still answers its credential as unknown

---

### Requirement: PROXY-035 - The site info sheet switches the site's route

On a site's own page, the Connection row of the URL bar's site info sheet
(PROXY-031) SHALL open a list of the routes the site can switch to: the
app-wide proxy, every saved proxy by name, Tor where the Network screen offers
it, and the site's current setting when it is none of these (a saved gateway,
a typed proxy, or a saved proxy since deleted, named by its problem). Each
saved proxy SHALL show whether it answers, as the library does. The site's
current route SHALL be marked, and picking it SHALL change nothing. The list
SHALL end with a way into the site's settings.

Picking another route SHALL close the list and apply it as a save of the
site's Network screen applies a proxy, through the one path both take: the
same pick rule (a pick moves only the reference it names, typed fields kept
under PROXY-010, saved credentials kept only on a gateway they list), the
same steps before the webview is rebuilt (PROXY-008, PROXY-013), and a
rebuild at the page it was showing.

The row SHALL only name the route, as before, on a nested screen (whose
posture is fixed as it opens), on a hosted tab (whose route is another
site's), in a kiosk-locked shell (KIOSK-001), and where the platform binds no
per-site proxy (PROXY-006), where the row is absent.

The URL bar, the sheet's only way in, SHALL be shown by default
(`AppPref.showUrlBar`); a user who hid it keeps it hidden.

#### Scenario: Two taps to another saved proxy

- **GIVEN** a site on saved proxy "Work VPN", and saved proxy "Home router"
- **WHEN** the user taps the URL bar's info button, then the Connection row,
  then "Home router"
- **THEN** the list closes
- **AND** the site names "Home router" and its page loads again through it

#### Scenario: Switching away keeps the typed proxy

- **GIVEN** a site on typed SOCKS5 `10.0.0.1:1080` with a password
- **WHEN** the user switches it to a saved proxy, then back to SOCKS5 in its
  Network screen
- **THEN** the address and password are as they were

#### Scenario: The route the site has is no switch

- **GIVEN** a site on "Work VPN"
- **WHEN** the user picks "Work VPN" in the list
- **THEN** nothing is applied and the page does not reload

#### Scenario: A nested screen only names its route

- **GIVEN** a nested screen opened by a link
- **WHEN** the user opens its site info sheet
- **THEN** the Connection row names the route and opens nothing

## Data Model

### ProxyType Enum

```dart
enum ProxyType { DEFAULT, HTTP, HTTPS, SOCKS5 }
```

### UserProxySettings

```dart
class UserProxySettings {
  ProxyType type;
  String? address;   // Format: "host:port"
  String? username;  // Optional credentials
  String? password;
}
```

### iOS / macOS wire format

When passed through `inapp.InAppWebViewSettings.proxySettings`, the
settings are translated by `_proxySettingsToWebspaceProxy` in
[lib/services/webview.dart](../../../lib/services/webview.dart) into:

```dart
{
  'type':     'http' | 'https' | 'socks5',
  'host':     'proxy.example.com',
  'port':     8080,
  'username': 'optional',
  'password': 'optional',
}
```

`ProxyType.DEFAULT`, missing addresses, or malformed entries return
`null`. Since fork `privacy-v12` a WebView built with `null` leaves its
container's proxy as it was; clearing it is PROXY-029's job.

---

## Architecture

```
lib/settings/proxy.dart
├── ProxyType enum
└── UserProxySettings class

lib/services/webview.dart
├── PlatformInfo.isProxySupported          (Android: feature-flag; iOS/macOS/Linux: always true)
├── ProxyManager.setProxySettings           (process-wide binding: ProxyController; per store: no-op)
├── inapp.InAppWebViewSettings.proxySettings
└── _proxySettingsToWebspaceProxy

lib/web_view_model.dart
├── proxySettings field                                (per-site; persisted)
├── _applyProxySettings()                              (Android only)
└── updateProxySettings()                              (Android: ProxyController; iOS/macOS: dispose+rebuild)

lib/screens/settings.dart
└── Proxy configuration UI (per-site; no cross-site sync)

flutter_inappwebview fork (github.com/theoden8/flutter_inappwebview)
├── flutter_inappwebview_ios
├── flutter_inappwebview_macos
│   └── proxySettings field + preWKWebViewConfiguration block
│       + the fork's ProxySettings handling helper (NWEndpoint / ProxyConfiguration builder)
└── flutter_inappwebview_linux
    └── ProxyManager method channel
        ├── webkit_network_session_set_proxy_settings(WEBKIT_NETWORK_PROXY_MODE_CUSTOM)
        └── fan-out across default + every cached container session
            (sessions_to_apply_proxy_to() / container_session_cache())
```

---

## Platform Support

| Platform | Proxy Support | UI Visibility | Behavior |
|----------|--------------|---------------|----------|
| Android  | Full (per-site; concurrent through the relay with `MULTI_PROFILE`, serialised without it) | Shown (when `PROXY_OVERRIDE` feature present) | `inapp.ProxyController` singleton, pointed at the loopback relay where the WebView reports `MULTI_PROFILE` (PROXY-013); elsewhere mismatched-proxy sites cannot stay loaded concurrently — activation cold-starts the conflicting ones (PROXY-008) |
| iOS      | Full (per-site, iOS 17+) | Shown on iOS 17+ | WebSpace fork attaches `proxyConfigurations` to per-site `WKWebsiteDataStore`; removing a site's proxy clears it through `ProxyController(containerId:)` (PROXY-029); below iOS 17 the controls are hidden and a persisted non-DEFAULT proxy fails closed (blank load) |
| macOS    | Full (per-site, macOS 14+) | Shown on macOS 14+ | Same pattern as iOS; below macOS 14 the controls are hidden and a persisted non-DEFAULT proxy fails closed |
| Linux    | Full (concurrent per-site) | Shown unconditionally | The WebSpace fork's `flutter_inappwebview_linux` pins each container's `WebKitNetworkSession`, and binds each incognito webview's ephemeral one, to the proxy it is built with (`webkit_network_session_set_proxy_settings`); the process-wide override leaves a session that holds a proxy alone. Needs WPE 2.40+; older WPE is not supported |
| Windows  | Limited      | Conditional   | Shown only if `PROXY_OVERRIDE` supported |

---

## Files

### Created
- `lib/settings/proxy.dart` - Proxy types and settings model
- `lib/services/proxy_form_engine.dart` - the one form-to-settings rule (PROXY-019)
- `lib/services/proxy_test_service.dart` - the connection test (PROXY-019)
- `lib/widgets/proxy_auth_section.dart` - the credentials fold
- `lib/widgets/proxy_test_tile.dart` - the test control and its result
- `test/proxy_test.dart` - Unit tests
- `test/proxy_integration_test.dart` - Integration tests
- WebSpace fork of `flutter_inappwebview` (github.com/theoden8/flutter_inappwebview) -
  per-site `proxySettings` field on `flutter_inappwebview_ios` /
  `flutter_inappwebview_macos`, plus `the fork's ProxySettings handling` helper

### Modified
- `lib/services/webview.dart` - `inapp.InAppWebViewSettings.proxySettings`, ProxyManager iOS no-op, PlatformInfo iOS gate
- `lib/web_view_model.dart` - per-site proxy passed into `WebViewConfig`; iOS rebuild on update
- `lib/screens/settings.dart` - per-site proxy UI (no cross-site sync)
- `lib/services/site_unload_engine.dart` - `indicesToUnloadForProxyMismatch` enforces single-proxy-at-a-time on Android

---

## Manual Test Procedure

### iOS / macOS concurrent per-site proxy

1. Add two sites that share a base domain (e.g. two `github.com` accounts).
2. Configure Site A with HTTP proxy `127.0.0.1:8080` and Site B with
   SOCKS5 proxy `127.0.0.1:9050` (run two local proxies of different
   shapes — `mitmproxy` and `dante`, for example).
3. Open Site A: requests must show up in `mitmproxy` only.
4. Switch to Site B without unloading Site A (container mode allows both
   to be loaded simultaneously): requests must show up in `dante` only.
5. Both proxies should remain active for their respective sites.

### Android serialised per-site proxy

1. Same setup as above on Android.
2. Save Site A's config: per-site value is stored in Site A's
   `proxySettings`. Save Site B's config: per-site value is stored in
   Site B's `proxySettings`. Site A's stored value is unchanged.
3. Open Site A: requests show up in `mitmproxy`.
4. Switch to Site B: Site A is disposed by `indicesToUnloadForProxyMismatch`
   *before* the global override flips to Site B's proxy; requests show
   up in `dante` only. Site A's `proxySettings` still contains its
   original value.
5. Switch back to Site A: Site B is disposed; the global flips to Site
   A's proxy; Site A cold-starts and routes through `mitmproxy`.

### Older OS fallback

1. Restore a backup carrying a non-DEFAULT per-site proxy onto iOS 16 or
   macOS 13.
2. Site settings show no proxy controls
   (`PlatformInfo.isProxySupported` is false below the floor).
3. The site renders blank rather than loading over the device IP
   (`proxyUnavailable`); the same holds for every site while the app-wide
   proxy is non-DEFAULT.
