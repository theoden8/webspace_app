# Enhanced Tracking Protection (umbrella)

## Status
**Implemented**

## Purpose

Bundle the per-site tracker-blocking surfaces (`clearUrlEnabled`,
`dnsBlockEnabled`, `contentBlockEnabled`, `localCdnEnabled`) and an
anti-fingerprinting JS shim under one umbrella per-site toggle, modelled
on Firefox's "Enhanced Tracking Protection". When the umbrella is on,
the site runs in the strongest-supported posture without users having
to enable each axis separately, and a list blocker that breaks the site
can still be switched off on its own without giving up the rest of the
umbrella (ETP-002).

## Problem Statement

Two distinct problem classes that an end user shouldn't have to think
about separately:

1. **Tracker network requests.** ClearURLs strips known tracking params,
   the DNS blocklist drops requests to known-tracker domains, the
   content blocker hides ad/tracker subresources via filter lists, and
   LocalCDN serves popular third-party CDN libraries from an on-device
   cache so the CDN provider can't observe browsing activity. Each has
   its own toggle, and a user who wants "block trackers for this site"
   today has to know to flip four switches.
2. **Browser fingerprinting.** Tracker scripts that can't load network
   beacons can still re-identify a user across sessions via Canvas
   pixel hashes, WebGL vendor/renderer strings, audio synthesis output,
   font enumeration, screen dimensions, window/viewport dimensions,
   hardware concurrency, plugin lists, battery state, voice list,
   high-resolution timers, and element bounding boxes. None of these
   were addressed.

The umbrella addresses both: one switch, both behaviours.

## Solution

Add a per-site `trackingProtectionEnabled` boolean (default true) to
`WebViewModel`. When true:

* ClearURLs, the DNS blocklist and the content blocker are on unless the
  site made its own choice for one (`clearUrlEnabled`, `dnsBlockEnabled`,
  `contentBlockEnabled`, each null while it follows the umbrella), and
  LocalCDN is on regardless of its stored value. `WebViewModel.sitePosture`
  resolves them once, into the `SitePosture` every webview of the site is
  built from, the nested and popup ones included.
* When a static spoof location is set, the timezone is forced to
  "from picked location" so `Date` / `Intl` match the spoofed geo.
  The geolocation mode itself (`off` / `spoof` / `live`) is NOT
  touched by the umbrella — legitimate uses such as maps and
  ride-share need live GPS even under tracker protection, and the
  user is in control of which mode applies per site.
* A JS shim
  ([lib/services/anti_fingerprinting_shim.dart](../../../lib/services/anti_fingerprinting_shim.dart))
  is injected at `DOCUMENT_START` into every frame of the site,
  patching the surfaces enumerated below seeded by the per-site
  `siteId`. Per-site stability + cross-site uniqueness is delivered by
  a Mulberry32 PRNG keyed off an FNV-1a hash of the seed.

When false, a list blocker runs only where the site switched it on,
LocalCDN takes its stored value, the anti-fingerprinting shim is not
injected, any stored timezone is honoured, and per-site fingerprinting
protection is off.

---

## Requirements

### Requirement: ETP-001 - Umbrella per-site toggle

Each site SHALL have a `trackingProtectionEnabled` setting (default
true) controlling the umbrella.

#### Scenario: Default enabled

**Given** a new site is created
**Then** `trackingProtectionEnabled` defaults to `true`

#### Scenario: Setting persists

**Given** a site has Tracking Protection disabled
**When** the app is restarted
**Then** the setting remains disabled

#### Scenario: Backward compatibility on upgrade

**Given** a site stored under a previous app version (no
`trackingProtectionEnabled` key)
**When** the model is deserialised
**Then** `trackingProtectionEnabled` is `true`

---

### Requirement: ETP-002 - List blockers follow the umbrella, LocalCDN forced on

The umbrella SHALL turn ClearURLs, the DNS blocklist and the content blocker
on without holding them there. Each is a per-site choice stored as `bool?`
(`clearUrlEnabled`, `dnsBlockEnabled`, `contentBlockEnabled`): null, the
default, follows `trackingProtectionEnabled`, so a site under the umbrella runs
the blocker and a site without does not; a value the site sets SHALL win over
the umbrella either way. A list blocker's worst case is a page element that
does not load, which is also why a site needs to leave one: a site the DNS
blocklist breaks can switch it off and keep the rest of the umbrella. The rule
is `resolveFollowingTrackingProtection` in `site_overrides.dart`, the one
Lockdown Mode follows too (ETP-032), and the model and the Privacy screen both
read it.

The umbrella SHALL force LocalCDN on whenever `trackingProtectionEnabled` is
true, regardless of its stored per-site value, which survives underneath.

The three choices SHALL be saved under `clearUrls`, `dnsBlock` and
`contentBlock`, each only when the site set one, so a following site saves no
value. Earlier builds saved the switch itself under `clearUrlEnabled`,
`dnsBlockEnabled` and `contentBlockEnabled`, always, and ran it as `switch ||
umbrella`. A read SHALL still take the older key: an on switch on a site
without the umbrella is the site's own choice, and every other value reads as
following, which is how it ran. A site therefore runs as it did before the
upgrade, and one an earlier build saved at its defaults reads as a new site
does.

#### Scenario: A following site takes the umbrella's value

**Given** a site with no ClearURLs choice of its own
**When** its Tracking Protection is on
**Then** its posture has `blocking.clearUrls: true`
**And** the same holds for nested webviews opened by `launchUrl`
**When** its Tracking Protection is off
**Then** its posture has `blocking.clearUrls: false`

#### Scenario: The site's own choice wins either way

**Given** a site with Tracking Protection on and `dnsBlockEnabled: false`
**Then** its posture has `blocking.dns: false`
**And** ClearURLs and the content blocker still follow the umbrella
**Given** a site with Tracking Protection off and `contentBlockEnabled: true`
**Then** its posture has `blocking.contentBlock: true`

#### Scenario: Stored LocalCDN disabled, umbrella on

**Given** `localCdnEnabled` is false and `trackingProtectionEnabled` is
true
**When** the webview is constructed
**Then** the `WebViewConfig` passed to `WebViewFactory.createWebView`
has `localCdnEnabled: true`
**And** the same forcing applies to nested webviews opened by
`launchUrl`

#### Scenario: An earlier save runs as it did

**Given** a site an earlier build saved with `dnsBlockEnabled: false` and
`trackingProtectionEnabled: true`
**When** it is read
**Then** it follows the umbrella, and its posture has `blocking.dns: true`
**Given** one saved with `dnsBlockEnabled: true` and
`trackingProtectionEnabled: false`
**Then** `dnsBlockEnabled` is the site's own true

#### Scenario: Privacy UI lets the site leave a blocker

**Given** `trackingProtectionEnabled` is true on the site Privacy screen
(ETP-017) and the site follows it
**Then** the ClearURLs / DNS Blocklist / Content Blocker switches show on,
dimmed, and can be changed
**When** the user taps the DNS Blocklist row
**Then** the site stores `dnsBlockEnabled: false` and the switch shows off,
fully opaque
**And** the LocalCDN switch still shows `value: true` with `onChanged: null`

---

### Requirement: ETP-003 - Anti-fingerprinting shim injected

The system SHALL inject the JS shim from `lib/services/anti_fingerprinting_shim.dart` at `DOCUMENT_START` with `forMainFrameOnly: false` whenever `trackingProtectionEnabled` is true and the site has a `siteId`, so iframes are also covered.

The same shim SHALL additionally be installed into `Worker` / `SharedWorker`
global scopes per `worker-shim-propagation`, since a worker re-reading these
surfaces would otherwise bypass the shim entirely. The seeded values MUST be
identical in page and worker (WORK-002), and the window-only sections (`screen.*`,
the `matchMedia` wrapper, `plugins` / `mimeTypes` / `getBattery`) MUST NOT be
applied in worker scope (WORK-003).

The WebGL kill switch (`webgl_kill_switch_shim.dart`) SHALL ride the same
worker payload, so a worker cannot obtain through an `OffscreenCanvas` a
WebGL or WebGPU context the page reports absent. The Canvas 2D noise SHALL
cover `OffscreenCanvasRenderingContext2D.getImageData` and
`OffscreenCanvas.convertToBlob` in page and worker alike, so copying a
covered canvas into an `OffscreenCanvas` does not read it clean.

#### Scenario: Shim injected on construction

**Given** a webview is constructed for a site with the umbrella on
**Then** the `userScripts` list passed to `inapp.InAppWebView` contains
a `UserScript` with `groupName: 'anti_fingerprinting'`
**And** `injectionTime: AT_DOCUMENT_START`
**And** `forMainFrameOnly: false`

#### Scenario: Shim NOT injected when umbrella off

**Given** the umbrella is off
**When** the webview is constructed
**Then** no script with `groupName: 'anti_fingerprinting'` is injected

#### Scenario: Shim NOT injected without siteId

**Given** the umbrella is on but `config.siteId` is null
**Then** the shim is not injected (no seed available)

---

### Requirement: ETP-004 - Per-site stability and cross-site uniqueness

The shim's randomized values SHALL be deterministic per `siteId` so a non-incognito site sees the same fingerprint across launches, but distinct seeds SHALL produce distinct shim sources so two sites differ. When the site has `incognito` set, the seed SHALL additionally mix in the per-launch nonce defined by ETP-028, so the fingerprint is stable within a single app session but randomizes across cold restarts. The shim builder itself remains a pure function of its seed string — the seed-derivation rule lives in `computeAntiFingerprintingSeed` ([lib/services/anti_fingerprinting_shim.dart](../../../lib/services/anti_fingerprinting_shim.dart)).

#### Scenario: Same seed reproduces the same shim

**Given** `buildAntiFingerprintingShim('seed-A')` returns string `S1`
**When** the same builder is invoked again with the same seed
**Then** the result equals `S1`

#### Scenario: Different seeds produce different shim text

**Given** `buildAntiFingerprintingShim('seed-A')` returns `S1`
**And** `buildAntiFingerprintingShim('seed-B')` returns `S2`
**Then** `S1 != S2`
**And** both contain the literal seed string for the FNV-1a hash

#### Scenario: Non-incognito seed is the siteId verbatim

**Given** `computeAntiFingerprintingSeed(siteId: 's1', incognito: false, launchNonce: 'n1')`
**Then** the returned seed equals `'s1'`
**And** `computeAntiFingerprintingSeed(siteId: 's1', incognito: false, launchNonce: 'n2')` also equals `'s1'`
(non-incognito sites see the same fingerprint across launches regardless of nonce)

#### Scenario: Incognito seed mixes in the launch nonce

