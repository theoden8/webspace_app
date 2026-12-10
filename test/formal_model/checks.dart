// The worlds formal/activation.tla is checked in and what each must show:
// a world's invariants hold, a witness is reached, a planted mistake is
// caught. Every check is one value of an enum here, so a mistake cannot be
// planted without naming the check that catches it; models.dart prints a
// TLC config per check and the list formal/check.sh runs.

import 'package:webspace/services/model_names.dart';

/// An operator of `activation_base` a world replaces with a definition of
/// `activation.tla` (`Route <- RouteSplit`).
enum Env {
  awaySpaces(op: ModelConst.away, by: 'AwaySpaces'),
  proxyGlobal(op: ModelConst.contending, by: 'ProxyGlobal'),
  globalProxy(op: ModelConst.globalProxy, by: 'GlobalOn'),
  routerContending(op: ModelConst.contending, by: 'RouterShared'),
  routerShared(op: ModelConst.routed, by: 'RouterShared'),
  routeSplit(op: ModelConst.route, by: 'RouteSplit'),
  linkAny(op: ModelConst.linked, by: 'LinkAny'),
  linkTab(op: ModelConst.links, by: 'LinkOne'),
  torOn(op: ModelConst.torRuntime, by: 'TorOn'),
  exitSplit(op: ModelConst.torExit, by: 'ExitSplit'),
  exitPair(op: ModelConst.torExit, by: 'ExitPair'),
  notifyAll(op: ModelConst.notified, by: 'NotifyAll'),
  wakesUp(op: ModelConst.waking, by: 'WakesUp'),
  dnsAsk(op: ModelConst.siteLevel, by: 'DnsAsk'),
  dnsTwo(op: ModelConst.dnsLevels, by: 'DnsTwo'),
  dnsFetchFails(op: ModelConst.dnsFetchFails, by: 'DnsFetchCanFail'),
  archiveTooBig(op: ModelConst.archiveTooBig, by: 'ArchiveCanBeTooBig'),
  residentOne(op: ModelConst.maxResident, by: 'ResidentOne'),
  capTwo(op: ModelConst.maxLoaded, by: 'CapTwo'),
  warmOne(op: ModelConst.warmOwn, by: 'WarmOne'),
  archiveOne(op: ModelConst.archive, by: 'ArchiveOne'),
  deleteOne(op: ModelConst.deletable, by: 'DeleteOne'),
  importOne(op: ModelConst.importing, by: 'ImportOne'),
  importKeep(op: ModelConst.importing, by: 'ImportKeep'),
  resetOne(op: ModelConst.resettable, by: 'ResetOne'),
  settleAny(op: ModelConst.settleable, by: 'SettleAny'),
  rebuildOne(op: ModelConst.rebuilt, by: 'RebuildOne'),
  pageGoes(op: ModelConst.pageGoes, by: 'PageCanGo'),
  joinOne(op: ModelConst.joining, by: 'JoinOne'),
  clashOne(op: ModelConst.clashing, by: 'ClashOne'),
  incognitoOne(op: ModelConst.incognito, by: 'IncognitoOne'),
  /// A refused read keeps the set the site last saved, so what the jar
  /// held of its session since is lost (ISO-014).
  jarRefuses(
    op: ModelConst.jarRefuses,
    by: 'JarCanRefuse',
    givesUp: {Inv.noSessionLoss},
  ),
  proxyRefuses(op: ModelConst.proxyRefused, by: 'ProxyCanRefuse'),
  headlessCloseRefuses(
    op: ModelConst.headlessCloseRefuses,
    by: 'HeadlessCloseCanRefuse',
  ),
  headlessOpenRefuses(
    op: ModelConst.headlessOpenRefuses,
    by: 'HeadlessOpenCanRefuse',
  ),
  offline(op: ModelConst.online, by: 'Offline');

  const Env({required this.op, required this.by, this.givesUp = const {}});

  final ModelConst op;
  final String by;

  /// The invariants no world that sets it holds, by design.
  final Set<Inv> givesUp;
}

/// The invariants a world holds: every one but those its constants give up
/// ([Env.givesUp]).
List<Inv> invariantsOf(WorldSpec w) => [
  for (final i in Inv.values)
    if (!w.env.any((e) => e.givesUp.contains(i))) i,
];

/// How a world keeps the sites' cookies apart, as the app's `Isolation`
/// does: one shared jar the activation swaps, or a container per site.
enum Cookies { sharedJar, containers }

/// An invariant `activation.tla` states.
enum Inv {
  typeOK(reads: null),
  shownLoaded(atRest: true, reads: {ModelVar.current, ModelVar.loaded}),
  oneSitePerBase(reads: {ModelVar.loaded}),
  noSessionLoss(
    atRest: true,
    reads: {ModelVar.gone, ModelVar.jar, ModelVar.loaded, ModelVar.signedIn, ModelVar.stored},
  ),
  noForeignSession(atRest: true, reads: {ModelVar.jar, ModelVar.loaded, ModelVar.stored}),
  nestedNoRestore(reads: {ModelVar.fl}),
  noShownEvicted(reads: {ModelVar.evictedShown}),
  leftHidden(reads: {ModelVar.current, ModelVar.fl, ModelVar.version}),
  switchSparesIncognito(reads: {ModelVar.fl}),
  loadedNotSaved(atRest: true, reads: {ModelVar.loaded, ModelVar.tier}),
  places(reads: {ModelVar.dnsHolder, ModelVar.fl, ModelVar.holder}),
  oneRoute(
    reads: {
      ModelVar.active,
      ModelVar.headless,
      ModelVar.host,
      ModelVar.loaded,
      ModelVar.nested,
    },
  ),
  checksOffScreen(
    reads: {ModelVar.fore, ModelVar.headless},
    inductive: true,
  ),
  headlessOwned(reads: {ModelVar.fl, ModelVar.headless}),
  told(reads: {ModelVar.dns, ModelVar.told}),
  dnsTurnLive(reads: {ModelVar.dnsHolder, ModelVar.fl}),
  fullArchiveKept(reads: {ModelVar.gone}),
  tabShown(reads: {ModelVar.built, ModelVar.hist}),
  tabFiles(reads: {ModelVar.file}),
  tabFilesHosted(atRest: true, reads: {ModelVar.file, ModelVar.host, ModelVar.tabs}),
  tabFilesListed(atRest: true, reads: {ModelVar.file, ModelVar.tabs}),
  tabBound(reads: {ModelVar.active, ModelVar.built}),
  heldBuilt(reads: {ModelVar.built, ModelVar.held}),
  warmNotRebuilt(reads: {ModelVar.rebuiltWarm}),
  openerListed(reads: {ModelVar.gone, ModelVar.opener, ModelVar.tabs}),
  tabActive(
    atRest: true,
    reads: {ModelVar.active, ModelVar.built, ModelVar.hist, ModelVar.loaded, ModelVar.tabs},
  ),
  warmShown(reads: {ModelVar.warm}),
  warmListed(reads: {ModelVar.built, ModelVar.tabs, ModelVar.warm}),
  warmLoaded(reads: {ModelVar.loaded, ModelVar.warm}),
  warmOneSite(reads: {ModelVar.active, ModelVar.host, ModelVar.warm}),
  warmLimit(reads: {ModelVar.host, ModelVar.warm}),
  viewsCapped(reads: {ModelVar.loaded, ModelVar.warm}),

  /// A tab rebind runs only on a page that is up: once the page has gone,
  /// no switch in flight reaches its rebind (TAB-003).
  rebindsUp(reads: {ModelVar.fl, ModelVar.page}),

  /// A duplicate's source stays listed while the page is up: the duplicate
  /// holds the tab gate across its awaits, so no close takes it (TAB-010).
  dupSourceListed(reads: {ModelVar.fl, ModelVar.page, ModelVar.tabs}),

  /// One tab handler at a time (`TabHandlingGate`): an input that would
  /// start a tab flow while one is in flight ends at once, so a switch's
  /// capture never meets a close or a reroute of the tab it keys by
  /// (TAB-003).
  oneTabFlow(
    reads: {ModelVar.fl},
    inductive: true,
    byArm: true,
    facts: {'NoFlowKind'},
    unfolds: {'IndInv', 'FlowsOK', 'TabBusy', 'Kinds'},
  ),
  retired(
    atRest: true,
    reads: {ModelVar.boxes, ModelVar.current, ModelVar.gone, ModelVar.loaded, ModelVar.views},
  ),

