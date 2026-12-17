// What iOS does to the app's sockets while it is suspended, done on the
// macOS tier to a running tor.
//
// A phone that suspended the app with tor running came back with tor's
// control port and SOCKS port dead, and nothing in the process could reach
// tor or start another. The kernel defuncts a suspended app's sockets
// through `socket_defunct`, which spares a socket born SOF_NODEFUNCT, and
// every Unix-domain socket is (xnu bsd/kern/uipc_socket.c, socreate).
// `pid_shutdown_sockets` is the same call made on demand.
//
// Not a `flutter test`: the defunct takes every TCP socket the process owns,
// the VM service connection `flutter test` drives the app over included.
// The workflow builds this file as the Runner's entrypoint, runs the binary
// once per scenario (`WEBSPACE_TOR_PROBE`, see [_Scenario]; tor runs once
// per process), and reads the verdict off stderr (`[tor-suspend]` lines).

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/tor_bridges.dart';
import 'package:webspace/services/tor_service.dart';

/// xnu bsd/sys/proc.h and bsd/kern/syscalls.master.
const int _kDisconnectAll = 0x2;
const int _kSysPidShutdownSockets = 436;

final Uri _exitCheck = Uri.parse('https://check.torproject.org/api/ip');

/// What the suspension lands on. A bridge transport listens on loopback TCP
/// as tor does, so a suspension kills it too (BUG-013 attempts 14 and 16).
/// The bridge is the built-in meek_lite line: domain-fronted HTTPS, which a
/// CI runner reaches where snowflake's WebRTC may not.
enum _Scenario {
  /// No bridges, suspended once tor is up (BUG-013 attempt 11).
  listener('listener', bridges: false, midBootstrap: false),

  /// Bridges, suspended once tor is up: the reopen restarts the transport.
  bridgeUp('bridge-up', bridges: true, midBootstrap: false),

  /// Bridges, suspended while tor is still bootstrapping through them: the
  /// transport is renewed before tor can come up at all.
  bridgeBootstrap('bridge-bootstrap', bridges: true, midBootstrap: true);

  const _Scenario(this.wire, {required this.bridges, required this.midBootstrap});

  final String wire;
  final bool bridges;
  final bool midBootstrap;

  static _Scenario? fromEnvironment() {
    final asked = Platform.environment['WEBSPACE_TOR_PROBE'] ?? 'listener';
    for (final s in values) {
      if (s.wire == asked) return s;
    }
    return null;
  }
}

/// The plugin's line naming the transport's port, or what restarted it.
final RegExp _transportPortLine =
    RegExp(r'Pluggable transport \S+ (?:listening|started again) on port (\d+)');

int? _transportPort() {
  for (final e in LogService.instance.allEntriesMerged.reversed) {
    final port = _transportPortLine.firstMatch(e.message)?.group(1);
    if (port != null) return int.parse(port);
  }
  return null;
}

bool _logged(String text) =>
    LogService.instance.allEntriesMerged.any((e) => e.message.contains(text));

/// Whether anything accepts a connection on loopback [port].
Future<bool> _accepts(int port) async {
  try {
    final socket = await Socket.connect(InternetAddress.loopbackIPv4, port,
        timeout: const Duration(seconds: 3));
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

void _say(String message) => stderr.writeln('[tor-suspend] $message');

int _pid() => DynamicLibrary.process()
    .lookupFunction<Int32 Function(), int Function()>('getpid')();

int _errno() => DynamicLibrary.process()
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
        '__error')()
    .value;

/// `pid_shutdown_sockets(getpid(), DISCONNECT_ALL)`, as a result line.
String _defunctOwnSockets() {
  final libc = DynamicLibrary.process();
  final int rc;
  if (libc.providesSymbol('pid_shutdown_sockets')) {
    rc = libc.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
        'pid_shutdown_sockets')(_pid(), _kDisconnectAll);
  } else {
    rc = libc.lookupFunction<Int32 Function(Int32, VarArgs<(Int32, Int32)>),
        int Function(int, int, int)>('syscall')(
        _kSysPidShutdownSockets, _pid(), _kDisconnectAll);
  }
  return rc == 0 ? 'ok' : 'rc=$rc errno=${_errno()}';
}

/// A connected pair whose far end echoes, to tell a live socket from a
/// defunct one after the fact.
class _Pair {
  _Pair._(this.client, {required Stream<Uint8List> echoes}) : _echoes = echoes;

  final Socket client;
  final Stream<Uint8List> _echoes;

