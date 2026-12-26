import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/bounded_inflate.dart';
import 'package:webspace/services/download_payload.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/url_host.dart';
import 'package:webspace/settings/proxy.dart';

export 'package:webspace/services/download_payload.dart';

/// Fetches an HTTP(S) URL with optional forwarded cookies and user-agent,
/// returning the response body as bytes plus a derived filename. I/O goes
/// through an injectable [http.Client] so tests can supply a fake.
///
/// When [proxy] is provided, the client routes through it via the global
/// [outboundHttp] factory (HTTP/HTTPS via dart:io's findProxy, SOCKS5 via
/// the socks5_proxy package's TCP tunnel). If the proxy address is
/// malformed, [fetch] throws [DownloadException] rather than fall back to
/// direct, which would leak the device IP.
class DownloadEngine {
  /// Redirect hops followed before the download is refused.
  static const int maxRedirects = 5;

  /// The client the download runs on, from the outbound seam on [proxy]'s
  /// route with the body as sent: dart:io's decoding strips the
  /// Content-Length, which would leave the progress ring indeterminate
  /// even where the server knows the size, so [fetch] decodes. Blocked
  /// where the route cannot be honoured, and [fetch] refuses before
  /// anything is sent.
  final OutboundClient _transport;
  final int _maxBytes;

  /// The route is direct, so no overlay name is reachable on it.
  final bool _direct;

  DownloadEngine({
    http.Client? client,
    required OutboundProxy proxy,
    int maxBytes = DownloadPayload.defaultMaxBytes,
  }) : this._(route: proxy.resolved, client: client, maxBytes: maxBytes);

  DownloadEngine._({
    required ProxyRoute route,
    required http.Client? client,
    required int maxBytes,
  })  : _transport = client != null
            ? OutboundClientReady(client)
            : outboundHttp.clientFor(route, encoding: BodyEncoding.asSent),
        _direct = client == null && route.type == ProxyType.DEFAULT,
        _maxBytes = maxBytes;

  /// Drain [response] so its connection returns to the pool. Its status has
  /// already decided what happens next, so a failure here changes nothing.
  static Future<void> _discard(http.StreamedResponse response) async {
    try {
      await response.stream.drain<void>();
    } on http.ClientException {
      // Nothing to report; see above.
    } on IOException {
      // Nothing to report; see above.
    } on FormatException {
      // Nothing to report; see above.
    }
  }

