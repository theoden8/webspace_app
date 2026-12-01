/// Pure-Dart plan for applying a settings backup: everything the import does
/// to live state is decided here, before any of it is touched, so a backup
/// that cannot be applied whole is refused whole. `BackupController.import` shows the
/// dialogs, calls [planSettingsImport] and carries the plan out.
///
/// Backups carry no reliable format marker (`version` has been 1 since the
/// first release), so every legacy shape is recognised from the data itself.
/// `test/settings_backup_compat_test.dart` replays what each release really
/// exported through this engine.
library;

import 'dart:convert';

// ignore: webspace_lints/engine_impure
import 'package:webspace/services/archive.dart';
import 'package:webspace/services/container_color_engine.dart';
import 'package:webspace/services/dns_level_mask_engine.dart'
    show kDnsLevelOff, kDnsMaxLevel;
import 'package:webspace/services/outbound_preference.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/settings_backup.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/origin_choices.dart';
import 'package:webspace/settings/proxy.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/services/proxy_library.dart'
    show ProxyLibraryData, resolveLibrary;
import 'package:webspace/settings/user_script.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/settings/web_extension_backup.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/web_view_model.dart';
// ignore: webspace_lints/engine_impure
import 'package:webspace/web_view_model_search.dart';
import 'package:webspace/webspace_model.dart';
import 'package:webspace/settings/site_field.dart';
import 'package:webspace/settings/site_ids.dart';

/// A restored site's choices for the backup's extensions, by the ids they
/// had on the device that exported it, held until the import links those
/// extensions to this device's library (WEBEXT-011).
typedef HeldExtensionChoices = ({
  WebViewModel site,
  Map<WebExtensionId, bool> choices,
});

/// A suggested site as the backup lists it.
typedef ImportedSuggestion = ({String name, String url, String domain});

/// A script the backup ran that [sanitizeImportedSites] switched off, held
/// until the user reads it and turns it back on (BACKUP-015).
sealed class HeldScript {
  const HeldScript(this.script);

  final UserScriptConfig script;

  /// The restored sites it ran on.
  List<WebViewModel> get sites;

  /// Runs it again on [sites], as the backup had it.
  void release();
}

/// A site's own script that the backup had switched on.
final class HeldSiteScript extends HeldScript {
  const HeldSiteScript(super.script, {required this.site});

  final WebViewModel site;

  @override
  List<WebViewModel> get sites => [site];

  @override
  void release() {
    assert(site.userScripts.contains(script), 'a script of its own site');
    script.enabled = true;
  }
}

/// A global script, with the sites that had opted into it.
final class HeldGlobalScript extends HeldScript {
  const HeldGlobalScript(super.script, {required this.sites});

  @override
  final List<WebViewModel> sites;

  @override
  void release() {
    for (final site in sites) {
      site.enabledGlobalScriptIds.add(script.id);
    }
  }
}

/// Only release scripts on sites the user selected in the restore review.
/// A global script is held with just those sites, so its other opt-ins stay off.
List<HeldScript> heldScriptsForSites(
  List<HeldScript> held, {
  required Set<SiteId> siteIds,
  required bool includeGlobalScripts,
}) => [
  for (final script in held)
    if (script is HeldSiteScript && siteIds.contains(script.site.siteId))
      script
    else if (script is HeldGlobalScript && includeGlobalScripts)
      if (script.sites.any((site) => siteIds.contains(site.siteId)))
        HeldGlobalScript(
          script.script,
          sites: script.sites
              .where((site) => siteIds.contains(site.siteId))
              .toList(),
        ),
];

/// The parsed backup keeps its original ids for compatibility checks. When
/// installing its globals, give each a fresh local id and move the backup's
/// held per-site opt-ins to that id. A retained site or closed archive can
/// therefore never opt into newly imported code through an old id.
({List<UserScriptConfig> scripts, List<HeldScript> held})
remintImportedGlobalScripts(
  List<UserScriptConfig> scripts, {
  required List<HeldScript> held,
}) {
  final firstByBackupId = <UserScriptId, UserScriptConfig>{};
  final localScripts = <UserScriptConfig>[];
  final usedIds = {for (final script in scripts) script.id};
  for (final script in scripts) {
    late UserScriptId localId;
    do {
      localId = UserScriptId.mint();
    } while (!usedIds.add(localId));
    final local = UserScriptConfig.fromJson({
      ...script.toJson(),
      'id': localId,
    });
    firstByBackupId.putIfAbsent(script.id, () => local);
    localScripts.add(local);
  }
  return (
    scripts: localScripts,
    held: [
      for (final script in held)
        if (script is HeldGlobalScript)
          HeldGlobalScript(
            firstByBackupId[script.script.id]!,
            sites: script.sites,
          )
        else
          script,
    ],
  );
}

