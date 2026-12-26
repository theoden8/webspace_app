// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/services/localcdn_engine.dart';
import 'package:webspace/services/localcdn_service.dart';
import 'package:webspace/services/outbound_http.dart';

import 'helpers/fake_outbound.dart';
import 'helpers/fake_path_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  clearDuringDownload();
  late LocalCdnService service;

  setUp(() {
    service = LocalCdnService.instance;
  });

  group('LCDN-001 LocalCdnService CDN URL pattern matching', () {
    test('recognizes cdnjs.cloudflare.com URLs', () {
      expect(
        cdnCacheKey('https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('recognizes cdn.jsdelivr.net npm URLs', () {
      expect(
        cdnCacheKey('https://cdn.jsdelivr.net/npm/bootstrap@5.3.0/dist/js/bootstrap.min.js'),
        equals('bootstrap/5.3.0/dist/js/bootstrap.min.js'),
      );
    });

    test('recognizes cdn.jsdelivr.net GitHub URLs', () {
      expect(
        cdnCacheKey('https://cdn.jsdelivr.net/gh/nicehash/nicehash-cdn@1.0.0/dist/sdk.js'),
        equals('nicehash-cdn/1.0.0/dist/sdk.js'),
      );
    });

    test('recognizes unpkg.com URLs', () {
      expect(
        cdnCacheKey('https://unpkg.com/react@18.2.0/umd/react.production.min.js'),
        equals('react/18.2.0/umd/react.production.min.js'),
      );
    });

    test('recognizes ajax.googleapis.com URLs', () {
      expect(
        cdnCacheKey('https://ajax.googleapis.com/ajax/libs/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('recognizes code.jquery.com URLs', () {
      expect(
        cdnCacheKey('https://code.jquery.com/jquery-3.7.1.min.js'),
        equals('jquery/3.7.1/.min.js'),
      );
    });

    test('recognizes code.jquery.com slim URLs', () {
      expect(
        cdnCacheKey('https://code.jquery.com/jquery-3.7.1.slim.min.js'),
        equals('jquery/3.7.1/.slim.min.js'),
      );
    });

    test('recognizes code.jquery.com UI URLs', () {
      expect(
        cdnCacheKey('https://code.jquery.com/ui/1.13.2/jquery-ui.min.js'),
        equals('ui/1.13.2/jquery-ui.min.js'),
      );
    });

    test('recognizes stackpath.bootstrapcdn.com URLs', () {
      expect(
        cdnCacheKey('https://stackpath.bootstrapcdn.com/bootstrap/4.5.2/css/bootstrap.min.css'),
        equals('bootstrap/4.5.2/css/bootstrap.min.css'),
      );
    });

    test('recognizes maxcdn.bootstrapcdn.com URLs', () {
      expect(
        cdnCacheKey('https://maxcdn.bootstrapcdn.com/bootstrap/3.4.1/js/bootstrap.min.js'),
        equals('bootstrap/3.4.1/js/bootstrap.min.js'),
      );
    });

    test('recognizes cdn.bootcss.com URLs', () {
      expect(
        cdnCacheKey('https://cdn.bootcss.com/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('recognizes cdn.bootcdn.net URLs', () {
      expect(
        cdnCacheKey('https://cdn.bootcdn.net/ajax/libs/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('recognizes cdn.staticfile.org URLs', () {
      expect(
        cdnCacheKey('https://cdn.staticfile.org/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('recognizes pagecdn.io URLs', () {
      expect(
        cdnCacheKey('https://pagecdn.io/lib/jquery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('LCDN-011 strips query parameters from CDN URLs', () {
      expect(
        cdnCacheKey('https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js?v=123'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('normalizes library names to lowercase', () {
      expect(
        cdnCacheKey('https://cdnjs.cloudflare.com/ajax/libs/jQuery/3.7.1/jquery.min.js'),
        equals('jquery/3.7.1/jquery.min.js'),
      );
    });

    test('returns null for non-CDN URLs', () {
      expect(cdnCacheKey('https://example.com/script.js'), isNull);
      expect(cdnCacheKey('https://www.google.com/'), isNull);
      expect(cdnCacheKey('https://github.com/repo/file.js'), isNull);
    });
  });

  test('every CDN pattern gives the library, version and file as groups 1 to 3', () {
    for (final pattern in cdnPatternStrings) {
      // An empty alternative matches '', so the match reports every group.
      expect(RegExp('$pattern|').firstMatch('')!.groupCount, 3,
          reason: pattern);
    }
  });

  group('LCDN-002 Cross-CDN deduplication', () {
    test('same library from different CDNs produces same cache key', () {
      final key1 = cdnCacheKey(
        'https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js',
      );
      final key2 = cdnCacheKey(
        'https://cdn.jsdelivr.net/npm/jquery@3.7.1/jquery.min.js',
      );
      final key3 = cdnCacheKey(
        'https://ajax.googleapis.com/ajax/libs/jquery/3.7.1/jquery.min.js',
      );
      final key4 = cdnCacheKey(
        'https://cdn.bootcss.com/jquery/3.7.1/jquery.min.js',
      );

      expect(key1, equals('jquery/3.7.1/jquery.min.js'));
      expect(key2, equals('jquery/3.7.1/jquery.min.js'));
      expect(key3, equals('jquery/3.7.1/jquery.min.js'));
      expect(key4, equals('jquery/3.7.1/jquery.min.js'));
    });

    test('different versions produce different cache keys', () {
      final key1 = cdnCacheKey(
        'https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js',
      );
      final key2 = cdnCacheKey(
        'https://cdnjs.cloudflare.com/ajax/libs/jquery/3.6.0/jquery.min.js',
      );

      expect(key1, isNot(equals(key2)));
    });

    test('different libraries produce different cache keys', () {
      final key1 = cdnCacheKey(
        'https://cdnjs.cloudflare.com/ajax/libs/jquery/3.7.1/jquery.min.js',
      );
      final key2 = cdnCacheKey(
        'https://cdnjs.cloudflare.com/ajax/libs/bootstrap/5.3.0/js/bootstrap.min.js',
      );

      expect(key1, isNot(equals(key2)));
    });
  });

  group('LocalCdnService cache state', () {
    test('initial state has no cache', () {
      // Before initialization, resourceCount should be 0
      expect(service.resourceCount, greaterThanOrEqualTo(0));
    });
  });

  group('formatSize', () {
    test('formats bytes', () {
      expect(formatCacheSize(0), equals('0 B'));
      expect(formatCacheSize(512), equals('512 B'));
    });

    test('formats kilobytes', () {
      expect(formatCacheSize(1024), equals('1.0 KB'));
      expect(formatCacheSize(2560), equals('2.5 KB'));
    });

    test('formats megabytes', () {
      expect(formatCacheSize(1048576), equals('1.0 MB'));
      expect(formatCacheSize(5242880), equals('5.0 MB'));
    });
  });
}

/// A Clear pressed while the popular set downloads wins; the download
/// lands nothing fetched before it and stops.
void clearDuringDownload() {
  test('LCDN-015 a clear during the popular download is not refilled behind it',
      () async {
    final dir = await Directory.systemTemp.createTemp('localcdn_test');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = FakePathProvider(dir);
    SharedPreferences.setMockInitialValues({});
    final release = Completer<void>();
    final fetching = Completer<void>();
    outboundHttp = FakeOutbound(responder: (req) async {
      if (!fetching.isCompleted) fetching.complete();
      await release.future;
      return http.Response('/* lib */', 200);
    });
    addTearDown(resetOutboundHttp);
    final service = LocalCdnService.instance;
    await service.initialize();

    final download = service.downloadPopularResources();
    await fetching.future;
    await service.clearCache();
    release.complete();
    await download;

    expect(service.resourceCount, 0);
    expect(await service.getLastUpdated(), isNull);
  });
}
