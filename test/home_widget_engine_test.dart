import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/home_widget_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/webspace_model.dart' show WebspaceId;

HomeWidgetSite _site(String id,
        {bool incognito = false, bool archived = false, bool running = false}) =>
    (
      id: SiteId(id),
      name: id.toUpperCase(),
      url: 'https://$id.example/',
      incognito: incognito,
      archived: archived,
      running: running,
    );

Map<String, Object?> _snapshot({
  List<HomeWidgetSite>? sites,
  List<HomeWidgetSpace> spaces = const [],
  List<HomeWidgetSearch> searches = const [],
  SiteId? searchDefault,
}) =>
    homeWidgetSnapshot(
      sites: sites ?? [_site('a'), _site('b')],
      spaces: spaces,
      searches: searches,
      searchDefault: searchDefault,
      selected: null,
      theme: HomeWidgetTheme.system,
      accent: 0xFF6B8DD6,
    );

List<Object?> _ids(Object? list) => [for (final e in list! as List) (e as Map)['id']];

void main() {
  group('home widget snapshot (HSW-001)', () {
    test('an incognito site and an archived site are left out of everything', () {
      final snap = _snapshot(
        sites: [_site('a'), _site('inc', incognito: true), _site('arc', archived: true)],
        spaces: [
          (id: WebspaceId.all, name: 'All', siteIds: const [], all: true, archived: false),
          (
            id: WebspaceId('w'),
            name: 'Work',
            siteIds: [SiteId('arc'), SiteId('a'), SiteId('inc')],
            all: false,
            archived: false,
          ),
          (id: WebspaceId('x'), name: 'Vault', siteIds: [SiteId('arc')], all: false, archived: true),
        ],
        searches: [
          (id: SiteId('inc'), template: 'https://inc.example/?q=%s', web: true),
          (id: SiteId('a'), template: 'https://a.example/?q=%s', web: false),
        ],
      );
      expect(_ids(snap['sites']), ['a']);
      final spaces = snap['webspaces']! as List;
      expect(_ids(spaces), [WebspaceId.all, 'w'], reason: 'an archive-tier webspace stays off');
      expect([for (final w in spaces) (w as Map)['sites']], [
        ['a'],
        ['a'],
      ]);
      expect(_ids(snap['search']), ['a']);
    });

    test('the default search site comes first, else a web search, else any', () {
      final searches = <HomeWidgetSearch>[
        (id: SiteId('a'), template: 'https://a.example/?q=%s', web: false),
        (id: SiteId('b'), template: 'https://b.example/?q=%s', web: true),
      ];
      expect(_ids(_snapshot(searches: searches, searchDefault: SiteId('a'))['search']), ['a', 'b']);
      expect(_ids(_snapshot(searches: searches)['search']), ['b', 'a']);
      expect(_ids(_snapshot(searches: searches, searchDefault: SiteId('gone'))['search']), ['b', 'a']);
    });

    test('a site carries its host and whether it is running', () {
      final snap = _snapshot(sites: [_site('a', running: true)]);
      final site = (snap['sites']! as List).single as Map;
      expect(site['host'], 'a.example');
      expect(site['running'], isTrue);
      expect(snap['v'], kHomeWidgetSnapshotVersion);
    });
  });
}
