// The tab sidebar in the running app: its three states on a wide window and
// on a phone, each control the design gives it, and the page beside it.

import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show SemanticsAction;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/screens/add_site.dart' show AddSiteLine;
import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/navigation_choices.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/sidebar_arrow_tab.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/site_drawer.dart';
import 'package:webspace/widgets/site_navigation_frame.dart';
import 'package:webspace/widgets/site_sidebar.dart';
import 'package:webspace/widgets/site_strip.dart';
import 'package:webspace/widgets/tab_chips.dart';
import 'package:webspace/widgets/tabs_sheet.dart';

import 'helpers/localized.dart';
import 'helpers/model_fixture.dart';
import 'helpers/real_app.dart';

WebViewModel withTabs(String name, {required List<String> titles}) {
  final url = 'https://${name.toLowerCase()}.test';
  final m = WebViewModel(initUrl: url, name: name);
  m.setTabs([
    SiteTab(id: m.activeTabId, url: url, title: titles.first),
    for (var i = 1; i < titles.length; i++)
      SiteTab(
        id: TabId('${name}t$i'),
        url: '$url/$i',
        title: titles[i],
        parentId: m.activeTabId,
      ),
  ]);
  return m;
}

const wide = Size(1200, 900);
const phone = Size(360, 740);

Future<void> start(
  WidgetTester tester, {
  Size size = wide,
  Map<String, Object> prefs = const {},
}) async {
  setViewSize(tester, size: size);
  await pumpRealApp(
    tester,
    sites: [
      withTabs('Docs', titles: ['Q3 plan', 'Budget 2027']),
      withTabs('Mail', titles: ['Inbox', 'Re: Q3 plan']),
    ],
    prefs: {
      'legacyDesign': false,
      'siteNavigation': 'sidebar',
      'sidebarState': 'open',
      ...prefs,
    },
  );
  await openWebspace(tester, name: 'All');
  await openSiteFromDrawer(tester, name: 'Docs');
}

Finder docked(Type type) => find.descendant(
  of: find.byType(SiteNavigationFrame),
  matching: find.byType(type),
);

/// The frame alone, with reduced motion, its sidebar standing in boxes.
Widget frame(
  SidebarDock dock, {
  SidebarFloat float = SidebarFloat.none,
  VoidCallback? onDismissFloat,
  EdgeBack? edgeBack,
  bool still = true,
  bool arrowTab = false,
  bool closeTab = false,
  ValueChanged<SidebarState>? onSettle,
  VoidCallback? onArrowTap,
  VoidCallback? onHide,
  bool railDocks = true,
}) => localizedApp(
  MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(
      body: SiteNavigationFrame(
        surfaces: (
          strip: false,
          dock: dock,
          float: float,
          arrowTab: arrowTab,
          closeTab: closeTab,
          tabCountButton: false,
          stripButton: false,
        ),
        main: const SizedBox.expand(key: ValueKey('page')),
        panelWidth: 260,
        floatWidth: 260,
        railWidth: 60,
        panel: (width, {required place}) =>
            SizedBox(key: const ValueKey('panel'), width: width),
        rail: const SizedBox(width: 60),
        handleFraction: 0.5,
        revealsOverlay: false,
        onArrowTap: onArrowTap ?? () {},
        onHide: onHide ?? () {},
        railDocks: railDocks,
        onSettle: onSettle ?? (SidebarState _) {},
        onReveal: (bool _) {},
        onDismissFloat: onDismissFloat ?? () {},
        edgeBack: edgeBack,
        onHandleMoved: (double _) {},
        onResize: (double _) {},
      ),
    ),
  ),
);

double arrowOpacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find
          .ancestor(
            of: find.byType(SidebarArrowTab),
            matching: find.byType(Opacity),
          )
          .first,
    )
    .opacity;

