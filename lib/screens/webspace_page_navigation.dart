part of 'webspace_page.dart';

/// How the page reaches its sites and their tabs: the Tabs sheet, the site
/// strip and the sidebar, as the navigation surface engine decides.
extension _PageNavigation on _WebSpacePageState {
  Future<void> _showTabsSheet() async {
    if (_kioskLocked || !_tabs.enabledFor(_sites.shown) || _isShowingTabsSheet) {
      return;
    }
    _isShowingTabsSheet = true;
    try {
      await _presentTabsSheet();
    } finally {
      _isShowingTabsSheet = false;
    }
  }

  /// The tabs sheet of the site on screen, or with [scope] the library's tab
  /// tree (WEBSPACE-004): every tree the scope holds, with no site on screen,
  /// so a tab picked there opens its site on that tab.
  Future<void> _presentTabsSheet({WebspaceId? scope}) async {
    final shown = scope == null ? _sites.shown : null;
    final (:sites, :wayBack) = _tabs.sheetListing(scope: scope);
    final at = sites.indexWhere((s) => identical(s.model, shown));
    if (scope == null ? at < 0 : sites.isEmpty) return;
    final loc = AppLocalizations.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => TabsSheet(
        sites: sites,
        currentIndex: at,
        title: scope == null
            ? null
            : _sites.webspaces
                    .where((w) => w.id == scope && !w.isAll)
                    .firstOrNull
                    ?.name ??
                loc.tabsAllSites,
        onOpenTab: (site, {required tabId}) =>
            unawaited(_throughCard(site, to: (
              show: () => _tabs.openTab(site, tabId: tabId),
              shown: () => identical(_sites.shown, site) && site.activeTabId == tabId,
            ))),
        onNewTab: (site) => unawaited(_tabs.newTab(site)),
        onWebSearch: shown == null ? null : () => unawaited(_links.webSearch()),
        onCloseTab: (site, {required tabId}) =>
            _tabs.closeFromSheet(site, tabId: tabId, subtree: false, scope: scope),
        onCloseSubtree: (site, {required tabId}) =>
            _tabs.closeFromSheet(site, tabId: tabId, subtree: true, scope: scope),
        onReopen: (closed) => _tabs.reopenFromSheet(closed, scope: scope),
        onMoveTab: _tabs.moveTab,
        onMoveSite: shown != null && _webspaces.canReorderView ? _moveSiteInTabsSheet : null,
        runAs: (
          hosts: _tabs.runAsHosts,
          run: (site, {required tabId, required host}) async {
            await _tabs.runAs(site, tabId: tabId, host: host);
            return _tabs.sheetListing(scope: scope);
          },
        ),
        moveTo: (
          sites: _tabs.moveDestinations,
          run: (site, {required tabId, required into, required drop}) async {
            await _moveTabToSite(site, tabId: tabId, into: into, drop: drop);
            return _tabs.sheetListing(scope: scope);
          },
        ),
        wayBack: wayBack,
      ),
    );
  }

  /// [tabId] of [site] and its subtree moved to [into] (LIR-025), placed
  /// there as [drop] says, with a toast that switches to it there.
  Future<void> _moveTabToSite(WebViewModel site,
      {required TabId tabId,
      required WebViewModel into,
      required TabDrop drop}) async {
    final moved =
        await _tabs.moveToSite(site, tabId: tabId, into: into, drop: drop);
    if (moved == null || !mounted) return;
    _toast(
      (loc) => loc.tabsMovedToSite(into.getDisplayName()),
      action: (loc) => SnackBarAction(
        label: loc.tabsSwitchAction,
        // Sites may have moved or gone by the time this is tapped.
        onPressed: () => unawaited(_tabs.openTab(into, tabId: moved)),
      ),
    );
  }

  Future<void> _showLibraryTabs(WebspaceId scope) async {
    if (_kioskLocked || _isShowingTabsSheet) return;
    _isShowingTabsSheet = true;
    try {
      await _presentTabsSheet(scope: scope);
    } finally {
      _isShowingTabsSheet = false;
    }
  }

  /// A site heading dropped on another in the Tabs sheet (TAB-016): the same
  /// reorder the drawer grid and the site strip make. Returns the sheet's sites
  /// afresh, since reordering "All" renumbers them.
  Future<List<TabsSheetSite>?> _moveSiteInTabsSheet(SiteId siteId,
      {required SiteId ontoSiteId}) async {
    if (_tabs.busy || !_webspaces.canReorderView) return null;
    final order = _sites.filteredIndices();
    int at(String id) => order.indexWhere((i) =>
        i >= 0 && i < _sites.models.length && _sites.models[i].siteId == id);
    final from = at(siteId);
    final to = at(ontoSiteId);
    if (from < 0 || to < 0 || from == to) return null;
    await _webspaces.reorderSite(from, newListIndex: to);
    return _tabs.sheetSites();
  }

  /// Whether the window is wide enough to dock the sidebar beside the page.
  bool get _wideNavigation => isWideNavigation(MediaQuery.sizeOf(context).width);

  /// Whether a narrow window docks the rail here.
  bool get _narrowRail => railOnNarrow(
        screenEdgeBack: hostIsIOS,
        touchOnly: touchOnlyAndroid(
          android: hostIsAndroid,
          remote: RemoteInput.driven,
          pointer: RendererBinding.instance.mouseTracker.mouseIsConnected,
        ),
      );

  /// Whether a wide window docks the rail here: a pointer can rest on it.
  bool get _wideRail => railOnWide(
        desktop: hostIsDesktop,
        pointer: RendererBinding.instance.mouseTracker.mouseIsConnected,
      );

  /// Whether the rail docks at this window's width.
  bool get _railDocks => _wideNavigation ? _wideRail : _narrowRail;

  /// Which navigation surfaces show, decided once by the engine.
  NavigationSurfaces get _surfaces => navigationSurfaces((
        navigation: currentSiteNavigation,
        fullscreen: _fullscreen.active,
        sidebar: currentSidebarState,
        drawerShown: _sidebar.drawerShown,
        wide: _wideNavigation,
        kioskLocked: _kioskLocked,
        siteOnScreen: _sites.shown != null && _sites.filteredIndices().isNotEmpty,
        legacyWebspace: !_libraryDesign && _selectedWebspace != null,
        revealed: _fullscreen.navigationRevealed,
        narrowRail: _narrowRail,
        wideRail: _wideRail,
        stripHidden: AppPref.siteStripHidden.value,
        adding: _addingSite != null,
      ));

  /// Whether the site strip is on screen, at either edge (KIOSK-002: never
  /// in a locked session).
  bool get _siteStripShown => _surfaces.strip;

  /// Whether the strip's floating button is shown: in full screen set to
  /// Button, until it reveals the strip, which then carries its own dismiss
  /// control.
  bool get _tabBarButtonShown => _surfaces.stripButton;

  /// The strip's close control: in full screen the button's reveal ends,
  /// otherwise the strip stays hidden behind its button (TAB-038).
  void _hideStrip() {
    if (_fullscreen.active) {
      _fullscreen.hideNavigation();
    } else {
      unawaited(AppPref.siteStripHidden.set(true));
    }
  }

  /// The arrow tab let go on the page: the strip in use, hidden behind its
  /// button at [corner] (TAB-038).
  void _stripButtonAt(TabBarCorner corner) {
    final site = _sites.shown;
    if (site != null && site.tabBarButtonCorner != corner) {
      site.tabBarButtonCorner = corner;
      unawaited(_commitSites(const SitesEdited()));
    }
    unawaited(useSiteNavigation(SiteNavigation.strip, hidden: true));
  }

  /// The strip's button let go on the left edge, [fraction] down it: the
  /// sidebar in use, hidden behind its arrow tab there (TAB-038).
  void _sidebarArrowAt(double fraction) {
    unawaited(AppPref.sidebarHandleY.set((fraction.clamp(0.1, 0.9) * 100).round()));
    unawaited(useSiteNavigation(SiteNavigation.sidebar, hidden: true));
  }

  /// The strip's button: the strip back, over the page in full screen.
  void _showStrip() {
    if (_fullscreen.active) {
      _fullscreen.revealNavigation();
    } else {
      unawaited(AppPref.siteStripHidden.set(false));
    }
  }

  /// The edge the site strip is on screen at, or null while it is not.
  SiteStripEdge? get _siteStripEdge =>
      _siteStripShown ? SiteStripEdge.current : null;

  /// The site strip when it is on screen at [at]: the top of the body, or
  /// bottomNavigationBar, where it is hidden while the keyboard is open.
  Widget? _buildSiteStrip({required SiteStripEdge at}) {
    if (_siteStripEdge != at) return null;
    if (at == SiteStripEdge.bottom &&
        MediaQuery.of(context).viewInsets.bottom > 0) {
      return null;
    }
    return SiteStrip(
      edge: at,
      models: _sites.models,
      order: _sites.filteredIndices(),
      current: _sites.current,
      hideable: !_fullscreen.active || _fullscreen.navigationRevealed,
      onHide: _hideStrip,
      onOpen: _openSite,
      onShowTabs: _toggleStripSite,
      open: _openSites,
      onToggleOpen: (id) {
        _openSites = _openSites.toggle(id,
            current: _sites.shown?.siteId, single: _oneSiteOpen);
        _rebuild();
      },
      tabs: _tabChipActions,
      onReorder: _webspaces.canReorderView
          ? (from, {required to}) =>
              unawaited(_webspaces.reorderSite(from, newListIndex: to))
          : null,
      menu: _siteMenu(SiteMenuPlacement.tabStrip),
    );
  }


  /// Whether one site's tabs show at a time: on a phone, and in the
  /// sidebar's squares on any window (TAB-034).
  bool get _oneSiteOpen =>
      !_wideNavigation ||
      (currentSiteNavigation == SiteNavigation.sidebar &&
          currentSidebarStyle == SidebarStyle.squares);

  /// A tap on the chip of the site on screen: its tabs open or close.
  void _toggleStripSite() {
    final shown = _sites.shown;
    if (shown == null || !_tabs.enabledFor(shown)) return;
    _openSites = _openSites.toggle(shown.siteId,
        current: shown.siteId, single: _oneSiteOpen);
    _rebuild();
  }

  /// [_openSites] once [site] has come on screen: its tabs open, and where
  /// one site's show at a time the others close.
  void _stripFollows(WebViewModel? site) {
    if (site == null || site.siteId == _openSitesFor) return;
    _openSitesFor = site.siteId;
    _openSites = _openSites.onSwitch(to: site.siteId, single: _oneSiteOpen);
  }

  /// What a tab chip in the strip or the squares asks: through the tabs
  /// controller, as the Tabs sheet asks it, a close offering its undo.
  TabChipActions get _tabChipActions => (
        open: (site, {required tabId}) => unawaited(_throughCard(site, to: (
              show: () => _tabs.openTab(site, tabId: tabId),
              shown: () =>
                  identical(_sites.shown, site) && site.activeTabId == tabId,
            ))),
        close: (site, {required tabId}) => unawaited(_closeChip(site, tabId: tabId)),
        add: (site) => unawaited(_tabs.newTab(site)),
      );

  Future<void> _closeChip(WebViewModel site, {required TabId tabId}) async {
    final messenger = ScaffoldMessenger.of(context);
    final loc = AppLocalizations.of(context);
    final title = site.tabs.where((t) => t.id == tabId).firstOrNull?.title;
    final (:listing, :kept) =
        await _tabs.closeFromSheet(site, tabId: tabId, subtree: false);
    if (!mounted) return;
    _rebuild();
    if (kept == null) return;
    messenger.toast(
      loc.tabsClosedNamed(title ?? addressOf(site.initUrl, loc: loc)),
      replace: true,
      action: SnackBarAction(
        label: loc.tabsUndoClose,
        onPressed: () => unawaited(
            _tabs.reopenFromSheet(kept).then((_) => _rebuild())),
      ),
    );
  }

  /// Whether the sidebar takes the legacy drawer's place (TAB-036).
  bool get _sidebarChosen =>
      sidebarReplacesDrawer(navigation: currentSiteNavigation);

  /// Rail widths: a phone's rail is narrower.
  double get _railWidth => _wideNavigation ? 60 : 52;

  /// The width of the sidebar over the page: the phone's drawer, or the
  /// full-screen sidebar.
  double get _floatWidth =>
      _wideNavigation ? AppPref.sidebarWidth.value.toDouble() : 290;

  /// Whether the arrow tab reveals the sidebar over the page: in full screen.
  bool get _revealsOverlay => _fullscreen.active;

  /// The app bar's leading button: the Alternative design's way back to the
  /// webspaces. A hidden sidebar comes back by its arrow tab alone.
  Widget? _appBarLeading(AppLocalizations loc) {
    if (_kioskLocked || !_libraryDesign) return null;
    return IconButton(
      icon: const Icon(Icons.apps_rounded),
      tooltip: loc.homeBackToWebspaces,
      onPressed: () => unawaited(_backToWebspaces()),
    );
  }

  /// The page laid out with its sidebar.
  Widget _navigationFrame(Widget main) {
    _stripFollows(_sites.shown);
    final surfaces = _surfaces;
    // The phone's sidebar drawer closing is a drawer closing to the back
    // gesture, as the Scaffold's reports its own.
    final drawer = surfaces.float == SidebarFloat.drawer;
    if (_wasDrawer != drawer) _back.drawerChanged(open: drawer);
    _wasDrawer = drawer;
    return SiteNavigationFrame(
      key: _frame,
      surfaces: surfaces,
      main: main,
      panelWidth: AppPref.sidebarWidth.value.toDouble(),
      floatWidth: _floatWidth,
      railWidth: _railWidth,
      panel: (width, {required place}) => _sidebarPanel(width, place: place),
      rail: _sidebarRail(),
      handleFraction: AppPref.sidebarHandleY.value / 100,
      revealsOverlay: _revealsOverlay,
      expandsOnHover: AppPref.sidebarExpandOnHover.value,
      onArrowTap: () =>
          _revealsOverlay
              ? _fullscreen.revealNavigation()
              : _sidebar.restore(
                  drawer: !_wideNavigation && !_narrowRail,
                  rail: _railDocks,
                ),
      onSettle: (to) => _sidebar.settle(to, wide: _wideNavigation),
      onReveal: (shown) =>
          shown ? _fullscreen.revealNavigation() : _fullscreen.hideNavigation(),
      onDismissFloat: () {
        _sidebarFolded();
        _putFloatAway();
      },
      edgeBack: edgeSwipeGoesBack(
        screenEdgeBack: hostIsIOS,
        dock: surfaces.dock,
      )
          ? EdgeBack(
              canGoBack: () async => await getController()?.canGoBack() ?? false,
              goBack: () => unawaited(getController()?.goBack()),
            )
          : null,
      onHandleMoved: (fraction) =>
          unawaited(AppPref.sidebarHandleY.set((fraction * 100).round())),
      onLiftedOff: (at) => _stripButtonAt(
        tabBarCornerNearest(at.x, y: at.y),
      ),
      onResize: (width) => unawaited(AppPref.sidebarWidth.set(width.round())),
    );
  }

  /// A sidebar over the page goes: the full-screen one is put away, the
  /// phone's drawer leaves the rail.
  void _putFloatAway() {
    if (_revealsOverlay) {
      _fullscreen.hideNavigation();
    } else {
      _sidebar.closeDrawer();
    }
  }

  List<WebViewModel> get _webspaceSites =>
      [for (final i in _sites.filteredIndices()) _sites.models[i]];

  /// The open sidebar: the squares or the tab tree, under its title row.
  Widget _sidebarPanel(double width, {required SidebarPlace place}) {
    final floating = place.floating;
    final loc = AppLocalizations.of(context);
    final shown = _sites.shown;
    final actions = _tabChipActions;
    void picked() {
      if (floating) _putFloatAway();
    }
    final Widget body = switch (currentSidebarStyle) {
      SidebarStyle.squares => SidebarSquares(
          sites: _webspaceSites,
          current: shown,
          open: _openSites,
          onSquare: (site) {
            if (identical(site, shown)) return _toggleStripSite();
            unawaited(_openSite(site));
            picked();
          },
          onToggleOpen: (site) {
            _openSites = _openSites.toggle(site.siteId,
                current: shown?.siteId, single: _oneSiteOpen);
            _rebuild();
          },
          actions: (
            open: (site, {required tabId}) {
              actions.open(site, tabId: tabId);
              picked();
            },
            close: actions.close,
            add: actions.add,
          ),
          onMenu: _showSiteContextMenu,
          move: _kioskLocked ? null : (
            sites: _tabs.moveDestinations,
            run: (site, {required tabId, required into}) => unawaited(
                _moveTabToSite(site,
                        tabId: tabId, into: into, drop: const TabDrop.toEnd())
                    .then((_) => _rebuild())),
          ),
        ),
      SidebarStyle.tree => _sidebarTree(floating: floating, picked: picked),
    };
    // The legacy drawer's header and Add Site, in either design (TAB-036).
    final top = _topOf(sidebar: true);
    return SiteSidebar(
      width: width,
      top: top,
      header: SiteDrawerHeader(
        top: top,
        accentColor: _shell.theme.accentColor,
        webspace: _selectedWebspace,
        onBackToWebspaces: () => unawaited(_toLibrary()),
        picking: _pickingWebspace,
        onPick: _toggleWebspacePicker,
      ),
      body: PickerSwitch(
        move: _pickerMove,
        picker: _webspacePicker(top: top),
        sites: body,
      ),
      view: (
        style: currentSidebarStyle,
        onChanged: (style) => unawaited(AppPref.sidebarStyle.set(style.name)),
      ),
      footer: _pickingWebspace
          ? null
          : AddSiteButton(
              onAddSite: () => _addSite(into: _sites.selectedWebspaceId),
            ),
      onCollapse: !sidebarPutAwayButton(place: place, narrowRail: _narrowRail)
          ? null
          : floating
          ? () {
              _sidebarFolded();
              _putFloatAway();
            }
          : _sidebar.collapse,
      collapseTooltip: floating ? loc.sidebarPutAway : loc.sidebarCollapse,
      onResize: floating ? null : (dx) => _frame.currentState?.resizeBy(dx),
      onResizeEnd: floating ? null : () => _frame.currentState?.resizeEnd(),
    );
  }

  Widget _sidebarTree({required bool floating, required VoidCallback picked}) {
    final (:sites, :wayBack) = _tabs.sidebarListing();
    final at = sites.indexWhere((s) => identical(s.model, _sites.shown));
    Future<TabsSheetClosed> close(WebViewModel site,
        {required TabId tabId, required bool subtree}) async {
      final (:listing, :kept) =
          await _tabs.closeFromSheet(site, tabId: tabId, subtree: subtree);
      _rebuild();
      return (listing: _tabs.sidebarListing(), kept: kept);
    }
    return TabsSheet(
      host: floating && !_wideNavigation
          ? TabsSheetHost.drawer
          : TabsSheetHost.sidebar,
      sites: sites,
      currentIndex: at,
      title: at < 0 ? (_selectedWebspace?.name ?? '') : null,
      onOpenTab: (site, {required tabId}) {
        _tabChipActions.open(site, tabId: tabId);
        picked();
      },
      onNewTab: (site) => unawaited(_tabs.newTab(site)),
      onCloseTab: (site, {required tabId}) =>
          close(site, tabId: tabId, subtree: false),
      onCloseSubtree: (site, {required tabId}) =>
          close(site, tabId: tabId, subtree: true),
      onReopen: (closed) async {
        await _tabs.reopenFromSheet(closed);
        _rebuild();
        return _tabs.sidebarListing();
      },
      onMoveTab: _tabs.moveTab,
      onMoveSite: _webspaces.canReorderView ? _moveSiteInTabsSheet : null,
      runAs: _kioskLocked ? null : (
        hosts: _tabs.runAsHosts,
        run: (site, {required tabId, required host}) async {
          await _tabs.runAs(site, tabId: tabId, host: host);
          _rebuild();
          return _tabs.sidebarListing();
        },
      ),
      moveTo: _kioskLocked ? null : (
        sites: _tabs.moveDestinations,
        run: (site, {required tabId, required into, required drop}) async {
          await _moveTabToSite(site, tabId: tabId, into: into, drop: drop);
          _rebuild();
          return _tabs.sidebarListing();
        },
      ),
      onSiteMenu: _showSiteContextMenu,
      wayBack: wayBack,
    );
  }

  Widget _sidebarRail() => SidebarRail(
        sites: _webspaceSites,
        current: _sites.shown,
        width: _railWidth,
        onOpen: (site) => unawaited(_openSite(site)),
        onOpenTab: (site, {required tabId}) =>
            _tabChipActions.open(site, tabId: tabId),
        onExpand: () => _sidebar.expand(wide: _wideNavigation),
        onHide: _sidebar.hide,
      );

  /// The selected webspace, or null while none is selected.
  Webspace? get _selectedWebspace => _sites.webspaces
      .where((ws) => ws.id == _sites.selectedWebspaceId)
      .firstOrNull;

  /// The top of the sidebar ([sidebar]) or the drawer on this device.
  SidebarTop _topOf({required bool sidebar}) => SidebarTop.of(
        desktop: hostIsDesktop,
        sidebar: sidebar,
        landscape:
            MediaQuery.orientationOf(context) == Orientation.landscape,
        oneRowSwitch: ExperimentalFeaturesService.instance
            .isEnabled(ExperimentalFeature.sidebarOneRow),
      );

  /// The header's selector opens the webspaces, and closes them again.
  void _toggleWebspacePicker() {
    _pickingWebspace = !_pickingWebspace;
    _pickerMove = PickerMove.drop;
    _rebuild();
  }

  /// The webspaces the header's selector lists (WEBSPACE-021), while it has
  /// them open: a pick switches the list and goes back to its sites.
  Widget? _webspacePicker({required SidebarTop top}) {
    if (!_pickingWebspace) return null;
    void back({required PickerMove by}) {
      _pickingWebspace = false;
      _pickerMove = by;
      _rebuild();
    }

    return WebspacePicker(
      top: top,
      look: _libraryDesign ? PickerLook.library : PickerLook.legacy,
      webspaces: _sites.webspaces,
      current: _selectedWebspace,
      sitesOf: (ws) => [
        for (final i in WebspaceSelectionEngine.filteredSiteIndices(
          selectedWebspaceId: ws.id,
          webspaces: _sites.webspaces,
          siteCount: _sites.models.length,
        ))
          _sites.models[i],
      ],
      onChoose: (ws) {
        back(by: PickerMove.drop);
        unawaited(_webspaces.pick(ws));
      },
      onBack: () => back(by: PickerMove.slide),
    );
  }

  /// Back to the webspaces: from the drawer, the grid button or a held card.
  Future<void> _toLibrary() async {
    _sidebar.closeDrawer();
    await _activation.activate(null);
    if (!mounted) return;
    _rebuild();
    await _shell.saveSelectedWebspaceId();
    await _shell.saveCurrentIndex();
    if (mounted) _scaffoldKey.currentState?.closeDrawer();
  }

  void _toastFor(
    WebViewModel site, {
    required Localized Function(AppLocalizations) message,
  }) {
    _toast(message);
    _toastBoundary.spare(site);
  }
}
