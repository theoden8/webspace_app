part of 'webspace_page.dart';

/// The page's answers to a link a site's own webview offers: the long-press
/// sheet (TAB-006) and a click that asks for a new tab (TAB-029).
extension _PageLinks on _WebSpacePageState {
  /// The "Open in new tab" rows for [url] from [model]'s tab on screen
  /// (TAB-006, LIR-020): one for a link in that tab's domain, running as that
  /// tab runs; else one per site of the user's that may run it in [model]'s
  /// tree, the order [LinkIntentDispatchEngine.newTabHosts] gives; else one,
  /// off, saying why. None for a site without tabs.
  List<_NewTabRow> _newTabRows(WebViewModel model, {required String url}) {
    if (!_tabs.enabledFor(model)) return const [];
    if (_inTabDomain(model, url: url)) return const [_SameIdentity()];
    final linkDomain = getNormalizedDomain(url);
    final uri = Uri.tryParse(url);
    if (uri == null) return const [];
    final identity = model.runningIdentity;
    final hosts = LinkIntentDispatchEngine.newTabHosts(
      url: uri,
      urlNavigationDomain: linkDomain,
      source: SiteRoute(identity),
      sourcePrefs: identity.outboundPreferences,
      hosts: _links.tabHostsIn(model, source: identity),
    );
    final sites = [
      for (final id in hosts)
        if (_sites.byId(id) case final site?) _AsSite(site),
    ];
    return sites.isEmpty ? [_NoHost(uri.host)] : sites;
  }

  /// Whether [url] is in the domain of the site [model]'s tab on screen
  /// runs as, so a new tab of it runs as that tab does (TAB-006).
  bool _inTabDomain(WebViewModel model, {required String url}) =>
      getNormalizedDomain(url) == getNormalizedDomain(model.navigationHomeUrl);

  /// Opens [url] as [row] says, parked under the tab on screen.
  void _openNewTab(WebViewModel model,
      {required String url, required _NewTabRow row}) {
    switch (row) {
      case _SameIdentity():
        // A sibling of the tab on screen: same container, and when that tab
        // follows an opener's switch (LIR-034), so does it.
        final active = model.activeTab;
        unawaited(_tabs.openLinkInNewTab(model, url: url,
            hostSiteId: active.hostSiteId,
            openerSiteId: active.openerSiteId,
            homeUrl: active.homeUrl));
      case _AsSite(:final site):
        // The user named the site, so no switch moves it (LIR-020).
        unawaited(_tabs.openLinkInNewTab(model, url: url,
            hostSiteId: site.siteId, openerSiteId: null));
      case _NoHost():
        break;
    }
  }

  /// The "Keep as tab" rows of a nested screen running as [screen] over
  /// [owner]'s tab, for its page at [url] (LIR-021): one keeping it as
  /// [screen] where that site may run it in the tree, else one per site
  /// that may, else one, off, saying why. None for a site without tabs.
  List<KeepAsTabRow> _keepRows(
    WebViewModel owner, {
    required WebViewModel screen,
    required String url,
    required void Function(
            {required SiteId host, required String url, required String? title})
        keep,
  }) {
    if (!_tabs.enabledFor(owner)) return const [];
    final uri = Uri.tryParse(url);
    final hosts = uri == null
        ? const KeepAsOneOf([])
        : LinkIntentDispatchEngine.keepAsTabHosts(
            url: uri,
            urlNavigationDomain: getNormalizedDomain(url),
            screen: SiteRoute(screen),
            screenMayHost: identical(screen, owner) ||
                _tabs.mayHost(screen, owner: owner),
            screenPrefs: screen.outboundPreferences,
            hosts: _links.tabHostsIn(owner, source: screen),
          );
    KeepAsTabRow row(SiteId host,
            {required String Function(AppLocalizations loc) label}) =>
        (
          title: label,
          note: (_) => null,
          keep: ({required url, required title}) =>
              keep(host: host, url: url, title: title),
        );
    return switch (hosts) {
      KeepAsItsSite(:final site) => [
          row(site, label: (loc) => loc.tabsKeepAsTab),
        ],
      KeepAsOneOf(:final sites) when sites.isNotEmpty => [
          for (final id in sites)
            if (_sites.byId(id) case final site?)
              row(id,
                  label: (loc) => loc.tabsKeepAsTabAs(site.getDisplayName())),
        ],
      KeepAsOneOf() => [
          (
            title: (loc) => loc.tabsKeepAsTab,
            note: (loc) => loc.tabsKeepNoSite(uri?.host ?? url),
            keep: null,
          ),
        ],
    };
  }

