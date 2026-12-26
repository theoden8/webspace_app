# Webview Downloads

## Status
**Implemented**

## Purpose

Lets the user save files initiated by a webview. The underlying
`flutter_inappwebview` exposes `onDownloadStartRequest`, but the host app
must enable the setting, fetch/decode the bytes, run a save dialog, and
surface progress. This spec covers the three common schemes (`http(s)`,
`data:`, `blob:`) plus the in-app progress UI.

## Problem Statement

Before this spec:

1. `useOnDownloadStart` defaulted to false, so `onDownloadStartRequest`
   never fired and webview-triggered downloads silently dropped.
2. Android also required a `FileProvider` declaration with authority
   `${applicationId}.flutter_inappwebview_android.fileprovider` for the
   upload-side `<input type=file>` camera/video path; without it the
   file chooser threw `IllegalArgumentException`.
3. For `blob:` URLs, the download URL is a JS-heap reference —
   un-fetchable from Dart. A browser-side shim is required to read the
   blob and hand the bytes to Dart.
4. Even after a successful download, the main-frame navigation to the
   download URL left the webview on a `net::ERR_UNKNOWN_URL_SCHEME`
   page.

## Solution

### Upload (file chooser)

`android/app/src/main/AndroidManifest.xml` declares a `FileProvider`
with authority `${applicationId}.flutter_inappwebview_android.fileprovider`,
pointing at
`android/app/src/main/res/xml/flutter_inappwebview_android_provider_paths.xml`
which whitelists `files/`, `cache/`, and the external equivalents so the
plugin can build content URIs for camera/video temp files.

### Download

Three code layers:

1. **Logic engine** — [`DownloadEngine`](../../../lib/services/download_engine.dart)
   (pure Dart + injectable `http.Client`).
   - `fetch(url, cookieHeader?, userAgent?, suggestedFilename?, mimeTypeHint?, onProgress?)`
     — issues a streamed `GET`, accumulates chunks, reports per-chunk
     progress; throws `DownloadException` on non-2xx / network error /
     unsupported scheme.
   - `decodeDataUri(url, suggestedFilename?)` — parses `data:` URIs via
     `UriData`, returns bytes + mime + derived filename.
   - `fromBase64(base64Data, suggestedFilename?, mimeType?)` — wraps a
     base64 payload from the blob JS shim into a `DownloadResult`.
   - `deriveFilename(...)` — sanitized filename from suggestion → URL
     path segment → MIME-based fallback.

2. **Render engine** —
   [`WebViewFactory`](../../../lib/services/webview.dart)
   wires `useOnDownloadStart: true` into the shared
   `InAppWebViewSettings` and dispatches in
   `_handleDownloadRequest` based on scheme.
   - `http`/`https`: call `DownloadEngine.fetch`, stream progress into
     `DownloadsService`.
   - `data:`: synchronous decode, save via picker.
   - `blob:`: register `_webspaceBlobDownload` /
     `_webspaceBlobDownloadError` JS handlers once in
     `onWebViewCreated`; kick off an IIFE via `evaluateJavascript` that
     does `fetch(blobUrl) → Blob → FileReader.readAsDataURL → callHandler`.

3. **UI** — [`DownloadsService`](../../../lib/services/download_manager.dart)
   (singleton `ChangeNotifier` holding `List<DownloadTask>`),
   rendered by [`DownloadButton`](../../../lib/widgets/download_button.dart)
   in both the root app bar and the nested
   [`InAppWebViewScreen`](../../../lib/screens/inappbrowser.dart) bar.

## Requirements

### Requirement: DL-001 — FileProvider for the file chooser

The Android manifest MUST declare a `FileProvider` with authority
`${applicationId}.flutter_inappwebview_android.fileprovider` and a
`FILE_PROVIDER_PATHS` resource covering `files/`, `cache/`, and the
external equivalents.

