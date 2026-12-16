# uBlock Origin scriptlets

## Why

The content blocker does not block the ads that play inside a video
(discussion #994). A video site serves them from the hosts that serve the
video, so no request rule can drop them. uBlock Origin removes them with
scriptlets: `+js(...)` rules run a small function in the page that prunes the
ad fields out of the player's data as the page parses or fetches it. The
engine (adblock-rust) parses such rules, but the app gave it no scriptlet to
run and never read what it assembled, so every `+js(...)` rule did nothing.

uBO's scriptlets are code under GPL-3.0. The app is MIT and its builds may
not carry GPL code (LICENSE-001), and App Review limits code an app installs
on its own (guideline 2.5.2). So the code is uBO's, fetched from its release
only when the user asks, as an extension is added from a link (WEBEXT-017).

## What Changes

- **Scriptlets on a tap.** A row in the content blocker's settings downloads
  uBO's latest release from GitHub and converts its scriptlet modules on the
  device into what the engine runs; a release that cannot be read leaves the
  one in use (CB-024).
- **Trust as uBO grants it.** The scriptlets uBO marks `requiresTrust` (those
  that rewrite what a page receives) run only from uBO's own lists, as in
  uBO; a list from anywhere else, or one the user wrote, calls the rest
  (CB-025). uBO's two lists, uBlock filters and its Quick fixes, join the
  defaults (CB-002), not downloaded until the user asks.
- **In the page before the page.** The scriptlets a page's rules call run at
  document start, once per document, on the host they were assembled for
  (CB-026), spliced into the script text so a page's CSP cannot refuse them.
- **Updates.** An opt-in daily check (default off) installs a newer release
  on builds outside the App Store and offers it for a tap on App Store builds
  (CB-027), as extension updates are handled (WEBEXT-018, WEBEXT-019).
- **LICENSE-002** names code the user downloads beside the data, and the
  gates that hold a build and the repo to it recognise uBO's scriptlets.

## Impact

- `rust/webspace_adblock`: a trusted list's rules carry the engine's trust
  bit; `ws_engine_use_scriptlets` gives an engine its scriptlets.
- `lib/services/scriptlet_bundle_engine.dart` (conversion, trust, update
  rules), `scriptlet_bundle_service.dart` (download, storage, check),
  `content_blocker_service.dart`, `lib/js/content_blocker_scriptlets.js`,
  `PageJs.withCode`, `ShimGroup.contentBlockerScriptlets`.
- A new pref, `uboScriptletsAutoUpdate`, carried in a backup.

## Out of scope

- uBO's `world: ISOLATED` scriptlets run in the page's world, as every
  scriptlet here does.
- Scriptlets on Android's native interceptor: they run in the page, from the
  engine Dart holds, on every platform alike.
