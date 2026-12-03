# SEC-045 remediation: platform-sourced frame identity for the JS bridge

The implementable fix for SEC-045 ([2026-11-07-review.md](2026-11-07-review.md)).
It belongs in `theoden8/flutter_inappwebview` plus the app's handler wiring.

> **Status (as built): Android shipped as the target fix; Linux shipped the
> fail-closed stopgap.** The fork fix is tagged `v6.2.0-beta.3-privacy-v13.20`
> and pinned into the app by #1172 (squash f2bc5b25). Android routes the handler
> call through the internal `WebViewCompat.addWebMessageListener`, so the engine
> supplies the origin and main-frame flag. Linux injects the bridge
> main-frame-only (the stopgap in this doc), denying subframes a capability by
> absence; the web-process-extension fix that would *attribute* subframes is
> still owed (see "Linux" below). The regression,
> `integration_test/sec045_iframe_attribution_test.dart`, passed on the Android
> and Linux real-engine tiers. The sections below are the full plan, kept as the
> record of what each path owes next.

## The invariant to establish

> The `origin` and `isMainFrame` a bridge handler acts on come from the engine,
> never from the page.

Today that holds on iOS and macOS (`message.frameInfo`) and not on Android or
Linux.

## Why the secret is not the fix

`expectedBridgeSecret` is one `UUID.randomUUID()` per webview
(`InAppWebView.java:231`), baked into the bridge script injected into that
webview's frames. Consequences:

- **Different sites are already separated.** Each site is its own webview, with
  its own secret and container, and cannot reach another site's JS realm. No
  cross-site secret theft is reachable.
- **Within one webview the secret separates nothing.** Every frame carries the
  same secret, so a foreign cross-origin frame already holds it. The exposure is
  not theft; it is that the native side believes the `origin` and `isMainFrame`
  the frame *sends*. Making the secret unstealable changes nothing here.

So the secret stays only as defence in depth. The fix is to stop trusting
page-supplied identity.

## Android

The fork already has `WebViewCompat.addWebMessageListener`
(`web_message/WebMessageListener.java`), whose `onPostMessage` delivers
`sourceOrigin` and `isMainFrame` from Chromium.

1. Carry the handler call over a `WebMessageListener` channel instead of the
   `@JavascriptInterface _callHandler` method. The injected `callHandler` posts
   `{handlerName, _callHandlerID, args}` through the listener's JS object; it
   no longer sends `origin` or `isMainFrame`.
2. In `onPostMessage`, dispatch with the native-supplied `sourceOrigin` and
   `isMainFrame`. Drop the page-supplied values from
   `JavaScriptHandlerFunctionData` entirely, so no handler can read them.
3. Reply through `JavaScriptReplyProxy.postMessage(...)`, not
   `evaluateJavascript("...resolve(...)")`.
4. Gate on `WebViewFeature.WEB_MESSAGE_LISTENER`. Where it is unsupported, an
   identity-bearing handler **fails closed** (answers as a foreign origin would)
   rather than trusting the page. Non-identity internal handlers may keep the
   old path.

## Linux (WPE WebKit, non-Chromium)

WebKit's GLib script-message signal delivers only
`(WebKitUserContentManager*, JSCValue* value, WebKitScriptMessageReply*)`
(`user_content_controller.cc`, `onScriptMessageWithReplyReceived`): **no
sending-frame origin, no main-frame flag.** This is still true on current
WebKitGTK/WPE (the signal, added in 2.40, keeps this shape through 2.54); an
upstream request to add frame info exists but has not landed. So the UI process
cannot learn the calling frame from this signal, and `webkit_web_view_get_uri`
returns the top document's URL for every caller.

The identity does exist, in the **web process**. The secure fix is a **WebKit
web process extension** (`WebKitWebProcessExtension`), which the fork already
loads: `webkit_web_context_set_web_process_extensions_directory`
(`webview_environment.cc:238`, settings key `webProcessExtensionsDirectory`).
The extension runs where the page's JS cannot reach it and where the real frame
is available:

1. At each frame's `window-object-cleared`, the extension binds the bridge's
   `callHandler` for that document, capturing the frame's own origin (from
   `webkit_frame`'s URI on the web-process side) and
   `webkit_frame_is_main_frame`. The page cannot forge these; they are read in
   the web process, not supplied by page script.
2. A handler call is forwarded to the UI process with that captured identity
   attached, as a user message (`webkit_web_page_send_message_to_view`), not in
   a payload the page built.
3. The UI process reads the origin and main-frame flag from the user message
   and ignores anything the page put in the call body.

This **attributes** every frame correctly, so it keeps full functionality
(cross-origin iframes still answerable per PERM-002) and is secure. It is more
work than Android's: it adds a web-process-extension library to the Linux
bundle, built against the WPE headers, loaded from the per-site container's
extension directory.

Two conditions on the implementation:

- **The identity travels on a channel page JS cannot reach.** Use WebKit's
  user-message API between the web process and the UI process
  (`webkit_web_page_send_message_to_view`, and the UI-side `user-message-received`
  signal), never a script message handler or any `window.*` the page can call.
  The page cannot forge it because the message is composed in the web process
  from the frame WebKit itself reports, and the user-message channel is not
  exposed to page script at all: a page has no API to send a UI-process user
  message or to name another frame's origin on one.
- **BUG-007 applies.** The extension is native code a web-process thread runs, so
  any state it shares with another thread is single-owner, immutable-snapshot, or
  under one guard, never a lock on the writer alone
  ([docs/bugs/007-native-shared-state-races.md](../bugs/007-native-shared-state-races.md)).
  Ship it with a structural gate or test in the shape of the existing native
  ones, plus a test that a subframe's handler call arrives tagged with the
  subframe's own origin, not the top document's.

Fallback if the extension is not yet built: inject the bridge
**main-frame-only** on Linux (the bridge plugin script's `forMainFrameOnly`,
kept `false` elsewhere for the shims). Only the top document can then call a
handler, `webkit_web_view_get_uri` is that caller's own origin, and a subframe
is denied a capability by absence. This is secure (fail-closed) but a
same-origin subframe loses handler access, so it is a stopgap, not the target.

## App side

- `page_handlers.dart` keeps reading identity from
  `JavaScriptHandlerFunctionData`; once the fork fills it from the platform, no
  app change is needed for correctness.
- The `Requester` type (see the owed R2 design) can then take a private
  constructor whose only factory reads that platform-supplied identity, so a
  handler cannot build a requester from a page value. That moves R2's requester,
  CAM-013 and PASSKEY-004 from assumed to enforced.

## Verification

The fix is proved by type (Android/Apple, the `Requester` probe) where the
platform supplies the identity. An integration test **partly** verifies it in
addition, from the black box, on the real engine, which no type or model shows
end to end. This is the lab's S2 scenario, and it is evidence, not proof: it
covers the attacks tried, only after the fix exists, and each tier counts only
for its own engine.

1. Build the plugin example and the app on an Android emulator.
2. Run the plugin's instrumented tests.
3. Add an integration test per real-engine tier (Android emulator, Linux WPE,
   macOS WKWebView): a cross-origin iframe calling a capture, location,
   notification or passkey handler is attributed to the iframe's origin, never
   the top document's, and is denied the site's grant. On Linux a subframe's
   call reports the subframe's origin.
4. Keep the pre-fix build as the vulnerable control: the same test must show the
   leak on it, or the test is measuring nothing. The Puppeteer browser tier uses
   a mock bridge and never counts as native evidence (lab.md).

Type or model is the proof; these integration tests are the regression that
shows it holds on the real engine. The regression
(`integration_test/sec045_iframe_attribution_test.dart`) now passes on the
Android emulator and Linux WPE tiers (#1172), so the exploitable leak is closed
on every affected platform and SEC-045 is marked fixed in
[2026-11-07-review.md](2026-11-07-review.md). What stays owed is provability and
Linux attribution, not an open leak: R2 to R4 keep their platform caveat in
[policy.md](policy.md) and their `type`-owed rows in
[policy_debt.tsv](policy_debt.tsv) until the app-side `Requester`
private-constructor type lands (Android/Apple, compile-enforced) and the Linux
web-process extension attributes subframes.
