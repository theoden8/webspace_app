// Every interleaving of the real activation stack within a bound: for each
// page, each starting state and each script of user and OS actions, every
// schedule of platform replies and action arrivals with at most two
// preemptions (schedules.dart says what counts), less those that only swap
// two steps whose footprints share no variable (tableCommutes), which end
// where the schedule kept does. The random walks sample past the bound;
// the named scripts below, each a bug the code once had or an arm no
// schedule within the bound takes, run at the bound that reaches it.
// SCHEDULE_LENGTH and SCHEDULE_PREEMPTIONS widen the bound
// locally; SCHEDULE_REDUCTION=off runs every schedule within one
// preemption, none pruned, as the search did before, and SCHEDULE_STATS=1
// prints how many schedules ran.
//
// formal/verify.sh runs this file once, sharded, in its schedules stage;
// the whole-suite runs exclude the tag (test/js/schedules_run_once.test.js).
@Tags(['schedules'])
library;

import 'dart:io' show Platform;

import 'package:flutter_test/flutter_test.dart';
import 'package:stack_trace/stack_trace.dart';
import 'formal_model/models.dart';
import 'package:webspace/services/dns_level_mask_engine.dart';
import 'package:webspace/services/tor_engine.dart';
import 'package:webspace/services/tor_service.dart';

import 'helpers/fake_tor_runtime.dart';
import 'helpers/walk/activation_world.dart';
import 'helpers/walk/schedules.dart';
import 'helpers/walk/shards.dart';
import 'helpers/walk/step_traces.dart';
import 'helpers/walk/footprint_reads.dart';
import 'helpers/walk/table_commutes.dart';

/// Three sites as in formal/kernel.cfg: all on one base domain, so each
/// switch unloads the site it replaces; or two sharing one and a third apart.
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

/// [_mixedContainers] with its second site a file import, read from the
/// import store as it activates (`HtmlReply`).
const _withImport = (
  hosts: ['one.example.com', 'file:///page.html', 'other.test'],
  pool: <String>[],
  containers: true,
  incognito: <String>[],
);

/// [_mixed] with its third site incognito, on a base domain of its own.
const _mixedIncognito = (
  hosts: ['one.example.com', 'two.example.com', 'other.test'],
  pool: <String>[],
  containers: false,
  incognito: ['other.test'],
);

/// [_mixed] with its second site incognito, on a base domain of its own,
/// which an import world keeps listed (the third site joins).
const _secondIncognito = (
  hosts: ['one.example.com', 'private.test', 'other.test'],
  pool: <String>[],
  containers: false,
  incognito: ['private.test'],
);

/// Two incognito sites on base domains of their own, both listed in an
/// import world (the third site joins), so an import keeps both loaded and
/// sets each share back in turn.
const _twoIncognito = (
  hosts: ['private.test', 'other.test', 'one.example.com'],
  pool: <String>[],
  containers: false,
  incognito: ['private.test', 'other.test'],
);

/// Three sites on three base domains, so all three stay loaded together
/// on the shared jar.
const _threeBases = (
  hosts: ['one.example.com', 'other.test', 'third.example.org'],
  pool: <String>[],
  containers: false,
  incognito: <String>[],
);

const _pages = <String, WalkPage>{
  'one base domain, shared jar': _oneDomain,
  'mixed, shared jar': _mixed,
  'mixed, containers': _mixedContainers,
};

/// Where each script starts: one site signed in on screen, or a second
/// signed in and loaded behind it, on a base domain of its own or on the one
/// slot 1 shares.
const _oneSignedIn = [Tap(0), Login(0)];
const _slot2Behind = [Tap(2), Login(2), Tap(0), Login(0)];
const _slot0Behind = [Tap(0), Login(0), Tap(2), Login(2)];

const _setups = <String, List<SiteAction>>{
  'one site signed in': _oneSignedIn,
  'slot 2 signed in behind': _slot2Behind,
  'slot 0 signed in behind': _slot0Behind,
};

/// From launch: every site signed in last session, and the jar holding what
/// it left of slot 1, which shares slot 0's base domain, and of slot 2.
/// Under containers the jar is no site's, so nothing is left in it.
const _launches = <String, ({WalkPage page, WalkLaunch launch})>{
  'mixed, shared jar, from launch': (
    page: _mixed,
    launch: (signedIn: [0, 1, 2], left: [1, 2]),
  ),
  'mixed, containers, from launch': (
    page: _mixedContainers,
    launch: (signedIn: <int>[], left: <int>[]),
  ),
};

/// The proxies the launch sweeps run under: sites 0 and 1 on one proxy and
/// site 2 on another under one process-global proxy (PROXY-008); the same
/// routes under the router, with sites 0 and 2 in its default session
/// (PROXY-013, LIR-024); and sites 0 and 1 on Tor with different exits
/// beside a direct site 2, a proxy per session (TOR-025).
const _proxied = <String, WalkProxies>{
  'mismatched proxies': (
    routes: ['p1', 'p1', 'p2'],
    exits: [null, null, null],
    scope: WalkScope.global,
    defaultSession: [],
  ),
  'the router': (
    routes: ['p1', 'p1', 'p2'],
    exits: [null, null, null],
    scope: WalkScope.router,
    defaultSession: [0, 2],
  ),
  'two Tor exits': (
    routes: [null, null, null],
    exits: ['de', 'fr', null],
    scope: WalkScope.session,
    defaultSession: [],
  ),
};

const _launchAlphabet = <SiteAction>[
  Preload(0),
  Preload(1),
  Preload(2),
  Tap(0),
  Tap(2),
  GoHome(),
  Pressure(),
  Move(0, to: 2),
];

/// The inputs around a nested open: a link opening a site whose route or
/// Tor exit differs from the loaded ones', beside the launch's preloads, a
/// tap and memory pressure (LIR-011, PROXY-008).
const _nestedAlphabet = <SiteAction>[
  Preload(0),
  Preload(1),
  Tap(0),
  OpenNested(1),
  OpenNested(2),
  Pressure(),
];

/// The inputs around a background wake (NOTIF-016): a tap that may still
/// be in flight as the app leaves the screen, a launch preload, the wake
/// that checks the notification sites headless, memory pressure, and the
/// app's return.
const _wakeAlphabet = <SiteAction>[
  Tap(2),
  Preload(0),
  Background(),
  Wake(),
  Pressure(),
  Foreground(),
];

/// A DNS level the user downloads that lands while a background wake's
/// checks load: each check is one of the views the lists tell as they move
/// (DNS-022, NOTIF-016). A download starts only on screen.
const _dnsWakeAlphabet = <SiteAction>[
  DnsAddLevel(1),
  Background(),
  Wake(),
];

/// A link opening the site on another route beside a background wake
/// (BUG-037): the app may leave the screen while the open waits on the
/// proxy, and the wake's checks ask the rule beside an open in flight.
const _nestedWakeAlphabet = <SiteAction>[
  OpenNested(2),
  Background(),
  Wake(),
  Foreground(),
  Tap(0),
];

/// DNS (DNS-022): the first site follows the app-wide level, the second
/// asks for level 2 and the third has DNS blocking off.
const WalkDns _dnsSites = (siteLevels: [null, 2, kDnsLevelOff], levels: [1, 2]);

/// The inputs around a DNS download: level 1 as the app-wide level, level
/// 2 for the site that asks for it, the clear, and the taps and pressure
/// that build and drop the views they reach.
const _dnsAlphabet = <SiteAction>[
  Tap(0),
  Tap(1),
  DnsDownload(0),
  DnsAddLevel(1),
  DnsClear(),
  Pressure(),
];

/// The startup sweep's prune and a settings import against the downloads
/// and a tap: level 1 fetched for no site and dropped, or made the app's
/// level and kept; an import of level 2 or of off (DNS-021, DNS-022).
const _dnsTrimAlphabet = <SiteAction>[
  Tap(1),
  DnsDownload(0),
  DnsAddLevel(0),
  DnsPrune(),
  DnsImport(1),
  DnsImport(2),
];

/// A wake the model broke before the code ran it, at three preemptions,
/// under the mismatched proxies (BUG-037).
const _wakeRegressions = <String, List<SiteAction>>{
  'a wake checks a site beside a tap in flight, whose plan ran before it':
      [Tap(2), Background(), Wake()],
};

/// A nested open the code once broke (BUG-037), at three preemptions, under
/// the mismatched proxies: the preload's commit beside a screen needs the
/// open's move and the preload's two replies to cross.
const _nestedRegressions = <String, List<SiteAction>>{
  'a tap in flight commits beside a nested screen, which unloaded the '
      'site on screen': [Tap(0), OpenNested(2)],
  'a site loaded during a nested open stays beside its screen': [
    Tap(0),
    OpenNested(2),
    Preload(1),
  ],
  'a tap during a nested open has its site disposed': [
    Preload(0),
    OpenNested(2),
    Tap(0),
  ],
  'a preload commits beside a nested screen that went up since its input': [
    OpenNested(2),
    Preload(1),
  ],
  'a nested open superseded after its proxy moved keeps its claim': [
    OpenNested(2),
    Preload(1),
    Tap(0),
  ],
};

