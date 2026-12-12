import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/platform/app_distribution.dart';
import 'package:webspace/platform/apple_os_floor.dart';
import 'package:webspace/screens/app_extension_entry.dart';
import 'package:webspace/screens/app_extensions.dart';
import 'package:webspace/screens/extension_listing.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/domain_claim.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/web_extension_source_engine.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/settings/web_extension_source.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/amo_search_reply.dart';
import 'helpers/extension_packages.dart';
import 'helpers/extension_sources.dart';
import 'helpers/fake_extension_engine.dart';
import 'helpers/fake_extension_fetch.dart';
import 'helpers/fake_extension_folders.dart';
import 'helpers/localized.dart';

const _searchQuery =
    'https://addons.mozilla.org/api/v5/addons/search/?q=adblock&type=extension'
    '&app=firefox&sort=users&page=1&page_size=20&lang=en-US';
const _amoQuery = 'https://addons.mozilla.org/api/v5/addons/addon/adnauseam/';
const _amoFile =
    'https://addons.mozilla.org/firefox/downloads/file/4398765/adnauseam-3.24.2.xpi';

Uint8List _packageBytes({
  required String version,
  List<String> permissions = const ['storage'],
}) => sampleZip(
  manifest: {
    'name': 'AdNauseam',
    'version': version,
    'permissions': permissions,
  },
);

final _library = WebExtensionLibrary.instance;