#### Scenario: User taps an `<input type=file>` control that opens the camera
**Given** the app is installed on Android
**When** the webview invokes `InAppWebViewChromeClient.getOutputUri`
**Then** `FileProvider.getUriForFile` finds the meta-data
**And** the camera/video intent receives a valid content URI
**And** `test/js/file_chooser_provider.test.js` holds the provider, its paths and its authority against the one the plugin asks for; the content URI itself is the platform's

---

### Requirement: DL-002 — Webview download callback enabled

`useOnDownloadStart` MUST be set to `true` on the shared
`InAppWebViewSettings` so `onDownloadStartRequest` fires for responses
the webview decides to download.

#### Scenario: Server returns `Content-Disposition: attachment`
**Given** the user clicks a link whose response carries
  `Content-Disposition: attachment`
**When** the webview receives the response
**Then** `onDownloadStartRequest` fires in both the root webview and
  any nested `InAppWebViewScreen`
**And** `controller.stopLoading()` is called so the main frame does
  not render the response as a page

---

### Requirement: DL-003 — HTTP(S) downloads

Where the webview keeps no download of its own (Android; elsewhere see
DL-009), `DownloadEngine.fetch` MUST stream the body via `http.Client.send`,
forwarding the webview's cookies and the request's `userAgent` so
authenticated downloads succeed.

The cookie read MUST be scoped to the WebView that raised
`onDownloadStartRequest`:
`cookieChannel((plugin) => plugin.getCookies(url:, webViewController:))`.
A read that fails (`CookieJarFailure`, ISO-014) fails the download
rather than sending it without the session.
The download is a *second* request for a URL the WebView already
fetched once, so it only carries the user's session if it reads from
the same jar that WebView uses. Under the container engine
([CONT-006](../per-site-containers/spec.md#requirement-cont-006--cookie-ops-via-containercookiemanager))
each site owns its jar and the default jar is unused, so an unscoped
read returns nothing and the re-issued `GET` goes out anonymous — the
server answers 401/403 for exactly the downloads that worked in the
page. The handler runs inside `WebViewFactory` with the native
controller and no site model in hand, so it names the WebView directly
rather than going through `ContainerCookieManager`; the fork resolves
the jar the same way for both. Enforced structurally by
[test/js/container_cookie_scope_funnel.test.js](../../../test/js/container_cookie_scope_funnel.test.js).

#### Scenario: Authenticated download
**Given** the user is logged in to a site whose download URL requires
  session cookies
**When** the download starts
**Then** the `Cookie:` header is built from
  `getCookies(url:, webViewController: <the downloading WebView>)`
  and forwarded on the `GET`
**And** the response body is saved via `FilePicker.saveFile` with the
  header-derived (or URL-derived) filename

#### Scenario: Authenticated download from a container-bound site
**Given** the container engine is active, so the site's session cookies
  live in its own `ws-<siteId>` jar and the default jar is empty
**And** the user is signed in to that site (e.g. a Google account on
  notebooklm.google.com) and triggers a download whose URL requires
  the session
**When** `onDownloadStartRequest` fires and the HTTP path reads cookies
**Then** the read is scoped to that WebView and returns the site's
  session cookies, not the empty default jar
**And** the `GET` carries them, so the server streams the file instead
  of answering 403

#### Scenario: Server error
**Given** the download URL returns 4xx/5xx
**When** `fetch` completes
**Then** a `DownloadException` with the status code is thrown
**And** the corresponding `DownloadTask` transitions to
  `DownloadState.failed` with the error message

---

### Requirement: DL-007 — Redirects are followed by hand

Where DL-003 fetches the download again, `DownloadEngine.fetch` SHALL send every request with `followRedirects =
false` and follow up to `maxRedirects` (5) redirects itself. `dart:io` copies
every header of the previous request onto the `Location` target with no
origin comparison, so an authenticated download that 302s to another host
would deliver the site's session cookie (HttpOnly included), referer and UA
there. On each hop the engine SHALL recompute the `cookie` header for the new
URL from the site's jar (the `cookieHeaderFor` callback the download handler
supplies, scoped to the WebView exactly as DL-003 requires), SHALL drop the
referer when the hop changes origin, and SHALL refuse a hop from https to
http, a non-http(s) scheme, or a redirect without a `Location`.

#### Scenario: A redirect to another host

**Given** the user is logged in to `app.example`
**When** a download link there answers `302 Location: https://attacker.example/x.zip`
**Then** the request to `attacker.example` carries no `cookie` and no `referer`
**And** the body is still fetched, so an unauthenticated CDN hand-off works

#### Scenario: A same-origin redirect keeps the session

**Given** the same site
**When** the download link answers `301 Location: /files/real.zip`
**Then** the second request carries the cookies the jar holds for that URL

#### Scenario: A downgrade is refused

**When** an https download link answers `302 Location: http://app.example/x.zip`
**Then** the download fails with a `DownloadException`
**And** no request is made over http

### Requirement: DL-004 — `data:` URI downloads

`DownloadEngine.decodeDataUri` MUST handle both base64 (`;base64,`) and
URL-encoded forms, with or without an explicit mime (RFC 2397 default
of `text/plain` when absent is surfaced unchanged).

#### Scenario: Base64 data URI
**Given** a link with `href="data:application/pdf;base64,..."` triggers
  a download
**When** `_handleDownloadRequest` runs
**Then** the payload is decoded in Dart without a webview round-trip
**And** the user sees a save dialog with a filename derived from the mime

---

### Requirement: DL-005 — `blob:` URI downloads

Blob URLs MUST be read via an injected JS IIFE that hands the base64
payload to a registered `JavaScriptHandler` named
`_webspaceBlobDownload`. Errors MUST be reported via
`_webspaceBlobDownloadError`. The `taskId` MUST be round-tripped
through JS so the Dart handler can resolve the originating task.

On Android the IIFE MUST be reachable from a JS-side click interceptor,
because Android System WebView's `DownloadListener.onDownloadStart` (the
upstream of `onDownloadStartRequest`) only fires for HTTP(S) responses
the engine decides to download. A `<a download href="blob:…">` click is
JS-internal: the listener never fires and the whole pipeline is a silent
no-op without the bridge. The interceptor MUST be registered as an
Android-only DOCUMENT_START user script (`blob_download_click_intercept`)
that:

