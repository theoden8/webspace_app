import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview_macos/flutter_inappwebview_macos.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/platform/apple_os_floor.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/global_outbound_proxy.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/web_extension_attach_engine.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_native.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/webview_proxy.dart'
    show PlatformInfo, ProxyManager;
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/extension_packages.dart';
import 'helpers/fake_extension_engine.dart';
import 'helpers/fake_extension_folders.dart';
import 'helpers/isolations.dart';

ExtensionPackage _package({required String name}) =>
    switch (readExtensionPackage(sampleZip(manifest: {
      'name': name,
      'permissions': ['storage'],
    }))) {
      final ExtensionPackage package => package,
      PackageRefused(:final why) => fail('refused: $why'),
    };

const ExtensionReport _clean = (
  problems: [],
  hasOptionsPage: true,
  hasAction: true,
  loadsHere: true,
);

final _library = WebExtensionLibrary.instance;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeExtensionFolders disk;
  late FakeExtensionEngine engine;

  /// The library as the next launch reads it.
  Future<void> relaunch() async {
    _library.debugReset();
    await _library.initialize(folders: disk, engine: engine);
    await pumpEventQueue();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    debugHostRunsWebExtensions = true;
    DeveloperModeService.instance.debugSet(on: true);
    disk = FakeExtensionFolders();
    engine = FakeExtensionEngine()..anyFolder = _clean;
    await relaunch();
  });

  tearDown(() {
    debugHostRunsWebExtensions = null;
    DeveloperModeService.instance.debugSet(on: false);
  });

  WebViewModel site(
    String url, {
    required Set<WebExtensionId> on,
    bool incognito = false,
  }) => WebViewModel(
    initUrl: url,
    incognito: incognito,
    webExtensionChoices: {for (final id in on) id: true},
  );

  group('WEBEXT-003 what WebKit reports of an extension is on its entry', () {
    test('it is read on import and again at each launch', () async {
      engine.anyFolder = (
        problems: ['Unsupported manifest entry: sidebar_action'],
        hasOptionsPage: false,
        hasAction: true,
        loadsHere: true,
      );
      final entry = await _library.add(_package(name: 'Sample'));
      expect(
        _library.reports.value[entry.id]?.problems,
        ['Unsupported manifest entry: sidebar_action'],
      );

      engine.reports[disk.folderOf(entry.id)] = _clean;
      await relaunch();
      expect(_library.reports.value[entry.id], _clean);
      expect(engine.inspected, [disk.folderOf(entry.id), disk.folderOf(entry.id)]);
    });

    test('an extension WebKit reads nothing of is still offered', () async {
      engine.anyFolder = null;
      final entry = await _library.add(_package(name: 'Sample'));
      expect(_library.reports.value, isEmpty);
      final plan = site('https://mail.example.com/', on: {entry.id})
          .extensionPlan;
      expect(plan, isA<AttachExtensions>());
    });
  });

  group('WEBEXT-003 an extension WebKit does not load here runs nowhere', () {
    /// On iPhone and iPad WebKit refuses an extension whose background
    /// stays loaded, though it reads it. A site that switched one on
    /// attached it anyway and offered its pages, which never opened.
    test('no site attaches it and none of its pages is offered', () async {
      engine.anyFolder = (
        problems: ['Invalid `persistent` manifest entry.'],
        hasOptionsPage: true,
        hasAction: true,
        loadsHere: false,
      );
      final refused = await _library.add(_package(name: 'Refused'));
      engine.anyFolder = _clean;
      final runs = await _library.add(_package(name: 'Runs'));
      expect(_library.loadsHere(refused.id), isFalse);

      final home = site(
        'https://mail.example.com/',
        on: {refused.id, runs.id},
      ).extensionHome(fakeContainers())!;
      expect([for (final load in home.plan.loads) load.id], [runs.id]);
      for (final page in ExtensionPage.values) {
        expect([
          for (final e in _library.offering(page, home: home)) e.name,
        ], ['Runs']);
      }
      expect(
        site('https://mail.example.com/', on: {refused.id}).extensionPlan,
        isA<NoExtensions>(),
      );
    });
  });

  group('WEBEXT-003 an extension the app ended reading runs nowhere', () {
    /// On a 2014 Intel Mac, WebKit's report of AdNauseam ended the app, and
    /// every launch read it again, so the app ended at every launch.
    test('it is not read again at that version, and an update is', () async {
      engine.endsTheApp = true;
      unawaited(_library.add(_package(name: 'Ends')));
      await pumpEventQueue();
      final ends = _library.installed.value.single.entry;

      engine = FakeExtensionEngine()..anyFolder = _clean;
      await relaunch();
      expect(engine.inspected, isEmpty);
      expect(_library.loadsHere(ends.id), isFalse);
      expect(
        site('https://mail.example.com/', on: {ends.id}).extensionPlan,
        isA<NoExtensions>(),
      );

      await relaunch();
      expect(engine.inspected, isEmpty, reason: 'still not read next launch');

      final v2 = switch (readExtensionPackage(sampleZip(manifest: {
        'name': 'Ends',
        'version': '2.0',
        'permissions': ['storage'],
      }))) {
        final ExtensionPackage package => package,
        PackageRefused(:final why) => fail('refused: $why'),
      };
      await _library.install(ends.id, package: v2);
      expect(engine.inspected, [disk.folderOf(ends.id)]);
      expect(_library.loadsHere(ends.id), isTrue);
    });
  });

  group('WEBEXT-020 what goes wrong running an extension can be seen', () {
    test('what WebKit reports is logged under its name, in memory only',
        () async {
      LogService.instance.resetForTest();
      final entry = await _library.add(_package(name: 'Blocker'));
      const refused = 'asked for a tab at https://other.example/, which only '
          'opens for its own pages';
      engine.problemsSent.add((extension: entry.id, message: refused));
      await pumpEventQueue();
      expect(
        [for (final e in LogService.instance.sensitiveEntries) e.message],
        ['Blocker: $refused'],
      );
      expect(
        [for (final e in LogService.instance.entries) e.message],
        everyElement(isNot(startsWith('Blocker'))),
      );
    });

    test('in developer mode Web Inspector may inspect them', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final plan = site(
        'https://mail.example.com/',
        on: {entry.id},
      ).extensionPlan;
      expect(nativeExtensions(plan)?.inspectable, isTrue);
      DeveloperModeService.instance.debugSet(on: false);
      expect(nativeExtensions(plan)?.inspectable, isFalse);
    });
  });

  group('an extension\'s pages open within its site', () {
    test('a site offers the pages WebKit reports of what it runs', () async {
      final both = await _library.add(_package(name: 'Both'));
      engine.anyFolder = (
        problems: [],
        hasOptionsPage: true,
        hasAction: false,
        loadsHere: true,
      );
      final options = await _library.add(_package(name: 'Options'));
      final off = await _library.add(_package(name: 'Off'));
      final home = site(
        'https://mail.example.com/',
        on: {both.id, options.id},
      ).extensionHome(fakeContainers())!;
      expect(
        [for (final e in _library.offering(ExtensionPage.options, home: home))
          e.name],
        ['Both', 'Options'],
      );
      expect(
        [for (final e in _library.offering(ExtensionPage.action, home: home))
          e.name],
        ['Both'],
      );
      expect(
        _library.offering(ExtensionPage.options, home: home),
        isNot(contains(predicate<WebExtensionEntry>((e) => e.id == off.id))),
      );
    });

    test('a page opens in the site\'s own container, with its plan', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final mail = site('https://mail.example.com/', on: {entry.id});
      final home = mail.extensionHome(fakeContainers())!;
      expect(home.container, mail.boundContainerId(fakeContainers()));
      expect(
        await _library.open(
          ExtensionPage.options,
          extension: entry.id,
          home: home,
          store: mail.storeBinding(fakeContainers()),
        ),
        isTrue,
      );
      expect(engine.shown.single.page, ExtensionPage.options);
      expect(engine.shown.single.home.plan.loads.single.id, entry.id);
    });

    test('a site whose extensions keep nothing opens none of their pages',
        () async {
      final entry = await _library.add(_package(name: 'Sample'));
      expect(
        site('https://mail.example.com/', on: {entry.id}, incognito: true)
            .extensionHome(fakeContainers()),
        isNull,
        reason: 'an incognito site\'s extensions keep nothing',
      );
      expect(
        site('https://mail.example.com/', on: {entry.id})
            .extensionHome(fakeSharedJar()),
        isNull,
        reason: 'the shared jar has no container to keep it in',
      );
      expect(
        site('https://mail.example.com/', on: const {})
            .extensionHome(fakeContainers()),
        isNull,
      );
    });
  });

  group('WEBEXT-008 an extension\'s tab at a web page opens only as a page '
      'of the site on screen', () {
    test('a page the site claims opens; another site\'s, an extension the '
        'webview does not run, and a site not on screen are refused', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final other = await _library.add(_package(name: 'Other'));
      final mail = site('https://mail.example.com/', on: {entry.id});
      final live = mail.extensionHome(fakeContainers())!;
      final news = site('https://news.example.org/', on: {entry.id})
          .extensionHome(fakeContainers())!;
      TabRefusal? ask(
        WebExtensionId extension, {
        required String url,
        required ExtensionHome? shown,
        ExtensionHome? from,
      }) =>
          refuseTab(
            (
              extension: extension,
              container: (from ?? live).container,
              url: Uri.parse(url),
            ),
            live: shown,
            claimsPage: mail.matchesSiteClaim(url),
          );

      expect(ask(entry.id, url: 'https://mail.example.com/help', shown: live),
          isNull);
      expect(ask(entry.id, url: 'https://other.example/', shown: live),
          TabRefusal.notTheSitesPage);
      expect(ask(other.id, url: 'https://mail.example.com/help', shown: live),
          TabRefusal.notRunning);
      expect(
          ask(entry.id,
              url: 'https://mail.example.com/help', shown: live, from: news),
          TabRefusal.otherSite);
      expect(ask(entry.id, url: 'https://mail.example.com/help', shown: null),
          TabRefusal.otherSite);
    });

    test('the app answers through the library, and with no one to answer '
        'every request is refused', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final home =
          site('https://mail.example.com/', on: {entry.id})
              .extensionHome(fakeContainers())!;
      final url = Uri.parse('https://mail.example.com/help');
      Future<bool> ask() =>
          engine.askForTab(entry.id, container: home.container, url: url);

      expect(await ask(), isFalse);
      final asked = <ExtensionTabRequest>[];
      _library.answerTabRequests((request) async {
        asked.add(request);
        return true;
      });
      expect(await ask(), isTrue);
      expect(asked.single,
          (extension: entry.id, container: home.container, url: url));
      _library.answerTabRequests(null);
      expect(await ask(), isFalse);
    });
  });

  test('WEBEXT-008 where no extension runs, the app\'s answer never reaches '
      'the engine, which there may not exist (the designer web app)', () {
    debugHostRunsWebExtensions = false;
    _library.answerTabRequests((request) async => true);
    expect(engine.tabHandler, isNull);
  });

  group('WEBEXT-021 an extension starts on its site\'s route', () {
    const proxyChannel = MethodChannel(
      'com.pichillilorenzo/flutter_inappwebview_proxycontroller',
    );
    final cleared = <Object?>[];

    setUp(() async {
      // Apple's ProxyController, which clears a container's proxy by name.
      MacOSInAppWebViewPlatform.registerWith();
      cleared.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(proxyChannel, (call) async {
        if (call.method == 'clearProxyOverride') cleared.add(call.arguments);
        return null;
      });
      await PlatformInfo.initialize();
      ProxyManager.pinBindingForTest(ProxyBinding.perSite);
      GlobalOutboundProxy.setInMemory(
          UserProxySettings(type: ProxyType.DEFAULT));
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(proxyChannel, null);
      ProxyManager.pinBindingForTest(null);
      GlobalOutboundProxy.setInMemory(
          UserProxySettings(type: ProxyType.DEFAULT));
    });

    WebViewModel proxied(
      UserProxySettings proxy, {
      required Set<WebExtensionId> on,
    }) => WebViewModel(
      initUrl: 'https://mail.example.com/',
      proxySettings: proxy,
      webExtensionChoices: {for (final id in on) id: true},
    );

    Future<bool> openOptions(
      WebViewModel site, {
      required WebExtensionEntry entry,
    }) =>
        _library.open(
          ExtensionPage.options,
          extension: entry.id,
          home: site.extensionHome(fakeContainers())!,
          store: site.storeBinding(fakeContainers()),
        );

    // The rule each row's page must reach the engine with, written from the
    // row's settings rather than through the binding the open reads.
    final rows = <({
      String name,
      UserProxySettings site,
      UserProxySettings app,
      String? rule,
    })>[
      (
        name: 'the site\'s own HTTP proxy',
        site: UserProxySettings(type: ProxyType.HTTP, address: '127.0.0.1:18081'),
        app: UserProxySettings(type: ProxyType.HTTP, address: '127.0.0.1:18090'),
        rule: 'http://127.0.0.1:18081',
      ),
      (
        name: 'the site\'s own SOCKS5 proxy',
        site: UserProxySettings(type: ProxyType.SOCKS5, address: '127.0.0.1:19050'),
        app: UserProxySettings(type: ProxyType.DEFAULT),
        rule: 'socks5://127.0.0.1:19050',
      ),
      (
        name: 'a site that follows the app-wide proxy',
        site: UserProxySettings(type: ProxyType.DEFAULT),
        app: UserProxySettings(type: ProxyType.HTTP, address: '127.0.0.1:18090'),
        rule: 'http://127.0.0.1:18090',
      ),
      (
        name: 'a site with no proxy anywhere',
        site: UserProxySettings(type: ProxyType.DEFAULT),
        app: UserProxySettings(type: ProxyType.DEFAULT),
        rule: null,
      ),
    ];
    for (final row in rows) {
      test('${row.name}: its page and its start take that route', () async {
        GlobalOutboundProxy.setInMemory(row.app);
        final entry = await _library.add(_package(name: 'Sample'));
        expect(await openOptions(proxied(row.site, on: {entry.id}), entry: entry),
            isTrue);
        final rules = engine.shown.single.proxy?.proxyRules;
        expect(rules?.map((r) => r.url).toList(),
            row.rule == null ? isNull : [row.rule]);
      });
    }

    test('a proxy the site expects but cannot bind opens no page, rather '
        'than start the extension direct (SEC-009)', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final site = proxied(
        UserProxySettings(type: ProxyType.HTTP, address: 'not a proxy'),
        on: {entry.id},
      );
      expect(await openOptions(site, entry: entry), isFalse);
      expect(engine.shown, isEmpty);
    });

    test('a proxy the container still carries from before is cleared before '
        'the page opens with none (PROXY-029)', () async {
      final entry = await _library.add(_package(name: 'Sample'));
      final site = proxied(
        UserProxySettings(type: ProxyType.HTTP, address: '127.0.0.1:18081'),
        on: {entry.id},
      );
      expect(await openOptions(site, entry: entry), isTrue);
      expect(cleared, isEmpty);

      site.proxySettings = UserProxySettings(type: ProxyType.DEFAULT);
      expect(await openOptions(site, entry: entry), isTrue);
      expect(cleared, hasLength(1),
          reason: 'the container kept the proxy the site gave up');
      expect(engine.shown.last.proxy, isNull);
    });
  });

  group('WEBEXT-002 removing an extension deletes it everywhere', () {
    test('its files and its data on both sites go, and it runs on neither',
        () async {
      final gone = await _library.add(_package(name: 'Gone'));
      final kept = await _library.add(_package(name: 'Kept'));
      final mail = site('https://mail.example.com/', on: {gone.id, kept.id});
      final docs = site('https://docs.example.org/', on: {gone.id});
      for (final s in [mail, docs]) {
        await _library.open(
          ExtensionPage.options,
          extension: gone.id,
          home: s.extensionHome(fakeContainers())!,
          store: s.storeBinding(fakeContainers()),
        );
      }
      await _library.open(
        ExtensionPage.options,
        extension: kept.id,
        home: mail.extensionHome(fakeContainers())!,
        store: mail.storeBinding(fakeContainers()),
      );
      expect(engine.stored.values.where((ids) => ids.contains(gone.id)),
          hasLength(2));

      await _library.remove(gone.id);
      expect(
        engine.stored.values.where((ids) => ids.contains(gone.id)),
        isEmpty,
      );
      expect(engine.stored[mail.boundContainerId(fakeContainers())], {kept.id});
      expect(disk.folders.keys, [kept.id]);
      expect(_library.reports.value.keys, [kept.id]);
      expect(
        (mail.extensionPlan as AttachExtensions).loads.map((l) => l.id),
        [kept.id],
      );
      expect(docs.extensionPlan, isA<NoExtensions>());
    });
  });
}