void main() {
  late FakeExtensionFetch fetch;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    AppPref.loadAll(await SharedPreferences.getInstance());
    debugHostRunsWebExtensions = true;
    debugExtensionSearchBuilt = true;
    DeveloperModeService.instance.debugSet(on: true);
    fetch = FakeExtensionFetch()
      ..replies[_searchQuery] = amoSearchReply
      ..replies[_amoQuery] = amoAddonReply()
      ..files[_amoFile] = _packageBytes(version: '3.24.2');
    _library.debugReset();
    await _library.initialize(
      folders: FakeExtensionFolders(),
      engine: FakeExtensionEngine(),
      fetch: fetch.call,
      read: (bytes) async => readExtensionPackage(bytes),
    );
  });

  tearDown(() {
    debugHostRunsWebExtensions = null;
    debugHostDistribution = null;
    debugExtensionSearchBuilt = null;
    DeveloperModeService.instance.debugSet(on: false);
  });

  /// AdNauseam added from its listing at [version], as the add flow does.
  Future<void> addAt({required String version}) async {
    fetch.files[_amoFile] = _packageBytes(version: version);
    final release = switch (await _library.latest(
      AmoSource(slug: SourceName('adnauseam')),
    )) {
      SourceGot(value: final ReleaseFound found) => found,
      final other => fail('no release: $other'),
    };
    final package = switch (await _library.download(release.candidates.first)) {
      SourceGot(value: final ExtensionPackage p) => p,
      final other => fail('no package: $other'),
    };
    await _library.add(
      package,
      source: AmoSource(slug: SourceName('adnauseam')),
    );
  }

  group('WEBEXT-019 search and installs without asking, outside the App '
      'Store only', () {
    test('a build made without the direct flavor is an App Store build, and '
        'carries no search', () {
      expect(builtFor, AppDistribution.appStore);
      expect(extensionSearchBuilt, isFalse);
    });

    testWidgets('a build from the App Store offers neither', (tester) async {
      debugHostDistribution = AppDistribution.appStore;
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      expect(find.byType(SearchBar), findsNothing);
      expect(find.text('Add from a link'), findsOneWidget);
      await tester.tap(find.byTooltip('Update settings'));
      await tester.pumpAndSettle();
      expect(find.text('Check for updates daily'), findsOneWidget);
      expect(find.text('Install updates without asking'), findsNothing);
    });

    testWidgets('a build made without the direct flavor carries no bar, '
        'wherever it was installed from', (tester) async {
      debugExtensionSearchBuilt = false;
      debugHostDistribution = AppDistribution.direct;
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      expect(find.byType(SearchBar), findsNothing);
      await tester.tap(find.byTooltip('Update settings'));
      await tester.pumpAndSettle();
      expect(find.text('Install updates without asking'), findsOneWidget);
    });

    testWidgets('outside it, the bar is there with developer mode off', (
      tester,
    ) async {
      debugHostDistribution = AppDistribution.direct;
      DeveloperModeService.instance.debugSet(on: false);
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      expect(find.byType(SearchBar), findsOneWidget);
      await tester.tap(find.byTooltip('Update settings'));
      await tester.pumpAndSettle();
      expect(find.text('Install updates without asking'), findsOneWidget);
    });

    testWidgets('a build from outside it searches from the bar, labels each '
        'result and hides none, and adds the one picked', (tester) async {
      debugHostDistribution = AppDistribution.direct;
      fetch.replies['https://addons.mozilla.org/api/v5/addons/addon/'
          'ublock-origin/'] = amoAddonReply(
        fileUrl: _amoFile,
      );
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(SearchBar),
          matching: find.byType(TextField),
        ),
        'adblock',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        'adblock',
        reason: 'the results screen keeps the query to refine',
      );
      expect(find.text('uBlock Origin'), findsOneWidget);
      expect(find.text("Runs in part · can't block requests"), findsWidgets);
      expect(find.text('Runs'), findsWidgets);
      expect(find.textContaining('Recommended by Mozilla'), findsWidgets);
      expect(find.textContaining('11,346,172 users'), findsOneWidget);

      await tester.tap(find.text('uBlock Origin'));
      await tester.pumpAndSettle();
      expect(
        find.text('Add AdNauseam?'),
        findsNothing,
        reason: 'a result opens its page before anything is added',
      );
      expect(find.textContaining('Not given here:'), findsWidgets);
      await tester.tap(find.text('Add anyway'));
      await tester.pumpAndSettle();
      expect(find.text('Add AdNauseam?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();
      final source = _library.installed.value.single.entry.source;
      expect(source, isA<AmoSource>());
      expect((source! as AmoSource).slug, 'ublock-origin');
    });

    testWidgets('a result\'s page names where it runs among the user\'s '
        'sites, and the hosts no site claims', (tester) async {
      debugHostDistribution = AppDistribution.direct;
      final sponsorBlock = (amoSearchReply['results']! as List<Object?>)
          .cast<Map<String, Object?>>()
          .singleWhere((r) => r['slug'] == 'sponsorblock');
      fetch.replies['https://addons.mozilla.org/api/v5/addons/addon/'
          'sponsorblock/'] = {
        ...sponsorBlock,
        'homepage': {
          'url': {'en-US': 'https://github.com/ajayyy/SponsorBlock/wiki'},
        },
        'description': {
          'en-US': '<p>Skips sponsors.</p><ol><li>Crowdsourced</li></ol>',
        },
        'current_version': {
          ...sponsorBlock['current_version']! as Map<String, Object?>,
          'license': {
            'name': {'en-US': 'GNU Lesser General Public License v3.0 only'},
          },
        },
      };
      tester.view.physicalSize = const Size(1200, 6000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final youTube = WebViewModel(
        initUrl: 'https://www.youtube.com/',
        name: 'YouTube',
      );
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches(sites: [youTube], changed: (_) {}),
          pick: () async => null,
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(SearchBar),
          matching: find.byType(TextField),
        ),
        'adblock',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Runs · on YouTube'), findsOneWidget);

      await tester.tap(
        find.text('SponsorBlock - Skip Sponsorships on YouTube'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Runs fully here'), findsOneWidget);
      expect(find.text('addons.mozilla.org'), findsOneWidget);
      expect(
        find.text('github.com/ajayyy/SponsorBlock'),
        findsWidgets,
        reason: 'its homepage names its repository',
      );
      double top(String text) => tester.getTopLeft(find.text(text).first).dy;
      expect(
        top('Skips sponsors.\n• Crowdsourced'),
        lessThan(top('On your sites')),
        reason: 'what it does comes before where it runs',
      );
      expect(find.text('It can run here'), findsOneWidget);
      expect(find.text('sponsor.ajay.app'), findsOneWidget);
      expect(find.text('www.youtube-nocookie.com'), findsOneWidget);
      expect(find.text('No site of yours claims it'), findsNWidgets(2));
      expect(
        find.text('Licence: GNU Lesser General Public License v3.0 only'),
        findsOneWidget,
      );
      expect(find.text('Source code'), findsOneWidget);
      expect(
        find.text('Homepage'),
        findsNothing,
        reason: 'a homepage in its repository is the source code row',
      );
      expect(_library.installed.value, isEmpty);
    });

    testWidgets('the search opens while a check for updates still reads', (
      tester,
    ) async {
      debugHostDistribution = AppDistribution.direct;
      await tester.runAsync(() => addAt(version: '3.9'));
      final hold = Completer<void>();
      fetch.held[_amoQuery] = hold;
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      await tester.tap(find.byTooltip('Check for updates'));
      await tester.pump();
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(SearchBar),
          matching: find.byType(TextField),
        ),
        'adblock',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.text('uBlock Origin'),
        findsOneWidget,
        reason: 'a check reading its sources does not hold the search back',
      );
      hold.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('only those that run fully, when the user asks for them', (
      tester,
    ) async {
      debugHostDistribution = AppDistribution.direct;
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(SearchBar),
          matching: find.byType(TextField),
        ),
        'adblock',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('uBlock Origin'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, 'Runs fully here'));
      await tester.pumpAndSettle();
      expect(find.text('uBlock Origin'), findsNothing);
      expect(
        find.text('SponsorBlock - Skip Sponsorships on YouTube'),
        findsOneWidget,
      );
    });

    test('with the switch on outside the App Store, an update asking for '
        'nothing new installs at the check', () async {
      debugHostDistribution = AppDistribution.direct;
      await AppPref.webExtensionsAutoUpdate.set(true);
      await addAt(version: '3.9');
      fetch.files[_amoFile] = _packageBytes(version: '3.24.2');
      await _library.checkUpdates(
        now: DateTime.utc(2026, 10, 28),
        because: CheckReason.asked,
      );
      final entry = _library.installed.value.single.entry;
      expect(entry.version, '3.24.2');
      expect(entry.latest, isNull);
    });

    test('one asking for more still waits for the user', () async {
      debugHostDistribution = AppDistribution.direct;
      await AppPref.webExtensionsAutoUpdate.set(true);
      await addAt(version: '3.9');
      fetch.files[_amoFile] = _packageBytes(
        version: '3.24.2',
        permissions: ['storage', 'cookies'],
      );
      await _library.checkUpdates(
        now: DateTime.utc(2026, 10, 28),
        because: CheckReason.asked,
      );
      final entry = _library.installed.value.single.entry;
      expect(entry.version, '3.9');
      expect(entry.latest, '3.24.2');
    });

    test('a build from the App Store installs nothing on its own, whatever '
        'the stored switch says', () async {
      debugHostDistribution = AppDistribution.appStore;
      await AppPref.webExtensionsAutoUpdate.set(true);
      await addAt(version: '3.9');
      fetch.files[_amoFile] = _packageBytes(version: '3.24.2');
      await _library.checkUpdates(
        now: DateTime.utc(2026, 10, 28),
        because: CheckReason.asked,
      );
      final entry = _library.installed.value.single.entry;
      expect(entry.version, '3.9');
      expect(entry.latest, '3.24.2');
    });
  });

  group('WEBEXT-023 a search result already in the library opens it', () {
    testWidgets('it says so, and opens its page rather than its listing', (
      tester,
    ) async {
      debugHostDistribution = AppDistribution.direct;
      tester.view.physicalSize = const Size(1200, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(
        () => _library.add(switch (readExtensionPackage(
          sampleZip(manifest: {'name': 'SponsorBlock'}),
        )) {
          final ExtensionPackage package => package,
          PackageRefused(:final why) => fail('refused: $why'),
        }, source: AmoSource(slug: SourceName('sponsorblock'))),
      );
      await pumpLocalized(
        tester,
        home: AppExtensionsScreen(
          sites: ExtensionSiteSwitches.none,
          pick: () async => null,
        ),
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(SearchBar),
          matching: find.byType(TextField),
        ),
        'adblock',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('In your library'), findsOneWidget);

      await tester.tap(
        find.text('SponsorBlock - Skip Sponsorships on YouTube'),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ExtensionEntryScreen), findsOneWidget);
      expect(find.byType(ExtensionListingScreen), findsNothing);
      expect(_library.installed.value, hasLength(1));
    });
  });
}
