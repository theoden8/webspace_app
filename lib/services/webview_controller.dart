import 'dart:async';
import 'package:webspace/platform/host_platform.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/page_js.dart';
import 'package:webspace/services/page_shim.dart';
import 'package:webspace/services/page_zoom_shim.dart';
import 'package:webspace/services/page_backdrop.dart';
import 'package:webspace/services/theme_color_scheme_shim.dart';
import 'package:webspace/services/user_agent_metadata_builder.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/file_import_document.dart';
import 'package:webspace/services/host_user_agent.dart';
import 'package:webspace/services/webview.dart';
import 'package:webspace/services/proxy_binding_engine.dart';
import 'package:webspace/services/process_route.dart';
import 'package:webspace/services/webview_proxy.dart' show ProxyManager;

/// A find's matches: the 0-based ordinal of the one shown, and how many.
typedef FindCount = ({int active, int total});

/// Android finds with Chromium's own finder, which reports through
/// `onFindResultReceived`. On WebKit the plugin's find posts one message per
/// match, text in `<script>` included, enough on a large page for the OS to
/// kill the app; on Linux it has none. There `find_in_page.js` finds.
bool get _findsByScript => !hostIsAndroid;

FindCount? _findCountOf(Object? reply) => switch (reply) {
      {'active': final num active, 'total': final num total} =>
        (active: active.toInt(), total: total.toInt()),
      _ => null,
    };

/// A page in a webview's history: its address and the title it had.
typedef HistoryEntry = ({String url, String? title});

/// The entry one step back in [history], or null at its start.
HistoryEntry? backEntryIn(inapp.WebHistory? history, {required bool isLinux}) {
  final current = history?.currentIndex;
  final list = history?.list;
  if (current == null || list == null) return null;
  if (current < 1 || current > list.length) return null;
  // WebKitGTK and WPE hand the back list nearest-first (they prepend), and the
  // Linux plugin appends it as given, so there the back entries run backwards.
  final item = isLinux ? list.first : list[current - 1];
  final url = item.url?.toString();
  if (url == null || url.isEmpty) return null;
  final title = item.title;
  return (url: url, title: title == null || title.isEmpty ? null : title);
}

/// Marks [settings] to load nothing more from the network where one rule
/// carries a site's own proxy (Android without per-site profiles), and says
/// whether it did; the
/// webview's owner then sends them whole (BUG-022). The plugin destroys a
/// native webview only after it has loaded `about:blank`, and what one the
/// app let go of fetches meanwhile leaves through whatever proxy the rule
/// names next (PROXY-008).
bool markNetworkBlocked(inapp.InAppWebViewSettings settings) {
  if (ProxyManager.binding != ProxyBinding.processWide) return false;
  settings.blockNetworkLoads = true;
  return true;
}

abstract class WebViewController implements LeavingView {
  /// The underlying `inapp.InAppWebViewController` this wrapper is
  /// bound to. Exposed so per-site code paths can pass it as the
  /// `webViewController:` argument to `inapp.CookieManager` methods,
  /// which the WebSpace fork uses to resolve the WebView's bound
  /// container and route cookie ops to its per-container jar.
  inapp.InAppWebViewController get nativeController;

  /// A navigation to [url]; a web address carries the headers the webview
  /// was built with ([WebViewFactory.navigationHeaders]), its site's
  /// language among them (LANG-001).
  Future<void> loadUrl(String url);
  /// False when no load starts: the webview is gone or the platform refused.
  Future<bool> reload();
  Future<Uri?> getUrl();
  Future<String?> getTitle();
  Future<String?> getHtml();
  Future<void> evaluateJavascript(String source);
  /// Evaluate [source] and return whatever the JS expression produced,
  /// JSON-decoded by the platform plugin into a Dart `dynamic`.
  /// Distinct from
  /// [evaluateJavascript] which suffixes the source with `null;` to
  /// neutralize WebKit's "unsupported return type" errors and so
  /// always resolves to `null`.
  Future<Object?> evaluateJavascriptReturning(String source);
  /// Null where the platform reports matches through `onFindResultReceived`
  /// (Android) or the webview is gone; else the matches, answered once.
  Future<FindCount?> findAllAsync({required String find});
  Future<FindCount?> findNext({required bool forward});
  Future<void> clearMatches();
  Future<void> setOptions({
    required bool javascriptEnabled,
    String? userAgent,
    bool? thirdPartyCookiesEnabled,
    bool? incognito,
  });
  Future<void> setThemePreference(Brightness told);
  /// Update the page-text zoom (percent, 100 = unscaled). Used to track
  /// system "font size" accessibility changes after the webview is created.
  Future<void> setTextZoom(int zoomPercent);
  Future<void> goBack();
  Future<bool> canGoBack();
  Future<void> goForward();
  Future<bool> canGoForward();

