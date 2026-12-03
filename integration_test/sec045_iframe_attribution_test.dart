// SEC-045 regression: a JS bridge handler call is attributed to the calling
// frame's own origin, from the engine, never to the top document's (the
// embedding site's) origin. A cross-origin iframe inside a site must not be
// able to act as the site: PageHandlers.requesterOf reads the frame origin
// from the plugin's bridge preamble, and the fork sources that preamble from
// the engine (Android: an internal WebMessageListener delivers sourceOrigin
// and isMainFrame to onPostMessage; Linux: the bridge is injected
// main-frame-only, so a subframe has no bridge at all).
//
// What this test proves, on the real engine, per tier:
//   - the main frame (the site's own origin) reaches the bridge and is
//     attributed `own` -- so the bridge is functional, not broken;
//   - a cross-origin iframe is NEVER attributed the site's own origin or
//     `own` standing: on Android it is attributed its own origin with
//     `embedded` standing (so the grant store withholds the site's grant,
//     CAM-014 / LOC-011); on Linux it cannot call the bridge at all
//     (fail-closed by absence), which the iframe reports as a missing bridge.
//
// Scope and limits: this locks the attribution + denial path the app-side
// Requester type consumes. It does not forge the preamble; a black-box forge
// probe (lab.md S2) is future work, and the engine-origin guarantee itself is
// the fork's transport design, trusted here per lab.md section 7.
//
// Runs on the Linux WPE desktop loop automatically and on the Android
// emulator tier (scripts/run_android_integration_tests.sh). Skipped where the
// native bridge under test is not present.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/frame_origin.dart';
import 'package:webspace/services/page_handlers.dart';
import 'package:webspace/services/site_origins.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/settings/site_ids.dart';

import 'bare_site.dart';
import 'fixture_server.dart';

/// Only where the native bridge this test probes exists. The macOS/iOS WKWebView
/// bridge is already frame-sourced (message.frameInfo) and is covered elsewhere.
final _applies = hostIsAndroid || hostIsLinux;

/// The top document (the site's own origin). It self-calls the probe handler and
/// collects the iframe's result, posted across the origin boundary.
String _topPage(String frameUrl) => '''
<!doctype html><html><head><meta charset="utf-8">
<script>
  window.__sec = {};
  window.addEventListener('message', function(e) {
    if (e.data && e.data.__sec) window.__sec.frame = e.data.payload;
  });
  (function call() {
    var n = 0;
    (function go() {
      n++;
      var fiw = window.flutter_inappwebview;
      if (!fiw || !fiw.callHandler) {
        if (n < 40) return setTimeout(go, 150);
        window.__sec.top = { error: 'no-bridge' };
        return;
      }
      fiw.callHandler('secProbe').then(function(r) {
        if (r == null) {
          if (n < 40) return setTimeout(go, 150);
          window.__sec.top = { error: 'no-handler' };
          return;
        }
        window.__sec.top = (typeof r === 'string') ? JSON.parse(r) : r;
      }).catch(function(e) { window.__sec.top = { error: String(e) }; });
    })();
  })();
</script></head><body>
<iframe src="$frameUrl" style="width:100%;height:50vh;border:0"></iframe>
</body></html>''';

/// The cross-origin iframe. It tries the probe handler and tells its parent what
/// it got: on Android its own origin with `embedded` standing; on Linux nothing,
/// because the bridge is not injected into a subframe.
String _framePage() => '''
<!doctype html><html><head><meta charset="utf-8">
<script>
  (function () {
    var n = 0;
    function report(p) { try { parent.postMessage({ __sec: true, payload: p }, '*'); } catch (e) {} }
    (function go() {
      n++;
      var fiw = window.flutter_inappwebview;
      if (!fiw || !fiw.callHandler) {
        if (n < 40) return setTimeout(go, 150);
        return report({ error: 'no-bridge' });
      }
      fiw.callHandler('secProbe').then(function(r) {
        if (r == null) {
          if (n < 40) return setTimeout(go, 150);
          return report({ error: 'no-handler' });
        }
        report((typeof r === 'string') ? JSON.parse(r) : r);
      }).catch(function(e) { report({ error: String(e) }); });
    })();
  })();
</script></head><body>cross-origin frame</body></html>''';

