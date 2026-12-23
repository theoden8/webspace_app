# Site Editing & Page Title Display Specification

## Purpose

Users can edit site details and see automatic page title extraction instead of just URLs/domains.

## Status

- **Status**: Completed

---

## Requirements

### Requirement: EDIT-001 - Automatic Page Title Display

The system SHALL name a site, wherever its name shows, with the following
priority:

1. Custom name (user-edited, EDIT-003)
2. The title of the first page it loaded that had one (HTML `<title>`)
3. Domain (extracted from URL), the name a new site starts with

Each load's page title is kept as the active tab's title (EDIT-007). A tab
another site hosts titles only the tab.

#### Scenario: Display page title from HTML

**Given** a site is loaded with HTML `<title>Example Portal</title>`
**When** the page finishes loading
**Then** "Example Portal" is displayed in the app bar
**And** "Example Portal" is displayed in the drawer

#### Scenario: A custom name outlasts the page title

**Given** the user named a site "Work Portal"
**When** a page with `<title>Example Portal</title>` finishes loading
**Then** the site is still named "Work Portal"

---

### Requirement: EDIT-002 - Title Display Locations

A site's name, which its first titled page gives it (EDIT-001), SHALL be displayed in:
- App bar (top of screen)
- Drawer list items

The site's Settings screen is titled for what it is, not for the site.

#### Scenario: Show title in multiple locations

**Given** a site has page title "My Dashboard"
**When** the user views the app
**Then** "My Dashboard" appears in the app bar
**And** "My Dashboard" appears in the drawer list

---

### Requirement: EDIT-003 - Site Name Editing

Users SHALL be able to edit the site name (custom display name).

#### Scenario: Set custom site name

**Given** a site shows page title "Example Portal"
**When** the user opens the edit dialog
**And** changes the name to "Work Portal"
**And** saves
**Then** "Work Portal" is displayed instead of "Example Portal"

---

### Requirement: EDIT-004 - URL Editing

Users SHALL be able to edit the site URL.

#### Scenario: Change site URL

**Given** a site is configured with "https://example.com"
**When** the user opens the edit dialog
**And** changes the URL to "https://newsite.com"
**And** saves
**Then** the webview reloads with the new URL

---

### Requirement: EDIT-005 - Protocol Inference

The system SHALL infer HTTPS protocol when not explicitly specified.

#### Scenario: Infer HTTPS for URL without protocol

**Given** the user enters "example.com:8080" in the URL field
**When** the user saves the edit
**Then** the URL is interpreted as "https://example.com:8080"

#### Scenario: Preserve explicit HTTP protocol

**Given** the user enters "http://example.com"
**When** the user saves the edit
**Then** the URL remains "http://example.com"

---

### Requirement: EDIT-006 - Edit Access Points

Users SHALL be able to access the edit dialog from:
1. Clicking the title in the app bar
2. Clicking the edit icon in the drawer

#### Scenario: Open edit from app bar

**Given** a site is displayed
**When** the user taps the title in the app bar
**Then** the edit dialog opens

---

### Requirement: EDIT-007 - Title Persistence

Page titles SHALL persist across app restarts.

#### Scenario: Restore page title on restart

**Given** a site has page title "My Dashboard"
**When** the app is closed and reopened
**Then** "My Dashboard" is still displayed for that site

---

### Requirement: EDIT-008 - Custom Site Icon

Users SHALL be able to override a site's automatically fetched favicon with an
image of their own from the edit dialog, and revert to the automatic icon later.

The chosen image is normalized to PNG with a longest side of at most 256px and
stored inline on the site model (`WebViewModel.customIconPng`, base64 in JSON).
Because it lives in the model JSON it automatically rides settings backups, and
for archive-tier sites it is persisted only inside the encrypted archive slice —
no per-`siteId` plaintext file is written (ARCH-006 audit: no disk, background
scheduling, or OS-UI surface beyond the existing home-shortcut path). The field
is excluded from the QR share payload (`QrShare.withheld` on its `SiteField`):
image bytes would blow QR capacity and an icon is device-local cosmetics.
Since the icon rides backups, the stored PNG SHALL carry none of the picked
file's metadata: no EXIF, ICC profile or text chunk (where a PNG keeps XMP),
cleared by the same step as a virtual capture source's (SHARE-016).

