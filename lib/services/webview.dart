import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'package:webspace/services/link_new_tab_click.dart';
import 'package:webspace/services/container_names.dart';
import 'package:webspace/platform/host_platform.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/block_decision.dart';
import 'package:webspace/services/clearurl_engine.dart';
import 'package:webspace/services/clearurl_service.dart';
import 'package:webspace/services/live_swap.dart';
import 'package:webspace/services/host_user_agent.dart';
import 'package:webspace/services/https_upgrade_engine.dart';
import 'package:webspace/services/letterbox.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/proxy_coverage_engine.dart';
import 'package:webspace/services/proxy_router_service.dart';
import 'package:webspace/services/url_host.dart';
import 'package:webspace/services/resume_reload_engine.dart';
import 'package:webspace/services/connectivity_service.dart';
import 'package:webspace/services/content_blocker_service.dart';
import 'package:webspace/services/camera_permission_service.dart';
import 'package:webspace/services/capture_permission_engine.dart';
import 'package:webspace/services/passkey_engine.dart';
import 'package:webspace/services/passkey_native.dart';
import 'package:webspace/services/screen_share.dart';
import 'package:webspace/services/user_agent_metadata_builder.dart';
import 'package:webspace/services/view_key.dart';
import 'package:webspace/services/block_stats_engine.dart';
import 'package:webspace/services/block_stats_service.dart';
import 'package:webspace/services/dns_block_service.dart';
import 'package:webspace/services/icon_service.dart'
    show fetchPageIconBytes, fetchPageLinkedBytes;
import 'package:webspace/services/download_url_revert_engine.dart';
import 'package:webspace/services/external_url_engine.dart';
import 'package:webspace/services/ios_universal_link_bypass.dart';
import 'package:webspace/services/web_intercept_native.dart';
import 'package:webspace/services/view_blockers.dart';
import 'package:webspace/services/web_extension_native.dart';
import 'package:webspace/services/icon_link_watcher_shim.dart';
import 'package:webspace/services/navigation_decision_engine.dart';
import 'package:webspace/services/navigation_action_reading.dart';
import 'package:webspace/services/opensearch_engine.dart';
import 'package:webspace/services/search_link_watcher_shim.dart';
import 'package:webspace/services/theme_color_watcher_shim.dart';
import 'package:webspace/services/site_icon_engine.dart';
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/services/site_icon_fetcher.dart';
import 'package:webspace/services/site_icon_native.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/services/cookie_manager.dart';
import 'package:webspace/services/launch_timeline.dart';
import 'package:webspace/services/localcdn_service.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/settings/site_permission_state.dart';
import 'package:webspace/services/surface_nudge_scope.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/services/blocker_follow.dart';
import 'package:webspace/services/webview_proxy.dart';
import 'package:webspace/services/http_auth_challenge.dart';
import 'package:webspace/services/webview_blocking.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/services/file_import_document.dart';
import 'package:webspace/services/frame_origin.dart';
import 'package:webspace/services/webview_tls.dart';
import 'package:webspace/services/kept_downloads.dart';
import 'package:webspace/services/webview_downloads.dart';
import 'package:webspace/services/page_scripts.dart';
import 'package:webspace/services/page_backdrop.dart';
import 'package:webspace/services/theme_color_scheme_shim.dart';
import 'package:webspace/services/page_phase.dart';
import 'package:webspace/services/page_handlers.dart';
import 'package:webspace/services/page_focus.dart';
import 'package:webspace/services/route_cover.dart';
import 'package:webspace/services/popup_webview.dart';
import 'package:webspace/services/page_js.dart';
import 'package:webspace/services/reduced_motion.dart';
import 'package:webspace/services/wpe_version.dart';
import 'package:webspace/services/store_binding.dart';

export 'package:webspace/services/store_binding.dart';

class WebViewFactory {
  /// How Android draws a webview (PAUSE-032). True is hybrid composition:
  /// the WebView sits in the Android view hierarchy and Flutter draws into
  /// image views around it, where a surface can reattach without a paint and
  /// stay blank white (BUG-001). False is texture layer hybrid composition,
  /// where the page renders into a texture Flutter composites in its own
  /// frame; it is an experimental feature (DEVTOOLS-011).
  ///
  /// Decided by main before any webview exists, and never changed after, so
  /// every webview in a process runs the same mode: a read before it is
  /// decided, or a second decision that differs, is an error. Held here
  /// rather than handed down because three settings builders in three layers
  /// read it. The fork's `setSettings` replaces the native settings
  /// wholesale and the Dart settings class defaults this field to true, so
  /// every `InAppWebViewSettings` the app builds must carry it or a settings
  /// update flips a texture webview's native input and selection code to
  /// hybrid behaviour.
  static bool get hybridComposition =>
      _hybridComposition ??
      (throw StateError('a webview built before main decided its composition'));
  static set hybridComposition(bool hybrid) {
    assert(_hybridComposition == null || _hybridComposition == hybrid,
        'one composition mode per process (PAUSE-032)');
    _hybridComposition = hybrid;
  }

  static bool? _hybridComposition;

  /// One per process, shared by root and nested webviews: a host that answered
  /// an upgrade with a failure in one must not be probed again by the other
  /// (HTTPS-002).
  static final HttpsUpgradeEngine httpsUpgrade = HttpsUpgradeEngine();

  /// System font scale → webview text zoom percent. Tracks the OS-level
  /// "font size" accessibility setting so web content matches the size
  /// users see in their system browser.
  static int systemTextZoomPercent() {
    final scale = WidgetsBinding.instance.platformDispatcher.textScaleFactor;
    return (scale * 100).round();
  }

