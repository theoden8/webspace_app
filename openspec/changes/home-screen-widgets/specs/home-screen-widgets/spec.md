## ADDED Requirements

### Requirement: HSW-001 - The Widgets Read One Snapshot

The home screen widgets on Android and iOS SHALL draw only from a snapshot the app writes: its sites with what a widget draws of each, its webspaces, the search sites with the default first, the webspace on screen, and its palettes. No archived site, and no archived webspace, SHALL be in it; an incognito site SHALL be in it as any other, since incognito keeps a site's data from outliving a run, not its place among the user's sites. The app SHALL write it after a save of the sites, the webspaces or the theme, after the default search site changes, and whenever the app leaves the screen.

#### Scenario: An archived site stays off the home screen, an incognito one does not

- **GIVEN** an incognito site and a site in an open archive
- **WHEN** the app writes the snapshot
- **THEN** the archived site is in none of its sites, its webspaces or its searches
- **AND** the incognito site is in each, as any other site

### Requirement: HSW-002 - Two Kinds of Widget

On Android the app SHALL offer one widget, Webspace, which the user resizes: a webspace's folder in one cell, opening its folder panel (HSW-004), a search bar across a row, and from two rows the bar over every webspace's folder, scrolling past what its height holds. A folder whose sites fit in the widget at its size SHALL open in the widget itself, as a card of its sites growing once from the folder's column over the folders, which stay behind it dimmed; a tap on them or on the card's back arrow SHALL close it, the card shrinking back into that column and the dim fading, the reverse of its opening. A folder whose sites do not fit SHALL open its folder panel (HSW-004); each folder decides for itself, so one too large for the widget sends no other to the panel. The folders and an open webspace's sites SHALL each lay out by the widget's layout, Automatic, Grid or List, picked in the widget and in its settings, Automatic packing them as the app's library does (WEBSPACE-015). A tap on a site SHALL open the app on it as a pinned shortcut does (HS-006), carrying no tile id to rebind.

#### Scenario: The widget resized

- **GIVEN** a Webspace widget placed as a bar
- **WHEN** the user resizes it to one cell, then to two rows
- **THEN** it shows the folder of the webspace picked in its settings, then the bar over the webspaces' folders, with the same search site

#### Scenario: A folder opened in a tall search widget

- **GIVEN** a search widget whose folders include one with more sites than the widget holds
- **WHEN** the user taps a folder whose sites fit, then a site in it
- **THEN** the widget shows that webspace's sites, then the app opens on the site
- **AND** a tap on the larger folder opens its panel

#### Scenario: The search widget's layout picked in the widget

- **GIVEN** a search widget over its folders, laid out Automatic
- **WHEN** the user taps its layout button twice
- **THEN** its folders show as a grid of icons, then as a list of rows

### Requirement: HSW-003 - The Search Screen

On Android a tap on the widget's search bar SHALL open a panel over the home screen with the keyboard up, which a tap outside closes, and which offers the user's sites whose name or host contains what is typed, and hands the text to the app as a `webspace://search` link (HSW-007). On iOS, where a widget takes no typing, a tap on its search SHALL open the app's own search, a screen of its own rather than a sheet over the site on screen, its field over the same sites, with a search in the default search site, which the user can change to any other of their search sites there, and going to what was typed offered when it is an address. The screen SHALL suggest nothing outside the user's own sites and SHALL keep nothing of what was typed.

#### Scenario: Typing a site's name

- **GIVEN** a site named GitHub
- **WHEN** the user types `git`
- **THEN** GitHub is the first row, and Enter opens it

#### Scenario: The search of an iOS widget

- **GIVEN** an iOS Webspace widget
- **WHEN** the user taps its search field
- **THEN** the app opens its own search over the user's sites with the keyboard up, not a search site's page

### Requirement: HSW-004 - The Folder Panel

A tap on a webspace folder SHALL open that webspace's sites in a panel over the home screen, with the other webspaces a tap away and a search field above them that searches as the search screen does (HSW-003), in the panel itself. A tap outside the panel SHALL close it.

#### Scenario: Switching webspaces in the panel

- **WHEN** the user taps another webspace's name in the panel
- **THEN** the panel shows that webspace's sites

#### Scenario: Searching in the panel

- **WHEN** the user types in the panel's field
- **THEN** the panel's sites give way to what the search screen would show for it, and Enter opens the first

