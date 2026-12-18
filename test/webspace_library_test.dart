import 'package:flutter/gestures.dart' show PointerDeviceKind, kTouchSlop;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/controllers/site_editing_controller.dart'
    show SiteAddition;
import 'package:image/image.dart' as image;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/screens/add_site.dart' show AddSiteLine, UnifiedFaviconImage;
import 'package:webspace/screens/webspace_library.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/services/webspace_selection_engine.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/capture.dart';
import 'package:webspace/settings/library_layout.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/accent_logo.dart';
import 'package:webspace/widgets/launcher_grid.dart';
import 'package:webspace/widgets/site_grid_tile.dart';
import 'package:webspace/widgets/webspace_group_tile.dart';
import 'package:webspace/widgets/home_split.dart';
import 'package:webspace/widgets/webspace_name.dart';
import 'helpers/localized.dart';
import 'helpers/group_tile.dart';

final Uint8List _icon = image.encodePng(image.Image(width: 2, height: 2));

class _LibraryHarness extends StatefulWidget {
  const _LibraryHarness();
  @override
  State<_LibraryHarness> createState() => _LibraryHarnessState();
}

class _LibraryHarnessState extends State<_LibraryHarness> {
  final library = GlobalKey<WebspaceLibraryState>();
  final sites = [
    for (var i = 0; i < 8; i++)
      WebViewModel(
        name: i == 0 ? 'GitHub' : 'Site $i',
        initUrl: 'https://site$i.example.test',
        customIconPng: _icon,
        captures: CaptureGrants(
          camera: (mode: CameraAccessMode.real, source: null),
          microphone: (mode: MicrophoneAccessMode.ask, source: null),
          screenShare: (mode: ScreenShareMode.ask, source: null),
        ),
      ),
  ];
  late final webspaces = [
    Webspace.all(),
    Webspace(name: 'Work', siteIds: [sites[0].siteId, sites[1].siteId]),
    Webspace(name: 'Privacy', siteIds: [sites[2].siteId]),
    Webspace(
      name: 'An unusually long collection name that must remain usable',
      siteIds: [],
    ),
  ];
  WebspaceId selected = WebspaceId.all;
  Webspace? edited;

  /// Every site used at one moment, so the library lists them in their order
  /// until a test says one was used since (WEBSPACE-022).
  static final _used = DateTime(2026);

  @override
  void initState() {
    super.initState();
    for (final site in sites) {
      site.activeTab.lastActiveAt = _used;
    }
  }

  /// [site], used after every other.
  void use(WebViewModel site) => setState(
    () => site.activeTab.lastActiveAt = _used.add(const Duration(days: 1)),
  );
  final retitled = <(WebspaceId, WebspaceTitle)>[];
  Webspace? deleted;
  WebViewModel? opened;
  var settingsOpened = 0;
  final tabsScopes = <WebspaceId>[];
  final siteMoves = <(int, int)>[];
  final added = <SiteAddition>[];
  var webspacesAdded = 0;
  WebViewModel? menuFor;

  void disableTabs(WebViewModel site) =>
      setState(() => site.tabsEnabled = false);

  /// Adds [count] sites, which only All holds.
  void addSites(int count) => setState(() {
    final first = sites.length;
    sites.addAll([
      for (var i = first; i < first + count; i++)
        WebViewModel(
          name: 'Site $i',
          initUrl: 'https://site$i.example.test',
          customIconPng: _icon,
        )..activeTab.lastActiveAt = _used,
    ]);
  });

  /// Leaves All the only webspace, as on a device whose user made none.
  void onlyAll() => setState(() => webspaces.removeRange(1, webspaces.length));

  void giveGlyph(WebspaceGlyph glyph, {required String to}) => setState(
    () => webspaces.singleWhere((w) => w.name == to).glyph = glyph,
  );

  /// Gives every site an icon of its own but the ones [twins] lists, which
  /// share one.
  void iconsExceptTwins(Set<int> twins) => setState(() {
    for (final (i, site) in sites.indexed) {
      site.customIconPng = twins.contains(i)
          ? _icon
          : Uint8List.fromList(
              image.encodePng(image.Image(width: 3 + i, height: 2)),
            );
    }
  });

  @override
  Widget build(BuildContext context) {
    WebspaceSelectionEngine.resolveIndices(
      webspaces,
      siteIdsByPosition: [for (final site in sites) site.siteId],
    );
    // The page's Back, which closes an open folder first.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) library.currentState!.closeFolder();
      },
      child: Scaffold(
        body: WebspaceLibrary(
          key: library,
          webspaces: webspaces,
          sites: sites,
          selectedWebspaceId: selected,
          currentSite: null,
          showsTabCount: (site) => site.effectiveTabsEnabled,
          onSelectWebspace: (webspace) {
            setState(() => selected = webspace.id);
            library.currentState!.openFolder();
          },
          onAddWebspace: () => webspacesAdded++,
          onEditWebspace: (webspace) => edited = webspace,
          onRetitleWebspace: (id, {required to}) async => setState(() {
            retitled.add((id, to));
            final at = webspaces.indexWhere((w) => w.id == id);
            webspaces[at] = webspaces[at].copyWith(
              name: to.name,
              glyph: (to: to.glyph),
            );
          }),
          onDeleteWebspace: (webspace) => deleted = webspace,
          onReorder: (from, {required newIndex}) => setState(() {
            WebspaceSelectionEngine.reorder(
              webspaces,
              from: from,
              to: newIndex,
            );
          }),
          onOpenSite: (site) => opened = site,
          onSiteMenu: (context, {required site, required position}) =>
              menuFor = site,
          onReorderSite: (from, {required to}) => siteMoves.add((from, to)),
          onSiteAdded: added.add,
          onShowTabs: tabsScopes.add,
          onOpenSettings: () async => settingsOpened++,
          accentColor: AccentColor.blue,
        ),
      ),
    );
  }
}

Finder _group(String name) => find.descendant(
  of: find.byType(WebspaceGroupTile),
  matching: find.text(name),
);

final _panel = find.byKey(const ValueKey('library-folder'));

Finder _inPanel(Finder finder) => find.descendant(of: _panel, matching: finder);

/// A tap beside the open folder's panel, as a phone closes a folder.
Future<void> _tapOutside(WidgetTester tester) async {
  await tester.tapAt(const Offset(4, 4));
  await tester.pumpAndSettle();
}

/// The well a folder tile draws its previews in.
Rect _well(WidgetTester tester, {required String name}) => tester.getRect(
  find.descendant(
    of: find.ancestor(
      of: _group(name),
      matching: find.byType(WebspaceGroupTile),
    ),
    matching: find.byType(AnimatedContainer),
  ),
);

/// The well of the [index]-th site icon in the open folder.
Finder _siteWell(int index) => find.descendant(
  of: _inPanel(find.byType(SiteGridTile)).at(index),
  matching: find.byType(AnimatedContainer),
);

/// Starts each test on grids, with somewhere for the switches to save: the
/// tests here are of the grid unless they choose another layout.
void _layoutStartsAsGrid() {
  SharedPreferences.setMockInitialValues({});
  for (final pref in [AppPref.libraryLayout, AppPref.libraryWebspaceLayout]) {
    pref.debugValue = LibraryLayout.grid.name;
    addTearDown(() => pref.debugValue = pref.fallback);
  }
}

final _homeTiles = find.byType(WebspaceGroupTile);

