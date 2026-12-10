# Site Settings QR Specification

## Purpose

Share a site's per-site configuration out-of-band via a QR code (or its
underlying `webspace://qr/site/v1/<payload>` URL) so a recipient can
recreate the same site on their device with the same proxy address,
language, geo, blocking flags, fullscreen mode, and so on — without ever
moving secrets, cookies, user scripts, or imported HTML between
devices. The QR is a *configuration* exchange, not a *session* or
*content* exchange.

This spec is the partner of
[`proxy-password-secure-storage`](../proxy-password-secure-storage/spec.md):
both rely on the contract that `UserProxySettings.toJson` strips the
password by default, so any caller serialising a `WebViewModel` for
external use (backup file, QR, anything else) gets a sanitised payload
for free.

## Status

- **Status**: Completed
- **Wire format version**: `v1`

---

## Threat Model

| Threat                                           | Defended? | Mechanism |
|--------------------------------------------------|-----------|-----------|
| Sender leaks proxy password via QR               | Yes       | `UserProxySettings.toJson` omits password by default; codec relies on the default `toJson` |
| Sender leaks session cookies (incl. `isSecure`)  | Yes       | `cookies` is `QrShare.withheld` on its `SiteField`; never written to the payload |
| Sender leaks user-supplied JavaScript            | Yes       | `userScripts` and `enabledGlobalScriptIds` are `QrShare.withheld` |
| Sender leaks user's site identity / browse state | Yes       | `siteId`, `currentUrl`, `pageTitle` are `QrShare.withheld`; receiver mints a fresh `siteId` |
| Hostile sender smuggles a key past the strip     | Yes       | Receiver re-applies the `includedKeys` whitelist on decode (defence in depth) |
| Hostile sender supplies wrong-typed values       | Yes       | Codec only type-checks `initUrl`; other fields pass through, and `WebViewModel.fromJson` reads each by its type, so a crafted `spoofLatitude: "x"` reads as absent (QR-007). |
| Future sender ships a `vN > 1` payload to v1 app | Yes       | Receiver returns `null` from decode when `version > currentVersion` |

The rows above model the **sender** leaking their own state. The payload
also travels the other way: `MainActivity` is exported with a BROWSABLE
`webspace` scheme filter, so any installed app or web page can hand the
receiver a `webspace://qr/` URL, and the in-app scanner reads whatever is
printed on a sticker. These rows model the **receiver** being attacked.

| Threat                                             | Defended? | Mechanism |
|----------------------------------------------------|-----------|-----------|
| Hostile QR silently creates and shows a site        | Yes       | QR-008: both entry points pass through the review dialog; a deep-link-created site is never activated |
| Hostile QR turns the receiver's protections off     | Yes       | QR-008: every protection the payload disables and every permission it grants is named in the dialog before the site exists |
| Hostile QR installs proxy credentials on a site     | Yes       | QR-009: `decode` drops `proxySettings.password`. The proxy *address* is allowed but is named in the review dialog |
| Hostile QR reaches the app with link handling off   | Yes       | The `linkHandlingEnabled` gate (LIR-008) runs before the `webspace://qr/` branch, not after |
| Hostile QR arrives while the app is not in the foreground | Partly | The dialog is queued behind whatever the user is doing; nothing is created until they answer |

---

## Requirements

### Requirement: QR-001 - Wire Format

