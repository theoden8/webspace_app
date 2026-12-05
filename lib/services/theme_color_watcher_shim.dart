import 'dart:async';

import 'package:flutter_inappwebview/flutter_inappwebview.dart' as inapp;
import 'package:webspace/services/icon_service.dart';
import 'package:webspace/services/page_js.dart';
import 'package:webspace/services/web_app_manifest_engine.dart';
import 'package:webspace/services/webview_blocking.dart';
import 'package:webspace/services/webview_config.dart';
import 'package:webspace/settings/site_manifest.dart';
import 'package:webspace/settings/site_theme_color.dart';

/// JS handler the watcher calls with the top document's theme colour.
const String kThemeColorHandler = 'wsThemeColor';

/// JS handler the watcher calls with the manifest the top document links.
const String kManifestLinkHandler = 'wsManifestLink';

/// Reports the top document's `<meta name="theme-color">` (PWA-002).
String buildThemeColorWatcherShim() =>
    PageJs.themeColorWatcher.withConfig({'handler': kThemeColorHandler});

/// Reports the web app manifest the top document links (PWA-005).
String buildManifestLinkWatcherShim() =>
    PageJs.manifestLinkWatcher.withConfig({'handler': kManifestLinkHandler});

/// Where a site's own webview reports the colours it learns: the one its
/// page asks for, null when the page asks none (PWA-002), and the ones its
/// manifest names, null when it names none (PWA-005). Set only where the
/// site runs as an installed app.
class SiteThemeTarget {
  const SiteThemeTarget({
    required this.siteUrl,
    required this.onColor,
    required this.onManifest,
  });

  /// The site's home, whose domain a manifest must be on.
  final String siteUrl;
  final void Function(SiteThemeColor? color) onColor;
  final void Function(SiteManifest? manifest) onManifest;
}

/// Answers the watchers' reports on [controller] into [target]: the page's
/// colour (PWA-002), and the manifest it links, read once per manifest per
/// webview through the site's proxy and blockers (PWA-005).
void answerSiteTheme(
  inapp.InAppWebViewController controller, {
  required SiteThemeTarget target,
  required WebViewConfig config,
}) {
  controller.addJavaScriptHandler(
    handlerName: kThemeColorHandler,
    callback: (inapp.JavaScriptHandlerFunctionData call) {
      if (!call.isMainFrame) return null;
      final raw = call.args.isEmpty ? null : call.args.first;
      target.onColor(raw is String ? SiteThemeColor.parse(raw) : null);
      return null;
    },
  );
  final readManifests = <String>{};
  controller.addJavaScriptHandler(
    handlerName: kManifestLinkHandler,
    callback: (inapp.JavaScriptHandlerFunctionData call) {
      if (!call.isMainFrame) return null;
      final href = call.args.isEmpty ? null : call.args.first;
      if (href is! String || !readManifests.add(href)) return null;
      final documentUrl = call.requestUrl.toString();
      unawaited(discoverManifest(
        href,
        documentUrl: documentUrl,
        siteUrl: target.siteUrl,
        fetch: (manifest) => fetchPageLinkedBytes(
          manifest.toString(),
          documentHost: call.requestUrl.host,
          proxy: config.posture.container.proxy,
          maxBytes: kMaxManifestBytes,
          allowed: (to) => pageIconRequestAllowed(config,
              target: to, documentUrl: documentUrl, requestType: 'other'),
        ),
      ).then((reading) => switch (reading) {
            ManifestRead(:final manifest) => target.onManifest(manifest),
            ManifestUnread() => null,
          }));
      return null;
    },
  );
}
