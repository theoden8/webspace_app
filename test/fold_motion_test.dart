// What opens under a heading grows out of it and shrinks back into it
// (TAB-034, A11Y-011): a site's tabs in the tree, the tabs opened from a
// tab, and a square's open panel; at once while motion is reduced.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/open_sites.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/tab_chips.dart';
import 'package:webspace/widgets/tabs_sheet.dart';

import 'helpers/localized.dart';
import 'helpers/model_fixture.dart';
import 'helpers/tab_chain.dart';

Widget reduced(Widget child, {required bool on}) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: on),
        child: child,
      ),
    );

Future<void> pumpTree(WidgetTester tester,
    {required WebViewModel site, required bool reduce}) async {
  setViewSize(tester, size: const Size(320, 900));
  final sites = [
    TabsSheetSite(model: site, isCurrent: true, isLoaded: true, tabsOn: true),
  ];
  await pumpLocalized(tester,
      home: reduced(
        on: reduce,
        Scaffold(
          body: TabsSheet(
            host: TabsSheetHost.sidebar,
            sites: sites,
            currentIndex: 0,
            onOpenTab: (_, {required tabId}) {},
            onNewTab: (_) {},
            onCloseTab: (_, {required tabId}) async =>
                (listing: (sites: sites, wayBack: null), kept: null),
            onCloseSubtree: (_, {required tabId}) async =>
                (listing: (sites: sites, wayBack: null), kept: null),
          ),
        ),
      ));
  await tester.pump();
}

/// After [tap], whether [target] is still there partway and gone or there
/// once settled.
Future<void> expectMoves(WidgetTester tester,
    {required Future<void> Function() tap,
    required Finder target,
    required bool shows,
    required bool reduce}) async {
  await tap();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  expect(target, !reduce || shows ? findsWidgets : findsNothing,
      reason: reduce ? 'at once' : 'on its way, either way');
  await tester.pumpAndSettle();
  expect(target, shows ? findsWidgets : findsNothing);
}

void main() {
  for (final reduce in [false, true]) {
    testWidgets('TAB-034 A11Y-011 reduced $reduce: a site\'s tabs shrink into '
        'its heading and grow back out', (tester) async {
      final docs = siteWithChain('Docs',
          urls: ['https://docs.test/a', 'https://docs.test/b']);
      await pumpTree(tester, site: docs, reduce: reduce);
      final heading = find.textContaining('Docs ·');
      final tab = find.text('https://docs.test/b');
      await expectMoves(tester,
          tap: () => tester.tap(heading),
          target: tab,
          shows: false,
          reduce: reduce);
      await expectMoves(tester,
          tap: () => tester.tap(heading),
          target: tab,
          shows: true,
          reduce: reduce);
    });

    testWidgets('TAB-034 A11Y-011 reduced $reduce: the tabs opened from a tab '
        'shrink into it and grow back out', (tester) async {
      final docs = siteWithChain('Docs', urls: [
        'https://docs.test/a',
        'https://docs.test/b',
        'https://docs.test/c',
      ]);
      await pumpTree(tester, site: docs, reduce: reduce);
      final child = find.text('https://docs.test/c');
      await expectMoves(tester,
          tap: () => tester.tap(
              find.byTooltip('Hide the tabs opened from this one').first),
          target: child,
          shows: false,
          reduce: reduce);
      await expectMoves(tester,
          tap: () => tester.tap(
              find.byTooltip('Show the tabs opened from this one').first),
          target: child,
          shows: true,
          reduce: reduce);
    });

    testWidgets('TAB-034 A11Y-011 reduced $reduce: a square\'s tabs fold away '
        'and open again under it', (tester) async {
      final site = WebViewModel(initUrl: 'https://a.test', name: 'A');
      site.setTabs([
        SiteTab(id: site.activeTabId, url: site.initUrl, title: 'One'),
        SiteTab(id: TabId('At1'), url: 'https://a.test/1', title: 'Two'),
      ]);
      var open = const OpenSites();
      late StateSetter set;
      await tester.pumpWidget(localizedApp(reduced(
        on: reduce,
        Scaffold(
          body: SizedBox(
            width: 290,
            height: 600,
            child: StatefulBuilder(builder: (context, setState) {
              set = setState;
              return SidebarSquares(
                sites: [site],
                current: site,
                open: open,
                onSquare: (_) {},
                onToggleOpen: (_) {},
                actions: (
                  open: (_, {required tabId}) {},
                  close: (_, {required tabId}) {},
                  add: (_) {},
                ),
                onMenu: (_, {required site, required position}) {},
              );
            }),
          ),
        ),
      )));
      final chip = find.widgetWithText(TabChip, 'Two');
      expect(chip, findsOneWidget);
      void toggle() => set(() =>
          open = open.toggle(site.siteId, current: site.siteId, single: true));
      await expectMoves(tester,
          tap: () async => toggle(),
          target: chip,
          shows: false,
          reduce: reduce);
      await expectMoves(tester,
          tap: () async => toggle(),
          target: chip,
          shows: true,
          reduce: reduce);
    });
  }
}