  /// R8, ARCH-016: no two listed sites share an id.
  idsUnique(reads: {ModelVar.gone, ModelVar.ids});

  const Inv({
    required this.reads,
    this.atRest = false,
    this.inductive = false,
    this.byArm = false,
    this.facts = const {},
    this.unfolds = const {},
  });

  /// The model's variables its definition reads, through the operators it
  /// calls, null for every one: `footprint.py` holds it to the text. An
  /// action that writes none of them keeps the invariant as it found it.
  final Set<ModelVar>? reads;

  /// Whether it holds only at rest (`Idle =>`): then it also reads every
  /// row's place, which every step that ends a flow's wait writes.
  final bool atRest;

  /// Whether every step keeps it as it stands, each case closed by the
  /// step's definition, so it is proved for every number of inputs
  /// (`activation_invariants_proof`) and not only checked by TLC.
  final bool inductive;

  /// Whether its proof takes each step an arm at a time, in modules of its
  /// own, as the tables' proof does: a step's whole action over every row
  /// outgrows the backends once the invariant reads the rows.
  final bool byArm;

  /// The lemmas each case of its proof cites, and the definitions it
  /// unfolds beyond the step's own: a guard it is kept by, the records'
  /// shape (a lemma, where unfolding the record would slow every case).
  final Set<String> facts;
  final Set<String> unfolds;

  String get tla => this == typeOK ? 'TypeOK' : 'Inv_${_upper(name)}';
}

const _core = [
  Inv.typeOK,
  Inv.shownLoaded,
  Inv.noShownEvicted,
  Inv.loadedNotSaved,
  Inv.places,
  Inv.dnsTurnLive,
  Inv.idsUnique,
];
const _jar = [Inv.oneSitePerBase, Inv.noSessionLoss, Inv.noForeignSession];
const _tabs = [
  Inv.oneTabFlow,
  Inv.tabShown,
  Inv.tabFiles,
  Inv.tabFilesHosted,
  Inv.tabFilesListed,
  Inv.tabBound,
  Inv.heldBuilt,
  Inv.warmNotRebuilt,
  Inv.tabActive,
  Inv.warmShown,
  Inv.warmListed,
  Inv.warmLoaded,
  Inv.warmOneSite,
  Inv.warmLimit,
  Inv.viewsCapped,
  Inv.rebindsUp,
  Inv.dupSourceListed,
];

