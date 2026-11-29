import 'dart:async';
import 'package:webspace/settings/site_ids.dart';
import 'dart:convert';
import 'dart:isolate' show IsolateSpawnException;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:webspace/platform/host_platform.dart' show IOException;
import 'package:webspace/services/domain_list.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/block_stats_engine.dart';
import 'package:webspace/services/block_stats_service.dart';
import 'package:webspace/services/bloom_filter.dart';
import 'package:webspace/services/dns_level_mask_engine.dart';
import 'package:webspace/services/host_lookup.dart';
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/blocker_data.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/web_intercept_native.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/utils/concurrency.dart';
import 'package:webspace/services/block_decision.dart';
import 'package:webspace/services/activation_step.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/view_blockers.dart';

export 'package:webspace/services/block_decision.dart' show BlockSource;

/// The report category a block by this source counts under (STATS-002).
extension BlockSourceCategory on BlockSource {
  BlockCategory get category => switch (this) {
        BlockSource.dns => BlockCategory.dnsBlocklist,
        BlockSource.abp => BlockCategory.filterList,
      };
}

/// A single request log entry (allowed or blocked).
class DnsLogEntry {
  final DateTime timestamp;
  final String domain;

  /// The list that stopped the request; null when it went out.
  final BlockSource? source;

  /// The request an ABP rule matched, null for any other verdict: a filter
  /// rule names a URL, so [domain] alone would read as a whole-domain block.
  final UrlQuery? matched;

  /// A DNS block the filter lists would have stopped too ([Blocked.alsoAbp]).
  final bool alsoAbp;

  const DnsLogEntry({
    required this.timestamp,
    required this.domain,
    required this.source,
    required this.matched,
    required this.alsoAbp,
  });

  bool get blocked => source != null;

  /// Whether [list] stops this request, whichever of the two it counts against.
  bool stoppedBy(BlockSource list) => switch (list) {
        BlockSource.dns => source == BlockSource.dns,
        BlockSource.abp => source == BlockSource.abp || alsoAbp,
      };
}

/// Per-site block request statistics (DNS + ABP combined).
///
/// `blocked`/`allowed` are merged totals; `blockedByDns`/`blockedByAbp` let
/// callers break it down without iterating the log.
///
/// The log is backed by a fixed-size ring buffer so high-volume pages
/// (hundreds of sub-resources per load) don't pay an O(n) shift on every
/// overflow — `List.removeAt(0)` on a 500-element list copies all 499
/// remaining elements per insert past the cap.
class DnsStats {
  int allowed = 0;
  int blocked = 0;
  int blockedByDns = 0;
  int blockedByAbp = 0;

  /// Of [blockedByDns], the requests the filter lists would have stopped too.
  int blockedByDnsAlsoAbp = 0;
  static const int _maxLogEntries = 500;

  final List<DnsLogEntry?> _ring =
      List<DnsLogEntry?>.filled(_maxLogEntries, null);
  int _head = 0;
  int _size = 0;

  /// Requests blocked per host, kept apart from the log: a log entry folds
  /// an Android batch's repeats into one row.
  final Map<String, int> _blockedHosts = {};

  int get total => allowed + blocked;
  double get blockRate => total > 0 ? blocked / total * 100 : 0;

  int blockedBy(BlockSource source) => switch (source) {
        BlockSource.dns => blockedByDns,
        BlockSource.abp => blockedByAbp,
      };

  /// How many requests [list] stops, counting those it shares with the
  /// other list ([DnsLogEntry.stoppedBy]); [blockedBy] counts each once.
  int stoppedBy(BlockSource list) => switch (list) {
        BlockSource.dns => blockedByDns,
        BlockSource.abp => blockedByAbp + blockedByDnsAlsoAbp,
      };

  /// The hosts with the most requests blocked, at most [limit], ties by name.
  List<({String host, int count})> topBlockedHosts({required int limit}) {
    final ranked = _blockedHosts.entries.toList()
      ..sort((a, b) => b.value != a.value
          ? b.value.compareTo(a.value)
          : a.key.compareTo(b.key));
    return [
      for (final MapEntry(key: host, value: count) in ranked.take(limit))
        (host: host, count: count),
    ];
  }

  /// Snapshot of the log, oldest-first. Allocates a new list per call —
  /// the dev tools UI consumes this once per visible refresh, not per
  /// recorded request.
  List<DnsLogEntry> get log {
    if (_size == 0) return const <DnsLogEntry>[];
    final out = List<DnsLogEntry>.filled(_size, _ring[0]!, growable: false);
    final start = _size < _maxLogEntries ? 0 : _head;
    for (var i = 0; i < _size; i++) {
      out[i] = _ring[(start + i) % _maxLogEntries]!;
    }
    return out;
  }

  /// Record a request decision against this site's stats. [count] lets
  /// callers fold in `N` repeated requests for the same host without
  /// allocating `N` log entries — the log only ever grows by one per
  /// call, but the per-site total and source-attributed counters
  /// increment by [count]. Used by the Android native interceptor's
  /// per-host dedup batching.
  void record(String domain,
      {required BlockVerdict verdict, UrlQuery? matched, int count = 1}) {
    final source = verdict.source;
    final alsoAbp = switch (verdict) {
      Blocked(:final alsoAbp) => alsoAbp,
      Allowed() || Redirect() => false,
    };
    assert(matched == null || source == BlockSource.abp,
        'only an ABP block names the request its rule matched');
    if (count < 1) count = 1;
    switch (source) {
      case null:
        allowed += count;
      case BlockSource.dns:
        blocked += count;
        blockedByDns += count;
        if (alsoAbp) blockedByDnsAlsoAbp += count;
      case BlockSource.abp:
        blocked += count;
        blockedByAbp += count;
    }
    if (source != null) {
      _blockedHosts.update(domain, (n) => n + count, ifAbsent: () => count);
    }
    final entry = DnsLogEntry(
      timestamp: DateTime.now(),
      domain: domain,
      source: source,
      matched: matched,
      alsoAbp: alsoAbp,
    );
    if (_size < _maxLogEntries) {
      _ring[(_head + _size) % _maxLogEntries] = entry;
      _size++;
    } else {
      _ring[_head] = entry;
      _head = (_head + 1) % _maxLogEntries;
    }
  }

  void clear() {
    allowed = 0;
    blocked = 0;
    blockedByDns = 0;
    blockedByAbp = 0;
    blockedByDnsAlsoAbp = 0;
    _blockedHosts.clear();
    for (var i = 0; i < _maxLogEntries; i++) {
      _ring[i] = null;
    }
    _head = 0;
    _size = 0;
  }
}

const List<String> dnsBlockLevelNames = [
  'Off',
  'Light',
  'Normal',
  'Pro',
  'Pro++',
  'Ultimate',
];

/// Domain list file names for each level (index 0 is unused since level 0 = Off).
///
/// Upstream retired the flat `domains/` tree. The bare-domain-per-line
/// equivalent now lives under `wildcard/` with an `-onlydomains` suffix.
/// Not the plain `wildcard/*.txt` files: those prefix every entry with
/// `*.`, which the parser would take literally.
const List<String?> _levelFiles = [
  null, // 0: Off
  'wildcard/light-onlydomains.txt', // 1: Light
  'wildcard/multi-onlydomains.txt', // 2: Normal
  'wildcard/pro-onlydomains.txt', // 3: Pro
  'wildcard/pro.plus-onlydomains.txt', // 4: Pro++
  'wildcard/ultimate-onlydomains.txt', // 5: Ultimate
];

/// Smallest plausible entry count for a real Hagezi list. The smallest one
/// ("Light") carries ~40K domains, so a body parsing to fewer than this is a
/// mirror serving an error page or a truncated transfer, not a blocklist.
const int _minPlausibleDomains = 1000;

