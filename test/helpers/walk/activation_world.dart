import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/services/webspace_selection_engine.dart';
import 'package:webspace/services/warm_tabs.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/controllers/activation_host.dart';
import 'package:webspace/controllers/archive_controller.dart';
import 'package:webspace/controllers/frame_table.dart';
import 'package:webspace/controllers/let_go_table.dart';
import 'package:webspace/controllers/site_activation_controller.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/shell_store.dart';
import 'package:webspace/controllers/site_route.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/site_deletion.dart';
import 'package:webspace/controllers/site_import.dart';
import 'package:webspace/controllers/site_set_commit.dart';
import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/controllers/tabs_controller.dart';
import 'package:webspace/controllers/webspaces_controller.dart';
import '../../formal_model/models.dart';
import 'page_sign_in.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/archive.dart';
import 'package:webspace/services/archive_crypto.dart';
import 'package:webspace/services/archive_storage.dart';
import 'package:webspace/services/background_wake_engine.dart';
import 'package:webspace/services/container_isolation_engine.dart';
import 'package:webspace/services/container_names.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/cookie_isolation.dart';
import 'package:webspace/controllers/startup_controller.dart';
import 'package:webspace/services/runtime_vars.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/dns_block_service.dart';
import 'package:webspace/services/dns_level_mask_engine.dart';
import 'package:webspace/services/view_blockers.dart';
import 'package:webspace/services/webview_tab_binding.dart';
import 'package:webspace/services/file_import_document.dart';
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/html_import_storage.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/link_intent_dispatch_engine.dart';
import 'package:webspace/services/site_lifecycle_promotion_engine.dart';
import 'package:webspace/services/site_retention_priority.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/nav_capture.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/services/proxy_refused.dart';
import 'package:webspace/services/proxy_password_secure_storage.dart';
import 'package:webspace/services/proxy_conflict_engine.dart';
import 'package:webspace/services/site_unload_engine.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';

import '../fake_outbound.dart';
import '../fake_webview_controller.dart';
import '../mock_container_native.dart';
import '../mock_cookie_manager.dart';
import '../mock_secure_storage.dart';
import '../paced_state_storage.dart';
import 'schedules.dart';
import 'frame_values.dart';
import 'frame_declarations.dart';
import 'model_frame.dart';
import 'page_leaves.dart';
import 'step_traces.dart';
import '../model_fixture.dart';

/// What a walk does to the page: a user's taps, the OS, a page's own writes,
/// and changes to the site list. A slot is taken modulo the site count when
/// the action runs, so every subsequence of a walk is a walk and shrinking
/// needs no repair.
sealed class SiteAction {
  const SiteAction();
}

/// A tap on the site at [slot] (`activate`), left running.
final class Tap extends SiteAction {
  const Tap(this.slot);
  final int slot;
  @override
  String toString() => 'Tap($slot)';
}

/// The site at [slot] loaded off screen (`preload`), as a notification
/// site is at launch, left running.
final class Preload extends SiteAction {
  const Preload(this.slot);
  final int slot;
  @override
  String toString() => 'Preload($slot)';
}

/// A link opens the site at [slot] nested (`openNested`), left running
/// until a reply pops its screen.
final class OpenNested extends SiteAction {
  const OpenNested(this.slot);
  final int slot;
  @override
  String toString() => 'OpenNested($slot)';
}

/// Back to the webspace list (`activate(null)`), left running.
final class GoHome extends SiteAction {
  const GoHome();
  @override
  String toString() => 'GoHome()';
}

/// An OS memory-pressure event, left running.
final class Pressure extends SiteAction {
  const Pressure();
  @override
  String toString() => 'Pressure()';
}

/// A home reset unloads the site at [slot] (`unload(site)`, PAUSE-007). The
/// site on screen keeps its place with its webview let go of, which no step
/// takes, so that script's steps are checked by the world's invariants, not
/// replayed.
final class UnloadSite extends SiteAction {
  const UnloadSite(this.slot);
  final int slot;
  @override
  String toString() => 'UnloadSite($slot)';
}

/// A settings edit unloads the loaded sites its new route contends with
/// (`settle(plan)`, LAZY-007, PROXY-008, TOR-014): those [mask] names by
/// row, never the one on screen, which the plan keeps (`SlotIdentityChanged`).
final class EditRoutes extends SiteAction {
  const EditRoutes(this.mask);
  final int mask;
  @override
  String toString() => 'EditRoutes($mask)';
}

/// The OS wakes the app off screen to check its notification sites
/// (`BackgroundWakeEngine.wake`), left running.
final class Wake extends SiteAction {
  const Wake();
  @override
  String toString() => 'Wake()';
}

/// The app leaves the screen.
final class Background extends SiteAction {
  const Background();
  @override
  String toString() => 'Background()';
}

/// The app comes back to the screen; a wake's checks close at once.
final class Foreground extends SiteAction {
  const Foreground();
  @override
  String toString() => 'Foreground()';
}

/// The user downloads the DNS level at [pick] of the page's as the
/// app-wide one (`DnsBlockService.downloadList`), left running.
final class DnsDownload extends SiteAction {
  const DnsDownload(this.pick);
  final int pick;
  @override
  String toString() => 'DnsDownload($pick)';
}

/// A site's level asks for the list at [pick] of the page's
/// (`downloadLevel`), left running.
final class DnsAddLevel extends SiteAction {
  const DnsAddLevel(this.pick);
  final int pick;
  @override
  String toString() => 'DnsAddLevel($pick)';
}

/// The user turns DNS blocking off (`downloadList(0)`), left running.
final class DnsClear extends SiteAction {
  const DnsClear();
  @override
  String toString() => 'DnsClear()';
}

/// The startup sweep drops the levels no site and not the app ask for
/// (`pruneLevels`), left running.
final class DnsPrune extends SiteAction {
  const DnsPrune();
  @override
  String toString() => 'DnsPrune()';
}

/// A settings import names the DNS level at [pick] of the page's, or off
/// past them (`applyImportedLevel`), left running.
final class DnsImport extends SiteAction {
  const DnsImport(this.pick);
  final int pick;
  @override
  String toString() => 'DnsImport($pick)';
}

/// The webspace at [pick] of the page's (`All` first) is chosen on the list
/// (`WebspacesController.select`), left running; dropped while a site is
/// on screen, where the list is not.
final class SwitchWebspace extends SiteAction {
  const SwitchWebspace(this.pick);
  final int pick;
  @override
  String toString() => 'SwitchWebspace($pick)';
}

/// The site at [slot] moves into a new archive (`ArchiveController.moveIn`),
/// in a setup: the script starts with the archive open (`Archive`).
final class ArchiveSite extends SiteAction {
  const ArchiveSite(this.slot);
  final int slot;
  @override
  String toString() => 'ArchiveSite($slot)';
}

/// The open archive is closed (`ArchiveController.close`).
final class OpenArchive extends SiteAction {
  const OpenArchive();
  @override
  String toString() => 'OpenArchive()';
}

final class CloseArchive extends SiteAction {
  const CloseArchive();
  @override
  String toString() => 'CloseArchive()';
}

/// The user deletes site 1, the page's first (`DeleteSite`, `DeleteOne`).
final class Delete extends SiteAction {
  const Delete();
  @override
  String toString() => 'Delete()';
}

/// The user imports a backup that carries site 1 again and brings the
/// page's last site, which starts off the list; site 2 stays (BACKUP-017,
/// `ImportSites`, `ImportOne`).
final class ImportBackup extends SiteAction {
  const ImportBackup();
  @override
  String toString() => 'ImportBackup()';
}

/// Site [site]'s routing switch flips and its settings close (LIR-034):
/// the commit reconciles the link tabs it opened, in any site's tree, each
/// running as the site its link leads to with routing on and as [site]
/// off (`reconcileLinkTabs`). Site 1's link tab runs as site 3 with it on.
final class Reroute extends SiteAction {
  const Reroute({this.site = 1});
  final int site;
  @override
  String toString() => site == 1 ? 'Reroute()' : 'Reroute(site: $site)';
}

/// The user runs site 1's link tab as site [host] (LIR-027): a tab
/// running as another site moves to its route, as a reroute's does.
final class RunAs extends SiteAction {
  const RunAs({this.host = 3});
  final int host;
  @override
  String toString() => 'RunAs(host: $host)';
}

/// The user moves site 1's link tab to site [into] (LIR-025): its close
/// in site 1, then its reopen in site [into], parked.
final class MoveToSite extends SiteAction {
  const MoveToSite({this.into = 3});
  final int into;
  @override
  String toString() => 'MoveToSite(into: $into)';
}

/// The platform answers the call at [pick] among those waiting, taken
/// modulo their number, so the next action lands when the work in flight
/// has moved on by one reply.
final class Reply extends SiteAction {
  const Reply(this.pick);
  final int pick;
  @override
  String toString() => 'Reply($pick)';
}

/// Answers every waiting call oldest first until nothing is in flight, and
/// checks the settled invariants.
final class Settle extends SiteAction {
  const Settle();
  @override
  String toString() => 'Settle()';
}

/// The page of the site at [slot], if loaded, sets a cookie, as a sign-in
/// does. Settles first: a write that lands inside another site's
/// capture-nuke-restore is lost by design of the shared jar, which the
/// legacy engine accepts.
final class Login extends SiteAction {
  const Login(this.slot);
  final int slot;
  @override
  String toString() => 'Login($slot)';
}

/// What the platform fails at once a setup step says so: a read, a write
/// or the clear of the shared jar (ISO-014), the process-wide proxy rule
/// (PROXY-008), the network (WEBSPACE-013).
enum Fault {
  jarRead,
  jarWrite,
  jarClear,
  proxy,
  network,
  headlessClose,
  dnsFetch,

  /// The archive's sites grow past its slot, so its close is refused.
  archiveFull,
}

/// From here on the platform fails at [fault]: a setup step, before the
/// script the trace records, whose world then lets the model's step fail
/// there too (`JarRefuses`, `ProxyRefused`, `Online`, `DnsFetchFails`).
final class Fails extends SiteAction {
  const Fails(this.fault);
  final Fault fault;
  @override
  String toString() => 'Fails(Fault.${fault.name})';
}

/// From here on the page's file imports are read from a store that waits on
/// the platform (`HtmlImportStorage.preloadOne`), so an input can land while
/// an activation reads one (`HtmlReply`): a setup step.
final class ImportStore extends SiteAction {
  const ImportStore();
  @override
  String toString() => 'ImportStore()';
}

/// The renderer under the webview of the site at [slot] dies, and the
/// webview goes with it (`AppLifecycleController.rendererGone`, BUG-002);
/// the next frame builds it again.
final class RendererGone extends SiteAction {
  const RendererGone(this.slot);
  final int slot;
  @override
  String toString() => 'RendererGone($slot)';
}

/// The page goes away (`PageGone`): Flutter unmounts it, so every host's
/// `mounted` reads false from then on.
final class PageGone extends SiteAction {
  const PageGone();
  @override
  String toString() => 'PageGone()';
}

/// A site from the page's host pool, appended (`SiteAdded`).
final class Add extends SiteAction {
  const Add(this.host);
  final int host;
  @override
  String toString() => 'Add($host)';
}

/// The page's last site, off the list until now, joins it (`SiteAdded`,
/// `Join`, `JoinOne`).
final class JoinSite extends SiteAction {
  const JoinSite();
  @override
  String toString() => 'JoinSite()';
}

/// The site at [from] moves to [to] (`SitesMoved`).
final class Move extends SiteAction {
  const Move(this.from, {required this.to});
  final int from;
  final int to;
  @override
  String toString() => 'Move($from, to: $to)';
}

/// Noise: a tap on the site already on screen. The site on screen, the
/// loaded set and the jar stay; the site moves last in the loaded order.
final class Retap extends SiteAction {
  const Retap();
  @override
  String toString() => 'Retap()';
}

/// Noise: an edit that changes no field (`SitesEdited`). Nothing moves.
final class Touch extends SiteAction {
  const Touch();
  @override
  String toString() => 'Touch()';
}

/// Noise: the site at [slot] moved onto its own position, which changes
/// nothing, not even the activation version (BUG-029).
final class StayPut extends SiteAction {
  const StayPut(this.slot);
  final int slot;
  @override
  String toString() => 'StayPut($slot)';
}

/// The site at [slot] shows its tab at [tab] (`TabsController.openTab`),
/// the tab taken modulo the site's tab count, left running.
final class OpenTab extends SiteAction {
  const OpenTab(this.slot, {required this.tab});
  final int slot;
  final int tab;
  @override
  String toString() => 'OpenTab($slot, tab: $tab)';
}

/// A new tab in the site at [slot] (`newTab`), left running.
final class NewTab extends SiteAction {
  const NewTab(this.slot);
  final int slot;
  @override
  String toString() => 'NewTab($slot)';
}

/// The site at [slot] closes its tab at [tab] (`closeTab`), the tab taken
/// modulo the site's tab count, left running; [fromSheet] asks it as the
/// Tabs sheet does, which waits for a free gate (`closeFromSheet`, TAB-008),
/// and [subtree] takes the tab's descendants with it.
final class CloseTab extends SiteAction {
  const CloseTab(
    this.slot, {
    required this.tab,
    this.fromSheet = false,
    this.subtree = false,
  });
  final int slot;
  final int tab;
  final bool fromSheet;
  final bool subtree;
  @override
  String toString() =>
      'CloseTab($slot, tab: $tab${fromSheet ? ', fromSheet: true' : ''}'
      '${subtree ? ', subtree: true' : ''})';
}

/// The site at [slot] copies its active tab (`duplicateTab`), left running.
final class DuplicateTab extends SiteAction {
  const DuplicateTab(this.slot);
  final int slot;
  @override
  String toString() => 'DuplicateTab($slot)';
}

/// The newest close of the site at [slot] taken back (`reopen`, TAB-022),
/// left running; nothing when it has none.
final class ReopenTab extends SiteAction {
  const ReopenTab(this.slot);
  final int slot;
  @override
  String toString() => 'ReopenTab($slot)';
}

/// A reset lands the site at [slot] at home (`landOnHomeTab`, TAB-014),
/// left running.
final class HomeLand extends SiteAction {
  const HomeLand(this.slot);
  final int slot;
  @override
  String toString() => 'HomeLand($slot)';
}

/// An owner URL is about to load into the site at [slot]: its slot moves to
/// a tab the site runs itself (`bindOwnerRunTab`, LIR-018), left running.
final class OwnerRun extends SiteAction {
  const OwnerRun(this.slot);
  final int slot;
  @override
  String toString() => 'OwnerRun($slot)';
}

/// A link of the site at [slot] opens as its child tab, running as the
/// site at [host] (itself when null), and is switched to
/// (`openChildTab`, LIR-032); one that [follows] its opener's routing
/// is a link tab into [host]'s domain (LIR-034), running as [host] only
/// while the opener routes outbound links, as the dispatcher opens one.
final class ChildTab extends SiteAction {
  const ChildTab(this.slot, {this.host, this.follows = false});
  final int slot;
  final int? host;
  final bool follows;
  @override
  String toString() => 'ChildTab(${_childArgs(slot, host: host, follows: follows)})';
}

/// A long-pressed link of the site at [slot] opens as a parked child tab,
/// running as the site at [host] (itself when null) (`openLinkInNewTab`,
/// TAB-006); one that [follows] its opener's routing is a link tab, as
/// [ChildTab]'s.
final class ParkChild extends SiteAction {
  const ParkChild(this.slot, {this.host, this.follows = false});
  final int slot;
  final int? host;
  final bool follows;
  @override
  String toString() => 'ParkChild(${_childArgs(slot, host: host, follows: follows)})';
}

String _childArgs(int slot, {required int? host, required bool follows}) => [
  '$slot',
  if (host != null) 'host: $host',
  if (follows) 'follows: true',
].join(', ');

/// What a walk's page starts with.
typedef WalkPage = ({
  /// Hosts of the sites loaded at startup, in order.
  List<String> hosts,

  /// Hosts [Add] draws from.
  List<String> pool,

  /// Per-site containers instead of the legacy shared jar.
  bool containers,

  /// Hosts of the sites that are incognito: their session lives in the jar
  /// while loaded and nowhere once unloaded (INC-001).
  List<String> incognito,
});

/// How the host scopes a proxy: per session (iOS, macOS), one
/// process-global rule (Android, Linux), or the router (PROXY-013), under
/// which only the sites sharing the default session contend.
enum WalkScope { session, global, router }

/// Each site's proxy host by position, null for direct, and its Tor exit
/// country, a site with one routing through Tor instead; the [scope], and
/// under the router the positions that share the default session.
typedef WalkProxies = ({
  List<String?> routes,
  List<String?> exits,
  WalkScope scope,
  List<int> defaultSession,
});

/// The DNS level each of the page's first sites asks for, null to follow
/// the app-wide one and `kDnsLevelOff` for off, and the levels a download
/// picks from (`SiteLevel`, `DnsLevels`).
typedef WalkDns = ({List<int?> siteLevels, List<int> levels});

