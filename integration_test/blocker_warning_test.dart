// Desktop integration test for the unconfigured-blocker warning UI and
// the developer tools' Blocking log, driven on a live desktop runtime
// (Linux GTK under Xvfb in CI; macOS AppKit on the mac job).
//
// Covers:
//   * CB-006 / DNS-005 warn-on-enable: flipping the DNS blocklist or
//     Content Blocker switch with no downloaded data flips the setting,
//     fires the not-configured SnackBar, and renders the persistent
//     amber warning icon next to the tile. The switches live on the
//     per-site Privacy screen (ETP-017), reached from the settings row,
//     so the walk also covers that the row opens it with live values.
//   * Tracking Protection enable warns for each unconfigured forced dep
//     and carries the warning icon itself.
//   * DNS-014: the adblock engine ships and loads inside the desktop app
//     process, and its rules alone, with no DNS list, show the developer
//     tools' Blocking tab, where an engine block is tagged ABP.
//
// Screens are pumped directly (SettingsScreen / DevToolsScreen) rather
// than navigated to through the drawer: the warning surfaces live
// entirely inside these screens, and skipping app boot keeps the test
// independent of seeded-site state. The one hop taken for real is
// settings -> Privacy, since that route carries the values under test.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/dev_tools.dart';
import 'package:webspace/screens/settings.dart';
import 'package:webspace/screens/site_privacy.dart';
import 'package:webspace/services/adblock_engine.dart';
import 'package:webspace/services/block_decision.dart';
import 'package:webspace/services/content_blocker_service.dart';
import 'package:webspace/services/cookie_isolation.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/cookie_secure_storage.dart';
import 'package:webspace/services/dns_block_service.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/settings/web_view_theme.dart';
import 'package:webspace/web_view_model.dart';

SharedJar _sharedJar() => SharedJar(CookieIsolationEngine(
      cookieManager: CookieManager(),
      storage: CookieSecureStorage(),
    ));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // The settings screen reads the app-wide proxy, which refuses a read
    // before its load (LEAK-004).
    await GlobalOutboundProxy.initialize();
  });

  setUp(ContentBlockerService.instance.reset);
  tearDown(ContentBlockerService.instance.reset);

  Future<void> pump(WidgetTester tester, {required Widget home}) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // The harness asserts against English strings; a headless CI
      // container has no LANG, and locale resolution would otherwise
      // fall back to the first supported locale (alphabetical, not en).
      locale: const Locale('en'),
      home: home,
    ));
    await tester.pumpAndSettle();
    // Live-binding diagnosis when a later finder misses: what attached.
    // ignore: avoid_print
    print('[blocker-test] widgets=${tester.allWidgets.length} '
        'scrollables=${find.byType(Scrollable).evaluate().length} '
        'switches=${find.byType(SwitchListTile).evaluate().length} '
        'richTexts=${find.byType(RichText).evaluate().length}');
  }

  /// The blockers follow Tracking Protection, which is off, so they are off
  /// until the umbrella or the site turns one on.
  WebViewModel freshModel() => WebViewModel(
        initUrl: 'https://example.com',
        trackingProtectionEnabled: false,
      );

  /// Walks the settings row into the Privacy screen, where every switch
  /// under test lives. The row sits in the Site section at the foot of
  /// settings, so it has to be scrolled to before it exists to tap.
  Future<void> openPrivacy(WidgetTester tester) async {
    final row = find.widgetWithText(ListTile, 'Privacy');
    final settingsList = find
        .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(row, 200, scrollable: settingsList);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(SitePrivacyScreen), findsOneWidget,
        reason: 'the Privacy row must open the Privacy screen');
  }

Future<Finder> revealTile(WidgetTester tester, {required String title}) async {
  // A ListTile: the blockers' rows follow Tracking Protection through a
  // plain ListTile with a Switch, the umbrella's is a SwitchListTile.
  final tile = find.descendant(
    of: find.byType(SitePrivacyScreen),
    matching: find.widgetWithText(ListTile, title),
  ).first;
  // Scope to the Privacy screen's own ListView: the pushed route leaves
  // the settings ListView in the tree underneath, and a bare
  // find.byType(Scrollable).first can also land on a nested horizontal
  // scrollable and scroll the wrong axis forever.
  final listScrollable = find
      .descendant(
          of: find.byType(SitePrivacyScreen), matching: find.byType(Scrollable))
      .first;
  await tester.scrollUntilVisible(tile, 200, scrollable: listScrollable);
  await tester.pumpAndSettle();
  return tile;
}

  /// Taps the row's title text rather than the tile's centre. Both toggle
  /// the switch (the text has no gesture of its own, so the tap falls
  /// through to the ListTile), but the centre is not always the tile: the
  /// title carries a hint button, and how far along the row it sits depends
  /// on the rendered width of the title.
