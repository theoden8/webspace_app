# BUG-025 — A nested webview runs under a posture other than its site's

Status: **open, narrowed.** Every webview the app builds for a site, the
nested screen and the popup included, is built from one `SitePosture` that
`WebViewModel.sitePosture` resolves. Its fields are required with no default
and nothing else constructs one, so a surface can neither drop a field nor
re-derive one differently. The one deliberate nested difference is
`SitePosture.forNested()`. The webviews WebKit builds for a site's extensions
are not built from it: they run on the site's store, which now carries the
site's route before they start (attempt 7) and stop when it moves (attempt
8), and nothing else of the posture reaches them (open gap 3).

**Spec:** [nested-url-blocking](../../openspec/specs/nested-url-blocking/spec.md) NESTED-010,
[tracking-protection](../../openspec/specs/tracking-protection/spec.md) ETP-002, ETP-016, ETP-018,
[per-site-location](../../openspec/specs/per-site-location/spec.md) LOC-007, LOC-010,
[archive](../../openspec/specs/archive/spec.md) ARCH-006,
[localcdn](../../openspec/specs/localcdn/spec.md) LCDN-007,
[web-extensions](../../openspec/changes/webkit-web-extensions/specs/web-extensions/spec.md) WEBEXT-021,
[ip-leakage](../../openspec/specs/ip-leakage/spec.md) LEAK-007
**Tests:** `test/site_posture_test.dart` (the Tracking Protection x tier
matrix, nested equals root but for the capture grants, the timezone case below,
and that only the resolver builds a posture), `test/js/effective_getter_boundary.test.js`
(the resolver reads every overridden field through its getter),
`test/web_extension_pages_test.dart` (WEBEXT-021: an extension page opens on
its site's route, an unbindable one opens none, a stale one is cleared first),
`test/web_extension_route_walk_test.dart` (WEBEXT-021: a route change stops
the extensions it would strand, sampled)
**Security review:** [2026-09-10](../security/2026-09-10-review.md) SEC-007, SEC-014
**Related:** [BUG-019](019-archive-container-identity-dropped.md), the
archive container id as one instance of this class

## Symptom

A link opened from a site lands in a nested screen that is less private than
the site: a spoof, a blocker or an override the site applies is missing or
different one hop out. Nothing reports it. The latest instance: a site with
Tracking Protection on and picked coordinates spoofed its timezone, and the
page a link opened from it reported the device's real one.

## Root mechanism

The nested screen had no model, so the site's posture reached it as about 45
loose values respelled at each hop: `LaunchUrlFunc`, its two call sites in
`getWebView`, `_launchNestedForModel`, `launchUrl`, the `InAppWebViewScreen`
constructor and fields, and the nested `WebViewConfig`. 32 of `launchUrl`'s
parameters and most of `WebViewConfig`'s had defaults, so a forgotten field
compiled and failed open. Worse than dropping a field, the nested screen
re-derived what the root had already resolved (the umbrella's forcing, the
WebRTC floor, the timezone), from raw values, with its own expressions, and
those copies drifted from the root's.

**Invariant:** a webview that runs as a site applies exactly the posture the
site resolves, whichever surface builds it.

## Fix attempts

1. **2026-07-17, 50f6595e (#487).** *What:* `test/js/nested_webview_posture_parity.test.js`
   classified every `WebViewConfig` field as posture, plumbing or a known gap,
   and required each posture field to appear as an argument of the nested
   `WebViewConfig` and of `launchUrl`. *Why:* the CLAUDE.md rule was enforced
   by review alone. *Why partial:* it checked that a name was passed, not what
   was passed, so a nested value computed differently from the root's passed;
   `archiveContainerId` sat in the known gaps.

2. **2026-08-20, d8d219e6 (#542).** *What:* third-party cookies joined the
   umbrella (ETP-024), with `tracking_protection_umbrella_funnel.test.js`
   requiring each carrier to spell a forced setting as its forcing expression.
   *Why:* the umbrella is only as strong as the weakest path to a webview.
   *Why partial:* the nested screen kept its own copy of every forcing rule,
   checked per listed field; a forced value the gate did not list (the
   timezone) could still differ.

3. **2026-08-28, 04cc5718 (#562).** *What:* `blockedCookies`, the camera and
   microphone modes and sources, and `protectedContentAllowed` joined the
   nested chain; `test/nested_webview_field_parity_test.dart` read the typedef
   and required each parameter at every hop. LocalCDN regained its archive
   override at the root. *Why:* those fields were in `toJson` and the root's
   config but nowhere one hop out. *Why partial:* the chain still had
   fail-open defaults, and the LocalCDN fix stopped at the root: the nested
   screen kept `localCdnEnabled || trackingProtectionEnabled`, true for an
   archive-tier site under the umbrella.

4. **2026-09-10, db47dddf (#593), SEC-014 and SEC-007.** *What:* share,
   deep-link and URL-bar launches, each with a hand-copied argument list, went
   through one `_launchNestedForModel` passing the `effective*` getters; a
   nested screen asks again for a `real` capture grant (`nestedSeedMode`).
   *Why:* those launches dropped camera, microphone, redirect and incognito
   settings. *Why partial:* it added a third full spelling of the chain, and
   left the archive container id out (BUG-019).

5. **2026-09-26, 1aab8389 (#634).** *What:* `archiveContainerId` joined the
   chain (BUG-019 attempt 3). *Why partial:* one more field threaded by hand
   through seven places; the next field would need the same.

6. **2026-10-06, #680.**
   *What:* `SitePosture`, one immutable value in six groups (container,
   blocking, fingerprint, location, media, page), every field required, built
   only by `WebViewModel.sitePosture`, where the umbrella's forcing and the
   archive overrides are applied once. `LaunchUrlFunc`, `launchUrl`,
   `InAppWebViewScreen`, `WebViewConfig` and `storeBinding` take it whole; the
   popup shares the site's native settings builder. This instance: the nested
   config passed `spoofTimezone: null` under the umbrella with coordinates set,
   following ETP-018's old text that the factory would resolve the zone from
   the coordinates; since the zone is resolved at settings save and stored in
   `spoofTimezone`, the factory only reads the stored zone, so the nested page
   had none. LocalCDN's nested disagreement went with the field: per-site
   LocalCDN turned out to be read by no native path, so it is no longer
   threaded at all (open gap 1). The popup had missed the umbrella's Android
   settings (`X-Requested-With`, attribution reporting, media integrity).
   *Why it closes the class:* a surface cannot be built without a posture, a
   posture cannot be built without every field, and `site_posture_test` fails
   if anything but the resolver and `forNested` constructs one.

7. **2026-12-01, fork c9e6c10 (theoden8/flutter_inappwebview), #1163.**
   *What:* an extension's background, options and popup pages are webviews
   WebKit builds on the site's container store, so they took the store's
   route from the fork's per-container table, which only a webview build
   writes. Opened from the site's Extensions screen before any webview of
   the site in the run, the extension started on the app-wide route, or
   none. The fork's `openWebExtensionPage` now takes `proxySettings` and
   binds it on the container store before the extension loads; the app's
   `WebExtensionLibrary.open` takes the site's `StoreBinding`, the one its
   webview binds, as a required argument, refusing a proxy it cannot bind
   and clearing one the container keeps from before (WEBEXT-021). Making it
   required found the second caller, the site menu's extension actions.
   *Why partial:* the posture reaches WebKit-built webviews only through
   their store, so they have the route and nothing that lives on a
   webview's configuration (open gap 3). Nothing stops a later surface
   WebKit builds on the store from starting before its route is written.
   The stress and state-sampling walks were asked to sample that surface.

8. **2026-12-01, fork 56f877c (theoden8/flutter_inappwebview).**
   *What:* the stress session's walk found the route written once and then
   left: an extension still running for a site with no webview kept the
   container's old route after the site's proxy, the app-wide one, a saved
   proxy, Tor or an import moved it, so a move from none to a proxy sent its
   requests from the device's address. Rewriting the fork's route for every
   container on a change would have bound a route the app could not yet
   (Tor still starting), so a change now stops the extensions instead:
   `SiteNetworkController.routesMoved`, asked before any webview is let go,
   has the fork's `releaseWebExtensions` unload them for every site the
   change reaches that has no webview, or whose new route cannot be bound,
   all sent at once; they start again with the next webview or page, on
   the new route. A site with a webview on a route it can bind keeps them,
   since the change builds that webview again and the build moves the
   store, where a stop landing after it would leave the page with none. A
   webview built where the route cannot be bound yet loads none
   (`StoreBinding.routeUnbound`, which the popup, the headless check and the
   extension page read too), which also closes the launch case: a Tor site
   built while Tor started ran its extensions on no proxy at all.
   *Why partial:* each route change stops them where the page or controller
   that makes it calls `routesMoved`; a new path that moves a route without
   it strands them again. `test/web_extension_route_walk_test.dart` walks
   the site and app-wide edits against a model of the fork's route table and
   controllers and catches both planted stops and, planted by hand, a
   choice that ignores an unbound route, an app-wide change that stops
   nothing and an unbound webview that loads them; the saved-proxy, Tor and
   import paths are wired on the page, which no walk drives.

## Known open gaps

1. **Closed 2026-10-06.** Per-site LocalCDN was stored, shown and forced by
   the umbrella, but the native interceptor served the app-wide cache to
   every site and nothing told it a site opted out. It now rides the posture
   (`blocking.localCdn`, from `effectiveLocalCdnEnabled`) into
   `attachToWebViews`, which keeps it per site beside the DNS level and moves
   an attached interceptor's `@Volatile localCdnEnabled`. Gated by
   `LocalCdnPerSiteTest.kt` (JVM) and `integration_test/localcdn_per_site_test.dart`
   (emulator, cache vs network at the effect level).
2. The site's own webview reads a few values live from the model instead of
   its posture, because they change in place (a move into or out of an
   archive, a capture popup answered): the external-link mode, blocked
   cookies, capture modes, and `setController`'s four settings. They read the
   same `effective*` getters the resolver does.
3. **Decided 2026-12-01: kept, said (WEBEXT-022).** An extension's own
   webviews (background, options page, popup) take none of the site's
   blockers or shims. WebKit builds them from a fresh
   `WKWebViewConfiguration` with content rule lists off but for the
   extension's own (`WebExtensionContext::webViewConfiguration`), and the
   one list left on is named after the extension, which its own blocking
   rules already use, so no list of the app's can reach them. Only the
   route is the site's (attempt 7). Filtering by host at a loopback relay
   on the route was possible but would stop an extension reaching what the
   site blocks, which an ad-clicking extension exists to do, so the app
   keeps them unfiltered and the site's Extensions screen says so beside
   each extension.
