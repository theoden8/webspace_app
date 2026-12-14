// How the webspaces move in and out of the sidebar (WEBSPACE-021, A11Y-011):
// either move animates, and reduced motion replaces the one with the other
// at once.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/widgets/picker_switch.dart';

void main() {
  Future<void> pump(WidgetTester tester,
          {required PickerMove move,
          required bool picking,
          required bool reduced}) =>
      tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: reduced),
          child: PickerSwitch(
            move: move,
            picker: picking ? const Text('Webspaces') : null,
            sites: const Text('Sites'),
          ),
        ),
      ));

  for (final move in PickerMove.values) {
    for (final reduced in [false, true]) {
      testWidgets('WEBSPACE-021 A11Y-011 $move, reduced $reduced: the sites '
          '${reduced ? 'give way at once to' : 'leave as'} the webspaces',
          (tester) async {
        await pump(tester, move: move, picking: false, reduced: reduced);
        await pump(tester, move: move, picking: true, reduced: reduced);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('Webspaces'), findsOneWidget);
        expect(find.text('Sites'), reduced ? findsNothing : findsOneWidget);
        await tester.pumpAndSettle();
        expect(find.text('Sites'), findsNothing);
      });
    }
  }
}
