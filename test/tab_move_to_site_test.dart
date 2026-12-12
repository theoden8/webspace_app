import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/tabs_controller.dart';
import 'package:webspace/services/nav_capture.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/site_unload_engine.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/isolations.dart';
import 'helpers/model_fixture.dart';
import 'helpers/paced_state_storage.dart';

/// LIR-025: a tab and its subtree move to another site's tree, each tab
/// running as the site it ran as and keeping its history.

class _Page extends Fake implements TabsHost {
  @override
  bool get mounted => true;

  @override
  void rebuild() {}

  @override
  Future<void> commitSites(SiteSetChange change) async {}

  @override
  void cancelPendingCapture(SiteId siteId) {}

  @override
  NavCapture? beginNavCapture(WebViewModel site) => null;

  @override
  void noteUnloaded(WebViewModel model, {required String why}) {}
}

class _Residency extends Fake implements ResidencyHost {
  @override
  final ProxyTopology proxyTopology = ProxyTopology.of(
    binding: ProxyBinding.perSite,
    sharesDefaultSession: (_) => false,
  );
}

WebViewModel site(String host) =>
    WebViewModel(initUrl: 'https://$host/', name: host);

SiteTab tab(String id, {String? parent, SiteId? host}) => SiteTab(
      id: TabId(id),
      url: 'https://example.com/$id',
      title: id,
      parentId: parent == null ? null : TabId(parent),
      hostSiteId: host,
    );

List<String> titles(WebViewModel m) => [
      for (final row in TabLifecycleEngine.treeOrder(m.tabs))
        '${'  ' * row.depth}${row.tab.title ?? 'first'}',
    ];

