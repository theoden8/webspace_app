// Each mistake the model's mutants plant, planted in the code too: the
// runner takes a mutant's tables and definitions in place of the code's
// (`planted`, test/formal_model/mutants.dart), so the schedules must catch it
// as TLC does, by the script named here at the bound the schedules run at,
// on a check the walk states apart from the code it checks. A mutant no
// script of the walk reaches owes why, and the owed only shrink.
//
// Apart from activation_schedules_test.dart: a planted run's traces are a
// mutant's, which formal/verify.sh must not replay against the model.
@Tags(['formal'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'formal_model/checks.dart' show Mutant;
import 'formal_model/models.dart';
import 'package:webspace/services/dns_level_mask_engine.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/services/tor_engine.dart';
import 'package:webspace/services/tor_service.dart';

import 'helpers/fake_tor_runtime.dart';
import 'helpers/walk/activation_world.dart';
import 'helpers/walk/schedules.dart';

const _oneDomain = (
  hosts: ['one.example.com', 'two.example.com', 'example.com'],
  pool: <String>[],
  containers: false,
  incognito: <String>[],
);
const _mixed = (
  hosts: ['one.example.com', 'two.example.com', 'other.test'],
  pool: <String>[],
  containers: false,
  incognito: <String>[],
);
const _mixedContainers = (
  hosts: ['one.example.com', 'two.example.com', 'other.test'],
  pool: <String>[],
  containers: true,
  incognito: <String>[],
);
const _mixedIncognito = (
  hosts: ['one.example.com', 'two.example.com', 'other.test'],
  pool: <String>[],
  containers: false,
  incognito: ['other.test'],
);

/// Site 2 incognito on its own base domain, which an import world keeps
/// listed (site 3 joins).
const _secondIncognito = (
  hosts: ['one.example.com', 'private.test', 'other.test'],
  pool: <String>[],
  containers: false,
  incognito: ['private.test'],
);

/// Sites 0 and 1 on one proxy and site 2 on another, under one
/// process-wide proxy (PROXY-008).
const WalkProxies _mismatched = (
  routes: ['p1', 'p1', 'p2'],
  exits: [null, null, null],
  scope: WalkScope.global,
  defaultSession: [],
);

/// Every site on a route of its own, through the router, none sharing its
/// default session: a slot running as another site moves no rule
/// (PROXY-013), so its tab switch keeps views warm (TAB-023).
const WalkProxies _ownRoutes = (
  routes: ['p1', 'p2', 'p3'],
  exits: [null, null, null],
  scope: WalkScope.router,
  defaultSession: [],
);

/// Sites 0 and 1 on one Tor exit and site 2 on another (TOR-014).
const WalkProxies _exitPair = (
  routes: [null, null, null],
  exits: ['de', 'de', 'fr'],
  scope: WalkScope.session,
  defaultSession: [],
);

/// Sites 0 and 2 in the router's shared session, on two routes, and site 1
/// outside it (PROXY-013).
const WalkProxies _routerSession = (
  routes: ['p1', 'p1', 'p2'],
  exits: [null, null, null],
  scope: WalkScope.router,
  defaultSession: [0, 2],
);

/// Site 0 following the app-wide level, site 1 asking for level 2 and
/// site 2 with DNS blocking off; levels 1 and 2 to download (DNS-022).
const WalkDns _dnsSites = (siteLevels: [null, 2, kDnsLevelOff], levels: [1, 2]);

/// `All`, then sites 0 and 1, then site 2 (WEBSPACE-013).
const _spaces = [
  [0, 1],
  [2],
];

/// From launch: every site signed in last session, and the jar holding
/// what it left of sites 1 and 2; under containers, nothing.
const WalkLaunch _jarLaunch = (signedIn: [0, 1, 2], left: [1, 2]);
const WalkLaunch _boxLaunch = (signedIn: <int>[], left: <int>[]);

const _oneSignedIn = [Tap(0), Login(0)];
const _slot2Behind = [Tap(2), Login(2), Tap(0), Login(0)];
const _slot0Behind = [Tap(0), Login(0), Tap(2), Login(2)];

/// How the walk catches a planted mistake: from [setup], some schedule of
/// [script] within [preemptions] fails, and its failure names [breaks].
sealed class _Catch {
  const _Catch();
}

final class _By extends _Catch {
  const _By({
    required this.world,
    required this.setup,
    required this.script,
    required this.breaks,
    this.preemptions = 2,
  });

  /// The world, held to the mutant's declarations by the frame check.
  final ActivationWorld Function(Tables declared) world;
  final List<SiteAction> setup;
  final List<SiteAction> script;
  final String breaks;
  final int preemptions;
}

/// No script of the walk reaches the mistake yet: [why].
final class _Owed extends _Catch {
  const _Owed(this.why);
  final String why;
}

_Catch _catching(Mutant m) => switch (m) {
  Mutant.settlenotpicked => _By(
    world: (d) => ActivationWorld(_mixed, declared: d),
    setup: _slot0Behind,
    script: const [EditRoutes(1), Tap(0)],
    breaks: _disposedLive,
  ),
  Mutant.recapture => _By(
    world: (d) => ActivationWorld(_mixed, declared: d),
    setup: _slot0Behind,
    script: const [Pressure(), Pressure(), Tap(1)],
    breaks: 'walk-0 lost cookies its page set, while unloaded',
  ),
  Mutant.staleplan => _By(
    world: (d) => ActivationWorld(_oneDomain, declared: d),
    setup: _oneSignedIn,
    script: const [Tap(1), Tap(0)],
    breaks: _disposedLive,
  ),
  Mutant.noretry => _By(
    world: (d) => ActivationWorld(_mixed, declared: d),
    setup: _slot2Behind,
    script: const [Pressure(), Pressure(), Tap(2)],
    breaks: _disposedLive,
  ),
  Mutant.tierearly => _By(
    world: (d) => ActivationWorld(_oneDomain, declared: d),
    setup: _oneSignedIn,
    script: const [Tap(1), Tap(0)],
    breaks: 'a loaded site is at savedForRestore',
  ),
  Mutant.markerbytarget => _By(
    world: (d) => ActivationWorld(_mixedContainers, declared: d),
    setup: _slot2Behind,
    script: const [Tap(2), Tap(2), Pressure(), Pressure()],
    breaks: 'memory pressure unloaded walk-2 while its activation ran',
  ),
  // Site 2 is incognito and webspace 1 does not show it: the switch's
  // rule names it, where the code's plan keeps it loaded.
  Mutant.switchdropsincognito => _By(
    world: (d) => ActivationWorld(_mixedIncognito, spaces: _spaces, declared: d),
    setup: const [..._slot2Behind, GoHome()],
    script: const [SwitchWebspace(1)],
    breaks: 'the switch unloads what its printed rule names',
  ),
  Mutant.incognitonuked => _By(
    world: (d) => ActivationWorld(_mixedIncognito, declared: d),
    setup: _slot2Behind,
    script: const [Tap(0)],
    breaks: 'walk-2 lost cookies its page set, while loaded',
  ),
  Mutant.nukeignored => _By(
    world: (d) => ActivationWorld(_mixed, declared: d),
    setup: const [..._oneSignedIn, Fails(Fault.jarClear)],
    script: const [Tap(1)],
    breaks: "the jar holds another site's cookies under loaded",
  ),
  Mutant.repause => _By(
    world: (d) => ActivationWorld(_mixed, declared: d),
    setup: _slot0Behind,
    script: const [Tap(1)],
    breaks: 'a flow never finished, though every reply it waited on landed',
  ),
  Mutant.joinkeepsid => const _Owed(
    "the walk's joining site never holds a listed site's id (its worlds "
    'leave Clashing empty), so its land renames none; TLC catches it in the '
    'joins world, where ClashOne does',
  ),
  Mutant.lateclear => _By(
    world: (d) => ActivationWorld(_mixed, launch: _jarLaunch, declared: d),
    setup: const [],
    script: const [Preload(0)],
    breaks: 'clearJar as  changed queue, which it does not write',
  ),
  Mutant.preloadbare => _By(
    world: (d) => ActivationWorld(_mixed, launch: _jarLaunch, declared: d),
    setup: const [],
    script: const [Preload(0)],
    breaks: 'walk-0 lost cookies its page set, while loaded',
  ),
  Mutant.preloadmismatch => _By(
    world: (d) => ActivationWorld(
      _mixed,
      launch: _jarLaunch,
      proxies: _mismatched,
      declared: d,
    ),
    setup: const [],
    script: const [Preload(0), Preload(2)],
    breaks: _twoRoutes,
  ),
  Mutant.reopenbesidenested => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _mismatched,
      rehosts: true,
      nestedOpens: true,
      declared: d,
    ),
    setup: const [Tap(0)],
    script: const [ChildTab(0, host: 2), OpenNested(0)],
    breaks: _twoRoutes,
  ),
  Mutant.sessionkeepsslot => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _routerSession,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0), Reroute()],
    script: const [Tap(2), ChildTab(0, host: 1, follows: true), Reroute()],
    breaks: _twoRoutes,
    preemptions: 3,
  ),
  Mutant.savekeepsgone => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [GoHome(), Reroute()],
    breaks: 'outlived its tab',
  ),
  Mutant.rebindskipsclose => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0), OpenTab(0, tab: 1), OpenTab(0, tab: 0)],
    script: const [CloseTab(0, tab: 0)],
    breaks: 'outlived its tab',
  ),
  Mutant.subtreekeepsslot => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      tabbed: true,
      declared: d,
    ),
    setup: const [Tap(0), ChildTab(0)],
    script: const [CloseTab(0, tab: 0, fromSheet: true, subtree: true)],
    breaks: 'while its active tab is',
  ),
  Mutant.deletekeepsopener => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      rehosts: true,
      declared: d,
    ),
    setup: const [
      Tap(1),
      ChildTab(1, host: 0),
      ChildTab(1, host: 2, follows: true),
    ],
    script: const [Delete()],
    breaks: 'changed link, opener in deleteDropReply',
  ),
  Mutant.torkeepsslot => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _exitPair,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(1), Tap(0)],
    script: const [ChildTab(0, host: 2)],
    breaks: 'two running Tor sites run different exits',
  ),
  Mutant.screenskipsslot => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _mismatched,
      rehosts: true,
      nestedOpens: true,
      declared: d,
    ),
    setup: const [Tap(0), ChildTab(0, host: 2)],
    script: const [OpenNested(0)],
    breaks: 'the process-wide proxy moved under webview',
  ),
  Mutant.nestedonce => _By(
    world: (d) => _nestedWorld(declared: d),
    setup: const [],
    script: const [Tap(0), OpenNested(2), Preload(1)],
    breaks: 'a nested screen went up beside a site on another route',
  ),
  Mutant.nestedrestores => _By(
    world: (d) => ActivationWorld(
      _mixed,
      launch: _jarLaunch,
      proxies: _mismatched,
      nestedOpens: true,
      declared: d,
    ),
    setup: const [Tap(0), Login(0)],
    script: const [OpenNested(2)],
    breaks: 'a nested open restored into the shared jar',
  ),
  Mutant.preloadunchecked => _By(
    world: (d) => _nestedWorld(declared: d),
    setup: const [],
    script: const [OpenNested(2), Preload(1)],
    breaks: _twoRoutes,
    preemptions: 3,
  ),
  Mutant.wakeunchecked => _By(
    world: (d) => _wakeWorld(declared: d, nestedOpens: false),
    setup: const [],
    script: const [Background(), Wake()],
    breaks: 'the process-wide proxy moved under headless',
  ),
  Mutant.wakeendsearly => _By(
    world: (d) => _wakeWorld(declared: d, nestedOpens: false),
    setup: const [],
    script: const [Background(), Wake()],
    breaks: 'NOTIF-021: a wake leaves no headless check running',
  ),
  Mutant.wakebesidetap => _By(
    world: (d) => _wakeWorld(declared: d, nestedOpens: false),
    setup: const [],
    script: const [Tap(2), Background(), Wake()],
    breaks: _twoRoutes,
    preemptions: 3,
  ),
  Mutant.wakebesidenested => _By(
    world: (d) => _wakeWorld(declared: d, nestedOpens: true),
    setup: const [],
    script: const [OpenNested(2), Background(), Wake()],
    breaks: 'a nested open unloads what its printed rules name',
  ),
  Mutant.nohome => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      proxies: _mismatched,
      declared: d,
    ),
    setup: const [Tap(0), Tap(1)],
    script: const [Tap(2), Delete()],
    breaks: _screenUnloaded,
  ),
  Mutant.deletenoframe => _By(
    world: (d) => ActivationWorld(_mixedContainers, deletes: true, declared: d),
    setup: const [Tap(0)],
    script: const [Delete()],
    breaks: _offTheList,
  ),
  Mutant.importnocapture => _By(
    world: (d) => ActivationWorld(
      _mixed,
      joins: true,
      imports: true,
      declared: d,
    ),
    setup: _oneSignedIn,
    script: const [ImportBackup()],
    breaks: 'walk-0 lost cookies its page set, while unloaded',
  ),
  Mutant.importdropsheld => _By(
    world: (d) => ActivationWorld(
      _secondIncognito,
      joins: true,
      imports: true,
      declared: d,
    ),
    setup: const [Tap(1), Login(1), Tap(0), Login(0)],
    script: const [ImportBackup()],
    breaks: 'walk-1 lost cookies its page set, while loaded',
  ),
  Mutant.importmergedrops => _By(
    world: (d) => ActivationWorld(
      _mixed,
      joins: true,
      imports: true,
      declared: d,
    ),
    setup: const [Tap(1), Login(1)],
    script: const [ImportBackup()],
    breaks: 'walk-1 lost cookies its page set',
  ),
  Mutant.closenoframe => _By(
    world: (d) =>
        ActivationWorld(_mixedContainers, archived: true, declared: d),
    setup: const [Tap(2), ArchiveSite(2), Tap(0)],
    script: const [CloseArchive()],
    breaks: _offTheList,
  ),
  Mutant.noreopen => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _mismatched,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [Reroute(), OpenTab(0, tab: 0)],
    breaks: _screenUnloaded,
  ),
  Mutant.rerouteinplace => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _mismatched,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1), Tap(1)],
    script: const [Reroute()],
    breaks: 'the process-wide proxy moved under webview',
  ),
  Mutant.landinplace => _By(
    world: (d) => ActivationWorld(_mixedContainers, tabbed: true, declared: d),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [HomeLand(0)],
    breaks: "'s webview is built for tab",
  ),
  Mutant.ownerruninplace => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _mismatched,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [OwnerRun(0)],
    breaks: "'s webview is built for tab",
  ),
  Mutant.childinplace => _By(
    world: (d) => ActivationWorld(_mixedContainers, tabbed: true, declared: d),
    setup: const [Tap(0)],
    script: const [ChildTab(0)],
    breaks: "'s webview is built for tab",
  ),
  Mutant.takeany => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0), Login(0), Tap(1)],
    script: const [Tap(0), CloseTab(0, tab: 0)],
    // The binding's own assert catches it before the walk's invariant does.
    breaks: 'a held back stack belongs to the live build',
  ),
  // The page goes while the switch reads its target's back stack: the
  // mutant's read goes on to the rebind, which asserts the page up.
  Mutant.pagegonerebinds => _By(
    world: (d) => ActivationWorld(
      _mixed,
      tabbed: true,
      pageLeaves: true,
      declared: d,
    ),
    setup: const [Tap(0)],
    script: const [OpenTab(0, tab: 1), PageGone()],
    breaks: 'a tab rebind runs on a page that is up',
  ),
  Mutant.tabgateopen => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0)],
    script: const [OpenTab(0, tab: 1), CloseTab(0, tab: 0)],
    breaks: 'a tab handler took the gate another held',
  ),
  Mutant.dupsourceclosed => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0)],
    script: const [DuplicateTab(0), CloseTab(0, tab: 0)],
    breaks: 'a tab handler took the gate another held',
  ),
  Mutant.navtagatreply => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0), OpenTab(0, tab: 1), Tap(1)],
    script: const [Tap(0), HomeLand(0)],
    breaks: "webview shows another tab's history",
  ),
  Mutant.warmnolimit => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      tabbed: true,
      warmLimits: (own: 1, hosted: 0),
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [ChildTab(0)],
    breaks: 'more warm views than the limit',
  ),
  Mutant.capignoreswarm => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      tabbed: true,
      caps: (loaded: 2, resident: 1),
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [Tap(1)],
    breaks: 'does not offer',
  ),
  Mutant.warmanysite => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      proxies: _ownRoutes,
      rehosts: true,
      declared: d,
    ),
    setup: const [Tap(0)],
    script: const [ChildTab(0, host: 2)],
    breaks: 'running as another site',
  ),
  Mutant.closekeepswarm => _By(
    world: (d) => ActivationWorld(_mixedContainers, tabbed: true, declared: d),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [CloseTab(0, tab: 0)],
    breaks: 'a tab it closed',
  ),
  Mutant.captureatreply => const _Owed(
    "the capture's key is the binding's own (NavCapture), which `Capture` "
    'describes as a write of `file` the platform holds: planting it changes '
    'no code',
  ),
  Mutant.preloadunbound => const _Owed(
    "the frame is the walk's own (`_buildWebViews`), which `TabVars.framed` "
    'describes as writes of `built`, `hist` and `queued` the platform holds: '
    'planting it changes no code',
  ),
  Mutant.reframeunbound => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      tabbed: true,
      declared: d,
    ),
    setup: const [Tap(0)],
    script: const [RendererGone(0)],
    breaks: 'changed built, which it does not write',
  ),
  Mutant.letgobound => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      tabbed: true,
      declared: d,
    ),
    setup: const [Tap(0)],
    script: const [RendererGone(0)],
    breaks: 'letGo as  changed built, which it does not write',
  ),
  // Back on its first tab, which kept its view warm: the mutant's switch
  // gives it the other epoch, which the ghost's assert refuses.
  Mutant.rebuildwarm => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      tabbed: true,
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [OpenTab(0, tab: 0)],
    breaks: 'a switch built a new webview for a target that kept a warm one',
  ),
  // Back on its first tab, site 1's rebuild takes the back stack its switch
  // away saved; the renderer dies before that build's controller comes. No
  // view stays warm, so the switch back rebuilds (TAB-023).
  Mutant.letgodrops => _By(
    world: (d) => ActivationWorld(
      _mixedContainers,
      deletes: true,
      tabbed: true,
      lateControllers: true,
      warmLimits: (own: 0, hosted: 0),
      declared: d,
    ),
    setup: const [Tap(0), OpenTab(0, tab: 1)],
    script: const [OpenTab(0, tab: 0), RendererGone(0)],
    breaks: 'letGo as  changed queued, which it does not write',
  ),
  Mutant.foldbeforelevel => _By(
    world: (d) => ActivationWorld(_mixed, dns: _dnsSites, declared: d),
    setup: const [Tap(0)],
    script: const [DnsDownload(0)],
    breaks: 'where its site resolves to',
  ),
  // Site 3's archive outgrew its slot; a close that does not ask goes on
  // to seal and save it.
  Mutant.fullclosed => _By(
    world: (d) => ActivationWorld(_mixedContainers, archived: true, declared: d),
    setup: const [Tap(2), ArchiveSite(2), Tap(0), Fails(Fault.archiveFull)],
    script: const [CloseArchive()],
    breaks: 'exceeds slot capacity',
  ),
  // Every mirror is down: the download's turn outlives it, and the level
  // asked after it waits on a flow that has ended.
  Mutant.failkeepsturn => _By(
    world: (d) => ActivationWorld(_mixedContainers, dns: _dnsSites, declared: d),
    setup: const [Tap(0), Fails(Fault.dnsFetch)],
    script: const [DnsDownload(0), DnsAddLevel(1)],
    breaks: 'turn went to a flow out of the order asked',
  ),
  // Site 2's DNS blocking is off: once a download makes level 1 app-wide,
  // its view built is told 1 where its site resolves to 0.
  Mutant.builtatglobal => _By(
    world: (d) => ActivationWorld(_mixed, dns: _dnsSites, declared: d),
    setup: const [DnsDownload(0)],
    script: const [Tap(2)],
    breaks: 'where its site resolves to',
  ),
  Mutant.pointerearly => _By(
    world: (d) => ActivationWorld(_mixed, tabbed: true, declared: d),
    setup: const [Tap(0)],
    script: const [OpenTab(0, tab: 1)],
    breaks: 'while its active tab is',
  ),
  Mutant.spaceold => _By(
    world: (d) => ActivationWorld(_mixed, spaces: _spaces, declared: d),
    setup: const [],
    script: const [Tap(2), SwitchWebspace(1)],
    breaks: 'came on screen while a webspace switch that stopped showing it '
        'stood',
  ),
};

