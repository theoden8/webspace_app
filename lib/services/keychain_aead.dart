import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:webspace/services/keystore.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/utils/concurrency.dart';

const int _nonceLength = 12;
const int _tagLength = 16;

/// From this many characters a seal or an open runs on a background
/// isolate: a page snapshot is over a megabyte, and on iOS the UI isolate
/// shares the main thread with every WKWebView callback.
const int _offIsolateFrom = 64 * 1024;

final DartAesGcm _gcm = DartAesGcm.with256bits(nonceLength: _nonceLength);

/// AES-256-GCM under a key held in the platform keystore, for the encrypted
/// on-disk caches.
///
/// The key is stored base64-encoded under its own keystore entry and
/// generated on first use. A sealed blob is
/// `base64(nonce(12) || ciphertext || tag(16))` with a fresh random nonce
/// per seal: a key-derived IV would make equal plaintexts encrypt equally
/// and let successive rewrites share a byte-identical prefix. Files already
/// on disk use this format, so it cannot change.
final class KeychainAead {
  KeychainAead._(this._key);

  final Uint8List _key;

  /// The key stored under [keyName], created on first use; null, after
  /// logging, when the keystore refuses or holds something that is not a
  /// key. A key found only where an earlier build kept it is moved into
  /// [AeadKeystore.keys]; while that old copy cannot be read, no key is
  /// made, since a fresh one would orphan every blob sealed under it.
  static Future<KeychainAead?> open(
    AeadKeystore keystore, {
    required String keyName,
    required LogTag logTag,
  }) async {
    final here = await _read(keystore.keys, keyName: keyName, logTag: logTag);
    if (here == null) return null;
    if (here.value case final stored?) {
      return _ofStored(stored, keyName: keyName, logTag: logTag);
    }
    if (keystore.movedFrom case final before?) {
      final there = await _read(before, keyName: keyName, logTag: logTag);
      if (there == null) return null;
      if (there.value case final stored?) {
        final aead = _ofStored(stored, keyName: keyName, logTag: logTag);
        if (aead != null) {
          await _move(keystore.keys,
              from: before, keyName: keyName, value: stored, logTag: logTag);
        }
        return aead;
      }
    }
    final fresh = base64.encode(encrypt.Key.fromSecureRandom(32).bytes);
    final written =
        await keystoreCall(logTag, what: 'write $keyName', call: () async {
      await keystore.keys.write(key: keyName, value: fresh);
      return true;
    });
    if (written == null) return null;
    logTag.debug('Generated new encryption key');
    return _ofStored(fresh, keyName: keyName, logTag: logTag);
  }

  /// Forget the key under [keyName] and [open] a fresh one, so nothing
  /// sealed under the old key reads again.
  static Future<KeychainAead?> rotate(
    AeadKeystore keystore, {
    required String keyName,
    required LogTag logTag,
  }) async {
    final deleted =
        await keystoreCall(logTag, what: 'delete $keyName', call: () async {
      await keystore.delete(key: keyName);
      return true;
    });
    if (deleted == null) return null;
    return open(keystore, keyName: keyName, logTag: logTag);
  }

  /// What [keystore] holds under [keyName]; null when it refused.
  static Future<({String? value})?> _read(FlutterSecureStorage keystore,
          {required String keyName, required LogTag logTag}) =>
      keystoreCall(logTag,
          what: 'read $keyName',
          call: () async => (value: await keystore.read(key: keyName)));

  /// Copies the key into [keys], then deletes the old copy. A write that
  /// fails leaves the old copy, still in use this run, for the next open
  /// to move.
  static Future<void> _move(FlutterSecureStorage keys,
      {required FlutterSecureStorage from,
      required String keyName,
      required String value,
      required LogTag logTag}) async {
    final written =
        await keystoreCall(logTag, what: 'move $keyName', call: () async {
      await keys.write(key: keyName, value: value);
      return true;
    });
    if (written == null) return;
    logTag.debug('Moved $keyName to the keystore a locked wake can read');
    await keystoreCall(logTag, what: 'delete the moved $keyName',
        call: () async {
      await from.delete(key: keyName);
      return true;
    });
  }

