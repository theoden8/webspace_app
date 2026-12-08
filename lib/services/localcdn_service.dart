import 'dart:async';
import 'dart:convert';
import 'package:webspace/settings/site_ids.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:webspace/services/outbound_http.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/utils/concurrency.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/file_store.dart' show StoreKind;
import 'package:webspace/services/host_storage.dart';
import 'package:webspace/services/block_stats_engine.dart';
import 'package:webspace/services/block_stats_service.dart';
import 'package:webspace/services/host_lookup.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http_types.dart';
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/services/web_intercept_native.dart';
import 'package:webspace/settings/app_prefs.dart';

/// CDN URL pattern with named capture groups for library, version, and file.
class _CdnPattern {
  final RegExp pattern;
  final int libGroup;
  final int verGroup;
  final int fileGroup;

  const _CdnPattern({
    required this.pattern,
    required this.libGroup,
    required this.verGroup,
    required this.fileGroup,
  });
}

/// What a site's webviews do with a CDN request the cache lacks (LCDN-005):
/// ask for it from cdnjs through the site's own proxy, or let it reach the
/// CDN the page named.
sealed class CdnMisses {
  const CdnMisses();

  /// A site LocalCDN serves fetches its misses, unless it is incognito: the
  /// app-wide cache would keep a trace of what its pages loaded. Developer
  /// mode decides apart from this, as the fetch is asked for.
  static CdnMisses of(SitePosture posture) =>
      posture.blocking.localCdn && !posture.container.incognito
          ? FetchMisses(posture.container.proxy)
          : const PassMisses();
}

final class FetchMisses extends CdnMisses {
  const FetchMisses(this.proxy);
  final OutboundProxy proxy;
}

final class PassMisses extends CdnMisses {
  const PassMisses();
}

/// LocalCDN service - intercepts CDN resource requests and serves them
/// from a local cache to prevent CDN providers from tracking users.
///
/// Resources are always downloaded from cdnjs.cloudflare.com (a single trusted
/// source), never from the original CDN that was requested. This means the
/// original CDN never sees the request.
///
/// Two modes of operation:
/// 1. **Pre-download**: User downloads popular resources via app settings
///    (like DNS blocklist download). These are immediately available.
/// 2. **On-demand**, in developer mode: when a CDN URL is intercepted that
///    isn't cached, the resource is fetched from cdnjs through the site's
///    proxy, cached, and served; one cdnjs lacks reaches the CDN the page
///    named ([fetchMiss]).
///
/// Works on Android via shouldInterceptRequest. On iOS/macOS, CDN requests
/// pass through normally (feature degrades gracefully).
class LocalCdnService {
  static LocalCdnService? _instance;
  static LocalCdnService get instance => _instance ??= LocalCdnService._();
  LocalCdnService._();

  static const String _lastUpdatedKey = 'localcdn_last_updated';

  /// The single trusted CDN source for downloading resources.
  /// All resources are fetched from cdnjs regardless of which CDN originally
  /// hosted them. This means only cdnjs sees any request (once per resource).
  static const String _preferredCdnBase =
      'https://cdnjs.cloudflare.com/ajax/libs';

