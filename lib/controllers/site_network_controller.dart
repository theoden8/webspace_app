import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:webspace/controllers/let_go_table.dart';
import 'package:webspace/controllers/page_host.dart';
import 'package:webspace/controllers/site_activation_controller.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/store_binding.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/container_native.dart';
import 'package:webspace/services/icon_service.dart' show retryFailedIcons;
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/proxy_router_probe.dart';
import 'package:webspace/services/proxy_router_engine.dart';
import 'package:webspace/services/proxy_router_service.dart';
import 'package:webspace/services/router_attribution.dart';
import 'package:webspace/services/site_unload_engine.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/tor_engine.dart';
import 'package:webspace/services/tor_service.dart';
import 'package:webspace/services/trusted_hosts_service.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/services/webview_controller.dart';

/// The site a launch opens, or null, and when its page has settled or is no
/// longer waited for: what the router's checks are ordered around
/// (PROXY-015).
typedef LaunchedSite = ({Future<WebViewModel?> site, Future<void> settled});

/// Where the sites' traffic goes and what a change to it does to them: the
/// proxy topology and the router's routes (PROXY-008, PROXY-013), the Tor
/// runtime's holders and exit pin (TOR-002, TOR-014), Tor endpoint changes
/// (TOR-008), and revoking a pinned certificate.
class SiteNetworkController {
  SiteNetworkController(
    this._sites, {
    required PageHost host,
    required this.residency,
    required SiteActivationController activation,
  }) : _host = host,
       _activation = activation;

  final SiteRuntime _sites;
  final PageHost _host;
  final ResidencyHost residency;
  final SiteActivationController _activation;

  /// The PROXY-015 probe the router comes up with. The on-device fallback
  /// test crosses two sites' profiles here, the one way to make a real
  /// WebView fail the check.
  @visibleForTesting
  static ProxyAttributionProbe attributionProbe = runAttributionProbe;

  /// The process-wide engine cache a revoke flushes; a test has no engine.
  @visibleForTesting
  static Future<bool> Function() clearCache = clearEngineCache;

  StreamSubscription<TrustedHostEntry>? _untrustSub;
  StreamSubscription<TorStatus>? _torStatusSub;
  StreamSubscription<void>? _torAvailabilitySub;
  TorStatus _lastTorStatus = const TorStopped();

  void start() {
    // A revoked pin takes effect at once: the rendered webview would keep
    // showing the cached DOM, and its reload may come from the HTTP cache
    // without a fresh TLS handshake. The wiped site reloads, the trust
    // callback finds no pin, and the prompt fires again.
    _untrustSub = TrustedHostsService.instance.untrustChanges.listen(pinRevoked);
    // A TOR-bound webview computes its proxy binding once, when it is built
    // (`_bindingFor` is synchronous), so one built during bootstrap would
    // stay bound to a null SOCKS endpoint and load the site direct (TOR-008).
    // Every TOR-bound webview is disposed whenever the endpoint it would bind
    // to changes; a restart comes back on another loopback port.
    _lastTorStatus = TorService.instance.status;
    _torStatusSub = TorService.instance.statusStream.listen(_torStatusChanged);
    // Tor that becomes available (the external tor chosen or let go) finds
    // Tor sites loaded with no pin in force and perhaps pins that disagree,
    // which activation let be while Tor was blocked.
    _torAvailabilitySub = TorService.instance.availabilityChanges.listen((_) {
      if (_host.mounted) unawaited(syncTorHolders());
    });
  }

  void dispose() {
    unawaited(_untrustSub?.cancel());
    unawaited(_torStatusSub?.cancel());
    unawaited(_torAvailabilitySub?.cancel());
  }