/// The same for a list of top-level domains: Hagezi's most abused TLDs name
/// about 450.
const int _minPlausibleTlds = 100;

/// Mirror base URLs tried in order on failure.
const List<String> _mirrorBaseUrls = [
  'https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/',
  'https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/',
  'https://codeberg.org/hagezi/mirror2/raw/branch/main/dns-blocklists/',
];

/// Full mirror URLs tried, in order, for [level]. Empty for level 0 (Off)
/// and for out-of-range levels.
@visibleForTesting
List<String> dnsMirrorUrlsForLevel(int level) {
  if (level < 1 || level >= _levelFiles.length) return const <String>[];
  final path = _levelFiles[level];
  if (path == null) return const <String>[];
  return hageziMirrorUrls(path);
}

/// [path] under each Hagezi mirror, in the order they are tried.
List<String> hageziMirrorUrls(String path) =>
    [for (final base in _mirrorBaseUrls) '$base$path'];

/// The body of the domain list at the first of [urls] that answers with one,
/// through the app-wide proxy; null where the proxy cannot be honoured or
/// none does. A source that answers 200 with something else is skipped rather
/// than folded into a working list; [tlds] where the list names top-level
/// domains, which are fewer and have no dot. A list of megabytes takes
/// minutes over Tor, so by default a source is left only once nothing has
/// come from it for [timeout] (DNS-001). The DNS blocklist's levels and the
/// popular sites' filter lists (SUGGEST-009) come here.
Future<String?> fetchDomainList(
  List<String> urls, {
  required LogTag tag,
  FetchTimeout timeout = const IdleTimeout(Duration(seconds: 30)),
  bool tlds = false,
}) async {
  for (final url in urls) {
    tag.debug('Trying mirror: $url');
    switch (await fetchViaAppProxy(Uri.parse(url),
        tag: tag, timeout: timeout)) {
      case FetchRefused():
        return null;
      case FetchFailed():
        continue;
      case Fetched(:final response):
        if (DnsBlockService.looksLikeDomainList(listedDomains(response.body),
            tlds: tlds)) {
          return response.body;
        }
        tag.error('$url returned ${response.body.length} bytes, not a domain '
            'list. Skipping.');
    }
  }
  tag.error('All mirrors failed for ${urls.firstOrNull}');
  return null;
}

/// Singleton service for downloading, caching, and querying Hagezi DNS blocklists.
/// Blocks navigation to ad/malware/tracker domains at the webview level.
class DnsBlockService {
  /// The whole blocklist, as `#<mask-hex>` sections of domains. Its domain
  /// content is exactly the union of the downloaded levels — no domain is
  /// stored twice however many levels name it — so disk stays the size of
  /// the largest list rather than the sum of them.
  static const String _levelsFileName = 'dns_blocklist_levels.txt';

  /// Pre-mask installs kept one flat list here, with no level in the name.
  /// Read once at startup and folded in under the level it was fetched at.
  static const String _legacyCacheFileName = 'dns_blocklist.txt';
  static const String _levelKey = 'dns_block_level';
  static const String _lastUpdatedKey = 'dns_block_last_updated';
  static const String _downloadedLevelsKey = 'dns_block_downloaded_levels';

  static DnsBlockService? _instance;
  static DnsBlockService get instance => _instance ??= DnsBlockService._();

  DnsBlockService._();

  DnsLevelSets _levelSets = DnsLevelSets.empty;
  int _level = 0;

  // Serialize blocklist mutations: downloadList and applyImportedLevel both
  // rewrite the cache file, `_levelSets`, `_level`, and prefs across many
  // awaits. Overlapping calls (two downloads, or a download racing an import)
  // could otherwise leave the file, level, and in-memory set from different
  // calls — the wrong list loading under the wrong label after restart.
  final SerialQueue _mutations = SerialQueue('dnsMutations');

  /// The lists' turn as the model's `Dns` lock holds it: the flow in it and
  /// the flows that asked for it, in order. Only the DNS table's steps write
  /// them ([_dnsTurns]), and its turn steps assert `_mutations` serves the
  /// turns in that order.
  StepView<DnsFlow>? _holder;
  List<StepView<DnsFlow>> _waiting = const [];

  /// Per-site DNS statistics, keyed by siteId.
  final Map<String, DnsStats> _siteStats = {};

  /// Listeners notified when a DNS request is logged (for live UI updates).
  final List<VoidCallback> _dnsLogListeners = [];

  bool get hasBlocklist => !_levelSets.isEmpty;

  /// The app-wide severity level (0-5). Sites that don't set their own run
  /// here; a site's own level is resolved against [downloadedLevels].
  int get level => _level;

  /// Number of domains across every downloaded level.
  int get domainCount => _levelSets.domainCount;

  /// Levels whose list has been fetched, so a site may run at them.
  Set<int> get downloadedLevels => _levelSets.levels;

  /// The app-wide level and the levels downloaded, as a view's level is
  /// resolved against them.
  LevelsInForce levelsInForce() => (level: _level, levels: _levelSets.levels);

  /// The disjoint groups, keyed by level-membership mask. What the native
  /// push ships, so the Android interceptor can answer at each site's own
  /// level off one copy of the data.
  Map<int, Set<String>> get levelGroups => _levelSets.groups;

  /// How many groups the downloaded levels resolve to. One while a single
  /// level is downloaded, which is what an install that never sets a
  /// per-site level stays at.
  int get levelGroupCount => _levelSets.groupCount;

  /// Level [siteLevel] actually runs at once missing tier data is accounted
  /// for. See [resolveDnsLevel].
  int effectiveLevelFor(int? siteLevel) => resolveDnsLevel(
        siteLevel: siteLevel,
        globalLevel: _level,
        downloadedLevels: _levelSets.levels,
      );

  /// Cached Bloom filter built from DNS ∪ ABP blocked domains. Used by the
  /// iOS/macOS JS sub-resource interceptor as a "maybe blocked" prefilter;
  /// the authoritative DNS-vs-ABP decision happens in Dart on hit.
  BloomFilter? _mergedBloomFilter;

  /// Listeners invoked whenever the DNS blocklist changes (download, level
  /// change, clear). [DnsLoaded.mirrorInto] re-pushes to the native
  /// interceptor from here so individual call sites don't each have to
  /// remember to sync.
  final List<VoidCallback> _blocklistChangedListeners = [];

  void addBlocklistChangedListener(VoidCallback listener) {
    _blocklistChangedListeners.add(listener);
  }

  void removeBlocklistChangedListener(VoidCallback listener) {
    _blocklistChangedListeners.remove(listener);
  }

  /// Every live site webview's native interceptor, told its site's level
  /// whenever the partition or the app-wide level moves (DNS-022).
  late ViewBlockers views = ViewBlockers(
    send: _attachNative,
    inForce: levelsInForce,
  );

  static void _attachNative(ViewAttach a) =>
      unawaited(WebInterceptNative.attach(a));

  void _notifyBlocklistChanged() {
    // Invalidate the merged Bloom since the DNS half changed. The
    // ContentBlockerService change path invalidates it too. The DNS hot-path
    // cache is also stale because the groups themselves changed.
    _mergedBloomFilter = null;
    _dnsBlockCache.clear();
    for (final listener in List<VoidCallback>.from(_blocklistChangedListeners)) {
      listener();
    }
  }

  /// Hosts named by ABP `||host^` network-block rules, pushed by
  /// ContentBlockerService whenever its rule set changes. Unioned into
  /// the merged Bloom so the interceptor prefilter trips for ABP-only
  /// hosts (a bloom miss is a hard allow, so without this an ABP network
  /// rule for a host absent from the DNS list never fires on iOS/macOS).
  Set<String> _abpNetworkHosts = <String>{};

