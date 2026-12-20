import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/screens/site_network.dart';
import 'package:webspace/services/proxy_library.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/proxy_ids.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/proxy_choice_dropdown.dart';

/// What a pick does to a site's route, the rule the Network screen's picker
/// and the site info sheet's switch share (PROXY-010, PROXY-030, PROXY-035).
void main() {
  final library = ProxyLibraryData(
    gateways: [
      SavedGateway(
          id: GatewayId('us'), name: 'VPN US', type: ProxyType.SOCKS5, address: 'us.gw:1080'),
      SavedGateway(
          id: GatewayId('de'), name: 'VPN DE', type: ProxyType.SOCKS5, address: 'de.gw:1080'),
    ],
    credentials: [
      SavedCredentials(
          id: CredentialsId('alice'),
          name: 'Alice',
          username: 'alice',
          password: 'pw',
          gatewayIds: {GatewayId('us')}),
    ],
  );

  // Built from a site's choices, then given the route: the test host binds
  // no per-site proxy, so the site's own reads as DEFAULT (PROXY-006).
  NetworkChoices of(UserProxySettings route) =>
      WebViewModel(initUrl: 'https://example.com/').networkChoices.copyWith(
        proxyType: route.type,
        savedProxyId: (route.savedProxyId,),
        gatewayId: (route.gatewayId,),
        credentialsId: (route.credentialsId,),
      );

  NetworkChoices onGateway() => of(UserProxySettings(
        type: ProxyType.GATEWAY,
        gatewayId: GatewayId('us'),
        credentialsId: CredentialsId('alice'),
      ));

  test('picking a saved proxy names it and keeps the gateway (PROXY-035)', () {
    final next = onGateway().picking(
      ProxyChoice(ProxyType.SAVED, savedProxyId: SavedProxyId('work')),
      library: library,
    );
    expect(next.proxyType, ProxyType.SAVED);
    expect(next.savedProxyId, SavedProxyId('work'));
    expect(next.gatewayId, GatewayId('us'));
    expect(next.credentialsId, isNull);
  });

  test('credentials stay on a gateway they list, and go on one they do not',
      () {
    final kept = onGateway().picking(
      ProxyChoice(ProxyType.GATEWAY, gatewayId: GatewayId('us')),
      library: library,
    );
    expect(kept.credentialsId, CredentialsId('alice'));
    final dropped = onGateway().picking(
      ProxyChoice(ProxyType.GATEWAY, gatewayId: GatewayId('de')),
      library: library,
    );
    expect(dropped.gatewayId, GatewayId('de'));
    expect(dropped.credentialsId, isNull);
  });

  test('a pick keeps the typed address and password (PROXY-010, PROXY-035)',
      () {
    final typed = UserProxySettings(
      type: ProxyType.SOCKS5,
      address: '10.0.0.1:1080',
      username: 'bob',
      password: 'secret',
    );
    final onSaved = of(typed)
        .picking(ProxyChoice(ProxyType.SAVED, savedProxyId: SavedProxyId('work')),
            library: library)
        .over(typed);
    expect(onSaved.type, ProxyType.SAVED);
    expect(onSaved.address, '10.0.0.1:1080');
    expect(onSaved.password, 'secret');
    final back = of(onSaved)
        .picking(const ProxyChoice(ProxyType.SOCKS5), library: library)
        .over(onSaved);
    expect(back.type, ProxyType.SOCKS5);
    expect(back.address, '10.0.0.1:1080');
    expect(back.username, 'bob');
    expect(back.password, 'secret');
  });
}
