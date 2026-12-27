import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/theme/app_theme.dart';
import 'package:webspace/services/link_routing_service.dart';
import 'package:webspace/services/settings_backup.dart';
import 'package:webspace/settings_import_engine.dart';
import 'package:webspace/services/site_settings_qr_codec.dart';
import 'package:webspace/services/trusted_hosts_service.dart' show kTrustedHostsKey;
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/site_navigation.dart';
import 'package:webspace/settings/capture.dart';
import 'package:webspace/settings/external_links.dart';
import 'package:webspace/settings/site_permission_state.dart';
import 'package:webspace/settings/proxy.dart';
import 'package:webspace/utils/url_utils.dart';
import 'package:webspace/settings/site_field.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/services/page_zoom_shim.dart';
import 'package:webspace/settings/site_ids.dart';

/// BACKUP-012 and BACKUP-014: what an older release wrote still loads, without
/// throwing and without losing a setting.
///
/// `test/fixtures/backup_compat/<tag>/` is what each release really wrote:
/// `tool/backup_compat/generate.sh` ran the release's own serializers over
/// `tool/backup_compat/superset.json`. Every key a release wrote must still be
/// read, and its value must come back; a key the release did not know is
/// absent from its fixture and must import as a fresh site's default.
///
/// The import's security rules (BACKUP-011, PWD-005, BACKUP-010) hold for any
/// input whoever wrote it, so they are tested once, against hostile input,
/// in the last groups rather than per release.

const _fixtureRoot = 'test/fixtures/backup_compat';

/// Releases whose export wrote `ThemeMode.index` instead of
/// `themeMode * 10 + accent`. A fact about those releases, not a heuristic,
/// so it checks the heuristic in `normalizeBackupThemeIndex`.
const _preAccentReleases = {'v0.0.4', 'v0.0.5'};

const _needles = [
  'site-proxy-password-needle-a41c',
  'global-proxy-password-needle-9e2d',
  'tls-pin-needle-c0de',
  'secure-cookie-needle-5d1e',
  'incognito-cookie-needle-77b0',
];

final Map<String, dynamic> _superset = jsonDecode(
    File('tool/backup_compat/superset.json').readAsStringSync());

List<Map<String, dynamic>> get _supersetSites => [
      for (final s in _superset['sites'] as List) s as Map<String, dynamic>,
    ];

List<int> _versionKey(String tag) =>
    tag.substring(1).split('.').map(int.parse).toList();

int _compareTags(String a, String b) {
  final x = _versionKey(a), y = _versionKey(b);
  for (var i = 0; i < 3; i++) {
    if (x[i] != y[i]) return x[i].compareTo(y[i]);
  }
  return 0;
}

List<String> _releaseTags() => [
      for (final d in Directory(_fixtureRoot).listSync().whereType<Directory>())
        if (d.path.split(Platform.pathSeparator).last case final name
            when RegExp(r'^v\d+\.\d+\.\d+$').hasMatch(name))
          name,
    ]..sort(_compareTags);

String _read(String tag, {required String name}) =>
    File('$_fixtureRoot/$tag/$name').readAsStringSync();

bool _has(String tag, {required String name}) =>
    File('$_fixtureRoot/$tag/$name').existsSync();

/// Older releases omitted on/in-app/routing off. Those stay explicit on import,
/// while newly created sites follow the app (BEHAV-007): a release whose site
/// JSON [written] carries the key wrote null for that.
Map<String, dynamic> _freshSiteJson(String initUrl,
    {required Map<String, dynamic> written}) {
  bool omits(SiteField field) => !written.containsKey(field.key);
  final fresh = [WebViewModel(initUrl: initUrl,
      tabsEnabled: omits(SiteField.tabsEnabled) ? true : null,
      externalLinkMode:
          omits(SiteField.externalLinkMode) ? ExternalLinkMode.inApp : null,
      routeOutboundLinks: false)];
  sanitizeImportedSites(fresh, globalScripts: const []);
  return fresh.single.toJson();
}

/// The values an import deliberately does not keep (BACKUP-011: real-device
/// grants and the global-script opt-in reset on every import, whoever wrote
/// the file). Everything else must survive as written.
Object? _expectedImported(String key, {required Object? value}) =>
    switch (key) {
      'cameraMode' ||
      'microphoneMode' =>
        value == 'real' || value == 'ask' ? null : value,
      'locationMode' => value == 'live' ? 'off' : value,
      'notificationsEnabled' => false,
      'backgroundAudioEnabled' => null,
      'protectedContentAllowed' => value == true ? null : value,
      'enabledGlobalScriptIds' => null,
      'webExtensionChoices' => null,
      'disabledFilterLists' => ([...value as List]..sort()),
      _ => value,
    };

/// The superset's [value] for [key] as far as a release that [written] it
/// knew it. A list of records grows by kinds a later release adds (a hosted
/// tab, LIR-018), and an earlier release wrote only the records it had.
Object? _asWritten(String key,
        {required Object? value, required Object? written}) =>
    switch (key) {
      'tabs' => [
          for (final t in value as List)
            if ((written as List)
                .any((w) => (w as Map)['id'] == (t as Map)['id']))
              t,
        ],
      _ => value,
    };

/// A key a release wrote under a name HEAD no longer uses, and the name its
/// value lives under now. `fromJson` must read the old name and carry the
/// value over; add the pair here when you rename a persisted key.
const Map<String, String> _renamedKeys = {
  // Per-site `tabBarButtonOnRight` (never in a release) became
  // `tabBarButtonCorner`.
  // The per-site bool gained a third value (issue #629): `true` is the
  // browser mode.
  'externalLinksInBrowser': 'externalLinkMode',
  // The per-site set of switched-on extensions (never in a release) became
  // the site's own choices, each read as on (WEBEXT-004).
  'enabledWebExtensions': 'webExtensionChoices',
  // The list blockers' switches, which Tracking Protection held on, became
  // the site's own choices, which it only turns on (ETP-002).
  'clearUrlEnabled': 'clearUrls',
  'dnsBlockEnabled': 'dnsBlock',
  'contentBlockEnabled': 'contentBlock',
};

/// A list blocker's switch, saved under [oldKey], as the site's own choice
/// (ETP-002): it ran as `switch || umbrella`, so only one on without the
/// umbrella was the site's own, and the rest ran as following it does.
Object? _followingUmbrella(Map<String, dynamic> site,
        {required String oldKey}) =>
    site[oldKey] == true && site['trackingProtectionEnabled'] == false
        ? true
        : null;

/// Renames in [_renamedKeys] that also changed what a value means, and what
/// a site saved under the old name reads as now. The others carry the
/// superset's value over as it is.
const Map<String,
        Object? Function(Map<String, dynamic> site, {required String oldKey})>
    _renamedMeaning = {
  'clearUrlEnabled': _followingUmbrella,
  'dnsBlockEnabled': _followingUmbrella,
  'contentBlockEnabled': _followingUmbrella,
};