**Given** `computeAntiFingerprintingSeed(siteId: 's1', incognito: true, launchNonce: 'n1')` returns `seed1`
**And** `computeAntiFingerprintingSeed(siteId: 's1', incognito: true, launchNonce: 'n2')` returns `seed2`
**Then** `seed1 != seed2`
**And** `seed1 != 's1'`
**And** both seeds embed the siteId so two incognito sites under the same nonce remain distinct

#### Scenario: Incognito seed is stable within a launch

**Given** the launch nonce is `n1` for the lifetime of the process
**When** `computeAntiFingerprintingSeed(siteId: 's1', incognito: true, launchNonce: 'n1')` is called twice within that process
**Then** both calls return the same seed
(same fingerprint across iframe re-injections, tab switches, and nested webview opens within one session)

---

### Requirement: ETP-027 - The seed the page sees is a digest

`computeAntiFingerprintingSeed` names the record: `siteId`, the reset nonce
(ETP-022) and, under incognito, the launch nonce. The shim text is copied
into the worker payload (worker-shim-propagation), which page script can read
back through `URL.createObjectURL`, so the record MUST NOT be embedded as
it is. `buildAntiFingerprintingScriptSource` SHALL pass
`opaqueAntiFingerprintingSeed(seed)` (SHA-256 over a fixed prefix and the
seed) to `buildAntiFingerprintingShim`. Determinism (ETP-004), the reroll on
data clear (ETP-022) and the per-launch incognito reroll are unchanged, since
the digest is a function of the same input; what changes is that a page that
captures its own shim learns neither the `siteId` nor the launch nonce, so
two incognito sites in one launch cannot be joined and a site cannot
recognise a user across a data wipe. Gated by
`test/anti_fingerprinting_seed_opacity_test.dart`.

#### Scenario: A page captures its own shim

**Given** site "Acme" is incognito with `siteId = site-A` and a reset nonce
**When** page script overrides `URL.createObjectURL` and reads the worker payload
**Then** the payload contains a 64-hex-digit `SEED` and neither `site-A`, the reset nonce nor the launch nonce

---

### Requirement: ETP-005 - Canvas 2D fingerprinting

The shim SHALL noise every read of a 2D canvas (`getImageData` on
`CanvasRenderingContext2D` and `OffscreenCanvasRenderingContext2D`,
`HTMLCanvasElement.toDataURL` and `toBlob`, `OffscreenCanvas.convertToBlob`)
with one seeded function of each pixel's raw 3x3 block, so that no two ways
of reading the same pixels disagree: a pixel read through any rectangle, an
encode decoded and read again, a copy drawn onto another canvas and a read
put back all read as the first read did. Only an opaque pixel that differs
from at least three of its four neighbours SHALL change, and only in its
lowest red bit, so a solid fill, a straight edge and a one-pixel line read
back as drawn, and a partly transparent pixel keeps the values premultiplied
alpha allows. Pixels the page wrote with `putImageData` SHALL read back as
written while they stand. The shim SHALL NOT draw on the page's canvas, and
SHALL NOT give a context to a canvas that has none. A context or canvas from
another frame SHALL be read through that frame's own shim. The shim SHALL
decide whether a context belongs to the page's own frame by a check the page
cannot redirect: a captured `Object.prototype.isPrototypeOf`, never
`instanceof` (whose result a page sets through `Symbol.hasInstance`), so a page
that forges `instanceof` on the context constructor still reads noised pixels.

Not hidden: a page that writes a pattern with `putImageData`, copies it to
a second canvas and reads both sees the copy noised where the written one
is not.

#### Scenario: A pixel reads the same through any rectangle

**Given** the shim is loaded and a canvas holds text over a fill
**When** the page reads it whole, pixel by pixel, in strips, and as a copy
drawn onto another canvas
**Then** every read of a pixel returns the same bytes

#### Scenario: An encode leaves the canvas as drawn

**Given** the shim is loaded and a canvas holds text over a fill
**When** the page reads it, encodes it with `toDataURL`, and reads it again
**Then** both reads are equal
**And** the encode, decoded and drawn onto another canvas, reads as the first
read
**And** two encodes are equal

#### Scenario: A solid block, a line and a put read back as written

**Given** the shim is loaded
**When** the page fills a block, draws a one-pixel line, and puts a pattern
with `putImageData`
**Then** each reads back exactly as written

#### Scenario: The noise still moves a text canvas, alike on every load

**Given** a canvas of text read with and without the shim
**Then** the shimmed read differs from the engine's
**And** two loads under one seed read alike, and two seeds differ

#### Scenario: A canvas with no context is encoded as it is

**Given** a canvas no context was asked of
**When** the page encodes it
**Then** the original encode runs on it, and no context is made

#### Scenario: A page cannot escape the noise by forging instanceof

**Given** the shim is loaded and the page redefines `Symbol.hasInstance` on
`CanvasRenderingContext2D` to return false
**When** the page draws a text canvas and encodes it with `toDataURL`
**Then** the encode reads the same noised pixels an unmodified page reads

---

### Requirement: ETP-006 - WebGL fingerprinting

The shim SHALL patch `WebGLRenderingContext.prototype` and
`WebGL2RenderingContext.prototype` so:

* `getParameter(7936 | 7937 | 37445 | 37446)` returns the constant
  strings `'WebSpace'` / `'WebSpace WebGL'` (GL_VENDOR / GL_RENDERER /
  UNMASKED_VENDOR_WEBGL / UNMASKED_RENDERER_WEBGL).
* `getSupportedExtensions()` returns a constant minimal list:
  `['OES_texture_float', 'OES_element_index_uint', 'WEBGL_depth_texture']`.
* `readPixels(...)` into memory as `RGBA`/`UNSIGNED_BYTE` invokes the
  original, then applies the canvas noise of ETP-005 to the destination,
  so a pixel reads the same through any rectangle; a read into a bound
  buffer or in another format is the engine's own.
* `getShaderPrecisionFormat(...)` returns a generic desktop GPU's precision
  ranges for every precision type — float `rangeMin/rangeMax/precision`
  `127/127/23`, int `31/30/0` — so the per-GPU ranges (which a real device
  reports lower for `mediump`/`lowp`) reveal nothing about the real GPU. The
  result keeps the `WebGLShaderPrecisionFormat` type so a page that checks it
  is not tipped off.

#### Scenario: getShaderPrecisionFormat normalizes precision ranges

**Given** the underlying GPU reports reduced `mediump`/`lowp` ranges
**When** `gl.getShaderPrecisionFormat(shaderType, precisionType)` is called
**Then** every float precision returns `rangeMin=127, rangeMax=127, precision=23`
**And** every int precision returns `rangeMin=31, rangeMax=30, precision=0`
**And** the result is a `WebGLShaderPrecisionFormat`

#### Scenario: getParameter masks vendor / renderer

**Given** the shim is loaded
**Then** `gl.getParameter(37445)` returns `'WebSpace'`
**And** `gl.getParameter(37446)` returns `'WebSpace WebGL'`
**And** `gl.getParameter(7936)` returns `'WebSpace'`
**And** `gl.getParameter(7937)` returns `'WebSpace WebGL'`

#### Scenario: getSupportedExtensions masks vendor extensions

**Given** the underlying `getSupportedExtensions` returns
`['OES_texture_float', 'WEBGL_VENDOR_LEAK_X']`
**When** the wrapped method is called
**Then** the returned list is exactly the constant minimal list
**And** `WEBGL_VENDOR_LEAK_X` is not present

#### Scenario: getParameter falls through for non-vendor params

**Given** `gl.getParameter(1)` is called (any pname not in
{7936, 7937, 37445, 37446})
**Then** the original `getParameter(1)` is invoked

---

### Requirement: ETP-007 - Audio fingerprinting

The shim SHALL patch `AudioBuffer.prototype` and `AnalyserNode.prototype`
so audio samples returned to JS are perturbed by inaudibly-small seeded
noise (waveform 1e-7 magnitude, dB-scale frequency 1e-4 magnitude).

#### Scenario: getChannelData applies noise

**Given** an `AudioBuffer` whose underlying channel data is uniformly
0.5
**When** `getChannelData(0)` is called via the wrapped method
**Then** the returned `Float32Array` contains values ≈0.5 but NOT
exactly 0.5
**And** the maximum deviation is below 1e-6

#### Scenario: getFloatFrequencyData applies dB noise

**Given** an `AnalyserNode` whose underlying frequency data is
uniformly -100 dB
**When** `getFloatFrequencyData(arr)` is called
**Then** `arr` contains values ≈-100 but NOT exactly -100
**And** the maximum deviation is below 1e-3

---

### Requirement: ETP-008 - Text-metrics jitter

The shim SHALL patch `CanvasRenderingContext2D.prototype.measureText`
and `OffscreenCanvasRenderingContext2D.prototype.measureText` so every
numeric `TextMetrics` field is multiplied by a seeded `1 ± 0.0001`
factor (±0.01% multiplicative jitter). The wrapper SHALL preserve the
shape (every original key copied; non-numeric values pass through).

#### Scenario: measureText returns jittered width

**Given** the underlying `measureText('hello')` returns `width: 42`
**When** the wrapped method is called
**Then** the returned width is in the open interval (41.9958, 42.0042)
**And** is not exactly 42

#### Scenario: jitter is deterministic per (seed, text)

**Given** the same seed is used in two domain reloads
**Then** `measureText('hello').width` is identical across reloads

#### Scenario: jitter differs per seed

**Given** seeds `A` and `B` are different
**Then** `measureText('hello').width` differs between the two seeds

---

### Requirement: ETP-009 - Font enumeration restriction

The shim SHALL patch `document.fonts.check` to answer `true` only for
families in a small allowlist of platform-common fonts (`serif`,
`sans-serif`, `monospace`, `cursive`, `fantasy`, `system-ui`, `arial`,
`helvetica`, `times`, `times new roman`, `courier`, `courier new`,
`verdana`, `georgia`, `tahoma`, `trebuchet ms`, `impact`). All other
families SHALL read as not-installed even if they actually are.

#### Scenario: Common font reads as installed

**Given** the shim is loaded
**When** `document.fonts.check('12px Arial')` is called
**Then** the result is `true`

#### Scenario: Uncommon font reads as not-installed

**Given** the shim is loaded
**When** `document.fonts.check('12px UnobtainableFont')` is called
**Then** the result is `false`

---

### Requirement: ETP-010 - Screen / hardware overrides

The shim SHALL define each getter where the engine itself exposes the
property, so the override keeps the engine's own descriptor shape and no
own-property leak self-incriminates: on `Screen.prototype` and
`Navigator.prototype` for `screen.*` and `navigator.*`, and on the window
object itself for the window-placement globals, which Chromium and WebKit
expose as own, enumerable, configurable accessors of the window (not on
`Window.prototype`). So:

* `screen.width = 1920`, `screen.height = 1080`
* `screen.availWidth = 1920`, `screen.availHeight = 1040`
* `screen.availLeft = 0`, `screen.availTop = 0`, so the available area sits at
  the origin and implies no second monitor to the left of or above this one
* `window.screenX = 0`, `window.screenY = 0`, and the `screenLeft` / `screenTop`
  aliases = 0, so window placement — and the monitor layout it would imply —
  leaks nothing
* `window.outerWidth` / `window.outerHeight` mirror `window.innerWidth` /
  `window.innerHeight`, so the chrome around the content (toolbar height, a
  docked devtools pane) is not reported
* `window.devicePixelRatio = 1`, so the display's pixel density — a strong bit
  that separates a 1x laptop from a 2x / 2.625x / 3x phone or HiDPI monitor —
  reports the same normalized value for every site
* `screen.colorDepth = 24`, `screen.pixelDepth = 24`
* `navigator.hardwareConcurrency` ∈ [4, 8] derived from the seed
* `navigator.deviceMemory` ∈ {4, 8} derived from the seed
* `navigator.maxTouchPoints` = 0, so the digitizer count agrees with the
  pinned desktop screen size. The `desktop-mode` shim already covers
  desktop UAs; this is the mobile-UA case, which it does not reach. The
  `matchMedia` wrapper (below) answers `pointer` / `any-pointer` as `fine`
  and `hover` / `any-hover` as `hover` to match, so a CSS input probe
  (`(pointer: coarse)`, `(hover: none)`) cannot reveal the real touch device
  or contradict `maxTouchPoints`.
* `navigator.plugins` and `navigator.mimeTypes` are empty
  PluginArray-shaped objects (with `length`, `item`, `namedItem`, and
  for plugins `refresh`).

Each SHALL be corrected only where the engine already exposes it, and the
shim SHALL NOT introduce one the engine lacks. `navigator.deviceMemory` and
`navigator.getBattery` (ETP-011) are Chromium-only and secure-context-gated:
absent from every WebKit build, so from iOS, macOS and Linux WPE, and absent
from Chromium itself on a plain-http page. Defining them regardless is
answered by `'deviceMemory' in navigator` in one expression with no
measurement — the same self-incrimination as the own-property leak below,
and the rule worker scope already follows for `plugins` / `mimeTypes`
(WORK-003).

Not hidden: Chromium sends the device's own memory in the `Device-Memory`
and `Sec-CH-Device-Memory` client hints to a site that asks for them
(`Accept-CH`), so there the spoofed `navigator.deviceMemory` disagrees with
a header. The spoof stays: it hides the value from every site that does not
ask, and nothing the shim can reach rewrites the header.

The shim SHALL ALSO normalize `performance.memory`, where the engine exposes
it, to a generic desktop JS heap: `jsHeapSizeLimit` = 2172649472, with
`totalJSHeapSize` and `usedJSHeapSize` the 10 MB-quantized fresh-page snapshot
Chromium already reports (`used <= total <= limit`). The heap-size limit
buckets by the device's RAM, a device-class signal, so it is pinned like
`deviceMemory`. `performance.memory` is window-only (not exposed to workers)
and Chromium-only (absent from every WebKit build), so it is corrected only
where it exists — introducing it elsewhere is the same `'memory' in
performance` self-incrimination. The override SHALL keep the engine's observed
shape: a getter on `Performance.prototype` that returns a FRESH object per
read, whose three fields are getters on that object's prototype (not own
properties), so a page cannot tell the shimmed object from the engine's by
identity or by shape.

The shim SHALL ALSO normalize `navigator.storage.estimate()`'s `quota`, where
the engine exposes it, to a fixed generic-desktop budget (10 GiB), never below
the real `usage`. The quota reflects the device's free disk — a storage-class
signal — whereas `usage` and `usageDetails` are the calling origin's own stored
bytes, not a device signal, so they pass through unchanged and a site that
reads back its own usage still works. `StorageManager` is exposed to secure
workers as well as the page, so this override SHALL run in worker scope too
(WORK-003): the page and its workers MUST report the same quota, or the
disagreement is itself a fingerprint. Residual: a device whose real disk budget
is below 10 GiB may hit `QuotaExceededError` before the reported quota, the
accepted cost of hiding the real budget under Tracking Protection.

