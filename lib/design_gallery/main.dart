// Design-time gallery entrypoint. Not shipped: builds only for the web
// target, which exists so real widgets can be rendered in a browser and
// screenshotted. The native WebView never renders here; cards that need one
// draw a placeholder in its place.
//
//   flutter build web -t lib/design_gallery/main.dart
//   ?card=<id>&theme=light|dark&accent=<name>&locale=<code>
//
// Without ?card the page shows every card at once for human browsing.
// Workflow and constraints: tool/design_gallery/CLAUDE.md

import 'package:flutter/material.dart';
import 'package:webspace/widgets/tab_chips.dart';
import 'package:webspace/widgets/site_strip.dart';
import 'package:webspace/widgets/sidebar_top.dart';
import 'package:webspace/widgets/site_sidebar.dart';
import 'package:webspace/widgets/site_navigation_frame.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/settings/site_strip_edge.dart';
import 'package:webspace/settings/navigation_choices.dart';
import 'package:webspace/services/open_sites.dart';
import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/services/outbound_http_types.dart' show OutboundProxy;
import 'package:webspace/services/egress_relay.dart';
import 'package:webspace/services/egress_route_engine.dart';
import 'package:webspace/services/container_isolation_engine.dart';
import 'package:webspace/services/container_native.dart';
import 'package:webspace/settings/network_interface.dart';
import 'package:webspace/settings/proxy_ids.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/settings/web_view_theme.dart';
import 'package:flutter/services.dart';
import 'package:webspace/design_gallery/roboto.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/site_navigation.dart';
import 'package:webspace/settings/scoped.dart';
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/services/proxy_library.dart';
import 'package:webspace/services/proxy_coverage_engine.dart';
import 'package:webspace/services/proxy_health_service.dart';
import 'package:webspace/services/proxy_test_service.dart';
import 'package:webspace/screens/saved_proxies.dart';
import 'package:webspace/widgets/hint_button.dart';
import 'package:webspace/widgets/http_auth_prompt.dart';
import 'package:webspace/services/http_auth_engine.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/http_auth_secure_storage.dart';
import 'package:webspace/services/url_host.dart';
import 'package:webspace/widgets/proxy_auth_section.dart';
import 'package:webspace/widgets/proxy_test_tile.dart';
import 'package:webspace/widgets/tab_bar_corner_button.dart';
import 'package:webspace/widgets/unproxied_block.dart';
import 'package:webspace/demo_data.dart'
    show demoBlockStatsSiteNames, seedDemoBlockStats;
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/screens/add_site.dart';
import 'package:webspace/screens/app_appearance.dart';
import 'package:webspace/screens/app_backup.dart';
import 'package:webspace/screens/app_behaviour.dart';
import 'package:webspace/screens/app_developer.dart';
import 'package:webspace/screens/app_network.dart';
import 'package:webspace/screens/app_privacy.dart';
import 'package:webspace/screens/app_settings.dart';
import 'package:webspace/screens/content_blocker_settings.dart';
import 'package:webspace/screens/block_stats.dart';
import 'package:webspace/services/block_stats_engine.dart';
import 'package:webspace/screens/location_picker.dart';
import 'package:webspace/screens/link_handling_settings.dart';
import 'package:webspace/screens/settings.dart';
import 'package:webspace/screens/site_privacy.dart';
import 'package:webspace/screens/site_behaviour.dart';
import 'package:webspace/screens/site_network.dart';
import 'package:webspace/screens/trusted_certificates.dart';
import 'package:webspace/screens/user_scripts.dart';
import 'package:webspace/screens/webspace_detail.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/screens/webspace_library.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/services/trusted_hosts_service.dart';
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/site_info_sheet.dart';
import 'package:webspace/widgets/url_bar.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/tab_return_engine.dart';
import 'package:webspace/widgets/tabs_sheet.dart';
import 'package:webspace/widgets/web_search_sheet.dart';
import 'package:webspace/widgets/search_site_picker.dart';
import 'package:webspace/widgets/datasets.dart';
import 'package:webspace/widgets/dataset_tile.dart';
import 'package:webspace/services/site_search_list_service.dart';
import 'package:webspace/services/shortcut_service.dart';
import 'package:webspace/services/web_search_engine.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/html_source.dart';
import 'package:webspace/web_view_model_extensions.dart';
import 'package:webspace/widgets/proxy_switch_sheet.dart';

class GalleryCard {
  const GalleryCard({
    required this.id,
    required this.label,
    required this.builder,
    this.fullBleed = false,
  });

  final String id;
  final String label;
  final WidgetBuilder builder;

  /// Whole screens bring their own Scaffold: no card padding, and a phone-sized
  /// frame on the index page.
  final bool fullBleed;
}

