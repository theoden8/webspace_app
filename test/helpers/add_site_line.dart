import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/add_site.dart';

import 'localized.dart';

/// The add-site line at the bottom of a page, as the page's input bar slot
/// shows it; each answer it gives, and each close, in order.
Future<List<Object?>> pumpAddSiteLine(
  WidgetTester tester, {
  List<String> existingUrls = const [],
}) async {
  final answers = <Object?>[];
  await pumpLocalized(
    tester,
    home: Scaffold(
      body: Column(children: [
        const Spacer(),
        AddSiteLine(
          existingUrls: existingUrls,
          suggestionsOpen: OptionsViewOpenDirection.up,
          onDone: answers.add,
          onCancel: () => answers.add(#cancelled),
        ),
      ]),
    ),
  );
  await tester.pumpAndSettle();
  return answers;
}
