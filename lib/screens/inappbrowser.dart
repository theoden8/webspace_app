import 'dart:async';
import 'package:webspace/platform/host_platform.dart';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/dev_tools.dart';
import 'package:webspace/services/desktop_window.dart';
import 'package:webspace/services/keyboard_shortcuts.dart';
import 'package:webspace/services/media_grant_engine.dart';
import 'package:webspace/services/theme_color_scheme_shim.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/services/navigation_decision_engine.dart';
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/services/connectivity_service.dart';
import 'package:webspace/services/developer_mode_service.dart';
import 'package:webspace/services/passkey_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/proxy_coverage_engine.dart';
import 'package:webspace/services/pull_to_refresh_gate.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/services/resume_reload_engine.dart';
import 'package:webspace/services/surface_route_observer.dart';
import 'package:webspace/services/tor_service.dart';
import 'package:webspace/services/url_host.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/webview_host_hooks.dart';
import 'package:webspace/services/outbound_http_types.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/web_view_model.dart'
    show extractDomain, matchesBlockedCookie;
import 'package:webspace/widgets/download_button.dart';
import 'package:webspace/widgets/shortcut_label.dart';
import 'package:webspace/widgets/site_menu.dart';
import 'package:webspace/widgets/external_url_prompt.dart';
import 'package:webspace/widgets/find_toolbar.dart';
import 'package:webspace/widgets/page_load_bar.dart';
import 'package:webspace/widgets/toast.dart';
import 'package:webspace/widgets/tor_bootstrap.dart';
import 'package:webspace/widgets/unproxied_block.dart';
import 'package:webspace/widgets/site_info_sheet.dart';
import 'package:webspace/widgets/url_bar.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/services/webview_back.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/services/page_js.dart';

/// Identifies the nested webview's slot, the counterpart of the main page's
/// per-site `ValueKey(siteId)` slot. The BUG-001 pixel suite samples the
/// composited window over this rect (integration_test/white_screen_test.dart).
const String kNestedWebViewSlotKey = 'nested-webview-slot';

/// What a pick in the nested screen's overflow menu asks for.
sealed class _NestedMenuChoice {}

/// A "Keep as tab" row picked (LIR-021).
final class _KeepAs implements _NestedMenuChoice {
  _KeepAs(this.row);
  final KeepAsTabRow row;
}

/// A "Keep as tab" row of a nested screen's menu (LIR-021): how it reads,
/// and what keeping the page does, null for a row that is off.
typedef KeepAsTabRow = ({
  String Function(AppLocalizations loc) title,
  String? Function(AppLocalizations loc) note,
  void Function({required String url, required String? title})? keep,
});

/// What the nested screen's overflow menu offers below its top row, in menu
/// order.
enum _NestedMenuAction implements _NestedMenuChoice {
  openBrowser,
  search,
  toggleUrlBar,
  repaint,
  devTools,
}

/// The webview a nested screen runs, for its opener to quiet once the
/// screen pops: the route's future completes while the screen is still in
/// the tree, before the page lets go of the proxy it ran on (PROXY-008).
class NestedScreenWebView {
  WebViewController? Function() _current = () => null;

  /// Load nothing more from the network, stop what it loads, and wait for
  /// the native view's destroy, as a site's own webview does when it leaves
  /// the process-wide rule (`ProcessRoute.leave`); nothing when no webview
  /// was built.
  Future<void> letGo() async {
    final view = _current();
    if (view == null) return;
    await view.quiet();
    await ProcessRoute.untilDestroyed(view.destroyed(), what: 'a nested screen');
  }
}

/// The tab a nested screen was opened over, running as the site the screen
/// runs as, which a navigation into its domain closes the screen into
/// (NESTED-017).
class NestedOpener {
  NestedOpener({required String homeUrl, required this.takeBack})
      : _domain = getNormalizedDomain(homeUrl);

  final String _domain;

  /// Takes [url] for the tab to load once the screen is gone: false when the
  /// tab can no longer load it, and the screen loads it itself.
  final bool Function(String url) takeBack;

  /// Whether [url] is a web page in the tab's domain.
  bool owns(String url) =>
      Host.ofWebUrl(url) != null && getNormalizedDomain(url) == _domain;
}

class InAppWebViewScreen extends StatefulWidget {
  final String url;
  final String? homeTitle;

