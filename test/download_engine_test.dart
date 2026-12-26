import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/download_engine.dart';

import 'helpers/fake_outbound.dart';

void main() {
  group('DownloadPayload.buildCookieHeader', () {
    test('returns null for empty input', () {
      expect(DownloadPayload.buildCookieHeader(const []), isNull);
    });

    test('joins name=value pairs with "; "', () {
      final header = DownloadPayload.buildCookieHeader([
        const MapEntry('sessionid', 'abc123'),
        const MapEntry('theme', 'dark'),
      ]);
      expect(header, 'sessionid=abc123; theme=dark');
    });

    test('preserves insertion order', () {
      final header = DownloadPayload.buildCookieHeader([
        const MapEntry('b', '2'),
        const MapEntry('a', '1'),
      ]);
      expect(header, 'b=2; a=1');
    });
  });

  group('DownloadPayload.deriveFilename', () {
    test('suggested name wins over URL and mime', () {
      final name = DownloadPayload.deriveFilename(
        suggested: 'report.pdf',
        url: 'https://example.com/path/something.bin',
        mimeType: 'application/zip',
      );
      expect(name, 'report.pdf');
    });

    test('falls back to last path segment when no suggestion', () {
      final name = DownloadPayload.deriveFilename(
        suggested: null,
        url: 'https://example.com/files/budget%202026.xlsx',
      );
      expect(name, 'budget 2026.xlsx');
    });

    test('skips trailing empty segments from trailing slash', () {
      final name = DownloadPayload.deriveFilename(
        suggested: '',
        url: 'https://example.com/path/foo.txt/',
      );
      expect(name, 'foo.txt');
    });

    test('falls back to download.<ext> from mime when URL has no filename',
        () {
      final name = DownloadPayload.deriveFilename(
        suggested: null,
        url: 'https://example.com/',
        mimeType: 'application/pdf',
      );
      expect(name, 'download.pdf');
    });

    test('generic download when nothing is known', () {
      final name = DownloadPayload.deriveFilename(
        suggested: null,
        url: 'https://example.com/',
      );
      expect(name, 'download');
    });

    test('sanitizes path separators', () {
      expect(
        DownloadPayload.deriveFilename(
          suggested: '../../etc/passwd',
          url: 'https://example.com/',
        ),
        '.._.._etc_passwd',
      );
      expect(
        DownloadPayload.deriveFilename(
          suggested: r'..\..\win.ini',
          url: 'https://example.com/',
        ),
        r'.._.._win.ini',
      );
    });

    test('strips bidi overrides that fake an extension', () {
      // U+202E reverses the rendered tail: the raw name ends in .exe but a
      // save dialog draws "invoiceexe.png". Path separators and C0 controls
      // were already stripped; these reorder without introducing either.
      expect(
        DownloadPayload.deriveFilename(
          suggested: 'invoice\u202Egnp.exe',
          url: 'https://example.com/',
        ),
        'invoicegnp.exe',
      );
      // Isolates (U+2066..U+2069) and the LRM/RLM marks do the same job.
      expect(
        DownloadPayload.deriveFilename(
          suggested: 'photo\u2067\u202Egpj.apk\u2069',
          url: 'https://example.com/',
        ),
        'photogpj.apk',
      );
      expect(
        DownloadPayload.deriveFilename(
          suggested: 'a\u200eb\u200fc.pdf',
          url: 'https://example.com/',
        ),
        'abc.pdf',
      );
    });

    test('strips control characters', () {
      final name = DownloadPayload.deriveFilename(
        suggested: 'file\x00\x01.pdf',
        url: 'https://example.com/',
      );
      expect(name, 'file.pdf');
    });
  });

  group('DownloadEngine.fetch', () {
    test('forwards cookie and user-agent headers', () async {
      Map<String, String>? capturedHeaders;
      final client = MockClient((request) async {
        capturedHeaders = request.headers;
        return http.Response('hello', 200,
            headers: {'content-type': 'text/plain'});
      });

      final engine = DownloadEngine(client: client, proxy: OutboundProxy.app);
      await engine.fetch(
        url: 'https://example.com/f.txt',
        cookieHeader: 'sid=xyz; theme=dark',
        userAgent: 'TestAgent/1.0',
      );

      expect(capturedHeaders?['cookie'], 'sid=xyz; theme=dark');
      expect(capturedHeaders?['user-agent'], 'TestAgent/1.0');
    });

    test('forwards http/https referer when supplied', () async {
      Map<String, String>? capturedHeaders;
      final client = MockClient((request) async {
        capturedHeaders = request.headers;
        return http.Response('ok', 200);
      });
      await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/file',
        referer: 'https://example.com/page',
      );
      expect(capturedHeaders?['referer'], 'https://example.com/page');
    });

    test('drops non-http referer to avoid leaking data:/file: URLs',
        () async {
      Map<String, String>? capturedHeaders;
      final client = MockClient((request) async {
        capturedHeaders = request.headers;
        return http.Response('ok', 200);
      });
      await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/file',
        referer: 'data:text/html,hello',
      );
      expect(capturedHeaders?.containsKey('referer'), isFalse);
    });

    test('does not send cookie header when none supplied', () async {
      Map<String, String>? capturedHeaders;
      final client = MockClient((request) async {
        capturedHeaders = request.headers;
        return http.Response('x', 200);
      });
      await DownloadEngine(client: client, proxy: OutboundProxy.app)
          .fetch(url: 'https://example.com/f');
      expect(capturedHeaders, isNotNull);
      expect(capturedHeaders!.containsKey('cookie'), isFalse);
    });

    test('returns bytes and parsed mime', () async {
      final body = Uint8List.fromList(utf8.encode('pdf-bytes'));
      final client = MockClient((request) async => http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/pdf; charset=binary'},
          ));

      final result = await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/doc.pdf',
      );

      expect(result.bytes, body);
      expect(result.mimeType, 'application/pdf');
      expect(result.filename, 'doc.pdf');
    });

    test('throws on non-2xx status', () async {
      final client = MockClient(
          (request) async => http.Response('not found', 404));
      expect(
        () => DownloadEngine(client: client, proxy: OutboundProxy.app)
            .fetch(url: 'https://example.com/missing'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('404'))),
      );
    });

    test('throws on network error', () async {
      final client = MockClient((request) async =>
          throw http.ClientException('Connection refused', request.url));
      expect(
        () => DownloadEngine(client: client, proxy: OutboundProxy.app)
            .fetch(url: 'https://example.com/x'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('Network error'))),
      );
    });

    test('rejects non-http schemes before any I/O', () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('', 200);
      });
      expect(
        () => DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(url: 'blob:abc'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('Unsupported scheme'))),
      );
      // Ensure the client was never called.
      await Future<void>.delayed(Duration.zero);
      expect(called, isFalse);
    });

    test('suggestedFilename wins over URL-derived name', () async {
      final client = MockClient((_) async => http.Response('ok', 200));
      final result = await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/opaque?x=1',
        suggestedFilename: 'invoice.pdf',
      );
      expect(result.filename, 'invoice.pdf');
    });

    test('streams progress callbacks with known total', () async {
      final payload = Uint8List.fromList(List<int>.filled(1024, 42));
      final client = MockClient.streaming((request, bodyStream) async {
        Stream<List<int>> chunks() async* {
          yield payload.sublist(0, 256);
          yield payload.sublist(256, 512);
          yield payload.sublist(512, 1024);
        }
        return http.StreamedResponse(
          chunks(),
          200,
          contentLength: payload.length,
          headers: {'content-type': 'application/octet-stream'},
        );
      });

      final events = <(int, int?)>[];
      final result = await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/big.bin',
        onProgress: (done, {required bytesTotal}) =>
            events.add((done, bytesTotal)),
      );

      expect(result.bytes, payload);
      // First event is initial (0, total); last event is full.
      expect(events.first, (0, 1024));
      expect(events.last, (1024, 1024));
      // Monotonic non-decreasing done.
      for (var i = 1; i < events.length; i++) {
        expect(events[i].$1 >= events[i - 1].$1, isTrue);
      }
    });

    test('decompresses gzip-encoded response bodies', () async {
      final plain = utf8.encode('hello gzipped world');
      final compressed = Uint8List.fromList(gzip.encode(plain));
      final client = MockClient((request) async => http.Response.bytes(
            compressed,
            200,
            headers: {
              'content-type': 'text/plain',
              'content-encoding': 'gzip',
              'content-length': '${compressed.length}',
            },
          ));
      final result =
          await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(url: 'https://x/f.txt');
      expect(utf8.decode(result.bytes), 'hello gzipped world');
    });

    test('decompresses deflate-encoded response bodies', () async {
      final plain = utf8.encode('hello deflated');
      final compressed = Uint8List.fromList(zlib.encode(plain));
      final client = MockClient((request) async => http.Response.bytes(
            compressed,
            200,
            headers: {
              'content-type': 'text/plain',
              'content-encoding': 'deflate',
            },
          ));
      final result =
          await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(url: 'https://x/f.txt');
      expect(utf8.decode(result.bytes), 'hello deflated');
    });

    test('passes through uncompressed bodies unchanged', () async {
      final body = Uint8List.fromList([1, 2, 3, 4, 5]);
      final client = MockClient((request) async => http.Response.bytes(
            body,
            200,
            headers: {'content-type': 'application/octet-stream'},
          ));
      final result =
          await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(url: 'https://x/f');
      expect(result.bytes, body);
    });

    test('rejects up front when Content-Length exceeds maxBytes', () async {
      var streamed = false;
      final client = MockClient.streaming((request, bodyStream) async {
        streamed = true;
        return http.StreamedResponse(
          Stream<List<int>>.value(List<int>.filled(10, 0)),
          200,
          contentLength: 1000000,
        );
      });
      await expectLater(
        DownloadEngine(client: client, maxBytes: 1024, proxy: OutboundProxy.app)
            .fetch(url: 'https://x/big.bin'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('size limit'))),
      );
      // Body was never consumed into memory.
      expect(streamed, isTrue);
    });

    test('aborts a chunked stream once it grows past maxBytes', () async {
      final client = MockClient.streaming((request, bodyStream) async {
        Stream<List<int>> chunks() async* {
          for (var i = 0; i < 100; i++) {
            yield List<int>.filled(512, 7);
          }
        }
        // No Content-Length: the up-front guard can't fire, so the
        // streaming accumulator must be what stops it.
        return http.StreamedResponse(chunks(), 200);
      });
      await expectLater(
        DownloadEngine(client: client, maxBytes: 1024, proxy: OutboundProxy.app)
            .fetch(url: 'https://x/stream'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('size limit'))),
      );
    });

    test('rejects a gzip decompression bomb over maxBytes', () async {
      // ~1 MB of zeros gzips to a couple KB; with a 64 KB ceiling the
      // decoder must bail before the inflated body materializes.
      final bomb = Uint8List.fromList(List<int>.filled(1024 * 1024, 0));
      final compressed = Uint8List.fromList(gzip.encode(bomb));
      final client = MockClient((request) async => http.Response.bytes(
            compressed,
            200,
            headers: {
              'content-type': 'application/octet-stream',
              'content-encoding': 'gzip',
              'content-length': '${compressed.length}',
            },
          ));
      await expectLater(
        DownloadEngine(client: client, maxBytes: 64 * 1024, proxy: OutboundProxy.app)
            .fetch(url: 'https://x/bomb'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('size limit'))),
      );
    });

    test('streams progress with unknown total (no Content-Length)', () async {
      final client = MockClient.streaming((request, bodyStream) async {
        Stream<List<int>> chunks() async* {
          yield [1, 2, 3];
          yield [4, 5];
        }
        return http.StreamedResponse(chunks(), 200);
      });

      final events = <(int, int?)>[];
      final result = await DownloadEngine(client: client, proxy: OutboundProxy.app).fetch(
        url: 'https://example.com/unknown',
        onProgress: (done, {required bytesTotal}) =>
            events.add((done, bytesTotal)),
      );

      expect(result.bytes, [1, 2, 3, 4, 5]);
      expect(events.first.$2, isNull);
      expect(events.last.$1, 5);
    });
  });

  // DL-004
  group('DownloadPayload.decodeDataUri', () {
    test('decodes base64 payload', () {
      final result = DownloadPayload.decodeDataUri(
        url: 'data:text/plain;base64,SGVsbG8=',
      );
      expect(utf8.decode(result.bytes), 'Hello');
      expect(result.mimeType, 'text/plain');
      expect(result.filename, 'download.txt');
    });

    test('decodes URL-encoded payload', () {
      final result = DownloadPayload.decodeDataUri(
        url: 'data:text/plain,Hello%20world',
      );
      expect(utf8.decode(result.bytes), 'Hello world');
      expect(result.mimeType, 'text/plain');
    });

    test('handles data URI without explicit mime (RFC 2397 default)', () {
      // Per RFC 2397, an absent mime means text/plain. Dart's UriData
      // reports that as the mimeType, so we surface it too.
      final result = DownloadPayload.decodeDataUri(
        url: 'data:;base64,SGVsbG8=',
      );
      expect(result.bytes, utf8.encode('Hello'));
      expect(result.mimeType, 'text/plain');
    });

    test('suggested filename wins over mime-derived fallback', () {
      final result = DownloadPayload.decodeDataUri(
        url: 'data:application/pdf;base64,JVBERi0=',
        suggestedFilename: 'invoice.pdf',
      );
      expect(result.filename, 'invoice.pdf');
    });

    test('rejects non-data URI', () {
      expect(
        () => DownloadPayload.decodeDataUri(
            url: 'https://example.com/file'),
        throwsA(isA<DownloadException>()),
      );
    });
  });

  group('DownloadPayload.fromBase64', () {
    test('decodes base64 and applies suggested filename + mime', () {
      final bytes = Uint8List.fromList(utf8.encode('hello world'));
      final payload = base64.encode(bytes);
      final result = DownloadPayload.fromBase64(
        base64Data: payload,
        suggestedFilename: 'note.txt',
        mimeType: 'text/plain',
      );
      expect(result.bytes, bytes);
      expect(result.filename, 'note.txt');
      expect(result.mimeType, 'text/plain');
    });

    test('derives filename from mime when no suggestion', () {
      final payload = base64.encode([1, 2, 3]);
      final result = DownloadPayload.fromBase64(
        base64Data: payload,
        mimeType: 'application/pdf',
      );
      expect(result.filename, 'download.pdf');
    });

    test('throws DownloadException on malformed base64', () {
      expect(
        () => DownloadPayload.fromBase64(base64Data: '!!!not-base64!!!'),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('Malformed base64'))),
      );
    });

    test('tolerates surrounding whitespace in base64', () {
      final payload = '  ${base64.encode(utf8.encode('ok'))}  ';
      final result = DownloadPayload.fromBase64(base64Data: payload);
      expect(utf8.decode(result.bytes), 'ok');
    });

    test('rejects a payload over maxBytes before decoding', () {
      // The blob-download bridge handler is page-reachable; a hostile page
      // could hand it a huge base64 string to OOM the app. Cap it.
      final big = base64.encode(List<int>.filled(64 * 1024, 0));
      expect(
        () => DownloadPayload.fromBase64(base64Data: big, maxBytes: 1024),
        throwsA(isA<DownloadException>().having(
            (e) => e.message, 'message', contains('size limit'))),
      );
    });

    test('accepts a payload within maxBytes', () {
      final ok = base64.encode(utf8.encode('small'));
      final result =
          DownloadPayload.fromBase64(base64Data: ok, maxBytes: 1024);
      expect(utf8.decode(result.bytes), 'small');
    });
  });

  group('DownloadEngine on the outbound seam', () {
    tearDown(resetOutboundHttp);

    test('DL-006: asks the seam once, for the body as sent, on a proxied route',
        () async {
      final outbound = FakeOutbound(responder: (_) => http.Response('x', 200));
      outboundHttp = outbound;
      await DownloadEngine(
        proxy: OutboundProxy.ofSite(
          UserProxySettings(type: ProxyType.HTTP, address: '10.0.0.1:8080'),
          site: SiteId('s'),
        ),
      ).fetch(url: 'https://x/f.bin');
      expect(outbound.queries.map((q) => (q.type, q.address)),
          [(ProxyType.HTTP, '10.0.0.1:8080')]);
      expect(outbound.encodings, [BodyEncoding.asSent]);
    });

    test('a route the seam refuses fails before anything is sent', () async {
      final outbound = FakeOutbound()..block = true;
      outboundHttp = outbound;
      await expectLater(
        DownloadEngine(proxy: OutboundProxy.app).fetch(url: 'https://x/f.bin'),
        throwsA(isA<DownloadException>()),
      );
      expect(outbound.requested, isEmpty);
    });
  });
}