  /// Fetch [url], following up to [maxRedirects] redirects by hand.
  ///
  /// `dart:io` copies every header of the previous request onto a
  /// `Location` target with no origin comparison, so an authenticated
  /// download that 302s to another host would carry the site's session
  /// cookie (HttpOnly included), `referer` and UA there (DL-007). Each hop
  /// instead recomputes the cookie header: through [cookieHeaderFor] (the
  /// site's jar, asked for the new URL) when the caller supplies it,
  /// otherwise [cookieHeader] only while the hop stays on the first URL's
  /// origin. The referer is dropped on an origin change, and an https to
  /// http hop is refused outright.
  Future<DownloadResult> fetch({
    required String url,
    String? cookieHeader,
    Future<String?> Function(Uri url)? cookieHeaderFor,
    String? userAgent,
    String? referer,
    String? suggestedFilename,
    String? mimeTypeHint,
    void Function(int bytesDone, {required int? bytesTotal})? onProgress,
  }) async {
    final http.Client client;
    switch (_transport) {
      case OutboundClientBlocked(:final reason):
        throw DownloadException(reason);
      case OutboundClientReady(client: final ready):
        client = ready;
    }
    final uri = _fetchable(Uri.tryParse(url), raw: url);

    // Many download servers use Referer for hotlink protection; without
    // one they may 302 to an error page or stream HTML with no
    // Content-Length, which makes the progress ring spin indeterminately.
    // Only forward http(s) referers so we don't leak data: / file: URLs.
    var hopReferer = referer != null &&
            (referer.startsWith('http://') || referer.startsWith('https://'))
        ? referer
        : null;
    var current = uri;
    var hops = 0;
    http.StreamedResponse response;
    while (true) {
      final request = http.Request('GET', current)..followRedirects = false;
      final String? cookie;
      if (hops == 0) {
        cookie = cookieHeader;
      } else if (cookieHeaderFor != null) {
        cookie = await cookieHeaderFor(current);
      } else {
        cookie = _sameOrigin(current, b: uri) ? cookieHeader : null;
      }
      if (cookie != null && cookie.isNotEmpty) {
        request.headers['cookie'] = cookie;
      }
      if (userAgent != null && userAgent.isNotEmpty) {
        request.headers['user-agent'] = userAgent;
      }
      if (hopReferer != null) {
        request.headers['referer'] = hopReferer;
      }
      try {
        response = await client.send(request);
      } on http.ClientException catch (e) {
        throw DownloadException('Network error: $e');
      } on IOException catch (e) {
        throw DownloadException('Network error: $e');
      } on FormatException catch (e) {
        throw DownloadException('Network error: $e');
      }
      if (!_isRedirect(response.statusCode)) break;
      final location = response.headers['location'];
      await _discard(response);
      if (location == null || location.isEmpty) {
        throw DownloadException('HTTP ${response.statusCode}');
      }
      if (++hops > maxRedirects) {
        throw DownloadException('Too many redirects');
      }
      final reference = Uri.tryParse(location);
      final next = _fetchable(
          reference == null ? null : current.resolveUri(reference),
          raw: location);
      if (current.scheme == 'https' && next.scheme == 'http') {
        throw DownloadException('Redirect downgrades https to http');
      }
      if (!_sameOrigin(next, b: current)) hopReferer = null;
      current = next;
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      await _discard(response);
      throw DownloadException('HTTP ${response.statusCode}');
    }

    final total = response.contentLength;
    if (total != null && total > _maxBytes) {
      await _discard(response);
      throw DownloadException('Download exceeds size limit');
    }
    onProgress?.call(0, bytesTotal: total);

    final chunks = <List<int>>[];
    var done = 0;
    try {
      await for (final chunk in response.stream) {
        done += chunk.length;
        if (done > _maxBytes) {
          throw DownloadException('Download exceeds size limit');
        }
        chunks.add(chunk);
        onProgress?.call(done, bytesTotal: total);
      }
    } on DownloadException {
      rethrow;
    } on http.ClientException catch (e) {
      throw DownloadException('Network error: $e');
    } on IOException catch (e) {
      throw DownloadException('Network error: $e');
    } on FormatException catch (e) {
      throw DownloadException('Network error: $e');
    }

    final bytesReceived = Uint8List(done);
    var offset = 0;
    for (final c in chunks) {
      bytesReceived.setRange(offset, offset + c.length, c);
      offset += c.length;
    }

    // The client left a compressed body as sent (BodyEncoding.asSent), so
    // progress above counted wire bytes against Content-Length; decode now
    // so the save-to-disk path writes usable files.
    final encoding =
        response.headers['content-encoding']?.trim().toLowerCase();
    final Uint8List bytes;
    try {
      bytes = switch (encoding) {
        'gzip' ||
        'x-gzip' =>
          _inflateBounded(hostGzipDecoder, compressed: bytesReceived),
        'deflate' =>
          _inflateBounded(hostZlibDecoder, compressed: bytesReceived),
        _ => bytesReceived,
      };
    } on FormatException catch (e) {
      throw DownloadException('Decompression failed: ${e.message}');
    }

    final contentType = response.headers['content-type'];
    final mime = contentType == null
        ? mimeTypeHint
        : DownloadPayload.parseMime(contentType);

    return DownloadResult(
      bytes: bytes,
      filename: DownloadPayload.deriveFilename(
        suggested: suggestedFilename,
        url: url,
        mimeType: mime,
      ),
      mimeType: mime,
    );
  }

  /// [target], parsed from [raw], when the client can request it: an http(s)
  /// URL with a host. dart:io refuses any other with an ArgumentError
  /// (`_http/http_impl.dart:2983-2990`), which would leave the download
  /// running forever. Asked of every hop, so a redirect to an overlay name
  /// on a direct route is refused before its name reaches the device's
  /// resolver (LEAK-016).
  Uri _fetchable(Uri? target, {required String raw}) {
    if (target == null) throw DownloadException('Invalid URL: $raw');
    if (target.scheme != 'http' && target.scheme != 'https') {
      throw DownloadException('Unsupported scheme: ${target.scheme}');
    }
    if (target.host.isEmpty) throw DownloadException('No host in URL: $raw');
    if (_direct) {
      if (Host(target.host).overlay case final overlay?) {
        throw DownloadException('${overlay.what} is reached only through '
            '${overlay.router} or a proxy: $raw');
      }
    }
    return target;
  }

  static bool _isRedirect(int status) =>
      status == 301 || status == 302 || status == 303 || status == 307 ||
      status == 308;

  static bool _sameOrigin(Uri a, {required Uri b}) =>
      a.scheme == b.scheme && a.host == b.host && a.port == b.port;

  /// [compressed] inflated through [codec], or a [DownloadException] once
  /// the output passes [_maxBytes].
  Uint8List _inflateBounded(Converter<List<int>, List<int>> codec, {
      required Uint8List compressed}) =>
      inflateBounded(codec, compressed: compressed, limit: _maxBytes) ??
      (throw DownloadException('Download exceeds size limit'));
}