The QR payload SHALL be a `webspace://qr/site/v<N>/<base64url>` URL
where `<base64url>` is gzip-compressed UTF-8 JSON of a
[QR-002](#requirement-qr-002---shareable-subset)-conformant map.

#### Scenario: Encoded URL shape

**Given** a shareable subset map
**When** `SiteSettingsQrCodec.encode` is called
**Then** the result starts with `webspace://qr/site/v1/`
**And** the suffix is the base64url-encoded gzip of the JSON
**And** base64url padding (`=`) is stripped on encode

#### Scenario: Padding restored on decode

**Given** an encoded URL with stripped padding
**When** `SiteSettingsQrCodec.decode` is called
**Then** the decoder reapplies `=` padding to a multiple of 4 before
base64url-decoding the payload

---

### Requirement: QR-002 - Shareable Subset

The codec SHALL whitelist exactly the keys in `includedKeys` and SHALL
strip everything else. The whitelist is the single source of truth on
both encode and decode.

#### Scenario: Encode strips everything outside the whitelist

**Given** a `WebViewModel.toJson()` map that contains all model keys
**When** `SiteSettingsQrCodec.shareableSubset` is called
**Then** the result contains exactly the keys in `includedKeys` that
were present in the input
**And** no withheld field's key survives

#### Scenario: Decode re-applies the whitelist

**Given** an encoded payload whose JSON contains keys outside
`includedKeys` (e.g., a hostile sender added `cookies` or `siteId` back
into the JSON)
**When** `SiteSettingsQrCodec.decode` is called
**Then** the returned map contains only keys from `includedKeys` —
the smuggled keys are dropped before the result reaches the caller.

#### Scenario: Every field says whether a QR carries it

**Given** a new field added to a site's JSON
**When** it is added, as every site key is, as a `SiteField`
(`lib/settings/site_field.dart`)
**Then** it does not compile until it declares `qr:`, `QrShare.carried`
or `QrShare.withheld`. Every per-site field is reviewed for shareability
before it can ship, and `includedKeys` is the carried fields' keys.

---

### Requirement: QR-003 - Excluded Keys (Secrets, Identity, Session, Content)

The following SHALL never appear in an encoded payload:

| Key                       | Reason |
|---------------------------|--------|
| `siteId`                  | Receiver mints a fresh ID; sharing it would collide with a random device-local ID space |
| `currentUrl`, `pageTitle` | Runtime browse state, not configuration |
| `cookies`                 | Includes `isSecure=true` cookies; carrying any cookies cross-device is a session-export risk |
| `userScripts`             | User-supplied JavaScript — code, not config |
| `enabledGlobalScriptIds`  | Refers to receiver-local script IDs that don't exist on the source |
| `blockedCookies`          | Receiver-local denylist, not portable |
| `proxySettings.password`  | Stripped by `UserProxySettings.toJson` per [`proxy-password-secure-storage`](../proxy-password-secure-storage/spec.md) (PWD-005) |

#### Scenario: Proxy password never appears in the payload

**Given** a site whose `UserProxySettings.password` is `"super-secret"`
**When** `SiteSettingsQrCodec.encode(SiteSettingsQrCodec.shareableSubset(model.toJson()))` is called
**And** the result is base64url-decoded and gunzipped to its inner JSON
string
**Then** the inner JSON does not contain the literal string `"super-secret"`
**And** the inner JSON does not contain the substring `password`

This is the PWD-005-equivalent assertion for the QR path; the codec
test enforces it.

#### Scenario: Cookies never appear in the payload

**Given** a site with one or more cookies (any flags)
**When** the same encode-decode-grep round-trip is performed
**Then** the inner JSON does not contain the substring `"cookies"`

#### Scenario: User scripts never appear in the payload

**Given** a site with one or more `UserScriptConfig` entries
**When** the same round-trip is performed
**Then** the inner JSON does not contain the substring `"userScripts"`

---

### Requirement: QR-004 - Decode Validation

The decoder SHALL return `null` (not throw) for any malformed input.
The receiver UI relies on `null` to mean "show user-friendly error" —
exceptions would propagate as unhandled future errors.

#### Scenario: Malformed prefix

**Given** an input that does not start with `webspace://qr/site/v`
**When** `decode` is called
**Then** the result is `null`

#### Scenario: Forward-incompatible version

**Given** a payload whose version segment is greater than `currentVersion`
**When** `decode` is called
**Then** the result is `null` (the receiver is older than the sender;
fail closed rather than try to interpret unknown fields)

#### Scenario: Malformed base64 / gzip / JSON

**Given** a payload where any of (a) base64url decoding, (b) gzip
inflation, or (c) JSON parsing throws
**When** `decode` is called
**Then** the exception is caught and the result is `null`

#### Scenario: Missing or empty initUrl

**Given** a successfully parsed JSON that lacks `initUrl`, or whose
`initUrl` is an empty string, or whose `initUrl` is not a string
**When** `decode` is called
**Then** the result is `null` — `initUrl` is the only field the codec
type-checks; without it the resulting site has no URL to load

---

### Requirement: QR-005 - Sender UI (Share QR)

Per-site settings SHALL expose a "Share QR" action that renders the
encoded payload as a QR code visual and offers Copy and Share actions.

#### Scenario: Share QR shown for fetchable URLs

**Given** the user opens per-site settings for a site whose `initUrl`
starts with `http://` or `https://`
**When** the screen builds
**Then** a "Share QR" button is visible

#### Scenario: Share QR hidden for file-import sites

**Given** the user opens per-site settings for a site whose `initUrl`
starts with `file://`
**When** the screen builds
**Then** no "Share QR" button is visible.

A `file:///<filename>` handle is synthetic — the actual HTML lives in
the source device's `HtmlImportStorage` (per
[`file-import-sites`](../file-import-sites/spec.md)) and never rides
the QR. Sharing the handle alone would yield an unloadable site on the
receiver, so the action is suppressed.

