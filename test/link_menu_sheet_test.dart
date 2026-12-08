import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/widgets/link_menu_sheet.dart';
import 'helpers/localized.dart';

/// Opens the sheet from a button and returns a getter for what it popped.
Future<LinkMenuChoice? Function()> _open(
  WidgetTester tester, {
  required List<LinkMenuNewTab> newTabs,
}) async {
  LinkMenuChoice? result;
  await pumpLocalized(tester, home: Builder(
    builder: (context) => TextButton(
      onPressed: () async {
        result = await showLinkMenu(
          context,
          url: 'https://wpewebkit.org/',
          newTabs: newTabs,
        );
      },
      child: const Text('open'),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return () => result;
}

LinkMenuNewTab _row(String title, {bool enabled = true}) =>
    (title: (_) => title, enabled: enabled, note: (_) => null);

void main() {
  for (final (label, choice) in [
    ('Open', LinkMenuAction.open),
    ('Copy', LinkMenuAction.copy),
    ('Share', LinkMenuAction.share),
  ]) {
    testWidgets('$label pops $choice with the new tab row off',
        (tester) async {
      final result =
          await _open(tester, newTabs: [_row('Open in new tab', enabled: false)]);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(result(), choice);
    });
  }

  testWidgets('a site without tabs gets no new tab row (TAB-012)',
      (tester) async {
    await _open(tester, newTabs: const []);
    expect(find.text('Open in new tab'), findsNothing);
    expect(find.text('Share'), findsOneWidget);
  });

  testWidgets('a site with tabs gets the row', (tester) async {
    await _open(tester, newTabs: [_row('Open in new tab')]);
    expect(find.text('Open in new tab'), findsOneWidget);
  });

  testWidgets(
      'a link another site can host offers a row per site, '
      'each popping its own row (LIR-020)', (tester) async {
    final result = await _open(tester, newTabs: [
      _row('Open in new tab as Mail'),
      _row('Open in new tab as Docs'),
    ]);
    expect(find.text('Open in new tab as Mail'), findsOneWidget);
    expect(find.text('Open in new tab as Docs'), findsOneWidget);
    await tester.tap(find.text('Open in new tab as Docs'));
    await tester.pumpAndSettle();
    expect(result(), const LinkMenuNewTabChoice(row: 1));
  });

  testWidgets('a disabled row pops nothing (LIR-020)', (tester) async {
    final result = await _open(
        tester, newTabs: [_row('No site here', enabled: false)]);
    await tester.tap(find.text('No site here'));
    await tester.pumpAndSettle();
    expect(result(), isNull);
  });
}
