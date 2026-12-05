import 'package:webspace/settings/site_theme_color.dart';

/// The colours a site's web app manifest names (PWA-005): what a browser that
/// installs it paints its bars ([theme]) and its launch screen
/// ([background]) with.
typedef SiteManifest = ({SiteThemeColor? theme, SiteThemeColor? background});

/// What a site's JSON stores of [manifest]: each colour as `#rrggbb`.
Map<String, String> storedManifest(SiteManifest manifest) => {
      if (manifest.theme case final theme?) 'theme': theme.stored,
      if (manifest.background case final background?)
        'background': background.stored,
    };

/// The manifest a site's JSON stored as [raw], or null when it stored none
/// this build can read.
SiteManifest? readStoredManifest(Object? raw) {
  if (raw is! Map) return null;
  SiteThemeColor? color(Object? v) =>
      v is String ? SiteThemeColor.parse(v) : null;
  final manifest =
      (theme: color(raw['theme']), background: color(raw['background']));
  return manifest.theme == null && manifest.background == null
      ? null
      : manifest;
}
