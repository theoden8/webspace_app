import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/platform/apple_os_floor.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/screens/site_privacy.dart';
import 'package:webspace/services/block_decision.dart';
import 'package:webspace/services/dns_block_service.dart';
import 'package:webspace/services/localcdn_service.dart';
import 'package:webspace/services/screen_capture_guard.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/scoped.dart';
import 'package:webspace/widgets/dirty_guard.dart' show ValueSet;
import 'package:webspace/widgets/level_slider.dart';
import 'package:webspace/widgets/stat_chip.dart';
import 'package:webspace/settings/filter_list_id.dart';

import 'helpers/localized.dart';

SitePrivacyValues _values({
  bool archived = false,
  bool trackingProtection = false,
  Scoped<bool> clearUrls = const FollowApp(),
  Scoped<bool> dnsBlock = const FollowApp(),
  int? dnsBlockLevel,
  Scoped<bool> contentBlock = const FollowApp(),
  bool localCdn = false,
  bool thirdPartyCookies = false,
  Scoped<bool> httpsUpgrade = const FollowApp(),
  Scoped<bool> lockdownMode = const FollowApp(),
  bool letterbox = false,
  bool incognito = false,
  bool blockScreenshots = false,
  bool javascript = true,
}) =>
    SitePrivacyValues(
      archived: archived,
      choices: (
        trackingProtectionEnabled: trackingProtection,
        clearUrls: clearUrls,
        dnsBlock: dnsBlock,
        dnsBlockLevel: Scoped.fromStored(dnsBlockLevel),
        contentBlock: contentBlock,
        disabledFilterLists: ValueSet(const <FilterListId>{}),
        localCdnEnabled: localCdn,
        thirdPartyCookiesEnabled: thirdPartyCookies,
        httpsUpgrade: httpsUpgrade,
        lockdownMode: lockdownMode,
        letterboxEnabled: letterbox,
        incognito: incognito,
        blockScreenshots: blockScreenshots,
        javascriptEnabled: javascript,
      ),
    );

/// [v] with one choice changed, as the screen reports an edit.
SitePrivacyValues _edited(
  SitePrivacyValues v, {
  required PrivacyChoices Function(PrivacyChoices) edit,
}) =>
    v.withChoices(edit(v.choices));