  /// The page Back would go to, or null at the start of the history.
  Future<HistoryEntry?> backEntry();

  /// Per-instance pause to reduce resource usage.
  ///
  /// On Android: **no-op.** `WebView.onPause()` only does a best-effort pause
  /// of animations and geolocation and **does NOT pause JavaScript** (Android
  /// pauses JS only via the process-global `pauseTimers()`), so per-instance
  /// pause is nearly useless — while cycling the foreground hybrid-composition
  /// SurfaceView through onPause/onResume blanks it on the next paint. JS is
  /// frozen at app-background via [pauseAllJsTimers]; memory pressure disposes.
  ///
  /// On iOS: calls `pauseTimers()`, which the plugin implements per-instance
  /// via an `alert()`-deadlock hack that blocks this WebView's main JS thread.
  ///
  /// Activity that keeps running while paused on **both** platforms:
  ///   - Web Workers and Service Workers
  ///   - network requests already in flight (and any `Set-Cookie` they return)
  ///   - media playback (`<video>` / `<audio>` decoders)
  ///   - WebRTC peer connections, WebSocket frames over the wire
  ///
  /// `pause()` is for resource saving. It is **not a security boundary** — a
  /// page can observe cookies being deleted or proxy being swapped while
  /// paused (e.g. via a Service Worker fetch, or via `document.cookie` diff
  /// on the next `visibilitychange`). To safely mutate global state under
  /// a webview, dispose it instead.
  Future<void> pause();

  Future<void> resume();

  /// Pause JavaScript timers (`setTimeout`/`setInterval`/`requestAnimationFrame`)
  /// process-globally on Android, per-instance on iOS.
  ///
  /// On Android, `WebView.pauseTimers()` is documented as global across all
  /// loaded WebViews. Use this only when the whole app is going to background;
  /// do **not** use it to pause a single site, otherwise you also freeze the
  /// site that's about to become active.
  Future<void> pauseAllJsTimers();

  Future<void> resumeAllJsTimers();

  /// Load nothing more from the network, for the rest of this webview's
  /// life ([markNetworkBlocked]), and stop what it already loads: Chromium
  /// applies the block to a request only as its interception starts, so one
  /// already past it would still go out, through whichever proxy the
  /// process-wide rule names by then (PROXY-008, BUG-037).
  @override
  Future<void> quiet();

  /// Completes once the native webview this controller drove has been
  /// destroyed and can send nothing more: Android keeps a disposed view
  /// loading until it has loaded about:blank, and an icon it fetches
  /// meanwhile leaves through whatever proxy the process-wide rule names by
  /// then (PROXY-008). At once where the plugin destroys a view as it is
  /// disposed.
  @override
  Future<void> destroyed();

  /// Abort any in-flight main-frame load. Used to quiesce chromium
  /// before queuing a follow-up navigation, shrinking the overlap
  /// between in-flight teardown and the next loadUrl.
  Future<void> stopLoading();

  /// Drop the WebView's in-memory cache (decoded image cache + the
  /// HTTP response cache). Tab state stays — the page keeps running,
  /// the back/forward stack is intact. Idempotent: a second call
  /// is a near no-op (the cache is already empty).
  ///
  /// Used by the [SiteLifecyclePromotionEngine] cacheCleared tier to
  /// reclaim memory under OS pressure without losing tab state. Frees
  /// roughly 10-50 MB per webview depending on what was cached.
  Future<void> clearCache();

  /// Forget the certificate errors the user proceeded past. False where the
  /// platform keeps no such table (only Android and Windows have one) or
  /// refused the call.
  Future<bool> clearSslPreferences();

