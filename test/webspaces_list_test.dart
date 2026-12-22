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
import 'package:webspace/widgets/drawer_webspace_tile.dart';
import 'package:webspace/widgets/library_level.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/webspace_card.dart';

import 'helpers/localized.dart';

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
    'WEBSPACE-023 Automatic keeps a row each while they fit and packs them '
    'into tiles past that; List keeps cards',
    (tester) async {
      tester.view
        ..physicalSize = const Size(800, 1000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list());
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceCard), findsNWidgets(4));
      expect(find.byType(DrawerWebspaceTile), findsNothing);

      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceCard), findsNothing);
      expect(find.byType(DrawerWebspaceTile), findsWidgets);

      await tester.tap(find.byTooltip('List view'));
      await tester.pumpAndSettle();
      expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.list.name);
      expect(find.byType(DrawerWebspaceTile), findsNothing);
      expect(find.byType(WebspaceCard), findsWidgets);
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
      final from = find.widgetWithText(DrawerWebspaceTile, 'Space 3');
      final onto = find.widgetWithText(DrawerWebspaceTile, 'Work');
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
        find.descendant(of: onto, matching: find.byType(CornerMenu)),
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
        for (final e in find.byType(DrawerWebspaceTile).evaluate())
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
        find.widgetWithText(DrawerWebspaceTile, 'Work'),
      );
      final before = work();
      final drag = await tester.startGesture(
        tester.getCenter(find.widgetWithText(DrawerWebspaceTile, 'Space 3')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(tester.getCenter(
        find.widgetWithText(DrawerWebspaceTile, 'Work'),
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
    'WEBSPACE-023 a packed webspace is filled as a List card is',
    (tester) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.auto.name;
      await tester.pumpWidget(list(named: 30));
      await tester.pumpAndSettle();
      final tile = find.widgetWithText(DrawerWebspaceTile, 'Space 3');
      final box = tester.widget<Container>(
        find.descendant(of: tile, matching: find.byType(Container)).first,
      );
      final fill = (box.decoration as BoxDecoration?)?.color;
      expect(fill, isNotNull);
      expect(fill!.a, greaterThan(0));
    },
  );

  testWidgets('WEBSPACE-023 a stored Grid reads as Automatic', (tester) async {
    AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.grid.name;
    await tester.pumpWidget(list(named: 30));
    await tester.pumpAndSettle();
    expect(find.byType(DrawerWebspaceTile), findsWidgets);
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
        find.descendant(
          of: find.widgetWithText(DrawerWebspaceTile, 'Work'),
          matching: find.byType(CornerMenu),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      expect(edited?.name, 'Work');
    },
  );
}
