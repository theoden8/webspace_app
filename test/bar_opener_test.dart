import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/widgets/site_menu.dart';

import 'helpers/localized.dart';

/// PWA-002: a site's theme colour tints the app bar and inks its icons for
/// that colour, and a route copies the themes above whatever opened it. The
/// site menu opened from a white bar in a dark app drew its icons black on
/// its dark surface; what the bar opens takes the app's icon colours.
void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Color? drawn(WidgetTester tester, {required IconData icon}) => tester
      .widget<RichText>(find.descendant(
          of: find.byIcon(icon), matching: find.byType(RichText)))
      .text
      .style
      ?.color;

  testWidgets('the site menu under a tinted bar keeps the app icon colour',
      (tester) async {
    await pumpLocalized(
      tester,
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.white,
          foregroundColor: Colors.black,
          actions: [
            SiteMenuButton(
              placement: SiteMenuPlacement.appBar,
              state: () => (
                loading: false,
                tabsOn: false,
                fullscreen: false,
                offersShortcut: false,
                extensions: const [],
              ),
              nav: (
                back: () {},
                home: () {},
                share: () {},
                reload: () {},
                stop: () {},
                backInNewTab: null,
                duplicateTab: null,
              ),
              onSelected: (_) {},
            ),
          ],
        ),
      ),
    );
    expect(drawn(tester, icon: Icons.more_vert), Colors.black,
        reason: 'the menu button is ink on the bar');

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    for (final icon in [Icons.settings, Icons.share]) {
      expect(drawn(tester, icon: icon), isNot(Colors.black),
          reason: '$icon on the dark menu is not the bar\'s ink');
    }
  });
}
