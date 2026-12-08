import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/inappbrowser.dart' show InAppWebViewScreen;
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/real_app.dart';

/// LIR-021 through the shipped app: the nested screen's menu offers to keep
/// its page as a tab of the site it opened over, and keeping it closes the
/// screen into a child of that tab, run as a site that may run the page.
/// The engine's half is `keepAsTabHosts` in
/// `link_intent_dispatch_engine_test.dart`; here the page builds the rows and
/// the tabs controller makes the tab, so a gap between them fails too.
void main() {
  const checkout = 'https://other.test/checkout';

  WebViewModel shop() =>
      WebViewModel(initUrl: 'https://shop.test', name: 'Shop')
        ..tabsEnabled = true
        ..externalLinkMode = ExternalLinkMode.inApp;

  Future<void> openNested(WidgetTester tester,
      {required List<WebViewModel> sites, String at = checkout}) async {
    await pumpRealApp(tester, sites: sites, prefs: {'showUrlBar': true});
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'Shop');
    await attachWebViews(tester);
    await tester.enterText(find.byType(TextField).first, at);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await settleRealApp(tester);
    expect(find.byType(InAppWebViewScreen), findsOneWidget);
    await attachWebViews(tester);
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.descendant(
        of: find.byType(InAppWebViewScreen),
        matching: find.byTooltip('Show menu')));
    await settleRealApp(tester);
  }

  testWidgets('LIR-021: a page none of the sites may run is not kept, and '
      'the menu says why', (tester) async {
    await openNested(tester, sites: [shop()]);
    await openMenu(tester);

    expect(find.text('Keep as tab'), findsOneWidget);
    expect(find.text('None of your sites can run other.test in a tab here'),
        findsOneWidget);
    await tester.tap(find.text('Keep as tab'));
    await settleRealApp(tester);
    expect(find.byType(InAppWebViewScreen), findsOneWidget);
  });

  testWidgets('LIR-021: keeping the page closes the screen into a child of '
      'the tab it opened over, run as the site for it, and on screen',
      (tester) async {
    final other = WebViewModel(initUrl: 'https://other.test', name: 'Other');
    // A typed address of Other's would open as a tab of it (LIR-032), so the
    // screen opens elsewhere and its page moves there.
    await openNested(tester,
        sites: [shop(), other], at: 'https://third.test/cart');
    await pageHistoryChanged(tester, url: checkout);
    await settleRealApp(tester);
    final before = appSite('Shop');
    final parent = before.activeTabId;
    final count = before.tabs.length;
    await openMenu(tester);

    await tester.tap(find.textContaining('Keep as tab'));
    await settleRealApp(tester);

    expect(find.byType(InAppWebViewScreen), findsNothing);
    final after = appSite('Shop');
    expect(after.tabs, hasLength(count + 1));
    final kept = after.tabs.last;
    expect(kept.url, checkout);
    expect(kept.parentId, parent);
    expect(kept.hostSiteId, other.siteId);
    expect(kept.openerSiteId, isNull,
        reason: 'the user named the site, so no switch moves it');
    expect(after.activeTabId, kept.id);
  });
}