/// Replacing the global script library invalidates opt-ins on sites retained
/// from this device. A backup script can reuse an old id with different code;
/// leaving an opt-in set would run that code without the site's review choice.
/// Imported sites were already sanitized and are reenabled only after review.
List<WebViewModel> clearRetainedGlobalScriptOptIns(
  Iterable<WebViewModel> retainedSites,
) {
  final changed = <WebViewModel>[];
  for (final site in retainedSites) {
    if (site.enabledGlobalScriptIds.isEmpty) continue;
    site.enabledGlobalScriptIds.clear();
    changed.add(site);
  }
  return changed;
}

/// Partial imports retain existing collections and add selected backup
/// memberships to matching collection ids, including chosen empty folders.
List<Webspace> mergeBackupWebspaces(
  List<Webspace> current, {
  required List<Webspace> imported,
}) {
  final result = <Webspace>[
    Webspace.all(),
    for (final space in current)
      if (!space.isAll && !space.isArchiveTier) space.copyWith(),
  ];
  for (final space in imported) {
    if (space.isAll) continue;
    final existing = result.indexWhere((item) => item.id == space.id);
    if (existing < 0) {
      result.add(space);
    } else {
      result[existing].siteIds = {
        ...result[existing].siteIds,
        ...space.siteIds,
      }.toList();
    }
  }
  return result;
}

/// What an import applies, made only by [planSettingsImport], so nothing
/// reaches live state that the whole backup was not checked for (BACKUP-013).
class SettingsImportPlan {
  final List<WebViewModel> sites;

  /// [Webspace.all] first, then the backup's webspaces with `siteIds`
  /// resolved against [sites].
  final List<Webspace> webspaces;

  /// In the current `themeMode * 10 + accent` encoding.
  final int themeStorageIndex;

  /// Every `AppPref` key with a value of its declared type.
  final Map<String, Object> appPrefs;

  final WebspaceId selectedWebspaceId;
  final int? currentIndex;

  /// Null when the backup has no such section, which leaves the device's
  /// own list alone.
  final List<UserScriptConfig>? globalUserScripts;

  /// What [sanitizeImportedSites] switched off that the backup ran.
  final List<HeldScript> heldScripts;

  /// The extensions the backup carries; null when it carries none.
  final BackupExtensions? webExtensions;

  /// Each site's choices for [webExtensions], which [sanitizeImportedSites]
  /// cleared; empty when the backup carries no extensions.
  final List<HeldExtensionChoices> heldExtensionChoices;
  final List<ImportedSuggestion>? suggestedSites;
  final int? dnsBlockLevel;
  final List<Map<String, dynamic>>? contentBlockerLists;
  final List<String> extraSections;

  /// The backup named a proxy username, so its password (never exported)
  /// has to be re-entered.
  final bool proxyPasswordsNeeded;
  final bool blocklistsNeedDownload;

  const SettingsImportPlan._({
    required this.sites,
    required this.webspaces,
    required this.themeStorageIndex,
    required this.appPrefs,
    required this.selectedWebspaceId,
    required this.currentIndex,
    required this.globalUserScripts,
    required this.heldScripts,
    required this.webExtensions,
    required this.heldExtensionChoices,
    required this.suggestedSites,
    required this.dnsBlockLevel,
    required this.contentBlockerLists,
    required this.extraSections,
    required this.proxyPasswordsNeeded,
    required this.blocklistsNeedDownload,
  });
}

