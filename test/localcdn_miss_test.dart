// ignore_for_file: depend_on_referenced_packages

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/services/localcdn_service.dart';
import 'package:webspace/services/outbound_http.dart';
import 'package:webspace/services/outbound_http_types.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/fake_outbound.dart';
import 'helpers/fake_path_provider.dart';
import 'helpers/isolations.dart';

/// A CDN request the cache lacks, as the Android interceptor asks Dart for
/// it: fetched from cdnjs through the site's own proxy and kept, or left to
/// reach the CDN the page named. The interceptor's side (the wait, serving
/// the copy) is `LocalCdnPerSiteTest`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  final service = LocalCdnService.instance;
  final site = SiteId('site-a');
  const key = 'vue/3.4.0/dist/vue.js';
  final siteProxy = UserProxySettings(
      type: ProxyType.HTTP, address: 'proxy.site-a.example:8080');

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('localcdn_miss');
    PathProviderPlatform.instance = FakePathProvider(dir);
    SharedPreferences.setMockInitialValues({});
    await service.initialize();
  });
  tearDownAll(() => dir.delete(recursive: true));

  late FakeOutbound cdnjs;
  setUp(() async {
    await service.clearCache();
    await AppPref.developerMode.set(true);
    cdnjs = FakeOutbound(
        responder: (request) => http.Response(request.url.path, 200));
    outboundHttp = cdnjs;
    service.routeMisses(site,
        misses: FetchMisses(OutboundProxy.ofSite(siteProxy, site: site)));
  });
  tearDown(resetOutboundHttp);

  test(
      'LCDN-005, LCDN-003: a miss is fetched from cdnjs through the site\'s '
      'proxy, kept, and served from the cache after', () async {
    final path = await service.fetchMiss(site, cacheKey: key);

    expect(cdnjs.requested,
        [Uri.parse('https://cdnjs.cloudflare.com/ajax/libs/$key')]);
    expect(cdnjs.lastQuery?.address, 'proxy.site-a.example:8080',
        reason: 'the fetch tells cdnjs what a site loads, so it leaves by '
            'the site\'s route, not the app\'s');
    expect(File(path!).readAsStringSync(), '/ajax/libs/$key');
    expect(service.cacheIndexSnapshot[key], path);

    expect(await service.fetchMiss(site, cacheKey: key), path);
    expect(cdnjs.requested, hasLength(1));
  });

  test('LCDN-005: one cdnjs lacks is asked of it once in a run, and passes',
      () async {
    cdnjs.responder = (_) => http.Response('', 404);
    expect(await service.fetchMiss(site, cacheKey: key), isNull);
    expect(await service.fetchMiss(site, cacheKey: key), isNull);
    expect(cdnjs.requested, hasLength(1));
    expect(service.cacheIndexSnapshot, isEmpty);
  });

  test('LCDN-005: two asks at once share one fetch', () async {
    final both = await Future.wait([
      service.fetchMiss(site, cacheKey: key),
      service.fetchMiss(site, cacheKey: key),
    ]);
    expect(both.first, isNotNull);
    expect(both.last, both.first);
    expect(cdnjs.requested, hasLength(1));
  });

  test('LCDN-005: outside developer mode no miss is fetched', () async {
    await AppPref.developerMode.set(false);
    expect(await service.fetchMiss(site, cacheKey: key), isNull);
    expect(cdnjs.requested, isEmpty);
  });

  test('LCDN-005: a site that passes its misses fetches none', () async {
    service.routeMisses(site, misses: const PassMisses());
    expect(await service.fetchMiss(site, cacheKey: key), isNull);
    expect(await service.fetchMiss(SiteId('never-built'), cacheKey: key),
        isNull);
    expect(cdnjs.requested, isEmpty);
  });

  test('LCDN-005: a key that steps out of its library is not fetched',
      () async {
    for (final bad in [
      'vue/../../other/1.0/x.js',
      'vue/3.4.0/./x.js',
      'vue//x.js',
      'vue/3.4.0/x.js?v=1',
    ]) {
      expect(await service.fetchMiss(site, cacheKey: bad), isNull,
          reason: bad);
    }
    expect(cdnjs.requested, isEmpty);
  });

  test(
      'LCDN-005: a site LocalCDN serves fetches its misses through its own '
      'proxy; an incognito one, or one LocalCDN skips, passes them', () {
    CdnMisses missesOf({required bool incognito, required bool localCdn}) =>
        CdnMisses.of(WebViewModel(
          initUrl: 'https://a.example',
          siteId: site,
          incognito: incognito,
          localCdnEnabled: localCdn,
          trackingProtectionEnabled: false,
          proxySettings: siteProxy,
        ).sitePosture(globalUserScripts: const [], isolation: fakeContainers()));

    expect(
        switch (missesOf(incognito: false, localCdn: true)) {
          FetchMisses(:final proxy) => proxy.resolved.address,
          PassMisses() => null,
        },
        'proxy.site-a.example:8080');
    expect(missesOf(incognito: true, localCdn: true), isA<PassMisses>());
    expect(missesOf(incognito: false, localCdn: false), isA<PassMisses>());
  });
}