/// A screen tall enough to hold every site and webspace of the harness at once.
Future<void> _tall(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(800, 2400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

/// How many of [of]'s tiles share the first one's line, and how far that one
/// has turned into a row.
({int count, double list}) _across(WidgetTester tester, {required Finder of}) {
  final first = tester.getRect(of.first);
  final tile = tester.widget(of.first);
  return (
    count: [
      for (final element in of.evaluate())
        tester.getRect(find.byElementPredicate((e) => e == element)),
    ].where((rect) => (rect.top - first.top).abs() < 1).length,
    list: tile is SiteGridTile ? tile.list : (tile as WebspaceGroupTile).list,
  );
}

/// The tile of webspace [name] on the home.
Finder _groupTile(String name) =>
    find.ancestor(of: _group(name), matching: find.byType(WebspaceGroupTile));

/// Runs the screen reader's [label] move on the icon [finder] shows.
Future<void> _semanticMove(
  WidgetTester tester, {
  required Finder of,
  required String label,
}) async {
  final node = tester.getSemantics(of);
  node.owner!.performAction(
    node.id,
    SemanticsAction.customAction,
    CustomSemanticsAction.getIdentifier(CustomSemanticsAction(label: label)),
  );
}

/// A long press on [from] that lets go over [to], or where it began.
Future<void> _lift(
  WidgetTester tester, {
  required Finder from,
  Finder? to,
}) async {
  final gesture = await tester.startGesture(tester.getCenter(from));
  await tester.pump(const Duration(milliseconds: 600));
  if (to != null) {
    await gesture.moveTo(tester.getCenter(to));
    await tester.pump();
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  setUp(_layoutStartsAsGrid);

  for (final brightness in Brightness.values) {
    testWidgets(
      'selection keeps group backgrounds stable in ${brightness.name}',
      (tester) async {
        await pumpLocalized(
          tester,
          home: const _LibraryHarness(),
          theme: ThemeData(
            colorScheme: buildAccentColorScheme(
              accentBlue,
              brightness: brightness,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        final colors = {
          for (final group in state.webspaces)
            group.id: groupBackground(tester, id: group.id),
        };
        for (final name in ['Work', 'Privacy', 'All']) {
          await tester.tap(_group(name));
          await tester.pumpAndSettle();
          await _tapOutside(tester);
          for (final entry in colors.entries) {
            expect(groupBackground(tester, id: entry.key), entry.value);
          }
          final selected = find.byKey(ValueKey(state.selected));
          final well = tester.widget<AnimatedContainer>(
            find.descendant(
              of: selected,
              matching: find.byType(AnimatedContainer),
            ),
          );
          final outline =
              (well.foregroundDecoration! as BoxDecoration).border! as Border;
          expect(
            outline.top.color,
            Theme.of(tester.element(selected)).colorScheme.accentIndicator,
          );
          expect(outline.top.width, greaterThan(0));
          expect(
            find.descendant(
              of: selected,
              matching: find.byIcon(Icons.check_circle),
            ),
            findsOneWidget,
          );
        }
      },
    );
  }

  testWidgets(
    'a tap beside the panel, Back and Escape each close a folder, keeping search and selection (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      final membership = [...state.webspaces[1].siteIds];
      await tester.enterText(find.byType(TextField), 'w');
      await tester.pumpAndSettle();
      final closers = <String, Future<void> Function()>{
        'tap beside': () => _tapOutside(tester),
        'Back': () async {
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();
        },
        'Escape': () async {
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
        },
      };
      for (final MapEntry(key: how, value: close) in closers.entries) {
        await tester.tap(_group('Work'));
        await tester.pumpAndSettle();
        expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
        expect(
          _group('Work').hitTestable(),
          findsNothing,
          reason: 'the grid under an open folder takes no input',
        );
        await close();
        expect(_panel, findsNothing, reason: how);
        expect(_group('Work').hitTestable(), findsOneWidget, reason: how);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'w',
          reason: how,
        );
      }
      expect(state.selected, state.webspaces[1].id);
      expect(state.webspaces[1].siteIds, membership);
      expect(state.opened, isNull);
    },
  );

  testWidgets('an empty group opens and closes', (tester) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    final state = tester.state<_LibraryHarnessState>(
      find.byType(_LibraryHarness),
    );
    await tester.tap(_group(state.webspaces.last.name));
    await tester.pumpAndSettle();
    expect(_inPanel(find.text('No sites in this webspace')), findsOneWidget);
    expect(find.byType(SiteGridTile), findsNothing);
    await _tapOutside(tester);
    expect(_panel, findsNothing);
    expect(_group('Work').hitTestable(), findsOneWidget);
  });

  testWidgets('scrolling, stray drags and taps inside a folder keep it open', (
    tester,
  ) async {
    await pumpLocalized(
      tester,
      home: const _LibraryHarness(),
      size: const Size(411, 600),
    );
    await tester.pumpAndSettle();
    await tester.tap(_group('All'));
    await tester.pumpAndSettle();
    final grid = _inPanel(find.byType(CustomScrollView));
    await tester.drag(grid, const Offset(0, -150));
    await tester.pumpAndSettle();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: grid, matching: find.byType(Scrollable)),
    );
    expect(scrollable.position.pixels, greaterThan(0));
    await tester.flingFrom(tester.getCenter(grid), const Offset(150, 0), 1000);
    await tester.pumpAndSettle();
    await tester.tap(_inPanel(find.text('8 sites')));
    await tester.pumpAndSettle();
    expect(_panel, findsOneWidget);
    expect(
      tester.state<_LibraryHarnessState>(find.byType(_LibraryHarness)).opened,
      isNull,
    );
  });

  testWidgets(
    'a folder grows out of its tile over the grid and shrinks back into it (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final well = _well(tester, name: 'Work');
      await tester.tap(_group('Work'));
      await tester.pump();
      expect(tester.getRect(_panel), well, reason: 'it starts as the tile');
      await tester.pump(const Duration(milliseconds: 60));
      final growing = tester.getRect(_panel);
      expect(_group('Work'), findsOneWidget, reason: 'the grid stays drawn');
      await tester.pumpAndSettle();
      final open = tester.getRect(_panel);
      expect(growing.width, greaterThan(well.width));
      expect(growing.width, lessThan(open.width));
      expect(open.width, greaterThan(well.width * 3));
      await _tapOutside(tester);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final shrinking = tester.getRect(_panel);
      expect(shrinking.width, lessThan(open.width));
      expect(shrinking.width, greaterThan(well.width));
      expect(
        (shrinking.center - well.center).distance,
        lessThan((open.center - well.center).distance),
        reason: 'closing heads back into the tile',
      );
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
    },
  );

  testWidgets(
    'a swipe in an open folder goes to the next webspace, selected where it comes to rest (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(_group('All'));
      await tester.pumpAndSettle();
      final all = tester.getRect(_panel);
      final swipe = await tester.startGesture(tester.getCenter(_panel));
      // The first move only claims the drag.
      await swipe.moveBy(const Offset(-kTouchSlop * 2, 0));
      await tester.pump();
      await swipe.moveBy(Offset(-all.width * .55, 0));
      await tester.pump();
      expect(
        state.selected,
        WebspaceId.all,
        reason: 'past halfway, the swipe has not come to rest yet',
      );
      expect(
        tester.getRect(_panel).height,
        all.height,
        reason: 'halfway over, the panel keeps the size of the page it leaves',
      );
      await swipe.moveBy(Offset(-all.width * .3, 0));
      await tester.pump();
      final late = tester.getRect(_panel);
      await swipe.up();
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[1].id);
      expect(_inPanel(find.text('2 sites')), findsOneWidget);
      expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
      final work = tester.getRect(_panel);
      expect(work.height, lessThan(all.height));
      expect(
        late.height,
        inExclusiveRange(work.height, all.height),
        reason: 'late in the swipe it takes the next page\'s size',
      );
      final back = await tester.startGesture(tester.getCenter(_panel));
      await back.moveBy(const Offset(kTouchSlop * 2, 0));
      await tester.pump();
      await back.moveBy(Offset(work.width * .45, 0));
      await tester.pump();
      expect(
        tester.getRect(_panel).height,
        work.height,
        reason: 'back the other way, it keeps the size of the page it leaves',
      );
      await back.up();
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[1].id);
      await tester.fling(_panel, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[2].id);
      expect(_inPanel(find.text('Site 2')), findsOneWidget);
    },
  );

  testWidgets(
    'an open folder pulled down by its top bar follows the finger: let go short it springs back, far or flung it closes (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      final open = tester.getRect(_panel);
      final bar = _inPanel(find.text('2 sites'));
      Future<TestGesture> pull(double by) async {
        final finger = await tester.startGesture(tester.getCenter(bar));
        await finger.moveBy(const Offset(0, kTouchSlop * 2));
        await tester.pump();
        await finger.moveBy(Offset(0, by));
        await tester.pump();
        return finger;
      }

      final short = await pull(40);
      final held = tester.getRect(_panel);
      expect(held.center.dy, greaterThan(open.center.dy + 30));
      expect(held.width, lessThan(open.width), reason: 'it gives up a little');
      await short.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(_panel), open, reason: 'short, it springs back');
      final far = await pull(open.height * .4);
      await far.up();
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
      expect(state.selected, state.webspaces[1].id);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await tester.flingFrom(tester.getCenter(bar), const Offset(0, 60), 1500);
      await tester.pumpAndSettle();
      expect(_panel, findsNothing, reason: 'a fling down closes it too');
    },
  );

  testWidgets(
    'the dots under an open folder show its page and go straight to another (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      Finder dot(String name) => _inPanel(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.button == true &&
              widget.properties.label == name,
        ),
      );
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      final last = state.webspaces.last;
      expect(dot(last.name), findsOneWidget);
      expect(tester.widget<Semantics>(dot('Work')).properties.selected, isTrue);
      expect(
        tester.widget<Semantics>(dot(last.name)).properties.selected,
        isFalse,
      );
      await tester.tap(dot(last.name));
      await tester.pumpAndSettle();
      expect(state.selected, last.id);
      expect(_inPanel(find.byType(SiteGridTile)), findsNothing);
      expect(
        tester.widget<Semantics>(dot(last.name)).properties.selected,
        isTrue,
      );
    },
  );

  testWidgets(
    'on a desktop a mouse drag turns a folder\'s page, and so do the arrow keys (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await tester.dragFrom(
        tester.getCenter(_panel),
        Offset(-tester.getRect(_panel).width * .7, 0),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[2].id);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[1].id);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(state.selected, state.webspaces[3].id);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(
        state.selected,
        state.webspaces[3].id,
        reason: 'the last page stays',
      );
      final add = _inPanel(find.byTooltip('Add Site'));
      Focus.of(
        tester.element(find.descendant(of: add, matching: find.byType(Icon))),
      ).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
        state.selected,
        state.webspaces[3].id,
        reason: 'with a control in the panel focused, arrows move the focus',
      );
    },
  );

  testWidgets(
    'a folder swiped to another webspace closes into that webspace\'s tile (WEBSPACE-008)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final work = _well(tester, name: 'Work');
      final privacy = _well(tester, name: 'Privacy');
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await tester.fling(_panel, const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      await tester.pump(Motion.launchBack - const Duration(milliseconds: 30));
      final landing = tester.getRect(_panel).center;
      expect(
        (landing - privacy.center).distance,
        lessThan((landing - work.center).distance),
      );
      await tester.pumpAndSettle();
      expect(_panel, findsNothing);
    },
  );

  testWidgets(
    'the home\'s add button offers a site or a webspace, and a folder\'s adds a site into it (EDIT-012)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      expect(find.text('Create Webspace'), findsOneWidget);
      await tester.tap(find.text('Add Site'));
      await tester.pumpAndSettle();
      expect(find.byType(AddSiteLine), findsOneWidget,
          reason: 'the line opens in place, not on a route of its own');
      expect(find.byType(TextField), findsOneWidget,
          reason: 'the line takes the search field\'s place');
      await tester.enterText(find.byType(TextField), 'example.org');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      expect(state.added.single.site['url'], 'https://example.org');
      expect(state.added.single.spaces, isEmpty,
          reason: 'from the home, into no folder');
      expect(find.byType(AddSiteLine), findsNothing);
      expect(state.webspacesAdded, 0);

      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add Site'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AddSiteLine), findsNothing);
      expect(state.added, hasLength(1), reason: 'a cancel adds nothing');

      await tester.tap(find.byTooltip('Add'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Create Webspace'));
      await tester.pumpAndSettle();
      expect(state.webspacesAdded, 1);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await tester.tap(_inPanel(find.byTooltip('Add Site')));
      await tester.pumpAndSettle();
      final line = _inPanel(find.descendant(
          of: find.byType(AddSiteLine), matching: find.byType(TextField)));
      await tester.enterText(line, 'example.net');
      await tester.pump();
      await tester.tap(find
          .descendant(of: find.byType(ListView), matching: find.text('example.net'))
          .last);
      await tester.pumpAndSettle();
      expect(state.added.last.site['url'], 'https://example.net');
      expect(state.added.last.spaces, {state.webspaces[1].id},
          reason: 'from a folder, into it');
    },
  );

  testWidgets(
    'only sites showing the same icon as another are marked as look-alikes, across every webspace (WEBSPACE-014)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      state.iconsExceptTwins({1, 2});
      await tester.pumpAndSettle();
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      bool lookalike(String name) => tester
          .widget<SiteGridTile>(
            find.byWidgetPredicate(
              (widget) => widget is SiteGridTile && widget.site.name == name,
            ),
          )
          .lookalike;
      expect(lookalike('GitHub'), isFalse);
      expect(
        lookalike('Site 1'),
        isTrue,
        reason: 'Site 2 shows its icon, though Work does not hold it',
      );
    },
  );

  testWidgets(
    'opening a folder keeps the chrome still and accepts Back mid-animation',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final search = tester.getRect(find.byType(TextField));
      final settings = tester.getRect(find.byTooltip('App Settings'));
      await tester.tap(_group('Work'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(WebspaceGroupTile).hitTestable(), findsNothing);
      expect(tester.getRect(find.byType(TextField)), search);
      expect(tester.getRect(find.byTooltip('App Settings')), settings);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_group('Work').hitTestable(), findsOneWidget);
      expect(find.byType(SiteGridTile), findsNothing);
      expect(tester.getRect(find.byType(TextField)), search);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'App Settings opens from the home header, with no bottom bar (WEBSPACE-002)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      expect(find.text('Sites'), findsNothing);
      await tester.tap(find.byTooltip('App Settings'));
      await tester.pump();
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      expect(find.text('Sites'), findsNothing);
      expect(find.byTooltip('App Settings').hitTestable(), findsNothing);
      await _tapOutside(tester);
      await tester.tap(find.byTooltip('App Settings'));
      await tester.pump();
      expect(state.settingsOpened, 2);
    },
  );

  testWidgets(
    'the tab tree button counts and opens the tabs of the home or the open folder (WEBSPACE-004)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      final home = find.byTooltip('Tabs');
      expect(
        find.descendant(of: home, matching: find.text('8')),
        findsOneWidget,
      );
      expect(
        tester.getRect(home).left,
        greaterThan(tester.getRect(find.byTooltip('Add')).right),
      );
      expect(
        tester.getRect(home).right,
        closeTo(
          tester.getRect(find.byTooltip('App Settings')).left,
          Spacing.sm,
        ),
        reason: 'the tab button sits beside App Settings',
      );
      state.disableTabs(state.sites[1]);
      await tester.pump();
      expect(
        find.descendant(of: home, matching: find.text('7')),
        findsOneWidget,
        reason: 'a site without tabs adds none to the count',
      );
      await tester.tap(home);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      final folder = _inPanel(find.byTooltip('Tabs'));
      expect(
        find.descendant(of: folder, matching: find.text('1')),
        findsOneWidget,
      );
      await tester.tap(folder);
      expect(state.tabsScopes, [WebspaceId.all, state.webspaces[1].id]);
      await _tapOutside(tester);
      await tester.tap(_group(state.webspaces.last.name));
      await tester.pumpAndSettle();
      expect(
        _inPanel(find.byTooltip('Tabs')),
        findsNothing,
        reason: 'a webspace without tabs has no tree',
      );
    },
  );

  testWidgets('reduced motion opens and closes a folder at once', (
    tester,
  ) async {
    await pumpLocalized(
      tester,
      home: const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: _LibraryHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_group('Work'));
    await tester.pump();
    final open = tester.getRect(_panel);
    expect(find.byType(SiteGridTile).hitTestable(), findsNWidgets(2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getRect(_panel), open);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(_panel, findsNothing);
    expect(_group('Work').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'folders preview the live members and count the hidden sites (WEBSPACE-003)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      expect(find.text('+5'), findsOneWidget);
      final all = find.byWidgetPredicate(
        (widget) => widget is WebspaceGroupTile && widget.webspace.isAll,
      );
      expect(
        find.descendant(of: all, matching: find.byIcon(Icons.check_circle)),
        findsOneWidget,
      );
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      final work = find.byKey(ValueKey(state.webspaces[1].id));
      final icons = tester.widgetList<UnifiedFaviconImage>(
        find.descendant(of: work, matching: find.byType(UnifiedFaviconImage)),
      );
      expect(icons.map((icon) => icon.url), [
        'https://site0.example.test',
        'https://site1.example.test',
      ]);
      expect(find.byType(SiteGridTile), findsNothing);
    },
  );

  testWidgets(
    'a folder shows its own sites and All every site (WEBSPACE-002, WEBSPACE-004, WEBSPACE-009)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
      expect(_inPanel(find.text('Work')), findsOneWidget);
      expect(_inPanel(find.text('2 sites')), findsOneWidget);
      expect(find.text('Site 2'), findsNothing);
      await tester.tap(find.text('Site 1'));
      expect(
        tester
            .state<_LibraryHarnessState>(find.byType(_LibraryHarness))
            .opened
            ?.name,
        'Site 1',
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceGroupTile), findsWidgets);
      await tester.tap(_group('All'));
      await tester.pumpAndSettle();
      expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(8));
    },
  );

  testWidgets(
    'webspace search finds sites by name and URL once across all groups (WEBSPACE-004)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      state.webspaces[2].siteIds.add(state.sites[0].siteId);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await _tapOutside(tester);
      final membership = {
        for (final group in state.webspaces) group.id: [...group.siteIds],
      };
      for (final query in ['  gItHuB  ', 'SITE0.EXAMPLE']) {
        await tester.enterText(find.byType(TextField), query);
        await tester.pumpAndSettle();
        expect(find.byType(WebspaceGroupTile), findsNothing);
        expect(find.byType(SiteGridTile), findsOneWidget);
        final result = tester.widget<SiteGridTile>(find.byType(SiteGridTile));
        expect(result.site, same(state.sites[0]));
        expect(result.webspaces.map((w) => w.name), ['Work', 'Privacy']);
        for (final group in result.webspaces) {
          expect(
            find.descendant(
              of: find.byType(SiteGridTile),
              matching: find.text(group.name),
            ),
            findsOneWidget,
          );
          expect(
            tester
                .widgetList<DecoratedBox>(
                  find.descendant(
                    of: find.byType(SiteGridTile),
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .any(
                  (box) =>
                      (box.decoration as BoxDecoration).color ==
                      LibraryStyle.group(Brightness.light, id: group.id),
                ),
            isTrue,
          );
        }
        await tester.tap(find.text('GitHub'));
        expect(state.opened, same(state.sites[0]));
      }
      // Site 7 belongs to no named group and is outside the selected Work group.
      await tester.enterText(find.byType(TextField), 'site7.example');
      await tester.pumpAndSettle();
      expect(find.byType(SiteGridTile), findsOneWidget);
      expect(
        tester.widget<SiteGridTile>(find.byType(SiteGridTile)).webspaces,
        isEmpty,
      );
      await tester.tap(find.text('Site 7'));
      expect(state.opened, same(state.sites[7]));
      expect(state.selected, state.webspaces[1].id);
      expect({
        for (final group in state.webspaces) group.id: group.siteIds,
      }, membership);
      await tester.enterText(find.byType(TextField), 'no-such-site');
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);
      expect(find.byType(WebspaceGroupTile), findsNothing);
      expect(find.byType(SiteGridTile), findsNothing);
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.byType(WebspaceGroupTile), findsNWidgets(4));
      expect(find.byType(SiteGridTile), findsNothing);
    },
  );

  testWidgets(
    'site results bound membership labels and expose all names (WEBSPACE-004)',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        state.webspaces[2].siteIds.add(state.sites[0].siteId);
        state.webspaces.last.siteIds.add(state.sites[0].siteId);
        state.webspaces.add(
          Webspace(name: 'Research', siteIds: [state.sites[0].siteId]),
        );
        await tester.enterText(find.byType(TextField), 'GitHub');
        await tester.pumpAndSettle();
        final result = find.byType(SiteGridTile);
        expect(result, findsOneWidget);
        expect(find.text('Work'), findsOneWidget);
        expect(find.text('Privacy'), findsOneWidget);
        expect(find.text('+2'), findsOneWidget);
        expect(find.text('Research'), findsNothing);
        expect(find.text(state.webspaces[3].name), findsNothing);
        expect(
          tester.getSemantics(result).getSemanticsData().label,
          contains('Work, Privacy, ${state.webspaces[3].name}, Research'),
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'webspace search shows matching groups and sites together, under an open folder (WEBSPACE-004)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      state.sites[2].name = 'Work chat';
      await tester.enterText(find.byType(TextField), 'wOrK');
      await tester.pumpAndSettle();
      expect(_group('Work'), findsOneWidget);
      expect(find.byType(WebspaceGroupTile), findsOneWidget);
      expect(find.byType(SiteGridTile), findsOneWidget);
      expect(find.text('Work chat'), findsOneWidget);
      expect(find.text('No matches'), findsNothing);
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
      expect(_inPanel(find.text('Work chat')), findsNothing);
      await _tapOutside(tester);
      expect(find.text('Work chat').hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'workspace management remains available without inline destructive actions (WEBSPACE-006, WEBSPACE-007)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.delete_outline), findsNothing);
      await tester.longPress(_group('Work'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      expect(state.edited, same(state.webspaces[1]));
      await tester.longPress(_group('All'));
      await tester.pumpAndSettle();
      expect(find.text('Delete'), findsNothing);
      await tester.tapAt(const Offset(780, 10));
      await tester.pumpAndSettle();
      await tester.longPress(_group('Work'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(state.deleted, same(state.webspaces[1]));
    },
  );

  testWidgets(
    'folders move by dragging, not from their menu; a screen reader moves them too (WEBSPACE-011)',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        await tester.longPress(_group('Work'));
        await tester.pumpAndSettle();
        expect(find.text('Edit'), findsOneWidget);
        expect(find.byIcon(Icons.arrow_downward), findsNothing);
        expect(find.byIcon(Icons.arrow_upward), findsNothing);
        await tester.tapAt(const Offset(780, 10));
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        await _semanticMove(tester, of: _group('Work'), label: 'Move down');
        await tester.pumpAndSettle();
        expect(state.webspaces.map((w) => w.name).take(3), [
          'All',
          'Privacy',
          'Work',
        ]);
        expect(
          tester
              .getSemantics(_group('Privacy'))
              .getSemanticsData()
              .customSemanticsActionIds,
          isNot(
            contains(
              CustomSemanticsAction.getIdentifier(
                const CustomSemanticsAction(label: 'Move up'),
              ),
            ),
          ),
          reason: 'nothing takes the place of "All"',
        );
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'a long-pressed folder lifts: let go for its menu, drop it on another to move it (WEBSPACE-009)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      List<String> names() => [for (final w in state.webspaces) w.name];
      final before = names();
      final gesture = await tester.startGesture(
        tester.getCenter(_group('Work')),
      );
      await tester.pump(const Duration(milliseconds: 600));
      expect(
        find.text('Work'),
        findsNWidgets(2),
        reason: 'the lifted copy rides under the finger',
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      await tester.tapAt(const Offset(780, 10));
      await tester.pumpAndSettle();
      expect(names(), before);
      await _lift(tester, from: _group('Privacy'), to: _group('Work'));
      expect(find.text('Edit'), findsNothing, reason: 'a drag opens no menu');
      expect(names().take(3), ['All', 'Privacy', 'Work']);
      await _lift(tester, from: _group('Work'), to: _group('All'));
      await _lift(tester, from: _group('All'), to: _group('Work'));
      expect(names().take(3), ['All', 'Privacy', 'Work']);
      await tester.enterText(find.byType(TextField), 'r');
      await tester.pumpAndSettle();
      await _lift(tester, from: _group('Work'), to: _group('Privacy'));
      expect(names().take(3), [
        'All',
        'Privacy',
        'Work',
      ], reason: 'a filtered grid does not reorder');
    },
  );

  testWidgets('a slow tap, let go before the lift, still opens a site', (
    tester,
  ) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    final state = tester.state<_LibraryHarnessState>(
      find.byType(_LibraryHarness),
    );
    await tester.tap(_group('Work'));
    await tester.pumpAndSettle();
    final press = await tester.startGesture(
      tester.getCenter(find.text('GitHub')),
    );
    await tester.pump(const Duration(milliseconds: 420));
    await press.up(timeStamp: const Duration(milliseconds: 420));
    await tester.pumpAndSettle();
    expect(state.opened, same(state.sites[0]));
    expect(state.menuFor, isNull);
  });

  testWidgets(
    'a long-pressed site in a folder lifts: let go for its menu, drop it on another to move it (WEBSPACE-011)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.more_vert), findsNothing);
      await _lift(tester, from: find.text('GitHub'));
      expect(state.menuFor, same(state.sites[0]));
      expect(state.siteMoves, isEmpty);
      expect(_panel, findsOneWidget);
      await _lift(tester, from: find.text('GitHub'), to: find.text('Site 1'));
      expect(state.siteMoves, [(0, 1)]);
      expect(state.opened, isNull);
      expect(_panel, findsOneWidget, reason: 'a drag keeps the folder open');
    },
  );

  testWidgets(
    'icons the grid moves slide there from their old place, with no flash at the new one (WEBSPACE-011)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final before = _well(tester, name: 'Work');
      final privacy = _well(tester, name: 'Privacy');
      final semantics = tester.ensureSemantics();
      await _semanticMove(tester, of: _group('Work'), label: 'Move down');
      await tester.pump();
      expect(
        _well(tester, name: 'Work'),
        before,
        reason: 'the first frame after the move still shows it where it was',
      );
      await tester.pump();
      await tester.pump(Motion.settle ~/ 3);
      final sliding = _well(tester, name: 'Work').center;
      expect(sliding.dx, greaterThan(before.center.dx));
      expect(sliding.dx, lessThan(privacy.center.dx));
      await tester.pumpAndSettle();
      expect(_well(tester, name: 'Work'), privacy);
      expect(_well(tester, name: 'Privacy'), before);
      semantics.dispose();
    },
  );

  testWidgets(
    'a lifted folder makes room where it hovers, and keeps the place it showed wherever it is let go (WEBSPACE-011)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      final work = _well(tester, name: 'Work');
      final privacy = _well(tester, name: 'Privacy');
      final drag = await tester.startGesture(privacy.center);
      await tester.pump(const Duration(milliseconds: 600));
      await drag.moveTo(work.center);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(
        state.webspaces.map((w) => w.name).take(3),
        ['All', 'Work', 'Privacy'],
        reason: 'nothing is saved while the drag is in flight',
      );
      expect(
        _well(tester, name: 'Work').center.dx,
        greaterThan(work.center.dx),
        reason: 'Work made room for Privacy',
      );
      await drag.moveTo(const Offset(400, 590));
      await tester.pump();
      await drag.up();
      await tester.pumpAndSettle();
      expect(state.webspaces.map((w) => w.name).take(3), [
        'All',
        'Privacy',
        'Work',
      ]);
      expect(find.text('Edit'), findsNothing);
    },
  );

  testWidgets('a lift that wandered and came back opens no menu', (
    tester,
  ) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    final state = tester.state<_LibraryHarnessState>(
      find.byType(_LibraryHarness),
    );
    final privacy = _well(tester, name: 'Privacy');
    final drag = await tester.startGesture(privacy.center);
    await tester.pump(const Duration(milliseconds: 600));
    await drag.moveTo(_well(tester, name: 'Work').center);
    await tester.pumpAndSettle();
    await drag.moveTo(privacy.center);
    await tester.pumpAndSettle();
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.text('Edit'), findsNothing);
    expect(state.webspaces.map((w) => w.name).take(3), [
      'All',
      'Work',
      'Privacy',
    ]);
  });

  testWidgets('on a wide screen the grids use the width', (tester) async {
    await pumpLocalized(
      tester,
      home: const _LibraryHarness(),
      size: const Size(1600, 900),
    );
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(TextField)).width, greaterThan(1200));
    await tester.tap(_group('All'));
    await tester.pumpAndSettle();
    final tops = {
      for (final tile in tester.widgetList<SiteGridTile>(
        _inPanel(find.byType(SiteGridTile)),
      ))
        tester.getRect(find.byWidget(tile)).top,
    };
    expect(tops.length, lessThanOrEqualTo(2), reason: '8 sites in 2 rows');
    expect(tester.getRect(_panel).width, greaterThan(800));
  });

  testWidgets(
    'the icon size Appearance sets sizes every icon at once: wells in grids '
    'and rows, and Grid lays fewer to a row as they grow (WEBSPACE-017)',
    (tester) async {
      addTearDown(
        () => AppPref.libraryIconSize.debugValue =
            AppPref.libraryIconSize.fallback,
      );
      Future<({double well, int across, double row})> measure(int size) async {
        AppPref.libraryIconSize.debugValue = size;
        AppPref.libraryLayout.debugValue = LibraryLayout.grid.name;
        await pumpLocalized(
          tester,
          home: const _LibraryHarness(),
          size: const Size(800, 900),
        );
        await tester.pumpAndSettle();
        await tester.tap(_group('All'));
        await tester.pumpAndSettle();
        final grid = (
          well: tester.getRect(_siteWell(0)).width,
          across: _across(
            tester,
            of: _inPanel(find.byType(SiteGridTile)),
          ).count,
        );
        AppPref.libraryLayout.debugValue = LibraryLayout.list.name;
        await tester.pumpAndSettle();
        final row = tester.getRect(_siteWell(0)).width;
        await tester.pumpWidget(const SizedBox());
        return (well: grid.well, across: grid.across, row: row);
      }

      final normal = await measure(100);
      final large = await measure(LibraryStyle.iconSizeMax);
      final small = await measure(LibraryStyle.iconSizeMin);
      expect(normal.well, moreOrLessEquals(LibraryStyle.siteWell));
      expect(large.well, moreOrLessEquals(LibraryStyle.siteWell * 1.4));
      expect(small.well, moreOrLessEquals(LibraryStyle.siteWell * .8));
      expect(large.row, moreOrLessEquals(LibraryStyle.rowWell * 1.4));
      expect(small.row, moreOrLessEquals(LibraryStyle.rowWell * .8));
      expect(large.across, lessThan(normal.across));
      expect(small.across, greaterThan(normal.across));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a dropped icon lands from where it was let go', (tester) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    final work = _well(tester, name: 'Work');
    final privacy = _well(tester, name: 'Privacy');
    final drag = await tester.startGesture(privacy.center);
    await tester.pump(const Duration(milliseconds: 600));
    final release = work.center + const Offset(0, 30);
    await drag.moveTo(release);
    await tester.pump();
    await drag.up();
    await tester.pump();
    await tester.pump();
    final landing = _well(tester, name: 'Privacy').center;
    expect(
      (landing - release).distance,
      lessThan((landing - work.center).distance + 1),
    );
    expect(
      (landing - privacy.center).distance,
      greaterThan(work.width),
      reason: 'it lands from the drop, not from where the drag began',
    );
    await tester.pumpAndSettle();
    expect(_well(tester, name: 'Privacy'), work);
  });

  testWidgets('scrolling a grid never slides its icons', (tester) async {
    await pumpLocalized(
      tester,
      home: const _LibraryHarness(),
      size: const Size(411, 600),
    );
    await tester.pumpAndSettle();
    await tester.tap(_group('All'));
    await tester.pumpAndSettle();
    final tile = _inPanel(find.byType(SiteGridTile)).at(4);
    final before = tester.getRect(tile);
    final grid = _inPanel(find.byType(CustomScrollView));
    await tester.drag(grid, const Offset(0, -60));
    await tester.pump();
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: grid, matching: find.byType(Scrollable)),
    );
    expect(
      tester.getRect(tile),
      before.shift(Offset(0, -scrollable.position.pixels)),
    );
  });

  testWidgets('a search crossfades in and out of the groups', (tester) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'github');
    await tester.pump();
    await tester.pump(Motion.reveal ~/ 2);
    final fades = tester
        .widgetList<FadeTransition>(
          find.descendant(
            of: find.byType(AnimatedSwitcher),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((f) => f.opacity.value);
    expect(fades.any((o) => o > 0 && o < 1), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(WebspaceGroupTile), findsNothing);
    expect(find.byType(SiteGridTile), findsOneWidget);
  });

  for (final width in [320.0, 411.0, 800.0]) {
    for (final scale in [1.0, 1.3, 2.0]) {
      for (final brightness in Brightness.values) {
        testWidgets(
          'folder and site grids at $width, ${scale}x, ${brightness.name} (DESIGN-006)',
          (tester) async {
            setViewSize(tester, size: Size(width, 800));
            await tester.pumpWidget(
              localizedApp(
                MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 800),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: const _LibraryHarness(),
                ),
                theme: ThemeData(
                  colorScheme: buildAccentColorScheme(
                    accentBlue,
                    brightness: brightness,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.scrollUntilVisible(
              _group('Work'),
              200,
              scrollable: find
                  .descendant(
                    of: find.byKey(const PageStorageKey('webspace-groups')),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            );
            await tester.pumpAndSettle();
            await tester.tap(_group('Work'));
            await tester.pumpAndSettle();
            expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
            expect(tester.takeException(), isNull);
            await _tapOutside(tester);
            final state = tester.state<_LibraryHarnessState>(
              find.byType(_LibraryHarness),
            );
            state.webspaces[1].name = state.webspaces.last.name;
            state.webspaces[2].siteIds.add(state.sites[0].siteId);
            state.webspaces.last.siteIds.add(state.sites[0].siteId);
            await tester.enterText(find.byType(TextField), 'site0.example');
            await tester.pumpAndSettle();
            expect(find.byType(SiteGridTile), findsOneWidget);
            expect(find.text('+1'), findsOneWidget);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets('a folder opens and searches right-to-left', (tester) async {
    await pumpLocalized(
      tester,
      home: const _LibraryHarness(),
      locale: const Locale('ar'),
      size: const Size(393, 852),
    );
    await tester.pumpAndSettle();
    expect(
      Directionality.of(tester.element(find.byType(WebspaceLibrary))),
      TextDirection.rtl,
    );
    final well = _well(tester, name: 'Work');
    await tester.tap(_group('Work'));
    await tester.pump();
    expect(tester.getRect(_panel), well);
    await tester.pump(const Duration(milliseconds: 50));
    final entering = tester.getRect(_panel);
    await tester.pumpAndSettle();
    expect(_inPanel(find.byType(SiteGridTile)), findsNWidgets(2));
    expect(entering.width, lessThan(tester.getRect(_panel).width));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the switch turns every folder into rows and back, its icons gliding with their places as the panel fits them (WEBSPACE-015)',
    (tester) async {
      await pumpLocalized(
        tester,
        home: const _LibraryHarness(),
        size: const Size(411, 900),
      );
      await tester.pumpAndSettle();
      await tester.tap(_group('All'));
      await tester.pumpAndSettle();
      final tiles = _inPanel(find.byType(SiteGridTile));
      final gridTile = tester.getRect(tiles.at(1));
      final gridWell = tester.getRect(_siteWell(1));
      expect(_inPanel(find.text('site1.example.test')), findsNothing);

      await tester.tap(_inPanel(find.byTooltip('List view')));
      await tester.pump();
      await tester.pump(Motion.layoutMorph ~/ 2);
      final turning = tester.getRect(_siteWell(1));
      expect(
        turning.width,
        inExclusiveRange(LibraryStyle.rowWell, LibraryStyle.siteWell),
      );
      expect(
        tester.getRect(tiles.at(1)),
        tester.getRect(
          find.ancestor(
            of: tiles.at(1),
            matching: find.byType(LauncherCell<int>),
          ),
        ),
        reason: 'an icon goes with its place as the layout turns, not after it',
      );
      await tester.pumpAndSettle();

      expect(AppPref.libraryLayout.value, LibraryLayout.list.name);
      expect(
        (await SharedPreferences.getInstance()).getString(
          AppPref.libraryLayout.key,
        ),
        LibraryLayout.list.name,
      );
      final panel = tester.getRect(_panel);
      final rows = [for (var i = 0; i < 8; i++) tester.getRect(tiles.at(i))];
      for (final (i, row) in rows.indexed) {
        expect(row.width, panel.width - Spacing.sm * 2);
        if (i > 0) expect(row.top, rows[i - 1].bottom);
      }
      expect(_inPanel(find.text('site1.example.test')), findsOneWidget);
      expect(
        tester.getRect(_siteWell(1)),
        SiteGridTile.wellIn(rows[1], list: 1, direction: TextDirection.ltr),
      );
      expect(
        rows.last.bottom + Spacing.sm + LibraryStyle.pageDots,
        moreOrLessEquals(panel.bottom, epsilon: 1),
        reason: 'the panel is as tall as its rows',
      );
      expect(
        turning.center.dx,
        inExclusiveRange(
          tester.getRect(_siteWell(1)).center.dx,
          gridWell.center.dx,
        ),
      );

      Finder dot(String name) => _inPanel(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.button == true &&
              widget.properties.label == name,
        ),
      );
      await tester.tap(dot('Privacy'));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_inPanel(find.byType(SiteGridTile))).width,
        tester.getRect(_panel).width - Spacing.sm * 2,
        reason: 'every folder shows rows',
      );

      await tester.tap(_inPanel(find.byTooltip('Grid view')));
      await tester.pumpAndSettle();
      await tester.tap(dot('All'));
      await tester.pumpAndSettle();
      expect(tester.getRect(tiles.at(1)), gridTile);
      expect(AppPref.libraryLayout.value, LibraryLayout.grid.name);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a site in a row opens from and closes into its row\'s icon (WEBSPACE-015)',
    (tester) async {
      AppPref.libraryLayout.debugValue = LibraryLayout.list.name;
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      expect(
        state.library.currentState!.siteWell(state.sites[1].siteId),
        tester.getRect(_siteWell(1)),
      );
      expect(tester.getSize(_siteWell(1)).width, LibraryStyle.siteWell);
      expect(tester.getRect(_siteWell(1)).width, LibraryStyle.rowWell);
    },
  );

  testWidgets('rows reorder by dragging as icons do (WEBSPACE-015)', (
    tester,
  ) async {
    AppPref.libraryLayout.debugValue = LibraryLayout.list.name;
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    await tester.tap(_group('Work'));
    await tester.pumpAndSettle();
    final state = tester.state<_LibraryHarnessState>(
      find.byType(_LibraryHarness),
    );
    final rows = _inPanel(find.byType(SiteGridTile));
    await _lift(tester, from: rows.at(0), to: rows.at(1));
    expect(state.siteMoves, [(0, 1)]);
    expect(_panel, findsOneWidget);
  });

  testWidgets(
    'the home\'s own switch turns the webspaces into rows and back, apart from the folders (WEBSPACE-015)',
    (tester) async {
      await pumpLocalized(
        tester,
        home: const _LibraryHarness(),
        size: const Size(411, 900),
      );
      await tester.pumpAndSettle();
      final gridTile = tester.getRect(_groupTile('Work'));
      final gridWell = _well(tester, name: 'Work');

      await tester.tap(find.byTooltip('List view'));
      await tester.pump();
      await tester.pump(Motion.layoutMorph ~/ 2);
      final turning = _well(tester, name: 'Work');
      expect(
        turning.width,
        inExclusiveRange(LibraryStyle.rowWell, LibraryStyle.siteWell),
      );
      expect(
        tester.getRect(_groupTile('Work')),
        tester.getRect(
          find.ancestor(
            of: _groupTile('Work'),
            matching: find.byType(LauncherCell<WebspaceId>),
          ),
        ),
        reason: 'a webspace goes with its place as the layout turns',
      );
      await tester.pumpAndSettle();

      expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.list.name);
      expect(
        AppPref.libraryLayout.value,
        LibraryLayout.grid.name,
        reason: 'folders keep theirs',
      );
      expect(
        (await SharedPreferences.getInstance()).getString(
          AppPref.libraryWebspaceLayout.key,
        ),
        LibraryLayout.list.name,
      );
      final rows = [
        for (final name in ['All', 'Work', 'Privacy'])
          tester.getRect(_groupTile(name)),
      ];
      for (final (i, row) in rows.indexed) {
        expect(row.width, 411);
        if (i > 0) expect(row.top, rows[i - 1].bottom);
      }
      final rowWell = _well(tester, name: 'Work');
      expect(
        rowWell,
        WebspaceGroupTile.wellIn(
          rows[1],
          list: 1,
          direction: TextDirection.ltr,
        ),
      );
      expect(
        turning.center.dx,
        inExclusiveRange(rowWell.center.dx, gridWell.center.dx),
      );

      await tester.tap(_group('Work'));
      await tester.pump();
      expect(
        tester.getRect(_panel),
        rowWell,
        reason: 'the folder grows out of its row\'s cluster',
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(_inPanel(find.byType(SiteGridTile)).first).width,
        lessThan(tester.getRect(_panel).width / 2),
        reason: 'the folder keeps its grid',
      );
      await _tapOutside(tester);

      await tester.enterText(find.byType(TextField), 'work');
      await tester.pumpAndSettle();
      expect(tester.getRect(_groupTile('Work')).width, 411);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Grid view'));
      await tester.pumpAndSettle();
      expect(tester.getRect(_groupTile('Work')), gridTile);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('webspace rows reorder by dragging (WEBSPACE-015)', (
    tester,
  ) async {
    AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    final state = tester.state<_LibraryHarnessState>(
      find.byType(_LibraryHarness),
    );
    await _lift(tester, from: _groupTile('Privacy'), to: _groupTile('Work'));
    expect([for (final w in state.webspaces) w.name].take(3), [
      'All',
      'Privacy',
      'Work',
    ]);
  });

  testWidgets(
    'Auto packs each level as the drawer does: one column of rows, more once '
    'they fill it, then smaller icons, scrolling only past the most columns, '
    'again as the window resizes (WEBSPACE-015)',
    (tester) async {
      for (final pref in [
        AppPref.libraryLayout,
        AppPref.libraryWebspaceLayout,
      ]) {
        pref.debugValue = LibraryLayout.auto.name;
      }
      await pumpLocalized(
        tester,
        home: const _LibraryHarness(),
        size: const Size(393, 852),
      );
      await tester.pumpAndSettle();
      final harness = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      expect(_across(tester, of: _homeTiles), (count: 1, list: 1.0));
      await tester.tap(_group('All'));
      await tester.pumpAndSettle();
      final sites = _inPanel(find.byType(SiteGridTile));
      expect(
        _across(tester, of: sites),
        (count: 1, list: 1.0),
        reason: 'eight sites fill a column of rows',
      );
      harness.addSites(4);
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: sites),
        (count: 2, list: 1.0),
        reason: 'twelve overflow one column, and two still fit as rows',
      );
      // The page's own, nearest the icons, inside the pages' sideways one.
      final scroll = find
          .ancestor(of: sites.first, matching: find.byType(Scrollable))
          .first;
      harness.addSites(10);
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: sites),
        (count: 2, list: 1.0),
        reason: 'two columns of rows hold twenty-two',
      );
      expect(
        tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        lessThan(1),
        reason: 'all twenty-two in view',
      );
      harness.addSites(1);
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: sites),
        (count: 4, list: 0.0),
        reason: 'twenty-three overflow two columns of rows; smaller icons '
            'four across hold them',
      );
      expect(
        tester.getRect(_siteWell(0)).width,
        lessThan(LibraryStyle.siteWell),
      );
      expect(
        tester
            .widgetList<Text>(
              find.descendant(of: sites.first, matching: find.byType(Text)),
            )
            .first
            .maxLines,
        1,
        reason: 'a packed icon\'s name is one line',
      );
      expect(
        tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        lessThan(1),
        reason: 'all twenty-three in view',
      );
      harness.addSites(2);
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: sites),
        (count: 4, list: 0.0),
        reason: 'four across is the most, as the drawer\'s',
      );
      expect(
        tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        greaterThan(1),
        reason: 'past what four across hold, they scroll',
      );

      // Halfway to Work, each page lays out by its own count.
      final gesture = await tester.startGesture(
        tester.getCenter(_panel) + const Offset(100, 0),
      );
      await gesture.moveBy(const Offset(-kTouchSlop - 1, 0));
      await gesture.moveBy(const Offset(-150, 0));
      await tester.pump();
      final workTile = find.byWidgetPredicate(
        (widget) =>
            widget is SiteGridTile &&
            identical(widget.site, harness.sites[0]) &&
            widget.list == 1,
      );
      expect(_inPanel(workTile), findsOneWidget, reason: 'Work holds two');
      await gesture.up();
      await tester.pumpAndSettle();
      await _tapOutside(tester);

      // A shorter window holds fewer of each.
      setViewSize(tester, size: const Size(393, 300));
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: _homeTiles),
        (count: 2, list: 1.0),
        reason: 'four webspaces overflow a short column of rows',
      );
      setViewSize(tester, size: const Size(393, 260));
      await tester.pumpAndSettle();
      expect(
        _across(tester, of: _homeTiles).list,
        0.0,
        reason: 'nor do two columns of rows hold them',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'on a window wider than a phone Auto takes another column once one fills '
    'most of the height, short of the window\'s edge (WEBSPACE-015)',
    (tester) async {
      for (final pref in [
        AppPref.libraryLayout,
        AppPref.libraryWebspaceLayout,
      ]) {
        pref.debugValue = LibraryLayout.auto.name;
      }
      Future<int> across({required double width, required int sites}) async {
        await pumpLocalized(
          tester,
          home: const _LibraryHarness(),
          size: Size(width, 700),
        );
        await tester.pumpAndSettle();
        tester
            .state<_LibraryHarnessState>(find.byType(_LibraryHarness))
            .addSites(sites - 8);
        await tester.pumpAndSettle();
        await tester.tap(_group('All'));
        await tester.pumpAndSettle();
        final count = _across(
          tester,
          of: _inPanel(find.byType(SiteGridTile)),
        ).count;
        await tester.pumpWidget(const SizedBox());
        return count;
      }

      var phone = 8;
      while (await across(width: 393, sites: phone + 1) == 1) {
        phone++;
      }
      expect(
        await across(width: 1280, sites: phone),
        2,
        reason: 'a phone\'s column holds $phone; a wide window\'s, as tall, '
            'stops short of that',
      );
      var wide = 8;
      while (await across(width: 1280, sites: wide + 1) == 1) {
        wide++;
      }
      expect(
        wide,
        inInclusiveRange(
          (phone * LibraryStyle.packedFill).floor() - 1,
          (phone * LibraryStyle.packedFill).ceil(),
        ),
        reason: 'it fills about ${LibraryStyle.packedFill} of the height',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'on a wide window List is one column of rows across the level, and so is '
    'Auto while one column holds every item, as the drawer packs '
    '(WEBSPACE-015)',
    (tester) async {
      for (final layout in [LibraryLayout.list, LibraryLayout.auto]) {
        AppPref.libraryWebspaceLayout.debugValue = layout.name;
        AppPref.libraryLayout.debugValue = layout.name;
        await pumpLocalized(
          tester,
          home: const _LibraryHarness(),
          size: const Size(1280, 800),
        );
        await tester.pumpAndSettle();
        expect(_across(tester, of: _homeTiles), (count: 1, list: 1.0));
        final level = tester.getRect(
          find.ancestor(
            of: _groupTile('All'),
            matching: find.byType(CustomScrollView),
          ),
        );
        expect(
          tester.getRect(_groupTile('All')).width,
          greaterThan(level.width * .9),
          reason: '${layout.name}: a row runs the level\'s width',
        );
        await tester.tap(_group('All'));
        await tester.pumpAndSettle();
        expect(
          _across(tester, of: _inPanel(find.byType(SiteGridTile))),
          (count: 1, list: 1.0),
          reason: '${layout.name}: the folder\'s rows are one column too',
        );
        await tester.pumpWidget(const SizedBox());
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the switch offers Auto, Grid and List, and marks the one in use', (
    tester,
  ) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    bool? selected(String label) => tester
        .widget<Semantics>(
          find.byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                widget.properties.button == true &&
                widget.properties.label == label,
          ),
        )
        .properties
        .selected;
    expect(selected('Grid view'), isTrue);
    await tester.tap(find.byTooltip('Automatic layout'));
    await tester.pumpAndSettle();
    expect(AppPref.libraryWebspaceLayout.value, LibraryLayout.auto.name);
    expect(selected('Automatic layout'), isTrue);
    expect(selected('Grid view'), isFalse);
  });

  testWidgets(
    'a webspace\'s glyph leads its name on the home and in its folder, and '
    'the home\'s title carries the app\'s logo (WEBSPACE-016)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      expect(find.byType(AccentLogo), findsOneWidget);
      expect(
        tester.getRect(find.byType(AccentLogo)).right,
        lessThan(tester.getRect(find.text('Webspaces')).left),
        reason: 'the logo sits before the title',
      );
      expect(find.byIcon(Icons.work_outline), findsNothing);
      state.giveGlyph(WebspaceGlyph.work, to: 'Work');
      await tester.pumpAndSettle();
      // The glyph's placeholder is part of the name's text now.
      final work = find.byWidgetPredicate(
        (widget) =>
            widget is WebspaceGroupTile && widget.webspace.name == 'Work',
      );
      expect(
        find.descendant(of: work, matching: find.byIcon(Icons.work_outline)),
        findsOneWidget,
      );
      await tester.tap(work);
      await tester.pumpAndSettle();
      expect(_inPanel(find.byIcon(Icons.work_outline)), findsOneWidget);
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
      await _tapOutside(tester);
      expect(
        find.descendant(of: work, matching: find.byIcon(Icons.work_outline)),
        findsOneWidget,
        reason: 'and in its row',
      );
    },
  );

  testWidgets(
    'an open folder\'s name is renamed in place, as a launcher\'s is, and its '
    'glyph is picked from beside it (WEBSPACE-018)',
    (tester) async {
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final harness = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      final work = harness.webspaces[1].id;
      final title = _inPanel(find.byType(EditableWebspaceName));
      Finder named(String name) =>
          find.descendant(of: title, matching: find.text(name));
      Future<void> rename(String name, {required bool hold}) async {
        await (hold
            ? tester.longPress(named(harness.webspaces[1].name))
            : tester.tap(named(harness.webspaces[1].name)));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(of: title, matching: find.byType(TextField)),
          name,
        );
      }

      await tester.tap(_group('Work'));
      await tester.pumpAndSettle();
      await rename('Projects', hold: false);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(harness.retitled, [(work, (name: 'Projects', glyph: null))]);
      expect(named('Projects'), findsOneWidget);
      expect(
        find.descendant(of: title, matching: find.byType(TextField)),
        findsNothing,
      );

      await rename(' Projects ', hold: true);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(harness.retitled, hasLength(1), reason: 'the same name again');

      await rename('Labs', hold: false);
      await tester.tap(
        find.descendant(of: title, matching: find.byTooltip('Icon')),
      );
      await tester.pumpAndSettle();
      expect(
        harness.retitled.last,
        (work, (name: 'Labs', glyph: null)),
        reason: 'leaving the field keeps what was typed',
      );
      await tester.tap(find.byTooltip('Code'));
      await tester.pumpAndSettle();
      expect(harness.retitled.last, (
        work,
        (name: 'Labs', glyph: WebspaceGlyph.code),
      ));
      expect(
        find.descendant(of: title, matching: find.byIcon(Icons.code)),
        findsOneWidget,
      );

      await tester.tap(find.descendant(of: title, matching: find.byIcon(Icons.code)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('No icon'));
      await tester.pumpAndSettle();
      expect(harness.retitled.last, (work, (name: 'Labs', glyph: null)));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('All\'s name in its open folder stays as it is (WEBSPACE-018)', (
    tester,
  ) async {
    await pumpLocalized(tester, home: const _LibraryHarness());
    await tester.pumpAndSettle();
    await tester.tap(_group('All'));
    await tester.pumpAndSettle();
    final title = _inPanel(find.byType(EditableWebspaceName));
    await tester.tap(find.descendant(of: title, matching: find.text('All')));
    await tester.pumpAndSettle();
    await tester.longPress(
      find.descendant(of: title, matching: find.text('All')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: title, matching: find.byType(TextField)),
      findsNothing,
    );
    expect(
      tester
          .state<_LibraryHarnessState>(find.byType(_LibraryHarness))
          .retitled,
      isEmpty,
    );
  });

  testWidgets('reduced motion turns a folder into rows at once', (
    tester,
  ) async {
    await pumpLocalized(
      tester,
      home: const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: _LibraryHarness(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(_group('Work'));
    await tester.pumpAndSettle();
    await tester.tap(_inPanel(find.byTooltip('List view')));
    await tester.pump();
    expect(tester.getRect(_siteWell(0)).width, LibraryStyle.rowWell);
  });

  group('every site on the home (WEBSPACE-022)', () {
    setUp(() {
      AppPref.libraryHomeSites.debugValue = true;
      addTearDown(
        () => AppPref.libraryHomeSites.debugValue =
            AppPref.libraryHomeSites.fallback,
      );
    });

    final homeSites = find.byType(SiteGridTile);

    testWidgets(
      'WEBSPACE-022 every site comes first, labelled, and the webspaces '
      'after it, All not among them',
      (tester) async {
        await _tall(tester);
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        expect(
          tester.getTopLeft(find.text('Sites')).dy,
          lessThan(tester.getTopLeft(homeSites.first).dy),
        );
        expect(
          tester.widget<SiteGridTile>(homeSites.first).site,
          same(state.sites.first),
        );
        expect(
          [
            for (final w in tester.widgetList<SiteGridTile>(homeSites).first
                .webspaces)
              w.name,
          ],
          ['Work'],
          reason: 'a site is labelled with the webspaces it is in, but All',
        );
        expect(
          tester.getTopLeft(find.text('Webspaces').last).dy,
          greaterThan(tester.getTopLeft(homeSites.last).dy),
        );
        expect(_group('All'), findsNothing);
        expect(_group('Work'), findsOneWidget);
      },
    );

    testWidgets('WEBSPACE-022 a site on the home opens with one tap', (
      tester,
    ) async {
      await _tall(tester);
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      await tester.tap(find.text('GitHub'));
      await tester.pumpAndSettle();
      expect(state.opened, same(state.sites.first));
      expect(_panel, findsNothing, reason: 'no folder opened on the way');
    });

    testWidgets(
      'WEBSPACE-022 with All the only webspace the home holds its sites '
      'alone',
      (tester) async {
        await _tall(tester);
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        tester
            .state<_LibraryHarnessState>(find.byType(_LibraryHarness))
            .onlyAll();
        await tester.pumpAndSettle();
        expect(homeSites, findsWidgets);
        expect(_homeTiles, findsNothing);
        expect(find.text('Webspaces'), findsOneWidget,
            reason: 'only the title says it; no heading over no webspaces');
      },
    );

    testWidgets('WEBSPACE-022 sites are listed the most recently used first', (
      tester,
    ) async {
      await _tall(tester);
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final state = tester.state<_LibraryHarnessState>(
        find.byType(_LibraryHarness),
      );
      List<WebViewModel> listed() => [
        for (final tile in tester.widgetList<SiteGridTile>(homeSites)) tile.site,
      ];
      expect(listed(), state.sites, reason: 'used together, in their order');
      state.use(state.sites[5]);
      await tester.pumpAndSettle();
      expect(listed(), [
        state.sites[5],
        ...state.sites.where((s) => !identical(s, state.sites[5])),
      ]);
    });

    testWidgets(
      'WEBSPACE-022 the most recent sites show until all are asked for',
      (tester) async {
        await _tall(tester);
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        state.addSites(4);
        state.use(state.sites.last);
        await tester.pumpAndSettle();
        expect(homeSites, findsNWidgets(LibraryStyle.homeRecentSites));
        expect(
          tester.widget<SiteGridTile>(homeSites.first).site,
          same(state.sites.last),
          reason: 'the most recent first, though last in the list',
        );
        await tester.tap(find.text('Show more'));
        await tester.pumpAndSettle();
        await tester.dragUntilVisible(
          find.text('Show less'),
          find.byKey(const PageStorageKey('home-sites')),
          const Offset(0, -300),
        );
        expect(homeSites, findsNWidgets(12));
        await tester.tap(find.text('Show less'));
        await tester.pumpAndSettle();
        expect(homeSites, findsNWidgets(LibraryStyle.homeRecentSites));
      },
    );

    testWidgets(
      'WEBSPACE-022 the sites take most of the home, never the webspaces',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final sites = find.byKey(const PageStorageKey('home-sites'));
        final webspaces = find.byKey(const PageStorageKey('webspace-groups'));
        final home = tester.getRect(find.byType(HomeSplit));
        expect(
          tester.getSize(sites).height,
          lessThanOrEqualTo(home.height * LibraryStyle.homeSitesShare + 0.5),
        );
        expect(
          tester.getRect(webspaces).top,
          greaterThan(tester.getRect(sites).bottom - 0.5),
          reason: 'the webspaces scroll on their own, below the sites',
        );
        expect(_group('Work').hitTestable(), findsOneWidget);
      },
    );

    test('WEBSPACE-022 the home splits by what each part holds', () {
      double sites({required double s, required double w}) =>
          homeSitesHeight(available: 900, sites: s, webspaces: w);
      expect(
        homeSitesHeight(available: 900, sites: null, webspaces: 100),
        900 * LibraryStyle.homeSitesShare,
        reason: 'unmeasured, two thirds',
      );
      expect(sites(s: 300, w: 400), 300, reason: 'both fit: all of each');
      expect(sites(s: 1000, w: 1000), 450, reason: 'even, half');
      expect(sites(s: 4000, w: 1000), 600, reason: 'never past two thirds');
      expect(sites(s: 1000, w: 4000), 300, reason: 'never under a third');
      expect(
        sites(s: 4000, w: 120),
        780,
        reason: 'webspaces shorter than their share leave the rest',
      );
    });

    testWidgets('WEBSPACE-022 in landscape the webspaces are to the right', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1400, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      final sites = tester.getRect(
        find.byKey(const PageStorageKey('home-sites')),
      );
      final webspaces = tester.getRect(
        find.byKey(const PageStorageKey('webspace-groups')),
      );
      expect(webspaces.left, greaterThanOrEqualTo(sites.right));
      expect(webspaces.top, sites.top);
    });

    testWidgets('WEBSPACE-022 the sites follow the home layout into rows', (
      tester,
    ) async {
      AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
      await _tall(tester);
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      expect(_across(tester, of: homeSites), (count: 1, list: 1.0));
      final labelled = tester.widget<SiteGridTile>(homeSites.first);
      final names = labelled.webspaces.map((w) => w.name).join(' · ');
      expect(names, isNotEmpty);
      expect(
        find.descendant(of: homeSites.first, matching: find.text(names)),
        findsOneWidget,
        reason: 'a row names its webspaces beside its address',
      );
    });

    testWidgets(
      'WEBSPACE-022 each line of sites is as tall as its own sites need',
      (tester) async {
        await _tall(tester);
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final rects = [
          for (final element in homeSites.evaluate())
            tester.getRect(find.byElementPredicate((e) => e == element)),
        ];
        final firstLine = rects.where((r) => r.top == rects.first.top);
        final secondLine = rects.where((r) => r.top > rects.first.top);
        expect(firstLine.length, lessThan(rects.length));
        final labelled = tester.widget<SiteGridTile>(homeSites.first);
        expect(labelled.webspaces, isNotEmpty);
        expect(
          tester.widgetList<SiteGridTile>(homeSites).last.webspaces,
          isEmpty,
        );
        expect(
          secondLine.first.height,
          lessThan(firstLine.first.height),
          reason: 'a line of unlabelled sites keeps no room for labels',
        );
        expect(
          secondLine.first.top - firstLine.first.bottom,
          lessThanOrEqualTo(Spacing.lg),
          reason: 'lines are spaced as a grid spaces them',
        );
      },
    );

    testWidgets('WEBSPACE-022 a search filters both, sites first', (
      tester,
    ) async {
      await _tall(tester);
      await pumpLocalized(tester, home: const _LibraryHarness());
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'priv');
      await tester.pumpAndSettle();
      expect(homeSites, findsNothing);
      expect(_group('Privacy'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'site 3');
      await tester.pumpAndSettle();
      expect(homeSites, findsOneWidget);
      expect(_homeTiles, findsNothing);
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(homeSites, findsNWidgets(8));
    });

    testWidgets(
      'WEBSPACE-022 webspaces reorder with All not drawn among them',
      (tester) async {
        AppPref.libraryWebspaceLayout.debugValue = LibraryLayout.list.name;
        await _tall(tester);
        await pumpLocalized(tester, home: const _LibraryHarness());
        await tester.pumpAndSettle();
        final state = tester.state<_LibraryHarnessState>(
          find.byType(_LibraryHarness),
        );
        await _lift(
          tester,
          from: _groupTile('Privacy'),
          to: _groupTile('Work'),
        );
        expect([for (final w in state.webspaces) w.name].take(3), [
          'All',
          'Privacy',
          'Work',
        ]);
      },
    );
  });
}
