import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/connectivity_service.dart';
import 'package:webspace/services/webview_back.dart' show kBackSettle;
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/site_menu.dart';

import 'helpers/real_app.dart';

/// NAV-005: the menu's Back takes the back gesture's step through the page
/// (NAV-002), so it goes back where the page has a page behind it, past a
/// `canGoBack()` that misses one on WebKit. At the start of a root tab it
/// does nothing; at the start of a child tab it hands back (TAB-007,
/// `test/back_button_test.dart`).
void main() {
  setUp(() => ConnectivityService.onlineOverride = Future.value(true));

  for (final tabStrip in [false, true]) {
    for (final history in [true, false]) {
      testWidgets(
          'NAV-005: Back in the ${tabStrip ? 'tab strip' : 'app bar'} menu '
          '${history ? 'goes back' : 'does nothing'} where the page has '
          '${history ? 'a' : 'no'} page behind it, and closes the menu',
          (tester) async {
        await pumpRealApp(
          tester,
          sites: [WebViewModel(initUrl: 'https://example.test', name: 'Site')],
          prefs: {'showTabStrip': tabStrip},
        );
        await openWebspace(tester, name: 'All');
        await openSiteFromDrawer(tester, name: 'Site');
        await attachWebViews(tester);
        if (history) await pageMovesTo(tester, url: 'https://example.test/next');
        final view = await webViewControllerOf(tester,
            view: find.byType(inapp.InAppWebView).evaluate().single.widget
                as inapp.InAppWebView);
        final before = (await view.getUrl()).toString();

        await tester.tap(find.byType(PopupMenuButton<SiteMenuAction>));
        await settleRealApp(tester);
        expect(find.text('Developer Tools'), findsOneWidget,
            reason: 'the menu is open');
        await tester.tap(find.descendant(
            of: find.byWidgetPredicate((w) => w is PopupMenuEntry),
            matching: find.widgetWithIcon(IconButton, Icons.arrow_back)));
        await tester.pump(kBackSettle);
        await settleRealApp(tester);

        expect(find.text('Developer Tools'), findsNothing,
            reason: 'the menu closed');
        final after = (await view.getUrl()).toString();
        expect(after == before, !history,
            reason: history ? 'the page went back' : 'nothing to go back to');
        expect(find.byType(inapp.InAppWebView), findsOneWidget,
            reason: 'a root tab stays');
      });
    }
  }
}
