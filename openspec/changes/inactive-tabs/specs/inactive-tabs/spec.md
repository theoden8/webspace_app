## ADDED Requirements

### Requirement: TAB-001 - A site owns its tabs

Each site SHALL carry an ordered list of tabs. A tab has a path-safe `id`, a
`url` inside the site's own domain (a hosted tab's is inside its host's,
LIR-018), a `title`, an optional `parentId` naming
the tab it was opened from (always a tab of the same site), `createdAt` and
`lastActiveAt`. Exactly one tab per site SHALL be active at any time;
`WebViewModel.currentUrl` and `pageTitle` SHALL resolve to the active tab's
fields. JSON without a `tabs` list SHALL synthesise one active root tab from
the legacy `currentUrl` (or `initUrl`), and serialisation SHALL omit `tabs`
while the list holds exactly that synthesised tab. The active tab SHALL be
marked inside the list (`"active": true` on its entry) rather than in a key
beside it, and a list that is present SHALL be authoritative over the
site-level `currentUrl` and `pageTitle`, which are written only for builds that
predate tabs. So one field of the wrong type drops that field alone
(BACKUP-014): an odd `pageTitle` does not retitle a tab, and an odd `tabs`
leaves the site on one tab at its `currentUrl`.

#### Scenario: Legacy site migrates to one tab

- **GIVEN** a `WebViewModel` JSON with `currentUrl: "https://github.com/notifications"` and no `tabs`
- **WHEN** it is deserialised
- **THEN** the site has one root tab whose `url` is `https://github.com/notifications`
- **AND** that tab is active
- **AND** serialising the site again omits `tabs`

#### Scenario: Two tabs persist

- **GIVEN** a site with an active tab and one parked tab
- **WHEN** the app is restarted
- **THEN** both tabs are restored with their urls, titles and parent links
- **AND** the same tab is active

---

### Requirement: TAB-002 - One container and one webview per site

Every tab of a site SHALL share the site's container and per-site posture,
except a hosted tab, which runs as its host (LIR-018). A
site SHALL have at most one live webview, bound to its active tab. A parked
tab SHALL hold no controller, no renderer and no native object; it SHALL
consist of its `SiteTab` record and, when it has navigation state worth
keeping and `persistsNavState` is true, one file
`webview_state/<siteId>.<tabId>.enc`. Tabs SHALL NOT change the number of live
webviews, and `SiteUnloadEngine` and `SiteLifecyclePromotionEngine` SHALL keep
the site as their unit.

#### Scenario: Memory pressure with many tabs

- **GIVEN** GitHub has one active tab and six parked tabs, and Mastodon's webview is the least recently used
- **WHEN** the OS signals memory pressure
- **THEN** Mastodon's webview is disposed after capturing its active tab's bytes
- **AND** GitHub's seven tabs are untouched
- **AND** the number of live webviews drops by exactly one

#### Scenario: Parked tab costs nothing in memory