  static Future<_Pair> open(InternetAddress address,
      {required int port}) async {
    final server = await ServerSocket.bind(address, port);
    final accepted = server.first;
    final client = await Socket.connect(address, server.port);
    final far = await accepted;
    far
        .handleError((Object _) {}, test: (e) => e is SocketException)
        .listen(far.add, cancelOnError: true);
    return _Pair._(client, echoes: client.asBroadcastStream());
  }

  Future<bool> echoes() async {
    try {
      final back = _echoes.first.timeout(const Duration(seconds: 3));
      client.add(const [42]);
      await client.flush().timeout(const Duration(seconds: 3));
      return (await back).contains(42);
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } on StateError {
      // The socket closed before it echoed anything (Stream.first).
      return false;
    }
  }
}

/// Whether a SOCKS5 listener at [endpoint] answers a greeting.
Future<bool> _socksAnswers(String endpoint) async {
  final colon = endpoint.lastIndexOf(':');
  try {
    final socket = await Socket.connect(
      endpoint.substring(0, colon),
      int.parse(endpoint.substring(colon + 1)),
      timeout: const Duration(seconds: 3),
    );
    try {
      socket.add(const [5, 1, 0]);
      final reply = await socket.first.timeout(const Duration(seconds: 3));
      return reply.length >= 2 && reply[0] == 5 && reply[1] == 0;
    } finally {
      socket.destroy();
    }
  } on SocketException {
    return false;
  } on TimeoutException {
    return false;
  } on FormatException {
    // The endpoint's port is not a number.
    return false;
  } on StateError {
    // The listener closed before it answered (Stream.first).
    return false;
  }
}

/// A control connection of the probe's own: over tor's Unix socket where
/// the plugin gave it one, else over the TCP port it published.
class _Control {
  _Control._(
    this.kind, {
    required Socket socket,
    required StreamIterator<String> lines,
  })  : _socket = socket,
        _lines = lines;

  final String kind;
  final Socket _socket;
  final StreamIterator<String> _lines;

  static Future<_Control?> open() async {
    final tor = '${(await getApplicationCacheDirectory()).parent.path}/Tor';
    final status = await const MethodChannel('org.codeberg.theoden8.webspace/tor')
        .invokeMapMethod<String, Object?>('status');
    final unix = status?['controlSocket'];
    Socket socket;
    String kind;
    if (unix is String && await File(unix).exists()) {
      socket = await Socket.connect(
          InternetAddress(unix, type: InternetAddressType.unix), 0);
      kind = 'unix';
    } else {
      final port = RegExp(r'PORT=([\d.]+):(\d+)')
          .firstMatch(await File('$tor/controlport').readAsString());
      if (port == null) return null;
      socket = await Socket.connect(port[1]!, int.parse(port[2]!));
      kind = 'tcp';
    }
    final control = _Control._(kind,
        socket: socket,
        lines: StreamIterator(
            utf8.decoder.bind(socket).transform(const LineSplitter())));
    final cookie = await File('$tor/control_auth_cookie').readAsBytes();
    final hex = cookie.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return await control.answers('AUTHENTICATE $hex') ? control : null;
  }

  Future<bool> answers(String command) async {
    try {
      _socket.write('$command\r\n');
      while (await _lines.moveNext().timeout(const Duration(seconds: 5))) {
        final line = _lines.current;
        if (line.startsWith('250 ')) return true;
        if (!line.startsWith('250') && !line.startsWith('650')) return false;
      }
    } on TimeoutException {
      // Timed out: not an answer.
    } on SocketException {
      // The socket went away: not an answer.
    } on FormatException {
      // Not UTF-8: not an answer.
    }
    return false;
  }
}