  void _torStatusChanged(TorStatus s) {
    if (!_host.mounted) return;
    if (!torBindingChanged(_lastTorStatus, next: s)) return;
    _lastTorStatus = s;
    if (s.isUp) retryFailedIcons();
    final torSites = [
      for (final m in _sites.models)
        if (resolveEffectiveProxy(m.proxySettings, siteId: m.siteId).type ==
            ProxyType.TOR)
          m,
    ];
    if (torSites.isEmpty) return;
    unawaited(routesMoved(sites: torSites));
    for (final m in torSites) {
      // A site with no webview shows the placeholder; the rebuild below
      // builds the real one.
      if (m.webview != null) LetGoTable.letGo(_sites, site: m);
    }
    // Router mode encodes a Tor route against the endpoint it saw last
    // (PROXY-016), so a new one, or none, has to reach the route table too.
    unawaited(refreshRoutes());
    _host.rebuild();
  }

  /// Revoking a pinned certificate wipes what its host's sites remembered of
  /// the handshake, so their next load asks again.
  Future<void> pinRevoked(TrustedHostEntry entry) async {
    LogTag.tls.debug('pin revoked for ${entry.host}:${entry.port} '
        '(loaded=${_sites.loadedRows.toList()..sort()}, '
        'webViewModels=${_sites.models.length})', sensitive: true);
    final host = entry.host.toLowerCase();
    // Android's cert-acceptance state lives in multiple layers:
    //   1. App-level SSL preferences table (WebView.clearSslPreferences) —
    //      where `handler.proceed()` decisions are kept. Doc-claimed
    //      shared across WebViews; we call on the matching host's
    //      controller first if available since some Android versions
    //      key this per-instance despite docs.
    //   2. Chromium network-service HTTP cache + connection pool —
    //      nuked by `InAppWebViewController.clearAllCache(includeDiskFiles: true)`,
    //      a static call that flushes the process-shared cache.
    //   3. Per-site container storage (cookies, localStorage, IDB, SW,
    //      service-worker registrations) — wiped in the loop below.
    // We hit all three because empirically just (1)+(3) doesn't stop
    // the network service from reusing a remembered "trusted" verdict.
    WebViewController? matching;
    WebViewController? anyLive;
    for (final m in _sites.loaded) {
      final c = m.controller;
      if (c == null) continue;
      anyLive ??= c;
      if (_pinnedBy(m, host: host, port: entry.port)) matching ??= c;
    }
    final preferred = matching ?? anyLive;
    if (preferred != null) {
      final cleared = await preferred.clearSslPreferences();
      LogTag.tls.debug(
          'clearSslPreferences() ${cleared ? 'completed' : 'not taken'} for '
          '${entry.host}:${entry.port} '
          '(via ${matching != null ? "matching-host" : "any-loaded"} controller)',
          sensitive: true);
    } else {
      LogTag.tls.debug('no loaded controller to call clearSslPreferences() for '
          '${entry.host}:${entry.port} — SSL prefs table may retain stale '
          'host decisions until next app restart', sensitive: true);
    }
    // Static: flushes the Chromium network service every WebView and
    // profile shares.
    if (await clearCache()) {
      LogTag.tls.debug('clearAllCache(disk=true) completed for revoke of '
          '${entry.host}:${entry.port}', sensitive: true);
    }
    if (!_host.mounted) return;
    // Sites, not rows: the loop awaits, and a row can name another site
    // after an await.
    final pinned = [
      for (final model in _sites.models)
        if (_pinnedBy(model, host: host, port: entry.port)) model,
    ];
    final wiped = <ContainerKey>[];
    var unloaded = false;
    for (final model in pinned) {
      // The unload input's: the site on screen stays loaded with a fresh
      // webview (LAZY-007), and one off screen goes as a home reset's does.
      if (_sites.loaded.holdsObject(model)) {
        await _activation.unload(model, reason: UnloadReason.trustRevoked);
        if (!_host.mounted) return;
        unloaded = true;
      }
      wiped.add(model.containerKey);
    }
    // `WebView.clearSslPreferences()` clears the app-level table of
    // user "proceed" decisions but does NOT clear the network
    // service's per-host TLS state — once the network process has
    // accepted a cert during the original handshake, subsequent
    // connections to the same host reuse that decision via the
    // connection pool / TLS session cache, never re-firing
    // `onReceivedSslError`. Clearing the per-site container drops the
    // network service's session state for those hosts along with
    // cookies/localStorage/IndexedDB — acceptable for self-signed
    // hosts where the user has no meaningful session, and the in-app
    // pin had to be approved again for the site to load anyway.
    if ((wiped.isNotEmpty, _sites.isolation)
        case (true, Containers(:final engine))) {
      var cleared = 0;
      for (final key in wiped) {
        if (await engine.clearForSite(key)) cleared++;
      }
      LogTag.tls.debug(
          'cleared $cleared of ${wiped.length} container(s) after '
          'revoke of ${entry.host}:${entry.port}', sensitive: true);
    }
    if (unloaded && _host.mounted) _host.rebuild();
  }