// Screens first: the app's own surfaces are what design review is about, and
// the element cards below exist to explain them.
final List<GalleryCard> galleryCards = [
  GalleryCard(id: 'user-scripts', label: 'User scripts screen', fullBleed: true, builder: (c) => const _UserScriptsCard()),
  GalleryCard(id: 'trusted-certificates', label: 'Trusted certificates screen', fullBleed: true, builder: _trustedCertificates),
  GalleryCard(id: 'location-picker', label: 'Location picker screen', fullBleed: true, builder: _locationPicker),
  GalleryCard(id: 'webspaces', label: 'Webspaces screen', fullBleed: true, builder: (c) => const _WebspacesCard()),
  GalleryCard(id: 'site-groups', label: 'Alternative design', fullBleed: true, builder: (c) => const _SiteGroupsCard()),
  GalleryCard(id: 'webspace-detail', label: 'Webspace detail screen', fullBleed: true, builder: _webspaceDetail),
  GalleryCard(id: 'site-settings', label: 'Site settings screen', fullBleed: true, builder: _siteSettings),
  GalleryCard(id: 'site-privacy', label: 'Site privacy screen, blockers following Tracking Protection', fullBleed: true, builder: (c) => _sitePrivacyOf(_codeberg())),
  GalleryCard(id: 'site-privacy-own', label: 'Site privacy screen, the DNS blocklist switched off by the site', fullBleed: true, builder: (c) => _sitePrivacyOf(_codeberg()..dnsBlockEnabled = false)),
  GalleryCard(id: 'site-behaviour', label: 'Site behaviour screen', fullBleed: true, builder: _siteBehaviour),
  GalleryCard(id: 'site-network', label: 'Site network screen', fullBleed: true, builder: (c) => const _SiteNetworkCard()),
  GalleryCard(id: 'site-network-saved', label: 'Site network screen, saved proxy', fullBleed: true, builder: (c) => const _SiteNetworkSavedCard()),
  GalleryCard(id: 'site-network-interface', label: 'Site network screen, bound to an interface', fullBleed: true, builder: (c) => const _SiteNetworkInterfaceCard(chosen: 'wg0')),
  GalleryCard(id: 'site-network-interface-gone', label: 'Site network screen, its interface gone', fullBleed: true, builder: (c) => const _SiteNetworkInterfaceCard(chosen: 'tun9')),
  GalleryCard(id: 'saved-proxies', label: 'Saved proxies screen', fullBleed: true, builder: _savedProxies),
  GalleryCard(id: 'saved-proxy-edit', label: 'Saved proxy form', fullBleed: true, builder: _savedProxyEdit),
  GalleryCard(id: 'saved-credentials-edit', label: 'Saved credentials form', fullBleed: true, builder: _savedCredentialsEdit),
  GalleryCard(id: 'app-settings', label: 'App settings screen', fullBleed: true, builder: _appSettings),
  GalleryCard(id: 'app-settings-no-containers', label: 'App settings without per-site containers', fullBleed: true, builder: _appSettingsNoContainers),
  GalleryCard(id: 'app-appearance', label: 'App appearance screen', fullBleed: true, builder: _appAppearance),
  GalleryCard(id: 'app-behaviour', label: 'App behaviour screen', fullBleed: true, builder: _appBehaviour),
  GalleryCard(id: 'app-network', label: 'App network screen', fullBleed: true, builder: (c) => const AppNetworkScreen(externalTorRunsHere: true)),
  GalleryCard(id: 'app-privacy', label: 'App privacy screen', fullBleed: true, builder: (c) => const AppPrivacyScreen()),
  GalleryCard(id: 'app-content-blocker', label: 'Content blocker screen', fullBleed: true, builder: (c) => const ContentBlockerSettingsScreen()),
  GalleryCard(id: 'app-backup', label: 'Backup and archives screen', fullBleed: true, builder: (c) => const AppBackupScreen(offerRestoreArchive: true, offerCloseAllArchives: true)),
  GalleryCard(id: 'app-developer', label: 'Developer screen', fullBleed: true, builder: (c) => const AppDeveloperScreen()),
  GalleryCard(id: 'protection-report', label: 'Protection report screen', fullBleed: true, builder: _protectionReport),
  GalleryCard(id: 'protection-report-category', label: 'Protection report category', fullBleed: true, builder: _protectionCategory),
  GalleryCard(id: 'add-site', label: 'Add site line', fullBleed: true, builder: _addSite),
  GalleryCard(id: 'unproxied-block', label: 'Blocked navigation interstitial', fullBleed: true, builder: _unproxiedBlock),
  GalleryCard(id: 'onion-block', label: 'Blocked onion address interstitial', fullBleed: true, builder: _onionBlock),
  GalleryCard(id: 'tabs-sheet', label: 'Tabs sheet', fullBleed: true, builder: _tabsSheet),
  GalleryCard(id: 'tabs-sheet-in-site', label: 'Tabs sheet, a site in other trees', fullBleed: true, builder: _tabsSheetInSite),
  GalleryCard(id: 'tabs-sheet-way-back', label: 'Tabs sheet, after a jump to another tree', fullBleed: true, builder: _tabsSheetWayBack),
  GalleryCard(id: 'site-strip-tabs', label: 'Site strip, the site on screen showing its tabs', builder: _siteStripTabs),
  GalleryCard(id: 'sidebar-squares', label: 'Sidebar, open as squares', fullBleed: true, builder: (c) => _sidebarFrame(dock: SidebarDock.full, style: SidebarStyle.squares)),
  GalleryCard(id: 'sidebar-tree', label: 'Sidebar, open as the tab tree', fullBleed: true, builder: (c) => _sidebarFrame(dock: SidebarDock.full, style: SidebarStyle.tree)),
  GalleryCard(id: 'sidebar-rail', label: 'Sidebar, collapsed to the rail', fullBleed: true, builder: (c) => _sidebarFrame(dock: SidebarDock.rail, style: SidebarStyle.squares)),
  GalleryCard(id: 'sidebar-drawer', label: 'Sidebar on a phone, open as a drawer over the rail', fullBleed: true, builder: (c) => _sidebarFrame(dock: SidebarDock.rail, style: SidebarStyle.squares, drawer: true)),
  GalleryCard(id: 'web-search-sheet', label: 'Web search sheet', fullBleed: true, builder: _webSearchSheet),
  GalleryCard(id: 'web-search-empty', label: 'Web search sheet, no search sites', fullBleed: true, builder: _webSearchEmpty),
  GalleryCard(id: 'web-search-default', label: 'Default search picker, two sites with one name', builder: _webSearchDefault),
  GalleryCard(id: 'site-search-list', label: 'Site search list row', builder: (c) => const _SiteSearchListCard()),
  GalleryCard(id: 'site-behaviour-search', label: 'Site behaviour, search learned from a SearXNG page', fullBleed: true, builder: _siteBehaviourSearch),
  GalleryCard(id: 'color-roles', label: 'Color roles', builder: (c) => const _ColorRolesCard()),
  GalleryCard(id: 'type-scale', label: 'Type scale', builder: (c) => const _TypeScaleCard()),
  GalleryCard(id: 'radius-scale', label: 'Corner radii', builder: (c) => const _RadiusScaleCard()),
  GalleryCard(id: 'url-bar', label: 'URL bar', builder: _urlBar),
  GalleryCard(id: 'site-info', label: 'Site info sheet', builder: (c) => const _SiteInfoCard()),
  GalleryCard(id: 'site-info-switch', label: 'Site info sheet, its Connection row a switch', builder: (c) => const _SiteInfoCard(switches: true)),
  GalleryCard(id: 'proxy-switch', label: 'Connection switch, the routes a site can take', builder: _proxySwitch),
  GalleryCard(id: 'hint-button', label: 'Hint button', builder: _hintButton),
  GalleryCard(id: 'proxy-auth', label: 'Proxy authentication + test', builder: _proxyAuth),
  GalleryCard(id: 'http-auth', label: 'HTTP authentication sign-in', builder: _httpAuth),
  GalleryCard(id: 'tab-corner-button', label: 'Tab corner button', builder: _tabCorner),
  GalleryCard(id: 'browser-chrome', label: 'Browser chrome', builder: (c) => const _BrowserChromeCard()),
];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await loadRoboto();
  _seedSavedProxies();
  GlobalOutboundProxy.setInMemory(UserProxySettings(type: ProxyType.DEFAULT));
  _egressIdle();
  _seedAppPrefs();
  // The web build draws no webview; the mode any settings builder reads.
  WebViewFactory.hybridComposition = true;
  final q = Uri.base.queryParameters;
  runApp(GalleryApp(
    card: galleryCards.where((c) => c.id == q['card']).firstOrNull,
    brightness: q['theme'] == 'dark' ? Brightness.dark : Brightness.light,
    accent: (AccentColor.values.asNameMap()[q['accent']] ?? AccentColor.blue).color,
    localeCode: q['locale'],
  ));
}

/// A library with one of each shape: a plain proxy with both halves typed
/// (the 1-1 case), a saved proxy built from a shared gateway and credentials,
/// and a second login on that gateway for a site to pick directly. The probe
/// is simulated: a browser cannot send a request through a proxy, so the real
/// one would report every proxy unreachable.
ProxyLibraryData _demoLibrary() => ProxyLibraryData(
      gateways: [
        SavedGateway(
            id: GatewayId('gw-us'),
            name: 'Work VPN US',
            type: ProxyType.SOCKS5,
            address: 'us.gw.example:1080'),
        SavedGateway(
            id: GatewayId('gw-de'),
            name: 'Work VPN DE',
            type: ProxyType.SOCKS5,
            address: 'de.gw.example:1080'),
      ],
      credentials: [
        SavedCredentials(
            id: CredentialsId('cr-alice'),
            name: 'Alice',
            username: 'alice',
            password: 'hunter2',
            gatewayIds: {GatewayId('gw-us'), GatewayId('gw-de')}),
        SavedCredentials(
            id: CredentialsId('cr-mail'),
            name: 'Mail session',
            username: 'alice-session-mail',
            password: 'hunter2',
            gatewayIds: {GatewayId('gw-de')}),
      ],
      proxies: [
        SavedProxy(
          id: SavedProxyId('px-work'),
          name: 'Work VPN',
          settings: UserProxySettings(
              type: ProxyType.GATEWAY,
              gatewayId: GatewayId('gw-us'),
              credentialsId: CredentialsId('cr-alice')),
        ),
        SavedProxy(
          id: SavedProxyId('px-office'),
          name: 'Office proxy',
          settings: UserProxySettings(
              type: ProxyType.HTTP,
              address: 'proxy.corp.example:3128',
              username: 'alice'),
        ),
        SavedProxy(
          id: SavedProxyId('px-home'),
          name: 'Home router',
          settings: UserProxySettings(
              type: ProxyType.HTTPS, address: '203.0.113.7:8443'),
        ),
      ],
    );