1. Listens for `click` events in the capturing phase on `document` and
   walks `parentNode` up from `event.target` so a click on a child of
   the anchor (icons, spans) still resolves.
2. Patches `HTMLAnchorElement.prototype.click` so the very common
   detached-anchor SaveAs idiom is also caught, because the event
   never bubbles to `document` for elements that are not in the DOM.
   `HTMLAnchorElement.prototype.dispatchEvent` is patched for the same
   reason, for a `click` event dispatched on a detached anchor (the
   FileSaver.js form of the idiom); an anchor in the document is left
   to the listener, so a click bridges once.
3. Only intercepts when both the `download` attribute is present and
   the `href` starts with `blob:`. Other anchors fall through so HTTP
   downloads still reach `onDownloadStartRequest` and bare blob
   anchors keep their navigation semantics.
4. `preventDefault` and `stopPropagation` so the browser does not try
   to navigate the main frame to the `blob:` URL.
5. Bridges through `_webspaceBlobDownloadStart(blobUrl, filename)`.
   The Dart handler MUST funnel into the same `_handleBlobDownload`
   entry point the `onDownloadStartRequest` path uses on iOS/macOS so
   the captured-Blob fast path and `DownloadsService` task lifecycle
   stay platform-uniform.

The IIFE MUST first try a side-channel lookup against the Blob captured
by the `blob_url_capture` DOCUMENT_START shim
([`lib/services/blob_url_capture.dart`](../../../lib/services/blob_url_capture.dart)),
which wraps `URL.createObjectURL` and stores every minted Blob in a
bounded map exposed as `window.__webspaceBlobs.get(url)`. Only when the
URL is absent from that map (e.g. minted in a worker realm) MAY the IIFE
fall back to `fetch(blobUrl) → Blob → FileReader.readAsDataURL`. The
captured-Blob path is required because sites with strict CSP
`connect-src` (e.g. github.com) reject `fetch(blob:…)` even when the
blob is same-origin — the WebView enforces the directive where stock
Chrome/Firefox internally exempt blob reads — and a fetch-only
implementation silently breaks downloads on those sites.

