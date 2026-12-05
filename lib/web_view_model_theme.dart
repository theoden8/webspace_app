import 'dart:async';

import 'package:webspace/services/site_overrides.dart';
import 'package:webspace/services/theme_color_watcher_shim.dart';
import 'package:webspace/settings/site_manifest.dart';
import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/web_view_model.dart';

/// How a site that runs as an installed app colours the app around it
/// (PWA-002, PWA-006, PWA-007), and what its pages are told (PWA-001,
/// PWA-004).
extension WebViewModelTheme on WebViewModel {
  /// Whether its pages are told it runs installed (PWA-001, PWA-004).
  bool get effectiveStandalone => resolveStandalone(
      installedApp: installedApp,
      trackingProtection: trackingProtectionEnabled,
      presentedUserAgent: effectiveUserAgentOrNull);

  /// The colour the app's bar takes for this site, or null for the app's
  /// own: the page's, else its manifest's (PWA-006).
  SiteThemeColor? get barTint =>
      installedApp ? themeColor ?? manifest?.theme : null;

  /// The colour over this site's webview until its first page shows, or
  /// null for none: its manifest's background (PWA-007).
  SiteThemeColor? get launchColor =>
      installedApp && !pageShown ? manifest?.background : null;

  /// Take [color] as what the page on screen asks for. True when it changed
  /// anything, for the caller to repaint and persist.
  bool offerThemeColor(SiteThemeColor? color) {
    if (themeColor == color) return false;
    themeColor = color;
    return true;
  }

  /// Take [found] as what the site's manifest names. True when it changed
  /// anything, for the caller to repaint and persist.
  bool offerManifest(SiteManifest? found) {
    if (manifest == found) return false;
    manifest = found;
    return true;
  }

  /// The slot's webview has shown a page, so the launch colour goes.
  void notePageShown() {
    if (pageShown) return;
    pageShown = true;
    stateSetterF?.call();
  }

  /// Where a webview running as this site reports what it learns of this
  /// site's colours: checked against this site's domain and kept on this
  /// site, one receiver for both, so a page of one site cannot colour
  /// another (PWA-005). A slot that runs a hosted tab asks the hosted site
  /// (LIR-018). Null where the site does not run as an installed app.
  /// [save] persists what changed.
  SiteThemeTarget? themeTarget({required Future<void> Function() save}) {
    if (!installedApp) return null;
    void learned({required bool changed}) {
      if (!changed) return;
      stateSetterF?.call();
      unawaited(save());
    }

    return SiteThemeTarget(
      siteUrl: initUrl,
      onColor: (color) => learned(changed: offerThemeColor(color)),
      onManifest: (found) => learned(changed: offerManifest(found)),
    );
  }
}
