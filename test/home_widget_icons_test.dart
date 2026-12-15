import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/controllers/home_widget_publisher.dart';
import 'package:webspace/screens/add_site.dart' show FaviconUrlCache;
import 'package:webspace/services/file_store.dart';
import 'package:webspace/services/icon_image_store.dart';
import 'package:webspace/web_view_model.dart';

/// HSW-001: a widget gets the icon the app keeps on disk for a site it has
/// not drawn since it started, as after an update, not only one drawn this
/// run.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FaviconUrlCache.resetForTest();
    await FaviconUrlCache.initialize();
    IconImageStore.instance = IconImageStore(store: MemoryFileStore())..initialize();
  });

  test('HSW-001 an icon kept on disk reaches the widgets before it is drawn', () async {
    final site = WebViewModel(initUrl: 'https://news.example.test/', name: 'News');
    const icon = 'https://news.example.test/favicon.png';
    await FaviconUrlCache.set(site.initUrl, faviconUrl: icon);
    final bytes = Uint8List.fromList([137, 80, 78, 71]);
    await IconImageStore.instance.write(icon, bytes: bytes);

    final icons = await widgetIconsOf([site]);

    expect(icons[site.siteId], bytes);
    expect(identical((await widgetIconsOf([site]))[site.siteId], icons[site.siteId]), isTrue,
        reason: 'the same bytes each publish, so they cross the channel once');
  });

  test('HSW-001 a site with no icon anywhere sends none', () async {
    final site = WebViewModel(initUrl: 'https://plain.example.test/');
    expect(await widgetIconsOf([site]), isEmpty);
  });
}