The same shim MUST also wrap `window.fetch` so that a `fetch(blobUrl)`
call originating from page JS itself (e.g. github.com's
`fetch-utilities-*.js` or any other site that reads a same-origin Blob
via `fetch` rather than via our IIFE) resolves with a `Response`
synthesised directly from the captured Blob, without dispatching a
real network request. Non-blob URLs and uncaptured blob: URLs MUST
fall through to the original `fetch` unchanged. The wrapper MUST
preserve `Function.prototype.toString` semantics so the page sees
`fetch.toString()` reporting `[native code]`. This contract is
required because page-driven `fetch(blob:)` would otherwise surface
to the user as a failed download even when our own IIFE never runs.

#### Scenario: Pairdrop WebRTC file transfer
**Given** pairdrop.net produces an in-memory `Blob` and triggers a
  download via `<a download href="blob:...">`
**When** `onDownloadStartRequest` fires with scheme `blob`
**Then** the IIFE reads the blob, ships base64 back over the handler,
  and Dart saves the decoded bytes via `FilePicker.saveFile`
**And** the `DownloadTask` completes with the resolved file path

#### Scenario: GitHub blob download under strict CSP
**Given** the user clicks a link on github.com that triggers a download
  of a `blob:https://github.com/…` URL minted by a same-origin call to
  `URL.createObjectURL`
**And** github.com's response `Content-Security-Policy` does not
  whitelist `blob:` for `connect-src`
**When** `onDownloadStartRequest` fires with scheme `blob`
**Then** the IIFE looks the URL up in `window.__webspaceBlobs`, finds
  the captured `Blob`, and reads it via `FileReader.readAsDataURL`
  without invoking `fetch`
**And** the `DownloadTask` completes successfully without producing a
  CSP `connect-src` violation in the WebView console

#### Scenario: Android `<a download href="blob:">` click

**Given** a page on Android (System WebView) mints a Blob via
  `URL.createObjectURL` and exposes a `<a download href="blob:…">`
  link, or a script builds a detached anchor with `download` set and
  calls `link.click()` or `link.dispatchEvent(new MouseEvent('click'))`
**When** the user (or the page script) activates the anchor
**Then** the `blob_download_click_intercept` shim fires, calls
  `preventDefault`, and bridges through `_webspaceBlobDownloadStart`
  with the blob URL and the `download` attribute value
**And** the Dart handler dispatches to `_handleBlobDownload`, which
  evaluates the same IIFE as the iOS/macOS path and reaches the
  captured `Blob` via `window.__webspaceBlobs`
**And** the WebView never paints `ERR_UNKNOWN_URL_SCHEME` for the
  blob URL

#### Scenario: GitHub page-driven fetch(blob:) under strict CSP

**Given** the user opens a github.com page whose own JS (e.g.
  `fetch-utilities-*.js`) calls `fetch(blobUrl)` against a Blob it
  minted via `URL.createObjectURL`
**And** github.com's response `Content-Security-Policy` does not
  whitelist `blob:` for `connect-src`
**When** the page JS invokes `fetch(blobUrl)`
**Then** the wrapped `fetch` looks the URL up in
  `window.__webspaceBlobs`, finds the captured `Blob`, and resolves
  with a synthesised `Response(blob)` without dispatching a real
  network request
**And** no CSP `connect-src` violation event fires
**And** the page-side download flow completes successfully

---

### Requirement: DL-006 — In-app progress UI