  /// Whether [model]'s home is the pinned [host] and [port].
  static bool _pinnedBy(WebViewModel model,
      {required String host, required int port}) {
    final uri = Uri.tryParse(model.initUrl);
    if (uri == null || uri.host.toLowerCase() != host) return false;
    final sitePort = uri.hasPort
        ? uri.port
        : (uri.scheme == 'https' ? 443 : (uri.scheme == 'http' ? 80 : 0));
    return sitePort == port;
  }

  /// Reconcile the Tor runtime's refcount with the sites that actually want
  /// it right now (TOR-002).
  ///
  /// A whole-set sync rather than per-toggle acquire/release calls: every
  /// path that can change the answer — editing a site, importing settings,
  /// deleting a site, flipping the global proxy — already funnels through
  /// here, and computing a delta at each of those call sites is how a
  /// deleted site ends up pinning the runtime up forever.
  Future<void> syncTorHolders() async {
    final holders = <TorHolder>{
      for (final m in _sites.models)
        if (m.proxySettings.type == ProxyType.TOR) TorSiteHolder(m.siteId),
      if (GlobalOutboundProxy.current.type == ProxyType.TOR)
        const TorAppWideHolder(),
    };
    await TorService.instance.syncHolders(holders);
    // Clearing a site's pin in settings never re-activates it, so without
    // this the country the user just removed would stay applied until the
    // next site switch. The site on screen wins, then the most recently
    // used; a saved change can leave two loaded sites wanting different
    // pins, and the one that loses is unloaded before the pin moves, as
    // activation does, or it is rebuilt under a country it never chose.
    final order = SiteUnloadEngine.torSyncOrder(
      shown: _sites.shown,
      loaded: _sites.loaded,
    );
    final rows = [for (final m in order) _sites.models.indexOfObject(m)];
    final plan = SiteUnloadEngine.plan(residency, event: TorExitSettled(rows));
    await SiteUnloadEngine.apply(residency, plan: plan,
        isStale: () => !_host.mounted);
    if (plan.unloads.isNotEmpty && _host.mounted) _host.rebuild();
    syncTorExitPin(order);
  }

  /// The sites the Tor screen may name, each with the country its own
  /// settings pin. Archive-tier sites are left out, so the screen counts them
  /// without naming them.
  Map<SiteId, TorSiteLabel> torSites() => {
        for (final model in _sites.models)
          if (!model.isArchiveTier)
            model.siteId: (
              name: model.getDisplayName(),
              exitNodes: SiteUnloadEngine.torExitNodesOf(model),
            ),
      };

