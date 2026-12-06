## ADDED Requirements

### Requirement: HSW-001 - The Widgets Read One Snapshot

The Android home screen widgets SHALL draw only from a snapshot the app writes to its own files: its sites, its webspaces with their sites in order, the sites a search can run in with the app's default first, the webspace on screen, and its theme and accent. A site in an archive or an incognito site SHALL never be in it, and a webspace from an archive SHALL never be in it. The app SHALL write it after a save of the sites, the webspaces or the theme, after the default search site changes, and whenever the app leaves the screen.

#### Scenario: An incognito site stays off the home screen

- **GIVEN** an incognito site and a site in an open archive
- **WHEN** the app writes the snapshot
- **THEN** neither site is in its sites, its webspaces or its searches

### Requirement: HSW-002 - Six Kinds of Widget

The app SHALL offer six widgets: a search bar, a search bar over a row of a webspace's sites, a search button, the library of webspaces opened in place, one webspace's sites, and a webspace's tile. A tap on a site SHALL open the app on it as a pinned shortcut does (HS-006), carrying no tile id to rebind.

#### Scenario: A site in the library widget

- **GIVEN** the library widget with a webspace opened in place
- **WHEN** the user taps a site in it
- **THEN** the app opens on that site

### Requirement: HSW-003 - The Search Screen

A tap on a search widget SHALL open a screen with the keyboard up that offers the user's sites whose name or host contains what is typed, a search of it in the widget's search site, and, for text that reads as an address, opening that address. A search and an address SHALL enter the app as a `webspace://open` link (LIR-004). The screen SHALL suggest nothing outside the user's own sites and SHALL keep nothing of what was typed.

#### Scenario: Typing a site's name

- **GIVEN** a site named GitHub
- **WHEN** the user types `git`
- **THEN** GitHub is the first row, and Enter opens it

### Requirement: HSW-004 - The Folder Panel

A tap on a webspace tile SHALL open that webspace's sites in a panel over the home screen, with the other webspaces a tap away. A tap outside the panel SHALL close it.

#### Scenario: Switching webspaces in the panel

- **WHEN** the user taps another webspace's name in the panel
- **THEN** the panel shows that webspace's sites

### Requirement: HSW-005 - A Widget's Choices

Each widget SHALL take its own choices, asked as it is placed and again from the launcher: the webspace it shows, the site it searches in, its layout, and its colours (follow the app, light, dark, or the wallpaper's on Android 12 and later), as its kind asks. A choice to follow the app SHALL track the app's value as it changes.

#### Scenario: Two search widgets, two engines

- **GIVEN** one search widget set to DuckDuckGo and one to Wikipedia
- **WHEN** the user searches from each
- **THEN** each search runs in its own site

### Requirement: HSW-006 - Nothing Private on the Home Screen

The widgets' screens SHALL be withheld from capture while the app-wide screenshot block is on (SCREENBLOCK-002). The snapshot SHALL be written only by the app's own engine, never in demo mode.

#### Scenario: Screenshot block

- **GIVEN** the app-wide screenshot block on
- **WHEN** the search screen opens
- **THEN** it is withheld from screenshots