The shim SHALL ALSO wrap `window.matchMedia` so every `device-width`,
`device-height` and `device-aspect-ratio` feature in a query resolves
against the SAME dimensions `screen.*` reports — the pinned
`SCREEN_W`/`SCREEN_H` (1920x1080) normally, or the live `window.inner*` in
letterbox mode (ETP-020) — whatever surrounds the feature: a media type,
`not`, `and`, a comma list, the colon or the range syntax, and any absolute
length unit. A single feature is answered by the shim; in a compound query
each device feature is replaced by a standard feature that is always true
or always false and the rewritten string is handed to the engine, so the
query's boolean structure stays the engine's to evaluate. Without this, a
fingerprinter binary-searching `(max-device-width: Npx)`, or
`(max-device-width: Npx) and (min-width: 0px)` once the single-feature
form is covered, recovers the real screen size and contradicts
`screen.width` (CreepJS's "CSS Media Queries" leak).

The SAME wrapper SHALL resolve every pixel-density feature against the pinned
`window.devicePixelRatio` so the density cannot be recovered through CSS after
the property is pinned: the standard `resolution` feature (`min-`/`max-`/plain
and the range syntax, in `dppx`/`x`, `dpi` = density × 96, or `dpcm`) and the
`-webkit-[min-|max-]device-pixel-ratio` feature. The bare `device-pixel-ratio`
feature without the `-webkit-` prefix is not a real media feature in any engine
and SHALL be declined (so it delegates) rather than answered with an invented
value. Without this, a `(min-resolution: Ndppx)` or
`(-webkit-min-device-pixel-ratio: N)` binary search recovers the real density
and contradicts the pinned `devicePixelRatio` (the same CSS-media-query leak
class). Non-device queries fall through to the real implementation, and the
wrapper stringifies as `[native code]`.

The SAME wrapper SHALL ALSO answer the display-class features for a generic
24-bit sRGB desktop display, so a CSS probe cannot read the panel's colour
volume, monochrome depth or refresh class: `color-gamut` matches `srgb` only
(never `p3` or `rec2020`, so a wide-gamut panel never betrays itself, and the
answer agrees with the pinned `screen.colorDepth = 24`); `monochrome` reports
depth 0 (a colour screen), so the boolean `(monochrome)` is false and
`(min-monochrome: 1)` is false; `update` matches `fast`. Each is answered in
single and compound form by the same rewrite the device features use, so a
`(color-gamut: p3)` or `(update: slow)` probe, alone or `and`-joined, cannot
recover the real display.

Residual: a stylesheet `@media (max-device-width: Npx)` block is evaluated
by the engine's CSS cascade, which the shim does not reach, so a page that
measures a probe element's computed style under such a block still learns
the real screen size. Closing that needs the engine's own media
environment, not a JS wrapper.

#### Scenario: screen dimensions pinned

**Given** the shim is loaded under jsdom
**Then** `window.screen.width === 1920` and `window.screen.height === 1080`

#### Scenario: device-dimension media queries agree with screen.*

**Given** the shim is loaded (non-letterbox)
**Then** `matchMedia('(max-device-width: 1920px)').matches` is `true`
**And** `matchMedia('(max-device-width: 1919px)').matches` is `false`
**And** `matchMedia('(device-height: 1080px)').matches` is `true`

#### Scenario: compound and range device queries agree too

**Given** the shim is loaded (non-letterbox)
**Then** `matchMedia('(max-device-width: 1919px) and (min-width: 0px)').matches` is `false`
**And** `matchMedia('(1000px <= device-width <= 2000px)').matches` is `true`
**And** `matchMedia('(device-aspect-ratio: 16/9)').matches` is `true`
**And** the string the engine receives names no `device-` feature
**And** a non-device query such as `(min-width: 100px)` is delegated to the
real `matchMedia`

#### Scenario: devicePixelRatio pinned and its media queries agree

**Given** the shim is loaded on an engine whose real `devicePixelRatio` is 2
**Then** `window.devicePixelRatio === 1`
**And** its descriptor on the window is an own, enumerable, configurable
accessor whose getter stringifies as `[native code]`, not an own data property
**And** `matchMedia('(min-resolution: 2dppx)').matches` is `false`
**And** `matchMedia('(min-resolution: 192dpi)').matches` is `false`
**And** `matchMedia('(-webkit-min-device-pixel-ratio: 2)').matches` is `false`
**And** `matchMedia('(max-resolution: 1dppx)').matches` is `true`
**And** a bare `(min-device-pixel-ratio: 2)` query (no `-webkit-` prefix) is
delegated to the real `matchMedia`

#### Scenario: pointer/hover media queries match the no-touch desktop posture

**Given** the shim is loaded on an engine emulating a touch device
(`pointer: coarse`, `hover: none`)
**Then** `matchMedia('(pointer: fine)').matches` is `true`
**And** `matchMedia('(pointer: coarse)').matches` is `false`
**And** `matchMedia('(hover: hover)').matches` is `true`
**And** `matchMedia('(hover: none)').matches` is `false`

#### Scenario: display-class media queries answer for a generic sRGB display

**Given** the shim is loaded
**Then** `matchMedia('(color-gamut: srgb)').matches` is `true`
**And** `matchMedia('(color-gamut: p3)').matches` is `false`
**And** `matchMedia('(monochrome)').matches` is `false`
**And** `matchMedia('(update: fast)').matches` is `true`
**And** `matchMedia('(update: slow)').matches` is `false`
**And** a compound `(color-gamut: p3) and (min-width: 0px)` query names no
`color-gamut` feature in the string the engine receives
**And** `matchMedia('(any-pointer: fine)').matches` is `true`
**And** the boolean forms `(pointer)` and `(hover)` match

#### Scenario: Overrides do NOT leak as own-properties

**Given** the shim is loaded
**Then** `Object.getOwnPropertyNames(navigator)` does NOT contain any
of `hardwareConcurrency`, `deviceMemory`, `plugins`, `mimeTypes`,
`getBattery`
**And** `Object.getOwnPropertyNames(screen)` does NOT contain `width`,
`height`, `colorDepth`, or `pixelDepth`

#### Scenario: Absent properties are NOT introduced

**Given** the shim is loaded in a context whose engine exposes neither
`navigator.deviceMemory` nor `navigator.getBattery` (any WebKit build, or
Chromium on an insecure origin)
**Then** `'deviceMemory' in navigator` is `false`
**And** `'getBattery' in navigator` is `false`
**And** the set of keys reachable on `navigator`, own and inherited, is the
same as without the injection

#### Scenario: Present properties are still corrected

**Given** the shim is loaded on Chromium over a secure origin
**Then** `navigator.deviceMemory` ∈ {4, 8}
**And** `await navigator.getBattery()` reports the ETP-011 fixed values

#### Scenario: performance.memory reports a generic desktop heap

**Given** the shim is loaded on an engine that exposes `performance.memory`
with a device-specific heap limit
**Then** `performance.memory.jsHeapSizeLimit === 2172649472`
**And** `performance.memory.totalJSHeapSize === 10000000`
**And** `performance.memory.usedJSHeapSize === 10000000`
**And** `performance.memory !== performance.memory` (a fresh object per read)
**And** `Object.keys(performance.memory)` is empty (the fields are inherited
getters, not own properties)

#### Scenario: performance.memory is NOT introduced where absent

**Given** the shim is loaded in a context whose engine exposes no
`performance.memory` (any WebKit build, or a worker)
**Then** `'memory' in performance` is `false`

#### Scenario: storage.estimate quota is pinned, usage passes through

**Given** the shim is loaded on an engine that exposes
`navigator.storage.estimate` reporting a device-specific quota and a non-zero
usage
**Then** `(await navigator.storage.estimate()).quota === 10737418240`
**And** `(await navigator.storage.estimate()).usage` is the engine's own value
**And** the reported quota is never below the reported usage

#### Scenario: storage.estimate quota agrees in a worker

**Given** the shim is loaded in both the page and a worker whose engine exposes
`StorageManager`
**Then** the worker's `(await navigator.storage.estimate()).quota` equals the
page's, so the two scopes do not disagree

---

### Requirement: ETP-020 - Letterbox window sizing

Sites with `letterboxEnabled` SHALL render the WebView in a centered box
sized to the available area snapped DOWN to a grid (Tor-style
letterboxing), with the leftover area drawn as a margin, so the real
viewport (`window.inner*`) is bucketed and many device sizes collapse onto
the same value. The grid starts at 200x100 logical pixels and is refined
per axis (halving the step) until the trimmed margin is at most
`kLetterboxMaxMarginFraction` (1/8) of that axis, so a phone-width viewport
keeps a thin margin instead of collapsing to a 200px sliver (a flat
200-grid floors 390 -> 200, trimming ~half). A maximised desktop window
still snaps to the 200x100 grid (1366 -> 1200, 768 -> 700). The sizing is
pure Flutter (`computeLetterboxTarget` +
a `LayoutBuilder`/`SizedBox` wrapper around the cached `InAppWebView`); a
layout change (rotation) re-snaps the box without rebuilding the WebView
(no page reload). Because the box is real, the shim SHALL NOT fake
`window.inner*`; instead, in letterbox mode it SHALL make `screen.width`,
`screen.height`, `screen.availWidth`, and `screen.availHeight` mirror the
live `window.inner*` so screen and window agree (rather than the fixed
1920x1080 of ETP-010). Letterboxing is gated on `trackingProtectionEnabled`
(the shim is) and propagates to nested webviews via `launchUrl`.

The snap is a step function, so a transient sub-grid change in the available
area moves the box a whole grid step. Android's blank-surface repaint nudge
(`PAUSE-015`, BUG-001) is exactly such a change: it toggles a one-pixel body
inset several times a second, and fed into the snap raw it makes the bars
appear and disappear on every toggle. The host SHALL therefore publish the
inset it is applying (`SurfaceNudgeScope`) and `computeLetterboxTarget` SHALL
snap against the extent with that inset backed out, then take the inset off the
resulting box. The margin is then invariant under the nudge while the webview
still changes size, so the platform view recomposites. The same holds for a
`spoofWindowWidth`/`spoofWindowHeight` box (ETP-021), which would otherwise
absorb the inset whole and leave the nudge with nothing to resize.

#### Scenario: Available area snaps down to the grid

**Given** an available area of 1366 x 768
**When** `computeLetterboxTarget` runs with the default 200x100 grid
**Then** the box is 1200 x 700
**And** two nearby phone widths (e.g. 405 and 414) collapse onto the same
400px box

#### Scenario: Margin stays a thin strip on every screen size

**Given** any available area across the phone-to-desktop range (e.g. 320,
375, 390, 414, 768, 1366, 1920 wide)
**When** `computeLetterboxTarget` runs with the default grid
**Then** the box never exceeds the available area
**And** the trimmed margin on each axis is at most 1/8 of that axis (a
390-wide phone yields a ~350px box, not 200)

#### Scenario: The repaint nudge moves the box, not the bars

**Given** a letterboxed site on Android with an available height of 800
**When** the surface-repaint nudge applies its one-pixel body inset
**Then** `computeLetterboxTarget` is called with `availableHeight: 799` and
`transientInsetHeight: 1` and returns a box one pixel shorter than the
un-nudged box
**And** the margin on that axis is unchanged, so the bars do not move (raw, the
799 would snap to 750 and flash a 49px bar in and out)
**And** a fixed box (ETP-021) shrinks by the same pixel, so the platform view
still resizes

#### Scenario: screen.* mirrors the letterboxed viewport

**Given** the shim is loaded with `letterbox: true`
**Then** `screen.width === window.innerWidth` and
`screen.height === window.innerHeight`
**And** changing `window.innerWidth` (a re-snap) is reflected by
`screen.width`

#### Scenario: Non-letterbox keeps the fixed screen and real window

**Given** the shim is loaded with `letterbox: false`
**Then** `screen.width === 1920` / `screen.height === 1080` (ETP-010)
**And** `window.inner*` is left at its real value

---

### Requirement: ETP-021 - User-set letterbox box size

`WebViewModel` SHALL carry per-site `letterboxEnabled` (default false,
omitted from `toJson` when false) and `spoofWindowWidth` /
`spoofWindowHeight` integers (default null, omitted when null). When
letterboxing is on and both dimensions are set and positive, the box SHALL
be exactly that size, capped to the available area so it never overflows
the screen; otherwise it snaps to the grid (ETP-020). All three fields
SHALL flow into `WebViewConfig` and propagate to nested webviews opened via
`launchUrl`.

#### Scenario: Fixed box size used when it fits

**Given** available 1920x1080 with `spoofWindowWidth: 1024`,
`spoofWindowHeight: 768`
**Then** `computeLetterboxTarget` returns 1024 x 768

#### Scenario: Fixed box capped to the available area

**Given** available 400x800 with `spoofWindowWidth: 1920`,
`spoofWindowHeight: 1080`
**Then** the box is 400 x 800

#### Scenario: Fields round-trip and omit at default

**Given** a site with `letterboxEnabled: false` and null box dimensions
**Then** `toJson` omits `letterboxEnabled`, `spoofWindowWidth`, and
`spoofWindowHeight`
**And** a site with the fields set survives a `toJson` / `fromJson`
round-trip

#### Scenario: Settings UI gates the box size on letterboxing

**Given** the per-site Settings screen
**Then** a "Letterbox window" switch is shown under Tracking Protection,
enabled only when `trackingProtectionEnabled` is on
**And** the box width/height fields are enabled only when both Tracking
Protection and Letterbox are on

---

### Requirement: ETP-022 - Fingerprint reroll on data clear

`WebViewModel` SHALL carry a per-site `fingerprintResetNonce` (default
null, omitted from `toJson` when null) that is mixed into the
anti-fingerprinting seed. `computeAntiFingerprintingSeed` SHALL fold a
non-empty nonce in as `siteId:resetNonce` (and
`siteId:resetNonce:launchNonce` for incognito), leaving the seed equal to
the bare `siteId` when the nonce is null/empty so sites stored before this
field existed keep their fingerprint until reset. Clearing a site's data
SHALL regenerate the nonce (`WebViewModel.rerollFingerprint`) so the
rebuilt webview's entire fingerprint — canvas, WebGL, audio, window size
(ETP-020/021), hardware, etc. — rerolls and the site cannot re-identify
the user across the wipe. The nonce SHALL propagate to nested webviews via
`launchUrl`.

#### Scenario: Seed unchanged when no reset has happened

**Given** a site with `fingerprintResetNonce` null
**Then** `computeAntiFingerprintingSeed` returns the bare `siteId`
(non-incognito) or `siteId:launchNonce` (incognito)

#### Scenario: Reset nonce folds into the seed

**Given** `resetNonce` is `"r1"`
**Then** the non-incognito seed is `siteId:r1`
**And** the incognito seed is `siteId:r1:launchNonce`

Clearing a site's data SHALL additionally remove what a container wipe or
a cookie delete does not reach and the site's next activation replays:

- in **both** engine modes, outside every `SiteDataClearEngine` plan
  branch, the saved `controller.saveState()` bytes of every tab
  (`WebViewStateStorage.removeStatesForSite`), plus any capture still
  pending on the `NavStateCaptureDebouncer`;
- under the shared jar, the engine's HTTP cache (`clearEngineCache`), which
  no container scopes there and which a cache-first load serves.

The saved state restores the pre-clear URL. A page that ran
`history.pushState(null, '', '/?uid=ABC')` before the clear is reloaded at
that URL afterwards and reads its own identifier back, which defeats the
reroll this requirement exists to guarantee. The delete-site and
archive-close paths already removed it; the clear path had drifted.

#### Scenario: Clearing site data rerolls the fingerprint

**Given** a site whose data is cleared
**When** `rerollFingerprint` runs
**Then** `fingerprintResetNonce` becomes a fresh non-empty value
**And** the regenerated anti-fingerprinting seed differs from the
pre-clear seed
**And** the new value round-trips through `toJson` / `fromJson`

#### Scenario: Clearing site data leaves nothing restorable

**Given** a site that pushed `/?uid=ABC` into its own history and whose
navigation state is on disk
**When** the user taps "Clear Site Data"
**Then** the pending debounced capture is cancelled
**And** `removeStatesForSite(siteId)` runs
**And** under the shared jar the engine's HTTP cache is cleared
**And** the rebuilt webview loads `initUrl`, not `/?uid=ABC`
**And** this holds whether the container engine or the legacy engine is live

---

### Requirement: ETP-011 - Battery and speech-synthesis

Where the engine exposes it (ETP-010), the shim SHALL correct
`navigator.getBattery()` to resolve a Promise of fixed values
(`charging: true`, `chargingTime: 0`, `dischargingTime: Infinity`,
`level: 1`) and shall override `SpeechSynthesis.prototype.getVoices` to
return an empty array.

#### Scenario: getBattery returns fixed values

**Given** the shim is loaded on an engine that exposes `navigator.getBattery`
**When** `await navigator.getBattery()` is awaited
**Then** the result has `charging === true`, `level === 1`,
`dischargingTime === Infinity`

#### Scenario: speechSynthesis voice list is empty

**Given** the shim is loaded
**When** `(new SpeechSynthesis()).getVoices()` is called
**Then** the result is `[]`

---

### Requirement: ETP-026 - Network information

`navigator.connection` describes the user's link. `effectiveType`, `rtt`,
`downlink` and `saveData` are readable with no permission and change as the
user moves between networks, which together make a coarse location and
mobility signal. The shim SHALL correct them to fixed values
(`effectiveType` `'4g'`, `rtt` 50, `downlink` 10, `saveData` false) under
ETP-010's presence rule, so nothing the engine lacks is introduced:
`type` and `downlinkMax` are absent on desktop Chromium and MUST NOT
appear there.

The `connection` object itself SHALL be left in place. Removing a property
a real WebView exposes is a tell in its own right. `NetworkInformation` is
exposed to workers, so this section is not window-only and page and worker
MUST report the same values (WORK-002).

With the values fixed there is nothing truthful left to announce: a `change`
listener that wakes and reads back the same constants is a contradiction no
real device produces, and the event's timing alone tracks the user moving
between networks. The shim SHALL therefore not deliver `change` on the
connection object.

Assigning `onchange` SHALL nonetheless read back the assigned value, and
`null` for a non-function, exactly as it does natively. A handler slot that
answers `null` after an assignment is a one-expression tell of the same kind
this requirement exists to close. The value is held off the engine, so it is
never registered and cannot fire.

#### Scenario: link values are the fixed ones

**Given** the shim is loaded on an engine exposing `navigator.connection`
**Then** `navigator.connection.effectiveType` is `'4g'`
**And** `navigator.connection.rtt` is `50`
**And** `navigator.connection.downlink` is `10`
**And** `navigator.connection.saveData` is `false`

#### Scenario: absent NetworkInformation fields are NOT introduced

**Given** the shim is loaded on desktop Chromium, where `NetworkInformation`
has no `type` and no `downlinkMax`
**Then** `'type' in navigator.connection` is `false`
**And** `'downlinkMax' in navigator.connection` is `false`
**And** the set of keys reachable on `navigator.connection` is the same as
without the injection

#### Scenario: change is not delivered

**Given** the shim is loaded
**When** a `change` listener is registered on `navigator.connection`
**Then** it is not registered with the engine

#### Scenario: onchange round-trips but never fires

**Given** the shim is loaded
**When** `navigator.connection.onchange` is assigned a function
**Then** reading `navigator.connection.onchange` returns that function
**And** assigning a non-function reads back as `null`
**And** the handler is never registered with the engine

---

### Requirement: ETP-012 - Timing quantization

The shim SHALL round every high-resolution clock a page or worker reads
directly to a 5 ms step whose rounding point is drawn per step from the
site's seed: `performance.now()`, `Date.now()`, `Event.prototype.timeStamp`,
the timestamp a `requestAnimationFrame` callback receives, and
`performance.timeOrigin`. Before a step's rounding point a clock reads the
step's start; from it on, the next step's start. Each clock therefore reads
a multiple of 5 and never runs backwards, and a script that waits for a tick
cannot tell where in real time the tick fell. `performance.now()`, event
timestamps and frame timestamps are one clock, so an event never reads later
than a `performance.now()` taken after it.

A coarser step costs pages that yield to input on elapsed time (React's
scheduler yields after 5 ms): under the 100 ms floor this replaced, such a
renderer held the main thread 37 ms per slice on average instead of 5, while
`event.timeStamp`, which the floor left unrounded, gave any script 0.25 ms
anyway. `test/browser/perf/clock_precision_bench.js` measures both sides for
each candidate.

#### Scenario: performance.now reads whole steps and never runs backwards

**Given** the shim is loaded
**When** `performance.now()` is read repeatedly
**Then** every value is a multiple of 5
**And** no value is lower than the one before it

#### Scenario: Date.now reads whole steps

**Given** the shim is loaded
**When** `Date.now()` is called
**Then** the returned value is a multiple of 5

#### Scenario: an event's timestamp is on the same clock

**Given** the shim is loaded
**When** an event is dispatched and `performance.now()` is read after it
**Then** the event's `timeStamp` is a multiple of 5
**And** it is not greater than that `performance.now()`

#### Scenario: where a step rounds up is drawn from the seed

**Given** two pages of one site, and a page of another site
**When** each reads the clock as real time crosses the same steps
**Then** within one site the rounding point is the same at each step and
differs from step to step
**And** the other site's rounding points differ from the first site's

#### Scenario: a worker reads the page's clock

**Given** a page and a worker it starts, both under the shim
**When** both read `Date.now()` at the same real time
**Then** both read the same multiple of 5

---

### Requirement: ETP-013 - ClientRects sub-pixel jitter

The shim SHALL patch `Element.prototype.getBoundingClientRect` and
`Range.prototype.getBoundingClientRect` so the returned rect's `x` /
`y` / `left` / `top` / `right` / `bottom` carry a seeded ±0.001 px
jitter. `width` and `height` are unchanged. The result SHALL include a
`toJSON()` method so `JSON.stringify` of the rect remains stable.

#### Scenario: bounding rect carries sub-pixel jitter

**Given** the shim is loaded and an element with raw rect
`{x:0, y:0, w:100, h:50}`
**When** `el.getBoundingClientRect()` is called
**Then** the returned `r.x` is in the open interval (-0.001, 0.001)
**And** `r.x !== 0`

#### Scenario: jitter is deterministic per (seed, element identity)

**Given** the shim is loaded
**When** `el.getBoundingClientRect()` is called twice on the same
element
**Then** both calls return the same `x` / `y`

---

### Requirement: ETP-014 - Function.prototype.toString hardening

Every wrapper installed by the shim SHALL be recorded into the
`__wsFnStubs` WeakMap (`lib/js/_native_fn.js`, the one part every shim that
wraps a function includes) so `Function.prototype.toString.call(fn)`
returns the `[native code]` stub instead of the wrapper's source. The
patched `Function.prototype.toString` itself SHALL stringify as
`[native code]` so a fingerprinter probing toString-of-toString cannot
detect the patch. A same-origin frame SHALL share its parent's map, so one
realm's `toString` answers for another realm's wrappers too (BUG-009
attempt 8).

#### Scenario: wrapped method stringifies as native

**Given** the shim is loaded
**When** `Function.prototype.toString.call(canvas.getContext)` is called
**Then** the result matches `/\[native code\]/`

#### Scenario: patched toString itself stringifies as native

**Given** the shim is loaded
**When** `Function.prototype.toString.call(Function.prototype.toString)`
is called
**Then** the result matches `/\[native code\]/`

#### Scenario: one realm stringifies another realm's wrapper as native

**Given** the shim is loaded in a page and in a same-origin iframe
**When** the page calls its own `Function.prototype.toString` on a wrapper
from the iframe, or the iframe calls its own on a wrapper from the page
**Then** the result matches `/\[native code\]/`, not the wrapper's source

---

### Requirement: ETP-025 - Wrapper prototypes do not leak the native constructor

Any shim that wraps a constructor and takes the native prototype object
(`Wrapped.prototype = Native.prototype`) SHALL re-point that object's own
`constructor` property at the wrapper:

```js
try {
  Object.defineProperty(Wrapped.prototype, 'constructor',
    { value: Wrapped, writable: true, configurable: true });
} catch (e) {}
```

Without it the native constructor stays reachable as
`Wrapped.prototype.constructor` and the whole wrapper is one expression away
from being bypassed — the same class of escape as an un-stubbed
`Function.prototype.toString` (ETP-014), and the same class as a realm the
shims never reach (BUG-009). The re-point also keeps `instance.constructor`
consistent with the global the page can see, which a mismatch would otherwise
expose as a tell.

The `defineProperty` SHALL be individually guarded so a non-configurable
prototype degrades to "this one wrapper is bypassable" rather than throwing out
of the shim payload, where an uncaught error silences every shim after it.

#### Scenario: The native constructor is not reachable through the wrapper

**Given** any shim-wrapped constructor `C` (`RTCPeerConnection`,
`Intl.DateTimeFormat`, `Worker`, `SharedWorker`, …)
**When** a page evaluates `C.prototype.constructor`
**Then** it is the wrapper, identical to the global `C`
**And** constructing through it applies the same per-site policy

---

### Requirement: ETP-015 - Re-entrance guard

The shim SHALL short-circuit on second injection via a window-scoped
guard `__ws_anti_fp_shim__`, because Android System WebView and
WKWebView both re-run `initialUserScripts` on every frame. Without the
guard, every wrapper would wrap its previous wrapping and amplify the
seeded noise per frame.

#### Scenario: Second injection is a no-op

**Given** the shim is loaded once
**And** `measureText('x').width === w0`
**When** the shim is loaded a second time in the same window
**Then** `measureText('x').width === w0` (unchanged)

---

### Requirement: ETP-018 - Geolocation and timezone forcing

When `trackingProtectionEnabled` is true the umbrella SHALL, if a
static spoof location is set (`spoofLatitude` and `spoofLongitude`
both non-null), force the effective timezone to "from picked location"
so spoofed `Date` / `Intl.DateTimeFormat` values match the spoofed
geo. The forcing is applied where the zone is resolved
(`derivesTimezoneFromLocation`, at settings save and on startup for a site
saved before that), which stores the zone the coordinates fall in as
`spoofTimezone`; every webview of the site, root, nested and popup, applies
that stored zone through its `SitePosture` and none re-derives it. With no
spoof location set the umbrella SHALL leave the timezone untouched.
The umbrella SHALL NOT modify `locationMode`: `off` / `spoof` / `live`
flow into the posture verbatim because legitimate use cases (maps,
navigation, weather) need real GPS even under tracker-blocking, and
the geolocation mode is the user's per-site choice. The stored
`spoofTimezoneFromLocation` choice is not modified.

#### Scenario: Live location is independent of the umbrella

**Given** a site with `locationMode: LocationMode.live` and
`trackingProtectionEnabled: true`
**When** the webview is constructed
**Then** the `WebViewConfig` has `locationMode: LocationMode.live`
**And** the same passthrough applies to nested webviews

#### Scenario: Static spoof coords force from-location timezone

**Given** a site with `spoofLatitude: 48.8`, `spoofLongitude: 2.3`,
`spoofTimezone: 'America/New_York'`, `spoofTimezoneFromLocation: false`,
and `trackingProtectionEnabled: true`
**When** its settings are saved with the polygon dataset loaded
**Then** the stored `spoofTimezone` is `'Europe/Paris'`
**And** the site's webview and every nested webview it opens report
`Europe/Paris` (BUG-025: the nested one used to report the device zone)

#### Scenario: No coords leaves timezone untouched

**Given** a site with `spoofLatitude: null`, `spoofLongitude: null`,
`spoofTimezone: 'Europe/London'`, `spoofTimezoneFromLocation: false`,
and `trackingProtectionEnabled: true`
**When** the webview is constructed
**Then** its `SitePosture` has `location.timezone: 'Europe/London'`

#### Scenario: Settings UI keeps Live selectable under the umbrella

**Given** the umbrella is on
**Then** the per-site Settings geolocation `SegmentedButton` Live
segment is rendered enabled and selectable
**And** when spoof coords are set the timezone `DropdownButtonFormField`
locks to "From picked location" with `onChanged: null` and a helper
text of "Forced to "From picked location" by Tracking Protection"
**And** when no spoof coords are set the timezone dropdown remains
editable

---

### Requirement: ETP-016 - Nested webview propagation

The system SHALL propagate `trackingProtectionEnabled` to every nested `InAppWebViewScreen` opened via `launchUrl` so a nested page sees the same umbrella posture as the parent (shim injected and subordinates forced when true; subordinates passed verbatim and shim NOT injected when false). The nested screen is built from the parent's `SitePosture`, so the forcing arrives already applied (NESTED-010).

#### Scenario: Umbrella propagates to nested

**Given** the parent site has `trackingProtectionEnabled: true`
**When** a nested webview is opened via `launchUrl`
**Then** the nested `WebViewConfig.posture` has
`fingerprint.trackingProtection: true`
**And** its blocking group is the parent's, forced subordinates included

---

### Requirement: ETP-017 - Privacy screen

Everything that decides what a site can learn SHALL live on one per-site
Privacy screen (`SitePrivacyScreen`), reached from a single row in site
settings. The screen SHALL present, in order: Incognito mode as a
prominent card; the umbrella as a second prominent card labeled "Tracking
Protection" with subtitle "Anti-fingerprinting + tracker blocking";
a "Trackers and ads" group holding ClearURLs, DNS Blocklist, Content
Blocker, LocalCDN (Android only) and Third-party cookies; and a
"Fingerprinting" group holding the letterbox switch; and a "Security"
group holding the JavaScript switch and, where WebKit has a per-site
Lockdown Mode, that switch below it (ETP-032).

ClearURLs, DNS Blocklist and Content Blocker SHALL each be a `ScopedToggle`
following Tracking Protection (BEHAV-007), as Lockdown Mode is (ETP-032):
showing what the site runs with, dimmed while the site follows the umbrella,
a tap giving the site the other value, and a long press moving between
following and keeping the shown value. They are never locked. Their
subtitles keep the blocker's own state (its level, its rule count, or "Not
configured"), so the dimmed switch alone says they follow.

The subordinates the umbrella holds SHALL render `onChanged: null` while it
is on, with `value: true` for LocalCDN (ETP-002) and the HTTPS upgrade
(ETP-030) and `value: false` for third-party cookies (ETP-024). Only the
third-party cookies row SHALL caption the forcing ("Forced off by Tracking
Protection"): a locked switch already reads as locked, and a caption on
every row displaced the one fact those subtitles carry, which is whether a
blocker's data has been downloaded. Forcing something *off* is the
direction a reader does not predict, so that row keeps its note. The
LocalCDN subordinate is gated additionally by
`LocalCdnService.instance.hasCache` — its effective value is `(stored ||
umbrella) && hasCache`, since it has no effect without a populated cache.

Incognito mode leads the screen and SHALL NOT be forced by the umbrella:
a block-list turning itself on costs the user nothing, whereas incognito
discards their session on every restart. Grouping is by topic; the
umbrella turns the list blockers on for a site to leave (ETP-002) and holds
only LocalCDN, the HTTPS upgrade and third-party cookies.

The JavaScript switch SHALL NOT be forced by the umbrella or by an
archive: turning scripts off breaks most pages, so like incognito it
stays the user's call.

HTML caching SHALL NOT appear here. It decides whether a start takes the
page from the engine's cache before the network, which is a behaviour of
the app rather than something a site learns; it lives with the other behaviour switches, on
the Behaviour screen (BEHAV-001).

The anti-fingerprinting note under the letterbox group SHALL render only
while the umbrella is on, since with it off nothing is being randomised.

The screen SHALL own no persistent state. `SettingsScreen` keeps the
choices, the dirty-snapshot diff and the save path (BUG-006 / EDIT-009);
the screen reads a `SitePrivacyValues`, whose stored part is one
`PrivacyChoices` record, and reports whole values back through `onChanged`.

The Behaviour, Privacy and Permissions rows SHALL sit at the foot of site
settings under a "Site" heading, below the leaf controls, in that order
(BEHAV-002). They are the rows a reader visits deliberately; the
controls above are what they scroll past on the way to something else.

The Privacy row SHALL summarise the current posture without being opened:
"Tracking Protection on" while the umbrella is on, otherwise the names of
the enabled protections (at most two, then a "{count} more" overflow), or
"No protection enabled" when none is. "JavaScript off" SHALL lead the
summary while the site runs no scripts: the umbrella does not decide it,
and it breaks more pages than anything else on the screen, so the overflow
never hides it.

#### Scenario: Incognito leads, umbrella follows

**Given** the user opens the per-site Privacy screen
**Then** an Incognito mode switch is shown above the "Tracking
Protection" switch
**And** both are rendered above the ClearURLs / DNS Blocklist / Content
Blocker / LocalCDN / Third-party cookies switches

#### Scenario: List blockers follow the umbrella dimmed, not locked

**Given** the umbrella is on and the site makes no choice of its own
**Then** the ClearURLs, DNS Blocklist, and Content Blocker switches show
on, dimmed, and can be changed
**When** the user taps one
**Then** the site stores its own off for that blocker alone

#### Scenario: Held subordinates disabled while umbrella is on

**Given** the umbrella is on
**Then** the LocalCDN switch shows `value: true` when
`LocalCdnService.instance.hasCache` is true (otherwise `false`, since
the cache is empty)
**And** the Third-party cookies switch shows `value: false`
**And** their `onChanged` is `null` (Material renders the switch grey)

#### Scenario: The forcing is captioned once, not on every row

**Given** the umbrella is on
**Then** no "Forced on by Tracking Protection" subtitle is rendered
**And** the Third-party cookies row reads "Forced off by Tracking
Protection"
**And** the ClearURLs row keeps its own description

#### Scenario: Subordinates editable while umbrella is off

**Given** the umbrella is off
**Then** every subordinate switch is tappable
**And** a list blocker the site makes no choice for shows off

#### Scenario: Incognito stays the user's own decision

**Given** the umbrella is on
**Then** the Incognito mode switch is still tappable
**And** its value reflects the per-site stored boolean

#### Scenario: JavaScript is the site's own switch under Security

**Given** the umbrella is on and the site is in an archive
**When** the user opens the Privacy screen
**Then** the JavaScript switch sits under the "Security" heading, above
Lockdown Mode where that switch is shown
**And** it is tappable and reports `javascriptEnabled` back with the rest
of the values

#### Scenario: Settings row summarises without opening

**Given** a site with the umbrella off and only ClearURLs enabled
**Then** the Privacy row in site settings reads "ClearURLs"
**And** with the umbrella on it reads "Tracking Protection on"
**And** with nothing enabled it reads "No protection enabled"
**And** with JavaScript off and nothing else enabled it reads "JavaScript off"
**And** with JavaScript off under the umbrella it reads "JavaScript off ·
Tracking Protection on"

---

### Requirement: ETP-019 - Android native privacy settings under umbrella

The umbrella SHALL apply the fork's Android-only privacy `InAppWebViewSettings` whenever `trackingProtectionEnabled` is true, and leave each at its native default (`null`) when false. These settings are serialized but ignored by the iOS/macOS/Linux plugins.

- `requestedWithHeaderOriginAllowList` SHALL be the empty set (suppresses the `X-Requested-With: <package>` header for every origin). Unverified on a device: Fauxx measured this allow-list without effect on WebView 151 (the header still carried its package), so a probe of the headers a site receives on the emulator is owed before this counts as checked.
- `attributionRegistrationBehavior` SHALL be `WebSettingsCompat.ATTRIBUTION_BEHAVIOR_DISABLED` (no Attribution Reporting source/trigger registration).
- `webViewMediaIntegrityApiStatus` SHALL be `WEBVIEW_MEDIA_INTEGRITY_API_ENABLED_WITHOUT_APP_IDENTITY`, not `DISABLED`: the integrity token stays available for legitimate site anti-fraud, but no longer carries this app's package/signing identity, closing the cross-site app-identity leak. This is independent of the protected-media (Widevine/EME) permission, which governs DRM playback rather than attestation.

#### Scenario: Umbrella on sets native privacy settings

**Given** a webview is constructed for a site with the umbrella on
**Then** `requestedWithHeaderOriginAllowList` is the empty set
**And** `attributionRegistrationBehavior` is the disabled constant
**And** `webViewMediaIntegrityApiStatus` is the enabled-without-app-identity constant

#### Scenario: Umbrella off leaves native defaults

**Given** a webview is constructed for a site with the umbrella off
**Then** `requestedWithHeaderOriginAllowList`, `attributionRegistrationBehavior`,
and `webViewMediaIntegrityApiStatus` are each `null`

---

### Requirement: ETP-023 - Protected content (DRM) denied under umbrella

The umbrella SHALL force the protected-content (Widevine/EME,
`PROTECTED_MEDIA_ID`) permission to deny — without showing the
Allow/Block popup — whenever `trackingProtectionEnabled` is true,
regardless of the stored per-site `protectedContentAllowed` value.
A granted request provisions a Widevine device identifier: a durable,
origin-readable device ID that survives the shim's fingerprint
randomization, data clears, and fingerprint rerolls (ETP-022), so
allowing it would defeat the rest of the umbrella. The stored
`protectedContentAllowed` value SHALL be preserved so turning the
umbrella off restores the user's remembered decision (mirroring
ETP-002's stored-value semantics). Android-only in effect, like the
permission itself.

#### Scenario: Stored allow, umbrella on

**Given** `protectedContentAllowed` is true and
`trackingProtectionEnabled` is true
**When** the site issues a `PROTECTED_MEDIA_ID` permission request
**Then** the request is denied
**And** no Allow/Block popup is shown
**And** the stored `protectedContentAllowed` remains true

#### Scenario: Stored ask, umbrella on

**Given** `protectedContentAllowed` is null (ask) and
`trackingProtectionEnabled` is true
**When** the site issues a `PROTECTED_MEDIA_ID` permission request
**Then** the request is denied without prompting
**And** the stored value remains null

#### Scenario: Umbrella off restores stored decision

**Given** `protectedContentAllowed` is true and
`trackingProtectionEnabled` is false
**When** the site issues a `PROTECTED_MEDIA_ID` permission request
**Then** the request is granted silently

#### Scenario: Nested webview denies too

**Given** the parent site has `trackingProtectionEnabled: true`
**When** a nested webview opened via `launchUrl` issues a
`PROTECTED_MEDIA_ID` permission request
**Then** the nested handler denies without prompting

#### Scenario: Settings UI reflects forcing

**Given** `trackingProtectionEnabled` is true on the site Permissions
screen
**Then** the Protected content row reads "Blocked"
**And** the row is inert, not tappable
**And** its subtitle names Tracking Protection as the reason

---

### Requirement: ETP-024 - Third-party cookies forced off under umbrella

The umbrella SHALL force `thirdPartyCookiesEnabled` to behave as false
whenever `trackingProtectionEnabled` is true, regardless of the stored
per-site value. Third-party cookies are the oldest cross-site tracking
channel, and leaving them reachable while the umbrella blocks tracker
requests, strips tracking parameters and randomises fingerprints would
be the umbrella's largest remaining hole.

This is the one subordinate the umbrella forces *off* rather than on.
ETP-002's list blockers are block-lists whose failure mode is a missing
page element; third-party cookies additionally carry sign-in redirects and
embedded checkouts, so the stored value SHALL be preserved and restored
when the umbrella goes off (mirroring LocalCDN under ETP-002, and
ETP-023).

The forcing SHALL be derived on `WebViewModel` as
`effectiveThirdPartyCookiesEnabled`, and every path that hands the value
to a webview SHALL read that getter rather than the stored field:
`WebViewConfig` construction, `WebViewController.setOptions`, the
third-party cookie sweep in `onCookiesChanged`, and both `launchUrl`
call sites. The nested `InAppWebViewScreen` SHALL apply the same forcing
to the config it builds, as it already does for ETP-002's blockers.

#### Scenario: Stored enabled, umbrella on

**Given** `thirdPartyCookiesEnabled` is true and
`trackingProtectionEnabled` is true
**When** the webview is constructed
**Then** the `WebViewConfig` has `thirdPartyCookiesEnabled: false`
**And** the stored `thirdPartyCookiesEnabled` remains true
**And** a settings export still records the stored true

#### Scenario: Umbrella off restores the stored value

**Given** `thirdPartyCookiesEnabled` is true and
`trackingProtectionEnabled` is false
**When** the webview is constructed
**Then** the `WebViewConfig` has `thirdPartyCookiesEnabled: true`

#### Scenario: Nested webview forces too

**Given** the parent site has `trackingProtectionEnabled: true` and
`thirdPartyCookiesEnabled: true`
**When** a cross-domain link opens a nested `InAppWebViewScreen`
**Then** the nested `WebViewConfig` has `thirdPartyCookiesEnabled: false`

#### Scenario: Privacy UI reflects forcing

**Given** `trackingProtectionEnabled` is true on the site Privacy screen
**Then** the Third-party cookies `SwitchListTile` shows `value: false`
**And** its `onChanged` is `null`
**And** its subtitle reads "Forced off by Tracking Protection", the one
forced row that captions itself (ETP-017)

---

### Requirement: ETP-031 - No direct WebRTC behind a proxy under umbrella

While `trackingProtectionEnabled` is true and the site's traffic goes through
a proxy, the umbrella SHALL raise a stored `webRtcPolicy` of `defaultPolicy`
to `relayOnly` (LOC-004). "Goes through a proxy" follows the precedence ladder
the webview itself uses (LEAK-001): the site's own proxy type is not
`DEFAULT`, or it is `DEFAULT` and the app-wide outbound proxy is set. `TOR`
counts. A stored `disabled` is stricter than the floor and SHALL be kept.

A direct ICE candidate (host or server-reflexive) is the device's own address,
gathered over UDP the proxy never sees, so a site behind a proxy with WebRTC
left on Default can read the very IP the user picked the proxy to hide
(LEAK-005). Relay only keeps WebRTC usable wherever the site brings a TURN
server; Disabled would break calls that relay would carry, and the umbrella
forces the least it has to.

As with ETP-024 the stored value SHALL be preserved: turning the umbrella off,
or leaving the proxy, gives the site its stored policy back, and a settings
export records the stored value.

The forcing SHALL be derived on `WebViewModel` as `effectiveWebRtcPolicy`,
through the pure `resolveWebRtcPolicy` in
[lib/settings/location.dart](../../../lib/settings/location.dart), and every
path that hands the policy to a webview SHALL read that getter: `WebViewConfig`
construction and both `launchUrl` call sites. The nested `InAppWebViewScreen`
SHALL apply `resolveWebRtcPolicy` to the config it builds, from its own
umbrella value and proxy settings. `test/js/tracking_protection_umbrella_funnel.test.js`
fails any carrier that passes the stored field.

The app-wide proxy is read when the webview is built; changing it rebuilds
every loaded webview, so a site picks up or drops the floor with it.

On the Network screen (NET-001) the WebRTC row SHALL, while the floor applies,
show the forced value in its dropdown, render the Default item disabled, and
caption the row "Direct connections blocked by Tracking Protection behind a
proxy". The floor is computed from the unsaved form, so picking a proxy on the
screen applies it at once. Relay only and Disabled stay selectable; re-picking
the Relay only the dropdown already shows SHALL store nothing, so a stored
Default survives. The Network settings row (NET-002) SHALL name the policy the
site will run, not the stored one.

#### Scenario: Site's own proxy, umbrella on

**Given** a site with proxy `SOCKS5 127.0.0.1:1080`,
`trackingProtectionEnabled: true` and `webRtcPolicy: defaultPolicy`
**When** the webview is constructed
**Then** the `WebViewConfig` has `webRtcPolicy: relayOnly`
**And** the page's `RTCPeerConnection` gathers only `typ relay` candidates
**And** the stored `webRtcPolicy` remains `defaultPolicy`

#### Scenario: App-wide proxy counts for a site on DEFAULT

**Given** a site with proxy type `DEFAULT` and `webRtcPolicy: defaultPolicy`
**And** the app-wide outbound proxy is `HTTP 10.0.0.1:8080`
**And** `trackingProtectionEnabled` is true
**When** the webview is constructed
**Then** the `WebViewConfig` has `webRtcPolicy: relayOnly`

#### Scenario: No proxy, no floor

**Given** a site with no proxy of its own and no app-wide proxy
**And** `trackingProtectionEnabled` is true
**When** the webview is constructed
**Then** the `WebViewConfig` has the stored `webRtcPolicy`

#### Scenario: Umbrella off restores the stored value

**Given** a proxied site with `webRtcPolicy: defaultPolicy`
**When** the user turns Tracking Protection off for it
**Then** the `WebViewConfig` has `webRtcPolicy: defaultPolicy`

#### Scenario: Disabled is kept

**Given** a proxied site with `trackingProtectionEnabled: true` and
`webRtcPolicy: disabled`
**When** the webview is constructed
**Then** the `WebViewConfig` has `webRtcPolicy: disabled`

#### Scenario: Nested webview forces too

**Given** a parent site on `TOR` with `trackingProtectionEnabled: true` and
`webRtcPolicy: defaultPolicy`
**When** a cross-domain link opens a nested `InAppWebViewScreen`
**Then** the nested `WebViewConfig` has `webRtcPolicy: relayOnly`

#### Scenario: Network screen reflects the floor

**Given** the umbrella is on and the site has a proxy of its own
**When** the user opens the Network screen
**Then** the WebRTC dropdown shows "Relay only" with the "Default" item disabled
**And** the row reads "Direct connections blocked by Tracking Protection
behind a proxy"
**And** picking "Disabled" is still possible and is stored

---

### Requirement: ETP-032 - Lockdown Mode per site, following the umbrella

Each site SHALL carry a stored `lockdownModeEnabled` that runs its pages in
WebKit's Lockdown Mode (`WKWebpagePreferences.isLockdownModeEnabled`, iOS 16+
and macOS 13+): JavaScript runs without its JIT and the features attacks and
fingerprinting go through (WebGL, WebAssembly and others WebKit chooses) are
off. Null, the default, SHALL follow the site's `trackingProtectionEnabled`, so
a site under the umbrella runs it and a site without does not. A value the
site sets SHALL win over the umbrella either way: the mode breaks pages, so a
site can leave it without giving up the rest of the umbrella, as it can leave
ETP-002's list blockers. The rule is `resolveFollowingTrackingProtection` in
`site_overrides.dart`, which the model and the Privacy screen both read.

The decision SHALL be resolved once, as `WebViewModel.effectiveLockdownModeEnabled`
into `SitePosture.page.lockdownMode`, so the site's webview, a nested screen,
a popup and a background check all run it. `WebViewFactory.siteSettings` SHALL
write `lockdownModeEnabled: true` when it is on and `null`, never `false`, when
it is off: `false` would take the site out of a Lockdown Mode the user turned on
for the whole device, and only the device's owner may do that. The fork applies
the setting before the WebView is constructed, so the first page's process
starts in the mode, and again on every navigation, so a window the page opens
takes it too.

No other engine the app runs on has the mode: Android WebView has none and WPE
WebKit exposes none. The setting SHALL be written everywhere and ignored there
(as ETP-019's Android-only settings are elsewhere), and the switch SHALL be
shown only where `hostHasLockdownMode` holds, the host being iOS 16+ or macOS
13+.

The switch SHALL sit on the Privacy screen in the "Security" group below
Fingerprinting, under the JavaScript switch, as a `ScopedToggle` following
Tracking Protection (BEHAV-007):
dimmed and captioned "Follows Tracking Protection" while the site follows, a
tap giving the site the other value, and a long press moving between following
and keeping the shown value. It is never locked. With the umbrella off, the
Privacy row's summary SHALL name Lockdown Mode among the enabled protections
while it is on.

The stored value SHALL be written to the site's JSON only when the site set
one, so a following site saves the same bytes as before, and SHALL travel in a
QR share (QR-001): it is configuration.

#### Scenario: A following site takes the umbrella's value

**Given** a site with no `lockdownModeEnabled` of its own
**When** its Tracking Protection is on
**Then** the posture has `page.lockdownMode: true`
**And** the native settings carry `lockdownModeEnabled: true`
**When** its Tracking Protection is off
**Then** the native settings carry `lockdownModeEnabled: null`

#### Scenario: The site's own value wins either way

**Given** a site with Tracking Protection on and `lockdownModeEnabled: false`
**Then** the native settings carry `lockdownModeEnabled: null`
**Given** a site with Tracking Protection off and `lockdownModeEnabled: true`
**Then** the native settings carry `lockdownModeEnabled: true`

#### Scenario: Only where WebKit has the mode

**Given** the host is Android, Linux, iOS 15 or macOS 12
**When** the user opens a site's Privacy screen
**Then** no Lockdown Mode switch is shown

#### Scenario: The switch follows the umbrella dimmed

**Given** the host is iOS 16+ or macOS 13+, the umbrella is on and the site
follows it
**When** the user opens the site's Privacy screen
**Then** the Lockdown Mode switch shows on, dimmed, reading "Follows Tracking
Protection", and can be changed
**When** the user taps it
**Then** the site stores `lockdownModeEnabled: false` and the switch is fully
opaque

---

### Requirement: ETP-028 - Per-launch nonce for incognito fingerprint randomization

The system SHALL maintain a process-lifetime random nonce, exposed as `LaunchNonce.value` in [lib/services/launch_nonce.dart](../../../lib/services/launch_nonce.dart). The nonce SHALL be generated lazily on first read using `dart:math` `Random.secure` and SHALL remain identical for every subsequent read within the same process. The nonce SHALL NOT be persisted to disk: a new process start (cold launch, OS-killed restore, debug hot-restart) SHALL produce a fresh nonce. App resume from background is NOT a new launch and SHALL NOT regenerate the nonce. The nonce SHALL be mixed into the anti-fingerprinting seed only when the site has `incognito: true` (per ETP-004).

#### Scenario: Stable across reads within a process

**Given** `LaunchNonce.value` returns `n` on first read
**When** `LaunchNonce.value` is read again later in the same process
**Then** the returned value equals `n`

#### Scenario: Non-empty cryptographic random

**Given** `LaunchNonce.value` is read
**Then** the returned string is non-empty
**And** matches `^[0-9a-f]+$` (hex encoding of `Random.secure` bytes)

#### Scenario: Test override

**Given** a test calls `LaunchNonce.overrideForTesting('fixed')`
**When** `LaunchNonce.value` is read
**Then** the returned value equals `'fixed'`
**And** a subsequent `LaunchNonce.resetForTesting()` causes the next read to regenerate a fresh random nonce

#### Scenario: Incognito + Tracking Protection randomizes per launch

**Given** a site has `incognito: true` and `trackingProtectionEnabled: true`
**When** the webview is constructed
**Then** the seed passed to `buildAntiFingerprintingShim` is `'${siteId}:${LaunchNonce.value}'`
**And** after a process restart the seed embeds a different nonce
**And** therefore the shim source (and every fingerprintable surface seeded by the PRNG) changes across launches

#### Scenario: Non-incognito site keeps stable per-site fingerprint

**Given** a site has `incognito: false` and `trackingProtectionEnabled: true`
**When** the webview is constructed
**Then** the seed passed to `buildAntiFingerprintingShim` is `siteId` verbatim
**And** the fingerprint is identical across launches (ETP-004 baseline preserved)

## Implementation Details

### Shim seeding

```dart
// lib/services/anti_fingerprinting_shim.dart
String buildAntiFingerprintingShim(String seed) {
  final encodedSeed = jsonEncode(seed);
  return '''(function() { /* ... */ var SEED = $encodedSeed; /* ... */ })();''';
}
```

The seed is the per-site `siteId`. JS-side, the seed is hashed via
FNV-1a 32-bit, then a Mulberry32 PRNG is constructed per call site
salted by a string describing the call (for example,
`'canvas2d:gid:0:0:64:64'` for a 64×64 `getImageData`). Salting per
call site means a fingerprinter cannot cancel the noise by reading the
same buffer twice — different calls get different sub-streams.

### WebViewConfig forcing

In `WebViewModel.getWebView` (and mirrored in `InAppWebViewScreen.initState`
for nested webviews), the effective values are:

```dart
clearUrlEnabled: clearUrlEnabled ?? trackingProtectionEnabled,
dnsBlockEnabled: dnsBlockEnabled ?? trackingProtectionEnabled,
contentBlockEnabled: contentBlockEnabled ?? trackingProtectionEnabled,
localCdnEnabled: localCdnEnabled || trackingProtectionEnabled,
thirdPartyCookiesEnabled: effectiveThirdPartyCookiesEnabled,
trackingProtectionEnabled: trackingProtectionEnabled,
```

The first three are `effectiveClearUrlEnabled`, `effectiveDnsBlockEnabled`
and `effectiveContentBlockEnabled`, each `resolveFollowingTrackingProtection`
over the site's own choice (ETP-002).

`effectiveThirdPartyCookiesEnabled` inverts (ETP-024):

```dart
bool get effectiveThirdPartyCookiesEnabled =>
    trackingProtectionEnabled ? false : thirdPartyCookiesEnabled;
```

`effectiveWebRtcPolicy` raises Default to Relay only behind a proxy (ETP-031):

```dart
WebRtcPolicy get effectiveWebRtcPolicy => resolveWebRtcPolicy(
      stored: webRtcPolicy,
      trackingProtectionEnabled: trackingProtectionEnabled,
      proxied: resolveEffectiveProxy(proxySettings).type != ProxyType.DEFAULT,
    );
```

The stored `WebViewModel` field is unchanged; only the `WebViewConfig`
that flows into the platform webview sees the forced values.

### Shim injection

In `WebViewFactory.createWebView`
([lib/services/webview.dart](../../../lib/services/webview.dart)), the
shim is added to the `userScripts` list right after the always-on
do-not-track shim:

```dart
if (config.trackingProtectionEnabled && config.siteId != null) {
  userScripts.add(inapp.UserScript(
    groupName: 'anti_fingerprinting',
    source: '${buildAntiFingerprintingShim(config.siteId!)}\n;null;',
    injectionTime: inapp.UserScriptInjectionTime.AT_DOCUMENT_START,
    forMainFrameOnly: false,
  ));
}
```

### Backup integrity

`trackingProtectionEnabled` is a per-site field on `WebViewModel.toJson`,
so it rides through the settings backup path automatically — no entry
in `AppPref` is needed.

---

## Files

### Created
- `lib/services/anti_fingerprinting_shim.dart` — Pure-Dart shim builder.
- `test/anti_fingerprinting_shim_test.dart` — Dart shape tests.
- `test/js/anti_fingerprinting_shim.test.js` — Node + jsdom behavioural tests.
- `lib/js/anti_fingerprinting.js` — the shim itself.
- `openspec/specs/tracking-protection/spec.md` — This spec.
- `lib/screens/site_privacy.dart` — The Privacy screen (ETP-017):
  `SitePrivacyValues` plus the umbrella card and its three groups.
- `test/site_privacy_screen_test.dart` — Forcing and grouping tests.
- `test/js/tracking_protection_umbrella_funnel.test.js` — Structural gate:
  no path may hand a webview the stored value of a forced setting.

### Modified
- `lib/web_view_model.dart` — Added `trackingProtectionEnabled` field,
  serialisation, getWebView forcing, propagation through `launchUrlFunc`
  typedef and both nested-launch sites. Added `letterboxEnabled` +
  `spoofWindowWidth` / `spoofWindowHeight` (ETP-020/021) and
  `fingerprintResetNonce` (ETP-022) with the same serialisation +
  propagation, plus `rerollFingerprint`.
  `effectiveProtectedContentAllowed` forces deny under the umbrella
  (ETP-023); `effectiveThirdPartyCookiesEnabled` forces third-party
  cookies off under it (ETP-024); `effectiveWebRtcPolicy` raises Default
  WebRTC to Relay only on a proxied site (ETP-031).
- `lib/settings/location.dart` — `resolveWebRtcPolicy`, the ETP-031 rule
  shared by the model, the nested screen and the Network screen.
- `lib/screens/site_network.dart` — The WebRTC row shows the ETP-031 floor.
- `lib/services/webview.dart` — Added `trackingProtectionEnabled` to
  `WebViewConfig`, shim injection. Added `letterboxEnabled` /
  `spoofWindowWidth` / `spoofWindowHeight` / `fingerprintResetNonce` to
  `WebViewConfig`; `_applyLetterbox` wraps the WebView; `letterbox` +
  `resetNonce` threaded into `buildAntiFingerprintingScriptSource`.
- `lib/services/letterbox.dart` — Pure `computeLetterboxTarget` grid-snap
  logic (ETP-020/021).
- `lib/services/anti_fingerprinting_shim.dart` — Letterbox-mode
  `screen.*`-mirrors-`window.inner*` (ETP-020); `resetNonce` folded into
  the seed (ETP-022).
- `lib/screens/site_privacy.dart` — "Letterbox window" switch under
  Tracking Protection, gated on the umbrella.
- `lib/main.dart` — Added `trackingProtectionEnabled` to `launchUrl`
  signature and the `InAppWebViewScreen` construction.
- `lib/screens/inappbrowser.dart` — Added `trackingProtectionEnabled`
  ctor field, mirrored forcing into the nested `WebViewConfig`; nested
  protected-media handler denies under the umbrella (ETP-023).
- `lib/screens/settings.dart` — The privacy tiles moved out to
  `site_privacy.dart` (ETP-017), leaving a summary row that opens it;
  what remains on the screen is grouped under Content / Behaviour /
  Network headings. Protected content moved earlier to the permissions
  screen (ETP-023).
- `lib/js/anti_fingerprinting.js` — the shim, run by the Node tiers with two
  pinned seeds.
- `test/web_view_model_test.dart` — Round-trip + default tests for the
  new field.

---

## Testing

### Unit / shape

```bash
fvm flutter test test/anti_fingerprinting_shim_test.dart
fvm flutter test test/web_view_model_test.dart
fvm flutter test test/site_privacy_screen_test.dart
```

### jsdom behavioural

```bash
npm run test:js -- test/js/anti_fingerprinting_shim.test.js
```

### What jsdom CAN'T cover

jsdom omits real Canvas/WebGL/Audio engines. Tests stub these with inert
classes that record calls; they assert wrapper shape (prototype methods
replaced, `[native code]` toString, return value transformed) rather
than the noise's effect on real engine output. Real-engine fingerprint
proofing runs under Puppeteer + FingerprintJS in
`test/browser/fingerprint_real_engine.test.js`, with CreepJS-style
lie-detection probes in `test/browser/lie_detection.test.js`.
