import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:webspace/services/keystore.dart';

/// In-memory [FlutterSecureStorage]. [throwOnRead] fails `read`,
/// `readAll` and `containsKey`; [throwOnWrite] fails `write`, `delete` and
/// `deleteAll` with the [PlatformException] the plugin raises, modelling a
/// keystore that is locked or absent.
class MockFlutterSecureStorage implements FlutterSecureStorage {
  final Map<String, String> storage = {};
  bool throwOnRead = false;
  bool throwOnWrite = false;

  void _fail({required bool when}) {
    if (when) throw PlatformException(code: 'secure storage unavailable');
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnWrite);
    if (value == null) {
      storage.remove(key);
    } else {
      storage[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnRead);
    return storage[key];
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnWrite);
    storage.remove(key);
  }

  @override
  Future<bool> containsKey({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnRead);
    return storage.containsKey(key);
  }

  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnRead);
    return Map<String, String>.from(storage);
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _fail(when: throwOnWrite);
    storage.clear();
  }

  void clear() => storage.clear();

  @override
  IOSOptions get iOptions => IOSOptions.defaultOptions;

  @override
  AndroidOptions get aOptions => AndroidOptions.defaultOptions;

  @override
  LinuxOptions get lOptions => LinuxOptions.defaultOptions;

  @override
  WebOptions get webOptions => WebOptions.defaultOptions;

  @override
  AppleOptions get mOptions => MacOsOptions.defaultOptions;

  @override
  WindowsOptions get wOptions => WindowsOptions.defaultOptions;

  @override
  Map<String, List<ValueChanged<String?>>> get getListeners => {};

  @override
  void registerListener({
    required String key,
    required ValueChanged<String?> listener,
  }) {}

  @override
  void unregisterListener({
    required String key,
    required ValueChanged<String?> listener,
  }) {}

  @override
  void unregisterAllListeners() {}

  @override
  void unregisterAllListenersForKey({required String key}) {}

  @override
  Future<bool?> isCupertinoProtectedDataAvailable() async => true;

  @override
  Future<SecureStorageUpgradeStatus> checkUpgradeStatus({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      SecureStorageUpgradeStatus.unsupported;

  @override
  Stream<bool>? get onCupertinoProtectedDataAvailabilityChanged => null;
}

extension AeadOnly on MockFlutterSecureStorage {
  /// This keystore as the AES keys' keystore, with no earlier place to move
  /// a key from: the platforms where the keychain class changed nothing.
  AeadKeystore get aead => AeadKeystore(this, movedFrom: null);
}
