// Per-site storage isolation on Linux (platform-support PLATFORM-003): each
// container is its own WebKitNetworkSession, so what one site stores is not
// there for another site on the same origin, while two webviews of one
// container share it. Pane A writes a cookie, localStorage, an IndexedDB
// record, a cached response and a service worker; pane B, in another container
// on the same origin, must find none of them; pane C, in A's container, must
// find every one, so a test that read nothing anywhere cannot pass.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/container_native.dart';

import 'fixture_server.dart';

const _page = '<!doctype html><title>iso</title><body>iso</body>';

const _serviceWorker = "self.addEventListener('fetch', () => {});";

/// Writes every store this test reads and answers what the writes left.
const _write = '''
localStorage.setItem('iso', 'a');
await new Promise((resolve, reject) => {
  const open = indexedDB.open('iso', 1);
  open.onupgradeneeded = () => open.result.createObjectStore('kv');
  open.onerror = () => reject(open.error);
  open.onsuccess = () => {
    const tx = open.result.transaction('kv', 'readwrite');
    tx.objectStore('kv').put('a', 'iso');
    tx.oncomplete = () => { open.result.close(); resolve(); };
    tx.onerror = () => reject(tx.error);
  };
});
await (await fetch('/cached.js')).text();
await navigator.serviceWorker.register('/sw.js');
await navigator.serviceWorker.ready;
return JSON.stringify(await readStores());
''';

/// What a page finds of the stores [_write] fills, as one JSON object.
const _readStores = '''
async function readStores() {
  const idb = await new Promise((resolve, reject) => {
    const open = indexedDB.open('iso', 1);
    open.onupgradeneeded = () => open.result.createObjectStore('kv');
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const get = open.result.transaction('kv').objectStore('kv').get('iso');
      get.onsuccess = () => { open.result.close(); resolve(get.result ?? null); };
      get.onerror = () => reject(get.error);
    };
  });
  await (await fetch('/cached.js')).text();
  return {
    cookie: document.cookie,
    local: localStorage.getItem('iso'),
    idb,
    workers: (await navigator.serviceWorker.getRegistrations()).length,
  };
}
''';

const _read = 'return JSON.stringify(await readStores());';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  void log(String m) {
    // ignore: avoid_print
    print('[container-isolation] $m');
  }

  late HttpServer server;
  final cookieOf = <String, String?>{};
  var cachedFetches = 0;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    Future<void> answer(HttpRequest request) async {
      final path = request.uri.path;
      final response = request.response;
      switch (path) {
        case '/cached.js':
          cachedFetches++;
          response.headers
            ..contentType = ContentType('text', 'javascript')
            ..set(HttpHeaders.cacheControlHeader, 'public, max-age=3600');
          response.write('// cached');
        case '/sw.js':
          response.headers.contentType = ContentType('text', 'javascript');
          response.write(_serviceWorker);
        default:
          cookieOf[path] = request.headers.value(HttpHeaders.cookieHeader);
          if (path == '/a') {
            response.headers.add(HttpHeaders.setCookieHeader, 'iso=a; Path=/');
          }
          response.headers.contentType = ContentType.html;
          response.write(_page);
      }
      await response.close();
    }

    listenFixture(server, onEvent: (request) => unawaited(answer(request)));
  });

  tearDownAll(() => server.close(force: true));

  testWidgets(
      'PLATFORM-003: a site on Linux keeps its cookies, storage, cache and '
      'workers in its own container', (tester) async {
    if (!hostIsLinux) {
      markTestSkipped('PLATFORM-003 is the Linux WPE container path');
      return;
    }
    expect(await ContainerNative.instance.isSupported(), isTrue,
        reason: 'every WPE build the fork targets has containers');

    final controllers = <String, inapp.InAppWebViewController>{};
    final loaded = <String>{};
    final origin = 'http://127.0.0.1:${server.port}';

    Widget pane(String name, {required String container}) => SizedBox(
          width: 240,
          height: 120,
          child: inapp.InAppWebView(
            key: ValueKey('iso-$name'),
            initialUrlRequest:
                inapp.URLRequest(url: inapp.WebUri('$origin/$name')),
            initialSettings: inapp.InAppWebViewSettings(
              containerId: container,
              cacheEnabled: true,
            ),
            onWebViewCreated: (c) => controllers[name] = c,
            onLoadStop: (_, _) => loaded.add(name),
          ),
        );

    Future<void> waitLoaded(Set<String> names) async {
      final deadline = DateTime.now().add(const Duration(seconds: 30));
      while (!loaded.containsAll(names)) {
        if (DateTime.now().isAfter(deadline)) {
          fail('timed out loading ${names.difference(loaded)}');
        }
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    Future<Map<String, Object?>> run(String name, {required String body}) async {
      Object? value;
      await tester.runAsync(() async {
        final result = await controllers[name]!
            .callAsyncJavaScript(functionBody: '$_readStores\n$body')
            .timeout(const Duration(seconds: 20));
        expect(result?.error, isNull, reason: '$name: ${result?.error}');
        value = result?.value;
      });
      final decoded = jsonDecode('$value');
      if (decoded is! Map<String, Object?>) fail('$name answered $value');
      log('$name: $decoded');
      return decoded;
    }

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [pane('a', container: 'ws-iso-a')]),
      ),
    ));
    await waitLoaded({'a'});
    final wrote = await run('a', body: _write);
    expect(wrote, {'cookie': 'iso=a', 'local': 'a', 'idb': 'a', 'workers': 1},
        reason: 'site A could not fill its own stores, so nothing below '
            'would mean anything');
    final fetchesAfterA = cachedFetches;

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(children: [
          pane('a', container: 'ws-iso-a'),
          pane('b', container: 'ws-iso-b'),
          pane('c', container: 'ws-iso-a'),
        ]),
      ),
    ));
    await waitLoaded({'a', 'b', 'c'});

    final sameContainer = await run('c', body: _read);
    expect(cookieOf['/c'], 'iso=a',
        reason: 'a webview of the same container must send its cookie');
    expect(sameContainer,
        {'cookie': 'iso=a', 'local': 'a', 'idb': 'a', 'workers': 1},
        reason: 'a webview of the same container must find its stores');

    final fetchesBeforeB = cachedFetches;
    final otherContainer = await run('b', body: _read);
    expect(cookieOf['/b'], isNull,
        reason: 'site B sent site A\'s cookie to the shared origin');
    expect(otherContainer,
        {'cookie': '', 'local': null, 'idb': null, 'workers': 0},
        reason: 'site B found what site A stored');
    expect(cachedFetches, fetchesBeforeB + 1,
        reason: 'site B was served site A\'s cached response '
            '(fetches: after A $fetchesAfterA, before B $fetchesBeforeB, '
            'after B $cachedFetches)');
  });
}