/// What the last session left, for a world that starts at launch: the
/// sites whose storage holds a session, and the sites whose cookies are
/// still in the shared jar, by position. Nothing is loaded yet, and on the
/// shared jar its clear is queued for the first turn.
typedef WalkLaunch = ({List<int> signedIn, List<int> left});

/// What the walk reads off the page after a step.
final class PageState {
  const PageState({
    required this.current,
    required this.loaded,
    required this.version,
    required this.sites,
    required this.tiers,
    required this.jar,
    required this.stored,
    required this.containers,
    required this.unloads,
  });

  final int? current;

  /// Site ids, least recently used first.
  final List<String> loaded;
  final int version;
  final List<String> sites;
  final List<String> tiers;

  /// `name=value@domain`, sorted.
  final List<String> jar;

  /// Cookie names in secure storage by site id, both sorted.
  final String stored;
  final List<String> containers;
  final List<String> unloads;

  @override
  String toString() =>
      'current=$current loaded=$loaded version=$version '
      'sites=$sites tiers=$tiers jar=$jar stored=$stored '
      'containers=$containers unloads=$unloads';
}

/// One page's activation stack: the real [SiteActivationController] and
/// [TabsController] over a real [SiteRuntime], with the real unload and
/// cookie-isolation engines behind them, and fakes only where the platform
/// would be (the cookie jar, secure storage, the container API, nav-state
/// bytes, and a webview's controller for each loaded site, built when its
/// activation ends or its tab is rebound, as the next frame would). Every
/// platform call waits on [gate], which a schedule holds and a walk does
/// not; of a webview's, the cache clear and the state capture. A webview's
/// back stack is the id of the tab whose history it is, so a file or a
/// webview holding another tab's history shows. With [tabbed] the first
/// site starts with a second tab. Needs `TorService` overridden with an
/// unavailable runtime.
final class ActivationWorld implements ScheduledWorld<SiteAction> {
  /// Each renderer probe and surface nudge the page was asked for, in order.
  final List<String> recoveries = [];

  ActivationWorld(
    this.page, {
    this.launch,
    this.tabbed = false,
    this.proxies,
    this.caps = kResidencyCaps,
    this.warmLimits = kWarmLimits,
    this.dropsWarmTarget = false,
    this.nestedOpens = false,
    this.wakes = false,
    this.dns,
    this.spaces,
    this.archived = false,
    this.reopens = false,
    this.deletes = false,
    this.joins = false,
    this.imports = false,
    this.rehosts = false,
    this.pageLeaves = false,
    this.lateControllers = false,
    this.declared,
  }) {
    assert(!archived || page.containers, 'an archive needs containers');
    assert(!reopens || archived, 'only an archive the setup made reopens');
    assert(
      !lateControllers || archived || deletes || imports || rehosts,
      'a controller comes late only where a webview is let go of',
    );
    assert(!deletes || page.containers, 'the delete world runs on containers');
    assert(
      !imports || joins,
      'the backup brings the site that starts off the list (ImportOne)',
    );
    assert(
      !rehosts ||
          (page.containers &&
              (proxies?.scope != WalkScope.session || _torRuntime)),
      'a link tab runs as another site only with containers, and its '
      'identity reroutes only across a rule another site shares: a proxy '
      'scope or one Tor runtime (LIR-024, TOR-014)',
    );
    // The sites the page proxies resolve against the app-wide proxy, direct.
    if (proxies != null) GlobalOutboundProxy.resetForTest();
    if (launch case (:final signedIn, :final left)?) {
      for (final i in signedIn) {
        final name = 'stored$i';
        stored.seed('walk-$i', cookies: [_cookieOf(i, name: name)]);
        (_signedIn['walk-$i'] ??= {}).add(name);
      }
      for (final i in left) {
        jar.seed(_cookieOf(i, name: 'left$i'));
      }
    }
    jar.pace = gate.pace;
    stored.pace = gate.pace;
    native.pace = gate.pace;
    navStates
      ..pace = gate.pace
      ..onSave = _onSave;
    final listed = [for (final h in page.hosts) _site(h)];
    if (joins) _joining = listed.removeLast();
    sites
      ..isolation = page.containers
          ? Containers(engine: ContainerIsolationEngine(containerNative: native))
          : SharedJar(sharedJar)
      ..applied(SitesLoaded(listed));
    if (tabbed && sites.models.isNotEmpty) {
      final first = sites.models.first;
      first.setTabs([...first.tabs, SiteTab(url: '${first.initUrl}two')]);
    }
    if (rehosts) {
      // As the page does: a hosted tab finds the site it runs as.
      WebViewModel.siteLookup = sites.byId;
      final first = sites.models.first;
      final link = '${sites.models.last.initUrl}link';
      first.setTabs([
        ...first.tabs,
        SiteTab(url: link, homeUrl: link, openerSiteId: first.siteId),
      ]);
      _linkTab = first.tabs.length;
      _linkTabId = first.tabs.last.id;
    }
    if (spaces case final named?) {
      SharedPreferences.setMockInitialValues({});
      sites
        ..webspaces.add(Webspace(id: WebspaceId.all, name: 'All'))
        ..webspaces.addAll([
          for (final (i, members) in named.indexed)
            Webspace(
              name: 'walk-$i',
              siteIds: [for (final p in members) sites.models[p].siteId],
            ),
        ])
        ..selectedWebspaceId = WebspaceId.all
        ..resolveWebspaceIndices();
    }
    if (dns != null) {
      SharedPreferences.setMockInitialValues({});
      DnsBlockService.instance
        ..resetForTest()
        ..store = MemoryFileStore();
      outboundHttp = FakeOutbound(responder: _servedList);
    }
    gate.onCall = _onCall;
    ActivationSteps.sink = _onStep;
    segments = (state: _frameState, changed: _onChanged);
    final host = _WalkHost(this);
    activation = SiteActivationController(
      sites,
      host: host,
      residency: _WalkResidency(this),
      navStates: navStates,
      surface: _WalkSurface(host, world: this),
      // Longer than any walk: a reply waits on the walk's action, not the
      // clock, so the machine's load cannot choose a stall a seed does not.
      teardownBudget: const Duration(days: 1),
    );
    tabs = TabsController(
      sites,
      host: _WalkTabsHost(this),
      navStates: navStates,
      residency: _WalkResidency(this),
    );
    webspaces = WebspacesController(
      sites,
      host: host,
      prompts: const _WalkWebspacePrompts(),
      shell: ShellStore(sites),
      activation: activation,
    );
    // The model numbers the launch clear's step 0: it is no input's flow.
    if (launch != null && !page.containers) {
      inFlow(
        flow: -1,
        () => _track(sharedJar.clearUnloaded(vars: sites.vars, sites: sites)),
      );
    }
  }

  final WalkPage page;

  /// Per-site proxies and Tor exits (PROXY-008), or none.
  final WalkProxies? proxies;

  /// How many sites may stay loaded and resident; a sweep runs ones its
  /// three sites reach.
  final ResidencyCaps caps;

  /// How many warm tabs a slot keeps; a world runs smaller ones so its
  /// three tabs reach the limit (TAB-023).
  final WarmLimits warmLimits;

  /// A planted mistake (TAB-023): a switch lets go of its target's warm
  /// view before it shows it, so it builds another. [_checkWarmSwitch]
  /// must catch it.
  final bool dropsWarmTarget;

  /// Links may open any site nested (`Linked`).
  final bool nestedOpens;

  /// Every site's notifications are on and the app goes to the background,
  /// where the OS wakes it (`Notified`, `Waking`).
  final bool wakes;

  /// The named webspaces by the positions of their sites, beside `All`, or
  /// none; a switch to one is `SwitchWebspace` (`Away`).
  final List<List<int>>? spaces;

  /// A setup may move a site into an archive ([ArchiveSite]) and the script
  /// close it ([CloseArchive]); a frame mounts each loaded site's webview,
  /// which binds its container (`Archive`, `Frame`).
  final bool archived;

  /// The script may open the archive again ([OpenArchive]): its sites,
  /// closed off the list, join it again (`Joining`).
  final bool reopens;

  /// The script may delete site 1 ([Delete]); a frame mounts each loaded
  /// site's webview, which binds its container (`Deletable`, `Frame`).
  final bool deletes;

  /// The script may take the page away ([PageGone], `PageGoes`).
  final bool pageLeaves;

  /// The page as Flutter keeps it, which every host's `mounted` reads.
  final PageMount _mount = PageMount();

  /// The page's last site starts off the list, and the script may add it
  /// ([JoinSite]) (`Joining`).
  final bool joins;

  /// The site that starts off the list, while [joins].
  WebViewModel? _joining;

  /// The script may import a backup ([ImportBackup]) that carries site 1
  /// again and brings the site that starts off the list ([joins]); a frame
  /// mounts each loaded site's webview, which with containers binds its
  /// container (`Importing`, `Frame`).
  final bool imports;

  /// The sites a backup carries, by number (`ImportOne`).
  Set<int> get _carried => {1, page.hosts.length};

  late final SiteImport siteImport = SiteImport(
    sites,
    host: _WalkImportHost(this),
  );

  /// The sites off the list: those a close or a delete took, and the one
  /// yet to join (`gone`), each once.
  Iterable<WebViewModel> get _offList => _byId([
    ..._followed.where(_gone),
    if (_joining case final j? when _gone(j)) j,
  ]);

  /// [ms] with one site per id: an import lists a new model under an id
  /// whose old one a flow may still hold.
  static List<WebViewModel> _byId(Iterable<WebViewModel> ms) {
    final seen = <SiteId>{};
    return [
      for (final m in ms)
        if (seen.add(m.siteId)) m,
    ];
  }

  /// Site 1 starts with a second tab, a link of its own into site 3's
  /// domain, which [Reroute] runs as site 3 or as site 1.
  final bool rehosts;

  /// A built webview's controller comes a frame later than it would, so an
  /// input lands between the build's take and its restore (TAB-003).
  final bool lateControllers;

  /// The link tab's number in site 1's list, as the model numbers its tabs
  /// by first sight in list order: the record `Links` holds.
  int? _linkTab;
  TabId? _linkTabId;

  /// The tables the frame check holds each step's changes to, the code's
  /// unless a planted mistake's ([frameMistake]).
  final Tables? declared;

  late final _declarations = FrameDeclarations(of: declared);

  /// Whether the world follows the webviews and containers a close, a
  /// delete or an import takes away (`Boxed`).
  bool get _boxed => archived || deletes || imports;

  late final SiteDeletion deletion = SiteDeletion(
    sites,
    host: _WalkDeletionHost(this),
  );

  /// The site a delete takes, once one has.
  WebViewModel? _deleted;

  /// The sites whose containers the model follows (`Boxed`).
  Iterable<WebViewModel> get _followed => _byId([
    ..._archived,
    if (deletes) ...[
      ?_deleted,
      for (final m in sites.models)
        if (_siteNumber(m) == 1) m,
    ],
    if (imports) ...[
      for (final m in sites.models)
        if (!_carried.contains(_siteNumber(m))) m,
    ],
  ]);

  final MockFlutterSecureStorage _keychain = MockFlutterSecureStorage();
  late final ArchiveController archives = ArchiveController(
    sites,
    host: _WalkArchiveHost(this),
    prompts: const _WalkArchivePrompts(),
    cookieStore: stored,
    proxyPasswords: ProxyPasswordSecureStorage(secureStorage: _keychain),
    navStates: navStates,
    archive: Archive(
      storage: ArchiveStorage(secureStorage: MockFlutterSecureStorage()),
      deriveKey: _deriveArchiveKey,
    ),
  );

  /// The sites an archive took, by the order they went in.
  final List<WebViewModel> _archived = [];

  /// The sites whose webview is mounted, by id, and the container each
  /// binds: an import lists a new model under a carried site's id, whose
  /// webview the frame keeps while the site stays loaded.
  final Map<SiteId, ContainerKey> _mounted = {};

  /// The list as it stood when a close or a delete took sites off it: the
  /// model keeps their rows, and moves none once one has gone.
  List<int>? _rowsAtDrop;

  /// The model's rows: the list, or as it stood at a drop.
  /// The rows as the model keeps them: after a drop, its rows in place and
  /// the listed sites, in the list's order, in the rows still listed (a
  /// move after a close permutes those alone, `MovedRows`).
  List<int> get _rows {
    final dropped = _rowsAtDrop;
    if (dropped == null) return _listedRows;
    final listed = _listedRows.iterator;
    final kept = {..._listedRows};
    return [
      for (final r in dropped)
        if (kept.contains(r) && listed.moveNext()) listed.current else r,
    ];
  }

  /// The rows as the list stands: the listed sites, then the one yet to
  /// join, whose row the model keeps.
  List<int> get _listedRows => [
    for (final m in sites.models) _siteNumber(m),
    if (_joining case final j? when _gone(j)) _siteNumber(j),
  ];

  /// A frame's mounts and unmounts: a loaded site's webview mounts and binds
  /// its container, one no longer loaded unmounts (`Frame`).
  void _frameMounts() {
    _restoreHeld(all: false);
    // A reroute lets go of the slot's webview; the next frame builds it as
    // the site it now runs as. A reset of the site on screen lets go of its
    // webview in place, and the page's stack builds it again.
    if (_boxed || rehosts || _letGoInPlace) _buildWebViews();
    _letGoInPlace = false;
    if (!_boxed) return;
    inFlow(flow: _frameFlow, () {
      for (final m in _bySite) {
        final live = sites.loaded.hasKey(m);
        final bound = _mounted[m.siteId];
        if (live && bound == m.containerKey) continue;
        if (!live && bound == null) continue;
        if (live && bound != null) {
          // A webview let go and built again on another container (a move
          // into an archive) remounts: the model starts after that, so only
          // a first mount or an unmount is a step of it.
          if (page.containers) {
            native
              ..unbind(bound)
              ..bind(m.containerKey);
          }
          _mounted[m.siteId] = m.containerKey;
          continue;
        }
        _frame(m);
      }
    });
  }

  /// The frame a close waits for (`endOfFrame`): the webviews of sites no
  /// longer loaded unmount, which is all the close's step writes.
  void _unmountGone() {
    for (final m in _bySite) {
      if (!_mounted.containsKey(m.siteId) || sites.loaded.hasKey(m)) continue;
      inFlow(flow: _frameFlow, () => _frame(m));
    }
  }

  /// The frame mounts [m]'s webview, binding its container (the shared jar
  /// has none), or unmounts it, as the widget tree does (`FrameTable.mount`,
  /// the model's `Frame`).
  void _frame(WebViewModel m) => FrameTable.mount(
    sites,
    site: m,
    platform: ({required commit}) {
      if (sites.loaded.hasKey(m)) {
        _mounted[m.siteId] = m.containerKey;
        if (page.containers) native.bind(m.containerKey);
      } else if (_mounted.remove(m.siteId) case final key?) {
        if (page.containers) native.unbind(key);
      }
    },
  );

  /// The sites' DNS levels and the levels a download picks, or no DNS: the
  /// lists come from a mirror whose answer waits on [gate], and a frame
  /// tells each loaded site's view its level.
  final WalkDns? dns;

  /// A mirror's answer for one of the page's levels: a list long enough to
  /// pass as one (`looksLikeDomainList`), after the gate lets it through;
  /// under a [Fault.dnsFetch], a mirror that is down.
  Future<http.Response> _servedList(http.Request request) async {
    await gate.pace(PlatformCall.dnsFetch);
    if (_faults.contains(Fault.dnsFetch)) {
      return http.Response('unavailable', 503);
    }
    for (final level in dns!.levels) {
      if (dnsMirrorUrlsForLevel(level).contains(request.url.toString())) {
        return http.Response(
          [for (var i = 0; i < 1200; i++) 'walk$level-$i.example'].join('\n'),
          200,
        );
      }
    }
    return http.Response('not found', 404);
  }

  /// The flow a frame's view builds and drops run as: none of the script's,
  /// and not the launch clear's.
  static const _frameFlow = -2;

  /// The frame between two events, as far as DNS sees it: a loaded site's
  /// webview attaches at its site's level, and one whose site has gone is
  /// dropped.
  void _frameViews() {
    if (dns == null) return;
    for (final m in _bySite) {
      final live = sites.loaded.contains(m);
      // A slot's view is one of the site's it runs as: a hosted tab's is
      // its host's (LIR-018), told as the lists move whether or not the
      // host is loaded. A reroute that moves the slot to another host lets
      // go of its view, and the frame builds it as the new one.
      final runs = m.runningIdentity;
      if (_framed[m] case final was?
          when !live || was.siteId != runs.siteId) {
        _framed.remove(m);
        _view(OnPlatformView(m), of: was, up: false);
      }
      if (live && !_framed.containsKey(m)) {
        _framed[m] = runs;
        _view(OnPlatformView(m), of: runs, up: true);
        if (!DnsBlockService.instance.views.told.containsKey(runs.siteId)) {
          _violations.add('${m.siteId} framed a view of ${runs.siteId} that '
              'no list change will tell (DNS-022)');
        }
      }
    }
  }

  /// The sites whose webview a frame attached, each with the site it ran as.
  final Map<WebViewModel, WebViewModel> _framed = {};

