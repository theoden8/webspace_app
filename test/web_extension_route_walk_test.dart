import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_inappwebview_macos/flutter_inappwebview_macos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/controllers/site_activation_controller.dart';
import 'package:webspace/controllers/site_network_controller.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/platform/apple_os_floor.dart';
import 'package:webspace/services/container_names.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/proxy_router_service.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_native.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/webview_state_storage.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/activation_page.dart';
import 'helpers/extension_packages.dart';
import 'helpers/fake_extension_engine.dart';
import 'helpers/fake_extension_folders.dart';
import 'helpers/isolations.dart';
import 'helpers/model_fixture.dart';

/// WEBEXT-021 sampled: seeded walks over what moves an extension's route.
/// Each step runs the code a user's action runs (a site's webview built or
/// gone, an extension's settings opened from the site, the site's proxy
/// edited, to one the platform cannot bind among others, the app-wide proxy
/// edited) against [FakeExtensionEngine]'s model of the fork's per-container
/// route table and extension controllers, and after every step each
/// container whose extensions run must hold its site's route, as read from
/// the settings rather than through the binding the code computes, and a
/// site whose route cannot be bound runs none.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const proxyChannel = MethodChannel(
    'com.pichillilorenzo/flutter_inappwebview_proxycontroller',
  );
  final library = WebExtensionLibrary.instance;
  late FakeExtensionEngine engine;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    debugHostRunsWebExtensions = true;
    DeveloperModeService.instance.debugSet(on: true);
    MacOSInAppWebViewPlatform.registerWith();
    await PlatformInfo.initialize();
    ProxyManager.pinBindingForTest(ProxyBinding.perSite);
    ProxyRouterService.instance.resetForTest();
    GlobalOutboundProxy.setInMemory(UserProxySettings(type: ProxyType.DEFAULT));
    engine = FakeExtensionEngine()
      ..anyFolder = (
        problems: const [],
        hasOptionsPage: true,
        hasAction: true,
        loadsHere: true,
      );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(proxyChannel, (call) async {
      if (call.method != 'clearProxyOverride') return null;
      if (call.arguments case {'containerId': final String id}) {
        if (ContainerName.parse(id) case final container?) {
          engine.cleared(container);
        }
      }
      return null;
    });
    library.debugReset();
    await library.initialize(folders: FakeExtensionFolders(), engine: engine);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(proxyChannel, null);
    ProxyManager.pinBindingForTest(null);
    ProxyRouterService.instance.resetForTest();
    GlobalOutboundProxy.setInMemory(UserProxySettings(type: ProxyType.DEFAULT));
    debugHostRunsWebExtensions = null;
    DeveloperModeService.instance.debugSet(on: false);
  });

  /// An address no proxy rule can be made of, so the site's webview is
  /// built blank on the route its store carries from before (SEC-009).
  const unbindable = 'not a proxy';
  const siteProxies = [null, '127.0.0.1:18081', '127.0.0.1:18082', unbindable];
  const appProxies = [null, '127.0.0.1:18090'];

  UserProxySettings proxyAt(String? address) => address == null
      ? UserProxySettings(type: ProxyType.DEFAULT)
      : UserProxySettings(type: ProxyType.HTTP, address: address);

  Future<_World> world() async {
    final entry = switch (readExtensionPackage(sampleZip(manifest: {
      'name': 'Sample',
      'permissions': ['storage'],
    }))) {
      final ExtensionPackage package => await library.add(package),
      PackageRefused(:final why) => fail('refused: $why'),
    };
    final models = [
      for (final name in ['one', 'two', 'three'])
        WebViewModel(
          initUrl: 'https://$name.example.com/',
          webExtensionChoices: {entry.id: true},
        ),
    ];
    final sites = SiteRuntime()
      ..isolation = fakeContainers()
      ..applied(SitesLoaded(models));
    final host = FakeActivationPage();
    final residency = FakeResidency(sites);
    final network = SiteNetworkController(
      sites,
      host: host,
      residency: residency,
      activation: SiteActivationController(
        sites,
        host: host,
        residency: residency,
        navStates: InMemoryWebViewStateStorage(),
        surface: SurfaceRepaintController(
          host,
          repaints: false,
          traceSuffix: '',
        ),
      ),
    );
    return _World(
      sites: sites,
      network: network,
      engine: engine,
      extension: entry.id,
    );
  }

  /// The address a site's traffic must take: its own proxy, else the
  /// app-wide one, else none.
  String? addressOf(WebViewModel site) {
    final own = site.proxySettings;
    final app = GlobalOutboundProxy.current;
    return own.type == ProxyType.DEFAULT
        ? (app.type == ProxyType.DEFAULT ? null : app.address)
        : own.address;
  }

  /// Every container whose extensions run off its site's route, or at all
  /// where that route cannot be bound.
  List<String> strayed(_World w) => [
        for (final site in w.sites.models)
          if (w.container(site) case final c? when engine.running.contains(c))
            switch (addressOf(site)) {
              unbindable =>
                '${site.initUrl} runs on ${engine.routes[c] ?? 'no proxy'}, '
                    'its route not bound yet',
              final address
                  when engine.routes[c] !=
                      (address == null ? null : 'http://$address') =>
                '${site.initUrl} runs on ${engine.routes[c] ?? 'no proxy'}, '
                    'its route is ${address ?? 'no proxy'}',
              _ => null,
            },
      ].nonNulls.toList();

  /// One seeded walk of [steps] actions; the trace and the first stray, or
  /// null when none strayed.
  Future<String?> walk(int seed, {required int steps}) async {
    final rng = Random(seed);
    final w = await world();
    final trace = <String>[];
    for (var i = 0; i < steps; i++) {
      final site = w.sites.models[rng.nextInt(w.sites.models.length)];
      switch (rng.nextInt(5)) {
        case 0:
          trace.add('build ${site.initUrl}');
          await w.build(site);
        case 1:
          trace.add('unload ${site.initUrl}');
          w.unload(site);
        case 2:
          trace.add('open settings of ${site.initUrl}');
          await w.openSettings(site);
        case 3:
          final to = siteProxies[rng.nextInt(siteProxies.length)];
          trace.add('${site.initUrl} proxy -> ${to ?? 'app-wide'}');
          await w.editSiteProxy(site, to: proxyAt(to));
        case 4:
          final to = appProxies[rng.nextInt(appProxies.length)];
          trace.add('app-wide proxy -> ${to ?? 'none'}');
          await w.editAppProxy(proxyAt(to));
      }
      final stray = strayed(w);
      if (stray.isNotEmpty) {
        return 'seed $seed after:\n  ${trace.join('\n  ')}\n'
            '${stray.join('\n')}';
      }
    }
    return null;
  }

  /// The first walk of [seeds] that strays with [mistake] planted.
  Future<String?> caught(StopMistake mistake, {required int seeds}) async {
    for (var seed = 0; seed < seeds; seed++) {
      engine.planted = mistake;
      if (await walk(seed, steps: 24) case final found?) return found;
    }
    return null;
  }

  test('WEBEXT-021 a route is unbound where its proxy cannot be taken or '
      'no relay carries it, and only there', () {
    StoreBinding binding({
      required bool proxyUnavailable,
      required bool relayDown,
    }) =>
        (
          containerId: null,
          proxy: null,
          proxyUnavailable: proxyUnavailable,
          proxyConfigured: true,
          relayDown: relayDown,
          releasesContainerProxy: false,
        );
    for (final unavailable in [false, true]) {
      for (final down in [false, true]) {
        expect(
          binding(proxyUnavailable: unavailable, relayDown: down).routeUnbound,
          unavailable || down,
          reason: 'proxyUnavailable: $unavailable, relayDown: $down',
        );
      }
    }
  });

  group('WEBEXT-021 an extension runs on its site\'s route as it moves', () {
    test('a proxy edited while the site has no webview stops its extensions, '
        'which start again on the new route', () async {
      final w = await world();
      final site = w.sites.models.first;
      await w.openSettings(site);
      expect(engine.running, contains(w.container(site)));

      await w.editSiteProxy(site, to: proxyAt('127.0.0.1:18081'));
      expect(engine.running, isNot(contains(w.container(site))),
          reason: 'it would run with no proxy, its route before the edit');

      await w.openSettings(site);
      expect(engine.routes[w.container(site)], 'http://127.0.0.1:18081');
    });

    test('a site with a webview keeps its extensions, which its webview '
        'built again moves onto the new route', () async {
      final w = await world();
      final site = w.sites.models.first;
      await w.build(site);
      await w.editSiteProxy(site, to: proxyAt('127.0.0.1:18082'));
      expect(engine.stopped, isEmpty,
          reason: 'a stop landing after the build would leave its page with '
              'none of them');
      expect(engine.running, contains(w.container(site)));
      expect(engine.routes[w.container(site)], 'http://127.0.0.1:18082');
    });

    test('a site moved to a route that cannot be bound yet runs no '
        'extension, its webview open or not', () async {
      final w = await world();
      final site = w.sites.models.first;
      await w.build(site);
      await w.editSiteProxy(site, to: proxyAt(unbindable));
      expect(engine.running, isNot(contains(w.container(site))),
          reason: 'its store still carries no proxy, the route from before');
      expect(await w.openSettings(site), isFalse);
      expect(engine.running, isNot(contains(w.container(site))));
    });

    test('an app-wide proxy edited stops the extensions of the sites with no '
        'webview that follow it', () async {
      final w = await world();
      final site = w.sites.models.first;
      await w.openSettings(site);
      await w.editAppProxy(proxyAt('127.0.0.1:18090'));
      expect(engine.running, isNot(contains(w.container(site))));
    });

    test('no seeded walk leaves an extension on another route', () async {
      for (var seed = 0; seed < 150; seed++) {
        final found = await walk(seed, steps: 24);
        expect(found, isNull, reason: found);
      }
    });

    for (final mistake in StopMistake.values) {
      test('the walks catch a stop that ${mistake.name}', () async {
        expect(await caught(mistake, seeds: 150), isNotNull,
            reason: 'no walk ran an extension off its route');
      });
    }
  });
}

