# IP Leakage Coverage Specification

## Purpose

A privacy-focused browser must route every byte of user-identifying network
traffic through the proxy a user has configured. If even one outbound path
bypasses the proxy, the proxy is defeated — a site (or anyone observing the
ISP) can recover the device's real IP via that side channel.

This specification is the **integrity contract** for proxy coverage in
WebSpace. It enumerates every category of outbound network traffic the app
emits and pins down which proxy applies, when fail-closed behavior is
required, and where the WebRTC, DNS, and tile-server side channels are
addressed.

The proxy mechanism itself (per-site UI, types, validation) is documented in
[`openspec/specs/proxy/spec.md`](../proxy/spec.md). The WebRTC side channel
is implemented in [`openspec/specs/per-site-location/spec.md`](../per-site-location/spec.md);
this spec ties it into the broader IP-leakage threat model.

## Status

- **Date**: 2026-04-25
- **Status**: Implemented

---

## Threat Model

The defended traffic categories are:

1. **Webview HTTP(S) navigation** — top-frame and subframe page loads, AJAX,
   `fetch`, `<img>`, `<script>`, etc. Routed through the native webview.
2. **Per-site Dart-side outbound HTTP** — favicon discovery (the site's own
   HTML and the icon links its pages declare), per-site downloads (HTTP /
   data / blob schemes), user-script remote fetches and `window.__wsFetch()`
   resource fetches. Initiated from Dart, must respect the *site's* proxy.
3. **App-global Dart-side outbound HTTP** — DNS blocklist downloads, ClearURLs
   rules, content-blocker filter lists, LocalCDN catalog, OSM map tiles in
   the location picker. Initiated from Dart with no site context, must
   respect the *app-global* outbound proxy.
4. **WebRTC ICE / STUN** — bypasses HTTP(S)/SOCKS proxies in Chromium and
   has historically leaked the device's public IP even through Tor.
5. **DNS resolution** — hostname lookups for any of the above can leak to
   the local resolver if the proxy doesn't tunnel them.

Out of scope (documented as gaps):

- IP-based geolocation by the *server* once the proxy succeeds.
- The user's choice of proxy server itself (we rely on the user not
  picking a malicious proxy).

---

## Requirements

### Requirement: LEAK-001 - Proxy precedence ladder

Every per-site outbound call SHALL resolve through a deterministic
precedence ladder: **explicit per-site override → app-global outbound proxy
→ system / direct**. The implementation lives in `resolveEffectiveProxy`
in [`lib/services/outbound_http.dart`](../../lib/services/outbound_http.dart).

The proxy library (PROXY-030) SHALL be resolved on whichever rung uses it: a
site on a saved proxy or gateway takes it as its explicit override, and an
app-wide proxy on one hands it to every DEFAULT site. A reference that does
not resolve (a missing entry, or credentials paired with a gateway they do
not list) SHALL stop the ladder there and fail closed; it SHALL NOT fall to
the next rung.

#### Scenario: Per-site DEFAULT inherits global

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**And** site "Acme" has proxy type `DEFAULT`
**When** a per-site Dart-side outbound call originates from "Acme"
**Then** the call routes through `HTTP 10.0.0.1:8080`

#### Scenario: Per-site explicit override wins

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**And** site "Acme" has proxy `SOCKS5 127.0.0.1:9050`
**When** a per-site Dart-side outbound call originates from "Acme"
**Then** the call attempts SOCKS5 (not the global)
**And** the global is **not** silently substituted

#### Scenario: Webview honors the same precedence

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**And** site "Acme" has proxy type `DEFAULT`
**When** the webview for "Acme" is created or reconfigured
**Then** `ProxyController.setProxyOverride` is invoked with `HTTP 10.0.0.1:8080`

#### Scenario: A saved proxy is the site's explicit override

**Given** a saved proxy "Work VPN", `SOCKS5 10.8.0.1:1080`
**And** site "Acme" names "Work VPN"
**When** a per-site outbound call originates from "Acme"
**Then** the call routes through `SOCKS5 10.8.0.1:1080`

#### Scenario: A reference that does not resolve does not fall to the global

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**And** site "Acme" uses a saved gateway that no longer exists
**When** a per-site outbound call originates from "Acme"
**Then** the call is blocked
**And** nothing is sent through `HTTP 10.0.0.1:8080` or direct

---

### Requirement: LEAK-002 - Single Dart-side outbound seam

Every Dart-side outbound HTTP call that may carry user-identifying traffic SHALL go through [`outboundHttp.clientFor(...)`](../../lib/services/outbound_http.dart), and new code MUST NOT call `http.get(...)` (or instantiate a raw `http.Client` / `HttpClient`) directly for network-bound URLs.

The seam is testable: tests replace the global `outboundHttp` factory with
a recording fake (see `test/outbound_http_test.dart` and
`test/outbound_http_call_sites_test.dart`).

The `raw_http_client` rule of `tool/webspace_lints` reports, as an analyzer
error, a package:http or dart:io client made in `lib/` outside an
`OutboundHttpFactory`, and package:http's one-shot calls there. A
connection that goes direct on purpose carries an ignore listed with its
reason in `test/js/lint_ignores.test.js`.

#### Scenario: Per-site favicon fetch passes per-site proxy

**Given** site "Acme" has proxy `HTTP 10.0.0.1:8080`
**When** the favicon stream / SVG fetch / favicon-package finder runs for
"Acme"'s URL
**Then** the recording fake observes `clientFor(HTTP 10.0.0.1:8080)`
**And** no direct `http.Client()` was constructed in the call path

#### Scenario: App-global download passes global proxy

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**When** `ClearUrlService.downloadRules` / `DnsBlockService.downloadList` /
`ContentBlockerService.downloadList` / `LocalCdnService._downloadAndCache`
runs
**Then** the recording fake observes `clientFor(HTTP 10.0.0.1:8080)`

#### Scenario: Favicon bytes are rendered from the proxied client

**Given** site "Acme" has proxy `HTTP 10.0.0.1:8080`
**And** the winning favicon URL for "Acme" points at a host the page chose
**When** the drawer, site strip or site list renders that favicon
**Then** the recording fake observes `clientFor(HTTP 10.0.0.1:8080)`
**And** the image widget issues no HTTP request of its own

#### Scenario: Blocked client renders the fallback icon