/// Build the plan for [backup]. Throws when a site cannot be parsed; nothing
/// has been applied at that point, so the caller reports the backup invalid
/// and leaves live state as it was.
SettingsImportPlan planSettingsImport(
  SettingsBackup backup, {
  Function? stateSetterF,
  Set<int>? selectedSiteIndices,
  Set<int>? selectedWebspaceIndices,
  Set<int>? siteScriptIndices,
  Set<int>? siteCookieIndices,
  Set<int>? siteExtensionIndices,
  Set<SiteId> keeping = const {},
}) {
  final sites = <WebViewModel>[];
  final seenIds = <String>{};
  for (var index = 0; index < backup.sites.length; index++) {
    var json = Map<String, dynamic>.of(backup.sites[index]);
    if (siteScriptIndices != null && !siteScriptIndices.contains(index)) {
      json.remove(SiteField.userScripts.key);
      json.remove(SiteField.enabledGlobalScriptIds.key);
    }
    if (siteCookieIndices != null && !siteCookieIndices.contains(index)) {
      json[SiteField.cookies.key] = <dynamic>[];
    }
    if (siteExtensionIndices != null && !siteExtensionIndices.contains(index)) {
      json.remove(SiteField.webExtensionChoices.key);
    }
    final id = SiteId.parse(json[SiteField.siteId.key]);
    // Two sites sharing a siteId would share one container: one cookie jar,
    // one storage partition. The first keeps the id, later ones get fresh.
    if (id != null && !seenIds.add(id)) {
      json = Map<String, dynamic>.from(json)..remove('siteId');
    }
    sites.add(WebViewModel.fromJson(json, stateSetterF: stateSetterF));
  }
  final globalScripts = backup.globalUserScripts
      ?.map(UserScriptConfig.fromJson)
      .toList();
  final heldExtensionChoices = [
    if (backup.webExtensions != null)
      for (final site in sites)
        if (site.webExtensionChoices.isNotEmpty)
          (site: site, choices: Map.of(site.webExtensionChoices)),
  ];
  var heldScripts = sanitizeImportedSites(
    sites,
    globalScripts: globalScripts ?? const [],
  );
  // TAB-018: a restored site keeps its colour unless a site before it holds
  // it, which a re-minted duplicate or a hand-edited backup can. A released
  // site gets the least used colour when the import is applied.
  final colours = ContainerColorEngine.release([
    for (final s in sites) s.containerColor,
  ], paletteSize: kContainerPaletteSize);
  for (var i = 0; i < sites.length; i++) {
    sites[i].containerColor = colours[i];
  }

  final webspaces = SettingsBackupService.restoreWebspaces(
    backup,
    selectedIndices: selectedWebspaceIndices,
  );
  _dedupeWebspaceIds(webspaces);
  promoteLegacySiteIndices(webspaces, sites: sites);
  final allSites = List<WebViewModel>.of(sites);
  if (selectedSiteIndices != null) {
    final selectedIds = {
      for (final index in selectedSiteIndices)
        if (index >= 0 && index < allSites.length) allSites[index].siteId,
    };
    sites.removeWhere((site) => !selectedIds.contains(site.siteId));
    heldExtensionChoices.removeWhere(
      (held) => !selectedIds.contains(held.site.siteId),
    );
    heldScripts = heldScriptsForSites(
      heldScripts,
      siteIds: selectedIds,
      includeGlobalScripts: true,
    );
  }
  // A restore keeps the listed sites too ([keeping], BACKUP-017): references
  // to them stay.
  final known = {for (final s in sites) s.siteId, ...keeping};
  for (final ws in webspaces) {
    if (ws.isAll) continue;
    final seen = <String>{};
    ws.siteIds = [
      for (final id in ws.siteIds)
        if (known.contains(id) && seen.add(id)) id,
    ];
  }
  // LIR-017: a restored site routes only to a site the backup restores.
  OutboundPreferenceGc.pruneAll<WebViewModel>(
    sites,
    prefsOf: (s) => s.outboundPreferences,
    setPrefs: (s, {required prefs}) => s.outboundPreferences = prefs,
    isCandidate: (_, {required targetSiteId}) => known.contains(targetSiteId),
  );
  // LIR-031: and searches only with one.
  for (final site in sites) {
    site.pruneSearchReferences(known.contains);
  }
  final appPrefs = resolveExportedAppPrefs(backup.globalPrefs);
  final searchDefault = AppPref.webSearchDefaultSite.fromBackup(
    backup.globalPrefs,
  );
  if (searchDefault.isNotEmpty && !known.contains(searchDefault)) {
    appPrefs[AppPref.webSearchDefaultSite.key] = '';
  }

  final selected = backup.selectedWebspaceId;
  final current = backup.currentIndex;

  return SettingsImportPlan._(
    sites: sites,
    webspaces: webspaces,
    themeStorageIndex: normalizeBackupThemeIndex(
      backup.themeMode,
      sites: backup.sites,
    ),
    appPrefs: appPrefs,
    selectedWebspaceId:
        selected != null && webspaces.any((ws) => ws.id == selected)
        ? selected
        : WebspaceId.all,
    currentIndex: current != null && current >= 0 && current < allSites.length
        ? sites.contains(allSites[current])
              ? sites.indexOf(allSites[current])
              : null
        : null,
    globalUserScripts: globalScripts,
    heldScripts: heldScripts,
    webExtensions: backup.webExtensions,
    heldExtensionChoices: heldExtensionChoices,
    suggestedSites: backup.suggestedSites == null
        ? null
        : [
            for (final e in backup.suggestedSites!)
              if ((e['name'], e['url'], e['domain']) case (
                final String name,
                final String url,
                final String domain,
              ))
                (name: name, url: url, domain: domain),
          ],
    dnsBlockLevel: switch (backup.dnsBlockLevel) {
      final int level when level >= kDnsLevelOff && level <= kDnsMaxLevel =>
        level,
      _ => null,
    },
    contentBlockerLists: backup.contentBlockerLists == null
        ? null
        : [
            for (final e in backup.contentBlockerLists!)
              {
                'id': e['id'] is String ? e['id'] : null,
                'name': e['name'] is String ? e['name'] : null,
                'url': e['url'] is String ? e['url'] : null,
                'enabled': e['enabled'] == true,
              },
          ],
    extraSections: backup.extraSections ?? const [],
    proxyPasswordsNeeded: _backupNamesProxyUsername(backup),
    blocklistsNeedDownload:
        (backup.dnsBlockLevel is int && backup.dnsBlockLevel! > kDnsLevelOff) ||
        (backup.contentBlockerLists?.any((e) => e['enabled'] == true) ?? false),
  );
}