  /// Capture the WebView's navigation state into a serializable byte
  /// blob. Pair with [restoreState] on a freshly-created controller
  /// to re-hydrate the back/forward stack and (on iOS 15+ / macOS
  /// 12+) form-field values. Live JS heap and DOM are NOT preserved.
  ///
  /// Returns null when there's nothing to save (e.g. a webview that
  /// never navigated).
  ///
  /// Platform mapping:
  ///   - Android: `WebView.saveState(Bundle)` — back/forward + scroll.
  ///   - iOS 15+ / macOS 12+: `WKWebView.interactionState` — back/
  ///     forward + form-field values + scroll.
  ///   - Linux (WebKitGTK / WPE): `webkit_web_view_get_session_state`
  ///     + `webkit_web_view_session_state_serialize` — back/forward
  ///     + scroll. Form-field values are NOT preserved (Apple-only).
  Future<Uint8List?> saveState();

  /// Apply [state] (previously returned by [saveState] on the same
  /// site) to this controller. Returns true on success.
  Future<bool> restoreState(Uint8List state);
}

/// Which native call the per-instance [WebViewController.pause] /
/// [WebViewController.resume] makes on a given platform (PAUSE-016).
enum PerInstanceLifecycleCall {
  /// No native call. Android (`WebView.onPause()` doesn't freeze JS and
  /// cycling the SurfaceView blanks it — PAUSE-016) and desktop platforms.
  none,

  /// iOS: `pauseTimers()` / `resumeTimers()` — the plugin's per-instance
  /// `alert()`-deadlock hack, the only per-site JS-freeze lever on iOS.
  timers,
}

/// Pure platform dispatch for per-instance pause/resume. Extracted so the
/// PAUSE-016 Android no-op is unit-testable without a native controller.
PerInstanceLifecycleCall perInstanceLifecycleCallFor({
  required bool isAndroid,
  required bool isIOS,
}) {
  if (debugPerInstanceLifecycleCall case final pinned?) return pinned;
  if (isAndroid) return PerInstanceLifecycleCall.none;
  if (isIOS) return PerInstanceLifecycleCall.timers;
  return PerInstanceLifecycleCall.none;
}

/// The call [perInstanceLifecycleCallFor] answers on every host, so a test
/// on one host can run another's path.
@visibleForTesting
PerInstanceLifecycleCall? debugPerInstanceLifecycleCall;

/// Whether `pauseTimers()` on this platform is the plugin's messageless
/// `alert()` hack rather than a real timer pause. Android has the real API
/// (`WebView.pauseTimers()`); iOS and macOS both implement it by evaluating
/// `alert()` and having the native `WKUIDelegate` withhold its dismissal
/// callback, which is what blocks the page's JS thread.
bool pauseTimersUsesAlertHack({
  required bool isAndroid,
  required bool isIOS,
  required bool isMacOS,
}) =>
    !isAndroid && (isIOS || isMacOS);

/// Per-webview record of whether the `alert()`-hack pause has ever run on it
/// (PAUSE-030), so the hack's own alert can be told apart from a dialog the
/// page asked for.
class PauseTimersHackState {
  bool _issued = false;

  /// True once a `pauseTimers()` that uses the alert hack has been issued on
  /// this webview. Sticky: the hack leaves an alert queued in the page's JS
  /// event loop with no signal for when it was consumed, so there is no point
  /// at which this can be cleared without re-opening the escape.
  bool get pauseWasIssued => _issued;

  void notePauseIssued() => _issued = true;
}

/// Whether a JS alert arriving in Dart is the escaped remains of the
/// `alert()`-hack pause (PAUSE-030) rather than a dialog the page asked for.
///
/// `pauseTimers()` marks the webview paused and evaluates `alert()`; the
/// native delegate swallows that alert for as long as the mark is set.
/// `resumeTimers()` clears the mark on the next site switch, app resume or
/// dispose whether or not the alert has been delivered — and
/// `evaluateJavaScript` queues behind the page's own JS, so on a busy or
/// still-loading page the alert can land after the mark is gone and fall
/// through to the app as a real, messageless system dialog.
///
/// Only an escaped alert can reach this predicate: the native delegate
/// consults Dart only after its own paused check, so while the pause is live
/// the alert never gets here. Answering it therefore releases a JS thread
/// whose pause is already over, rather than cutting one short.
///
/// A page's own main-frame `alert('')` on an already-paused webview is
/// swallowed too. It is indistinguishable from the hack's, and it renders as
/// an empty system dialog carrying no information either way.
bool isEscapedPauseTimersAlert({
  required bool pauseWasIssued,
  required String? message,
  required bool? isMainFrame,
}) =>
    pauseWasIssued && (message ?? '').isEmpty && (isMainFrame ?? true);

