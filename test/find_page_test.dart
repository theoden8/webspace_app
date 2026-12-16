import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/home_widget_engine.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/find_page.dart';

import 'helpers/localized.dart';

/// HSW-003: an iOS widget's search opens a screen of its own listing the
/// user's sites, which typing narrows, and the row picked is its answer.
void main() {
  final github = WebViewModel(initUrl: 'https://github.com/', name: 'GitHub');
  final gitlab = WebViewModel(initUrl: 'https://gitlab.com/', name: 'GitLab');
  HomeWidgetSite site(WebViewModel m) => (
        id: m.siteId,
        name: m.getDisplayName(),
        url: m.initUrl,
        incognito: false,
        archived: false,
        running: false,
        unread: null,
        used: DateTime.fromMillisecondsSinceEpoch(0),
      );

  Future<Future<FindRow?>> open(WidgetTester tester,
      {List<WebViewModel> searches = const []}) async {
    late Future<FindRow?> answer;
    await pumpLocalized(tester,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => answer = Navigator.of(context).push<FindRow>(
              MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => FindPage((
                  sites: [site(github), site(gitlab)],
                  models: [github, gitlab],
                  search: searches.firstOrNull?.siteId,
                  searches: [for (final m in searches) m.siteId],
                )),
              ),
            ),
            child: const Text('open'),
          ),
        ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return answer;
  }

  testWidgets('HSW-003 the search is a screen of its own listing the sites',
      (tester) async {
    final answer = await open(tester);
    expect(find.byType(FindPage), findsOneWidget);
    expect(find.text('open'), findsNothing, reason: 'it covers the screen');
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('GitLab'), findsOneWidget);
    final row = find.ancestor(of: find.text('GitHub'), matching: find.byType(ListTile));
    expect(tester.getSize(row).height, lessThanOrEqualTo(56),
        reason: 'rows as dense as the Android screen\'s, so most fit above the keyboard');
    await tester.enterText(find.byType(TextField), 'hub');
    await tester.pumpAndSettle();
    expect(find.text('GitLab'), findsNothing);
    await tester.tap(find.text('GitHub'));
    await tester.pumpAndSettle();
    expect(await answer, isA<FindSite>());
  });

  testWidgets('HSW-003 a query runs in the default search site, or the one picked',
      (tester) async {
    final answer = await open(tester, searches: [gitlab, github]);
    await tester.enterText(find.byType(TextField), 'flutter');
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ChoiceChip, 'GitLab'), findsOneWidget);
    expect(
        tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'GitLab')).selected,
        isTrue,
        reason: 'the default comes first and is picked');
    await tester.tap(find.widgetWithText(ChoiceChip, 'GitHub'));
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(await answer,
        isA<FindSearch>().having((r) => r.site, 'site', github.siteId));
  });
}