  /// Called by ContentBlockerService when its rule set changes. Replaces
  /// the ABP host set and invalidates the merged Bloom. The DNS-only hot
  /// path cache is unaffected because it depends only on the level groups.
  void setAbpNetworkHosts(Set<String> hosts) {
    _abpNetworkHosts = hosts;
    invalidateMergedBloom();
  }

  /// Invalidate the merged Bloom without changing the ABP host set (e.g.
  /// when only the DNS half changed).
  void invalidateMergedBloom() {
    _mergedBloomFilter = null;
  }

  /// DNS-only host-decision cache for the [isBlocked] hot path. Holds the
  /// host's *level mask*, not a blocked/allowed bit: every site then bit-tests
  /// the one cached answer with its own level, so per-site levels cost no
  /// extra entries and no extra walks. In-memory only — no disk persistence —
  /// since the cost of a cold cache after startup is modest (a single cheap
  /// walk per first-seen host) and avoiding the persist debounce keeps
  /// [isBlocked] purely synchronous. Cleared whenever the tiers change.
  ///
  /// Backed by a ring buffer rather than a plain `Map` for the FIFO
  /// eviction path: `_map.keys.first` allocates an iterator on every evict
  /// (~830 ns/call when the working set exceeds the cap). The ring records
  /// insertion order in a fixed `List` and evicts via `_ring[head++ % cap]`
  /// — no allocation per evict. On the realistic single-page workload this
  /// shaves ~50% off per-call cost; on cache-thrash workloads it
  /// eliminates the regression entirely.
  final HostFifoCache<int> _dnsBlockCache =
      HostFifoCache<int>(_maxDomainCacheEntries);

  /// What an earlier build kept of every host every site requested, in
  /// plaintext and never read back for a decision; removed at launch.
  static const _retiredDomainCacheKey = 'dns_domain_cache';
  static const _maxDomainCacheEntries = 5000;


  /// Get (and cache) a Bloom filter built from the DNS blocked domains.
  /// Used as the JS-side prefilter for sub-resource interception. On a
  /// bloom hit the JS interceptor asks Dart for the authoritative
  /// decision (which also asks the adblock engine for ABP rules), so
  /// ABP-only hosts that don't appear in DNS will miss the bloom filter
  /// and round-trip through Dart per-request — acceptable since the
  /// engine itself is microseconds-fast.
  BloomFilter getMergedBlockBloom() {
    if (_mergedBloomFilter != null) return _mergedBloomFilter!;
    final sw = Stopwatch()..start();
    // Only materialise a union when there is something to union in: the DNS
    // half alone is up to ~650K entries, and copying it every rebuild is the
    // kind of transient allocation that shows up as a startup stall.
    final Iterable<String> union;
    final int unionCount;
    if (_abpNetworkHosts.isEmpty) {
      union = _levelSets.domains;
      unionCount = _levelSets.domainCount;
    } else {
      final merged = <String>{..._levelSets.domains, ..._abpNetworkHosts};
      union = merged;
      unionCount = merged.length;
    }
    _mergedBloomFilter = BloomFilter.build(union, fpRate: 0.05);
    sw.stop();
    LogTag.blockBloom.info(
        'Built merged bloom: ${_mergedBloomFilter!.sizeInBytes} bytes, k=${_mergedBloomFilter!.k}, '
        'from ${_levelSets.domainCount} DNS + ${_abpNetworkHosts.length} ABP '
        'host(s) ($unionCount unique) in ${sw.elapsedMilliseconds}ms');
    return _mergedBloomFilter!;
  }

  DnsStats statsForSite(SiteId siteId) {
    return _siteStats.putIfAbsent(siteId, () => DnsStats());
  }

  /// Records [verdict] for [query] against [siteId]. [count] folds repeats
  /// the Android interceptor deduplicated into one log entry.
  void recordVerdict(
    SiteId siteId, {
    required BlockQuery query,
    required BlockVerdict verdict,
    int count = 1,
  }) {
    final host = switch (query) {
      UrlQuery(:final url) => extractHost(url),
      HostQuery(:final host) => host,
    };
    if (host == null || host.isEmpty) return;
    final source = verdict.source;
    final matched = switch ((query, source)) {
      (final UrlQuery url, BlockSource.abp) => url,
      _ => null,
    };
    statsForSite(siteId)
        .record(host, verdict: verdict, matched: matched, count: count);
    // Single funnel for the persisted app-wide report (STATS-002): every
    // DNS/ABP block on every platform passes through here, so the aggregate
    // cannot drift from the per-site counters.
    if (source != null) {
      BlockStatsService.instance.record(
        siteId,
        category: source.category,
        count: count,
        label: host,
      );
    }
    _scheduleNotifyDnsLogListeners();
  }

  void clearStatsForSite(SiteId siteId) {
    _siteStats[siteId]?.clear();
    _scheduleNotifyDnsLogListeners();
  }

  void addDnsLogListener(VoidCallback listener) {
    _dnsLogListeners.add(listener);
  }

  void removeDnsLogListener(VoidCallback listener) {
    _dnsLogListeners.remove(listener);
  }

  /// Coalesce listener notifications across a microtask. The dev-tools UI
  /// only needs one rebuild per batch of recorded requests — without
  /// coalescing, a page load that records hundreds of sub-resources kicks
  /// off hundreds of `setState` calls in <1s, each rebuilding the entire
  /// log `ListView`. The microtask runs before the next frame, so the UI
  /// still updates "live". When no listener is registered the post is a
  /// no-op (early return).
  bool _notifyScheduled = false;
  void _scheduleNotifyDnsLogListeners() {
    if (_dnsLogListeners.isEmpty) return;
    if (_notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(_flushDnsLogListeners);
  }

  void _flushDnsLogListeners() {
    _notifyScheduled = false;
    for (final listener in List<VoidCallback>.from(_dnsLogListeners)) {
      listener();
    }
  }

  /// How far [initialize] got: once [BlockerData.ready], the level sets
  /// are the ones on disk, or none when there are none.
  BlockerData get data => _data;
  BlockerData _data = BlockerData.pending;

  /// Initialize the service by loading the cached blocklist from disk (no
  /// network). Call in main() at app startup.
  /// The app-wide level whose list [_load] found gone, which
  /// [DnsLoaded.refetchPurged] downloads again.
  int? _purgedLevel;

  Future<DnsLoaded> initialize() async {
    await _load();
    return DnsLoaded._(this);
  }

  Future<void> _load() async {
    var level = 0;
    var sets = DnsLevelSets.empty;
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.get(_levelKey);
      level = stored is int ? stored : 0;
      sets = await _loadFromDisk(prefs, level: level);
      await prefs.remove(_retiredDomainCacheKey);
      _data = BlockerData.ready;
    } on FormatException catch (e) {
      LogTag.dnsBlock.error('Error loading cached blocklist: $e');
      _data = BlockerData.unreadable;
    } on IOException catch (e) {
      LogTag.dnsBlock.error('Error loading cached blocklist: $e');
      _data = BlockerData.unreadable;
    } on PlatformException catch (e) {
      LogTag.dnsBlock.error('Error loading cached blocklist: $e');
      _data = BlockerData.unreadable;
    } on IsolateSpawnException catch (e) {
      LogTag.dnsBlock.error('Error loading cached blocklist: $e');
      _data = BlockerData.unreadable;
    }
    _apply(
      sets: sets,
      level: level,
      commit: const Commit.environment(Environment.init),
    );
    if (_data != BlockerData.ready) return;
    // A level is stored only once its list has landed, so a level with no
    // list is one the cache lost (PLATFORM-010).
    if (level > 0 && sets.isEmpty) {
      _purgedLevel = level;
      LogTag.dnsBlock.warning('Level $level was downloaded but its list is '
          'gone; nothing is blocked by it until it is fetched again');
    }
    if (!sets.isEmpty) {
      LogTag.dnsBlock.info(
          'Loaded ${sets.domainCount} domains from cache '
          '(level $level, levels ${sets.levels.toList()..sort()}, '
          '${sets.groupCount} group(s))');
    }
  }