Future<void> _pump(
  WidgetTester tester, {
  required SitePrivacyValues values,
  ValueChanged<SitePrivacyValues>? onChanged,
}) async {
  // Tall surface so every row is laid out: the screen is one list and the
  // assertions below compare rows that sit at opposite ends of it.
  tester.view.physicalSize = const Size(1000, 3000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(localizedApp(SitePrivacyScreen(
      host: 'example.com',
      siteId: SiteId('site-1'),
      values: values,
      onChanged: onChanged ?? (_) {},
    )));
  await tester.pumpAndSettle();
}

SwitchListTile _switchTitled(WidgetTester tester, {required String title}) {
  final tile = find.ancestor(
    of: find.text(title),
    matching: find.byType(SwitchListTile),
  );
  expect(tile, findsOneWidget, reason: 'no switch titled "$title"');
  return tester.widget<SwitchListTile>(tile);
}

/// The switch of a row that follows Tracking Protection until the site makes
/// its own choice (a `ScopedToggle`), and how dimmed it is.
({Switch toggle, double opacity}) _scopedTitled(WidgetTester tester,
    {required String title}) {
  final toggle = find.descendant(
    of: find.ancestor(of: find.text(title), matching: find.byType(ListTile)),
    matching: find.byType(Switch),
  );
  expect(toggle, findsOneWidget, reason: 'no scoped switch titled "$title"');
  return (
    toggle: tester.widget<Switch>(toggle),
    opacity: tester
        .widget<Opacity>(
            find.ancestor(of: toggle, matching: find.byType(Opacity)).first)
        .opacity,
  );
}

const _listBlockers = ['ClearURLs', 'DNS Blocklist', 'Content Blocker'];

void main() {
  group('SitePrivacyValues', () {
    test('the umbrella turns the list blockers on until the site chooses '
        '(ETP-002)', () {
      final following = _values(trackingProtection: true);
      expect(following.effectiveClearUrl, isTrue);
      expect(following.effectiveDnsBlock, isTrue);
      expect(following.effectiveContentBlock, isTrue);
      final off = _edited(following,
          edit: (c) => c.copyWith(trackingProtectionEnabled: false));
      expect(off.effectiveClearUrl, isFalse);
      expect(off.effectiveDnsBlock, isFalse);
      expect(off.effectiveContentBlock, isFalse);

      final left = _values(
        trackingProtection: true,
        clearUrls: const Own(false),
        dnsBlock: const Own(false),
        contentBlock: const Own(false),
      );
      expect(left.effectiveClearUrl, isFalse,
          reason: 'the site may leave one under the umbrella');
      expect(left.effectiveDnsBlock, isFalse);
      expect(left.effectiveContentBlock, isFalse);
      final kept = _values(dnsBlock: const Own(true));
      expect(kept.effectiveDnsBlock, isTrue,
          reason: 'a kept value no longer follows the umbrella');
    });

    test('the umbrella still holds LocalCDN on (ETP-002)', () {
      expect(_values(trackingProtection: true).effectiveLocalCdn, isTrue);
      expect(_values().effectiveLocalCdn, isFalse);
    });

    test('the umbrella forces third-party cookies off (ETP-024)', () {
      final stored = _values(thirdPartyCookies: true);
      expect(stored.effectiveThirdPartyCookies, isTrue);
      expect(
        _edited(stored, edit: (c) => c.copyWith(trackingProtectionEnabled: true))
            .effectiveThirdPartyCookies,
        isFalse,
      );
      // The stored value survives, so turning the umbrella back off restores
      // the user's own choice rather than silently resetting it.
      expect(
        _edited(
          _edited(stored, edit: (c) => c.copyWith(trackingProtectionEnabled: true)),
          edit: (c) => c.copyWith(trackingProtectionEnabled: false),
        ).effectiveThirdPartyCookies,
        isTrue,
      );
    });
  });

  group('Lockdown Mode follows Tracking Protection (ETP-032)', () {
    tearDown(() => debugHostHasLockdownMode = null);

    Finder tile() => find.ancestor(
        of: find.text('Lockdown Mode'), matching: find.byType(ListTile));
    Finder toggle() =>
        find.descendant(of: tile(), matching: find.byType(Switch));
    double opacity(WidgetTester tester) => tester.widget<Opacity>(
        find.ancestor(of: toggle(), matching: find.byType(Opacity)).first)
        .opacity;

    test('a following site runs it exactly when the umbrella is on', () {
      final following = _values();
      expect(following.effectiveLockdownMode, isFalse);
      expect(
          _edited(following, edit: (c) => c.copyWith(trackingProtectionEnabled: true))
              .effectiveLockdownMode,
          isTrue);
      final own = _values(trackingProtection: true, lockdownMode: const Own(false));
      expect(own.effectiveLockdownMode, isFalse,
          reason: 'the site may leave it under the umbrella');
    });

    testWidgets('absent where WebKit has no per-site Lockdown Mode',
        (tester) async {
      debugHostHasLockdownMode = false;
      await _pump(tester, values: _values(lockdownMode: const Own(true)));
      expect(find.text('Lockdown Mode'), findsNothing);
      expect(find.text('Security'), findsOneWidget,
          reason: 'the JavaScript switch keeps the group');
    });

    testWidgets('under the umbrella it shows on, dimmed and not locked',
        (tester) async {
      debugHostHasLockdownMode = true;
      await _pump(tester, values: _values(trackingProtection: true));
      expect(tester.widget<Switch>(toggle()).value, isTrue);
      expect(tester.widget<Switch>(toggle()).onChanged, isNotNull);
      expect(opacity(tester), lessThan(1));
      expect(find.descendant(of: tile(),
          matching: find.text('Follows Tracking Protection')), findsOneWidget);
    });

    testWidgets('a tap leaves it for the site, a long press keeps what it shows',
        (tester) async {
      debugHostHasLockdownMode = true;
      SitePrivacyValues? seen;
      await _pump(tester,
          values: _values(trackingProtection: true),
          onChanged: (v) => seen = v);
      await tester.tap(toggle());
      await tester.pumpAndSettle();
      expect(seen!.choices.lockdownMode, const Own(false));
      expect(seen!.effectiveLockdownMode, isFalse);
      expect(opacity(tester), 1);
      await tester.longPress(toggle());
      await tester.pumpAndSettle();
      expect(seen!.choices.lockdownMode, const FollowApp<bool>());
      expect(tester.widget<Switch>(toggle()).value, isTrue);
      await tester.longPress(toggle());
      await tester.pumpAndSettle();
      expect(seen!.choices.lockdownMode, const Own(true));
      expect(
          _edited(seen!, edit: (c) => c.copyWith(trackingProtectionEnabled: false))
              .effectiveLockdownMode,
          isTrue,
          reason: 'a kept value no longer follows the umbrella');
    });
  });

  group('Block screenshots (SCREENBLOCK-003)', () {
    tearDown(() {
      ScreenCaptureGuard.debugSupportedOverride = null;
      AppPref.blockScreenshots.debugValue = false;
    });

    testWidgets('absent where the platform cannot block capture (SCREENBLOCK-001)',
        (tester) async {
      ScreenCaptureGuard.debugSupportedOverride = false;
      await _pump(tester, values: _values(blockScreenshots: true));
      expect(find.text('Block screenshots'), findsNothing);
    });

    testWidgets('switching it on reports the site value', (tester) async {
      ScreenCaptureGuard.debugSupportedOverride = true;
      SitePrivacyValues? reported;
      await _pump(tester,
          values: _values(), onChanged: (v) => reported = v);
      final tile = _switchTitled(tester, title: 'Block screenshots');
      expect(tile.value, isFalse);
      tile.onChanged!(true);
      expect(reported?.choices.blockScreenshots, isTrue);
    });

    testWidgets('locked on while the app-wide switch covers every site',
        (tester) async {
      ScreenCaptureGuard.debugSupportedOverride = true;
      AppPref.blockScreenshots.debugValue = true;
      await _pump(tester, values: _values());
      final tile = _switchTitled(tester, title: 'Block screenshots');
      expect(tile.value, isTrue);
      expect(tile.onChanged, isNull);
      expect(find.text('On for the whole app in App Settings'), findsOneWidget);
    });
  });

  group('JavaScript sits under Security (ETP-017)', () {
    tearDown(() => debugHostHasLockdownMode = null);

    double top(WidgetTester tester, {required String of}) =>
        tester.getTopLeft(find.text(of)).dy;

    testWidgets('below the group heading, above Lockdown Mode',
        (tester) async {
      debugHostHasLockdownMode = true;
      await _pump(tester, values: _values());
      expect(top(tester, of: 'Security'),
          lessThan(top(tester, of: 'JavaScript Enabled')));
      expect(top(tester, of: 'JavaScript Enabled'),
          lessThan(top(tester, of: 'Lockdown Mode')));
    });

    testWidgets('neither the umbrella nor an archive decides it',
        (tester) async {
      await _pump(tester,
          values: _values(trackingProtection: true, archived: true));
      final tile = _switchTitled(tester, title: 'JavaScript Enabled');
      expect(tile.value, isTrue);
      expect(tile.onChanged, isNotNull);
    });

    testWidgets('switching it off reports the whole value back',
        (tester) async {
      SitePrivacyValues? seen;
      await _pump(tester,
          values: _values(incognito: true), onChanged: (v) => seen = v);
      _switchTitled(tester, title: 'JavaScript Enabled').onChanged!(false);
      expect(seen!.choices.javascriptEnabled, isFalse);
      expect(seen!.choices.incognito, isTrue);
    });
  });

  testWidgets('third-party cookies read as forced off under the umbrella',
      (tester) async {
    await _pump(
      tester,
      values: _values(trackingProtection: true, thirdPartyCookies: true),
    );
    final tile = _switchTitled(tester, title: 'Third-party cookies');
    expect(tile.value, isFalse);
    expect(tile.onChanged, isNull);
    expect(find.text('Forced off by Tracking Protection'), findsOneWidget);
  });

  testWidgets('the list blockers show on, dimmed and not locked under the '
      'umbrella (ETP-017)', (tester) async {
    await _pump(tester, values: _values(trackingProtection: true));
    for (final title in _listBlockers) {
      final row = _scopedTitled(tester, title: title);
      expect(row.toggle.value, isTrue, reason: title);
      expect(row.toggle.onChanged, isNotNull, reason: title);
      expect(row.opacity, lessThan(1), reason: '$title follows the umbrella');
    }
  });

  testWidgets('a tap leaves a blocker for the site under the umbrella '
      '(ETP-002)', (tester) async {
    DnsBlockService.instance
        .loadLevelsFromStrings({2: 'normal.example'}, globalLevel: 2);
    addTearDown(DnsBlockService.instance.resetForTest);
    SitePrivacyValues? seen;
    await _pump(tester,
        values: _values(trackingProtection: true),
        onChanged: (v) => seen = v);
    expect(find.text('Blocklist level'), findsOneWidget);
    await tester.tap(find.text('DNS Blocklist'));
    await tester.pumpAndSettle();
    expect(seen!.choices.dnsBlock, const Own(false));
    expect(seen!.choices.trackingProtectionEnabled, isTrue);
    expect(seen!.effectiveDnsBlock, isFalse);
    final row = _scopedTitled(tester, title: 'DNS Blocklist');
    expect(row.toggle.value, isFalse);
    expect(row.opacity, 1, reason: 'the site chose');
    expect(find.text('Blocklist level'), findsNothing,
        reason: 'no level while the blocklist is off');
    expect(seen!.effectiveClearUrl, isTrue,
        reason: 'the other blockers stay with the umbrella');
  });

  testWidgets('every subordinate is interactive with the umbrella off',
      (tester) async {
    await _pump(tester, values: _values());
    for (final title in _listBlockers) {
      final row = _scopedTitled(tester, title: title);
      expect(row.toggle.value, isFalse, reason: title);
      expect(row.toggle.onChanged, isNotNull, reason: title);
    }
    expect(_switchTitled(tester, title: 'Third-party cookies').onChanged,
        isNotNull);
  });

  testWidgets('letterbox needs the umbrella; incognito does not',
      (tester) async {
    // Incognito destroys the user's own session on every restart, so unlike
    // the blockers it leads the screen without being forced.
    await _pump(tester, values: _values(incognito: true));
    expect(_switchTitled(tester, title: 'Letterbox window').onChanged, isNull);
    expect(find.text('Requires Tracking Protection'), findsOneWidget);

    final incognito = _switchTitled(tester, title: 'Incognito mode');
    expect(incognito.value, isTrue);
    expect(incognito.onChanged, isNotNull);
  });

  testWidgets('the umbrella states its forcing once, not on every row',
      (tester) async {
    // Greyed-on switches each captioned "Forced on by Tracking Protection"
    // buried the one thing those subtitles carry, which is whether the
    // blocker has data. Taking third-party cookies away is the
    // counterintuitive direction, so that row keeps its note.
    await _pump(
      tester,
      values: _values(trackingProtection: true, thirdPartyCookies: true),
    );
    expect(find.textContaining('Forced on by'), findsNothing);
    expect(find.text('Forced off by Tracking Protection'), findsOneWidget);
    expect(find.text('Strip tracking parameters from URLs'), findsOneWidget);
  });

  group('LCDN-008: the LocalCDN row', () {
    setUp(() {
      LocalCdnService.debugOffered = true;
      LocalCdnService.instance.seedIndexForTest({
        'jquery@3.7.1/jquery.min.js': '/cache/a',
        'bootstrap@5.3.3/bootstrap.min.css': '/cache/b',
        'gsap@3.12.5/gsap.min.js': '/cache/c',
      });
    });
    tearDown(() {
      LocalCdnService.debugOffered = null;
      LocalCdnService.instance.seedIndexForTest(const {});
    });

    testWidgets('names the cached resources and is the site\'s to switch',
        (tester) async {
      SitePrivacyValues? reported;
      await _pump(tester,
          values: _values(), onChanged: (v) => reported = v);
      expect(find.text('3 cached resources'), findsOneWidget);
      final row = _switchTitled(tester, title: 'LocalCDN');
      expect(row.value, isFalse);
      row.onChanged!(true);
      await tester.pump();
      expect(reported!.choices.localCdnEnabled, isTrue);
    });

    testWidgets('locked on under Tracking Protection, still counting',
        (tester) async {
      await _pump(tester, values: _values(trackingProtection: true));
      final row = _switchTitled(tester, title: 'LocalCDN');
      expect(row.value, isTrue);
      expect(row.onChanged, isNull);
      expect(find.text('3 cached resources'), findsOneWidget);
    });

    testWidgets('locked off with no cache, saying where to get one',
        (tester) async {
      LocalCdnService.instance.seedIndexForTest(const {});
      await _pump(tester, values: _values(trackingProtection: true));
      final row = _switchTitled(tester, title: 'LocalCDN');
      expect(row.value, isFalse);
      expect(row.onChanged, isNull);
      expect(find.text('Download the cache in app settings first'),
          findsOneWidget);
    });

    testWidgets('absent where the host serves no LocalCDN', (tester) async {
      LocalCdnService.debugOffered = false;
      await _pump(tester, values: _values());
      expect(find.text('LocalCDN'), findsNothing);
    });
  });

  group('DNS-015: the site\'s DNS counters below the blocklist', () {
    setUp(() {
      DnsBlockService.instance.loadLevelsFromStrings(
        {2: 'normal.example'},
        globalLevel: 2,
      );
    });
    tearDown(DnsBlockService.instance.resetForTest);

    String chip(WidgetTester tester, {required String label}) {
      final value = find.descendant(
        of: find.ancestor(
          of: find.text(label),
          matching: find.byType(StatChip),
        ),
        matching: find.byType(Text),
      );
      return tester
          .widgetList<Text>(value)
          .map((t) => t.data)
          .firstWhere((d) => d != label)!;
    }

    testWidgets('total, allowed, blocked and the block rate once a request '
        'was recorded', (tester) async {
      final stats = DnsBlockService.instance.statsForSite(SiteId('site-1'));
      stats.record('ok.example', verdict: const Allowed(), count: 3);
      stats.record('ads.example',
          verdict: const Blocked(BlockSource.dns));
      await _pump(tester, values: _values(dnsBlock: const Own(true)));
      expect(find.byType(DnsStatChips), findsOneWidget);
      expect(chip(tester, label: 'Total'), '4');
      expect(chip(tester, label: 'Allowed'), '3');
      expect(chip(tester, label: 'Blocked'), '1');
      expect(chip(tester, label: 'Block %'), '25.0%');
    });

    testWidgets('no row while nothing was recorded for the site',
        (tester) async {
      DnsBlockService.instance
          .statsForSite(SiteId('another-site'))
          .record('ok.example', verdict: const Allowed());
      await _pump(tester, values: _values(dnsBlock: const Own(true)));
      expect(find.byType(DnsStatChips), findsNothing);
      expect(find.byType(StatChip), findsNothing);
    });
  });

  group('the per-site level uses the same slider as App Settings', () {
    // The level row only renders with a blocklist in memory, and the slider's
    // stops are the levels the app knows about, so the service has to be
    // seeded rather than stubbed at the call site.
    setUp(() {
      DnsBlockService.instance.loadLevelsFromStrings(
        {2: 'normal.example', 3: 'pro.example'},
        globalLevel: 3,
      );
    });
    tearDown(DnsBlockService.instance.resetForTest);

    LevelSlider slider(WidgetTester tester) {
      final found = find.byType(LevelSlider);
      expect(found, findsOneWidget);
      return tester.widget<LevelSlider>(found);
    }

    testWidgets('the leftmost stop is the app-wide setting', (tester) async {
      await _pump(tester, values: _values(dnsBlock: const Own(true)));
      final s = slider(tester);
      expect(s.value, 0);
      expect(s.labels, ['App', 'Light', 'Normal', 'Pro', 'Pro++', 'Ultimate']);
      expect(find.text('Same as app settings (Pro)'), findsOneWidget);
    });

    testWidgets('a site level puts the thumb on that level', (tester) async {
      await _pump(tester,
          values: _values(dnsBlock: const Own(true), dnsBlockLevel: 2));
      expect(slider(tester).value, 2);
    });

    testWidgets('moving the thumb reports the level, stop 0 reports null',
        (tester) async {
      SitePrivacyValues? seen;
      await _pump(
        tester,
        values: _values(dnsBlock: const Own(true), dnsBlockLevel: 2),
        onChanged: (v) => seen = v,
      );
      slider(tester).onChanged!(3);
      expect(seen!.choices.dnsBlockLevel, const Own(3));
      await tester.pumpAndSettle();
      slider(tester).onChanged!(0);
      expect(seen!.choices.dnsBlockLevel, const FollowApp<int>());
      expect(seen!.choices.dnsBlockLevel.stored, isNull);
    });
  });

  group('HTTPS upgrade follows App Settings until overridden (HTTPS-005)', () {
    tearDown(() => AppPref.httpsUpgradeEnabled.debugValue = true);

    Finder tile() => find.ancestor(
        of: find.text('HTTPS upgrade'), matching: find.byType(ListTile));
    Finder toggle() =>
        find.descendant(of: tile(), matching: find.byType(Switch));
    bool shown(WidgetTester tester) => tester.widget<Switch>(toggle()).value;
    double opacity(WidgetTester tester) => tester.widget<Opacity>(
        find.ancestor(of: toggle(), matching: find.byType(Opacity)).first)
        .opacity;

    testWidgets('a site follows the app dimmed until it makes its own choice',
        (tester) async {
      SitePrivacyValues? seen;
      await _pump(tester, values: _values(), onChanged: (v) => seen = v);
      expect(shown(tester), isTrue, reason: 'the app default is on');
      expect(opacity(tester), lessThan(1));
      expect(find.descendant(of: tile(), matching: find.text('App default')),
          findsOneWidget);

      await tester.tap(toggle());
      await tester.pumpAndSettle();
      expect(seen!.choices.httpsUpgrade, const Own(false));
      expect(shown(tester), isFalse);
      expect(opacity(tester), 1);

      await tester.longPress(toggle());
      await tester.pumpAndSettle();
      expect(seen!.choices.httpsUpgrade, const FollowApp<bool>());
      expect(seen!.choices.httpsUpgrade.stored, isNull, reason: 'stored as null');
      AppPref.httpsUpgradeEnabled.debugValue = false;
      await tester.pumpAndSettle();
      expect(shown(tester), isFalse, reason: "a following site shows the app's");
    });

    testWidgets('Tracking Protection shows it forced on and locks it',
        (tester) async {
      await _pump(tester,
          values: _values(
              trackingProtection: true, httpsUpgrade: const Own(false)));
      expect(shown(tester), isTrue);
      expect(opacity(tester), 1, reason: 'the value is forced, not followed');
      expect(tester.widget<Switch>(toggle()).onChanged, isNull);
      expect(tester.widget<ListTile>(tile()).enabled, isFalse);
    });
  });

  testWidgets('an archived site shows the posture the archive holds it to',
      (tester) async {
    await _pump(tester, values: _values(archived: true));
    final incognito = _switchTitled(tester, title: 'Incognito mode');
    expect(incognito.value, isTrue, reason: 'ARCH-006: always incognito');
    expect(incognito.onChanged, isNull);
    expect(find.text('Fixed for sites in an archive'), findsOneWidget);
  });

  testWidgets('toggling a row reports the whole value back', (tester) async {
    SitePrivacyValues? seen;
    await _pump(
      tester,
      values: _values(incognito: true, clearUrls: const Own(true)),
      onChanged: (v) => seen = v,
    );
    await tester.tap(find.text('ClearURLs'));
    await tester.pumpAndSettle();
    expect(seen, isNotNull);
    expect(seen!.choices.clearUrls, const Own(false));
    // Unrelated fields ride along untouched: the caller applies one value.
    expect(seen!.choices.incognito, isTrue);
  });
}