Future<void> tapTile(WidgetTester tester,
    {required Finder tile, required String title}) async {
  await tester.tap(find.descendant(of: tile, matching: find.text(title)));
  await tester.pump();
}

  bool switchedOn(WidgetTester tester, {required Finder tile}) => tester
      .widget<Switch>(find.descendant(of: tile, matching: find.byType(Switch)))
      .value;

  final warnIcon = find.byIcon(Icons.warning_amber_rounded);
  final warnSnack = find.textContaining('has no data downloaded yet');

  testWidgets('enabling unconfigured Content Blocker warns and flips',
      (tester) async {
    await pump(tester, home: SettingsScreen(
        webViewModel: freshModel(),
        appTheme: WebViewTheme.system,
        letGo: () {},
        applyProxy: (_) async {},
        isolation: _sharedJar()));
    await openPrivacy(tester);
    expect(warnIcon, findsNothing);

    final tile = await revealTile(tester, title: 'Content Blocker');
    expect(find.descendant(of: tile, matching: find.text('Not configured')),
        findsOneWidget);

    await tapTile(tester, tile: tile, title: 'Content Blocker');

    expect(switchedOn(tester, tile: tile), isTrue);
    expect(warnSnack, findsOneWidget);
    expect(find.descendant(of: tile, matching: warnIcon), findsOneWidget);
  });

  testWidgets('enabling unconfigured DNS blocklist warns and flips',
      (tester) async {
    await pump(tester, home: SettingsScreen(
        webViewModel: freshModel(),
        appTheme: WebViewTheme.system,
        letGo: () {},
        applyProxy: (_) async {},
        isolation: _sharedJar()));
    await openPrivacy(tester);

    final tile = await revealTile(tester, title: 'DNS Blocklist');
    await tapTile(tester, tile: tile, title: 'DNS Blocklist');

    expect(switchedOn(tester, tile: tile), isTrue);
    expect(warnSnack, findsOneWidget);
    expect(find.descendant(of: tile, matching: warnIcon), findsOneWidget);
  });

  testWidgets('enabling Tracking Protection warns for both blockers it turns on',
      (tester) async {
    await pump(tester, home: SettingsScreen(
        webViewModel: freshModel(),
        appTheme: WebViewTheme.system,
        letGo: () {},
        applyProxy: (_) async {},
        isolation: _sharedJar()));
    await openPrivacy(tester);

    final tile = await revealTile(tester, title: 'Tracking Protection');
    await tapTile(tester, tile: tile, title: 'Tracking Protection');

    expect(warnSnack, findsOneWidget);
    expect(find.textContaining('DNS Blocklist, Content Blocker'),
        findsOneWidget);
    // ETP tile itself plus both blocker tiles it turns on carry the icon
    // (the blocker tiles may sit below the fold; assert at least the
    // ETP one and the amber subtitle on the DNS tile).
    expect(find.descendant(of: tile, matching: warnIcon), findsOneWidget);

    final dnsTile = await revealTile(tester, title: 'DNS Blocklist');
    expect(find.descendant(of: dnsTile, matching: warnIcon), findsOneWidget);
    expect(
        find.descendant(
            of: dnsTile, matching: find.textContaining('Not configured')),
        findsOneWidget);
  });

  testWidgets('ABP engine ships on desktop; its rules alone show the Blocking tab (DNS-014)',
      (tester) async {
    final svc = ContentBlockerService.instance;
    final engine = AdblockEngine.load('||tracker.com^\n');
    expect(engine, isNotNull,
        reason: 'bundled libwebspace_adblock must load in the app process');
    svc.setRustEngineForTest(engine);

    expect(svc.isBlocked('https://tracker.com/ad.js', requestType: 'script'),
        isTrue);
    expect(svc.isHostBlocked('tracker.com'), isTrue);
    expect(svc.isHostBlocked('example.com'), isFalse);
    expect(DnsBlockService.instance.hasBlocklist, isFalse,
        reason: 'the tab must show for the engine, not for a DNS list');

    final model = freshModel();
    DnsBlockService.instance.recordVerdict(model.siteId,
        query: const HostQuery('tracker.com'),
        verdict: const Blocked(BlockSource.abp));
    addTearDown(() => DnsBlockService.instance.clearStatsForSite(model.siteId));

    await pump(tester,
        home: DevToolsScreen(
            host: WebViewModelDevToolsHost(model), isolation: _sharedJar()));
    await tester.tap(find.text('Blocking'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(FilterChip, 'ABP (1)'), findsOneWidget);
    expect(find.text('ABP'), findsOneWidget,
        reason: 'the engine-blocked row carries its tag');
  });
}
