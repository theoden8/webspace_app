// WEBSPACE-020: the legacy webspace list reorders its cards by a hold on a
// phone, as Flutter's own lists do there, and by a drag handle on a desktop.

import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/webspace_model.dart';

import 'helpers/localized.dart';

void main() {
  late List<(int, int)> moves;

  Widget list() {
    moves = [];
    return localizedApp(
      Scaffold(
        body: WebspacesListScreen(
          webspaces: [
            Webspace.all(),
            Webspace(name: 'Work'),
            Webspace(name: 'Home'),
            Webspace(name: 'Play'),
          ],
          sites: const [],
          accentColor: AccentColor.blue,
          showsTabCount: (_) => false,
          onOpenSite: (_) {},
          onSiteMenu: (context, {required site, required position}) {},
          onSelectWebspace: (_) {},
          onAddWebspace: () {},
          onEditWebspace: (_) {},
          onDeleteWebspace: (_) {},
          onReorder: (from, {required newIndex}) => moves.add((from, newIndex)),
        ),
      ),
    );
  }

  Future<void> dragCard(
    WidgetTester tester, {
    required String name,
    required bool hold,
  }) async {
    final drag = await tester.startGesture(tester.getCenter(find.text(name)));
    if (hold) {
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 100));
    }
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'WEBSPACE-020 on a phone a card has no drag handle; a hold lifts '
    'it and moves it',
    (tester) async {
      await tester.pumpWidget(list());
      expect(find.byIcon(Icons.drag_handle), findsNothing);

      await dragCard(tester, name: 'Work', hold: false);
      expect(moves, isEmpty, reason: 'a plain drag scrolls, it does not move');

      await dragCard(tester, name: 'Work', hold: true);
      expect(moves, isNotEmpty);
      expect(moves.single.$1, 1);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
    }),
  );

  testWidgets('WEBSPACE-020 on a desktop each card but All keeps its drag '
      'handle, which moves it', (tester) async {
    await tester.pumpWidget(list());
    expect(find.byIcon(Icons.drag_handle), findsNWidgets(3));

    final handle = find.byIcon(Icons.drag_handle).first;
    final drag = await tester.startGesture(tester.getCenter(handle));
    for (var i = 0; i < 10; i++) {
      await drag.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(moves.single.$1, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
