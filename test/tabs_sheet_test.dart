import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/recently_closed.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/services/tab_return_engine.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/container_mark.dart';
import 'package:webspace/widgets/tabs_sheet.dart';
import 'package:webspace/services/step_table.dart';
import 'helpers/fake_webview_controller.dart';
import 'helpers/localized.dart';
import 'helpers/model_fixture.dart';
import 'helpers/semantics_actions.dart';
import 'helpers/tab_chain.dart';

Future<void> pumpSheet(
  WidgetTester tester, {
  required List<TabsSheetSite> sites,
  void Function(WebViewModel site, {required TabId tabId})? onOpenTab,
  void Function(WebViewModel site)? onNewTab,
  VoidCallback? onWebSearch,
  TabsSheetClose? onCloseTab,
  TabsSheetClose? onCloseSubtree,
  TabsSheetReopen? onReopen,
  bool Function(WebViewModel site,
      {required TabId tabId, required TabDrop drop})? onMoveTab,
  Future<List<TabsSheetSite>?> Function(String siteId,
      {required String ontoSiteId})? onMoveSite,
  TabsSheetRunAs? runAs,
  TabsSheetMoveTo? moveTo,
  TabReturn? wayBack,
  String? title,
  Locale? locale,
  double width = 400,
}) async {
  setViewSize(tester, size: Size(width, 900));
  await pumpLocalized(tester, home: Scaffold(
    key: UniqueKey(),
    body: TabsSheet(
      sites: sites,
      currentIndex: title == null ? 0 : -1,
      title: title,
      onOpenTab: onOpenTab ?? (_, {required tabId}) {},
      onNewTab: onNewTab ?? (_) {},
      onWebSearch: onWebSearch,
      onCloseTab: onCloseTab ?? (_, {required tabId}) async => (listing: (sites: sites, wayBack: wayBack), kept: null),
      onCloseSubtree:
          onCloseSubtree ?? (_, {required tabId}) async => (listing: (sites: sites, wayBack: wayBack), kept: null),
      onReopen: onReopen,
      onMoveTab: onMoveTab,
      onMoveSite: onMoveSite,
      runAs: runAs,
      moveTo: moveTo,
      wayBack: wayBack,
    ),
  ), locale: locale);
  await tester.pump();
}

/// How strongly the row showing [text] is drawn: 1 for a tab that holds a
/// webview, faded for a stored one (TAB-011).
double strengthOf(WidgetTester tester, {required String text}) => tester
    .widget<Opacity>(find
        .ancestor(of: find.text(text).first, matching: find.byType(Opacity))
        .first)
    .opacity;

/// Whether the row showing [text] carries the selected-row highlight that
/// marks the tab on screen.
bool isHighlighted(String text) => find
    .ancestor(of: find.text(text).first, matching: find.byType(Ink))
    .evaluate()
    .isNotEmpty;