**Given** site "Acme" has a proxy the factory cannot honor
**When** its favicon is rendered
**Then** the placeholder gives way to the fallback icon
**And** no direct (unproxied) request is made for the icon

#### Scenario: Timezone dataset download passes global proxy

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**When** the user taps "Download timezone data"
**Then** the recording fake observes `clientFor(HTTP 10.0.0.1:8080)`
**And** a `Blocked` result aborts the download and returns false

#### Scenario: User-script editor download passes the site proxy

**Given** the user saves a script whose URL source has not been fetched yet
**When** the editor downloads that URL
**Then** the recording fake observes the site's resolved proxy
**And** a `Blocked` result surfaces its reason instead of downloading

#### Scenario: OSM map tiles pass global proxy

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**When** the user opens the location picker and taps "Load map"
**Then** the picker constructs a `NetworkTileProvider` whose `httpClient`
came from `outboundHttp.clientFor(HTTP 10.0.0.1:8080)`
**And** every subsequent tile request goes through that client

#### Scenario: Media-session artwork passes the site proxy

**Given** site "Acme" has proxy `HTTP 10.0.0.1:8080`
**And** its page reports playback with an `artwork` URL
**When** `MediaSessionService.report` fetches the artwork
**Then** the recording fake observes `clientFor(HTTP 10.0.0.1:8080)`
**And** a `Blocked` result drops the artwork and still raises the
notification, rather than fetching direct

#### Scenario: Artwork cannot be used to probe the local network

**Given** a page reports playback with an `artwork` URL whose host is a
loopback, RFC1918, unique-local or link-local literal (including
`169.254.169.254`)
**When** `MediaSessionService.report` runs
**Then** no outbound client is requested and no request is made
**Because** the URL is page-supplied and the media-session shim runs in
every frame

#### Scenario: A page-steerable fetch connects only to the address it judged (SEC-049)

**Given** a page-steerable fetch (user script, media artwork, page-linked icon,
or favicon) on a DEFAULT route whose host resolves into a private or loopback
range
**When** the page-steered client (`pageSteeredClient`) connects
**Then** no byte — not even a TLS ClientHello — reaches that address
**Because** it resolves the host once and connects only to the judged address,
http and https alike, closing the rebind between a pre-flight check and the
client's own connect
**And** under a proxy it never connects direct, and a private or loopback
literal is refused on every route

#### Scenario: Every hop of a page-steerable fetch is judged (SEC-049, BUG-012)

**Given** a page-steerable fetch (user script, media artwork, page-linked icon,
favicon, or an icon/SVG probe) that a server answers with a redirect
**When** the page-steered follower — one loop reached through `followPageSteered`
(which builds and closes its own client) and `followPageSteeredReusing` (which
drives a client the caller built through `withPageSteeredClient` to share a
connection pool) — takes each hop
**Then** every hop — the initial URL and each `Location` — is a fresh request
through the guarded connect with the client's own redirect-following off, so the
private/loopback-literal guard (every route) and the resolve-and-pin (DEFAULT)
judge the destination before a byte is sent, not just the first hop, and — under
an OS env proxy that pools plain-http connections by its host:port — per request,
so a reused or pooled connection cannot carry a second, unjudged destination (M1)
**And** no fetcher follows a redirect itself: a page-steered client is built only
by `buildPageSteeredClient`, which the public re-export hides, and its
`PageSteeredHttp` client is library-private, read only by the follower, so
building one outside the seam fails to compile and driving one outside the
follower fails to compile — the final response a read receives is a plain
`StreamedResponse` with no socket to detach, a deliberate downcast failing at run
time instead. The pinning `DefaultOutboundHttpFactory` is hidden from the
re-export too, so `const DefaultOutboundHttpFactory().clientFor` does not compile
outside the seam either. The `page_steered_outbound_reach` gate keeps the guarded
fetchers off the raw client seams (`clientFor` however it is reached, the build
name) and refuses a direct import of a platform half (only `outbound_http.dart`
may import one, so no other lib file sees the public names); folding the halves so
neither need be public — making that import a compile error rather than a gate —
is the remaining LEAK-002 debt. So a hop-2 redirect to a private target cannot be
taken unjudged, even under an on-device forwarding proxy that would otherwise
forward it to the LAN

---

### Requirement: LEAK-003 - SOCKS5 tunneling and fail-closed posture

