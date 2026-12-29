import 'dart:async';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/network_sign_in.dart';

/// SharedPreferences key holding the encoded trusted-cert pin list.
/// Never rides a settings backup (BACKUP-010, TLS-007).
const String kTrustedHostsKey = 'trustedHosts';

/// One pinned (host, port, sha256) triple. Pinning the cert fingerprint
/// (not just the host) means the user gets re-prompted if the cert is
/// rotated or substituted, matching desktop-browser exception semantics.
@immutable
class TrustedHostEntry {
  final String host;
  final int port;
  final String sha256Hex;

  const TrustedHostEntry({
    required this.host,
    required this.port,
    required this.sha256Hex,
  });

  static const String _sep = '|';

  /// [sha256Hex] as the user compares it: upper case, in colon-separated
  /// pairs, a lone last digit kept as its own group.
  static String displayed(String sha256Hex) {
    final upper = sha256Hex.toUpperCase();
    return [
      for (var i = 0; i < upper.length; i += 2)
        upper.substring(i, i + 1 < upper.length ? i + 2 : i + 1),
    ].join(':');
  }

  String encode() => '$host$_sep$port$_sep$sha256Hex';

  static TrustedHostEntry? decode(String raw) {
    final parts = raw.split(_sep);
    if (parts.length != 3) return null;
    final port = int.tryParse(parts[1]);
    if (port == null || parts[0].isEmpty || parts[2].isEmpty) return null;
    return TrustedHostEntry(host: parts[0], port: port, sha256Hex: parts[2]);
  }

  @override
  bool operator ==(Object other) =>
      other is TrustedHostEntry &&
      other.host == host &&
      other.port == port &&
      other.sha256Hex == sha256Hex;

  @override
  int get hashCode => Object.hash(host, port, sha256Hex);
}

/// Trust list for self-signed / otherwise-untrusted TLS certificates.
///
/// The webview's `onReceivedServerTrustAuthRequest` and the Dart-side
/// `HttpClient.badCertificateCallback` both consult this list before
/// proceeding. New entries are added only after the user explicitly
/// approves the cert in a prompt — there is no API to silently trust a
/// host. Removing an entry forces the prompt to re-appear next visit.
class TrustedHostsService {
  TrustedHostsService._();
  static final TrustedHostsService instance = TrustedHostsService._();

  final Map<String, String> _byHostPort = <String, String>{};
  bool _initialized = false;

  /// Fires after every successful [trust] call with the newly-pinned
  /// entry. Listeners use this to retro-actively retry work that
  /// `HttpClient.badCertificateCallback` rejected before the trust
  /// decision existed — most notably the favicon fetch, which kicks
  /// off when a site is first added and dies with
  /// `CERTIFICATE_VERIFY_FAILED` before the user has had a chance to
  /// approve. Broadcast so multiple listeners can coexist.
  final StreamController<TrustedHostEntry> _trustController =
      StreamController<TrustedHostEntry>.broadcast();
  Stream<TrustedHostEntry> get trustChanges => _trustController.stream;

  /// Fires after every successful [untrust] or [clear] call. The host
  /// page's webview manager subscribes so revoking a pin while the
  /// site is already rendered forces a fresh navigation, exposing the
  /// no-longer-trusted state instead of leaving the previously-loaded
  /// DOM in place.
  final StreamController<TrustedHostEntry> _untrustController =
      StreamController<TrustedHostEntry>.broadcast();
  Stream<TrustedHostEntry> get untrustChanges => _untrustController.stream;

  Future<TrustedHostsLoaded> initialize() async {
    await _load();
    return TrustedHostsLoaded._(this);
  }

  Future<void> _load() async {
    if (_initialized) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(kTrustedHostsKey) ?? const <String>[];
    _byHostPort.clear();
    final migrated = <TrustedHostEntry>[];
    for (final s in raw) {
      final entry = TrustedHostEntry.decode(s);
      if (entry == null) continue;
      // Earlier builds stored `(host, -1, fp)` on Android when the
      // platform surfaced `NSURLProtectionSpace.port = -1` and the
      // trust handler's `??` fallback didn't fire. Rewrite to the
      // protocol default (443) so dart:io `badCertificateCallback`,
      // which always sees the real socket port, can match.
      if (entry.port <= 0) {
        final fixed = TrustedHostEntry(
          host: entry.host,
          port: 443,
          sha256Hex: entry.sha256Hex,
        );
        _byHostPort[_key(fixed.host, port: fixed.port)] = fixed.sha256Hex;
        migrated.add(fixed);
      } else {
        _byHostPort[_key(entry.host, port: entry.port)] = entry.sha256Hex;
      }
    }
    if (migrated.isNotEmpty) {
      await _persist();
      // Surface migrated pins on the trustChanges stream so listeners
      // (e.g. IconService's favicon invalidator) can retro-fetch
      // resources that previously failed against the wrong port key.
      // Schedule for the next tick so subscribers wired immediately
      // after `initialize()` returns still observe these events.
      scheduleMicrotask(() {
        for (final entry in migrated) {
          _trustController.add(entry);
        }
      });
    }
    _initialized = true;
  }

