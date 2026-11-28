import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/web_view_model.dart';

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
}