  /// [view] of site [of] attaches ([up]) or goes, as the platform reports
  /// it: a frame's webview, or a wake's check as its open and its dispose
  /// do, through the views' own steps (`ViewsTable`).
  void _view(InterceptedView view, {required WebViewModel of, required bool up}) {
    final levels = dns?.siteLevels;
    if (levels == null) return;
    final views = DnsBlockService.instance.views;
    inFlow(flow: _frameFlow, () {
      if (up) {
        views.built(
          view,
          site: of.siteId,
          siteLevel: levels[_siteNumber(of) - 1],
          localCdn: false,
          contentBlock: false,
          vars: sites.vars,
          runsAs: (slot) => sites.siteOf(slot).runningIdentity.siteId,
        );
      } else {
        views.gone(view);
      }
    });
  }

  late final BackgroundWakeEngine<SiteId> wakeEngine =
      BackgroundWakeEngine(task: WakeTask.androidWorker);
  late final _WalkWake _wake = _WalkWake(this);

  /// A Tor runtime exists, whose one exit an activation repoints, when a
  /// site routes through Tor.
  bool get _torRuntime => proxies?.exits.any((e) => e != null) ?? false;

  /// The sites in the router's default session, by number.
  List<int> get _sharingDefault => [
    for (final p in proxies?.defaultSession ?? const <int>[]) p + 1,
  ];

  /// Whether [m] shares the router's default session: by its first
  /// position, whatever row it moved to.
  bool _inDefaultSession(EngineSite m) =>
      proxies?.defaultSession.contains(_siteNumber(m) - 1) ?? false;
  final WalkLaunch? launch;
  final bool tabbed;

  /// The model follows every site's tabs: a tabbed world's, and the
  /// reroute world's, whose link tab is site 1's second.
  bool get _followsTabs => tabbed || rehosts;

  /// The cookie the site at [i] of the page's first list set as [name].
  Cookie _cookieOf(int i, {required String name}) => Cookie(
    name: name,
    value: 'walk-$i',
    domain: page.hosts[i],
    path: '/',
  );
  final SiteRuntime sites = SiteRuntime();
  final MockCookieManager jar = MockCookieManager();
  final MockCookieSecureStorage stored = MockCookieSecureStorage();
  final MockContainerNative native = MockContainerNative();
  final PacedStateStorage navStates = PacedStateStorage();
  @override
  final Gate gate = Gate();
  late final CookieIsolationEngine sharedJar = CookieIsolationEngine(
    cookieManager: jar,
    storage: stored,
  );
  late final SiteActivationController activation;
  late final TabsController tabs;
  late final WebspacesController webspaces;

  /// The action each flow of the script runs, by flow.
  final Map<int?, SiteAction> _flowActions = {};

  /// A copy's state key to the tab whose history the duplicate wrote there.
  final Map<String, String> _copyOf = {};

  /// `siteId:reason` for every unload, in order.
  final List<String> unloads = [];

  final List<Future<void>> _inFlight = [];
  int _started = 0;
  int _finished = 0;

  /// The cookie names each site's page set, by site id.
  final Map<String, Set<String>> _signedIn = {};
  int _nextSite = 0;
  int _nextCookie = 0;

  /// The site the page last drew, at its last rebuild.
  WebViewModel? _drawn;

  int _nextFlow = 0;

  /// The platform calls each flow made since the step it last marked.
  final Map<int?, List<PlatformCall>> _unmarked = {};

  /// The script's steps, when a run asked for them (`StepTraces`), under
  /// the model's configuration as the script began: a close takes sites off
  /// the list the constants count.
  ({
    String config,
    TraceConstants constants,
    Map<String, Object> start,
    List<StepMark> steps,
  })? _recording;
  int _scriptVersion = 0;

  void _onCall(PlatformCall call, {required int? flow}) {
    if (_unmodeled.contains(flow)) return;
    (_unmarked[flow] ??= []).add(call);
  }

  /// Flows the model takes no step of, so neither the replay nor a table's
  /// declarations hold them: a move into an archive, which the model starts
  /// from (`Archive`), an archive's open up to the joins it lands, a tab
  /// input on a site off screen ([_offScreenTabInput]) and a move of a tab
  /// to another site ([_moveInput]).
  final Set<int?> _unmodeled = {};

  /// A reset let go of the webview of the site on screen, which the next
  /// frame builds again.
  bool _letGoInPlace = false;

  /// The loaded sites whose webview was let go of and not yet built again.
  final Set<WebViewModel> _letGo = {};

  /// Flows whose activation has committed.
  final Set<int?> _committed = {};

  /// A webview's calls wait on [gate], except the pause an activation sends
  /// every other loaded site after its commit: unawaited, it moves nothing
  /// the model holds, so it answers at once. The target's resume, the one
  /// await past the commit, waits like any other.
  Future<void> _webViewPace(PlatformCall call) =>
      _committed.contains(currentFlow()) && call != PlatformCall.webViewResume
          ? Future<void>.value()
          : gate.pace(call);

  /// A step the code marked: every call its flow made since its last step
  /// must be one this step declares, and the step joins the trace.
  void _onStep(
    ActivationStep step, {
    required StepOutcome outcome,
    required Object? site,
    required TabId? tab,
  }) {
    final flow = currentFlow();
    if (step == ActivationStep.commit) {
      _committed.add(flow);
      // The site it shows is built by its resume (`ResumeReply`'s frame),
      // a step of its own, not the environment's `Reframe`.
      _letGo.remove(sites.shown);
    }
    // The rebind's rebuild is the frame that builds the webview, and so is
    // a reroute's that keeps the slot loaded.
    if (step == ActivationStep.tabRebind ||
        step == ActivationStep.rerouteFlip ||
        step == ActivationStep.runAsFlip) {
      // The rebind binds its site itself, in its turn: no frame of a let-go.
      // A table marks the site by its id.
      final id = switch (site) {
        final WebViewModel m => m.siteId,
        final SiteId id => id,
        _ => null,
      };
      _letGo.removeWhere((m) => m.siteId == id);
      _buildWebViews(frame: false);
    }
    final calls = _unmarked.remove(flow) ?? const <PlatformCall>[];
    for (final call in calls) {
      if (!step.calls.contains(call)) {
        _violations.add('flow $flow waited on ${call.label}, which '
            '${step.name} does not declare (ActivationStep)');
      }
    }
    // The model takes a step whole: two awaits in one step hide whatever
    // the code checks between them (BUG-036's capture).
    if (calls.length > 1 && step.severalAwaits == null) {
      _violations.add('flow $flow waited on ${calls.length} calls in '
          '${step.name} (${[for (final c in calls) c.label].join(', ')}); a '
          'step is one await, or names why several are safe (severalAwaits)');
    }
    if ((_recording, flow)
        case ((:final steps, config: _, constants: _, start: _)?, final f?)
        when _spawnedBy(f, step: step) && steps.isNotEmpty) {
      // An input a step's spawn starts in that step's turn is the step's
      // other half, which the model's action for the step takes whole: the
      // step's mark holds the state the turn ends in, and the input's flow
      // takes the next number.
      _modelFlows.putIfAbsent(f, () => _modelFlows.length + 1);
      final spawner = steps.removeLast();
      steps.add((
        action: spawner.action,
        flow: spawner.flow,
        outcome: spawner.outcome,
        site: spawner.site,
        state: _project(),
      ));
    } else if ((_recording, flow)
        case ((:final steps, config: _, constants: _, start: _)?, final f?)) {
      steps.add((
        action: step.action,
        // The launch clear and the frame are no input's flow; a spawned one
        // is numbered as the model numbers it, the next input.
        flow: f == -1 || f == _frameFlow
            ? 0
            : _modelFlows.putIfAbsent(f, () => _modelFlows.length + 1),
        outcome: outcome.tla,
        // Every mark's site is a model, its id (a table on the id view,
        // CONT-012) or nothing.
        site: switch (site) {
          null => 0,
          final WebViewModel m => _markNumber(m.siteId, tab: tab),
          final SiteId id => _markNumber(id, tab: tab),
          final other => throw StateError('a mark names $other as its site'),
        },
        state: _project(),
      ));
    }
    takeSegment();
    _checkFrame(flow, step: step, outcome: outcome);
    _checkLeftHidden();
    _checkTabBound();
    _checkTold();
    _checkOneRoute();
    _checkIdView();
  }

  /// Whether [step] is the first mark of [flow], a flow a step's spawn
  /// started, and an input the model also lands on its own: a [Step.spawned]
  /// one the model prints only in its spawner, so its mark stands.
  bool _spawnedBy(int flow, {required ActivationStep step}) =>
      flow < _frameFlow &&
      !_modelFlows.containsKey(flow) &&
      !_spawnedOnly.contains(step);

  /// The inputs only a spawn starts (`Spawned_Inputs`).
  static final _spawnedOnly = <ActivationStep>{
    for (final (place: _, :step) in tables.activation.steps)
      if (step.spawned) step.name,
    for (final (place: _, :step) in tables.tabInputs.steps)
      if (step.spawned) step.name,
    for (final (place: _, :step) in tables.tabFlow.steps)
      if (step.spawned) step.name,
    for (final (place: _, :step) in tables.wake.steps)
      if (step.spawned) step.name,
  };

  /// The model's variables each flow changed that no step it marked has
  /// taken yet, as the code holds them ([_frameState]).
  final Map<int, Set<ModelVar>> _changed = {};

  /// Each flow's last marked step, and whether it was marked in the
  /// stretch of code running now: what follows it there, before the next
  /// await, is that step's too.
  final Map<int, ({ActivationStep step, StepOutcome outcome})> _lastMark = {};
  final Set<int> _markedHere = {};

  void _onChanged(
    int? flow, {
    required Set<ModelVar> keys,
    required bool closes,
  }) {
    _checkWarmSwitch(flow);
    if (flow == null) return;
    final pending = (_changed[flow] ??= {})..addAll(keys);
    if (!closes) return;
    if (_markedHere.remove(flow)) {
      if (_lastMark[flow] case (:final step, :final outcome)?) {
        _holdFrame(flow, step: step, outcome: outcome, changed: pending);
      }
      pending.clear();
    }
  }

  /// Each tab switch's site and target, by its flow.
  final Map<int, ({WebViewModel site, TabId tab})> _tabSwitches = {};

  /// Each site's warm views by tab, as the last stretch left them: the
  /// controllers themselves, which the model's labels cannot tell apart.
  Map<SiteId, Map<TabId, Object>> _warmAtBoundary = {};

  /// TAB-023: a switch to a tab that is warm as its stretch begins shows
  /// that very view, so a stretch of the switch's own flow that takes the
  /// target out of the warm views leaves its controller on screen. The
  /// model knows a view only by the history it shows, which a rebuild
  /// shows too, so this compares the objects. Another flow's let-go of the
  /// view runs in a stretch of its own, after which the target is no
  /// longer warm.
  void _checkWarmSwitch(int? flow) {
    final now = {
      for (final m in sites.models)
        m.siteId: {
          for (final MapEntry(key: t, value: v) in m.warmViews.entries)
            t: v.controller as Object,
        },
    };
    if (_tabSwitches[flow] case (:final site, :final tab)?) {
      final warm = _warmAtBoundary[site.siteId]?[tab];
      if (warm != null &&
          !(now[site.siteId]?.containsKey(tab) ?? false) &&
          !identical(site.controller, warm)) {
        _violations.add('flow $flow switched ${site.siteId} to its warm tab '
            '$tab and did not show that view (TAB-023)');
      }
    }
    _warmAtBoundary = now;
  }

  /// What a flow changed is what the step it belongs to declares, its
  /// call's writes and its arm's: the frame the model prints, held over
  /// every variable the code holds, not only the ones the step's table
  /// reads. A change belongs to the step whose mark follows it, or, after
  /// the last mark before an await, to that mark's step. The frame's own
  /// flow and the environment's actions are not a table's.
  void _checkFrame(
    int? flow, {
    required ActivationStep step,
    required StepOutcome outcome,
  }) {
    if (flow == null) return;
    final changed = _changed.remove(flow) ?? <ModelVar>{};
    _lastMark[flow] = (step: step, outcome: outcome);
    _markedHere.add(flow);
    _holdFrame(flow, step: step, outcome: outcome, changed: changed);
  }

  void _holdFrame(
    int flow, {
    required ActivationStep step,
    required StepOutcome outcome,
    required Set<ModelVar> changed,
  }) {
    if (!_heldByTables(flow)) return;
    final declares = _declarations.writesFor(step, outcome: outcome);
    if (declares == null) return;
    final undeclared = changed.difference(declares);
    if (undeclared.isNotEmpty) {
      _violations.add('flow $flow changed '
          '${[for (final v in undeclared) v.name].join(', ')} in '
          '${step.name} as ${outcome.tla}, which its table does not declare');
    }
  }

  /// Whether the steps [flow] marks are a table's, whose declarations hold
  /// what it changes: not the frame's, the environment's or an unmodeled
  /// flow's.
  bool _heldByTables(int flow) =>
      flow != _frameFlow &&
      !_environmentFlow(flow) &&
      !_unmodeled.contains(flow);

  bool _environmentFlow(int flow) => switch (_flowActions[flow]) {
    final a? => _environment(a),
    null => false,
  };

  /// Whether [a] is the environment's, in the model or around it (a move,
  /// a sign-in, a site added, the noise, a setup, the scheduler's own): its
  /// flow is held by the walk's other checks, not by a table's
  /// declarations.
  static bool _environment(SiteAction a) => switch (a) {
    Tap() ||
    Preload() ||
    OpenNested() ||
    GoHome() ||
    Pressure() ||
    UnloadSite() ||
    EditRoutes() ||
    Wake() ||
    Background() ||
    Foreground() ||
    DnsDownload() ||
    DnsAddLevel() ||
    DnsClear() ||
    DnsPrune() ||
    DnsImport() ||
    SwitchWebspace() ||
    CloseArchive() ||
    Delete() ||
    ImportBackup() ||
    Retap() ||
    OpenTab() ||
    NewTab() ||
    CloseTab() ||
    DuplicateTab() ||
    ReopenTab() ||
    HomeLand() ||
    OwnerRun() ||
    ChildTab() ||
    ParkChild() ||
    Reroute() ||
    RunAs() ||
    MoveToSite() => false,
    ArchiveSite() ||
    OpenArchive() ||
    Reply() ||
    Settle() ||
    Login() ||
    Fails() ||
    ImportStore() ||
    Add() ||
    JoinSite() ||
    Move() ||
    RendererGone() ||
    PageGone() ||
    Touch() ||
    StayPut() => true,
  };

  /// Each variable of the model the code holds, as the page and the fakes
  /// keep it now, by its id rather than the model's numbering, which a
  /// read here must not move; null for one only the model keeps.
  ModelFrame _frameState() {
    final bySite = [...sites.models, ..._offList]
      ..sort((a, b) => a.siteId.compareTo(b.siteId));
    FrameValues ids(Iterable<WebViewModel> ms) =>
        FrameValues([for (final m in ms) m.siteId]..sort());
    FrameValues each(Object? Function(WebViewModel m) of) =>
        FrameValues([for (final m in bySite) (m.siteId, of(m))]);
    FrameValues cookies(Iterable<Cookie> cs) =>
        FrameValues([for (final c in cs) '${c.name}=${c.value}']..sort());
    Object? held(ModelVar v) => switch (v) {
      ModelVar.rows => FrameValues(_rows),
      ModelVar.loaded => ids(sites.loaded),
      ModelVar.current => (sites.shown?.siteId,),
      ModelVar.version => sites.activationVersion,
      ModelVar.marker => switch (sites.activating) {
        null => (null, null),
        final a => (a.target.siteId, a.version),
      },
      ModelVar.tier => each((m) => m.lifecycleState),
      ModelVar.jar => cookies(jar.all),
      ModelVar.stored => each(
        (m) => cookies(stored.allStorage[m.siteId] ?? const <Cookie>[]),
      ),
      // The model holds a set: a tab dragged in its tree changes no frame.
      ModelVar.tabs => each(
        (m) => FrameValues([for (final t in m.tabs) t.id]..sort()),
      ),
      ModelVar.active => each((m) => m.activeTabId),
      ModelVar.built => each((m) => m.tabBinding.built),
      ModelVar.hist => each(
        (m) => switch (m.controller) {
          final FakeWebViewController c => _labelOf(c.history),
          _ => null,
        },
      ),
      ModelVar.warm => each(
        (m) => FrameValues([
          for (final tab in m.warmViews.keys.toList()..sort())
            (tab, _labelOf((m.warmViews[tab]!.controller as FakeWebViewController).history)),
        ]),
      ),
      ModelVar.queued => each(
        (m) => switch (m.tabBinding.queued) {
          (:final tab, :final bytes) => (tab, _labelOf(bytes)),
          null => null,
        },
      ),
      ModelVar.held => each(
        (m) => switch (m.tabBinding.held) {
          (:final tab, :final bytes) => (tab, _labelOf(bytes)),
          null => null,
        },
      ),
      ModelVar.epoch => each(
        (m) => FrameValues(m.tabBinding.stamped.toList()..sort()),
      ),
      ModelVar.file => FrameValues([
        for (final key in navStates.files.keys.toList()..sort())
          (key, _labelOf(navStates.files[key]!)),
      ]),
      // Only a tab another site hosts, or a link opened: a tab added or
      // closed that runs as its owner and follows no link changes neither.
      ModelVar.host => each(
        (m) => FrameValues([
          for (final t in m.tabs)
            if (t.hostSiteId case final h?) (t.id, h),
        ]),
      ),
      ModelVar.link => each(
        (m) => FrameValues([
          for (final MapEntry(key: t, value: h) in tabs.linkHosts(m).entries)
            if (h != null) (t, h.siteId),
        ]),
      ),
      ModelVar.opener => each(
        (m) => FrameValues([
          for (final MapEntry(key: t, value: o) in tabs.linkOpeners(m).entries)
            if (o != null) (t, o.siteId),
        ]),
      ),
      ModelVar.nested => (sites.nested?.siteId,),
      ModelVar.headless => ids(sites.headless),
      ModelVar.fore => sites.fore,
      ModelVar.page => _mount.up,
      ModelVar.dns => (
        DnsBlockService.instance.level,
        FrameValues([...DnsBlockService.instance.downloadedLevels]..sort()),
      ),
      ModelVar.told => each(
        (m) => DnsBlockService.instance.views.told[m.siteId],
      ),
      ModelVar.gone => ids(_offList),
      // A site's id never changes once it is made; a join that re-mints one
      // makes a new model (Admitted.of), so only Join writes it.
      ModelVar.ids => each((m) => m.siteId),
      ModelVar.views => FrameValues([...sites.views.value]..sort()),
      ModelVar.boxes => ids([
        for (final m in _followed)
          if (native.profiles.containsKey(m.containerKey)) m,
      ]),
      // A lock keeps its turn to itself; its own table's frame holds it.
      ModelVar.holder ||
      ModelVar.queue ||
      ModelVar.dnsHolder ||
      ModelVar.dnsQueue => null,
      // Kept by the model alone.
      ModelVar.signedIn ||
      ModelVar.minted ||
      ModelVar.fl ||
      ModelVar.inputs ||
      ModelVar.newest ||
      ModelVar.evictedShown ||
      ModelVar.rebuiltWarm ||
      ModelVar.seen ||
      ModelVar.last => null,
    };
    return ModelFrame.capture(read: held);
  }

