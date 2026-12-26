// The legacy design with the sidebar chosen: the sidebar takes the drawer's
// place, keeping its header (the logo, the way back, the webspace selector) and
// Add Site, its sites as squares unless the tree is chosen.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/app_behaviour.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/sidebar_arrow_tab.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/widgets/site_drawer.dart';
import 'package:webspace/widgets/site_navigation_frame.dart';
import 'package:webspace/widgets/site_sidebar.dart';

import 'helpers/localized.dart';
import 'helpers/real_app.dart';

Future<void> start(
  WidgetTester tester, {
  Size size = const Size(1200, 900),
  Map<String, Object> prefs = const {},
}) async {
  setViewSize(tester, size: size);
  await pumpRealApp(
    tester,
    sites: [
      WebViewModel(initUrl: 'https://docs.test', name: 'Docs'),
      WebViewModel(initUrl: 'https://mail.test', name: 'Mail'),
    ],
    prefs: {
      'legacyDesign': true,
      'siteNavigation': 'sidebar',
      'sidebarState': 'open',
      ...prefs,
    },
  );
  await openWebspace(tester, name: 'All');
}

Finder inSidebar(Finder matching) =>
    find.descendant(of: find.byType(SiteSidebar).first, matching: matching);

void main() {
  testWidgets('TAB-036: legacy sidebar keeps the header and Add site, squares by '
      'default, no webspaces button in the app bar', (tester) async {
    await start(tester);
    expect(
      find.byType(SiteDrawer),
      findsNothing,
      reason: 'the sidebar replaces the drawer',
    );
    expect(
      inSidebar(find.byType(SiteDrawerHeader)),
      findsOneWidget,
      reason: 'a picked webspace shows the sidebar, as it opened the drawer',
    );
    expect(inSidebar(find.byTooltip('Back to Webspaces')), findsOneWidget);
    expect(inSidebar(find.byType(SidebarSquares)), findsOneWidget);
    expect(inSidebar(find.text('Add Site')), findsOneWidget);

    await tester.longPress(inSidebar(find.text('Mail')));
    await settleRealApp(tester);
    expect(find.text('Delete'), findsOneWidget,
        reason: "a long press gives the site's menu, as the drawer's did");
    await tester.tapAt(const Offset(1100, 850));
    await settleRealApp(tester);

    await tester.tap(inSidebar(find.text('Mail')));
    await settleRealApp(tester);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byIcon(Icons.apps_rounded),
      ),
      findsNothing,
    );
    expect(find.byTooltip('Open navigation menu'), findsNothing);

    await tester.tap(inSidebar(find.byTooltip('Back to Webspaces')));
    await settleRealApp(tester);
    expect(find.byType(WebspacesListScreen), findsOneWidget);
    expect(
      find.byType(SiteSidebar),
      findsNothing,
      reason: 'the webspace list docks no sidebar (TAB-036)',
    );
  });

  testWidgets('TAB-036 a wide window\'s webspace list docks no sidebar and '
      'no rail: a picked webspace shows over the list as the drawer, and a '
      'site picked there docks the sidebar beside the page', (tester) async {
    await start(tester);
    NavigationSurfaces surfaces() => tester
        .widget<SiteNavigationFrame>(find.byType(SiteNavigationFrame))
        .surfaces;
    expect((surfaces().dock, surfaces().float),
        (SidebarDock.none, SidebarFloat.drawer),
        reason: 'over the list, as the phone\'s drawer');
    expect(find.byType(SidebarRail), findsNothing);
    expect(find.byType(WebspacesListScreen), findsOneWidget);

    await tester.tap(inSidebar(find.text('Mail')));
    await settleRealApp(tester);
    await attachWebViews(tester);
    expect((surfaces().dock, surfaces().float),
        (SidebarDock.full, SidebarFloat.none),
        reason: 'a site on screen docks it beside the page');

    await tester.tap(inSidebar(find.byTooltip('Back to Webspaces')));
    await settleRealApp(tester);
    expect(find.byType(WebspacesListScreen), findsOneWidget);
    expect((surfaces().dock, surfaces().float),
        (SidebarDock.none, SidebarFloat.none),
        reason: 'back on the list, nothing docks beside it');
    expect(find.byType(SidebarRail), findsNothing);
  });

  testWidgets('the tree, when chosen, keeps the legacy header (TAB-036)', (tester) async {
    await start(tester, prefs: {'sidebarStyle': 'tree'});
    expect(inSidebar(find.byType(SiteDrawerHeader)), findsOneWidget);
    expect(inSidebar(find.byType(SidebarSquares)), findsNothing);
  });

  testWidgets('NAV-009, TAB-033 on a phone: Back at the start of the page opens the '
      'sidebar over it, as it opened the drawer, and the next Back closes it', (
    tester,
  ) async {
    await start(
      tester,
      size: const Size(360, 740),
      prefs: {'backOpensMenu': true},
    );
    // On a phone the squares show only in the drawer over the page.
    final drawer = find.byType(SidebarSquares);
    expect(drawer, findsOneWidget,
        reason: 'a picked webspace opens the drawer, as it did the old one');
    await tester.tap(inSidebar(find.text('Docs')));
    await settleRealApp(tester);
    await attachWebViews(tester);
    expect(drawer, findsNothing, reason: 'a pick drops it back to the rail');

    // Apple offers no Back opens menu (NAV-009), so Back there opens
    // nothing and the drawer is opened by hand; either way Back closes it.
    final offered = backOpensMenuOffered();
    await pressBack(tester);
    expect(drawer, offered ? findsOneWidget : findsNothing);
    if (!offered) {
      await tester.tap(find.byTooltip('Expand the sidebar'));
      await settleRealApp(tester);
      expect(drawer, findsOneWidget);
    }
    await pressBack(tester);
    expect(drawer, findsNothing);
  });

  testWidgets('TAB-036 on a phone Back to Webspaces closes the sidebar over '
      'the page, as it closed the drawer', (tester) async {
    await start(tester, size: const Size(390, 844));
    final drawer = find.byType(SidebarSquares);
    await tester.tap(inSidebar(find.text('Docs')));
    await settleRealApp(tester);
    await attachWebViews(tester);
    await tester.tap(find.byTooltip('Expand the sidebar'));
    await settleRealApp(tester);
    expect(drawer, findsOneWidget);

    await tester.tap(inSidebar(find.byTooltip('Back to Webspaces')));
    await settleRealApp(tester);
    expect(find.byType(WebspacesListScreen), findsOneWidget);
    expect(drawer, findsNothing,
        reason: 'the webspace list shows, not the sidebar over it');
  });

  testWidgets('TAB-036 a hidden sidebar keeps its arrow tab, never the old '
      'drawer, and the tab brings it back', (tester) async {
    await start(tester);
    await tester.tap(inSidebar(find.text('Mail')));
    await settleRealApp(tester);
    await attachWebViews(tester);
    await tester.tap(find.byTooltip('Collapse to the rail'));
    await settleRealApp(tester);
    await tester.tap(find.byTooltip('Hide the sidebar'));
    await settleRealApp(tester);
    expect(find.byType(SidebarArrowTab), findsOneWidget);
    expect(find.byType(SiteDrawer), findsNothing);
    expect(find.byTooltip('Open navigation menu'), findsNothing,
        reason: 'no drawer button stands in for it');

    await tester.tap(find.byType(SidebarArrowTab));
    await settleRealApp(tester);
    expect(find.byType(SidebarArrowTab), findsNothing);
    expect(find.byType(SidebarRail), findsOneWidget,
        reason: 'back as it was before it was hidden');
  });

  testWidgets('TAB-036 on a phone the sidebar spans the height over the app '
      'bar, its header centred across it', (tester) async {
    await start(tester, size: const Size(390, 844));
    final sidebar = tester.getRect(find.byType(SiteSidebar).first);
    final appBar = tester.getRect(find.byType(AppBar));
    expect(sidebar.top, 0, reason: 'the drawer covers the app bar');
    expect(sidebar.overlaps(appBar), isTrue);
    expect(tester.getCenter(inSidebar(find.byType(SiteDrawerHeader))).dx,
        closeTo(sidebar.center.dx, 1),
        reason: 'the logo and the webspace selector are centred, not pushed '
            'aside by the buttons');
  });
}