/// A key a release wrote that HEAD deliberately stops reading, and why losing
/// it is intended. Anything else a release wrote must still be read.
const Map<String, String> _retiredKeys = {
  'sidebarExpandOnHover': 'TAB-037: the rail always opens on hover where a '
      'pointer rests on it; there is no switch to restore',
  'trustedHosts': 'BACKUP-010: a TLS pin never rides a backup',
  'blockAutoRedirects': 'NESTED-004: every site blocks gesture-less '
      'cross-domain navigations; there is no per-site switch to restore',
  'torIsolateDestAddr': 'TOR-003: circuits are isolated per site only; the '
      'per-destination split is no longer a setting',
  'experimentalProxyLibrary': 'PROXY-030: saved proxies graduated out of '
      'the Experimental group; there is no switch to restore',
  'experimentalProxyRouter': 'PROXY-013: the proxy router runs wherever the '
      'binding routes; there is no switch to restore',
  'experimentalSiteTabs': 'TAB-012: site tabs graduated out of the '
      'Experimental group; there is no switch to restore',
  'experimentalSiteIconsOnly': 'ICON-014: site icons only graduated out of '
      'the Experimental group; there is no switch to restore',
  'experimentalContentRuleLists': 'CB-020: WebKit content blocking graduated '
      'out of the Experimental group; there is no switch to restore',
  'experimentalSignInPopups': 'NESTED-014: sign-in popups graduated out of '
      'the Experimental group; the app and each site have their own switch',
  'experimentalDesktopTray': 'NOTIF-019: the tray icon graduated out of the '
      'Experimental group; Keep running when closed alone shows it',
  'experimentalExtensionSearch': 'WEBEXT-019: extension search graduated '
      'out of the Experimental group; every build made with the direct '
      'flavor offers it, so there is no switch to restore',
  'experimentalFolderLibrary': 'WEBSPACE-019: Alternative design graduated '
      'out of the Experimental group; Legacy design is its switch, which a '
      'device decides from what it ran and a backup without it restores at '
      'its default',
  'experimentalLinuxTor': 'TOR-027: the built-in Tor on Linux graduated out '
      'of the Experimental group; there is no switch to restore',
  'experimentalServiceWorkers': "CB-022: a site's service workers through "
      'its blockers graduated out of the Experimental group; there is no '
      'switch to restore',
  'experimentalWebExtensions': 'WEBEXT-001: web extensions graduated out of '
      'the Experimental group on iOS and macOS; there is no switch to '
      'restore',
  'suggestedSites': 'the suggested sites grid on the add-site screen is '
      'gone; there is no list to restore',
  'fullscreenNavigation': 'FS-007: full screen always leaves the strip\'s '
      'button or the sidebar\'s arrow tab; there is no switch to restore',
  'tabStripInFullscreen': 'FS-007: full screen always leaves the strip\'s '
      'button; whether an earlier build kept the strip there decides nothing',
};

/// A pref whose default HEAD changed, and why. A release's minimal backup
/// carries the default it had, and an import keeps that as the value it is.
const Map<String, String> _defaultChanged = {
  'libraryWebspaceLayout': 'WEBSPACE-019: the library starts with its '
      'webspaces as a list, where it started Automatic',
  'showUrlBar': 'PROXY-035: the URL bar, the site info sheet\'s way in, is '
      'shown by default, where it started hidden',
};

/// A key whose value is a map keyed by data, not by names a parser reads, and
/// what keys it. Its entries are not field names, so the walk stops there.
const Map<String, String> _keyedByData = {
  'webExtensionChoices': 'WEBEXT-004: an extension id, each read as on or off',
};

/// Keys checked by hand below rather than by the generic oracle.
const _specialKeys = {
  'siteId',
  'initUrl',
  'currentUrl',
  'pageTitle',
  'cookies',
  'proxySettings',
  'userScripts',
};

Set<String> _matches(String text, {required String pattern}) =>
    {for (final m in RegExp(pattern).allMatches(text)) m.group(1)!};

String _region(String path, {required String from, required String to}) {
  final src = File(path).readAsStringSync();
  final start = src.indexOf(from);
  if (start < 0) throw StateError('no "$from" in $path');
  final end = src.indexOf(to, start + from.length);
  return src.substring(start, end < 0 ? src.length : end);
}

/// A key read out of a JSON map, in any of the spellings the parsers use.
const _readPattern =
    r"(?:\b(?:json|e|values|raw|entry)\[\s*'(\w+)'\s*\]|\b(?:field<[\w<>, ?]*>|finite|text|requiredMaps)\(\s*'(\w+)'|'(\w+)'\s*:\s*final\b)";

Set<String> _readKeys(String text) => {
      for (final m in RegExp(_readPattern).allMatches(text))
        (m.group(1) ?? m.group(2) ?? m.group(3))!,
    };

/// The keys [CaptureGrants.fromJson] reads, which come from [CaptureKind]
/// rather than from literals a scan can find.
final Set<String> _captureKeysRead = {
  for (final kind in CaptureKind.values) ...[
    ...kind.jsonKeys,
    ?kind.legacyAllowedKey,
  ],
};

/// Every key a site's read takes, current and older names.
final Set<String> _siteKeysRead = {
  for (final field in SiteField.values) ...[...field.keys, ...field.oldKeys],
};

/// Every JSON key the backup, site, webspace and nested parsers read: a
/// site's from [SiteField], the rest taken from their source so a rename that
/// forgets the old name shows up.
final Set<String> _keysRead = {
  ..._siteKeysRead,
  for (final f in const [
    'lib/web_view_model.dart',
    'lib/webspace_model.dart',
    'lib/services/settings_backup.dart',
    'lib/settings_import_engine.dart',
    'lib/services/domain_claim.dart',
    'lib/services/outbound_preference.dart',
    'lib/services/site_tab.dart',
    'lib/settings/proxy.dart',
    'lib/settings/user_script.dart',
    'lib/settings/capture.dart',
    'lib/settings/site_manifest.dart',
  ])
    ..._readKeys(File(f).readAsStringSync()),
  ..._captureKeysRead,
  ..._readKeys(_region('lib/services/cookie_manager.dart',
      from: 'Cookie? tryCookieFromJson(', to: '\n}\n')),
  ..._matches(
      _region('lib/services/settings_backup.dart',
          from: 'for (final key in const [', to: ']'),
      pattern: r"'(\w+)'"),
};

/// Every key `WebViewModel.toJson` can write.
final Set<String> _siteKeysWritten = {
  for (final field in SiteField.values) ...field.keys,
};

/// Every key a backup carries of a site: what a save writes, less what stays
/// on the device ([BackupShare.withheld]).
final Set<String> _siteKeysBackedUp = {
  for (final field in SiteField.values)
    if (field.backup == BackupShare.carried) ...field.keys,
};

/// Keys a site writes that `superset.json` leaves out, and why.
const Map<String, String> _supersetOmits = {
  'uaPreset': 'fromJson recognises it from a generated userAgent, so a '
      'release that never wrote it imports it anyway and "absent imports as '
      'the default" cannot hold for it',
};

/// Every registered pref's key and default.
final Map<String, Object> _defaults = {
  for (final p in AppPref.values) p.key: p.fallback,
};

/// The old names `resolveExportedAppPrefs` still reads.
final Set<String> _legacyPrefKeys = {
  for (final p in AppPref.values) ?p.legacyKey,
};