void _seedSavedProxies() {
  ProxyLibrary.setInMemory(_demoLibrary());
  ProxyHealthService.instance = ProxyHealthService(probe: (s) async {
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return switch (s.address) {
      'us.gw.example:1080' || 'de.gw.example:1080' =>
        const ProxyTestResult(ProxyTestOutcome.reachable,
            response: (status: 200, host: 'example.com')),
      'proxy.corp.example:3128' =>
        const ProxyTestResult(ProxyTestOutcome.authRejected,
            response: (status: 407, host: 'example.com')),
      _ => const ProxyTestResult(ProxyTestOutcome.unreachable,
          detail: 'Connection refused'),
    };
  });
}

class _DemoLibraryStore extends ProxyLibraryStore {
  const _DemoLibraryStore();

  @override
  Future<void> save(ProxyLibraryData data) async =>
      ProxyLibrary.setInMemory(data);
}

/// The real Saved proxies screen: three saved proxies, each showing a
/// different answer from the connection indicator, and the gateways and
/// credentials they share.
Widget _savedProxies(BuildContext _) => ProxyLibraryScreen(
      siteProxies: () => [
        for (var i = 0; i < 3; i++)
          UserProxySettings(type: ProxyType.SAVED, savedProxyId: SavedProxyId('px-work')),
        UserProxySettings(
            type: ProxyType.GATEWAY,
            gatewayId: GatewayId('gw-de'),
            credentialsId: CredentialsId('cr-mail')),
        UserProxySettings(type: ProxyType.SAVED, savedProxyId: SavedProxyId('px-office')),
      ],
      appWideProxy: () =>
          UserProxySettings(type: ProxyType.SAVED, savedProxyId: SavedProxyId('px-work')),
      onChanged: () {},
      store: const _DemoLibraryStore(),
    );

/// The form for a saved proxy made of a saved gateway and saved credentials.
Widget _savedProxyEdit(BuildContext _) {
  final lib = _demoLibrary();
  return SavedProxyEditScreen(
    initial: lib.proxies.first,
    library: lib,
    usageCount: 3,
    usedByAppWide: true,
  );
}

/// The form for credentials, ticked for the gateways they sign in on.
Widget _savedCredentialsEdit(BuildContext _) {
  final lib = _demoLibrary();
  return SavedCredentialsEditScreen(
    initial: lib.credentials.last,
    gateways: lib.gateways,
    usageCount: 1,
  );
}

/// The per-site Network screen for a site on a saved gateway with saved
/// credentials: the picker names the gateway, the row under it shows the
/// route and whether it answers, and the credentials picker offers only the
/// credentials that list this gateway.
class _SiteNetworkSavedCard extends StatefulWidget {
  const _SiteNetworkSavedCard();

  @override
  State<_SiteNetworkSavedCard> createState() => _SiteNetworkSavedCardState();
}

class _SiteNetworkSavedCardState extends State<_SiteNetworkSavedCard> {
  final model =
      WebViewModel(initUrl: 'https://mail.example.com/', name: 'Mail');
  final address = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();

  @override
  void dispose() {
    address.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SiteNetworkScreen(
        host: 'mail.example.com',
        siteId: model.siteId,
        values: model.networkChoices.copyWith(
          proxyType: ProxyType.GATEWAY,
          gatewayId: (GatewayId('gw-de'),),
          credentialsId: (CredentialsId('cr-mail'),),
          webRtcPolicy: WebRtcPolicy.relayOnly,
        ),
        onChanged: (_) {},
        proxySupported: true,
        proxyAddressController: address,
        proxyUsernameController: username,
        proxyPasswordController: password,
        showSavedSignIns: false,
      );
}

/// A host that binds interfaces, with the experiment off: the Developer
/// screen lists the switch, and a Network screen shows no row.
void _egressIdle() =>
    EgressRelay.instance.setInMemory(state: const EgressOff());

/// The per-site Network screen for a site bound to [chosen] while the
/// Network interface per site experiment is on (NETIF-010): two tunnels and
/// Wi-Fi are present, and a choice that is not among them reads as not
/// connected.
class _SiteNetworkInterfaceCard extends StatefulWidget {
  const _SiteNetworkInterfaceCard({required this.chosen});

  final String chosen;

  @override
  State<_SiteNetworkInterfaceCard> createState() =>
      _SiteNetworkInterfaceCardState();
}

class _SiteNetworkInterfaceCardState extends State<_SiteNetworkInterfaceCard> {
  final model =
      WebViewModel(initUrl: 'https://news.example.com/', name: 'News');
  final address = TextEditingController();
  final username = TextEditingController();
  final password = TextEditingController();
  late NetworkChoices values = model.networkChoices.copyWith(
    leavesBy: NamedInterface(InterfaceName.parse(widget.chosen)!),
  );

  @override
  void initState() {
    super.initState();
    EgressRelay.instance.setInMemory(
      state: const EgressUp(host: '127.0.0.1', port: 1, secret: 'gallery'),
      links: [
        for (final (name, address) in const [
          ('wg0', '10.64.0.2'),
          ('tun-fr', '10.8.0.6'),
          ('wlp2s0', '192.168.1.23'),
        ])
          (
            name: InterfaceName.parse(name)!,
            up: true,
            addresses: [address],
          ),
      ],
    );
  }

  @override
  void dispose() {
    _egressIdle();
    address.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SiteNetworkScreen(
        host: 'news.example.com',
        siteId: model.siteId,
        values: values,
        onChanged: (v) => setState(() => values = v),
        proxySupported: true,
        trackingProtectionEnabled: true,
        proxyAddressController: address,
        proxyUsernameController: username,
        proxyPasswordController: password,
        showSavedSignIns: false,
      );
}

class GalleryApp extends StatelessWidget {
  const GalleryApp({
    super.key,
    this.card,
    this.brightness = Brightness.light,
    this.accent = accentBlue,
    this.localeCode,
  });

  /// The one card to draw full screen, or null for the index.
  final GalleryCard? card;
  final Brightness brightness;
  final Color accent;
  final String? localeCode;

  @override
  Widget build(BuildContext context) {
    final card = this.card;

    return MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: localeCode == null ? null : Locale(localeCode!),
      theme: buildAppTheme(accent, brightness: brightness),
      home: card == null
          ? const _GalleryIndex()
          : card.fullBleed
              ? card.builder(context)
              : Scaffold(body: SafeArea(child: Padding(padding: const EdgeInsets.all(16), child: card.builder(context)))),
    );
  }
}

class _GalleryIndex extends StatelessWidget {
  const _GalleryIndex();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('WebSpace design gallery'),
        backgroundColor: theme.colorScheme.primaryContainer,
        foregroundColor: theme.colorScheme.onPrimaryContainer,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Wrap(
          spacing: 24,
          runSpacing: 24,
          children: [
            for (final card in galleryCards)
              SizedBox(
                width: 460,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(card.label, style: theme.textTheme.titleSmall),
                    Text('?card=${card.id}',
                        style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant)),
                    const SizedBox(height: 8),
                    Container(
                      decoration: BoxDecoration(
                        border: Border.all(color: theme.colorScheme.outlineVariant),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      clipBehavior: card.fullBleed ? Clip.antiAlias : Clip.none,
                      padding: card.fullBleed ? EdgeInsets.zero : const EdgeInsets.all(12),
                      child: card.fullBleed
                          ? SizedBox(height: 620, child: card.builder(context))
                          : card.builder(context),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Widget _unproxiedBlock(BuildContext _) => const UnproxiedNavigationBlock(
  siteName: 'Acme Bank',
  blocked: (
    url: 'https://analytics.tracker.example.org/collect?id=42',
    why: Unprovable(),
  ),
  onGoBack: _noop,
  onOpenProxySettings: _noop,
);

Widget _onionBlock(BuildContext _) => const UnproxiedNavigationBlock(
  siteName: 'Forum',
  blocked: (
    url: 'http://duckduckgogg42xjoc72x3sjasowoarfbgcmvfimaftt6twagswzczad.onion/',
    why: OverlayNeedsProxy(OverlayNetwork.tor),
  ),
  onGoBack: _noop,
  onOpenProxySettings: _noop,
);

void _noop() {}

class _ColorRolesCard extends StatelessWidget {
  const _ColorRolesCard();

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final roles = <String, (Color, Color)>{
      'primary': (s.primary, s.onPrimary),
      'primaryContainer': (s.primaryContainer, s.onPrimaryContainer),
      'secondary': (s.secondary, s.onSecondary),
      'surface': (s.surface, s.onSurface),
      'surfaceContainerHighest': (s.surfaceContainerHighest, s.onSurfaceVariant),
      'error': (s.error, s.onError),
      'outline': (s.outline, s.surface),
      'outlineVariant': (s.outlineVariant, s.onSurface),
    };
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final e in roles.entries)
          Container(
            width: 200,
            height: 56,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: e.value.$1,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: s.outlineVariant),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.key, style: TextStyle(color: e.value.$2, fontSize: 12)),
                Text(
                  '#${(e.value.$1.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
                  style: TextStyle(color: e.value.$2, fontSize: 10),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TypeScaleCard extends StatelessWidget {
  const _TypeScaleCard();

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final styles = <String, TextStyle?>{
      'titleLarge': t.titleLarge,
      'titleMedium': t.titleMedium,
      'bodyLarge': t.bodyLarge,
      'bodyMedium': t.bodyMedium,
      'bodySmall': t.bodySmall,
      'labelSmall': t.labelSmall,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final e in styles.entries)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text('${e.key} ${e.value?.fontSize?.toStringAsFixed(0)}px', style: e.value),
          ),
      ],
    );
  }
}

class _RadiusScaleCard extends StatelessWidget {
  const _RadiusScaleCard();

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final r in Radii.scale)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: s.primaryContainer,
                  borderRadius: BorderRadius.circular(r),
                ),
              ),
              const SizedBox(height: 4),
              Text(r.toStringAsFixed(0), style: TextStyle(fontSize: 11, color: s.onSurfaceVariant)),
            ],
          ),
      ],
    );
  }
}

