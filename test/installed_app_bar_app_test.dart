import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/theme_color_watcher_shim.dart';
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_theme.dart';
import 'package:webspace/widgets/launch_cover.dart';

import 'helpers/real_app.dart';

AppBar _bar(WidgetTester tester) => tester.widget<AppBar>(find.byType(AppBar).first);

void main() {
  testWidgets('the app bar takes the colour the site on screen asked for, with '
      'ink that reads on it (PWA-002)', (tester) async {
    await pumpRealApp(tester, sites: [
      WebViewModel(
        initUrl: 'https://dark.test',
        name: 'Dark',
        themeColor: SiteThemeColor.parse('#1a237e'),
      ),
      WebViewModel(
        initUrl: 'https://light.test',
        name: 'Light',
        themeColor: SiteThemeColor.parse('#fff59d'),
      ),
      WebViewModel(
        initUrl: 'https://off.test',
        name: 'Off',
        installedApp: false,
        themeColor: SiteThemeColor.parse('#1a237e'),
      ),
      WebViewModel(initUrl: 'https://plain.test', name: 'Plain'),
    ]);
    await openWebspace(tester, name: 'All');

    await openSiteFromDrawer(tester, name: 'Dark');
    expect(_bar(tester).backgroundColor, const Color(0xFF1A237E));
    expect(_bar(tester).foregroundColor, Colors.white);

    await openSiteFromDrawer(tester, name: 'Light');
    expect(_bar(tester).backgroundColor, const Color(0xFFFFF59D));
    expect(_bar(tester).foregroundColor, Colors.black);

    await openSiteFromDrawer(tester, name: 'Off');
    expect(_bar(tester).backgroundColor, isNull,
        reason: 'a site not run as an installed app keeps the app\'s bar');

    await openSiteFromDrawer(tester, name: 'Plain');
    expect(_bar(tester).backgroundColor, isNull,
        reason: 'a site whose pages asked for no colour keeps the app\'s bar');
  });

  testWidgets("with no page colour the bar takes the manifest's (PWA-006), "
      "and the manifest's background covers the webview until a page shows "
      "or the cover's time is up (PWA-007)", (tester) async {
    const white = Color(0xFFFFFFFF);
    final stored = WebViewModel(
      initUrl: 'https://pwa.test',
      name: 'Pwa',
      manifest: (
        theme: SiteThemeColor.parse('#1b5e20'),
        background: SiteThemeColor.parse('#ffffff'),
      ),
    );
    await pumpRealApp(tester, sites: [
      stored,
      WebViewModel(initUrl: 'https://plain.test', name: 'Plain'),
    ]);
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'Pwa');
    expect(_bar(tester).backgroundColor, const Color(0xFF1B5E20));
    expect(_bar(tester).foregroundColor, Colors.white);

    Finder cover() => find.byType(LaunchCover);
    expect(cover(), findsOneWidget, reason: 'no page has shown yet');
    expect(tester.widget<LaunchCover>(cover()).color, white);
    await tester.pump(Motion.launchCover);
    await tester.pump();
    expect(find.descendant(of: cover(), matching: find.byType(ColoredBox)),
        findsNothing,
        reason: 'a page that never shows is not hidden for good');

    appSite('Pwa').notePageShown();
    await tester.pump();
    expect(cover(), findsNothing, reason: 'the first page shown takes it away');

    await openSiteFromDrawer(tester, name: 'Plain');
    expect(cover(), findsNothing, reason: 'a site without a manifest');
  });

  testWidgets("a slot showing a tab hosted as another site colours that "
      "site, never its own (PWA-005)", (tester) async {
    final github = WebViewModel(initUrl: 'https://github.com', name: 'GitHub')
      ..externalLinkMode = ExternalLinkMode.inApp
      ..routeOutboundLinks = true;
    final ddg =
        WebViewModel(initUrl: 'https://duckduckgo.com', name: 'DuckDuckGo');
    await pumpRealApp(tester, sites: [github, ddg]);
    await openWebspace(tester, name: 'All');
    await openSiteFromDrawer(tester, name: 'GitHub');
    await attachWebViews(tester);
    pageCallsHandler(
        opens: 'https://github.com',
        handler: kThemeColorHandler,
        url: 'https://github.com/',
        args: ['#24292e']);
    expect(appSite('GitHub').themeColor, SiteThemeColor.parse('#24292e'),
        reason: "the site's own page colours it");

    const search = 'https://duckduckgo.com/?q=webspace';
    await tapLink(tester, url: search);
    await attachWebViews(tester);
    expect(appSite('GitHub').runningIdentity.siteId, ddg.siteId,
        reason: 'the slot shows the hosted tab');
    pageCallsHandler(
        opens: search,
        handler: kThemeColorHandler,
        url: search,
        args: ['#de5833']);
    expect(appSite('DuckDuckGo').themeColor, SiteThemeColor.parse('#de5833'));
    expect(appSite('GitHub').themeColor, SiteThemeColor.parse('#24292e'),
        reason: "another site's page leaves GitHub's colour alone");
  });
}