/// A world `activation.tla` is checked in: its constants, and what holds
/// there ([holds] null for a world only a hand-written mistake runs in).
enum ActivationWorld {
  base(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 4,
    invariants: [..._core, ..._jar],
    holds:
        'shared jar: shown site loaded, one site per base, no session lost '
        'or crossed, no live target evicted, no loaded site saved',
  ),
  containers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 4,
    invariants: _core,
    holds:
        'containers: shown site loaded, no live target evicted, no loaded '
        'site saved',
  ),
  terminates(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 2,
    invariants: [],
    live: true,
    holds:
        'shared jar, two inputs of any kind: every flow ends once the platform '
        'answers and the environment acts, the jar\'s turns among them',
  ),
  plain(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    invariants: [],
    holds: null,
  ),
  tabs(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's tabs on the shared jar: the webview shows its tab's "
        'history, each file its own (TAB-003)',
  ),
  tabsContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    invariants: [..._core, ..._jar, ..._tabs],
    holds: "site 1's tabs under containers: TAB-003 holds",
  ),
  tabsWarmOne(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.warmOne},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's tabs under a limit of one warm view: a switch lets the "
        'one over it go (TAB-023)',
  ),
  tabsCapTwo(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.residentOne, Env.capTwo},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's tabs under a cap of two views: a warm view goes before any "
        'site (TAB-024)',
  ),
  tabsCold(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's tabs on the shared jar from launch: a preloaded webview "
        'shows its active tab (TAB-003)',
  ),
  // No input lands: a pair it takes is the environment's alone, so the
  // printed worlds keep every input they allow.
  tabsRebuild(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 1,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.rebuildOne},
    allowed: {},
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's tabs on the shared jar, its webview let go of and framed "
        'again: the frame binds its active tab and shows its history '
        '(TAB-003)',
  ),
  // Two tab switches and nothing else: the second's rebuild takes the back
  // stack the first saved, which a let-go may meet before its controller.
  tabsRebuildSwitch(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 2,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.rebuildOne},
    allowed: {'OpenTab'},
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's tabs on the shared jar, switched and let go of: a back "
        'stack a build took and no controller restored is queued again '
        '(TAB-003)',
  ),
  // The page may go away under a tab flow: what is in flight ends at its
  // next gone arm, and no tab input lands after.
  tabsPageGone(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.pageGoes},
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's tabs on the shared jar while the page may go away: a "
        'switch or a duplicate in flight ends, and no rebind runs on a page '
        'gone (TAB-003)',
  ),
  coldstart(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    invariants: [..._core, ..._jar],
    holds:
        "shared jar from launch: the last session's jar reaches no site, "
        'preloads included',
  ),
  coldstartContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    invariants: _core,
    holds: 'containers from launch: preloads keep every invariant',
  ),
  proxy(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit},
    invariants: [..._core, ..._jar, Inv.oneRoute],
    holds:
        'shared jar, two routes under one process-global proxy: one route '
        'loaded (PROXY-008)',
  ),
  proxyContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit},
    invariants: [..._core, Inv.oneRoute],
    holds:
        'containers, two routes under one process-global proxy: one route '
        'loaded (PROXY-008)',
  ),
  capContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.residentOne, Env.capTwo},
    invariants: _core,
    holds:
        'containers under small caps: the cap and the cache clear keep every '
        'invariant',
  ),
  torContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.torOn, Env.exitSplit},
    invariants: [..._core, Inv.oneRoute],
    holds:
        'containers, two Tor sites on different exits: one exit loaded '
        '(TOR-025)',
  ),
  nestedContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.linkAny},
    invariants: [..._core, Inv.oneRoute],
    holds:
        'containers, two routes, links opened nested: the screen and the '
        'loaded sites run one route (LIR-011)',
  ),
  nested(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.linkAny},
    invariants: [..._core, ..._jar, Inv.oneRoute, Inv.nestedNoRestore],
    holds:
        'shared jar, two routes, links opened nested: the screen and the '
        'loaded sites run one route (LIR-011), and no open restores a '
        "site's cookies into the jar (ISO-007)",
  ),
  nestedTorContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.torOn, Env.exitSplit, Env.linkAny},
    invariants: [..._core, Inv.oneRoute],
    holds:
        'containers, two Tor exits, links opened nested: the screen and the '
        'loaded sites run one exit (TOR-014)',
  ),
  nestedRefusedContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.linkAny, Env.proxyRefuses},
    invariants: [..._core, Inv.oneRoute],
    holds:
        'containers, two routes, a proxy rule the platform refuses: a nested '
        'open that could not move it puts up no screen (PROXY-008)',
  ),
  spacesOffline(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.awaySpaces, Env.offline},
    invariants: [..._core, ..._jar, Inv.leftHidden],
    holds:
        'shared jar, webspaces chosen offline: a switch unloads nothing '
        '(WEBSPACE-013)',
  ),
  spaces(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.awaySpaces},
    invariants: [..._core, ..._jar, Inv.leftHidden],
    holds:
        'shared jar, webspaces chosen on the list: no switch disposes the '
        'site on screen or one a tap opens (WEBSPACE-013)',
  ),
  spacesCold(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    env: {Env.awaySpaces},
    invariants: [..._core, ..._jar, Inv.leftHidden],
    holds:
        'shared jar from launch, preloads beside webspace switches '
        '(WEBSPACE-013)',
  ),
  spacesIncognito(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.awaySpaces, Env.incognitoOne},
    invariants: [
      ..._core,
      ..._jar,
      Inv.leftHidden,
      Inv.switchSparesIncognito,
    ],
    holds:
        'shared jar, an incognito site loaded and webspaces chosen on the '
        'list: no switch unloads it (INC-007)',
  ),
  spacesContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.awaySpaces},
    invariants: [..._core, ..._jar, Inv.leftHidden],
    holds:
        'containers, webspaces chosen on the list: a switch unloads nothing '
        '(WEBSPACE-013, CONT-003)',
  ),
  wakeContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 4,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.notifyAll, Env.wakesUp},
    invariants: [..._core, Inv.oneRoute, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        'containers, two routes, a background wake: the checks and the '
        'loaded sites run one route (NOTIF-016)',
  ),
  nestedWakeContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {
      Env.proxyGlobal,
      Env.globalProxy,
      Env.routeSplit,
      Env.linkAny,
      Env.notifyAll,
      Env.wakesUp,
    },
    allowed: {'Background', 'Foreground', 'NestedOpen', 'Wake'},
    invariants: [..._core, Inv.oneRoute, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        'containers, two routes, a nested open beside a wake: no check runs '
        'beside the site its pop brings back on another route (BUG-037)',
  ),
  wakeTorContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 4,
    env: {Env.torOn, Env.exitSplit, Env.notifyAll, Env.wakesUp},
    invariants: [..._core, Inv.oneRoute, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        'containers, two Tor exits, a background wake: the checks and the '
        'loaded sites run one exit (TOR-014)',
  ),
  dnsContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.dnsAsk, Env.dnsTwo},
    invariants: [..._core, Inv.told],
    holds:
        "containers, two DNS levels a download picks: every live view runs "
        "its site's level (DNS-022)",
  ),
  dnsFailsContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.dnsAsk, Env.dnsTwo, Env.dnsFetchFails},
    allowed: {'DnsAddLevel', 'DnsClear', 'DnsDownload', 'DnsPrune', 'Tap'},
    invariants: [..._core, Inv.told],
    holds:
        'containers, every mirror failing: a download changes no list and '
        'lets the turn go to the next (DNS-022)',
  ),
  dns(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.dnsAsk, Env.dnsTwo},
    invariants: [..._core, Inv.told, ..._jar],
    holds:
        "shared jar, two DNS levels: every live view runs its site's level "
        "beside the jar's turns (DNS-022)",
  ),
  routerContainers(
    cookies: Cookies.containers,
    coldStart: true,
    inputs: 3,
    env: {Env.routerContending, Env.routeSplit, Env.routerShared},
    invariants: [..._core, Inv.oneRoute],
    holds:
        "containers under the router: the default session's sites run one "
        'route, repointed first (LIR-024)',
  ),
  tabsSpaces(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.awaySpaces},
    allowed: {
      'CloseTab',
      'DuplicateTab',
      'GoHome',
      'NewTab',
      'OpenTab',
      'SpaceSwitch',
    },
    invariants: [..._core, ..._jar, ..._tabs, Inv.leftHidden],
    holds:
        "site 1's tabs on the shared jar beside webspace switches, the list "
        'reached by going home (TAB-003, WEBSPACE-013)',
  ),
  tabsRouterContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.routerContending, Env.routeSplit, Env.routerShared},
    allowed: {'CloseTab', 'DuplicateTab', 'NewTab', 'OpenTab', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's tabs under the router's shared session: the switches "
        'keep one route (LIR-024)',
  ),
  tabsRerouteContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // A tab switch onto a rerouted tab reopens the slot as the fourth input:
    // a tap, the reroute, the switch and the tap it spawns.
    inputs: 4,
    tabbed: {1},
    maxTabs: 3,
    env: {
      Env.proxyGlobal,
      Env.globalProxy,
      Env.routeSplit,
      Env.linkTab,
    },
    allowed: {'GoHome', 'OpenTab', 'Pressure', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's link tab into site 3's domain under one process-wide "
        'proxy: a reroute or a tab switch that moves the slot to another '
        'site takes it out of the loaded sites and opens it again in the '
        'same turn (LIR-024, LIR-034)',
  ),
  tabsRunAsContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // A run as on site 1's link tab, on screen, reopens the slot as the
    // fourth input: a tap, the switch to the tab, the run as and the tap
    // it spawns.
    inputs: 4,
    tabbed: {1},
    maxTabs: 3,
    env: {
      Env.proxyGlobal,
      Env.globalProxy,
      Env.routeSplit,
      Env.linkTab,
    },
    allowed: {'OpenTab', 'RunAs', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's tabs under one process-wide proxy: a run as that moves "
        'the slot to a site on another route takes it out of the loaded '
        'sites and opens it again in the same turn (LIR-027)',
  ),
  tabsRunAsInPlaceContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // With no process-wide proxy no site contends for a route, so a run as
    // on the tab on screen rebinds the slot in place: a tap, the switch to
    // the link tab and the run as.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.linkTab},
    allowed: {'OpenTab', 'RunAs', 'Tap'},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's tabs with no process-wide proxy: a run as rebinds the "
        'slot on screen in place, as the site picked (LIR-027)',
  ),
  tabsOwnerRunContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // Site 1, on screen at the start, runs as site 3 once it opens its link
    // tab and the reroute flips it, in place with no process-wide proxy;
    // the owner-run move is the third input.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.linkTab},
    allowed: {'OpenTab', 'OwnerRun', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's link tab into site 3's domain: an owner-run move takes a "
        'slot that runs as site 3, or on the link tab, back to a tab site 1 '
        'runs itself (LIR-018, LIR-034)',
  ),
  tabsChildNestedContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // Site 1's child tab running as site 3, on another route under one
    // process-wide proxy, beside a nested screen of site 1's: the screen
    // up before the child's rebind, or opened once the slot runs as site 3.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.linkAny},
    allowed: {'ChildTab', 'NestedOpen', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's child tab on another route beside site 1's nested screen: "
        'each runs as its own site, and the screen and the slot run one '
        'route (BUG-037, PROXY-008)',
  ),
  tabsChildNestedTorContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // As tabsChildNestedContainers, on two Tor exits: the one Tor runtime
    // is a rule the whole process shares, as one proxy override is.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.torOn, Env.exitSplit, Env.linkAny},
    allowed: {'ChildTab', 'NestedOpen', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's child tab on another Tor exit beside site 1's nested "
        'screen: a switch to it takes the slot out of the loaded sites, and '
        'one exit runs (BUG-037, TOR-014)',
  ),
  tabsRerouteTorContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // Sites 1 and 2 loaded on one exit, then site 1's link tab switched to
    // and rerouted: the fourth input moves the slot to site 3's exit.
    inputs: 4,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.torOn, Env.exitPair, Env.linkTab},
    allowed: {'OpenTab', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's link tab into site 3's domain under a Tor runtime, site 3 "
        'on another exit: a reroute or a tab switch that moves the slot to '
        'another site takes it out of the loaded sites and opens it again '
        '(LIR-024, TOR-014)',
  ),
  tabsDnsProxyContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // The switch's and the reroute's unload arms meet a view gone over the
    // loaded sites only where MovesRule holds, which a generated world's
    // needs cannot name: a disjunction needs nothing either side does not.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {
      Env.proxyGlobal,
      Env.globalProxy,
      Env.routeSplit,
      Env.dnsAsk,
      Env.dnsTwo,
    },
    allowed: {
      'ChildTab',
      'CloseTab',
      'DuplicateTab',
      'GoHome',
      'HomeLanding',
      'NewTab',
      'OpenTab',
      'OwnerRun',
      'ParkChild',
      'Reroute',
    },
    invariants: [..._core, ..._tabs, Inv.oneRoute, Inv.told],
    holds:
        "site 1's tabs under one process-wide proxy beside two DNS levels: "
        'a slot that moves its route leaves the loaded sites while views '
        'come and go, and every live view runs its level (BUG-037, DNS-022)',
  ),
  tabsRerouteRouterContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // A tap of site 3 in flight while site 1's child tab runs as site 2,
    // outside the router's shared session, and a reroute flips it back.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.routerContending, Env.routeSplit, Env.routerShared},
    allowed: {'ChildTab', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's child tab under the router's shared session, rerouted: a "
        'slot that moves into or out of the session leaves the loaded '
        'sites, and the session runs one route (BUG-037, LIR-024)',
  ),
  tabsChildDeleteContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.deleteOne},
    allowed: {'ChildTab', 'DeleteSite', 'ParkChild', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.retired, Inv.openerListed],
    holds:
        "site 1 deleted beside its child tabs, each running as any listed "
        'site: it leaves the list, the loaded sites and the disk (TAB-006, '
        'CONT-010)',
  ),
  tabsChildNested(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.linkAny},
    allowed: {'ChildTab', 'NestedOpen', 'Tap'},
    invariants: [..._core, ..._jar, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's child tab beside its nested screen on the shared jar, "
        'where a child runs as its own site: one route (BUG-037, LIR-032)',
  ),
  tabsChildWakeContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.proxyGlobal, Env.globalProxy, Env.routeSplit, Env.notifyAll, Env.wakesUp},
    allowed: {'Background', 'ChildTab', 'Foreground', 'Tap', 'Wake'},
    invariants: [..._core, ..._tabs, Inv.oneRoute, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        "site 1's child tab on another route beside a wake: each check runs "
        'as its own site, and every running webview runs one route '
        '(BUG-037, NOTIF-016)',
  ),
  tabsChildRouterContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.routerContending, Env.routeSplit, Env.routerShared},
    allowed: {'ChildTab', 'ParkChild', 'Tap'},
    invariants: [..._core, ..._tabs, Inv.oneRoute],
    holds:
        "site 1's child tabs under the router's shared session, each "
        'running as any listed site: one route (LIR-024, LIR-032)',
  ),
  tabsChild(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    allowed: {'ChildTab', 'OpenTab', 'ParkChild', 'Tap'},
    invariants: [..._core, ..._jar, ..._tabs],
    holds:
        "site 1's child tabs on the shared jar, switched to or parked: each "
        'webview shows its tab, and no session crosses (TAB-006, ISO-001)',
  ),
  tabsChildContainers(
    cookies: Cookies.containers,
    coldStart: false,
    // Site 1, on screen once tapped, opens a child tab that runs as any
    // listed site and follows any, switched to or parked; the third input
    // switches to the parked one or reroutes the child.
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    allowed: {'ChildTab', 'OpenTab', 'ParkChild', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's child tabs, switched to or parked, each running as any "
        'listed site and following any, beside its reroutes and switches '
        '(TAB-006, LIR-032, LIR-034)',
  ),
  // The page may go away beside a child tab's reroute and a duplicate:
  // both are in flight under the tab gate as the page goes.
  tabsPageGoneContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    tabbed: {1},
    maxTabs: 3,
    env: {Env.pageGoes},
    allowed: {'ChildTab', 'DuplicateTab', 'Reroute', 'Tap'},
    invariants: [..._core, ..._tabs],
    holds:
        "site 1's child tab rerouted and a tab duplicated while the page "
        'may go away: neither lands a tab on a page gone (TAB-003, TAB-010, '
        'LIR-034)',
  ),
  tabsResetContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    // The reset's site, loaded off screen at the start (ResetOne).
    tabbed: {3},
    maxTabs: 3,
    env: {Env.resetOne},
    allowed: {'HomeLanding', 'NewTab', 'OpenTab', 'Pressure', 'Tap', 'UnloadSite'},
    invariants: [..._core, ..._tabs],
    holds:
        "site 3's tabs beside a reset's landings at home: a loaded site "
        'switches to the tab its landing names, one with no webview takes '
        'it as its pointer (TAB-014)',
  ),
  wakeArchiveContainers(
    cookies: Cookies.containers,
    // From launch, so the wake checks the two sites outside the archive: an
    // archive-tier site is incognito, which a wake passes over.
    coldStart: true,
    inputs: 3,
    env: {Env.archiveOne, Env.notifyAll, Env.wakesUp, Env.headlessCloseRefuses},
    allowed: {'Background', 'CloseArchive', 'Foreground', 'Wake'},
    invariants: [..._core, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        'containers, a wake checking more than one site beside an archive '
        "close: no check outlives the wake (NOTIF-021)",
  ),
  wakeOpenRefusedContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.notifyAll, Env.wakesUp, Env.headlessOpenRefuses},
    allowed: {'Background', 'Foreground', 'Wake'},
    invariants: [..._core, Inv.checksOffScreen, Inv.headlessOwned],
    holds:
        'containers, a wake whose every open the platform refuses: each check '
        'is passed over and none is left running (NOTIF-016, NOTIF-021)',
  ),
  archiveFullContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.archiveOne, Env.archiveTooBig},
    allowed: {'CloseArchive', 'Pressure', 'Tap'},
    invariants: [..._core, Inv.retired, Inv.fullArchiveKept],
    holds:
        'containers, an archive whose sites outgrew its slot: its close is '
        'refused before anything moves, beside taps and pressure (ARCH-003)',
  ),
  archiveContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.archiveOne},
    invariants: [..._core, Inv.retired],
    holds:
        'containers, an archive closed beside taps, pressure and frames: '
        'none of its sites stays loaded, mounted or on disk (ARCH-007, '
        'ARCH-014)',
  ),
  incognito(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.incognitoOne},
    invariants: [..._core, ..._jar],
    holds:
        'shared jar, an incognito site loaded: a switch empties the jar and '
        'sets its session back from memory (INC-001)',
  ),
  jarRefuses(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.jarRefuses},
    invariants: [..._core, Inv.oneSitePerBase, Inv.noForeignSession],
    holds:
        'shared jar that may refuse a read, the nuke or a write: no site is '
        'shown on another\'s session (ISO-014)',
  ),
  archive(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.archiveOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar, an archive closed beside taps and the jar's turns: its "
        'sites leave the list and the jar keeps every other session (ARCH-007)',
  ),
  archiveJarRefuses(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.archiveOne, Env.jarRefuses},
    allowed: {'CloseArchive', 'Pressure', 'Tap'},
    invariants: [..._core, Inv.noForeignSession],
    holds:
        "shared jar that may refuse, an archive's close beside an unload "
        "whose capture the jar refused: no site is shown on another's "
        'session (ISO-014, ARCH-014)',
  ),
  delete(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.deleteOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar, the site on screen deleted beside taps and the jar's "
        'turns: every other session stays (CONT-010)',
  ),
  reset(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.resetOne},
    invariants: [..._core, ..._jar],
    holds:
        'shared jar, a site off screen unloaded at a home reset beside taps '
        "and the jar's turns: every session stays (ISO-002)",
  ),
  settle(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.settleAny},
    invariants: [..._core, ..._jar],
    holds:
        "shared jar, a settings edit's unloads off screen beside taps and the "
        "jar's turns: the screen keeps its site and every session stays "
        '(LAZY-007, PROXY-008, TOR-014)',
  ),
  deleteContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.deleteOne},
    invariants: [..._core, Inv.retired],
    holds:
        'containers, the site on screen deleted beside taps and frames: it '
        'stays off the list, unloaded, unmounted and off the disk '
        '(CONT-010)',
  ),
  joins(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.joinOne, Env.clashOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar, site 3 joining the list beside taps and the jar's "
        'turns, under an id site 1 or 2 holds: it joins as nothing, under '
        'a fresh id, and every session stays',
  ),
  imports(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.importOne, Env.joinOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar, a backup imported beside taps and the jar's turns: "
        'every listed site stays, a carried one keeps its session, and the '
        'one it brings joins (BACKUP-003, BACKUP-017, ISO-015)',
  ),
  // The printed world for ClearJar and ImportSetHeldReply joins site 3 and
  // allows the import alone, so no incognito site is loaded at its grant.
  importsIncognitoCold(
    cookies: Cookies.sharedJar,
    coldStart: true,
    inputs: 3,
    env: {Env.importOne, Env.incognitoOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar from launch, a backup carrying an incognito site opened "
        "after the jar's clear: the import sets its session back from memory "
        '(INC-007, ISO-015)',
  ),
  importsContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.importOne, Env.joinOne},
    invariants: [..._core, Inv.retired],
    holds:
        'containers, a backup imported beside taps and frames: no listed '
        'site leaves the list or the disk (BACKUP-017, CONT-010)',
  ),
  importsArchive(
    cookies: Cookies.sharedJar,
    coldStart: false,
    inputs: 3,
    env: {Env.importKeep, Env.archiveOne},
    invariants: [..._core, ..._jar, Inv.retired],
    holds:
        "shared jar, a backup imported beside an open archive's close: the "
        "archive's site leaves with its close, the import keeps it loaded "
        'and signed in while it stays, and the jar keeps every listed '
        'session (ARCH-007, INC-007, ISO-015)',
  ),
  importsArchiveContainers(
    cookies: Cookies.containers,
    coldStart: false,
    inputs: 3,
    env: {Env.importKeep, Env.archiveOne},
    invariants: [..._core, Inv.retired],
    holds:
        "containers, a backup imported beside an open archive's close: "
        'every site the close takes off the list leaves the disk, and no '
        'listed one does (ARCH-014, BACKUP-017, CONT-010)',
  );

  const ActivationWorld({
    required this.cookies,
    required this.coldStart,
    required this.inputs,
    this.tabbed = const {},
    this.maxTabs = 1,
    this.env = const {},
    this.allowed,
    required this.invariants,
    this.live = false,
    required this.holds,
  });

  final Cookies cookies;
  final bool coldStart;
  final int inputs;
  final Set<int> tabbed;
  final int maxTabs;
  final Set<Env> env;

  /// The inputs that may land, null for every one.
  final Set<String>? allowed;
  final List<Inv> invariants;

  /// Whether the world also holds every flow to ending (`Prop_Terminates`)
  /// under the model's fairness (`FairSpec`): liveness, so a world kept
  /// small.
  final bool live;
  final String? holds;

  String get cfg => this == base ? 'activation' : 'activation_${_snake(name)}';

  WorldSpec get spec => (
    cookies: cookies,
    coldStart: coldStart,
    inputs: inputs,
    tabbed: tabbed,
    maxTabs: maxTabs,
    env: env,
    allowed: allowed,
  );
}

