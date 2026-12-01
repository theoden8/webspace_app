import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/webspace_page.dart';
import 'package:webspace/screens/app_settings.dart';
import 'package:webspace/services/settings_backup.dart';
import 'package:webspace/services/webview_state_storage.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/fake_file_picker.dart';
import 'helpers/real_app.dart';

/// A settings import keeps every listed site the backup does not carry, and
/// the sweep after it keeps that site's saved navigation state (BACKUP-017).
void main() {
  testWidgets('BACKUP-017: an import keeps the sites it does not carry, and '
      'their navigation state', (tester) async {
    final other = WebViewModel(initUrl: 'https://old.test', name: 'Old');
    final kept = WebViewModel(initUrl: 'https://kept.test', name: 'Kept');
    final state = InMemoryWebViewStateStorage();
    debugWebViewStateStorageOverride = state;
    addTearDown(() => debugWebViewStateStorageOverride = null);
    await state.saveState(other.activeStateKey,
        state: Uint8List.fromList([1]));

    await pumpRealApp(tester, sites: [other, kept]);
    expect(await state.loadState(other.activeStateKey), isNotNull,
        reason: 'the launch sweep keeps a live site\'s state');

    final backup = SettingsBackupService.createBackup(
      webViewModels: [kept],
      webspaces: const [],
      themeMode: 0,
    );
    final bytes = Uint8List.fromList(
        utf8.encode(SettingsBackupService.exportToJson(backup)));
    FakeFilePicker.install(
        file: FakePlatformFile(name: 'backup.json', bytes: bytes));

    await tester.tap(find.byTooltip('App Settings'));
    await settleRealApp(tester);
    tester
        .widget<AppSettingsScreen>(find.byType(AppSettingsScreen))
        .onImportSettings();
    await settleRealApp(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Import'));
    await settleRealApp(tester);
    expect(find.text('Replace current sites?'), findsOneWidget,
        reason: 'the backup carries a listed site, so the restore asks first');
    await tester.tap(find.text('Replace'));
    await settleRealApp(tester);

    expect(debugWebViewModels!.map((m) => m.name), ['Old', 'Kept']);
    expect(await state.loadState(other.activeStateKey), isNotNull);
  });
}
