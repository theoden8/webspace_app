import 'package:webspace/controllers/backup_controller.dart';
import 'package:webspace/services/settings_backup.dart';
import 'package:webspace/services/web_extension_backup_engine.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/settings/site_ids.dart';
import 'package:webspace/settings/web_extension_backup.dart';
import 'package:webspace/settings_import_engine.dart';
import 'package:webspace/web_view_model.dart';

/// [BackupPrompts] answered by the test: the backup it picks, the choices
/// its review returns, and its answer to replacing listed sites, each
/// question recorded as asked.
final class FakeBackupPrompts implements BackupPrompts {
  FakeBackupPrompts({
    required this.backup,
    required this.choices,
    this.replaceAnswer = true,
  });

  final SettingsBackup? backup;
  final BackupRestoreChoices? choices;

  /// The answer to [confirmReplaceSites].
  bool replaceAnswer;

  /// The listed sites each review was shown.
  final reviewedListed = <Set<SiteId>>[];

  /// The sites each replace confirmation named.
  final replaceAsked = <List<WebViewModel>>[];

  @override
  Future<SettingsBackup?> pick() async => backup;

  @override
  Future<BackupRestoreChoices?> reviewImport(
    SettingsBackup backup, {
    required Set<SiteId> listed,
  }) async {
    reviewedListed.add(listed);
    return choices;
  }

  @override
  Future<bool> confirmReplaceSites(List<WebViewModel> sites) async {
    replaceAsked.add(sites);
    return replaceAnswer;
  }

  @override
  Future<BackupExportChoices?> configureExport(
    List<WebViewModel> sites, {
    required ExtensionCarryOffer? extensions,
    bool siteOnly = false,
  }) async => null;

  @override
  Future<bool> confirmImport(SettingsBackup backup) async => true;

  @override
  Future<void> save(SettingsBackup backup) async {}

  @override
  Future<bool> confirmRestoreScripts(List<HeldScript> held) async => false;

  @override
  Future<ExtensionCarry?> chooseExtensionCarry(
    ExtensionCarryOffer offer,
  ) async => null;

  @override
  Future<bool> confirmAddExtensions(List<ExtensionPackage> packages) async =>
      false;
}