/// A plan's later victim another flow unloaded first, at three
/// preemptions, under the mismatched proxies, with sites 0 and 1 loaded on
/// the one route and site 1's cache cleared: a tap of site 2 unloads both,
/// and pressure evicts site 1 while site 0 unloads, so the plan's next step
/// finds it gone.
const _unloadRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
      'a plan skips a victim another flow unloaded first': (
        setup: [Tap(0), Preload(1), Pressure()],
        script: [Tap(2), Pressure()],
      ),
    };

/// A plan's cache clear another flow got to first, at three preemptions, on
/// the shared jar with two sites loaded and none kept resident: a tap of
/// site 1 unloads site 0, whose base domain it shares, and clears site 2,
/// and pressure clears site 2 while site 0 unloads, so the plan's clear
/// finds it no longer resident.
const _clearRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
      'a plan skips a clear another flow ran first': (
        setup: [Tap(2), Tap(0)],
        script: [Tap(1), Pressure()],
      ),
    };

/// A tab flow beside an import the code once broke, at one preemption, in
/// the tabbed import world: the backup's tabs replaced site 1's, so the
/// switch's target and the duplicate's source were gone, the dropped tab's
/// file outlived it (BUG-036), and the flow went on acting on the site the
/// import replaced (BACKUP-003).
const _tabImportRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
      "a tab switch beside an import keeps the carried site's tabs": (
        setup: [Tap(0), NewTab(0)],
        script: [OpenTab(0, tab: 0), ImportBackup()],
      ),
      "a duplicate beside an import keeps the carried site's tabs": (
        setup: [Tap(0)],
        script: [DuplicateTab(0), ImportBackup()],
      ),
    };

/// A launch the code once broke, at two preemptions.
const _launchRegressions = <String, List<SiteAction>>{
  'a notification site loaded over what the last session left (NOTIF-017)': [
    Preload(0),
    Preload(2),
  ],
  'the launch clear empties a session a restore put back (ISO-012)': [
    Preload(2),
    Tap(0),
    Preload(1),
  ],
  'a tap supersedes a preload under way': [Preload(0), Tap(2), Preload(1)],
};

/// A script the code once broke, with the page and setup it broke from,
/// each run at two preemptions.
const _regressions =
    <
      String,
      ({WalkPage page, List<SiteAction> setup, List<SiteAction> script})
    >{
      // Every switch on the shared jar empties it, and the restore set back
      // only the sites whose share it saved, so a loaded incognito site was
      // signed out by any other site's activation (INC-001).
      'a switch keeps a loaded incognito site\'s session (INC-001)': (
        page: _mixedIncognito,
        setup: _slot2Behind,
        script: [Tap(1)],
      ),
      'an unloaded incognito site leaves nothing in its storage (INC-001)': (
        page: _mixedIncognito,
        setup: _slot2Behind,
        script: [Pressure(), Pressure(), Tap(1)],
      ),
      // The second pressure picks the incognito site behind while a tap's
      // restore holds the jar, and a tap that opens the victim before its
      // turn makes it unevictable, so the turn spares it rather than
      // disposing the site on screen.
      'an incognito victim opened before its turn is spared': (
        page: _mixedIncognito,
        setup: _slot2Behind,
        script: [Pressure(), Tap(1), Pressure(), Tap(2)],
      ),
      'an incognito target has nothing to restore (INC-001)': (
        page: _mixedIncognito,
        setup: _oneSignedIn,
        script: [Tap(2)],
      ),
      // The walk kept an incognito site's sign-in past its unload, so the
      // restore a switch ran between them read as its session lost.
      'an incognito site opened again after its unload starts signed out '
          '(INC-001)': (
        page: _mixedIncognito,
        setup: [..._slot2Behind, Pressure(), Pressure()],
        script: [Tap(1), Tap(2)],
      ),
      // Each loaded site's share goes back after the target's, one site at
      // a time (ISO-003).
      'a restore sets back the share of every other loaded site': (
        page: _threeBases,
        setup: [
          Tap(0),
          Login(0),
          Tap(1),
          Login(1),
          Tap(2),
          Login(2),
        ],
        script: [Tap(0)],
      ),
      // A page signs in once the switch to it has settled, and the next
      // switch saves that session for it alone (ISO-003).
      'a session the page wrote after its switch goes with its site': (
        page: _threeBases,
        setup: [],
        script: [Tap(0), Login(0), Tap(1), Tap(0)],
      ),
      // A home reset's unload picks its site, so it backs off once a tap
      // has made the site its target or put it on screen (BUG-033).
      'a home reset backs off from a site a tap opens (BUG-033)': (
        page: _threeBases,
        setup: [Tap(0), Login(0), Tap(1), Login(1)],
        script: [UnloadSite(0), Tap(0)],
      ),
      // The site on screen keeps its place, its webview built afresh: a
      // reset that unloaded it left LAZY-003's placeholder (LAZY-007).
      'a home reset of the site on screen keeps it loaded (LAZY-007)': (
        page: _threeBases,
        setup: [Tap(0), Login(0), Tap(1), Login(1)],
        script: [UnloadSite(1), Tap(0)],
      ),
      // A settings edit unloads a site off screen that a tap may be opening
      // meanwhile: the switch lands on a loaded site and no session is lost
      // (LAZY-007, PROXY-008).
      'a settings edit unloads a site a tap opens (PROXY-008)': (
        page: _threeBases,
        setup: [Tap(0), Login(0), Tap(1), Login(1)],
        script: [EditRoutes(1), Tap(0)],
      ),
      // A jar that does not answer: what the capture could not read stays
      // as stored, and a restore that cannot read, empty or refill the jar
      // leaves its target unshown, whatever lands meanwhile (ISO-014).
      'an unload whose capture the jar refuses keeps the stored session '
          '(ISO-014)': (
        page: _oneDomain,
        setup: [..._oneSignedIn, Fails(Fault.jarRead)],
        script: [Tap(1), Tap(0)],
      ),
      'a restore whose nuke the jar refuses leaves its target unshown '
          '(ISO-014)': (
        page: _mixed,
        setup: [..._oneSignedIn, Fails(Fault.jarClear)],
        script: [Tap(2)],
      ),
      'a refill the jar refuses writes the rest, then leaves its target '
          'unshown (ISO-014)': (
        page: _mixed,
        setup: [..._slot2Behind, Fails(Fault.jarWrite)],
        script: [Tap(2)],
      ),
      'a second tap reads the jar a restore emptied (BUG-032)': (
        page: _oneDomain,
        setup: _oneSignedIn,
        script: [Tap(0), Tap(0)],
      ),
      'an unload captures a site a switch already unloaded (BUG-032)': (
        page: _mixed,
        setup: _slot0Behind,
        script: [Pressure(), Pressure(), Tap(1)],
      ),
      'an unload removes the position it took before a move (BUG-029)': (
        page: _mixed,
        setup: _slot2Behind,
        script: [Pressure(), Pressure(), Move(0, to: 2)],
      ),
      'a superseded switch leaves the screen on a site it unloaded (BUG-029)': (
        page: _oneDomain,
        setup: _oneSignedIn,
        script: [Tap(1), Move(0, to: 2)],
      ),
      'a double tap unmarks its target before pressure (CONT-003)': (
        page: _mixedContainers,
        setup: _slot2Behind,
        script: [Tap(2), Tap(2), Pressure(), Pressure()],
      ),
      'a superseded switch disposes the site a tap back opens (BUG-033)': (
    page: _oneDomain,
    setup: _oneSignedIn,
    script: [Tap(1), Tap(0)],
  ),
  'an eviction under way disposes the site a tap opens (BUG-033)': (
        page: _mixed,
        setup: _slot2Behind,
        script: [Pressure(), Pressure(), Tap(2)],
      ),
    };

/// Tabs (TAB-003): pages whose first site starts with a second tab, from
/// that site on screen, loaded behind the third, or unloaded with its state
/// saved.
const _tabPages = <String, WalkPage>{
  'mixed, shared jar': _mixed,
  'mixed, containers': _mixedContainers,
};

const _tabSetups = <String, List<SiteAction>>{
  'one site signed in': _oneSignedIn,
  'slot 0 signed in behind': _slot0Behind,
  // Slot 0's state is saved when slot 1, on its base domain, unloads it.
  'slot 0 unloaded with its state': [Tap(0), Login(0), Tap(1)],
  // Off its home tab, so a reset lands it there with no webview to rebind.
  'slot 0 unloaded on its second tab': [Tap(0), OpenTab(0, tab: 1), Tap(1)],
};