Future<bool> _waitFor(bool Function() done, {required Duration budget}) async {
  final deadline = DateTime.now().add(budget);
  while (DateTime.now().isBefore(deadline)) {
    if (done()) return true;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  return done();
}

/// The address check.torproject.org saw a request through tor come from, or
/// why there is none: which step failed is the first thing a red run needs.
///
/// [dropped] is a connection that ended mid-request, which an exit can do on
/// a circuit tor built correctly.
Future<({String? ip, String detail, bool dropped})> _exitAddress(
    SiteId reason) async {
  final via = TorService.instance.socksFor(siteId: reason);
  if (via == null) return (ip: null, detail: 'no SOCKS route', dropped: false);
  final route = outboundHttp.clientFor(OutboundProxy.ofApp(via).resolved);
  if (route is! OutboundClientReady) {
    return (ip: null, detail: 'no client: $route', dropped: false);
  }
  final started = DateTime.now();
  String failed(String why) =>
      '$why after ${DateTime.now().difference(started).inSeconds}s';
  try {
    final response =
        await route.client.get(_exitCheck).timeout(const Duration(seconds: 90));
    if (response.statusCode != 200) {
      return (
          ip: null,
          detail: failed('HTTP ${response.statusCode}'),
          dropped: false);
    }
    final body = jsonDecode(response.body);
    final ip = body is Map<String, dynamic> ? body['IP'] : null;
    if (ip is! String) {
      return (
          ip: null,
          detail: failed('no IP in ${response.body}'),
          dropped: false);
    }
    if (body['IsTor'] != true) {
      return (ip: null, detail: 'not a Tor exit: $ip', dropped: false);
    }
    return (ip: ip, detail: ip, dropped: false);
  } on TimeoutException {
    return (ip: null, detail: failed('no answer'), dropped: false);
  } on SocksHandshakeFailure catch (e) {
    return (ip: null, detail: failed('SOCKS $e'), dropped: false);
  } on http.ClientException catch (e) {
    return (ip: null, detail: failed('$e'), dropped: true);
  } on TlsException catch (e) {
    return (ip: null, detail: failed('TLS $e'), dropped: true);
  } on FormatException catch (e) {
    return (
        ip: null,
        detail: failed('unreadable body: ${e.message}'),
        dropped: false);
  } finally {
    route.client.close();
  }
}

/// [_exitAddress], asked once more on a circuit of its own when the first
/// request's connection dropped. One dropped handshake says nothing about the
/// listener; two on different circuits do.
Future<({String? ip, String detail})> _exitAddressOnTwoCircuits(
    SiteId reason) async {
  final first = await _exitAddress(reason);
  if (!first.dropped) return (ip: first.ip, detail: first.detail);
  _say('the request dropped (${first.detail}); asking on another circuit');
  final again = await _exitAddress(SiteId('$reason-again'));
  return (
    ip: again.ip,
    detail: 'after a dropped request (${first.detail}): ${again.detail}',
  );
}

Future<bool> _run(_Scenario scenario) async {
  var ok = true;
  void check({required bool passed, required String what}) {
    _say('${passed ? 'ok' : 'FAIL'}: $what');
    if (!passed) ok = false;
  }

  _say('scenario: ${scenario.wire}');
  if (!TorService.instance.isAvailable) {
    check(passed: false, what: 'the Tor runtime is available on this build');
    return false;
  }
  if (scenario.bridges) {
    TorService.instance.setBridges(const TorBridgeConfig(
        enabled: true, transport: TorTransport.meekLite));
  }
  final reason = SiteId('suspend-probe');
  await TorService.instance.maybeStart(TorSiteHolder(reason));

  String? before;
  if (scenario.midBootstrap) {
    // Past the handshake through the transport, so tor holds connections
    // through it when they die, as the phone at 76% did.
    final midway = await _waitFor(() {
      final s = TorService.instance.status;
      return s is TorUp || (s is TorBootstrapping && s.percent >= 10);
    }, budget: const Duration(minutes: 4));
    final status = TorService.instance.status;
    check(
        passed: midway && status is TorBootstrapping,
        what: 'tor was caught mid-bootstrap ($status)');
    if (status is! TorBootstrapping) return false;
  } else {
    final up = await _waitFor(() => TorService.instance.status is TorUp,
        budget: const Duration(minutes: 4));
    check(passed: up, what: 'tor bootstrapped (${TorService.instance.status})');
    if (!up) return false;
    before = TorService.instance.socksEndpoint!;
    final exitBefore = await _exitAddressOnTwoCircuits(reason);
    check(
        passed: exitBefore.ip != null,
        what: 'a request through $before left from a Tor exit '
            '(${exitBefore.detail})');
  }
  final transportPort = scenario.bridges ? _transportPort() : null;
  if (scenario.bridges) {
    check(
        passed: transportPort != null,
        what: 'the bridge transport named its port ($transportPort)');
    if (transportPort == null) return false;
  }

  final tcp = await _Pair.open(InternetAddress.loopbackIPv4, port: 0);
  // sun_path is 104 bytes on macOS, and the sandbox's Caches directory plus
  // its bundle-id subdirectory is already past it; the container tmp is not.
  final unixPath = '${Directory.systemTemp.path}/ts.sock';
  if (await File(unixPath).exists()) await File(unixPath).delete();
  final unix = await _Pair.open(
      InternetAddress(unixPath, type: InternetAddressType.unix), port: 0);
  final control = await _Control.open();
  _say('control connection: ${control?.kind ?? 'none'}');

  var defunct = _defunctOwnSockets();
  if (defunct != 'ok') {
    // The sandbox may refuse the call; a root helper outside it is the
    // workflow's fallback, asked for here and waited on.
    _say('self defunct refused ($defunct); request-defunct pid=${_pid()}');
    final deadline = DateTime.now().add(const Duration(seconds: 60));
    var helped = false;
    while (!helped && DateTime.now().isBefore(deadline)) {
      helped = !await tcp.echoes();
      if (!helped) await Future<void>.delayed(const Duration(seconds: 1));
    }
    defunct = helped ? 'ok (root helper)' : 'no helper answered';
  }
  _say('defunct: $defunct');
  if (!defunct.startsWith('ok')) {
    check(passed: false, what: 'the process could have its sockets defuncted');
    return false;
  }

  final tcpAfter = await tcp.echoes();
  final unixAfter = await unix.echoes();
  _say('kernel: tcp=${tcpAfter ? 'alive' : 'dead'} '
      'unix=${unixAfter ? 'alive' : 'dead'}');
  check(
      passed: !tcpAfter,
      what: 'a loopback TCP connection died with the defunct');
  check(passed: unixAfter, what: 'a Unix-domain connection survived it');

  if (before != null) {
    final socksAfter = await _socksAnswers(before);
    _say('after defunct: SOCKS at $before answers=$socksAfter');
    check(
        passed: !socksAfter,
        what: 'tor\'s SOCKS listener died with the defunct');
  }
  if (transportPort != null) {
    check(
        passed: !await _accepts(transportPort),
        what: 'the bridge transport\'s listener on $transportPort died with '
            'the defunct');
  }
  if (control != null) {
    final answered = await control.answers('GETINFO version');
    _say('after defunct: ${control.kind} control connection answers=$answered');
  }

  // What the app sees on coming back from a suspension.
  WidgetsBinding.instance
    ..handleAppLifecycleStateChanged(AppLifecycleState.paused)
    ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);

  final recovered = await _waitFor(() {
    final endpoint = TorService.instance.socksEndpoint;
    return endpoint != null && endpoint != before;
  }, budget: Duration(minutes: scenario.midBootstrap ? 6 : 2));
  final after = TorService.instance.socksEndpoint;
  _say('after resume: status=${TorService.instance.status}');
  check(
      passed: recovered,
      what: 'tor published a new SOCKS listener after the resume');
  if (scenario.bridges) {
    final restarted = _transportPort();
    check(
        passed: restarted != null && restarted != transportPort,
        what: 'the bridge transport started again ($transportPort -> '
            '$restarted)');
  }
  if (scenario.midBootstrap) {
    check(
        passed: _logged('Bridge transport renewed'),
        what: 'tor was pointed at the new transport before it came up');
  }
  if (after != null) {
    check(
        passed: await _socksAnswers(after),
        what: 'the SOCKS listener at $after answers');
    final exitAfter = await _exitAddressOnTwoCircuits(reason);
    check(
        passed: exitAfter.ip != null,
        what:
            'a request through $after left from a Tor exit (${exitAfter.detail})');
  }
  // A connect attempted while DisableNetwork is set marks its guard failed
  // for a minute, so the runtime reports up and carries nothing. The one path
  // that tries it is a conflux leg relaunching (confluxEnabledValue).
  check(
      passed: !LogService.instance.allEntriesMerged.any((e) =>
          e.tag == 'TorLog' &&
          e.message.contains('Tried to open a socket with DisableNetwork set')),
      what: 'tor opened no socket while its network was off');
  return ok;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final scenario = _Scenario.fromEnvironment();
  if (scenario == null) {
    _say('verdict: FAILED (no scenario named '
        '"${Platform.environment['WEBSPACE_TOR_PROBE']}")');
    exit(2);
  }
  final watchdog = Timer(const Duration(minutes: 14), () {
    _say('verdict: FAILED (gave up after 14 minutes)');
    exit(2);
  });
  var ok = false;
  try {
    ok = await _run(scenario);
  } on IOException catch (e, stack) {
    _say('FAIL: $e\n$stack');
  } on PlatformException catch (e, stack) {
    _say('FAIL: $e\n$stack');
  } on MissingPluginException catch (e, stack) {
    _say('FAIL: $e\n$stack');
  } on MissingPlatformDirectoryException catch (e, stack) {
    _say('FAIL: $e\n$stack');
  } on FormatException catch (e, stack) {
    _say('FAIL: $e\n$stack');
  }
  watchdog.cancel();
  if (!ok) {
    for (final e in LogService.instance.allEntriesMerged
        .where((e) => e.tag == 'Tor' || e.tag == 'TorLog')) {
      _say('log [${e.tag}] ${e.message}');
    }
  }
  _say('verdict: ${ok ? 'recovered' : 'FAILED'}');
  exit(ok ? 0 : 1);
}
