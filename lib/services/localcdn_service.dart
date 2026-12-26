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
import 'package:webspace/services/localcdn_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http_types.dart';
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/services/web_intercept_native.dart';
import 'package:webspace/settings/app_prefs.dart';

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

  /// Download a resource from cdnjs (preferred source) and cache it locally.
  /// The original CDN URL is NEVER contacted - we always fetch from cdnjs.
  Future<Uint8List?> _downloadAndCache(String cacheKey,
      {required int clearsAtStart}) async {
    if (!_initialized) return null;
    if (_cache.containsKey(cacheKey)) return _getResourceByKey(cacheKey);

    final fetched = await fetchViaAppProxy(Uri.parse(cdnjsUrl(cacheKey)),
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
    if (proxy == null || !isCdnLibraryPath(cacheKey)) return null;
    if (_cache[cacheKey] case final path?) return path;
    if (_unanswered.contains(cacheKey)) return null;
    return _missesInFlight[cacheKey] ??=
        _fetchMiss(cacheKey, proxy: proxy).whenComplete(() {
      unawaited(_missesInFlight.remove(cacheKey));
    });
  }

  Future<String?> _fetchMiss(String cacheKey,
      {required OutboundProxy proxy}) async {
    final clearsAtStart = _clears;
    final fetched = await fetchVia(Uri.parse(cdnjsUrl(cacheKey)),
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
    final total = popularCdnResources.length;
    final clearsAtStart = _clears;

    for (int i = 0; i < total; i++) {
      if (_clears != clearsAtStart) break;
      final (lib, ver, file) = popularCdnResources[i];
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
