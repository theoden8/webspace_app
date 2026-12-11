import 'package:flutter/services.dart';
import 'package:webspace/controllers/surface_repaint_controller.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/services/webview_back.dart';
import 'package:webspace/services/back_gesture_engine.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/services/webview_controller.dart';
import 'package:webspace/settings/app_prefs.dart';

/// What the back gesture asks of the page.
abstract interface class BackGestureHost {
  bool get mounted;
  bool get kioskLocked;

  /// A drawer is over the page: the legacy drawer, or a phone's sidebar
  /// opened over it.
  bool get drawerOpen;

  /// Whether opening navigation opens a drawer over the page, which the
  /// next gesture may escalate from.
  bool get navigationIsDrawer;

  /// The menu the gesture would open is already on screen beside the page:
  /// a docked sidebar (TAB-036).
  bool get navigationShown;
  void closeDrawer();

  /// The controller of the site on screen, or null.
  WebViewController? get shownController;

  /// At the start of a tab's history: hands back to the tab that opened it,
  /// or closes it, and says whether it did (TAB-007, TAB-019).
  Future<bool> backAtTabStart();

  Future<void> openNavigationMenu();
}

/// The system back gesture over the page (NAV-001, NAV-009): walk the
/// webview's history, then by the user's choice open app navigation, and from
/// a drawer it opened, leave the app.
class BackGestureController {
  BackGestureController({
    required BackGestureHost host,
    required SurfaceRepaintController surface,
  })  : _host = host,
        _surface = surface;

  final BackGestureHost _host;
  final SurfaceRepaintController _surface;
  final _backGuard = ReentryGuard();

  /// Any drawer that closes was the gesture's to escalate from no longer.
  void drawerChanged({required bool open}) {
    if (!open) _drawerOpenedByBackGesture = false;
  }

  // NAV-009: what the back gesture does at the start of a site's history.
  // Off by default — the gesture only walks webview history (issue #369);
  // turning it on opens the drawer there, and again to leave the app (#431).
  // Pinned off where the setting is not offered.
  BackAtHistoryStart get _backAtHistoryStart =>
      _backAtHistoryStartOffered && AppPref.backOpensMenu.value
          ? BackAtHistoryStart.openMenu
          : BackAtHistoryStart.ignore;

  bool get _backAtHistoryStartOffered => backAtHistoryStartConfigurable(
        isIOS: hostIsIOS,
        isMacOS: hostIsMacOS,
      );

  // True while the drawer showing is the one the back gesture itself opened.
  // Only that drawer escalates to leaving the app on the next gesture.
  bool _drawerOpenedByBackGesture = false;

  Future<void> _openNavigationFromBackGesture() async {
    _drawerOpenedByBackGesture = _host.navigationIsDrawer;
    await _host.openNavigationMenu();
  }

