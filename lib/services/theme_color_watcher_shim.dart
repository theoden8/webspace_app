import 'package:webspace/services/page_js.dart';
import 'package:webspace/settings/site_theme_color.dart';

/// JS handler the watcher calls with the top document's theme colour.
const String kThemeColorHandler = 'wsThemeColor';

/// Reports the top document's `<meta name="theme-color">` (PWA-002).
String buildThemeColorWatcherShim() =>
    PageJs.themeColorWatcher.withConfig({'handler': kThemeColorHandler});

/// Where a site's own webview reports the colour its pages ask for: null
/// when the page asks for none. Set only where the site runs as an installed
/// app.
class SiteThemeTarget {
  const SiteThemeTarget({required this.onColor});

  final void Function(SiteThemeColor? color) onColor;
}