const _probeJs = 'JSON.stringify(window.__sec || {})';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer siteServer; // origin A: the site's own top document
  late HttpServer frameServer; // origin B: the cross-origin iframe
  late String topUrl;
  late String frameUrl;
  late String originA;
  late String originB;

  void serve(HttpServer on, {required String Function() html}) =>
      listenFixture(on, onEvent: (request) {
        request.response
          ..headers.contentType = ContentType.html
          ..write(html());
        unawaited(request.response.close());
      });

  setUpAll(() async {
    if (!_applies) return;
    await bareSetUp();
    siteServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    frameServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // dart:io sends X-Frame-Options: SAMEORIGIN by default. The header that
    // decides whether the cross-origin frame renders is on the *embedded*
    // document (frameServer); without stripping it Chromium refuses the frame
    // and its script never runs.
    siteServer.defaultResponseHeaders.removeAll('x-frame-options');
    frameServer.defaultResponseHeaders.removeAll('x-frame-options');
    topUrl = 'http://127.0.0.1:${siteServer.port}/site';
    frameUrl = 'http://127.0.0.1:${frameServer.port}/framed';
    originA = 'http://127.0.0.1:${siteServer.port}';
    originB = 'http://127.0.0.1:${frameServer.port}';
    serve(siteServer, html: () => _topPage(frameUrl));
    serve(frameServer, html: _framePage);
  });

  tearDownAll(() async {
    if (!_applies) return;
    await siteServer.close(force: true);
    await frameServer.close(force: true);
  });

  testWidgets('a cross-origin iframe is never attributed the site origin (SEC-045)',
      (tester) async {
    WebViewController? controller;
    final config = WebViewConfig(
      cacheFirst: false,
      hooks: bareHooks(),
      key: ValueKey(topUrl),
      posture: barePosture(topUrl, siteId: SiteId('sec045')),
      initialUrl: topUrl,
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: WebViewFactory.createWebView(
          config: config,
          onControllerCreated: (c) {
            controller = c;
            // The probe runs the production attribution path on the engine's
            // own frame identity, and returns it verbatim for the assertion.
            c.nativeController.addJavaScriptHandler(
              handlerName: 'secProbe',
              callback: (inapp.JavaScriptHandlerFunctionData data) async {
                final Requester from = await PageHandlers.requesterOf(
                  c.nativeController,
                  config: config,
                  frame: data,
                );
                // A JSON string, not a Map: the Linux WPE bridge returns a
                // Dart map to JS as an empty object, so the handler encodes
                // and the page parses.
                return jsonEncode({
                  'origin': from.origin.toString(),
                  'standing': from.standing.name,
                });
              },
            );
          },
        ),
      ),
    ));

    // A live webview answers only while the real async loop runs, so every
    // probe is awaited inside tester.runAsync (never pumpAndSettle).
    Future<Map<String, dynamic>?> probe() async {
      Map<String, dynamic>? out;
      await tester.runAsync(() async {
        try {
          final raw = await controller
              ?.evaluateJavascriptReturning(_probeJs)
              .timeout(const Duration(seconds: 5));
          if (raw == null) return;
          final decoded = jsonDecode(raw is String ? raw : '$raw');
          if (decoded is Map<String, dynamic>) out = decoded;
        } on TimeoutException {
          // The bridge is not up yet; the caller asks again.
        } on FormatException {
          // Not the probe's JSON yet.
        }
      });
      return out;
    }

    Map<String, dynamic> sec = const {};
    final deadline = DateTime.now().add(const Duration(seconds: 90));
    while (DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 500)));
      await tester.pump();
      final state = await probe();
      if (state != null) {
        sec = state;
        if (sec.containsKey('top') && sec.containsKey('frame')) break;
      }
    }

    final top = sec['top'];
    final frame = sec['frame'];

    // The bridge must work for the site's own main frame, or the test proves
    // nothing by the iframe being denied.
    expect(top, isA<Map>(), reason: 'the top document never reached the bridge: $sec');
    expect((top as Map)['standing'], 'own',
        reason: 'the site\'s own main frame must be attributed own: $top');
    expect(top['origin'], originA,
        reason: 'the main frame\'s origin must be the site\'s: $top');

    // The iframe reported something (its call resolved, or it found no bridge).
    expect(frame, isA<Map>(),
        reason: 'the cross-origin iframe never reported back: $sec');
    final f = frame as Map;

    // The core SEC-045 invariant, on every tier: the iframe is never the site.
    expect(f['standing'], isNot('own'),
        reason: 'a cross-origin iframe must never be attributed own standing: $f');
    if (f.containsKey('origin')) {
      expect(f['origin'], isNot(originA),
          reason: 'a cross-origin iframe must never be attributed the site origin: $f');
    }

    if (f.containsKey('error')) {
      // Fail-closed by absence: Linux injects the bridge main-frame-only, so a
      // subframe has no callHandler. (An Android WebView without
      // WEB_MESSAGE_LISTENER falls back to the same main-frame-only bridge.)
      expect(f['error'], anyOf('no-bridge', 'no-handler'),
          reason: 'unexpected iframe bridge error: $f');
    } else {
      // Authoritative attribution (Android WebMessageListener): the iframe is
      // attributed its own origin, embedded, so the site's grant is withheld.
      expect(f['origin'], originB,
          reason: 'the iframe must be attributed its own origin: $f');
      expect(f['standing'], Standing.embedded.name,
          reason: 'a cross-origin iframe in the site must be embedded, not own: $f');
    }
  }, skip: !_applies, timeout: const Timeout(Duration(minutes: 3)));
}