/// One walk's sites, run by the network controller over [engine].
final class _World {
  _World({
    required this.sites,
    required this.network,
    required this.engine,
    required this.extension,
  });

  final SiteRuntime sites;
  final SiteNetworkController network;
  final FakeExtensionEngine engine;
  final WebExtensionId extension;

  ContainerName? container(WebViewModel site) =>
      site.boundContainerId(sites.isolation);

  /// The site's webview built, as the factory builds it: a proxy the
  /// container keeps from before is cleared first (PROXY-029), the binding
  /// noted, and the native settings the site's posture makes sent.
  Future<void> build(WebViewModel site) async {
    final c = container(site)!;
    site.webview = const SizedBox();
    final binding = site.storeBinding(sites.isolation);
    if (binding.releasesContainerProxy) {
      await ProxyManager().releaseContainerProxy(c);
    }
    ProxyManager.noteStoreProxy(c, proxy: binding.proxy);
    engine.built(
      c,
      settings: WebViewFactory.siteSettings(
        binding,
        posture: site.sitePosture(
          globalUserScripts: const <UserScriptConfig>[],
          isolation: sites.isolation,
        ),
        textZoom: 100,
        desktopMode: false,
      ),
    );
  }

  void unload(WebViewModel site) {
    site.webview = null;
    engine.tabs.remove(container(site));
  }

  /// [site]'s webview let go and built again, where it had one.
  Future<void> rebuild(WebViewModel site) async {
    if (site.webview == null) return;
    unload(site);
    await build(site);
  }

  Future<bool> openSettings(WebViewModel site) =>
      WebExtensionLibrary.instance.open(
        ExtensionPage.options,
        extension: extension,
        home: site.extensionHome(sites.isolation)!,
        store: site.storeBinding(sites.isolation),
      );

  /// The site's settings saved with [to], as the page runs it: the network
  /// controller first, then the webview let go and built again.
  Future<void> editSiteProxy(
    WebViewModel site, {
    required UserProxySettings to,
  }) async {
    site.proxySettings = to;
    await network.siteProxyChanging(site);
    await rebuild(site);
  }

  /// The app-wide proxy saved as [to]: every loaded webview let go and
  /// built again.
  Future<void> editAppProxy(UserProxySettings to) async {
    GlobalOutboundProxy.setInMemory(to);
    var letGo = false;
    await network.appProxyChanged(letGo: () => letGo = true);
    if (!letGo) return;
    for (final site in sites.models) {
      await rebuild(site);
    }
  }
}
