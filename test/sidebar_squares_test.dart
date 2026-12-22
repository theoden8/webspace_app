import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/add_site.dart' show UnifiedFaviconImage;
import 'package:webspace/services/open_sites.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/tab_chips.dart';

import 'helpers/localized.dart';
import 'helpers/model_fixture.dart';
import 'helpers/semantics_actions.dart';

void main() {
  testWidgets('TAB-034 a square centres its icon and name, however short the '
      'name', (tester) async {
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 100,
          child: SidebarSquares(
            sites: [
              WebViewModel(initUrl: 'https://a.test', name: 'A'),
              WebViewModel(initUrl: 'https://b.test', name: 'Bravo'),
              WebViewModel(initUrl: 'https://c.test', name: 'Charlie'),
            ],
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
        ),
      ),
    )));
    await tester.pumpAndSettle();
    final icon = find.byType(UnifiedFaviconImage).first;
    final square = find.ancestor(of: icon, matching: find.byType(Material)).first;
    final middle = tester.getCenter(square).dx;
    expect(tester.getCenter(icon).dx, closeTo(middle, 0.5));
    expect(tester.getCenter(find.text('A')).dx, closeTo(middle, 0.5));
  });

  testWidgets('TAB-034 every square in the grid is one size, whatever its '
      'name, where tabs can be dragged between sites', (tester) async {
    final names = ['Perplexity', 'Claude', 'Google Gemini', 'X'];
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 400,
          child: SidebarSquares(
            sites: [
              for (final name in names)
                WebViewModel(
                    initUrl: 'https://${name.toLowerCase()}.test', name: name),
            ],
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
            move: (
              sites: (_, {required tabId}) => const [],
              run: (_, {required tabId, required into}) {},
            ),
          ),
        ),
      ),
    )));
    Size square(String name) => tester.getSize(find
        .ancestor(of: find.text(name), matching: find.byType(Material))
        .first);
    for (final name in names) {
      expect(square(name), square(names.first), reason: name);
    }
  });

  testWidgets('a screen reader opens a square, hears which is on screen and '
      'asks its menu, which a long press does otherwise', (tester) async {
    final semantics = tester.ensureSemantics();
    final a = WebViewModel(initUrl: 'https://a.test', name: 'Alpha');
    final b = WebViewModel(initUrl: 'https://b.test', name: 'Beta');
    final squares = <String>[];
    final menus = <String>[];
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 400,
          child: SidebarSquares(
            sites: [a, b],
            current: a,
            open: const OpenSites(),
            onSquare: (site) => squares.add(site.name),
            onToggleOpen: (_) {},
            actions: (
              open: (_, {required tabId}) {},
              close: (_, {required tabId}) {},
              add: (_) {},
            ),
            onMenu: (_, {required site, required position}) =>
                menus.add(site.name),
          ),
        ),
      ),
    )));
    SemanticsFinder square(String name) => pressable(name);
    expect(square('Alpha').evaluate().single, containsSemantics(isSelected: true));
    expect(square('Beta').evaluate().single, containsSemantics(isSelected: false));
    tester.semantics.tap(square('Beta'));
    expect(squares, ['Beta']);
    expect(customActionsOf(square('Beta')), {'Menu'});
    performCustomAction(square('Beta'), label: 'Menu');
    expect(menus, ['Beta']);
    semantics.dispose();
  });

  testWidgets('TAB-034 the open panel lists a site\'s tabs one to a line, '
      'each as wide as the panel, close together', (tester) async {
    final site = WebViewModel(initUrl: 'https://a.test', name: 'A');
    site.setTabs([
      SiteTab(id: site.activeTabId, url: site.initUrl, title: 'One'),
      SiteTab(id: TabId('At1'), url: 'https://a.test/1', title: 'Two'),
      SiteTab(id: TabId('At2'), url: 'https://a.test/2', title: 'Three'),
    ]);
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 290,
          height: 600,
          child: SidebarSquares(
            sites: [site],
            current: site,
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
        ),
      ),
    )));
    final chips = [
      for (final t in ['One', 'Two', 'Three'])
        tester.getRect(find.widgetWithText(TabChip, t)),
    ];
    for (final chip in chips) {
      expect(chip.width, greaterThan(240), reason: 'as wide as the panel');
      expect(chip.left, chips.first.left);
    }
    for (var i = 1; i < chips.length; i++) {
      expect(chips[i].top - chips[i - 1].bottom, lessThanOrEqualTo(0),
          reason: 'the tap targets meet, so the drawn chips sit close');
    }
  });

  for (final (height, across) in [(800.0, 1), (420.0, 2), (300.0, 3)]) {
    testWidgets('TAB-034 nine sites go $across to a row in a sidebar '
        '${height.toInt()} tall: the fewest of one, two and three that fit',
        (tester) async {
      final names = [
        'GitHub', 'GitLab', 'Codeberg', 'Hugging Face', 'Google Play',
        'Snapcraft', 'Apple', 'Crypto', 'Docs',
      ];
      await tester.pumpWidget(localizedApp(Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            height: height,
            child: SidebarSquares(
              sites: [
                for (final name in names)
                  WebViewModel(
                      initUrl: 'https://${name.toLowerCase().replaceAll(' ', '')}.test',
                      name: name),
              ],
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
          ),
        ),
      )));
      await tester.pumpAndSettle();
      final squares = [
        for (final name in names.take(across + 1))
          tester.getRect(find
              .ancestor(of: find.text(name), matching: find.byType(Material))
              .first),
      ];
      for (final square in squares.take(across)) {
        expect(square.top, squares.first.top, reason: 'one row');
      }
      expect(squares.last.top, greaterThan(squares.first.bottom),
          reason: 'square ${across + 1} starts the next row');
      expect(squares.first.width, closeTo((300 - 4 * 2) / across - 8, 1));
    });
  }

  testWidgets('TAB-034 an open site\'s tabs count toward the room: eight '
      'tabs open push nine squares to three a row, and shut, back to two',
      (tester) async {
    final names = [
      'GitHub', 'GitLab', 'Codeberg', 'Hugging Face', 'Google Play',
      'Snapcraft', 'Apple', 'Crypto', 'Docs',
    ];
    final sites = [
      for (final name in names)
        WebViewModel(
            initUrl: 'https://${name.toLowerCase().replaceAll(' ', '')}.test',
            name: name),
    ];
    final github = sites.first;
    github.setTabs([
      SiteTab(id: github.activeTabId, url: github.initUrl, title: 'Tab 0'),
      for (var i = 1; i < 8; i++)
        SiteTab(
            id: TabId('Gt$i'), url: '${github.initUrl}/$i', title: 'Tab $i'),
    ]);
    Future<void> pump({required OpenSites open}) =>
        tester.pumpWidget(localizedApp(Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              height: 450,
              child: SidebarSquares(
                sites: sites,
                current: github,
                open: open,
                onSquare: (_) {},
                onToggleOpen: (_) {},
                actions: (
                  open: (_, {required tabId}) {},
                  close: (_, {required tabId}) {},
                  add: (_) {},
                ),
                onMenu: (_, {required site, required position}) {},
              ),
            ),
          ),
        )));
    double top(String name) => tester
        .getRect(find
            .ancestor(of: find.text(name), matching: find.byType(Material))
            .first)
        .top;

    await pump(open: const OpenSites());
    await tester.pumpAndSettle();
    expect(top('Codeberg'), top('GitHub'), reason: 'tabs open: three a row');

    await pump(open: OpenSites(shut: {github.siteId}));
    await tester.pumpAndSettle();
    expect(top('GitLab'), top('GitHub'));
    expect(top('Codeberg'), greaterThan(top('GitHub')),
        reason: 'tabs shut: two a row');
  });

  testWidgets('TAB-034 a site alone in its row shows its icon beside its '
      'name, the name from the start', (tester) async {
    final names = ['GitHub', 'GitLab', 'Codeberg', 'Docs'];
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 300,
          height: 640,
          child: SidebarSquares(
            sites: [
              for (final name in names)
                WebViewModel(
                    initUrl: 'https://${name.toLowerCase()}.test', name: name),
            ],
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
        ),
      ),
    )));
    await tester.pumpAndSettle();
    final square = tester.getRect(find
        .ancestor(of: find.text('GitLab'), matching: find.byType(Material))
        .first);
    expect(square.width, greaterThan(270), reason: 'one to a row');
    final icon = tester.getRect(find.descendant(
        of: find
            .ancestor(of: find.text('GitLab'), matching: find.byType(Material))
            .first,
        matching: find.byType(UnifiedFaviconImage)));
    final name = tester.getRect(find.text('GitLab'));
    expect(icon.center.dy, closeTo(name.center.dy, 1), reason: 'side by side');
    expect(icon.right, lessThan(name.left));
    expect(name.left, lessThan(square.center.dx), reason: 'from the start');
  });
}
