import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_file_picker.dart';
import 'helpers/add_site_line.dart';

Finder get _import => find.byTooltip('Import File');

void main() {
  testWidgets('IMPORT-001: the import button sits at the end of the address '
      'line', (tester) async {
    await pumpAddSiteLine(tester);
    expect(
      find.descendant(of: find.byType(TextField), matching: _import),
      findsOneWidget,
    );
  });

  testWidgets('IMPORT-002: the picker asks for .html and .htm, and a cancel '
      'leaves the line as it was', (tester) async {
    final picker = FakeFilePicker.install();
    final popped = await pumpAddSiteLine(tester);
    await tester.tap(_import);
    await tester.pumpAndSettle();
    expect(picker.asked, hasLength(1));
    expect(picker.asked.single.type, FileType.custom);
    expect(picker.asked.single.extensions, ['html', 'htm']);
    expect(find.byType(SnackBar), findsNothing);
    expect(popped, isEmpty);
  });

  testWidgets('IMPORT-002: a picked file returns as a site named for it',
      (tester) async {
    final html = utf8.encode('<p>hello</p>');
    FakeFilePicker.install(
        file: FakePlatformFile(name: 'my-page.html', bytes: html));
    final popped = await pumpAddSiteLine(tester);
    await tester.tap(_import);
    await tester.pumpAndSettle();
    expect(popped, [
      {'url': 'file:///my-page.html', 'name': 'my-page', 'htmlContent': '<p>hello</p>'},
    ]);
  });
}
