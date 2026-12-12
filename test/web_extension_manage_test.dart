import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/platform/apple_os_floor.dart';
import 'package:webspace/screens/app_extensions.dart';
import 'package:webspace/screens/extension_add_sheet.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/web_extension_source.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/extension_packages.dart';
import 'helpers/fake_extension_engine.dart';
import 'helpers/fake_extension_folders.dart';
import 'helpers/localized.dart';

final _library = WebExtensionLibrary.instance;

Uint8List _package({
  List<String> permissions = const ['storage'],
  List<String> hosts = const ['*://*.youtube.com/*'],
}) => sampleZip(
  manifest: {
    'name': 'Sample',
    'permissions': permissions,
    'host_permissions': hosts,
  },
);

ExtensionPackage _read(Uint8List bytes) =>
    switch (readExtensionPackage(bytes)) {
      final ExtensionPackage package => package,
      PackageRefused(:final why) => fail('refused: $why'),
    };

void main() {
  late FakeExtensionEngine engine;
  late WebViewModel mail;
  late WebViewModel video;
  late List<WebViewModel> changed;
  late ExtensionSiteSwitches sites;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppPref.loadAll(await SharedPreferences.getInstance());
    debugHostRunsWebExtensions = true;
    engine = FakeExtensionEngine();
    _library.debugReset();
    await _library.initialize(
      folders: FakeExtensionFolders(),
      engine: engine,
      read: (bytes) async => readExtensionPackage(bytes),
    );
    mail = WebViewModel(initUrl: 'https://mail.example.com/', name: 'Mail');
    video = WebViewModel(initUrl: 'https://www.youtube.com/', name: 'YouTube');
    changed = [];
    sites = ExtensionSiteSwitches(sites: [mail, video], changed: changed.add);
  });

  tearDown(() {
    debugHostRunsWebExtensions = null;
  });

  Future<void> pumpLibrary(WidgetTester tester, {Uint8List? picked}) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpLocalized(
      tester,
      home: AppExtensionsScreen(sites: sites, pick: () async => picked),
    );
  }

  Finder switchOf(String row) => find.descendant(
    of: find.widgetWithText(ListTile, row),
    matching: find.byType(Switch),
  );

  bool ticked(WidgetTester tester, {required String site}) => tester
      .widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, site))
      .value!;

  group('WEBEXT-023 adding an extension asks which sites it runs on', () {
    testWidgets('the sites it asks to reach are ticked, and it is switched '
        'on there alone', (tester) async {
      await pumpLibrary(tester, picked: _package());
      await tester.tap(find.text('Import from a file'));
      await tester.pumpAndSettle();
      expect(find.text('Add Sample?'), findsOneWidget);
      expect(ticked(tester, site: 'YouTube'), isTrue);
      expect(ticked(tester, site: 'Mail'), isFalse);
      expect(_library.installed.value, isEmpty, reason: 'nothing added yet');

      await tester.tap(find.widgetWithText(FilledButton, 'Add for 1 site'));
      await tester.pumpAndSettle();
      final entry = _library.installed.value.single.entry;
      expect(video.webExtensionChoices, {entry.id: true});
      expect(mail.webExtensionChoices, isEmpty);
      expect(entry.everySite, isFalse);
      expect(changed, [video]);
      expect(find.text('On YouTube'), findsOneWidget);
    });

    testWidgets('every site, ticked, is its choice for every site and no '
        'site\'s own', (tester) async {
      await pumpLibrary(tester, picked: _package());
      await tester.tap(find.text('Import from a file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Every site, and sites added later'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      final entry = _library.installed.value.single.entry;
      expect(entry.everySite, isTrue);
      expect(video.webExtensionChoices, isEmpty);
      expect(mail.webExtensionChoices, isEmpty);
      expect(changed, isEmpty);
    });

    testWidgets('cancelled, nothing is added and no site changes', (
      tester,
    ) async {
      await pumpLibrary(tester, picked: _package());
      await tester.tap(find.text('Import from a file'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(_library.installed.value, isEmpty);
      expect(changed, isEmpty);
    });

    testWidgets('uBlock Origin, which runs in part, offers uBlock Origin '
        'Lite in its place', (tester) async {
      AddChoice? chose;
      await pumpLocalized(
        tester,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => chose = await showExtensionAddSheet(
              context,
              package: _read(
                _package(permissions: ['storage', 'webRequestBlocking']),
              ),
              source: AmoSource(slug: SourceName('ublock-origin')),
              sites: sites,
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('Runs in part'), findsOneWidget);
      expect(
        find.text('Block or change requests as they happen'),
        findsOneWidget,
      );
      expect(find.text('uBlock Origin Lite runs fully here'), findsOneWidget);
      await tester.tap(find.text('See it'));
      await tester.pumpAndSettle();
      expect(
        chose,
        isA<AddInstead>().having(
          (c) => c.source.slug,
          'slug',
          'ublock-origin-lite',
        ),
      );
    });
  });

  group('WEBEXT-023 an extension\'s page says what it can do and where it '
      'runs', () {
    Future<void> openPage(WidgetTester tester) async {
      await pumpLibrary(tester);
      await tester.tap(find.text('Sample'));
      await tester.pumpAndSettle();
    }

    testWidgets('what it may do, in plain words, and where WebKit refuses', (
      tester,
    ) async {
      await _library.add(
        _read(
          _package(
            permissions: [
              'storage',
              'webRequest',
              'webRequestBlocking',
              'nativeMessaging',
            ],
          ),
        ),
      );
      await openPage(tester);
      expect(find.text('Keep its settings and data'), findsOneWidget);
      expect(find.text('See requests and page loads'), findsOneWidget);
      expect(
        find.text('Block or change requests as they happen'),
        findsOneWidget,
      );
      expect(
        find.text(
          'WebKit never gives an extension this. The site\'s content '
          'blocker can block requests instead.',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          'Not given here: nativeMessaging. What needs them will not work.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('it is switched on for a site from its page, asking first', (
      tester,
    ) async {
      final entry = await _library.add(_read(_package()));
      await openPage(tester);
      await tester.tap(switchOf('Mail'));
      await tester.pumpAndSettle();
      expect(find.text('Run Sample on this site?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(mail.webExtensionChoices, isEmpty);
      expect(changed, isEmpty);

      await tester.tap(switchOf('Mail'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Switch on'));
      await tester.pumpAndSettle();
      expect(mail.webExtensionChoices, {entry.id: true});
      expect(changed, [mail]);
      expect(tester.widget<Switch>(switchOf('Mail')).value, isTrue);

      await tester.tap(switchOf('Mail'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(mail.webExtensionChoices, {entry.id: false});
      expect(changed, [mail, mail]);
    });

    testWidgets('a note WebKit makes that is harmless is said plainly and '
        'not counted, its own words behind a button', (tester) async {
      const shortcuts =
          'Empty or invalid command in the `commands` manifest entry.';
      const other = 'Unsupported manifest entry: sidebar_action';
      engine.anyFolder = (
        problems: const [shortcuts, other],
        hasOptionsPage: false,
        hasAction: false,
        loadsHere: true,
      );
      await _library.add(_read(_package()));
      await pumpLibrary(tester);
      expect(find.text('Version 1.0 · 1 problem reported'), findsOneWidget);
      await tester.tap(find.text('Sample'));
      await tester.pumpAndSettle();
      expect(
        find.text('Some of its keyboard shortcuts were left out'),
        findsOneWidget,
      );
      expect(find.text('Harmless'), findsOneWidget);
      expect(find.text(shortcuts), findsNothing);
      expect(find.text(other), findsOneWidget);
      await tester.tap(find.text('Show WebKit\'s message'));
      await tester.pumpAndSettle();
      expect(find.text(shortcuts), findsOneWidget);
    });
  });
}