  /// Put in force the exit pin the sites in [pinned] want, the first
  /// deciding (TOR-014), without waiting for it.
  ///
  /// Nothing here may wait: the change is a control-port round trip, and a
  /// control socket iOS reclaimed while the app slept never answers. When
  /// the activation path awaited it, every tap on a site did nothing
  /// (BUG-018). Waiting is not needed either: the engine holds every
  /// Tor-bound site behind the interstitial from this call until the pin
  /// lands, and bounds the round trip itself.
  void syncTorExitPin(Iterable<WebViewModel> pinned) {
    final rows = [for (final m in pinned) _sites.models.indexOfObject(m)];
    final identities = _sites.slotIdentities();
    unawaited(TorService.instance.setExitCountry(
      SiteUnloadEngine.torExitNodesFor(indices: rows, models: identities),
      mayFetchGeoIp: !SiteUnloadEngine.torExitPinIsArchiveOnly(
          indices: rows, models: identities),
    ));
  }

  /// How a proxy is scoped on this host for the run (PROXY-008, PROXY-013).
  /// A site without a container profile runs in the default one, so under
  /// the router it still shares a cached credential.
  ProxyTopology get topology => ProxyTopology.of(
        binding: ProxyManager.binding,
        sharesDefaultSession: (m) => !ownsContainerProfile(m),
      );

  /// Whether [model] gets a container profile, and so a Chromium network
  /// session, of its own.
  bool ownsContainerProfile(EngineSite model) => siteOwnsContainerProfile(
        isolation: _sites.isolation,
        incognito: model.effectiveIncognito,
      );

  /// Per-site proxies as the router's route table sees them, keyed by
  /// routing identity rather than by site.
  ///
  /// A site with its own container profile is its own identity. The rest
  /// -- incognito, and archive-tier which is always incognito -- share the
  /// default profile and therefore one cached proxy credential, so they
  /// share one identity whose upstream follows whichever of them is
  /// active. Giving them a credential each would let one cached by a site
  /// that has since unloaded route the next site to load, straight through
  /// the wrong upstream.
  ///
  /// Archive-tier sites are routed like any other: they render like one
  /// and their traffic still has to reach the right upstream. Only their
  /// *persistence* is partitioned (ARCH-001), and no route is written to
  /// disk.
  Map<RouterIdentity, UserProxySettings> _routeTable({WebViewModel? active}) =>
      ProxyRouterEngine.routeTable(
        sites: [
          for (final m in _sites.models)
            RouterSite(
              siteId: m.siteId,
              proxy: m.proxySettings,
              ownsContainer: ownsContainerProfile(m),
            ),
        ],
        sharedProfilePriority: [
          for (final m in [?active, ?_sites.shown, ..._sites.loaded])
            _sites.models.indexOfObject(m),
        ],
      );

  /// Bring up the per-site proxy router (PROXY-013) at the launch, its
  /// checks ordered around [launch] (PROXY-015), when some site is proxied.
  /// A run with none starts it with the first proxy ([refreshRoutes]).
  ///
  /// There is no fallback where the binding routes: a start that fails
  /// leaves every proxied site failing closed for the run, and sites with
  /// no proxy go direct.
  Future<void> activateRouter({required LaunchedSite launch}) async {
    _launchDecided = true;
    if (!_routes) return;
    final routes = _routeTable();
    if (!ProxyRouterEngine.anyProxied(routes)) {
      LogTag.proxy.info('No site is proxied; router mode not started');
      return;
    }
    await _startRouter(
      routes,
      launch: RouterLaunch(
        presents: launch.site.then((site) => switch (site) {
              final site? => ProxyRouterEngine.identityFor(
                  siteId: site.siteId,
                  ownsContainer: ownsContainerProfile(site),
                ),
              null => null,
            }),
        settled: launch.settled,
      ),
    );
  }

  /// Whether the launch has had its say on the router. Until it has, a route
  /// refresh (the restore's own commit among them) leaves the start to it,
  /// which checks the launched site first (PROXY-015).
  bool _launchDecided = false;

  /// Whether router mode carries this run's proxies.
  bool get _routes => ProxyRouterService.isSupported(
        binding: ProxyManager.binding,
        useContainers: _sites.useContainers,
      );