  /// The script's flows as `formal/activation.tla` numbers them: by the
  /// order their inputs landed, from 1, so an input the code dropped before
  /// its step (a preload not admitted, a tap under a nested screen) leaves
  /// no gap. The launch clear is flow 0.
  final Map<int, int> _modelFlows = {};

  /// A site as `formal/activation.tla` numbers it: by its place in the
  /// page's first list, from 1.
  static int _siteNumber(EngineSite site) => _siteNumberOf(site.siteId);

  /// A mark's site as the model numbers it: the site, or its tab [tab].
  int _markNumber(SiteId id, {required TabId? tab}) => switch (tab) {
    null => _siteNumberOf(id),
    final t => _tabNumber(id, tab: t),
  };

  static int _siteNumberOf(SiteId id) =>
      int.parse(id.substring('walk-'.length)) + 1;

  /// Each site's tab ids as `formal/activation.tla` numbers them: by first
  /// sight, from 1, as the model mints them (`Mint`, never repeated).
  final Map<SiteId, Map<TabId, int>> _tabNumbers = {};

  int _tabNumber(SiteId site, {required TabId tab}) {
    final numbers = _tabNumbers.putIfAbsent(site, () => {});
    return numbers.putIfAbsent(tab, () => numbers.length + 1);
  }

  /// The tab whose history [label] is, under [key]'s site: its own for a
  /// copy of it (`_own`), numbered.
  int _labelNumber(String key, {required SiteId owner, required String label}) =>
      _tabNumber(owner, tab: TabId(_own(key, label: label)));

  /// The site whose list holds or held [tab], keyed under [keyed]: that
  /// site's own tab, else a hosted tab's owner, whose key names the site it
  /// runs as. Every site's first tab has one id ([kPrimaryTabId]), never
  /// hosted.
  SiteId _ownerOf(TabId tab, {required SiteId keyed}) {
    bool holds(SiteId site) =>
        (_tabNumbers[site]?.containsKey(tab) ?? false) ||
        (sites.byId(site)?.tabs.any((t) => t.id == tab) ?? false);
    if (tab == kPrimaryTabId || holds(keyed)) return keyed;
    for (final m in [...sites.models, ..._followed]) {
      if (holds(m.siteId)) return m.siteId;
    }
    return keyed;
  }

