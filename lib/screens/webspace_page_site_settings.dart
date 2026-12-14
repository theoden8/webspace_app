part of 'webspace_page.dart';

/// The page's way into a site's settings screen, and what a proxy change
/// made there sets going before the webview is built again.
extension _PageSiteSettings on _WebSpacePageState {
  /// Push the per-site settings screen for the site at [index].
  ///
  /// Three call sites want it: the two overflow menus, and the
  /// blocked-navigation interstitial, which has to reach the proxy row of
  /// the site it is covering (LEAK-010).
  Future<void> _openSiteSettings(WebViewModel model) async {
    if (!_sites.models.holdsObject(model)) return;
    await _siteSettingsGuard.run(() async {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => SettingsScreen(
            webViewModel: model,
            appTheme: _shell.theme.themeMode.webViewTheme,
            otherSites: _sites.models
                .where((m) => m.siteId != model.siteId)
                .toList(growable: false),
            routingTargets: _links
                .outboundCandidates(model)
                .where((m) => m.siteId != model.siteId)
                .toList(growable: false),
            isolation: _sites.isolation,
            notificationsBlockedBySite: _background.notificationsBlockedBy(
              model,
            ),
            globalUserScripts: _shell.globalUserScripts,
            onGlobalUserScriptsChanged: (scripts) {
              _shell.globalUserScripts = scripts;
              unawaited(_shell.saveGlobalUserScripts());
              _resets.resetAll();
            },
            onScriptsChanged: _resets.resetShown,
            onClearCookies: () => _clearSiteData(model),
            onExportSite: () => _backup.export(onlySite: model.siteId),
            onSettingsSaved: _resets.settingsSaved,
            letGo: () => LetGoTable.letGo(_sites, site: model),
            onProxyChanging: () => _beforeProxyChange(model),
          ),
        ),
      );
      if (!mounted) return;
      await _commitSites(const SiteSettingsClosed());
    });
  }

  /// A site's proxy changed in its settings: its extensions leave the old
  /// route (WEBEXT-021), and it reaches the relay's routes, or starts the
  /// router, before the webview is built again (PROXY-013), and under one
  /// rule the loaded sites it now contends with go first (PROXY-008).
  Future<void> _beforeProxyChange(WebViewModel model) async {
    await _network.siteProxyChanging(model);
    final slot = _sites.models.indexOfObject(model);
    if (slot < 0 || !mounted || model.controller == null) return;
    await _activation.settle(
      _activation.residencyPlan(SlotIdentityChanged(slot)),
    );
  }

  /// [_openSiteSettings] for the site [siteId] names, for call sites that
  /// carry the id rather than the site (the nested webview screen).
  Future<void> _openSiteSettingsById(SiteId? siteId) async {
    if (siteId == null) return;
    if (_sites.byId(siteId) case final model?) await _openSiteSettings(model);
  }
}