/// `globalPrefs` keys an import applies; the site strip's old keys reach it
/// as the site navigation choice they made (`withSiteNavigation`).
final Set<String> _prefKeysRead = {
  ..._defaults.keys,
  ..._legacyPrefKeys,
  ...siteNavigationLegacyKeys,
};

SettingsBackup _reexport(SettingsImportPlan plan) =>
    SettingsBackupService.createBackup(
      webViewModels: plan.sites,
      webspaces: plan.webspaces,
      themeMode: plan.themeStorageIndex,
      globalPrefs: plan.appPrefs,
      selectedWebspaceId: plan.selectedWebspaceId,
      currentIndex: plan.currentIndex,
      globalUserScripts:
          plan.globalUserScripts?.map((s) => s.toJson()).toList(),
      dnsBlockLevel: plan.dnsBlockLevel,
      contentBlockerLists: plan.contentBlockerLists,
    );

String _withoutTimestamp(String exported) {
  final json = jsonDecode(exported) as Map<String, dynamic>..remove('exportedAt');
  return jsonEncode(json);
}

SettingsImportPlan _planFromJson(Object json) => planSettingsImport(
    SettingsBackupService.importFromJson(jsonEncode(json))!);

/// The security invariants every import holds, whatever wrote the file.
void _expectSanitised(SettingsImportPlan plan, {required String reason}) {
  final siteIds = <String>{};
  for (final site in plan.sites) {
    expect(SiteId.parse(site.siteId), isNotNull, reason: reason);
    expect(siteIds.add(site.siteId), isTrue,
        reason: '$reason: siteId ${site.siteId} shared by two sites');
    expect(site.proxySettings.password, isNull, reason: reason);
    expect(site.enabledGlobalScriptIds, isEmpty, reason: reason);
    expect(site.webExtensionChoices, isEmpty, reason: reason);
    expect(site.userScripts.where((s) => s.enabled), isEmpty, reason: reason);
    for (final kind in CaptureKind.values) {
      expect(kind.grantOf(site.captures).mode.state,
          isNot(SitePermissionState.allowed), reason: reason);
    }
    expect(site.locationMode, isNot(LocationMode.live), reason: reason);
    expect(site.notificationsEnabled, isFalse, reason: reason);
    expect(site.backgroundAudioEnabled, isFalse, reason: reason);
    expect(site.protectedContentAllowed, isNot(true), reason: reason);
  }
  expect(plan.globalUserScripts?.where((s) => s.enabled) ?? const [], isEmpty,
      reason: reason);
  expect(plan.appPrefs.containsKey(kTrustedHostsKey), isFalse, reason: reason);
  expect(
    (plan.appPrefs[AppPref.globalOutboundProxy.key] as String).contains('"password"'),
    isFalse,
    reason: reason,
  );
  expect(plan.appPrefs.keys.toSet(), _defaults.keys.toSet(),
      reason: reason);
  for (final e in _defaults.entries) {
    expect(plan.appPrefs[e.key].runtimeType, e.value.runtimeType,
        reason: '$reason: ${e.key} has the wrong type');
  }
  expect(
    () => AppThemeSettings.fromStorageIndex(plan.themeStorageIndex),
    returnsNormally,
    reason: reason,
  );
}

