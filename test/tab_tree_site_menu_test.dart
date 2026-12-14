// The tab tree's rows: a long press, or a secondary click, on a tab's close
// button opens its site's menu (the one the squares and the drawer open,
// which deletes the site), and moving a tab to another site is a drag or a
// screen reader's action, with no button on the row (TAB-034, LIR-025).

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/tabs_sheet.dart';

import 'helpers/localized.dart';
import 'helpers/semantics_actions.dart';
import 'helpers/tab_chain.dart';

void main() {
  late WebViewModel docs, mail;
  final menus = <(WebViewModel, Offset)>[];
  final moves = <WebViewModel>[];

  setUp(() {
    docs = siteWithChain('Docs',
        urls: ['https://docs.test/a', 'https://docs.test/b']);
    mail = siteWithChain('Mail',
        urls: ['https://mail.test/a', 'https://mail.test/b']);
    menus.clear();
    moves.clear();
  });

  Future<void> pump(WidgetTester tester) async {
    setViewSize(tester, size: const Size(320, 900));
    final sites = [
      TabsSheetSite(model: docs, isCurrent: true, isLoaded: true, tabsOn: true),
      TabsSheetSite(model: mail, isCurrent: false, isLoaded: false, tabsOn: true),
    ];
    final listing = (sites: sites, wayBack: null);
    await pumpLocalized(tester,
        home: Scaffold(
          body: TabsSheet(
            host: TabsSheetHost.sidebar,
            sites: sites,
            currentIndex: 0,
            onOpenTab: (_, {required tabId}) {},
            onNewTab: (_) {},
            onCloseTab: (_, {required tabId}) async =>
                (listing: listing, kept: null),
            onCloseSubtree: (_, {required tabId}) async =>
                (listing: listing, kept: null),
            moveTo: (
              sites: (site, {required tabId}) =>
                  [if (site != mail) mail else docs],
              run: (site, {required tabId, required into, required drop}) async {
                moves.add(into);
                return listing;
              },
            ),
            onSiteMenu: (context, {required site, required position}) =>
                menus.add((site, position)),
          ),
        ));
    await tester.pump();
  }

  /// The close button on [url]'s row: the one level with its text.
  Offset closeOf(WidgetTester tester, {required String url}) {
    final y = tester.getCenter(find.text(url)).dy;
    return find
        .byTooltip('Close tab')
        .evaluate()
        .map((e) => tester.getCenter(find.byWidget(e.widget)))
        .reduce((a, b) => (a.dy - y).abs() < (b.dy - y).abs() ? a : b);
  }

  testWidgets('TAB-034 a long press on a tab\'s close button opens its '
      'site\'s menu, not a close', (tester) async {
    await pump(tester);
    await tester.longPressAt(closeOf(tester, url: 'https://mail.test/b'));
    await tester.pumpAndSettle();
    expect(menus.map((m) => m.$1), [mail]);
    expect(find.text('https://mail.test/b'), findsOneWidget,
        reason: 'the tab is still there');
    final handle = tester.ensureSemantics();
    expect(find.semantics.byPredicate((n) => n.tooltip == 'Close tab'),
        findsWidgets, reason: 'a screen reader still hears what it closes');
    handle.dispose();
  });

  testWidgets('TAB-034 a secondary click on a tab\'s close button opens its '
      'site\'s menu where it was clicked', (tester) async {
    await pump(tester);
    final at = closeOf(tester, url: 'https://docs.test/b');
    await tester.tapAt(at, buttons: kSecondaryButton);
    await tester.pumpAndSettle();
    expect(menus.single.$1, docs);
    expect(menus.single.$2, at);
  });

  testWidgets('LIR-025 a tab row has no move button; a screen reader still '
      'moves it to another site', (tester) async {
    await pump(tester);
    expect(find.byTooltip('Move to site…'), findsNothing);
    expect(find.byIcon(Icons.drive_file_move_outline), findsNothing);
    final handle = tester.ensureSemantics();
    expect(
        find.semantics
            .byPredicate((n) => customActionLabels(n).contains('Move to site…')),
        findsWidgets);
    handle.dispose();
  });
}