/// Writes the fields [WebViewController.setOptions] owns onto the settings a
/// webview was created with; every other field keeps its value.
@visibleForTesting
void applyWebViewOptions(
  inapp.InAppWebViewSettings settings, {
  required bool javascriptEnabled,
  String? userAgent,
  bool? thirdPartyCookiesEnabled,
  bool? incognito,
}) {
  settings
    ..javaScriptEnabled = javascriptEnabled
    ..userAgent = webViewUserAgent(userAgent)
    // Keep Sec-CH-UA*/navigator.userAgentData consistent with the UA
    // string. Webview recreation on UA edits is the primary path
    // (DM-001), so this is a defensive parallel apply for the rare
    // setSettings-only path.
    ..userAgentMetadata = buildUserAgentMetadata(userAgent)
    ..thirdPartyCookiesEnabled = thirdPartyCookiesEnabled ?? false
    ..incognito = incognito ?? false;
}

/// Flushes the HTTP cache every webview and profile share; false when the
/// platform refused.
Future<bool> clearEngineCache() async {
  try {
    await inapp.InAppWebViewController.clearAllCache(includeDiskFiles: true);
    return true;
  } on PlatformException catch (e) {
    LogTag.webView.error('clearAllCache failed: $e');
  } on MissingPluginException catch (e) {
    LogTag.webView.error('clearAllCache failed: $e');
  }
  return false;
}

/// The [WebViewController] over one native webview. Every native call goes
/// through [_native], so a call on a webview that has left the tree is a
/// no-op and a platform refusal reads as "nothing happened".
/// The plugin's process-wide channel, where the fork answers
/// `whenWebViewDestroyed` (PROXY-008).
const _webViewManager =
    MethodChannel('com.pichillilorenzo/flutter_inappwebview_manager');

/// Completes once the native webview the plugin built with [viewId] has
/// been destroyed: on Android only after it has loaded about:blank, on
/// Linux as it is disposed. At once where the plugin has no such call
/// (Apple, which destroys a view as it is disposed) or no view is named.
Future<void> webViewDestroyed(Object? viewId) async {
  final id = switch (viewId) {
    final int id => id,
    final String id => id,
    _ => null,
  };
  if (id == null) return;
  try {
    await _webViewManager.invokeMethod<bool>('whenWebViewDestroyed', {'id': id});
  } on MissingPluginException {
    return;
  }
}

class PlatformWebViewController implements WebViewController {
  final inapp.InAppWebViewController _c;

  /// Set by [ControllerScope] in the frame the plugin disposes [_c]. A call
  /// on a disposed controller asserts in debug and does nothing in release.
  bool _disposed = false;

  /// The webview left the tree; every call after this is a no-op.
  void markDisposed() => _disposed = true;

  /// Shared with the `onJsAlert` handler of the same webview, which needs to
  /// know that this controller issued an alert-hack pause (PAUSE-030).
  final PauseTimersHackState _pauseHack;

  final FileImportDocument? _import;

  /// The settings this webview was created with, kept current by every
  /// update. Each `setSettings` sends this whole object: the plugin sends
  /// every field of what it is given, Android and iOS/macOS apply each one
  /// that differs, and Linux replaces its settings wholesale, so a fresh
  /// object resets whatever it leaves out to the plugin default (BUG-022).
  final inapp.InAppWebViewSettings _settings;

  /// What every load waits for: on Android the native interceptor attaching
  /// to this view, so no document's sub-resources leave before the site's
  /// blockers see them, whichever path issues the first load.
  final Future<void> _loadsAfter;

  /// Whether a load the app issues must not go out, which it has then said
  /// (LEAK-010, LEAK-016). Asked here because Android shows a programmatic
  /// load to no navigation callback.
  final bool Function(String url) _refuses;

  /// The headers a navigation the app issues carries
  /// ([WebViewFactory.navigationHeaders]), for a load [reload] issues again.
  final Map<String, String> _navigationHeaders;

  /// The surface under the site's own webview, which follows the scheme the
  /// page is told; null for a popup.
  final PageBackdrop? _backdrop;