  /// The view's CSS-pixel width in each orientation, `(portrait,
  /// landscape)`. The page-zoom shim pins the layout viewport against
  /// these because everything reachable from the page is either spoofed
  /// (`screen.*`, by the anti-fingerprinting shim) or already moved by the
  /// zoom itself (`innerWidth`). Zero when no view is attached.
  static (double, double) viewExtents() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView ??
        (WidgetsBinding.instance.platformDispatcher.views.isEmpty
            ? null
            : WidgetsBinding.instance.platformDispatcher.views.first);
    if (view == null || view.devicePixelRatio <= 0) return (0, 0);
    final w = view.physicalSize.width / view.devicePixelRatio;
    final h = view.physicalSize.height / view.devicePixelRatio;
    if (w <= 0 || h <= 0) return (0, 0);
    return (math.min(w, h), math.max(w, h));
  }

  /// Runs the iOS Universal Link bypass on a host that is not iOS, so a test
  /// can hold every webview the factory builds to it (IOS-UL-006).
  @visibleForTesting
  static bool? debugUniversalLinkBypass;

  /// Whether a frame may not navigate to [url] at all: an `about:` page
  /// other than the two a captcha iframe needs (CAPTCHA-002, NESTED-002), or
  /// a service-worker iframe (NESTED-003).
  @visibleForTesting
  static bool shouldBlockUrl(String url) {
    // Allow about:blank and about:srcdoc - required for Cloudflare Turnstile
    if (url.startsWith('about:') && url != 'about:blank' && url != 'about:srcdoc') return true;
    if (url.contains('/sw_iframe.html') || url.contains('/blank.html') || url.contains('/service_worker/')) return true;
    return false;
  }

  static const _captchaDomains = [
    'challenges.cloudflare.com',
    'hcaptcha.com',
  ];

  /// Exactly the hosts serving reCAPTCHA: their subdomains include hosts of
  /// uploaded HTML, such as `storage.googleapis.com` (SEC-042).
  static const _recaptchaHosts = {
    'www.google.com', 'google.com', 'www.recaptcha.net', 'recaptcha.net',
    'www.gstatic.com',
  };

  static bool _matchesDomain(String host, {required String domain}) =>
      host == domain || host.endsWith('.$domain');

  /// Whether [host] is the site at [siteUrl] or one of its subdomains, or
  /// the site is a subdomain of it.
  static bool _sameSite(String host, {required String? siteUrl}) {
    final siteHost = siteUrl == null ? '' : (Uri.tryParse(siteUrl)?.host ?? '');
    if (siteHost.isEmpty) return false;
    return _matchesDomain(host, domain: siteHost) ||
        _matchesDomain(siteHost, domain: host);
  }

  /// A captcha URL loads in place and may open the verification popup, so
  /// the Cloudflare path markers, which any origin can put in a path, count
  /// only on the site's own domain ([siteUrl]); Cloudflare serves the
  /// interstitial from the protected origin itself (CAPTCHA-010).
  static bool isCaptchaChallenge(String url, {String? siteUrl}) {
    final uri = Uri.tryParse(url);
    if (uri == null) return false;
    final host = uri.host;
    if (host.isEmpty) return false;
    // Exact captcha domains (hcaptcha, Cloudflare challenges, which is also
    // where the Turnstile widget iframe is served from).
    if (_captchaDomains.any((d) => _matchesDomain(host, domain: d))) {
      return true;
    }
    // Match the PATH only: a substring test on the whole URL let any origin
    // claim a challenge with an attacker-chosen query or fragment
    // (`https://evil.example/x?cf-turnstile`).
    if ((uri.path.contains('/cdn-cgi/challenge-platform') ||
            uri.path.contains('cf-turnstile')) &&
        _sameSite(host, siteUrl: siteUrl)) {
      return true;
    }
    if (uri.path.startsWith('/recaptcha/') &&
        _recaptchaHosts.contains(host.toLowerCase())) {
      return true;
    }
    return false;
  }

  /// The per-site store + proxy binding a WebView must carry, derived from
  /// [config]'s posture alone so a popup binds to the same container and
  /// proxy as the site that opened it.
  static StoreBinding bindingFor(WebViewConfig config) => storeBinding(
      siteId: config.posture.siteId, container: config.posture.container);

  /// [bindingFor] from the site and its posture's container group, for a
  /// caller that has to act on the binding before a WebView's config exists,
  /// or that runs on the site's store with none (an extension's page).
  static StoreBinding storeBinding({
    required SiteId siteId,
    required SiteContainer container,
  }) {
    // Container API binding. Stock flutter_inappwebview's `prepare()`
    // does session-bound ops (addJavascriptInterface,
    // addDocumentStartJavaScript, setAcceptThirdPartyCookies) BEFORE
    // `onWebViewCreated` fires, which locks the WebView to the default
    // store and made our earlier post-hoc-bind approach silently leak
    // across sites. The WebSpace fork's `containerId` field on
    // `InAppWebViewSettings` is read by `prepare()` /
    // `preWKWebViewConfiguration` and binds the WebView to the named
    // container before any session-bound op runs. The posture's
    // container id comes from the restore's isolation, so a platform
    // without containers binds none; no extra Platform gate needed.
    // Archive-tier sites (ARCH-007) pass an opaque
    // [archiveContainerId] derived from `HMAC(archiveKey, "container:" +
    // siteId)`, so directory listings under the native container roots
    // expose neither the cleartext archive siteId nor a count delta
    // that correlates 1:1 with archive contents.
    // iOS/macOS/Linux ignore containerId under incognito: the fork
    // short-circuits to an ephemeral store, so binding nothing is right
    // there. Android has no ephemeral profile at all; the fork's
    // setIncognito only wipes the default jar and disables the cache, and
    // the androidx default Profile is persistent on disk. An unbound
    // incognito or archive-tier site there would share `app_webview/Default`
    // with every other such site and leave its storage behind after the
    // archive closes (ARCH-006/ARCH-007). So Android always binds a named
    // profile and relies on the existing teardown: incognito ids are deleted
    // at startup and archive container ids at close.
    final containerId = container.containerId;

    // Per-site proxy delivery, where the named binding (PROXY-027) puts it on
    // the WebView's own network store rather than process-wide:
    //
    //   iOS 17+ / macOS 14+ — the fork's `preWKWebViewConfiguration` writes
    //     it onto `WKWebsiteDataStore.proxyConfigurations`.
    //   Linux (WPE) — the fork pins it to the container's
    //     `WebKitNetworkSession`, or binds an incognito webview's ephemeral
    //     one, via `webkit_network_session_set_proxy_settings`. Proxies are
    //     per session there, so two sites hold two different proxies at
    //     once.
    //
    // Elsewhere the global `inapp.ProxyController` path runs from
    // `WebViewModel._applyProxySettings` instead, so leave `proxySettings`
    // null and avoid sending a no-op object to the native side.
    final bindsProxyPerSite = ProxyManager.binding == ProxyBinding.perSite;
    // What this site claims, resolved once: a per-site DEFAULT falls through
    // to the app-global outbound proxy, so a site the user has not customized
    // still inherits a global Tor / corporate proxy (PROXY-011).
    final claimedProxy = container.proxy.resolved;
    final effectiveProxy = bindsProxyPerSite ? claimedProxy : null;
    // Router mode wins over the site's own rule: under it every store points
    // at the relay and the per-site choice is made there. Not gated on the
    // site having a proxy, because a store that is not pointed at the relay
    // cannot answer the PROXY-015 probe.
    //
    // Null on Apple unless a parity test opted in: the relay is Android's
    // answer to having one process-wide rule, and an Apple store binds its
    // real upstream itself. See ProxyRouterService.appleRelayEnabled.
    final relayProxy = PlatformInfo.isProxySupported
        ? routerRelayProxyFor(
            siteId: siteId, ownsContainer: containerId != null)
        : null;
    final inappProxy = relayProxy ??
        (effectiveProxy != null && PlatformInfo.isProxySupported
            ? userProxyToInappProxy(effectiveProxy)
            : null);
    // Fail closed: on iOS/macOS/Linux the per-site proxy is bound here via
    // `proxySettings`. If the site expects a non-DEFAULT proxy but the
    // address is malformed (e.g. a hand-edited backup that bypassed UI
    // validation), or the OS is below the `proxyConfigurations` floor,
    // `inappProxy` is null and the webview would otherwise load over the
    // device IP. Blank the initial load instead of leaking.
    final proxyUnavailable = effectiveProxy != null &&
        effectiveProxy.type != ProxyType.DEFAULT &&
        inappProxy == null;
    // The fork keeps a container's proxy until it is cleared by name: a
    // WebView built naming none leaves the previous one in force (PROXY-029).
    final releasesContainerProxy = ProxyManager.containerProxies.mustRelease(
      bindsProxyPerSite: bindsProxyPerSite,
      containerId: containerId,
      siteNamesProxy: effectiveProxy != null,
      boundProxy: inappProxy != null,
      proxyUnavailable: proxyUnavailable,
    );
    return (
      containerId: containerId,
      proxy: inappProxy,
      proxyUnavailable: proxyUnavailable,
      proxyConfigured: claimedProxy.type != ProxyType.DEFAULT,
      relayDown: relayDownFor(claimedProxy),
      releasesContainerProxy: releasesContainerProxy,
    );
  }

  /// Why a webview bound by [binding] must not load [url], or null when it
  /// may. Asked of a first load before the view exists, so a refused one
  /// never leaves the device, and of every load a view without a coverage
  /// gate of its own is given (LEAK-016).
  static Uncovered? refusesLoad(StoreBinding binding,
          {required String url}) =>
      switch (ProxyCoverageEngine.coverageFor(
        binding: ProxyManager.binding,
        proxyConfigured: binding.proxyConfigured,
        relayDown: binding.relayDown,
        destination: Host.inUrl(url),
        isMountNavigation: true,
      )) {
        final Uncovered why => why,
        NotClaimed() || Established() => null,
      };

  /// One passkey ceremony at a time across every webview (PASSKEY-006).
  static final PasskeyCeremonyGate passkeyGate = PasskeyCeremonyGate();

  /// Numbers each passkey request for the log, which names no origin.
  static int passkeyRequests = 0;

  /// The native settings that follow from the site's posture, shared by the
  /// site's webview and the popups it spawns, so a popup is held to the same
  /// identity and Tracking Protection settings as its opener.
  static inapp.InAppWebViewSettings siteSettings(
    StoreBinding binding, {
    required SitePosture posture,
    required int textZoom,
    required bool desktopMode,
  }) {
    final tp = posture.fingerprint.trackingProtection;
    return inapp.InAppWebViewSettings(
      containerId: binding.containerId,
      proxySettings: binding.proxy,
    )
      ..javaScriptEnabled = posture.page.javascript
      ..userAgent = webViewUserAgent(posture.page.userAgent)
      // Sec-CH-UA*/navigator.userAgentData on Android come from a separate
      // metadata object — not the UA string. Without this override the
      // wire-level UA-CH headers contradict the spoofed UA. Silently
      // ignored on iOS/macOS/Linux (no equivalent native API).
      ..userAgentMetadata = buildUserAgentMetadata(posture.page.userAgent)
      // Folded under the Tracking Protection umbrella (Android only; the
      // fork ignores both on iOS/macOS/Linux). When ETP is on: an empty
      // allow-list suppresses the `X-Requested-With: <package>` header for
      // every origin, and Attribution Reporting registration is disabled.
      // When ETP is off, leave the native defaults untouched (null). For the
      // Media Integrity API we keep it enabled-without-app-identity rather than
      // fully disabling it: that preserves legitimate anti-fraud attestation
      // while stripping the app package/signing identity that any origin
      // (including non-DRM trackers) could otherwise read.
      ..requestedWithHeaderOriginAllowList = tp ? const <String>{} : null
      ..attributionRegistrationBehavior =
          tp ? inapp.AttributionBehavior.DISABLED : null
      ..webViewMediaIntegrityApiStatus = tp
          ? inapp.WebViewMediaIntegrityApiStatus.ENABLED_WITHOUT_APP_IDENTITY
          : null
      // ETP-032, iOS 16+ and macOS 13+. Null when off, so a device in Lockdown
      // Mode keeps it for the site.
      ..lockdownModeEnabled = posture.page.lockdownMode ? true : null
      // WEBEXT-016, iOS 18.4+ and macOS 15.4+; the plan says none elsewhere.
      // None on a route not bound yet, which the store does not carry: they
      // would run on the one it carries from before (WEBEXT-021).
      ..webExtensions = binding.routeUnbound
          ? null
          : nativeExtensions(posture.page.extensions)
      // No-op on platforms and providers without the feature.
      ..backForwardCacheEnabled = AppPref.backForwardCacheEnabled.value
      ..thirdPartyCookiesEnabled = posture.container.thirdPartyCookies
      ..incognito = posture.container.incognito
      ..textZoom = textZoom
      ..supportZoom = true
      ..useShouldOverrideUrlLoading = true
      // Required for Cloudflare Turnstile and other challenge systems
      ..domStorageEnabled = true
      ..databaseEnabled = true
      ..javaScriptCanOpenWindowsAutomatically = true
      // Enable browser-level resource caching for offline sub-resource loading
      ..cacheEnabled = true
      // Desktop content mode mirrors the per-site UA: a desktop-shaped UA
      // turns on the plugin's `setDesktopMode(true)` path, which flips
      // useWideViewPort + loadWithOverviewMode + zoom on Android and
      // WKWebpagePreferences.preferredContentMode = .desktop on iOS.
      ..preferredContentMode = desktopMode
          ? inapp.UserPreferredContentMode.DESKTOP
          : inapp.UserPreferredContentMode.RECOMMENDED
      ..isInspectable = kDebugMode
      ..useHybridComposition = WebViewFactory.hybridComposition
      // A11Y-011: WPE pages see prefers-reduced-motion only from this; the
      // other engines read the OS themselves.
      ..disableAnimations = hostIsLinux
          ? wpeDisableAnimations(
              reduced: ReducedMotion.instance.reduced,
              version: WpeVersion.reported,
            )
          : null;
  }

  /// The navigation rule of a webview that is the site but not the site's
  /// own tab: a popup ([PopupWebView.createPopupWebView]) or, with no [popup],
  /// a background check ([HeadlessSiteChecks.openHeadlessCheck]). Every
  /// document passes the site's DNS and content-blocker checks, and the top
  /// document stays on the site's own domain or a host the [popup] allows.
  static inapp.NavigationActionPolicy onSiteNavigationPolicy(
    WebViewConfig config, {
    required inapp.NavigationAction navigationAction,
    required PopupKind? popup,
    bool refusePlainHttp = false,
  }) {
    final url = navigationAction.request.url?.toString() ?? '';
    if (shouldBlockUrl(url)) return inapp.NavigationActionPolicy.CANCEL;
    if (url.startsWith('about:')) return inapp.NavigationActionPolicy.ALLOW;
    final verdict = judgeNavigation(
      config,
      query:
          UrlQuery(url, sourceUrl: config.initialUrl, requestType: 'document'),
    );
    if (verdict is! Allowed) return inapp.NavigationActionPolicy.CANCEL;
    if (navigationAction.isForMainFrame == false) {
      return inapp.NavigationActionPolicy.ALLOW;
    }
    if (refusePlainHttp && url.startsWith('http://')) {
      return inapp.NavigationActionPolicy.CANCEL;
    }
    final host = Uri.tryParse(url)?.host ?? '';
    if (url.startsWith('http') &&
        ((popup?.showsOffSite(url, siteUrl: config.initialUrl) ?? false) ||
            _sameSite(host, siteUrl: config.initialUrl) ||
            config.navigationBoundary?.contains(url) == true)) {
      return inapp.NavigationActionPolicy.ALLOW;
    }
    return inapp.NavigationActionPolicy.CANCEL;
  }

  /// DNT and Sec-GPC on every navigation the app issues, and the site's
  /// language when it has one.
  static Map<String, String> navigationHeaders(WebViewConfig config) => {
        'DNT': '1',
        'Sec-GPC': '1',
        if (config.posture.page.language case final language?)
          'Accept-Language': '$language, *;q=0.5',
      };

  static Widget createWebView({
    required WebViewConfig config,
    required Function(WebViewController) onControllerCreated,
  }) {
    // DNT/Sec-GPC are always-on per
    // the privacy posture of this app — every outbound nav advertises
    // the user's no-tracking preference.
    final headers = navigationHeaders(config);

    // Declare this site's protection-report scope before any block event can
    // be recorded for it. Keyed by siteId, so a nested webview built for the
    // same site re-asserts the same answer rather than flipping it.
    BlockStatsService.instance.setSiteContributes(config.posture.siteId,
        contributes: config.posture.blocking.contributesStats);
    // Cache first (`config.cacheFirst`): the first page comes from the
    // engine's own cache, Android's webview-wide `cacheMode` or the first
    // request's `cachePolicy` on Apple, and once it settles one
    // `controller.reload()` fetches it live. A file:// import renders its
    // stored bytes as `initialData` and never reloads: its URL is a synthetic
    // handle with no fetchable form.
    //
    // The reload-to-live swap is what triggers the chromium
    // `partition_alloc_support.cc:770` dangling-raw_ptr SIGTRAP.
    // That FATAL is gated by the
    // `PartitionAllocUnretainedDanglingPtr` chromium feature flag —
    // enabled on AOSP userdebug builds, disabled in production Stable WebView.
    final binding = bindingFor(config);
    final containerId = binding.containerId;
    final inappProxy = binding.proxy;
    // A first load the site's route cannot carry is a blank page, never a
    // direct one: a proxy it expects but cannot bind (SEC-009), or an overlay
    // name on a route with no proxy, which the interstitial then names
    // (LEAK-016).
    final firstLoadRefused =
        refusesLoad(binding, url: config.initialUrl);
    final blankFirstLoad = binding.proxyUnavailable || firstLoadRefused != null;
    ProxyManager.noteStoreProxy(containerId, proxy: inappProxy);
    final fileImport = FileImportDocument.of(
      initialUrl: config.initialUrl,
      initialHtml: config.initialHtml,
    );
    final isFileImport = fileImport != null;
    // Android restore: suppress every initial-load form (URL + import HTML)
    // so `restoreState` can apply to a pristine history. With this set, the
    // cache-first reload-to-live machinery below also stays off — the
    // onControllerCreated restore handler owns the first navigation instead.
    // A refused first load restores nothing, so it takes the blank page.
    final suppressInitialLoad =
        config.deferInitialLoad && firstLoadRefused == null;
    // A page rendered against a live baseUrl fetches its subresources; never
    // do that for a site whose proxy is not bound (SEC-009).
    final renderInitialData =
        isFileImport && !suppressInitialLoad && !blankFirstLoad;
    final cacheFirst = config.cacheFirst &&
        !isFileImport &&
        !suppressInitialLoad &&
        !blankFirstLoad;
    final navigationBoundary = config.navigationBoundary ??
        NavigationBoundary(
            homeUrl: config.initialUrl,
            initialUrl: config.initialUrl,
            onion: config.posture.container.onion?.endpoint);
    if (renderInitialData) navigationBoundary.useExistingDocument();
    var initialDataPending = renderInitialData;
    var firstPagePending = true;
    var firstPageFailed = false;
    // One-shot: when the cache-first page's first onLoadStop fires, do
    // exactly one controller.reload() to get a live page. Subsequent
    // onLoadStop events (post-reload, or for SPA navigations) leave
    // it false.
    var pendingLiveReload = cacheFirst;
    var inCacheFirst = cacheFirst;
    // The navigations asked as the first load started: WKWebView and WPE
    // report a load the app issued to shouldOverrideUrlLoading too, so the
    // live swap counts only those asked after it.
    int? askedAtFirstLoad;

    final keys = PageKeys.host;
    final page = PageScripts.buildPageScripts(config, own: (keys: keys));
    final httpAuth = httpAuthSessionFor(config);
    final textZoom = page.textZoom;
    final userScripts = page.userScripts;
    final pageFocus = keys == null ? null : PageFocus(keys: keys);
    final siteIcon = config.siteIcon;
    final iconEngine =
        siteIcon == null ? null : SiteIconEngine(siteIcon.siteUrl);
    final iconSource = pageIconSource;
    if (iconEngine != null && iconSource == PageIconSource.webview) {
      unawaited(SiteIconNative.ensureEnabled());
    }
    final siteSearch = config.siteSearch;
    final iconFetcher =
        iconEngine == null || iconSource != PageIconSource.declaredLinks
            ? null
            : SiteIconFetcher(
                fetch: (url, {required documentUrl}) => fetchPageIconBytes(
                  url,
                  documentHost: Uri.tryParse(documentUrl)?.host ?? '',
                  proxy: config.posture.container.proxy,
                  allowed: (target) => pageIconRequestAllowed(config,
                      target: target, documentUrl: documentUrl),
                ),
              );
    final zoomPlan = page.zoomPlan;
    final desktopMode = page.desktopMode;
    final userScriptService = page.userScriptService;

    // Track last URL that triggered onLoadStart, used to distinguish
    // SPA navigations (pushState) from real page loads in onUpdateVisitedHistory.
    String? lastLoadStartUrl;

    // Track the last URL that actually finished loading as a renderable
    // page. Updated via DownloadUrlRevertEngine.updateStable in
    // onLoadStop; consumed by the onDownloadStartRequest revert so the
    // URL bar and persisted currentUrl roll back to the referring page.
    // Initial-load fallback is handled inside the engine.
    String? lastStableUrl;

    // One gate per mounted WebView, because the mounting navigation it tracks
    // is a property of the platform view and not of the site (LEAK-010).
    // Rebuilt in `onWebViewCreated` rather than only here: a remount that
    // reuses this Widget (the renderer-gone `KeyedSubtree` bump) builds a
    // fresh WKWebView, which gets a fresh mounting navigation, and a gate
    // still holding the old view's spent slot would refuse it.
    ProxyCoverageGate freshGate() => ProxyCoverageGate(
          binding: ProxyManager.binding,
          proxyConfigured: binding.proxyConfigured,
          relayDown: binding.relayDown,
          mountUrl: config.initialUrl,
        );
    var coverageGate = freshGate();

    void reportBlocked(BlockedNavigation blocked) {
      LogTag.proxy.warning(
          'Navigation blocked: ${blocked.why.logLabel} for ${blocked.url} '
          '(siteId=${config.posture.siteId})', sensitive: true);
      config.onUnproxiedNavigationBlocked?.call(blocked);
    }

    // Asked of every top-frame load this webview makes after its first: the
    // page's own, and each one the app issues for it, a reissued rewrite
    // among them, since Android does not show those to
    // shouldOverrideUrlLoading. True when it was cancelled, and the
    // interstitial says why (LEAK-010, LEAK-016).
    bool refused(String url) {
      if (!url.startsWith('http')) return false;
      if (coverageGate.evaluate(url) case final Uncovered why) {
        reportBlocked((url: url, why: why));
        return true;
      }
      return false;
    }

    // iOS Universal Link bypass state (per-WebView). Tracks URLs we
    // just cancelled-and-reissued so the second-pass shouldOverrideUrlLoading
    // call (the reissued programmatic load landing here again) doesn't
    // loop. See lib/services/ios_universal_link_bypass.dart.
    final iosUlBypass = IosUniversalLinkBypass();
    final signInPopups = config.posture.page.signInPopups;

    LogTag.dnsBlock.debug(
        'Creating webview: siteId=${config.posture.siteId} dnsLevel=${config.effectiveDnsLevel} hasBlocklist=${DnsBlockService.instance.hasBlocklist} isAndroid=${hostIsAndroid} url=${config.initialUrl} containerId=$containerId proxySettings=${inappProxy != null}',
        sensitive: true);

    final backdrop = PageBackdrop(told: toldScheme(config.posture.page.theme));
    final settings = siteSettings(
      binding,
      posture: config.posture,
      textZoom: textZoom,
      desktopMode: desktopMode,
    )
      ..transparentBackground = backdrop.transparent
      ..navigationGestureBackdropColor = backdrop.swipePane
      // The app's link sheet includes the tab action. On iOS the fork hides
      // WebKit's own link menu for this (-webkit-touch-callout: none on the
      // top document's links), so the long-press hit test reaches us.
      ..disableLongPressContextMenuOnLinks =
          hostIsIOS && config.onLinkLongPress != null
      // Keep the Dart shouldInterceptRequest callback disabled on Android:
      // the native FastSubresourceInterceptor handles DNS blocking and
      // LocalCDN replacement for every sub-resource, whereas the Dart
      // callback only fires for main-document navigations on modern
      // Chromium WebView.
      ..useShouldInterceptRequest = false
      ..useShouldInterceptAjaxRequest = false
      ..useShouldInterceptFetchRequest = false
      ..useOnLoadResource = false
      ..supportMultipleWindows = true
      // The engine then asks only for a window a tap opened (NESTED-014).
      ..javaScriptCanOpenWindowsAutomatically = !signInPopups
      // Android: allow file and content access for Cloudflare Turnstile
      ..allowFileAccess = true
      ..allowContentAccess = true
      // Android's cache first covers the page and everything it loads until
      // the first settle sets it back (`leaveCacheFirst`).
      ..cacheMode = cacheFirst ? inapp.CacheMode.LOAD_CACHE_ELSE_NETWORK : null
      // iOS: play videos inline instead of auto-fullscreen
      ..allowsInlineMediaPlayback = true
      // Allow media to start without a direct tap. Android WebView defaults
      // this to true, which blocks ALL autoplay — including a getUserMedia
      // MediaStream assigned to a `<video autoplay>` (real OR the virtual
      // camera), so a QR-scan page just shows a grey frame. Every real
      // browser plays a camera stream without a gesture; match that. This is
      // Android-WebView-specific: the setting doesn't exist in the Chromium
      // that the desktop test tier drives, which is why the browser test
      // couldn't catch it.
      ..mediaPlaybackRequiresUserGesture = false
      // iOS/macOS: native Safari-style horizontal swipe for back/forward.
      // Only the root site webview opts in (see WebViewConfig.backForwardGestures).
      ..allowsBackForwardNavigationGestures = config.backForwardGestures
      // Required for onDownloadStartRequest to fire when the webview
      // navigates to a downloadable response (Content-Disposition:
      // attachment, or an unrecognized MIME type). Without this, the
      // webview silently drops the navigation and the user sees nothing.
      ..useOnDownloadStart = true
      // CB-020: WebKit content rule lists compiled once and attached by
      // name. The page interceptor stays, for what they cannot carry.
      ..contentRuleListIdentifiers = config.posture.blocking.contentBlock
          ? ContentBlockerService.instance.contentRuleListIdentifiers
          : const [];

    // Android honours the viewport meta's layout width (and thus the page
    // zoom) only when useWideViewPort is on: with it off, Chromium's
    // AdjustForAndroidWebViewQuirks clamps the layout back to device width
    // and resets the scale to 1 below 100%. The shim pairs with this by
    // spelling the width out, which keeps the same quirk's wide-viewport
    // branch (the 980px UA fallback, i.e. every site's desktop layout) out
    // of the path. loadWithOverviewMode must stay off so the WebView
    // respects our `initial-scale` rather than fitting the page to width.
    // Desktop-mode already flips these via preferredContentMode = DESKTOP.
    if (zoomPlan.needsWideViewPort) {
      settings.useWideViewPort = true;
      settings.loadWithOverviewMode = false;
    }

    // Shared between this webview's controller (which issues the pause) and
    // its `onJsAlert` (which has to recognise the pause's own alert).
    final pauseHack = PauseTimersHackState();
    // The webview's own phase, moved by its callbacks: one that reports on a
    // webview whose renderer died or that was disposed does not act, and a
    // load that starts without what the page needs is an assert.
    final phases = PagePhases(
      blocking: config.posture.blocking,
      dnsLevel: () => config.effectiveDnsLevel,
    );
    final grants = config.grants;
    PlatformWebViewController? view;
    ViewKey? shareView;

    // The move onto the site's onion origin (ONION-004), decided here for the
    // first load, which reaches no navigation callback on Android.
    final firstLoad = renderInitialData || suppressInitialLoad || blankFirstLoad
        ? null
        : WebViewFactory.httpsUpgrade.onFirstLoad(config.initialUrl,
            onion: config.posture.container.onion);
    if (firstLoad?.armDeadlineFor case final armed?) {
      final genAtFirstLoad = phases.asked;
      Timer(WebViewFactory.httpsUpgrade.deadlineFor(armed), () {
        final out = WebViewFactory.httpsUpgrade.onDeadline(
          armed,
          generationAtArm: genAtFirstLoad,
          currentGeneration: () => phases.asked,
        );
        if (out.load != null) unawaited(view?.loadUrl(out.load!));
      });
    }
    final initialRequest = (renderInitialData || suppressInitialLoad) ? null : inapp.URLRequest(
      url: inapp.WebUri(
          blankFirstLoad ? 'about:blank' : firstLoad?.load ?? config.initialUrl),
      headers: blankFirstLoad || headers.isEmpty ? null : headers,
      // Apple's cache first, for this request only; Android ignores it and
      // reads `cacheMode`.
      cachePolicy: cacheFirst
          ? inapp.URLRequestCachePolicy.RETURN_CACHE_DATA_ELSE_LOAD
          : null,
    );
    final initialHtmlToRender = renderInitialData ? fileImport.html : null;
    // Android holds the first load until the native interceptor has attached
    // to this view: the fork makes a widget's initial load as it creates the
    // native view, before Dart hears of it, so a load handed to the widget
    // would send its first document's sub-resources past the site's DNS
    // level, the adblock engine and LocalCDN. The wrapped controller holds
    // every other first load (restore, the proxy path) the same way.
    final holdsFirstLoad = WebInterceptNative.isSupported;
    VoidCallback? stopFollowingBlockers;

    final webViewWidget = inapp.InAppWebView(
      initialUrlRequest: holdsFirstLoad ? null : initialRequest,
      initialData: holdsFirstLoad || initialHtmlToRender == null
          ? null
          : inapp.InAppWebViewInitialData(
              data: initialHtmlToRender,
              mimeType: 'text/html',
              encoding: 'utf-8',
              baseUrl: inapp.WebUri(config.initialUrl),
            ),
      pullToRefreshController: config.pullToRefreshGate?.controller,
      initialUserScripts: UnmodifiableListView(userScripts),
      initialSettings: settings,
      // Web permission requests. Two per-site flows route through here:
      //
      // - Protected media (Android only): granting `PROTECTED_MEDIA_ID`
      //   lets the origin run EME license requests (e.g. the Spotify web
      //   player).
      // - Camera: a camera-only request (getUserMedia video, e.g. a banking
      //   site's QR scanner). In `virtual` mode the camera-stream shim
      //   intercepts getUserMedia in JS and this native request never fires,
      //   so reaching here means the shim decided `real` (or is absent) and
      //   called through to the platform. We resolve the decision and grant
      //   only for `real`, additionally ensuring the app-level CAMERA
      //   runtime permission on Android. Requests that bundle the microphone
      //   (iOS/macOS report the single resource CAMERA_AND_MICROPHONE,
      //   Android CAMERA+MICROPHONE) never reach the camera flow.
      // - Microphone: resolved the same way, and granted only for a site the
      //   user allowed that is also the one on screen. Everything else is an
      //   explicit DENY rather than the PROMPT fallback, which iOS/macOS
      //   render as WebKit's own prompt (Android/Linux would deny anyway).
      //   The combined camera+microphone resource cannot be half-granted, so
      //   it needs both decisions to be `real`; the shims normally split such
      //   a request before it reaches here.
      //
      // Screen sharing never reaches here on any platform this app ships, and
      // that is a property to preserve rather than an omission: Android
      // WebView's WebChromeClient has no display-capture resource, WKWebView
      // (iOS/macOS) routes only WKMediaCaptureType camera/microphone through
      // the plugin, and the Linux WPE plugin maps a display-device user-media
      // request to an EMPTY resource list, which it denies natively before
      // Dart is consulted. There is likewise no PermissionResourceType that
      // names a display, so nothing here could single one out even if it
      // arrived; the fallback below would deny it on Android and Linux and
      // hand it to WebKit's own prompt on iOS/macOS. If a fork bump ever adds
      // such a resource type, it must be denied explicitly right here — that
      // is what `test/screen_share_native_denial_test.dart` fails over
      // (SHARE-003).
      //
      // The fallback returns PROMPT for everything else: Android and Linux
      // WPE map any non-GRANT action to deny (their no-handler default),
      // iOS 15+/macOS 12+ show WebKit's own per-site prompt.
      onPermissionRequest: grants == null
          ? null
          : (controller, request) async {
              final wantsProtectedMedia = hostIsAndroid &&
                  request.resources.contains(
                      inapp.PermissionResourceType.PROTECTED_MEDIA_ID);
              if (wantsProtectedMedia) {
                final from = await PageHandlers.requesterAt(controller,
                    config: config, origin: FrameOrigin.ofRequest(request));
                final granted = await grants.protectedContent(from.origin,
                    standing: from.standing);
                return inapp.PermissionResponse(
                  resources: [
                    inapp.PermissionResourceType.PROTECTED_MEDIA_ID
                  ],
                  action: granted
                      ? inapp.PermissionResponseAction.GRANT
                      : inapp.PermissionResponseAction.DENY,
                );
              }
              // Asked lazily: a request the app leaves to the platform needs
              // no origin.
              late final where = PageHandlers.requesterAt(controller,
                  config: config, origin: FrameOrigin.ofRequest(request));
              final cameraAndMicrophone =
                  inapp.PermissionResourceType.CAMERA_AND_MICROPHONE;
              final resources = request.resources;
              final answer = await CapturePermissionEngine.answer((
                camera: resources.contains(inapp.PermissionResourceType.CAMERA) ||
                    resources.contains(cameraAndMicrophone),
                microphone:
                    resources.contains(inapp.PermissionResourceType.MICROPHONE) ||
                        resources.contains(cameraAndMicrophone),
                other: resources.any((r) =>
                    r != inapp.PermissionResourceType.CAMERA &&
                    r != inapp.PermissionResourceType.MICROPHONE &&
                    r != cameraAndMicrophone),
              ), host: (
                opensDevice: (kind) async {
                  final (:origin, :standing) = await where;
                  final grant = await grants.capture(kind,
                      origin: origin, standing: standing);
                  return opensRealDevice(grant.mode.state);
                },
                cameraPermission: CameraPermissionService.ensurePermission,
                microphonePermission:
                    MicrophonePermissionService.ensurePermission,
              ));
              return inapp.PermissionResponse(
                resources: resources,
                action: switch (answer) {
                  DeviceAnswer.grant => inapp.PermissionResponseAction.GRANT,
                  DeviceAnswer.deny => inapp.PermissionResponseAction.DENY,
                  DeviceAnswer.prompt => inapp.PermissionResponseAction.PROMPT,
                },
              );
            },
      // Android's WebChromeClient asks the app before the WebView reaches the
      // OS location service. Always deny: no mode needs this path. `off`,
      // `spoof` and a coordinate-less site are refused by the shim, and `live`
      // is served through the `getRealLocation` bridge, which applies the
      // site's granularity snapping before the fix leaves Dart. Granting here
      // would hand a live site the raw platform fix and silently bypass the
      // approximate/GSM tiers.
      //
      // The plugin already denies when this is unset, but that is its default
      // rather than our contract; wiring it makes a dependency bump unable to
      // turn pass-through back on. Android-only, ignored elsewhere.
      onGeolocationPermissionsShowPrompt: (controller, origin) async =>
          inapp.GeolocationPermissionShowPromptResponse(
            origin: origin,
            allow: false,
            retain: false,
          ),
      // A messageless alert on a webview that has been through the iOS/macOS
      // per-instance pause is that pause's own `alert()`, arriving after
      // `resumeTimers()` stopped withholding it — never something the page
      // asked for (PAUSE-030). Answer it so WebKit drops it instead of
      // presenting an empty system dialog over the app; everything else
      // returns null and keeps the plugin's default dialog.
      onJsAlert: (controller, request) async {
        if (!isEscapedPauseTimersAlert(
          pauseWasIssued: pauseHack.pauseWasIssued,
          message: request.message,
          isMainFrame: request.isMainFrame,
        )) {
          return null;
        }
        LogTag.webView.debug(
            'Swallowed escaped pauseTimers() alert for siteId=${config.posture.siteId}',
            sensitive: true);
        return inapp.JsAlertResponse(handledByClient: true);
      },
      onWebViewCreated: (controller) async {
        if (!phases.on(PageEvent.viewCreated, view: controller.platform)) return;
        LaunchTimeline.reached(LaunchMark.webViewBuilt);
        coverageGate = freshGate();
        if (firstLoadRefused != null) {
          reportBlocked((url: config.initialUrl, why: firstLoadRefused));
        }
        final viewId = switch (controller.getViewId()) {
          final Object id => OnPlatformView(id),
          null => null,
        };
        if (holdsFirstLoad && viewId != null) {
          LocalCdnService.instance.routeMisses(config.posture.siteId,
              misses: CdnMisses.of(config.posture));
        }
        final attached = holdsFirstLoad && viewId != null
            ? WebInterceptNative.attach(
                DnsBlockService.instance.views.built(
                  viewId,
                  site: config.posture.siteId,
                  siteLevel: config.siteDnsAsk,
                  localCdn: config.posture.blocking.localCdn,
                  contentBlock: config.posture.blocking.contentBlock,
                  vars: config.hooks.vars,
                  runsAs: config.hooks.runsAs,
                ),
              )
            : Future.value(!holdsFirstLoad);
        final wrappedController = view = PlatformWebViewController(
          controller,
          pauseHack: pauseHack,
          settings: settings,
          loadsAfter: attached,
          refuses: refused,
          navigationHeaders: headers,
          fileImport: fileImport,
          backdrop: backdrop,
        );
        stopFollowingBlockers?.call();
        stopFollowingBlockers = followBlockerData(
          config,
          view: viewId,
          evaluate: wrappedController.evaluateJavascript,
          live: () => phases.live(view: controller.platform),
        );
        onControllerCreated(wrappedController);
        pageFocus?.attach(controller);
        shareView = ViewKey.of(controller);
        PageHandlers.registerPageHandlers(
          controller,
          config: config,
          grants: config.grants,
          userScriptService: userScriptService,
          page: (
            sourceUrl: () => lastLoadStartUrl,
            document: () => phases.page(controller),
          ),
        );
        if (config.onLinkNewTab case final open?) {
          answerLinkNewTabClicks(controller, open: open);
        }
        if (iconEngine != null) {
          // Frame-aware, all three: Blink and WebKit take icons from the top
          // document only, so a subframe has nothing to say about them.
          controller.addJavaScriptHandler(
            handlerName: kIconLinksChangedHandler,
            callback: (inapp.JavaScriptHandlerFunctionData call) {
              if (call.isMainFrame) iconEngine.onIconLinksChanged();
              return null;
            },
          );
          if (iconFetcher != null) {
            // Never beside onReceivedIcon: on Android the report reaches
            // Dart through a posted Java message, which onReceivedIcon can
            // overtake, so it cannot tell which document that icon came
            // from. The link report rides the same bridge, in order.
            controller.addJavaScriptHandler(
              handlerName: kIconDocumentLoadedHandler,
              callback: (inapp.JavaScriptHandlerFunctionData call) {
                if (call.isMainFrame) {
                  iconEngine
                      .onDocumentLoaded(call.requestUrl.toString())
                      .forEach(siteIcon!.onIcon);
                }
                logSiteIcon('documentLoaded main=${call.isMainFrame} '
                    '${iconEngine.stateForLog}');
                return null;
              },
            );
            controller.addJavaScriptHandler(
              handlerName: kIconLinksHandler,
              callback: (inapp.JavaScriptHandlerFunctionData call) {
                if (!call.isMainFrame) return null;
                final documentUrl = call.requestUrl.toString();
                final document = iconEngine.claimIconLinks(documentUrl);
                logSiteIcon('links claim=$document ${iconEngine.stateForLog}');
                if (document == null) return null;
                final links = SiteIconLink.listFrom(
                    call.args.isEmpty ? null : call.args.first);
                final urls =
                    siteIconCandidates(links, documentUrl: documentUrl);
                unawaited(iconFetcher
                    .best(urls, documentUrl: documentUrl)
                    .then((icon) {
                  if (icon == null) {
                    logSiteIcon('linked doc=$document none');
                    return;
                  }
                  final accepted =
                      iconEngine.onLinkedIcon(document, png: icon.png);
                  logSiteIcon('linked doc=$document ${icon.edge}px '
                      'taken=${accepted != null} ${iconEngine.stateForLog}');
                  if (accepted != null) siteIcon!.onIcon(accepted);
                }));
                return null;
              },
            );
          }
        }
        if (config.siteTheme case final siteTheme?) {
          answerSiteTheme(controller, target: siteTheme, config: config);
        }
        if (siteSearch != null) {
          // Every page of a SearXNG instance links the same description; one
          // read per webview is enough.
          final readDescriptions = <String>{};
          controller.addJavaScriptHandler(
            handlerName: kSearchLinksHandler,
            callback: (inapp.JavaScriptHandlerFunctionData call) {
              if (!call.isMainFrame) return null;
              final report = PageSearchReport.from(
                  call.args.isEmpty ? null : call.args.first);
              if (report == null) return null;
              final documentUrl = call.requestUrl.toString();
              unawaited(discoverPageSearch(
                report,
                documentUrl: documentUrl,
                siteUrl: siteSearch.siteUrl,
                fetch: (description) async {
                  if (!readDescriptions.add(description.toString())) {
                    return null;
                  }
                  return fetchPageLinkedBytes(
                    description.toString(),
                    documentHost: call.requestUrl.host,
                    proxy: config.posture.container.proxy,
                    maxBytes: kMaxOpenSearchBytes,
                    allowed: (target) => pageIconRequestAllowed(
                        config, target: target, documentUrl: documentUrl,
                        requestType: 'other'),
                  );
                },
              ).then((found) {
                if (found != null) siteSearch.onSearch(found);
              }));
              return null;
            },
          );
        }
        // The cache-first → live swap is wired up in onLoadStop below.
        // Don't fire loadUrl here — `onWebViewCreated` runs while chromium
        // is still parsing the first page, and a synchronous loadUrl in
        // that window aborts the in-flight parse (load-while-loading),
        // which on Android System WebView trips a dangling-raw_ptr in the
        // renderer process at `partition_alloc_support.cc:770`.
        //
        // Container API bind happens natively inside the WebSpace fork's
        // `InAppWebView.prepare()`, driven by the `containerId` we set on
        // `InAppWebViewSettings` above. By the time `onWebViewCreated`
        // fires, the WebView is already bound to its per-site container
        // and every cookie / IDB / ServiceWorker / cache write that
        // follows is partitioned to that container.
        //
        // The WebView's own WebAuthn (PASSKEY-010), the comparison path to
        // the bridge: the engine asserts the page origin itself. Set once the
        // view is in the hierarchy, since that is where the plugin finds it.
        if (hostIsAndroid &&
            config.passkeys?.backend == PasskeyBackend.webView) {
          unawaited(Future.microtask(() async {
            try {
              final kept = await PasskeyNative.setWebViewSupport('browser');
              LogTag.passkey.debug('WebView support: $kept');
            } on PlatformException catch (e) {
              LogTag.passkey.warning('WebView support failed: $e');
            }
          }));
        }
        // The first load this widget was given, held until the interceptor
        // has attached and issued last, once every handler above is in.
        if (holdsFirstLoad) {
          if (initialHtmlToRender != null) {
            unawaited(wrappedController.loadHtml(initialHtmlToRender,
                baseUrl: config.initialUrl));
          } else if (initialRequest != null) {
            unawaited(wrappedController.loadRequest(initialRequest));
          }
        }
      },
      shouldOverrideUrlLoading: (controller, navigationAction) async {
        if (!phases.live(view: controller.platform)) {
          return inapp.NavigationActionPolicy.CANCEL;
        }
        // First: a load start's scripts still on their way see the ask and
        // stay out of a frame Chromium may be tearing down.
        phases.asks();
        final url = navigationAction.request.url.toString();
        if (shouldBlockUrl(url)) return inapp.NavigationActionPolicy.CANCEL;
        final frame = NavigationDecisionEngine.frameOf(
          reportedMainFrame: navigationAction.isForMainFrame,
          mainFrameInferred: hostIsLinux,
          linkActivated: navigationAction.navigationType ==
              inapp.NavigationType.LINK_ACTIVATED,
        );
        // External app schemes (intent://, tel:, mailto:, market:, custom
        // app schemes) can't be rendered in a webview — flutter_inappwebview
        // returns ERR_UNKNOWN_URL_SCHEME. Cancel and hand the URL to the
        // host UI, which confirms with the user before calling url_launcher.
        // Don't call controller.stopLoading() here — chromium has crashed
        // with a dangling raw_ptr when stopLoading runs concurrently with
        // a synchronous CANCEL path. The CANCEL alone aborts the
        // navigation; if Android still paints ERR_UNKNOWN_URL_SCHEME,
        // onReceivedError handles recovery.
        final externalInfo = ExternalUrlParser.parse(url);
        if (externalInfo != null) {
          LogTag.webView.debug(
              'External scheme intercepted: scheme=${externalInfo.scheme} '
              'package=${externalInfo.package} fallback=${externalInfo.fallbackUrl} url=$url',
              sensitive: true);
          // External scheme with a resolvable web URL (intent:// fallback,
          // x-safari-http(s) force-open): route it through the standard
          // same-domain / cross-domain path, no confirmation prompt. We
          // are the browser; handing the user off to a different app for
          // a URL they clicked inside us is hostile behavior (Google Maps
          // fires intents constantly, x.com bounces every in-app-browser
          // visit to Safari). Same base domain → load in this webview;
          // cross-domain → nested via shouldOverrideUrlLoading. Schemes
          // *without* a web equivalent (zxing scanner, custom-app deep
          // links, tel:) still hit the confirmation dialog.
          // The reissued load lands on the top-frame controller, so only a
          // navigation the platform vouches is the page may reach it
          // (NESTED-013): an ad iframe would otherwise steer the top
          // document with the session attached. x.com re-fires its Safari
          // bounce on every render, which the loop guard drops (EXT-007).
          final hasGesture = navigationAction.byUserGesture;
          switch (routeExternal(externalInfo,
              hasGesture: hasGesture, frame: frame)) {
            case ExternalAsk():
              unawaited(
                  config.hooks.externalScheme(externalInfo, loadIn: view));
            case ExternalDropped():
              LogTag.webView.debug('external scheme dropped: $url',
                  sensitive: true);
            case ExternalRouted(url: final resolved):
              LogTag.webView.debug(
                  'external scheme resolved → $resolved (from $url)',
                  sensitive: true);
              bool allow = true;
              if (config.shouldOverrideUrlLoading != null) {
                allow = config.shouldOverrideUrlLoading!(resolved,
                    hasGesture: hasGesture, frame: frame, replayable: true);
              }
              if (allow && !refused(resolved)) {
                unawaited(controller.loadUrl(
                    urlRequest: inapp.URLRequest(url: inapp.WebUri(resolved))));
              }
          }
          return inapp.NavigationActionPolicy.CANCEL;
        }
        // The source is the page that started the navigation. Counted only
        // when stopped: a navigation that goes ahead counts where it loads.
        final verdict = judgeNavigation(
          config,
          query: UrlQuery(url,
              sourceUrl: lastLoadStartUrl ?? '', requestType: 'document'),
        );
        if (verdict is! Allowed) return inapp.NavigationActionPolicy.CANCEL;
        // Cross-domain → nested-webview routing applies to MAIN-FRAME
        // navigations only. On Android API 24+ chromium fires
        // shouldOverrideUrlLoading for child-frame (iframe) navigations
        // as well, with `isForMainFrame == false` distinguishing them.
        // If we forwarded those into the engine we'd open every
        // embedded iframe (Google One Tap GSI, Cloudflare challenge
        // iframe, third-party SSO popups) as a separate top-level
        // webview — wrong, intrusive, and on Android can race the
        // chromium frame-lifecycle code path that the
        // `partition_alloc_support.cc:770` dangle ride sits on top
        // of. Allow iframe navigations to load in-place.
        LogTag.webView.debug(
            'shouldOverrideUrlLoading: isForMainFrame=${navigationAction.isForMainFrame} '
            'frame=${frame.name}');
        if (frame == NavigationFrame.sub) {
          // An embedded frame is held to the site's route too, without the
          // interstitial: the page around it is the one the user opened
          // (LEAK-016).
          if (coverageGate.evaluateFrame(url) case final Uncovered why) {
            LogTag.proxy.warning(
                'Frame blocked: ${why.logLabel} for $url '
                '(siteId=${config.posture.siteId})', sensitive: true);
            return inapp.NavigationActionPolicy.CANCEL;
          }
          return inapp.NavigationActionPolicy.ALLOW;
        }
        // URL rewrites (ClearURLs, $removeparam) drive a load on the TOP
        // frame, so they run only for a frame the platform vouches is the
        // page: a cross-origin subframe navigation must never be able to
        // steer the top document (NESTED-013).
        // The rewrite target is likewise re-checked before it is loaded — a
        // ClearURLs redirection rule yields whatever the matched URL carried
        // in its capture group, and `loadUrl` on Android takes any scheme.
        if (frame == NavigationFrame.top &&
            config.posture.blocking.clearUrls &&
            ClearUrlService.instance.hasRules) {
          final cleanedUrl = ClearUrlService.instance.cleanUrl(url);
          if (cleanedUrl.isEmpty) return inapp.NavigationActionPolicy.CANCEL;
          if (cleanedUrl != url &&
              ExternalUrlParser.isLoadableWebUrl(cleanedUrl)) {
            BlockStatsService.instance.record(
              config.posture.siteId,
              category: BlockCategory.trackingParam,
              label:
                  strippedParamLabel(url, cleaned: cleanedUrl),
            );
            if (!refused(cleanedUrl)) {
              unawaited(controller.loadUrl(urlRequest: inapp.URLRequest(url: inapp.WebUri(cleanedUrl))));
            }
            return inapp.NavigationActionPolicy.CANCEL;
          }
        }
        // ABP $removeparam=: a rule-driven sibling of ClearURLs. EasyList
        // & co. ship $removeparam=utm_source (etc.); the Rust engine
        // strips matching keys. Runs AFTER ClearURLs so the static
        // rules go first and the filter list catches what they miss.
        // No-op when the engine is off or the URL has no query.
        if (frame == NavigationFrame.top &&
            config.posture.blocking.contentBlock &&
            ContentBlockerService.instance.usingRustEngine &&
            url.contains('?')) {
          // requestType: 'document' — adblock-rust restricts
          // \$removeparam= to document/subdocument/xhr by default,
          // and a main-frame nav IS a document fetch. Without this
          // the engine returns no rewrite even when a matching
          // filter is loaded.
          final rewritten = ContentBlockerService.instance
              .rewrittenUrl(url, requestType: 'document');
          if (rewritten != null &&
              rewritten != url &&
              ExternalUrlParser.isLoadableWebUrl(rewritten)) {
            LogTag.contentBlocker.debug(
                '\$removeparam= rewrote $url → $rewritten', sensitive: true);
            if (!refused(rewritten)) {
              unawaited(controller.loadUrl(
                  urlRequest: inapp.URLRequest(url: inapp.WebUri(rewritten))));
            }
            return inapp.NavigationActionPolicy.CANCEL;
          }
        }
        navigationBoundary.onNavigation(url,
            frame: frame,
            hasGesture: navigationAction.byUserGesture,
            isRedirect: navigationAction.isRedirect);
        if (config.shouldOverrideUrlLoading != null) {
          final hasGesture = navigationAction.byUserGesture;
          final allow =
              config.shouldOverrideUrlLoading!(url,
                  hasGesture: hasGesture,
                  frame: frame,
                  replayable: navigationAction.replayable);
          if (!allow) return inapp.NavigationActionPolicy.CANCEL;
        }
        // Fail closed where the platform cannot be shown to put this request
        // through the site's proxy (LEAK-010). Below the routing decision
        // above, because a navigation that decision hands to a nested webview
        // or the system browser is not a request this webview makes: the
        // nested one mounts on it, and a mounting navigation is the one the
        // store's proxy does cover. The rewrites above reach here on their
        // reissued pass, so a cleaned URL is judged on its own merits rather
        // than riding the original's decision.
        // An overlay name on a site with no proxy is refused here too
        // (LEAK-016): a link the routing decision keeps in this webview is a
        // request it would make directly.
        if (refused(url)) return inapp.NavigationActionPolicy.CANCEL;
        // HTTPS upgrade, decided AFTER the routing decision above for the same
        // reason the captcha allow is (HTTPS-004): taken first, a scheme
        // rewrite re-enters the pipeline with the gesture requirement and the
        // cross-domain nested route already behind it. Its reissue lands on
        // the top frame, so it is for a vouched top frame only (NESTED-013).
        // The move onto the site's onion origin (ONION-004) is decided here
        // too, and before the https upgrade.
        final upgrade = WebViewFactory.httpsUpgrade.onNavigation(url,
            enabled: frame == NavigationFrame.top &&
                config.posture.blocking.httpsUpgrade,
            onion: frame == NavigationFrame.top
                ? config.posture.container.onion
                : null);
        if (upgrade.armDeadlineFor != null) {
          final armed = upgrade.armDeadlineFor!;
          final genAtUpgrade = phases.asked;
          Timer(WebViewFactory.httpsUpgrade.deadlineFor(armed), () {
            final out = WebViewFactory.httpsUpgrade.onDeadline(
              armed,
              generationAtArm: genAtUpgrade,
              currentGeneration: () => phases.asked,
            );
            if (out.load != null) {
              LogTag.webView.debug(
                  'https upgrade timed out, falling back to ${out.load}',
                  sensitive: true);
              unawaited(controller.loadUrl(
                  urlRequest: inapp.URLRequest(url: inapp.WebUri(out.load!))));
            }
          });
        }
        if (upgrade.load != null) {
          LogTag.webView.debug(
              '  -> CANCEL (https upgrade) $url', sensitive: true);
          unawaited(controller.loadUrl(
              urlRequest: inapp.URLRequest(url: inapp.WebUri(upgrade.load!))));
        }
        if (upgrade.cancel) return inapp.NavigationActionPolicy.CANCEL;
        // A captcha challenge loads in place. Decided AFTER the routing
        // decision above, never before it: taken first, "is this a captcha
        // URL?" becomes a way to navigate the parent webview to any origin
        // with the gesture requirement and the cross-domain nested route
        // skipped.
        if (isCaptchaChallenge(url, siteUrl: config.initialUrl)) {
          return inapp.NavigationActionPolicy.ALLOW;
        }
        // iOS Universal Link bypass. WKWebView auto-routes user-tap
        // navigations (and redirect chains rooted in a tap) to the
        // native app for URLs whose host matches an installed app's
        // AASA — even when the user explicitly added the site to
        // WebSpace. iOS exposes no public API to detect AASA matches,
        // so the bypass treats every tap-rooted main-frame http(s)
        // navigation as at-risk: cancel + reissue via `loadUrl`.
        // WebKit treats programmatic loads as navigation type
        // `.other` and skips AASA matching, keeping the page inside
        // the webview regardless of which apps are installed. The
        // reissued nav fires `shouldOverrideUrlLoading` again; the
        // per-URL memo passes that second pass through.
        //
        // Scoped to LINK_ACTIVATED plus bodyless (GET/HEAD)
        // FORM_SUBMITTED. A body-carrying form POST is passed through:
        // reissuing it via `loadUrl` (a GET) would drop the POST body
        // and break every credentialed form on the web (logins, search,
        // payments) — LinkedIn's `/checkpoint/lg/login-submit` was the
        // canonical 404 case. But WKWebView also tags the server
        // redirect that *follows* a form POST as FORM_SUBMITTED, and
        // that hop is re-fetched as a GET (302/303 → GET). That hop is
        // exactly the one that lets Google Maps'
        // `consent.google.com/save → maps.google.com` redirect escape
        // into the native app, so a GET/HEAD FORM_SUBMITTED is eligible.
        //
        // Pure programmatic navigations (initial nav, server
        // redirects without a tap origin, pushState) carry no user
        // gesture — they don't activate AASA in the first place and
        // are passed through here without interception.
        final reissue = await iosUlBypass.reissueFor(
          (
            isMainFrame: frame == NavigationFrame.top,
            url: url,
            isLinkActivated: navigationAction.navigationType ==
                inapp.NavigationType.LINK_ACTIVATED,
            isFormSubmitted: navigationAction.navigationType ==
                inapp.NavigationType.FORM_SUBMITTED,
            httpMethod: navigationAction.request.method,
            headers: navigationAction.request.headers,
          ),
          onIos: debugUniversalLinkBypass ?? hostIsIOS,
          currentUrl: () async => (await view?.getUrl())?.toString(),
        );
        if (reissue != null) {
          LogTag.webView.debug(
              '  -> CANCEL (iOS UL bypass: reissuing programmatically) $url',
              sensitive: true);
          final originalUrl = navigationAction.request.url;
          unawaited(controller.loadUrl(urlRequest: inapp.URLRequest(
            url: originalUrl,
            headers: reissue.headers,
          )));
          return inapp.NavigationActionPolicy.CANCEL;
        }
        return inapp.NavigationActionPolicy.ALLOW;
      },
      onLongPressHitTestResult: (controller, hitTestResult) {
        if (config.onLinkLongPress == null) return;
        // Only a link. An image or a phone number long-press has nothing to
        // open in a tab, and `extra` for those is not a URL.
        if (hitTestResult.type != inapp.InAppWebViewHitTestResultType.SRC_ANCHOR_TYPE &&
            hitTestResult.type !=
                inapp.InAppWebViewHitTestResultType.SRC_IMAGE_ANCHOR_TYPE) {
          return;
        }
        final extra = hitTestResult.extra;
        if (extra == null || extra.isEmpty) return;
        final uri = Uri.tryParse(extra);
        if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
          return;
        }
        config.onLinkLongPress!(extra);
      },
      onCreateWindow: (controller, createWindowAction) async {
        if (!phases.live(view: controller.platform)) return false;
        final url = createWindowAction.request.url?.toString() ?? '';
        final windowId = createWindowAction.windowId;
        LogTag.webView.debug(
            'onCreateWindow: url=$url windowId=$windowId', sensitive: true);

        if (PopupKind.forWindow(url,
                siteUrl: config.initialUrl, signInPopups: signInPopups)
            case final kind?) {
          // The host builds the popup widget out of a BuildContext that has
          // no site attached; hand it this webview's posture by windowId so
          // createPopupWebView can inherit it. showPopup resolves when the
          // popup dialog closes, so the entry is short-lived.
          PopupWebView.popupParents[windowId] = (config: config, opener: view);
          try {
            await config.hooks.showPopup(windowId, url: url, kind: kind);
          } finally {
            PopupWebView.popupParents.remove(windowId);
          }
          return true;
        }

        // target="_blank" links can carry external app schemes too (e.g.
        // a `<a target="_blank" href="intent://...">`). Route them through
        // the same confirmation path as direct navigations.
        final externalInfo = ExternalUrlParser.parse(url);
        if (externalInfo != null) {
          LogTag.webView.debug('External scheme intercepted (onCreateWindow): '
              'scheme=${externalInfo.scheme} package=${externalInfo.package} url=$url',
              sensitive: true);
          final hasGesture = createWindowAction.byUserGesture;
          switch (routeExternal(externalInfo,
              hasGesture: hasGesture, frame: NavigationFrame.top)) {
            case ExternalAsk():
              unawaited(
                  config.hooks.externalScheme(externalInfo, loadIn: view));
            case ExternalDropped():
              LogTag.webView.debug(
                  'external scheme dropped (onCreateWindow): $url',
                  sensitive: true);
            case ExternalRouted(url: final resolved):
              LogTag.webView.debug(
                  'external scheme resolved (onCreateWindow) → $resolved (from $url)',
                  sensitive: true);
              bool allow = true;
              if (config.shouldOverrideUrlLoading != null) {
                allow = config.shouldOverrideUrlLoading!(resolved,
                    hasGesture: hasGesture,
                    frame: NavigationFrame.top,
                    replayable: true);
              }
              // A window this webview did not ask for by gesture never loads
              // into it (NESTED-013); a real target="_blank" tap is
              // rewritten before it gets here (NESTED-008).
              if (allow && hasGesture && !refused(resolved)) {
                unawaited(controller.loadUrl(
                    urlRequest: inapp.URLRequest(url: inapp.WebUri(resolved))));
              }
          }
          return false;
        }

        // For target="_blank" links (e.g., badge clicks on GitHub), delegate
        // to shouldOverrideUrlLoading which handles cross-domain navigation
        // by opening a nested webview. On iOS, target="_blank" links may
        // only trigger onCreateWindow without shouldOverrideUrlLoading.
        // Script-initiated window.open() (analytics, Stripe) have no user
        // gesture and are silently blocked by the auto-redirect check.
        if (url.startsWith('http') && config.shouldOverrideUrlLoading != null) {
          final hasGesture = createWindowAction.byUserGesture;
          final allow =
              config.shouldOverrideUrlLoading!(url,
                  hasGesture: hasGesture,
                  frame: NavigationFrame.top,
                  replayable: true);
          if (allow && hasGesture && !refused(url)) {
            // Same-domain target="_blank": load in current webview
            unawaited(controller.loadUrl(urlRequest: inapp.URLRequest(url: inapp.WebUri(url))));
          }
        }

        return false;
      },
      // Dart shouldInterceptRequest is intentionally unset — see the
      // useShouldInterceptRequest comment above. Sub-resource DNS blocking
      // and LocalCDN replacement are both handled by the native
      // FastSubresourceInterceptor attached via WebInterceptNative.
      onProgressChanged: config.onProgressChanged == null
          ? null
          : (controller, progress) {
              config.onProgressChanged!(progress);
            },
      onLoadStart: (controller, url) async {
        if (!phases.on(PageEvent.loadStarted, view: controller.platform)) return;
        firstPageFailed = false;
        LaunchTimeline.reached(LaunchMark.pageStarted);
        LogTag.webViewLifecycle.debug(
            'onLoadStart siteId=${config.posture.siteId} url=$url',
            sensitive: true);
        // A passkey ceremony belongs to the document that started it, and a
        // main-frame load replaces that document (PASSKEY-015).
        final pendingPasskey = passkeyGate.active;
        if (pendingPasskey != null &&
            pendingPasskey.startsWith('${ViewKey.of(controller)}:')) {
          LogTag.passkey.debug('page left, request cancelled');
          unawaited(PasskeyNative.cancel(pendingPasskey));
        }
        // So does a screen share (SHARE-017): the document the user allowed
        // is gone, and its successor has not asked.
        unawaited(ScreenShare.instance.endView(ViewKey.of(controller)));
        if (iconEngine != null) {
          iconEngine.onLoadStarted(url?.toString()).forEach(siteIcon!.onIcon);
          logSiteIcon('loadStart ${iconEngine.stateForLog}');
        }
        // Taken before any await: see `PagePhases.asked`.
        final askedAtStart = phases.asked;
        bool stillCurrent() => phases.asked == askedAtStart;
        final page = phases.page(controller);

        // The server answered for an upgrade of ours, so the deadline stops
        // applying to it: a page that is slow to finish is not a connection
        // that never got going, and treating the two alike downgrades a
        // working https host on a bad link and records it http-only for the
        // rest of the session (HTTPS-002).
        if (url != null) {
          WebViewFactory.httpsUpgrade.onLoadStarted(url.toString());
        }
        config.onLoadingChanged?.call(loading: true);
        if (url != null) {
          config.onMainFrameLoad
              ?.call(MainFrameLoadSignal.started(url.toString()));
        }

        lastLoadStartUrl = url?.toString();
        askedAtFirstLoad ??= phases.asked;
        // One evaluateJavascript, not one per script: each IPC is a race
        // window against Chromium's frame teardown.
        final earlyScripts = <String>[];
        if (config.posture.blocking.contentBlock && url != null) {
          final blocker = ContentBlockerService.instance;
          final scriptlets = blocker.scriptletScriptFor(url.toString());
          if (scriptlets != null) earlyScripts.add(scriptlets);
          final cssScript = blocker.getEarlyCssScript(url.toString());
          if (cssScript != null) earlyScripts.add(cssScript);
        }
        if (config.posture.blocking.clearUrls) {
          earlyScripts.add(PageJs.clearUrlShare.script);
        }
        if (earlyScripts.isNotEmpty && stillCurrent()) {
          await page.evaluate(earlyScripts.join('\n'));
        }
        if (stillCurrent()) {
          await userScriptService.reinjectOnLoadStart(page);
        }
      },
      // The Android plugin dispatches only this callback; onFaviconChanged,
      // its replacement, is wired for Windows alone in the pinned fork.
      // ignore: deprecated_member_use
      onReceivedIcon: iconEngine == null || iconSource != PageIconSource.webview
          ? null
          : (controller, icon) {
              final accepted = iconEngine.onIcon(icon);
              logSiteIcon('webview ${pngDimensions(icon)?.width}px '
                  'taken=${accepted != null} ${iconEngine.stateForLog}');
              if (accepted != null) siteIcon!.onIcon(accepted);
            },
      onPageCommitVisible: (controller, url) {
        if (!phases.on(PageEvent.commitVisible, view: controller.platform)) return;
        if (url != null) navigationBoundary.onCommit(url.toString());
        LogTag.webViewLifecycle.debug(
            'onPageCommitVisible siteId=${config.posture.siteId} url=$url',
            sensitive: true);
        config.onPageCommitVisible?.call();
      },
      onLoadStop: (controller, url) async {
        if (!phases.on(PageEvent.loadStopped, view: controller.platform)) return;
        final page = phases.page(controller);
        LogTag.webViewLifecycle.debug(
            'onLoadStop siteId=${config.posture.siteId} url=$url',
            sensitive: true);
        if (iconEngine != null) {
          iconEngine.onLoadFinished(url?.toString()).forEach(siteIcon!.onIcon);
          logSiteIcon('loadStop ${iconEngine.stateForLog}');
        }
        // An upgrade that loaded is no longer in flight. Without this the
        // engine's map grows by one per upgraded navigation, and a later
        // unrelated failure on the same URL string reads as a fallback to an
        // http load that finished long ago (HTTPS-002).
        if (url != null) {
          WebViewFactory.httpsUpgrade.onLoadFinished(url.toString());
        }
        unawaited(config.pullToRefreshGate?.controller?.endRefreshing());
        // Whether or not `url` is renderable: the loading UI does not
        // depend on the snapshot logic below.
        config.onLoadingChanged?.call(loading: false);
        config.onMainFrameLoad?.call(const MainFrameLoadSignal.settled());
        // The first settle ends cache first, whatever comes next: a page the
        // user goes on to, and the live reload, load as any other does.
        final fromEngineCache = inCacheFirst;
        final leftCacheFirst = inCacheFirst
            ? view?.leaveCacheFirst() ?? Future<void>.value()
            : Future<void>.value();
        inCacheFirst = false;
        if (url == null) return;
        final urlStr = url.toString();
        navigationBoundary.onCommit(urlStr);
        final fromInitialData = initialDataPending;
        initialDataPending = false;

        // Downloads, javascript: bookmarklets, and other non-renderable
        // schemes can reach here when controller.stopLoading() interrupts
        // an in-flight navigation (the download path does this to keep
        // the webview from rendering the attachment as a page). There's
        // no real page to act on. Skip all post-load work in that case;
        // onDownloadStartRequest's revert handles URL bar restoration.
        if (!DownloadUrlRevertEngine.isRenderable(urlStr)) return;

        // Cache-first one-shot live refresh. After the page from cache
        // settles, fire a single `controller.reload()` to fetch
        // a fresh copy of the page over the network. The
        // `pendingLiveReload` flag is consumed on first use so the
        // subsequent (post-reload) onLoadStop doesn't recurse.
        //
        // Gated on no shouldOverrideUrlLoading since the first load started.
        // If the user clicked anything during the cached page's parse, the
        // count moved and we skip the reload; their navigation is the
        // current intent. (`reload()` itself does not bump
        // the count on Android WebView.)
        //
        // Offline, the cached page is the answer until the network comes
        // back: `awaitOnlineForLiveSwap` re-probes for a bounded window,
        // because a page rebuilt on return from the background settles
        // before a per-app firewall lets the app back out, and a single
        // probe there stranded the cached page for good.
        //
        // Each probe is a DNS lookup with up to a 3s timeout — long enough
        // for the user to tap a link or trigger a back/forward gesture.
        // `phases.asked` is re-checked after every probe so the
        // live-reload doesn't clobber a navigation that started meanwhile.
        final firedLiveReload =
            pendingLiveReload && phases.asked == (askedAtFirstLoad ?? 0);
        if (firedLiveReload) {
          pendingLiveReload = false;
          final genAtSchedule = phases.asked;
          unawaited(awaitOnlineForLiveSwap(
            isOnline: ConnectivityService.instance.isOnline,
            stillWanted: () => phases.asked == genAtSchedule,
          ).then((online) async {
            if (!online) {
              LogTag.webView.debug(
                  'Cached page kept: offline or navigated away');
              return;
            }
            await leftCacheFirst;
            config.onReloadIssued?.call();
            await view?.reload();
          }));
        }

        lastStableUrl = DownloadUrlRevertEngine.updateStable(lastStableUrl,
            loadedUrl: urlStr);
        config.onUrlChanged?.call(urlStr);
        if (firstPagePending && !fromInitialData && !fromEngineCache &&
            !firstPageFailed &&
            Host.ofWebUrl(urlStr) != null) {
          firstPagePending = false;
          config.onFirstPageLoaded?.call(urlStr);
        }
        final onCookiesChanged = config.onCookiesChanged;
        if (onCookiesChanged != null) {
          // The container engine reads the bound container's jar through
          // the fork's `webViewController:`; the legacy one, the shared jar.
          List<Cookie>? cookies;
          try {
            cookies = await config.hooks.isolation().cookiesAt(
              Uri.parse(urlStr),
              controller: view ??
                  PlatformWebViewController(controller,
                      pauseHack: pauseHack,
                      settings: settings,
                      loadsAfter: Future<void>.value(),
                      refuses: refused,
                      navigationHeaders: headers),
            );
          } on CookieJarFailure catch (e) {
            // A read that failed is not an empty jar: the site keeps the
            // cookies it last saved, and the rest of the load's work runs.
            LogTag.webView.warning(
                'Cookie read after load failed for '
                '${config.posture.siteId}: $e',
                sensitive: true);
          }
          if (cookies != null) onCookiesChanged(cookies);
        }
        // Inject full cosmetic script: MutationObserver + text-based hiding
        if (config.posture.blocking.contentBlock) {
          final script = ContentBlockerService.instance.getCosmeticScript(urlStr);
          if (script != null) await page.evaluate(script);
        }
        await userScriptService.reinjectOnLoadStop(page);
      },
      onUpdateVisitedHistory: (controller, url, androidIsReload) {
        if (!phases.live(view: controller.platform)) return;
        // Fires on every history change including back/forward gestures.
        // onLoadStop may not fire for BFCache restorations (iOS Safari back
        // gesture), so this ensures the URL bar stays in sync.
        if (url != null) {
          // External-scheme navs (x-safari-https://, intent://) can land a
          // history entry before the cancel takes effect. Persisting one as
          // the site's current URL makes the next launch start on a dead
          // URL that just re-fires the escape redirect.
          if (ExternalUrlParser.parse(url.toString()) != null) return;
          // Android's history update marks the document commit, earlier than
          // onPageCommitVisible. WebKit can report provisional URL changes
          // here, so its boundary closes at didCommit instead.
          if (hostIsAndroid) navigationBoundary.onCommit(url.toString());
          config.onUrlChanged?.call(url.toString());
          // SPA navigations (pushState/replaceState) don't trigger
          // onLoadStart/onLoadStop. Detect by checking if this URL had a
          // corresponding onLoadStart. If not, it's a SPA navigation —
          // re-run user scripts' source code (not the library).
          final urlStr = url.toString();
          if (urlStr != lastLoadStartUrl) {
            unawaited(userScriptService.reinjectOnSpaNavigation(
              phases.page(controller),
            ));
          }
          lastLoadStartUrl = null;
        }
      },
      onFindResultReceived: (controller, activeMatchOrdinal, numberOfMatches, isDoneCounting) {
        config.onFindResult
            ?.call(activeMatchOrdinal, totalMatches: numberOfMatches);
      },
      onConsoleMessage: (controller, consoleMessage) {
        config.onConsoleMessage
            ?.call(consoleMessage.message, level: consoleMessage.messageLevel);
      },
      onReceivedError: (controller, request, error) async {
        if (!phases.live(view: controller.platform)) return;
        // An upgrade this engine issued that did not answer: load the original
        // http URL and stop upgrading that host for the rest of the process
        // (HTTPS-002). Ahead of every other recovery below, because those
        // treat the failing URL as the one the site asked for, and this one
        // is not — we substituted it.
        final upgradeFailure = WebViewFactory.httpsUpgrade.onLoadFailed(
            request.url.toString(),
            isMainFrame: request.isForMainFrame ?? true);
        if (upgradeFailure.load != null) {
          LogTag.webView.debug('https upgrade did not answer, falling back to '
              '${upgradeFailure.load}', sensitive: true);
          unawaited(controller.loadUrl(urlRequest: inapp.URLRequest(
              url: inapp.WebUri(upgradeFailure.load!))));
          return;
        }
                LogTag.webViewLifecycle.warning(
                    'onReceivedError siteId=${config.posture.siteId} url=${request.url} '
                    'type=${error.type} desc=${error.description}',
                    sensitive: true);
        // For non-internal schemes (intent://, custom app schemes) Android
        // sometimes hands the URL straight to onReceivedError without
        // calling shouldOverrideUrlLoading first — observed every time on
        // Google Maps' window.location='intent://...' redirect. Without
        // routing through the dialog path here, the user never sees the
        // confirmation, suppression is never marked, and the previous
        // "reload lastStableUrl" recovery looped forever (every reload
        // re-renders the page that re-fires the same intent).
        //
        // Flow:
        //   * already suppressed → silent no-op (lets the page sit on
        //     whatever it managed to render before redirecting).
        //   * external scheme + host UI hooked up → fire the dialog
        //     callback; the helper guards against duplicate prompts and
        //     marks suppression on the user's choice.
        //   * external scheme + no host UI → best-effort reload.
        if (request.isForMainFrame != true) return;
        phases.on(PageEvent.loadFailed, view: controller.platform);
        LogTag.webViewLifecycle.warning(
            'main-frame load error type=${error.type} ${ProxyManager.stateForLogs}');
        final reqUrl = request.url.toString();
        unawaited(ProxyRouterService.instance.loadFailed(error.description,
            reload: () => phases.live(view: controller.platform)
                ? view?.loadUrl(reqUrl) : null));
        // The OS rejected the certificate: prompt; on approval pin and reload.
        if (WebViewTls.isSslError(error)) {
          LogTag.tls.debug(
              'onReceivedError ssl: type=${error.type} url=$reqUrl description="${error.description}"',
              sensitive: true);
          final handled = await WebViewTls.handleSslLoadError(
            view: view,
            url: reqUrl,
            hooks: config.hooks,
          );
          if (handled) return;
        }
        final externalInfo = ExternalUrlParser.parse(reqUrl);
        if (externalInfo == null) {
          // Ordinary load failure (no external scheme, TLS already handled
          // above). Report it so the host can re-issue the load on the next
          // resume when the cause was the OS cutting the network out from
          // under a backgrounded process — PAUSE-022.
          firstPageFailed = true;
          config.onMainFrameLoad?.call(MainFrameLoadSignal.failed(reqUrl,
              errorType: error.type.toValue()));
          return;
        }
        switch (routeExternalFailure(externalInfo, paintsErrorPage: hostIsAndroid)) {
          case ExternalFailureKept():
            LogTag.webView.debug(
                'onReceivedError: suppressed — committed page intact, no-op (url=$reqUrl)',
                sensitive: true);
          case ExternalFailureCleared():
            // The page's JS retried the intent we cancelled and Android
            // painted chrome-error://chromewebdata over the loaded page.
            // about:blank clears it without walking back through history
            // (controller.goBack dropped users out of the webview entirely).
            LogTag.webView.debug(
                'onReceivedError: suppressed — loading about:blank to clear error commit (url=$reqUrl)',
                sensitive: true);
            unawaited(Future.microtask(() async {
              await view?.loadUrl('about:blank');
            }));
          case ExternalFailureRouted(route: ExternalRouted(url: final resolved)):
            LogTag.webView.debug(
                'onReceivedError: external scheme resolved → $resolved (from $reqUrl)',
                sensitive: true);
            unawaited(Future.microtask(() async {
              final bool allow = config.shouldOverrideUrlLoading
                      ?.call(resolved,
                          hasGesture: false,
                          frame: NavigationFrame.top,
                          replayable: true) ??
                  true;
              await view?.loadUrl(allow ? resolved : 'about:blank');
            }));
          // A top-frame route that was not fired moments ago is never dropped.
          case ExternalFailureRouted(route: ExternalDropped()):
            break;
          // No web equivalent: the user can still choose to launch the app.
          case ExternalFailureRouted(route: ExternalAsk()):
            LogTag.webView.debug(
                'onReceivedError: type=${error.type} url=$reqUrl '
                '— routing to external-scheme dialog',
                sensitive: true);
            unawaited(config.hooks.externalScheme(externalInfo, loadIn: view));
        }
      },
      // Header names, never values, and no URL, so the line reaches logcat:
      // the name set tells the app's own proxy relay (`connection` alone, or
      // `proxy-authenticate`) apart from a real server.
      onReceivedHttpError: (controller, request, errorResponse) {
        if (!phases.live(view: controller.platform) ||
            request.isForMainFrame != true) {
          return;
        }
        firstPageFailed = true;
        final headerNames = [
          for (final name in errorResponse.headers?.keys ?? const <String>[])
            name.toLowerCase(),
        ]..sort();
        LogTag.webViewLifecycle.warning(
            'main-frame HTTP ${errorResponse.statusCode} '
            'headers=[${headerNames.join(',')}] ${ProxyManager.stateForLogs}');
      },
      onDownloadStarting: (controller, downloadStartRequest) async {
        // onUrlChanged / onUpdateVisitedHistory has likely already fired
        // with the download URL (e.g. "data:application/pdf;..."), which
        // would otherwise be persisted as the site's "current URL" and
        // tried again on next launch. Resolve the revert target BEFORE
        // awaiting the download so a nested callback can't clobber it,
        // then roll the URL bar back once the download is under way.
        final revert = DownloadUrlRevertEngine.pickRevertTarget(
          lastStableUrl: lastStableUrl,
          initialUrl: config.initialUrl,
        );
        // WebKit holds the download it started, in the site's own session,
        // until this answer names where it goes (DL-009).
        if (KeptDownloads.offered) {
          final kept = await KeptDownloads.instance
              .keep(downloadStartRequest, view: ViewKey.of(controller));
          if (revert != null) config.onUrlChanged?.call(revert);
          return kept;
        }
        // Android hands over only the URL. Abort the main-frame navigation
        // to it, or the webview renders the attachment as a page and lands
        // on an "ERR_UNKNOWN_URL_SCHEME" page with the download URL shown.
        await view?.stopLoading();
        await WebViewDownloads.handleDownloadRequest(
          controller,
          req: downloadStartRequest,
          referer: lastStableUrl ?? config.initialUrl,
          proxy: config.posture.container.proxy,
        );
        if (revert != null) config.onUrlChanged?.call(revert);
        return null;
      },
      onReceivedServerTrustAuthRequest: (controller, challenge) =>
          WebViewTls.handleServerTrust(view, challenge: challenge, hooks: config.hooks),
      onReceivedHttpAuthRequest: (controller, challenge) =>
          answerHttpAuthChallenge(
            routerIdentity: routerIdentityForConfig(config),
            session: httpAuth,
            challenge: challenge,
          ),
      // Android `WebView.onRenderProcessGone`: the OS can kill the renderer
      // process while the app is backgrounded to reclaim memory. Coming back
      // to a renderer-gone WebView shows a black surface because the view is
      // alive but has no renderer driving it. Android docs require the host
      // to destroy and rebuild the WebView — we hand the event up to the
      // owning model, which clears `webview`/`controller` and triggers a
      // setState so the IndexedStack child rebuilds at the same `currentUrl`.
      // Fixes issue #333.
      onRenderProcessGone: (controller, detail) {
        if (!phases.on(PageEvent.rendererGone, view: controller.platform)) return;
        LogTag.webView.warning(
            'onRenderProcessGone: siteId=${config.posture.siteId} didCrash=${detail.didCrash} '
            'priority=${detail.rendererPriorityAtExit}');
        config.onRendererGone?.call(didCrash: detail.didCrash);
      },
      // iOS/macOS parity for `onRenderProcessGone`: WKWebView raises this
      // when the web content process is killed (OS memory pressure during
      // backgrounding, or a page-induced crash). Same recovery path —
      // throw the WebView away and let the host rebuild.
      onWebContentProcessDidTerminate: (controller) {
        if (!phases.on(PageEvent.rendererGone, view: controller.platform)) return;
        LogTag.webView.warning(
            'onWebContentProcessDidTerminate: siteId=${config.posture.siteId}');
        config.onRendererGone?.call(didCrash: true);
      },
    );
    final scoped = ControllerScope(
      key: config.key,
      onUnmount: () {
        phases.unmounted();
        stopFollowingBlockers?.call();
        view?.markDisposed();
        // A share outlives no view: nothing else ends a nested screen's.
        if (shareView case final key?) unawaited(ScreenShare.instance.endView(key));
      },
      child: webViewWidget,
    );
    return backdrop.under(RouteCover.over(_applyLetterbox(config,
        webView: _applyRefreshGate(config,
            webView: pageFocus?.wrap(scoped) ?? OwnFocusOutline(child: scoped)))));
  }

  /// Feeds the raw pointer stream to [WebViewConfig.pullToRefreshGate].
  /// [Listener] never joins the gesture arena, so the webview keeps every
  /// touch it would otherwise receive.
  static Widget _applyRefreshGate(WebViewConfig config,
      {required Widget webView}) {
    final gate = config.pullToRefreshGate;
    if (gate == null) return webView;
    // ignore: webspace_lints/raw_tap
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) => gate.onPointerDown(event.pointer),
      onPointerUp: (event) => gate.onPointerUp(event.pointer),
      onPointerCancel: (event) => gate.onPointerUp(event.pointer),
      child: webView,
    );
  }

  /// Wrap [webView] in a centered, grid-snapped box with margin bars when the
  /// site has letterboxing on. The InAppWebView instance is reused across
  /// layout changes (rotation re-snaps the box without rebuilding the view),
  /// so the page is not reloaded. When letterboxing is off or the parent is
  /// unbounded, the WebView is returned unwrapped.
  ///
  /// The box is snapped against the extent the body has with the repaint nudge
  /// backed out ([SurfaceNudgeScope]); the nudge's pixel is then taken off the
  /// box rather than the bars, so the platform view still resizes and the bars
  /// hold still.
  static Widget _applyLetterbox(WebViewConfig config,
      {required Widget webView}) {
    if (!config.posture.fingerprint.letterbox) return webView;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight) {
          return webView;
        }
        final target = computeLetterboxTarget(
          availableWidth: constraints.maxWidth,
          availableHeight: constraints.maxHeight,
          fixedWidth: config.posture.fingerprint.windowWidth,
          fixedHeight: config.posture.fingerprint.windowHeight,
          transientInsetHeight: SurfaceNudgeScope.bottomInsetOf(context),
        );
        return Container(
          color: const Color(0xFF202124),
          alignment: Alignment.center,
          child: SizedBox(
            width: target.width,
            height: target.height,
            child: webView,
          ),
        );
      },
    );
  }
}
