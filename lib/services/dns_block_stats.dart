import 'package:webspace/services/block_decision.dart';
import 'package:webspace/services/block_stats_engine.dart';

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
    assert(limit >= 0, 'a limit takes no hosts or more');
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