  /// Resolve one back gesture: the Android system back button, or a pushable
  /// route's pop.
  Future<void> handle() async {
    await _backGuard.run(() async {
      final drawerOpen = _host.drawerOpen;
      final controller = _host.shownController;
      // Android's canGoBack() is reliable (including for pushState/SPA
      // entries on Chromium). Trust it directly: URL-comparison can
      // false-positive when goBack() succeeds but the navigation
      // hasn't propagated within the timeout. iOS/macOS decide from the
      // URL diff instead, so they don't sample it at all.
      final canGoBack = !drawerOpen && controller != null && hostIsAndroid
          ? await controller.canGoBack()
          : false;
      if (!_host.mounted) return;
      final action = decideBackGesture(
        drawerOpen: drawerOpen,
        drawerOpenedByGesture: _drawerOpenedByBackGesture,
        drawerAvailable: !_host.kioskLocked,
        hasWebView: controller != null,
        trustsCanGoBack: hostIsAndroid,
        canGoBack: canGoBack,
        atHistoryStart: _backAtHistoryStart,
        canExitApp: hostIsAndroid,
        navigationShown: _host.navigationShown,
      );
      // At the start of the page history the gesture is still spendable: a
      // tab the user opened from another tab closes and hands back to it
      // (TAB-007). Only then does NAV-001 / NAV-009 get the gesture.
      if ((action == BackGestureAction.ignore ||
              action == BackGestureAction.openDrawer) &&
          controller != null &&
          !drawerOpen) {
        if (await _host.backAtTabStart()) return;
        if (!_host.mounted) return;
      }
      switch (action) {
        case BackGestureAction.ignore:
          LogTag.navigation.debug('Back gesture: nothing to do, ignoring');
          break;
        case BackGestureAction.closeDrawer:
          LogTag.navigation.debug('Back gesture: closing open drawer');
          _host.closeDrawer();
          break;
        case BackGestureAction.closeDrawerAndExit:
          LogTag.navigation.debug(
              'Back gesture: closing drawer and leaving app');
          _host.closeDrawer();
          await SystemNavigator.pop();
          break;
        case BackGestureAction.openDrawer:
          LogTag.navigation.debug('Back gesture: no history, opening navigation');
          await _openNavigationFromBackGesture();
          break;
        case BackGestureAction.exitApp:
          LogTag.navigation.debug('Back gesture: nothing left to go back to, leaving app');
          await SystemNavigator.pop();
          break;
        case BackGestureAction.goBack:
          await _goBackAndRepaint(controller!);
          LogTag.navigation.debug('Back gesture: navigated back (canGoBack)');
          break;
        case BackGestureAction.attemptGoBack:
          // iOS/macOS: canGoBack() can return false for pushState
          // entries, so attempt goBack() unconditionally and use URL
          // comparison as the authoritative check.
          final step = await stepBack(controller!,
              trustsCanGoBack: false,
              goBack: () => _goBackAndRepaint(controller),
              live: () => _host.mounted);
          if (step == BackStep.abandoned) return;
          final urlChanged = step == BackStep.moved;
          LogTag.navigation.debug(urlChanged
              ? 'Back gesture: navigated back'
              : 'Back gesture: URL unchanged');
          if (!urlChanged) {
            // Same rule as the Android branch above, reached the only way
            // Apple can reach it: the URL did not move, so the tab is at the
            // start of its own history.
            if (await _host.backAtTabStart()) return;
            if (!_host.mounted) return;
          }
          final next = decideAfterAttemptedGoBack(
            urlChanged: urlChanged,
            drawerAvailable: !_host.kioskLocked,
            atHistoryStart: _backAtHistoryStart,
            navigationShown: _host.navigationShown,
          );
          if (next == BackGestureAction.openDrawer) {
            LogTag.navigation.debug('Back gesture: no history, opening navigation');
            await _openNavigationFromBackGesture();
          }
          break;
      }
    });
  }

  /// Navigate the visible webview back one history entry, then recomposite the
  /// Android surface. A back/forward-cache restore re-attaches a fresh
  /// hybrid-composition SurfaceView that can come back blank-white, and back
  /// navigation passes through neither `activate` nor `onControllerReady`
  /// (the existing nudge chokepoints), so it would otherwise stay uncovered.
  /// No-op off Android.
  Future<void> _goBackAndRepaint(WebViewController controller) async {
    await controller.goBack();
    _surface.nudge('back');
  }

  /// The menu's Back and its key: one step back in the page's history, the
  /// step the gesture takes (NAV-002), and at its start the tab's way back
  /// (TAB-019, TAB-007). Never the drawer or leaving the app: those are the
  /// gesture's alone (NAV-009).
  Future<void> goBackIfPossible() async {
    await _backGuard.run(() async {
      final controller = _host.shownController;
      if (controller == null) return;
      final step = await stepBack(controller,
          trustsCanGoBack: hostIsAndroid,
          goBack: () => _goBackAndRepaint(controller),
          live: () => _host.mounted);
      if (step != BackStep.atStart) return;
      LogTag.navigation.debug('Back button: at the start of the page history');
      await _host.backAtTabStart();
    });
  }

  /// [_goBackAndRepaint]'s other way: a forward step restores from the same
  /// cache.
  Future<void> _goForwardAndRepaint(WebViewController controller) async {
    await controller.goForward();
    _surface.nudge('forward');
  }

  /// Back's undo, from its key (NAV-014): one step forward where the page
  /// has one.
  Future<void> goForwardIfPossible() async {
    final controller = _host.shownController;
    if (controller == null || !await controller.canGoForward()) return;
    await _goForwardAndRepaint(controller);
  }
}
