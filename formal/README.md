# Formal verification (`formal/`)

Model-checked state machines for the specs whose bugs live at composition
boundaries. This is one layer of a defense-in-depth pipeline; each layer is meant
to absorb a class of issue before it reaches the next:

```
spec            openspec/specs/<slug>/spec.md   normative Given/When/Then requirements
  ↓
formal          formal/*.tla                    model-check invariants + liveness + "does it mix?"
  ↓
engine          lib/services/*_engine.dart      pure-Dart orchestration, no Flutter/native
  ↓
tests           test/*.dart                     unit + contract + fakeAsync interleaving over engines
  ↓
app code        lib/                             the implementation
  ↓
integration     integration_test/               on-device: real engine + native; trace source
```

The formal layer absorbs what tests cannot: **design contradictions, missing-transition
classes, and cross-spec interference** — bugs that exist in the gaps *between* specs and
are invisible to any single-spec test. BUG-001 (white screen) is the worked example: five
partial fixes, each closing one navigation/lifecycle path that re-attached a blank surface
without repainting. `formal/kernel.tla` states that as a liveness property and rejects the
class.

## What's here

- **`kernel.tla`** — the cross-spec kernel. Variables are the *shared* runtime/persisted
  state (`surface`, `owed`, `currentIndex`, `loaded`, …). Each coupled spec contributes a
  module: the state it owns, its actions, and the invariant it preserves. Requirement IDs
  (`PAUSE-018`, …) are cited on the actions/properties that encode them.
  - Composed today: `webview-pause-lifecycle` (PAUSE-013..018) + `navigation` +
    `lazy-webview-loading` + `per-site-cookie-isolation`. Good composition: 24 states.
- **`kernel.cfg`** — the good composition (`Conflict = "none"`). Expect: all properties hold.
- **`kernel_conflict_repaint.cfg`** (`Conflict = "bypass"`) — a back path that re-attaches
  the surface but bypasses the repaint chokepoint (the literal BUG-001 failure). Expect:
  safety holds, `RepaintLiveness` **violated** (a LIVENESS non-mix, lasso counterexample).
- **`kernel_conflict_evict.cfg`** (`Conflict = "evict"`) — lazy-loading evicts the *visible*
  site, dropping its "never evict current" guarantee. Expect: `Inv_CurrentLoaded`
  **violated** (a SAFETY non-mix).
- **`kernel_conflict_contaminate.cfg`** (`Conflict = "contaminate"`) — the legacy cookie
  engine activates a site without capture-nuke-restore, leaving another site's cookies in the
  shared jar. Expect: `Inv_JarMatchesVisible` **violated** (a cross-site-leak SAFETY non-mix).
- **`archive.tla`** + `archive*.cfg` — ARCH-001 active-state **byte-identity**. This is a
  2-safety *hyperproperty* (it relates two executions: 0 vs N closed archives), so it does
  NOT join the single-execution kernel — it gets its own model via **self-composition** (run
  both worlds in lockstep, assert app-tier state never diverges). The `Leak` demonstrator
  folds the archive count into app-tier state and is caught.
- **`archive_transfer.tla`** + `archive_transfer*.cfg` — a hand-written, bounded model
  (not printed from the code, not replayed against it) of `ArchiveController`'s move-out
  journal (`pendingOut`), `removeKeepingSites`' journal (`pendingRemoval`) and empty-slot
  cleanup: two sites and an optional collection, the slot and the app tier as separate
  durable writes, a crash at any point. The slot's save after the app-tier write can also
  fail without a crash (`StallSite`, a locked keychain): the journal stays and the archive
  stays open. A close and the moves that start a transfer settle that journal first, as
  `_settlePendingOut` does (#1018); on reopen after a crash `ReopenSiteWritten` settles it.
  Invariants: no site or collection lost, no site in both libraries, the other archive's
  slot untouched, no open removed slot, and `OpenCanEnd`: an open archive no operation
  holds can be closed, or wiped when empty, without a crash. Five planted faults are
  caught, one per invariant but `NoOpenClearedSlot`; `refusePending` is the controller
  before #1018, whose close refused a stalled move out and left the archive decrypted for
  the rest of the run. Nine witnesses reach a partial transfer, each side of each crash
  boundary, a complete removal, both empty-slot cleanups and a stalled move out. Not
  modelled: a failure in process of any other save (the journal writes; the settle's own
  save, which leaves the state as it was, a stutter), the open's settle without a crash
  before it, and progress of an operation already under way.
  `test/archive_round_trip_test.dart` drives the crash paths in Dart; the stalled move out
  and its settle are #1018's test.
- **`renderer.tla`** + `renderer*.cfg` — BUG-002 dead-renderer recovery (PAUSE-013 +
  PAUSE-014). `Recovered` (a visible dead renderer is always eventually rebuilt); the
  `noProbe` demonstrator drops PAUSE-014 and reproduces the offscreen-kill stuck black
  screen. Standalone (renderer lifecycle, no shared kernel state).
- **`warmstart.tla`** + `warmstart*.cfg` — BUG-001 warm-start white screen (PAUSE-020).
  `RepaintLiveness` with the nudge modeled as an event-triggered one-shot and the
  SurfaceView reattach as a *separate* async action (no magic `WF(Nudge)`), so the ordering
  the kernel's atomic `Resume == Attach` hides is reachable; `Fix="none"` reproduces the
  blank surface, `Fix="attach"` closes it. Standalone (one surface, no shared kernel state).
- **`reloadlatch.tla`** + `reloadlatch*.cfg` — BUG-001 rapid-refresh white screen
  (PAUSE-027). The *settle* side of the same ordering: `Fix="oneshot"` is the one-shot
  commit latch, which the aborted load of a double refresh spends, leaving the replacement's
  commit blank and violating `RepaintLiveness`; `Fix="window"` is the bounded window that
  repaints every commit inside it. Standalone (one surface, bounded issue count).
- **`toast_page_boundary.tla`** + `toast_page_boundary*.cfg` — the page snackbar
  boundary and a delayed background-tab confirmation. TLC checks every ordering
  of shows, queue advances, site/tab/scope changes and offer replies within the
  finite bounds. `InvOwned` keeps visible and queued messages on their current
  page; `InvOffer` requires the originating site, tab and activation version
  when a delayed confirmation appears. Five broken variants and two reachable
  witnesses keep the checks from passing vacuously. The model covers this page
  boundary and tab offer; other app-wide toasts and Flutter animations remain
  outside its state.
- **`activation_toast.tla`** + `activation_toast*.cfg` — composes the snackbar
  boundary with `activation.tla`'s actual `Next` relation. Its page key is the
  shown site, active tab and tab set from the printed activation tables; each
  step that changes that key clears visible and queued messages in the same
  turn as the synchronous rebuild. Shows, queue advances and delayed tab
  confirmations interleave with those steps. TLC checks ownership and offer
  guards, five deliberately broken variants, and witnesses for real site and
  tab changes. The selected webspace is absent from `activation.tla`, so the
  standalone boundary model covers that component of the key.
- **`proxy.tla`** + `proxy*.cfg` — proxy mutual exclusion (spec: `proxy`). `Inv_ProxyCoherent`
  (every loaded site shares the active proxy, because Android serialises mismatched-proxy
  sites onto one native proxy slot); the `mismatch` demonstrator co-loads a mismatched site
  and is caught. A slot's proxy is its running identity's (`ident`, LIR-018/LIR-024): a
  hosted tab's rebind serialises the visible slot and unloads a background one; the
  `staleident` and `sitenotslot` demonstrators keep a mismatched background slot loaded and
  serialise by the sites instead of their slots. Standalone (fixed scenario).
- **`process_route.tla`** + `process_route*.cfg` — the process-wide proxy rule's own
  timing (PROXY-008, BUG-037), as `ProcessRoute` runs it: claims that take a ticket and wait
  for the rule's turn, writes out one at a time, releases at any moment, and a let-go
  webview's vacate, which holds the turn until its page is gone (`Leave`, `Gone`,
  `Vacated`: Android destroys a disposed view only after about:blank). `Inv_Covers` (a page,
  a let-go one included, sends only on the route in force), `Inv_NoGhost` (the rule lists
  only what runs or is leaving), `Inv_Assert` (the code's assert holds); the `readd`,
  `midwrite`, `noturn` and `quietonly` demonstrators list a released occupant, void a claim
  only during its write, let two writes out at once, and end a vacate before the native
  destroy. Standalone: which sites run when is `activation.tla`'s.
- **`lock_order.tla`** + `lock_order*.cfg` — bounded bypass of a lock's turn, over the one
  definition every lock of the activation model instantiates (`activation_lock.tla`: the
  shared jar, ISO-003, and the DNS lists, DNS-019). `Inv_Bounded`: a flow is served within
  as many grants as there were flows ahead of it when it asked, each grant to another flow
  while it waits spending one. The `outoforder` demonstrator hands the turn to any waiter.
  Standalone: the turn's operators touch only its holder and queue (`footprint.py` holds
  them to that), so what holds here holds of each instance, at no cost to `activation.tla`'s
  states or proofs. The tab gate has no waiters to bound: an input that finds it held ends
  at once (`Inv_OneTabFlow`).
- **`relay_routes.tla`** + `relay_routes*.cfg` — the router relay's route tables and the
  challenges they answer (PROXY-034), as `ProxyRouterService` runs them: tables asked for
  and installed through one queue, a credential's challenge waiting in the same queue.
  `Inv_Latest` (once nothing is in flight the relay holds the last table asked for) and
  `Inv_Refused` (a challenge is refused only for a site that table does not route); the
  `unordered` and `nowait` demonstrators let installs overtake each other and answer a
  challenge as it arrives, the code before PROXY-034. Standalone: who asks for which table,
  and when, is the app's.