  /// The stored partition, or the pre-mask single-file cache at [level]
  /// migrated the first time this runs after an upgrade; none when neither
  /// is on disk.
  Future<DnsLevelSets> _loadFromDisk(
    SharedPreferences prefs, {
    required int level,
  }) async {
    final stored = await _store.readText(_levelsFileName);
    if (stored != null) {
      // Hundreds of thousands of domains: parsed off the UI isolate, so the
      // other startup inits run beside it instead of after it.
      return compute(_parseLevelSets, stored);
    }
    if (level < 1 || level > kDnsMaxLevel) return DnsLevelSets.empty;
    final legacy = await _store.readText(_legacyCacheFileName);
    if (legacy == null) return DnsLevelSets.empty;
    final builder = DnsLevelSetsBuilder()..startLevel(level);
    for (final domain in listedDomains(legacy).toSet()) {
      builder.add(domain);
    }
    final migrated = builder.build();
    await _store.writeText(_levelsFileName,
        contents: _serializeLevelSets(migrated));
    await _store.delete(_legacyCacheFileName);
    await _persistDownloadedLevels(prefs, levels: migrated.levels);
    return migrated;
  }

  Future<void> _persistDownloadedLevels(
      SharedPreferences prefs, {required Set<int> levels}) async {
    if (levels.isEmpty) {
      await prefs.remove(_downloadedLevelsKey);
      return;
    }
    final sorted = levels.toList()..sort();
    await prefs.setStringList(
        _downloadedLevelsKey, [for (final l in sorted) '$l']);
  }

  /// `#<mask-hex>` section markers, then that group's domains. Domains never
  /// start with `#` — the parser on both sides drops comment lines — so the
  /// marker is unambiguous, and a domain appears exactly once however many
  /// levels name it.
  static String _serializeLevelSets(DnsLevelSets sets) {
    final buf = StringBuffer();
    final masks = sets.groups.keys.toList()..sort();
    for (final mask in masks) {
      buf.writeln('#${mask.toRadixString(16)}');
      for (final domain in sets.groups[mask]!) {
        buf.writeln(domain);
      }
    }
    return buf.toString();
  }