- **GIVEN** a site with twenty parked tabs
- **WHEN** the site's webview is evicted
- **THEN** exactly one capture runs (the active tab's)
- **AND** no parked tab is read, written or touched

---

### Requirement: TAB-003 - A tab switch is capture, dispose, rebuild, restore

Activating a parked tab while another tab of the same site is active SHALL, in
order: capture the active tab's navigation state to `<siteId>.<activeTabId>`
when `persistsNavState` is true; read the target's saved bytes; then in one
turn, with no await between, park the active tab, make the target active,
queue the target's bytes for `onControllerCreated` when they exist, dispose the
site's webview and rebuild it. At no point SHALL two webviews exist for the
site. Switching sites SHALL NOT change any site's active tab.

A site's webview SHALL show its active tab's history. Bytes queued for a site's
next webview SHALL carry the tab they were read for, and a webview built for
any other tab SHALL drop them. A capture SHALL store a webview's bytes under
the tab the webview was built for, never under whichever tab is active when
the capture returns, and SHALL drop them when that tab closed meanwhile. A
capture whose save lands after its tab closed, or moved to another site's key
(LIR-024), SHALL remove the file it wrote.
Closing a site's last tab SHALL land it on a new tab at its home page, with an
id none of the site's tabs had: a capture of the closed tab still in flight
would otherwise land in the new tab's file. Gate: the switch, the close and the
duplicate are step tables (`TabTable.tabInputs`, `tabFlow`) printed into
`formal/activation.tla`, whose `Inv_TabShown`, `Inv_TabFiles`,
`Inv_TabFilesHosted`, `Inv_TabFilesListed`, `Inv_TabBound` and
`Inv_TabActive` TLC holds on `activation_tabs.cfg`; the tab schedules in
`test/activation_schedules_test.dart` are replayed against it.

#### Scenario: Switching tabs inside a site

- **GIVEN** GitHub's active tab T1 with history and parked tab T2 with saved state
- **WHEN** the user picks T2 in the Tabs sheet
- **THEN** T1's state is captured under `gh.T1` and T1 is parked
- **AND** GitHub's webview is disposed and rebuilt with T2's bytes queued
- **AND** the rebuilt webview restores T2's back stack
- **AND** the number of live webviews is unchanged before and after

#### Scenario: A tab closed while its site activates

- **GIVEN** GitHub is not loaded, its active tab T1 has saved state and T2 is
  parked
- **WHEN** the user opens GitHub, and closes T1 in the Tabs sheet while the
  activation reads T1's state
- **THEN** GitHub's webview is built for T2 and shows T2's history
- **AND** T1's bytes are dropped, not restored into T2

#### Scenario: A reset lands a site at home while it activates

- **GIVEN** GitHub is not loaded, its active tab T2 has saved state and T1 is
  its home tab
- **WHEN** the user opens GitHub, and a reset lands it on T1 while the
  activation reads T2's state
- **THEN** GitHub's webview is built for T1 and shows T1's history
- **AND** T2's bytes are dropped, not restored into T1

#### Scenario: Leaving a site during a tab switch

- **GIVEN** GitHub is on screen on T1 and the user picks T2, whose saved state
  is being read
- **WHEN** the user goes back to the webspace list before that read returns
- **THEN** the capture going home makes is stored under T1, whose history it
  is, and never under T2

#### Scenario: A tab moved while its capture saves

- **GIVEN** GitHub is on screen on its link tab T2, which runs as GitHub
- **WHEN** the user goes back to the webspace list, and a reroute moves T2 to
  run as Mastodon while the capture going home makes is being saved
- **THEN** the file that save wrote under GitHub's key for T2 is removed
- **AND** moving T2 back to GitHub restores no back stack from before the move

#### Scenario: A tab closed while its capture saves

- **GIVEN** GitHub is on screen on T2, with T1 parked
- **WHEN** the user closes T2 and, before the close is done, taps Mastodon, so
  the capture leaving GitHub saves T2's history
- **THEN** once both settle no file holds T2's back stack, under any key
- **AND** GitHub's webview is built for T1

#### Scenario: Switching sites leaves tabs alone

- **GIVEN** GitHub is active on tab T2 and Mastodon's active tab is M1
- **WHEN** the user taps Mastodon in the strip
- **THEN** GitHub's active tab remains T2 and its webview is not disposed
- **AND** Mastodon's webview shows M1 exactly as it did

---

### Requirement: TAB-004 - Opening a site never creates a tab

Tapping a site in the strip or drawer, a cold start, a home-shortcut tap and
a share arrival SHALL resume the site's active tab and SHALL NOT create a tab,
except that a cold start or a home-shortcut tap lands a site with Always open
Home on a tab at home (TAB-014). A tab SHALL be created only by "New tab"
(TAB-005), "Open in new tab" (TAB-006), "Duplicate tab" (TAB-010), a long press
on Back (TAB-020), a web search (LIR-030) and that landing. Home (NAV-004) SHALL act on the active tab: `initUrl` with history
cleared, no new tab.

#### Scenario: Reopening a site resumes

- **GIVEN** GitHub's active tab is a pull request and the user is on Mastodon
- **WHEN** the user taps GitHub in the strip
- **THEN** the pull request is shown
- **AND** GitHub's tab count is unchanged

#### Scenario: Home stays in the tab

- **GIVEN** GitHub's active tab is three pages deep
- **WHEN** the user presses Home
- **THEN** the same tab shows `initUrl` with no back history
- **AND** GitHub's tab count is unchanged

---

### Requirement: TAB-005 - New tab

"New tab" SHALL create a root tab at the site's `initUrl`, make it active with
an empty history, and park the previous active tab per TAB-003. A web search
(LIR-030) SHALL open its tab the same way at the search URL: as a child of the
tab searched from when it lands in the same site's tree, including as a hosted
tab (LIR-018), or as a root tab of the search site when it falls back to it.
"New tab" SHALL be reachable from the Tabs sheet header and from the overflow
menu, meaning both of them: the app bar's, and the bottom bar's when the tab
strip is shown. A long press on a strip chip is not an entry point: it already
starts the drag that reorders sites.

#### Scenario: New tab from a deep page

- **GIVEN** GitHub's active tab is a pull request
- **WHEN** the user presses "New tab" in the Tabs sheet
- **THEN** a new root tab at `https://github.com/` is active
- **AND** the pull request tab is parked with its state captured
- **AND** switching back to it restores its history

---

### Requirement: TAB-006 - Open in new tab

A long-press on a link whose URL is inside the site's domain SHALL offer "Open
in new tab", which creates a parked child tab (`parentId` = the current tab)
without navigating, and shows a snackbar offering "Switch". No webview and no
state bytes SHALL exist for the child until it is first activated. For a link
outside the site's domain that one of the user's sites can run as a tab
(LIR-032), the row SHALL be enabled, name that site ("as {site}"), and create
the parked child running as it; when several can, it SHALL ask with the
LIR-016 picker first. For any other link outside the domain the row SHALL be
shown disabled with the reason, and a tap on such a link SHALL keep opening the
nested screen as today.

The menu's "Open" row SHALL route the link exactly as a tap on it would: in
place when it is inside the site's domain, otherwise in the nested screen, or
the system browser when `externalLinksInBrowser` applies and no domain claim
covers it. Choosing "Open" is a user gesture, so a site with outbound routing
on (LIR-013) SHALL route it first, as it routes a tap (LIR-014). It SHALL NOT load a cross-domain URL into the site's own webview:
Android does not run `shouldOverrideUrlLoading` for a programmatic `loadUrl`,
so a bare load there would put the foreign page inside the site's container.

The menu SHALL also offer "Copy", which puts the link on the clipboard, and
"Share", which hands the link to the platform share sheet. Neither loads the
link, and both are enabled whatever the new-tab row says. On Android a site
without tabs keeps the menu with these rows (TAB-012).

The long press is delivered by the plugin's `onLongPressHitTestResult`
(`View.setOnLongClickListener` on Android, `UILongPressGestureRecognizer` on
iOS) filtered to `SRC_ANCHOR_TYPE` / `SRC_IMAGE_ANCHOR_TYPE` and to http(s)
targets. On iOS `disableLongPressContextMenuOnLinks` hides WebKit's own menu
for the top document's links: the fork sets `-webkit-touch-callout: none` on
them, since WebKit's menu is a context menu interaction that claims the touch
before the plugin's recognizer. An image inside a link keeps WebKit's menu,
since the hit test reports the image, not the link. The plugin exposes no macOS or Linux equivalent, so on those platforms
a tab is created from the tab list's "New tab" instead; this is a platform
reach gap, not a behaviour difference in the model. The nested screen passes no
handler: it has no tab list of its own to add to.

A parked child SHALL NOT be lost to a tab handler in flight: it waits until no
tab handler runs and joins the tree in the turn it finds none. Gate: the
child's insert, with the site it runs as and the link it follows (LIR-034), is
a step of `TabTable.tabFlow` printed into `formal/activation.tla`, held on
`activation_tabs_child_containers.cfg` and replayed from the child-tab
schedules in `test/activation_schedules_test.dart`.

#### Scenario: Open in new tab

- **GIVEN** the user is on GitHub's pull request list
- **WHEN** they long-press "#601" and choose "Open in new tab"
- **THEN** a parked child tab for #601 appears under the pull request list
- **AND** the pull request list stays on screen
- **AND** no capture, dispose or rebuild runs

#### Scenario: Open in new tab while a tab closes

- **GIVEN** GitHub is closing a tab whose saved state is still being removed
- **WHEN** the user long-presses "#601" and chooses "Open in new tab"
- **THEN** the parked child for #601 appears once the close has finished
- **AND** the closed tab stays closed

#### Scenario: Cross-domain link is not a tab

- **GIVEN** a GitHub page links to `wpewebkit.org`
- **WHEN** the user long-presses that link
- **THEN** "Open in new tab" is disabled and explains the link is outside GitHub's domain
- **AND** tapping the link opens the nested screen

#### Scenario: Open from the menu routes like a tap

- **GIVEN** a GitHub page links to `wpewebkit.org` and GitHub does not send external links to the browser
- **WHEN** the user long-presses that link and chooses "Open"
- **THEN** `wpewebkit.org` opens in the nested screen
- **AND** GitHub's webview stays on the page it was showing

#### Scenario: Open from the menu is routed like a tap

- **GIVEN** a DuckDuckGo site with outbound routing on, and a GitHub site that is the single match for `github.com`
- **WHEN** the user long-presses a `github.com` result and chooses "Open"
- **THEN** the link opens nested with the GitHub site's posture, as a tap on it would (LIR-015)

#### Scenario: Share a link from the menu

- **GIVEN** a GitHub page links to `wpewebkit.org`
- **WHEN** the user long-presses that link and chooses "Share"
- **THEN** the platform share sheet opens with `https://wpewebkit.org/`
- **AND** GitHub's webview stays on the page it was showing

---

### Requirement: TAB-007 - Back at the start of a child tab

The system back gesture at the start of a child tab's history SHALL close the
tab and activate its parent, unless the Tabs sheet jumped to it and Back goes
back where the jump came from (TAB-019). So SHALL the site menu's Back and its
key (NAV-014), which take the gesture's step through the page's history
(NAV-002) and never open the drawer or leave the app: on iOS and macOS no
system back reaches the page, so the menu's Back is the way out of a tab a
link opened in another of the user's sites (LIR-032). On a root tab at history start the gesture SHALL
remain a no-op (NAV-001). Closing a tab SHALL re-parent its children to its
parent.

#### Scenario: Backing out of a child tab

- **GIVEN** T3 was opened in a new tab from T2 and is active with no history of its own
- **WHEN** the user presses system back
- **THEN** T3 is closed and its state file removed
- **AND** T2 is active again

#### Scenario: The menu's Back backs out too

- **GIVEN** a link on DuckDuckGo opened in GitHub as a child tab, on iOS, with no history of its own
- **WHEN** the user taps Back in the site menu
- **THEN** the GitHub tab is closed and DuckDuckGo's tab is active again

#### Scenario: Closing a parent keeps its children

- **GIVEN** tabs A -> B -> C (each opened from the previous)
- **WHEN** the user closes B
- **THEN** C's parent becomes A
- **AND** C is still listed

---

### Requirement: TAB-008 - The tree

The Tabs sheet SHALL be reachable from the app bar square showing the site's
tab count and by tapping the active site's chip in the strip, SHALL offer "New
tab", and SHALL list tabs as a tree in creation order,
indented by depth, with a collapse chevron on nodes that have children, each
tab's load state shown per TAB-011, and close and close-subtree actions. Collapsing a
tab SHALL hide its whole subtree and SHALL say how many tabs that is. A close
or close-subtree SHALL leave the sheet up, its rows redrawn once the close has
landed; opening a tab, "New tab" and web search SHALL dismiss it. A close
asked from the sheet while a tab change is running SHALL wait for it to end
and then run, rather than be dropped as busy.

Where more than one site is shown, the sheet SHALL also offer an "All sites"
scope listing every site's tree under its own heading, a site with one tab
as one row (TAB-021). That scope is the
whole-app tab view; the drawer, which lays sites out as a grid of tiles rather
than a list of rows, SHALL carry only the count. Strip chips and drawer tiles
SHALL show a count pill when a site has more than one tab, and nothing when it
has one, so a user who never opens a second tab sees no new chrome. A locked
kiosk shell (KIOSK-002) SHALL hide all of these.

#### Scenario: Count pill

- **GIVEN** GitHub has four tabs and Mastodon one
- **THEN** GitHub's chip shows "4" and Mastodon's shows no pill

#### Scenario: Collapse a subtree

- **GIVEN** tab A has one child, which itself has one child
- **WHEN** the user taps A's chevron
- **THEN** both descendants are hidden, not just the direct child
- **AND** A's row says two tabs are hidden
- **AND** the tabs themselves are unchanged

#### Scenario: Closing tabs from the sheet

- **GIVEN** GitHub has three tabs and its Tabs sheet is open
- **WHEN** the user closes one tab, then another before the first close has landed
- **THEN** the sheet stays open and both tabs leave its list, in that order
- **AND** GitHub's title in the sheet says one tab
- **AND** a tap on the remaining tab then dismisses the sheet and shows it

#### Scenario: One loaded tab per loaded site

- **GIVEN** two loaded sites, each with tabs, and the sheet in its "All sites" scope
- **THEN** exactly one row per site is drawn at full strength, its active tab
- **AND** every other row is faded as stored (TAB-011)

---

### Requirement: TAB-009 - Tabs under per-site features

Tabs SHALL follow the owning site's feature posture. Incognito and Always
open Home both drop `currentUrl` but keep the tab list, so the site lands on a
tab at home without closing the others (TAB-014); their tab URLs reach
plaintext preferences as any other site's do. What a restart wipes for an
incognito site is its container and every tab's back stack (INC-002, INC-005,
INC-008). An
archive-tier site's
tabs ride the archive's encrypted state with no state bytes on disk, come
back exactly as sealed when the archive opens (ARCH-012), and app-tier
persistence is byte-identical whether or not archives hold tabs
(ARCH-001/006); the site QR share never carries tabs; settings backup carries
`tabs` but never state bytes; deleting a site removes every
`webview_state/<siteId>.*.enc`.