/// What a world of `activation.tla` is: its constants, how many inputs a
/// behavior takes, and which inputs may land ([allowed], null for every
/// one).
typedef WorldSpec = ({
  Cookies cookies,
  bool coldStart,
  int inputs,
  Set<int> tabbed,
  int maxTabs,
  Set<Env> env,
  Set<String>? allowed,
});

/// The model's constants [w] sets: those it replaces, its isolation and
/// launch, the tabs it follows, and those the base defines over them.
Set<ModelConst> constantsOf(WorldSpec w) {
  final own = {
    for (final e in w.env) e.op,
    if (w.cookies == Cookies.containers) ModelConst.containers,
    if (w.coldStart) ModelConst.coldStart,
    if (w.tabbed.isNotEmpty) ModelConst.tabbed,
    if (w.maxTabs > 1) ModelConst.maxTabs,
  };
  return {
    ...own,
    for (final c in ModelConst.values)
      if (c.follows.any(own.contains)) c,
  };
}

/// A behavior a world must reach: `Reach_<Name>` is violated, so the
/// interleavings its invariants constrain are not vacuous.
enum Witness {
  bailAfterUnload(
    world: ActivationWorld.base,
    doc: 'a switch superseded after its residency unloaded a site is reachable',
  ),
  warmView(
    world: ActivationWorld.tabs,
    doc: 'a switch leaving the tab it left warm is reachable (TAB-023)',
  ),
  turnQueued(
    world: ActivationWorld.base,
    doc: "a jar operation waiting for another's turn is reachable",
  ),
  backOff(
    world: ActivationWorld.base,
    doc:
        'an eviction backing off from a site that started activating is '
        'reachable',
  ),
  evictMidActivation(
    world: ActivationWorld.containers,
    doc: 'memory pressure disposing a site while an activation runs is reachable',
  ),
  movedMidFlight(
    world: ActivationWorld.base,
    doc: 'rows moving while a flow is in flight is reachable',
  ),
  joinedMidFlight(
    world: ActivationWorld.joins,
    doc: 'a site joining the list while a flow is in flight is reachable',
  ),
  routeSwitch(
    world: ActivationWorld.proxyContainers,
    doc: 'a tap unloading a proxy contender is reachable',
  ),
  capPicked(
    world: ActivationWorld.capContainers,
    doc: "a tap's plan picking by the loaded-site cap is reachable",
  ),
  exitSwitch(
    world: ActivationWorld.torContainers,
    doc: 'a tap unloading a Tor site on another exit is reachable',
  ),
  nestedBeside(
    world: ActivationWorld.nestedContainers,
    doc: 'a nested screen up beside a loaded site is reachable',
  ),
  nestedUnloads(
    world: ActivationWorld.nestedContainers,
    doc: 'a nested open unloading a site its screen would repoint is reachable',
  ),
  spaceUnloads(
    world: ActivationWorld.spaces,
    doc: 'a webspace switch unloading a site it stops showing is reachable',
  ),
  dnsTells(
    world: ActivationWorld.dnsContainers,
    doc: "a download's fold telling a live view a level is reachable",
  ),
  wakeBeside(
    world: ActivationWorld.wakeContainers,
    doc: 'a wake checking a site headless beside a loaded one is reachable',
  ),
  wakeSkips(
    world: ActivationWorld.wakeContainers,
    doc:
        'a wake passing over a site that may not run beside what runs is '
        'reachable',
  ),
  preloaded(
    world: ActivationWorld.coldstart,
    doc: 'a preload committing off screen is reachable',
  ),
  closeSupersedes(
    world: ActivationWorld.archiveContainers,
    doc: 'a close taking its sites off the list beside a tap in flight is '
        'reachable',
  ),
  incognitoKept(
    world: ActivationWorld.incognito,
    doc:
        'a restore setting a loaded incognito site\'s session back is '
        'reachable',
  ),
  deleteSupersedes(
    world: ActivationWorld.deleteContainers,
    doc: 'a delete taking the site on screen off the list beside a tap in '
        'flight is reachable',
  ),
  importDuringClose(
    world: ActivationWorld.importsArchiveContainers,
    doc: "an import landing while an archive's close waits to delete its "
        'containers is reachable',
  ),
  unrestored(
    world: ActivationWorld.jarRefuses,
    doc: 'a tap whose restore the jar refused landing on the webspace list '
        'is reachable',
  ),
  captureRefused(
    world: ActivationWorld.jarRefuses,
    doc: 'an unload whose capture the jar refused keeping the stored session '
        'is reachable',
  ),
  nestedRefused(
    world: ActivationWorld.nestedRefusedContainers,
    doc: 'a nested open whose proxy the platform refused ending before its '
        'screen is reachable',
  ),
  offline(
    world: ActivationWorld.spacesOffline,
    doc: 'a webspace switch that found the device offline is reachable',
  ),
  reopened(
    world: ActivationWorld.tabsRerouteContainers,
    doc:
        'a rebind that reroutes the slot on screen starting its activation '
        'in the same turn is reachable',
  ),
  rerouted(
    world: ActivationWorld.tabsRerouteContainers,
    doc:
        'a reroute that moves the slot on screen starting its activation in '
        'the same turn is reachable',
  ),
  ranAs(
    world: ActivationWorld.tabsRunAsContainers,
    doc:
        'a run as that moves the slot on screen to another route starting '
        'its activation in the same turn is reachable',
  ),
  ranAsInPlace(
    world: ActivationWorld.tabsRunAsInPlaceContainers,
    doc: 'a run as that rebinds the slot on screen in place is reachable',
  ),
  ownerRan(
    world: ActivationWorld.tabsOwnerRunContainers,
    doc: 'an owner-run move that switches a slot running as another site '
        'to a tab its site runs itself is reachable',
  ),
  childHosted(
    world: ActivationWorld.tabsChildContainers,
    doc: 'a child tab that runs as another site joining its list, to be '
        'switched to, is reachable',
  ),
  landed(
    world: ActivationWorld.tabsResetContainers,
    doc: "a reset's landing that switches a loaded site to the tab it names "
        'is reachable',
  ),
  pageGone(
    world: ActivationWorld.tabsPageGone,
    doc: 'a tab switch in flight that ends gone once the page went away is '
        'reachable',
  );

