import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/file_store_io.dart';
import 'package:webspace/services/webview_state_secure_storage.dart';
import 'helpers/mock_secure_storage.dart';

typedef ValueChanged<T> = void Function(T);

/// A [FileStore] whose directory creation fails the first [_failures] times,
/// then behaves like the in-memory store. Models a transient disk failure
/// during storage init.
class _FlakyEnsureStore implements FileStore {
  _FlakyEnsureStore(this._failures);

  int _failures;
  final MemoryFileStore _inner = MemoryFileStore();
  int ensureCalls = 0;

  @override
  Future<void> ensure() async {
    ensureCalls++;
    if (_failures > 0) {
      _failures--;
      throw const FileSystemException('no space left on device');
    }
    await _inner.ensure();
  }

  @override
  Future<bool> exists(String name) => _inner.exists(name);

  @override
  Future<String?> readText(String name) => _inner.readText(name);

  @override
  Future<void> writeText(String name, {required String contents}) =>
      _inner.writeText(name, contents: contents);

  @override
  Future<Uint8List?> readBytes(String name) => _inner.readBytes(name);

  @override
  Future<void> writeBytes(String name, {required List<int> bytes}) =>
      _inner.writeBytes(name, bytes: bytes);

  @override
  Future<void> delete(String name) => _inner.delete(name);

  @override
  Future<String?> stamp(String name) => _inner.stamp(name);

  @override
  Future<List<String>> list() => _inner.list();

  @override
  Future<void> deleteAll() => _inner.deleteAll();
}