  PlatformWebViewController(
    this._c, {
    required PauseTimersHackState pauseHack,
    required inapp.InAppWebViewSettings settings,
    required Future<void> loadsAfter,
    required bool Function(String url) refuses,
    required Map<String, String> navigationHeaders,
    FileImportDocument? fileImport,
    PageBackdrop? backdrop,
  })  : _pauseHack = pauseHack,
        _settings = settings,
        _loadsAfter = loadsAfter,
        _refuses = refuses,
        _navigationHeaders = navigationHeaders,
        _import = fileImport,
        _backdrop = backdrop;

  /// Null when the webview is gone or the platform refused: a native
  /// failure arrives as [PlatformException], a torn-down platform view as
  /// [MissingPluginException], and a method the platform's plugin lacks as
  /// [UnimplementedError] from the platform interface.
  Future<T?> _native<T>(Future<T?> Function() call) async {
    if (_disposed) return null;
    try {
      return await call();
    } on PlatformException catch (e) {
      LogTag.webView.debug('Native call refused: $e', sensitive: true);
      return null;
    } on MissingPluginException {
      return null;
    } on UnimplementedError {
      return null;
    }
  }

  /// A navigation, issued once [_loadsAfter] has.
  Future<T?> _load<T>(Future<T?> Function() call) async {
    await _loadsAfter;
    return _native(call);
  }

  @override
  inapp.InAppWebViewController get nativeController => _c;

  @override
  Future<void> loadUrl(String url) async {
    // HTTP headers are only meaningful for http(s) schemes. Attaching them to
    // non-HTTP URLs (chrome://, about:, file://, data:, javascript:) routes
    // the request through the WebView's HTTP path and can get rejected as
    // "invalid URL".
    final isHttp = url.startsWith('http://') || url.startsWith('https://');
    await loadRequest(inapp.URLRequest(
      url: inapp.WebUri(url),
      headers: isHttp && _navigationHeaders.isNotEmpty ? _navigationHeaders : null,
    ));
  }

  /// [request] as the webview's next navigation, headers and all.
  Future<void> loadRequest(inapp.URLRequest request) async {
    if (_refuses(request.url?.rawValue ?? '')) return;
    final fileImport = _import;
    if (fileImport != null &&
        fileImport.isLoadOf(request.url?.rawValue ?? '')) {
      await loadHtml(fileImport.html, baseUrl: fileImport.url);
      return;
    }
    await _load(() => _c.loadUrl(urlRequest: request));
  }

  /// [html] rendered against [baseUrl], as `initialData` would.
  Future<bool> loadHtml(String html, {required String baseUrl}) async =>
      await _load(() => _c
          .loadData(
            data: html,
            mimeType: 'text/html',
            encoding: 'utf-8',
            baseUrl: inapp.WebUri(baseUrl),
          )
          .then((_) => true)) ??
      false;

  @override
  Future<bool> reload() async {
    final fileImport = _import;
    if (fileImport != null &&
        FileImportDocument.rendersOnReload(isAndroid: hostIsAndroid)) {
      return loadHtml(fileImport.html, baseUrl: fileImport.url);
    }
    // WebKit reloads the document on screen, so mid-navigation it drops the
    // load the user is waiting on, or does nothing before the first page
    // commits. A load in flight is issued again instead, which replaces it.
    if (await _native(_c.isLoading) ?? false) {
      if (await _native(_c.getUrl) case final url?
          when url.isScheme('http') || url.isScheme('https')) {
        await loadRequest(
            inapp.URLRequest(url: url, headers: _navigationHeaders));
        return true;
      }
    }
    return await _load(() => _c.reload().then((_) => true)) ?? false;
  }

  @override
  Future<Uri?> getUrl() => _native(_c.getUrl);

  @override
  Future<String?> getTitle() async => await _native(_c.getTitle);

  @override
  Future<String?> getHtml() async => await _native(_c.getHtml);

  @override
  Future<void> evaluateJavascript(String source) =>
      _native(() => _c.evaluateJavascript(source: '$source\n;null;'));

  @override
  Future<Object?> evaluateJavascriptReturning(String source) =>
      _native(() => _c.evaluateJavascript(source: source));

  Future<FindCount?> _find(
      {required String op, String query = '', bool forward = true}) async {
    final reply = await evaluateJavascriptReturning(PageJs.findInPage
        .withConfig({'op': op, 'query': query, 'forward': forward}));
    return _findCountOf(reply);
  }