  const Witness({required this.world, required this.doc});

  final ActivationWorld world;
  final String doc;

  String get tla => 'Reach_${_upper(name)}';
}

/// The inputs a planted mistake's counterexample takes, out of those its
/// world lets land: a behavior of the slice is one of the world's, so a
/// violation found there is one the world has, and the search pays only for
/// the inputs it needs.
typedef Slice = ({Set<String> allowed});

/// A mistake an engine once had, planted in a copy of its tables or
/// definitions (`mutated` in mutants.dart), and where it is caught: [by]
/// is violated in [world], within its [slice] when one is named, and in
/// each world of [also].
enum Mutant {
  repause(
    world: ActivationWorld.terminates,
    caught: Stalls(),
    doc:
        'a switch that pauses the site it leaves again on every answer never '
        'ends, though no state it reaches is wrong (caught)',
  ),
  switchdropsincognito(
    world: ActivationWorld.spacesIncognito,
    caught: Breaks(Inv.switchSparesIncognito),
    doc:
        'a webspace switch that unloads an incognito site it stops showing, '
        'which signs it out (INC-007, caught)',
  ),
  incognitonuked(
    world: ActivationWorld.incognito,
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'a restore that sets back only the sites it saves signs a loaded '
        'incognito site out (INC-001, caught)',
  ),
  settlenotpicked(
    world: ActivationWorld.settle,
    slice: (allowed: {'SettleRoutes', 'Tap'}),
    caught: Breaks(Inv.noShownEvicted),
    doc:
        "a settings edit whose unloads do not back off disposes a site a tap "
        'began opening meanwhile (BUG-033, caught)',
  ),
  recapture(
    world: ActivationWorld.reset,
    slice: (allowed: {'Tap', 'UnloadSite'}),
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'an unload that captures a site no longer loaded loses its session '
        '(BUG-032, caught)',
  ),
  nohome(
    world: ActivationWorld.delete,
    slice: (allowed: {'Tap', 'DeleteSite'}),
    caught: Breaks(Inv.shownLoaded),
    doc: 'a switch a delete of another site supersedes, staying on the site '
        'it unloaded (LAZY-007, caught)',
  ),
  markerbytarget(
    world: ActivationWorld.containers,
    slice: (allowed: {'Tap', 'Pressure'}),
    caught: Breaks(Inv.noShownEvicted),
    doc: 'a marker any activation of its target clears (CONT-003, caught)',
  ),
  noretry(
    world: ActivationWorld.base,
    slice: (allowed: {'Tap', 'Pressure'}),
    caught: Breaks(Inv.noShownEvicted),
    doc:
        'an eviction that does not ask again before it disposes (BUG-033, '
        'caught)',
  ),
  staleplan(
    world: ActivationWorld.base,
    slice: (allowed: {'Tap'}),
    caught: Breaks(Inv.noShownEvicted),
    doc:
        "a superseded switch's unload that disposes the site a newer tap "
        'opens (BUG-033, caught)',
  ),
  tierearly(
    world: ActivationWorld.base,
    slice: (allowed: {'Tap', 'GoHome'}),
    caught: Breaks(Inv.loadedNotSaved),
    doc:
        "a spared site left at savedForRestore, out of pressure's reach "
        '(BUG-033, caught)',
  ),
  pointerearly(
    world: ActivationWorld.tabs,
    caught: Breaks(Inv.tabBound),
    doc:
        'a switch moving the pointer before its nav read (BUG-036 attempt 1, '
        'caught)',
  ),
  takeany(
    world: ActivationWorld.tabs,
    slice: (allowed: {'Tap', 'CloseTab'}),
    caught: Breaks(Inv.tabShown),
    doc: 'a build taking bytes queued for another tab (caught)',
  ),
  warmnolimit(
    world: ActivationWorld.tabsWarmOne,
    caught: Breaks(Inv.warmLimit),
    doc: 'a switch keeping every view warm past the limit (TAB-023, caught)',
  ),
  capignoreswarm(
    world: ActivationWorld.tabsCapTwo,
    slice: (allowed: {'OpenTab', 'Tap'}),
    caught: Breaks(Inv.viewsCapped),
    doc: 'a cap that counts no warm views (TAB-024, caught)',
  ),
  warmanysite(
    world: ActivationWorld.tabsOwnerRunContainers,
    caught: Breaks(Inv.warmOneSite),
    doc:
        'a switch keeping warm a view that runs as another site than the '
        'slot (TAB-026, caught)',
  ),
  closekeepswarm(
    world: ActivationWorld.tabs,
    caught: Breaks(Inv.warmListed),
    doc: "a close leaving a closed tab's warm view (TAB-023, caught)",
  ),
  captureatreply(
    world: ActivationWorld.tabs,
    caught: Breaks(Inv.tabFiles),
    doc:
        'a capture keyed at its reply, after a rebind (BUG-036 attempt 1, '
        'caught)',
  ),
  nukeignored(
    world: ActivationWorld.jarRefuses,
    caught: Breaks(Inv.noForeignSession),
    doc:
        'a restore that refills a jar whose nuke was refused shows its target '
        'on the session of a site it unloaded (ISO-014, caught)',
  ),
  preloadmismatch(
    world: ActivationWorld.proxy,
    slice: (allowed: {'Preload'}),
    caught: Breaks(Inv.oneRoute),
    doc: 'a preload loading a site on another route than a loaded one (caught)',
    also: {
      ActivationWorld.torContainers:
          'a preload loading a Tor site on another exit than a loaded one '
          '(caught)',
    },
  ),
  reopenbesidenested(
    world: ActivationWorld.tabsChildNestedContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        "a slot a tab's rebind moves to another site under one process-wide "
        'proxy opening again while its own nested screen is up on another '
        'route (BUG-037, caught)',
  ),
  sessionkeepsslot(
    world: ActivationWorld.tabsRerouteRouterContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        "a slot that moves into the router's shared session staying "
        'loaded: an activation planned while it ran outside commits beside '
        'it on another route (BUG-037, caught)',
  ),
  savekeepsgone(
    world: ActivationWorld.tabsRerouteContainers,
    caught: Breaks(Inv.tabFilesHosted),
    doc:
        "a capture whose save lands after a reroute moved its tab keeping "
        "the file under the key the tab left, which a move back restores "
        '(BUG-036, caught)',
  ),
  rebindskipsclose(
    world: ActivationWorld.tabs,
    caught: Breaks(Inv.tabFilesListed),
    doc:
        "a close of the active tab whose rebind ends the flow, so the closed "
        "tab's file outlives it (BUG-036, caught)",
  ),
  subtreekeepsslot(
    world: ActivationWorld.tabs,
    caught: Breaks(Inv.tabBound),
    doc:
        "a close's rebind that asks whether the tab asked for is the active "
        'one: a live slot whose active tab closes beside it keeps its webview '
        'on the closed tab (TAB-008, caught once a close takes any set of '
        'tabs)',
  ),
  torkeepsslot(
    world: ActivationWorld.tabsChildNestedTorContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        'a slot that runs as another site under a Tor runtime staying '
        'loaded: its webview is built again on another exit beside its '
        'nested screen (BUG-037, caught)',
    also: {
      ActivationWorld.tabsRerouteTorContainers:
          'a reroute that moves a loaded slot to another Tor exit keeping it '
          'loaded beside a site on the first (BUG-037, caught)',
    },
  ),
  screenskipsslot(
    world: ActivationWorld.tabsChildNestedContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        "a proxy rule that skips the asking site's own slot: a nested screen "
        'goes up beside its site\'s slot running as another site on another '
        'route (BUG-037, caught)',
  ),
  nestedonce(
    world: ActivationWorld.nestedContainers,
    caught: Breaks(Inv.oneRoute),
    doc: 'a nested open that does not ask again once the proxy moved (caught)',
  ),
  nestedrestores(
    world: ActivationWorld.nested,
    slice: (allowed: {'NestedOpen', 'Tap'}),
    caught: Breaks(Inv.nestedNoRestore),
    doc:
        'a nested open that unloads a site on another route and goes on as '
        "a tap restores its site's cookies into the shared jar (ISO-007, "
        'caught)',
  ),
  preloadunchecked(
    world: ActivationWorld.nestedContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        'a preload that commits beside a nested screen without asking again '
        '(caught)',
  ),
  spaceold(
    world: ActivationWorld.spaces,
    caught: Breaks(Inv.leftHidden),
    doc:
        'a switch that supersedes nothing: a tap in flight opens a site it '
        'left (caught)',
  ),
  wakeunchecked(
    world: ActivationWorld.wakeContainers,
    caught: Breaks(Inv.oneRoute),
    doc: "a wake's check that does not ask the rule (BUG-037 attempt 8, caught)",
  ),
  wakeendsearly(
    world: ActivationWorld.wakeArchiveContainers,
    caught: Breaks(Inv.headlessOwned),
    doc:
        "a wake that ends once one check closes while others still run: a "
        'site left running unattended in the background (caught)',
  ),
  wakebesidenested(
    world: ActivationWorld.nestedWakeContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        "a wake's check beside a nested open in flight, whose pop brings the "
        'site on screen back on another route (BUG-037, caught)',
  ),
  wakebesidetap(
    world: ActivationWorld.wakeContainers,
    slice: (allowed: {'Tap', 'Background', 'Wake'}),
    caught: Breaks(Inv.oneRoute),
    doc:
        "a wake's check beside a tap in flight, whose plan ran before it "
        '(caught)',
  ),
  foldbeforelevel(
    world: ActivationWorld.dnsContainers,
    caught: Breaks(Inv.told),
    doc:
        'a fold that tells the views before the new app-wide level is in '
        'force (caught)',
  ),
  fullclosed(
    world: ActivationWorld.archiveFullContainers,
    caught: Breaks(Inv.fullArchiveKept),
    doc:
        'a close that goes on with an archive too large for its slot: its '
        'sites leave the list with nothing saved (ARCH-003, caught)',
  ),
  failkeepsturn(
    world: ActivationWorld.dnsFailsContainers,
    caught: Breaks(Inv.dnsTurnLive),
    doc:
        'a fetch no mirror answers that ends its flow holding the lists\' '
        'turn (caught)',
  ),
  builtatglobal(
    world: ActivationWorld.dnsContainers,
    caught: Breaks(Inv.told),
    doc:
        "a site's first view built told the app-wide level, not the one its "
        'site resolves to: a site off, or asking for a level it holds, runs '
        'another (caught)',
  ),
  preloadunbound(
    world: ActivationWorld.tabsCold,
    slice: (allowed: {'Preload'}),
    caught: Breaks(Inv.tabActive),
    doc:
        "a preload's frame that sees its site unloaded binds no tab, so the "
        'webview it builds shows none (caught)',
  ),
  reframeunbound(
    world: ActivationWorld.tabsRebuild,
    caught: Breaks(Inv.tabActive),
    doc:
        "a let-go webview's frame that shows the active tab and takes the "
        'queue but binds no tab: a loaded site with no webview shows a '
        'history (caught)',
  ),
  rebuildwarm(
    world: ActivationWorld.tabsRebuildSwitch,
    caught: Breaks(Inv.warmNotRebuilt),
    doc:
        'a switch back to a tab that kept a warm view that builds the tab '
        'a new one, as the switch did before TAB-023 showed it (caught)',
  ),
  letgodrops(
    world: ActivationWorld.tabsRebuildSwitch,
    caught: Breaks(Inv.heldBuilt),
    doc:
        'a let-go before its build\'s controller came that leaves the back '
        'stack the build took held for no build, queued for none: the '
        'history is lost (caught)',
  ),
  letgobound(
    world: ActivationWorld.tabsRebuild,
    caught: Breaks(Inv.tabShown),
    doc:
        "a let-go that drops the webview's history but leaves its tab "
        'bound: a site bound to a tab shows no history (caught)',
  ),
  joinkeepsid(
    world: ActivationWorld.joins,
    caught: Breaks(Inv.idsUnique),
    slice: (allowed: {'Join'}),
    doc:
        'a site that joins under the id a listed site holds shares it, so a '
        'lookup by id names two sites (ARCH-016, SEC-044, caught)',
  ),
  lateclear(
    world: ActivationWorld.coldstart,
    caught: Breaks(Inv.noSessionLoss),
    slice: (allowed: {'Preload'}),
    doc:
        "a launch clear outside the jar's turns empties a restored session "
        '(ISO-012, caught)',
  ),
  preloadbare(
    world: ActivationWorld.coldstart,
    caught: Breaks(Inv.noForeignSession),
    doc:
        "a preload loaded over the last session's jar runs on another site's "
        'session (NOTIF-017, caught)',
  ),
  closenoframe(
    world: ActivationWorld.archiveContainers,
    caught: Breaks(Inv.retired),
    doc:
        'a close deleting containers before the frame unmounts their '
        'webviews leaves one on disk (ARCH-014, caught)',
  ),
  deletenoframe(
    world: ActivationWorld.deleteContainers,
    caught: Breaks(Inv.retired),
    doc:
        'a delete deleting its container before the frame unmounts its '
        'webview leaves it on disk (CONT-010, caught)',
  ),
  importnocapture(
    world: ActivationWorld.imports,
    slice: (allowed: {'ImportSites'}),
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'an import that empties the jar without saving the share of a '
        'loaded site it carries again loses that session (ISO-015, caught)',
  ),
  importmergedrops(
    world: ActivationWorld.imports,
    slice: (allowed: {'Tap', 'Login', 'ImportSites'}),
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'an import that saves only the shares of the sites it carries again, '
        'then empties the jar: a loaded site it keeps listed loses its '
        'session (BACKUP-017, ISO-015, caught)',
  ),
  importdropsheld(
    world: ActivationWorld.importsArchive,
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'an import that empties the jar and never sets back the share a '
        'loaded incognito site holds in memory signs it out (INC-007, '
        'ISO-015, caught)',
  ),
  deletekeepsopener(
    world: ActivationWorld.tabsChildDeleteContainers,
    caught: Breaks(Inv.openerListed),
    doc:
        'a delete whose drop leaves the tabs its site opened following it '
        'leaves a tab following a site no longer listed (LIR-034, caught)',
  ),
  noreopen(
    world: ActivationWorld.tabsRerouteContainers,
    caught: Breaks(Inv.shownLoaded),
    doc:
        'a rebind that reroutes the slot on screen and starts no activation '
        'leaves it unloaded (LIR-024, caught)',
  ),
  rerouteinplace(
    world: ActivationWorld.tabsRerouteContainers,
    caught: Breaks(Inv.oneRoute),
    doc:
        'a reroute that moves a loaded slot to another site under one '
        'process-wide proxy and keeps it loaded runs two routes (LIR-024, '
        'caught)',
  ),
  landinplace(
    world: ActivationWorld.tabsResetContainers,
    caught: Breaks(Inv.tabBound),
    doc:
        "a landing that moves a loaded site's pointer without switching its "
        'webview leaves it built for another tab (TAB-014, caught)',
  ),
  ownerruninplace(
    world: ActivationWorld.tabsOwnerRunContainers,
    caught: Breaks(Inv.tabBound),
    doc:
        "an owner-run move that moves a loaded site's pointer without "
        'switching its webview leaves it built for another tab (LIR-018, '
        'caught)',
  ),
  childinplace(
    world: ActivationWorld.tabsChildContainers,
    caught: Breaks(Inv.tabBound),
    doc:
        "a child tab opened by moving a loaded site's pointer to it, "
        'without the switch that rebinds its webview, leaves the webview '
        'built for another tab (TAB-006, caught)',
  ),
  navtagatreply(
    world: ActivationWorld.tabsResetContainers,
    caught: Breaks(Inv.tabShown),
    doc:
        "an activation's back stack queued for the tab active at its read's "
        'reply, after a landing moved it: the build shows the tab the read '
        'began on (TAB-003, caught)',
  ),
  tabgateopen(
    world: ActivationWorld.tabs,
    slice: (allowed: {'Tap', 'OpenTab', 'CloseTab'}),
    caught: Breaks(Inv.oneTabFlow),
    doc:
        'a close that does not wait for the tab gate, starting beside a '
        'switch in flight (TAB-003, caught)',
  ),
  dupsourceclosed(
    world: ActivationWorld.tabs,
    slice: (allowed: {'Tap', 'DuplicateTab', 'CloseTab'}),
    caught: Breaks(Inv.dupSourceListed),
    doc:
        'a close that does not wait for the tab gate, closing the tab a '
        'duplicate in flight copies (TAB-010, caught)',
  ),
  pagegonerebinds(
    world: ActivationWorld.tabsPageGone,
    slice: (allowed: {'OpenTab'}),
    caught: Breaks(Inv.rebindsUp),
    doc:
        "a switch whose read of its target's back stack goes on once the "
        'page went away, rebinding a page that is gone (TAB-003, caught)',
  );