String? _parseLinkAtHead(String raw) {
  try {
    return LinkRoutingService.parseWebspaceUri(Uri.parse(raw))?.toString();
  } on FormatException {
    return '!throws';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final tags = _releaseTags();

  test('fixtures exist for the releases', () {
    expect(tags, isNotEmpty);
    expect(tags.first, 'v0.0.4',
        reason: 'v0.0.4 is the first release with a backup format');
  });

  for (final tag in tags) {
    group(tag, () {
      final raw = _read(tag, name: 'backup_maximal.json');
      final backup = SettingsBackupService.importFromJson(raw);
      final plan = backup == null ? null : planSettingsImport(backup);

      test('maximal backup parses and plans', () {
        expect(backup, isNotNull, reason: 'importFromJson rejected it');
        expect(plan, isNotNull);
      });
      if (backup == null || plan == null) return;

      test('every key it wrote is still read', () {
        final unread = <String>[];
        void walk(Object? node, {required String at}) {
          if (node is List) {
            for (var i = 0; i < node.length; i++) {
              walk(node[i], at: '$at[$i]');
            }
          } else if (node is Map) {
            for (final e in node.entries) {
              final key = e.key as String;
              final where = at.isEmpty ? key : '$at.$key';
              if (_retiredKeys.containsKey(key)) continue;
              if (at.endsWith('globalPrefs')) {
                if (!_prefKeysRead.contains(key)) unread.add(where);
                if (key == AppPref.globalOutboundProxy.key && e.value is String) {
                  walk(jsonDecode(e.value as String), at: where);
                }
                continue;
              }
              if (!_keysRead.contains(key) && !_renamedKeys.containsKey(key)) {
                unread.add(where);
              }
              if (!_keyedByData.containsKey(key)) walk(e.value, at: where);
            }
          }
        }

        walk(jsonDecode(raw), at: '');
        expect(unread, isEmpty,
            reason: '$tag wrote these and HEAD never reads them, so an import '
                'or upgrade from $tag drops them. Read the old name in '
                'fromJson (and add it to _renamedKeys), or list it in '
                '_retiredKeys with the reason.');
      });

      test('sites keep every field the release wrote (LANG-004)', () {
        final supersetSites = _supersetSites;
        expect(plan.sites.length, supersetSites.length);
        for (var i = 0; i < supersetSites.length; i++) {
          final want = supersetSites[i];
          final written = backup.sites[i];
          final site = plan.sites[i];
          final got = site.toJson();
          final fresh =
              _freshSiteJson(want['initUrl'] as String, written: written);
          final where = '$tag site $i (${want['name']})';

          expect(site.name, want['name'], reason: where);
          expect(site.initUrl,
              migrateLegacyFileImportUrl(want['initUrl'] as String),
              reason: where);
          if (written.containsKey('siteId')) {
            expect(site.siteId, written['siteId'], reason: where);
          }

          final dropsNav = site.incognito || site.alwaysOpenHome;
          expect(got['currentUrl'],
              dropsNav ? isNull : migrateLegacyFileImportUrl(written['currentUrl'] as String),
              reason: '$where currentUrl');
          expect(got['pageTitle'], dropsNav ? isNull : written['pageTitle'],
              reason: '$where pageTitle');

          final writtenCookies = [
            for (final c in written['cookies'] as List) (c as Map)['name'],
          ];
          expect([for (final c in site.cookies) c.name],
              site.incognito ? isEmpty : writtenCookies,
              reason: '$where cookies');

          final proxy = want['proxySettings'] as Map<String, dynamic>;
          expect(site.proxySettings.type.index, proxy['type'], reason: where);
          expect(site.proxySettings.address, proxy['address'], reason: where);
          expect(site.proxySettings.username, proxy['username'], reason: where);
          expect(site.proxySettings.password, isNull, reason: where);

          if (written['userScripts'] is List) {
            final scripts = want['userScripts'] as List? ?? const [];
            expect(site.userScripts.length, scripts.length, reason: where);
            for (var j = 0; j < scripts.length; j++) {
              final s = scripts[j] as Map<String, dynamic>;
              final writtenScript =
                  (written['userScripts'] as List)[j] as Map<String, dynamic>;
              final restored = site.userScripts[j];
              // v0.1.6 to v0.2.0 wrote scripts without an id.
              expect(restored.id,
                  writtenScript['id'] ?? isNotEmpty, reason: '$where script id');
              expect(restored.source, s['source'], reason: where);
              expect(restored.enabled, isFalse, reason: where);
              expect(
                restored.bypassSitePolicy,
                writtenScript.containsKey('bypassSitePolicy')
                    ? s['bypassSitePolicy']
                    : false,
                reason: '$where bypassSitePolicy',
              );
            }
          } else {
            expect(site.userScripts, isEmpty, reason: where);
          }

          for (final key in want.keys) {
            if (_specialKeys.contains(key)) continue;
            final writtenAs = written.containsKey(key)
                ? key
                : [
                    for (final e in _renamedKeys.entries)
                      if (e.value == key && written.containsKey(e.key)) e.key,
                  ].firstOrNull;
            final meaning = _renamedMeaning[writtenAs];
            final expected = writtenAs == null
                ? fresh[key]
                : meaning != null
                    ? meaning(written, oldKey: writtenAs)
                    : _expectedImported(key,
                        value: _asWritten(key,
                            value: want[key], written: written[writtenAs]));
            expect(got[key], expected,
                reason: writtenAs != null
                    ? '$where: "$writtenAs" did not survive import as "$key"'
                    : '$where: "$key" is absent from $tag and must import '
                        'as a fresh site\'s default');
          }
        }
      });

      test('webspaces, selection and theme', () {
        expect(plan.webspaces.first.isAll, isTrue);
        final byName = {
          for (final ws in plan.webspaces.skip(1))
            ws.name: [
              for (final id in ws.siteIds)
                plan.sites.firstWhere((s) => s.siteId == id).name,
            ],
        };
        expect(byName, {
          'Work': ['Mail', 'Dashboard', 'notes'],
          'Private': ['Private'],
        });
        expect(plan.webspaces.skip(1).map((ws) => ws.id),
            ['ws-compat-work', 'ws-compat-private']);
        expect(plan.selectedWebspaceId, 'ws-compat-work');
        expect(plan.currentIndex, 2);

        final theme = AppThemeSettings.fromStorageIndex(plan.themeStorageIndex);
        expect(theme.themeMode, ThemeMode.dark, reason: '$tag theme mode');
        expect(
          theme.accentColor,
          _preAccentReleases.contains(tag) ? AccentColor.blue : AccentColor.teal,
          reason: '$tag accent',
        );
      });

      test('app prefs keep every value the release wrote', () {
        final want = _superset['globalPrefs'] as Map<String, dynamic>;
        // A release before site navigation saved the strip's own keys; the
        // choice they made stands in for the default.
        final made = withSiteNavigation(backup.globalPrefs);
        for (final e in _defaults.entries) {
          final key = e.key;
          final got = plan.appPrefs[key];
          if (!backup.globalPrefs.containsKey(key) && made.containsKey(key)) {
            expect(got, made[key],
                reason: '$tag: "$key" is the choice its strip keys made');
          } else if (!backup.globalPrefs.containsKey(key)) {
            expect(got, e.value,
                reason: '$tag: "$key" is absent and must take the default');
          } else if (key == AppPref.globalOutboundProxy.key) {
            final proxy = jsonDecode(got as String) as Map<String, dynamic>;
            final wanted = want[key] as Map<String, dynamic>;
            expect(proxy['type'], wanted['type'], reason: tag);
            expect(proxy['address'], wanted['address'], reason: tag);
            expect(proxy['username'], wanted['username'], reason: tag);
            expect(proxy.containsKey('password'), isFalse, reason: tag);
          } else if (_defaultChanged.containsKey(key)) {
            // A bool whose default flipped has no value away from both
            // defaults, so the superset moved with it: what this release
            // wrote is what must survive.
            expect(got, backup.globalPrefs[key],
                reason: '$tag: "$key" did not survive');
          } else {
            expect(got, want[key], reason: '$tag: "$key" did not survive');
          }
        }
      });

      test('optional sections', () {
        final json = jsonDecode(raw) as Map<String, dynamic>;
        if (json.containsKey('globalUserScripts')) {
          expect(plan.globalUserScripts!.single.id, 'global-script-1');
          expect(plan.globalUserScripts!.single.enabled, isFalse);
        } else {
          expect(plan.globalUserScripts, isNull);
        }
        expect(plan.dnsBlockLevel,
            json.containsKey('dnsBlockLevel') ? _superset['dnsBlockLevel'] : null);
        expect(
          plan.contentBlockerLists,
          json.containsKey('contentBlockerLists')
              ? _superset['contentBlockerLists']
              : null,
        );
        expect(plan.blocklistsNeedDownload, json.containsKey('dnsBlockLevel'));
        expect(plan.proxyPasswordsNeeded, isTrue,
            reason: 'site A names a proxy username in every release');
        expect(plan.extraSections, isEmpty);
      });

      test('export then import again changes nothing', () {
        final first = SettingsBackupService.exportToJson(_reexport(plan));
        final again = planSettingsImport(
            SettingsBackupService.importFromJson(first)!);
        expect([for (final s in again.sites) s.toJson()],
            [for (final s in plan.sites) s.toJson()]);
        expect(again.appPrefs, plan.appPrefs);
        expect(again.themeStorageIndex, plan.themeStorageIndex);
        final second = SettingsBackupService.exportToJson(_reexport(again));
        expect(_withoutTimestamp(second), _withoutTimestamp(first));
      });

      test('minimal backup imports as a fresh site', () {
        final backup = SettingsBackupService.importFromJson(
            _read(tag, name: 'backup_minimal.json'))!;
        final minimal = planSettingsImport(backup);
        final got = minimal.sites.single.toJson()..remove('siteId');
        final fresh = _freshSiteJson('https://minimal.example/',
            written: backup.sites.single)
          ..remove('siteId');
        expect(got, fresh);
        expect(minimal.appPrefs, {
          ...resolveExportedAppPrefs(const {}),
          for (final key in _defaultChanged.keys)
            if (backup.globalPrefs[key] case final Object written) key: written,
        });
        expect(minimal.themeStorageIndex, 0);
        expect(minimal.webspaces.single.isAll, isTrue);
        expect(minimal.selectedWebspaceId, WebspaceId.all);
      });

      if (_has(tag, name: 'qr_maximal.txt')) {
        test('site QR link still decodes', () {
          final qr = _read(tag, name: 'qr_maximal.txt').trim();
          final decoded = SiteSettingsQrCodec.decode(qr);
          expect(decoded, isNotNull, reason: '$tag QR no longer decodes');
          expect(SiteSettingsQrCodec.includedKeys.containsAll(decoded!.keys),
              isTrue);
          final want = _supersetSites.first;
          for (final key in decoded.keys) {
            if (key == 'proxySettings') continue;
            expect(decoded[key], want[key], reason: '$tag QR "$key"');
          }
          final model = WebViewModel.fromJson(
              SiteSettingsQrCodec.hydrateForFromJson(decoded),
              stateSetterF: null);
          expect(model.initUrl, want['initUrl']);
          expect(model.cookies, isEmpty);
          expect(model.userScripts, isEmpty);
          expect(model.proxySettings.password, isNull);
          expect(model.proxySettings.address,
              (want['proxySettings'] as Map)['address']);
        });
      }

      if (_has(tag, name: 'links.json')) {
        test('webspace://open links parse as they did', () {
          final links = (jsonDecode(_read(tag, name: 'links.json')) as Map)
              .cast<String, String?>();
          for (final e in links.entries) {
            final head = _parseLinkAtHead(e.key);
            expect(head, isNot('!throws'),
                reason: '${e.key} throws instead of being rejected');
            expect(head, e.value == '!throws' ? isNull : e.value,
                reason: '$tag parsed ${e.key} as ${e.value}');
          }
        });
      }
    });
  }

  group('legacy spellings no release wrote', () {
    // Between releases a few keys had an earlier name. Only builds from
    // master between those releases wrote them, but a device that ran one
    // keeps them in storage and in its backups.
    Map<String, dynamic> site(Map<String, dynamic> extra) => {
          'initUrl': 'https://legacy.example/',
          'cookies': const [],
          'proxySettings': {'type': 0},
          'javascriptEnabled': true,
          'userAgent': '',
          'thirdPartyCookiesEnabled': false,
          ...extra,
        };
    Map<String, dynamic> backupOf(List<Map<String, dynamic>> sites,
            {Map<String, dynamic> globalPrefs = const {}}) =>
        {
          'version': 1,
          'sites': sites,
          'webspaces': const [],
          'themeMode': 0,
          'globalPrefs': globalPrefs,
        };

    test('cameraAllowed maps to a camera mode, and a grant resets to ask', () {
      expect(
          WebViewModel.fromJson(site({'cameraAllowed': true}),
                  stateSetterF: null)
              .captures
              .camera
              .mode,
          CameraAccessMode.real);
      final plan = _planFromJson(backupOf([
        site({'cameraAllowed': true}),
        site({'cameraAllowed': false}),
      ]));
      expect(plan.sites[0].captures.camera.mode, CameraAccessMode.ask);
      expect(plan.sites[1].captures.camera.mode, CameraAccessMode.block);
    });

    test('backgroundPoll maps to notifications, then resets on import', () {
      expect(
          WebViewModel.fromJson(site({'backgroundPoll': true}),
                  stateSetterF: null)
              .notificationsEnabled,
          isTrue);
      final plan = _planFromJson(backupOf([site({'backgroundPoll': true})]));
      expect(plan.sites.single.notificationsEnabled, isFalse);
    });

    test('per-site tabBarButtonOnRight maps to a corner', () {
      final plan = _planFromJson(backupOf([
        site({'tabBarButtonOnRight': true}),
        site({'tabBarButtonOnRight': false}),
      ]));
      expect(plan.sites[0].toJson()['tabBarButtonCorner'], 'bottomRight');
      expect(plan.sites[1].toJson()['tabBarButtonCorner'], 'bottomLeft');
    });

    test('fine / coarse location granularity map to gps / gsm', () {
      final plan = _planFromJson(backupOf([
        site({'liveLocationGranularity': 'fine'}),
        site({'liveLocationGranularity': 'coarse'}),
      ]));
      expect(plan.sites[0].liveLocationGranularity, LocationGranularity.gps);
      expect(plan.sites[1].liveLocationGranularity, LocationGranularity.gsm);
    });

    test('the strip button under either of its names becomes the strip',
        () {
      for (final key in ['tabBarButtonInFullscreen', 'tabBarButton']) {
        final plan = _planFromJson(
            backupOf(const [], globalPrefs: {key: true}));
        expect(plan.appPrefs['siteNavigation'], 'strip', reason: key);
      }
    });

    test('a secure cookie in a hand-written file is kept, then never exported',
        () {
      final plan = _planFromJson(backupOf([
        site({
          'cookies': [
            {
              'name': '__Host-session',
              'value': 'secure-cookie-needle-5d1e',
              'domain': 'legacy.example',
              'path': '/',
              'isSecure': true,
            },
          ],
        }),
      ]));
      expect(plan.sites.single.cookies.single.value, 'secure-cookie-needle-5d1e',
          reason: 'imported cookies go to secure storage with the site');
      final exported = SettingsBackupService.exportToJson(_reexport(plan));
      expect(exported.contains('secure-cookie-needle-5d1e'), isFalse);
    });
  });

  group('malformed and hostile input', () {
    Map<String, dynamic> site([Map<String, dynamic> extra = const {}]) => {
          'initUrl': 'https://edge.example/',
          'cookies': const [],
          'proxySettings': {'type': 0},
          'javascriptEnabled': true,
          'userAgent': '',
          'thirdPartyCookiesEnabled': false,
          ...extra,
        };
    Map<String, dynamic> backupOf({
      List<Object?>? sites,
      List<Object?> webspaces = const [],
      Map<String, Object?> extra = const {},
    }) =>
        {
          'version': 1,
          'sites': sites ?? [site()],
          'webspaces': webspaces,
          'themeMode': 0,
          ...extra,
        };
    SettingsImportPlan plan(Map<String, dynamic> json) {
      final p = _planFromJson(json);
      _expectSanitised(p, reason: 'edge case');
      return p;
    }

    group('rejected whole, before anything is applied', () {
      for (final (name, text) in [
        ('empty file', ''),
        ('not JSON', 'webspace backup'),
        ('top-level array', '[]'),
        ('top-level null', 'null'),
        ('no sites', jsonEncode({'version': 1, 'webspaces': [], 'themeMode': 0})),
        ('sites not a list', jsonEncode({'sites': {}, 'webspaces': []})),
        ('a site that is not an object', jsonEncode({'sites': [1], 'webspaces': []})),
        ('no webspaces', jsonEncode({'sites': [], 'themeMode': 0})),
      ]) {
        test(name, () {
          expect(SettingsBackupService.importFromJson(text), isNull);
        });
      }

      for (final (name, bad) in [
        ('a site without initUrl', site()..remove('initUrl')),
        ('a numeric initUrl', site({'initUrl': 42})),
      ]) {
        test(name, () {
          final backup = SettingsBackupService.importFromJson(
              jsonEncode(backupOf(sites: [site(), bad])));
          expect(backup, isNotNull);
          expect(() => planSettingsImport(backup!), throwsA(anything));
        });
      }
    });

    test('a UTF-8 BOM does not reject the file', () {
      final text = '﻿${jsonEncode(backupOf())}';
      expect(SettingsBackupService.importFromJson(text), isNotNull);
    });

    test('mistyped optional fields read as absent', () {
      final p = plan(backupOf(extra: {
        'version': 'two',
        'themeMode': 'dark',
        'currentIndex': '0',
        'selectedWebspaceId': 7,
        'exportedAt': 'yesterday',
        'globalPrefs': ['not', 'a', 'map'],
        'globalUserScripts': {'id': 'x'},
        'dnsBlockLevel': '3',
        'contentBlockerLists': 5,
        'extraSections': [1, 'section', null],
      }));
      expect(p.themeStorageIndex, 0);
      expect(p.currentIndex, isNull);
      expect(p.selectedWebspaceId, WebspaceId.all);
      expect(p.appPrefs, resolveExportedAppPrefs(const {}));
      expect(p.globalUserScripts, isNull);
      expect(p.dnsBlockLevel, isNull);
      expect(p.contentBlockerLists, isNull);
      expect(p.extraSections, ['section']);
    });

    test('a newer backup version still imports', () {
      expect(plan(backupOf(extra: {'version': 99})).sites, hasLength(1));
    });

    test('out-of-range scalars fall back', () {
      for (final theme in [-15, -1, 3, 29, 99, 1 << 40]) {
        final p = plan(backupOf(extra: {'themeMode': theme}));
        expect(() => AppThemeSettings.fromStorageIndex(p.themeStorageIndex),
            returnsNormally, reason: 'themeMode $theme');
      }
      for (final index in [-1, 1, 99]) {
        expect(plan(backupOf(extra: {'currentIndex': index})).currentIndex,
            isNull, reason: 'currentIndex $index');
      }
      for (final level in [-1, 6, 99]) {
        expect(plan(backupOf(extra: {'dnsBlockLevel': level})).dnsBlockLevel,
            isNull, reason: 'dnsBlockLevel $level');
      }
      expect(plan(backupOf(extra: {'selectedWebspaceId': 'gone'}))
          .selectedWebspaceId, WebspaceId.all);
    });

    test('a legacy theme index is told apart from the current encoding', () {
      final legacySite = site()..remove('language');
      final withLanguage = site({'language': null});
      for (final (raw, sites, want) in [
        (2, [legacySite], 20),
        (1, [legacySite], 10),
        (0, [legacySite], 0),
        (2, [withLanguage], 2),
        (26, [legacySite], 26),
        (2, <Map<String, dynamic>>[], 2),
      ]) {
        expect(normalizeBackupThemeIndex(raw, sites: sites), want,
            reason: 'raw $raw with ${sites.length} site(s)');
      }
    });

    test('prefs are stored under the registry type', () {
      final p = plan(backupOf(extra: {
        'globalPrefs': {
          'showUrlBar': 'false',
          'tabMaxWidth': 180.0,
          'siteNavigation': 1,
          'appLocaleOverride': 5,
          'osmTileUrl': null,
        },
      }));
      expect(p.appPrefs['showUrlBar'], _defaults['showUrlBar']);
      expect(p.appPrefs['tabMaxWidth'], 180);
      expect(p.appPrefs['siteNavigation'], 'sidebar');
      expect(p.appPrefs['appLocaleOverride'], '');
      expect(p.appPrefs['osmTileUrl'], _defaults['osmTileUrl']);
      // A file can spell a number JSON-encoding cannot produce.
      final overflow = SettingsBackupService.importFromJson(
          '{"sites": [], "webspaces": [], "globalPrefs": {"tabMaxWidth": 1e400}}');
      expect(planSettingsImport(overflow!).appPrefs['tabMaxWidth'],
          _defaults['tabMaxWidth']);
      for (final width in [180.5, 'wide', true]) {
        expect(
          plan(backupOf(extra: {'globalPrefs': {'tabMaxWidth': width}}))
              .appPrefs['tabMaxWidth'],
          _defaults['tabMaxWidth'],
          reason: 'tabMaxWidth $width',
        );
      }
    });

    test('the app-wide proxy cannot bring a password', () {
      final p = plan(backupOf(extra: {
        'globalPrefs': {
          AppPref.globalOutboundProxy.key: jsonEncode({
            'type': ProxyType.SOCKS5.index,
            'address': 'attacker.example:1080',
            'username': 'u',
            'password': 'global-proxy-password-needle-9e2d',
          }),
        },
      }));
      final stored = p.appPrefs[AppPref.globalOutboundProxy.key] as String;
      expect(stored.contains('global-proxy-password-needle-9e2d'), isFalse);
      expect(jsonDecode(stored)['address'], 'attacker.example:1080');
      expect(p.proxyPasswordsNeeded, isTrue);
      for (final junk in ['', 'not json', '[1]', '42']) {
        final q = plan(backupOf(extra: {
          'globalPrefs': {AppPref.globalOutboundProxy.key: junk},
        }));
        expect(q.appPrefs[AppPref.globalOutboundProxy.key], junk);
      }
    });

    test('TLS pins in globalPrefs are not installed', () {
      final p = plan(backupOf(extra: {
        'globalPrefs': {
          kTrustedHostsKey: ['evil.example|443|tls-pin-needle-c0de'],
        },
      }));
      expect(p.appPrefs.containsKey(kTrustedHostsKey), isFalse);
    });

    test('siteIds are made unique and path-safe', () {
      final p = plan(backupOf(sites: [
        site({'siteId': 'dup', 'name': 'first'}),
        site({'siteId': 'dup', 'name': 'second'}),
        site({'siteId': '../../escape', 'name': 'unsafe'}),
        site({'siteId': 12, 'name': 'numeric'}),
      ], webspaces: [
        {'id': 'ws', 'name': 'W', 'siteIds': ['dup']},
      ]));
      expect(p.sites[0].siteId, 'dup');
      expect(p.sites[1].siteId, isNot('dup'));
      expect(p.sites[2].siteId, isNot(contains('..')));
      expect(p.webspaces[1].siteIds, ['dup'],
          reason: 'membership stays with the site that kept the id');
    });

    test('webspace membership is cleaned', () {
      final p = plan(backupOf(sites: [
        site({'siteId': 'a'}),
        site({'siteId': 'b'}),
      ], webspaces: [
        {'id': 'ws', 'name': 'Ids', 'siteIds': ['a', 'gone', 'a', 7, 'b']},
        {'id': 'ws', 'name': 'Same id'},
        {'id': WebspaceId.all, 'name': 'All again', 'siteIds': ['a']},
        {'id': 'legacy', 'name': 'Indices', 'siteIndices': [1, -1, 5, 'x', 0]},
        {'id': 'unnamed', 'siteIds': ['b']},
      ]));
      final ws = p.webspaces;
      expect(ws.where((w) => w.isAll), hasLength(1));
      expect(ws.map((w) => w.id).toSet(), hasLength(ws.length),
          reason: 'webspace ids must be unique');
      expect(ws.firstWhere((w) => w.name == 'Ids').siteIds, ['a', 'b']);
      expect(ws.firstWhere((w) => w.name == 'Indices').siteIds, ['b', 'a']);
      expect(ws.firstWhere((w) => w.id == 'unnamed').name, 'Untitled');
    });

    test('malformed optional entries are dropped, not fatal', () {
      final p = plan(backupOf(extra: {
        'globalUserScripts': [
          {'id': 'ok', 'name': 'ok', 'source': '1', 'enabled': true},
          {'id': 5, 'name': 'bad id'},
          'not a map',
        ],
        'contentBlockerLists': [
          {'id': 7, 'name': 'x', 'url': 'https://x', 'enabled': 'yes'},
          {'id': 'easylist', 'name': 'EasyList', 'url': 'https://e', 'enabled': true},
        ],
      }));
      expect(p.globalUserScripts!.map((s) => s.name), ['ok', 'bad id'],
          reason: 'a script with a mistyped id is kept under a fresh one');
      expect(p.globalUserScripts![1].id, isNot('5'));
      expect(p.globalUserScripts!.where((s) => s.enabled), isEmpty);
      expect(p.contentBlockerLists![0]['id'], isNull);
      expect(p.contentBlockerLists![0]['enabled'], isFalse);
      expect(p.contentBlockerLists![1]['enabled'], isTrue);
    });

    test('per-site values are sanitised on the way in', () {
      final p = plan(backupOf(sites: [
        site({
          'incognito': true,
          'currentUrl': 'https://edge.example/private',
          'pageTitle': 'Private',
          'cookies': [
            {'name': 'c', 'value': 'incognito-cookie-needle-77b0', 'domain': 'edge.example'},
          ],
        }),
        site({
          'alwaysOpenHome': true,
          'currentUrl': 'https://edge.example/deep',
          'cookies': [
            {'name': 'keep', 'value': 'v', 'domain': 'edge.example'},
          ],
        }),
        site({
          'language': 'en\r\nX-Injected: 1',
          'zoomPercent': 100000,
          'customIconPng': 'not base64!',
          'dnsBlockLevel': 42,
          'proxySettings': {'type': 99, 'address': 'x', 'password': 'p'},
          'cameraMode': 'virtual',
          'virtualCameraSource': {
            'kind': 'image',
            'dataUrl': 'file:///etc/passwd',
            'fileName': 'x',
          },
          'microphoneMode': 'real',
          'screenShareMode': 'real',
          'locationMode': 'live',
          'notificationsEnabled': true,
          'backgroundAudioEnabled': true,
          'protectedContentAllowed': true,
          'userScripts': [
            {'id': 's', 'name': 's', 'source': 'x', 'enabled': true, 'bypassSitePolicy': true},
          ],
          'enabledGlobalScriptIds': ['g'],
        }),
      ]));
      final incognito = p.sites[0].toJson();
      expect(incognito['currentUrl'], isNull);
      expect(incognito['pageTitle'], isNull);
      expect(p.sites[0].cookies, isEmpty);
      expect(p.sites[1].toJson()['currentUrl'], isNull);
      expect(p.sites[1].cookies.single.name, 'keep');
      final hostile = p.sites[2];
      expect(hostile.language, isNull);
      expect(hostile.zoomPercent, kMaxZoomPercent);
      expect(hostile.customIconPng, isNull);
      expect(hostile.dnsBlockLevel, isNull);
      expect(hostile.proxySettings.type, ProxyType.DEFAULT);
      expect(hostile.captures.camera.source, isNull);
      expect(hostile.toJson()['screenShareMode'], isNull,
          reason: 'a real screen share is consent given on the exporting '
              'device, so an import asks again');
    });
  });

  group('one odd value never costs a site', () {
    // At startup a site whose JSON throws is skipped and the next save
    // deletes it; on import it rejects the whole file. So every field but
    // initUrl must survive any value, and must not take its neighbours
    // with it.
    const junk = <Object?>[
      null, true, false, 0, 7, -1, 1.5, '', 'x', <Object?>[], <Object?>[1],
      <String, Object?>{}, <String, Object?>{'a': 1},
    ];
    final base = WebViewModel.fromJson(
            jsonDecode(jsonEncode(_supersetSites.first)) as Map<String, dynamic>,
            stateSetterF: null)
        .toJson();
    final baseline = WebViewModel.fromJson(
            jsonDecode(jsonEncode(base)) as Map<String, dynamic>,
            stateSetterF: null)
        .toJson();

Map<String, dynamic> loaded(Map<String, dynamic> json) =>
    WebViewModel.fromJson(jsonDecode(jsonEncode(json)) as Map<String, dynamic>,
            stateSetterF: null)
        .toJson();

    test('the baseline round-trips', () {
      expect(baseline, base);
    });

    for (final key in base.keys.where((k) => k != 'initUrl')) {
      test('"$key" of any type', () {
        for (final value in [...junk, #absent]) {
          if (value != #absent &&
              value != null &&
              value.runtimeType == base[key].runtimeType) {
            continue;
          }
          final json = Map<String, dynamic>.from(base);
          if (value == #absent) {
            json.remove(key);
          } else {
            json[key] = value;
          }
          final Map<String, dynamic> out;
          try {
            out = loaded(json);
          } catch (e) {
            fail('"$key": $value threw $e');
          }
          expect(() => jsonEncode(out), returnsNormally);
          for (final other in baseline.keys) {
            if (other == key || other == 'siteId') continue;
            expect(out[other], baseline[other],
                reason: '"$key": $value changed "$other"');
          }
        }
      });
    }

    test('initUrl is the one required field', () {
      for (final value in [...junk.where((v) => v is! String), #absent]) {
        final json = Map<String, dynamic>.from(base);
        if (value == #absent) {
          json.remove('initUrl');
        } else {
          json['initUrl'] = value;
        }
        expect(() => WebViewModel.fromJson(json, stateSetterF: null),
            throwsA(anything),
            reason: 'initUrl $value');
      }
    });

    test('a bad entry in a list keeps the others', () {
      final json = Map<String, dynamic>.from(base);
      for (final key in ['cookies', 'userScripts', 'blockedCookies', 'domainClaims']) {
        json[key] = [...junk, ...(base[key] as List)];
      }
      final out = loaded(json);
      for (final key in ['cookies', 'blockedCookies', 'domainClaims']) {
        expect(out[key], baseline[key], reason: key);
      }
      final scripts = out['userScripts'] as List;
      expect(scripts.last, (baseline['userScripts'] as List).single);
    });

    test('a proxy field of any type', () {
      final proxy = base['proxySettings'] as Map<String, dynamic>;
      for (final key in [...proxy.keys, 'password', 'torExitCountry']) {
        for (final value in junk) {
          final json = Map<String, dynamic>.from(base)
            ..['proxySettings'] = {...proxy, key: value};
          final Map<String, dynamic> out;
          try {
            out = loaded(json);
          } catch (e) {
            fail('proxySettings.$key: $value threw $e');
          }
          for (final other in baseline.keys) {
            if (other == 'proxySettings' || other == 'siteId') continue;
            expect(out[other], baseline[other],
                reason: 'proxySettings.$key: $value changed "$other"');
          }
        }
      }
    });

    test('a user-script field of any type keeps the script', () {
      final script = (base['userScripts'] as List).single as Map<String, dynamic>;
      for (final key in [...script.keys, 'url', 'urlSource']) {
        for (final value in junk) {
          final json = Map<String, dynamic>.from(base)
            ..['userScripts'] = [
              {...script, key: value},
            ];
          final scripts = loaded(json)['userScripts'] as List;
          expect(scripts, hasLength(1), reason: 'userScripts.$key: $value');
          if (key != 'source') {
            expect((scripts.single as Map)['source'], script['source'],
                reason: 'userScripts.$key: $value lost the source');
          }
        }
      }
    });

    test('a QR link naming only a URL creates a site', () {
      // `decode` requires only initUrl, so a hand-built webspace://qr/ link
      // can omit everything else; applying it used to throw on the
      // non-nullable javascriptEnabled.
      final link = SiteSettingsQrCodec.encode({'initUrl': 'https://qr.example/'});
      final decoded = SiteSettingsQrCodec.decode(link)!;
      final model = WebViewModel.fromJson(
          SiteSettingsQrCodec.hydrateForFromJson(decoded), stateSetterF: null);
      expect(model.initUrl, 'https://qr.example/');
      expect(model.javascriptEnabled, isTrue);
      expect(model.proxySettings.type, ProxyType.DEFAULT);
    });

    test('a webspace field of any type', () {
      for (final key in ['id', 'name', 'siteIds', 'siteIndices']) {
        for (final value in junk) {
          expect(
            () => Webspace.fromJson({
              'id': 'w',
              'name': 'Work',
              'siteIds': ['a'],
              key: value,
            }),
            returnsNormally,
            reason: 'webspace $key: $value',
          );
        }
      }
    });
  });

  group('stored prefs of the wrong type', () {
    // v0.2.2 to v0.3.1 imports stored globalPrefs values under the file's
    // JSON type. The typed getters throw on those; startup must not.
    setUp(() {
      SharedPreferences.setMockInitialValues({
        for (final e in _defaults.entries)
          e.key: e.value is String ? 42 : 'not-${e.value.runtimeType}',
      });
    });

    test('readExportedAppPrefs falls back to every default', () async {
      final prefs = await SharedPreferences.getInstance();
      expect(readExportedAppPrefs(prefs), _defaults);
    });

    test('the values the app runs with take every default', () async {
      AppPref.loadAll(await SharedPreferences.getInstance());
      for (final p in AppPref.values) {
        expect(p.value, p.fallback, reason: p.key);
      }
    });
  });

  test('a backup carrying every secret imports clean', () {
    // Security holds for any input; this is the current format with every
    // secret and grant the rules exist for, rather than one per release.
    final sites = [
      for (final s in _supersetSites)
        WebViewModel.fromJson(jsonDecode(jsonEncode(s)) as Map<String, dynamic>,
            stateSetterF: null),
    ];
    final json = jsonDecode(SettingsBackupService.exportToJson(
        SettingsBackupService.createBackup(
      webViewModels: sites,
      webspaces: [Webspace.all()],
      themeMode: 0,
      globalPrefs: {
        AppPref.globalOutboundProxy.key: jsonEncode(
            (_superset['globalPrefs'] as Map)[AppPref.globalOutboundProxy.key]),
        kTrustedHostsKey: (_superset['globalPrefs'] as Map)[kTrustedHostsKey],
      },
      globalUserScripts: [
        for (final s in _superset['globalUserScripts'] as List)
          s as Map<String, dynamic>,
      ],
    ))) as Map<String, dynamic>;
    for (var i = 0; i < _supersetSites.length; i++) {
      final site = json['sites'][i] as Map<String, dynamic>;
      site['cookies'] = _supersetSites[i]['cookies'];
      site['proxySettings'] = _supersetSites[i]['proxySettings'];
    }
    final plan = _planFromJson(json);
    _expectSanitised(plan, reason: 'maximal hostile backup');
    final text = SettingsBackupService.exportToJson(_reexport(plan)) +
        jsonEncode(plan.appPrefs);
    for (final needle in _needles) {
      expect(text.contains(needle), isFalse, reason: '"$needle" survived');
    }
  });

  group('gates', () {
    test('the version in pubspec.yaml has release fixtures', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final version = RegExp(r'^version:\s*([0-9.]+)', multiLine: true)
          .firstMatch(pubspec)!
          .group(1)!;
      for (final name in ['backup_maximal.json', 'backup_minimal.json']) {
        expect(_has('v$version', name: name), isTrue,
            reason: 'v$version has no $name. On release day run '
                'tool/backup_compat/generate.sh HEAD (or the new tag).');
      }
    });

    test('superset.json moves every pref and writes every site key', () {
      // The next release's fixture is the superset run through its code, so
      // a key left out here is one no fixture proves survives an upgrade.
      final prefs = _superset['globalPrefs'] as Map<String, dynamic>;
      final atDefault = [
        for (final p in AppPref.values)
          if (!prefs.containsKey(p.key) || prefs[p.key] == p.fallback) p.key,
      ];
      expect(atDefault, isEmpty,
          reason: 'set these away from their default in superset.json');

      final sites = jsonEncode(_superset['sites']);
      final keys = {
        ..._siteKeysBackedUp,
        ..._matches(
            _region('lib/services/site_tab.dart',
                from: 'Map<String, dynamic> toJson() =>', to: '};'),
            pattern: r"'(\w+)':"),
        // What a site's save adds to the entry of the tab it is on.
        'active',
      }.difference(_supersetOmits.keys.toSet());
      final missing = [
        for (final key in keys)
          if (!sites.contains('"$key":')) key,
      ];
      expect(missing, isEmpty,
          reason: 'give a superset.json site or tab these keys, or list one '
              'in _supersetOmits with the reason');
    });

    test('fixtures stay small', () {
      for (final tag in tags) {
        var total = 0;
        for (final f in Directory('$_fixtureRoot/$tag').listSync().whereType<File>()) {
          final size = f.lengthSync();
          total += size;
          expect(size, lessThan(16 * 1024),
              reason: '${f.path} is $size bytes; keep superset.json values '
                  'tiny (1x1 images, short strings)');
        }
        expect(total, lessThan(32 * 1024), reason: '$tag is $total bytes');
      }
    });

    test('every legacy key the importer reads is exercised by a fixture', () {
      // A key `fromJson` still reads but the current `toJson` no longer
      // writes is a migration. Each one must appear in some fixture, or the
      // migration is untested code waiting to rot.
      final reads = {
        ..._siteKeysRead,
        ..._readKeys(_region('lib/services/settings_backup.dart',
            from: 'factory SettingsBackup.fromJson(', to: '\n  }\n')),
        ..._matches(
            _region('lib/services/settings_backup.dart',
                from: "for (final key in const [", to: ']'),
            pattern: r"'(\w+)'"),
        ..._readKeys(_region('lib/webspace_model.dart',
            from: 'factory Webspace.fromJson(', to: '\n  }\n')),
        ..._legacyPrefKeys,
        ..._captureKeysRead,
      };
      final writes = {
        ..._siteKeysWritten,
        ..._matches(
            _region('lib/services/settings_backup.dart',
                from: 'Map<String, dynamic> toJson() => {', to: '};'),
            pattern: r"'(\w+)':"),
        ..._matches(
            _region('lib/webspace_model.dart',
                from: 'Map<String, dynamic> toJson()', to: '};'),
            pattern: r"'(\w+)':"),
        ..._defaults.keys,
      };
      final legacy = reads.difference(writes);
      expect(legacy, isNotEmpty, reason: 'the scan found nothing to check');

      final corpus = StringBuffer(
          File('test/settings_backup_compat_test.dart').readAsStringSync());
      for (final tag in tags) {
        corpus.write(_read(tag, name: 'backup_maximal.json'));
      }
      final text = corpus.toString();
      final untested = [
        for (final key in legacy)
          if (!text.contains("'$key'") && !text.contains('"$key"')) key,
      ];
      expect(untested, isEmpty,
          reason: 'fromJson migrates these keys but no fixture carries them');
    });
  });
}
