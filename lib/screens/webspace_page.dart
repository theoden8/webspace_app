import 'dart:async';
import 'package:webspace/services/activation_step.dart' show FlowKind;
import 'package:webspace/services/remote_input.dart';
import 'package:webspace/services/site_tab.dart';
import 'package:webspace/services/tab_lifecycle_engine.dart';
import 'package:webspace/services/connectivity_service.dart';
import 'package:webspace/services/container_native.dart';
import 'package:webspace/services/experimental_features_service.dart';
import 'package:webspace/services/media_grant_engine.dart' show OriginMemory;
import 'package:webspace/settings/site_ids.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:webspace/l10n/gen/localizations.dart';

import 'package:webspace/controllers/frame_table.dart';
import 'package:webspace/controllers/let_go_table.dart';
import 'package:webspace/controllers/app_lifecycle_controller.dart';
import 'package:webspace/controllers/archive_controller.dart';
import 'package:webspace/controllers/onion_location_controller.dart';
import 'package:webspace/controllers/back_gesture_controller.dart';
import 'package:webspace/controllers/background_sites_controller.dart';
import 'package:webspace/controllers/startup_controller.dart';
import 'package:webspace/controllers/nested_open_binding.dart';
import 'package:webspace/controllers/page_keyboard.dart';
import 'package:webspace/controllers/page_orphan_sweep.dart';
import 'package:webspace/controllers/site_deletion.dart';
import 'package:webspace/controllers/site_import.dart';
import 'package:webspace/controllers/site_set_commit.dart';
import 'package:webspace/controllers/backup_controller.dart';
import 'package:webspace/widgets/backup_prompts.dart';
import 'package:webspace/controllers/fullscreen_controller.dart';
import 'package:webspace/controllers/home_widget_publisher.dart';
import 'package:webspace/controllers/keyboard_shortcut_controller.dart';
import 'package:webspace/services/keyboard_shortcuts.dart' show LeavePage;
import 'package:webspace/controllers/link_controller.dart';
import 'package:webspace/controllers/site_network_controller.dart';
import 'package:webspace/controllers/shortcut_controller.dart';
import 'package:webspace/controllers/site_reset_controller.dart';
import 'package:webspace/controllers/site_runtime.dart';
import 'package:webspace/controllers/site_route.dart';
import 'package:webspace/controllers/shell_store.dart';
import 'package:webspace/controllers/activation_host.dart';
import 'package:webspace/controllers/site_activation_controller.dart';
import 'package:webspace/controllers/site_editing_controller.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/controllers/tabs_controller.dart';
import 'package:webspace/controllers/webspaces_controller.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_hooks.dart';
import 'package:webspace/web_view_model_search.dart';
import 'package:webspace/web_view_model_theme.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/widgets/site_address.dart';
import 'package:webspace/widgets/onion_prompts.dart';
import 'package:webspace/widgets/toast.dart';
import 'package:webspace/widgets/toast_page_boundary.dart';
import 'package:webspace/widgets/page_layer.dart';
import 'package:webspace/widgets/webspace_name.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/webview_host_hooks.dart';
import 'package:webspace/screens/settings.dart';
import 'package:webspace/screens/app_settings.dart';
import 'package:webspace/screens/block_stats.dart';
import 'package:webspace/screens/inappbrowser.dart';
import 'package:webspace/screens/webspaces_list.dart';
import 'package:webspace/screens/add_site.dart' show AddSiteLine;
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/screens/webspace_library.dart';
import 'package:webspace/services/tab_bar_corner.dart';
import 'package:webspace/widgets/tab_bar_corner_button.dart';
import 'package:webspace/widgets/find_toolbar.dart';
import 'package:webspace/widgets/tabs_sheet.dart';
import 'package:webspace/services/web_extension_attach_engine.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_search_engine.dart';
import 'package:webspace/widgets/site_drawer.dart';
import 'package:webspace/widgets/webspace_picker.dart';
import 'package:webspace/widgets/site_editing_prompts.dart';
import 'package:webspace/widgets/site_info_sheet.dart';
import 'package:webspace/widgets/site_list_menu.dart';
import 'package:webspace/widgets/site_menu.dart';
import 'package:webspace/widgets/site_strip.dart';
import 'package:webspace/widgets/url_bar.dart';
import 'package:webspace/settings/demo_mode.dart';
import 'package:webspace/services/isolation.dart';
import 'package:webspace/services/launch_context.dart';
import 'package:webspace/services/cookie_isolation.dart';
import 'package:webspace/services/runtime_vars.dart';
import 'package:webspace/services/surface_diag_native.dart';
import 'package:webspace/services/surface_route_observer.dart';
import 'package:webspace/services/cookie_secure_storage.dart';
import 'package:webspace/services/proxy_password_secure_storage.dart';
import 'package:webspace/services/archive.dart' show Archive, ArchiveHandle;
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/services/site_retention_priority.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/controllers/site_list_store.dart';
import 'package:webspace/services/nav_capture.dart';
import 'package:webspace/services/site_unload_engine.dart';
import 'package:webspace/services/webview_state_secure_storage.dart';
import 'package:webspace/services/webview_state_storage.dart';
import 'package:webspace/services/content_blocker_service.dart';
import 'package:webspace/services/screen_capture_guard.dart';
import 'package:webspace/services/link_intent_dispatch_engine.dart';
import 'package:webspace/screens/link_handling_settings.dart';
import 'package:webspace/services/app_lifecycle_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/screens/dev_tools.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/site_navigation.dart';
import 'package:webspace/widgets/tab_chips.dart';
import 'package:webspace/widgets/sidebar_squares.dart';
import 'package:webspace/widgets/sidebar_rail.dart';
import 'package:webspace/widgets/picker_switch.dart';
import 'package:webspace/widgets/sidebar_top.dart';
import 'package:webspace/widgets/site_sidebar.dart';
import 'package:webspace/widgets/site_navigation_frame.dart';
import 'package:webspace/controllers/sidebar_controller.dart';
import 'package:webspace/services/open_sites.dart';
import 'package:webspace/services/navigation_surface_engine.dart';
import 'package:webspace/settings/external_tor.dart';
import 'package:webspace/settings/site_strip_edge.dart';
import 'package:webspace/services/tor_service.dart';
import 'package:share_plus/share_plus.dart';
import 'package:webspace/widgets/download_button.dart';
import 'package:webspace/widgets/external_url_prompt.dart';
import 'package:webspace/widgets/site_webview_stack.dart';
import 'package:webspace/widgets/tab_count_pill.dart';
import 'package:webspace/widgets/fullscreen_overlays.dart';
import 'package:webspace/widgets/link_menu_sheet.dart';
import 'package:webspace/widgets/archive_prompts.dart';
import 'package:webspace/widgets/entry_cover.dart';
import 'package:webspace/widgets/launch_zoom.dart';
import 'package:webspace/widgets/link_prompts.dart';
import 'package:webspace/widgets/page_load_bar.dart';
import 'package:webspace/widgets/protection_shield_button.dart';
import 'package:webspace/widgets/shortcut_prompts.dart';
import 'package:webspace/services/surface_nudge_scope.dart';
import 'package:webspace/widgets/webspace_prompts.dart';
import 'package:webspace/widgets/webview_prompts.dart';
import 'package:webspace/theme/accent_theme.dart' show inkOn;
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/services/cookie_commits.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/services/step_table.dart';
import 'package:webspace/services/webspace_selection_engine.dart';

part 'webspace_page_residency.dart';
part 'webspace_page_seams.dart';
part 'webspace_page_links.dart';
part 'webspace_page_navigation.dart';

class WebSpacePage extends StatefulWidget {
  final Function(AppThemeSettings) onThemeSettingsChanged;
  final ProcessLaunch launch;

  WebSpacePage({required this.onThemeSettingsChanged, required this.launch});

  @override
  _WebSpacePageState createState() => _WebSpacePageState();
}