  const Mutant({
    required this.world,
    required this.caught,
    required this.doc,
    this.slice,
    this.also = const {},
  });

  final ActivationWorld world;
  final Caught caught;
  final String doc;
  final Slice? slice;
  final Map<ActivationWorld, String> also;

  /// Where the mistake is looked for in [world]: the world itself, or the
  /// part of it its [slice] lets land.
  WorldSpec get spec => _sliced(world, slice: slice, by: name);
}

/// [world], or the part of it [slice] lets land, for the mistake [by].
WorldSpec _sliced(
  ActivationWorld world, {
  required Slice? slice,
  required String by,
}) {
  final w = world.spec;
  if (slice == null) return w;
  assert(
    w.allowed == null || w.allowed!.containsAll(slice.allowed),
    '$by: a slice lets land only what its world does',
  );
  return (
    cookies: w.cookies,
    coldStart: w.coldStart,
    inputs: w.inputs,
    tabbed: w.tabbed,
    maxTabs: w.maxTabs,
    env: w.env,
    allowed: slice.allowed,
  );
}

/// How TLC shows a planted mistake.
sealed class Caught {
  const Caught();

  /// The line TLC prints when it catches the mistake.
  String get expect => switch (this) {
    Breaks(:final inv) => '${inv.tla} is violated',
    Deadlocks() => 'Deadlock reached',
    Stalls() => 'Temporal propert(y|ies).*violated',
  };
}

