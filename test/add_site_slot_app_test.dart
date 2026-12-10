import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/screens/add_site.dart' show AddSiteLine;
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/url_bar.dart';

import 'helpers/real_app.dart';

/// The add-site line in the page's input bar slot, where the drawer, the
/// sidebar and the legacy list's add button open it (EDIT-012): no screen of
/// its own, the URL bar back once it closes.
void main() {
  Finder line() => find.byType(AddSiteLine);
  Finder field() =>
      find.descendant(of: line(), matching: find.byType(TextField));

  Future<List<Webspace>> savedWebspaces() async => [
        for (final raw in (await SharedPreferences.getInstance())
            .getStringList('webspaces')!)
          Webspace.fromJson(jsonDecode(raw) as Map<String, dynamic>),
      ];

  Future<void> openDrawer(WidgetTester tester) async {
    await tester.tap(find.byTooltip('Open navigation menu'));
    await settleRealApp(tester);
  }

  testWidgets('EDIT-012 the drawer\'s Add Site opens the line where the URL '
      'bar sits, and the URL bar comes back when it closes', (tester) async {
    await pumpRealApp(
      tester,
      sites: [WebViewModel(initUrl: 'https://docs.test', name: 'Docs')],
      prefs: {'showUrlBar': true},
    );
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'Docs');
    expect(find.byType(UrlBar), findsOneWidget);

    await openDrawer(tester);
    await tester.tap(find.text('Add Site'));
    await settleRealApp(tester);

    expect(line(), findsOneWidget);
    expect(find.byType(UrlBar), findsNothing,
        reason: 'the line takes the URL bar\'s place');
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    expect(scaffold.isDrawerOpen, isFalse);
    final screen = tester.getSize(find.byType(Scaffold).first);
    expect(tester.getBottomLeft(line()).dy, greaterThan(screen.height * 0.8),
        reason: 'at the bottom of the page, over no route of its own');

    await tester.tap(find.byTooltip('Cancel'));
    await settleRealApp(tester);
    expect(line(), findsNothing);
    expect(find.byType(UrlBar), findsOneWidget);
  });

  testWidgets('EDIT-012 Back closes the line before anything under it',
      (tester) async {
    await pumpRealApp(
      tester,
      sites: [WebViewModel(initUrl: 'https://docs.test', name: 'Docs')],
    );
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'Docs');
    await openDrawer(tester);
    await tester.tap(find.text('Add Site'));
    await settleRealApp(tester);
    expect(line(), findsOneWidget);

    await tester.binding.handlePopRoute();
    await settleRealApp(tester);
    expect(line(), findsNothing);
    expect(find.text('Docs'), findsWidgets, reason: 'the site stays on screen');
  });

  testWidgets('EDIT-012 EDIT-013 the legacy list\'s add button opens the '
      'line; its Add button adds with the keyboard put away, into the '
      'selected webspace', (tester) async {
    final docs = WebViewModel(initUrl: 'https://docs.test', name: 'Docs');
    final work = Webspace(name: 'Work', siteIds: [docs.siteId]);
    await pumpRealApp(tester, sites: [docs], webspaces: [work]);
    await openWebspace(tester, name: 'Work');
    // Selecting a webspace in the legacy list opens its drawer.
    final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
    if (scaffold.isDrawerOpen) {
      scaffold.closeDrawer();
      await settleRealApp(tester);
    }

    final add = find.byType(FloatingActionButton);
    expect(add, findsOneWidget);
    await tester.tap(add);
    await settleRealApp(tester);
    expect(line(), findsOneWidget);
    expect(add, findsNothing, reason: 'the line stands in for the button');

    await tester.enterText(field(), 'notes.test');
    FocusManager.instance.primaryFocus?.unfocus();
    await settleRealApp(tester);
    // The address preview's lookup times out on the test clock.
    await tester.pump(const Duration(seconds: 5));
    await tester.tap(find.byTooltip('Add'));
    await settleRealApp(tester);

    expect(line(), findsNothing);
    final saved = await savedWebspaces();
    final added = saved.singleWhere((w) => w.id == work.id).siteIds
      ..remove(docs.siteId);
    expect(added, hasLength(1));
  });
}