- **`tls_trust.tla`** + `tls_trust*.cfg` — the TLS trust prompt's timing on Android and Linux
  (TLS-002 to TLS-013), as `WebViewTls` and `TrustedHostsService` run it: rejected
  certificates met by several views and hosts through the trust callback (with the page's
  hooks or none) and the load error path, each split at the portal verdict, the user's answer
  and the pin's write, with the OS's portal verdict flipping, views going away under an open
  prompt, a pin revoked and a Dart client reading the pins between them. Each step records
  what it did in `ev`, so an invariant over it checks every event: `Inv_PinAccepted`,
  `Inv_PassPinned`, `Inv_LateAnswer`, `Inv_NoAskInPortal`, `Inv_NoWebPinPassInPortal`,
  `Inv_DeclinedNotAsked`, `Inv_OneAtATime`, each with a demonstrator (`anyfp`, `pinonopen`,
  `latecache`, `staleverdict`, `noportal`, `forget`, `noasking`) and six witnesses. The
  `tls_trust_gap_*.cfg` configs are not in `check.sh`: each reproduces where the code falls
  short of the spec (`Gap_NoPinInPortal`, `Gap_NoPinPassInPortal`, `Gap_ShownOwn`), and holds
  once the code and the model's action are fixed. Standalone: which site loads what is the
  app's.
- **`retention.tla`** + `retention*.cfg` — memory-pressure cascade picker (PAUSE-006).
  `Inv_CurrentKept` (the active site is never evicted) + `Inv_NotifLast` (higher-retention /
  notification sites are evicted last) + `Inv_WarmFirst` (no active view goes while a warm
  tab is loaded, TAB-024); the `starve` and `activeFirst` demonstrators evict a retained view
  early and are caught. Standalone (one monotone pressure episode).
- **`containers.tla`** + `containers*.cfg` — per-site container keyspace disjointness (spec:
  `per-site-containers`). `Inv_Disjoint` (the site → container binding is injective, so no two
  sites share storage); the `alias` demonstrator binds two sites to one container and is
  caught. A relational invariant (the Alloy-shaped property), checked bounded in TLC.
  `Inv_PostureMatchesContainer` (LIR-018: a slot binds the container of the site whose posture
  and cookie mirror it applies); the `ownermirror` demonstrator binds a host's container while
  mirroring cookies to the owner.
- **`kiosk.tla`** + `kiosk*.cfg` — kiosk-mode shell lock (spec: `kiosk-mode`).
  `Inv_LockedIsSealed` (a locked kiosk-shortcut session hides the drawer / tab strip / app-bar
  actions and holds fullscreen) + `Inv_LockMatchesSource` (lock ⇔ kiosk-shortcut launch); the
  `exitfs` and `chrome` demonstrators leave fullscreen / build the drawer while locked and are
  caught. Standalone (a pure UI state machine; no shared kernel state).
- **`home_widgets.tla`** + `home_widgets*.cfg` — the Android Webspace widget between the app,
  the launcher and its two grids (spec: `home-screen-widgets`, HSW-002, HSW-005). `Inv_Settled`
  (with nothing in flight, the face shown, its page, both grids and their columns agree with the
  widget's choices and the snapshot) + `Inv_NoOrphan` (a removed widget keeps no choices, though
  a tap may reach it after removal); the `onelist`, `nosites`, `noresize` and `gone` demonstrators
  are caught. Standalone, and written by hand: the widget code is Kotlin, not a step table, so
  `WidgetScheduleTest` drives the same actions through the Kotlin in seeded orders and in the
  scripts each planted mistake fails.
- **`store_serial.tla`** + `store_serial*.cfg` — secure-storage write serialisation (specs:
  `cookie-secure-storage`, `proxy-password-secure-storage`, ARCH-001). `Inv_NoLostUpdate`
  (every completed read-modify-write's key stays persisted, because the static write lock makes
  each RMW atomic); the `interleave` demonstrator splits the read and the write (the unlocked
  path) and drops a concurrently-committed key. Standalone (a fixed N-op scenario).
- **`switchguard.tla`** + `switchguard*.cfg` — site-switch version guard vs a concurrent
  structural mutation (specs: `navigation`, `lazy-webview-loading`). `Inv_NoWrongActivation`
  (a superseded switch bails rather than committing against a stale positional index); the
  `noguard` demonstrator drops the version check and, after a delete/import/archive mutation,
  activates the wrong site (the legacy-mode cross-site cookie exposure). Standalone (a UI
  orchestration state machine; no shared kernel state).
- **`backup_import.tla`** + `backup_import*.cfg` — bounded granular settings import.
  Exhausts independent selections for two backup sites (also the empty-backup case), a populated and an empty backup
  webspace, site scripts, cookies, extensions, per-site reactivation, script confirmation,
  and app settings. Checks partial imports retain existing sites and folders, only chosen
  folders and their chosen members arrive, and content and reactivation obey their own
  selectors. Mutants catch unchosen folders, scripts reactivated without consent, and an
  empty backup clearing current sites. Witnesses reach an empty-folder import, a consented
  script reactivation, an empty-backup folder import, and an empty backup with no site scope.
- **`backup_review.tla`** + `backup_review*.cfg` — the review screen's group and individual
  selection transitions for overlapping and empty webspaces. A group deselection retains
  a site shared with another selected group; the `dropShared` mutant is caught. Reactivation
  choices stay within selected sites. Witnesses reach shared-site retention and an empty
  webspace selected on its own.
- **`backup_settings.tla`** + `backup_settings*.cfg` — independent app preference keys,
  site restoration, global script library, per-site run choices, and script confirmation.
  Checks the search default is skipped without a site import and global scripts run only
  after every required choice. Both skipped search and approved global runs are reachable;
  mutants break preference scope and global script consent.
- **`backup_conflicts.tla`** + `backup_conflicts*.cfg` — a current and a backup site with
  the same ID, plus a matching webspace ID. Partial imports keep unselected current sites,
  preserve unchecked content on a matching site, and merge the chosen folder's membership
  under its current title. A full import replaces the site and folder lists. Restored
  cookies combine current secure cookies with backup non-secure cookies. Replacing the
  global script library clears old opt-ins on retained sites and gives the imported
  scripts fresh local IDs, so an old opt-in in a retained site or closed archive cannot
  run backup code without review. Two sites with the same URL but different IDs stay
  separate containers; the identity collision model concerns matching IDs. Mutants and
  witnesses exercise each case.
- **`backup_extension_conflicts.tla`** + `backup_extension_conflicts*.cfg` — extension
  files are linked by fingerprint even when backup and local IDs match; unmatched carried
  packages require approval and receive a fresh local ID. A missing reference stays off,
  and per-site activation still requires the site's content and run selections. Mutants
  catch linking by ID, adding without approval, running without consent, and overwriting
  an installed extension.
  These five models are hand-written abstractions of intended effects. They do not prove
  the Dart UI and controller implement the abstraction for every input; Dart widget and
  import tests exercise those paths separately.
- **`jar_nonempty.tla`** + `jar_nonempty*.cfg` — legacy cookie engine: the shared jar is never
  left empty across a superseded restore (spec: `per-site-cookie-isolation`).
  `Inv_JarRepopulated` (once nuked, the jar is always repopulated before the engine returns to
  rest); the `bail` demonstrator restores-with-bail and leaves the jar empty for the next
  activation to capture and persist as `[]` (the session-wipe). Standalone.
