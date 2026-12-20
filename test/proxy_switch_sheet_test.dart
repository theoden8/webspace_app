import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/proxy_health_service.dart';
import 'package:webspace/services/proxy_library.dart';
import 'package:webspace/services/proxy_test_service.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/proxy_ids.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/widgets/proxy_choice_dropdown.dart';
import 'package:webspace/widgets/proxy_switch_sheet.dart';
import 'package:webspace/widgets/site_info_sheet.dart';

import 'helpers/localized.dart';

/// The site info sheet's switch of a site's route (PROXY-035).
void main() {
  final library = ProxyLibraryData(proxies: [
    SavedProxy(
      id: SavedProxyId('work'),
      name: 'Work VPN',
      settings: UserProxySettings(type: ProxyType.SOCKS5, address: 'us.gw:1080'),
    ),
    SavedProxy(
      id: SavedProxyId('home'),
      name: 'Home router',
      settings: UserProxySettings(type: ProxyType.HTTPS, address: '203.0.113.7:8443'),
    ),
  ]);
  late ProxyHealthService previous;

  setUp(() {
    previous = ProxyHealthService.instance;
    ProxyHealthService.instance = ProxyHealthService(
      probe: (s) async => const ProxyTestResult(ProxyTestOutcome.reachable),
    );
    ProxyLibrary.setInMemory(library);
    GlobalOutboundProxy.resetForTest();
  });

  tearDown(() {
    ProxyHealthService.instance = previous;
    ProxyLibrary.resetForTest();
  });

  List<(ProxyType, String?, bool)> shape(List<ProxySwitchOption> options) => [
        for (final o in options)
          (o.choice.type, o.choice.savedProxyId?.toString(), o.selected),
      ];

  group('the routes offered (PROXY-035)', () {
    test('a typed site sees the app-wide proxy, the library, and its own',
        () {
      final options = proxySwitchOptions(
        configured: UserProxySettings(type: ProxyType.SOCKS5, address: '10.0.0.1:1080'),
        library: library,
        torAvailable: false,
      );
      expect(shape(options), [
        (ProxyType.DEFAULT, null, false),
        (ProxyType.SAVED, 'work', false),
        (ProxyType.SAVED, 'home', false),
        (ProxyType.SOCKS5, null, true),
      ]);
    });

    test('Tor is offered where it runs, and kept where the site is on it', () {
      final offered = proxySwitchOptions(
        configured: UserProxySettings(type: ProxyType.DEFAULT),
        library: ProxyLibraryData(),
        torAvailable: true,
      );
      expect(shape(offered), [
        (ProxyType.DEFAULT, null, true),
        (ProxyType.TOR, null, false),
      ]);
      final kept = proxySwitchOptions(
        configured: UserProxySettings(type: ProxyType.TOR),
        library: ProxyLibraryData(),
        torAvailable: false,
      );
      expect(shape(kept).last, (ProxyType.TOR, null, true));
    });

    test('a deleted saved proxy the site still names stays listed, selected',
        () {
      final options = proxySwitchOptions(
        configured: UserProxySettings(
            type: ProxyType.SAVED, savedProxyId: SavedProxyId('gone')),
        library: library,
        torAvailable: false,
      );
      expect(shape(options), [
        (ProxyType.DEFAULT, null, false),
        (ProxyType.SAVED, 'work', false),
        (ProxyType.SAVED, 'home', false),
        (ProxyType.SAVED, 'gone', true),
      ]);
    });
  });

  Future<List<ProxyChoice>> pumpSheet(
    WidgetTester tester, {
    required UserProxySettings configured,
    List<String>? opened,
  }) async {
    final picked = <ProxyChoice>[];
    await tester.pumpWidget(localizedApp(Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showProxySwitch(
            context,
            siteName: 'GitHub',
            siteId: SiteId('gh'),
            configured: configured,
            to: (
              pick: (choice) async => picked.add(choice),
              openSettings: () => opened?.add('settings'),
            ),
          ),
          child: const Text('open'),
        ),
      ),
    )));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return picked;
  }

  testWidgets('a pick closes the list, then switches once (PROXY-035)',
      (tester) async {
    final picked = await pumpSheet(tester,
        configured: UserProxySettings(
            type: ProxyType.SAVED, savedProxyId: SavedProxyId('work')));
    expect(find.text('GitHub. The page reloads on the new route.'),
        findsOneWidget);
    expect(find.text('Home router'), findsOneWidget);
    await tester.tap(find.text('Home router'));
    await tester.pumpAndSettle();
    expect(find.byType(ProxySwitchSheet), findsNothing);
    expect(picked, hasLength(1));
    expect(picked.single.type, ProxyType.SAVED);
    expect(picked.single.savedProxyId, SavedProxyId('home'));
  });

  testWidgets('the route the site has already is no switch (PROXY-035)',
      (tester) async {
    final picked = await pumpSheet(tester,
        configured: UserProxySettings(
            type: ProxyType.SAVED, savedProxyId: SavedProxyId('work')));
    await tester.tap(find.text('Work VPN'));
    await tester.pumpAndSettle();
    expect(picked, isEmpty);
  });

  testWidgets('the settings entry opens the site\'s settings', (tester) async {
    final opened = <String>[];
    final picked = await pumpSheet(tester,
        configured: UserProxySettings(type: ProxyType.DEFAULT), opened: opened);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(opened, ['settings']);
    expect(picked, isEmpty);
    expect(find.byType(ProxySwitchSheet), findsNothing);
  });

  group('the Connection row', () {
    SiteInfo info({ProxySwitch? proxySwitch}) => SiteInfo(
          siteName: 'GitHub',
          pageUrl: 'https://github.com/',
          containerId: null,
          incognito: false,
          siteId: SiteId('gh'),
          proxy: UserProxySettings(
              type: ProxyType.SAVED, savedProxyId: SavedProxyId('work')),
          proxySwitch: proxySwitch,
        );

    Future<void> pumpInfo(WidgetTester tester, {required SiteInfo info}) async {
      await tester.pumpWidget(localizedApp(Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showSiteInfoSheet(context, info: info),
            child: const Text('open'),
          ),
        ),
      )));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('with a switch, opens the routes (PROXY-035)', (tester) async {
      await pumpInfo(
          tester,
          info: info(proxySwitch: (
            pick: (_) async {},
            openSettings: () {},
          )));
      expect(find.byTooltip('Change the connection'), findsOneWidget);
      await tester.tap(find.text('Work VPN'));
      await tester.pumpAndSettle();
      expect(find.byType(SiteInfoSheet), findsNothing);
      expect(find.byType(ProxySwitchSheet), findsOneWidget);
    });

    testWidgets('without one, only names the route (PROXY-035)',
        (tester) async {
      await pumpInfo(tester, info: info());
      expect(find.byTooltip('Change the connection'), findsNothing);
      await tester.tap(find.text('Work VPN'));
      await tester.pumpAndSettle();
      expect(find.byType(SiteInfoSheet), findsOneWidget);
      expect(find.byType(ProxySwitchSheet), findsNothing);
    });
  });
}
