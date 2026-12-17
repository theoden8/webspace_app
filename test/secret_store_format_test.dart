// What the secret stores leave in the keystore and on disk is read back by
// every later release, so the shared primitives must reproduce the bytes
// the per-store code wrote: the same keystore keys, options, JSON and
// sealed-blob layout. Each case below reads data shaped by the code these
// primitives replaced, or pins the exact string stored.
import 'dart:convert';
import 'dart:typed_data';

import 'package:encrypt/encrypt.dart' as encrypt;
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/block_stats_detail_storage.dart';
import 'package:webspace/services/cookie_secure_storage.dart';
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/html_import_storage.dart';
import 'package:webspace/services/http_auth_engine.dart';
import 'package:webspace/services/http_auth_secure_storage.dart';
import 'package:webspace/services/keychain_aead.dart';
import 'package:webspace/services/keystore.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/proxy_password_secure_storage.dart';
import 'package:webspace/services/tor_bridge_secure_storage.dart';
import 'package:webspace/services/tor_bridges.dart';
import 'package:webspace/services/url_host.dart';
import 'package:webspace/services/webview_state_secure_storage.dart';

import 'helpers/mock_secure_storage.dart' show AeadOnly, MockFlutterSecureStorage;

/// The removed per-store sealing code, verbatim in effect: AES-GCM under the
/// base64 key, a random 12-byte nonce prepended, the whole base64-encoded.
String _oldSeal(String keyBase64, {required String plaintext}) {
  final key = encrypt.Key(Uint8List.fromList(base64.decode(keyBase64)));
  final gcm = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
  final iv = encrypt.IV.fromSecureRandom(12);
  final enc = gcm.encrypt(plaintext, iv: iv);
  final wire = Uint8List(iv.bytes.length + enc.bytes.length)
    ..setRange(0, iv.bytes.length, iv.bytes)
    ..setRange(iv.bytes.length, iv.bytes.length + enc.bytes.length, enc.bytes);
  return base64.encode(wire);
}

String _oldUnseal(String keyBase64, {required String wireBase64}) {
  final key = encrypt.Key(Uint8List.fromList(base64.decode(keyBase64)));
  final gcm = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.gcm));
  final wire = base64.decode(wireBase64);
  return gcm.decrypt(encrypt.Encrypted(Uint8List.fromList(wire.sublist(12))),
      iv: encrypt.IV(Uint8List.fromList(wire.sublist(0, 12))));
}

String _oldLegacyCbcSeal(String keyBase64, {required String plaintext}) {
  final bytes = base64.decode(keyBase64);
  final key = encrypt.Key(Uint8List.fromList(bytes));
  final cbc = encrypt.Encrypter(encrypt.AES(key, mode: encrypt.AESMode.cbc));
  return cbc
      .encrypt(plaintext, iv: encrypt.IV(Uint8List.fromList(bytes.sublist(0, 16))))
      .base64;
}

