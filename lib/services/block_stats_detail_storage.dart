
import 'package:webspace/platform/host_platform.dart' show IOException;
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/keychain_aead.dart';
import 'package:webspace/services/keystore.dart';
import 'package:webspace/services/log_service.dart';

/// Where the protection report's itemised detail lives between runs
/// (STATS-009).
abstract class BlockStatsDetailStore {
  /// What the store holds; [DetailUnreadable] while it cannot be opened.
  Future<DetailRead> read();

  /// True when [payload] reached the store. False means nothing was written
  /// (no key, no file, an I/O error), and the caller must keep the payload
  /// pending rather than treat it as persisted.
  Future<bool> write(String payload);

  /// Forget everything stored. Must leave nothing behind for the next load
  /// to merge: a reset the user confirmed cannot come back on relaunch.
  Future<void> clear();
}

/// What [BlockStatsDetailStore.read] found.
sealed class DetailRead {
  const DetailRead();
}

/// The key or the file could not be had: nothing was read, so a write now
/// would replace rows nobody has seen (BUG-027).
final class DetailUnreadable extends DetailRead {
  const DetailUnreadable();
}

/// The stored payload; null when there is none, or when it does not
/// authenticate under the key, which a write may then replace.
final class DetailStored extends DetailRead {
  const DetailStored(this.payload);

  final String? payload;
}

/// The detail sealed by [KeychainAead] in `<data>/block_stats/detail.enc`.
/// The file survives app upgrades: a report wiped by an update is the
/// complaint this answers.
///
/// Blocked hosts and `siteId`s are browsing-derived, so they never join the
/// counters in plaintext SharedPreferences (STATS-005). Every failure path
/// here degrades to "no detail persisted"; there is deliberately no plaintext
/// fallback. The key is opened again at each use after a refusal
/// ([KeychainKey]); the file needs no key to be cleared.
class SecureBlockStatsDetailStore implements BlockStatsDetailStore {
  static const String _storageDir = 'block_stats';
  static const String _fileName = 'detail.enc';
  static const String _encryptionKeyKey = 'block_stats_detail_encryption_key';

  SecureBlockStatsDetailStore({
    AeadKeystore? keystore,
    FileStore? store,
  })  : _key = KeychainKey(keystore ?? Keystores.aeadKeys,
            keyName: _encryptionKeyKey, logTag: LogTag.blockStats),
        _overrideStore = store;

  final KeychainKey _key;
  final FileStore? _overrideStore;
  late final FileStore _files =
      _overrideStore ?? defaultFileStore(_storageDir, kind: StoreKind.data);
  bool _ensured = false;

  /// The directory, created on first use; null after logging while it
  /// cannot be.
  Future<FileStore?> _ready() async {
    if (_ensured) return _files;
    try {
      await _files.ensure();
    } on IOException catch (e) {
      LogTag.blockStats.warning('Detail storage unavailable, counts only: $e');
      return null;
    }
    _ensured = true;
    return _files;
  }

  @override
  Future<DetailRead> read() async {
    final aead = await _key.open();
    final files = await _ready();
    if (aead == null || files == null) return const DetailUnreadable();
    final String? wire;
    try {
      wire = await files.readText(_fileName);
    } on IOException catch (e) {
      LogTag.blockStats.warning('Detail read failed: $e');
      return const DetailUnreadable();
    }
    // A pre-GCM blob or a tampered one reads as "no detail": the report
    // rebuilds from the plaintext counters rather than trusting the bytes.
    if (wire == null || wire.isEmpty) return const DetailStored(null);
    return DetailStored(await aead.unseal(wire));
  }

  @override
  Future<bool> write(String payload) async {
    final aead = await _key.open();
    final files = await _ready();
    if (aead == null || files == null) return false;
    try {
      await files.writeText(_fileName, contents: await aead.seal(payload));
      return true;
    } on IOException catch (e) {
      LogTag.blockStats.warning('Detail write failed: $e');
      return false;
    }
  }

  @override
  Future<void> clear() async {
    final files = await _ready();
    if (files == null) return;
    try {
      await files.delete(_fileName);
    } on IOException catch (e) {
      LogTag.blockStats.warning('Detail clear failed: $e');
    }
  }
}