  /// The opening site's posture, as a nested screen starts from it
  /// ([SitePosture.forNested]). A nested screen has no persisted model, so
  /// the decisions it seeds (capture, DRM) live in this screen's memory only.
  final SitePosture posture;

  /// The site's answers to documents of other origins, which this screen
  /// reads and adds to as the site's own webview does (PERM-002).
  final OriginMemory origins;
  final WebViewHostHooks hooks;
  final bool showUrlBar;

  /// A link here into one of the user's sites, where the site this screen was
  /// opened from has tabs: true when the app takes it as a tab of that site,
  /// and this screen closes (LIR-032). Null for a screen a share opened.
  final bool Function(String url, {required bool hadGesture})? onOpenAsTab;

  /// The "Keep as tab" rows the menu offers for the page at a URL
  /// (LIR-021). Null for a screen a share opened and under a locked kiosk
  /// shell (KIOSK-002), which have no tab to keep it under.
  final List<KeepAsTabRow> Function(String url)? keepAsTab;

  /// The tab this screen was opened over (NESTED-017). Null for a screen a
  /// share opened, and for one that runs as another site than that tab (a
  /// routed screen, LIR-015), whose links into the tab's domain go as LIR-032
  /// sends them.
  final NestedOpener? opener;

  /// What the site on screen was running as when this screen opened, for
  /// the site info sheet. Null for a screen a share opened.
  final String? openedFrom;
  /// Invoked when the user toggles the URL bar from this nested screen's
  /// popup menu. Threaded back to `_WebSpacePageState` so the change
  /// updates the same global preference shown in the parent menu.
  final Future<void> Function({required bool show})? onShowUrlBarChanged;

  /// What its opener quiets once this screen pops.
  final NestedScreenWebView webView;

  InAppWebViewScreen({
    required this.url,
    required SitePosture posture,
    required this.origins,
    required this.hooks,
    required this.webView,
    this.homeTitle,
    this.showUrlBar = false,
    this.onOpenAsTab,
    this.keepAsTab,
    this.opener,
    this.openedFrom,
    this.onShowUrlBarChanged,
  }) : posture = posture.forNested();

  @override
  _InAppWebViewScreenState createState() => _InAppWebViewScreenState();
}

