import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/add_site.dart';

import 'helpers/add_site_line.dart';

void main() {
  Finder field() => find.descendant(
      of: find.byType(AddSiteLine), matching: find.byType(TextField));
  Finder add() => find.byTooltip('Add');
  Finder qr() => find.byTooltip('Add from QR code');
  Finder file() => find.byTooltip('Import File');

  /// The address preview's lookup, which typing starts, times out.
  Future<void> settlePreview(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 3));
  }

  testWidgets('EDIT-013 an address to add takes the place of the QR and file '
      'buttons, and they come back when it goes', (tester) async {
    await pumpAddSiteLine(tester,
        existingUrls: const ['https://added.example/']);
    expect(add(), findsNothing);
    expect(qr(), findsOneWidget);
    expect(file(), findsOneWidget);

    await tester.enterText(field(), 'example.com');
    await tester.pump();
    expect(add(), findsOneWidget);
    expect(qr(), findsNothing);
    expect(file(), findsNothing);

    await tester.enterText(field(), 'added.example');
    await tester.pump();
    expect(add(), findsNothing, reason: 'a site already added');
    expect(qr(), findsOneWidget);

    await tester.enterText(field(), 'notes');
    await tester.pump();
    expect(add(), findsNothing, reason: 'not an address');

    await tester.enterText(field(), '');
    await tester.pump();
    expect(add(), findsNothing);
    expect(file(), findsOneWidget);
    await settlePreview(tester);
  });

  testWidgets('EDIT-013 the Add button adds what the line holds with the '
      'keyboard put away', (tester) async {
    final answers = await pumpAddSiteLine(tester);
    await tester.enterText(field(), 'example.com');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('example.com'), findsOneWidget,
        reason: 'no dropdown without focus, only the line');

    await tester.tap(add());
    await tester.pump();
    expect(answers, [
      {'url': 'https://example.com', 'name': ''},
    ]);
    await settlePreview(tester);
  });

  testWidgets('EDIT-012 in the bottom slot the dropdown opens up, the '
      'address as typed nearest the line', (tester) async {
    await pumpAddSiteLine(tester);
    await tester.enterText(field(), 'example.com');
    await tester.pump();
    final row = find.descendant(
        of: find.byType(ListView), matching: find.text('example.com'));
    expect(row, findsOneWidget);
    expect(tester.getBottomLeft(row).dy,
        lessThanOrEqualTo(tester.getTopLeft(field()).dy));
    await settlePreview(tester);
  });
}