Every Dart-side outbound seam SHALL route SOCKS5 traffic through the [`socks5_proxy`](https://pub.dev/packages/socks5_proxy) package's TCP tunnel — both the destination's TCP connection and its hostname resolution travel through the SOCKS5 server, so the local resolver never sees the user's destination — and SHALL fail-closed (skip the request entirely, never fall back to a direct connection) when the proxy is malformed or otherwise un-tunnelable, since falling back would leak the device IP to the very party the user picked the proxy to hide it from.

Webview navigation continues to use SOCKS5 via its native channel — the
patched iOS / macOS plugins' `WKWebsiteDataStore.proxyConfigurations` and
Android's `inapp.ProxyController` — independently of the Dart-side path.

The native binding SHALL be verified by its effect rather than by the
call that requests it: the plugin's settings parser discards a field it
cannot see, so a webview can report a proxy it never bound (BUG-014). A
site whose proxy refuses connections SHALL therefore never reach its
origin.

#### Scenario: A refused proxy does not become a direct load

**Given** site "Acme" has proxy `SOCKS5 127.0.0.1:<closed port>`
**And** the platform binds the proxy per WebView (iOS 17+ / macOS 14+)
**When** the site loads a page served from a loopback origin
**Then** the origin receives no request for it
**And** an unproxied control load from the same harness does reach that
origin, so a page that simply failed to load cannot pass for a bound proxy

#### Scenario: SOCKS5 favicon fetch tunnels through the SOCKS5 server

**Given** site "Acme" has proxy `SOCKS5 127.0.0.1:9050`
**When** the favicon stream runs for "Acme"
**Then** `outboundHttp.clientFor` returns `OutboundClientReady`
**And** the resulting `http.Client`'s `connectionFactory` opens a TCP
connection to `127.0.0.1:9050`
**And** the destination hostname is sent to the SOCKS5 server (not
resolved locally)

#### Scenario: SOCKS5 download tunnels through the SOCKS5 server

**Given** site "Acme" has proxy `SOCKS5 127.0.0.1:9050`
**When** the user initiates an HTTP download from a page on "Acme"
**Then** `DownloadEngine.fetch` opens its TCP connection via the SOCKS5
tunnel
**And** the response body is delivered through the tunnel

#### Scenario: SOCKS5 with a malformed address fails closed

**Given** site "Acme" has proxy `SOCKS5 not-a-valid-address`
**When** the favicon stream runs for "Acme"
**Then** `outboundHttp.clientFor` returns `OutboundClientBlocked`
**And** the favicon callbacks complete without ever opening a TCP socket
**And** no fallback to a direct `http.Client` is attempted

---

### Requirement: LEAK-010 - An unprovable navigation is cancelled and said so

A site whose effective proxy is not `DEFAULT` SHALL NOT issue a main-frame
request the app cannot establish is proxied. Where coverage cannot be
established the navigation SHALL be cancelled before any byte leaves the
device, and the cancellation SHALL be made legible rather than left as a page
that silently did not load.

Coverage is decided by a pure engine
([`ProxyCoverageEngine`](../../../lib/services/proxy_coverage_engine.dart))
over the named binding of PROXY-027, never by a platform test at the call
site. Under `ProxyBinding.processWide` the rule sits outside the WebView and
catches every request it makes. Under `ProxyBinding.perSite` the proxy is
written onto `WKWebsiteDataStore.proxyConfigurations` when the view is
constructed and covers every navigation that store makes thereafter. **On
both bindings, therefore, a configured proxy establishes coverage for every
main-frame navigation**, and no navigation is cancelled by this requirement
today.

This used to distinguish them: under `perSite`, every post-mount navigation
was unprovable and was cancelled, on a measurement that could not have
read anything else (BUG-014 caution 2). Those readings are void. Every proxy arm behind them pointed its origins
at an address of the test machine, which macOS routes over `lo0` and never
proxies, so they read DIRECT whether or not the proxy was bound. Attempt 102
remeasured against a destination the machine does not own and found the
binding covers every navigation, at any distance from the first frame, on
both store shapes and on a second navigation to a different origin. The gate
was cancelling traffic the proxy was already carrying.

The requirement is kept rather than withdrawn because the guarantee it states
is the one that matters and the engine is where a future platform's answer
belongs: if any binding is ever shown not to cover a navigation, this is the
seam that fails it closed.

The interstitial SHALL name the site, state that the navigation was blocked
to avoid revealing the device IP, and name the destination it did not
request. It SHALL offer exactly two actions: go back, and open this site's
proxy settings. It SHALL NOT offer any way to make the request unproxied,
and no setting, gesture or menu elsewhere may provide one.

It SHALL NOT offer a retry either, and this is the same rule rather than a
second one. Reopening the destination on a fresh WebView looks like the
proxied way to reach it, and is not: the runs that establish the mount rule
read `later-pair=0 of 2 proxied` for stores built after the app's first
frame, against their own live `pair=2 of 2` control. An action that issues a
direct request while naming the proxy is worse than no action, so the way
out is back, or the setting that caused the block.

`ProxyCoverage.established` for a mounting navigation is the claim the app
already makes when it binds a store (PROXY-027) and not a stronger one made
here. No affordance may be built on top of it.

Copy SHALL NOT describe the proxy as having failed or the site as
unreachable. Nothing was attempted: what the app could not do is establish
that the request would be proxied, and so it did not make it. The gate is
enforced by `test/unproxied_block_test.dart`.

Every surface that advertises proxied status SHALL distinguish "a proxy is
configured" from "this request went through it". The per-site proxy row
carries the platform's coverage in its subtitle and the explanation behind
its `HintButton`, per
[settings-hints](../settings-hints/spec.md). No other surface in the app
claims proxied status today; one added later inherits this requirement.

Each block SHALL write one `LogService` entry under the `Proxy` tag at
`LogSensitivity.sensitive`, the level proxy events already use, so it is
visible in Developer Tools and never written to disk or to a shared export.

Known gaps, tracked rather than hidden: the gate covers main-frame
navigations, which are what an interstitial can stand in for. Sub-resource
and subframe requests issued by an already-loaded page, and the captcha popup
of CAPTCHA-010, are not gated by it; the popup mounts its own view, so its own
first navigation is covered, and its later ones are not.

A server redirect out of the mounting navigation is treated as post-mount and
so as unprovable, which is the conservative reading and the costly one: a
proxied site that redirects its landing page shows the interstitial on first
open. Whether the platform's store carries the proxy across a redirect hop is
a measurement BUG-014 has not made. It belongs to the coverage decision, not
to this UI: when it is made, `isMountNavigation` is the one input that
changes.

That gap used to be stated far more widely, on the strength of BUG-014
a reading of `later-pair=0 of 2 proxied` for stores built after
the app's first frame. Those readings are void: every proxy arm pointed its
origins at an address of the test machine, which macOS routes over `lo0` and
never proxies, so they read DIRECT whether or not the proxy was bound.
The remeasurement against a destination the machine does not own and
found the per-store binding covers every navigation, at any frame, on both
store shapes. A mounting navigation is covered, and so is what follows it.

#### Scenario: A navigation that cannot be shown to be proxied is cancelled

**Given** site "Acme" has proxy `SOCKS5 127.0.0.1:1080`
**And** the platform's binding is per store
**And** Acme's webview has already made its mounting navigation
**When** the page navigates to `https://tracker.example.org/`
**Then** the navigation is cancelled
**And** `tracker.example.org` receives no connection, no TLS handshake and
no DNS lookup from the device
**And** the interstitial is rendered over the page, naming "Acme" and
`tracker.example.org`
**And** one `Proxy` log entry records the block

#### Scenario: The interstitial offers no way to proceed unproxied

**Given** the interstitial is on screen for a blocked destination
**Then** it offers going back and this site's proxy settings
**And** it offers nothing else, a retry included
**And** dismissing it returns to the page the user was already on, which
never navigated

#### Scenario: A nested webview blocks identically

**Given** a cross-domain link on "Acme" opened a nested `InAppWebViewScreen`
**And** that screen has made its mounting navigation
**When** the nested page navigates onwards
**Then** the nested screen cancels it and renders the same interstitial
**And** its proxy-settings action opens the parent site's proxy settings
**And** it offers no retry there either

#### Scenario: Routing to a nested webview is not itself a block

**Given** site "Acme" has a non-DEFAULT proxy
**When** a cross-domain link is followed and the routing decision hands it to
a nested webview
**Then** no interstitial is shown
**And** the nested webview mounts on that destination, which its own proxy
binding covers

#### Scenario: A site on DEFAULT is unaffected

**Given** site "Acme" has proxy `DEFAULT`
**And** no app-global outbound proxy is set
**When** the page navigates anywhere
**Then** coverage is `notClaimed`
**And** nothing is blocked and no interstitial is shown

#### Scenario: A process-wide rule blocks nothing

**Given** site "Acme" has proxy `SOCKS5 127.0.0.1:1080`
**And** the platform's binding is process-wide
**When** the page navigates anywhere, before or after the mounting
navigation
**Then** coverage is `established`
**And** the navigation proceeds through the proxy

#### Scenario: The proxy row does not claim more than the platform gives

**Given** site "Acme" has a non-DEFAULT proxy
**When** the user opens its proxy row in site settings
**Then** the subtitle says whether the proxy covers every request or only the
one each page is opened with
**And** the explanation of what that means is behind the row's hint button,
not in the subtitle

---

### Requirement: LEAK-004 - Global outbound proxy persistence

The app-global outbound proxy SHALL be persisted under the SharedPreferences
key `globalOutboundProxy` as a JSON-encoded `UserProxySettings`. The key
SHALL be registered in `AppPref` so it round-trips through
settings backup / restore. The in-memory cache (`GlobalOutboundProxy.current`)
SHALL be initialized at app startup before any service that may emit
outbound traffic runs.

#### Scenario: Initialize at startup

**Given** the app is starting up
**When** `main()` runs
**Then** `GlobalOutboundProxy.initialize()` is awaited *before* `runApp`
**And** before any background download (DNS blocklist, etc.) is permitted
to start

#### Scenario: Update propagates immediately

**Given** the user changes "Outbound proxy" in app settings
**When** `GlobalOutboundProxy.update(...)` returns
**Then** subsequent calls to `outboundHttp.clientFor(...)` for per-site
DEFAULT and app-global services use the new proxy
**And** the change is persisted to SharedPreferences

#### Scenario: Backup round-trip

**Given** a settings backup containing
`globalPrefs.globalOutboundProxy = '{"type":2,"address":"127.0.0.1:9050",...}'`
(SOCKS5)
**When** the user imports the backup
**Then** `GlobalOutboundProxy.current` reflects SOCKS5 127.0.0.1:9050
**And** the existing `settings_backup_test.dart` integrity test passes
without modification

---

### Requirement: LEAK-005 - WebRTC lockdown ties into proxy threat model

The per-site `webRtcPolicy` (documented in [LOC-004](../per-site-location/spec.md)) MUST be treated as part of the IP-leakage defense, not only the geolocation defense, because WebRTC `RTCPeerConnection` + STUN bypasses HTTP(S) and SOCKS5 proxies in Chromium and would otherwise expose the device IP through the very channel the user picked the proxy to hide.

The recommended posture for users behind a proxy is:
- **`webRtcPolicy = relayOnly`** for sites that need WebRTC (video chat,
  P2P) — strips host/srflx candidates, leaves only TURN/relay.
- **`webRtcPolicy = disabled`** for sites that don't legitimately need
  WebRTC — neuters `RTCPeerConnection` entirely.

Tracking Protection applies the first of these for the user: on a site whose
traffic resolves to a proxy under LEAK-001, a stored `defaultPolicy` runs as
`relayOnly` while the umbrella is on ([ETP-031](../tracking-protection/spec.md)).
The umbrella is on by default, so the gap below is left only to a site the
user has taken out of Tracking Protection.

#### Scenario: Tracking Protection closes the default-policy gap

**Given** the user has configured a global SOCKS5 proxy
**And** site "Acme" has `webRtcPolicy = defaultPolicy` (the default)
**And** "Acme" has `trackingProtectionEnabled = true` (the default)
**When** "Acme"'s page calls `RTCPeerConnection().createOffer()`
**Then** the webview runs `relayOnly`, and the SDP carries only `typ relay`
candidates

#### Scenario: Default policy with proxy and no umbrella is a documented gap

**Given** the user has configured a global SOCKS5 proxy
**And** site "Acme" has `webRtcPolicy = defaultPolicy` (the default)
**And** "Acme" has `trackingProtectionEnabled = false`
**When** the user navigates to a STUN-fingerprinting page on "Acme"
**Then** WebRTC may expose the device IP **— this is a known gap**
**And** the per-site settings UI surfaces a hint encouraging
`relayOnly` or `disabled` when a proxy is configured

#### Scenario: relayOnly stops srflx leak

**Given** `webRtcPolicy = relayOnly` on site "Acme"
**And** "Acme"'s page calls `RTCPeerConnection().createOffer()`
**Then** the SDP delivered to `setLocalDescription` contains only
`typ relay` candidate lines (host/srflx stripped)
**And** the final ICE config has `iceTransportPolicy = 'relay'`

#### Scenario: disabled blocks construction

**Given** `webRtcPolicy = disabled` on site "Acme"
**When** "Acme" evaluates `new RTCPeerConnection()`
**Then** the constructor throws `Error('WebRTC disabled')`

(See [LOC-004](../per-site-location/spec.md) for the JS-shim implementation
details and nested-iframe coverage.)

---

### Requirement: LEAK-006 - DNS leakage posture

The implementation MUST NOT emit local DNS lookups on the user's behalf for any Dart-side outbound call once a non-DEFAULT proxy is resolved. Under HTTP/HTTPS proxies, `dart:io`'s `CONNECT host:port` flow already keeps the local resolver out of the loop. Under SOCKS5, the destination hostname is sent to the SOCKS5 server with `InternetAddressType.unix` (the [`socks5_proxy`](https://pub.dev/packages/socks5_proxy) package's idiom for "don't pre-resolve"), so the SOCKS5 server resolves it — matches Tor's `dns_proxy` semantics.

For *webview* navigation, the platform webview does the right thing on
Android (HTTP/HTTPS) and iOS — the proxy receives the hostname and the
local resolver is bypassed. SOCKS5 in Android WebView resolves remotely.

This requirement is informational — there is no "do" here, just a
documented gap that the implementation already avoids leaking through.

#### Scenario: HTTP proxy + Dart-side fetch — no DNS leak

**Given** the app-global outbound proxy is `HTTP 10.0.0.1:8080`
**When** a per-site favicon fetch runs for `https://example.com/favicon.ico`
**Then** `dart:io` issues `CONNECT example.com:443` to the proxy
**And** the local resolver is **not** asked to resolve `example.com`

#### Scenario: SOCKS5 + Dart-side fetch — no DNS leak

**Given** the app-global outbound proxy is `SOCKS5 127.0.0.1:9050`
**When** any Dart-side outbound seam connects to a destination
**Then** the destination hostname is sent through the SOCKS5 server
**And** the local resolver is **not** asked to resolve it

#### Scenario: Add-site preview does not probe the local resolver

**Given** any non-DEFAULT proxy resolves for the app
**When** the user types a hostname into Add Site and the preview updates
**Then** no `InternetAddress.lookup` is issued for that hostname
**And** the preview card is shown without a reachability probe

#### Scenario: Add-site preview still probes with no proxy

**Given** no proxy is configured
**When** the user types a hostname that does not resolve, and is not an
onion address (LEAK-016)
**Then** the reachability probe runs and the preview card stays hidden

---

### Requirement: LEAK-007 - Coverage matrix

The proxy-coverage matrix below SHALL be kept in sync with the
implementation. Adding a new outbound seam without registering it here is a
spec violation.

| Category | Trigger | Proxy applied | Implementation |
|---|---|---|---|
| Webview navigation (HTTP/HTTPS/CONNECT) | Site load, in-page request | Per-site (DEFAULT → global) | `ProxyManager.setProxySettings`, `lib/services/webview.dart:164` |
| Webview WebRTC | RTCPeerConnection / STUN | Per-site `webRtcPolicy`, raised to relay only behind a proxy under Tracking Protection (ETP-031) | `lib/services/location_spoof_service.dart`, `WebViewModel.effectiveWebRtcPolicy` |
| Favicon: FaviconFinder, SVG body | `getFaviconUrl(Stream)`, `getSvgContent`, `FaviconFinder.getAll` | Per-site (DEFAULT → global) | `lib/services/icon_service.dart`, `lib/third_party/favicon/favicon.dart` |
| Favicon raster render | Drawer / site strip / site list paints an icon | Per-site (DEFAULT → global) | `getIconBytes` in `lib/services/icon_service.dart`, `lib/screens/favicon_image_io.dart` |
| Per-site downloads (HTTP/HTTPS) | `onDownloadStartRequest` | Per-site (DEFAULT → global) | `DownloadEngine`, `lib/services/webview.dart:_handleHttpDownload` |
| User-script remote fetches | `__ws_s_*` / `__ws_f_*` JS handlers | Per-site (DEFAULT → global) | `lib/services/user_script_service.dart` |
| User-script URL-source download | Saving a script with a URL in the editor | Per-site (DEFAULT → global) | `fetchUserScriptSource`, `lib/screens/user_scripts.dart` |
| Web extension pages (iOS, macOS) | An extension's background, options or popup page starts | Per-site (DEFAULT → global), written for the container before the extension starts, and the extension stopped when the route moves unless the site's webview built again carries it, none loaded while it cannot be bound (WEBEXT-021) | `WebExtensionLibrary.open` and `.stopOffRoute`, `lib/services/web_extension_library.dart`; `StoreBinding.routeUnbound`; the fork's `openWebExtensionPage(proxySettings:)` and `releaseWebExtensions` |
| OSM tile fetches | Location-picker "Load map" | Global only | `lib/screens/location_picker.dart` |
| ClearURLs rules download | "Update ClearURLs rules" | Global only | `ClearUrlService.downloadRules` |
| DNS blocklist download | "Update DNS blocklist" | Global only | `DnsBlockService.downloadList` |
| Content-blocker list download | "Update content-blocker list" | Global only | `ContentBlockerService.downloadList` |
| LocalCDN catalog download | LocalCDN cache populate | Global only | `LocalCdnService._downloadAndCache` |
| Timezone polygon dataset download | "Download timezone data" | Global only | `TimezoneLocationService.download` |

#### Scenario: New outbound code path

**Given** a developer adds a new Dart-side `http.get(...)` somewhere in `lib/`
**Then** the code review process SHALL fail until either:
  - the call is rerouted through `outboundHttp.clientFor(...)` with the
    appropriate per-site or global proxy, **or**
  - the spec's coverage matrix gains a row justifying why the call is
    exempt (e.g. localhost-only, app-bundle resource fetch)

#### Scenario: The matrix is checked by machine, not only by review

**Given** the Linux integration tier running under the deny-by-default
egress guard ([INTEG-016](../integration-tests/spec.md))
**When** any scenario reaches a destination outside loopback that
[`scripts/egress_allowlist.txt`](../../../scripts/egress_allowlist.txt)
does not cover
**Then** the run records the host and, in `enforce` mode, fails
**And** the three outcomes above are the three ways to clear it — route it
through the seam, point it at a loopback fixture, or add an argued
allowlist entry alongside the matrix row

---

### Requirement: LEAK-008 - Proxy hops authenticate the far end

Any hop the app terminates to a *proxy* — as opposed to an origin — SHALL
authenticate that proxy's identity before writing anything that identifies the
user or their destination. The app terminates two such hops. On Android the
credentialed-proxy relay's TLS handshake to an HTTPS upstream MUST verify the
certificate identity against the configured upstream hostname (the normative
requirement is [PROXY-012](../proxy/spec.md)). The Dart-side outbound client
(`DefaultOutboundHttpFactory`, behind favicons, downloads, page-title probes,
user-script and list downloads) MUST open a TLS session to an `HTTPS`-type
proxy before it writes `CONNECT` or `Proxy-Authorization`, verified against
system trust or a fingerprint the user pinned in `TrustedHostsService`;
`findProxy` alone would have dart:io write both on a plain socket. Gated by
`test/outbound_https_proxy_hop_test.dart` against real sockets.

An unverified handshake there is a total compromise of the proxy's purpose,
not a partial one: the impostor collects the proxy credentials, every
`CONNECT host:port` the proxy existed to conceal, and every plaintext body.
Chain-only validation does not prevent it — any attacker holding a valid
certificate for a name they own passes it.

#### Scenario: Impostor upstream learns nothing

**Given** an on-path attacker answers for the configured HTTPS upstream with a
chain-valid certificate for a domain the attacker owns
**When** the webview issues any request through the relay
**Then** the relay's handshake fails before its first write
**And** the attacker observes no proxy credentials and no `CONNECT` target
**And** the client receives `502` — the relay does not fall back to a direct
connection

#### Scenario: A Dart-side fetch under an HTTPS-type proxy

**Given** a site whose proxy is `HTTPS` with Basic credentials
**When** the favicon fetch or a download opens its connection to the proxy
**Then** the first bytes on the wire are a TLS ClientHello
**And** `CONNECT host:port` and the credentials are written only inside that session
**And** the origin's own TLS handshake runs through the tunnel as before

---

### Requirement: LEAK-012 - Android webview auth-proxy fail-closed

On Android, applying a credentialed proxy to the WebView SHALL NOT degrade
to a direct connection on failure. Credentials SHALL NOT be embedded in the
`inapp.ProxyController` proxy rule (Chromium rejects userinfo and silently
goes direct); they SHALL instead be injected by the native loopback relay
(see PROXY-021 / PROXY-022), which only ever connects to the configured
upstream. Credentials SHALL travel to the relay only over the loopback
method channel and SHALL NOT appear in any `ProxyController` rule or on any
non-loopback socket from the app. If the relay cannot be established, the
webview proxy application SHALL fail closed (no override cleared, no direct
fallback) consistent with the SOCKS5 fail-closed posture in LEAK-003.

#### Scenario: Credentialed Android proxy never sets a userinfo rule

- **GIVEN** the app runs on Android with a credentialed effective proxy
- **WHEN** the proxy is applied
- **THEN** the `ProxyController` rule is `http://<the relay's 127/8 address>:<port>` with no userinfo
- **AND** the username and password are present only in the relay's upstream connection

#### Scenario: Relay failure does not leak the IP

- **GIVEN** a credentialed Android proxy whose relay cannot start
- **WHEN** the proxy is applied
- **THEN** no direct-connection override is left active for that site's traffic
- **AND** the failure is logged at error level

### Requirement: LEAK-009 - The loopback relay authenticates its callers

The relay's listening socket SHALL admit only callers presenting a
credential in its current route table. A connection with no credential
SHALL be answered `407`; one bearing an unknown credential SHALL be
answered `502` and SHALL NOT be re-challenged. No connection SHALL be
routed to any upstream, or to a direct connection, without a match.

Android places every installed app on one loopback interface and offers no
way for a normal app to identify the peer of a local TCP connection
(`ConnectivityManager.getConnectionOwnerUid` is restricted to VPN apps
over their own tunnel, and `/proc/net/tcp` is denied outright from API 29,
so the peer check bites on API 24-28 and is inert above it). The
credential is therefore the admission control that holds on every version,
and the ephemeral port is not one: 64K loopback ports are scanned in about
a second. The random address the listener binds within 127/8 adds ~24 bits
to that search but is likewise not admission control: it raises the cost
of finding the socket, it does not decide who may use it.

Tokens SHALL be at least 128 bits from a cryptographic RNG, SHALL live in
memory for one app run only, SHALL never be persisted, and SHALL never be
written to a log or forwarded upstream.

#### Scenario: Another app on the device cannot borrow the user's proxy

**Given** the relay is running with a route for Site A
**When** any local process connects to the relay port without a credential
**Then** it receives `407`
**And** no upstream connection is opened

#### Scenario: A guessed credential does not get a retry loop

**Given** the relay is running
**When** a caller presents a credential that is not in the route table
**Then** it receives `502` with no `Proxy-Authenticate` header
**And** no upstream connection is opened

#### Scenario: The site token is not disclosed to the proxy operator

**Given** Site A routes through an authenticated upstream
**When** the relay opens that upstream
**Then** the upstream receives the user's own proxy credentials
**And** it does NOT receive the site's router token

---

### Requirement: LEAK-013 - Page JS cannot obtain or forge a router token

A site's own content SHALL NOT be able to present another site's router
credential, nor read its own.

`Proxy-Authorization` is a forbidden header name, so `fetch` and `XHR`
cannot set it; the token is held in Chromium's per-profile auth cache and
is exposed to no web API; and the relay strips the header before opening
the upstream, so an origin never observes it. The app SHALL additionally
refuse to answer any auth challenge that is not the relay's, matching on
both the loopback host and the current realm nonce — Android's callback
drops `is_proxy` and the port, so a site's own `401` is otherwise
indistinguishable.

#### Scenario: A page cannot put Proxy-Authorization on the wire

**Given** a page under the app's WebView
**When** it issues a `fetch` or `XHR` carrying a `Proxy-Authorization`
header
**Then** the header does not reach the server

#### Scenario: A site's own 401 is never answered with a token

**Given** router mode is active
**When** a site serves `401 WWW-Authenticate: Basic realm="<the nonce>"`
**Then** the app cancels the challenge
**And** no credential is sent

#### Scenario: An origin never sees the token

**Given** Site A loads an `http://` page through its proxy
**Then** the origin's request headers carry no `Proxy-Authorization`

### Requirement: LEAK-011 - No proxy bypass list exempts a site

The proxy override the app installs SHALL carry no bypass entry that can
exempt a site's traffic. In particular it SHALL NOT pass `<local>`.

Chromium reads `<local>` as "send simple, dotless hostnames direct", so a
site at `http://intranet/` leaves the device without touching the proxy at
all -- and under router mode, without touching the relay that decides
which upstream it is allowed. That is the defeat this spec's purpose
names: one outbound path that bypasses the proxy defeats the proxy.

`<local>` is not what makes the loopback relay reachable. Chromium
bypasses loopback of its own accord, which is why the browser tier has to
pass `<-loopback>` to defeat it and reach a fake origin on 127.0.0.1.

The exemption is decided on the URL host alone, before anything is
resolved: any host with no dot in it takes it. Two properties make that
reachable by an attacker rather than merely untidy.

**Any page can emit the request.** A single-label host is not something
only the user can type. `<img src="http://intranet/p?id=...">`, a `fetch`,
a subframe, or a `302` to `http://intranet/` all take the same exemption,
so a remote page chooses when the device opens an unproxied connection.
LEAK-002's artwork scenario already treats page-supplied hosts as hostile
on the Dart side; the webview path must not be softer.

**The network decides what the host means.** A single-label name has no
global meaning. It resolves through the platform resolver, whose servers
and search list come from the network the device is attached to (DHCP /
router advertisement), so whoever runs that network -- or can answer for
it on the path -- chooses the address `intranet` resolves to, a public
address they own included. Under SOCKS5 this inverts LEAK-006: the
webview would otherwise hand the name to the proxy to resolve remotely,
and `<local>` handed precisely the network-controlled names back to the
local resolver.

Together they compose: a remote page names a single-label host, the local
network resolves it to a collector, and the device connects direct. The
parties the user configured a proxy to hide from -- the local network and
the ISP -- are the ones that receive the connection and the device's real
address.

#### Scenario: A page-supplied subresource on a single-label host

**Given** a proxy is configured
**When** a loaded page requests `http://intranet/beacon` as a subresource
**Then** the request goes through the proxy like every other subresource
**And** no connection is made outside it

#### Scenario: A site on a dotless hostname

**Given** a proxy is configured, in router mode or not
**When** the WebView navigates to a host with no dot in it
**Then** the request goes through the proxy
**And** it is not sent direct

#### Scenario: The installed override carries no exemption

**Given** the app applies a proxy override
**Then** its bypass list is empty

---

### Requirement: LEAK-016 - An overlay network's site opens only through a proxy

A request for an overlay network's site SHALL go out only on a route with a
proxy: Tor, built in or external (TOR-025), or a proxy of the user's (HTTP,
HTTPS, SOCKS5, a saved proxy or a gateway). The overlay networks are Tor's
onion services (a host that is `onion` or ends in `.onion`, RFC 7686) and
I2P (a host that is `i2p` or ends in `.i2p`). On a route with none, which
is a site on `DEFAULT` with no app-wide proxy behind it, the request SHALL
NOT be made, and nothing SHALL ask the device's resolver for the name. Only
the network's own router resolves its names (Tor an onion name, an I2P
router's proxy an I2P one): any other resolver answers nothing and has
learned which site the user opened, and so has whoever runs it. A proxy is
handed the name rather than an address, so any proxy keeps it off the
device's resolver; whether that proxy can reach the network is the proxy's
to answer. An I2P site therefore opens with no setting of its own once the
site's proxy is an I2P router's HTTP or SOCKS proxy.

One fact decides it, `Host.overlay` over the `OverlayNetwork` enum
([`url_host.dart`](../../../lib/services/url_host.dart)), and one decision,
`ProxyCoverageEngine.coverageFor`, which answers `OverlayNeedsProxy` naming
the network for an overlay destination on a route with no proxy. The
native relays keep their own copy of the networks' labels (`ProxyRelay`'s
`OVERLAY_TLDS`, `IsOverlay` in `egress_relay_core.cc`), each held by its
own tests. The surfaces ask them:

- **The site's webview, a nested screen, a popup.** A first load is refused
  before the view exists (`WebViewFactory.refusesLoad`): the view mounts on
  `about:blank`, and a back stack queued for it is not restored, since
  replaying it would load what was refused. Every later top-frame load
  passes the LEAK-010 gate (`refused`): the page's own navigations in
  `shouldOverrideUrlLoading`, and each load the app issues, through
  `PlatformWebViewController.loadRequest` or as a reissued rewrite, because
  Android shows a programmatic load to no navigation callback. An embedded
  frame is refused the same way, without the interstitial.
- **A background wake.** The headless check of an overlay site on such a
  route is skipped as `WakeSkip.overlayNeedsProxy`.
- **The router relays.** A `DIRECT` route answers `502` for an overlay host
  before anything resolves it, in Android's `ProxyRelay` and the Dart
  `LocalProxyRelay`, and the Linux egress relay answers it as host
  unreachable without asking the link's resolver. Under router mode every request a webview makes passes
  the relay, so this holds for sub-resources, redirects and history
  navigations the Dart gates never see.
- **Dart-side HTTP.** The direct client refuses an overlay host in its
  connection factory, on every hop, a redirect included, with
  `OverlayNeedsProxyFailure`, a `SocketException`. `DownloadEngine` refuses one
  on each hop of a direct download. `classifyResolvedHost` answers
  `unresolvable` without a lookup, and the add-site preview never probes one.
- **Third parties.** An overlay name is never sent to a third-party icon
  service, on any route: it would learn which site is being opened.
  None is asked for any site (ICON-014).

A refused navigation SHALL show the LEAK-010 interstitial with copy of its
own for each network: the site has no proxy, onion addresses open only
through Tor or a proxy (I2P addresses only through an I2P router's proxy),
and setting the site's proxy is the way to open one. It offers the
same two actions, going back and this site's proxy settings, and no other.

Known gaps, tracked rather than hidden: on Android without per-site
profiles, a sub-resource,
a server redirect and a back or forward navigation on Android are not asked
of the Dart gates, so they rest on the WebView. WebKit content rule lists
could refuse overlay hosts at the network layer on Apple and Linux; none
is attached for it yet.

#### Scenario: An onion address on a site with no proxy

**Given** site "Forum" has proxy `DEFAULT` and no app-wide proxy is set
**When** a page of Forum navigates to `http://abc…xyz.onion/`
**Then** the navigation is cancelled before any byte leaves the device
**And** the device's resolver is not asked for the name
**And** the interstitial names Forum and the onion host, says the site has
no proxy, and offers going back and Forum's proxy settings

#### Scenario: A site whose home page is an onion address

**Given** a site's URL is an onion address and its route has no proxy
**When** its webview is built, or rebuilt after its proxy was set to
`DEFAULT`
**Then** the webview loads `about:blank` and shows the interstitial
**And** a back stack queued for it is not restored
**And** a background wake skips it as `overlayNeedsProxy`

#### Scenario: Tor, external Tor, or a proxy of the user's

**Given** a site's effective proxy is `TOR`, served by the built-in tor or
the external one, or is the user's HTTP, HTTPS or SOCKS5 proxy
**When** it opens an onion address
**Then** the request goes through that proxy and nothing is refused

#### Scenario: An I2P address on a site with no proxy

**Given** site "Forum" has proxy `DEFAULT` and no app-wide proxy is set
**When** a page of Forum navigates to `http://<key>.b32.i2p/`
**Then** the navigation is cancelled before any byte leaves the device
**And** the device's resolver is not asked for the name
**And** the interstitial says I2P addresses open only through an I2P
router's proxy, not through Tor

#### Scenario: An I2P router's proxy

**Given** a site's proxy is an I2P router's HTTP proxy (`127.0.0.1:4444`)
or SOCKS proxy (`127.0.0.1:4447`)
**When** it opens an I2P address
**Then** the request goes through that proxy with the name unresolved and
nothing is refused

#### Scenario: A Dart-side fetch on a direct route

**Given** no proxy applies to a favicon, page-title, user-script or
download fetch
**When** its URL, or a redirect it follows, names an onion or I2P host
**Then** the fetch fails before any connection or lookup

#### Scenario: The add-site preview

**Given** no proxy is configured
**When** the user types an onion or I2P address into Add Site
**Then** no reachability probe is issued for it

#### Scenario: Icon services

**Given** a site at an onion address, on any route
**When** its icon is fetched
**Then** only the site itself is asked, never a third-party icon service

## Architecture

```
┌────────────────────────────────────────────────────────────────────┐
│  Per-site code path (favicon, download, user-script fetch)         │
│   ─ takes UserProxySettings from WebViewModel.proxySettings        │
│   ─ resolveEffectiveProxy(perSite)                                 │
│       └─ if DEFAULT, returns GlobalOutboundProxy.current           │
│           └─ if explicit, returns perSite                          │
└─────────────────────────┬──────────────────────────────────────────┘
                          │
┌────────────────────────────────────────────────────────────────────┐
│  App-global code path (DNS blocklist, ClearURLs, OSM tiles, …)    │
│   ─ uses GlobalOutboundProxy.current directly                      │
└─────────────────────────┬──────────────────────────────────────────┘
                          │
                          ▼
┌────────────────────────────────────────────────────────────────────┐
│  outboundHttp.clientFor(UserProxySettings) → OutboundClient        │
│    DefaultOutboundHttpFactory:                                     │
│     ─ DEFAULT          → http.Client() (system / direct)           │
│     ─ HTTP/HTTPS       → IOClient(HttpClient..findProxy = …)       │
│     ─ SOCKS5           → IOClient(HttpClient..connectionFactory =  │
│                          socks5_proxy SocksTCPClient.connect(…))   │
│     ─ malformed addr   → OutboundClientBlocked  (fail-closed)      │
│    Tests inject a RecordingFactory that records every settings     │
│    object passed in, so call-site coverage is unit-testable.       │
└────────────────────────────────────────────────────────────────────┘
```

```
┌────────────────────────────────────────────────────────────────────┐
│  Webview proxy path (parallel, native)                             │
│    WebViewConfig.proxySettings ─→ ProxyManager.setProxySettings    │
│      ─ resolveEffectiveProxy() applied here too, so per-site       │
│        DEFAULT also inherits the global on the webview side        │
│      ─ ProxyController.setProxyOverride(...) on Android/iOS        │
└────────────────────────────────────────────────────────────────────┘
```

---

## Files

### Created
- `lib/services/outbound_http.dart` — `OutboundHttpFactory`, default impl,
  `resolveEffectiveProxy`, test override hook.
- `lib/services/global_outbound_proxy.dart` — persistence + in-memory
  cache for the app-global outbound proxy.
- `test/outbound_http_test.dart` — unit tests for the factory, host:port
  parser, persistence, and `resolveEffectiveProxy`.
- `test/outbound_http_call_sites_test.dart` — proves per-site, global, and
  fail-closed behavior reaches each call site.
- `test/browser/proxy_baseline.test.js` — Tier 2 (real Chromium via
  Puppeteer) sanity checks on the engine the production WebView shares
  with Chrome: launches Chromium with `--proxy-server` + a Node-side
  HTTP proxy harness, asserts every navigation and subresource flows
  through the proxy log, that `page.authenticate` satisfies a 407
  challenge, that wrong credentials never fall through to the origin
  (the leak the recent Dart fix in PR #266 prevents at the higher
  level), and a paired premise check that without `--proxy-server`
  the same navigation hits the origin directly. Validates Chromium's
  proxy contract our Dart layer relies on.
- `test/browser/helpers/proxy_server.js` — Node HTTP/CONNECT proxy
  with optional Basic auth, request log; used by the proxy_baseline
  tier-2 test.

### Modified
- `lib/services/icon_service.dart`, `lib/third_party/favicon/favicon.dart`
  — favicon code paths thread per-site proxy through.
- `lib/services/clearurl_service.dart`,
  `lib/services/dns_block_service.dart`,
  `lib/services/content_blocker_service.dart`,
  `lib/services/localcdn_service.dart` — global download paths route
  through `outboundHttp` (SOCKS5 included via the `socks5_proxy`
  package's TCP tunnel; malformed configs still fail-closed).
- `lib/services/user_script_service.dart` — accepts per-site proxy and
  uses it for `__ws_s_*` / `__ws_f_*` handlers.
- `lib/services/download_engine.dart` — accepts per-site proxy; throws
  `DownloadException` when the proxy can't be honored.
- `lib/services/webview.dart` — `WebViewConfig.proxySettings` carries the
  per-site proxy; `ProxyManager.setProxySettings` resolves DEFAULT through
  global; download / user-script handlers receive the proxy.
- `lib/screens/location_picker.dart` — `TileLayer.tileProvider` is a
  `NetworkTileProvider` whose `httpClient` is built from `outboundHttp`.
- `lib/screens/app_settings.dart` — global "Outbound proxy" UI section.
- `lib/screens/inappbrowser.dart`, `lib/web_view_model.dart`,
  `lib/main.dart` — propagate `proxySettings` into nested
  `InAppWebViewScreen` so cross-domain links from a proxied site stay
  proxied (mirrors the existing per-site privacy fields).
- `lib/settings/app_prefs.dart` — registers `globalOutboundProxy` for
  backup/restore.
- `openspec/specs/proxy/spec.md`, `openspec/specs/per-site-location/spec.md`
  — cross-references this spec.

---

## Threat Model — Known Gaps

- **WebRTC default policy under a proxy, umbrella off**: per LEAK-005,
  a proxied site with `webRtcPolicy = defaultPolicy` and Tracking
  Protection turned off can still leak the device IP via STUN. With the
  umbrella on (the default) it runs `relayOnly` (ETP-031). The defense
  for the rest is to flip the per-site `webRtcPolicy` to `relayOnly` /
  `disabled`. The settings UI hints at this when a proxy is configured.
- **The app's own update / metrics**: WebSpace does not phone home, so
  there's no app-level analytics path to proxy. If telemetry is ever
  added, it MUST land in this matrix or be explicitly exempted with a
  rationale.