  /// Whether (host, port) is pinned and the supplied cert fingerprint
  /// matches. A null [fingerprint] is treated as "no proof" and rejected
  /// — every caller has access to the cert via the platform callback,
  /// so a null here is a bug, not a fallback.
  bool isTrusted({
    required String host,
    required int port,
    required String? fingerprint,
  }) {
    if (fingerprint == null) return false;
    final pinned = _byHostPort[_key(host, port: port)];
    return pinned != null && pinned.toLowerCase() == fingerprint.toLowerCase();
  }

  /// Whether a rejected certificate is let through on its pin: [isTrusted],
  /// unless the OS last reported a captive portal, whose certificate a pin
  /// for the host does not answer for (TLS-012). Every client that honours a
  /// pin asks here.
  bool honours({
    required String host,
    required int port,
    required String? fingerprint,
  }) =>
      !NetworkSignIn.instance.portalReported &&
      isTrusted(host: host, port: port, fingerprint: fingerprint);

  Future<void> trust({
    required String host,
    required int port,
    required String fingerprint,
  }) async {
    final normalized = fingerprint.toLowerCase();
    _byHostPort[_key(host, port: port)] = normalized;
    await _persist();
    _trustController.add(TrustedHostEntry(
      host: host,
      port: port,
      sha256Hex: normalized,
    ));
  }

  Future<void> untrust({required String host, required int port}) async {
    final removed = _byHostPort.remove(_key(host, port: port));
    if (removed != null) {
      await _persist();
      LogTag.tls.debug(
          'untrust($host:$port) removed pin; emitting on untrustChanges',
          sensitive: true);
      _untrustController.add(TrustedHostEntry(
        host: host,
        port: port,
        sha256Hex: removed,
      ));
    } else {
      LogTag.tls.debug('untrust($host:$port) no-op (no matching pin); '
          'in-memory keys: ${_byHostPort.keys.toList()}', sensitive: true);
    }
  }

  /// Drop every pinned entry. Used by the one-shot migration in
  /// `main.dart`, the settings UI, and tests.
  Future<void> clear() async {
    final snapshot = all();
    _byHostPort.clear();
    await _persist();
    for (final entry in snapshot) {
      _untrustController.add(entry);
    }
  }

  List<TrustedHostEntry> all() {
    final out = <TrustedHostEntry>[];
    for (final entry in _byHostPort.entries) {
      final i = entry.key.indexOf(':');
      if (i <= 0) continue;
      final host = entry.key.substring(0, i);
      final port = int.tryParse(entry.key.substring(i + 1));
      if (port == null) continue;
      out.add(TrustedHostEntry(host: host, port: port, sha256Hex: entry.value));
    }
    return out;
  }

  /// SHA-256 fingerprint (lowercase hex) of an InAppWebView SSL cert, or
  /// null if the platform did not surface the DER bytes (some Linux/WPE
  /// builds, very old Android). When null, the prompt path still works
  /// but the trust decision can't be persisted with a fingerprint.
  static String? fingerprintFromInappCertificate(inapp.SslCertificate? cert) {
    final der = cert?.x509Certificate?.encoded;
    if (der == null || der.isEmpty) return null;
    return sha256.convert(der).toString();
  }

  String _key(String host, {required int port}) =>
      '${host.toLowerCase()}:$port';

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    final entries = all().map((e) => e.encode()).toList();
    await prefs.setStringList(kTrustedHostsKey, entries);
  }

  /// Re-hydrate from the SharedPreferences value carried by a settings
  /// import. Unlike [initialize], this overwrites the in-memory state.
  @visibleForTesting
  Future<void> reloadFromPrefs() async {
    _initialized = false;
    await initialize();
  }
}

/// [TrustedHostsService] once [TrustedHostsService.initialize] has run,
/// which alone makes one: startup work that rewrites the pins takes this.
extension type const TrustedHostsLoaded._(TrustedHostsService _service)
    implements TrustedHostsService {
  /// The trust prompt's first release (5ef1174) intercepted every TLS
  /// handshake on iOS/macOS, and users pinned leaf fingerprints for dozens of
  /// valid public CA sites. Cleared once; a legitimate self-signed pin is
  /// prompted for again on the next visit.
  Future<void> resetOnceForOsDefault() async {
    final prefs = await SharedPreferences.getInstance();
    const resetKey = 'trustedHostsResetForOsDefaultV1';
    if (prefs.getBool(resetKey) ?? false) return;
    await clear();
    await prefs.setBool(resetKey, true);
  }
}
