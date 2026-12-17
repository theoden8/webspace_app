import 'dart:async';

import 'package:webspace/services/block_stats_detail_storage.dart';

/// In-memory [BlockStatsDetailStore]. Models the contract the encrypted store
/// implements — one payload that survives until it is cleared — so a test can
/// simulate a relaunch without the platform keychain or the disk.
class MemoryBlockStatsDetailStore implements BlockStatsDetailStore {
  String? payload;
  int writes = 0;

  /// Models a store that cannot write (no keychain, read-only disk): the
  /// service must keep the payload pending instead of dropping it.
  bool writable = true;

  /// Models a keychain that refuses the key (a wake with the screen
  /// locked): nothing reads and nothing writes until it is set back.
  bool locked = false;

  /// Gate a write mid-flight, so a test can record while one is in progress.
  Completer<void>? writeGate;

  /// Models a read that fails while a write lands: an I/O error on the
  /// file, or the keychain unlocking between the read and the write.
  bool readFails = false;

  /// Gate a read mid-flight, after it has taken the payload, so a test can
  /// act between the read reaching the store and the reply.
  Completer<void>? readGate;

  @override
  Future<DetailRead> read() async {
    final DetailRead found =
        locked || readFails ? const DetailUnreadable() : DetailStored(payload);
    await readGate?.future;
    return found;
  }

  @override
  Future<bool> write(String value) async {
    await writeGate?.future;
    if (locked || !writable) return false;
    payload = value;
    writes++;
    return true;
  }

  @override
  Future<void> clear() async => payload = null;
}