#### Scenario: Copy closes the dialog

**Given** the Share QR dialog is open
**When** the user taps "Copy"
**Then** the encoded URL is written to the clipboard
**And** the dialog pops
**And** a "Copied to clipboard" snackbar appears via
`rootScaffoldMessengerKey` (so it survives the pop and isn't tied to
the dialog's BuildContext)

#### Scenario: Share closes the dialog

**Given** the Share QR dialog is open
**When** the user taps "Share"
**Then** the encoded URL is handed to the OS share sheet via
`SharePlus.instance.share`
**And** the dialog pops

#### Scenario: QR visual sized to avoid intrinsic-dimension errors

**Given** the Share QR dialog is open
**When** Flutter's `AlertDialog` queries the content's intrinsic width
**Then** the query terminates at the `SizedBox(width: 240, height: 240)`
wrapping `QrImageView`, never reaching `QrImageView`'s internal
`LayoutBuilder` (which would throw "LayoutBuilder does not support
returning intrinsic dimensions").

---

### Requirement: QR-006 - Receiver UI (Add Site)

The add-site line SHALL offer a QR-scan / QR-paste path that creates
a new site from a decoded payload.

#### Scenario: QR icon on the URL field

**Given** the user opens the add-site line
**When** it holds no address it can add
**Then** the URL `TextField`'s suffix holds `Icons.qr_code_scanner`
with tooltip "Add from QR code" (EDIT-013 puts the Add button in its
place while it holds one)

#### Scenario: Scanner on Android/iOS, paste-fallback elsewhere

**Given** the user taps the QR icon
**When** the platform is Android or iOS
**Then** the in-app camera scanner (`SiteSettingsQrScannerScreen`,
flutter_zxing) is pushed first; if the user backs out, the paste
dialog is shown
**And** when the platform is Linux/macOS/Windows/web the paste dialog
is shown directly (no camera path).

#### Scenario: Paste dialog reports decode failures inline

**Given** the paste dialog is open
**When** the user taps "Apply" with a value that `decode` rejects
**Then** the dialog stays open
**And** the TextField shows "Not a valid WebSpace site-settings QR."
under it

#### Scenario: TextEditingController outlives the dialog animation

**Given** the paste dialog has just been popped
**When** the dialog's exit animation runs to completion
**Then** the `TextEditingController` has not been disposed yet — it
lives in `_PasteDialogState` so `State.dispose` runs only after the
widget is fully removed from the tree, avoiding the "TextEditingController
was used after being disposed" assertion that the previous
`StatefulBuilder`-based implementation hit.

#### Scenario: Successful decode creates a fresh site

**Given** the user pastes (or scans) a valid `webspace://qr/site/v1/...`
URL and taps Apply
**When** `SiteEditingController.addSite` receives the result map containing
`{'qrSettings': decoded}` **and the user accepts the QR-008 review dialog**
**Then** a new `WebViewModel` is built via
`WebViewModel.fromJson(SiteSettingsQrCodec.hydrateForFromJson(decoded), stateSetter)`
**And** the new model has a freshly-minted `siteId` (the QR payload
does not carry one, so the model's auto-generation kicks in)
**And** the new model's `cookies`, `userScripts`, and
`enabledGlobalScriptIds` are empty (the hydrate helper supplies
`cookies: []`; the others are absent from the QR and stay null/empty)
**And** the model's `proxySettings.password` is null (the QR didn't
carry it; the receiver must enter it manually if the proxy needs auth)

#### Scenario: An unnamed QR site is titled on its first load

**Given** the QR payload's `name` is empty or null
**When** `SiteEditingController.addSite` consumes the `qrSettings`
**Then** no title is fetched out of band; the site's `name` stays empty
until its first load names it from the page title (`titleLoaded`, EDIT-001)

#### Scenario: Page title kept when QR carries a name

**Given** the QR payload's `name` is non-empty
**When** `SiteEditingController.addSite` consumes the `qrSettings`
**Then** no title is fetched
**And** the model's `pageTitle` is set to its `name`

---

### Requirement: QR-008 - Receiver Review Gate

A QR payload is authored by whoever printed the code and chooses the new
site's URL, its display name, its proxy, and the state of every per-site
protection. The receiver SHALL NOT create a site from one until the user
has seen those choices and accepted them.

The gate SHALL live in `SiteEditingController.add`'s `qrSettings` branch so that **both**
entry points cross it: the in-app scanner / paste dialog
(`AddSiteLine._addByQr` → `showSiteSettingsQrApplyDialog`) and the
`webspace://qr/` deep link handled by `_handleShareIntent`, which goes to
the review with no line (`SiteEditingController.addFromLink`). The dialog
SHALL show the payload's `initUrl`, its `name`, its proxy address when the
payload sets a non-DEFAULT proxy, the protections the payload switches off
(Tracking Protection, ClearURLs, DNS Blocklist, Content Blocker, LocalCDN,
HTTPS upgrade, Lockdown Mode) and the permissions or modes it switches on
(third-party cookies, Notifications, Background audio, Kiosk mode,
Geolocation), and SHALL require an explicit accept. The switched-off and
switched-on lists SHALL be derived from the `SiteField.review` enumeration,
not a hand-kept list, so that a newly QR-carried protection toggle cannot
disable a protection the dialog leaves unnamed. A payload's
`blockAutoRedirects`, written by builds that had the switch, is ignored:
every site blocks gesture-less cross-domain navigations (NESTED-004), so it
turns nothing off.

The blockers can also be weakened without either toggle moving, so the
protections-switched-off list SHALL also name:

- **Blocklist level**, when the payload's `dnsBlockLevel` is below the
  app-wide level;
- **Filter lists**, when the payload's `disabledFilterLists` is non-empty.

Both are relaxations the payload's author chose for the receiver, and
neither shows up in any boolean the dialog already reports.

A site created from a deep link SHALL NOT be activated: `_registerNewSite`
is called with `activate: false`, so the site is added to the list and
persisted but `activate` is not called and the current site keeps
the screen. A site created from the in-app scanner IS activated — the user
went looking for it.

The `linkHandlingEnabled` master switch (LIR-008) SHALL be evaluated
BEFORE the `webspace://qr/` branch, so turning link handling off drops QR
deep links along with every other inbound URL.

#### Scenario: Deep-link payload is reviewed, not applied

**Given** link handling is enabled
**And** another app opens `webspace://qr/site/v1/<payload>` where the
payload sets `trackingProtectionEnabled: false` and a SOCKS5 proxy
**When** `_handleShareIntent` decodes it and calls
`addFromLink(decoded)`
**Then** a review dialog is shown naming the URL, the name, the proxy
address, and "Tracking Protection" as a protection being turned off
**And** no `WebViewModel` exists until the user accepts

#### Scenario: A payload disabling HTTPS upgrade or Lockdown Mode is named

**Given** a payload that sets `trackingProtectionEnabled: false`,
`httpsUpgradeEnabled: false` and `lockdownModeEnabled: false`
**When** the review dialog is shown
**Then** it names "HTTPS upgrade" and "Lockdown Mode" among the protections
the payload turns off, not only "Tracking Protection"
**And** neither is left for the user to discover only after the cleartext
navigation or the dropped WebKit hardening

#### Scenario: A payload that only weakens the blockers is still named

**Given** the app-wide DNS level is Pro
**And** a payload leaves every protection toggle on but sets
`dnsBlockLevel: 1` and `disabledFilterLists: ["easylist"]`
**When** the review dialog is shown
**Then** it names "Blocklist level" and "Filter lists" among the
protections the payload turns off

#### Scenario: The review sees the proxy the apply path installs

**Given** a payload whose `proxySettings` is `{"type": 4}` (Tor, no address)
**When** the review dialog is built
**Then** it names Tor as the site's proxy
**And** a payload whose `proxySettings.type` is the string `"1"` never
reaches the dialog: `decode` returns null for a `type` that is not an int
in range or an `address`, `username` or `torExitCountry` that is not a
string, so a value `fromJson` would coerce cannot slip past the review

#### Scenario: Declining the review creates nothing

**Given** the review dialog is shown
**When** the user cancels
**Then** `_registerNewSite` is not called
**And** `_webViewModels` is unchanged

#### Scenario: Deep-link site does not take the screen

**Given** the user accepts the review dialog for a deep-link payload
**When** `_registerNewSite(model, activate: false)` runs
**Then** the model is appended to `_webViewModels` and persisted
**And** `activate` is NOT called, so the currently-visible site
stays visible

#### Scenario: Link handling off drops the QR deep link

**Given** `linkHandlingEnabled` is false
**When** a `webspace://qr/` URL arrives
**Then** it is dropped with the same "link handling disabled" log line as
any other inbound URL
**And** `SiteSettingsQrCodec.decode` is not reached

---

### Requirement: QR-009 - Nested Secrets Are Stripped on Decode

`includedKeys` whitelists **top-level** keys only, so the
`proxySettings` object is passed through unexamined. `decode` SHALL
rebuild `proxySettings` without a `password` entry.

The QR-003 table's claim that the password never rides a payload holds
for senders using this app's encoder. It does not bind a hand-crafted
payload, and `UserProxySettings.fromJson` reads `json['password']` — so
without this step a printed code could install a proxy password on the
receiver's new site and route its traffic through an authenticated proxy
the attacker controls.

#### Scenario: Hand-crafted password is dropped

**Given** a payload whose `proxySettings` is
`{type: 3, address: "attacker.example:1080", username: "u", password: "hunter2"}`
**When** `SiteSettingsQrCodec.decode` returns
**Then** the decoded `proxySettings` has no `password` key
**And** `address` and `username` survive (they are named in the QR-008
review dialog)
**And** `UserProxySettings.fromJson(decoded['proxySettings']).password`
is null

---

### Requirement: QR-007 - A Wrong-Typed Field Reads As Absent

The codec SHALL reject only a payload without `initUrl` at decode time;
other carried keys pass through. A QR another WebSpace install made has
the right types, but a hand-made one need not: `WebViewModel.fromJson`
SHALL read each carried key by its type, so a value of another JSON type
leaves the field as a QR without the key would, and nothing throws.

#### Scenario: Wrongly-typed numeric field reaches fromJson

**Given** a `webspace://qr/site/v1/...` URL whose decoded JSON conforms
to QR-001 / QR-004 (well-formed prefix, gzip, JSON, non-empty `initUrl`)
but contains, e.g., `"spoofLatitude": "abc"` (string where a `num?` is
expected)
**When** `SiteEditingController.addSite` consumes the result and calls
`WebViewModel.fromJson(SiteSettingsQrCodec.hydrateForFromJson(decoded), stateSetter)`
**Then** the site is built with no spoofed latitude
**And** nothing throws, where an earlier `as num?` cast raised an
unhandled `TypeError`

#### Scenario: Every carried key

**Given** a QR carrying one key of `SiteSettingsQrCodec.includedKeys` with
a string, a number, a boolean, an object or an array
**When** the receiver builds the site from it
**Then** the field holds a value of the kind sent (normalised where the
field normalises one, as a zoom clamps), or the value a QR without the
key gives it

#### Scenario: Wrongly-typed enum-like string falls back silently

**Given** a decoded payload whose `locationMode` or `webRtcPolicy`
string does not match any enum value name
**When** `WebViewModel.fromJson` reads the field
**Then** the field falls back to its default (`LocationMode.off` /
`WebRtcPolicy.defaultPolicy`) instead of throwing — the
`firstWhere(orElse: ...)` shape in `fromJson` already handles this
class of mismatch gracefully, distinct from the typed-cast case above.

---

## Data Model

No new persisted fields. The QR is a transient JSON projection of the
existing `WebViewModel` config surface. Two helper sets define the
projection:

- `SiteSettingsQrCodec.includedKeys` — the whitelist that rides the wire,
  the keys of every `SiteField` whose `qr` is `QrShare.carried`; every
  other field is withheld, and each one must say which

`hydrateForFromJson` is the receiver-side helper that pads the stripped
subset with the empty placeholders `WebViewModel.fromJson` requires
(currently just `cookies: []`).

---

## Files

### Added
- `lib/services/site_settings_qr_codec.dart` — encode/decode, whitelist,
  hydrate helper
- `lib/screens/site_settings_qr.dart` — Share QR dialog (sender),
  paste-fallback dialog (receiver), platform-aware apply entry point
- `lib/screens/site_settings_qr_scanner.dart` — flutter_zxing camera
  scanner screen (Android/iOS only)
- `test/site_settings_qr_codec_test.dart` — codec round-trip + secret
  stripping + drift coverage

### Modified
- `lib/screens/add_site.dart` — URL field suffix icon is the QR scanner;
  `_addByQr` pops `{qrSettings: <decoded>}` for `SiteEditingController.addSite` to consume
- `lib/main.dart` — `SiteEditingController.addSite` branches on `qrSettings`; the QR path
  uses `WebViewModel.fromJson(SiteSettingsQrCodec.hydrateForFromJson(...), stateSetter)`
  behind `DialogSiteEditingPrompts.reviewQrSettings` (QR-008)
- `lib/controllers/link_controller.dart` — `handleShareIntent` evaluates
  `AppPref.linkHandlingEnabled` before the `webspace://qr/` branch
- `lib/screens/settings.dart` — "Share QR" button wired to
  `showSiteSettingsQrShareDialog`, hidden for `file://` sites

---

## Manual Test Procedure

### Test: Round-trip a site between two devices (or two installs)
1. On device A, open per-site settings for an HTTPS site with a
   non-trivial config (e.g., proxy address set, language overridden,
   geo spoofing on, content blocker on).
2. Tap "Share QR".
3. On device B, open Add Site, tap the QR icon in the URL field, scan
   (or paste the URL via the fallback dialog).
4. **Expected**: A new site appears with the same proxy address,
   language, geo, content blocker setting. The proxy password is empty
   (the user must re-enter it). `siteId` is fresh. Cookies and user
   scripts are empty.

### Test: Hostile-key smuggle is dropped
1. Generate a payload outside the app whose JSON includes
   `"cookies": [...]` alongside `"initUrl"`.
2. Paste it into the Add Site QR fallback dialog.
3. **Expected**: The site is created from the legitimate keys; no
   cookie shows up under per-site settings → cookies.

### Test: Forward-incompatible version is rejected
1. Construct a URL `webspace://qr/site/v999/<any>`.
2. Paste it.
3. **Expected**: Inline error "Not a valid WebSpace site-settings QR.";
   dialog stays open.

### Test: Share QR hidden on file-import sites
1. Add a site via "Import file" (any local HTML).
2. Open per-site settings for the imported site.
3. **Expected**: No "Share QR" button is shown.

### Test: Share dialog dismisses after Copy / Share
1. Open Share QR for any HTTPS site.
2. Tap "Copy".
3. **Expected**: Dialog closes; snackbar "Copied to clipboard" appears.
4. Reopen Share QR, tap "Share".
5. **Expected**: OS share sheet appears; dialog closes underneath.
