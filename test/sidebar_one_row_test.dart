// The sidebar's top in one row, behind its Experimental switch (DEVTOOLS-011,
// WEBSPACE-021): the logo, the webspace selector and the sidebar's buttons
// side by side, and the way back from the webspaces naming them.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/site_sidebar.dart';

import 'helpers/localized.dart';
import 'helpers/real_app.dart';

const wide = Size(1200, 900);

Finder inSidebar(Finder matching) =>
    find.descendant(of: find.byType(SiteSidebar).first, matching: matching);

void main() {
  late WebViewModel docs, mail;
  late Webspace work;

  setUp(() {
    docs = WebViewModel(initUrl: 'https://docs.test', name: 'Docs');
    mail = WebViewModel(initUrl: 'https://mail.test', name: 'Mail');
    work = Webspace(name: 'Work', siteIds: [docs.siteId, mail.siteId]);
  });

  Future<void> start(WidgetTester tester,
      {required bool developerMode,
      required bool oneRow,
      bool legacy = false}) async {
    setViewSize(tester, size: wide);
    await pumpRealApp(
      tester,
      sites: [docs, mail],
      webspaces: [work],
      prefs: {
        'legacyDesign': legacy,
        'siteNavigation': 'sidebar',
        'sidebarState': 'open',
        'developerMode': developerMode,
        'experimentalSidebarOneRow': oneRow,
      },
    );
    await openWebspace(tester, name: 'Work');
    await openSiteFromDrawer(tester, name: 'Docs');
  }

  Rect logo(WidgetTester tester) => tester
      .getRect(inSidebar(find.byKey(const Key('drawer_back_to_webspaces'))));
  Rect selector(WidgetTester tester) => tester
      .getRect(inSidebar(find.byKey(const Key('drawer_webspace_selector'))));

  for (final (developerMode, oneRow) in [(false, true), (true, false)]) {
    testWidgets('DEVTOOLS-011 with developer mode $developerMode and the '
        'switch $oneRow the sidebar keeps its logo over the selector',
        (tester) async {
      await start(tester, developerMode: developerMode, oneRow: oneRow);
      expect(selector(tester).top, greaterThanOrEqualTo(logo(tester).bottom));
    });
  }

  testWidgets('WEBSPACE-021 with its Experimental switch the logo, the '
      'selector and the sidebar\'s buttons share one row', (tester) async {
    await start(tester, developerMode: true, oneRow: true);
    final l = logo(tester), s = selector(tester);
    final toggle = tester.getRect(inSidebar(find.byTooltip('Tab tree')));
    expect(s.center.dy, closeTo(l.center.dy, 1));
    expect(toggle.center.dy, closeTo(l.center.dy, 1));
    expect(l.right, lessThanOrEqualTo(s.left));
    expect(s.right, lessThanOrEqualTo(toggle.left));
  });

  testWidgets('WEBSPACE-021 with its Experimental switch the way back names '
      'the webspaces, not the webspace the header already names',
      (tester) async {
    await start(tester, developerMode: true, oneRow: true);
    await tester.tap(inSidebar(find.byTooltip('Choose webspace')));
    await settleRealApp(tester);
    final back = find.byKey(const Key('webspace_picker_back'));
    expect(find.descendant(of: back, matching: find.text('Webspaces')),
        findsOneWidget);
    expect(
        find.descendant(
            of: back,
            matching: find.textContaining('Work', findRichText: true)),
        findsNothing);
  });

  testWidgets('WEBSPACE-021 the legacy design takes the one-row top too',
      (tester) async {
    await start(tester, developerMode: true, oneRow: true, legacy: true);
    expect(selector(tester).center.dy, closeTo(logo(tester).center.dy, 1));
  });
}