const _disposedLive =
    "an unload disposed the site on screen or the live activation's target";
const _twoRoutes = 'two running sites in one proxy scope run different routes';
const _screenUnloaded = 'the site on screen is not loaded';
const _offTheList =
    'a site off the list is still loaded, on screen, mounted or on disk';

ActivationWorld _nestedWorld({required Tables declared}) => ActivationWorld(
  _mixedContainers,
  launch: _boxLaunch,
  proxies: _mismatched,
  nestedOpens: true,
  declared: declared,
);

ActivationWorld _wakeWorld({
  required Tables declared,
  required bool nestedOpens,
}) => ActivationWorld(
  _mixedContainers,
  launch: _boxLaunch,
  proxies: _mismatched,
  nestedOpens: nestedOpens,
  wakes: true,
  declared: declared,
);

/// The mutants no script reaches yet; one more fails, one fewer is to be
/// written down here. Three since `joinkeepsid` moved from a hand mistake,
/// which no code ran at all, to a mutant of `JoinTable`: the sum of hand
/// mistakes and owed mutants did not rise. What closes it: the walk driving
/// an archive open with a clash that lands between its admission and its
/// land, which is also the only walk coverage `Admitted.readmit` would get.
const _owedAtMost = 3;

void main() {
  setUpAll(
    () => TorService.overrideEngine(
      TorEngine(
        runtime: FakeTorRuntime(isAvailable: false),
        sessionSecret: 'walk',
      ),
    ),
  );
  // A planted mistake breaks its run mid-claim; the next world starts on a
  // rule with nothing under way.
  tearDown(ProcessRoute.instance.abandonClaimsForTest);

  for (final m in Mutant.values) {
    switch (_catching(m)) {
      case _By(:final world, :final setup, :final script, :final breaks,
          :final preemptions):
        Future<ScheduleSearch> search({required Tables declared}) =>
            expectEveryScheduleHolds(
              world: () => world(declared),
              setup: setup,
              script: script,
              preemptions: preemptions,
              commutes: null,
            );
        test('${m.name}: the code holds without it', () async {
          await search(declared: tables);
        }, timeout: Timeout.none);
        test('${m.name}: planted in the code, $script breaks "$breaks"',
            () async {
          await expectLater(
            planted(m).run(() => search(declared: mutated(m))),
            throwsA(
              isA<TestFailure>().having(
                (e) => e.message,
                'message',
                contains(breaks),
              ),
            ),
          );
        }, timeout: Timeout.none);
      case _Owed(:final why):
        test('${m.name}: planted in the code', () {}, skip: why);
    }
  }

  test('the mutants no script reaches only shrink', () {
    final owed = [
      for (final m in Mutant.values)
        if (_catching(m) is _Owed) m.name,
    ];
    expect(owed.length, lessThanOrEqualTo(_owedAtMost), reason: '$owed');
  });
}