  /// A long press that landed on a link. In-domain links can become a tab of
  /// this site; anything else keeps today's behaviour, and the sheet says why
  /// rather than silently offering nothing. A site without tabs gets the sheet
  /// without its New tab row.
  Future<void> _showLinkLongPressMenu(WebViewModel model,
          {required String url}) =>
      _linkMenuGuard.run(() => _linkMenu(model, url: url));

  Future<void> _linkMenu(WebViewModel model, {required String url}) async {
    if (_kioskLocked) return;
    if (!identical(model, _sites.shown)) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final rows = _newTabRows(model, url: url);
    final choice = await showLinkMenu(
      context,
      url: url,
      newTabs: [for (final row in rows) row.menuRow],
    );
    switch (choice) {
      case null:
        return;
      case LinkMenuNewTabChoice(:final row):
        _openNewTab(model, url: url, row: rows[row]);
      case LinkMenuAction.open:
        unawaited(_links.openLinkAsTapped(model, url: url));
      case LinkMenuAction.copy:
        await Clipboard.setData(ClipboardData(text: url));
      case LinkMenuAction.share:
        unawaited(SharePlus.instance.share(ShareParams(uri: uri)));
    }
  }

  /// A link clicked to open in a new tab (TAB-029): a sibling of the tab on
  /// screen for a link in its domain, else where LIR-032 routes it, the
  /// picker first when several sites can take it and the opener's switch
  /// followed (LIR-034); with nowhere to put it, the link opened as a tap,
  /// which is what the click would have done with no modifier. A click has
  /// no row to pick, so it routes where the menu lists (LIR-020).
  Future<void> _openLinkInNewTab(WebViewModel model,
      {required String url}) async {
    if (_kioskLocked) return;
    if (!identical(model, _sites.shown)) return;
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    if (!_tabs.enabledFor(model)) {
      await _links.openLinkAsTapped(model, url: url);
      return;
    }
    if (_inTabDomain(model, url: url)) {
      _openNewTab(model, url: url, row: const _SameIdentity());
      return;
    }
    final identity = model.runningIdentity;
    switch (_links.tabRouteFor(model,
        source: identity, url: url, hadGesture: true)) {
      case final DispatchShowPicker picker:
        unawaited(_links.showOutboundPicker(model,
            source: identity, action: picker, url: uri, parked: true));
      case DispatchOpenInTab(:final siteId):
        unawaited(_tabs.openLinkInNewTab(model, url: url,
            hostSiteId: _sites.byId(siteId)?.siteId,
            openerSiteId: identity.siteId,
            homeUrl: url));
      case _:
        await _links.openLinkAsTapped(model, url: url);
    }
  }
}

/// One "Open in new tab" row of the link sheet (LIR-020).
sealed class _NewTabRow {
  const _NewTabRow();

  LinkMenuNewTab get menuRow => switch (this) {
        _SameIdentity() =>
          (title: (loc) => loc.tabsOpenInNewTab, enabled: true, note: (_) => null),
        _AsSite(:final site) => (
            title: (loc) => loc.tabsOpenInNewTabAs(site.getDisplayName()),
            enabled: true,
            note: (_) => null,
          ),
        _NoHost(:final host) => (
            title: (loc) => loc.tabsOpenInNewTab,
            enabled: false,
            note: (loc) => loc.tabsLinkOutsideSite(host),
          ),
      };
}

/// A link in the domain of the site the tab on screen runs as.
final class _SameIdentity extends _NewTabRow {
  const _SameIdentity();
}

/// A link [site] may run as a tab of the tree on screen.
final class _AsSite extends _NewTabRow {
  const _AsSite(this.site);
  final WebViewModel site;
}

/// A link of [host], which none of the user's sites may run here.
final class _NoHost extends _NewTabRow {
  const _NoHost(this.host);
  final String host;
}
