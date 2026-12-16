// uBO's scriptlets from its release to the page (CB-024 to CB-027): the
// download a tap starts, the daily check, the trust a list's rules carry
// into the engine, and the script a page of the host gets. uBO is a fake
// that serves modules in its shape; the engine is the real one.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/platform/app_distribution.dart';
import 'package:webspace/services/content_blocker_service.dart';
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/scriptlet_bundle_service.dart';
import 'package:webspace/services/web_intercept_native.dart';
import 'package:webspace/settings/app_prefs.dart';

import 'helpers/fake_outbound.dart';

const _base = '''
export const registerScriptlet = (fn, details) => {
    self.registered = (self.registered || []).concat(details);
};
''';

String _entry(String flag) => '''
import { registerScriptlet } from './base.js';

function setFlag(name = '', value = '') {
    self['$flag' + name] = value;
}
registerScriptlet(setFlag, {
    name: 'set-flag.js',
    aliases: [ 'sf.js' ],
});

function trustedSetFlag(name = '', value = '') {
    self['trusted:$flag' + name] = value;
}
registerScriptlet(trustedSetFlag, {
    name: 'trusted-set-flag.js',
    requiresTrust: true,
});
''';

const _uboList = 'https://ublockorigin.github.io/uAssets/filters/filters.txt';

/// uBO as GitHub serves it: [tags] names the latest release, each release's
/// modules by path, and a release with no modules fails to download.
final class _FakeUbo {
  String latest = '1.77.4';
  final Map<String, Map<String, String>> releases = {
    '1.77.4': {'resources/scriptlets.js': _entry('v1:'), 'resources/base.js': _base},
  };
  final List<Uri> asked = [];

  http.Response answer(http.Request request) {
    final url = request.url;
    asked.add(url);
    if (url.host == 'api.github.com') {
      return http.Response(jsonEncode({'tag_name': latest}), 200);
    }
    final m = RegExp(r'^/gorhill/uBlock/([^/]+)/src/js/(.+)$')
        .firstMatch(url.path);
    final body = m == null ? null : releases[m[1]]?[m[2]];
    return body == null ? http.Response('', 404) : http.Response(body, 200);
  }

  int get moduleFetches =>
      asked.where((u) => u.host == 'raw.githubusercontent.com').length;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final scriptlets = ScriptletBundleService.instance;
  late _FakeUbo ubo;
  late MemoryFileStore store;

  setUp(() {
    ubo = _FakeUbo();
    store = MemoryFileStore();
    outboundHttp = FakeOutbound(responder: ubo.answer);
    scriptlets.debugReset(store: store);
    AppPref.uboScriptletsAutoUpdate.debugValue = false;
    debugHostDistribution = null;
  });

  tearDown(() {
    resetOutboundHttp();
    debugHostDistribution = null;
    AppPref.uboScriptletsAutoUpdate.debugValue =
        AppPref.uboScriptletsAutoUpdate.fallback;
  });

  test('CB-024: nothing is fetched until the user asks', () async {
    await scriptlets.load();
    expect(await scriptlets.maybeAutoUpdate(), isNull);
    AppPref.uboScriptletsAutoUpdate.debugValue = true;
    expect(await scriptlets.maybeAutoUpdate(), isNull,
        reason: 'a daily check updates a release the user downloaded');
    expect(ubo.asked, isEmpty);
  });

  test('CB-024: a download converts the release and keeps it', () async {
    final outcome = await scriptlets.download();
    expect(outcome, isA<ScriptletsInstalled>()
        .having((o) => o.tag, 'tag', '1.77.4')
        .having((o) => o.count, 'count', 2));
    expect(ubo.asked.first.host, 'api.github.com');
    expect(ubo.moduleFetches, 2);

    scriptlets.debugReset(store: store);
    await scriptlets.load();
    final kept = scriptlets.state.value.installed!;
    expect(kept.tag, '1.77.4');
    expect(kept.engineJson, contains('trustedSetFlag'));
  });

  test('CB-024: a release that cannot be read leaves the one in use',
      () async {
    await scriptlets.download();
    ubo
      ..latest = '1.78.0'
      ..releases['1.78.0'] = {
        'resources/scriptlets.js':
            '${_entry('v2:')}\nregisterScriptlet(setFlag, { name: "x.js", colour: 1 });',
        'resources/base.js': _base,
      };
    final outcome = await scriptlets.download();
    expect(outcome, isA<ScriptletsNotChanged>());
    expect(scriptlets.state.value.installed!.tag, '1.77.4');
    expect(scriptlets.state.value.checked, isNotNull);
  });