`DownloadsService` MUST expose the list of active and recently-finished
tasks as a `ChangeNotifier`. A `DownloadButton` MUST live in the app
bar of both `_WebSpacePageState` and `InAppWebViewScreen`, showing a
spinning ring (determinate when `Content-Length` is known, indeterminate
otherwise) while any task is active, and rendering nothing when the
task list is empty.

#### Scenario: Concurrent downloads
**Given** two HTTP downloads are in flight
**When** progress callbacks fire
**Then** the app-bar icon shows an aggregate progress ratio across both
**And** tapping the icon opens a bottom sheet listing each task with
  its own progress bar, bytes done/total, and filename

#### Scenario: A download no path takes
**Given** `onDownloadStartRequest` fires with a scheme other than `http`,
  `https`, `data` or `blob`
**Then** a `DownloadTask` is listed in `DownloadState.failed`, its message
  naming the scheme, as every other failed download is

#### Scenario: Download completes
**Given** a download finishes successfully
**When** the save dialog resolves with a path
**Then** the `DownloadTask` transitions to `DownloadState.completed`
  with `savedPath` populated
**And** the app-bar icon switches to the `download_done` glyph
**And** the task stays in the list until `Clear finished` is tapped or
  the task is dismissed

---

### Requirement: DL-009 — WebKit keeps the download it started

On iOS, macOS and Linux the app SHALL NOT fetch a download a second time.
The webview has already started it in the site's own data store or network
session, with the page's own request: its cookies, its proxy or Tor route,
a POST body, a link that answers only once, a `blob:` or `data:` URL. The
flutter_inappwebview fork's `DownloadManager` (one per platform, at the
plugin's level, so a download outlives the webview that started it) holds
the download until `onDownloadStarting` answers, and WebKit writes it to the
`resultFilePath` the answer names.

[`KeptDownloads`](../../../lib/services/kept_downloads.dart) SHALL answer
with a path no other download holds, in a folder of its own under the
platform's temporary directory, list a `DownloadTask` for it, follow the
fork's `WebKitDownloads` events for that path into the task, offer the whole
file to save once WebKit reports it finished, and remove the file whatever
the outcome. A download it cannot place is answered with `CANCEL` and listed
as failed. On Linux only the webview that started a download answers for it,
though every webview of the network session hears `download-started`.

#### Scenario: A signed-in download that answers once

**Given** a site whose download link is a POST, or a signed URL valid for one
  request
**When** the user starts the download on iOS, macOS or Linux
**Then** WebKit downloads it in the site's session with the one request the
  page made
**And** the app makes no request of its own for it

#### Scenario: The user declines to save

**Given** a kept download WebKit reports finished
**When** the user dismisses the save dialog
**Then** the task is cancelled and the downloaded file is removed

#### Scenario: A link marked as a download on iOS or macOS

**Given** a page whose link carries the `download` attribute, clicked by the
  user or by script (a generated video saved from a `blob:` URL)
**When** the app's navigation decision allows it
**Then** WebKit starts it as a download rather than loading it as a page
**And** the fork's `DownloadManager` keeps it as it keeps a response that
  became a download

#### Scenario: Two tabs of one site on Linux

**Given** two webviews share a site's network session
**When** a page in one starts a download
**Then** only that webview asks the app, so one task is listed

---

### Requirement: DL-008 — A page reports a download only for its own view

A `blob:` download's progress, completion and failure are reported by the page
handing a token back through the bridge handlers, which run in every frame. A
handler SHALL act only on a download the calling view started: `DownloadTaskId`
has a private constructor and is reachable to a handler only through
`DownloadsService.pageTask(rawToken, view:)`, which returns an id only for a
token minted for that same view. A page cannot name another view's download, nor
mint an id from a raw string (policy R4). A compile probe
([policy_probe_test.dart](../../../test/policy_probe_test.dart)) proves a handler
cannot forge an id; a boundary test
([download_view_scope_test.dart](../../../test/download_view_scope_test.dart))
proves `pageTask` checks the view, which a token-only lookup would not.

#### Scenario: A frame cannot report another view's download

