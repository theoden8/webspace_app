/// What the Android home screen widgets show (HSW-001): the user's app-tier
/// sites and webspaces, the sites a search can run in, and the app's colours,
/// as one snapshot the native side reads. Pure: the page hands it plain
/// records, and an archive-tier or incognito site never reaches it.
library;

import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/webspace_model.dart' show WebspaceId;

/// A site as the widgets see it.
typedef HomeWidgetSite = ({
  SiteId id,
  String name,
  String url,
  bool incognito,
  bool archived,
  bool running,
});

/// A webspace as the widgets see it; [all] lists every shown site.
typedef HomeWidgetSpace = ({
  WebspaceId id,
  String name,
  List<SiteId> siteIds,
  bool all,
  bool archived,
});

/// A site a search can run in: its address with `%s` where the query goes.
typedef HomeWidgetSearch = ({SiteId id, String template, bool web});

/// The app's look, which a widget set to follow the app takes.
enum HomeWidgetTheme { system, light, dark }

/// The snapshot's schema version; the native reader refuses any other.
const int kHomeWidgetSnapshotVersion = 1;

/// Every site a widget may name: app-tier and not incognito. An incognito
/// site promises nothing of it outlives the run, and a launcher keeps its
/// widgets' last face.
bool shownOnHomeScreen(HomeWidgetSite site) =>
    !site.archived && !site.incognito;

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
  final searchable = [for (final s in searches) if (ids.contains(s.id)) s];
  final chosen = searchable.where((s) => s.id == searchDefault).firstOrNull ??
      searchable.where((s) => s.web).firstOrNull ??
      searchable.firstOrNull;
  final ordered = [
    ?chosen,
    for (final s in searchable)
      if (s.id != chosen?.id) s,
  ];
  return {
    'v': kHomeWidgetSnapshotVersion,
    'theme': theme.name,
    'accent': accent,
    'selected': selected,
    'sites': [
      for (final s in shown)
        {
          'id': s.id,
          'name': s.name,
          'url': s.url,
          'host': Uri.tryParse(s.url)?.host ?? '',
          'running': s.running,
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
          },
    ],
    'search': [
      for (final s in ordered)
        {'id': s.id, 'template': s.template, 'web': s.web},
    ],
  };
}