- **`activation.tla`** + the configs printed from `test/formal_model/checks.dart` — site activation at the granularity of its
  awaits (specs: `lazy-webview-loading`, `per-site-cookie-isolation`, `per-site-containers`,
  `webview-pause-lifecycle`). Taps, home, memory pressure, preloads, row moves and sign-ins
  land only when every flow waits on a platform reply, as an event does in Dart; what runs between two
  awaits is one step, and a flow handed the jar's turn takes it as any other step, unordered
  with the rest (the queue hands it on in a microtask). Where `kernel.tla`
  and `switchguard.tla` take a switch as one step, this splits it at every await the code has
  (nav load, conflict unloads, the pause of the site it leaves, the jar restore's five calls,
  the container, the target's resume) beside pressure unloads and moves. The pause it sends
  every other loaded site after its commit is unawaited and changes nothing modelled, so the
  walk answers it at once. Invariants: the shown site is loaded at rest (LAZY-007), one loaded
  site per base domain (ISO-001), no session lost or crossed (BUG-032), no priority-picked
  unload disposes the shown site or the live activation's target (PAUSE-006, BUG-033).
  `ColdStart` starts it at launch instead: nothing loaded, every session in its storage, the
  jar holding whatever the last session left, any site's, and the jar's clear queued for its
  first turn; notification sites load there as preloads, activations that do not show. Eleven
  planted mistakes, each a bug the code once had or would deadlock, are each caught (the cold
  start's `lateclear`, a clear queued on no turn of the jar, and `preloadbare`, a site loaded with
  no restore, among them; `keepturn`, a jar operation that ends holding its turn, is a
  deadlock, which every config here checks for: a behavior may end only in `Done`); six
  witnesses show the interleavings are reached. The same code under
  the same alphabet is enumerated in Dart by `test/activation_schedules_test.dart`, from
  launch too. Standalone, so `kernel.tla`'s proofs stand. A site's tabs (TAB-003, BUG-036)
  are the tab tables' flows under `activation_tabs.cfg`, its containers twin, beside
  webspace switches `activation_tabs_spaces.cfg`, under the router
  `activation_tabs_router_containers.cfg`, and with a link tab that a reroute runs as
  another site under one process-wide proxy `activation_tabs_reroute_containers.cfg` (a
  reroute or a rebind that moves the slot to another site opens it again, LIR-024:
  `Reach_Rerouted` and `Reach_Reopened`, with `noreopen` and `rerouteinplace` their
  mutants): which tab each webview, queued back stack and saved file holds the history
  of (`built`, `hist`, `queued`, `file`, the last keyed by the site the tab ran as), and
  the site each tab runs as and its link would run it as (`host`, `link`), with
  `Inv_TabShown`, `Inv_TabFiles`, `Inv_TabBound` and `Inv_TabActive`
  held across taps, pressure and go-home between the tab flows' awaits; `pointerearly` (the
  bug's first shape), `captureatreply` (its capture keyed after a rebind) and `takeany` (its
  restore side) are printed mutants. The plan's proxy and Tor rules are printed too
  (`ProxyContenders`, `TorDissenters`, over the environment's `Contending`, `Route`, `TorExit`
  and `TorRuntime`): `activation_proxy.cfg` and its containers twin, the router's shared
  session (`activation_router_containers.cfg`) and two Tor exits
  (`activation_tor_containers.cfg`) hold `Inv_OneRoute` (PROXY-008: running sites in one proxy
  scope run one route, running Tor sites one exit) across taps and preloads, and
  `preloadmismatch` is a background load that skips the check. A nested screen runs as a
  site beside the loaded ones (`nested`, the sites `Running`): the nested open is a flow of
  the activation table, and `activation_nested*.cfg` let a link open any site nested
  (`Linked`) while the page underneath takes no input; `nestedonce` (an open that does not
  ask again once the proxy moved) and `preloadunchecked` (a preload that commits beside the
  screen) are printed mutants. A background wake's headless checks run beside them too
  (`headless`, among `Running`): the wake is a table of its own (`BackgroundWakeEngine.table`),
  the app's lifecycle its `Background` and `Foreground` inputs (`fore`), and
  `activation_wake*.cfg` turn on the sites' notifications (`Notified`) and the lifecycle
  (`Waking`) to hold `Inv_OneRoute` and `Inv_ChecksOffScreen` (the app back on screen ends
  every check, NOTIF-016); `wakeunchecked` (a check that does not ask the rule) and
  `wakebesidetap` (one that goes up beside an activation in flight) are printed mutants. The
  DNS lists are a table too (`DnsBlockService.table`): a download of the app-wide level, of a
  level a site asks for, the clear, the startup sweep's prune and a settings import, whose one
  write puts the lists and the level in force (`dns`) and tells each live view its site's level
  (`told`, `ViewBlockers`). Each is asked for as it lands and joins the lists' queue (the `Dns`
  instance of `activation_lock`, the code's `_mutations`), and its turn decides it: a level
  held by then is not fetched again, a prune drops of what it asked only what is still held
  and not the app-wide level, an import of the level in force changes nothing; a running
  site's first view built and its last gone are the views' table (`ViewBuilt`, `ViewGone`,
  `ViewsTable`), and `activation_dns*.cfg` hold `Inv_Told` with the sites' levels
  (`SiteLevel`) and the levels a download picks (`DnsLevels`); `foldbeforelevel` (the views
  told with the level the fold replaces) and `builtatglobal` (a view built told the
  app-wide level) are printed mutants. A webspace chosen on the list is an input of the activation table too
  (WEBSPACE-013): it supersedes an activation in flight, waits for the device's online
  answer, and unloads, as choices, the loaded sites it stops showing (`Away`); the
  `activation_spaces*.cfg` hold the activation's invariants across it and `Inv_LeftHidden`
  (no site the switch left is on screen while it stands), and `spaceold` (the switch that
  superseded nothing) is a printed mutant. An archive close is a table of its own
  (`ArchiveController.closeTable`, ARCH-014): it takes the archive's sites off the list
  (`gone`) in one commit that supersedes an activation in flight, waits for the frame that
  unmounts their webviews (`views`), then deletes their containers (`boxes`), which a
  mounted webview's binding keeps; a frame mounts every loaded site's webview (`Frame`,
  hand-written), and a tap the close superseded deletes again a container it made for a
  site no longer on the list. `activation_archive_containers` holds `Inv_Sealed` (once
  closed, none of the archive's sites is loaded, on screen, mounted or on disk), and
  `closenoframe` (the deletes before the frame) is a printed mutant. The
  caps are constants too (`MaxLoaded`, `MaxResident`): the
  plan picks any evictable sites of the size the caps leave, and
  `activation_cap_containers.cfg` runs them at two and one.

  Part of it is printed from the code, so that part cannot drift from it. An engine written as
  a step table ([`lib/services/step_table.dart`](../lib/services/step_table.dart)) reads and
  writes the model's variables through one declaration each (`Var`, `Mutable`, `Indexed`,
  `Members`), so a guard or a write is one tree that runs in the engine and prints as TLA+,
  and the runner asserts after every step that nothing outside the arm's declared writes
  changed; `test/formal_model/main.dart` prints the tables' actions: `activation_tables` from
  `SiteActivationController`, `SiteUnloadEngine` and `CookieIsolationEngine`, and
  `activation_steps` (`Outcomes`) from `ActivationStep`. The inputs that start a flow (a tap,
  home, a preload, memory pressure) are steps of the activation table too (`Step.input`),
  printed as `InputTableStep`. An environment action the code runs as a step
  (`Step.environment`: a loaded site's webview let go of, `LetGoTable`, and its frame,
  `FrameTable`; a running site's first view attaching its DNS level and its last going,
  `ViewsTable`; the launch's clear of the shared jar, `CookieIsolationEngine.clearSteps`)
  lands as an event does, on no flow, and prints as `EnvTableStep`, which `Next` takes
  beside the actions `activation.tla` still writes by hand. One a lock grants (the clear,
  `granted: Lock.jar`) waits for the turn the launch queued for it, flow 0, before any
  input (`Launched_Jar`, which `Init` starts a cold launch from), and passes it on
  (`LaunchTurn`); one that waits on a call (`StepTable.awaitEnvironment`) lands at the reply,
  its call's writes and its arm's one action. A let-go its guard
  does not admit (a site not loaded, or no webview built) takes no step: its teardown runs
  in `Commit.none()`, which fails on a write of the model. So does another view of a site
  that has one (a popup, a nested screen beside the site's own), which leaves the site's
  `told` as it was; a view whose site no longer runs attaches untold, outside the table. A step that starts another table's input in its own turn
  declares it, a `Spawn` (a reroute or a tab rebind that moves a slot to another site
  opens it again, LIR-024):
  the runner starts it after the arm's other effects and its mark and asserts the input
  landed there once, an input landing in a step's turn any other way fails an assert, and
  the printer prints the input's effects in the step's action on the flow numbered next
  (`Starts`, which `Input` takes too), over the state the arm leaves; a behavior that would
  start one past the last input ends there (`Done`). An operator of the engines' own (`Evictable`, `Stale`,
  `Conflicts`, `Spare`, `Gone`, `Share`, the pressure plan's sets) is a `Def` in the engine
  that owns its variables, run there and printed as `activation_ops`. `activation_base.tla`
  holds the variables, the constants and the environment's operators (the inputs' timing,
  the ghosts); `activation_lock.tla` is a lock's turn, the SerialQueue's semantics, written
  once and instanced for each lock of the `Lock` enum over that lock's holder and queue
  (`Jar == INSTANCE activation_lock WITH ...`, printed into `activation_ops`), so a step
  waits on `Jar!Granted(f)` and takes the turn with `Jar!TakeTurn(f)`;
  `activation.tla` the environment's inputs (a row move, a page signing in, the launch
  clear), the invariants and the witnesses. A mistake in a table or a definition is a mutant,
  a copy with the fault printed beside it under `mutants/<name>/`; a mistake in the environment
  is a `Mistake` value. Every check of `activation.tla` is a value of an enum in
  `test/formal_model/checks.dart`: an `ActivationWorld` (its constants and the invariants that
  hold there), a `Witness` it must reach, a `Mutant` with the invariant it breaks and the
  worlds it breaks it in, a `HandMistake`. Each prints as one config, and `check.sh` runs the
  list (`checks.tsv`), so a mutant that names no check does not compile. A check of a
  mutant or a witness checks only the invariant it expects violated: the world's own check
  holds the rest on every state. A mutant is planted in the code too: the runner takes its
  tables and definitions in place of the code's inside `Planted.run` (`planted`,
  `mutants.dart`), and `test/planted_mistakes_test.dart` names, per mutant, the schedule
  script the walk breaks with it planted and holds without it, or owes why no script
  reaches it, a list that only shrinks. The printed modules and configs are derivatives:
  `verify.sh` writes them under `build/formal/`, and nothing commits them.
