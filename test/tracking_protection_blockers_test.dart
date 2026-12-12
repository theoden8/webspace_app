import 'package:flutter_test/flutter_test.dart';
import 'package:webspace/services/site_posture.dart';
import 'package:webspace/settings/site_field.dart';
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/web_view_model.dart';
import 'helpers/isolations.dart';

/// One of the list blockers Tracking Protection turns on without holding:
/// the field a site stores, the key it is saved by and the key it was saved
/// by when the umbrella held it on, and what the posture runs with.
typedef _Blocker = ({
  String name,
  SiteField field,
  String legacyKey,
  bool? Function(WebViewModel) stored,
  void Function(WebViewModel, {required bool? own}) store,
  bool Function(WebViewModel) effective,
  bool Function(SitePosture) runs,
});

final List<_Blocker> _blockers = [
  (
    name: 'ClearURLs',
    field: SiteField.clearUrls,
    legacyKey: 'clearUrlEnabled',
    stored: (m) => m.clearUrlEnabled,
    store: (m, {required own}) => m.clearUrlEnabled = own,
    effective: (m) => m.effectiveClearUrlEnabled,
    runs: (p) => p.blocking.clearUrls,
  ),
  (
    name: 'DNS blocklist',
    field: SiteField.dnsBlock,
    legacyKey: 'dnsBlockEnabled',
    stored: (m) => m.dnsBlockEnabled,
    store: (m, {required own}) => m.dnsBlockEnabled = own,
    effective: (m) => m.effectiveDnsBlockEnabled,
    runs: (p) => p.blocking.dns,
  ),
  (
    name: 'content blocker',
    field: SiteField.contentBlock,
    legacyKey: 'contentBlockEnabled',
    stored: (m) => m.contentBlockEnabled,
    store: (m, {required own}) => m.contentBlockEnabled = own,
    effective: (m) => m.effectiveContentBlockEnabled,
    runs: (p) => p.blocking.contentBlock,
  ),
];

WebViewModel _site({required bool tp}) => WebViewModel(
      initUrl: 'https://news.example',
      trackingProtectionEnabled: tp,
    );

SitePosture _posture(WebViewModel m) => m.sitePosture(
    globalUserScripts: const <UserScriptConfig>[], isolation: fakeContainers());

WebViewModel _read(Map<String, dynamic> json) =>
    WebViewModel.fromJson(json, stateSetterF: null);

void main() {
  for (final b in _blockers) {
    group('${b.name} follows Tracking Protection until the site chooses', () {
      test('a new site follows it (CURL-008, DNS-005, CB-006)', () {
        expect(b.stored(_site(tp: true)), isNull);
        expect(b.effective(WebViewModel(initUrl: 'https://news.example')),
            isTrue,
            reason: 'Tracking Protection is on for a new site');
      });

      test('a following site runs it exactly while the umbrella is on '
          '(ETP-002)', () {
        for (final tp in [false, true]) {
          final m = _site(tp: tp);
          expect(b.effective(m), tp, reason: 'tp=$tp');
          expect(b.runs(_posture(m)), tp, reason: 'tp=$tp');
          expect(b.runs(_posture(m).forNested()), tp,
              reason: 'tp=$tp: a nested screen runs as the site does');
        }
      });

      test("the site's own choice wins over the umbrella either way "
          '(ETP-002)', () {
        for (final tp in [false, true]) {
          for (final own in [false, true]) {
            final m = _site(tp: tp);
            b.store(m, own: own);
            expect(b.runs(_posture(m)), own, reason: 'tp=$tp own=$own');
          }
        }
      });

      test('saved only when set, under its own key', () {
        final key = b.field.key;
        final following = _site(tp: true).toJson();
        expect(following.containsKey(key), isFalse);
        expect(following.containsKey(b.legacyKey), isFalse,
            reason: 'the older key is read, never written');
        expect(b.stored(_read(following)), isNull);
        for (final own in [false, true]) {
          final m = _site(tp: true);
          b.store(m, own: own);
          final json = m.toJson();
          expect(json[key], own);
          expect(b.stored(_read(json)), own);
        }
      });

      test('an earlier save runs as it did (CURL-012, DNS-011, CB-009)', () {
        // Earlier builds saved the switch itself, always, and ran it as
        // `switch || umbrella`.
        for (final tp in [false, true]) {
          for (final saved in [false, true]) {
            final json = _site(tp: tp).toJson()..[b.legacyKey] = saved;
            final m = _read(json);
            expect(b.effective(m), saved || tp, reason: 'tp=$tp saved=$saved');
            expect(b.stored(m), saved && !tp ? isTrue : isNull,
                reason: 'tp=$tp saved=$saved: the site\'s own only where '
                    'it was on without the umbrella');
          }
        }
      });

      test('an earlier site at its defaults reads as a new one', () {
        final fresh = _site(tp: true).toJson();
        final earlier = {...fresh, b.legacyKey: true};
        expect(_read(earlier).toJson(), fresh);
      });

      test('a save from before the field runs it while the umbrella is on '
          '(CURL-012, DNS-011, CB-009)', () {
        final json = _site(tp: true).toJson()
          ..remove(SiteField.trackingProtectionEnabled.key);
        expect(b.effective(_read(json)), isTrue);
      });

      test('its own key wins over the older one', () {
        final json = _site(tp: true).toJson()
          ..[b.field.key] = false
          ..[b.legacyKey] = true;
        expect(b.stored(_read(json)), isFalse);
      });

      test('a wrong-typed value reads as following', () {
        final json = _site(tp: true).toJson()..[b.field.key] = 'off';
        expect(b.stored(_read(json)), isNull);
        final legacy = _site(tp: true).toJson()..[b.legacyKey] = 'off';
        expect(b.stored(_read(legacy)), isNull);
      });
    });
  }
}