  Future<void> _startRouter(
    Map<RouterIdentity, UserProxySettings> routes, {
    required RouterLaunch? launch,
  }) async {
    // Apple has no process-wide rule to bind: each container store names the
    // relay through its own `proxyConfigurations` when the WebView is built
    // (PROXY-026), which is already true by the time the probe runs because
    // `activate` publishes the endpoint before probing. Passing an override
    // that answers false off Android would stand router mode down on the one
    // platform that does not need one.
    await ProxyRouterService.instance.activate(
      perSiteProxies: routes,
      override: hostIsAndroid ? const ProcessRouterOverride() : null,
      // PROXY-015: never trust router mode without proving on THIS device
      // that each container presents its own credential.
      probe: attributionProbe,
      launch: launch,
    );
    _rebuildProxiedSites();
  }

  /// A start ended: a proxied site built while it ran waited for it, and one
  /// built before it showed the block, so each is built again to load
  /// through the relay or show the block for good (PROXY-013).
  void _rebuildProxiedSites() {
    if (!_host.mounted) return;
    var rebuilt = false;
    for (final m in _sites.models) {
      if (m.webview == null ||
          resolveEffectiveProxy(m.proxySettings, siteId: m.siteId).type ==
              ProxyType.DEFAULT) {
        continue;
      }
      LetGoTable.letGo(_sites, site: m);
      rebuilt = true;
    }
    if (rebuilt) _host.rebuild();
  }

  /// Re-install routes after sites, proxies, or the global proxy changed.
  ///
  /// [active] is the site about to be activated, so the shared-profile
  /// identity is repointed before that site's first request rather than
  /// after it.
  ///
  /// The first proxy of a run that started without one starts the router
  /// here, before any webview of a proxied site is built: that build then
  /// waits for the start rather than showing the block (PROXY-013).
  /// The app-wide proxy changed: the relay takes the routes it implies
  /// before [letGo] lets the loaded webviews go, so none is rebuilt
  /// presenting a credential the relay does not route yet (PROXY-034).
  Future<void> appProxyChanged({required void Function() letGo}) async {
    await routesMoved();
    await refreshRoutes();
    if (_host.mounted) letGo();
  }

  /// [site]'s own proxy changed: its extensions leave the old route
  /// (WEBEXT-021), and the relay takes its route before its webview is
  /// built again (PROXY-013).
  Future<void> siteProxyChanging(WebViewModel site) async {
    await routesMoved(sites: [site]);
    await refreshRoutes(active: site);
  }

  /// The route [sites] run on moved (a site's proxy, the app-wide one, the
  /// proxy library, Tor, an import), every site by default. A site whose
  /// webview is open on a route it can bind keeps its extensions: each
  /// change builds that webview again, which moves the store they run on.
  /// The extensions of any other stop, to start again with its next webview
  /// or page, and not while its route cannot be bound, since a webview built
  /// there loads none (WEBEXT-021). Asked before any webview is let go.
  Future<void> routesMoved({Iterable<WebViewModel>? sites}) =>
      WebExtensionLibrary.instance.stopOffRoute([
        for (final m in sites ?? _sites.models)
          if (m.webview == null ||
              m.storeBinding(_sites.isolation).routeUnbound)
            ?m.boundContainerId(_sites.isolation),
      ]);

  Future<void> refreshRoutes({WebViewModel? active}) async {
    final router = ProxyRouterService.instance;
    if (!router.isActive && !router.isStarting) {
      if (!_launchDecided || !_routes || router.failed) return;
      final routes = _routeTable(active: active);
      if (!ProxyRouterEngine.anyProxied(routes)) return;
      LogTag.proxy.info('A site is proxied; starting router mode');
      await _startRouter(routes, launch: null);
    }
    if (!await router.settled) return;
    await router.refreshRoutes(perSiteProxies: _routeTable(active: active));
  }
}
