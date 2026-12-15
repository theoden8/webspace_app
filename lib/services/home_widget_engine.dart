/// What the home screen widgets show and what a tap on one does (HSW-001,
/// HSW-007): the user's app-tier sites and webspaces, the sites a search can
/// run in, every fact a widget draws, and the `webspace://` links it sends,
/// as one snapshot both platforms' widgets read. Pure: the page hands it plain
/// records, and an archive-tier site never reaches it. The
/// natives lay out what it says and decide nothing; a tap comes back as a
/// link [parseWidgetLink] reads.
library;

import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/utils/url_utils.dart';
import 'package:webspace/webspace_model.dart' show WebspaceId;

/// A site as the widgets see it.
typedef HomeWidgetSite = ({
  SiteId id,
  String name,
  String url,
  bool incognito,
  bool archived,
  bool running,
  int? unread,
  DateTime used,
});

/// A webspace as the widgets see it; [all] lists every shown site.
typedef HomeWidgetSpace = ({
  WebspaceId id,
  String name,
  List<SiteId> siteIds,
  bool all,
  bool archived,
});

/// A site a search can run in, and whether it searches the web.
typedef HomeWidgetSearch = ({SiteId id, bool web});

/// The app's look, which a widget set to follow the app takes.
enum HomeWidgetTheme { system, light, dark }

/// The snapshot's schema version; the native readers refuse any other.
const int kHomeWidgetSnapshotVersion = 2;

/// Every site a widget may name: every app-tier one. An archive-tier site
/// leaves no trace outside its archive (ARCH-001); an incognito one is named
/// as the app's own lists name it, since what it keeps from a run is its
/// data, not its place among the user's sites.
bool shownOnHomeScreen(HomeWidgetSite site) => !site.archived;

/// The sites a widget's search offers, in its order: the app's default
/// search site first, else the first that searches the web, else any.
List<HomeWidgetSearch> widgetSearchOrder(List<HomeWidgetSearch> searches,
    {required SiteId? searchDefault}) {
  final chosen = searches.where((s) => s.id == searchDefault).firstOrNull ??
      searches.where((s) => s.web).firstOrNull ??
      searches.firstOrNull;
  return [
    ?chosen,
    for (final s in searches)
      if (s.id != chosen?.id) s,
  ];
}

/// The snapshot as the channel carries it.
Map<String, Object?> homeWidgetSnapshot({
  required List<HomeWidgetSite> sites,
  required List<HomeWidgetSpace> spaces,
  required List<HomeWidgetSearch> searches,
  required SiteId? searchDefault,
  required WebspaceId? selected,
  required HomeWidgetTheme theme,
  required int accent,
}) {
  final shown = [for (final s in sites) if (shownOnHomeScreen(s)) s];
  final ids = {for (final s in shown) s.id};
  final byId = {for (final s in shown) s.id: s};
  final ordered = widgetSearchOrder(
      [for (final s in searches) if (ids.contains(s.id)) s],
      searchDefault: searchDefault);
  return {
    'v': kHomeWidgetSnapshotVersion,
    'theme': theme.name,
    'palette': {
      for (final look in WidgetLook.values) look.name: look.palette(accent),
    },
    'selected': ?selected,
    'searchLink': searchLink(query: '', site: null).toString(),
    'sites': [
      for (final s in shown)
        {
          'id': s.id,
          'name': s.name,
          'host': _host(s.url),
          'match': _matchKey(s),
          'letter': _letter(s.name, url: s.url),
          'color': siteColor(_host(s.url).isEmpty ? s.name : _host(s.url)),
          'running': s.running,
          'unread': ?s.unread,
          'link': siteLink(s.id).toString(),
        },
    ],
    'webspaces': [
      for (final w in spaces)
        if (!w.archived)
          {
            'id': w.id,
            'name': w.name,
            'all': w.all,
            'sites': w.all
                ? [for (final s in shown) s.id]
                : [for (final id in w.siteIds) if (ids.contains(id)) id],
            'recent': _byRecency(w.all
                ? shown
                : [for (final id in w.siteIds) ?byId[id]]),
            'link': webspaceLink(w.id).toString(),
          },
    ],
    'search': [
      for (final s in ordered) {'id': s.id, 'web': s.web},
    ],
  };
}