#### Scenario: Set a custom icon

**Given** a site whose URL yields no favicon (or an unwanted one)
**When** the user opens the edit dialog, taps "Change icon", and picks a raster
image (PNG/JPEG/WebP/GIF/BMP/ICO)
**And** saves
**Then** the chosen image is shown for that site everywhere the site icon
renders (drawer list/grid, site strip, webspace detail, site dispatch)
**And** no favicon fetch is performed for those renders
**And** the icon persists across app restarts

#### Scenario: Custom icon feeds home shortcuts

**Given** a site with a custom icon
**When** the user pins the site to the Android home screen
**Then** the pinned shortcut uses the custom icon bytes instead of the fetched
favicon
**And** a shortcut pinned before the icon was picked takes it too (HS-016)

#### Scenario: A picked image's metadata stays behind

**Given** the user picks a PNG whose XMP text names their device
**When** processing runs
**Then** the stored icon has the picked image's pixels and no text, EXIF or ICC chunk

#### Scenario: Revert to the automatic icon

**Given** a site with a custom icon
**When** the user opens the edit dialog and taps the reset button
**And** saves
**Then** the custom icon is removed
**And** the automatically fetched favicon (icon-fetching spec) is displayed again

#### Scenario: Undecodable image is rejected

**Given** the user picks a file that is not a decodable raster image
**When** processing runs
**Then** the site's icon is left unchanged
**And** a snackbar explains the file could not be read

---

### Requirement: EDIT-009 - Unsaved Site Settings Warn Before Discard

The per-site settings screen SHALL NOT silently discard unsaved edits. It
SHALL compare the live form against a snapshot captured when the screen
opened (and re-captured after each successful save), and when any field
differs it SHALL intercept every route-leaving affordance (system back,
app-bar back, iOS edge swipe) with a confirmation dialog offering "Keep
editing" and "Discard".

What each Site screen (Behaviour, Network, Privacy, Permissions) edits
SHALL be one record of the settings screen (`BehaviourChoices`,
`NetworkChoices`, `PrivacyChoices`, `PermissionChoices`), held whole in
its `snapshot()` record (the `DirtyGuard` mixin,
`lib/widgets/dirty_guard.dart`), so record equality compares every
setting inside it and none can be left out. Every other form field
assigned in `_loadFromModel` (each record, the text controllers, the
language, zoom and theme, the live-location flag) MUST be registered in
`snapshot()` too, which `test/js/site_settings_dirty_snapshot.test.js`
enforces structurally (runs in CI via `npm run test:js`).
`test/site_settings_choices_test.dart` holds that each field of each record
changes the record and survives a save. Every other screen with a Save
action (the proxy library editors, the user script editor, the webspace
editor) MUST guard its edits the same way, through the same mixin.

History: [docs/bugs/006-settings-silent-discard.md](../../../docs/bugs/006-settings-silent-discard.md).

#### Scenario: Leaving with an unsaved change prompts

**Given** the site settings screen is open
**When** the user changes any setting (e.g. flips the Kiosk Mode toggle)
**And** triggers back without saving
**Then** a "Discard changes?" dialog appears
**And** "Keep editing" returns to the form with the edit intact
**And** "Discard" leaves the screen without applying the edit

#### Scenario: Leaving with no changes does not prompt

**Given** the site settings screen is open
**When** the user triggers back without editing anything (or after a save)
**Then** the screen pops immediately with no dialog

#### Scenario: New form field is dirty-tracked (regression BUG-006)

**Given** a developer adds a new per-site setting to a Site screen
**When** it is a field of that screen's choices record
**Then** the snapshot compares it with no registration step
**And** a form field the settings screen loads outside the records and
leaves out of `snapshot()` fails `test/js/site_settings_dirty_snapshot.test.js`
in CI, naming the field

---

### Requirement: EDIT-010 - Offer a Redirected Homepage