void main() {
  testWidgets('TAB-032 wide: open, the collapse button gives the rail, its cross '
      'hides it, and only the arrow tab brings it back', (tester) async {
    await start(tester);
    expect(find.byType(SiteSidebar), findsWidgets);
    expect(
      find.byType(SiteStrip),
      findsNothing,
      reason: 'the strip never shows with the sidebar',
    );
    expect(find.byType(SidebarArrowTab), findsNothing);

    await tester.tap(find.byTooltip('Collapse to the rail').first);
    await settleRealApp(tester);
    expect(find.byType(SidebarRail), findsOneWidget);
    expect(AppPref.sidebarState.value, 'collapsed');
    expect(
      find.byType(SidebarArrowTab),
      findsNothing,
      reason: 'the rail is its own handle',
    );

    await tester.tap(find.byTooltip('Hide the sidebar'));
    await settleRealApp(tester);
    expect(AppPref.sidebarState.value, 'hidden');
    expect(find.byType(SidebarArrowTab), findsOneWidget);

    expect(
      find.byTooltip('Open the tab sidebar'),
      findsNothing,
      reason: 'the arrow tab brings it back; the app bar carries no second '
          'way to the same place',
    );
    await tester.tap(find.byType(SidebarArrowTab));
    await settleRealApp(tester);
    expect(AppPref.sidebarState.value, 'collapsed',
        reason: 'back as it was left');
  });

  testWidgets('TAB-032 wide: the arrow tab brings it back as it was left; a short '
      'pull settles at the rail', (tester) async {
    await start(tester, prefs: {'sidebarState': 'collapsed'});
    await tester.tap(find.byTooltip('Hide the sidebar'));
    await settleRealApp(tester);
    await tester.tap(find.byType(SidebarArrowTab));
    await settleRealApp(tester);
    expect(AppPref.sidebarState.value, 'collapsed');

    await tester.tap(find.byTooltip('Hide the sidebar'));
    await settleRealApp(tester);
    await tester.drag(find.byType(SidebarArrowTab), const Offset(70, 0));
    await settleRealApp(tester);
    expect(AppPref.sidebarState.value, 'collapsed');
  });

  testWidgets('TAB-032 phone: a pull let go short of halfway puts the arrow tab '
      'back on the edge; one let go past it opens the sidebar', (tester) async {
    await start(tester, size: phone, prefs: {'sidebarState': 'hidden'});
    final short = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await short.moveBy(const Offset(30, 0));
    await tester.pump();
    await short.moveBy(const Offset(-40, 0));
    await tester.pump();
    await short.up();
    await settleRealApp(tester);
    expect(AppPref.sidebarState.value, 'hidden');
    expect(find.byType(SidebarArrowTab), findsOneWidget,
        reason: 'the tab outlives the pull it starts');
    expect(find.byType(SiteSidebar), findsNothing,
        reason: 'no sliver of the sidebar is left over the page');
    expect(arrowOpacity(tester), 1);
    expect(tester.getTopLeft(find.byType(SidebarArrowTab)).dx, 0);

    final long = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await long.moveBy(const Offset(30, 0));
    await tester.pump();
    await long.moveBy(const Offset(220, 0));
    await tester.pump();
    await long.up();
    await settleRealApp(tester);
    expect(find.byType(SiteSidebar), findsOneWidget);
  });

  testWidgets('TAB-032 a pull let go past halfway is the drawer from where '
      'the finger left it: it opens the rest of the way, never back from the '
      'edge', (tester) async {
    var float = SidebarFloat.none;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => frame(
          SidebarDock.none,
          still: false,
          float: float,
          arrowTab: float == SidebarFloat.none,
          onSettle: (to) {
            if (to == SidebarState.open) {
              setState(() => float = SidebarFloat.drawer);
            }
          },
        ),
      ),
    );
    final pull = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await pull.moveBy(const Offset(30, 0));
    await tester.pump();
    await pull.moveBy(const Offset(170, 0));
    await tester.pump();
    final panel = find.byKey(const ValueKey('panel'));
    var left = tester.getTopLeft(panel).dx;
    expect(left, lessThan(0), reason: 'the sidebar comes with the finger');

    await pull.up();
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final now = tester.getTopLeft(panel).dx;
      expect(now, greaterThanOrEqualTo(left - 0.5),
          reason: 'frame $i: the drawer goes on from the pull, not back');
      left = now;
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(panel).dx, 0);
  });

  testWidgets('TAB-032 wide: a pull let go past halfway docks the sidebar '
      'from where the finger left it, one sidebar on screen, never a second '
      'opening from the edge (a 9.7-inch iPad held sideways)', (tester) async {
    var dock = SidebarDock.none;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) => frame(
          dock,
          still: false,
          arrowTab: dock == SidebarDock.none,
          onSettle: (to) {
            if (to == SidebarState.open) {
              setState(() => dock = SidebarDock.full);
            }
          },
        ),
      ),
    );
    final panel = find.byKey(const ValueKey('panel'));
    // How far the sidebar reaches over the page: the docked box clips it.
    double reach() {
      final box = find.ancestor(
          of: panel.last, matching: find.byType(AnimatedContainer));
      return box.evaluate().isEmpty
          ? tester.getTopRight(panel.last).dx
          : tester.getSize(box.first).width;
    }

    final pull = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await pull.moveBy(const Offset(30, 0));
    await tester.pump();
    await pull.moveBy(const Offset(170, 0));
    await tester.pump();
    var edge = reach();
    expect(edge, greaterThan(150), reason: 'the sidebar comes with the finger');

    await pull.up();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(panel, findsOneWidget, reason: 'frame $i: one sidebar');
      final now = reach();
      expect(now, greaterThanOrEqualTo(edge - 0.5),
          reason: 'frame $i: the docked sidebar goes on from the pull, '
              'not again from the edge');
      edge = now;
    }
    await tester.pumpAndSettle();
    expect(reach(), 260);
    expect(tester.getTopLeft(panel).dx, 0);
  });

  group('TAB-033 the close tab, where a wide window docks no rail', () {
    Widget docked({required VoidCallback onHide, bool still = true}) => frame(
          SidebarDock.full,
          closeTab: true,
          still: still,
          onHide: onHide,
        );
    final panel = find.byKey(const ValueKey('panel'));
    double reach(WidgetTester tester) => tester.getSize(find
            .ancestor(of: panel, matching: find.byType(AnimatedContainer))
            .first)
        .width;

    testWidgets('sits inside the docked sidebar\'s edge, pointing back, and a '
        'tap hides the sidebar', (tester) async {
      var hides = 0;
      await tester.pumpWidget(docked(onHide: () => hides++));
      final tab = find.byType(SidebarArrowTab);
      expect(tab, findsOneWidget);
      final rect = tester.getRect(tab);
      expect(rect.right, closeTo(260, 0.5), reason: 'inside the edge');
      expect(rect.left, greaterThan(200));
      expect(
          find.descendant(of: tab, matching: find.byIcon(Icons.chevron_left)),
          findsOneWidget);
      await tester.tap(tab);
      expect(hides, 1);
    });

    for (final (what, from) in [
      ('the close tab', 'tab'),
      ('any part of the sidebar', 'panel'),
    ]) {
      testWidgets('a swipe left on $what takes the sidebar in under the '
          'finger; past half it hides, short of it it springs back',
          (tester) async {
        var hides = 0;
        await tester.pumpWidget(docked(onHide: () => hides++, still: false));
        Offset start() => from == 'tab'
            ? tester.getCenter(find.byType(SidebarArrowTab))
            : const Offset(120, 450);
        final short = await tester.startGesture(start());
        await short.moveBy(const Offset(-20, 0));
        await tester.pump();
        await short.moveBy(const Offset(-40, 0));
        await tester.pump();
        expect(reach(tester), inInclusiveRange(260 - 60, 260 - 30),
            reason: 'the sidebar comes in with the finger, less the slop a '
                'drag starts past');
        expect(tester.getTopLeft(find.byKey(const ValueKey('page'))).dx,
            closeTo(260, 0.5),
            reason: 'the page keeps its place while the sidebar slides');
        await short.up();
        await tester.pumpAndSettle();
        expect((hides, reach(tester)), (0, 260), reason: 'springs back');

        final long = await tester.startGesture(start());
        await long.moveBy(const Offset(-20, 0));
        await tester.pump();
        await long.moveBy(const Offset(-160, 0));
        await tester.pump();
        await long.up();
        await tester.pump();
        expect(hides, 1);
      });
    }

    testWidgets('out, in, out: a swipe in slides the sidebar away with the '
        'page left where it is, the page takes the width once it has gone, '
        'and the next pull docks beside the page again', (tester) async {
      var open = true;
      await tester.pumpWidget(StatefulBuilder(
        builder: (context, setState) => frame(
          open ? SidebarDock.full : SidebarDock.none,
          closeTab: open,
          arrowTab: !open,
          still: false,
          railDocks: false,
          onHide: () => setState(() => open = false),
          onArrowTap: () => setState(() => open = true),
          onSettle: (to) => setState(() => open = to == SidebarState.open),
        ),
      ));
      await tester.pumpAndSettle();
      final page = find.byKey(const ValueKey('page'));
      Rect pageRect() => tester.getRect(page);
      final width = tester.getSize(find.byType(Scaffold)).width;

      // The second pull goes past the sidebar's full width, where the dock
      // has nothing left to grow when it lands.
      for (final (round, pullBy) in [(0, 200.0), (1, 480.0), (2, 200.0)]) {
        expect(pageRect().left, closeTo(260, 0.5), reason: 'docked beside');
        expect(pageRect().width, closeTo(width - 260, 0.5));

        final swipe = await tester.startGesture(const Offset(120, 450));
        await swipe.moveBy(const Offset(-20, 0));
        await tester.pump();
        await swipe.moveBy(const Offset(-80, 0));
        await tester.pump();
        expect(reach(tester), lessThan(200), reason: 'the sidebar slides in');
        expect(pageRect().left, closeTo(260, 0.5),
            reason: 'round $round: the page stays while the finger holds');
        await swipe.moveBy(const Offset(-80, 0));
        await swipe.up();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(pageRect().left, closeTo(260, 0.5),
            reason: 'the page waits for the sidebar to go');
        await tester.pumpAndSettle();
        expect(open, isFalse);
        expect((pageRect().left, pageRect().width), (0, width),
            reason: 'round $round: then takes the width, once');

        final pull =
            await tester.startGesture(tester.getCenter(find.byType(SidebarArrowTab)));
        await pull.moveBy(const Offset(20, 0));
        await tester.pump();
        await pull.moveBy(Offset(pullBy, 0));
        await tester.pump();
        await pull.up();
        await tester.pumpAndSettle();
        expect(open, isTrue, reason: 'round $round: the pull opened it');
        expect(pageRect().left, closeTo(260, 0.5),
            reason: 'round $round, a pull of $pullBy: docked beside the page');
      }
      expect(pageRect().left, closeTo(260, 0.5),
          reason: 'out, in, out: docked beside the page, not over it');
      expect(pageRect().width, closeTo(width - 260, 0.5));
    });

    testWidgets('a tap on a site in the sidebar is still a tap', (tester) async {
      var hides = 0;
      await tester.pumpWidget(docked(onHide: () => hides++));
      await tester.tapAt(const Offset(120, 450));
      expect(hides, 0);
    });
  });

  testWidgets('NAV-016 a remote reaches the arrow tab: it takes focus, and '
      'select brings the sidebar back', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
        frame(SidebarDock.none, arrowTab: true, onArrowTap: () => taps++));
    final focus = Focus.of(tester.element(find
        .descendant(
            of: find.byType(SidebarArrowTab),
            matching: find.byType(GestureDetector))
        .first));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('TAB-032 a pull ends with the arrow tab: hidden mid-pull, as '
      'the drawer opening hides it on an iPhone, no sliver of the sidebar is '
      'left when the tab is back', (tester) async {
    await tester.pumpWidget(frame(SidebarDock.none, arrowTab: true));
    final pull = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await pull.moveBy(const Offset(40, 0));
    await tester.pump();
    await pull.moveBy(const Offset(10, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('panel')), findsOneWidget);

    await tester.pumpWidget(frame(SidebarDock.none));
    await pull.up();
    await tester.pumpWidget(frame(SidebarDock.none, arrowTab: true));
    await tester.pump();
    expect(find.byKey(const ValueKey('panel')), findsNothing);
    expect(find.byType(SidebarArrowTab), findsOneWidget);
  });

  testWidgets('TAB-032 the first pull of the arrow tab ends when the finger '
      'lets go: no sliver of the sidebar, the tab back on the edge (BUG-048)', (
    tester,
  ) async {
    await tester.pumpWidget(frame(SidebarDock.none, arrowTab: true));
    final pull = await tester.startGesture(
      tester.getCenter(find.byType(SidebarArrowTab)),
    );
    await pull.moveBy(const Offset(40, 0));
    await tester.pump();
    await pull.moveBy(const Offset(15, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('panel')), findsOneWidget);
    expect(arrowOpacity(tester), 0);

    await pull.up();
    await tester.pump();
    expect(find.byKey(const ValueKey('panel')), findsNothing);
    expect(arrowOpacity(tester), 1);
  });

  testWidgets('squares by default: the site on screen opens its tabs (TAB-034)', (
    tester,
  ) async {
    await start(tester);
    expect(find.byType(SidebarSquares), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(SidebarSquares),
        matching: find.widgetWithText(TabChip, 'Budget 2027'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the tree, when chosen, is the Tabs sheet as the sidebar (TAB-034)', (
    tester,
  ) async {
    await start(tester, prefs: {'sidebarStyle': 'tree'});
    final tree = tester.widget<TabsSheet>(find.byType(TabsSheet).first);
    expect(tree.host, TabsSheetHost.sidebar);
  });

  testWidgets('TAB-034 the tree lists the site on screen first, the rest in '
      'their order', (tester) async {
    await start(tester, prefs: {'sidebarStyle': 'tree'});
    List<String> listed() => [
          for (final s
              in tester.widget<TabsSheet>(find.byType(TabsSheet).first).sites)
            s.model.name,
        ];
    expect(listed(), ['Docs', 'Mail']);
    await tester.tap(find.descendant(
      of: find.byType(TabsSheet).first,
      matching: find.text('Inbox'),
    ));
    await settleRealApp(tester);
    expect(listed(), ['Mail', 'Docs']);
    expect(tester.widget<TabsSheet>(find.byType(TabsSheet).first).currentIndex,
        0);
  });

  testWidgets('TAB-033 phone: the rail stays, expand opens the drawer, a pick drops '
      'back to the rail', (tester) async {
    await start(tester, size: phone);
    expect(find.byType(SidebarSquares), findsNothing,
        reason: 'a phone starts at the rail');
    expect(tester.getSize(find.byType(SidebarRail)).width, 52);

    await tester.tap(find.byTooltip('Expand the sidebar'));
    await settleRealApp(tester);
    expect(find.byType(SidebarSquares), findsOneWidget);
    await tester.tap(find.widgetWithText(TabChip, 'Budget 2027').last);
    await settleRealApp(tester);
    expect(find.byType(SidebarSquares), findsNothing);
    expect(find.byType(SidebarRail), findsOneWidget);
    expect(appSite('Docs').activeTabId, TabId('Docst1'));
  });

  testWidgets('TAB-033 phone: the scrim under the drawer answers a screen '
      'reader as putting it away', (tester) async {
    final semantics = tester.ensureSemantics();
    await start(tester, size: phone);
    await tester.tap(find.byTooltip('Expand the sidebar'));
    await settleRealApp(tester);
    expect(find.byType(SidebarSquares), findsOneWidget);
    tester.semantics.performAction(
        find.semantics.byLabel('Dismiss'), SemanticsAction.tap);
    await settleRealApp(tester);
    expect(find.byType(SidebarSquares), findsNothing);
    expect(find.byType(SidebarRail), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('TAB-036 phone: Back to Webspaces puts the drawer away, so '
      'the next site opens at the rail', (tester) async {
    await start(tester, size: phone);
    await tester.tap(find.byTooltip('Expand the sidebar'));
    await settleRealApp(tester);
    await tester.tap(find.descendant(
      of: find.byType(SiteSidebar),
      matching: find.byTooltip('Back to Webspaces'),
    ));
    await settleRealApp(tester);
    expect(find.byType(SiteSidebar), findsNothing);

    await openSiteFromDrawer(tester, name: 'Mail');
    expect(find.byType(SidebarSquares), findsNothing,
        reason: 'the drawer went with the page it was over');
    expect(find.byType(SidebarRail), findsOneWidget);
  });

  testWidgets('EDIT-012 Add Site in the sidebar starts in the webspace it '
      'lists', (tester) async {
    final docs = withTabs('Docs', titles: ['Q3 plan']);
    final work = Webspace(name: 'Work', siteIds: [docs.siteId]);
    final personal = Webspace(name: 'Personal', siteIds: []);
    setViewSize(tester, size: wide);
    await pumpRealApp(
      tester,
      sites: [docs],
      webspaces: [work, personal],
      prefs: {
        'legacyDesign': false,
        'siteNavigation': 'sidebar',
        'sidebarState': 'open',
      },
    );
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
    await tester.tap(find.descendant(
      of: find.byType(SiteSidebar),
      matching: find.text('Add Site'),
    ));
    await settleRealApp(tester);
    expect(docked(SiteSidebar), findsWidgets,
        reason: 'a wide window\'s sidebar covers no part of the line');
    expect(find.byType(SidebarRail), findsNothing);
    await tester.enterText(
      find.descendant(
        of: find.byType(AddSiteLine),
        matching: find.byType(TextField),
      ),
      'notes.test',
    );
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settleRealApp(tester);
    final saved = {
      for (final raw in (await SharedPreferences.getInstance())
          .getStringList('webspaces')!)
        Webspace.fromJson(jsonDecode(raw) as Map<String, dynamic>),
    };
    final added = saved.singleWhere((w) => w.id == work.id).siteIds
      ..remove(docs.siteId);
    expect(added, hasLength(1),
        reason: 'the site joins the webspace it was added from');
    expect(saved.singleWhere((w) => w.id == personal.id).siteIds, isEmpty);
  });

  testWidgets('EDIT-014, TAB-036 the add-site line docks no rail, on the '
      'webspace list or over a site, and changes no sidebar state',
      (tester) async {
    final docs = withTabs('Docs', titles: ['Q3 plan']);
    final work = Webspace(name: 'Work', siteIds: [docs.siteId]);
    setViewSize(tester, size: phone);
    await pumpRealApp(
      tester,
      sites: [docs],
      webspaces: [work],
      prefs: {'siteNavigation': 'sidebar', 'sidebarState': 'hidden'},
    );
    await openWebspace(tester, name: 'Work');
    await AppPref.sidebarState.set('hidden');
    await settleRealApp(tester);
    expect(find.byType(SidebarRail), findsNothing);

    for (final state in ['hidden', 'collapsed', 'open']) {
      await AppPref.sidebarState.set(state);
      await tester.tap(find.byType(FloatingActionButton));
      await settleRealApp(tester);
      expect(find.byType(AddSiteLine), findsOneWidget);
      expect(find.byType(SidebarRail), findsNothing,
          reason: 'no rail on the webspace list with the line open ($state)');
      expect(AppPref.sidebarState.value, state);

      await tester.tap(find.byTooltip('Cancel'));
      await settleRealApp(tester);
      expect(find.byType(AddSiteLine), findsNothing);
      expect(find.byType(SidebarRail), findsNothing, reason: state);
    }
  });

  testWidgets('TAB-033: a narrow window shows the rail and keeps the state; '
      'widening opens it again', (tester) async {
    await start(tester);
    setViewSize(tester, size: phone);
    await settleRealApp(tester);
    expect(find.byType(SidebarRail), findsOneWidget);
    expect(docked(SidebarSquares), findsNothing);
    expect(AppPref.sidebarState.value, 'open');
    setViewSize(tester, size: wide);
    await settleRealApp(tester);
    expect(docked(SidebarSquares), findsOneWidget);
  });

  testWidgets('TAB-031, TAB-034: the squares follow a switch; the site on '
      'screen shows its tabs', (tester) async {
    await start(tester);
    Finder square(String name) => find.descendant(
        of: find.byType(SidebarSquares), matching: find.text(name));
    await tester.tap(square('Docs'));
    await settleRealApp(tester);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsNothing,
        reason: 'a second tap closes them');
    await tester.tap(square('Mail'));
    await settleRealApp(tester);
    await tester.tap(square('Docs'));
    await settleRealApp(tester);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsOneWidget);
  });

  testWidgets('TAB-034 squares show one site\'s tabs at a time, on a wide '
      'window too: opening Mail\'s folds Docs\'', (tester) async {
    await start(tester);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsOneWidget);
    await tester.tap(find.byTooltip("Show Mail's tabs"));
    await settleRealApp(tester);
    expect(find.widgetWithText(TabChip, 'Inbox'), findsOneWidget);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsNothing,
        reason: 'opening one site\'s tabs folds the other\'s');
    await tester.tap(find.byTooltip("Show Docs's tabs"));
    await settleRealApp(tester);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsOneWidget);
    expect(find.widgetWithText(TabChip, 'Inbox'), findsNothing);
  });

  testWidgets('TAB-031 the strip on a wide window keeps several sites\' tabs '
      'open', (tester) async {
    await start(tester, prefs: {'siteNavigation': 'strip'});
    await tester.tap(find.byTooltip("Show Mail's tabs"));
    await settleRealApp(tester);
    expect(find.widgetWithText(TabChip, 'Inbox'), findsOneWidget);
    expect(find.widgetWithText(TabChip, 'Budget 2027'), findsOneWidget);
  });

  testWidgets('the edge resizes it on release, within 200 to 420 (TAB-032)', (
    tester,
  ) async {
    await start(tester);
    final sidebar = docked(SiteSidebar).first;
    final edge = tester.getTopRight(sidebar) + const Offset(-3, 300);
    await tester.dragFrom(edge, const Offset(40, 0));
    await settleRealApp(tester);
    expect(AppPref.sidebarWidth.value, 300);
    await tester.dragFrom(edge + const Offset(40, 0), const Offset(400, 0));
    await settleRealApp(tester);
    expect(AppPref.sidebarWidth.value, 420);
  });

  testWidgets('a screen reader widens and narrows it through the edge\'s '
      'scroll actions, as a drag does (TAB-032)', (tester) async {
    final semantics = tester.ensureSemantics();
    await start(tester);
    final edge = find.semantics.byLabel('Drag to resize the sidebar');
    final before = AppPref.sidebarWidth.value;
    tester.semantics.performAction(edge, SemanticsAction.scrollRight);
    await settleRealApp(tester);
    final wider = AppPref.sidebarWidth.value;
    expect(wider, greaterThan(before));
    expect(tester.getSize(docked(SiteSidebar).first).width, wider);
    tester.semantics.performAction(edge, SemanticsAction.scrollLeft);
    await settleRealApp(tester);
    expect(AppPref.sidebarWidth.value, lessThan(wider));
    semantics.dispose();
  });

  testWidgets('TAB-037 the rail always opens on hover, with no switch, and '
      'the sidebar it opens carries no button to put it away: the rail beside '
      'it has its own', (tester) async {
    await start(tester, prefs: {'sidebarState': 'collapsed'});
    expect(find.byType(SiteSidebar), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(Offset(20, tester.getCenter(find.byType(SidebarRail)).dy));
    await settleRealApp(tester);
    final flyout = find.byType(SiteSidebar);
    expect(flyout, findsOneWidget);
    for (final tip in ['Collapse to the rail', 'Put the sidebar away']) {
      expect(find.descendant(of: flyout, matching: find.byTooltip(tip)),
          findsNothing, reason: tip);
    }
  });

  testWidgets('TAB-037 expand on hover: the rail opens over the page while the '
      'pointer rests on it', (tester) async {
    await tester.pumpWidget(frame(SidebarDock.rail));
    expect(find.byKey(const ValueKey('panel')), findsNothing);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(600, 300));
    await mouse.moveTo(const Offset(20, 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('page'))).dx,
      60,
      reason: 'over the page, which keeps its width',
    );
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('panel'))).dx,
      60,
      reason: 'beside the rail, whose own controls (its cross among them) '
          'stay where the pointer can reach them',
    );
    await mouse.moveTo(const Offset(30, 580));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel')), findsOneWidget,
        reason: 'still on the rail');
    await mouse.moveTo(const Offset(200, 300));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('panel')),
      findsOneWidget,
      reason: 'still on the open sidebar',
    );
    await mouse.moveTo(const Offset(600, 300));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('panel')), findsNothing);
  });

  testWidgets('TAB-033 the page follows a swipe from the screen edge over the '
      'docked rail, goes back past a third of its width or on a fling, and '
      'springs back otherwise; elsewhere on the rail it is no swipe', (
    tester,
  ) async {
    var back = 0;
    await tester.pumpWidget(frame(
      SidebarDock.rail,
      edgeBack: EdgeBack(canGoBack: () async => true, goBack: () => back++),
    ));
    final page = find.byKey(const ValueKey('page'));
    double pageLeft() => tester.getTopLeft(page).dx;
    expect(pageLeft(), 60);

    final drag = await tester.startGesture(const Offset(4, 300));
    await drag.moveBy(const Offset(30, 0));
    await drag.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(pageLeft(), greaterThan(60 + 90), reason: 'it follows the finger');
    await drag.up();
    await tester.pumpAndSettle();
    expect(back, 0, reason: 'short of a third of the page');
    expect(pageLeft(), 60, reason: 'it springs back');

    await tester.dragFrom(const Offset(4, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(back, 1);
    expect(pageLeft(), 60);

    await tester.flingFrom(const Offset(4, 300), const Offset(80, 0), 1000);
    await tester.pumpAndSettle();
    expect(back, 2, reason: 'a fling goes back');

    await tester.dragFrom(const Offset(40, 300), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(back, 2, reason: 'not from the edge');
    expect(pageLeft(), 60);

    await tester.tapAt(const Offset(4, 300));
    await tester.pumpAndSettle();
    expect(back, 2, reason: 'a tap is the rail\'s');
  });

  testWidgets('TAB-033 at the start of the history the page gives a little '
      'and goes nowhere', (tester) async {
    var back = 0;
    await tester.pumpWidget(frame(
      SidebarDock.rail,
      edgeBack: EdgeBack(canGoBack: () async => false, goBack: () => back++),
    ));
    final page = find.byKey(const ValueKey('page'));
    final drag = await tester.startGesture(const Offset(4, 300));
    await drag.moveBy(const Offset(30, 0));
    await tester.pump();
    await drag.moveBy(const Offset(270, 0));
    await tester.pump();
    final left = tester.getTopLeft(page).dx;
    expect(left, greaterThan(60));
    expect(left, lessThan(60 + 120));
    await drag.up();
    await tester.pumpAndSettle();
    expect(back, 0);
    expect(tester.getTopLeft(page).dx, 60);
  });

  testWidgets('TAB-033 the drawer closes into the rail and opens out of it, '
      'at the screen\'s edge, never sliding off it', (tester) async {
    final drawer = find.byKey(const ValueKey('panel'));
    Rect shown() => tester.getRect(
      find.ancestor(of: drawer, matching: find.byType(ClipRect)).first,
    );
    await tester.pumpWidget(frame(
      SidebarDock.rail,
      float: SidebarFloat.drawer,
      still: false,
    ));
    await tester.pumpAndSettle();
    expect(shown().width, 260);

    await tester.pumpWidget(frame(SidebarDock.rail, still: false));
    await tester.pump(const Duration(milliseconds: 125));
    expect(shown().left, 0);
    expect(shown().width, inExclusiveRange(60, 260));
    await tester.pumpAndSettle();
    expect(drawer, findsNothing);

    await tester.pumpWidget(frame(
      SidebarDock.rail,
      float: SidebarFloat.drawer,
      still: false,
    ));
    await tester.pump(const Duration(milliseconds: 125));
    expect(shown().left, 0);
    expect(shown().width, inExclusiveRange(60, 260));
    await tester.pumpAndSettle();
    expect(shown().width, 260);
  });

  testWidgets('TAB-033 a swipe left puts the drawer away; a short one does '
      'not', (tester) async {
    var dismissed = 0;
    await tester.pumpWidget(frame(
      SidebarDock.rail,
      float: SidebarFloat.drawer,
      onDismissFloat: () => dismissed++,
    ));
    final drawer = find.byKey(const ValueKey('panel'));
    expect(drawer, findsOneWidget);

    await tester.drag(drawer, const Offset(-30, 0));
    await tester.pumpAndSettle();
    expect(dismissed, 0, reason: 'a short drag springs back');
    expect(tester.getTopLeft(drawer).dx, 0);

    await tester.drag(drawer, const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(dismissed, 1);

    await tester.fling(drawer, const Offset(-60, 0), 1200);
    await tester.pumpAndSettle();
    expect(dismissed, 2, reason: 'a quick flick is enough');
  });

  testWidgets('with reduced motion the page takes its width at once (TAB-035)', (
    tester,
  ) async {
    await tester.pumpWidget(frame(SidebarDock.full));
    expect(tester.getTopLeft(find.byKey(const ValueKey('page'))).dx, 260);
    await tester.pumpWidget(frame(SidebarDock.rail));
    await tester.pump();
    expect(tester.getTopLeft(find.byKey(const ValueKey('page'))).dx, 60);
  });

  testWidgets('TAB-036 the library design\'s sidebar is the legacy one: the '
      'logo, the webspace selector and Add Site', (tester) async {
    await start(tester);
    Finder inSidebar(Finder matching) => find.descendant(
        of: docked(SiteSidebar).first, matching: matching);
    expect(inSidebar(find.byType(SiteDrawerHeader)), findsOneWidget);
    expect(inSidebar(find.byTooltip('Back to Webspaces')), findsOneWidget);
    expect(inSidebar(find.byTooltip('Choose webspace')), findsOneWidget);
    expect(inSidebar(find.text('Add Site')), findsOneWidget);
  });

  group('LIR-025 the squares: a tab chip dragged onto another site', () {
    Future<void> dragChip(WidgetTester tester,
        {required String chip, required Finder onto}) async {
      final from = tester.getCenter(find.descendant(
          of: docked(SidebarSquares), matching: find.text(chip)));
      final to = tester.getCenter(onto);
      final gesture = await tester.startGesture(from);
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      for (var i = 1; i <= 10; i++) {
        await gesture.moveTo(Offset.lerp(from, to, i / 10)!);
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await settleRealApp(tester);
    }

    Finder square(String name) => find.descendant(
        of: docked(SidebarSquares), matching: find.text(name));

    testWidgets('onto its square moves the tab there as its last root',
        (tester) async {
      await start(tester);
      await dragChip(tester, chip: 'Budget 2027', onto: square('Mail'));
      expect(appSite('Docs').tabs.map((t) => t.title), ['Q3 plan']);
      expect(appSite('Mail').tabs.map((t) => t.title),
          ['Inbox', 'Re: Q3 plan', 'Budget 2027']);
      expect(appSite('Mail').tabs.last.parentId, isNull);
      expect(find.text('Moved to Mail'), findsOneWidget);
    });

    testWidgets('a site\'s first tab, which never moves, stays', (tester) async {
      await start(tester);
      await dragChip(tester, chip: 'Q3 plan', onto: square('Mail'));
      expect(appSite('Docs').tabs.map((t) => t.title),
          ['Q3 plan', 'Budget 2027']);
      expect(appSite('Mail').tabs, hasLength(2));
    });

    testWidgets('onto its own site moves nothing', (tester) async {
      await start(tester);
      await dragChip(tester, chip: 'Budget 2027', onto: square('Docs'));
      expect(appSite('Docs').tabs.map((t) => t.title),
          ['Q3 plan', 'Budget 2027']);
      expect(appSite('Mail').tabs, hasLength(2));
    });
  });
}