### Requirement: HSW-005 - A Widget's Choices

Each widget SHALL take its own choices, asked as it is placed and again from the launcher: the webspace it shows, the site it searches in, its layout, and its colours (follow the app, light, dark, or the wallpaper's on Android 12 and later), as its kind asks. A choice to follow the app SHALL track the app's value as it changes. A removed widget's choices SHALL be forgotten, and a tap that reaches it after it was removed SHALL keep none.

#### Scenario: Two search widgets, two engines

- **GIVEN** one search widget set to DuckDuckGo and one to Wikipedia
- **WHEN** the user searches from each
- **THEN** each search runs in its own site

#### Scenario: A tap that arrives after the widget is gone

- **GIVEN** a search widget whose layout button was just tapped
- **WHEN** the user removes the widget before the tap reaches it
- **THEN** nothing of the widget is kept

### Requirement: HSW-006 - Nothing Private on the Home Screen

The widgets' screens SHALL be withheld from capture while the app-wide screenshot block is on (SCREENBLOCK-002). The snapshot SHALL be written only by the app's own engine, never in demo mode.

#### Scenario: Screenshot block

- **GIVEN** the app-wide screenshot block on
- **WHEN** the search screen opens
- **THEN** it is withheld from screenshots

### Requirement: HSW-007 - The App Decides What a Widget's Tap Does

Every tap on a widget SHALL enter the app as a `webspace://` link the snapshot spells out (a site, a webspace, or a search with what was typed and its site), and one Dart engine SHALL decide what it does: a site opens as a shortcut does (HS-006); a search runs in the picked site, else opens an address by the URL bar's rule, else runs in the default search site. A widget link SHALL be followed even with link handling off, never in a kiosk lock, and never to an archived site.

#### Scenario: An address typed in a widget

- **GIVEN** a search widget set to no site
- **WHEN** the user types `example.org/x`
- **THEN** the app opens `https://example.org/x` as a shared link

#### Scenario: Words typed in a widget set to a site

- **GIVEN** a search widget set to Wikipedia
- **WHEN** the user types `example.org`
- **THEN** the app searches Wikipedia for it

### Requirement: HSW-008 - One Snapshot, Three Readers

The snapshot SHALL be one JSON format with a version, written by the Dart engine and read by the Android and the iOS widgets. One fixture, written by the Dart engine's test, SHALL be read by the Kotlin and the Swift readers' tests into the same facts, and a reader SHALL refuse a version it does not know.

#### Scenario: A field renamed on one side

- **GIVEN** the Dart engine writes a site's colour under a new key
- **WHEN** the tests run
- **THEN** the Dart fixture test fails until the fixture is written again, and the Kotlin and Swift tests fail until their readers follow

### Requirement: HSW-009 - The iOS Widgets

On iOS 17 and later a widget extension in the app's App Group SHALL offer one widget, Webspace, whose face follows its size: in one cell the webspace it is set to, on the Lock Screen its search or that webspace, and from a row of cells the search field over every webspace's folder, or, set in its settings to the search bar only, since iOS offers no size one row high, the bar alone at any size; on iOS 18 it SHALL also offer a Control Center control for search and one for a site. A tap on its search SHALL open the app's search (HSW-007); a tap on a folder SHALL open it in the widget, its sites growing out of the folder's column to take the whole widget, the search field included, and its back arrow SHALL close it, neither opening the app. Since a widget does not scroll, more folders, or more of an open folder's sites, than it holds SHALL turn by page arrows in it, a new page coming in from the side it was turned toward and only on a page turn, never as a folder opens or closes, and a layout button SHALL turn its folders and an open folder's sites between Automatic, Grid and List as the Android widget's does, each folder or site moving to its place in the new layout as the app's library does where the platform can move it (iOS), else cross-fading (Android), an opened folder starting at its first page and a closed one returning to the folders' page it was opened from; a tap on the folders face that lands on none of its buttons SHALL do nothing rather than open the app. On either platform, a webspace's sites that do not all fit where a widget shows them, a folder's icon or an open folder's pages, SHALL show most recently used first, the app's order kept among equals; sites that fit keep the app's order. Each snapshot written SHALL reload every widget.

#### Scenario: A folder in the Webspace widget

- **GIVEN** a medium Webspace widget showing its folders
- **WHEN** the user taps the Social folder, then its back arrow
- **THEN** the widget shows Social's sites, then the folders again, without opening the app
