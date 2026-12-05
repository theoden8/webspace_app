import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/user_agent_classifier.dart';
import 'package:webspace/settings/site_theme_color.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/web_view_model_theme.dart';

const _desktopFirefox =
    'Mozilla/5.0 (X11; Linux x86_64; rv:128.0) Gecko/20100101 Firefox/128.0';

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

    test('under Tracking Protection its pages are told only where the '
        'browser they see installs apps; the switch and the bar stay '
        '(PWA-004)', () {
      final m = WebViewModel(
        initUrl: 'https://example.com',
        trackingProtectionEnabled: true,
        themeColor: SiteThemeColor.parse('#1a73e8'),
      );
      expect(m.effectiveStandalone, isTrue, reason: "the webview's own UA");
      m.userAgent = _desktopFirefox;
      expect(m.effectiveStandalone, isFalse);
      expect(m.installedApp, isTrue, reason: 'the stored choice survives');
      expect(m.barTint, isNotNull, reason: 'the site never sees the bar');
      m.trackingProtectionEnabled = false;
      expect(m.effectiveStandalone, isTrue,
          reason: 'without Tracking Protection the switch alone decides');
    });

    test('which browsers install web apps (PWA-004)', () {
      for (final (ua, installs) in [
        (null, true),
        ('', true),
        (_desktopFirefox, false),
        ('Mozilla/5.0 (Android 14; Mobile; rv:128.0) Gecko/128.0 '
            'Firefox/128.0', true),
        ('Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36', true),
        ('Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 '
            '(KHTML, like Gecko) Version/17.0 Safari/605.1.15', true),
        ('Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) '
            'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 '
            'Mobile/15E148 Safari/604.1', true),
        ('curl/8.0', false),
      ]) {
        expect(installsWebApps(ua), installs, reason: ua);
      }
    });

    test('off round-trips, and its pages are no longer told', () {
      final m = WebViewModel(initUrl: 'https://example.com', installedApp: false);
      expect(_roundTrip(m).installedApp, isFalse);
      expect(m.effectiveStandalone, isFalse);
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

  group('the site\'s manifest', () {
    final blue = SiteThemeColor.parse('#1a73e8');
    final white = SiteThemeColor.parse('#ffffff');

    test('is kept with the site, but not for an incognito site (PWA-005)', () {
      final m = WebViewModel(
          initUrl: 'https://example.com',
          manifest: (theme: blue, background: white));
      expect(m.toJson()['manifest'], {'theme': '#1a73e8', 'background': '#ffffff'});
      expect(_roundTrip(m).manifest, (theme: blue, background: white));
      final incognito = WebViewModel(
          initUrl: 'https://example.com',
          incognito: true,
          manifest: (theme: blue, background: white));
      expect(incognito.toJson().containsKey('manifest'), isFalse);
      expect(m.offerManifest((theme: blue, background: white)), isFalse,
          reason: 'nothing changed');
      expect(m.offerManifest(null), isTrue);
    });

    test("the bar takes the page's colour, else the manifest's (PWA-006)", () {
      final m = WebViewModel(
          initUrl: 'https://example.com',
          manifest: (theme: blue, background: white));
      expect(m.barTint, blue, reason: 'no page colour yet');
      m.offerThemeColor(white);
      expect(m.barTint, white, reason: "the page's own wins");
      m.offerThemeColor(null);
      expect(m.barTint, blue);
      m.installedApp = false;
      expect(m.barTint, isNull);
    });

    test('its background covers the webview until a page shows (PWA-007)', () {
      var rebuilt = 0;
      final m = WebViewModel(
          initUrl: 'https://example.com',
          manifest: (theme: null, background: white),
          stateSetterF: () => rebuilt++);
      expect(m.launchColor, white);
      m.notePageShown();
      expect(m.launchColor, isNull);
      expect(rebuilt, 1);
      m.notePageShown();
      expect(rebuilt, 1, reason: 'only the first page repaints');
      m.pageShown = false;
      m.installedApp = false;
      expect(m.launchColor, isNull, reason: 'not run as an installed app');
      m.installedApp = true;
      m.manifest = (theme: blue, background: null);
      expect(m.launchColor, isNull, reason: 'a manifest with no background');
    });

    test('the theme target reports into the slot and saves what changed', () {
      var saves = 0;
      final slot = WebViewModel(initUrl: 'https://example.com');
      Future<void> save() async => saves++;
      final target = slot.themeTarget(runsAs: slot, save: save)!;
      expect(target.siteUrl, 'https://example.com');
      target.onManifest((theme: blue, background: null));
      target.onManifest((theme: blue, background: null));
      target.onColor(white);
      expect(slot.manifest, (theme: blue, background: null));
      expect(slot.themeColor, white);
      expect(saves, 2, reason: 'an unchanged report saves nothing');
      slot.installedApp = false;
      expect(slot.themeTarget(runsAs: slot, save: save), isNull);
    });
  });
}