  @override
  Future<FindCount?> findAllAsync({required String find}) async {
    if (_findsByScript) return _find(op: 'search', query: find);
    await _native(() => _c.findAllAsync(find: find));
    return null;
  }

  @override
  Future<FindCount?> findNext({required bool forward}) async {
    if (_findsByScript) return _find(op: 'next', forward: forward);
    await _native(() => _c.findNext(forward: forward));
    return null;
  }

  @override
  Future<void> clearMatches() async {
    if (_findsByScript) {
      await _find(op: 'clear');
      return;
    }
    await _native(_c.clearMatches);
  }

  @override
  Future<void> setOptions({
    required bool javascriptEnabled,
    String? userAgent,
    bool? thirdPartyCookiesEnabled,
    bool? incognito,
  }) {
    applyWebViewOptions(
      _settings,
      javascriptEnabled: javascriptEnabled,
      userAgent: userAgent,
      thirdPartyCookiesEnabled: thirdPartyCookiesEnabled,
      incognito: incognito,
    );
    // The OS text size can change between creation and this call, before
    // didChangeTextScaleFactor can reach the controller.
    _settings.textZoom = WebViewFactory.systemTextZoomPercent();
    return _native(() => _c.setSettings(settings: _settings));
  }

  @override
  Future<void> setThemePreference(Brightness told) async {
    _backdrop?.tell(told);
    if (_backdrop?.swipePane case final pane
        when hostIsIOS && pane != _settings.navigationGestureBackdropColor) {
      _settings.navigationGestureBackdropColor = pane;
      await _native(() => _c.setSettings(settings: _settings));
    }
    // Rotate the DOCUMENT_START user script so future page loads
    // (including controller.reload()) re-run the shim. Without this,
    // a refresh drops the matchMedia override and `<meta name=
    // "color-scheme">` and the page falls back to its own default
    // (typically light), since onUrlChanged dedups same-URL events
    // and skips its own evaluateJavascript reapplication.
    await _rotateShim(
        LiveShim.themeColorScheme, shim: buildThemeColorSchemeShim(told));
  }

  @override
  Future<void> setTextZoom(int zoomPercent) async {
    if (hostIsAndroid) {
      _settings.textZoom = zoomPercent;
      await _native(() => _c.setSettings(settings: _settings));
      return;
    }
    // iOS/macOS: WKWebView has no textZoom setting. Rotate the
    // DOCUMENT_START user script so future page loads pick up the new
    // value, then update the style element on the current page.
    await _rotateShim(LiveShim.systemTextZoom, shim: buildTextZoomShim(zoomPercent));
  }

  /// Ends the cache-first mode this webview was created in (Android's
  /// `cacheMode`; Apple's lives on the first request alone), so what loads
  /// next revalidates as any page does.
  Future<void> leaveCacheFirst() async {
    if (!hostIsAndroid) return;
    _settings.cacheMode = inapp.CacheMode.LOAD_DEFAULT;
    await _native(() => _c.setSettings(settings: _settings));
  }

  Future<void> _rotateShim(LiveShim live, {required String shim}) async {
    await _native(
        () => _c.removeUserScriptsByGroupName(groupName: live.group.groupName));
    await _native(() => _c.addUserScript(userScript: pageShim(live.group, js: shim)));
    await evaluateJavascript(shim);
  }

  @override
  Future<void> goBack() => _native(_c.goBack);

  @override
  Future<bool> canGoBack() async => await _native(_c.canGoBack) ?? false;

  @override
  Future<void> goForward() => _native(_c.goForward);

  @override
  Future<bool> canGoForward() async =>
      await _native(_c.canGoForward) ?? false;

  @override
  Future<HistoryEntry?> backEntry() async => backEntryIn(
      await _native(_c.getCopyBackForwardList),
      isLinux: hostIsLinux);

  @override
  Future<void> pause() async {
    // PAUSE-016: Android is a no-op. `WebView.onPause()` doesn't pause JS (only
    // the process-global `pauseTimers()` does), so per-instance pause buys
    // nothing for the JS-freeze goal — yet cycling the foreground hybrid-
    // composition SurfaceView through onPause/onResume leaves it blank on the
    // next paint (the white-screen bug). App-lifecycle backgrounding freezes JS
    // via the global `pauseAllJsTimers()`; memory pressure disposes.
    switch (perInstanceLifecycleCallFor(
        isAndroid: hostIsAndroid, isIOS: hostIsIOS)) {
      case PerInstanceLifecycleCall.none:
        return;
      case PerInstanceLifecycleCall.timers:
        _pauseHack.notePauseIssued();
        await _native(_c.pauseTimers);
    }
  }