#### Scenario: Incognito relaunch

- **GIVEN** an incognito Wikipedia site with two parked tabs
- **WHEN** the app is killed and relaunched
- **THEN** both parked tabs are still listed, and Wikipedia lands on a tab at `initUrl`
- **AND** its container was wiped, and no `webview_state/<siteId>.*.enc` file exists

#### Scenario: Always open Home relaunch

- **GIVEN** a Mastodon site with Always open Home and tabs, active on a post, with one parked tab
- **WHEN** the app is cold-started
- **THEN** Mastodon shows a new tab at `initUrl` with no history
- **AND** the post and the parked tab are still listed
- **AND** the persisted JSON carries the tab list but no site-level `currentUrl`

---

### Requirement: TAB-010 - Duplicate tab

"Duplicate tab" SHALL copy the site's active tab into a new tab placed directly
after it and its subtree, with the same `url`, `title` and `parentId`, so the
copy is the source's next sibling. When the site persists navigation state,
the copy SHALL receive the source's back/forward state under its own key: the
live webview's capture when the site is loaded, else the source's saved bytes.
The copy SHALL open parked, as "Open in new tab" does (TAB-006): the page on
screen stays, no webview is built or disposed, and a snackbar offers "Switch".
It SHALL be reachable from a long press on either refresh button; neither
overflow menu SHALL offer it.

#### Scenario: Branching off a page

- **GIVEN** GitHub's active tab is three pages into a pull request
- **WHEN** the user long-presses refresh
- **THEN** a parked tab for the same page appears right after it in the tree
- **AND** the pull request stays on screen with no reload
- **AND** opening the copy restores the same three-page history, after which the two tabs navigate independently

#### Scenario: Incognito copy has no history

- **GIVEN** an incognito site
- **WHEN** the user duplicates its tab
- **THEN** the copy has the same URL and no state file is written

---

### Requirement: TAB-011 - Tab load state follows the site load policy

Whether a tab is loaded SHALL be decided by the existing site load policy
(lazy loading, the `kMaxLoadedSites` LRU cap, the memory-pressure cascade of
`SiteLifecyclePromotionEngine`, retention priorities), with the site as its
unit per TAB-002: a tab is loaded exactly when it is the active tab of a site
that holds a webview. No rule specific to tabs SHALL load or unload anything.
The tab list SHALL show that state on every row by strength alone, as a browser
fades an unloaded tab: a loaded tab at full strength, whether its site is on
screen or backgrounded (its webview resident but paused), and every other tab
faded, since opening it reloads its page. The tab on screen SHALL also carry the
selected-row highlight. No text label SHALL be drawn for the state; a screen
reader SHALL be told it in words instead. A tab switch on a loaded site SHALL return the
site to the `resident` tier, because the rebuilt webview is fresh.

#### Scenario: The policy unloads, the list shows it

- **GIVEN** Mastodon is loaded in the background and its active tab is drawn at full strength
- **WHEN** memory pressure disposes Mastodon's webview
- **THEN** the next time the tab list opens, every Mastodon tab is faded
- **AND** no tab of any other site changes state

#### Scenario: A switch resets the tier

- **GIVEN** GitHub is on screen at the `cacheCleared` tier
- **WHEN** the user switches to another of its tabs
- **THEN** GitHub is at the `resident` tier with one webview

---

### Requirement: TAB-012 - Tabs are not experimental

Tabs SHALL be reachable with developer mode on or off; whether a site has them
is its own choice under TAB-013 alone. They shipped first behind developer mode
and an Experimental **Site tabs** switch (DEVTOOLS-011), off by default; they
graduated, and the switch and its pref (`experimentalSiteTabs`, written by
v0.3.3 to v0.3.5 and no longer read) went with it.

While a site's tabs are off, it SHALL behave as it did before tabs existed: the app
bar SHALL show no tab count, a tap on the active site's chip SHALL do nothing,
the overflow menus SHALL NOT offer "New tab", a long press on a refresh button
SHALL do nothing, a long press on a link SHALL offer no "Open in new tab" row,
system back at the start of a page SHALL keep NAV-001 even in a tab opened from
another, and no chip or tile SHALL show a count pill. Every way into tabs SHALL
return before acting, not only hide its button.

The link menu itself stays on Android, without that row: Android's WebView has
no link menu of its own, so without the app's there would be no way to open,
copy or share a link from a long press. On iOS the app SHALL show no link menu
for such a site, and WebKit's own link menu shows instead.

Turning a site's tabs off SHALL NOT delete or rewrite them. The site keeps
showing its active tab, its other tabs stay stored under TAB-009's rules, and
turning tabs back on shows them again.

#### Scenario: Tabs need no developer mode

- **GIVEN** a fresh install with developer mode off
- **WHEN** the user adds a site and opens it
- **THEN** the app bar shows its tab count and the menu offers "New tab"
- **AND** App settings has no Site tabs switch

#### Scenario: The old switch is not read

- **GIVEN** a device that stored `experimentalSiteTabs` off, and a site with Tabs on
- **WHEN** the app starts
- **THEN** the site has tabs

#### Scenario: A site without tabs still shares a link on Android

- **GIVEN** GitHub's Tabs switch is off, on Android
- **WHEN** the user long-presses a link
- **THEN** the link menu offers Open, Copy and Share, and no "Open in new tab"

#### Scenario: Turning tabs off keeps them

- **GIVEN** GitHub has four tabs and its third is active
- **WHEN** the user turns GitHub's Tabs switch off
- **THEN** GitHub shows its third tab with no tab count or count pill
- **AND** after its Tabs switch is back on, all four tabs are listed again

---

### Requirement: TAB-013 - A kiosk site has no tabs

Kiosk mode makes a site an app: one page, handed to someone through its
shortcut. Tabs make it a browser. A site SHALL be one or the other. Full screen
mode only hides the shell and SHALL NOT turn tabs off.

Each site SHALL carry a `tabsEnabled` choice, on by default, written to the
site's JSON only when off, and carried by settings backup and the site QR share
like `kioskMode`. Tabs SHALL be in effect for a site only while its
`tabsEnabled` is on and its `kioskMode` is off (`effectiveTabsEnabled`). While
they are not in effect for a site, that site SHALL behave as TAB-012 describes
for tabs off, every way into its tabs SHALL return before acting, and the tab
list's "All sites" scope SHALL leave the site out. Other sites are unaffected.

The Behaviour screen (BEHAV-005) SHALL show the effective value. Turning Tabs
on SHALL turn Kiosk mode off. Turning Kiosk mode on SHALL show Tabs off without
changing the stored `tabsEnabled`, so turning it back off restores tabs.
Turning Tabs off SHALL leave Kiosk mode as it is. No way of turning a site's
tabs off SHALL delete or rewrite them (TAB-012).

#### Scenario: A new site has tabs

- **WHEN** the user adds a site
- **THEN** its Tabs switch is on and the app bar shows its tab count

#### Scenario: A kiosk site has no tabs

- **GIVEN** GitHub has three tabs and Kiosk mode on, and Mastodon has two tabs
- **WHEN** WebSpace is opened normally and GitHub is shown
- **THEN** GitHub shows no tab count, no "New tab", no count pill, and a long press on a link offers no "Open in new tab"
- **AND** Mastodon's "All sites" tab list does not list GitHub
- **AND** Mastodon's tabs work as before

#### Scenario: Turning tabs on turns kiosk off

- **GIVEN** a site with Kiosk mode and Full screen mode on
- **WHEN** the user turns Tabs on in its Behaviour screen
- **THEN** Kiosk mode is off and Full screen mode is still on

#### Scenario: Leaving kiosk mode gives tabs back

- **GIVEN** a site with four tabs, Tabs on, and Kiosk mode turned on
- **WHEN** the user turns Kiosk mode off
- **THEN** Tabs reads on and all four tabs are listed again

#### Scenario: A full-screen site keeps its tabs

- **GIVEN** a site with two tabs and Full screen mode on
- **THEN** its Tabs switch reads on and its tabs are listed

---

### Requirement: TAB-014 - Where a site with tabs lands

A cold start and a home-shortcut tap, warm or cold, are fresh entries to a
site. For a site whose tabs are in effect (TAB-013), Always open Home SHALL
decide where it lands:

- **Off**: on the tab it was on, with that tab's history (HS-006).
- **On** (incognito implies it, AOH-005): on a tab at home. When the active tab
  is at `initUrl` the site SHALL stay on it and SHALL NOT open a tab. Otherwise
  it SHALL switch to the most recently used parked tab at `initUrl`, or when
  there is none open a new root tab there. The tab it was on SHALL be parked
  with its state, as for "New tab" (TAB-005), never closed or sent home.

A URL is at `initUrl` when it differs only by an http to https upgrade, host
case, a trailing slash or a fragment. A tab is at home when its URL is at
`initUrl`, or at the page a fresh load of `initUrl` in that tab first showed
after its server redirects, while `initUrl` is still the address that load
started from: a login page that forwards to the dashboard leaves its tab at
home on the dashboard, and a later link off the dashboard does not. A page
that moves itself by script after it has loaded is not followed. The same rule SHALL apply to every flagged
site AOH-004 resets on a shortcut tap, and an offscreen site landed this way
SHALL NOT change whether the app is in full screen. A cold start lands an Always
open Home site when it is loaded, before any webview exists (AOH-002). A site
whose tabs are not in effect keeps AOH-001 to AOH-004 as written: with Always
open Home on, its active tab is sent home in place.

#### Scenario: A shortcut resumes the last tab

- **GIVEN** a GitHub site with tabs and Always open Home off, last on a pull request
- **WHEN** the app is cold-launched from GitHub's shortcut
- **THEN** GitHub shows the pull request with its history
- **AND** no tab is created

#### Scenario: Always open Home opens a tab at home

- **GIVEN** a bank site with tabs and Always open Home on, last on an account page
- **WHEN** the user taps its shortcut while the app is running
- **THEN** the bank shows a new tab at `initUrl`
- **AND** the account page is still listed as a parked tab with its history

#### Scenario: Already home

- **GIVEN** a bank site with tabs and Always open Home on, whose active tab is at `https://bank.example` and whose `initUrl` is `https://bank.example/`
- **WHEN** the app is cold-started
- **THEN** the bank stays on that tab and its tab count is unchanged

#### Scenario: A home page that redirects

- **GIVEN** a bank site with tabs and Always open Home on, whose `initUrl` `https://bank.example/` forwards a signed-in user to `https://bank.example/dashboard`, and whose active tab loaded `initUrl` and landed there
- **WHEN** the user taps its shortcut, and later the app is cold-started
- **THEN** the bank stays on the dashboard tab both times and its tab count is unchanged

#### Scenario: A home tab is reused

- **GIVEN** a bank site with Always open Home on, active on an account page, with a parked tab at `initUrl`
- **WHEN** the user taps its shortcut
- **THEN** the parked home tab becomes active and no tab is created

---

### Requirement: TAB-015 - Drag to reorder and nest

A long press on a row of the Tabs sheet SHALL lift that tab with its whole
subtree, and a drop SHALL move them within the same site's tree through the
pure engine operation `TabLifecycleEngine.drop(tabs, tabId, drop)`:

- in the top quarter of another row, the tab SHALL become that row's sibling
  just before it;
- in the middle half, the tab SHALL become that row's last child;
- in the bottom quarter, the tab SHALL become the row's first child when the
  row's children are showing, and otherwise its sibling just after its whole
  subtree;
- past a site's last row, the tab SHALL become that site's last root.

While a drag is over a row the sheet SHALL show where the tab would land: a
line at the landing depth for a sibling or first child, an outline for a last
child. A drop on the dragged tab or inside its own subtree SHALL be refused
and change nothing. A drop on another site's row, past its last row, on its
heading, or on a one-tab site's row (TAB-021) SHALL move the tab and its subtree there as
"Move to site..." does (LIR-025), where LIR-025 offers that site, and then
place it as a drop in that tree would (a heading or a one-tab site's row:
its last root);
where LIR-025 does not offer the site, the drop SHALL be refused and change
nothing. A drop into a collapsed row SHALL expand it so the moved tab stays
in view. Holding a drag near the list's top or bottom edge SHALL scroll it.

A move SHALL change only `parentId` and list positions, as LIR-026's
`reparent` does: no webview is rebuilt, and no host, URL, state key or active
tab changes. The new tree SHALL be persisted. A tap on a row SHALL still open
the tab.

#### Scenario: Nest a tab

- **GIVEN** GitHub tabs A, B and C, each a root
- **WHEN** the user long-presses C and drops it on the middle of A's row
- **THEN** C is A's child, listed under A and indented
- **AND** no webview is rebuilt and the tab on screen is unchanged

#### Scenario: Reorder siblings

- **GIVEN** GitHub tabs A, B and C, each a root
- **WHEN** the user drops C on the top edge of A's row
- **THEN** the order is C, A, B, all still roots

#### Scenario: A tab cannot land in its own subtree

- **GIVEN** GitHub tab A with child B
- **WHEN** the user drags A over B's row
- **THEN** no landing is shown and the drop changes nothing

### Requirement: TAB-016 - Drag a site heading to reorder sites

In the Tabs sheet's All sites view, a long press on a site's heading SHALL
lift the site, and a drop on another site's heading SHALL put the site in that
one's place: above it when dragged up, below it when dragged down, the rule the
drawer grid and the site strip follow. The move SHALL be the same reorder those
make (`_reorderSite`), so all three show one order: a named webspace's
`siteIds` order, or the global site order in "All". It SHALL be offered only
where they offer it, and SHALL be refused while a tab is being opened,
created or closed.

While a drag is over a heading the sheet SHALL draw a line on the side the site
would land. Reordering "All" renumbers sites, so the host SHALL hand the sheet
its sites afresh, and every row SHALL then open, close and move tabs of the
site it shows. A site's tabs SHALL move with its heading, and no tab, webview
or active site SHALL change.

#### Scenario: Move a site up

- **GIVEN** the All sites view lists GitHub, Mastodon and Wikipedia
- **WHEN** the user long-presses Wikipedia's heading and drops it on GitHub's
- **THEN** the sites are listed Wikipedia, GitHub, Mastodon, each with its tabs
- **AND** the drawer and the site strip show the same order

#### Scenario: The rows follow the new numbering

- **GIVEN** the "All" webspace, GitHub on screen, and Wikipedia moved above it
- **WHEN** the user taps one of GitHub's tabs
- **THEN** that tab of GitHub opens, not a tab of the site now in GitHub's old
  position

---

### Requirement: TAB-017 - A site's tabs in other sites' trees

The Tabs sheet's This site view SHALL be the list of the site on screen: the
slot's own site, whose tree comes first whatever the tab on screen runs as,
a hosted tab included (LIR-018). Its header, count and New tab SHALL be that
site's, so the header counts what the app bar's tab count does.

After that site's own tree, the view SHALL list the trees of other sites
that hold the containers of the current branch: the sites that the tab on
screen, the tabs above it up to its root, and every tab opened below it run
as. A tab in another tree runs as another site when a link or a search opened
it there (LIR-030, LIR-032, LIR-034). It SHALL look in the tree of every site
with tabs, whether or not the current webspace shows that site; the All sites
view SHALL still head only the sites the webspace shows. Each other tree
SHALL come under a heading naming its site ("In GitHub"), marked with that
site's colour (TAB-018), ordered by the first container of the branch it
holds, from the root down, then in the order the drawer lists sites.

Each other tree SHALL show, at their depth in the whole tree, its tabs that
run as one of those containers with their subtrees whole, whatever their own
descendants run as, and the tabs above them; together these are its
branches. When the other trees hold more than five branches in all, only the
container of the tab on screen SHALL be followed. The rest of each tree SHALL
be folded into one line saying how many tabs it holds ("3 more GitHub tabs"),
which shows the whole tree when tapped. A branch whose containers no other
tree holds SHALL bring no such heading.

The tab on screen SHALL be highlighted. It is a tab of the site on screen, so
the highlight is always in the first tree.

Every row of another tree SHALL open on a tap, whatever site it runs as.
Those rows SHALL stay in the tree that holds them: a tap SHALL open that site
on the tab, switching to All first when the current webspace does not show it
(WEBSPACE-012), close and close-subtree SHALL close it there, collapsing it SHALL
collapse it there too, and they SHALL NOT be dragged from this view. A tab
of the site on screen dragged onto one of those rows, or onto its tree's
heading, SHALL move to that site as TAB-015 moves one onto another site's tree
in the All sites view (LIR-025): beside or under the row, or as the site's last
root on the heading. Tab ids repeat across sites, so what is collapsed SHALL be
kept per site and tab.

#### Scenario: A tab dropped on another site's tree listed below

- **GIVEN** DuckDuckGo on screen with a search tab S, and its This site list showing "In GitHub" with a tab running as DuckDuckGo
- **WHEN** the user long-presses S and drops it on the middle of that tab's row
- **THEN** S is GitHub's, under that tab, and DuckDuckGo no longer holds it
- **AND** a row under "In GitHub" does not lift on a long press

#### Scenario: The same subtree in both sites