class _InAppWebViewScreenState extends State<InAppWebViewScreen>
    with WidgetsBindingObserver, RouteAware
    implements SurfaceHost, ShortcutScreen {
  WebViewController? _controller;
  late final _keys = KeyboardShortcuts(this);
  final _urlBar = GlobalKey<UrlBarState>();
  late String _currentUrl;
  late final PullToRefreshGate? _pullToRefreshGate;

  /// A nested screen is the visible webview for as long as it is mounted; a
  /// route pushed above it (the popup itself included) must not read as
  /// backgrounded, or a burst would stop coalescing onto that one popup.
  late final GrantStore _grants = InMemoryGrantStore(
    widget.posture.media,
    prompter: widget.hooks.media,
    isSiteActive: () => mounted,
    origins: widget.origins,
  );

  /// Cached InAppWebView widget. Built once in initState and reused on
  /// every build() so setState calls (URL bar updates, find results,
  /// FindToolbar visibility) don't reconstruct the WebView Widget.
  ///
  /// Why this matters: each WebViewFactory.createWebView call returns a
  /// fresh InAppWebView Widget. Even with key=null Flutter's element
  /// matching has been observed to recreate the underlying State on
  /// some Android System WebView builds when the parent Column's
  /// children list churns (FindToolbar appearing/disappearing). State
  /// recreation tears down the platform view and creates a new one,
  /// which triggers a fresh onWebViewCreated and interceptor attach. That
  /// platform-view churn, mid-page-load, has been the trigger for
  /// `partition_alloc_support.cc:770 dangling raw_ptr` SIGTRAPs on
  /// Chrome_IOThread. Stabilizing the Widget reference removes the
  /// source of churn.
  /// Null while the site's proxy is `ProxyType.TOR` and the runtime has not
  /// yet reached [TorUp]. Constructing the InAppWebView here against a null
  /// proxy binding would leave its WKWebsiteDataStore with no proxy for the
  /// life of the widget (TOR-008), so we defer construction until the SOCKS
  /// endpoint is real. The subscription in [_torStatusSub] flips this in.
  Widget? _webView;
  StreamSubscription<TorStatus>? _torStatusSub;

  bool _isFindVisible = false;
  late bool _showUrlBar;
  FindMatchesResult findMatches = FindMatchesResult();

  /// Transient load state for the AppBar progress bar, mirroring the main
  /// screen's `WebViewModel.isLoading` / `loadingProgress`.
  bool _isLoading = false;
  int _loadingProgress = 0;

  /// Async swipe gestures (iOS edge swipe) can re-enter
  /// `onPopInvokedWithResult` while the previous invocation is still awaiting
  /// `goBack()` / URL diff, which would double-pop the route or fire
  /// `goBack()` twice.
  final _backGuard = ReentryGuard();

  /// The navigation this screen refused because the app could not establish
  /// that it would go through the site's proxy (LEAK-010), or because it named
  /// an overlay network's host and the site has none (LEAK-016).
  BlockedNavigation? _blockedNavigation;

  /// Same-domain gesture timestamp feeding `NavigationDecisionEngine`'s
  /// 10s propagation window, mirroring the parent webview's closure state.
  DateTime? _lastSameDomainGestureTime;

  /// A link was handed to [InAppWebViewScreen.onOpenAsTab] or back to
  /// [InAppWebViewScreen.opener] and this screen is closing: nothing else
  /// loads or is handed over.
  bool _handedOff = false;

  void _closeHandedOff() {
    _handedOff = true;
    Navigator.of(context).pop();
  }

  /// This screen's own surface: the main page's repaint cannot reach it,
  /// since that toggles an inset around an IndexedStack under this route
  /// (BUG-001 gap #1).
  late final SurfaceRepaintController _surface = SurfaceRepaintController(
    this,
    repaints: hostIsAndroid,
    traceSuffix: '-nested',
  );

  @override
  void rebuild() {
    if (mounted) setState(() {});
  }

  /// Recovery state for a load the OS stranded while the app was backgrounded
  /// (PAUSE-022). The nested screen is as exposed as the main page: it is the
  /// visible webview when the user switches away mid-navigation.
  final ResumeReloadEngine _resumeReload = ResumeReloadEngine();
  bool _isRetryingIncompleteLoad = false;

  /// Bumped on renderer-gone recovery (BUG-002 gap #1). Wraps the webview in a
  /// `KeyedSubtree` whose changing key remounts a fresh `InAppWebView` — the
  /// nested analog of the main screen's destroy-and-rebuild. Recovery reloads
  /// at the nested entry URL (`widget.url`); in-nested navigation is lost, but
  /// that beats a permanent black screen.
  int _rendererGen = 0;

  /// DevTools host for this nested webview. Captures console output and
  /// tracks the current URL/controller so the user can open Developer
  /// Tools (Console + JS eval + HTML export + app logs) from the popup
  /// menu just like on the parent site.
  late final NestedDevToolsHost _devToolsHost;

  @override
  void initState() {
    super.initState();
    widget.webView._current = () => _controller;
    WidgetsBinding.instance.addObserver(this);
    _currentUrl = widget.url;
    _showUrlBar = widget.showUrlBar;
    _devToolsHost = NestedDevToolsHost(
      name: widget.homeTitle ?? extractDomain(widget.url),
      siteId: widget.posture.siteId,
      currentUrl: widget.url,
    );
    _pullToRefreshGate =
        PullToRefreshGate.forHost(onRefresh: _reloadAndRepaint);
    _keys.start();
    // Defer InAppWebView construction while Tor is not up (TOR-008). Building
    // it here binds its WKWebsiteDataStore to a null proxy for the widget's
    // lifetime, so a later Up transition would leak — the nested twin of the
    // gate in WebViewModel.getWebView.
    if (waitsForTor(
      widget.posture.container.proxy,
      torUp: TorService.instance.status.isUp,
    )) {
      _torStatusSub = TorService.instance.statusStream.listen((s) {
        if (s is TorUp && _webView == null && mounted) {
          setState(() => _webView = _createNestedInappWebView());
        }
      });
      unawaited(TorService.instance.maybeStart(TorNestedHolder(widget.posture.siteId)));
    } else {
      _webView = _createNestedInappWebView();
    }
  }

  /// Extracted so [initState] can defer the call under Tor. All state it
  /// closes over is either on [widget] or on `this`; no locals from
  /// `initState`.
  Widget _createNestedInappWebView() {
    final p = widget.posture;
    final blockedCookies = p.blocking.blockedCookies;
    final navigationBoundary = NavigationBoundary(
        homeUrl: widget.url,
        initialUrl: widget.url,
        onion: p.container.onion?.endpoint);
    return WebViewFactory.createWebView(
      config: WebViewConfig(
        posture: p,
        hooks: widget.hooks,
        initialUrl: widget.url,
        cacheFirst: false,
        navigationBoundary: navigationBoundary,
        // BUG-002 gap #1: the OS can kill this nested webview's renderer
        // (memory reclaim while backgrounded, or a page-induced crash),
        // leaving a dead black surface. Destroy-and-rebuild on the event,
        // mirroring the page's rendererGone.
        onRendererGone: _handleRendererGone,
        // Ungated, unlike the commit-settled trigger below: this fires when
        // the WebView has pixels, and the 15s commit window can close before
        // a slow renderer produces any (BUG-001 gap #18).
        onPageCommitVisible: () => _surface.nudge('page-commit-visible'),
        onUnproxiedNavigationBlocked: (blocked) {
          if (!mounted) return;
          setState(() => _blockedNavigation = blocked);
        },
        grants: _grants,
        // Only wired when the opening site actually blocks cookies: an
        // always-on reader would add a jar round-trip to every load here.
        onCookiesChanged: blockedCookies.isEmpty
            ? null
            : (cookies) => widget.hooks.removeBlockedCookies(
                  cookies
                      .where((c) => matchesBlockedCookie(blockedCookies,
                          name: c.name, domain: c.domain))
                      .toList(),
                  controller: _controller,
                  url: Uri.parse(_currentUrl),
                ),
        pullToRefreshGate: _pullToRefreshGate,
        onUrlChanged: (url) {
          _devToolsHost.currentUrl = url;
          if (mounted) setState(() => _currentUrl = url);
        },
        onReloadIssued: () {
          _surface.armCommitLatch();
          _surface.nudge('reload');
        },
        onMainFrameLoad: _resumeReload.noteLoad,
        onLoadingChanged: ({required loading}) {
          if (!mounted || _isLoading == loading) return;
          setState(() {
            _isLoading = loading;
            if (loading) _loadingProgress = 0;
          });
          // The reloaded document commits onto the surface here, which is
          // where the repaint has to land (PAUSE-021).
          if (!loading) _surface.loadSettled();
        },
        onProgressChanged: (progress) {
          if (!mounted || _loadingProgress == progress) return;
          setState(() => _loadingProgress = progress);
        },
        onConsoleMessage: _devToolsHost.console.append,
        onFindResult: (activeMatch, {required totalMatches}) {
          if (!mounted) return;
          setState(() {
            findMatches.activeMatchOrdinal = activeMatch;
            findMatches.numberOfMatches = totalMatches;
          });
        },
        // Same decision engine as the parent webview, judged against the
        // page shown here (NESTED-009 for the external-link mode, NESTED-004
        // for gesture-less hops). A hop into the tab this screen was opened
        // over closes it into that tab first (NESTED-017). A nested screen
        // has nowhere further to nest, so `blockOpenNested` navigates in
        // place, unless the link is one of the user's sites and goes back as
        // a tab (LIR-032).
        shouldOverrideUrlLoading: (url,
            {required hasGesture, required frame, required replayable}) {
          final result = NavigationDecisionEngine
              .decideShouldOverrideUrlLoading(
            targetUrl: url,
            initUrl: _currentUrl,
            boundary: navigationBoundary,
            hasGesture: hasGesture,
            frame: frame,
            isSiteActive: mounted,
            lastSameDomainGestureTime: _lastSameDomainGestureTime,
            now: DateTime.now(),
            externalLinkMode: p.page.externalLinks,
          );
          _lastSameDomainGestureTime = result.gestureUpdate
              .applyTo(_lastSameDomainGestureTime, now: DateTime.now());
          if (_handedOff) return false;
          final opener = widget.opener;
          final landing = NavigationDecisionEngine.nestedLanding(
            intoOpener: opener?.owns(url) ?? false,
            frame: frame,
            replayable: replayable,
            onTop: mounted && (ModalRoute.of(context)?.isCurrent ?? false),
          );
          switch (NavigationDecisionEngine.stepFor(result.decision,
              returnsToOwner: false, landing: landing)) {
            case NavigationStep.loadHere:
              return true;
            case NavigationStep.drop:
              return false;
            case NavigationStep.returnToOwner:
              if (opener == null || !opener.takeBack(url)) return true;
              _closeHandedOff();
              return false;
            case NavigationStep.route:
              break;
          }
          switch (result.decision) {
            case NavigationDecision.allow:
              return true;
            case NavigationDecision.blockOpenNested:
              if (mounted &&
                  (widget.onOpenAsTab
                          ?.call(url, hadGesture: result.hadGesture) ??
                      false)) {
                _closeHandedOff();
                return false;
              }
              return true;
            case NavigationDecision.blockSilent:
            case NavigationDecision.blockSuppressed:
              return false;
            case NavigationDecision.blockOpenExternal:
              unawaited(widget.hooks.openInBrowser(url));
              return false;
            case NavigationDecision.blockOutbound:
              if (result.hadGesture) showExternalLinkBlocked(url);
              return false;
          }
        },
        passkeys: PasskeyAccess.forHost(
          enabled: p.container.passkeys,
          isOnScreen: () =>
              mounted && (ModalRoute.of(context)?.isCurrent ?? false),
        ),
      ),
      onControllerCreated: (controller) {
        _controller = controller;
        _devToolsHost.controller = controller;
        // This screen always mounts a brand-new hybrid-composition
        // SurfaceView, which shows its white default fill until something
        // paints it — the main page's PAUSE-017 case, which the nested screen
        // never had. Latch the first commit too: the entry URL is remote, so
        // it routinely settles after this nudge drains (PAUSE-025).
        _surface.armCommitLatch();
        _surface.nudge('controller-attach');
        unawaited(controller.evaluateJavascript(PageJs.expirePageCookies.script));
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) surfaceRouteObserver.subscribe(this, route);
  }

  /// An opaque route pushed over this screen (Developer Tools, site settings,
  /// a further nested webview) has popped. The platform view was not
  /// composited while it was covered, so it re-attaches blank here — the
  /// nested counterpart of the main page's route return (PAUSE-024).
  @override
  void didPopNext() {
    _surface.nudge('route-return');
  }

  @override
  void dispose() {
    _keys.dispose();
    _surface.dispose();
    unawaited(_torStatusSub?.cancel());
    if (widget.posture.container.proxy.settings.type == ProxyType.TOR) {
      TorService.instance.release(TorNestedHolder(widget.posture.siteId));
    }
    surfaceRouteObserver.unsubscribe(this);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeTextScaleFactor() {
    unawaited(_controller?.setTextZoom(WebViewFactory.systemTextZoomPercent()));
  }

  @override
  void didChangePlatformBrightness() {
    unawaited(
        _controller?.setThemePreference(toldScheme(widget.posture.page.theme)));
  }

  /// This screen runs as the site that opened it, or as the one outbound
  /// routing picked (LIR-015); the sheet says which, and which container it
  /// binds, by the rule the factory bound it with.
  void _showSiteInfo() {
    final p = widget.posture;
    unawaited(showSiteInfoSheet(
      context,
      info: SiteInfo(
        siteName: widget.homeTitle ?? extractDomain(widget.url),
        openedFrom: widget.openedFrom,
        pageUrl: _currentUrl,
        containerId: p.container.containerId,
        incognito: p.container.incognito,
        proxy: PlatformInfo.isProxySupported ? p.container.proxy.settings : null,
        siteId: p.siteId,
      ),
    ));
  }

  void _toggleFind() => setState(() => _isFindVisible = !_isFindVisible);

  @override
  bool get onTop => mounted && (ModalRoute.isCurrentOf(context) ?? false);

  /// This screen's own reload, find, URL bar and back (NAV-014); Ctrl/Cmd-W
  /// closes it, as its app bar's back arrow does. Tabs and sites are the
  /// page's, behind it.
  @override
  bool answerShortcut(KeyboardShortcut shortcut) {
    switch (shortcut) {
      case ReloadPage():
        unawaited(_reloadAndRepaint());
      case FindInPage():
        _toggleFind();
      case FocusUrlBar():
        final bar = _urlBar.currentState;
        if (bar == null) return false;
        bar.edit();
      case LeavePage():
        final bar = _urlBar.currentState;
        if (bar != null) {
          bar.edit();
        } else if (!LeavePage.toFirstControl(context)) {
          return false;
        }
      case GoBack():
        // The back gesture's own path: the page's history, then the screen
        // at its start (NAV-008).
        unawaited(Navigator.of(context).maybePop());
      case GoForward():
        unawaited(_goForwardAndRepaint());
      case CloseActiveTab():
        Navigator.of(context).pop();
      case QuitApp():
        unawaited(DesktopWindow.instance.quit());
      case OpenNewTab() ||
          ReopenClosedTab() ||
          NextSite() ||
          PreviousSite() ||
          SiteAt() ||
          LastSite() ||
          ToggleSidebar():
        return false;
    }
    return true;
  }

  Future<void> _goBackAndRepaint(WebViewController controller) async {
    await controller.goBack();
    _surface.nudge('back');
  }

  /// The menu's top row, the site menu's own buttons for this screen's page:
  /// Back walks its history only, the system back gesture closes the screen
  /// at its start.
  SiteMenuNav get _menuNav => (
        back: () => unawaited(_goBackIfPossible()),
        home: null,
        share: () => unawaited(_share()),
        reload: () => unawaited(_reloadAndRepaint()),
        stop: () => unawaited(_controller?.stopLoading()),
        backInNewTab: null,
        duplicateTab: null,
      );

  Future<void> _goBackIfPossible() async {
    final controller = _controller;
    if (controller == null || !await controller.canGoBack()) return;
    await _goBackAndRepaint(controller);
  }

  Future<void> _share() async {
    final url = await _controller?.getUrl();
    if (url == null) return;
    unawaited(SharePlus.instance
        .share(ShareParams(uri: Uri.parse(url.toString()))));
  }

  /// One step forward where the page has one (NAV-014), recomposited as
  /// [_goBackAndRepaint] is.
  Future<void> _goForwardAndRepaint() async {
    final controller = _controller;
    if (controller == null || !await controller.canGoForward()) return;
    await controller.goForward();
    _surface.nudge('forward');
  }

  /// User asked for a repaint from the menu (PAUSE-028). Nested counterpart of
  /// `_WebSpacePageState._repaintCurrentSurface`, without the renderer probe:
  /// this screen recreates nothing, so a dead renderer here is the user's cue
  /// to leave and re-open the link.
  void _repaintCurrentSurface() => _surface.nudge('manual');

  /// Reload funnel for the nested webview, mirroring
  /// `WebViewModel.reloadAndRepaint`. A reload drops the painted frame and
  /// recommits it later, leaving the Android surface blank in between with no
  /// relayout to clear it (BUG-001 / PAUSE-021). Nudge now for a fast
  /// recommit; the latch makes the settled load nudge again for a slow one.
  Future<void> _reloadAndRepaint() async {
    final controller = _controller;
    if (controller == null) return;
    _surface.armCommitLatch();
    _surface.nudge('reload');
    await controller.reload();
  }

  /// Nested counterpart of `_WebSpacePageState._retryIncompleteLoadOnResume`
  /// (PAUSE-022): re-issue a load the OS stranded while the app was in the
  /// background. Loads the URL explicitly rather than reloading — the webview
  /// may be sitting on an error page or on the previous document — and reports
  /// through the same repaint latch as a real reload.
  Future<void> _retryIncompleteLoadOnResume() async {
    if (_isRetryingIncompleteLoad) return;
    _isRetryingIncompleteLoad = true;
    try {
      for (var i = 0; i < ResumeReloadEngine.maxAttempts; i++) {
        var plan = _resumeReload.planRetry();
        if (plan.action == ResumeRetryAction.waitAndReplan) {
          await Future.delayed(plan.delay);
          if (!mounted || _controller == null) return;
          _resumeReload.noteStallGraceElapsed();
          plan = _resumeReload.planRetry();
        }
        if (plan.action != ResumeRetryAction.retryNow) return;
        if (!await ConnectivityService.instance.isOnline()) return;
        final controller = _controller;
        if (!mounted || controller == null) return;
        _resumeReload.noteRetryIssued();
        _surface.armCommitLatch();
        _surface.nudge('resume-reissue');
        await controller.loadUrl(plan.url!);
        await Future.delayed(ResumeReloadEngine.retryBackoff);
        if (!mounted || _controller == null) return;
      }
    } finally {
      _isRetryingIncompleteLoad = false;
    }
  }

  /// Destroy-and-rebuild this nested webview after its renderer process is gone
  /// (BUG-002 gap #1). Bumping `_rendererGen` remounts a fresh `InAppWebView`;
  /// the dead controller is dropped (a fresh one arrives via onControllerCreated).
  void _handleRendererGone({required bool didCrash}) {
    if (!mounted) return;
    LogTag.webView.warning(
        'Nested renderer gone (siteId: ${widget.posture.siteId}, didCrash: $didCrash) — recreating');
    setState(() {
      _controller = null;
      _rendererGen++;
    });
  }

  /// Proactive probe (PAUSE-014) for the nested screen: the renderer can be
  /// killed while offscreen without firing the termination event, so on resume
  /// read `offsetHeight` and recreate if the process is gone.
  Future<void> _probeNestedRenderer() async {
    final controller = _controller;
    if (controller == null) return;
    final gone = await _surface.rendererGone(controller,
        trigger: 'resume', siteId: widget.posture.siteId);
    if (gone && identical(_controller, controller)) {
      _handleRendererGone(didCrash: false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _resumeReload.noteAppBackgrounded();
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_probeNestedRenderer());
      // A warm start destroys and re-creates this screen's SurfaceView exactly
      // as it does the main page's, and the main page's nudge cannot reach it:
      // that one toggles the inset around an IndexedStack sitting under this
      // route. Same two-part fix as PAUSE-020 — a tail nudge now, plus a
      // re-nudge on the attach signal for a surface that comes back later.
      _surface.openResumeWindow();
      _surface.nudge('resume');
      unawaited(_retryIncompleteLoadOnResume());
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    _surface.metricsChanged();
  }

  Future<void> launchExternalUrl(String url) async {
    final loc = AppLocalizations.of(context);
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else if (mounted) {
      ScaffoldMessenger.of(context).toast(loc.inappBrowserCouldNotLaunch(url));
    }
  }

  /// Icon, label and desktop key (NAV-014) of [action] in the overflow menu,
  /// or null where the menu does not offer it.
  (IconData, String, String?)? _menuEntry(
    _NestedMenuAction action, {
    required AppLocalizations loc,
    required MaterialLocalizations names,
  }) =>
      switch (action) {
        _NestedMenuAction.openBrowser =>
          (Icons.link, loc.inappBrowserMenuOpenInBrowser, null),
        _NestedMenuAction.search => (
            Icons.search,
            loc.inappBrowserMenuFind,
            shortcutLabel<FindInPage>(names),
          ),
        _NestedMenuAction.toggleUrlBar => _showUrlBar
            ? (Icons.visibility_off, loc.inappBrowserMenuHideUrlBar, null)
            : (Icons.visibility, loc.inappBrowserMenuShowUrlBar, null),
        // Manual escape hatch for the recurring Android blank surface
        // (BUG-001 / PAUSE-028). Android-only, where the nudge is not a
        // no-op, and behind developer mode: it is a diagnostic, not something
        // to meet by accident.
        _NestedMenuAction.repaint =>
          hostIsAndroid && DeveloperModeService.instance.enabled
              ? (Icons.format_paint, loc.commonRepaintScreen, null)
              : null,
        _NestedMenuAction.devTools =>
          (Icons.developer_mode, loc.inappBrowserMenuDeveloperTools, null),
      };

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return PopScope(
      // Always intercept so we can try goBack() in the nested webview's own
      // history before letting the route pop. Mirrors NAV-002 (main app):
      // Android trusts canGoBack() directly (Chromium reports pushState
      // correctly, and URL-diff false-positives on slow back navigations).
      // iOS/macOS attempt goBack() unconditionally and decide via URL
      // comparison since WKWebView's canGoBack() lies for pushState SPAs.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        // Capture navigator before any awaits so we don't touch BuildContext
        // across async gaps after the route may have been disposed.
        final navigator = Navigator.of(context);
        await _backGuard.run(() async {
          final controller = _controller;
          if (controller == null) {
            if (mounted) navigator.pop();
            return;
          }
          switch (await stepBack(controller,
              trustsCanGoBack: hostIsAndroid,
              goBack: () => _goBackAndRepaint(controller),
              live: () => mounted)) {
            case BackStep.moved:
              LogTag.navigation.debug('Nested back gesture: navigated back');
            case BackStep.atStart:
              LogTag.navigation.debug(
                  'Nested back gesture: no history, exiting nested');
              navigator.pop();
            case BackStep.abandoned:
              break;
          }
        });
      },
      child: Scaffold(
      appBar: AppBar(
        bottom: PageLoadBar(loading: _isLoading, progress: _loadingProgress),
        // Custom back button that bypasses PopScope by calling
        // Navigator.pop directly (vs maybePop), so the AppBar back
        // arrow always closes the nested screen. Only the system back
        // gesture (iOS edge swipe / Android back) routes through
        // PopScope and walks the nested webview's history first.
        leading: IconButton(
          icon: const BackButtonIcon(),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(widget.homeTitle ?? loc.inappBrowserDefaultTitle),
        actions: [
          const DownloadButton(),
          PopupMenuButton<_NestedMenuChoice>(
            itemBuilder: (menuContext) => [
              siteMenuNavRow(menuContext, nav: _menuNav, loading: _isLoading),
              PopupMenuDivider(),
              for (final row in widget.keepAsTab?.call(_currentUrl) ??
                  const <KeepAsTabRow>[])
                PopupMenuItem(
                  value: _KeepAs(row),
                  enabled: row.keep != null,
                  child: Row(
                    children: [
                      Icon(Icons.tab),
                      SizedBox(width: 8),
                      Flexible(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(row.title(loc)),
                            if (row.note(loc) case final note?)
                              Text(note,
                                  style: Theme.of(menuContext)
                                      .textTheme
                                      .bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              for (final action in _NestedMenuAction.values)
                if (_menuEntry(action,
                        loc: loc, names: MaterialLocalizations.of(menuContext))
                    case (final icon, final label, final keys))
                  PopupMenuItem(
                    value: action,
                    child: Row(
                      children: [
                        Icon(icon),
                        SizedBox(width: 8),
                        Text(label),
                        if (keys != null) ...[
                          const Spacer(),
                          SizedBox(width: 24),
                          ShortcutKeys(keys),
                        ],
                      ],
                    ),
                  ),
            ],
            onSelected: (action) async {
              switch (action) {
                case _KeepAs(:final row):
                  final keep = row.keep;
                  if (keep == null) return;
                  final title = await _controller?.getTitle();
                  if (!mounted || _handedOff) return;
                  keep(url: _currentUrl, title: title);
                  _closeHandedOff();
                case _NestedMenuAction.repaint:
                  _repaintCurrentSurface();
                case _NestedMenuAction.openBrowser:
                  final url = await _controller?.getUrl();
                  if (url == null) return;
                  unawaited(launchExternalUrl(url.toString()));
                  if (mounted) Navigator.pop(context);
                case _NestedMenuAction.search:
                  _toggleFind();
                case _NestedMenuAction.toggleUrlBar:
                  setState(() => _showUrlBar = !_showUrlBar);
                  await widget.onShowUrlBarChanged?.call(show: _showUrlBar);
                case _NestedMenuAction.devTools:
                  unawaited(Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => DevToolsScreen(
                        host: _devToolsHost,
                        isolation: widget.hooks.isolation(),
                      ),
                    ),
                  ));
              }
            },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_isFindVisible && _controller != null)
            FindToolbar(
              webViewController: _controller,
              matches: findMatches,
              onClose: _toggleFind,
            ),
          // The repaint inset (BUG-001 gap #1); zero in steady state.
          Expanded(
            child: Padding(
              key: const ValueKey(kNestedWebViewSlotKey),
              padding: EdgeInsets.only(bottom: _surface.bottomInset),
              // KeyedSubtree key bumped by _handleRendererGone remounts a fresh
              // InAppWebView after a renderer death (BUG-002 gap #1).
              child: KeyedSubtree(
                key: ValueKey(_rendererGen),
                // Always the same Stack, for the reason the root surface
                // gives: swapping the child at this slot would unmount the
                // platform view under the interstitial (LEAK-010).
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _webView ?? const TorBootstrapPlaceholder(),
                    if (_blockedNavigation != null)
                      Positioned.fill(
                        child: UnproxiedNavigationBlock(
                          siteName:
                              widget.homeTitle ?? extractDomain(_currentUrl),
                          blocked: _blockedNavigation!,
                          onGoBack: () =>
                              setState(() => _blockedNavigation = null),
                          onOpenProxySettings: () => widget.hooks
                              .openSiteSettings(widget.posture.siteId),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (_showUrlBar)
            SafeArea(
              top: false,
              child: UrlBar(
                key: _urlBar,
                currentUrl: _currentUrl,
                onSiteInfo: _showSiteInfo,
                onUrlSubmitted: (url) {
                  unawaited(_controller?.loadUrl(url));
                },
              ),
            ),
        ],
      ),
      ),
    );
  }
}
