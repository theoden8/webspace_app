# Installed App

## Purpose

A per-site `installedApp` switch, on by default, that makes a site run as
if it were installed on the device rather than shown in a browser: its
pages are told so through the `display-mode` media feature, and the app's
bar above the site takes the colour the site asks a browser's toolbar to
take (`<meta name="theme-color">`), as a home screen web app's does in a
browser that installs them.

Sites read `display-mode: standalone` to stop asking the user to install
their app and to switch to the layout they ship for installed copies. A
coloured bar is what makes an installed web app read as the site's own
app rather than a page inside another one.

Related: [kiosk-mode](../kiosk-mode/spec.md) and
[fullscreen-mode](../fullscreen-mode/spec.md) decide how much of the shell
a site gets; [home-shortcut](../home-shortcut/spec.md) puts it on the home
screen. This spec decides only what the site is told and how the bar is
coloured.

## Status

- **Date**: 2026-11-28
- **Status**: Implemented

---

## Requirements

### Requirement: PWA-001 - Pages Are Told They Run Installed

While a site's `installedApp` is on, every document of every webview that
runs as the site, in every frame, SHALL answer `matchMedia` queries on the
`display-mode` feature as an installed web app does: `(display-mode:
standalone)` matches, and `browser`, `minimal-ui`, `fullscreen` and any
other value do not. The rest of a query SHALL be the engine's answer, and
the list SHALL report the query the page asked as its `media`. Scripts
that answer other features of `matchMedia` (the theme shim) SHALL compose
with it in either install order.

CSS `@media (display-mode: ...)` rules are evaluated by the engine, which
no script reaches; they keep the engine's `browser` answer.

#### Scenario: A site asks whether it is installed

**Given** a site with `installedApp` on
**When** its page evaluates `matchMedia('(display-mode: standalone)').matches`
**Then** the answer is `true`
**And** `matchMedia('(display-mode: browser)').matches` is `false`

#### Scenario: The switch is off

**Given** a site with `installedApp` off
**When** its webview is built
**Then** no display-mode script is installed and the engine answers alone

---

### Requirement: PWA-002 - The Bar Takes The Site's Theme Colour

While a site's `installedApp` is on, its own webview SHALL report the
colour its top document asks for: the first `<meta name="theme-color">`
whose `media` matches (through the page's `matchMedia`, so the app's
theme decides a `prefers-color-scheme` one) and whose content is a colour,
once the document is parsed and again each time the page changes it. A
frame's colour is not reported, and a popup or nested screen reports
none. The app bar over the site SHALL take that colour, opaque, with
black or white ink, whichever contrasts more, and the status bar's icons
following the bar's brightness. A page that asks for no colour SHALL leave
the app's own bar.

The colour last reported SHALL be kept on the site, so the bar is
coloured before the next launch's first page loads, except for an
incognito site, which keeps it in memory only.

#### Scenario: A page asks for a colour

**Given** a site with `installedApp` on is on screen
**When** its page declares `<meta name="theme-color" content="#1a73e8">`
**Then** the app bar is `#1a73e8` with white ink

#### Scenario: The page changes its colour

**Given** the bar shows a site's colour
**When** the page replaces its theme-color meta, or removes it
**Then** the bar takes the new colour, or returns to the app's own

---

### Requirement: PWA-004 - Tracking Protection Keeps The Answer Consistent

Under Tracking Protection, an installed-app site's pages SHALL be told they
run installed (PWA-001) only when the browser the site's user agent names
could have installed it: the webview's own user agent, any Chromium browser,
Safari (Home Screen and Dock), and Firefox on Android. A user agent naming
desktop Firefox, or an engine the classifier cannot name, SHALL leave the
engine's own answer, so a site never sees an installed app its claimed
browser could not have made. The switch keeps its stored value, the bar
keeps the site's colour (PWA-002), which the site never sees, and the
Behaviour row SHALL say that the site is not told. Without Tracking
Protection the switch alone decides.

#### Scenario: Desktop Firefox under Tracking Protection

**Given** a site with `installedApp` on, Tracking Protection on and a desktop Firefox user agent
**When** its webview is built
**Then** no display-mode script is installed
**And** the theme-colour watcher still is

#### Scenario: The webview's own user agent under Tracking Protection

**Given** a site with `installedApp` on, Tracking Protection on and no user agent of its own
**When** its page evaluates `matchMedia('(display-mode: standalone)').matches`
**Then** the answer is `true`

---

### Requirement: PWA-005 - The Site's Manifest Is Read For Its Colours

While a site's `installedApp` is on, its own webview SHALL read the web app
manifest its top document links (`<link rel="manifest">`): only when the
document and the manifest are both on the site's domain and over http(s),
at most once per manifest per webview, at most 64 KiB, fetched through the
site's proxy and blockers as its icons are. Of the manifest, only
`theme_color` and `background_color` SHALL be taken, opaque; a manifest that
names neither clears what the site held, and a fetch that brings nothing
leaves it. The colours SHALL be kept with the site and carried by a backup
but not a QR share, and an incognito site SHALL keep them in memory only. A
frame's manifest is not read; a popup, a nested screen, a background check
and a tab of the site that runs as another site read none, so one site's
manifest never colours another.

#### Scenario: A page links its site's manifest

**Given** a site with `installedApp` on
**When** its page links `/app.webmanifest` naming `"theme_color": "#1a73e8"`
**Then** the site keeps `#1a73e8` as its manifest's theme colour

#### Scenario: A manifest off the site

**Given** a site at `mail.example.com`
**When** its page links a manifest on `cdn.other.net`
**Then** nothing is fetched

---

### Requirement: PWA-006 - The Bar Falls Back To The Manifest's Colour

While no page has asked for a colour (PWA-002), an installed-app site's bar
SHALL take its manifest's `theme_color`, as an installed web app's does; a
page's own colour wins whenever it asks for one.

#### Scenario: A page without a theme-color meta

**Given** a site whose manifest names `#1b5e20` and whose page asks no colour
**When** it is on screen
**Then** the app bar is `#1b5e20`

---

### Requirement: PWA-007 - The Manifest's Background Until A Page Shows

When a site whose manifest names a `background_color` runs as an installed
app, that colour SHALL cover its webview from the moment a new webview is
made until its first page shows (a page committed or a load ended), as an
installed web app opens on its launch screen. The cover SHALL go by itself
after three seconds, so a load that fails or stalls is never hidden, and
neither touch nor a screen reader SHALL meet it.

#### Scenario: A site opens

**Given** a site whose manifest names `background_color` `#ffffff`
**When** its webview is made and no page has shown
**Then** `#ffffff` covers the webview
**And** the cover goes once a page shows, or after three seconds

---

### Requirement: PWA-003 - One Switch, On By Default

`installedApp` SHALL be one switch on the site's Behaviour screen, on for a
site that never set it, saved with the site and carried by a backup and a
QR share. The colour a site's pages asked for SHALL be carried by a backup
but not a QR share: the receiving device learns it from the site's pages.

#### Scenario: An existing site after the update

**Given** a site saved by a build without this switch
**When** it is loaded
**Then** `installedApp` is on
