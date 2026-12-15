import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/home_widget_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/webspace_model.dart' show WebspaceId;

HomeWidgetSite _site(String id,
        {String? name,
        String? url,
        bool incognito = false,
        bool archived = false,
        bool running = false,
        int? unread,
        int used = 0}) =>
    (
      id: SiteId(id),
      name: name ?? id.toUpperCase(),
      url: url ?? 'https://$id.example/',
      incognito: incognito,
      archived: archived,
      running: running,
      unread: unread,
      used: DateTime.fromMillisecondsSinceEpoch(used),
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

/// The snapshot every platform's reader is held to: the Kotlin and Swift
/// tests parse this same file (HSW-008).
const _fixture = 'test/fixtures/home_widget_snapshot.json';

Map<String, Object?> _fixtureSnapshot() => homeWidgetSnapshot(
      sites: [
        _site('s-mastodon',
            name: 'Mastodon',
            url: 'https://mastodon.social/home',
            running: true,
            unread: 3,
            used: 1),
        _site('s-ddg',
            name: 'DuckDuckGo', url: 'https://www.duckduckgo.com/', used: 2),
        _site('s-secret', name: 'Secret', incognito: true),
        _site('s-vault', name: 'Vault', archived: true),
      ],
      spaces: [
        (id: WebspaceId.all, name: 'All', siteIds: const [], all: true, archived: false),
        (
          id: WebspaceId('w-social'),
          name: 'Social',
          siteIds: [SiteId('s-mastodon'), SiteId('s-vault')],
          all: false,
          archived: false,
        ),
        (id: WebspaceId('w-hidden'), name: 'Hidden', siteIds: [SiteId('s-vault')], all: false, archived: true),
      ],
      searches: [
        (id: SiteId('s-mastodon'), web: false),
        (id: SiteId('s-ddg'), web: true),
      ],
      searchDefault: null,
      selected: WebspaceId('w-social'),
      theme: HomeWidgetTheme.dark,
      accent: 0xFF6B8DD6,
    );

void main() {
  group('home widget snapshot (HSW-001)', () {
    test('an archived site is left out of everything, an incognito one is not', () {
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
          (id: SiteId('inc'), web: true),
          (id: SiteId('a'), web: false),
        ],
      );
      expect(_ids(snap['sites']), ['a', 'inc']);
      final spaces = snap['webspaces']! as List;
      expect(_ids(spaces), [WebspaceId.all, 'w'], reason: 'an archive-tier webspace stays off');
      expect([for (final w in spaces) (w as Map)['sites']], [
        ['a', 'inc'],
        ['a', 'inc'],
      ]);
      expect(_ids(snap['search']), ['inc', 'a']);
    });

    test('the default search site comes first, else a web search, else any', () {
      final searches = <HomeWidgetSearch>[
        (id: SiteId('a'), web: false),
        (id: SiteId('b'), web: true),
      ];
      expect(_ids(_snapshot(searches: searches, searchDefault: SiteId('a'))['search']), ['a', 'b']);
      expect(_ids(_snapshot(searches: searches)['search']), ['b', 'a']);
      expect(_ids(_snapshot(searches: searches, searchDefault: SiteId('gone'))['search']), ['b', 'a']);
    });

    test('a site carries what a widget draws, decided here', () {
      final snap = _snapshot(sites: [
        _site('a', name: 'élan', url: 'https://www.a.example/x', running: true, unread: 4),
      ]);
      final site = (snap['sites']! as List).single as Map;
      expect(site['host'], 'a.example');
      expect(site['letter'], 'É');
      expect(site['match'], 'élan a.example');
      expect(site['color'], siteColor('a.example'));
      expect(site['running'], isTrue);
      expect(site['unread'], 4);
      expect(site['link'], 'webspace://site?id=a');
      expect(snap['v'], kHomeWidgetSnapshotVersion);
    });

    test('a site colour is opaque and the same for the same host', () {
      expect(siteColor('example.org') >> 24, 0xff);
      expect(siteColor('Example.org'), siteColor('example.org'));
      expect(siteColor('example.org'), isNot(siteColor('example.com')));
    });
  });

  group('the order a widget shows sites in when they do not fit (HSW-009)', () {
    List<Object?> recent(String space, {required List<HomeWidgetSite> sites}) {
      final snap = _snapshot(sites: sites, spaces: [
        (id: WebspaceId.all, name: 'All', siteIds: const [], all: true, archived: false),
        (
          id: WebspaceId('w'),
          name: 'W',
          siteIds: [for (final s in sites) s.id],
          all: false,
          archived: false,
        ),
      ]);
      final w = (snap['webspaces']! as List)
          .cast<Map<String, Object?>>()
          .firstWhere((w) => w['id'] == space);
      return w['recent']! as List;
    }

    test('the most recently used first, the app order kept among equals', () {
      final sites = [
        _site('a', used: 1),
        _site('b', used: 3),
        _site('c', used: 1),
        _site('d', used: 2),
      ];
      expect(recent('w', sites: sites), ['b', 'd', 'a', 'c']);
      expect(recent(WebspaceId.all, sites: sites), ['b', 'd', 'a', 'c']);
    });

    test('a site no widget shows is in no order', () {
      expect(recent('w', sites: [_site('a', used: 1), _site('arc', archived: true, used: 9)]), ['a']);
    });
  });

  group('one snapshot for every platform (HSW-008)', () {
    test('the engine builds the committed fixture', () {
      final committed = jsonDecode(File(_fixture).readAsStringSync());
      expect(jsonDecode(jsonEncode(_fixtureSnapshot())), committed,
          reason: 'the engine changed what the widgets read: update '
              '$_fixture and the Kotlin and Swift readers with it');
    });
  });

  group('widget links (HSW-007)', () {
    test('each link the snapshot spells out reads back as its tap', () {
      expect(parseWidgetLink(siteLink(SiteId('a'))),
          isA<WidgetOpenSite>().having((l) => l.id, 'id', 'a'));
      expect(parseWidgetLink(webspaceLink(WebspaceId('w'))),
          isA<WidgetOpenWebspace>().having((l) => l.id, 'id', 'w'));
      final search = parseWidgetLink(searchLink(query: 'a b&c', site: SiteId('s')));
      expect(search, isA<WidgetSearch>());
      search as WidgetSearch;
      expect(search.query, 'a b&c');
      expect(search.site, 's');
      final bare = parseWidgetLink(Uri.parse('webspace://search'))! as WidgetSearch;
      expect(bare.query, '');
      expect(bare.site, isNull);
    });

    test('any other webspace link is not a widget link', () {
      expect(parseWidgetLink(Uri.parse('webspace://open?url=https%3A%2F%2Fa.example')), isNull);
      expect(parseWidgetLink(Uri.parse('webspace://qr/site/v1/x')), isNull);
      expect(parseWidgetLink(Uri.parse('webspace://site')), isNull);
      expect(parseWidgetLink(Uri.parse('https://site?id=a')), isNull);
    });
  });

  group('a widget search (HSW-007)', () {
    final sites = [SiteId('ddg'), SiteId('wiki')];
    WidgetSearchPlan plan(String q, {String? site}) =>
        planWidgetSearch(WidgetSearch(query: q, site: SiteId.parse(site)),
            searchSites: sites);

    test('nothing typed finds over the sites, offering the picked search', () {
      expect(plan(''),
          isA<SearchFind>().having((p) => p.search, 'search', 'ddg'));
      expect(plan('', site: 'wiki'),
          isA<SearchFind>().having((p) => p.search, 'search', 'wiki'));
      expect(plan('', site: 'gone'),
          isA<SearchFind>().having((p) => p.search, 'search', 'ddg'));
    });

    test('a picked search site searches, even for an address', () {
      expect(plan('example.org', site: 'wiki'),
          isA<SearchIn>().having((p) => p.site, 'site', 'wiki'));
    });

    test('an address opens, by the URL bar\'s rule', () {
      expect(plan('example.org/x'),
          isA<SearchAddress>().having((p) => '${p.url}', 'url', 'https://example.org/x'));
      expect(plan('localhost:8080'), isA<SearchAddress>());
    });

    test('words search in the first search site', () {
      expect(plan('two words'),
          isA<SearchIn>().having((p) => p.site, 'site', 'ddg'));
      expect(plan('x', site: 'gone'),
          isA<SearchIn>().having((p) => p.site, 'site', 'ddg'));
    });

    test('with no search site, the app asks on the words', () {
      expect(
          planWidgetSearch(const WidgetSearch(query: 'words', site: null),
              searchSites: const []),
          isA<SearchAsk>().having((p) => p.query, 'query', 'words'));
    });
  });

  group('the app\'s own search (HSW-003)', () {
    HomeWidgetSite site(String id, {required String name, required String url, bool incognito = false}) => (
          id: SiteId(id),
          name: name,
          url: url,
          incognito: incognito,
          archived: false,
          running: false,
          unread: null,
          used: DateTime.fromMillisecondsSinceEpoch(0),
        );
    final sites = [
      site('m', name: 'Mastodon', url: 'https://www.mastodon.social'),
      site('d', name: 'DuckDuckGo', url: 'https://duckduckgo.com'),
      site('h', name: 'Mail', url: 'https://mail.example', incognito: true),
    ];
    String rows(String typed, {String? search = 'd'}) => [
          for (final r in findRows(typed, sites: sites, search: SiteId.parse(search)))
            switch (r) {
              FindSite(:final id) => 'site $id',
              FindSearch(:final query, :final site) => 'search $query in $site',
              FindGo(:final query) => 'go $query',
            },
        ].join(', ');

    test('nothing typed lists the sites a widget may name', () {
      expect(rows(''), 'site m, site d, site h');
    });

    test('a name or a host matches, then going and searching', () {
      expect(rows('MASTO'), 'site m, search MASTO in d');
      expect(rows('social'), 'site m, search social in d');
      expect(rows('www'), 'search www in d', reason: 'a host is matched without its www');
      expect(rows('mastodon.social'), 'site m, search mastodon.social in d, go mastodon.social');
    });

    test('an address goes first when nothing matched, a word searches; no search site, no search', () {
      expect(rows('example.org'), 'go example.org, search example.org in d');
      expect(rows('mail'), 'site h, search mail in d', reason: 'an incognito site is offered as any other');
      expect(rows('flutter'), 'search flutter in d', reason: 'Enter on a word searches');
      expect(rows('zzz', search: null), 'go zzz');
    });
  });
}