Widget _urlBar(BuildContext _) => Column(
  mainAxisSize: MainAxisSize.min,
  spacing: 16,
  children: [
    UrlBar(
      currentUrl: 'https://codeberg.org/theoden8/webspace',
      onUrlSubmitted: (_) {},
      onSiteInfo: () {},
      searchSites: [
        UrlBarSearchSite(SiteId('ddg'), name: 'DuckDuckGo'),
        UrlBarSearchSite(SiteId('kagi'), name: 'Kagi'),
      ],
      onSearch: (_, {required siteId}) {},
    ),
    UrlBar(currentUrl: 'http://example.org', onUrlSubmitted: (_) {}, onSiteInfo: () {}),
    Directionality(
      textDirection: TextDirection.rtl,
      child: UrlBar(currentUrl: 'https://codeberg.org/theoden8/webspace', onUrlSubmitted: (_) {}, onSiteInfo: () {}),
    ),
  ],
);

/// The sheet the URL bar's info button opens, for a routed GitHub page. Drawn
/// in a sheet-shaped surface rather than through showModalBottomSheet, so the
/// card needs no tap to show it.
class _SiteInfoCard extends StatelessWidget {
  const _SiteInfoCard({this.switches = false});

  /// Whether the Connection row switches the route (PROXY-035), as on a
  /// site's own page.
  final bool switches;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: SiteInfoSheet(
          info: SiteInfo(
            siteName: 'GitHub',
            tabOf: 'DuckDuckGo',
            pageUrl: 'https://github.com/theoden8/webspace_app',
            containerId: ContainerName.of(ContainerKey.named('3f9c2a7e')),
            containerColor: 0,
            incognito: false,
            proxy: UserProxySettings(
              type: ProxyType.SAVED,
              savedProxyId: SavedProxyId('px-work'),
            ),
            siteId: SiteId('gallery-github'),
            proxySwitch: switches
                ? (pick: (_) async {}, openSettings: () {})
                : null,
          ),
        ),
      ),
    );
  }
}

/// The routes the site info sheet's switch offers (PROXY-035): the app-wide
/// proxy, the demo library's saved proxies, each with whether it answers, and
/// the site's saved proxy selected. Drawn in a sheet-shaped surface, as the
/// site info card is.
Widget _proxySwitch(BuildContext _) => Builder(
      builder: (context) => Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.only(top: 24),
        child: ProxySwitchSheet(
          siteName: 'GitHub',
          siteId: SiteId('gallery-github'),
          configured: UserProxySettings(
            type: ProxyType.SAVED,
            savedProxyId: SavedProxyId('px-work'),
          ),
          to: (pick: (_) async {}, openSettings: () {}),
        ),
      ),
    ),
    );

Widget _hintButton(BuildContext _) => const Row(
  mainAxisSize: MainAxisSize.min,
  children: [
    Text('Tracking protection'),
    HintButton(
      title: 'Tracking protection',
      description: 'Turns on ClearURLs, DNS blocklist and content blocker, '
          'forces LocalCDN on, and injects the anti-fingerprinting shim.',
    ),
  ],
);

Widget _corner({required bool dragging}) => TabBarCornerButton(
      dragging: dragging,
      onTap: () {},
      moves: const {},
      onDragBegin: (_) {},
      onDragUpdate: (_) {},
      onDragEnd: () {},
    );

Widget _tabCorner(BuildContext _) => Row(
  mainAxisSize: MainAxisSize.min,
  spacing: 32,
  children: [_corner(dragging: false), _corner(dragging: true)],
);

/// The real UserScriptsScreen, live: add, edit, toggle, delete and the push to
/// the editor all work against local state.
class _UserScriptsCard extends StatefulWidget {
  const _UserScriptsCard();

  @override
  State<_UserScriptsCard> createState() => _UserScriptsCardState();
}

class _UserScriptsCardState extends State<_UserScriptsCard> {
  late List<UserScriptConfig> _scripts = [
    UserScriptConfig(
      name: 'Dark reader',
      source: "document.documentElement.style.filter = 'invert(1) hue-rotate(180deg)';",
      injectionTime: UserScriptInjectionTime.atDocumentEnd,
    ),
    UserScriptConfig(
      name: 'Hide cookie banners',
      source: "document.querySelectorAll('[id*=cookie],[class*=consent]').forEach(n => n.remove());",
      injectionTime: UserScriptInjectionTime.atDocumentStart,
      enabled: false,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return UserScriptsScreen(
      title: AppLocalizations.of(context).appSettingsUserScripts,
      userScripts: _scripts,
      isGlobalLibrary: true,
      onSave: (scripts) => setState(() => _scripts = scripts),
      proxy: OutboundProxy.app,
    );
  }
}

List<WebViewModel> _demoSites() => [
    WebViewModel(
      siteId: SiteId('a'),
      initUrl: 'https://github.com',
      name: 'GitHub',
      tabsEnabled: true,
      tabs: [
        SiteTab(id: TabId('github-home'), url: 'https://github.com', title: 'Dashboard'),
        SiteTab(id: TabId('webspace-project'), parentId: TabId('github-home'), url: 'https://github.com/theoden8/webspace_app', title: 'WebSpace'),
        SiteTab(id: TabId('webspace-issues'), parentId: TabId('webspace-project'), url: 'https://github.com/theoden8/webspace_app/issues', title: 'Open issues'),
      ],
      activeTabId: TabId('github-home'),
    ),
    WebViewModel(
      siteId: SiteId('b'),
      initUrl: 'https://news.ycombinator.com',
      name: 'Hacker News',
    ),
    WebViewModel(
      siteId: SiteId('c'),
      initUrl: 'https://wandb.ai',
      name: 'Weights & Biases',
    ),
    WebViewModel(
      siteId: SiteId('d'),
      initUrl: 'https://wikipedia.org',
      name: 'Wikipedia',
    ),
    WebViewModel(
      siteId: SiteId('e'),
      initUrl: 'https://reddit.com',
      name: 'Reddit',
    ),
    WebViewModel(
      siteId: SiteId('f'),
      initUrl: 'https://example.com',
      name: 'Banking',
    ),
];

List<Webspace> _demoWebspaces() => [
      Webspace(name: 'Work', siteIds: [SiteId('a'), SiteId('b'), SiteId('c')], siteIndices: [0, 1, 2]),
      Webspace(name: 'Reading', siteIds: [SiteId('d'), SiteId('e')], siteIndices: [3, 4]),
      Webspace(name: 'Banking', siteIds: [SiteId('f')], siteIndices: [5]),
    ];

/// The real WebspacesListScreen: the collections a user switches between,
/// with per-collection site counts and reordering.
class _WebspacesCard extends StatefulWidget {
  const _WebspacesCard();