After the first successful live page load of the visible site reaches a URL that
the site's ordinary user-opened-link decision would handle as an external link,
the app SHALL offer to use the full destination URL as its homepage. The existing
navigation decision SHALL own this classification: opening a nested webview,
opening the system browser, or blocking an outbound link SHALL qualify. A URL
allowed in place, including an internal domain alias, SHALL NOT show the question.
A claimed destination that would open in a nested webview SHALL still qualify.

Save SHALL update the home address and add the destination's domain to the site's
Domain claims, preserving existing claims, including the old home's implicit
claim when no explicit claims existed.
The loaded page SHALL stay open without a reload. Cancel or dismissal SHALL
preserve both the saved homepage and claims. A default-port destination SHALL
add its base domain; a non-default port SHALL add only that exact host and port.
The existing claim validator SHALL suppress an offer that conflicts with another
site. The site identity, visibility, current URL, home address, and conflicts SHALL be rechecked after the
answer, and concurrent load callbacks SHALL show at most one question.

The app SHALL remember which domains it has offered, including declines, so a
refresh, recreated tab, or restart does not repeat the question. This prompt
history SHALL follow URL privacy for incognito and always-open-home sites and
SHALL be excluded from QR shares. Cached markup, failed loads, background sites,
and foreign tabs SHALL NOT produce the question.

ARCH-006 audit: the history rides the existing site JSON and backup path; for
archive-tier sites it stays inside the encrypted archive slice. The feature adds
no external store, background schedule, or OS-level UI.

#### Scenario: Accept the Guardian's canonical domain

**Given** a site whose home is `https://theguardian.co.uk/`
**When** its first live load finishes at `https://www.theguardian.com/uk`
**And** the user saves the homepage suggestion
**Then** `theguardian.com` is added to the existing Domain claims
**And** future links to that domain resolve to this site
**And** the saved home address becomes `https://www.theguardian.com/uk`
**And** the loaded page stays open

#### Scenario: Same-domain redirect

**Given** a site whose home is `https://theguardian.co.uk/`
**When** its first live load finishes at `https://www.theguardian.co.uk/uk`
**Then** no homepage suggestion is shown
**And** the saved homepage is unchanged

#### Scenario: Internal navigation alias

**Given** a site whose home is `https://claude.ai/`
**When** its first live load finishes at `https://www.anthropic.com/`
**And** the ordinary link decision allows that URL in place as a domain alias
**Then** no homepage suggestion is shown

#### Scenario: Dismiss once

**When** the user dismisses a redirected-homepage suggestion
**Then** the homepage and Domain claims stay unchanged
**And** the same domain is not offered again after a restart

---

### Requirement: EDIT-011 - Choose a Site's Webspaces From the Site

With Alternative design enabled (`webspaces`, WEBSPACE-019), the Edit Site
dialog SHALL list every named webspace, each marked when it holds the site.
Save SHALL put the site at the end of each webspace it joins, take it out of
each it leaves, keep every other site's place, and persist the webspaces.
Cancel SHALL change no membership. "All" is not listed: it holds every site.
In the Drawer design, the dialog SHALL list no webspaces and SHALL leave
membership to the webspace editor.

#### Scenario: Move a site between webspaces

**Given** Alternative design is on and "Alpha" is in Work only
**When** the user edits Alpha, unmarks Work, marks Reading and saves
**Then** Alpha is in Reading, after the sites already there
**And** Work keeps its other sites in their order
**And** the membership survives a restart

---

### Requirement: EDIT-012 - Add a Site Where It Belongs

With Alternative design enabled, a site SHALL be addable from the library's
home screen as well as from inside a folder, on one address line that opens in
place, not on a screen of its own: the home's add button SHALL offer adding a
site and creating a webspace, and Add Site SHALL turn the home's search field
into the line; a folder's add button SHALL open the line under the folder's
title. The new site SHALL join the named webspace whose folder it was added
from, at its end, or none from the home screen or "All", and not the selected
webspace otherwise. Add Site in the site drawer, in the sidebar and on the
the Drawer design's list SHALL close the drawer and open the same line in the
page's bottom slot, where the URL bar sits, above the keyboard, its
suggestions opening up over the page; while the line is open it SHALL stand in
for the URL bar and the list's add button, and Back SHALL close it before
anything under it. No screen of its own SHALL
remain. A site added from the
drawer or the sidebar SHALL join the webspace they list; in the Drawer design, the
selected webspace, as before.