- **GIVEN** a `duckduckgo.com` link from GitHub opened as a tab running as DuckDuckGo, with a GitHub page opened below it
- **WHEN** the user opens the Tabs sheet on DuckDuckGo
- **THEN** after DuckDuckGo's own tabs, "In GitHub" lists GitHub's home tab, that tab under it, and the GitHub page below that
- **AND** GitHub's own tree in the All sites view lists the same three

#### Scenario: Every container on the branch

- **GIVEN** DuckDuckGo's tree holds a GitHub tab opened from its search tab, with a Hugging Face tab opened below that, and DuckDuckGo is on screen on the GitHub tab
- **WHEN** the user opens the Tabs sheet
- **THEN** after DuckDuckGo's own tabs it lists the other trees holding DuckDuckGo tabs, then those holding GitHub tabs, then those holding Hugging Face tabs

#### Scenario: Too many branches

- **GIVEN** the same branch, and other trees holding six branches of DuckDuckGo, GitHub and Hugging Face tabs between them
- **WHEN** the user opens the Tabs sheet
- **THEN** only the other trees holding GitHub tabs are listed, folded around those

#### Scenario: The rest of the other tree is folded

- **GIVEN** the sheet on DuckDuckGo, whose own tabs all run as DuckDuckGo, listing GitHub's tree, where GitHub also holds a pull request tab opened from its home tab
- **THEN** the pull request is not listed and "1 more GitHub tab" is
- **WHEN** the user taps that line
- **THEN** GitHub's whole tree is listed

#### Scenario: A tab run as its opener is not the other site's

- **GIVEN** GitHub's routing switch is off, and a `duckduckgo.com` link from GitHub opened as a tab running as GitHub
- **WHEN** the user opens the Tabs sheet on DuckDuckGo
- **THEN** that tab is not listed

#### Scenario: A tap opens the tree that holds the tab

- **GIVEN** the sheet on DuckDuckGo listing a tab "In GitHub"
- **WHEN** the user taps it
- **THEN** GitHub comes on screen on that tab, running as DuckDuckGo

#### Scenario: The other site's own tabs open too

- **GIVEN** the sheet on DuckDuckGo listing GitHub's tree, with GitHub's home tab above the tab that runs as DuckDuckGo
- **WHEN** the user taps GitHub's home tab
- **THEN** GitHub comes on screen on it, running as GitHub
- **AND** GitHub's Tabs sheet lists DuckDuckGo's tab as where the user was (TAB-019)

#### Scenario: The site on screen's tree comes first

- **GIVEN** GitHub on screen on a tab running as DuckDuckGo
- **WHEN** the user opens the Tabs sheet
- **THEN** it is headed "GitHub" and lists GitHub's own tabs first, with that tab highlighted, then "In DuckDuckGo"
- **AND** New tab opens a tab of GitHub

#### Scenario: The other site is in another webspace

- **GIVEN** a `duckduckgo.com` link from GitHub opened as a tab running as DuckDuckGo, and a webspace "Search" holding DuckDuckGo but not GitHub
- **WHEN** the user opens the Tabs sheet on DuckDuckGo in "Search"
- **THEN** "In GitHub" lists that tab
- **AND** the sheet offers no All sites view, since "Search" shows one site with tabs
- **AND** a tap on the tab switches to All and brings GitHub on screen on it

---

### Requirement: TAB-018 - Container colours

Each site SHALL have a container colour, and every tab row SHALL begin with a
mark in the colour of the site the tab runs as, whichever tree holds it. A
site has one container and one posture (LIR-018), so the mark names both: the
sign-in the tab has and the settings it loads with. The All sites view SHALL mark each site's heading with
its own colour, and site info SHALL show the colour beside the container it
names (NAV-011), on the container engine only. The mark SHALL be decorative:
the row names the site it runs as in words ("as {site}") whenever that is not
the site whose tree holds it, or the tab runs outside that site's domain
(LIR-034), so colour is never the only signal.

The palette SHALL hold the same hues for light and dark themes, each reading
at 3:1 against the surfaces of its brightness and distinct from the others. A
site SHALL be given a colour the first time it is loaded or saved without one,
the least used among the user's sites, lowest first on a tie, and SHALL keep it:
adding, removing or reordering sites changes no other site's colour. The
colour SHALL be stored with the site and carried by a backup, never by a QR
share: a scanned site is a new container and gets a colour of its own.

A site that comes back with a colour chosen elsewhere SHALL keep it unless
another site already holds it while some colour is still free; then it SHALL
be given the least used one. Two cases bring one back: a backup restore, where
the sites before it in the backup hold their colours (a duplicate the import
re-mints, or a hand-edited backup, would otherwise share one), and a site moved
out of an archive, where the app-tier sites hold theirs. Once every colour is
held, a site keeps its own, since a new one would be shared too.

Only app-tier sites SHALL be counted or given a colour, so nothing the app tier
stores depends on an archive (ARCH-001). A site moved into an archive SHALL keep
its colour inside the archive's own state, so it comes back with it; a site
created inside an archive has none and SHALL draw a colour derived from its id
while its archive is open.

#### Scenario: Two containers, one page

- **GIVEN** two tabs at the same `github.com` page, one running as Work GitHub and one as Personal GitHub
- **THEN** their rows carry different marks, and each names the site it runs as

#### Scenario: A flip changes the mark

- **GIVEN** a link tab running as GitHub, marked in GitHub's colour (LIR-034)
- **WHEN** its opener's routing switch is turned off
- **THEN** its row is marked in the opener's colour and says it runs as the opener

#### Scenario: A restored backup does not share colours

- **GIVEN** a backup in which two sites are both stored as blue, and a third as green
- **WHEN** it is imported
- **THEN** the first keeps blue, the third keeps green, and the second gets the least used colour

#### Scenario: A site back from an archive keeps its colour unless taken

- **GIVEN** a red site moved into an archive, and a new app-tier site given red meanwhile
- **WHEN** the archived site is moved out
- **THEN** it gets the least used colour, and the new site stays red
- **AND** had nobody taken red, it would have come back red

#### Scenario: A new site does not repaint the others

- **GIVEN** five sites with their colours
- **WHEN** the user adds a sixth and deletes the second
- **THEN** the sixth gets the least used colour and the other four keep theirs

---

### Requirement: TAB-019 - The way back from a jump

A tap in the Tabs sheet that brings another site's slot on screen is a jump,
and the system SHALL remember where it came from: the site and tab on screen
before, and the webspace selected. Jumps SHALL chain, so a jump from where
another landed adds to the trail, at most twenty kept.

While the screen is where the last jump landed, on the tab it opened:

- The tab the jump came from SHALL be listed in the This site view, with its
  tree if no other rule lists it (TAB-017), and marked "where you were".
- Back at the start of the tab's history SHALL go back where the jump came
  from instead of closing the tab (TAB-007), and so SHALL a tap on the marked
  tab. Going back SHALL take that jump off the trail and put back the webspace
  it left, when that webspace shows the site; neither tab SHALL close.

Leaving that tab any other way SHALL drop the trail: another site from the
drawer, the site strip, a shortcut or a link, another tab of the same site, or
a jump from somewhere else, which starts a new trail. The trail SHALL NOT be
stored.

#### Scenario: Back goes back

- **GIVEN** DuckDuckGo on screen in a webspace "Search", and its Tabs sheet listing a tab "In GitHub"
- **WHEN** the user taps that tab, then presses Back at the start of its history
- **THEN** DuckDuckGo is on screen on the tab it was on, in "Search"
- **AND** the GitHub tab is still listed

#### Scenario: The list leads back

- **GIVEN** the user jumped from DuckDuckGo's Tabs sheet to a tab in GitHub's tree
- **WHEN** they open the Tabs sheet again
- **THEN** DuckDuckGo's tab they came from says "where you were"
- **WHEN** they tap it
- **THEN** DuckDuckGo is on screen on it, and no tab says "where you were"

#### Scenario: Another way out drops the trail

- **GIVEN** the user jumped from DuckDuckGo's Tabs sheet to a child tab in GitHub's tree
- **WHEN** they go to another site from the drawer, come back to GitHub on that tab, and press Back at the start of its history
- **THEN** the tab closes as TAB-007 says

---

### Requirement: TAB-020 - Back in a new tab

A long press on either Back button SHALL open the page Back would go to as a
parked child of the active tab: the URL and title of the entry one step back
in the webview's history, running as the active tab runs (its `hostSiteId`,
`openerSiteId` and `homeUrl`), with no history of its own. As with "Open in
new tab" (TAB-006), the page on screen SHALL stay, no webview SHALL be built or
disposed, no state bytes SHALL be written, and a snackbar SHALL offer
"Switch". At the start of the active tab's history, or on a site without tabs,
the long press SHALL do nothing, and when the active tab changes before the
history is read, nothing SHALL open. Neither overflow menu SHALL offer it as a
row.

#### Scenario: Branching off the page before

