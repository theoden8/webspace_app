import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/block_stats_engine.dart';
import 'package:webspace/services/block_stats_service.dart';
import 'package:webspace/services/settings_backup.dart';
import 'package:webspace/settings/app_prefs.dart';

import 'helpers/memory_block_stats_store.dart';

/// Smallest slice the fake clock is advanced by, to straddle a timer.
const Duration _tick = Duration(milliseconds: 1);

/// Boot the service from inside a fake zone. Every future it awaits has to be
/// created there too — a `Future` born in the real zone schedules its
/// continuations on the real microtask queue, which the fake clock never
/// drains, so the flush would appear never to finish.
BlockStatsService _bootInFakeZone(
    FakeAsync async, {required MemoryBlockStatsDetailStore detailStore}) {
  SharedPreferences.setMockInitialValues({});
  final service = BlockStatsService.instance;
  unawaited(service.initialize(detailStore: detailStore));
  async.flushMicrotasks();
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// One device's encrypted detail blob: shared by every service instance a
  /// test builds, so resetting the singleton models a relaunch rather than a
  /// factory reset.
  late MemoryBlockStatsDetailStore detailStore;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    BlockStatsService.resetInstanceForTest();
    detailStore = MemoryBlockStatsDetailStore();
  });

  group('site scope gating (ARCH-006)', () {
    test('a site that never declared its scope contributes nothing', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);

      service.record(SiteId('undeclared-site'),
          category: BlockCategory.filterList, count: 5);

      expect(service.engine.allTimeTotal, 0);
    });

    test('an app-tier site contributes once declared', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('app-site'), contributes: true);

      service.record(SiteId('app-site'), category: BlockCategory.filterList, count: 5);

      expect(service.engine.allTimeTotal, 5);
    });

    test('an archive-tier site is ignored and leaves no persisted trace (STATS-005)',
        () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('archive-site'), contributes: false);

      service.record(SiteId('archive-site'),
          category: BlockCategory.filterList, count: 12);
      service.record(SiteId('archive-site'),
          category: BlockCategory.dnsBlocklist, count: 3);
      await service.flush();

      final prefs = await SharedPreferences.getInstance();
      expect(service.engine.allTimeTotal, 0);
      expect(prefs.getString(BlockStatsService.prefsKey), isNull);
    });

    test('moving a site into the archive stops its contributions', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('moving-site'), contributes: true);
      service.record(SiteId('moving-site'),
          category: BlockCategory.filterList, count: 2);

      service.setSiteContributes(SiteId('moving-site'), contributes: false);
      service.record(SiteId('moving-site'),
          category: BlockCategory.filterList, count: 40);

      expect(service.engine.allTimeTotal, 2);
    });
  });

  group('persistence (STATS-002)', () {
    test('counters survive a restart', () async {
      final first = BlockStatsService.instance;
      await first.initialize(detailStore: detailStore);
      first.setSiteContributes(SiteId('site'), contributes: true);
      first.record(SiteId('site'), category: BlockCategory.filterList, count: 8);
      first.record(SiteId('site'), category: BlockCategory.trackingParam, count: 2);
      await first.flush();

      BlockStatsService.resetInstanceForTest();
      final second = BlockStatsService.instance;
      await second.initialize(detailStore: detailStore);

      expect(second.engine.allTimeTotal, 10);
      expect(second.engine.allTimeFor(BlockCategory.trackingParam), 2);
    });

    test('a corrupt stored blob starts from empty instead of crashing',
        () async {
      SharedPreferences.setMockInitialValues({
        BlockStatsService.prefsKey: 'not json at all',
      });

      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);

      expect(service.engine.allTimeTotal, 0);
    });

    test('reset zeroes the persisted payload', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'), category: BlockCategory.filterList, count: 4);
      await service.flush();

      await service.reset();

      final prefs = await SharedPreferences.getInstance();
      final stored = jsonDecode(prefs.getString(BlockStatsService.prefsKey)!);
      expect(stored['allTime'], isEmpty);
      expect(stored['days'], isEmpty);
    });

    test('the counters never reach a settings export (STATS-006)', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'), category: BlockCategory.filterList, count: 4242);
      await service.flush();

      final prefs = await SharedPreferences.getInstance();
      final backup = SettingsBackupService.createBackup(
        webViewModels: const [],
        webspaces: const [],
        themeMode: 0,
        globalPrefs: readExportedAppPrefs(prefs),
      );
      final exported = SettingsBackupService.exportToJson(backup);

      expect(AppPref.values.map((p) => p.key),
          isNot(contains(BlockStatsService.prefsKey)));
      expect(exported, isNot(contains(BlockStatsService.prefsKey)));
      expect(exported, isNot(contains('4242')));
    });

    test('initialize is idempotent and does not discard live counts', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'), category: BlockCategory.dnsBlocklist, count: 3);

      await service.initialize(detailStore: detailStore);

      expect(service.engine.allTimeTotal, 3);
    });
  });

  group('itemised detail (STATS-008)', () {
    test('a label reaches the detail but never the plaintext blob', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);

      service.record(SiteId('site'), category: BlockCategory.dnsBlocklist,
          count: 2, label: 'ads.example');
      await service.flush();

      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(BlockStatsService.prefsKey)!;
      expect(service.detail.topItems(BlockCategory.dnsBlocklist).single.label,
          'ads.example');
      expect(stored, isNot(contains('ads.example')));
      expect(stored, isNot(contains('site')));
    });

    test('an undeclared site leaves no detail either', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);

      service.record(SiteId('archive-site'), category: BlockCategory.filterList,
          label: 'tracker.example');

      expect(service.detail.isEmpty, isTrue);
      expect(detailStore.payload, isNull);
    });

    test('reset clears the detail with the counters', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'),
          category: BlockCategory.localCdn, label: 'cdn.example');

      await service.reset();

      expect(service.engine.allTimeTotal, 0);
      expect(service.detail.isEmpty, isTrue);
    });
  });

  group('detail persistence (STATS-009)', () {
    test('items and per-site counts survive a restart', () async {
      final first = BlockStatsService.instance;
      await first.initialize(detailStore: detailStore);
      first.setSiteContributes(SiteId('site-a'), contributes: true);
      first.record(SiteId('site-a'), category: BlockCategory.dnsBlocklist,
          count: 3, label: 'ads.example');
      first.record(SiteId('site-a'), category: BlockCategory.dnsBlocklist,
          label: 'beacon.example');
      await first.flush();

      BlockStatsService.resetInstanceForTest();
      final second = BlockStatsService.instance;
      await second.initialize(detailStore: detailStore);

      final items = second.detail.topItems(BlockCategory.dnsBlocklist);
      expect(items.map((i) => i.label).toList(),
          ['ads.example', 'beacon.example']);
      expect(items.first.count, 3);
      expect(second.detail.siteCounts(BlockCategory.dnsBlocklist).single.key,
          'site-a');
    });

    test('a block recorded before the load is folded in, not overwritten',
        () async {
      detailStore.payload = jsonEncode({
        'v': 1,
        'cats': {
          'dns': {
            'items': [
              ['ads.example', 5, DateTime.now().millisecondsSinceEpoch],
            ],
          },
        },
      });

      final service = BlockStatsService.instance;
      service.setSiteContributes(SiteId('site-a'), contributes: true);
      final loading = service.initialize(detailStore: detailStore);
      service.record(SiteId('site-a'), category: BlockCategory.dnsBlocklist,
          label: 'ads.example');
      await loading;

      expect(service.detail.topItems(BlockCategory.dnsBlocklist).single.count,
          6);
    });

    test('a reset is not undone by the next launch', () async {
      final first = BlockStatsService.instance;
      await first.initialize(detailStore: detailStore);
      first.setSiteContributes(SiteId('site-a'), contributes: true);
      first.record(SiteId('site-a'),
          category: BlockCategory.filterList, label: 'ads.example');
      await first.flush();

      await first.reset();

      BlockStatsService.resetInstanceForTest();
      final second = BlockStatsService.instance;
      await second.initialize(detailStore: detailStore);

      expect(second.detail.isEmpty, isTrue);
    });

    test('a corrupt detail payload costs the items, not the counters',
        () async {
      final first = BlockStatsService.instance;
      await first.initialize(detailStore: detailStore);
      first.setSiteContributes(SiteId('site-a'), contributes: true);
      first.record(SiteId('site-a'), category: BlockCategory.filterList,
          count: 7, label: 'ads.example');
      await first.flush();
      detailStore.payload = 'not json at all';

      BlockStatsService.resetInstanceForTest();
      final second = BlockStatsService.instance;
      await second.initialize(detailStore: detailStore);

      expect(second.engine.allTimeTotal, 7);
      expect(second.detail.isEmpty, isTrue);
    });

    test('a deleted site loses its row on the next orphan sweep', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('kept'), contributes: true);
      service.setSiteContributes(SiteId('deleted'), contributes: true);
      service.record(SiteId('kept'),
          category: BlockCategory.filterList, label: 'ads.example');
      service.record(SiteId('deleted'), category: BlockCategory.filterList,
          label: 'ads.example');

      await service.removeOrphanedSites({SiteId('kept')});

      expect(
          service.detail
              .siteCounts(BlockCategory.filterList)
              .map((e) => e.key)
              .toList(),
          ['kept']);
      // The host it was blocked for is not a site, so it stays counted.
      expect(service.detail.topItems(BlockCategory.filterList).single.count, 2);
      expect(detailStore.payload, isNot(contains('deleted')));
    });

    test('a detail write costs one store write per flush, not one per event',
        () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site-a'), contributes: true);

      for (var i = 0; i < 50; i++) {
        service.record(SiteId('site-a'), category: BlockCategory.filterList,
            label: 'ads-$i.example');
      }
      await service.flush();
      await service.flush();

      expect(detailStore.writes, 1);
    });
  });

  group('flush cadence (STATS-002)', () {
    test('the quiet window is short, and well inside the ceiling', () {
      // The window is what a restart loses. A page load's burst has to be on
      // disk seconds after it settles, not at the far end of the ceiling.
      expect(BlockStatsService.flushDelay,
          lessThanOrEqualTo(const Duration(seconds: 3)));
      expect(BlockStatsService.maxFlushDelay,
          lessThanOrEqualTo(const Duration(seconds: 10)));
      expect(BlockStatsService.flushDelay,
          lessThan(BlockStatsService.maxFlushDelay));
    });

    test('a burst costs one write, shortly after the page goes quiet', () {
      fakeAsync((async) {
        final service = _bootInFakeZone(async, detailStore: detailStore);
        service.setSiteContributes(SiteId('site'), contributes: true);

        for (var i = 0; i < 200; i++) {
          service.record(SiteId('site'), category: BlockCategory.filterList,
              label: 'ads-$i.example');
        }

        async.elapse(BlockStatsService.flushDelay - _tick);
        expect(detailStore.writes, 0, reason: 'still coalescing the burst');

        async.elapse(_tick);
        async.flushMicrotasks();

        expect(detailStore.writes, 1);
        expect(service.engine.isDirty, isFalse,
            reason: 'the counters reached SharedPreferences on their own');
      });
    });

    test('a page that never goes quiet is persisted at the ceiling', () {
      fakeAsync((async) {
        final service = _bootInFakeZone(async, detailStore: detailStore);
        service.setSiteContributes(SiteId('site'), contributes: true);

        // One block a second: the idle debounce is restarted before it can
        // expire, so only the ceiling can get this batch onto disk.
        const step = Duration(seconds: 1);
        for (var elapsed = Duration.zero;
            elapsed < BlockStatsService.maxFlushDelay;
            elapsed += step) {
          service.record(SiteId('site'), category: BlockCategory.filterList,
              label: 'ads.example');
          expect(detailStore.writes, 0,
              reason: 'ceiling not reached at $elapsed');
          async.elapse(step);
        }
        async.flushMicrotasks();

        expect(detailStore.writes, 1);
        expect(service.engine.isDirty, isFalse);
      });
    });
  });

  group('durable flush (STATS-002/STATS-009)', () {
    test('a detail write that cannot land leaves the rows pending', () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'),
          category: BlockCategory.filterList, label: 'ads.example');

      detailStore.writable = false;
      await service.flush();

      expect(detailStore.payload, isNull);
      expect(service.detail.isDirty, isTrue,
          reason: 'a write that never landed must not count as persisted');

      detailStore.writable = true;
      await service.flush();

      expect(detailStore.payload, contains('ads.example'));
    });

    test('rows recorded while a write is in flight are not marked persisted',
        () async {
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'),
          category: BlockCategory.filterList, label: 'first.example');

      final gate = Completer<void>();
      detailStore.writeGate = gate;
      final flushing = service.flush();
      await Future<void>.delayed(Duration.zero);
      service.record(SiteId('site'),
          category: BlockCategory.filterList, label: 'second.example');
      detailStore.writeGate = null;
      gate.complete();
      await flushing;

      expect(service.detail.isDirty, isTrue);
      expect(detailStore.payload, isNot(contains('second.example')));

      await service.flush();
      expect(detailStore.payload, contains('second.example'));
    });
  });

  group('a detail store locked at launch (BUG-027, STATS-009)', () {
    String storedRow(String host, {required int count}) => jsonEncode({
          'v': 1,
          'cats': {
            'dns': {
              'items': [
                [host, count, DateTime.now().millisecondsSinceEpoch],
              ],
            },
          },
        });

    test('is read and merged before its first write', () async {
      detailStore.payload = storedRow('earlier.example', count: 40);
      detailStore.locked = true;
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'),
          category: BlockCategory.dnsBlocklist, label: 'now.example');
      await service.flush();
      expect(detailStore.writes, 0);
      expect(service.detail.isDirty, isTrue, reason: 'kept for the retry');

      detailStore.locked = false;
      await service.flush();

      final items = service.detail.topItems(BlockCategory.dnsBlocklist);
      expect({for (final i in items) i.label: i.count},
          {'earlier.example': 40, 'now.example': 1});
      expect(detailStore.payload, contains('earlier.example'));
      expect(detailStore.payload, contains('now.example'));

      await service.flush();
      expect(service.detail.topItems(BlockCategory.dnsBlocklist).first.count,
          40, reason: 'the stored rows are merged once, not at every flush');
    });

    test('a read that fails is never written over, even when a write would land',
        () async {
      detailStore.payload = storedRow('earlier.example', count: 40);
      detailStore.readFails = true;
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);
      service.record(SiteId('site'),
          category: BlockCategory.dnsBlocklist, label: 'now.example');
      await service.flush();

      expect(detailStore.writes, 0);
      expect(detailStore.payload, contains('earlier.example'));
    });

    test('a reset while locked is not undone once it opens', () async {
      detailStore.payload = storedRow('earlier.example', count: 40);
      detailStore.locked = true;
      final service = BlockStatsService.instance;
      await service.initialize(detailStore: detailStore);
      service.setSiteContributes(SiteId('site'), contributes: true);

      await service.reset();
      detailStore.locked = false;
      service.record(SiteId('site'),
          category: BlockCategory.dnsBlocklist, label: 'now.example');
      await service.flush();

      expect(service.detail.topItems(BlockCategory.dnsBlocklist).single.label,
          'now.example');
      expect(detailStore.payload, isNot(contains('earlier.example')));
    });

    test('a reset during the launch read merges nothing it read', () async {
      detailStore.payload = storedRow('earlier.example', count: 40);
      final gate = Completer<void>();
      detailStore.readGate = gate;
      final service = BlockStatsService.instance;
      final loading = service.initialize(detailStore: detailStore);
      await Future<void>.delayed(Duration.zero);

      final resetting = service.reset();
      detailStore.readGate = null;
      gate.complete();
      await loading;
      await resetting;

      expect(service.detail.isEmpty, isTrue);
    });
  });
}