/// Strip what a backup file must not be able to hand a restored site
/// (BACKUP-011). A backup is a plain JSON file the user was given, so
/// everything in it is attacker-authorable:
///   * a proxy password never rides an export (PWD-005) and so can only have
///     been hand-written in; restoring it would point the site's traffic at
///     someone else's authenticated proxy;
///   * a user script injects at document start with full page privileges, on
///     whatever site the same file chose. Nothing restored runs before the
///     user has opened it and said yes;
///   * a permission grant is consent the user gave on the exporting device.
///
/// Returns the scripts it switched off that ran somewhere, so the user can
/// turn them back on without rebuilding the backup's choices from memory.
List<HeldScript> sanitizeImportedSites(
  List<WebViewModel> sites, {
  required List<UserScriptConfig> globalScripts,
}) {
  final globalOptIns = {for (final g in globalScripts) g.id: <WebViewModel>[]};
  final heldSiteScripts = <HeldSiteScript>[];
  for (final g in globalScripts) {
    g.enabled = false;
  }
  for (final site in sites) {
    site.proxySettings = site.proxySettings.copyWith(password: (null,));
    // Global scripts inject on per-site opt-in regardless of their own
    // `enabled` flag (`combineUserScripts` forces that true), so the opt-in
    // set is what has to be dropped.
    for (final id in site.enabledGlobalScriptIds) {
      globalOptIns[id]?.add(site);
    }
    site.enabledGlobalScriptIds.clear();
    // The ids name another device's extension library (WEBEXT-011).
    site.webExtensionChoices.clear();
    for (final script in site.userScripts) {
      if (script.enabled) {
        heldSiteScripts.add(HeldSiteScript(script, site: site));
      }
      script.enabled = false;
    }
    // A grant that hands the page a real device or capability is consent the
    // user gave on the exporting device. Reset each to the state that asks
    // again (or, where the capability has no prompt, to off); simulated and
    // blocked states grant nothing and stay.
    site.captures = site.captures.withoutRealGrants();
    if (site.locationMode == LocationMode.live) {
      site.locationMode = LocationMode.off;
    }
    if (site.protectedContentAllowed == true) {
      site.protectedContentAllowed = null;
    }
    site.notificationsEnabled = false;
    site.backgroundAudioEnabled = false;
    // No export carries what other origins were answered; a file that does
    // was written by hand (PERM-002).
    site.originChoices = OriginChoices.none;
  }
  return [
    for (final g in globalScripts)
      if (globalOptIns.remove(g.id) case final optedIn? when optedIn.isNotEmpty)
        HeldGlobalScript(g, sites: optedIn),
    ...heldSiteScripts,
  ];
}