  /// CDN URL patterns that extract (library, version, file) from known CDN URLs.
  static final _cdnPatterns = [
    // cdnjs.cloudflare.com/ajax/libs/{lib}/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdnjs\.cloudflare\.com/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // cdn.jsdelivr.net/npm/{lib}@{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdn\.jsdelivr\.net/npm/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // cdn.jsdelivr.net/gh/{user}/{lib}@{ver}/{file} (GitHub CDN)
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdn\.jsdelivr\.net/gh/[^/]+/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // unpkg.com/{lib}@{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://unpkg\.com/([^@/]+)@([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // ajax.googleapis.com/ajax/libs/{lib}/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://ajax\.googleapis\.com/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // code.jquery.com/jquery-{ver}.min.js or jquery-{ver}.js
    _CdnPattern(
      pattern: RegExp(
          r'https?://code\.jquery\.com/(jquery)-([0-9.]+)(\.min\.js|\.js|\.slim\.min\.js|\.slim\.js)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // code.jquery.com/ui/{ver}/jquery-ui.min.js
    _CdnPattern(
      pattern: RegExp(
          r'https?://code\.jquery\.com/(ui)/([0-9.]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // stackpath.bootstrapcdn.com/bootstrap/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://stackpath\.bootstrapcdn\.com/(bootstrap)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // maxcdn.bootstrapcdn.com/bootstrap/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://maxcdn\.bootstrapcdn\.com/(bootstrap)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // cdn.bootcss.com/{lib}/{ver}/{file} (Chinese cdnjs mirror)
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdn\.bootcss\.com/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // cdn.bootcdn.net/ajax/libs/{lib}/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdn\.bootcdn\.net/ajax/libs/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // cdn.staticfile.org/{lib}/{ver}/{file} (Chinese CDN)
    _CdnPattern(
      pattern: RegExp(
          r'https?://cdn\.staticfile\.org/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // lib.sinaapp.com/js/{lib}/{ver}/{file} (Sina CDN)
    _CdnPattern(
      pattern: RegExp(
          r'https?://lib\.sinaapp\.com/js/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // libs.baidu.com/jquery/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://libs\.baidu\.com/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
    // pagecdn.io/lib/{lib}/{ver}/{file}
    _CdnPattern(
      pattern: RegExp(
          r'https?://pagecdn\.io/lib/([^/]+)/([^/]+)/(.+?)(?:\?.*)?$'),
      libGroup: 1, verGroup: 2, fileGroup: 3,
    ),
  ];

  /// Popular resources to pre-download. Each entry is (library, version, file)
  /// as they appear on cdnjs.cloudflare.com.
  /// These are the most commonly encountered CDN resources across the web.
  static const _popularResources = [
    ('jquery', '3.7.1', 'jquery.min.js'),
    ('jquery', '3.6.0', 'jquery.min.js'),
    ('jquery', '3.5.1', 'jquery.min.js'),
    ('jquery', '3.4.1', 'jquery.min.js'),
    ('jquery', '3.3.1', 'jquery.min.js'),
    ('jquery', '2.2.4', 'jquery.min.js'),
    ('jquery', '2.1.4', 'jquery.min.js'),
    ('jquery', '1.12.4', 'jquery.min.js'),

    ('twitter-bootstrap', '5.3.3', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '5.3.3', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '5.3.2', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '5.3.2', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '5.2.3', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '5.2.3', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '5.1.3', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '5.1.3', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '4.6.2', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '4.6.2', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '4.5.2', 'js/bootstrap.bundle.min.js'),
    ('twitter-bootstrap', '4.5.2', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '3.4.1', 'js/bootstrap.min.js'),
    ('twitter-bootstrap', '3.4.1', 'css/bootstrap.min.css'),
    ('twitter-bootstrap', '3.3.7', 'js/bootstrap.min.js'),
    ('twitter-bootstrap', '3.3.7', 'css/bootstrap.min.css'),

    // Popper.js (Bootstrap dependency)
    ('popper.js', '2.11.8', 'umd/popper.min.js'),
    ('popper.js', '2.11.6', 'umd/popper.min.js'),
    ('popper.js', '1.16.1', 'umd/popper.min.js'),

    ('font-awesome', '6.5.1', 'css/all.min.css'),
    ('font-awesome', '6.4.2', 'css/all.min.css'),
    ('font-awesome', '5.15.4', 'css/all.min.css'),
    ('font-awesome', '4.7.0', 'css/font-awesome.min.css'),

    ('lodash.js', '4.17.21', 'lodash.min.js'),

    ('moment.js', '2.29.4', 'moment.min.js'),
    ('moment.js', '2.30.1', 'moment.min.js'),

    ('axios', '1.6.7', 'axios.min.js'),
    ('axios', '1.6.2', 'axios.min.js'),
    ('axios', '0.21.4', 'axios.min.js'),

    ('animate.css', '4.1.1', 'animate.min.css'),

    ('modernizr', '2.8.3', 'modernizr.min.js'),

    ('underscore.js', '1.13.6', 'underscore-min.js'),

    ('backbone.js', '1.6.0', 'backbone-min.js'),

    ('d3', '7.9.0', 'd3.min.js'),
    ('d3', '7.8.5', 'd3.min.js'),

    ('Chart.js', '4.4.1', 'chart.umd.min.js'),
    ('Chart.js', '3.9.1', 'chart.min.js'),

    ('vue', '3.4.21', 'vue.global.prod.min.js'),
    ('vue', '2.7.16', 'vue.min.js'),
    ('vue', '2.6.14', 'vue.min.js'),

    ('react', '18.2.0', 'umd/react.production.min.js'),
    ('react-dom', '18.2.0', 'umd/react-dom.production.min.js'),

    ('angular.js', '1.8.3', 'angular.min.js'),

    ('leaflet', '1.9.4', 'leaflet.min.js'),
    ('leaflet', '1.9.4', 'leaflet.min.css'),

    ('highlight.js', '11.9.0', 'highlight.min.js'),
    ('highlight.js', '11.9.0', 'styles/default.min.css'),

    ('Swiper', '11.0.5', 'swiper-bundle.min.js'),
    ('Swiper', '11.0.5', 'swiper-bundle.min.css'),

    ('normalize', '8.0.1', 'normalize.min.css'),

    ('limonte-sweetalert2', '11.10.5', 'sweetalert2.all.min.js'),

    ('select2', '4.0.13', 'js/select2.min.js'),
    ('select2', '4.0.13', 'css/select2.min.css'),

    ('jqueryui', '1.13.2', 'jquery-ui.min.js'),
    ('jqueryui', '1.13.2', 'themes/base/jquery-ui.min.css'),

    ('slick-carousel', '1.8.1', 'slick.min.js'),
    ('slick-carousel', '1.8.1', 'slick.min.css'),
    ('slick-carousel', '1.8.1', 'slick-theme.min.css'),

    ('OwlCarousel2', '2.3.4', 'owl.carousel.min.js'),
    ('OwlCarousel2', '2.3.4', 'assets/owl.carousel.min.css'),

    ('lottie-player', '2.0.4', 'lottie-player.js'),

    ('gsap', '3.12.5', 'gsap.min.js'),
  ];

  /// Whether this host serves LocalCDN at all: only the Android
  /// interceptor answers a request with a cached file (LCDN-013), so every
  /// screen shows its rows only here.
  static bool get offered => debugOffered ?? hostIsAndroid;

  @visibleForTesting
  static bool? debugOffered;

  /// Cached resource index: cache key -> file path on disk.
  final Map<String, String> _cache = {};

  /// Replaces the index with [index], as a download would leave it.
  @visibleForTesting
  void seedIndexForTest(Map<String, String> index) {
    _cache
      ..clear()
      ..addAll(index);
    _notifyCacheChanged();
  }
  String? _cacheDir;
  bool _initialized = false;

  /// Record that a CDN request was replaced with a local copy for [siteId].
  /// [url] is the CDN request that was served locally; only its host reaches
  /// the report, and only the session-scoped detail.
  void recordReplacement(SiteId siteId, {String? url}) {
    BlockStatsService.instance.record(
      siteId,
      category: BlockCategory.localCdn,
      label: url == null ? null : extractHost(url),
    );
  }

  /// The CDN URL regex patterns as strings, suitable for passing to the
  /// native Android interceptor. Each pattern exposes groups 1/2/3 =
  /// (library, version, file) just like [_CdnPattern].
  List<String> get cdnPatternStrings =>
      _cdnPatterns.map((p) => p.pattern.pattern).toList(growable: false);

  /// Snapshot of the cache index (cacheKey -> absolute file path on disk)
  /// for the native interceptor to serve replacements directly.
  Map<String, String> get cacheIndexSnapshot => Map<String, String>.from(_cache);

  /// Listeners notified whenever the cache index changes (add/remove/clear).
  /// Used by the native interceptor bridge to keep its copy in sync.
  final List<VoidCallback> _cacheChangeListeners = [];

  void addCacheChangeListener(VoidCallback listener) {
    _cacheChangeListeners.add(listener);
  }

  void _notifyCacheChanged() {
    for (final listener in List<VoidCallback>.from(_cacheChangeListeners)) {
      listener();
    }
  }

  bool get hasCache => _cache.isNotEmpty;

  int get resourceCount => _cache.length;

  /// Total size of cached resources in bytes.
  Future<int> get cacheSize async {
    int total = 0;
    for (final path in _cache.values) {
      try {
        total += await hostFileLength(path);
      } on IOException {
        // An unreadable file counts as nothing.
      }
    }
    return total;
  }

  Future<CdnLoaded> initialize() async {
    if (!_initialized) {
      _cacheDir = await hostEntryPath('localcdn_cache', kind: StoreKind.cache);
      await hostEnsureDirectory(_cacheDir!);
      await _edits.run(_loadCacheIndex);
      _initialized = true;
    }
    return CdnLoaded._(this);
  }

  /// Extract a canonical cache key from a CDN URL.
  /// Returns null if the URL doesn't match any known CDN pattern.
  String? getCacheKey(String url) {
    for (final cdn in _cdnPatterns) {
      final match = cdn.pattern.firstMatch(url);
      if (match != null) {
        final lib = match.group(cdn.libGroup)!.toLowerCase();
        final ver = match.group(cdn.verGroup)!;
        final file = match.group(cdn.fileGroup)!;
        return '$lib/$ver/$file';
      }
    }
    return null;
  }

  Future<Uint8List?> _getResourceByKey(String key) async {
    final filePath = _cache[key];
    if (filePath == null) return null;

    try {
      if (await hostFileExists(filePath)) {
        return await hostReadFileBytes(filePath);
      }
      await _edits.run(() async {
        if (_cache[key] != filePath) return;
        _cache.remove(key);
        await _saveCacheIndex();
      });
      return null;
    } on IOException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Cache key format: library/version/file
  static String _cdnjsUrl(String cacheKey) {
    return '$_preferredCdnBase/$cacheKey';
  }

  /// Download a resource from cdnjs (preferred source) and cache it locally.
  /// The original CDN URL is NEVER contacted - we always fetch from cdnjs.
  Future<Uint8List?> _downloadAndCache(String cacheKey,
      {required int clearsAtStart}) async {
    if (!_initialized) return null;
    if (_cache.containsKey(cacheKey)) return _getResourceByKey(cacheKey);

    final fetched = await fetchViaAppProxy(Uri.parse(_cdnjsUrl(cacheKey)),
        tag: LogTag.localCdn);
    return switch (fetched) {
      Fetched(:final response) => _saveToCache(cacheKey,
          bytes: response.bodyBytes, clearsAtStart: clearsAtStart),
      FetchRefused() || FetchFailed() => null,
    };
  }

  /// The proxy each site's webviews fetch a miss through, as their last
  /// build said ([routeMisses]).
  final Map<SiteId, OutboundProxy> _missRoutes = {};

  /// Keys cdnjs did not answer in this run: each ask again would tell it
  /// once more that some site loads the resource.
  final Set<String> _unanswered = {};

  final Map<String, Future<String?>> _missesInFlight = {};

  /// Tells the native interceptor which sites ask for their misses.
  void Function(Set<SiteId> sites)? _sendFetchSites;

  /// What a fetch for a miss may take: the native interceptor holds the
  /// page's request a little longer than this, then lets it through.
  static const _missTimeout = Duration(seconds: 8);
  static const _missMaxBytes = 8 << 20;

  /// [site]'s webviews handle their misses as [misses] says, from the build
  /// of their webview on.
  void routeMisses(SiteId site, {required CdnMisses misses}) {
    switch (misses) {
      case FetchMisses(:final proxy):
        _missRoutes[site] = proxy;
      case PassMisses():
        _missRoutes.remove(site);
    }
    _fetchSitesChanged();
  }

  void _fetchSitesChanged() => _sendFetchSites?.call(
      AppPref.developerMode.value ? {..._missRoutes.keys} : const {});

  /// The cached file for [cacheKey], fetched from cdnjs through [site]'s
  /// proxy when the cache lacks it, or null to let the page's request reach
  /// the CDN it named: in developer mode alone, for a site that fetches its
  /// misses, once per key in a run (LCDN-003, LCDN-005).
  Future<String?> fetchMiss(SiteId site, {required String cacheKey}) async {
    if (!_initialized || !AppPref.developerMode.value) return null;
    final proxy = _missRoutes[site];
    if (proxy == null || !_isLibraryPath(cacheKey)) return null;
    if (_cache[cacheKey] case final path?) return path;
    if (_unanswered.contains(cacheKey)) return null;
    return _missesInFlight[cacheKey] ??=
        _fetchMiss(cacheKey, proxy: proxy).whenComplete(() {
      unawaited(_missesInFlight.remove(cacheKey));
    });
  }

  /// A key the CDN patterns could have read: segments, none of them a step
  /// out of the library's directory on cdnjs.
  static bool _isLibraryPath(String cacheKey) =>
      !cacheKey.contains(RegExp(r'[?#\\]')) &&
      cacheKey
          .split('/')
          .every((segment) => segment.isNotEmpty && segment != '.' && segment != '..');

  Future<String?> _fetchMiss(String cacheKey,
      {required OutboundProxy proxy}) async {
    final clearsAtStart = _clears;
    final fetched = await fetchVia(Uri.parse(_cdnjsUrl(cacheKey)),
        proxy: proxy,
        tag: LogTag.localCdn,
        timeout: const TotalTimeout(_missTimeout),
        maxBytes: _missMaxBytes);
    switch (fetched) {
      case Fetched(:final response):
        final saved = await _saveToCache(cacheKey,
            bytes: response.bodyBytes, clearsAtStart: clearsAtStart);
        return saved == null ? null : _cache[cacheKey];
      case FetchFailed():
        _unanswered.add(cacheKey);
        return null;
      case FetchRefused():
        return null;
    }
  }

  /// Clears so far: a download that began before the latest one lands
  /// nothing, or a Clear the user pressed mid-download would be refilled
  /// behind it.
  int _clears = 0;

  /// Every change to the cache directory and its index, one at a time.
  final SerialQueue _edits = SerialQueue('localCdnEdits');

  Future<Uint8List?> _saveToCache(String key,
      {required Uint8List bytes, required int clearsAtStart}) =>
      _edits.run(() async {
        if (_clears != clearsAtStart) return null;
        final safeFilename = key
            .replaceAll('/', '__')
            .replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
        final filePath = '$_cacheDir/$safeFilename';
        try {
          await hostWriteFileBytes(filePath, bytes: bytes);
          _cache[key] = filePath;
          await _saveCacheIndex();
          return bytes;
        } on IOException catch (e) {
          LogTag.localCdn.error('Cache write error for $key: $e');
          return null;
        } on PlatformException catch (e) {
          LogTag.localCdn.error('Cache write error for $key: $e');
          return null;
        }
      });

  /// Download all popular resources from cdnjs.
  /// Returns the number of successfully downloaded resources.
  /// Calls [onProgress] with (completed, total) for UI updates.
  Future<int> downloadPopularResources({
    void Function(int completed, {required int total})? onProgress,
  }) async {
    if (!_initialized) return 0;

    int downloaded = 0;
    final total = _popularResources.length;
    final clearsAtStart = _clears;

    for (int i = 0; i < total; i++) {
      if (_clears != clearsAtStart) break;
      final (lib, ver, file) = _popularResources[i];
      final key = '$lib/$ver/$file';

      if (_cache.containsKey(key)) {
        downloaded++;
        onProgress?.call(i + 1, total: total);
        continue;
      }

      final result =
          await _downloadAndCache(key, clearsAtStart: clearsAtStart);
      if (result != null) downloaded++;
      onProgress?.call(i + 1, total: total);
    }

    if (_clears != clearsAtStart) return 0;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastUpdatedKey, DateTime.now().toIso8601String());

    LogTag.localCdn.debug('Downloaded $downloaded/$total popular resources');
    return downloaded;
  }

  /// Get the last time resources were downloaded, or null if never.
  Future<DateTime?> getLastUpdated() async {
    final prefs = await SharedPreferences.getInstance();
    final timestamp = prefs.getString(_lastUpdatedKey);
    if (timestamp == null) return null;
    return DateTime.tryParse(timestamp);
  }

  Future<void> clearCache() async {
    if (!_initialized) return;
    _clears++;
    _unanswered.clear();
    await _edits.run(() async {
      try {
        await hostDeleteDirectory(_cacheDir!);
        await hostEnsureDirectory(_cacheDir!);
      } on IOException {
        // The index below is what serves; files it no longer names are inert.
      }

      _cache.clear();
      await _saveCacheIndex();

      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_lastUpdatedKey);
    });
  }

  @Held(#_edits)
  Future<void> _loadCacheIndex() async {
    final prefs = await SharedPreferences.getInstance();
    final indexJson = prefs.getString('localcdn_cache_index');
    if (indexJson != null) {
      try {
        final index = jsonDecode(indexJson);
        _cache.clear();
        if (index is! Map) return;
        for (final MapEntry(:key, :value) in index.entries) {
          if (key is String && value is String && await hostFileExists(value)) {
            _cache[key] = value;
          }
        }
        // Clean up index if any files were missing
        if (_cache.length != index.length) {
          await _saveCacheIndex();
        }
      } on FormatException {
        _cache.clear();
      } on IOException {
        _cache.clear();
      } on PlatformException {
        _cache.clear();
      }
    }
  }

  /// Save cache index to SharedPreferences and notify listeners. Every
  /// mutation to [_cache] should go through this so the native interceptor
  /// bridge can keep its copy in sync.
  @Held(#_edits)
  Future<void> _saveCacheIndex() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('localcdn_cache_index', jsonEncode(_cache));
    _notifyCacheChanged();
  }

  static String formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// [LocalCdnService] once [LocalCdnService.initialize] has run, which alone
/// makes one: startup work that reads the cache index takes this.
extension type const CdnLoaded._(LocalCdnService _service)
    implements LocalCdnService {
  /// Android's interceptor serves from the patterns and the cache index:
  /// sent now, and the index again each time the cache changes.
  Future<void> mirrorInto(NativeIntercept native) async {
    addCacheChangeListener(
      () => native.sendCdnCacheIndex(cacheIndexSnapshot),
    );
    _service._sendFetchSites =
        (sites) => unawaited(native.sendCdnFetchSites(sites));
    AppPref.developerMode.listenable.addListener(_service._fetchSitesChanged);
    await native.sendCdnPatterns(cdnPatternStrings);
    await native.sendCdnCacheIndex(cacheIndexSnapshot);
  }
}
