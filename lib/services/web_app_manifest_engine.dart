/// A site's web app manifest (PWA-005): which manifest a page links may speak
/// for its site, and the colours it names. Pure Dart: the watcher reports
/// the link, the webview fetches through the site's proxy and blockers, this
/// file decides.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:webspace/services/url_host.dart';
import 'package:webspace/settings/site_manifest.dart';
import 'package:webspace/settings/site_theme_color.dart';

/// Largest manifest read, in bytes. Real ones are a few KiB.
const int kMaxManifestBytes = 64 * 1024;

/// What reading a page's manifest link came to.
sealed class ManifestReading {
  const ManifestReading();
}

/// The manifest was read: the colours it names, or null for none.
final class ManifestRead extends ManifestReading {
  const ManifestRead(this.manifest);
  final SiteManifest? manifest;
}

/// Nothing was read, so what the site holds stays: the link or its document
/// is not the site's, or the fetch came back with nothing.
final class ManifestUnread extends ManifestReading {
  const ManifestUnread();
}

/// The colours [body], a manifest's text, names, or null when it names none
/// this build can read or is not a JSON object. A browser paints its bars
/// opaque, so a colour's alpha is dropped ([SiteThemeColor.parse]).
SiteManifest? readWebAppManifest(String body) {
  final Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (json is! Map) return null;
  SiteThemeColor? color(Object? v) =>
      v is String ? SiteThemeColor.parse(v) : null;
  final manifest = (
    theme: color(json['theme_color']),
    background: color(json['background_color']),
  );
  return manifest.theme == null && manifest.background == null
      ? null
      : manifest;
}

/// The manifest the page at [documentUrl] links at [href], for the site at
/// [siteUrl]. Only a page of the site, linking a manifest on the site's own
/// domain over http(s), speaks for it. [fetch] reads at most
/// [kMaxManifestBytes] through the site's proxy and blockers.
Future<ManifestReading> discoverManifest(
  String href, {
  required String documentUrl,
  required String siteUrl,
  required Future<Uint8List?> Function(Uri manifest) fetch,
}) async {
  final link = Uri.tryParse(href);
  if (link == null || (link.scheme != 'http' && link.scheme != 'https')) {
    return const ManifestUnread();
  }
  final site = getNormalizedDomain(siteUrl);
  if (site.isEmpty ||
      getNormalizedDomain(documentUrl) != site ||
      getNormalizedDomain(link.toString()) != site) {
    return const ManifestUnread();
  }
  final bytes = await fetch(link);
  if (bytes == null) return const ManifestUnread();
  return ManifestRead(readWebAppManifest(utf8.decode(bytes, allowMalformed: true)));
}