- **GIVEN** GitHub's active tab went from the pull request list to #601
- **WHEN** the user long-presses Back
- **THEN** a parked child tab for the pull request list appears under #601
- **AND** #601 stays on screen with no reload
- **AND** Back at the start of the new tab closes it and shows #601 again (TAB-007)

#### Scenario: Nothing to go back to

- **GIVEN** GitHub's active tab has no back history
- **WHEN** the user long-presses Back
- **THEN** no tab is created

---

### Requirement: TAB-021 - The sheet fits the tabs it lists

In the All sites scope and in a webspace's tab tree (WEBSPACE-004), a site with
one tab SHALL be one row with no heading: its first line SHALL name the site
and its second the page, by its title, or by its domain where the title only
repeats the site's name, prefixed by the site it runs as where that differs
(TAB-018). A long press on that row SHALL drag the site, as a heading does
(TAB-016). A site with two or more tabs SHALL keep its heading and tree. A tree
with no nesting SHALL keep no column for collapse chevrons.

The sheet SHALL set its rows comfortably while every row fits without
scrolling, and compactly once the list would scroll: compact removes the space
around each row and tightens the indent, the headings and the drop target
under a tree, and SHALL NOT shrink any button. The sheet SHALL decide when it
opens and when its scope changes, and SHALL keep that spacing while it is up,
so a close never moves the rows under the finger. The This site / All sites
switch SHALL sit under the list, and the memory note SHALL be the list's last
line.

#### Scenario: Ten sites with a tab each

- **GIVEN** ten sites, each on one tab
- **WHEN** the user opens All sites on a phone
- **THEN** each site is one row with its name and its page, and all ten are on screen

#### Scenario: A long list opens compact

- **GIVEN** a site with two dozen tabs
- **WHEN** the user opens its Tabs sheet and closes tabs until the rest would fit
- **THEN** the rows are set compactly from the start and stay so while the sheet is up

---

### Requirement: TAB-022 - A closed tab comes back with its history

A close SHALL keep, for the rest of the run, what it took from each tab: the
tab as it was listed, its place in its site's list, the children it moved up
(TAB-007), and its back stack. The tab on screen SHALL be captured before its
webview goes, and every closed tab's file SHALL be removed as the close lands,
its bytes held in memory, so no file outlives its tab (BUG-036). At most ten
closes SHALL be kept; a site that leaves the list takes its closes with it, and
an archive-tier site's closes SHALL NOT be kept (ARCH-006).

A reopen SHALL put each tab back where it stood, in tree order, under a fresh
id: under its parent while that is listed, else as a root; the children the
close moved up SHALL go back under it while they still hang where the close
put them; it SHALL run as the site it ran as while that site may still host it
(LIR-032), else as its own; it SHALL follow no opener; and its back stack SHALL
be written under its new key before it joins the list, so opening it shows the
history it closed with. A reopen SHALL wait for a free tab gate rather than be
dropped, and a close SHALL be taken back once.

A close from the Tabs sheet that kept something SHALL show, in place of the
scope switch, a bar naming the tab with an Undo button for four seconds, or
until another close replaces it; while a screen reader drives the app the bar
SHALL stay until it is used or the sheet closes (A11Y-015). Ctrl/Cmd-Shift-T
SHALL take back the newest close of the site on screen and open the tab it was
asked for (NAV-014).

#### Scenario: Undo from the sheet

- **GIVEN** a tab with three pages of history, closed from the Tabs sheet
- **WHEN** the user taps Undo on the bar the close shows
- **THEN** the tab is back where it was, its children under it again
- **AND** opening it shows its page with Back leading through the same three pages

#### Scenario: Reopen from the keyboard

- **GIVEN** the user closed the tab on screen with Ctrl-W
- **WHEN** they press Ctrl-Shift-T
- **THEN** the tab is back and on screen, on the page it was on

### Requirement: TAB-029 - A modifier click opens a link in a new tab

