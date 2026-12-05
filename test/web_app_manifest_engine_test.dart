import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/web_app_manifest_engine.dart';
import 'package:webspace/settings/site_manifest.dart';
import 'package:webspace/settings/site_theme_color.dart';

const _site = 'https://mail.example.com/';

/// A fetch that serves [body] and records every manifest it was asked for.
({List<Uri> asked, Future<Uint8List?> Function(Uri) fetch}) _serving(
    String? body) {
  final asked = <Uri>[];
  return (
    asked: asked,
    fetch: (Uri manifest) async {
      asked.add(manifest);
      return body == null ? null : Uint8List.fromList(utf8.encode(body));
    },
  );
}

SiteThemeColor? _c(String hex) => SiteThemeColor.parse(hex);

void main() {
  group('readWebAppManifest (PWA-005)', () {
    test('reads the theme and background colours, opaque', () {
      expect(
        readWebAppManifest(
            '{"name":"Mail","theme_color":"#1A73E8","background_color":"#ffffff80"}'),
        (theme: _c('#1a73e8'), background: _c('#ffffff')),
      );
      expect(readWebAppManifest('{"background_color":"rgb(32, 33, 36)"}'),
          (theme: null, background: _c('#202124')));
    });

    test('a manifest naming no colour it can read is none', () {
      for (final body in [
        '{}',
        '{"name":"Mail"}',
        '{"theme_color":"chartreuse"}',
        '{"theme_color":7}',
        '[]',
        '"#ffffff"',
        'not json',
        '',
      ]) {
        expect(readWebAppManifest(body), isNull, reason: body);
      }
    });
  });

  group('discoverManifest (PWA-005)', () {
    test('reads a manifest of the site a page of the site links', () async {
      final s = _serving('{"theme_color":"#1a73e8"}');
      final reading = await discoverManifest(
        'https://static.example.com/app.webmanifest',
        documentUrl: 'https://mail.example.com/inbox',
        siteUrl: _site,
        fetch: s.fetch,
      );
      expect(s.asked, [Uri.parse('https://static.example.com/app.webmanifest')]);
      expect(reading, isA<ManifestRead>().having(
          (r) => r.manifest, 'manifest', (theme: _c('#1a73e8'), background: null)));
    });

    test('fetches nothing for a link or a page off the site, or not http(s)',
        () async {
      for (final (href, document) in [
        ('https://cdn.other.net/m.json', 'https://mail.example.com/'),
        ('https://mail.example.com/m.json', 'https://accounts.other.net/login'),
        ('javascript:alert(1)', 'https://mail.example.com/'),
        ('data:application/json,{}', 'https://mail.example.com/'),
        ('not a url %%', 'https://mail.example.com/'),
      ]) {
        final s = _serving('{"theme_color":"#1a73e8"}');
        final reading = await discoverManifest(href,
            documentUrl: document, siteUrl: _site, fetch: s.fetch);
        expect(reading, isA<ManifestUnread>(), reason: href);
        expect(s.asked, isEmpty, reason: href);
      }
    });

    test('a fetch that brings nothing leaves what the site holds; one that '
        'brings a manifest without colours clears it', () async {
      final none = await discoverManifest('https://mail.example.com/m.json',
          documentUrl: _site, siteUrl: _site, fetch: _serving(null).fetch);
      expect(none, isA<ManifestUnread>());
      final empty = await discoverManifest('https://mail.example.com/m.json',
          documentUrl: _site, siteUrl: _site, fetch: _serving('{}').fetch);
      expect(empty,
          isA<ManifestRead>().having((r) => r.manifest, 'manifest', isNull));
    });
  });

  group('stored manifest (PWA-005)', () {
    test('round-trips, and reads what it cannot parse as none', () {
      const SiteManifest? none = null;
      final m = (theme: _c('#1a73e8'), background: _c('#ffffff'));
      expect(storedManifest(m), {'theme': '#1a73e8', 'background': '#ffffff'});
      expect(readStoredManifest(storedManifest(m)), m);
      expect(readStoredManifest({'theme': 'chartreuse'}), none);
      expect(readStoredManifest('#ffffff'), none);
      expect(readStoredManifest(null), none);
    });
  });
}