void main() {
  late Directory tempDir;
  late MockFlutterSecureStorage fakeStorage;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('webspace_state_test_');
    fakeStorage = MockFlutterSecureStorage();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  SecureWebViewStateStorage newStorage({String version = 'v1'}) {
    return SecureWebViewStateStorage(
      keystore: fakeStorage.aead,
      store: IoFileStore('webview_state', kind: StoreKind.data, overrideRoot: tempDir),
      versionProvider: () => version,
    );
  }

  group('SecureWebViewStateStorage', () {
    test('save and load round-trip preserves bytes', () async {
      final storage = newStorage();
      final bytes = Uint8List.fromList(List.generate(256, (i) => i));
      await storage.saveState('alpha', state: bytes);
      final loaded = await storage.loadState('alpha');
      expect(loaded, bytes);
    });

    test('AES-GCM: identical plaintext yields different on-disk ciphertext', () async {
      final storage = newStorage();
      final bytes = Uint8List.fromList(List.filled(64, 7));
      await storage.saveState('a', state: bytes);
      await storage.saveState('b', state: bytes);
      final files =
          tempDir.listSync(recursive: true).whereType<File>().toList();
      expect(files.length, greaterThanOrEqualTo(2));
      final c0 = await files[0].readAsString();
      final c1 = await files[1].readAsString();
      expect(c0, isNot(equals(c1)),
          reason: 'a fresh per-save GCM nonce must make identical plaintext '
              'encrypt to different ciphertext (no deterministic fixed IV)');
    });

    test('AES-GCM: a tampered blob is rejected on load (authenticated)',
        () async {
      final storage = newStorage();
      await storage.saveState(
          't', state: Uint8List.fromList(List.generate(64, (i) => i)));
      final file = tempDir.listSync(recursive: true).whereType<File>().first;
      final wire = base64.decode(await file.readAsString());
      wire[wire.length - 1] ^= 0xFF; // flip a byte of the GCM tag
      await file.writeAsString(base64.encode(wire));
      expect(await storage.loadState('t'), isNull,
          reason: 'GCM authentication must reject a tampered ciphertext');
    });

    test('round-trip preserves exact byte content for binary blob', () async {
      final storage = newStorage();
      // Pseudo-random binary, not just incrementing — covers null-byte and
      // alignment edges in the AES-GCM path.
      final raw = List<int>.generate(
        1234,
        (i) => (i * 31 + 7) & 0xFF,
      );
      final bytes = Uint8List.fromList(raw);
      await storage.saveState('binary', state: bytes);
      final loaded = await storage.loadState('binary');
      expect(loaded, bytes);
    });

    test('load returns null for unknown siteId', () async {
      final storage = newStorage();
      expect(await storage.loadState('does-not-exist'), isNull);
    });

    test('saving empty bytes is a no-op (no file written)', () async {
      final storage = newStorage();
      await storage.saveState('empty', state: Uint8List(0));
      expect(await storage.loadState('empty'), isNull);
      expect(await storage.siteIds(), isEmpty);
    });

    test('overwrite replaces previous bytes', () async {
      final storage = newStorage();
      await storage.saveState('s', state: Uint8List.fromList([1, 2, 3]));
      await storage.saveState('s', state: Uint8List.fromList([10, 20, 30, 40]));
      expect(await storage.loadState('s'), Uint8List.fromList([10, 20, 30, 40]));
    });

    test('removeState deletes the entry from disk', () async {
      final storage = newStorage();
      await storage.saveState('s', state: Uint8List.fromList([1]));
      expect(await storage.loadState('s'), isNotNull);
      await storage.removeState('s');
      expect(await storage.loadState('s'), isNull);
      expect(await storage.siteIds(), isEmpty);
    });

    test('removeOrphans keeps active siteIds, removes the rest', () async {
      final storage = newStorage();
      await storage.saveState('a', state: Uint8List.fromList([1]));
      await storage.saveState('b', state: Uint8List.fromList([2]));
      await storage.saveState('c', state: Uint8List.fromList([3]));

      final removed = await storage.removeOrphans({'a', 'c'});
      expect(removed, 1);
      expect(await storage.loadState('a'), isNotNull);
      expect(await storage.loadState('b'), isNull);
      expect(await storage.loadState('c'), isNotNull);
    });

    test('siteIds reflects what is currently saved', () async {
      final storage = newStorage();
      await storage.saveState('a', state: Uint8List.fromList([1]));
      await storage.saveState('b', state: Uint8List.fromList([2]));
      expect(await storage.siteIds(), {'a', 'b'});
      await storage.removeState('a');
      expect(await storage.siteIds(), {'b'});
    });

    test('persists across instance restarts (same key) (PAUSE-008)', () async {
      // Same encryption key in fakeStorage → same instance can decrypt
      // what a previous instance encrypted, modeling app cold-start
      // with persistent key.
      final s1 = newStorage();
      final bytes = Uint8List.fromList([42, 13, 7, 3, 1]);
      await s1.saveState('persist', state: bytes);

      final s2 = newStorage();
      final loaded = await s2.loadState('persist');
      expect(loaded, bytes);
    });

    test('app-version upgrade rotates the key and clears state', () async {
      // Save under v1.
      final s1 = newStorage(version: 'v1');
      await s1.saveState('versioned', state: Uint8List.fromList([99, 88, 77]));
      expect(await s1.loadState('versioned'), isNotNull);

      // Simulate cold start with v2 — the cache dir + key are nuked,
      // previously-stored state is gone.
      final s2 = newStorage(version: 'v2');
      // Trigger init.
      expect(await s2.loadState('versioned'), isNull);
      expect(await s2.siteIds(), isEmpty);
    });

    test('corrupt entry on disk is reaped and load returns null', () async {
      final storage = newStorage();
      await storage.saveState('s', state: Uint8List.fromList([1, 2, 3]));
      // Corrupt the file by overwriting with garbage.
      final filePath = '${tempDir.path}/webview_state/s.enc';
      await File(filePath).writeAsString('not valid base64!!!');
      // Loading should fail gracefully and clean up the corrupt file.
      expect(await storage.loadState('s'), isNull);
      expect(await File(filePath).exists(), isFalse);
    });

    test('removeState on missing siteId is a no-op (does not throw)',
        () async {
      final storage = newStorage();
      // Reach this without exception.
      await storage.removeState('does-not-exist');
      expect(await storage.loadState('does-not-exist'), isNull);
    });

    test('removeOrphans with empty active set clears everything', () async {
      final storage = newStorage();
      await storage.saveState('a', state: Uint8List.fromList([1]));
      await storage.saveState('b', state: Uint8List.fromList([2]));
      final removed = await storage.removeOrphans(const {});
      expect(removed, 2);
      expect(await storage.siteIds(), isEmpty);
    });

    test('different siteIds produce independent entries', () async {
      // Sanity: encrypted-with-fixed-IV doesn't accidentally collide
      // distinct ciphertexts under different filenames.
      final storage = newStorage();
      await storage.saveState('a', state: Uint8List.fromList([1, 2, 3]));
      await storage.saveState('b', state: Uint8List.fromList([1, 2, 3])); // same bytes
      expect(await storage.loadState('a'), Uint8List.fromList([1, 2, 3]));
      expect(await storage.loadState('b'), Uint8List.fromList([1, 2, 3]));
      await storage.removeState('a');
      expect(await storage.loadState('a'), isNull);
      expect(await storage.loadState('b'), Uint8List.fromList([1, 2, 3]));
    });
  });

  group('SecureWebViewStateStorage init failure (NAV-010)', () {
    test('a failing init never escapes into the caller', () async {
      final store = _FlakyEnsureStore(1);
      final storage = SecureWebViewStateStorage(
        keystore: fakeStorage.aead,
        store: store,
        versionProvider: () => 'v1',
      );
      // The go-home / site-switch paths await these; a throw here strands
      // the navigation that triggered the capture.
      await expectLater(
          storage.saveState('a', state: Uint8List.fromList([1, 2, 3])),
          completes);
      await expectLater(storage.loadState('a'), completes);
    });

    test('a later call retries init instead of replaying the failure',
        () async {
      final store = _FlakyEnsureStore(1);
      final storage = SecureWebViewStateStorage(
        keystore: fakeStorage.aead,
        store: store,
        versionProvider: () => 'v1',
      );
      final bytes = Uint8List.fromList([9, 8, 7]);
      await storage.saveState('a', state: bytes); // init fails, nothing written
      await storage.saveState('a', state: bytes); // init retried, write lands
      expect(store.ensureCalls, 2,
          reason: 'a memoized rejected init future would never be retried');
      expect(await storage.loadState('a'), bytes);
    });
  });

  test('a key refused at first opens at a later load (BUG-027)', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    await newStorage().saveState('alpha', state: bytes);
    final storage = newStorage();
    await storage.initialize();
    fakeStorage.throwOnRead = true;
    expect(await storage.loadState('alpha'), isNull);
    expect(await storage.saveState('beta', state: bytes), isFalse);

    fakeStorage.throwOnRead = false;
    expect(await storage.loadState('alpha'), bytes);
  });
}