A click on an http(s) link in the top document of a site's own webview, with
Command held on macOS, Control held on Linux and Android, or with the middle
button, SHALL do what the link menu's "Open in new tab" does (TAB-006): a
parked child of the tab on screen for a link inside the site's domain, a tab
running as another of the user's sites that can take it (LIR-032), with the
LIR-016 picker first when several can. Where no tab can take it, or the site
has no tabs, the link SHALL open as a tap on it would (TAB-006's "Open"). The
engine SHALL NOT open its own window for such a click, so the page never gets
a window it did not ask for.

The click is caught by a top-document page script (`PageJs.linkNewTabClick`),
which hands the link to the host's `linkNewTab`; a subframe's link, a popup and
the nested screen keep the click as the engine takes it. iOS takes no such
click: it has no key convention, and a long press opens the menu instead.

#### Scenario: Command-click a link on a Mac

- **GIVEN** a site with tabs on screen on macOS
- **WHEN** the user Command-clicks a link inside the site's domain
- **THEN** a parked child tab opens at that link, and the tab on screen stays

#### Scenario: Middle-click a link no tab can take

- **GIVEN** a site with tabs on screen on Linux
- **WHEN** the user middle-clicks a link to a domain none of their sites claims
- **THEN** the link opens as a plain click on it would, in the nested screen

### Requirement: TAB-030 - The site strip or the sidebar

The user SHALL move between a webspace's sites and their tabs with the site
strip or the sidebar (`siteNavigation`), never both at once. Which one is in
use SHALL be set where its control rests (TAB-038), not by a choice in App
Settings; their own settings SHALL be two groups in
App Settings > Appearance. The app bar SHALL carry the tab-count button with
either, which opens the Tabs sheet, and the site menu SHALL offer no second
way to it. One decision (`navigationSurfaces`) SHALL say which surfaces
show; a locked kiosk session and a page with no site on screen SHALL show
none (KIOSK-002), but for the legacy design's sidebar (TAB-036).

An upgrade and an old backup SHALL map the earlier choice onto this: a
pinned strip or the strip's button to the site strip, and the tab button
alone, or nothing set, to the sidebar hidden behind its arrow tab, which
shows no more of the page than the tab button did. A new install SHALL start
the same way. A strip or a sidebar already in use, or named by a backup,
SHALL be kept.

#### Scenario: The strip keeps the tab button

- **GIVEN** the site strip or the sidebar is in use and a site is on screen
- **THEN** the app bar has the tab-count button, which opens the Tabs sheet
- **AND** the site menu has no All tabs

#### Scenario: An earlier pinned strip becomes the Site strip

- **GIVEN** a build that saved the site strip as pinned
- **WHEN** the app starts after the upgrade, or a backup it wrote is imported
- **THEN** the site strip is in use

#### Scenario: The tab button becomes the hidden sidebar

- **GIVEN** a build that saved the tab button
- **WHEN** the app starts after the upgrade, or a backup it wrote is imported
- **THEN** the sidebar is in use, hidden behind its arrow tab

### Requirement: TAB-031 - The site strip opens a site's tabs

With Site strip chosen, the chip of the site on screen SHALL open out to show
its tabs as chips, flat in opener order, a tab opened from another marked with
a dot; a chip opens its tab and its cross closes it, with Undo (TAB-022), and a
+ opens a new tab. Another site's chip SHALL carry an arrow that opens or
closes its tabs without switching to it. A second tap on the chip of the site
on screen SHALL close its tabs. On a window narrower than 840 one site SHALL be
open at a time. A site with tabs off SHALL show no tabs and no arrow.

#### Scenario: Another site's tabs open without switching

- **GIVEN** Docs on screen with its tabs open in the strip
- **WHEN** the user taps the arrow on Mail's chip
- **THEN** Mail's tabs show beside Docs' and Docs stays on screen

#### Scenario: A phone keeps one open

- **GIVEN** a phone, Docs on screen with its tabs open
- **WHEN** the user opens Mail's tabs by its arrow
- **THEN** Mail's tabs show and Docs' close

### Requirement: TAB-032 - The sidebar's states and controls

With Sidebar chosen, the sidebar SHALL be in one of three states, one for the
app and remembered across restarts (`sidebarState`): **open**, **collapsed** (a
rail of the sites' icons, the site on screen's tabs as stripes) or **hidden**.
Its controls SHALL be:

- the open sidebar's collapse button, the sidebar icon at its top right, which
  collapses it to the rail;
- the rail's sidebar icon at its top, which opens it, as a tap on any of the
  rail's space no site, stripe or button takes does, and its cross at its
  bottom, which hides it;
- the arrow tab on the left edge, shown only while the sidebar is closed and
  the one way back from hidden (the app bar carries no second one): a tap brings it back
  as it was left; a drag right pulls it out under the finger and lets go at
  the nearest of hidden, the rail and open, and where it lets go open as the
  phone's drawer, the drawer goes on from where the finger left it; a drag up or down moves the tab
  along the edge, remembered (`sidebarHandleY`); on Android 10 and later the
  tab SHALL keep its own strip of the edge from the system back swipe (a
  system gesture exclusion over the tab alone), so a drag from the edge pulls
  the sidebar out and the rest of the edge still goes back;
- a keyboard shortcut (Ctrl/Cmd-Alt-Z) that cycles open, collapsed, hidden;
- the open sidebar's right edge, whose drag shows a guide line and resizes it
  on release, between 200 and 420 (`sidebarWidth`, 260 by default).

#### Scenario: A drag from the edge pulls the sidebar out on Android

- **GIVEN** Android with gesture navigation, the sidebar hidden
- **WHEN** the user drags right from the arrow tab at the screen's edge
- **THEN** the sidebar pulls out under the finger, and the page does not go back

#### Scenario: A finger beside the arrow tab takes it

- **GIVEN** a phone, the sidebar hidden
- **WHEN** the user taps or drags just right of, above or below the arrow tab
- **THEN** the tab takes it as it would on the tab itself, though the tab shows
  no larger and draws nothing over the page around it
- **AND** `test/sidebar_arrow_tab_test.dart` holds it

#### Scenario: A mouse click on the arrow tab brings the sidebar back

- **GIVEN** a tablet with a mouse or touchpad, the sidebar hidden
- **WHEN** the user clicks the arrow tab and the pointer drifts a few pixels
  between press and release, short of a drag
- **THEN** the click brings the sidebar back as a tap does (#1276)
- **AND** `test/sidebar_arrow_tab_test.dart` holds it

#### Scenario: A short pull puts the arrow tab back

- **GIVEN** a phone, the sidebar hidden
- **WHEN** the user moves the arrow tab a little to the right and lets go
- **THEN** the sidebar stays hidden and the arrow tab is back on the edge
- **AND** `test/site_sidebar_app_test.dart` holds it

#### Scenario: A long pull goes on as the drawer

- **GIVEN** a phone, the sidebar hidden
- **WHEN** the user pulls the arrow tab most of the way out and lets go
- **THEN** the sidebar opens the rest of the way from where the finger left it,
  never vanishing and sliding in again from the edge
- **AND** `test/site_sidebar_app_test.dart` holds it

#### Scenario: The first pull ends when the finger lets go

- **GIVEN** a phone, the sidebar hidden, the arrow tab just shown
- **WHEN** the user moves the arrow tab a little to the right and lets go
- **THEN** no sliver of the sidebar is left over the page and the arrow tab
  shows on the edge again
- **AND** `test/site_sidebar_app_test.dart` holds it ([BUG-048](../../../../../docs/bugs/048-arrow-tab-pull-outlives-its-gesture.md))

#### Scenario: A pull ends with the arrow tab

- **GIVEN** an iPhone, the sidebar hidden, the user pulling the arrow tab
- **WHEN** the tab is taken away mid-pull, as the drawer opening does
- **THEN** when the tab is back, no sliver of the sidebar is left over the page
- **AND** `test/site_sidebar_app_test.dart` holds it ([BUG-048](../../../../../docs/bugs/048-arrow-tab-pull-outlives-its-gesture.md))

#### Scenario: Collapse, hide, bring back

- **GIVEN** the sidebar open on a wide window
- **WHEN** the user taps its collapse button
- **THEN** it is the rail
- **WHEN** the user taps the rail's cross
- **THEN** it is hidden, the arrow tab shows and the app bar has no sidebar icon
- **WHEN** the user taps the arrow tab
- **THEN** it is the rail again

#### Scenario: The arrow tab brings back the rail it was hidden from

- **GIVEN** the sidebar hidden from the rail
- **WHEN** the user taps the arrow tab
- **THEN** it is the rail again

#### Scenario: A pull let go open on a wide window docks from where it was let go

- **GIVEN** the sidebar hidden on a wide window (an iPad held sideways)
- **WHEN** the user pulls the arrow tab past halfway and lets go
- **THEN** the docked sidebar goes on from where the finger left it, one sidebar on screen, never a second one opening from the edge

### Requirement: TAB-033 - The sidebar on a phone

On a desktop window narrower than 840 the rail (52 wide)
SHALL stay docked beside the page and open SHALL be a 290-wide drawer over it, with a scrim whose tap puts
it back to the rail. The drawer SHALL open out of the rail and close back
into it, growing from and narrowing to the rail's width at the screen's edge,
never sliding off it. A swipe left on the drawer SHALL narrow it with the
finger and put it away when let go past a third of its width or flicked, else
spring back; the full-screen sidebar over the page, with no rail beneath it,
takes the same swipe and slides. A phone or tablet held upright, on iOS or
Android, a mouse connected or not, SHALL dock no rail: on iOS the webview's
back swipe (NAV-001) answers only at the screen's edge, which a docked rail
would take from it, and on either the rail would take the page's width. There
the page SHALL reach the screen's edge and keep its own back swipe, the arrow
tab SHALL stand for the rail, and its tap SHALL bring the drawer over the
page, which slides. On a wide window a tablet SHALL dock the rail only while
a mouse or trackpad is connected, and a desktop always; elsewhere the sidebar
is docked open, with a close tab inside its edge and a swipe left anywhere on
it to put it away, or hidden behind the arrow tab. The swipe SHALL slide the
sidebar in under the finger while the page keeps its place and width, and the
page SHALL take the window's width once, when the sidebar has gone. A pull of
the arrow tab let go open SHALL dock the sidebar beside the page however far
it went, past the sidebar's width included. A turn of the device or a
pointer connected or gone SHALL dock or drop the rail at once and leave the
saved state as it was, so turning back restores it. On a
wide iOS window, where the sidebar docks, a right swipe from the
screen's edge over the docked sidebar SHALL pull the page with the finger,
over a backdrop with a back arrow, and go back in the page once let go past a
third of its width or flung; short of that it SHALL spring back, and at the
start of the page's history it SHALL give only a little and go nowhere. A tap
there SHALL stay the rail's. The drawer SHALL be the phone's alone and never stored:
a phone SHALL start at the rail, a sidebar open when the window narrows SHALL
show the rail, and widening SHALL show the app-wide state again. A pick of a
site or a tab in the drawer SHALL drop it back to the rail. To the back gesture the drawer SHALL be
a drawer: Back closes it, and from a drawer Back opened, leaves the app
(NAV-009). Where no rail docks beneath it, the drawer SHALL carry no button
to put it away, since a tap on the scrim, a swipe left and Back do; the scrim
SHALL answer a screen reader as a button that dismisses it.

#### Scenario: An iPhone keeps the screen's edge for the back swipe

- **GIVEN** an iPhone with Site navigation set to Sidebar
- **THEN** no rail docks and the arrow tab shows on the left edge
- **WHEN** the user swipes right from the screen's left edge
- **THEN** the webview's own back swipe goes back in the page
- **WHEN** the user taps the arrow tab
- **THEN** the sidebar opens as a drawer over the page

#### Scenario: An Android phone docks no rail

- **GIVEN** an Android phone with Site navigation set to Sidebar and no mouse
  connected
- **THEN** no rail docks, the page reaches the screen's left edge and the arrow
  tab shows on it
- **WHEN** the user taps the arrow tab
- **THEN** the sidebar opens as a drawer over the page
- **WHEN** a mouse is connected
- **THEN** the rail docks beside the page

#### Scenario: A phone's drawer has no button to put it away

- **GIVEN** an iPhone, or an Android phone with no mouse, with the sidebar open
  as a drawer over the page
- **THEN** the sidebar's header shows no sidebar button
- **WHEN** the user taps the scrim beside it, or a screen reader activates the
  scrim's Dismiss
- **THEN** the drawer goes and the arrow tab shows

#### Scenario: The back swipe on an iPad with the sidebar docked

- **GIVEN** an iPad with the rail docked beside a page with history
- **WHEN** the user swipes right from the screen's left edge
- **THEN** the page follows the finger
- **WHEN** the user lets go past a third of the page's width
- **THEN** the page goes back

#### Scenario: A swipe left puts the drawer away

- **GIVEN** a phone with the sidebar drawer open
- **WHEN** the user swipes it left
- **THEN** it narrows into the rail

#### Scenario: Narrowing keeps the app-wide state

- **GIVEN** the sidebar open on a wide window
- **WHEN** the window narrows below 840 and widens again
- **THEN** the narrow window shows the rail, and the wide one the open sidebar

#### Scenario: A pick drops the drawer back to the rail

- **GIVEN** a phone with the sidebar drawer open
- **WHEN** the user taps a tab in it
- **THEN** that tab opens and the sidebar is the rail

### Requirement: TAB-034 - The open sidebar shows squares or the tab tree

The open sidebar SHALL show **Squares** (the default) or the **Tab tree**
(`sidebarStyle`), switched by a toggle in its own title row, beside its
collapse button, named for the view it switches to; App Settings SHALL not
offer the choice. Squares SHALL be the webspace's sites in a
grid of the fewest columns, one, two or three, in which the sites and the
open site's tabs fit the sidebar's height, scrolling beyond three; a site
alone in its row SHALL show its icon beside its name, from the row's start,
with its tab count and arrow at the end, and a square beside others its icon
and name centred in it; an open site's
tabs as chips in a panel under its row, one to a line and as wide as the
panel, then a + that adds one, the panel pointing at its square, opening as the strip's do (TAB-031)
except that one site's tabs show at a time on any window: opening a site's
folds the one open. The tree SHALL be
the Tabs sheet's tree of every site in view (TAB-005), the site on screen
first and the rest in their order, each subtree folding with
a count of what it holds, each site folding shut, a site with tabs off one row
that opens it; a pick SHALL leave the sidebar where it is. A fold in either
view SHALL grow its rows out from under their heading and shrink them back
into it (`Motion.fold`), at once with reduced motion. A long press or a
secondary click on a tab's close button SHALL open its site's menu (edit,
delete, archive, move) and close nothing.

#### Scenario: Squares open the site on screen's tabs

- **GIVEN** the sidebar open with Squares and Docs on screen
- **THEN** Docs' tabs show as chips under its row

#### Scenario: Squares take the fewest columns that fit

- **GIVEN** the sidebar open with Squares and nine sites
- **WHEN** every site fits the sidebar's height one to a row
- **THEN** each is a row, its icon beside its name
- **WHEN** a site's tabs open and the list no longer fits, or the sidebar is shorter
- **THEN** they go two to a row, then three, and back as the tabs fold
- **AND** `test/sidebar_squares_test.dart` holds it

#### Scenario: Squares show one site's tabs at a time

- **GIVEN** a wide window, the sidebar open with Squares and Docs' tabs showing
- **WHEN** the user opens Mail's tabs from its square's arrow
- **THEN** Mail's tabs show and Docs' fold

#### Scenario: The tree leads with the site on screen

- **GIVEN** the sidebar open with the Tab tree over Docs then Mail
- **WHEN** the user opens a tab of Mail
- **THEN** the tree lists Mail first, then Docs

#### Scenario: A long press on a tab's close button offers the site's menu

- **GIVEN** the sidebar open with the Tab tree and Docs holding two tabs
- **WHEN** the user long-presses the close button of Docs' first tab
- **THEN** Docs' menu opens, offering to delete Docs, and both tabs stay

### Requirement: TAB-035 - The page takes its width once the sidebar's motion ends

The page beside a docked sidebar SHALL take its new width when the sidebar's
motion ends (420 ms), never each frame: resizing a webview each frame is
costly and risks blank surfaces on Android (BUG-001, BUG-002). With reduced
motion the change SHALL be immediate.

#### Scenario: Reduced motion

- **GIVEN** the system asks for reduced motion
- **WHEN** the open sidebar collapses to the rail
- **THEN** the page is beside the rail in the same frame

### Requirement: TAB-036 - The legacy design's sidebar is its drawer

In the legacy design, with the sidebar in use, hidden or not, the sidebar
SHALL replace the drawer; a hidden sidebar SHALL keep its arrow tab over a
site, as in the library, and never give the old drawer back, which would
leave no way to the sidebar. As the old drawer did, the sidebar SHALL span
the window's height, its drawer over the app bar, which is the page's, beside
the sidebar, in either design. In either design the sidebar SHALL keep the
drawer's header, centred across it (the logo, the way back to the
webspaces, over the webspace selector, WEBSPACE-021) and its Add Site, show the sites as squares unless the tree is
chosen, and show whenever a webspace is picked. The webspace list SHALL dock
no sidebar and no rail and show no arrow tab or close tab, on any window, the
add-site line open or not: a picked webspace SHALL show over the list as the
drawer, on a wide window and a desktop too, and a site picked there SHALL
come on screen with the sidebar as its state has it. The app bar SHALL carry
no drawer button and no webspaces button. Picking a webspace and the back
gesture's navigation (NAV-009) SHALL open the sidebar where they opened the
drawer. On a wide window, where the open sidebar is
docked beside the page rather than over it, the open sidebar SHALL be the
menu the gesture opened: at the start of a page's history the gesture SHALL
open a collapsed or hidden sidebar, and with the sidebar open SHALL leave the
app where the platform lets it, so the gesture never stops answering.

#### Scenario: Back on a wide window opens the sidebar, then leaves

- **GIVEN** the legacy design on a wide Android window, Sidebar chosen and
  collapsed, Back opens menu on, a page at the start of its history
- **WHEN** the user presses Back
- **THEN** the sidebar opens
- **WHEN** the user presses Back again
- **THEN** the app leaves

#### Scenario: The webspace list has no arrow tab on a phone

- **GIVEN** the legacy design on an iPhone, Sidebar chosen
- **WHEN** the app starts on the webspace list, no site on screen
- **THEN** no arrow tab shows, and picking a webspace opens the sidebar
- **AND** `test/navigation_surface_engine_test.dart` holds it

#### Scenario: Nothing docks beside the webspace list on a desktop

- **GIVEN** the legacy design on a desktop window, Sidebar chosen and open
- **WHEN** the user picks a webspace from the list
- **THEN** its sites show over the list as the drawer, with no rail and nothing docked beside it
- **WHEN** the user picks a site there
- **THEN** the site comes on screen with the sidebar docked beside it
- **WHEN** the user taps Back to Webspaces
- **THEN** the list shows with no sidebar or rail beside it

#### Scenario: A hidden sidebar keeps its arrow tab

- **GIVEN** the legacy design with a site on screen
- **WHEN** the user hides the sidebar, or lets a short pull of its arrow tab go
- **THEN** the arrow tab shows and the app bar has no drawer button
- **WHEN** the user taps the arrow tab
- **THEN** the sidebar is back as it was before it was hidden

#### Scenario: The sidebar covers the app bar on a phone

- **GIVEN** the legacy design on a phone, Sidebar chosen
- **WHEN** the sidebar opens over the page
- **THEN** it reaches the top of the window over the app bar, its logo and Back to Webspaces centred across it

#### Scenario: The header and Add Site stay

- **GIVEN** either design with Sidebar chosen
- **WHEN** the user picks a webspace
- **THEN** the sidebar shows its header, its sites as squares and Add Site

#### Scenario: Back to Webspaces puts the phone's drawer away

- **GIVEN** a phone with Sidebar chosen, its drawer open over a site
- **WHEN** the user taps Back to Webspaces in its header
- **THEN** the webspaces show, with no drawer over them, and the next site opens at the rail

### Requirement: TAB-037 - The rail opens on hover

The rail docks only where a pointer can rest on it (TAB-033), so a pointer
resting on the rail SHALL always open the sidebar over the page, with no switch
for it, which keeps
its width, beside the rail rather than over it, so the rail's own controls
(its expand button and its cross) stay where the pointer can reach them; it
SHALL close once the pointer has left both the rail and the opened sidebar.
The sidebar opened this way SHALL carry no button of its own to collapse or
put it away, since the rail's stands beside it.

#### Scenario: Hover opens, leaving closes

- **GIVEN** the rail, a mouse connected
- **WHEN** the mouse rests on the rail
- **THEN** the open sidebar shows over the page, beside the rail, with no
  button to collapse or put it away in its header
- **WHEN** the mouse moves down the rail to its cross and clicks it
- **THEN** the sidebar hides
- **WHEN** the mouse leaves the rail and the opened sidebar instead
- **THEN** only the rail shows

### Requirement: TAB-038 - One control moves between the sidebar and the strip

The sidebar's arrow tab (TAB-032) and the site strip's button (FS-009) SHALL
be one control, and where it rests SHALL say which navigation is in use:

- a hold of the arrow tab SHALL lift it; drawn under the finger as the tab
  within the dock zone along the left edge (44 pt, lit while it would dock)
  and as the strip's button outside it, it SHALL be let go on the page as the
  strip's button at the nearest corner, the strip in use and hidden behind
  it, or within the dock zone as the arrow tab at that height. A drag that
  starts at once SHALL keep its meanings: right pulls the sidebar out, up or
  down moves the tab;
- the strip's button, dragged at once or after a hold, SHALL be let go within
  the dock zone as the arrow tab at that height, the sidebar in use and
  hidden behind it, or elsewhere at the nearest corner;
- the strip SHALL hide behind its button out of full screen too: its close
  control leaves the button, whose tap shows the strip again
  (`siteStripHidden`);
- the first arrow tab the app shows SHALL say once, in a message, that it can
  be dragged onto the page for the site strip.

#### Scenario: The arrow tab becomes the strip's button

- **GIVEN** the sidebar in use and hidden behind its arrow tab
- **WHEN** the user holds the arrow tab and lets it go on the page
- **THEN** the site strip is in use, hidden behind its button at the nearest corner
- **WHEN** the user drags the button to the left edge and lets it go
- **THEN** the sidebar is in use, hidden behind its arrow tab at that height

