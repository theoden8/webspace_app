import 'dart:async';

import 'package:flutter/material.dart';

import 'package:webspace/theme/accent_theme.dart';
import 'package:webspace/l10n/gen/localizations.dart';
import 'package:webspace/screens/extension_listing.dart'
    show ChipTone, ListingChip, entrySourceChip;
import 'package:webspace/screens/extension_update.dart';
import 'package:webspace/screens/site_extensions.dart' show siteExtensionsLock;
import 'package:webspace/services/web_extension_ability_engine.dart';
import 'package:webspace/services/web_extension_attach_engine.dart'
    show siteRuns;
import 'package:webspace/services/web_extension_search_engine.dart'
    show WebKitFit, webKitFitOf;
import 'package:webspace/settings/scoped.dart';
import 'package:webspace/settings/web_extension_source.dart';
import 'package:webspace/web_view_model.dart';
import 'package:webspace/widgets/extension_abilities.dart';
import 'package:webspace/widgets/extension_site_consent.dart';
import 'package:webspace/services/reentry_guard.dart';
import 'package:webspace/services/web_extension_library.dart';
import 'package:webspace/settings/web_extension.dart';
import 'package:webspace/theme/design_tokens.dart';
import 'package:webspace/widgets/confirm_dialog.dart';
import 'package:webspace/widgets/setting_tile.dart';
import 'package:webspace/widgets/toast.dart';
import 'package:webspace/widgets/extension_asks.dart';

/// One imported extension (WEBEXT-023): where it came from, what it may do
/// here in plain words, whether every site runs it and each of the user's
/// sites (WEBEXT-004), what it asks for, what WebKit reported reading it
/// (WEBEXT-003) told harmless or not, its update (WEBEXT-018) and its
/// removal (WEBEXT-002). For one that runs in part, one that runs fully in
/// its place, whose source the screen pops to the library's add flow.
class ExtensionEntryScreen extends StatefulWidget {
  const ExtensionEntryScreen({
    super.key,
    required this.id,
    required this.sites,
  });

  final WebExtensionId id;
  final ExtensionSiteSwitches sites;

  @override
  State<ExtensionEntryScreen> createState() => _ExtensionEntryScreenState();
}

class _ExtensionEntryScreenState extends State<ExtensionEntryScreen> {
  final _guard = ReentryGuard();
  bool _updating = false;

  /// The notes whose WebKit wording the user asked to see.
  final Set<int> _shownRaw = {};

  WebExtensionLibrary get _library => WebExtensionLibrary.instance;

  WebExtensionEntry? get _entry => [
    for (final (:entry, folder: _) in _library.installed.value)
      if (entry.id == widget.id) entry,
  ].firstOrNull;

  Future<void> _setEverySite(
    WebExtensionEntry entry, {
    required bool on,
  }) async {
    await _guard.run(() async {
      if (on && !await _consentEverySite(entry)) return;
      await _library.setEverySite(entry.id, on: on);
    });
  }

  /// What every site that follows the default gets (WEBEXT-004).
  Future<bool> _consentEverySite(WebExtensionEntry entry) {
    final loc = AppLocalizations.of(context);
    return confirm(
      context,
      title: loc.extensionsEverySiteConsentTitle(entry.name),
      body: Localized.joined([
        ..._asks(entry, loc: loc),
        loc.extensionsEverySiteConsentBody,
      ], by: Joined.paragraphs),
      confirmLabel: loc.siteExtensionsSwitchOn,
      destructive: false,
    );
  }

  List<Localized> _asks(
    WebExtensionEntry entry, {
    required AppLocalizations loc,
  }) => extensionAsks(
    permissions: entry.permissions,
    hosts: entry.hosts,
    loc: loc,
  );

  Future<void> _update(WebExtensionEntry entry) async {
    await _guard.run(
      () => updateExtension(
        context,
        entry: entry,
        onReading: (reading) {
          if (mounted) setState(() => _updating = reading);
        },
      ),
    );
  }