  @override
  State<_WebspacesCard> createState() => _WebspacesCardState();
}

class _WebspacesCardState extends State<_WebspacesCard> {
  final List<Webspace> _webspaces = _demoWebspaces();
  final List<WebViewModel> _sites = _demoSites();
  WebspaceId? _selected;

  @override
  Widget build(BuildContext context) => WebspacesListScreen(
        webspaces: _webspaces,
        selectedWebspaceId: _selected,
        sites: _sites,
        accentColor: AccentColor.blue,
        showsTabCount: (site) => site.effectiveTabsEnabled,
        onOpenSite: (_) {},
        onSiteMenu: (context, {required site, required position}) {},
        onSelectWebspace: (w) => setState(() => _selected = w.id),
        onAddWebspace: () {},
        onEditWebspace: (_) {},
        onDeleteWebspace: (w) => setState(() => _webspaces.remove(w)),
        onReorder: (from, {required newIndex}) => setState(() {
          final moved = _webspaces.removeAt(from);
          _webspaces.insert(newIndex > from ? newIndex - 1 : newIndex, moved);
        }),
      );
}

/// The real WebspaceLibrary: the collections a user switches between,
/// with per-collection site counts and reordering.
class _SiteGroupsCard extends StatefulWidget {
  const _SiteGroupsCard();

  @override
  State<_SiteGroupsCard> createState() => _SiteGroupsCardState();
}

class _SiteGroupsCardState extends State<_SiteGroupsCard> {
  final _libraryKey = GlobalKey<WebspaceLibraryState>();
  final List<WebViewModel> _sites = _demoSites();
  final List<Webspace> _webspaces = [Webspace.all(), ..._demoWebspaces()];
  WebspaceId? _selected;

  @override
  Widget build(BuildContext context) => WebspaceLibrary(
    key: _libraryKey,
    webspaces: _webspaces,
    selectedWebspaceId: _selected,
    sites: _sites,
    currentSite: null,
    showsTabCount: (site) => site.effectiveTabsEnabled,
    onSelectWebspace: (w) {
      setState(() => _selected = w.id);
      _libraryKey.currentState?.openFolder();
    },
    onAddWebspace: () {},
    onEditWebspace: (_) {},
    onRetitleWebspace: (id, {required to}) async => setState(() {
      final at = _webspaces.indexWhere((w) => w.id == id);
      _webspaces[at] = _webspaces[at].copyWith(
        name: to.name,
        glyph: (to: to.glyph),
      );
    }),
    onDeleteWebspace: (w) => setState(() => _webspaces.remove(w)),
    onOpenSite: (_) {},
    onSiteMenu: (context, {required site, required position}) {},
    onReorderSite: null,
    onSiteAdded: (_) {},
    onShowTabs: (_) {},
    onOpenSettings: () async {},
    accentColor: AccentColor.blue,
    onReorder: (from, {required newIndex}) => setState(() {
      final moved = _webspaces.removeAt(from);
      _webspaces.insert(newIndex > from ? newIndex - 1 : newIndex, moved);
    }),
  );
}

/// The real WebspaceDetailScreen: which sites belong to one collection.
Widget _webspaceDetail(BuildContext _) => WebspaceDetailScreen(
      webspace: _demoWebspaces().first,
      allSites: [
        WebViewModel(initUrl: 'https://codeberg.org', name: 'Codeberg'),
        WebViewModel(initUrl: 'https://news.ycombinator.com', name: 'HN'),
        WebViewModel(initUrl: 'https://wikipedia.org', name: 'Wikipedia'),
      ],
      onSave: (_) {},
    );

/// The protection report on seeded counters (STATS-003).
Widget _protectionReport(BuildContext _) {
  seedDemoBlockStats();
  return const BlockStatsScreen(siteNames: demoBlockStatsSiteNames);
}

/// One category of the report, opened from its row (STATS-008).
Widget _protectionCategory(BuildContext _) {
  seedDemoBlockStats();
  return const BlockStatsCategoryScreen(
    category: BlockCategory.filterList,
    rangeDays: 7,
    siteNames: demoBlockStatsSiteNames,
  );
}

Widget _appSettings(BuildContext _) => AppSettingsScreen(
      currentSettings: const AppThemeSettings(),
      containersRunHere: true,
      extensionSites: ExtensionSiteSwitches.none,
      onSettingsChanged: (_) {},
      onExportSettings: () {},
      onImportSettings: () {},
      onOpenLinkHandlingSettings: () {},
      homeShortcuts: null,
    );

/// On a web engine with no per-site containers: the warning row above the
/// categories that apply to every site.
Widget _appSettingsNoContainers(BuildContext _) => AppSettingsScreen(
      currentSettings: const AppThemeSettings(),
      containersRunHere: false,
      extensionSites: ExtensionSiteSwitches.none,
      onSettingsChanged: (_) {},
      onExportSettings: () {},
      onImportSettings: () {},
      onOpenLinkHandlingSettings: () {},
      homeShortcuts: null,
    );

/// App appearance: language, theme mode and every accent swatch.
Widget _appAppearance(BuildContext _) => AppAppearanceScreen(
      settings: const AppThemeSettings(),
      onSettingsChanged: (_) {},
    );

/// App behaviour, with the site strip pinned by [_seedAppPrefs] so the
/// full-screen choice under it shows.
Widget _appBehaviour(BuildContext _) => AppBehaviourScreen(
      onOpenLinkHandlingSettings: () {},
      homeShortcuts: null,
    );

/// Off their defaults where that shows more of App settings: the site strip
/// pinned, so Behaviour shows its full-screen choice, with a width set, and
/// full screen on shortcut off, on a device that takes shortcuts. Demo mode
/// keeps what a designer toggles out of the browser's storage.
void _seedAppPrefs() {
  isDemoMode = true;
  AppPref.siteNavigation.debugValue = SiteNavigation.strip.name;
  AppPref.tabMaxWidth.debugValue = 180;
  AppPref.fullscreenOnShortcut.debugValue = false;
  ShortcutService.debugOfferedOverride = true;
}

/// The proxy credentials fold and the connection test, as the network
/// section of site settings draws them. All three states of the fold at
/// once, because which one a user lands in is the whole point of it: it
/// opens on whatever is stored, and says so when the pair is half-filled.
Widget _proxyAuth(BuildContext _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (username, password) in [
          (null, null),
          (null, 'hunter2'),
          ('proxy-user', 'hunter2'),
        ])
          ProxyAuthSection(
            usernameController: TextEditingController(text: username),
            passwordController: TextEditingController(text: password),
          ),
        ProxyTestTile(
          settings: () => UserProxySettings(
            type: ProxyType.SOCKS5,
            address: '127.0.0.1:1080',
          ),
          target: SiteOrigin(Uri.parse('https://codeberg.org/')),
        ),
      ],
    );