/// An invariant is violated.
final class Breaks extends Caught {
  const Breaks(this.inv);

  final Inv inv;
}

/// A behavior ends outside `Done`: every config checks for one.
final class Deadlocks extends Caught {
  const Deadlocks();
}

/// A flow never ends though every step it may take is taken
/// (`Prop_Terminates`, under the model's fairness, `FairSpec`).
final class Stalls extends Caught {
  const Stalls();
}

/// A mistake of `activation.tla`'s hand-written environment, planted by
/// its `Mistake` constant.
enum HandMistake {
  noturns(
    world: ActivationWorld.base,
    slice: (allowed: {'Tap', 'GoHome'}),
    caught: Breaks(Inv.noSessionLoss),
    doc:
        'jar operations that do not wait for each other lose a session '
        '(BUG-032, caught)',
  ),
  keepturn(
    world: ActivationWorld.plain,
    caught: Deadlocks(),
    doc:
        'a jar operation that keeps its turn leaves the flows behind it '
        'waiting forever (deadlock, caught)',
  ),
  joinsloaded(
    world: ActivationWorld.joins,
    slice: (allowed: {'GoHome'}),
    caught: Breaks(Inv.retired),
    doc:
        'a site whose webview is built before it joins the list is a loaded '
        'site off it (caught)',
  );