  static DnsLevelSets _parseLevelSets(String text) {
    final builder = DnsLevelSetsBuilder();
    final byMask = <int, List<String>>{};
    var mask = 0;
    for (final line in const LineSplitter().convert(text)) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      if (trimmed.startsWith('#')) {
        mask = int.tryParse(trimmed.substring(1), radix: 16) ?? 0;
        continue;
      }
      if (mask == 0) continue;
      (byMask[mask] ??= <String>[]).add(trimmed);
    }
    // Replay the partition level by level: the builder owns the mask
    // arithmetic, so there is one place that decides what a group means.
    for (var level = 1; level <= kDnsMaxLevel; level++) {
      final bit = dnsLevelBit(level);
      if (!byMask.keys.any((m) => m & bit != 0)) continue;
      builder.startLevel(level);
      for (final entry in byMask.entries) {
        if (entry.key & bit == 0) continue;
        for (final domain in entry.value) {
          builder.add(domain);
        }
      }
    }
    return builder.build();
  }

  /// [_inForce], then every live view told the level its site resolves to
  /// now.
  void _apply({
    required DnsLevelSets sets,
    required int level,
    required Commit commit,
  }) {
    _inForce(sets: sets, level: level, commit: commit);
    views.changed();
  }

  /// The partition and the app-wide level a listener reads, put in force
  /// together: a listener told of one reads the other as it now stands.
  /// The views are not told here: a fold's write of `told` tells them.
  void _inForce({
    required DnsLevelSets sets,
    required int level,
    required Commit commit,
  }) {
    _levelSets = sets;
    _level = level;
    commit.wrote(ModelVar.dns);
    _notifyBlocklistChanged();
  }

  /// Download the domain list for the given level (0-5) and make it the
  /// app-wide level. Tries each mirror URL in order. Level 0 clears every
  /// downloaded level. Returns true on success, false on failure.
  Future<bool> downloadList(int level) async {
    if (level < 0 || level > kDnsMaxLevel) return false;
    final flow = DnsFlow._(this, level: level, appWide: true);
    await _request(
      flow,
      from: level == kDnsLevelOff ? DnsPlace.clear : DnsPlace.download,
    );
    return level == kDnsLevelOff || flow.folded != null;
  }

  /// The level-0 clear's disk work, before the table puts it in force.
  Future<void> _clearStored() async {
    try {
      await _store.delete(_levelsFileName);
      await _store.delete(_legacyCacheFileName);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_levelKey, 0);
      await prefs.remove(_lastUpdatedKey);
      await _persistDownloadedLevels(prefs, levels: const <int>{});
    } on IOException catch (e) {
      LogTag.dnsBlock.error('Error clearing blocklist: $e');
    } on PlatformException catch (e) {
      LogTag.dnsBlock.error('Error clearing blocklist: $e');
    }
  }

  /// [flow] asked for at [from] now: its input step runs before any await
  /// and joins the lists' queue, and the rest of its table runs in the turn
  /// `_mutations` hands it, in the order asked (DNS-019, DNS-021, DNS-022).
  Future<void> _request(DnsFlow flow, {required DnsPlace from}) async {
    final c = StepContext(flow);
    final next = DnsTable.table.runInput(c, from: from);
    await _mutations.run(() => DnsTable.table.run(c, from: next));
  }

  /// A download's fetch and fold, and once it folds, the level recorded:
  /// as the app-wide one when it is, and among the levels downloaded.
  Future<void> _fetchAndFold(DnsFlow flow) async {
    final folded = flow.folded = await _foldLevel(flow.level);
    if (folded == null) return;
    final prefs = await SharedPreferences.getInstance();
    if (flow.appWide) {
      await prefs.setInt(_levelKey, flow.level);
      await prefs.setString(_lastUpdatedKey, DateTime.now().toIso8601String());
    }
    await _persistDownloadedLevels(prefs, levels: folded.levels);
    LogTag.dnsBlock.info(
        '${flow.appWide ? 'Downloaded' : 'Added'} level ${flow.level} '
        '(${folded.domainCount} domains across '
        '${folded.groupCount} group(s))');
  }

  /// Fetch one extra severity level so sites may run at it, without touching
  /// the app-wide level. Idempotent: a level already downloaded succeeds
  /// without a request.
  Future<bool> downloadLevel(int level) async {
    if (level < 1 || level > kDnsMaxLevel) return false;
    final flow = DnsFlow._(this, level: level, appWide: false);
    await _request(flow, from: DnsPlace.addLevel);
    return flow.held || flow.folded != null;
  }

  /// Drop cached levels nothing asks for any more: none that a site in
  /// [listed] asks for (each listed site's own level, null where it follows
  /// the app), nor the app-wide level; a domain no remaining level names
  /// falls out with its last bit. [listed] is read when this is called, so a
  /// level downloaded after that is kept, and so is the app-wide level as it
  /// is when the prune runs: the startup sweep reads the levels before a
  /// download the user started lands, or a site's level fetched before its
  /// Save (DNS-021).
  Future<void> pruneLevels({required Map<SiteId, int?> listed}) => _request(
        DnsFlow._(this, level: kDnsLevelOff, appWide: false)
          ..listed = listed
          ..since = _folds,
        from: DnsPlace.prune,
      );

  /// Folds so far; [_foldedAt] names the fold each level last landed in.
  int _folds = 0;
  final Map<int, int> _foldedAt = {};

  /// Those of [candidates] its turn drops: still held, other than the
  /// app-wide level then, and folded no later than the prune was asked.
  List<int> _drops(DnsFlow flow, {required List<int> candidates}) => [
    for (final l in candidates)
      if (_levelSets.levels.contains(l) &&
          l != _level &&
          (_foldedAt[l] ?? 0) <= flow.since)
        l,
  ]..sort();

  /// A prune's disk work, before the table puts the levels left in force.
  Future<void> _writePruned(DnsFlow flow, {required List<int> drops}) async {
    final builder = DnsLevelSetsBuilder.from(_levelSets);
    for (final level in drops) {
      builder.dropLevel(level);
    }
    final pruned = builder.build();
    await _writeLevelSets(pruned);
    final prefs = await SharedPreferences.getInstance();
    await _persistDownloadedLevels(prefs, levels: pruned.levels);
    flow.folded = pruned;
    LogTag.dnsBlock.info(
        'Dropped unused blocklist levels $drops '
        '(${pruned.domainCount} domains left)');
  }

  /// Download [level]'s list and fold it into the partition, setting its bit
  /// on the domains it names and clearing it on the ones it does not, and
  /// write it; the caller puts it in force. The raw body is parsed into a
  /// set that is dropped as soon as the fold is done; only the partition
  /// survives. Null when the list could not be had.
  Future<DnsLevelSets?> _foldLevel(int level) async {
    final body = await _fetchLevelBody(level);
    if (body == null) return null;
    final builder = DnsLevelSetsBuilder.from(_levelSets)..startLevel(level);
    for (final domain in listedDomains(body).toSet()) {
      builder.add(domain);
    }
    final folded = builder.build();
    await _writeLevelSets(folded);
    _foldedAt[level] = ++_folds;
    return folded;
  }

  Future<void> _writeLevelSets(DnsLevelSets sets) async {
    if (sets.isEmpty) {
      await _store.delete(_levelsFileName);
      return;
    }
    await _store.writeText(_levelsFileName,
        contents: _serializeLevelSets(sets));
  }

  /// Fetch [level]'s list body.
  Future<String?> _fetchLevelBody(int level) async {
    final filePath = _levelFiles[level];
    if (filePath == null) return null;
    return fetchDomainList(hageziMirrorUrls(filePath), tag: LogTag.dnsBlock);
  }

  /// Check if a URL should be blocked by the DNS blocklist. Synchronous
  /// hot path — called per navigation and (on iOS) per JS-interceptor
  /// roundtrip. Backed by [_dnsBlockCache] so a domain repeated dozens of
  /// times within a single page (the common case) only walks once.
  ///
  /// Host extraction uses [extractHost] rather than `Uri.tryParse`: full
  /// RFC 3986 validation is unnecessary, we only need scheme://host[:port],
  /// and [extractHost] handles userinfo, IPv6 brackets, and case-folding
  /// without allocating intermediate `Uri` objects. The scenarios
  /// `Uri.tryParse` rejects (relative URLs, opaque schemes like `data:` /
  /// `about:`) are also rejected here, with the same observable behavior:
  /// return false.
  bool isBlocked(String url) => isBlockedAtLevel(url, level: _level);

  /// [isBlocked] at a specific severity level — what a site with its own
  /// level runs. The tier lookup is shared, so this costs the same as the
  /// app-wide check.
  bool isBlockedAtLevel(String url, {required int level}) {
    if (level <= kDnsLevelOff || _levelSets.isEmpty) return false;
    final host = extractHost(url);
    if (host == null || host.isEmpty) return false;
    return isHostBlockedAtLevel(host, level: level);
  }

  bool isHostBlockedAtLevel(String host, {required int level}) {
    if (level <= kDnsLevelOff || level > kDnsMaxLevel) return false;
    if (_levelSets.isEmpty || host.isEmpty) return false;
    return hostLevelMask(host) & dnsLevelBit(level) != 0;
  }

  /// Which levels name [host] (or a parent domain), as a mask; 0 when none
  /// does. Cached, so repeat hosts within a page walk the groups once
  /// however many sites at however many levels ask — the one cached number
  /// answers all of them with a bit test.
  int hostLevelMask(String host) {
    if (host.isEmpty) return 0;
    final cached = _dnsBlockCache[host];
    if (cached != null) return cached;
    final mask = _levelSets.maskOf(host);
    _dnsBlockCache.put(host, value: mask);
    return mask;
  }

  /// Apply a DNS severity level restored from a settings backup.
  ///
  /// A backup carries only the chosen level (user intent), never the
  /// downloaded domain blob. This persists the level so the App Settings
  /// slider reflects the user's choice; the user re-downloads from there to
  /// repopulate the tiers. Every cached level is dropped along the way: the
  /// files are not tagged with the level they were fetched at beyond their
  /// name, and a per-site level the import brought in has no tier here yet.
  /// Out-of-range levels, and an import that names the level already in
  /// force, are no-ops. Tiers no site wants are reclaimed by the startup
  /// sweep rather than here.
  Future<void> applyImportedLevel(int level) async {
    if (level < 0 || level > kDnsMaxLevel) return;
    await _request(
      DnsFlow._(this, level: level, appWide: true),
      from: DnsPlace.import,
    );
  }

  /// An import's disk work, before the table puts its level in force with
  /// no list held.
  Future<void> _clearForImport(DnsFlow flow) async {
    try {
      await _store.delete(_levelsFileName);
      await _store.delete(_legacyCacheFileName);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_levelKey, flow.level);
      await prefs.remove(_lastUpdatedKey);
      await _persistDownloadedLevels(prefs, levels: const <int>{});
    } on IOException catch (e) {
      LogTag.dnsBlock.error('Error applying imported level: $e');
    } on PlatformException catch (e) {
      LogTag.dnsBlock.error('Error applying imported level: $e');
    }
    flow.folded = DnsLevelSets.empty;
  }

  /// Get the last time the blocklist was downloaded, or null if never.
  Future<DateTime?> getLastUpdated() async {
    final prefs = await SharedPreferences.getInstance();
    final timestamp = prefs.getString(_lastUpdatedKey);
    if (timestamp == null) return null;
    return DateTime.tryParse(timestamp);
  }

  /// Load one level's domains from a raw string, as if it had just been
  /// downloaded at [level] and made the app-wide level.
  @visibleForTesting
  void loadDomainsFromString(String data, {int level = 1}) {
    final domains = listedDomains(data).toSet();
    if (domains.isEmpty) {
      _apply(
        sets: DnsLevelSets.empty,
        level: level,
        commit: const Commit.environment(Environment.init),
      );
      return;
    }
    final builder = DnsLevelSetsBuilder()..startLevel(level);
    for (final domain in domains) {
      builder.add(domain);
    }
    _apply(
      sets: builder.build(),
      level: level,
      commit: const Commit.environment(Environment.init),
    );
  }

  /// Load several levels at once, as if each had been downloaded. Keys are
  /// levels, values raw list bodies.
  @visibleForTesting
  void loadLevelsFromStrings(Map<int, String> byLevel, {int? globalLevel}) {
    final levels = byLevel.keys.toList()..sort();
    final builder = DnsLevelSetsBuilder();
    for (final level in levels) {
      builder.startLevel(level);
      for (final domain in listedDomains(byLevel[level]!).toSet()) {
        builder.add(domain);
      }
    }
    _apply(
      sets: builder.build(),
      level: globalLevel ?? (levels.isEmpty ? 0 : levels.last),
      commit: const Commit.environment(Environment.init),
    );
  }

  /// The stored form of the current partition, for tests that need to prove
  /// a round-trip through disk preserves every level's membership.
  @visibleForTesting
  String serializeLevelSetsForTest() => _serializeLevelSets(_levelSets);

  @visibleForTesting
  void loadLevelSetsFromSerialized(String text, {int? globalLevel}) {
    _apply(
      sets: _parseLevelSets(text),
      level: globalLevel ?? _level,
      commit: const Commit.environment(Environment.init),
    );
  }

  /// Whether a freshly downloaded body is a domain list at all. Guards the
  /// download path only: a mirror that answers 200 with an HTML error page
  /// or a truncated body must not overwrite a working cached blocklist.
  /// Samples the head rather than the whole set — a real list is uniform,
  /// and a bad one goes wrong from the first entry.
  static bool looksLikeDomainList(Iterable<String> domains,
      {bool tlds = false}) {
    final enough = tlds ? _minPlausibleTlds : _minPlausibleDomains;
    var count = 0;
    for (final d in domains) {
      if (count < 50 &&
          ((!tlds && !d.contains('.')) || d.contains(' ') || d.contains('<'))) {
        return false;
      }
      if (++count >= enough) return true;
    }
    return false;
  }

  /// Drop every piece of in-memory state so a test can drive [initialize]
  /// from a known-empty service. The singleton outlives a test otherwise, and
  /// the storage paths are exactly what needs exercising from cold.
  @visibleForTesting
  void resetForTest() {
    _data = BlockerData.pending;
    _purgedLevel = null;
    _folds = 0;
    _foldedAt.clear();
    _levelSets = DnsLevelSets.empty;
    _level = 0;
    _mergedBloomFilter = null;
    _abpNetworkHosts = <String>{};
    _dnsBlockCache.clear();
    _siteStats.clear();
    _storeOverride = null;
    _holder = null;
    _waiting = const [];
    views = ViewBlockers(send: _attachNative, inForce: levelsInForce);
  }

  FileStore? _storeOverride;

  /// Cache directory for the downloaded blocklist. Swappable for tests and
  /// the design gallery.
  @visibleForTesting
  set store(FileStore store) => _storeOverride = store;

  FileStore get _store => _storeOverride ??= defaultFileStore('dns_blocklist', kind: StoreKind.cache);
}