  /// Sets [site]'s own choice for [entry], once the user has seen what it
  /// gets there when that switches it on (WEBEXT-004).
  Future<void> _chooseFor(
    WebViewModel site, {
    required WebExtensionEntry entry,
    required Scoped<bool> choice,
  }) async {
    await _guard.run(() async {
      if (choice.resolve(entry.everySite) &&
          !siteRuns(entry, choices: site.webExtensionChoices) &&
          !await confirmExtensionOnSite(
            context,
            entry: entry,
            claims: site.effectiveDomainClaims,
          )) {
        return;
      }
      if (!mounted) return;
      setState(() => widget.sites.choose(site, id: entry.id, choice: choice));
    });
  }

  Future<void> _remove(WebExtensionEntry entry) async {
    await _guard.run(() async {
      final loc = AppLocalizations.of(context);
      final messenger = ScaffoldMessenger.of(context);
      final navigator = Navigator.of(context);
      if (!await confirm(
        context,
        title: loc.extensionsRemoveTitle(entry.name),
        body: loc.extensionsRemoveBody,
        confirmLabel: loc.commonRemove,
        destructive: true,
      )) {
        return;
      }
      await _library.remove(entry.id);
      messenger.toast(loc.extensionsRemoved(entry.name));
      navigator.pop();
    });
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([_library.installed, _library.reports]),
      builder: (context, _) {
        final entry = _entry;
        if (entry == null) return const Scaffold();
        final theme = Theme.of(context);
        final muted = theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        );
        final problems =
            _library.reports.value[entry.id]?.problems ?? const <String>[];
        final loadsHere = _library.loadsHere(entry.id);
        final partly =
            webKitFitOf(permissions: entry.permissions) == WebKitFit.partly;
        final instead = partly ? runsFullyInstead(entry.source) : null;
        final asked = entry.permissions.toList()..sort();
        final pages = entry.hosts.toList()..sort();
        final notLoaded = loadsHere
            ? null
            : Lock.because(loc.extensionsNotLoadedHere);
        return Scaffold(
          appBar: AppBar(title: Text(entry.name)),
          body: ListView(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
                child: Wrap(
                  spacing: Spacing.xs,
                  runSpacing: Spacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(loc.extensionsVersion(entry.version), style: muted),
                    if (loadsHere)
                      ListingChip(
                        icon: partly
                            ? Icons.warning_amber_outlined
                            : Icons.check_circle_outline,
                        label: partly
                            ? loc.extensionsFitPartly
                            : loc.extensionsFitWorks,
                        tone: partly ? ChipTone.partly : ChipTone.works,
                      ),
                    if (entry.source case final source?)
                      entrySourceChip(source),
                  ],
                ),
              ),
              SettingsSection(loc.extensionsMayDoSection),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ExtensionAbilities(
                      permissions: entry.permissions,
                      hosts: entry.hosts,
                      refusedOnly: false,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: Spacing.xs),
                      child: Text(
                        loc.siteExtensionsUnfilteredHint,
                        style: muted,
                      ),
                    ),
                  ],
                ),
              ),
              if (instead case (:final source, :final name))
                ListTile(
                  leading: const Icon(Icons.swap_horiz),
                  title: Text(loc.extensionsRunsFullyInstead(name)),
                  trailing: TextButton(
                    onPressed: () =>
                        Navigator.pop<ExtensionSource>(context, source),
                    child: Text(loc.extensionsSeeIt),
                  ),
                ),
              SettingsSection(loc.extensionsRunsOnSection),
              SettingTile(
                title: loc.extensionsEverySite,
                hint: loc.extensionsEverySiteHint,
                control: Toggle(
                  value: loadsHere && entry.everySite,
                  onChanged: (on) => unawaited(_setEverySite(entry, on: on)),
                ),
                lock: notLoaded,
              ),
              for (final site in widget.sites.sites)
                _siteRow(site, entry: entry, notLoaded: notLoaded),
              if (entry.source case final source?)
                SettingTile(
                  leading: const Icon(Icons.link),
                  title: loc.extensionsSource,
                  hint: null,
                  subtitle: switch (entry.checkedAt) {
                    final at? => loc.extensionsSourceChecked(
                      source.label,
                      MaterialLocalizations.of(
                        context,
                      ).formatMediumDate(at.toLocal()),
                    ),
                    null => Localized.verbatim(source.label),
                  },
                ),
              if (entry.latest case final latest?)
                SettingTile(
                  leading: const Icon(Icons.system_update_alt),
                  title: loc.extensionsUpdateTo(latest),
                  hint: null,
                  subtitle: loc.extensionsVersion(entry.version),
                  control: Trailing(
                    _updating
                        ? const SizedBox.square(
                            dimension: IconSizes.action,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_outlined),
                    onTap: _updating ? null : () => unawaited(_update(entry)),
                  ),
                ),
              SettingsSection(loc.extensionsAsksSection),
              ListTile(
                title: Text(
                  asked.isEmpty
                      ? loc.extensionsAsksNothing
                      : loc.extensionsAsks(asked.join(', ')),
                ),
              ),
              ListTile(
                title: Text(
                  pages.isEmpty
                      ? loc.extensionsReachesNothing
                      : loc.extensionsReaches(pages.join(', ')),
                ),
              ),
              if (problems.isNotEmpty) ...[
                SettingsSection(loc.extensionsProblemsSection),
                for (final (i, problem) in problems.indexed)
                  _note(problem, shown: _shownRaw.contains(i), index: i),
              ],
              const Divider(),
              ListTile(
                leading: const Icon(Icons.delete_outline),
                title: Text(loc.commonRemove),
                onTap: () => unawaited(_remove(entry)),
              ),
            ],
          ),
        );
      },
    );
  }

  /// [site]'s switch for [entry]: its own choice, else dimmed as it follows
  /// the default (WEBEXT-004), locked where it runs none (WEBEXT-009) or
  /// WebKit does not load the extension here (WEBEXT-003).
  Widget _siteRow(
    WebViewModel site, {
    required WebExtensionEntry entry,
    required Lock? notLoaded,
  }) {
    final lock = siteExtensionsLock(site.extensionPlan) ?? notLoaded;
    return SettingTile(
      leading: const Icon(Icons.public),
      title: Localized.verbatim(site.getDisplayName()),
      hint: null,
      control: ScopedToggle(
        value:
            lock == null && siteRuns(entry, choices: site.webExtensionChoices),
        choice: Scoped.fromStored(site.webExtensionChoices[entry.id]),
        source: FollowSource.extensionDefault,
        onChoice: (choice) =>
            unawaited(_chooseFor(site, entry: entry, choice: choice)),
      ),
      lock: lock,
    );
  }

  /// One of WebKit's notes on reading the extension: in plain words with a
  /// Harmless label where the app reads it, WebKit's own wording behind a
  /// button; as WebKit wrote it otherwise (WEBEXT-023).
  Widget _note(String problem, {required bool shown, required int index}) {
    final loc = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final note = readWebKitNote(problem);
    final plain = switch (note) {
      WebKitNote.shortcutsSkipped => loc.extensionsNoteShortcuts,
      WebKitNote.iconUnread => loc.extensionsNoteIcon,
      WebKitNote.other => null,
    };
    if (plain == null) {
      return ListTile(
        leading: Icon(
          Icons.warning_amber_outlined,
          color: theme.colorScheme.warning,
        ),
        title: Text(problem),
      );
    }
    return ListTile(
      leading: Icon(Icons.info_outline, color: theme.colorScheme.primary),
      title: Text(plain),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(loc.extensionsNoteRestRuns),
          if (shown)
            Text(
              problem,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            )
          else
            TextButton(
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              onPressed: () => setState(() => _shownRaw.add(index)),
              child: Text(loc.extensionsShowWebKitMessage),
            ),
        ],
      ),
      trailing: ListingChip(
        icon: Icons.check,
        label: loc.extensionsNoteHarmless,
        tone: ChipTone.works,
      ),
    );
  }
}