  const HandMistake({
    required this.world,
    this.slice,
    required this.caught,
    required this.doc,
  });

  final ActivationWorld world;
  final Slice? slice;
  final Caught caught;
  final String doc;

  /// Where the mistake is looked for ([Mutant.spec]).
  WorldSpec get spec => _sliced(world, slice: slice, by: name);
}

/// One run of TLC over `activation.tla`: the config it reads, the line its
/// output must carry, and the printed mutant it runs on, if any.
typedef Check = ({
  String cfg,
  WorldSpec world,
  String text,
  String expect,
  String label,
  Mutant? mutant,
});

/// Every check of `activation.tla`, from the enums above: a world's
/// invariants, each witness, each mutant in each world it is caught in,
/// each hand-written mistake; and each world [printed] for pairs no world
/// here can take, holding every invariant.
List<Check> activationChecks({
  required List<({String cfg, WorldSpec spec, String label})> printed,
}) {
  for (final w in ActivationWorld.values) {
    assert(
      w.invariants.every(invariantsOf(w.spec).contains),
      '${w.name} checks an invariant its constants give up',
    );
  }
  final checks = [
    for (final w in ActivationWorld.values)
      if (w.holds case final holds?)
        _check(
          cfg: w.cfg,
          world: w.spec,
          invariants: [for (final i in w.invariants) i.tla],
          live: w.live,
          expect: 'No error has been found',
          label: holds,
        ),
    for (final (:cfg, :spec, :label) in printed)
      _check(
        cfg: cfg,
        world: spec,
        invariants: [for (final i in invariantsOf(spec)) i.tla],
        expect: 'No error has been found',
        label: label,
      ),
    for (final x in Witness.values)
      _check(
        cfg: 'activation_reach_${x.name.toLowerCase()}',
        world: x.world.spec,
        invariants: [x.tla],
        expect: '${x.tla} is violated',
        label: x.doc,
      ),
    for (final m in Mutant.values)
      for (final (i, (world, spec, doc)) in [
        (m.world, m.spec, m.doc),
        for (final MapEntry(:key, :value) in m.also.entries)
          (key, key.spec, value),
      ].indexed)
        _check(
          cfg: 'activation_${m.name}${i == 0 ? '' : '_${_snake(world.name)}'}',
          world: spec,
          invariants: switch (m.caught) {
            Breaks(:final inv) => [inv.tla],
            Deadlocks() || Stalls() => [Inv.typeOK.tla],
          },
          live: m.caught is Stalls,
          expect: m.caught.expect,
          label: doc,
          mutant: m,
        ),
    for (final h in HandMistake.values)
      _check(
        cfg: 'activation_${h.name}',
        world: h.spec,
        mistake: h,
        invariants: switch (h.caught) {
          Breaks(:final inv) => [inv.tla],
          Deadlocks() || Stalls() => [Inv.typeOK.tla],
        },
        live: h.caught is Stalls,
        expect: h.caught.expect,
        label: h.doc,
      ),
  ];
  assert(
    {for (final c in checks) c.cfg}.length == checks.length,
    'two checks print one config',
  );
  assert(
    ActivationWorld.values.every(
      (w) =>
          w.holds != null ||
          (HandMistake.values.any((h) => h.world == w) &&
              !Witness.values.any((x) => x.world == w) &&
              !Mutant.values.any((m) => m.world == w || m.also.containsKey(w))),
    ),
    'a world that holds nothing runs only a planted hand-written mistake',
  );
  return checks;
}

Check _check({
  required String cfg,
  required WorldSpec world,
  HandMistake? mistake,
  required List<String> invariants,
  bool live = false,
  required String expect,
  required String label,
  Mutant? mutant,
}) {
  assert(
    {for (final e in world.env) e.op}.length == world.env.length,
    '$cfg replaces one operator twice',
  );
  final text = [
    '\\* $label',
    'CONSTANTS',
    '    Containers = ${(world.cookies == Cookies.containers).tla}',
    '    ColdStart = ${world.coldStart.tla}',
    '    Mistake = "${mistake?.name ?? 'none'}"',
    '    MaxInputs = ${world.inputs}',
    '    Tabbed = {${world.tabbed.join(', ')}}',
    '    MaxTabs = ${world.maxTabs}',
    switch (world.allowed) {
      null => '    Allowed <- Inputs',
      final a => '    Allowed = {${[for (final x in a.toList()..sort()) '"$x"'].join(', ')}}',
    },
    for (final e in Env.values)
      if (world.env.contains(e)) '    ${e.op.tla} <- ${e.by}',
    // Liveness is checked over the states themselves: a view that merges
    // two of them could hide a cycle a flow never leaves.
    if (live)
      'SPECIFICATION FairSpec'
    else ...[
      'SPECIFICATION Spec',
      'VIEW View',
    ],
    'INVARIANTS',
    for (final i in invariants) '    $i',
    if (live) ...['PROPERTY', '    Prop_Terminates'],
    '',
  ].join('\n');
  return (
    cfg: cfg,
    world: world,
    text: text,
    expect: expect,
    label: label,
    mutant: mutant,
  );
}

extension on bool {
  String get tla => this ? 'TRUE' : 'FALSE';
}

String _upper(String s) => '${s[0].toUpperCase()}${s.substring(1)}';

String _snake(String s) =>
    s.replaceAllMapped(RegExp('[A-Z]'), (m) => '_${m[0]!.toLowerCase()}');