  test('CB-024: an import outside src/js stops the download', () async {
    ubo.releases['1.77.4']!['resources/scriptlets.js'] =
        "import '../../../evil.js';\n${_entry('v1:')}";
    expect(await scriptlets.download(), isA<ScriptletsNotChanged>());
    expect(ubo.moduleFetches, 1);
    expect(scriptlets.state.value.installed, isNull);
  });

  group('CB-027: the daily check', () {
    Future<void> newerOut() async {
      await scriptlets.download();
      ubo
        ..latest = '1.78.0'
        ..releases['1.78.0'] = {
          'resources/scriptlets.js': _entry('v2:'),
          'resources/base.js': _base,
        };
      ubo.asked.clear();
      AppPref.uboScriptletsAutoUpdate.debugValue = true;
    }

    final tomorrow = DateTime.now().add(const Duration(days: 2));

    test('runs at most once a day', () async {
      await newerOut();
      expect(await scriptlets.maybeAutoUpdate(), isNull);
      expect(ubo.asked, isEmpty);
    });

    test('installs where App Review does not apply', () async {
      await newerOut();
      debugHostDistribution = AppDistribution.direct;
      expect(await scriptlets.maybeAutoUpdate(now: tomorrow),
          isA<ScriptletsInstalled>().having((o) => o.tag, 'tag', '1.78.0'));
      expect(scriptlets.state.value.installed!.engineJson, contains('v2:'));
    });

    test('offers it and waits for a tap on an App Store build', () async {
      await newerOut();
      debugHostDistribution = AppDistribution.appStore;
      expect(await scriptlets.maybeAutoUpdate(now: tomorrow),
          isA<ScriptletsOffered>().having((o) => o.tag, 'tag', '1.78.0'));
      expect(ubo.moduleFetches, 0, reason: 'no code is downloaded unasked');
      expect(scriptlets.state.value.installed!.tag, '1.77.4');
      expect(scriptlets.state.value.offered, '1.78.0');

      expect(await scriptlets.download(), isA<ScriptletsInstalled>());
      expect(scriptlets.state.value.installed!.tag, '1.78.0');
      expect(scriptlets.state.value.offered, isNull);
    });
  });

  group('in the engine', () {
    final service = ContentBlockerService.instance;
    final skip = _libraryExists() ? false : 'library not built';

    Future<void> launch() async {
      PackageInfo.setMockInitialValues(
        appName: 'WebSpace',
        packageName: 'org.codeberg.theoden8.webspace',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
      SharedPreferences.setMockInitialValues({
        'content_blocker_lists': jsonEncode([
          {'id': 'ubo-filters', 'name': 'uBO', 'url': _uboList, 'enabled': true},
          {
            'id': 'custom_1',
            'name': 'elsewhere',
            'url': 'https://lists.example/elsewhere.txt',
            'enabled': true,
          },
        ]),
      });
      final lists = MemoryFileStore();
      await lists.writeText('ubo-filters.txt',
          contents: 'example.test##+js(trusted-set-flag, fromUbo, 1)\n');
      await lists.writeText('custom_1.txt',
          contents: 'example.test##+js(trusted-set-flag, fromElsewhere, 2)\n'
              'example.test##+js(sf, plain, 3)\n');
      service
        ..reset()
        ..store = lists;
      scriptlets.debugReset(store: store);
      await service.initialize(native: WebInterceptNative.initialize());
      await pumpEventQueue();
    }

    test('CB-025, CB-026: a page gets its host\'s scriptlets, trusted ones '
        'only from uBO\'s lists', () async {
      await scriptlets.download();
      await launch();
      final script = service.scriptletScriptFor('https://example.test/watch')!;
      expect(script, contains('trustedSetFlag'));
      expect(script, contains('fromUbo'));
      expect(script, isNot(contains('fromElsewhere')),
          reason: 'a list from elsewhere cannot call a trusted scriptlet');
      expect(script, contains('plain'));
      expect(script, contains('"host":"example.test"'));
      expect(service.scriptletScriptFor('https://other.test/'), isNull);
    }, skip: skip);

    test('CB-026: none until the scriptlets are downloaded, then at once',
        () async {
      await launch();
      expect(service.scriptletScriptFor('https://example.test/'), isNull);

      await scriptlets.download();
      await pumpEventQueue();
      expect(service.scriptletScriptFor('https://example.test/'),
          contains('setFlag'));

      await scriptlets.remove();
      await pumpEventQueue();
      expect(service.scriptletScriptFor('https://example.test/'), isNull);
    }, skip: skip);
  });
}

bool _libraryExists() => [
      'rust/webspace_adblock/target/release/libwebspace_adblock.so',
      'rust/webspace_adblock/target/release/libwebspace_adblock.dylib',
    ].any((p) => File('${Directory.current.path}/$p').existsSync());