/// A webspace's sites most recently used first, the app's order kept among
/// equals: the order a widget shows them in when they do not all fit.
List<SiteId> _byRecency(List<HomeWidgetSite> sites) => [
      for (final s in [...sites]..sort((a, b) => b.used.compareTo(a.used))) s.id,
    ];

/// What a site is found by as text is typed: its name and host.
String _matchKey(HomeWidgetSite s) => '${s.name} ${_host(s.url)}'.toLowerCase();

String _host(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return host.startsWith('www.') ? host.substring(4) : host;
}

/// The glyph a site without an icon is drawn with: its name's first letter,
/// else its host's.
String _letter(String name, {required String url}) {
  for (final source in [name, _host(url)]) {
    for (final rune in source.runes) {
      final c = String.fromCharCode(rune);
      if (c.trim().isNotEmpty) return c.toUpperCase();
    }
  }
  return '?';
}

/// The colour a site without an icon is drawn on, as opaque ARGB: a hue
/// from an FNV-1a hash of [key], so a site keeps its colour on every
/// device and in both platforms' widgets.
int siteColor(String key) {
  var h = 0x811c9dc5;
  for (final unit in key.toLowerCase().codeUnits) {
    h = ((h ^ unit) * 0x01000193) & 0xffffffff;
  }
  return _hsv(hue: (h % 360).toDouble(), s: 0.55, v: 0.78);
}

int _hsv({required double hue, required double s, required double v}) {
  final c = v * s;
  final x = c * (1 - ((hue / 60) % 2 - 1).abs());
  final m = v - c;
  final (r, g, b) = switch (hue ~/ 60) {
    0 => (c, x, 0.0),
    1 => (x, c, 0.0),
    2 => (0.0, c, x),
    3 => (0.0, x, c),
    4 => (x, 0.0, c),
    _ => (c, 0.0, x),
  };
  int ch(double f) => ((f + m) * 255).round();
  return 0xff000000 | ch(r) << 16 | ch(g) << 8 | ch(b);
}

/// The two looks a widget is drawn in, light and dark: a widget set to
/// follow the app takes the app's, else the system's.
enum WidgetLook {
  light(surface: 0xFFFBFCFE, field: 0xFFF0F3F8, text: 0xFF1D232C, subtext: 0xFF6B7482),
  dark(surface: 0xFF171B22, field: 0xFF252C36, text: 0xFFE6EAF0, subtext: 0xFF9AA3B0);

  const WidgetLook({
    required this.surface,
    required this.field,
    required this.text,
    required this.subtext,
  });

  final int surface;
  final int field;
  final int text;
  final int subtext;

  Map<String, int> palette(int accent) => {
        'surface': surface,
        'field': field,
        'text': text,
        'subtext': subtext,
        'accent': 0xff000000 | accent,
        'onAccent': _onAccent(accent),
      };
}

int _onAccent(int argb) {
  final r = argb >> 16 & 0xff, g = argb >> 8 & 0xff, b = argb & 0xff;
  return 0.299 * r + 0.587 * g + 0.114 * b > 160 ? 0xFF0C1220 : 0xFFFFFFFF;
}

/// A tap on a widget, as the widgets send it.
sealed class WidgetLink {
  const WidgetLink();
}

/// Open the site, as its pinned shortcut would.
final class WidgetOpenSite extends WidgetLink {
  const WidgetOpenSite(this.id);
  final SiteId id;
}

/// Show the webspace.
final class WidgetOpenWebspace extends WidgetLink {
  const WidgetOpenWebspace(this.id);
  final WebspaceId id;
}

/// What was typed, and the search site picked for it, if one was.
final class WidgetSearch extends WidgetLink {
  const WidgetSearch({required this.query, required this.site});
  final String query;
  final SiteId? site;
}

Uri siteLink(SiteId id) =>
    Uri(scheme: 'webspace', host: 'site', queryParameters: {'id': id});

Uri webspaceLink(WebspaceId id) =>
    Uri(scheme: 'webspace', host: 'webspace', queryParameters: {'id': id});

/// The search link. A widget adds `q` and `site` to the snapshot's bare
/// one, which is all a native ever composes.
Uri searchLink({required String query, required SiteId? site}) {
  final params = {if (query.isNotEmpty) 'q': query, 'site': ?site};
  return Uri(
      scheme: 'webspace',
      host: 'search',
      queryParameters: params.isEmpty ? null : params);
}

