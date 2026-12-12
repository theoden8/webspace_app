import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/platform/app_distribution.dart';
import 'package:webspace/platform/host_platform.dart';
import 'package:webspace/screens/app_extension_entry.dart';
import 'package:webspace/screens/extension_search.dart';
import 'package:webspace/services/file_dialog.dart';
import 'package:webspace/services/log_service.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/screens/extension_add_sheet.dart';
import 'package:webspace/screens/extension_listing.dart'
    show ChipTone, ListingChip;
import 'package:webspace/screens/extension_update.dart';
import 'package:webspace/services/web_extension_ability_engine.dart'
    show readWebKitNote;
import 'package:webspace/services/web_extension_attach_engine.dart'
    show siteRuns;
import 'package:webspace/services/web_extension_search_engine.dart'
    show WebKitFit, webKitFitOf;
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/services/web_extension_package_engine.dart';
import 'package:webspace/services/web_extension_source_engine.dart';
import 'package:webspace/settings/app_prefs.dart';
import 'package:webspace/settings/byte_size.dart';
import 'package:webspace/settings/scoped.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/settings/web_extension_source.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/extension_link_dialog.dart';
import 'package:webspace/widgets/hint_button.dart';
import 'package:webspace/widgets/setting_tile.dart';
import 'package:webspace/widgets/toast.dart';

/// The bytes of a file the user picks, or null when they pick none. Fails
/// with [FileDialogFailure] or an [IOException].
typedef PickPackage = Future<Uint8List?> Function();

/// Any file: a package is told from its bytes, and iOS offers no file type
/// for `.crx` or `.xpi`.
Future<Uint8List?> pickPackageFile() async {
  final file = await FileDialog.pickFile();
  return file?.bytes;
}

/// App Settings > Extensions (WEBEXT-002): the extensions imported on this
/// device, what WebKit reported reading each (WEBEXT-003), an import from a
/// file the user picks, and removal. Reached only while
/// [webExtensionsOffered].
class AppExtensionsScreen extends StatefulWidget {
  const AppExtensionsScreen({
    super.key,
    required this.sites,
    this.pick = pickPackageFile,
  });

  /// The user's sites: those an extension is switched on for, and which a
  /// search names where each result would run (WEBEXT-019, WEBEXT-023).
  final ExtensionSiteSwitches sites;

  final PickPackage pick;

  @override
  State<AppExtensionsScreen> createState() => _AppExtensionsScreenState();
}

class _AppExtensionsScreenState extends State<AppExtensionsScreen> {
  final _guard = ReentryGuard();
  final _checkGuard = ReentryGuard();
  final _updateGuard = ReentryGuard();
  final _searchText = TextEditingController();
  bool _reading = false;
  bool _checking = false;
  bool _updating = false;

  WebExtensionLibrary get _library => WebExtensionLibrary.instance;

  @override
  void dispose() {
    _searchText.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    unawaited(
      _library.checkUpdates(now: DateTime.now(), because: CheckReason.daily),
    );
  }

  /// Reads every extension's source now, as the user asked (WEBEXT-018).
  /// It holds a guard of its own, so a search, a link or a file can be
  /// added while it reads, as while the daily check reads.
  Future<void> _checkNow() async {
    await _checkGuard.run(() async {
      final loc = AppLocalizations.of(context);
      final messenger = ScaffoldMessenger.of(context);
      setState(() => _checking = true);
      try {
        final (:updates, :unreachable) = await _library.checkUpdates(
          now: DateTime.now(),
          because: CheckReason.asked,
        );
        messenger.toast(
          Localized.joined([
            loc.extensionsUpdatesFound(updates),
            if (unreachable > 0) loc.extensionsSourcesUnreachable(unreachable),
          ], by: Joined.lines),
        );
      } finally {
        if (mounted) setState(() => _checking = false);
      }
    });
  }

  /// Installs every update a check found, one after another, each as its
  /// own page installs it (WEBEXT-018). It holds a guard of its own, as a
  /// check does.
  Future<void> _updateAll() async {
    await _updateGuard.run(() async {
      for (final (:entry, folder: _) in List.of(_library.installed.value)) {
        if (entry.latest == null || !mounted) continue;
        await updateExtension(
          context,
          entry: entry,
          onReading: (reading) {
            if (mounted) setState(() => _updating = reading);
          },
        );
      }
    });
  }