/// The partition and the app-wide level in force, as the model's `dns`:
/// the level and the levels downloaded.
@immutable
final class DnsInForce {
  const DnsInForce({required this.level, required this.levels});

  final int level;
  final Set<int> levels;

  @override
  bool operator ==(Object other) =>
      other is DnsInForce &&
      other.level == level &&
      setEquals(other.levels, levels);

  @override
  int get hashCode => Object.hash(level, Object.hashAllUnordered(levels));

  @override
  String toString() => 'DnsInForce($level, $levels)';
}

/// The places a change of the lists waits at, as `activation.tla` names
/// them: the five requests, the lists' turn each waits for, the fetch and
/// fold, the clear's, prune's and import's disk work, and the end.
enum DnsPlace {
  download,
  addLevel,
  clear,
  prune,
  import,
  downloadTurn,
  addLevelTurn,
  clearTurn,
  pruneTurn,
  importTurn,
  dFold,
  dCleared,
  dPruned,
  dImported,
  done,
}

/// One download as its table runs it: the service, the level asked for,
/// whether it becomes the app-wide level, and what the fold made.
final class DnsFlow {
  DnsFlow._(this.service, {required this.level, required this.appWide});

  final DnsBlockService service;
  final int level;
  final bool appWide;
  DnsLevelSets? folded;

  /// The level was downloaded already: nothing to fetch.
  bool held = false;

  /// A prune's: the level each listed site asks for as it was asked, and
  /// the folds there had been then (DNS-021).
  Map<SiteId, int?> listed = const {};
  int since = 0;
}

extension DnsTable on DnsBlockService {
  /// The table a download runs from, printed into the model (DNS-019,
  /// DNS-021, DNS-022).
  static StepTable<DnsFlow, DnsPlace> get table => _dnsTable;
}

final _dnsKind = Field<FlowKind, DnsFlow>(FlowField.kind);
final _dnsLvl = Field<int, DnsFlow>(FlowField.lvl);
final _dnsAppWide = Field<bool, DnsFlow>(FlowField.appWide);

/// The partition and the app-wide level: written only here, by the fold's
/// one apply, so a view told of it reads both as they now stand.
final _dnsInForce = committed<DnsInForce, DnsFlow>(
  ModelVar.dns,
  read: (w) => DnsInForce(
    level: w.service._level,
    levels: w.service._levelSets.levels,
  ),
  write: (w, {required to, required commit}) {
    final folded = w.folded!;
    assert(
      setEquals(folded.levels, to.levels),
      'the fold made levels ${folded.levels}, the model ${to.levels}',
    );
    w.service._inForce(sets: folded, level: to.level, commit: commit);
  },
);

/// The level each live view told its interceptor (DNS-022): a table's write
/// tells each view the level the model gives its site.
final _dnsTold = Mutable<Map<SiteId, int>, DnsFlow>(
  ModelVar.told,
  read: (w) => w.service.views.told,
  write: (w, {required to}) => w.service.views.tell(to),
);

final _dnsSiteLevel = Indexed<SiteId, int, DnsFlow>.fixed(
  ModelConst.siteLevel,
  read: (w, {required at}) =>
      w.service.views.siteLevels[at] ?? kDnsLevelFollow,
);

/// The lists' turn (the model's `Dns` lock): its holder and its queue,
/// the service's, written only by the steps below through [Turns]' acts.
final _dnsTurns = Turns<DnsFlow>(
  Lock.dns,
  holder: Mutable(
    ModelVar.dnsHolder,
    read: (w) => w.service._holder,
    write: (w, {required to}) => w.service._holder = to,
  ),
  queue: Mutable(
    ModelVar.dnsQueue,
    read: (w) => w.service._waiting,
    write: (w, {required to}) => w.service._waiting = to,
  ),
);

/// What a DNS flow's calls do and keep for the step after them, which
/// writes the model's `dns` and `told` itself: the list fetched and folded
/// in, or every list deleted.
final _dnsFold = Port<DnsFold, DnsFlow>(
  'fold',
  reads: const {},
  changes: const {},
  of: (w) => (
    fold: () => w.service._fetchAndFold(w),
    clear: () async {
      await w.service._clearStored();
      w.folded = DnsLevelSets.empty;
    },
    failed: () => w.folded == null,
    held: () => w.held = true,
  ),
);

/// [_dnsFold]'s interface.
typedef DnsFold = ({
  Future<void> Function() fold,
  Future<void> Function() clear,
  bool Function() failed,
  void Function() held,
});

/// What a prune may drop as it is asked, what its turn drops of that, and
/// its disk work; and an import's.
final _dnsTrim = Port<DnsTrim, DnsFlow>(
  'trim',
  reads: {ModelVar.dns},
  changes: const {},
  of: (w) => (
    drops: ({required candidates}) =>
        w.service._drops(w, candidates: candidates),
    prune: ({required drops}) => w.service._writePruned(w, drops: drops),
    import: () => w.service._clearForImport(w),
  ),
);

/// [_dnsTrim]'s interface.
typedef DnsTrim = ({
  List<int> Function({required List<int> candidates}) drops,
  Future<void> Function({required List<int> drops}) prune,
  Future<void> Function() import,
});

/// Whether the fetch failed: in the model, a world whose every mirror
/// fails (`DnsFetchFails`).
final _dnsFails = Expr.ofConstant<bool, DnsFlow>(
  ModelConst.dnsFetchFails,
  run: (c) => _dnsFold.from(c).failed(),
);

/// The levels a download may pick (`DnsLevels`): the one asked, in the
/// code.
final _dnsLevels = Constant<List<int>, DnsFlow>(
  ModelConst.dnsLevels,
  read: (w) => [w.level],
).value;
final _dnsEachLevel = Pick<int, DnsFlow>(_dnsLevels);