class _WebSpacePageState extends State<WebSpacePage>
    with WidgetsBindingObserver, RouteAware {
  final _libraryKey = GlobalKey<WebspaceLibraryState>();
  final _launchZoom = GlobalKey<LaunchZoomState>();
  late final _entry = EntryCover(card: () => _libraryDesign ? _launchZoom.currentState : null, shown: () => _sites.shown, until: _startup.launched());
  final _siteArea = GlobalKey();
  final _urlBar = GlobalKey<UrlBarState>();
  bool get _libraryDesign => !AppPref.legacyDesign.value;
  final SiteRuntime _sites = SiteRuntime();
  late final ShortcutController _shortcuts = ShortcutController(_sites,
      host: _PageHost(this), prompts: DialogShortcutPrompts(context));
  late final SurfaceRepaintController _surface = SurfaceRepaintController(
    _PageHost(this),
    repaints: hostIsAndroid,
    traceSuffix: '',
  );
  late final BackGestureController _back =
      BackGestureController(host: _PageHost(this), surface: _surface);
  late final FullscreenController _fullscreen =
      FullscreenController(host: _PageHost(this), surface: _surface);
  late final KeyboardShortcutController _keys = KeyboardShortcutController(
      _sites, host: _PageHost(this), tabs: _tabs, resets: _resets, back: _back);
  late final SiteActivationController _activation = SiteActivationController(
    _sites,
    host: _PageHost(this),
    residency: _ResidencyHost(this),
    navStates: _stateStorage,
    surface: _surface,
  );
  late final BackgroundSitesController _background = BackgroundSitesController(
    _sites,
    host: _PageHost(this),
    cookies: _cookieCommits,
  );
  late final AppLifecycleController _lifecycle = AppLifecycleController(
    _sites,
    host: _PageHost(this),
    surface: _surface,
    shortcuts: _shortcuts,
    background: _background,
    cookies: _cookieCommits,
  );
  late final SiteNetworkController _network = SiteNetworkController(
    _sites,
    host: _PageHost(this),
    residency: _ResidencyHost(this),
    activation: _activation,
  );
  late final TabsController _tabs = TabsController(
    _sites,
    host: _PageHost(this),
    navStates: _stateStorage,
    residency: _ResidencyHost(this),
  );
  late final LinkController _links = LinkController(
    _sites,
    host: _PageHost(this),
    prompts: DialogLinkPrompts(context),
    tabs: _tabs,
  );
  late final WebspacesController _webspaces = WebspacesController(
    _sites,
    host: _PageHost(this),
    prompts: DialogWebspacePrompts(context),
    shell: _shell,
    activation: _activation,
  );
  late final SiteEditingController _editing = SiteEditingController(
    _sites,
    host: _PageHost(this),
    prompts: DialogSiteEditingPrompts(context),
    shell: _shell,
    shortcuts: _shortcuts,
    deletion: _deletion,
  );
  late final SiteDeletion _deletion = SiteDeletion(_sites, host: _PageHost(this));
  late final OnionLocationController _onions = OnionLocationController(_sites,
      host: _PageHost(this), prompts: DialogOnionPrompts(context),
      settingsSaved: _resets.settingsSaved);
  late final SiteImport _imports = SiteImport(_sites, host: _PageHost(this));
  late final SiteSetCommit _commit = SiteSetCommit(_sites, host: _PageHost(this));
  late final PageOrphanSweep _sweep = PageOrphanSweep(
    _sites,
    cookieStore: _cookieSecureStorage,
    proxyPasswords: _proxyPasswordStorage,
    navStates: _stateStorage,
  );
  late final StartupController _startup = StartupController(
    _sites,
    launch: widget.launch,
    host: _PageHost(this),
    shell: _shell,
    siteStore: _siteStore,
    shortcuts: _shortcuts,
    activation: _activation,
    background: _background,
    sweep: _sweep,
  );
  late final SiteResetController _resets = SiteResetController(
    _sites,
    host: _PageHost(this),
    tabs: _tabs,
    activation: _activation,
  );
  late final BackupController _backup = BackupController(
    _sites,
    host: _PageHost(this),
    prompts: DialogBackupPrompts(context),
    shell: _shell,
    archives: _archives,
    background: _background,
    imports: _imports,
  );
  late final ArchiveController _archives = ArchiveController(
    _sites,
    host: _PageHost(this),
    prompts: DialogArchivePrompts(context),
    cookieStore: _cookieSecureStorage,
    proxyPasswords: _proxyPasswordStorage,
    navStates: _stateStorage,
    archive: Archive(),
  );
  late final ShellStore _shell = ShellStore(_sites);
  late final HomeWidgetPublisher _homeWidgets =
      HomeWidgetPublisher(sites: _sites, theme: () => _shell.theme);
  final CookieManager _cookieManager = CookieManager();
  late final CookieCommits _cookieCommits = CookieCommits(
    flush: _cookieManager.flush,
  );
  final CookieSecureStorage _cookieSecureStorage = CookieSecureStorage();
  late final SiteListStore _siteStore = SiteListStore(
    cookies: _cookieSecureStorage,
    proxyPasswords: _proxyPasswordStorage,
  );
  final ProxyPasswordSecureStorage _proxyPasswordStorage =
      ProxyPasswordSecureStorage();
  late final CookieIsolationEngine _cookieIsolation = CookieIsolationEngine(
    cookieManager: _cookieManager,
    storage: _cookieSecureStorage,
  );

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();

  /// The add-site line open in the input bar's slot, and the webspace the
  /// site it adds joins.
  ({WebspaceId? into})? _addingSite;

  final _siteSettingsGuard = ReentryGuard();
  /// iOS reports one long press from two recognizers; one sheet answers it.
  final _linkMenuGuard = ReentryGuard();
  bool _isFindVisible = false;
  /// When true, a full-screen opaque mask covers every webview so the
  /// OS task-switcher / recents snapshot doesn't capture archive-tier
  /// content (ARCH-009). Set on `inactive`/`paused` when at least one
  /// archive is open; cleared on `resumed`. Apps without an open
  /// archive get the normal screenshot.
  bool _maskBackground = false;

  // AES-encrypted on-disk storage for per-site `controller.saveState()`
  // bytes. A 256-bit AES key in `FlutterSecureStorage`, per-site files under
  // `<data>/webview_state/<siteId>.enc`. Bytes survive webspace
  // switches, LRU evictions, memory-pressure disposals, AND cold
  // starts (cleared on app-version upgrade alongside the key).
  //
  // Sites in [SiteLifecycleState.savedForRestore] have an entry here
  // per tab; re-activation reads the active tab's and queues it on the
  // model's `tabBinding`, tagged with that tab, so onControllerCreated can
  // apply it to the freshly-built controller.
  final WebViewStateStorage _stateStorage =
      debugWebViewStateStorageOverride ?? SecureWebViewStateStorage();

  // Trailing-edge debounce for navigation-driven state captures
  // (PAUSE-009): one saveState() IPC per navigation burst, fired after
  // the burst settles, so the on-disk back/forward stack stays fresh
  // for kill paths that never deliver `paused` (app-switcher
  // swipe-kill) and for background sites navigating while another site
  // is current.
  final ScreenCaptureGuard _screenCaptureGuard = ScreenCaptureGuard();
  late final PageKeyboard _keyboard =
      PageKeyboard(pageOf: (site) => _sites.byId(site)?.controller);

  // KIOSK-002: set when the current session entered via a home-shortcut tap
  // targeting a kiosk-mode site. While true the app shell hides all navigation
  // and configuration affordances (drawer, site strip, app-bar actions, context
  // menus). Re-derived on every shortcut launch from the target's kioskMode, so
  // a normal launch (no shortcut) or a shortcut to a non-kiosk site clears it.
  bool _kioskLocked = false;
  final _toastBoundary = ToastPageBoundary();

  @override
  void initState() {
    super.initState();
    debugWebViewModels = _sites.models;
    WebViewModel.siteLookup = _sites.byId;
    WidgetsBinding.instance.addObserver(this);
    _shell.onSaved = _homeWidgets.changed;
    AppPref.anyChange.addListener(_onAppPrefChanged);
    debugStartupRestore = _startup.restore();
    _shortcuts.start();
    _lifecycle.start();
    _network.start();
    _fullscreen.start();
    _sidebar.addListener(_onSidebarChanged);
    // A pointer connected or gone moves an Android window's rail (TAB-033).
    RendererBinding.instance.mouseTracker.addListener(_onSidebarChanged);
    _keys.start();
    WebExtensionLibrary.instance.answerTabRequests(_openExtensionTab);
  }

  void _rebuild() {
    if (!mounted) return;
    final site = _sites.shown;
    _toastBoundary.follow(site: site, tab: site?.activeTabId,
        scope: _sites.selectedWebspaceId,
        tabs: site?.tabs.map((tab) => tab.id) ?? const <TabId>[],
        messenger: ScaffoldMessenger.maybeOf(context));
    setState(() {});
  }

  void _onAppPrefChanged() => _rebuild();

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
            routingTargets: _links.outboundCandidates(model)
                .where((m) => m.siteId != model.siteId)
                .toList(growable: false),
            isolation: _sites.isolation,
            notificationsBlockedBySite: _background.notificationsBlockedBy(model),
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

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) surfaceRouteObserver.subscribe(this, route);
    if (route != null) _keyboard.watch(route, scope: FocusScope.of(context));
  }

  /// An opaque route pushed over this page has popped and the webview is
  /// visible again. While it was covered the platform view was not composited,
  /// so Android detached its SurfaceView and re-attaches it here — blank, and
  /// through none of the other chokepoints: the site did not change
  /// (`activate`), the controller was not recreated
  /// (`onControllerReady`), nothing navigated, and the app never left the
  /// foreground. See PAUSE-024 / BUG-001.
  @override
  void didPopNext() {
    _surface.nudge('route-return');
  }

  @override
  void dispose() {
    _homeWidgets.dispose();
    _startup.dispose();
    _entry.dispose();
    _lifecycle.dispose();
    _background.dispose();
    _surface.dispose();
    _activation.dispose();
    _network.dispose();
    _shortcuts.dispose();
    AppPref.anyChange.removeListener(_onAppPrefChanged);
    _fullscreen.dispose();
    RendererBinding.instance.mouseTracker.removeListener(_onSidebarChanged);
    _sidebar
      ..removeListener(_onSidebarChanged)
      ..dispose();
    _keys.dispose();
    WebExtensionLibrary.instance.answerTabRequests(null);
    surfaceRouteObserver.unsubscribe(this);
    _keyboard.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    // A warm-start SurfaceView re-attach lands here, typically after the
    // resume's one-shot nudge drained (PAUSE-020 / BUG-001).
    _surface.metricsChanged();
  }

  @override
  void didChangeTextScaleFactor() => _lifecycle.textScaleChanged();

  @override
  void didChangePlatformBrightness() => _lifecycle.platformBrightnessChanged();

  @override
  void didHaveMemoryPressure() {
    final state = WidgetsBinding.instance.lifecycleState;
    if (!AppLifecycleEngine.memoryPressureTrims(state)) {
      LogTag.lifecycle.debug(
          'memory pressure while ${state?.name ?? 'unreported'}: '
          'leaving the screen, nothing trimmed (PAUSE-034)');
      return;
    }
    // Trim one loaded site per event so the system controls the curve: if
    // pressure persists the callback fires again and we evict the next
    // victim. The active site is hard-protected; sites in the active
    // webspace are soft-keep (evicted only after every other candidate).
    unawaited(_activation.memoryPressure());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A popup or an app-switcher peek also masks for a moment: a flash,
    // not data, for the snapshot guarantee.
    final masked = AppLifecycleEngine.snapshotMasked(
      state,
      masked: _maskBackground,
      archivesOpen: _archives.anyOpen,
    );
    if (masked != _maskBackground) setState(() => _maskBackground = masked);
    _lifecycle.changed(state);
  }

  /// User asked for a repaint from the menu (PAUSE-028).
  ///
  /// Every other repaint trigger is a code path the app recognised as a
  /// surface (re)attach; BUG-001 recurs precisely when a path nobody
  /// enumerated reaches a blank surface, and the user is the only one who can
  /// see that it happened. Probe first so a dead renderer is rebuilt rather
  /// than nudged (the two blank classes look alike), then try the next
  /// mechanism. Android-only.
  void _repaintCurrentSurface() {
    final shown = _sites.shown;
    if (shown != null) {
      unawaited(_lifecycle.probeRenderer(shown, trigger: 'manual'));
    }
    final mechanism = _surface.nextManual();
    switch (mechanism) {
      case ManualRepaint.inset1 || ManualRepaint.inset16:
        _surface.nudge('manual');
      case ManualRepaint.unpaint:
        unawaited(_surface.holdUnpainted());
      case ManualRepaint.nativeInvalidate || ManualRepaint.nativeVisibility:
        unawaited(SurfaceDiagNative.nativeRepaint(
                mechanism.label.substring('native-'.length))
            .then((views) => LogTag.surfaceDiag.debug(
                'manual ${mechanism.label} reached ${views ?? 0} view(s)')));
      case ManualRepaint.recreate:
        _resets.resetShown();
    }
  }

  /// An extension's request for a tab at a web page (WEBEXT-008): a page
  /// of the site on screen opens as a nested screen of it, as a link of the
  /// site's would; anything else is refused.
  Future<bool> _openExtensionTab(ExtensionTabRequest request) async {
    final site = _sites.shown;
    final url = request.url.toString();
    final refusal = refuseTab(
      request,
      live: site?.liveExtensions,
      claimsPage: site?.matchesSiteClaim(url) ?? false,
    );
    if (site == null || refusal != null) {
      LogTag.webExtension.info(
          '${request.extension} asked for a tab, refused: ${refusal?.name}');
      return false;
    }
    await _executeOpenNested(
      DispatchOpenNested(siteId: site.siteId, url: url, sourceIsParent: true),
      source: site,
    );
    return true;
  }

  /// LIR-011: open as a nested webview using the chosen site's settings.
  /// LIR-015: a routed outbound link opens the same way over [source], the
  /// site it came from. The ordering is the activation table's
  /// ([SiteActivationController.openNested]).
  Future<void> _executeOpenNested(
    DispatchOpenNested a, {
    WebViewModel? source,
  }) async {
    final index =
        _sites.models.indexWhere((m) => m.siteId == a.siteId);
    if (index < 0) return;
    await _activation.openNested(
      _sites.models[index],
      opening: (
        screen: NestedOpenBinding(
          host: _PageHost(this),
          webspaces: _webspaces,
          fromTab: a.sourceIsParent && source != null,
        ),
        url: a.url,
        source: a.sourceIsParent ? source : null,
      ),
    );
  }

  /// The one place a nested screen opens for an existing site from this
  /// widget. Resolves the posture the way `WebViewModel.getWebView`'s own
  /// launches do, so a share, deep link or URL-bar submission carries the same
  /// per-site posture as a tapped link (NESTED-010).
  ///
  /// [opensFromTab] is false for a screen a share opened, which came from no
  /// tab and so has none to hand a link to (LIR-032).
  Future<void> _launchNestedForModel(
    WebViewModel model, {
    required String url,
    bool opensFromTab = true,
  }) =>
      launchUrl(
        url,
        posture: model.sitePosture(
          globalUserScripts: _shell.globalUserScripts,
          isolation: _sites.isolation,
        ),
        opensFromTab: opensFromTab,
        homeTitle: model.name,
      );

  /// The one way the set of sites changes ([SiteSetCommit]).
  Future<void> _commitSites(FunnelChange change) => _commit.commit(change);

  Future<void> _persistSites() async {
    if (isDemoMode) return;
    await _siteStore.save(_sites.models);
    _shortcuts.syncSites();
    _homeWidgets.changed();
    // Compile the per-site filter-list mask into the engine. Fire-and-forget:
    // it no-ops unless the mask actually moved, and a save must not wait on
    // an engine reparse.
    unawaited(ContentBlockerService.instance.setListMasks(_filterListMasks()));
  }

  /// Which sites switched each filter list off, by list id, keyed by the
  /// site's registrable host — the identity adblock-rust's `$domain=` scoping
  /// matches against. Archive-tier sites are excluded (ARCH-006): their mask
  /// would rewrite the shared engine cache blob, which must not vary with
  /// whether an archive is open.
  Map<String, Set<String>> _filterListMasks() {
    final masks = <String, Set<String>>{};
    for (final model in _sites.models) {
      final off = model.effectiveDisabledFilterLists;
      if (off.isEmpty) continue;
      final host = getNormalizedDomain(model.initUrl);
      if (host.isEmpty) continue;
      for (final id in off) {
        (masks[id] ??= <String>{}).add(host);
      }
    }
    return masks;
  }

  /// Corner for the currently active site: its remembered per-site choice,
  /// falling back to the app-wide legacy bottom-corner default.
  TabBarCorner get _tabBarButtonCornerEffective {
    return _sites.shown?.tabBarButtonCorner ??
        (AppPref.tabBarButtonOnRight.value
            ? TabBarCorner.bottomRight
            : TabBarCorner.bottomLeft);
  }

  void _openLinkHandlingSettings() {
    unawaited(Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => LinkHandlingSettingsScreen(
          sites: List<WebViewModel>.from(_sites.models),
          onOpenSiteEditor: (site) {
            if (_sites.models.holdsObject(site)) {
              Navigator.of(ctx).pop();
              unawaited(_editing.editSite(site));
            }
          },
          onManualDispatch: (uri) async {
            await _links.dispatchInbound(InboundUrl(uri));
          },
        ),
      ),
    ));
  }

  late final DialogWebViewPrompts _prompts = DialogWebViewPrompts(context);

  /// What this page answers for every site webview, root and nested.
  late final WebViewHostHooks _webViewHooks = WebViewHostHooks(
    isolation: () => _sites.isolation,
    vars: _sites.vars,
    runsAs: (slot) => _sites.siteOf(slot).runningIdentity.siteId,
    globalUserScripts: () => _shell.globalUserScripts,
    save: () => _commitSites(const SitesEdited()),
    rebuild: () {
      if (mounted) setState(() {});
    },
    launchNested: launchUrl,
    openInBrowser: launchUrlInSystemBrowser,
    openSiteSettings: _openSiteSettingsById,
    showPopup: _prompts.showPopup,
    externalScheme: (info, {required loadIn}) async {
      if (!mounted) return;
      await confirmAndLaunchExternalUrl(context,
          info: info, loadInWebView: loadIn);
    },
    confirmScriptFetch: _prompts.confirmScriptFetch,
    untrustedCertificate: _prompts.untrustedCertificate,
    networkSignIn: _prompts.networkSignIn,
    httpAuth: _prompts.httpAuth,
    media: _prompts,
  );

  late final SiteHooks _siteHooks = SiteHooks(
    host: _webViewHooks,
    onScreen: (slot) => identical(_sites.shown, slot),
    routeOutbound: _links.routeOutbound,
    linkMenu: _showLinkLongPressMenu,
    linkNewTab: _openLinkInNewTab,
    firstPageLoaded: (source, {required url}) => _editing
        .offerRedirectHome(source, url: url)
        .then((_) => _onions.firstPageLoaded(source, url: url)),
    rendererGone: _lifecycle.rendererGone,
  );

  Future<void> launchUrl(
    String url, {
    required SitePosture posture,
    bool opensFromTab = true,
    String? homeTitle,
  }) async {
    // LIR-032: the screen opens over the tab on screen, and a link in it into
    // one of the user's sites goes back there as a tab. The tab opens once the
    // screen is gone, before whatever its opener runs on close.
    final owner = opensFromTab ? _sites.shown : null;
    final parentTabId = owner?.activeTabId;
    final openedFrom = owner?.runningIdentity.getDisplayName();
    final nestedSite = _sites.byId(posture.siteId);
    Future<void> Function()? handOff;
    final webView = NestedScreenWebView();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => InAppWebViewScreen(
          webView: webView,
          url: url,
          openedFrom: openedFrom,
          onOpenAsTab: owner == null || nestedSite == null
              ? null
              : (link, {required hadGesture}) {
                  final tab = _links.tabRouteFor(owner,
                      source: nestedSite, url: link, hadGesture: hadGesture);
                  if (tab == null) return false;
                  handOff = () => _links.executeTabRoute(owner,
                      source: nestedSite,
                      parentTabId: parentTabId,
                      action: tab,
                      url: Uri.parse(link));
                  return true;
                },
          // NESTED-017: a screen running as the site its tab runs as closes
          // into that tab on a hop into its domain; the tab loads it once the
          // screen is gone.
          opener: owner == null ||
                  parentTabId == null ||
                  !identical(owner.runningIdentity, nestedSite)
              ? null
              : NestedOpener(
                  homeUrl: owner.navigationHomeUrl,
                  takeBack: (link) {
                    if (!_links.takesBack(owner, tabId: parentTabId)) {
                      return false;
                    }
                    handOff = () => _links.returnFromNested(owner,
                        tabId: parentTabId, url: link);
                    return true;
                  },
                ),
          // LIR-021: the page kept as a child of the tab the screen opened
          // over, once the screen is gone.
          keepAsTab: owner == null ||
                  parentTabId == null ||
                  nestedSite == null ||
                  _kioskLocked
              ? null
              : (page) => _keepRows(owner,
                  screen: nestedSite,
                  url: page,
                  keep: ({required host, required url, required title}) {
                    handOff = () => _tabs.openChildTab(owner,
                        url: url,
                        title: title,
                        hostSiteId: host,
                        parentTabId: parentTabId);
                  }),
          homeTitle: homeTitle,
          posture: posture,
          origins: OriginMemory.of(nestedSite, save: _webViewHooks.save),
          hooks: _webViewHooks,
          showUrlBar: AppPref.showUrlBar.value,
          onShowUrlBarChanged: ({required show}) => AppPref.showUrlBar.set(show),
        ),
      ),
    );
    await webView.letGo();
    if (handOff case final run? when mounted) await run();
  }

  /// Shows a SnackBar. Built after the mounted check, so a caller past an
  /// await never reads a defunct context.
  void _toast(
    Localized Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
    SnackBarAction Function(AppLocalizations loc)? action,
  }) {
    if (!mounted) return;
    final loc = AppLocalizations.of(context);
    ScaffoldMessenger.of(context).toast(
      message(loc),
      duration: duration,
      floating: floating,
      action: action?.call(loc),
    );
  }

  void _toastOpenedInNewTab(WebViewModel model, {required TabId tabId}) =>
      _toast(
        (loc) => loc.tabsOpenedInNewTab,
        action: (loc) => SnackBarAction(
          label: loc.tabsSwitchAction,
          // Sites may have moved or gone by the time this is tapped.
          onPressed: () => unawaited(_tabs.openTab(model, tabId: tabId)),
        ),
      );

  void _toggleFind() {
    setState(() {
      _isFindVisible = !_isFindVisible;
    });
  }

  WebViewController? getController() =>
      _sites.shown?.getController(_siteHooks);

  /// User-driven full session wipe for a single site. Under containers the
  /// container's data goes in place (the fork's `clearContainerData`, made for
  /// a bound container) and the webview is rebuilt against it: the user
  /// expects a fresh page, and Android's per-webview HTTP cache is beyond the
  /// clear. On the shared jar the site's known cookies are deleted and the
  /// page reloads, the most that can be scoped to one site while localStorage,
  /// IndexedDB and service workers are app-wide. A delete the jar refuses
  /// fails the wipe with [CookieJarFailure], which the settings screen that
  /// asked reports.
  Future<void> _clearSiteData(WebViewModel model) async {
    if (!_sites.models.holdsObject(model)) return;

    // Reroll the anti-fingerprinting seed so the post-wipe page can't be
    // re-identified via a stable fingerprint (window size, canvas, …) after
    // a data clear (ETP-022). The fresh nonce is baked into the shim when the
    // webview is rebuilt against the cleared container.
    model.rerollFingerprint();

    final isolation = _sites.isolation;
    switch (isolation) {
      case Containers(:final engine):
        await engine.clearForSite(model.containerKey);
        setState(() {
          LetGoTable.letGo(_sites, site: model);
          // LIR-023: a slot running as this site binds the cleared container.
          for (final other in _sites.models) {
            if (other.activeTab.hostSiteId == model.siteId) {
              LetGoTable.letGo(_sites, site: other);
            }
          }
          // Until the new webview's first load reports its own.
          model.cookies = const [];
        });
      case SharedJar():
        // The snapshot names what to delete, and the jar's pre-delete
        // cleanup reads it, so it goes only with the cookies.
        await model.deleteCookies(isolation);
        // No container holds this site's HTTP cache, so it outlives the
        // cookies, and a cache-first load would serve the page from before
        // the clear.
        await clearEngineCache();
    }
    // Restorable residue the container/cookie wipes don't reach, both engines:
    // the saved `controller.saveState()` bytes are replayed on the next
    // activation, so a page that stashed an identifier in its URL via
    // history.pushState would be reloaded at that URL and read itself back —
    // defeating the fingerprint reroll above (ETP-022).
    _activation.forgetNavigation(model.siteId);
    await _stateStorage.removeStatesForSite(model.siteId);
    await _commitSites(const SitesEdited());
    if (!mounted) return;
    // A rebuilt webview loads afresh on its own.
    if (isolation is SharedJar) await _resets.refreshShown();
  }

  bool _isShowingTabsSheet = false;

  /// Which sites show their tabs in the site strip and the squares, and the
  /// site on screen they last followed.
  bool _pickingWebspace = false;
  PickerMove _pickerMove = PickerMove.drop;
  OpenSites _openSites = const OpenSites();
  SiteId? _openSitesFor;

  /// The sidebar's state, one for the app, and its frame; the window width
  /// and the navigation the last build saw, so a narrowing window or a
  /// switch to the sidebar on a phone starts at the rail.
  final SidebarController _sidebar = SidebarController();

  void _onSidebarChanged() {
    if (mounted) setState(() {});
  }
  final GlobalKey<SiteNavigationFrameState> _frame = GlobalKey();
  bool _wasDrawer = false;

  /// [to] puts [site] on screen; in the library it runs behind the
  /// site's card, grown from the site's icon where the library shows it and
  /// faded in where sites show elsewhere, so every switch looks the same.
  Future<void> _throughCard(WebViewModel site, {required CardSwitch to}) async {
    final zoom = _libraryDesign ? _launchZoom.currentState : null;
    if (zoom == null || to.shown()) return to.show();
    final icon = _libraryKey.currentState?.siteWell(site.siteId);
    await zoom.open(site, from: _sites.shown == null ? icon : null, to: to);
  }

  /// The one way the theme changes: the app, its saved settings and the
  /// webview of every site without a theme of its own follow.
  Future<void> _applyThemeSettings(AppThemeSettings next) async {
    setState(() => _shell.theme = next);
    widget.onThemeSettingsChanged(next);
    await _shell.saveTheme();
    if (!mounted) return;
    for (final model in List.of(_sites.models)) {
      await model.reapplyTheme();
    }
  }

  Future<void> _openAppSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AppSettingsScreen(
          currentSettings: _shell.theme,
          externalTorRunsHere: externalTorRunsHere,
          containersRunHere: _sites.useContainers,
          siteNames: _siteNames(),
          extensionSites: ExtensionSiteSwitches(
            sites: List.of(_sites.models),
            changed: (site) {
              _resets.resetSite(site);
              unawaited(_commitSites(const SitesEdited()));
            },
          ),
          torSites: _network.torSites(),
          onSettingsChanged: _applyThemeSettings,
          onExportSettings: _backup.export,
          onImportSettings: () => unawaited(
            _backup.import().then((_) => _network.routesMoved()),
          ),
          onTrustUboHosts: _backup.trustUboHosts,
          onRestoreArchive: _archives.promptRestore,
          archiveController: _archives,
          onOpenArchivedSite: _openSite,
          hasOpenArchives: _archives.anyOpen,
          onCloseAllArchives: () async {
            final closed = await _archives.closeAll();
            _toast((loc) =>
                closed ? loc.homeArchivesClosed : loc.homeArchiveFull);
          },
          onOpenLinkHandlingSettings: _openLinkHandlingSettings,
          homeShortcuts: hostIsAndroid ? _shortcuts : null,
          webSearchSites: [
            for (final m in _sites.models)
              if (!m.isArchiveTier &&
                  m.searchCapability?.kind == SearchKind.web)
                (
                  siteId: m.siteId,
                  name: m.getDisplayName(),
                  containerColor: _sites.useContainers ? m.drawnContainerColor : null,
                ),
          ],
          globalUserScripts: _shell.globalUserScripts,
          onGlobalUserScriptsChanged: (scripts) {
            _shell.globalUserScripts = scripts;
            unawaited(_shell.saveGlobalUserScripts());
            _resets.resetAll();
          },
          onOutboundProxyChanged: () =>
              unawaited(_network.appProxyChanged(letGo: _resets.resetAll)),
          siteProxies: () => [
            for (final m in _sites.models) m.proxySettings,
          ],
          onSavedProxiesChanged: () {
            unawaited(_network.routesMoved());
            _resets.resetAll();
            unawaited(_network.refreshRoutes());
          },
        ),
      ),
    );
    if (!mounted) return;
    await _commitSites(const SiteSettingsClosed());
  }

  Future<void> _openProtectionReport() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => BlockStatsScreen(siteNames: _siteNames()),
      ),
    );
    if (!mounted) return;
    setState(() {});
  }

  /// Where the app bar shows: above everything, or with the sidebar in use
  /// in the page beside it, so the sidebar spans the window's height and its
  /// drawer covers the bar (TAB-036).
  _AppBarAt get _appBar => _fullscreen.active ||
          (_libraryDesign && _sites.shown == null)
      ? _AppBarAt.none
      : currentSiteNavigation == SiteNavigation.sidebar
          ? _AppBarAt.page
          : _AppBarAt.scaffold;

  PreferredSizeWidget _buildAppBar() {
    final loc = AppLocalizations.of(context);
    final currentModel = _sites.shown;
    final tint = currentModel?.barTint?.color;
    return CardHandle(
      onHold: currentModel == null || _kioskLocked
          ? null
          : (at) => _launchZoom.currentState?.hold(currentModel,
              at: at, to: _library(currentModel), back: _siteOnScreen(currentModel)),
      child: AppBar(
      // PWA-002: the colour the site asks for; the status bar's icons follow
      // the bar's brightness, which AppBar estimates from it.
      backgroundColor: tint,
      foregroundColor: tint == null ? null : inkOn(tint),
      bottom: currentModel == null
          ? null
          : PageLoadBar(
              loading: currentModel.isLoading,
              progress: currentModel.loadingProgress,
            ),
      // KIOSK-002: no leading menu button when locked.
      automaticallyImplyLeading:
          !_kioskLocked && !_libraryDesign && !_sidebarChosen,
      leading: _appBarLeading(loc),
      title: currentModel != null
          ? GestureDetector(
              onDoubleTap: _fullscreen.toggle,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      currentModel.getDisplayName(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      softWrap: false,
                    ),
                  ),
                ],
              ),
            )
          : _selectedWebspace == null ? Text(loc.homeNoWebspaceSelected) : WebspaceName(_selectedWebspace!),
      // KIOSK-002: no app-bar actions (download, settings) when locked.
      actions: _kioskLocked ? const <Widget>[] : [
        // Tab count for the site on screen. Present whenever a site is shown,
        // even at one tab, because it is also how a new tab is opened.
        if (currentModel != null && _tabs.enabledFor(currentModel) &&
            _surfaces.tabCountButton)
          TabCountButton(
            count: currentModel.tabs.length,
            onPressed: () => unawaited(_showTabsSheet()),
          ),
        const DownloadButton(),
        // Protection report shield, badged with the week's block count.
        // Same visibility rule as the settings gear: the webspaces list is
        // the app's "home", which is where a protection summary belongs.
        if (currentModel == null)
          ProtectionShieldButton(onPressed: _openProtectionReport),
        if (currentModel == null)
          IconButton(
            icon: Icon(Icons.settings),
            tooltip: loc.homeAppSettingsTooltip,
            onPressed: _openAppSettings,
          ),
        if (currentModel != null &&
            !_siteStripShown)
          _siteMenu(SiteMenuPlacement.appBar),
      ],
    ));
  }

  /// Build the URL bar and find toolbar, placed in the body so that
  /// resizeToAvoidBottomInset keeps them above the keyboard.
  Widget? _buildInputBar() {
    if (_addingSite case final adding?) return _addSiteBar(adding);
    final model = _sites.shown;
    if (_fullscreen.active || model == null) return null;
    final hasUrlBar = AppPref.showUrlBar.value;
    final hasFindToolbar = _isFindVisible && getController() != null;
    if (!hasUrlBar && !hasFindToolbar) {
      return null;
    }
    final urlBarSearch =
        hasUrlBar && !_kioskLocked ? _links.urlBarSearchFor(model) : null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hasFindToolbar)
          FindToolbar(
            webViewController: getController(),
            matches: model.findMatches,
            onClose: () {
              _toggleFind();
            },
          ),
        if (hasUrlBar)
          UrlBar(
            key: _urlBar,
            page: (site: model.siteId, tab: model.activeTabId),
            currentUrl: model.currentUrl,
            searchSites: urlBarSearch?.sites ?? const [],
            defaultSearchSiteId: urlBarSearch?.defaultId,
            onSearch: urlBarSearch == null
                ? null
                : (query, {required siteId}) =>
                    _links.searchFromUrlBar(model, query: query, siteId: siteId),
            onSiteInfo: () => showSiteInfoFor(context,
                site: model, isolation: _sites.isolation),
            onUrlSubmitted: (url) => _links.openTypedAddress(model, url: url),
          ),
      ],
    );
  }

  /// Opens the add-site line in the input bar's slot, over the page or the
  /// legacy list, for a site that joins [into] (EDIT-012).
  void _addSite({required WebspaceId? into}) {
    _sidebar.closeDrawer();
    _scaffoldKey.currentState?.closeDrawer();
    setState(() => _addingSite = (into: into));
  }

  void _stopAddingSite() => setState(() => _addingSite = null);

  /// The add-site line where the URL bar sits, above the keyboard, its
  /// suggestions opening up over the page.
  Widget _addSiteBar(({WebspaceId? into}) adding) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(Spacing.sm),
      decoration: BoxDecoration(
        color: Chrome.bar(isDark: dark),
        border: Border(
          top: BorderSide(
            color: Chrome.hairline(isDark: dark),
            width: Chrome.hairlineWidth,
          ),
        ),
      ),
      child: AddSiteLine(
        key: ValueKey(('add-site', adding.into)),
        existingUrls: [for (final site in _sites.models) site.initUrl],
        suggestionsOpen: OptionsViewOpenDirection.up,
        onCancel: _stopAddingSite,
        onDone: (site) {
          _stopAddingSite();
          unawaited(_editing.add(lineAddition(site, into: adding.into)));
        },
      ),
    );
  }

  SiteMenuButton _siteMenu(SiteMenuPlacement placement) => SiteMenuButton(
        placement: placement,
        state: () => (
          loading: _sites.shown?.isLoading ?? false,
          tabsOn: _tabs.enabledFor(_sites.shown),
          fullscreen: _fullscreen.active,
          offersShortcut: switch (_sites.shown) {
            final shown? => _shortcuts.offersShortcutFor(shown),
            null => false,
          },
          extensions:
              siteMenuExtensions(_sites.shown, isolation: _sites.isolation),
        ),
        nav: (
          back: () => unawaited(_back.goBackIfPossible()),
          home: _resets.goHome,
          share: () {
            if (_sites.shown case final model?) {
              unawaited(SharePlus.instance
                  .share(ShareParams(uri: Uri.parse(model.currentUrl))));
            }
          },
          reload: () => unawaited(_resets.refreshShown()),
          stop: () => unawaited(_resets.stopShown()),
          backInNewTab: _tabs.forShownSite(_tabs.openBackInNewTab),
          duplicateTab: _tabs.forShownSite(_tabs.duplicateTab),
        ),
        onSelected: _onSiteMenuAction,
      );

  Future<void> _onSiteMenuAction(SiteMenuAction action) async {
    final model = _sites.shown;
    switch (action) {
      case SiteMenuAction.newTab:
        if (model != null) await _tabs.newTab(model);
      case SiteMenuAction.backToWebspaces:
        final zoom = _libraryDesign ? _launchZoom.currentState : null;
        if (model != null && zoom != null) {
          await zoom.close(model, to: _library(model));
        } else {
          await _toLibrary();
        }
      case SiteMenuAction.search:
        _toggleFind();
      case SiteMenuAction.toggleUrlBar:
        await AppPref.showUrlBar.set(!AppPref.showUrlBar.value);
      case SiteMenuAction.fullscreen:
        _fullscreen.toggle();
      case SiteMenuAction.repaint:
        _repaintCurrentSurface();
      case SiteMenuAction.settings:
        if (model != null) await _openSiteSettings(model);
      case SiteMenuAction.devTools:
        if (model == null) return;
        unawaited(Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => DevToolsScreen(
              host: WebViewModelDevToolsHost(model),
              isolation: _sites.isolation,
              onSave: () => _commitSites(const SitesEdited()),
              globalUserScripts: _shell.globalUserScripts,
              onSimulateBackgroundRefresh: _background.wake,
            ),
          ),
        ));
      case SiteMenuAction.addToHome:
        if (model != null) await _shortcuts.addToHome(model);
    }
  }

  Future<void> _showSiteContextMenu(BuildContext context,
      {required WebViewModel site, required Offset position}) async {
    if (!_sites.models.holdsObject(site)) return;
    int listIndexOf() =>
        _sites.filteredIndices().indexOf(_sites.models.indexOfObject(site));
    final listIndex = listIndexOf();
    // The library's icons move by dragging, as a launcher's do.
    final menuMoves = _webspaces.canReorderView && !_libraryDesign;
    final action = await showSiteListMenu(
      context,
      position: position,
      canMoveUp: menuMoves && listIndex > 0,
      canMoveDown: menuMoves &&
          listIndex >= 0 &&
          listIndex < _sites.filteredIndices().length - 1,
      archived: site.isArchiveTier,
      canArchive: site.archivable,
    );
    if (!_sites.models.holdsObject(site)) return;
    switch (action) {
      case null:
        return;
      case SiteListAction.moveToArchive:
        await _archives.moveIn(site);
      case SiteListAction.moveOutOfArchive:
        await _archives.moveOut(site);
      case SiteListAction.closeArchive:
        await _archives.closeArchiveOf(site);
      case SiteListAction.edit:
        await _editing.editSite(site);
      case SiteListAction.delete:
        await _editing.deleteSite(site);
      case SiteListAction.moveUp || SiteListAction.moveDown:
        final at = listIndexOf();
        if (at < 0) return;
        final to = action == SiteListAction.moveUp ? at - 1 : at + 1;
        if (to < 0 || to >= _sites.filteredIndices().length) return;
        await _webspaces.reorderSite(at, newListIndex: to);
    }
  }

  /// The library [site]'s card returns to, landing in its icon there; the
  /// legacy design's webspace list has none, so the card fades there.
  CardLanding _library(WebViewModel site) => (
        show: _toLibrary,
        shown: () => _sites.shown == null,
        into: () => _libraryKey.currentState?.siteWell(site.siteId),
      );

  /// A site picked in the drawer, the library or the site strip, once a
  /// webspace switch in flight lands.
  Future<void> _openSiteFromDrawer(WebViewModel site) async {
    // closeDrawer() (not Navigator.pop) is idempotent: a rapid second tap
    // won't pop the underlying page route once the drawer is already closing.
    _scaffoldKey.currentState?.closeDrawer();
    await _webspaces.switchInFlight;
    _pickingWebspace = false;
    unawaited(_webspaces.noteOpened(site));
    await _activation.activate(site);
    if (!mounted) return;
    _rebuild();
    await _shell.saveCurrentIndex();
  }

  /// A site picked in the site strip or the library, or by its keyboard
  /// shortcut, shown behind its card.
  Future<void> _openSite(WebViewModel site) =>
      _throughCard(site, to: _siteOnScreen(site));

  CardSwitch _siteOnScreen(WebViewModel site) => (
        show: () => _openSiteFromDrawer(site),
        shown: () => identical(_sites.shown, site),
      );

  /// `siteId` -> display name for the sites the protection report may name.
  /// Archive-tier sites are excluded: they never contribute a count
  /// (STATS-005), so naming them there could only ever be noise.
  Map<String, String> _siteNames() => {
        for (final model in _sites.models)
          if (!model.isArchiveTier) model.siteId: model.getDisplayName(),
      };

  /// The page's hooks on a loaded site, set on every build; each reads the
  /// page's state when it fires.
  void _wireSite(WebViewModel site) {
    _surface.watch(site, onScreen: () => identical(site, _sites.shown));
    _activation.followNavigation(site);
    site.onReturnToOwner = site.effectiveTabsEnabled
        ? (url) => unawaited(_links.returnToOwner(site, url: url))
        : null;
  }

  /// Build the body with the input bar (URL bar / find toolbar) integrated,
  /// so resizeToAvoidBottomInset naturally keeps them above the keyboard.
  /// A top site strip leads the body; a bottom one stays in
  /// bottomNavigationBar.
  Widget _buildBodyWithBottomBar() {
    _sites.loaded.forEach(_wireSite);
    final inputBar = _buildInputBar();
    final topStrip = _buildSiteStrip(at: SiteStripEdge.top);
    final nudgeInset = _surface.bottomInset;
    // A bottom site strip (in bottomNavigationBar) handles the bottom safe
    // area when visible. Input bar has its own SafeArea. Only apply body safe
    // area when neither is present (e.g. webspace list screen). The site strip
    // is also rendered when kept in fullscreen or temporarily revealed by the
    // tab-bar button, in which case it owns the safe-area inset of its edge.
    final hasBottomStrip = _siteStripEdge == SiteStripEdge.bottom;
    return SafeArea(
      // Out of fullscreen the AppBar absorbs the top inset, so top stays false.
      // In fullscreen there is no AppBar, and the immersive modes do not
      // reliably hide the status/navigation bars on Android 15 (edge-to-edge
      // enforced) — when they remain, edge-to-edge content lands behind them
      // and the site's top/bottom controls become untappable. Inset the body on
      // both edges so it stays clear of any bars that persist, or that the user
      // revealed under `immersive` (FS-011); when they are truly hidden the
      // padding is ~0 and the webview still fills the screen. github #385
      // A site strip along the top keeps the status bar, and this inset puts
      // the strip under it (FS-012).
      top: _fullscreen.active || (_libraryDesign && _sites.shown == null),
      bottom: !hasBottomStrip && inputBar == null,
      // Out of fullscreen, inset around a landscape display cutout so chrome
      // and content avoid the notch. In fullscreen let the webview fill the
      // cutout strip (with shortEdges cutout mode the window already extends
      // there); otherwise SafeArea would re-letterbox the space beside the
      // notch with the app background. github #457
      left: !_fullscreen.active,
      right: !_fullscreen.active,
      // Use Stack + PageLayer so the IndexedStack (and its webview States)
      // stay mounted when showing the webspace list. Removing the
      // IndexedStack from the tree destroys webview States, losing
      // navigation history and scroll position. The sidebar's frame is
      // always there for the same reason.
      child: _navigationFrame(Column(
        children: [
          if (_appBar == _AppBarAt.page)
            Builder(builder: (context) {
              // The height Scaffold gives its own app bar.
              final bar = _buildAppBar();
              return SizedBox(
                height: bar.preferredSize.height +
                    MediaQuery.paddingOf(context).top,
                child: bar,
              );
            }),
          ?topStrip,
          // Keyed: the strip above and the input bar below come and go in
          // one frame (leaving full screen), and an unkeyed child between
          // them is remounted, taking the webviews with it.
          Expanded(
            key: const ValueKey('site-stack'),
            child: Stack(
              key: _siteArea,
              children: [
                PageLayer(
                  shown: _sites.shown == null,
                  child: _libraryDesign ? WebspaceLibrary(
                    key: _libraryKey,
                    webspaces: _sites.webspaces,
                    selectedWebspaceId: _sites.selectedWebspaceId,
                    sites: _sites.models,
                    currentSite: _sites.shown,
                    showsTabCount: _tabs.enabledFor,
                    onSelectWebspace: _webspaces.select,
                    onAddWebspace: _webspaces.add,
                    onEditWebspace: _webspaces.edit,
                    onDeleteWebspace: _webspaces.delete,
                    onReorder: _webspaces.reorder,
                    onRetitleWebspace: _webspaces.retitle,
                    onOpenSite: (site) => unawaited(_openSite(site)),
                    onSiteMenu: _showSiteContextMenu,
                    onReorderSite: _webspaces.canReorderView
                        ? (from, {required to}) => unawaited(
                              _webspaces.reorderSite(from, newListIndex: to))
                        : null,
                    onSiteAdded: (addition) => unawaited(_editing.add(addition)),
                    onShowTabs: (scope) => unawaited(_showLibraryTabs(scope)),
                    onOpenSettings: _openAppSettings,
                    accentColor: _shell.theme.accentColor,
                  ) : WebspacesListScreen(
                    webspaces: _sites.webspaces,
                    selectedWebspaceId: _sites.selectedWebspaceId,
                    totalSitesCount: _sites.models.length,
                    accentColor: _shell.theme.accentColor,
                    onSelectWebspace: _webspaces.select,
                    onAddWebspace: _webspaces.add,
                    onEditWebspace: _webspaces.edit,
                    onDeleteWebspace: _webspaces.delete,
                    onReorder: _webspaces.reorder,
                  ),
                ),
                if (_sites.loaded.isNotEmpty)
                  PageLayer(
                    shown: _sites.shown != null,
                    // The inset SurfaceRepaintController toggles to make the
                    // hybrid-composition SurfaceView recomposite (BUG-001);
                    // zero in steady state.
                    child: Visibility(
                      visible: !_surface.hidden,
                      maintainState: true,
                      maintainSize: true,
                      maintainAnimation: true,
                      child: SurfaceNudgeScope(
                      bottomInset: nudgeInset,
                      child: Padding(
                      padding: EdgeInsets.only(bottom: nudgeInset),
                      child: SiteWebViewStack(
                        models: _sites.models,
                        loaded: _sites.loadedRows,
                        current: _sites.current,
                        hooks: _siteHooks,
                        showStatsBanner: AppPref.showStatsBanner.value,
                        onFrame: _frameSite,
                      ),
                    ),
                    ),
                    ),
                  ),
                // Full screen has no app bar to host the progress, kiosk-locked
                // too (fullscreen is forced and held there, KIOSK-003).
                if (_sites.shown case final shown?
                    when _fullscreen.active && shown.isLoading)
                  FullscreenLoadBar(progress: shown.loadingProgress),
                // Back keeps its normal behaviour in full screen. KIOSK-003:
                // no exit handle in a locked session.
                if (_fullscreen.active && !_kioskLocked)
                  FullscreenExitHandle(onExit: _fullscreen.exit),
                // Tab-bar button: a small floating control that reveals the
                // site strip (with its overflow menu) on demand, in and out of
                // fullscreen. Works on its own (no always-on strip needed).
                // Hidden once the strip is showing — its dismiss control then
                // lives inside the bar instead.
                if (_tabBarButtonShown)
                  Positioned.fill(
                    child: TabBarCornerOverlay(
                      corner: _tabBarButtonCornerEffective,
                      onTap: _showStrip,
                      onDock: _sidebarArrowAt,
                      // Remembered on the site on screen.
                      onCornerChosen: (corner) {
                        final site = _sites.shown;
                        if (site == null) return;
                        setState(() => site.tabBarButtonCorner = corner);
                        unawaited(_commitSites(const SitesEdited()));
                      },
                    ),
                  ),
              ],
            ),
          ),
          // Always wrap in SafeArea to keep the widget tree stable when
          // the keyboard opens/closes (changing tree structure would unmount
          // the UrlBar, losing TextField focus and closing the keyboard).
          // SafeArea naturally adds 0 padding when keyboard is open.
          if (inputBar != null) SafeArea(top: false, child: inputBar),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool webviewIsVisible = _sites.shown != null;
    // From build, not from the paths that change the site on screen: the site
    // shown and the window flag then change in the same frame, and a new path
    // that moves _sites.current cannot skip it (SCREENBLOCK-002).
    unawaited(_screenCaptureGuard.apply(blocked: screenCaptureBlocked(
      appWide: AppPref.blockScreenshots.value,
      siteOnScreen: _sites.shown?.blockScreenshots,
    )));
    _keyboard.follow((site: _sites.shown?.siteId, tab: _sites.shown?.activeTabId));
    _keys.listInMenuBar(AppLocalizations.of(context));
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildMainTree(context, webviewIsVisible: webviewIsVisible),
        _entry.view(),
        // The legacy design lifts a held top bar's card too, over its
        // webspace list (WEBSPACE-008).
        LaunchZoom(key: _launchZoom, sites: _sites.models, area: _siteArea),
        // Snapshot-time mask: an opaque surface overlays everything so the
        // task-switcher / recents preview never captures archive content
        // (ARCH-009). Only the painted output is replaced.
        if (_maskBackground)
          Positioned.fill(
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surface,
              child: Center(
                child: Icon(
                  Icons.lock_outline,
                  size: 64,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildMainTree(BuildContext context,
      {required bool webviewIsVisible}) {
    return PopScope(
      // On Android, always intercept back so the gesture only ever navigates
      // webview history (never exits the app). On other platforms, allow pop
      // only when no webview is visible.
      canPop: hostIsAndroid || _addingSite != null ? false : !webviewIsVisible,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // The add-site line is Back's to close before anything under it.
        if (_addingSite != null) return _stopAddingSite();
        // An open folder is Back's to close first, as on a phone's home
        // screen; only then does Back leave the library.
        if (!webviewIsVisible &&
            (_libraryKey.currentState?.closeFolder() ?? false)) {
          return;
        }
        await _back.handle();
      },
      child: Scaffold(
      key: _scaffoldKey,
      // Clearing on close covers every way the drawer goes away; a drawer
      // opened by any other affordance therefore starts with the flag down.
      onDrawerChanged: (isOpen) {
        _back.drawerChanged(open: isOpen);
        if (!isOpen) _pickingWebspace = false;
        if (isOpen) _keyboard.covered();
      },
      // Disable the drawer edge-swipe whenever a webview is active so the back
      // gesture never opens the drawer. The drawer is reached via the AppBar
      // menu button instead.
      drawerEdgeDragWidth: _libraryDesign || webviewIsVisible ? 0 : null,
      appBar: _appBar == _AppBarAt.scaffold ? _buildAppBar() : null,
      // KIOSK-002: a locked shell exposes neither navigation surface.
      drawer: _kioskLocked || _libraryDesign || _sidebarChosen ? null : SiteDrawer(
        top: _sidebarTop,
        pickerMove: _pickerMove,
        accentColor: _shell.theme.accentColor,
        webspace: _selectedWebspace,
        models: _sites.models,
        order: _sites.filteredIndices(),
        current: _sites.current,
        showsTabCount: _tabs.enabledFor,
        onBackToWebspaces: () => unawaited(_toLibrary()),
        onPick: _toggleWebspacePicker,
        picker: _webspacePicker(),
        onOpen: (site) => unawaited(_openSiteFromDrawer(site)),
        onMenu: _showSiteContextMenu,
        onReorder: _webspaces.canReorderView
            ? (from, {required to}) =>
                unawaited(_webspaces.reorderSite(from, newListIndex: to))
            : null,
        onAddSite: () => _addSite(into: _sites.selectedWebspaceId),
      ),
      body: _buildBodyWithBottomBar(),
      floatingActionButton:
          _libraryDesign || webviewIsVisible || _addingSite != null ? null
          : FloatingActionButton(
              tooltip: AppLocalizations.of(context).homeAddSite,
              onPressed: () => _addSite(into: _sites.selectedWebspaceId),
              child: Icon(Icons.add),
            ),
      bottomNavigationBar: _buildSiteStrip(at: SiteStripEdge.bottom),
    ),
    );
  }
}

enum _AppBarAt { none, scaffold, page }

/// What the page answers for its controllers.
class _PageHost
    implements
        ShortcutHost,
        ArchiveHost,
        SurfaceHost,
        BackgroundSitesHost,
        LifecycleHost,
        TabsHost,
        LinkHost,
        FullscreenHost,
        ActivationHost,
        BackupHost,
        WebspacesHost,
        SiteEditingHost,
        BackGestureHost,
        SiteResetHost,
        NestedLaunchHost,
        StartupHost,
        SiteSetCommitHost,
        SiteDeletionHost,
        SiteImportHost,
        KeyboardShortcutHost {
  const _PageHost(this._s);

  final _WebSpacePageState _s;

  @override
  bool get mounted => _s.mounted;

  @override
  void rebuild() => _s._rebuild();

  @override
  void toast(
    Localized Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) =>
      _s._toast(message, duration: duration, floating: floating);

  @override
  Future<void> commitSites(FunnelChange change) => _s._commitSites(change);

  @override
  SiteSetStage stageSites(SiteDrop drop) => _s._commit.stage(drop);

  @override
  Future<void> recordInArchive(SiteArchived change) =>
      _s._archives.recordIn(change.site, into: change.into);

  @override
  void pruneLinkReferences() {
    _s._links.pruneOutboundPreferences();
    _s._links.pruneSearchReferences();
  }

  @override
  Future<void> reconcileLinkTabs() => _s._tabs.reconcileLinkTabs();

  @override
  Future<void> closeIneligibleHostedTabs() =>
      _s._tabs.closeIneligibleHostedTabs();

  @override
  void screenEmptied() => _s._fullscreen.exit();

  @override
  Future<void> saveSelectedWebspaceId() => _s._shell.saveSelectedWebspaceId();

  @override
  Future<void> syncTorHolders() => _s._network.syncTorHolders();

  @override
  Future<void> persistSites() => _s._persistSites();

  @override
  Future<void> saveWebspaces() => _s._shell.saveWebspaces();

  @override
  Future<void> sweepOrphans() => _s._sweep.afterRemoval();

  @override
  Future<void> endOfFrame() => WidgetsBinding.instance.endOfFrame;

  @override
  Future<List<Cookie>> captureCookies(WebViewModel model) async {
    // The shared jar holds whichever site was restored last; the snapshot is
    // this site's.
    if (_s._sites.isolation case final Containers containers) {
      try {
        final fresh = await containers.cookiesAt(
          Uri.parse(
            model.currentUrl.isNotEmpty ? model.currentUrl : model.initUrl,
          ),
          controller: model.controller,
        );
        if (fresh.isNotEmpty) return fresh;
      } on CookieJarFailure catch (e) {
        // The site's own list crosses instead: a read that failed is not an
        // empty jar (CONT-009).
        LogTag.containerCookieManager.warning(
            'Archive move read of "${model.name}" failed: $e',
            sensitive: true);
      }
    }
    return List<Cookie>.from(model.cookies);
  }

  @override
  bool get kioskLocked => _s._kioskLocked;

  @override
  set kioskLocked(bool locked) => _s._kioskLocked = locked;

  @override
  SiteStripEdge? get siteStripEdge => _s._siteStripEdge;

  @override
  void resetForEntry() {
    Navigator.of(_s.context).popUntil((route) => route.isFirst);
    _s._fullscreen.hideNavigation();
  }

  @override
  Future<void> activate(WebViewModel? site) => _s._activation.activate(site);

  @override
  bool get drawerOpen =>
      (_s._scaffoldKey.currentState?.isDrawerOpen ?? false) ||
      _s._surfaces.float == SidebarFloat.drawer;

  @override
  bool get navigationShown => backMenuShown(
        libraryDesign: _s._libraryDesign,
        dock: _s._surfaces.dock,
      );

  @override
  bool get navigationIsDrawer => backOpensDrawer(
        libraryDesign: _s._libraryDesign,
        navigation: currentSiteNavigation,
        wide: _s._wideNavigation,
      );

  @override
  WebViewController? get shownController => _s.getController();

  @override
  Future<bool> backAtTabStart() => _s._tabs.backAtTabStart();

  @override
  CookieIsolationEngine get legacyJar => _s._cookieIsolation;

  @override
  Future<void> activateRouter({required LaunchedSite launch}) => _s._network.activateRouter(launch: launch);

  @override
  void closeDrawer() {
    _s._scaffoldKey.currentState?.closeDrawer();
    if (_s._surfaces.float == SidebarFloat.drawer) _s._putFloatAway();
  }

  @override
  void openDrawer() {
    if (_s._libraryDesign && _s._sites.shown == null) {
      _s._libraryKey.currentState?.openFolder();
    } else {
      unawaited(openNavigationMenu());
    }
  }

  @override
  Future<void> openNavigationMenu() async {
    if (_s._libraryDesign) {
      await _s._onSiteMenuAction(SiteMenuAction.backToWebspaces);
    } else if (_s._sidebarChosen) {
      // The legacy design's sidebar is its drawer.
      _s._sidebar.openFully(wide: _s._wideNavigation);
    } else {
      _s._scaffoldKey.currentState?.openDrawer();
    }
  }

  @override
  void themeChanged() => _s.widget.onThemeSettingsChanged(_s._shell.theme);

  @override
  void syncTorExitPin(Iterable<WebViewModel> sites) =>
      _s._network.syncTorExitPin(sites);

  @override
  bool routeFree(WebViewModel site) => _s._activation.routeFreeFor(site);

  @override
  bool get nestedOpening => _s._activation.opensNested;

  @override
  void forgetTabReturns() => _s._tabs.forgetReturns();

  @override
  void exitFullscreen() => _s._fullscreen.exit();

  @override
  Future<void> refreshRoutes({WebViewModel? active}) =>
      _s._network.refreshRoutes(active: active);

  @override
  Future<bool> isOnline() => ConnectivityService.instance.isOnline();

  @override
  Future<void> spawned(Future<void> Function() flow) => flow();

  @override
  Future<void> probeRenderer(WebViewModel model, {required String trigger}) =>
      _s._lifecycle.probeRenderer(model, trigger: trigger);

  @override
  void backgroundSitesChanged() {
    unawaited(_s._background.reschedule());
    unawaited(_s._background.updateAudioSession());
  }

  @override
  WebViewHostHooks get webViewHooks => _s._webViewHooks;

  @override
  void enterFullscreen() => _s._fullscreen.enter();

  @override
  void reapplyFullscreen() {
    if (_s._fullscreen.active) _s._fullscreen.apply();
  }

  @override
  NavCapture? beginNavCapture(WebViewModel model) =>
      _s._activation.beginNavCapture(model);

  @override
  Future<bool> captureNavState(WebViewModel model) =>
      _s._activation.captureStateBytes(model);

  @override
  Future<void> handleShareIntent({required Reached<Launched> after}) =>
      _s._links.handleShareIntent(after: after);

  @override
  Future<Reached<Launched>?> launched() => _s._startup.launched();

  @override
  Future<void> resetHomeOnLaunch(WebViewModel launched) =>
      _s._resets.resetHomeOnLaunch(launched);

  @override
  Future<void> enter(WebViewModel site, {required Future<void> Function() show}) => _s._entry.over(site, show: show);

  @override
  void launching(WebViewModel? site) => _s._entry.decided(site);

  @override
  Future<void> registerSite(WebViewModel model, {bool activate = true}) =>
      _s._editing.registerSite(model, activate: activate);

  @override
  Future<void> addSiteFromQr(Map<String, dynamic> settings) =>
      _s._editing.addFromLink(settings);

  @override
  Future<void> openFromWidget(SiteId site) => _s._shortcuts.openFromWidget(site);

  @override
  Future<void> selectWebspaceFromWidget(WebspaceId webspace) =>
      _s._webspaces.selectFromWidget(webspace);

  @override
  WebViewController? controllerOf(WebViewModel model) =>
      model.getController(_s._siteHooks);

  @override
  Future<void> launchNestedFor(WebViewModel model, {required String url,
         bool opensFromTab = true}) =>
      _s._launchNestedForModel(model, url: url, opensFromTab: opensFromTab);

  @override
  Future<void> openNested(DispatchOpenNested action, {WebViewModel? source}) =>
      _s._executeOpenNested(action, source: source);

  @override
  Future<void> sendHome(WebViewModel site) => _s._activation.sendHome(site);

  @override
  Future<void> wipeContainer(ContainerKey key) async {
    if (_s._sites.isolation case Containers(:final engine)) {
      await engine.clearForSite(key);
    }
  }

  @override
  ArchiveHandle? archiveOf(WebViewModel model) => _s._archives.archiveOf(model);

  @override
  void cancelPendingCapture(SiteId siteId) =>
      _s._activation.forgetNavigation(siteId);

  @override
  Future<void> saveCurrentIndex() => _s._shell.saveCurrentIndex();

  @override
  Future<void> saveSelectedWebspace() => _s._shell.saveSelectedWebspaceId();

  @override
  Future<void> revealSite(WebViewModel model) =>
      _s._webspaces.revealSite(model);

  @override
  void toastFor(WebViewModel site,
          {required Localized Function(AppLocalizations) message}) =>
      _s._toastFor(site, message: message);

  @override
  void offerOpenTab(WebViewModel model, {required TabId tabId}) =>
      _s._toastOpenedInNewTab(model, tabId: tabId);

  @override
  Future<void> askAgain(Future<void> Function() input) => input();

  @override
  List<DispatchableSite> tabHostsIn(WebViewModel owner,
          {required WebViewModel opener}) =>
      _s._links.tabHostsIn(owner, source: opener);

  @override
  void noteUnloaded(WebViewModel model, {required String why}) =>
      _s._background.noteUnloaded(model, reason: why);

  @override
  bool get onTop => ModalRoute.isCurrentOf(_s.context) ?? true;

  @override
  bool focusUrlBar() {
    final bar = _s._urlBar.currentState;
    bar?.edit();
    return bar != null;
  }

  @override
  bool leavePage() => focusUrlBar() || LeavePage.toFirstControl(_s.context);

  @override
  bool findInPage() {
    // The input bar, the find bar's place, is gone in full screen.
    if (_s._fullscreen.active) return false;
    _s._toggleFind();
    return true;
  }

  @override
  Future<void> openSite(WebViewModel site) => _s._openSite(site);

  @override
  bool toggleSidebar() {
    if (currentSiteNavigation != SiteNavigation.sidebar) return false;
    _s._sidebar.cycle();
    return true;
  }
}