  /// The tab variables of `formal/activation.tla`, read off the page: a
  /// tabbed world's every site is `Tabbed`.
  Map<String, Object> _projectTabs(List<WebViewModel> bySite) {
    final files = navStates.files;
    final maxTabs = <int>[];
    final out = <String, Object>{
      'tabs': [
        for (final m in bySite)
          [for (final t in m.tabs) _tabNumber(m.siteId, tab: t.id)]..sort(),
      ],
      'active': [
        for (final m in bySite) _tabNumber(m.siteId, tab: m.activeTabId),
      ],
      'built': [
        for (final m in bySite)
          switch (m.tabBinding.built) {
            final t? => _tabNumber(m.siteId, tab: t),
            null => 0,
          },
      ],
      'hist': [
        for (final m in bySite)
          switch (m.controller) {
            final FakeWebViewController c => _labelNumber(
              '${m.siteId}.${m.tabBinding.built}',
              owner: m.siteId,
              label: _labelOf(c.history),
            ),
            _ => 0,
          },
      ],
      'queued': [
        for (final m in bySite)
          switch (m.tabBinding.queued) {
            (:final tab, :final bytes) => [
              _tabNumber(m.siteId, tab: tab),
              _labelNumber(
                '${m.siteId}.$tab',
                owner: m.siteId,
                label: _labelOf(bytes),
              ),
            ],
            null => [0, 0],
          },
      ],
      'held': [
        for (final m in bySite)
          switch (m.tabBinding.held) {
            (:final tab, :final bytes) => [
              _tabNumber(m.siteId, tab: tab),
              _labelNumber(
                '${m.siteId}.$tab',
                owner: m.siteId,
                label: _labelOf(bytes),
              ),
            ],
            null => [0, 0],
          },
      ],
    };
    // Every tab seen so far has a number; a file names its tab by key, and
    // a hosted tab's key the site it runs as.
    for (final key in files.keys) {
      final tab = TabId(key.substring(key.indexOf('.') + 1));
      _labelNumber(
        key,
        owner: _ownerOf(tab, keyed: SiteId(key.substring(0, key.indexOf('.')))),
        label: _labelOf(files[key]!),
      );
    }
    for (final m in bySite) {
      maxTabs.add(_tabNumbers[m.siteId]?.length ?? 1);
    }
    final numbers = [for (var n = 1; n <= maxTabs.reduce(max); n++) n];
    SiteTab? listed(WebViewModel m, {required int n}) {
      final id = _tabWithNumber(m.siteId, n: n);
      return m.tabs.where((t) => t.id == id).firstOrNull;
    }

    // A key names a tab of its own site, or one of another site's tabs
    // that runs as it.
    Uint8List? fileOf(WebViewModel m, {required int n, required WebViewModel h}) {
      final tab = _tabWithNumber(m.siteId, n: n);
      final key = '${h.siteId}.$tab';
      if (!files.containsKey(key)) return null;
      return _ownerOf(tab, keyed: h.siteId) == m.siteId ? files[key] : null;
    }

    out['file'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            [
              for (final h in bySite)
                switch (fileOf(m, n: n, h: h)) {
                  final bytes? => _labelNumber(
                    '${h.siteId}.${_tabWithNumber(m.siteId, n: n)}',
                    owner: m.siteId,
                    label: _labelOf(bytes),
                  ),
                  null => 0,
                },
            ],
        ],
    ];
    out['warm'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            switch (m.warmViews[_tabWithNumber(m.siteId, n: n)]) {
              (:final controller, webview: _) => _labelNumber(
                '${m.siteId}.${_tabWithNumber(m.siteId, n: n)}',
                owner: m.siteId,
                label: _labelOf((controller as FakeWebViewController).history),
              ),
              null => 0,
            },
        ],
    ];
    out['epoch'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            m.tabBinding.epochOf(_tabWithNumber(m.siteId, n: n)),
        ],
    ];
    out['host'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            switch (listed(m, n: n)) {
              final t? => _siteNumber(m.hostOf(t) ?? m),
              null => _siteNumber(m),
            },
        ],
    ];
    out['link'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            switch (listed(m, n: n)) {
              final t? => switch (tabs.linkHosts(m)[t.id]) {
                final h? => _siteNumber(h),
                null => 0,
              },
              null => 0,
            },
        ],
    ];
    out['opener'] = [
      for (final m in bySite)
        [
          for (final n in numbers)
            switch (listed(m, n: n)) {
              final t? => switch (tabs.linkOpeners(m)[t.id]) {
                final o? => _siteNumber(o),
                null => 0,
              },
              null => 0,
            },
        ],
    ];
    out['minted'] = maxTabs;
    return out;
  }

  /// The tab numbered [n] of [site], or a name no tab has.
  TabId _tabWithNumber(SiteId site, {required int n}) {
    for (final MapEntry(key: tab, value: number)
        in (_tabNumbers[site] ?? const <TabId, int>{}).entries) {
      if (number == n) return tab;
    }
    return TabId('none');
  }

  bool _gone(WebViewModel m) => !sites.models.hasKey(m);

  /// The state `formal/activation.tla` names, read off the page.
  Map<String, Object> _project() {
    List<int> owners(Iterable<Cookie> cookies) => {
      for (final c in cookies)
        if (c.value.startsWith('walk-')) int.parse(c.value.substring(5)) + 1,
    }.toList()..sort();
    // The model's per-site state is over every site, a closed archive's
    // included.
    final bySite = [...sites.models, ..._offList]
      ..sort((a, b) => _siteNumber(a).compareTo(_siteNumber(b)));
    final activating = sites.activating;
    return {
      'rows': _rows,
      'loaded': [for (final m in sites.loaded) _siteNumber(m)]..sort(),
      'current': switch (sites.shown) {
        final shown? => _siteNumber(shown),
        null => 0,
      },
      'version': sites.activationVersion - _scriptVersion,
      'nested': switch (sites.nested) {
        final up? => _siteNumber(up),
        null => 0,
      },
      'headless': [for (final m in sites.headless) _siteNumber(m)]..sort(),
      'fore': sites.fore,
      if (pageLeaves) 'page': _mount.up,
      if (dns != null) ...{
        'dns': {
          'lvl': DnsBlockService.instance.level,
          'levels': [...DnsBlockService.instance.downloadedLevels]..sort(),
        },
        'told': [
          for (final m in bySite)
            DnsBlockService.instance.views.told[m.siteId] ?? -1,
        ],
      },
      'marker': activating == null
          ? [0, 0]
          : [
              _siteNumber(activating.target),
              activating.version - _scriptVersion,
            ],
      'tier': [
        for (final m in bySite)
          switch (m.lifecycleState) {
            SiteLifecycleState.resident => 'resident',
            SiteLifecycleState.cacheCleared => 'cleared',
            SiteLifecycleState.savedForRestore => 'saved',
          },
      ],
      'jar': owners(jar.all),
      'stored': [
        for (final m in bySite) owners(stored.allStorage[m.siteId] ?? const []),
      ],
      if (_followsTabs) ..._projectTabs(bySite),
      if (_boxed || joins) ...{
        'gone': [for (final m in _offList) _siteNumber(m)]
          ..sort(),
        'views': [for (final id in sites.views.value) _siteNumberOf(id)]..sort(),
        'boxes': [
          for (final m in _followed)
            if (native.profiles.containsKey(m.containerKey)) _siteNumber(m),
        ]..sort(),
      },
    };
  }

  /// The tab whose history [bytes] are, as the walk writes it.
  static String _labelOf(Uint8List bytes) => utf8.decode(bytes);

  static Uint8List _historyOf(TabId tab) => Uint8List.fromList(utf8.encode('$tab'));

  /// History [label], as the tab [key] names sees it: its own when [label]
  /// is that tab or one it was copied from.
  String _own(String key, {required String label}) {
    final tab = key.substring(key.indexOf('.') + 1);
    for (String? at = tab; at != null; at = _copyOf[at]) {
      if (at == label) return tab;
    }
    return label;
  }

  /// A duplicate writes its source's history under its copy's key, a
  /// reopen the closed tab's under the reopened one's (TAB-022), and a move
  /// the moved tab's under the key it takes in its new site (LIR-025).
  void _onSave(String key, {required Uint8List state}) {
    if (_flowActions[currentFlow()] is! DuplicateTab &&
        _flowActions[currentFlow()] is! ReopenTab &&
        _flowActions[currentFlow()] is! MoveToSite) {
      return;
    }
    final label = _labelOf(state);
    final tab = key.substring(key.indexOf('.') + 1);
    if (tab != label) _copyOf[tab] = label;
  }

  /// The page's first sites by number, whatever rows they moved to.
  List<WebViewModel> get _bySite => [
    for (final m in [...sites.models, ..._offList])
      if (_siteNumber(m) <= page.hosts.length) m,
  ]..sort((a, b) => _siteNumber(a).compareTo(_siteNumber(b)));

  /// The route each site's traffic takes as the code resolves it, numbered
  /// from 1 by first appearance, as the model's `Route`; direct is a route
  /// like any other.
  List<int> get _routes {
    final seen = <ProxyRouteKey, int>{};
    return [
      for (final m in _bySite)
        seen.putIfAbsent(
          resolveEffectiveProxy(m.proxySettings, siteId: m.siteId).routeKey,
          () => seen.length + 1,
        ),
    ];
  }

  /// Each site's Tor exit constraint as the code reads it, numbered from 1
  /// by first appearance, `0` for a site off Tor (the model's `Exit`).
  List<int> get _exits {
    final seen = <String, int>{};
    return [
      for (final m in _bySite)
        switch (SiteUnloadEngine.torExitConstraint(m)) {
          final exit? => seen.putIfAbsent(exit, () => seen.length + 1),
          null => 0,
        },
    ];
  }

  /// What a switch between two of the page's webspaces stops showing, by
  /// site number, as `formal/activation.tla`'s `Away`.
  List<List<int>> get _away {
    final named = spaces;
    if (named == null) return const [];
    final all = [for (var p = 0; p < page.hosts.length; p++) p];
    final views = [all, ...named];
    final away = <String, List<int>>{};
    for (final from in views) {
      for (final to in views) {
        if (identical(from, to)) continue;
        final left = [
          for (final p in from)
            if (!to.contains(p)) p + 1,
        ]..sort();
        away[left.join(',')] = left;
      }
    }
    return [...away.values];
  }

  /// The page's base domains, numbered from 1 by first appearance, as
  /// `formal/activation.tla`'s `Base`.
  /// A host's site URL: a `file://` host is a file import, read from the
  /// import store ([ImportStore]), any other a web site.
  static String _initUrl(String host) =>
      isFileImportUrl(host) ? host : 'https://$host/';

  List<int> get _bases {
    final seen = <String, int>{};
    return [
      for (final h in page.hosts)
        seen.putIfAbsent(getBaseDomain(_initUrl(h)), () => seen.length + 1),
    ];
  }

  @override
  void beginScript() {
    _nextFlow = 0;
    // The model starts from the state the setup left.
    // Setup flow numbers are reused by the script, so their tab switches
    // cannot describe a script flow with the same number.
    _tabSwitches.clear();
    _checkWarmSwitch(null);
    _changed.clear();
    _lastMark.clear();
    _unmodeled.clear();
    // Setup flows are numbered from 0 too; one that committed must not
    // make the script's flow of that number look committed.
    _committed.clear();
    _flowActions.clear();
    _scriptVersion = sites.activationVersion;
    _tabNumbers.clear();
    _modelFlows.clear();
    if (StepTraces.instance.asked) {
      _recording = (
        config: '${page.containers ? 'containers' : 'jar'}_${_bases.join()}'
            '${launch == null ? '' : '_launch'}${_followsTabs ? '_tabs' : ''}'
            '${rehosts ? '_reroute' : ''}'
            '${proxies == null ? '' : '_${proxies!.scope.name}${_routes.join()}_tor${_exits.join()}'}'
            '${caps == kResidencyCaps ? '' : '_cap${caps.loaded}${caps.resident}'}'
            '${warmLimits == kWarmLimits ? '' : '_warm${warmLimits.own}${warmLimits.hosted}'}'
            '${nestedOpens ? '_nested' : ''}'
            '${wakes ? '_wake' : ''}'
            '${dns == null ? '' : '_dns'}'
            '${spaces == null ? '' : '_spaces'}'
            '${archived ? '_archive' : ''}'
            '${reopens ? '_reopen' : ''}'
            '${deletes ? '_delete' : ''}'
            '${pageLeaves ? '_page' : ''}'
            '${joins ? '_join' : ''}'
            '${imports ? '_import' : ''}'
            '${page.incognito.isEmpty ? '' : '_incognito${[for (final h in page.incognito) page.hosts.indexOf(h) + 1].join()}'}'
            '${_faults.isEmpty ? '' : '_fails_${[for (final f in _faults) f.name].join('_')}'}',
        constants: (
          sites: page.hosts.length,
          tabbed: _followsTabs,
          boxed: _boxed || joins,
          tla: {for (final c in ModelConst.values) c: ?_constant(c)},
        ),
        start: _project(),
        steps: [],
      );
    }
  }

  /// Each constant of the model as this page sets it, as TLA+ text, or
  /// null where the base module's definition stands: a constant left out
  /// here does not compile, and the replay sets each one it is given.
  String? _constant(ModelConst c) {
    final every = [for (var s = 1; s <= page.hosts.length; s++) s];
    String set(Iterable<Object> xs) => '{${xs.join(', ')}}';
    String seq(Iterable<Object> xs) => '<<${xs.join(', ')}>>';
    return switch (c) {
      ModelConst.containers => '${page.containers}'.toUpperCase(),
      ModelConst.coldStart => '${launch != null}'.toUpperCase(),
      ModelConst.tabbed => set(_followsTabs ? every : const <int>[]),
      // Every script of the configuration counts: the replay takes the
      // most any trace minted.
      ModelConst.maxTabs => null,
      ModelConst.contending => set(switch (proxies?.scope) {
        WalkScope.global => every,
        WalkScope.router => _sharingDefault,
        WalkScope.session || null => const <int>[],
      }),
      ModelConst.routed => set(switch (proxies?.scope) {
        WalkScope.router => _sharingDefault,
        WalkScope.global || WalkScope.session || null => const <int>[],
      }),
      ModelConst.globalProxy =>
        proxies?.scope == WalkScope.global ? 'TRUE' : null,
      ModelConst.links => switch (_linkTab) {
        final t? => set(['[s |-> 1, t |-> $t, h |-> ${page.hosts.length}]']),
        null => null,
      },
      ModelConst.route => seq(_routes),
      ModelConst.torExit => seq(_exits),
      ModelConst.torRuntime => '$_torRuntime'.toUpperCase(),
      ModelConst.maxLoaded => '${caps.loaded}',
      ModelConst.maxResident => '${caps.resident}',
      ModelConst.warmOwn => '${warmLimits.own}',
      ModelConst.warmHosted => '${warmLimits.hosted}',
      ModelConst.linked => set(nestedOpens ? every : const <int>[]),
      ModelConst.proxyRefused => _faults.contains(Fault.proxy) ? 'TRUE' : null,
      ModelConst.jarRefuses => _jarFails ? 'TRUE' : null,
      ModelConst.headlessCloseRefuses =>
        _faults.contains(Fault.headlessClose) ? 'TRUE' : null,
      ModelConst.headlessOpenRefuses => null,
      ModelConst.notified => set(wakes ? every : const <int>[]),
      ModelConst.waking => '$wakes'.toUpperCase(),
      ModelConst.siteLevel => seq(switch (dns?.siteLevels) {
        final levels? when levels.isNotEmpty => [for (final l in levels) l ?? -1],
        _ => [for (final _ in every) -1],
      }),
      ModelConst.dnsLevels => set(dns?.levels ?? const <int>[]),
      ModelConst.dnsFetchFails =>
        _faults.contains(Fault.dnsFetch) ? 'TRUE' : null,
      ModelConst.archiveTooBig =>
        _faults.contains(Fault.archiveFull) ? 'TRUE' : null,
      ModelConst.away => set([for (final a in _away) set(a)]),
      ModelConst.online => _faults.contains(Fault.network) ? 'FALSE' : null,
      ModelConst.archive => set([for (final m in _archived) _siteNumber(m)]),
      ModelConst.deletable => set(deletes ? const [1] : const <int>[]),
      ModelConst.importing => set(imports ? _carried : const <int>[]),
      ModelConst.imports => null,
      ModelConst.resettable => set(every),
      ModelConst.settleable => set(every),
      // A renderer dies only where the world builds webviews.
      ModelConst.rebuilt => set(_boxed || rehosts ? every : const <int>[]),
      ModelConst.pageGoes => pageLeaves ? 'TRUE' : null,
      ModelConst.joining => switch ([
        ?_joining,
        if (reopens) ..._archived,
      ]) {
        final joining when joining.isNotEmpty =>
          set([for (final j in joining) _siteNumber(j)]),
        _ => null,
      },
      // No world here opens an archive whose site a listed one's id holds.
      ModelConst.clashing => null,
      ModelConst.boxed || ModelConst.noNavState || ModelConst.unwakeable =>
        null,
      // An archive's sites are incognito too (`Incognito == Archive`).
      ModelConst.incognito => page.incognito.isEmpty
          ? null
          : set({
              for (final m in _archived) _siteNumber(m),
              for (final (i, h) in page.hosts.indexed)
                if (page.incognito.contains(h)) i + 1,
            }),
      ModelConst.sites => null,
      ModelConst.base => seq(_bases),
    };
  }

  @override
  bool atRest(SiteAction action) => action is Login;

  @override
  ActivationStep? inputOf(SiteAction action) => switch (action) {
    Tap() => ActivationStep.tap,
    GoHome() => ActivationStep.goHome,
    Pressure() => ActivationStep.pressure,
    UnloadSite() => ActivationStep.unloadSite,
    EditRoutes() => ActivationStep.settleRoutes,
    Preload() => ActivationStep.preload,
    OpenNested() => ActivationStep.nestedOpen,
    Wake() => ActivationStep.wake,
    Background() => ActivationStep.background,
    Foreground() => ActivationStep.foreground,
    DnsDownload() => ActivationStep.dnsDownload,
    DnsAddLevel() => ActivationStep.dnsAddLevel,
    DnsClear() => ActivationStep.dnsClear,
    DnsPrune() => ActivationStep.dnsPrune,
    DnsImport() => ActivationStep.dnsImport,
    SwitchWebspace() => ActivationStep.spaceSwitch,
    CloseArchive() => ActivationStep.closeArchive,
    Delete() => ActivationStep.deleteSite,
    ImportBackup() => ActivationStep.importSites,
    OpenTab() => ActivationStep.openTab,
    NewTab() => ActivationStep.newTab,
    CloseTab() => ActivationStep.closeTab,
    DuplicateTab() => ActivationStep.duplicateTab,
    ReopenTab() => ActivationStep.reopenTab,
    HomeLand() => ActivationStep.homeLanding,
    OwnerRun() => ActivationStep.ownerRun,
    ChildTab() => ActivationStep.childTab,
    ParkChild() => ActivationStep.parkChild,
    Reroute() => ActivationStep.reroute,
    RunAs() => ActivationStep.runAs,
    MoveToSite() => ActivationStep.closeTab,
    // A move and a join are the environment's, a move into an archive the
    // model's setup, and the rest wait on the page.
    Move() ||
    JoinSite() ||
    ArchiveSite() ||
    OpenArchive() ||
    Add() ||
    RendererGone() ||
    PageGone() ||
    Reply() ||
    Settle() ||
    Login() ||
    Fails() ||
    ImportStore() ||
    Retap() ||
    Touch() ||
    StayPut() => null,
  };

  @override
  void endScript() {
    if (_recording
        case (:final config, :final constants, :final start, :final steps)?) {
      StepTraces.instance.add(
        config: config,
        constants: constants,
        start: start,
        steps: steps,
      );
    }
  }

  /// The page's `_commitSites`: the change, then a rebuild.
  /// The page's commit, the funnel the page itself runs.
  Future<void> _commit(FunnelChange change) => _siteSetCommit.commit(change);

  /// The rows as a drop found them, for the replay; a close's replaces a
  /// delete's.
  void _noteRowsAtDrop({required bool overwrite}) {
    if (_rowsAtDrop != null && !overwrite) return;
    _rowsAtDrop = _listedRows;
  }

  /// The rows an import's landing leaves (`ImportedRows`): the listed rows
  /// first, in order, then the rows off the list, in theirs, as the code
  /// appends the sites the import brings back after the listed ones.
  void _noteRowsAtImport() {
    final listed = {for (final m in sites.models) _siteNumber(m)};
    final rows = _rows;
    _rowsAtDrop = [
      ...rows.where(listed.contains),
      ...rows.where((r) => !listed.contains(r)),
    ];
  }

  /// The sites a landing takes off the list leave the walk's sign-ins: what
  /// their pages signed in to goes with them (`signedIn \ gone`).
  void _forgetUnlisted() {
    for (final id in [..._signedIn.keys]) {
      if (!sites.models.any((m) => m.siteId == id)) _signedIn.remove(id);
    }
  }

  /// The backup ([ImportBackup]): the sites it carries, listed or not (a
  /// delete may have taken site 1), each a new model under its id in the
  /// order they had, those off the list last; the webspaces as they are.
  /// The archive opened again under the walk's passphrase; its sites, which
  /// land as new models under their ids, take the closed ones' places.
  Future<void> _reopen() async {
    await archives.open('walk');
    for (var i = 0; i < _archived.length; i++) {
      final id = _archived[i].siteId;
      for (final m in sites.models) {
        if (m.siteId == id && m.isArchiveTier) _archived[i] = m;
      }
    }
  }

  /// The backup lists its sites in the rows' order, so those it brings
  /// back are appended in the order `ImportedRows` keeps them.
  Future<void> _importBackup() async {
    final rows = _rows;
    await siteImport.replace(
      SitesReplaced(
        sites: [
          for (final m in _byId([...sites.models, ..._offList])
            ..sort(
              (a, b) => rows
                  .indexOf(_siteNumber(a))
                  .compareTo(rows.indexOf(_siteNumber(b))),
            ))
            if (_carried.contains(_siteNumber(m)))
              _site(page.hosts[_siteNumber(m) - 1], id: m.siteId),
        ],
        webspaces: [...sites.webspaces],
        closed: ArchivesClosed.inTest(),
      ),
    );
  }

  /// Another component edits the rows, as `formal/activation.tla`'s
  /// environment does (`Move`): at once, between the flows' steps.
  void _editRows(FunnelChange change) {
    sites.apply(change, commit: SiteSetCommit.commitOf(change));
    _drawn = sites.shown;
  }

  late final SiteSetCommit _siteSetCommit = SiteSetCommit(
    sites,
    host: _WalkCommitHost(this),
  );



  /// The frame after an activation or a tab rebind: every loaded site
  /// without a webview gets one, built as `WebViewModel.getWebView` builds
  /// it, for the active tab and from the back stack queued for that tab.
  /// A step's own rebuild is not a [frame]: a site let go of waits for the
  /// frame, which builds it again in the environment's step
  /// (`FrameTable`, `Reframe`).
  void _buildWebViews({bool frame = true}) {
    for (final m in sites.loaded) {
      if (m.controller != null) continue;
      if (!_letGo.contains(m)) {
        _buildWebView(m, commit: const Commit.environment(Environment.frame));
      } else if (frame) {
        inFlow(
          flow: _frameFlow,
          () => FrameTable.reframe(
            sites,
            site: m,
            build: ({required commit}) => _buildWebView(m, commit: commit),
          ),
        );
      }
    }
    // One no longer loaded awaits no frame.
    if (frame) _letGo.clear();
  }

  /// [m]'s webview, as the platform builds it from what the frame hands it
  /// in [commit] (`WebViewTabBinding.frame`). Its controller restores what
  /// the build took at once where no let-go can land between, else as the
  /// next frame comes, the environment's `Restored` ([_restoreHeld]).
  void _buildWebView(WebViewModel m, {required Commit commit}) {
    final tab = m.activeTabId;
    final build = m.tabBinding.frame(tab, commit: commit);
    final shows = m.tabBinding.held?.bytes ?? _historyOf(tab);
    m.views.adopt(
      FakeWebViewController()
        ..pace = _webViewPace
        ..history = shows,
      loaded: sites.loaded.contains(m),
    );
    _claimRoute(m);
    if (_requeued.remove(m) case final lost?) {
      if (lost.tab == tab && _labelOf(shows) != _labelOf(lost.bytes)) {
        _violations.add('${m.siteId} was built for $tab without the back '
            'stack its last build took and lost to a let-go (TAB-003)');
      } else if (lost.tab == tab) {
        stacksReturned++;
      }
    }
    if (!build.restores) return;
    if (_rebuilds) {
      _restoring[m] = (build: build, frames: 0);
    } else {
      m.tabBinding.restore(
        build,
        commit: const Commit.environment(Environment.restore),
      );
    }
  }

  /// The back stack each let-go webview's build took that no controller
  /// restored, which the site's next build must show (TAB-003).
  final Map<WebViewModel, CapturedNavState> _requeued = {};

  /// How many builds showed a back stack a let-go met before its
  /// controller came, queued again for them (TAB-003).
  int stacksReturned = 0;

  /// Where the environment may let go of a loaded site's webview
  /// (`Rebuilt`): a world that follows the webviews it builds.
  bool get _rebuilds => _boxed || rehosts;

  /// The builds whose controller has not restored what its frame took, and
  /// how many frames have passed since.
  final Map<WebViewModel, ({FramedBuild build, int frames})> _restoring = {};

  /// Each build's controller restores what its frame took, the
  /// environment's `Restored`: as the next frame comes, or with
  /// [lateControllers] one frame later, so an input lands between; [all]
  /// at once, as the script settles. A build let go of since restores
  /// nothing.
  void _restoreHeld({required bool all}) {
    for (final MapEntry(key: m, value: (:build, :frames))
        in [..._restoring.entries]) {
      if (!all && lateControllers && frames == 0) {
        _restoring[m] = (build: build, frames: frames + 1);
        continue;
      }
      _restoring.remove(m);
      if (m.tabBinding.held == null) continue;
      inFlow(
        flow: _frameFlow,
        () => FrameTable.restored(
          sites,
          site: m,
          restore: ({required commit}) =>
              m.tabBinding.restore(build, commit: commit),
        ),
      );
    }
  }

  /// A built webview's first act, as `WebViewModel.setController` does it:
  /// its site's claim on the process-wide rule, where one covers every
  /// webview. The write answers at once, as a loaded site's pause does: it
  /// moves nothing the model holds, and the rule's own assert holds the
  /// claim to every other occupant (PROXY-008).
  void _claimRoute(WebViewModel m) {
    if (proxies?.scope != WalkScope.global) return;
    final (:occupant, :runsAs) = m.routeClaim;
    _track(_route.claim(
      occupant,
      route: ProxyConflictEngine.routeOf(
        runsAs.proxySettings,
        siteId: runsAs.siteId,
      ),
      write: () async {},
    ));
  }

  WebViewModel _site(String host, {SiteId? id}) => WebViewModel(
    siteId: id ?? SiteId('walk-${_nextSite++}'),
    initUrl: _initUrl(host),
    name: host,
    incognito: page.incognito.contains(host),
    proxySettings: switch ((
      route: proxies?.routes[page.hosts.indexOf(host)],
      exit: proxies?.exits[page.hosts.indexOf(host)],
    )) {
      (route: _, exit: final exit?) => UserProxySettings(
        type: ProxyType.TOR,
        torExitCountry: exit,
      ),
      (route: final route?, exit: null) => UserProxySettings(
        type: ProxyType.HTTP,
        address: '$route:8080',
      ),
      (route: null, exit: null) => UserProxySettings(type: ProxyType.DEFAULT),
    },
  );

  @override
  bool get idle => _started == _finished;

  void _track(Future<void> work) {
    _started++;
    _inFlight.add(work.whenComplete(() => _finished++));
  }

  /// The newest activation while it runs, whose target no unload may
  /// dispose (PAUSE-006) until a newer input supersedes it; read independently of the controller's own marker, and keyed by
  /// the activation, not its target, which a double tap shares.
  ({int id, WebViewModel? target, int version})? _newest;
  int _activations = 0;

  /// What broke between settles, reported at the next one.
  final List<String> _violations = [];

  /// Each webspace switch, the model's `space` flow: the version its input
  /// left, and the sites it stopped showing, read off the webspaces
  /// themselves. It stands while that version does.
  final List<({int version, Set<WebViewModel> away})> _switches = [];

  Set<WebViewModel> _showing(Webspace w) => {
    for (final m in sites.models)
      if (w.isAll || w.siteIds.contains(m.siteId)) m,
  };

  /// TAB-003: a site's webview, while one is built, is its active tab's:
  /// the list, the pointer and the webview move in one turn
  /// (`Inv_TabBound`), held after every step, not only at rest, where a
  /// rebind has bound it to whatever the pointer names by then.
  void _checkTabBound() {
    if (!_followsTabs) return;
    for (final m in sites.models) {
      if (m.tabBinding.built case final t? when t != m.activeTabId) {
        _violations.add("${m.siteId}'s webview is built for tab $t while "
            'its active tab is ${m.activeTabId} (TAB-003)');
      }
    }
  }

  /// CONT-012: the runtime's id view reads, after every step, the ids of
  /// the sites it holds, also while an import's replacement and the
  /// departed site it replaced share an id; and each id finds the site
  /// held under it, or the listed one that replaced it.
  void _checkIdView() {
    final ids = sites.vars;
    final checks = {
      'loaded': (ids.loaded.value.toList(), [for (final m in sites.loaded) m.siteId]),
      'current': ([?ids.current.value], [?sites.shown?.siteId]),
      'marker': ([?ids.marker.value?.target], [?sites.activating?.target.siteId]),
      'nested': ([?ids.nested.value], [?sites.nested?.siteId]),
      'headless': (ids.headless.value.toList(), [for (final m in sites.headless) m.siteId]),
    };
    for (final MapEntry(key: name, value: (byId, byObject)) in checks.entries) {
      if (!const ListEquality<SiteId>().equals(byId, byObject)) {
        _violations.add('the id view reads $name as $byId where the runtime '
            'holds $byObject (CONT-012)');
      }
    }
    for (final m in [
      ...sites.loaded,
      ?sites.shown,
      ?sites.nested,
      ...sites.headless,
      ?sites.activating?.target,
    ]) {
      final found = sites.siteOf(m.siteId);
      if (!identical(found, m) && sites.models.holdsObject(m)) {
        _violations.add('${m.siteId} finds another site than the listed one '
            'held under it (CONT-012)');
      }
    }
  }

  /// PROXY-008: running webviews in one proxy scope run one route, and
  /// running Tor webviews one exit (TOR-014), held after every step as TLC
  /// holds `Inv_OneRoute` in every state: a loaded slot and a wake's
  /// headless check as the site their slot runs as (LIR-024), a nested
  /// screen as its own.
  void _checkOneRoute() {
    if (proxies == null) return;
    final topology = _WalkResidency(this).proxyTopology;
    final running = [
      for (final m in {...sites.loaded, ...sites.headless}) m.runningIdentity,
      ?sites.nested,
    ];
    final routes = {
      for (final a in running)
        if (topology.contends(a))
          resolveEffectiveProxy(a.proxySettings, siteId: a.siteId).routeKey,
    };
    if (routes.length > 1) {
      _violations.add('two running sites in one proxy scope run different '
          'routes (PROXY-008)');
    }
    final exits = {
      for (final a in running) ?SiteUnloadEngine.torExitConstraint(a),
    };
    if (exits.length > 1) {
      _violations.add('two running Tor sites run different exits (TOR-014)');
    }
  }

  /// DNS-022: every live view runs the level its site resolves to under
  /// the lists and level in force (`Inv_Told`), held after every step.
  void _checkTold() {
    if (dns == null) return;
    final views = DnsBlockService.instance.views;
    final asks = views.siteLevels;
    views.told.forEach((site, told) {
      final now = views.resolve(asks[site]);
      if (told != now) {
        _violations.add("$site's view runs DNS level $told where its site "
            'resolves to $now (DNS-022)');
      }
    });
  }

  /// WEBSPACE-013: while a switch stands, no site it stopped showing is on
  /// screen (`Inv_LeftHidden`), held after every step as TLC holds it in
  /// every state.
  void _checkLeftHidden() {
    final shown = sites.shown;
    if (shown == null) return;
    for (final (:version, :away) in _switches) {
      if (version == sites.activationVersion && away.contains(shown)) {
        _violations.add('${shown.siteId} came on screen while a webspace '
            'switch that stopped showing it stood (WEBSPACE-013)');
      }
    }
  }

  /// What the platform fails at ([Fails]).
  final Set<Fault> _faults = {};

  bool get _jarFails => _faults.any(
    (f) => switch (f) {
      Fault.jarRead || Fault.jarWrite || Fault.jarClear => true,
      Fault.proxy ||
      Fault.network ||
      Fault.headlessClose ||
      Fault.dnsFetch ||
      Fault.archiveFull => false,
    },
  );

  /// The process-wide proxy rule's write, which a [Fault.proxy] refuses
  /// once the platform has answered.
  Future<void> _writeRule() async {
    await gate.pace(PlatformCall.proxyOverride);
    if (_faults.contains(Fault.proxy)) {
      throw const ProxyRefused('the walk refuses the rule');
    }
  }

  /// The process-wide proxy rule the production webviews release on
  /// dispose, which the walk's nested opens, wakes and webview builds claim.
  final ProcessRoute _route = ProcessRoute.instance..resetForTest();

  void _startActivation(WebViewModel? target) => _track(_activate(target));

  /// The flows code starts on its own, an activation a tab handler asks
  /// for: numbered below the frame's, so the script's keep their numbers.
  int _nextSpawned = _frameFlow - 1;

  /// The inputs code asks for again once a flow it ran has ended: numbered
  /// past any script's, so each is an input of its own.
  int _nextAsked = 1 << 20;

  Future<void> _activate(WebViewModel? target) {
    final work = activation.activate(target);
    final id = ++_activations;
    _newest = (id: id, target: target, version: sites.activationVersion);
    return work.whenComplete(() {
      if (_newest?.id == id) _newest = null;
    });
  }

  /// [model] left the loaded sites. An incognito site's session is
  /// promised only while it is loaded (INC-001), so what its page signed in
  /// with no longer is.
  void _recordUnload(WebViewModel model, {required String why}) {
    unloads.add('${model.siteId}:$why');
    if (model.effectiveIncognito) _signedIn[model.siteId]?.clear();
  }

  void _noteUnloaded(SiteId site, {required UnloadReason reason}) {
    final model = sites.find(site);
    if (model == null) {
      unloads.add('$site:${reason.name}');
      return;
    }
    _recordUnload(model, why: reason.name);
    if (_newest case (:final target?, :final version, id: _)
        when identical(model, target) && version == sites.activationVersion) {
      _violations.add('${reason.label} unloaded $site while its '
          'activation ran (PAUSE-006)');
    }
  }

  @override
  void start(SiteAction action) {
    _flowActions[_nextFlow] = action;
    final flow = _nextFlow++;
    // A nested screen covers the page: only the launch's preloads and the
    // OS's memory pressure land under it.
    if (sites.nested != null && action is! Preload && action is! Pressure) {
      return;
    }
    // The list, where a webspace is chosen, shows only with no site on
    // screen.
    if (action is SwitchWebspace && sites.shown != null) return;
    // Off screen the user makes no input: only the OS's and the app's
    // return land.
    if (!sites.fore &&
        action is! Preload &&
        action is! Pressure &&
        action is! Wake &&
        action is! Foreground) {
      return;
    }
    inFlow(flow: flow, () => _start(action));
  }

  void _start(SiteAction action) {
    final n = sites.models.length;
    WebViewModel at(int slot) => sites.models[slot % n];
    TabId tabAt(WebViewModel m, {required int tab}) => m.tabs[tab % m.tabs.length].id;
    switch (action) {
      case Tap(:final slot):
        if (n > 0) _startActivation(sites.models[slot % n]);
      case GoHome():
        _startActivation(null);
      case Pressure():
        _track(activation.memoryPressure());
      case UnloadSite(:final slot):
        if (n > 0) {
          final m = at(slot);
          if (identical(m, sites.shown)) {
            _recording = null;
            _unmodeled.add(currentFlow());
            _letGoInPlace = true;
          }
          _track(activation.unload(m, reason: UnloadReason.homeReset));
        }
      case EditRoutes(:final mask):
        final current = sites.vars.current.value;
        _track(
          activation.settle(
            ResidencyPlan(
              unloads: [
                for (final (i, m) in sites.models.indexed)
                  if ((mask >> i) & 1 == 1 &&
                      sites.vars.loaded.value.contains(m.siteId) &&
                      m.siteId != current)
                    (site: m, reason: UnloadReason.proxyMismatch),
              ],
            ),
          ),
        );
      case Preload(:final slot):
        if (n > 0) {
          _track(
            activation.preload(
              sites.models[slot % n].siteId,
              after: const Reached<Launched>.inTest(),
            ),
          );
        }
      case Add(:final host):
        if (page.pool.isNotEmpty) {
          _editRows(SiteAdded(_site(page.pool[host % page.pool.length])));
        }
      case JoinSite():
        if (_joining case final j? when _gone(j)) {
          _editRows(SiteAdded(j));
        }
      case Move(:final from, :final to):
        if (n > 0) {
          _editRows(SitesMoved(from % n, to: to % n));
        }
      case RendererGone(:final slot):
        assert(_boxed || rehosts, 'a renderer dies under a webview, which only '
            'a world that follows them builds');
        if (n > 0 && at(slot).controller != null) {
          final m = at(slot);
          _letGoInPlace = true;
          // The environment's (`LetGo`), as a frame's view builds are.
          final held = m.tabBinding.held;
          inFlow(flow: _frameFlow, () {
            LetGoTable.letGo(sites, site: m, end: WebViewEnd.rendererGone);
            _letGo.add(m);
          });
          if (held != null) _requeued[m] = held;
        }
      case PageGone():
        assert(pageLeaves, 'the page goes only in a world that lets it');
        // The environment's (`PageGone`), as a renderer's death is.
        inFlow(flow: _frameFlow, () => PageLeaves.leave(_mount, goes: pageLeaves));
      case OpenTab(:final slot, :final tab):
        if (n > 0) {
          final m = at(slot);
          final target = tabAt(m, tab: tab);
          _offScreenTabInput(m);
          _tabSwitches[currentFlow()!] = (site: m, tab: target);
          if (dropsWarmTarget) {
            m.dropWarm(
              tab: target,
              commit: const Commit.environment(Environment.frame),
            );
          }
          _track(tabs.openTab(m, tabId: target));
        }
      case NewTab(:final slot):
        if (n > 0) {
          _offScreenTabInput(at(slot));
          _track(tabs.newTab(at(slot)));
        }
      case CloseTab(:final slot, :final tab, :final fromSheet, :final subtree):
        if (n > 0) {
          final m = at(slot);
          _offScreenTabInput(m);
          final tabId = tabAt(m, tab: tab);
          _track(fromSheet
              ? tabs.closeFromSheet(m, tabId: tabId, subtree: subtree)
              : tabs.closeTab(m, tabId: tabId, subtree: subtree));
        }
      case DuplicateTab(:final slot):
        if (n > 0) {
          _offScreenTabInput(at(slot));
          _track(tabs.duplicateTab(at(slot)));
        }
      case ReopenTab(:final slot):
        if (n > 0) {
          final closed = tabs.recentlyClosed.latestOf(at(slot).siteId);
          if (closed != null) _track(tabs.reopen(closed));
        }
      case HomeLand(:final slot):
        if (n > 0) _track(tabs.landOnHomeTab(at(slot)));
      case OwnerRun(:final slot):
        if (n > 0) _track(tabs.bindOwnerRunTab(at(slot)));
      case ChildTab(:final slot, :final host, :final follows):
        if (n > 0) {
          final owner = at(slot);
          final runs = at(host ?? slot);
          _track(tabs.openChildTab(
            owner,
            url: runs.initUrl,
            hostSiteId: _childHost(owner, runs: runs, follows: follows),
            // The site the page it came from ran as (LIR-034).
            openerSiteId: follows ? owner.runningIdentity.siteId : null,
            homeUrl: follows ? runs.initUrl : null,
          ));
        }
      case ParkChild(:final slot, :final host, :final follows):
        if (n > 0) {
          final owner = at(slot);
          final runs = at(host ?? slot);
          _track(tabs.openLinkInNewTab(
            owner,
            url: runs.initUrl,
            hostSiteId: _childHost(owner, runs: runs, follows: follows),
            // The site the page it came from ran as (LIR-034).
            openerSiteId: follows ? owner.runningIdentity.siteId : null,
            homeUrl: follows ? runs.initUrl : null,
          ));
        }
      case OpenNested(:final slot):
        if (n > 0) {
          _track(
            activation.openNested(
              at(slot),
              opening: (
                screen: _WalkNestedScreen(this),
                url: '${at(slot).initUrl}nested',
                source: null,
              ),
            ),
          );
        }
      case Wake():
        if (wakes && !sites.fore && !wakeEngine.waking) _track(_runWake());
      case DnsDownload(:final pick):
        if (dns case (:final levels, siteLevels: _)?) {
          _track(
            DnsBlockService.instance.downloadList(levels[pick % levels.length]),
          );
        }
      case DnsAddLevel(:final pick):
        if (dns case (:final levels, siteLevels: _)?) {
          _track(
            DnsBlockService.instance.downloadLevel(levels[pick % levels.length]),
          );
        }
      case DnsClear():
        if (dns != null) _track(DnsBlockService.instance.downloadList(0));
      // As the startup sweep asks, each listed site at the level the walk
      // gives its views.
      case DnsPrune():
        if (dns case (levels: _, :final siteLevels)?) {
          _track(DnsBlockService.instance.pruneLevels(listed: {
            for (final m in sites.models)
              m.siteId: siteLevels[_siteNumber(m) - 1],
          }));
        }
      case DnsImport(:final pick):
        if (dns case (:final levels, siteLevels: _)?) {
          _track(DnsBlockService.instance.applyImportedLevel(
            pick < levels.length ? levels[pick] : kDnsLevelOff,
          ));
        }
      case SwitchWebspace(:final pick):
        if (spaces != null) {
          final to = sites.webspaces[pick % sites.webspaces.length];
          final from = sites.webspaces
              .firstWhere((w) => w.id == sites.selectedWebspaceId);
          _track(webspaces.select(to));
          if (!identical(to, from)) {
            _switches.add((
              version: sites.activationVersion,
              away: _showing(from).difference(_showing(to)),
            ));
          }
        }
      case ArchiveSite(:final slot):
        if (archived && n > 0 && !at(slot).isArchiveTier) {
          _archived.add(at(slot));
          _unmodeled.add(currentFlow());
          _track(archives.moveIn(at(slot)));
        }
      case Delete():
        if (deletes) {
          for (final m in [...sites.models]) {
            if (_siteNumber(m) != 1) continue;
            _deleted = m;
            _track(deletion.delete(m));
          }
        }
      case ImportBackup():
        if (imports) _track(_importBackup());
      // A reroute requested while a tab handler holds the gate is dropped by
      // the table and asked again once the gate is free
      // (TabHandlingGate.deferUntilIdle).
      case Reroute(:final site):
        if (rehosts) {
          for (final m in sites.models) {
            if (_siteNumber(m) != site) continue;
            m.externalLinkMode = ExternalLinkMode.inApp;
            m.routeOutboundLinks = !m.routeOutboundLinks;
          }
          _track(_commit(const SiteSettingsClosed()));
        }
      case RunAs(:final host):
        if (_linkTabId case final tab? when rehosts) {
          final owner = sites.models.first;
          final runs = [
            for (final m in sites.models)
              if (_siteNumber(m) == host) m,
          ];
          if (runs.isNotEmpty) {
            _track(tabs.runAs(owner, tabId: tab, host: runs.first));
          }
        }
      case MoveToSite(:final into):
        if (_linkTabId case final tab? when rehosts) {
          final owner = sites.models.first;
          final to = [
            for (final m in sites.models)
              if (_siteNumber(m) == into) m,
          ];
          if (to.isNotEmpty) {
            _moveInput();
            _track(tabs.moveToSite(owner, tabId: tab, into: to.first));
          }
        }
      // An open waits on the archive's storage, which formal/
      // archive_transfer.tla holds, and lands its sites as the model's
      // `Join` steps, which the replay holds.
      case OpenArchive():
        if (reopens && _archived.isNotEmpty) {
          _unmodeled.add(currentFlow());
          _track(_reopen());
        }
      case CloseArchive():
        if (archived && _archived.isNotEmpty) {
          if (archives.archiveOf(_archived.first) case final handle?) {
            _track(archives.close(handle));
          }
        }
      case Background():
        if (wakes && sites.fore) wakeEngine.background(_wake);
      case Foreground():
        if (!sites.fore) wakeEngine.foreground(_wake);
      case Login(:final slot):
        if (n > 0 && sites.isLoadedAt(slot % n)) {
          _track(_signIn(at(slot)));
        }
      case Reply() ||
          Settle() ||
          Fails() ||
    ImportStore() ||
          Retap() ||
          Touch() ||
          StayPut():
        throw ArgumentError('$action waits on the platform or the page, so a '
            'schedule cannot start it');
    }
  }

  /// One wake, its settle paced afresh.
  Future<void> _runWake() async {
    _wake.paced = false;
    await wakeEngine.wake(_wake);
  }

  /// The site a child of [owner]'s into [runs]' domain runs as: a link tab
  /// that [follows] its opener's routing runs as [runs] only while [owner]
  /// routes outbound links (LIR-034).
  /// A link tab runs as its link's site while its opener, the site the page
  /// ran as, routes outbound links, and as the opener otherwise (LIR-034).
  SiteId _childHost(WebViewModel owner,
          {required WebViewModel runs, required bool follows}) {
    final opener = owner.runningIdentity;
    return !follows || opener.effectiveRouteOutboundLinks
        ? runs.siteId
        : opener.siteId;
  }

  /// A tab input on a site off screen takes the handler's other path, an
  /// activation inside the tab gate, which activation.tla does not hold:
  /// the script's steps are checked by the world's invariants, not
  /// replayed.
  void _offScreenTabInput(WebViewModel m) {
    if (identical(m, sites.shown)) return;
    _recording = null;
    _unmodeled.add(currentFlow());
  }

  /// A move runs a close and a reopen for each tab it carries in one
  /// handler (LIR-025), where activation.tla numbers each input its own
  /// flow: the script's steps are checked by the world's invariants, not
  /// replayed. A move input in the model would lift it.
  void _moveInput() {
    _recording = null;
    _unmodeled.add(currentFlow());
  }

  @override
  Future<void> apply(SiteAction action) async {
    // An action lands as an event does: only once every flow waits on the
    // platform, never between two of its microtasks.
    await quiesce(this);
    _frameViews();
    _frameMounts();
    final n = sites.models.length;
    switch (action) {
      case Tap() ||
          GoHome() ||
          Pressure() ||
          UnloadSite() ||
          EditRoutes() ||
          Preload() ||
          Add() ||
          JoinSite() ||
          Move() ||
          RendererGone() ||
          PageGone() ||
          OpenTab() ||
          NewTab() ||
          CloseTab() ||
          DuplicateTab() ||
          ReopenTab() ||
          HomeLand() ||
          OwnerRun() ||
          ChildTab() ||
          ParkChild() ||
          OpenNested() ||
          Wake() ||
          Background() ||
          Foreground() ||
          DnsDownload() ||
          DnsAddLevel() ||
          DnsClear() ||
          DnsPrune() ||
          DnsImport() ||
          SwitchWebspace() ||
          ArchiveSite() ||
          OpenArchive() ||
          CloseArchive() ||
          Delete() ||
          ImportBackup() ||
          Reroute() ||
          RunAs() ||
          MoveToSite():
        start(action);
      case Reply(:final pick):
        final waiting = gate.pending.length;
        if (waiting > 0) gate.release(pick % waiting);
      case Settle():
        await settle();
      case Fails(:final fault):
        _faults.add(fault);
        if (fault == Fault.archiveFull) {
          for (final m in _archived) {
            m.name = 'x' * (kArchiveSlotMaxPayload + 1);
          }
        }
        if (switch (fault) {
          Fault.jarRead => JarCall.read,
          Fault.jarWrite => JarCall.write,
          Fault.jarClear => JarCall.clear,
          Fault.proxy ||
          Fault.network ||
          Fault.headlessClose ||
          Fault.dnsFetch ||
          Fault.archiveFull => null,
        } case final call?) {
          jar.failing.add(call);
        }
      case ImportStore():
        final storage = HtmlImportStorage(
          secureStorage: MockFlutterSecureStorage(),
          store: _PacedImports(gate),
        );
        await storage.initialize();
        HtmlImportStorage.overrideForTesting(storage);
      case Login(:final slot):
        await settle();
        if (n > 0 && sites.isLoadedAt(slot % n)) {
          _track(_signIn(sites.models[slot % n]));
          await settle();
        }
      case Retap():
        await _noise(
          () async {
            if (sites.shown case final shown?) {
              _startActivation(shown);
            }
          },
          // The restore re-runs: the cookies an unloaded site left in the
          // jar go, the loaded sites' stay; storage and cache tiers are the
          // activation's to refresh.
          expected: ({required before, required after}) => PageState(
            current: before.current,
            loaded: [
              ...before.loaded.where((id) => id != _shownId(before)),
              ?_shownId(before),
            ],
            version: before.version + (before.current == null ? 0 : 1),
            sites: before.sites,
            tiers: after.tiers,
            jar: before.current == null
                ? before.jar
                : [
                    for (final e in before.jar)
                      if (before.loaded.contains(_owner(e))) e,
                  ],
            stored: after.stored,
            containers: before.containers,
            unloads: before.unloads,
          ),
        );
      case Touch():
        await _noise(
          () async => _editRows(const SitesEdited()),
          expected: ({required before, required after}) => before,
        );
      case StayPut(:final slot):
        await _noise(
          () async {
            if (n > 0) _editRows(SitesMoved(slot % n, to: slot % n));
          },
          expected: ({required before, required after}) => PageState(
            current: before.current,
            loaded: before.loaded,
            version: before.version,
            sites: before.sites,
            tiers: before.tiers,
            jar: before.jar,
            stored: before.stored,
            containers: before.containers,
            unloads: before.unloads,
          ),
        );
    }
  }

  static String? _shownId(PageState s) =>
      s.current == null ? null : s.sites[s.current!];

  /// The site id a [PageState.jar] entry was set by.
  static String _owner(String entry) =>
      entry.substring(entry.indexOf('=') + 1, entry.lastIndexOf('@'));

  /// Runs [act] between two settled points and requires the page to end
  /// where [expected] says. A field the noise may move is taken from
  /// `after`; every other one is predicted from `before`.
  Future<void> _noise(
    Future<void> Function() act, {
    required PageState Function({
      required PageState before,
      required PageState after,
    })
    expected,
  }) async {
    await settle();
    final before = observe();
    await act();
    await settle();
    final after = observe();
    expect(
      after.toString(),
      expected(before: before, after: after).toString(),
      reason: 'noise changed the page beyond its prediction',
    );
  }

  Future<void> _signIn(WebViewModel site) async {
    final name = 'walk${_nextCookie++}';
    await PageSignIn.signIn(
      sites,
      site: site,
      idle: idle,
      write: () async {
        if (page.containers) {
          (native.dataByContainer[site.containerKey] ??= []).add(name);
        } else {
          await jar.setCookie(
            url: Uri.parse(site.initUrl),
            name: name,
            value: site.siteId,
          );
        }
      },
    );
    (_signedIn[site.siteId] ??= {}).add(name);
  }

  @override
  Future<void> settle() async {
    // A frame's webview builds claim the process-wide rule, work that
    // settles in turn.
    do {
      await quiesce(this);
      while (gate.pending.isNotEmpty) {
        gate.release(0);
        await quiesce(this);
      }
      expect(idle, isTrue,
          reason: 'a flow waits on something no platform reply ends');
      final finished = [..._inFlight];
      _inFlight.clear();
      await Future.wait(finished);
      _frameViews();
      _frameMounts();
      _restoreHeld(all: true);
    } while (_inFlight.isNotEmpty);
    _checkSettled();
  }

  void _checkSettled() {
    _checkLeftHidden();
    expect(_violations, isEmpty);
    expect(
      {
        for (final MapEntry(key: flow, value: vars) in _changed.entries)
          if (vars.isNotEmpty && _heldByTables(flow))
            flow: [
              for (final v in vars) v.name,
              'after ${_lastMark[flow]?.step.name}',
              '${_flowActions[flow]}',
            ],
      },
      isEmpty,
      reason: 'a flow changed the model after its last step, where no '
          'table declares what it writes',
    );
    expect(
      {
        for (final MapEntry(key: flow, value: calls) in _unmarked.entries)
          if (calls.isNotEmpty) flow: calls,
      },
      isEmpty,
      reason: 'a flow waited on the platform with no step marking it '
          '(ActivationStep)',
    );
    expect(
      sites.activating,
      isNull,
      reason: 'an activation is still marked in flight once settled',
    );
    if (sites.shown case final shown?) {
      expect(
        sites.loaded,
        contains(shown),
        reason: 'the site on screen is not loaded (Inv_CurrentLoaded)',
      );
    }
    expect(
      [
        for (final m in sites.loaded)
          if (m.lifecycleState == SiteLifecycleState.savedForRestore)
            m.siteId,
      ],
      isEmpty,
      reason: 'a loaded site is at savedForRestore, which memory pressure '
          'never picks (Inv_LoadedNotSaved)',
    );
    expect(
      _drawn?.siteId,
      sites.shown?.siteId,
      reason: 'the page last drew another site than the one on screen: '
          'nothing rebuilt after the change',
    );
    expect(
      _route.occupants.keys.toSet(),
      {
        if (proxies?.scope == WalkScope.global)
          for (final m in sites.loaded) m.routeClaim.occupant,
      },
      reason: 'the process-wide proxy names something other than the '
          'loaded sites: a claim left with nothing running on it, or a '
          'webview that never claimed (PROXY-008)',
    );
    expect(
      sites.headless,
      isEmpty,
      reason: 'a wake left a headless check open (NOTIF-016)',
    );
    page.containers ? _checkContainers() : _checkSharedJar();
    _checkTabs();
    _checkRetired();
  }

  /// ARCH-007, ARCH-014, BUG-038: once a close or a delete took sites off
  /// the list, none is loaded, on screen or mounted, and none's container
  /// is on disk (`Inv_Retired`).
  void _checkRetired() {
    expect(
      [
        for (final m in _followed.where(_gone))
          if (sites.loaded.hasKey(m) ||
              sites.shown?.siteId == m.siteId ||
              _mounted.containsKey(m.siteId) ||
              sites.views.value.contains(m.siteId) ||
              native.profiles.containsKey(m.containerKey))
            m.siteId,
      ],
      isEmpty,
      reason: 'a site off the list is still loaded, on screen, mounted or '
          'on disk (ARCH-007, ARCH-014, BUG-038)',
    );
  }

  /// TAB-003: a site's one webview shows its active tab's history, each
  /// tab's state file holds that tab's history, and a back stack a reroute
  /// moved off a key stays off it until a tab runs under that key again
  /// (LIR-024, BUG-036).
  void _checkTabs() {
    for (final m in sites.models) {
      expect([for (final t in m.tabs) t.id], contains(m.activeTabId),
          reason: '${m.siteId}\'s active tab is not in its list');
    }
    for (final m in sites.loaded) {
      final webview = m.controller;
      expect(webview, isA<FakeWebViewController>(),
          reason: 'loaded ${m.siteId} has no webview once settled');
      expect(m.tabBinding.built, m.activeTabId,
          reason: '${m.siteId}\'s webview was built for another tab');
      expect(
        _own('${m.siteId}.${m.activeTabId}',
            label: _labelOf((webview! as FakeWebViewController).history)),
        '${m.activeTabId}',
        reason: '${m.siteId}\'s webview shows another tab\'s history',
      );
    }
    // TAB-023, TAB-026: a warm view shows its own tab's history, is of a
    // listed tab the slot does not show, lives only in a loaded slot, runs
    // as the site the slot runs as, and the slot keeps no more than the
    // limit.
    for (final m in sites.models) {
      final warm = m.warmViews;
      if (warm.isEmpty) continue;
      expect(sites.loaded.hasKey(m), isTrue,
          reason: '${m.siteId} keeps warm views while not loaded');
      final listed = {for (final t in m.tabs) t.id};
      var hosted = 0;
      for (final MapEntry(key: tab, value: view) in warm.entries) {
        expect(listed, contains(tab),
            reason: '${m.siteId} keeps a warm view of a tab it closed');
        expect(tab, isNot(m.tabBinding.built),
            reason: '${m.siteId} keeps its shown tab warm too');
        expect(
          _own('${m.siteId}.$tab',
              label: _labelOf((view.controller as FakeWebViewController).history)),
          '$tab',
          reason: '${m.siteId}\'s warm view of $tab shows another tab\'s history',
        );
        final runsAs = m.hostOf(m.tabs.firstWhere((t) => t.id == tab)) ?? m;
        expect(runsAs.siteId, m.runningIdentity.siteId,
            reason: '${m.siteId} keeps warm a view running as another site');
        if (!identical(runsAs, m)) hosted++;
      }
      final limit = warmLimits.own + min(hosted, warmLimits.hosted);
      expect(warm.length, lessThanOrEqualTo(limit),
          reason: '${m.siteId} keeps more warm views than the limit');
    }
    // TAB-024: warm views never take the views past the loaded-site cap.
    final warmCount = [
      for (final m in sites.loaded) m.warmViews.length,
    ].fold(0, (a, b) => a + b);
    if (warmCount > 0) {
      expect(sites.loaded.length + warmCount, lessThanOrEqualTo(caps.loaded),
          reason: 'warm views take the loaded views past the cap');
    }
    navStates.files.forEach((key, bytes) {
      expect(_own(key, label: _labelOf(bytes)),
          key.substring(key.indexOf('.') + 1),
          reason: 'the state file $key holds another tab\'s history');
    });
    final listed = {
      for (final m in sites.models)
        for (final t in m.tabs) m.stateKeyForTab(t.id),
    };
    // A site that left the list keeps its files until the startup orphan
    // sweep, which the walk does not run.
    final left = {
      for (final m in {?_deleted, ..._archived})
        if (!sites.models.hasKey(m))
          for (final t in m.tabs) m.stateKeyForTab(t.id),
    };
    for (final key in navStates.files.keys) {
      if (listed.contains(key) || left.contains(key)) continue;
      fail('the state file $key outlived its tab, closed or moved off the '
          'key (TAB-003, LIR-024, BUG-036)');
    }
  }

  void _checkSharedJar() {
    final byBase = <String, String>{};
    for (final s in sites.loaded) {
      final base = getBaseDomain(s.initUrl);
      expect(
        byBase[base],
        isNull,
        reason:
            '${byBase[base]} and ${s.siteId} are loaded together on '
            'one base domain $base (ISO-001)',
      );
      byBase[base] = s.siteId;
      final foreign = jar.all.where(
        (c) =>
            cookieMatchesBaseDomain(c, baseDomain: base) && c.value != s.siteId,
      );
      expect(
        foreign.map(_cookie),
        isEmpty,
        reason:
            'the jar holds another site\'s cookies under loaded '
            '${s.siteId} (Inv_JarMatchesVisible)',
      );
    }
    // A jar that refuses can lose a session, never cross one (ISO-014).
    if (_jarFails) return;
    for (final MapEntry(key: siteId, value: names) in _signedIn.entries) {
      final loaded = sites.loaded.any((m) => m.siteId == siteId);
      // An incognito site's session is the jar's while it is loaded and
      // nowhere after; none of it reaches its storage (INC-001).
      final incognito = sites.models.any(
        (m) => m.siteId == siteId && m.effectiveIncognito,
      );
      if (incognito) {
        expect(
          stored.allStorage[siteId] ?? const <Cookie>[],
          isEmpty,
          reason: 'incognito $siteId had cookies saved to its storage (INC-001)',
        );
      }
      if (!loaded && incognito) continue;
      final held = loaded
          ? {
              for (final c in jar.all)
                if (c.value == siteId) c.name,
            }
          : {
              for (final c in stored.allStorage[siteId] ?? const <Cookie>[])
                c.name,
            };
      expect(
        held,
        containsAll(names),
        reason:
            '$siteId lost cookies its page set, while '
            '${loaded ? 'loaded (jar)' : 'unloaded (storage)'}',
      );
    }
  }

  void _checkContainers() {
    if (sites.shown case final shown?) {
      expect(
        native.profiles,
        contains(shown.containerKey),
        reason: 'the site on screen runs without its container',
      );
    }
    for (final MapEntry(key: siteId, value: names) in _signedIn.entries) {
      // A closed archive's site took its container with it.
      final site = sites.models.where((m) => m.siteId == siteId).firstOrNull;
      if (site == null) continue;
      expect(
        native.dataByContainer[site.containerKey] ?? const <String>[],
        containsAll(names),
        reason: '$siteId lost cookies from its own container',
      );
    }
  }

  PageState observe() => PageState(
    current: sites.current,
    loaded: [for (final m in sites.loaded) m.siteId],
    version: sites.activationVersion,
    sites: [for (final m in sites.models) m.siteId],
    tiers: [for (final m in sites.models) m.lifecycleState.name],
    jar: [for (final c in jar.all) _cookie(c)]..sort(),
    stored: _stored(),
    containers: [...native.profiles.keys]..sort(),
    unloads: [...unloads],
  );

  String _stored() {
    final all = stored.allStorage;
    final ids = [...all.keys]..sort();
    return [
      for (final id in ids) '$id:${[for (final c in all[id]!) c.name]..sort()}',
    ].join(' ');
  }

  static String _cookie(Cookie c) => '${c.name}=${c.value}@${c.domain}';

  @override
  String snapshot() => observe().toString();
}