final _dnsViews = Constant<Iterable<SiteId>, DnsFlow>(
  ModelConst.sites,
  read: (w) => w.service.views.told.keys,
).value;

final _dnsS = Bound<SiteId, DnsFlow>('s');
final _dnsResolve = resolveLevelDef<DnsFlow>();

/// What each live view is told once [level] and [levels] are in force: the
/// level its site resolves to under them.
Write<DnsFlow> _toldUnder({
  required Expr<int, DnsFlow> level,
  required Expr<Iterable<int>, DnsFlow> levels,
}) => _dnsTold.becomes(
  _dnsViews.mapTo(
    _dnsS,
    to: Expr.choose(
      when: _dnsTold.value.at(_dnsS.it).eq(Expr.constant(-1)),
      then: Expr.constant(-1),
      otherwise: _dnsResolve.call([
        _dnsSiteLevel.at(_dnsS.it),
        level,
        levels,
      ]),
    ),
  ),
);

/// The app-wide level once the fold lands, and the levels downloaded.
final _dnsNewLevel = Expr.choose(
  when: _dnsAppWide.value,
  then: _dnsLvl.value,
  otherwise: _dnsInForce.value.part('lvl', get: (d) => d.level),
);
final _dnsNewLevels = _dnsInForce.value
    .part<Iterable<int>>('levels', get: (d) => d.levels)
    .union(_dnsLvl.value.asSet);

/// What a download's fold writes ([DnsPlace.dFold]): the lists and level
/// in force, and what each live view is told, at a level and over the
/// levels downloaded; [levelInForce] is the app-wide level before it.
typedef DnsFoldWrites = ({
  Write<DnsFlow> inForce,
  Expr<int, DnsFlow> levelInForce,
  Expr<Iterable<int>, DnsFlow> newLevels,
  Write<DnsFlow> Function({
    required Expr<int, DnsFlow> level,
    required Expr<Iterable<int>, DnsFlow> levels,
  })
  toldUnder,
});

final DnsFoldWrites dnsFoldWrites = (
  inForce: _dnsInForce.becomes(
    record(
      {'lvl': _dnsNewLevel, 'levels': _dnsNewLevels},
      run: (c) => DnsInForce(
        level: _dnsNewLevel.run(c),
        levels: _dnsNewLevels.run(c).toSet(),
      ),
    ),
  ),
  levelInForce: _dnsInForce.value.part('lvl', get: (d) => d.level),
  newLevels: _dnsNewLevels,
  toldUnder: _toldUnder,
);

final _dnsOff = Expr.constant<int, DnsFlow>(kDnsLevelOff);
final _dnsNoLevels = Expr.constant<Iterable<int>, DnsFlow>(
  const <int>[],
  tla: '{}',
);

/// The level asked for is downloaded already.
final _dnsHeld = _dnsInForce.value
    .part<Iterable<int>>('levels', get: (d) => d.levels)
    .has(_dnsLvl.value);

final _dnsDrops = Field<List<int>, DnsFlow>(FlowField.drops);
final _dnsLevelInForce = _dnsInForce.value.part('lvl', get: (d) => d.level);
final _dnsLeft = _dnsInForce.value
    .part<Iterable<int>>('levels', get: (d) => d.levels)
    .less(_dnsDrops.value);

/// The sites listed as the prune was asked, and the level each asks for.
final _dnsListed = Expr.base<Iterable<SiteId>, DnsFlow>(
  BaseOp.listed,
  args: const [],
  run: (c) => _dnsAsked.from(c).keys,
);
final _dnsAsked = Port<Map<SiteId, int?>, DnsFlow>(
  'asked',
  reads: const {},
  changes: const {},
  of: (w) => w.listed,
);
final _dnsListedLevel = Indexed<SiteId, int, DnsFlow>.fixed(
  ModelConst.siteLevel,
  read: (w, {required at}) => w.listed[at] ?? kDnsLevelFollow,
);
final _dnsListedSite = Bound<SiteId, DnsFlow>('s');

/// The levels a prune may drop as it is asked (DNS-021): any held but the
/// app-wide level and those a listed site asks for. The code drops all of
/// them its turn finds still held.
final _dnsEachDrop = Pick<List<int>, DnsFlow>(
  () {
    final levels = _dnsInForce.value
        .part<Iterable<int>>('levels', get: (d) => d.levels)
        .without(_dnsLevelInForce)
        .less(
          _dnsListed.image(
            _dnsListedSite,
            to: _dnsListedLevel.at(_dnsListedSite.it),
          ),
        );
    return levels.anySubset(taken: (c) => [...levels.run(c)]..sort());
  }(),
  name: 'dr',
);

/// Those of them its turn drops: still held and not the app-wide level by
/// then. The code's are one of these: less any a fold since it was asked
/// brought.
final _dnsEachTurnDrop = Pick<List<int>, DnsFlow>(
  _dnsDrops.value
      .intersect(
        _dnsInForce.value.part<Iterable<int>>('levels', get: (d) => d.levels),
      )
      .without(_dnsLevelInForce)
      .anySubset(
        taken: (c) => _dnsTrim.from(c).drops(candidates: _dnsDrops.of(c)),
      ),
  name: 'dt',
);

/// The app-wide level an import names: off, or one a download may pick.
final _dnsEachImport = Pick<int, DnsFlow>(
  Expr.constant<List<int>, DnsFlow>(const [kDnsLevelOff], tla: '{0}')
      .union(_dnsLevels),
  name: 'il',
  // The import's own level, which the union puts last.
  first: (c, {required among}) => among.last,
);