const _tabAlphabet = <SiteAction>[
  OpenTab(0, tab: 1),
  NewTab(0),
  CloseTab(0, tab: 0),
  ReopenTab(0),
  DuplicateTab(0),
  HomeLand(0),
  Tap(0),
  Tap(1),
  GoHome(),
  Pressure(),
];

/// A renderer dying under site 1's webview (BUG-002), against the flows
/// that read that webview as they wait: a tab switch's capture, a
/// duplicate's read, an activation's quiesce and resume. Site 1 on screen,
/// or on its second tab loaded behind. It runs in the delete world, which
/// builds the webviews a renderer dies under; its alphabet deletes nothing.
const _rendererSetups = <String, List<SiteAction>>{
  'site 1 on screen': [Tap(0)],
  'site 1 on its second tab, behind': [Tap(0), OpenTab(0, tab: 1), Tap(2)],
};

const _rendererAlphabet = <SiteAction>[
  RendererGone(0),
  OpenTab(0, tab: 1),
  DuplicateTab(0),
  Tap(0),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _rendererLength = 2;

/// The page going away (`PageGone`) under a tab flow in flight: a switch's
/// capture or its read of the target's back stack, a close's, a duplicate's
/// read or write. Site 1 on screen, or on its second tab loaded behind.
const _pageGoneSetups = <String, List<SiteAction>>{
  'site 1 on screen': _oneSignedIn,
  'site 1 on its second tab, behind': [Tap(0), OpenTab(0, tab: 1), Tap(2)],
};

const _pageGoneAlphabet = <SiteAction>[
  PageGone(),
  OpenTab(0, tab: 1),
  CloseTab(0, tab: 0),
  DuplicateTab(0),
  NewTab(0),
  Tap(0),
];

const _pageGoneLength = 2;

/// Webspaces (WEBSPACE-013): `All`, then one of the two sites on a base
/// domain and one of the site apart, chosen on the list, from the list with
/// one site signed in, or with a second loaded behind it.
const _spaces = [
  [0, 1],
  [2],
];

const _spaceSetups = <String, List<SiteAction>>{
  'home, one site signed in': [..._oneSignedIn, GoHome()],
  'home, slot 2 signed in behind': [..._slot2Behind, GoHome()],
};

const _spaceAlphabet = <SiteAction>[
  Tap(0),
  Tap(2),
  SwitchWebspace(0),
  SwitchWebspace(1),
  SwitchWebspace(2),
  GoHome(),
  Pressure(),
];

/// Scripts whose platform fails at something from their setup on, so each
/// step the model takes only where its world lets it fail is taken too:
/// the proxy rule a nested open or a wake's check moves (PROXY-008), and
/// the network a webspace switch asks after (WEBSPACE-013).
final _failing =
    <
      String,
      ({
        ActivationWorld Function() world,
        List<SiteAction> setup,
        List<SiteAction> script,
      })
    >{
      'a nested open whose proxy the platform refuses goes no further '
          '(PROXY-008)': (
        world: () => ActivationWorld(
          _launches['mixed, containers, from launch']!.page,
          launch: _launches['mixed, containers, from launch']!.launch,
          proxies: _proxied['mismatched proxies'],
          nestedOpens: true,
        ),
        setup: const [Fails(Fault.proxy)],
        script: const [OpenNested(2)],
      ),
      'a wake whose route the platform refuses opens no check there '
          '(PROXY-008)': (
        world: () => ActivationWorld(
          _launches['mixed, containers, from launch']!.page,
          launch: _launches['mixed, containers, from launch']!.launch,
          proxies: _proxied['mismatched proxies'],
          wakes: true,
        ),
        setup: const [Fails(Fault.proxy)],
        script: const [Background(), Wake()],
      ),
      'a wake whose check the platform will not dispose goes on to the rest '
          '(NOTIF-021)': (
        world: () => ActivationWorld(
          _launches['mixed, containers, from launch']!.page,
          launch: _launches['mixed, containers, from launch']!.launch,
          wakes: true,
        ),
        setup: const [Fails(Fault.headlessClose)],
        script: const [Background(), Wake()],
      ),
      'an archive that outgrew its slot refuses its close before anything '
          'moves (ARCH-003)': (
        world: () => ActivationWorld(_mixedContainers, archived: true),
        setup: const [Tap(2), ArchiveSite(2), Tap(0), Fails(Fault.archiveFull)],
        script: const [CloseArchive(), Tap(1)],
      ),
      'a download no mirror answers changes no list and lets the next have '
          'its turn (DNS-022)': (
        world: () => ActivationWorld(_mixedContainers, dns: _dnsSites),
        setup: const [Tap(0), Fails(Fault.dnsFetch)],
        script: const [DnsDownload(0), DnsAddLevel(1)],
      ),
      'a webspace switch offline unloads nothing (WEBSPACE-013)': (
        world: () => ActivationWorld(_mixed, spaces: _spaces),
        setup: [
          ..._spaceSetups['home, slot 2 signed in behind']!,
          const Fails(Fault.network),
        ],
        script: const [SwitchWebspace(1)],
      ),
    };

/// A switch race, at two preemptions: a switch that leaves the
/// site an activation is opening, and one a tap lands on while it unloads.
const _spaceRegressions = <String, List<SiteAction>>{
  'a switch unloads the site a tap is opening (WEBSPACE-013)': [
    Tap(2),
    SwitchWebspace(1),
  ],
  'a tap opens a site a switch is unloading (WEBSPACE-013)': [
    SwitchWebspace(1),
    Tap(2),
  ],
};

/// An archive holding the site apart (ARCH-007, ARCH-014): moved in and
/// never opened, or open and loaded behind the site on screen.
const _archiveSetups = <String, List<SiteAction>>{
  'site 3 archived, never loaded': [ArchiveSite(2), Tap(0)],
  'site 3 archived, loaded behind': [Tap(2), ArchiveSite(2), Tap(0)],
};

const _archiveAlphabet = <SiteAction>[
  CloseArchive(),
  Tap(0),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _archiveLength = 2;

/// The archive closed and opened again: its sites leave the list and join
/// it again as the open lands (`Joining`, ARCH-016), against taps and
/// pressure.
const _reopenAlphabet = <SiteAction>[
  CloseArchive(),
  OpenArchive(),
  Tap(0),
  Tap(2),
  Pressure(),
];

const _reopenLength = 2;

/// A reopen the schedules reach only past their length: closed, opened, and
/// the reopened site tapped as it lands.
const _reopenRegressions = <String, List<SiteAction>>{
  'an archive opened again lists its site for a tap (ARCH-016)': [
    CloseArchive(),
    OpenArchive(),
    Tap(2),
  ],
};

/// A close race, at two preemptions: a frame landing while the
/// close waits on its storage, which built the site it had let go again on
/// the container it was about to delete.
const _archiveRegressions = <String, List<SiteAction>>{
  'a frame during a close builds the site it let go (ARCH-014)': [
    CloseArchive(),
    Tap(0),
  ],
  'a tap opens an archived site the close is taking off the list (ARCH-014)':
      [CloseArchive(), Tap(2)],
};

/// A delete of site 1 (BUG-038): the site on screen, or loaded behind it.
const _deleteSetups = <String, List<SiteAction>>{
  'site 1 on screen': [Tap(0)],
  'site 1 loaded behind': [Tap(0), Tap(2)],
};

const _deleteAlphabet = <SiteAction>[
  Delete(),
  Tap(0),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _deleteLength = 2;

/// Site 3 joining the list beside the flows on it: a tap of site 3 finds
/// it only once it has joined, and an activation in flight as it joins
/// goes on (`Join`).
const _joinSetups = <String, List<SiteAction>>{
  'site 1 on screen': [Tap(0)],
};

const _joinAlphabet = <SiteAction>[
  JoinSite(),
  Tap(1),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _joinLength = 2;

/// A delete of site 1 against its tabs' flows, which write the tabs'
/// variables the delete drops: from site 1 on screen, or on its second tab
/// loaded behind.
const _tabDeleteSetups = <String, List<SiteAction>>{
  'site 1 on screen': [Tap(0)],
  'site 1 on its second tab, behind': [Tap(0), OpenTab(0, tab: 1), Tap(2)],
};

const _tabDeleteAlphabet = <SiteAction>[
  Delete(),
  OpenTab(0, tab: 1),
  NewTab(0),
  CloseTab(0, tab: 0),
  DuplicateTab(0),
  Tap(0),
];

/// An import beside the flows on the sites it carries and keeps: it carries
/// site 1 again and brings site 3, which starts off the list, and site 2
/// stays (BACKUP-003, BACKUP-017). On the shared jar it saves the share of
/// each loaded site before it empties the jar (ISO-015).
const _importSetups = <String, List<SiteAction>>{
  'site 1 signed in on screen': _signedInOnScreen,
  'site 2 signed in behind site 1': [Tap(1), Login(1), Tap(0)],
  // Site 2 is the one a backup leaves out: the import keeps it listed, so
  // its session must be saved before the jar empties.
  'site 2, which the backup leaves out, signed in on screen': [
    Tap(1),
    Login(1),
  ],
};

const _importAlphabet = <SiteAction>[
  ImportBackup(),
  Tap(0),
  Tap(1),
  GoHome(),
  Pressure(),
];

const _importLength = 2;

/// The races an import's old path lost, at two preemptions: it emptied the
/// jar without saving the session of a site it carried again, and the
/// clear it asked for after landing could empty a jar a tap's restore had
/// just refilled (ISO-015). Then the jar's turn with two carried sites
/// loaded, and a jar that refuses the import's read or its empty: what it
/// could not save stays unsaved, and it lands all the same (ISO-014).
const _importRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
  "an import keeps a carried site's session (ISO-015)": (
    setup: _signedInOnScreen,
    script: [ImportBackup()],
  ),
  'a tap after an import keeps the session its restore set back (ISO-015)': (
    setup: _signedInOnScreen,
    script: [ImportBackup(), Tap(0)],
  ),
  'an import saves the share of every loaded site it carries (ISO-015)': (
    setup: [Tap(0), Login(0), JoinSite(), Tap(2), Login(2)],
    script: [ImportBackup()],
  ),
  'an import whose read the jar refuses empties it and lands (ISO-014)': (
    setup: [..._signedInOnScreen, Fails(Fault.jarRead)],
    script: [ImportBackup()],
  ),
  'an import whose empty the jar refuses lands (ISO-014)': (
    setup: [..._signedInOnScreen, Fails(Fault.jarClear)],
    script: [ImportBackup()],
  ),
};

const _signedInOnScreen = <SiteAction>[Tap(0), Login(0)];

/// The race the delete's old order lost, at two preemptions: it
/// deleted the container before the commit took the site off the list, so
/// a tap landing meanwhile built the site again on it.
const _deleteRegressions = <String, List<SiteAction>>{
  'a tap on a site being deleted lands before its container goes (CONT-010)':
      [Delete(), Tap(0)],
};

/// Site 1 on its link tab (LIR-034), on screen or loaded behind, under one
/// process-wide proxy: the tab runs as site 1, on site 1's route, until a
/// reroute runs it as site 3, on another (LIR-024); or already as site 3,
/// with site 3 loaded behind.
const _rerouteSetups = <String, List<SiteAction>>{
  'site 1 on its link tab': [Tap(0), OpenTab(0, tab: 1)],
  'site 1 on its link tab, behind': [Tap(0), OpenTab(0, tab: 1), Tap(1)],
  'site 1 on its link tab as site 3, site 3 behind': [
    Tap(0),
    OpenTab(0, tab: 1),
    Reroute(),
    Tap(2),
    Tap(0),
  ],
};

/// The reroute's alphabet with the tab run as site 3 and back as site 1
/// in place of the reroute (LIR-027).
const _runAsAlphabet = <SiteAction>[
  RunAs(),
  RunAs(host: 1),
  OwnerRun(0),
  OpenTab(0, tab: 0),
  OpenTab(0, tab: 1),
  Tap(0),
  Tap(1),
  Tap(2),
  GoHome(),
  Pressure(),
];

/// The reroute's setups and one whose link tab has a parked child running
/// as site 3, so a move takes a subtree (LIR-025).
const _moveSetups = <String, List<SiteAction>>{
  ..._rerouteSetups,
  'site 1 on its link tab, a child as site 3 under it': [
    Tap(0),
    OpenTab(0, tab: 1),
    ParkChild(0, host: 2),
  ],
};

/// The reroute's alphabet with the link tab moved to site 3 or site 2 in
/// place of the reroute (LIR-025).
const _moveAlphabet = <SiteAction>[
  MoveToSite(),
  MoveToSite(into: 2),
  OpenTab(0, tab: 0),
  OpenTab(0, tab: 1),
  OpenTab(2, tab: 0),
  OpenTab(2, tab: 1),
  Tap(0),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _rerouteAlphabet = <SiteAction>[
  Reroute(),
  OwnerRun(0),
  OpenTab(0, tab: 0),
  OpenTab(0, tab: 1),
  Tap(0),
  Tap(1),
  Tap(2),
  GoHome(),
  Pressure(),
];

const _rerouteLength = 2;

/// A reroute that moves site 1's link tab to site 3 and back, against the
/// lists moving under the views it lets go of and builds again (DNS-022).
const _dnsRerouteAlphabet = <SiteAction>[
  Reroute(),
  OwnerRun(0),
  DnsDownload(0),
  DnsAddLevel(1),
  Tap(1),
];

/// Site 1 with its link tab, on screen or loaded behind, under one
/// process-wide proxy, where a child tab joins its tree (TAB-006): one
/// running as site 2, or a link tab into site 3's domain, switched to or
/// parked (LIR-032, LIR-034).
const _childSetups = <String, List<SiteAction>>{
  'site 1 on screen': [Tap(0)],
  'site 1 behind': [Tap(0), Tap(1)],
};

const _childAlphabet = <SiteAction>[
  ChildTab(0, host: 1),
  ChildTab(0, host: 2, follows: true),
  ParkChild(0, host: 2, follows: true),
  Reroute(),
  OpenTab(0, tab: 1),
  Tap(0),
  Tap(1),
];

const _childLength = 2;

/// Link tabs whose opener is not their owner (LIR-034), in the child world:
/// one a page site 1's slot showed as site 2 opened, moved by site 2's
/// switch; and site 1's switch moving its own link tab and one it opened
/// in site 2's tree, one site's tabs a time.
const _openerRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
      "a hosted page's link tab follows the host's switch": (
        setup: [Tap(0), ChildTab(0, host: 1), ChildTab(0, host: 2, follows: true)],
        script: [Reroute(site: 2), Tap(1)],
      ),
      "one switch moves its link tabs in two sites' trees": (
        setup: [Tap(1), ChildTab(1, host: 0), ChildTab(1, host: 2, follows: true)],
        script: [Reroute(), Tap(0)],
      ),
    };

/// A tab race the code once lost, at two preemptions.
/// Tab 0 kept warm by a switch to tab 1, then shown again by the switch
/// back.
const _warmSwitchBack = (
  setup: <SiteAction>[Tap(0)],
  script: <SiteAction>[OpenTab(0, tab: 1), OpenTab(0, tab: 0)],
);

const _tabRegressions =
    <String, ({List<SiteAction> setup, List<SiteAction> script})>{
      // The switch to tab 1 keeps tab 0 warm, and the switch back shows
      // that view, never a rebuild (TAB-023).
      'a switch back to a warm tab shows the view it kept': _warmSwitchBack,
      'an activation restores the state of a tab closed meanwhile': (
        setup: [Tap(0), Login(0), Tap(1)],
        script: [Tap(0), CloseTab(0, tab: 0)],
      ),
      'going home captures under the tab a switch moves to': (
        setup: _oneSignedIn,
        script: [OpenTab(0, tab: 1), GoHome()],
      ),
      // BUG-036 attempt 6: the leaving capture's save lands between the
      // close's removal and its list write.
      'a close leaves no file for a capture of its tab to keep': (
        setup: [Tap(0), OpenTab(0, tab: 1)],
        script: [CloseTab(0, tab: 1), Tap(1)],
      ),
      // TAB-008: the sheet stays up, so a second close can land while the
      // first holds the gate, its commit included; it waits, never dropped.
      'a close from the Tabs sheet waits out the one before it': (
        setup: [Tap(0)],
        script: [
          CloseTab(0, tab: 1, fromSheet: true),
          CloseTab(0, tab: 0, fromSheet: true),
        ],
      ),
    };

/// A subtree close from the Tabs sheet (TAB-008) while the child it takes
/// is the tab on screen, the child opened in the setup: the close must land
/// on the tab it leaves, a live slot rebinding to it.
const _subtreeSetup = <SiteAction>[Tap(0), ChildTab(0)];
const _subtreeScript = <SiteAction>[
  CloseTab(0, tab: 0, fromSheet: true, subtree: true),
  Tap(1),
];

const _alphabet = <SiteAction>[
  Tap(0),
  Tap(1),
  Tap(2),
  GoHome(),
  Pressure(),
  Move(0, to: 2),
  Move(2, to: 0),
];

/// Every script of exactly [length] actions over [alphabet].
List<List<SiteAction>> _scripts(
  int length, {
  List<SiteAction> alphabet = _alphabet,
}) => length == 0
    ? const [[]]
    : [
        for (final head in _scripts(length - 1, alphabet: alphabet))
          for (final action in alphabet) [...head, action],
      ];

int _env(String name, {required int fallback}) =>
    int.tryParse(Platform.environment[name] ?? '') ?? fallback;

int get _length => _env('SCHEDULE_LENGTH', fallback: 3);

/// Whether the search prunes by the steps' footprints (`tableCommutes`).
bool get _reduced => Platform.environment['SCHEDULE_REDUCTION'] != 'off';

int get _preemptions =>
    _env('SCHEDULE_PREEMPTIONS', fallback: _reduced ? 2 : 1);

/// The bounds the named regressions were found at: a preemption, and two,
/// past the one the search ran at then.
const _onePast = 2;
const _twoPast = 3;

/// The schedules every search in this file ran to their end, and those it
/// stopped with every option left asleep.
var _ran = 0;
var _stopped = 0;

Future<void> _expectEvery({
  required ScheduledWorld<SiteAction> Function() world,
  required List<SiteAction> setup,
  required List<SiteAction> script,
  required int preemptions,
}) async {
  final search = await expectEveryScheduleHolds(
    world: world,
    setup: setup,
    script: script,
    preemptions: preemptions,
    commutes: _reduced ? tableCommutes : null,
  );
  _ran += search.runs;
  _stopped += search.stopped;
}

/// A launch's alphabet is larger, so its scripts are a step shorter.
int get _launchLength => _env('SCHEDULE_LAUNCH_LENGTH', fallback: 2);

/// A tab script's alphabet is larger too.
int get _tabLength => _env('SCHEDULE_TAB_LENGTH', fallback: 2);

/// A wake needs the app off screen first, so its scripts run one longer.
int get _wakeLength => _env('SCHEDULE_WAKE_LENGTH', fallback: 3);

int get _dnsLength => _env('SCHEDULE_DNS_LENGTH', fallback: 3);

int get _spaceLength => _env('SCHEDULE_SPACE_LENGTH', fallback: 2);

/// `SCHEDULE_SHARD=i/n` divides the largest sweeps by script, so one heavy
/// world cannot leave the other cores idle. Other tests run every nth from
/// the ith, keeping each regression and reduction comparison whole.
/// Unset, this process runs every script and test.
final _shard = switch (Platform.environment['SCHEDULE_SHARD']?.split('/')) {
  [final i, final n] => (at: int.parse(i), of: int.parse(n)),
  _ => (at: 0, of: 1),
};
var _declared = 0;

Iterable<List<SiteAction>> _shardedScripts(int length) =>
    shardItems(_scripts(length), index: _shard.at, count: _shard.of);

/// A schedule test, untimed: an exhaustive run takes as long as its bound.
void _scheduleTest(
  String name, {
  required Future<void> Function() body,
  bool splitScripts = false,
}) {
  final assigned = _declared++ % _shard.of == _shard.at;
  if (!splitScripts && !assigned) return;
  // Flutter captures a stack for every async callback. Keep native error
  // stacks during exhaustive searches; opt into extra chains for debugging.
  test(
    name,
    () => Chain.disable(
      body,
      when: Platform.environment['SCHEDULE_STACK_CHAINS'] != '1',
    ),
    timeout: Timeout.none,
  );
}

/// A world with its setup and inputs, and the length of script whose every
/// schedule within two preemptions runs in seconds.
typedef _Sample = ({
  ActivationWorld Function() world,
  List<SiteAction> setup,
  List<SiteAction> alphabet,
  int length,
});

/// One world of each kind: where the reduced search is held to the full
/// one, and where formal/levels.py reads what the full search reaches.
final _samples = <String, _Sample>{
      'one base domain, shared jar, one site signed in': (
        world: () => ActivationWorld(_oneDomain),
        setup: _oneSignedIn,
        alphabet: _alphabet,
        length: 2,
      ),
      'mixed, containers, small caps': (
        world: () => ActivationWorld(
          _mixedContainers,
          caps: (loaded: 2, resident: 1),
        ),
        setup: _slot2Behind,
        alphabet: _alphabet,
        length: 2,
      ),
      'tabs, mixed, shared jar, slot 0 unloaded with its state': (
        world: () => ActivationWorld(_mixed, tabbed: true),
        setup: _tabSetups['slot 0 unloaded with its state']!,
        alphabet: _tabAlphabet,
        length: 2,
      ),
      'mixed, shared jar, from launch, mismatched proxies, nested opens': (
        world: () => ActivationWorld(
          _mixed,
          launch: _launches['mixed, shared jar, from launch']!.launch,
          proxies: _proxied['mismatched proxies'],
          nestedOpens: true,
        ),
        setup: const [],
        alphabet: _nestedAlphabet,
        length: 2,
      ),
      'mixed, containers, nested opens and background wakes': (
        world: () => ActivationWorld(
          _mixedContainers,
          proxies: _proxied['mismatched proxies'],
          nestedOpens: true,
          wakes: true,
        ),
        setup: const [Tap(0)],
        alphabet: _nestedWakeAlphabet,
        length: 3,
      ),
      'webspaces, shared jar, home, slot 2 signed in behind': (
        world: () => ActivationWorld(_mixed, spaces: _spaces),
        setup: _spaceSetups['home, slot 2 signed in behind']!,
        alphabet: _spaceAlphabet,
        length: 2,
      ),
      'delete, containers, site 1 loaded behind': (
        world: () => ActivationWorld(_mixedContainers, deletes: true),
        setup: _deleteSetups['site 1 loaded behind']!,
        alphabet: _deleteAlphabet,
        length: 2,
      ),
    };

/// What the full search reaches from [sample] over all its scripts: the end
/// states and every state a schedule passes through. Neither depends on the
/// reduction, which only prunes schedules ending where a kept one does, so
/// formal/levels.py floors both; [runs] is how many schedules it took.
Future<({Set<String> ends, Set<String> visited, int runs})> _reach(
  _Sample sample,
) async {
  final ends = <String>{};
  final visited = <String>{};
  var runs = 0;
  for (var n = 1; n <= sample.length; n++) {
    for (final script in _scripts(n, alphabet: sample.alphabet)) {
      final all = await exploreSchedules(
        world: sample.world,
        setup: sample.setup,
        script: script,
        preemptions: 2,
        commutes: null,
        toTheEnd: true,
        visits: true,
      );
      ends.addAll(all.ends);
      visited.addAll(all.visited);
      runs += all.runs;
    }
  }
  return (ends: ends, visited: visited, runs: runs);
}

void main() {
  setUpAll(
    () => TorService.overrideEngine(
      TorEngine(
        runtime: FakeTorRuntime(isAvailable: false),
        sessionSecret: 'walk',
      ),
    ),
  );
  tearDownAll(StepTraces.instance.writeIfAsked);
  tearDownAll(expectReadsInFootprints);
  tearDownAll(() {
    if ((Platform.environment['SCHEDULE_STATS'] ?? '').isEmpty) return;
    // ignore: avoid_print
    print(
      'Schedules: $_ran run to their end, $_stopped stopped asleep, at '
      '$_preemptions preemptions${_reduced ? ', reduced' : ''}',
    );
  });

  for (final MapEntry(key: pageName, value: page) in _pages.entries) {
    for (final MapEntry(key: setupName, value: setup) in _setups.entries) {
      _scheduleTest('$pageName, $setupName: every schedule holds',
          splitScripts: true,
          body: () async {
        for (var length = 1; length <= _length; length++) {
          for (final script in _shardedScripts(length)) {
            await _expectEvery(
              world: () => ActivationWorld(page),
              setup: setup,
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: name, value: (:page, :launch))
      in _launches.entries) {
    _scheduleTest('$name: every schedule holds', body: () async {
      for (var length = 1; length <= _launchLength; length++) {
        for (final script in _scripts(length, alphabet: _launchAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(page, launch: launch),
            setup: const [],
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: name, value: (:page, :launch))
      in _launches.entries) {
    for (final MapEntry(key: proxyName, value: proxies) in _proxied.entries) {
      _scheduleTest('$name, $proxyName: every schedule holds', body: () async {
        for (var length = 1; length <= _launchLength; length++) {
          for (final script in _scripts(length, alphabet: _launchAlphabet)) {
            await _expectEvery(
              world: () =>
                  ActivationWorld(page, launch: launch, proxies: proxies),
              setup: const [],
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: name, value: (:page, :launch))
      in _launches.entries) {
    for (final proxyName in ['mismatched proxies', 'two Tor exits']) {
      _scheduleTest('$name, $proxyName, nested opens: every schedule holds',
          body: () async {
        for (var length = 1; length <= _launchLength; length++) {
          for (final script in _scripts(length, alphabet: _nestedAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(
                page,
                launch: launch,
                proxies: _proxied[proxyName],
                nestedOpens: true,
              ),
              setup: const [],
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: name, value: (:page, :launch))
      in _launches.entries) {
    for (final proxyName in ['mismatched proxies', 'two Tor exits']) {
      _scheduleTest('$name, $proxyName, background wakes: every schedule holds',
          body: () async {
        for (var length = 1; length <= _wakeLength; length++) {
          for (final script in _scripts(length, alphabet: _wakeAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(
                page,
                launch: launch,
                proxies: _proxied[proxyName],
                wakes: true,
              ),
              setup: const [],
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: setupName, value: setup) in {
    'one site on screen': const [Tap(0)],
    'two sites loaded': const [Tap(1), Tap(0)],
  }.entries) {
    _scheduleTest('mixed, containers, mismatched proxies, $setupName, nested opens '
        'and background wakes: every schedule holds', body: () async {
      for (var length = 1; length <= _wakeLength; length++) {
        for (final script in _scripts(length, alphabet: _nestedWakeAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(
              _mixedContainers,
              proxies: _proxied['mismatched proxies'],
              nestedOpens: true,
              wakes: true,
            ),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: pageName, value: page) in {
    'mixed, shared jar': _mixed,
    'mixed, containers': _mixedContainers,
  }.entries) {
    for (final MapEntry(key: setupName, value: setup) in {
      'one site signed in': _oneSignedIn,
      'slot 2 signed in behind': _slot2Behind,
    }.entries) {
      _scheduleTest(
          '$pageName, $setupName, DNS downloads: every schedule holds',
          body: () async {
        for (var length = 1; length <= _dnsLength; length++) {
          for (final script in _scripts(length, alphabet: _dnsAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(page, dns: _dnsSites),
              setup: setup,
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  _scheduleTest('mixed, containers, one site signed in, a DNS prune and an '
      'import: every schedule holds', body: () async {
    for (var length = 1; length <= _dnsLength; length++) {
      for (final script in _scripts(length, alphabet: _dnsTrimAlphabet)) {
        await _expectEvery(
          world: () => ActivationWorld(_mixedContainers, dns: _dnsSites),
          setup: _oneSignedIn,
          script: script,
          preemptions: _preemptions,
        );
      }
    }
  });

  _scheduleTest('reroute and owner-run (LIR-018, DNS-022), containers, a DNS '
      'download landing beside a rehost: every schedule holds', body: () async {
    for (var length = 1; length <= _rerouteLength; length++) {
      for (final script in _scripts(length, alphabet: _dnsRerouteAlphabet)) {
        await _expectEvery(
          world: () => ActivationWorld(
            _mixedContainers,
            proxies: _proxied['mismatched proxies'],
            rehosts: true,
            dns: _dnsSites,
          ),
          setup: _rerouteSetups['site 1 on its link tab']!,
          script: script,
          preemptions: _preemptions,
        );
      }
    }
  });

  _scheduleTest("mixed, containers, a DNS download landing beside a wake's "
      'checks: every schedule holds', body: () async {
    for (var length = 1; length <= _dnsLength; length++) {
      for (final script in _scripts(length, alphabet: _dnsWakeAlphabet)) {
        await _expectEvery(
          world: () =>
              ActivationWorld(_mixedContainers, dns: _dnsSites, wakes: true),
          setup: const [],
          script: script,
          preemptions: _preemptions,
        );
      }
    }
  });

  group('wake regressions', () {
    final (:page, :launch) = _launches['mixed, containers, from launch']!;
    for (final MapEntry(key: name, value: script) in _wakeRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            page,
            launch: launch,
            proxies: _proxied['mismatched proxies'],
            wakes: true,
          ),
          setup: const [],
          script: script,
          preemptions: _twoPast,
        );
      });
    }
  });

  group('unload regressions', () {
    final (:page, :launch) = _launches['mixed, containers, from launch']!;
    for (final MapEntry(key: name, value: (:setup, :script))
        in _unloadRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            page,
            launch: launch,
            proxies: _proxied['mismatched proxies'],
          ),
          setup: setup,
          script: script,
          preemptions: _twoPast,
        );
      });
    }
  });

  group('clear regressions', () {
    for (final MapEntry(key: name, value: (:setup, :script))
        in _clearRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () =>
              ActivationWorld(_mixed, caps: (loaded: 2, resident: 0)),
          setup: setup,
          script: script,
          preemptions: _twoPast,
        );
      });
    }
  });

  group('nested regressions', () {
    final (:page, :launch) = _launches['mixed, containers, from launch']!;
    for (final MapEntry(key: name, value: script)
        in _nestedRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            page,
            launch: launch,
            proxies: _proxied['mismatched proxies'],
            nestedOpens: true,
          ),
          setup: const [],
          script: script,
          preemptions: _twoPast,
        );
      });
    }
  });

  // Caps three sites reach: two loaded, one of them resident.
  for (final MapEntry(key: name, value: page) in _pages.entries) {
    _scheduleTest('$name, small caps: every schedule holds', splitScripts: true,
        body: () async {
      for (var length = 1; length <= _length; length++) {
        for (final script in _shardedScripts(length)) {
          await _expectEvery(
            world: () =>
                ActivationWorld(page, caps: (loaded: 2, resident: 1)),
            setup: _slot2Behind,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: pageName, value: page) in _tabPages.entries) {
    for (final MapEntry(key: setupName, value: setup) in _tabSetups.entries) {
      _scheduleTest('tabs, $pageName, $setupName: every schedule holds',
          body: () async {
        for (var length = 1; length <= _tabLength; length++) {
          for (final script in _scripts(length, alphabet: _tabAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(page, tabbed: true),
              setup: setup,
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: setupName, value: setup)
      in _pageGoneSetups.entries) {
    _scheduleTest(
        'the page gone under a tab flow, shared jar, $setupName: every '
        'schedule holds', body: () async {
      for (var length = 1; length <= _pageGoneLength; length++) {
        for (final script in _scripts(length, alphabet: _pageGoneAlphabet)) {
          await _expectEvery(
            world: () =>
                ActivationWorld(_mixed, tabbed: true, pageLeaves: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _rendererSetups.entries) {
    _scheduleTest(
        'a renderer gone (BUG-002), containers, $setupName: every schedule '
        'holds', body: () async {
      for (var length = 1; length <= _rendererLength; length++) {
        for (final script in _scripts(length, alphabet: _rendererAlphabet)) {
          await _expectEvery(
            world: () =>
                ActivationWorld(_mixedContainers, deletes: true, tabbed: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final page in [_mixed, _mixedContainers]) {
    for (final MapEntry(key: setupName, value: setup) in _spaceSetups.entries) {
      _scheduleTest(
          'webspaces, ${page.containers ? 'containers' : 'shared jar'}, '
          '$setupName: every schedule holds', body: () async {
        for (var length = 1; length <= _spaceLength; length++) {
          for (final script in _scripts(length, alphabet: _spaceAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(page, spaces: _spaces),
              setup: setup,
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  for (final MapEntry(key: setupName, value: setup)
      in _archiveSetups.entries) {
    _scheduleTest('archive, containers, $setupName: every schedule holds',
        body: () async {
      for (var length = 1; length <= _archiveLength; length++) {
        for (final script in _scripts(length, alphabet: _archiveAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(_mixedContainers, archived: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _archiveSetups.entries) {
    _scheduleTest('archive reopened, containers, $setupName: every schedule '
        'holds', body: () async {
      for (var length = 1; length <= _reopenLength; length++) {
        for (final script in _scripts(length, alphabet: _reopenAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(
              _mixedContainers,
              archived: true,
              reopens: true,
            ),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _deleteSetups.entries) {
    _scheduleTest('delete, containers, $setupName: every schedule holds',
        body: () async {
      for (var length = 1; length <= _deleteLength; length++) {
        for (final script in _scripts(length, alphabet: _deleteAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(_mixedContainers, deletes: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  // An import keeps the listed sites the backup does not carry
  // (BACKUP-017).
  for (final cookies in ['shared jar', 'containers']) {
    for (final MapEntry(key: setupName, value: setup)
        in _importSetups.entries) {
      _scheduleTest('an import, $cookies, $setupName: every schedule holds',
          body: () async {
        for (var length = 1; length <= _importLength; length++) {
          for (final script in _scripts(length, alphabet: _importAlphabet)) {
            await _expectEvery(
              world: () => ActivationWorld(
                cookies == 'containers' ? _mixedContainers : _mixed,
                joins: true,
                imports: true,
              ),
              setup: setup,
              script: script,
              preemptions: _preemptions,
            );
          }
        }
      });
    }
  }

  // A delete in flight as an import carries its site again: the delete
  // names the site by id, so it removes the one listed under it and only
  // that site's container (CONT-012).
  _scheduleTest('a delete beside an import, containers: every schedule '
      'holds', body: () async {
    for (final script in const [
      <SiteAction>[Delete(), ImportBackup()],
      <SiteAction>[ImportBackup(), Delete()],
    ]) {
      await _expectEvery(
        world: () => ActivationWorld(
          _mixedContainers,
          deletes: true,
          joins: true,
          imports: true,
        ),
        setup: const [Tap(0)],
        script: script,
        preemptions: _preemptions,
      );
    }
  });

  for (final MapEntry(key: setupName, value: setup) in _joinSetups.entries) {
    _scheduleTest('a site joining, shared jar, $setupName: every schedule '
        'holds', body: () async {
      for (var length = 1; length <= _joinLength; length++) {
        for (final script in _scripts(length, alphabet: _joinAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(_mixed, joins: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _tabDeleteSetups.entries) {
    _scheduleTest('tabs and a delete, containers, $setupName: every schedule '
        'holds', body: () async {
      for (var length = 1; length <= _deleteLength; length++) {
        for (final script in _scripts(length, alphabet: _tabDeleteAlphabet)) {
          await _expectEvery(
            world: () =>
                ActivationWorld(_mixedContainers, deletes: true, tabbed: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _rerouteSetups.entries) {
    _scheduleTest(
        'reroute and owner-run (LIR-018, LIR-024), containers, $setupName: '
        'every schedule holds',
        body: () async {
      for (var length = 1; length <= _rerouteLength; length++) {
        for (final script in _scripts(length, alphabet: _rerouteAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(
              _mixedContainers,
              proxies: _proxied['mismatched proxies'],
              rehosts: true,
            ),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  // With no site contending for a process-wide route, a reroute moves no
  // rule, so it rebinds the slot in place (LIR-024).
  _scheduleTest(
      'reroute with no proxies (LIR-024), containers, site 1 on its link '
      'tab: every schedule holds',
      body: () async {
    for (var length = 1; length <= _rerouteLength; length++) {
      for (final script in _scripts(length, alphabet: _rerouteAlphabet)) {
        await _expectEvery(
          world: () => ActivationWorld(_mixedContainers, rehosts: true),
          setup: _rerouteSetups['site 1 on its link tab']!,
          script: script,
          preemptions: _preemptions,
        );
      }
    }
  });

  // A run as names the tab's site itself (LIR-027): with no proxies it
  // moves no rule, so it rebinds the slot on screen in place; under one
  // process-wide proxy it unloads the site and opens it again.
  for (final proxied in [null, 'mismatched proxies'])
  for (final MapEntry(key: setupName, value: setup)
      in _rerouteSetups.entries) {
    _scheduleTest(
        'run as (LIR-027), containers, ${proxied ?? 'no proxies'}, '
        '$setupName: every schedule holds',
        body: () async {
      for (var length = 1; length <= _rerouteLength; length++) {
        for (final script in _scripts(length, alphabet: _runAsAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(
              _mixedContainers,
              proxies: switch (proxied) {
                final p? => _proxied[p],
                null => null,
              },
              rehosts: true,
            ),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  // A move closes the link tab's subtree in site 1, re-binding its slot
  // when the tab is on screen, then reopens it in another site (LIR-025).
  for (final MapEntry(key: setupName, value: setup)
      in _moveSetups.entries) {
    _scheduleTest(
        'move to site (LIR-025), containers, $setupName: every schedule holds',
        body: () async {
      for (var length = 1; length <= _rerouteLength; length++) {
        for (final script in _scripts(length, alphabet: _moveAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(_mixedContainers, rehosts: true),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  for (final MapEntry(key: setupName, value: setup)
      in _childSetups.entries) {
    _scheduleTest(
        'child tabs (TAB-006, LIR-032, LIR-034), containers, $setupName: '
        'every schedule holds',
        body: () async {
      for (var length = 1; length <= _childLength; length++) {
        for (final script in _scripts(length, alphabet: _childAlphabet)) {
          await _expectEvery(
            world: () => ActivationWorld(
              _mixedContainers,
              proxies: _proxied['mismatched proxies'],
              rehosts: true,
            ),
            setup: setup,
            script: script,
            preemptions: _preemptions,
          );
        }
      }
    });
  }

  // A wake's headless check on a site an import carries again: the check
  // holds the departed object while the list holds its replacement under
  // the same id, and the runtime's id view reads that id once (CONT-012).
  for (final cookies in ['shared jar', 'containers']) {
    _scheduleTest('a wake checks a site an import carries again, $cookies: '
        'the id view reads it once (CONT-012)', body: () async {
      for (final script in const [
        <SiteAction>[Wake(), ImportBackup()],
        <SiteAction>[ImportBackup(), Wake()],
      ]) {
        await _expectEvery(
          world: () => ActivationWorld(
            cookies == 'containers' ? _mixedContainers : _mixed,
            joins: true,
            imports: true,
            wakes: true,
          ),
          setup: const [Background()],
          script: script,
          preemptions: _preemptions,
        );
      }
    });
  }

  group('import regressions', () {
    for (final MapEntry(key: name, value: (:setup, :script))
        in _importRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixed, joins: true, imports: true),
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
    // Site 2 is incognito, its session only in the jar and in memory: the
    // import empties the jar, sets its share back and keeps it loaded, so
    // it opens again signed in (INC-007, ISO-015).
    _scheduleTest(
      'an import keeps a loaded incognito site signed in (INC-007)',
      body: () async {
        await _expectEvery(
          world: () =>
              ActivationWorld(_secondIncognito, joins: true, imports: true),
          setup: const [Tap(1), Login(1), Tap(0), Login(0)],
          script: const [ImportBackup(), Tap(1)],
          preemptions: _onePast,
        );
      },
    );
    _scheduleTest(
      'an import sets back the share of each loaded incognito site (INC-007)',
      body: () async {
        await _expectEvery(
          world: () =>
              ActivationWorld(_twoIncognito, joins: true, imports: true),
          setup: const [Tap(0), Login(0), Tap(1), Login(1)],
          script: const [ImportBackup()],
          preemptions: _onePast,
        );
      },
    );
    // A jar that refuses the share set back: the session is lost, the
    // import lands all the same (ISO-014).
    _scheduleTest(
      'an import whose set-back the jar refuses lands (ISO-014)',
      body: () async {
        await _expectEvery(
          world: () =>
              ActivationWorld(_secondIncognito, joins: true, imports: true),
          setup: const [
            Tap(1),
            Login(1),
            Tap(0),
            Login(0),
            Fails(Fault.jarWrite),
          ],
          script: const [ImportBackup()],
          preemptions: _onePast,
        );
      },
    );
  });

  group('tab import regressions', () {
    for (final MapEntry(key: name, value: (:setup, :script))
        in _tabImportRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            _mixed,
            tabbed: true,
            joins: true,
            imports: true,
          ),
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  group('delete regressions', () {
    for (final MapEntry(key: name, value: script)
        in _deleteRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixedContainers, deletes: true),
          setup: _deleteSetups['site 1 on screen']!,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  // The frame check holds what a step's code changes to what its table
  // declares; each mistake a table that declares less than its code does.
  // A check counts once it has caught a planted mistake (CLAUDE.md): a
  // switch that lets go of its warm target before the show rebuilds it,
  // which the model's history labels cannot tell from the warm show.
  _scheduleTest('a switch that drops its warm target is caught (TAB-023)',
      body: () async {
    await expectLater(
      expectEveryScheduleHolds(
        world: () => ActivationWorld(_mixed, tabbed: true, dropsWarmTarget: true),
        setup: _warmSwitchBack.setup,
        script: _warmSwitchBack.script,
        preemptions: 0,
        commutes: null,
      ),
      throwsA(
        isA<TestFailure>().having(
          (e) => e.message,
          'message',
          contains('did not show that view (TAB-023)'),
        ),
      ),
    );
  });

  group('planted frame mistakes', () {
    for (final m in FrameMistake.values) {
      final (:setup, :script, :undeclared, :imports) = switch (m) {
        FrameMistake.deleteDropKeepsWebView => (
          setup: _deleteSetups['site 1 on screen']!,
          script: const <SiteAction>[Delete()],
          undeclared: 'built, hist in deleteDropReply',
          imports: false,
        ),
        // A site the import brings back is appended after the listed ones
        // (BACKUP-017).
        FrameMistake.importLandKeepsRows => (
          setup: const <SiteAction>[Tap(0)],
          script: const <SiteAction>[Delete(), ImportBackup()],
          undeclared: 'rows in importLandReply',
          imports: true,
        ),
      };
      _scheduleTest('${m.name} is caught', body: () async {
        await expectLater(
          expectEveryScheduleHolds(
            world: () => ActivationWorld(
              _mixedContainers,
              deletes: true,
              joins: imports,
              imports: imports,
              declared: frameMistake(m),
            ),
            setup: setup,
            script: script,
            preemptions: 0,
            commutes: null,
          ),
          throwsA(
            isA<TestFailure>().having(
              (e) => e.message,
              'message',
              contains(undeclared),
            ),
          ),
        );
      });
    }
  });

  group('archive regressions', () {
    for (final MapEntry(key: name, value: script)
        in _archiveRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixedContainers, archived: true),
          setup: _archiveSetups['site 3 archived, loaded behind']!,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  group('reopen regressions', () {
    for (final MapEntry(key: name, value: script)
        in _reopenRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            _mixedContainers,
            archived: true,
            reopens: true,
          ),
          setup: _archiveSetups['site 3 archived, loaded behind']!,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  group('a platform that fails', () {
    for (final MapEntry(key: name, value: (:world, :setup, :script))
        in _failing.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: world,
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  group('webspace regressions', () {
    for (final MapEntry(key: name, value: script)
        in _spaceRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixed, spaces: _spaces),
          setup: _spaceSetups['home, slot 2 signed in behind']!,
          script: script,
          preemptions: _onePast,
        );
      });
    }
    // Site 2 is incognito, its session only in memory: a switch to a
    // webspace that does not show it keeps it loaded, so it opens again
    // signed in (INC-007).
    _scheduleTest(
      'a switch keeps an incognito site it stops showing (INC-007)',
      body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixedIncognito, spaces: _spaces),
          setup: _spaceSetups['home, slot 2 signed in behind']!,
          script: const [SwitchWebspace(1), Tap(2)],
          preemptions: _onePast,
        );
      },
    );
  });

  group('opener regressions', () {
    for (final MapEntry(key: name, value: (:setup, :script))
        in _openerRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(
            _mixedContainers,
            proxies: _proxied['mismatched proxies'],
            rehosts: true,
          ),
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  group('tab regressions', () {
    for (final MapEntry(key: name, value: (:setup, :script))
        in _tabRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(_mixed, tabbed: true),
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
    for (final (name, world) in [
      ('shared jar', () => ActivationWorld(_mixed, tabbed: true)),
      (
        'containers, webviews built',
        () => ActivationWorld(_mixedContainers, deletes: true, tabbed: true),
      ),
    ]) {
      _scheduleTest(
          'a subtree close that takes the active tab lands on a survivor '
          '(TAB-008), $name', body: () async {
        await _expectEvery(
          world: world,
          setup: _subtreeSetup,
          script: _subtreeScript,
          preemptions: _onePast,
        );
      });
    }
  });

  group('let-go regressions', () {
    // Back on its first tab, site 1's rebuild takes the back stack its
    // switch away saved, and its renderer dies before that build's
    // controller comes: the let-go queues the stack again, and the frame
    // that builds the webview anew shows it (TAB-003). No view stays warm,
    // so the switch back rebuilds rather than shows a kept view (TAB-023).
    _scheduleTest(
        "a let-go before its build's controller came queues the back stack "
        'again for the next build (TAB-003)', body: () async {
      final worlds = <ActivationWorld>[];
      await _expectEvery(
        world: () {
          final w = ActivationWorld(
            _mixedContainers,
            deletes: true,
            tabbed: true,
            lateControllers: true,
            warmLimits: (own: 0, hosted: 0),
          );
          worlds.add(w);
          return w;
        },
        setup: const [Tap(0), OpenTab(0, tab: 1)],
        script: const [OpenTab(0, tab: 0), RendererGone(0)],
        preemptions: _onePast,
      );
      expect(worlds.any((w) => w.stacksReturned > 0), isTrue,
          reason: 'no schedule let go of a webview between its build and '
              'its controller');
    });
  });

  group('launch regressions', () {
    final (:page, :launch) = _launches['mixed, shared jar, from launch']!;
    for (final MapEntry(key: name, value: script)
        in _launchRegressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(page, launch: launch),
          setup: const [],
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  // An open from outside a site whose target the webspace on screen leaves
  // out shows All and saves the choice (WEBSPACE-012); a tap that lands
  // while it saves supersedes the open, which its first ask finds stale.
  _scheduleTest('a nested open whose reveal a tap passes goes stale',
      body: () async {
    for (final (:setup, :script) in const [
      (
        setup: [SwitchWebspace(1), Tap(0), Settle()],
        script: [OpenNested(2), Tap(1)],
      ),
      (
        setup: [SwitchWebspace(2), Tap(2), Settle()],
        script: [OpenNested(0), Tap(1)],
      ),
    ]) {
      await _expectEvery(
        world: () => ActivationWorld(
          _mixedContainers,
          spaces: _spaces,
          nestedOpens: true,
        ),
        setup: setup,
        script: script,
        preemptions: _preemptions,
      );
    }
  });

  // A tap that lands while the activation reads the import's HTML
  // supersedes it, so the read's reply finds it stale and bails.
  _scheduleTest('a file import\'s activation read past by a tap bails',
      body: () async {
    for (final script in const [
      [Tap(1), Tap(0)],
      [Tap(1), Tap(2)],
    ]) {
      await _expectEvery(
        world: () => ActivationWorld(_withImport),
        setup: const [ImportStore()],
        script: script,
        preemptions: _preemptions,
      );
    }
  });

  group('regressions', () {
    for (final MapEntry(key: name, value: (:page, :setup, :script))
        in _regressions.entries) {
      _scheduleTest(name, body: () async {
        await _expectEvery(
          world: () => ActivationWorld(page),
          setup: setup,
          script: script,
          preemptions: _onePast,
        );
      });
    }
  });

  // The pruned search keeps every end state and every failure of the full
  // one: on scripts short enough to run every schedule within two
  // preemptions, both reach the same ones (schedules.dart says why).
  group('the reduced search', () {
    for (final MapEntry(key: name, value: (:world, :setup, :alphabet, :length))
        in _samples.entries) {
      _scheduleTest('$name: reaches every end and failure every schedule does',
          body: () async {
        var every = 0;
        var reduced = 0;
        final ends = <String>{};
        final visited = <String>{};
        for (var n = 1; n <= length; n++) {
          for (final script in _scripts(n, alphabet: alphabet)) {
            Future<ScheduleSearch> search(Commutes? commutes) =>
                exploreSchedules(
                  world: world,
                  setup: setup,
                  script: script,
                  preemptions: 2,
                  commutes: commutes,
                  toTheEnd: true,
                  visits: commutes == null,
                );
            final all = await search(null);
            final pruned = await search(tableCommutes);
            expect(pruned.ends, all.ends, reason: '$script');
            expect(
              pruned.failures.keys.toSet(),
              all.failures.keys.toSet(),
              reason: '$script',
            );
            every += all.runs;
            reduced += pruned.runs + pruned.stopped;
            ends.addAll(all.ends);
            visited.addAll(all.visited);
          }
        }
        expect(reduced, lessThanOrEqualTo(every));
        // formal/levels.py floors the sums of these over the samples.
        // ignore: avoid_print
        print(
          'REACHED $name\tends=${ends.length}\tstates=${visited.length}'
          '\truns=$every',
        );
      });
    }
  });

  // The floor's two plants (CLAUDE.md: a check counts once it has caught a
  // planted mistake). What the full search reaches falls when the code
  // stops taking an input the samples give it, and stays where it is when
  // only the reduction changes, where the replayed steps fall.
  group('what formal/levels.py floors', () {
    final sample = _samples['mixed, containers, small caps']!;
    _scheduleTest('falls when the code drops an input the samples take',
        body: () async {
      final whole = await _reach(sample);
      final dropped = await _reach((
        world: sample.world,
        setup: sample.setup,
        alphabet: [
          for (final a in sample.alphabet)
            if (a is! Pressure) a,
        ],
        length: sample.length,
      ));
      expect(dropped.ends.length, lessThan(whole.ends.length));
      expect(dropped.visited.length, lessThan(whole.visited.length));
    });
    _scheduleTest('stays when only the reduction changes', body: () async {
      var pruned = 0;
      var unpruned = 0;
      for (var n = 1; n <= sample.length; n++) {
        for (final script in _scripts(n, alphabet: sample.alphabet)) {
          Future<ScheduleSearch> search(Commutes? commutes) => exploreSchedules(
            world: sample.world,
            setup: sample.setup,
            script: script,
            preemptions: 2,
            commutes: commutes,
            toTheEnd: true,
          );
          final reduced = await search(tableCommutes);
          final every = await search((_, {required other}) => false);
          expect(reduced.ends, every.ends, reason: '$script');
          pruned += reduced.runs;
          unpruned += every.runs;
        }
      }
      expect(pruned, lessThan(unpruned),
          reason: 'the reduction prunes, so the replayed steps it leaves '
              'move with it');
    });
  });
}
