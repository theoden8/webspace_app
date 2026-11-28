import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_theme.dart';

WebViewModel _roundTrip(WebViewModel m) =>
    WebViewModel.fromJson(m.toJson(), stateSetterF: null);

void main() {
  group('SiteThemeColor (PWA-002)', () {
    test('reads the forms a page and a 2D context give, opaque', () {
      for (final (raw, stored) in [
        ('#1A73E8', '#1a73e8'),
        ('#abc', '#aabbcc'),
        ('#abcd', '#aabbcc'),
        ('#1a73e880', '#1a73e8'),
        (' rgb(26, 115, 232) ', '#1a73e8'),
        ('rgba(26, 115, 232, 0.5)', '#1a73e8'),
        ('rgb(26 115 232 / 50%)', '#1a73e8'),
        ('#000000', '#000000'),
      ]) {
        expect(SiteThemeColor.parse(raw)?.stored, stored, reason: raw);
      }
    });

    test('refuses what is not a colour it can read', () {
      for (final raw in [
        '',
        'red',
        '#12',
        '#12345',
        '#ggg',
        'rgb(256, 0, 0)',
        'rgb(1, 2)',
        'url(#a)',
      ]) {
        expect(SiteThemeColor.parse(raw), isNull, reason: raw);
      }
    });

    test('a colour is opaque, as the bar draws it', () {
      expect(SiteThemeColor.parse('#1a73e800')!.color.a, 1.0);
    });
  });

  group('the installed-app switch (PWA-003)', () {
    test('is on for a site that never set it', () {
      final m = WebViewModel(initUrl: 'https://example.com');
      expect(m.installedApp, isTrue);
      final legacy = m.toJson()..remove('installedApp');
      expect(WebViewModel.fromJson(legacy, stateSetterF: null).installedApp,
          isTrue);
    });

    test('off round-trips, and its pages are no longer told', () {
      final m = WebViewModel(initUrl: 'https://example.com', installedApp: false);
      expect(_roundTrip(m).installedApp, isFalse);
    });

    test('the learned colour round-trips, but not for an incognito site', () {
      final color = SiteThemeColor.parse('#1a73e8');
      final m = WebViewModel(initUrl: 'https://example.com', themeColor: color);
      expect(m.toJson()['themeColor'], '#1a73e8');
      expect(_roundTrip(m).themeColor, color);
      final incognito = WebViewModel(
          initUrl: 'https://example.com', incognito: true, themeColor: color);
      expect(incognito.toJson().containsKey('themeColor'), isFalse);
      expect(incognito.themeColor, color, reason: 'kept in memory');
    });

    test('a stored colour that does not parse reads as none', () {
      final json = WebViewModel(initUrl: 'https://example.com').toJson()
        ..['themeColor'] = 'chartreuse';
      expect(WebViewModel.fromJson(json, stateSetterF: null).themeColor, isNull);
    });

    test('the bar takes the colour only while the switch is on (PWA-002)', () {
      final m = WebViewModel(initUrl: 'https://example.com');
      final blue = SiteThemeColor.parse('#1a73e8');
      expect(m.offerThemeColor(blue), isTrue);
      expect(m.offerThemeColor(blue), isFalse, reason: 'nothing changed');
      expect(m.barTint, blue);
      m.installedApp = false;
      expect(m.barTint, isNull);
      m.installedApp = true;
      expect(m.offerThemeColor(null), isTrue);
      expect(m.barTint, isNull, reason: 'a page that asks none');
    });
  });
}
