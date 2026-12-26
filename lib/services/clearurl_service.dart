import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:webspace/platform/host_platform.dart' show IOException;
import 'package:webspace/services/host_storage.dart';
import 'package:webspace/services/clearurl_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Singleton service for downloading, caching, parsing, and applying ClearURL rules.
/// Strips tracking parameters (utm_source, fbclid, etc.) from URLs using rules
/// maintained by the ClearURLs open-source project.
class ClearUrlService {
  static const String _rulesFileName = 'clearurl_rules.json';
  static const String _lastUpdatedKey = 'clearurl_last_updated';
  static const String _rulesUrl = 'https://rules2.clearurls.xyz/data.minify.json';

  static ClearUrlService? _instance;
  static ClearUrlService get instance => _instance ??= ClearUrlService._();

  ClearUrlService._();

  ClearUrlRules _rules = ClearUrlRules.none;

  bool get hasRules => !_rules.isEmpty;

  /// Initialize the service by loading cached rules from disk (no network).
  /// Call in main() at app startup.
  Future<void> initialize() async {
    try {
      final contents = await hostReadCacheText(_rulesFileName);
      if (contents == null) await _forgetPurgedDownload();
      if (contents != null) {
        final json = jsonDecode(contents);
        if (json is! Map<String, dynamic>) {
          throw const FormatException('the rules are not a JSON object');
        }
        _parseRules(json);
        LogTag.clearUrls.info(
            'Loaded ${_rules.providers.length} providers from cache');
      }
    } on FormatException catch (e) {
      LogTag.clearUrls.error('Error loading cached rules: $e');
    } on IOException catch (e) {
      LogTag.clearUrls.error('Error loading cached rules: $e');
    }
  }

  /// Whether [initialize] found the rules downloaded but their file gone.
  bool _purged = false;

  /// The download is the file: a date with no file (the OS or the user
  /// cleared the cache, PLATFORM-010) is dropped, so the row offers the
  /// download, and [refetchPurged] fetches it again.
  Future<void> _forgetPurgedDownload() async {
    final prefs = await SharedPreferences.getInstance();
    if (!prefs.containsKey(_lastUpdatedKey)) return;
    LogTag.clearUrls.warning('The rules were downloaded but their file is '
        'gone; nothing is cleaned until they are fetched again');
    await prefs.remove(_lastUpdatedKey);
    _purged = true;
  }

  /// Downloads the rules again when the cache lost them, as the row's
  /// download button would (PLATFORM-010).
  Future<bool> refetchPurged() async {
    if (!_purged) return false;
    _purged = false;
    return downloadRules();
  }

  /// Download rules from the ClearURLs server, cache to disk, and parse.
  /// Returns true on success, false on failure.
  ///
  /// The download is routed through the app-global outbound proxy
  /// ([GlobalOutboundProxy.current]). When the configured proxy is
  /// malformed and cannot be honored, this returns false without making the
  /// request — falling back to direct would leak the device IP.
  Future<bool> downloadRules() async {
    final response = switch (
        await fetchViaAppProxy(Uri.parse(_rulesUrl), tag: LogTag.clearUrls)) {
      Fetched(:final response) => response,
      FetchRefused() || FetchFailed() => null,
    };
    if (response == null) return false;
    try {
      final json = jsonDecode(response.body);
      if (json is! Map<String, dynamic>) return false;
      await hostWriteCacheText(_rulesFileName, contents: response.body);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_lastUpdatedKey, DateTime.now().toIso8601String());
      _parseRules(json);
      LogTag.clearUrls.info(
          'Downloaded and parsed ${_rules.providers.length} providers');
      return true;
    } on FormatException catch (e) {
      LogTag.clearUrls.error('Download error: $e');
      return false;
    } on IOException catch (e) {
      LogTag.clearUrls.error('Download error: $e');
      return false;
    } on PlatformException catch (e) {
      LogTag.clearUrls.error('Download error: $e');
      return false;
    }
  }

  /// Get the last time rules were downloaded, or null if never.
  Future<DateTime?> getLastUpdated() async {
    final prefs = await SharedPreferences.getInstance();
    final timestamp = prefs.getString(_lastUpdatedKey);
    if (timestamp == null) return null;
    return DateTime.tryParse(timestamp);
  }

  /// Clean a URL by stripping tracking parameters according to loaded rules
  /// ([ClearUrlRules.clean]).
  String cleanUrl(String url) => _rules.clean(url);

  @visibleForTesting
  void loadRulesFromJson(Map<String, dynamic> json) {
    _parseRules(json);
  }

  /// No rules, as before [initialize]: a load always adds the built-ins.
  @visibleForTesting
  void resetForTest() {
    _rules = ClearUrlRules.none;
    _purged = false;
  }

  void _parseRules(Map<String, dynamic> json) {
    final (:rules, :rejected) = ClearUrlRules.parse(json);
    for (final why in rejected) {
      LogTag.clearUrls.error(why);
    }
    _rules = rules;
  }
}
