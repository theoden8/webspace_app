import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/web_view_model.dart';
import 'helpers/isolations.dart';

/// What the native side is told for [site], as its webview, its popups and
/// its background checks are all built.
bool? _native(WebViewModel site) => WebViewFactory.siteSettings(
      (
        containerId: null,
        proxy: null,
        proxyUnavailable: false,
        proxyConfigured: false,
        relayDown: false,
        releasesContainerProxy: false,
      ),
      posture: site.sitePosture(
          globalUserScripts: const [], isolation: fakeContainers()),
      textZoom: 100,
      desktopMode: false,
    ).runsWhileDetached;

void main() {
  test('NOTIF-023 a notification site keeps running off screen', () {
    expect(
        _native(WebViewModel(
            initUrl: 'https://chat.example', notificationsEnabled: true)),
        isTrue);
  });

  test('NOTIF-023 any other site is left to WebKit, which suspends it', () {
    expect(_native(WebViewModel(initUrl: 'https://news.example')), isNull);
  });
}
