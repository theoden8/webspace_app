// WEBSPACE-023: the Drawer design's webspace list searches the webspaces and
// the sites, and lays the webspaces out as a List or Automatic.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/library_layout.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/corner_menu.dart';
import 'package:webspace/widgets/launcher_slot.dart';
import 'package:webspace/widgets/library_level.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/webspace_card.dart';

import 'helpers/localized.dart';

/// Whether two webspace cards share a row: Automatic has packed them.
/// The corner dots of the packed webspace named [name].
Finder dotsOf(String name) => find.descendant(
  of: find.ancestor(of: find.text(name), matching: find.byType(LauncherSlot)),
  matching: find.byType(CornerMenu),
);

bool sideBySide(WidgetTester tester) {
  final tops = [
    for (final e in find.byType(Card).evaluate())
      tester.getTopLeft(find.byElementPredicate((x) => x == e)).dy,
  ];
  return tops.toSet().length < tops.length;
}

void main() {
  late WebViewModel? opened;
  late Webspace? selected;
  late Webspace? edited;
  late ({int from, int newIndex})? moved;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    opened = null;
    selected = null;
    edited = null;
    moved = null;
    addTearDown(
      () => AppPref.libraryWebspaceLayout.debugValue =
          AppPref.libraryWebspaceLayout.fallback,
    );
  });

  final sites = [
    WebViewModel(siteId: SiteId('a'), initUrl: 'https://github.com', name: 'GitHub'),
    WebViewModel(siteId: SiteId('b'), initUrl: 'https://wikipedia.org', name: 'Wikipedia'),
  ];

  Widget list({int named = 3}) => localizedApp(
    Scaffold(
      body: WebspacesListScreen(
        webspaces: [
          Webspace.all(),
          Webspace(name: 'Work', siteIds: [SiteId('a')], siteIndices: [0]),
          for (var i = 1; i < named; i++) Webspace(name: 'Space $i'),
        ],
        sites: sites,
        accentColor: AccentColor.blue,
        showsTabCount: (_) => false,
        onSelectWebspace: (ws) => selected = ws,
        onAddWebspace: () {},
        onEditWebspace: (ws) => edited = ws,
        onDeleteWebspace: (_) {},
        onReorder: (from, {required newIndex}) =>
            moved = (from: from, newIndex: newIndex),
        onOpenSite: (site) => opened = site,
        onSiteMenu: (context, {required site, required position}) {},
      ),
    ),
  );

  testWidgets(
    'WEBSPACE-023 a search finds webspaces by name and sites by name or '
    'address, and a found site opens with a tap',
    (tester) async {
      await tester.pumpWidget(list());
      await tester.pumpAndSettle();
      expect(find.byType(SiteGridTile), findsNothing);

      await tester.enterText(find.byType(TextField), 'wiki');
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceCard), findsNothing);
      expect(find.text('Sites'), findsOneWidget);
      expect(find.byType(SiteGridTile), findsOneWidget);
      await tester.tap(find.text('Wikipedia'));
      expect(opened, same(sites[1]));

      await tester.enterText(find.byType(TextField), 'work');
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceCard), findsOneWidget);
      expect(find.text('Webspaces'), findsOneWidget);
      expect(find.byType(SiteGridTile), findsNothing);

      await tester.enterText(find.byType(TextField), 'github.com');
      await tester.pumpAndSettle();
      expect(find.byType(SiteGridTile), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'nothing like it');
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);
    },
  );

  testWidgets('WEBSPACE-023 the switch offers Automatic and List, no Grid', (
    tester,
  ) async {
    await tester.pumpWidget(list());
    await tester.pumpAndSettle();
    expect(find.byTooltip('Automatic layout'), findsOneWidget);
    expect(find.byTooltip('List view'), findsOneWidget);
    expect(find.byTooltip('Grid view'), findsNothing);
  });

  testWidgets(
    'WEBSPACE-023 Automatic keeps a card a row while they fit and packs the '
    'same cards side by side past that; List keeps a row each',
    (tester) async {
      tester.view
        ..physicalSize = const Size(800, 1000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list());
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceCard), findsNWidgets(4));
      expect(sideBySide(tester), isFalse);

      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      expect(sideBySide(tester), isTrue);

      await tester.tap(find.byTooltip('List view'));
      await tester.pumpAndSettle();
      expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.list.name);
      expect(sideBySide(tester), isFalse);
    },
  );

  testWidgets(
    'WEBSPACE-023 a packed webspace held and dragged onto another takes its '
    'place; held and let go in place it goes back, and its corner dots open '
    'its menu',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      final from = find.widgetWithText(WebspaceCard, 'Space 3');
      final onto = find.widgetWithText(WebspaceCard, 'Work');
      final drag = await tester.startGesture(tester.getCenter(from));
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(tester.getCenter(onto));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(moved, (from: 4, newIndex: 1));
      moved = null;
      await tester.longPress(onto);
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsNothing);
      expect(moved, isNull);
      await tester.tap(
        dotsOf('Work'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
    },
  );

  testWidgets(
    'WEBSPACE-023 packed webspaces line up with the search field, the layout '
    'switch above its right end',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      final tiles = [
        for (final e in find.byType(ListTile).evaluate())
          tester.getRect(find.byElementPredicate((x) => x == e)),
      ];
      final field = tester.getRect(find.byType(TextField));
      final toggle = tester.getRect(find.byType(LibraryLayoutSwitch));
      final left = tiles.map((r) => r.left).reduce(math.min);
      final right = tiles.map((r) => r.right).reduce(math.max);
      expect(left, moreOrLessEquals(field.left));
      expect(right, moreOrLessEquals(field.right));
      expect(toggle.bottom, lessThan(field.top));
      expect(toggle.right, moreOrLessEquals(field.right));
      final subtitle = tester.getRect(find.text('No webspace selected'));
      expect(
        field.top - subtitle.bottom,
        moreOrLessEquals(Spacing.lg),
        reason: 'the switch adds no height above the search field',
      );
      expect(
        toggle.left,
        greaterThan(tester.getRect(find.text('Select Webspace')).right),
      );
    },
  );

  testWidgets(
    'WEBSPACE-023 packed webspaces slide aside to make room for one dragged '
    'over them, not jump',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      Offset work() => tester.getTopLeft(
        find.widgetWithText(WebspaceCard, 'Work'),
      );
      final before = work();
      final drag = await tester.startGesture(
        tester.getCenter(find.widgetWithText(WebspaceCard, 'Space 3')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(tester.getCenter(
        find.widgetWithText(WebspaceCard, 'Work'),
      ));
      final path = <Offset>[];
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        path.add(work());
      }
      final midway = path[4];
      await tester.pumpAndSettle();
      final after = work();
      expect(after, isNot(before));
      expect(midway, isNot(before), reason: 'the slide has started');
      expect(midway, isNot(after), reason: 'and has not ended yet');
      await drag.up();
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'WEBSPACE-023 a card is as tall packed in Automatic as in List, at any '
    'text size, and Automatic scrolls to the last',
    (tester) async {
      for (final scale in [1.0, 1.6]) {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
        await tester.pumpWidget(list(named: 30));
        await tester.pumpAndSettle();
        final inList = tester.getSize(find.byType(Card).first).height;
        AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
        await tester.pumpWidget(list(named: 30));
        await tester.pumpAndSettle();
        expect(sideBySide(tester), isTrue);
        final packed = tester.getSize(find.byType(Card).first).height;
        expect(packed, moreOrLessEquals(inList), reason: 'at text size $scale');
      }
      await tester.scrollUntilVisible(
        find.text('Space 29'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Space 29'), findsOneWidget);
    },
  );

  testWidgets(
    'WEBSPACE-024 a layout change glides each card from its place in one '
    'layout to its place in the other, at the same height',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      final work = find.text('Work');
      final inList = tester.getTopLeft(work);
      final height = tester.getSize(find.byType(Card).at(1)).height;

      await tester.tap(find.byTooltip('Automatic layout'));
      await tester.pump();
      await tester.pump(Motion.layoutMorph ~/ 2);
      final midway = tester.getTopLeft(work);
      expect(
        tester.getSize(find.byType(Card).at(1)).height,
        moreOrLessEquals(height),
      );

      await tester.pumpAndSettle();
      final packed = tester.getTopLeft(work);
      expect(packed.dx, greaterThan(inList.dx), reason: 'Work packs right');
      expect(midway.dx, greaterThan(inList.dx + 1), reason: 'it has left');
      expect(midway.dx, lessThan(packed.dx - 1), reason: 'it has not landed');
      expect(sideBySide(tester), isTrue);
    },
  );

  testWidgets('WEBSPACE-023 a stored Grid reads as Automatic', (tester) async {
    AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.grid.name;
    await tester.pumpWidget(list(named: 30));
    await tester.pumpAndSettle();
    expect(sideBySide(tester), isTrue);
    bool chosen(IconData icon) => tester
        .widgetList<Semantics>(
          find.ancestor(of: find.byIcon(icon), matching: find.byType(Semantics)),
        )
        .any((semantics) => semantics.properties.selected == true);
    expect(chosen(Icons.auto_awesome_mosaic_outlined), isTrue);
    expect(chosen(Icons.view_agenda_outlined), isFalse);
  });

  testWidgets(
    'WEBSPACE-023 a packed tile opens its webspace with a tap and its menu '
    'with its corner dots',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Work'));
      expect(selected?.name, 'Work');

      await tester.tap(
        dotsOf('Work'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(edited?.name, 'Work');
    },
  );
}