/// The HTTP authentication sign-in dialog, first attempt and after a refused
/// password.
Widget _httpAuth(BuildContext _) => const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        HttpAuthDialog(
          request: HttpAuthPromptRequest(
            host: 'nas.example.com',
            isRetry: false,
            canRemember: true,
          ),
        ),
        HttpAuthDialog(
          request: HttpAuthPromptRequest(
            host: 'nas.example.com',
            isRetry: true,
            canRemember: true,
            initialUsername: 'alice',
            rememberByDefault: true,
          ),
        ),
      ],
    );

/// The real per-site Network screen for a site on a SOCKS5 proxy with
/// credentials and two saved sign-ins, so every proxy row, the sign-ins count
/// and an enabled Clear show.
class _SiteNetworkCard extends StatefulWidget {
  const _SiteNetworkCard();

  @override
  State<_SiteNetworkCard> createState() => _SiteNetworkCardState();
}

class _SiteNetworkCardState extends State<_SiteNetworkCard> {
  final model = WebViewModel(initUrl: 'https://nas.example.com/', name: 'NAS');
  final address = TextEditingController(text: '127.0.0.1:1080');
  final username = TextEditingController(text: 'proxy-user');
  final password = TextEditingController(text: 'hunter2');
  late final Future<void> _seeded = () async {
    const c = HttpAuthCredential(username: 'alice', password: 's3cret');
    await HttpAuthSecureStorage.instance.save(model.siteId,
        host: Host('nas.example.com'), realm: 'Files', credential: c);
    await HttpAuthSecureStorage.instance.save(model.siteId,
        host: Host('nas.example.com'), realm: 'Admin', credential: c);
  }();

  @override
  void dispose() {
    address.dispose();
    username.dispose();
    password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _seeded,
        builder: (context, snap) => snap.connectionState == ConnectionState.done
            ? SiteNetworkScreen(
                host: 'nas.example.com',
                siteId: model.siteId,
                values: model.networkChoices.copyWith(
                  proxyType: ProxyType.SOCKS5,
                  webRtcPolicy: WebRtcPolicy.relayOnly,
                ),
                onChanged: (_) {},
                proxySupported: true,
                trackingProtectionEnabled: true,
                proxyAddressController: address,
                proxyUsernameController: username,
                proxyPasswordController: password,
                proxyTest: ProxyTestTile(
                  settings: () => UserProxySettings(
                    type: ProxyType.SOCKS5,
                    address: address.text,
                  ),
                  target: SiteOrigin(Uri.parse('https://nas.example.com/')),
                ),
              )
            : const SizedBox.shrink(),
      );
}

/// The real per-site Behaviour screen, in the in-app mode with routing on, so
/// the routing rows show under the option they belong to. The choice is live:
/// picking another option hides them.
Widget _siteBehaviour(BuildContext _) {
  final model = WebViewModel(
    initUrl: 'https://duckduckgo.com/',
    name: 'DuckDuckGo',
    routeOutboundLinks: true,
  );
  final github = WebViewModel(initUrl: 'https://github.com/', name: 'GitHub');
  return SiteBehaviourScreen(
    host: 'duckduckgo.com',
    incognito: false,
    containersActive: true,
    values: SiteBehaviourValues(
      archived: false,
      trackingProtection: false,
      presentedUserAgent: '',
      htmlSource: HtmlSource.cache,
      choices: model.behaviourChoices
          .copyWith(externalLinkMode: const Own(ExternalLinkMode.inApp)),
    ),
    onChanged: (_) {},
    routingTargets: [github],
    domainClaims: DomainClaimsEditor(
      model: model,
      otherSites: [github],
      onChanged: (next) => model.domainClaims = next,
    ),
  );
}

/// The real AddSiteLine as the page shows it, in the URL bar's slot at the
/// bottom, its suggestions opening up.
Widget _addSite(BuildContext _) => Scaffold(
      body: Column(children: [
        const Spacer(),
        Padding(
          padding: const EdgeInsets.all(Spacing.sm),
          child: AddSiteLine(
            existingUrls: const [],
            suggestionsOpen: OptionsViewOpenDirection.up,
            onDone: (_) {},
            onCancel: () {},
          ),
        ),
      ]),
    );

/// The real per-site SettingsScreen, driven by a seeded WebViewModel. Every
/// section is the app's own: privacy, proxy, capture permissions, scripts.
Widget _siteSettings(BuildContext _) {
  final model = WebViewModel(
    initUrl: 'https://codeberg.org/theoden8/webspace',
    name: 'Codeberg',
  );
  return SettingsScreen(
    webViewModel: model,
    appTheme: WebViewTheme.system,
    letGo: () {},
    applyProxy: (_) async {},
    isolation: Containers(
      engine: ContainerIsolationEngine(
        containerNative: ContainerNative.instance,
      ),
    ),
  );
}

WebViewModel _codeberg() => WebViewModel(
      initUrl: 'https://codeberg.org/theoden8/webspace',
      name: 'Codeberg',
    );

/// The real per-site Privacy screen. Under Tracking Protection the list
/// blockers follow it, dimmed, until the site picks its own (ETP-002).
Widget _sitePrivacyOf(WebViewModel site) => SitePrivacyScreen(
      host: 'codeberg.org',
      siteId: site.siteId,
      values: SitePrivacyValues(archived: false, choices: site.privacyChoices),
      onChanged: (_) {},
    );

/// The real LocationPickerScreen, opened on a seeded coordinate. The map tiles
/// come from the network, so an offline gallery shows the grid and the pin
/// without imagery.
Widget _locationPicker(BuildContext _) => const LocationPickerScreen(
      initialLatitude: 52.3676,
      initialLongitude: 4.9041,
      initialAccuracy: 120,
    );

/// Pinned hosts for the trusted certificates card.
final Future<void> _trustedHostsSeeded = () async {
  await TrustedHostsService.instance.trust(
    host: 'intranet.example.org',
    port: 443,
    fingerprint: '9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08',
  );
  await TrustedHostsService.instance.trust(
    host: 'router.local',
    port: 8443,
    fingerprint: '2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae',
  );
}();

/// The real TrustedCertificatesScreen, seeded with pinned hosts so the list,
/// its delete affordance and the empty state are all reachable.
Widget _trustedCertificates(BuildContext _) => FutureBuilder<void>(
      future: _trustedHostsSeeded,
      builder: (context, snapshot) => snapshot.connectionState == ConnectionState.done
          ? const TrustedCertificatesScreen()
          : const Scaffold(body: Center(child: CircularProgressIndicator())),
    );

/// The chrome around a site, composed from the real primitives. The content
/// area is a placeholder: the native WebView has no web implementation.
class _BrowserChromeCard extends StatelessWidget {
  const _BrowserChromeCard();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: s.outlineVariant),
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            height: 56,
            color: s.primaryContainer,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                Icon(Icons.menu, color: s.onPrimaryContainer),
                const SizedBox(width: 16),
                Expanded(
                  child: Text('Codeberg',
                      style: theme.textTheme.titleMedium?.copyWith(color: s.onPrimaryContainer)),
                ),
                Icon(Icons.refresh, color: s.onPrimaryContainer),
                const SizedBox(width: 16),
                Icon(Icons.more_vert, color: s.onPrimaryContainer),
              ],
            ),
          ),
          SizedBox(
            height: 220,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ColoredBox(
                    color: s.surfaceContainerHighest,
                    child: Center(
                      child: Text('site content (native WebView)',
                          style: TextStyle(color: s.onSurfaceVariant, fontSize: 12)),
                    ),
                  ),
                ),
                Positioned(
                  right: 16,
                  bottom: 16,
                  child: _corner(dragging: false),
                ),
              ],
            ),
          ),
          UrlBar(currentUrl: 'https://codeberg.org/theoden8/webspace', onUrlSubmitted: (_) {}),
        ],
      ),
    );
  }
}

/// A site whose tabs are [tabs], with [active] bound to its webview.
WebViewModel _siteWithTabs(String name,
    {required String initUrl,
    required List<SiteTab> tabs,
    required TabId active,
    SiteId? siteId,
    int? containerColor}) {
  return WebViewModel(
      initUrl: initUrl,
      name: name,
      siteId: siteId,
      containerColor: containerColor,
      tabs: tabs,
      activeTabId: active);
}