#### Scenario: Add a site from the home screen

**Given** Alternative design is on, with webspaces Work and Personal
**When** the user taps the home's add button, chooses Add Site, types an address and presses Enter
**Then** the new site is in no named webspace
**And** the line closes and the search field is back

#### Scenario: Add a site from inside a folder

**Given** the Work folder is open
**When** the user taps its Add Site button and adds a site on the line under its title
**Then** the new site is in Work and in no other named webspace
**And** the membership survives a restart

#### Scenario: Add a site from the sidebar

**Given** Alternative design is on, with the sidebar listing the Work webspace
**When** the user taps the sidebar's Add Site button and adds a site on its line
**Then** the new site is in Work and in no other named webspace

#### Scenario: Add a site from the drawer over a site

**Given** a site is on screen with the URL bar on
**When** the user opens the drawer and taps Add Site
**Then** the drawer closes and the line opens at the bottom of the page in place of the URL bar
**And** closing the line, with its close button or Back, brings the URL bar back

#### Scenario: Add a site from the Legacy list

**Given** the Drawer design is chosen and the Work webspace is selected
**When** the user taps the list's add button and adds a site on the line
**Then** the line opened at the bottom of the page, with no screen of its own
**And** the new site is in Work

### Requirement: EDIT-013 - The Address Line Has an Add Button

While the add-site line holds an address it can add (a dotted host name, an IP
address or localhost, not a site already added), an Add button SHALL take the
place of the QR and file buttons at the line's end, and tapping it SHALL add
the address, with the keyboard up or put away. When the line holds nothing it
can add, the QR and file buttons SHALL be back.

#### Scenario: Add with the keyboard put away

**Given** the user typed `example.com` on the line and put the keyboard away
**When** the user taps the Add button at the line's end
**Then** the site `https://example.com` is added

#### Scenario: Nothing to add

**Given** the line holds a site already added, a single word, or nothing
**Then** it shows the QR and file buttons and no Add button

### Requirement: EDIT-014 - The Rail Beside the Line on a Phone

On a narrow window that docks a rail (TAB-033: a pointer or a remote drives
it) with the sidebar in use, its rail SHALL dock beside the add-site line while
the line is open, whatever the sidebar's state, and the sidebar SHALL be as it
was once the line closes. An iPhone, an iPad in portrait or a touch-only
Android phone docks no rail for the line, so its drawer never opens over one. A wide window's sidebar covers
no part of the line and SHALL stay as it was.

#### Scenario: The rail beside the line on a phone

**Given** an Android phone with a mouse attached, the sidebar in use and hidden
**When** the user opens the add-site line
**Then** the sidebar's rail docks beside the page while the line is open
**And** once the line closes the sidebar is hidden again

#### Scenario: No rail beside the line where touch alone drives a phone

**Given** an iPhone with the sidebar in use and hidden
**When** the user opens the add-site line
**Then** no rail docks beside the page, and the arrow tab opens the drawer

#### Scenario: A wide window's sidebar stays

**Given** a wide window with the sidebar open
**When** the user taps the sidebar's Add Site
**Then** the line opens at the bottom of the page and the sidebar stays open

---

## Data Model

```dart
class WebViewModel {
  String name;         // Display name (auto-updated from title)
  String? pageTitle;   // Cached page title
  String initUrl;      // Site URL (now editable)

  String getDisplayName() {
    return name; // Returns page title if available
  }
}
```

---

## Platform Support

| Feature | Android | Linux |
|---------|---------|-------|
| Page Title Display | Native API | HTML parsing |
| URL Editing | Yes | Yes |
| Protocol Inference | Yes | Yes |
| Title Persistence | Yes | Yes |
| Click-to-Edit | Yes | Yes |

---

## Files

### Modified
- `lib/web_view_model.dart` - Added pageTitle field, made initUrl editable
- `lib/platform/webview_factory.dart` - Added getTitle() to controller
- `lib/main.dart` - Edit dialog, app bar click handling
