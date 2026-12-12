// A site bound to a network interface, end to end on macOS: the Dart route
// (`egressRoute`, applied by `OutboundProxy.resolved`), the credential the
// fork hands WebKit's `proxyConfigurations`, the relay the macOS runner
// serves (`EgressRelayPlugin.swift` over `native/egress_relay/`), and the
// interface the relay binds each dial to (network-interface NETIF-002 to
// NETIF-005, NETIF-013). test/macos/egress_relay/check.sh holds the relay's
// own scenarios; this file holds the app's path to it.
//
// The site's own proxy is a SOCKS5 fixture on loopback, so the relay dials it
// over the interface the site names (NETIF-005). Bound to `lo0` it arrives;
// bound to the primary interface, which does not route loopback, or to one
// absent here, nothing arrives. Destinations are `syntheticOrigin()`
// addresses: nothing routes to them, so an arrival at the fixture is the
// proof that the page went through the relay and the relay reached the
// fixture (see `proxy_binding_test.dart` for why a loopback origin cannot be).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/egress_relay.dart';
import 'package:webspace/services/egress_route_engine.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/network_interface.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'bare_site.dart';
import 'helpers/ui.dart';
import 'socks5_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(bareSetUp);

  final applies = hostIsMacOS;

  const loopbackDest = 0;
  const primaryDest = 1;
  const absentDest = 2;
  const switchOffDest = 3;

  late Socks5Fixture socks;
  InterfaceName? primary;
  final loopback = InterfaceName.parse('lo0')!;
  final absent = InterfaceName.parse('ws-absent9')!;

  void log(String m) {
    // ignore: avoid_print
    print('[network-interface] $m');
  }

  final waitReal = RealWait(log: log, timeout: const Duration(seconds: 20));

  setUpAll(() async {
    if (!applies) return;
    await PlatformInfo.initialize();
    socks = await Socks5Fixture.bind();
    AppPref.developerMode.debugValue = false;
    AppPref.experimentalNetworkInterface.debugValue = false;
    await EgressRelay.instance.initialize();
  });

  tearDownAll(() async {
    if (!applies) return;
    log('socks connects=${socks.targets}');
    await socks.close();
  });

  bool usable() {
    if (!applies) {
      markTestSkipped('this file drives the macOS relay; Linux has its own '
          'check (test/linux/egress_relay/check.sh)');
      return false;
    }
    return true;
  }

  var generation = 0;

  Future<void> mount(
    WidgetTester tester, {
    required SiteId siteId,
    required int dest,
    required InterfaceName leavesBy,
  }) async {
    final key = ValueKey('webview-${generation++}');
    final url = 'http://${syntheticOrigin(dest)}/p';
    final proxy = UserProxySettings(
      type: ProxyType.SOCKS5,
      address: '127.0.0.1:${socks.port}',
      leavesBy: NamedInterface(leavesBy),
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 320,
            height: 480,
            child: KeyedSubtree(
              key: key,
              child: WebViewFactory.createWebView(
                config: WebViewConfig(
                  cacheFirst: false,
                  hooks: bareHooks(),
                  posture: barePosture(url, siteId: siteId, proxy: proxy),
                  initialUrl: url,
                ),
                onControllerCreated: (_) {},
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 500));
  }

  bool saw(int dest) =>
      socks.targets.any((t) => t.startsWith('${syntheticOrigin(dest)}:'));

  testWidgets('the relay is offered, held off until developer mode and its '
      'switch are on, then up (NETIF-003, NETIF-013)', (tester) async {
    if (!usable()) return;
    expect(PlatformInfo.isProxySupported, isTrue,
        reason: 'a store takes no proxy here, so the relay is not offered');
    expect(EgressRelay.instance.offered, isTrue,
        reason: 'the macOS runner answered that it binds no socket to an '
            'interface: EgressRelayPlugin did not register or its probe failed');
    expect(EgressRelay.instance.state, isA<EgressOff>(),
        reason: 'the relay is reachable with developer mode off');

    AppPref.experimentalNetworkInterface.debugValue = true;
    expect(EgressRelay.instance.state, isA<EgressOff>(),
        reason: 'the switch alone made the relay reachable');

    AppPref.developerMode.debugValue = true;
    final up = await waitReal(tester,
        done: () => EgressRelay.instance.state is EgressUp,
        label: 'relay up',
        timeout: const Duration(seconds: 10));
    expect(up, isTrue, reason: 'the relay did not start: ${EgressRelay.instance.state}');
    final relay = EgressRelay.instance.state as EgressUp;
    log('relay at ${relay.host}:${relay.port}');
    expect(relay.host, startsWith('127.'));

    List<NetworkLink> links = const [];
    await tester.runAsync(() async => links = await EgressRelay.instance.links());
    log('links: ${[for (final l in links) '${l.name}${l.up ? '' : ' (down)'} ${l.addresses}']}');
    expect(links.map((l) => l.name), isNot(contains(loopback)),
        reason: 'loopback is listed as an interface a site can leave by');
    primary = [
      for (final l in links)
        if (l.up && l.addresses.any((a) => !a.contains(':'))) l.name,
    ].firstOrNull;
    expect(primary, isNotNull,
        reason: 'no interface with an IPv4 address is up on this runner');
  });

  testWidgets('a site bound to lo0 reaches its proxy over it (NETIF-005)',
      (tester) async {
    if (!usable()) return;
    expect(EgressRelay.instance.state, isA<EgressUp>());
    await mount(tester,
        siteId: SiteId('netif-loopback'), dest: loopbackDest, leavesBy: loopback);
    final arrived = await waitReal(tester,
        done: () => saw(loopbackDest), label: 'bound to lo0');
    expect(arrived, isTrue,
        reason: 'a site bound to lo0 did not reach its own proxy on '
            '127.0.0.1: the page never reached the relay, or the relay did '
            'not carry it');
  });

  testWidgets('a site bound to an interface that does not route to its proxy '
      'loads nothing (NETIF-003)', (tester) async {
    if (!usable()) return;
    final link = primary;
    expect(link, isNotNull);
    await mount(tester,
        siteId: SiteId('netif-primary'), dest: primaryDest, leavesBy: link!);
    await waitReal(tester,
        done: () => saw(primaryDest),
        label: 'bound to $link',
        timeout: const Duration(seconds: 10));
    expect(saw(primaryDest), isFalse,
        reason: 'a site bound to $link reached a proxy only loopback routes '
            'to: the relay dialled it by the system route, not by $link');
  });

  testWidgets('a site bound to an interface absent here loads nothing '
      '(NETIF-002)', (tester) async {
    if (!usable()) return;
    await mount(tester,
        siteId: SiteId('netif-absent'), dest: absentDest, leavesBy: absent);
    await waitReal(tester,
        done: () => saw(absentDest),
        label: 'bound to an absent interface',
        timeout: const Duration(seconds: 10));
    expect(saw(absentDest), isFalse,
        reason: 'a site bound to an absent interface reached its proxy');
  });

  testWidgets('with the switch off a stored interface is kept and not '
      'applied (NETIF-013)', (tester) async {
    if (!usable()) return;
    AppPref.experimentalNetworkInterface.debugValue = false;
    addTearDown(() => AppPref.experimentalNetworkInterface.debugValue = true);
    expect(EgressRelay.instance.state, isA<EgressOff>());
    await mount(tester,
        siteId: SiteId('netif-switch-off'), dest: switchOffDest, leavesBy: absent);
    final arrived = await waitReal(tester,
        done: () => saw(switchOffDest), label: 'switch off');
    expect(arrived, isTrue,
        reason: 'with the switch off, a site naming an interface did not '
            'take its plain proxy route');
  });
}