SearchSite _site(SiteId id, {required String name, required String url}) =>
    SearchSite(
      siteId: id,
      name: name,
      initUrl: url,
      capability: WebSearchEngine.capabilityOf(initUrl: url),
    );

Widget _webSearchSheet(BuildContext _) => _SheetOver(
      title: 'GitHub',
      top: Spacing.lg,
      sheet: WebSearchSheet(
        identity: _site(SiteId('gh'), name: 'GitHub', url: 'https://github.com/'),
        candidates: [
          _site(SiteId('ddg'), name: 'DuckDuckGo', url: 'https://duckduckgo.com/'),
          _site(SiteId('kagi'), name: 'Kagi', url: 'https://kagi.com/'),
          _site(SiteId('pplx'), name: 'Perplexity', url: 'https://www.perplexity.ai/'),
        ],
        containerColors: {SiteId('gh'): 0, SiteId('ddg'): 6, SiteId('kagi'): 2, SiteId('pplx'): 4},
      ),
    );

/// Default search with a work and a personal DuckDuckGo: the name alone
/// cannot tell them apart, the id and its container colour can (LIR-029).
Widget _webSearchDefault(BuildContext _) => SearchSiteChoiceDialog(
      title: 'Default search',
      selected: SiteId('ddg-work'),
      cancelLabel: 'Cancel',
      sites: [
        (siteId: SiteId('ddg-work'), name: 'DuckDuckGo', containerColor: 0),
        (siteId: SiteId('ddg-home'), name: 'DuckDuckGo', containerColor: 6),
        (siteId: SiteId('kagi'), name: 'Kagi', containerColor: 2),
        (siteId: SiteId('searx-lan'), name: 'SearXNG', containerColor: 4),
      ],
    );

/// The site search list row once downloaded (LIR-036), on a list of the size
/// Kagi's reduces to.
class _SiteSearchListCard extends StatefulWidget {
  const _SiteSearchListCard();

  @override
  State<_SiteSearchListCard> createState() => _SiteSearchListCardState();
}