- **`proxy_failclosed.tla`** + `proxy_failclosed*.cfg` — proxy fail-closed (specs: `proxy`,
  `ip-leakage`). `Inv_NoDirectWhenProxied` (a non-DEFAULT-proxy site blanks the load rather
  than falling back to a direct connection when the proxy can't be built); the `failopen`
  demonstrator falls back to direct (the empty-address / swallowed-throw / null→direct leak).
  Standalone. (Complements `proxy.tla`'s coherence invariant with the no-leak-egress one.)
- **`trace/`** — the model↔code conformance bridge (below). `trace/check_steps.sh` holds the
  code to `activation.tla` step for step: each step the engines mark (`ActivationStep`, whose
  names and outcomes the model's `Outcomes` is printed from) is recorded with the
  projected state after it, every schedule's marks are merged into one trie per page, and TLC
  walks the model in lockstep with the trie, requiring every node to be reached: each
  schedule is a run of the model, step for step. Reached, not followed from every matching
  state, since a choice the model makes before the code shows it (the cap's pick, named by
  the unload after it) leaves states no later step follows. Branches no schedule
  takes are listed in `trace/steps_uncovered.tsv` with their reasons; a copy of a trace whose
  first nuke leaves the jar full must be caught.
- **`proofs/`** — TLAPS deductive proofs for **unbounded N** (the bounded-TLC backstop). See
  [proofs/README.md](proofs/README.md): `Inv_CurrentLoaded` is proved for all `N >= 1`
  (51 obligations, machine-checked by tlapm).
- **`lean/`**: Lean 4 proofs, over any action well formed over its printed footprint, of
  when a check may be split (below, [What a footprint licenses](#what-a-footprint-licenses)).
- **`why3/`**: engines proved from the Kernel their Dart compiles to, each planted mistake
  caught (below, [Engines proved from their Kernel](#engines-proved-from-their-kernel)).
- **`check.sh`** — fetches `tla2tools.jar` if absent and runs the full TLC matrix (good + the
  demonstrators + reachability witnesses + archive byte-identity + trace conformance), with
  the printed modules from `FORMAL_MODEL`. `FORMAL_ONLY=<SECTION>` runs one section. The
  runs are independent, so they go concurrently, `FORMAL_SLOTS` cores at a time (default:
  all), and report in the list's order; one that did not behave prints TLC's error and the
  rest still report, so each that did is remembered, and the suite fails at the end. A run
  takes the share of the cores its last time (kept under `FORMAL_CACHE`, default
  `~/.cache/webspace-formal`) is of all of theirs, and the longest start first, a run with
  no time yet counted as the mean. A run with no timing history gets half the cores
  (at least one); a sole uncached run gets all of them. The pool keeps their total
  within `FORMAL_SLOTS`. While waiting for a result, the report prints its workers,
  elapsed time and latest TLC progress every minute (`FORMAL_PROGRESS_SECONDS`).
  Only a run that behaved keeps its time, and no run writes a checkpoint. On a machine
  that stops a command after a while, `FORMAL_RUN_BUDGET=<seconds>` gives a run at least
  the workers its last time needs to end within that much, and `FORMAL_DEADLINE=<seconds>`
  starts no run that would end past it: such a run is deferred, the suite exits 3 naming
  each, and the next suite remembers every run this one finished.
- **`verify.sh`** — the one way to run all of it: prints the modules and writes the walk and
  step traces (`flutter test`), then `check.sh`, `trace/check_steps.sh` and the TLAPS
  proofs. CI does not run it; run it before pushing a change under `formal/`.
  The schedules record their traces in `FORMAL_SLOTS`
  shards side by side, dividing the largest sweeps by script and assigning other
  tests whole (`SCHEDULE_SHARD`), each into its own directory, and the replay
  merges a configuration's shards into one trie, a node by its parent, label and state, so
  what it replays and counts does not depend on how many shards ran. The expanded test
  reporter is selected explicitly: the startup handshake waits for its loading line
  before starting the next shard, which GitHub's default reporter does not emit.
  [The schedule profile](schedule-performance.md) records the measured frame-checking
  costs, local before/after timings and how to repeat the measurements.
  [The TLC profile](tlc-performance.md) records model-evaluation costs and
  the checked guard-order optimization.

## Run it

```bash
./formal/verify.sh          # everything: needs Flutter, Java, Python 3, tlapm
./formal/verify.sh --fast   # the printed modules and activation.tla only
./formal/verify.sh --resume # everything, keeping what a stopped run finished
```

`--resume` keeps `build/formal`: the printed model and each schedule shard are
reused while [`input_key.py`](input_key.py)'s key is the one they were made
under: the printed model's over every committable file, a shard's over the
files the schedules test can read (what it imports, the asset trees, the
pubspec, and each file its sources name by path), so editing a script, a
document or `levels.tsv` keeps every shard. TLC, the replay and TLAPS answer from
their memos. On a machine that may be replaced mid-run, point `FORMAL_CACHE`
and `TLAPM_CACHE_DIR` at a path that outlives it.

A complete run without verification caches:

```bash
cold_dir="$(mktemp -d)"
FORMAL_CACHE="$cold_dir/tlc" TLAPM_CACHE_DIR="$cold_dir/tlapm" \
  FORMAL_RERUN=1 ./formal/verify.sh
```

Or directly:

```bash
java -cp tla2tools.jar tlc2.TLC -config formal/kernel.cfg                  formal/kernel.tla  # passes
java -cp tla2tools.jar tlc2.TLC -config formal/kernel_conflict_repaint.cfg formal/kernel.tla  # liveness violated
java -cp tla2tools.jar tlc2.TLC -config formal/kernel_conflict_evict.cfg   formal/kernel.tla  # safety violated
```

The demonstrators' counterexamples are the point. The repaint one is a lasso ending in
`surface = "blank"` stuttering forever after `BackBypass` sets `frozen = TRUE` — the model
showing the exact interleaving that wedges the screen. The evict one is a short trace
reaching a state where `currentIndex \notin loaded`.

## Engines proved from their Kernel

`why3/check.sh` proves an engine's own code, not a model of it: `dart compile kernel`
compiles the engine, [`kernel2why.dart`](why3/kernel2why.dart) translates its class from
the `.dill` into WhyML, and Why3 proves it with Z3 against `<engine>.spec.mlw`, which holds
only contracts (a predicate, each method's `requires`, `ensures` and `writes`, and lemmas
written as code over the methods). Nothing generated is committed; it is written under
`build/formal/why3/`.

- **Frames.** Why3 checks each `writes` clause both ways: a method that writes a field its
  clause leaves out is rejected, and so is one that never writes a field its clause names.
- **Constants.** A static const `int` of the class is printed as a logic constant, so a
  contract reads `ticksPerRequest`, never the number.
- **Planted mistakes.** Each engine in [`why3/check.py`](why3/check.py) lists mistakes as
  text replaced in a copy of its source. The check requires the unchanged source to prove
  every goal, and each mistake to fail where it names: the frame check or a method's goal
  as written, and for a frame mistake, which method's goal still fails once the `writes`
  clauses are taken out, so the contracts catch it apart from the frame. A mistake whose
  text left the source fails the check, so the list follows the code.
- **Toolchain.** `package:kernel` is read at the SDK tag of the app's Dart
  (`fvm dart --version`), fetched once into `FORMAL_CACHE`, so the translator's AST is the
  one the compiler wrote. A Flutter upgrade moves the tag, and an AST the translator no
  longer matches fails to compile, which fails the check.
- **What a proof here trusts.** Each of these is taken, not proved:
  - the Dart front end, from source to Kernel, and everything below Kernel (the VM, the
    AOT compiler, the runtime): the proof is of the `.dill`;
  - the translator, `kernel2why.dart`, whose output is checked only by Why3's type checker
    and by the planted mistakes it must keep catching;
  - [`dart.mlw`](why3/dart.mlw), what the proofs take of `dart:core` (below);
  - Why3's transformations and the provers: a goal Why3 cannot encode for a prover fails
    the check, never passes it;
  - that Dart's `int` is 64-bit (the VM and AOT; a web build differs), and that only the
    engine's own library writes its fields (they are library-private);
  - every call that leaves Dart (a platform channel, `dart:ffi`, an `external`): a method
    that makes one does not translate, and the host that calls the engine is outside the
    proof.
  - that a function value returns the same result for the same arguments: a callback a
    method takes, or a closure it builds, is a WhyML function, so a callback that reads
    or writes state the proof cannot see is outside it (one returning `void` does not
    translate). With no contract a closure built here may run statements: it stays a
    WhyML function where it reads and changes only its own locals and asks no code not
    seen, which the translator checks over the finished module (`statefulClosure` in
    `kernel_translate.dart`); one a constructor of the app's only keeps in a field, one a
    member answers whole, and one that may throw are each proved apart as a function of
    its parameters and of any values of what it captures, each holding the class
    invariant of what it captures and is given, and is kept as some function, since such
    a function is only ever called as code not seen or as a parameter, whose call may
    throw; a call of a function a member is given (other than inside a closure, whose
    own call is where it throws) may throw, so the closure may;
  - that a `try` may leave by any of its `catch` clauses, or rethrow, wherever its body
    could throw: a clause is a choice the proof makes for every case, never a reading of
    what was thrown, and one that reads the exception does not translate.
  - that a method of another of the app's classes, called where the class's fields are
    all final values and the method sets no field and changes no collection, returns the
    same result for the same object and arguments, or throws: its body is proved in its
    own module, not at the call (`readOnly` in `kernel_calls.dart`); `Uri.replace` is
    taken the same way, a function of the Uri and the parts it names.
  - that Dart's generics are sound: in a proof with no contract a value of a class's type
    parameter is held as an object, and read back as the type it is read through, and the
    check the front end puts where a covariant type parameter meets a value of its own
    type (a cast to the type the value already has) passes;
  - that the program is closed: an abstract class of the app's is a family only of the
    classes the compiled program has, and nothing outside it extends one;
  - that a function, constructor, method or getter of the SDK given no callback and none
    of the program's objects (only the SDK's values and enums), on a value of the SDK's
    that cannot change, runs none of the program's code and changes nothing it holds:
    some value, or a throw. `EnumByName.asNameMap` and `byName` also read the list they
    are given and change nothing. So does a `Random`'s int below its bound, and a zone's
    value read by a key of the SDK's; an object's `runtimeType` is some `Type` where no
    class of the program's answers it;
  - that a pattern's capturing groups are those its text opens, and a group at its top
    level, with no `|` there and not repeated zero times, takes part in every match: the
    translator reads a constant pattern so (`regexpGroups`), and a text it cannot read
    whole gives no facts.
- **Z3's options.** Z3 4.8 leaves a ground goal over maps, options and bit-vectors
  unsolved once any quantified axiom sits beside it, and closes it with relevancy off.
  The check writes that Z3 as a Why3 prover alternative of its own (`why3.conf` under
  `build/formal/why3/`), keeping the driver `why3 config detect` chose. A goal it leaves
  open goes, alone, to the next prover: Z3 with relevancy off and without its int2bv
  translation, which turns each `bv2int` into arithmetic over the bits and exhausts its
  steps on a list of indices; then Z3 as configured, with more memory, as relevancy off
  lets a goal that needs a quantifier's witness exhaust it; then CVC5, which proves at once
  a congruence over a record's 64-bit field read as an integer that Z3 4.8 times out on.
  Any of them proving a goal proves it. Each prover is bounded by its steps, not by time,
  so a run proves the same goals on a loaded machine as on an idle one; the last two,
  which take only the goals left open, count ten times the steps.
- **Remembered proofs.** A module whose every goal proved is remembered in
  `FORMAL_CACHE/why3` by what its proof rests on: its text, the texts of the modules it
  uses, `dart.mlw` and the provers as configured; so is a planted mistake's outcome, by the
  modules it changes. A run proves only the modules an edit reached, and a module that
  changed is proved again whole.
- **Modules.** Each method is a module of its own, over the types and the spec's preamble,
  the lemma groups its section names (`uses`) and the contracts of the methods it calls: a
  lemma one method needs is not in the context of another, where Z3 would instantiate it
  for nothing.
- **Asserts.** A Dart `assert`, and a constructor's assert initializer, is a goal: it
  raises an exception no contract lists, so Why3 proves it cannot fail.
- **Objects.** A class of the app the engine reads but does not translate (`SiteTab`) is an
  abstract type: a member the code only reads is a function of the object, and a field the
  library assigns is a map from objects held in a global (`st_parentId[t]`), so a contract
  says which objects a method writes and that the rest keep their values. A constructor of
  one makes a fresh object (`alloc_siteTab`), its contract from the spec's `new` section.
- **Iterations.** A walk over the tabs (`by_id`, `chain`) is an abstract function with a
  first value and a step axiom triggered on the next value: a recursive definition lets Z3
  unfold it without end. A step taken by name, and an induction stated over every tab or
  every two steps, is a ghost function the proofs call, not a lemma Z3 would match: as an
  axiom its trigger is any value of the walk, and each instance makes the next. A lemma a
  method needs carries its own trigger (`let lemma l () ensures { forall ... [t]. ... }`),
  the step a walk stops at as a count of the ids it has seen, so Z3 instantiates it only
  where a loop's state names that count. A property the code checks by count is stated by
  count (no id twice is `ids_in tabs n = n`), with a ghost function proving it the same as
  the pairwise statement.
- **dart.mlw.** What the proofs take of `dart:core` is trusted, except a function it
  defines with a body, which the check proves first. `Core` is what the proofs against a
  spec take; `More`, what only the proofs with no contract take, is kept out of their
  context, since a quantified fact more can cost a spec's goal its steps (the facts `More`
  adds cost `TabLifecycleEngine.normalize` one). A length is given both as a number and
  as the vector of that number, as Z3 does not find from the number that two equal lengths
  are one vector.
- **What it covers.** `SurfaceRepaintEngine` (43 goals, 7 mistakes), the DNS level mask
  builder and `dnsLevelBit`/`dnsLevelNeedsDownload` (32 goals, 8 mistakes), and every
  method of `TabLifecycleEngine` (1637 goals, 46 mistakes, each method at least one): the
  tree's order, moves, drops, closes and reopens as well as its checks. Dart's
  `int` is a 64-bit vector, so overflow wraps as on the VM; maps, sets, lists (as
  sequences), nullable types (as `option`) and loops (with invariants from the spec) are
  taken. The check prints how many methods of the classes of the libraries a device build
  compiles the translator takes (with a Flutter SDK; else those plain Dart compiles), and leaves
  `coverage.txt` naming what blocks the rest, by count.
- **With no contract.** `kernel2why.dart safety` translates every method it takes of every
  library a device build compiles (with a Flutter SDK; else those plain Dart compiles, each
  under `lib/` that no import takes to Flutter, and what it imports), each named by its
  file's name, which the translator holds unique, each in a file with what it calls, and the check proves them with no
  spec at all: only what Dart itself obliges, no null unwrapped, no index out of range, no
  division by zero, no negative shift, every assert. What the code says stands in for a
  contract: the asserts a method opens with are what it requires of its caller, what a
  class's constructors make of its final fields holds of every instance as one
  constructor's facts or another's (what each asserts of the fields it sets from its
  parameters, which may hold null, and the constants it sets them to), an enum's fields
  hold constants, a
  counting loop's counter stays at or above where it starts, a list a loop changes only by
  setting elements keeps its length, a string literal has its length, and a static function
  of another library the code calls is translated from its own Kernel. A method is safe when
  every goal of its own code proves: what it calls is in its file to be used, what it
  answers any value of its type and whether it throws or returns as written, and is proved
  in the callee's own file; one left open says either that the code relies on a fact
  nothing in it states (a loop's index within a list it does not say it walks) or that the
  model of `dart:core` is too coarse to see it, and `safety.txt` under `build/formal/why3/safety/`
  names each with its open lines. Its planted mistakes are `SAFETY_MISTAKES`, each a method
  safe as written and open in a copy with the mistake: an index past a list, a class
  invariant dropped, a substring cut too short, a null unwrapped, a constructor whose
  kind is left without the value it goes with (`settle_kind_without_its_time`,
  `settle_time_may_be_absent`), a package's header length used though it may be missing
  (`crx3_header_read_unchecked`).
  Safe means none of those can happen on any input its assumptions allow; it does not mean
  the method returns (a loop is `diverges`, and termination is not proved), that its
  arithmetic does not wrap, or that it throws nothing: a `throw` the code writes is allowed.
  Assumptions that contradict each other would make every goal prove, so each method with
  any also gets a goal that `false` follows from them, which must not prove: a method
  where it does is VACUOUS and fails the check (planted: `level_asserts_contradict`).
  A loop the code gives no fact about leaves its method open; `invariants/` holds loop
  invariants a model proposed for such methods, one `<stem>.mlw` per class in the spec's
  `(*@ loop <function> <n> *)` form. The translator adds each to its loop, where the
  prover holds it as any invariant (true on entry, kept by every iteration), so a wrong
  one cannot make a method safe; the check fails on one that names no loop the code has,
  and on one whose method does not then prove safe, so only proposals that close a method
  are kept (planted: `best_may_reach_k`, `counts_one_longer`).
  A caller sees a callee only by its signature, so a goal that rests on what a helper
  returns stays open too. A proposal may say what a method returns
  (`(*@ ensures <method> closes <stem>/<caller> ... *)`): the translator adds
  it to that method's clauses everywhere it is translated, so its own file proves it from
  its body and every caller takes it. The check keeps it only while the method proves
  safe with it (planted: `host_ends_before_the_url`), each caller it names proves safe
  with it, and each of those is open again without it, so no fact is kept that no caller
  needs (planted: `host_bounds_for_extract_host`).
  A collection is a value in WhyML, so a change made in place through one name of it is
  not seen through another. A cascade (`xs..add(1)`) and a final local that only names
  another local or a field of its class never assigned anew are read and written in that
  place, as is an entry made and added to (`(m[k] ??= []).add(x)`); any other second name
  of a collection that changes in place while the name is in scope (unless every other
  name it had as it was bound is a local of the method not read again, so only the new
  name shows a change; planted: `alias_emptied_read_by_first_name`), a collection walked
  while the walk changes it, or one kept by another (a field, a collection, a record, a
  callee that keeps what it is given) and read again by its own name once anything may
  have changed it, refuses the method (`kernel_alias.dart`) rather than prove it from a
  copy (planted: `alias_emptied_before_read`, safe from a copy). Only a change at a type
  the kept collection, or one it holds, may be counts for it: emptying the list that held
  an icon's bytes leaves the bytes as they were, while typed data may be a view of other
  typed data and a lazy iterable a view of any collection (planted:
  `kept_bytes_changed_after_keep`, `kept_bytes_changed_through_byte_view`). A field's collection kept
  by another holder is refused where the field's library or the holder's changes in place
  a collection of a type it could be, by whatever name: a parameter of a generic type by
  what each call gives it. A collection the code makes and hands on only as it answers,
  or gives once to a call that hands it to no other code, is no field's (planted:
  `kept_list_sorted_by_another_name`). Code in a third library is taken not to change a
  field's collection in place. A collection kept by an
  object and changed by that object's method is refused too, though the translator does
  not yet call another object's methods, so no planted mistake reaches that rule.
  An async method is taken as its body with each `await` a point where any other code may
  run: what that code can reach (this object's fields, the program's static collections,
  other objects' fields) holds any value after it, as does what the await answers, and an
  alias of a field does not stand for it across one (planted: `state_kept_across_await`).
  `unawaited(f)` is the same point, since the rest of `f` runs later, and so is a call of
  a function value, which is code the method cannot see; a collection given to one is
  refused (planted: `state_kept_across_callback`). What another object answers is read as
  fixed only where it cannot move: a field that is final, not late and no collection, or a
  getter over such fields reading no static that moves, the clock or a handle; anything
  else is a map from object to value, given any value at each of those points (planted:
  `view_kept_across_await`). A read-only method of another object is a function of its
  object and arguments on the same terms: every argument frozen (an enum, a value of the
  SDK's, or an object of the app whose fields are frozen and below which every class in
  the program is), and no read of what moves. That rule has probe coverage only, as no
  translated method yet calls such a method across a point where code runs.
  A class may hold a stream, a timer, a file, a native handle or an object of another
  package (`Enum` among them) as a value nothing looks into. A few reads and acts run
  none of the program's code (`Timer.isActive`, `Timer.cancel`,
  `StreamController.isClosed`, `Completer.isCompleted`, a stopwatch's) and the handle's
  own fields, each any value; any other getter, call or constructor of one is code not
  seen given no function, which may run what the app registered with it (a sync
  controller's listener), so it changes what an await changes, may throw, and answers
  any value, and a collection given to it is refused. A handle tested for, cast to or given as another kind of
  handle (a `FileSystemEntity` as a `Directory`, a `ZLibDecoder` as a `Converter`) is
  some handle of that kind, and one the SDK makes once (`gzip`) is some handle too.
  A global of a value type or a handle is any value of its type wherever it is read, a
  write of one only works out what it writes, and its first read may throw unless its
  initializer is a constant or a literal, as a static runs its initializer when first
  read; so may that of any static the translation reads. A test of a class's type arguments, which the model erases, answers either
  way, as does a checked cast to them; a `Map.from` at other types is a new map or a
  throw. A call of a member whose leading asserts the logic can state is preceded by
  those asserts on its arguments, so the caller proves them (`asked call outs`); an
  assert the logic cannot state is left to the callee's own check. A constant object of
  a class with read-only fields is a value with those fields' values, a one-field record
  is its field, and `FutureOr<T>` is a future of `T`. A switch over a string, an int, a
  bool or an object matched against constants of one of those is a chain of tests, a
  method that calls itself is a `let rec` that may diverge, and methods that call each
  other are one `let rec ... with` group, each of which may diverge and, where one may
  throw, may throw. `replaceAllMapped` runs its function on every match of the pattern,
  in order, and answers some string; `Map.addAll` binds what the map given binds, over
  what the map held; `singleWhere` throws on a second match; `Iterable.generate(n)` is 0
  to n - 1; `rethrow` throws again; `setAll` replaces the elements from its index or
  throws; a call that answers `Never` throws. A loop's element is the collection's own,
  so a change of it in place is one of the collection it came from.
  A value a pattern caches behind a flag (Kernel reads each matched value once, in the
  `&&` chain its cases make) is read again where it is used when it has no effect and is
  the same each time: a final variable, a record's field, a core map's or list's read with
  constant arguments, a core equality or null test, or another such cache; the flags'
  branches would otherwise multiply the goals past what why3 can hold (planted:
  `pattern_read_past_its_match`).
  A record given where a record of a class's type parameters is asked for is made again
  at that type, each field held as an object; a set where a list or iterable of objects
  is asked for is its elements in some order; a queue or a typed list of the SDK's where a
  list is asked for is some list of its elements, as it is a handle; an object where its
  base class is asked for is some value of the base when every field of the base and the
  classes above it is final and no collection, so nothing done through it can be told
  from the object itself; an optional positional argument left out is its default; and a
  static RegExp made once from a constant pattern has that pattern's groups, each group
  the pattern always takes part in there in every match, and is made without a throw where
  this VM, whose engine the app runs on, compiles the pattern; and an object of a class with
  no subclass and only final fields is what one of its constructors made, each field it
  reads null, never null, a literal or an enum's value as that constructor fixes it.
  A class whose `this` reaches nothing but its own members, with no closure and no async
  member, keeps a private int field that starts at 0 within the length of a final string or
  bytes field it is compared with, or of a private final list none of its members resizes,
  as a Why3 type invariant its methods are held to; where any of them leaves it unproved,
  the class is translated again without it. A list's bound comes with a lemma, proved where
  it is stated, that two words of one unsigned value are one, which a test of the field
  against the length needs and every other goal is spared. An enum's
  `name` is the name each of its values is declared with. A lower- or uppercase copy of a
  string has its length, a split of a non-empty string has a part, a match ends within the
  text it was made on, `matchAsPrefix` matches at the index it is given, `indexOf` answers -1 or an index
  within the string in signed order as well as unsigned, and a static
  pattern with no anchor that matches the empty string matches at every index. A leading
  assert over a list's length is a precondition the callers prove. A loop whose condition
  reads an int it changes is given bounds to try, that int at least 0 and at most the
  length of each list or string the loop indexes (`[@candidate]`); a module that does not
  prove without them is proved with them, each bound whose own goals fail is dropped and
  the rest proved again, twice at most (Houdini), so a wrong guess only leaves a method
  open (planted: `inferred_bound_one_past`).
  Today 5646 of the 5885 methods it takes prove safe, 1330 of them with an obligation to
  discharge (24725 in all), 31 of them closed by proposals, and none is vacuous;
  236 are open, 3 do not yet translate to well-typed WhyML and none outgrows the memory
  one why3 is given, which would stop it rather than read as proved. A module whose
  goals outgrow it is proved again forward, each function's goals by strongest
  postcondition (`vc:sp`): a lowered switch leaves its block by a raise at each case,
  and the default goals copy what follows once per exit, so blocks in a row multiply
  where forward they grow with the code (planted: `forward_reads_past_a_list`). Of the 6652 methods of the
  classes of the libraries a device build compiles, it takes 1068: a conditional
  import is followed down the branch a device takes, which the app writes second.
- **Not floored.** `levels.tsv` does not count it, as it does not count LEAN: both skip
  where their tool is missing outside CI, and a floor would then fail every such run. The
  check holds itself instead: every mistake listed must be caught, and the list only grows.

Adding an engine is an entry in `ENGINES` (its library, class, spec and mistakes) and its
spec file.

## Testing the model itself (per-requirement matrix)

A model can be wrong: vacuously true, over-constrained, or asserting a mis-stated invariant.
`check.sh` is a two-sided test matrix that guards against this — the same red/green discipline
as code tests, applied to the model:

- **NEGATIVE (anti-vacuity)** — `*_conflict_*.cfg`. A deliberate mutation that breaks a
  requirement MUST be caught. Proves the invariant actually *constrains* something rather than
  holding for free. `bypass` → `RepaintLiveness` violated; `evict` → `Inv_CurrentLoaded` violated.
- **POSITIVE (anti-inertness)** — `*_reach_*.cfg`. A reachability witness (`Reach_*`) used as an
  invariant that MUST be violated, so TLC's counterexample *is* the proof that the legal behavior
  the green checks rely on is reachable. Guards against a model that satisfies everything because
  nothing happens (a blank attach never occurs, a site is never switched, nothing is evicted).

Each requirement contributes a (positive witness, negative mutation) pair. A green safety/liveness
check is only meaningful alongside a passing positive witness — otherwise it may be vacuous. The
remaining gap (model faithful to the *code*, not just the *spec*) is closed by trace conformance.

## How a module is structured (rely-guarantee)

```
Module(spec) = {
  owns:      state variables this spec alone mutates
  actions:   its transitions over (owned ∪ shared) state
  invariant: the property it must preserve (its Then-clauses)
  contract:  rely      = what it assumes others won't do to shared state
             guarantee = how it promises to touch shared state
}
```

- **Disjoint state ⇒ composes for free.** A spec that owns its variables and reads/writes
  nothing shared cannot interfere; it does NOT belong in the kernel. Most specs are here.
- **Shared state ⇒ must check interference.** Two modules writing the same shared variable
  can each preserve their invariant alone yet violate it jointly. That check is the kernel.

## Composition by footprint

The rule above, applied to the flows the code runs. A flow's footprint is the model's
variables it reads and writes. A table action's is a function of its declarations: every
leaf of a step table says what it reads (`Reads`), every operator unions its operands', a
hand-written string names what it reads, and the printer writes each action's as
`activation_footprints.tsv`, resolving the definitions the engines own through their
bodies. `footprint.py` reads every action's from its printed text as well (written:
primed; read: named unprimed, through every operator it calls) and which actions each
world takes from TLC's coverage of the world's holding check, which `check.sh` records.

- **Declared and printed agree:** a table action whose declarations read or write other
  than its text does fails, and a read dropped from a declaration is planted on every run.
  The base's operators a table calls (`BaseOp`) are read from their text until the base is
  printed too.
- **Declared and run agree:** the walks and schedules record what each step reads as it
  runs (`StepReads`) and fail on a variable its printed footprint does not name. A step's
  reads are its pick and guard, its landing, what its platform call reads while out
  (`Call.reaches`, its port's) and what a call its arm enters reads as it is issued, the
  last charged to the arm's action, which prints what the call records (`Call.reads`). A
  `Note` declares what it reads, which only the code reads, so the gate holds the note to
  it beside the footprint. A read no step's arm prints yet is listed in `owedReads`
  (`test/helpers/walk/footprint_reads.dart`), which only shrinks.
- **A port reads what it declares:** what a port's own code reads is plain Dart, which
  no step notes, so `test/port_reads_test.dart` follows it from the resolved AST: each
  port's `of:` closure and every member of the interface it hands a table, through every
  call into this package (an interface call to every implementation), up to the first
  await every path takes. A field that holds a variable of the model must be one the port
  declares; what a port reads beyond its declaration is listed in the gate's `_owed`,
  which only shrinks, and a planted port that reads `loaded` undeclared is caught. A port
  names only what its calls reach (the jar's cookies and its stored sessions are two
  ports).
- **A flow's row is its own:** every action writes `fl` only at its own flow
  (`fl EXCEPT ![f]`), so two actions meet on `fl` only where one reads another flow's row
  (`Kinds`, `LiveTarget`), never by both writing their own.
- **A read of other rows names them:** `Expr.inFlight(kind)` (`"<kind>" \in Kinds`) reads
  the kind of the rows of that kind, `LiveTarget` the newest tap's version and site
  (`RowRead`). The printer follows every table's arms by place name to the kinds a row
  can hold at each place (an input gives it, an end leaves none) and prints each action's
  kinds and the fields of its own row it writes, so a reader meets only the steps that
  can write a field it reads in a row of a kind it reads. A table action whose text reads
  `fl` and declares no rows fails, and such a drop is planted on every run.
- **What an action needs is read off its guards:** each constant of the model is a
  `ModelConst`, and a leaf that reads one says what it needs (a set a world fills, a
  switch set or left); `/\` unions needs, `\/` and `IF` intersect them, an arm after a
  branch on a switch needs the other setting, and a place needs what every way there
  does, kind by kind: a branch on the flow's own kind (`isKind`) lets only that kind
  through, so the graph follows each kind of flow apart. Needs are necessary, never sufficient: every world that takes an action gives its
  needs (`activation_worlds.tsv` says which constants a world sets), and a need planted
  on an action a world takes without it fails every run. What a value needs to be false
  (`unless`) is carried too, so an arm needs the failing of every branch before it, and
  a choice of next place needs its condition.
- **Worlds are printed where two actions meet** (`test/formal_model/worlds.dart`): for
  every pair that shares a variable and that no world written in `checks.dart` gives
  both their needs (for some kind of flow each runs in), the printer makes the smallest
  world that does. A variable only some of an action's arms write meets the other action
  only where one of those arms is taken, so the pair needs what those arms need
  (`armed`): the reroute's flip leaves `loaded` only under one process-wide proxy, so a
  view that goes needs that proxy to meet it. A pair whose arms' needs contradict, or that
  would set one operator two ways (the router's contending slots beside the one
  process-wide proxy), runs in no world. The world takes its constants from the needs
  (an operator set where one does, with what it needs beside it to matter: a route
  split with two routes contending), a
  warm start unless a need asks a launch (`WarmInit` leaves loaded only sites one
  route and one exit can hold), at most three inputs, and only the inputs that start
  the pair's kinds of flow (`Allowed`, which a written world leaves whole unless it
  names its own, and then hosts only the pairs whose inputs it allows). One world per
  setting takes every pair that needs it, and holds every invariant. The pairs the
  printer computes from the declarations (`activation_pairs.tsv`) are the gate's: the gate
  fails where they differ from what the text shares. The environment's actions are
  printed, their footprints from their steps as a table action's are, and the base's
  operators declare theirs (`BaseOp`), each held to its text.
- **Unreached actions are named:** a table action no world takes is checked by nothing,
  so it is taken in some world or listed in `untaken.tsv` with why none can; an
  unlisted one is planted on every run.
- **The gate:** two actions that share a variable are both taken in one checked world,
  or the pair is listed in `footprint_debt.tsv`, which only shrinks. A new pair no
  world takes together fails, and so does a listed pair one now does; both are
  planted on every run.

- **Disjoint footprints are checked apart:** no interleaving of the two can break what
  each holds alone, so neither model grows by the other.
- **Overlapping footprints are checked together,** in one model or against a
  rely/guarantee contract as `kernel.tla`'s modules are.
- **A new flow costs its own checks plus one per flow it overlaps,** not a larger
  monolith. A model that takes every flow into one `Next` has stopped scaling and
  is split.
- **Debt:** `activation.tla` holds every activation-side flow (taps, preloads, pressure,
  tabs, nested screens, wakes, the DNS lists, webspace switches) in one `Next`, so each
  added world multiplies the base config's time.

## What a footprint licenses

`lean/` proves, once, over a generic printed action (a read set, a write set, a step that
changes nothing off its writes and whose enabledness and writes depend only on its reads),
what the composition above may assume. `lean/check.sh` builds it, fails on an open proof,
and is `verify.sh`'s LEAN step, which skips without `lake` and fails without it in CI.

- **`commute`**: if neither action writes what the other reads or writes, `a ; b` and
  `b ; a` are one relation and neither enables or disables the other, so their
  interleavings need no joint check.
- **`frame_preserves`**: an action that writes nothing an invariant reads preserves it, so
  a TLAPS case `Inv /\ A => Inv'` for such an `A` need not be written.
- **`cone`**: an invariant holds in every state the system reaches iff it holds in every
  state its cone reaches (the actions that write what it reads, closed under writing what
  an action in the cone reads), from the same `Init`. A world that takes the cone checks
  the invariant in full. The reads must include the guards' (a removed writer could be
  what enabled a kept action), and the cone is closed over every action of the system.
- **`pairwise_unsound`**: three actions where every world of two holds an invariant the
  three break, so the footprint gate's pairs are coverage, not soundness.

`test/formal_model/main.dart` prints the activation model's footprints as
`model/lean/Footprints.lean`: every action's declared reads and writes, each world's
constants, inputs and invariants, and what each way to an action needs. There
`every_invariant_licensed` decides that every invariant is checked in some world that takes
its whole cone among the actions its constants allow, so that world's result holds for
every input; a copy whose worlds allow no input must fail it. No invariant's reads are
declared in the code, so each is taken to read every variable; and the scheduler (`Calm`,
`Idle`, `Input`, `Did`) is read and written by every action, so every cone is all of a
world's actions and only a world that allows every input licenses an invariant. A smaller
world needs a lemma over the scheduler first: that dropping the flows of a kind only makes
`Calm` and `Idle` truer and leaves the input budget and flow numbers in step.

`activation_calm.tsv` names each reply (a step the printer guards with `Calm`) and the
steps between two awaits whose footprints it meets: one writes what the other reads or
writes. A reply that meets none reaches the same states without `Calm` (`commute`'s
premise), so the replies marked `yes` are the ones whose correctness rests on Dart's
run-to-completion. TLC agrees on the delete table: dropping `Calm` from `DeleteDropReply`
breaks `Inv_Retired`, and the other two replies hold without it in all 21 worlds.

## Verification only grows

`levels.tsv` is the floor of what `verify.sh` checks: TLC configs that hold, planted
mistakes caught, witnesses reached, traces replayed, the end states and states the full
schedule search reaches in the sample worlds (`ends`, `states`), proof obligations
discharged. `verify.sh` counts each in the run and fails when one falls below its line,
and prints the new count when one rises, to be committed as the new floor. A refactor
therefore cannot quietly check less: a flow rewritten in another form prints the same
model, and a check is retired only when its replacement has caught the same mistakes.

The replayed steps are printed beside the floors, not floored: they count the reduced
search's schedules, which fall whenever the reduction learns a footprint (a step moved
into a table). `ends` and `states` replaced them as the floor; the full search never
prunes, so the reduction cannot move them, and `activation_schedules_test.dart` holds both
plants (an input the code drops lowers them; a change to the reduction alone does not).
A fall of the steps by more than 3% under the same printed footprints warns, since only
the code's own schedules shrinking explains it.

### No flow waits longer

`activation_awaits.tsv`, printed from the footprints, gives each input the most awaits its
flow can take before it ends: a reply or a lock's turn costs one, code between two awaits
none. Places a flow can go round between are one group costing every await in it once, so
the count bounds every path that takes each place once, and each group whose round awaits
is listed with its cost a round (the unload loop's rounds are bounded by the sites it
walks, not by its places). `await_ceilings.py` holds the printed counts to
`await_ceilings.tsv` in PRINT, before any TLC time is spent: a count over its line, a
loop that awaits more a round, and an input or a loop the file does not name fail, and a
count under its line is printed to commit. A new round trip on a hot flow is then a line
raised in a reviewed diff. The printer also writes `activation_awaits_planted.tsv`, the
tables with the first step on Tap's heaviest path that ran between two awaits made to
wait on a reply, and `verify.sh` fails if the gate lets it through.

### Remembered runs

A TLC run's verdict is a function of its inputs: the config, every module the spec reads
(the hand-written ones here and the printed ones, found over `EXTENDS` and `INSTANCE` in
every directory TLC searches), the jar, and the line the run must print. `check.sh` keys
each run by a hash of exactly these (`key`), and keeps a run that behaved under its key in
`FORMAL_CACHE` (default `~/.cache/webspace-formal`, kept between local runs). A run
whose key is kept is not run again: its OK line comes from the kept output, marked
`(remembered)`, the footprint gate reads its coverage from it, and it counts in `TALLY` as
the check it is. Verification still only grows: a remembered check is the very run that
would print that verdict now, since not one byte it reads differs (TLC's fingerprint
collisions aside, at the odds the kept output printed), and a changed config, module, jar
or expected line is another key, so it runs. Only runs that behaved are kept, so a failure
always runs again. `FORMAL_RERUN=1` runs every check and keeps what
behaves; a kept run nothing has asked for in a fortnight is dropped.

A run that a restart cuts short resumes where its last checkpoint left it once
`FORMAL_CHECKPOINT_MINUTES=<n>` is set: TLC checkpoints every `n` minutes into
`FORMAL_CACHE/checkpoints/<key>`, a directory named for the same key, and a run that finds a
checkpoint TLC finished writing there passes `-recover`, with as many workers as wrote it:
TLC keeps a trace file per worker and recovers only with all of them. A run that ends, by a verdict or
a failed recovery, deletes its checkpoint, so only a cut-short run's survives. The verdict
is the run's whatever its starts, since a recovered run explores the states the checkpoint
had not. Its coverage is not: TLC counts only the actions a recovered run takes after the
checkpoint, and the footprint gate would call a pair no world takes that one did. So with
checkpoints a run reports coverage every minute or two into a log beside them, and a
recovery first hands on the last whole report the cut-short segment printed after its last
checkpoint, which counts everything taken before it, or starts afresh where it printed none
(`coverage_carry.py`, with a self-test that plants each mistake). The run's log ends with
the reports it was handed, and a kept run recovered without them runs again. It is off by default because a checkpoint copies the state queue beside the run's
own. A suite also prunes the run directories a restart left behind (each records the boot
and the shell that made it). The runner's tests hold all of this with a fake TLC
(`test/js/formal_runner.test.js`).

`FORMAL_SCHEDULE_SHARDS=<n>` cuts the schedules into `n` pieces however many cores run
them (`FORMAL_PARALLEL` at once), each kept as it ends, so on a machine that restarts more
often than a piece of the default split takes, the pieces still finish. It splits only the
schedules; TLC's pool stays `FORMAL_SLOTS`.

The replay keeps its runs the same way, under `FORMAL_CACHE/replay`
([check_steps.py](trace/check_steps.py), `Memo`). A replay's key holds its module and
config, which hold the trace, every module in formal/ and the printed model, and the
jar. The traces change only when the code's behavior under the schedules does, so a
change that leaves the printed model alone replays nothing again. A replay that runs is
held to its key: each file TLC reports parsing must be one the key read. Two planted
mistakes prove the key: the planted nuke reads the kept replays, so a key that left out
the trace would remember it; and `--plant-key` replays under a key that leaves out the
printed model, which the parse check must refuse.

The proofs keep theirs beside tlapm's fingerprints, under `TLAPM_CACHE_DIR/memo`
([check_proofs.sh](proofs/check_proofs.sh)), kept with them between local runs. A module's key holds
tlapm's binary, which ships its library and backends, and every module in the directories
tlapm searches (`proofs/`, the kernel's, the printed ones), more than any module reads, so
a change to any of them proves every module again. A remembered module is held to its pin
and the tables' sum as a proved one is, and only a module that proved what it must is kept.
`test/js/formal_proofs_exit.test.js` plants five mistakes in a copy of the script, each
caught by a case: a key that leaves out the inputs, a key that names the path, a kept
failure, a remembered output let past its pin, a rerun that remembers.

### Carried runs

A machine with no caches reruns every world, about 53 hours of TLC on one core.
`formal/bundle.sh export <file>` after a full `./formal/verify.sh` passed in a checkout
writes the memos that run used: the TLC, replay and proof memos it read or wrote
(`verify.sh` stamps `build/formal/.started` as a full run begins and `.passed` as it passes,
and every memo the run used is touched after the first), the recorded times, and the
schedule shards with their keys. `formal/bundle.sh import <file>` on another machine puts
them in its caches, dated as they land so the fortnight's sweep keeps them; then
`./formal/verify.sh --resume` reruns only what differs there. Nothing in a bundle is
trusted beyond its key: a memo answers only a run that reads the same bytes, and a shard
is kept only while its key is, so a bundle from another commit costs only the runs it
does not answer. `test/js/formal_bundle.test.js` holds the export to the run's memos and
the import's dates, each with a planted mistake.

CI restores and saves these caches separately, saving completed work even when a
later check fails. Each model shard and the proof job has a five-hour verification
timeout inside the job's six-hour limit so cache saving has time to run.
Each attempt saves a new cache;
restoring an older one does not prevent saving newly completed checks. TLAPS uses
the same policy for its version-checked fingerprints and retries failed obligations
without them. A timeout still fails verification; it does not count unfinished work.
The repository's cache budget is shared with the toolchain caches and evicts the least
recently used entry, so a stage's cache can be gone hours after master saved it. A push
to master therefore also uploads each stage's kept work as an artifact, and a stage
whose cache restore matched nothing takes master's newest one
([restore_formal_artifact.sh](../scripts/restore_formal_artifact.sh)); without one it
runs cold.

A run of `activation.tla` is keyed by what its world can reach instead
([world_key.py](world_key.py)): of each module, its comments blanked, the text outside
the definitions and every definition reached from the config and from that text, except
the actions the world cannot take; a hand-written module with a top-level definition that
does not start at column 0 is kept whole. An action needs what its guard
needs of the constants (`activation_footprints.tsv`, which the printer computes from the
guard it prints, as the footprint gate holds), so where the world's constants
(`activation_worlds.tsv`) do not give it, it is false in every state and a formula over
it reads the same whatever its text. A change to a table step only some worlds take reruns
those worlds: one to the wake's `Background` reruns the 15 that can wake, and the 24
mutant runs, whose tables print no needs and so cut nothing: 39 of the 111, the base
config not among them. A step every world takes (`Tap`) still reruns all. A hand-written definition is cut the
same way: `Unwakeable`, which only the wake's step names, reruns the worlds that can wake,
128 of 301 and 2.6 of 20.9 hours of TLC, where keeping `activation_base.tla` whole reran
them all; a comment reruns none. The text no
world reaches still parses in every full verify: the proofs extend the whole model. The script
checks itself on every run (a change to one such action must move the keys of exactly the
runs that load it and can take it, and so must a change to a hand-written definition only
actions name; a comment before every definition must move none), and four planted
mistakes in the key, cutting that action everywhere, keeping every module whole, keeping
the hand-written modules whole and keying the comments, must each fail that check.

## Adding a spec: "does it mix?"

```
1. Write the spec (openspec/specs/<slug>/spec.md) — Given/When/Then.
2. Static gate: does it mutate shared kernel state?
     no  → leaf. No kernel module. (Covered by cross-spec structural invariants instead.)
     yes → continue.
3. Write its module in kernel.tla: owned vars, actions, invariant, rely/guarantee contract.
4. Mix gate: add its actions to Next and its property to the .cfg; re-run check.sh.
     clean          → it mixes. Commit the enlarged kernel.
     counterexample → it does not mix. The trace names the breaking interleaving:
        - new action breaks an existing invariant → the feature breaks someone's guarantee
        - an existing action breaks the new invariant → the new guarantee is too strong
     Fix the design, not the model.
5. If TLC's state count explodes: re-express as assume-guarantee — check the module
   against the kernel's interface contract (small) instead of the full product (huge).
6. Code gate: wire LogService events (below) so the implementation stays inside the module.
```

Steps 4 and 6 are the two halves you always need together: **4 proves the design mixes;
6 proves the code stayed inside the design.** One without the other is the gap that produced
BUG-001's five partial fixes.

## Model ↔ code conformance (the bridge) — `trace/`

Model-checking verifies the *design*; it says nothing about whether the Dart code takes a
transition the model never declared (the "unmodeled path" that defeats pure model-checking).
The codebase already emits a structured event trace via `LogService` — e.g.
`[CookieIsolation/debug] Switching to site 2…`, `[CookieIsolation/debug] After switch, loaded
indices: {1, 2}`, `[Navigation/debug] Back gesture: navigated back`. That stream is a
`(subsystem, state, action)` log. `trace/` turns it into a conformance check:

- **`trace/parse_log.py`** projects LogService lines onto the kernel's *observable* variables
  (`cur`, `loaded`, `jar`) and emits a `Trace` module. (The hidden variables `surface`/`owed`/
  `frozen` are not observable from logs — that is exactly why BUG-001 was invisible — so this
  validates the observable projection: navigation + lazy-loading + cookie-isolation.)
- **`trace/conformance.tla`** checks every recorded step is a legal observable kernel
  transition (`TraceConforms`) and that the observable safety invariants held at every state
  (`ObsInvariants`: `cur ∈ loaded`, `jar = cur`).
- **`trace/check_trace.sh`** runs it on fixtures: `sample_good.tracelog` (a real navigation excerpt)
  **must conform**; `sample_bad.tracelog` (activates a site that isn't loaded) **must be caught**.

This is what flags a new code path that skipped its module. `check.sh` runs it after the
kernel matrix. Next step: feed real `integration_test/` traces through `parse_log.py`.

The log bridge reads two fixed files and takes `jar` to equal `cur` rather than observing
it, so it says nothing about the code as it runs today. The step replay (`trace/check_steps.sh`,
above) does.

The replay checks the steps the code marks; what the code changes between them is held by
the walks' frame check (`test/helpers/walk/flows.dart`). Every stretch of a script's code
that runs without an await is a segment, opened by a zone handler both runners install, so
a listener another flow's future runs inline is its own segment. What the model's variables
(as the page and the fakes hold them) changed across a segment is charged to the step its
flow marks next, or to the last one it marked there, and must be among that step's declared
writes; the environment's actions and the rendered frames are exempt. A planted table that
leaves a write out (`FrameMistake` in `test/formal_model/models.dart`) fails a schedule.

## Honest limits

- Verifies the **design composition**, and (via traces) **executed code** — never a
  whole-system code proof. No deductive verifier exists for Dart.
- The kernel is only the **coupled cluster**. Most specs are leaves and are better served by
  static cross-spec invariants (registry completeness, nested-webview field flow, keyspace
  disjointness) — relational checks with no temporal cost.
- Bounded domains (`N = 3` sites): TLC is exhaustive only within the bound. For properties
  that need to hold for *all* N, `proofs/` carries unbounded TLAPS proofs — every kernel
  safety invariant *and* the surface-repaint liveness `RepaintLiveness` are machine-checked
  for all N.
- The realistic deliverable: **design-level interference becomes a CI check** instead of a
  production incident discovered after N partial fixes.

## Bug ↔ spec ↔ model traceability

| Bug | Spec | Model property |
|-----|------|----------------|
| [BUG-001 white screen](../docs/bugs/001-white-screen.md) | `webview-pause-lifecycle` PAUSE-015..018 | `kernel.tla` `RepaintLiveness` |
| [BUG-002 black screen](../docs/bugs/002-black-screen.md) | `webview-pause-lifecycle` PAUSE-013/014 | `renderer.tla` `Recovered` |
| (visible site unloaded) | `lazy-webview-loading` | `kernel.tla` `Inv_CurrentLoaded` |
| (cross-site cookie leak) | `per-site-cookie-isolation` | `kernel.tla` `Inv_JarMatchesVisible` |
