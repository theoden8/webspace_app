import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/screens/add_site.dart' show FaviconUrlCache;
import 'package:webspace/services/background_wake_engine.dart'
    show unreadCountFromTitle;
import 'package:webspace/services/home_widget_engine.dart';
import 'package:webspace/services/home_widgets.dart';
import 'package:webspace/services/icon_png_export.dart';
import 'package:webspace/services/icon_service.dart' show cachedIconBytes;
import 'package:webspace/services/web_search_engine.dart' show SearchKind;
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_search.dart';

/// The sites a widget's search may run in, before [widgetSearchOrder].
List<HomeWidgetSearch> widgetSearchesOf(Iterable<WebViewModel> models) => [
      for (final m in models)
        if (!m.incognito && !m.isArchiveTier)
          if (m.searchCapability case final c?)
            (id: m.siteId, web: c.kind == SearchKind.web),
    ];

/// The page's sites as the widgets see them.
List<HomeWidgetSite> homeWidgetSitesOf(SiteRuntime sites) {
  final running = {for (final m in sites.loaded) m.siteId};
  return [
    for (final m in sites.models)
      (
        id: m.siteId,
        name: m.getDisplayName(),
        url: m.initUrl,
        incognito: m.incognito,
        archived: m.isArchiveTier,
        running: running.contains(m.siteId),
        unread: unreadCountFromTitle(m.pageTitle),
        used: m.tabs.map((t) => t.lastActiveAt).fold(
            DateTime.fromMillisecondsSinceEpoch(0),
            (a, b) => b.isAfter(a) ? b : a),
      ),
  ];
}

/// Keeps the home screen widgets (HSW-001) on the page's sites: [changed]
/// after any save that moves what they show, and once more whenever the app
/// leaves the screen, which also carries the icons learned since.
class HomeWidgetPublisher {
  HomeWidgetPublisher({required this.sites, required this.theme}) {
    if (!homeWidgetsHere) return;
    _lifecycle = AppLifecycleListener(onHide: _publish);
    AppPref.webSearchDefaultSite.listenable.addListener(changed);
  }

  final SiteRuntime sites;
  final AppThemeSettings Function() theme;
  AppLifecycleListener? _lifecycle;
  bool _scheduled = false;

  /// What the widgets show may have changed; a burst of saves sends once.
  void changed() {
    if (!homeWidgetsHere || _scheduled) return;
    _scheduled = true;
    scheduleMicrotask(() {
      _scheduled = false;
      _publish();
    });
  }

  void dispose() {
    _lifecycle?.dispose();
    if (homeWidgetsHere) {
      AppPref.webSearchDefaultSite.listenable.removeListener(changed);
    }
  }

  void _publish() {
    if (isDemoMode) return;
    final all = homeWidgetSitesOf(sites);
    final shownIds = {
      for (final s in all)
        if (shownOnHomeScreen(s)) s.id,
    };
    final icons = <SiteId, Uint8List>{};
    for (final m in sites.models) {
      if (!shownIds.contains(m.siteId)) continue;
      final icon = knownSiteIcon(m.initUrl, customIcon: m.customIconPng) ??
          switch (FaviconUrlCache.get(m.initUrl)) {
            final url? => cachedIconBytes(url),
            null => null,
          };
      if (icon != null) icons[m.siteId] = icon;
    }
    final look = theme();
    HomeWidgets.instance.publish(
      snapshot: homeWidgetSnapshot(
        sites: all,
        spaces: [
          for (final w in sites.webspaces)
            (
              id: w.id,
              name: w.name,
              siteIds: w.siteIds,
              all: w.isAll,
              archived: w.isArchiveTier,
            ),
        ],
        searches: widgetSearchesOf(sites.models),
        searchDefault: SiteId.parse(AppPref.webSearchDefaultSite.value),
        selected: sites.selectedWebspaceId,
        theme: switch (look.themeMode) {
          ThemeMode.system => HomeWidgetTheme.system,
          ThemeMode.light => HomeWidgetTheme.light,
          ThemeMode.dark => HomeWidgetTheme.dark,
        },
        accent: look.accentColor.color.toARGB32(),
      ),
      icons: icons,
    );
  }
}