/// The sheet as the app presents it, a modal over a page, so a test sees
/// whether a tap leaves it.
Future<void> showSheetOverPage(
  WidgetTester tester, {
  required List<TabsSheetSite> sites,
  required TabsSheetClose onCloseTab,
  void Function(WebViewModel site, {required TabId tabId})? onOpenTab,
  TabReturn? wayBack,
}) async {
  setViewSize(tester, size: const Size(400, 900));
  await pumpLocalized(tester, home: Builder(
    builder: (context) => Scaffold(
      body: Center(
        child: TextButton(
          onPressed: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => TabsSheet(
              sites: sites,
              currentIndex: 0,
              onOpenTab: onOpenTab ?? (_, {required tabId}) {},
              onNewTab: (_) {},
              onCloseTab: onCloseTab,
              onCloseSubtree: onCloseTab,
              wayBack: wayBack,
            ),
          ),
          child: const Text('open sheet'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open sheet'));
  await tester.pumpAndSettle();
}

/// The Close tab button on the row showing [text].
Finder closeButtonOf(String text) => find.descendant(
      of: find.ancestor(of: find.text(text), matching: find.byType(InkWell)).first,
      matching: find.byTooltip('Close tab'),
    );

/// The site whose container marks the row showing [text] (TAB-018).
WebViewModel markedAs(WidgetTester tester, {required String text}) => tester
    .widget<ContainerMark>(find.descendant(
      of: find
          .ancestor(of: find.text(text).first, matching: find.byType(InkWell))
          .first,
      matching: find.byType(ContainerMark),
    ))
    .site;

/// A site with [urls] as root tabs, the first one active.
WebViewModel siteWithRoots(String name, {required List<String> urls}) {
  final m = WebViewModel(initUrl: urls.first, name: name);
  for (final url in urls.skip(1)) {
    m.setTabs([...m.tabs, SiteTab(id: TabId('tab${m.tabs.length}'), url: url)]);
  }
  return m;
}

/// Long-press the row showing [from] and drop it at [fraction] of the height
/// of the row showing [to], or past the last row when [to] is null.
Future<void> dragRow(WidgetTester tester,
    {required String from, required String? to, double fraction = 0.5}) async {
  final start = tester.getCenter(find.text(from));
  final Offset end;
  if (to == null) {
    final last = tester.getRect(find.byType(InkWell).last);
    end = Offset(last.center.dx, last.bottom + Spacing.sm);
  } else {
    // A heading is no InkWell: its text is the place.
    final well =
        find.ancestor(of: find.text(to), matching: find.byType(InkWell));
    final row = tester.getRect(
        well.evaluate().isEmpty ? find.text(to) : well.first);
    end = Offset(row.center.dx, row.top + row.height * fraction);
  }
  final gesture = await tester.startGesture(start);
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
  await gesture.moveTo(end - const Offset(0, 1));
  await tester.pump();
  await gesture.moveTo(end);
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

/// Row texts top to bottom.
List<String> rowOrder(WidgetTester tester, {required List<String> texts}) {
  final ys = {for (final t in texts) t: tester.getCenter(find.text(t)).dy};
  return [...texts]..sort((a, b) => ys[a]!.compareTo(ys[b]!));
}

void main() {
  group('TAB-015 — drag to reorder and nest', () {
    const a = 'https://github.com/a';
    const b = 'https://github.com/b';
    const c = 'https://github.com/c';

    Future<(WebViewModel, List<(String, TabDrop)>)> pumpDraggable(
        WidgetTester tester) async {
      final m = siteWithRoots('GitHub', urls: [a, b, c]);
      final drops = <(String, TabDrop)>[];
      await pumpSheet(
        tester,
        sites: [
          TabsSheetSite(model: m, isCurrent: true, isLoaded: true)
        ],
        onMoveTab: (i, {required tabId, required drop}) {
          drops.add((tabId, drop));
          final moved =
              TabLifecycleEngine.drop(m.tabs, tabId: tabId, drop: drop);
          if (moved == null) return false;
          m.setTabs(moved);
          return true;
        },
      );
      return (m, drops);
    }

    String idOf(WebViewModel m, {required String url}) =>
        m.tabs.firstWhere((t) => t.url == url).id;

    testWidgets('the middle of a row nests the tab under it', (tester) async {
      final (m, drops) = await pumpDraggable(tester);
      await dragRow(tester, from: c, to: a);
      expect(drops.single.$2.zone, TabDropZone.into);
      expect(m.tabs.firstWhere((t) => t.url == c).parentId, idOf(m, url: a));
      expect(rowOrder(tester, texts: [a, b, c]), [a, c, b]);
      expect(tester.getTopLeft(find.text(c)).dx,
          greaterThan(tester.getTopLeft(find.text(a)).dx),
          reason: 'the nested tab is indented');
    });

    testWidgets('the top of a row puts the tab before it', (tester) async {
      final (m, drops) = await pumpDraggable(tester);
      await dragRow(tester, from: c, to: a, fraction: 0.1);
      expect(drops.single.$2.zone, TabDropZone.before);
      expect(rowOrder(tester, texts: [a, b, c]), [c, a, b]);
      expect(m.tabs.every((t) => t.parentId == null), isTrue);
    });

    testWidgets('the bottom of a row puts the tab after it', (tester) async {
      final (_, drops) = await pumpDraggable(tester);
      await dragRow(tester, from: a, to: b, fraction: 0.9);
      expect(drops.single.$2.zone, TabDropZone.after);
      expect(rowOrder(tester, texts: [a, b, c]), [b, a, c]);
    });

    testWidgets('past the last row the tab becomes the last root',
        (tester) async {
      final (_, drops) = await pumpDraggable(tester);
      await dragRow(tester, from: a, to: null);
      expect(drops.single.$2.targetId, isNull);
      expect(rowOrder(tester, texts: [a, b, c]), [b, c, a]);
    });

    testWidgets('a tab is not dropped into its own subtree', (tester) async {
      final m = siteWithChain('GitHub', urls: [a, b, c]);
      final drops = <TabDrop>[];
      await pumpSheet(
        tester,
        sites: [
          TabsSheetSite(model: m, isCurrent: true, isLoaded: true)
        ],
        onMoveTab: (i, {required tabId, required drop}) {
          drops.add(drop);
          return false;
        },
      );
      await dragRow(tester, from: a, to: c);
      expect(drops, isEmpty);
    });

    testWidgets('a screen reader makes the moves a drag makes, on the row',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final (m, drops) = await pumpDraggable(tester);
      SemanticsFinder row(String url) => pressable(url);
      expect(customActionsOf(row(a)), {'Move down', 'Move to the end'});
      expect(customActionsOf(row(b)),
          {'Move up', 'Move down', 'Move under $a', 'Move to the end'});
      expect(customActionsOf(row(c)), {'Move up', 'Move under $b'});

      Future<void> move(String url, {required String label}) async {
        performCustomAction(row(url), label: label);
        await tester.pumpAndSettle();
      }

      await move(c, label: 'Move under $b');
      expect(m.tabs.firstWhere((t) => t.url == c).parentId, idOf(m, url: b));
      expect(customActionsOf(row(c)), {'Move out of $b', 'Move to the end'});
      await move(c, label: 'Move out of $b');
      expect(m.tabs.every((t) => t.parentId == null), isTrue);
      expect(rowOrder(tester, texts: [a, b, c]), [a, b, c]);
      await move(b, label: 'Move up');
      expect(rowOrder(tester, texts: [a, b, c]), [b, a, c]);
      await move(b, label: 'Move down');
      expect(rowOrder(tester, texts: [a, b, c]), [a, b, c]);
      await move(a, label: 'Move to the end');
      expect(rowOrder(tester, texts: [a, b, c]), [b, c, a]);
      expect(drops, hasLength(5), reason: 'each move is a drop the host makes');
      semantics.dispose();
    });

    testWidgets('without a move handler a long press drags nothing',
        (tester) async {
      final m = siteWithRoots('GitHub', urls: [a, b]);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: m, isCurrent: true, isLoaded: true)
      ]);
      expect(find.byWidgetPredicate((w) => w is LongPressDraggable),
          findsNothing);
      expect(find.byWidgetPredicate((w) => w is DragTarget), findsNothing);
    });
  });

  group('TAB-016 — drag a site heading to reorder sites', () {
    const gh = 'GitHub · 2 tabs';
    const md = 'Mastodon · 2 tabs';
    const wp = 'Wikipedia · 2 tabs';

    /// Three sites in the All sites view, two tabs each, so each has a
    /// heading (a one-tab site is a row, TAB-021). The host fake reorders as the
    /// drawer does and renumbers every site, as reordering "All" does.
Future<(List<WebViewModel>, List<(String, String)>)> pumpSites(
    WidgetTester tester,
    {bool refuse = false,
    void Function(WebViewModel site, {required TabId tabId})? onOpenTab}) async {
      final models = [
        siteWithChain('GitHub', urls: ['https://github.com/', 'https://github.com/pulls']),
        siteWithChain('Mastodon', urls: ['https://mastodon.social/', 'https://mastodon.social/@a']),
        siteWithChain('Wikipedia', urls: ['https://en.wikipedia.org/', 'https://en.wikipedia.org/wiki/Tab']),
      ];
      final current = models.first;
      List<TabsSheetSite> sites() => [
            for (var i = 0; i < models.length; i++)
              TabsSheetSite(
                model: models[i],
                isCurrent: models[i] == current,
                isLoaded: models[i] == current,
              ),
          ];
      final moves = <(String, String)>[];
      await pumpSheet(
        tester,
        sites: sites(),
        onOpenTab: onOpenTab,
        onMoveSite: (id, {required ontoSiteId}) async {
          moves.add((id, ontoSiteId));
          if (refuse) return null;
          final from = models.indexWhere((m) => m.siteId == id);
          final to = models.indexWhere((m) => m.siteId == ontoSiteId);
          models.insert(to, models.removeAt(from));
          return sites();
        },
      );
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      return (models, moves);
    }

    // The site on screen also names the sheet; its heading is the last match.
    Finder heading(String text) => find.text(text).last;

    List<String> headingOrder(WidgetTester tester) {
      final ys = {
        for (final t in [gh, md, wp]) t: tester.getCenter(heading(t)).dy,
      };
      return [gh, md, wp]..sort((a, b) => ys[a]!.compareTo(ys[b]!));
    }

    Future<void> dragHeading(
        WidgetTester tester, {required String from, required String to}) async {
      final gesture = await tester.startGesture(tester.getCenter(heading(from)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      final end = tester.getCenter(heading(to));
      await gesture.moveTo(end - const Offset(0, 1));
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets('a screen reader moves a site up or down from its heading',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final (models, moves) = await pumpSites(tester);
      final [github, mastodon, wikipedia] = [for (final m in models) m.siteId];
      SemanticsFinder headed(String text) => find.semantics.byPredicate(
            (node) =>
                !node.isMergedIntoParent &&
                node.label == text &&
                (node.getSemanticsData().customSemanticsActionIds?.isNotEmpty ??
                    false),
            describeMatch: (_) => 'the heading $text',
          );
      expect(customActionsOf(headed(gh)), {'Move down'});
      expect(customActionsOf(headed(md)), {'Move up', 'Move down'});
      expect(customActionsOf(headed(wp)), {'Move up'});

      performCustomAction(headed(wp), label: 'Move up');
      await tester.pumpAndSettle();
      expect(moves, [(wikipedia, mastodon)]);
      expect(headingOrder(tester), [gh, wp, md]);
      performCustomAction(headed(gh), label: 'Move down');
      await tester.pumpAndSettle();
      expect(moves.last, (github, wikipedia));
      expect(headingOrder(tester), [wp, gh, md]);
      semantics.dispose();
    });

    testWidgets('a site dropped on an earlier heading takes its place',
        (tester) async {
      final (models, moves) = await pumpSites(tester);
      final wikipedia = models[2].siteId;
      final github = models[0].siteId;
      await dragHeading(tester, from: wp, to: gh);
      expect(moves, [(wikipedia, github)]);
      expect([for (final m in models) m.name],
          ['Wikipedia', 'GitHub', 'Mastodon']);
      expect(headingOrder(tester), [wp, gh, md]);
    });

    testWidgets('a site dropped on a later heading takes its place',
        (tester) async {
      final (models, _) = await pumpSites(tester);
      await dragHeading(tester, from: gh, to: md);
      expect([for (final m in models) m.name],
          ['Mastodon', 'GitHub', 'Wikipedia']);
      expect(headingOrder(tester), [md, gh, wp]);
    });

    testWidgets('a refused move leaves the headings where they were',
        (tester) async {
      final (_, moves) = await pumpSites(tester, refuse: true);
      await dragHeading(tester, from: wp, to: gh);
      expect(moves, hasLength(1));
      expect(headingOrder(tester), [gh, md, wp]);
    });

    testWidgets('a tab opens in its own site after a reorder', (tester) async {
      final opened = <WebViewModel>[];
      await pumpSites(tester,
          onOpenTab: (site, {required tabId}) => opened.add(site));
      await dragHeading(tester, from: wp, to: gh);
      await tester.tap(find.text('https://en.wikipedia.org/'));
      await tester.pumpAndSettle();
      expect([for (final m in opened) m.name], ['Wikipedia']);
    });

    testWidgets('This site follows the site on screen after a reorder',
        (tester) async {
      final opened = <WebViewModel>[];
      final (models, _) = await pumpSites(tester,
          onOpenTab: (site, {required tabId}) => opened.add(site));
      await dragHeading(tester, from: wp, to: gh);
      expect(models[1].name, 'GitHub');
      await tester.tap(find.text('This site'));
      await tester.pumpAndSettle();
      expect(find.text('https://en.wikipedia.org/'), findsNothing);
      await tester.tap(find.text('https://github.com/'));
      await tester.pumpAndSettle();
      expect(opened, [same(models[1])]);
    });

    testWidgets('without a host reorder the headings are not draggable',
        (tester) async {
      final a = siteWithChain('GitHub', urls: ['https://github.com/', 'https://github.com/pulls']);
      final b = siteWithChain('Mastodon', urls: ['https://mastodon.social/', 'https://mastodon.social/@a']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: b, isCurrent: false, isLoaded: false),
      ]);
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      expect(
          find.ancestor(
              of: find.text(md),
              matching:
                  find.byWidgetPredicate((w) => w is LongPressDraggable)),
          findsNothing);
    });
  });

  group('TAB-008 — the tab list', () {
    testWidgets('lists every tab of the site, with the open one selected',
        (tester) async {
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/pull/601',
      ]);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ]);

      expect(find.textContaining('github.com'), findsWidgets);
      expect(find.text('GitHub · 3 tabs'), findsOneWidget);
      // Exactly one row is the loaded one: the active tab of the site on
      // screen. Every other tab is stored, not running.
      expect(strengthOf(tester, text: 'https://github.com/'), 1);
      expect(isHighlighted('https://github.com/'), isTrue);
      for (final stored in [
        'https://github.com/pulls',
        'https://github.com/pull/601',
      ]) {
        expect(strengthOf(tester, text: stored), lessThan(1));
        expect(isHighlighted(stored), isFalse);
      }
      expect(find.text('open'), findsNothing);
    });

    testWidgets('a site on one tab says so in the singular', (tester) async {
      final site =
          siteWithChain('Mastodon', urls: ['https://mastodon.social/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ]);
      expect(find.text('Mastodon · 1 tab'), findsOneWidget);
    });

    testWidgets('collapsing a tab hides the tabs opened from it',
        (tester) async {
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/pull/601',
      ]);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ]);
      expect(find.byIcon(Icons.keyboard_arrow_down), findsNWidgets(2));

      await tester.tap(find.byIcon(Icons.keyboard_arrow_down).first);
      await tester.pumpAndSettle();

      // The whole subtree goes, not just the direct child.
      expect(find.byIcon(Icons.keyboard_arrow_down), findsNothing);
      expect(find.byIcon(Icons.chevron_right), findsOneWidget);
      expect(find.text('2 tabs hidden'), findsOneWidget);
    });

    testWidgets('New tab reports the site it belongs to', (tester) async {
      WebViewModel? opened;
      final site = siteWithChain('GitHub', urls: ['https://github.com/']);
      await pumpSheet(
        tester,
        sites: [
          TabsSheetSite(model: site, isCurrent: true, isLoaded: true)
        ],
        onNewTab: (m) => opened = m,
      );
      await tester.tap(find.text('New tab'));
      await tester.pump();
      expect(opened, same(site));
    });

    testWidgets('Web search sits beside New tab (LIR-029)', (tester) async {
      var searched = 0;
      final site = siteWithChain('GitHub', urls: ['https://github.com/']);
      final sites = [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ];
      await pumpSheet(tester, sites: sites);
      expect(find.byIcon(Icons.travel_explore), findsNothing);
      await pumpSheet(tester, sites: sites, onWebSearch: () => searched++);
      await tester.tap(find.byIcon(Icons.travel_explore));
      await tester.pump();
      expect(searched, 1);
    });

    testWidgets('both labels show where they fit', (tester) async {
      final site = siteWithChain('GitHub', urls: ['https://github.com/']);
      await pumpSheet(
        tester,
        sites: [
          TabsSheetSite(model: site, isCurrent: true, isLoaded: true)
        ],
        onWebSearch: () {},
        width: 600,
      );
      expect(find.text('Web search'), findsOneWidget);
      expect(find.text('New tab'), findsOneWidget);
    });

    testWidgets('the header fits a phone in every locale', (tester) async {
      final site = siteWithChain('GitHub', urls: ['https://github.com/']);
      const width = 360.0;
      for (final locale in AppLocalizations.supportedLocales) {
        await pumpSheet(
          tester,
          sites: [
            TabsSheetSite(
                model: site, isCurrent: true, isLoaded: true)
          ],
          onWebSearch: () {},
          locale: locale,
          width: width,
        );
        // A locale without Material strings warns; only an overflow fails.
        final error = tester.takeException();
        expect('$error', isNot(contains('overflowed')), reason: '$locale');
        for (final icon in [Icons.travel_explore, Icons.add]) {
          final rect = tester.getRect(find.byIcon(icon));
          expect(rect.left >= 0 && rect.right <= width, isTrue,
              reason: '$locale: $icon at $rect');
        }
        final title = tester.getRect(find.textContaining('GitHub'));
        expect(title.width, greaterThan(40), reason: '$locale title');
      }
    });

    testWidgets('closing a row reports that tab', (tester) async {
      String? closed;
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
      ]);
      final sites = [TabsSheetSite(model: site, isCurrent: true, isLoaded: true)];
      await pumpSheet(
        tester,
        sites: sites,
        onCloseTab: (_, {required tabId}) async {
          closed = tabId;
          return (listing: (sites: sites, wayBack: null), kept: null);
        },
      );
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pump();
      expect(closed, site.tabs.last.id);
    });

    testWidgets('a tab with children offers closing the subtree',
        (tester) async {
      String? closed;
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
      ]);
      final sites = [TabsSheetSite(model: site, isCurrent: true, isLoaded: true)];
      await pumpSheet(
        tester,
        sites: sites,
        onCloseSubtree: (_, {required tabId}) async {
          closed = tabId;
          return (listing: (sites: sites, wayBack: null), kept: null);
        },
      );
      // Only the parent row has the control: the leaf has nothing under it.
      expect(find.byIcon(Icons.layers_clear_outlined), findsOneWidget);
      await tester.tap(find.byIcon(Icons.layers_clear_outlined));
      await tester.pump();
      expect(closed, site.tabs.first.id);
    });

    testWidgets('a close leaves the sheet up and redraws it once it has landed',
        (tester) async {
      final site = siteWithRoots('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/issues',
      ]);
      final wiki = WebViewModel(
          siteId: SiteId('wiki'), initUrl: 'https://wikipedia.org/', name: 'Wikipedia');
      final sites = [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: wiki, isCurrent: false, isLoaded: false),
      ];
      final landed = Completer<void>();
      await showSheetOverPage(
        tester,
        sites: sites,
        wayBack: TabReturn(fromSiteId: wiki.siteId, fromTabId: kPrimaryTabId,
            toSiteId: site.siteId, toTabId: site.activeTabId),
        onCloseTab: (_, {required tabId}) async {
          await landed.future;
          site.setTabs([for (final t in site.tabs) if (t.id != tabId) t]);
          return (listing: (sites: sites, wayBack: null), kept: null);
        },
      );
      expect(find.text('wikipedia.org · where you were'), findsOneWidget);
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pumpAndSettle();
      expect(find.byType(TabsSheet), findsOneWidget,
          reason: 'closing a tab keeps the list on screen');
      expect(find.text('https://github.com/pulls'), findsOneWidget,
          reason: 'the row goes when the close has landed, not before');

      landed.complete();
      await tester.pumpAndSettle();
      expect(find.byType(TabsSheet), findsOneWidget);
      expect(find.text('https://github.com/pulls'), findsNothing);
      expect(find.text('https://github.com/issues'), findsOneWidget);
      expect(find.text('GitHub · 2 tabs'), findsOneWidget);
      expect(find.text('In Wikipedia'), findsNothing,
          reason: 'the way back is read afresh with the rows');
    });

    testWidgets('a close tapped while another lands reaches the host too',
        (tester) async {
      final site = siteWithRoots('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/issues',
      ]);
      final sites = [TabsSheetSite(model: site, isCurrent: true, isLoaded: true)];
      final first = Completer<void>();
      final asked = <String>[];
      await showSheetOverPage(
        tester,
        sites: sites,
        onCloseTab: (_, {required tabId}) async {
          asked.add(tabId);
          if (asked.length == 1) await first.future;
          return (listing: (sites: sites, wayBack: null), kept: null);
        },
      );
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pump();
      await tester.tap(closeButtonOf('https://github.com/issues'));
      await tester.pump();
      expect(asked, ['tab1', 'tab2'],
          reason: 'the host orders the closes (TabsController.closeFromSheet); '
              'the sheet drops none');
      first.complete();
      await tester.pumpAndSettle();
      expect(find.byType(TabsSheet), findsOneWidget);
    });

    testWidgets('a warm tab is drawn loaded, not selected (TAB-011, TAB-023)',
        (tester) async {
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/pull/601',
      ]);
      // The pulls tab keeps a live webview, paused, while the first is shown.
      site.controller = FakeWebViewController();
      site.views.keepShown(
        tab: TabId('tab1'),
        commit: const Commit.environment(Environment.frame),
      );
      site.controller = FakeWebViewController();
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ]);
      expect(strengthOf(tester, text: 'https://github.com/'), 1);
      expect(isHighlighted('https://github.com/'), isTrue);
      expect(strengthOf(tester, text: 'https://github.com/pulls'), 1);
      expect(isHighlighted('https://github.com/pulls'), isFalse);
      expect(strengthOf(tester, text: 'https://github.com/pull/601'), lessThan(1));
    });

    testWidgets('the all-sites scope appears only with more than one site',
        (tester) async {
      final a = siteWithChain('GitHub', urls: ['https://github.com/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: true),
      ]);
      expect(find.text('All sites'), findsNothing);

      final b = siteWithChain('Mastodon', urls: ['https://mastodon.social/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: b, isCurrent: false, isLoaded: false),
      ]);
      expect(find.text('All sites'), findsOneWidget);
      expect(find.text('This site'), findsOneWidget);

      await tester.tap(find.text('All sites'));
      await tester.pump();
      // Both sites are listed once the scope widens, each on one tab, so
      // each is one row under its name (TAB-021).
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Mastodon'), findsOneWidget);
    });

    testWidgets(
        'with no site on screen it lists every tree under its title (WEBSPACE-004)',
        (tester) async {
      final a = siteWithChain('GitHub', urls: ['https://github.com/']);
      final b = siteWithChain('Mastodon', urls: ['https://mastodon.social/']);
      WebViewModel? opened;
      await pumpSheet(
        tester,
        title: 'Work',
        sites: [
          TabsSheetSite(model: a, isCurrent: false, isLoaded: false),
          TabsSheetSite(model: b, isCurrent: false, isLoaded: false),
        ],
        onOpenTab: (site, {required tabId}) => opened = site,
      );
      expect(find.text('Work'), findsOneWidget);
      expect(find.text('This site'), findsNothing);
      expect(find.text('New tab'), findsNothing);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('Mastodon'), findsOneWidget);
      await tester.tap(find.text('Mastodon'));
      expect(opened, same(b));
    });

    testWidgets('TAB-011 — a tab is faded unless the load policy holds it',
        (tester) async {
      final a = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
      ]);
      final b = siteWithChain('Mastodon', urls: [
        'https://mastodon.social/',
        'https://mastodon.social/@a',
      ]);
      final c = siteWithChain('Wikipedia', urls: ['https://en.wikipedia.org/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: true),
        // Backgrounded but still resident: its active tab keeps a paused
        // webview until the policy evicts the site.
        TabsSheetSite(model: b, isCurrent: false, isLoaded: true),
        // Unloaded by the policy: nothing of it is in memory.
        TabsSheetSite(model: c, isCurrent: false, isLoaded: false),
      ]);
      await tester.tap(find.text('All sites'));
      await tester.pump();
      // One tab per loaded site holds a webview, never more (TAB-002), and
      // only the one on screen is selected.
      expect(strengthOf(tester, text: 'https://github.com/'), 1);
      expect(isHighlighted('https://github.com/'), isTrue);
      expect(strengthOf(tester, text: 'https://mastodon.social/'), 1);
      expect(isHighlighted('https://mastodon.social/'), isFalse);
      // Each site's other tabs, and every tab of the unloaded site, are
      // stored and faded.
      expect(strengthOf(tester, text: 'https://github.com/pulls'), lessThan(1));
      expect(
          strengthOf(tester, text: 'https://mastodon.social/@a'), lessThan(1));
      expect(strengthOf(tester, text: 'Wikipedia'), lessThan(1),
          reason: 'a one-tab site is one row under its name (TAB-021)');
      // The fade has no words on screen; a screen reader gets them instead.
      expect(find.text('open'), findsNothing);
      expect(find.text('loaded'), findsNothing);
      final handle = tester.ensureSemantics();
      final node = tester.getSemantics(find
          .ancestor(
              of: find.text('https://mastodon.social/').first,
              matching: find.byType(Semantics))
          .first);
      expect(node.value, 'loaded');
      handle.dispose();
    });

    testWidgets('the site on screen but not yet built draws its tab faded',
        (tester) async {
      final a = siteWithChain('GitHub', urls: ['https://github.com/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: false),
      ]);
      expect(strengthOf(tester, text: 'https://github.com/'), lessThan(1));
      expect(isHighlighted('https://github.com/'), isFalse);
    });
  });

  group('TAB-017, TAB-018 — subtrees from other sites, container marks', () {
    const ddgHome = 'https://duckduckgo.com/';
    const hosted = 'https://duckduckgo.com/?q=hosted';
    const below = 'https://github.com/below-hosted';
    const foreign = 'https://duckduckgo.com/?q=foreign';
    const ddgChild = 'https://duckduckgo.com/?q=own';

    late WebViewModel gh;
    late WebViewModel ddg;

    setUp(() {
      // GitHub's tree: its home, a tab a link opened as DuckDuckGo with a
      // GitHub page opened below it, and one a link opened while GitHub's
      // routing was off, which runs as GitHub in DuckDuckGo's domain.
      gh = WebViewModel(
        siteId: SiteId('gh'),
        initUrl: 'https://github.com/',
        name: 'GitHub',
        containerColor: 0,
        tabs: [
          SiteTab.primary(url: 'https://github.com/'),
          SiteTab(
              id: TabId('h'),
              url: hosted,
              parentId: kPrimaryTabId,
              hostSiteId: SiteId('ddg'),
              openerSiteId: SiteId('gh'),
              homeUrl: hosted),
          SiteTab(id: TabId('h1'), url: below, parentId: TabId('h')),
          SiteTab(
              id: TabId('f'),
              url: foreign,
              parentId: kPrimaryTabId,
              openerSiteId: SiteId('gh'),
              homeUrl: foreign),
        ],
      );
      ddg = WebViewModel(
        siteId: SiteId('ddg'),
        initUrl: ddgHome,
        name: 'DuckDuckGo',
        containerColor: 1,
        tabs: [
          SiteTab.primary(url: ddgHome),
          SiteTab(id: TabId('own'), url: ddgChild, parentId: kPrimaryTabId),
        ],
      );
      final byId = {'gh': gh, 'ddg': ddg};
      WebViewModel.siteLookup = (id) => byId[id];
    });
    tearDown(() => WebViewModel.siteLookup = null);

    /// DuckDuckGo on screen, GitHub after it.
    List<TabsSheetSite> sites() => [
          TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true),
          TabsSheetSite(model: gh, isCurrent: false, isLoaded: false),
        ];

    bool draggable(String text) => find
        .ancestor(
          of: find.text(text).first,
          matching: find.byWidgetPredicate((w) => w is LongPressDraggable),
        )
        .evaluate()
        .isNotEmpty;

    testWidgets('This site lists the other site\'s tree around what runs as it',
        (tester) async {
      await pumpSheet(tester,
          sites: sites(),
          onMoveTab: (_, {required tabId, required drop}) => true);
      expect(find.text('In GitHub'), findsOneWidget);
      expect(find.text(hosted), findsOneWidget);
      expect(find.text(below), findsOneWidget,
          reason: 'the subtree comes whole, whatever its tabs run as');
      expect(find.text('https://github.com/'), findsOneWidget,
          reason: 'the tabs above it are the way to it');
      expect(find.text(foreign), findsNothing,
          reason: 'a branch with nothing run as DuckDuckGo is folded');
      expect(find.text('1 more GitHub tab'), findsOneWidget);
      expect(
          rowOrder(tester,
              texts: [ddgHome, ddgChild, 'https://github.com/', hosted, below]),
          [ddgHome, ddgChild, 'https://github.com/', hosted, below]);
      expect(
        tester.getTopLeft(find.text('In GitHub')).dy,
        greaterThan(tester.getTopLeft(find.text(ddgChild)).dy),
        reason: 'the site\'s own tree comes first',
      );
    });

    testWidgets('the folded part of a tree opens on a tap', (tester) async {
      await pumpSheet(tester, sites: sites());
      await tester.tap(find.text('1 more GitHub tab'));
      await tester.pump();
      expect(find.text(foreign), findsOneWidget);
      expect(find.text('1 more GitHub tab'), findsNothing);
    });

    testWidgets('on a tab GitHub runs as DuckDuckGo, GitHub\'s tree is first',
        (tester) async {
      gh.setActiveTab(TabId('h'));
      final newTabs = <WebViewModel>[];
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: gh, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: ddg, isCurrent: false, isLoaded: true),
      ], onNewTab: newTabs.add);
      expect(find.text('GitHub · 4 tabs'), findsOneWidget);
      expect(find.text('In DuckDuckGo'), findsOneWidget,
          reason: 'the tab on screen runs as DuckDuckGo');
      const order = ['https://github.com/', hosted, below, foreign, ddgHome, ddgChild];
      expect(rowOrder(tester, texts: order), order,
          reason: 'the site on screen comes first, whatever its tab runs as');
      expect(
        tester.getTopLeft(find.text('In DuckDuckGo')).dy,
        greaterThan(tester.getTopLeft(find.text(foreign)).dy),
      );
      expect(isHighlighted(hosted), isTrue);
      expect(isHighlighted(ddgHome), isFalse);
      await tester.tap(find.text('New tab'));
      await tester.pump();
      expect(newTabs, [same(gh)], reason: 'a new tab of the site on screen');
    });

    testWidgets('where the user was is marked and its tree listed',
        (tester) async {
      final wiki = WebViewModel(
        siteId: SiteId('wiki'),
        initUrl: 'https://wikipedia.org/',
        name: 'Wikipedia',
        tabs: [
          SiteTab.primary(url: 'https://wikipedia.org/'),
          SiteTab(id: TabId('w'), url: 'https://wikipedia.org/w', parentId: kPrimaryTabId),
          SiteTab(id: TabId('x'), url: 'https://wikipedia.org/x', parentId: kPrimaryTabId),
        ],
      );
      WebViewModel.siteLookup = (id) => {'gh': gh, 'ddg': ddg, 'wiki': wiki}[id];
      await pumpSheet(tester, sites: [
        ...sites(),
        TabsSheetSite(model: wiki, isCurrent: false, isLoaded: true),
      ], wayBack: TabReturn(
          fromSiteId: SiteId('wiki'), fromTabId: TabId('w'), toSiteId: SiteId('ddg'), toTabId: kPrimaryTabId));
      expect(find.text('In Wikipedia'), findsOneWidget,
          reason: 'nothing there runs as DuckDuckGo, but the way back is there');
      expect(find.text('wikipedia.org · where you were'), findsOneWidget);
      expect(find.text('https://wikipedia.org/x'), findsNothing);
      expect(find.text('1 more Wikipedia tab'), findsOneWidget);
    });

    testWidgets('a site the webspace hides still lists what runs as this one',
        (tester) async {
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true),
        TabsSheetSite(
            model: gh,
            isCurrent: false,
            isLoaded: false,
            inView: false),
      ]);
      expect(find.text('In GitHub'), findsOneWidget);
      expect(find.text(hosted), findsOneWidget);
      expect(find.text('All sites'), findsNothing,
          reason: 'one site of the webspace has tabs, so there is no scope');
    });

    testWidgets('All sites heads only the sites the webspace shows',
        (tester) async {
      final other = WebViewModel(
          siteId: SiteId('wiki'),
          initUrl: 'https://wikipedia.org/',
          name: 'Wikipedia');
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: other, isCurrent: false, isLoaded: false),
        TabsSheetSite(
            model: gh,
            isCurrent: false,
            isLoaded: false,
            inView: false),
      ]);
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      expect(find.textContaining('DuckDuckGo'), findsWidgets);
      expect(find.textContaining('Wikipedia'), findsWidgets);
      expect(find.textContaining('GitHub'), findsNothing);
    });

    testWidgets('a branch nothing elsewhere runs as gets no extra heading',
        (tester) async {
      // GitHub on the tab it opened in DuckDuckGo's domain while its routing
      // was off: that tab and its root both run as GitHub.
      gh.setActiveTab(TabId('f'));
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: gh, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: ddg, isCurrent: false, isLoaded: false),
      ]);
      expect(find.textContaining('In '), findsNothing);
    });

    testWidgets('a site run below the tab on screen brings its tree in',
        (tester) async {
      // GitHub on its home tab: everything below it is on the branch,
      // including the tab that runs as DuckDuckGo.
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: gh, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: ddg, isCurrent: false, isLoaded: false),
      ]);
      expect(find.text('In DuckDuckGo'), findsOneWidget);
      expect(find.text(ddgHome), findsOneWidget);
      expect(find.text(ddgChild), findsOneWidget);
    });

    testWidgets('a tap opens the tab in the site whose tree holds it',
        (tester) async {
      final opened = <(WebViewModel, String)>[];
      await pumpSheet(tester,
          sites: sites(),
          onOpenTab: (site, {required tabId}) => opened.add((site, tabId)));
      await tester.tap(find.text(hosted));
      await tester.pump();
      expect(opened, [(gh, 'h')]);
    });

    testWidgets('the other site\'s own tabs open from here too', (tester) async {
      final opened = <(WebViewModel, String)>[];
      void open(WebViewModel site, {required String id}) =>
          opened.add((site, id));
      // A tap pops the sheet, so each tab gets a sheet of its own.
      await pumpSheet(tester,
          sites: sites(),
          onOpenTab: (site, {required tabId}) => open(site, id: tabId));
      await tester.tap(find.text('https://github.com/'));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await pumpSheet(tester,
          sites: sites(),
          onOpenTab: (site, {required tabId}) => open(site, id: tabId));
      await tester.tap(find.text('1 more GitHub tab'));
      await tester.pump();
      await tester.tap(find.text(foreign));
      await tester.pump();
      expect(opened, [(gh, kPrimaryTabId), (gh, 'f')],
          reason: 'a switcher over the whole tree, not only what runs as '
              'DuckDuckGo');
    });

    testWidgets('rows from another site\'s tree are not dragged from here',
        (tester) async {
      final moves = <String>[];
      await pumpSheet(tester, sites: sites(),
          onMoveTab: (_, {required tabId, required drop}) {
        moves.add(tabId);
        return true;
      });
      expect(draggable(ddgChild), isTrue);
      expect(draggable(hosted), isFalse);
      expect(draggable(below), isFalse);
      await dragRow(tester, from: hosted, to: ddgHome);
      expect(moves, isEmpty);
    });

    testWidgets('each row is marked with the container it runs in',
        (tester) async {
      await pumpSheet(tester, sites: sites());
      expect(markedAs(tester, text: ddgHome), same(ddg));
      expect(markedAs(tester, text: hosted), same(ddg));
      expect(markedAs(tester, text: below), same(gh));

      await tester.tap(find.text('All sites'));
      await tester.pump();
      expect(markedAs(tester, text: foreign), same(gh),
          reason: 'routing off: the tab runs in its opener\'s container');
      expect(find.text('as GitHub · duckduckgo.com'), findsOneWidget,
          reason: 'a foreign row names the site it runs as');
      expect(find.text('as DuckDuckGo · duckduckgo.com'), findsWidgets);
    });

    testWidgets('a mark draws its site\'s colour for the theme brightness',
        (tester) async {
      await pumpSheet(tester, sites: sites());
      Color colourOf(String text) {
        final mark = find.descendant(
          of: find.ancestor(of: find.text(text).first, matching: find.byType(InkWell)).first,
          matching: find.byType(ContainerMark),
        );
        final box = tester.widget<Container>(
            find.descendant(of: mark, matching: find.byType(Container)));
        return (box.decoration! as BoxDecoration).color!;
      }

      expect(colourOf(hosted),
          ContainerColors.of(1, brightness: Brightness.light));
      expect(
          colourOf(below), ContainerColors.of(0, brightness: Brightness.light));
      expect(containerColorOf(gh, brightness: Brightness.dark),
          ContainerColors.of(0, brightness: Brightness.dark));
    });

    testWidgets('the marks say nothing to a screen reader', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpSheet(tester, sites: sites());
      for (final e in find.byType(ContainerMark).evaluate()) {
        expect(
          find.ancestor(of: find.byWidget(e.widget), matching: find.byType(ExcludeSemantics)),
          findsNothing,
          reason: 'the exclusion is the mark\'s own, below it',
        );
        expect(
          find.descendant(of: find.byWidget(e.widget), matching: find.byType(ExcludeSemantics)),
          findsOneWidget,
        );
      }
      handle.dispose();
    });

    testWidgets('collapsing is per site, though tab ids repeat across sites',
        (tester) async {
      await pumpSheet(tester, sites: sites());
      await tester.tap(find.text('All sites'));
      await tester.pump();
      expect(find.text(ddgChild), findsOneWidget);
      // Both sites' first tab is the primary tab, with the same id. Collapse
      // GitHub's: DuckDuckGo's children stay.
      final ghHome = find.ancestor(
          of: find.text('https://github.com/'), matching: find.byType(InkWell));
      await tester.tap(find.descendant(
          of: ghHome.first, matching: find.byIcon(Icons.keyboard_arrow_down)));
      await tester.pumpAndSettle();
      expect(find.text(foreign), findsNothing);
      expect(find.text(ddgChild), findsOneWidget);
    });

    testWidgets('collapsing a subtree from here collapses it in its own tree',
        (tester) async {
      await pumpSheet(tester, sites: sites());
      final row = find.ancestor(of: find.text(hosted), matching: find.byType(InkWell));
      await tester.tap(find.descendant(
          of: row.first, matching: find.byIcon(Icons.keyboard_arrow_down)));
      await tester.pumpAndSettle();
      expect(find.text(below), findsNothing);
      expect(find.text('1 tab hidden'), findsOneWidget);
      await tester.tap(find.text('All sites'));
      await tester.pump();
      expect(find.text(below), findsNothing);
    });

    testWidgets('a double tap on a row opens the tab once and pops only the '
        'sheet', (tester) async {
      final opened = <String>[];
      await pumpLocalized(tester, home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => TabsSheet(
                  sites: sites(),
                  currentIndex: 0,
                  onOpenTab: (_, {required tabId}) => opened.add(tabId),
                  onNewTab: (_) {},
                  onCloseTab: (_, {required tabId}) async =>
                      (listing: (sites: sites(), wayBack: null), kept: null),
                  onCloseSubtree: (_, {required tabId}) async =>
                      (listing: (sites: sites(), wayBack: null), kept: null),
                ),
              ),
              child: const Text('open sheet'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open sheet'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(hosted));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.text(hosted), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(opened, ['h']);
      expect(find.text('open sheet'), findsOneWidget,
          reason: 'the second tap must not pop the page under the sheet');
    });
  });

  group('TAB-021 — the sheet fits the tabs it lists', () {
    WebViewModel titled(String name, {required String url, required String title}) {
      final m = WebViewModel(initUrl: url, name: name);
      m.setTabs([SiteTab.primary(url: url, title: title)]);
      return m;
    }

    double rowHeight(WidgetTester tester, {required String text}) => tester
        .getSize(find
            .ancestor(of: find.text(text).first, matching: find.byType(InkWell))
            .first)
        .height;

    testWidgets('a one-tab site is one row under its name, with no heading',
        (tester) async {
      final gh = siteWithChain('GitHub',
          urls: ['https://github.com/', 'https://github.com/pulls']);
      final hn = titled('Hacker News',
          url: 'https://news.ycombinator.com/', title: 'Hacker News');
      final wiki = titled('Wikipedia',
          url: 'https://en.wikipedia.org/wiki/Tab', title: 'Tab (interface)');
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: gh, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: hn, isCurrent: false, isLoaded: false),
        TabsSheetSite(model: wiki, isCurrent: false, isLoaded: false),
      ]);
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      expect(find.text('GitHub · 2 tabs'), findsWidgets,
          reason: 'a site with two tabs keeps its heading');
      expect(find.text('Hacker News · 1 tab'), findsNothing);
      expect(find.text('Wikipedia · 1 tab'), findsNothing);
      expect(find.text('Wikipedia'), findsOneWidget);
      expect(find.text('Tab (interface)'), findsOneWidget,
          reason: 'the second line is the page');
      expect(find.text('Hacker News'), findsOneWidget,
          reason: 'a title that repeats the name is not said twice');
      expect(find.text('news.ycombinator.com'), findsOneWidget);
      expect(markedAs(tester, text: 'Wikipedia'), same(wiki));
    });

    testWidgets('a long press on a one-tab row moves its site (TAB-016)',
        (tester) async {
      final gh = siteWithChain('GitHub', urls: ['https://github.com/']);
      final md = siteWithChain('Mastodon', urls: ['https://mastodon.social/']);
      final moves = <(String, String)>[];
      await pumpSheet(
        tester,
        sites: [
          TabsSheetSite(model: gh, isCurrent: true, isLoaded: true),
          TabsSheetSite(model: md, isCurrent: false, isLoaded: false),
        ],
        onMoveSite: (id, {required ontoSiteId}) async {
          moves.add((id, ontoSiteId));
          return null;
        },
      );
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(tester.getCenter(find.text('Mastodon')));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      final end = tester.getCenter(find.text('GitHub').last);
      await gesture.moveTo(end - const Offset(0, 1));
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(moves, [(md.siteId, gh.siteId)]);
    });

    testWidgets('rows keep their comfortable spacing while every row fits',
        (tester) async {
      final site = siteWithChain('GitHub', urls: [
        'https://github.com/',
        'https://github.com/pulls',
        'https://github.com/pull/601',
      ]);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: site, isCurrent: true, isLoaded: true),
      ]);
      await tester.pumpAndSettle();
      expect(rowHeight(tester, text: 'https://github.com/pulls'),
          TapTargets.compact + 2 * TabRowDensity.comfortable.rowPadding);
    });

    testWidgets('a list that would scroll opens compact and stays so after a '
        'close', (tester) async {
      final site = siteWithRoots('GitHub', urls: [
        for (var i = 0; i < 24; i++) 'https://github.com/p$i',
      ]);
      List<TabsSheetSite> sites() =>
          [TabsSheetSite(model: site, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites(), onCloseTab: (m, {required tabId}) async {
        m.setTabs([for (final t in m.tabs) if (t.id != tabId) t]);
        return (listing: (sites: sites(), wayBack: null), kept: null);
      });
      await tester.pumpAndSettle();
      final compact = rowHeight(tester, text: 'https://github.com/p1');
      expect(compact, TapTargets.compact,
          reason: 'compact takes the space around a row, not its buttons');
      for (var i = 4; i < 24; i++) {
        await tester.tap(closeButtonOf('https://github.com/p$i'));
        await tester.pumpAndSettle();
      }
      expect(site.tabs, hasLength(4));
      expect(rowHeight(tester, text: 'https://github.com/p1'), compact,
          reason: 'the spacing holds while the sheet is up');
    });

    testWidgets('a tree with no nesting keeps no column for chevrons',
        (tester) async {
      final flat = siteWithRoots('Flat',
          urls: ['https://a.example/', 'https://a.example/b']);
      final nested = siteWithChain('Nested',
          urls: ['https://b.example/', 'https://b.example/c']);
      double markX(String text) => tester
          .getTopLeft(find.descendant(
              of: find.ancestor(of: find.text(text), matching: find.byType(InkWell)).first,
              matching: find.byType(ContainerMark)))
          .dx;
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: flat, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: nested, isCurrent: false, isLoaded: false),
      ]);
      await tester.tap(find.text('All sites'));
      await tester.pumpAndSettle();
      expect(markX('https://b.example/') - markX('https://a.example/'),
          TapTargets.compact - Spacing.sm);
    });

    testWidgets('the scope switch sits under the list, the note at its end',
        (tester) async {
      final a = siteWithChain('GitHub', urls: ['https://github.com/']);
      final b = siteWithChain('Mastodon', urls: ['https://mastodon.social/']);
      await pumpSheet(tester, sites: [
        TabsSheetSite(model: a, isCurrent: true, isLoaded: true),
        TabsSheetSite(model: b, isCurrent: false, isLoaded: false),
      ]);
      final list = tester.getRect(find.byType(ListView));
      expect(tester.getTopLeft(find.byType(SegmentedButton<bool>)).dy,
          greaterThanOrEqualTo(list.bottom));
      expect(
          find.descendant(
              of: find.byType(ListView),
              matching: find.textContaining('recent tabs stay loaded')),
          findsOneWidget);
    });
  });

  group('TAB-022 — a close from the sheet can be taken back', () {
    ClosedTabs keptOf(WebViewModel site, {required TabId tabId}) => ClosedTabs(
          site: site.siteId,
          tabs: [
            ClosedTab(
              tab: site.tabs.firstWhere((t) => t.id == tabId),
              index: 1,
              adopt: const {},
            ),
          ],
        );

    Future<(WebViewModel, List<ClosedTabs>)> pumpWithUndo(WidgetTester tester,
        {bool keeps = true}) async {
      final site = siteWithChain('GitHub',
          urls: ['https://github.com/', 'https://github.com/pulls']);
      final reopened = <ClosedTabs>[];
      List<TabsSheetSite> sites() =>
          [TabsSheetSite(model: site, isCurrent: true, isLoaded: true)];
      await pumpSheet(
        tester,
        sites: sites(),
        onCloseTab: (m, {required tabId}) async {
          final kept = keeps ? keptOf(m, tabId: tabId) : null;
          m.setTabs([for (final t in m.tabs) if (t.id != tabId) t]);
          return (listing: (sites: sites(), wayBack: null), kept: kept);
        },
        onReopen: (closed) async {
          reopened.add(closed);
          return (sites: sites(), wayBack: null);
        },
      );
      return (site, reopened);
    }

    testWidgets('a close shows an undo bar that hands the close back',
        (tester) async {
      final (_, reopened) = await pumpWithUndo(tester);
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pumpAndSettle();
      expect(find.text('Closed “https://github.com/pulls”'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(reopened, hasLength(1));
      expect(reopened.single.first.url, 'https://github.com/pulls');
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('the bar leaves after a few seconds', (tester) async {
      await pumpWithUndo(tester);
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsOneWidget);
      await tester.pump(Motion.undoOffer);
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsNothing);
    });

    testWidgets('it stays while a screen reader drives the app, as an action SnackBar does',
        (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await pumpWithUndo(tester);
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pumpAndSettle();
      await tester.pump(Motion.undoOffer * 3);
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsOneWidget);
    });

    testWidgets('nothing kept, no bar', (tester) async {
      await pumpWithUndo(tester, keeps: false);
      await tester.tap(closeButtonOf('https://github.com/pulls'));
      await tester.pumpAndSettle();
      expect(find.text('Undo'), findsNothing);
    });
  });

  const runAsTip = 'Run as…';

  SemanticsFinder offeringRunAs() => find.semantics.byPredicate(
      (n) => customActionLabels(n).contains(runAsTip),
      describeMatch: (_) => 'a row offering $runAsTip');

  group('LIR-027 — run a tab as another site', () {
    late WebViewModel ddg;
    late WebViewModel personal;
    late WebViewModel work;

    setUp(() {
      personal = WebViewModel(
          siteId: SiteId('personal-gh'),
          initUrl: 'https://github.com/',
          name: 'Personal GitHub');
      work = WebViewModel(
          siteId: SiteId('work-gh'),
          initUrl: 'https://github.com/work',
          name: 'Work GitHub');
      ddg = WebViewModel(
        siteId: SiteId('ddg'),
        initUrl: 'https://duckduckgo.com/',
        name: 'DuckDuckGo',
        tabs: [
          SiteTab.primary(url: 'https://duckduckgo.com/'),
          SiteTab(
              id: TabId('gh'),
              url: 'https://github.com/x',
              parentId: kPrimaryTabId,
              hostSiteId: SiteId('personal-gh'),
              homeUrl: 'https://github.com/x'),
        ],
      );
      WebViewModel.siteLookup = (id) =>
          [personal, work, ddg].where((m) => m.siteId == id).firstOrNull;
    });

    tearDown(() => WebViewModel.siteLookup = null);

    testWidgets(
        'LIR-027: a screen reader\'s Run as lists the sites a row may run '
        'as, the current one ticked, and runs it as the one picked; no button '
        'on the row', (tester) async {
      final semantics = tester.ensureSemantics();
      final ran = <(TabId, SiteId)>[];
      final sites = [TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites, runAs: (
        hosts: (site, {required tabId}) =>
            tabId == TabId('gh') ? [personal, work] : const [],
        run: (site, {required tabId, required host}) async {
          ran.add((tabId, host.siteId));
          return (sites: sites, wayBack: null);
        },
      ));

      expect(find.byTooltip(runAsTip), findsNothing);
      expect(offeringRunAs(), findsOneWidget);
      performCustomAction(offeringRunAs(), label: runAsTip);
      await tester.pumpAndSettle();

      final dialog = find.byType(SimpleDialog);
      expect(find.descendant(of: dialog, matching: find.text('Personal GitHub')),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('Work GitHub')),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('DuckDuckGo')),
          findsNothing);
      expect(
          tester
              .widget<ListTile>(find.ancestor(
                  of: find.descendant(
                      of: dialog, matching: find.text('Personal GitHub')),
                  matching: find.byType(ListTile)))
              .selected,
          isTrue);

      await tester.tap(
          find.descendant(of: dialog, matching: find.text('Work GitHub')));
      await tester.pumpAndSettle();
      expect(ran, [(TabId('gh'), SiteId('work-gh'))]);
      semantics.dispose();
    });

    testWidgets('LIR-027: picking the site it runs as changes nothing',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final ran = <SiteId>[];
      final sites = [TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites, runAs: (
        hosts: (site, {required tabId}) =>
            tabId == TabId('gh') ? [personal, work] : const [],
        run: (site, {required tabId, required host}) async {
          ran.add(host.siteId);
          return (sites: sites, wayBack: null);
        },
      ));
      performCustomAction(offeringRunAs(), label: runAsTip);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(
          of: find.byType(SimpleDialog), matching: find.text('Personal GitHub')));
      await tester.pumpAndSettle();
      expect(ran, isEmpty);
      semantics.dispose();
    });

    testWidgets('LIR-027: no Run as where no other site may run the tab',
        (tester) async {
      final semantics = tester.ensureSemantics();
      final sites = [TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites, runAs: (
        hosts: (site, {required tabId}) => const [],
        run: (site, {required tabId, required host}) async =>
            (sites: sites, wayBack: null),
      ));
      expect(offeringRunAs(), findsNothing);
      semantics.dispose();
    });
  });

  const moveTip = 'Move to site…';

  group('LIR-025 — move a tab to another site', () {
    late WebViewModel ddg;
    late WebViewModel mastodon;
    late WebViewModel github;

    setUp(() {
      mastodon = WebViewModel(
          siteId: SiteId('mastodon'),
          initUrl: 'https://mastodon.social/',
          name: 'Mastodon');
      github = WebViewModel(
          siteId: SiteId('gh'),
          initUrl: 'https://github.com/',
          name: 'GitHub');
      ddg = WebViewModel(
        siteId: SiteId('ddg'),
        initUrl: 'https://duckduckgo.com/',
        name: 'DuckDuckGo',
        tabs: [
          SiteTab.primary(url: 'https://duckduckgo.com/'),
          SiteTab(
              id: TabId('r'),
              url: 'https://duckduckgo.com/?q=x',
              parentId: kPrimaryTabId),
        ],
      );
      WebViewModel.siteLookup = (id) =>
          [mastodon, github, ddg].where((m) => m.siteId == id).firstOrNull;
    });

    tearDown(() => WebViewModel.siteLookup = null);

    testWidgets(
        'LIR-025: a screen reader\'s move lists the sites a row may move to '
        'and moves it to the one picked; no button on the row', (tester) async {
      final semantics = tester.ensureSemantics();
      final moved = <(TabId, SiteId)>[];
      final sites = [TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites, moveTo: (
        sites: (site, {required tabId}) =>
            tabId == TabId('r') ? [mastodon, github] : const [],
        run: (site, {required tabId, required into, required drop}) async {
          moved.add((tabId, into.siteId));
          return (sites: sites, wayBack: null);
        },
      ));

      expect(find.byTooltip(moveTip), findsNothing);
      final offered = find.semantics.byPredicate(
          (n) => customActionLabels(n).contains(moveTip),
          describeMatch: (_) => 'a row offering $moveTip');
      expect(offered, findsOneWidget,
          reason: 'offered for the tab with somewhere to go, not the first');
      performCustomAction(offered, label: moveTip);
      await tester.pumpAndSettle();

      final dialog = find.byType(SimpleDialog);
      expect(find.descendant(of: dialog, matching: find.text('Mastodon')),
          findsOneWidget);
      expect(find.descendant(of: dialog, matching: find.text('DuckDuckGo')),
          findsNothing);
      await tester
          .tap(find.descendant(of: dialog, matching: find.text('GitHub')));
      await tester.pumpAndSettle();
      expect(moved, [(TabId('r'), SiteId('gh'))]);
      semantics.dispose();
    });

    testWidgets('LIR-025: dismissing the list moves nothing', (tester) async {
      final moved = <SiteId>[];
      final sites = [TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true)];
      await pumpSheet(tester, sites: sites, moveTo: (
        sites: (site, {required tabId}) =>
            tabId == TabId('r') ? [mastodon] : const [],
        run: (site, {required tabId, required into, required drop}) async {
          moved.add(into.siteId);
          return (sites: sites, wayBack: null);
        },
      ));
      final semantics = tester.ensureSemantics();
      performCustomAction(
          find.semantics.byPredicate(
              (n) => customActionLabels(n).contains(moveTip)),
          label: moveTip);
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(moved, isEmpty);
      semantics.dispose();
    });

    group('a drag onto another site\'s tree', () {
      const ddgR = 'https://duckduckgo.com/?q=x';
      const ghA = 'https://github.com/a';
      const ghB = 'https://github.com/b';

      Future<List<(TabId, SiteId, TabDrop)>> pumpTwo(WidgetTester tester,
          {List<WebViewModel> Function(WebViewModel site, {required TabId tabId})?
              destinations}) async {
        github.setTabs([
          SiteTab.primary(url: ghA),
          SiteTab(id: TabId('b'), url: ghB),
        ]);
        mastodon.setTabs([SiteTab.primary(url: 'https://mastodon.social/')]);
        final moved = <(TabId, SiteId, TabDrop)>[];
        final sites = [
          TabsSheetSite(model: ddg, isCurrent: true, isLoaded: true),
          TabsSheetSite(model: github, isCurrent: false, isLoaded: false),
          TabsSheetSite(model: mastodon, isCurrent: false, isLoaded: false),
        ];
        await pumpSheet(tester,
            sites: sites,
            title: 'All sites',
            onMoveTab: (site, {required tabId, required drop}) => false,
            moveTo: (
              sites: destinations ??
                  (site, {required tabId}) => identical(site, ddg) &&
                          tabId == TabId('r')
                      ? [github, mastodon]
                      : const [],
              run: (site, {required tabId, required into, required drop}) async {
                moved.add((tabId, into.siteId, drop));
                return (sites: sites, wayBack: null);
              },
            ));
        return moved;
      }

      testWidgets('LIR-025, TAB-015: the middle of a row of the site it may '
          'move to nests it there', (tester) async {
        final moved = await pumpTwo(tester);
        await dragRow(tester, from: ddgR, to: ghA);
        expect(moved.single.$1, TabId('r'));
        expect(moved.single.$2, github.siteId);
        expect(moved.single.$3.targetId, kPrimaryTabId);
        expect(moved.single.$3.zone, TabDropZone.into);
      });

      testWidgets('LIR-025, TAB-015: the top of a row puts it before that '
          'row', (tester) async {
        final moved = await pumpTwo(tester);
        await dragRow(tester, from: ddgR, to: ghB, fraction: 0.1);
        expect(moved.single.$3.targetId, TabId('b'));
        expect(moved.single.$3.zone, TabDropZone.before);
      });

      testWidgets('LIR-025: a one-tab site\'s row takes it as its last root',
          (tester) async {
        final moved = await pumpTwo(tester);
        await dragRow(tester, from: ddgR, to: 'Mastodon');
        expect(moved.single.$2, mastodon.siteId);
        expect(moved.single.$3.targetId, isNull);
      });

      testWidgets('LIR-025: a site\'s heading takes it as its last root',
          (tester) async {
        final moved = await pumpTwo(tester);
        await dragRow(tester, from: ddgR, to: 'GitHub · 2 tabs');
        expect(moved.single.$2, github.siteId);
        expect(moved.single.$3.targetId, isNull);
      });

      testWidgets('LIR-025, TAB-015: a site it may not move to refuses the '
          'drop', (tester) async {
        final moved = await pumpTwo(tester,
            destinations: (site, {required tabId}) => const []);
        await dragRow(tester, from: ddgR, to: ghA);
        await dragRow(tester, from: ddgR, to: 'Mastodon');
        await dragRow(tester, from: ddgR, to: 'GitHub · 2 tabs');
        expect(moved, isEmpty);
      });
    });
  });
}