/// The surface's repaints, recorded rather than drawn.
final class _WalkSurface extends SurfaceRepaintController {
  _WalkSurface(super.host, {required this.world})
      : super(repaints: false, traceSuffix: '');

  final ActivationWorld world;

  @override
  void nudge(String trigger) {
    world.recoveries.add('nudge $trigger');
    super.nudge(trigger);
  }
}

final class _WalkHost implements ActivationHost, SurfaceHost, WebspacesHost {
  _WalkHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  void toast(
    String Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  void toastFor(
    WebViewModel site, {
    required String Function(AppLocalizations loc) message,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) => throw UnsupportedError(
    'activation committed $change; the walk models '
    'no site-set change from inside an activation',
  );

  @override
  void forgetTabReturns() {}

  @override
  void enterFullscreen() {}

  @override
  void exitFullscreen() {}

  @override
  Future<void> refreshRoutes({WebViewModel? active}) =>
      world.gate.pace(PlatformCall.routerSetRoutes);

  /// Its own flow, numbered as an activation a tab handler asks for.
  @override
  Future<void> spawned(Future<void> Function() flow) {
    final work = inFlow(flow: world._nextSpawned--, flow);
    world._track(work);
    return work;
  }

  @override
  Future<bool> isOnline() async {
    await world.gate.pace(PlatformCall.connectivity);
    return !world._faults.contains(Fault.network);
  }

  @override
  void openDrawer() {}

  @override
  void syncTorExitPin(Iterable<WebViewModel> sites) {}

  @override
  Future<void> probeRenderer(
    WebViewModel model, {
    required String trigger,
  }) async =>
      world.recoveries.add('probe ${model.siteId} $trigger');

  /// Called as an activation ends.
  @override
  // An activation's resume builds the site it shows (`ResumeReply`'s
  // frame); another let go of waits for the frame.
  void backgroundSitesChanged() => world
    .._letGo.remove(world.sites.shown)
    .._buildWebViews(frame: false);
}

/// The page's side of a commit: the controllers the world builds run as
/// the page's do; what is left writes nothing the model holds.
final class _WalkCommitHost implements SiteSetCommitHost {
  _WalkCommitHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  Future<void> recordInArchive(SiteArchived change) =>
      world.archives.recordIn(change.site, into: change.into);

  @override
  void pruneLinkReferences() {}

  @override
  Future<void> reconcileLinkTabs() => world.tabs.reconcileLinkTabs();

  @override
  Future<void> closeIneligibleHostedTabs() =>
      world.tabs.closeIneligibleHostedTabs();

  @override
  void screenEmptied() {}

  @override
  Future<void> saveSelectedWebspaceId() async {}

  /// The page's sync unloads a site whose Tor pin lost to another's; an
  /// activation already unloads every one, so in the walk it unloads none.
  @override
  Future<void> syncTorHolders() async {
    final sites = world.sites;
    final order = SiteUnloadEngine.torSyncOrder(
      shown: sites.shown,
      loaded: sites.loaded,
    );
    final plan = SiteUnloadEngine.plan(
      _WalkResidency(world),
      event: TorExitSettled([for (final m in order) sites.models.indexOf(m)]),
    );
    if (plan.unloads.isNotEmpty) {
      world._violations.add('a commit\'s Tor sync would unload a site; run '
          'it as the page does');
    }
  }

  /// Not awaited by the commit, and the relay's table is not the model's.
  @override
  Future<void> refreshRoutes({WebViewModel? active}) async {}

  @override
  Future<void> persistSites() async {}

  @override
  Future<void> saveWebspaces() async {}

  @override
  void backgroundSitesChanged() {}

  @override
  Future<void> sweepOrphans() async {}
}

/// The walk edits and deletes no webspace; it only switches between them.
final class _WalkWebspacePrompts implements WebspacePrompts {
  const _WalkWebspacePrompts();

  @override
  Future<void> edit(
    Webspace webspace, {
    required List<WebViewModel> sites,
    required bool readOnly,
    required void Function(Webspace saved) onSave,
  }) => throw UnsupportedError('the walk edits no webspace');

  @override
  Future<bool> confirmDelete(Webspace webspace) =>
      throw UnsupportedError('the walk deletes no webspace');
}

/// The page's side of a nested open, as the platform answers it: the
/// proxy's move and the screen's pop are replies a schedule releases.
final class _WalkNestedScreen implements NestedScreenHost {
  _WalkNestedScreen(this.world);

  final ActivationWorld world;

  /// `WebspacesController.revealSite`: the list follows the target to the
  /// webspace the engine picks (WEBSPACE-021), and the choice is saved
  /// before the open goes on.
  @override
  Future<void> switchWebspaceFor(WebViewModel target) async {
    final sites = world.sites;
    if (sites.models.indexOfKey(target) < 0) return;
    final to = WebspaceSelectionEngine.followSite(
      site: target.siteId,
      selected: sites.selectedWebspaceId,
      openedFrom: target.openedFrom,
      webspaces: sites.webspaces,
    );
    if (to == null) return;
    sites.selectedWebspaceId = to;
    await world.gate.pace(PlatformCall.webspaceSave);
  }

  @override
  Future<void> applyProxyOf(WebViewModel target) => world._route.claim(
    (use: RouteUse.nested, site: target.siteId),
    route: ProxyConflictEngine.routeOf(
      target.proxySettings,
      siteId: target.siteId,
    ),
    write: world._writeRule,
  );

  /// A failure the walk did not plant is a bug.
  @override
  void reportProxyFailure(Object error) {
    if (world._faults.contains(Fault.proxy)) return;
    world._violations.add('a nested open\'s proxy failed: $error');
  }

  @override
  Future<void> launch(WebViewModel target, {required String url}) =>
      world.gate.pace(PlatformCall.nestedScreen);

  @override
  void closed(WebViewModel target) =>
      world._route.release((use: RouteUse.nested, site: target.siteId));
}

/// The app's side of a wake, as the platform answers it: the route's move,
/// each headless open and close, and the reloads' settle are replies a
/// schedule releases; the pages post nothing and show no count.
final class _WalkWake implements BackgroundWakeHost<SiteId> {
  _WalkWake(this.world);

  final ActivationWorld world;

  /// Whether this wake's settle has waited on the platform yet: once, so
  /// the step it runs in waits on one call.
  bool paced = false;
  DateTime _now = DateTime(2026, 10, 13);

  @override
  RuntimeVars<SiteId> get vars => world.sites.vars;

  /// The sites the wake was handed, by id, as the page's host keeps them.
  Map<SiteId, WebViewModel> _planned = const {};

  @override
  SiteId siteOf(SiteId siteId) => siteId;

  @override
  bool routeFree(SiteId site) => world.activation.routeFreeFor(_site(site));

  /// The site the wake planned under [id], else the listed one.
  WebViewModel _site(SiteId id) => _planned[id] ?? world.sites.byId(id)!;

  @override
  bool get nestedOpening => world.activation.opensNested;

  /// The opens under way, which the app's return waits out, as the page's
  /// host does.
  final Set<Future<void>> _opening = {};

  @override
  void closeAllHeadless() => unawaited(world._route.vacateEvery(
    RouteUse.headless,
    close: () async {
      await Future.wait([..._opening]);
      for (final siteId in [..._checks]) {
        _checkGone(siteId);
      }
    },
  ));

  @override
  void leave(SiteId siteId) =>
      world._route.release((use: RouteUse.headless, site: siteId));

  @override
  List<WakeCandidate> wakeCandidates() {
    _planned = {for (final m in world.sites.models) m.siteId: m};
    return [
    for (final m in world.sites.models)
      WakeCandidate(
        site: WakeSite(siteId: m.siteId, name: m.name),
        notificationsEnabled: world.wakes,
        live: world.sites.loaded.contains(m),
        headlessBlocked: !world.page.containers
            ? WakeSkip.legacyIsolation
            : m.effectiveIncognito
                ? WakeSkip.incognito
                : null,
      ),
  ];
  }

  @override
  Future<void> reload(SiteId siteId) async {}

  @override
  Future<bool> applyRoute(SiteId siteId) async {
    if (world.proxies?.scope != WalkScope.global) return true;
    try {
      await world._route.claim(
        (use: RouteUse.headless, site: siteId),
        route: ProxyConflictEngine.routeOf(
          _site(siteId).proxySettings,
          siteId: siteId,
        ),
        write: world._writeRule,
      );
    } on ProxyRefused {
      return false;
    }
    return true;
  }

  @override
  void releaseRoute() => world._route.releaseEvery(RouteUse.headless);

  @override
  Future<WakeSkip?> openHeadless(SiteId siteId) async {
    final ended = Completer<void>();
    _opening.add(ended.future);
    try {
      await world.gate.pace(PlatformCall.headlessOpen);
      if (world.sites.fore) return WakeSkip.appInForeground;
      _checks.add(siteId);
      world._view(OnHeadless('$siteId'), of: _site(siteId), up: true);
      return null;
    } finally {
      _opening.remove(ended.future);
      ended.complete();
    }
  }

  /// The checks open, each one of the views the DNS lists tell, as the
  /// page's checks are (`HeadlessSiteCheck.follow`).
  final Set<SiteId> _checks = {};

  void _checkGone(SiteId siteId) {
    if (_checks.remove(siteId)) {
      world._view(OnHeadless('$siteId'), of: _site(siteId), up: false);
    }
  }

  @override
  Future<void> closeHeadless(SiteId siteId) => world._route.vacate(
    [(use: RouteUse.headless, site: siteId)],
    close: () async {
      _checkGone(siteId);
      await world.gate.pace(PlatformCall.headlessClose);
      if (world._faults.contains(Fault.headlessClose)) {
        throw const HeadlessCloseFailure('the walk refuses every dispose');
      }
    },
  );

  @override
  bool? isLoading(SiteId siteId) => false;

  @override
  Future<String?> title(SiteId siteId) async => null;

  @override
  bool postedSince(SiteId siteId, {required DateTime since}) => false;

  @override
  Future<void> post({
    required SiteId siteId,
    required String siteName,
    required String body,
  }) async {}

  @override
  DateTime now() => _now;

  @override
  Future<void> delay(Duration d) async {
    _now = _now.add(d);
    if (paced) return;
    paced = true;
    await world.gate.pace(PlatformCall.wakeSettle);
  }
}

/// The page's `_ResidencyHost` (webspace_page.dart), forwarding to the same
/// [SiteRuntime] methods.
final class _WalkResidency implements ResidencyHost {
  @override
  ResidencyCaps get caps => world.caps;

  @override
  bool flowInFlight(FlowKind kind) => world.activation.inFlight(kind);

  @override
  WarmLimits get warmLimits => world.warmLimits;

  _WalkResidency(this.world);

  final ActivationWorld world;

  @override
  List<WebViewModel> get models => world.sites.models;

  @override
  RuntimeVars<SiteId> get vars => world.sites.vars;

  @override
  WebViewModel siteOf(SiteId id) => world.sites.siteOf(id);

  @override
  Isolation get isolation => world.sites.isolation;

  @override
  NavCapture? beginNavCapture(SiteId site) => switch (world.sites.find(site)) {
    final model? => world.activation.beginNavCapture(model),
    null => null,
  };

  @override
  void noteUnloaded(SiteId site, {required UnloadReason reason}) =>
      world._noteUnloaded(site, reason: reason);

  @override
  SlotIdentities identities() => world.sites.slotIdentities();

  @override
  SiteRetentionPriority priorityOf(int index) =>
      world.sites.retentionPriority(index);

  @override
  ProxyTopology get proxyTopology => ProxyTopology.of(
    binding: switch (world.proxies?.scope) {
      null || WalkScope.session => ProxyBinding.perSite,
      WalkScope.global => ProxyBinding.processWide,
      WalkScope.router => ProxyBinding.routed,
    },
    sharesDefaultSession: world._inDefaultSession,
  );

  @override
  bool get torAvailable => world._torRuntime;
}

/// The page's answers to the tab handlers, minus the widgets: a tab flow's
/// activation is the world's, so the walk sees it as it sees a tap; a
/// rebuild only draws, and the rebind's frame is built at its mark.
final class _WalkTabsHost implements TabsHost {
  _WalkTabsHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  void toast(
    String Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) => world._commit(change);

  @override
  NavCapture? beginNavCapture(WebViewModel model) =>
      world.activation.beginNavCapture(model);

  @override
  void cancelPendingCapture(SiteId siteId) {}


  @override
  void enterFullscreen() {}

  /// Its own flow: it runs beside the handler that asked for it.
  @override
  Future<void> activate(WebViewModel site) =>
      inFlow(flow: world._nextSpawned--, () => world._activate(site));

  @override
  Future<void> saveCurrentIndex() async {}

  @override
  Future<void> saveSelectedWebspace() async {}

  @override
  Future<void> revealSite(WebViewModel model) async {}

  @override
  void offerOpenTab(WebViewModel model, {required TabId tabId}) {}

  /// An input of its own, as the model takes it.
  @override
  Future<void> askAgain(Future<void> Function() input) {
    final work = inFlow(flow: world._nextAsked++, input);
    world._track(work);
    return work;
  }

  @override
  List<DispatchableSite> tabHostsIn(
    WebViewModel owner, {
    required WebViewModel opener,
  }) => [
    for (final m in world.sites.models)
      if (!identical(m, opener) &&
          (identical(m, owner) || world.tabs.mayHost(m, owner: owner)))
        SiteRoute(m),
  ];

  @override
  void noteUnloaded(WebViewModel model, {required String why}) =>
      world._recordUnload(model, why: why);
}

/// The page as an archive sees it: its commits land as the page's
/// `_commitSites` does, after a turn of the page's own queue; a frame is
/// waited for and unmounts what is no longer loaded.
final class _WalkArchiveHost implements ArchiveHost {
  _WalkArchiveHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  void toast(
    String Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) async {
    await world.gate.pace(PlatformCall.siteSetCommit);
    await world._commit(change);
  }

  @override
  SiteSetStage stageSites(SiteDrop drop) => _WalkStage(
    world,
    drop: drop,
    before: () => world._noteRowsAtDrop(overwrite: drop is ArchiveClosed),
  );

  @override
  Future<List<Cookie>> captureCookies(WebViewModel model) async =>
      List.of(model.cookies);

  @override
  Future<void> endOfFrame() async {
    await world.gate.pace(PlatformCall.frame);
    world._unmountGone();
  }
}

/// The page's side of a delete: its commit, the funnel the page runs, and
/// the frame it waits for.
final class _WalkDeletionHost implements SiteDeletionHost {
  _WalkDeletionHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  void toast(
    String Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) async {
    await world.gate.pace(PlatformCall.siteSetCommit);
    world._noteRowsAtDrop(overwrite: false);
    await world._commit(change);
  }

  @override
  SiteSetStage stageSites(SiteDrop drop) => _WalkStage(
    world,
    drop: drop,
    before: () => world._noteRowsAtDrop(overwrite: false),
    landed: world._forgetUnlisted,
  );

  @override
  Future<void> endOfFrame() async {
    await world.gate.pace(PlatformCall.frame);
    world._unmountGone();
  }
}

/// The page's side of an import: its commit, the funnel the page runs, and
/// the frame it waits for; the sites the landing drops stay followed.
final class _WalkImportHost implements SiteImportHost {
  _WalkImportHost(this.world);

  final ActivationWorld world;

  @override
  bool get mounted => world._mount.up;

  @override
  void rebuild() => world._drawn = world.sites.shown;

  @override
  void toast(
    String Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) =>
      throw UnsupportedError('an import lands in its own step');

  @override
  SiteSetStage stageSites(SiteDrop drop) {
    return _WalkStage(
      world,
      drop: drop,
      before: () => world._noteRowsAtDrop(overwrite: false),
      landing: world._noteRowsAtImport,
      landed: world._forgetUnlisted,
    );
  }

  @override
  Future<void> endOfFrame() async {
    await world.gate.pace(PlatformCall.frame);
    world._unmountGone();
  }
}

/// The page's funnel run in parts, behind the platform reply the walk
/// paces: the drop's call waits on it, then the funnel's own preparation.
/// What the walk keeps beside the page follows the landing ([landed]).
final class _WalkStage implements SiteSetStage {
  _WalkStage(
    this.world, {
    required SiteDrop drop,
    required void Function() before,
    void Function()? landing,
    void Function()? landed,
  }) : _inner = world._siteSetCommit.stage(drop),
       _before = before,
       _landing = landing,
       _landed = landed;

  final ActivationWorld world;
  final SiteSetStage _inner;
  final void Function() _before;
  final void Function()? _landing;
  final void Function()? _landed;

  @override
  Future<void> prepare() async {
    await world.gate.pace(PlatformCall.siteSetCommit);
    _before();
    await _inner.prepare();
  }

  @override
  void land({required Commit commit}) {
    _landing?.call();
    _inner.land(commit: commit);
    _landed?.call();
  }

  @override
  Future<void> follow() => _inner.follow();
}

/// A passphrase for every archive, and yes to creating one.
final class _WalkArchivePrompts implements ArchivePrompts {
  const _WalkArchivePrompts();

  @override
  Future<String?> passphrase(PassphrasePurpose purpose) async => 'walk';

  @override
  Future<bool> createArchive() async => true;

  @override
  Future<bool> includeOpenArchives(int count) async => false;
}

/// Stand-in for Argon2id: a pure function of passphrase and salt, in
/// microseconds (archive_test.dart pins the real derivation).
Future<Uint8List> _deriveArchiveKey(
  String passphrase, {
  required Uint8List? salt,
}) {
  final material = Uint8List(32);
  final src = salt ?? Uint8List.fromList(utf8.encode('legacy-salt'));
  for (var i = 0; i < material.length; i++) {
    material[i] = src[i % src.length];
  }
  return ArchiveCrypto.hmac(material, info: passphrase);
}

/// The import store's files, each read waiting on the platform as a disk
/// read does ([ImportStore]).
final class _PacedImports extends MemoryFileStore {
  _PacedImports(this._gate);

  final Gate _gate;

  @override
  Future<String?> readText(String name) async {
    await _gate.pace(PlatformCall.htmlImportRead);
    return super.readText(name);
  }
}
