import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/screens/add_site.dart' show AddSiteLine;
import 'package:webspace/screens/webspace_library.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/services/connectivity_service.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/settings/app_design.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/library_layout.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/container_mark.dart';
import 'package:webspace/widgets/launch_zoom.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/site_drawer.dart';
import 'package:webspace/widgets/site_strip.dart';
import 'package:webspace/widgets/tabs_sheet.dart';
import 'package:webspace/widgets/webspace_group_tile.dart';
import 'package:webspace/widgets/webspace_name.dart';
import 'helpers/real_app.dart';
import 'helpers/group_tile.dart';

/// [name]'s icon in the open folder, not its preview on the folder tile.
Finder _siteTile(String name) => find.byWidgetPredicate(
  (widget) => widget is SiteGridTile && widget.site.name == name,
);

void main() {
  setUp(() => ConnectivityService.onlineOverride = Future.value(true));
  tearDown(ConnectivityService.reset);
  testWidgets(
    'workspace colors survive edits, reordering and settings restore',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final work = Webspace(
        id: WebspaceId('workspace-work'),
        name: 'Work',
        siteIds: [alpha.siteId],
      );
      final personal = Webspace(
        id: WebspaceId('workspace-personal'),
        name: 'Personal',
      );
      final prefsValues = <String, Object>{
        AppPref.legacyDesign.key: false,
      };
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [work, personal],
        prefs: prefsValues,
      );
      final colors = {
        for (final id in [WebspaceId.all, work.id, personal.id])
          id: groupBackground(tester, id: id),
      };
      await openWebspace(tester, name: 'Work');
      await pressBack(tester);
      final drag = await tester.startGesture(tester.getCenter(find.text('Work')));
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(tester.getCenter(find.text('Personal')));
      await tester.pump();
      await drag.up();
      await settleRealApp(tester);
      final saved = (await SharedPreferences.getInstance())
          .getStringList('webspaces')!
          .map((raw) => (jsonDecode(raw) as Map<String, dynamic>)['name'])
          .toList();
      expect(saved, ['All', 'Personal', 'Work'], reason: 'dragged into place');
      for (final entry in colors.entries) {
        expect(groupBackground(tester, id: entry.key), entry.value);
      }
      await tester.longPress(find.text('Work'));
      await settleRealApp(tester);
      await tester.tap(find.text('Edit'));
      await settleRealApp(tester);
      await tester.enterText(
        find.widgetWithText(TextField, 'Webspace Name'),
        'Projects',
      );
      await tester.tap(find.bySemanticsLabel('Save'));
      await settleRealApp(tester);
      await tester.enterText(
        find.byKey(const ValueKey('library-search')),
        'Projects',
      );
      await tester.pumpAndSettle();
      expect(groupBackground(tester, id: work.id), colors[work.id]);
      final prefs = await SharedPreferences.getInstance();
      final restored = prefs
          .getStringList('webspaces')!
          .map(
            (raw) => Webspace.fromJson(jsonDecode(raw) as Map<String, dynamic>),
          )
          .singleWhere((group) => group.id == work.id);
      await tester.pumpWidget(const SizedBox.shrink());
      await settleRealApp(tester);
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [
          restored,
          Webspace(name: 'Added'),
        ],
        prefs: {...prefsValues, 'selectedWebspaceId': work.id},
      );
      expect(find.text('Projects'), findsOneWidget);
      expect(find.text('Personal'), findsNothing);
      expect(groupBackground(tester, id: work.id), colors[work.id]);
      expect(
        groupBackground(tester, id: WebspaceId.all),
        colors[WebspaceId.all],
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('webspace search opens a site outside the selected group', (
    tester,
  ) async {
    final alpha = WebViewModel(
      initUrl: 'https://alpha.example.test',
      name: 'Alpha',
    );
    final beta = WebViewModel(
      initUrl: 'https://beta.example.test',
      name: 'Beta',
    );
    final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
    await pumpRealApp(
      tester,
      sites: [alpha, beta],
      webspaces: [work],
      prefs: {
        AppPref.legacyDesign.key: false,
        'selectedWebspaceId': work.id,
      },
    );
    final prefs = await SharedPreferences.getInstance();
    final savedGroups = prefs.getStringList('webspaces');
    final savedSites = prefs.getStringList('webViewModels');
    await tester.enterText(
      find.byKey(const ValueKey('library-search')),
      'BETA.EXAMPLE',
    );
    await tester.pumpAndSettle();
    expect(find.byType(WebspaceGroupTile), findsNothing);
    expect(find.byType(SiteGridTile), findsOneWidget);
    await tester.tap(find.text('Beta'));
    await settleRealApp(tester);
    expect(find.byType(WebspaceLibrary), findsNothing);
    expect(prefs.getInt('currentIndex'), 1);
    expect(prefs.getString('selectedWebspaceId'), work.id);
    expect(prefs.getStringList('webspaces'), savedGroups);
    expect(prefs.getStringList('webViewModels'), savedSites);
    await tester.tap(find.byTooltip('Back to Webspaces'));
    await settleRealApp(tester);
    expect(find.byType(WebspaceLibrary), findsOneWidget);
    expect(find.byKey(const ValueKey('library-folder')), findsNothing);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.byType(SiteGridTile), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final enabled in [false, true]) {
    testWidgets('browser navigation follows Alternative design=$enabled', (
      tester,
    ) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final beta = WebViewModel(
        initUrl: 'https://beta.example.test',
        name: 'Beta',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha, beta],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: !enabled,
        },
      );
      await openWebspace(tester, name: 'Work');
      await openSiteFromDrawer(tester, name: 'Alpha');
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).hasDrawer,
        !enabled,
      );
      expect(
        find.byType(DrawerButton),
        enabled ? findsNothing : findsOneWidget,
      );
      if (enabled) {
        await tester.tap(find.byTooltip('Back to Webspaces'));
        await settleRealApp(tester);
        expect(find.byType(WebspaceLibrary), findsOneWidget);
        expect(find.byType(SiteGridTile), findsOneWidget);
        expect(find.text('Beta'), findsNothing);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('selectedWebspaceId'), work.id);
      } else {
        await tester.tap(find.byTooltip('Open navigation menu'));
        await settleRealApp(tester);
        expect(find.byType(SiteDrawer), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'Back opens the matching navigation with Alternative design=$enabled',
      (tester) async {
        final alpha = WebViewModel(
          initUrl: 'https://alpha.example.test',
          name: 'Alpha',
        );
        final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
        await pumpRealApp(
          tester,
          sites: [alpha],
          webspaces: [work],
          prefs: {
            AppPref.legacyDesign.key: !enabled,
            AppPref.backOpensMenu.key: true,
          },
        );
        await openWebspace(tester, name: 'Work');
        await openSiteFromDrawer(tester, name: 'Alpha');
        await pressBack(tester);
        expect(
          find.byType(WebspaceLibrary),
          enabled ? findsOneWidget : findsNothing,
        );
        expect(
          tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
          !enabled,
        );
        if (enabled) expect(find.byType(SiteGridTile), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
      skip: hostIsIOS || hostIsMacOS,
    );
  }

  testWidgets('Alternative design keeps the default Back behavior while browsing', (
    tester,
  ) async {
    await pumpRealApp(
      tester,
      sites: [
        WebViewModel(initUrl: 'https://alpha.example.test', name: 'Alpha'),
      ],
      prefs: {
        AppPref.legacyDesign.key: false,
        AppPref.backOpensMenu.key: false,
      },
    );
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'Alpha');
    await pressBack(tester);
    expect(find.byType(WebspaceLibrary), findsNothing);
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(DrawerButton), findsNothing);
    expect(
      tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
      isFalse,
    );
  });

  testWidgets(
    'reordering sites in a folder keeps it open and saves the order (WEBSPACE-011); Back closes it',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final beta = WebViewModel(
        initUrl: 'https://beta.example.test',
        name: 'Beta',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId, beta.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha, beta],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      final alphaTile = _siteTile('Alpha');
      final betaTile = _siteTile('Beta');
      final drag = await tester.startGesture(tester.getCenter(alphaTile));
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(tester.getCenter(betaTile));
      await tester.pump();
      await drag.up();
      await settleRealApp(tester);
      expect(find.byKey(const ValueKey('library-folder')), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs
          .getStringList('webspaces')!
          .map(
            (raw) => Webspace.fromJson(jsonDecode(raw) as Map<String, dynamic>),
          )
          .singleWhere((group) => group.id == work.id);
      expect(saved.siteIds, [beta.siteId, alpha.siteId]);
      await pressBack(tester);
      expect(find.byKey(const ValueKey('library-folder')), findsNothing);
      expect(find.byType(WebspaceGroupTile).hitTestable(), findsNWidgets(2));
      expect(find.byType(SiteGridTile), findsNothing);
      expect(prefs.getString('selectedWebspaceId'), work.id);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    "a site's Edit dialog puts it in the webspaces chosen there (EDIT-011)",
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final beta = WebViewModel(
        initUrl: 'https://beta.example.test',
        name: 'Beta',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId, beta.siteId]);
      final reading = Webspace(name: 'Reading', siteIds: [beta.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha, beta],
        webspaces: [work, reading],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      await tester.longPress(_siteTile('Alpha'));
      await settleRealApp(tester);
      await tester.tap(find.text('Edit'));
      await settleRealApp(tester);
      await tester.tap(find.widgetWithText(FilterChip, 'Work'));
      await tester.tap(find.widgetWithText(FilterChip, 'Reading'));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await settleRealApp(tester);
      final prefs = await SharedPreferences.getInstance();
      final saved = {
        for (final raw in prefs.getStringList('webspaces')!)
          if (Webspace.fromJson(jsonDecode(raw) as Map<String, dynamic>)
              case final group when !group.isAll)
            group.name: group.siteIds,
      };
      expect(saved, {
        'Work': [beta.siteId],
        'Reading': [beta.siteId, alpha.siteId],
      });
      expect(find.byType(SiteGridTile), findsOneWidget,
          reason: 'Alpha left the group on screen');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a look-alike site\'s card opens in its container colour, as its icon is (WEBSPACE-014)',
    (tester) async {
      final icon = Uint8List.fromList(
        image.encodePng(image.Image(width: 3, height: 2)),
      );
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
        customIconPng: icon,
      )..containerColor = 3;
      final beta = WebViewModel(
        initUrl: 'https://beta.example.test',
        name: 'Beta',
        customIconPng: icon,
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha, beta],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      await tester.tap(_siteTile('Alpha'));
      await tester.pump();
      final card = find.descendant(
        of: find.byType(LaunchZoom),
        matching: find.byType(Material),
      );
      final theme = Theme.of(tester.element(card));
      expect(
        tester.widget<Material>(card).color,
        SiteGridTile.wellColor(
          containerColorOf(alpha, brightness: theme.brightness),
          theme: theme,
        ),
        reason: 'Beta shows the same icon, outside the folder',
      );
      await settleRealApp(tester);
    },
  );

  testWidgets(
    'a site grows out of its icon in the folder and shrinks back into it (WEBSPACE-008)',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      final card = find.descendant(
        of: find.byType(LaunchZoom),
        matching: find.byType(Material),
      );
      // The well the tile draws, as a grid's icon or a row's.
      final icon = tester.getRect(
        find.descendant(
          of: _siteTile('Alpha'),
          matching: find.byType(AnimatedContainer),
        ),
      );
      await tester.tap(_siteTile('Alpha'));
      await tester.pump();
      expect(tester.getRect(card), icon);
      expect(
        find.byType(WebspaceLibrary),
        findsOneWidget,
        reason: 'the folder stays on screen while the card grows',
      );
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(find.byType(WebspaceLibrary), findsNothing);
      await tester.tap(find.byTooltip('Back to Webspaces'));
      await tester.pump();
      expect(
        tester.getRect(card).size,
        tester.getSize(find.byType(LaunchZoom)),
        reason: 'a full card covers the switch back',
      );
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(find.byKey(const ValueKey('library-folder')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a site\'s top bar held and pulled down closes the site into its icon, '
    'and pulled with no hold leaves it on screen (WEBSPACE-008)',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      await tester.tap(_siteTile('Alpha'));
      await settleRealApp(tester);
      final title = find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Alpha'),
      );
      final card = find.descendant(
        of: find.byType(LaunchZoom),
        matching: find.byType(Material),
      );

      await tester.drag(title, const Offset(0, 400));
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(
        find.byType(WebspaceLibrary),
        findsNothing,
        reason: 'a pull with no hold is the page\'s, as a refresh is',
      );

      final finger = await tester.startGesture(tester.getCenter(title));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await settleRealApp(tester);
      expect(
        find.byType(AppBar),
        findsNothing,
        reason: 'the library is back under the lifted card',
      );
      final lifted = tester.getRect(card);
      await finger.moveBy(const Offset(0, 300));
      await tester.pump();
      final pulled = tester.getRect(card);
      expect(
        pulled.top,
        greaterThan(lifted.top),
        reason: 'the finger is followed after its bar has gone',
      );
      expect(pulled.width, lessThan(lifted.width));
      await finger.up();
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(find.byKey(const ValueKey('library-folder')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'in the legacy design a site\'s top bar held and pulled down goes back to '
    'the webspace list, and let go short shows the site again (WEBSPACE-008)',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      await pumpRealApp(
        tester,
        sites: [alpha],
        prefs: {AppPref.legacyDesign.key: true},
      );
      await openWebspace(tester, name: 'All');
      await openSiteFromDrawer(tester, name: 'Alpha');
      final title = find.descendant(
        of: find.byType(AppBar),
        matching: find.text('Alpha'),
      );
      final card = find.descendant(
        of: find.byType(LaunchZoom),
        matching: find.byType(Material),
      );

      var finger = await tester.startGesture(tester.getCenter(title));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await settleRealApp(tester);
      expect(card, findsOneWidget, reason: 'the hold lifts the site\'s card');
      await finger.moveBy(const Offset(0, 20));
      await finger.up();
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(title, findsOneWidget, reason: 'let go short, the site is back');

      finger = await tester.startGesture(tester.getCenter(title));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await settleRealApp(tester);
      await finger.moveBy(const Offset(0, 400));
      await tester.pump();
      await finger.up();
      await settleRealApp(tester);
      expect(card, findsNothing);
      expect(find.byType(WebspacesListScreen), findsOneWidget);
      expect(title, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the library tab tree opens a nested tab on its site (WEBSPACE-004)', (
    tester,
  ) async {
    final root = SiteTab(
      id: TabId('root'),
      url: 'https://alpha.example.test',
      title: 'Overview',
    );
    final child = SiteTab(
      id: TabId('child'),
      parentId: root.id,
      url: 'https://alpha.example.test/article',
      title: 'Deep article',
    );
    final site = WebViewModel(
      initUrl: root.url,
      name: 'Alpha',
      tabsEnabled: true,
      tabs: [root, child],
      activeTabId: root.id,
    );
    await pumpRealApp(
      tester,
      sites: [site],
      prefs: {
        AppPref.legacyDesign.key: false,
      },
    );
    await tester.tap(find.byTooltip('Tabs'));
    await settleRealApp(tester);
    expect(find.byType(TabsSheet), findsOneWidget);
    await tester.tap(find.text('Deep article'));
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(LaunchZoom),
        matching: find.byType(Material),
      ),
      findsOneWidget,
      reason: 'a tab picked in a list opens through its site\'s card too',
    );
    await settleRealApp(tester);
    expect(appSite('Alpha').activeTabId, child.id);
    expect(find.byType(WebspaceLibrary), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (dev, legacy) in [
    (false, false),
    (false, true),
    (true, false),
    (true, true),
  ]) {
    testWidgets(
        'WEBSPACE-019 the library shows unless Legacy design is on, whatever '
        'developer mode says: developer=$dev legacy=$legacy', (tester) async {
      await pumpRealApp(
        tester,
        sites: [],
        prefs: {
          AppPref.developerMode.key: dev,
          AppPref.legacyDesign.key: legacy,
        },
      );
      expect(
        find.byType(WebspaceLibrary),
        legacy ? findsNothing : findsOneWidget,
      );
      expect(
        find.byType(WebspacesListScreen),
        legacy ? findsOneWidget : findsNothing,
      );
      expect(find.byType(AppBar), legacy ? findsOneWidget : findsNothing);
      expect(
        find.byType(FloatingActionButton),
        legacy ? findsOneWidget : findsNothing,
      );
      if (legacy) {
        await openWebspace(tester, name: 'All');
        expect(
          tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
          isTrue,
        );
      }
    });
  }

  testWidgets(
      'WEBSPACE-019 the design follows the Legacy design switch live, and '
      'leaving it starts the library at a list of webspaces and Automatic '
      'folders', (tester) async {
    await pumpRealApp(
      tester,
      sites: [],
      prefs: {
        AppPref.legacyDesign.key: true,
        AppPref.libraryWebspaceLayout.key: 'grid',
        AppPref.libraryLayout.key: 'list',
      },
    );
    expect(find.byType(WebspacesListScreen), findsOneWidget);
    await chooseLegacyDesign(on: false);
    await settleRealApp(tester);
    expect(find.byType(WebspaceLibrary), findsOneWidget);
    expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.list.name);
    expect(AppPref.libraryLayout.value, LibraryLayout.auto.name);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(AppPref.legacyDesign.key), isFalse);
    expect(prefs.getString(AppPref.libraryWebspaceLayout.key), 'list');
    expect(prefs.getString(AppPref.libraryLayout.key), 'auto');

    AppPref.libraryLayout.debugValue = LibraryLayout.grid.name;
    await chooseLegacyDesign(on: true);
    await settleRealApp(tester);
    expect(find.byType(WebspacesListScreen), findsOneWidget);
    expect(AppPref.libraryLayout.value, LibraryLayout.grid.name,
        reason: 'turning Legacy design on leaves the layouts alone');
  });

  testWidgets(
    'selecting a folder, or swiping to another in it, persists its scope and opens sites without a drawer (WEBSPACE-002, WEBSPACE-004, WEBSPACE-008)',
    (tester) async {
      final portal = WebViewModel(
        initUrl: 'https://portal.example.test',
        name: 'Portal',
      );
      final other = WebViewModel(
        initUrl: 'https://other.example.test',
        name: 'Other',
      );
      final work = Webspace(name: 'Work', siteIds: [portal.siteId]);
      await pumpRealApp(
        tester,
        sites: [portal, other],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      expect(find.byType(SiteGridTile), findsOneWidget);
      expect(find.text('Portal'), findsOneWidget);
      expect(find.text('Other'), findsNothing);
      expect(
        tester.state<ScaffoldState>(find.byType(Scaffold).first).isDrawerOpen,
        isFalse,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('selectedWebspaceId'), work.id);
      final folder = find.byKey(const ValueKey('library-folder'));
      await tester.fling(folder, const Offset(300, 0), 1000);
      await settleRealApp(tester);
      expect(find.byType(SiteGridTile), findsNWidgets(2));
      expect(prefs.getString('selectedWebspaceId'), WebspaceId.all);
      await pressBack(tester);
      expect(folder, findsNothing);
      expect(find.byType(WebspaceGroupTile).hitTestable(), findsNWidgets(2));
    },
  );

  testWidgets(
    'a site added from the home joins no webspace, and one added in a folder joins it (EDIT-012)',
    (tester) async {
      final portal = WebViewModel(
        initUrl: 'https://portal.example.test',
        name: 'Portal',
      );
      final work = Webspace(name: 'Work', siteIds: [portal.siteId]);
      final personal = Webspace(name: 'Personal', siteIds: []);
      await pumpRealApp(
        tester,
        sites: [portal],
        webspaces: [work, personal],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      Future<void> addOnLine(String address) async {
        await tester.enterText(
          find.descendant(
            of: find.byType(AddSiteLine),
            matching: find.byType(TextField),
          ),
          address,
        );
        await tester.testTextInput.receiveAction(TextInputAction.go);
        await settleRealApp(tester);
        // The preview's DNS probe is real I/O raced against a three-second
        // timeout on the test's clock; a slow resolver (macOS on CI) leaves the
        // timeout pending unless the clock reaches it.
        await tester.pump(const Duration(seconds: 3));
      }

      await openWebspace(tester, name: 'Work');
      await tester.tap(find.byTooltip('Add Site'));
      await settleRealApp(tester);
      await addOnLine('https://new.example.test');
      await tester.tap(find.byTooltip('Back to Webspaces'));
      await settleRealApp(tester);
      if (find.byKey(const ValueKey('library-folder')).evaluate().isNotEmpty) {
        await pressBack(tester);
      }
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Site'));
      await settleRealApp(tester);
      await addOnLine('https://home.example.test');
      final prefs = await SharedPreferences.getInstance();
      String idOf(String url) => [
            for (final raw in prefs.getStringList('webViewModels')!)
              jsonDecode(raw) as Map<String, dynamic>,
          ].singleWhere((site) => site['initUrl'] == url)['siteId'] as String;
      final saved = {
        for (final raw in prefs.getStringList('webspaces')!)
          (jsonDecode(raw) as Map<String, dynamic>)['name']:
              (jsonDecode(raw) as Map<String, dynamic>)['siteIds'],
      };
      expect(saved['Work'], [portal.siteId, idOf('https://new.example.test')]);
      expect(saved['Personal'], isEmpty);
      expect(idOf('https://home.example.test'), isNotEmpty);
    },
  );

  testWidgets(
    'editing a folder updates membership, previews, and persisted ids (WEBSPACE-006)',
    (tester) async {
      final first = WebViewModel(
        initUrl: 'https://first.example.test',
        name: 'First',
      );
      final second = WebViewModel(
        initUrl: 'https://second.example.test',
        name: 'Second',
      );
      final work = Webspace(name: 'Work', siteIds: [first.siteId]);
      await pumpRealApp(
        tester,
        sites: [first, second],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await tester.longPress(find.text('Work'));
      await settleRealApp(tester);
      await tester.tap(find.text('Edit'));
      await settleRealApp(tester);
      await tester.tap(find.widgetWithText(CheckboxListTile, 'First'));
      await tester.tap(find.widgetWithText(CheckboxListTile, 'Second'));
      await tester.tap(find.bySemanticsLabel('Save'));
      await settleRealApp(tester);
      final folder = tester
          .widgetList<WebspaceGroupTile>(find.byType(WebspaceGroupTile))
          .singleWhere((tile) => tile.webspace.id == work.id);
      expect(folder.sites.map((site) => site.name), ['Second']);
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs
          .getStringList('webspaces')!
          .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
          .singleWhere((value) => value['id'] == work.id);
      expect(saved['siteIds'], [second.siteId]);
    },
  );

  testWidgets(
    'a glyph picked in a webspace\'s editor leads its name and is saved; No '
    'icon takes it off (WEBSPACE-016)',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      Future<Map<String, dynamic>> saved() async =>
          (await SharedPreferences.getInstance())
              .getStringList('webspaces')!
              .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
              .singleWhere((value) => value['id'] == work.id);
      final workTile = find.byWidgetPredicate(
        (widget) => widget is WebspaceGroupTile && widget.webspace.id == work.id,
      );
      Future<void> edit(Future<void> Function() pick) async {
        await tester.longPress(workTile);
        await settleRealApp(tester);
        await tester.tap(find.text('Edit'));
        await settleRealApp(tester);
        await tester.tap(find.text('Icon'));
        await settleRealApp(tester);
        await pick();
        await settleRealApp(tester);
        await tester.tap(find.bySemanticsLabel('Save'));
        await settleRealApp(tester);
      }

      await edit(() => tester.tap(find.byTooltip('Code')));
      expect(
        find.descendant(
          of: find.byType(WebspaceGroupTile),
          matching: find.byIcon(Icons.code),
        ),
        findsOneWidget,
      );
      expect((await saved())['icon'], 'code');

      await edit(() => tester.tap(find.text('No icon')));
      expect(find.byIcon(Icons.code), findsNothing);
      expect((await saved()).containsKey('icon'), isFalse);
    },
  );

  testWidgets(
    'a site picked in the tab strip switches behind its card over the page '
    'only, the top bar and the strip left in view (WEBSPACE-008)',
    (tester) async {
      final first = WebViewModel(
        initUrl: 'https://first.example.test',
        name: 'First',
      );
      final second = WebViewModel(
        initUrl: 'https://second.example.test',
        name: 'Second',
      );
      await pumpRealApp(
        tester,
        sites: [first, second],
        prefs: {
          AppPref.legacyDesign.key: false,
          AppPref.siteNavigation.key: 'strip',
        },
      );
      await openWebspace(tester, name: 'All');
      await tester.tap(_siteTile('First'));
      await settleRealApp(tester);
      final strip = find.byType(SiteStrip);
      await tester.tap(
        find.descendant(of: strip, matching: find.text('Second')),
      );
      await tester.pump();
      await tester.pump(Motion.reveal);
      final card = tester.getRect(
        find.descendant(
          of: find.byType(LaunchZoom),
          matching: find.byType(Material),
        ),
      );
      for (final bar in [find.byType(AppBar), strip]) {
        expect(
          tester.getRect(bar).overlaps(card),
          isFalse,
          reason: '$bar stays in view',
        );
      }
      await settleRealApp(tester);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Second')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'a webspace renamed from its open folder\'s name is saved under the new '
    'name, and a blank name keeps the old one (WEBSPACE-018)',
    (tester) async {
      final alpha = WebViewModel(
        initUrl: 'https://alpha.example.test',
        name: 'Alpha',
      );
      final work = Webspace(name: 'Work', siteIds: [alpha.siteId]);
      await pumpRealApp(
        tester,
        sites: [alpha],
        webspaces: [work],
        prefs: {
          AppPref.legacyDesign.key: false,
        },
      );
      await openWebspace(tester, name: 'Work');
      final title = find.byType(EditableWebspaceName);
      Future<Map<String, dynamic>> rename(String name, {required String from}) async {
        await tester.tap(find.descendant(of: title, matching: find.text(from)));
        await settleRealApp(tester);
        await tester.enterText(
          find.descendant(of: title, matching: find.byType(TextField)),
          name,
        );
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await settleRealApp(tester);
        return (await SharedPreferences.getInstance())
            .getStringList('webspaces')!
            .map((raw) => jsonDecode(raw) as Map<String, dynamic>)
            .singleWhere((value) => value['id'] == work.id);
      }

      final saved = await rename('Projects', from: 'Work');
      expect(saved['name'], 'Projects');
      expect(saved['siteIds'], [alpha.siteId], reason: 'its sites stay');
      expect((await rename('  ', from: 'Projects'))['name'], 'Projects');
      expect(
        find.descendant(of: title, matching: find.text('Projects')),
        findsOneWidget,
      );
    },
  );
}
