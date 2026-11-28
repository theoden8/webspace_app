import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/web_view_model.dart';

/// How a site that runs as an installed app colours the app around it
/// (PWA-002).
extension WebViewModelTheme on WebViewModel {
  /// The colour the app's bar takes for this site, or null for the app's own.
  SiteThemeColor? get barTint => installedApp ? themeColor : null;

  /// Take [color] as what the page on screen asks for. True when it changed
  /// anything, for the caller to repaint and persist.
  bool offerThemeColor(SiteThemeColor? color) {
    if (themeColor == color) return false;
    themeColor = color;
    return true;
  }
}
