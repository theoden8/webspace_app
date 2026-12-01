import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webspace/controllers/backup_controller.dart';
import 'package:webspace/controllers/background_sites_controller.dart';
import 'package:webspace/controllers/shell_store.dart';
import 'package:webspace/controllers/site_import.dart';
import 'package:webspace/controllers/site_set_change.dart';
import 'package:webspace/controllers/site_set_commit.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/l10n/runtime/arb_messages.dart';
import 'package:webspace/services/cookie_commits.dart';
import 'package:webspace/services/settings_backup.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/web_view_model.dart';

import 'helpers/archive_harness.dart';
import 'helpers/fake_backup_prompts.dart';
import 'helpers/model_fixture.dart';

WebViewModel _site(String id) => WebViewModel(
  siteId: SiteId(id),
  initUrl: 'https://$id.test/',
  name: id.toUpperCase(),
);

/// The page as a restore reaches it; it goes away once the import has
/// landed, so the restore stops before the work that follows it.
final class _Page implements BackupHost, SiteImportHost {
  _Page(this.harness);

  final ArchiveHarness harness;
  bool landed = false;

  @override
  bool get mounted => !landed;

  @override
  void rebuild() {}

  @override
  void toast(
    Localized Function(AppLocalizations loc) message, {
    Duration duration = const Duration(seconds: 4),
    bool floating = false,
  }) {}

  @override
  Future<void> commitSites(FunnelChange change) async =>
      harness.runtime.applied(change);

  @override
  Future<void> activate(WebViewModel? site) async {}

  @override
  void themeChanged() {}

  @override
  SiteSetStage stageSites(SiteDrop drop) => AppliedStage((commit) {
    harness.runtime.apply(drop, commit: commit);
    landed = true;
  });

  @override
  Future<void> endOfFrame() async {}
}

/// Nothing a restore that stops at its confirmation reaches.
final class _NoBackground implements BackgroundSitesHost {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('a restore asks nothing of background sites');
}

BackupRestoreChoices _sitesOnly(Set<int> indices) => BackupRestoreChoices(
  restoreSites: true,
  restoreAppSettings: false,
  restoreGlobalScripts: false,
  restoreExtensions: false,
  siteIndices: indices,
  webspaceIndices: const {},
  siteScriptIndices: indices,
  siteCookieIndices: const {},
  siteExtensionIndices: const {},
  appPrefKeys: const {},
  scriptSiteIndices: const {},
  extensionSiteIndices: const {},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ArchiveHarness harness;
  late _Page page;
  late List<WebViewModel> listed;

  BackupController controller(FakeBackupPrompts prompts) {
    final sites = harness.runtime;
    return BackupController(
      sites,
      host: page,
      prompts: prompts,
      shell: ShellStore(sites),
      archives: harness.archives,
      background: BackgroundSitesController(
        sites,
        host: _NoBackground(),
        cookies: CookieCommits(flush: () async {}),
      ),
      imports: SiteImport(sites, host: page),
    );
  }

  /// A backup of site b alone, as its settings export it.
  SettingsBackup oneSite() => SettingsBackup(
    version: 1,
    sites: [_site('b').toJson()],
    webspaces: const [],
    themeMode: 0,
    exportedAt: DateTime(2026),
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    harness = ArchiveHarness();
    page = _Page(harness);
    listed = [_site('a'), _site('b'), _site('c')];
    harness.load(listed);
  });

  test('a restore whose site shares an id with a listed one asks first, '
      'naming it, and a no changes nothing (BACKUP-017)', () async {
    final prompts = FakeBackupPrompts(
      backup: oneSite(),
      choices: _sitesOnly({0}),
      replaceAnswer: false,
    );

    await controller(prompts).import();

    expect(prompts.reviewedListed.single, {
      SiteId('a'),
      SiteId('b'),
      SiteId('c'),
    });
    expect(
      [for (final m in prompts.replaceAsked.single) m.getDisplayName()],
      ['B'],
    );
    expect(page.landed, isFalse);
    expect(harness.runtime.models, hasLength(3));
    for (var i = 0; i < listed.length; i++) {
      expect(identical(harness.runtime.models[i], listed[i]), isTrue,
          reason: 'a declined restore leaves every listed site as it was');
    }
  });

  test('a yes restores the backup site over the listed one and keeps every '
      'other listed site (BACKUP-017)', () async {
    final prompts = FakeBackupPrompts(
      backup: oneSite(),
      choices: _sitesOnly({0}),
    );

    await controller(prompts).import();

    expect(prompts.replaceAsked, hasLength(1));
    expect(page.landed, isTrue);
    final models = harness.runtime.models;
    expect([for (final m in models) '${m.siteId}'], ['a', 'b', 'c']);
    expect(identical(models[0], listed[0]), isTrue);
    expect(identical(models[1], listed[1]), isFalse,
        reason: "site b is the backup's copy now");
    expect(identical(models[2], listed[2]), isTrue);
  });

  test('a restore that replaces no listed site asks nothing (BACKUP-017)',
      () async {
    final backup = SettingsBackup(
      version: 1,
      sites: [_site('d').toJson()],
      webspaces: const [],
      themeMode: 0,
      exportedAt: DateTime(2026),
    );
    final prompts = FakeBackupPrompts(
      backup: backup,
      choices: _sitesOnly({0}),
      replaceAnswer: false,
    );

    await controller(prompts).import();

    expect(prompts.replaceAsked, isEmpty);
    expect(page.landed, isTrue);
    expect([for (final m in harness.runtime.models) '${m.siteId}'],
        ['a', 'b', 'c', 'd']);
  });
}
