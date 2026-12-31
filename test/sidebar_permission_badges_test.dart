import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/add_site.dart' show UnifiedFaviconImage;
import 'package:webspace/services/open_sites.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/settings/capture.dart';
import 'package:webspace/settings/location.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/site_permission_badges.dart';
import 'package:webspace/widgets/tabs_sheet.dart';

import 'helpers/localized.dart';
import 'helpers/model_fixture.dart';

/// PERMBADGE-006: the sidebar took the drawer's place without its badges
/// (#1335), so a user could no longer see which sites hold a grant. Each view
/// it has names every grant, in its own room.
enum _View {
  tree(width: 240),
  treeWithTabs(width: 240),
  drawerTree(width: 300),
  wideSquare(width: 240),
  squares(width: 240),
  rail(width: 60);

  const _View({required this.width});

  final double width;

  int get tabs => this == treeWithTabs ? 2 : 1;

  Widget of(List<WebViewModel> sites) => switch (this) {
    tree || treeWithTabs => _tree(sites, host: TabsSheetHost.sidebar),
    drawerTree => _tree(sites, host: TabsSheetHost.drawer),
    wideSquare || squares => SidebarSquares(
      sites: sites,
      current: null,
      open: const OpenSites(),
      onSquare: (_) {},
      onToggleOpen: (_) {},
      actions: (
        open: (_, {required tabId}) {},
        close: (_, {required tabId}) {},
        add: (_) {},
      ),
      onMenu: (_, {required site, required position}) {},
    ),
    rail => SidebarRail(
      sites: sites,
      current: null,
      width: width,
      onOpen: (_) {},
      onOpenTab: (_, {required tabId}) {},
      onExpand: () {},
      onHide: () {},
    ),
  };

  /// Short enough that the squares take three columns, else room for all.
  double get height => this == squares ? 90 : 500;
}

Widget _tree(List<WebViewModel> models, {required TabsSheetHost host}) {
  final sites = [
    for (final m in models)
      TabsSheetSite(
        model: m,
        isCurrent: false,
        isLoaded: false,
        inView: true,
        tabsOn: true,
      ),
  ];
  Future<TabsSheetClosed> close(WebViewModel _, {required TabId tabId}) async =>
      (listing: (sites: sites, wayBack: null), kept: null);
  return TabsSheet(
    host: host,
    sites: sites,
    currentIndex: -1,
    title: 'All',
    onOpenTab: (_, {required tabId}) {},
    onNewTab: (_) {},
    onCloseTab: close,
    onCloseSubtree: close,
  );
}

WebViewModel _site(String name, {required int tabs}) {
  final site = WebViewModel(initUrl: 'https://${name.toLowerCase()}.test', name: name);
  if (tabs > 1) {
    site.setTabs([
      ...site.tabs,
      for (var i = 1; i < tabs; i++)
        SiteTab(id: TabId('t$i'), url: 'https://${name.toLowerCase()}.test/$i'),
    ]);
  }
  return site;
}

void _grantAll(WebViewModel site) => site
  ..locationMode = LocationMode.live
  ..captures = const CaptureGrants(
    camera: (mode: CameraAccessMode.real, source: null),
    microphone: (mode: MicrophoneAccessMode.real, source: null),
    screenShare: (mode: ScreenShareMode.real, source: null),
  )
  ..notificationsEnabled = true
  ..backgroundAudioEnabled = true;

void main() {
  Future<void> pump(WidgetTester tester,
      {required _View view, required List<WebViewModel> sites}) async {
    await pumpLocalized(tester,
        size: const Size(400, 600),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
                width: view.width, height: view.height, child: view.of(sites)),
          ),
        ));
    await tester.pumpAndSettle();
  }

  final badges = find.byType(SitePermissionBadges);
  Finder drawn() => find.descendant(of: badges, matching: find.byType(Icon));

  for (final view in _View.values) {
    testWidgets('PERMBADGE-006: the ${view.name} view badges a notification '
        'grant, and only on the site that holds it', (tester) async {
      final sites = [
        _site('Chat', tabs: view.tabs)..notificationsEnabled = true,
        _site('Plain', tabs: view.tabs),
        _site('Other', tabs: view.tabs),
      ];
      await pump(tester, view: view, sites: sites);

      expect(badges, findsNWidgets(3));
      expect(find.descendant(of: badges.at(0), matching: find.byIcon(Icons.notifications)),
          findsOneWidget);
      expect(drawn(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PERMBADGE-006: the ${view.name} view has room for every '
        'grant', (tester) async {
      final sites = [
        for (final name in ['Chat', 'Plain', 'Other'])
          _site(name, tabs: view.tabs),
      ];
      await pump(tester, view: view, sites: sites);
      final plain = tester.getRect(find.byType(UnifiedFaviconImage).first);

      _grantAll(sites.first);
      await pump(tester, view: view, sites: sites);
      expect(tester.takeException(), isNull);
      final held = sitePermissionBadges(sites.first);
      expect(drawn(), findsNWidgets(held.length));
      expect(held.length, greaterThanOrEqualTo(6));
      expect(tester.getRect(find.byType(UnifiedFaviconImage).first).left, plain.left);
      for (final icon in drawn().evaluate()) {
        final at = tester.getRect(find.byWidget(icon.widget));
        expect(at.left, greaterThanOrEqualTo(0));
        expect(at.right, lessThanOrEqualTo(view.width));
      }
    });
  }
}