  /// The switches that decide when updates are read and installed
  /// (WEBEXT-018, WEBEXT-019), and a check now.
  Future<void> _openUpdateSettings() {
    final loc = AppLocalizations.of(context);
    return showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(
              title: Text(
                loc.extensionsUpdateSettings,
                style: Theme.of(sheet).textTheme.titleMedium,
              ),
            ),
            SettingTile(
              leading: const Icon(Icons.refresh),
              title: loc.extensionsCheckNow,
              hint: null,
              control: Trailing(
                const Icon(Icons.refresh),
                onTap: _checking
                    ? null
                    : () {
                        Navigator.pop(sheet);
                        unawaited(_checkNow());
                      },
              ),
            ),
            SettingTile(
              leading: const Icon(Icons.update),
              title: loc.extensionsCheckDaily,
              hint: loc.extensionsCheckDailyHint,
              control: const PrefToggle(AppPref.webExtensionsCheckUpdates),
            ),
            if (hostDistribution == AppDistribution.direct)
              SettingTile(
                leading: const Icon(Icons.system_update_alt),
                title: loc.extensionsAutoUpdate,
                hint: loc.extensionsAutoUpdateHint,
                control: const PrefToggle(AppPref.webExtensionsAutoUpdate),
              ),
          ],
        ),
      ),
    );
  }

  /// Adds an extension from a link to its listing or repository
  /// (WEBEXT-017).
  Future<void> _addFromLink() async {
    await _guard.run(() async {
      final source = await showDialog<ExtensionSource>(
        context: context,
        builder: (_) => const ExtensionLinkDialog(),
      );
      if (source == null || !mounted) return;
      await _addFrom(source);
    });
  }

  /// Adds an extension the user picks in a search of addons.mozilla.org
  /// for [query], as from its link (WEBEXT-019).
  Future<void> _addFromSearch({required String query}) async {
    if (query.trim().isEmpty) return;
    await _guard.run(() async {
      final source = await Navigator.push<ExtensionSource>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              ExtensionSearchScreen(query: query.trim(), sites: widget.sites),
        ),
      );
      if (source == null || !mounted) return;
      await _addFrom(source);
    });
  }

  /// Adds the extension [source] publishes: its latest release, the
  /// package the user picks where there are several, and the same summary
  /// as a file import (WEBEXT-017).
  Future<void> _addFrom(ExtensionSource source) async {
    final loc = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _reading = true);
    try {
      final ReleaseFound release;
      switch (await _library.latest(source)) {
        case SourceFailed(:final reason):
          messenger.toast(loc.extensionsLinkUnreachable(reason));
          return;
        case SourceGot(value: ReleaseRefused(:final why)):
          messenger.toast(loc.extensionsLinkNoRelease(why.label(loc)));
          return;
        case SourceGot(value: final ReleaseFound found):
          release = found;
      }
      if (!mounted) return;
      setState(() => _reading = false);
      final candidate = release.candidates.length == 1
          ? release.candidates.single
          : await _pickCandidate(release);
      if (candidate == null || !mounted) return;
      setState(() => _reading = true);
      final ExtensionPackage package;
      switch (await _library.download(candidate)) {
        case SourceFailed(:final reason):
          messenger.toast(loc.extensionsLinkUnreachable(reason));
          return;
        case SourceGot(value: PackageRefused(:final why)):
          messenger.toast(loc.extensionsRefused(why.label(loc)));
          return;
        case SourceGot(value: final ExtensionPackage read):
          package = read;
      }
      if (!mounted) return;
      setState(() => _reading = false);
      await _addPackage(
        package,
        source: switch (source) {
          AmoSource() => source,
          GitHubSource(:final owner, :final repo) => GitHubSource(
            owner: owner,
            repo: repo,
            asset: assetPattern(candidate.name, version: release.version),
          ),
        },
      );
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  /// Which of [release]'s packages to add, offered in the engine's order.
  Future<PackageCandidate?> _pickCandidate(ReleaseFound release) {
    final loc = AppLocalizations.of(context);
    return showDialog<PackageCandidate>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: Text(loc.extensionsPickPackage(release.version)),
        children: [
          for (final candidate in release.candidates)
            ListTile(
              leading: const Icon(Icons.inventory_2_outlined),
              title: Text(candidate.name),
              subtitle: switch (candidate.size) {
                final int size => Text(formatByteSize(size)),
                null => null,
              },
              onTap: () => Navigator.pop(dialog, candidate),
            ),
        ],
      ),
    );
  }

  Future<void> _import() async {
    await _guard.run(() async {
      final loc = AppLocalizations.of(context);
      final messenger = ScaffoldMessenger.of(context);
      final Uint8List? bytes;
      try {
        bytes = await widget.pick();
      } on FileDialogFailure catch (e) {
        messenger.toast(loc.extensionsImportFailed(e.message));
        return;
      } on IOException catch (e) {
        messenger.toast(loc.extensionsImportFailed('$e'));
        return;
      }
      if (bytes == null) return;
      final read = await _library.readPackage(bytes);
      if (!mounted) return;
      switch (read) {
        case PackageRefused(:final why):
          LogTag.webExtension.info('refused: $why');
          messenger.toast(loc.extensionsRefused(why.label(loc)));
        case final ExtensionPackage package:
          await _addPackage(package, source: null);
      }
    });
  }

  /// Adds [package] from [source] once the user accepts what it asks for,
  /// and switches it on for the sites they ticked (WEBEXT-023); or, where
  /// they chose one that runs fully in its place, adds that instead.
  Future<void> _addPackage(
    ExtensionPackage package, {
    required ExtensionSource? source,
  }) async {
    final loc = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    switch (await showExtensionAddSheet(
      context,
      package: package,
      source: source,
      sites: widget.sites,
    )) {
      case null:
        return;
      case AddInstead(:final source):
        if (mounted) await _addFrom(source);
      case AddOn(:final sites, :final everySite):
        try {
          final entry = await _library.add(package, source: source);
          if (everySite) await _library.setEverySite(entry.id, on: true);
          for (final site in widget.sites.sites) {
            if (sites.contains(site.siteId)) {
              widget.sites.choose(site, id: entry.id, choice: const Own(true));
            }
          }
          messenger.toast(loc.extensionsAdded(entry.name));
        } on IOException catch (e) {
          messenger.toast(loc.extensionsImportFailed('$e'));
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(loc.appSettingsExtensions),
        actions: [
          IconButton(
            tooltip: loc.extensionsUpdateSettings,
            icon: const Icon(Icons.tune),
            onPressed: () => unawaited(_openUpdateSettings()),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([_library.installed, _library.reports]),
        builder: (context, _) => ListView(
          children: [
            if (extensionSearchOffered)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: Spacing.lg,
                  vertical: Spacing.sm,
                ),
                child: SearchBar(
                  controller: _searchText,
                  hintText: loc.extensionsSearch,
                  leading: const Icon(Icons.search),
                  trailing: [
                    HintButton(
                      title: loc.extensionsSearch,
                      description: loc.extensionsSearchHint,
                    ),
                  ],
                  textInputAction: TextInputAction.search,
                  onSubmitted: (text) => unawaited(_addFromSearch(query: text)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
              child: Wrap(
                spacing: Spacing.sm,
                runSpacing: Spacing.xs,
                children: [
                  Tooltip(
                    message: loc.extensionsImportSubtitle,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.file_open_outlined),
                      label: Text(loc.extensionsImport),
                      onPressed: () => unawaited(_import()),
                    ),
                  ),
                  Tooltip(
                    message: loc.extensionsAddFromLinkSubtitle,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.link),
                      label: Text(loc.extensionsAddFromLink),
                      onPressed: () => unawaited(_addFromLink()),
                    ),
                  ),
                ],
              ),
            ),
            if (_reading || _checking || _updating)
              Semantics(
                label: loc.extensionsReading,
                child: const LinearProgressIndicator(),
              ),
            if (_library.installed.value.any((e) => e.entry.source != null))
              _updatesStrip(loc: loc),
            if (_library.installed.value.isNotEmpty)
              SettingsSection(loc.extensionsLibrary),
            for (final (:entry, folder: _) in _library.installed.value)
              _EntryCard(
                entry,
                sites: widget.sites,
                onOpen: () => unawaited(_openEntry(entry)),
              ),
          ],
        ),
      ),
    );
  }

  /// [entry]'s page; one it offers in its place is added as from its link.
  Future<void> _openEntry(WebExtensionEntry entry) async {
    final source = await Navigator.push<ExtensionSource>(
      context,
      MaterialPageRoute(
        builder: (_) => ExtensionEntryScreen(id: entry.id, sites: widget.sites),
      ),
    );
    if (source == null || !mounted) return;
    await _guard.run(() => _addFrom(source));
  }

  /// How many updates the last checks found, when they ran, and what to do
  /// next: install them, or check again (WEBEXT-018). Its settings are
  /// behind the app bar's icon, there with no extension added yet.
  Widget _updatesStrip({required AppLocalizations loc}) {
    final installed = [for (final i in _library.installed.value) i.entry];
    final updates = installed.where((e) => e.latest != null).length;
    final checked = installed
        .map((e) => e.checkedAt)
        .nonNulls
        .fold<DateTime?>(
          null,
          (last, at) => last == null || at.isAfter(last) ? at : last,
        );
    return Card(
      margin: const EdgeInsets.symmetric(
        horizontal: Spacing.lg,
        vertical: Spacing.sm,
      ),
      child: ListTile(
        leading: const Icon(Icons.update),
        title: Text(loc.extensionsUpdatesFound(updates)),
        subtitle: switch (checked) {
          final at? => Text(
            loc.extensionsChecked(
              MaterialLocalizations.of(context).formatMediumDate(at.toLocal()),
            ),
          ),
          null => null,
        },
        trailing: updates > 0
            ? FilledButton.tonal(
                onPressed: _updating ? null : () => unawaited(_updateAll()),
                child: Text(loc.extensionsUpdate),
              )
            : IconButton(
                tooltip: loc.extensionsCheckNow,
                icon: const Icon(Icons.refresh),
                onPressed: _checking ? null : () => unawaited(_checkNow()),
              ),
      ),
    );
  }
}

