import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// TAB-005 / TAB-010 / TAB-020: where "New tab", "Duplicate tab" and the
/// page Back would go to in a new tab are reached from. The app has two
/// overflow menus (app bar, and the site strip's when the strip is on), and a
/// spec that names "the overflow menu" means both. "Duplicate tab" is a long
/// press on refresh only, and the back page a long press on back, never a
/// menu row.
/// Structural, because `_WebSpacePageState` is not constructible from a unit
/// test; the tab flows themselves are `TabsController`'s.
void main() {
  late String source;
  late String menu;
  late String tabs;
  late String links;

  setUpAll(() {
    // The page and its parts, which hold its links and its navigation.
    source = [
      for (final f in [
        'webspace_page',
        'webspace_page_links',
        'webspace_page_navigation',
      ])
        File('lib/screens/$f.dart').readAsStringSync(),
    ].join('\n');
    menu = File('lib/widgets/site_menu.dart').readAsStringSync();
    tabs = [
      for (final f in ['tabs_controller', 'tab_table'])
        File('lib/controllers/$f.dart').readAsStringSync(),
    ].join('\n');
    links = File('lib/controllers/link_controller.dart').readAsStringSync();
  });

  int count(String needle) =>
      RegExp(RegExp.escape(needle)).allMatches(source).length;

  test('both overflow menus offer New tab and neither offers Duplicate tab',
      () {
    expect(count('_siteMenu(SiteMenuPlacement.appBar)'), 1);
    expect(count('_siteMenu(SiteMenuPlacement.tabStrip)'), 1);
    expect('SiteMenuAction.newTab =>'.allMatches(menu), hasLength(1));
    expect(menu, isNot(contains('SiteMenuAction.duplicateTab')));
    expect(source, isNot(contains('SiteMenuAction.duplicateTab')));
  });

  test('a long press on the menus\' refresh button duplicates the tab', () {
    final refresh = RegExp(
      r'tooltip: loading\s*\? loc\.homeStopTooltip\s*'
      r': shortcutTooltip<ReloadPage>\(loc\.homeRefreshTooltip,\s*names: names\),\s*'
      r'onLongPress:\s*duplicateTab == null \? null : \(\) => close\(duplicateTab\),',
    );
    expect(refresh.allMatches(menu).length, 1);
    expect(count('duplicateTab: _tabs.forShownSite(_tabs.duplicateTab),'), 1);
  });

  test('a long press on the menus\' back button opens the back page in a '
      'new tab', () {
    final back = RegExp(
      r'tooltip: shortcutTooltip<GoBack>\(loc\.homeGoBackTooltip, names: names\),\s*'
      r'onLongPress:\s*backInNewTab == null \? null : \(\) => close\(backInNewTab\),',
    );
    expect(back.allMatches(menu).length, 1);
    expect(count('backInNewTab: _tabs.forShownSite(_tabs.openBackInNewTab),'),
        1);
    expect(
        RegExp(r'forShownSite\(Future<void> Function\(WebViewModel site\) act\) =>\s*'
                r'enabledFor\(_sites\.shown\)\s*\?')
            .hasMatch(tabs),
        isTrue,
        reason: 'both long presses offer nothing where the site has no tabs');
  });

  test('a duplicate opens parked: it never re-binds the webview', () {
    // The duplicate is the tab table's read, write and insert steps.
    final start = tabs.indexOf('TabPlace.tDupRead => Step(');
    expect(start, isNot(-1));
    final end = tabs.indexOf('TabPlace.tDupRemove => Step(', start);
    expect(end, isNot(-1));
    final body = tabs.substring(start, end);
    // The page on screen stays put: no switch, no dispose (TAB-002).
    expect(body.contains('TabPlace.tCap'), isFalse);
    expect(body.contains('TabPlace.tNav'), isFalse);
    expect(body.contains('disposeWebView('), isFalse);
    // Its back stack is written under the copy's own key, never the source's.
    expect(body.contains('saveState(_copyKey(c)'), isTrue);
    expect(tabs.contains('TabLifecycleEngine.insertAfter('), isTrue);
  });

  group('TAB-012 / TAB-013: tabs are per site', () {
    String firstStatement(String source, {required String signature}) {
      final start = source.indexOf(signature);
      expect(start, isNot(-1), reason: '$signature not found');
      // The body's brace, not a named-parameter list's.
      final open = source.indexOf(RegExp(r'\)\s*(async\s*)?\{'), start);
      final body = source.indexOf('{', open);
      return source.substring(body + 1, source.indexOf(';', body));
    }

    test('the gate is the site\'s own Tabs', () {
      expect(
        RegExp(r'bool enabledFor\(WebViewModel\? site\) =>[^;]*'
                r'site\.effectiveTabsEnabled;')
            .hasMatch(tabs),
        isTrue,
        reason: 'a kiosk site has no tabs',
      );
      expect(RegExp(r'\b_tabsEnabled\b').hasMatch(source), isFalse,
          reason: 'an app-wide gate would let a kiosk site reach its tabs');
      expect(RegExp(r'\bbool get enabled\b').hasMatch(tabs), isFalse,
          reason: 'an app-wide gate would let a kiosk site reach its tabs');
    });

    test('every way into tabs returns first when they are off', () {
      for (final (src, signature, gate) in [
        (tabs, 'Future<void> newTab(', '!enabledFor(model)'),
        (tabs, 'Future<void> duplicateTab(', '!enabledFor(model)'),
        (tabs, 'Future<void> openBackInNewTab(', '!enabledFor(model)'),
        (tabs, 'Future<bool> _closeChildTabOnBack(', '!enabledFor(_sites.shown)'),
        (tabs, 'Future<bool> _returnFromJumpOnBack(', '!enabledFor(_sites.shown)'),
        (source, 'Future<void> _showTabsSheet(', '!_tabs.enabledFor(_sites.shown)'),
        (tabs, 'Future<void> openChildTab(', '!owner.effectiveTabsEnabled'),
        (tabs, 'bool moveTab(', '!enabledFor(model)'),
        (tabs, 'Future<void> reopenLast(', '!enabledFor(_sites.shown)'),
      ]) {
        expect(firstStatement(src, signature: signature), contains(gate),
            reason: '$signature must return before doing anything while '
                'the site it acts on has no tabs');
      }
    });

    test('the link menu and a new-tab click open a tab only while the site '
        'has tabs (TAB-029)', () {
      String body(String signature) {
        final start = source.indexOf(signature);
        expect(start, isNot(-1), reason: '$signature not found');
        return source.substring(start, source.indexOf('\n  }\n', start));
      }

      expect(
          firstStatement(source,
              signature: 'List<_NewTabRow> _newTabRows('),
          contains('!_tabs.enabledFor(model)'),
          reason: 'a site without tabs looks for no site to host its link');
      final menu = body('Future<void> _linkMenu(');
      expect(menu, contains('_newTabRows(model, url: url)'),
          reason: 'the New tab rows are the menu\'s one way into tabs');
      final click = body('Future<void> _openLinkInNewTab(');
      expect(
          click,
          contains('if (!_tabs.enabledFor(model)) {\n'
              '      await _links.openLinkAsTapped('),
          reason: 'a site without tabs opens the click as a tap');
      expect(click, contains('case _:\n        await _links.openLinkAsTapped('),
          reason: 'a click no tab can take opens as a tap');
    });

    test('a hosted tab returns links to its owner only while it has tabs',
        () {
      expect(
        RegExp(r'site\.onReturnToOwner =\s*'
                r'site\.effectiveTabsEnabled\s*\?')
            .hasMatch(source),
        isTrue,
        reason: 'an owner without tabs has no tree to take the child',
      );
    });

    test('Back at the start of a tab tries the way back before closing it '
        '(TAB-019, TAB-007)', () {
      expect(
          RegExp(r'await _host\.backAtTabStart\(\)').allMatches(
              File('lib/controllers/back_gesture_controller.dart')
                  .readAsStringSync()),
          hasLength(3),
          reason: 'Android\'s canGoBack path and the attempt-then-compare '
              'path of every other host, and the menu\'s Back');
      expect(source,
          contains('Future<bool> backAtTabStart() => _s._tabs.backAtTabStart();'));
      expect(
          RegExp(r'(?<!Future<bool> )_closeChildTabOnBack\(\)')
              .allMatches(tabs),
          hasLength(1),
          reason: 'closing is reached only through the funnel');
      final funnel = tabs.substring(
          tabs.indexOf('Future<bool> backAtTabStart('),
          tabs.indexOf('Future<bool> _returnFromJumpOnBack('));
      expect(funnel.indexOf('_returnFromJumpOnBack()'),
          lessThan(funnel.indexOf('_closeChildTabOnBack()')));
    });

    test('a typed address takes the same steps as a tapped link (LIR-032)',
        () {
      expect(RegExp(r'onUrlSubmitted:').allMatches(source), hasLength(1));
      expect(
          source,
          contains(
              'onUrlSubmitted: (url) => _links.openTypedAddress(model, url: url),'));
      final start = links.indexOf('Future<void> openTypedAddress(');
      final body = links.substring(start, links.indexOf('\n  }\n', start));
      expect(body, contains('NavigationDecisionEngine.decideShouldOverrideUrlLoading('));
      expect(body, contains('NavigationDecisionEngine.stepFor('));
      final route = body.indexOf(
          'routeOutbound(model, url: url, decision: decision, hadGesture: true)');
      expect(route, isNot(-1));
      expect(body.indexOf('_openNestedAs('), greaterThan(route),
          reason: 'a nested screen only for what routing leaves');
      expect(File('lib/web_view_model.dart').readAsStringSync(),
          contains('NavigationDecisionEngine.stepFor('),
          reason: 'the page\'s own links take the same step');
    });

    test('work that cannot be dropped waits for the tab gate', () {
      String body(String signature, {String? src}) {
        final from = src ?? source;
        final start = from.indexOf(signature);
        expect(start, isNot(-1), reason: signature);
        return from.substring(start, from.indexOf('\n  }\n', start));
      }

      expect(tabs, contains('_gate.runWhenIdle(_closeIneligibleHostedTabsHeld)'));
      expect(body('Future<void> _parkChild(', src: tabs),
          contains('await _gate.idle();'),
          reason: 'a background insert must not be lost to a close in flight');
      for (final signature in [
        'Future<void> openLinkInNewTab(',
        'Future<void> openBackInNewTab(',
      ]) {
        expect(body(signature, src: tabs), contains('await _parkChild(model,'),
            reason: '$signature inserts through the one gated funnel');
      }
      expect(body('Future<void> _executeOpenInMain(', src: links),
          contains('await _tabs.bindOwnerRunTab(model);'));
      expect(body('Future<void> _ownerRun(', src: tabs),
          contains('await _gate.idle();'),
          reason: 'an owner URL waits for the move, never lands beside it');
      expect(body('Future<void> _loadInActiveTab(', src: links),
          contains('await _tabs.runWhenIdle('));
      for (final signature in [
        'Future<void> openTypedAddress(',
        'Future<void> returnToOwner(',
      ]) {
        expect(body(signature, src: links), contains('await _loadInActiveTab('),
            reason: '$signature loads through the one gated funnel');
      }
      expect(
          RegExp(r'await (\w+)')
              .allMatches(body('Future<void> _showTabsSheet('))
              .map((m) => m[1]),
          ['_presentTabsSheet'],
          reason: 'nothing, a stuck page least, keeps the list from opening; '
              'the sheet takes the keyboard as any route does (NAV-021)');
      expect(body('Future<void> _showTabsSheet('), contains('_isShowingTabsSheet'));
    });

    test('the tab list leaves out sites without tabs', () {
      final start = tabs.indexOf('List<TabsSheetSite> _sheetSitesOver(');
      expect(start, isNot(-1));
      final body = tabs.substring(start, tabs.indexOf('\n  }\n', start));
      expect(
        RegExp(r'for \(final i in view\)\s*'
                r'if \(everyInView \|\| enabledFor\(_sites\.models\[i\]\)\)')
            .hasMatch(body),
        isTrue,
        reason: 'only the sidebar lists a site without tabs, as one row that '
            'opens the site, never a tab it stored',
      );
      expect(
        RegExp(r'if \(!shown\.contains\(i\) && enabledFor\(_sites\.models\[i\]\)\)')
            .hasMatch(body),
        isTrue,
        reason: 'a site the webspace hides is listed for TAB-017 only when '
            'it has tabs',
      );
    });

    test('nothing tab-shaped is drawn while they are off', () {
      expect(
        RegExp(r'if \(currentModel != null && '
                r'_tabs\.enabledFor\(currentModel\) &&\s*'
                r'_surfaces\.tabCountButton\)\s*TabCountButton\(')
            .hasMatch(source),
        isTrue,
        reason: 'the tab count in the app bar',
      );
      expect(
        RegExp(r'SiteMenuAction\.newTab => state\.tabsOn\s*'
                r'\? \(Icons\.add, loc\.tabsNewTab, [^)]*\)\)\s*: null,')
            .hasMatch(menu),
        isTrue,
        reason: 'New tab, in the overflow menus',
      );
      expect(source, contains('tabsOn: _tabs.enabledFor(_sites.shown),'),
          reason: 'the menus read tabs as the site on screen has them');
void guarded(String src,
    {required int count, required RegExp guard, required String reason}) {
  final pills = 'TabCountPill('.allMatches(src).toList();
  expect(pills.length, count, reason: reason);
  for (final m in pills) {
    final before = src.substring(0, m.start);
    expect(before.substring(before.lastIndexOf('if (')), matches(guard));
  }
}

      guarded(File('lib/widgets/site_strip.dart').readAsStringSync(),
          count: 1,
          guard: RegExp(r'^if \(site\.effectiveTabsEnabled && '),
          reason: 'the strip chip counts tabs only where the site has them');
      expect(File('lib/widgets/site_drawer.dart').readAsStringSync(),
          matches(RegExp(r'showTabCount:\s*showsTabCount\(site\) &&')),
          reason: 'the drawer tile');
      expect(source, contains('showsTabCount: _tabs.enabledFor,'),
          reason: 'the drawer counts tabs only where the site has them');
      guarded(File('lib/widgets/site_grid_tile.dart').readAsStringSync(),
          count: 4,
          guard: RegExp(r'^if \(showTabCount\)'),
          reason: 'the two compact layouts and the folder library\'s icon '
              'and row');
    });
  });

  group('TAB-014: shortcut and reopen land a site with tabs', () {
    test('an always-home site with tabs lands on a home tab, not in place', () {
      final resets = File('lib/controllers/site_reset_controller.dart')
          .readAsStringSync();
      final at = resets.indexOf('Future<void> resetHomeOnLaunch(');
      expect(at, isNot(-1));
      final reset = resets.substring(at, resets.indexOf('\n  }\n', at));
      expect(reset, contains('if (_tabs.enabledFor(m)) m'));
      expect(reset, contains('await _tabs.landOnHomeTab(m);'));
      final land = tabs.substring(tabs.indexOf('Future<void> landOnHomeTab('));
      expect(land.substring(0, land.indexOf('\n  }\n')),
          contains('TabLifecycleEngine.homeLanding('));
    });

    test('a shortcut sends a site home only through Always open Home '
        '(HS-006)', () {
      final shortcuts =
          File('lib/controllers/shortcut_controller.dart').readAsStringSync();
      expect(RegExp(r'currentUrl\s*=').hasMatch(shortcuts), isFalse,
          reason: 'a launch opens the site where it was left; '
              'resetHomeOnLaunch, flagged by Always open Home, is the one '
              'way home');
      final cold = shortcuts.substring(
          shortcuts.indexOf('Future<WebViewModel?> resolveColdLaunch('));
      expect(cold.substring(0, cold.indexOf('\n  }\n')),
          contains('await _host.resetHomeOnLaunch(site);'));
      final warm =
          shortcuts.substring(shortcuts.indexOf('Future<void> _open('));
      final open = warm.substring(0, warm.indexOf('\n  }\n'));
      final covered = open.indexOf('await _host.enter(site, show: () async {');
      expect(covered, isNot(-1),
          reason: 'a warm tap switches under a cover, so the site the app '
              'was left on is not seen on the way in');
      expect(open.indexOf('await _host.resetHomeOnLaunch(site);'),
          greaterThan(covered));
      expect(open.indexOf('await _host.activate(site);'), greaterThan(covered));
    });
  });

  group('TAB-016: a site heading in the Tabs sheet moves the site', () {
    test('offered only where the drawer and the strip reorder', () {
      expect(
          count('onMoveSite: shown != null && _webspaces.canReorderView '
              '? _moveSiteInTabsSheet : null'),
          1);
    });

    test("the move is the drawer's reorder, not a copy of it", () {
      final start =
          source.indexOf('Future<List<TabsSheetSite>?> _moveSiteInTabsSheet(');
      expect(start, isNot(-1));
      final end = source.indexOf('\n  }\n', start);
      final body = source.substring(start, end);
      expect(
          body.contains('await _webspaces.reorderSite(from, newListIndex: to);'),
          isTrue);
      // Reordering "All" renumbers every site once its commit lands, so the
      // sheet gets them afresh after it.
      expect(body.contains('return _tabs.sheetSites();'), isTrue);
      expect(body.contains('.insert('), isFalse);
      expect(body.contains('.removeAt('), isFalse);
    });
  });
}