/// The widget link [raw] is, or null for any other URL.
WidgetLink? parseWidgetLink(Uri raw) {
  if (raw.scheme.toLowerCase() != 'webspace') return null;
  final Map<String, String> query;
  try {
    query = raw.queryParameters;
  } on FormatException {
    return null;
  }
  switch (raw.host.toLowerCase()) {
    case 'site':
      return switch (SiteId.parse(query['id'])) {
        final id? => WidgetOpenSite(id),
        null => null,
      };
    case 'webspace':
      return switch (WebspaceId.parse(query['id'])) {
        final id? => WidgetOpenWebspace(id),
        null => null,
      };
    case 'search':
      return WidgetSearch(
          query: (query['q'] ?? '').trim(), site: SiteId.parse(query['site']));
  }
  return null;
}

/// What a widget's search does.
sealed class WidgetSearchPlan {
  const WidgetSearchPlan();
}

/// Nothing typed, as an iOS widget sends: the app's own search over the
/// user's sites ([findRows]), [search] the search site it offers.
final class SearchFind extends WidgetSearchPlan {
  const SearchFind({required this.search});
  final SiteId? search;
}

/// Ask: the app's search, on what was typed, over [inSite] shown first;
/// null keeps the site on screen.
final class SearchAsk extends WidgetSearchPlan {
  const SearchAsk(this.query, {required this.inSite});
  final String query;
  final SiteId? inSite;
}

/// What was typed is an address: it opens as a shared link would.
final class SearchAddress extends WidgetSearchPlan {
  const SearchAddress(this.url);
  final Uri url;
}

/// Search for the query in [site].
final class SearchIn extends WidgetSearchPlan {
  const SearchIn(this.site);
  final SiteId site;
}

/// What [search] does, given the sites a widget may search in, in their
/// order: a picked site searches; else an address opens; else the first
/// search site searches; else the app asks. Nothing typed (an iOS widget
/// types nothing) finds, offering the picked site's search, else the first
/// search site's. Whether text is an address is
/// [looksLikeAddress], the URL bar's own rule.
WidgetSearchPlan planWidgetSearch(WidgetSearch search,
    {required List<SiteId> searchSites}) {
  final q = search.query;
  final picked = switch (search.site) {
    final site? when searchSites.contains(site) => site,
    _ => null,
  };
  if (q.isEmpty) return SearchFind(search: picked ?? searchSites.firstOrNull);
  if (picked != null) return SearchIn(picked);
  if (looksLikeAddress(q)) {
    final url = Uri.tryParse(ensureUrlScheme(q));
    if (url != null && url.host.isNotEmpty) return SearchAddress(url);
  }
  return switch (searchSites.firstOrNull) {
    final site? => SearchIn(site),
    null => SearchAsk(q, inSite: null),
  };
}

/// A row of the app's own search ([SearchFind]).
sealed class FindRow {
  const FindRow();
}

/// One of the user's sites, opened as a widget's tap on it opens it.
final class FindSite extends FindRow {
  const FindSite(this.id);
  final SiteId id;
}

/// What was typed, searched in [site].
final class FindSearch extends FindRow {
  const FindSearch(this.query, {required this.site});
  final String query;
  final SiteId site;
}

/// What was typed, handed on as a widget's search with no site: the URL
/// bar's rule decides whether it opens or searches.
final class FindGo extends FindRow {
  const FindGo(this.query);
  final String query;
}

/// The rows the app's own search offers for [typed] (HSW-003), as the
/// Android search screen lists them: the sites a widget may name whose name
/// or host holds the text, at most twelve for nothing typed and eight
/// otherwise; then, for text, a search in [search], with going to it first
/// when it is an address ([looksLikeAddress]), and offered at all only then
/// or when there is no search site, so Enter on a word searches.
List<FindRow> findRows(String typed,
    {required List<HomeWidgetSite> sites, required SiteId? search}) {
  final q = typed.trim();
  final needle = q.toLowerCase();
  final matches = [
    for (final s in sites)
      if (shownOnHomeScreen(s) && _matchKey(s).contains(needle)) FindSite(s.id),
  ].take(q.isEmpty ? 12 : 8).toList();
  if (q.isEmpty) return matches;
  final address = looksLikeAddress(q);
  return [
    ...matches,
    if (address && matches.isEmpty) FindGo(q),
    if (search != null) FindSearch(q, site: search),
    if ((address && matches.isNotEmpty) || (!address && search == null)) FindGo(q),
  ];
}