/// An archive section a backup restores, its sites sanitized as an app-tier
/// import's are (SEC-041): a grant, a script or a capability in it is
/// consent given on the exporting device. A local close and reopen never
/// comes this way, so consent given here stays.
ArchiveState sanitizeImportedArchive(ArchiveState section) {
  section.pendingOut = null;
  section.pendingRemoval = null;
  final sites = [
    for (final json in section.sites)
      WebViewModel.fromJson(
        Map<String, dynamic>.from(json),
        stateSetterF: () {},
        isArchiveTier: true,
      ),
  ];
  sanitizeImportedSites(sites, globalScripts: const []);
  return section.copyWith(sites: [for (final s in sites) s.toArchiveJson()]);
}

/// Webspaces written before membership was keyed by siteId (v0.2.3 and
/// earlier) carry positional `siteIndices`. Resolve them against [sites] in
/// their saved order. Idempotent. Returns whether anything changed.
bool promoteLegacySiteIndices(
  List<Webspace> webspaces, {
  required List<WebViewModel> sites,
}) {
  var migrated = false;
  for (final ws in webspaces) {
    if (ws.isAll) continue;
    if (ws.siteIds.isNotEmpty || ws.siteIndices.isEmpty) continue;
    ws.siteIds = [
      for (final idx in ws.siteIndices)
        if (idx >= 0 && idx < sites.length) sites[idx].siteId,
    ];
    migrated = true;
  }
  return migrated;
}

/// v0.0.4 and v0.0.5 exported `ThemeMode.index` (0 system, 1 light, 2 dark);
/// from v0.1.0 the value is `themeMode * 10 + accent`. The two overlap on
/// 0..2, so the old form is told apart by shape: v0.1.0 also began writing
/// `language` on every site. A negative index would make
/// `AppThemeSettings.fromStorageIndex` read `ThemeMode.values[-1]`.
int normalizeBackupThemeIndex(
  int raw, {
  required List<Map<String, dynamic>> sites,
}) {
  if (raw < 0) return 0;
  final legacy =
      raw <= 2 &&
      sites.isNotEmpty &&
      !sites.any((s) => s.containsKey('language'));
  return legacy ? raw * 10 : raw;
}

/// `host:port` of the app-wide proxy [backup] would install, or null when it
/// sets none. Shown in the import confirmation.
String? backupGlobalProxyAddress(SettingsBackup backup) {
  final proxy = _decodeProxyPref(
    backup.globalPrefs[AppPref.globalOutboundProxy.key],
  );
  if (proxy == null) return null;
  final type = proxy['type'];
  if (type is! int || type == ProxyType.DEFAULT.index) return null;
  // An app-wide proxy that uses the backup's proxy library installs the
  // address that library resolves it to.
  if (type == ProxyType.SAVED.index || type == ProxyType.GATEWAY.index) {
    return resolveLibrary(
      UserProxySettings.fromJson(proxy),
      library: ProxyLibraryData.decode(
        backup.globalPrefs[AppPref.proxyLibrary.key],
      ),
    ).route.address;
  }
  final address = proxy['address'];
  if (address is! String || address.isEmpty) return null;
  return address;
}

/// How many user scripts [backup] would install, global plus per-site.
int backupUserScriptCount(SettingsBackup backup) {
  var count = backup.globalUserScripts?.length ?? 0;
  for (final site in backup.sites) {
    final scripts = site['userScripts'];
    if (scripts is List) count += scripts.length;
  }
  return count;
}

Map<String, dynamic>? _decodeProxyPref(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  } on FormatException {
    return null;
  }
}

bool _backupNamesProxyUsername(SettingsBackup backup) {
  bool named(Object? proxy) =>
      proxy is Map &&
      proxy['username'] is String &&
      (proxy['username'] as String).isNotEmpty;
  return backup.sites.any((s) => named(s['proxySettings'])) ||
      named(
        _decodeProxyPref(backup.globalPrefs[AppPref.globalOutboundProxy.key]),
      ) ||
      _libraryNamesUsername(
        ProxyLibraryData.decode(backup.globalPrefs[AppPref.proxyLibrary.key]),
      );
}

bool _libraryNamesUsername(ProxyLibraryData lib) {
  bool named(String? u) => u != null && u.isNotEmpty;
  return lib.credentials.any((c) => named(c.username)) ||
      lib.proxies.any((p) => named(p.settings.username));
}

/// A repeated id would make selection and edits land on whichever copy is
/// found first; later copies get a fresh id instead.
void _dedupeWebspaceIds(List<Webspace> webspaces) {
  final seen = <String>{};
  for (final ws in webspaces) {
    if (seen.add(ws.id)) continue;
    ws.id = Webspace(name: ws.name).id;
    seen.add(ws.id);
  }
}