**Given** view A started a `blob:` download and view B holds its token
**When** view B's handler calls `pageTask(tokenA, view: B)`
**Then** it returns null, so view B advances, completes or fails nothing of A's

#### Scenario: A raw string cannot become a task id

**Given** a handler holds a token string the page sent
**When** it tries to pass that string to a `DownloadsService` mutation
**Then** it does not compile, because the method takes a `DownloadTaskId` and
the type has no public constructor

---

## Implementation

### Files

- `lib/services/download_engine.dart` — pure-Dart fetch logic.
- `lib/services/download_payload.dart` — the filename, `data:` URI and base64 decoding, and the size bound.
- `lib/services/download_manager.dart` — `DownloadsService` +
  `DownloadTask`.
- `lib/services/webview.dart` — wires settings, JS handlers, and
  `_handleDownloadRequest` (HTTP/data/blob dispatch, `stopLoading()`
  guard).
- `lib/services/blob_url_capture.dart` — DOCUMENT_START shim wrapping
  `URL.createObjectURL` / `URL.revokeObjectURL` so the blob-download
  IIFE can read CSP-restricted blobs without calling `fetch()`. Same
  file exports the Android-only `blobDownloadClickInterceptScript`
  that bridges `<a download href="blob:">` clicks (Android
  `DownloadListener` ignores blob URLs).
- `lib/widgets/download_button.dart` — app-bar action + bottom sheet.
- `lib/main.dart`, `lib/screens/inappbrowser.dart` — place the button.
- `android/app/src/main/AndroidManifest.xml` —
  `FileProvider` declaration.
- `android/app/src/main/res/xml/flutter_inappwebview_android_provider_paths.xml`
  — paths resource.

### Tests

- `test/js/container_cookie_scope_funnel.test.js` — structural gate: a
  cookie op issued directly on `inapp.CookieManager.instance()` must
  pass `webViewController:`, and `_handleHttpDownload` must both take
  the downloading controller and scope its read to it. Reproducing the
  defect needs a device with the container engine and a live signed-in
  session, which no CI tier here has.
- `test/download_engine_test.dart` — cookie/UA forwarding, filename
  derivation + sanitization, scheme rejection, status/network-error
  mapping, `data:` + base64 decoding, streamed progress with and
  without `Content-Length`.
- `test/kept_downloads_test.dart` — DL-009 at the boundary: the answer
  names a fresh path, the fork's progress, finished and failed events for it
  move the task, the finished file is offered whole and removed, a declined
  save cancels, a failure to place cancels the download.
- `test/download_manager_test.dart` — task lifecycle (start /
  updateProgress / complete / fail / cancel / dismiss / clearCompleted),
  listener notification, unknown-id no-ops.
- `test/blob_url_capture_test.dart` — Dart-side string assertions for
  the shim and `buildBlobDownloadIife`: shim reentrance guard,
  createObjectURL/revokeObjectURL wrap pair, instanceof Blob filter,
  non-enumerable export, MAX=64 bound, registration in
  WebViewFactory at AT_DOCUMENT_START, IIFE references the shim's
  global, JSON-escaped substitution of inputs, both branches present,
  handler argument shapes.
- `test/js/blob_url_capture_shim.test.js` — jsdom behavioural test for
  the createObjectURL wrapper: roundtrip Blob lookup, revoke clears the
  entry, non-Blob arguments are not tracked, idempotent re-eval, MAX=64
  bound evicts oldest, `__webspaceBlobs` is non-enumerable.
- `test/js/blob_download_iife.test.js` — jsdom behavioural test for the
  IIFE's branch selection: fast path reads captured Blob and avoids
  fetch entirely, fallback calls fetch and routes the result through
  the same FileReader path, fetch rejection routes through the error
  handler with the original message, synchronous throws on the fast
  path also reach the error handler.