  @override
  Future<void> resume() async {
    // Mirror of [pause] (PAUSE-016): no-op on Android.
    switch (perInstanceLifecycleCallFor(
        isAndroid: hostIsAndroid, isIOS: hostIsIOS)) {
      case PerInstanceLifecycleCall.none:
        return;
      case PerInstanceLifecycleCall.timers:
        await _native(_c.resumeTimers);
    }
  }

  @override
  Future<void> pauseAllJsTimers() {
    // On iOS and macOS there is no process-global lever: this lands on the
    // same per-instance alert hack as [pause] and leaves the same escapable
    // alert behind (PAUSE-030).
    if (pauseTimersUsesAlertHack(
        isAndroid: hostIsAndroid, isIOS: hostIsIOS, isMacOS: hostIsMacOS)) {
      _pauseHack.notePauseIssued();
    }
    return _native(_c.pauseTimers);
  }

  @override
  Future<void> resumeAllJsTimers() => _native(_c.resumeTimers);

  /// The windows this page opened, each with how its host closes it.
  final _popups = <PlatformWebViewController, void Function()>{};

  /// [popup] runs as this webview's site, on the route this one holds, so it
  /// stops loading and closes when this one is told to.
  void adopt(PlatformWebViewController popup, {required void Function() close}) =>
      _popups[popup] = close;

  /// [popup] closed on its own.
  void disown(PlatformWebViewController popup) => _popups.remove(popup);

  /// The popups [quiet] closed, which run on this webview's route until
  /// their own native views are destroyed.
  final _closedPopups = <PlatformWebViewController>[];

  @override
  Future<void> quiet() async {
    final popups = {..._popups};
    _popups.clear();
    for (final MapEntry(key: popup, value: close) in popups.entries) {
      await popup.quiet();
      close();
      _closedPopups.add(popup);
    }
    if (!markNetworkBlocked(_settings)) return;
    await _native(() => _c.setSettings(settings: _settings));
    await stopLoading();
  }

  @override
  Future<void> destroyed() async {
    await Future.wait([
      webViewDestroyed(_c.getViewId()),
      for (final popup in _closedPopups) popup.destroyed(),
    ]);
  }

  @override
  Future<void> stopLoading() => _native(_c.stopLoading);

  @override
  Future<void> clearCache() => _native(_c.clearCache);

  @override
  Future<bool> clearSslPreferences() async =>
      await _native(() => _c.clearSslPreferences().then((_) => true)) ?? false;

  @override
  Future<Uint8List?> saveState() async => await _native(_c.saveState);

  @override
  Future<bool> restoreState(Uint8List state) async =>
      await _load(() => _c.restoreState(state)) ?? false;
}

/// Marks the [PlatformWebViewController] of the webview under it disposed when that
/// webview leaves the tree, the frame the plugin disposes the native
/// controller. Sits directly over the `InAppWebView` and carries its key, so
/// the two elements live and die together.
class ControllerScope extends StatefulWidget {
  const ControllerScope({
    super.key,
    required this.onUnmount,
    required this.child,
  });

  final VoidCallback onUnmount;
  final Widget child;

  @override
  State<ControllerScope> createState() => _ControllerScopeState();
}

class _ControllerScopeState extends State<ControllerScope> {
  // The plugin keeps answering through the callbacks of the widget that
  // created the native view, so a later widget's callback never names it.
  late final VoidCallback _onUnmount;

  @override
  void initState() {
    super.initState();
    _onUnmount = widget.onUnmount;
  }

  @override
  void dispose() {
    _onUnmount();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Interpret a renderer-health probe result. The probe reads
/// `document.body.offsetHeight`: a live renderer returns a number — `0`
/// (about:blank), `-1` (document/body not built yet, still loading), or a
/// positive height. A dead renderer (iOS content-process jettisoned,
/// Android renderer killed) makes `evaluateJavascript` throw, surfaced as a
/// `null` result by [WebViewController.evaluateJavascriptReturning]. Only
/// `null` means gone; every numeric value is alive.
bool rendererProbeIndicatesGone(Object? probeResult) => probeResult == null;