/// One extension in the library (WEBEXT-023): whether it runs here, fully or
/// in part (WEBEXT-015), or not at all (WEBEXT-003); which of the user's
/// sites run it (WEBEXT-004); and its version, with an update a check found
/// or how many notes WebKit gave that change what runs. It opens the
/// extension's page.
class _EntryCard extends StatelessWidget {
  const _EntryCard(this.entry, {required this.sites, required this.onOpen});

  final WebExtensionEntry entry;
  final ExtensionSiteSwitches sites;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final library = WebExtensionLibrary.instance;
    final loadsHere = library.loadsHere(entry.id);
    final notes = [
      for (final problem
          in library.reports.value[entry.id]?.problems ?? const <String>[])
        if (!readWebKitNote(problem).harmless) problem,
    ];
    final runsOn = [
      for (final site in sites.sites)
        if (site.extensionSite != null &&
            siteRuns(entry, choices: site.webExtensionChoices))
          site,
    ];
    return Card(
      margin: const EdgeInsets.symmetric(
        horizontal: Spacing.lg,
        vertical: Spacing.xs,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.all(Spacing.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.extension_outlined, color: theme.colorScheme.primary),
              const SizedBox(width: Spacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      Localized.verbatim(entry.name),
                      style: theme.textTheme.titleMedium,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(
                      switch (entry.latest) {
                        final latest? => loc.extensionsVersionUpdate(
                          entry.version,
                          latest,
                        ),
                        null =>
                          notes.isNotEmpty
                              ? loc.extensionsVersionProblems(
                                  notes.length,
                                  entry.version,
                                )
                              : loc.extensionsVersion(entry.version),
                      },
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: Spacing.xs),
                    Wrap(
                      spacing: Spacing.xs,
                      runSpacing: Spacing.xs,
                      children: [
                        if (!loadsHere)
                          ListingChip(
                            icon: Icons.block,
                            label: loc.extensionsNotLoadedHere,
                            tone: ChipTone.partly,
                          )
                        else ...[
                          switch (webKitFitOf(permissions: entry.permissions)) {
                            WebKitFit.works || WebKitFit.unknown => ListingChip(
                              icon: Icons.check_circle_outline,
                              label: loc.extensionsFitWorks,
                              tone: ChipTone.works,
                            ),
                            WebKitFit.partly => ListingChip(
                              icon: Icons.warning_amber_outlined,
                              label: loc.extensionsFitPartly,
                              tone: ChipTone.partly,
                            ),
                          },
                          ListingChip(
                            icon: Icons.language,
                            label: entry.everySite
                                ? loc.extensionsEverySite
                                : switch (runsOn) {
                                    [] => loc.extensionsOffEverywhere,
                                    [final site] => loc.extensionsOnSite(
                                      site.getDisplayName(),
                                    ),
                                    _ => loc.extensionsOnSites(runsOn.length),
                                  },
                            tone: ChipTone.plain,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

extension PackageRefusalLabel on PackageRefusal {
  /// Why the file is not imported, in the refusal's own terms (WEBEXT-002).
  String label(AppLocalizations loc) => switch (this) {
    NotAPackage() => loc.extensionsRefusedNotAPackage,
    Truncated() ||
    BrokenArchive() ||
    CorruptEntry() => loc.extensionsRefusedDamaged,
    TooLarge() => loc.extensionsRefusedTooLarge,
    UnsupportedPackage() => loc.extensionsRefusedUnsupported,
    UnsafeEntry(:final name) => loc.extensionsRefusedUnsafeName(name),
    NoManifest() => loc.extensionsRefusedNoManifest,
    BadManifest(:final problem) => switch (problem) {
      ManifestProblem.manifestVersion => loc.extensionsRefusedManifestVersion,
      ManifestProblem.notJson ||
      ManifestProblem.notObject ||
      ManifestProblem.noName ||
      ManifestProblem.noVersion => loc.extensionsRefusedBadManifest,
    },
  };
}

extension ReleaseProblemLabel on ReleaseProblem {
  /// Why a source's latest release adds nothing (WEBEXT-017).
  String label(AppLocalizations loc) => switch (this) {
    ReleaseProblem.notJson => loc.extensionsReleaseNotJson,
    ReleaseProblem.noVersion => loc.extensionsReleaseNoVersion,
    ReleaseProblem.noPackage => loc.extensionsReleaseNoPackage,
  };
}