final StepTable<DnsFlow, DnsPlace> _dnsTable = StepTable(
  DnsPlace.values,
  ending: {DnsPlace.done},
  vars: [_dnsInForce, _dnsTold, _dnsTurns.holder, _dnsTurns.queue],
  at: (place) => switch (place) {
    // The user downloads a level as the app-wide one (DNS-019).
    DnsPlace.download => Step.input(
      ActivationStep.dnsDownload,
      pick: _dnsEachLevel,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _dnsKind.becomes(Expr.constant(FlowKind.dns)),
          _dnsLvl.becomes(_dnsEachLevel.it),
          _dnsAppWide.becomes(Expr.constant(true)),
          _dnsTurns.enqueue,
        ],
        next: to(DnsPlace.downloadTurn),
      ),
    ),
    DnsPlace.downloadTurn => Step(
      ActivationStep.grantDnsDownload,
      holds: null,
      granted: Lock.dns,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [_dnsTurns.takeTurn],
        next: to(DnsPlace.dFold),
      ),
    ),
    // A site's level asks for a list (DNS-021).
    DnsPlace.addLevel => Step.input(
      ActivationStep.dnsAddLevel,
      pick: _dnsEachLevel,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _dnsKind.becomes(Expr.constant(FlowKind.dns)),
          _dnsLvl.becomes(_dnsEachLevel.it),
          _dnsAppWide.becomes(Expr.constant(false)),
          _dnsTurns.enqueue,
        ],
        next: to(DnsPlace.addLevelTurn),
      ),
    ),
    // One downloaded by the time its turn comes costs no request.
    DnsPlace.addLevelTurn => Step(
      ActivationStep.grantDnsAddLevel,
      holds: null,
      granted: Lock.dns,
      branches: [
        Branch(
          StepOutcome.skip,
          when: _dnsHeld,
          then: [
            _dnsTurns.passTurn,
            Note((c) => _dnsFold.from(c).held()),
          ],
          next: to(DnsPlace.done),
        ),
      ],
      otherwise: Otherwise(
        StepOutcome.go,
        then: [_dnsTurns.takeTurn],
        next: to(DnsPlace.dFold),
      ),
    ),
    // The list fetched and folded in: the partition and the app-wide level
    // in force together, so every live view is told the level its site
    // resolves to now (DNS-022). One no mirror answers changes nothing and
    // lets the turn go.
    DnsPlace.dFold => Step(
      ActivationStep.dnsFolded,
      holds: _dnsTurns.held,
      call: Call.on(
        _dnsFold,
        run: (c) => c.api.fold(),
        writes: const [],
      ),
      branches: [
        Branch(
          StepOutcome.bail,
          when: _dnsFails,
          then: [_dnsTurns.release],
          next: to(DnsPlace.done),
        ),
      ],
      otherwise: Otherwise(
        StepOutcome.go,
        then: [
          Act.of([
            dnsFoldWrites.inForce,
            dnsFoldWrites.toldUnder(level: _dnsNewLevel, levels: _dnsNewLevels),
          ]),
          modelOnly(
            'seen\' = seen \\cup (IF \\E s \\in Sites : told\'[s] > 0 '
            'THEN {"dnsTells"} ELSE {})',
            writes: {ModelVar.seen},
            reads: const Reads(vars: {ModelVar.seen, ModelVar.told}),
          ),
          _dnsTurns.release,
        ],
        next: to(DnsPlace.done),
      ),
    ),
    // The user turns DNS blocking off (level 0): every list goes.
    DnsPlace.clear => Step.input(
      ActivationStep.dnsClear,
      enabled: _dnsLevels.isNotEmpty,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _dnsKind.becomes(Expr.constant(FlowKind.dns)),
          _dnsLvl.becomes(Expr.constant(kDnsLevelOff)),
          _dnsAppWide.becomes(Expr.constant(true)),
          _dnsTurns.enqueue,
        ],
        next: to(DnsPlace.clearTurn),
      ),
    ),
    DnsPlace.clearTurn => Step(
      ActivationStep.grantDnsClear,
      holds: null,
      granted: Lock.dns,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [_dnsTurns.takeTurn],
        next: to(DnsPlace.dCleared),
      ),
    ),
    // The lists deleted from disk; then nothing is downloaded and every
    // live view is told off, as one write.
    DnsPlace.dCleared => Step(
      ActivationStep.dnsCleared,
      holds: _dnsTurns.held,
      call: Call.on(
        _dnsFold,
        run: (c) => c.api.clear(),
        writes: const [],
      ),
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          Act.of([
            _dnsInForce.becomes(
              record(
                {'lvl': _dnsOff, 'levels': _dnsNoLevels},
                run: (_) =>
                    const DnsInForce(level: kDnsLevelOff, levels: <int>{}),
              ),
            ),
            _toldUnder(level: _dnsOff, levels: _dnsNoLevels),
          ]),
          _dnsTurns.release,
        ],
        next: to(DnsPlace.done),
      ),
    ),
    // The startup sweep asks to drop the levels nothing asks for any more
    // (DNS-021).
    DnsPlace.prune => Step.input(
      ActivationStep.dnsPrune,
      pick: _dnsEachDrop,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _dnsKind.becomes(Expr.constant(FlowKind.dns)),
          _dnsDrops.becomes(_dnsEachDrop.it),
          _dnsTurns.enqueue,
        ],
        next: to(DnsPlace.pruneTurn),
      ),
    ),
    // In its turn, of those, the ones still held and not the app-wide level.
    DnsPlace.pruneTurn => Step(
      ActivationStep.grantDnsPrune,
      holds: null,
      granted: Lock.dns,
      pick: _dnsEachTurnDrop,
      branches: [
        Branch(
          StepOutcome.skip,
          when: _dnsEachTurnDrop.it.isEmpty,
          then: [_dnsTurns.passTurn],
          next: to(DnsPlace.done),
        ),
      ],
      otherwise: Otherwise(
        StepOutcome.go,
        then: [
          _dnsDrops.becomes(_dnsEachTurnDrop.it),
          _dnsTurns.takeTurn,
        ],
        next: to(DnsPlace.dPruned),
      ),
    ),
    // The levels left written; then they are in force and every live view
    // is told the level its site resolves to under them, as one write.
    DnsPlace.dPruned => Step(
      ActivationStep.dnsPruned,
      holds: _dnsTurns.held,
      call: Call.on(
        _dnsTrim,
        run: (c) => c.api.prune(drops: _dnsDrops.of(c)),
        writes: const [],
      ),
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          Act.of([
            _dnsInForce.becomes(
              record(
                {'lvl': _dnsLevelInForce, 'levels': _dnsLeft},
                run: (c) => DnsInForce(
                  level: _dnsLevelInForce.run(c),
                  levels: _dnsLeft.run(c).toSet(),
                ),
              ),
            ),
            _toldUnder(level: _dnsLevelInForce, levels: _dnsLeft),
          ]),
          _dnsTurns.release,
        ],
        next: to(DnsPlace.done),
      ),
    ),
    // A settings import names the app-wide level.
    DnsPlace.import => Step.input(
      ActivationStep.dnsImport,
      pick: _dnsEachImport,
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          _dnsKind.becomes(Expr.constant(FlowKind.dns)),
          _dnsLvl.becomes(_dnsEachImport.it),
          _dnsAppWide.becomes(Expr.constant(true)),
          _dnsTurns.enqueue,
        ],
        next: to(DnsPlace.importTurn),
      ),
    ),
    // The one in force by the time its turn comes changes nothing.
    DnsPlace.importTurn => Step(
      ActivationStep.grantDnsImport,
      holds: null,
      granted: Lock.dns,
      branches: [
        Branch(
          StepOutcome.skip,
          when: _dnsLvl.value.eq(_dnsLevelInForce),
          then: [_dnsTurns.passTurn],
          next: to(DnsPlace.done),
        ),
      ],
      otherwise: Otherwise(
        StepOutcome.go,
        then: [_dnsTurns.takeTurn],
        next: to(DnsPlace.dImported),
      ),
    ),
    // The lists deleted from disk; then the imported level is in force with
    // none held until one is fetched again, and every live view is told it,
    // as one write.
    DnsPlace.dImported => Step(
      ActivationStep.dnsImported,
      holds: _dnsTurns.held,
      call: Call.on(
        _dnsTrim,
        run: (c) => c.api.import(),
        writes: const [],
      ),
      otherwise: Otherwise(
        StepOutcome.none,
        then: [
          Act.of([
            _dnsInForce.becomes(
              record(
                {'lvl': _dnsLvl.value, 'levels': _dnsNoLevels},
                run: (c) => DnsInForce(
                  level: _dnsLvl.value.run(c),
                  levels: const <int>{},
                ),
              ),
            ),
            _toldUnder(level: _dnsLvl.value, levels: _dnsNoLevels),
          ]),
          _dnsTurns.release,
        ],
        next: to(DnsPlace.done),
      ),
    ),
    DnsPlace.done => const Leaves(),
  },
);

/// [DnsBlockService] once [DnsBlockService.initialize] has run, which alone
/// makes one: startup work that reads the level sets takes this.
extension type const DnsLoaded._(DnsBlockService _service)
    implements DnsBlockService {
  /// Android's interceptor answers from the raw level sets: sent now, and
  /// again each time they change.
  Future<void> mirrorInto(NativeIntercept native) async {
    addBlocklistChangedListener(() => native.sendDnsLevelGroups(levelGroups));
    if (hasBlocklist) await native.sendDnsLevelGroups(levelGroups);
  }

  /// Downloads again the app-wide level whose list the cache lost, as the
  /// level's download button would (PLATFORM-010).
  Future<bool> refetchPurged() async {
    final level = _service._purgedLevel;
    _service._purgedLevel = null;
    if (level == null) return false;
    return downloadList(level);
  }
}