void main() {
  late PacedStateStorage files;
  late SiteRuntime sites;
  late TabsController tabs;
  late WebViewModel duck;
  late WebViewModel github;
  late WebViewModel mastodon;

  TabsController controllerOver(List<WebViewModel> models) {
    final lookup = {for (final m in models) m.siteId: m};
    WebViewModel.siteLookup = (id) => lookup[id];
    files = PacedStateStorage();
    sites = SiteRuntime()
      ..isolation = fakeContainers()
      ..applied(SitesLoaded(models));
    return TabsController(sites,
        host: _Page(), navStates: files, residency: _Residency());
  }

  setUp(() {
    duck = site('duckduckgo.com');
    github = site('github.com');
    mastodon = site('mastodon.social');
    duck.setTabs([
      ...duck.tabs,
      tab('r'),
      tab('k', parent: 'r', host: github.siteId),
    ]);
    github.setTabs([...github.tabs, tab('g')]);
  });

  tearDown(() => WebViewModel.siteLookup = null);

  group('LIR-025 — which hosts the moved tabs take', () {
    test('a tab the source ran runs as the source; the destination\'s own is '
        'its own', () {
      expect(
        TabLifecycleEngine.movedHosts(
          [tab('r'), tab('k', host: github.siteId)],
          from: duck.siteId,
          into: github.siteId,
        ),
        {TabId('r'): duck.siteId, TabId('k'): null},
      );
    });

    test('a reopen is a move into the same site', () {
      expect(
        TabLifecycleEngine.movedHosts(
          [tab('r'), tab('k', host: github.siteId)],
          from: duck.siteId,
          into: duck.siteId,
        ),
        {TabId('r'): null, TabId('k'): github.siteId},
      );
    });
  });

  group('LIR-025 — a move through the tab table', () {
    test('a subtree keeps its identities and its histories', () async {
      tabs = controllerOver([duck, github, mastodon]);
      final r = Uint8List.fromList([1]);
      final k = Uint8List.fromList([2]);
      await files.saveState(duck.stateKeyForTab(TabId('r')), state: r);
      await files.saveState(duck.stateKeyForTab(TabId('k')), state: k);

      final moved = await tabs.moveToSite(duck, tabId: TabId('r'), into: mastodon);

      expect(titles(duck), ['first']);
      expect(titles(mastodon), ['first', 'r', '  k']);
      final landedR = mastodon.tabs.firstWhere((t) => t.id == moved);
      final landedK = mastodon.tabs.firstWhere((t) => t.title == 'k');
      expect(landedR.hostSiteId, duck.siteId);
      expect(landedK.hostSiteId, github.siteId);
      expect(landedK.parentId, landedR.id);
      expect(files.files[mastodon.stateKeyForTab(landedR.id)], r);
      expect(files.files[mastodon.stateKeyForTab(landedK.id)], k);
      expect(files.files.containsKey(duck.stateKeyForTab(TabId('r'))), isFalse,
          reason: 'no file outlives the key it was written under');
      expect(tabs.recentlyClosed.closes, isEmpty,
          reason: 'a move is not a close to take back');
      expect(mastodon.activeTabId, isNot(landedR.id),
          reason: 'the moved tabs arrive parked');
    });

    test('a tab hosted by the destination becomes its own', () async {
      tabs = controllerOver([duck, github, mastodon]);
      final moved = await tabs.moveToSite(duck, tabId: TabId('k'), into: github);
      final landed = github.tabs.firstWhere((t) => t.id == moved);
      expect(landed.hostSiteId, isNull);
      expect(landed.parentId, isNull, reason: 'it lands as a root');
      expect(titles(duck), ['first', 'r']);
    });

    test('moving the tab on screen re-binds the source and drops its back '
        'stack', () async {
      duck.setActiveTab(TabId('k'));
      tabs = controllerOver([duck, github, mastodon]);
      await files.saveState(duck.stateKeyForTab(TabId('k')),
          state: Uint8List.fromList([9]));

      final moved = await tabs.moveToSite(duck, tabId: TabId('k'), into: mastodon);

      expect(duck.activeTabId, TabId('r'),
          reason: 'the source lands where a close of the tab would');
      expect(files.files.containsKey(mastodon.stateKeyForTab(moved!)), isFalse,
          reason: 'the file held only what its last capture saved');
    });
  });

  group('LIR-025, TAB-015 — a move placed where a drag dropped it', () {
    test('dropped on the middle of a row, the subtree lands under it',
        () async {
      tabs = controllerOver([duck, github, mastodon]);
      final moved = await tabs.moveToSite(duck,
          tabId: TabId('r'),
          into: github,
          drop: TabDrop.onto(TabId('g'), zone: TabDropZone.into));
      expect(titles(github), ['first', 'g', '  r', '    k']);
      expect(github.tabs.firstWhere((t) => t.id == moved).parentId, TabId('g'));
      expect(titles(duck), ['first']);
    });

    test('dropped on the top of a row, it lands before it', () async {
      tabs = controllerOver([duck, github, mastodon]);
      await tabs.moveToSite(duck,
          tabId: TabId('r'),
          into: github,
          drop: TabDrop.onto(github.tabs.first.id, zone: TabDropZone.before));
      expect(titles(github), ['r', '  k', 'first', 'g']);
    });

    test('a row gone by the time it lands leaves it the last root', () async {
      tabs = controllerOver([duck, github, mastodon]);
      await tabs.moveToSite(duck,
          tabId: TabId('r'),
          into: github,
          drop: TabDrop.onto(TabId('gone'), zone: TabDropZone.into));
      expect(titles(github), ['first', 'g', 'r', '  k']);
    });
  });

  group('LIR-025 — where a move is offered', () {
    test('every other site with tabs that may keep the subtree\'s hosts', () {
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: TabId('r')),
          [github, mastodon]);
    });

    test('never for the site\'s first tab', () {
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: duck.tabs.first.id), isEmpty);
    });

    test('never into an incognito site', () {
      mastodon.incognito = true;
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: TabId('r')), [github]);
    });

    test('an incognito site\'s own tabs move nowhere: it would host them',
        () async {
      duck.incognito = true;
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: TabId('r')), isEmpty);
      expect(await tabs.moveToSite(duck, tabId: TabId('r'), into: mastodon),
          isNull);
      expect(titles(duck), ['first', 'r', '  k']);
    });

    test('a tab hosted by an incognito site moves nowhere but into it', () {
      github.incognito = true;
      duck.setTabs([...duck.tabs, tab('h', host: github.siteId)]);
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: TabId('h')), isEmpty);
    });

    test('never from or into an archive\'s site', () {
      mastodon.isArchiveTier = true;
      tabs = controllerOver([duck, github, mastodon]);
      expect(tabs.moveDestinations(duck, tabId: TabId('r')), [github]);
      duck.isArchiveTier = true;
      expect(tabs.moveDestinations(duck, tabId: TabId('r')), isEmpty);
    });

    test('never on the shared jar', () {
      final lookup = {for (final m in [duck, github, mastodon]) m.siteId: m};
      WebViewModel.siteLookup = (id) => lookup[id];
      sites = SiteRuntime()
        ..isolation = fakeSharedJar()
        ..applied(SitesLoaded([duck, github, mastodon]));
      tabs = TabsController(sites,
          host: _Page(), navStates: PacedStateStorage(), residency: _Residency());
      expect(tabs.moveDestinations(duck, tabId: TabId('r')), isEmpty);
    });
  });
}