class _SiteSearchListCardState extends State<_SiteSearchListCard> {
  @override
  void initState() {
    super.initState();
    SiteSearchListService.instance.setInMemory(
      {for (var i = 0; i < 7392; i++) 'site$i.example': 'https://site$i.example/?q=%s'},
      updated: DateTime(2026, 10, 6, 14, 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return DatasetTile(
      create: SiteSearchListDataset.new,
      icon: Icons.manage_search,
      title: loc.webSearchSiteListTitle,
      hint: loc.webSearchSiteListHint,
    );
  }
}

/// A SearXNG instance whose pages declared its search (LIR-035): the Behaviour
/// screen shows the address it learned and that it searches the whole web, and
/// its pickers tell the two DuckDuckGo sites apart.
Widget _siteBehaviourSearch(BuildContext _) => SiteBehaviourScreen(
      host: 'searx.lan',
      incognito: false,
      containersActive: true,
      values: SiteBehaviourValues(
        archived: false,
        trackingProtection: false,
        presentedUserAgent: '',
        htmlSource: HtmlSource.cache,
        choices: WebViewModel(
          initUrl: 'https://searx.lan/',
          searchSites: [SiteId('ddg-work'), SiteId('ddg-home')],
        ).behaviourChoices,
      ),
      onChanged: (_) {},
      initUrl: 'https://searx.lan/',
      discoveredSearchAddress: 'https://searx.lan/search?q=%s',
      discoveredSearchesWeb: true,
      routingTargets: [
        WebViewModel(
            siteId: SiteId('ddg-work'),
            initUrl: 'https://duckduckgo.com/',
            name: 'DuckDuckGo',
            containerColor: 0),
        WebViewModel(
            siteId: SiteId('ddg-home'),
            initUrl: 'https://duckduckgo.com/',
            name: 'DuckDuckGo',
            containerColor: 6),
      ],
    );

Widget _webSearchEmpty(BuildContext _) => _SheetOver(
      title: 'Blog',
      top: Spacing.lg,
      sheet: WebSearchSheet(
        identity: SearchSite(
          siteId: SiteId('blog'),
          name: 'Blog',
          initUrl: 'https://blog.example/',
          capability: null,
        ),
        candidates: [],
      ),
    );

/// A bottom sheet over a dimmed page, as the app's modal presents it.
class _SheetOver extends StatelessWidget {
  const _SheetOver({required this.title, required this.sheet, this.top = 0});

  final String title;
  final Widget sheet;
  final double top;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: theme.colorScheme.surfaceContainerHighest)),
          const Positioned.fill(child: ColoredBox(color: Colors.black54)),
          Align(
            alignment: Alignment.bottomCenter,
            child: BottomSheet(
              enableDrag: false,
              onClosing: _noop,
              builder: (_) => Padding(
                padding: EdgeInsets.only(top: top),
                child: sheet,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The sites the two Tabs sheet cards share, one set of models so a tab one
/// site's tree holds shows in the other's list too (TAB-017). GitHub's
/// routing is off: a Wikipedia link it opened runs as GitHub in Wikipedia's
/// domain (LIR-034), while a search it ran in DuckDuckGo runs as DuckDuckGo
/// (LIR-030). Each site has its colour (TAB-018).
abstract final class _TabsDemo {
  static final WebViewModel github = _siteWithTabs('GitHub',
      initUrl: 'https://github.com/',
      tabs: [
        SiteTab.primary(
            url: 'https://github.com/theoden8/webspace_app',
            title: 'theoden8/webspace_app'),
        SiteTab(
            id: TabId('pulls'),
            url: 'https://github.com/theoden8/webspace_app/pulls',
            title: 'Pull requests',
            parentId: kPrimaryTabId),
        SiteTab(
            id: TabId('pr659'),
            url: 'https://github.com/theoden8/webspace_app/pull/659',
            title: 'Let the routing switch pick the site #659',
            parentId: TabId('pulls')),
        SiteTab(
            id: TabId('search'),
            url: 'https://duckduckgo.com/?q=flutter+inappwebview',
            title: 'flutter inappwebview at DuckDuckGo',
            parentId: kPrimaryTabId,
            hostSiteId: SiteId('ddg')),
        SiteTab(
            id: TabId('result'),
            url: 'https://github.com/pichillilorenzo/flutter_inappwebview',
            title: 'flutter_inappwebview',
            parentId: TabId('search')),
        SiteTab(
            id: TabId('wiki'),
            url: 'https://en.wikipedia.org/wiki/Tree_(data_structure)',
            title: 'Tree (data structure)',
            parentId: TabId('pr659'),
            openerSiteId: SiteId('gh'),
            homeUrl: 'https://en.wikipedia.org/wiki/Tree_(data_structure)'),
      ],
      active: TabId('pr659'),
      siteId: SiteId('gh'),
      containerColor: 0);

  static final WebViewModel mastodon = _siteWithTabs('Mastodon',
      initUrl: 'https://mastodon.social/',
      tabs: [
        SiteTab.primary(url: 'https://mastodon.social/home', title: 'Home'),
        SiteTab(
            id: TabId('thread'),
            url: 'https://mastodon.social/@flutter/113',
            title: 'Thread by @flutter',
            parentId: kPrimaryTabId),
      ],
      active: TabId('thread'),
      siteId: SiteId('mastodon'),
      containerColor: 6);

  static final WebViewModel wikipedia = _siteWithTabs('Wikipedia',
      initUrl: 'https://en.wikipedia.org/',
      tabs: [
        SiteTab.primary(
            url: 'https://en.wikipedia.org/wiki/Tab_(interface)',
            title: 'Tab (interface)'),
      ],
      active: kPrimaryTabId,
      siteId: SiteId('wiki'),
      containerColor: 2);

  static final WebViewModel duckduckgo = _siteWithTabs('DuckDuckGo',
      initUrl: 'https://duckduckgo.com/',
      tabs: [
        SiteTab.primary(
            url: 'https://duckduckgo.com/?q=webview+containers',
            title: 'webview containers at DuckDuckGo'),
        SiteTab(
            id: TabId('own'),
            url: 'https://duckduckgo.com/?q=tab+trees',
            title: 'tab trees at DuckDuckGo',
            parentId: kPrimaryTabId),
        SiteTab(
            id: TabId('issue'),
            url: 'https://github.com/theoden8/webspace_app/issues/422',
            title: 'Web search #422',
            parentId: TabId('own'),
            hostSiteId: SiteId('gh'),
            openerSiteId: SiteId('ddg'),
            homeUrl: 'https://github.com/theoden8/webspace_app/issues/422'),
      ],
      active: kPrimaryTabId,
      siteId: SiteId('ddg'),
      containerColor: 4);

  static final List<WebViewModel> all = [github, mastodon, wikipedia, duckduckgo];

  static final Map<String, WebViewModel> _byId = {
    for (final m in all) m.siteId: m,
  };

  /// Hosted rows resolve the site they run as through this, as the app's do.
  static void bindLookup() => WebViewModel.siteLookup = (id) => _byId[id];

  static List<TabsSheetSite> sites({required WebViewModel current}) => [
        for (final m in all)
          TabsSheetSite(
            model: m,
            isCurrent: identical(m, current),
            isLoaded: identical(m, current) || identical(m, mastodon),
          ),
      ];
}

/// The real TabsSheet over a page, with site [current] on screen.
Widget _tabsSheetOver(String title, {required int current,
   List<TabsSheetSite>? sites, TabReturn? wayBack}) {
  _TabsDemo.bindLookup();
  final listing = (
    sites: sites ?? _TabsDemo.sites(current: _TabsDemo.all[current]),
    wayBack: wayBack,
  );
  return _SheetOver(
    title: title,
    sheet: TabsSheet(
      sites: listing.sites,
      currentIndex: current,
      onOpenTab: (_, {required tabId}) {},
      onNewTab: (_) {},
      onWebSearch: () {},
      onCloseTab: (_, {required tabId}) async => (listing: listing, kept: null),
      onCloseSubtree: (_, {required tabId}) async => (listing: listing, kept: null),
      wayBack: listing.wayBack,
    ),
  );
}

/// The real TabsSheet over a page, as the app's modal presents it. GitHub is
/// on screen, Mastodon is loaded in the background, the rest hold no webview
/// (TAB-011); GitHub's tree runs tabs as three sites, each row marked with
/// the colour of the one it runs as, and DuckDuckGo's tree holds a GitHub tab
/// under one of its own, listed with it under "In DuckDuckGo" (TAB-017).
Widget _tabsSheet(BuildContext _) => _tabsSheetOver('GitHub', current: 0);

/// DuckDuckGo's Tabs sheet: its own tree, then GitHub's, folded around the
/// tab it runs as DuckDuckGo, under "In GitHub" (TAB-017).
Widget _tabsSheetInSite(BuildContext _) =>
    _tabsSheetOver('DuckDuckGo', current: 3);

/// The same sheet once that tab was tapped: GitHub is on screen on it, so
/// GitHub's tree comes first with that tab highlighted, and DuckDuckGo's tab
/// below it is marked as where the user was (TAB-019).
Widget _tabsSheetWayBack(BuildContext _) {
  final github = _siteWithTabs('GitHub',
      initUrl: 'https://github.com/',
      tabs: _TabsDemo.github.tabs,
      active: TabId('search'),
      siteId: SiteId('gh'),
      containerColor: 0);
  return _tabsSheetOver(
    'GitHub',
    current: 0,
    sites: [
      TabsSheetSite(model: github, isCurrent: true, isLoaded: true),
      for (final m in _TabsDemo.all.skip(1))
        TabsSheetSite(model: m, isCurrent: false, isLoaded: identical(m, _TabsDemo.duckduckgo)),
    ],
    wayBack: TabReturn(
        fromSiteId: SiteId('ddg'), fromTabId: kPrimaryTabId, toSiteId: SiteId('gh'), toTabId: TabId('search')),
  );
}

/// What a tab chip asks, answered by nothing in the gallery.
final TabChipActions _noChipActions = (
  open: (_, {required tabId}) {},
  close: (_, {required tabId}) {},
  add: (_) {},
);

/// The site strip with GitHub on screen, its tabs open beside its chip
/// (TAB-031); the other sites carry their arrows.
Widget _siteStripTabs(BuildContext _) {
  _TabsDemo.bindLookup();
  final sites = _TabsDemo.all;
  return SiteStrip(
    edge: SiteStripEdge.top,
    models: sites,
    order: [for (var i = 0; i < sites.length; i++) i],
    current: 0,
    hideable: false,
    onHide: _noop,
    onOpen: (_) {},
    onShowTabs: _noop,
    onToggleOpen: (_) {},
    tabs: _noChipActions,
    onReorder: null,
    menu: const Icon(Icons.more_vert),
  );
}

/// The page laid out with its sidebar, as the real frame lays it out: open
/// (TAB-032) as squares or the tree (TAB-034), the rail, or on a phone the
/// drawer over the rail (TAB-033). GitHub is on screen.
Widget _sidebarFrame({
  required SidebarDock dock,
  required SidebarStyle style,
  bool drawer = false,
}) {
  _TabsDemo.bindLookup();
  final sites = _TabsDemo.all;
  final github = sites.first;
  Widget panel(double width, {required SidebarPlace place}) => SiteSidebar(
        width: width,
        top: SidebarTop.stacked,
        header: const Text('Work'),
        body: switch (style) {
          SidebarStyle.squares => SidebarSquares(
              sites: sites,
              current: github,
              open: const OpenSites(),
              onSquare: (_) {},
              onToggleOpen: (_) {},
              actions: _noChipActions,
              onMenu: (_, {required site, required position}) {},
            ),
          SidebarStyle.tree => TabsSheet(
              host: place.floating ? TabsSheetHost.drawer : TabsSheetHost.sidebar,
              sites: _TabsDemo.sites(current: github),
              currentIndex: 0,
              onOpenTab: (_, {required tabId}) {},
              onNewTab: (_) {},
              onCloseTab: (_, {required tabId}) async =>
                  (listing: (sites: _TabsDemo.sites(current: github), wayBack: null), kept: null),
              onCloseSubtree: (_, {required tabId}) async =>
                  (listing: (sites: _TabsDemo.sites(current: github), wayBack: null), kept: null),
            ),
        },
        onCollapse: _noop,
        collapseTooltip: place.floating ? 'Put the sidebar away' : 'Collapse to the rail',
      );
  return Scaffold(
    appBar: AppBar(title: const Text('GitHub')),
    body: SiteNavigationFrame(
      surfaces: (
        strip: false,
        dock: dock,
        float: drawer ? SidebarFloat.drawer : SidebarFloat.none,
        arrowTab: false,
        closeTab: false,
        tabCountButton: false,
        stripButton: false,
      ),
      main: const ColoredBox(color: Color(0xFFF4F1EA), child: SizedBox.expand()),
      panelWidth: 260,
      floatWidth: drawer ? 290 : 260,
      railWidth: drawer ? 52 : 60,
      panel: panel,
      rail: SidebarRail(
        sites: sites,
        current: github,
        width: drawer ? 52 : 60,
        onOpen: (_) {},
        onOpenTab: (_, {required tabId}) {},
        onExpand: _noop,
        onHide: _noop,
      ),
      handleFraction: 0.55,
      revealsOverlay: false,
      onArrowTap: _noop,
      onHide: _noop,
      railDocks: true,
      onSettle: (_) {},
      onReveal: (_) {},
      onDismissFloat: _noop,
      onHandleMoved: (_) {},
      onResize: (_) {},
    ),
  );
}