  static KeychainAead? _ofStored(String stored,
      {required String keyName, required LogTag logTag}) {
    final key = _decodeBase64(stored);
    if (key == null || key.length != 32) {
      logTag.error('$keyName is not a stored key');
      return null;
    }
    return KeychainAead._(key);
  }

  Future<String> seal(String plaintext) {
    final job = (key: _key, text: plaintext);
    return plaintext.length < _offIsolateFrom
        ? Future.value(_seal(job))
        : compute(_seal, job);
  }

  /// The plaintext [wire] seals, or null when this key did not seal it:
  /// truncated, tampered, written under another key, or an older format.
  Future<String?> unseal(String wire) {
    final job = (key: _key, text: wire);
    return wire.length < _offIsolateFrom
        ? Future.value(_unseal(job))
        : compute(_unseal, job);
  }

  /// Reads a blob from before GCM: AES-CBC with the key's first 16 bytes as
  /// a fixed IV. Only so such a blob can be resealed; never written.
  String? unsealLegacyCbc(String wire) {
    final bytes = _decodeBase64(wire);
    if (bytes == null || bytes.isEmpty || bytes.length % 16 != 0) return null;
    final cbc = encrypt.Encrypter(
        encrypt.AES(encrypt.Key(_key), mode: encrypt.AESMode.cbc));
    try {
      return cbc.decrypt(encrypt.Encrypted(bytes),
          iv: encrypt.IV(_key.sublist(0, 16)));
    } on ArgumentError {
      // pointycastle's report of a bad PKCS7 pad: not a blob of this key.
      return null;
    } on FormatException {
      return null;
    }
  }

}

/// A store's AES key, opened when the store first needs it and opened again
/// at the next need after a refusal, so a wake that finds the keychain locked
/// costs that wake, not the rest of the process (BUG-027).
final class KeychainKey {
  KeychainKey(this._keystore, {required this.keyName, required this.logTag})
      : _turns = SerialQueue('keychainKey:$keyName');

  final AeadKeystore _keystore;
  final String keyName;
  final LogTag logTag;
  final SerialQueue _turns;
  KeychainAead? _aead;

  /// The key, or null while the keystore refuses it. Concurrent callers wait
  /// for one open, so a first use cannot make two keys.
  Future<KeychainAead?> open() => _turns.run(() async => _aead ??=
      await KeychainAead.open(_keystore, keyName: keyName, logTag: logTag));

  /// [KeychainAead.rotate], in the same turns as [open], so an open in
  /// flight cannot hand out the key this forgets.
  Future<KeychainAead?> rotate() => _turns.run(() async => _aead =
      await KeychainAead.rotate(_keystore, keyName: keyName, logTag: logTag));
}

typedef _Job = ({Uint8List key, String text});

String _seal(_Job job) {
  final box = _gcm.encryptSync(utf8.encode(job.text),
      secretKeyData: SecretKeyData(job.key));
  final cipher = box.cipherText;
  return base64.encode(Uint8List(_nonceLength + cipher.length + _tagLength)
    ..setAll(0, box.nonce)
    ..setAll(_nonceLength, cipher)
    ..setAll(_nonceLength + cipher.length, box.mac.bytes));
}

String? _unseal(_Job job) {
  final bytes = _decodeBase64(job.text);
  if (bytes == null || bytes.length < _nonceLength + _tagLength) return null;
  final box = SecretBox(
    Uint8List.sublistView(bytes, _nonceLength, bytes.length - _tagLength),
    nonce: Uint8List.sublistView(bytes, 0, _nonceLength),
    mac: Mac(Uint8List.sublistView(bytes, bytes.length - _tagLength)),
  );
  try {
    return utf8.decode(_gcm.decryptSync(box, secretKeyData: SecretKeyData(job.key)),
        allowMalformed: true);
  } on SecretBoxAuthenticationError {
    return null;
  }
}

Uint8List? _decodeBase64(String wire) {
  try {
    return base64.decode(wire);
  } on FormatException {
    return null;
  }
}
