// NOTIF-023: a notification site hidden behind another site keeps running.
//
// Flutter takes a webview it does not paint out of the window, and WebKit
// suspends a web view no window holds, its JavaScript with it. The server
// sends each hidden page one message after a wait and the page has to take it
// off its event stream itself. The wait outlasts the five minutes after which
// the app once reloaded each of them (NOTIF-006), and the page is loaded once.
//
// `Quiet` is the same page with notifications off. What it does is printed and
// not asserted: whether an engine suspends it is the engine's to decide, and
// the line says whether the wait was long enough to tell the two apart.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/main.dart' as app;
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';

import 'fixture_server.dart';
import 'helpers/ui.dart';

const _hiddenFor = Duration(minutes: 6);

/// Reports each message with how many of its one-second beats ran.
String _page(String name) => '''<!doctype html>
<html><head><meta charset="utf-8"><title>$name</title></head>
<body><p>$name page</p>
<script>
var beats = 0;
fetch('/ran?site=$name');
setInterval(function () { beats += 1; }, 1000);
var events = new EventSource('/events?site=$name');
events.onmessage = function () {
  fetch('/seen?site=$name&beats=' + beats);
};
</script></body></html>''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  late Timer keepAlive;
  final streams = <String, List<HttpResponse>>{};
  // Documents whose script ran, not requests: the app reads a home page's
  // markup for its icon too.
  final loads = <String, int>{};
  final beats = <String, int>{};

  void log(String m) {
    // ignore: avoid_print
    print('[offscreen-notification] $m');
  }

  void send(String text, {required HttpResponse to}) {
    to.write(text);
    unawaited(to.flush().catchError((Object _) {},
        test: (e) => e is SocketException || e is HttpException));
  }

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    listenFixture(server, onEvent: (req) {
      final site = req.uri.queryParameters['site'] ?? '';
      switch (req.uri.path) {
        case '/events':
          final res = req.response
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream')
            ..headers.set('Cache-Control', 'no-store');
          send(': open\n\n', to: res);
          (streams[site] ??= []).add(res);
        case '/ran':
          loads[site] = (loads[site] ?? 0) + 1;
          req.response.statusCode = HttpStatus.noContent;
          unawaited(req.response.close());
        case '/seen':
          beats[site] = int.parse(req.uri.queryParameters['beats']!);
          req.response.statusCode = HttpStatus.noContent;
          unawaited(req.response.close());
        case '/Quiet' || '/Chat' || '/Plain':
          req.response
            ..headers.contentType = ContentType.html
            ..write(_page(req.uri.path.substring(1)));
          unawaited(req.response.close());
        default:
          req.response.statusCode = HttpStatus.notFound;
          unawaited(req.response.close());
      }
    });
    // As chat servers do, so no idle timeout ends a stream.
    keepAlive = Timer.periodic(const Duration(seconds: 15), (_) {
      for (final s in streams.values.expand((s) => s)) {
        send(': ping\n\n', to: s);
      }
    });

    isDemoMode = true;
    WebViewModel site(String name, {bool notifications = false}) =>
        WebViewModel(
          siteId: SiteId('offscreen-${name.toLowerCase()}'),
          initUrl: 'http://127.0.0.1:${server.port}/$name',
          name: name,
          notificationsEnabled: notifications,
        );
    SharedPreferences.setMockInitialValues({
      ...siteDrawerPrefs,
      'webViewModels': [
        for (final s in [
          site('Quiet'),
          site('Chat', notifications: true),
          site('Plain'),
        ])
          jsonEncode(s.toJson()),
      ],
    });
  });

  tearDownAll(() async {
    keepAlive.cancel();
    await server.close(force: true);
  });

  testWidgets(
      'NOTIF-006 NOTIF-023 a notification site behind another site takes a message '
      'minutes later, with no reload', (tester) async {
    app.main();
    final all = find.byKey(const ValueKey(WebspaceId.all));
    await pumpUntilFound(tester, finder: all);
    // The launch's entry cover takes a tap made before it lifts.
    final opened = DateTime.now().add(const Duration(seconds: 60));
    while (find.text('Quiet').evaluate().isEmpty &&
        DateTime.now().isBefore(opened)) {
      if (all.evaluate().isNotEmpty) await tester.tap(all, warnIfMissed: false);
      await pumpFor(tester, total: const Duration(seconds: 2));
    }

    Future<void> open(String name) async {
      if (name != 'Quiet') await openSiteDrawer(tester);
      await tapSite(tester, siteName: name);
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      while (streams[name] == null && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
      }
      expect(streams[name], isNotNull,
          reason: '$name should open its event stream');
      await pumpFor(tester, total: const Duration(seconds: 2));
      log('$name is on screen');
    }

    await open('Quiet');
    await open('Chat');
    await open('Plain');

    await tester.runAsync(() => Future<void>.delayed(_hiddenFor));

    for (final name in ['Chat', 'Quiet']) {
      for (final s in streams[name]!) {
        send('data: hello\n\n', to: s);
      }
    }
    final wait = RealWait(log: log);
    final chat = await wait(tester,
        done: () => beats['Chat'] != null, label: 'Chat takes the message');
    await wait(tester,
        done: () => beats['Quiet'] != null,
        label: 'control: Quiet takes the message',
        timeout: const Duration(seconds: 10));
    log('hidden ${_hiddenFor.inSeconds}s: beats $beats, loads $loads');

    expect(chat, isTrue,
        reason: 'the hidden notification site did not take the message');
    expect(loads['Chat'], 1, reason: 'a reload stood in for the live page');
    // Engines may slow a hidden page's timers; a stopped page has none.
    expect(beats['Chat'], greaterThan(_hiddenFor.inSeconds ~/ 60),
        reason: 'the page was stopped while hidden and woken by the message');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
