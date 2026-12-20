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
            applyProxy: (proxy) => _applySiteProxy(model, proxy: proxy),
          ),
        ),
      );
      if (!mounted) return;
      await _commitSites(const SiteSettingsClosed());
    });
  }

  /// [proxy] becomes [model]'s route: every change of a site's proxy, from
  /// its settings or from the site info sheet's switch (PROXY-035), takes
  /// these steps in this order.
  Future<void> _applySiteProxy(
    WebViewModel model, {
    required UserProxySettings proxy,
  }) async {
    model.proxySettings = proxy;
    LogTag.proxy.info(
        'Saving per-site proxy for siteId=${model.siteId}: '
        '${proxy.describeForLogs()}', sensitive: true);
    await _beforeProxyChange(model);
    await model.updateProxySettings(
      proxy,
      letGo: () => LetGoTable.letGo(_sites, site: model),
    );
  }

  /// The site info sheet's switch (PROXY-035): [choice] picked for [model]'s
  /// route, applied as a settings save applies it, then the webview built
  /// again at the page it was showing.
  Future<void> _switchSiteProxy(
    WebViewModel model, {
    required ProxyChoice choice,
  }) async {
    if (!_sites.models.holdsObject(model)) return;
    await _siteSettingsGuard.run(() async {
      final stored = model.networkChoices;
      final picked = stored.picking(choice, library: ProxyLibrary.data);
      if (picked == stored) return;
      await _applySiteProxy(model, proxy: picked.over(model.proxySettings));
      if (!mounted) return;
      final currentUrl = model.currentUrl;
      LetGoTable.letGo(_sites, site: model);
      model.currentUrl = currentUrl;
      await _resets.settingsSaved();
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