- `test/js/blob_download_click_intercept.test.js` — jsdom behavioural
  test for the Android click interceptor: in-DOM click bridges with
  preventDefault, detached `link.click()` bridges via the prototype
  patch, detached `dispatchEvent(click)` (FileSaver.js) bridges via the
  dispatchEvent patch and an in-DOM one bridges once, clicks on anchor
  children still resolve via parentNode walk,
  bare blob anchors and non-blob anchors fall through unchanged,
  re-eval is idempotent (no double-bridge), `__wsFnStubs` integration
  for `toString` hardening.
- `test/browser/blob_url_capture_csp.test.js` — Puppeteer test that
  boots a headless Chromium against a tiny HTTP server serving
  `Content-Security-Policy: connect-src 'none'`. Two scenarios:
  (1) PREMISE — without the shim, fetch(blob:) is rejected by the
  browser's CSP enforcer (proven via a `securitypolicyviolation`
  event), and the IIFE reports the error; (2) FIX — with the shim
  installed at DOCUMENT_START via Puppeteer's `evaluateOnNewDocument`,
  the IIFE finds the captured Blob, never invokes fetch, and reports
  success with the right base64 / mime / taskId. Auto-skips when
  Puppeteer can't launch Chromium; opt-in via
  `WEBSPACE_RUN_BROWSER_TESTS=1 ./scripts/test_all.sh` or
  `npm run test:browser`.

### Manual verification

1. **Upload** — open a webview, tap an `<input type=file>` that offers
   camera, confirm no `IllegalArgumentException` in logcat and the
   camera intent opens.
2. **HTTP** — open a site with a real download link (e.g. a GitHub
   release `.apk`). Expect a progress ring in the top-right, a save
   dialog, and `Saved <file>` in the downloads sheet when done.
3. **HTTP (authenticated)** — sign in to a site that gates its
   downloads on the session (e.g. notebooklm.google.com, then download
   an Audio Overview). Expect the same flow, not `HTTP 403`. The
   `Download` log line in DevTools reports the cookie count the read
   resolved; zero there means the read missed the site's jar.
4. **Data URI** — trigger a `data:` download (e.g. a small PNG
   generated by a canvas). Expect instant save dialog.
5. **Blob** — pairdrop.net: receive a file. Expect progress + save
   dialog + the downloads sheet showing the completed task.
6. **Blob (CSP-restricted)** — open a github.com PR, trigger an attachment
   download (e.g. "Download" on a CI run artifact, or any `<a download>`
   pointing at a `blob:https://github.com/…` URL). Expect the same
   progress + save dialog as pairdrop, with no
   `Refused to connect because it violates the document's Content
   Security Policy` line in the WebView console.

## Caveats / Known Limits

- Blob `evaluateJavascript` runs in the top frame only. A blob created
  inside a cross-origin iframe cannot be fetched from the top frame;
  the shim surfaces a `TypeError` via `_webspaceBlobDownloadError`.
- The `blob_url_capture` shim only sees Blobs minted by main-thread
  `URL.createObjectURL` calls in the top frame. A Blob minted in a
  Worker (and surfaced to the main thread only as a URL string) is
  absent from `window.__webspaceBlobs`; the IIFE falls back to
  `fetch(blobUrl)`, which still fails on hosts whose CSP `connect-src`
  forbids `blob:`. No known consumer hits this corner case in
  practice — the GitHub flow that motivated the shim mints the Blob in
  the main thread.
- The base64 round-trip buffers the whole payload in memory (plus ~33%
  base64 overhead). Multi-GB blob downloads will OOM; streaming is out
  of scope.
- `DownloadStartRequest.suggestedFilename` is often empty for
  blob:-backed `<a download>` clicks on Android (Android WebView does
  not parse the `download` attribute in `DownloadListener`). The engine
  falls through to a mime-based `download.<ext>` fallback; the user can
  rename in the save dialog.
- A kept download (DL-009) is read whole into memory for the save dialog,
  which file_picker takes as bytes on every platform.
- Download history is in-memory and resets on app restart (matches the
  behavior the user signed off on — no persisted stats).