final String _key = base64.encode(List<int>.generate(32, (i) => i * 7 % 256));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'webspace',
      packageName: 'org.codeberg.theoden8.webspace',
      version: '0.0.1',
      buildNumber: '1',
      buildSignature: '',
    );
    LogService.instance.resetForTest();
  });

  group('keystore options', () {
    test('each keystore keeps the options its entries were written with', () {
      const firstUnlock =
          IOSOptions(accessibility: KeychainAccessibility.first_unlock);
      Map<String, String> opts(FlutterSecureStorage s) =>
          {...s.aOptions.toMap(), ...s.iOptions.toMap()};

      expect(opts(Keystores.credentials),
          {...AndroidOptions.defaultOptions.toMap(), ...firstUnlock.toMap()});
      expect(opts(Keystores.torBridges),
          {...AndroidOptions.defaultOptions.toMap(), ...firstUnlock.toMap()});
      expect(opts(Keystores.archive), opts(const FlutterSecureStorage()));
      expect(opts(Keystores.aeadKeys.keys), {
        ...AndroidOptions.defaultOptions.toMap(),
        ...const IOSOptions(
          accountName: 'webspace_aead_keys',
          accessibility: KeychainAccessibility.first_unlock,
        ).toMap(),
      });
      expect(Keystores.aeadKeys.keys.mOptions.toMap(),
          const FlutterSecureStorage().mOptions.toMap(),
          reason: 'only the iOS item moves; macOS reads the one it wrote');
      expect(opts(Keystores.aeadKeysWhenUnlocked),
          opts(const FlutterSecureStorage()),
          reason: 'where the keys were written before BUG-027');
      expect(Keystores.aeadKeys.movedFrom, isNull,
          reason: 'off iOS both name the same item, so nothing moves');
    });
  });

  group('KeychainAead', () {
    test('opens a key the old code stored, and leaves it as stored', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'k', value: _key);
      final aead =
          await KeychainAead.open(keychain.aead, keyName: 'k', logTag: LogTag.test);
      expect(await aead!.unseal(_oldSeal(_key, plaintext: 'hello')), 'hello');
      expect(_oldUnseal(_key, wireBase64: await aead.seal('world')), 'world');
      expect(keychain.storage, {'k': _key});
    });

    test('a page-sized blob, sealed off the UI isolate, is the old format',
        () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'k', value: _key);
      final aead =
          (await KeychainAead.open(keychain.aead, keyName: 'k', logTag: LogTag.test))!;
      final page = 'https://a\n${'<p>страница 页面 page</p>' * 60000}';
      expect(await aead.unseal(_oldSeal(_key, plaintext: page)), page);
      expect(_oldUnseal(_key, wireBase64: await aead.seal(page)), page);
    });

    test('a fresh key is 32 bytes, base64, under the given name', () async {
      final keychain = MockFlutterSecureStorage();
      await KeychainAead.open(keychain.aead, keyName: 'k', logTag: LogTag.test);
      expect(base64.decode(keychain.storage['k']!), hasLength(32));
    });

    test('a stored value that is not a 32-byte key opens nothing', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'short', value: base64.encode([1, 2, 3]));
      await keychain.write(key: 'garbage', value: 'not base64!');
      expect(
          await KeychainAead.open(keychain.aead,
              keyName: 'short', logTag: LogTag.test),
          isNull);
      expect(
          await KeychainAead.open(keychain.aead,
              keyName: 'garbage', logTag: LogTag.test),
          isNull);
      expect(keychain.storage['short'], base64.encode([1, 2, 3]),
          reason: 'an unreadable key is reported, never replaced');
    });

    group('a key moved out of the unlocked class (BUG-027, STATS-009)', () {
      late MockFlutterSecureStorage keys;
      late MockFlutterSecureStorage before;
      AeadKeystore keystore() => AeadKeystore(keys, movedFrom: before);
      Future<KeychainAead?> open() =>
          KeychainAead.open(keystore(), keyName: 'k', logTag: LogTag.test);

      setUp(() {
        keys = MockFlutterSecureStorage();
        before = MockFlutterSecureStorage();
      });

      test('opens what it sealed, and lives only in its new place', () async {
        await before.write(key: 'k', value: _key);
        final aead = await open();
        expect(await aead!.unseal(_oldSeal(_key, plaintext: 'kept')), 'kept');
        expect(keys.storage, {'k': _key});
        expect(before.storage, isEmpty);
        expect((await open())!.unseal(_oldSeal(_key, plaintext: 'again')),
            completion('again'));
      });

      test('while the old copy is refused, no key is made', () async {
        await before.write(key: 'k', value: _key);
        before.throwOnRead = true;
        expect(await open(), isNull);
        expect(keys.storage, isEmpty,
            reason: 'a fresh key would orphan every blob sealed under the old');
        before.throwOnRead = false;
        expect(await (await open())!.unseal(_oldSeal(_key, plaintext: 'x')),
            'x', reason: 'the next open after unlock moves it');
      });

      test('a move whose write fails keeps the old copy, used this run',
          () async {
        await before.write(key: 'k', value: _key);
        keys.throwOnWrite = true;
        final aead = await open();
        expect(await aead!.unseal(_oldSeal(_key, plaintext: 'x')), 'x');
        expect(before.storage, {'k': _key});
        keys.throwOnWrite = false;
        await open();
        expect(keys.storage, {'k': _key});
        expect(before.storage, isEmpty);
      });

      test('a moved key is read from its new place, the old not consulted',
          () async {
        await keys.write(key: 'k', value: _key);
        before.throwOnRead = true;
        expect(await (await open())!.unseal(_oldSeal(_key, plaintext: 'x')),
            'x');
      });

      test('an old copy that is not a key is reported, never moved', () async {
        await before.write(key: 'k', value: 'not base64!');
        expect(await open(), isNull);
        expect(keys.storage, isEmpty);
        expect(before.storage, {'k': 'not base64!'});
      });

      test('a fresh key, with no old copy, goes to the new place', () async {
        expect(await open(), isNotNull);
        expect(base64.decode(keys.storage['k']!), hasLength(32));
        expect(before.storage, isEmpty);
      });

      test('a rotation forgets both copies', () async {
        await keys.write(key: 'k', value: _key);
        await before.write(key: 'k', value: _key);
        await KeychainAead.rotate(keystore(), keyName: 'k', logTag: LogTag.test);
        expect(before.storage, isEmpty);
        expect(keys.storage['k'], isNot(_key));
      });

      test('a rotation the old place refuses keeps the key it had', () async {
        await keys.write(key: 'k', value: _key);
        await before.write(key: 'k', value: _key);
        before.throwOnWrite = true;
        expect(
            await KeychainAead.rotate(keystore(),
                keyName: 'k', logTag: LogTag.test),
            isNull);
        expect(keys.storage, {'k': _key},
            reason: 'deleting only the new copy would let the old move back');
      });
    });

    group('a key refused at first is opened again (BUG-027)', () {
      test('a refusal lasts until the next open, not the process', () async {
        final keychain = MockFlutterSecureStorage();
        await keychain.write(key: 'k', value: _key);
        keychain.throwOnRead = true;
        final key =
            KeychainKey(keychain.aead, keyName: 'k', logTag: LogTag.test);
        expect(await key.open(), isNull);
        expect(keychain.storage, {'k': _key},
            reason: 'a refused read never makes a key');
        keychain.throwOnRead = false;
        expect(await (await key.open())!.unseal(_oldSeal(_key, plaintext: 'x')),
            'x');
      });

      test('callers at once share one open, and one fresh key', () async {
        final keychain = MockFlutterSecureStorage();
        final key =
            KeychainKey(keychain.aead, keyName: 'k', logTag: LogTag.test);
        final opened = await Future.wait([key.open(), key.open()]);
        final sealed = await opened.first!.seal('same key');
        expect(await opened.last!.unseal(sealed), 'same key');
      });

      test('a rotation hands out the new key, not the one it forgot',
          () async {
        final keychain = MockFlutterSecureStorage();
        await keychain.write(key: 'k', value: _key);
        final key =
            KeychainKey(keychain.aead, keyName: 'k', logTag: LogTag.test);
        final old = (await key.open())!;
        await key.rotate();
        final now = (await key.open())!;
        expect(await now.unseal(await old.seal('old')), isNull);
        expect(keychain.storage['k'], isNot(_key));
      });
    });

    test('seals with a fresh nonce each time', () async {
      final keychain = MockFlutterSecureStorage();
      final aead = (await KeychainAead.open(keychain.aead,
          keyName: 'k', logTag: LogTag.test))!;
      expect(await aead.seal('same'), isNot(await aead.seal('same')));
    });

    test('a tampered, truncated or foreign blob reads as null', () async {
      final keychain = MockFlutterSecureStorage();
      final aead = (await KeychainAead.open(keychain.aead,
          keyName: 'k', logTag: LogTag.test))!;
      final wire = base64.decode(await aead.seal('secret'));
      wire[wire.length - 1] ^= 1;
      expect(await aead.unseal(base64.encode(wire)), isNull);
      expect(await aead.unseal('AAAA'), isNull);
      expect(await aead.unseal('not base64!'), isNull);
      expect(
          await aead.unseal(
              _oldSeal(base64.encode(List.filled(32, 9)), plaintext: 'x')),
          isNull);
    });

    test('reads a pre-GCM import blob', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'k', value: _key);
      final aead = (await KeychainAead.open(keychain.aead,
          keyName: 'k', logTag: LogTag.test))!;
      final legacy =
          _oldLegacyCbcSeal(_key, plaintext: 'https://a\n<p>old</p>');
      expect(await aead.unseal(legacy), isNull);
      expect(aead.unsealLegacyCbc(legacy), 'https://a\n<p>old</p>');
      expect(aead.unsealLegacyCbc(await aead.seal('gcm')), isNull);
    });
  });

  group('encrypted stores read what the old code wrote', () {
    test('the retired snapshot cache: an import kept there is carried over',
        () async {
      SharedPreferences.setMockInitialValues({'html_cache_version': '0.3.2+1'});
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'html_cache_encryption_key', value: _key);
      final cache = MemoryFileStore();
      await cache.writeText('s1.enc',
          contents: _oldSeal(_key, plaintext: 'file:///a\n<p>a</p>'));
      await cache.writeText('s2.enc',
          contents: _oldSeal(_key, plaintext: 'https://b\n<p>b</p>'));
      final imports = HtmlImportStorage(
          keystore: keychain.aead, store: MemoryFileStore(), retiredCache: cache);
      await imports.initialize();
      await imports.retireSnapshotCache();

      expect(await imports.loadHtml(SiteId('s1')), ('file:///a', '<p>a</p>'));
      expect(await imports.hasImport(SiteId('s2')), isFalse,
          reason: 'a page snapshot is not an import');
      expect(await cache.list(), isEmpty);
      expect(keychain.storage.containsKey('html_cache_encryption_key'), isFalse);
      expect((await SharedPreferences.getInstance()).containsKey('html_cache_version'),
          isFalse);
    });

    test('HTML imports', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'html_import_encryption_key', value: _key);
      final store = MemoryFileStore();
      await store.writeText('s1.enc',
          contents: _oldSeal(_key, plaintext: 'file:///a\n<p>a</p>'));
      final imports = HtmlImportStorage(keystore: keychain.aead, store: store);
      await imports.initialize();
      expect(await imports.loadHtml(SiteId('s1')), ('file:///a', '<p>a</p>'));
    });

    test('webview state', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'webview_state_encryption_key', value: _key);
      final store = MemoryFileStore();
      await store.writeText('s1.t1.enc',
          contents: _oldSeal(_key, plaintext: base64.encode([1, 2, 3])));
      final state = SecureWebViewStateStorage(
          keystore: keychain.aead, store: store, versionProvider: () => 'v1');
      expect(await state.loadState('s1.t1'), [1, 2, 3]);
    });

    test('block stats detail', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(
          key: 'block_stats_detail_encryption_key', value: _key);
      final store = MemoryFileStore();
      await store.writeText('detail.enc',
          contents: _oldSeal(_key, plaintext: '{"v":1}'));
      final detail =
          SecureBlockStatsDetailStore(keystore: keychain.aead, store: store);
      expect(await detail.read(),
          isA<DetailStored>().having((d) => d.payload, 'payload', '{"v":1}'));
    });
  });

  group('JSON stores write the strings the old code wrote', () {
    test('proxy passwords', () async {
      final keychain = MockFlutterSecureStorage();
      await keychain.write(key: 'proxy_passwords', value: '{"a":"old"}');
      final store = ProxyPasswordSecureStorage(secureStorage: keychain);
      await store.savePassword(ProxyPasswordKey.site(SiteId('b')), password: 'pw');
      expect(keychain.storage['proxy_passwords'], '{"a":"old","b":"pw"}');
      await store.mutate((draft) => draft
        ..[ProxyPasswordKey.site(SiteId('a'))] = null
        ..[ProxyPasswordKey.site(SiteId('b'))] = '');
      expect(keychain.storage.containsKey('proxy_passwords'), isFalse);
    });

    test('saved sign-ins', () async {
      final keychain = MockFlutterSecureStorage();
      final store = HttpAuthSecureStorage(secureStorage: keychain);
      await store.save(SiteId('s1'), host: Host('h.example'), realm: 'r',
          credential: const HttpAuthCredential(username: 'u', password: 'p'));
      expect(keychain.storage['http_auth_credentials'],
          '{"s1":[{"host":"h.example","realm":"r","username":"u","password":"p"}]}');
      await store.removeSite(SiteId('s1'));
      expect(keychain.storage.containsKey('http_auth_credentials'), isFalse);
    });

    test('tor bridges', () async {
      final keychain = MockFlutterSecureStorage();
      final store = TorBridgeSecureStorage(secureStorage: keychain);
      expect(await store.save(const TorBridgeConfig(enabled: true)), isTrue);
      expect(keychain.storage['tor_bridges'],
          '{"enabled":true,"transport":"obfs4","lines":[]}');
    });

    // inapp.Cookie's own toJson (alphabetical keys) shadows the extension
    // in webview.dart, for the old code as for the new.
    test('cookies split by isSecure between keystore and prefs', () async {
      final keychain = MockFlutterSecureStorage();
      final store = CookieSecureStorage(secureStorage: keychain);
      await store.saveCookiesForSite(SiteId('s1'), cookies: [
        inapp.Cookie(name: 'sid', value: 'x', domain: 'a.com', isSecure: true),
        inapp.Cookie(name: 'pref', value: 'y', domain: 'a.com'),
      ]);
      expect(
          keychain.storage['secure_cookies'],
          '{"s1":[{"domain":"a.com","expiresDate":null,"isHttpOnly":null,'
          '"isSecure":true,"isSessionOnly":null,"name":"sid","path":null,'
          '"sameSite":null,"value":"x"}]}');
      final prefs = await SharedPreferences.getInstance();
      expect(
          prefs.getString('cookies_fallback'),
          '{"s1":[{"domain":"a.com","expiresDate":null,"isHttpOnly":null,'
          '"isSecure":null,"isSessionOnly":null,"name":"pref","path":null,'
          '"sameSite":null,"value":"y"}]}');
    });
  });

  test('an entry that is not JSON never reaches the log', () async {
    // jsonDecode's FormatException quotes the source it choked on, and the
    // stores used to log the exception whole: a truncated password map put
    // the password into the app log.
    final keychain = MockFlutterSecureStorage();
    await keychain.write(key: 'proxy_passwords', value: '{"site":"hunter2"');
    final store = ProxyPasswordSecureStorage(secureStorage: keychain);
    expect(await store.loadAll(), isEmpty);
    final logged =
        LogService.instance.recent({LogTag.proxyPwdStore}, limit: 50, scan: 2000);
    expect(logged, isNotEmpty);
    expect(logged.map((e) => e.message).join('\n'), isNot(contains('hunter2')));
  });
}
